usage() {
  printf '%s\n' \
    'vpn-switch - pick a Proton server and apply it to the live tunnel' \
    "" \
    'usage:' \
    '  vpn-switch                       another server, same country and mode' \
    '  vpn-switch --country XX[,YY]     pick in these countries instead' \
    '  vpn-switch --server NAME         use one exact server, e.g. UK#42' \
    '  vpn-switch --secure-core         restrict to Secure Core servers' \
    '  vpn-switch --no-secure-core      use ordinary servers only' \
    '  vpn-switch --toggle-secure-core  flip Secure Core, keep the country' \
    '  vpn-switch --p2p|--no-p2p        require or ignore P2P support' \
    '  vpn-switch --list                show candidate servers and exit' \
    '  vpn-switch --catalogue           refresh the country list and exit' \
    '  vpn-switch --status              show the current peer and handshake' \
    '  vpn-switch --disable             route all traffic around the tunnel' \
    '  vpn-switch --enable              restore tunnel routing' \
    '  vpn-switch --bootstrap FILE      write a config for wg-quick, do not apply' \
    '  vpn-switch --help                this text' \
    "" \
    'Without --country or a Secure Core flag the current exit country and mode' \
    'are kept, falling back to the configured policy. The server in use is' \
    'never picked again.' \
    "" \
    'The peer is swapped on the running interface, so no unit is restarted.' \
    'On failure the previous peer is restored.' \
    "" \
    '--disable sends traffic out the physical link in the clear, with no' \
    'kill switch in front of it. It lasts until --enable or the next reboot.'
}

case "${1:-}" in
  --help|-h) usage; exit 0 ;;
esac

if [ "$(id -u)" -ne 0 ]; then
  exec sudo -- "$0" "$@"
fi

if [ "${VPN_SWITCH_NS:-}" != "1" ]; then
  export VPN_SWITCH_NS=1
  exec unshare --mount --propagation private -- "$0" "$@"
fi
mount --bind @bypassResolvConf@ /etc/resolv.conf

countries=""
pool="@pool@"
server=""
status=0
bootstrap=""
list=0
catalogue=0
disable=0
enable=0
secure=""
toggleSecure=0
p2p=@p2p@

while [ "$#" -gt 0 ]; do
  case "$1" in
    --country) countries="$2"; shift 2 ;;
    --server) server="$2"; shift 2 ;;
    --bootstrap) bootstrap="$2"; shift 2 ;;
    --status) status=1; shift ;;
    --list) list=1; shift ;;
    --catalogue) catalogue=1; shift ;;
    --disable) disable=1; shift ;;
    --enable) enable=1; shift ;;
    --secure-core) secure=true; shift ;;
    --no-secure-core) secure=false; shift ;;
    --toggle-secure-core) toggleSecure=1; shift ;;
    --p2p) p2p=true; shift ;;
    --no-p2p) p2p=false; shift ;;
    *) usage >&2; exit 2 ;;
  esac
done

vpnDisabled() {
  nft list table inet @disableTable@ >/dev/null 2>&1
}

if [ "$disable" -eq 1 ] && [ "$enable" -eq 1 ]; then
  echo "--disable and --enable are mutually exclusive" >&2
  exit 2
fi

if [ "$disable" -eq 1 ]; then
  if vpnDisabled; then
    echo "vpn already disabled"
    exit 0
  fi
  nft -f @disableRules@
  echo "vpn disabled: traffic leaves in the clear until --enable or reboot" >&2
  exit 0
fi

if [ "$enable" -eq 1 ]; then
  if vpnDisabled; then
    nft delete table inet @disableTable@
    echo "vpn enabled"
  else
    echo "vpn already enabled"
  fi
  exit 0
fi

iface=""
if [ -z "$bootstrap" ] && [ "$list" -eq 0 ] && [ "$catalogue" -eq 0 ]; then
  for _ in $(seq 1 30); do
    for candidate in $(wg show interfaces); do
      case "$candidate" in @interface@) iface="$candidate"; break ;; esac
    done
    [ -n "$iface" ] && break
    sleep 1
  done
  if [ -z "$iface" ]; then
    echo "no proton interface came up" >&2
    exit 1
  fi
fi

if [ "$status" -eq 1 ]; then
  if vpnDisabled; then
    echo "vpn: DISABLED, traffic is bypassing $iface"
  else
    echo "vpn: enabled"
  fi
  wg show "$iface"
  exit 0
fi

PROTONVPN_USERNAME="$(cat @usernameFile@)"
PROTONVPN_PASSWORD="$(cat @passwordFile@)"
export PROTONVPN_USERNAME PROTONVPN_PASSWORD

rundir="$(mktemp -d -p /run vpn-switch.XXXXXX)"
chmod 700 "$rundir"
trap 'rm -rf "$rundir"' EXIT

confgen() {
  setpriv --regid @novpnGid@ --clear-groups protonvpn-wg "$@"
}

listing="$rundir/servers"
echo "listing servers" >&2
confgen -list-servers -no-session -p2p-only=false \
  | awk '
      match($0, /[A-Z0-9-]+#[0-9]+/) {
        name = substr($0, RSTART, RLENGTH)
        if (match($0, / [0-9]+% /)) {
          load = substr($0, RSTART + 1, RLENGTH - 3) + 0
          print $1, name, load, (/SecureCore/ ? 1 : 0), (/P2P/ ? 1 : 0)
        }
      }' > "$listing"

if [ ! -s "$listing" ]; then
  echo "the server list is empty" >&2
  exit 1
fi

jq -R -s --slurpfile names @countryNames@ '
  split("\n") | map(select(length > 0) | split(" "))
  | group_by(.[0])
  | map({
      code: .[0][0],
      name: ($names[0][.[0][0]] // .[0][0]),
      secureCore: any(.[3] == "1"),
      p2p: any(.[4] == "1")
    })
  | sort_by(.name)' "$listing" > "$rundir/countries.json"
install -d -m 755 "$(dirname @catalogueFile@)"
cat "$rundir/countries.json" > @catalogueFile@

if [ "$catalogue" -eq 1 ]; then
  echo "$(jq length @catalogueFile@) countries in @catalogueFile@"
  exit 0
fi

lookup() {
  awk -v want="$1" '$2 == want { print $1, ($4 == 1 ? "true" : "false"); exit }' "$listing"
}

current="$(cat @serverFile@ 2>/dev/null || true)"
currentCountry=""
currentSecure=""
if [ -r @exitFile@ ]; then
  read -r currentCountry currentSecure < @exitFile@ || true
fi
if [ -z "$currentCountry" ] && [ -n "$current" ]; then
  read -r currentCountry currentSecure <<< "$(lookup "$current")" || true
fi

countries="${countries:-${currentCountry:-@countries@}}"
secure="${secure:-${currentSecure:-@secure@}}"
if [ "$toggleSecure" -eq 1 ]; then
  if [ "$secure" = true ]; then secure=false; else secure=true; fi
fi

record() {
  printf '%s\n' "$1" > @serverFile@
  printf '%s %s\n' "$2" "$3" > @exitFile@
}

backup="$rundir/backup.conf"
if [ -z "$bootstrap" ] && [ "$list" -eq 0 ]; then
  wg showconf "$iface" > "$backup"
  fwmark="$(wg show "$iface" fwmark)"
fi

healthy() {
  since="$1"
  echo "waiting for handshake" >&2
  for _ in $(seq 1 20); do
    latest="$(wg show "$iface" latest-handshakes | awk '{print $2}' | sort -n | tail -1)"
    if [ "${latest:-0}" -ge "$since" ] && ping -c 1 -W 2 @healthProbe@ >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  return 1
}

entryOf() {
  awk -F '[ =:]+' '/^Endpoint/ { print $2; exit }' "$1" 2>/dev/null || true
}

apply() {
  conf="$rundir/wg.conf"
  echo "generating config for $1" >&2
  shift
  if ! confgen "$@" -no-save @moderateNat@-output "$conf" >/dev/null; then
    return 1
  fi
  picked="$(sed -n 's/^# - Name: //p' "$conf")"
  pickedCountry="$(sed -n 's/^# - Country: //p' "$conf")"
  pickedEntry="$(entryOf "$conf")"
  if [ -n "$bootstrap" ]; then
    install -D -m 600 "$conf" "$bootstrap"
    rm -f "$conf"
    return 0
  fi
  echo "applying $picked" >&2
  started="$(date +%s)"
  wg syncconf "$iface" <(wg-quick strip "$conf")
  if [ "$fwmark" != "off" ]; then
    wg set "$iface" fwmark "$fwmark"
  fi
  if ! healthy "$started"; then
    rm -f "$conf"
    return 1
  fi
  install -D -m 600 "$conf" @bootstrapConf@
  rm -f "$conf"
}


restore() {
  if [ -n "$bootstrap" ]; then
    echo "$1; no config written" >&2
  else
    wg syncconf "$iface" "$backup"
    echo "$1; restored previous peer" >&2
  fi
  exit 1
}

if [ -n "$server" ]; then
  if [ -z "$(lookup "$server")" ]; then
    echo "$server is not an online server" >&2
    exit 1
  fi
  if apply "$server" -server "$server"; then
    record "$picked" "$pickedCountry" "$(lookup "$server" | awk '{ print $2 }')"
    echo "${iface:-bootstrap} -> $picked"
    exit 0
  fi
  restore "$server did not come up"
fi

if [ "$secure" = true ]; then mode="Secure Core"; else mode="ordinary"; fi
echo "picking among $mode servers in $countries, excluding ${current:-none}" >&2
mapfile -t candidates < <(
  awk -v countries="$countries" -v secure="$secure" -v p2p="$p2p" -v current="$current" '
      BEGIN { n = split(countries, cs, ","); for (i = 1; i <= n; i++) want[cs[i]] = 1 }
      !($1 in want) || $2 == current { next }
      secure == "true" && $4 == 1 { print $3, $2, $1; next }
      secure != "true" && $4 == 0 && (p2p != "true" || $5 == 1) { print $3, $2, $1 }' "$listing" \
    | sort -n | awk -v pool="$pool" 'NR <= pool { print $2, $3 }' | shuf
)

if [ "${#candidates[@]}" -eq 0 ]; then
  echo "no other $mode server in $countries" >&2
  exit 1
fi

if [ "$list" -eq 1 ]; then
  printf '%s\n' "${candidates[@]}"
  exit 0
fi

# Proton renames Secure Core logicals between API responses, so they are chosen inside one confgen call.
if [ "$secure" = true ]; then
  exclude="$(entryOf @bootstrapConf@)"
  for _ in "${candidates[@]}"; do
    if apply "Secure Core in $countries" -countries "$countries" -secure-core -exclude-entry "$exclude"; then
      record "$picked" "$pickedCountry" true
      echo "${iface:-bootstrap} -> $picked"
      exit 0
    fi
    [ -n "${pickedEntry:-}" ] || break
    echo "${picked:-the pick} did not come up, trying another" >&2
    exclude="$exclude${exclude:+,}$pickedEntry"
    pickedEntry=""
  done
  restore "no $mode server came up"
fi

for candidate in "${candidates[@]}"; do
  read -r name _ <<< "$candidate"
  if apply "$name" -server "$name"; then
    record "$picked" "$pickedCountry" false
    echo "${iface:-bootstrap} -> $picked"
    exit 0
  fi
  echo "$name did not come up, trying next" >&2
done

restore "no candidate came up"

warn_at=10
saver_at=5
hibernate_at=3
window=180
state=/run/battery-guard
mkdir -p "$state"

notify() {
  systemd-run --quiet --collect --machine=max@ --user "$(command -v notify-send)" -u "$1" -a battery -h string:x-canonical-private-synchronous:battery "$2" "$3" || true
}

bat=$(echo /sys/class/power_supply/BAT*)
[ -d "$bat" ] || exit 0
capacity=$(cat "$bat/capacity")
status=$(cat "$bat/status")
charge=$(cat "$bat/energy_now" 2>/dev/null || cat "$bat/charge_now")
now=$(date +%s)

if [ -f "$state/attempt" ] && [ $((now - $(cat "$state/attempt"))) -lt 120 ]; then
  exit 0
fi

touch "$state/history"
awk -v cutoff=$((now - 2 * window)) '$1 >= cutoff' "$state/history" >"$state/history.new"
echo "$now $charge" >>"$state/history.new"
mv "$state/history.new" "$state/history"

falling=no
if [ "$status" = Discharging ]; then
  falling=yes
else
  read -r at before < <(awk -v cutoff=$((now - window)) '$1 <= cutoff' "$state/history" | tail -n 1) || true
  if [ -n "${at:-}" ] && [ "$charge" -lt "$before" ]; then
    falling=yes
  fi
fi

if [ -f "$state/saver" ] && { [ "$falling" = no ] || [ "$capacity" -gt "$saver_at" ]; }; then
  powerprofilesctl set "$(cat "$state/saver")" || true
  rm -f "$state/saver"
  echo "battery $capacity% and $status; power saver released"
fi
if [ "$falling" = no ] || [ "$capacity" -gt "$warn_at" ]; then
  rm -f "$state/warned"
fi
[ "$falling" = yes ] || exit 0

if [ "$capacity" -le "$hibernate_at" ]; then
  echo "battery $capacity% and $status but falling; hibernating"
  rm -f "$state/history"
  echo "$now" >"$state/attempt"
  exec hibernate-with-room "battery $capacity%"
fi

if [ "$capacity" -le "$saver_at" ]; then
  profile=$(powerprofilesctl get)
  if [ "$profile" != power-saver ]; then
    if [ ! -f "$state/saver" ]; then
      echo "$profile" >"$state/saver"
      notify critical "Battery $capacity%: power saver forced" "Hibernating at $hibernate_at%. Plug in to restore $profile."
    fi
    powerprofilesctl set power-saver
    echo "battery $capacity% and falling; power saver forced over $profile"
  fi
elif [ "$capacity" -le "$warn_at" ] && [ ! -f "$state/warned" ]; then
  touch "$state/warned"
  notify normal "Battery $capacity%" "Power saver is forced at $saver_at%, hibernation at $hibernate_at%."
  echo "battery $capacity% and falling; warned"
fi

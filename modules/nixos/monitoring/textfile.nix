# Textfile collectors feeding node_exporter: sensor names, tailnet peers, wireguard.

{
  config,
  pkgs,
  lib,
  ...
}:

let
  cfg = config.local.monitoring;
  tailscalePeerNames = {
    "100.125.126.78" = "mc VPS";
  };

  collectors = import ./collector-lib.nix { inherit pkgs lib; };
  inherit (collectors)
    textfileDir
    writeCollector
    collectorService
    collectorLoop
    collectorTimer
    ;

  cadenceOverrides = cfg.exporter.scrapeCadenceOverrides;
  overriddenHwmonRegex = lib.concatStringsSep "|" (
    lib.mapAttrsToList (_: override: "(${override.match})") cadenceOverrides
  );
  excludedHwmonRegex = lib.concatStringsSep "|" (
    lib.filter (regex: regex != "") [
      cfg.exporter.hwmonChipExclude
      overriddenHwmonRegex
    ]
  );

  sensorNameTable = pkgs.writeText "sensor-names" (
    lib.concatStringsSep "\n" (lib.mapAttrsToList (key: name: "${key}\t${name}") cfg.sensorNames)
  );

  sensorNames =
    writeCollector "sensor-names"
      [
        pkgs.gawk
        pkgs.gnused
      ]
      ''
        echo '# HELP node_sensor_name Friendly name for a hwmon sensor, keyed by chip name and sensor.'
        echo '# TYPE node_sensor_name gauge'
        for chip in /sys/class/hwmon/hwmon*; do
          chip_name=$(cat "$chip/name" 2>/dev/null) || continue
          for input in "$chip"/*_input; do
            [ -e "$input" ] || continue
            sensor=$(basename "$input" _input)
            name=$(sed -n "s|^$chip_name:$sensor\t||p" ${sensorNameTable} | head -1)
            if [ -z "$name" ] && [ -r "$chip/''${sensor}_label" ]; then
              name=$(cat "$chip/''${sensor}_label")
            fi
            [ -n "$name" ] || name="$chip_name $sensor"
            name=''${name//\\/}
            name=''${name//\"/}
            printf 'node_sensor_name{chip_name="%s",sensor="%s",name="%s"} 1\n' \
              "$chip_name" "$sensor" "$name"
          done
        done | sort -u

        # Drives share the chip name "drivetemp"; node_exporter's per-device label tells them apart.
        echo '# HELP node_sensor_chip Friendly name for a hwmon sensor, keyed by chip and sensor.'
        echo '# TYPE node_sensor_chip gauge'
        echo '# HELP node_drive_bay Controller port a drive is attached to.'
        echo '# TYPE node_drive_bay gauge'
        for chip in /sys/class/hwmon/hwmon*; do
          [ "$(cat "$chip/name" 2>/dev/null)" = drivetemp ] || continue
          block=""
          for candidate in "$chip"/device/block/*; do
            [ -e "$candidate" ] || continue
            block=$(basename "$candidate")
            break
          done
          [ -n "$block" ] || continue
          device=$(readlink -f "$chip/device") || continue
          label=$(printf '%s' "$device" | awk -F/ '{ print $(NF-1) "_" $NF }')
          ata=$(readlink -f "/sys/block/$block" | grep -o 'ata[0-9]*' | head -1)
          bay=$(cat "/sys/class/ata_port/$ata/port_no" 2>/dev/null)
          [ -n "$bay" ] || continue
          for input in "$chip"/temp*_input; do
            [ -e "$input" ] || continue
            sensor=$(basename "$input" _input)
            printf 'node_sensor_chip{chip="%s",sensor="%s",name="HDD bay %s"} 1\n' \
              "$label" "$sensor" "$bay"
          done
          printf 'node_drive_bay{chip="%s",device="%s",bay="%s"} 1\n' \
            "$label" "$block" "$bay"
        done

        echo '# HELP pc_power_tariff_gbp_per_kwh Electricity price used for cost panels.'
        echo '# TYPE pc_power_tariff_gbp_per_kwh gauge'
        echo 'pc_power_tariff_gbp_per_kwh ${toString (cfg.totalPower.tariffPencePerKwh / 100.0)}'
        memory_kib=$(awk '/^MemTotal:/ { print $2 }' /proc/meminfo)
        memory_gib=$(( (memory_kib + 524288) / 1048576 ))
        echo '# HELP pc_memory_capacity_info Installed memory capacity group.'
        echo '# TYPE pc_memory_capacity_info gauge'
        printf 'pc_memory_capacity_info{capacity="%s GiB"} 1\n' "$memory_gib"
      '';

  power = cfg.power;

  diskProfileTable = pkgs.writeText "disk-power-profiles" (
    lib.concatMapStrings (
      profile:
      "${profile.match}\t${toString profile.standbyWatts}\t${toString profile.idleWatts}"
      + "\t${toString profile.activeWatts}\t${toString profile.spinUpWatts}\n"
    ) power.diskProfiles
  );

  diskOverrideTable = pkgs.writeText "disk-power-overrides" (
    lib.concatStrings (
      lib.mapAttrsToList (
        device: disk:
        "${device}\t${toString disk.standbyWatts}\t${toString disk.idleWatts}"
        + "\t${toString disk.activeWatts}\t${toString disk.spinUpWatts}\n"
      ) power.disks
    )
  );

  fanCoefficients = lib.concatStrings (
    lib.mapAttrsToList (
      name: fan:
      lib.optionalString (fan.constantWatts != 0) ''
        printf 'pc_power_fan_constant_watts{fan="%s"} %s\n' ${
          lib.escapeShellArgs [
            name
            (toString fan.constantWatts)
          ]
        }
      ''
      + lib.optionalString (fan.chip != "") (
        let
          labels = ''fan="${name}",chip_name="${fan.chip}",sensor="${fan.sensor}"'';
        in
        ''
          echo 'pc_power_fan_max_watts{${labels}} ${toString fan.wattsAtMaxRpm}'
          echo 'pc_power_fan_max_rpm{${labels}} ${toString fan.maxRpm}'
          echo 'pc_power_fan_exponent{${labels}} ${toString fan.exponent}'
        ''
      )
    ) power.fans
  );

  fixedComponentCoefficients = lib.concatStrings (
    lib.mapAttrsToList (
      name: watts:
      "echo ${lib.escapeShellArg ''pc_power_fixed_component_watts{component="${name}"} ${toString watts}''}\n"
    ) power.fixedComponents
  );

  drivePowerState = ''
    drive_power_state() {
      local device=$1 mode report
      report=$(hdparm -C "/dev/$device" 2>/dev/null || true)
      if printf '%s' "$report" | grep -q 'active/idle'; then
        printf active
        return
      fi
      if printf '%s' "$report" | grep -q 'standby'; then
        printf standby
        return
      fi

      mode=$(cat "/var/lib/smart-health/$device.mode" 2>/dev/null || echo auto)
      if [ "$mode" = sat ]; then
        report=$(smartctl -n standby -j -d sat -i "/dev/$device" 2>/dev/null || true)
      else
        report=$(smartctl -n standby -j -i "/dev/$device" 2>/dev/null || true)
      fi
      if printf '%s' "$report" | jq -e '[.smartctl.messages[]?.string] | any(test("STANDBY"))' >/dev/null 2>&1; then
        printf standby
      elif printf '%s' "$report" | jq -e '.model_name' >/dev/null 2>&1; then
        printf active
      else
        printf unknown
      fi
    }
  '';

  powerModel =
    writeCollector "power-model"
      [
        pkgs.gawk
        pkgs.hdparm
        pkgs.jq
        pkgs.smartmontools
      ]
      ''
        echo '# HELP pc_power_supply_rated_watts Nameplate output of the supply.'
        echo '# TYPE pc_power_supply_rated_watts gauge'
        echo 'pc_power_supply_rated_watts ${toString power.supply.ratedWatts}'
        echo 'pc_power_supply_peak_efficiency ${toString power.supply.peakEfficiency}'
        echo 'pc_power_supply_peak_load_ratio ${toString power.supply.peakLoadRatio}'
        echo 'pc_power_supply_curvature ${toString power.supply.curvature}'
        echo 'pc_power_supply_idle_watts ${toString power.supply.idleWatts}'
        echo 'pc_power_board_watts ${toString power.boardWatts}'
        echo 'pc_power_peripherals_watts ${toString power.peripheralsWatts}'
        ${fixedComponentCoefficients}
        echo 'pc_power_gpu_board_factor ${toString power.gpu.boardFactor}'
        echo 'pc_power_gpu_overhead_watts ${toString power.gpu.overheadWatts}'
        echo 'pc_power_pmic_efficiency ${toString power.pmicEfficiency}'

        ${fanCoefficients}

        ${lib.optionalString power.ram.modelled ''
          memory_gib=$(awk '/^MemTotal:/ { printf "%.4f", $2 / 1048576 }' /proc/meminfo)
          echo '# HELP pc_power_ram_watts Modelled DRAM draw at rest and at full load.'
          echo '# TYPE pc_power_ram_watts gauge'
          awk -v gib="$memory_gib" 'BEGIN {
            printf "pc_power_ram_watts{state=\"idle\"} %.4f\n", gib * ${toString power.ram.wattsPerGiB}
            printf "pc_power_ram_watts{state=\"active\"} %.4f\n", gib * ${toString power.ram.activeWattsPerGiB}
          }'
        ''}

        ${lib.optionalString (power.backlightMaxWatts != 0) ''
          echo 'pc_power_backlight_max_watts ${toString power.backlightMaxWatts}'
          for panel in /sys/class/backlight/*; do
            [ -r "$panel/actual_brightness" ] || continue
            now=$(cat "$panel/actual_brightness")
            full=$(cat "$panel/max_brightness")
            [ "$full" -gt 0 ] || continue
            awk -v now="$now" -v full="$full" -v panel="''${panel##*/}" 'BEGIN {
              printf "pc_backlight_ratio{panel=\"%s\"} %.4f\n", panel, now / full
            }'
          done
        ''}

        echo '# HELP pc_power_disk_watts Modelled draw of a drive in each power state.'
        echo '# TYPE pc_power_disk_watts gauge'
        echo '# HELP pc_disk_standby Whether the drive motor is stopped.'
        echo '# TYPE pc_disk_standby gauge'

        profile_for() {
          local model=$1 class=$2 match standby idle active spinup
          while IFS=$'\t' read -r match standby idle active spinup; do
            case "$match" in
              @*) [ "$match" = "$class" ] || continue ;;
              *) case "$model" in *"$match"*) ;; *) continue ;; esac ;;
            esac
            printf '%s\t%s\t%s\t%s\n' "$standby" "$idle" "$active" "$spinup"
            return 0
          done < ${diskProfileTable}
          return 1
        }

        ${drivePowerState}

        for block in /sys/block/*; do
          device=''${block##*/}
          case "$device" in
            loop* | ram* | zram* | dm-* | md* | sr*) continue ;;
          esac
          [ -e "$block/device" ] || continue

          rotational=$(cat "$block/queue/rotational" 2>/dev/null || echo 0)
          if [ "$rotational" = 1 ]; then
            class=@rotational
          elif [ "''${device#nvme}" != "$device" ]; then
            class=@nvme
          else
            class=@ssd
          fi

          model=$(cat "$block/device/model" 2>/dev/null || true)
          coefficients=$(profile_for "$model" "$class") || continue
          override=$(awk -F'\t' -v d="$device" '$1 == d {
            print $2 "\t" $3 "\t" $4 "\t" $5
          }' ${diskOverrideTable})
          [ -z "$override" ] || coefficients=$override

          IFS=$'\t' read -r standby idle active spinup <<<"$coefficients"
          printf 'pc_power_disk_watts{device="%s",state="standby"} %s\n' "$device" "$standby"
          printf 'pc_power_disk_watts{device="%s",state="idle"} %s\n' "$device" "$idle"
          printf 'pc_power_disk_watts{device="%s",state="active"} %s\n' "$device" "$active"
          printf 'pc_power_disk_watts{device="%s",state="spinup"} %s\n' "$device" "$spinup"

          if [ "$rotational" != 1 ]; then
            printf 'pc_disk_standby{device="%s"} 0\n' "$device"
          else
            case $(drive_power_state "$device") in
              active) printf 'pc_disk_standby{device="%s"} 0\n' "$device" ;;
              standby) printf 'pc_disk_standby{device="%s"} 1\n' "$device" ;;
            esac
          fi
        done
      '';

  piFirmwareMetrics =
    writeCollector "pi-firmware"
      [
        pkgs.raspberrypi-utils
        pkgs.gawk
      ]
      ''
        echo '# TYPE pi_pmic_current_amps gauge'
        echo '# TYPE pi_pmic_voltage_volts gauge'
        vcgencmd pmic_read_adc | awk '
          match($0, /^[[:space:]]*([^[:space:]]+)[[:space:]]+(current|volt)\([0-9]+\)=([0-9.]+)(A|V)$/, fields) {
            rail = fields[1]
            sub(/_[AV]$/, "", rail)
            if (fields[2] == "current")
              printf "pi_pmic_current_amps{rail=\"%s\"} %s\n", rail, fields[3]
            else
              printf "pi_pmic_voltage_volts{rail=\"%s\"} %s\n", rail, fields[3]
          }
        '
        flags=$(vcgencmd get_throttled 2>/dev/null | sed -n 's/.*0x//p')
        [ -n "$flags" ] || flags=0
        value=$((16#$flags))
        for entry in under_voltage:0 frequency_capped:1 throttled:2 soft_temp_limit:3 under_voltage_since_boot:16 frequency_capped_since_boot:17 throttled_since_boot:18 soft_temp_limit_since_boot:19; do
          name=''${entry%%:*}
          bit=''${entry##*:}
          printf 'pi_firmware_flag{flag="%s"} %s\n' "$name" "$(( (value >> bit) & 1 ))"
        done
      '';

  peerNameJq = "(\$names[.TailscaleIPs[0]] // (if .ShareeNode then (((\$status.User[.UserID|tostring].DisplayName // \"shared\") | split(\" \")[0]) + \" .\" + (.TailscaleIPs[0] | split(\".\")[3])) else .HostName end))";

  tailscaleGuestMetrics = writeCollector "tailscale-guests" [ pkgs.jq ] (
    ''
      echo '# TYPE tailscale_guest_peer_rx_bytes_total counter'
      echo '# TYPE tailscale_guest_peer_tx_bytes_total counter'
    ''
    + lib.concatMapStrings (guest: ''
      if status=$(${lib.getExe cfg.tailscaleGuests.${guest}}); then
        jq -r --argjson names ${lib.escapeShellArg (builtins.toJSON tailscalePeerNames)} '. as $status | .Peer[]
               | [${peerNameJq}, .OS, .Relay, (.RxBytes|tostring), (.TxBytes|tostring)] | join("\u001f")' <<<"$status" \
        | while IFS=$'\x1f' read -r peer os relay rx tx; do
            labels="guest=\"${guest}\",peer=\"$peer\",peer_os=\"$os\",relay=\"$relay\""
            printf 'tailscale_guest_peer_rx_bytes_total{%s} %s\n' "$labels" "$rx"
            printf 'tailscale_guest_peer_tx_bytes_total{%s} %s\n' "$labels" "$tx"
          done
      fi
    '') (lib.attrNames cfg.tailscaleGuests)
  );

  tailscaleMetrics =
    writeCollector "tailscale"
      [
        pkgs.tailscale
        pkgs.jq
      ]
      ''
        status=$(tailscale status --json) || exit 0

        echo '# HELP tailscale_peer_rx_bytes_total Bytes received from a peer this session.'
        echo '# TYPE tailscale_peer_rx_bytes_total counter'
        echo '# HELP tailscale_peer_tx_bytes_total Bytes sent to a peer this session.'
        echo '# TYPE tailscale_peer_tx_bytes_total counter'
        echo '# HELP tailscale_peer_online Whether the coordination server reports the peer as up.'
        echo '# TYPE tailscale_peer_online gauge'
        echo '# HELP tailscale_peer_direct Whether traffic to the peer avoids a DERP relay.'
        echo '# TYPE tailscale_peer_direct gauge'
        echo '# HELP tailscale_peer_last_handshake_seconds Unix time of the last wireguard handshake.'
        echo '# TYPE tailscale_peer_last_handshake_seconds gauge'
        echo '# HELP tailscale_peer_shared Whether the peer is shared in from another tailnet.'
        echo '# TYPE tailscale_peer_shared gauge'

        jq -r --argjson names ${lib.escapeShellArg (builtins.toJSON tailscalePeerNames)} '. as $status | .Peer[]
               | .TailscaleIPs[0] as $ip
               | [($names[$ip] // (if .ShareeNode then ((($status.User[.UserID|tostring].DisplayName // "shared") | split(" ")[0]) + " ." + ($ip | split(".")[3])) else .HostName end)), .OS, .Relay, (.Online|tostring),
                  (if .CurAddr == "" then "0" else "1" end),
                  (.RxBytes|tostring), (.TxBytes|tostring),
                  (.LastHandshake // ""), ((.ShareeNode // false)|tostring)] | join("\u001f")' <<<"$status" \
        | while IFS=$'\x1f' read -r peer os relay online direct rx tx handshake shared; do
            labels="peer=\"$peer\",peer_os=\"$os\",relay=\"$relay\""
            printf 'tailscale_peer_rx_bytes_total{%s} %s\n' "$labels" "$rx"
            printf 'tailscale_peer_tx_bytes_total{%s} %s\n' "$labels" "$tx"
            printf 'tailscale_peer_online{%s} %s\n' "$labels" "$([ "$online" = true ] && echo 1 || echo 0)"
            printf 'tailscale_peer_direct{%s} %s\n' "$labels" "$direct"
            printf 'tailscale_peer_shared{%s} %s\n' "$labels" "$([ "$shared" = true ] && echo 1 || echo 0)"
            epoch=0
            case "$handshake" in
              ""|0001-01-01*) ;;
              *) epoch=$(date -d "$handshake" +%s 2>/dev/null || echo 0) ;;
            esac
            printf 'tailscale_peer_last_handshake_seconds{%s} %s\n' "$labels" "$epoch"
          done

        tailscale metrics print 2>/dev/null || true
      '';

  wireguardMetrics =
    writeCollector "wireguard"
      [
        pkgs.wireguard-tools
        pkgs.gawk
        pkgs.nftables
        pkgs.coreutils
        pkgs.findutils
        pkgs.gnused
      ]
      ''
        echo '# HELP wireguard_peer_latest_handshake_seconds Unix time of the last handshake.'
        echo '# TYPE wireguard_peer_latest_handshake_seconds gauge'
        echo '# HELP wireguard_peer_rx_bytes_total Bytes received from the peer.'
        echo '# TYPE wireguard_peer_rx_bytes_total counter'
        echo '# HELP wireguard_peer_tx_bytes_total Bytes sent to the peer.'
        echo '# TYPE wireguard_peer_tx_bytes_total counter'

        wg show all dump 2>/dev/null | awk -F'\t' 'NF >= 9 {
          split($4, endpoint, ":")
          labels = "interface=\"" $1 "\",endpoint=\"" endpoint[1] "\""
          printf "wireguard_peer_latest_handshake_seconds{%s} %s\n", labels, $6
          printf "wireguard_peer_rx_bytes_total{%s} %s\n", labels, $7
          printf "wireguard_peer_tx_bytes_total{%s} %s\n", labels, $8
        }'

        echo '# HELP vpn_tunnel_info The VPN server and exit country an interface is connected to.'
        echo '# TYPE vpn_tunnel_info gauge'
        echo '# HELP vpn_enabled Whether egress through this interface is routed and its tunnel is up.'
        echo '# TYPE vpn_enabled gauge'
        disabled=0
        nft list table inet vpn-disabled >/dev/null 2>&1 && disabled=1
        up=" $(wg show interfaces 2>/dev/null) "
        for iface in $( (wg show interfaces 2>/dev/null | tr ' ' '\n'; find /run/proton -maxdepth 1 -name '*.server' -printf '%f\n' 2>/dev/null | sed 's/\.server$//') | sort -u); do
          [ -n "$iface" ] || continue
          server=$(cat "/run/proton/$iface.server" 2>/dev/null || true)
          exit=''${server%%#*}
          printf 'vpn_tunnel_info{interface="%s",server="%s",country="%s"} 1\n' "$iface" "$server" "''${exit##*-}"
          enabled=1
          [[ "$up" == *" $iface "* ]] || enabled=0
          [ -n "$server" ] && [ "$disabled" = 1 ] && enabled=0
          printf 'vpn_enabled{interface="%s"} %s\n' "$iface" "$enabled"
        done
      '';

  nixBuildMetrics =
    writeCollector "nix-builds"
      [
        pkgs.systemd
        pkgs.jq
      ]
      ''
        echo '# HELP nix_events_24h Nix invocations recorded in this host'"'"'s journal over the last 24 hours.'
        echo '# TYPE nix_events_24h gauge'
        echo '# HELP nix_alertable_failures_24h Failures the observer marked alert-eligible.'
        echo '# TYPE nix_alertable_failures_24h gauge'
        echo '# HELP nix_last_seconds Unix time of the most recent invocation of this event and status.'
        echo '# TYPE nix_last_seconds gauge'
        echo '# HELP nix_last_duration_seconds Duration of the most recent invocation of this event and status.'
        echo '# TYPE nix_last_duration_seconds gauge'

        journalctl -t nix-observer-summary --since -24h -o json --no-pager 2>/dev/null \
          | jq -rs '
              map(
                . as $entry
                | ($entry.MESSAGE | fromjson? // empty)
                | select(.event != null)
                | . + { ts: (($entry.__REALTIME_TIMESTAMP // "0") | tonumber / 1000000) }
              )
              | group_by([.event, .status])
              | map({
                  event: .[0].event,
                  status: .[0].status,
                  count: length,
                  alertable: (map(select(.alert_eligible == true)) | length),
                  last: max_by(.ts),
                })
              | .[]
              | "nix_events_24h{event=\"\(.event)\",status=\"\(.status)\"} \(.count)",
                "nix_alertable_failures_24h{event=\"\(.event)\",status=\"\(.status)\"} \(.alertable)",
                "nix_last_seconds{event=\"\(.event)\",status=\"\(.status)\"} \(.last.ts)",
                "nix_last_duration_seconds{event=\"\(.event)\",status=\"\(.status)\"} \(.last.duration_seconds // 0)"
            '
      '';

  derivationBuildMetrics =
    writeCollector "nix-derivations"
      [
        pkgs.systemd
        pkgs.jq
      ]
      ''
        state=${textfileDir}/nix-derivations.json
        [ -s "$state" ] \
          || journalctl -t nix-observer -n 1 -o json --no-pager 2>/dev/null \
          | jq -s '{cursor: (.[0].__CURSOR // null), counts: {}}' > "$state"
        cursor=$(jq -r '.cursor // empty' "$state")
        window=(--since now)
        [ -z "$cursor" ] || window=(--after-cursor "$cursor")
        host=$(cat /proc/sys/kernel/hostname)

        journalctl -t nix-observer "''${window[@]}" -o json --no-pager 2>/dev/null \
          | jq -s --arg host "$host" --slurpfile previous "$state" '
              def builder:
                if . == $host or . == "" then "local"
                else sub("^[a-z-]+://"; "") | sub("^[^@]*@"; "") | sub("[?:/ ].*$"; "") | sub("-builder$"; "")
                end;
              reduce .[] as $entry ($previous[0];
                .cursor = $entry.__CURSOR
                | ($entry.MESSAGE | fromjson? // {}) as $event
                | if $event.event == "nix_derivation" then
                    .counts[($event.builder // "" | builder) + "\u001f" + ($event.status // "success")] += 1
                  else . end)
            ' > "$state.new" && mv "$state.new" "$state"

        echo '# HELP nix_derivation_builds_total Derivations this host built, by the machine that ran them.'
        echo '# TYPE nix_derivation_builds_total counter'
        jq -r '.counts | to_entries[] | (.key | split("\u001f")) as [$builder, $status]
               | "nix_derivation_builds_total{builder=\"\($builder)\",status=\"\($status)\"} \(.value)"' "$state"
      '';

  fleetSystemMetrics = writeCollector "fleet-system" [ ] ''
    echo '# HELP fleet_system_info Configuration revision of the running system.'
    echo '# TYPE fleet_system_info gauge'
    echo '# HELP fleet_system_activated_seconds Unix time the system profile last switched.'
    echo '# TYPE fleet_system_activated_seconds gauge'
    rev=$(/run/current-system/sw/bin/nixos-version --configuration-revision 2>/dev/null || true)
    printf 'fleet_system_info{rev="%s"} 1\n' "''${rev:-unknown}"
    printf 'fleet_system_activated_seconds %s\n' "$(stat -c %Y /nix/var/nix/profiles/system)"
  '';

  memoryByUnit = writeCollector "memory-by-unit" [ pkgs.findutils pkgs.gawk ] ''
    echo '# HELP node_unit_memory_bytes Memory currently charged to a systemd unit cgroup.'
    echo '# TYPE node_unit_memory_bytes gauge'
    echo '# HELP node_unit_memory_peak_bytes Peak memory charged to a systemd unit cgroup.'
    echo '# TYPE node_unit_memory_peak_bytes gauge'
    echo '# HELP node_unit_cpu_seconds_total CPU time charged to a systemd unit cgroup.'
    echo '# TYPE node_unit_cpu_seconds_total counter'

    {
      find /sys/fs/cgroup/system.slice -mindepth 1 -type d -name '*.service' -printf 'system %p\n' || true
      find /sys/fs/cgroup/user.slice -mindepth 4 -type d \( -name '*.service' -o -name '*.scope' \) \
        -path '*/user@*.service/*' -printf 'user %p\n' || true
      echo "system /sys/fs/cgroup/user.slice"
    } 2> /dev/null | awk '
      function first(path,   line) {
        line = ""
        if ((getline line < path) <= 0) line = ""
        close(path)
        return line
      }
      function usage(path,   line, parts) {
        while ((getline line < path) > 0) {
          split(line, parts, " ")
          if (parts[1] == "usage_usec") { close(path); return parts[2] / 1e6 }
        }
        close(path)
        return 0
      }
      {
        manager = $1
        dir = $2
        name = dir
        sub(/.*\//, "", name)
        current = first(dir "/memory.current")
        if (current == "" || current + 0 == 0) next
        while (sub(/-([0-9]+|[0-9a-f]{8})\.scope$/, ".scope", name)) { }
        sub(/@[0-9a-f]+\.service$/, "@.service", name)
        sub(/^run-[^.]+\./, "run.", name)
        key = manager == "user" ? "unit=\"" name "\",manager=\"user\"" : "unit=\"" name "\""
        if (!(key in mem)) order[++n] = key
        mem[key] += current
        peak = first(dir "/memory.peak")
        if (peak + 0 > top[key]) top[key] = peak + 0
        cpu[key] += usage(dir "/cpu.stat")
      }
      END {
        for (i = 1; i <= n; i++) {
          key = order[i]
          printf "node_unit_memory_bytes{%s} %d\n", key, mem[key]
          if (top[key] > 0) printf "node_unit_memory_peak_bytes{%s} %d\n", key, top[key]
          printf "node_unit_cpu_seconds_total{%s} %.3f\n", key, cpu[key]
        }
      }'
  '';

  wakeSnapshot = "/run/wake-sources.before";

  wakeCounts = pkgs.writeShellScriptBin "wake-counts" ''
    for source in /sys/class/wakeup/*; do
      printf '%s %s\n' "$(< "$source/name")" "$(< "$source/event_count")"
    done
  '';

  # Kernel uptime counts suspended time, so boot time cannot answer how long the host has been awake.
  awakeSince = writeCollector "awake-since" [ pkgs.gawk wakeCounts ] ''
    if [ "''${1:-}" = resume ]; then
      since=$(date +%s)
    else
      since=$(awk '/^btime/ { print $2 }' /proc/stat)
      previous=$(awk '/^node_awake_since_seconds/ { print $2 }' "$out" 2>/dev/null || true)
      if [ -n "$previous" ] && [ "$previous" -gt "$since" ]; then
        since=$previous
        kept=1
      fi
    fi
    echo '# HELP node_awake_since_seconds Unix time of the last boot or resume.'
    echo '# TYPE node_awake_since_seconds gauge'
    printf 'node_awake_since_seconds %s\n' "$since"
    source="" irq=""
    if [ "''${1:-}" = resume ]; then
      irq=$(cat /sys/power/pm_wakeup_irq 2>/dev/null || true)
      [ -n "$irq" ] && irq=$(cat "/sys/kernel/irq/$irq/actions" 2>/dev/null || echo "$irq")
      if [ -r ${wakeSnapshot} ]; then
        source=$(wake-counts | awk 'NR == FNR { before[$1] = $2; next } $2 - before[$1] > best { best = $2 - before[$1]; name = $1 } END { print name }' ${wakeSnapshot} -)
      fi
    elif [ -n "''${kept:-}" ]; then
      source=$(awk -F '"' '/^node_wake_source_info/ { print $2 }' "$out" 2>/dev/null || true)
      irq=$(awk -F '"' '/^node_wake_source_info/ { print $4 }' "$out" 2>/dev/null || true)
    fi
    if [ -n "$source$irq" ]; then
      echo '# HELP node_wake_source_info The wakeup source with the most events across the last sleep, and the wake irq handler.'
      echo '# TYPE node_wake_source_info gauge'
      printf 'node_wake_source_info{source="%s",irq="%s"} 1\n' "$source" "$irq"
    fi
  '';

  hwmonOverrideCollector =
    name: override:
    writeCollector "hwmon-${name}"
      [
        pkgs.gawk
        pkgs.gnugrep
        pkgs.hdparm
        pkgs.jq
        pkgs.smartmontools
      ]
      ''
        echo '# HELP node_hwmon_temp_celsius Hardware monitor for temperature (input)'
        echo '# TYPE node_hwmon_temp_celsius gauge'
        echo '# HELP node_hwmon_in_volts Hardware monitor for voltage (input)'
        echo '# TYPE node_hwmon_in_volts gauge'
        echo '# HELP node_hwmon_curr_amps Hardware monitor for current (input)'
        echo '# TYPE node_hwmon_curr_amps gauge'
        echo '# HELP node_hwmon_power_watt Hardware monitor for power usage in watts (input)'
        echo '# TYPE node_hwmon_power_watt gauge'
        echo '# HELP node_hwmon_fan_rpm Hardware monitor for fan revolutions per minute (input)'
        echo '# TYPE node_hwmon_fan_rpm gauge'
        echo '# HELP node_hwmon_chip_names Annotation metric for human-readable chip names'
        echo '# TYPE node_hwmon_chip_names gauge'
        ${drivePowerState}
        for chip in /sys/class/hwmon/hwmon*; do
          chip_name=$(tr '[:upper:]' '[:lower:]' < "$chip/name" 2>/dev/null | tr -c 'a-z0-9:_\n' '_') || continue
          device=$(readlink -f "$chip/device") || continue
          label=$(printf '%s' "$device" | awk -F/ '{ print tolower($(NF-1) "_" $NF) }' | tr -c 'a-z0-9:_\n' '_')
          printf '%s\n' "$label" | grep -Eq -- ${lib.escapeShellArg override.match} || continue

          ${lib.optionalString override.onlyWhenActive ''
            block=""
            for candidate in "$chip"/device/block/*; do
              [ -e "$candidate" ] || continue
              block=$(basename "$candidate")
              break
            done
            [ -n "$block" ] || continue
            [ "$(drive_power_state "$block")" = active ] || continue
          ''}

          printf 'node_hwmon_chip_names{chip="%s",chip_name="%s"} 1\n' "$label" "$chip_name"
          for input in "$chip"/*_input; do
            [ -e "$input" ] || continue
            sensor=$(basename "$input" _input)
            case "$sensor" in
              temp*) metric=node_hwmon_temp_celsius scale=1000 ;;
              in*) metric=node_hwmon_in_volts scale=1000 ;;
              curr*) metric=node_hwmon_curr_amps scale=1000 ;;
              power*) metric=node_hwmon_power_watt scale=1000000 ;;
              fan*) metric=node_hwmon_fan_rpm scale=1 ;;
              *) continue ;;
            esac
            read -r raw < "$input" || continue
            printf '%s\n' "$raw" | grep -Eq '^-?[0-9]+$' || continue
            printf '%s{chip="%s",sensor="%s"} %s\n' \
              "$metric" "$label" "$sensor" "$(awk -v r="$raw" -v s="$scale" 'BEGIN { printf "%.6g", r / s }')"
          done
        done
      '';

  cadenceOverrideServices = lib.mapAttrs' (
    name: override:
    lib.nameValuePair "textfile-hwmon-${name}" (
      lib.mkMerge [
        (collectorService (hwmonOverrideCollector name override))
        {
          description = "Publish ${name} hwmon metrics at an overridden cadence";
          wantedBy = [ "multi-user.target" ];
          after = [ "systemd-modules-load.service" ];
        }
      ]
    )
  ) cadenceOverrides;

  cadenceOverrideTimers = lib.mapAttrs' (
    name: override: lib.nameValuePair "textfile-hwmon-${name}" (collectorTimer override.interval)
  ) cadenceOverrides;

  hasWireguard = config.networking.wg-quick.interfaces != { };
in

{
  config = lib.mkIf cfg.exporter.enable (
    lib.mkMerge [
      {
        systemd.tmpfiles.rules = [
          "d ${textfileDir} 0755 root root -"
        ]
        ++ map (name: "r ${textfileDir}/${name}.prom") (
          lib.filter (name: !(config.systemd.services ? "textfile-${name}")) [
            "power-model"
            "tailscale"
            "wireguard"
            "pi-firmware"
          ]
        );

        services.prometheus.exporters.node.extraFlags = [
          "--collector.textfile.directory=${textfileDir}"
          "--collector.vmstat.fields=^(oom_kill|pgpg|pswp|pg.*fault|workingset_.*|pgscan.*|pgsteal.*).*"
        ]
        ++ lib.optional (excludedHwmonRegex != "") "--collector.hwmon.chip-exclude=${excludedHwmonRegex}";

        systemd.services.textfile-awake-since = lib.mkMerge [
          (collectorService awakeSince)
          {
            description = "Publish the last boot or resume time";
            wantedBy = [ "multi-user.target" ];
          }
        ];

        environment.etc."systemd/system-sleep/textfile-awake-since" = {
          mode = "0755";
          source = pkgs.writeShellScript "textfile-awake-since-sleep" ''
            if [ "$1" = pre ]; then
              ${wakeCounts}/bin/wake-counts > ${wakeSnapshot}
            fi
            if [ "$1" = post ]; then
              ${lib.getExe awakeSince} resume
            fi
            exit 0
          '';
        };

        systemd.services.textfile-sensor-names = lib.mkMerge [
          (collectorService sensorNames)
          {
            description = "Publish friendly hwmon sensor names";
            wantedBy = [ "multi-user.target" ];
            after = [ "systemd-modules-load.service" ];
            restartTriggers = [ sensorNameTable ];
          }
        ];

        systemd.services.textfile-power-model = lib.mkIf power.enable (
          lib.mkMerge [
            (collectorService powerModel)
            {
              description = "Publish power model coefficients and drive standby state";
              wantedBy = [ "multi-user.target" ];
              restartTriggers = [
                diskProfileTable
                diskOverrideTable
              ];
            }
          ]
        );

        systemd.timers.textfile-power-model = lib.mkIf power.enable (collectorTimer "5s");

        systemd.services.textfile-tailscale = lib.mkIf config.services.tailscale.enable (
          lib.mkMerge [
            (collectorService tailscaleMetrics)
            { description = "Publish per-peer tailnet traffic and reachability"; }
          ]
        );

        systemd.timers.textfile-tailscale = lib.mkIf config.services.tailscale.enable (collectorTimer "5s");

        systemd.services.textfile-tailscale-guests = lib.mkIf (cfg.tailscaleGuests != { }) (
          lib.mkMerge [
            (collectorService tailscaleGuestMetrics)
            { description = "Publish per-peer tailnet traffic seen by guests"; }
          ]
        );

        systemd.timers.textfile-tailscale-guests = lib.mkIf (cfg.tailscaleGuests != { }) (
          collectorTimer "15s"
        );

        systemd.services.textfile-wireguard = lib.mkIf hasWireguard (
          lib.mkMerge [
            (collectorService wireguardMetrics)
            { description = "Publish wireguard handshake age and byte counters"; }
          ]
        );

        systemd.timers.textfile-wireguard = lib.mkIf hasWireguard (collectorTimer "5s");

        systemd.services.textfile-pi-firmware = lib.mkIf cfg.piFirmware.enable (
          lib.mkMerge [
            (collectorLoop piFirmwareMetrics 1)
            { description = "Publish Raspberry Pi firmware and PMIC telemetry"; }
          ]
        );

        systemd.services.textfile-memory-by-unit = lib.mkMerge [
          (collectorService memoryByUnit)
          { description = "Publish per-unit memory from the systemd cgroup hierarchy"; }
        ];

        systemd.timers.textfile-memory-by-unit = collectorTimer "15s";

        systemd.services.textfile-nix-builds = lib.mkMerge [
          (collectorService nixBuildMetrics)
          { description = "Publish Nix build outcomes from the local journal"; }
        ];

        systemd.timers.textfile-nix-builds = collectorTimer "60s";

        systemd.services.textfile-nix-derivations = lib.mkMerge [
          (collectorService derivationBuildMetrics)
          { description = "Count derivations built per builder from the observer journal"; }
        ];

        systemd.timers.textfile-nix-derivations = collectorTimer "30s";

        systemd.services.textfile-fleet-system = lib.mkMerge [
          (collectorService fleetSystemMetrics)
          { description = "Publish the running configuration revision"; }
        ];

        systemd.timers.textfile-fleet-system = collectorTimer "30s";
      }
      {
        systemd.services = cadenceOverrideServices;
        systemd.timers = cadenceOverrideTimers;
      }
    ]
  );
}

# Fleet power actions: wake, sleep, reboot and shut down any host or guest VM from any member.

{
  config,
  pkgs,
  lib,
  facts,
  ...
}:

let
  selfName = config.networking.hostName;
  guests = lib.filterAttrs (_: f: f ? guestOf) facts;

  guestCase = name: f: ''
    ${name}) guestOf=${f.guestOf} ;;
  '';

  sleepCase = name: f: ''
    ${name}) sleepVerb=${f.sleep} ;;
  '';

  forcers = lib.filterAttrs (_: f: f ? forces) facts;
  forceCase = host: ''
    ${host}) forcer=${
      lib.head (
        lib.mapAttrsToList (_: f: f.tailscale) (lib.filterAttrs (_: f: lib.elem host f.forces) forcers)
      )
    } ;;
  '';

  idle = lib.attrByPath [ "local" "power" "idle" ] null config;
  autosuspends = idle != null && idle.policy == "autosuspend";

  holdDetail = pkgs.writeShellApplication {
    name = "hold-detail";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.iproute2
      pkgs.glibc.bin
    ];
    text = ''
      reason=$*
      if [[ "$reason" =~ ^Command\ ([^ ]+).*\ succeeded$ ]]; then
        head -n 1 "/run/autosuspend-hold/''${BASH_REMATCH[1]##*/}" 2>/dev/null || true
      elif [[ "$reason" =~ ^Ports\ \[([0-9,\ ]+)\]\ are\ connected ]]; then
        peers=""
        for port in ''${BASH_REMATCH[1]//,/ }; do
          for address in $(ss -Htn state established "( sport = :$port )" | awk '{ sub(/:[0-9]+$/, "", $4); gsub(/[][]/, "", $4); print $4 }' | sort -u); do
            name=$(getent hosts "$address" | awk '{ print $2; exit }')
            peers="$peers ''${name:-$address}:$port"
          done
        done
        echo "''${peers# }"
      else
        echo "$reason"
      fi
    '';
  };

  autosuspendCountdown = pkgs.writeShellApplication {
    name = "autosuspend-countdown";
    runtimeInputs = [
      config.systemd.package
      pkgs.gawk
      pkgs.coreutils
      holdDetail
    ];
    text = ''
      out=/var/lib/node-exporter-textfile/autosuspend.prom
      journalctl --follow --lines 40 --output short-unix --unit autosuspend.service \
        | awk -v out="$out" -v idle=${toString (idle.autosuspend.idleMinutes * 60)} '
          function emit(   tmp, check) {
            tmp = out ".tmp"
            print "autosuspend_idle_time_seconds " idle > tmp
            printf "autosuspend_idle_since_seconds %d\n", since > tmp
            printf "autosuspend_checked_seconds %d\n", checked > tmp
            for (check in held) print "autosuspend_held{check=\"" check "\",detail=\"" held[check] "\"} 1" > tmp
            close(tmp)
            system("mv " tmp " " out)
          }
          BEGIN { since = 0; checked = 0 }
          /Starting new check iteration/ { delete held; checked = $1 + 0 }
          match($0, /Check [A-Za-z0-9_]+ matched/) {
            check = substr($0, RSTART + 6, RLENGTH - 14)
            reason = $0
            sub(/.* Reason: /, "", reason)
            gsub(/\047/, "", reason)
            detail = ""
            command = "hold-detail \047" reason "\047"
            command | getline detail
            close(command)
            gsub(/["\\]/, "", detail)
            held[check] = substr(detail, 1, 80)
          }
          /System is active/ { since = 0; emit() }
          /System is idle since/ { if (since == 0) since = $1 + 0; delete held; emit() }
        '
    '';
  };

  fleetPower = pkgs.writeShellApplication {
    name = "fleet-power";
    runtimeInputs = [
      config.local.wake.package
      config.systemd.package
      pkgs.openssh
      pkgs.coreutils
      pkgs.curl
      pkgs.jq
    ];
    text = ''
      action=''${1:?usage: fleet-power wake|sleep|reboot|force-reboot|shutdown|sync-parity|approve-parity|cancel HOST [PID]}
      host=''${2:?usage: fleet-power wake|sleep|reboot|force-reboot|shutdown|sync-parity|approve-parity|cancel HOST [PID]}
      self=$(< /proc/sys/kernel/hostname)

      guestOf=""
      case "$host" in
        ${lib.concatStrings (lib.mapAttrsToList guestCase guests)}
        *) ;;
      esac

      sleepVerb=suspend
      case "$host" in
        ${lib.concatStrings (lib.mapAttrsToList sleepCase (lib.filterAttrs (_: f: f ? sleep) facts))}
        *) ;;
      esac

      on() {
        local target=$1
        shift
        if [ "$target" = "$self" ]; then
          bash -c "$*"
        else
          ssh -o BatchMode=yes -o ConnectTimeout=5 "$target" "$*"
        fi
      }

      [ "$action" = wake ] && WAKE_REASON="fleet menu" exec wake-peer "$host"

      case "$action" in
        sync-parity) parityUnit=nas-snapraid-sync ;;
        approve-parity) parityUnit=nas-snapraid-sync-approved ;;
        *) parityUnit="" ;;
      esac
      if [ -n "$parityUnit" ]; then
        on "$host" "systemctl start --no-block $parityUnit.service"
        exit
      fi

      if [ "$action" = cancel ]; then
        pid=''${3:?usage: fleet-power cancel HOST PID}
        [[ "$pid" =~ ^[0-9]+$ ]] || { echo "not a pid: $pid" >&2; exit 2; }
        on "$host" "grep -qa nix-observer /proc/$pid/cmdline 2>/dev/null || { echo 'that build has already ended' >&2; exit 1; }; kill -INT $pid 2>/dev/null || sudo -n kill -INT $pid"
        exit
      fi

      if [ "$action" = force-reboot ]; then
        forcer=""
        case "$host" in
          ${lib.concatStrings (
            map forceCase (lib.unique (lib.concatMap (f: f.forces) (lib.attrValues forcers)))
          )}
          *) ;;
        esac
        [ -n "$forcer" ] || { echo "$host has no hard power control" >&2; exit 2; }
        reply=$(curl -fsS -m 10 -X POST "http://$forcer/force-off/$host") || { echo "waker $forcer is unreachable" >&2; exit 1; }
        [ "$reply" = "forcing off" ] || { echo "waker refused: $reply" >&2; exit 1; }
        health='{}'
        for _ in $(seq 60); do
          sleep 1
          health=$(curl -fsS -m 5 "http://$forcer/health") || continue
          [ "$(jq -r .forcing <<< "$health")" = false ] && break
        done
        [ "$(jq -r .pi_alive <<< "$health")" = false ] || { echo "$host still has power after the hold" >&2; exit 1; }
        sleep 3
        WAKE_REASON="fleet menu: force reboot" exec wake-peer "$host"
      fi

      if [ -n "$guestOf" ]; then
        virsh="virsh -c qemu:///system"
        case "$action" in
          shutdown) command="[ \"\$($virsh domstate $host)\" != paused ] || $virsh resume $host; $virsh shutdown $host" ;;
          reboot) command="$virsh reboot $host" ;;
          sleep) command="$virsh suspend $host" ;;
          *) echo "unknown action $action" >&2; exit 2 ;;
        esac
        on "$guestOf" "$command"
        exit
      fi

      case "$action" in
        shutdown) verb=poweroff ;;
        reboot) verb=reboot ;;
        sleep) verb=$sleepVerb ;;
        *) echo "unknown action $action" >&2; exit 2 ;;
      esac

      if [ "$host" = "$self" ]; then
        exec systemctl "$verb"
      fi
      on "$host" true || { echo "$host is unreachable" >&2; exit 1; }
      status=0
      on "$host" "systemctl $verb" || status=$?
      [ "$status" = 255 ] && exit 0
      exit "$status"
    '';
  };
in

{
  local.wake.peers = lib.mapAttrs (_: f: {
    inherit (f) guestOf;
    timeoutSeconds = 150;
  }) (lib.filterAttrs (name: _: name != selfName) guests);

  environment.systemPackages = [ fleetPower ];

  security.polkit.enable = true;
  security.polkit.extraConfig = ''
    polkit.addRule(function (action, subject) {
      var power = [
        "org.freedesktop.login1.power-off",
        "org.freedesktop.login1.power-off-multiple-sessions",
        "org.freedesktop.login1.reboot",
        "org.freedesktop.login1.reboot-multiple-sessions",
        "org.freedesktop.login1.suspend",
        "org.freedesktop.login1.suspend-multiple-sessions"
      ];
      if (power.indexOf(action.id) >= 0 && subject.user == "max") {
        return polkit.Result.YES;
      }
    });
  '';

  systemd.services.autosuspend-countdown = lib.mkIf autosuspends {
    description = "Publish the autosuspend idle countdown";
    wantedBy = [ "multi-user.target" ];
    after = [ "autosuspend.service" ];
    serviceConfig = {
      ExecStart = lib.getExe autosuspendCountdown;
      Restart = "always";
      RestartSec = "10s";
    };
  };
}

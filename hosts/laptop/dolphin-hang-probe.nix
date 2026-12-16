# Logs where a Dolphin thread blocks in the kernel for two seconds or more.

{ pkgs, ... }:

{
  systemd.services.dolphin-hang-probe = {
    description = "Log the kernel stack of Dolphin threads stuck in uninterruptible sleep";
    wantedBy = [ "multi-user.target" ];
    path = [
      pkgs.coreutils
      pkgs.procps
    ];
    serviceConfig = {
      Nice = 10;
      Restart = "always";
      RestartSec = 5;
    };
    script = ''
      declare -A since logged
      while true; do
        pids=$(pgrep -x dolphin || true)
        if [ -z "$pids" ]; then
          since=() logged=()
          sleep 10
          continue
        fi
        now=$(date +%s)
        declare -A seen=()
        for pid in $pids; do
          for task in /proc/"$pid"/task/*; do
            read -r line < "$task/stat" 2>/dev/null || continue
            rest=''${line##*) }
            [ "''${rest%% *}" = D ] || continue
            seen[$task]=1
            : "''${since[$task]:=$now}"
            if [ $((now - since[$task])) -ge 2 ] && [ -z "''${logged[$task]:-}" ]; then
              logged[$task]=1
              {
                echo "dolphin $pid thread $(< "$task/comm") blocked $((now - since[$task]))s in $(< "$task/wchan")"
                echo "syscall: $(< "$task/syscall")"
                sed 's/^/  /' "$task/stack"
              } 2>/dev/null | systemd-cat -t dolphin-hang -p warning
            fi
          done
        done
        for task in "''${!since[@]}"; do
          if [ -z "''${seen[$task]:-}" ]; then
            if [ -n "''${logged[$task]:-}" ]; then
              echo "$task unblocked after $((now - since[$task]))s" | systemd-cat -t dolphin-hang -p warning
            fi
            unset "since[$task]" "logged[$task]"
          fi
        done
        unset seen
        sleep 1
      done
    '';
  };
}

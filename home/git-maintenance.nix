# Scheduled, throttled git maintenance in place of git's per-command auto maintenance.

{ config, pkgs, ... }:

let
  home = config.home.homeDirectory;

  sweep = pkgs.writeShellApplication {
    name = "git-maintenance-sweep";
    runtimeInputs = [
      pkgs.git
      pkgs.findutils
      pkgs.util-linux
      pkgs.coreutils
    ];
    text = ''
      schedule=$1
      shift
      exec 9>"''${XDG_RUNTIME_DIR:-/tmp}/git-maintenance-sweep.lock"
      if ! flock -n 9; then
        echo "another sweep is running"
        exit 0
      fi
      roots=()
      for root in "$@"; do
        [ -d "$root" ] && roots+=("$root")
      done
      {
        git config --global --get-all maintenance.repo || true
        if [ ''${#roots[@]} -gt 0 ]; then
          find "''${roots[@]}" -xdev -maxdepth 5 \
            \( -name node_modules -o -name .direnv -o -name _build -o -name target \
               -o -name dist-newstyle -o -name .lake -o -name .cache -o -name worktrees \) -prune \
            -o -type d -name .git -prune -printf '%h\n'
        fi
      } | sort -u | while read -r repo; do
        [ -d "$repo/.git/objects" ] || continue
        [ -e "$repo/.git/ledger" ] && continue
        [ -e "$repo/.git/ledger-partial" ] && continue
        echo "== $repo"
        git -C "$repo" -c pack.threads=2 -c pack.windowMemory=256m \
          maintenance run --schedule="$schedule" --no-detach --quiet \
          || echo "maintenance failed in $repo"
      done
    '';
  };

  roots = [
    "${home}/src"
    "${home}/part-iii"
    "${home}/Hazel"
    "${home}/hazel"
    "${home}/Jobs"
    "${home}/.config/nix"
  ];

  unit = schedule: calendar: {
    services."git-maintenance-${schedule}" = {
      Unit = {
        Description = "Git maintenance, ${schedule} tasks, every repo in turn";
        ConditionACPower = true;
      };
      Service = {
        Type = "oneshot";
        ExecStart = "${sweep}/bin/git-maintenance-sweep ${schedule} ${toString roots}";
        Nice = 19;
        CPUSchedulingPolicy = "idle";
        IOSchedulingClass = "idle";
        MemoryHigh = "1G";
        MemoryMax = "2G";
        MemorySwapMax = "256M";
      };
    };
    timers."git-maintenance-${schedule}" = {
      Unit.Description = "Git maintenance, ${schedule}";
      Timer = {
        OnCalendar = calendar;
        Persistent = true;
        RandomizedDelaySec = "1h";
      };
      Install.WantedBy = [ "timers.target" ];
    };
  };

  daily = unit "daily" "*-*-* 03:00";
  weekly = unit "weekly" "Sun *-*-* 04:00";
in
{
  # git 2.54 deletes objects/maintenance.lock when --detach forks, so auto runs stack without bound.
  programs.git.settings.maintenance = {
    auto = false;
    strategy = "geometric";
  };

  home.packages = [ sweep ];

  systemd.user.services = daily.services // weekly.services;
  systemd.user.timers = daily.timers // weekly.timers;
}

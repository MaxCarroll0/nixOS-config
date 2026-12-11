# Daily upgrade of the running revision to origin's inputs, staged session-safe, with a reboot check.

{
  config,
  pkgs,
  lib,
  ...
}:

let
  cfg = config.local.upgrade;
  flakePath = "/home/max/.config/nix";
  collectors = import ./monitoring/collector-lib.nix { inherit pkgs lib; };

  mkUpgrade =
    name: env:
    pkgs.writeShellApplication {
      inherit name;
      runtimeEnv = {
        UPGRADE_FLAKE = flakePath;
      }
      // env;
      runtimeInputs = [
        config.nix.package
        config.local.wake.package
        pkgs.coreutils
        pkgs.git
        pkgs.gnugrep
        pkgs.jq
        pkgs.openssh
        pkgs.util-linux
      ];
      text = builtins.readFile ./deploy/claim.sh + builtins.readFile ./upgrade/upgrade.sh;
    };

  upgrade = mkUpgrade "nixos-upgrade-running" {
    UPGRADE_HOST = config.networking.hostName;
    UPGRADE_SESSION_SAFE = if cfg.sessionSafe then "1" else "0";
  };

  pushUpgrade =
    host:
    mkUpgrade "nixos-upgrade-push-${host}" {
      UPGRADE_HOST = host;
      UPGRADE_REMOTE = "1";
      UPGRADE_SESSION_SAFE = "0";
    };

  applyPushed = pkgs.writeShellApplication {
    name = "upgrade-apply";
    runtimeInputs = [
      config.nix.package
      pkgs.coreutils
    ];
    text = ''
      system=/nix/store/$1
      [ -x "$system/bin/switch-to-configuration" ] || { echo "$system is not a system" >&2; exit 1; }
      [[ "$1" == *-nixos-system-${config.networking.hostName}-* ]] || { echo "$system is not for ${config.networking.hostName}" >&2; exit 1; }
      confirm=/run/upgrade-apply/$1
      previous=$(readlink -f /run/current-system)
      rm -f "$confirm"
      rollback() {
        echo "<3>$1; rolling back to $previous"
        nix-env -p /nix/var/nix/profiles/system --set "$previous"
        "$previous/bin/switch-to-configuration" switch
        exit 1
      }
      nix-env -p /nix/var/nix/profiles/system --set "$system"
      "$system/bin/switch-to-configuration" switch || rollback "the switch failed"
      for _ in $(seq 180); do
        if [ -e "$confirm" ]; then
          rm -f "$confirm"
          echo "the pusher confirmed it still reaches this host"
          exit 0
        fi
        sleep 1
      done
      rollback "no confirmation from the pusher within 3 minutes"
    '';
  };

  rebootNeeded = pkgs.writeShellApplication {
    name = "reboot-needed";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.diffutils
    ];
    text = builtins.readFile ./upgrade/reboot-needed.sh;
  };

  applyStaged = pkgs.writeShellApplication {
    name = "apply-staged-system";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gawk
      pkgs.gnugrep
      pkgs.systemd
    ];
    text = builtins.readFile ./upgrade/apply-staged.sh;
  };

  rebootMetric = collectors.writeCollector "reboot-required" [ ] ''
    ${lib.getExe rebootNeeded} --metric
  '';
in
{
  options.local.upgrade = {
    sessionSafe = lib.mkOption {
      type = lib.types.bool;
      default = config.services.displayManager.sddm.enable;
      description = "Whether upgrades that restart systemd or user units are staged for the next lock, sleep or logout instead of switched live.";
    };
    rebootWhenNeeded = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "Sun *-*-* 05:00:00";
      description = "OnCalendar time to reboot when reboot-needed reports a staged kernel, initrd or generation; null never reboots.";
    };
    pushTo = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Hosts this machine evaluates, builds and switches to origin's newest lock whenever it is awake; empty pushes to none.";
    };
    pushed = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Whether max may switch this host to a pushed system through upgrade-apply@STOREPATH.service.";
    };
  };

  config = lib.mkMerge [
    {
      environment.systemPackages = [ rebootNeeded ];
    }

    (lib.mkIf config.system.autoUpgrade.enable {
      system.autoUpgrade = {
        allowReboot = false;
        flake = "git+file://${flakePath}";
        dates = "daily";
        randomizedDelaySec = "45min";
      };

      systemd.services.nixos-upgrade = {
        script = lib.mkForce "exec ${lib.getExe upgrade}";
        serviceConfig = {
          StateDirectory = "nixos-upgrade";
          MemoryHigh = "3G";
          CPUWeight = "idle";
        };
      };
    })

    (lib.mkIf cfg.sessionSafe {
      systemd.services.apply-staged-system = {
        description = "Switch to a staged system once no graphical session is open";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe applyStaged;
        };
      };

      systemd.services.apply-staged-on-lock = {
        description = "Switch to a staged upgrade while the screen is locked";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${lib.getExe applyStaged} --now locked";
        };
      };

      systemd.services.apply-staged-before-sleep = {
        description = "Switch to a staged upgrade before sleeping";
        wantedBy = [ "sleep.target" ];
        before = [ "sleep.target" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${lib.getExe applyStaged} --now sleeping";
          TimeoutStartSec = "3min";
        };
      };

      systemd.user.paths.apply-staged-on-lock = {
        description = "Watch the screen lock flag";
        wantedBy = [ "graphical-session.target" ];
        partOf = [ "graphical-session.target" ];
        pathConfig.PathChanged = "%t/caelestia-locked";
      };

      systemd.user.services.apply-staged-on-lock = {
        description = "Apply a staged upgrade when the screen locks";
        unitConfig.ConditionPathExists = "%t/caelestia-locked";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${pkgs.systemd}/bin/systemctl start --no-block apply-staged-on-lock.service";
        };
      };

      systemd.user.services.apply-staged-at-logout = {
        description = "Apply a staged system when the graphical session ends";
        wantedBy = [ "graphical-session.target" ];
        partOf = [ "graphical-session.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${pkgs.coreutils}/bin/true";
          ExecStop = "${pkgs.systemd}/bin/systemctl start --no-block apply-staged-system.service";
        };
      };

      security.polkit.extraConfig = ''
        polkit.addRule(function(action, subject) {
          if (action.id == "org.freedesktop.systemd1.manage-units"
              && (action.lookup("unit") == "apply-staged-system.service"
                  || action.lookup("unit") == "apply-staged-on-lock.service")
              && action.lookup("verb") == "start"
              && subject.user == "max") {
            return polkit.Result.YES;
          }
        });
      '';
    })

    (lib.mkIf (cfg.pushTo != [ ]) {
      systemd.services = lib.listToAttrs (
        map (
          host:
          lib.nameValuePair "nixos-upgrade-push-${host}" {
            description = "Build origin's newest lock for ${host} and switch it there";
            wants = [ "network-online.target" ];
            after = [ "network-online.target" ];
            restartIfChanged = false;
            environment.NIX_OBSERVER_PLAIN = "1";
            serviceConfig = {
              Type = "oneshot";
              StateDirectory = "nixos-upgrade-push-${host}";
              ExecStart = lib.getExe (pushUpgrade host);
              CPUWeight = "idle";
            };
          }
        ) cfg.pushTo
      );
      systemd.timers = lib.listToAttrs (
        map (
          host:
          lib.nameValuePair "nixos-upgrade-push-${host}" {
            wantedBy = [ "timers.target" ];
            timerConfig = {
              OnCalendar = "hourly";
              Persistent = true;
            };
          }
        ) cfg.pushTo
      );
    })

    (lib.mkIf cfg.pushed {
      systemd.services."upgrade-apply@" = {
        description = "Switch to the pushed system %i";
        restartIfChanged = false;
        stopIfChanged = false;
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${lib.getExe applyPushed} %i";
          TimeoutStartSec = "30min";
        };
      };

      systemd.tmpfiles.rules = [ "d /run/upgrade-apply 0755 max - -" ];

      security.polkit.extraConfig = ''
        polkit.addRule(function(action, subject) {
          if (action.id == "org.freedesktop.systemd1.manage-units"
              && action.lookup("unit").indexOf("upgrade-apply@") == 0
              && action.lookup("verb") == "start"
              && subject.user == "max") {
            return polkit.Result.YES;
          }
        });
      '';
    })

    (lib.mkIf (cfg.rebootWhenNeeded != null) {
      systemd.services.reboot-when-needed = {
        description = "Reboot into a staged kernel or generation";
        serviceConfig = {
          Type = "oneshot";
          ExecCondition = lib.getExe rebootNeeded;
          ExecStart = "${pkgs.systemd}/bin/systemctl reboot";
        };
      };
      systemd.timers.reboot-when-needed = {
        wantedBy = [ "timers.target" ];
        timerConfig.OnCalendar = cfg.rebootWhenNeeded;
      };
    })

    (lib.mkIf (config.local.monitoring.exporter.enable or false) {
      systemd.services.textfile-reboot-required = collectors.collectorService rebootMetric;
      systemd.timers.textfile-reboot-required = collectors.collectorTimer "5min";
    })
  ];
}

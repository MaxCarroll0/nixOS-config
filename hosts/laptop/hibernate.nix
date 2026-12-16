# Battery guard and power key, both hibernating onto a swapfile created for that one hibernation.

{ config, pkgs, ... }:

let
  swap = "/var/lib/hibernate-room/swapfile";

  hibernateWithRoom = pkgs.writeShellApplication {
    name = "hibernate-with-room";
    runtimeInputs = with pkgs; [
      coreutils
      e2fsprogs
      gawk
      gnugrep
      kbd
      util-linux
      systemd
    ];
    text = builtins.readFile ./hibernate-with-room.sh;
  };

  release = pkgs.writeShellApplication {
    name = "hibernate-room-release";
    runtimeInputs = with pkgs; [
      coreutils
      gnugrep
      kbd
      util-linux
    ];
    text = ''
      if [ -f /run/hibernate-room/printk ]; then
        cat /run/hibernate-room/printk > /proc/sys/kernel/printk
        rm -f /run/hibernate-room/printk
      fi
      if [ -f /run/hibernate-room/vt ]; then
        timeout 5 chvt "$(cat /run/hibernate-room/vt)" || echo "console switch back timed out" >&2
        rm -f /run/hibernate-room/vt
      fi
      if swapon --show=NAME --noheadings | grep -qxF ${swap}; then
        swapoff ${swap}
      fi
      rm -f ${swap}
      echo 0 > /sys/power/resume_offset
      echo 0:0 > /sys/power/resume
    '';
  };

  guard = pkgs.writeShellApplication {
    name = "battery-guard";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gawk
      pkgs.libnotify
      pkgs.systemd
      config.services.power-profiles-daemon.package
      hibernateWithRoom
    ];
    text = builtins.readFile ./battery-guard.sh;
  };
in
{
  environment.systemPackages = [ hibernateWithRoom ];

  services.logind.settings.Login.HandlePowerKey = "ignore";

  services.acpid = {
    enable = true;
    powerEventCommands = ''
      if ! ${pkgs.systemd}/bin/systemctl list-jobs --no-legend | ${pkgs.gnugrep}/bin/grep -q hibernate; then
        ${pkgs.util-linux}/bin/flock -n /run/hibernate-power-key.lock ${pkgs.lib.getExe hibernateWithRoom} "power key"
      fi
    '';
  };

  systemd.services.hibernate-room-release = {
    description = "Remove the temporary hibernation swapfile";
    wantedBy = [
      "hibernate.target"
      "multi-user.target"
    ];
    after = [ "systemd-hibernate.service" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = pkgs.lib.getExe release;
    };
  };

  systemd.services.battery-guard = {
    description = "Hibernate when the battery is low and falling, whatever its status says";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = pkgs.lib.getExe guard;
    };
  };

  systemd.timers.battery-guard = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "1min";
      OnUnitActiveSec = "30s";
      AccuracySec = "5s";
    };
  };
}

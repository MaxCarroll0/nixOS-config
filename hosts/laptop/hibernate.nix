# Battery guard and power key, both hibernating onto a swapfile created for that one hibernation.

{ pkgs, ... }:

let
  swap = "/var/lib/hibernate-room/swapfile";

  hibernateWithRoom = pkgs.writeShellApplication {
    name = "hibernate-with-room";
    runtimeInputs = with pkgs; [
      coreutils
      e2fsprogs
      gawk
      gnugrep
      libnotify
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
      util-linux
    ];
    text = ''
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

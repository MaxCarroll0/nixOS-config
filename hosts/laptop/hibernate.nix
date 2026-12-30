# Battery guard and power key, both using the stock systemd hibernation.

{ config, pkgs, ... }:

let
  guard = pkgs.writeShellApplication {
    name = "battery-guard";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gawk
      pkgs.libnotify
      pkgs.systemd
      config.services.power-profiles-daemon.package
    ];
    text = builtins.readFile ./battery-guard.sh;
  };
in
{
  services.logind.settings.Login.HandlePowerKey = "hibernate";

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

# Slower telemetry, no WiFi keepalive and no upgrades while the laptop runs on battery.

{ pkgs, lib, ... }:

let
  apply = pkgs.writeShellApplication {
    name = "power-source";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.systemd
    ];
    text = builtins.readFile ./power-source.sh;
  };
in
{
  systemd.services.wifi-keepalive.unitConfig.ConditionACPower = true;
  systemd.services.nixos-upgrade.unitConfig.ConditionACPower = true;
  systemd.services.flake-sync.unitConfig.ConditionACPower = true;

  systemd.services.power-source = {
    description = "Switch telemetry cadence and WiFi keepalive to the current power source";
    wantedBy = [ "multi-user.target" ];
    after = [
      "vmagent.service"
      "NetworkManager.service"
    ];
    environment = {
      BATTERY_FLUSH = "60s";
      BATTERY_INTERVAL = "60s";
      BATTERY_STOP = "wifi-keepalive.service";
      AC_DEFERRED = "nixos-upgrade.service flake-sync.service";
      BATTERY_TIMERS = lib.concatStringsSep " " [
        "textfile-power-model"
        "textfile-tailscale"
        "textfile-wireguard"
        "textfile-memory-by-unit"
        "textfile-fleet-system"
        "textfile-nix-derivations"
        "wifi-prefer-5ghz"
      ];
    };
    serviceConfig = {
      Type = "oneshot";
      ExecStart = lib.getExe apply;
    };
  };

  services.udev.extraRules = ''
    SUBSYSTEM=="power_supply", ATTR{type}=="Mains", ACTION=="change", RUN+="${pkgs.systemd}/bin/systemctl start --no-block power-source.service"
  '';
}

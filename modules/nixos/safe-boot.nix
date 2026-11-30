# Pi 5 safe boot: the last generation seen on the tailnet, selected by the ESP waker's safe line.

{ config, pkgs, ... }:

let
  gpio = "${pkgs.libgpiod}/bin";
  mark = pkgs.writeShellApplication {
    name = "safe-boot-mark";
    runtimeInputs = with pkgs; [
      coreutils
      gnugrep
      jq
      config.nix.package
      tailscale
    ];
    text = builtins.readFile ./safe-boot.sh;
  };
in
{
  hardware.raspberry-pi.extra-config = ''
    [gpio6=0]
    os_prefix=safe/
    [all]
  '';

  systemd.services.pi-alive-line = {
    description = "Hold GPIO17 high while the OS runs";
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      ExecStart = "${gpio}/gpioset GPIO17=1";
      Restart = "always";
      RestartSec = 5;
    };
  };

  systemd.services.safe-reboot-line = {
    description = "Reboot when the ESP pulls GPIO6 low";
    wantedBy = [ "multi-user.target" ];
    script = ''
      ${gpio}/gpiomon -b pull-up -e falling -p 200ms -n 1 GPIO6
      systemctl reboot
    '';
    serviceConfig = {
      Restart = "on-failure";
      RestartSec = 10;
    };
  };

  systemd.services.safe-boot-mark = {
    description = "Record the booted generation as the safe boot once it is on the tailnet";
    after = [ "tailscaled.service" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${mark}/bin/safe-boot-mark";
    };
  };

  systemd.timers.safe-boot-mark = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "5min";
      OnUnitActiveSec = "10min";
    };
  };
}

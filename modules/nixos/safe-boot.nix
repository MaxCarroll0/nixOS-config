# Pi 5 safe boot: the last generation seen on the tailnet, booted when the ESP waker drives GPIO22 high.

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
    [gpio22=1]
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
    description = "Reboot into the safe generation when the ESP holds GPIO22 high";
    wantedBy = [ "multi-user.target" ];
    path = [ pkgs.coreutils ];
    script = ''
      while true; do
        ${gpio}/gpiomon -b pull-down -e rising -n 1 GPIO22
        sleep 2
        if [ "$(${gpio}/gpioget -b pull-down --numeric GPIO22)" = 1 ] && [ -f /boot/firmware/safe/cmdline.txt ]; then
          systemctl reboot --no-block
          sleep 90
          systemctl reboot --force --force
        fi
      done
    '';
    serviceConfig = {
      Restart = "on-failure";
      RestartSec = 10;
    };
  };

  systemd.services.safe-boot-mark = {
    description = "Record the booted generation as the safe boot once it is on the tailnet";
    after = [ "tailscaled.service" ];
    wantedBy = [ "multi-user.target" ];
    restartIfChanged = false;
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

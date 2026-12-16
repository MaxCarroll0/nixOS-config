# ThinkPad: workstation only, offloads builds to the desktop.

{ lib, pkgs, ... }:

{
  imports = [
    ./hardware.nix
    ../../modules/nixos/common.nix
    ../../modules/nixos/roles/member.nix
    ../../modules/nixos/containers.nix
    ../../modules/nixos/desktop-env.nix
    ../../modules/nixos/gaming.nix
    ../../modules/nixos/vpn.nix
    ../../modules/nixos/wifi.nix
    ../../modules/nixos/wake.nix
    ../../modules/nixos/build-client.nix
    ../../modules/nixos/torrent.nix
    ../../modules/nixos/storage.nix
    ../../modules/nixos/server/build-host.nix
    ../../modules/nixos/pam-ssh-agent-sudo.nix
    ../../modules/nixos/nas/accounts.nix
    ../../modules/nixos/nas/unlock.nix
    ../../modules/nixos/lockdown-guard.nix
    ./hibernate.nix
    ./power-source.nix
    ./dolphin-hang-probe.nix
  ];

  networking.hostName = "laptop";
  local.wifi = {
    preferFiveGhz = -72;
    keepalive = "wlo1";
  };

  local.gaming.enable = true;
  local.lockdownGuard = {
    enable = true;
    apps = [
      "ash"
      "chromium"
      "Discord"
      "discord"
      "heroic"
      "lutris"
      "mpv"
      "prismlauncher"
      "steam"
      "steamwebhelper"
    ];
  };
  local.desktop.plasma.enable = false;

  local.nas.unlock = {
    client = true;
    auto = true;
    tangPort = 7500;
  };
  sops.secrets."nas-luks-key" = {
    sopsFile = ../../secrets/nas.yaml;
    owner = "max";
    mode = "0400";
  };

  services.thermald.enable = true;

  hardware.graphics.extraPackages = [ pkgs.intel-media-driver ];
  environment.sessionVariables.LIBVA_DRIVER_NAME = "iHD";

  local.monitoring = {
    sensorNames = {
      "coretemp:temp1" = "CPU package";
      "nvme:temp1" = "NVMe";
      "acpitz:temp1" = "Ambient";
    };

    power = {
      enable = true;
      supply = {
        ratedWatts = 65;
        peakEfficiency = 0.9;
        peakLoadRatio = 0.5;
        curvature = 0.7;
        idleWatts = 0.2;
      };
      ram.modelled = false;
      backlightMaxWatts = 6;
      boardWatts = 1.5;
      peripheralsWatts = 0.8;
      fans.chassis.constantWatts = 0.3;
    };
  };

  local.vpn.selection = {
    countries = [ "UK" ];
    rotateEvery = "6h";
  };

  local.storage.luksVaults.vault = {
    device = "/dev/disk/by-uuid/13a8f54b-94ee-46d2-a139-d44eeac71cdc";
    mountPoint = "/vault";
    units = [ "transmission.service" ];
  };

  local.torrent = {
    enable = true;
    downloadDir = "/vault/torrents";
  };
  systemd.services.transmission = {
    wantedBy = lib.mkForce [ ];
    unitConfig.ConditionPathIsMountPoint = "/vault";
  };
  systemd.services.transmission-setup = {
    wantedBy = lib.mkForce [ ];
    unitConfig.ConditionPathIsMountPoint = "/vault";
    unitConfig.RequiresMountsFor = lib.mkForce [ ];
  };

  swapDevices = lib.mkForce [
    {
      device = "/swapfile";
      priority = 10;
      size = 12 * 1024;
    }
    {
      device = "/swapfile2";
      priority = 5;
      size = 8 * 1024;
    }
  ];
  systemd.tmpfiles.settings.lru-gen."/sys/kernel/mm/lru_gen/min_ttl_ms".w.argument = "1000";
  systemd.sleep.settings.Sleep.AllowHibernation = lib.mkForce true;
  systemd.services.hibernate-fit = {
    description = "Size the hibernation image to the swap that is actually free";
    wantedBy = [
      "hibernate.target"
      "hybrid-sleep.target"
    ];
    before = [
      "systemd-hibernate.service"
      "systemd-hybrid-sleep.service"
    ];
    unitConfig.DefaultDependencies = false;
    serviceConfig.Type = "oneshot";
    script = ''
      read -r _ total _ < <(grep MemTotal /proc/meminfo)
      read -r _ free _ < <(grep SwapFree /proc/meminfo)
      default=$(( total * 1024 * 2 / 5 ))
      room=$(${pkgs.gawk}/bin/awk '$1 == "/var/lib/hibernate-room/swapfile" { print ($3 - $4) * 1024 }' /proc/swaps)
      if [ -n "$room" ]; then
        fit=$(( room * 9 / 10 ))
        free=$(( room / 1024 ))
      else
        fit=$(( free * 1024 / 2 ))
      fi
      target=$(( fit < default ? fit : default ))
      echo "$target" > /sys/power/image_size
      echo "image target $(( target >> 20 )) MiB from $(( free >> 10 )) MiB free swap"
    '';
  };
  services.upower = {
    criticalPowerAction = "Hibernate";
    percentageLow = 10;
    percentageCritical = 3;
    percentageAction = 2;
  };
  # The stock unit rewrites a resized swapfile with dd, outlasting the swap device's 90s timeout.
  systemd.services.mkswap-swapfile.preStart = ''
    if [[ "$(stat -c %s /swapfile 2>/dev/null || echo 0)" != "$((12 * 1024 * 1024 * 1024))" ]] \
      || [[ "$(${pkgs.util-linux}/bin/blkid -p -o value -s TYPE /swapfile 2>/dev/null)" != swap ]]; then
      rm -f /swapfile
      ${pkgs.util-linux}/bin/fallocate -l 12GiB /swapfile
      chmod 600 /swapfile
      ${pkgs.util-linux}/bin/mkswap /swapfile
    fi
  '';

  networking.networkmanager.logLevel = "INFO";

  # The BIOS's FAN0._FST method raises an ACPI error on every read, so the fan has no readable speed.
  local.monitoring.exporter.hwmonChipExclude = "pnp0c0b";
  local.monitoring.exporter.scrapeCadenceOverrides.ec-sensors = {
    match = "^(power_supply_(bat1|ucsi_.*)|nvme_nvme0|thermal_thermal_zone(1|8))$";
    interval = "60s";
  };
  boot.consoleLogLevel = 3;

  services.earlyoom = {
    freeMemThreshold = 15;
    freeSwapThreshold = 25;
    extraArgs = [
      "--prefer"
      "^chromium$"
      "--avoid"
      "^(sshd?|systemd|Hyprland|quickshell|emacs)$"
    ];
  };

  # Enabling sshd also generates /etc/ssh/ssh_host_ed25519_key, which sops picks up.
  local.server.ssh = {
    port = 22;
    lanInterfaces = [
      "wlo1"
      "enp0s31f6"
    ];
  };

  local.wake.peers.desktopnew.timeoutSeconds = 120;
  users.users.max.openssh.authorizedKeys.keyFiles = [
    ../../keys/max-desktopnew.pub
  ];

  users.users.max.linger = true;
  users.users.max.extraGroups = [ "dialout" ];

  boot.loader.grub.configurationLimit = 15;

  boot.loader.grub.extraEntries = /* bash */ ''
    menuentry "Ubuntu iso" {
      insmod ext2
      insmod loopback
      insmod iso9660
      search --no-floppy --fs-uuid --set=root dbb5c694-3987-4403-a523-ace9f7d16c97
      set isofile="/ubuntu.iso"
      loopback loop $isofile
      linux (loop)/casper/vmlinuz boot=casper iso-scan/filename=$isofile quiet noeject noprompt splash
      initrd (loop)/casper/initrd
    }
  '';

  system.autoUpgrade.enable = true;

  local.build.host = {
    enable = true;
    authorizedKeys = [
      (builtins.readFile ../../keys/max.pub)
      (builtins.readFile ../../keys/pi-nixremote.pub)
    ];
    emulatedSystems = [ "aarch64-linux" ];
    cpuQuota = "1200%";
  };

  local.build.client = {
    enable = true;
    remoteOnly = [ "quickshell" ];
    builders.desktopnew = {
      wakePeer = "desktopnew";
      user = "nixremote";
      port = 2222;
      sshKey = "/home/max/.ssh/id_ed25519";
      publicHostKey = "AAAAC3NzaC1lZDI1NTE5AAAAIEhlS3Kx37nOhE6nAnkXgoHU3JwtFLmT1mLbFLcmLXl8";
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      maxJobs = 16;
      speedFactor = 20;
    };
  };

  systemd.slices.nixbuild = {
    description = "Nix builds, yielding CPU and IO to the session";
    sliceConfig = {
      CPUWeight = 10;
      IOWeight = 20;
    };
  };

  systemd.services.nix-daemon.serviceConfig = {
    Slice = "nixbuild.slice";
    Nice = 10;
  };

  systemd.slices.user.sliceConfig.MemoryLow = "4G";
}

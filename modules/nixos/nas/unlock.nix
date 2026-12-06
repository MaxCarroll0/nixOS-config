# NAS unlocking: by hand from the laptop over Tailscale SSH, or unattended at boot from a Tang-sealed passphrase.

{
  config,
  pkgs,
  lib,
  utils,
  facts,
  ...
}:

let
  cfg = config.local.nas;
  ucfg = cfg.unlock;

  disks = scfg: lib.mapAttrsToList (name: d: "${name}=${d.device}") cfg.storage.dataDisks;

  # SnapRAID exits 0 unless every branch and parity is mounted, so missing parity is a silent no-op.
  mountTargets = lib.escapeShellArgs (
    lib.mapAttrsToList (n: _: "${cfg.storage.diskRoot}/${n}") cfg.storage.dataDisks
    ++ [ cfg.storage.parityMount ]
  );

  heldLocked = "/run/nas-held-locked";

  dataRootMount = "${utils.escapeSystemdPath cfg.dataRoot}.mount";

  devices = lib.escapeShellArgs (
    lib.mapAttrsToList (_: d: d.device) cfg.storage.dataDisks ++ [ ucfg.parityDevice ]
  );

  standbyCheck = lib.optionalString (ucfg.attachModule != null) ''
    if [ ! -d /sys/module/${ucfg.attachModule} ]; then
      echo standby
      exit 0
    fi
  '';

  attach = lib.optionalString (ucfg.attachModule != null) ''
    modprobe ${ucfg.attachModule}
    for _ in $(seq 90); do
      missing=0
      for dev in ${devices}; do
        [ -b "$dev" ] || missing=1
      done
      [ "$missing" = 0 ] && break
      udevadm settle --timeout=5 || true
      sleep 1
    done
    for dev in ${devices}; do
      [ -b "$dev" ] || continue
      parent=$(lsblk -ndo PKNAME "$dev")
      disk=/dev/''${parent:-$(basename "$(readlink -f "$dev")")}
      hdparm -I "$disk" | grep -q '\*[[:space:]]*Power-Up In Standby' ||
        hdparm -s1 --yes-i-know-what-i-am-doing "$disk" >/dev/null || true
    done
  '';

  serverState = pkgs.writeShellApplication {
    name = "nas-unlock-state";
    runtimeInputs = [ pkgs.util-linux ];
    text = ''
      if [ -e ${heldLocked} ]; then
        echo held
        exit 0
      fi
      ${standbyCheck}
      for m in ${mountTargets}; do
        mountpoint -q "$m" || { echo locked; exit 0; }
      done
      echo unlocked
    '';
  };

  serverUnlock = pkgs.writeShellApplication {
    name = "nas-unlock-local";
    runtimeInputs = [
      pkgs.cryptsetup
      pkgs.util-linux
      pkgs.systemd
      pkgs.kmod
      pkgs.hdparm
      pkgs.gnugrep
    ];
    text = ''
      key=$(cat)
      [ -n "$key" ] || { echo "no key on stdin" >&2; exit 2; }
      rm -f ${heldLocked}
      ${attach}

      opened=0
      for spec in ${lib.escapeShellArgs (disks cfg.storage)} ${lib.escapeShellArg "parity=${ucfg.parityDevice}"}; do
        name=''${spec%%=*}
        dev=''${spec#*=}
        [ -b "$dev" ] || continue
        if [ -e "/dev/mapper/nas-$name" ]; then
          opened=$((opened + 1))
          continue
        fi
        if printf '%s' "$key" | cryptsetup luksOpen --key-file=- "$dev" "nas-$name"; then
          opened=$((opened + 1))
        else
          echo "failed to unlock $name" >&2
        fi
      done
      unset key

      for m in ${mountTargets}; do
        mountpoint -q "$m" && continue
        systemctl start "$(systemd-escape -p --suffix=mount "$m")" || mount "$m" || true
      done
      systemctl start --no-block "$(systemd-escape -p --suffix=mount ${cfg.dataRoot})" || true
      systemctl start --no-block ${ucfg.target} || true

      mounted=0
      expected=0
      for m in ${mountTargets}; do
        expected=$((expected + 1))
        mountpoint -q "$m" && mounted=$((mounted + 1))
      done

      echo "unlocked=$opened mounted=$mounted/$expected"
      [ "$mounted" -eq "$expected" ]
    '';
  };

  serverLock = pkgs.writeShellApplication {
    name = "nas-lock-local";
    runtimeInputs = [
      pkgs.cryptsetup
      pkgs.util-linux
      pkgs.systemd
    ];
    text = ''
      touch ${heldLocked}
      systemctl stop nas-unlock-clevis.service || true
      systemctl stop ${ucfg.target} || true

      # Stop the .mount unit: only that reaches the PartOf= watchers, a bare umount leaves them holding the branch.
      systemctl stop "$(systemd-escape -p --suffix=mount ${cfg.dataRoot})" || true
      umount ${lib.escapeShellArg cfg.dataRoot} 2>/dev/null || true
      for m in ${mountTargets}; do
        systemctl stop "$(systemd-escape -p --suffix=mount "$m")" || true
        mountpoint -q "$m" && umount "$m" || true
      done

      open=0
      for name in ${lib.escapeShellArgs (lib.attrNames cfg.storage.dataDisks)} parity; do
        [ -e "/dev/mapper/nas-$name" ] || continue
        cryptsetup luksClose "nas-$name" || true
        [ -e "/dev/mapper/nas-$name" ] && open=$((open + 1))
      done

      still=0
      for m in ${lib.escapeShellArg cfg.dataRoot} ${mountTargets}; do
        mountpoint -q "$m" && still=$((still + 1))
      done

      if [ "$open" -gt 0 ] || [ "$still" -gt 0 ]; then
        echo "not locked: $still still mounted, $open still open" >&2
        exit 1
      fi
      echo "locked"
    '';
  };

  clientUnlock = pkgs.writeShellApplication {
    name = "nas-unlock";
    runtimeInputs = [
      pkgs.openssh
      pkgs.libnotify
    ];
    text = ''
      key=${ucfg.keyFile}
      [ -r "$key" ] || { echo "cannot read $key" >&2; exit 1; }

      if out=$(ssh -o ConnectTimeout=10 ${ucfg.host} "sudo nas-unlock-local" < "$key" 2>&1); then
        notify-send "NAS unlocked" "$out" 2>/dev/null || true
        echo "$out"
      else
        notify-send -u critical "NAS unlock failed" "$out" 2>/dev/null || true
        echo "$out" >&2
        exit 1
      fi
    '';
  };

  clientAutoUnlock = pkgs.writeShellApplication {
    name = "nas-unlock-auto";
    runtimeInputs = [
      pkgs.openssh
      pkgs.libnotify
    ];
    text = ''
      state=$(ssh -o ConnectTimeout=10 -o BatchMode=yes ${ucfg.host} nas-unlock-state) || exit 0
      [ "$state" = locked ] || exit 0
      if out=$(ssh -o ConnectTimeout=10 -o BatchMode=yes ${ucfg.host} "sudo nas-unlock-local" < ${ucfg.keyFile} 2>&1); then
        notify-send "NAS unlocked after boot" "$out" 2>/dev/null || true
        echo "$out"
      else
        echo "$out" >&2
        exit 1
      fi
    '';
  };

  clevisUnlock = pkgs.writeShellApplication {
    name = "nas-unlock-clevis";
    runtimeInputs = [
      pkgs.clevis
      pkgs.curl
      serverState
      serverUnlock
    ];
    text = ''
      until [ "$(nas-unlock-state)" = unlocked ]; do
        [ "$(nas-unlock-state)" = held ] && exit 1
        if key=$(clevis decrypt < ${ucfg.clevisJwe}); then
          printf '%s' "$key" | nas-unlock-local
          exit
        fi
        echo "no tang server answered; retrying" >&2
        sleep 15
      done
    '';
  };

  clientLock = pkgs.writeShellApplication {
    name = "nas-lock";
    runtimeInputs = [
      pkgs.openssh
      pkgs.libnotify
    ];
    text = ''
      if out=$(ssh -o ConnectTimeout=10 ${ucfg.host} "sudo nas-lock-local" 2>&1); then
        notify-send "NAS locked" "$out" 2>/dev/null || true
        echo "$out"
      else
        notify-send -u critical "NAS lock failed" "$out" 2>/dev/null || true
        echo "$out" >&2
        exit 1
      fi
    '';
  };
in

{
  options.local.nas.unlock = {
    server = lib.mkEnableOption "the pi side of manual unlocking";
    client = lib.mkEnableOption "the laptop side, nas-unlock and nas-lock";
    auto = lib.mkEnableOption "unlocking whenever the NAS reports locked and was not locked by hand";

    host = lib.mkOption {
      type = lib.types.str;
      default = "pi";
      description = "Tailscale name of the NAS host.";
    };

    parityDevice = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "Parity disk, unlocked alongside the data disks.";
    };

    target = lib.mkOption {
      type = lib.types.str;
      default = "nas.target";
      description = "Unit started once the disks are open.";
    };

    keyFile = lib.mkOption {
      type = lib.types.str;
      default = "/run/secrets/nas-luks-key";
      description = "Passphrase on the client, provisioned by sops and readable by the operator.";
    };

    attachModule = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Disk controller module kept unloaded at boot and loaded on first NAS access, with the disks set to power up in standby; null attaches at boot.";
    };

    attachedUnits = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Services that run only while every data disk is mounted; default none.";
    };

    clevisJwe = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Passphrase sealed with clevis to Tang servers, decrypted at boot to unlock unattended; null disables.";
    };

    tangPort = lib.mkOption {
      type = lib.types.nullOr lib.types.port;
      default = null;
      description = "Port of a Tang server on the client that only the NAS host may reach; null disables.";
    };

    allowUser = lib.mkOption {
      type = lib.types.str;
      default = "max";
      description = "User permitted to run the unlock and lock units without a password.";
    };
  };

  config = lib.mkMerge [
    (lib.mkIf (cfg.enable && ucfg.server) {
      environment.systemPackages = [
        serverState
        serverUnlock
        serverLock
      ];

      security.sudo.extraRules = [
        {
          users = [ ucfg.allowUser ];
          commands = [
            {
              command = "/run/current-system/sw/bin/nas-unlock-local";
              options = [ "NOPASSWD" ];
            }
            {
              command = "/run/current-system/sw/bin/nas-lock-local";
              options = [ "NOPASSWD" ];
            }
          ];
        }
      ];

      systemd.targets.nas = {
        description = "NAS shares, started once the array is unlocked";
        wantedBy = [ ];
      };

      boot.blacklistedKernelModules = lib.optional (ucfg.attachModule != null) ucfg.attachModule;
      boot.kernelParams = lib.optional (ucfg.attachModule != null) "modprobe.blacklist=${ucfg.attachModule}";

      systemd.services = lib.genAttrs ucfg.attachedUnits (_: {
        unitConfig.ConditionPathIsMountPoint = lib.mapAttrsToList (
          n: _: "${cfg.storage.diskRoot}/${n}"
        ) cfg.storage.dataDisks;
      });
    })

    (lib.mkIf (cfg.enable && ucfg.server && ucfg.clevisJwe != null) {
      environment.systemPackages = [ pkgs.clevis ];
      systemd.services.nas-unlock-clevis = {
        description = "Unlock the NAS from its Tang-sealed passphrase";
        wants = [ "network-online.target" ];
        after = [
          "network-online.target"
          "tailscaled.service"
        ];
        wantedBy = lib.optional (ucfg.attachModule == null) "multi-user.target";
        requiredBy = lib.optional (ucfg.attachModule != null) dataRootMount;
        before = lib.optional (ucfg.attachModule != null) dataRootMount;
        unitConfig.ConditionPathExists = ucfg.clevisJwe;
        serviceConfig = {
          ExecStart = lib.getExe clevisUnlock;
        }
        // (
          if ucfg.attachModule == null then
            { Type = "exec"; }
          else
            {
              Type = "oneshot";
              RemainAfterExit = true;
              TimeoutStartSec = "5min";
            }
        );
      };

      systemd.automounts = lib.optional (ucfg.attachModule != null) {
        where = cfg.dataRoot;
        wantedBy = [ "local-fs.target" ];
        unitConfig.ConditionPathIsMountPoint = "!${cfg.dataRoot}";
      };
    })

    (lib.mkIf (ucfg.client && ucfg.tangPort != null) {
      services.tang = {
        enable = true;
        listenStream = [ (toString ucfg.tangPort) ];
        ipAddressAllow = map (a: "${a}/32") facts.${ucfg.host}.lan;
      };
      networking.firewall.extraInputRules = "ip saddr { ${lib.concatStringsSep ", " facts.${ucfg.host}.lan} } tcp dport ${toString ucfg.tangPort} accept";
    })

    (lib.mkIf ucfg.client {
      environment.systemPackages = [
        clientUnlock
        clientLock
      ];
    })

    (lib.mkIf (ucfg.client && ucfg.auto) {
      systemd.user.services.nas-unlock-auto = {
        description = "Unlock the NAS when it comes up locked";
        unitConfig.ConditionUser = ucfg.allowUser;
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe clientAutoUnlock;
        };
      };
      systemd.user.timers.nas-unlock-auto = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnStartupSec = "1min";
          OnUnitActiveSec = "2min";
        };
      };
    })
  ];
}

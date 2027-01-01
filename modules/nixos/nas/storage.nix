# NAS storage: mergerfs pool over per-disk btrfs, SnapRAID parity, snapshot and sync timers.

{
  config,
  pkgs,
  lib,
  ...
}:

let
  cfg = config.local.nas;
  scfg = cfg.storage;

  dataMounts = lib.mapAttrsToList (name: _: "${scfg.diskRoot}/${name}") scfg.dataDisks;

  snapraidConf = pkgs.writeText "snapraid.conf" (
    lib.concatStringsSep "\n" (
      [ "parity ${scfg.parityMount}/snapraid.parity" ]
      ++ lib.mapAttrsToList (name: _: "content ${scfg.diskRoot}/${name}/.snapraid.content") scfg.dataDisks
      ++ [ "content ${scfg.contentDir}/snapraid.content" ]
      ++ lib.mapAttrsToList (name: _: "data ${name} ${scfg.diskRoot}/${name}") scfg.dataDisks
      ++ [
        "exclude *.unrecoverable"
        "exclude /tmp/"
        "exclude .recycle/"
        "exclude .snapshots/"
        "exclude lost+found/"
        "blocksize 256"
        "autosave 250"
      ]
    )
  );

  arrayDevices =
    lib.mapAttrsToList (_: d: d.device) scfg.dataDisks
    ++ lib.optional (cfg.unlock.parityDevice or "" != "") cfg.unlock.parityDevice;

  sync = pkgs.writeShellApplication {
    name = "nas-snapraid-sync";
    runtimeInputs = [
      pkgs.snapraid
      pkgs.util-linux
      pkgs.gawk
      pkgs.smartmontools
    ];
    text =
      builtins.replaceStrings
        [
          "@nilfsWriteLock@"
          "@arrayDevices@"
          "@dataMounts@"
          "@parityMount@"
          "@snapraidConf@"
          "@maxRemoved@"
          "@maxUpdated@"
          "@stateDir@"
        ]
        [
          "${cfg.nilfsWriteLock}"
          "${lib.escapeShellArgs arrayDevices}"
          "${lib.escapeShellArgs dataMounts}"
          "${scfg.parityMount}"
          "${snapraidConf}"
          "${toString scfg.maxRemoved}"
          "${toString scfg.maxUpdated}"
          scfg.contentDir
        ]
        (builtins.readFile ./nas-snapraid-sync.sh);
  };

  syncUnits = {
    nas-snapraid-sync = "";
    nas-snapraid-sync-approved = " approved";
  };

  parityMetrics = pkgs.writeShellApplication {
    name = "nas-parity-metrics";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      out=/var/lib/node-exporter-textfile/nas-parity.prom
      synced=0
      removed=0
      updated=0
      running=0
      [ "''${1:-}" = running ] && running=$(date +%s)
      [ -s ${scfg.contentDir}/synced ] && synced=$(< ${scfg.contentDir}/synced)
      [ -s ${scfg.contentDir}/pending ] && read -r removed updated < ${scfg.contentDir}/pending
      {
        echo "nas_parity_synced_seconds $synced"
        echo "nas_parity_pending_removed $removed"
        echo "nas_parity_pending_updated $updated"
        echo "nas_parity_running_since_seconds $running"
      } > "$out.tmp"
      chmod 0644 "$out.tmp"
      mv "$out.tmp" "$out"
    '';
  };

  scrub = pkgs.writeShellApplication {
    name = "nas-snapraid-scrub";
    runtimeInputs = [
      pkgs.snapraid
      pkgs.util-linux
    ];
    text = ''
      mountpoint -q ${scfg.parityMount} || { echo "refusing to scrub: ${scfg.parityMount} is not mounted" >&2; exit 1; }
      snapraid --conf ${snapraidConf} scrub -p ${toString scfg.scrubPercent} -o ${toString scfg.scrubOlderThan}
    '';
  };
in

{
  options.local.nas.nilfsWriteLock = lib.mkOption {
    type = lib.types.str;
    default = "/run/nas-nilfs-write.lock";
    description = "Serialises NILFS2 writers against checkpoint mounts and parity sync.";
  };

  options.local.nas.storage = {
    enable = lib.mkEnableOption "the mergerfs pool, SnapRAID parity and their timers";

    diskRoot = lib.mkOption {
      type = lib.types.str;
      default = "/mnt/disks";
      description = "Parent of the individual data disk mountpoints.";
    };

    parityMount = lib.mkOption {
      type = lib.types.str;
      default = "/mnt/parity";
      description = "Mountpoint of the parity disk.";
    };

    parityFsType = lib.mkOption {
      type = lib.types.enum [
        "xfs"
        "ext4"
        "btrfs"
      ];
      default = "xfs";
      description = "Filesystem under the parity file. Not copy-on-write: parity is one huge file rewritten in place.";
    };

    contentDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/snapraid";
      description = "Location of the extra SnapRAID content copy held off the array.";
    };

    dataDisks = lib.mkOption {
      default = { };
      description = "Data disks in the pool, keyed by mountpoint name.";
      type = lib.types.attrsOf (
        lib.types.submodule {
          options.device = lib.mkOption {
            type = lib.types.str;
            description = "Backing device or its /dev/disk/by-uuid path.";
          };

          options.fsType = lib.mkOption {
            type = lib.types.enum [
              "btrfs"
              "nilfs2"
            ];
            default = "btrfs";
            description = "Filesystem on this branch. Branches may differ while a migration is in flight.";
          };
        }
      );
    };

    minFreeSpace = lib.mkOption {
      type = lib.types.str;
      default = "20G";
      description = "Space below which mergerfs stops choosing a branch for new files.";
    };

    scrubPercent = lib.mkOption {
      type = lib.types.ints.between 1 100;
      default = 8;
      description = "Share of the array scrubbed per run.";
    };

    scrubOlderThan = lib.mkOption {
      type = lib.types.ints.positive;
      default = 10;
      description = "Only scrub blocks older than this many days.";
    };

    syncMemoryHigh = lib.mkOption {
      type = lib.types.str;
      default = "512M";
      description = "Reclaim pressure point for sync and scrub; the measured peak is 545 MB.";
    };

    syncMemoryMax = lib.mkOption {
      type = lib.types.str;
      default = "896M";
      description = "Hard cap for sync and scrub. Safe to kill: both resume from the content file.";
    };

    maxRemoved = lib.mkOption {
      type = lib.types.ints.positive;
      default = 500;
      description = "Deletions above which the nightly sync refuses to touch parity.";
    };

    maxUpdated = lib.mkOption {
      type = lib.types.ints.positive;
      default = 5000;
      description = "Modifications above which the nightly sync refuses to touch parity.";
    };
  };

  config = lib.mkIf (cfg.enable && scfg.enable) {
    assertions = [
      {
        assertion = scfg.dataDisks != { };
        message = "local.nas.storage: at least one data disk is required.";
      }
    ];

    nixpkgs.overlays = [
      (import ./nilfs-utils.nix { inherit lib; })
    ];

    boot.extraModulePackages = lib.optional (lib.any (d: d.fsType == "nilfs2") (
      lib.attrValues scfg.dataDisks
    )) (config.boot.kernelPackages.callPackage ./nilfs2-module.nix { });

    environment.systemPackages = [
      pkgs.snapraid
      pkgs.mergerfs
      pkgs.nilfs-utils
      pkgs.btrfs-progs
      pkgs.xfsprogs
    ];

    fileSystems = lib.mkMerge [
      (lib.mapAttrs' (
        name: d:
        lib.nameValuePair "${scfg.diskRoot}/${name}" {
          device = "/dev/mapper/nas-${name}";
          inherit (d) fsType;
          options = [
            "noauto"
            "noatime"
          ]
          ++ lib.optional (d.fsType == "btrfs") "compress=zstd:1"
          ++ lib.optional (d.fsType == "nilfs2") "nogc";
        }
      ) scfg.dataDisks)

      {
        ${scfg.parityMount} = {
          device = "/dev/mapper/nas-parity";
          fsType = scfg.parityFsType;
          options = [
            "noauto"
            "noatime"
          ];
        };

        ${cfg.dataRoot} = {
          fsType = "fuse.mergerfs";
          device = lib.concatStringsSep ":" dataMounts;
          options = [
            "cache.files=partial"
            "category.create=eppfrd"
            "func.mkdir=mspmfs"
            "category.search=ff"
            "dropcacheonclose=true"
            "inodecalc=hybrid-hash"
            "minfreespace=${scfg.minFreeSpace}"
            "moveonenospc=pfrd"
            "fsname=nas"
            "nonempty"
            "allow_other"
            "use_ino"
            "noauto"
          ];
        };
      }
    ];

    systemd.tmpfiles.rules = [ "d ${scfg.contentDir} 0700 root root - -" ];

    systemd.units."srv-nas.mount" = {
      overrideStrategy = "asDropin";
      text = ''
        [Unit]
        DefaultDependencies=no
        RequiresMountsFor=${lib.concatStringsSep " " dataMounts}
      '';
    };

    systemd.services = lib.mkMerge [
      (lib.mapAttrs (_: argument: {
        description = "SnapRAID parity sync";
        serviceConfig = {
          Type = "oneshot";
          ExecStartPre = "${lib.getExe parityMetrics} running";
          ExecStart = "${lib.getExe sync}${argument}";
          ExecStopPost = lib.getExe parityMetrics;
          Nice = 15;
          IOSchedulingClass = "idle";
          MemoryHigh = scfg.syncMemoryHigh;
          MemoryMax = scfg.syncMemoryMax;
        };
      }) syncUnits)
      {
        nas-snapraid-scrub = {
          description = "SnapRAID scrub";
          serviceConfig = {
            Type = "oneshot";
            ExecStart = lib.getExe scrub;
            Nice = 19;
            IOSchedulingClass = "idle";
            MemoryHigh = scfg.syncMemoryHigh;
            MemoryMax = scfg.syncMemoryMax;
          };
        };

        nas-parity-metrics = {
          description = "Publish when parity last synced";
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            Type = "oneshot";
            ExecStart = lib.getExe parityMetrics;
          };
        };
      }
    ];

    security.polkit.extraConfig = ''
      polkit.addRule(function (action, subject) {
        var units = ${builtins.toJSON (map (unit: "${unit}.service") (lib.attrNames syncUnits))};
        if (action.id == "org.freedesktop.systemd1.manage-units" && action.lookup("verb") == "start"
            && units.indexOf(action.lookup("unit")) >= 0 && subject.user == "max") {
          return polkit.Result.YES;
        }
      });
    '';

    systemd.timers.nas-snapraid-sync = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "*-*-* 04:00:00";
        Persistent = true;
        RandomizedDelaySec = "20m";
      };
    };

    systemd.timers.nas-snapraid-scrub = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "Sun *-*-* 05:30:00";
        Persistent = true;
        RandomizedDelaySec = "30m";
      };
    };
  };
}

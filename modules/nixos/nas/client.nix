# Automatic encrypted NAS mount through the shared LAN-first peer transport.

{
  config,
  pkgs,
  lib,
  utils,
  facts,
  ...
}:

let
  cfg = config.local.nas.client;
  waking = config.local.wake.peers ? ${cfg.peer};
  setPassword = pkgs.writeShellApplication {
    name = "nas-set-password";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      if [ "$(id -u)" -ne 0 ]; then
        echo "run with PAM sudo: sudo nas-set-password" >&2
        exit 1
      fi
      read -r -s -p "SMB password for ${cfg.share}: " password
      printf '\n'
      install -d -m 0700 ${lib.escapeShellArg (builtins.dirOf cfg.credentialsFile)}
      umask 077
      {
        printf 'username=%s\n' ${lib.escapeShellArg cfg.share}
        printf 'password=%s\n' "$password"
      } > ${lib.escapeShellArg cfg.credentialsFile}
      systemctl restart mnt-nas.automount 2>/dev/null || true
    '';
  };
in
{
  options.local.nas.client = {
    enable = lib.mkEnableOption "automatic LAN-first NAS mount";
    peer = lib.mkOption {
      type = lib.types.str;
      default = "pi";
    };
    share = lib.mkOption {
      type = lib.types.str;
      default = "max";
    };
    mountPoint = lib.mkOption {
      type = lib.types.str;
      default = "/mnt/nas";
    };
    proxyPort = lib.mkOption {
      type = lib.types.port;
      default = 1445;
    };
    credentialsFile = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/nas-client/credentials";
      description = "Root-only cifs credentials file containing username and password.";
    };
  };

  config = lib.mkIf cfg.enable {
    local.peerTransport.forwards.nas = {
      inherit (cfg) peer;
      listenPort = cfg.proxyPort;
      targetPort = 445;
      tailnetAddress = facts.${cfg.peer}.serviceAddress or null;
    };

    environment.systemPackages = [
      pkgs.cifs-utils
      setPassword
    ];
    systemd.tmpfiles.rules = [ "d /var/lib/nas-client 0700 root root - -" ];

    fileSystems.${cfg.mountPoint} = {
      device = "//127.0.0.1/${cfg.share}";
      fsType = "cifs";
      options = [
        "credentials=${cfg.credentialsFile}"
        "port=${toString cfg.proxyPort}"
        "vers=3.1.1"
        "seal"
        "cache=none"
        "rsize=262144"
        "wsize=262144"
        "uid=max"
        "gid=users"
        "file_mode=0600"
        "dir_mode=0700"
        "noserverino"
        "nofail"
        "x-gvfs-hide"
        "x-systemd.automount"
        "x-systemd.idle-timeout=10min"
        "x-systemd.mount-timeout=5min"
        "x-systemd.requires=peer-forward-nas.service"
      ]
      ++ lib.optionals waking [
        "x-systemd.requires=nas-wake.service"
        "x-systemd.after=nas-wake.service"
      ]
      ++ [
        "_netdev"
      ];
    };

    systemd.services.nas-wake = lib.mkIf waking {
      description = "Wake ${cfg.peer} before mounting the NAS";
      environment = {
        WAKE_REASON = "nas mount";
        XDG_CACHE_HOME = "/var/cache";
      };
      serviceConfig = {
        Type = "oneshot";
        CacheDirectory = "wake-peer";
        TimeoutStartSec = "7min";
      };
      path = [
        config.local.wake.package
        config.local.peerTransport.package
        pkgs.coreutils
      ];
      script = ''
        wake-peer ${cfg.peer} || true
        for _ in $(seq 60); do
          peer-connect ${cfg.peer} 445 --probe ${toString (facts.${cfg.peer}.serviceAddress or "")} >/dev/null && exit 0
          sleep 2
        done
        exit 1
      '';
    };

    systemd.units."${utils.escapeSystemdPath cfg.mountPoint}.mount" = {
      overrideStrategy = "asDropin";
      text = "[Unit]\nConditionPathExists=${cfg.credentialsFile}\n";
    };
  };
}

# Copies finished downloads to the NAS as they appear; nothing is ever deleted there.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.local.downloadsToNas;

  unfinished = [
    "fdmdownload"
    "crdownload"
    "part"
    "ytdl"
    "aria2"
    "tmp"
  ];

  copier = pkgs.writeShellApplication {
    name = "downloads-to-nas";
    runtimeInputs = with pkgs; [
      coreutils
      inotify-tools
      rsync
    ];
    text = ''
      from=''${1:-${cfg.from}}
      to=''${2:-${cfg.to}}
      retry=''${RETRY_SECONDS:-300}

      nas_is_mounted() {
        [ "$(timeout 30 stat -f -c %T "$(dirname "$to")/.")" = smb2 ]
      }

      copy() {
        nas_is_mounted || { echo "NAS not available"; return 1; }
        timeout 30 mkdir -p "$to" || return 1
        rsync --recursive --times --omit-dir-times --modify-window=2 --partial-dir=.rsync-partial \
          --out-format='copied %l bytes' ${
            lib.concatMapStringsSep " " (ending: "--exclude='*.${ending}'") unfinished
          } "$from/" "$to/"
      }

      exec {changes}< <(exec inotifywait --monitor --recursive --quiet --format changed \
        --event close_write --event moved_to --event create \
        --exclude '\.(${lib.concatStringsSep "|" unfinished})$' "$from")

      while true; do
        until copy; do
          echo "retrying in $retry seconds"
          sleep "$retry"
        done
        read -r _ <&"$changes"
        deadline=$((SECONDS + 60))
        while [ "$SECONDS" -lt "$deadline" ] && read -r -t 3 _ <&"$changes"; do :; done
      done
    '';
  };
in

{
  options.local.downloadsToNas = {
    enable = lib.mkEnableOption "copying finished downloads to the NAS";

    from = lib.mkOption {
      type = lib.types.str;
      default = "${config.home.homeDirectory}/Downloads";
      description = "Directory whose finished files are copied.";
    };

    to = lib.mkOption {
      type = lib.types.str;
      default = "/mnt/nas/rsync";
      description = "Directory on the NAS mount that receives the copies.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.user.services.downloads-to-nas = {
      Unit.Description = "Copy finished downloads to the NAS";
      Install.WantedBy = [ "default.target" ];
      Service = {
        ExecStart = lib.getExe copier;
        Restart = "always";
        RestartSec = 30;
        Nice = 19;
        IOSchedulingClass = "idle";
      };
    };
  };
}

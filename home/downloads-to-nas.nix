# Copies finished downloads to the NAS as they appear, then removes the large ones here; nothing is ever deleted there.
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
      findutils
      inotify-tools
      psmisc
      rsync
    ];
    text = ''
      from=''${1:-${cfg.from}}
      to=''${2:-${cfg.to}}
      retry=''${RETRY_SECONDS:-300}
      quiet=''${QUIET_MINUTES:-2}

      nas_is_mounted() {
        [ "$(timeout 30 stat -f -c %T "$(dirname "$to")/.")" = smb2 ]
      }

      copy() {
        nas_is_mounted || { echo "NAS not available"; return 1; }
        timeout 30 mkdir -p "$to" || return 1
        transfer --out-format='copied %l bytes' || return 1
        settled | transfer --from0 --files-from=- --remove-source-files --out-format='moved %l bytes'
      }

      large() {
        find "$from" -type f -size +${toString cfg.keepBelowMegabytes}M \
          -regextype posix-extended ! -regex '.*\.(${lib.concatStringsSep "|" unfinished})' "$@"
      }

      settled() {
        large -mmin +"$quiet" -print0 |
          while IFS= read -r -d "" file; do
            fuser --silent "$file" || printf "%s\0" "''${file#"$from"/}"
          done
      }

      transfer() {
        rsync --recursive --times --omit-dir-times --modify-window=2 --partial-dir=.rsync-partial \
          ${
            lib.concatMapStringsSep " " (ending: "--exclude='*.${ending}'") unfinished
          } "$@" "$from/" "$to/"
      }

      exec {changes}< <(exec inotifywait --monitor --recursive --quiet --format changed \
        --event close_write --event moved_to --event create \
        --exclude '\.(${lib.concatStringsSep "|" unfinished})$' "$from")
      watcher=$!

      while true; do
        until copy; do
          echo "retrying in $retry seconds"
          sleep "$retry"
        done
        if [ -n "$(large -print -quit)" ]; then
          read -r -t "$retry" _ <&"$changes" || kill -0 "$watcher"
        else
          read -r _ <&"$changes"
        fi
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

    keepBelowMegabytes = lib.mkOption {
      type = lib.types.ints.positive;
      default = 100;
      description = "Files smaller than this stay in the local directory after copying.";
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

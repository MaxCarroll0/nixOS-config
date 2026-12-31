# Bridge between Emacs and the desktop: a watchdog for a wedged daemon, and copies onto the kill ring.

{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.local.wm;

  stateDir = "\${XDG_RUNTIME_DIR:-/run/user/$(${pkgs.coreutils}/bin/id -u)}/wm-bridge";

  watchdog = pkgs.writeShellScriptBin "wm-watchdog" ''
    set -u
    dir="${stateDir}"
    counter="$dir/watchdog-fails"
    ${pkgs.coreutils}/bin/mkdir -p "$dir"

    if ${pkgs.coreutils}/bin/timeout ${cfg.watchdogTimeout} emacsclient --eval t > /dev/null 2>&1; then
      if [ -e "$counter" ]; then
        ${pkgs.coreutils}/bin/rm -f "$counter"
        echo "<5>wm-watchdog: Emacs responsive again"
      fi
      exit 0
    fi

    fails=$(${pkgs.coreutils}/bin/cat "$counter" 2> /dev/null || echo 0)
    fails=$((fails + 1))
    echo "$fails" > "$counter"
    echo "<5>wm-watchdog: Emacs unresponsive, consecutive failures $fails"

    if [ $((fails % ${toString cfg.watchdogFailures})) = 0 ]; then
      echo "<5>wm-watchdog: restarting emacs.service"
      systemctl --user --no-block restart emacs.service
      ${pkgs.libnotify}/bin/notify-send --urgency=critical \
        "Emacs daemon restarted" \
        "No reply for $((fails * ${cfg.watchdogInterval}))s, so the watchdog restarted it. SUPER+CTRL+ALT+R restarts it by hand." \
        || true
    fi
  '';

  selectionWatch = pkgs.writeShellScript "wm-selection-watch" ''
    ${pkgs.coreutils}/bin/cat > /dev/null
    [ "''${CLIPBOARD_STATE:-data}" = nil ] || hyprctl eval 'wm.kill_ring.selection_noticed()' > /dev/null 2>&1
    ${pkgs.coreutils}/bin/sleep 0.05
  '';

  clipboardWatch = pkgs.writeShellApplication {
    name = "wm-clipboard-watch";
    bashOptions = [ ];
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.wl-clipboard
    ];
    text = ''
      umask 077
      dir=$XDG_RUNTIME_DIR
      latest=$dir/wm-clipboard kind=$dir/wm-clipboard-type own=$dir/wm-clipboard-own
      join=$dir/wm-kill-join probe=$dir/wm-clipboard-probe probed=$dir/wm-clipboard-probed

      [ "''${CLIPBOARD_STATE:-data}" != data ] || [ -e "$own" ] ||
        hyprctl eval 'wm.kill_ring.clipboard_noticed()' > /dev/null 2>&1 &
      changed() { wait; hyprctl eval 'wm.kill_ring.clipboard_changed()' > /dev/null 2>&1; }
      offer_latest() {
        [ -s "$latest" ] || return 0
        touch "$own"
        wl-copy --type "$(cat "$kind")" < "$latest"
      }

      case "''${CLIPBOARD_STATE:-data}" in
        data) ;;
        nil)
          sleep 0.2
          wl-paste --list-types > /dev/null 2>&1 || offer_latest
          exit 0
          ;;
        *) exit 0 ;;
      esac

      new=$(mktemp -p "$dir" wm-clipboard.XXXXXX)
      trap 'rm -f "$new" "$new.joined"' EXIT
      cat > "$new"
      [ -s "$new" ] || exit 0

      if [ -e "$own" ]; then
        rm -f "$own"
        cmp -s "$new" "$latest" && exit 0
      fi
      if [ -e "$probe" ]; then
        rm -f "$probe"
        mv "$new" "$probed"
        offer_latest
        changed
        exit 0
      fi

      types=$(wl-paste --list-types 2> /dev/null)
      if ! grep -qiE '^(text/|utf8_string|string)' <<< "$types"; then
        grep -m1 '^image/' <<< "$types" > "$kind" && mv "$new" "$latest"
        changed
        exit 0
      fi

      replace=nil
      direction=$(cat "$join" 2> /dev/null)
      rm -f "$join"
      if [ -n "$direction" ] && [ -s "$latest" ] && [ "$(cat "$kind")" = text/plain ]; then
        case "$direction" in
          append) cat "$latest" "$new" > "$new.joined" ;;
          prepend) cat "$new" "$latest" > "$new.joined" ;;
        esac
        mv "$new.joined" "$new"
        replace=t
      fi
      echo text/plain > "$kind"
      cp "$new" "$new.joined"
      mv "$new.joined" "$latest"
      [ "$replace" = nil ] || offer_latest
      changed
      timeout 5 emacsclient -a false --eval "(wm-kill-ring-add \"$new\" $replace)" > /dev/null 2>&1
      exit 0
    '';
  };
in
{
  options.local.wm = {
    watchdogTimeout = lib.mkOption {
      type = lib.types.str;
      default = "2";
      description = "Seconds the watchdog waits for the Emacs daemon to answer.";
    };

    watchdogInterval = lib.mkOption {
      type = lib.types.str;
      default = "30";
      description = "Seconds between watchdog pings.";
    };

    watchdogFailures = lib.mkOption {
      type = lib.types.int;
      default = 3;
      description = "Consecutive failed pings after which the watchdog restarts emacs.service, and again after each further run of as many.";
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [ watchdog ];

    systemd.user.services.emacs.Service.TimeoutStopSec = "15s";

    systemd.user.services.wm-kill-ring = {
      Unit = {
        Description = "Keep the clipboard, and put text copied in other apps on the Emacs kill ring";
        PartOf = [ "hyprland-session.target" ];
        After = [ "hyprland-session.target" ];
      };
      Service = {
        ExecStart = "${pkgs.wl-clipboard}/bin/wl-paste --watch ${clipboardWatch}/bin/wm-clipboard-watch";
        Restart = "on-failure";
        RestartSec = 2;
      };
      Install.WantedBy = [ "hyprland-session.target" ];
    };

    systemd.user.services.wm-selection = {
      Unit = {
        Description = "Tell the window manager when an app selects text";
        PartOf = [ "hyprland-session.target" ];
        After = [ "hyprland-session.target" ];
      };
      Service = {
        ExecStart = "${pkgs.wl-clipboard}/bin/wl-paste --primary --watch ${selectionWatch}";
        Restart = "on-failure";
        RestartSec = 2;
      };
      Install.WantedBy = [ "hyprland-session.target" ];
    };

    systemd.user.services.wm-watchdog = {
      Unit.Description = "Restart a wedged Emacs daemon";
      Service = {
        Type = "oneshot";
        ExecStart = "${watchdog}/bin/wm-watchdog";
        LogLevelMax = "notice";
      };
    };

    systemd.user.timers.wm-watchdog = {
      Unit.Description = "Ping the Emacs daemon periodically";
      Timer = {
        OnStartupSec = cfg.watchdogInterval;
        OnUnitInactiveSec = cfg.watchdogInterval;
      };
      Unit.PartOf = [ "hyprland-session.target" ];
      Install.WantedBy = [ "hyprland-session.target" ];
    };
  };
}

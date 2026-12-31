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

  killRingAdd = pkgs.writeShellScript "wm-kill-ring-add" ''
    [ "''${CLIPBOARD_STATE:-data}" = data ] || exit 0
    umask 077
    text=$(${pkgs.coreutils}/bin/mktemp -p "$XDG_RUNTIME_DIR" wm-kill-ring.XXXXXX)
    trap '${pkgs.coreutils}/bin/rm -f "$text"' EXIT
    ${pkgs.coreutils}/bin/cat > "$text"
    ${pkgs.coreutils}/bin/timeout 5 emacsclient -a false \
      --eval "(wm-kill-ring-add \"$text\")" > /dev/null 2>&1 || true
  '';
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
        Description = "Put text copied in other apps on the Emacs kill ring";
        PartOf = [ "hyprland-session.target" ];
        After = [ "hyprland-session.target" ];
      };
      Service = {
        ExecStart = "${pkgs.wl-clipboard}/bin/wl-paste --type text --watch ${killRingAdd}";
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

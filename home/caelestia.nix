# Caelestia: the quickshell desktop shell and its Hyprland look, from upstream.

{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:

let
  cfg = config.local.wm;
  system = pkgs.stdenv.hostPlatform.system;
  hyprland = inputs.hyprland.packages.${system}.hyprland;
  facts = import ../hosts/facts.nix;

  fleetFacts = pkgs.writeText "FleetFacts.qml" ''
    import QtQuick

    QtObject {
        readonly property var wakes: (${
          builtins.toJSON (lib.mapAttrs (_: host: host.wakes) (lib.filterAttrs (_: host: host ? wakes) facts))
        })
        readonly property var forces: (${
          builtins.toJSON (
            lib.mapAttrs (_: host: host.forces) (lib.filterAttrs (_: host: host ? forces) facts)
          )
        })
        readonly property var standbys: (${
          builtins.toJSON (
            map
              (name: {
                inherit name;
                url = "http://${facts.${name}.tailscale}:9095";
                gateway = "http://${facts.${name}.tailscale}:9093";
              })
              (
                lib.sort (a: b: facts.${a}.standby < facts.${b}.standby) (
                  lib.attrNames (lib.filterAttrs (_: host: host ? standby) facts)
                )
              )
          )
        })
        readonly property string agentStore: "http://${
          (lib.findFirst (host: host.agentStore or false) null (lib.attrValues facts)).tailscale
        }:9096"
        readonly property var guests: (${
          builtins.toJSON (
            lib.mapAttrs (_: host: host.guestOf) (lib.filterAttrs (_: host: host ? guestOf) facts)
          )
        })
        readonly property var parityHosts: (${
          builtins.toJSON (lib.attrNames (lib.filterAttrs (_: host: host.parity or false) facts))
        })
        readonly property var sleepVerbs: (${
          builtins.toJSON (lib.mapAttrs (_: host: host.sleep) (lib.filterAttrs (_: host: host ? sleep) facts))
        })
    }
  '';

  cli = inputs.caelestia-shell.inputs.caelestia-cli.packages.${system}.default.overrideAttrs (old: {
    # Upstream replaces patchPhase without applying patches.
    postUnpack = (old.postUnpack or "") + ''
      patch -d "$sourceRoot" -p1 < ${./patches/caelestia-cli-shell-systemd.patch}
      patch -d "$sourceRoot" -p1 < ${./patches/caelestia-cli-shot-editor.patch}
    '';
    postInstall =
      (old.postInstall or "")
      + "\n"
      + ''
        ln -s ${config.local.wallpaper.schemeRoot} "$(find $out -path '*/caelestia/data/schemes' -type d)/wallpaper"
      '';
  });

  shell =
    (inputs.caelestia-shell.packages.${system}.with-cli.override {
      inherit hyprland;
      caelestia-cli = cli;
    }).overrideAttrs
      (
        old:
        let
          plugin = old.passthru.plugin.overrideAttrs (p: {
            patches = (p.patches or [ ]) ++ [
              ./patches/caelestia-storage-block-only.patch
              ./patches/caelestia-retro-plugin.patch
              ./patches/caelestia-swap-plugin.patch
            ];
          });
        in
        {
          buildInputs = map (i: if i == old.passthru.plugin then plugin else i) old.buildInputs;
          passthru = old.passthru // {
            inherit plugin;
          };
          patches =
            (old.patches or [ ])
            ++ [
              ./patches/caelestia-wm.patch
              ./patches/caelestia-vpn.patch
              ./patches/caelestia-click-popouts.patch
              ./patches/caelestia-dashboard-current-tab.patch
              ./patches/caelestia-dashboard-still-tabs.patch
              ./patches/caelestia-agenda.patch
              ./patches/caelestia-retro.patch
              ./patches/caelestia-dashboard-tab-spacing.patch
              ./patches/caelestia-lock-wallpaper.patch
              ./patches/caelestia-notif-groups.patch
              ./patches/caelestia-agents.patch
              ./patches/caelestia-notif-top.patch
              ./patches/caelestia-swap.patch
              ./patches/caelestia-app-keys.patch
            ]
            ++ cfg.caelestia.patches;
          postPatch = (old.postPatch or "") + ''
            cp -r --no-preserve=mode ${../quickshell/caelestia}/. .
            cp --no-preserve=mode ${fleetFacts} modules/dashboard/performance/FleetFacts.qml
            cp -r --no-preserve=mode ${pkgs.catppuccin-sddm}/share/sddm/themes/catppuccin-mocha-mauve/{icons,backgrounds} assets/
            install -Dm644 ${pkgs.noto-fonts}/share/fonts/noto/NotoSans.ttf assets/fonts/NotoSans.ttf
            sed -i 's/^        Weather.reload();/&\n        WallpaperClasses.refresh();\n        DiskSnapshot.prepare();/' shell.qml
            sed -i 's/^        Weather.reload();/&\n        Agenda.start();/' shell.qml
            sed -i 's/^import qs.components.misc$/&\nimport qs.services/; s/^        onLockedChanged: {$/&\n            Agenda.locked = locked;/' modules/lock/Lock.qml
            grep -q 'Agenda.locked' modules/lock/Lock.qml && grep -q 'Agenda.start' shell.qml
            sed -i 's/^    WmOverlay {}/&\n    Veil {}\n    WindowFill {}/; s/^import qs.modules.wmoverlay/import qs.modules.veil\nimport qs.modules.windowfill\n&/' shell.qml
            grep -q 'WindowFill {}' shell.qml && grep -q 'import qs.modules.windowfill' shell.qml
            sed -i 's/flickableDirection: Flickable.HorizontalFlick/&\n            interactive: false/' modules/dashboard/Content.qml
            sed -i 's/screenState.launcher || screenState.session ? WlrKeyboardFocus.OnDemand/screenState.launcher || screenState.session || (screenState.dashboard \&\& !Agenda.unasked) ? WlrKeyboardFocus.OnDemand/' modules/drawers/ContentWindow.qml
            sed -i 's/if (!conf.dashboard.showOnHover && s.dashboard/& \&\& !Agenda.unasked/; s/^    HyprlandFocusGrab {$/    Shortcut {\n        sequence: "Escape"\n        enabled: root.screenState.dashboard\n        onActivated: root.screenState.dashboard = false\n    }\n\n&/' modules/drawers/ContentWindow.qml
            sed -i 's/Quickshell.execDetached(\["swappy", "-f", path\]);/ShotEditor.open(path);/; s/^import qs.services$/&\nimport qs.modules.shoteditor/' modules/areapicker/Picker.qml
            sed -i 's/^        Weather.reload();/&\n        ShotEditor;/; s/^import qs.modules.veil$/import qs.modules.shoteditor\n&/' shell.qml
            grep -q 'ShotEditor.open(path)' modules/areapicker/Picker.qml && [ "$(grep -ci 'shoteditor' shell.qml)" = 2 ]
            sed -i 's/^    HyprlandFocusGrab {$/    readonly property bool takesClicks: interactions.containsMouse || focusGrab.active\n    onTakesClicksChanged: WmState.overPanel(screen.name, takesClicks)\n\n&/' modules/drawers/ContentWindow.qml
            grep -q 'WmState.overPanel' modules/drawers/ContentWindow.qml
            [ "$(grep -c 'Agenda.unasked' modules/drawers/ContentWindow.qml)" = 2 ] && grep -q 'sequence: "Escape"' modules/drawers/ContentWindow.qml
          '';
        }
      );

  hyprModules = [
    "env"
    "general"
    "input"
    "misc"
    "animations"
    "decoration"
    "group"
    "rules"
    "gestures"
  ];

  schemeFile = "${config.xdg.stateHome}/caelestia/scheme.json";

  chromiumTheme = pkgs.writeShellApplication {
    name = "caelestia-chromium-theme";
    runtimeInputs = [
      pkgs.jq
      pkgs.procps
    ];
    text = ''
      policy="${config.xdg.stateHome}/caelestia/chromium-policy.json"
      [ -s "${schemeFile}" ] || exit 0
      jq -c '{BrowserThemeColor: ("#" + .colours.surface), BrowserColorScheme: (if .mode == "light" then "light" else "dark" end)}' \
        "${schemeFile}" > "$policy.tmp"
      mv "$policy.tmp" "$policy"
      if pgrep -x -u "$(id -u)" chromium > /dev/null; then
        ${pkgs.chromium}/bin/chromium --refresh-platform-policy --no-startup-window || true
      fi
    '';
  };

  windowFill = pkgs.writeShellApplication {
    name = "window-fill";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.socat
    ];
    text = ''
      mode=$1
      fill=$2
      if [ "$mode" = plain ]; then lit=nil; else lit=t; fi
      timeout 1 emacsclient --eval "(when (fboundp 'wm-light-windows) (wm-light-windows $lit \"$fill\"))" > /dev/null 2>&1 &

      shown_file="$XDG_RUNTIME_DIR/window-fill-shown"
      target_file="$XDG_RUNTIME_DIR/window-fill-target"
      from=$(cat "$shown_file" 2>/dev/null || true)
      last_mode=$(cut -d" " -f1 "$target_file" 2>/dev/null || true)
      if [ -z "$from" ] || [ "$last_mode" = "$mode" ]; then from=$fill; fi
      request="$mode $fill $$"
      echo "$request" > "$target_file"

      kitty_colour() {
        printf '\eP@kitty-cmd{"cmd":"set-colors","version":[0,26,0],"no_response":true,"payload":{"all":true,"configured":true,"colors":{"background":%d}}}\e\134' "$1"
      }

      mix() {
        echo $((($1 * (100 - $3) + $2 * $3) / 100))
      }

      fade() {
        local a=$((16#''${from#\#})) b=$((16#''${fill#\#})) share colour
        for share in 43 77 93 98 100; do
          [ "$(cat "$target_file")" = "$request" ] || return 0
          colour=$((($(mix $((a >> 16)) $((b >> 16)) "$share") << 16) \
            | ($(mix $((a >> 8 & 255)) $((b >> 8 & 255)) "$share") << 8) \
            | $(mix $((a & 255)) $((b & 255)) "$share")))
          printf '#%06x\n' "$colour" > "$shown_file"
          kitty_colour "$colour"
          sleep 0.022
        done
      }

      echo "$fill" > "$shown_file"
      for socket in "$XDG_RUNTIME_DIR"/kitty-*; do
        [ -S "$socket" ] || continue
        fade | timeout 2 socat -u - "UNIX-CONNECT:$socket" > /dev/null 2>&1 &
      done
    '';
  };

  heldFlag = "$XDG_RUNTIME_DIR/caelestia-locked";

  fallbackLockConfig = pkgs.writeText "hyprlock-fallback.conf" ''
    background {
      color = rgb(1e1e2e)
    }
    input-field {
      size = 320, 56
      outer_color = rgb(cba6f7)
      inner_color = rgb(181825)
      font_color = rgb(cdd6f4)
      check_color = rgb(f9e2af)
      fail_color = rgb(f38ba8)
      halign = center
      valign = center
    }
  '';

  fallbackLock = pkgs.writeShellApplication {
    name = "caelestia-fallback-lock";
    runtimeInputs = [
      pkgs.hyprlock
      pkgs.coreutils
    ];
    text = ''
      [ -e "${heldFlag}" ] || exit 0
      hyprlock --config ${fallbackLockConfig}
      rm -f "${heldFlag}"
    '';
  };

  hyprFiles = [
    "variables.lua"
    "utils/functions.lua"
    "utils/json.lua"
    "scheme/default.lua"
  ]
  ++ map (m: "hyprland/${m}.lua") hyprModules;
in
{
  imports = [ inputs.caelestia-shell.homeManagerModules.default ];

  options.local.wm.caelestia = {
    hyprModules = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      readOnly = true;
      default = hyprModules;
      description = "Caelestia's Hyprland modules, required in order by hyprland.lua.";
    };
    vars = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.oneOf [
          lib.types.str
          lib.types.int
          lib.types.float
          lib.types.bool
        ]
      );
      default = { };
      description = "Overrides of Caelestia's Hyprland variables.lua.";
    };
    patches = lib.mkOption {
      type = lib.types.listOf lib.types.path;
      default = [ ];
      description = "Extra patches for this host's Caelestia shell.";
    };
  };

  config = lib.mkIf cfg.enable {
    programs.caelestia = {
      enable = true;
      package = shell;
      systemd.target = "hyprland-session.target";
      cli = {
        enable = true;
        package = cli;
        settings.theme = lib.genAttrs [
          "enableGtk"
          "enableQt"
          "enableHtop"
          "enableBtop"
          "enableNvtop"
          "enableZed"
          "enableChromium"
          "enableDiscord"
          "enableSpicetify"
          "enablePandora"
          "enableWarp"
          "enableCava"
        ] (_: false);
      };
    };

    # Caelestia's Auto resolves en_GB's imperial measurement system to Fahrenheit.
    home.activation.caelestiaUnits = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      f="${config.xdg.configHome}/caelestia/shell.json"
      mkdir -p "$(dirname "$f")"
      [ -s "$f" ] || echo '{}' > "$f"
      ${lib.getExe pkgs.jq} '.services.weatherUnits //= "Celsius" | .services.clockFormat //= "TwentyFourHour"' "$f" > "$f.tmp"
      mv "$f.tmp" "$f"
    '';

    home.activation.caelestiaVpnIcon = lib.hm.dag.entryAfter [ "caelestiaUnits" ] ''
      f="${config.xdg.configHome}/caelestia/shell.json"
      ${lib.getExe pkgs.jq} '
        .bar.statusIcons = ((.bar.statusIcons // [
          {id: "lockStatus", enabled: true},
          {id: "audio", enabled: false},
          {id: "microphone", enabled: false},
          {id: "kbLayout", enabled: false},
          {id: "network", enabled: true},
          {id: "bluetooth", enabled: true},
          {id: "battery", enabled: true}
        ]) | if any(.id == "vpn") then . else map(if .id == "network" then ., {id: "vpn", enabled: true} else . end) end)
      ' "$f" > "$f.tmp"
      mv "$f.tmp" "$f"
    '';

    home.activation.caelestiaGeneral = lib.hm.dag.entryAfter [ "caelestiaVpnIcon" ] ''
      f="${config.xdg.configHome}/caelestia/shell.json"
      ${lib.getExe pkgs.jq} '.general.battery.criticalLevel = 0 | .general.apps.terminal = ["eshell-terminal"]' "$f" > "$f.tmp"
      mv "$f.tmp" "$f"
    '';

    # Chromium rewrites Preferences from memory on exit, and vertical tabs have no policy.
    home.activation.chromiumVerticalTabs = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      f="${config.xdg.configHome}/chromium/Default/Preferences"
      if [ -s "$f" ] && ! ${pkgs.procps}/bin/pgrep -x -u "$(id -u)" chromium > /dev/null; then
        ${lib.getExe pkgs.jq} -c '.vertical_tabs.enabled = true' "$f" > "$f.tmp"
        mv "$f.tmp" "$f"
      fi
    '';

    home.packages = [
      pkgs.imv
      windowFill
    ];

    xdg.mimeApps.defaultApplications = lib.genAttrs [
      "image/png"
      "image/jpeg"
      "image/webp"
      "image/gif"
    ] (_: "imv-dir.desktop");

    home.pointerCursor = {
      package = pkgs.bibata-cursors;
      name = "Bibata-Modern-Classic";
      size = 24;
      gtk.enable = true;
    };

    local.wm.caelestia.vars = {
      cursorTheme = config.home.pointerCursor.name;
      cursorSize = config.home.pointerCursor.size;
      windowOpacity = 0.9;
    };

    xdg.configFile =
      lib.listToAttrs (
        map (f: lib.nameValuePair "hypr/${f}" { source = "${inputs.caelestia-dots}/hypr/${f}"; }) hyprFiles
      )
      // {
        "menus/applications.menu".text =
          builtins.readFile "${pkgs.kdePackages.plasma-workspace}/etc/xdg/menus/plasma-applications.menu";
        "hypr/hyprland/rules.lua".text =
          builtins.replaceStrings [ "    \"discord|equibop|vesktop\", -- Discord clients\n" ] [ "" ]
            (builtins.readFile "${inputs.caelestia-dots}/hypr/hyprland/rules.lua");
      };

    systemd.user.services.caelestia.Service.MemoryHigh = "1500M";

    # A shell that dies holding the session lock leaves Hyprland showing its crashed-lock screen.
    systemd.user.services.caelestia.Service.ExecStopPost =
      "${pkgs.bash}/bin/sh -c '[ \"\$SERVICE_RESULT\" = success ] || ${pkgs.systemd}/bin/systemd-run --user --collect --quiet --unit=caelestia-fallback-lock ${lib.getExe fallbackLock} || true'";

    systemd.user.paths.caelestia-chromium-theme = {
      Unit.Description = "Watch the Caelestia scheme for Chromium";
      Path.PathChanged = schemeFile;
      Install.WantedBy = [ "default.target" ];
    };

    systemd.user.services.caelestia-chromium-theme = {
      Unit.Description = "Theme Chromium from the Caelestia scheme";
      Service = {
        Type = "oneshot";
        ExecStart = lib.getExe chromiumTheme;
      };
      Install.WantedBy = [ "default.target" ];
    };

    systemd.user.services.hyprpolkitagent = {
      Unit = {
        Description = "Polkit authentication agent";
        PartOf = [ "hyprland-session.target" ];
        After = [ "hyprland-session.target" ];
      };
      Service = {
        ExecStart = "${pkgs.hyprpolkitagent}/libexec/hyprpolkitagent";
        Restart = "on-failure";
        RestartSec = 2;
      };
      Install.WantedBy = [ "hyprland-session.target" ];
    };
  };
}

# Hyprland session: Caelestia's look over the core scrolling layout, generated keybinds.

{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.local.wm;

  suspendUnlessPlaying = pkgs.writeShellScript "suspend-unless-playing" ''
    grep -q closed /proc/acpi/button/lid/*/state || exit 0
    ${lib.getExe config.programs.caelestia.cli.package} shell idleInhibitor isEnabled 2>/dev/null | grep -qx true && exit 0
    ${pkgs.playerctl}/bin/playerctl --all-players status 2>/dev/null | grep -qx Playing || systemctl suspend
  '';

  luaStr = s: "\"" + lib.escape [ "\\" "\"" ] s + "\"";
  luaVal =
    v:
    if lib.isBool v then
      (if v then "true" else "false")
    else if lib.isInt v || lib.isFloat v then
      toString v
    else
      luaStr (toString v);
  luaTable =
    attrs: "{ ${lib.concatStringsSep ", " (lib.mapAttrsToList (k: v: "${k} = ${luaVal v}") attrs)} }";

  hyprSettings = {
    "general.layout" = "scrolling";
    "general.allow_tearing" = false;
    "render.cm_auto_hdr" = 0;

    "scrolling.column_width" = 0.5;
    "scrolling.explicit_column_widths" = "0.333, 0.5, 0.667, 1.0";
    "scrolling.focus_fit_method" = 1;
    "scrolling.fullscreen_on_one_column" = false;
    "scrolling.follow_focus" = true;
    "scrolling.wrap_focus" = false;

    "input.kb_layout" = "gb";
    "input.kb_options" = "caps:none";
    "input.follow_mouse" = 2;
    "input.mouse_refocus" = false;
    "input.float_switch_override_focus" = 0;
    "input.focus_on_close" = 0;
  };

  settingsLua = ''
    hl.monitor({ output = "", scale = 1 })

    local home = os.getenv("HOME")
    local hypr = home .. "/.config/hypr"
    package.path = package.path .. ";" .. home .. "/.config/caelestia/?.lua"

    local function seed(src, dst)
        local existing = io.open(dst)
        if existing then
            existing:close()
            return
        end
        local input = io.open(src, "r")
        if not input then return end
        local out = io.open(dst, "w")
        if out then
            out:write(input:read("*a"))
            out:close()
        end
        input:close()
    end
    seed(hypr .. "/scheme/default.lua", hypr .. "/scheme/current.lua")

    local vars = require("variables")
    for k, v in pairs(${luaTable cfg.caelestia.vars}) do vars[k] = v end
    local userVarsOk, userVars = pcall(require, "hypr-vars")
    if userVarsOk and type(userVars) == "table" then
        for k, v in pairs(userVars) do vars[k] = v end
    end

    ${lib.concatMapStringsSep "\n" (m: "require(${luaStr "hyprland.${m}"})") cfg.caelestia.hyprModules}

    hl.config({
    ${lib.concatStringsSep ",\n" (
      lib.mapAttrsToList (k: v: "  [${luaStr k}] = ${luaVal v}") hyprSettings
    )}
    })

    local scheme = require("scheme.current")
    hl.config({
      ["general.border_size"] = 2,
      ["general.col.active_border"] = "rgb(" .. scheme.primary .. ")",
      ["general.col.inactive_border"] = "rgb(" .. scheme.outline .. ")",
      ["decoration.shadow.color"] = "rgba(" .. scheme.primary .. "55)",
      ["decoration.shadow.color_inactive"] = "rgba(00000030)",
      ["decoration.dim_inactive"] = true,
      ["decoration.dim_strength"] = 0.08,
    })

    hl.env("QT_QPA_PLATFORMTHEME", "gtk3")
    for _, leaf in ipairs({ "border", "fadeSwitch", "fadeShadow", "fadeDim" }) do
      hl.animation({ leaf = leaf, enabled = false })
    end
    hl.animation({ leaf = "workspaces", enabled = true, speed = 5, bezier = "standard", style = "slidevert" })
    hl.window_rule({ match = { class = "org.kde.ksshaskpass" }, float = true, center = true, pin = true, stay_focused = true })
    hl.window_rule({ match = { class = "^(emacs)$", title = "^(liana-note)$" }, float = true, center = true, no_shadow = true, size = "(monitor_w*0.5) (monitor_h*0.45)" })
    hl.window_rule({ match = { class = "^(emacs)$", title = "^(wm-reopen:.*)$" }, workspace = "special:reopen silent", no_initial_focus = true })
    hl.window_rule({ match = { class = "^(liana-chat-beside)$" }, tile = true })
    hl.window_rule({ match = { class = "^(liana-chat)$" }, float = true, center = true, no_shadow = true, size = "(monitor_w*0.55) (monitor_h*0.75)" })
    hl.layer_rule({ match = { namespace = "caelestia-veil" }, no_anim = true })
    hl.window_rule({ match = { class = "kitty" }, focus_on_activate = false })
    hl.window_rule({ match = { class = "fdm" }, focus_on_activate = false })
    hl.window_rule({ match = { class = ".*" }, suppress_event = "maximize" })

    package.path = hypr .. "/?.lua;" .. hypr .. "/?/init.lua;" .. package.path
    for name in pairs(package.loaded) do
        if name == "wm" or name:sub(1, 3) == "wm." then package.loaded[name] = nil end
    end
    require("wm")

    hl.on("hyprland.start", function()
        hl.exec_cmd("hyprctl setcursor " .. vars.cursorTheme .. " " .. vars.cursorSize)
    end)
  '';

  dirs = {
    h = "l";
    n = "d";
    p = "u";
    l = "r";
  };

  dirNames = {
    l = "left";
    d = "down";
    u = "up";
    r = "right";
  };

  wmCall = call: "function() wm.${call} end";

  opposite = {
    l = "r";
    r = "l";
    u = "d";
    d = "u";
  };

  selectFocusKeys = lib.mapAttrs' (
    key: dir:
    lib.nameValuePair "sel-focus-${dir}" {
      inherit key;
      mods = "";
      owner = "hyprland";
      checkpoint = false;
      dispatch = wmCall "focus_within(${luaStr dir})";
      desc = "focus ${dirNames.${dir}} within the selection";
    }
  ) dirs;

  resizeKeys = {
    column-wider = top "equal" (wmCall "resize_column(\"+\")") "wider column";
    column-narrower = top "minus" (wmCall "resize_column(\"-\")") "narrower column, then scroll on";
    column-wider-fine = hyprKey "SUPER CTRL" "equal" (wmCall "resize_column(0.02)") "slightly wider";
    column-narrower-fine =
      hyprKey "SUPER CTRL" "minus" (wmCall "resize_column(-0.02)")
        "slightly narrower";
    row-taller = hyprKey "SUPER SHIFT" "equal" (wmCall "resize_row(0.1)") "taller row";
    row-shorter = hyprKey "SUPER SHIFT" "minus" (wmCall "resize_row(-0.1)") "shorter row";
    row-taller-fine =
      hyprKey "SUPER CTRL SHIFT" "equal" (wmCall "resize_row(0.02)")
        "slightly taller row";
    row-shorter-fine =
      hyprKey "SUPER CTRL SHIFT" "minus" (wmCall "resize_row(-0.02)")
        "slightly shorter row";
  };

  focusKeys = lib.mapAttrs' (
    key: dir:
    lib.nameValuePair "focus-${dir}" {
      inherit key;
      owner = "bridge";
      elisp = "wm-focus-${dir}";
      dispatch = wmCall "focus_dir(${luaStr dir})";
      reverse = wmCall "focus_dir(${luaStr opposite.${dir}})";
      desc = "focus ${dirNames.${dir}}, crossing into Emacs splits";
    }
  ) dirs;

  moveKeys = lib.mapAttrs' (
    key: dir:
    lib.nameValuePair "move-${dir}" {
      inherit key;
      mods = "SUPER SHIFT";
      owner = "hyprland";
      dispatch = wmCall "move(${luaStr dir})";
      reverse = wmCall "move(${luaStr opposite.${dir}})";
      desc = "move window or selection ${dirNames.${dir}}";
    }
  ) dirs;

  workspaceKeys = lib.listToAttrs (
    lib.concatMap (n: [
      {
        name = "workspace-${n}";
        value = {
          key = n;
          owner = "hyprland";
          dispatch = "hl.dsp.focus({ workspace = ${n} })";
          desc = "workspace ${n}";
          mark = true;
        };
      }
      {
        name = "send-${n}";
        value = {
          key = n;
          mods = "SUPER SHIFT";
          owner = "hyprland";
          dispatch = "hl.dsp.window.move({ workspace = ${n} })";
          desc = "send window to workspace ${n}";
        };
      }
    ]) (map toString (lib.range 1 9))
  );

  hyprKey = mods: key: dispatch: desc: {
    inherit
      mods
      key
      dispatch
      desc
      ;
    owner = "hyprland";
  };
  both =
    mods: key: forward: backward: desc:
    hyprKey mods key "hl.dsp.${forward}" desc // { reverse = "hl.dsp.${backward}"; };
  sub = hyprKey "";
  subShift = hyprKey "SHIFT";
  top = hyprKey "SUPER";
  escape = hyprKey "SUPER CTRL ALT";

  shell = name: "hl.dsp.global(${luaStr "caelestia:${name}"})";
  browser = "hl.dsp.exec_cmd(${luaStr "uwsm app -- \"$(xdg-settings get default-web-browser)\""})";
  liana = kind: "hl.dsp.exec_cmd(${luaStr "liana-window ${kind}"})";
  shellKey =
    mods: key: name: desc:
    hyprKey mods key (shell name) desc;
  lockedKey =
    mods: key: dispatch: desc:
    hyprKey mods key dispatch desc
    // {
      flags = [
        "locked"
        "dont_inhibit"
      ];
    };

  wpctl = args: "hl.dsp.exec_cmd(${luaStr "wpctl ${args}"})";

  mediaKeys = {
    media-play = lockedKey "" "XF86AudioPlay" (shell "mediaToggle") "play or pause media";
    media-pause = lockedKey "" "XF86AudioPause" (shell "mediaToggle") "play or pause media";
    media-next = lockedKey "" "XF86AudioNext" (shell "mediaNext") "next track";
    media-prev = lockedKey "" "XF86AudioPrev" (shell "mediaPrev") "previous track";
    media-stop = lockedKey "" "XF86AudioStop" (shell "mediaStop") "stop media";
    volume-up = lockedKey "" "XF86AudioRaiseVolume" (shell "volumeUp") "volume up" // {
      flags = [
        "locked"
        "dont_inhibit"
        "repeating"
      ];
    };
    volume-down = lockedKey "" "XF86AudioLowerVolume" (shell "volumeDown") "volume down" // {
      flags = [
        "locked"
        "dont_inhibit"
        "repeating"
      ];
    };
    volume-mute = lockedKey "" "XF86AudioMute" (wpctl "set-mute @DEFAULT_AUDIO_SINK@ toggle") "mute";
    mic-mute =
      lockedKey "" "XF86AudioMicMute" (wpctl "set-mute @DEFAULT_AUDIO_SOURCE@ toggle")
        "mute microphone";
    brightness-up = lockedKey "" "XF86MonBrightnessUp" (shell "brightnessUp") "brightness up";
    brightness-down = lockedKey "" "XF86MonBrightnessDown" (shell "brightnessDown") "brightness down";
    screenshot-output =
      lockedKey "" "Print" "hl.dsp.exec_cmd(\"caelestia screenshot\")"
        "screenshot output";
  };

  emacsKey = mods: key: elisp: desc: {
    inherit
      mods
      key
      elisp
      desc
      ;
    owner = "emacs";
  };

  typing = b: b // { insert = true; };

  killRingKey = key: call: desc: {
    inherit key desc;
    owner = "hyprland";
    dispatch = wmCall "apps.text(${luaStr call})";
    checkpoint = false;
  };

  killRing = {
    kill-region = killRingKey "k" "C-k" "kill the selected text";
    kill-ring-save = killRingKey "w" "C-w" "copy the selected text";
    yank = killRingKey "y" "C-y" "paste the latest kill";
    yank-pop = killRingKey "y" "M-y" "replace the yanked text with an older kill";
  };
  metaKeys = [
    "yank-pop"
  ];

  killRingKeypad = lib.mapAttrs' (
    name: b:
    lib.nameValuePair "kp-${name}" (
      b
      // {
        mods = "";
        prefix = lib.optional (lib.elem name metaKeys) "m";
      }
    )
  ) killRing;

  grouped = group: lib.mapAttrs (_: b: b // { inherit group; });
in
{
  imports = [
    ./wm-keys.nix
    ./wm-apps.nix
    ./wm-app-layers.nix
    ./wm-bridge.nix
    ./caelestia.nix
    ./wallpaper.nix
  ];

  config = {
    programs.kitty = {
      enable = true;
      settings = {
        allow_remote_control = "socket-only";
        listen_on = "unix:\${XDG_RUNTIME_DIR}/kitty-{kitty_pid}";
      };
    };

    xdg.configFile."hypr/wm".source = ./hypr/wm;

    local.wm.keys =
      grouped "focus" (
        focusKeys
        // lib.filterAttrs (name: _: lib.hasPrefix "workspace-" name) workspaceKeys
        // {
          workspace-last = top "grave" "hl.dsp.focus({ workspace = \"previous\" })" "last workspace" // {
            mark = true;
          };
          ace = top "f" (wmCall "ace(\"jump\")") "find any window or Emacs split by label" // {
            checkpoint = false;
            mark = true;
          };
          workspace-next =
            both "SUPER ALT" "n" "focus({ workspace = \"r+1\" })" "focus({ workspace = \"r-1\" })"
              "next workspace"
            // {
              mark = true;
            };
          workspace-previous =
            both "SUPER ALT" "p" "focus({ workspace = \"r-1\" })" "focus({ workspace = \"r+1\" })"
              "previous workspace"
            // {
              mark = true;
            };
          monitor-right =
            both "SUPER CTRL ALT" "l" "focus({ monitor = \"r\" })" "focus({ monitor = \"l\" })"
              "monitor to the right";
          monitor-left =
            both "SUPER CTRL ALT" "h" "focus({ monitor = \"l\" })" "focus({ monitor = \"r\" })"
              "monitor to the left";
          strip-start = top "a" (wmCall "focus_edge(false)") "first window of the strip" // {
            reverse = wmCall "focus_edge(true)";
          };
          strip-end = top "e" (wmCall "focus_edge(true)") "last window of the strip" // {
            reverse = wmCall "focus_edge(false)";
          };
          mark-pop = top "bracketleft" (wmCall "mark_pop()") "pop the unified mark ring" // {
            checkpoint = false;
          };
          mark-unpop = top "bracketright" (wmCall "mark_unpop()") "unpop the unified mark ring" // {
            checkpoint = false;
          };
          align = top "z" (wmCall "align_left()") "scroll the focused column to the left edge" // {
            checkpoint = false;
          };
          scroll-right = top "v" (wmCall "pan(1)") "scroll the view right" // {
            checkpoint = false;
            reverse = wmCall "pan(-1)";
          };
          scroll-left = top "b" (wmCall "pan(-1)") "scroll the view left" // {
            checkpoint = false;
            reverse = wmCall "pan(1)";
          };
          scroll-right-page = hyprKey "SUPER ALT" "v" (wmCall "pan(8)") "scroll the view a screen right" // {
            checkpoint = false;
            reverse = wmCall "pan(-8)";
          };
          scroll-left-page = hyprKey "SUPER ALT" "b" (wmCall "pan(-8)") "scroll the view a screen left" // {
            checkpoint = false;
            reverse = wmCall "pan(8)";
          };
        }
      )
      // grouped "move" (
        moveKeys
        // lib.filterAttrs (name: _: lib.hasPrefix "send-" name) workspaceKeys
        // {
          send-next =
            both "SUPER ALT SHIFT" "n" "window.move({ workspace = \"r+1\" })"
              "window.move({ workspace = \"r-1\" })"
              "send window to the next workspace";
          send-previous =
            both "SUPER ALT SHIFT" "p" "window.move({ workspace = \"r-1\" })"
              "window.move({ workspace = \"r+1\" })"
              "send window to the previous workspace";
          send-monitor-right =
            both "SUPER CTRL ALT SHIFT" "l" "window.move({ monitor = \"r\" })"
              "window.move({ monitor = \"l\" })"
              "send window to the monitor right";
          send-monitor-left =
            both "SUPER CTRL ALT SHIFT" "h" "window.move({ monitor = \"l\" })"
              "window.move({ monitor = \"r\" })"
              "send window to the monitor left";
        }
      )
      // grouped "size" (
        resizeKeys
        // {
          fullscreen =
            hyprKey "SUPER SHIFT" "f" "hl.dsp.window.fullscreen({ mode = \"fullscreen\" })"
              "toggle fullscreen";
        }
      )
      // grouped "media" mediaKeys
      // grouped "edit" {
        cut = top "k" (wmCall "cut()") "kill to the edge, remembered for yank";
        paste = top "y" (wmCall "paste()") "yank below the focused window";
        replace = top "r" (wmCall "replace()") "yank over the focused window";
        close = top "d" (wmCall "close()") "close window or selection";
        evict = top "q" (wmCall "evict()") "evict to the nearer edge";
        rotate = top "t" (wmCall "rotate(true)") "rotate clockwise";
        rotate-back = hyprKey "SUPER SHIFT" "t" (wmCall "rotate(false)") "rotate anticlockwise";
        undo = top "u" (wmCall "undo()") "undo" // {
          checkpoint = false;
          reverse = wmCall "redo()";
        };
        undo-chord = hyprKey "SUPER CTRL" "slash" (wmCall "undo()") "undo" // {
          checkpoint = false;
        };
        redo = hyprKey "SUPER ALT" "slash" (wmCall "redo()") "redo" // {
          checkpoint = false;
        };
      }
      // grouped "select" {
        select-row = top "x" (wmCall "select_row()") "select the row";
        select-column = hyprKey "SUPER SHIFT" "x" (wmCall "select_column()") "select the column";
        select-window = top "m" (wmCall "toggle_select()") "select the window, again to drop it";
        select-window-column = hyprKey "SUPER ALT" "m" (wmCall "select_column()") "select the column";
        select-all = hyprKey "SUPER CTRL ALT" "m" (wmCall "select_workspace()") "select the workspace";
        select-none = top "g" (wmCall "clear_selection()") "drop the selection" // {
          checkpoint = false;
        };
        select-toggle = top "Tab" (wmCall "toggle_select()") "add or remove from the selection";
        select-mode = hyprKey "SUPER SHIFT" "Tab" (wmCall "select_mode()") "SELECT state";
        ace-select = hyprKey "SUPER ALT" "f" (wmCall "ace(\"select\")") "select any window by label" // {
          checkpoint = false;
        };
      }
      // grouped "launch" {
        eshell-here = {
          key = "Return";
          owner = "bridge";
          elisp = "wm-eshell-here";
          dispatch = "hl.dsp.exec_cmd(\"kitty\")";
          desc = "eshell at the focused window's cwd";
          insert = true;
        };
        term-here = {
          key = "Return";
          mods = "SUPER SHIFT";
          owner = "bridge";
          elisp = "wm-term-here";
          dispatch = "hl.dsp.exec_cmd(\"kitty\")";
          desc = "terminal at the focused window's cwd";
          insert = true;
        };
        open = typing (shellKey "SUPER" "o" "launcher" "open an application");
        launcher = typing (shellKey "SUPER" "space" "launcher" "application launcher");
      }
      // grouped "shell" {
        keybinds = shellKey "SUPER" "slash" "keybinds" "keybind reference";
        app-keys = hyprKey "SUPER SHIFT" "slash" (wmCall "apps.sheet()") "keys of the focused app" // {
          checkpoint = false;
        };
        clear-notifications = lockedKey "CTRL ALT" "c" (shell "clearNotifs") "clear notifications";
      }
      // grouped "session" {
        session-menu = typing (shellKey "CTRL ALT" "Delete" "session" "session menu");
      }
      // grouped "escape" {
        escape-emacs-restart =
          escape "r" "hl.dsp.exec_cmd(\"systemctl --user restart emacs.service\")"
            "restart the Emacs daemon";
        escape-terminal = typing (
          escape "e" "hl.dsp.exec_cmd(\"kitty\")" "terminal not depending on Emacs"
        );
        escape-panic =
          escape "p" "hl.dsp.exec_cmd(\"${cfg.panicCommand}\")"
            "make bridge keys dispatch directly";
      };

    local.wm.keypad =
      grouped "launch" {
        kp-launcher = typing (hyprKey "" "space" (shell "launcher") "application launcher");
      }
      // grouped "shell" {
        kp-keybinds = hyprKey "" "slash" (shell "keybinds") "keybind reference";
        kp-app-keys = hyprKey "SHIFT" "slash" (wmCall "apps.sheet()") "keys of the focused app" // {
          checkpoint = false;
        };
      }
      // grouped "kill ring" killRingKeypad
      // lib.mapAttrs (_: b: b // { prefix = [ "x" ]; }) (
        grouped "edit" {
          kp-quit-app = sub "c" (wmCall "quit()") "quit the app, emacs frames only close";
          kp-close-window = sub "0" (wmCall "close()") "close window or selection";
          kp-kill-window = sub "k" (wmCall "close()") "close window or selection";
          kp-undo = sub "u" (wmCall "undo()") "undo" // {
            checkpoint = false;
          };
        }
        // grouped "size" {
          kp-only-window = sub "1" (wmCall "fill()") "fill, again to restore";
          kp-balance = subShift "equal" "hl.dsp.layout(\"fit visible\")" "fit all visible columns";
          kp-wider = subShift "bracketright" (wmCall "resize_column(\"+\")") "wider column";
          kp-narrower = subShift "bracketleft" (wmCall "resize_column(\"-\")") "narrower column";
          kp-taller = subShift "6" (wmCall "resize_row(0.1)") "taller row";
        }
        // grouped "focus" {
          kp-other-window = sub "o" "hl.dsp.window.cycle_next()" "other window";
          kp-switch-buffer =
            typing (emacsKey "" "b" "wm-switch-buffer" "switch buffer, window or browser tab")
            // {
              mark = true;
            };
        }
      )
      //
        lib.mapAttrs
          (
            _: b:
            b
            // {
              prefix = [
                "x"
                "w"
              ];
            }
          )
          (
            grouped "size" {
              kp-fill-row = sub "r" (wmCall "fill_row()") "fill row, again to restore";
              kp-fill-column = sub "c" (wmCall "fill_column()") "fill column, again to restore";
              kp-fit = sub "a" "hl.dsp.layout(\"fit active\")" "fit the active column";
            }
            // grouped "edit" {
              kp-float = sub "f" "hl.dsp.window.float()" "toggle floating";
            }
          )
      // lib.mapAttrs (_: b: b // { prefix = [ "c" ]; }) (
        grouped "launch" {
          kp-emacs = typing (sub "e" "hl.dsp.exec_cmd(\"emacs\")" "new Emacs frame on the daemon");
          kp-browser = typing (sub "b" browser "new window of the default browser");
        }
        // grouped "shell" {
          kp-dashboard = sub "d" (shell "dashboard") "dashboard";
          kp-sidebar = sub "i" (shell "sidebar") "notifications and quick settings";
          kp-liana-note = typing (sub "n" (liana "note") "fleeting note");
          kp-liana-scratch = typing (subShift "n" (liana "scratch") "scratchpad for today");
          kp-liana-chat = typing (sub "c" (liana "chat") "brainstorm with Claude");
          kp-view = sub "v" (wmCall "view()") "VIEW state" // {
            checkpoint = false;
          };
          kp-next-wallpaper = subShift "v" "hl.dsp.exec_cmd(\"wallpaper-theme next\")" "next wallpaper" // {
            checkpoint = false;
          };
        }
      )
      //
        lib.mapAttrs
          (
            _: b:
            b
            // {
              prefix = [
                "c"
                "g"
              ];
            }
          )
          (
            grouped "shell" {
              kp-grab-region = typing (sub "r" (shell "screenshot") "screenshot region or window");
              kp-grab-frozen = typing (sub "f" (shell "screenshotFreeze") "screenshot region of a frozen screen");
              kp-grab-output = typing (sub "o" "hl.dsp.exec_cmd(\"caelestia screenshot\")" "screenshot output");
            }
          )
      //
        lib.mapAttrs
          (
            _: b:
            b
            // {
              prefix = [
                "c"
                "s"
              ];
            }
          )
          (
            grouped "session" {
              kp-session-menu = typing (sub "x" (shell "session") "session menu");
              kp-lock = sub "l" (shell "lock") "lock";
              kp-emacs-restart =
                sub "r" "hl.dsp.exec_cmd(\"systemctl --user restart emacs.service\")"
                  "restart the Emacs daemon";
              kp-shell-restart =
                sub "c" "hl.dsp.exec_cmd(\"systemctl --user restart caelestia.service\")"
                  "restart the shell";
              kp-reload = subShift "r" "hl.dsp.exec_cmd(\"hyprctl reload\")" "reload Hyprland config";
              kp-suspend = sub "s" "hl.dsp.exec_cmd(\"systemctl suspend\")" "suspend";
              kp-log-out = sub "q" "hl.dsp.exit()" "log out";
            }
          )
      //
        lib.mapAttrs
          (
            _: b:
            b
            // {
              prefix = [
                "x"
                "p"
              ];
            }
          )
          (
            grouped "focus" {
              kp-project-switch = typing (emacsKey "" "p" "wm-project-switch" "switch project") // {
                mark = true;
              };
            }
            // grouped "launch" {
              kp-project-eshell = typing (emacsKey "" "e" "wm-project-eshell" "eshell in project root");
              kp-project-dired = typing (emacsKey "" "d" "wm-project-dired" "dired in project root");
              kp-project-magit = typing (emacsKey "" "g" "wm-project-magit" "magit status");
            }
          );

    local.wm.select = selectFocusKeys;

    wayland.windowManager.hyprland = {
      enable = true;
      package = null;
      portalPackage = null;
      configType = "lua";
      settings = { };
      extraConfig = ''
        ${settingsLua}
        dofile("${cfg.bindsFile}")
        hl.bind("switch:on:Lid Switch", function()
          hl.dispatch(${shell "lock"})
          hl.dispatch(hl.dsp.dpms({ action = "disable", monitor = "eDP-1" }))
          hl.dispatch(hl.dsp.exec_cmd("${suspendUnlessPlaying}"))
        end, { locked = true, description = "lid closed: lock, panel off, suspend unless playing or kept awake" })
        hl.bind("switch:off:Lid Switch", hl.dsp.dpms({ action = "enable", monitor = "eDP-1" }), { locked = true, description = "lid opened: panel on" })
        pcall(require, "hypr-user")
      '';
    };

    # KDE uses the NixOS portal set. Letting Home Manager generate its own
    # Hyprland-only portal directory hides xdg-desktop-portal-kde from KDE.
    xdg.portal.enable = lib.mkForce false;
  };
}

# Emacs layers for apps: one table per app, generating its keys, NORMAL state, hint panels and reference sheet.

{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.local.wm;

  luaStr = s: "\"" + lib.escape [ "\\" "\"" ] s + "\"";

  keyNames = {
    "/" = "slash";
    "-" = "minus";
    "=" = "equal";
    "." = "period";
    "," = "comma";
    ";" = "semicolon";
    "'" = "apostrophe";
    "[" = "bracketleft";
    "]" = "bracketright";
    "SPC" = "space";
    "RET" = "Return";
    "TAB" = "Tab";
    "DEL" = "BackSpace";
    "ESC" = "escape";
    "<delete>" = "Delete";
    "<left>" = "Left";
    "<right>" = "Right";
    "<up>" = "Up";
    "<down>" = "Down";
    "<home>" = "Home";
    "<end>" = "End";
    "<next>" = "Next";
    "<prior>" = "Prior";
  };
  shiftedNames = {
    "?" = "slash";
    "+" = "equal";
    "_" = "minus";
    "<" = "comma";
    ">" = "period";
    ":" = "semicolon";
  };

  modifiers = {
    "C-" = "CTRL";
    "M-" = "ALT";
    "S-" = "SHIFT";
  };

  parseChord =
    notation:
    let
      prefix = builtins.substring 0 2 notation;
      rest = builtins.substring 2 (-1) notation;
      inner = parseChord rest;
      letter = builtins.match "[A-Z]" notation != null;
    in
    if rest != "" && modifiers ? ${prefix} then
      inner // { mods = lib.unique ([ modifiers.${prefix} ] ++ inner.mods); }
    else if letter then
      {
        mods = [ "SHIFT" ];
        key = lib.toLower notation;
      }
    else if shiftedNames ? ${notation} then
      {
        mods = [ "SHIFT" ];
        key = shiftedNames.${notation};
      }
    else
      {
        mods = [ ];
        key = keyNames.${notation} or notation;
      };

  modString = chord: lib.concatStringsSep " " chord.mods;
  specOf =
    notation:
    let
      chord = parseChord notation;
    in
    lib.concatStringsSep "+" (chord.mods ++ [ chord.key ]);
  luaKey =
    notation:
    let
      chord = parseChord notation;
    in
    "{ ${luaStr (modString chord)}, ${luaStr chord.key} }";

  commandType = lib.types.submodule {
    options = {
      desc = lib.mkOption {
        type = lib.types.str;
        description = "What the key does, as shown on the reference sheet.";
      };
      send = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "App shortcuts this key stands for, in Emacs notation; they stop working by themselves.";
      };
      run = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Lua function of a count and a direction, in place of sending the keys.";
      };
      repeating = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Whether holding the key repeats it.";
      };
      inserts = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Whether the command leaves the app's NORMAL state.";
      };
      counts = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Whether the key builds the count or direction of the next command.";
      };
      group = lib.mkOption {
        type = lib.types.str;
        default = "app";
        description = "Section of the reference sheet.";
      };
    };
  };

  layerType = lib.types.submodule {
    options = {
      classes = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Lua patterns for the lower-case window class.";
      };
      programs = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Lua patterns for the name of the program owning the window.";
      };
      keys = lib.mkOption {
        type = lib.types.attrsOf (lib.types.nullOr commandType);
        default = { };
        description = "Keys in Emacs notation; null leaves one to the app.";
      };
      normal = lib.mkOption {
        type = lib.types.attrsOf (lib.types.nullOr commandType);
        default = { };
        description = "Keys of the app's own NORMAL state, on top of the others; none means no such state.";
      };
      dead = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Further shortcuts of the app that stop working.";
      };
    };
  };

  typesText =
    notation:
    let
      inherit (parseChord notation) key;
    in
    lib.stringLength key == 1 || lib.elem key (lib.attrValues (removeAttrs keyNames unprintable));
  unprintable = lib.filter (n: lib.hasPrefix "<" n) (lib.attrNames keyNames) ++ [
    "RET"
    "TAB"
    "DEL"
    "ESC"
  ];
  replaces = s: (lib.hasPrefix "C-" s || lib.hasPrefix "M-" s) && typesText s;

  bound = lib.filterAttrs (_: c: c != null);
  pathOf = lib.splitString " ";

  runOf = c: if c.run != null then c.run else "T.send(${lib.concatMapStringsSep ", " luaKey c.send})";

  compile =
    name: layer:
    let
      root = "app:${name}";
      keys = bound layer.keys;
      paths = lib.mapAttrsToList (notation: command: {
        path = pathOf notation;
        inherit command;
      }) keys;
      prefixesOf = p: map (n: lib.take n p.path) (lib.range 1 (lib.length p.path - 1));
      prefixes = lib.unique (lib.concatMap prefixesOf paths);
      mapName = path: "${root}:${lib.concatStringsSep " " path}";

      entry = notation: attrs: { inherit notation; } // attrs;
      childrenOf =
        path:
        let
          depth = lib.length path;
          under = p: lib.take depth p == path && lib.length p == depth + 1;
        in
        map (p: entry (lib.last p.path) { inherit (p) command; }) (lib.filter (p: under p.path) paths)
        ++ map (
          p:
          entry (lib.last p) {
            go = mapName p;
            desc = lib.concatStringsSep " " p;
          }
        ) (lib.filter under prefixes);

      firstKeys = childrenOf [ ];
      stripped =
        prefix: entries:
        map (e: e // { notation = lib.removePrefix prefix e.notation; }) (
          lib.filter (
            e:
            let
              rest = lib.removePrefix prefix e.notation;
            in
            lib.hasPrefix prefix e.notation && (prefix != "C-" || !(lib.hasPrefix "M-" rest && rest != "M-"))
          ) entries
        );
      without = taken: lib.filter (e: !(lib.elem e.notation (map (t: t.notation) taken)));

      withPlain = entries: entries ++ without entries (stripped "C-" entries);

      leader =
        let
          sizes = [
            (entry "m" {
              go = "${root}:SPC m";
              desc = "M-";
            })
            (entry "g" {
              go = "${root}:SPC g";
              desc = "C-M-";
            })
          ];
        in
        sizes ++ without sizes (stripped "C-" firstKeys);

      maps =
        lib.listToAttrs (map (p: lib.nameValuePair (mapName p) (withPlain (childrenOf p))) prefixes)
        // lib.optionalAttrs (layer.normal != { }) {
          "${root}:SPC" = leader;
          "${root}:SPC m" = stripped "M-" firstKeys;
          "${root}:SPC g" = stripped "C-M-" firstKeys;
        };

      normalOnly = lib.mapAttrsToList (notation: command: entry notation { inherit command; }) (
        bound layer.normal
      );
      normalKeys =
        let
          space = entry "SPC" {
            go = "${root}:SPC";
            desc = "leader";
          };
        in
        normalOnly ++ [ space ] ++ without normalOnly firstKeys;

      used = map (e: specOf e.notation) firstKeys;
      left = lib.attrNames (lib.filterAttrs (_: c: c == null) layer.keys);
      replaced = lib.unique (
        layer.dead ++ lib.concatMap (c: lib.filter replaces c.send) (lib.attrValues keys)
      );
      dead = lib.filter (s: !(lib.elem (specOf s) used) && !(lib.elem s left)) replaced;
      deadEntries = map (s: entry s { dead = true; }) dead;
      escapeEntry = lib.optional (layer.normal != { }) (entry "ESC" { escape = true; });

      luaEntry =
        e:
        let
          common = "key = ${luaStr (specOf e.notation)}";
        in
        if e ? go then
          "{ ${common}, go = ${luaStr e.go}, desc = ${luaStr e.desc} }"
        else if e.dead or false then
          "{ ${common}, run = function() end, keeps_count = true, desc = \"\" }"
        else if e.escape or false then
          "{ ${common}, run = A.escape, keeps_count = true, desc = \"NORMAL\" }"
        else
          "{ ${common}, run = ${runOf e.command}, desc = ${luaStr e.command.desc}"
          + lib.optionalString e.command.repeating ", repeating = true"
          + lib.optionalString e.command.counts ", keeps_count = true"
          + " }";
      luaNormalEntry =
        e:
        if e ? go then
          luaEntry e
        else if e.dead or false then
          lib.removeSuffix " }" (luaEntry e) + ", stays = true }"
        else if e.command.inserts then
          "{ key = ${luaStr (specOf e.notation)}, stays = true, desc = ${luaStr e.command.desc}, run = function(n, back) (${runOf e.command})(n, back); A.insert() end }"
        else
          lib.removeSuffix " }" (luaEntry e) + ", stays = true }";
      luaList = f: entries: "{\n${lib.concatMapStringsSep ",\n" (e: "    " + f e) entries}\n  }";

      helpEntry = e: {
        mods = modString (parseChord e.notation);
        inherit (parseChord e.notation) key;
        desc = e.desc or e.command.desc;
        prefix = e ? go;
        insert = e.command.inserts or false;
      };
      title = path: lib.concatStringsSep " " path;
    in
    {
      lua = ''
        [${luaStr name}] = {
          classes = { ${lib.concatMapStringsSep ", " luaStr layer.classes} },
          programs = { ${lib.concatMapStringsSep ", " luaStr layer.programs} },
          insert = ${luaList luaEntry (firstKeys ++ deadEntries ++ escapeEntry)},
          maps = {
          ${lib.concatStringsSep ",\n" (
            lib.mapAttrsToList (map: entries: "[${luaStr map}] = ${luaList luaEntry entries}") maps
          )}
          },
          ${lib.optionalString (layer.normal != { }) ''
            normal = ${luaStr root},
            normal_keys = ${luaList luaNormalEntry (normalKeys ++ deadEntries)},
          ''}
        }'';
      modes = lib.mapAttrs' (
        map: entries:
        let
          path = lib.removePrefix "${root}:" map;
        in
        lib.nameValuePair map {
          title = path;
          sticky = false;
          path = [ { label = path; } ];
          entries = lib.map helpEntry entries;
        }
      ) maps;
      sheet =
        lib.mapAttrsToList (notation: c: {
          chord = notation;
          inherit (c) desc group;
          was = lib.concatStringsSep ", " (lib.filter (s: s != notation && replaces s) c.send);
        }) keys
        ++ lib.mapAttrsToList (notation: c: {
          chord = notation;
          inherit (c) desc;
          group = "normal";
          was = "";
        }) (bound layer.normal);
    };

  compiled = lib.mapAttrs compile cfg.apps;
in
{
  options.local.wm = {
    apps = lib.mkOption {
      type = lib.types.attrsOf layerType;
      default = { };
      description = "Emacs layers by app. The layer named default serves every window no other claims.";
    };

    appsLua = lib.mkOption {
      type = lib.types.lines;
      readOnly = true;
      description = "Lua fragment setting the layers up, given a function that binds the shared SUPER keys.";
    };

    appsHelp = lib.mkOption {
      type = lib.types.attrs;
      readOnly = true;
      description = "Hint panels and reference sheets of the layers.";
    };
  };

  config.local.wm = {
    appsLua = ''
      do
        local T, A = wm.kill_ring, wm.apps
        A.setup({
        ${lib.concatStringsSep ",\n" (lib.mapAttrsToList (_: c: c.lua) compiled)}
        }, { ${
          lib.concatMapStringsSep ", " luaStr (lib.remove "default" (lib.attrNames cfg.apps))
        } }, wm_shared_binds)
      end
    '';
    appsHelp = {
      modes = lib.concatMapAttrs (_: c: c.modes) compiled;
      sheets = lib.mapAttrs (_: c: c.sheet) compiled;
    };
  };
}

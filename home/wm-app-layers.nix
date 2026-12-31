# The Emacs layers of the apps in use: keys shared by text apps, then what each app adds.

{ lib, ... }:

let
  key = desc: send: {
    inherit desc send;
  };
  held = command: command // { repeating = true; };
  lua = desc: run: { inherit desc run; };
  grouped = group: lib.mapAttrs (_: c: if c == null then null else c // { inherit group; });
  pair =
    forward: backward: select:
    "T.motion(${forward}, ${backward}, ${lib.boolToString select})";

  units = {
    char = {
      forward = ''{ "", "Right" }'';
      backward = ''{ "", "Left" }'';
    };
    word = {
      forward = ''{ "CTRL", "Right" }'';
      backward = ''{ "CTRL", "Left" }'';
    };
    line = {
      forward = ''{ "", "Down" }'';
      backward = ''{ "", "Up" }'';
    };
    paragraph = {
      forward = ''{ "CTRL", "Down" }'';
      backward = ''{ "CTRL", "Up" }'';
    };
    lineEdge = {
      forward = ''{ "", "End" }'';
      backward = ''{ "", "Home" }'';
    };
    page = {
      forward = ''{ "", "Next" }'';
      backward = ''{ "", "Prior" }'';
    };
  };

  motions =
    select:
    let
      go = desc: unit: held (lua desc (pair unit.forward unit.backward select));
      back = desc: unit: held (lua desc (pair unit.backward unit.forward select));
      edge =
        unit: forward:
        "T.edge(${builtins.toJSON unit}, ${lib.boolToString forward}, ${lib.boolToString select})";
      verb = name: if select then "select ${name}" else name;
      k = mods: letter: "${mods}${lib.optionalString select "S-"}${letter}";
    in
    {
      ${k "C-" "l"} = go (verb "character forward") units.char;
      ${k "C-" "h"} = back (verb "character back") units.char;
      ${k "M-" "l"} = go (verb "word forward") units.word;
      ${k "M-" "h"} = back (verb "word back") units.word;
      ${k "C-" "n"} = go (verb "line down") units.line;
      ${k "C-" "p"} = back (verb "line up") units.line;
      ${k "M-" "n"} = lua (verb "next sentence") (edge "next_sentence" true);
      ${k "M-" "p"} = lua (verb "previous sentence") (edge "next_sentence" false);
      ${k "C-M-" "n"} = go (verb "next paragraph") units.paragraph;
      ${k "C-M-" "p"} = back (verb "previous paragraph") units.paragraph;
      ${k "C-" "e"} = go (verb "line end") units.lineEdge;
      ${k "C-" "a"} = back (verb "line start") units.lineEdge;
      ${k "M-" "e"} = lua (verb "sentence end") (edge "sentence" true);
      ${k "M-" "a"} = lua (verb "sentence start") (edge "sentence" false);
      ${k "C-M-" "e"} = lua (verb "paragraph end") (edge "paragraph" true);
      ${k "C-M-" "a"} = lua (verb "paragraph start") (edge "paragraph" false);
    };

  counts =
    lib.listToAttrs (
      map (
        n:
        lib.nameValuePair "C-${toString n}" {
          desc = "repeat ${toString n} times";
          run = "A.digit(${toString n})";
          counts = true;
          group = "count";
        }
      ) (lib.range 0 9)
    )
    // {
      "C--" = {
        desc = "reverse the next command";
        run = "A.reverse";
        counts = true;
        group = "count";
      };
    };

  scrolling = grouped "scroll" {
    "C-v" = held (lua "few lines down" "T.scroll(1)");
    "C-b" = held (lua "few lines up" "T.scroll(-1)");
    "M-v" = held (lua "page down" (pair units.page.forward units.page.backward false));
    "M-b" = held (lua "page up" (pair units.page.backward units.page.forward false));
  };

  yanks = grouped "edit" {
    "C-y" = held (lua "yank" "T.yank") // {
      send = [ ];
    };
    "M-y" = lua "older kill" "T.yank_pop";
  };

  desktop =
    scrolling
    // yanks
    // grouped "edit" {
      "C-w" = lua "copy to line end" ''T.copy("line")'';
      "M-w" = lua "copy to sentence end" ''T.copy("sentence")'';
      "C-M-w" = lua "copy to paragraph end" ''T.copy("paragraph")'';
      "C-k" = held (lua "kill to line end" ''T.kill("line")'');
      "M-k" = held (lua "kill to sentence end" ''T.kill("sentence")'');
      "C-M-k" = held (lua "kill to paragraph end" ''T.kill("paragraph")'');
      "M-+" = lua "next kill joins the last" "T.append_next";
    };

  text =
    grouped "move" (motions false)
    // grouped "select" (motions true)
    // counts
    // desktop
    // grouped "edit" {
      "C-d" = held (lua "delete character" ''T.motion({ "", "Delete" }, { "", "BackSpace" }, false)'');
      "M-d" = held (lua "kill word" ''T.kill("word")'');
      "M-DEL" = held (lua "kill word back" ''T.kill_back("word")'');
      "C-/" = held (key "undo" [ "C-z" ]);
      "M-/" = held (key "redo" [ "C-S-z" ]);
      "C-g" = lua "quit" "T.quit";
      "C-x h" = key "select all" [ "C-a" ];
      "C-x u" = key "undo" [ "C-z" ];
    }
    // grouped "find" {
      "C-s" =
        lua "find, then next match" ''T.search({ "CTRL", "f" }, { "CTRL", "g" }, { "CTRL SHIFT", "g" })''
        // {
          send = [
            "C-f"
            "C-g"
            "C-S-g"
          ];
        };
      "C-r" =
        lua "previous match" ''T.search_back({ "CTRL", "f" }, { "CTRL SHIFT", "g" }, { "CTRL", "g" })'';
    }
    // grouped "help" {
      "C-?" = lua "keys of this app" "A.sheet";
    };

  save."C-x C-s" = key "save" [ "C-s" ] // {
    group = "edit";
  };

  capital = letter: command: lib.nameValuePair (lib.toUpper letter) command;

  textNormal =
    newline:
    let
      plain = letter: lib.nameValuePair letter text."C-${letter}";
      selecting = letter: capital letter (text."C-S-${letter}");
      then_insert = command: command // { inserts = true; };
    in
    lib.listToAttrs (
      map plain [
        "h"
        "l"
        "n"
        "p"
        "v"
        "b"
        "d"
        "k"
        "w"
        "y"
      ]
      ++ map selecting [
        "h"
        "l"
        "n"
        "p"
      ]
    )
    // {
      "a" = lua "start of the selection or line" "T.selection_edge(true)";
      "e" = lua "end of the selection or line" "T.selection_edge(false)";
      "m" = held (lua "select character, again for the next" ''T.mark("char")'');
      "M" = held (lua "select character, again for the next" ''T.mark("char")'');
      "M-m" = held (lua "select word, again for the next" ''T.mark("word")'');
      "x" = held (lua "select line, again for more" "T.grow_line");
      "X" = held (lua "select line, again for more" "T.grow_line");
      "M-x" = held (lua "select sentence, again for more" ''T.grow("sentence")'');
      "C-M-x" = lua "select paragraph, again for all" "T.outward";
      "u" = text."C-/";
      "g" = lua "drop the selection" "T.drop_selection";
      "D" = held (key "delete character back" [ "DEL" ]);
      "r" = lua "replace with the latest kill" "T.yank";
      "j" = key "join lines" [
        "<end>"
        "<delete>"
      ];
      "s" = lua "next match" ''T.motion({ "CTRL", "g" }, { "CTRL SHIFT", "g" }, false)'';
      "S" = text."C-s";
      "c" = then_insert (lua "change" "T.change");
      "i" = then_insert (lua "insert before the selection" "T.drop_selection_to(true)");
      "I" = then_insert (lua "insert after the selection" "T.drop_selection_to(false)");
      "o" = then_insert (
        key "open a line below" [
          "<end>"
          newline
        ]
      );
      "O" = then_insert (
        key "open a line above" [
          "<home>"
          newline
          "<up>"
        ]
      );
      "-" = counts."C--";
      "?" = lua "keys of this app" "A.sheet";
    }
    // lib.listToAttrs (
      map (n: lib.nameValuePair (toString n) counts."C-${toString n}") (lib.range 0 9)
    );

  readerNormal =
    let
      all = textNormal "RET";
    in
    lib.getAttrs (
      [
        "h"
        "l"
        "n"
        "p"
        "v"
        "b"
        "w"
        "g"
        "s"
        "S"
        "-"
        "?"
      ]
      ++ map toString (lib.range 0 9)
    ) all
    // {
      "i" = lua "back to the app's own keys" "function() end" // {
        inserts = true;
      };
    };
  reading =
    lib.filterAttrs (n: _: !(lib.hasInfix "S-" n)) (grouped "move" (motions false))
    // counts
    // scrolling
    // {
      inherit (text)
        "C-w"
        "C-g"
        "C-s"
        "C-r"
        "C-?"
        ;
      "C-x h" = text."C-x h";
    };
in
{
  local.wm.apps = {
    default = {
      keys = desktop;
      dead = [
        "C-c"
        "C-x"
      ];
    };

    emacs.classes = [ "^emacs$" ];

    games.classes = [
      "^minecraft"
      "^steam_app_"
      "^gamescope$"
      "^virt%-"
      "^remote%-viewer$"
    ];

    terminal = {
      programs = [
        "^%.?kitty"
        "^%.?foot"
        "^%.?ghostty"
      ];
      keys = {
        "C-w" = key "copy the selection" [ "C-S-c" ];
        "M-w" = key "copy the selection" [ "C-S-c" ];
        "C-y" = lua "yank" "T.yank_terminal" // {
          send = [ "C-S-v" ];
        };
        "M-y" = lua "older kill" "T.yank_pop_terminal";
        "C-?" = lua "keys of this app" "A.sheet";
      };
    };

    chromium = {
      classes = [ "^chromium" ];
      keys =
        text
        // save
        // grouped "tabs" {
          "C-M-l" = held (key "next tab" [ "C-TAB" ]);
          "C-M-h" = held (key "previous tab" [ "C-S-TAB" ]);
          "C-x k" = key "close tab" [ "C-w" ];
          "C-x b" = key "switch tab by name" [ "C-S-a" ];
          "C-x t 2" = key "new tab" [ "C-t" ];
          "C-x t o" = key "next tab" [ "C-<next>" ];
          "C-x t O" = key "previous tab" [ "C-<prior>" ];
          "C-x t 0" = key "close tab" [ "C-w" ];
          "C-x t u" = key "reopen closed tab" [ "C-S-t" ];
        }
        // grouped "browser" {
          "C-x C-f" = key "address bar" [ "C-l" ];
          "C-x x g" = key "reload" [ "C-r" ];
          "C-x r m" = key "bookmark" [ "C-d" ];
          "C-x r b" = key "history" [ "C-h" ];
          "C-x 5 2" = key "new window" [ "C-n" ];
          "C-x 5 0" = key "close window" [ "C-S-w" ];
          "C-x C-=" = key "larger text" [ "C-=" ];
          "C-x C--" = lua "smaller text" ''T.send({ "CTRL", "minus" })'';
          "C-x C-0" = lua "usual text size" ''T.send({ "CTRL", "0" })'';
          "C-x C-p" = key "print" [ "C-p" ];
          "C-x C-j" = key "downloads" [ "C-j" ];
          "M-g h" = key "back" [ "M-<left>" ];
          "M-g l" = key "forward" [ "M-<right>" ];
        }
        // grouped "format" {
          "M-o b" = key "bold" [ "C-b" ];
          "M-o i" = key "italic" [ "C-i" ];
          "M-o l" = key "link" [ "C-k" ];
        };
      normal = textNormal "RET" // {
        "q" = key "back" [ "M-<left>" ];
        "Q" = key "forward" [ "M-<right>" ];
      };
      dead = [ "C-c" ];
    };

    discord = {
      classes = [ "^discord$" ];
      keys =
        text
        // grouped "chat" {
          "C-x b" = key "switch conversation" [ "C-k" ];
          "C-x C-f" = key "switch conversation" [ "C-k" ];
          "M-g n" = key "next channel" [ "M-<down>" ];
          "M-g p" = key "previous channel" [ "M-<up>" ];
          "C-M-l" = held (key "next server" [ "C-M-<down>" ]);
          "C-M-h" = held (key "previous server" [ "C-M-<up>" ]);
        }
        // grouped "format" {
          "M-o b" = key "bold" [ "C-b" ];
          "M-o i" = key "italic" [ "C-i" ];
        };
      normal = textNormal "S-RET";
      dead = [ "C-c" ];
    };

    okular = {
      classes = [ "okular" ];
      keys =
        reading
        // grouped "document" {
          "C-s" =
            lua "find, then next match" ''T.search({ "CTRL", "f" }, { "", "F3" }, { "SHIFT", "F3" })''
            // {
              send = [ "C-f" ];
            };
          "C-r" = lua "previous match" ''T.search_back({ "CTRL", "f" }, { "SHIFT", "F3" }, { "", "F3" })'';
          "C-x C-f" = key "open" [ "C-o" ];
          "C-x C-s" = key "save" [ "C-s" ];
          "C-x k" = key "close document" [ "C-w" ];
          "C-x C-c" = key "quit" [ "C-q" ];
          "C-x C-=" = key "zoom in" [ "C-=" ];
          "C-x C--" = lua "zoom out" ''T.send({ "CTRL", "minus" })'';
          "M-g g" = key "go to page" [ "C-g" ];
          "M-g h" = key "back" [ "M-S-<left>" ];
          "M-g l" = key "forward" [ "M-S-<right>" ];
        };
      normal = readerNormal // {
        "s" = lua "next match" ''T.motion({ "", "F3" }, { "SHIFT", "F3" }, false)'';
      };
      dead = [ "C-c" ];
    };

    dolphin = {
      classes = [ "dolphin" ];
      keys =
        removeAttrs reading [ "C-r" ]
        // grouped "files" {
          "C-s" = key "filter" [ "C-i" ];
          "C-k" = key "cut files" [ "C-x" ];
          "C-w" = key "copy files" [ "C-c" ];
          "C-y" = key "paste files" [ "C-v" ];
          "C-/" = key "undo" [ "C-z" ];
          "C-x C-f" = key "location" [ "C-l" ];
          "C-x k" = key "close tab" [ "C-w" ];
          "C-x t 2" = key "new tab" [ "C-t" ];
          "C-x C-c" = key "quit" [ "C-q" ];
          "C-M-l" = key "next tab" [ "C-TAB" ];
          "C-M-h" = key "previous tab" [ "C-S-TAB" ];
          "M-g h" = key "back" [ "M-<left>" ];
          "M-g l" = key "forward" [ "M-<right>" ];
          "M-g u" = key "parent folder" [ "M-<up>" ];
        };
      normal =
        removeAttrs readerNormal [
          "s"
          "w"
        ]
        // {
          "w" = key "copy files" [ "C-c" ];
          "k" = key "cut files" [ "C-x" ];
          "y" = key "paste files" [ "C-v" ];
          "u" = key "undo" [ "C-z" ];
          "q" = key "back" [ "M-<left>" ];
        };
    };
  };
}

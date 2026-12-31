# Emacs, built from emacs/config.org via emacsWithPackagesFromUsePackage.

{
  config,
  lib,
  pkgs,
  pkgs-unstable,
  claude-code,
  codex-cli,
  ...
}:

let
  overrides = import ../lib/overrides.nix { inherit lib; };
  pointedAt =
    package: variable: executable:
    pkgs.symlinkJoin {
      inherit (package) name meta;
      paths = [ package ];
      nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
      postBuild = ''
        wrapProgram $out/bin/${package.meta.mainProgram} --set ${variable} ${lib.getExe executable}
      '';
    };
in
{
  options.local.emacs.guiToolkit = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "Build emacs against the GTK toolkit. False for headless hosts.";
  };

  config = {
    home.sessionVariables = {
      EDITOR = "emacs";
      TERMINAL = lib.mkIf config.local.emacs.guiToolkit "eshell-terminal";
    };

    xdg.terminal-exec = lib.mkIf config.local.emacs.guiToolkit {
      enable = true;
      settings.default = [
        "eshell-terminal.desktop"
        "kitty.desktop"
      ];
    };

    xdg.desktopEntries = lib.mkIf config.local.emacs.guiToolkit {
      emacsclient = {
        name = "Emacs (Client)";
        exec = "emacs %F";
        noDisplay = true;
      };
      eshell-terminal = {
        name = "Eshell";
        exec = "eshell-terminal";
        icon = "utilities-terminal";
        categories = [
          "System"
          "TerminalEmulator"
        ];
      };
      emacs-mail = {
        name = "Emacs (Mail)";
        exec = ''emacsclient --create-frame --eval "(message-mailto (pop server-eval-args-left))" %u'';
        icon = "emacs";
        noDisplay = true;
        mimeType = [ "x-scheme-handler/mailto" ];
      };
    };

    home.packages = [
      pkgs.fd
      pkgs.fswatch
      (lib.hiPrio (
        pkgs.writeShellApplication {
          name = "emacs";
          runtimeEnv.EMACS_PACKAGE = config.programs.emacs.finalPackage;
          text = builtins.readFile ../pkgs/emacs-frame.sh;
        }
      ))
      (pkgs.writeShellApplication {
        name = "eshell-terminal";
        runtimeEnv.EMACS_PACKAGE = config.programs.emacs.finalPackage;
        text = builtins.readFile ../pkgs/eshell-terminal.sh;
      })
      (pkgs.writeShellApplication {
        name = "liana-window";
        runtimeInputs = with pkgs; [
          coreutils
          gnugrep
          jq
          libnotify
        ];
        text = builtins.readFile ../pkgs/liana-window.sh;
      })
      (pkgs.writeShellApplication {
        name = "liana-notes";
        runtimeInputs = with pkgs; [
          coreutils
          jq
        ];
        text = builtins.readFile ../pkgs/liana-notes.sh;
      })
      (pkgs.aspellWithDicts (d: [
        d.en
        d.en-computers
        d.en-science
      ]))
      (pkgs.abduco.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [ ../patches/abduco-inline.patch ];
      }))
      (pointedAt (pkgs-unstable.claude-agent-acp.override {
        claude-code = pkgs.writeShellScriptBin "claude" "exit 127";
      }) "CLAUDE_CODE_EXECUTABLE" claude-code)
      (pointedAt pkgs-unstable.codex-acp "CODEX_PATH" codex-cli)
      (pkgs.writeShellScriptBin "agda-desktop" ''
        remote_command='/home/max/.nix-profile/bin/direnv exec /home/max/part-iii/hazel-type-slicing-formalism agda'
        printf -v remote_args ' %q' "$@"
        exec ${pkgs.tailscale}/bin/tailscale ssh desktopnew "$remote_command$remote_args"
      '')
    ]
    ++ lib.optional pkgs.stdenv.hostPlatform.isx86_64 (
      pkgs-unstable.callPackage ../pkgs/org-semantic { }
    );

    # config.org documents the daemon as systemd-managed and restarts it with
    # `systemctl --user restart emacs.service`, which needs this unit to exist.
    services.emacs.enable = true;
    services.emacs.startWithUserSession = "graphical";
    systemd.user.services.emacs.Service = {
      Restart = lib.mkForce "always";
      KillMode = "process";
    };

    programs.emacs = {
      enable = true;
      package = (
        pkgs.emacsWithPackagesFromUsePackage {
          package = if config.local.emacs.guiToolkit then pkgs.emacs-pgtk else pkgs.emacs-nox;
          config = ../emacs/config.org;
          defaultInitFile = true;
          alwaysEnsure = true;

          # Upstream at c8d54d6 reads `CSI n H` as a column and ignores OSC 22.
          override = _final: prev: {
            eat = prev.eat.overrideAttrs (old: {
              src = pkgs.runCommand old.src.name { } ''
                tar -xf ${old.src}
                patch -d eat-* -p1 < ${../patches/eat-terminal-codes.patch}
                tar -cf $out eat-*
              '';
            });
          };

          extraEmacsPackages =
            epkgs:
            let
              neocaml = epkgs.trivialBuild {
                pname = "neocaml";
                version = "2026-09-08";
                src = pkgs.fetchFromGitHub {
                  owner = "bbatsov";
                  repo = "neocaml";
                  rev = "e9e0eb5f219c379931a03ea7feb3f934ede584ca";
                  hash = "sha256-9la6l3uRL+iLWUe3SFa7GcU/u7pS0IS4+yr68CJuRRw=";
                };
              };
              combobulate = epkgs.trivialBuild {
                pname = "combobulate";
                version = "2026-09-08";
                src = pkgs.fetchFromGitHub {
                  owner = "mickeynp";
                  repo = "combobulate";
                  rev = "713bf3081f2d80cbd13ed175a808b242d9cc652d";
                  hash = "sha256-RbEd52oz0TqbqZDYjlClQFsXFRDqGnTdYoXSgdrk2Do=";
                };
              };
              structural-editing = epkgs.trivialBuild {
                pname = "structural-editing";
                version = "1";
                src = ../emacs/lisp;
                packageRequires = [
                  combobulate
                  neocaml
                  epkgs.meow
                  epkgs.yasnippet
                ];
              };
              vulpea-graph-ui = epkgs.trivialBuild {
                pname = "vulpea-graph-ui";
                version = "0-unstable-2026-07-16";
                src = pkgs.fetchFromGitHub {
                  owner = "Arenile";
                  repo = "vulpea-graph-ui";
                  rev = "3fc3fcb2e74839267ea87502db064721769de9bf";
                  hash = "sha256-pyRFX61pwnPcRsK8iVssxlLE5oZtT9cESkqMXuUxmDM=";
                };
                patches = [ ../patches/vulpea-graph-liana.patch ];
                packageRequires = with epkgs; [
                  simple-httpd
                  vulpea
                  websocket
                ];
                postInstall = ''
                  cp -r assets $out/share/emacs/site-lisp/
                '';
              };
              liana = epkgs.trivialBuild {
                pname = "liana";
                version = "1";
                src = ../emacs/liana;
                packageRequires = with epkgs; [
                  consult-vulpea
                  org-edna
                  org-ql
                  org-semantic
                  org-super-agenda
                  org-tidy
                  org-transclusion
                  org-wc
                  transient
                  vulpea
                  vulpea-graph-ui
                ];
              };
              codeium = epkgs.trivialBuild {
                pname = "codeium";
                version = "unstable";
                src = pkgs.fetchFromGitHub {
                  owner = "Exafunction";
                  repo = "codeium.el";
                  rev = "main";
                  hash = "sha256-FcLuL68RChodolE8oUTWIbZLLF3UWIsy4sKgZdaovkg=";
                };
                packageRequires = with epkgs; [
                  request
                  s
                  dash
                  editorconfig
                ];
              };
              llm-tool-collection = epkgs.trivialBuild {
                pname = "llm-tool-collection";
                version = "0-unstable-2026-02-26";
                src = pkgs.fetchFromGitHub {
                  owner = "skissue";
                  repo = "llm-tool-collection";
                  rev = "b9fd45bedf3e0fb07d289730991199ae18785157";
                  hash = "sha256-40BSMoM25tdgXeH5+labLYqCPCK4SEuAWovOeJxnzNo=";
                };
              };
              # Drop this override once nixpkgs envrc includes async processing.
              envrc = overrides.againstVersion "envrc" "0-unstable-2025-01-11" epkgs.envrc.version (
                epkgs.envrc.overrideAttrs (_old: {
                  version = "0-unstable-2025-01-11";
                  src = pkgs.fetchFromGitHub {
                    owner = "Grimpper";
                    repo = "envrc";
                    rev = "71f67971bc5eb2974ae2f738512c8f09f0822527";
                    hash = "sha256-Zfu+yWY+POMnrWbmP6HWOjgFsASNU3HcCowNo8BIzpk=";
                  };
                })
              );
            in
            with epkgs;
            [
              treesit-grammars.with-all-grammars
              treesit-auto
              use-package
              polymode
              poly-org
              poly-markdown
              poly-noweb
              meow
              nixpkgs-fmt
              apheleia
              nix-ts-mode
              magit
              minions
              moody
              nerd-icons
              envrc
              auctex
              vertico
              orderless
              corfu
              cape
              xenops
              cdlatex
              org-fragtog
              eat
              embrace
              codeium
              agent-shell
              gptel
              llm-tool-collection
              ellama
              clojure-ts-mode
              sly
              fsharp-mode
              haskell-mode
              idris2-mode
              neocaml
              combobulate
              structural-editing
              ocaml-eglot
              dune
              ocamlformat
              scala-mode
              sweeprolog
              nael
              proof-general
              company-coq
              fstar-mode
              markdown-ts-mode
              jq-mode
              ligature
              dired-narrow
              yasnippet
              nov
              consult
              consult-eglot
              marginalia
              embark
              embark-consult
              wgrep
              company-auctex
              reason-mode
              vulpea
              consult-vulpea
              vulpea-graph-ui
              org-semantic
              liana
              org-ql
              casual
              org-edna
              org-mru-clock
              org-super-agenda
              org-tidy
              org-wc
              org-transclusion
              citar
              citar-vulpea
              org-noter
              pdf-tools
              org-remark
            ];
        }
      );
    };
  };
}

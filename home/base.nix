# Shared home config for every host: shell, git, core CLI tools.

{ lib, pkgs, ... }:

{
  home.username = "max";
  home.homeDirectory = "/home/max";

  programs.git = {
    enable = true;
    settings.user.name = "Max";
    settings.user.email = "mjvcarroll@gmail.com";
    settings.alias.docs = "!git --git-dir=/home/max/.local/share/nix-config-docs.git";
    settings.alias.unpartial = ''!f() { r=$(git config --get extensions.partialclone || git config --get-regexp "^remote\..*\.promisor$" | sed -n "s/^remote\.\(.*\)\.promisor true$/\1/p" | head -1); [ -n "$r" ] || { echo "not a partial clone"; return 0; }; git config --unset-all "remote.$r.partialclonefilter"; git fetch --refetch "$r" || return 1; if git rev-list --objects --all --missing=print | grep -q "^?"; then echo "objects still missing; left as a partial clone"; return 1; fi; git config --unset "remote.$r.promisor"; git config --unset extensions.partialclone; echo "full clone"; }; f'';
    ignores = [
      "*~"
      "\\#*\\#"
      ".\\#*"
      "*.swp"
      "*.swo"
      "**/.claude/settings.local.json"
      "AGENTS.md"
      "CLAUDE.md"

      "TAGS"
      ".direnv/"
      "result"
      "result-*"
      ".DS_Store"
      ".vscode/"
      ".idea/"

      ".exercism/"

      "target/"

      "node_modules/"
      "dist/"
      "build/"
      ".next/"
      "*.tsbuildinfo"

      "__pycache__/"
      "*.pyc"
      "*.pyo"
      ".venv/"
      "*.egg-info/"

      "_build/"
      "*.install"

      "dist-newstyle/"
      ".stack-work/"
      "*.hi"
      "*.o"

      ".bloop/"
      ".metals/"

      "bin/"
      "obj/"

      ".cpcache/"
      ".lsp/"
      ".clj-kondo/"

      "*.fasl"

      "*.ibc"
      "*.ttc"

      "*.agdai"

      ".lake/"
      "*.olean"
    ];
    settings.init.defaultBranch = "main";
  };

  programs.gh = {
    enable = true;
    settings = {
      git_protocol = "ssh";
      aliases.co = "pr checkout";
    };

    hosts."github.com" = {
      git_protocol = "ssh";
      user = "MaxCarroll0";
      users.MaxCarroll0 = { };
    };
  };


  programs.direnv = {
    enable = true;
    nix-direnv.enable = true;
  };

  programs.bash = {
    enable = true;

    bashrcExtra = /* bash */ ''
      set -o vi
      if [ -z "''${SSH_CONNECTION:-}" ] && [ "''${REBUILD_SSH_AGENT_SUDO:-0}" != 1 ]; then
        unset SSH_AUTH_SOCK
      fi

      # programs.gh renders hosts.yml read-only, so gh cannot store a token itself.
      if [ -r /run/secrets/github-API ]; then
        export GH_TOKEN="$(< /run/secrets/github-API)"
      fi
    '';
  };

  home.packages = with pkgs; [
    ripgrep
    nixfmt-rfc-style
    nixd
    shfmt
    jq
    just
  ];

  home.sessionVariables = {
    EDITOR = lib.mkDefault "nano";
    NIXOS_OZONE_WL = "1";
  };

  systemd.user.services.sudo-agent = {
    Unit = {
      Description = "SSH agent for explicit sudo grants";
    };
    Service = {
      ExecStart = "${pkgs.openssh}/bin/ssh-agent -D -a %t/sudo-agent";
      SuccessExitStatus = 2;
    };
    Install.WantedBy = [ "default.target" ];
  };

  programs.home-manager.enable = true;

  home.stateVersion = "25.05";
}

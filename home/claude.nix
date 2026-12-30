# Claude Code and its shared, encrypted account bootstrap.

{
  config,
  lib,
  pkgs,
  pkgs-unstable,
  claude-code,
  ...
}:

let
  claude-swap = pkgs-unstable.python3Packages.buildPythonApplication {
    pname = "claude-swap";
    version = "0.25.0";
    pyproject = true;
    src = pkgs.fetchFromGitHub {
      owner = "realiti4";
      repo = "claude-swap";
      rev = "v0.25.0";
      hash = "sha256-BDfwyH7h7Ii7QYaunHDnf0Epk5nUEd8OdOH3QCf1CJU=";
    };
    postPatch = ''
      substituteInPlace src/claude_swap/switcher.py \
        --replace-fail 'anchor = current_num if strategy == "next-available" else active_account' 'anchor = current_num'
    '';
    build-system = [ pkgs-unstable.python3Packages.hatchling ];
    dependencies = [
      pkgs-unstable.python3Packages.textual
      pkgs-unstable.python3Packages.truststore
    ];
    doCheck = false;
  };

  claude-emacs = pkgs.callPackage ../pkgs/claude-emacs {
    emacs = config.programs.emacs.finalPackage;
  };
  claudeEmacs = lib.getExe claude-emacs;

  accountBootstrap = "/run/secrets/claude-swap-export";
in
{
  home.packages = [
    claude-code
    claude-swap
  ];

  systemd.user.services.claude-swap-auto = {
    Unit.Description = "claude-swap account auto-switching";
    Install.WantedBy = [ "default.target" ];
    Service = {
      ExecStart = "${claude-swap}/bin/claude-swap auto --model all";
      Restart = "always";
      RestartSec = 30;
    };
  };

  # The sops export is a one-time bootstrap: OAuth refresh tokens evolve locally, so it goes stale.
  home.activation.claudeSwapAccounts = lib.hm.dag.entryAfter [ "writeBoundary" ] /* bash */ ''
    _marker="$HOME/.local/state/claude-swap/accounts-bootstrap-v1"
    if [ ! -e "$_marker" ] && [ -r ${accountBootstrap} ]; then
      run ${claude-swap}/bin/cswap import ${accountBootstrap}
      if [ ! -s "$HOME/.claude/.credentials.json" ]; then
        _active=$(${pkgs.jq}/bin/jq -r '.activeAccountNumber // empty' ${accountBootstrap})
        if [ -n "$_active" ]; then
          run ${claude-swap}/bin/cswap switch "$_active" --force
        fi
      fi
      run mkdir -p "$(dirname "$_marker")"
      run touch "$_marker"
    elif [ ! -e "$_marker" ]; then
      echo "${accountBootstrap} not readable; skipping claude-swap account bootstrap" >&2
    fi
  '';

  # Merge declarative keys without clobbering entries Claude Code writes.
  home.activation.claudeSettings = lib.hm.dag.entryAfter [ "writeBoundary" ] /* bash */ ''
    _settings="$HOME/.claude/settings.json"
    run mkdir -p "$HOME/.claude"
    [ -f "$_settings" ] || echo '{}' > "$_settings"

    ${pkgs.jq}/bin/jq '. * {
      "skipAutoPermissionPrompt": true,
      "tui": "fullscreen",
      "includeCoAuthoredBy": false,
      "promptSuggestionEnabled": false,
      "cleanupPeriodDays": 36500,
      "env": ((.env // {}) * { "CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION": "0" })
    }' "$_settings" > "$_settings.tmp" && mv "$_settings.tmp" "$_settings"
  '';

  home.activation.claudeEmacs = lib.mkIf config.programs.emacs.enable (lib.hm.dag.entryAfter [ "claudeSettings" ] /* bash */ ''
    _settings="$HOME/.claude/settings.json"
    ${pkgs.jq}/bin/jq --arg bin ${claudeEmacs} '
      def mine: any(.hooks[]?; (.command // "") | test("/bin/claude-emacs "));
      def place($event; $entry): .hooks[$event] = ([.hooks[$event][]? | select(mine | not)] + [$entry]);
      def run($sub; $timeout): [{ type: "command", command: "\($bin) \($sub)", timeout: $timeout }];
      place("UserPromptSubmit"; { hooks: run("prompt-context"; 3) })
      | place("PreToolUse"; { matcher: "Read|Edit|Write|MultiEdit|NotebookEdit", hooks: run("pre-tool"; 3) })
      | place("PostToolUse"; { matcher: "Edit|Write|MultiEdit|NotebookEdit", hooks: run("post-tool"; 5) })
    ' "$_settings" > "$_settings.tmp" && mv "$_settings.tmp" "$_settings"

    ${pkgs.jq}/bin/jq --arg command "${config.home.profileDirectory}/bin/liana-notes offered" '
      .hooks.Stop = ([.hooks.Stop[]? | select(any(.hooks[]?; .command == $command) | not)]
        + [{ hooks: [{ type: "command", command: $command, timeout: 5 }] }])
    ' "$_settings" > "$_settings.tmp" && mv "$_settings.tmp" "$_settings"

    _claude_json="$HOME/.claude.json"
    if [ -f "$_claude_json" ] && [ "$(${pkgs.jq}/bin/jq -r '.mcpServers.emacs.command // empty' "$_claude_json")" != ${claudeEmacs} ]; then
      run ${claude-code}/bin/claude mcp remove -s user emacs >/dev/null 2>&1 || true
      run ${claude-code}/bin/claude mcp add -s user emacs -- ${claudeEmacs} mcp >/dev/null
    fi
  '');
}

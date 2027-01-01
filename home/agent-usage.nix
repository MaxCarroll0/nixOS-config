# Claude Code usage: telemetry into the local agent-usage service, and the hooks that label sessions.

{
  config,
  lib,
  pkgs,
  ...
}:

let
  agent-usage = pkgs.callPackage ../pkgs/agent-usage { };
  agentUsage = lib.getExe agent-usage;
  store = lib.findFirst (host: host.agentStore or false) null (
    lib.attrValues (import ../hosts/facts.nix)
  );
in
{
  options.local.agentUsage.telemetry = lib.mkOption {
    type = lib.types.attrsOf lib.types.str;
    readOnly = true;
    default = {
      CLAUDE_CODE_ENABLE_TELEMETRY = "1";
      OTEL_METRICS_EXPORTER = "otlp";
      OTEL_LOGS_EXPORTER = "otlp";
      OTEL_EXPORTER_OTLP_PROTOCOL = "http/json";
      OTEL_EXPORTER_OTLP_ENDPOINT = "http://127.0.0.1:9098";
      OTEL_LOG_TOOL_DETAILS = "1";
    };
    description = "Environment that sends a Claude Code process's telemetry to the local agent-usage service.";
  };

  config = {
    home.packages = [ agent-usage ];

    systemd.user.services.agent-usage = {
      Unit.Description = "Claude Code usage by category";
      Install.WantedBy = [ "default.target" ];
      Service = {
        ExecStart = "${agentUsage} serve --history http://${store.tailscale}:9096";
        Restart = "always";
        RestartSec = 5;
      };
    };

    home.activation.agentUsage = lib.hm.dag.entryAfter [ "claudeSettings" "claudeEmacs" ] /* bash */ ''
      _settings="$HOME/.claude/settings.json"
      ${pkgs.jq}/bin/jq --arg bin ${agentUsage} --argjson telemetry ${lib.escapeShellArg (builtins.toJSON config.local.agentUsage.telemetry)} '
        def mine: any(.hooks[]?; (.command // "") | test("/bin/agent-usage "));
        def place($event): .hooks[$event] = ([.hooks[$event][]? | select(mine | not)]
          + [{ hooks: [{ type: "command", command: "\($bin) hook", timeout: 5 }] }]);
        place("SessionStart") | place("UserPromptSubmit") | place("Stop")
        | .env = ((.env // {}) + $telemetry)
        | .permissions.allow = ((.permissions.allow // []) | . + ["Bash(agent-usage tag:*)"] | unique)
        | if (.statusLine.command // "/bin/agent-usage ") | test("/bin/agent-usage ")
          then .statusLine = { type: "command", command: "\($bin) statusline" } else . end
      ' "$_settings" > "$_settings.tmp" && mv "$_settings.tmp" "$_settings"
    '';
  };
}

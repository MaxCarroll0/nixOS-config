# agent-usage: local receiver for Claude Code telemetry, with the hooks that label each session.

{
  python3,
  git,
  lib,
  makeWrapper,
  runCommand,
}:

runCommand "agent-usage"
  {
    nativeBuildInputs = [ makeWrapper ];
    meta.mainProgram = "agent-usage";
  }
  ''
    install -Dm644 ${./agent_usage.py} $out/libexec/agent_usage.py
    makeWrapper ${python3}/bin/python3 $out/bin/agent-usage \
      --add-flags "-I $out/libexec/agent_usage.py" \
      --prefix PATH : ${lib.makeBinPath [ git ]}
  ''

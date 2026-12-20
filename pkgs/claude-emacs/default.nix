# claude-emacs: Claude Code's MCP server and hooks for the user's running Emacs.

{
  python3,
  emacs,
  makeWrapper,
  runCommand,
}:

let
  python = python3.withPackages (ps: [ ps.mcp ]);
in
runCommand "claude-emacs"
  {
    nativeBuildInputs = [ makeWrapper ];
    meta.mainProgram = "claude-emacs";
  }
  ''
    install -Dm644 ${./claude-emacs.el} $out/share/claude-emacs/claude-emacs.el
    install -Dm644 ${./claude_emacs.py} $out/libexec/claude_emacs.py
    makeWrapper ${python}/bin/python3 $out/bin/claude-emacs \
      --add-flags "-I $out/libexec/claude_emacs.py" \
      --set CLAUDE_EMACS_EL $out/share/claude-emacs/claude-emacs.el \
      --set CLAUDE_EMACSCLIENT ${emacs}/bin/emacsclient
  ''

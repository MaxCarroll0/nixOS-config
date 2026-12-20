# claude-emacs: the user's running Emacs for Claude Code, as an MCP server and session hooks.

import base64
import json
import os
import subprocess
import sys

EL = os.environ["CLAUDE_EMACS_EL"]
EMACSCLIENT = os.environ["CLAUDE_EMACSCLIENT"]
HOME = os.path.expanduser("~")
FILE_TOOLS = {"Read", "Edit", "Write", "MultiEdit", "NotebookEdit"}


class EmacsError(Exception):
    pass


def in_interview():
    try:
        with open("/proc/self/cgroup") as f:
            return "interview-claude" in f.read()
    except OSError:
        return False


def emacs(op, args=None, timeout=5.0):
    payload = base64.b64encode(json.dumps(args or {}).encode()).decode()
    form = (
        f'(progn (unless (equal (bound-and-true-p claude-emacs--loaded) "{EL}") '
        f'(load "{EL}" nil t t)) (claude-emacs-call "{op}" "{payload}"))'
    )
    try:
        out = subprocess.run(
            [EMACSCLIENT, "--alternate-editor=false", "--eval", form],
            capture_output=True,
            text=True,
            timeout=timeout,
        )
    except subprocess.TimeoutExpired:
        raise EmacsError(f"Emacs did not answer within {timeout:g}s; it is busy or blocked")
    except OSError as e:
        raise EmacsError(f"emacsclient failed to start: {e}")
    if out.returncode != 0:
        raise EmacsError(f"Emacs is not reachable: {out.stderr.strip()}")
    reply = json.loads(base64.b64decode(out.stdout.strip().strip('"')))
    if "error" in reply:
        raise EmacsError(reply["error"])
    return reply["ok"]


def tilde(path):
    return "~" + path[len(HOME):] if path and path.startswith(HOME + "/") else path


def place(w):
    return tilde(w["file"]) if w.get("file") else w["buffer"]


def describe(ctx):
    sel = ctx["selected"]
    notes = [sel["mode"]]
    if sel.get("modified"):
        notes.append("unsaved edits")
    if sel.get("defun"):
        notes.append(f"in {sel['defun']}")
    if sel.get("state"):
        notes.append(f"meow {sel['state']}")
    lines = [f"The user's Emacs, live: cursor at {place(sel)}:{sel['line']}:{sel['column']} ({', '.join(notes)})."]
    region = sel.get("region")
    if region:
        (l1, c1), (l2, c2) = region["start"], region["end"]
        lines.append(f"Selection: {l1}:{c1} to {l2}:{c2}.")
    counts = sel.get("diagnostics")
    if counts and (counts["error"] or counts["warning"]):
        lines.append(f"Flymake: {counts['error']} errors, {counts['warning']} warnings.")
    others = [f"{place(w)} lines {w['visible'][0]}-{w['visible'][1]}" for w in ctx["windows"]]
    if others:
        lines.append("Also visible: " + "; ".join(others) + ".")
    return " ".join(lines)


def hook_input():
    try:
        return json.load(sys.stdin)
    except ValueError:
        return {}


def prompt_context():
    hook_input()
    if in_interview():
        return
    try:
        print(describe(emacs("context", timeout=1.5)))
    except (EmacsError, KeyError, ValueError):
        pass


def tool_path(event):
    tool_input = event.get("tool_input") or {}
    return tool_input.get("file_path") or tool_input.get("notebook_path")


def pre_tool():
    event = hook_input()
    path = tool_path(event)
    tool = event.get("tool_name")
    if tool not in FILE_TOOLS or not path or in_interview():
        return
    try:
        [status] = emacs("status", {"paths": [path]}, timeout=1.5)
    except (EmacsError, ValueError):
        return
    if not status.get("modified"):
        return
    if tool == "Read":
        reason = (
            f"{path} has unsaved edits in the user's Emacs, so the file on disk is stale. "
            "Read the live buffer with mcp__emacs__read_buffer instead."
        )
    else:
        reason = (
            f"{path} has unsaved edits in the user's Emacs; writing the file would conflict with them. "
            "Ask the user to save or discard first, or change the buffer through mcp__emacs__eval_elisp."
        )
    print(json.dumps({
        "hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecision": "deny",
            "permissionDecisionReason": reason,
        }
    }))


def post_tool():
    event = hook_input()
    path = tool_path(event)
    if event.get("tool_name") not in FILE_TOOLS - {"Read"} or not path or in_interview():
        return
    try:
        emacs("revert", {"paths": [path]}, timeout=3)
    except (EmacsError, ValueError):
        pass


def serve():
    from mcp.server.fastmcp import FastMCP

    server = FastMCP(
        "emacs",
        log_level="WARNING",
        instructions=(
            "The user's running Emacs, the editor they are working in. Its buffers are the truth: "
            "a buffer with unsaved edits differs from the file on disk. Use context to see where "
            "their cursor is, read_buffer for files open in Emacs, and diagnostics and lsp for what "
            "Eglot and Flymake already know. show and eval_elisp change what the user sees, so use "
            "them when the task needs it or the user asks."
        ),
    )

    def call(op, args=None, timeout=5.0):
        if in_interview():
            raise EmacsError("The Emacs tools are off in interview sessions")
        return emacs(op, args, timeout)

    @server.tool()
    def context() -> dict:
        """Where the user is in Emacs: selected buffer, file, cursor line and column, selection text, enclosing definition, meow state, Flymake counts, project, and the other visible windows."""
        return call("context")

    @server.tool()
    def buffers() -> list:
        """Files open in the user's Emacs, most recently used first, with unsaved-edit and visibility flags."""
        return call("buffers")

    @server.tool()
    def read_buffer(target: str = "", offset: int = 1, limit: int = 2000) -> str:
        """Read a buffer's live text, unsaved edits included, numbered like Read. TARGET is a file path or buffer name; empty means the buffer the user is in."""
        r = call("read", {"target": target, "offset": offset, "limit": limit})
        name = tilde(r["file"]) if r.get("file") else r["buffer"]
        state = "unsaved edits" if r.get("modified") else "saved"
        body = "".join(
            f"{n:6}\t{line}\n"
            for n, line in enumerate(r["text"].splitlines(), start=r["first"])
        )
        return f"{name} ({state}, {r['total']} lines)\n{body}"

    @server.tool()
    def diagnostics(target: str = "") -> str:
        """Flymake diagnostics (Eglot included) for a buffer: a file path or buffer name, empty for the user's buffer, or "all" for every open file."""
        ds = sorted(call("diagnostics", {"target": target}), key=lambda d: (d["file"] or d["buffer"], d["line"], d["column"]))
        if not ds:
            return "No diagnostics."
        return "\n".join(
            f"{tilde(d['file']) or d['buffer']}:{d['line']}:{d['column']}: {d['severity']}: {d['message']}"
            for d in ds
        )

    @server.tool()
    def lsp(target: str, line: int, column: int = 1, kind: str = "hover") -> dict:
        """Ask the buffer's Eglot server at LINE and COLUMN (1-based): kind is hover, definition or references."""
        return call("lsp", {"target": target, "line": line, "column": column, "kind": kind}, timeout=8)

    @server.tool()
    def show(file: str, line: int = 1, column: int = 0, end_line: int = 0, focus: bool = False) -> dict:
        """Open FILE at LINE in the user's selected Emacs window and flash LINE to END_LINE. This moves their view; FOCUS also raises the Emacs frame."""
        return call("show", {
            "file": file,
            "line": line,
            "column": column or None,
            "end_line": end_line or None,
            "focus": focus,
        })

    @server.tool()
    def eval_elisp(code: str) -> dict:
        """Evaluate Emacs Lisp in the user's Emacs with their selected window and buffer current; returns the printed value of the last form."""
        return call("eval", {"code": code}, timeout=10)

    server.run()


COMMANDS = {
    "mcp": serve,
    "prompt-context": prompt_context,
    "pre-tool": pre_tool,
    "post-tool": post_tool,
}

if __name__ == "__main__":
    if len(sys.argv) != 2 or sys.argv[1] not in COMMANDS:
        sys.exit(f"usage: claude-emacs {{{'|'.join(COMMANDS)}}}")
    COMMANDS[sys.argv[1]]()

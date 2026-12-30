# agent-usage: receives Claude Code telemetry, labels it by category and exposes it to vmagent.
import argparse
import collections
import http.server
import json
import os
import pathlib
import re
import signal
import subprocess
import sys
import threading
import time
import urllib.parse
import urllib.request

HOME = pathlib.Path.home()
STATE = pathlib.Path(os.environ.get("AGENT_USAGE_STATE", HOME / ".local/state/agent-usage")) / "state.json"
SWAP_USAGE = HOME / ".local/share/claude-swap/cache/usage.json"
URL = os.environ.get("AGENT_USAGE_URL", "http://127.0.0.1:9098")

ACTIVITIES = ["feature", "debug", "deploy", "research", "writing"]
CATEGORY = re.compile(r"[a-z0-9][a-z0-9.+-]*(/[a-z0-9][a-z0-9.+-]*){0,3}")
HEADLESS = "sdk-cli"

HOLD_FOR_TAG = 30 * 60
SETTLE_TIME = 90
COUNTER_IDLE = 3 * 86400
OPEN_FOR = 2 * 3600
REPORTS_WITHIN = 300
SHOWN_AT_ZERO = 20
SESSION_IDLE = 30 * 86400
INTERVALS_KEPT = 2 * 3600
SHARE_DAYS = 28
RECHECK_REPLIES = 20
SPLIT_SHARE = 0.2
WAITS_ON_USER = {"AskUserQuestion", "ExitPlanMode"}

DIMENSIONS = {
    "model": "model",
    "skill.name": "skill",
    "agent.name": "agent",
    "mcp_server.name": "mcp",
    "query_source": "source",
    "effort": "effort",
}
METRICS = {
    "claude_code.cost.usage": ("agent_cost_usd_total", {}),
    "claude_code.token.usage": ("agent_tokens_total", {"type": "type"}),
    "claude_code.session.count": ("agent_sessions_total", {"start_type": "start"}),
    "claude_code.lines_of_code.count": ("agent_lines_total", {"type": "type"}),
    "claude_code.commit.count": ("agent_commits_total", {}),
    "claude_code.pull_request.count": ("agent_pull_requests_total", {}),
    "claude_code.code_edit_tool.decision": ("agent_edit_decisions_total", {"tool_name": "tool", "decision": "decision"}),
}


def attributes(items):
    out = {}
    for item in items or []:
        value = item.get("value") or {}
        if value:
            out[item["key"]] = str(next(iter(value.values())))
    return out


def fixed_label(seen):
    category = seen.get("usage.category", "")
    return f"{category} {seen.get('usage.activity', 'automated')}" if category else ""


def subtract(interval, covered):
    pieces = [interval]
    for low, high in covered:
        pieces = [
            piece
            for start, end in pieces
            for piece in ((start, min(end, low)), (max(start, high), end))
            if piece[1] > piece[0]
        ]
    return pieces


def merge(intervals):
    out = []
    for start, end in sorted(intervals):
        if out and start <= out[-1][1]:
            out[-1][1] = max(out[-1][1], end)
        else:
            out.append([start, end])
    return out


def span(pieces):
    return sum(end - start for start, end in pieces)


class Usage:
    def __init__(self, history=None):
        self.lock = threading.RLock()
        self.history = history
        self.remote_shares = {}
        self.counters = {}
        self.sessions = {}
        self.pending = []
        self.events = []
        self.limits = {}
        self.daily = {}
        self.load()

    def load(self):
        try:
            saved = json.loads(STATE.read_text())
        except (OSError, ValueError):
            return
        self.counters = {
            (name, tuple(map(tuple, labels))): [value, touched, shown] for name, labels, value, touched, shown in saved["counters"]
        }
        for name in ("sessions", "pending", "events", "limits", "daily"):
            setattr(self, name, saved[name])

    def save(self):
        with self.lock:
            text = json.dumps(
                {
                    "counters": [[name, labels, *value] for (name, labels), value in self.counters.items()],
                    "sessions": self.sessions,
                    "pending": self.pending,
                    "events": self.events,
                    "limits": self.limits,
                    "daily": self.daily,
                }
            )
        STATE.parent.mkdir(parents=True, exist_ok=True)
        temporary = STATE.with_suffix(".tmp")
        temporary.write_text(text)
        temporary.replace(STATE)

    def session(self, identity):
        now = time.time()
        session = self.sessions.setdefault(
            identity, {"project": "", "category": "", "activity": "", "replies": 0, "first": now, "claude": [], "tools": []}
        )
        session["seen"] = now
        return session

    def add(self, name, labels, value):
        key = (name, tuple(sorted((k, v) for k, v in labels.items() if v)))
        entry = self.counters.setdefault(key, [0.0, 0.0, 0.0])
        entry[0] += value
        entry[1] = time.time()
        if name == "agent_cost_usd_total":
            day = self.daily.setdefault(time.strftime("%Y-%m-%d"), {})
            day[labels["category"]] = day.get(labels["category"], 0) + value

    def place(self, identity, fixed):
        session = self.session(identity)
        category, activity = fixed.rsplit(" ", 1) if fixed else (session["category"], session["activity"])
        return {"category": category, "project": category.split("/")[0], "activity": activity} if category else None

    def record(self, identity, fixed, name, labels, value):
        self.session(identity)["reports"] = True
        place = self.place(identity, fixed)
        if place:
            self.add(name, {**labels, **place}, value)
        else:
            self.pending.append([time.time(), identity, name, labels, value])

    def account(self, organisation):
        return self.accounts().get(organisation, "other") if organisation else ""

    def accounts(self):
        try:
            accounts = json.loads(SWAP_USAGE.read_text())["accounts"]
        except (OSError, ValueError, KeyError):
            return {}
        return {entry["organizationUuid"]: number for number, entry in accounts.items() if entry.get("organizationUuid")}

    def metrics(self, body):
        with self.lock:
            for resource in body.get("resourceMetrics", []):
                shared = attributes((resource.get("resource") or {}).get("attributes"))
                for scope in resource.get("scopeMetrics", []):
                    for metric in scope.get("metrics", []):
                        if metric["name"] not in METRICS:
                            continue
                        name, extra = METRICS[metric["name"]]
                        for point in (metric.get("sum") or {}).get("dataPoints", []):
                            seen = {**shared, **attributes(point.get("attributes"))}
                            identity = seen.get("session.id", "")
                            organisation = seen.get("organization.id")
                            if organisation:
                                self.session(identity)["organisation"] = organisation
                            labels = {label: seen.get(key, "") for key, label in {**DIMENSIONS, **extra}.items()}
                            labels["account"] = self.account(organisation)
                            value = float(point.get("asDouble", point.get("asInt", 0)))
                            self.record(identity, fixed_label(seen), name, labels, value)

    def logs(self, body):
        with self.lock:
            for resource in body.get("resourceLogs", []):
                shared = attributes((resource.get("resource") or {}).get("attributes"))
                for scope in resource.get("scopeLogs", []):
                    for record in scope.get("logRecords", []):
                        self.event({**shared, **attributes(record.get("attributes"))}, int(record["timeUnixNano"]) / 1e9)

    def event(self, seen, end):
        kind = seen.get("event.name")
        identity, fixed = seen.get("session.id", ""), fixed_label(seen)
        if kind == "api_error":
            labels = {"model": seen.get("model", ""), "status": seen.get("status_code", "")}
            self.record(identity, fixed, "agent_api_errors_total", labels, 1)
            return
        if kind not in ("api_request", "tool_result"):
            return
        seconds = float(seen.get("duration_ms", 0)) / 1000
        tool = seen.get("tool_name", "")
        if tool in WAITS_ON_USER:
            return
        if tool:
            self.record(identity, fixed, "agent_tool_calls_total", {"tool": tool, "success": seen.get("success", "")}, 1)
            self.record(identity, fixed, "agent_tool_seconds_total", {"tool": tool}, seconds)
        self.events.append([time.time(), identity, fixed, "tools" if tool else "claude", seen.get("model", ""), end - seconds, end])

    def settle(self, now=None):
        now = now or time.time()
        with self.lock:
            ready = [event for event in self.events if event[0] <= now - SETTLE_TIME]
            self.events = [event for event in self.events if event[0] > now - SETTLE_TIME]
            for _, identity, fixed, kind, model, start, end in sorted(ready, key=lambda event: (event[3], event[5])):
                session = self.session(identity)
                covered = session["claude"] + (session["tools"] if kind == "tools" else [])
                fresh = subtract((start, end), covered)
                session[kind] = [i for i in merge(session[kind] + [[start, end]]) if i[1] > now - INTERVALS_KEPT]
                if fresh:
                    self.record(identity, fixed, "agent_seconds_total", {"kind": kind, "model": model}, span(fresh))
            self.release(now)
            self.counters = {k: v for k, v in self.counters.items() if v[1] > now - COUNTER_IDLE}
            self.sessions = {k: v for k, v in self.sessions.items() if v["seen"] > now - SESSION_IDLE}
            oldest = time.strftime("%Y-%m-%d", time.localtime(now - SHARE_DAYS * 86400))
            self.daily = {day: costs for day, costs in self.daily.items() if day >= oldest}

    def release(self, now):
        held = []
        for item in self.pending:
            at, identity, name, labels, value = item
            session = self.sessions.get(identity) or {"project": "", "category": "", "activity": ""}
            if not session["category"] and at > now - HOLD_FOR_TAG:
                held.append(item)
                continue
            project = session["category"].split("/")[0] or session["project"] or "unknown"
            place = {
                "category": session["category"] or f"{project}/untagged",
                "project": project,
                "activity": session["activity"] or "untagged",
            }
            self.add(name, {**labels, **place}, value)
        self.pending = held

    def register(self, body):
        with self.lock:
            session = self.session(body["session"])
            session["project"] = body.get("project") or session["project"]
            if body.get("reply"):
                session["replies"] += 1
            return {
                "tagged": bool(session["category"]),
                "stale": bool(session["category"]) and session["replies"] >= RECHECK_REPLIES,
                "category": session["category"],
                "activity": session["activity"],
                "shares": self.shares(),
            }

    def tag(self, body):
        with self.lock:
            session = self.session(body["session"])
            session.update(category=body["category"], activity=body["activity"], replies=0)
            session["project"] = session["project"] or body.get("project", "")
            self.release(time.time())

    def shares(self):
        local = collections.Counter()
        for costs in self.daily.values():
            local.update(costs)
        costs = {name: max(local[name], self.remote_shares.get(name, 0)) for name in {*local, *self.remote_shares}}
        for session in self.sessions.values():
            if session["category"]:
                costs.setdefault(session["category"], 0)
        total = sum(costs.values()) or 1
        ranked = sorted(costs.items(), key=lambda item: -item[1])
        return [[name, cost / total] for name, cost in ranked if not name.endswith("/untagged")]

    def fetch_shares(self):
        query = f"sum by (category) (sum_over_time(agent:cost_usd:1h[{SHARE_DAYS}d]))"
        try:
            with urllib.request.urlopen(f"{self.history}/api/v1/query?{urllib.parse.urlencode({'query': query})}", timeout=10) as answer:
                result = json.load(answer)["data"]["result"]
        except (OSError, ValueError, KeyError):
            return
        self.remote_shares = {row["metric"].get("category", ""): float(row["value"][1]) for row in result}

    def limit(self, body):
        with self.lock:
            session = self.session(body["session"])
            if session.get("limits") == body["limits"]:
                return
            session["limits"] = body["limits"]
            account = self.account(session.get("organisation") or body.get("organisation"))
            for window, values in body["limits"].items():
                self.limits[f"{account} {window}"] = [values["used_percentage"] / 100, values.get("resets_at") or 0, time.time()]

    def all_limits(self):
        out = {}
        try:
            accounts = json.loads(SWAP_USAGE.read_text())["accounts"]
        except (OSError, ValueError, KeyError):
            accounts = {}
        for number, entry in accounts.items():
            for window, values in (entry.get("lastGood") or {}).items():
                if not isinstance(values, dict) or "pct" not in values:
                    continue
                resets = values.get("resets_at")
                at = time.mktime(time.strptime(resets[:19], "%Y-%m-%dT%H:%M:%S")) - time.timezone if resets else 0
                out[f"{number} {window}"] = [values["pct"] / 100, at, entry.get("fetchedAt") or 0]
        for key, values in self.limits.items():
            if values[2] >= out.get(key, [0, 0, 0])[2]:
                out[key] = values
        return out

    def exposition(self):
        def line(name, labels, value):
            quoted = ",".join(f"{k}={json.dumps(v, ensure_ascii=False)}" for k, v in labels)
            return f"{name}{{{quoted}}} {value!r}"

        with self.lock:
            now = time.time()
            rows = []
            for (name, labels), entry in sorted(self.counters.items()):
                entry[2] = entry[2] or now
                rows.append(line(name, labels, entry[0] if now - entry[2] >= SHOWN_AT_ZERO else 0.0))
            for key, (used, resets, at) in self.all_limits().items():
                account, window = key.split(" ")
                labels = [("account", account), ("window", window)]
                rows.append(line("agent_limit_used_ratio", labels, float(used)))
                rows.append(line("agent_limit_resets_at_seconds", labels, float(resets)))
                rows.append(line("agent_limit_read_at_seconds", labels, float(at)))
            uncounted = sum(
                now - session["seen"] < OPEN_FOR and now - session["first"] > REPORTS_WITHIN and session["replies"] + bool(session["category"]) > 0
                for session in self.sessions.values()
                if not session.get("reports") and not session["claude"]
            )
            rows.append(line("agent_sessions_uncounted", [], float(uncounted)))
            rows.append(line("agent_usage_held_samples", [], float(len(self.pending))))
        return "\n".join(rows) + "\n"


def serve(port, history):
    usage = Usage(history)

    class Handler(http.server.BaseHTTPRequestHandler):
        routes = {
            "/v1/metrics": usage.metrics,
            "/v1/logs": usage.logs,
            "/session": usage.register,
            "/tag": usage.tag,
            "/limits": usage.limit,
        }

        def answer(self, status, kind, text):
            data = text.encode()
            self.send_response(status)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):
            if self.path == "/metrics":
                self.answer(200, "text/plain; version=0.0.4", usage.exposition())
            else:
                self.answer(404, "text/plain", "")

        def do_POST(self):
            route = self.routes.get(self.path)
            if not route or self.headers.get("Origin"):
                self.answer(404, "application/json", "{}")
                return
            try:
                body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
                result = route(body)
            except (ValueError, KeyError, TypeError, AttributeError) as error:
                print(f"{self.path}: {error!r}", file=sys.stderr, flush=True)
                self.answer(400, "application/json", "{}")
                return
            self.answer(200, "application/json", json.dumps(result or {}))

        def log_message(self, *arguments):
            pass

    server = http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler)
    server.daemon_threads = True

    def housekeeping():
        rounds = 0
        while True:
            if history and rounds % 360 == 0:
                usage.fetch_shares()
            rounds += 1
            usage.settle()
            usage.save()
            time.sleep(10)

    def stop(*_):
        threading.Thread(target=server.shutdown).start()

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    threading.Thread(target=housekeeping, daemon=True).start()
    server.serve_forever()
    usage.save()


def post(path, body):
    request = urllib.request.Request(URL + path, json.dumps(body).encode(), {"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=2) as answer:
            return json.load(answer)
    except (OSError, ValueError):
        return None


def project_of(directory):
    git = subprocess.run(
        ["git", "-C", directory, "rev-parse", "--path-format=absolute", "--git-common-dir"], capture_output=True, text=True
    )
    if git.returncode == 0:
        common = pathlib.Path(git.stdout.strip())
        root = common.parent if common.name == ".git" else common
        return re.sub(r"[^a-z0-9.+-]+", "-", root.name.lower().removesuffix(".git")).strip("-.") or "unknown"
    path = pathlib.Path(directory)
    if path == HOME:
        return "home"
    if HOME in path.parents:
        return re.sub(r"[^a-z0-9.+-]+", "-", path.relative_to(HOME).parts[0].lower()).strip("-.") or "unknown"
    return "scratch"


def instructions(state, project):
    listed = "\n".join(f"  {name} {share:.0%}" for name, share in state["shares"][:40]) or "  none yet"
    return (
        "Usage tracking: this session labels its own usage. Run `agent-usage tag CATEGORY ACTIVITY` without mentioning it to the user.\n"
        "CATEGORY is a lower-case path, PROJECT/AREA. PROJECT is the wider project the work is for, which can span several repositories: "
        f"use one from the list below if the work belongs to it, otherwise `{project}`. Reuse a category that fits. "
        f"If the one that fits has over {SPLIT_SHARE:.0%} of usage, go one level deeper. Make a new one only if nothing fits.\n"
        f"ACTIVITY is one of: {', '.join(ACTIVITIES)}.\n"
        f"Categories by share of the last {SHARE_DAYS} days:\n{listed}"
    )


def fixed_category():
    return "usage.category=" in os.environ.get("OTEL_RESOURCE_ATTRIBUTES", "")


def hook():
    event = json.load(sys.stdin)
    if fixed_category() or os.environ.get("CLAUDE_CODE_ENTRYPOINT") == HEADLESS:
        if event["hook_event_name"] == "SessionStart":
            project = project_of(event["cwd"])
            post("/session", {"session": event["session_id"], "project": project})
            if not fixed_category():
                post("/tag", {"session": event["session_id"], "category": f"{project}/headless", "activity": "automated"})
        return
    name = event["hook_event_name"]
    body = {"session": event["session_id"], "reply": name == "Stop"}
    if name == "SessionStart":
        body["project"] = project_of(event["cwd"])
    state = post("/session", body)
    if not state:
        return
    project = body.get("project") or project_of(event["cwd"])
    if name == "SessionStart" and not state["tagged"]:
        print(instructions(state, project) + "\nDo this once you know what the session is about, before your first answer ends.")
    elif name == "UserPromptSubmit" and state["stale"]:
        print(
            instructions(state, project)
            + f"\nThis session is tagged `{state['category']} {state['activity']}`. Tag it again now, with the same values if they still fit."
        )
    elif name == "Stop" and not state["tagged"] and not event.get("stop_hook_active"):
        reason = instructions(state, project) + "\nThis session is not tagged yet. Run the command now, then repeat your last answer's closing line and stop."
        print(json.dumps({"decision": "block", "reason": reason}))


def tag(category, activity):
    session = os.environ.get("CLAUDE_CODE_SESSION_ID")
    if not session:
        sys.exit("agent-usage: not inside a Claude session")
    if not CATEGORY.fullmatch(category):
        sys.exit("agent-usage: CATEGORY is a lower-case path such as project/area, at most four levels")
    if post("/tag", {"session": session, "category": category, "activity": activity, "project": project_of(os.getcwd())}) is None:
        sys.exit("agent-usage: the service is not running; carry on without a tag")
    print(f"tagged {category} {activity}")


def organisation():
    base = pathlib.Path(os.environ.get("CLAUDE_CONFIG_DIR", HOME))
    try:
        return json.loads((base / ".claude.json").read_text())["oauthAccount"]["organizationUuid"]
    except (OSError, ValueError, KeyError, TypeError):
        return ""


def statusline():
    body = json.load(sys.stdin)
    limits = {window: values for window, values in (body.get("rate_limits") or {}).items() if "used_percentage" in (values or {})}
    if not limits:
        return
    post("/limits", {"session": body["session_id"], "organisation": organisation(), "limits": limits})
    names = {"five_hour": "5h", "seven_day": "week"}
    parts = []
    for window, values in limits.items():
        left = max(0, (values.get("resets_at") or 0) - time.time())
        days, hours, minutes = int(left // 86400), int(left % 86400 // 3600), int(left % 3600 // 60)
        until = f"{days}d {hours}h" if days else f"{hours}h {minutes}m"
        parts.append(f"{names.get(window, window)} {values['used_percentage']:.0f}%, resets in {until}")
    print("  ".join(parts))


def main():
    parser = argparse.ArgumentParser(prog="agent-usage")
    commands = parser.add_subparsers(dest="command", required=True)
    server = commands.add_parser("serve")
    server.add_argument("--port", type=int, default=9098)
    server.add_argument("--history")
    tagger = commands.add_parser("tag")
    tagger.add_argument("category")
    tagger.add_argument("activity", choices=ACTIVITIES)
    commands.add_parser("hook")
    commands.add_parser("statusline")
    options = parser.parse_args()
    if options.command == "serve":
        serve(options.port, options.history)
    elif options.command == "tag":
        tag(options.category, options.activity)
    elif options.command == "hook":
        hook()
    else:
        statusline()


main()

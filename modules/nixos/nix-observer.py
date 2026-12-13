#!/usr/bin/env python3

import argparse
import grp
import hashlib
import json
import os
import re
import secrets
import shlex
import shutil
import signal
import socket
import subprocess
import sys
import syslog
import tempfile
import threading
import time
import urllib.request
from pathlib import Path


PLAN_HEADER = re.compile(r"derivations? will be built")
PLAN_DRV = re.compile(r"([^\s\"]+\.drv)")
OFFLOAD_BUILDERS = "/etc/nix/offload-builders"
# preferLocalBuild is present but empty when false; structuredAttrs puts it in __json.
LOCAL_ONLY = (b'"preferLocalBuild","1"', b'"preferLocalBuild":true')
HEAVY = (
    "linux-",
    "emacs-",
    "ghc-",
    "llvm-",
    "clang-",
    "gcc-",
    "rustc-",
    "chromium-",
    "firefox-",
    "electron-",
    "qtwebengine-",
    "webkitgtk-",
)

BUILD_LOG = 101
BUILD_PHASE = 104
PROGRESS_TYPES = (105, 106)
PROGRESS_MIN_INTERVAL = 2.0
SECRET = re.compile(
    r"(?i)(authorization|access[-_]?token|api[-_]?key|password|passwd|cookie)(=|:|\s+)([^\s]+)"
)
STORE_NAME = re.compile(r"/nix/store/[0-9a-z]{32}-([^/]+?)(?:\.drv)?$")


ACT_COPY_PATH = 100
ACT_BUILD = 105
RES_PROGRESS = 105
LIVE_LINGER = 20.0
LIVE_HEARTBEAT = 5.0
LIVE_URL = "http://%s/metrics/job/fleet_build/instance/%s/invocation/%s"
LIVE_DELETE = (
    "import sys, time, urllib.request\n"
    "time.sleep(float(sys.argv[2]))\n"
    "urllib.request.urlopen(urllib.request.Request(sys.argv[1], method='DELETE'), timeout=5)\n"
)


def builder_host(uri):
    host = re.sub(r"^[a-z-]+://", "", uri)
    host = re.sub(r"^[^@]*@", "", host)
    host = re.sub(r"[?:/ ].*$", "", host)
    return re.sub(r"-builder$", "", host)


def store_uri(uri):
    return str(uri).split("?", 1)[0]


def fleet_gateway():
    try:
        default = Path("/etc/fleet-pushgateway").read_text().strip()
    except OSError:
        default = "pi:9093"
    return os.environ.get("FLEET_PUSHGATEWAY", default)


def label(value):
    return str(value).replace("\\", "\\\\").replace('"', '\\"').replace("\n", " ")


class LiveBuilds:
    def __init__(self, host, invocation):
        self.host = host
        self.url = LIVE_URL % (fleet_gateway(), host, invocation)
        self.lock = threading.Lock()
        self.changed = threading.Event()
        self.builds = {}
        self.owners = {}
        self.relayed = {}
        self.copies = {}
        self.pushed = False
        self.quiet_until = 0.0
        self.thread = None

    def begin(self, drv, builder, uri, phase):
        self.builds[drv] = {
            "drv": drv,
            "package": package_name(drv),
            "builder": builder,
            "uri": uri,
            "phase": phase,
            "since": time.time(),
            "inputs": drv_text(drv) if uri else "",
            "reached": 0.0,
        }
        if self.thread is None:
            self.thread = threading.Thread(target=self.run, daemon=True)
            self.thread.start()

    def enter(self, build, phase):
        if build["phase"] != phase:
            build["phase"] = phase
            build["since"] = time.time()
            build["reached"] = 0.0

    def start(self, activity_id, kind, fields):
        fields = fields or []
        with self.lock:
            if kind == ACT_BUILD and fields and str(fields[0]).endswith(".drv"):
                drv = fields[0]
                machine = str(fields[1]) if len(fields) > 1 and fields[1] else ""
                current = self.builds.get(drv)
                if machine:
                    self.begin(drv, builder_host(machine), store_uri(machine), "upload")
                    self.owners[activity_id] = drv
                elif current and current["phase"] == "upload":
                    self.enter(current, "build")
                    self.relayed[activity_id] = drv
                elif current is None:
                    self.begin(drv, self.host, "", "build")
                    self.owners[activity_id] = drv
            elif kind == ACT_COPY_PATH and len(fields) >= 3:
                path, source, target = (str(field) for field in fields[:3])
                self.copy(activity_id, path, store_uri(source), store_uri(target))
            else:
                return
        self.changed.set()

    def copy(self, activity_id, path, source, target):
        remote = [build for build in self.builds.values() if build["uri"]]
        uploading = [build for build in remote if build["uri"] == target and build["phase"] == "upload"]
        if uploading:
            owner = next((build for build in uploading if path in build["inputs"]), None) or min(uploading, key=lambda build: build["since"])
            self.copies[activity_id] = {"uri": target, "drv": owner["drv"], "started": time.time(), "done": 0, "expected": 0}
            return
        waiting = [build for build in remote if build["uri"] == source and build["phase"] in ("upload", "build", "download")]
        if not waiting:
            return
        output = package_name(path)
        named = [build for build in waiting if output.startswith(build["package"])]
        build = (named or [build for build in waiting if build["phase"] == "build"] or waiting)[0]
        self.enter(build, "download")
        self.copies[activity_id] = {"uri": "", "drv": build["drv"], "started": time.time(), "done": 0, "expected": 0}

    def result(self, activity_id, kind, fields):
        if kind != RES_PROGRESS or activity_id not in self.copies or len(fields or []) < 2:
            return
        with self.lock:
            self.copies[activity_id]["done"] = fields[0] or 0
            self.copies[activity_id]["expected"] = fields[1] or 0
        self.changed.set()

    def stop(self, activity_id, failed_drv):
        with self.lock:
            relayed = self.builds.get(self.relayed.pop(activity_id, None))
            if relayed and relayed["phase"] == "build":
                self.enter(relayed, "download")
                self.changed.set()
            drv = self.owners.pop(activity_id, None)
            if drv is None or drv not in self.builds:
                return
            self.enter(self.builds[drv], "failed" if drv == failed_drv else "done")
        self.changed.set()

    def fail(self, drv):
        with self.lock:
            build = self.builds.get(drv)
            if build is None or build["phase"] == "failed":
                return
            self.enter(build, "failed")
        self.changed.set()

    def progress(self, build):
        if build["phase"] in ("done", "failed"):
            return 1.0
        if build["phase"] == "upload":
            copies = [copy for copy in self.copies.values() if copy["uri"] == build["uri"] and copy["drv"] == build["drv"]]
        elif build["phase"] == "download":
            copies = [copy for copy in self.copies.values() if copy["drv"] == build["drv"] and not copy["uri"]]
        else:
            return 0.0
        expected = sum(copy["expected"] for copy in copies)
        if expected:
            build["reached"] = max(build["reached"], min(1.0, sum(copy["done"] for copy in copies) / expected))
        return build["reached"]

    def render(self):
        now = time.time()
        with self.lock:
            for drv in [drv for drv, build in self.builds.items() if build["phase"] in ("done", "failed") and now - build["since"] > LIVE_LINGER]:
                del self.builds[drv]
            lines = [
                'fleet_build_progress{builder="%s",drv="%s",package="%s",phase="%s",since="%d",pid="%d"} %.4f'
                % (label(build["builder"]), label(os.path.basename(build["drv"])), label(build["package"]), build["phase"], build["since"], os.getpid(), self.progress(build))
                for build in self.builds.values()
            ]
        return "\n".join(lines) + "\n" if lines else ""

    def send(self, body):
        if time.monotonic() < self.quiet_until or (not body and not self.pushed):
            return
        request = urllib.request.Request(self.url, data=body.encode() if body else None, method="PUT" if body else "DELETE")
        try:
            urllib.request.urlopen(request, timeout=2).close()
            self.pushed = bool(body)
        except OSError:
            self.quiet_until = time.monotonic() + 30

    def run(self):
        while True:
            self.changed.wait(LIVE_HEARTBEAT)
            self.changed.clear()
            self.send(self.render())
            time.sleep(0.25)

    def finish(self, exit_code, failed_drv):
        with self.lock:
            for build in self.builds.values():
                if build["phase"] not in ("done", "failed"):
                    self.enter(build, "failed" if exit_code and (build["drv"] == failed_drv or not failed_drv) else "done")
        if self.thread is None:
            return
        self.quiet_until = 0.0
        self.send(self.render())
        if self.pushed:
            subprocess.Popen(
                [sys.executable, "-c", LIVE_DELETE, self.url, str(LIVE_LINGER)],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )


def drv_text(drv):
    try:
        return Path(drv).read_text(errors="replace")
    except OSError:
        return ""


def redact(value):
    return SECRET.sub(r"\1\2<redacted>", value)


def project_name(cwd):
    path = Path(cwd)
    for candidate in (path, *path.parents):
        if (candidate / ".git").exists():
            return candidate.name
    return path.name or "/"


def package_name(path):
    match = STORE_NAME.search(path or "")
    return match.group(1) if match else (path or "unknown")


def otlp_attr(key, value):
    if isinstance(value, bool):
        encoded = {"boolValue": value}
    elif isinstance(value, int):
        encoded = {"intValue": str(value)}
    elif isinstance(value, float):
        encoded = {"doubleValue": value}
    else:
        encoded = {"stringValue": str(value)}
    return {"key": key, "value": encoded}


class Observer:
    def __init__(self, command, argv):
        self.command = command
        self.argv = argv
        self.cwd = os.getcwd()
        self.project = project_name(self.cwd)
        self.host = socket.gethostname()
        self.kind = os.environ.get("NIX_OBSERVER_KIND", self.detect_kind())
        self.unattended = os.environ.get("NIX_OBSERVER_UNATTENDED") == "1"
        self.target = os.environ.get("NIX_OBSERVER_TARGET", self.host)
        self.trace_id = secrets.token_hex(16)
        self.root_span_id = secrets.token_hex(8)
        self.started = time.time_ns()
        self.activities = {}
        self.last_progress = {}
        self.last_progress_at = {}
        self.completed = []
        self.error = ""
        self.failed_drv = ""
        self.compiled = 0
        self.substituted = 0
        self.closure_paths = 0
        self.closure_nar_bytes = 0
        self.reading_plan = False
        self.wake_settled = False
        self.live = LiveBuilds(self.host, self.trace_id[:16])

    def detect_kind(self):
        joined = " ".join(self.argv)
        if "nixos-rebuild" in joined or self.command == "nixos-rebuild":
            return "rebuild"
        if self.command == "home-manager":
            return "home-rebuild"
        return "nix-build"

    def has_build_intent(self):
        if self.command in {
            "nix-build",
            "nix-env",
            "nix-prefetch-url",
            "nix-shell",
            "nixos-rebuild",
            "home-manager",
            "nh",
        }:
            return True
        if self.command != "nix":
            return False
        words = [arg for arg in self.argv if not arg.startswith("-")]
        if not words:
            return False
        pair = " ".join(words[:2])
        return words[0] in {"build", "develop", "run", "shell", "print-dev-env"} or pair in {
            "flake check",
            "profile install",
            "profile upgrade",
            "store repair",
        }

    def span_id(self, activity_id):
        return hashlib.blake2b(str(activity_id).encode(), digest_size=8).hexdigest()

    def redundant_progress(self, event):
        if event is None or event.get("action") != "result":
            return False
        if event.get("type") not in PROGRESS_TYPES:
            return False
        key = (event.get("id"), event.get("type"))
        fields = event.get("fields", [])
        if self.last_progress.get(key) == fields:
            return True
        now = time.monotonic()
        if now - self.last_progress_at.get(key, 0.0) < PROGRESS_MIN_INTERVAL:
            return True
        self.last_progress[key] = fields
        self.last_progress_at[key] = now
        return False

    def builders_disabled(self):
        for index, argument in enumerate(self.argv):
            if argument == "--builders" and index + 1 < len(self.argv):
                return not self.argv[index + 1].strip()
            if (
                argument == "--option"
                and index + 2 < len(self.argv)
                and self.argv[index + 1] == "builders"
            ):
                return not self.argv[index + 2].strip()
        return False

    def consider_wake(self, raw):
        if self.wake_settled:
            return
        if self.builders_disabled():
            self.wake_settled = True
            return
        if not self.reading_plan:
            self.reading_plan = bool(PLAN_HEADER.search(raw))
            return
        match = PLAN_DRV.search(raw)
        if match is None:
            self.wake_settled = True
            return
        try:
            with open(match.group(1), "rb") as handle:
                content = handle.read()
        except OSError:
            return
        if any(marker in content for marker in LOCAL_ONLY) or not heavy(match.group(1)):
            return
        self.wake_settled = True
        try:
            hosts = Path(OFFLOAD_BUILDERS).read_text().split()
        except OSError:
            return
        for host in hosts:
            sys.stderr.write(
                "\033[1;33m[offload] build plan needs a builder: waking %s\033[0m\n" % host
            )
            sys.stderr.flush()
            subprocess.Popen(
                ["builder-wake", "--async", host],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )

    def parse(self, raw):
        self.consider_wake(raw)
        if not raw.startswith("@nix "):
            return None
        try:
            event = json.loads(raw[5:])
        except json.JSONDecodeError:
            return None
        action = event.get("action")
        activity_id = event.get("id")
        if action == "start":
            fields = event.get("fields", [])
            text = event.get("text", "")
            self.live.start(activity_id, event.get("type"), fields)
            drv = fields[0] if event.get("type") == ACT_BUILD and fields and isinstance(fields[0], str) and fields[0].endswith(".drv") else ""
            classification = "activity"
            if drv:
                classification = "compiled_remote" if len(fields) > 1 and fields[1] else "compiled_local"
                self.compiled += 1
            elif re.search(r"copy|download|fetch|substitut", text, re.I):
                classification = "substituted"
                self.substituted += 1
            self.activities[activity_id] = {
                "id": activity_id,
                "parent": event.get("parent", 0),
                "started": time.time_ns(),
                "text": text,
                "fields": fields,
                "drv": drv,
                "package": package_name(drv or text),
                "classification": classification,
                "builder": str(fields[1]) if drv and len(fields) > 1 and fields[1] else self.host,
                "phase": "",
                "logs": tempfile.TemporaryFile(mode="w+t", encoding="utf-8") if drv else None,
            }
        if action == "result":
            self.live.result(activity_id, event.get("type"), event.get("fields", []))
        if action == "result" and activity_id in self.activities:
            activity = self.activities[activity_id]
            fields = event.get("fields", [])
            if event.get("type") == BUILD_PHASE and fields:
                activity["phase"] = str(fields[0])
            if event.get("type") == BUILD_LOG and fields and activity["logs"]:
                activity["logs"].write(str(fields[0]) + "\n")
        elif action == "stop":
            self.live.stop(activity_id, self.failed_drv)
            for progress_type in PROGRESS_TYPES:
                self.last_progress.pop((activity_id, progress_type), None)
                self.last_progress_at.pop((activity_id, progress_type), None)
            if activity_id in self.activities:
                activity = self.activities.pop(activity_id)
                activity["ended"] = time.time_ns()
                self.completed.append(activity)
        elif action == "msg":
            message = event.get("msg", "")
            if event.get("level", 1) == 0 or message.startswith("error:"):
                self.error = message
                match = re.search(r"(/nix/store/[0-9a-z]{32}-[^ '\"]+\.drv)", message)
                if match:
                    self.failed_drv = match.group(1)
                    self.live.fail(self.failed_drv)
        return event

    def log(self, event):
        event.update(
            {
                "host": self.host,
                "project": self.project,
                "trace_id": self.trace_id,
                "kind": self.kind,
                "target": self.target,
            }
        )
        identifier = "nix-observer-summary" if event["event"] == "nix_build" else "nix-observer"
        syslog.openlog(identifier)
        syslog.syslog(syslog.LOG_INFO, json.dumps(event, separators=(",", ":")))

    def export_trace(self, exit_code, ended):
        spans = []
        for activity in self.completed:
            attributes = {
                "host.name": self.host,
                "nix.project": self.project,
                "nix.kind": self.kind,
                "nix.classification": activity["classification"],
                "nix.package": activity["package"],
                "nix.derivation": activity["drv"],
                "nix.phase": activity["phase"],
                "nix.builder": activity["builder"],
            }
            parent = self.root_span_id
            if activity["parent"] in {item["id"] for item in self.completed}:
                parent = self.span_id(activity["parent"])
            failed = bool(exit_code and activity["drv"] == self.failed_drv)
            spans.append(
                {
                    "traceId": self.trace_id,
                    "spanId": self.span_id(activity["id"]),
                    "parentSpanId": parent,
                    "name": activity["package"] if activity["drv"] else activity["text"],
                    "kind": 1,
                    "startTimeUnixNano": str(activity["started"]),
                    "endTimeUnixNano": str(activity["ended"]),
                    "attributes": [otlp_attr(key, value) for key, value in attributes.items() if value],
                    "status": {"code": 2 if failed else 1, "message": self.error if failed else ""},
                }
            )
        root_attrs = {
            "host.name": self.host,
            "nix.project": self.project,
            "nix.kind": self.kind,
            "nix.target": self.target,
            "nix.command": redact(shlex.join([self.command, *self.argv])),
            "nix.unattended": self.unattended,
            "nix.exit_code": exit_code,
            "nix.compiled": self.compiled,
            "nix.substituted": self.substituted,
            "nix.closure_paths": self.closure_paths,
            "nix.closure_nar_bytes": self.closure_nar_bytes,
        }
        spans.append(
            {
                "traceId": self.trace_id,
                "spanId": self.root_span_id,
                "name": f"{self.kind} {self.project}",
                "kind": 1,
                "startTimeUnixNano": str(self.started),
                "endTimeUnixNano": str(ended),
                "attributes": [otlp_attr(key, value) for key, value in root_attrs.items()],
                "status": {"code": 2 if exit_code else 1, "message": self.error if exit_code else ""},
            }
        )
        payload = {
            "resourceSpans": [
                {
                    "resource": {
                        "attributes": [
                            otlp_attr("service.name", "nix-build"),
                            otlp_attr("host.name", self.host),
                        ]
                    },
                    "scopeSpans": [{"scope": {"name": "nix-observer"}, "spans": spans}],
                }
            ]
        }
        request = urllib.request.Request(
            "http://127.0.0.1:14318/v1/traces",
            data=json.dumps(payload).encode(),
            headers={"Content-Type": "application/json"},
        )
        try:
            urllib.request.urlopen(request, timeout=0.25).read()
        except Exception:
            pass

    def closure_summary(self):
        if self.failed_drv:
            return
        derivations = sorted({activity["drv"] for activity in self.completed if activity["drv"]})
        if not derivations:
            return
        real_store = os.environ.get("NIX_OBSERVER_REAL_NIX_STORE")
        real_nix = os.environ.get("NIX_OBSERVER_REAL_NIX")
        if not real_store or not real_nix:
            return
        try:
            outputs = subprocess.run(
                [real_store, "--query", "--outputs", *derivations],
                check=True,
                capture_output=True,
                text=True,
                timeout=30,
            ).stdout.split()
            if not outputs:
                return
            info = subprocess.run(
                [real_nix, "path-info", "--json", "-S", "-r", *outputs],
                check=True,
                capture_output=True,
                text=True,
                timeout=60,
            )
            paths = json.loads(info.stdout)
            items = paths.values() if isinstance(paths, dict) else paths
            self.closure_paths = len(paths)
            self.closure_nar_bytes = sum(item.get("narSize", 0) for item in items)
        except (OSError, subprocess.SubprocessError, json.JSONDecodeError):
            pass

    def finish(self, exit_code):
        ended = time.time_ns()
        for activity in list(self.activities.values()):
            activity["ended"] = ended
            self.completed.append(activity)
        duration = (ended - self.started) / 1_000_000_000
        if exit_code and not self.failed_drv:
            candidates = [activity["drv"] for activity in self.completed if activity["drv"]]
            if candidates:
                self.failed_drv = candidates[-1]
        self.closure_summary()
        self.live.finish(exit_code, self.failed_drv)
        failed_package = package_name(self.failed_drv) if self.failed_drv else ""
        for activity in self.completed:
            if not activity["drv"]:
                continue
            failed = bool(exit_code and activity["drv"] == self.failed_drv)
            self.log(
                {
                    "event": "nix_derivation",
                    "package": activity["package"],
                    "derivation": activity["drv"],
                    "classification": activity["classification"],
                    "duration_seconds": round((activity["ended"] - activity["started"]) / 1e9, 3),
                    "status": "failed" if failed else "success",
                    "phase": activity["phase"],
                    "builder": activity["builder"],
                }
            )
            if failed and activity["logs"]:
                activity["logs"].seek(0)
                for line in activity["logs"]:
                    self.log(
                        {
                            "event": "nix_build_log",
                            "package": activity["package"],
                            "derivation": activity["drv"],
                            "message": redact(line.rstrip("\n")),
                        }
                    )
            if activity["logs"]:
                activity["logs"].close()
        if not (self.has_build_intent() or self.compiled or self.substituted or self.kind != "nix-build"):
            return
        alert_eligible = self.unattended or self.kind in {"rebuild", "home-rebuild"}
        self.log(
            {
                "event": "nix_build",
                "status": "failed" if exit_code else "success",
                "exit_code": exit_code,
                "duration_seconds": round(duration, 3),
                "compiled": self.compiled,
                "substituted": self.substituted,
                "required": self.compiled + self.substituted,
                "closure_paths": self.closure_paths,
                "closure_nar_bytes": self.closure_nar_bytes,
                "failed_package": failed_package,
                "error": redact(self.error),
                "alert_eligible": alert_eligible,
                "command": redact(shlex.join([self.command, *self.argv])),
                "cwd": self.cwd,
            }
        )
        self.export_trace(exit_code, ended)


def add_log_options(argv):
    if "--log-format" in argv:
        return argv
    options = ["--log-format", "internal-json", "-v"]
    split = next((i for i, arg in enumerate(argv) if arg in ("--", "-c", "--command")), len(argv))
    return argv[:split] + options + argv[split:]


def heavy(drv):
    return os.path.basename(drv).split("-", 1)[-1].startswith(HEAVY)


def runs_tool_shell(command, argv):
    if command == "nix-shell":
        return True
    words = [arg for arg in argv if not arg.startswith("-")]
    return command == "nix" and bool(words) and words[0] in {"shell", "run", "develop"}


def process_tree(pid):
    found = [pid]
    for task in Path("/proc/%d/task" % pid).glob("*"):
        try:
            children = (task / "children").read_text().split()
        except OSError:
            continue
        for child in children:
            found.extend(process_tree(int(child)))
    return found


def path_store_tops(pid):
    try:
        environ = Path("/proc/%d/environ" % pid).read_bytes()
    except OSError:
        return set()
    tops = set()
    for entry in environ.split(b"\0"):
        if not entry.startswith(b"PATH="):
            continue
        for directory in entry[5:].decode(errors="replace").split(":"):
            parts = directory.split("/")
            if len(parts) >= 4 and directory.startswith("/nix/store/"):
                tops.add("/".join(parts[:4]))
    return tops


class ToolRoots:
    def __init__(self, nix_store):
        runtime = os.environ.get("XDG_RUNTIME_DIR") or "/run/user/%d" % os.getuid()
        self.nix_store = nix_store
        self.dir = Path(runtime) / "nix-shell-roots" / str(os.getpid())
        self.rooted = set()

    def refresh(self, pid):
        for process in process_tree(pid):
            for top in path_store_tops(process) - self.rooted:
                self.rooted.add(top)
                self.dir.mkdir(parents=True, exist_ok=True)
                link = self.dir / str(len(self.rooted))
                subprocess.run(
                    [self.nix_store, "--add-root", str(link), "--indirect", "--realise", top],
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )

    def watch(self, child):
        while child.poll() is None:
            try:
                self.refresh(child.pid)
            except OSError:
                pass
            time.sleep(2)

    def release(self):
        shutil.rmtree(self.dir, ignore_errors=True)


def spawns_interactive_shell(command, argv):
    if command == "nix-shell":
        return not {"--run", "--command", "-i"} & set(argv)
    if command != "nix":
        return False
    words = [arg for arg in argv if not arg.startswith("-")]
    return (
        bool(words)
        and words[0] in {"develop", "shell", "repl"}
        and not {"--command", "-c"} & set(argv)
    )


def realise_first(command, argv):
    if command == "nix-shell":
        return argv + ["--run", "true"] if {"-p", "--packages"} & set(argv) else None
    index = next((i for i, arg in enumerate(argv) if not arg.startswith("-")), None)
    if index is None:
        return None
    verb = {"shell": ["build", "--no-link"], "develop": ["print-dev-env"]}.get(argv[index])
    return argv[:index] + verb + argv[index + 1 :] if verb else None


def interrupt(signum, frame):
    signal.signal(signal.SIGINT, signal.SIG_IGN)
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    raise KeyboardInterrupt


def main():
    signal.signal(signal.SIGINT, interrupt)
    signal.signal(signal.SIGTERM, interrupt)
    parser = argparse.ArgumentParser()
    parser.add_argument("--observed-command", dest="command", required=True)
    parser.add_argument("--observed-real", dest="real", required=True)
    options, forwarded = parser.parse_known_args()
    interactive = spawns_interactive_shell(options.command, forwarded)
    if not interactive:
        roots = None
        if runs_tool_shell(options.command, forwarded):
            roots = ToolRoots(str(Path(options.real).parent / "nix-store"))
        return observe(options.command, options.real, forwarded, roots, None)
    prepared = realise_first(options.command, forwarded)
    if prepared:
        exit_code = observe(options.command, options.real, prepared, None, subprocess.DEVNULL)
        if exit_code:
            return exit_code
    command = [options.real, *forwarded]
    if not runs_tool_shell(options.command, forwarded):
        os.execv(command[0], command)
    roots = ToolRoots(str(Path(options.real).parent / "nix-store"))
    child = subprocess.Popen(command)
    threading.Thread(target=roots.watch, args=(child,), daemon=True).start()
    try:
        exit_code = child.wait()
    except KeyboardInterrupt:
        exit_code = child.wait()
    finally:
        roots.release()
    return exit_code


def as_text(event, line, shown_level, build_logs):
    if event is None:
        return line.rstrip("\n")
    action = event.get("action")
    if action == "msg" and event.get("level", 0) <= shown_level:
        message = event.get("msg", "")
        # Nix 2.34 logs store-optimise hard links at talkative verbosity but labels them level 0 in internal-json.
        if shown_level < 4 and message.startswith('linking "') and '"/nix/store/.links/' in message:
            return None
        return message
    if action == "start" and event.get("text") and event.get("level", 0) <= shown_level:
        return event["text"]
    if action == "result" and build_logs and event.get("type") == BUILD_LOG:
        return str((event.get("fields") or [""])[0])
    return None


def may_join_novpn():
    if os.getuid() == 0:
        return True
    try:
        return grp.getgrnam("novpn").gr_gid in os.getgroups()
    except KeyError:
        return False


def observe(name, real, forwarded, roots, stdout):
    observer = Observer(name, forwarded)
    command_args = add_log_options(forwarded) if observer.has_build_intent() else forwarded
    command = [real, *command_args]
    if os.environ.get("NIX_OBSERVER_NOVPN") == "1" and Path("/run/wrappers/bin/sg").exists() and may_join_novpn():
        command = ["/run/wrappers/bin/sg", "novpn", "-c", "exec " + shlex.join(command)]
    nom = None
    plain = os.environ.get("NIX_OBSERVER_PLAIN") == "1"
    rendered = observer.has_build_intent() and not plain and not sys.stderr.isatty()
    shown_level = 3 + sum(arg in ("-v", "--verbose") for arg in forwarded) - sum(arg in ("--quiet",) for arg in forwarded)
    build_logs = bool({"-L", "--print-build-logs"} & set(forwarded))
    if observer.has_build_intent() and not plain and sys.stderr.isatty():
        nom_environment = os.environ.copy()
        real_nix = os.environ.get("NIX_OBSERVER_REAL_NIX", real)
        nom_environment["PATH"] = str(Path(real_nix).parent) + os.pathsep + nom_environment.get("PATH", "")
        nom = subprocess.Popen(
            [os.environ.get("NIX_OBSERVER_NOM", "nom"), "--json"],
            stdin=subprocess.PIPE,
            text=True,
            env=nom_environment,
        )
    child = subprocess.Popen(command, stdout=stdout, stderr=subprocess.PIPE, text=True, bufsize=1)
    if roots:
        threading.Thread(target=roots.watch, args=(child,), daemon=True).start()
    try:
        for line in child.stderr:
            event = observer.parse(line.rstrip("\n"))
            if nom:
                try:
                    nom.stdin.write(line)
                    nom.stdin.flush()
                except BrokenPipeError:
                    sys.stderr.write(line)
            elif rendered:
                text = as_text(event, line, shown_level, build_logs)
                if text is not None:
                    sys.stderr.write(text + "\n")
            elif not observer.redundant_progress(event):
                sys.stderr.write(line)
        exit_code = child.wait()
    except KeyboardInterrupt:
        child.send_signal(2)
        exit_code = child.wait()
    finally:
        if nom:
            try:
                nom.stdin.close()
            except (BrokenPipeError, AttributeError):
                pass
            nom.wait()
        if roots:
            roots.release()
    observer.finish(exit_code)
    return exit_code


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
# One status line per minute for a nix build or deploy log written with NIX_OBSERVER_PLAIN=1.
# Every line names the stage, its progress, the current derivation, log growth, elapsed and time in stage.

import argparse
import ctypes
import fcntl
import json
import math
import os
import re
import shutil
import signal
import statistics
import subprocess
import sys
import time
from collections import defaultdict, deque
from datetime import datetime
from pathlib import Path

TAIL_BYTES = 400_000
PROGRESS = re.compile(rb'"fields":\[(\d+),(\d+),(\d+),(\d+)\],"id":\d+,"type":105')
DRV = re.compile(rb"/nix/store/[0-9a-z]{32}-([^\"'\s/]+?)\.drv")
ALARM = re.compile(rb"[^\n]*(?:error:|Cannot build|Failed to |Rolling back|De-activating)[^\n]*")
VERDICT = re.compile(rb"(?m)^(VERIFIED|ROLLED BACK):.*$")
EXIT = re.compile(rb"(?m)^EXIT=(\d+)")
HISTORY = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state") / "nix-watch/history.jsonl"
POLL_SECONDS = 5
CPU_WINDOW = 60
KILL_GRACE = 20
SHOWN_BUILDS = 4
ACT_BUILD = 105
STORE_NAME = re.compile(r"/nix/store/[0-9a-z]{32}-(.+?)(?:\.drv)?$")
VERSION = re.compile(r"-[0-9].*$")
UNKEYED_OPTIONS = {"--only", "--base", "-o", "--out-link", "--option"}
PR_SET_CHILD_SUBREAPER = 36


def stage_of(data, tail):
    if b"Deployment confirmed" in data:
        return "CONFIRM"
    if b"Rolling back" in data:
        return "ROLLBACK"
    if b"Activating profile" in data or b"activating the configuration" in data:
        return "ACTIVATE"
    if b"to 'ssh://" in tail:
        return "COPY"
    if b"from 'https://" in tail:
        return "DOWNLOAD"
    if b"from 'ssh://" in tail:
        return "SEED"
    if b'"action":"start"' in tail and b".drv" in tail:
        return "BUILD"
    if b"building '/nix/store/" in tail:
        return "BUILD"
    if b'"type":112' in tail:
        return "FETCH"
    return "EVAL"


def sample(path):
    try:
        data = Path(path).read_bytes()
    except OSError:
        data = b""
    tail = data[-TAIL_BYTES:]
    progress = max(
        (tuple(int(n) for n in m.groups()) for m in PROGRESS.finditer(tail)),
        key=lambda item: item[1],
        default=(0, 0, 0, 0),
    )
    drvs = DRV.findall(tail)
    return data, {
        "bytes": len(data),
        "progress": progress,
        "drv": drvs[-1].decode() if drvs else "-",
        "stage": stage_of(data, tail),
    }, tail


def span(seconds):
    seconds = int(seconds)
    return "%ds" % seconds if seconds < 100 else "%dm%02ds" % divmod(seconds, 60)


def describe(signals, delta, tail, state):
    done, expected, running, failed = signals["progress"]
    pct = f"{done * 100 // expected}% ({done}/{expected})" if expected else "n/a"
    alarms = ALARM.findall(tail)
    line = "%s %s %s %s run=%d fail=%d +%dB" % (
        datetime.now().strftime("%H:%M:%S"),
        signals["stage"],
        pct,
        signals["drv"],
        running,
        failed,
        delta,
    )
    if state:
        line += " t=%s silent=%s cpu=%d%% builders=%d%%" % (
            span(state["elapsed"]),
            span(state["silent"]),
            state["cpu"],
            state["builder_cpu"],
        )
    if alarms:
        line += " | " + alarms[-1].decode(errors="replace").strip()[:160]
    return line


def package(drv):
    match = STORE_NAME.search(drv)
    return VERSION.sub("", match.group(1) if match else drv)


def builder_host(uri):
    host = re.sub(r"^[a-z-]+://(?:[^@]*@)?", "", uri)
    return re.sub(r"-builder$", "", re.sub(r"[?:/ ].*$", "", host)) or "local"


def job_name(command):
    words = []
    skip = False
    for word in command:
        if skip or word == "sudo-granted":
            skip = False
        elif word in UNKEYED_OPTIONS:
            skip = True
        else:
            words.append(word)
    return " ".join(words)


class History:
    def __init__(self):
        HISTORY.parent.mkdir(parents=True, exist_ok=True)
        self.rows = defaultdict(list)
        with HISTORY.open("a+") as store:
            fcntl.flock(store, fcntl.LOCK_EX)
            store.seek(0)
            rows = [json.loads(line) for line in store if line.endswith("}\n")]
            imported = max((row["at"] for row in rows if row["kind"] == "build"), default=0)
            fresh = self.journal(imported)
            store.writelines(json.dumps(row) + "\n" for row in fresh)
        for row in rows + fresh:
            self.rows[row["kind"], row["name"]].append(row)

    def journal(self, since):
        try:
            entries = subprocess.run(
                ["journalctl", "-t", "nix-observer", "--since", "@%d" % since, "-g", "nix_derivation", "-o", "json", "--no-pager"],
                capture_output=True,
                text=True,
                timeout=60,
                check=False,
            ).stdout.splitlines()
        except (OSError, subprocess.TimeoutExpired):
            return []
        rows = []
        for entry in entries:
            try:
                entry = json.loads(entry)
                event = json.loads(entry["MESSAGE"])
            except (ValueError, TypeError, KeyError):
                continue
            at = int(entry["__REALTIME_TIMESTAMP"]) / 1e6
            if at > since and event.get("event") == "nix_derivation" and event.get("status") == "success":
                remote = event.get("classification") == "compiled_remote"
                rows.append({
                    "kind": "build",
                    "name": package(event["derivation"]),
                    "where": builder_host(event["builder"]) if remote else "local",
                    "seconds": event["duration_seconds"],
                    "at": at,
                })
        return rows

    def usual(self, kind, name, where):
        rows = self.rows.get((kind, name), [])
        rows = [row for row in rows if row["where"] == where] or rows
        times = sorted(row["seconds"] for row in rows)
        if not times:
            return None
        return {
            "median": statistics.median(times),
            "most": times[math.ceil(0.9 * len(times)) - 1],
            "longest": times[-1],
            "n": len(times),
        }

    def record(self, rows):
        with HISTORY.open("a") as store:
            fcntl.flock(store, fcntl.LOCK_EX)
            store.writelines(json.dumps(row) + "\n" for row in rows)


class Task:
    def __init__(self, kind, name, where, now):
        self.kind = kind
        self.name = name
        self.where = where
        self.began = now
        self.spoke = now
        self.longest_silence = 0
        self.ids = set()

    def heard(self, now):
        self.longest_silence = max(self.longest_silence, now - self.spoke)
        self.spoke = now

    def rows(self, now):
        self.heard(now)
        shared = {"name": self.name, "where": self.where, "at": time.time()}
        rows = [{"kind": self.kind + "-silence", "seconds": round(self.longest_silence, 1), **shared}]
        if self.kind != "build":
            rows.append({"kind": self.kind, "seconds": round(now - self.began, 1), **shared})
        return rows

    def view(self, now, history):
        return {
            "kind": self.kind,
            "name": self.name,
            "where": self.where,
            "elapsed": now - self.began,
            "silent": now - self.spoke,
            "usual": history.usual(self.kind, self.name, self.where),
            "usual_silence": history.usual(self.kind + "-silence", self.name, self.where),
        }


class Tracker:
    def __init__(self, job, now):
        self.job = job
        self.offset = 0
        self.partial = b""
        self.whole = Task("job", job, "local", now)
        self.stage = Task("stage", job + " EVAL", "local", now)
        self.builds = {}
        self.drvs = {}
        self.finished = []

    def feed(self, path, now):
        with open(path, "rb") as log:
            log.seek(self.offset)
            chunk = log.read()
        if not chunk:
            return
        self.offset += len(chunk)
        self.whole.heard(now)
        self.stage.heard(now)
        *lines, self.partial = (self.partial + chunk).split(b"\n")
        for line in lines:
            if line.startswith(b"@nix "):
                self.read(line[5:], now)
        name = "%s %s" % (self.job, sample(path)[1]["stage"])
        if name != self.stage.name:
            self.finished += self.stage.rows(now)
            self.stage = Task("stage", name, "local", now)

    def read(self, line, now):
        try:
            event = json.loads(line)
        except ValueError:
            return
        key = event.get("id")
        fields = event.get("fields") or []
        if event.get("action") == "start" and event.get("type") == ACT_BUILD and fields:
            drv = str(fields[0])
            where = builder_host(str(fields[1])) if len(fields) > 1 and fields[1] else "local"
            task = self.builds.setdefault(drv, Task("build", package(drv), where, now))
            task.ids.add(key)
            self.drvs[key] = drv
        drv = self.drvs.get(key)
        if drv is None:
            return
        task = self.builds[drv]
        task.heard(now)
        if event.get("action") == "stop":
            del self.drvs[key]
            task.ids.discard(key)
            if not task.ids:
                self.finished += self.builds.pop(drv).rows(now)

    def views(self, now, history):
        return [task.view(now, history) for task in (self.whole, self.stage, *self.builds.values())]

    def close(self, now):
        return self.finished + self.stage.rows(now) + self.whole.rows(now)


class CpuMeter:
    def __init__(self):
        self.ticks = {}
        self.samples = deque()

    def seconds(self, pids):
        used = 0
        for pid in pids:
            try:
                fields = Path("/proc/%d/stat" % pid).read_text().rpartition(")")[2].split()
            except OSError:
                continue
            identity = pid, fields[19]
            ticks = int(fields[11]) + int(fields[12])
            used += ticks - self.ticks.get(identity, 0)
            self.ticks[identity] = ticks
        return used / os.sysconf("SC_CLK_TCK")

    def measure(self, now):
        clients = descendants({os.getpid()})
        builders = descendants(daemon_workers(clients))
        self.samples.append((now, self.seconds(clients), self.seconds(builders)))
        while now - self.samples[0][0] > CPU_WINDOW:
            self.samples.popleft()
        elapsed = max(now - self.samples[0][0], POLL_SECONDS)
        recent = list(self.samples)[1:]
        return [100 * sum(sample[i] for sample in recent) / elapsed for i in (1, 2)]


def process_table():
    table = {}
    for entry in Path("/proc").iterdir():
        if entry.name.isdigit():
            try:
                fields = (entry / "stat").read_text().rpartition(")")[2].split()
            except OSError:
                continue
            if fields[0] != "Z":
                table[int(entry.name)] = int(fields[1])
    return table


def descendants(roots):
    table = process_table()
    found = []
    frontier = set(roots)
    while frontier:
        frontier = {pid for pid, parent in table.items() if parent in frontier}
        found.extend(frontier)
    return found


# The nix daemon names each connection's worker process "nix-daemon CLIENT_PID".
def daemon_workers(clients):
    workers = []
    for pid in process_table():
        try:
            words = Path("/proc/%d/cmdline" % pid).read_bytes().split(b"\0")
        except OSError:
            continue
        if words[0].endswith(b"nix-daemon") and len(words) > 1 and words[1].isdigit() and int(words[1]) in clients:
            workers.append(pid)
    return workers


def send(signum, pids):
    privileged = []
    for pid in pids:
        try:
            os.kill(pid, signum)
        except ProcessLookupError:
            pass
        except PermissionError:
            privileged.append(str(pid))
    if privileged and shutil.which("sudo-granted"):
        try:
            subprocess.run(
                ["sudo-granted", "sudo", "-n", "kill", "-%d" % signum, *privileged],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=30,
                check=False,
            )
        except subprocess.TimeoutExpired:
            pass


def reap():
    try:
        while os.waitpid(-1, os.WNOHANG)[0]:
            pass
    except ChildProcessError:
        pass


def kill_tree():
    workers = daemon_workers(descendants({os.getpid()}))

    def alive():
        reap()
        return descendants({os.getpid()}) + descendants(workers)

    send(signal.SIGTERM, descendants({os.getpid()}))
    for last in (False, True):
        deadline = time.monotonic() + KILL_GRACE
        while time.monotonic() < deadline:
            if not alive():
                return []
            time.sleep(0.2)
        if not last:
            send(signal.SIGKILL, alive())
    return alive()


def state_path(log):
    return Path(log + ".state")


def write_state(log, state, pid=None):
    scratch = Path(log + ".state.new")
    scratch.write_text(json.dumps({"pid": pid or os.getpid(), **state}))
    scratch.replace(state_path(log))


def read_state(log):
    try:
        state = json.loads(state_path(log).read_text())
        os.kill(state["pid"], 0)
    except (OSError, ValueError):
        return None
    return state


def supervise(log, command):
    ctypes.CDLL(None).prctl(PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0)
    asked_to_stop = []
    signal.signal(signal.SIGTERM, lambda *_: asked_to_stop.append(True))
    signal.signal(signal.SIGINT, lambda *_: asked_to_stop.append(True))

    def finish(code, *notes):
        with open(log, "a") as out:
            out.write("".join("\n%s" % note for note in notes) + "\nEXIT=%d\n" % code)
        state_path(log).unlink(missing_ok=True)

    with open(log, "ab") as out:
        try:
            child = subprocess.Popen(
                command,
                stdin=subprocess.DEVNULL,
                stdout=out,
                stderr=subprocess.STDOUT,
                env=dict(os.environ, NIX_OBSERVER_PLAIN="1"),
                restore_signals=True,
            )
        except OSError as problem:
            return finish(127, "error: %s" % problem)

    # Linux CLOCK_MONOTONIC stops during suspend, so sleep never counts as elapsed or silent.
    now = time.monotonic()
    tracker = Tracker(job_name(command), now)
    history = History()
    meter = CpuMeter()
    while True:
        try:
            code = child.wait(timeout=POLL_SECONDS)
        except subprocess.TimeoutExpired:
            code = None
        now = time.monotonic()
        tracker.feed(log, now)
        if code is not None:
            if code == 0:
                history.record(tracker.close(now))
            return finish(code if code >= 0 else 128 - code)
        if asked_to_stop:
            survivors = kill_tree()
            notes = ["error: stopped on request"]
            if survivors:
                notes.append("error: could not kill: %s" % " ".join(map(str, survivors)))
            return finish(143, *notes)
        cpu, builder_cpu = meter.measure(now)
        write_state(log, {
            "elapsed": now - tracker.whole.began,
            "silent": now - tracker.whole.spoke,
            "cpu": cpu,
            "builder_cpu": builder_cpu,
            "tasks": tracker.views(now, history),
        })


def busy(path):
    return read_state(str(path)) is not None


def launch(log, command):
    path = Path(log)
    path.parent.mkdir(parents=True, exist_ok=True)
    if busy(path):
        print("log busy: %s is being written by a job without EXIT= yet; pick another path" % log, file=sys.stderr)
        sys.exit(4)
    path.write_bytes(b"")
    Path(log + ".looked").write_text("")
    supervisor = subprocess.Popen(
        [sys.executable, __file__, "--supervise", log, "--", *command],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=path.open("ab"),
        start_new_session=True,
    )
    write_state(log, {"elapsed": 0, "silent": 0, "cpu": 0, "builder_cpu": 0, "tasks": []}, supervisor.pid)
    print("launched pid=%d log=%s: %s" % (supervisor.pid, log, " ".join(command)), flush=True)


def compare(label, value, usual):
    if not usual:
        return "%s %s (no history)" % (label, span(value))
    return "%s %s (usual %s, 90%% within %s, longest %s, n=%d)" % (
        label,
        span(value),
        span(usual["median"]),
        span(usual["most"]),
        span(usual["longest"]),
        usual["n"],
    )


def overrun(task):
    return max(
        ((value - POLL_SECONDS) / max(usual["most"], 1)
         for value, usual in ((task["elapsed"], task["usual"]), (task["silent"], task["usual_silence"]))
         if usual),
        default=0,
    )


def evidence(state):
    tasks = state["tasks"]
    builds = [task for task in tasks if task["kind"] == "build"]
    builds.sort(key=lambda task: (overrun(task), task["elapsed"]), reverse=True)
    for task in [task for task in tasks if task["kind"] != "build"] + builds[:SHOWN_BUILDS]:
        yield "  %s %s%s: %s, %s" % (
            task["kind"],
            task["name"],
            " on " + task["where"] if task["where"] != "local" else "",
            compare("elapsed", task["elapsed"], task["usual"]),
            compare("silent", task["silent"], task["usual_silence"]),
        )
    if len(builds) > SHOWN_BUILDS:
        yield "  and %d more builds" % (len(builds) - SHOWN_BUILDS)


def newly_overrun(log, state):
    marks = Path(log + ".looked")
    looked = json.loads(marks.read_text() or "{}") if marks.exists() else {}
    fresh = []
    for task in state["tasks"]:
        name = task["kind"] + " " + task["name"]
        ratio = overrun(task)
        if ratio > 1 and ratio >= 2 * looked.get(name, 0):
            looked[name] = ratio
            fresh.append(name)
    marks.write_text(json.dumps(looked))
    return fresh


def note_stage(log, stage):
    marks = Path(log + ".stages")
    last = marks.read_text().splitlines()[-1].split()[1] if marks.exists() and marks.read_text().strip() else None
    if last != stage:
        with marks.open("a") as out:
            out.write("%d %s\n" % (time.time(), stage))


def stage_summary(log):
    marks = Path(log + ".stages")
    if not marks.exists():
        return ""
    rows = [line.split() for line in marks.read_text().splitlines() if line.strip()]
    parts = []
    for index, (at, stage) in enumerate(rows):
        end = int(rows[index + 1][0]) if index + 1 < len(rows) else int(time.time())
        parts.append("%s %dm%02ds" % (stage, (end - int(at)) // 60, (end - int(at)) % 60))
    return " ".join(parts)


def main():
    argv = sys.argv[1:]
    command = []
    if "--" in argv:
        split = argv.index("--")
        argv, command = argv[:split], argv[split + 1 :]
    parser = argparse.ArgumentParser(
        prog="nix-watch",
        usage="nix-watch [--interval SECONDS] [--ticks N] LOG [-- COMMAND ...]",
        description="One status line per minute for a nix log. With a COMMAND, start it detached into LOG first; with --ticks, return after N lines (exit 3) while it runs.",
    )
    parser.add_argument("log")
    parser.add_argument("--interval", type=float, default=60.0, help="seconds between lines")
    parser.add_argument("--ticks", type=int, default=0, help="return after this many lines with exit 3 while the job runs")
    parser.add_argument("--supervise", action="store_true", help=argparse.SUPPRESS)
    options = parser.parse_args(argv)
    if options.supervise:
        supervise(options.log, command)
        return 0
    if command:
        launch(options.log, command)
        Path(options.log + ".stages").write_text("")
    previous_bytes = 0
    ticks = 0
    while True:
        if options.ticks and ticks >= options.ticks:
            print("RUNNING log=%s" % options.log, flush=True)
            return 3
        data, signals, tail = sample(options.log)
        note_stage(options.log, signals["stage"])
        delta = signals["bytes"] - previous_bytes
        exits = EXIT.findall(data)
        if exits:
            verdicts = VERDICT.findall(data)
            print(describe(signals, delta, tail, None), flush=True)
            if verdicts:
                print("verdict: " + VERDICT.search(data).group(0).decode(errors="replace"), flush=True)
            print("stages: %s" % stage_summary(options.log), flush=True)
            print("EXIT=%s log=%s" % (exits[-1].decode(), options.log), flush=True)
            return 0 if exits[-1] == b"0" else 1
        state = read_state(options.log)
        if state is None:
            if EXIT.search(Path(options.log).read_bytes() if Path(options.log).exists() else b""):
                continue
            print("DEAD: the job's supervisor is gone and wrote no EXIT=, log=%s" % options.log, flush=True)
            return 2
        print(describe(signals, delta, tail, state), flush=True)
        for line in evidence(state):
            print(line, flush=True)
        previous_bytes = signals["bytes"]
        fresh = newly_overrun(options.log, state)
        if options.ticks and fresh:
            print("LOOK: longer than 9 in 10 recorded runs: %s" % ", ".join(fresh), flush=True)
            print("RUNNING log=%s" % options.log, flush=True)
            return 3
        ticks += 1
        if options.ticks and ticks >= options.ticks:
            continue
        time.sleep(options.interval)


if __name__ == "__main__":
    sys.exit(main())

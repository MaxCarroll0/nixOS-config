# Fleet standby: elects one collator while the pi is down and hands its data back when the pi returns.

import json
import os
import select
import socket
import socketserver
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

CONFIG = json.load(open(sys.argv[1]))
SELF = CONFIG["self"]
PI = CONFIG["pi"]
STANDBYS = CONFIG["standbys"]
CACHE_PORT = CONFIG["cachePort"]
GATEWAY_PORT = CONFIG["gatewayPort"]
STATE_PATH = CONFIG["state"]
RETENTION = CONFIG["retentionSeconds"]
HANDBACK_JOBS = set(CONFIG["handbackJobs"])
TICK = 5
CHUNK = 3600
MARGIN = 60
PI_DOWN_AFTER = 3
PI_UP_AFTER = 2
STANDBY_DEAD_AFTER = 2


def log(message):
    print(message, flush=True)


def http(method, url, body=None, timeout=5):
    request = urllib.request.Request(url, data=body, method=method)
    with urllib.request.urlopen(request, timeout=timeout) as response:
        return response.read()


ROUTE = CONFIG["route"]


def write_route(urls):
    queues = [ROUTE["piQueue"] if url == ROUTE["pi"] else ROUTE["cacheQueue"] for url in urls]
    body = "".join(
        f"{name}={value}\n"
        for name, value in (
            ("remoteWrite_url", ",".join(urls)),
            ("remoteWrite_maxDiskUsagePerURL", ",".join(queues)),
            ("remoteWrite_rateLimit", ",".join(ROUTE["rateLimit"] for _ in urls)),
        )
    )
    try:
        if open(ROUTE["path"]).read() == body:
            return
    except OSError:
        pass
    tmp = ROUTE["path"] + ".tmp"
    with open(tmp, "w") as handle:
        handle.write(body)
    os.replace(tmp, ROUTE["path"])


def healthy(address, port):
    try:
        http("GET", f"http://{address}:{port}/health", timeout=2)
        return True
    except (OSError, urllib.error.URLError):
        return False


class Hysteresis:
    def __init__(self, value, rise, fall):
        self.value = value
        self.rise = rise
        self.fall = fall
        self.streak = 0

    def feed(self, ok):
        if ok == self.value:
            self.streak = 0
        else:
            self.streak += 1
            if self.streak >= (self.rise if ok else self.fall):
                self.value = ok
                self.streak = 0
        return self.value


class State:
    def __init__(self):
        try:
            saved = json.load(open(STATE_PATH))
        except (OSError, ValueError):
            saved = {}
        self.windows = [list(window) for window in saved.get("windows", [])]
        if saved.get("open"):
            self.windows.append(list(saved["open"]))
        self.open = None
        self.lock = threading.Lock()
        self.saved_at = 0.0
        self.save()

    def save(self):
        with self.lock:
            data = {"windows": self.windows, "open": self.open}
        tmp = STATE_PATH + ".tmp"
        with open(tmp, "w") as handle:
            json.dump(data, handle)
        os.replace(tmp, STATE_PATH)
        self.saved_at = time.time()

    def begin(self, since):
        with self.lock:
            self.open = [since, time.time()]
        self.save()

    def extend(self):
        with self.lock:
            self.open[1] = time.time()
        if time.time() - self.saved_at > 30:
            self.save()

    def end(self):
        with self.lock:
            self.open[1] = time.time()
            self.windows.append(self.open)
            self.open = None
        self.save()

    def pending(self):
        cutoff = time.time() - RETENTION
        with self.lock:
            self.windows = [window for window in self.windows if window[1] > cutoff]
            return [list(window) for window in self.windows]

    def delivered(self, window):
        with self.lock:
            if window in self.windows:
                self.windows.remove(window)
        self.save()


class Forwarder(socketserver.ThreadingTCPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, port, target):
        self.target = target
        super().__init__(("127.0.0.1", port), Pipe)


class Pipe(socketserver.BaseRequestHandler):
    def handle(self):
        try:
            upstream = socket.create_connection(self.server.target(), timeout=5)
        except OSError:
            return
        upstream.settimeout(None)
        sockets = [self.request, upstream]
        try:
            while True:
                readable, _, _ = select.select(sockets, [], [], 60)
                if not readable:
                    return
                for source in readable:
                    data = source.recv(65536)
                    if not data:
                        return
                    (upstream if source is self.request else self.request).sendall(data)
        except OSError:
            return
        finally:
            upstream.close()


def export_window(start, end):
    query = urllib.parse.urlencode(
        {"match[]": '{__name__=~".+"}', "start": int(start), "end": int(end)}
    )
    return http("GET", f"http://127.0.0.1:{CACHE_PORT}/api/v1/export/native?{query}", timeout=120)


def deliver(state):
    for window in state.pending():
        start, end = window[0] - MARGIN, window[1] + MARGIN
        cursor = start
        while cursor < end:
            stop = min(cursor + CHUNK, end)
            payload = export_window(cursor, stop)
            if payload:
                http("POST", f"http://{PI['address']}:{PI['port']}/api/v1/import/native", payload, timeout=120)
            cursor = stop
        markers = (
            f'fleet_backfill_from_seconds{{standby="{SELF}"}} {int(start)}\n'
            f'fleet_backfill_completed_seconds{{standby="{SELF}"}} {int(time.time())}\n'
        )
        http("POST", f"http://{PI['address']}:{PI['port']}/api/v1/import/prometheus", markers.encode())
        state.delivered(window)
        log(f"delivered {int(start)}..{int(end)} to the pi")


def groups(address):
    body = http("GET", f"http://{address}:{GATEWAY_PORT}/api/v1/metrics")
    return json.loads(body)["data"]


def push_time(group):
    try:
        return float(group["push_time_seconds"]["metrics"][0]["value"])
    except (KeyError, IndexError, ValueError):
        return 0.0


def group_path(labels):
    path = "/metrics/job/" + urllib.parse.quote(labels["job"], safe="")
    for key, value in sorted(labels.items()):
        if key != "job":
            path += f"/{urllib.parse.quote(key, safe='')}/{urllib.parse.quote(value, safe='')}"
    return path


def exposition(group):
    grouping = set(group["labels"])
    lines = []
    for name, family in group.items():
        if not isinstance(family, dict) or "metrics" not in family:
            continue
        if name in ("push_time_seconds", "push_failure_time_seconds"):
            continue
        kind = family.get("type", "UNTYPED").lower()
        if kind not in ("gauge", "counter", "untyped"):
            continue
        lines.append(f"# TYPE {name} {kind}")
        for metric in family["metrics"]:
            labels = ",".join(
                f"{key}={json.dumps(value, ensure_ascii=False)}"
                for key, value in sorted(metric.get("labels", {}).items())
                if key not in grouping
            )
            lines.append(f"{name}{{{labels}}} {metric['value']}")
    return ("\n".join(lines) + "\n").encode()


def hand_back_gateway():
    local = groups("127.0.0.1")
    if not local:
        return
    remote = {group_path(group["labels"]): push_time(group) for group in groups(PI["address"])}
    for group in local:
        path = group_path(group["labels"])
        if group["labels"].get("job") in HANDBACK_JOBS and push_time(group) > remote.get(path, 0.0):
            http("PUT", f"http://{PI['address']}:{GATEWAY_PORT}{path}", exposition(group))
            log(f"handed {path} back to the pi")
        http("DELETE", f"http://127.0.0.1:{GATEWAY_PORT}{path}")


class Collator:
    def __init__(self):
        self.child = None

    def run(self, acting):
        if acting and (self.child is None or self.child.poll() is not None):
            self.child = subprocess.Popen(CONFIG["vmalert"])
            log("collating: vmalert started")
        elif not acting and self.child is not None:
            self.child.terminate()
            try:
                self.child.wait(timeout=10)
            except subprocess.TimeoutExpired:
                self.child.kill()
                self.child.wait()
            self.child = None
            log("handed back: vmalert stopped")


def main():
    state = State()
    pi_up = Hysteresis(healthy(PI["address"], PI["port"]), PI_UP_AFTER, PI_DOWN_AFTER)
    alive = {
        standby["name"]: Hysteresis(True, 1, STANDBY_DEAD_AFTER) for standby in STANDBYS
    }
    address = {standby["name"]: standby["address"] for standby in STANDBYS}
    url = {standby["name"]: standby["url"] for standby in STANDBYS}
    route = None
    pi_seen = time.time() if pi_up.value else None
    current = {"target": (PI["address"], GATEWAY_PORT)}
    forwarder = Forwarder(CONFIG["forwardPort"], lambda: current["target"])
    threading.Thread(target=forwarder.serve_forever, daemon=True).start()
    collator = Collator()
    delivering = threading.Lock()
    acting = False
    leader = None

    def hand_back():
        if not delivering.acquire(blocking=False):
            return
        try:
            deliver(state)
            hand_back_gateway()
        except (OSError, urllib.error.URLError, ValueError, KeyError) as error:
            log(f"hand back deferred: {error}")
        finally:
            delivering.release()

    while True:
        pi_ok = healthy(PI["address"], PI["port"])
        if pi_ok:
            pi_seen = time.time()
        up = pi_up.feed(pi_ok)
        if not up:
            for standby in STANDBYS:
                ok = healthy(standby["address"], CACHE_PORT)
                if route == [ROUTE["pi"]]:
                    alive[standby["name"]] = Hysteresis(ok, 1, STANDBY_DEAD_AFTER)
                alive[standby["name"]].feed(ok)
        elected = next((name for name in address if alive[name].value), None)
        if elected != leader:
            log(f"collator: {elected}")
            leader = elected
        now_acting = not up and elected == SELF
        if now_acting and not acting:
            state.begin(max(pi_seen or 0, time.time() - 2 * MARGIN))
        elif acting and not now_acting:
            state.end()
        elif now_acting:
            state.extend()
        acting = now_acting
        collator.run(acting)
        current["target"] = (
            (PI["address"], GATEWAY_PORT)
            if up or elected is None
            else (address[elected], GATEWAY_PORT)
        )
        wanted = (
            [ROUTE["pi"]]
            if up
            else [ROUTE["pi"]] + ([url[elected]] if elected else list(url.values()))
        )
        if wanted != route:
            write_route(wanted)
            log(f"writing to: {', '.join(wanted)}")
            route = wanted
        if up and not acting:
            threading.Thread(target=hand_back, daemon=True).start()
        time.sleep(TICK)


main()

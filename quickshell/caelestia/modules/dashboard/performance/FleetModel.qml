import QtQuick
import qs.services

Item {
    id: root

    property string piLive: "http://pi:9090"
    readonly property var standbys: fleetFacts.standbys
    readonly property var sources: [piLive].concat(standbys.map(standby => standby.url))
    property var reach: ({})
    property var probeMisses: ({})
    property var slowUntil: ({})
    readonly property real slowPenalty: 60
    readonly property int probeTolerance: 2
    readonly property bool piUp: reach[piLive] !== false
    readonly property string live: sources.find(url => reach[url] !== false) ?? piLive
    readonly property var liveStandby: standbys.find(standby => standby.url === live) ?? null
    readonly property string liveLabel: liveStandby ? liveStandby.name : "pi"
    readonly property int requestTimeout: 3000
    property var inflight: []
    property string history: "http://pi/fleet-history"
    readonly property string gateway: liveStandby ? liveStandby.gateway : "http://pi:9093"
    property real backfilledAt: 0
    property var sleep: ({})
    property var sleepRaw: ({})
    readonly property var parity: {
        const hosts = {};
        for (const key of ["paritySynced", "parityRemoved", "parityUpdated", "parityRunning"])
            for (const sample of sleepRaw[key]?.value ?? [])
                (hosts[sample.metric.instance] = hosts[sample.metric.instance] ?? {})[key.slice(6).toLowerCase()] = parseFloat(sample.value[1]);
        return hosts;
    }
    readonly property var parityApprovals: Object.keys(parity).filter(name => parityPending(name))
    readonly property real heavyCores: 0.5
    readonly property real wakeWindow: 300
    readonly property real sleepGrace: 90
    readonly property var wakes: fleetFacts.wakes
    readonly property var forces: fleetFacts.forces
    readonly property var guests: fleetFacts.guests
    readonly property var sleepVerbs: fleetFacts.sleepVerbs
    readonly property var parityHosts: fleetFacts.parityHosts
    property string repo: "https://github.com/MaxCarroll0/nixOS-config"
    readonly property real liveRetention: 7 * 86400 - 3600
    readonly property var hosts: ["pi", "laptop", "desktopnew"]
    readonly property var wakers: Object.keys(fleetFacts.wakes).filter(name => fleetFacts.wakes[name].some(host => root.hosts.includes(host)))

    FleetFacts {
        id: fleetFacts
    }
    readonly property var tunnelOwners: ({
            "desktopnew/proton-mc": "mc-server"
        })
    readonly property var colours: ({
            direct: "#199e70",
            relayed: "#9085e9",
            offline: "#e66767",
            cpu: Colours.light ? "#2a78d6" : "#3987e5",
            io: "#d55181",
            memory: "#c98500"
        })
    readonly property var countries: ({
            UK: "#3d6fe0",
            NL: "#ec7a22",
            DE: "#e0b62a",
            CH: "#e04848",
            SE: "#1fa3d9",
            US: "#8b5fd6",
            FR: "#4f7fd1",
            JP: "#d64f8a"
        })

    property var range: [Date.now() / 1000 - 86400, Date.now() / 1000]
    property var anchor: null
    property var preview: null
    property real smoothing: 600
    readonly property real currentWindow: 10
    property bool active: true

    readonly property real now: clock.now
    readonly property real committed: anchor === null ? now : anchor
    readonly property real at: preview === null ? committed : preview
    readonly property bool following: anchor === null && preview === null
    property var current: ({
            live: false,
            cores: ({}),
            edges: ({}),
            psi: ({}),
            load: ({}),
            tunnels: ({}),
            builds: []
        })
    property var graphs: ({
            from: 0,
            step: 1,
            edges: ({}),
            psi: ({}),
            tunnels: ({})
        })

    property var rows: []
    property var scrub: ({
            from: 0,
            step: 1,
            tx: [],
            rx: []
        })
    property var slice: ({
            nodes: [],
            edges: [],
            builds: [],
            pressure: ({}),
            psi: ({}),
            tunnels: [],
            deploys: ({})
        })
    property bool reachable: true
    property string error: ""
    property int pending: 0

    QtObject {
        id: clock

        property real now: Date.now() / 1000
    }

    property bool ticking: false

    property bool settled: true
    property var arrivals: []
    property real updatedAt: 0
    readonly property bool stale: updatedAt < now - 30
    readonly property real drainBudget: 6
    readonly property int raceGrace: 300

    Component.onCompleted: {
        const saved = FleetSnapshot.model;
        if (!saved)
            return;
        const age = Date.now() / 1000 - saved.at;
        const down = {};
        for (const url of Object.keys(saved.reach).filter(url => saved.reach[url] === false))
            down[url] = false;
        reach = down;
        probeMisses = saved.probeMisses;
        slowUntil = saved.slowUntil;
        backfilledAt = saved.backfilledAt;
        sleepRaw = saved.sleepRaw;
        sleep = saved.sleep;
        current = saved.current;
        graphs = saved.graphs;
        rows = saved.rows;
        rowsFetchedAt = rowsLoadedAt = saved.rowsLoadedAt;
        updatedAt = saved.updatedAt;
        scrub = saved.scrub;
        slice = saved.slice;
        ticking = true;
        range = [saved.range[0] + age, saved.range[1] + age];
        ticking = false;
    }
    Component.onDestruction: FleetSnapshot.model = following && range[1] >= now - 30 ? {
        at: Date.now() / 1000,
        reach: reach,
        probeMisses: probeMisses,
        slowUntil: slowUntil,
        backfilledAt: backfilledAt,
        sleepRaw: sleepRaw,
        sleep: sleep,
        current: current,
        graphs: graphs,
        rows: rows,
        rowsLoadedAt: rowsLoadedAt,
        updatedAt: updatedAt,
        scrub: scrub,
        slice: slice,
        range: range
    } : null

    function enqueue(handle: var): void {
        root.arrivals.push(handle);
        if (root.settled)
            drain.start();
    }

    onSettledChanged: if (settled)
        drain.start()

    Timer {
        id: drain

        interval: 1
        onTriggered: {
            const started = Date.now();
            while (root.arrivals.length && Date.now() - started < root.drainBudget)
                root.arrivals.shift()();
            if (root.arrivals.length)
                drain.restart();
        }
    }

    Timer {
        interval: root.raceGrace
        running: root.active
        onTriggered: {
            if (!root.sources.some(url => root.reach[url] === true))
                return;
            for (const url of root.sources.filter(url => root.reach[url] === undefined)) {
                root.probeMisses[url] = root.probeTolerance;
                root.judge(url);
            }
        }
    }

    function track(xhr: var): void {
        root.inflight = root.inflight.concat([{
                xhr: xhr,
                started: Date.now()
            }]);
    }

    Timer {
        interval: 500
        repeat: true
        running: root.inflight.length > 0
        onTriggered: {
            const now = Date.now();
            const keep = [];
            for (const entry of root.inflight) {
                if (entry.xhr.readyState === XMLHttpRequest.DONE)
                    continue;
                if (now - entry.started > root.requestTimeout)
                    entry.xhr.abort();
                else
                    keep.push(entry);
            }
            root.inflight = keep;
        }
    }

    Timer {
        interval: root.piUp ? 15000 : 5000
        repeat: true
        running: root.active
        triggeredOnStart: true
        onTriggered: {
            for (const url of root.sources)
                root.probe(url);
            root.checkBackfill();
        }
    }

    Timer {
        interval: 10000
        repeat: true
        running: root.active
        triggeredOnStart: true
        onTriggered: root.fetchSleep()
    }

    function getJson(url: string, done: var): void {
        const xhr = new XMLHttpRequest();
        xhr.onreadystatechange = () => {
            if (xhr.readyState !== XMLHttpRequest.DONE || !root)
                return;
            root.enqueue(() => {
                let body = null;
                try {
                    body = xhr.status === 200 ? JSON.parse(xhr.responseText) : null;
                } catch (e) {}
                done(body);
            });
        };
        xhr.open("GET", url);
        xhr.send();
        root.track(xhr);
    }

    function query(base: string, expr: string, done: var): void {
        root.getJson(`${base}/api/v1/query?query=${encodeURIComponent(expr)}`, body => done(body?.data?.result ?? null));
    }

    function checkBackfill(): void {
        if (!root.piUp)
            return;
        root.query(root.piLive, "max(last_over_time(fleet_backfill_completed_seconds[1d]))", result => {
            if (!result)
                return;
            const at = result.length ? parseFloat(result[0].value[1]) : 0;
            if (at === root.backfilledAt)
                return;
            root.backfilledAt = at;
            root.rowsFetchedAt = 0;
            rowsDebounce.restart();
            sliceDebounce.restart();
        });
    }

    function fetchSleep(): void {
        const awake = "and on(instance) (host:up > 0 or max by (instance) (up) > 0)";
        const jobs = {
            since: done => root.query(root.live, `autosuspend_idle_since_seconds ${awake}`, done),
            idle: done => root.query(root.live, `autosuspend_idle_time_seconds ${awake}`, done),
            held: done => root.query(root.live, `autosuspend_held ${awake}`, done),
            awakeSince: done => root.query(root.live, `node_awake_since_seconds ${awake}`, done),
            wakeSource: done => root.query(root.live, `last_over_time(node_wake_source_info[10m]) ${awake}`, done),
            paritySynced: done => root.query(root.live, "last_over_time(nas_parity_synced_seconds[6d])", done),
            parityRemoved: done => root.query(root.live, "last_over_time(nas_parity_pending_removed[6d])", done),
            parityUpdated: done => root.query(root.live, "last_over_time(nas_parity_pending_updated[6d])", done),
            parityRunning: done => root.query(root.live, `nas_parity_running_since_seconds ${awake}`, done),
            wakeRequest: done => root.query(root.live, "last_over_time(fleet_wake_request_seconds[1d])", done),
            heavy: done => root.query(root.live, `topk by (instance) (1, sum by (instance, unit) (rate(node_unit_cpu_seconds_total{unit!="user.slice"}[2m]))) > ${root.heavyCores} ${awake}`, done)
        };
        for (const guest in root.guests)
            jobs[guest] = done => root.getJson(`http://${root.guests[guest]}:7782/`, done);
        const results = {};
        let left = Object.keys(jobs).length;
        for (const key in jobs)
            jobs[key](result => {
                results[key] = result;
                if (--left === 0)
                    root.settleSleep(results);
            });
    }

    function settleSleep(results: var): void {
        const kept = {};
        for (const key in results) {
            const last = root.sleepRaw[key];
            if (results[key] !== null)
                kept[key] = {
                    value: results[key],
                    at: root.now
                };
            else if (last && root.now - last.at < root.sleepGrace)
                kept[key] = last;
        }
        root.sleepRaw = kept;
        const values = {};
        for (const key in kept)
            values[key] = kept[key].value;
        root.sleep = root.shapeSleep(values);
    }

    function shapeSleep(results: var): var {
        const sleep = {};
        const entry = name => sleep[name] = sleep[name] ?? {
            at: 0,
            held: []
        };
        const idle = {};
        for (const sample of results.idle ?? [])
            idle[sample.metric.instance] = parseFloat(sample.value[1]);
        for (const sample of results.since ?? []) {
            const name = sample.metric.instance;
            const since = parseFloat(sample.value[1]);
            entry(name).at = since > 0 ? since + (idle[name] ?? 0) : 0;
        }
        for (const sample of results.held ?? [])
            entry(sample.metric.instance).held.push(sample.metric.detail || sample.metric.check);
        for (const guest in root.guests) {
            const status = results[guest];
            if (!status)
                continue;
            entry(guest).state = status.state;
            if (status.state !== "running")
                continue;
            entry(guest).at = status.shutsDownAt ?? 0;
            if (status.logins > 0)
                entry(guest).held.push(`${status.logins} players`);
            if (status.locks > 0)
                entry(guest).held.push("locked");
        }
        for (const sample of results.awakeSince ?? [])
            entry(sample.metric.instance).since = parseFloat(sample.value[1]);
        for (const sample of results.wakeSource ?? [])
            entry(sample.metric.instance).source = [sample.metric.source, sample.metric.irq].filter(part => part).join(", ");
        for (const sample of results.wakeRequest ?? []) {
            const request = {
                by: sample.metric.by,
                reason: sample.metric.reason,
                at: parseFloat(sample.value[1])
            };
            const target = entry(sample.metric.instance);
            if (!target.request || request.at > target.request.at)
                target.request = request;
        }
        for (const sample of results.heavy ?? [])
            entry(sample.metric.instance).heavy = {
                unit: sample.metric.unit,
                cores: parseFloat(sample.value[1])
            };
        return sleep;
    }

    function requestText(reason: string): string {
        return /^\S*\bbash -c source \S*\/\.claude\/shell-snapshots/.test(reason) ? "Claude shell command" : reason;
    }

    function heldText(held: var): string {
        return Array.from(new Set(held.map(detail => detail.replace(/^Load [\d.]+ > threshold ([\d.]+)$/, "load over $1")))).join(", ");
    }

    function wokeText(name: string): string {
        const entry = root.sleep[name];
        if (!entry?.since)
            return "";
        const request = entry.request;
        if (request && request.at > entry.since - root.wakeWindow && request.at < entry.since + 30)
            return `woken ${root.stamp(entry.since)} by ${request.by}: ${root.requestText(request.reason)}`;
        return entry.source ? `woke ${root.stamp(entry.since)}: ${entry.source}` : "";
    }

    function heavyText(name: string): string {
        const heavy = root.sleep[name]?.heavy;
        if (!heavy || root.current.builds.some(build => build.origin === name || build.builder === name))
            return "";
        return `unlogged cpu: ${heavy.unit.replace(/\.(service|scope)$/, "")} ${heavy.cores.toFixed(1)} cores`;
    }

    function parityPending(name: string): bool {
        const entry = root.parity[name];
        return (entry?.removed ?? 0) + (entry?.updated ?? 0) > 0;
    }

    function parityLine(name: string): string {
        const entry = root.parity[name];
        if (!entry)
            return "sync time unknown";
        const state = entry.running > 0 ? "syncing, last " : root.parityPending(name) ? "sync needs approval, last " : "synced ";
        return state + (entry.synced > 0 ? root.ago(entry.synced) : "never");
    }

    function parityText(name: string): string {
        const entry = root.parity[name];
        if (!entry)
            return "last sync unknown";
        const last = entry.synced > 0 ? `last synced ${root.stamp(entry.synced)}` : "never synced";
        return entry.running > 0 ? `syncing since ${root.stamp(entry.running)}, ${last}` : last;
    }

    function sleepText(name: string): string {
        const entry = root.sleep[name];
        if (!entry)
            return "";
        if (entry.state && entry.state !== "running")
            return entry.state === "paused" ? "paused" : "";
        if (entry.at > 0) {
            const left = entry.at - root.now;
            return left > 60 ? `sleeps ${root.stamp(entry.at)} (in ${Math.ceil(left / 60)}m)` : "sleeping soon";
        }
        return entry.held.length ? `awake: ${root.heldText(entry.held)}` : "awake";
    }

    function wakeState(name: string, up: bool): string {
        const entry = root.sleep[name];
        if (!up)
            return "asleep";
        if (!entry)
            return "awake";
        if (entry.state && entry.state !== "running")
            return entry.state === "paused" ? "paused" : "awake";
        if (entry.at > 0)
            return entry.at - root.now > 60 ? `sleeps ${root.stamp(entry.at)}` : "sleeping soon";
        return "awake";
    }

    function judge(url: string): void {
        const before = root.live;
        const healthy = (root.probeMisses[url] ?? 0) < root.probeTolerance;
        const prompt = Date.now() / 1000 >= (root.slowUntil[url] ?? 0);
        root.reach = Object.assign({}, root.reach, {
            [url]: healthy && prompt
        });
        if (root.live !== before) {
            root.rowsFetchedAt = 0;
            rowsDebounce.restart();
            sliceDebounce.restart();
        }
    }

    function probe(url: string): void {
        const xhr = new XMLHttpRequest();
        xhr.onreadystatechange = () => {
            if (xhr.readyState !== XMLHttpRequest.DONE || !root)
                return;
            root.probeMisses[url] = xhr.status === 200 ? 0 : (root.probeMisses[url] ?? 0) + 1;
            root.judge(url);
        };
        xhr.open("GET", `${url}/health`);
        xhr.send();
        root.track(xhr);
    }
    property real rowsFetchedAt: 0
    property real rowsLoadedAt: 0

    Timer {
        interval: 5000
        repeat: true
        running: root.active
        triggeredOnStart: true
        onTriggered: {
            const previous = clock.now;
            clock.now = Date.now() / 1000;
            if (root.following)
                root.fetchSlice();
            const [from, to] = root.range;
            if (to >= previous - 30) {
                root.ticking = true;
                root.range = [from + clock.now - previous, clock.now];
                root.ticking = false;
            }
            if (!root.rows.length || clock.now - root.rowsFetchedAt >= Math.max(60, (to - from) / 288))
                root.fetchRows();
        }
    }

    Timer {
        interval: root.current.builds.length ? 1000 : 2000
        repeat: true
        running: root.active && root.following
        triggeredOnStart: true
        onTriggered: root.fetchCurrent()
    }

    Timer {
        interval: root.current.builds.length ? 250 : 1000
        repeat: true
        running: root.active && root.following
        triggeredOnStart: true
        onTriggered: root.fetchBuilds()
    }

    Timer {
        id: sliceDebounce

        interval: 60
        onTriggered: {
            root.fetchSlice();
            root.fetchCurrent();
        }
    }

    Timer {
        id: rowsDebounce

        interval: 200
        onTriggered: root.fetchRows()
    }

    onAnchorChanged: {
        const [from, to] = range;
        const span = to - from;
        const target = anchor ?? now;
        if (target - smoothing < from || target > to) {
            const end = Math.min(now, target + span / 2);
            range = [end - span, end];
        }
        sliceDebounce.restart();
    }
    onPreviewChanged: {
        root.previewFromScrub();
        sliceDebounce.restart();
    }
    onSmoothingChanged: sliceDebounce.restart()
    onRangeChanged: if (!ticking) {
        rowsLoadedAt = 0;
        rowsDebounce.restart();
    }

    function archived(from: real): bool {
        return from < root.now - root.liveRetention;
    }

    function series(name: string, archive: bool): string {
        const archiveName = {
            "ts:peer_online": "ts:peer_online:1h",
            "ts:peer_direct": "ts:peer_direct:1h",
            "ts:peer_rx_bytes": "ts:peer_rx_bytes:1h",
            "ts:peer_tx_bytes": "ts:peer_tx_bytes:1h",
            "host:up": "host:up:1h",
            "load:pressure_ratio": "load:pressure_ratio:1h",
            "psi:cpu_waiting": "psi:cpu_waiting:1h",
            "psi:io_stalled": "psi:io_stalled:1h",
            "psi:memory_stalled": "psi:memory_stalled:1h",
            "nix_derivation_builds_total": "nix:builds_total:1h_max",
            "fleet_system_info": "fleet:system_info:1h_max",
            "fleet_system_activated_seconds": "fleet:activated_seconds:1h_max",
            "fleet_deploy_seconds": "fleet:deploy_seconds:1h_max"
        };
        return archive ? archiveName[name] : name;
    }

    function duration(seconds: real): string {
        return `${Math.max(1, Math.round(seconds))}s`;
    }

    function peerRate(direction: string, window: string): string {
        const guestWindow = root.duration(Math.max(parseFloat(window), 45));
        return `rate(tailscale_peer_${direction}_bytes_total[${window}]) or sum without (guest) (label_replace(rate(tailscale_guest_peer_${direction}_bytes_total[${guestWindow}]), "instance", "$1", "guest", "(.+)"))`;
    }

    function request(base: string, path: string, params: var, done: var): void {
        const query = Object.keys(params).map(key => `${key}=${encodeURIComponent(params[key])}`).join("&");
        const xhr = new XMLHttpRequest();
        root.pending++;
        xhr.onreadystatechange = () => {
            if (xhr.readyState !== XMLHttpRequest.DONE || !root)
                return;
            root.pending--;
            if (base !== root.live && base !== root.history) {
                done([], true);
                return;
            }
            if (xhr.status === 0 && base === root.live && root.sources.includes(base)) {
                root.slowUntil[base] = Date.now() / 1000 + root.slowPenalty;
                root.judge(base);
            }
            if (xhr.status !== 200) {
                root.reachable = false;
                root.error = xhr.status ? `${xhr.status} ${path}` : base === root.history ? "history unavailable while pi is asleep" : `${base} unreachable`;
                done([], true);
                return;
            }
            root.reachable = true;
            root.error = "";
            root.enqueue(() => {
                try {
                    done(JSON.parse(xhr.responseText).data.result);
                } catch (e) {
                    done([], true);
                }
            });
        };
        xhr.open("GET", `${base}/api/v1/${path}?${query}`);
        xhr.send();
        root.track(xhr);
    }

    function instant(archive: bool, expr: string, at: real, done: var): void {
        request(archive ? root.history : root.live, "query", {
            query: expr,
            time: at.toFixed(3)
        }, done);
    }

    function ranged(archive: bool, expr: string, from: real, to: real, step: real, done: var): void {
        request(archive ? root.history : root.live, "query_range", {
            query: expr,
            start: from.toFixed(3),
            end: to.toFixed(3),
            step: root.duration(step)
        }, done);
    }

    function gather(jobs: var, finish: var): void {
        const results = {};
        let left = Object.keys(jobs).length;
        let complete = true;
        for (const key in jobs)
            jobs[key]((result, failed) => {
                results[key] = result;
                complete = complete && !failed;
                if (--left === 0 && complete)
                    finish(results);
            });
    }

    property int rowsGeneration: 0

    function fetchRows(): void {
        const [start, to] = root.range;
        const archive = root.archived(start);
        const step = Math.max(archive ? 3600 : 1, Math.round((to - start) / 288));
        const from = Math.floor(start / step) * step;
        const window = root.duration(2 * step);
        const s = name => root.series(name, archive);
        const generation = ++root.rowsGeneration;
        root.rowsFetchedAt = root.now;
        const span = (expr, done) => root.ranged(archive, expr, from, to, step, done);
        root.gather({
            up: done => span(`avg_over_time(${s("host:up")}[${window}])`, done),
            online: done => span(`max by (peer, peer_os) (avg_over_time(${s("ts:peer_online")}[${window}]))`, done),
            direct: done => span(`max by (peer) (avg_over_time(${s("ts:peer_direct")}[${window}]))`, done),
            traffic: done => span(`sum by (peer) (avg_over_time(${s("ts:peer_rx_bytes")}[${window}]) + avg_over_time(${s("ts:peer_tx_bytes")}[${window}]))`, done),
            tx: done => span(`avg_over_time(${s("ts:peer_tx_bytes")}[${window}])`, done),
            rx: done => span(`avg_over_time(${s("ts:peer_rx_bytes")}[${window}])`, done)
        }, results => {
            if (generation !== root.rowsGeneration)
                return;
            root.rows = root.shapeRows(results, from, to, step);
            root.rowsLoadedAt = root.rowsFetchedAt;
            root.scrub = {
                from: from,
                step: step,
                tx: results.tx,
                rx: results.rx
            };
        });
    }

    function valuesOf(result: var, from: real, step: real, count: int): var {
        const out = new Array(count).fill(NaN);
        const samples = result.values ?? [];
        const total = samples.length;
        for (let i = 0; i < total; i++) {
            const sample = samples[i];
            const index = Math.round((sample[0] - from) / step);
            if (index >= 0 && index < count)
                out[index] = +sample[1];
        }
        return out;
    }

    function canonical(name: string): string {
        if (/@github-/.test(name ?? ""))
            return "github runners";
        return /^(.+) \.\d+$/.exec(name ?? "")?.[1] ?? name;
    }

    function deviceOf(name: string): string {
        return / (\.\d+)$/.exec(name ?? "")?.[1] ?? "";
    }

    function merge(into: var, values: var, combine: var): var {
        const count = into.length;
        const out = new Array(count);
        for (let i = 0; i < count; i++) {
            const a = into[i];
            const b = values[i];
            out[i] = a !== a ? b : b !== b ? a : combine(a, b);
        }
        return out;
    }

    function shapeRows(results: var, from: real, to: real, step: real): var {
        const count = Math.floor((to - from) / step) + 1;
        const byName = {};
        const row = (raw, os) => {
            const name = root.canonical(raw);
            if (!byName[name])
                byName[name] = {
                    name: name,
                    os: os,
                    host: root.hosts.includes(name),
                    online: new Array(count).fill(NaN),
                    direct: new Array(count).fill(NaN),
                    traffic: new Array(count).fill(NaN)
                };
            return byName[name];
        };
        for (const result of results.up.filter(result => root.hosts.includes(result.metric.instance))) {
            const target = row(result.metric.instance, "linux");
            target.online = root.merge(target.online, root.valuesOf(result, from, step, count), Math.max);
        }
        for (const result of results.online) {
            const target = row(result.metric.peer, result.metric.peer_os ?? "");
            if (!target.host)
                target.online = root.merge(target.online, root.valuesOf(result, from, step, count), Math.max);
        }
        for (const result of results.direct) {
            const target = row(result.metric.peer, "");
            target.direct = root.merge(target.direct, root.valuesOf(result, from, step, count), Math.max);
        }
        for (const result of results.traffic) {
            const target = row(result.metric.peer, "");
            target.traffic = root.merge(target.traffic, root.valuesOf(result, from, step, count), (a, b) => a + b);
        }
        for (const name of root.hosts) {
            const online = byName[name]?.online;
            if (!online)
                continue;
            let last = online.length - 1;
            while (last >= 0 && !isFinite(online[last]))
                last--;
            for (let index = online.findIndex(isFinite); index >= 0 && index < last; index++)
                if (!isFinite(online[index]))
                    online[index] = 0;
        }
        const order = name => {
            const host = root.hosts.indexOf(name);
            return host >= 0 ? `0${host}` : `1${byName[name].os}${name}`;
        };
        const seen = name => byName[name].host || byName[name].online.some(online => online >= 0.05);
        return Object.keys(byName).filter(seen).sort((a, b) => order(a).localeCompare(order(b))).map(name => Object.assign(byName[name], {
                from: from,
                step: step
            }));
    }

    function edgeKey(a: string, b: string): string {
        const device = root.deviceOf(a) || root.deviceOf(b);
        return [root.canonical(a), root.canonical(b)].sort().concat(device ? [device] : []).join("\u001f");
    }

    function edgeTable(): var {
        const edges = {};
        const edge = (rawA, rawB) => {
            const key = root.edgeKey(rawA, rawB);
            if (!edges[key]) {
                const [first, second, device] = key.split("\u001f");
                edges[key] = {
                    key: key,
                    a: first,
                    b: second,
                    device: device ?? "",
                    ab: 0,
                    ba: 0,
                    direct: NaN,
                    relay: ""
                };
            }
            return edges[key];
        };
        const flow = (from, to, rate) => {
            if (!isFinite(rate))
                return;
            const item = edge(from, to);
            if (item.a === root.canonical(from))
                item.ab = Math.max(item.ab, rate);
            else
                item.ba = Math.max(item.ba, rate);
        };
        return {
            edges: edges,
            edge: edge,
            flow: flow
        };
    }

    function tunnelKey(host: string, iface: string): string {
        return `${host}\u001f${iface}`;
    }

    function countryColour(country: string): color {
        if (root.countries[country])
            return root.countries[country];
        let hash = 0;
        for (const c of country)
            hash = (hash * 31 + c.charCodeAt(0)) % 360;
        return Qt.hsla(hash / 360, 0.6, 0.55, 1);
    }

    property int currentGeneration: 0

    function fetchCurrent(): void {
        const at = root.following ? Date.now() / 1000 - 1 : root.at;
        const generation = ++root.currentGeneration;
        if (root.archived(at - root.currentWindow)) {
            root.current = {
                live: false,
                cores: {},
                edges: {},
                psi: {},
                load: {},
                tunnels: {},
                builds: []
            };
            return;
        }
        const window = root.duration(root.currentWindow);
        const point = (expr, done) => root.instant(false, expr, at, done);
        root.gather({
            tx: done => point(root.peerRate("tx", window), done),
            rx: done => point(root.peerRate("rx", window), done),
            psiCpu: done => point(`rate(node_pressure_cpu_waiting_seconds_total[${window}])`, done),
            psiIo: done => point(`rate(node_pressure_io_stalled_seconds_total[${window}])`, done),
            psiMemory: done => point(`rate(node_pressure_memory_stalled_seconds_total[${window}])`, done),
            load: done => point("last_over_time(load:pressure_ratio[1m])", done),
            tunnelTx: done => point(`sum by (instance, interface) (rate(wireguard_peer_tx_bytes_total[${window}]))`, done),
            tunnelRx: done => point(`sum by (instance, interface) (rate(wireguard_peer_rx_bytes_total[${window}]))`, done),
            builds: done => root.following ? done([]) : point('fleet_build_progress and on (instance, invocation) (time() - push_time_seconds{job="fleet_build"} < 30)', done),
            busy: done => point(`sum by (instance, cpu) (rate(node_cpu_seconds_total{mode!~"idle|iowait"}[${window}]))`, done)
        }, results => {
            if (generation !== root.currentGeneration)
                return;
            const cores = {};
            const coreOf = result => {
                const list = cores[result.metric.instance] ?? (cores[result.metric.instance] = []);
                const index = Number(result.metric.cpu);
                return list[index] ?? (list[index] = {
                        busy: 0
                    });
            };
            for (const result of results.busy)
                coreOf(result).busy = Math.max(0, Math.min(1, root.value(result)));
            for (const [name, list] of Object.entries(cores))
                cores[name] = Array.from(list, core => core ?? {
                        busy: 0
                    });
            const table = root.edgeTable();
            for (const result of results.tx)
                table.flow(result.metric.instance, result.metric.peer, root.value(result));
            for (const result of results.rx)
                table.flow(result.metric.peer, result.metric.instance, root.value(result));
            const psi = {};
            const psiOf = name => psi[name] ?? (psi[name] = {
                    cpu: 0,
                    io: 0,
                    memory: 0
                });
            for (const result of results.psiCpu)
                psiOf(result.metric.instance).cpu = root.value(result);
            for (const result of results.psiIo)
                psiOf(result.metric.instance).io = root.value(result);
            for (const result of results.psiMemory)
                psiOf(result.metric.instance).memory = root.value(result);
            const load = {};
            for (const result of results.load)
                load[result.metric.instance] = root.value(result);
            const tunnels = {};
            const tunnelOf = result => {
                const key = root.tunnelKey(result.metric.instance, result.metric.interface);
                return tunnels[key] ?? (tunnels[key] = {
                        tx: 0,
                        rx: 0
                    });
            };
            for (const result of results.tunnelTx)
                tunnelOf(result).tx = root.value(result);
            for (const result of results.tunnelRx)
                tunnelOf(result).rx = root.value(result);
            const builds = root.following ? root.current.builds : results.builds.map(result => root.buildOf(result.metric, root.value(result)));
            root.current = {
                live: true,
                at: root.following ? null : at,
                cores: cores,
                edges: table.edges,
                psi: psi,
                load: load,
                tunnels: tunnels,
                builds: builds
            };
        });
    }

    function fetchGraphs(at: real, smoothing: real, archive: bool, generation: int): void {
        const step = archive ? 3600 : Math.max(2, Math.round(smoothing / 120));
        const from = Math.floor((at - smoothing) / step) * step;
        const count = Math.floor((at - from) / step) + 1;
        const window = root.duration(Math.max(root.currentWindow, 2 * step));
        const raw = (counter, recorded) => archive ? root.series(recorded, true) : `rate(${counter}[${window}])`;
        const span = (expr, done) => root.ranged(archive, expr, from, at, step, done);
        root.gather({
            tx: done => span(archive ? root.series("ts:peer_tx_bytes", true) : root.peerRate("tx", window), done),
            rx: done => span(archive ? root.series("ts:peer_rx_bytes", true) : root.peerRate("rx", window), done),
            psiCpu: done => span(raw("node_pressure_cpu_waiting_seconds_total", "psi:cpu_waiting"), done),
            psiIo: done => span(raw("node_pressure_io_stalled_seconds_total", "psi:io_stalled"), done),
            psiMemory: done => span(raw("node_pressure_memory_stalled_seconds_total", "psi:memory_stalled"), done),
            tunnelTx: done => archive ? done([]) : span(`sum by (instance, interface) (rate(wireguard_peer_tx_bytes_total[${window}]))`, done),
            tunnelRx: done => archive ? done([]) : span(`sum by (instance, interface) (rate(wireguard_peer_rx_bytes_total[${window}]))`, done)
        }, results => {
            if (generation !== root.sliceGeneration)
                return;
            const values = result => root.valuesOf(result, from, step, count);
            const edges = {};
            const edgeFlow = (rawFrom, rawTo, series) => {
                const key = root.edgeKey(rawFrom, rawTo);
                const item = edges[key] ?? (edges[key] = {
                        ab: new Array(count).fill(NaN),
                        ba: new Array(count).fill(NaN)
                    });
                const side = key.split("\u001f")[0] === root.canonical(rawFrom) ? "ab" : "ba";
                item[side] = root.merge(item[side], series, Math.max);
            };
            for (const result of results.tx)
                edgeFlow(result.metric.instance, result.metric.peer, values(result));
            for (const result of results.rx)
                edgeFlow(result.metric.peer, result.metric.instance, values(result));
            const psi = {};
            for (const [key, list] of [["cpu", results.psiCpu], ["io", results.psiIo], ["memory", results.psiMemory]])
                for (const result of list)
                    (psi[result.metric.instance] = psi[result.metric.instance] ?? {})[key] = values(result);
            const tunnels = {};
            for (const [key, list] of [["tx", results.tunnelTx], ["rx", results.tunnelRx]])
                for (const result of list)
                    (tunnels[root.tunnelKey(result.metric.instance, result.metric.interface)] = tunnels[root.tunnelKey(result.metric.instance, result.metric.interface)] ?? {})[key] = values(result);
            root.graphs = {
                from: from,
                step: step,
                edges: edges,
                psi: psi,
                tunnels: tunnels
            };
        });
    }

    property int sliceGeneration: 0

    function previewFromScrub(): void {
        if (root.preview === null || !root.scrub.tx.length)
            return;
        const at = Math.round((root.preview - root.scrub.from) / root.scrub.step) * root.scrub.step + root.scrub.from;
        const sample = result => parseFloat((result.values ?? []).find(([time]) => Math.abs(time - at) < root.scrub.step / 2)?.[1] ?? "NaN");
        const edges = root.slice.edges.map(item => Object.assign({}, item, {
                    ab: 0,
                    ba: 0
                }));
        const byKey = {};
        for (const item of edges)
            byKey[item.key] = item;
        const flow = (from, to, rate) => {
            const item = byKey[root.edgeKey(from, to)];
            if (!item || !isFinite(rate))
                return;
            if (item.a === root.canonical(from))
                item.ab = Math.max(item.ab, rate);
            else
                item.ba = Math.max(item.ba, rate);
        };
        for (const result of root.scrub.tx)
            flow(result.metric.instance, result.metric.peer, sample(result));
        for (const result of root.scrub.rx)
            flow(result.metric.peer, result.metric.instance, sample(result));
        root.slice = Object.assign({}, root.slice, {
            edges: edges
        });
    }

    function fetchSlice(): void {
        const at = root.at;
        const smoothing = Math.max(60, root.smoothing);
        const archive = root.archived(at - smoothing);
        const window = root.duration(archive ? Math.max(3600, smoothing) : smoothing);
        const lookback = archive ? "2h" : "5m";
        const s = name => root.series(name, archive);
        const generation = ++root.sliceGeneration;
        const point = (expr, done) => root.instant(archive, expr, at, done);
        root.gather({
            up: done => point(`avg_over_time(${s("host:up")}[${window}])`, done),
            online: done => point(`max_over_time(${s("ts:peer_online")}[${window}])`, done),
            upNow: done => point(`last_over_time(${s("host:up")}[${lookback}])`, done),
            onlineNow: done => point(`max by (peer) (last_over_time(${s("ts:peer_online")}[${lookback}]))`, done),
            direct: done => point(`avg_over_time(${s("ts:peer_direct")}[${window}])`, done),
            tx: done => point(`avg_over_time(${s("ts:peer_tx_bytes")}[${window}])`, done),
            rx: done => point(`avg_over_time(${s("ts:peer_rx_bytes")}[${window}])`, done),
            builds: done => point(`sum by (instance, builder) (increase(${s("nix_derivation_builds_total")}[${window}]))`, done),
            psiCpu: done => point(`avg_over_time(${s("psi:cpu_waiting")}[${window}])`, done),
            psiIo: done => point(`avg_over_time(${s("psi:io_stalled")}[${window}])`, done),
            psiMemory: done => point(`avg_over_time(${s("psi:memory_stalled")}[${window}])`, done),
            pressure: done => root.ranged(archive, s("load:pressure_ratio"), at - smoothing, at, Math.max(archive ? 3600 : 1, smoothing / 48), done),
            rev: done => point(`last_over_time(${s("fleet_system_info")}[${lookback}])`, done),
            activated: done => point(`last_over_time(${s("fleet_system_activated_seconds")}[${lookback}])`, done),
            deploy: done => point(`last_over_time(${s("fleet_deploy_seconds")}[${archive ? "30d" : "7d"}])`, done),
            tunnelTx: done => archive ? done([]) : point(`sum by (instance, interface) (increase(wireguard_peer_tx_bytes_total[${window}])) / ${smoothing}`, done),
            tunnelRx: done => archive ? done([]) : point(`sum by (instance, interface) (increase(wireguard_peer_rx_bytes_total[${window}])) / ${smoothing}`, done),
            tunnelInfo: done => point(`last_over_time(vpn_tunnel_info[${lookback}])`, done),
            vpnEnabled: done => point(`avg_over_time(vpn_enabled[${window}])`, done),
            shared: done => archive ? done([]) : point(`max by (peer) (max_over_time(tailscale_peer_shared[${window}]))`, done)
        }, results => {
            if (generation !== root.sliceGeneration)
                return;
            root.slice = root.shapeSlice(results, at - smoothing, at);
            root.updatedAt = Date.now() / 1000;
            root.previewFromScrub();
        });
        root.fetchGraphs(at, smoothing, archive, generation);
    }

    function buildOf(labels: var, progress: real): var {
        return {
            key: `${labels.instance}\u001f${labels.invocation}\u001f${labels.drv}`,
            origin: labels.instance,
            invocation: labels.invocation ?? "",
            pid: labels.pid ?? "",
            builder: labels.builder,
            package: labels.package ?? "",
            phase: labels.phase ?? "build",
            since: parseFloat(labels.since ?? "NaN"),
            progress: progress
        };
    }

    function fetchBuilds(): void {
        if (root.inflight.some(entry => entry.builds))
            return;
        const xhr = new XMLHttpRequest();
        xhr.onreadystatechange = () => {
            if (xhr.readyState !== XMLHttpRequest.DONE || !root || !root.following || xhr.status !== 200)
                return;
            let groups;
            try {
                groups = JSON.parse(xhr.responseText).data;
            } catch (e) {
                return;
            }
            const now = Date.now() / 1000;
            const builds = [];
            for (const group of groups) {
                if (group.labels.job !== "fleet_build" || !(now - parseFloat(group.push_time_seconds?.metrics?.[0]?.value) < 30))
                    continue;
                for (const metric of group.fleet_build_progress?.metrics ?? [])
                    builds.push(root.buildOf(metric.labels, parseFloat(metric.value)));
            }
            if (JSON.stringify(builds) !== JSON.stringify(root.current.builds))
                root.current = Object.assign({}, root.current, {
                    builds: builds
                });
        };
        xhr.open("GET", `${root.gateway}/api/v1/metrics`);
        xhr.send();
        root.inflight = root.inflight.concat([{
                xhr: xhr,
                started: Date.now(),
                builds: true
            }]);
    }

    function value(result: var): real {
        return parseFloat(result.value?.[1] ?? "NaN");
    }

    function shapeSlice(results: var, from: real, to: real): var {
        const nodes = {};
        const node = (raw, os) => {
            const name = root.canonical(raw);
            if (!nodes[name])
                nodes[name] = {
                    name: name,
                    os: os || "",
                    host: root.hosts.includes(name),
                    shared: false,
                    up: 0
                };
            if (os && !nodes[name].os)
                nodes[name].os = os;
            return nodes[name];
        };
        for (const name of root.hosts)
            node(name, "linux");
        for (const result of results.up.filter(result => root.hosts.includes(result.metric.instance))) {
            const host = node(result.metric.instance, "linux");
            host.up = Math.max(host.up, root.value(result));
        }
        for (const result of results.online) {
            const peer = node(result.metric.peer, result.metric.peer_os);
            if (!peer.host)
                peer.up = Math.max(peer.up, root.value(result));
        }
        const upNow = {};
        for (const result of results.upNow)
            upNow[result.metric.instance] = Math.max(upNow[result.metric.instance] ?? 0, root.value(result));
        for (const result of results.onlineNow) {
            const name = root.canonical(result.metric.peer);
            upNow[name] = Math.max(upNow[name] ?? 0, root.value(result));
        }
        for (const item of Object.values(nodes))
            item.offline = !((upNow[item.name] ?? 0) > 0.5);
        for (const result of results.shared)
            if (root.value(result) > 0 && nodes[root.canonical(result.metric.peer)])
                nodes[root.canonical(result.metric.peer)].shared = true;

        const {
            edges,
            edge,
            flow
        } = root.edgeTable();
        for (const result of results.tx) {
            node(result.metric.peer, result.metric.peer_os);
            flow(result.metric.instance, result.metric.peer, root.value(result));
        }
        for (const result of results.rx) {
            node(result.metric.peer, result.metric.peer_os);
            flow(result.metric.peer, result.metric.instance, root.value(result));
        }
        for (const result of results.direct) {
            const item = edge(result.metric.instance, result.metric.peer);
            const direct = root.value(result);
            item.direct = isFinite(item.direct) ? Math.max(item.direct, direct) : direct;
            if (result.metric.relay)
                item.relay = result.metric.relay;
        }
        for (const result of results.online) {
            const item = edge(result.metric.instance, result.metric.peer);
            item.online = Math.max(item.online ?? 0, root.value(result));
        }

        const builds = [];
        for (const result of results.builds) {
            const count = Math.round(root.value(result));
            if (count > 0)
                builds.push({
                    origin: result.metric.instance,
                    builder: result.metric.builder === "local" ? result.metric.instance : result.metric.builder,
                    count: count
                });
        }

        const pressure = {};
        for (const result of results.pressure)
            pressure[result.metric.instance] = (result.values ?? []).map(([at, value]) => ({
                        at: at,
                        value: parseFloat(value)
                    }));

        const psi = {};
        const psiOf = name => psi[name] ?? (psi[name] = {
                cpu: 0,
                io: 0,
                memory: 0
            });
        for (const result of results.psiCpu)
            psiOf(result.metric.instance).cpu = root.value(result);
        for (const result of results.psiIo)
            psiOf(result.metric.instance).io = root.value(result);
        for (const result of results.psiMemory)
            psiOf(result.metric.instance).memory = root.value(result);

        const reported = {};
        for (const result of results.rev)
            reported[result.metric.instance] = {
                rev: (result.metric.rev ?? "unknown").replace(/-dirty$/, ""),
                dirty: (result.metric.rev ?? "").endsWith("-dirty"),
                activated: NaN
            };
        for (const result of results.activated)
            if (reported[result.metric.instance])
                reported[result.metric.instance].activated = root.value(result);
        const records = {};
        for (const result of results.deploy)
            (records[result.metric.instance] = records[result.metric.instance] ?? []).push({
                rev: result.metric.rev,
                at: root.value(result),
                action: result.metric.action,
                branch: result.metric.branch,
                snapshot: result.metric.snapshot === "1"
            });
        for (const list of Object.values(records))
            list.sort((a, b) => b.at - a.at);

        const deploys = {};
        for (const instance of new Set([...Object.keys(reported), ...Object.keys(records)])) {
            const list = records[instance] ?? [];
            const system = reported[instance];
            const stale = !system || (list.length > 0 && list[0].at > system.activated + 60);
            const rev = stale ? (list.find(record => record.action !== "boot")?.rev ?? "unknown") : system.rev;
            const running = list.find(record => record.rev === rev);
            const staged = list.find(record => record.action === "boot" && (!running || record.at > running.at) && record.rev !== rev);
            deploys[instance] = {
                rev: rev,
                dirty: !stale && system.dirty,
                at: running?.at ?? system?.activated ?? NaN,
                branch: running?.branch ?? "",
                snapshot: running?.snapshot ?? false,
                recorded: running !== undefined,
                staged: staged?.rev ?? "",
                stagedAt: staged?.at ?? NaN
            };
        }

        const tunnels = {};
        const tunnelOf = result => {
            const key = root.tunnelKey(result.metric.instance, result.metric.interface);
            return tunnels[key] ?? (tunnels[key] = {
                    key: key,
                    host: result.metric.instance,
                    owner: root.tunnelOwners[`${result.metric.instance}/${result.metric.interface}`] ?? result.metric.instance,
                    iface: result.metric.interface,
                    server: "",
                    country: "",
                    enabled: 1,
                    tx: 0,
                    rx: 0
                });
        };
        for (const result of results.tunnelInfo) {
            const tunnel = tunnelOf(result);
            tunnel.server = result.metric.server ?? "";
            tunnel.country = result.metric.country ?? "";
        }
        for (const result of results.tunnelTx)
            tunnelOf(result).tx = root.value(result);
        for (const result of results.tunnelRx)
            tunnelOf(result).rx = root.value(result);
        for (const result of results.vpnEnabled)
            for (const tunnel of Object.values(tunnels))
                if (tunnel.host === result.metric.instance && (!result.metric.interface || result.metric.interface === tunnel.iface))
                    tunnel.enabled = root.value(result);

        const traffic = {};
        for (const item of Object.values(edges)) {
            traffic[item.a] = (traffic[item.a] ?? 0) + item.ab + item.ba;
            traffic[item.b] = (traffic[item.b] ?? 0) + item.ab + item.ba;
        }
        const visible = Object.values(nodes).filter(item => item.host || !item.shared || item.up > 0 || (traffic[item.name] ?? 0) >= 1);
        const shown = new Set(visible.map(item => item.name));
        const pairs = {};
        for (const item of Object.values(edges).filter(item => shown.has(item.a) && shown.has(item.b)))
            (pairs[`${item.a}\u001f${item.b}`] = pairs[`${item.a}\u001f${item.b}`] ?? []).push(item);
        const kept = [];
        for (const group of Object.values(pairs)) {
            const active = group.filter(item => !item.device || item.ab + item.ba >= 1).sort((x, y) => x.device.localeCompare(y.device));
            const lines = active.length ? active : [group.reduce((best, item) => (item.online ?? 0) > (best.online ?? 0) ? item : best)];
            lines.forEach((item, index) => kept.push(Object.assign(item, {
                        fan: index - (lines.length - 1) / 2
                    })));
        }

        return {
            from: from,
            to: to,
            nodes: visible,
            edges: kept,
            tunnels: Object.values(tunnels).filter(tunnel => shown.has(tunnel.owner)),
            builds: builds,
            pressure: pressure,
            psi: psi,
            deploys: deploys
        };
    }

    function displayName(name: string): string {
        return name.replace(/\s*\([^)]*$/, "");
    }

    function deployUrl(deploy: var): string {
        if (!deploy || deploy.rev === "unknown")
            return "";
        if (deploy.recorded && !deploy.snapshot && deploy.branch && deploy.branch !== "detached")
            return `${root.repo}/tree/${deploy.branch}`;
        return `${root.repo}/commit/${deploy.rev}`;
    }

    function ago(seconds: real): string {
        const age = Math.max(0, root.now - seconds);
        if (age < 90)
            return "just now";
        if (age < 5400)
            return `${Math.round(age / 60)} min ago`;
        if (age < 2 * 86400)
            return `${Math.round(age / 3600)} hours ago`;
        return `${Math.round(age / 86400)} days ago`;
    }

    function stamp(seconds: real): string {
        const age = root.now - seconds;
        const format = age < 6 * 86400 ? "ddd HH:mm" : age < 300 * 86400 ? "MM/dd HH:mm" : "yyyy/MM/dd HH:mm";
        return Qt.formatDateTime(new Date(seconds * 1000), format);
    }

    function when(seconds: real): string {
        if (!isFinite(seconds))
            return "";
        return root.following ? root.ago(seconds) : root.stamp(seconds);
    }

    function rate(bytes: real): string {
        const units = ["B/s", "KB/s", "MB/s", "GB/s"];
        let value = bytes;
        let unit = 0;
        while (value >= 1000 && unit < units.length - 1) {
            value /= 1000;
            unit++;
        }
        return `${value < 10 && unit ? value.toFixed(1) : Math.round(value)} ${units[unit]}`;
    }

    function span(seconds: real): string {
        if (seconds >= 86400)
            return `${+(seconds / 86400).toFixed(1)}d`;
        if (seconds >= 3600)
            return `${+(seconds / 3600).toFixed(1)}h`;
        return `${Math.round(seconds / 60)}m`;
    }

    function percent(ratio: real): string {
        if (!isFinite(ratio))
            return "no data";
        const value = ratio * 100;
        return `${value < 10 ? value.toFixed(1) : Math.round(value)}%`;
    }

    function axisLabel(seconds: real, span: real): string {
        const format = span > 300 * 86400 ? "yyyy/MM/dd" : span > 6 * 86400 ? "MM/dd" : span > 2 * 86400 ? "ddd HH:mm" : "HH:mm";
        return Qt.formatDateTime(new Date(seconds * 1000), format);
    }
}

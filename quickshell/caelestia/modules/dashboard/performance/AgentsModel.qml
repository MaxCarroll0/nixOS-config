import QtQuick
import qs.services

Item {
    id: root

    property string piLive: "http://pi:9090"
    property string history: "http://pi/fleet-history"
    property var standbys: fleetFacts.standbys.map(standby => standby.url)
    property bool active: true
    readonly property int requestTimeout: 10000
    readonly property real liveRetention: 7 * 86400

    property string measure: "cost"
    property bool toolTime: false
    property string group: "category"
    property int days: 7
    property string day: ""
    property var filters: ({})
    property string sortKey: "value"
    property bool sortDown: true
    property var hidden: ({})
    property date month: new Date()

    property bool piUp: true
    property bool loading: true
    property string error: ""
    property real updatedAt: 0
    property var samples: []
    property var previous: ({})
    property var limits: []
    property int uncounted: 0
    property real since: 0
    property var calendar: ({})
    property var slots: ({})
    property real now: Date.now() / 1000

    readonly property var measures: ({
            cost: {
                counter: "agent_cost_usd_total",
                record: "agent:cost_usd:1h",
                label: "Cost"
            },
            tokens: {
                counter: "agent_tokens_total",
                record: "agent:tokens:1h",
                label: "Tokens"
            },
            time: {
                counter: "agent_seconds_total",
                record: "agent:seconds:1h",
                label: "Time"
            }
        })
    readonly property var groups: [["category", "Category"], ["activity", "Activity"], ["model", "Model"], ["skill", "Skill"], ["agent", "Agent"], ["mcp", "MCP server"], ["source", "Main or subagent"], ["effort", "Effort"], ["type", "Token type"], ["account", "Account"], ["instance", "Host"]]
    readonly property var timeGroups: ["category", "activity", "model", "instance"]
    readonly property var absent: ({
            skill: "no skill",
            agent: "no agent",
            mcp: "no MCP server",
            model: "tools",
            activity: "unknown",
            effort: "not set"
        })
    readonly property var typeNames: ({
            input: "input",
            output: "output",
            cacheRead: "cache read",
            cacheCreation: "cache write"
        })
    readonly property var windowNames: ({
            five_hour: "5h",
            seven_day: "Week"
        })
    readonly property var palette: Colours.light ? ["#257de0", "#f47230", "#00b894", "#f2a600", "#ee7fac", "#008a17", "#6a4ce2", "#ec4647"] : ["#338ced", "#e76624", "#00a888", "#d28e05", "#e24d8b", "#0aac23", "#9887ef", "#eb6263"]
    readonly property string rest: "other"
    readonly property int lines: 6

    readonly property var span: {
        if (day) {
            const [y, m, d] = day.split("-").map(Number);
            return [new Date(y, m - 1, d).getTime() / 1000, new Date(y, m - 1, d + 1).getTime() / 1000];
        }
        const start = new Date(now * 1000);
        if (days === 1)
            return [Math.floor(now / 3600) * 3600 - 23 * 3600, Math.ceil(now / 3600) * 3600];
        start.setHours(0, 0, 0, 0);
        start.setDate(start.getDate() - days + 1);
        const end = new Date(now * 1000);
        end.setHours(24, 0, 0, 0);
        return [start.getTime() / 1000, end.getTime() / 1000];
    }
    readonly property bool hourly: span[1] - span[0] <= 2 * 86400
    readonly property string live: piUp ? piLive : (standbys[0] ?? piLive)

    readonly property var buckets: {
        const out = [];
        if (hourly) {
            for (let at = span[0]; at < span[1]; at += 3600)
                out.push(at);
            return out;
        }
        const at = new Date(span[0] * 1000);
        while (at.getTime() / 1000 < span[1]) {
            out.push(at.getTime() / 1000);
            at.setDate(at.getDate() + 1);
        }
        return out;
    }

    readonly property string trunk: {
        if (filters.category)
            return filters.category;
        if (group !== "category")
            return "";
        const tops = new Set(samples.map(sample => (sample.metric.category ?? "").split("/")[0]));
        return tops.size === 1 ? [...tops][0] : "";
    }

    readonly property var rows: {
        const from = span[0];
        const found = {};
        for (const sample of samples) {
            const key = keyOf(sample.metric);
            const row = found[key] = found[key] ?? {
                key: key,
                total: 0,
                values: new Array(buckets.length).fill(0)
            };
            for (const [at, value] of sample.values) {
                if (at < from || at >= span[1])
                    continue;
                const index = hourly ? Math.floor((at - from) / 3600) : bucketOf(at);
                row.values[index] += value;
                row.total += value;
            }
        }
        return Object.values(found).filter(row => row.total > 0).sort((a, b) => b.total - a.total);
    }
    readonly property real total: rows.reduce((sum, row) => sum + row.total, 0)
    readonly property real before: Object.values(previous).reduce((sum, value) => sum + value, 0)
    readonly property var table: {
        const out = rows.map(row => ({
                    key: row.key,
                    value: row.total,
                    share: total > 0 ? row.total / total : 0,
                    deeper: canDrill(row.key)
                }));
        const direction = sortDown ? -1 : 1;
        return out.sort((a, b) => {
            if (sortKey === "name")
                return direction * a.key.localeCompare(b.key);
            const x = a[sortKey], y = b[sortKey];
            return x === y ? a.key.localeCompare(b.key) : direction * (x < y ? -1 : 1);
        });
    }
    readonly property var stacks: {
        const shown = rows.filter(row => !hidden[row.key]);
        const named = shown.filter(row => slots[slotKey(row.key)] !== undefined);
        const others = shown.filter(row => slots[slotKey(row.key)] === undefined);
        const out = named.map(row => ({
                    key: row.key,
                    colour: colourOf(row.key),
                    values: row.values
                }));
        if (others.length && !hidden[rest])
            out.push({
                key: rest,
                colour: Colours.palette.m3outline,
                values: buckets.map((_, i) => others.reduce((sum, row) => sum + row.values[i], 0))
            });
        return out;
    }

    FleetFacts {
        id: fleetFacts
    }

    function bucketOf(at: real): int {
        let low = 0, high = buckets.length - 1;
        while (low < high) {
            const middle = (low + high + 1) >> 1;
            if (buckets[middle] <= at)
                low = middle;
            else
                high = middle - 1;
        }
        return low;
    }

    function keyOf(metric: var): string {
        const value = metric[group] ?? "";
        if (group !== "category")
            return group === "type" ? typeNames[value] ?? value : value || (absent[group] ?? "unknown");
        const path = trunk;
        if (!path || value !== path && !value.startsWith(path + "/"))
            return value.split("/")[0];
        if (value === path)
            return path;
        return path + "/" + value.slice(path.length + 1).split("/")[0];
    }

    function canDrill(key: string): bool {
        if (group !== "category")
            return filters[group] === undefined;
        return key !== trunk && samples.some(sample => (sample.metric.category ?? "").startsWith(key + "/"));
    }

    function rawValue(key: string): string {
        if (group === "type")
            return Object.keys(typeNames).find(name => typeNames[name] === key) ?? key;
        return key === absent[group] ? "" : key;
    }

    function shownValue(dimension: string, value: string): string {
        return dimension === "type" ? typeNames[value] ?? value : value || (absent[dimension] ?? "unknown");
    }

    function pick(key: string): void {
        if (!canDrill(key))
            return;
        const next = Object.assign({}, filters);
        next[group] = rawValue(key);
        filters = next;
        if (group !== "category")
            group = "category";
    }

    function unfilter(dimension: string): void {
        const next = Object.assign({}, filters);
        delete next[dimension];
        filters = next;
    }

    function climb(): void {
        const parts = (filters.category ?? "").split("/");
        if (parts.length < 2) {
            unfilter("category");
            return;
        }
        filters = Object.assign({}, filters, {
            category: parts.slice(0, -1).join("/")
        });
    }

    function lineOf(key: string): string {
        return slots[slotKey(key)] === undefined ? rest : key;
    }

    function toggleHidden(key: string): void {
        const next = Object.assign({}, hidden);
        if (next[key])
            delete next[key];
        else
            next[key] = true;
        hidden = next;
    }

    function sortBy(key: string): void {
        if (sortKey === key)
            sortDown = !sortDown;
        else {
            sortKey = key;
            sortDown = key !== "name";
        }
    }

    function applies(dimension: string): bool {
        if (dimension === "type")
            return measure === "tokens";
        return measure !== "time" || timeGroups.includes(dimension);
    }

    function slotKey(key: string): string {
        return `${group} ${key}`;
    }

    function colourOf(key: string): color {
        const slot = slots[slotKey(key)];
        return slot === undefined ? Colours.palette.m3outline : palette[slot];
    }

    function assignColours(): void {
        const next = Object.assign({}, slots);
        const siblings = rows.map(row => slotKey(row.key));
        const used = siblings.map(name => next[name]).filter(slot => slot !== undefined);
        for (const name of siblings) {
            if (next[name] !== undefined)
                continue;
            const free = palette.findIndex((_, i) => i < lines && !used.includes(i));
            if (free < 0)
                break;
            next[name] = free;
            used.push(free);
        }
        slots = next;
    }

    function format(value: real): string {
        return formatAs(measure, value);
    }

    function formatAs(kind: string, value: real): string {
        if (kind === "cost" && value > 0 && value < 0.01)
            return "<$0.01";
        if (kind === "cost")
            return value >= 999.5 ? `$${(value / 1000).toFixed(1)}K` : value >= 100 ? `$${value.toFixed(0)}` : `$${value.toFixed(2)}`;
        if (kind === "tokens") {
            for (const [size, unit] of [[1e9, "B"], [1e6, "M"], [1e3, "K"]])
                if (value >= size)
                    return `${(value / size).toFixed(value >= 100 * size ? 0 : 1)}${unit}`;
            return `${Math.round(value)}`;
        }
        const minutes = Math.round(value / 60);
        if (value > 0 && minutes < 1)
            return "<1m";
        return minutes < 60 ? `${minutes}m` : `${Math.floor(minutes / 60)}h ${minutes % 60}m`;
    }

    function countdown(seconds: real): string {
        const left = Math.max(0, seconds);
        const d = Math.floor(left / 86400), h = Math.floor(left % 86400 / 3600), m = Math.floor(left % 3600 / 60);
        return d ? `${d}d ${h}h` : h ? `${h}h ${m}m` : `${m}m`;
    }

    function selector(kind: string): string {
        const parts = [];
        if (kind === "time" && !toolTime)
            parts.push(`kind="claude"`);
        for (const dimension in filters) {
            if (!applies(dimension))
                continue;
            const value = filters[dimension];
            if (dimension === "category") {
                const path = value.replace(/[.+*?()[\]{}|\\^$]/g, "[$&]");
                parts.push(`category=~${JSON.stringify(`${path}(/.*)?`)}`);
            } else
                parts.push(`${dimension}=${JSON.stringify(value)}`);
        }
        return parts.length ? `{${parts.join(",")}}` : "";
    }

    function request(base: string, path: string, params: var, done: var): void {
        const xhr = new XMLHttpRequest();
        const timer = deadline.createObject(root, {
            request: xhr
        });
        xhr.onreadystatechange = () => {
            if (xhr.readyState !== XMLHttpRequest.DONE || !root)
                return;
            timer.destroy();
            let result = null;
            try {
                result = xhr.status === 200 ? JSON.parse(xhr.responseText).data.result : null;
            } catch (e) {}
            done(result);
        };
        xhr.open("GET", `${base}/api/v1/${path}?${Object.keys(params).map(key => `${key}=${encodeURIComponent(params[key])}`).join("&")}`);
        xhr.send();
    }

    Component {
        id: deadline

        Timer {
            required property var request

            interval: root.requestTimeout
            running: true
            onTriggered: request.abort()
        }
    }

    function gather(jobs: var, finish: var): void {
        const names = Object.keys(jobs);
        const results = {};
        let left = names.length;
        for (const name of names) {
            const [base, path, params] = jobs[name];
            request(base, path, params, result => {
                results[name] = result;
                if (--left === 0)
                    finish(results);
            });
        }
    }

    function midnight(at: real, shift: int): real {
        const d = new Date(at * 1000);
        return new Date(d.getFullYear(), d.getMonth(), d.getDate() + shift).getTime() / 1000;
    }

    function periods(kind: string, by: string, matcher: string, from: real, to: real, byHour: bool): var {
        const {
            counter,
            record
        } = measures[kind];
        const complete = Math.floor(now / 3600) * 3600;
        const recorded = window => `sum by (${by}) (sum_over_time(${record}${matcher}[${window}]))`;
        const counted = window => {
            const series = `${counter}${matcher}`;
            const last = `last_over_time(${series}[${window}])`;
            return `sum by (${by}) (clamp_min((${last} - last_over_time(${series}[5m] offset ${window})) or (${last} - first_over_time(${series}[${window}])), 0)) > 0`;
        };
        const jobs = {};
        const range = (base, query, step, start, end) => {
            if (end >= start)
                jobs.done = [base, "query_range", {
                        query: query,
                        start: start,
                        end: end,
                        step: step
                    }];
        };
        if (!piUp || byHour) {
            const first = Math.ceil(from / 3600) * 3600 + 3600;
            const last = Math.min(complete, Math.ceil(to / 3600) * 3600);
            if (piUp)
                range(history, recorded("1h"), "1h", first, last);
            else
                range(live, counted("1h"), "1h", Math.max(first, complete - liveRetention + 3600), last);
        } else {
            const today = midnight(now, 0);
            range(history, recorded("1d"), "1d", midnight(from, 1), Math.min(today, to) + 3600);
            if (to > today && complete > today)
                jobs.today = [history, "query", {
                        query: recorded(`${complete - today}s`),
                        time: complete
                    }];
        }
        if (to > complete)
            jobs.current = [live, "query", {
                    query: counted(`${Math.max(1, Math.round(now - complete))}s`),
                    time: now
                }];
        return jobs;
    }

    function failed(results: var): bool {
        return ["done", "today", "current"].some(name => results[name] === null);
    }

    function joined(results: var, byHour: bool): var {
        const middle = (row, back) => ({
                    metric: row.metric,
                    values: (row.values ?? [row.value]).map(([at, value]) => [at - back, parseFloat(value)])
                });
        return (results.done ?? []).map(row => middle(row, byHour || !piUp ? 1800 : 43200)).concat((results.today ?? []).concat(results.current ?? []).map(row => middle(row, 1)));
    }

    property int generation: 0

    function refresh(): void {
        if (!active)
            return;
        now = Math.floor(Date.now() / 1000);
        request(piLive, "query", {
            query: "vector(1)"
        }, result => {
            root.piUp = result !== null;
            root.fetch();
        });
    }

    function fetch(): void {
        const mine = ++generation;
        const by = group;
        const [from, to] = span;
        const {
            record
        } = measures[measure];
        const byHour = hourly;
        const jobs = periods(measure, by, selector(measure), from, to, byHour);
        if (piUp)
            jobs.before = [history, "query", {
                    query: `sum by (${by}) (sum_over_time(${record}${selector(measure)}[${Math.round(Math.min(to, now) - from)}s]))`,
                    time: from
                }];
        gather(jobs, results => {
            if (mine !== root.generation)
                return;
            root.loading = false;
            if (root.failed(results)) {
                root.error = root.piUp ? "pi did not answer the history query" : "no metrics server is answering";
                return;
            }
            root.error = "";
            root.updatedAt = root.now;
            root.samples = root.joined(results, byHour);
            const before = {};
            for (const row of results.before ?? []) {
                const key = root.keyOf(row.metric);
                before[key] = (before[key] ?? 0) + parseFloat(row.value[1]);
            }
            root.previous = before;
            root.assignColours();
        });
        fetchLimits();
        fetchCalendar();
    }

    function fetchLimits(): void {
        const latest = name => [live, "query", {
                query: `last_over_time(${name}[7d])`,
                time: now
            }];
        gather({
            used: latest("agent_limit_used_ratio"),
            resets: latest("agent_limit_resets_at_seconds"),
            read: latest("agent_limit_read_at_seconds"),
            uncounted: [live, "query", {
                    query: "sum(agent_sessions_uncounted)",
                    time: now
                }],
            since: [history, "query", {
                    query: "min(tfirst_over_time(agent:cost_usd:1h[90d]))",
                    time: now
                }]
        }, results => {
            root.uncounted = parseInt(results.uncounted?.[0]?.value[1] ?? 0);
            if (results.since)
                root.since = parseFloat(results.since[0]?.value[1] ?? root.now) - 3600;
            if (!results.used)
                return;
            const found = {};
            const name = metric => `${metric.account} ${metric.window}`;
            const at = (rows, metric) => parseFloat((rows ?? []).find(row => name(row.metric) === name(metric) && row.metric.instance === metric.instance)?.value[1] ?? 0);
            for (const row of results.used) {
                const entry = {
                    account: row.metric.account,
                    window: row.metric.window,
                    used: parseFloat(row.value[1]),
                    resets: at(results.resets, row.metric),
                    read: at(results.read, row.metric)
                };
                const key = name(row.metric);
                if (!found[key] || entry.read > found[key].read)
                    found[key] = entry;
            }
            root.limits = Object.keys(found).sort().map(key => found[key]);
        });
    }

    function dateKey(at: real): string {
        const d = new Date(at * 1000);
        return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
    }

    property int calendarGeneration: 0

    function fetchCalendar(): void {
        const mine = ++calendarGeneration;
        const from = new Date(month.getFullYear(), month.getMonth(), -6).getTime() / 1000;
        const to = Math.min(now, new Date(month.getFullYear(), month.getMonth() + 1, 8).getTime() / 1000);
        if (to <= from) {
            calendar = {};
            return;
        }
        gather(periods(measure, "", selector(measure), from, to, false), results => {
            if (mine !== root.calendarGeneration || root.failed(results))
                return;
            const totals = {};
            for (const row of root.joined(results, false))
                for (const [at, value] of row.values) {
                    const key = root.dateKey(at);
                    totals[key] = (totals[key] ?? 0) + value;
                }
            root.calendar = totals;
        });
    }

    onMeasureChanged: {
        if (!applies(group))
            group = "category";
        reload.restart();
    }
    onToolTimeChanged: reload.restart()
    onGroupChanged: {
        hidden = {};
        reload.restart();
    }
    onFiltersChanged: {
        hidden = {};
        reload.restart();
    }
    onDaysChanged: reload.restart()
    onDayChanged: reload.restart()
    onMonthChanged: fetchCalendar()
    onActiveChanged: if (active)
        refresh()

    Timer {
        id: reload

        interval: 1
        onTriggered: root.refresh()
    }

    Timer {
        interval: 60000
        repeat: true
        running: root.active
        triggeredOnStart: true
        onTriggered: root.refresh()
    }

    readonly property var kept: ["measure", "toolTime", "group", "days", "filters", "sortKey", "sortDown", "samples", "previous", "limits", "uncounted", "since", "calendar", "slots", "updatedAt", "piUp"]

    Component.onCompleted: {
        const saved = AgentsSnapshot.model;
        if (!saved)
            return;
        for (const name of kept)
            root[name] = saved[name];
        loading = false;
    }
    Component.onDestruction: {
        if (loading)
            return;
        const saved = {};
        for (const name of kept)
            saved[name] = root[name];
        AgentsSnapshot.model = saved;
    }
}

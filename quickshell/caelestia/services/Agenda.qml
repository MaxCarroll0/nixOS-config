pragma Singleton

import QtQuick
import Quickshell
import Caelestia.Config
import Quickshell.Io

Singleton {
    id: root

    readonly property string stateFile: `${Quickshell.env("XDG_STATE_HOME") || Quickshell.env("HOME") + "/.local/state"}/liana/shell.json`

    property var data: null
    property bool reachable: true
    property string message: ""
    property var themes: null
    property bool locked: false
    property bool greeting: false
    property bool unasked: false
    property var greetedOn: null
    property real changed: 0
    property real greeted: -1
    readonly property bool fullscreen: Hypr.focusedWorkspace?.toplevels.values.some(t => t.lastIpcObject.fullscreen > 1) ?? false
    readonly property bool canGreet: greeting && !locked && !fullscreen

    readonly property var items: data?.items ?? []
    readonly property var today: items.filter(i => i.kind === "today")
    readonly property var groups: {
        const found = [];
        for (const item of items) {
            if (item.kind === "today")
                continue;
            let last = found[found.length - 1];
            if (last?.name !== item.group) {
                last = {
                    name: item.group,
                    project: grouping === "project" && item.group === item.category ? item.project : null,
                    count: 0,
                    items: []
                };
                found.push(last);
            }
            last.items.push(item);
            if (!item.context)
                last.count++;
        }
        return found;
    }
    readonly property int unplanned: groups.reduce((sum, g) => sum + g.count, 0)
    property bool showsUnplanned
    property var pending: ({})
    property var queue: []
    property string current
    property var folds: ({})
    readonly property var buttons: data?.buttons ?? []
    readonly property var sorts: data?.sorts ?? []
    readonly property string order: data?.order ?? ""
    readonly property var groupings: data?.groupings ?? []
    readonly property string grouping: data?.grouping ?? ""
    readonly property var scopes: data?.scopes ?? []
    readonly property string scope: data?.scope ?? "all"
    readonly property var plans: data?.plans ?? []
    readonly property var panel: data?.panel ?? null
    readonly property bool old: data !== null && (!reachable || Date.now() / 1000 > data.ends)
    readonly property date day: data?.date ? new Date(data.date + "T12:00") : new Date()
    readonly property string updated: data ? Qt.formatDateTime(new Date(data.time * 1000), "ddd d MMM, HH:mm") : ""
    readonly property bool busy: actor.running

    function refresh(): void {
        message = "";
        if (!opener.running)
            opener.running = true;
    }

    signal left(buffer: string)

    function start(): void {
        if (!greeter.running)
            greeter.running = true;
    }

    onLockedChanged: {
        if (!locked)
            start();
    }

    onCanGreetChanged: {
        if (canGreet)
            settle.restart();
    }

    function show(): void {
        const screen = ShellState.forActive();
        if (!screen)
            return;
        screen.dashboardTab = Config.dashboard.showDashboard ? 1 : 0;
        greeting = false;
        if (screen.dashboard)
            return;
        unasked = true;
        greetedOn = screen;
        screen.dashboard = true;
    }

    Connections {
        target: root.greetedOn

        function onDashboardChanged(): void {
            if (!root.greetedOn.dashboard)
                root.unasked = false;
        }

        function onDashboardTabChanged(): void {
            root.unasked = false;
        }
    }

    function refreshThemes(): void {
        if (!themer.running)
            themer.running = true;
    }

    function folded(group: var): bool {
        return folds[group.name] ?? ["Blocked", "Someday", "Loose tasks"].includes(group.name);
    }

    function hasParts(items: var, at: int): bool {
        return at + 1 < items.length && items[at + 1].depth > items[at].depth;
    }

    function unfolded(items: var): var {
        const shown = [];
        let hidden = Infinity;
        items.forEach((item, at) => {
            if (item.depth > hidden)
                return;
            const whole = hasParts(items, at);
            hidden = whole && folds[name(item)] ? item.depth : Infinity;
            shown.push(Object.assign({}, item, {
                whole
            }));
        });
        return shown;
    }

    function arrange(what: string, id: string): void {
        showsUnplanned = true;
        act({
            do: what,
            id
        });
    }

    function foldParts(item: var): void {
        folds = Object.assign({}, folds, {
            [name(item)]: !folds[name(item)]
        });
    }

    function fold(group: var): void {
        folds = Object.assign({}, folds, {
            [group.name]: !folded(group)
        });
    }

    function rows(): string {
        return [today.map(i => name(i) + i.time), ...groups.map(g => [g.name, ...g.items.map(i => name(i))])].join();
    }

    function name(item: var): string {
        return item.id || `${item.file}/${item.title}`;
    }

    function shownDone(item: var): bool {
        return pending[name(item)] ?? item.done;
    }

    function isDue(item: var): bool {
        return (item.deadline ?? "") !== "" && item.deadline <= data.date;
    }

    function act(action: var): void {
        const asked = JSON.stringify(action);
        if (actor.running) {
            if (asked !== current && !queue.some(a => JSON.stringify(a) === asked))
                queue = [...queue, action];
            return;
        }
        current = asked;
        message = "";
        unasked = false;
        actor.command = ["timeout", "10", "emacsclient", "--eval", `(liana-shell-act "${Qt.btoa(asked)}")`];
        actor.running = true;
    }

    function visit(item: var): void {
        act({
            do: "visit",
            id: item.id,
            file: item.file,
            title: item.title,
            pos: item.pos
        });
    }

    function tick(item: var): void {
        if (Date.now() - changed < 1000 || name(item) in pending || (busy && !item.id))
            return;
        pending = Object.assign({}, pending, {
            [name(item)]: !item.done
        });
        act({
            do: "tick",
            id: item.id,
            file: item.file,
            title: item.title,
            pos: item.pos
        });
    }

    function plan(item: var, day: string): void {
        if (busy && !item.id)
            return;
        act({
            do: day === "today" ? "today" : "defer",
            id: item.id,
            file: item.file,
            title: item.title,
            pos: item.pos
        });
    }

    function finished(code: int): void {
        reachable = code === 0 || problem.text.includes("*ERROR*");
        if (code !== 0) {
            message = reachable ? problem.text.replace("*ERROR*: ", "").trim() : "";
            return;
        }
        try {
            const said = JSON.parse(answer.text);
            if (said.startsWith("focus:"))
                left(said.slice(6));
            else
                message = said;
        } catch (e) {
            message = "";
        }
    }

    Timer {
        id: settle

        interval: 1200
        onTriggered: {
            if (root.canGreet)
                root.show();
        }
    }

    Process {
        id: greeter

        command: ["sh", "-c", `sleep 1; for i in $(seq 300); do [ -e "$XDG_RUNTIME_DIR/caelestia-locked" ] && exit; timeout 10 emacsclient --eval "(liana-plan-unlocked)" && exit; sleep 2; done`]
    }

    Process {
        id: themer

        command: ["timeout", "10", "emacsclient", "--eval", "(liana-shell-themes)"]
        stdout: StdioCollector {
            id: record
        }
        onExited: code => {
            root.reachable = code === 0;
            if (code === 0)
                root.themes = JSON.parse(Qt.atob(JSON.parse(record.text)));
        }
    }

    Process {
        id: opener

        command: ["timeout", "10", "emacsclient", "--eval", "(liana-shell-open)"]
        onExited: code => root.reachable = code === 0
    }

    Process {
        id: actor

        stdout: StdioCollector {
            id: answer
        }
        stderr: StdioCollector {
            id: problem
        }
        onExited: code => {
            root.finished(code);
            const [next, ...rest] = root.queue;
            root.queue = rest;
            if (next)
                Qt.callLater(root.act, next);
            else
                caughtUp.restart();
        }
    }

    Timer {
        id: caughtUp

        interval: 300
        onTriggered: root.pending = {}
    }

    FileView {
        id: file

        path: root.stateFile
        printErrors: false
        watchChanges: true
        onFileChanged: reload()
        onLoaded: {
            try {
                const next = JSON.parse(text());
                if (root.data !== null && next.time > root.data.time)
                    root.reachable = true;
                const last = root.greeted < 0 ? Math.max(0, Date.now() / 1000 - 120) : root.greeted;
                if (next.greeted > last)
                    root.greeting = true;
                root.greeted = next.greeted ?? 0;
                const before = root.rows();
                root.data = next;
                if (root.rows() !== before)
                    root.changed = Date.now();
            } catch (e) {}
        }
    }

    Timer {
        interval: 2000
        running: root.data === null
        repeat: true
        onTriggered: file.reload()
    }
}

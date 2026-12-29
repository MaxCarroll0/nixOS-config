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
            if (!item.group)
                continue;
            if (found.length === 0 || found[found.length - 1].name !== item.group)
                found.push({
                    name: item.group,
                    working: (order !== "project" && !["someday", "blocked"].includes(item.kind)) || item.kind === "active",
                    items: []
                });
            found[found.length - 1].items.push(item);
        }
        return found;
    }
    property var folds: ({})
    readonly property var buttons: data?.buttons ?? []
    readonly property var sorts: data?.sorts ?? []
    readonly property string order: data?.order ?? "project"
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
        return folds[group.name] ?? !group.working;
    }

    function fold(group: var): void {
        folds = Object.assign({}, folds, {
            [group.name]: !folded(group)
        });
    }

    function act(action: var): void {
        if (actor.running)
            return;
        message = "";
        unasked = false;
        actor.command = ["timeout", "10", "emacsclient", "--eval", `(liana-shell-act "${Qt.btoa(JSON.stringify(action))}")`];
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
        if (Date.now() - changed < 1000)
            return;
        act({
            do: "tick",
            id: item.id,
            file: item.file,
            title: item.title,
            pos: item.pos
        });
    }

    function defer(item: var): void {
        act({
            do: "defer",
            id: item.id,
            file: item.file,
            title: item.title,
            pos: item.pos
        });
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
            root.reachable = code === 0 || problem.text.includes("*ERROR*");
            if (code !== 0) {
                root.message = root.reachable ? problem.text.replace("*ERROR*: ", "").trim() : "";
                return;
            }
            try {
                const said = JSON.parse(answer.text);
                if (said.startsWith("focus:"))
                    root.left(said.slice(6));
                else
                    root.message = said;
            } catch (e) {
                root.message = "";
            }
        }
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
                const rows = d => (d?.items ?? []).map(i => i.file + i.title + i.group + i.time).join();
                if (rows(next) !== rows(root.data))
                    root.changed = Date.now();
                root.data = next;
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

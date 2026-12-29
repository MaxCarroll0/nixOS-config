pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

Singleton {
    id: root

    readonly property string stateFile: `${Quickshell.env("XDG_STATE_HOME") || Quickshell.env("HOME") + "/.local/state"}/liana/shell.json`

    property var data: null
    property bool reachable: true
    property string message: ""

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
                    working: ["next", "active"].includes(item.kind),
                    items: []
                });
            found[found.length - 1].items.push(item);
        }
        return found;
    }
    property var folds: ({})
    readonly property var buttons: data?.buttons ?? []
    readonly property var sorts: data?.sorts ?? []
    readonly property var results: data?.results ?? null
    readonly property bool old: data !== null && (!reachable || data.date !== Qt.formatDate(new Date(), "yyyy-MM-dd"))
    readonly property string updated: data ? Qt.formatDateTime(new Date(data.time * 1000), "ddd d MMM, HH:mm") : ""
    readonly property bool busy: actor.running

    function refresh(): void {
        message = "";
        if (!opener.running)
            opener.running = true;
    }

    signal left(buffer: string)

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

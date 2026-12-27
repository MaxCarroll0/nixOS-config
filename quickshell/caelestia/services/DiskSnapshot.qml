pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io

Singleton {
    id: root

    property var model: null
    property var trail: []
    property var recent: null

    function store(text: string): void {
        const saved = {
            overview: {},
            historyData: {},
            events: [],
            receivedAt: Date.now() / 1000
        };
        try {
            for (const message of JSON.parse(text).messages)
                saved[message.id === "history" ? "historyData" : message.id] = message.data;
        } catch (e) {
            return;
        }
        if (saved.overview.segments && !recent?.events.length)
            recent = saved;
    }

    function prepare(): void {
        idle.start();
    }

    Timer {
        id: idle

        interval: 15000
        onTriggered: preload.active = !root.recent?.events.length
    }

    LazyLoader {
        id: preload

        Socket {
            path: `${Quickshell.env("XDG_RUNTIME_DIR")}/disk-tree.sock`
            connected: true
            parser: SplitParser {
                onRead: text => {
                    root.store(text);
                    preload.active = false;
                }
            }
            onConnectionStateChanged: {
                if (!connected)
                    return;
                write(JSON.stringify({
                    watch: ["overview", "history", "events"]
                }) + "\n");
                flush();
            }
        }
    }
}

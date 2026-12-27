pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io

Singleton {
    id: root

    readonly property size thumbSize: Qt.size(168, 94.5)
    property string listing: ""
    readonly property var parsed: parse(listing)
    readonly property string mode: parsed.mode
    readonly property var wallpapers: parsed.wallpapers

    function parse(text: string): var {
        try {
            return JSON.parse(text);
        } catch (e) {
            return {
                mode: "",
                wallpapers: []
            };
        }
    }

    function refresh(): void {
        classes.running = true;
    }

    FileView {
        id: cache

        path: `${Quickshell.env("XDG_CACHE_HOME") || Quickshell.env("HOME") + "/.cache"}/caelestia/wallpaper-classes.json`
        blockLoading: true
        printErrors: false
        Component.onCompleted: root.listing = text()
    }

    Process {
        id: classes

        command: ["wallpaper-theme", "classes"]
        stdout: StdioCollector {
            onStreamFinished: {
                if (text === root.listing || !root.parse(text).wallpapers.length)
                    return;
                root.listing = text;
                cache.setText(text);
            }
        }
    }

    Instantiator {
        model: root.wallpapers

        delegate: Image {
            required property var modelData

            asynchronous: true
            fillMode: Image.PreserveAspectCrop
            sourceSize: root.thumbSize
            source: `file://${modelData.path}`
        }
    }
}

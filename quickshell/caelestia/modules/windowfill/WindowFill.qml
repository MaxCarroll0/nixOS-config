// Lights the background of Emacs and kitty windows while the window manager is in NORMAL.
import QtQuick
import Quickshell
import Quickshell.Io
import qs.services

Scope {
    id: root

    readonly property string mode: WmState.normal ? "lit" : "plain"
    readonly property string fill: `${WmState.normal ? Colours.palette.m3surfaceContainerHigh : Colours.palette.m3surface}`
    property bool stale

    function paint(): void {
        if (painter.running) {
            stale = true;
            return;
        }
        stale = false;
        painter.command = ["window-fill", mode, fill];
        painter.running = true;
    }

    onModeChanged: Qt.callLater(paint)

    Connections {
        function onM3surfaceChanged(): void {
            themeSettled.restart();
        }

        target: Colours.palette
    }

    Timer {
        id: themeSettled

        interval: 1000
        onTriggered: root.paint()
    }

    Process {
        id: painter

        onExited: if (root.stale)
            root.paint()
    }
}

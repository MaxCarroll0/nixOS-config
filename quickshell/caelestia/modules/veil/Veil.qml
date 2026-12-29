// Crossfades the whole screen when the wallpaper and colours change.
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.components.containers
import qs.services

Scope {
    id: root

    property bool held
    property real strength: 1

    function hold(): void {
        fade.stop();
        settle.stop();
        strength = 1;
        held = true;
        limit.restart();
    }

    function changed(): void {
        if (held && !fade.running)
            settle.restart();
    }

    function release(): void {
        limit.stop();
        settle.stop();
        fade.restart();
    }

    IpcHandler {
        function hold(): void {
            root.hold();
        }

        target: "veil"
    }

    Connections {
        function onCurrentChanged(): void {
            root.changed();
        }

        target: Wallpapers
    }

    Connections {
        function onM3surfaceChanged(): void {
            root.changed();
        }

        function onM3primaryChanged(): void {
            root.changed();
        }

        target: Colours.current
    }

    Timer {
        id: settle

        interval: 500
        onTriggered: root.release()
    }

    Timer {
        id: limit

        interval: 2500
        onTriggered: root.release()
    }

    NumberAnimation {
        id: fade

        target: root
        property: "strength"
        from: 1
        to: 0
        duration: 1200
        easing.type: Easing.InOutSine
        onFinished: root.held = false
    }

    Variants {
        model: root.held ? Screens.screens : []

        StyledWindow {
            id: win

            required property ShellScreen modelData

            screen: modelData
            name: "veil"
            surfaceFormat.opaque: false
            WlrLayershell.exclusionMode: ExclusionMode.Ignore
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
            mask: Region {}

            anchors.top: true
            anchors.bottom: true
            anchors.left: true
            anchors.right: true

            ScreencopyView {
                anchors.fill: parent
                captureSource: win.screen
                live: false
                opacity: root.strength
            }
        }
    }
}

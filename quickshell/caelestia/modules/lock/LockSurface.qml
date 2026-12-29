// Lock screen laid out like the catppuccin-mocha-mauve SDDM theme.
pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Services.Notifications
import Quickshell.Wayland
import Caelestia.Config
import qs.modules.lock.center
import qs.services

WlSessionLockSurface {
    id: root

    required property WlSessionLock lock
    required property Pam pam

    readonly property bool unlocking: false
    readonly property real inputHeight: height * 0.032
    readonly property real inputWidth: width * 0.16
    readonly property var boldAxes: ({
            wght: 700
        })
    readonly property int gap: 8
    readonly property real cardHeight: inputHeight * 2 + gap
    readonly property int maxGroups: 5
    readonly property var allGroups: {
        const groups = new Map();
        for (const n of Notifs.notClosed) {
            const group = groups.get(n.appName);
            const critical = n.urgency === NotificationUrgency.Critical;
            if (!group) {
                groups.set(n.appName, {
                    app: n.appName,
                    latest: n,
                    count: 1,
                    critical
                });
                continue;
            }
            group.count++;
            group.critical = group.critical || critical;
        }
        return [...groups.values()];
    }
    readonly property var notifGroups: allGroups.slice(0, maxGroups)
    readonly property int hiddenGroups: allGroups.length - notifGroups.length
    property string armed

    function login(): void {
        if (!pam.buffer || pam.passwd.active || pam.state === Pam.MaxTries)
            return;
        pam.lockMessage = "";
        pam.passwd.start();
    }

    function handleMediaKey(event: KeyEvent): bool {
        const key = [previousKey, playKey, nextKey].find(k => k.key === event.key);
        if (!key || !Players.active)
            return false;
        if (key.enabled && !event.isAutoRepeat)
            key.clicked();
        return true;
    }

    contentItem.Config.screen: screen?.name ?? ""
    contentItem.Tokens.screen: screen?.name ?? ""

    color: "#1e1e2e"

    Connections {
        function onUnlock(): void {
            root.lock.locked = false;
        }

        target: root.lock
    }

    FontLoader {
        source: Quickshell.shellPath("assets/fonts/NotoSans.ttf")
    }

    StateMessage {
        id: messages

        visible: false
        pam: root.pam
    }

    Timer {
        id: disarm

        interval: 3000
        onTriggered: root.armed = ""
    }

    Timer {
        interval: 900000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: Weather.reload()
    }

    Image {
        anchors.fill: parent
        source: Quickshell.shellPath("assets/backgrounds/wall.png")
        fillMode: Image.PreserveAspectCrop
        mipmap: true
    }

    FocusScope {
        anchors.fill: parent
        anchors.margins: 50
        focus: true

        Keys.onPressed: event => {
            if (!root.handleMediaKey(event))
                root.pam.handleKey(event);
        }

        Column {
            visible: !!Weather.cc
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.margins: 10

            Row {
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: 16

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: Weather.icon
                    color: "#cba6f7"
                    font.family: "Material Symbols Rounded"
                    font.pointSize: 60
                }

                Label {
                    text: Weather.temp
                    font.pointSize: 72
                }
            }

            Label {
                anchors.horizontalCenter: parent.horizontalCenter
                text: `${Weather.description}, feels like ${Weather.feelsLike}`
                font.pointSize: 24
            }
        }

        Column {
            id: clock

            anchors.top: parent.top
            anchors.right: parent.right
            anchors.margins: 10

            Label {
                anchors.horizontalCenter: parent.horizontalCenter
                text: Time.format("hh:mm")
                font.pointSize: 72
            }

            Label {
                anchors.horizontalCenter: parent.horizontalCenter
                text: Time.format("dddd, d MMMM yyyy")
                font.pointSize: 24
            }
        }

        Column {
            anchors.top: panel.top
            anchors.horizontalCenter: clock.horizontalCenter
            spacing: root.gap

            Repeater {
                model: Config.lock.hideNotifs ? [] : root.notifGroups

                Card {
                    required property var modelData

                    alert: modelData.critical
                    title: modelData.latest.summary || modelData.app
                    detail: modelData.count > 1 ? `${modelData.app}, ${modelData.count} notifications` : modelData.app
                }
            }

            Field {
                visible: !Config.lock.hideNotifs && root.hiddenGroups > 0
                ink: "#a6adc8"
                text: root.hiddenGroups > 1 ? `${root.hiddenGroups} more apps` : "1 more app"
            }
        }

        Column {
            visible: !!Players.active
            anchors.top: panel.bottom
            anchors.topMargin: root.cardHeight + root.gap * 2
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: root.gap

            Card {
                title: Players.active?.trackTitle || "Unknown track"
                detail: Players.active?.trackArtist ?? ""
            }

            Row {
                id: controls

                readonly property real keyWidth: (width - spacing * 2) / 3

                width: parent.width
                spacing: root.gap

                MediaKey {
                    id: previousKey

                    key: Qt.Key_Left
                    text: "skip_previous"
                    enabled: Players.active?.canGoPrevious ?? false
                    onClicked: Players.active?.previous()
                }

                MediaKey {
                    id: playKey

                    key: Qt.Key_Down
                    text: Players.active?.isPlaying ? "pause" : "play_arrow"
                    enabled: Players.active?.canTogglePlaying ?? false
                    onClicked: Players.active?.togglePlaying()
                }

                MediaKey {
                    id: nextKey

                    key: Qt.Key_Right
                    text: "skip_next"
                    enabled: Players.active?.canGoNext ?? false
                    onClicked: Players.active?.next()
                }
            }
        }

        Column {
            anchors.bottom: parent.bottom
            anchors.left: parent.left
            spacing: root.gap

            PowerKey {
                name: "power"
                verb: "poweroff"
                prompt: "Click again to power off"
            }

            PowerKey {
                name: "reboot"
                verb: "reboot"
                prompt: "Click again to restart"
            }

            PowerKey {
                name: "sleep"
                verb: "suspend"
            }
        }

        Column {
            id: panel

            anchors.centerIn: parent
            width: root.inputWidth
            spacing: root.gap

            Field {
                text: Quickshell.env("USER")
            }

            Field {
                readonly property string dots: "•".repeat(root.pam.buffer.length)

                ink: root.pam.buffer ? "#cdd6f4" : "#7f849c"
                color: "#45475a"
                text: root.pam.passwd.active ? "Checking" : dots || "Password"
            }

            Field {
                ink: "#11111b"
                color: loginArea.containsMouse ? "#a6adc8" : "#cba6f7"
                text: "Login"

                MouseArea {
                    id: loginArea

                    anchors.fill: parent
                    hoverEnabled: true
                    onClicked: root.login()
                }
            }
        }

        Text {
            anchors.top: panel.bottom
            anchors.topMargin: 16
            anchors.horizontalCenter: parent.horizontalCenter
            width: root.inputWidth * 2
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            text: root.armed || messages.msg || (Hypr.capsLock ? "Caps lock is on" : "")
            color: "#f38ba8"
            font.family: "Noto Sans"
            font.pointSize: 9
            font.variableAxes: root.boldAxes
        }
    }

    component Label: Text {
        color: "#cdd6f4"
        textFormat: Text.PlainText
        font.family: "Noto Sans"
        font.pointSize: 9
    }

    component MediaKey: Field {
        id: mediaKey

        required property int key

        signal clicked

        width: controls.keyWidth
        family: "Material Symbols Rounded"
        pointSize: 15
        axes: ({
                FILL: 1
            })
        ink: enabled ? "#cdd6f4" : "#6c7086"
        color: mediaArea.containsMouse ? "#45475a" : "#313244"

        MouseArea {
            id: mediaArea

            anchors.fill: parent
            hoverEnabled: true
            onClicked: mediaKey.clicked()
        }
    }

    component Field: Rectangle {
        id: field

        property alias text: label.text
        property alias family: label.font.family
        property alias pointSize: label.font.pointSize
        property alias axes: label.font.variableAxes
        property color ink: "#cdd6f4"

        width: root.inputWidth
        height: root.inputHeight
        radius: 3
        color: "#313244"

        Behavior on color {
            ColorAnimation {
                duration: 300
            }
        }

        Text {
            id: label

            anchors.fill: parent
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
            textFormat: Text.PlainText
            renderType: Text.NativeRendering
            color: field.ink
            font.family: "Noto Sans"
            font.pointSize: 9
            font.variableAxes: root.boldAxes
        }
    }

    component Card: Rectangle {
        id: card

        property string title
        property string detail
        property bool alert

        width: root.inputWidth
        height: root.cardHeight
        radius: 3
        color: alert ? "#f38ba8" : "#313244"

        Column {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.margins: 12

            Label {
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                maximumLineCount: 2
                elide: Text.ElideRight
                text: card.title.replace(/\s+/g, " ")
                color: card.alert ? "#11111b" : "#cdd6f4"
                font.variableAxes: root.boldAxes
            }

            Label {
                visible: !!text
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                elide: Text.ElideRight
                text: card.detail.replace(/\s+/g, " ")
                color: card.alert ? "#11111b" : "#a6adc8"
            }
        }
    }

    component PowerKey: Button {
        id: key

        required property string name
        required property string verb
        property string prompt

        width: root.inputHeight
        height: root.inputHeight
        focusPolicy: Qt.NoFocus
        hoverEnabled: true
        icon.source: Quickshell.shellPath(`assets/icons/${name}.svg`)
        icon.width: width
        icon.height: height
        icon.color: "#11111b"

        background: Rectangle {
            radius: 3
            color: key.hovered || (key.prompt && root.armed === key.prompt) ? "#f5e0dc" : "#f38ba8"

            Behavior on color {
                ColorAnimation {
                    duration: 300
                }
            }
        }

        onClicked: {
            if (prompt && root.armed !== prompt) {
                root.armed = prompt;
                disarm.restart();
                return;
            }
            root.armed = "";
            Quickshell.execDetached(["systemctl", verb]);
        }
    }
}

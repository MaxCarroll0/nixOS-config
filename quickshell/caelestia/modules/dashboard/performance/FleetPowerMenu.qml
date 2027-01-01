pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Caelestia.Config
import qs.components
import qs.components.effects
import qs.services
import qs.modules.drawers

MouseArea {
    id: root

    required property FleetModel fleet
    required property Item map
    property var placeOf: name => null
    property var upOf: name => false
    property string target: ""
    property string confirming: ""
    property string status: ""
    property bool failed: false
    property string self: ""
    readonly property real gap: 22
    readonly property bool guest: target in fleet.guests
    readonly property bool online: target !== "" && upOf(target)
    readonly property bool wakeable: guest || Object.values(fleet.wakes ?? {}).some(list => (list ?? []).includes(target))
    readonly property bool forceable: Object.values(fleet.forces ?? {}).some(list => (list ?? []).includes(target))
    readonly property bool canSleep:fleet.sleepVerbs[target] !== "poweroff"
    readonly property string shown: target === "" ? "" : fleet.displayName(target)
    readonly property var actions: target === "" ? [] : [
        {
            verb: "wake",
            label: "Wake",
            icon: "power",
            describe: guest ? "Start or resume the VM, waking its host first" : "Wake-on-LAN, then wait until it answers",
            enabled: !online && wakeable,
            why: online ? "already online" : "no wake path for this machine"
        },
        {
            verb: "sleep",
            label: "Sleep",
            icon: "bedtime",
            describe: guest ? "Pause the VM; Wake resumes it" : "Suspend to RAM; Wake resumes it",
            enabled: online && canSleep,
            why: canSleep ? "offline" : "this machine has no sleep state",
            hidden: !canSleep
        },
        {
            verb: "reboot",
            label: "Reboot",
            icon: "restart_alt",
            describe: guest ? "Restart the guest OS" : "Restart now, dropping sessions and builds",
            enabled: online,
            why: "offline",
            confirm: "reboot"
        },
        {
            verb: "force-reboot",
            label: "Force reboot",
            icon: "electric_bolt",
            describe: "Cut power from the waker, then boot; for a hung machine",
            enabled: true,
            why: "",
            confirm: "force reboot",
            hidden: !forceable
        },
        {
            verb: "shutdown",
            label: "Shut down",
            icon: "power_settings_new",
            describe: wakeable ? (guest ? "Stop the VM; Wake starts it" : "Power off; Wake boots it") : "Power off; needs the power button to return",
            enabled: online,
            why: "offline",
            confirm: "shut down"
        }
    ].filter(action => !action.hidden).concat(parityActions, cancels)
    readonly property var parityActions: {
        if (!fleet.parityHosts.includes(target))
            return [];
        const entry = fleet.parity[target];
        const syncing = entry?.running > 0;
        const why = syncing ? fleet.parityText(target) : entry ? `offline, ${fleet.parityText(target)}` : "offline";
        if (fleet.parityPending(target))
            return [
                {
                    verb: "approve-parity",
                    label: "Approve parity sync",
                    icon: "gpp_maybe",
                    describe: `${entry.removed} files removed, ${entry.updated} changed; ${fleet.parityText(target)}. Parity cannot restore them once synced`,
                    enabled: online && !syncing,
                    why: why,
                    confirm: "approve and sync"
                }
            ];
        return [
            {
                verb: "sync-parity",
                label: "Sync parity",
                icon: "shield",
                describe: fleet.parityText(target),
                enabled: online && !syncing,
                why: why
            }
        ];
    }
    readonly property var cancels: {
        const invocations = {};
        for (const build of fleet.current.builds ?? []) {
            if (build.origin !== target || !build.pid || build.phase === "done" || build.phase === "failed")
                continue;
            const entry = invocations[build.invocation] ?? (invocations[build.invocation] = {
                    pid: build.pid,
                    packages: []
                });
            if (build.package && !entry.packages.includes(build.package))
                entry.packages.push(build.package);
        }
        return Object.entries(invocations).map(([invocation, entry]) => ({
                    verb: "cancel",
                    key: `cancel:${invocation}`,
                    args: [entry.pid],
                    label: "Cancel build",
                    icon: "cancel",
                    describe: entry.packages.length ? entry.packages.join(", ") : "nix invocation " + entry.pid,
                    enabled: true,
                    why: "",
                    confirm: "cancel this build"
                }));
    }

    function open(name: string): void {
        confirming = "";
        target = name;
        Qt.callLater(place);
    }

    function close(): void {
        target = "";
        confirming = "";
    }

    function place(): void {
        const at = placeOf(target);
        if (!at)
            return;
        const point = map.mapToItem(root, at.x, at.y);
        const bounds = map.mapToItem(root, 0, 0, map.width, map.height);
        const right = point.x + gap;
        card.x = right + card.width <= bounds.x + bounds.width ? right : Math.max(bounds.x, point.x - gap - card.width);
        card.y = Math.max(bounds.y + 4, Math.min(point.y - card.height / 2, bounds.y + bounds.height - card.height - 4));
    }

    function run(action: var): void {
        const key = action.key ?? action.verb;
        if (action.confirm && confirming !== key) {
            confirming = key;
            confirmReset.restart();
            return;
        }
        powerAction.label = `${action.label} ${shown}`;
        status = `${action.label} ${shown}...`;
        failed = false;
        powerAction.stderrText = "";
        statusClear.stop();
        powerAction.command = ["fleet-power", action.verb, target].concat(action.args ?? []);
        powerAction.running = true;
        close();
    }

    parent: {
        const win = QsWindow.window;
        const contentWin = win as ContentWindow;
        return contentWin ? contentWin.interactionWrapper : (win as QsWindow)?.contentItem ?? null;
    }
    anchors.fill: parent
    z: 100
    enabled: target !== ""
    acceptedButtons: Qt.LeftButton | Qt.RightButton
    onPressed: close()

    FileView {
        path: "/proc/sys/kernel/hostname"
        onLoaded: root.self = text().trim()
    }

    Process {
        id: powerAction

        property string label: ""
        property string stderrText: ""

        stderr: StdioCollector {
            onStreamFinished: powerAction.stderrText = text.trim()
        }
        onExited: code => {
            root.failed = code !== 0;
            root.status = code === 0 ? `${powerAction.label}: done` : `${powerAction.label} failed${powerAction.stderrText ? ": " + powerAction.stderrText.split("\n").pop() : ""}`;
            statusClear.restart();
        }
    }

    Timer {
        id: statusClear

        interval: 8000
        onTriggered: root.status = ""
    }

    Timer {
        id: confirmReset

        interval: 4000
        onTriggered: root.confirming = ""
    }

    Elevation {
        anchors.fill: card
        radius: card.radius
        level: 2
        visible: card.visible
    }

    StyledRect {
        id: card

        visible: root.target !== ""
        width: 360
        height: column.implicitHeight + Tokens.padding.medium * 2
        radius: Tokens.rounding.large
        color: Colours.palette.m3surfaceContainer
        onHeightChanged: if (visible)
            root.place()

        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            hoverEnabled: true
        }

        ColumnLayout {
            id: column

            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Tokens.padding.medium
            spacing: Tokens.spacing.small

            RowLayout {
                Layout.fillWidth: true
                Layout.leftMargin: Tokens.padding.small
                Layout.rightMargin: Tokens.padding.small
                spacing: Tokens.spacing.small

                StyledRect {
                    implicitWidth: 10
                    implicitHeight: 10
                    radius: 5
                    color: root.online ? Colours.palette.m3primary : Colours.palette.m3outline
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0

                    StyledText {
                        Layout.fillWidth: true
                        text: root.shown + (root.target === root.self ? " (this machine)" : "") + (root.guest ? " (VM)" : "")
                        font: Tokens.font.title.small
                        elide: Text.ElideRight
                    }

                    StyledText {
                        Layout.fillWidth: true
                        readonly property string sleepLine: root.fleet.sleepText(root.target)
                        text: (root.online ? "online" : "offline") + (root.online && sleepLine ? `, ${sleepLine}` : "")
                        font: Tokens.font.body.small
                        color: Colours.palette.m3onSurfaceVariant
                        elide: Text.ElideRight
                    }
                }
            }

            StyledRect {
                Layout.fillWidth: true
                Layout.topMargin: Tokens.spacing.small / 2
                implicitHeight: 1
                color: Colours.palette.m3outlineVariant
            }

            Repeater {
                model: root.actions

                StyledRect {
                    id: row

                    required property var modelData
                    readonly property bool armed: root.confirming === (modelData.key ?? modelData.verb)
                    readonly property bool usable: modelData.enabled && !powerAction.running

                    Layout.fillWidth: true
                    implicitHeight: rowLayout.implicitHeight + Tokens.padding.small * 2
                    radius: Tokens.rounding.medium
                    color: armed ? Colours.palette.m3errorContainer : "transparent"
                    opacity: usable ? 1 : 0.45

                    StateLayer {
                        radius: row.radius
                        color: row.armed ? Colours.palette.m3onErrorContainer : Colours.palette.m3onSurface
                        disabled: !row.usable
                        onClicked: root.run(row.modelData)
                    }

                    RowLayout {
                        id: rowLayout

                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.leftMargin: Tokens.padding.small
                        anchors.rightMargin: Tokens.padding.small
                        spacing: Tokens.spacing.medium

                        StyledRect {
                            implicitWidth: 36
                            implicitHeight: 36
                            radius: 18
                            color: row.armed ? Colours.palette.m3error : row.modelData.confirm ? Colours.palette.m3tertiaryContainer : Colours.palette.m3secondaryContainer

                            MaterialIcon {
                                anchors.centerIn: parent
                                text: row.modelData.icon
                                color: row.armed ? Colours.palette.m3onError : row.modelData.confirm ? Colours.palette.m3onTertiaryContainer : Colours.palette.m3onSecondaryContainer
                            }
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 0

                            StyledText {
                                Layout.fillWidth: true
                                text: row.armed ? `Click again to ${row.modelData.confirm}` : row.modelData.label
                                font: Tokens.font.body.medium
                                color: row.armed ? Colours.palette.m3onErrorContainer : Colours.palette.m3onSurface
                                elide: Text.ElideRight
                            }

                            StyledText {
                                Layout.fillWidth: true
                                text: row.modelData.enabled ? row.modelData.describe : `Unavailable: ${row.modelData.why}`
                                font: Tokens.font.body.small
                                color: row.armed ? Colours.palette.m3onErrorContainer : Colours.palette.m3onSurfaceVariant
                                wrapMode: Text.WordWrap
                            }
                        }
                    }
                }
            }
        }
    }

    StyledRect {
        id: toast

        parent: root.map
        z: 50
        visible: root.status !== ""
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Tokens.padding.medium
        implicitWidth: Math.min(toastRow.implicitWidth + Tokens.padding.medium * 2, parent.width - 16)
        implicitHeight: toastRow.implicitHeight + Tokens.padding.small * 2
        radius: height / 2
        color: root.failed ? Colours.palette.m3errorContainer : Colours.palette.m3inverseSurface

        RowLayout {
            id: toastRow

            anchors.centerIn: parent
            width: Math.min(implicitWidth, toast.width - Tokens.padding.medium * 2)
            spacing: Tokens.spacing.small

            MaterialIcon {
                text: powerAction.running ? "progress_activity" : root.failed ? "error" : "check_circle"
                color: root.failed ? Colours.palette.m3onErrorContainer : Colours.palette.m3inverseOnSurface
            }

            StyledText {
                Layout.fillWidth: true
                text: root.status
                font: Tokens.font.body.small
                color: root.failed ? Colours.palette.m3onErrorContainer : Colours.palette.m3inverseOnSurface
                elide: Text.ElideRight
            }
        }
    }
}

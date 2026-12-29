pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import Caelestia.Config
import qs.components
import qs.components.controls
import qs.services

Item {
    id: root

    readonly property font mono: Tokens.font.mono.small
    readonly property font monoBold: Tokens.font.mono.builders.small.weight(Font.Bold).build()
    readonly property real ch: metrics.advanceWidth / 10
    readonly property color dim: Colours.palette.m3outline
    readonly property var gridHours: [8, 10, 12, 14, 16, 18, 20]
    readonly property var timed: Agenda.today.filter(i => i.time !== "")
    readonly property var untimed: Agenda.today.filter(i => i.time === "")
    readonly property var grid: {
        if (timed.length === 0)
            return [];
        const taken = timed.map(i => i.time);
        const lines = gridHours.map(h => `${String(h).padStart(2, "0")}:00`).filter(t => !taken.includes(t)).map(time => ({
                    time,
                    rule: "grid"
                }));
        const now = {
            time: Qt.formatTime(new Date(), "HH:mm"),
            rule: "now"
        };
        return [...timed, ...lines, now].sort((a, b) => a.time.localeCompare(b.time));
    }

    function week(date: date): int {
        const d = new Date(date.getFullYear(), date.getMonth(), date.getDate());
        d.setDate(d.getDate() + 3 - (d.getDay() + 6) % 7);
        const first = new Date(d.getFullYear(), 0, 4);
        return 1 + Math.round(((d - first) / 86400000 - 3 + (first.getDay() + 6) % 7) / 7);
    }

    function keywordColour(todo: string): color {
        if (todo === "DONE" || todo === "CANCELLED")
            return Colours.palette.m3secondary;
        if (todo === "NEXT")
            return Colours.palette.m3primary;
        if (todo === "WAITING")
            return Colours.palette.m3tertiary;
        return Colours.palette.m3error;
    }

    implicitWidth: 940
    implicitHeight: layout.implicitHeight + Tokens.padding.medium * 2

    Component.onCompleted: Agenda.refresh()

    Connections {
        target: Agenda

        function onLeft(buffer: string): void {
            ShellState.forActive().dashboard = false;
            if (buffer)
                Quickshell.execDetached(["liana-window", "focus", buffer]);
        }
    }

    TextMetrics {
        id: metrics

        font: root.mono
        text: "0000000000"
    }

    ColumnLayout {
        id: layout

        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: Tokens.padding.medium
        spacing: Tokens.spacing.small

        RowLayout {
            Layout.fillWidth: true
            spacing: root.ch

            Mono {
                text: `Day-agenda (W${root.week(new Date())}):`
                color: root.dim
            }

            Item {
                Layout.fillWidth: true
            }

            Mono {
                text: "sort:"
                color: root.dim
            }

            Repeater {
                model: Agenda.sorts

                Link {
                    required property var modelData

                    text: modelData.label.toLowerCase()
                    onClicked: Agenda.act({
                        do: "sort",
                        id: modelData.id
                    })
                }
            }
        }

        Mono {
            text: new Date().toLocaleDateString(Qt.locale(), "dddd   d MMMM yyyy")
            color: Colours.palette.m3primary
            font: root.monoBold
        }

        Mono {
            visible: Agenda.old
            text: `Emacs is not answering. As of ${Agenda.updated}.`
            color: Colours.palette.m3error
        }

        Flickable {
            Layout.fillWidth: true
            implicitHeight: Math.min(620, lines.implicitHeight)
            contentHeight: lines.implicitHeight
            boundsBehavior: Flickable.StopAtBounds
            clip: true
            opacity: Agenda.old ? 0.6 : 1

            ColumnLayout {
                id: lines

                width: parent.width
                spacing: 0

                Repeater {
                    model: root.grid

                    Loader {
                        id: gridLine

                        required property var modelData

                        Layout.fillWidth: true
                        sourceComponent: modelData.rule ? ruleLine : taskLine

                        Component {
                            id: ruleLine

                            Rule {
                                entry: gridLine.modelData
                            }
                        }

                        Component {
                            id: taskLine

                            Task {
                                modelData: gridLine.modelData
                            }
                        }
                    }
                }

                Repeater {
                    model: root.untimed

                    Task {}
                }

                Mono {
                    Layout.leftMargin: root.ch * 2
                    visible: Agenda.today.length === 0
                    text: Agenda.data ? "Nothing planned for today." : "Waiting for Emacs."
                    color: root.dim
                }

                Repeater {
                    model: Agenda.groups

                    ColumnLayout {
                        id: group

                        required property var modelData
                        readonly property bool folded: Agenda.folded(modelData)

                        Layout.fillWidth: true
                        spacing: 0

                        Heading {
                            text: `${group.folded ? "▸" : "▾"} ${group.modelData.name} (${group.modelData.items.length})`

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: Agenda.fold(group.modelData)
                            }
                        }

                        Repeater {
                            model: group.folded ? [] : group.modelData.items

                            Task {
                                grouped: !["Next", "Someday"].includes(group.modelData.name)
                            }
                        }
                    }
                }

                Heading {
                    visible: (Agenda.results?.session ?? "") !== ""
                    text: Agenda.results?.error || (Agenda.results?.status === "running" ? "Claude is thinking..." : "Suggestions")

                    Link {
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        visible: Agenda.results?.status !== "running"
                        text: "open as chat"
                        onClicked: Agenda.act({
                            do: "chat",
                            id: Agenda.results.session
                        })
                    }
                }

                Repeater {
                    model: Agenda.results?.items ?? []

                    Line {
                        id: suggestion

                        required property var modelData

                        category: "claude"

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 0

                            Mono {
                                Layout.fillWidth: true
                                text: suggestion.modelData.text
                                wrapMode: Text.WordWrap
                            }

                            Mono {
                                Layout.fillWidth: true
                                visible: text !== ""
                                text: suggestion.modelData.reason
                                color: root.dim
                                wrapMode: Text.WordWrap
                            }
                        }
                    }
                }
            }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.topMargin: Tokens.spacing.small
            implicitHeight: 1
            color: Colours.palette.m3outlineVariant
        }

        Flow {
            Layout.fillWidth: true
            spacing: root.ch * 2

            Repeater {
                model: Agenda.buttons

                Row {
                    id: action

                    required property var modelData

                    spacing: root.ch / 2

                    Link {
                        text: action.modelData.label
                        onClicked: Agenda.act({
                            do: "button",
                            id: action.modelData.id
                        })
                    }

                    Link {
                        text: "✦"
                        color: hovered ? Colours.palette.m3primary : root.dim
                        onClicked: Agenda.act({
                            do: "skill",
                            id: action.modelData.id
                        })
                    }
                }
            }
        }

        Mono {
            Layout.fillWidth: true
            visible: Agenda.message !== ""
            text: Agenda.message
            color: root.dim
            wrapMode: Text.WordWrap
        }
    }

    component Mono: StyledText {
        font: root.mono
    }

    component Link: Mono {
        id: link

        readonly property bool hovered: area.containsMouse

        signal clicked

        color: hovered ? Colours.palette.m3primary : Colours.palette.m3onSurfaceVariant

        MouseArea {
            id: area

            anchors.fill: parent
            anchors.margins: -3
            hoverEnabled: true
            enabled: !Agenda.busy
            cursorShape: Qt.PointingHandCursor
            onClicked: link.clicked()
        }
    }

    component Heading: Item {
        id: heading

        property alias text: label.text

        Layout.fillWidth: true
        implicitHeight: label.implicitHeight + Tokens.padding.medium

        Mono {
            id: label

            anchors.left: parent.left
            anchors.bottom: parent.bottom
            color: Colours.palette.m3primary
            font: root.monoBold
        }
    }

    component Line: Rectangle {
        id: line

        property string category
        property bool grouped
        property bool lit
        default property alias content: row.data

        Layout.fillWidth: true
        implicitHeight: row.implicitHeight + 6
        radius: Tokens.rounding.small / 2
        color: lit ? Colours.palette.m3surfaceContainerHighest : "transparent"

        RowLayout {
            id: row

            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.leftMargin: root.ch * 2
            anchors.rightMargin: root.ch
            spacing: root.ch

            Mono {
                visible: !line.grouped
                Layout.preferredWidth: root.ch * 11
                Layout.alignment: Qt.AlignTop
                text: line.category ? `${line.category}:` : ""
                color: root.dim
                elide: Text.ElideRight
            }
        }
    }

    component Rule: Line {
        id: rule

        required property var entry
        readonly property bool now: entry.rule === "now"

        Mono {
            Layout.preferredWidth: root.ch * 12
            text: rule.entry.time
            color: rule.now ? Colours.palette.m3primary : root.dim
        }

        Mono {
            visible: rule.now
            text: "now"
            color: Colours.palette.m3primary
        }

        Rectangle {
            Layout.fillWidth: true
            implicitHeight: 1
            color: rule.now ? Colours.palette.m3primary : Colours.palette.m3outlineVariant
        }
    }

    component Task: Line {
        id: task

        required property var modelData
        readonly property bool due: !modelData.done && modelData.type.includes("deadline") && !modelData.type.startsWith("upcoming")

        category: modelData.category
        lit: hover.hovered
        opacity: modelData.done ? 0.5 : 1

        HoverHandler {
            id: hover
        }

        Mono {
            visible: !task.grouped || text !== ""
            Layout.preferredWidth: root.ch * 12
            text: task.modelData.time || task.modelData.extra
            color: task.due ? Colours.palette.m3error : Colours.palette.m3onSurfaceVariant
            elide: Text.ElideRight
        }

        Link {
            visible: task.modelData.todo !== ""
            text: task.modelData.todo
            color: root.keywordColour(task.modelData.todo)
            font: root.monoBold
            onClicked: Agenda.tick(task.modelData)
        }

        Mono {
            visible: task.modelData.priority !== ""
            text: `[#${task.modelData.priority}]`
            color: task.modelData.priority === "A" ? Colours.palette.m3error : root.dim
        }

        Link {
            Layout.fillWidth: true
            text: task.modelData.title
            color: hovered ? Colours.palette.m3primary : task.due ? Colours.palette.m3error : Colours.palette.m3onSurface
            elide: Text.ElideRight
            onClicked: Agenda.visit(task.modelData)
        }

        Link {
            visible: hover.hovered && task.modelData.todo !== ""
            text: task.modelData.done ? "[reopen]" : "[done]"
            onClicked: Agenda.tick(task.modelData)
        }

        Link {
            visible: hover.hovered && task.modelData.todo !== "" && !task.modelData.done
            text: "[tomorrow]"
            onClicked: Agenda.defer(task.modelData)
        }

        Mono {
            visible: task.modelData.worked !== ""
            text: task.modelData.worked === "0:00" ? "worked on" : `worked ${task.modelData.worked}`
            color: Colours.palette.m3secondary
        }

        Mono {
            visible: !hover.hovered && task.modelData.effort !== ""
            text: task.modelData.effort
            color: root.dim
        }

        Mono {
            visible: !hover.hovered && task.modelData.tags.length > 0
            text: `:${task.modelData.tags.join(":")}:`
            color: Colours.palette.m3tertiary
        }
    }
}

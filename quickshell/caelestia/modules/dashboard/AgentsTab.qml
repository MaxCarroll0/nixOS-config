pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import Caelestia.Config
import qs.components
import qs.components.controls
import qs.services
import qs.modules.dashboard.performance

Item {
    id: root

    readonly property real paneWidth: 940
    readonly property real sideWidth: 290
    readonly property real controlHeight: 30
    readonly property bool narrowed: Object.keys(agents.filters).length > 0 || agents.day !== ""
    property alias agents: agents

    implicitWidth: paneWidth
    implicitHeight: layout.implicitHeight
    focus: true

    AgentsModel {
        id: agents

        active: root.visible
        month: bar.month
    }

    component Choice: StyledText {
        id: choice

        property bool selected
        property bool available: true
        signal picked

        font: selected ? Tokens.font.body.builders.small.weight(Font.Bold).build() : Tokens.font.body.small
        color: !available ? Colours.palette.m3outlineVariant : selected ? Colours.palette.m3onSurface : Colours.palette.m3primary

        Rectangle {
            visible: choice.selected
            anchors.top: parent.bottom
            width: parent.width
            height: 2
            color: Colours.palette.m3primary
        }

        MouseArea {
            anchors.fill: parent
            anchors.margins: -4
            enabled: choice.available
            cursorShape: Qt.PointingHandCursor
            onClicked: choice.picked()
        }
    }

    component Caption: StyledText {
        font: Tokens.font.body.small
        color: Colours.palette.m3onSurfaceVariant
    }

    ColumnLayout {
        id: layout

        width: root.paneWidth
        spacing: Tokens.spacing.medium

        RowLayout {
            Layout.fillWidth: true
            spacing: Tokens.spacing.large * 2

            ColumnLayout {
                Layout.alignment: Qt.AlignVCenter
                spacing: 0

                StyledText {
                    text: agents.error && agents.rows.length === 0 ? "–" : agents.format(agents.total)
                    font: Tokens.font.headline.medium
                }

                Caption {
                    color: agents.error ? Colours.palette.m3error : Colours.palette.m3onSurfaceVariant
                    text: {
                        if (agents.error)
                            return agents.error;
                        if (!agents.piUp)
                            return "pi is off: the last 7 days only";
                        const period = agents.day ? "this day" : agents.days === 1 ? "last 24 hours" : `last ${agents.days} days`;
                        if (agents.since > agents.span[0])
                            return `since ${new Date(agents.since * 1000).toLocaleString(Qt.locale(), "ddd d MMM, HH:mm")}`;
                        const change = agents.before > 0 ? Math.round((agents.total / agents.before - 1) * 100) : NaN;
                        return isNaN(change) ? period : `${period}, ${change >= 0 ? "+" : "−"}${Math.abs(change)}%`;
                    }
                }
            }

            Item {
                Layout.fillWidth: true
            }

            ColumnLayout {
                spacing: Tokens.spacing.small

                Repeater {
                    model: [...new Set(agents.limits.map(entry => entry.account))]

                    RowLayout {
                        id: account

                        required property string modelData

                        spacing: Tokens.spacing.large

                        Caption {
                            text: `Account ${account.modelData}`
                        }

                        Repeater {
                            model: agents.limits.filter(entry => entry.account === account.modelData)

                            ColumnLayout {
                                id: limit

                                required property var modelData
                                readonly property bool passed: modelData.resets > 0 && modelData.resets <= agents.now
                                readonly property bool old: agents.now - modelData.read > 6 * 3600
                                readonly property real used: passed ? 0 : modelData.used

                                Layout.preferredWidth: 180
                                opacity: old ? 0.5 : 1
                                spacing: 3

                                RowLayout {
                                    Layout.fillWidth: true

                                    Caption {
                                        Layout.fillWidth: true
                                        text: `${agents.windowNames[limit.modelData.window] ?? limit.modelData.window} ${Math.round(limit.used * 100)}%`
                                        color: limit.used >= 0.9 ? Colours.palette.m3error : Colours.palette.m3onSurface
                                    }

                                    Caption {
                                        text: limit.passed ? "reset" : limit.modelData.resets ? `resets ${agents.countdown(limit.modelData.resets - agents.now)}` : ""
                                    }
                                }

                                Rectangle {
                                    Layout.fillWidth: true
                                    implicitHeight: 3
                                    radius: 2
                                    color: Qt.alpha(fill.color, 0.25)

                                    Rectangle {
                                        id: fill

                                        width: parent.width * Math.min(1, limit.used)
                                        height: parent.height
                                        radius: 2
                                        color: limit.used >= 0.9 ? Colours.palette.m3error : Colours.palette.m3primary
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        Caption {
            objectName: "uncounted"
            visible: agents.uncounted > 0
            text: `${agents.uncounted} ${agents.uncounted === 1 ? "agent" : "agents"} started before tracking, not counted until respawned.`
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: root.controlHeight
            spacing: Tokens.spacing.medium

            Repeater {
                model: ["cost", "tokens", "time"]

                Choice {
                    required property string modelData

                    objectName: `measure ${modelData}`
                    text: agents.measures[modelData].label
                    selected: agents.measure === modelData
                    onPicked: agents.measure = modelData
                }
            }

            StyledSwitch {
                objectName: "tool time"
                visible: agents.measure === "time"
                checked: agents.toolTime
                onToggled: agents.toolTime = checked
            }

            Caption {
                visible: agents.measure === "time"
                text: "with tools"
            }

            Item {
                Layout.fillWidth: true
            }

            Choice {
                id: grouping

                objectName: "grouping"
                text: `By ${agents.groups.find(entry => entry[0] === agents.group)[1].toLowerCase()} ▾`
                onPicked: menu.expanded = !menu.expanded

                Menu {
                    id: menu

                    objectName: "menu"
                    attachTo: grouping
                    items: choices.instances
                    active: items.find(item => item.value === agents.group) ?? null
                    onItemSelected: item => agents.group = item.value

                    Variants {
                        id: choices

                        model: agents.groups.filter(entry => agents.applies(entry[0]))

                        MenuItem {
                            required property var modelData

                            text: modelData[1]
                            value: modelData[0]
                        }
                    }
                }
            }

            Item {
                implicitWidth: Tokens.spacing.large
            }

            Repeater {
                model: [["24h", 1], ["7d", 7], ["30d", 30], ["90d", 90]]

                Choice {
                    required property var modelData

                    objectName: `range ${modelData[1]}`
                    text: modelData[0]
                    selected: !agents.day && agents.days === modelData[1]
                    onPicked: {
                        agents.day = "";
                        agents.days = modelData[1];
                    }
                }
            }
        }

        Flow {
            Layout.fillWidth: true
            visible: root.narrowed
            spacing: Tokens.spacing.small

            Repeater {
                model: (agents.day ? [["day", agents.day]] : []).concat(Object.keys(agents.filters).map(name => [name, agents.filters[name]]))

                StyledRect {
                    id: chip

                    required property var modelData
                    readonly property string dimension: modelData[0]
                    readonly property bool used: dimension === "day" || agents.applies(dimension)

                    objectName: `chip ${dimension}`
                    implicitWidth: chipRow.implicitWidth + Tokens.padding.medium * 2
                    implicitHeight: root.controlHeight
                    radius: Tokens.rounding.full
                    color: Colours.palette.m3secondaryContainer
                    opacity: used ? 1 : 0.5

                    RowLayout {
                        id: chipRow

                        anchors.centerIn: parent
                        spacing: Tokens.spacing.small

                        MaterialIcon {
                            visible: chip.dimension === "category" && chip.modelData[1].includes("/")
                            text: "arrow_upward"
                            color: Colours.palette.m3onSecondaryContainer

                            MouseArea {
                                objectName: "climb"
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: agents.climb()
                            }
                        }

                        StyledText {
                            text: {
                                if (chip.dimension === "day")
                                    return new Date(agents.span[0] * 1000).toLocaleDateString(Qt.locale(), "ddd d MMMM");
                                const name = agents.groups.find(entry => entry[0] === chip.dimension)[1];
                                return `${name}: ${agents.shownValue(chip.dimension, chip.modelData[1])}${chip.used ? "" : ` (not in ${agents.measures[agents.measure].label})`}`;
                            }
                            font: Tokens.font.body.small
                            color: Colours.palette.m3onSecondaryContainer
                        }

                        MaterialIcon {
                            text: "close"
                            color: Colours.palette.m3onSecondaryContainer

                            MouseArea {
                                objectName: "remove"
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: chip.dimension === "day" ? agents.day = "" : agents.unfilter(chip.dimension)
                            }
                        }
                    }
                }
            }

            Choice {
                objectName: "clear"
                visible: root.narrowed
                height: root.controlHeight
                verticalAlignment: Text.AlignVCenter
                text: "Clear all"
                onPicked: {
                    agents.day = "";
                    agents.filters = {};
                }
            }
        }

        AgentsGraph {
            id: graph

            objectName: "graph"
            Layout.fillWidth: true
            agents: agents
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Tokens.spacing.large * 2

            ColumnLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignTop
                spacing: 0

                RowLayout {
                    Layout.fillWidth: true
                    Layout.bottomMargin: Tokens.spacing.small
                    spacing: Tokens.spacing.small

                    Repeater {
                        model: [["name", agents.groups.find(entry => entry[0] === agents.group)[1], 0], ["value", agents.measures[agents.measure].label, 90], ["share", "Share", 60]]

                        Choice {
                            id: header

                            required property var modelData
                            readonly property bool sorted: agents.sortKey === modelData[0]

                            objectName: `sort ${modelData[0]}`
                            Layout.fillWidth: modelData[2] === 0
                            Layout.preferredWidth: modelData[2] || -1
                            horizontalAlignment: modelData[2] ? Text.AlignRight : Text.AlignLeft
                            text: `${modelData[1]}${sorted ? agents.sortDown ? " ↓" : " ↑" : ""}`
                            onPicked: agents.sortBy(modelData[0])
                        }
                    }
                }

                Item {
                    Layout.fillWidth: true
                    implicitHeight: calendarColumn.implicitHeight - 30

                    ListView {
                        id: list

                        objectName: "table"
                        anchors.fill: parent
                        clip: true
                        model: agents.table
                        boundsBehavior: Flickable.StopAtBounds

                        delegate: Item {
                            id: row

                            required property var modelData
                            readonly property string line: agents.lineOf(modelData.key)
                            readonly property bool off: agents.hidden[line] === true

                            objectName: `row ${modelData.key}`
                            width: list.width
                            height: 30

                            StyledRect {
                                anchors.fill: parent
                                radius: Tokens.rounding.small
                                color: Qt.alpha(Colours.palette.m3onSurface, hover.containsMouse && row.modelData.deeper ? 0.08 : 0)
                            }

                            RowLayout {
                                anchors.fill: parent
                                spacing: Tokens.spacing.small

                                Rectangle {
                                    objectName: "dot"
                                    implicitWidth: 10
                                    implicitHeight: 10
                                    radius: 5
                                    color: row.off ? "transparent" : agents.colourOf(row.modelData.key)
                                    border.width: 2
                                    border.color: agents.colourOf(row.modelData.key)
                                }

                                StyledText {
                                    Layout.fillWidth: true
                                    text: row.modelData.key
                                    elide: Text.ElideMiddle
                                    opacity: row.off ? 0.5 : 1
                                    font: Tokens.font.body.small
                                }

                                MaterialIcon {
                                    visible: row.modelData.deeper
                                    text: agents.group === "category" ? "chevron_right" : "filter_alt"
                                    color: Colours.palette.m3onSurfaceVariant
                                }

                                StyledText {
                                    Layout.preferredWidth: 90
                                    horizontalAlignment: Text.AlignRight
                                    text: agents.format(row.modelData.value)
                                    font: Tokens.font.mono.small
                                }

                                StyledText {
                                    Layout.preferredWidth: 60
                                    horizontalAlignment: Text.AlignRight
                                    text: `${(row.modelData.share * 100).toFixed(row.modelData.share < 0.1 ? 1 : 0)}%`
                                    font: Tokens.font.mono.small
                                }
                            }

                            MouseArea {
                                id: hover

                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: row.modelData.deeper || mouseX < 24 ? Qt.PointingHandCursor : Qt.ArrowCursor
                                onClicked: event => event.x < 24 ? agents.toggleHidden(row.line) : agents.pick(row.modelData.key)
                            }
                        }
                    }
                }
            }

            ColumnLayout {
                id: calendarColumn

                Layout.preferredWidth: root.sideWidth
                Layout.maximumWidth: root.sideWidth
                Layout.alignment: Qt.AlignTop
                spacing: Tokens.spacing.small

                MonthBar {
                    id: bar

                    objectName: "months"
                    Layout.fillWidth: true
                }

                MonthCalendar {
                    id: calendar

                    readonly property real peak: Math.max(0, ...cells.filter(cell => cell.inMonth).map(cell => agents.calendar[cell.key] ?? 0))

                    objectName: "calendar"
                    Layout.fillWidth: true
                    month: bar.month
                    today: agents.dateKey(agents.now)
                    cellHeight: 28
                    format: () => ""
                    strength: value => peak > 0 ? 0.08 + 0.5 * value / peak : 0
                    describe: cell => ({
                                total: agents.calendar[cell.key] ?? 0
                            })
                    onPicked: key => agents.day = agents.day === key ? "" : key
                }

                Binding {
                    target: calendar
                    property: "selected"
                    value: agents.day
                }
            }
        }
    }
}

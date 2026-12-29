pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Caelestia.Config
import qs.components
import qs.components.controls
import qs.services
import qs.modules.dashboard.performance

Item {
    id: root

    readonly property real paneWidth: 1160
    readonly property real sideWidth: 380
    readonly property real controlHeight: 34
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

    component Heading: StyledText {
        font: Tokens.font.body.builders.medium.weight(Font.Medium).build()
    }

    ColumnLayout {
        id: layout

        width: root.paneWidth
        spacing: Tokens.spacing.medium

        RowLayout {
            Layout.fillWidth: true
            spacing: Tokens.spacing.medium

            StyledText {
                text: "Agents"
                font: Tokens.font.title.small
                color: Colours.palette.m3primary
            }

            StyledText {
                text: agents.error ? agents.error : !agents.piUp ? "pi not answering: the last 7 days, from a standby" : agents.updatedAt ? `updated ${new Date(agents.updatedAt * 1000).toLocaleTimeString(Qt.locale(), "HH:mm")}` : "loading"
                font: Tokens.font.body.small
                color: agents.error ? Colours.palette.m3error : Colours.palette.m3onSurfaceVariant
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Tokens.spacing.large

            Repeater {
                model: [["Today", 0], ["7 days", 1], ["30 days", 2]]

                Card {
                    id: tile

                    required property var modelData
                    readonly property var value: kind => agents.overview[kind]?.[modelData[1]]

                    function show(kind: string): string {
                        const amount = value(kind);
                        return amount === undefined || isNaN(amount) ? "–" : agents.formatAs(kind, amount);
                    }

                    Layout.preferredWidth: 180
                    Layout.fillHeight: true
                    implicitHeight: figures.implicitHeight + Tokens.padding.medium * 2

                    ColumnLayout {
                        id: figures

                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.margins: Tokens.padding.medium
                        spacing: 0

                        Caption {
                            text: tile.modelData[0]
                        }

                        StyledText {
                            text: tile.show(agents.measure)
                            font: Tokens.font.title.medium
                        }

                        Repeater {
                            model: ["cost", "tokens", "time"].filter(kind => kind !== agents.measure)

                            Caption {
                                required property string modelData

                                text: modelData === "tokens" ? `${tile.show(modelData)} tokens` : tile.show(modelData)
                            }
                        }
                    }
                }
            }

            Card {
                Layout.fillWidth: true
                Layout.fillHeight: true
                implicitHeight: limitGrid.implicitHeight + Tokens.padding.medium * 2

                GridLayout {
                    id: limitGrid

                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.margins: Tokens.padding.medium
                    columns: 2
                    columnSpacing: Tokens.spacing.large
                    rowSpacing: Tokens.spacing.small

                    Repeater {
                        model: agents.limits

                        ColumnLayout {
                            id: limit

                            required property var modelData
                            readonly property bool passed: modelData.resets > 0 && modelData.resets <= agents.now
                            readonly property real age: agents.now - modelData.read
                            readonly property bool old: age > 6 * 3600
                            readonly property real used: passed ? 0 : modelData.used

                            Layout.fillWidth: true
                            Layout.preferredWidth: 1
                            opacity: old ? 0.6 : 1
                            spacing: 2

                            RowLayout {
                                Layout.fillWidth: true

                                StyledText {
                                    text: `Account ${limit.modelData.account}, ${(agents.windowNames[limit.modelData.window] ?? limit.modelData.window).toLowerCase()}`
                                    font: Tokens.font.body.small
                                }

                                Item {
                                    Layout.fillWidth: true
                                }

                                MaterialIcon {
                                    visible: limit.used >= 0.9
                                    text: "warning"
                                    color: Colours.palette.m3error
                                }

                                StyledText {
                                    text: limit.passed ? "reset" : `${Math.round(limit.used * 100)}%`
                                    font: Tokens.font.body.builders.small.weight(Font.Bold).build()
                                }
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                implicitHeight: 6
                                radius: 3
                                color: Qt.alpha(fill.color, 0.25)

                                Rectangle {
                                    id: fill

                                    width: parent.width * Math.min(1, limit.used)
                                    height: parent.height
                                    radius: 3
                                    color: limit.used >= 0.9 ? Colours.palette.m3error : Colours.palette.m3primary
                                }
                            }

                            Caption {
                                Layout.fillWidth: true
                                Layout.preferredWidth: 1
                                elide: Text.ElideRight
                                text: {
                                    const ago = seconds => `${agents.countdown(seconds).split(" ")[0]} ago`;
                                    const seen = limit.old ? `, read ${ago(limit.age)}` : "";
                                    if (limit.passed)
                                        return `reset ${ago(agents.now - limit.modelData.resets)}${seen}`;
                                    if (!limit.modelData.resets)
                                        return `not started${seen}`;
                                    const at = new Date(limit.modelData.resets * 1000);
                                    return `resets in ${agents.countdown(limit.modelData.resets - agents.now)}, ${at.toLocaleString(Qt.locale(), "ddd HH:mm")}${seen}`;
                                }
                            }
                        }
                    }

                    Caption {
                        visible: agents.limits.length === 0
                        text: agents.error ? "Usage limits could not be loaded." : agents.loading ? "Loading limits" : "Usage limits appear once a Claude session has been open."
                    }
                }
            }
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

            RowLayout {
                visible: agents.measure === "time"
                spacing: Tokens.spacing.small

                StyledSwitch {
                    objectName: "tool time"
                    checked: agents.toolTime
                    onToggled: agents.toolTime = checked
                }

                Caption {
                    text: "Include tool time"
                }
            }

            Item {
                Layout.fillWidth: true
            }

            Repeater {
                model: [["Hourly", false], ["Daily", true]]

                Choice {
                    required property var modelData

                    objectName: `step ${modelData[0]}`
                    visible: agents.days <= 7 && !agents.day
                    text: modelData[0]
                    selected: agents.daily === modelData[1]
                    onPicked: agents.daily = modelData[1]
                }
            }

            Item {
                implicitWidth: Tokens.spacing.large
            }

            Repeater {
                model: [["24 hours", 1], ["7 days", 7], ["30 days", 30], ["90 days", 90]]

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
            spacing: Tokens.spacing.medium

            Caption {
                text: "Group by"
            }

            Repeater {
                model: agents.groups

                Choice {
                    required property var modelData

                    objectName: `group ${modelData[0]}`
                    text: modelData[1]
                    selected: agents.group === modelData[0]
                    available: agents.applies(modelData[0])
                    onPicked: agents.group = modelData[0]
                }
            }
        }

        Flow {
            Layout.fillWidth: true
            spacing: Tokens.spacing.small

            Caption {
                visible: !root.narrowed
                height: root.controlHeight
                verticalAlignment: Text.AlignVCenter
                text: "Click a table row to filter by it, or a calendar day to see its hours."
            }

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

        Flow {
            Layout.fillWidth: true
            Layout.leftMargin: graph.axisWidth
            spacing: Tokens.spacing.medium

            Repeater {
                model: agents.legend

                Row {
                    id: entry

                    required property var modelData
                    readonly property bool off: agents.hidden[modelData.key] === true

                    objectName: `legend ${modelData.key}`
                    spacing: 6
                    opacity: off ? 0.45 : 1

                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: 10
                        height: 10
                        radius: 2
                        color: entry.off ? "transparent" : entry.modelData.colour
                        border.width: 1
                        border.color: entry.modelData.colour
                    }

                    StyledText {
                        text: entry.modelData.key
                        font: Tokens.font.body.small

                        Rectangle {
                            visible: entry.off
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width
                            height: 1
                            color: parent.color
                        }

                        MouseArea {
                            anchors.fill: parent
                            anchors.leftMargin: -16
                            cursorShape: Qt.PointingHandCursor
                            onClicked: agents.toggleHidden(entry.modelData.key)
                        }
                    }
                }
            }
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
                        model: [["name", agents.groups.find(entry => entry[0] === agents.group)[1], 0], ["value", agents.measures[agents.measure].label, 90], ["share", "Share", 70], ["change", "Change", 90]]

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
                                    implicitWidth: 10
                                    implicitHeight: 10
                                    radius: 2
                                    color: agents.colourOf(row.modelData.key)
                                }

                                StyledText {
                                    Layout.fillWidth: true
                                    text: row.modelData.key
                                    elide: Text.ElideMiddle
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
                                    Layout.preferredWidth: 70
                                    horizontalAlignment: Text.AlignRight
                                    text: `${(row.modelData.share * 100).toFixed(row.modelData.share < 0.1 ? 1 : 0)}%`
                                    font: Tokens.font.mono.small
                                }

                                StyledText {
                                    Layout.preferredWidth: 90
                                    horizontalAlignment: Text.AlignRight
                                    text: !agents.piUp ? "–" : row.modelData.change === Infinity ? "new" : `${row.modelData.change >= 0 ? "+" : "−"}${Math.abs(row.modelData.change * 100).toFixed(0)}%`
                                    font: Tokens.font.mono.small
                                    color: Colours.palette.m3onSurfaceVariant
                                }
                            }

                            MouseArea {
                                id: hover

                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: row.modelData.deeper ? Qt.PointingHandCursor : Qt.ArrowCursor
                                onClicked: agents.pick(row.modelData.key)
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
                    cellHeight: 50
                    format: value => agents.compact(value)
                    strength: value => peak > 0 ? 0.08 + 0.47 * value / peak : 0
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

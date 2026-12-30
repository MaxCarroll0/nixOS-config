pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Caelestia.Config
import qs.components
import qs.services

RowLayout {
    id: root

    property alias selected: calendar.selected
    property alias today: calendar.today
    property alias describe: calendar.describe
    readonly property alias cells: calendar.cells
    readonly property alias month: bar.month
    property alias corner: head.data
    property var stats: []
    property string summary
    property var parts: []
    property string totalsTitle
    property var totals: []
    property string totalsEmpty
    property real noteWidth: 156
    default property alias entries: day.data

    readonly property var shown: parts.filter(p => p.seconds > 0)
    readonly property real whole: Math.max(1, shown.reduce((sum, p) => sum + p.seconds, 0))
    readonly property real most: Math.max(1, ...totals.map(t => t.seconds))

    spacing: Tokens.spacing.large * 2

    ColumnLayout {
        Layout.minimumWidth: 550
        Layout.preferredWidth: 550
        Layout.maximumWidth: 550
        Layout.alignment: Qt.AlignTop
        spacing: Tokens.spacing.medium

        RowLayout {
            id: head

            Layout.fillWidth: true

            MonthBar {
                id: bar

                Layout.fillWidth: true
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Tokens.spacing.small

            Repeater {
                model: root.stats

                Stat {}
            }
        }

        MonthCalendar {
            id: calendar

            Layout.fillWidth: true
            month: bar.month
            today: ""
            selected: today || Practice.dateKey(new Date())
            marks: Item {
                id: marks

                readonly property var colours: parent?.info?.marks ?? []

                Row {
                    anchors.right: parent.right
                    anchors.top: parent.top
                    spacing: 1

                    Repeater {
                        model: marks.colours

                        Rectangle {
                            required property color modelData

                            width: 10
                            height: 10
                            color: modelData
                            border.width: 1
                            border.color: Colours.palette.m3surface
                        }
                    }
                }
            }
        }
    }

    ColumnLayout {
        Layout.fillWidth: true
        Layout.minimumWidth: 0
        Layout.preferredWidth: 0
        Layout.alignment: Qt.AlignTop
        spacing: Tokens.spacing.medium

        StyledText {
            text: new Date(`${root.selected}T12:00:00`).toLocaleDateString(Qt.locale(), "dddd d MMMM")
            font: Tokens.font.body.builders.large.weight(Font.Medium).build()
        }

        StyledText {
            Layout.fillWidth: true
            text: root.summary
            color: Colours.palette.m3onSurfaceVariant
            font: Tokens.font.body.small
            elide: Text.ElideRight
        }

        Row {
            id: strip

            Layout.fillWidth: true
            visible: root.shown.length > 0
            height: 14

            Repeater {
                model: root.shown

                Rectangle {
                    required property var modelData

                    width: strip.width * modelData.seconds / root.whole
                    height: strip.height
                    color: modelData.colour
                }
            }
        }

        Flow {
            Layout.fillWidth: true
            visible: root.shown.length > 0
            spacing: Tokens.spacing.medium

            Repeater {
                model: root.shown

                Row {
                    id: part

                    required property var modelData

                    spacing: Tokens.spacing.extraSmall

                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: 8
                        height: 8
                        color: part.modelData.colour
                    }

                    StyledText {
                        text: `${part.modelData.label} ${Practice.hours(part.modelData.seconds)}`
                        color: Colours.palette.m3onSurfaceVariant
                        font: Tokens.font.body.small
                    }
                }
            }
        }

        ColumnLayout {
            id: day

            Layout.fillWidth: true
            Layout.fillHeight: false
            spacing: Tokens.spacing.medium
        }

        StyledText {
            Layout.topMargin: Tokens.spacing.large
            text: root.totalsTitle
            font: Tokens.font.body.builders.medium.weight(Font.Medium).build()
        }

        Repeater {
            model: root.totals

            RowLayout {
                id: total

                required property var modelData

                Layout.fillWidth: true
                spacing: Tokens.spacing.medium

                StyledText {
                    Layout.preferredWidth: 116
                    text: total.modelData.label
                    font: Tokens.font.body.small
                    elide: Text.ElideRight
                }

                Item {
                    Layout.fillWidth: true
                    implicitHeight: 10

                    Rectangle {
                        width: parent.width * total.modelData.seconds / root.most
                        height: parent.height
                        color: total.modelData.colour
                    }
                }

                StyledText {
                    Layout.preferredWidth: total.modelData.note ? root.noteWidth : 64
                    horizontalAlignment: Text.AlignRight
                    text: [total.modelData.seconds > 0 ? Practice.hours(total.modelData.seconds) : "none", total.modelData.note].filter(t => t).join(" · ")
                    color: total.modelData.seconds > 0 ? Colours.palette.m3onSurface : Colours.palette.m3outline
                    font: Tokens.font.mono.small
                }
            }
        }

        StyledText {
            Layout.fillWidth: true
            visible: root.totals.length === 0 && text !== ""
            text: root.totalsEmpty
            color: Colours.palette.m3onSurfaceVariant
            font: Tokens.font.body.small
            wrapMode: Text.WordWrap
        }
    }

    component Stat: Item {
        id: stat

        required property var modelData

        Layout.fillWidth: true
        implicitHeight: statCol.implicitHeight + Tokens.padding.medium * 2

        ColumnLayout {
            id: statCol

            anchors.centerIn: parent
            spacing: 0

            RowLayout {
                Layout.alignment: Qt.AlignHCenter
                spacing: Tokens.spacing.extraSmall

                MaterialIcon {
                    text: stat.modelData.icon
                    color: Colours.palette.m3primary
                }

                StyledText {
                    text: stat.modelData.value
                    font: Tokens.font.mono.builders.large.weight(Font.Medium).build()
                }
            }

            StyledText {
                Layout.alignment: Qt.AlignHCenter
                text: stat.modelData.label
                color: Colours.palette.m3onSurfaceVariant
                font: Tokens.font.body.small
            }
        }
    }
}

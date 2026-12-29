pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell.Io
import Caelestia.Config
import qs.components
import qs.components.controls
import qs.services

Item {
    id: root

    property bool editing
    readonly property alias selected: calendar.selected
    readonly property var selectedDay: Practice.day(selected)
    readonly property var monthStats: {
        let seconds = 0, completed = 0, days = 0;
        for (const c of calendar.cells) {
            const d = Practice.day(c.key);
            if (!c.inMonth || !d)
                continue;
            seconds += d.total;
            completed += d.completed;
            if (d.completed >= Practice.required)
                days++;
        }
        return {
            seconds,
            completed,
            days
        };
    }
    readonly property var langTotals: Practice.totals()
    readonly property real maxLang: Math.max(1, ...langTotals.map(t => t.coding + t.review))

    implicitWidth: 950
    implicitHeight: editing ? settingsLoader.implicitHeight : layout.implicitHeight

    Component.onCompleted: Practice.refresh()

    Loader {
        id: settingsLoader

        anchors.fill: parent
        active: root.editing
        visible: active

        sourceComponent: PracticeSettings {
            onDone: root.editing = false
        }
    }

    RowLayout {
        id: layout

        visible: !root.editing
        anchors.left: parent.left
        anchors.right: parent.right
        spacing: Tokens.spacing.large * 2

        ColumnLayout {
            Layout.preferredWidth: 550
            Layout.maximumWidth: 550
            Layout.alignment: Qt.AlignTop
            spacing: Tokens.spacing.medium

            RowLayout {
                Layout.fillWidth: true

                MonthBar {
                    id: bar

                    Layout.fillWidth: true
                }

                IconButton {
                    icon: "tune"
                    type: IconButton.Text
                    onClicked: root.editing = true
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: Tokens.spacing.small

                Stat {
                    icon: "local_fire_department"
                    value: `${Practice.streak()}`
                    label: "day streak"
                }
                Stat {
                    icon: "schedule"
                    value: Practice.hours(root.monthStats.seconds)
                    label: "this month"
                }
                Stat {
                    icon: "task_alt"
                    value: `${root.monthStats.completed}`
                    label: "interviews"
                }
                Stat {
                    icon: "event_available"
                    value: `${root.monthStats.days}`
                    label: "goal days"
                }
            }

            MonthCalendar {
                id: calendar

                Layout.fillWidth: true
                month: bar.month
                today: Practice.log.today
                selected: Practice.log.today || Practice.dateKey(new Date())
                describe: cell => {
                    const day = Practice.day(cell.key);
                    return {
                        total: day?.total ?? 0,
                        off: !Practice.isInterviewDay(cell.day),
                        done: (day?.sessions ?? []).filter(s => s.complete)
                    };
                }
                marks: Item {
                    id: marks

                    readonly property var done: parent?.info?.done ?? []

                    Row {
                        anchors.right: parent.right
                        anchors.top: parent.top
                        spacing: 3

                        Repeater {
                            model: marks.done

                            Rectangle {
                                required property var modelData

                                width: 8
                                height: 8
                                color: Practice.langColours[modelData.lang] ?? Colours.palette.m3primary
                            }
                        }
                    }
                }
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            Layout.alignment: Qt.AlignTop
            spacing: Tokens.spacing.medium

            StyledText {
                text: new Date(`${root.selected}T12:00:00`).toLocaleDateString(Qt.locale(), "dddd d MMMM")
                font: Tokens.font.body.builders.large.weight(Font.Medium).build()
            }

            StyledText {
                text: root.selectedDay ? `${Practice.hours(root.selectedDay.total)} total · ${root.selectedDay.completed} of ${Practice.required} for the daily goal` : "No practice logged"
                color: Colours.palette.m3onSurfaceVariant
                font: Tokens.font.body.small
            }

            Row {
                Layout.fillWidth: true
                visible: (root.selectedDay?.total ?? 0) > 0
                height: 14

                Repeater {
                    model: [
                        {
                            key: "coding",
                            colour: Colours.palette.m3primary
                        },
                        {
                            key: "review",
                            colour: Colours.palette.m3secondary
                        }
                    ]

                    Rectangle {
                        required property var modelData

                        width: parent.width * (root.selectedDay?.[modelData.key] ?? 0) / Math.max(1, root.selectedDay?.total ?? 1)
                        height: parent.height
                        color: modelData.colour
                    }
                }
            }

            Flow {
                Layout.fillWidth: true
                visible: (root.selectedDay?.total ?? 0) > 0
                spacing: Tokens.spacing.medium

                Repeater {
                    model: [["coding", "Coding"], ["review", "Review"]]

                    StyledText {
                        required property var modelData

                        text: `${modelData[1]} ${Practice.hours(root.selectedDay?.[modelData[0]] ?? 0)}`
                        color: Colours.palette.m3onSurfaceVariant
                        font: Tokens.font.body.small
                    }
                }
            }

            Repeater {
                model: root.selectedDay?.sessions ?? []

                Item {
                    id: session

                    required property var modelData
                    property bool open: false

                    Layout.fillWidth: true
                    implicitHeight: sessionBox.implicitHeight + Tokens.padding.medium * 2

                    Rule {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                    }

                    ColumnLayout {
                        id: sessionBox

                        anchors.fill: parent
                        anchors.margins: Tokens.padding.medium
                        spacing: Tokens.spacing.small

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Tokens.spacing.medium

                            TapHandler {
                                cursorShape: Qt.PointingHandCursor
                                onTapped: session.open = !session.open
                            }

                            StyledText {
                                text: Practice.langNames[session.modelData.lang] ?? session.modelData.lang
                                color: Practice.langColours[session.modelData.lang] ?? Colours.palette.m3primary
                                font: Tokens.font.body.builders.small.weight(Font.Bold).build()
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 0

                                ElidedText {
                                    Layout.fillWidth: true
                                    text: session.modelData.problem
                                    elide: Text.ElideRight
                                }

                                StyledText {
                                    text: `coding ${Practice.hours(session.modelData.coding)} · review ${Practice.hours(session.modelData.review)}`
                                    color: Colours.palette.m3onSurfaceVariant
                                    font: Tokens.font.body.small
                                }
                            }

                            MaterialIcon {
                                text: session.modelData.live ? "radio_button_checked" : !session.modelData.complete ? "pending" : session.modelData.hidden_tests === "pass" ? "verified" : session.modelData.hidden_tests === "fail" ? "bug_report" : session.modelData.hidden_tests === "timeout" ? "hourglass_disabled" : "task_alt"
                                color: session.modelData.hidden_tests === "fail" ? Colours.palette.m3error : session.modelData.hidden_tests === "timeout" ? Colours.palette.m3tertiary : Colours.palette.m3primary
                            }

                            MaterialIcon {
                                text: session.open ? "expand_less" : "expand_more"
                                color: Colours.palette.m3onSurfaceVariant
                            }
                        }

                        PracticeResults {
                            Layout.fillWidth: true
                            visible: session.open && (session.modelData.versions ?? []).length > 0
                            session: session.modelData
                        }

                        PracticeSessionActions {
                            Layout.fillWidth: true
                            visible: session.open && session.modelData.complete && !!session.modelData.dir
                            session: session.modelData
                        }
                    }
                }
            }

            StyledText {
                Layout.fillWidth: true
                visible: Practice.openError !== ""
                text: Practice.openError
                color: Colours.palette.m3error
                font: Tokens.font.body.small
                wrapMode: Text.WordWrap
            }

            StyledText {
                Layout.topMargin: Tokens.spacing.large
                text: "All time by language"
                font: Tokens.font.body.builders.medium.weight(Font.Medium).build()
            }

            Repeater {
                model: root.langTotals

                RowLayout {
                    id: langRow

                    required property var modelData
                    readonly property real total: modelData.coding + modelData.review

                    Layout.fillWidth: true
                    spacing: Tokens.spacing.medium

                    StyledText {
                        Layout.preferredWidth: 72
                        text: Practice.langNames[langRow.modelData.lang] ?? langRow.modelData.lang
                        font: Tokens.font.body.small
                    }

                    Item {
                        Layout.fillWidth: true
                        implicitHeight: 10

                        Rectangle {
                            width: parent.width * langRow.total / root.maxLang
                            height: parent.height
                            color: Practice.langColours[langRow.modelData.lang] ?? Colours.palette.m3primary
                        }
                    }

                    StyledText {
                        Layout.preferredWidth: 156
                        horizontalAlignment: Text.AlignRight
                        text: `${Practice.hours(langRow.total)} · ${langRow.modelData.completed} done`
                        font: Tokens.font.mono.small
                    }
                }
            }

            StyledText {
                visible: root.langTotals.length === 0
                text: "No interviews yet. They appear here once the first one starts."
                color: Colours.palette.m3onSurfaceVariant
                font: Tokens.font.body.small
            }
        }
    }

    component Stat: Item {
        id: stat

        property string icon
        property string value
        property string label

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
                    text: stat.icon
                    color: Colours.palette.m3primary
                }

                StyledText {
                    text: stat.value
                    font: Tokens.font.mono.builders.large.weight(Font.Medium).build()
                }
            }

            StyledText {
                Layout.alignment: Qt.AlignHCenter
                text: stat.label
                color: Colours.palette.m3onSurfaceVariant
                font: Tokens.font.body.small
            }
        }
    }
}

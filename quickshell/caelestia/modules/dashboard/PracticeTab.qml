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
    readonly property alias selected: layout.selected
    readonly property var selectedDay: Practice.day(selected)
    readonly property var monthStats: {
        let seconds = 0, completed = 0, days = 0;
        for (const c of layout.cells) {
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

    MonthRecord {
        id: layout

        visible: !root.editing
        anchors.left: parent.left
        anchors.right: parent.right
        today: Practice.log.today
        corner: IconButton {
            icon: "tune"
            type: IconButton.Text
            onClicked: root.editing = true
        }
        stats: [
            {
                icon: "local_fire_department",
                value: `${Practice.streak()}`,
                label: "day streak"
            },
            {
                icon: "schedule",
                value: Practice.hours(root.monthStats.seconds),
                label: "this month"
            },
            {
                icon: "task_alt",
                value: `${root.monthStats.completed}`,
                label: "interviews"
            },
            {
                icon: "event_available",
                value: `${root.monthStats.days}`,
                label: "goal days"
            }
        ]
        describe: cell => {
            const day = Practice.day(cell.key);
            return {
                total: day?.total ?? 0,
                off: !Practice.isInterviewDay(cell.day),
                marks: (day?.sessions ?? []).filter(s => s.complete).map(s => Practice.langColours[s.lang] ?? Colours.palette.m3primary)
            };
        }
        summary: root.selectedDay ? `${Practice.hours(root.selectedDay.total)} total · ${root.selectedDay.completed} of ${Practice.required} for the daily goal` : "No practice logged"
        parts: [
            {
                label: "Coding",
                colour: Colours.palette.m3primary,
                seconds: root.selectedDay?.coding ?? 0
            },
            {
                label: "Review",
                colour: Colours.palette.m3secondary,
                seconds: root.selectedDay?.review ?? 0
            }
        ]
        totalsTitle: "All time by language"
        totals: Practice.totals().map(t => ({
                    label: Practice.langNames[t.lang] ?? t.lang,
                    colour: Practice.langColours[t.lang] ?? Colours.palette.m3primary,
                    seconds: t.coding + t.review,
                    note: `${t.completed} done`
                }))
        totalsEmpty: "No interviews yet. They appear here once the first one starts."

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
    }
}

pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Caelestia.Config
import qs.components
import qs.services

RowLayout {
    id: root

    readonly property var record: Agenda.themes
    readonly property var themes: record?.themes ?? []
    readonly property var selectedDay: record?.days[calendar.selected] ?? null
    readonly property date today: record?.today ? new Date(record.today + "T12:00") : new Date()
    readonly property bool now: bar.month.getMonth() === today.getMonth() && bar.month.getFullYear() === today.getFullYear()
    readonly property var span: now ? Array.from({
        length: 30
    }, (_, i) => Qt.formatDate(new Date(today.getFullYear(), today.getMonth(), today.getDate() - i), "yyyy-MM-dd")) : calendar.cells.filter(c => c.inMonth).map(c => c.key)
    readonly property var totals: {
        const sums = {};
        for (const day of span) {
            for (const part of record?.days[day]?.themes ?? [])
                sums[part.tag] = (sums[part.tag] ?? 0) + part.minutes;
        }
        return [...themes.map(t => t.tag), ""].filter(tag => tag !== "" || sums[""]).map(tag => ({
                    tag,
                    minutes: sums[tag] ?? 0
                }));
    }
    readonly property real most: Math.max(1, ...totals.map(t => t.minutes))

    function title(tag: string): string {
        return themes.find(t => t.tag === tag)?.title ?? "no theme";
    }

    function colour(tag: string): color {
        const light = ["#257de0", "#f47230", "#00b894", "#f2a600", "#ee7fac", "#008a17", "#6a4ce2", "#ec4647"];
        const dark = ["#338ced", "#e76624", "#00a888", "#d28e05", "#e24d8b", "#0aac23", "#9887ef", "#eb6263"];
        const at = themes.findIndex(t => t.tag === tag);
        return (Colours.light ? light : dark)[at] ?? Colours.palette.m3outline;
    }

    function inOrder(parts: var): var {
        const place = tag => {
            const at = themes.findIndex(t => t.tag === tag);
            return at < 0 ? themes.length : at;
        };
        return [...parts].sort((a, b) => place(a.tag) - place(b.tag));
    }

    spacing: Tokens.spacing.large * 2

    ColumnLayout {
        Layout.preferredWidth: 550
        Layout.maximumWidth: 550
        Layout.alignment: Qt.AlignTop
        spacing: Tokens.spacing.medium

        MonthBar {
            id: bar

            Layout.fillWidth: true
        }

        MonthCalendar {
            id: calendar

            Layout.fillWidth: true
            month: bar.month
            today: root.record?.today ?? ""
            selected: today
            heated: false
            describe: cell => {
                const day = root.record?.days[cell.key];
                return day ? {
                    total: day.total * 60,
                    parts: root.inOrder(day.themes)
                } : null;
            }
            marks: Item {
                id: marks

                readonly property var parts: parent?.info?.parts ?? []
                readonly property real total: parts.reduce((sum, part) => sum + part.minutes, 0)

                Row {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 2

                    Repeater {
                        model: marks.parts

                        Rectangle {
                            required property var modelData

                            width: Math.max(3, (marks.width - 2 * (marks.parts.length - 1)) * Math.min(1, marks.total / 240) * modelData.minutes / Math.max(1, marks.total))
                            height: 7
                            radius: 2
                            color: root.colour(modelData.tag)
                        }
                    }
                }
            }
        }

        StyledText {
            text: "A full bar is four hours."
            color: Colours.palette.m3onSurfaceVariant
            font: Tokens.font.body.small
        }
    }

    ColumnLayout {
        Layout.fillWidth: true
        Layout.alignment: Qt.AlignTop
        spacing: Tokens.spacing.medium

        StyledText {
            text: root.now ? "Last 30 days" : "This month"
            font: Tokens.font.body.builders.large.weight(Font.Medium).build()
        }

        Repeater {
            model: root.totals

            RowLayout {
                id: total

                required property var modelData

                Layout.fillWidth: true
                spacing: Tokens.spacing.medium

                StyledText {
                    Layout.preferredWidth: 160
                    text: root.title(total.modelData.tag)
                    font: Tokens.font.body.small
                    elide: Text.ElideRight
                }

                Item {
                    Layout.fillWidth: true
                    implicitHeight: 10

                    Rectangle {
                        width: total.modelData.minutes > 0 ? Math.max(3, parent.width * total.modelData.minutes / root.most) : 0
                        height: parent.height
                        radius: 2
                        color: root.colour(total.modelData.tag)
                    }
                }

                StyledText {
                    Layout.preferredWidth: 72
                    horizontalAlignment: Text.AlignRight
                    text: total.modelData.minutes > 0 ? Practice.hours(total.modelData.minutes * 60) : "none"
                    color: total.modelData.minutes > 0 ? Colours.palette.m3onSurface : Colours.palette.m3outline
                    font: Tokens.font.mono.small
                }
            }
        }

        StyledText {
            Layout.topMargin: Tokens.spacing.large
            text: calendar.selected ? new Date(`${calendar.selected}T12:00:00`).toLocaleDateString(Qt.locale(), "dddd d MMMM") : ""
            font: Tokens.font.body.builders.large.weight(Font.Medium).build()
        }

        StyledText {
            visible: root.selectedDay === null
            text: "Nothing recorded."
            color: Colours.palette.m3onSurfaceVariant
            font: Tokens.font.body.small
        }

        Repeater {
            model: root.selectedDay?.tasks ?? []

            RowLayout {
                id: task

                required property var modelData

                Layout.fillWidth: true
                spacing: Tokens.spacing.medium

                Rectangle {
                    implicitWidth: 10
                    implicitHeight: 10
                    radius: 2
                    color: root.colour(task.modelData.theme)
                }

                StyledText {
                    Layout.fillWidth: true
                    text: task.modelData.title
                    font: Tokens.font.body.small
                    elide: Text.ElideRight
                }

                StyledText {
                    text: root.title(task.modelData.theme)
                    color: Colours.palette.m3onSurfaceVariant
                    font: Tokens.font.body.small
                }

                StyledText {
                    Layout.preferredWidth: 60
                    horizontalAlignment: Text.AlignRight
                    text: Practice.hours(task.modelData.minutes * 60)
                    font: Tokens.font.mono.small
                }
            }
        }
    }
}

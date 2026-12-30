pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Caelestia.Config
import qs.components
import qs.services

MonthRecord {
    id: root

    readonly property var record: Agenda.themes
    readonly property var themes: record?.themes ?? []
    readonly property var days: record?.days ?? ({})
    readonly property var picked: days[selected] ?? null
    readonly property var inMonth: cells.filter(c => c.inMonth && days[c.key]).map(c => days[c.key])
    readonly property var sums: {
        const found = {};
        for (const day of inMonth) {
            for (const part of day.themes)
                found[part.tag] = (found[part.tag] ?? 0) + part.minutes;
        }
        return found;
    }

    function title(tag: string): string {
        return themes.find(t => t.tag === tag)?.title ?? "No theme";
    }

    function against(tag: string): string {
        const share = (record?.shares ?? []).find(s => s.tag === tag);
        if (!share || !(share.wanted || share.had))
            return "";
        const wanted = `${Math.round(share.wanted * 100)}%`;
        return share.had === null ? `wants ${wanted}` : `${Math.round(share.had * 100)}% of ${wanted}`;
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

    noteWidth: 200
    today: record?.today ?? ""
    describe: cell => {
        const day = root.days[cell.key];
        return {
            total: (day?.total ?? 0) * 60,
            marks: root.inOrder(day?.themes ?? []).map(part => root.colour(part.tag))
        };
    }
    stats: [
        {
            icon: "schedule",
            value: Practice.hours(inMonth.reduce((sum, day) => sum + day.total * 60, 0)),
            label: "this month"
        },
        {
            icon: "task_alt",
            value: `${inMonth.reduce((sum, day) => sum + day.tasks.length, 0)}`,
            label: "tasks"
        },
        {
            icon: "event_available",
            value: `${inMonth.length}`,
            label: "active days"
        },
        {
            icon: "palette",
            value: `${Object.keys(sums).filter(tag => tag !== "").length}`,
            label: "themes"
        }
    ]
    summary: picked ? `${Practice.hours(picked.total * 60)} total · ${picked.tasks.length} ${picked.tasks.length === 1 ? "task" : "tasks"}` : "Nothing recorded"
    parts: inOrder(picked?.themes ?? []).map(part => ({
                label: title(part.tag),
                colour: colour(part.tag),
                seconds: part.minutes * 60
            }))
    totalsTitle: `This month by theme${record?.shares?.length ? `, this ${record.shares[0].level}'s share` : ""}`
    totals: [...themes.map(t => t.tag), ""].filter(tag => tag !== "" || sums[""]).map(tag => ({
                label: title(tag),
                colour: colour(tag),
                seconds: (sums[tag] ?? 0) * 60,
                note: against(tag)
            }))

    Repeater {
        model: root.picked?.tasks ?? []

        ColumnLayout {
            id: task

            required property var modelData

            Layout.fillWidth: true
            spacing: Tokens.spacing.small

            Rule {
                Layout.fillWidth: true
            }

            RowLayout {
                Layout.fillWidth: true
                Layout.leftMargin: Tokens.padding.medium
                Layout.rightMargin: Tokens.padding.medium
                spacing: Tokens.spacing.medium

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0

                    ElidedText {
                        Layout.fillWidth: true
                        text: task.modelData.title
                        elide: Text.ElideRight
                    }

                    StyledText {
                        text: root.title(task.modelData.theme)
                        color: task.modelData.theme === "" ? Colours.palette.m3onSurfaceVariant : root.colour(task.modelData.theme)
                        font: Tokens.font.body.small
                    }
                }

                StyledText {
                    text: Practice.hours(task.modelData.minutes * 60)
                    font: Tokens.font.mono.small
                }
            }
        }
    }
}

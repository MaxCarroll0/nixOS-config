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
    readonly property real step: ch * 3
    readonly property real indent: step + ch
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

    implicitWidth: 950
    implicitHeight: tallest

    readonly property real needed: (showThemes ? themesView.implicitHeight + Tokens.spacing.small : agendaView.implicitHeight) + layout.implicitHeight + Tokens.padding.medium * 2
    property real tallest
    property bool showThemes

    onNeededChanged: tallest = Math.max(tallest, needed)

    Component.onCompleted: Agenda.refresh()

    onShowThemesChanged: {
        if (showThemes)
            Agenda.refreshThemes();
    }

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

    Loader {
        id: themesView

        active: root.showThemes
        visible: active
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: layout.bottom
        anchors.topMargin: Tokens.spacing.small
        sourceComponent: ThemesView {}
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
                text: `Day-agenda (W${root.week(Agenda.day)}):`
                color: root.dim
            }

            Link {
                text: "tasks"
                color: hovered || !root.showThemes ? Colours.palette.m3primary : Colours.palette.m3onSurfaceVariant
                onClicked: root.showThemes = false
            }

            Link {
                text: "themes"
                color: hovered || root.showThemes ? Colours.palette.m3primary : Colours.palette.m3onSurfaceVariant
                onClicked: root.showThemes = true
            }

            Item {
                Layout.fillWidth: true
            }

            Choices {
                name: "show"
                options: Agenda.scopes
                chosen: Agenda.scope
            }

            Arrangement {
                visible: Agenda.scopes.length === 0
            }
        }

        Arrangement {
            Layout.alignment: Qt.AlignRight
            visible: Agenda.scopes.length > 0 && !root.showThemes
        }
    }

    ColumnLayout {
        id: agendaView

        visible: !root.showThemes
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: layout.bottom
        anchors.topMargin: Tokens.spacing.small
        anchors.leftMargin: Tokens.padding.medium
        anchors.rightMargin: Tokens.padding.medium
        spacing: Tokens.spacing.small

        Mono {
            visible: Agenda.old
            text: `Emacs is not answering. As of ${Agenda.updated}.`
            color: Colours.palette.m3error
        }

        Flow {
            Layout.fillWidth: true
            visible: Agenda.plans.length > 0 && !Agenda.old
            spacing: root.ch * 3

            Repeater {
                model: Agenda.plans

                Row {
                    id: due

                    required property var modelData

                    spacing: root.ch

                    Link {
                        text: due.modelData.label
                        color: hovered ? Colours.palette.m3primary : Colours.palette.m3onSurface
                        onClicked: Agenda.act({
                            do: "longer",
                            id: due.modelData.id
                        })
                    }

                    Mono {
                        text: "·"
                        color: root.dim
                    }

                    Link {
                        text: "skip"
                        color: hovered ? Colours.palette.m3primary : root.dim
                        onClicked: Agenda.act({
                            do: "skip",
                            id: due.modelData.id
                        })
                    }
                }
            }
        }

        Flickable {
            Layout.fillWidth: true
            implicitHeight: Math.min(780, lines.implicitHeight)
            contentHeight: lines.implicitHeight
            boundsBehavior: Flickable.StopAtBounds
            clip: true
            opacity: Agenda.old ? 0.6 : 1

            ColumnLayout {
                id: lines

                width: parent.width
                spacing: 0

                Offers {
                    Layout.fillWidth: true
                    visible: Agenda.panel !== null && !Agenda.old
                }

                Mono {
                    Layout.bottomMargin: Tokens.spacing.small
                    text: Agenda.day.toLocaleDateString(Qt.locale(), "dddd   d MMMM yyyy")
                    color: Colours.palette.m3primary
                    font: root.monoBold
                }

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

                Line {
                    Layout.topMargin: Tokens.spacing.small
                    visible: Agenda.unplanned > 0
                    grouped: true

                    Cell {
                        icon: Agenda.showsUnplanned ? "expand_more" : "chevron_right"
                        onClicked: Agenda.showsUnplanned = !Agenda.showsUnplanned
                    }

                    Link {
                        Layout.fillWidth: true
                        text: `Not planned for today (${Agenda.unplanned})`
                        color: hovered ? Colours.palette.m3primary : root.dim
                        onClicked: Agenda.showsUnplanned = !Agenda.showsUnplanned
                    }
                }

                Repeater {
                    model: Agenda.showsUnplanned ? Agenda.groups : []

                    ColumnLayout {
                        id: group

                        required property var modelData
                        readonly property bool folded: Agenda.folded(modelData)

                        Layout.fillWidth: true
                        spacing: 0

                        Heading {
                            visible: group.modelData.name !== ""
                            entry: group.modelData
                            folded: group.folded
                        }

                        Repeater {
                            model: group.folded ? [] : Agenda.unfolded(group.modelData.items)

                            Task {
                                grouped: true
                                indent: root.indent * modelData.depth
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
                        visible: action.modelData.claude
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

    component Offers: ColumnLayout {
        id: offers

        readonly property var panel: Agenda.panel
        readonly property bool thinking: panel?.status === "running"

        function act(id: string, ref: string): void {
            if (id === "chat")
                Agenda.act({
                    do: "chat"
                });
            else
                Agenda.act({
                    do: "panel",
                    id,
                    ref
                });
        }

        spacing: 0

        RowLayout {
            Layout.fillWidth: true
            Layout.bottomMargin: Tokens.spacing.small
            spacing: root.ch * 2

            Mono {
                Layout.fillWidth: true
                text: offers.panel?.title ?? ""
                color: Colours.palette.m3primary
                font: root.monoBold
                elide: Text.ElideRight
            }

            Mono {
                visible: offers.thinking
                text: "Claude is thinking..."
                color: root.dim
            }

            Link {
                visible: offers.panel?.status === "done"
                text: "open as chat"
                onClicked: offers.act("chat", "")
            }

            Repeater {
                model: (offers.panel?.acts ?? []).filter(a => a.id !== "ask" || offers.panel.status === "")

                Link {
                    required property var modelData

                    text: modelData.label
                    onClicked: offers.act(modelData.id, "")
                }
            }
        }

        Mono {
            Layout.leftMargin: root.ch * 2
            visible: (offers.panel?.items.length ?? 0) === 0 && !offers.thinking && text !== ""
            text: offers.panel?.empty ?? ""
            color: root.dim
        }

        Mono {
            Layout.fillWidth: true
            Layout.leftMargin: root.ch * 2
            visible: text !== ""
            text: offers.panel?.error ?? ""
            color: Colours.palette.m3error
            wrapMode: Text.WordWrap
        }

        Repeater {
            model: offers.panel?.items ?? []

            Line {
                id: offer

                required property var modelData

                grouped: true

                Mono {
                    Layout.alignment: Qt.AlignTop
                    text: offer.modelData.claude ? "✦" : "·"
                    color: offer.modelData.claude ? Colours.palette.m3primary : root.dim
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0

                    Title {
                        text: offer.modelData.text
                        color: hovered && offer.modelData.opens ? Colours.palette.m3primary : Colours.palette.m3onSurface
                        onOpened: {
                            if (offer.modelData.opens)
                                offers.act("open", offer.modelData.ref);
                        }
                    }

                    Mono {
                        Layout.fillWidth: true
                        visible: text !== ""
                        text: offer.modelData.reason
                        color: root.dim
                        wrapMode: Text.WordWrap
                    }
                }

                Repeater {
                    model: offer.modelData.acts

                    Choice {
                        required property var modelData

                        Layout.alignment: Qt.AlignTop
                        text: `[${modelData.label}]`
                        onClicked: offers.act(modelData.id, offer.modelData.ref)
                    }
                }
            }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.topMargin: Tokens.spacing.small
            Layout.bottomMargin: Tokens.spacing.small
            implicitHeight: 1
            color: Colours.palette.m3outlineVariant
        }
    }

    component Arrangement: RowLayout {
        spacing: root.ch * 3

        Choices {
            name: "group"
            options: Agenda.groupings
            chosen: Agenda.grouping
        }

        Choices {
            name: "sort"
            options: Agenda.sorts
            chosen: Agenda.order
        }
    }

    component Choices: RowLayout {
        id: choices

        required property string name
        required property var options
        required property string chosen

        visible: !root.showThemes && options.length > 0
        spacing: root.ch

        Mono {
            text: `${choices.name}:`
            color: root.dim
        }

        Repeater {
            model: choices.options

            Link {
                required property var modelData

                text: modelData.label.toLowerCase()
                color: hovered || modelData.id === choices.chosen ? Colours.palette.m3primary : Colours.palette.m3onSurfaceVariant
                onClicked: Agenda.arrange(choices.name, modelData.id)
            }
        }
    }

    component Mono: StyledText {
        font: root.mono
    }

    component Link: Mono {
        id: link

        readonly property bool hovered: area.containsMouse
        property alias cursorShape: area.cursorShape

        signal clicked(control: bool)

        color: hovered ? Colours.palette.m3primary : Colours.palette.m3onSurfaceVariant

        MouseArea {
            id: area

            anchors.fill: parent
            anchors.margins: -3
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: event => link.clicked((event.modifiers & Qt.ControlModifier) !== 0)
        }
    }

    component Title: Link {
        id: title

        property bool foldable

        signal toggled
        signal opened

        Layout.fillWidth: true
        elide: Text.ElideRight
        cursorShape: foldable ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: control => {
            if (control)
                title.opened();
            else if (foldable)
                title.toggled();
        }
    }

    component Choice: Item {
        id: choice

        property alias text: label.text
        readonly property bool hovered: area.containsMouse

        signal clicked

        implicitWidth: label.implicitWidth + root.ch * 2
        implicitHeight: label.implicitHeight

        Mono {
            id: label

            anchors.centerIn: parent
            color: choice.hovered ? Colours.palette.m3primary : Colours.palette.m3onSurfaceVariant
        }

        Rectangle {
            anchors.left: label.left
            anchors.right: label.right
            anchors.top: label.bottom
            visible: choice.hovered
            implicitHeight: 1
            color: Colours.palette.m3primary
        }

        MouseArea {
            id: area

            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: choice.clicked()
        }
    }

    component Cell: Item {
        id: cell

        property alias icon: symbol.text
        property alias color: symbol.color
        readonly property bool hovered: area.containsMouse

        signal clicked

        Layout.fillHeight: true
        implicitWidth: root.step

        MaterialIcon {
            id: symbol

            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            color: cell.hovered ? Colours.palette.m3primary : root.dim
        }

        MouseArea {
            id: area

            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: cell.clicked()
        }
    }

    component Check: Cell {
        id: check

        required property var task
        readonly property bool blocked: (task.blocker ?? "") !== ""

        enabled: task.todo !== "" && !blocked && !task.context
        icon: task.context || task.type === "note" ? "notes" : task.todo === "" ? "event" : blocked ? "lock" : Agenda.shownDone(task) ? "check_box" : "check_box_outline_blank"
        color: hovered && enabled ? Colours.palette.m3primary : !enabled ? root.dim : Colours.palette.m3onSurfaceVariant
        onClicked: Agenda.tick(task)
    }

    component Priority: Mono {
        required property var task

        visible: task.priority !== ""
        text: `[#${task.priority}]`
        color: task.priority === "A" ? Colours.palette.m3error : root.dim
    }

    component Side: Item {
        id: side

        required property var task
        required property bool hovered
        property bool brief
        readonly property bool offers: hovered && task.todo !== "" && !task.context && !Agenda.shownDone(task)
        readonly property var notes: [
            {
                text: task.worked === "" ? "" : task.worked === "0:00" ? "worked on" : `worked ${task.worked}`,
                colour: Colours.palette.m3secondary
            },
            {
                text: brief ? task.extra : "",
                colour: root.dim
            },
            {
                text: !brief || task.depth > 0 ? "" : task.loose ? task.label : Agenda.grouping !== "project" ? task.project?.title ?? "" : "",
                colour: root.dim
            },
            {
                text: task.effort,
                colour: root.dim
            },
            {
                text: task.later ?? "",
                colour: Colours.palette.m3secondary
            },
            {
                text: Agenda.shownDone(task) ? "" : task.due ?? "",
                colour: Agenda.isDue(task) ? Colours.palette.m3error : root.dim
            },
            {
                text: task.tags.length > 0 ? `:${task.tags.join(":")}:` : "",
                colour: Colours.palette.m3tertiary
            },
            {
                text: task.parts > 0 ? `${task.finished} of ${task.parts} done` : "",
                colour: root.dim
            }
        ].filter(n => n.text !== "")

        Layout.fillHeight: true
        Layout.rightMargin: -root.ch
        implicitWidth: Math.max(row.implicitWidth + root.ch, plans.implicitWidth)

        Row {
            id: row

            anchors.right: parent.right
            anchors.rightMargin: root.ch
            anchors.verticalCenter: parent.verticalCenter
            spacing: root.ch * 2
            visible: !side.offers

            Repeater {
                model: side.notes

                Mono {
                    required property var modelData

                    text: modelData.text
                    color: modelData.colour
                }
            }
        }

        Row {
            id: plans

            anchors.right: parent.right
            visible: side.offers

            Choice {
                visible: side.task.kind !== "today"
                height: side.height
                text: "[today]"
                onClicked: Agenda.plan(side.task, "today")
            }

            Choice {
                height: side.height
                text: "[tomorrow]"
                onClicked: Agenda.plan(side.task, "tomorrow")
            }
        }
    }

    component Heading: Line {
        id: heading

        required property var entry
        required property bool folded

        Layout.topMargin: Tokens.spacing.extraSmall
        grouped: true

        Cell {
            icon: heading.folded ? "chevron_right" : "expand_more"
            color: Colours.palette.m3primary
            onClicked: Agenda.fold(heading.entry)
        }

        Title {
            Layout.fillHeight: true
            verticalAlignment: Text.AlignVCenter
            text: heading.entry.name
            color: Colours.palette.m3primary
            font: root.monoBold
            foldable: true
            onToggled: Agenda.fold(heading.entry)
            onOpened: {
                if (heading.entry.project)
                    Agenda.visit(heading.entry.project);
            }
        }

        Mono {
            text: `${heading.entry.count}`
            color: root.dim
        }
    }

    component Line: Item {
        id: line

        property string category
        property bool grouped
        property real indent
        default property alias content: row.data

        Layout.fillWidth: true
        implicitHeight: row.implicitHeight + 4

        RowLayout {
            id: row

            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.leftMargin: root.ch + line.indent
            anchors.rightMargin: root.ch
            spacing: root.ch

            Mono {
                visible: !line.grouped
                Layout.preferredWidth: root.ch * 11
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
        id: entry

        required property var modelData
        readonly property bool blocked: (modelData.blocker ?? "") !== ""
        readonly property bool done: Agenda.shownDone(modelData)

        category: modelData.label
        opacity: done ? 0.5 : 1

        HoverHandler {
            id: hover
        }

        Mono {
            visible: !entry.grouped
            Layout.preferredWidth: root.ch * 12
            text: entry.modelData.time || entry.modelData.extra
            color: Colours.palette.m3onSurfaceVariant
            elide: Text.ElideRight
        }

        Cell {
            visible: entry.grouped
            enabled: entry.modelData.whole ?? false
            icon: !enabled ? "" : Agenda.folds[Agenda.name(entry.modelData)] ? "chevron_right" : "expand_more"
            onClicked: Agenda.foldParts(entry.modelData)
        }

        Check {
            task: entry.modelData
        }

        Priority {
            task: entry.modelData
        }

        Title {
            Layout.fillHeight: true
            verticalAlignment: Text.AlignVCenter
            text: entry.blocked ? `${entry.modelData.title}  (blocked by ${entry.modelData.blocker})` : entry.modelData.title
            color: hovered ? Colours.palette.m3primary : entry.blocked || entry.modelData.context ? root.dim : Colours.palette.m3onSurface
            foldable: entry.modelData.whole ?? false
            onToggled: Agenda.foldParts(entry.modelData)
            onOpened: Agenda.visit(entry.modelData)
        }

        Side {
            task: entry.modelData
            hovered: hover.hovered
            brief: entry.grouped
        }
    }
}

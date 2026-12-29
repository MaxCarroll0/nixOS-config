pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import Caelestia.Config
import qs.components
import qs.components.containers
import qs.components.controls
import qs.services

Item {
    id: root

    signal done

    readonly property int generalPage: -2
    readonly property int stylePage: -1
    property int page: generalPage
    property int epoch: 0
    property var draft: null
    property var base: null
    property bool saved: false
    readonly property var weekdays: Practice.settingsDoc?.weekdays ?? ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    readonly property var difficulties: Practice.settingsDoc?.difficulties ?? ["easy", "easy-medium", "medium", "medium-hard", "hard"]
    readonly property int enabledTracks: (draft?.tracks ?? []).filter(t => t.enabled).length
    readonly property bool dirty: !!draft && JSON.stringify(draft) !== JSON.stringify(base)
    readonly property real scrollGain: 5

    implicitWidth: 950
    implicitHeight: Math.min(Math.max(nav.implicitHeight, pages.implicitHeight) + Tokens.spacing.medium + footer.implicitHeight, Screen.height - 200)

    onPageChanged: flick.contentY = 0

    function copy(value: var): var {
        return JSON.parse(JSON.stringify(value));
    }

    function revert(): void {
        base = Practice.settings;
        draft = base ? copy(base) : null;
        saved = false;
        epoch++;
    }

    function set(key: string, value: var): void {
        const next = copy(draft);
        next[key] = value;
        draft = next;
    }

    function setTrack(index: int, key: string, value: var): void {
        const tracks = copy(draft.tracks);
        tracks[index][key] = value;
        set("tracks", tracks);
    }

    function setTrackLength(index: int, coding: var): void {
        const tracks = copy(draft.tracks);
        tracks[index].coding_minutes = coding;
        set("tracks", tracks);
    }

    function toggleIn(list: var, item: var): var {
        return list.includes(item) ? list.filter(x => x !== item) : [...list, item];
    }

    function addTrack(): void {
        const names = draft.tracks.map(t => t.name);
        let n = draft.tracks.length + 1;
        while (names.includes(`track${n}`))
            n++;
        set("tracks", [...copy(draft.tracks), {
                name: `track${n}`,
                langs: [],
                context: "",
                difficulty: "easy-medium",
                enabled: true,
                coding_minutes: null,
                memory: "",
                interviewer: "",
                progression: "rotate",
                review_sections: null
            }]);
        page = draft.tracks.length - 1;
    }

    function lines(text: string): var {
        return text.split("\n");
    }

    function removeTrack(index: int): void {
        const tracks = copy(draft.tracks);
        page = Math.max(0, index - 1);
        tracks.splice(index, 1);
        set("tracks", tracks);
        epoch++;
    }

    Component.onCompleted: {
        Practice.refresh();
        revert();
    }

    Connections {
        target: Practice

        function onSettingsDocChanged(): void {
            if (JSON.stringify(Practice.settings) === JSON.stringify(root.base) && !root.saved)
                return;
            if (root.saved || !root.dirty)
                root.revert();
        }

        function onSettingsSavedChanged(): void {
            root.saved = true;
        }
    }

    ColumnLayout {
        id: nav

        visible: !!root.draft
        anchors.left: parent.left
        anchors.top: parent.top
        width: 180
        spacing: Tokens.spacing.extraSmall

        NavItem {
            text: "General"
            icon: "calendar_month"
            target: root.generalPage
        }

        NavItem {
            text: "All questions"
            icon: "edit_note"
            target: root.stylePage
        }

        StyledText {
            Layout.topMargin: Tokens.spacing.medium
            Layout.leftMargin: Tokens.padding.medium
            text: "Tracks"
            color: Colours.palette.m3outline
            font: Tokens.font.label.medium
        }

        Repeater {
            model: root.draft?.tracks.length ?? 0

            NavItem {
                required property int index
                readonly property var track: root.draft?.tracks[index] ?? ({})

                text: track.name || "unnamed"
                target: index
                accent: Practice.langColours[track.langs?.[0]] ?? Colours.palette.m3outline
                dimmed: !(track.enabled ?? true)
            }
        }

        IconTextButton {
            Layout.fillWidth: true
            Layout.topMargin: Tokens.spacing.small
            icon: "add"
            text: "Add track"
            type: IconTextButton.Text
            disabled: (root.draft?.tracks.length ?? 0) >= 12
            onClicked: root.addTrack()
        }
    }

    StyledFlickable {
        id: flick

        visible: !!root.draft
        anchors.left: nav.right
        anchors.leftMargin: Tokens.spacing.large
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: footer.top
        anchors.bottomMargin: Tokens.spacing.medium
        contentHeight: pages.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        StyledScrollBar.vertical: StyledScrollBar {
            flickable: flick
        }

        function scrollBy(distance: real): void {
            cancelFlick();
            contentY = Math.max(0, Math.min(Math.max(0, contentHeight - height), contentY + distance));
        }

        function reveal(item: Item, area: rect): void {
            const top = item.mapToItem(pages, 0, area.y).y;
            const bottom = top + area.height + Tokens.padding.large;
            if (bottom > contentY + height)
                scrollBy(bottom - contentY - height);
            else if (top < contentY)
                scrollBy(top - contentY);
        }

        ColumnLayout {
            id: pages

            width: flick.width - Tokens.padding.large

            Repeater {
                model: root.draft ? [
                    {
                        page: root.page,
                        epoch: root.epoch
                    }
                ] : []

                Loader {
                    required property var modelData

                    Layout.fillWidth: true
                    sourceComponent: modelData.page === root.generalPage ? general : modelData.page === root.stylePage ? style : trackPage
                }
            }
        }

        WheelHandler {
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            onWheel: event => flick.scrollBy(-(event.pixelDelta.y || event.angleDelta.y / 2) * root.scrollGain)
        }
    }

    Component {
        id: general

        ColumnLayout {
            spacing: Tokens.spacing.large

            Field {
                label: "Plan new questions for"

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Tokens.spacing.extraSmall

                    Repeater {
                        model: root.weekdays

                        DayToggle {
                            required property string modelData

                            Layout.fillWidth: true
                            text: modelData
                            selected: (root.draft?.days ?? []).includes(modelData)
                            onClicked: root.set("days", root.weekdays.filter(d => d === modelData ? !selected : root.draft.days.includes(d)))
                        }
                    }
                }
            }

            Line {
                label: "Daily goal"

                StyledSpinBox {
                    from: 1
                    to: root.draft ? Math.max(1, root.enabledTracks) : 12
                    stepSize: 1
                    value: root.draft?.required_per_day ?? 2
                    cLayer: 2
                    onValueModified: root.set("required_per_day", Math.round(value))
                }
            }

            Line {
                label: "Coding minutes"

                StyledSpinBox {
                    from: 5
                    to: 240
                    stepSize: 5
                    value: root.draft?.coding_minutes ?? 45
                    cLayer: 2
                    onValueModified: root.set("coding_minutes", Math.round(value))
                }
            }

            Line {
                label: "Track order"

                Segmented {
                    options: ["balanced", "random", "fixed"]
                    current: root.draft?.track_choice ?? "balanced"
                    onPicked: value => root.set("track_choice", value)
                }
            }
        }
    }

    Component {
        id: style

        ColumnLayout {
            spacing: Tokens.spacing.large

            Field {
                label: "Question style"

                Area {
                    placeholder: "LeetCode-style classics, or practical parsing and data wrangling"
                    text: root.draft?.context ?? ""
                    onEdited: value => root.set("context", value)
                }
            }

            Field {
                label: "Interviewer"

                Area {
                    placeholder: "Hints only when asked, one at a time"
                    text: root.draft?.interviewer ?? ""
                    onEdited: value => root.set("interviewer", value)
                }
            }

            Field {
                label: "Review headings, one per line"

                Area {
                    text: (root.draft?.review_sections ?? []).join("\n")
                    onEdited: value => root.set("review_sections", root.lines(value))
                }
            }
        }
    }

    Component {
        id: trackPage

        ColumnLayout {
            id: card

            readonly property int index: root.page
            readonly property var track: root.draft?.tracks[index] ?? ({})
            readonly property var langs: track.langs ?? []
            property bool pickingLangs: langs.length === 0
            readonly property bool untimedLength: track.coding_minutes === 0
            readonly property bool customLength: track.coding_minutes != null && !untimedLength

            spacing: Tokens.spacing.large

            RowLayout {
                Layout.fillWidth: true
                Layout.topMargin: Tokens.spacing.small
                spacing: Tokens.spacing.medium

                StyledTextField {
                    Layout.preferredWidth: 280
                    verticalPadding: Tokens.padding.medium
                    placeholderText: "Track name"
                    text: card.track.name ?? ""
                    validate: /^[a-z][a-z0-9-]{0,23}$/
                    emptyIsValid: false
                    isError: !valid
                    onTextEdited: root.setTrack(card.index, "name", text)
                }

                Item {
                    Layout.fillWidth: true
                }

                StyledSwitch {
                    checked: card.track.enabled ?? true
                    onToggled: root.setTrack(card.index, "enabled", checked)
                }

                IconButton {
                    icon: "delete"
                    type: IconButton.Text
                    disabled: (root.draft?.tracks.length ?? 0) <= 1
                    onClicked: root.removeTrack(card.index)
                }
            }

            Line {
                label: card.langs.length > 1 ? "Languages, in rotation" : "Language"

                Repeater {
                    model: card.pickingLangs ? [] : card.langs

                    Chip {
                        required property string modelData

                        text: Practice.langNames[modelData] ?? modelData
                        accent: Practice.langColours[modelData] ?? ""
                        selected: true
                        onClicked: card.pickingLangs = true
                    }
                }

                IconButton {
                    icon: card.pickingLangs ? "expand_less" : "edit"
                    type: IconButton.Text
                    onClicked: card.pickingLangs = !card.pickingLangs
                }
            }

            Flow {
                Layout.fillWidth: true
                visible: card.pickingLangs
                spacing: Tokens.spacing.extraSmall

                Repeater {
                    model: Practice.languages

                    Chip {
                        required property var modelData

                        text: {
                            const at = card.langs.indexOf(modelData.id);
                            return at >= 0 && card.langs.length > 1 ? `${at + 1}  ${modelData.name}` : modelData.name;
                        }
                        accent: modelData.colour
                        selected: card.langs.includes(modelData.id)
                        onClicked: root.setTrack(card.index, "langs", root.toggleIn(card.langs, modelData.id))
                    }
                }
            }

            Line {
                label: "Difficulty"

                Segmented {
                    options: (card.track.progression ?? "rotate") === "rotate" ? root.difficulties : root.difficulties.filter(d => d !== "ramp")
                    current: card.track.difficulty ?? "easy-medium"
                    onPicked: value => root.setTrack(card.index, "difficulty", value)
                }
            }

            Line {
                label: "Unfinished questions"

                Segmented {
                    readonly property var values: ({
                            "move on": "rotate",
                            "repeat until done": "in order"
                        })

                    options: Object.keys(values)
                    current: (card.track.progression ?? "rotate") === "rotate" ? "move on" : "repeat until done"
                    onPicked: value => root.setTrack(card.index, "progression", values[value])
                }
            }

            Line {
                label: "Length"

                StyledSpinBox {
                    visible: card.customLength
                    from: 5
                    to: 240
                    stepSize: 5
                    value: card.track.coding_minutes || (root.draft?.coding_minutes ?? 45)
                    cLayer: 2
                    onValueModified: root.setTrackLength(card.index, Math.round(value))
                }

                Segmented {
                    options: ["default", "custom", "untimed"]
                    current: card.untimedLength ? "untimed" : card.customLength ? "custom" : "default"
                    onPicked: value => root.setTrackLength(card.index, value === "custom" ? root.draft.coding_minutes : value === "untimed" ? 0 : null)
                }
            }

            Field {
                label: "Questions"

                Area {
                    placeholder: "Graphs only, or teach the language as we go"
                    text: card.track.context ?? ""
                    onEdited: value => root.setTrack(card.index, "context", value)
                }
            }

            Field {
                label: "What to remember between questions"

                Area {
                    placeholder: "Show new syntax in the prompt for the first 3 problems that need it"
                    text: card.track.memory ?? ""
                    onEdited: value => root.setTrack(card.index, "memory", value)
                }
            }

            Field {
                label: "Interviewer"

                Area {
                    placeholder: "Act as a tutor on the language"
                    text: card.track.interviewer ?? ""
                    onEdited: value => root.setTrack(card.index, "interviewer", value)
                }
            }

            Line {
                label: "Review headings"

                Segmented {
                    options: ["default", "custom"]
                    current: card.track.review_sections ? "custom" : "default"
                    onPicked: value => root.setTrack(card.index, "review_sections", value === "custom" ? root.copy(root.draft.review_sections) : null)
                }
            }

            Area {
                visible: !!card.track.review_sections
                text: (card.track.review_sections ?? []).join("\n")
                onEdited: value => root.setTrack(card.index, "review_sections", root.lines(value))
            }
        }
    }

    StyledRect {
        id: footer

        visible: !!root.draft
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        implicitHeight: footerRow.implicitHeight + Tokens.padding.medium * 2
        color: Colours.tPalette.m3surface

        Rule {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
        }

        RowLayout {
            id: footerRow

            anchors.fill: parent
            anchors.margins: Tokens.padding.medium
            anchors.leftMargin: Tokens.padding.largeIncreased
            spacing: Tokens.spacing.medium

            MaterialIcon {
                visible: status.text !== ""
                text: Practice.settingsFailed ? "error" : root.dirty ? "edit_note" : "check_circle"
                color: Practice.settingsFailed ? Colours.palette.m3error : root.dirty ? Colours.palette.m3primary : Colours.palette.m3outline
            }

            StyledText {
                id: status

                Layout.fillWidth: true
                text: Practice.settingsFailed ? Practice.settingsMessage : root.dirty ? "Unsaved changes" : Practice.settingsMessage || (Practice.settingsDoc?.customised ? "" : "Not set up yet: save to use these")
                color: Practice.settingsFailed ? Colours.palette.m3error : Colours.palette.m3onSurfaceVariant
                elide: Text.ElideRight
                font: Tokens.font.body.small
            }

            TextButton {
                text: "Defaults"
                type: TextButton.Text
                onClicked: {
                    root.page = root.generalPage;
                    root.draft = root.copy(Practice.settingsDoc.defaults);
                    root.epoch++;
                }
            }

            TextButton {
                text: "Revert"
                type: TextButton.Text
                disabled: !root.dirty
                onClicked: {
                    root.page = Math.min(root.page, Practice.settings.tracks.length - 1);
                    root.revert();
                }
            }

            TextButton {
                id: save

                text: Practice.settingsBusy ? "Saving…" : "Save"
                disabled: !root.dirty || Practice.settingsBusy
                onClicked: {
                    if (!disabled)
                        Practice.saveSettings(root.draft);
                }
            }

            TextButton {
                text: "Close"
                type: TextButton.Tonal
                onClicked: root.done()
            }
        }
    }

    component NavItem: StyledRect {
        id: item

        property string text
        property string icon
        property color accent: "transparent"
        property bool dimmed
        property int target
        readonly property bool current: root.page === target

        Layout.fillWidth: true
        implicitHeight: 40
        radius: Tokens.rounding.small
        color: current ? Colours.palette.m3primary : itemMouse.containsMouse ? Colours.palette.m3surfaceContainerHighest : "transparent"
        opacity: dimmed ? 0.55 : 1

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Tokens.padding.medium
            anchors.rightMargin: Tokens.padding.medium
            spacing: Tokens.spacing.small

            MaterialIcon {
                visible: !!item.icon
                text: item.icon
                color: name.color
            }

            Rectangle {
                visible: !item.icon
                implicitWidth: 10
                implicitHeight: 10
                color: item.accent
            }

            ElidedText {
                id: name

                Layout.fillWidth: true
                text: item.text
                elide: Text.ElideRight
                color: item.current ? Colours.palette.m3onPrimary : Colours.palette.m3onSurface
                font: Tokens.font.body.small
            }
        }

        MouseArea {
            id: itemMouse

            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: root.page = item.target
        }
    }

    component Field: ColumnLayout {
        property alias label: fieldLabel.text

        Layout.fillWidth: true
        spacing: Tokens.spacing.small

        StyledText {
            id: fieldLabel

            font: Tokens.font.body.small
        }
    }

    component Line: RowLayout {
        property alias label: lineLabel.text

        Layout.fillWidth: true
        spacing: Tokens.spacing.medium

        StyledText {
            id: lineLabel

            Layout.fillWidth: true
            font: Tokens.font.body.small
        }
    }

    component DayToggle: StyledRect {
        id: day

        property string text
        property bool selected
        signal clicked

        implicitHeight: 34
        radius: Tokens.rounding.small
        color: selected ? Colours.palette.m3primary : dayMouse.containsMouse ? Colours.palette.m3surfaceContainerHighest : "transparent"
        border.width: selected ? 0 : 1
        border.color: Colours.palette.m3outlineVariant

        StyledText {
            anchors.centerIn: parent
            text: day.text
            color: day.selected ? Colours.palette.m3onPrimary : Colours.palette.m3onSurfaceVariant
            font: Tokens.font.label.medium
        }

        MouseArea {
            id: dayMouse

            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: day.clicked()
        }
    }

    component Segmented: StyledRect {
        id: seg

        property var options: []
        property string current
        signal picked(string value)

        implicitWidth: segRow.implicitWidth + 4
        implicitHeight: segRow.implicitHeight + 4
        radius: Tokens.rounding.small
        border.width: 1
        border.color: Colours.palette.m3outlineVariant

        Row {
            id: segRow

            anchors.centerIn: parent
            spacing: 2

            Repeater {
                model: seg.options

                StyledRect {
                    id: opt

                    required property string modelData
                    readonly property bool on: seg.current === modelData

                    implicitWidth: optText.implicitWidth + Tokens.padding.large * 2
                    implicitHeight: optText.implicitHeight + Tokens.padding.small * 2
                    radius: Tokens.rounding.full
                    color: on ? Colours.palette.m3primary : optMouse.containsMouse ? Colours.palette.m3surfaceContainerHighest : "transparent"

                    StyledText {
                        id: optText

                        anchors.centerIn: parent
                        text: opt.modelData
                        color: opt.on ? Colours.palette.m3onPrimary : Colours.palette.m3onSurfaceVariant
                        font: Tokens.font.label.medium
                    }

                    MouseArea {
                        id: optMouse

                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: seg.picked(opt.modelData)
                    }
                }
            }
        }
    }

    component Chip: StyledRect {
        id: chip

        property string text
        property bool selected
        property string accent
        signal clicked

        implicitWidth: chipText.implicitWidth + Tokens.padding.medium * 2
        implicitHeight: chipText.implicitHeight + Tokens.padding.extraSmall * 2
        radius: Tokens.rounding.full
        color: selected ? (accent || Colours.palette.m3primary) : chipMouse.containsMouse ? Colours.palette.m3surfaceContainerHighest : "transparent"
        border.width: selected ? 0 : 1
        border.color: Colours.palette.m3outlineVariant

        StyledText {
            id: chipText

            anchors.centerIn: parent
            text: chip.text
            color: chip.selected ? (chip.accent ? "#111111" : Colours.palette.m3onPrimary) : Colours.palette.m3onSurfaceVariant
            font: Tokens.font.label.medium
        }

        MouseArea {
            id: chipMouse

            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: chip.clicked()
        }
    }

    component Area: StyledRect {
        id: area

        property alias text: edit.text
        property string placeholder
        signal edited(string value)

        Layout.fillWidth: true
        implicitHeight: edit.height + Tokens.padding.medium * 2
        radius: Tokens.rounding.small
        border.width: 1
        border.color: edit.activeFocus ? Colours.palette.m3primary : Colours.palette.m3outlineVariant

        TextEdit {
            id: edit

            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Tokens.padding.medium
            height: Math.max(96, contentHeight)
            wrapMode: TextEdit.Wrap
            color: Colours.palette.m3onSurface
            selectionColor: Qt.alpha(Colours.palette.m3primary, 0.4)
            selectByMouse: true
            font: Tokens.font.body.small
            onTextChanged: {
                if (activeFocus)
                    area.edited(text);
            }
            onCursorRectangleChanged: {
                if (activeFocus)
                    flick.reveal(edit, cursorRectangle);
            }
        }

        StyledText {
            anchors.fill: edit
            visible: !edit.text && !edit.activeFocus
            text: area.placeholder
            color: Colours.palette.m3outline
            wrapMode: Text.Wrap
            font: Tokens.font.body.small
        }
    }
}

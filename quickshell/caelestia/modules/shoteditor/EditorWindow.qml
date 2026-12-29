pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Caelestia
import Caelestia.Config
import qs.components
import qs.services
import qs.utils

FloatingWindow {
    id: win

    required property string path

    readonly property url photoUrl: `file://${path}`
    readonly property var tools: [
        {
            name: "pen",
            hint: "p",
            key: Qt.Key_P
        },
        {
            name: "highlight",
            hint: "h",
            key: Qt.Key_H
        },
        {
            name: "arrow",
            hint: "a",
            key: Qt.Key_A
        },
        {
            name: "box",
            hint: "r",
            key: Qt.Key_R
        },
        {
            name: "ellipse",
            hint: "o",
            key: Qt.Key_O
        },
        {
            name: "text",
            hint: "t",
            key: Qt.Key_T
        },
        {
            name: "pixelate",
            hint: "b",
            key: Qt.Key_B
        }
    ]
    readonly property var colours: ["#f2483f", "#ff9f1c", "#ffd60a", "#34c759", "#3a86ff", "#ffffff", "#1c1c1e"]

    property string tool: "arrow"
    property string colour: colours[0]
    property int size: 1

    property var marks: []
    property var undone: []
    property var draft: null
    readonly property bool writing: draft?.tool === "text"

    property bool chordPending
    property bool stale
    property bool copied
    property bool saved
    property bool closing
    readonly property bool busy: grabbing || clipboard.running
    property bool grabbing
    readonly property string status: chordPending ? "C-x-" : saved ? "saved" : copied ? "copied" : ""

    function begin(x: real, y: real): void {
        finish();
        draft = {
            tool,
            colour,
            size,
            text: "",
            points: [Qt.point(x, y)]
        };
        if (writing) {
            writer.text = "";
            writer.forceActiveFocus();
        }
    }

    function extend(x: real, y: real): void {
        const point = Qt.point(x, y);
        const freehand = draft.tool === "pen" || draft.tool === "highlight";
        draft = Object.assign({}, draft, {
            points: freehand ? [...draft.points, point] : [draft.points[0], point]
        });
    }

    function finish(): void {
        const mark = draft;
        if (!mark)
            return;
        draft = null;
        keyboard.forceActiveFocus();
        const dragged = mark.points.length > 1 || mark.tool === "pen" || mark.tool === "highlight";
        if (mark.tool === "text" ? !mark.text.trim() : !dragged)
            return;
        marks = [...marks, mark];
        undone = [];
        copy();
    }

    function undo(): void {
        if (draft) {
            draft = null;
            keyboard.forceActiveFocus();
        } else if (marks.length) {
            undone = [...undone, marks[marks.length - 1]];
            marks = marks.slice(0, -1);
        }
        copy();
    }

    function redo(): void {
        if (!undone.length)
            return;
        marks = [...marks, undone[undone.length - 1]];
        undone = undone.slice(0, -1);
        copy();
    }

    function copy(): void {
        copied = false;
        saved = false;
        if (busy) {
            stale = true;
            return;
        }
        stale = false;
        if (!marks.length && !draft) {
            clipboard.command = ["sh", "-c", 'wl-copy --type image/png < "$1"', "sh", path];
            clipboard.running = true;
            return;
        }
        grabbing = true;
        const file = `${Quickshell.env("XDG_RUNTIME_DIR")}/caelestia-shot-${Quickshell.processId}-${Date.now()}.png`;
        CUtils.saveItem(canvas, `file://${file}`, () => {
            clipboard.command = ["sh", "-c", 'wl-copy --type image/png < "$1"; code=$?; rm -f "$1"; exit $code', "sh", file];
            clipboard.running = true;
            grabbing = false;
        }, () => {
            grabbing = false;
            settle();
        });
    }

    function settle(): void {
        if (stale)
            copy();
        else if (closing)
            destroy();
    }

    function save(): void {
        finish();
        const name = `Screenshot_${Qt.formatDateTime(new Date(), "yyyyMMdd_HHmmss")}.png`;
        CUtils.saveItem(canvas, `file://${Paths.pictures}/Screenshots/${name}`, () => saved = true);
    }

    function close(): void {
        finish();
        closing = true;
        if (!busy)
            settle();
    }

    function handleKey(event: var): bool {
        if ([Qt.Key_Control, Qt.Key_Shift, Qt.Key_Alt, Qt.Key_Meta].includes(event.key))
            return false;

        const ctrl = event.modifiers & Qt.ControlModifier;
        if (chordPending) {
            chordPending = false;
            if (ctrl && event.key === Qt.Key_C)
                close();
            else if (ctrl && event.key === Qt.Key_S)
                save();
            else if (event.key === Qt.Key_U)
                undo();
            return true;
        }
        if (event.key === Qt.Key_Escape) {
            if (writing)
                finish();
            else
                close();
            return true;
        }
        if (ctrl) {
            if (event.key === Qt.Key_X)
                chordPending = true;
            else if (event.key === Qt.Key_S)
                save();
            else if (event.key === Qt.Key_Y || (event.key === Qt.Key_Z && event.modifiers & Qt.ShiftModifier))
                redo();
            else if (event.key === Qt.Key_Z || event.key === Qt.Key_Slash)
                undo();
            else if (event.key === Qt.Key_C && !writing)
                copy();
            else
                return false;
            return true;
        }
        if (writing)
            return false;
        const picked = tools.find(t => t.key === event.key);
        if (picked)
            tool = picked.name;
        return !!picked;
    }

    title: "Screenshot"
    color: Colours.palette.m3surface
    surfaceFormat.opaque: false

    implicitWidth: Math.min(screen.width * 0.85, Math.max(minimumSize.width, canvas.width + contentItem.Tokens.padding.large * 2))
    implicitHeight: Math.min(screen.height * 0.85, Math.max(minimumSize.height, canvas.height + toolbar.implicitHeight + footer.implicitHeight + contentItem.Tokens.padding.large * 5))
    minimumSize.width: Math.max(toolbar.implicitWidth, footer.implicitWidth) + contentItem.Tokens.padding.large * 2
    minimumSize.height: 260

    contentItem.Config.screen: screen.name
    contentItem.Tokens.screen: screen.name

    Component.onCompleted: copy()
    onVisibleChanged: {
        if (visible)
            return;
        closing = true;
        if (!busy)
            destroy();
    }

    Process {
        id: clipboard

        onExited: code => {
            win.copied = code === 0 && !win.stale;
            Qt.callLater(win.settle);
        }
    }

    Timer {
        running: win.closing
        interval: 8000
        onTriggered: win.destroy()
    }

    Item {
        id: keyboard

        anchors.fill: parent
        focus: true
        Keys.onPressed: event => event.accepted = win.handleKey(event)
    }

    TextMetrics {
        id: widestStatus

        font: win.contentItem.Tokens.font.mono.small
        text: "copied"
    }

    RowLayout {
        id: toolbar

        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.margins: Tokens.padding.large
        spacing: Tokens.spacing.large * 1.5

        Repeater {
            model: win.tools

            Choice {
                required property var modelData

                hint: modelData.hint
                text: modelData.name
                selected: win.tool === modelData.name
                onPicked: {
                    win.finish();
                    win.tool = modelData.name;
                }
            }
        }

        Item {
            Layout.fillWidth: true
            Layout.minimumWidth: Tokens.spacing.large
        }

        StyledText {
            Layout.preferredWidth: widestStatus.advanceWidth
            horizontalAlignment: Text.AlignRight
            text: win.status
            font: Tokens.font.mono.small
            color: win.chordPending ? Colours.palette.m3primary : Colours.palette.m3onSurfaceVariant
        }

        Choice {
            hint: "C-x C-c"
            text: "close"
            onPicked: win.close()
        }
    }

    Rule {
        id: divider

        anchors.top: toolbar.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.topMargin: Tokens.padding.medium
    }

    RowLayout {
        id: footer

        anchors.bottom: parent.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.margins: Tokens.padding.large
        spacing: Tokens.spacing.large * 1.5

        RowLayout {
            spacing: Tokens.spacing.small

            Repeater {
                model: win.colours

                Rectangle {
                    id: swatch

                    required property string modelData
                    readonly property bool selected: win.colour === modelData

                    implicitWidth: 16
                    implicitHeight: 16
                    radius: 2
                    color: modelData
                    border.width: 1
                    border.color: Colours.palette.m3outlineVariant

                    Underline {
                        visible: swatch.selected
                        anchors.topMargin: 3
                    }

                    Press {
                        onClicked: win.colour = swatch.modelData
                    }
                }
            }
        }

        Repeater {
            model: ["thin", "medium", "thick"]

            Choice {
                required property string modelData
                required property int index

                text: modelData
                selected: win.size === index
                onPicked: win.size = index
            }
        }

        Item {
            Layout.fillWidth: true
        }

        Choice {
            hint: "C-/"
            text: "undo"
            available: win.marks.length > 0 || win.draft !== null
            onPicked: win.undo()
        }

        Choice {
            hint: "C-y"
            text: "redo"
            available: win.undone.length > 0
            onPicked: win.redo()
        }

        Choice {
            hint: "C-x C-s"
            text: "save"
            onPicked: win.save()
        }
    }

    Item {
        id: stage

        anchors.top: divider.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: footer.top
        anchors.margins: Tokens.padding.large

        Item {
            anchors.centerIn: parent
            width: canvas.width
            height: canvas.height
            scale: Math.min(1, stage.width / Math.max(1, width), stage.height / Math.max(1, height))

            Rectangle {
                anchors.fill: parent
                anchors.margins: -1
                color: "transparent"
                border.width: 1
                border.color: Colours.palette.m3outlineVariant
            }

            Item {
                id: canvas

                width: photo.implicitWidth / win.devicePixelRatio
                height: photo.implicitHeight / win.devicePixelRatio
                clip: true

                Image {
                    id: photo

                    anchors.fill: parent
                    source: win.photoUrl
                    cache: false
                }

                Repeater {
                    model: ScriptModel {
                        values: win.marks
                    }

                    Mark {
                        required property var modelData

                        mark: modelData
                        photo: win.photoUrl
                    }
                }

                Loader {
                    anchors.fill: parent
                    active: win.draft !== null

                    sourceComponent: Mark {
                        mark: win.draft
                        photo: win.photoUrl
                    }
                }
            }

            MouseArea {
                anchors.fill: parent
                cursorShape: win.tool === "text" ? Qt.IBeamCursor : Qt.CrossCursor
                preventStealing: true
                onPressed: event => win.begin(event.x, event.y)
                onPositionChanged: event => {
                    if (win.draft && !win.writing)
                        win.extend(event.x, event.y);
                }
                onReleased: {
                    if (!win.writing)
                        win.finish();
                }
            }

            TextEdit {
                id: writer

                x: win.draft?.points[0].x ?? 0
                y: win.draft?.points[0].y ?? 0
                visible: win.writing
                color: "transparent"
                selectionColor: "transparent"
                selectedTextColor: "transparent"
                textFormat: TextEdit.PlainText
                font.family: Tokens.font.body.small.family
                font.pixelSize: [18, 28, 44][win.draft?.size ?? 1]
                font.weight: Font.DemiBold
                cursorDelegate: Rectangle {
                    width: 2
                    color: win.draft?.colour ?? "transparent"
                    visible: writer.activeFocus
                }
                onTextChanged: {
                    if (win.writing)
                        win.draft = Object.assign({}, win.draft, {
                            text
                        });
                }
                Keys.onPressed: event => event.accepted = win.handleKey(event)
            }
        }
    }

    component Underline: Rectangle {
        anchors.top: parent.bottom
        width: parent.width
        height: 2
        color: Colours.palette.m3primary
    }

    component Press: MouseArea {
        anchors.fill: parent
        anchors.margins: -4
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
    }

    component Choice: Item {
        id: choice

        property alias text: label.text
        property alias hint: keys.text
        property bool selected
        property bool available: true

        signal picked

        implicitWidth: row.implicitWidth
        implicitHeight: row.implicitHeight

        Row {
            id: row

            spacing: Tokens.spacing.small

            StyledText {
                id: keys

                visible: text !== ""
                font: Tokens.font.mono.small
                color: choice.available ? Colours.palette.m3outline : Colours.palette.m3outlineVariant
            }

            StyledText {
                id: label

                font: choice.selected ? Tokens.font.mono.builders.small.weight(Font.Bold).build() : Tokens.font.mono.small
                color: !choice.available ? Colours.palette.m3outlineVariant : choice.selected || press.containsMouse ? Colours.palette.m3onSurface : Colours.palette.m3primary

                Underline {
                    visible: choice.selected
                }
            }
        }

        Press {
            id: press

            enabled: choice.available
            onClicked: choice.picked()
        }
    }
}

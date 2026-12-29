pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Caelestia
import Caelestia.Config
import qs.components
import qs.components.controls
import qs.services
import qs.utils

FloatingWindow {
    id: win

    required property string path

    readonly property url photoUrl: `file://${path}`
    readonly property var tools: [
        {
            name: "pen",
            icon: "edit",
            key: Qt.Key_P
        },
        {
            name: "highlight",
            icon: "ink_highlighter",
            key: Qt.Key_H
        },
        {
            name: "arrow",
            icon: "north_east",
            key: Qt.Key_A
        },
        {
            name: "box",
            icon: "rectangle",
            key: Qt.Key_R
        },
        {
            name: "ellipse",
            icon: "circle",
            key: Qt.Key_O
        },
        {
            name: "text",
            icon: "title",
            key: Qt.Key_T
        },
        {
            name: "pixelate",
            icon: "blur_on",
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
    readonly property string status: chordPending ? "C-x-" : saved ? "Saved" : copied ? "Copied" : ""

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
        keys.forceActiveFocus();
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
            keys.forceActiveFocus();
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
    color: Colours.tPalette.m3surface
    surfaceFormat.opaque: false

    implicitWidth: Math.min(screen.width * 0.85, Math.max(minimumSize.width, canvas.width + contentItem.Tokens.padding.large * 2))
    implicitHeight: Math.min(screen.height * 0.85, Math.max(minimumSize.height, canvas.height + toolbar.implicitHeight + contentItem.Tokens.padding.large * 3))
    minimumSize.width: toolbar.implicitWidth + contentItem.Tokens.padding.large * 2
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
        id: keys

        anchors.fill: parent
        focus: true
        Keys.onPressed: event => event.accepted = win.handleKey(event)
    }

    RowLayout {
        id: toolbar

        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.margins: Tokens.padding.large
        spacing: Tokens.spacing.medium

        Group {
            Repeater {
                model: win.tools

                IconButton {
                    required property var modelData

                    icon: modelData.icon
                    type: IconButton.Text
                    isToggle: true
                    checked: win.tool === modelData.name
                    color: internalChecked ? Colours.palette.m3primary : "transparent"
                    activeOnColour: Colours.palette.m3onPrimary
                    padding: Tokens.padding.small
                    onClicked: {
                        internalChecked = true;
                        win.finish();
                        win.tool = modelData.name;
                    }
                }
            }
        }

        Group {
            Repeater {
                model: win.colours

                Choice {
                    required property string modelData

                    chosen: win.colour === modelData
                    onPicked: win.colour = modelData

                    Rectangle {
                        anchors.centerIn: parent
                        implicitWidth: 18
                        implicitHeight: 18
                        radius: 9
                        color: parent.modelData
                        border.width: 1
                        border.color: Qt.alpha(Colours.palette.m3onSurface, 0.25)
                    }
                }
            }
        }

        Group {
            Repeater {
                model: [5, 9, 14]

                Choice {
                    required property int modelData
                    required property int index

                    chosen: win.size === index
                    onPicked: win.size = index

                    Rectangle {
                        anchors.centerIn: parent
                        implicitWidth: parent.modelData
                        implicitHeight: parent.modelData
                        radius: height / 2
                        color: Colours.palette.m3onSurface
                    }
                }
            }
        }

        StyledText {
            Layout.fillWidth: true
            Layout.minimumWidth: 60
            horizontalAlignment: Text.AlignRight
            text: win.status
            color: win.chordPending ? Colours.palette.m3primary : Colours.palette.m3onSurfaceVariant
        }

        Group {
            Action {
                icon: "undo"
                disabled: !win.marks.length && !win.draft
                onClicked: win.undo()
            }

            Action {
                icon: "redo"
                disabled: !win.undone.length
                onClicked: win.redo()
            }

            Action {
                icon: "save"
                onClicked: win.save()
            }

            Action {
                icon: "close"
                onClicked: win.close()
            }
        }
    }

    Item {
        id: stage

        anchors.top: toolbar.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: Tokens.padding.large

        Item {
            anchors.centerIn: parent
            width: canvas.width
            height: canvas.height
            scale: Math.min(1, stage.width / Math.max(1, width), stage.height / Math.max(1, height))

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

    component Group: StyledRect {
        default property alias content: row.data

        Layout.fillHeight: true
        implicitWidth: row.implicitWidth + Tokens.padding.extraSmall * 2
        implicitHeight: row.implicitHeight + Tokens.padding.extraSmall * 2
        radius: Tokens.rounding.large
        color: Colours.tPalette.m3surfaceContainer

        RowLayout {
            id: row

            anchors.centerIn: parent
            spacing: Tokens.spacing.extraSmall / 2
        }
    }

    component Choice: StyledRect {
        id: choice

        property bool chosen

        signal picked

        implicitWidth: 30
        implicitHeight: 30
        radius: height / 2
        border.width: chosen ? 2 : 0
        border.color: Colours.palette.m3primary

        StateLayer {
            onClicked: choice.picked()
        }
    }

    component Action: IconButton {
        type: IconButton.Text
        padding: Tokens.padding.small
    }
}

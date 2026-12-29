import QtQuick
import QtQuick.Layouts
import Caelestia.Config
import qs.components
import qs.services

GridLayout {
    id: root

    required property date month
    required property string today
    property string selected
    property var describe: key => null
    property bool heated: true
    property Component marks
    property var format: seconds => Practice.hours(seconds)
    property var strength: seconds => Math.min(1, 0.2 + seconds / 9000)
    property real cellHeight: heated ? 54 : 68
    signal picked(key: string)

    readonly property var cells: {
        const first = new Date(month.getFullYear(), month.getMonth(), 1);
        const offset = (first.getDay() + 6) % 7;
        const out = [];
        const last = new Date(month.getFullYear(), month.getMonth() + 1, 0).getDate();
        for (let i = 0; i < Math.ceil((offset + last) / 7) * 7; i++) {
            const d = new Date(first);
            d.setDate(1 - offset + i);
            out.push({
                key: Practice.dateKey(d),
                date: d.getDate(),
                inMonth: d.getMonth() === month.getMonth(),
                day: d
            });
        }
        return out;
    }

    function heat(seconds: real): color {
        if (seconds <= 0 || !heated)
            return "transparent";
        return Qt.alpha(Colours.palette.m3primary, strength(seconds));
    }

    function onHeat(seconds: real, rest: color): color {
        return heated && strength(seconds) > 0.6 ? Colours.palette.m3onPrimary : rest;
    }

    columns: 7
    rowSpacing: 6
    columnSpacing: 6

    Repeater {
        model: ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

        StyledText {
            required property string modelData

            Layout.fillWidth: true
            horizontalAlignment: Text.AlignHCenter
            text: modelData
            color: Colours.palette.m3onSurfaceVariant
            font: Tokens.font.body.small
        }
    }

    Repeater {
        model: root.cells

        StyledRect {
            id: cell

            required property var modelData
            readonly property var info: root.describe(modelData)
            readonly property real total: info?.total ?? 0
            readonly property bool isSelected: modelData.key === root.selected
            readonly property bool isToday: modelData.key === root.today

            Layout.fillWidth: true
            implicitHeight: root.cellHeight
            radius: Tokens.rounding.medium
            opacity: modelData.inMonth ? 1 : 0.35
            color: root.heat(total)
            border.width: isSelected || isToday ? 2 : 1
            border.color: isSelected ? Colours.palette.m3onSurface : isToday ? Colours.palette.m3primary : Colours.palette.m3outlineVariant

            StyledText {
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.margins: Tokens.padding.small
                text: cell.modelData.date
                color: root.onHeat(cell.total, cell.info?.off ? Colours.palette.m3outline : Colours.palette.m3onSurface)
                font: Tokens.font.body.small
            }

            StyledText {
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.margins: Tokens.padding.small
                visible: cell.total > 0
                text: root.format(cell.total)
                color: root.onHeat(cell.total, Colours.palette.m3onSurface)
                font: Tokens.font.mono.small
            }

            Loader {
                readonly property var info: cell.info

                anchors.fill: parent
                anchors.margins: Tokens.padding.small
                active: cell.info !== null
                sourceComponent: root.marks
            }

            MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    root.selected = cell.modelData.key;
                    root.picked(cell.modelData.key);
                }
            }
        }
    }
}

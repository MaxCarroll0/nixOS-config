import QtQuick
import Caelestia.Config
import qs.components
import qs.services

StyledRect {
    id: root

    property alias text: label.text
    property bool prominent

    implicitWidth: Math.max(label.implicitWidth + Tokens.padding.small * 2, implicitHeight)
    implicitHeight: label.implicitHeight + Tokens.padding.extraSmall * 2

    radius: Tokens.rounding.small
    color: prominent ? Colours.palette.m3primary : "transparent"
    border.width: prominent ? 0 : 1
    border.color: Colours.palette.m3outlineVariant

    StyledText {
        id: label

        anchors.centerIn: parent
        font: Tokens.font.mono.small
        color: root.prominent ? Colours.palette.m3onPrimary : Colours.palette.m3onSurface
    }
}

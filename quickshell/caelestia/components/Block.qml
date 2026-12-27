import QtQuick
import Caelestia.Config

StyledRect {
    property real implicitSize

    implicitWidth: implicitSize
    implicitHeight: implicitSize
    radius: Tokens.rounding.small
}

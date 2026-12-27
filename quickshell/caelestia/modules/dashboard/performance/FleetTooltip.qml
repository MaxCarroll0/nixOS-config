pragma ComponentBehavior: Bound

import QtQuick
import Caelestia.Config
import qs.components
import qs.services

StyledRect {
    id: root

    property var lines: []
    property var graph: null
    property point at
    property real boundsWidth
    property real boundsHeight
    readonly property real maxTextWidth: 280
    readonly property var rows: lines.map(line => Array.isArray(line[0]) ? line : [line])

    visible: lines.length > 0
    z: 10
    x: Math.max(0, Math.min(boundsWidth - width, at.x + 14))
    y: at.y + 14 + height > boundsHeight ? Math.max(0, at.y - 10 - height) : at.y + 14
    implicitWidth: column.implicitWidth + Tokens.padding.medium * 2
    implicitHeight: column.implicitHeight + Tokens.padding.small * 2
    radius: Tokens.rounding.small
    color: Colours.palette.m3surfaceContainerHighest

    Column {
        id: column

        anchors.centerIn: parent
        spacing: 1

        Repeater {
            model: root.rows

            delegate: Row {
                id: line

                required property var modelData
                required property int index

                spacing: 12

                Repeater {
                    model: line.modelData

                    delegate: Row {
                        id: cell

                        required property var modelData
                        readonly property bool marked: !!modelData[1]

                        spacing: 6

                        Rectangle {
                            y: (metrics.height - height) / 2
                            visible: cell.marked
                            implicitWidth: 8
                            implicitHeight: 8
                            radius: 2
                            color: cell.modelData[1] || "transparent"
                        }

                        StyledText {
                            id: label

                            width: Math.min(implicitWidth, root.maxTextWidth - (cell.marked ? 14 : 0))
                            text: cell.modelData[0]
                            font: line.index === 0 ? Tokens.font.body.medium : Tokens.font.body.small
                            color: line.index === 0 ? Colours.palette.m3onSurface : Colours.palette.m3onSurfaceVariant
                            wrapMode: Text.Wrap
                            maximumLineCount: 2
                            elide: Text.ElideRight
                        }

                        FontMetrics {
                            id: metrics

                            font: label.font
                        }
                    }
                }
            }
        }

        FleetSparkline {
            graph: root.graph
        }
    }
}

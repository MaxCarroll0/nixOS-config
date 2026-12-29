pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Shapes
import Caelestia.Config

Item {
    id: root

    required property var mark
    required property url photo

    readonly property var strokeWidths: [3, 6, 12]
    readonly property var textSizes: [18, 28, 44]
    readonly property int pixelBlock: 14

    readonly property point from: mark.points[0]
    readonly property point to: mark.points[mark.points.length - 1]
    readonly property rect box: Qt.rect(Math.min(from.x, to.x), Math.min(from.y, to.y), Math.abs(to.x - from.x), Math.abs(to.y - from.y))
    readonly property real strokeWidth: strokeWidths[mark.size] * (mark.tool === "highlight" ? 5 : 1)

    function curve(points: var): string {
        let path = `M ${points[0].x} ${points[0].y}`;
        for (let i = 1; i < points.length - 1; i++) {
            const next = points[i + 1];
            path += ` Q ${points[i].x} ${points[i].y} ${(points[i].x + next.x) / 2} ${(points[i].y + next.y) / 2}`;
        }
        return `${path} L ${to.x + 0.01} ${to.y}`;
    }

    function arrow(): string {
        const angle = Math.atan2(to.y - from.y, to.x - from.x);
        const length = Math.min(8 + strokeWidth * 3.5, Math.hypot(box.width, box.height));
        const barb = turn => `${to.x - length * Math.cos(angle + turn)} ${to.y - length * Math.sin(angle + turn)}`;
        return `M ${from.x} ${from.y} L ${to.x} ${to.y} M ${barb(0.5)} L ${to.x} ${to.y} L ${barb(-0.5)}`;
    }

    function ellipse(): string {
        const rx = box.width / 2;
        const ry = box.height / 2;
        const y = box.y + ry;
        return `M ${box.x} ${y} A ${rx} ${ry} 0 0 1 ${box.right} ${y} A ${rx} ${ry} 0 0 1 ${box.x} ${y} Z`;
    }

    function outline(): string {
        switch (mark.tool) {
        case "arrow":
            return arrow();
        case "box":
            return `M ${box.x} ${box.y} H ${box.right} V ${box.bottom} H ${box.x} Z`;
        case "ellipse":
            return ellipse();
        default:
            return curve(mark.points);
        }
    }

    anchors.fill: parent

    Loader {
        anchors.fill: parent
        sourceComponent: root.mark.tool === "text" ? label : root.mark.tool === "pixelate" ? mosaic : stroke
    }

    Component {
        id: stroke

        Shape {
            preferredRendererType: Shape.CurveRenderer
            opacity: root.mark.tool === "highlight" ? 0.4 : 1
            layer.enabled: root.mark.tool === "highlight"

            ShapePath {
                strokeColor: root.mark.colour
                strokeWidth: root.strokeWidth
                fillColor: "transparent"
                capStyle: ShapePath.RoundCap
                joinStyle: ShapePath.RoundJoin

                PathSvg {
                    path: root.outline()
                }
            }
        }
    }

    Component {
        id: label

        Item {
            Text {
                x: root.from.x
                y: root.from.y
                text: root.mark.text
                textFormat: Text.PlainText
                color: root.mark.colour
                font.family: Tokens.font.body.small.family
                font.pixelSize: root.textSizes[root.mark.size]
                font.weight: Font.DemiBold
            }
        }
    }

    Component {
        id: mosaic

        Item {
            Item {
                x: root.box.x
                y: root.box.y
                width: root.box.width
                height: root.box.height
                clip: true

                Image {
                    x: -root.box.x
                    y: -root.box.y
                    width: root.width
                    height: root.height
                    source: root.photo
                    sourceSize: Qt.size(Math.ceil(root.width / root.pixelBlock), Math.ceil(root.height / root.pixelBlock))
                    smooth: false
                }
            }
        }
    }
}

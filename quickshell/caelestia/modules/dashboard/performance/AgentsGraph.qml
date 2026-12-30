import QtQuick
import Caelestia.Config
import qs.components
import qs.services

Item {
    id: root

    required property AgentsModel agents
    readonly property real axisWidth: 60
    readonly property var totals: agents.buckets.map((_, i) => agents.stacks.reduce((sum, stack) => sum + stack.values[i], 0))
    readonly property var axis: scale(Math.max(0, ...agents.stacks.map(stack => Math.max(...stack.values))))
    readonly property real ceiling: axis.length ? axis[axis.length - 1] : 1
    readonly property real slot: plot.width / Math.max(1, agents.buckets.length)
    readonly property bool unfinished: agents.buckets.length > 1 && agents.now < agents.span[1]
    property int hovered: -1

    implicitHeight: 230

    function scale(peak: real): var {
        if (peak <= 0)
            return [];
        const units = agents.measure === "time" ? [60, 300, 600, 900, 1800, 3600, 7200, 14400, 21600, 43200, 86400, 172800, 345600] : [];
        let step = units.find(unit => peak / unit <= 3);
        if (step === undefined) {
            const power = Math.pow(10, Math.floor(Math.log10(peak / 3)));
            step = [1, 2, 5, 10].map(n => n * power).find(n => peak / n <= 3);
        }
        const out = [];
        for (let i = 1; i <= Math.ceil(peak / step); i++)
            out.push(i * step);
        return out;
    }

    function slotAt(x: real): int {
        return Math.max(0, Math.min(agents.buckets.length - 1, Math.floor(x / slot)));
    }

    function slopes(points: var): var {
        const rise = points.slice(1).map((point, i) => (point[1] - points[i][1]) / (point[0] - points[i][0]));
        return points.map((_, i) => {
            const before = rise[i - 1] ?? 0, after = rise[i] ?? 0;
            return before * after <= 0 ? 0 : 2 * before * after / (before + after);
        });
    }

    function trace(ctx: var, points: var, from: int, to: int): void {
        const slope = slopes(points);
        ctx.beginPath();
        ctx.moveTo(points[from][0], points[from][1]);
        for (let i = from + 1; i <= to; i++) {
            const [x0, y0] = points[i - 1], [x1, y1] = points[i];
            const third = (x1 - x0) / 3;
            ctx.bezierCurveTo(x0 + third, y0 + slope[i - 1] * third, x1 - third, y1 - slope[i] * third, x1, y1);
        }
        ctx.stroke();
    }

    function tick(value: real): string {
        const text = agents.format(value);
        return agents.measure === "time" ? text.replace(" 0m", "") : text.replace(/\.0+(?=\D|$)/, "");
    }

    function heading(index: int): string {
        const at = new Date(agents.buckets[index] * 1000);
        const date = at.toLocaleDateString(Qt.locale(), "ddd d MMM");
        const pad = hour => `${String(hour).padStart(2, "0")}:00`;
        return agents.hourly ? `${date}, ${pad(at.getHours())} to ${pad((at.getHours() + 1) % 24)}` : date;
    }

    readonly property var marks: {
        const out = [];
        const day = agents.span[1] - agents.span[0] <= 2 * 86400;
        const spacing = Math.ceil(66 / Math.max(slot, 0.1));
        let last = -spacing;
        agents.buckets.forEach((at, i) => {
            const d = new Date(at * 1000);
            const wanted = agents.hourly ? day ? d.getHours() % 3 === 0 : d.getHours() === 0 : true;
            if (!wanted || i - last < spacing || (i + 0.5) * slot < 28)
                return;
            last = i;
            out.push({
                x: (i + 0.5) * slot,
                text: day && agents.hourly ? `${String(d.getHours()).padStart(2, "0")}:00` : d.toLocaleDateString(Qt.locale(), agents.hourly ? "ddd d" : "d MMM")
            });
        });
        return out;
    }

    Item {
        id: plot

        anchors.fill: parent
        anchors.leftMargin: root.axisWidth
        anchors.topMargin: 8
        anchors.bottomMargin: 20

        Repeater {
            model: root.axis

            Item {
                id: line

                required property real modelData

                y: plot.height * (1 - modelData / root.ceiling)
                width: plot.width

                Rectangle {
                    width: parent.width
                    height: 1
                    color: Qt.alpha(Colours.palette.m3onSurface, 0.1)
                }

                StyledText {
                    anchors.right: parent.left
                    anchors.rightMargin: 6
                    anchors.verticalCenter: parent.top
                    text: root.tick(line.modelData)
                    font: Tokens.font.body.small
                    color: Colours.palette.m3onSurfaceVariant
                }
            }
        }

        Rectangle {
            visible: root.hovered >= 0
            x: (root.hovered + 0.5) * root.slot
            width: 1
            height: parent.height
            color: Qt.alpha(Colours.palette.m3onSurface, 0.35)
        }

        Canvas {
            id: canvas

            anchors.fill: parent

            readonly property var inputs: [root.agents.stacks, root.ceiling, root.slot, height, root.unfinished]

            onInputsChanged: requestPaint()
            onPaint: {
                const ctx = getContext("2d");
                ctx.reset();
                ctx.lineWidth = 2;
                ctx.lineJoin = "round";
                ctx.lineCap = "round";
                for (const stack of [...root.agents.stacks].reverse()) {
                    const points = stack.values.map((value, i) => [(i + 0.5) * root.slot, height - value / root.ceiling * height]);
                    ctx.strokeStyle = stack.colour;
                    const last = points.length - 1;
                    const settled = root.unfinished ? last - 1 : last;
                    ctx.globalAlpha = 1;
                    root.trace(ctx, points, 0, settled);
                    ctx.globalAlpha = 0.35;
                    if (settled < last)
                        root.trace(ctx, points, settled, last);
                }
            }
        }

        Repeater {
            model: root.hovered < 0 ? [] : root.agents.stacks

            Rectangle {
                required property var modelData

                x: (root.hovered + 0.5) * root.slot - width / 2
                y: plot.height * (1 - modelData.values[Math.max(0, root.hovered)] / root.ceiling) - height / 2
                width: 8
                height: 8
                radius: 4
                color: modelData.colour
            }
        }

        Rectangle {
            anchors.bottom: parent.bottom
            width: parent.width
            height: 1
            color: Qt.alpha(Colours.palette.m3onSurface, 0.3)
        }

        Repeater {
            model: root.marks

            StyledText {
                required property var modelData

                x: Math.max(0, Math.min(plot.width - width, modelData.x - width / 2))
                y: plot.height + 4
                text: modelData.text
                font: Tokens.font.body.small
                color: Colours.palette.m3onSurfaceVariant
            }
        }

        MouseArea {
            anchors.fill: parent
            hoverEnabled: true
            acceptedButtons: root.agents.hourly ? Qt.NoButton : Qt.LeftButton
            onPositionChanged: event => root.hovered = root.slotAt(event.x)
            onExited: root.hovered = -1
            onClicked: event => root.agents.day = root.agents.dateKey(root.agents.buckets[root.slotAt(event.x)])
        }

        StyledText {
            anchors.centerIn: parent
            visible: root.axis.length === 0
            text: root.agents.loading ? "Loading usage" : root.agents.error ? "Usage could not be loaded" : root.agents.rows.length ? "Every series is hidden" : "No usage in this period"
            color: Colours.palette.m3onSurfaceVariant
        }
    }

    StyledRect {
        id: tip

        readonly property var parts: root.hovered < 0 ? [] : root.agents.stacks.filter(stack => stack.values[root.hovered] > 0).sort((a, b) => b.values[root.hovered] - a.values[root.hovered])

        visible: root.hovered >= 0
        x: {
            const centre = plot.x + (root.hovered + 0.5) * root.slot;
            return centre + 14 + width > root.width ? centre - 14 - width : centre + 14;
        }
        y: 4
        z: 1
        width: list.implicitWidth + Tokens.padding.medium * 2
        height: list.implicitHeight + Tokens.padding.small * 2
        radius: Tokens.rounding.small
        color: Colours.palette.m3surfaceContainerHighest

        Column {
            id: list

            anchors.centerIn: parent
            spacing: 2

            StyledText {
                text: root.hovered < 0 ? "" : `${root.heading(root.hovered)}: ${root.agents.format(root.totals[root.hovered] ?? 0)}`
                font: Tokens.font.body.builders.small.weight(Font.Medium).build()
            }

            Repeater {
                model: tip.parts

                Row {
                    id: part

                    required property var modelData

                    spacing: 6

                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: 10
                        height: 10
                        radius: 2
                        color: part.modelData.colour
                    }

                    StyledText {
                        text: `${root.agents.format(part.modelData.values[Math.max(0, root.hovered)])}  ${part.modelData.key}`
                        font: Tokens.font.body.small
                    }
                }
            }
        }
    }
}

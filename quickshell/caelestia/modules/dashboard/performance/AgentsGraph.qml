import QtQuick
import Caelestia.Config
import qs.components
import qs.services

Item {
    id: root

    required property AgentsModel agents
    readonly property real axisWidth: 60
    readonly property var totals: agents.buckets.map((_, i) => agents.stacks.reduce((sum, stack) => sum + stack.values[i], 0))
    readonly property var axis: scale(Math.max(...totals, 0))
    readonly property real ceiling: axis.length ? axis[axis.length - 1] : 1
    readonly property real slot: plot.width / Math.max(1, agents.buckets.length)
    readonly property real barWidth: Math.max(2, Math.min(24, slot - 2))
    property int hovered: -1

    implicitHeight: 180

    function scale(peak: real): var {
        if (peak <= 0)
            return [];
        const units = agents.measure === "time" ? [60, 300, 600, 900, 1800, 3600, 7200, 14400, 21600, 43200, 86400, 172800, 345600] : [];
        let step = units.find(unit => peak / unit <= 4);
        if (step === undefined) {
            const power = Math.pow(10, Math.floor(Math.log10(peak / 4)));
            step = [1, 2, 5, 10].map(n => n * power).find(n => peak / n <= 4);
        }
        const out = [];
        for (let i = 1; i <= Math.ceil(peak / step); i++)
            out.push(i * step);
        return out;
    }

    function barAt(x: real): int {
        return Math.max(0, Math.min(agents.buckets.length - 1, Math.floor(x / slot)));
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
            if (!wanted || i - last < spacing)
                return;
            last = i;
            out.push({
                x: (i + (agents.hourly ? 0 : 0.5)) * slot,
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
            x: root.hovered * root.slot
            width: root.slot
            height: parent.height
            color: Qt.alpha(Colours.palette.m3onSurface, 0.08)
        }

        Canvas {
            id: canvas

            anchors.fill: parent

            readonly property var inputs: [root.agents.stacks, root.ceiling, root.slot, height]

            onInputsChanged: requestPaint()
            onPaint: {
                const ctx = getContext("2d");
                ctx.reset();
                const {
                    stacks,
                    buckets
                } = root.agents;
                const left = (root.slot - root.barWidth) / 2;
                for (let i = 0; i < buckets.length; i++) {
                    let base = height;
                    const parts = stacks.filter(stack => stack.values[i] > 0);
                    parts.forEach((stack, n) => {
                        const tall = stack.values[i] / root.ceiling * height;
                        const top = n === parts.length - 1;
                        const gap = !top && tall > 4 ? 2 : 0;
                        const drawn = Math.max(tall - gap, top ? 1 : 0.5);
                        const x = i * root.slot + left, y = base - tall + gap;
                        const radius = top ? Math.min(4, root.barWidth / 2, drawn) : 0;
                        ctx.fillStyle = stack.colour;
                        ctx.beginPath();
                        ctx.moveTo(x, y + drawn);
                        ctx.lineTo(x, y + radius);
                        ctx.quadraticCurveTo(x, y, x + radius, y);
                        ctx.lineTo(x + root.barWidth - radius, y);
                        ctx.quadraticCurveTo(x + root.barWidth, y, x + root.barWidth, y + radius);
                        ctx.lineTo(x + root.barWidth, y + drawn);
                        ctx.fill();
                        base -= tall;
                    });
                }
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

                x: Math.max(0, Math.min(plot.width - width, root.agents.hourly ? modelData.x : modelData.x - width / 2))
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
            onPositionChanged: event => root.hovered = root.barAt(event.x)
            onExited: root.hovered = -1
            onClicked: event => root.agents.day = root.agents.dateKey(root.agents.buckets[root.barAt(event.x)])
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

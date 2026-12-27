pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Caelestia.Config
import qs.components
import qs.components.controls
import qs.services

Item {
    id: root

    readonly property real listHeight: 420

    implicitWidth: 1000
    implicitHeight: layout.implicitHeight + Tokens.padding.medium

    Component.onCompleted: Agenda.refresh()

    function duration(effort: string): string {
        const [h, m] = effort.split(":").map(Number);
        if (!effort || isNaN(m))
            return effort;
        return [h ? `${h} h` : "", m ? `${m} min` : ""].filter(Boolean).join(" ");
    }

    function due(deadline: string): string {
        if (!deadline)
            return "";
        if (deadline === Qt.formatDate(new Date(), "yyyy-MM-dd"))
            return "due today";
        return `due ${Qt.formatDate(new Date(deadline), "d MMM")}`;
    }

    RowLayout {
        id: layout

        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: Tokens.padding.medium
        anchors.topMargin: Tokens.padding.small
        spacing: Tokens.spacing.extraLarge

        ColumnLayout {
            Layout.fillWidth: true
            Layout.preferredWidth: 620
            Layout.alignment: Qt.AlignTop
            spacing: Tokens.spacing.medium

            RowLayout {
                Layout.fillWidth: true
                spacing: Tokens.spacing.small

                StyledText {
                    text: "Today"
                    font: Tokens.font.body.builders.large.weight(Font.Medium).build()
                }

                StyledText {
                    Layout.fillWidth: true
                    text: Agenda.old ? `Emacs is not answering. As of ${Agenda.updated}` : new Date().toLocaleDateString(Qt.locale(), "dddd d MMMM")
                    color: Agenda.old ? Colours.palette.m3error : Colours.palette.m3onSurfaceVariant
                    font: Tokens.font.body.small
                    elide: Text.ElideRight
                }

            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 0

                StyledText {
                    visible: Agenda.sorts.length > 0
                    text: "Sort by"
                    color: Colours.palette.m3onSurfaceVariant
                    font: Tokens.font.body.small
                }

                Repeater {
                    model: Agenda.sorts

                    TextButton {
                        required property var modelData

                        text: modelData.label
                        type: TextButton.Text
                        horizontalPadding: Tokens.padding.small
                        onClicked: Agenda.act({
                            do: "sort",
                            id: modelData.id
                        })
                    }
                }
            }

            Flickable {
                Layout.fillWidth: true
                implicitHeight: Math.min(root.listHeight, tasks.implicitHeight)
                contentHeight: tasks.implicitHeight
                boundsBehavior: Flickable.StopAtBounds
                clip: true
                opacity: Agenda.old ? 0.6 : 1

                ColumnLayout {
                    id: tasks

                    width: parent.width
                    spacing: Tokens.spacing.extraSmall

                    Repeater {
                        model: Agenda.today

                        Task {}
                    }

                    StyledText {
                        visible: Agenda.today.length === 0
                        text: Agenda.data ? "Nothing planned for today." : "Waiting for Emacs."
                        color: Colours.palette.m3onSurfaceVariant
                    }

                    StyledText {
                        Layout.topMargin: Tokens.spacing.medium
                        visible: Agenda.open.length > 0
                        text: "Other open tasks"
                        font: Tokens.font.body.builders.medium.weight(Font.Medium).build()
                    }

                    Repeater {
                        model: Agenda.open

                        Task {}
                    }
                }
            }
        }

        ColumnLayout {
            Layout.preferredWidth: 320
            Layout.maximumWidth: 320
            Layout.alignment: Qt.AlignTop
            spacing: Tokens.spacing.small

            Repeater {
                model: Agenda.buttons

                RowLayout {
                    id: action

                    required property var modelData

                    Layout.fillWidth: true
                    spacing: Tokens.spacing.extraSmall

                    TextButton {
                        Layout.fillWidth: true
                        text: action.modelData.label
                        type: TextButton.Tonal
                        disabled: Agenda.busy
                        onClicked: Agenda.act({
                            do: "button",
                            id: action.modelData.id
                        })
                    }

                    IconButton {
                        icon: "auto_awesome"
                        type: IconButton.Text
                        disabled: Agenda.busy
                        onClicked: Agenda.act({
                            do: "skill",
                            id: action.modelData.id
                        })
                    }
                }
            }

            StyledText {
                Layout.fillWidth: true
                visible: Agenda.message !== ""
                text: Agenda.message
                color: Colours.palette.m3onSurfaceVariant
                font: Tokens.font.body.small
                wrapMode: Text.WordWrap
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.topMargin: Tokens.spacing.medium
                visible: (Agenda.results?.session ?? "") !== ""
                spacing: Tokens.spacing.small

                RowLayout {
                    Layout.fillWidth: true

                    StyledText {
                        Layout.fillWidth: true
                        text: Agenda.results?.error || (Agenda.results?.status === "running" ? "Claude is thinking" : "Suggestions")
                        color: Agenda.results?.error ? Colours.palette.m3error : Colours.palette.m3onSurface
                        font: Tokens.font.body.builders.medium.weight(Font.Medium).build()
                        elide: Text.ElideRight
                    }

                    LoadingIndicator {
                        visible: Agenda.results?.status === "running"
                        implicitSize: 24
                    }

                    TextButton {
                        visible: Agenda.results?.status !== "running"
                        text: "Open"
                        type: TextButton.Text
                        onClicked: Agenda.act({
                            do: "chat",
                            id: Agenda.results.session
                        })
                    }
                }

                Repeater {
                    model: Agenda.results?.items ?? []

                    ColumnLayout {
                        id: suggestion

                        required property var modelData

                        Layout.fillWidth: true
                        spacing: 0

                        StyledText {
                            Layout.fillWidth: true
                            text: suggestion.modelData.text
                            wrapMode: Text.WordWrap
                        }

                        StyledText {
                            Layout.fillWidth: true
                            visible: text !== ""
                            text: suggestion.modelData.reason
                            color: Colours.palette.m3onSurfaceVariant
                            font: Tokens.font.body.small
                            wrapMode: Text.WordWrap
                        }
                    }
                }
            }
        }
    }

    component Task: StyledRect {
        id: task

        required property var modelData
        readonly property bool late: !modelData.done && modelData.deadline !== "" && modelData.deadline <= Qt.formatDate(new Date(), "yyyy-MM-dd")
        readonly property string details: [modelData.time, ["TODO", "DONE"].includes(modelData.todo) ? "" : modelData.todo.toLowerCase(), modelData.priority ? `priority ${modelData.priority}` : "", root.duration(modelData.effort), root.due(modelData.deadline)].filter(Boolean).join(" · ")

        Layout.fillWidth: true
        implicitHeight: Math.max(44, row.implicitHeight + Tokens.padding.extraSmall * 2)
        radius: Tokens.rounding.medium
        color: Colours.palette.m3surfaceContainerHigh

        RowLayout {
            id: row

            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.leftMargin: Tokens.padding.small
            anchors.rightMargin: Tokens.padding.small
            spacing: Tokens.spacing.small

            IconButton {
                visible: task.modelData.todo !== ""
                icon: task.modelData.done ? "check_box" : "check_box_outline_blank"
                type: IconButton.Text
                disabled: Agenda.busy
                onClicked: Agenda.tick(task.modelData)
            }

            MaterialIcon {
                visible: task.modelData.todo === ""
                Layout.preferredWidth: 32
                horizontalAlignment: Text.AlignHCenter
                text: "event"
                color: Colours.palette.m3onSurfaceVariant
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 0

                StyledText {
                    Layout.fillWidth: true
                    opacity: task.modelData.done ? 0.5 : 1
                    text: task.modelData.title
                    font: Tokens.font.body.medium
                    elide: Text.ElideRight
                }

                StyledText {
                    Layout.fillWidth: true
                    visible: text !== "" && !task.modelData.done
                    text: task.details
                    color: task.late ? Colours.palette.m3error : Colours.palette.m3onSurfaceVariant
                    font: Tokens.font.body.small
                    elide: Text.ElideRight
                }
            }

            IconButton {
                visible: task.modelData.todo !== "" && !task.modelData.done && task.modelData.kind === "today"
                icon: "event_upcoming"
                type: IconButton.Text
                disabled: Agenda.busy
                onClicked: Agenda.defer(task.modelData)
            }
        }
    }
}

pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Caelestia.Config
import qs.components
import qs.components.containers
import qs.components.controls
import qs.services

ColumnLayout {
    id: root

    readonly property bool locked: Vpn.busy !== ""
    property bool showAll

    width: 280
    spacing: Tokens.spacing.small

    Component.onCompleted: Vpn.refresh()

    StyledText {
        Layout.topMargin: Tokens.padding.medium
        text: "Proton VPN"
        font: Tokens.font.body.builders.medium.weight(Font.Medium).build()
    }

    StyledText {
        Layout.fillWidth: true
        text: {
            if (!Vpn.present)
                return "No status from vpn-status";
            if (Vpn.busy)
                return `Working: ${Vpn.busy}`;
            if (Vpn.failed)
                return `Failed: ${Vpn.failed}, previous peer kept`;
            if (!Vpn.enabled)
                return "Disabled: traffic leaves in the clear";
            return Vpn.up ? "Connected" : "Tunnel down";
        }
        color: Vpn.failed || (Vpn.present && !Vpn.busy && (!Vpn.enabled || !Vpn.up)) ? Colours.palette.m3error : Colours.palette.m3onSurfaceVariant
        font: Tokens.font.body.small
        wrapMode: Text.WordWrap
    }

    GridLayout {
        Layout.topMargin: Tokens.spacing.small
        Layout.fillWidth: true
        columns: 2
        columnSpacing: Tokens.spacing.medium
        rowSpacing: Tokens.spacing.extraSmall

        Field {
            text: "Country"
        }
        Value {
            text: Vpn.country ? `${Vpn.nameOf(Vpn.country)}${Vpn.secureCore ? " via Secure Core" : ""}` : "unknown"
        }
        Field {
            text: "Server"
        }
        Value {
            text: Vpn.server || "unknown"
        }
        Field {
            text: "Endpoint"
        }
        Value {
            text: Vpn.endpoint || "none"
        }
        Field {
            text: "Handshake"
        }
        Value {
            text: Vpn.age(Vpn.handshakeAge)
        }
        Field {
            text: "Traffic"
        }
        Value {
            text: `↓ ${Vpn.bytes(Vpn.rx)}  ↑ ${Vpn.bytes(Vpn.tx)}`
        }
    }

    StyledText {
        Layout.topMargin: Tokens.spacing.medium
        text: "Exit country"
        color: Colours.palette.m3onSurfaceVariant
        font: Tokens.font.body.small
    }

    Flow {
        Layout.fillWidth: true
        spacing: Tokens.spacing.small

        Repeater {
            model: Vpn.pinned

            TextButton {
                id: chip

                required property string modelData

                type: TextButton.Tonal
                internalChecked: Vpn.country === modelData
                disabled: root.locked || !Vpn.offers(modelData)
                text: modelData
                font: Tokens.font.mono.small
                onClicked: Vpn.run(`country-${modelData}`)

                ToolTip.visible: chip.hovered
                ToolTip.delay: 300
                ToolTip.text: Vpn.nameOf(modelData)
            }
        }
    }

    IconTextButton {
        Layout.fillWidth: true
        type: TextButton.Text
        icon: root.showAll ? "expand_less" : "expand_more"
        text: Vpn.catalogue.length > 0 ? `All countries (${Vpn.catalogue.length})` : "All countries (loading)"
        verticalPadding: Tokens.padding.extraSmall
        onClicked: root.showAll = !root.showAll
    }

    StyledListView {
        id: all

        Layout.fillWidth: true
        implicitHeight: Math.min(contentHeight, 240)
        visible: root.showAll && Vpn.catalogue.length > 0
        clip: true
        spacing: Tokens.spacing.extraSmall
        model: Vpn.catalogue

        delegate: Item {
            id: row

            required property var modelData
            readonly property bool current: Vpn.country === modelData.code
            readonly property bool usable: !root.locked && Vpn.offers(modelData.code)

            width: all.width
            implicitHeight: rowLayout.implicitHeight + Tokens.padding.extraSmall * 2

            StyledRect {
                anchors.fill: parent
                radius: Tokens.rounding.small
                color: row.current ? Colours.palette.m3secondaryContainer : "transparent"
            }

            StateLayer {
                radius: Tokens.rounding.small
                disabled: !row.usable || row.current
                onClicked: Vpn.run(`country-${row.modelData.code}`)
            }

            RowLayout {
                id: rowLayout

                anchors.fill: parent
                anchors.leftMargin: Tokens.padding.small
                anchors.rightMargin: Tokens.padding.small
                spacing: Tokens.spacing.medium
                opacity: row.usable || row.current ? 1 : 0.4

                StyledText {
                    text: row.modelData.code
                    font: Tokens.font.mono.small
                    color: Colours.palette.m3onSurfaceVariant
                }

                StyledText {
                    Layout.fillWidth: true
                    text: row.modelData.name
                    elide: Text.ElideRight
                    font: Tokens.font.body.small
                }

                MaterialIcon {
                    visible: row.modelData.secureCore
                    text: "shield"
                    color: Colours.palette.m3onSurfaceVariant
                }
            }
        }
    }

    RowLayout {
        Layout.topMargin: Tokens.spacing.medium
        Layout.fillWidth: true
        spacing: Tokens.spacing.small

        IconTextButton {
            Layout.fillWidth: true
            icon: "shuffle"
            text: "Re-pick"
            disabled: root.locked || !Vpn.enabled
            inactiveColour: Colours.palette.m3primaryContainer
            inactiveOnColour: Colours.palette.m3onPrimaryContainer
            verticalPadding: Tokens.padding.extraSmall
            onClicked: Vpn.run("repick")
        }

        IconTextButton {
            Layout.fillWidth: true
            icon: "shield"
            text: "Secure Core"
            internalChecked: Vpn.secureCore
            disabled: root.locked || !Vpn.enabled || !(Vpn.secureCore || (Vpn.byCode[Vpn.country]?.secureCore ?? true))
            inactiveColour: Colours.palette.m3secondaryContainer
            inactiveOnColour: Colours.palette.m3onSecondaryContainer
            verticalPadding: Tokens.padding.extraSmall
            onClicked: Vpn.run("secure-core")
        }
    }

    IconTextButton {
        Layout.fillWidth: true
        icon: Vpn.enabled ? "lock_open" : "vpn_lock"
        text: Vpn.enabled ? "Disable tunnel" : "Enable tunnel"
        disabled: root.locked
        inactiveColour: Vpn.enabled ? Colours.palette.m3errorContainer : Colours.palette.m3primary
        inactiveOnColour: Vpn.enabled ? Colours.palette.m3onErrorContainer : Colours.palette.m3onPrimary
        verticalPadding: Tokens.padding.extraSmall
        onClicked: Vpn.run(Vpn.enabled ? "disable" : "enable")
    }

    component Field: StyledText {
        color: Colours.palette.m3onSurfaceVariant
        font: Tokens.font.body.small
    }

    component Value: StyledText {
        Layout.fillWidth: true
        horizontalAlignment: Text.AlignRight
        elide: Text.ElideLeft
        font: Tokens.font.mono.small
    }
}

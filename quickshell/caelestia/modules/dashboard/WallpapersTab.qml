pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import Caelestia.Config
import qs.components
import qs.components.controls
import qs.services

Item {
    id: root

    readonly property var modes: [
        {
            name: "light",
            title: "Light",
            icon: "light_mode"
        },
        {
            name: "dusk",
            title: "Dusk",
            icon: "wb_twilight"
        },
        {
            name: "dark",
            title: "Dark",
            icon: "dark_mode"
        }
    ]
    readonly property int perRow: 5
    readonly property real thumbWidth: WallpaperClasses.thumbSize.width
    readonly property real thumbHeight: WallpaperClasses.thumbSize.height

    readonly property string mode: WallpaperClasses.mode
    readonly property var wallpapers: WallpaperClasses.wallpapers

    function choose(path: string): void {
        Quickshell.execDetached(["wallpaper-theme", "set", path]);
    }

    implicitWidth: layout.implicitWidth
    implicitHeight: layout.implicitHeight

    Timer {
        interval: root.wallpapers.length ? Tokens.anim.durations.expressiveDefaultSpatial : 0
        running: root.visible
        onTriggered: WallpaperClasses.refresh()
    }

    ColumnLayout {
        id: layout

        anchors.fill: parent
        spacing: Tokens.spacing.medium

        RowLayout {
            Layout.fillWidth: true
            spacing: Tokens.spacing.small

            StyledText {
                Layout.leftMargin: Tokens.padding.small
                Layout.fillWidth: true
                text: root.mode ? `Now ${root.mode}` : ""
                font: Tokens.font.label.small
                color: Colours.palette.m3outline
            }

            IconButton {
                type: IconButton.Tonal
                icon: "visibility"
                isRound: true
                onClicked: {
                    ShellState.forActive().dashboard = false;
                    Quickshell.execDetached(["hyprctl", "dispatch", "function() wm.view() end"]);
                }
            }

            IconButton {
                type: IconButton.Tonal
                icon: "shuffle"
                isRound: true
                onClicked: Quickshell.execDetached(["wallpaper-theme", "next"])
            }
        }

        Repeater {
            model: root.modes

            StyledRect {
                id: section

                required property var modelData
                readonly property var entries: root.wallpapers.filter(w => w.class === modelData.name)

                Layout.fillWidth: true
                visible: entries.length > 0
                implicitWidth: body.implicitWidth + Tokens.padding.large * 2
                implicitHeight: body.implicitHeight + Tokens.padding.large * 2
                radius: Tokens.rounding.large
                color: Colours.tPalette.m3surfaceContainer

                ColumnLayout {
                    id: body

                    anchors.fill: parent
                    anchors.margins: Tokens.padding.large
                    spacing: Tokens.spacing.small

                    RowLayout {
                        spacing: Tokens.spacing.small

                        MaterialIcon {
                            text: section.modelData.icon
                            color: section.modelData.name === root.mode ? Colours.palette.m3primary : Colours.palette.m3onSurfaceVariant
                        }

                        StyledText {
                            text: section.modelData.title
                            font: Tokens.font.title.small
                            color: section.modelData.name === root.mode ? Colours.palette.m3primary : Colours.palette.m3onSurfaceVariant
                        }
                    }

                    GridLayout {
                        columns: root.perRow
                        rowSpacing: Tokens.spacing.small
                        columnSpacing: Tokens.spacing.small

                        Repeater {
                            model: section.entries

                            Item {
                                id: thumb

                                required property var modelData
                                readonly property bool current: modelData.path === Wallpapers.actualCurrent

                                implicitWidth: root.thumbWidth
                                implicitHeight: root.thumbHeight

                                ClipRect {
                                    anchors.fill: parent
                                    radius: Tokens.rounding.medium
                                    color: Colours.tPalette.m3surfaceContainerHigh

                                    Image {
                                        id: picture

                                        property bool late: false

                                        anchors.fill: parent
                                        asynchronous: true
                                        fillMode: Image.PreserveAspectCrop
                                        sourceSize: WallpaperClasses.thumbSize
                                        source: `file://${thumb.modelData.path}`
                                        opacity: status === Image.Ready ? 1 : 0
                                        Component.onCompleted: late = status !== Image.Ready

                                        Behavior on opacity {
                                            enabled: picture.late

                                            Anim {
                                                type: Anim.DefaultEffects
                                            }
                                        }
                                    }
                                }

                                StyledRect {
                                    anchors.fill: parent
                                    radius: Tokens.rounding.medium
                                    color: "transparent"
                                    border.width: thumb.current ? 3 : 0
                                    border.color: Colours.palette.m3primary
                                }

                                StateLayer {
                                    radius: Tokens.rounding.medium
                                    onClicked: root.choose(thumb.modelData.path)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

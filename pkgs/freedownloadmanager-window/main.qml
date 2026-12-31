// FDM's window, answering "The download already exists" with "Update URL" and keeping the list still when links arrive.
import QtQuick
import org.freedownloadmanager.fdm
import "."

FdmWindow {
    id: root

    property var list: null
    property var anchor: null

    function findList(item) {
        if (item.downloadsViewHeader !== undefined && item.contentY !== undefined) return item;
        for (const child of item.children) {
            const found = findList(child);
            if (found) return found;
        }
        return null;
    }

    function topRow() {
        const top = list.originY - (list.headerItem?.height ?? 0);
        const rowHeight = list.count > 0 ? list.contentHeight / list.count : 0;
        const offset = list.contentY - list.originY;
        if (rowHeight <= 0 || list.contentY <= Math.max(top, list.originY)) return { id: -1, y: list.contentY };
        const row = Math.floor(offset / rowHeight);
        return { id: App.downloads.model.idByIndex(row), rest: offset - row * rowHeight, y: list.contentY };
    }

    function hold() {
        if (!anchor) return;
        const row = anchor.id < 0 ? -1 : App.downloads.model.indexById(anchor.id);
        list.contentY = row < 0 ? anchor.y : list.originY + row * list.contentHeight / list.count + anchor.rest;
    }

    function linkArrived() {
        if (list) settle.restart();
    }

    Timer {
        interval: 100
        repeat: true
        running: root.visible && !settle.running
        onTriggered: {
            if (!root.list) root.list = root.findList(root.contentItem);
            if (root.list) root.anchor = root.topRow();
        }
    }

    Timer {
        id: settle
        interval: 700
    }

    Connections {
        target: root.list
        enabled: settle.running
        function onContentYChanged() { Qt.callLater(root.hold) }
    }

    Connections {
        target: App.downloads.infos
        function onAdded() { root.linkArrived() }
        function onRemoved() { root.linkArrived() }
    }

    Connections {
        target: App.downloads.mergeOptionsChooser
        function onGotMergeRequest(added, existing) {
            const chooser = App.downloads.mergeOptionsChooser;
            const options = chooser.choosenOptions(added);
            if (!options || options.dontMergeJustAddNew) return;
            root.linkArrived();
            options.start = !App.downloads.infos.info(existing).finished;
            chooser.commit(added, false);
        }
    }
}

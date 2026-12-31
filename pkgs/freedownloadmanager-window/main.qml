// FDM's window, answering "The download already exists" with "Update URL", keeping the list still when links arrive and naming streams after their page.
import QtQuick
import QtQuick.Controls
import org.freedownloadmanager.fdm
import org.freedownloadmanager.fdm.abstractdownloadsui
import "."

FdmWindow {
    id: root

    property var list: null
    property var anchor: null
    property var streamNames: ({})
    property var streams: ({})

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

    function checkNewDownloadRequests(force) {
        const requests = App.downloads.newDownloadsRequests;
        while (requests.hasRequests()) {
            const request = requests.nextRequest();
            if (!streamNames[request.downloadInfo(0).resourceUrl]) {
                buildDownloadDlg.newDownloadByRequest(request);
                return;
            }
            App.downloads.creator.create(request);
            App.downloads.creator.add(request.id, false);
        }
    }

    function fileName(info) {
        return info?.filesCount ? String(info.fileInfo(0).path) : "";
    }

    function unusedName(name, ending) {
        const used = new Set();
        for (let row = 0; row < App.downloads.model.rowCount; row++)
            used.add(fileName(App.downloads.infos.info(App.downloads.model.idByIndex(row))).toLowerCase());
        for (let number = 1; ; number++) {
            const candidate = number === 1 ? `${name}.${ending}` : `${name} (${number}).${ending}`;
            if (!used.has(candidate.toLowerCase())) return candidate;
        }
    }

    function finishStream(id) {
        const info = App.downloads.infos.info(id);
        if (info && !info.finished) return;
        const name = streams[id];
        delete streams[id];
        if (!info) return;
        const file = fileName(info);
        if (info.moduleUid.startsWith("downloadsm3u")) {
            App.downloads.renameFilesMgr.renameFile(id, 0, unusedName(name, file.split(".").pop()));
        } else if (/\.(m3u8|mpd)$/i.test(file)) {
            App.downloads.mgr.removeDownloads([id], true, false);
            refusal.name = name;
            refusal.open();
        }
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
        interval: 200
        repeat: true
        running: true
        onTriggered: Object.keys(root.streams).forEach(id => root.finishStream(Number(id)))
    }

    Dialog {
        id: refusal

        property string name

        anchors.centerIn: parent
        title: "FDM cannot download this stream"
        standardButtons: Dialog.Ok

        Label {
            text: `${refusal.name}\n\nIt is encrypted or in a format FDM does not support.`
        }
    }

    Connections {
        target: App.downloads.mgr
        function onFileExistsActionRequired(id, fileIndex) {
            if (!root.streams[id]) return;
            Qt.callLater(() => App.downloads.filesExistsActionsMgr.submitAction(id, fileIndex, AbstractDownloadsUi.DfeaRename, true));
        }
    }

    Connections {
        target: App.jsonRequests
        function onReceived(id, json, isRequest) {
            const message = isRequest ? JSON.parse(json) : null;
            if (message?.type === "stream") root.streamNames[message.url] = message.name || "video";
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
        function onAdded(ids) {
            root.linkArrived();
            for (const id of ids) {
                const name = root.streamNames[App.downloads.infos.info(id).resourceUrl];
                if (name) root.streams[id] = name;
            }
        }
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

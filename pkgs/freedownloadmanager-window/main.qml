// FDM's window, answering "The download already exists" with "Update URL", keeping the list still when links arrive, naming streams after their page and renewing broken links by page.
import QtCore
import QtQuick
import QtQuick.Controls
import org.freedownloadmanager.fdm
import org.freedownloadmanager.fdm.abstractdownloadsui
import "."

FdmWindow {
    id: root

    property var list: null
    property var anchor: null
    property var offered: ({})
    property var withReferer: ({})
    property var videos: JSON.parse(store.videos)
    property var newLinks: ({})
    property var afterRemoval: ({})
    property var progress: ({})
    readonly property int stalledAfter: 20000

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
            const url = String(request.downloadInfo(0).resourceUrl);
            if (!offered[url]) {
                buildDownloadDlg.newDownloadByRequest(request);
                return;
            }
            withReferer[url] = request;
        }
    }

    function begin(request) {
        App.downloads.creator.create(request);
        App.downloads.creator.add(request.id, false);
    }

    function beginPlain(url) {
        begin(App.downloads.newDownloadsRequests.createRequest(url, ""));
    }

    function removeThen(id, next) {
        afterRemoval[id] = next;
        App.downloads.mgr.removeDownloads([id], true, false);
    }

    function saveVideos() {
        store.videos = JSON.stringify(videos);
    }

    function offer(video) {
        offered[video.url] = video;
        const id = Object.keys(videos).map(Number).find(id => videos[id].page === video.page && App.downloads.infos.info(id));
        if (id === undefined) return beginPlain(video.url);
        const info = App.downloads.infos.info(id);
        if (info.finished || (info.running && !isStalled(id))) return;
        if (video.stream) removeThen(id, () => beginPlain(video.url));
        else newLinks[id] = video.url;
    }

    function noteProgress(id, info) {
        if (progress[id]?.bytes !== info.bytesDownloaded) progress[id] = { bytes: info.bytesDownloaded, time: Date.now() };
    }

    function isStalled(id) {
        return Date.now() - (progress[id]?.time ?? Date.now()) > stalledAfter;
    }

    function renewLink(id, info) {
        if (info.stopping) return;
        if (info.running) return App.downloads.mgr.stopDownload(id, false);
        info.resourceUrl = newLinks[id];
        delete newLinks[id];
        App.downloads.mgr.startDownload(id, true);
    }

    function retryWithReferer(id, url) {
        const request = withReferer[url];
        delete withReferer[url];
        removeThen(id, () => begin(request));
    }

    function follow(id) {
        const info = App.downloads.infos.info(id);
        if (!info || afterRemoval[id]) return;
        noteProgress(id, info);
        const url = String(info.resourceUrl);
        if (newLinks[id]) renewLink(id, info);
        else if (info.finished) finish(id, info);
        else if (info.error?.hasError && info.bytesDownloaded <= 0 && withReferer[url]) retryWithReferer(id, url);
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

    function finish(id, info) {
        const video = videos[id];
        if (video.done) return;
        video.done = true;
        saveVideos();
        if (!video.stream) return;
        const file = fileName(info);
        if (info.moduleUid.startsWith("downloadsm3u")) {
            App.downloads.renameFilesMgr.renameFile(id, 0, unusedName(video.name, file.split(".").pop()));
        } else if (/\.(m3u8|mpd)$/i.test(file)) {
            removeThen(id, () => {});
            refusal.name = video.name;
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
        onTriggered: Object.keys(root.videos).filter(id => !root.videos[id].done || root.newLinks[id]).forEach(id => root.follow(Number(id)))
    }

    Settings {
        id: store

        property string videos: "{}"

        location: `${StandardPaths.writableLocation(StandardPaths.GenericDataLocation)}/Softdeluxe/videos.ini`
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
            if (!root.videos[id]?.stream) return;
            Qt.callLater(() => App.downloads.filesExistsActionsMgr.submitAction(id, fileIndex, AbstractDownloadsUi.DfeaRename, true));
        }
    }

    Connections {
        target: App.jsonRequests
        function onReceived(id, json, isRequest) {
            const message = isRequest ? JSON.parse(json) : null;
            if (message?.type === "video") root.offer(message);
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
                const video = root.offered[App.downloads.infos.info(id).resourceUrl];
                if (video) root.videos[id] = { page: video.page, name: video.name, stream: video.stream };
            }
            root.saveVideos();
        }
        function onRemoved(ids) {
            root.linkArrived();
            for (const id of [].concat(ids)) {
                const next = root.afterRemoval[id];
                delete root.afterRemoval[id];
                delete root.videos[id];
                delete root.newLinks[id];
                delete root.progress[id];
                next?.();
            }
            root.saveVideos();
        }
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

// FDM's window, answering "The download already exists" with "Update URL" by itself.
import QtQuick
import org.freedownloadmanager.fdm
import "."

FdmWindow {
    Connections {
        target: App.downloads.mergeOptionsChooser
        function onGotMergeRequest(added, existing) {
            const chooser = App.downloads.mergeOptionsChooser;
            const options = chooser.choosenOptions(added);
            if (!options || options.dontMergeJustAddNew) return;
            options.start = !App.downloads.infos.info(existing).finished;
            chooser.commit(added, false);
        }
    }
}

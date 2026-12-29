pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

Singleton {
    id: root

    function open(path: string): void {
        editor.createObject(owner, {
            path
        });
    }

    QtObject {
        id: owner
    }

    Component {
        id: editor

        EditorWindow {}
    }

    IpcHandler {
        function open(path: string): void {
            root.open(path);
        }

        target: "shotEditor"
    }
}

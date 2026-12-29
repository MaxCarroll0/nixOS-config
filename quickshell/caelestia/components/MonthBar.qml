import QtQuick
import QtQuick.Layouts
import Caelestia.Config
import qs.components
import qs.components.controls

RowLayout {
    id: root

    property date month: {
        const d = new Date();
        return new Date(d.getFullYear(), d.getMonth(), 1);
    }

    function shift(delta: int): void {
        month = new Date(month.getFullYear(), month.getMonth() + delta, 1);
    }

    IconButton {
        icon: "chevron_left"
        type: IconButton.Text
        onClicked: root.shift(-1)
    }

    StyledText {
        Layout.fillWidth: true
        horizontalAlignment: Text.AlignHCenter
        text: root.month.toLocaleDateString(Qt.locale(), "MMMM yyyy")
        font: Tokens.font.body.builders.large.weight(Font.Medium).build()
    }

    IconButton {
        icon: "chevron_right"
        type: IconButton.Text
        onClicked: root.shift(1)
    }
}

import QtQuick
import qs.theme

// Plain raised card. Static.
Rectangle {
    // Children fill this item.
    default property alias content: contentArea.data

    radius: Tokens.radius.md
    color: Tokens.color.surfaceRaised

    Item {
        id: contentArea

        anchors.fill: parent
    }
}

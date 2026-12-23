import QtQuick
import qs.theme

// A monochrome SVG icon, tinted and rendered at its display size.
Item {
    id: root

    property string name: ""
    property int size: Tokens.icon.md
    property color color: Tokens.color.text
    property bool filled: false

    readonly property string _key: Icons.key(name, filled)
    // SVG takes #RRGGBB only; alpha goes to the image opacity.
    readonly property string _rgb: "#" + [color.r, color.g, color.b].map(c => Math.round(c * 255).toString(16).padStart(2, "0")).join("")
    property string _svg: ""
    // Where _svg came from, to report a file that does not decode.
    property string _shownKey: ""
    property string _shownUrl: ""
    readonly property string _tinted: _svg === "" ? "" : "data:image/svg+xml," + encodeURIComponent(_svg.replace(/currentColor/g, _rgb))
    property var _pending: null
    property bool _complete: false

    implicitWidth: size
    implicitHeight: size

    function _cancel(): void {
        if (root._pending !== null)
            Icons.cancel(root._pending.key, root._pending.callback);
        root._pending = null;
    }

    function _request(): void {
        if (!root._complete)
            return;
        root._cancel();
        // Empties the image, so the old glyph is not retained for a new one.
        root._svg = "";
        const key = root._key;
        const callback = (svg, url) => {
            root._shownKey = key;
            root._shownUrl = url;
            root._svg = svg;
        };
        if (!Icons.load(root.name, root.filled, callback)) {
            root._pending = { key: key, callback: callback };
        }
    }

    function _failed(): void {
        // The source may have changed since the error was signalled.
        if (image.status !== Image.Error || root._shownKey !== root._key)
            return;
        root._svg = "";
        Icons.reject(root._shownKey, root._shownUrl);
        root._request();
    }

    on_KeyChanged: _request()
    Component.onCompleted: {
        root._complete = true;
        root._request();
    }
    Component.onDestruction: _cancel()

    Image {
        id: image

        anchors.centerIn: parent
        width: root.size
        height: root.size
        sourceSize: Qt.size(root.size, root.size)
        opacity: root.color.a
        retainWhileLoading: true
        source: root.size <= 0 ? "" : root._tinted
        // Deferred: the status can change while source is still being set.
        onStatusChanged: {
            if (status === Image.Error)
                Qt.callLater(root._failed);
        }
    }
}

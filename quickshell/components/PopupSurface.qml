import QtQuick
import Quickshell
// Lint directives: the linter cannot follow the re-exports of this module.
import Quickshell.Hyprland // qmllint disable import
import Quickshell.Wayland
import qs.state
import qs.theme

// Popup window: glass, shadow, open and close motion, outside-click closing.
// The widget binds `open`, places the window and sizes it including
// shadowMargin on each side. `closed` fires once the window is hidden.
// `origin` is meant to stay fixed while the popup is mapped.
PanelWindow {
    id: root

    property string name: ""
    // "top", "bottom" or "center".
    property string origin: "top"
    property bool open: false
    property bool shadow: true
    default property alias content: glass.content

    readonly property int shadowMargin: _shadowBlur + _shadowOffset

    readonly property int _shadowBlur: 24
    readonly property int _shadowOffset: 6
    readonly property int _shadowBorder: 31
    readonly property real _hiddenScale: 0.96
    readonly property int _slide: 8
    readonly property real _hiddenY: origin === "center" ? 0 : -_slide

    // Stays true during the close animation.
    property bool _mapped: false
    // Set once all initial property values, such as origin, are in place.
    property bool _ready: false

    visible: _mapped
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: "hyprqs-popup"
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.OnDemand

    function _reset(): void {
        wrapper.opacity = 0;
        wrapper.scale = root._hiddenScale;
        wrapper.offsetY = root._hiddenY;
    }

    // Both animations start from the current values, so they can be reversed.
    function _sync(): void {
        if (root.open) {
            closeAnim.stop();
            if (!root._mapped) {
                root._reset();
                root._mapped = true;
            }
            openAnim.restart();
        } else if (root._mapped) {
            openAnim.stop();
            closeAnim.restart();
        }
    }

    // True if the point, in glass coordinates, is on the rounded rectangle.
    function _onGlass(px: real, py: real): bool {
        if (px < 0 || py < 0 || px > glass.width || py > glass.height)
            return false;
        const r = Math.max(0, Math.min(glass.radius, glass.width / 2, glass.height / 2));
        // Distance past the straight edges; non-zero on both axes only in a corner.
        const dx = Math.max(r - px, px - (glass.width - r), 0);
        const dy = Math.max(r - py, py - (glass.height - r), 0);
        return dx * dx + dy * dy <= r * r;
    }

    onOpenChanged: {
        if (_ready)
            _sync();
    }
    Component.onCompleted: {
        _ready = true;
        _sync();
    }

    // The compositor closed the layer while it was still mapped.
    onClosed: {
        if (!root._mapped)
            return;
        openAnim.stop();
        closeAnim.stop();
        root._mapped = false;
        if (root.open)
            Popups.close();
    }

    // qmllint disable
    HyprlandFocusGrab {
        windows: [root]
        active: root.open
        onCleared: {
            if (root.open)
                Popups.close();
        }
    }
    // qmllint enable

    // The shadow margin is part of the window, so the grab misses clicks there.
    MouseArea {
        anchors.fill: parent
        enabled: root.open
        acceptedButtons: Qt.AllButtons
        onPressed: mouse => {
            const point = mapToItem(glass, mouse.x, mouse.y);
            if (!root._onGlass(point.x, point.y))
                Popups.close();
        }

        Shortcut {
            sequence: "Escape"
            context: Qt.WindowShortcut
            enabled: root.open
            onActivated: Popups.close()
        }
    }

    Item {
        id: wrapper

        property real offsetY: root._hiddenY

        // No clicks on the content while closing.
        enabled: root.open
        x: root.shadowMargin
        y: root.shadowMargin + offsetY
        width: Math.max(0, root.width - 2 * root.shadowMargin)
        height: Math.max(0, root.height - 2 * root.shadowMargin)
        opacity: 0
        scale: root._hiddenScale
        transformOrigin: root.origin === "top" ? Item.Top : root.origin === "bottom" ? Item.Bottom : Item.Center

        BorderImage {
            x: -root._shadowBlur
            y: root._shadowOffset - root._shadowBlur
            width: wrapper.width + 2 * root._shadowBlur
            height: wrapper.height + 2 * root._shadowBlur
            visible: root.shadow
            source: "../assets/ui/shadow.png"
            border.left: root._shadowBorder
            border.right: root._shadowBorder
            border.top: root._shadowBorder
            border.bottom: root._shadowBorder
            horizontalTileMode: BorderImage.Stretch
            verticalTileMode: BorderImage.Stretch
        }

        GlassSurface {
            id: glass

            anchors.fill: parent
            radius: root.origin === "center" ? Tokens.radius.xl : Tokens.radius.lg
        }
    }

    ParallelAnimation {
        id: openAnim

        NumberAnimation {
            target: wrapper
            property: "opacity"
            to: 1
            duration: Tokens.dur.slow
            easing.type: Easing.BezierSpline
            easing.bezierCurve: Tokens.ease.decel
        }
        NumberAnimation {
            target: wrapper
            property: "scale"
            to: 1
            duration: Tokens.dur.slow
            easing.type: Easing.BezierSpline
            easing.bezierCurve: Tokens.ease.decel
        }
        NumberAnimation {
            target: wrapper
            property: "offsetY"
            to: 0
            duration: Tokens.dur.slow
            easing.type: Easing.BezierSpline
            easing.bezierCurve: Tokens.ease.decel
        }
    }

    ParallelAnimation {
        id: closeAnim

        onFinished: {
            root._mapped = false;
            root.closed();
        }

        NumberAnimation {
            target: wrapper
            property: "opacity"
            to: 0
            duration: Tokens.dur.normal
            easing.type: Easing.BezierSpline
            easing.bezierCurve: Tokens.ease.accel
        }
        NumberAnimation {
            target: wrapper
            property: "scale"
            to: root._hiddenScale
            duration: Tokens.dur.normal
            easing.type: Easing.BezierSpline
            easing.bezierCurve: Tokens.ease.accel
        }
        NumberAnimation {
            target: wrapper
            property: "offsetY"
            to: root._hiddenY
            duration: Tokens.dur.normal
            easing.type: Easing.BezierSpline
            easing.bezierCurve: Tokens.ease.accel
        }
    }
}

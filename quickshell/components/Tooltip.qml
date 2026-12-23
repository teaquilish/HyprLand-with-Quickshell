pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import qs.theme
import qs.components

// Hover label below (or above) target. Its window exists only while shown or
// fading.
Item {
    id: root

    property string text: ""
    property Item target: null
    // Set by the owner while the target is hovered.
    property bool active: false
    property int delay: 500

    readonly property var _window: target?.QsWindow.window ?? null
    readonly property bool _possible: text !== "" && target !== null && target.visible && _window !== null && _window.visible
    property real _fade: 0
    property bool _ready: false
    // Counts windows, to tell a stale closed() from one of the current window.
    property int _generation: 0
    property int _closedGeneration: -1
    // Closed from outside: stays closed until active goes false and true again.
    property bool _dismissed: false

    function _unload(): void {
        fadeAnim.stop();
        loader.active = false;
        root._fade = 0;
    }

    function _dismiss(generation: int): void {
        if (generation !== root._generation)
            return;
        root._dismissed = true;
        root._closedGeneration = generation;
        delayTimer.stop();
        // Deferred: the window must not be destroyed inside its own signal.
        Qt.callLater(root._unloadClosed, generation);
    }

    function _unloadClosed(generation: int): void {
        if (generation === root._generation)
            root._unload();
    }

    function _reanchor(): void {
        if (loader.active && root.target !== null)
            // The linter does not know this invokable.
            (loader.item as PopupWindow)?.anchor.updateAnchor(); // qmllint disable missing-property
    }

    function _fadeTo(to: real): void {
        fadeAnim.stop();
        if (Tokens.dur.fast <= 0) {
            root._fade = to;
            if (to === 0)
                root._unload();
            return;
        }
        fadeAnim.to = to;
        fadeAnim.easing.bezierCurve = to > 0 ? Tokens.ease.decel : Tokens.ease.accel;
        fadeAnim.start();
    }

    function _sync(): void {
        if (!root._ready)
            return;
        if (!root._possible) {
            delayTimer.stop();
            root._unload();
        } else if (root.active) {
            // A running fade-out goes on; the timer opens again.
            if (!root._dismissed)
                delayTimer.restart();
        } else {
            delayTimer.stop();
            if (loader.active && !(fadeAnim.running && fadeAnim.to === 0))
                root._fadeTo(0);
        }
    }

    on_PossibleChanged: _sync()
    onActiveChanged: {
        if (!root.active)
            root._dismissed = false;
        root._sync();
    }
    onTargetChanged: Qt.callLater(root._reanchor)
    Component.onCompleted: {
        _ready = true;
        _sync();
    }

    Timer {
        id: delayTimer
        interval: root.delay
        onTriggered: {
            if (loader.active && root._closedGeneration === root._generation)
                root._unload();
            if (!loader.active) {
                root._fade = 0;
                root._generation += 1;
                loader.active = true;
            }
            root._fadeTo(1);
        }
    }

    NumberAnimation {
        id: fadeAnim
        target: root
        property: "_fade"
        duration: Tokens.dur.fast
        easing.type: Easing.BezierSpline
        onFinished: {
            if (fadeAnim.to === 0)
                root._unload();
        }
    }

    LazyLoader {
        id: loader

        PopupWindow {
            id: popup
            property int generation: -1

            // The linter cannot resolve the anchor type.
            // qmllint disable missing-property unqualified
            anchor.item: root.target
            anchor.edges: Edges.Bottom
            anchor.gravity: Edges.Bottom
            anchor.adjustment: PopupAdjustment.FlipY | PopupAdjustment.SlideX
            // qmllint enable missing-property unqualified
            implicitWidth: surface.width
            // Transparent strips make the gap, also after a flip.
            implicitHeight: surface.height + 2 * Tokens.popup.gap
            color: "transparent"
            mask: Region {}
            grabFocus: false
            visible: true

            onClosed: root._dismiss(popup.generation)
            Component.onCompleted: popup.generation = root._generation

            // The anchor position is read at show only, so follow the target.
            TransformWatcher {
                a: root.target
                b: root._window?.contentItem ?? null
                onTransformChanged: Qt.callLater(root._reanchor)
            }

            Connections {
                target: root.target

                function onWidthChanged(): void {
                    Qt.callLater(root._reanchor);
                }

                function onHeightChanged(): void {
                    Qt.callLater(root._reanchor);
                }
            }

            GlassSurface {
                id: surface
                y: Tokens.popup.gap
                width: label.width + 2 * Tokens.space.s2
                height: label.height + 2 * Tokens.space.s1
                opacity: root._fade

                Text {
                    id: label
                    readonly property real limit: (root._window?.screen?.width ?? 0) - 2 * Tokens.space.s2
                    anchors.centerIn: parent
                    width: limit > 0 ? Math.min(Math.ceil(implicitWidth), limit) : Math.ceil(implicitWidth)
                    text: root.text
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    color: Tokens.color.text
                    font.family: Tokens.fontUi
                    font.pixelSize: Tokens.font.caption.size
                    font.weight: Tokens.font.caption.weight
                    font.letterSpacing: Tokens.font.caption.letterSpacing
                }
            }
        }
    }
}

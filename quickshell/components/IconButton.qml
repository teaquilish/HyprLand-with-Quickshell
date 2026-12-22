pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Templates as T
import qs.theme
import qs.components

// The standard button of bar items: an icon, or centred custom content when
// icon is empty. A FocusScope so that the Tab focus reason reaches the probe.
FocusScope {
    id: root

    property string icon: ""
    property color iconColor: Tokens.color.text
    property bool filled: false
    property string tooltip: ""
    property bool active: false
    property int size: Tokens.icon.md
    // HoverHandler still reports while disabled.
    readonly property bool hovered: hover.hovered && enabled
    default property alias content: slot.data

    signal clicked
    signal middleClicked
    signal scrolled(real delta)

    readonly property real _pressScale: 0.96
    property bool _tooltipUsed: false

    implicitWidth: icon !== "" ? Math.max(size + 2 * Tokens.space.s1, Tokens.hit.min) : Math.max(Tokens.hit.min, slot.width + 2 * Tokens.space.s1)
    implicitHeight: icon !== "" ? implicitWidth : Tokens.hit.min
    activeFocusOnTab: true

    function _armTooltip(): void {
        if (root.hovered && root.tooltip !== "")
            root._tooltipUsed = true;
    }

    onHoveredChanged: _armTooltip()
    onTooltipChanged: _armTooltip()

    // Only a Control exposes why it got focus.
    T.Control {
        id: probe
        focus: true
    }

    HoverHandler {
        id: hover
    }

    // Scaled instead of the root, so the hit area does not move.
    Item {
        anchors.fill: parent
        opacity: root.enabled ? 1 : Tokens.opacity.disabled
        scale: pointer.pressed && pointer.containsMouse ? root._pressScale : 1

        Behavior on scale {
            NumberAnimation {
                duration: Tokens.dur.fast
                easing.type: Easing.BezierSpline
                easing.bezierCurve: Tokens.ease.standard
            }
        }

        Rectangle {
            anchors.fill: parent
            radius: Tokens.radius.sm
            color: Tokens.color.accentSoft
            visible: root.active
        }

        Rectangle {
            anchors.fill: parent
            radius: Tokens.radius.sm
            color: Tokens.color.hover
            opacity: root.hovered ? 1 : 0
            visible: opacity > 0

            Behavior on opacity {
                NumberAnimation {
                    duration: Tokens.dur.fast
                    easing.type: Easing.BezierSpline
                    easing.bezierCurve: Tokens.ease.standard
                }
            }
        }

        Icon {
            anchors.centerIn: parent
            visible: root.icon !== ""
            name: root.icon
            size: root.size
            filled: root.filled
            color: root.active ? Tokens.color.accent : root.iconColor
        }

        // Content needs its own (implicit) size, not one taken from the parent:
        // the button sizes itself from it.
        Item {
            id: slot
            // Centres the box around the children, wherever they sit in the slot.
            x: Math.round((parent.width - width) / 2) - childrenRect.x
            y: Math.round((parent.height - height) / 2) - childrenRect.y
            width: childrenRect.width
            height: childrenRect.height
            visible: root.icon === ""
        }

        Rectangle {
            anchors.fill: parent
            radius: Tokens.radius.sm
            color: "transparent"
            border.width: Tokens.stroke.focus
            border.color: Tokens.color.accentGlow
            visible: probe.visualFocus
        }
    }

    // Above the content, so that slot children do not take the input.
    MouseArea {
        id: pointer
        anchors.fill: parent
        acceptedButtons: Qt.LeftButton | Qt.MiddleButton
        onPressed: {
            root.forceActiveFocus(Qt.MouseFocusReason);
            // No focus event, so no new reason, if it already had focus.
            probe.focusReason = Qt.MouseFocusReason;
        }
        onClicked: mouse => {
            if (mouse.button === Qt.MiddleButton)
                root.middleClicked();
            else
                root.clicked();
        }
        onWheel: wheel => {
            if (wheel.angleDelta.y !== 0)
                root.scrolled(wheel.angleDelta.y);
            else
                wheel.accepted = false;
        }
    }

    Loader {
        active: root._tooltipUsed
        sourceComponent: Tooltip {
            text: root.tooltip
            target: root
            active: root.hovered
        }
    }
}

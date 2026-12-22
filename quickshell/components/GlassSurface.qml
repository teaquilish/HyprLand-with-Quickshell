import QtQuick
import QtQuick.Shapes
import qs.theme

// Glass look: tint, outer stroke and inner top highlight. Static.
Rectangle {
    id: root

    property real tintAlpha: Tokens.glass.tintAlpha
    // Children fill this item and paint above the highlight.
    default property alias content: contentArea.data

    radius: Tokens.radius.md
    color: Qt.alpha(Tokens.color.surface, tintAlpha)
    border.width: Tokens.stroke.hairline
    border.color: Tokens.color.stroke

    // Highlight ring, one hairline wide, directly inside the outer stroke.
    Shape {
        id: ring

        readonly property real line: Tokens.stroke.hairline
        // Same clamp as Rectangle applies to its corners.
        readonly property real corner: Math.max(0, Math.min(root.radius, root.width / 2, root.height / 2))

        x: line
        y: line
        width: Math.max(0, root.width - 2 * line)
        height: Math.max(0, root.height - 2 * line)
        visible: width > 2 * line && height > 2 * line
        preferredRendererType: Shape.CurveRenderer

        ShapePath {
            strokeWidth: -1
            fillRule: ShapePath.OddEvenFill
            fillGradient: LinearGradient {
                x1: 0
                y1: 0
                x2: 0
                y2: ring.height

                GradientStop {
                    position: 0
                    color: Tokens.color.edgeHighlightTop
                }
                GradientStop {
                    position: 1
                    color: Tokens.color.edgeHighlightBottom
                }
            }

            PathRectangle {
                width: ring.width
                height: ring.height
                radius: Math.max(0, ring.corner - ring.line)
            }
            PathRectangle {
                x: ring.line
                y: ring.line
                width: Math.max(0, ring.width - 2 * ring.line)
                height: Math.max(0, ring.height - 2 * ring.line)
                radius: Math.max(0, ring.corner - 2 * ring.line)
            }
        }
    }

    Item {
        id: contentArea

        anchors.fill: parent
    }
}

import SwiftUI
import AppKit

/// Drag-to-pan for the reframe. The preview is WYSIWYG — the player already
/// shows the reframed canvas — so dragging the video pans the crop (cover
/// aspects) or the fitted content (fit/template mode) underneath it (content
/// follows the cursor).
struct CropPanOverlay: View {
    @ObservedObject var model: StudioModel

    @State private var dragStartCenter: CGPoint?
    @State private var dragViewToSource: CGFloat = 0
    @State private var isHovering = false
    @State private var isDragging = false

    var body: some View {
        GeometryReader { geo in
            if model.cropPannable, model.renderSize.width > 0, model.sourceSize.width > 0 {
                let videoRect = CropMath.aspectFitRect(model.renderSize, in: geo.size)
                let viewScale = videoRect.width / model.renderSize.width
                let drawScale = model.screenDrawScale
                // Unscaled view px → source px (drag delta → crop/fit center delta).
                let viewToSource = drawScale > 0 ? 1 / (drawScale * viewScale) : 0

                ZStack {
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(panGesture(viewToSource: viewToSource))
                        .onHover { hovering in
                            isHovering = hovering
                            updateCursor()
                        }

                    Rectangle()
                        .strokeBorder(Color.accentColor.opacity(isDragging ? 0.9 : 0.6),
                                      style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .allowsHitTesting(false)
                }
                .frame(width: videoRect.width, height: videoRect.height)
                .position(x: videoRect.midX, y: videoRect.midY)
            }
        }
        .allowsHitTesting(true)
        .onDisappear {
            if isHovering || isDragging {
                NSCursor.arrow.set()
            }
        }
    }

    private func panGesture(viewToSource: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                if dragStartCenter == nil {
                    dragStartCenter = CGPoint(x: model.cropCenterX, y: model.cropCenterY)
                    dragViewToSource = viewToSource / max(0.01, CGFloat(model.canvasZoom))
                    isDragging = true
                    updateCursor()
                }
                guard let start = dragStartCenter, model.sourceSize.width > 0 else { return }
                // Content follows the cursor: crop center moves opposite the drag.
                let dx = Double(value.translation.width * dragViewToSource) / model.sourceSize.width
                let dy = Double(value.translation.height * dragViewToSource) / model.sourceSize.height
                model.setCropCenter(x: start.x - dx, y: start.y - dy)
            }
            .onEnded { _ in
                dragStartCenter = nil
                isDragging = false
                updateCursor()
                model.commitCropEdit()
            }
    }

    private func updateCursor() {
        if isDragging {
            NSCursor.closedHand.set()
        } else if isHovering {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }
}

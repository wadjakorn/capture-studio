import SwiftUI

/// One recorded window offered for on-canvas picking, in normalized `0...1`
/// canvas coordinates (top-left origin, matching `CompositorLayout.canvas`).
struct PickableWindow: Equatable, Identifiable, Sendable {
    var id: Int
    var rect: CGRect
    /// Front-to-back order (`0` = frontmost).
    var z: Int
    /// True when the window is on screen at the current playhead time; false
    /// when it appeared elsewhere during the block (drawn dimmed).
    var atPlayhead: Bool
}

/// Pure front-to-back hit-test for the on-canvas window picker. Unit-tested.
enum WindowPickerHitTest {
    /// Returns the frontmost window containing `point` (normalized canvas
    /// coordinates), preferring windows on screen at the playhead over dimmed
    /// windows from other moments in the block.
    static func pick(at point: CGPoint, windows: [PickableWindow]) -> Int? {
        let current = windows.filter(\.atPlayhead).sorted { ($0.z, $0.id) < ($1.z, $1.id) }
        if let hit = current.first(where: { $0.rect.contains(point) }) { return hit.id }
        let other = windows.filter { !$0.atPlayhead }.sorted { ($0.z, $0.id) < ($1.z, $1.id) }
        return other.first(where: { $0.rect.contains(point) })?.id
    }
}

/// Passive dashed outlines showing which window(s) the selected `.window`/`.both`
/// zoom block is currently staying with (since window titles are never recorded).
struct ZoomWindowOutlineOverlay: View {
    @ObservedObject var model: StudioModel

    var body: some View {
        GeometryReader { geo in
            let rects = model.selectedZoomHomeWindowRects
            if !rects.isEmpty, model.renderSize.width > 0 {
                let videoRect = aspectFitRect(model.renderSize, in: geo.size)
                ZStack {
                    ForEach(Array(rects.enumerated()), id: \.offset) { _, norm in
                        let box = CGRect(
                            x: videoRect.minX + norm.minX * videoRect.width,
                            y: videoRect.minY + norm.minY * videoRect.height,
                            width: norm.width * videoRect.width,
                            height: norm.height * videoRect.height
                        )
                        .intersection(videoRect)
                        if !box.isNull, box.width > 2, box.height > 2 {
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(Color.teal.opacity(0.85),
                                        style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                                .frame(width: box.width, height: box.height)
                                .position(x: box.midX, y: box.midY)
                        }
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func aspectFitRect(_ content: CGSize, in container: CGSize) -> CGRect {
        guard content.width > 0, content.height > 0 else { return .zero }
        let scale = min(container.width / content.width, container.height / content.height)
        let size = CGSize(width: content.width * scale, height: content.height * scale)
        return CGRect(x: (container.width - size.width) / 2,
                      y: (container.height - size.height) / 2,
                      width: size.width, height: size.height)
    }
}

/// Active on-canvas multi-window picker: zoom is suspended in preview while
/// active; draws every window seen during the selected zoom block (exact
/// playhead rects crisply, other-time windows dimmed) and lets the user click
/// one or more windows to toggle them in/out of the focus set.
struct ZoomWindowPickerOverlay: View {
    @ObservedObject var model: StudioModel
    @State private var hoveredID: Int?

    var body: some View {
        GeometryReader { geo in
            if model.renderSize.width > 0 {
                let videoRect = aspectFitRect(model.renderSize, in: geo.size)
                let windows = model.pickableZoomWindows
                let pickedIDs = Set(model.selectedZoomBlock?.effectiveWindowIDs ?? [])
                ZStack(alignment: .top) {
                    // Hit-capture layer sits behind the top banner so clicking or
                    // hovering the banner buttons never hits a window behind it.
                    Color.black.opacity(0.18)
                        .frame(width: videoRect.width, height: videoRect.height)
                        .position(x: videoRect.midX, y: videoRect.midY)
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let loc):
                                guard videoRect.contains(loc), videoRect.width > 0, videoRect.height > 0 else {
                                    hoveredID = nil; return
                                }
                                let norm = CGPoint(x: (loc.x - videoRect.minX) / videoRect.width,
                                                   y: (loc.y - videoRect.minY) / videoRect.height)
                                hoveredID = WindowPickerHitTest.pick(at: norm, windows: windows)
                            case .ended:
                                hoveredID = nil
                            }
                        }
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onEnded { value in
                                    let loc = value.location
                                    guard videoRect.contains(loc), videoRect.width > 0, videoRect.height > 0 else {
                                        return
                                    }
                                    let norm = CGPoint(x: (loc.x - videoRect.minX) / videoRect.width,
                                                       y: (loc.y - videoRect.minY) / videoRect.height)
                                    if let hit = WindowPickerHitTest.pick(at: norm, windows: windows) {
                                        model.togglePickedZoomWindow(hit)
                                    }
                                }
                        )

                    // Draw back-to-front so frontmost windows sit cleanly on top.
                    ForEach(drawOrder(windows)) { w in
                        let box = CGRect(
                            x: videoRect.minX + w.rect.minX * videoRect.width,
                            y: videoRect.minY + w.rect.minY * videoRect.height,
                            width: w.rect.width * videoRect.width,
                            height: w.rect.height * videoRect.height
                        )
                        .intersection(videoRect)
                        if !box.isNull, box.width > 2, box.height > 2 {
                            let isHover = hoveredID == w.id
                            let isPicked = pickedIDs.contains(w.id)
                            ZStack(alignment: .topLeading) {
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(isPicked
                                          ? Color.teal.opacity(isHover ? 0.24 : 0.16)
                                          : (isHover ? Color.accentColor.opacity(0.18) : Color.clear))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 4)
                                            .stroke(
                                                isPicked ? Color.teal
                                                : (isHover ? Color.accentColor
                                                   : Color.white.opacity(w.atPlayhead ? 0.85 : 0.35)),
                                                style: StrokeStyle(
                                                    lineWidth: isHover || isPicked ? 3 : 1.5,
                                                    dash: w.atPlayhead ? [] : [5, 4])
                                            )
                                    )
                                if isPicked {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(.white, Color.teal)
                                        .padding(6)
                                }
                            }
                            .frame(width: box.width, height: box.height)
                            .position(x: box.midX, y: box.midY)
                            .allowsHitTesting(false)
                        }
                    }

                    // Instruction banner sits as a sibling above the hit layer.
                    HStack(spacing: 8) {
                        Text(pickedIDs.isEmpty
                             ? "Click one or more windows to focus"
                             : "\(pickedIDs.count) \(pickedIDs.count == 1 ? "window" : "windows") selected — click to toggle")
                            .font(.caption.weight(.medium))
                        if !pickedIDs.isEmpty {
                            Button("Clear") { model.clearPickedZoomWindowsInPicker() }
                                .controlSize(.mini)
                        }
                        Button("Cancel") { model.cancelPickingZoomWindow() }
                            .controlSize(.mini)
                        Button("Done") { model.finishPickingZoomWindow() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.thinMaterial, in: Capsule())
                    .contentShape(Capsule())
                    .onHover { if $0 { hoveredID = nil } }
                    .position(x: videoRect.midX, y: videoRect.minY + 24)
                }
            }
        }
    }

    /// Back-to-front draw order: dimmed other-time windows behind current ones,
    /// matching `WindowPickerHitTest.pick`'s `(z, id)` tie-breaker.
    private func drawOrder(_ windows: [PickableWindow]) -> [PickableWindow] {
        let other = windows.filter { !$0.atPlayhead }.sorted { ($0.z, $0.id) > ($1.z, $1.id) }
        let current = windows.filter(\.atPlayhead).sorted { ($0.z, $0.id) > ($1.z, $1.id) }
        return other + current
    }

    private func aspectFitRect(_ content: CGSize, in container: CGSize) -> CGRect {
        guard content.width > 0, content.height > 0 else { return .zero }
        let scale = min(container.width / content.width, container.height / content.height)
        let size = CGSize(width: content.width * scale, height: content.height * scale)
        return CGRect(x: (container.width - size.width) / 2,
                      y: (container.height - size.height) / 2,
                      width: size.width, height: size.height)
    }
}

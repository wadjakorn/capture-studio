import Testing
import Foundation
import CoreGraphics
@testable import CaptureStudio

/// Part 1: zoom out below 1× (down to 0.5×) — continuity through 1× and band
/// inversion, `CanvasZoom` identity & mapping below 1×, below-1× scaler fit
/// rule, `AutoZoomTrack` weight/dip rules, and UI helpers.
@Suite struct ZoomBelowOneTests {
    private let hd = CGSize(width: 1920, height: 1080)
    private var canvas: CGRect { CGRect(origin: .zero, size: hd) }

    private func flatCursor(_ p: CGPoint, end: Double = 10) -> [CursorSample] {
        (0...Int(end * 60)).map { CursorSample(t: Double($0) / 60, p: p, cursor: "arrow") }
    }

    @Test func belowOneBlockBuildsKeyframesAtTargetScaleAndClampsToFloor() {
        let track = AutoZoomTrack.build(
            blocks: [ZoomBlock(begin: 1, end: 5, scale: 0.6)],
            cursorSamples: flatCursor(CGPoint(x: 400, y: 300)), sourceSize: hd)
        let mid = AutoZoomTrack.sample(at: 3, track: track)
        #expect(abs(mid.scale - 0.6) < 1e-4)
        #expect(abs(mid.weight - 1.0) < 1e-4)

        // Values below 0.5 clamp to ZoomBlock.minScale (0.5).
        let clamped = AutoZoomTrack.build(
            blocks: [ZoomBlock(begin: 1, end: 5, scale: 0.1)],
            cursorSamples: flatCursor(CGPoint(x: 400, y: 300)), sourceSize: hd)
        #expect(abs(AutoZoomTrack.sample(at: 3, track: clamped).scale - 0.5) < 1e-4)
    }

    @Test func fixedOneRunStillHasZeroWeightWhileTouchingOrExpandedRunsRecentre() {
        let cursor = flatCursor(CGPoint(x: 400, y: 300))
        // Pure fixed 1× contained full-canvas user block: no recentering.
        let fixedOne = AutoZoomTrack.build(
            blocks: [ZoomBlock(begin: 1, end: 5, scale: 1.0)],
            cursorSamples: cursor, sourceSize: hd)
        #expect(AutoZoomTrack.sample(at: 3, track: fixedOne).weight == 0)

        // Fixed 1× in overflow mode or with a framing window still recentres (pannable).
        let overflowOne = AutoZoomTrack.build(
            blocks: [ZoomBlock(begin: 1, end: 5, scale: 1.0, overflow: true)],
            cursorSamples: cursor, sourceSize: hd)
        #expect(AutoZoomTrack.sample(at: 3, track: overflowOne).weight > 0.99)
        var frameCfg = AutoZoomConfig()
        frameCfg.viewSize = CGSize(width: 960, height: 1080)
        let frameOne = AutoZoomTrack.build(
            blocks: [ZoomBlock(begin: 1, end: 5, scale: 1.0)],
            cursorSamples: cursor, sourceSize: hd, config: frameCfg)
        #expect(AutoZoomTrack.sample(at: 3, track: frameOne).weight > 0.99)

        // A 1× block touching a 0.6× block recentres with the run (no jump).
        let mixed = AutoZoomTrack.build(
            blocks: [ZoomBlock(begin: 1, end: 4, scale: 1.0),
                     ZoomBlock(begin: 4, end: 7, scale: 0.6)],
            cursorSamples: cursor, sourceSize: hd)
        #expect(AutoZoomTrack.sample(at: 2.5, track: mixed).weight > 0.99)
        #expect(AutoZoomTrack.sample(at: 5.5, track: mixed).weight > 0.99)

        // An auto range block whose piece lands at 1.0× still recentres.
        let bigWin = WindowSpan(begin: 0, end: 10, rect: CGRect(x: 100, y: 50, width: 1700, height: 950), id: 1)
        var cfg = AutoZoomConfig()
        cfg.windows = [bigWin]
        let autoOne = AutoZoomTrack.build(
            blocks: [ZoomBlock(begin: 1, end: 5, auto: ZoomAutoScale(min: 0.5, max: 3.0), show: .window)],
            cursorSamples: cursor, sourceSize: hd, config: cfg)
        let s = AutoZoomTrack.sample(at: 3, track: autoOne)
        #expect(abs(s.scale - 1.0) < 1e-4)
        #expect(s.weight > 0.99)
    }

    @Test func recenterTargetIsContinuousAcrossOneAndBandInversionAtFixedWeights() {
        let layouts: [(String, CGRect, CGRect, CGPoint)] = [
            ("cover", canvas, canvas, CGPoint(x: 300, y: 200)),
            ("framing-offcentre", canvas, CGRect(x: 200, y: 100, width: 800, height: 600), CGPoint(x: 300, y: 200)),
            ("letterbox", CGRect(x: 0, y: 413.85, width: 1080, height: 607.5),
             CGRect(x: 0, y: 0, width: 1080, height: 1920), CGPoint(x: 240, y: 600)),
        ]
        for (name, content, region, focus) in layouts {
            for w: CGFloat in [0, 0.25, 0.5, 1.0] {
                var prev: CGPoint?
                for step in 0...140 {
                    let s = CGFloat(1.2 - Double(step) * 0.005) // 1.2 → 0.5
                    let t = StudioCompositor.recenterTarget(
                        focus: focus, weight: w, scale: s,
                        content: content, region: region, clamp: true)
                    let z = CanvasZoom(scale: s, focus: focus, target: t)
                    let centre = z.map(CGPoint(x: content.midX, y: content.midY))
                    if let p = prev {
                        let jump = hypot(centre.x - p.x, centre.y - p.y)
                        #expect(jump < 10, "\(name) w=\(w) jumped \(jump)px at s=\(s)")
                    }
                    prev = centre
                }
            }
            // At hold (weight=1, scale=0.5, contained): axes where scaled content
            // is smaller than region are centred; axes still larger stay covered.
            let tHold = StudioCompositor.recenterTarget(
                focus: focus, weight: 1, scale: 0.5,
                content: content, region: region, clamp: true)
            let mapped = CanvasZoom(scale: 0.5, focus: focus, target: tHold).map(content)
            if content.width * 0.5 <= region.width + 1e-6 {
                #expect(abs(mapped.midX - region.midX) < 1e-4, "\(name) not centred X at 0.5×")
            } else {
                #expect(mapped.minX <= region.minX + 1e-4 && mapped.maxX >= region.maxX - 1e-4,
                        "\(name) uncovered X at 0.5×")
            }
            if content.height * 0.5 <= region.height + 1e-6 {
                #expect(abs(mapped.midY - region.midY) < 1e-4, "\(name) not centred Y at 0.5×")
            } else {
                #expect(mapped.minY <= region.minY + 1e-4 && mapped.maxY >= region.maxY - 1e-4,
                        "\(name) uncovered Y at 0.5×")
            }
            // Below the inversion threshold (0.3×), even off-centre framing windows centre both axes.
            let tSmall = StudioCompositor.recenterTarget(
                focus: focus, weight: 1, scale: 0.3,
                content: content, region: region, clamp: true)
            let mappedSmall = CanvasZoom(scale: 0.3, focus: focus, target: tSmall).map(content)
            #expect(abs(mappedSmall.midX - region.midX) < 1e-4, "\(name) not centred X at 0.3×")
            #expect(abs(mappedSmall.midY - region.midY) < 1e-4, "\(name) not centred Y at 0.3×")
        }
    }

    @Test func canvasZoomMapsPointsAndShapesBelowOneAndOverflowStaysCentredOnFocus() {
        let layout = CompositorLayout(canvas: hd, sourceSize: hd, screenTrackID: 1)
        let contained = [
            ZoomKeyframe(t: 0, scale: 1, focusX: 300, focusY: 200, weight: 0, overflow: false),
            ZoomKeyframe(t: 1, scale: 0.5, focusX: 300, focusY: 200, weight: 1, overflow: false),
            ZoomKeyframe(t: 3, scale: 0.5, focusX: 300, focusY: 200, weight: 1, overflow: false),
            ZoomKeyframe(t: 4, scale: 1, focusX: 300, focusY: 200, weight: 0, overflow: false),
        ]
        let zc = StudioCompositor.canvasZoom(at: 2, track: contained, layout: layout)
        #expect(!zc.isIdentity)
        #expect(abs(zc.scale - 0.5) < 1e-6)
        let mappedCanvas = zc.map(canvas)
        #expect(abs(mappedCanvas.width - 960) < 1e-4 && abs(mappedCanvas.height - 540) < 1e-4)
        #expect(abs(mappedCanvas.midX - 960) < 1e-4 && abs(mappedCanvas.midY - 540) < 1e-4)

        // Overflow at 0.5× parks the focus on the canvas centre.
        let overflow = contained.map { var k = $0; k.overflow = true; return k }
        let zo = StudioCompositor.canvasZoom(at: 2, track: overflow, layout: layout)
        #expect(zo.map(CGPoint(x: 300, y: 200)) == CGPoint(x: 960, y: 540))
    }

    @Test func belowOneFitRuleDropsMarginAndDoesNotInflateFits() {
        let view = CGSize(width: 1000, height: 1000)
        // Subject slightly smaller than view (950): bare = 1.052, padded = 0.905 (< 1) → clamps to 1.0.
        let almostFull = CGRect(x: 0, y: 0, width: 950, height: 950)
        #expect(ZoomAutoScaler.fitScale(subject: almostFull, view: view, min: 0.5, max: 3.0) == 1.0)

        // Subject wider than view (1600): bare = 0.625 → floored to 0.60 (no margin shrink).
        let wider = CGRect(x: 0, y: 0, width: 1600, height: 800)
        #expect(ZoomAutoScaler.fitScale(subject: wider, view: view, min: 0.5, max: 3.0) == 0.60)
        // Standard 1.5–3.0 range is unchanged (clamps to 1.5).
        #expect(ZoomAutoScaler.fitScale(subject: wider, view: view, min: 1.5, max: 3.0) == 1.5)

        // B7 regression: `fits` must use bare fit (0.625 * 0.98 = 0.6125), NOT divided by room (0.712).
        #expect(ZoomAutoScaler.fits(subject: wider, view: view, min: 0.60))
        #expect(!ZoomAutoScaler.fits(subject: wider, view: view, min: 0.65))
    }

    @Test func dipDoesNotDistortBelowOneTargetsAndHelpersWork() {
        #expect(ZoomShotPlanner.dipRatio(hold: 0.6, dNorm: 5, d: ZoomShotPlanner.dMax) == 1)
        #expect(ZoomShotPlanner.dipRatio(hold: 1.0, dNorm: 5, d: ZoomShotPlanner.dMax) == 1)

        // Framing window vs full canvas pan check.
        #expect(!StudioCompositor.canPanContained(scale: 0.8, content: canvas, region: canvas))
        #expect(StudioCompositor.canPanContained(
            scale: 0.8, content: canvas, region: CGRect(x: 480, y: 0, width: 960, height: 1080)))

        // Inspector formatting & snap.
        #expect(ZoomInspector.formatScale(0.75) == "0.75×")
        #expect(ZoomInspector.formatScale(0.5) == "0.50×")
        #expect(ZoomInspector.formatScale(1.0) == "1.0×")
        #expect(ZoomInspector.formatScale(2.25) == "2.2×" || ZoomInspector.formatScale(2.25) == "2.3×")
        #expect(ZoomInspector.snapFixedScale(0.98) == 1.0)
        #expect(ZoomInspector.snapFixedScale(1.02) == 1.0)
        #expect(ZoomInspector.snapFixedScale(0.95) == 0.95)
    }
}

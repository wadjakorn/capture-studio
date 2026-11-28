import Testing
import Foundation
import CoreGraphics
@testable import CaptureStudio

struct AppearancesTests {
    private let source = CGSize(width: 1920, height: 1080)

    @Test func detectsNewStableWindowAppearanceAndIgnoresInitialAndMoves() {
        let spans = [
            // Already open at start (t=0) and moves at t=0.3 — NOT an appearance.
            SceneWindowSpan(id: 1, begin: 0.0, end: 0.3,
                            rect: CGRect(x: 100, y: 100, width: 600, height: 400), z: 0, layer: 0),
            SceneWindowSpan(id: 1, begin: 0.3, end: 12.0,
                            rect: CGRect(x: 120, y: 100, width: 600, height: 400), z: 0, layer: 0),
            // Floating sheet appears at t=4.0, lasts 3.5s — valid appearance.
            SceneWindowSpan(id: 2, begin: 4.0, end: 7.5,
                            rect: CGRect(x: 700, y: 200, width: 400, height: 300), z: 0, layer: 3),
            // Brief 0.2s flicker at t=6.0 — ignored.
            SceneWindowSpan(id: 3, begin: 6.0, end: 6.2,
                            rect: CGRect(x: 900, y: 100, width: 300, height: 200), z: 0, layer: 5),
            // Whole-screen window (>60% coverage) at t=8.0 — ignored.
            SceneWindowSpan(id: 4, begin: 8.0, end: 11.0,
                            rect: CGRect(x: 0, y: 0, width: 1800, height: 1000), z: 0, layer: 0),
        ]
        let apps = ContentHints.appearances(sceneSpans: spans, sourceSize: source)
        #expect(apps.count == 1)
        #expect(abs(apps[0].t0 - 4.0) < 1e-6)
        #expect(abs(apps[0].t1 - 7.5) < 1e-6)
        #expect(apps[0].rect == CGRect(x: 700, y: 200, width: 400, height: 300))
        #expect(apps[0].source == .window)
    }

    @Test func windowReappearingAfterGapCountsAgain() {
        let rect = CGRect(x: 1200, y: 100, width: 350, height: 150)
        let spans = [
            SceneWindowSpan(id: 10, begin: 2.0, end: 4.0, rect: rect, z: 0, layer: 3),
            SceneWindowSpan(id: 10, begin: 8.0, end: 10.0, rect: rect, z: 0, layer: 3),
        ]
        let apps = ContentHints.appearances(sceneSpans: spans, sourceSize: source)
        #expect(apps.count == 2)
        #expect(abs(apps[0].t0 - 2.0) < 1e-6)
        #expect(abs(apps[1].t0 - 8.0) < 1e-6)
    }

    @Test func fitAppearancesZoomsOutOnlyAndRespectsHoldCapAndWindowOnly() {
        let mainWin = CGRect(x: 200, y: 200, width: 500, height: 400)
        // Toast appears to the right of mainWin, lasting 60s.
        let toast = CGRect(x: 820, y: 200, width: 400, height: 220)
        let cursor = stride(from: 0.0, through: 15.0, by: 0.25).map {
            CursorSample(t: $0, p: CGPoint(x: 450, y: 400), cursor: "arrow")
        }
        var cfg = AutoZoomConfig()
        cfg.windows = [WindowSpan(begin: 0, end: 15, rect: mainWin, id: 1)]
        cfg.appearances = [Appearance(t0: 4.0, t1: 64.0, rect: toast, source: .window)]

        // Off by default: scale stays tight on mainWin (~2.4x).
        let blkOff = ZoomBlock(begin: 0, end: 15,
                               auto: ZoomAutoScale(min: 1.0, max: 3.0, fitReveals: true, fitAppearances: false),
                               show: .auto)
        let expOff = ZoomAutoScaler.expand(blocks: [blkOff], cursor: cursor, sourceSize: source, config: cfg)
        let scaleOffAt5 = ZoomAutoScaler.scale(at: 5.0, in: expOff)!

        // On: zooms out at t=4..8 (capped at maxAppearanceHold=4.0s), returns tight by t=10.
        let blkOn = ZoomBlock(begin: 0, end: 15,
                              auto: ZoomAutoScale(min: 1.0, max: 3.0, fitReveals: true, fitAppearances: true),
                              show: .auto)
        let expOn = ZoomAutoScaler.expand(blocks: [blkOn], cursor: cursor, sourceSize: source, config: cfg)
        let scaleOnAt2 = ZoomAutoScaler.scale(at: 2.0, in: expOn)!
        let scaleOnAt5 = ZoomAutoScaler.scale(at: 5.0, in: expOn)!
        let scaleOnAt11 = ZoomAutoScaler.scale(at: 11.0, in: expOn)!
        #expect(scaleOnAt5 < scaleOffAt5 - 0.2)
        #expect(abs(scaleOnAt2 - scaleOffAt5) < 1e-6)
        #expect(scaleOnAt11 > scaleOnAt5 + 0.2)
        #expect(expOn.actedAppearances[blkOn.id]?.count == 1)

        // Story reports the appearance timestamp and ZoomInspector formats it.
        let story = ZoomBlockSummary.story(of: blkOn, in: [blkOn], cursor: cursor,
                                           sourceSize: source, config: cfg)
        #expect(story.appearances.count == 1)
        #expect(abs(story.appearances[0] - 4.0) < 1e-6)
        #expect(ZoomInspector.appearanceLine(story.appearances)
                == "Made room for something that appeared at 0:04.")

        // "The window" (.window) ignores appearances completely.
        let blkWin = ZoomBlock(begin: 0, end: 15,
                               auto: ZoomAutoScale(min: 1.0, max: 3.0, fitReveals: true, fitAppearances: true),
                               show: .window)
        let expWin = ZoomAutoScaler.expand(blocks: [blkWin], cursor: cursor, sourceSize: source, config: cfg)
        #expect(abs(ZoomAutoScaler.scale(at: 5.0, in: expWin)! - scaleOffAt5) < 1e-6)
        #expect(expWin.actedAppearances[blkWin.id] == nil)
    }

    @Test func zoomAutoScaleCodableDefaultsFitAppearancesFalseAndRoundTrips() throws {
        // Legacy JSON without fitAppearances decodes to false.
        let legacy = Data(#"{"min":1.2,"max":2.8,"fitReveals":true}"#.utf8)
        let decoded = try JSONDecoder().decode(ZoomAutoScale.self, from: legacy)
        #expect(decoded.fitAppearances == false)
        #expect(decoded.fitReveals == true)

        // Round-trip true.
        let on = ZoomAutoScale(min: 1.0, max: 3.0, fitReveals: false, fitAppearances: true)
        let encoded = try JSONEncoder().encode(on)
        let back = try JSONDecoder().decode(ZoomAutoScale.self, from: encoded)
        #expect(back == on)
    }

    @Test func appearancesCollapseAcrossCuts() {
        var cfg = AutoZoomConfig()
        cfg.appearances = [
            // Cut away at t0 (inside cut 2..<5) → dropped.
            Appearance(t0: 3.0, t1: 8.0, rect: CGRect(x: 100, y: 100, width: 200, height: 200)),
            // Survives cut at t0=6.0 → mapped to 3.0..6.0.
            Appearance(t0: 6.0, t1: 9.0, rect: CGRect(x: 200, y: 200, width: 200, height: 200)),
        ]
        let collapsed = cfg.collapsed(cuts: [2.0..<5.0])
        #expect(collapsed.appearances.count == 1)
        #expect(abs(collapsed.appearances[0].t0 - 3.0) < 1e-6)
        #expect(abs(collapsed.appearances[0].t1 - 6.0) < 1e-6)
    }

    @Test func cameraActuallyFramesAppearedWindowOnScreen() {
        // Exact P0 regression scenario: small mainWin in middle, toast to the right.
        let mainWin = CGRect(x: 800, y: 200, width: 200, height: 200)
        let toast = CGRect(x: 1350, y: 200, width: 200, height: 200)
        let cursor = stride(from: 0.0, through: 12.0, by: 0.1).map {
            CursorSample(t: $0, p: CGPoint(x: 900, y: 300), cursor: "arrow")
        }
        var cfg = AutoZoomConfig()
        cfg.windows = [WindowSpan(begin: 0, end: 12, rect: mainWin, id: 1)]
        cfg.appearances = [Appearance(t0: 4.0, t1: 8.0, rect: toast, source: .window)]

        let blk = ZoomBlock(begin: 0, end: 12,
                            auto: ZoomAutoScale(min: 1.0, max: 3.0, fitReveals: false, fitAppearances: true),
                            show: .auto)
        let track = AutoZoomTrack.build(blocks: [blk], cursorSamples: cursor,
                                        sourceSize: source, config: cfg)
        let sampled = AutoZoomTrack.sample(at: 6.0, track: track)
        let halfW = source.width / (2 * sampled.scale)
        let halfH = source.height / (2 * sampled.scale)
        let visible = CGRect(x: sampled.focus.x - halfW, y: sampled.focus.y - halfH,
                             width: 2 * halfW, height: 2 * halfH)
        #expect(visible.contains(mainWin))
        #expect(visible.contains(toast))
    }

    @Test func appearanceHoldStopsAtDiscontinuityAndUsesSettledRect() {
        // Slide-in sliver (0.15s) followed by settled dialog (3.0s) → picks settled rect.
        let sliver = CGRect(x: 1850, y: 100, width: 70, height: 150)
        let settled = CGRect(x: 1500, y: 100, width: 380, height: 150)
        let spans = [
            SceneWindowSpan(id: 1, begin: 0.0, end: 10.0,
                            rect: CGRect(x: 0, y: 0, width: 1920, height: 1080), z: 1, layer: 0),
            // Un-maximizing an already-open window at t=3.0 must NOT fire an appearance.
            SceneWindowSpan(id: 1, begin: 3.0, end: 10.0,
                            rect: CGRect(x: 100, y: 100, width: 800, height: 600), z: 1, layer: 0),
            SceneWindowSpan(id: 9, begin: 4.0, end: 4.15, rect: sliver, z: 0, layer: 3),
            SceneWindowSpan(id: 9, begin: 4.15, end: 7.2, rect: settled, z: 0, layer: 3),
        ]
        let apps = ContentHints.appearances(sceneSpans: spans, sourceSize: source)
        #expect(apps.count == 1)
        #expect(apps[0].rect == settled)

        // Appearance just before a cut at t=5.0 must NOT stay zoomed out after t=5.0.
        let mainWin = CGRect(x: 200, y: 200, width: 400, height: 300)
        let cursor = stride(from: 0.0, through: 10.0, by: 0.25).map {
            CursorSample(t: $0, p: CGPoint(x: 400, y: 350), cursor: "arrow")
        }
        var cfg = AutoZoomConfig()
        cfg.windows = [WindowSpan(begin: 0, end: 10, rect: mainWin, id: 2)]
        cfg.appearances = [Appearance(t0: 4.5, t1: 5.0, rect: settled, source: .window)]
        cfg.discontinuities = [5.0]
        let blk = ZoomBlock(begin: 0, end: 10,
                            auto: ZoomAutoScale(min: 1.0, max: 3.0, fitReveals: false, fitAppearances: true),
                            show: .auto)
        let exp = ZoomAutoScaler.expand(blocks: [blk], cursor: cursor, sourceSize: source, config: cfg)
        let scaleAfterCut = ZoomAutoScaler.scale(at: 6.0, in: exp)!
        #expect(scaleAfterCut > 2.5)
    }
}

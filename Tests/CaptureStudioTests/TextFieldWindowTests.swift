import Testing
import Foundation
import CoreGraphics
@testable import CaptureStudio

/// While a block keeps the frame on a text field, "the window" is the field's
/// window, not the one under the pointer (`AutoZoomConfig.following`).
@Suite struct TextFieldWindowTests {
    private let size = CGSize(width: 1920, height: 1080)
    private let display = DisplayInfo(displayID: 1, pixelWidth: 1920, pixelHeight: 1080,
                                      pointWidth: 1920, pointHeight: 1080, scaleFactor: 1,
                                      originX: 0, originY: 0)
    /// The field's window and a small window the pointer rests on.
    private let big = CGRect(x: 100, y: 100, width: 1200, height: 800)
    private let small = CGRect(x: 1500, y: 100, width: 300, height: 200)
    private let field = CGPoint(x: 400, y: 700)

    private func raw(_ p: CGPoint, end: Double = 10) -> [CursorSample] {
        (0...Int(end * 60)).map { CursorSample(t: Double($0) / 60, p: p, cursor: "arrow") }
    }
    private func at(_ t: Double, _ path: [CursorSample]) -> CGPoint? {
        CursorOverlay.position(at: t, in: path)?.p
    }
    private func hold(_ b: Double, _ e: Double, id: Int? = 1, anchor: CGRect? = nil) -> TypingHold {
        TypingHold(begin: b, end: e, point: field, windowID: id, anchorRect: anchor ?? big)
    }
    private func scene(_ id: Int, _ b: Double, _ e: Double, _ r: CGRect, z: Int = 0) -> SceneWindowSpan {
        SceneWindowSpan(id: id, begin: b, end: e, rect: r, z: z)
    }
    private func ascending(_ w: [WindowSpan]) -> Bool {
        zip(w, w.dropFirst()).allSatisfy { $0.end <= $1.begin + 1e-9 }
    }

    // MARK: load

    @Test func theFrontmostWindowHoldingTheFieldIsTheHoldsWindow() {
        let events: [SceneWindowEvent] = [
            .appear(t: 0, wid: 2, z: 0, x: 300, y: 600, w: 300, h: 200),   // front, over the field
            .appear(t: 0, wid: 1, z: 1, x: 100, y: 100, w: 1200, h: 800),
            .appear(t: 0, wid: 3, z: 2, x: 1500, y: 100, w: 300, h: 200),
        ]
        let holds = [TypingHold(begin: 2, end: 3, point: field),
                     TypingHold(begin: 4, end: 5, point: CGPoint(x: 1000, y: 300)),
                     TypingHold(begin: 6, end: 7, point: CGPoint(x: 1900, y: 1000))]
        let out = TypingHolds.withWindows(holds, sceneEvents: events, pointerLines: [],
                                          display: display, sourceSize: size, duration: 10)
        #expect(out[0].windowID == 2 && out[0].anchorRect == CGRect(x: 300, y: 600, width: 300, height: 200))
        #expect(out[1].windowID == 1 && out[1].anchorRect == big)
        #expect(out[2].windowID == nil && out[2].anchorRect == nil)
    }

    @Test func theWindowSurvivesPinsAndCuts() {
        let h = hold(3, 6)
        let pins = TypingHolds.pins(holds: [h], blocks: [ZoomBlock(begin: 4, end: 10, show: .pointer)])
        #expect(pins.count == 1 && pins[0].begin == 4 && pins[0].windowID == 1 && pins[0].anchorRect == big)
        let run = TypingHolds.pins(holds: [h], blocks: [ZoomBlock(begin: 1, end: 9, show: .field)])
        #expect(run.map(\.begin) == [1] && run[0].end == 9 && run[0].windowID == 1)
        let cut = TypingHolds.collapsed([h], cuts: [4..<5])
        #expect(cut.count == 1 && cut[0].windowID == 1 && cut[0].anchorRect == big)
    }

    // MARK: following

    private func config(_ scene: [SceneWindowSpan], holds: [TypingHold],
                        windows: [WindowSpan]? = nil) -> AutoZoomConfig {
        var c = AutoZoomConfig()
        c.sceneWindows = scene
        c.typingHolds = holds
        c.windows = windows ?? [WindowSpan(begin: 0, end: 10, rect: small, id: 9)]
        return c
    }
    private let block = [ZoomBlock(begin: 0, end: 10, show: .pointer)]

    @Test func theFieldsWindowReplacesThePointersOnlyWhileOnTheField() {
        let c = config([scene(1, 0, 10, big), scene(9, 0, 10, small)], holds: [hold(2, 8)])
        let f = c.following(blocks: block, raw: raw(CGPoint(x: 1600, y: 200)), sourceSize: size)
        #expect(f.config.windows.map(\.id) == [9, 1, 9])
        #expect(f.config.windows.map(\.begin) == [0, 2, 8])
        #expect(ascending(f.config.windows))
        #expect(f.config.fieldSpans == [TimeSpan(begin: 2, end: 8)])
        #expect(at(5, f.cursor) == field)
        #expect(at(9, f.cursor) == CGPoint(x: 1600, y: 200))
    }

    @Test func aHoldWithoutAWindowKeepsTheRecordedWindows() {
        let c = config([scene(9, 0, 10, small)], holds: [hold(2, 8, id: nil)])
        let f = c.following(blocks: block, raw: raw(CGPoint(x: 1600, y: 200)), sourceSize: size)
        #expect(f.config.windows == c.windows)
        #expect(f.config.fieldSpans.isEmpty)
        #expect(at(5, f.cursor) == field)
    }

    @Test func aDraggedWindowCarriesTheField() {
        // Real scene spans of a window dragged at 5 s (and one short wobble).
        let events: [SceneWindowEvent] = [
            .appear(t: 0, wid: 1, z: 0, x: 100, y: 100, w: 1200, h: 800),
            .move(t: 5, wid: 1, x: 400, y: 200, w: 1200, h: 800),
        ]
        let spans = WindowHints.sceneSpans(events: events, display: display, sourceSize: size,
                                           duration: 10, maxCoverage: .infinity)
        #expect(spans.count == 2)
        let c = config(spans, holds: [hold(2, 8)])
        let f = c.following(blocks: block, raw: raw(CGPoint(x: 1600, y: 200)), sourceSize: size)
        #expect(at(3, f.cursor) == field)
        #expect(at(6, f.cursor) == CGPoint(x: field.x + 300, y: field.y + 100))
        let moved = f.config.windows.first { $0.begin <= 6 && 6 < $0.end }
        #expect(moved?.rect == CGRect(x: 400, y: 200, width: 1200, height: 800))
        #expect(ascending(f.config.windows))
    }

    @Test func aGapInTheWindowLeavesAHoleOnlyThere() {
        let c = config([scene(1, 0, 4, big), scene(1, 6, 10, big)], holds: [hold(2, 8)])
        let f = c.following(blocks: block, raw: raw(CGPoint(x: 1600, y: 200)), sourceSize: size)
        #expect(f.config.fieldSpans == [TimeSpan(begin: 2, end: 4), TimeSpan(begin: 6, end: 8)])
        #expect(WindowHints.window(at: 5, in: f.config.windows) == nil)
        #expect(WindowHints.window(at: 3, in: f.config.windows) == big)
        #expect(WindowHints.window(at: 9, in: f.config.windows) == small)
        #expect(at(5, f.cursor) == field)
    }

    @Test func aResizedWindowKeepsTheFieldInside() {
        let shrunk = CGRect(x: 100, y: 100, width: 200, height: 200)
        let c = config([scene(1, 0, 5, big), scene(1, 5, 10, shrunk)], holds: [hold(2, 8)])
        let f = c.following(blocks: block, raw: raw(CGPoint(x: 1600, y: 200)), sourceSize: size)
        // Not a move (another size): no offset, clamped to the window's corner.
        #expect(at(6, f.cursor) == CGPoint(x: 300, y: 300))
    }

    @Test func aWindowCoveringTheWholePictureBoundsNothingUnlessCropped() {
        let huge = CGRect(x: 0, y: 0, width: 1900, height: 1060)
        let holds = [hold(2, 8, anchor: huge)]
        let full = config([scene(1, 0, 10, huge)], holds: holds)
        let f1 = full.following(blocks: block, raw: raw(CGPoint(x: 1600, y: 200)), sourceSize: size)
        #expect(f1.config.fieldSpans.isEmpty)
        #expect(WindowHints.window(at: 5, in: f1.config.windows) == nil)
        var cropped = full
        cropped.viewSize = CGSize(width: 608, height: 1080)
        let f2 = cropped.following(blocks: block, raw: raw(CGPoint(x: 1600, y: 200)), sourceSize: size)
        #expect(f2.config.fieldSpans == [TimeSpan(begin: 2, end: 8)])
        #expect(WindowHints.window(at: 5, in: f2.config.windows) == huge)
    }

    // MARK: expander + story

    @Test func aTextFieldBlockWithARangeFitsTheFieldsWindow() {
        let c = config([scene(1, 0, 10, big), scene(9, 0, 10, small)], holds: [hold(4, 6)])
        let b = ZoomBlock(begin: 0, end: 10, auto: ZoomAutoScale(min: 0.5, max: 3), show: .field)
        let f = c.following(blocks: [b], raw: raw(CGPoint(x: 1600, y: 200)), sourceSize: size)
        let x = ZoomAutoScaler.expand(blocks: [b], cursor: f.cursor, sourceSize: size, config: f.config)
        let fitBig = ZoomAutoScaler.fitScale(subject: big, view: size, min: 0.5, max: 3)
        // The whole block waits on the field (before the burst: the next one).
        for t in [1.0, 5.0, 9.0] { #expect(ZoomAutoScaler.scale(at: t, in: x) == fitBig) }
        // Before: the pointer's small window.
        let old = ZoomAutoScaler.expand(blocks: [b], cursor: f.cursor, sourceSize: size, config: c)
        #expect((ZoomAutoScaler.scale(at: 5, in: old) ?? 0) > (fitBig ?? 0))
    }

    @Test func typingInAnotherWindowFramesTheField() {
        // Text field + Window: home is the small window, typing in the big one.
        let c = config([scene(1, 0, 10, big), scene(9, 0, 10, small)], holds: [hold(4, 6)])
        let b = ZoomBlock(begin: 0, end: 10, auto: ZoomAutoScale(min: 0.5, max: 3), show: .window)
        let f = c.following(blocks: [b], raw: raw(CGPoint(x: 1600, y: 200)), sourceSize: size)
        let x = ZoomAutoScaler.expand(blocks: [b], cursor: f.cursor, sourceSize: size, config: f.config)
        #expect(WindowHints.window(at: 5, in: x.windows) == big)
        #expect(!x.pointerHolds.contains { $0.begin <= 5 && 5 < $0.end })
        #expect(WindowHints.window(at: 2, in: x.windows) == small)
        #expect(x.homeWindowID[b.id] == 9)
        let fitBig = ZoomAutoScaler.fitScale(subject: big, view: size, min: 0.5, max: 3)
        #expect(ZoomAutoScaler.scale(at: 5, in: x) == fitBig)
    }

    @Test func theStoryOnACutTimelineReadsTheFieldsWindow() {
        let c = config([scene(1, 0, 10, big), scene(9, 0, 10, small)], holds: [hold(4, 7)])
        let b = ZoomBlock(begin: 0, end: 10, auto: ZoomAutoScale(min: 0.5, max: 3), show: .window)
        let story = ZoomBlockSummary.story(of: b, in: [b], cursor: raw(CGPoint(x: 1600, y: 200)),
                                           sourceSize: size, config: c, cuts: [1..<2])
        let typing = story.phases.filter { $0.kind == .typing }
        let fitBig = ZoomAutoScaler.fitScale(subject: big, view: size, min: 0.5, max: 3)
        #expect(typing.count == 1)
        #expect(typing.first.map { abs($0.begin - 4) < 1e-6 && abs($0.end - 7) < 1e-6 } == true)
        #expect(typing.first?.scale == fitBig)
    }

    @Test func theTrackHoldsTheFieldsWindow() {
        // A plain follow block (no range): the field's window bounds the frame.
        let c = config([scene(1, 0, 10, big), scene(9, 0, 10, small)], holds: [hold(3, 8)])
        let track = AutoZoomTrack.build(blocks: [ZoomBlock(begin: 0, end: 10, scale: 2, show: .pointer)],
                                        cursorSamples: raw(CGPoint(x: 1600, y: 200)),
                                        sourceSize: size, config: c)
        let focus = AutoZoomTrack.sample(at: 7, track: track).focus
        #expect(big.insetBy(dx: -1, dy: -1).contains(focus))
    }
}

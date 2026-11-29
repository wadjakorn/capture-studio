import Testing
import Foundation
import CoreGraphics
@testable import CaptureStudio

/// "Show" as checkboxes (Text field / Window / Pointer) and the per-block
/// pointer path that "Text field" changes.
@Suite struct ShowTicksTests {
    private let size = CGSize(width: 1000, height: 1000)

    private func cursor(_ p: CGPoint, end: Double = 10) -> [CursorSample] {
        (0...Int(end * 60)).map { CursorSample(t: Double($0) / 60, p: p, cursor: "arrow") }
    }

    private func at(_ t: Double, _ path: [CursorSample]) -> CGPoint? {
        CursorOverlay.position(at: t, in: path)?.p
    }

    // MARK: codable

    @Test func fieldAndTypingOffRoundTrip() throws {
        let b = ZoomBlock(begin: 1, end: 3, show: .field)
        let c = ZoomBlock(begin: 1, end: 3, show: .window, followsTyping: false)
        let enc = JSONEncoder()
        let d1 = try JSONDecoder().decode(ZoomBlock.self, from: enc.encode(b))
        let d2 = try JSONDecoder().decode(ZoomBlock.self, from: enc.encode(c))
        #expect(d1 == b && d2 == c)
        // nil is not written.
        let json = String(decoding: try enc.encode(ZoomBlock(begin: 1, end: 3)), as: UTF8.self)
        #expect(!json.contains("followsTyping"))
        // Older JSON: typing on.
        let old = #"{"id":"\#(UUID().uuidString)","begin":1,"end":2,"show":"pointer"}"#
        let o = try JSONDecoder().decode(ZoomBlock.self, from: Data(old.utf8))
        #expect(o.followsTyping == nil && o.effectiveFollowsTyping)
    }

    @Test func defaultFollowsTypingRoundTrips() throws {
        let e = EditState(zoomDefaultFollowsTyping: false)
        let d = try JSONDecoder().decode(EditState.self, from: JSONEncoder().encode(e))
        #expect(d.zoomDefaultFollowsTyping == false)
    }

    // MARK: ticks

    @Test func ticksReadFromTheBlock() {
        func t(_ show: ZoomShow?, _ typing: Bool? = nil, auto: Bool = false,
               data: Bool = true) -> ZoomShowTicks {
            ZoomShowTicks(ZoomBlock(begin: 0, end: 1, auto: auto ? ZoomAutoScale() : nil,
                                    show: show, followsTyping: typing), hasWindowData: data)
        }
        #expect(t(.auto) == ZoomShowTicks(field: true, window: true, pointer: true))
        #expect(t(.both, false) == ZoomShowTicks(field: false, window: true, pointer: true))
        #expect(t(.window) == ZoomShowTicks(field: true, window: true, pointer: false))
        #expect(t(.pointer, false) == ZoomShowTicks(field: false, window: false, pointer: true))
        #expect(t(.field, false) == ZoomShowTicks(field: true, window: false, pointer: false))
        // Never chosen: a range decides for me, one level follows the pointer.
        #expect(t(nil, auto: true) == ZoomShowTicks(field: true, window: true, pointer: true))
        #expect(t(nil) == ZoomShowTicks(field: true, window: false, pointer: true))
        // No window data: window choices read as the pointer.
        #expect(t(.window, data: false) == ZoomShowTicks(field: true, window: false, pointer: true))
        #expect(t(.auto, data: false) == ZoomShowTicks(field: true, window: false, pointer: true))
    }

    @Test func ticksWriteTheBlock() {
        let base = ZoomBlock(begin: 0, end: 1, show: .pointer)
        func w(_ f: Bool, _ win: Bool, _ p: Bool, from b: ZoomBlock = base) -> ZoomBlock {
            ZoomShowTicks(field: f, window: win, pointer: p).applied(to: b)
        }
        #expect(w(true, true, true).show == .auto)
        #expect(w(true, true, true).followsTyping == nil)
        #expect(w(false, true, true).followsTyping == false)
        #expect(w(true, true, false).show == .window)
        #expect(w(false, false, true).show == .pointer)
        #expect(w(true, false, false).show == .field)
        #expect(w(true, false, false, from: ZoomBlock(begin: 0, end: 1, show: .pointer,
                                                       followsTyping: false)).followsTyping == nil)
        // Window + Pointer keeps "keep both".
        #expect(w(false, true, true, from: ZoomBlock(begin: 0, end: 1, show: .both)).show == .both)
        // Nothing ticked changes nothing.
        #expect(w(false, false, false) == base)
        // Read back what was written.
        for f in [false, true] { for win in [false, true] { for p in [false, true] {
            let ticks = ZoomShowTicks(field: f, window: win, pointer: p)
            guard !ticks.isEmpty else { continue }
            let back = ZoomShowTicks(ticks.applied(to: base))
            // "Text field" alone always has the field ticked.
            #expect(back == ticks)
        } } }
    }

    @Test func fieldAloneExpandsOnlyWithARange() {
        #expect(!ZoomAutoScaler.expands(ZoomBlock(begin: 0, end: 1, scale: 2, show: .field)))
        #expect(ZoomAutoScaler.expands(ZoomBlock(begin: 0, end: 1, auto: ZoomAutoScale(),
                                                 show: .field)))
    }

    @Test func applyToAllCopiesTextField() {
        let src = ZoomBlock(begin: 0, end: 1, show: .window, followsTyping: false)
        let other = ZoomBlock(begin: 2, end: 3, show: .pointer)
        let out = ZoomTimeline.applyingFollowSettings(of: src.id, toAll: [src, other],
                                                      fields: [.show])
        #expect(out[1].show == .window && out[1].followsTyping == false)
    }

    // MARK: path

    private let raw = (0...600).map {
        CursorSample(t: Double($0) / 60, p: CGPoint(x: 900, y: 100), cursor: "arrow")
    }
    private let field1 = CGPoint(x: 100, y: 800)
    private let field2 = CGPoint(x: 500, y: 500)
    private var holds: [TypingHold] {
        [TypingHold(begin: 3, end: 4, point: field1), TypingHold(begin: 6, end: 7, point: field2)]
    }

    @Test func textFieldOnPinsOnlyWhileTyping() {
        let path = TypingHolds.zoomPath(raw: raw, holds: holds,
                                        blocks: [ZoomBlock(begin: 0, end: 10, show: .pointer)])
        #expect(at(2, path) == CGPoint(x: 900, y: 100))
        #expect(at(3.5, path) == field1)
        #expect(at(5, path) == CGPoint(x: 900, y: 100))
        #expect(at(6.5, path) == field2)
    }

    @Test func textFieldOffIsTheRealPointer() {
        let path = TypingHolds.zoomPath(
            raw: raw, holds: holds,
            blocks: [ZoomBlock(begin: 0, end: 10, show: .pointer, followsTyping: false)])
        #expect(path == raw)
        // A fixed spot ignores typing too.
        let spot = TypingHolds.zoomPath(raw: raw, holds: holds,
                                        blocks: [ZoomBlock(begin: 0, end: 10, mode: .manual)])
        #expect(spot == raw)
    }

    @Test func fieldAloneStaysOnTheLastField() {
        let path = TypingHolds.zoomPath(raw: raw, holds: holds,
                                        blocks: [ZoomBlock(begin: 1, end: 9, show: .field)])
        #expect(at(0.5, path) == CGPoint(x: 900, y: 100))   // outside the block
        #expect(at(1.5, path) == field1)                     // before the first: the next
        #expect(at(5, path) == field1)                       // between: the last
        #expect(at(8.5, path) == field2)
        #expect(at(9.5, path) == CGPoint(x: 900, y: 100))
        #expect(zip(path, path.dropFirst()).allSatisfy { $0.t <= $1.t })
    }

    @Test func splittingAFieldBlockChangesNothing() {
        let one = TypingHolds.zoomPath(raw: raw, holds: holds,
                                       blocks: [ZoomBlock(begin: 1, end: 9, show: .field)])
        let two = TypingHolds.zoomPath(raw: raw, holds: holds,
                                       blocks: [ZoomBlock(begin: 1, end: 5, show: .field),
                                                ZoomBlock(begin: 5, end: 9, show: .field)])
        for t in stride(from: 0.0, through: 10, by: 0.25) {
            #expect(at(t, one) == at(t, two))
        }
    }

    @Test func fieldAloneWithoutTypingIsThePointer() {
        let path = TypingHolds.zoomPath(raw: raw, holds: holds,
                                        blocks: [ZoomBlock(begin: 8, end: 10, show: .field)])
        #expect(path == raw)
    }

    @Test func aHoldWithNoSampleInsideStillPins() {
        let sparse = [CursorSample(t: 0, p: .zero, cursor: "arrow"),
                      CursorSample(t: 10, p: .zero, cursor: "arrow")]
        let path = TypingHolds.zoomPath(raw: sparse, holds: holds,
                                        blocks: [ZoomBlock(begin: 0, end: 10, show: .pointer)])
        #expect(at(3.5, path) == field1)
    }

    // MARK: track + story

    @Test func trackIgnoresTypingWhenTextFieldIsOff() {
        let big = CGSize(width: 1920, height: 1080)
        var cfg = AutoZoomConfig()
        cfg.typingHolds = [TypingHold(begin: 3, end: 8, point: CGPoint(x: 300, y: 900))]
        let rawFar = (0...600).map { CursorSample(t: Double($0) / 60,
                                                  p: CGPoint(x: 1700, y: 150), cursor: "arrow") }
        func focus(_ typing: Bool?) -> CGPoint {
            let track = AutoZoomTrack.build(
                blocks: [ZoomBlock(begin: 0, end: 10, scale: 2, show: .pointer,
                                   followsTyping: typing)],
                cursorSamples: rawFar, sourceSize: big, config: cfg)
            return AutoZoomTrack.sample(at: 7, track: track).focus
        }
        #expect(abs(focus(nil).x - 300) <= 480)
        #expect(abs(focus(false).x - 1700) <= 480)
    }

    @Test func storySaysWhatTheFieldBlockDoes() {
        var cfg = AutoZoomConfig()
        cfg.typingHolds = holds
        let field = ZoomBlock(begin: 1, end: 9, scale: 2, show: .field)
        let story = ZoomBlockSummary.story(of: field, in: [field], cursor: raw,
                                           sourceSize: size, config: cfg)
        let kinds = story.phases.map(\.kind)
        #expect(kinds.contains(.typing) && kinds.contains(.field))
        #expect(!kinds.contains(.pointer))

        let off = ZoomBlock(begin: 1, end: 9, scale: 2, show: .pointer, followsTyping: false)
        let offStory = ZoomBlockSummary.story(of: off, in: [off], cursor: raw,
                                              sourceSize: size, config: cfg)
        #expect(!offStory.phases.contains { $0.kind == .typing || $0.kind == .field })
    }

    @Test func storyOnTheCutTimelineMatches() {
        var cfg = AutoZoomConfig()
        cfg.typingHolds = holds
        let b = ZoomBlock(begin: 0, end: 10, scale: 2, show: .pointer)
        // A cut over the start of the second burst.
        let story = ZoomBlockSummary.story(of: b, in: [b], cursor: raw, sourceSize: size,
                                           config: cfg, cuts: [5.5..<6.2])
        let typing = story.phases.filter { $0.kind == .typing }
        #expect(typing.count == 2)
        // Reported in master time: the second burst starts after the cut.
        #expect(typing.last.map { $0.begin >= 6.2 - 1e-6 && $0.end <= 7 + 1e-6 } == true)
    }
}

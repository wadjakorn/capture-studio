import Testing
import Foundation
import CoreGraphics
@testable import CaptureStudio

/// Typing holds: where the frame stays while typing, and the pointer path the
/// zoom follows through them.
@Suite struct TypingHoldsTests {
    private let size = CGSize(width: 1000, height: 1000)

    private func cursor(_ p: CGPoint, end: Double = 10) -> [CursorSample] {
        (0...Int(end * 60)).map { CursorSample(t: Double($0) / 60, p: p, cursor: "arrow") }
    }

    // MARK: focus (no field known)

    @Test func usesTheFocusingClick() {
        var a = ZoomActivity()
        a.clicks = [ClickSample(t: 2, p: CGPoint(x: 100, y: 900))]
        let p = TypingHolds.focus(TimeSpan(begin: 5, end: 7), activity: a,
                                  cursorSamples: cursor(CGPoint(x: 600, y: 400)), window: 10)
        #expect(p == CGPoint(x: 100, y: 900))
    }

    @Test func aDragAfterTheClickFallsBackToThePointer() {
        var a = ZoomActivity()
        a.clicks = [ClickSample(t: 2, p: CGPoint(x: 100, y: 900))]
        a.drags = [TimeSpan(begin: 3, end: 4)]
        let p = TypingHolds.focus(TimeSpan(begin: 5, end: 7), activity: a,
                                  cursorSamples: cursor(CGPoint(x: 600, y: 400)), window: 10)
        #expect(p == CGPoint(x: 600, y: 400))
    }

    @Test func aDragBeforeTheClickDoesNotMatter() {
        var a = ZoomActivity()
        a.clicks = [ClickSample(t: 2, p: CGPoint(x: 100, y: 900))]
        a.drags = [TimeSpan(begin: 0.5, end: 1.5)]
        let p = TypingHolds.focus(TimeSpan(begin: 5, end: 7), activity: a,
                                  cursorSamples: cursor(CGPoint(x: 600, y: 400)), window: 10)
        #expect(p == CGPoint(x: 100, y: 900))
    }

    // MARK: build

    @Test func shortBurstsGetNoHold() {
        let a = ZoomActivity(typing: [TimeSpan(begin: 2, end: 2.5), TimeSpan(begin: 4, end: 6)])
        let holds = TypingHolds.build(activity: a, cursorSamples: cursor(CGPoint(x: 300, y: 300)),
                                      caretTracks: [], sourceSize: size)
        #expect(holds == [TypingHold(begin: 4, end: 6, point: CGPoint(x: 300, y: 300))])
    }

    // MARK: follow path

    @Test func theFollowedPointerSitsOnTheHoldOnlyDuringIt() {
        let raw = cursor(CGPoint(x: 900, y: 100))
        let hold = TypingHold(begin: 3, end: 5, point: CGPoint(x: 200, y: 700))
        let path = TypingHolds.followPath(raw, holds: [hold])
        func at(_ t: Double) -> CGPoint? { CursorOverlay.position(at: t, in: path)?.p }
        #expect(at(2.5) == CGPoint(x: 900, y: 100))
        #expect(at(3.0) == CGPoint(x: 200, y: 700))
        #expect(at(4.9) == CGPoint(x: 200, y: 700))
        #expect(at(5.5) == CGPoint(x: 900, y: 100))
        #expect(zip(path, path.dropFirst()).allSatisfy { $0.t <= $1.t })
    }

    @Test func aFollowBlockFramesTheFieldWhileTyping() {
        let size = CGSize(width: 1920, height: 1080)
        let raw = (0...600).map { CursorSample(t: Double($0) / 60,
                                               p: CGPoint(x: 1700, y: 150), cursor: "arrow") }
        let hold = TypingHold(begin: 3, end: 8, point: CGPoint(x: 300, y: 900))
        let path = TypingHolds.followPath(raw, holds: [hold])
        let track = AutoZoomTrack.build(blocks: [ZoomBlock(begin: 0, end: 10, scale: 2)],
                                        cursorSamples: path, sourceSize: size)
        let typing = AutoZoomTrack.sample(at: 7, track: track).focus
        let before = AutoZoomTrack.sample(at: 2.5, track: track).focus
        // Half the view at 2× is 480 × 270: the field is in the frame while typing.
        #expect(abs(typing.x - 300) <= 480 && abs(typing.y - 900) <= 270)
        #expect(abs(before.x - 1700) <= 480)
    }

    @Test func collapsedAcrossACut() {
        let holds = [TypingHold(begin: 2, end: 4, point: .zero),
                     TypingHold(begin: 6, end: 7, point: CGPoint(x: 1, y: 1))]
        let c = TypingHolds.collapsed(holds, cuts: [5..<8])
        #expect(c == [TypingHold(begin: 2, end: 4, point: .zero)])
        let shifted = TypingHolds.collapsed([TypingHold(begin: 6, end: 7, point: .zero)],
                                            cuts: [1..<3])
        #expect(shifted.count == 1 && abs(shifted[0].begin - 4) < 1e-9)
    }
}

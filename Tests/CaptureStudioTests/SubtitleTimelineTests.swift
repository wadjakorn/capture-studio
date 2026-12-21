import Testing
import Foundation
@testable import CaptureStudio

@Suite struct SubtitleTimelineTests {
    private func cue(_ begin: Double, _ end: Double, _ text: String = "") -> SubtitleCue {
        SubtitleCue(begin: begin, end: end, text: text)
    }

    @Test func activeIsHalfOpen() {
        let c = [cue(2, 4)]
        #expect(SubtitleTimeline.active(at: 1.99, cues: c).isEmpty)
        #expect(SubtitleTimeline.active(at: 2, cues: c).count == 1)
        #expect(SubtitleTimeline.active(at: 3.99, cues: c).count == 1)
        #expect(SubtitleTimeline.active(at: 4, cues: c).isEmpty)
    }

    @Test func effectiveOffsetZeroMatchesOldClamp() {
        let c = [cue(1, 5, "keep"), cue(8, 12, "clamp"), cue(20, 22, "drop")]
        let out = SubtitleTimeline.effective(c, offset: 0, duration: 10)
        #expect(out.count == 2)
        #expect(out[0].text == "keep" && out[0].end == 5)
        #expect(out[1].text == "clamp" && out[1].end == 10)   // clamped to duration
    }

    @Test func effectiveDropsCueStartingAtDuration() {
        #expect(SubtitleTimeline.effective([cue(10, 11)], offset: 0, duration: 10).isEmpty)
    }

    @Test func effectivePositiveOffsetShiftsLater() {
        let out = SubtitleTimeline.effective([cue(1, 2)], offset: 3, duration: 10)
        #expect(out.count == 1 && out[0].begin == 4 && out[0].end == 5)
    }

    @Test func effectiveNegativeOffsetShiftsEarlier() {
        let out = SubtitleTimeline.effective([cue(5, 6)], offset: -3, duration: 10)
        #expect(out.count == 1 && out[0].begin == 2 && out[0].end == 3)
    }

    @Test func effectiveDropsCueShiftedPastEnd() {
        #expect(SubtitleTimeline.effective([cue(8, 9)], offset: 5, duration: 10).isEmpty)
    }

    @Test func effectiveDropsCueShiftedBeforeZero() {
        #expect(SubtitleTimeline.effective([cue(1, 2)], offset: -5, duration: 10).isEmpty)
    }

    @Test func effectiveClampsBeginAtZero() {
        let out = SubtitleTimeline.effective([cue(1, 4)], offset: -2, duration: 10)
        #expect(out.count == 1 && out[0].begin == 0 && out[0].end == 2)
    }

    @Test func effectiveClampsEndAtDuration() {
        let out = SubtitleTimeline.effective([cue(7, 11)], offset: 1, duration: 10)
        #expect(out.count == 1 && out[0].begin == 8 && out[0].end == 10)
    }

    @Test func subRowsSingleRowWhenNoOverlap() {
        let rows = SubtitleTimeline.subRows([cue(0, 1), cue(1, 2), cue(2, 3)])
        #expect(rows.count == 1 && rows[0].count == 3)
    }

    @Test func subRowsSecondRowOnOverlap() {
        let rows = SubtitleTimeline.subRows([cue(0, 3), cue(1, 4)])
        #expect(rows.count == 2)
    }

    @Test func unmapNoCutsReturnsUnchanged() {
        let c = [cue(1, 4, "a"), cue(12, 15, "beyond")]
        let out = SubtitleTimeline.unmap(c, cuts: [], duration: 10)
        #expect(out == c)
    }

    @Test func unmapSkipsTrimAndCutAndSplitsStraddlingCue() {
        // Master 60s; leading trim [0,10), middle cut [25,35), trailing trim [50,60).
        // Visible: [10,25) (collapsed 0..15) and [35,50) (collapsed 15..30).
        let cuts = [0.0..<10.0, 25.0..<35.0, 50.0..<60.0]
        let c1 = cue(0, 5, "start")
        let c2 = cue(14, 17, "across cut")
        let c3 = cue(20, 25, "after cut")
        let c4 = cue(32, 35, "past end")

        let mapped = SubtitleTimeline.unmap([c1, c2, c3, c4], cuts: cuts, duration: 60)
        #expect(mapped.count == 4)
        #expect(mapped[0].id == c1.id && mapped[0].begin == 10 && mapped[0].end == 15 && mapped[0].text == "start")
        #expect(mapped[1].id == c2.id && mapped[1].begin == 24 && mapped[1].end == 25 && mapped[1].text == "across cut")
        #expect(mapped[2].id != c2.id && mapped[2].begin == 35 && mapped[2].end == 37 && mapped[2].text == "across cut")
        #expect(mapped[3].id == c3.id && mapped[3].begin == 40 && mapped[3].end == 45 && mapped[3].text == "after cut")

        // Round-trip back through TimelineCut.span reproduces the original collapsed intervals.
        let collapsed = mapped.compactMap { TimelineCut.span(begin: $0.begin, end: $0.end, cuts: cuts) }
        #expect(collapsed.count == 4)
        #expect(collapsed[0].begin == 0 && collapsed[0].end == 5)
        #expect(collapsed[1].begin == 14 && collapsed[1].end == 15)
        #expect(collapsed[2].begin == 15 && collapsed[2].end == 17)
        #expect(collapsed[3].begin == 20 && collapsed[3].end == 25)
    }
}

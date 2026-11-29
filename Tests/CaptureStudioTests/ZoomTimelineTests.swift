import Testing
import Foundation
@testable import CaptureStudio

@Suite struct ZoomTimelineTests {
    private func block(_ begin: Double, _ end: Double, scale: Double? = nil) -> ZoomBlock {
        ZoomBlock(begin: begin, end: end, scale: scale)
    }

    @Test func addClampsIntoClip() {
        let (blocks, id) = ZoomTimeline.add([], atTime: 5, width: 2, duration: 10)
        let b = blocks.first { $0.id == id }!
        #expect(b.begin == 5)
        #expect(b.end == 7)
    }

    @Test func addPastDurationClampsEnd() {
        let (blocks, id) = ZoomTimeline.add([], atTime: 9.5, width: 2, duration: 10)
        let b = blocks.first { $0.id == id }!
        #expect(b.begin == 9.5)
        #expect(b.end == 10)
    }

    @Test func addCannotOverlapNextBlock() {
        let existing = [block(6, 8)]
        let (blocks, id) = ZoomTimeline.add(existing, atTime: 5, width: 5, duration: 10)
        let b = blocks.first { $0.id == id }!
        #expect(b.begin == 5)
        #expect(b.end == 6)   // clamped to the next block's begin
    }

    @Test func moveBeginCannotCrossPreviousEnd() {
        let a = block(0, 2)
        let bId = UUID()
        let b = ZoomBlock(id: bId, begin: 3, end: 5)
        let out = ZoomTimeline.moveBegin([a, b], id: bId, toTime: 1, duration: 10)
        let moved = out.first { $0.id == bId }!
        #expect(moved.begin == 2)   // clamped to a.end
    }

    @Test func moveEndCannotCrossNextBegin() {
        let aId = UUID()
        let a = ZoomBlock(id: aId, begin: 0, end: 2)
        let b = block(3, 5)
        let out = ZoomTimeline.moveEnd([a, b], id: aId, toTime: 4, duration: 10)
        let moved = out.first { $0.id == aId }!
        #expect(moved.end == 3)     // clamped to b.begin
    }

    @Test func moveBlockKeepsWidthAndStaysInsideNeighbors() {
        let a = block(0, 2)
        let cId = UUID()
        let c = ZoomBlock(id: cId, begin: 3, end: 4)   // width 1
        let out = ZoomTimeline.moveBlock([a, c], id: cId, toBegin: 0.5, duration: 10)
        let moved = out.first { $0.id == cId }!
        #expect(moved.begin == 2)       // clamped to a.end
        #expect(moved.end == 3)         // width preserved
    }

    @Test func removeDropsBlock() {
        let aId = UUID()
        let a = ZoomBlock(id: aId, begin: 0, end: 2)
        let out = ZoomTimeline.remove([a, block(3, 5)], id: aId)
        #expect(out.count == 1)
        #expect(!out.contains { $0.id == aId })
    }

    // MARK: - Split (start/stop point mid-zoom)

    @Test func splitProducesTwoTouchingBlocks() {
        let aId = UUID()
        let a = ZoomBlock(id: aId, begin: 0, end: 4, scale: 2)
        let (out, newID) = ZoomTimeline.split([a], atTime: 2.5)
        #expect(out.count == 2)
        #expect(newID != nil)
        let left = out.first { $0.id == aId }!
        let right = out.first { $0.id == newID }!
        #expect(left.begin == 0)
        #expect(left.end == 2.5)
        #expect(right.begin == 2.5)     // touching → continuous run
        #expect(right.end == 4)
    }

    @Test func splitKeepsSettingsOnBothHalves() {
        let a = ZoomBlock(begin: 0, end: 4, scale: 3, sensitivity: 0.2,
                          overflow: true, mode: .manual, focusX: 0.6, focusY: 0.4)
        let (out, newID) = ZoomTimeline.split([a], atTime: 2)
        for b in out {
            #expect(b.scale == 3)
            #expect(b.sensitivity == 0.2)
            #expect(b.overflow == true)
            #expect(b.mode == .manual)
            #expect(b.focusX == 0.6)
            #expect(b.focusY == 0.4)
        }
        #expect(out.contains { $0.id == newID })
    }

    @Test func splitOutsideAnyBlockIsNoOp() {
        let blocks = [block(0, 2), block(3, 5)]
        let (out, newID) = ZoomTimeline.split(blocks, atTime: 2.5)   // in the gap
        #expect(newID == nil)
        #expect(out.count == 2)
    }

    @Test func splitTooCloseToEdgeIsNoOp() {
        let (out, newID) = ZoomTimeline.split([block(0, 4)], atTime: 0.01)
        #expect(newID == nil)
        #expect(out.count == 1)
    }

    @Test func applyingFollowSettingsCopiesSensitivityAndOverflowOnly() {
        let a = ZoomBlock(begin: 0, end: 2, scale: 3, sensitivity: 0.1, overflow: true)
        let b = ZoomBlock(begin: 4, end: 6, scale: 1.5, sensitivity: 0.9, overflow: false,
                          mode: .manual, focusX: 0.2, focusY: 0.7)
        let c = ZoomBlock(begin: 8, end: 9)
        let out = ZoomTimeline.applyingFollowSettings(of: a.id, toAll: [a, b, c])
        #expect(out.map(\.sensitivity) == [0.1, 0.1, 0.1])
        #expect(out.map(\.overflow) == [true, true, true])
        // Framing stays per block.
        #expect(out[1].scale == 1.5 && out[1].mode == .manual && out[1].focusX == 0.2)
        #expect(out[2].scale == nil && out[2].begin == 8 && out[2].id == c.id)
        // nil ("use the default") is copied too.
        #expect(ZoomTimeline.applyingFollowSettings(of: c.id, toAll: [a, b, c])
            .allSatisfy { $0.sensitivity == nil && $0.overflow == nil })
        // Unknown id: unchanged.
        #expect(ZoomTimeline.applyingFollowSettings(of: UUID(), toAll: [a, b, c]) == [a, b, c])
    }

    @Test func applyingFollowSettingsRespectsSelectedFields() {
        let rangeA = ZoomAutoScale(min: 1.1, max: 2.5, fitReveals: false, fitAppearances: true)
        let rangeB = ZoomAutoScale(min: 1.5, max: 3.0, fitReveals: true, fitAppearances: false)
        let a = ZoomBlock(begin: 0, end: 3, scale: 1.6, sensitivity: 0.2, overflow: true,
                          auto: rangeA, show: .pointer, windowID: 10)
        let b = ZoomBlock(begin: 4, end: 7, scale: 2.2, sensitivity: 0.8, overflow: false,
                          auto: rangeB, show: .both, windowID: 20)
        let m = ZoomBlock(begin: 8, end: 10, scale: 1.8, sensitivity: 0.9, overflow: false,
                          mode: .manual, focusX: 0.3, focusY: 0.4)

        // Show only: updates follow blocks' `show`, leaves range/scale/motion/edge/windowIDs intact.
        let showOnly = ZoomTimeline.applyingFollowSettings(of: a.id, toAll: [a, b, m], fields: [.show])
        #expect(showOnly[1].show == .pointer)
        #expect(showOnly[1].auto == rangeB)
        #expect(showOnly[1].scale == 2.2)
        #expect(showOnly[1].sensitivity == 0.8)
        #expect(showOnly[1].overflow == false)
        #expect(showOnly[1].windowIDs == [20])
        #expect(showOnly[2] == m)

        // Zoom range only: updates follow blocks' `auto`, leaves `show`/motion/edge/scale intact.
        let zoomOnly = ZoomTimeline.applyingFollowSettings(of: a.id, toAll: [a, b, m], fields: [.zoom])
        #expect(zoomOnly[1].auto == rangeA)
        #expect(zoomOnly[1].show == .both)
        #expect(zoomOnly[1].sensitivity == 0.8)
        #expect(zoomOnly[1].overflow == false)
        #expect(zoomOnly[2].scale == 1.8)

        // Fixed scale (`[.zoom, .scale]`) from a one-level block sets scale everywhere
        // and turns follow blocks into one-level without touching show/motion/edge.
        let fixedSrc = ZoomBlock(begin: 0, end: 3, scale: 1.4, sensitivity: 0.1, overflow: true,
                                 auto: nil, show: .pointer)
        let scaleOnly = ZoomTimeline.applyingFollowSettings(of: fixedSrc.id, toAll: [fixedSrc, b, m],
                                                            fields: [.zoom, .scale])
        #expect(scaleOnly[1].scale == 1.4 && scaleOnly[1].auto == nil)
        #expect(scaleOnly[1].show == .both && scaleOnly[1].sensitivity == 0.8)
        #expect(scaleOnly[2].scale == 1.4 && scaleOnly[2].sensitivity == 0.9)

        // Motion only: updates sensitivity on every block (including manual), nothing else.
        let motionOnly = ZoomTimeline.applyingFollowSettings(of: a.id, toAll: [a, b, m], fields: [.motion])
        #expect(motionOnly.map(\.sensitivity) == [0.2, 0.2, 0.2])
        #expect(motionOnly[1].show == .both && motionOnly[1].auto == rangeB && motionOnly[1].overflow == false)

        // Edge only: updates overflow when source does not hold a window; skips when it does.
        let edgeOnly = ZoomTimeline.applyingFollowSettings(of: a.id, toAll: [a, b, m], fields: [.edge])
        #expect(edgeOnly.map(\.overflow) == [true, true, true])
        #expect(edgeOnly[1].sensitivity == 0.8 && edgeOnly[1].show == .both)
        let heldEdge = ZoomTimeline.applyingFollowSettings(of: b.id, toAll: [a, b, m], fields: [.edge])
        #expect(heldEdge[0].overflow == true) // b holds window (.both), so edge is not spread

        // Empty selection is a no-op.
        #expect(ZoomTimeline.applyingFollowSettings(of: a.id, toAll: [a, b, m], fields: []) == [a, b, m])
    }
}

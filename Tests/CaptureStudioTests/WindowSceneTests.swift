import Testing
import Foundation
import CoreGraphics
@testable import CaptureStudio

/// Part 0b: additive scene-window log in `windows.jsonl`, backward compatibility
/// with legacy `WindowLine` readers, scene span reconstruction, and shared
/// cut-collapsing on `AutoZoomConfig`.
@Suite struct WindowSceneTests {
    private let hd = CGSize(width: 1920, height: 1080)
    private let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    private let display = DisplayInfo(displayID: 1, pixelWidth: 1920, pixelHeight: 1080,
                                      pointWidth: 1920, pointHeight: 1080, scaleFactor: 1,
                                      originX: 0, originY: 0)

    private func cand(_ id: Int, _ frame: CGRect, pid: Int32 = 10, layer: Int = 0,
                      alpha: Double = 1) -> WindowCandidate {
        WindowCandidate(id: id, pid: pid, layer: layer, alpha: alpha, frame: frame)
    }

    // MARK: - Codec & backward compatibility

    @Test func mixedPointerAndSceneLinesRoundTripAndLegacyReaderSkipsScene() throws {
        let pointer = [
            WindowLine(t: 0.1, id: 7, x: 10, y: 20, w: 300, h: 200),
            .none(t: 2.0),
        ]
        let scene: [SceneWindowEvent] = [
            .appear(t: 0.1, wid: 7, z: 0, x: 10, y: 20, w: 300, h: 200),
            .appear(t: 0.1, wid: 9, z: 1, x: 500, y: 100, w: 600, h: 400, layer: 3),
            .move(t: 1.0, wid: 7, x: 50, y: 20, w: 300, h: 200),
            .order(t: 1.5, order: [9, 7]),
            .disappear(t: 2.0, wid: 9),
        ]
        var data = try WindowsCodec.encodeAll(pointer: pointer, scene: scene)
        data.append(Data("corrupt line\n".utf8))

        // Legacy reader sees ONLY pointer-window lines — scene lines never collide.
        #expect(WindowsCodec.decodeLines(data) == pointer)

        let both = WindowsCodec.decodeAll(data)
        #expect(both.pointer == pointer)
        #expect(both.scene == scene)
    }

    // MARK: - ActiveWindow.visibleWindows

    @Test func visibleWindowsFiltersLayersSizeChromeAndCapsCount() {
        let list = [
            cand(1, CGRect(x: 0, y: 0, width: 1920, height: 30), layer: 24),       // menu bar: out
            cand(2, CGRect(x: 100, y: 100, width: 300, height: 200), alpha: 0),    // invisible: out
            cand(3, CGRect(x: 100, y: 100, width: 30, height: 30)),                // tiny: out
            cand(4, CGRect(x: 2000, y: 100, width: 300, height: 200)),             // off-captured: out
            cand(5, CGRect(x: 100, y: 100, width: 300, height: 200), pid: 99),     // own chrome: out
            cand(6, CGRect(x: 100, y: 100, width: 300, height: 200), pid: 99),     // own content: in
            cand(7, CGRect(x: 200, y: 100, width: 400, height: 300), layer: 8),    // modal panel: in
            cand(8, CGRect(x: 300, y: 100, width: 400, height: 300), layer: 0),    // ordinary: in
        ]
        let visible = ActiveWindow.visibleWindows(list, captured: screen, ownPID: 99,
                                                  contentIDs: [6])
        #expect(visible.map(\.id) == [6, 7, 8])

        // Cap at maxTrackedWindows (24)
        let many = (1...40).map { cand($0, CGRect(x: 10, y: 10, width: 200, height: 200)) }
        #expect(ActiveWindow.visibleWindows(many, captured: screen, ownPID: 99, contentIDs: []).count
                == ActiveWindow.maxTrackedWindows)
    }

    // MARK: - WindowSceneLog

    @Test func sceneLogDiffsAppearMoveDeadbandCompactOrderAndDisappear() {
        var log = WindowSceneLog()
        let a = cand(1, CGRect(x: 100, y: 100, width: 500, height: 400))
        let b = cand(2, CGRect(x: 700, y: 100, width: 500, height: 400))

        log.note(hostTime: 10.0, windows: [a, b])
        // Sub-deadband jitter (< 2 pt) emits nothing.
        var aJitter = a
        aJitter.frame.origin.x += 1.5
        log.note(hostTime: 10.25, windows: [aJitter, b])
        #expect(log.entries.count == 2)

        // Real move (>= 2 pt).
        var aMoved = a
        aMoved.frame.origin.x += 20
        log.note(hostTime: 11.0, windows: [aMoved, b])

        // Reorder without moving emits ONE compact order line.
        log.note(hostTime: 12.0, windows: [b, aMoved])

        // Disappear emits disappear only (remaining order matches).
        log.note(hostTime: 13.0, windows: [b])

        let events = log.events(anchorHostTime: 10.0)
        #expect(events == [
            .appear(t: 0.0, wid: 1, z: 0, x: 100, y: 100, w: 500, h: 400),
            .appear(t: 0.0, wid: 2, z: 1, x: 700, y: 100, w: 500, h: 400),
            .move(t: 1.0, wid: 1, x: 120, y: 100, w: 500, h: 400),
            .order(t: 2.0, order: [2, 1]),
            .disappear(t: 3.0, wid: 1),
        ])
    }

    // MARK: - WindowHints.sceneSpans

    @Test func sceneSpansDoNotSplitOnZOrderChangesAndRespectLayerAndStability() {
        let events: [SceneWindowEvent] = [
            .appear(t: 0.1, wid: 1, z: 0, x: 100, y: 100, w: 600, h: 400),
            .appear(t: 0.1, wid: 2, z: 1, x: 800, y: 100, w: 600, h: 400),
            // Modal sheet (layer 8) lasting 0.7 s: excluded by default (layer 0, 1.0 s),
            // included when queried with layers 0...8, minStable 0.6.
            .appear(t: 2.0, wid: 3, z: 0, x: 400, y: 200, w: 400, h: 250, layer: 8),
            .disappear(t: 2.7, wid: 3),
            // Rapid z-order flips every 0.3 s must NOT fragment window 1 or 2.
            .order(t: 0.4, order: [2, 1]),
            .order(t: 0.7, order: [1, 2]),
            .order(t: 1.0, order: [2, 1]),
        ]

        let ordinary = WindowHints.sceneSpans(events: events, display: display,
                                              sourceSize: hd, duration: 5.0)
        #expect(ordinary.map(\.id) == [2, 1] || ordinary.map(\.id) == [1, 2])
        #expect(ordinary.count == 2)
        // Both windows stay unbroken from 0 (snapped via leadIn) to 5.0.
        for s in ordinary {
            #expect(s.begin == 0)
            #expect(s.end == 5.0)
        }

        let withPanels = WindowHints.sceneSpans(events: events, display: display,
                                                sourceSize: hd, duration: 5.0,
                                                layers: 0...8, minStable: 0.6)
        let panel = withPanels.first { $0.id == 3 }
        #expect(panel != nil)
        #expect(panel?.layer == 8)
        #expect(panel?.begin == 2.0 && panel?.end == 2.7)
    }

    @Test func sceneSpansSyncZOnAppearDisappearAndIgnorePostDurationEvents() {
        let events: [SceneWindowEvent] = [
            // Pre-anchor negative timestamp must stay monotonic.
            .appear(t: -0.05, wid: 1, z: 0, x: 100, y: 100, w: 600, h: 400),
            // Window 2 opens in front of window 1 (z = 0) without a separate .order line.
            .appear(t: 1.0, wid: 2, z: 0, x: 500, y: 100, w: 600, h: 400),
            // Post-duration reorder after recording stops must not mutate active z.
            .order(t: 5.2, order: [1, 2]),
        ]
        let spans = WindowHints.sceneSpans(events: events, display: display,
                                           sourceSize: hd, duration: 5.0)
        let s1 = spans.first { $0.id == 1 }
        let s2 = spans.first { $0.id == 2 }
        #expect(s1?.z == 1)
        #expect(s2?.z == 0)
        #expect(s1?.begin == 0 && s1?.end == 5.0)
        #expect(s2?.begin == 1.0 && s2?.end == 5.0)
    }

    @Test func autoZoomConfigCollapsedMapsAllHintsConsistently() {
        var cfg = AutoZoomConfig()
        cfg.windows = [WindowSpan(begin: 0, end: 10, rect: CGRect(x: 100, y: 100, width: 500, height: 400), id: 1)]
        cfg.sceneWindows = [
            SceneWindowSpan(id: 1, begin: 0, end: 10, rect: CGRect(x: 100, y: 100, width: 500, height: 400), z: 0),
            SceneWindowSpan(id: 2, begin: 3, end: 5, rect: CGRect(x: 700, y: 100, width: 400, height: 300), z: 1),
        ]
        cfg.reveals = [
            Reveal(t: 4.0, click: CGPoint(x: 200, y: 200), rect: CGRect(x: 200, y: 200, width: 100, height: 100)),
            Reveal(t: 8.0, click: CGPoint(x: 200, y: 200), rect: CGRect(x: 200, y: 200, width: 100, height: 100)),
        ]

        // Cut out [2, 6): duration drops by 4 s; window 2 and reveal at 4.0 vanish;
        // reveal at 8.0 shifts to 4.0; window 1 shrinks to [0, 6).
        let collapsed = cfg.collapsed(cuts: [2.0..<6.0])
        #expect(collapsed.windows.count == 1)
        #expect(collapsed.windows[0].begin == 0 && collapsed.windows[0].end == 6)
        #expect(collapsed.sceneWindows.map(\.id) == [1])
        #expect(collapsed.sceneWindows[0].begin == 0 && collapsed.sceneWindows[0].end == 6)
        #expect(collapsed.reveals.map(\.t) == [4.0])
        #expect(collapsed.discontinuities == [2.0])
    }

    @Test func tenMinuteWorkspaceChurnStaysSmallAndFast() throws {
        var log = WindowSceneLog()
        let base = (1...6).map { i in
            cand(i, CGRect(x: Double(i * 120), y: 100, width: 500, height: 400))
        }
        // Simulate 600 s at 4 Hz (2400 ticks): mostly steady, window focus flips
        // every 10 s, occasional window drag for 2 s every 60 s.
        for tick in 0..<2400 {
            let t = Double(tick) * 0.25
            var list = base
            if (tick / 40) % 2 == 1 { list.swapAt(0, 1) }
            if tick % 240 < 8 {
                list[0].frame.origin.x += Double(tick % 8) * 15
            }
            log.note(hostTime: t, windows: list)
        }
        let data = try WindowsCodec.encodeAll(pointer: [], scene: log.events(anchorHostTime: 0))
        // Well under 100 KB for 10 minutes of realistic activity.
        #expect(data.count < 100_000)
    }

    @Test func visibleWindowsRejectsTinyExternalDisplayOverhangSlivers() {
        let captured = CGRect(x: 0, y: 0, width: 1352, height: 878)
        let overhang = cand(35028, CGRect(x: -344, y: -1119, width: 2048, height: 1121)) // 2 pt visible strip
        let real = cand(49462, CGRect(x: 192, y: 161, width: 893, height: 584))
        let visible = ActiveWindow.visibleWindows([overhang, real], captured: captured,
                                                  ownPID: 999, contentIDs: [])
        #expect(visible.map(\.id) == [49462])
    }
}

import Testing
import Foundation
import CoreGraphics
@testable import CaptureStudio

struct ElementHintsTests {
    private let display = DisplayInfo(displayID: 1, pixelWidth: 1920, pixelHeight: 1080,
                                      pointWidth: 1920, pointHeight: 1080, scaleFactor: 1,
                                      originX: 0, originY: 0)
    private let source = CGSize(width: 1920, height: 1080)

    @Test func parsesClickedControlsCaretTracksAndTypingWithoutKeys() {
        let lines = [
            ElementLine(t: 1.0, k: .click, role: "AXButton", x: 400, y: 300, w: 180, h: 40),
            ElementLine(t: 2.0, k: .focus, role: "AXTextArea", x: 100, y: 100, w: 1200, h: 800),
            ElementLine(t: 2.2, k: .caret, role: "AXTextArea", x: 140, y: 140, w: 1, h: 20),
            ElementLine(t: 2.6, k: .caret, role: "AXTextArea", x: 180, y: 260, w: 1, h: 20),
            ElementLine(t: 3.0, k: .caret, role: "AXTextArea", x: 220, y: 420, w: 1, h: 20),
            ElementLine(t: 3.4, k: .caret, role: "AXTextArea", x: 260, y: 640, w: 1, h: 20),
        ]
        let controls = ElementHints.clickedControls(lines: lines, display: display, sourceSize: source, duration: 10)
        #expect(controls.count == 1)
        #expect(controls[0].rect == CGRect(x: 400, y: 300, width: 180, height: 40))

        let tracks = ElementHints.caretTracks(lines: lines, display: display, sourceSize: source, duration: 10)
        #expect(tracks.count == 1)
        #expect(abs(tracks[0].span.begin - 2.2) < 1e-6)
        #expect(abs(tracks[0].span.end - 3.4) < 1e-6)
        #expect(tracks[0].field == CGRect(x: 100, y: 100, width: 1200, height: 800))

        let typing = ElementHints.typingSpansFromElements(tracks)
        #expect(typing == [TimeSpan(begin: 2.2, end: 3.4)])

        // Inspector suppresses "works from clicks alone" note when caret typing
        // exists, while keeping `.noPermission` Input Monitoring warnings visible.
        #expect(ZoomInspector.keyNote(.off, hasCaretTyping: true) == nil)
        #expect(ZoomInspector.keyNote(.noPermission, hasCaretTyping: true) != nil)
        #expect(ZoomInspector.sources(.off, hasCaretTyping: true) == "clicks and typing")
    }

    @Test func suggesterKeepsLargeFieldTypingAsFollowAndHoldsSmallFieldCentre() {
        let cursor = stride(from: 0.0, through: 10.0, by: 0.25).map {
            CursorSample(t: $0, p: CGPoint(x: 1700, y: 100), cursor: "arrow")
        }
        let activity = ZoomActivity(typing: [TimeSpan(begin: 2.0, end: 5.0)])
        var suggest = AutoZoomSuggestConfig(rampIn: 0.35, rampOut: 0.35)
        suggest.viewSize = source
        suggest.defaultScale = 2.0

        // Large editor (1200x800 > 70% of 960x540 view at 2x) → stays .follow!
        let largeTrack = CaretTrack(
            span: TimeSpan(begin: 2.0, end: 5.0),
            field: CGRect(x: 100, y: 100, width: 1200, height: 800),
            samples: [
                CursorSample(t: 2.0, p: CGPoint(x: 200, y: 200), cursor: "ibeam"),
                CursorSample(t: 3.5, p: CGPoint(x: 300, y: 500), cursor: "ibeam"),
                CursorSample(t: 5.0, p: CGPoint(x: 400, y: 780), cursor: "ibeam"),
            ])
        let largeBlocks = AutoZoomSuggester.suggest(
            activity: activity, cursorSamples: cursor, span: 0...10, sourceSize: source,
            cuts: [], config: suggest, caretTracks: [largeTrack])
        #expect(!largeBlocks.isEmpty)
        #expect(largeBlocks.allSatisfy { ($0.mode ?? .follow) == .follow })

        // Small search box (240x36 < 70% of 960x540 view) → .manual aimed at field centre!
        let smallField = CGRect(x: 600, y: 400, width: 240, height: 36)
        let smallTrack = CaretTrack(
            span: TimeSpan(begin: 2.0, end: 5.0),
            field: smallField,
            samples: [
                CursorSample(t: 2.0, p: CGPoint(x: 620, y: 418), cursor: "ibeam"),
                CursorSample(t: 3.5, p: CGPoint(x: 680, y: 418), cursor: "ibeam"),
                CursorSample(t: 5.0, p: CGPoint(x: 740, y: 418), cursor: "ibeam"),
            ])
        let smallBlocks = AutoZoomSuggester.suggest(
            activity: activity, cursorSamples: cursor, span: 0...10, sourceSize: source,
            cuts: [], config: suggest, caretTracks: [smallTrack])
        let manual = smallBlocks.first { $0.mode == .manual }
        #expect(manual != nil)
        #expect(abs((manual?.focusX ?? 0) - Double(smallField.midX / source.width)) < 1e-4)
        #expect(abs((manual?.focusY ?? 0) - Double(smallField.midY / source.height)) < 1e-4)
    }

    @Test func caretFollowsLineByLineHoldsWithoutWhipBackAndHandsBackOnPointerMove() {
        // Mouse pointer sits parked in top-right corner until t=8.0, then moves.
        var cursor: [CursorSample] = []
        for step in 0...120 {
            let t = Double(step) * 0.1
            let p = t < 8.0 ? CGPoint(x: 1800, y: 80) : CGPoint(x: 1500, y: 120)
            cursor.append(CursorSample(t: t, p: p, cursor: "arrow"))
        }
        // Caret moves down lines in a large editor during t=1..5.
        let caret = CaretTrack(
            span: TimeSpan(begin: 1.0, end: 5.0),
            field: CGRect(x: 100, y: 80, width: 1200, height: 900),
            samples: [
                CursorSample(t: 1.0, p: CGPoint(x: 300, y: 180), cursor: "ibeam"),
                CursorSample(t: 2.5, p: CGPoint(x: 320, y: 500), cursor: "ibeam"),
                CursorSample(t: 4.0, p: CGPoint(x: 340, y: 820), cursor: "ibeam"),
                CursorSample(t: 5.0, p: CGPoint(x: 360, y: 920), cursor: "ibeam"),
            ])
        var cfg = AutoZoomConfig()
        cfg.caretTracks = [caret]

        let blk = ZoomBlock(begin: 0, end: 12, scale: 2.0, show: .pointer)
        let track = AutoZoomTrack.build(blocks: [blk], cursorSamples: cursor,
                                        sourceSize: source, config: cfg)
        let atEarly = AutoZoomTrack.sample(at: 1.5, track: track)
        let atBottom = AutoZoomTrack.sample(at: 4.8, track: track)
        let duringPause = AutoZoomTrack.sample(at: 6.5, track: track)
        let afterPtrMove = AutoZoomTrack.sample(at: 10.0, track: track)

        // Camera pans down with the caret.
        #expect(atBottom.focus.y > atEarly.focus.y + 150)
        // During pause (t=6.5, pointer still idle at 1800,80): holds near bottom caret, NO whip-back!
        #expect(abs(duringPause.focus.y - atBottom.focus.y) < 100)
        #expect(duringPause.focus.x < 700)
        // After pointer moves at t=8.0: camera hands back to pointer on the right.
        #expect(afterPtrMove.focus.x > 1100)

        // Story reports `.caret` phase ("Following the text cursor").
        let story = ZoomBlockSummary.story(of: blk, in: [blk], cursor: cursor,
                                           sourceSize: source, config: cfg)
        #expect(story.phases.contains { $0.kind == .caret })
        let caretPhase = story.phases.first { $0.kind == .caret }!
        #expect(ZoomInspector.phaseLine(caretPhase).contains("Following the text cursor"))
    }

    @Test func clickedControlLeansWithoutVideoAnalysisAndWindowOnlyIgnoresBoth() {
        let cursor = stride(from: 0.0, through: 8.0, by: 0.1).map {
            CursorSample(t: $0, p: CGPoint(x: 600, y: 540), cursor: "arrow")
        }
        // Wide AXButton extending rightward from the click at x=600.
        let button = ClickedControl(t: 2.0, rect: CGRect(x: 580, y: 520, width: 620, height: 44),
                                    role: "AXButton")
        var cfgWith = AutoZoomConfig()
        cfgWith.clickedControls = [button] // Note: cfgWith.reveals is EMPTY!

        let blk = ZoomBlock(begin: 0, end: 8, scale: 2.0, show: .pointer)
        let trackBase = AutoZoomTrack.build(blocks: [blk], cursorSamples: cursor,
                                            sourceSize: source, config: AutoZoomConfig())
        let trackCtrl = AutoZoomTrack.build(blocks: [blk], cursorSamples: cursor,
                                            sourceSize: source, config: cfgWith)
        // At t=2.0 with reveals.isEmpty, the camera leans right toward the wide button.
        let baseFocus = AutoZoomTrack.sample(at: 2.0, track: trackBase).focus
        let ctrlFocus = AutoZoomTrack.sample(at: 2.0, track: trackCtrl).focus
        #expect(ctrlFocus.x > baseFocus.x + 80)

        // Clicking a small popup button must NOT suppress leaning toward the
        // frame-diff menu reveal opened at the same click timestamp.
        var cfgCombo = AutoZoomConfig()
        cfgCombo.clickedControls = [
            ClickedControl(t: 2.0, rect: CGRect(x: 590, y: 525, width: 60, height: 30), role: "AXPopUpButton")
        ]
        cfgCombo.reveals = [
            Reveal(t: 2.0, click: CGPoint(x: 600, y: 540), rect: CGRect(x: 600, y: 550, width: 320, height: 320))
        ]
        let trackCombo = AutoZoomTrack.build(blocks: [blk], cursorSamples: cursor,
                                             sourceSize: source, config: cfgCombo)
        let comboFocus = AutoZoomTrack.sample(at: 2.0, track: trackCombo).focus
        #expect(comboFocus.y > baseFocus.y + 40)

        // "The window" (.window) ignores clicked controls AND caret tracks.
        let win = CGRect(x: 100, y: 100, width: 700, height: 600)
        var winCfg = AutoZoomConfig()
        winCfg.windows = [WindowSpan(begin: 0, end: 8, rect: win, id: 1)]
        var winCfgElem = winCfg
        winCfgElem.clickedControls = [button]
        winCfgElem.caretTracks = [CaretTrack(
            span: TimeSpan(begin: 1, end: 6),
            field: CGRect(x: 100, y: 100, width: 1500, height: 900),
            samples: [
                CursorSample(t: 1, p: CGPoint(x: 1400, y: 800), cursor: "ibeam"),
                CursorSample(t: 3, p: CGPoint(x: 1450, y: 850), cursor: "ibeam"),
                CursorSample(t: 6, p: CGPoint(x: 1500, y: 900), cursor: "ibeam"),
            ])]
        let winBlk = ZoomBlock(begin: 0, end: 8,
                               auto: ZoomAutoScale(min: 1.0, max: 3.0),
                               show: .window)
        let tWinBase = AutoZoomTrack.build(blocks: [winBlk], cursorSamples: cursor,
                                           sourceSize: source, config: winCfg)
        let tWinElem = AutoZoomTrack.build(blocks: [winBlk], cursorSamples: cursor,
                                           sourceSize: source, config: winCfgElem)
        #expect(tWinBase == tWinElem)
    }

    @Test func emptyElementsIdenticalAndCutsCollapseCleanly() {
        var cfg = AutoZoomConfig()
        cfg.clickedControls = [
            ClickedControl(t: 3.0, rect: CGRect(x: 100, y: 100, width: 80, height: 30), role: "AXButton"),
            ClickedControl(t: 7.0, rect: CGRect(x: 200, y: 200, width: 80, height: 30), role: "AXButton"),
        ]
        cfg.caretTracks = [CaretTrack(
            span: TimeSpan(begin: 1.0, end: 9.0),
            field: CGRect(x: 0, y: 0, width: 1200, height: 900),
            samples: [
                CursorSample(t: 1.0, p: CGPoint(x: 100, y: 100), cursor: "ibeam"),
                CursorSample(t: 1.8, p: CGPoint(x: 120, y: 200), cursor: "ibeam"),
                CursorSample(t: 6.5, p: CGPoint(x: 140, y: 400), cursor: "ibeam"),
                CursorSample(t: 9.0, p: CGPoint(x: 160, y: 600), cursor: "ibeam"),
            ])]
        let collapsed = cfg.collapsed(cuts: [2.0..<6.0])
        #expect(collapsed.clickedControls.count == 1)
        #expect(abs(collapsed.clickedControls[0].t - 3.0) < 1e-6)
        // Split across cut 2..<6 into two tracks: [1.0, 1.8] and [2.5, 5.0].
        #expect(collapsed.caretTracks.count == 2)
        #expect(abs(collapsed.caretTracks[0].span.end - 1.8) < 1e-6)
        #expect(abs(collapsed.caretTracks[1].span.begin - 2.5) < 1e-6)
    }

    @Test func windowDragWithFocusedFieldDoesNotCreateFalseCaretTrack() {
        // Real-world Retina 2x geometry matching 11.27.05: AXTextArea + caret
        // logged with dy = -8 px above focus.minY. Dragging the window shifts
        // focus and caret together (zero relative motion) -> must NOT produce
        // a typing CaretTrack; actual typing inside the same field DOES.
        let display = DisplayInfo(displayID: 1, pixelWidth: 2704, pixelHeight: 1756,
                                  pointWidth: 1352, pointHeight: 878, scaleFactor: 2,
                                  originX: 0, originY: 0)
        let source = CGSize(width: 2704, height: 1756)
        let lines: [ElementLine] = [
            // Real typing at t=3.6..4.8 (focus stays at x=612, y=616; caret moves right)
            ElementLine(t: 3.6, k: .focus, role: "AXTextArea", x: 612, y: 616, w: 239, h: 28),
            ElementLine(t: 3.6, k: .caret, role: "AXTextArea", x: 620.6, y: 603, w: 1, h: 18),
            ElementLine(t: 3.8, k: .caret, role: "AXTextArea", x: 628.9, y: 603, w: 1, h: 18),
            ElementLine(t: 4.4, k: .caret, role: "AXTextArea", x: 636.0, y: 603, w: 1, h: 18),
            ElementLine(t: 4.8, k: .caret, role: "AXTextArea", x: 644.7, y: 603, w: 1, h: 18),
            // Window drag at t=15.6..16.6 (focus & caret shift together by exact same dx/dy)
            ElementLine(t: 15.6, k: .focus, role: "AXTextArea", x: 587, y: 624, w: 239, h: 28),
            ElementLine(t: 15.6, k: .caret, role: "AXTextArea", x: 619.7, y: 611, w: 1, h: 18),
            ElementLine(t: 15.8, k: .focus, role: "AXTextArea", x: 638, y: 653, w: 239, h: 28),
            ElementLine(t: 15.8, k: .caret, role: "AXTextArea", x: 670.7, y: 640, w: 1, h: 18),
            ElementLine(t: 16.0, k: .focus, role: "AXTextArea", x: 697, y: 675, w: 239, h: 28),
            ElementLine(t: 16.0, k: .caret, role: "AXTextArea", x: 729.7, y: 662, w: 1, h: 18),
            ElementLine(t: 16.2, k: .focus, role: "AXTextArea", x: 729, y: 671, w: 239, h: 28),
            ElementLine(t: 16.2, k: .caret, role: "AXTextArea", x: 761.7, y: 658, w: 1, h: 18),
        ]

        let tracks = ElementHints.caretTracks(lines: lines, display: display,
                                              sourceSize: source, duration: 20)
        // Only the real typing track [3.6, 4.8] survives, and it pairs with its Retina AXTextArea!
        #expect(tracks.count == 1)
        #expect(abs(tracks[0].span.begin - 3.6) < 1e-6)
        #expect(abs(tracks[0].span.end - 4.8) < 1e-6)
        #expect(tracks[0].field != nil)
        #expect(abs((tracks[0].field?.width ?? 0) - 478) < 1)
    }

    @Test func clickedControlsDropsLegacyAXWindowLines() {
        let display = DisplayInfo(displayID: 1, pixelWidth: 2704, pixelHeight: 1756,
                                  pointWidth: 1352, pointHeight: 878, scaleFactor: 2,
                                  originX: 0, originY: 0)
        let source = CGSize(width: 2704, height: 1756)
        let lines = [
            ElementLine(t: 1.5, k: .click, role: "AXWindow", x: 188, y: 78, w: 763, h: 584),
            ElementLine(t: 2.3, k: .click, role: "AXButton", x: 352, y: 137, w: 48, h: 24),
        ]
        let controls = ElementHints.clickedControls(lines: lines, display: display,
                                                    sourceSize: source, duration: 10)
        #expect(controls.count == 1)
        #expect(controls[0].role == "AXButton")
    }

    @Test func fieldSwitchesDoNotSynthesizeFalseTypingAndPreserveNewFieldStart() {
        let display = DisplayInfo(displayID: 1, pixelWidth: 2704, pixelHeight: 1756,
                                  pointWidth: 1352, pointHeight: 878, scaleFactor: 2,
                                  originX: 0, originY: 0)
        let source = CGSize(width: 2704, height: 1756)

        // 1. Clicking 3 different fields within 1.5 s without typing -> 0 tracks.
        let clickFields: [ElementLine] = [
            ElementLine(t: 1.0, k: .focus, role: "AXTextField", x: 100, y: 100, w: 200, h: 28),
            ElementLine(t: 1.0, k: .caret, role: "AXTextField", x: 105, y: 104, w: 1, h: 18),
            ElementLine(t: 1.4, k: .focus, role: "AXTextField", x: 100, y: 200, w: 200, h: 28),
            ElementLine(t: 1.4, k: .caret, role: "AXTextField", x: 140, y: 204, w: 1, h: 18),
            ElementLine(t: 1.8, k: .focus, role: "AXTextField", x: 100, y: 300, w: 200, h: 28),
            ElementLine(t: 1.8, k: .caret, role: "AXTextField", x: 180, y: 304, w: 1, h: 18),
        ]
        #expect(ElementHints.caretTracks(lines: clickFields, display: display,
                                         sourceSize: source, duration: 10).isEmpty)

        // 2. Switching from Field A to empty Field B at identical relative offset
        //    then typing preserves Field B's initial sample at t=2.0.
        let switchAndType: [ElementLine] = [
            ElementLine(t: 1.0, k: .focus, role: "AXTextField", x: 100, y: 100, w: 200, h: 28),
            ElementLine(t: 1.0, k: .caret, role: "AXTextField", x: 102, y: 104, w: 1, h: 18),
            ElementLine(t: 2.0, k: .focus, role: "AXTextField", x: 100, y: 200, w: 200, h: 28),
            ElementLine(t: 2.0, k: .caret, role: "AXTextField", x: 102, y: 204, w: 1, h: 18),
            ElementLine(t: 2.2, k: .caret, role: "AXTextField", x: 120, y: 204, w: 1, h: 18),
            ElementLine(t: 2.4, k: .caret, role: "AXTextField", x: 140, y: 204, w: 1, h: 18),
        ]
        let tracks = ElementHints.caretTracks(lines: switchAndType, display: display,
                                              sourceSize: source, duration: 10)
        #expect(tracks.count == 1)
        #expect(abs(tracks[0].span.begin - 2.0) < 1e-6)
        #expect(abs(tracks[0].span.end - 2.4) < 1e-6)
    }
}

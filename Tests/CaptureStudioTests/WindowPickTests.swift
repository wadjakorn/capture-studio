import Testing
import Foundation
import CoreGraphics
@testable import CaptureStudio

/// Part 2: picking a window explicitly (`ZoomBlock.windowID`) — scaler honours
/// windows even when the pointer never rested on them, falls back when absent,
/// canvas hit-testing & coordinate mapping, and block-operation semantics.
@Suite struct WindowPickTests {
    private let hd = CGSize(width: 1920, height: 1080)
    private let winLeft = CGRect(x: 80, y: 120, width: 640, height: 480)
    private let winRight = CGRect(x: 1120, y: 160, width: 680, height: 520)

    private func cursorAt(_ p: CGPoint, end: Double = 10) -> [CursorSample] {
        (0...Int(end * 60)).map { CursorSample(t: Double($0) / 60, p: p, cursor: "arrow") }
    }

    @Test func windowIDRoundTripsAndRejectsZeroOrNegative() throws {
        let b = ZoomBlock(begin: 1, end: 5, show: .window, windowID: 42)
        let back = try JSONDecoder().decode(ZoomBlock.self, from: JSONEncoder().encode(b))
        #expect(back.windowID == 42)

        #expect(ZoomBlock(begin: 0, end: 1, windowID: 0).windowID == nil)
        #expect(ZoomBlock(begin: 0, end: 1, windowID: -5).windowID == nil)

        let rawZero = Data(#"{"id":"\#(UUID().uuidString)","begin":0,"end":1,"windowID":0}"#.utf8)
        #expect(try JSONDecoder().decode(ZoomBlock.self, from: rawZero).windowID == nil)
    }

    @Test func pickedWindowPointerNeverTouchedStillHoldsCameraOnPickedWindow() {
        // Pointer stays over winRight (id 2) the ENTIRE time, while user picks
        // winLeft (id 1) from sceneWindows.
        let cursor = cursorAt(CGPoint(x: winRight.midX, y: winRight.midY))
        var cfg = AutoZoomConfig()
        cfg.windows = [WindowSpan(begin: 0, end: 10, rect: winRight, id: 2)]
        cfg.sceneWindows = [
            SceneWindowSpan(id: 1, begin: 0, end: 10, rect: winLeft, z: 1),
            SceneWindowSpan(id: 2, begin: 0, end: 10, rect: winRight, z: 0),
        ]
        let block = ZoomBlock(begin: 1, end: 9, auto: ZoomAutoScale(min: 1.5, max: 3.0),
                              show: .window, windowID: 1)

        let x = ZoomAutoScaler.expand(blocks: [block], cursor: cursor, sourceSize: hd, config: cfg)
        #expect(x.homeWindowID[block.id] == 1)
        #expect(x.pickedWindowMissing.isEmpty)
        // B1 regression: pointerHolds MUST include winLeft so ZoomShotPlanner does
        // not drop the window bound when the pointer is over winRight.
        #expect(!x.pointerHolds.isEmpty)
        #expect(x.pointerHolds.allSatisfy { $0.id == 1 && $0.rect == winLeft })

        // End-to-end AutoZoomTrack: rendered focus stays inside winLeft, NOT winRight!
        let track = AutoZoomTrack.build(blocks: [block], cursorSamples: cursor,
                                        sourceSize: hd, config: cfg)
        let mid = AutoZoomTrack.sample(at: 5.0, track: track)
        #expect(winLeft.contains(mid.focus), "expected focus inside winLeft, got \(mid.focus)")
    }

    @Test func pickedWindowWithBothShowZoomsOutToUnionOfPickedAndPointer() {
        // winLeft (100..500) + pointer at (900, 360) → union fits at ~2.0× (inside 1.0–3.0).
        let smallLeft = CGRect(x: 100, y: 200, width: 400, height: 300)
        let ptr = CGPoint(x: 900, y: 360)
        let cursor = cursorAt(ptr)
        var cfg = AutoZoomConfig()
        cfg.windows = [WindowSpan(begin: 0, end: 10, rect: winRight, id: 2)]
        cfg.sceneWindows = [
            SceneWindowSpan(id: 1, begin: 0, end: 10, rect: smallLeft, z: 1),
            SceneWindowSpan(id: 2, begin: 0, end: 10, rect: winRight, z: 0),
        ]
        let block = ZoomBlock(begin: 1, end: 9, auto: ZoomAutoScale(min: 1.0, max: 3.0),
                              show: .both, windowID: 1)
        let x = ZoomAutoScaler.expand(blocks: [block], cursor: cursor, sourceSize: hd, config: cfg)
        #expect(x.homeWindowID[block.id] == 1)
        #expect(x.phases.contains { $0.kind == .both })
        // Union width = 800, fit in 1920 with margin ≈ 2.05× (much wider than smallLeft alone ≈ 3.0×).
        let bothPhase = x.phases.first { $0.kind == .both }!
        #expect(bothPhase.scale <= 2.2)
    }

    @Test func dormantWindowIDDoesNotAffectAutoOrPointerAndAdjacentWindowStillHolds() {
        // Side-by-side windows only 80 px apart: clicking into adjacent window 2
        // must still emit pointerHolds for picked window 1 (P1 #3 regression).
        let leftAdj = CGRect(x: 100, y: 200, width: 500, height: 400)
        let rightAdj = CGRect(x: 620, y: 200, width: 500, height: 400)
        let cursor = cursorAt(CGPoint(x: 680, y: 400)) // 80 px past leftAdj.maxX
        var cfg = AutoZoomConfig()
        cfg.windows = [WindowSpan(begin: 0, end: 10, rect: rightAdj, id: 2)]
        cfg.sceneWindows = [
            SceneWindowSpan(id: 1, begin: 0, end: 10, rect: leftAdj, z: 1),
            SceneWindowSpan(id: 2, begin: 0, end: 10, rect: rightAdj, z: 0),
        ]
        let winBlock = ZoomBlock(begin: 1, end: 9, auto: ZoomAutoScale(min: 1.5, max: 3.0),
                                 show: .window, windowID: 1)
        let xw = ZoomAutoScaler.expand(blocks: [winBlock], cursor: cursor, sourceSize: hd, config: cfg)
        #expect(!xw.pointerHolds.isEmpty && xw.pointerHolds.allSatisfy { $0.id == 1 })

        // Dormant windowID on `.pointer` / `.auto` must NOT force picking window 1 (P1 #2 regression).
        let autoBlock = ZoomBlock(begin: 1, end: 9, auto: ZoomAutoScale(min: 1.5, max: 3.0),
                                  show: .auto, windowID: 1)
        let xa = ZoomAutoScaler.expand(blocks: [autoBlock], cursor: cursor, sourceSize: hd, config: cfg)
        #expect(xa.homeWindowID[autoBlock.id] == 2)
        #expect(xa.pickedWindowMissing.isEmpty)
    }

    @Test func missingPickedWindowFallsBackAndFlagsPerBlockOnly() {
        let cursor = cursorAt(CGPoint(x: winRight.midX, y: winRight.midY))
        var cfg = AutoZoomConfig()
        cfg.windows = [WindowSpan(begin: 0, end: 10, rect: winRight, id: 2)]
        cfg.sceneWindows = [SceneWindowSpan(id: 2, begin: 0, end: 10, rect: winRight, z: 0)]
        let missing = ZoomBlock(begin: 1, end: 4, auto: ZoomAutoScale(), show: .window, windowID: 99)
        let valid = ZoomBlock(begin: 5, end: 9, auto: ZoomAutoScale(), show: .window, windowID: 2)

        let x = ZoomAutoScaler.expand(blocks: [missing, valid], cursor: cursor,
                                      sourceSize: hd, config: cfg)
        #expect(x.pickedWindowMissing == [missing.id])
        #expect(x.homeWindowID[missing.id] == 2)   // fell back to automatic
        #expect(x.homeWindowID[valid.id] == 2)

        let story = ZoomBlockSummary.story(of: missing, in: [missing, valid],
                                           cursor: cursor, sourceSize: hd, config: cfg)
        #expect(story.pickedWindowMissing)
        #expect(story.homeWindowID == 2)
    }

    @Test func splitApplyToAllAndRedoHandleWindowIDProperly() {
        let b1 = ZoomBlock(begin: 1, end: 6, show: .window, windowID: 7)
        let b2 = ZoomBlock(begin: 7, end: 10, show: .window, windowID: 9)

        // Split carries windowID to both halves.
        let split = ZoomTimeline.split([b1], atTime: 3.5)
        #expect(split.blocks.count == 2)
        #expect(split.blocks[0].windowID == 7 && split.blocks[1].windowID == 7)

        // Apply-to-all does NOT overwrite another block's windowID.
        let applied = ZoomTimeline.applyingFollowSettings(of: b1.id, toAll: [b1, b2])
        #expect(applied[0].windowID == 7 && applied[1].windowID == 9)

        // Single-block Redo (AutoZoomSuggester.merge) preserves windowID.
        let generated = [ZoomBlock(begin: 1, end: 6, auto: ZoomAutoScale(), show: .auto)]
        let merged = AutoZoomSuggester.merge(existing: [b1], generated: generated,
                                             scope: .block(b1.id))
        #expect(merged.first?.windowID == 7)

        // Touching blocks with different windowIDs are NOT grouped as one.
        let left = ZoomBlock(begin: 1, end: 5, auto: ZoomAutoScale(), show: .window, windowID: 1)
        let right = ZoomBlock(begin: 5, end: 9, auto: ZoomAutoScale(), show: .window, windowID: 2)
        var cfg = AutoZoomConfig()
        cfg.sceneWindows = [
            SceneWindowSpan(id: 1, begin: 0, end: 10, rect: winLeft, z: 0),
            SceneWindowSpan(id: 2, begin: 0, end: 10, rect: winRight, z: 1),
        ]
        let x = ZoomAutoScaler.expand(blocks: [left, right],
                                      cursor: cursorAt(CGPoint(x: 960, y: 540)),
                                      sourceSize: hd, config: cfg)
        #expect(x.homeWindowID[left.id] == 1)
        #expect(x.homeWindowID[right.id] == 2)
    }

    @Test func hitTestPrefersCurrentFrontmostWindowBeforeDimmedWindows() {
        let shared = CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
        let windows = [
            PickableWindow(id: 10, rect: shared, z: 0, atPlayhead: false), // dimmed
            PickableWindow(id: 20, rect: shared, z: 2, atPlayhead: true),  // behind
            PickableWindow(id: 30, rect: shared, z: 1, atPlayhead: true),  // frontmost current
            PickableWindow(id: 40, rect: CGRect(x: 0.8, y: 0.8, width: 0.15, height: 0.15),
                           z: 0, atPlayhead: false),
        ]
        #expect(WindowPickerHitTest.pick(at: CGPoint(x: 0.4, y: 0.4), windows: windows) == 30)
        #expect(WindowPickerHitTest.pick(at: CGPoint(x: 0.85, y: 0.85), windows: windows) == 40)
        #expect(WindowPickerHitTest.pick(at: CGPoint(x: 0.05, y: 0.05), windows: windows) == nil)
    }

    @Test func sourceRectToCanvasHandlesOriginalCoverCropAndFitLayouts() {
        let src = CGRect(x: 480, y: 270, width: 960, height: 540)
        // Original 16:9
        let orig = CompositorLayout(canvas: hd, sourceSize: hd, screenTrackID: 1)
        #expect(StudioCompositor.sourceRectToCanvas(src, layout: orig) == src)

        // 9:16 cover crop (centre 607.5×1080 of 1920×1080 mapped to 1080×1920)
        var cover = CompositorLayout(canvas: CGSize(width: 1080, height: 1920),
                                     sourceSize: hd, screenTrackID: 1)
        cover.screenCrop = CGRect(x: 656.25, y: 0, width: 607.5, height: 1080)
        let mappedCover = StudioCompositor.sourceRectToCanvas(src, layout: cover)
        let s = CGFloat(1080.0 / 607.5)
        #expect(abs(mappedCover.minX - (480 - 656.25) * s) < 1e-3)
        #expect(abs(mappedCover.width - 960 * s) < 1e-3)

        // 9:16 fit (letterbox)
        var fit = CompositorLayout(canvas: CGSize(width: 1080, height: 1920),
                                   sourceSize: hd, screenTrackID: 1)
        fit.screenFit = CGRect(x: 0, y: 656.25, width: 1080, height: 607.5)
        let mappedFit = StudioCompositor.sourceRectToCanvas(src, layout: fit)
        #expect(abs(mappedFit.minX - 270) < 1e-3)
        #expect(abs(mappedFit.minY - (656.25 + 270 * (1080.0 / 1920.0))) < 1e-3)
    }

    @Test func multiWindowFocusFramesUnionOfAllPickedWindows() throws {
        // Multi-window Codable round-trip + dedup + legacy compatibility.
        let multi = ZoomBlock(begin: 1, end: 8,
                              auto: ZoomAutoScale(min: 0.5, max: 3.0),
                              show: .window, windowIDs: [1, 2, 1, 0, -3])
        #expect(multi.effectiveWindowIDs == [1, 2])
        let data = try JSONEncoder().encode(multi)
        let decoded = try JSONDecoder().decode(ZoomBlock.self, from: data)
        #expect(decoded.effectiveWindowIDs == [1, 2])

        // Legacy single windowID JSON decodes into effectiveWindowIDs = [42].
        let legacyJSON = Data(#"{"id":"\#(UUID().uuidString)","begin":0,"end":5,"windowID":42}"#.utf8)
        let legacyDecoded = try JSONDecoder().decode(ZoomBlock.self, from: legacyJSON)
        #expect(legacyDecoded.effectiveWindowIDs == [42])
        #expect(legacyDecoded.windowID == 42)

        // Two side-by-side windows picked together → frames their union!
        var cfg = AutoZoomConfig()
        cfg.windows = [WindowSpan(begin: 0, end: 10, rect: winRight, id: 2)]
        cfg.sceneWindows = [
            SceneWindowSpan(id: 1, begin: 0, end: 10, rect: winLeft, z: 0),
            SceneWindowSpan(id: 2, begin: 0, end: 10, rect: winRight, z: 1),
        ]
        let single = ZoomBlock(begin: 1, end: 8, auto: ZoomAutoScale(min: 0.5, max: 3.0),
                               show: .window, windowID: 1)
        let expSingle = ZoomAutoScaler.expand(blocks: [single],
                                              cursor: cursorAt(CGPoint(x: 1500, y: 500)),
                                              sourceSize: hd, config: cfg)
        let expMulti = ZoomAutoScaler.expand(blocks: [multi],
                                             cursor: cursorAt(CGPoint(x: 1500, y: 500)),
                                             sourceSize: hd, config: cfg)
        #expect(expMulti.homeWindowIDs[multi.id] == [1, 2])
        let singleScale = ZoomAutoScaler.scale(at: 4.0, in: expSingle)!
        let multiScale = ZoomAutoScaler.scale(at: 4.0, in: expMulti)!
        // Union of left + right is much wider than left alone → zooms out wider.
        #expect(multiScale < singleScale - 0.3)

        // Rendered viewport at t=4.0 contains BOTH windows!
        let track = AutoZoomTrack.build(blocks: [multi],
                                        cursorSamples: cursorAt(CGPoint(x: 1500, y: 500)),
                                        sourceSize: hd, config: cfg)
        let s = AutoZoomTrack.sample(at: 4.0, track: track)
        let halfW = hd.width / (2 * s.scale), halfH = hd.height / (2 * s.scale)
        let visible = CGRect(x: s.focus.x - halfW, y: s.focus.y - halfH,
                             width: 2 * halfW, height: 2 * halfH)
        #expect(visible.contains(winLeft))
        #expect(visible.contains(winRight))
    }

    @Test func exactWindowsNeverSmearsDragOrDropsLargeWindowAndInterpolates() {
        let display = DisplayInfo(displayID: 1, pixelWidth: 2704, pixelHeight: 1756,
                                  pointWidth: 1352, pointHeight: 878, scaleFactor: 2,
                                  originX: 0, originY: 0)
        let src = CGSize(width: 2560, height: 1662)
        // Reproduces real recording 11.19.30: 91% window at t=20.4, then dragged at t=24.9..25.1.
        let scene: [SceneWindowEvent] = [
            .appear(t: 0.04, wid: 1, z: 0, x: 188, y: 78, w: 763, h: 584, layer: 0),
            .appear(t: 20.45, wid: 2, z: 0, x: 74, y: 31, w: 1278, h: 847, layer: 0), // 91.2% coverage!
            .move(t: 24.90, wid: 2, x: 455, y: 329, w: 796, h: 523, layer: 0),
            .move(t: 25.10, wid: 2, x: 385, y: 297, w: 796, h: 523, layer: 0),
        ]
        // At t=21.0, large 91.2% window MUST still be present (not dropped by 85% cap).
        let at21 = WindowHints.exactWindows(at: 21.0, sceneEvents: scene,
                                            display: display, sourceSize: src, duration: 30)
        let w2At21 = at21.first { $0.id == 2 }
        #expect(w2At21 != nil)
        #expect(abs((w2At21?.rect.width ?? 0) - 1278.0 / 1352.0 * 2560.0) < 2.0)

        // At t=25.0 (midway between 24.90 and 25.10), window 2 is linearly interpolated
        // to exact midpoint x=420, y=313 (NOT unioned into a giant drag blob!).
        let at25 = WindowHints.exactWindows(at: 25.0, sceneEvents: scene,
                                            display: display, sourceSize: src, duration: 30)
        let w2At25 = at25.first { $0.id == 2 }!
        let expectedX = 420.0 / 1352.0 * 2560.0
        let expectedY = 313.0 / 878.0 * 1662.0
        let expectedW = 796.0 / 1352.0 * 2560.0
        #expect(abs(w2At25.rect.minX - expectedX) < 2.0)
        #expect(abs(w2At25.rect.minY - expectedY) < 2.0)
        #expect(abs(w2At25.rect.width - expectedW) < 2.0)
    }

    @Test func followToManualTypingSeamSynchronizesScaleAndPanInLockstep() {
        // Reproduces follow (1.25x, left) -> manual typing (2.0x, right) -> follow (1.25x, left).
        let cursor = cursorAt(CGPoint(x: 450, y: 400))
        let b1 = ZoomBlock(begin: 0, end: 4.0, scale: 1.25, mode: .follow, show: .pointer)
        let b2 = ZoomBlock(begin: 4.0, end: 7.0, scale: 2.0, mode: .manual,
                           focusX: 0.72, focusY: 0.62)
        let b3 = ZoomBlock(begin: 7.0, end: 11.0, scale: 1.25, mode: .follow, show: .pointer)
        let track = AutoZoomTrack.build(blocks: [b1, b2, b3], cursorSamples: cursor,
                                        sourceSize: hd, config: AutoZoomConfig())

        // Before seam (t = 3.90): neither scale nor pan has prematurely jumped!
        let before = AutoZoomTrack.sample(at: 3.90, track: track)
        #expect(abs(before.scale - 1.25) < 1e-3)

        // Throughout the entering transition: projective focus progress matches
        // normalized 1/scale progress so all four visible viewport edges move
        // strictly monotonically in lockstep (no "zoom first, then pan" lag and
        // no edge eat-back).
        let full = CGRect(origin: .zero, size: hd)
        func visEdges(_ t: Double) -> (l: Double, r: Double, t: Double, b: Double) {
            let s = AutoZoomTrack.sample(at: t, track: track)
            let tgt = StudioCompositor.recenterTarget(
                focus: s.focus, weight: s.weight, scale: s.scale,
                content: full, region: full, clamp: !s.overflow)
            return (Double(s.focus.x + (0 - tgt.x) / s.scale),
                    Double(s.focus.x + (hd.width - tgt.x) / s.scale),
                    Double(s.focus.y + (0 - tgt.y) / s.scale),
                    Double(s.focus.y + (hd.height - tgt.y) / s.scale))
        }
        let start = AutoZoomTrack.sample(at: 4.0, track: track)
        let settled = AutoZoomTrack.sample(at: 5.5, track: track)
        #expect(abs(settled.scale - 2.0) < 1e-3)
        let totalDx = Double(settled.focus.x - start.focus.x)
        #expect(abs(totalDx) > 200)
        let invStart = 1.0 / Double(start.scale), invEnd = 1.0 / Double(settled.scale)
        for dt in [0.10, 0.20, 0.30, 0.40] {
            let mid = AutoZoomTrack.sample(at: 4.0 + dt, track: track)
            let pPan = Double(mid.focus.x - start.focus.x) / totalDx
            let pInvScale = (1.0 / Double(mid.scale) - invStart) / (invEnd - invStart)
            #expect(abs(pPan - pInvScale) < 0.01)
        }
        // Check strict monotonicity of all four viewport edges across entering & leaving seams.
        let enterStart = visEdges(4.0), enterEnd = visEdges(5.5)
        var prev = enterStart
        for k in 1...90 {
            let cur = visEdges(4.0 + Double(k) / 60.0)
            let tol = 0.5
            if enterEnd.l >= enterStart.l { #expect(cur.l >= prev.l - tol) } else { #expect(cur.l <= prev.l + tol) }
            if enterEnd.r >= enterStart.r { #expect(cur.r >= prev.r - tol) } else { #expect(cur.r <= prev.r + tol) }
            if enterEnd.t >= enterStart.t { #expect(cur.t >= prev.t - tol) } else { #expect(cur.t <= prev.t + tol) }
            if enterEnd.b >= enterStart.b { #expect(cur.b >= prev.b - tol) } else { #expect(cur.b <= prev.b + tol) }
            prev = cur
        }
    }

    @Test func softSeamZoomInFromOneToRightOfCenterHasNoRightEdgeStickOrEatBack() {
        // Reproduces Recording 11.27.05 at 17.900s: a soft seam inside an auto
        // follow block transitions from 1.00x (full screen) to 1.15x framed right
        // of center (visR < sourceWidth). Pan and zoom must run on the same window
        // and curve with projective progress so the right edge glides smoothly
        // inward from the very first frame instead of sticking at the right wall
        // and snapping inward during the tail.
        let src = CGSize(width: 2560, height: 1662)
        let full = CGRect(origin: .zero, size: src)
        let p = CGPoint(x: 1393.6, y: 823.4)
        let cursor = (0...240).map { i in CursorSample(t: Double(i) * 0.05, p: p, cursor: "arrow") }
        let b1 = ZoomBlock(begin: 0, end: 6.0, scale: 1.0, mode: .follow, show: .pointer)
        let b2 = ZoomBlock(begin: 6.0, end: 12.0, scale: 1.15, mode: .follow, show: .pointer)
        var cfg = AutoZoomConfig()
        cfg.softSeams = [6.0]
        cfg.expandedBlockIDs = [b1.id, b2.id]
        let track = AutoZoomTrack.build(blocks: [b1, b2], cursorSamples: cursor,
                                        sourceSize: src, config: cfg)

        func visX(_ t: Double) -> (l: Double, r: Double) {
            let s = AutoZoomTrack.sample(at: t, track: track)
            let tgt = StudioCompositor.recenterTarget(
                focus: s.focus, weight: s.weight, scale: s.scale,
                content: full, region: full, clamp: !s.overflow)
            return (Double(s.focus.x + (0 - tgt.x) / s.scale),
                    Double(s.focus.x + (src.width - tgt.x) / s.scale))
        }

        let start = visX(5.5), end = visX(6.5)
        #expect(abs(start.l - 0) < 0.5 && abs(start.r - 2560) < 0.5)
        #expect(end.l > 250 && end.r < 2520)

        var prev = start
        for i in 1...60 {
            let t = 5.5 + Double(i) / 60.0
            let cur = visX(t)
            // Monotonic edges: left only increases, right only decreases.
            #expect(cur.l >= prev.l - 0.5)
            #expect(cur.r <= prev.r + 0.5)
            // Left and right edges stay in projective lockstep (never stuck at 2560
            // while left moves halfway across!).
            let pL = (cur.l - start.l) / (end.l - start.l)
            let pR = (cur.r - start.r) / (end.r - start.r)
            #expect(abs(pL - pR) < 0.02)
            prev = cur
        }
    }

    @Test func edgePinnedZoomAndPanNeverEatsInwardMidTransition() {
        // Right-edge pinned manual zoom 1.0x [0..1920] -> 2.0x [960..1920]:
        // linear focus + log scale would pull visR inward by ~41 px mid-transition
        // and slide back out. Projective focus keeps visR pinned at 1920 throughout.
        let full = CGRect(origin: .zero, size: hd)
        let cursor = cursorAt(CGPoint(x: 960, y: 540))
        let b1 = ZoomBlock(begin: 0, end: 4.0, scale: 1.0, mode: .manual, focusX: 0.5, focusY: 0.5)
        let b2 = ZoomBlock(begin: 4.0, end: 8.0, scale: 2.0, mode: .manual, focusX: 0.75, focusY: 0.5)
        let track = AutoZoomTrack.build(blocks: [b1, b2], cursorSamples: cursor,
                                        sourceSize: hd, config: AutoZoomConfig())
        for i in 0...120 {
            let t = 3.0 + Double(i) / 60.0
            let s = AutoZoomTrack.sample(at: t, track: track)
            let tgt = StudioCompositor.recenterTarget(
                focus: s.focus, weight: s.weight, scale: s.scale,
                content: full, region: full, clamp: !s.overflow)
            let visR = Double(s.focus.x + (hd.width - tgt.x) / s.scale)
            #expect(abs(visR - Double(hd.width)) < 1.0)
        }
    }

    @Test func projectiveProgressProperties() {
        #expect(ZoomShotPlanner.projectiveProgress(0, scaleRatio: 2.0) == 0)
        #expect(ZoomShotPlanner.projectiveProgress(1, scaleRatio: 2.0) == 1)
        #expect(abs(ZoomShotPlanner.projectiveProgress(0.37, scaleRatio: 1.0) - 0.37) < 1e-12)
        // Zoom-out is the exact time reversal of zoom-in.
        for u in [0.1, 0.25, 0.5, 0.75, 0.9] {
            let zIn = ZoomShotPlanner.projectiveProgress(u, scaleRatio: 2.0)
            let zOut = ZoomShotPlanner.projectiveProgress(1 - u, scaleRatio: 0.5)
            #expect(abs(zIn + zOut - 1.0) < 1e-12)
        }
    }
}

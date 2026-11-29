import Foundation
import CoreGraphics

/// One resolved auto-zoom state at an instant: magnification (`scale`, ≥1) and
/// the focus point in screen-source pixels (top-left origin) the zoom centers on.
/// `weight` is the normalized zoom progress (0 at a block's edges where scale==1,
/// 1 at the fully-held target scale); the renderer uses it to blend the focus
/// toward the framing-window centre so the cursor ends up centred in the output.
struct ZoomKeyframe: Equatable {
    var t: Double
    var scale: Double
    var focusX: Double
    var focusY: Double
    var weight: Double = 0
    /// The owning block's overflow flag — whether the pan may leave the framing
    /// window and reveal the background. Carried per keyframe so the renderer can
    /// read it without the block list; not interpolated (stepwise per block).
    var overflow: Bool = false
}

/// Tunables for the auto-zoom pre-pass. The defaults come from UserDefaults and
/// the project's own follow settings (see `StudioModel.autoZoomConfig`).
struct AutoZoomConfig {
    var defaultScale: Double = 2.0
    /// How readily the frame moves to follow the cursor, 0…1. Drives the safe
    /// zone, travel speed and flick tolerance via `ZoomShotPlanner.followTuning`:
    /// low = holds longer and glides, high = follows closely. Overridden per block
    /// by `ZoomBlock.sensitivity`.
    var defaultSensitivity: Double = 0.5
    /// Overflow for blocks without their own setting (see `ZoomBlock.overflow`).
    var defaultOverflow: Bool = false
    /// Keyframe sampling step (seconds).
    var step: Double = 1.0 / 60.0
    /// How much source (px) fits in the framing region at scale 1. nil = the full
    /// source. Smaller with a framing window; larger than the content on one axis
    /// in a letterboxed fit (that axis then never pans).
    var viewSize: CGSize? = nil
    /// The part of the source the picture can show (the reframe crop). nil = the
    /// full source. In contained mode the view never leaves it.
    var contentRect: CGRect? = nil
    /// Times on the track's timeline where the picture cuts (collapsed cut
    /// points). The camera cuts with it instead of gliding across footage that
    /// was never adjacent.
    var discontinuities: [Double] = []
    /// What clicks opened (see `ContentHints.reveals`), on the track's timeline.
    /// A follow shot that settles around one leans toward it. Empty = frame by
    /// the pointer alone.
    var reveals: [Reveal] = []
    /// A reveal counts for a shot settling within this long before / after its
    /// click.
    var revealLead = 2.0
    var revealLag = 0.5
    /// The window the pointer is over (see `WindowHints.spans`), on the track's
    /// timeline. A follow shot inside one keeps its frame on that window
    /// (contained blocks only). Empty = no bound.
    var windows: [WindowSpan] = []
    /// All visible ordinary windows on the track's timeline (from 0b's scene
    /// log, falling back to `windows` on legacy clips).
    var sceneWindows: [SceneWindowSpan] = []
    /// New windows / floating panels that appeared during the recording (on the
    /// track's timeline), used when `ZoomAutoScale.fitAppearances` is enabled.
    var appearances: [Appearance] = []
    /// Clicked UI controls from opt-in Accessibility (`elements.jsonl`), on the
    /// track's timeline. Takes priority over frame-diff `reveals` when leaning.
    var clickedControls: [ClickedControl] = []
    /// Contiguous text-caret tracks from opt-in Accessibility (`elements.jsonl`),
    /// on the track's timeline. Substitutes for the mouse pointer in large fields.
    var caretTracks: [CaretTrack] = []
    /// Where the frame stays while the user types (track timeline). The
    /// followed pointer path already sits on these points; kept here so the
    /// editor's summary can name those stretches.
    var typingHolds: [TypingHold] = []
    /// Filled in by `following(blocks:raw:sourceSize:)`: stretches where
    /// `windows` holds the text field's window (the block keeps the frame on
    /// the field), not the one under the pointer.
    var fieldSpans: [TimeSpan] = []
    /// Click timestamps on the track's timeline, used to hand camera control back
    /// from a paused text caret to the pointer when the user clicks.
    var clickTimes: [Double] = []
    /// Filled in by `ZoomAutoScaler` (not for callers): block boundaries where
    /// an auto block changes scale — eased over a ramp instead of the short
    /// blend between two user blocks.
    var softSeams: [Double] = []
    /// Filled in by `ZoomAutoScaler`: spans in which the pointer is treated as
    /// staying inside the rect, so the frame stays on that window.
    var pointerHolds: [WindowSpan] = []
    /// Filled in by `ZoomAutoScaler`: stretches that show the window only — no
    /// leaning toward what a click opened.
    var windowOnly: [TimeSpan] = []
    /// Filled in by `ZoomAutoScaler`: piece IDs produced by expanding an auto
    /// block, so a 1.0× piece of an auto block still recentres cleanly.
    var expandedBlockIDs: Set<UUID> = []
    /// Filled in by `ZoomAutoScaler`: framing rects for acted appearances on
    /// overflow blocks so the shot leans to keep the appeared window on screen.
    var appearanceLeans: [WindowSpan] = []

    /// Returns a copy with all master-timeline hints mapped onto the cut
    /// timeline. Shared by `StudioModel` (preview + export) and
    /// `ZoomBlockSummary.story` so playback, export, and the inspector story
    /// never drift across cuts.
    func collapsed(cuts: [Range<Double>]) -> AutoZoomConfig {
        guard !cuts.isEmpty else { return self }
        var c = self
        c.windows = WindowHints.collapsed(windows, cuts: cuts)
        c.sceneWindows = WindowHints.collapsed(sceneWindows, cuts: cuts)
        c.reveals = reveals.compactMap { r in
            TimelineCut.point(r.t, cuts: cuts).map { var n = r; n.t = $0; return n }
        }
        c.appearances = appearances.compactMap { a in
            guard let t0 = TimelineCut.point(a.t0, cuts: cuts),
                  let span = TimelineCut.span(begin: a.t0, end: a.t1, cuts: cuts) else { return nil }
            var n = a
            n.t0 = t0
            n.t1 = max(t0, span.end)
            return n
        }
        c.clickedControls = ElementHints.collapsed(clickedControls, cuts: cuts)
        c.caretTracks = ElementHints.collapsed(caretTracks, cuts: cuts)
        c.typingHolds = TypingHolds.collapsed(typingHolds, cuts: cuts)
        c.clickTimes = clickTimes.compactMap { TimelineCut.point($0, cuts: cuts) }
        c.discontinuities = AutoZoomTrack.collapsedCutTimes(cuts)
        return c
    }
}

/// Pure pre-pass: turn zoom blocks + cursor samples into a `[ZoomKeyframe]`
/// track, then sample it statelessly per frame. Building once (at composition
/// build) and interpolating at render time keeps the render deterministic under
/// out-of-order frame requests (preview scrubbing). No AVFoundation / AppKit
/// deps so it's unit-testable.
///
/// Follow model (shots): the camera holds a framing while the cursor stays in
/// its safe zone, and makes one eased move to a new framing when the cursor
/// leaves — placed where the cursor lands, and started early because the whole
/// path is known up front. Long hops dip the zoom so the screen never sweeps by
/// too fast. See `ZoomShotPlanner`.
enum AutoZoomTrack {
    static func build(blocks: [ZoomBlock], cursorSamples: [CursorSample],
                      sourceSize: CGSize,
                      config: AutoZoomConfig = AutoZoomConfig()) -> [ZoomKeyframe] {
        guard !blocks.isEmpty else { return [] }
        // The pointer path each block follows (on the text field while typing,
        // where the block says so).
        let followed = config.following(blocks: blocks, raw: cursorSamples, sourceSize: sourceSize)
        let cursorSamples = followed.cursor
        // Auto blocks become touching pieces with one scale each.
        var config = followed.config
        var blocks = blocks
        if blocks.contains(where: { ZoomAutoScaler.expands($0) }) {
            let x = ZoomAutoScaler.expand(blocks: blocks, cursor: cursorSamples,
                                          sourceSize: sourceSize, config: config)
            blocks = x.blocks
            config.windows = x.windows
            config.softSeams = x.softSeams
            config.pointerHolds = x.pointerHolds
            config.windowOnly = x.windowOnly
            config.expandedBlockIDs = x.expandedBlockIDs
            config.appearanceLeans = x.appearanceLeans
        }
        let sorted = blocks.filter { $0.end - $0.begin > 0 }
            .sorted { $0.begin < $1.begin }
        guard !sorted.isEmpty else { return [] }

        // Group touching blocks (prev.end == next.begin) into continuous "runs".
        // The zoom ramps in only at a run's start and out only at its end; inside a
        // run the scale is held (never returns to 1×) and the focus path is
        // continuous across block boundaries — so switching follow↔manual mid-run
        // is seamless. A gap between blocks starts a new run and re-zooms from 1×.
        var runs: [[ZoomBlock]] = []
        for b in sorted {
            if let prev = runs.last?.last, abs(b.begin - prev.end) < 1e-6 {
                runs[runs.count - 1].append(b)
            } else {
                runs.append([b])
            }
        }

        var out: [ZoomKeyframe] = []
        for run in runs {
            appendRun(run, into: &out, cursorSamples: cursorSamples,
                      sourceSize: sourceSize, config: config)
        }
        return out
    }

    /// Per-block framing geometry in source pixels.
    private struct BlockGeometry {
        /// Held magnification.
        var hold: Double
        /// View half-extent at the held scale.
        var half: CGSize
        /// Where the view centre may go (min/max per axis; may be inverted).
        var reach: CGRect
        /// Where cursor samples are clamped before planning.
        var cursorBounds: CGRect
        /// The pan may leave the framing window (never bound to a window).
        var overflow: Bool
        var tuning: FollowTuning
    }

    /// A move plus what its dip is computed from.
    private struct PlannedMove {
        var move: ZoomMove
        var dNorm: Double
        var hold: Double
    }

    /// Emit keyframes for one run of touching blocks. Scale follows a run-wide
    /// envelope (ramp in at the run start, hold, ramp out at the run end) times a
    /// per-instant target blended across internal boundaries, times any zoom dip.
    /// The focus is a sequence of centres (follow shots, manual targets) joined by
    /// eased moves; every change of centre has a move, so the path always ends
    /// exactly on the current centre.
    private static func appendRun(_ run: [ZoomBlock], into out: inout [ZoomKeyframe],
                                  cursorSamples: [CursorSample], sourceSize: CGSize,
                                  config: AutoZoomConfig) {
        guard let first = run.first, let last = run.last else { return }
        let runStart = first.begin, runEnd = last.end
        let runSpan = runEnd - runStart
        guard runSpan > 0 else { return }

        // Run-edge ramps: in from the first block's sensitivity, out from the last's.
        // Scale both down together if they'd overlap so each still completes.
        var rIn = rampFor(first.sensitivity ?? config.defaultSensitivity)
        var rOut = rampFor(last.sensitivity ?? config.defaultSensitivity)
        if rIn + rOut > runSpan {
            let k = runSpan / (rIn + rOut)
            rIn *= k; rOut *= k
        }

        let full = CGRect(origin: .zero, size: sourceSize)
        let content = (config.contentRect ?? full).standardized
        let view = config.viewSize ?? sourceSize
        let contentCentre = CGPoint(x: content.midX, y: content.midY)
        let breaks = config.discontinuities
            .filter { $0 > runStart + 1e-9 && $0 < runEnd - 1e-9 }.sorted()

        func geometry(_ b: ZoomBlock) -> BlockGeometry {
            let hold = max(ZoomBlock.minScale, b.scale ?? config.defaultScale)
            let half = CGSize(width: view.width / (2 * hold), height: view.height / (2 * hold))
            let overflow = b.overflow ?? config.defaultOverflow
            // Contained: the view stays inside the content (mirrors the
            // compositor's cover clamp). Built from explicit min/max so an axis
            // where the view is larger than the content stays inverted and the
            // planner collapses it to the midpoint.
            let reach = overflow ? full
                : CGRect(x: content.minX + half.width, y: content.minY + half.height,
                         width: content.width - 2 * half.width,
                         height: content.height - 2 * half.height)
            return BlockGeometry(hold: hold, half: half, reach: reach,
                                 cursorBounds: overflow ? full : content,
                                 overflow: overflow,
                                 tuning: ZoomShotPlanner.followTuning(
                                    b.sensitivity ?? config.defaultSensitivity))
        }
        func cursor(_ g: BlockGeometry, caretSpans: [ActiveCaretSpan] = []) -> (Double) -> CGPoint {
            { t in
                var p: CGPoint
                if !caretSpans.isEmpty,
                   !config.windowOnly.contains(where: { $0.begin <= t && t < $0.end }),
                   let span = caretSpans.first(where: { $0.begin <= t && t < $0.end }),
                   let cp = ElementHints.caretPoint(at: t, in: span) {
                    p = cp
                } else {
                    p = cursorPoint(at: t, in: cursorSamples, breaks: breaks) ?? contentCentre
                }
                var bounds = g.cursorBounds
                // "Stay on the window": the pointer counts as still inside it.
                if !config.pointerHolds.isEmpty,
                   let hold = WindowHints.window(at: t, in: config.pointerHolds) {
                    let r = hold.intersection(bounds)
                    if !r.isNull { bounds = r }
                }
                return CGPoint(x: min(max(p.x, bounds.minX), bounds.maxX),
                               y: min(max(p.y, bounds.minY), bounds.maxY))
            }
        }
        // Reveals and clicked controls in this run, by click time.
        let reveals = config.reveals
            .filter { $0.t >= runStart - config.revealLag && $0.t <= runEnd }
            .sorted { $0.t < $1.t }
        let controls = config.clickedControls
            .filter { $0.t >= runStart - config.revealLag && $0.t <= runEnd }
            .sorted { $0.t < $1.t }
        // The revealed content a shot settling at `t` should lean toward:
        // clicked AX controls take priority over frame-diff reveals (`element > change`),
        // united for as long as the union still fits.
        func leanTarget(at t: Double, geo: BlockGeometry) -> CGRect? {
            // "The window" means the window: nothing else pulls the frame.
            if config.windowOnly.contains(where: { $0.begin <= t && t < $0.end }) { return nil }
            var union: CGRect?
            if geo.overflow, !config.appearanceLeans.isEmpty {
                for span in config.appearanceLeans where span.begin <= t && t < span.end {
                    let rect = span.rect.intersection(geo.cursorBounds)
                    guard !rect.isNull, rect.width > 0, rect.height > 0 else { continue }
                    let next = union.map { $0.union(rect) } ?? rect
                    guard next.width <= geo.half.width * 2, next.height <= geo.half.height * 2
                    else { continue }
                    union = next
                }
            }
            // Clicked controls claim viewport budget first (`element > change`),
            // then frame-diff reveals (menus, popovers) still union in whenever
            // the combined rect fits the view.
            for c in controls where c.t >= t - config.revealLag && c.t <= t + config.revealLead {
                if breaks.contains(where: { ($0 > t && $0 <= c.t) || ($0 > c.t && $0 <= t) }) {
                    continue
                }
                let rect = c.rect.intersection(geo.cursorBounds)
                guard !rect.isNull, rect.width > 0, rect.height > 0 else { continue }
                let next = union.map { $0.union(rect) } ?? rect
                guard next.width <= geo.half.width * 2, next.height <= geo.half.height * 2
                else { continue }
                union = next
            }
            for r in reveals where r.t >= t - config.revealLag && r.t <= t + config.revealLead {
                // No pairing across a picture cut.
                if breaks.contains(where: { ($0 > t && $0 <= r.t) || ($0 > r.t && $0 <= t) }) {
                    continue
                }
                let rect = r.rect.intersection(geo.cursorBounds)
                guard !rect.isNull, rect.width > 0, rect.height > 0 else { continue }
                let next = union.map { $0.union(rect) } ?? rect
                guard next.width <= geo.half.width * 2, next.height <= geo.half.height * 2
                else { continue }
                union = next
            }
            return union
        }
        // The window a contained follow shot is held to, clipped to what the
        // picture can show.
        func windowBound(_ geo: BlockGeometry) -> ((Double) -> CGRect?)? {
            guard !config.windows.isEmpty, !geo.overflow else { return nil }
            return { t in
                guard let w = WindowHints.window(at: t, in: config.windows) else { return nil }
                let r = w.intersection(geo.cursorBounds)
                return r.isNull || r.width <= 0 || r.height <= 0 ? nil : r
            }
        }
        func differs(_ a: CGPoint, _ b: CGPoint) -> Bool {
            hypot(Double(a.x - b.x), Double(a.y - b.y)) > 1e-6
        }

        // --- Centres and the moves between them --------------------------------
        var planned: [PlannedMove] = []
        var origin = contentCentre
        var current = contentCentre
        var haveOrigin = false
        var lastAim: CGPoint?
        var prevMode: ZoomMode?
        var prevGeo: BlockGeometry?
        // Manual block index → index of the move entering / leaving it.
        var entering: [Int: Int] = [:], leaving: [Int: Int] = [:]
        // Seam index `k` (between `run[k]` and `run[k + 1]`) → index of the pan
        // move triggered at that seam, so scale transitions run in lockstep with pan.
        var seamMove: [Int: Int] = [:]

        func append(to target: CGPoint, geo: BlockGeometry, d: Double? = nil,
                    time: (Double) -> Double) -> Int {
            let dx = Double(target.x - current.x), dy = Double(target.y - current.y)
            let dn = ZoomShotPlanner.dNorm(dx: dx, dy: dy, half: geo.half)
            let dur = d ?? ZoomShotPlanner.duration(dNorm: dn, vPref: geo.tuning.vPref)
            planned.append(PlannedMove(move: ZoomMove(t: time(dur), d: dur, dx: dx, dy: dy),
                                       dNorm: dn, hold: geo.hold))
            current = target
            return planned.count - 1
        }

        // A follow move must stay inside its contiguous stretch of follow blocks:
        // a neighbouring manual block holds its own target.
        func isManual(_ i: Int) -> Bool { (run[i].mode ?? .follow) == .manual }
        func followBounds(_ i: Int) -> (lo: Double, hi: Double) {
            var a = i, b = i
            while a > 0 && !isManual(a - 1) { a -= 1 }
            while b < run.count - 1 && !isManual(b + 1) { b += 1 }
            return (a > 0 ? run[a].begin : -.infinity,
                    b < run.count - 1 ? run[b].end : .infinity)
        }
        func confine(_ idx: Int, to bounds: (lo: Double, hi: Double)) {
            let m = planned[idx].move
            guard m.d > 0 else { return }
            let lo = max(m.t - m.d / 2, bounds.lo), hi = min(m.t + m.d / 2, bounds.hi)
            guard lo > m.t - m.d / 2 || hi < m.t + m.d / 2 else { return }
            planned[idx].move.d = max(0, hi - lo)
            planned[idx].move.t = hi > lo ? (lo + hi) / 2 : min(max(m.t, bounds.lo), bounds.hi)
        }

        for (i, block) in run.enumerated() {
            let geo = geometry(block)
            let mode = block.mode ?? .follow
            let span = block.end - block.begin
            // The picture cuts exactly at this block's start (two blocks either
            // side of a removed range collapse to touch): the camera cuts too.
            let cutAtBegin = i > 0 && config.discontinuities.contains {
                abs($0 - block.begin) < 1e-6
            }
            if mode == .manual {
                // A manual block with no stored target holds the incoming centre.
                let raw = manualTarget(block, sourceSize: sourceSize)
                    ?? (haveOrigin ? current : cursor(geo)(runStart))
                let target = ZoomShotPlanner.clamp(raw, toReach: geo.reach)
                if !haveOrigin {
                    origin = target; current = target; haveOrigin = true
                } else if differs(target, current) {
                    if cutAtBegin {
                        _ = append(to: target, geo: geo, d: 0) { _ in block.begin }
                    } else if prevMode == .manual {
                        // Manual → manual: centred on the boundary, inside both.
                        let dn = ZoomShotPlanner.dNorm(dx: Double(target.x - current.x),
                                                       dy: Double(target.y - current.y),
                                                       half: geo.half)
                        let prevSpan = run[i - 1].end - run[i - 1].begin
                        let d = min(ZoomShotPlanner.duration(dNorm: dn, vPref: geo.tuning.vPref),
                                    prevSpan, span)
                        seamMove[i - 1] = append(to: target, geo: geo, d: d) { _ in block.begin }
                    } else {
                        // Follow → manual: the move sits wholly inside the manual block.
                        let idx = append(to: target, geo: geo) { block.begin + $0 / 2 }
                        entering[i] = idx
                        seamMove[i - 1] = idx
                    }
                }
                lastAim = nil
            } else {
                let caretSpans = config.caretTracks.isEmpty || !block.effectiveFollowsTyping
                    ? [] : ElementHints.activeCaretSpans(
                    tracks: config.caretTracks, viewSize: view, scale: geo.hold,
                    cursorSamples: cursorSamples, clickTimes: config.clickTimes,
                    sourceSize: sourceSize, blockBegin: block.begin, blockEnd: block.end,
                    breaks: breaks)
                let cur = cursor(geo, caretSpans: caretSpans)
                let bound = windowBound(geo)
                let shots = ZoomShotPlanner.shots(
                    cursor: cur, begin: block.begin, end: block.end,
                    start: prevMode == .follow && !cutAtBegin ? lastAim : nil, half: geo.half,
                    tuning: geo.tuning, reach: geo.reach, breaks: breaks, step: config.step,
                    lean: (reveals.isEmpty && controls.isEmpty && config.appearanceLeans.isEmpty)
                        ? nil : { leanTarget(at: $0, geo: geo) },
                    bound: bound)
                if let firstShot = shots.first {
                    if !haveOrigin {
                        origin = firstShot.center; current = origin; haveOrigin = true
                    } else if differs(firstShot.center, current) {
                        if cutAtBegin {
                            _ = append(to: firstShot.center, geo: geo, d: 0) { _ in block.begin }
                        } else if prevMode == .manual, let pg = prevGeo {
                            // Manual → follow: the move ends at the boundary.
                            let idx = append(to: firstShot.center, geo: pg) {
                                block.begin - $0 / 2
                            }
                            leaving[i - 1] = idx
                            seamMove[i - 1] = idx
                        } else {
                            // Follow → follow with a different reach.
                            seamMove[i - 1] = append(to: firstShot.center, geo: geo) { _ in block.begin }
                        }
                    }
                    var fromAim = firstShot.aim
                    for s in shots.dropFirst() {
                        defer { fromAim = s.aim }
                        guard differs(s.center, current) else { continue }
                        if s.isCut {
                            _ = append(to: s.center, geo: geo, d: 0) { _ in s.tExit }
                            continue
                        }
                        let delta = CGVector(dx: s.center.x - current.x,
                                             dy: s.center.y - current.y)
                        // A window bound moves the centre away from where the aim
                        // alone would put it; time the move from there.
                        var from = fromAim
                        if bound != nil {
                            let free = ZoomShotPlanner.clamp(fromAim, toReach: geo.reach)
                            from.x += current.x - free.x
                            from.y += current.y - free.y
                        }
                        let idx = append(to: s.center, geo: geo) { d in
                            ZoomShotPlanner.moveTime(
                                cursor: cur, from: from, delta: delta, d: d, tExit: s.tExit,
                                tArrive: s.tArrive, half: geo.half, step: config.step)
                        }
                        confine(idx, to: followBounds(i))
                    }
                    lastAim = shots.last?.aim
                }
            }
            prevMode = mode
            prevGeo = geo
        }

        // A manual block too short for its two seam moves: shorten both to fit.
        for (i, block) in run.enumerated() {
            let ids = [entering[i], leaving[i]].compactMap { $0 }
            let total = ids.reduce(0) { $0 + planned[$1].move.d }
            let span = block.end - block.begin
            guard total > span, total > 0 else { continue }
            let k = span / total
            if let e = entering[i] {
                planned[e].move.d *= k
                planned[e].move.t = block.begin + planned[e].move.d / 2
            }
            if let l = leaving[i] {
                planned[l].move.d *= k
                planned[l].move.t = block.end - planned[l].move.d / 2
            }
        }
        // No move may span a picture cut: stop it at the cut, or fold it into the
        // cut when too little of it is left to read as a move.
        for i in planned.indices where planned[i].move.d > 0 {
            for tau in breaks {
                let m = planned[i].move
                guard tau > m.t - m.d / 2 + 1e-9, tau < m.t + m.d / 2 - 1e-9 else { continue }
                let d = 2 * abs(tau - m.t)
                if d < ZoomShotPlanner.dMin {
                    planned[i].move.d = 0; planned[i].move.t = tau
                    break
                }
                planned[i].move.d = d
            }
        }
        // Build scale blends at every internal seam AFTER move compression and
        // cut-clamping so scale and pan share the exact same window and ease curve
        // (eliminating "zoom first, then pan" double-moves at follow ↔ manual seams).
        func seamTarget(_ b: ZoomBlock) -> Double {
            max(ZoomBlock.minScale, b.scale ?? config.defaultScale)
        }
        func isSoftSeam(_ bT: Double) -> Bool {
            config.softSeams.contains { abs($0 - bT) < 1e-6 }
        }
        func softStretch(_ k: Int, _ dir: Int) -> Double {
            var j = k, len = run[k].end - run[k].begin
            while j + dir >= 0, j + dir < run.count,
                  seamTarget(run[j + dir]) == seamTarget(run[k]),
                  !isSoftSeam(dir < 0 ? run[j].begin : run[j].end) {
                j += dir
                len += run[j].end - run[j].begin
            }
            return len
        }
        var scaleBlends: [ScaleBlend] = []
        for k in 0..<max(0, run.count - 1) {
            let bT = run[k + 1].begin
            if config.discontinuities.contains(where: { abs($0 - bT) < 1e-6 }) { continue }
            let a = seamTarget(run[k]), b = seamTarget(run[k + 1])
            guard abs(a - b) > 1e-9 else { continue }
            if isSoftSeam(bT) {
                let ramp = rampFor(run[k + 1].sensitivity ?? config.defaultSensitivity)
                if let idx = seamMove[k], planned[idx].move.d > 1e-9 {
                    // Sync pan and zoom onto one shared window with `ZoomShotPlanner.ease`
                    // and projective focus progress so all four visible viewport edges
                    // glide monotonically together (no edge wall-stick or tail eat-back).
                    let m = planned[idx].move
                    let softDur = max(0.4, ramp * 1.9 * abs(log2(b / a)))
                    let maxHalf = min(softStretch(k, -1) / 2, softStretch(k + 1, 1) / 2)
                    let half = min(max(m.d, softDur) / 2, maxHalf)
                    let fb = followBounds(k + 1)
                    var lo = max(m.t - half, fb.lo)
                    var hi = min(m.t + half, fb.hi)
                    for tau in breaks {
                        if tau > lo + 1e-9 && tau < m.t { lo = max(lo, tau) }
                        if tau > m.t && tau < hi - 1e-9 { hi = min(hi, tau) }
                    }
                    guard hi > lo + 1e-9 else { continue }
                    planned[idx].move.t = (lo + hi) / 2
                    planned[idx].move.d = hi - lo
                    planned[idx].move.scaleRatio = b / a
                    scaleBlends.append(ScaleBlend(from: lo, to: hi, a: a, b: b,
                                                  useEase: true, moveIndex: idx))
                } else {
                    let blend = min(max(0.4, ramp * 1.5 * abs(log2(b / a))),
                                    softStretch(k, -1) / 2, softStretch(k + 1, 1) / 2)
                    guard blend > 1e-9 else { continue }
                    let from = b < a ? bT - blend : bT
                    scaleBlends.append(ScaleBlend(from: from, to: from + blend, a: a, b: b,
                                                  useEase: false, moveIndex: nil))
                }
            } else if let idx = seamMove[k], planned[idx].move.d > 1e-9 {
                let m = planned[idx].move
                planned[idx].move.scaleRatio = b / a
                scaleBlends.append(ScaleBlend(from: m.t - m.d / 2, to: m.t + m.d / 2,
                                              a: a, b: b, useEase: true, moveIndex: idx))
            } else {
                // Scale-only seam (no pan move): smooth log-space ease over the ramp.
                let ramp = rampFor(run[k + 1].sensitivity ?? config.defaultSensitivity)
                let prevLen = run[k].end - run[k].begin
                let nextLen = run[k + 1].end - run[k + 1].begin
                let blend = min(ramp, prevLen, nextLen)
                guard blend > 1e-9 else { continue }
                scaleBlends.append(ScaleBlend(from: bT - blend / 2, to: bT + blend / 2,
                                              a: a, b: b, useEase: true, moveIndex: nil))
            }
        }
        // Prevent any adjacent scale blends from overlapping, keeping paired
        // seam moves in lockstep with any trimmed blend window.
        if scaleBlends.count > 1 {
            for idx in 0..<(scaleBlends.count - 1) where scaleBlends[idx].to > scaleBlends[idx + 1].from {
                let mid = (scaleBlends[idx].to + scaleBlends[idx + 1].from) / 2
                scaleBlends[idx].to = mid
                scaleBlends[idx + 1].from = mid
            }
            for bl in scaleBlends {
                if let moveIdx = bl.moveIndex {
                    let d = max(0, bl.to - bl.from)
                    planned[moveIdx].move.t = (bl.from + bl.to) / 2
                    planned[moveIdx].move.d = d
                }
            }
        }

        for i in planned.indices {
            planned[i].move.dipRatio = ZoomShotPlanner.dipRatio(
                hold: planned[i].hold, dNorm: planned[i].dNorm, d: planned[i].move.d)
        }

        // --- Keyframes -----------------------------------------------------------
        // Moves sorted by start; finished ones fold into a running base so each
        // keyframe only evaluates moves in progress (linear in keyframes).
        func startTime(_ m: ZoomMove) -> Double { m.t - m.d / 2 }
        let moves: [ZoomMove] = planned.map { $0.move }
            .sorted { (a: ZoomMove, b: ZoomMove) -> Bool in startTime(a) < startTime(b) }
        var next = 0
        var active: [ZoomMove] = []
        var baseX = Double(origin.x), baseY = Double(origin.y)
        var focus = origin
        var emitted = 0

        // Only skip recentering when the entire run consists of raw user blocks
        // sitting at exactly 1× in contained full-canvas geometry (where 1× has
        // no room to pan anyway). Pieces of an expanded auto block, a 1× block
        // touching a zoomed block, overflow blocks, or framing-window/letterbox
        // layouts still recentre so panning and blends across 1× never snap.
        let canRecentreAtOne = abs(view.width - content.width) > 1e-3
            || abs(view.height - content.height) > 1e-3
        let runIsFixedNoZoom = !canRecentreAtOne && run.allSatisfy { b in
            !config.expandedBlockIDs.contains(b.id)
                && !(b.overflow ?? config.defaultOverflow)
                && abs(max(ZoomBlock.minScale, b.scale ?? config.defaultScale) - 1) <= 1e-4
        }

        var t = runStart, bi = 0
        while t < runEnd - 1e-9 {
            while bi < run.count - 1 && t >= run[bi].end - 1e-9 { bi += 1 }
            let overflow = run[bi].overflow ?? config.defaultOverflow

            // Scale = run envelope × blended target. weight (recenter blend) tracks
            // the envelope: full inside the run, easing to 0 only at the run edges,
            // and stays 0 only for a pure fixed-1× run.
            let env = envelope(t, runStart: runStart, runEnd: runEnd, rIn: rIn, rOut: rOut)
            let target = blendedTarget(t, run: run, blends: scaleBlends, config: config)
            let weight = runIsFixedNoZoom ? 0 : env

            while next < moves.count && startTime(moves[next]) <= t {
                active.append(moves[next]); next += 1
            }
            var fx = baseX, fy = baseY, dip = 1.0
            var cutAt: Double?
            var ai = 0
            while ai < active.count {
                let m = active[ai]
                if m.d > 0 ? t >= m.t + m.d / 2 : t >= m.t {
                    if m.d <= 0 { cutAt = max(cutAt ?? m.t, m.t) }
                    baseX += m.dx; baseY += m.dy; fx += m.dx; fy += m.dy
                    active.remove(at: ai)
                    continue
                }
                let s = ZoomShotPlanner.progress(m, at: t)
                fx += m.dx * s; fy += m.dy * s
                if m.dipRatio < 1 {
                    dip = min(dip, 1 - (1 - m.dipRatio) * ZoomShotPlanner.bump((t - m.t) / m.d))
                }
                ai += 1
            }
            focus = CGPoint(x: min(max(fx, 0), Double(sourceSize.width)),
                            y: min(max(fy, 0), Double(sourceSize.height)))
            // Dip only when zooming in above `dipFloor` so a target ≤ dipFloor
            // (including zoom-outs below 1×) is never distorted.
            let dipped = target > ZoomShotPlanner.dipFloor
                ? max(ZoomShotPlanner.dipFloor, target * dip)
                : target
            let scale = 1 + (dipped - 1) * env

            // A camera cut between two keyframes: pin both sides of it so the
            // sampler does not blend the two framings for a frame.
            if let tau = cutAt, emitted > 0, let prev = out.last {
                if tau - 1e-6 > prev.t {
                    var pre = prev
                    pre.t = tau - 1e-6
                    out.append(pre)
                }
                if t - tau > 1e-6 {
                    out.append(ZoomKeyframe(t: tau, scale: scale, focusX: focus.x,
                                            focusY: focus.y, weight: weight,
                                            overflow: overflow))
                }
            }
            out.append(ZoomKeyframe(t: t, scale: scale, focusX: focus.x, focusY: focus.y,
                                    weight: weight, overflow: overflow))
            emitted += 1
            t += config.step
        }
        // Exact end keyframe (scale back to 1) for a clean handoff to the gap.
        out.append(ZoomKeyframe(t: runEnd, scale: 1, focusX: focus.x, focusY: focus.y,
                                weight: 0, overflow: last.overflow ?? config.defaultOverflow))
    }

    /// How much source (px) fits in `region` at scale 1 when `sourceRect` is drawn
    /// into the canvas rect `placedAt`: the region's size divided by the placement
    /// scale, per axis.
    static func viewSize(sourceRect: CGRect, placedAt: CGRect, region: CGRect) -> CGSize {
        guard placedAt.width > 0, placedAt.height > 0 else { return sourceRect.size }
        return CGSize(width: region.width * sourceRect.width / placedAt.width,
                      height: region.height * sourceRect.height / placedAt.height)
    }

    /// Where each cut lands on the collapsed (cuts-removed) timeline — the times
    /// the picture jumps. A cut at the very start produces no jump.
    static func collapsedCutTimes(_ cuts: [Range<Double>]) -> [Double] {
        var out: [Double] = []
        for cut in cuts.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let t = TimelineCut.map(cut.lowerBound, cuts: cuts)
            if t > 1e-9, out.last.map({ abs($0 - t) > 1e-9 }) ?? true { out.append(t) }
        }
        return out
    }

    /// A manual block's target focus in source pixels, or nil if it has no stored
    /// target (falls back to holding the current focus).
    private static func manualTarget(_ block: ZoomBlock, sourceSize: CGSize) -> CGPoint? {
        guard let fx = block.focusX, let fy = block.focusY else { return nil }
        return CGPoint(x: fx * sourceSize.width, y: fy * sourceSize.height)
    }

    /// Run envelope in [0, 1]: 0 at the run edges, smoothstep ramps in over `rIn`
    /// and out over `rOut`, held at 1 in between.
    private static func envelope(_ t: Double, runStart: Double, runEnd: Double,
                                 rIn: Double, rOut: Double) -> Double {
        var w = 1.0
        if rIn > 1e-9, t < runStart + rIn { w = min(w, smoothstep((t - runStart) / rIn)) }
        if rOut > 1e-9, t > runEnd - rOut { w = min(w, smoothstep((runEnd - t) / rOut)) }
        return max(0, w)
    }

    private struct ScaleBlend {
        var from: Double
        var to: Double
        var a: Double
        var b: Double
        var useEase: Bool
        var moveIndex: Int?
    }

    /// The zoom target at `t`: the current block's target, smoothly eased in log
    /// space across each internal seam using the same window and curve as the
    /// seam's pan move so zoom and pan move as one unified motion.
    private static func blendedTarget(_ t: Double, run: [ZoomBlock],
                                      blends: [ScaleBlend],
                                      config: AutoZoomConfig) -> Double {
        for bl in blends where bl.to > bl.from + 1e-9 && t >= bl.from - 1e-9 && t <= bl.to + 1e-9 {
            let d = bl.to - bl.from
            let mid = (bl.from + bl.to) / 2
            let u = bl.useEase
                ? ZoomShotPlanner.ease((t - mid) / d)
                : smoothstep((t - bl.from) / d)
            return bl.a * pow(bl.b / bl.a, u)
        }
        var i = 0
        while i < run.count - 1 && t >= run[i].end - 1e-9 { i += 1 }
        return max(ZoomBlock.minScale, run[i].scale ?? config.defaultScale)
    }

    /// Interpolate the track at `t`. Outside the track (gaps / ends) → no zoom.
    static func sample(at t: Double, track: [ZoomKeyframe])
        -> (scale: CGFloat, focus: CGPoint, weight: CGFloat, overflow: Bool) {
        guard let first = track.first, let last = track.last else { return (1, .zero, 0, false) }
        if t <= first.t || t >= last.t { return (1, .zero, 0, false) }

        var lo = 0, hi = track.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if track[mid].t <= t { lo = mid } else { hi = mid - 1 }
        }
        let a = track[lo]
        let b = track[min(lo + 1, track.count - 1)]
        let span = b.t - a.t
        guard span > 0 else {
            return (CGFloat(a.scale), CGPoint(x: a.focusX, y: a.focusY), CGFloat(a.weight), a.overflow)
        }
        let f = (t - a.t) / span
        let scale = a.scale + (b.scale - a.scale) * f
        let fx = a.focusX + (b.focusX - a.focusX) * f
        let fy = a.focusY + (b.focusY - a.focusY) * f
        let w = a.weight + (b.weight - a.weight) * f
        return (CGFloat(scale), CGPoint(x: fx, y: fy), CGFloat(w), a.overflow)
    }

    // MARK: - Helpers

    /// Map a 0…1 sensitivity to the zoom-in/out ramp duration (seconds): low
    /// sensitivity = long, gentle ramp; high = short, snappy. The recenter pan
    /// rides this ramp (via the keyframe `weight`), so it eases in/out at the same
    /// pace. Default 0.5 → 0.475 s (≈ the previous fixed 0.4 s feel).
    static func rampFor(_ s: Double) -> Double {
        let c = min(max(s, 0), 1)
        return 0.80 - 0.65 * c
    }

    private static func smoothstep(_ x: Double) -> Double {
        let c = min(max(x, 0), 1)
        return c * c * (3 - 2 * c)
    }

    /// Cursor position at `t` (source px), linearly interpolated; nil if empty.
    /// Never interpolates across a picture cut: when a break lies between the two
    /// bracketing samples, the earlier one is returned before it and the later
    /// one from it on (the footage either side was never adjacent).
    static func cursorPoint(at t: Double, in samples: [CursorSample],
                                    breaks: [Double]) -> CGPoint? {
        guard let first = samples.first, let last = samples.last else { return nil }
        if t <= first.t { return first.p }
        if t >= last.t { return last.p }
        var lo = 0, hi = samples.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if samples[mid].t <= t { lo = mid } else { hi = mid - 1 }
        }
        let a = samples[lo], b = samples[min(lo + 1, samples.count - 1)]
        // First break after `a` (breaks are sorted): it splits this pair if it is
        // not after `b`.
        var bl = 0, bh = breaks.count
        while bl < bh {
            let mid = (bl + bh) / 2
            if breaks[mid] > a.t { bh = mid } else { bl = mid + 1 }
        }
        if bl < breaks.count, breaks[bl] <= b.t {
            return t < breaks[bl] ? a.p : b.p
        }
        let span = b.t - a.t
        guard span > 0 else { return a.p }
        let f = (t - a.t) / span
        return CGPoint(x: a.p.x + (b.p.x - a.p.x) * f, y: a.p.y + (b.p.y - a.p.y) * f)
    }
}

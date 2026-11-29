import Foundation
import CoreGraphics

/// What a zoom block's picture is doing over one stretch of it.
struct ZoomPhase: Equatable {
    enum Kind: Equatable {
        /// On the window the pointer is working in.
        case window
        /// Zoomed out to hold the window and the pointer.
        case both
        /// Going with the pointer (no window to stay with there).
        case pointer
        /// Staying on the window while the pointer is somewhere else.
        case holdWindow
        /// Following the text cursor while typing in a large field.
        case caret
        /// Holding on the text field while typing.
        case typing
        /// Staying on the last text field typed in ("the text field" only).
        case field
        /// A fixed spot placed by hand.
        case spot
    }
    var begin: Double
    var end: Double
    var kind: Kind
    var scale: Double
}

/// A plain account of what one zoom block does — what the picture stays with,
/// when, and at what zoom — worked out by the same code that renders it, so
/// the editor can show "what is this block following?". Pure — unit-tested.
struct ZoomBlockStory: Equatable {
    var phases: [ZoomPhase] = []
    /// Times of clicks whose opened content (a menu, a popover, a tooltip)
    /// the picture leans toward during the block.
    var leans: [Double] = []
    /// Times of newly appeared windows/sheets for which the block zoomed out.
    var appearances: [Double] = []
    /// Resolved home window IDs for this block (single automatic window, or
    /// one or more user-picked windows).
    var homeWindowIDs: [Int] = []
    /// First resolved home window ID for this block, if any.
    var homeWindowID: Int? { homeWindowIDs.first }
    /// True when the block has explicit `windowIDs` that never appeared on
    /// screen during this block's span (fell back to automatic selection).
    var pickedWindowMissing = false
}

enum ZoomBlockSummary {
    /// Shortest stretch worth a line of its own (seconds).
    static let shortest = 0.5

    /// The story of `block` (one of `blocks`). Everything is given on the
    /// master timeline; with `cuts` it is worked out on the cut timeline — the
    /// one that plays — and reported back in master time.
    static func story(of block: ZoomBlock, in blocks: [ZoomBlock], cursor: [CursorSample],
                      sourceSize: CGSize, config: AutoZoomConfig,
                      cuts: [Range<Double>] = []) -> ZoomBlockStory {
        let level = max(ZoomBlock.minScale, block.scale ?? config.defaultScale)
        guard (block.mode ?? .follow) == .follow else {
            return ZoomBlockStory(phases: [ZoomPhase(begin: block.begin, end: block.end,
                                                     kind: .spot, scale: level)])
        }
        // Onto the timeline that plays.
        var cfg = config
        var blocks = blocks
        var cursor = cursor
        var span = (begin: block.begin, end: block.end)
        if !cuts.isEmpty {
            blocks = blocks.compactMap { b in
                TimelineCut.span(begin: b.begin, end: b.end, cuts: cuts).map {
                    var c = b
                    c.begin = $0.begin
                    c.end = $0.end
                    return c
                }
            }
            cursor = cursor.compactMap { s in
                TimelineCut.point(s.t, cuts: cuts).map { var c = s; c.t = $0; return c }
            }
            cfg = cfg.collapsed(cuts: cuts)
            guard let s = TimelineCut.span(begin: block.begin, end: block.end, cuts: cuts) else {
                return ZoomBlockStory()          // wholly cut away: nothing plays
            }
            span = s
        }
        func master(_ t: Double) -> Double { cuts.isEmpty ? t : TimelineCut.unmap(t, cuts: cuts) }
        // The path the blocks follow, worked out on this timeline as the
        // track builder does.
        (cursor, cfg) = cfg.following(blocks: blocks, raw: cursor, sourceSize: sourceSize)
        let typingOn = block.effectiveFollowsTyping
        let fieldOnly = block.effectiveShow == .field

        let x = ZoomAutoScaler.expand(blocks: blocks, cursor: cursor, sourceSize: sourceSize,
                                      config: cfg)
        var phases: [ZoomPhase] = []
        for p in x.phases where p.end > span.begin + 1e-9 && p.begin < span.end - 1e-9 {
            let piece = ZoomPhase(begin: max(p.begin, span.begin), end: min(p.end, span.end),
                                  kind: p.kind, scale: p.scale)
            if let last = phases.last, last.kind == piece.kind, last.scale == piece.scale,
               abs(last.end - piece.begin) < 1e-6 {
                phases[phases.count - 1].end = piece.end
            } else {
                phases.append(piece)
            }
        }
        // A stretch too short to read as one (a window caught for a moment at
        // the block's edge) is left out of the account.
        let readable = phases.filter { $0.end - $0.begin >= shortest }
        if !readable.isEmpty { phases = readable }
        if phases.isEmpty {
            // Not framed by content: the pointer, at the block's own level.
            phases = [ZoomPhase(begin: span.begin, end: span.end, kind: .pointer, scale: level)]
        }
        // Mark stretches where the camera follows the text caret (same decision
        // helper `AutoZoomTrack.appendRun` uses).
        let view = cfg.viewSize ?? sourceSize
        if typingOn, !cfg.caretTracks.isEmpty {
            var withCaret: [ZoomPhase] = []
            for p in phases {
                guard p.kind != .holdWindow && p.kind != .spot else {
                    withCaret.append(p)
                    continue
                }
                let active = ElementHints.activeCaretSpans(
                    tracks: cfg.caretTracks, viewSize: view, scale: p.scale,
                    cursorSamples: cursor, clickTimes: cfg.clickTimes,
                    sourceSize: sourceSize, blockBegin: p.begin, blockEnd: p.end,
                    breaks: cfg.discontinuities)
                // Subtract `windowOnly` stretches (where caret never takes over).
                let allowed: [(Double, Double)] = active.flatMap { sp -> [(Double, Double)] in
                    var parts = [(sp.begin, sp.end)]
                    for w in x.windowOnly {
                        parts = parts.flatMap { a, b -> [(Double, Double)] in
                            guard b > w.begin + 1e-9 && a < w.end - 1e-9 else { return [(a, b)] }
                            var r: [(Double, Double)] = []
                            if a < w.begin - 1e-9 { r.append((a, w.begin)) }
                            if b > w.end + 1e-9 { r.append((w.end, b)) }
                            return r
                        }
                    }
                    return parts
                }.sorted { $0.0 < $1.0 }
                guard !allowed.isEmpty else {
                    withCaret.append(p)
                    continue
                }
                var cur = p.begin
                for (a, b) in allowed {
                    if a > cur + 1e-9 {
                        withCaret.append(ZoomPhase(begin: cur, end: a, kind: p.kind, scale: p.scale))
                    }
                    if b > a + 1e-9 {
                        withCaret.append(ZoomPhase(begin: a, end: b, kind: .caret, scale: p.scale))
                    }
                    cur = max(cur, b)
                }
                if p.end > cur + 1e-9 {
                    withCaret.append(ZoomPhase(begin: cur, end: p.end, kind: p.kind, scale: p.scale))
                }
            }
            let readableCaret = withCaret.filter { $0.end - $0.begin >= shortest || $0.kind == .caret }
            if !readableCaret.isEmpty { phases = readableCaret }
        }
        // Mark stretches held on a text field while typing (the caret, when it
        // is followed, says more and wins).
        // "The text field" only: between bursts it stays on the last field —
        // when the touching run of such blocks has any typing at all.
        let between: ZoomPhase.Kind? = {
            guard fieldOnly else { return nil }
            let follow = blocks.filter { ($0.mode ?? .follow) == .follow }
                .sorted { $0.begin < $1.begin }
            guard let k = follow.firstIndex(where: { $0.id == block.id }) else { return nil }
            var lo = k, hi = k
            while lo > 0, follow[lo - 1].effectiveShow == .field,
                  abs(follow[lo - 1].end - follow[lo].begin) < 1e-6 { lo -= 1 }
            while hi + 1 < follow.count, follow[hi + 1].effectiveShow == .field,
                  abs(follow[hi + 1].begin - follow[hi].end) < 1e-6 { hi += 1 }
            let r0 = follow[lo].begin, r1 = follow[hi].end
            return cfg.typingHolds.contains { $0.end > r0 + 1e-9 && $0.begin < r1 - 1e-9 }
                ? .field : nil
        }()
        if typingOn, !cfg.typingHolds.isEmpty {
            var marked: [ZoomPhase] = []
            for p in phases {
                guard p.kind != .holdWindow, p.kind != .spot, p.kind != .caret else {
                    marked.append(p)
                    continue
                }
                let rest = between ?? p.kind
                var cur = p.begin
                for h in cfg.typingHolds.sorted(by: { $0.begin < $1.begin })
                where h.end > p.begin + 1e-9 && h.begin < p.end - 1e-9 {
                    let a = max(h.begin, cur), b = min(h.end, p.end)
                    guard b > a + 1e-9 else { continue }
                    if a > cur + 1e-9 {
                        marked.append(ZoomPhase(begin: cur, end: a, kind: rest, scale: p.scale))
                    }
                    marked.append(ZoomPhase(begin: a, end: b, kind: .typing, scale: p.scale))
                    cur = b
                }
                if p.end > cur + 1e-9 {
                    marked.append(ZoomPhase(begin: cur, end: p.end, kind: rest, scale: p.scale))
                }
            }
            let readableTyping = marked.filter {
                $0.end - $0.begin >= shortest || $0.kind == .typing || $0.kind == .field
            }
            if !readableTyping.isEmpty { phases = readableTyping }
        }
        // What the picture can lean toward: clicks whose opened content fits
        // the view at the zoom of that moment, outside stretches fixed by a
        // window alone.
        let leans = cfg.reveals.filter { r in
            guard r.t >= span.begin - cfg.revealLag, r.t < span.end,
                  !x.windowOnly.contains(where: { $0.begin <= r.t && r.t < $0.end }) else {
                return false
            }
            let scale = (phases.last { $0.begin <= r.t } ?? phases[0]).scale
            return Double(r.rect.width) <= Double(view.width) / scale
                && Double(r.rect.height) <= Double(view.height) / scale
        }.map { master($0.t) }.sorted()
        let appearances = (x.actedAppearances[block.id] ?? [])
            .map { master($0) }.sorted()
        return ZoomBlockStory(
            phases: phases.map {
                ZoomPhase(begin: master($0.begin), end: master($0.end), kind: $0.kind,
                          scale: $0.scale)
            },
            leans: leans,
            appearances: appearances,
            homeWindowIDs: x.homeWindowIDs[block.id] ?? [],
            pickedWindowMissing: x.pickedWindowMissing.contains(block.id))
    }
}

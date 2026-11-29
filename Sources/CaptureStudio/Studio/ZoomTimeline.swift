import Foundation

/// Pure block math for the auto-zoom timeline: add / move / resize / remove
/// operations the lane UI drives. Blocks are non-overlapping spans (a single
/// zoom state at a time), so the clamps here guarantee no overlap. Mirrors
/// `CameraTimeline`'s edge logic. No AVFoundation, no UI — all unit-tested.
enum ZoomTimeline {
    /// Smallest piece a split may leave on either side; a split closer than this
    /// to an edge is refused. Shared with the UI so the Split control can disable
    /// itself instead of silently no-opping.
    static let splitMinWidth = 0.05

    // MARK: - Edge clamps (non-overlap)

    static func clampBegin(_ blocks: [ZoomBlock], id: UUID, toTime: Double,
                           duration: Double) -> Double {
        let sorted = sortedByBegin(blocks)
        guard let i = sorted.firstIndex(where: { $0.id == id }) else { return toTime }
        let lower = i > 0 ? sorted[i - 1].end : 0
        let upper = sorted[i].end
        return min(max(toTime, lower), upper)
    }

    static func clampEnd(_ blocks: [ZoomBlock], id: UUID, toTime: Double,
                         duration: Double) -> Double {
        let sorted = sortedByBegin(blocks)
        guard let i = sorted.firstIndex(where: { $0.id == id }) else { return toTime }
        let lower = sorted[i].begin
        let upper = i + 1 < sorted.count ? sorted[i + 1].begin : duration
        return min(max(toTime, lower), upper)
    }

    // MARK: - Operations

    static func moveBegin(_ blocks: [ZoomBlock], id: UUID, toTime: Double,
                          duration: Double) -> [ZoomBlock] {
        let t = clampBegin(blocks, id: id, toTime: toTime, duration: duration)
        return sortedByBegin(blocks.map { $0.id == id ? with($0, begin: t) : $0 })
    }

    static func moveEnd(_ blocks: [ZoomBlock], id: UUID, toTime: Double,
                        duration: Double) -> [ZoomBlock] {
        let t = clampEnd(blocks, id: id, toTime: toTime, duration: duration)
        return sortedByBegin(blocks.map { $0.id == id ? with($0, end: t) : $0 })
    }

    static func moveBlock(_ blocks: [ZoomBlock], id: UUID, toBegin: Double,
                          duration: Double) -> [ZoomBlock] {
        let sorted = sortedByBegin(blocks)
        guard let i = sorted.firstIndex(where: { $0.id == id }) else { return sorted }
        let width = sorted[i].end - sorted[i].begin
        let lower = i > 0 ? sorted[i - 1].end : 0
        let upperBegin = (i + 1 < sorted.count ? sorted[i + 1].begin : duration) - width
        let begin = min(max(toBegin, lower), max(lower, upperBegin))
        return sortedByBegin(sorted.map {
            $0.id == id ? with($0, begin: begin, end: begin + width) : $0
        })
    }

    static func remove(_ blocks: [ZoomBlock], id: UUID) -> [ZoomBlock] {
        blocks.filter { $0.id != id }
    }

    /// Split the block spanning `atTime` into two touching blocks at `atTime`,
    /// each keeping the original's settings (the left half keeps the original id;
    /// the right half gets a new id, returned so the caller can select it). The
    /// two halves touch (left.end == right.begin) so they stay one continuous zoom
    /// run — switching one half to manual/follow is seamless. No-op (nil id) when
    /// no block spans the time or either piece would be narrower than `minWidth`.
    static func split(_ blocks: [ZoomBlock], atTime t: Double,
                      minWidth: Double = splitMinWidth) -> (blocks: [ZoomBlock], id: UUID?) {
        let sorted = sortedByBegin(blocks)
        guard let i = sorted.firstIndex(where: { $0.begin < t && t < $0.end }),
              t - sorted[i].begin >= minWidth,
              sorted[i].end - t >= minWidth else { return (sorted, nil) }
        var left = sorted[i]; left.end = t
        var right = sorted[i]; right.id = UUID(); right.begin = t
        var out = sorted
        out[i] = left
        out.insert(right, at: i + 1)
        return (out, right.id)
    }

    /// Insert a `width`-wide block at `atTime`, clamped past any block it lands
    /// inside and against the next block / duration, so the result never overlaps.
    static func add(_ blocks: [ZoomBlock], atTime: Double, width: Double,
                    duration: Double) -> (blocks: [ZoomBlock], id: UUID) {
        let lowerBound = blocks.filter { $0.begin <= atTime }.map(\.end).max() ?? 0
        let begin = min(max(atTime, lowerBound, 0), max(0, duration))
        let nextBegin = blocks.filter { $0.begin > begin }.map(\.begin).min() ?? duration
        let end = min(begin + max(0, width), nextBegin, duration)
        let block = ZoomBlock(begin: begin, end: max(begin, end))
        return (sortedByBegin(blocks + [block]), block.id)
    }

    /// Copy the chosen `fields` from one block onto every block (overrides
    /// included, so nil — "use the default" / "fixed scale" — is copied too).
    /// Mode, manual targets, and picked `windowIDs` are per-block framing and
    /// stay untouched. No-op when `id` is not in `blocks` or `fields` is empty.
    static func applyingFollowSettings(of id: UUID, toAll blocks: [ZoomBlock],
                                       fields: ZoomApplyFields = .allFollowSettings) -> [ZoomBlock] {
        guard !fields.isEmpty,
              let src = blocks.first(where: { $0.id == id }) else { return blocks }
        let holdsWindow = holdsWindow(src)
        let srcFollow = (src.mode ?? .follow) == .follow
        return blocks.map { b in
            var c = b
            let dstFollow = (b.mode ?? .follow) == .follow
            if fields.contains(.motion) {
                c.sensitivity = src.sensitivity
            }
            // A block that holds a window stops at the edge whatever its own
            // edge setting says: that hidden setting is not one to spread.
            if fields.contains(.edge), !holdsWindow {
                c.overflow = src.overflow
            }
            if fields.contains(.show), srcFollow, dstFollow {
                c.show = src.effectiveShow
                c.followsTyping = src.effectiveFollowsTyping ? nil : false
            }
            if fields.contains(.zoom), srcFollow, dstFollow {
                c.auto = src.auto
            }
            if fields.contains(.scale) {
                c.scale = src.scale
                if src.auto == nil, dstFollow {
                    c.auto = nil
                }
            }
            return c
        }
    }

    /// A follow block showing "the window" or "window and pointer".
    static func holdsWindow(_ b: ZoomBlock) -> Bool {
        (b.mode ?? .follow) == .follow && (b.effectiveShow == .window || b.effectiveShow == .both)
    }

    // MARK: - Helpers

    private static func sortedByBegin(_ blocks: [ZoomBlock]) -> [ZoomBlock] {
        blocks.sorted { $0.begin < $1.begin }
    }

    private static func with(_ b: ZoomBlock, begin: Double? = nil,
                             end: Double? = nil) -> ZoomBlock {
        var c = b
        if let begin { c.begin = begin }
        if let end { c.end = end }
        return c
    }
}

/// Which settings of one zoom block to copy onto every block when applying
/// across the timeline ("Apply to all blocks…"). Picked `windowIDs` and manual
/// focus coordinates are always per-block and never copied.
struct ZoomApplyFields: OptionSet, Equatable {
    let rawValue: Int
    /// What follow blocks frame (`ZoomBlock.show`: auto / pointer / window / both).
    static let show = ZoomApplyFields(rawValue: 1 << 0)
    /// Follow zoom mode/range (`ZoomBlock.auto`: range min–max + fit toggles, or nil for one level).
    static let zoom = ZoomApplyFields(rawValue: 1 << 1)
    /// Motion responsiveness (`ZoomBlock.sensitivity`).
    static let motion = ZoomApplyFields(rawValue: 1 << 2)
    /// Edge behaviour (`ZoomBlock.overflow`, skipped when the source holds a window).
    static let edge = ZoomApplyFields(rawValue: 1 << 3)
    /// Fixed zoom level (`ZoomBlock.scale`, and clears `auto` on follow blocks when source is one-level).
    static let scale = ZoomApplyFields(rawValue: 1 << 4)

    /// Default set matching the original all-settings follow spread (leaves fixed `scale` per block).
    static let allFollowSettings: ZoomApplyFields = [.show, .zoom, .motion, .edge]
}

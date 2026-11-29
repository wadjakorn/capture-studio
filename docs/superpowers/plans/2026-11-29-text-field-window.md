# The text field's window (plan)

Baseline: `82f02a5` (Show checkboxes, `ZoomShow.field`, per-block zoom path).

## Problem

While the frame sits on a text field (a typing hold, or a "Text field" only
block between bursts) the auto-zoom planner still works out "the window" from
`config.windows` — the window **under the pointer**. On the user's clip a
Text-field-only block with a range zoomed to 1.5× for 13–26 s because the
pointer was over another (small) window, while the frame waited on the field
in a big one. Same for Text field + Window: typing in window A with the
pointer resting on window B frames B.

User asked: make it follow the text field's window. Also promised: if that
window is dragged, the frame goes with it.

## Design

One pure step, shared by every place that builds the zoom from blocks.

1. `TypingHolds.pins(holds:blocks:) -> [TypingHold]` — the pin list
   `zoomPath` builds today, factored out (follow blocks with Text field on:
   holds clipped to the block; runs of `.field` blocks: contiguous pins).
2. New `TypingHolds.fieldWindows(pins:sceneWindows:windows:sourceSize:viewSize:)
   -> [FieldPin]` where `FieldPin { begin, end, point, window: WindowSpan? }`:
   - at each pin's begin, the window holding the field = the frontmost
     (`layer == 0`, lowest `z`) scene window span alive then whose rect
     contains the point; none → the pointer window (`windows`) if its rect
     contains the point; none → no window;
   - follow that window **id** through the pin: split the pin at each of that
     id's scene-span boundaries; on each piece the window rect is that span's
     rect and the point moves by the rect's origin offset from the first piece
     (a dragged window carries the field with it); if the id disappears, the
     rest of the pin keeps the last point with no window;
   - a window that covers ≥ `WindowHints.maxCoverage` of the source while the
     1× view shows the whole source (`!showsWholeSource == false`, same rule
     as `framingWindows`) bounds nothing → no window.
3. `AutoZoomConfig.following(blocks:raw:) -> (cursor: [CursorSample],
   config: AutoZoomConfig)`:
   - `cursor` = raw pinned to the field pins' (moving) points;
   - `config.windows` = recorded spans with every pin span cut out, plus each
     field pin's window span (`WindowSpan(begin, end, rect, id)`), sorted.
     A pin without a window leaves a hole (no window: the pointer framing).
   Replaces the `zoomPath` call in `AutoZoomTrack.build`,
   `ZoomBlockSummary.story` (after collapse) and `StudioModel.shownZoomLevel`.
   `zoomPath` stays as `following(...).cursor` for tests.

Effects:
- expander segments / home window / range fit use the field's window during
  pins → Text-field-only and Text field + Window frame the typing window;
- the track's `windowBound` (contained blocks) holds that window;
- the story reads "On the text field (typing)" / "On the last text field" as
  before, with the window's scale.
- `sceneWindows` is already collapsed with the config; scene data absent (old
  clips) → `sceneWindows` is built from pointer spans, so the fallback is the
  pointer window when it contains the field, else none.

Out of scope: Auto zoom's suggester (block ranges/min scales still from the
pointer windows), picked windows (`windowIDs` override as today).

## Tests

- field window found by containment, frontmost wins when two overlap;
- none containing → pointer window if it contains the point, else none;
- window dragged during a pin → point and rect move with it (two scene spans,
  same id, shifted rect);
- big window in full-frame view → none; in cropped view → kept;
- `following`: windows cut out and replaced inside pins only;
- expander: Text-field-only block with range, pointer over a small window,
  field in a big window → piece scale fits the big window (lower), not 1.5×;
- story on a cut timeline still consistent;
- user clip copy: field-only block 13–26 s no longer 1.5×; frames rendered.

## Scrutiny outcome (independent reviewer) — revised design

- **Resolve the window once, at load (master time).** After
  `TypingHolds.build`, for each hold call `WindowHints.exactWindows(at:
  hold.begin, sceneEvents:, pointerLines:)` (replays real z order,
  interpolates moving rects); the frontmost window containing the hold point
  gives `TypingHold.windowID` (nil when none). Kept through `collapsed`.
  `following()` then only looks that id up in `sceneWindows` — no per-build
  containment / z logic (span `z` is not "order at pin begin").
- **Dragged window:** a drag shorter than `minStable` is one span whose rect is
  the union of positions, so the point moves only when a piece's rect has the
  anchor's size (within `jitter`); otherwise the point stays and the piece's
  rect is just the window. Test with real `sceneSpans` output of a drag.
- **`.field` runs:** the pin before the first burst uses the next hold's id,
  looked up through the whole pin (forwards and backwards), not resolved at the
  run start.
- **Splice:** recorded spans straddling a pin are split before/after; result
  ascending and non-overlapping (asserted in tests).
- **Coverage:** `showsWholeSource(view:) == true` (or no view) and the window
  covers ≥ `maxCoverage` → no window — same rule as `framingWindows`.
- **Behaviour change, intended:** with Text field + Window, long typing in a
  window makes it the block's home; time on the pointer's window becomes a trip.
- **Known limit:** the hold point is the field (Accessibility caret track),
  else the focusing click, else the pointer at typing start. Typing with no
  field data and no click within 10 s takes the pointer's window as before.
  The user's clip has caret data only for its first second; its later bursts
  use the focusing click, which lands in the field's window.
- Out of scope: caret samples do not move with a dragged window;
  `windowCoverMin` for a new range and the suggester still use pointer windows.

## Second scrutiny (2 independent reviewers) — final design

Supersedes the sections above where they conflict.

**Load (master time).** For each typing hold, `exactWindows(at: hold.begin)`
→ the frontmost window containing the hold point → `TypingHold.windowID` and
`TypingHold.anchorRect` (that window's rect at `hold.begin`). None → both nil.
Every place that rebuilds a hold (`pins` clipping, `.field` runs, `collapsed`)
copies the hold and changes only the times, so the id/anchor survive (tested).
Cost: one `exactWindows` per hold at load — fine for tens–hundreds of bursts.

**One helper** `AutoZoomConfig.following(blocks:raw:) -> (cursor, config)` is
the only entry, used by `AutoZoomTrack.build`, `ZoomBlockSummary.story` (after
collapse) and `StudioModel.shownZoomLevel`.
- For each pin with a window id: look the id up in `config.sceneWindows`
  **per piece** (holes only where the id really has no span); the piece's rect
  is the window; the point is offset by `piece.rect.origin − anchorRect.origin`
  when the sizes match within `WindowHints.jitter`, else it keeps the last
  offset; the point is always clamped into the piece's rect.
- Coverage: `viewSize` nil or `showsWholeSource(view:)` and the window covers
  ≥ `maxCoverage` of the source → no window for that piece.
- `config.windows`: recorded spans split at pin edges and removed inside pins
  with a window; field pieces inserted; ascending, non-overlapping (asserted).
  Pins without a window leave the recorded spans as they are (today's
  behaviour).
- `config.fieldSpans: [TimeSpan]` — where the window is the field's.

**Expander.** A segment inside `fieldSpans` is never a trip, whatever Show
says: it frames the field's window (marks `.window`, held). So Text field +
Window typing in a window that is not home shows the field (was: held on home
with the field clamped to its edge). Field segments still count toward home
(intended: long typing makes that window home).

**Story** keeps marking typing / last field over those stretches.

**Known limits (documented, not fixed):** a drag shorter than `minStable` is
one union span, so the frame catches up when the drag ends; the hold point
falls back to the focusing click or the pointer without Accessibility (and a
drag after the click drops the click); `windowUnderPointerAtPlayhead` (picker
"Use window under pointer") still offers the pointer's window; the suggester and
`windowCoverMin` still use pointer windows; with a big field window "make room"
fires less often; a transparent layer-0 overlay over the field could be picked.

**Tests:** id/anchor survive pins/collapse; dragged window (real `sceneSpans`
output) moves the point; id gap leaves a hole only there; size change keeps
the point inside; coverage rule full-frame vs cropped; splice invariants;
Text field + Window typing in a non-home window frames the field; story on a
cut timeline; user clip copy rendered.

## Implemented (2026-11-30)

- `TypingHold.windowID` / `anchorRect`, `TypingHold.over(_:_:)` (copy with new
  times) used by `pins`, `collapsed`.
- `TypingHolds.pins(holds:blocks:)` factored out; `zoomPath` = `pinned(raw, pins)`.
- `TypingHolds.withWindows(...)` at load (`StudioModel.loadOverlayData`).
- `AutoZoomConfig.following(blocks:raw:sourceSize:)` (TypingHolds.swift):
  cursor + `windows` spliced via `WindowHints.cutting(_:out:)` + `fieldSpans`.
  Used by `AutoZoomTrack.build`, `ZoomBlockSummary.story`, `shownZoomLevel`.
  A pin whose id has no scene span at all keeps the recorded windows; a pin
  with spans replaces the recorded ones over the whole pin (holes where the
  id has none, or the window is too big for a full-frame view).
- Expander: `Seg.field`; a field segment is framed like home and ends a trip;
  a trip that ends on a field segment does not "come back" (no `both` brief
  trip, home rect only from before).
- Picked windows (`windowIDs`) path unchanged.
- Tests: `TextFieldWindowTests` (12). 969 tests pass on Xcode and CLT.
- User clip copy, `.field` block 26–44 s with a range: 0.6–1.0× on the T3
  window (was 1.5× on the pointer's window); 40.9 s frames the moved input.

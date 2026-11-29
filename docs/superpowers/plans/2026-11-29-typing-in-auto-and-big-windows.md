# Typing inside auto blocks; big windows in cropped layouts (plan)

Baseline: branch `t3/smooth-auto-zoom-pan` at `3c90801` plus uncommitted
work (clip-to-crop option, `typingFocus` drag fix). Found on the user's clip
`Recording 2569-11-29 at 20.58.56` (9:16 template-free crop, key capture and
Accessibility on).

## Problems

1. **Typing makes separate "fixed spot" blocks.** `AutoZoomSuggester.suggest`
   cuts every typing burst (≥ `typingMin`) out of its run as a `mode: .manual`
   block held on the field (`run.holds` → `pieces` → `emit(hold:)`). On the
   timeline they look like hand-placed fixed spots between auto blocks; the user
   did not expect them. **User decision: no separate block — the auto (follow)
   block itself holds on the text field while typing.**
2. **A big window counts as no window.** `WindowHints.spans` drops a window
   covering ≥ 85 % of the source (`maxCoverage`). At 27.8 s a near-maximized
   window (1438×948 of 1512×982 pt, 92 %) vanished, the auto block had no
   window, and it followed the pointer at its fallback scale 1.5× — a tight
   zoom in a 9:16 crop although the window is far bigger than the picture.
   **User decision: in cropped layouts a big window counts; full-frame layouts
   unchanged.**

## 1. Typing holds inside follow blocks

- New pure value `TypingHold { begin, end, point (source px) }` and
  `AutoZoomConfig.typingHolds: [TypingHold]` (track timeline), collapsed by
  `AutoZoomConfig.collapsed(cuts:)` like `caretTracks` (span via
  `TimelineCut.span`, dropped when fully cut).
- New pure builder `AutoZoomSuggester.typingHolds(activity:cursorSamples:
  caretTracks:windows:sourceSize:viewSize:scale:typingMin:clickWindow:)` on the
  master timeline. Same choice as today's per-burst hold, factored out of
  `suggest` so both share it:
  - matched caret track that `shouldFollowCaret` → no hold (caret spans already
    follow it);
  - matched caret with a field → field centre;
  - else `typingFocus` (focusing click unless a drag came after it, else the
    pointer).
  Bursts shorter than `typingMin` → no hold.
- `AutoZoomTrack.build` `cursor(_:caretSpans:)`: after the caret check and
  before the pointer, inside a typing hold (and not in `windowOnly`, same as
  carets) the followed point is the hold point. Pointer holds / bounds clamp it
  as today. Manual (spot) blocks are untouched.
- `StudioModel.zoomTrackConfig` fills `typingHolds` from `zoomActivity`,
  `cursorSamples`, `zoomCaretTracks`, framing windows, view size; the scale used
  for `shouldFollowCaret` is the config's default scale (as the suggester's
  estimate does without a fixed scale).
- `AutoZoomSuggester.suggest`: typing items no longer become holds — `run.holds`
  stays empty, so a run emits only follow/auto pieces; typing still extends the
  run and still sets `made.typing`. `boundedHold`/`typingScale` and the `.manual`
  `emit` branch become dead and are removed. `merge`'s typing-block special
  case (`g.mode == .manual && replaced?.auto != nil`) goes too.
- Existing projects keep their stored manual typing blocks until Auto zoom is
  run again (no migration — they are ordinary blocks the user may have edited).

## 2. Big windows in cropped layouts

- `WindowHints.spans(... maxCoverage: Double = maxCoverage)` passed to
  `usable`/`usableRect`.
- `StudioModel` keeps `zoomWindowsAll` (spans with `maxCoverage: .infinity`)
  next to `zoomWindows`; both snapshotted/collapsed in `withCollapsedTimeline`.
- `framingWindows(view:)`: the picture at 1× (`viewSize` in source px) covers
  less than `maxCoverage` of the source → `zoomWindowsAll`, else `zoomWindows`.
  Used for `AutoZoomConfig.windows`, the suggester, `windowCoverMin`
  (inspector "fit window" min), the story's window count and the picked-window
  hit test.
- Why the threshold: the 85 % rule exists because a window filling the picture
  bounds nothing; when the picture is a crop much smaller than the source the
  window is bigger than the picture and very much bounds/sizes it.

## Tests

- `typingHolds`: field centre, caret-follow → none, drag after click → pointer,
  short burst → none, collapsed across a cut.
- Track: a follow block with a typing hold away from the pointer frames the
  hold point during the burst and the pointer after it.
- Suggester: typing burst inside a run → no `.manual` block; `made.typing` true;
  existing suggester tests updated where they asserted typing blocks.
- WindowHints: 92 % window kept with `.infinity`, dropped by default.
- Model-level choice: cropped 9:16 view → large window present; original
  aspect → absent.
- Rendered frames from a copy of the user's clip: 27.8 s zooms out to the
  window (within 0.5–3), 33–41 s no spot blocks after re-running Auto zoom and
  the frame sits on the field being typed in (40.4 s on the moved T3 input).
- Xcode + CLT `swift test`.

## Scrutiny outcome (independent reviewer) — applied

- **Blocker, cuts:** holds are built once at load (master time) and kept in
  `zoomTypingHolds`, snapshotted/collapsed in `withCollapsedTimeline` with the
  other hints — never rebuilt inside `zoomTrackConfig`.
- **Blocker, window logic followed the raw pointer:** instead of a branch in
  `cursor()`, the pointer path auto zoom follows (`zoomFollowSamples` =
  `TypingHolds.followPath`) sits on the hold point during each hold, and that
  path feeds `expand`, the planner, the story and the inspector level. The
  drawn cursor keeps the raw samples.
- **Caret-scale mismatch:** every burst gets a hold; a followed caret still wins
  in `cursor()` (checked first), so the builder needs no view/scale/windows.
- **Story:** new `ZoomPhase.Kind.typing` ("On the text field (typing)").
- **"Cropped" test:** clamped area of the 1× view vs the source
  (`WindowHints.showsWholeSource`). This covers the user's case — a *zoomed fit*
  ("9:16 with template" at cropZoom 0.45), where `cropRectInSource` is nil — and
  also a framing window, consistent with the reasoning (the picture is smaller
  than the recording). Plain full-frame / widest fit: unchanged.
- Legacy clips: `sceneSpansFromPointer` now reads the all-windows list.
- Removed with the typing blocks: `fixedScale`, `defaultScale`, `typingMin`,
  `typingClickWindow` on `AutoZoomSuggestConfig`, `boundedHold`, `typingScale`,
  the `.manual` emit branch and `merge`'s typing special case.

Verified on a copy of the user's clip after re-running Auto zoom: 3 auto blocks,
no spot blocks; 27.8–30 s "On the window · 0.50×" (was pointer 1.5×); typing at
33 / 36.7 / 40.4 s reads "On the text field (typing)" and the frame sits on the
field being typed in (40.4 s on the moved input).

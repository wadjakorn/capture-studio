# Zoom "Show" as checkboxes, with a Text field option (plan)

Baseline: branch `t3/smooth-auto-zoom-pan` at `3b564a4` (typing holds inside
auto blocks: every follow block holds on the text field while typing, through
the shared `zoomFollowSamples` path).

## User request and decisions (2026-11-29)

"I want a typing/input option in Show", then: replace the dropdown with
checkboxes — Text field / Window / Pointer — so these all exist:

- Text field
- Text field + Pointer
- Text field + Window
- Text field + Window + Pointer (today's behaviour)

(and the same without Text field). Answers to follow-up questions:

1. **Window + Pointer** has a sub-choice "When the pointer leaves the window:
   Follow it if it stays out (= today's *Decide for me*, default) / Keep both in
   the picture (= today's *Window and pointer*)".
2. **A fixed spot** moves to a switch at the top: `Follow | A fixed spot`.
   Checkboxes show only for Follow; at least one must stay ticked.
3. **Text field alone**: between typing bursts the frame stays on the last
   field typed in (before the first burst: the next one). A block with no
   typing in it follows the pointer, and the panel says why.

## Model

- `ZoomShow` gains `case field` — "the text field only". Older builds decode an
  unknown raw value as `.auto` (existing tolerant decoder), acceptable.
- `ZoomBlock.followsTyping: Bool?` — nil = true. Encoded only when false.
  Meaningless for `.field` (implied true) and for manual blocks (kept for when
  the block follows again, like `show`).
- Checkbox state (derived, not stored):
  - Text field = `show == .field || followsTyping != false`
  - Window = `show ∈ {.window, .auto, .both}`
  - Pointer = `show ∈ {.pointer, .auto, .both}`
- Ticks → stored values:
  - W+P → `.auto` or `.both` (keep whichever the block had, else `.auto`)
  - W → `.window`, P → `.pointer`, only T → `.field`
  - `followsTyping = T ? nil : false` (for `.field` always nil)
- `EditState.zoomDefaultFollowsTyping: Bool?` next to `zoomDefaultShow`,
  saved/loaded the same way; "Use for all" with `.show` copies both
  (`ZoomTimeline.applyingFollowSettings`, `applySelectedZoomFollowSettingsToAll`,
  new hand-added blocks). Auto zoom: generated blocks take the defaults; the
  suggester's `merge` keeps a replaced block's `followsTyping` with its `show`.

## Path the zoom follows (replaces the global `zoomFollowSamples`)

New pure `TypingHolds.zoomPath(raw:holds:blocks:) -> [CursorSample]`, built
from the current blocks every time it is needed (cheap, linear) on whatever
timeline the inputs are on — `cursorSamples`, `zoomTypingHolds`, `zoomBlocks`
are all collapsed by `withCollapsedTimeline`, so the stored
`zoomFollowSamples` and its snapshot/collapse go away.

- Pins = list of `(begin, end, point)`:
  - follow blocks with Text field on and `show != .field`: each typing hold
    clipped to the block;
  - `.field` blocks with ≥ 1 hold inside: contiguous pins covering the whole
    block — `[block.begin, h2.begin) → h1`, `[h2.begin, h3.begin) → h2`, …,
    last to `block.end`;
  - Text field off, manual blocks, `.field` without holds: none (raw pointer).
- Output: raw samples outside every pin, plus two samples per pin (at `begin`
  and `end − 1 ms`, the point, the cursor name of the raw sample there), sorted.
  Independent of whether raw samples fall inside a pin (today's
  `followPath` drops a hold with no raw sample in it).
- `followPath` stays as the per-hold core (or is replaced by this).
- Used everywhere `zoomFollowSamples` is today: `AutoZoomTrack.build` (preview,
  export, `seedManualFocus`), `ZoomAutoScaler.expand` in `shownZoomLevel`,
  `ZoomBlockSummary.story`. The drawn cursor keeps raw samples.

## Expander / track

- `ZoomAutoScaler.expands`: `.field` counts like `.pointer` (expands only with
  a zoom range); `expandGroup` treats `.field` as `.pointer`. Pieces inherit
  `followsTyping` (they copy the block).
- `AutoZoomTrack`: caret spans only for follow blocks with
  `followsTyping != false` (`.field` → on). Text field off = no caret follow,
  no typing hold: the block ignores typing entirely.

## Story ("In this block")

- `ZoomBlockSummary.story`: typing marks only for blocks with Text field on.
  `.field` blocks: holds marked `.typing` ("On the text field (typing)"),
  stretches between bursts marked new `ZoomPhase.Kind.field` ("On the last
  text field").
- `config.typingHolds` stays the full list; the summary filters by the block.

## Inspector (Show section)

```
Show  [ Follow | A fixed spot ]
  ☑ Text field
  ☑ Window
  ☑ Pointer
     When the pointer leaves the window:
     (•) Follow it if it stays out
     ( ) Keep both in the picture
  note: plain description of the combination
  Windows: … (picker row, as today, for .window / .both)
```

- `Follow | A fixed spot`: segmented picker; Fixed spot → `setZoomMode(.manual)`
  (pins `show` as today); Follow → `.follow`.
- Each checkbox `Toggle(.checkbox)`; the only ticked one is disabled (help:
  "Keep at least one ticked"). Window disabled without window data (today's
  "needs a recording made with this version" reason). Text field: enabled
  always; when the clip has no typing data the existing typing note explains.
- `.field` block without typing inside: note "No typing in this block, so it
  follows the pointer."
- Notes per combination (one sentence each), replacing `showHelp`.
- Model API: `selectedZoomShows: (field: Bool, window: Bool, pointer: Bool)`,
  `setZoomShows(field:window:pointer:)`, `selectedZoomKeepsBoth: Bool`,
  `setZoomKeepsBoth(_:)`, `selectedZoomFollows`/`setZoomFollows(_:)`; remove
  `ZoomShowChoice`/`setZoomShowChoice`. One undo step each.
- Timeline lane symbol: `.field` → `character.cursor.ibeam`.

## Tests

- `ZoomShow`/`ZoomBlock` codable: `.field` round-trips; `followsTyping` false
  round-trips, nil omitted; old JSON decodes nil.
- `zoomPath`: Text field on → pinned in the hold; off → raw; `.field` block →
  pinned the whole block (last field between bursts, next before the first);
  `.field` without holds → raw; hold with no raw sample inside still pins;
  manual block → raw.
- Checkbox mapping (pure helper `ZoomShowTicks` in EditState or the model):
  every tick combination → `(show, followsTyping)` and back; W+P keeps `.both`.
- `expands`: `.field` without range → false.
- Apply to all copies `followsTyping` with `.show`.
- Summary: Text field off → no `.typing` phase; `.field` → `.typing` +
  `.field` phases.
- Xcode + CLT `swift test`; render a copy of the user's clip with a `.field`
  block and with Text field off to check frames.

## Scrutiny outcome (independent reviewer) — applied

- **Blocker, timeline:** no model-level path. `AutoZoomTrack.build` and
  `ZoomBlockSummary.story` compute `zoomPath(raw:holds:blocks:)` themselves from
  the inputs they get, after any collapse (`config.typingHolds` is collapsed by
  `AutoZoomConfig.collapsed`). StudioModel passes raw `cursorSamples`;
  `shownZoomLevel` builds the path explicitly for its direct `expand` call.
  `zoomFollowSamples` and its snapshot go away.
- **Blocker, story carets:** the summary's caret pass and typing pass are
  skipped for a block with Text field off.
- `ZoomBlock.effectiveFollowsTyping` (`show == .field || followsTyping != false`)
  used everywhere; setting `.field` clears `followsTyping`.
- `.field` pins are built over runs of touching `.field` blocks so a split
  changes nothing; holds that overlap a block are clipped to it.
- All exhaustive `ZoomShow` switches handle `.field`; `expands` excludes it.
- Every `selectedZoomShowChoice` use in the inspector is replaced; the
  apply-to-all row describes the ticked combination.
- Suggester config gets `followsTyping`; StudioModel sets it from the default.
- Clips without window data: Window shows unticked (disabled), stored
  `.auto`/`.both` read as Pointer.
- Known, accepted: a Text-field-only block with a zoom range sizes to the
  window recorded under the pointer, not the field's window. The timeline icon
  does not show "Text field off".

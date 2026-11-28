# Auto Zoom & Inspectors — Autonomous End-to-End Plan (0b → 5)

Baseline: `05cdfbe` on `t3/smooth-auto-zoom-pan` (**0a** opt-in key press capture is shipped, tested on Xcode + CLT, and user-verified).

Status: **Scrutinised & revised (2026-11-29)** — all 7 blockers, 5 major gaps, and 6 minor findings from the independent scrutiny have been folded into the spec below. Ready for unattended execution.

## Operating Model (Zero-Human Run, Single Final Review)

This plan executes all remaining parts (**0b → 1 → 2 → 3 → 4 → 5**) sequentially with **no mid-run human pauses**, stopping only at the very end with a consolidated **Review Pack** so the user can inspect everything in one sitting.

### Non-negotiable autonomous rails
1. **Branch & commit hygiene:** One clean commit per part on `t3/smooth-auto-zoom-pan`. Never push, never rewrite history, never leave scratch build directories (e.g. `.build-clt`) inside the repo.
2. **Git-clean review artifacts:** All rendered verification PNGs, the Part 4 contact sheet, and the Review Pack live under **`.superpowers/review/`** (already in `.gitignore`), so binary PNGs never pollute `git status` or git history. Only text specs (such as Part 3's `docs/superpowers/specs/2026-11-29-inspectors-ux-audit.md`) are committed.
3. **Never mutate real user recordings:** Real `.capturestudio` bundles in `~/Movies/Capture Studio/` are read-only inputs. Any frame rendering, analysis, or synthetic-track injection runs on a temporary copy under `/tmp`.
4. **Dual-toolchain verification per part:**
   - `swift test` (Xcode toolchain)
   - `DEVELOPER_DIR=/Library/Developer/CommandLineTools swift test --scratch-path /tmp/cs-clt-build` (CLT toolchain — catches missing `@MainActor` / `nonisolated` / Sendable / SDK drift)
5. **Rendered-frame verification per rendering part (1, 2, 4B, 5):** Render actual PNG frames through `StudioCompositor` / `AVAssetImageGenerator` (with `requestedTimeToleranceBefore = .zero` and `requestedTimeToleranceAfter = .zero` for exact timestamps!) from copies of real recordings, inspect every PNG visually, and save them into `.superpowers/review/`.
6. **Independent code review per part:** After each part's tests & frames pass, run a read-only review subagent on `git diff` to catch math, concurrency, migration, preview/export parity, or CLT issues. Fix all P0/P1 findings before committing.
7. **Honest boundary on OS permissions (Part 5):** An unattended agent cannot click macOS TCC prompts or modify System Settings, and must never bypass macOS access controls. Part 5 ships full production code, unit tests, and rendered-frame verification via synthetic `elements.jsonl`, then places live Accessibility grant testing + real-app Electron/Safari checks on the final human checklist.
8. **Locked defaults (already agreed in `2026-11-29-zoom-next-steps.md`):**
   - Part 1 cover-crop below 1×: **option (a)** — reveal cropped-away source before background shows.
   - Part 3 UX audit: **design document only** — zero code changes to other inspectors until the user approves.
   - Part 4 Step B: **gated by an explicit autonomous Go/No-Go rule** after inspecting the Step A contact sheet and precision numbers.
   - Part 5 opt-in toggle location: **Recorder popup** (alongside "Record key presses"), off by default, never prompts during arming or recording.

### Execution Order & Dependencies

```
0b (all-window scene log + shared AutoZoomConfig.collapsed helper)
  ├─► 1 (zoom out below 1×)          [independent of 0b, low risk, clears ≥1 assumptions early]
  ├─► 2 (pick the window)            [uses 0b's scene windows + 1's scale range]
  ├─► 3 (other inspectors UX audit)  [design-only doc; zero code risk]
  ├─► 4 (fit what appears: A → gate → B) [uses 0b's window-appearances + 3c changes]
  └─► 5 (3b opt-in Accessibility)    [largest surface; builds on 0a, 1, 2, 4]
        └─► Final build (dist/CaptureStudio.app) + Review Pack (.superpowers/review/)
```

---

## Part 0b — Record Every Window on Screen (Additive Scene Log)

### Goal
`WindowTracker` already fetches the full front-to-back on-screen window list via `CGWindowListCopyWindowInfo` at 10 Hz (+ 120 ms after clicks) and discards everything except the one window under the pointer. Extend it to also record appear / move / disappear + z-order of **every ordinary/panel window touching the captured area** — still **no titles, no owning app names/bundle IDs** — so Part 2 can offer windows the pointer never rested on and Part 4 gets exact rectangles for dialogs, sheets, and toasts.

### Data Format & Backward Compatibility (`Sources/CaptureStudio/ProjectBundle/Windows.swift`)
Keep `windows.jsonl` single-file and **100% additive** with non-colliding keys so legacy `WindowLine` decoders safely skip scene events via `try?`:
- Existing pointer-window lines remain unchanged:
  `{"t":1.25,"id":4821,"x":120,"y":80,"w":1440,"h":900}` (and `id: 0` for none).
- New scene-event lines (`SceneWindowEvent`) use non-colliding keys:
  - Appear: `{"t":1.25,"ev":"a","wid":4821,"z":0,"r":[120,80,1440,900]}` (optional `"l":3` only when `layer != 0`)
  - Move/resize: `{"t":3.10,"ev":"m","wid":4821,"r":[200,80,1440,900]}`
  - Disappear: `{"t":8.00,"ev":"d","wid":4821}`
  - Z-order change: **one compact order line** `{"t":4.50,"ev":"z","order":[4821,5102,...]}` emitted only when the relative front-to-back order of tracked windows changes (avoids emitting up to 24 per-window lines on a single click!).
- `WindowsCodec.decodeLines(_:)` continues returning only `[WindowLine]` (pointer-window lines); new `WindowsCodec.decodeAll(_:)` parses both `(pointer: [WindowLine], scene: [SceneWindowEvent])` in one pass.

### Filtering & Noise Control (`Sources/CaptureStudio/Recorder/WindowTracker.swift`)
- Pure `ActiveWindow.visibleWindows(_ candidates:, captured:, ownPID:, contentIDs:)`:
  - `layer` in `0...8` (`0` = ordinary windows; up to `kCGModalPanelWindowLevel = 8` for floating panels, sheets, and dialogs; excludes menu bar, Dock, status items, popups, and screen overlays).
  - `alpha > 0`, `width >= ActiveWindow.minSide`, `height >= ActiveWindow.minSide`, `frame.intersects(captured)`.
  - Skip Capture Studio's own windows unless in `contentIDs` (`CaptureContentWindows`).
  - Cap at top `maxTrackedWindows = 24` front-to-back touching `captured`.
- Pure `WindowSceneLog`:
  - Tracks active map `[wid: (frame, layer)]` + ordered `[wid]` list.
  - Deadband: ignore move/resize deltas `< 2 pt` on all 4 edges.
  - Cadence: emit scene diff at **4 Hz** (every 2–3 ticks of the 10 Hz timer, plus on click+120 ms) while keeping pointer-window at 10 Hz.
  - `WindowTracker.stopAndWrite`: write whenever `!pointerLines.isEmpty || !sceneEvents.isEmpty`, merge-sorting both streams by `t` before encoding.
  - File growth budget: steady state = 0 B/s; active drag = ~280 B/s; 10-minute recording adds ~5–30 KB.

### Pure Reader & Shared Cut-Collapsing (`WindowHints.swift`, `AutoZoom.swift`, `StudioModel.swift`, `ZoomBlockSummary.swift`)
- `SceneWindowSpan`: `{ id: Int, begin: Double, end: Double, rect: CGRect, z: Int, layer: Int }` (source pixels, clipped to source).
- `WindowHints.sceneSpans(events:display:sourceSize:duration:layers:minStable:)`:
  - Parameterized defaults: `layers: ClosedRange<Int> = 0...0`, `minStable: Double = WindowHints.minStable` (`1.0 s`) for Part 2; Part 4 calls with `layers: 0...8, minStable: 0.6`.
  - **Never split a window's geometry span on a `z`-only change** (update `z` metadata without resetting stability duration, preventing steady windows from fragmenting when another window rises/falls).
  - Fallback: when `events` is empty (older recordings), synthesize `SceneWindowSpan` from existing `WindowSpan` (`zoomWindows`) so Parts 2 & 4 still function on legacy recordings where applicable.
- **Shared cut-collapsing helper (fixes B6 up front for ALL parts!):**
  - Add pure `AutoZoomConfig.collapsed(cuts:)` collapsing `windows`, `sceneWindows`, `reveals`, `appearances` (Part 4), `clickedControls` / `caretTracks` (Part 5), and `discontinuities` in **one place**.
  - Both `StudioModel.withCollapsedTimeline` (used by preview + `Exporter`) AND `ZoomBlockSummary.story` call `AutoZoomConfig.collapsed(cuts:)` so playback, export, and `"In this block"` can **never** drift on trimmed/cut recordings.
  - Update `StudioModel`:
    - Load `sceneWindows` alongside `zoomWindows`; clear `sceneWindows = []` in `loadOverlayData`'s early-return guard (`StudioModel.swift:829`).
    - `hasWindowData`: `!zoomWindows.isEmpty || !sceneWindows.isEmpty`.
    - Expand `ZoomStoryKey` to include `sceneWindows.count`, `appearances.count`, `elements.count`, `zoomDefaultOverflow`, `zoomDefaultSensitivity`, and canvas/view geometry (`viewSize`, `contentRect`).

### Verification (0b)
- Unit tests in `Tests/CaptureStudioTests/WindowSceneTests.swift`:
  - Mixed pointer + scene codec round-trip; legacy `WindowsCodec.decodeLines` ignores all scene lines.
  - `WindowSceneLog`: appear/move/compact-z/disappear diffing, 2 pt deadband, 24-window cap, own-chrome filtering, `z`-only changes do NOT split geometry spans.
  - `WindowHints.sceneSpans`: `layers` & `minStable` parameterization, cut collapsing via `AutoZoomConfig.collapsed(cuts:)`, fallback from legacy `WindowSpan`.
  - Simulated 10-minute workspace churn stays well under 100 KB and runs in milliseconds.
- Xcode + CLT `swift test`, independent code review.

---

## Part 1 — Zoom Out Below 1× (Down to 0.5×)

### Goal
Allow both fixed zoom blocks and auto-zoom ranges to zoom out down to **0.5×** (default generated range stays 1.5–3.0×; cover-crop layouts use option **(a)**: reveal cropped-away recording before background).

### Exact Code Changes
1. **Scale constants & every `>= 1` clamp site:**
   - Add `ZoomBlock.minScale = 0.5` and `ZoomBlock.maxScale = 6.0` in `EditState.swift`.
   - Update `ZoomAutoScale.scaleLimits = 0.5...6.0` (fix stale comment "Above 1").
   - Replace `max(1, ...)` / `>= 1` with `ZoomBlock.minScale` at EVERY site:
     - `AutoZoom.swift`: `geometry(_:)` (`hold`), `blendedTarget(_:)` (`tgt`)
     - `ZoomAutoScaler.swift`: `expandGroup` (`level`)
     - `ZoomBlockSummary.swift`: `story(of:)` (`level`)
     - `AutoZoomSuggester.swift`: `boundedHold` (`s >= ZoomBlock.minScale`, line 297) and `typingScale` (lines 314–321, shared with `ZoomAutoScaler` — see #5 below)
     - `StudioModel.swift`: `setZoomScale`, `shownZoomLevel`, `setZoomRangeEnabled`
     - `ZoomCanvasOverlay.swift`: drag `scale`
2. **One identity rule, one place (`CameraCompositor.swift`):**
   - `CanvasZoom.isIdentity`:
     `abs(scale - 1) <= 1e-4 && hypot(target.x - focus.x, target.y - focus.y) <= 1e-4`
   - Extract one shared helper `StudioCompositor.canvasZoom(for:layout:)` used by BOTH `startRequest` (`magnify` + `shapeTimeline` ride) AND `StudioCompositor.canvasZoom(at:track:layout:)`.
   - `magnify` takes `CanvasZoom` directly and early-returns only when `zoom.isIdentity`.
3. **Continuous `recenterTarget` across 1× (`CameraCompositor.swift:785-798`):**
   - When `covers` is true (drop the `scale >= 1` split):
     ```swift
     if covers {
         return lower <= upper ? min(max(eased, lower), upper) : (lower + upper) / 2
     }
     ```
   - Continuous across both `scale = 1.0` and the band-inversion scale (`region / content`, including off-centre framing windows) at any fixed weight `0...1`.
4. **Weight = 0 exception & dip below 1× (`AutoZoom.swift`, `ZoomAutoScaler.swift`, `ZoomShotPlanner.swift`):**
   - `ZoomAutoScaler.Expansion` records `expandedBlockIDs: Set<UUID>` (non-persisted, keeping `ZoomBlock` Codable unchanged).
   - A run skips recentering (`weight = 0`) ONLY when **every** block in the run is NOT in `expandedBlockIDs` AND has `abs(target - 1) <= 1e-4`.
   - Dip safety: `dipRatio` returns `1` whenever `hold <= dipFloor`; `dipped = target > ZoomShotPlanner.dipFloor ? max(ZoomShotPlanner.dipFloor, target * dip) : target` so `target <= 1.1` (including `< 1`) is never pulled up or distorted.
5. **Shared scaler fit rule below 1× (`ZoomAutoScaler.swift` + `AutoZoomSuggester.swift`):**
   - Extract pure `ZoomAutoScaler.bareFit(subject:view:)` and `ZoomAutoScaler.fitScale(subject:view:range:)`:
     ```swift
     bare   = min(view.width / subject.width, view.height / subject.height)
     padded = room * bare
     raw    = padded < 1 ? min(1, bare) : padded
     scale  = clamp(floor05(raw), range.min, range.max)
     ```
   - `fits(_ subject:)` uses **`bare * ZoomShotPlanner.holdFill >= auto.min - 1e-9`** directly (fixes B7: does NOT divide `rawFit` by `room`!).
   - `AutoZoomSuggester.typingScale` calls the same `ZoomAutoScaler.fitScale` helper so typing blocks never disagree with surrounding auto pieces below 1×.
6. **UI & Overlays:**
   - `ZoomInspector.swift`:
     - Fixed zoom slider `0.5...6` with snap to `1.0` within `±0.03`.
     - Shared scale formatter (`%.2f×` when `scale < 1 - 1e-4`, `%.1f×` at `≥ 1`) used in fixed readout, range readout, AND `phaseLine` (`line 178`).
     - `RangeSlider` uses `ZoomAutoScale.scaleLimits` (`0.5...6.0`; step `0.05` already lands cleanly on `1.00`).
   - `StudioModel.swift`: `seedManualFocus` checks `abs(sampled.scale - 1) > 1e-4 || sampled.weight > 1e-4`.
   - `ZoomCanvasOverlay.swift`: hide reticle when the picture cannot be panned on either axis (i.e. `!model.selectedZoomOverflow` and both `content` axes at `scale` fail to exceed the framing region — covers both full-canvas `< 1×` and framing-window cases accurately); when visible at `< 1×` (overflow or framing window), use `max(ZoomBlock.minScale, model.selectedZoomScale)`.
7. **Update existing tests asserting old `scale <= 1.0001` / `1.1` clamp:**
   - `CanvasZoomTests.swift`, `ZoomRampContinuityTests.swift`, `RecenterTargetTests.swift`, `AutoZoomTrackTests.swift`, `DynamicZoomTests.swift` (`line 58`).

### Verification (1)
- Unit tests:
  - Sweep `scale` `1.2 → 0.5` at fixed weights `0, 0.25, 0.5, 1.0` in cover, fit, and off-centre framing-window layouts → assert continuity (no jump at `1.0` or band inversion) and centred content at hold.
  - `CanvasZoom.map` below 1× (shapes + overlays stay aligned with shrunken video).
  - `bareFit`, `fitScale`, `fits` below 1× (no `1 / 0.86` inflation), and `AutoZoomSuggester.typingScale` parity.
  - `dip` leaves `target < 1` untouched; `1.0×` user-only run has `weight = 0`; touching `1.0×` + `2.0×` and expanded auto pieces at `1.0×` recentre smoothly.
- Rendered frames (on copy of real recording, saved to `.superpowers/review/part1-*.png` & visually inspected):
  1. `0.6×` block in **cover** (16:9 and 9:16), **fit** (letterbox with blur bg), and **framing-window** layouts — check no transparent fringe, picture centred, clean background.
  2. `0.6×` block with a **mask/blur shape + cursor** — verify exact alignment.
  3. Frame-by-frame ramp `1.5× → 0.7×` crossing `1.0×` (exact zero-tolerance `AVAssetImageGenerator`) — verify smooth motion, zero jump.
- Xcode + CLT `swift test`, independent code review.

---

## Part 2 — Pick the Window on the Canvas (and Under Pointer)

### Goal
Let the user explicitly choose which recorded window a `.window` or `.both` follow block stays with, including windows from 0b that the pointer never rested on.

### Model & Serialization (`EditState.swift`, `ZoomTimeline.swift`, `AutoZoomSuggester.swift`)
- Add `var windowID: Int?` to `ZoomBlock` (optional, backward-compatible; `<= 0` normalized to `nil` on decode and in setters).
- `ZoomTimeline.split`: both halves inherit `windowID`.
- `ZoomTimeline.applyingFollowSettings(of:toAll:)`: **does NOT copy `windowID`**.
- `AutoZoomSuggester.merge` (`AutoZoomSuggester.swift:413-417`): preserve `b.windowID = r.windowID` on follow blocks unconditionally during single-block `Redo`.

### Scaler & Planner Semantics (`ZoomAutoScaler.swift`, fixes B1 & M2)
- `windowID` joins the touching-block grouping key (`sorted[j + 1].windowID == b.windowID`).
- Per-block reporting on `ZoomAutoScaler.Expansion`:
  - `var homeWindowID: [UUID: Int] = [:]` (resolved home window ID per original block UUID)
  - `var pickedWindowMissing: Set<UUID> = []` (original block UUIDs whose `windowID` never appeared in `[g0, g1)`)
- **Correct picked-window expansion (fixes B1!):**
  - Keep `segs` as pointer-over-window (`config.windows`).
  - When `first.windowID` is set (`pickedID > 0`):
    - Collect `pickedSpans` = intervals of `pickedID` in `config.sceneWindows` (falling back to `config.windows`) clipped to `[g0, g1)`.
    - If `pickedSpans` is empty: record every block ID in `group` into `out.pickedWindowMissing` and run the standard automatic `home` logic unchanged.
    - If `pickedSpans` is non-empty: set `home = pickedID`. Partition `[g0, g1)` by **both** `pickedSpans` and `segs`:
      - Sub-stretches where `pickedID` is **present** (`pickedRect` exists):
        - If pointer is inside `pickedID` (or `segs` has `id == pickedID`): emit `held` with `pickedRect`, phase `.window`.
        - If pointer is **outside** `pickedID`:
          - `show == .window`: emit `held` **AND** `out.pointerHolds` with `pickedRect` (clamping pointer into `pickedRect` guarantees `ZoomShotPlanner.centre`'s `near.intersects(path)` succeeds even if the pointer never touched `pickedID`!), phase `.holdWindow`, scale `fit(pickedRect)`.
          - `show == .both`: compute `union = pickedRect.union(pointerBox)` directly from `pickedRect` (no dependency on `homeBefore`/`comesBack`!), check `fits(union)` → hold both (`.both`) or fall back to `.pointer` at `auto.min` (`wideTrip`).
      - Sub-stretches where `pickedID` is **absent** (e.g. window opened mid-block or closed early): fall back to normal `segs`/pointer handling for that sub-stretch (do not freeze on a nonexistent window).

### Preview-Only Zoom Suspension & Coordinate Mapping (`StudioModel.swift`, `CameraCompositor.swift`, `StudioWindow.swift`, `ZoomWindowPickerOverlay.swift`, fixes B2 & M2)
- **Export-safe composition (`StudioModel.swift`):**
  - Add `forExport: Bool = false` to `buildVideoComposition` / `buildCompositorComposition`:
    - Suspend `overlay.autoZoom = []` ONLY when `!forExport && isPickingZoomWindow`.
    - Mutate `self.zoomMappingSource` ONLY when `!forExport` (also fixes the pre-existing bug where export overwrote preview's `zoomMappingSource`!).
  - Entering/exiting `isPickingZoomWindow` triggers **`rerenderPausedFrame()`** so a paused preview immediately un-zooms / re-zooms without requiring the user to scrub!
  - Cancel `isPickingZoomWindow` cleanly in `export(...)`, `deselectAll()`, `selectZoomBlock(...)`, `setZoomShowChoice(...)`, `removeZoomBlock(...)`, and `applyHistorySnapshot(...)`.
- **Exact coordinate mapping (`CameraCompositor.swift`):**
  - Expose pure `StudioCompositor.sourceRectToCanvas(_ rect: CGRect, layout: CompositorLayout) -> CGRect` using `screenPlacement(layout)` so cover-crop (9:16/1:1/4:5), fit-template, and original layouts all align to the pixel.
  - Passive outline maps through `sourceRectToCanvas` → `canvasZoomAtPlayhead.map` → `aspectFitRect`; active picker maps through `sourceRectToCanvas` → `aspectFitRect` (since zoom is suspended while picking).
- **Inspector (`ZoomInspector.swift`):**
  - Under **Show**, shown ONLY when `choice` is `.window` or `.both`:
    - Unpicked: `Window: Chosen for you` + **`Pick on canvas…`** + **`Use window under pointer here`** (disabled unless playhead is inside the selected block AND a window exists under the pointer at `currentTime`).
    - Picked: `Window: Picked` (plus orange note when `pickedWindowMissing` contains `block.id`: `"That window is not on screen in this block — using the automatic choice."`) + **`Pick another…`** + **`Clear`**.
- **Canvas Overlay (`ZoomWindowPickerOverlay.swift` & `StudioWindow.swift`):**
  - Passive home-window dashed outline (`allowsHitTesting(false)`) when a `.window`/`.both` block is selected and playhead is inside it.
  - Active picker layer sits **above** `TextSelectHitLayer`, `ShapeSelectHitLayer`, `CameraSelectHitLayer`, `CameraPipOverlay`, and `CropPanOverlay` (directly under `CanvasEventCatcher`):
    - Draws windows at playhead (crisp border, hover highlight) and windows seen elsewhere in the block (dimmed outline).
    - Pure hit-tester `WindowPickerHitTest.pick(at:windowsAtPlayhead:otherWindows:)` checks current windows front-to-back (`z` ascending) before dimmed windows.
  - `Esc` handler (`StudioWindow.swift:95`): `if model.isPickingZoomWindow { model.cancelPickingZoomWindow() } else { model.deselectAll() }`.

### Verification (2)
- Unit tests in `Tests/CaptureStudioTests/WindowPickTests.swift`:
  - `ZoomAutoScaler` + `AutoZoomTrack`: picked window that pointer **never** touched stays framed on that window for `.window` (verifying `pointerHolds` + `ZoomShotPlanner` centre stays inside picked window!) and zooms out to union for `.both`.
  - Picked window absent for part of block vs whole block (`pickedWindowMissing` keyed per UUID).
  - Grouping key, `split`, `applyingFollowSettings`, `Redo` (`AutoZoomSuggester.merge`), `windowID <= 0` rejection.
  - `sourceRectToCanvas` across original, 9:16 cover-crop, and fit-template layouts.
  - `WindowPickerHitTest` front-to-back priority (current before dimmed).
  - `buildVideoComposition(forExport: true)` never suspends zoom when `isPickingZoomWindow == true`.
- Rendered frames (copy of real 2-window recording, saved to `.superpowers/review/part2-*.png` & visually inspected):
  - Same block with Window A picked vs Window B picked (including a moment where the pointer is over Window B while Window A is picked).
- Xcode + CLT `swift test`, independent code review.

---

## Part 3 — Other Inspectors UX Audit (Design Only, Zero Code Changes)

### Goal
Audit every other inspector against the 4 Zoom Inspector clarity rules (order = order of work; hide what doesn't apply; disable with reason + way out; plain names).

### Deliverable
Read in full: `CaptionsInspector.swift` (Text + Subtitles), `CameraInspector.swift`, `FrameInspector.swift`, `ShapeInspector.swift`, `AudioInspector.swift`, `CursorInspector.swift`, `InspectorPlaceholder.swift`, and `InspectorRail.swift` (including the double-padding inconsistency where `InspectorRail` adds `.padding(14)` while most panels add a second `.padding(14–18)` and `AudioInspector` adds none).

Write **`docs/superpowers/specs/2026-11-29-inspectors-ux-audit.md`** (most-confusing panel first, before/after layout sketches, concrete file:line citations). **Zero Swift code edits.**

---

## Part 4 — Fit What Appears on Its Own (Measure First → Gated Step B)

### Goal
Frame meaningful UI things that appear *without* a click (dialog, sheet, toast, loaded result) — by zooming a range block **out** only, never zooming in or creating new blocks — without chasing spinners, video playback, typing echo, or hover effects.

### Step A — Measure First (Throwaway Harness in `/tmp`, Zero Product Code)
Evaluate ALL real recordings in `~/Movies/Capture Studio/` with `screen.mp4` + `events.jsonl`:
1. **Per-recording inventory:** Report duration, whether `keyCapture`/key events exist (flag clips without key data), whether `windows.jsonl` exists.
2. **Candidate extraction (fixes B3!):**
   - **Source 1 — Window appearances (from 0b scene log):** New windows (`ev == "a"`, `layer` in `0...8`, `minStable = 0.6 s`) that appear `> 1.0 s` after any mouse-down, cover `2%–60%` of source, and don't recur `>= 3` times at the same overlapping place within `±10 s`.
   - **Source 2 — In-page frame-diff appearances (from `changes.json`):** Change events NOT within `1.0 s` after a mouse-down, filtered by:
     - Dense (`density >= 0.3`), not whole-screen (`coverage < 0.6`), meaningful size (`max(w, h) >= 0.08`).
     - **Short appearance transition + settled after (fixes inverted `t1 - t0 >= 0.25` bug!):** Transition duration `t1 - t0 <= 1.0` (explicitly **allowing `t1 == t0` single-frame pop-ins**!) AND **no** overlapping change event at the same box within `(t1, t1 + 0.4]` (rejects 1-frame flickers/flashes while keeping instantaneous static toasts/dialogs/loaded panels!).
     - Exclusions: during mouse-down-to-up drags, within `0.5 s` of any scroll burst, during typing bursts, and adjacent to the pointer (within `5%` of source width during `[t0, t1]` → hover effects).
     - Recurrence rule: allow **1** appear/disappear pair (`<= 2` overlapping events within `±10 s`); reject `>= 3` overlapping events within `±10 s` (spinners, blinking indicators, video).
3. **Output to `.superpowers/review/`:**
   - Contact sheet PNG `.superpowers/review/part4-appearances-contact-sheet.png` showing both **Accepted** (green) and **Rejected** (red + reason) tiles with exact-time frames (`zero` tolerance), labeled with: `recording | t | W×H% | ACCEPTED/REJECTED(reason) | WOULD ACT @ 1.5–3.0×?`
   - Quantitative report `.superpowers/review/part4-measurement-report.md`.

### Autonomous Go / No-Go Gate (Fixes B3)
Inspect the contact sheet PNG via `read_file`:
- **Gate 1 (Window appearances from 0b):** Exact window-server geometry → **GO** unless synthetic/unit checks uncover a flaw.
- **Gate 2 (In-page frame-diff appearances):**
  - Classify EVERY accepted tile visually as **True UI appearance** vs **Noise**.
  - **GO for frame-diff** ONLY if:
    1. Precision across **ALL accepted candidates** is **≥ 60%**, AND
    2. There are **≥ 2** genuine `WOULD ACT @ 1.5–3.0×` hits.
  - Otherwise **NO-GO for frame-diff**: document the exact counts + contact sheet in `.superpowers/review/part4-measurement-report.md`, and in Step B ship **window appearances only** (high precision, zero frame-diff noise).

### Step B — Product Implementation (Only for Gates that Passed)
- `Appearance` (`t0`, `t1`, `rect`, `source: .window | .change`) + pure `ContentHints.appearances(...)` (collapsed via `AutoZoomConfig.collapsed(cuts:)`).
- Wire into `ZoomAutoScaler`: zoom-out only (`lower(...)`), ignored when `show == .window`; hold duration `min(t1 - t0, maxAppearanceHold)` (with `maxAppearanceHold = 4.0 s` and minimum hold `2.0 s` for instant pop-ins) so neither a 5 s dialog is cut short nor a 60 s window locks the whole block zoomed out.
- `ZoomAutoScale`: add `var fitAppearances: Bool = false` (tolerant decode defaulting to `false`), and **explicitly update** `ZoomAutoScale.CodingKeys`/`encode`/`decode` AND both rebuild sites in `StudioModel.swift` (`setZoomAuto` line 1501 and `setZoomRangeEnabled` line 1542 — fixes M3!).
- `ZoomInspector`: second toggle under **Zoom → A range**: `"Make room for things that appear"`, off by default.
  - Enable/disable rule depends on which gates shipped:
    - If Gate 1 only (window appearances): requires `hasSceneWindowData` (does NOT demand `"Analyse video"`!).
    - If Gate 1 + Gate 2: enabled whenever `hasSceneWindowData || hasContentAnalysis`; disabled with `"Analyse video"` only when neither exists, plus a subtle note `"Works best when key presses were recorded"` when clip has no key data.
- `ZoomBlockSummary`: report `"Made room for something that appeared at m:ss"` in `"In this block"`.
- Rendered-frame verification: render frames at an appearance timestamp with `fitAppearances` off vs on into `.superpowers/review/part4-*.png` and inspect visually.
- Xcode + CLT `swift test`, independent code review.

---

## Part 5 — 3b: Opt-In Accessibility (Clicked Control, Focused Field, Text Caret)

### Goal
Optional Accessibility collection (off by default) recording **only AX role names and rectangles** of clicked controls, focused text fields, and text carets — never text, titles, labels, values, or secure fields — so Auto Zoom frames clicked controls cleanly and follows the text caret line-by-line while typing in large editors.

### Privacy & Permission Architecture
1. **`Sources/CaptureStudio/Recorder/AccessibilityCapture.swift`** (mirroring 0a's `KeyCapture.swift`):
   - `ElementCapture: String, Codable, Equatable, Sendable` → `.off | .noPermission | .on`, persisted in `meta.json` as optional `elementCapture: String?` (`nil` for camera-main / legacy clips).
   - `AccessibilityPermission`:
     - `status()` uses `AXIsProcessTrusted()` + `AppSettings.accessibilityRequested` (`.granted`, `.notDetermined`, `.denied`).
     - `request()` calls `AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt" as CFString: true] as CFDictionary)` (string literal key avoids Swift 6 CLT strict-concurrency issues on `kAXTrustedCheckOptionPrompt`!) — **ONLY** from the Recorder popup opt-in toggle / Allow button, never during arming or recording.
     - `openSettings()` calls `request()` first if not granted, then opens `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility`.
   - `AppSettings.recordElements` (default `false`), `AppSettings.accessibilityRequested` (default `false`).
   - **Recorder popup (`RecorderMenuView.swift`):** Right below "Record key presses" (hidden for camera-main):
     - Toggle: **"Record clicked controls & text cursor"** (off by default).
     - Visible caption: `"Saves only the type and position of clicked controls and the text cursor — never any text or window titles — so zoom can follow what you click and where you type."`
     - When ticked & not granted: orange note `"Needs Accessibility — recording works without it, but control and text-cursor positions are not saved."` + `Allow…` button.
     - Never enables key recording (0a's gate stays independent).

2. **Bundle Format (`Sources/CaptureStudio/ProjectBundle/Elements.swift`):**
   - Optional file `elements.jsonl` (`ProjectBundle.elementsURL`).
   - `ElementLine` has ONLY `t`, `k` (`click | focus | caret`), optional `role` (AX role string), `x, y, w, h` — compile-time absence of any text/title/label/value fields!
   - `ElementsCodec`: tolerant `decodeLines` (skips malformed lines; missing file = empty).

3. **Recorder Collector (`Sources/CaptureStudio/Recorder/ElementTracker.swift`, fixes B5 & M4):**
   - Starts ONLY when `ElementCapture.mode(wanted:permission:cameraMain:) == .on`.
   - Dedicated serial background queue (`qos: .utility`) + `OSAllocatedUnfairLock` busy-drop guard (drops overlapping triggers; never blocks main thread or 60 Hz pointer sampler).
   - Set `AXUIElementSetMessagingTimeout(..., 0.1)` on **BOTH** `systemWide` AND every retrieved `app` / `focusedElement` / `clickedElement` handle!
   - **Coordinate space:** `AXPosition` / `AXBoundsForRange` on macOS are already in global CG screen points (top-left origin of primary display — exact same space as `events.jsonl` and `windows.jsonl`, mapped via `CursorOverlay.sourcePoint`!).
   - **Privacy guard (fixes B5):** Immediately skip any element whose `kAXRoleAttribute == "AXSecureTextField"` or `kAXSubroleAttribute == "AXSecureTextField"` (so caret X-positions never leak password length). Also skip Capture Studio's own non-content windows (`ownPID` not in `contentIDs`).
   - **Triggers & geometry rules:**
     - Mouse-down: `AXUIElementCopyElementAtPosition` → `role`, `position`, `size` → log `"click"` when `w > 0 && h > 0`, intersects `captured`, and covers `< 85%` of `captured`.
     - 5 Hz focus & caret polling (works even when "Record key presses" is OFF!):
       - Read `kAXFocusedUIElementAttribute` → if editable text role (`AXTextField`, `AXTextArea`, `AXComboBox`, `AXWebArea`), log `"focus"` on ≥ 2 pt change (`w > 0 && h > 0`, intersects `captured`).
       - Read `kAXSelectedTextRangeAttribute` → `kAXBoundsForRangeParameterizedAttribute` → **Caret-specific validation (fixes B5!):** require `rect.height > 0` and `captured.contains(CGPoint(x: rect.midX, y: rect.midY))`, store `w = max(rect.width, 1)` (because native AppKit/TextKit/WebKit carets report `width == 0`!), emit on ≥ 2 pt change.
   - **Lifecycle:** Cancel `elementTracker` in **ALL 3** `RecordingSession` cleanup paths (`tearDownArmed`, `stop` missing-state guard, `stop` catch block), matching `windowTracker`.
   - **Chromium/Electron note:** Do not set `AXEnhancedUserInterface`/`AXManualAccessibility`; note honestly that `AXUIElementCopyAttributeValue` IPC may still lazily enable Chromium's accessibility tree, so Electron app smoothness is explicitly verified on the final human checklist.

4. **Pure Studio Hints, Caret Track & Suggester Integration (`ElementHints.swift`, `AutoZoom.swift`, `AutoZoomSuggester.swift`, `ZoomAutoScaler.swift`, `ZoomBlockSummary.swift`, `ZoomInspector.swift`, fixes B4, B6, M4):**
   - `ElementHints` (pure, unit-tested, collapsed via `AutoZoomConfig.collapsed(cuts:)`):
     - `clickedControls(lines:display:sourceSize:) -> [ClickedControl]`
     - `caretTracks(lines:display:sourceSize:duration:) -> [CaretTrack]` (contiguous stretches where caret moves ≥ 3 times with gaps ≤ 1.5 s, carrying `span`, optional `field: CGRect`, and `samples: [CursorSample]`).
     - `typingSpansFromElements(...)`: augments `ZoomActivity.typing` when `events.jsonl` has no key lines.
   - **`AutoZoomSuggester` integration (fixes B4!):**
     - Pass `caretTracks` into `AutoZoomSuggester.suggest`:
       - When a typing burst overlaps a `CaretTrack` whose focused `field` is **larger than 70% of the view** (on either axis at the run's scale): leave **`item.hold = nil`** so the typing stretch stays a **`.follow`** block that rides the caret `PositionTrack`!
       - When a typing burst overlaps a `CaretTrack` with a **small** focused `field` (fits inside 70% of the view): aim `item.hold` at the **focused field's centre** (instead of the last click within 10 s), bounded to the window if applicable.
   - **Substitute-position caret track (fixes M4 whip-back & dynamic scale!):**
     - Pass raw `caretTracks: [CaretTrack]` on `AutoZoomConfig`.
     - Inside `AutoZoomTrack.appendRun` (after `ZoomAutoScaler.expand`, so each piece's exact `geo.half` / view size is known!), evaluate per piece whether a covering `CaretTrack`'s `field` exceeds `70%` of `2 * geo.half` (on either axis) and `show != .window`.
     - **No whip-back on pause:** Hold the last caret position past `track.span.end` until the mouse pointer actually moves (`> 1%` of source width) or clicks, or the block/run ends — so pausing mid-sentence never whips the camera back to a parked corner cursor!
     - Use the same shared helper in `ZoomBlockSummary.story` to emit `ZoomPhase.Kind.caret` → `"Following the text cursor"`.
   - **Clicked controls (fixes M4 `reveals.isEmpty` bug!):**
     - Enter `ZoomAutoScaler` like reveals (**zoom-out only** to fit control + click; ignored for `show == .window`).
     - Join `AutoZoomTrack.appendRun`'s `leanTarget` with priority `element > change`, updating `AutoZoom.swift:328` guard to `reveals.isEmpty && clickedControls.isEmpty`.
   - **`ZoomInspector.keyNote` / `sources`:** When a clip has caret-derived typing data (Accessibility on, keys off), do NOT say `"Auto zoom works from clicks alone"`.

### Verification (5)
- Unit tests in `Tests/CaptureStudioTests/ElementCaptureTests.swift` and `Tests/CaptureStudioTests/ElementHintsTests.swift`:
  - `ElementCapture.mode` matrix; `ElementLine`/`ElementsCodec` round-trip & zero text/title fields; `AXSecureTextField` rejection; `width == 0` caret acceptance.
  - `ElementHints`: clicked controls, caret tracks, typing detection without key events, cut collapsing via `AutoZoomConfig.collapsed(cuts:)`.
  - `AutoZoomSuggester`: large-field typing stays `.follow`; small-field typing aims `.manual` hold at focused field centre.
  - `AutoZoomTrack`: caret substitute-position follows caret line-by-line while pointer stays parked in corner, holds last caret without whip-back until pointer moves/clicks; clicked control leans even when `reveals.isEmpty`; `"The window"` ignores controls & caret; empty `elements.jsonl` yields bit-for-bit identical output to before.
- Rendered frames (copy of real recording + synthetic `elements.jsonl`, saved to `.superpowers/review/part5-*.png` & visually inspected):
  - Frames 1–3: caret moving down lines in a large editor while pointer sits idle in top-right → camera pans smoothly down with the caret.
  - Frame 4: click on a wide `AXButton` → frame leans/zooms out to include the entire control.
- Xcode + CLT `swift test`, independent code review.

---

## Final Consolidation & Human Review Pack

After Part 5 passes all tests and code review:
1. Run full `swift test` (Xcode) + `DEVELOPER_DIR=/Library/Developer/CommandLineTools swift test --scratch-path /tmp/cs-clt-build` (CLT).
2. Build `dist/CaptureStudio.app` via `scripts/build-app.sh debug` (verify codesign).
3. Write **`.superpowers/review/2026-11-29-review-pack.md`** summarizing:
   - Every commit hash + summary (`0b`, `1`, `2`, `3`, `4`, `5`).
   - Test totals (Xcode + CLT) & independent review findings fixed per part.
   - Clickable paths to every rendered verification PNG (`.superpowers/review/part1-*.png`, `part2-*.png`, `part4-*.png`, `part5-*.png`).
   - Part 4 Go/No-Go measurement table & decision rationale.
   - Link to Part 3 UX audit (`docs/superpowers/specs/2026-11-29-inspectors-ux-audit.md`).
   - **5-minute Manual Verification Checklist** (ONLY things requiring human eyes / OS clicks):
     1. Eyeball rendered PNGs & Part 4 contact sheet.
     2. Read Part 3 UX audit and pick which inspector reworks to green-light.
     3. In `dist/CaptureStudio.app`: test picking a window on canvas (Part 2) and zooming out below 1× (Part 1).
     4. Optional: tick **Record clicked controls & text cursor** in recorder popup, grant Accessibility, record typing in an editor (including an Electron app like VS Code / T3 Code to confirm zero lag), and inspect `elements.jsonl` to confirm zero text/titles were stored.

---

## Scrutiny Outcome (2026-11-29)

Independent adversarial review against the live codebase (`05cdfbe`). Initial verdict: **Fix-then-run** — **7 blockers**, **5 major architectural gaps**, and **6 minor items** found; **all resolved and folded into the plan above**:

### Blockers resolved
- **B1 (Part 2 — Picked window ignored when pointer never rested on it):** Faking `segs` as `isHome` skipped `pointerHolds` (causing `ZoomShotPlanner.centre`'s `near.intersects(path)` to drop the window bound) and skipped `.both` union math. *Fixed:* keep `segs` as pointer-window, extract `pickedSpans` from `sceneWindows`, and emit `held` + `pointerHolds` (`.window`) or direct `pickedRect.union(pointerBox)` (`.both`).
- **B2 (Part 2 — Preview vs Export composition + paused repaint):** `previewVideoComposition` does not exist (`buildVideoComposition` serves both preview & export, and mutates `zoomMappingSource` unconditionally), and `applyVideoComposition()` does not repaint a paused frame. *Fixed:* add `forExport: Bool = false`, suspend zoom & update `zoomMappingSource` only when `!forExport`, repaint via `rerenderPausedFrame()`, and cancel picking mode on export/selection/undo changes.
- **B3 (Part 4 — Inverted `t1 - t0 >= 0.25` filter):** In `ChangeGrouper`, instantaneous static toasts/dialogs have `t1 - t0 == 0` while spinners/video have `t1 - t0 >= 0.25`. *Fixed:* filter for short transitions (`t1 - t0 <= 1.0`, including `0`) + settled after (`no overlapping change within 0.4 s`), and require ≥ 60% precision across **all** accepted candidates in Gate 2.
- **B4 (Part 5 — `AutoZoomSuggester` turned typing ≥ 1 s into `.manual` blocks):** Static `.manual` blocks never run `ZoomShotPlanner` / caret override. *Fixed:* pass `caretTracks` into `AutoZoomSuggester` so large-field typing stays `.follow` and small-field typing aims its `.manual` hold at the focused field centre.
- **B5 (Part 5 — `width == 0` macOS AX carets + password privacy):** `AXBoundsForRange` returns `width == 0` for carets, which fails `CGRect.intersects`; also must exclude `AXSecureTextField`. *Fixed:* validate carets by `height > 0` + midpoint containment + `w = max(width, 1)`, and skip `AXSecureTextField` role/subrole.
- **B6 (Parts 0b/2/4/5 — Duplicate cut-collapsing in `ZoomBlockSummary.story` & stale `ZoomStoryKey`):** *Fixed:* single shared `AutoZoomConfig.collapsed(cuts:)` called by both `StudioModel.withCollapsedTimeline` and `ZoomBlockSummary.story`, plus expanded `ZoomStoryKey`.
- **B7 (Part 1 — `ZoomAutoScaler.fits` 1.163× inflation + missed `AutoZoomSuggester` sites):** Dividing `rawFit` by `room` after dropping `room` below 1× inflated `fits`; `typingScale` and `boundedHold` still assumed `>= 1`. *Fixed:* shared `bareFit` / `fitScale` helpers and `s >= ZoomBlock.minScale`.

### Major & minor gaps resolved
- **M1 (0b):** Single compact `"z"` order line (never splits geometry spans); parameterized `sceneSpans(layers:minStable:)`; `stopAndWrite` & `hasWindowData` updated.
- **M2 (2):** Shared `StudioCompositor.sourceRectToCanvas` mapping for cover-crop/fit layouts; `Esc` cancels picking before deselecting; picker ZStack priority above hit/crop layers; per-block UUID `homeWindowID`/`pickedWindowMissing`; gate `"Use window under pointer here"` on playhead inside block.
- **M3 (4):** Update both `StudioModel` `ZoomAutoScale` rebuild sites + `CodingKeys` so `fitAppearances` isn't silently reset; gate toggle enablement on whichever source shipped; cap appearance hold (`2–4 s`).
- **M4 (5):** Hold last caret until pointer moves/clicks (no whip-back); evaluate 70%-of-view check inside `AutoZoomTrack.appendRun`; fix `reveals.isEmpty` lean guard so clicked controls lean without video analysis; per-element AX timeout + Swift 6 safe prompt key; cancel `elementTracker` in all 3 `RecordingSession` cleanup paths; update `ZoomInspector.keyNote`.
- **M5 (Rails):** Save PNGs + Review Pack in `.superpowers/review/` (gitignored), not `docs/superpowers/review/`.
- **Minor:** Shared scale formatter in `ZoomInspector.phaseLine`, `DynamicZoomTests.swift:58`, accurate framing-window reticle hiding, `AutoZoomSuggester.merge` unconditional `windowID`, `InspectorRail` double-padding check in Part 3, zero-tolerance `AVAssetImageGenerator` timestamps.

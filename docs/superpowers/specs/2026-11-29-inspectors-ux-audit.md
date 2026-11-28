# Other Inspectors — UX Audit (Design Only)

Baseline: `48f7a04` (`t3/smooth-auto-zoom-pan`).
Scope: **Design audit only — zero UI code changes** until the user approves which panels to rework.

## The Four Clarity Rules (established by the Zoom Inspector)

1. **Order = order of the work** (top-to-bottom matches what the user decides first).
2. **What does not apply is not shown** (hide irrelevant controls rather than leaving live no-ops or dead rows).
3. **What cannot work yet is disabled with the reason and the way out beside it** (never tooltip-only silent disables).
4. **Plain names** (consistent typography, no internal jargon, no duplicate labels, clear units).

---

## Cross-Panel Structural Issue (`InspectorRail.swift`)

- **Double padding (`InspectorRail.swift:32`):** `ScrollView { panel.padding(14) }` already pads every panel by `14 pt`, yet 6 of 8 panels add a *second* outer `.padding(14...18)` (`FrameInspector:88`, `CursorInspector:31`, `CameraInspector:153`, `CaptionsInspector.TextSection:141-143`, `CaptionsInspector.SubtitleSection:339-341`, `ShapeInspector:84-86`), leaving only ~236 pt of content width inside the 300 pt rail, while `AudioInspector` and `ZoomInspector` use the rail's 14 pt alone.
  - **Fix (shared):** Keep `.padding(14)` once in `InspectorRail` and remove duplicate outer padding from every individual inspector.
- **Inconsistent section headings:** `ZoomInspector` uses `Label(title, systemImage:)` in `.caption.weight(.semibold)`, `AudioInspector` uses ALL-CAPS (`SYSTEM AUDIO`, `MICROPHONE`), `FrameInspector`/`CursorInspector` use sentence-case plain `.caption`, and `CameraInspector`/`Text`/`Subtitles`/`Shape` have no section headings at all.
  - **Fix (shared):** One shared `inspectorHeading(_ title:, _ systemImage:)` helper in `InspectorShared.swift` across all panels.
- **"Soon" placeholder clutter:** 9 disabled `"Soon"` rows live across `AudioInspector` (4), `CursorInspector` (3), and `FrameInspector` (1), violating Rule 2 ("what does not apply is not shown") and making panels look half-broken. Recommend removing `"Soon"` mocks from shipping panels (or collapsing them behind a dev flag).

---

## Panels Ordered Most Confusing First

### 1. Subtitles (`CaptionsInspector.swift:184-359`)

**Dependencies:** Everything below the Import button requires `model.subtitles != nil`; style & offset edits require `model.subtitleState == .idle`.

**Rule violations:**
- **Rule 2 (severe):** When `model.subtitles == nil`, the panel STILL renders `"Applies to all subtitles"`, `"Time offset (s)"` (text field + stepper + `"Set from playhead"`), and **all 11 style controls** — enabled, not even disabled — where every drag/click is a silent no-op (`:233-337`).
- **Rule 1:** Bottom note `"Scrub to a subtitle, then drag it on the canvas to reposition."` (`:336`) duplicates and separates the `"Position on canvas"` toggle at `:225`.
- **Rule 4:**
  - `"Box width (wrap)"` (`:296`) vs Text panel's `"Box width"` (`:102`).
  - `Size` (`:291`) has no pixel readout or `±1 px` stepper (unlike Text's `textSizeRow` at `:152-179`).
  - `"Set from playhead"` (`:253`) doesn't explain *which* cue it aligns (first cue → playhead).

**Before / After:**
```text
BEFORE (no subtitles imported)           AFTER (no subtitles imported)
──────────────────────────────           ──────────────────────────────
[Import subtitles…]                      Subtitles
Applies to all subtitles                 [Import .srt file…]
──────────────────────────────           Import an .srt subtitle file to
Time offset (s)                          sync timing and style all cues.
[ 0.00 ] [-|+] [Set from playhead]
SRT made from raw video? ...             (All timing & style controls hidden
──────────────────────────────            until a subtitle track exists.)
[Helvetica ▾] [Semibold ▾] [L|C|R]
Size [──●──]  Box width (wrap) [──●──]   AFTER (subtitles imported)
Color [■] Background box [○]             ──────────────────────────────
Outline [──●──] Shadow [●]               1. Track
Scrub to a subtitle, then drag...        [Replace…] [Remove]   (42 cues)
                                         [●] Position on canvas
                                             Drag the box on the canvas.
                                         2. Timing
                                         Offset  [ 0.00 s ] [-|+]
                                         [Align first subtitle to playhead]
                                         3. Style (applies to all subtitles)
                                         Font · Weight · Align · Size (px ±)
                                         Line width · Color · Box · Outline · Shadow
```

---

### 2. Camera (`CameraInspector.swift:4-156`)

**Dependencies:** Style controls require `model.hasCameraTrack` and visible camera; `Layout` picker edits the selected layout block (or home layout when none); `Add move` requires `model.layoutAtPlayhead.cameraFloats`; `Add layout` requires `model.canAddLayoutBlock`.

**Rule violations:**
- **Rule 2 (severe):** Does not check `model.hasCameraTrack` — on screen-only recordings, the entire Zoom/Shape/Rotate/Aspect/Corner/Border/Shadow stack appears live and does nothing.
- **Rule 3 (severe):**
  - `Layout` picker (`:31`) is disabled whenever `selectedLayoutBlockID == nil` (even though `layoutBinding`'s setter at `:14` already supports `setHomeLayout`!), with **no visible reason or way out** (tooltip only).
  - `Add layout` (`:44`) and `Add move` (`:63`) disable silently with no inline explanation (e.g. `"Switch layout to Floating camera to add a move"`).
- **Rule 1 & 4:** Mixes **Timeline blocks** (Layout / Move) and **Camera appearance** (Zoom / Shape / Rotate / Border / Shadow) separated only by a raw `Divider()` with zero section headings. Two controls share the exact label `"Shadow"` (`:141` toggle + `:147` intensity slider).

**Before / After:**
```text
BEFORE                                   AFTER (no camera track)
──────                                   ───────────────────────
Layout [Main + Float ▾] (greyed out!)    No camera was recorded in this clip.
[Add layout] [-]                         (Only Layout section if layout blocks apply,
[Add move]   [-] (greyed out, no why)     or clear empty-state message.)
──────────────────────────────
Zoom [──●──]                             AFTER (camera track present)
[Rectangle | Circle]                     ────────────────────────────
[Rotate]                                 1. Layout (this block / default)
Aspect [16:9 ▾]                          [Main + Floating camera ▾] (always live!)
Corner radius [──●──]                    [Add layout block] [Delete]
Border [──●──]                           2. Camera moves
Shadow [●]                               [Add move at playhead] [Delete]
Shadow [──●──]  <-- duplicate label!     (If not floating: disabled + inline note
                                          "Only available when camera floats.")
                                         3. Camera look
                                         Zoom (1.0×) · Rotate · Shape
                                         (If Rectangle: Aspect · Corner radius)
                                         Border (+ color when > 0)
                                         Drop shadow [●] → Strength [──●──]
```

---

### 3. Text (`CaptionsInspector.swift:13-180`)

**Dependencies:** Editing caption text, z-order, delete, and all 10 style controls require `model.selectedTextBlock != nil`.

**Rule violations:**
- **Rule 2 & 3 (severe):** When no text block is selected (`block == nil`), all 10 style controls (`:67-139`) render **fully enabled** as silent no-ops, while the text editor is dimmed at 55% with no visible prompt telling the user to select or add a text block.
- **Rule 4:** Top row (`:21-42`) uses 4 unlabeled icons; the primary `"Add text"` action looks identical to z-order/delete icons.

**Before / After:**
```text
BEFORE (no text block selected)          AFTER (no text block selected)
───────────────────────────────          ──────────────────────────────
[+T] [↓] [↑] [🗑]                        [+ Add text at playhead]
[ dimmed empty text box ]                Select a text block on the canvas
───────────────────────────────          or timeline to edit its wording
[Helvetica ▾] [Semibold ▾] ...           and style.
(10 live-looking no-op controls!)        (Style controls hidden until selected.)

                                         AFTER (text block selected)
                                         ───────────────────────────
                                         Block 0:04 – 0:07   [↓] [↑] [🗑]
                                         1. Text
                                         [ Caption text box ]
                                         2. Style
                                         Font · Weight · Align · Size (px ±)
                                         Auto-wrap → Line width · Color
                                         Background box · Outline · Shadow
```

---

### 4. Frame (`FrameInspector.swift:8-155`)

**Dependencies:**
- `Pan video` + crop-zoom slider apply only when `model.cropPannable`.
- `Safe-area guide` applies only when `model.cropAspect == .nineBySixteenTemplate`.
- `Background` fill (`Black / Blur / Photo`) actually applies whenever `cropAspect.isFit` **OR** `frameEnabled` **OR** any zoom block uses overflow or scale `< 1×` (`StudioModel.swift:3079-3091`).

**Rule violations:**
- **Rule 2 (functional gap + clutter):**
  - `Background` (`:80`) is hidden whenever `!model.cropAspect.isFit` — even when **Framing window** is enabled or a block zooms out below `1×` / uses Keep centred! Users literally cannot change the background behind a framing window or `< 1×` zoom in Original 16:9.
  - `Pan video` (`:35-39`) and `Safe-area guide` (`:54-58`) stay visible while disabled in Original 16:9, with no visible reason.
  - `"Backdrop / Wallpaper / gradient (Soon)"` (`:84-86`) duplicates `"Background"` right above it as a dead placeholder.
- **Rule 4:** Crop-zoom slider (`:44-46`) has no text label or `1.0×` readout, and its binding is inverted (`1.2 - model.cropZoom`) with no indication which end zooms in vs out. Background button reads `"Fill"` (`:111`) instead of showing the current choice (`Black` / `Blur` / `Photo`).

**Before / After:**
```text
BEFORE (Original 16:9 + Framing ON)      AFTER (Original 16:9 + Framing ON)
───────────────────────────────────      ──────────────────────────────────
Aspect ratio: [Original ▾]               1. Aspect ratio
Reposition                               [Original ▾]
  Pan video [○] (disabled, no why)       (Reposition hidden when Original;
  Safe-area guide [○] (disabled!)         shown only when cropped/template;
Framing window                            Safe-area shown only for 9:16 Template)
  Enable framing window [●]              2. Framing window
  Show handles [●]                       [●] Mask video to a window
  [Reset to full center]                 [●] Show resize handles   [Reset]
Backdrop                                 3. Background
  Wallpaper / gradient [Soon]            (Shown whenever fit, framing window,
(NO Background Black/Blur/Photo           or <1× / overflow zoom reveals it!)
 controls visible at all!)               Fill: [Blur ▾]
                                         Blur amount [──●──]
```

---

### 5. Shape (`ShapeInspector.swift:4-89`)

**Dependencies:** Contextual panel (`InspectorContext.shape`, shown when a shape block is selected). `Blur style` + `Strength` apply only to `.blur`; `Fill` + `Outline` apply to `.rectangle`/`.ellipse`; `Corner radius` applies only to `.rectangle`.

**Rule violations:**
- **Rule 1 & 4:** Header has no block timestamp (`Block 0:04 – 0:07`, unlike Zoom); `"Kind"` (`:34`) is code jargon (use `"Shape"` or `"Type"`); sliders (`Strength`, `Fill opacity`, `Outline`, `Corner radius`) have no value readouts (`%` / `px`).
- **Rule 2:** No guard if `block == nil`.
- **Internal cleanliness:** Calls `styleSliderText` / `textColorRow` (text-named helpers in `InspectorShared.swift`).

**Before / After:**
```text
BEFORE                                   AFTER
──────                                   ─────
[↓] [↑] [🗑]                             Shape 0:04 – 0:07    [↓] [↑] [🗑]
──────────────────────                   1. Type
[Rectangle | Ellipse | Blur]             [Rectangle | Ellipse | Blur]
Fill opacity [──●──]                     2. Style
Outline [──●──]                          Fill opacity 40% [──●──] · Color [■]
Corner radius [──●──]                    Outline 4 px     [──●──] · Color [■]
                                         Corner radius    [──●──]
```

---

### 6. Cursor (`CursorInspector.swift:5-33`)

**Dependencies:** `Show cursor` requires `model.hasCursorData`; `Click feedback rings` requires `model.hasClickData` (and only makes sense alongside a screen recording).

**Rule violations:**
- **Rule 2 & 3:** Neither toggle checks `model.hasCursorData` / `model.hasClickData` — on camera-main recordings or clips missing `events.jsonl`, both switches appear interactive and do nothing.
- **Rule 2 (clutter):** 3 of the 5 rows in the entire panel are disabled `"Soon"` placeholders (`Size`, `Smoothing`, `Click style`).

**Before / After:**
```text
BEFORE (camera-main clip)                AFTER (camera-main clip)
─────────────────────────                ────────────────────────
Cursor                                   No pointer data in this recording
  Show cursor [●] (does nothing!)        (recorded from a camera, not a display).
  Click feedback rings [●] (no-op!)
Appearance                               AFTER (screen recording)
  Size [Soon] [──●──]                    ────────────────────────
  Smoothing [Soon] [──●──]               1. Pointer
  Click style [Soon] [Ring ▾]            [●] Show pointer
                                         [●] Highlight clicks (ring)
                                         (Disabled with reason if no clicks recorded;
                                          no "Soon" placeholders.)
```

---

### 7. Audio (`AudioInspector.swift:6-71`)

**Dependencies:** `SYSTEM AUDIO` requires `model.hasSystemAudioTrack`; `MICROPHONE` requires `model.hasMicTrack`.

**Rule violations:**
- **Rule 2:** On a silent clip (neither system audio nor mic recorded), the panel shows ONLY the disabled `"BACKGROUND AUDIO (Soon)"` block with zero message saying the recording has no audio tracks.
- **Rule 2 (clutter):** 4 of 6 controls are disabled `"Soon"` placeholders (`Improve microphone audio`, `Stereo mode`, genre picker, `Add background audio`).
- **Rule 4:** ALL-CAPS headers (`SYSTEM AUDIO`, `MICROPHONE`, `BACKGROUND AUDIO`) clash with every other inspector's sentence-case headers.

**Before / After:**
```text
BEFORE (no audio tracks)                 AFTER (no audio tracks)
────────────────────────                 ───────────────────────
BACKGROUND AUDIO [Soon]                  This recording has no audio tracks.
[Lo-Fi ▾] (disabled)
[Add background audio] [Soon]            AFTER (system + mic recorded)
                                         ─────────────────────────────
                                         1. System audio
                                         [🔊] ──●── 100%
                                         2. Microphone
                                         [🎤] ──●── 100%
                                         Boost up to 300% for quiet voice.
```

---

## Suggested Implementation Order (Post-Approval)

1. Shared chrome cleanup (`InspectorRail` single padding + shared `inspectorHeading` helper + decide whether to drop `"Soon"` mocks).
2. **Frame** (unlocks `Background` for Framing Window and `< 1×` zoom — immediate functional fix).
3. **Subtitles** & **Text** (fixes live no-op controls when nothing is imported/selected).
4. **Camera** (enables home-layout picking, separates Timeline vs Appearance, fixes duplicate `"Shadow"` label, handles screen-only clips).
5. **Cursor** & **Audio** & **Shape** (empty states + plain names + readouts).

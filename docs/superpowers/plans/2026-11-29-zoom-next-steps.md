# Auto zoom — what is left, in order (plan)

Baseline: `origin/main` = `4c260c4` (window-aware blocks, zoom range, zoom
panel rework, contained-ramp fix). This plan covers everything that was parked
and puts it in an order. Each part is small enough to ship on its own; each
ends with tests on Xcode and CLT, **rendered frames from a copy of a real
recording** (the check that found two bugs unit tests missed), and an
independent code review.

## Order and why

| # | Part | Size | Why here |
|---|---|---|---|
| 1 | Zoom out below 1× (to 0.5×) | S | Plan and scrutiny exist; only two things to settle |
| 2 | Pick the window on the canvas | M | Finishes "the user decides, the app proposes" for windows |
| 3 | Other inspectors: UX audit | S (design only) | Cheap, no engine risk; the user asked for the same clarity elsewhere |
| 4 | Fit what appears on its own | M, uncertain | Needs measuring on real recordings before any design is fixed |
| 5 | 3b — Accessibility (opt-in) | L | New permission, new recorder, largest surface; best last |

Decisions that are the user's are marked **Decide**. A default is given for
each so work is not blocked; the default is what gets built unless the user
says otherwise.

---

## 1. Zoom out below 1×

Existing plan: `2026-11-28-zoom-out-below-1x.md` (table of every `scale ≥ 1`
assumption, fit rule, scrutiny outcome). Changes to it:

- **Continuity across 1× (new, from the contained-ramp fix).**
  `recenterTarget` hard-clamps only when `covers && scale >= 1`. Drop the
  `scale >= 1` condition: with covering content the band is a single point
  (`focus`) at exactly 1× and inverts below it, where the existing midpoint
  branch centres the content; both sides meet at `focus`, so the hard rule is
  continuous through 1× at any weight. Test: sweep scale 1.2 → 0.8 at fixed
  weights 0, 0.5, 1 — no jump, in cover and framing-window layouts.
- **One identity rule** (the scrutiny blocker): `CanvasZoom.isIdentity` =
  `|scale − 1| ≤ 1e-4 && target == focus`, used by `magnify`, the render path
  and `canvasZoom()`.
- Sliders: 0.5…6 with a snap to 1.0 within ±0.03 (fixed slider and both range
  thumbs). `ZoomAutoScale.scaleLimits` 0.5…6. Auto zoom's default range stays
  1.5–3.0.
- The range fit rule below 1× drops the margin (never shrink the picture just
  to add a border), as already planned.

**Decide — cover-crop layouts** (a 9:16 crop of a 16:9 recording, contained):
zooming out below 1× either (a) brings the cropped-away recording back into
view before any background shows, or (b) shrinks the cropped picture with
background around it. **Default: (a)** — it is what the code does with no
extra work and is the useful one for vertical video (pull back to see the
whole window). (b) is a clip to the mapped crop rectangle, addable later.

Verify by rendered frames: a 0.6× block in a cover layout, a fit layout and a
framing-window layout; a mask shape and the pointer in the right place; a
block ramping 1.5 → 0.7 through 1× frame by frame.

## 2. Pick the window on the canvas

Today "the window" is the one the pointer spends the most time over in the
block. The user asked to be able to choose.

- Model: `ZoomBlock.windowID: Int?` (the recorded window number). nil = the
  app picks (today). `ZoomAutoScaler`: home = that id when it appears in the
  block's stretch, else as today.
- Panel: under Show, for "The window" / "Window and pointer" / "Decide for
  me", one row: `Window: Chosen for you ▾ / Pick on canvas…`. While picking,
  the canvas outlines every window seen during the block (from `zoomWindows`,
  at the playhead's time and — dimmed — at other times); a click chooses one;
  Esc cancels. The row then reads "Window: picked" with a clear button.
- "In this block" already says what the block stays with; add which window is
  home by drawing its outline on the canvas while the block is selected (no
  names exist to show — titles are never recorded).
- A picked window that never appears in the block (after the block is moved)
  falls back to the automatic choice and the row says so.

Tests: scaler honours the id; falls back when absent; split / apply-to-all
carry it (apply-to-all does **not** — a window is per block). Rendered frames:
a block spanning two windows, each picked in turn.

## 3. Other inspectors — UX audit (design only)

The four rules the zoom panel now follows: order = the order of the work;
what does not apply is not shown; what cannot work yet is disabled with the
reason and the way out beside it; plain names.

- For each panel (Frame, Cursor, Camera, Text, Shapes, Subtitles, Audio):
  list the controls, what each depends on, and where it breaks the rules.
- Output: one short document with a before/after sketch per panel, most
  confusing panel first (likely Subtitles — the largest — and Camera).
- **No code until the user has read it.** Implementation is then planned per
  panel.

## 4. Fit what appears on its own (measure first)

"Things that show up without a click" — a toast, a result that loads, a
dialog raised by the app. The change analysis already has every on-screen
change; the question is whether the meaningful ones can be told from noise
(video, spinners, animation, typing echo, scrolling).

- **Step A — measure, no product code.** A throwaway harness lists, for the
  user's recordings, the change events that are not within 1 s after a
  mouse-down, with candidates filtered by: dense, not whole-screen, at least
  ~8% of the view on one side, lasting, and *not recurring* (no other event
  overlapping the same place within ±10 s — the test that removes spinners
  and video). Render a contact sheet: each candidate's frame with its box.
- **Decide — go / no-go:** the user looks at the contact sheet. If the boxes
  are the things they would want framed, continue; if it is mostly noise,
  stop here and say so.
- **Step B — only on go.** `ContentHints.appearances` (pure), used exactly as
  a reveal is: it can only zoom a range block *out* to make room, and the
  frame may lean toward it; never a zoom-in, never a new block. A third
  checkbox under Zoom → A range: "Make room for things that appear", off by
  default, shown disabled until the video is analysed. "In this block" lists
  the moments it acted on.

## 5. 3b — Accessibility (opt-in)

As specified in `2026-11-27-content-aware-zoom-design.md` §3b, unchanged in
intent: an optional Accessibility permission, off by default, toggled from
Settings, never prompted during recording, never blocking one; records role
and rectangle only (clicked control, focused field, caret) to
`elements.jsonl`; queries off the main thread with a short timeout, dropped
when slow.

What changed since that spec was written, to fold in:

- Element rects enter through the machinery that now exists: a clicked
  control's rect joins what a range block fits (like a reveal: zoom-out only)
  and what the frame leans toward; "The window" ignores them.
- The caret: in a typing stretch inside a field larger than the view, the
  block keeps following with the **caret as the followed position** — the
  pointer-hold mechanism (`pointerHolds`) generalises to "follow this point
  instead of the pointer".
- "In this block" gains lines for it ("Following the text cursor").
- Panel: no new control for the common case; the permission row lives in
  Settings and in the existing permissions UI as optional.

Own plan and scrutiny before building (privacy review included): this part
is too large to plan in detail here.

---

## What this plan does not include

Custom scale curves; per-block "pin a shape to the canvas"; undo for content
analysis; tuning the frame-difference thresholds beyond what step 4A shows.

---

## Scrutiny outcome (2026-11-29)

Independent review against the code at `4c260c4`. These replace the text above
where they differ.

### New order

0a → 0b → 1 → 2 → 4 → 5, with 3 (audit, design only) alongside.

### 0a. Key presses: recorded only when the user ticks it (revised 2026-11-29)

**User's decision:** do not drop key recording. Keep it, but make it the
user's explicit choice before recording, and have the app ask for the
permission it needs.

What is true today: `EventTracker` registers a global key monitor on every
display recording and writes `keyCode` + modifiers for each key press into
`events.jsonl`. The app never asks for Input Monitoring; the monitor delivers
only if the user granted it by hand (or the app is Accessibility-trusted), and
then silently. The editor reads only the time and modifiers (typing bursts for
Auto zoom).

Change:

- **A checkbox in the recorder popup**, with the other sources:
  **Record key presses** — off by default, remembered (`AppSettings`). One
  line under it: "Saves which keys you press in the project file, so zoom can
  follow your typing. Stays on this Mac." Keys typed into password fields that
  use macOS secure input are not delivered to any app; anything else typed
  during the recording is saved — the line says so in the popup's help.
- **Off → no key monitor is registered at all.** Nothing about keys is
  written, whatever permissions the app happens to hold (this also closes the
  path where granting Accessibility for part 5 would start key delivery).
- **On → Input Monitoring is the permission asked for** (the one that gates
  key events; Accessibility is not needed for this and is not requested
  here). New `PermissionKind.inputMonitoring`: status from
  `IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)`, request with
  `IOHIDRequestAccess` when the box is first ticked, System Settings pane
  `Privacy_ListenEvent`. It is an **optional** row in the permission UI: it
  never blocks a recording and never appears in "fix before recording".
- Ticked but not granted: the row under the checkbox reads "Needs Input
  Monitoring" with an Open Settings button; recording goes ahead without keys.
- `meta.json` gains an optional `keysRecorded: Bool` (additive; `DisplayInfo`
  untouched), so the editor can say *why* there is no typing data: "Key
  presses were not recorded for this clip" beside Auto zoom, instead of
  silently making no typing blocks.
- Existing recordings are untouched. Users who had granted Input Monitoring by
  hand stop getting keys recorded until they tick the box — say so in the
  release note.

**Decide:** one checkbox (keys or nothing) as above, or three levels — Off /
*When I type* (times and modifiers only, enough for zoom) / *Which keys*
(codes too, for a future key-press overlay). Default: one checkbox, since no
feature uses the codes yet and a second level can be added when one does.

Tests (pure parts): the setting gates monitor registration (a seam around
`EventTracker.start(recordKeys:)`), permission status mapping, `meta.json`
round trip with and without the field, Auto zoom's "no key data" reason.
Manual, needs the user: the system prompt appears once on first tick; a
recording with the box off has no `key` lines; with it on and granted, it has.

### 0b. Record every window, not only the one under the pointer (new)

The tracker already fetches the whole on-screen window list each sample and
keeps one. Log appear / move / disappear of every ordinary window touching the
captured area (number, frame, front-to-back order — still no title, no app).
Recorder data cannot be added to a recording afterwards, so this goes before
the parts that need it: part 2 can then offer windows the pointer never rested
on, and part 4 gets exact rectangles for dialogs, sheets and toasts (they are
windows). New lines are additive; the existing "window under the pointer"
lines stay as they are. Own short plan (file growth, sampling cost) before
building.

### 1. Zoom out below 1× — fix-then-ship

- **Blocker:** dropping `scale >= 1` as written pins the shrunken picture to
  the top-left (the clamp of an inverted band returns its upper end before the
  midpoint line is reached: content = region = 0…1000, focus 300, 0.5× → the
  picture at 0…500 instead of 250…750). Correct rule: `covers` → band valid ?
  clamp(eased) : midpoint. Checked continuous through 1× at any weight.
- Tests sweep down to 0.5× (a framing-window band inverts at region ÷ content,
  not at 1×) and assert the picture is centred at the hold; plus a
  `CanvasZoom.map` test below 1× for the editor overlays that rendered frames
  cannot check.
- `≥ 1` sites added after the earlier table: `shownZoomLevel`,
  `setZoomRangeEnabled`, the "In this block" story (`max(1, …)`). Pieces of an
  expanded block need a marker so "always recentre at exactly 1×" can be told
  from a user's 1× block.
- Snap to 1.0 is needed on the fixed slider only; `isIdentity` uses an
  epsilon; zoom labels show two decimals below 1×.
- **Decide — cover-crop layouts, restated honestly:** in a 9:16 crop of a
  16:9 recording, zooming out shows background bars top and bottom at any
  scale below 1× whichever option is chosen; option (a) additionally lets the
  cropped-away sides slide in (at the 0.5× floor: half the recording's width,
  not all of it). And only a *fixed* level reaches below 1× there — a zoom
  range never asks for it, because what it fits is clipped to the crop.
  Default stays (a).

### 2. Choosing the window — rework, in two steps

- **Now:** one button under Show for "The window" / "Window and pointer":
  **Use the window under the pointer here** (like "Centre on the pointer
  here"). With today's data only windows the pointer rested on are known, so
  this has the same power as picking on the canvas at a fraction of the cost.
- **After 0b:** picking on the canvas, with the zoom suspended while picking.
- Either way: `windowID` joins the grouping key of touching blocks; "Redo"
  keeps it; id 0 is never accepted; the expansion reports which window is home
  so it can be outlined; not offered for "Decide for me" (a pick changes
  almost nothing there).

### 3. Other inspectors — ship as planned (design only, alongside)

### 4. What appears on its own — rework of step A

- The "not recurring" filter as written rejects the very thing it is for (a
  toast appears and disappears in the same place: two overlapping events).
  Allow one appear/disappear pair; reject at three or more.
- Exclude changes while a mouse button is held (drags), within 0.5 s of a
  scroll, during key bursts, and next to the pointer (hover effects).
- The contact sheet shows rejected candidates too, and a column "would act
  with a 1.5–3.0 range" — a corner toast plus the window does not fit at
  1.5×, so many accepted boxes would do nothing.
- After 0b, windows that appear (dialogs, sheets, toasts) come from the
  recorder with exact rectangles; the frame difference only has to cover
  things that load inside a page.

### 5. Accessibility — fix-then-ship, own plan

- Depends on 0a (key presses are then never recorded unless ticked, whatever permissions are held). With keys off and Accessibility on, typing is detected from focus / caret lines instead.
- "Caret as the followed position" does not fit `pointerHolds` (one fixed
  rectangle per span, clamping the pointer): it needs its own substitute-
  position track.
- To measure before committing: querying a Chromium / Electron app over
  Accessibility switches on its accessibility tree, which may make the
  recorded app slower.

---

## Second scrutiny (2026-11-29, after the 0a revision)

Verdict: 0a fix-then-build; 4 needs one change; the rest coherent. These
replace 0a's text above where they differ.

### 0a — corrections

- **Both monitors.** `EventTracker` adds a global *and* a local key monitor.
  The local one needs no permission, so keys typed in Capture Studio's own
  windows are written today regardless. "Off" skips the whole key
  registration — both monitors.
- **Three states in `meta.json`, not a Bool:** `keyCapture: "off" |
  "noPermission" | "on"`, taken from the permission status when the tracker
  starts. Ticked without the permission registers **no** key monitor and
  writes `noPermission` (otherwise the file would claim keys were recorded
  while holding almost none). For clips without the field the editor looks for
  any key line.
- **Honest wording, in the visible line** (not only in help): "Saved inside
  the project file — not in exported videos. Anyone you send the project to
  gets them. Passwords typed in Terminal and similar apps are included." The
  editor shows "This project contains key presses" when it does.
- **Hotkey-started recordings** never show the popup: they use the remembered
  setting. The permission is requested **only** from the checkbox, never while
  arming or recording — nothing can prompt mid-recording. The checkbox is
  hidden for camera-main recordings (no event tracker runs there).
- **Permission mechanics to pin down while building:** status
  granted / denied / unknown from `IOHIDCheckAccess`; unknown → request, then
  Settings; denied → Settings. Manual check: grant while the app is running
  and record without relaunching — if keys do not arrive, reuse the existing
  Relaunch row. The onboarding list does not get an "Allow" for this
  permission (it is asked for only when the box is ticked).
- **Where it matters in the editor:** the Auto zoom texts that say "clicks and
  typing" follow the clip's state; "Key presses were not recorded for this
  clip — tick Record key presses before recording" names the way out.
- `ProjectMeta` has hand-written coding: the field goes into `CodingKeys`,
  `init(from:)` and `encode`.
- Release note: also covers keys typed inside the app and users who had
  Accessibility or Input Monitoring granted by hand.

**Decide — what the tick saves.** The user's decision is that key presses are
recorded when ticked. The reviewer's point stands for the record: the editor
uses only *when* a key was pressed and whether ⌘/⌃ was held; saving *which*
key is data nothing reads yet, and it cannot be taken back out of a project
that was shared. Options: (a) the tick saves which keys (as decided); (b) the
tick saves times and modifiers now, and "which keys" becomes a second level
when a feature needs it (e.g. a key-press overlay). Built as (a) unless the
user prefers (b).

Tests — unit: the capture mode as a pure function of (setting, permission
status, camera-main); status mapping; `meta.json` round trip incl. a file
without the field; the editor's reason strings per mode. Manual (needs the
user): prompt appears once; denied → Settings lists the app; grant without
relaunch; hotkey start with the box ticked and the permission never asked →
no prompt; box off and typing in the Studio window → no key lines; a password
field in Safari gives no lines, `sudo` in Terminal does; the grant survives a
rebuild with the dev certificate.

### 4 — one change

Step A excludes changes "during key bursts", but with keys off by default
most clips have no key data, and typing echo would then pass as "appears on
its own". Step A reports per clip whether key data exists and flags clips
without it; the step-B checkbox says it works best with key presses recorded.

### 5 — one open point

Part 5 put its toggle in Settings; 0a puts its checkbox in the recorder popup.
One place for "what extra data is recorded" — the recorder popup — is the
default for both.

**Decided by the user (2026-11-29): (b).** The tick saves when a key was
pressed and its modifiers — no key codes. "Which keys" becomes a second level
when a feature needs it.

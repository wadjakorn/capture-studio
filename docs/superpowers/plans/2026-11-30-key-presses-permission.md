# Key-press permission: one smooth grant for new users (v0.4.3)

## Goal

A new user on a fresh Mac, installing the notarized build, grants every
permission smoothly: no crash, one click per permission, never "+ and pick the
app". "Record key presses" should feel exactly like "Record clicked controls &
text cursor" (Accessibility), which already works well.

Approach: **key presses use Accessibility, not Input Monitoring.** Input
Monitoring disappears from the app.

## State at plan time (2026-11-30)

- `main` = origin/main = `e1af8dc` (tag `v0.4.2`). GitHub release v0.4.2 is a
  **draft, unpublished**. Leave it; never delete the pushed tag.
- `7acca03` fix(onboarding): Set Up window crash after Allow. **Keep.** User
  pressed Allow there on a reset machine, no crash.
- `3d06d43` fix(permissions): re-list app under Input Monitoring + Relaunch
  button on the keys row. **Did not work** (app still not listed). **Revert.**
  `AppRelauncher` itself stays (used at `RecorderMenuView.swift:199`,
  `PermissionOnboarding.swift:173`).

## Observed problems (user, dist build, local "Capture Studio Dev" cert)

1. Record key presses → app never appears in System Settings → Input Monitoring.
2. Record key presses → "Allow" had to be pressed twice.
3. Record clicks → Accessibility prompt + listing works fine.

## Why (verified by independent review)

- Key presses are captured with `NSEvent.addGlobalMonitorForEvents([.keyDown])`
  (`Recorder/EventTracker.swift:59`, `addMonitor` at ~:106). Apple's Event
  Handling Guide: global monitors "may only monitor key events if
  accessibility is enabled or if the application is trusted for
  accessibility". Apple DTS (forums 828052, 789896): Accessibility grants
  both post and listen; an app with Accessibility being absent from the Input
  Monitoring list is expected; Input Monitoring is for CGEventTap/IOHID.
- But capture is gated on the wrong permission:
  `RecordingSession.swift:999-1000` `KeyCapture.mode(permission:
  InputMonitoring.status())` → `.noPermission` → key monitor never installed,
  even when Accessibility is granted.
- Problem 2 is not button logic: both rows already share the same
  toggle-requests / `allowAction` flow (`RecorderMenuView.swift:158, 1010`
  vs. clicks `:163`, `allowElements`). It is a symptom of the Input
  Monitoring flow. **User answered (2026-11-30):** it is the keys row's
  "Allow…" button in the menu-bar popup — first click does nothing visible,
  second click works. The clicks row's "Allow…" works on the first click.
  Likely: first click on `.denied` → `IOHIDRequestAccess` no-op +
  `registerWithSystem` + open Settings that didn't surface, or the status
  flips between clicks. After Step 1 both rows run the identical Accessibility
  path, so re-check in Step 2: the keys-row "Allow…" must act on the first
  click. If it still needs two, compare against the clicks row with logging
  before changing anything.
- Possible contributor: a Developer ID build (Homebrew cask 0.4.1, same bundle
  id) left TCC rows with a different code requirement than the Dev-cert build.

## Steps

### Step 1 — Implement (branch `fix/key-presses-accessibility`)

1. `git revert 3d06d43`.
2. Gate key capture on Accessibility:
   - `RecordingSession.swift:999-1000` → `permission: AccessibilityPermission.status()`.
   - `RecorderMenuView.swift`: `keyPermission` (:19) and every
     `InputMonitoring.*` call (:117, :158-159, :169, :176, :1010-1016) →
     `AccessibilityPermission`; `allowKeyPresses` becomes the same as
     `allowElements` (or calls it).
   - Keys-row copy: "Needs Accessibility — recording works without it, but no
     key presses are saved." Remove the "macOS won't ask again…" hint.
   - `:474` one-time "New: key presses are no longer saved…" hint keys off
     `keyPermission == .granted`; with Accessibility it would newly show for
     clicks-only users. Keep it keyed to the old meaning or drop it (decide;
     default: drop — 0.4.0 migration hint, its audience has seen it).
3. Remove `InputMonitoring` enum (status/request/openSettings); move
   `AllowAction` + `allowAction(for:)` to `AccessibilityPermission`
   (`AccessibilityCapture.swift:25,41-43`). Drop `import IOKit.hid` where unused.
   Keep the `KeyCapture` mode enum; `meta.json` `keyCapture` values unchanged.
4. Copy elsewhere:
   - `Studio/Inspector/ZoomInspector.swift:83` keyNote(.noPermission) →
     neutral wording ("the needed permission was not allowed" / "Accessibility"
     — old clips' `noPermission` meant Input Monitoring, so prefer neutral).
   - Comments/doc strings mentioning Input Monitoring: `KeyCapture.swift`,
     `EventTracker.swift:31`, `ZoomActivity.swift:20`,
     `AutoZoomSuggesterTests.swift:180` (`grep -rn "Input Monitoring" Sources Tests`
     → 0 user-facing hits at the end).
5. Tests: `KeyCaptureTests.swift:22-31` (InputMonitoring status/allowAction)
   → delete or move to Accessibility allowAction; `:81` keyNote assertion →
   new wording. `swift build`, `swift test`,
   `DEVELOPER_DIR=/Library/Developer/CommandLineTools swift test` green.

### Step 2 — Prove it on the user's machine (the change is the experiment)

- With the user's OK: `tccutil reset ListenEvent dev.wadjakorn.capture-studio`
  and `tccutil reset Accessibility dev.wadjakorn.capture-studio` (clears stale
  rows from the Developer ID build too).
- `scripts/build-app.sh release`, relaunch. Turn on Record key presses → one
  Accessibility prompt → grant → **quit and relaunch** (monitors installed
  before trust changed may not reflect it).
- Record ~10 s typing in **another app**. Count `"e":"key"` lines in the
  clip's `events.jsonl` (keys typed into our own windows come via the local
  monitor without permission, so test in another app). Expect > 0 with
  Input Monitoring absent.
- If 0: stop, do not guess; re-plan (Input Monitoring path, root-cause the
  listing).

### Step 3 — Verify like a consumer

- Fresh macOS user account (user creates it), install the notarized DMG
  (CI draft of the next tag, or `scripts/package-release.sh`). Walk: launch →
  Set Up window → Allow each → Record key presses + clicks toggles → record in
  another app → key + click events present in `events.jsonl`.
- Also confirm on the user's main account with the notarized build.
- User confirms problems 1–3 are gone before anything is called fixed.

### Step 4 — Release v0.4.3 (after user confirmation)

Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
Merge branch to main (fast-forward), `scripts/release.sh patch`, amend
trailer + re-create annotated tag, `git push --follow-tags origin main`, wait
for Build, user approves, `gh release edit v0.4.3 --draft=false --latest`,
cask workflow. Release notes: existing users who had only Input Monitoring
will be asked for Accessibility once. v0.4.2 draft: ask user (leave, or delete
the draft release object only — never the tag).

## Out of scope

Screen Recording relaunch requirement (macOS behaviour); camera/mic/local
network flows (work); Set Up window layout (done in `7acca03`); onboarding
surfaces (`PermissionKind`/`PermissionCenter`/`PermissionBanner` don't cover
Input Monitoring or Accessibility).

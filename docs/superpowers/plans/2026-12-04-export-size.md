# Export file size — plan (draft for /scrutinize)

## Problem

Exports are large for every aspect ratio. Measured (ffprobe, existing exports):

| File | Size | Res @ fps | Video bitrate |
|---|---|---|---|
| loykrathong | 171 MB / 94 s | 1920×948 @ 60 | **15.0 Mbps** H.264 High |
| Thockz | 100 MB / 99 s | 1920×1248 @ 60 | 8.4 Mbps |
| God Hand | 37 MB / 22 s | 1920×1080 @ 60 | ~13.7 Mbps |

Audio 125–250 kbps AAC.

## Root cause

`Exporter` uses `AVAssetExportSession`, which exposes **no bitrate / codec
control**. Apple's presets target "visually lossless" camera footage:

- `.hd1080` → `AVAssetExportPreset1920x1080` (H.264, high bitrate).
- `.source` and **every reframed export** (`hasReframeCanvas` → 9:16, 1:1, 4:5…)
  → `AVAssetExportPresetHighestQuality` — the most bloated preset. This is why
  "every ratio" is big: once a ratio is picked, the 1080p/4K choice only sets the
  canvas size; the encoder still runs HighestQuality.
- Composition is 60 fps (`compositionFrameRate`) — fine for cursor smoothness,
  but the preset's bitrate scales with it.

Screen content (flat UI, text, mostly static) compresses far better than camera
footage, so ~4–6 Mbps at 1080p60 H.264 is typically indistinguishable.

## Options

**A. Swap to HEVC presets** (`AVAssetExportPresetHEVC1920x1080`,
`HEVCHighestQuality`, `HEVC3840x2160`). ~3-line change, ~40 % smaller.
Still no control; HEVC playback gaps (some Windows/browsers/upload targets).

**B. (Recommended) Replace `AVAssetExportSession` with
`AVAssetReader` → `AVAssetWriter`** so we set bitrate, codec, profile, keyframe
interval ourselves. Same inputs (composition + videoComposition with
`CameraCompositor` + audioMix), so no change to render logic.
Expected: 60–70 % smaller at default, user-pickable smaller.

## Plan (Option B)

### 1. Pure encoding policy — `Studio/ExportEncoding.swift` (unit-tested)

```swift
enum ExportQuality: String, CaseIterable { case high, balanced, small }
enum ExportCodec: String, CaseIterable { case h264, hevc }

struct ExportEncoding {
    static func videoBitrate(width:height:fps:quality:codec:) -> Int
    static func outputSize(source: CGSize, preset: ExportPreset,
                           reframeCanvas: CGSize?) -> CGSize   // even dims, no upscale
    static func videoSettings(size:fps:quality:codec:) -> [String: Any]
    static let audioSettings: [String: Any]  // AAC 48 kHz stereo 160 kbps
}
```

Bitrate = `w × h × fps × bpp`, bpp table (screen content):

| quality | H.264 bpp | HEVC bpp | 1080p60 H.264 | 1080p60 HEVC |
|---|---|---|---|---|
| high | 0.08 | 0.055 | ~10 Mbps | ~6.8 Mbps |
| balanced (default) | 0.045 | 0.03 | ~5.6 Mbps | ~3.7 Mbps |
| small | 0.025 | 0.017 | ~3.1 Mbps | ~2.1 Mbps |

Clamped to [1.5, 60] Mbps. Values are starting points — tuned in step 5.

Video settings: `AVVideoAverageBitRateKey`, `AVVideoExpectedSourceFrameRateKey`,
`AVVideoMaxKeyFrameIntervalKey = fps*2`, H.264 `High_AutoLevel` + CABAC,
HEVC `HEVC_Main_AutoLevel`, `AVVideoAllowFrameReorderingKey = true`.

### 2. `Exporter` rewrite — reader/writer pipeline

- `AVAssetReader(asset: composition)`, `reader.timeRange = timeRange`.
- Video: `AVAssetReaderVideoCompositionOutput(videoTracks:, videoSettings: BGRA/420v)`
  with `.videoComposition = videoComposition` (honors the custom compositor class)
  — or plain track output if no videoComposition.
- Audio: `AVAssetReaderAudioMixOutput` with `.audioMix` (decode to LPCM), skipped
  when no audio tracks.
- `AVAssetWriter(.mp4)`, `shouldOptimizeForNetworkUse = true` (moov at front).
- Pump each input on its own serial queue via `requestMediaDataWhenReady`,
  `DispatchGroup` to join (standard pattern — avoids interleave deadlock).
- Progress = last video PTS / duration → existing `onProgress`.
- Cancellation: `withTaskCancellationHandler` → `reader.cancelReading()` +
  `writer.cancelWriting()`, delete partial file, throw `CancellationError`
  (keeps current `StudioModel.cancelExport` contract).
- Failure: surface `reader.error ?? writer.error`, delete partial file.
- Signature keeps the same shape; `avPresetOverride` param removed, replaced
  by `outputSize`, `fps`, `quality`, `codec`.
- Swift 6: pipeline state in a `final class … @unchecked Sendable` box, all
  mutation on its queues.

### 3. Output size (replaces preset scaling)

The session preset currently does the downscale for non-reframe exports
(videoComposition renderSize = sourceSize; preset fits to 1920×1080).
With the writer we must do it:

- Reframe: unchanged — `exportCanvasSize(for:)` already sets renderSize.
- Non-reframe: pass the fitted size (`ExportEncoding.outputSize`) as
  `canvasOverride` to `buildVideoComposition` so the compositor renders at the
  final size (one resample, GPU). Fallback if that path assumes source-size
  geometry: writer `AVVideoScalingModeKey = ResizeAspect`. Decide during impl
  by checking `buildVideoComposition(canvasOverride:)` camera-only branch.
- No upscale (match current preset behavior). Even dimensions.

### 4. UI — Export menu (`StudioAppBar`)

```
Export ▾
  1080p
  4K
  Source
  ───────────
  Quality ▸  ✓ Balanced (recommended) / High / Small
  ☐ HEVC (smaller, less compatible)
```

`@AppStorage("exportQuality")`, `@AppStorage("exportCodec")`; passed through
`model.export(preset:quality:codec:to:)`. Done-state label shows final file
size (`ByteCountFormatter`) so the user sees the effect.

Not in scope: 30 fps option, size estimate before export, custom bitrate field.
(30 fps would cut ~30 % more but hurts cursor smoothness — revisit if needed.)

### 5. Verify

- `swift test` + `DEVELOPER_DIR=/Library/Developer/CommandLineTools swift test`.
- Unit tests: bitrate math/clamp, even-dim + no-upscale size fitting for 16:9,
  9:16, 1:1, odd source sizes, settings dict keys per codec.
- Manual (real app): export one long recording (loykrathong-like, scrolling)
  at 1080p 16:9 + 9:16, each quality × codec → table of size + bitrate via
  `ffprobe`; eyeball text sharpness on fast scroll at `small`; check
  A/V sync, cuts collapse, camera PiP, captions, audio mix still correct,
  cancel mid-export leaves no file, QuickTime + Chrome playback.
- Tune bpp if `balanced` shows artifacts on scrolling text.

## Risks

- `AVAssetReaderVideoCompositionOutput` + custom compositor: supported, but
  export speed may differ from ExportSession (both GPU; expect similar).
- Low bitrate + fast scrolling text → blocking. Mitigated by `balanced` default
  being conservative and `high` available.
- HEVC compat — opt-in only, H.264 default.
- Larger diff in a hot path; old `AVAssetExportSession` code deleted, not kept
  as fallback (one code path to maintain).

## Files

- new `Studio/ExportEncoding.swift`, `Tests/CaptureStudioTests/ExportEncodingTests.swift`
- `Studio/Exporter.swift` (rewrite), `Studio/StudioModel.swift` (`export`,
  `buildVC`), `Studio/StudioAppBar.swift` (menu + size label)

## Revisions after /scrutinize (2026-12-04) — supersede the steps above

1. **Downscale (step 3) decided:** when `forExport` and output < source, force
   the compositor path (`CameraCompositor` already scales `canvas/crop`, proven by
   `cappedPreviewSize` preview). Covers the layer-instruction branch (would crop,
   not scale) and the nil-videoComposition case. One geometry path for export.
   Output-size semantics: non-reframe keeps today's "fit inside 1920×1080 / 3840×2160
   box" (e.g. 3024×1964 → 1662×1080); reframe keeps short side = 1080/2160.
2. **Cancellation:** single once-only resume guard (finishWriting completion /
   failure / onCancel); never rely on `requestMediaDataWhenReady` firing after
   cancel. If `Task.isCancelled`, always throw `CancellationError` regardless of
   AVFoundation's NSError, so `cancelExport` never ends in `.failed`.
3. **Colour:** `AVVideoColorPropertiesKey` = ITU_R_709_2 (primaries, transfer,
   matrix); reader output BGRA (matches compositor). Compare a frame vs an old export.
4. **Rate control:** spike `AVVideoQualityKey` (constant-quality, VideoToolbox,
   Apple Silicon) first — static screen stretches near-free, scrolls stay sharp.
   If the writer rejects it or the result is worse, fall back to average bitrate
   with Balanced bpp lowered to 0.035 (H.264). Expected gain stated per file:
   ~65 % on 15 Mbps exports, ~25–45 % on 8 Mbps ones.
5. **Integration test (headless, CLT-safe):** synthesize 1 s BGRA clip + silent
   audio, export via new `Exporter` (no composition, then `StudioCompositor`
   composition); assert dims, duration ±1 frame, audio present/absent, and a
   mid-export cancel leaves no file and throws `CancellationError`.
6. **Minors:** guard audio output on `composition.tracks(withMediaType: .audio).isEmpty`
   (empty `AVAssetReaderAudioMixOutput` = ObjC exception crash); comment that the
   audio mix built on the live composition matches `cutComp` via preserved track IDs;
   AAC 128 kbps; remove destination before creating the writer;
   `endSession(atSourceTime: range.duration)`; throttle progress to ~4 Hz;
   keyframe interval 4 s; reader/writer/inputs live in one `@unchecked Sendable` box.

# Architecture

Ringtone Studio is a single-window SwiftUI app. It uses one AppKit view for the waveform, protocol-based audio services, and Swift 6 strict concurrency.

```
RingtoneStudio/
├── App/          RingtoneStudioApp (Window + Settings scenes, AppDelegate), AppCommands (menus)
├── Models/       AudioSourceInfo, RingtoneSelection + SelectionRules, FadeSettings/FadeCurve,
│                 ProcessingSettings/presets, EncodingSettings/profiles, PCMAudio, AudioError
├── ViewModels/   EditorViewModel (all editing/playback state), ExportViewModel, PreferencesStore
├── Views/        ContentView/EditorView/Inspector, Waveform (NSView + SwiftUI host),
│                 Editor (time fields, selection, key monitor), Playback, Export, Settings, Inspector
├── Services/     AudioImport, AudioMetadata, Waveform, AudioPlayback, AudioProcessing,
│                 AudioAnalysis, AudioEncoding, RingtoneExport
├── Utilities/    TimeCode (HH:MM:SS.mmm), AudioFormatting, DSP (biquads, BS.1770, true peak, limiter)
└── Resources/    Asset catalog (blue accent, app icon)
Tests/RingtoneStudioTests/   Swift Testing suites + runtime fixture generator
scripts/          build_dmg.sh, make_icon.swift
```

## Layers and flow

```
SwiftUI views ──► EditorViewModel / ExportViewModel  (@MainActor @Observable)
                     │  injected protocols
                     ▼
   AudioImporting · WaveformProviding (actor) · AudioProcessing · AudioAnalyzing
   AudioEncoding · RingtoneExporting · AudioPlaying (@MainActor, AVAudioEngine)
```

- **UI state** lives only in `@MainActor @Observable` view models. Views never call services directly, except the export sheet's "Reveal" and "Share", which are plain AppKit actions.
- **Expensive work** runs in `@concurrent` service functions or in the `WaveformService` actor: decoding, waveform generation, DSP, analysis and encoding. View models hold `Task` handles so new input cancels stale work. Examples are reprocessing while a handle is dragged (200 ms debounce) and loading a new file.
- **Crossing concurrency domains:** audio crosses as `PCMAudio`, a `Sendable` value type holding `[[Float]]`. Non-Sendable `AVAudioPCMBuffer` objects are created and used inside a single function only.
- **Dependency injection:** every view-model dependency is a protocol with a default implementation, so tests can substitute services. For example, the tests construct `EditorViewModel` with a cache-less `WaveformService`.

## Key decisions

| Decision | Reason |
|---|---|
| Selection stored as integer **sample frames**, not seconds | Sample-accurate trimming. Handles, fields and keyboard all go through one `SelectionRules` type, so they can't drift apart. |
| Moving one boundary never moves the other; the moved boundary is clamped | Predictable editing, and the end can never precede the start. Duration edits move the end, or the start at the end of the file. |
| Waveform drawn by an AppKit `NSView` (Core Graphics) | Precise mouse handling (handles, region drag, new-region drag, click-to-seek), scroll-wheel and pinch zoom, and O(width) drawing. SwiftUI `Canvas` inside a huge scroll view scaled worse. |
| Multi-resolution min/max envelope pyramid (32-frame base buckets, ×2 per level), cached on disk | A long file is streamed once (348 s MP3 ≈ 3 s), and every later redraw reads at most a few buckets per pixel column. The cache key is path + size + mtime, hashed with SHA-256. Raw samples are loaded for the visible window only when zoomed past 32 frames per point. |
| Single-key shortcuts through a window-local `NSEvent` monitor, not menu key equivalents | Menu key equivalents fire before the first responder and would steal letters and spaces from text fields. The monitor skips events while an `NSText` field editor is first responder or a sheet is attached. |
| Any manual processing edit switches the preset to *Custom* | Guarantees that *Original Fidelity* always means "trim + fades only". |
| Preview buffers ≤ 30 s in memory; whole-source playback streams via `scheduleSegment` | Long files are never fully loaded. The engine stops when idle (no audio CPU use). |
| Export writes a hidden `.partial` next to the destination, validates it, then `moveItem` (no overwrite) | Atomic and never overwrites. Cleanup in `defer` covers success, failure and cancellation. |
| Not sandboxed | Personal-use tool. It keeps the `afconvert` fallback and arbitrary export folders simple. See the README limitations. |

## Error handling

`AudioError` is the single user-facing error type. Examples: not found, unreadable, empty, unsupported, **corrupted** (a known extension that can't be parsed), DRM-protected, too short, unsupported encoder setting, file exists, validation failed, cancelled. Every message names the file and what to do. Import validates in this order:
1. Existence and readability.
2. DRM check (`AVURLAsset.hasProtectedContent`).
3. Format parse.
4. Decodable length.
5. Minimum duration of 1 s.
6. A probe decode of the first and last second.

## Persistence

`PreferencesStore` stores typed values in `UserDefaults`: default duration, fades and curve, encoding profile and bitrate, export folder, preset, appearance, and up to 10 recent file paths. No audio data or bookmarks are persisted. Corrupt stored values fall back to the defaults.

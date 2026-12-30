# Architecture

Ring is a single-window SwiftUI app. The project, target and bundle identifier keep the original name, Ringtone Studio, so settings carry over. It uses one AppKit view for the waveform, protocol-based audio services, and Swift 6 strict concurrency.

```
RingtoneStudio/
├── App/          RingtoneStudioApp (Window + Settings scenes, AppDelegate), AppCommands (menus)
├── Models/       AudioSourceInfo, RingtoneSelection + SelectionRules, FadeSettings/FadeCurve,
│                 ProcessingSettings/presets, EncodingSettings/profiles, PCMAudio, AudioError
├── ViewModels/   EditorViewModel (all editing/playback state), ExportViewModel, PreferencesStore
├── Views/        ContentView/EditorView/Inspector, Waveform (NSView + SwiftUI host),
│                 Editor (open panel, suggestions, exact times, key monitor), Playback, Export,
│                 Settings, Inspector (Sound, Details), Glass (Liquid Glass with a blur fallback)
├── Services/     AudioImport, AudioMetadata, Waveform, AudioPlayback, AudioProcessing,
│                 AudioAnalysis, AudioEncoding, RingtoneExport, YouTubeImport, ClipSuggestion, Update
├── Utilities/    TimeCode (HH:MM:SS.mmm), AudioFormatting, DSP (biquads, BS.1770, true peak, limiter)
└── Resources/    Asset catalog (blue accent, app icon, Midnight and Pearl icon images)
Tests/RingtoneStudioTests/   Swift Testing suites + runtime fixture generator
scripts/          build_dmg.sh, bundle_youtube_helpers.sh, helpers.entitlements, make_icon.swift + icons/
```

## Layers and flow

```
SwiftUI views ──► EditorViewModel / ExportViewModel  (@MainActor @Observable)
                     │  injected protocols
                     ▼
   AudioImporting · WaveformProviding (actor) · AudioProcessing · AudioAnalyzing
   AudioEncoding · RingtoneExporting · AudioPlaying (@MainActor, AVAudioEngine)
```

- **UI state** lives primarily in the editor and export view models. `LinkImport` belongs to the window, so closing the open popover does not stop a download. The editor owns background suggestion analysis for the active source and cancels it on replacement or close. The iPhone share controls use AirDrop and Finder with the existing validated export URL.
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
| Only the clip plays: Processed from a buffer of at most 30 s, Original streamed with `scheduleSegment` | What you hear is what will ring, and long files are never fully loaded. The engine stops when idle (no audio CPU use). |
| Export writes a hidden `.partial` next to the destination, validates it, then `moveItem` (no overwrite) | Atomic and never overwrites. Cleanup in `defer` covers success, failure and cancellation. |
| The waveform never redraws during playback | A second, brighter copy of the clip sits on top and a mask uncovers it up to the playhead. A display link moves the mask and the playhead at up to 120 Hz, reading the audio clock (`livePlayhead`). |
| The Dock icon is changed with `applicationIconImage` | It lasts while the app is open. Changing the icon of the bundle itself would break its signature. |
| Updates are checked only on request, against the latest GitHub release | No updater dependency. The app opens the release page and installs nothing. |
| Not sandboxed | It keeps the `afconvert` fallback and arbitrary export folders simple. |

## YouTube imports and clip suggestions

- The open panel canonicalizes one video URL and runs the paired yt-dlp and Deno binaries from the signed bundle. yt-dlp streams progress records and selects a native M4A audio track when available. A compatible MP4 is converted to audio-only M4A by the system export session. Each download and its JavaScript cache are stored in a leased temporary directory. The editor takes ownership after native import succeeds and removes the directory when the document is replaced or closed. Downloaded files are excluded from Recents.
- The suggestion service streams the song once and keeps two half-second summaries, energy and which notes sound (chroma), plus onset strength 20 times a second. It scores every possible start by three things: how closely the part repeats elsewhere, how much the level lifts there, and how loud it stays. The best three starts at least 15 seconds apart are moved to the beat where the level rises, then to the exact attack. A song that fits whole gets no suggestions.
- A typed request is read for mood, part and length by keywords first. The on-device Apple model fills in what they miss, when it is available. It never chooses times, so it cannot invent a clip.
- **Clean up after each export** runs when the export window closes after a successful export. It clears the waveform cache and, for a downloaded song, closes it and deletes its folder. Local songs and exported files are never touched.

## Error handling

`AudioError` covers the native audio pipeline. The open panel reports download and format failures before the file enters that pipeline. Examples: not found, unreadable, empty, unsupported, **corrupted** (a known extension that can't be parsed), DRM-protected, too short, unsupported encoder setting, file exists, validation failed, cancelled. Every message names the file and what to do. Import validates in this order:
1. Existence and readability.
2. DRM check (`AVURLAsset.hasProtectedContent`).
3. Format parse.
4. Decodable length.
5. Minimum duration of 1 s.
6. A probe decode of the first and last second.

## Persistence

`PreferencesStore` stores typed values in `UserDefaults`: default duration, fades and curve, encoding profile and bitrate, export folder, preset, appearance, waveform color, icon, suggestion, panel and clean-up choices, and up to 10 recent file paths. No audio data or bookmarks are persisted. Corrupt stored values fall back to the defaults.

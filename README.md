# Ringtone Studio

A native macOS app for turning an audio file into an iPhone ringtone (`.m4r`). You pick a region on a zoomable waveform, fine-tune it to the millisecond, preview the original, processed and actual AAC-encoded audio, and export with Apple's own CoreAudio AAC encoder. It runs fully offline and has no third-party dependencies.

- **Inputs:** MP3, WAV, AIFF, M4A/AAC (also ADTS), ALAC, FLAC and CAF. Files can be opened with ⌘O, the Open Audio button, Open Recent, or drag and drop onto the window.
- **Output:**
  - MPEG-4 AAC-LC in `.m4r`, 256 kbps constrained VBR at maximum encoder quality (the *iTunes Plus Compatible* profile).
  - Other profiles: 192 kbps, 320 kbps, or a custom bitrate.
- **Defaults:**
  - 29 s selection, fade-in off, 2 s linear fade-out.
  - *Original Fidelity* preset: no EQ, compression or normalization.
  - Export folder `~/Downloads`, file named after the source.

## Requirements

- macOS 15.0 or later. The app is universal (Apple Silicon and Intel).
- Building from source needs Xcode 16 or later. It was developed with Xcode 27.3 and Swift 6.4. XcodeGen is optional and only needed to regenerate the project.

## Build and run

```bash
open RingtoneStudio.xcodeproj          # then ⌘R in Xcode
# or from the command line:
xcodebuild -project RingtoneStudio.xcodeproj -scheme RingtoneStudio -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath build/ReleaseDerivedData build
open "build/ReleaseDerivedData/Build/Products/Release/Ringtone Studio.app"
```

The Xcode project is generated from `project.yml`. After adding or removing source files, run `xcodegen generate`.

## Tests

```bash
xcodebuild -project RingtoneStudio.xcodeproj -scheme RingtoneStudio \
  -destination 'platform=macOS,arch=arm64' test
```

- There are 82 Swift Testing tests in 14 suites.
- The tests generate their own audio at runtime (WAV, AIFF, ALAC, FLAC, AAC, corrupted files, Unicode filenames).
- MP3 and reference-use-case tests read three MP3s from `~/Downloads` without modifying them. Set `RS_FIXTURE_MP3_DIR` to use another folder. Tests that need missing files are skipped.

## Building a distributable DMG

```bash
scripts/build_dmg.sh        # → dist/RingtoneStudio-1.0.0.dmg (Release, universal, ad-hoc signed)
```

The script:
1. Builds Release for `generic/platform=macOS` (arm64 and x86_64).
2. Stages the app next to an `/Applications` link.
3. Creates a compressed UDZO image with `hdiutil`.

The app is **ad-hoc signed and not notarized**. On another Mac, Gatekeeper will block the first launch; right-click → Open, or allow it in System Settings → Privacy & Security.

To distribute it properly:
1. Set a Developer ID team in `project.yml`.
2. Archive the app.
3. Run `xcrun notarytool submit dist/….dmg --wait`.
4. Run `xcrun stapler staple` on the DMG.

## Using it

1. Drop an audio file on the window.
2. Drag the blue handles, drag the selected region, or drag on empty waveform to draw a new region. Click to move the playhead.
3. To fine-tune, type into **Start / End / Duration** (`HH:MM:SS.mmm`) or use the steppers or ↑/↓ with a 1 ms, 10 ms, 100 ms or 1 s step.
4. Set fades, the preset and gain in **Processing** (in the inspector). Advanced EQ, loudness normalization and the limiter are collapsed by default.
5. Preview with **Original / Processed / Encoded AAC**. *Encoded AAC* plays the real encoder output.
6. Press ⌘E, review the settings, and export. The result screen shows the measured codec, duration, bitrate and size, with Play, Reveal in Finder and Share (AirDrop) buttons.

### Keyboard shortcuts

| Shortcut | Action |
|---|---|
| ⌘O / ⌘E | Open audio / Export ringtone |
| Space | Play / Pause |
| ← / → | Move playhead 100 ms (⇧: 1 s) |
| ⌥← / ⌥→ | Nudge start by the current step |
| ⌥⇧← / ⌥⇧→ | Nudge end by the current step |
| I / O | Set selection start / end at playhead |
| L | Toggle selection loop |
| ⌘+ / ⌘− / ⌘0 | Zoom in / out / fit |
| ⌘-scroll, ⌥-scroll, pinch | Zoom around the pointer |
| Scroll / ⇧-scroll | Scroll horizontally |

Single-key shortcuts are ignored while a text field is being edited or a sheet is open.

### Getting the ringtone onto an iPhone

Connect the iPhone, open it in Finder, and drag the `.m4r` onto the device's *General* tab. You can also AirDrop it to the phone and choose to save it as a ringtone in GarageBand. The app does not install ringtones directly, because no supported mechanism exists.

## Documentation

- [Architecture](docs/ARCHITECTURE.md)
- [Audio processing and encoding](docs/AUDIO.md), including verified encoder behaviour and measurement methods
- [Engineering progress and evidence](docs/artifacts/ringtone-studio/index.html)

## Known limitations

- **iTunes Plus naming:** the output is *not* claimed to be bit-identical to Apple's iTunes Plus files. It uses the same encoder with the equivalent settings (`afconvert -f m4af -d aac -b 256000 -s 2 -q 127`). In standalone runs the bitstream is identical to `afconvert` apart from the final flush packets. Details are in [AUDIO.md](docs/AUDIO.md).
- **Codec quality readback:** the AAC encoder accepts quality 127 (Max) but reports its top tier back as 96.
- **Channel count:** sources with more than 2 channels are exported as stereo from the front-left and front-right channels, without a surround downmix. Mono export averages the channels.
- **Peak limiter:** it is a sample-peak limiter. Remaining inter-sample overshoot is removed with a small static gain trim, which is reported in the UI.
- **afconvert fallback:** it is only used if the native encoder can't be configured. Its output has no title tag, because AudioFile can't rewrite afconvert's MPEG-4 file in place.
- **Finder integration:** the app declares no document types, so it is not listed in Finder's *Open With* menu and the Dock icon does not accept drops (`open -a "Ringtone Studio" file.mp3` works).
- **Waveform display:** the min/max envelope is a combined (all-channel) view. Individual samples are drawn as a mono mix at extreme zoom.
- **App Sandbox:** the app isn't sandboxed (personal-use build). It reads only files you open and writes only to the export folder you choose and its own temporary or cache folders.
- **Manual-only checks:** drag-and-drop from Finder, AirDrop delivery and audible playback quality were not exercised by automated tests. See the progress page.
- **MP3 coverage:** the MP3s available for testing are VBR files of about 87–117 kbps. CBR 128/192/320 kbps MP3s weren't available. macOS has no MP3 encoder to create them, and adding a dependency to do so was out of scope.
- **Haptics:** custom ringtone haptics are not supported. iOS has no public API for installing them, and nothing is embedded in the `.m4r`.

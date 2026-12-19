# Ringtone Studio — project instructions

- Native macOS SwiftUI app (macOS 15+, Swift 6). Project is generated from `project.yml` with XcodeGen; run `xcodegen generate` after adding/removing files, and commit the regenerated `RingtoneStudio.xcodeproj`.
- Build/test: `xcodebuild -project RingtoneStudio.xcodeproj -scheme RingtoneStudio -destination 'platform=macOS' test`.
- No third-party dependencies. FFmpeg must never become a runtime dependency.
- Audio defaults (Original Fidelity preset, 256 kbps AAC-LC constrained VBR, fade-out 2 s linear, fade-in off) must not change silently.

## Artifact policy
- Engineering progress/evidence artifacts are **tracked** in `docs/artifacts/<slug>/` (decided 2026-12-19).

## Test fixtures
- Tests read the user's MP3s read-only from `~/Downloads` (override with env `RS_FIXTURE_MP3_DIR`); they are never copied into the repo. Missing files skip those tests.

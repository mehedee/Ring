# Audio processing and encoding

## Pipeline

```
source file ─► Float32 PCM decode (AVAudioFile, sample-accurate seek)
            ─► trim [start, end) in source frames
            ─► EQ (high-pass + peaking biquads)          ┐ skipped entirely by
            ─► gain (−12…+12 dB, 0.5 dB steps)           │ "Original Fidelity"
            ─► loudness normalization (gain only)        │ unless the user
            ─► peak limiter                              ┘ enables them
            ─► fade-in / fade-out (always last)
            ─► channel map (preserve ≤2 / mono average / stereo duplicate)
            ─► CoreAudio AAC-LC encoder ─► .partial ─► validate ─► atomic move to .m4r
```

All intermediate processing is 32-bit float in memory. There is no intermediate file and no intermediate lossy stage. Only the `afconvert` fallback writes a temporary **lossless Float32 WAV**.

### Trimming
- `AVAudioFile.framePosition` plus `read(into:frameCount:)` at the source rate. For MP3 and AAC, `AVAudioFile` uses the packet table and encoder delay, so frame 0 is the first real sample.
- **Verified:** a 29 s region of the reference MP3, decoded via seek, matches the same frames of a full linear decode exactly (maximum difference 0.0).

### Fades
- Curves map x ∈ [0, 1] to gain, with g(0) = 0 and g(1) = 1:
  - Linear: x.
  - Exponential: (e^{5x} − 1)/(e^5 − 1).
  - Logarithmic: ln(1 + (e^5 − 1)x)/5.
  - Smooth S-curve: ½ − ½cos(πx).
- Fade-in sample i uses g(i/N), so the first sample is 0.
- Fade-out sample i uses g(1 − (i+1)/N), so **the last sample is exactly 0**.
- When the fades together are longer than the region, they are scaled down proportionally so they never overlap.

### EQ and presets
- Filters follow the RBJ Audio-EQ-Cookbook biquads and run through `vDSP_biquad`:
  - Peaking bands with Q = 1.
  - A 12 dB/oct Butterworth high-pass.
- **iPhone Speaker Optimized** uses the spec table: HP 55 Hz; 80 Hz −2 dB, 180 Hz +1.5, 250 Hz +2, 400 Hz +1, 1 kHz 0, 2.5 kHz +1, 4 kHz +1, 16 kHz −1. These are **experimental starting values, not a measured iPhone calibration**.
- Editing any processing control turns the preset into *Custom*.

### Loudness normalization (off by default)
- Pure gain to the target (default −12 LUFS, range −20 to −8). There is no compression.
- Without the limiter, the gain stops where the true peak reaches the ceiling (default −1 dBTP), and the UI explains that the target wasn't reached.
- With the limiter on, the limiter enforces the ceiling.

### Peak limiter (off by default)
- Look-ahead brick-wall limiter:
  - 1.5 ms window.
  - Sliding minimum of the required gain, followed by a box filter of the same length. This combination guarantees |y| ≤ ceiling with a smooth attack.
  - 80 ms exponential release.
- It works on sample peaks. If 4× true peak still exceeds the ceiling by more than 0.05 dB, a small static trim is applied and reported in the UI.

## Analysis (measured, never estimated)

| Metric | Method | Verification |
|---|---|---|
| Peak, RMS (unweighted), crest factor | Exact over all samples | Sine reference values |
| Samples ≥ 0 dBFS | Count of \|x\| ≥ 1.0 | Unit test |
| Integrated loudness (LUFS) | ITU-R BS.1770-4: K-weighting derived for any sample rate (libebur128 analogue prototype), 400 ms blocks with 75 % overlap, −70 LUFS absolute gate and −10 LU relative gate, channel weights 1.0 | EBU Tech 3341 cases 1 & 2 at 44.1/48 kHz within ±0.1 LU, plus a gating case |
| True peak (dBTP) | 4× polyphase oversampling, 128-tap Kaiser-windowed sinc (β = 9), max of interpolated and original samples | fs/4 sine at 45°: sample peak −3.01 dBFS, true peak within 0.2 dB of 0 dBTP |
| Stereo correlation | Pearson ΣLR / √(ΣL²ΣR²) | +1 for identical channels, −1 for inverted |
| Spectrum | Long-term average of the mono mix: 4096-point Hann FFT, 50 % overlap, 1/6-octave bands from 20 Hz | Peak band at 1 kHz for a 1 kHz tone |
| Estimated size | bitrate × duration / 8 (audio data only; labelled as an estimate) | The actual size is shown after export |

Metrics are computed on the selected region, for the original and the processed audio side by side.

## Encoding

The native path (`AudioEncodingService.encodeNative`) works like this:

1. `ExtAudioFileCreateWithURL(kAudioFileM4AType)` with an ASBD of `kAudioFormatMPEG4AAC` (AAC-LC, 1024 frames per packet). HE-AAC is never used.
2. The client format is Float32 non-interleaved at the source rate. ExtAudioFile resamples, at Max SRC quality, only when a lower output rate is chosen. **Upsampling is refused.**
3. The app configures the underlying `AudioConverter`:
   - `kAudioCodecPropertyBitRateControlMode = kAudioCodecBitRateControlMode_VariableConstrained` (the same as `afconvert -s 2`).
   - `kAudioConverterCodecQuality = kAudioConverterQuality_Max` (127, the same as `-q 127`).
   - `kAudioConverterEncodeBitRate = 256000` (the same as `-b 256000`).
4. The changes are committed with `kExtAudioFileProperty_ConverterConfig = NULL`.
5. Bitrate and control mode are **read back and verified**; export fails if either was not accepted.
6. Supported bitrates and sample rates are queried from the encoder (`kAudioConverterApplicableEncodeBitRates`, `kAudioFormatProperty_AvailableEncodeSampleRates`). The export dialog only offers, and only accepts, combinations the encoder reports. Examples: stereo at 44.1 kHz allows 64–320 kbps; mono allows 32–256 kbps.
7. The title (the ringtone name) and the artist (from the source, when present) are written through the AudioFile info dictionary. Source artwork and other tags are dropped.

### Verified encoder facts (this machine: macOS 27.3, Xcode 27.3)

- **Codec quality:** the AAC encoder accepts quality 127 but reads back **96**, its highest internal tier. `afconvert -q 127` behaves the same way internally.
- **Priming and padding:** the packet table records **2112 priming frames** plus a remainder, so the exported duration equals the selection to the sample. For example, the reference 29.000 s export has 1,278,900 valid frames, 2112 priming frames and 12 remainder frames.
- **Comparison with afconvert:** with identical input, the native path and `afconvert -f m4af -d aac -b 256000 -s 2 -q 127` produce **identical AAC packets except the final 2 (end-of-stream flush)** when run standalone. Inside the XCTest host, 174 of 433 packets were identical. The decoded outputs differ by −91 dB relative to the signal, which is inaudible. The cause of the in-host divergence was not identified.
- **Constrained VBR averages:** average bitrates depend on content. Tonal test signals average about 72 % of the target. The reference music export averaged 262 kbps for a 256 kbps target.

### Validation after export

The `.partial` file is reopened and checked before it is moved into place:
- Codec is AAC-LC.
- Sample rate and channel count match the request.
- Valid frames (packet table) match the selection duration within 1 ms; in practice they match exactly.
- The file contains audio data.

### Fallback

If the native converter can't be configured, `/usr/bin/afconvert` runs through `Process` with an argument array and no shell. Its input is a temporary Float32 WAV in a private temp folder, which is always deleted. The fallback produces the same validated AAC-LC output, but without a title tag.

## Reference use case (spec §16)

`PsychodelicVision VIP.mp3`, 00:00:01.000–00:00:30.000, fade-out 2 s linear, Original Fidelity, iTunes Plus Compatible 256 kbps:

| Check | Result |
|---|---|
| Output file | `PsychodelicVision VIP.m4r`, 1,008,503 bytes |
| Duration | 29.000 s exactly (1,278,900 frames) |
| Format | MPEG-4 AAC-LC, 44.1 kHz stereo |
| Bitrate | 262 kbps average |
| Loudness outside the fade | −15.42 LUFS source vs −15.43 LUFS export |
| RMS | −17.12 dBFS for both |
| Bass | every 1/6-octave band below 250 Hz within 0.5 dB of the source |

<p align="center"><img src="docs/images/icon.png" width="128" alt="Ring icon: a sound wave inside a ring"></p>

<h1 align="center">Ring</h1>

<p align="center">Turn any song into an iPhone ringtone. Ring finds the best part, plays it the way your iPhone will, and exports it in a click.</p>

<p align="center"><a href="https://github.com/mehedee/Ring/releases/latest"><b>Download for Mac</b></a>, macOS 15 or later, Apple silicon and Intel</p>

![Ring with a song open, the best part selected and three suggestions below the waveform](docs/images/editor.png)

## It finds the part worth ringing

- **Three picks for every song.** Ring listens for the places where the music lifts, the parts that repeat, and the strong beats, then opens on the best one. Each pick says why it was chosen.
- **Ask in plain words.** "Something calmer, about 15 seconds" or "more energy near the end" gives you new picks. One-tap choices cover the common wishes.
- **Clean starts.** Every pick begins on a beat, so nothing sounds cut off.
- **Private.** The analysis runs on your Mac. Your audio never leaves it.

![Asking for a calmer 15 second clip](docs/images/ask.png)

## What you hear is what will ring

- **Processed or Original.** Processed is the clip as your iPhone will play it, with its fades and sound settings. Original is the same clip, untouched. Switching keeps your place.
- **Always the clip.** Play never wanders into the rest of the song.
- **Changes while it plays.** Adjust the sound and hear it at once.

## Songs from anywhere

- **Your files.** MP3, WAV, AIFF, M4A, AAC, Apple Lossless, FLAC and CAF, by drag and drop or from the file picker.
- **A YouTube link.** Paste it in the start window and Ring brings in only the audio. Please download only what you have the right to use.

## A waveform that feels like glass

- Native Liquid Glass on macOS 26 and later, with a translucent window on macOS 15.
- The playhead glides at up to 120 frames a second on ProMotion displays.
- Fades shape the bars, so the clip looks the way it sounds.
- Three waveform colors: Ice, Champagne and Orchid. Two icons: Midnight and Pearl.

## Simple first, precise when you want it

![The Sound panel beside the waveform](docs/images/sound.png)

- Exact start, end and length, down to the millisecond, with steps of 0.1, 0.5 or 1 second.
- Presets, a Louder on iPhone switch, fades with four curves, an eight-band equalizer, loudness normalization and a peak limiter.
- Peak, true peak, loudness, crest factor and spectrum, before and after.
- All of it stays out of sight until you ask.

## Export that respects your sound

- iPhone ringtone files (`.m4r`) made by Apple's own AAC encoder at 256 kbps, or the bitrate you choose.
- The default changes nothing but the length and a two second fade-out.
- Every file is checked after it is written, and an existing file is never replaced.
- Send to iPhone over AirDrop from the result.
- **Clean up after each export**, if you like: Ring clears its cache and deletes the song it downloaded. Your ringtones and your own files stay.

## Private by design

No account, no tracking, no ads. Ring goes online only when you import a link or choose Check for Updates.

## For developers

Swift 6, SwiftUI and AppKit, with no third-party libraries in the app. YouTube import uses two bundled programs, [yt-dlp](https://github.com/yt-dlp/yt-dlp) and [Deno](https://github.com/denoland/deno); see [their notices](THIRD_PARTY_NOTICES.md). How it is put together: [architecture](docs/ARCHITECTURE.md) and [audio](docs/AUDIO.md). Build and test commands are in [CLAUDE.md](CLAUDE.md).

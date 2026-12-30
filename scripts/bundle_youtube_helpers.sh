#!/bin/bash
# Installs checksum-pinned universal helpers in an already built Ring app, then signs both from the inside out.
# SIGN_ID   signing identity, default "-" (ad-hoc, for this Mac only).
set -euo pipefail
APP="${1:?Usage: bundle_youtube_helpers.sh path/to/Ring.app}"
SIGN_ID="${SIGN_ID:--}"
SIGN=(codesign --force --options runtime --sign "$SIGN_ID")
[[ "$SIGN_ID" == "-" ]] || SIGN+=(--timestamp)
[[ -f "$APP/Contents/Info.plist" ]] || { echo "App bundle not found: $APP" >&2; exit 1; }
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CACHE="$ROOT/build/YouTubeHelpers"
mkdir -p "$CACHE"
WORK="$(mktemp -d "$CACHE/stage.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

fetch() {
    local name="$1" url="$2" sha="$3"
    if [[ -f "$CACHE/$name" ]] && (cd "$CACHE" && echo "$sha  $name" | shasum -a 256 -c -s); then
        return
    fi
    curl --fail --location --retry 2 --proto '=https' --proto-redir '=https' "$url" -o "$WORK/$name"
    (cd "$WORK" && echo "$sha  $name" | shasum -a 256 -c)
    mv "$WORK/$name" "$CACHE/$name"
}

YTDLP_RELEASE=https://github.com/yt-dlp/yt-dlp/releases/download/2026.12.12
DENO_RELEASE=https://github.com/denoland/deno/releases/download/v2.9.10
fetch yt-dlp_macos "$YTDLP_RELEASE/yt-dlp_macos" 1f5896e8d8f6a29c97ce1b9831923284cbe852d086a52b9d7286065e5bbed619
fetch deno-aarch64-apple-darwin.zip "$DENO_RELEASE/deno-aarch64-apple-darwin.zip" ca251cc3a3e5372d6e3e45fe897f618b85b810996d23397d5c07c2581e7d0b85
fetch deno-x86_64-apple-darwin.zip "$DENO_RELEASE/deno-x86_64-apple-darwin.zip" 23cf3f22b41bed39eb3b417f75420125241a6813f82d2e13c582b3d7da54f26c

unzip -p "$CACHE/deno-aarch64-apple-darwin.zip" deno > "$WORK/deno-arm64"
unzip -p "$CACHE/deno-x86_64-apple-darwin.zip" deno > "$WORK/deno-x86_64"
lipo -create "$WORK/deno-arm64" "$WORK/deno-x86_64" -output "$WORK/deno"
cp "$CACHE/yt-dlp_macos" "$WORK/yt-dlp"
for helper in yt-dlp deno; do
    chmod 755 "$WORK/$helper"
    archs=" $(lipo -archs "$WORK/$helper") "
    if [[ "$archs" != *" arm64 "* || "$archs" != *" x86_64 "* ]]; then
        echo "Expected a universal binary for $helper" >&2
        exit 1
    fi
    # yt-dlp unpacks and loads its own Python, and Deno compiles JavaScript, so both need these hardened runtime exceptions.
    "${SIGN[@]}" --entitlements "$ROOT/scripts/helpers.entitlements" "$WORK/$helper"
done
mkdir -p "$APP/Contents/Helpers"
cp "$WORK/yt-dlp" "$WORK/deno" "$APP/Contents/Helpers/"
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$APP/Contents/Resources/"
# Without entitlements: Xcode adds one for debugging, which notarization refuses.
"${SIGN[@]}" "$APP"
codesign --verify --deep --strict "$APP"

# Third-party software in Ring

The downloadable Ring app includes two separate command line programs in `Ring.app/Contents/Helpers`. Ring starts them only when you import from a YouTube link. They are unmodified except for code signing.

## yt-dlp 2026.12.12

- Project and source: https://github.com/yt-dlp/yt-dlp/tree/2026.12.12
- yt-dlp itself is released into the public domain under the Unlicense: https://github.com/yt-dlp/yt-dlp/blob/2026.12.12/LICENSE
- The packaged macOS program also contains components under other licenses, including the GNU General Public License version 3 or later, so the program as a whole is distributed under GPLv3+. Their notices: https://github.com/yt-dlp/yt-dlp/blob/2026.12.12/THIRD_PARTY_LICENSES.txt
- License text: https://www.gnu.org/licenses/gpl-3.0.html

## Deno 2.9.10

- Project and source: https://github.com/denoland/deno/tree/v2.9.10
- License: MIT, https://github.com/denoland/deno/blob/v2.9.10/LICENSE.md

The exact downloads and their checksums are in `scripts/bundle_youtube_helpers.sh`.

# Third-party notices

Zivlet is licensed GPL-3.0-or-later (see `LICENSE`). This file lists the third-party components it ships, with their
versions and licences. You can read their licence texts in the app: click **Acknowledgements…** in Settings › Advanced.

## What ships in the app

Zivlet bundles the components below. Their licence texts ship in the app (`Contents/Resources/Licenses/`, generated
by `Scripts/collect-licences.sh` from `Vendor/licenses.json`), and `Scripts/licence-gate.sh` checks the manifest
against `Vendor/versions.lock` on every build of the media helpers. `Scripts/source-bundle.sh` writes the
corresponding source for a release: this repository at the tag, every pinned upstream tarball and the Rust crates.
Besides these, the app links only Apple system frameworks and the Swift runtime libraries that ship with macOS.

| Component | Version | Licence (SPDX) | How it ships | Notes |
|---|---|---|---|---|
| FFmpeg (libav\*, ffmpeg, ffprobe) | 9.0.2 | GPL-3.0-or-later (built with `--enable-gpl --enable-version3`) | `Contents/Helpers` and `Contents/Frameworks` | Network protocols and the hls, dash, sdp, rtsp and rtp demuxers disabled; one input device (lavfi). This GPL build is one reason Zivlet is GPL-3.0-or-later |
| x264 | stable at `b35605ac` | GPL-2.0-or-later | inside libavcodec | |
| libvpx | 1.17.0 | BSD-3-Clause | inside libavcodec | PATENTS file included |
| SVT-AV1 | 4.2.0 | BSD-3-Clause-Clear + AOMedia Patent License 1.0 | inside libavcodec | |
| dav1d | 1.5.4 | BSD-2-Clause | inside libavcodec | |
| Opus | 1.6.1 | BSD-3-Clause | inside libavcodec | |
| libogg / libvorbis | 1.3.6 / 1.3.7 | BSD-3-Clause | inside libavcodec | |
| LAME | 3.100 | LGPL-2.0-or-later | inside libavcodec | |
| zimg | 3.0.6 | WTFPL | inside libavfilter | |
| libwebp (+ mux, demux, sharpyuv) | 1.6.0 | BSD-3-Clause | static library linked into the app (`CWebP`) and inside libavcodec | WebP output |
| resvg / usvg / tiny-skia and their crates | 0.47.0 | resvg Apache-2.0 OR MIT; tiny-skia BSD-3-Clause; the other crates MIT, Apache-2.0, Zlib or BSD (the full list is in `rust-crates.txt` in the app) | static library linked into the app (`CZivletSVG`, through Zivlet's own `zivlet-svg` crate, GPL-3.0-or-later) | SVG input; only `data:` image references are loaded |
| qpdf | 12.4.2 | Apache-2.0 AND MIT AND RSA-MD (taken under Apache-2.0; the MIT part is its embedded SHA-2 code from sphlib; its Rijndael code is public domain; its MD5 code is derived from the RSA Data Security, Inc. MD5 Message-Digest Algorithm, and RSA's notice for it is reproduced in the app's `qpdf.txt`, and the acknowledgements page names it as that notice asks) | static library (`CQPDF`) linked only into the converter (`ZivletWorker`), through Zivlet's own small C++ wrapper (`CZivletPDF`) | PDF tools: lock, unlock, change password, merge, split, compress and checks. Built with its native crypto only (no OpenSSL, no GnuTLS). `NOTICE.md` reproduced verbatim. qpdf's `qtest` test tool (Artistic-2.0) is neither built nor shipped. Built once from the pinned, signature-checked source (arm64, macOS 26.0, build paths mapped away) |
| libjpeg-turbo | 3.2.0 | IJG AND BSD-3-Clause AND Zlib | static, inside `CQPDF` with qpdf | The libjpeg API library only (no tools, no TurboJPEG API). This software is based in part on the work of the Independent JPEG Group. `README.ijg` is reproduced in the app's `libjpeg-turbo.txt`, and the sentence above is on the app's acknowledgements page, as the IJG licence asks of a binary. Built with qpdf the same way |
| libarchive | 3.8.11 | BSD-2-Clause AND BSD-3-Clause AND (CC0-1.0 OR Apache-2.0) (four files, among them archive_entry.c, also carry a three-clause notice of the University of California, and others the two-clause notices of The NetBSD Foundation, Thomas Moestl and Yann Collet; all are reproduced in the app's `libarchive.txt`, which also lists every holder the file headers name; the 7z branch filters come from XZ under 0BSD; the BLAKE2 files are taken under CC0-1.0; the date parser and the PPMd code are public domain) | static library (`CArchive`) linked only into the converter (`ZivletWorker`) | Reads and writes archives. Zivlet patches libarchive so names are stored in Unicode NFC (`Vendor/patches/libarchive-3.8.11-nfc-names.patch`). Built with Apple's CommonCrypto only (no OpenSSL, no Nettle), without lzo, XML or ACL support and without its tools, once from the pinned, signature-checked source (arm64, macOS 26.0, build paths mapped away) |
| xz (liblzma only) | 5.8.4 | 0BSD | static, inside `CArchive` with libarchive | xz and LZMA data, also inside 7z archives. None of the xz command-line tools or scripts, some of which are under the GPL or LGPL, is built or shipped. This software includes code from XZ Utils <https://tukaani.org/xz/> |
| zstd | 1.5.7 | BSD-3-Clause OR GPL-2.0-only (taken under BSD-3-Clause) | static, inside `CArchive` with libarchive | Zstandard data. The library only, without its legacy formats, its dictionary builder and its tools |
| lz4 | 1.10.0 | BSD-2-Clause (the library in `lib/`; the lz4 tool, GPL-2.0-or-later, is neither built nor shipped) | static, inside `CArchive` with libarchive | LZ4 data. Upstream publishes no signature, so its SHA-256 is the only check |
| Sparkle | 2.10.0 | MIT (includes bsdiff, BSD-2-Clause) | `Contents/Frameworks/Sparkle.framework` (from its Swift package, checksum-verified; thinned to arm64, XPC services removed) | Updates. Started only when the build has a real feed and EdDSA public key; this repository's builds have neither, so the updater never runs. The pinned tarball's release tools sign the appcast. Full LICENSE reproduced |

Zivlet's Finder extension (`Contents/PlugIns/ZivletFinder.appex`) also contains work taken from another project. It is
source and documents rather than a pinned library, so it is not in `Vendor/licenses.json`:

| Work | Version | Licence (SPDX) | What is used |
|---|---|---|---|
| [MacNewFile](https://github.com/GarfieldFluffJr/MacNewFile) by GarfieldFluffJr | commit `9ae35d29` (2026-04-14) | GPL-3.0 (text in `LICENSE`) | The whole-disk menu and volume polling, adapted in `FinderMenuController.swift`; the Word and Excel parts in `Scripts/make-office-templates.py`; `Blank.pages` and `Blank.numbers`, unchanged |

Sounds and images that are Zivlet's own, so no third-party licence applies:

- Highlight tick: synthesized at runtime by Zivlet's own code (`ToneSynth`); no recorded sample is bundled.
- Onboarding practice file: drawn at first use by Zivlet's own code (`OnboardingSample`, a gradient and the word
  "Practice"); no image is bundled.
- Menu bar, Settings and HUD symbols: SF Symbols from the system, used under Apple's terms for apps on its platforms.

Tools used during development, not distributed with Zivlet:

| Component | Licence (SPDX) | Use |
|---|---|---|
| FFmpeg / ffprobe from Homebrew | GPL or LGPL, depending on how your copy was built | `make smoke`, and Debug builds made without `make vendor` (`ZIVLET_FFMPEG_DIR` or Homebrew). Release builds never use it |
| XcodeGen | MIT | Generates `Zivlet.xcodeproj` from `project.yml` |
| swift-format | Apache-2.0 | `make format` / `make lint` (ships with the Xcode toolchain) |
| CMake, Meson, Ninja, Autoconf, Automake, GNU libtool, pkgconf, Rust | various free licences | Build the vendored libraries (`Vendor/check-tools.sh`); nothing from them is linked |

## Not accepted

These are never bundled:

- fdk-aac (non-free licence);
- unRAR (its licence is not GPL-compatible);
- any ffmpeg built with `--enable-nonfree`.

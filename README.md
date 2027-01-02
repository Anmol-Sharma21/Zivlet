<div align="center">

<img src="docs/images/wheel-convert.png" width="220" alt="Zivlet's convert wheel for a HEIC photo: JPG, PNG, WebP, TIFF, AVIF, BMP and PDF around the centre">
&nbsp;&nbsp;&nbsp;&nbsp;
<img src="docs/images/wheel-actions.png" width="220" alt="Zivlet's actions wheel: AirDrop, Box, Copy, Move, Copy Path and Terminal">

# Zivlet

**Convert, read and protect files without leaving Finder.**

Drag your files, tap a key, then drop them on a slice.

[![Licence: GPL-3.0-or-later](https://img.shields.io/badge/licence-GPL--3.0--or--later-blue)](LICENSE)
![macOS 26 or later](https://img.shields.io/badge/macOS-26%2B-111111?logo=apple)
![Apple silicon](https://img.shields.io/badge/Apple%20silicon-native-111111)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)

</div>

---

Zivlet is a free, open-source file utility for macOS. Start dragging files in Finder, tap a modifier key, and a
Liquid Glass wheel opens at the pointer. Drop the files on a slice and the job is done: converted, compressed,
merged, unlocked, extracted or read. Results are saved next to the originals and progress shows at the notch. You
never open an app window to get started.

Everything runs on your Mac. There is no account, no telemetry and no cloud service.

| | What you can do |
|---|---|
| **Convert** | More than 180 conversions across images, audio, video, PDFs and archives |
| **PDF tools** | Merge, split, compress, lock, unlock, and turn pages into images or text |
| **Protect** | Put a password on PDFs, Word, Excel and PowerPoint files, or lock anything in an AES-256 ZIP |
| **Archives** | Extract ZIP, 7z, RAR, TAR and many more, and convert between archive formats |
| **Read** | Copy text out of photos and scans in English and Hindi, and read QR codes and barcodes |
| **Organise** | Gather files in the Drop Box, AirDrop them, and copy or move them with Undo |
| **Finder menu** | Right-click to convert, run a tool, or create a new file or folder |
| **Terminal** | Do the same work from scripts with the `zivlet` command |

## Contents

- [Install](#install)
- [How it works](#how-it-works)
- [Features](#features)
- [Supported formats](#supported-formats)
- [Privacy and safety](#privacy-and-safety)
- [What's next](#whats-next)
- [Documentation](#documentation)
- [Build from source](#build-from-source)
- [Contributing and security](#contributing-and-security)
- [Licence](#licence)

## Install

You need a Mac with Apple silicon and macOS 26 or later.

1. Download the DMG or the ZIP from [Releases](https://github.com/Anmol-Sharma21/Zivlet/releases) and drag Zivlet
   to Applications.
2. Open Zivlet. If macOS blocks it, go to **System Settings › Privacy & Security** and click **Open Anyway**. You
   only do this once.

FFmpeg and every other engine are included, so there is nothing else to install.

## How it works

```mermaid
flowchart LR
    A["Drag files<br/>in Finder"] --> B["Tap ⇧, ⌘ or ⌃"]
    B --> C["A wheel opens<br/>at the pointer"]
    C --> D["Drop on<br/>a slice"]
    D --> E["The result is saved<br/>next to the original"]
```

Each key opens a different wheel. You can change the keys in Settings.

| Key | Wheel | What it offers |
|---|---|---|
| ⇧ Shift | **Convert** | Only the formats the files you hold can become |
| ⌘ Command | **Tools** | Copy Text, Read QR, Lock · Unlock, Compress, Merge, Split and Extract |
| ⌃ Control | **Actions** | AirDrop, Drop Box, Copy to, Move to, Copy Path, Open in Terminal, Lock |

## Features

### Convert in one gesture

Drop one file or a hundred. The wheel shows only the formats your files can become.

- **Results beside the originals:** each file gets its own result with a clear name in the same folder. If that
  folder is read-only, Zivlet saves to a folder you choose instead.
- **Cancel and Undo:** stop a job while it runs, or undo it afterwards to remove what it wrote.
- **Camera raw and vector input:** DNG photos and SVG drawings convert to every image format.
- **Locked files too:** drop a locked PDF or ZIP and Zivlet asks for its password, then converts it.

### Results at the notch

<p align="center">
  <img src="docs/images/notch-result.png" width="380" alt="A result card at the notch: Saved photo.jpg, 2.1 MB to 640 KB, with Undo, Show in Finder, Open and Copy buttons">
</p>

Progress appears in the notch, with Cancel always in reach. When the job ends, a card shows what was saved and how the
size changed, with one-click **Undo**, **Show in Finder**, **Open** and **Copy**. On a Mac without a notch, the same
card appears at the top of the screen. If you prefer, cards can appear where you dropped the files instead.

### PDF tools

- **Merge** PDFs in the order you choose.
- **Split** a PDF into every page, every few pages, or the page ranges you type.
- **Compress** with Light, Balanced or Strong, or choose Lossless to leave the pictures untouched.
- **Convert** pages to JPG or PNG, or pull the text out as TXT or Markdown. Scanned pages are read with on-device text
  recognition.

Zivlet tells you when something needs care, such as a form or a digital signature that a change would affect.

### Lock and unlock files

<p align="center">
  <img src="docs/images/lock-sheet.png" width="300" alt="The Lock sheet for Budget 2026.pdf: a suggested password, a strength meter and printing, copying and editing permissions">
  &nbsp;&nbsp;
  <img src="docs/images/lock-result.png" width="380" alt="A result card: Locked with AES-256, Budget 2026 Locked.pdf">
</p>

| You drop | What Zivlet does |
|---|---|
| **PDF** | Locks it with AES-256. You choose whether printing, copying and editing are allowed |
| **Word, Excel, PowerPoint** | Locks it with Office's own AES-256 password protection |
| **Anything else, or a mix** | Wraps the files and folders in a ZIP locked with AES-256 |

- **Unlock** removes a password you know, from one file or a whole batch. **Change** replaces it.
- **Suggest** offers a strong password you can copy, and a meter shows the strength of the one you type.
- The original is never touched: the locked or unlocked copy is saved next to it.
- Zivlet never logs or stores a password.

### Archives

- **Extract** ZIP, 7z, RAR, TAR, ISO, CAB and more in one drop. An archive with one folder gives you that folder, not a
  folder inside a folder.
- **Convert** between ZIP, TAR and TAR.GZ, and turn RAR into any of them.
- **Safe by design:** entries that try to write outside their folder are left out, and archive bombs are stopped. The
  result tells you if anything was left out. Links inside the folder stay, so a zipped Mac app comes out whole.
- **Names that survive:** accented file names look right on Windows and Linux too.

### Copy Text

<p align="center">
  <img src="docs/images/copy-text.png" width="380" alt="A Text copied card showing a line that mixes Hindi and English, 64 characters, read as Hindi and English">
</p>

Copy Text pulls the words out of photos, screenshots, scans and PDFs, and puts them on the clipboard. It uses Apple's
on-device text recognition, so nothing is uploaded. It reads **English and Hindi**, even when both are mixed in one
sentence.

- Hold **⌥** while you drop to also save a `.txt` file next to each input.
- **Show All** opens the full text when it is longer than the card.
- Copy Text never logs or stores the text it reads.

### Read QR and barcodes

<p align="center">
  <img src="docs/images/read-qr.png" width="340" alt="Three codes found in two files: a web link and an email address in a PDF, and a Code 128 barcode in a PNG">
</p>

Read QR finds QR codes and barcodes in images and in every page of a PDF. Web links open with one click, and
everything else can be copied. **Copy All** collects every code from every file you dropped.

### Drop Box

<p align="center">
  <img src="docs/images/drop-box.png" width="384" alt="The Drop Box holding eight files of different kinds, with share, AirDrop, copy, move and trash buttons">
</p>

A shelf at the top of the screen for files you're gathering. Drag files toward the notch, or drop them on **BOX** in
the actions wheel, and they wait there until you need them. You can switch between a grid and a list, select some or
all of them, and share, AirDrop, copy, move or trash them in one go. You can also drag them back out to wherever they
belong.

### Finder right-click menu

Prefer a menu? Right-click in Finder.

- **On files:** convert them, run a tool, or use AirDrop, the Drop Box, Copy to, Move to, Copy Path and Open in
  Terminal.
- **On an empty spot:** create a **New File**: text, Markdown, rich text, Word, Excel, PowerPoint, Pages, Numbers, CSV,
  JSON or HTML. Or choose **Other…** and type any name, such as `todo.yaml`.
- **On a folder:** create a **New Folder** or a **New File** inside it.

### Terminal

Press **Install** next to *Command-line tool* in **Settings › Advanced**, then use `zivlet` in Terminal and in scripts:

```sh
zivlet convert *.heic --to jpg
zivlet merge jan.pdf feb.pdf
zivlet extract photos.zip
zivlet text receipt.png
```

It never overwrites a file, asks for passwords without showing them, and prints JSON with `--json`. See
[Zivlet in Terminal](docs/guide/command-line.md).

### Made for the Mac

- The wheels and the notch use Liquid Glass, or you can pick a solid style. Zivlet follows Reduce Motion and
  Increase Contrast.
- A soft tick sounds and the trackpad gives a light tap as each slice lights up. You can turn both off.
- Zivlet starts at login if you want it to, and lives in the menu bar.

## Supported formats

| Family | Converts between | Also |
|---|---|---|
| **Images** | JPG, PNG, WebP, HEIC, TIFF, AVIF, BMP | Any image to PDF. DNG (camera raw) and SVG as inputs |
| **Audio** | MP3, M4A, WAV, FLAC, Ogg, Opus, AIFF, WMA | |
| **Video** | MP4, MOV, MKV, WebM, AVI, WMV | Video to animated GIF and GIF to video. Extract the audio as MP3 |
| **PDF** | To JPG, PNG, TXT and Markdown | Merge, split, compress, lock and unlock |
| **Office** | | Lock, unlock and change passwords for Word, Excel and PowerPoint (DOCX, XLSX, PPTX) |
| **Archives** | ZIP, TAR, TAR.GZ | RAR as an input. Extracts ZIP, 7z, RAR, TAR, GZ, BZ2, XZ, ZST, LZ4, ISO, CAB, LHA and CPIO |

## Privacy and safety

- **On your Mac only.** Your files are never uploaded, and every feature works offline.
- **No account, no telemetry, no analytics.**
- **Few permissions.** The app itself isn't sandboxed, but it works only on the files you give it and saves results
  next to them, or in the folder you choose. macOS may ask you before Zivlet uses a protected place, such as Desktop,
  Documents, Downloads or an external disk.
- **Sandboxed parsing.** Pictures, PDFs, Office files and archives are opened in a separate process inside the macOS
  sandbox, which gets only the files of your jobs. If the sandbox isn't there, the job fails. See
  [how Zivlet opens files safely](docs/guide/file-safety.md), including what this does not stop.
  Video and audio go to FFmpeg, which has a sandbox of its own.
- **Checked dependencies.** Every bundled library is built from source pinned by SHA-256. A licence gate checks each
  one, and its licence ships with the app (see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)).
- **Tested.** More than 3,000 automated tests cover the app's engines, naming, safety rules and interface.

## What's next

Zivlet keeps growing. These features are planned, and every one of them will run on your Mac too.

### Coming next

| Area | Features |
|---|---|
| **Images** | Resize, crop, remove the background, stitch into one long image, contact sheets, and images to animated GIF |
| **Video** | Trim, crop, change speed, split, join, mute, save frames, and turn photos and clips into a Reel |
| **Audio** | Trim, join, even out the volume, and remove silences |
| **PDF** | Combine images and PDFs into one file, reorder and rotate pages, and make scans searchable |
| **Sharing** | **Fit for…** presets that bring a file under a size limit or into an Instagram shape |
| **Files** | Batch rename with a preview, and view, edit or remove metadata |
| **Your way** | Custom wheels and a history of what you converted |

### Further ahead

- **Documents:** convert Word, Pages, Markdown, EPUB, PowerPoint and spreadsheet files.
- **Photo editing:** adjust, annotate, add backgrounds and make collages.
- **Redaction:** hide faces and private details in photos and videos, and bleep audio.
- **Transcription:** turn speech into text and subtitles, and meetings into notes with speaker labels.
- **Automation:** Shortcuts actions.
- **More languages** for the app.

Have an idea? [Open an issue](https://github.com/Anmol-Sharma21/Zivlet/issues).

## Documentation

- [User guide](docs/README.md): every feature, step by step
- [How Zivlet works](docs/how-it-works.md): what happens to a file, the engines, and how your originals are kept safe

## Build from source

You need an Apple-silicon Mac with macOS 26 or later, Xcode 27 at `/Applications/Xcode.app`, XcodeGen, and the
tools that build the bundled libraries:

```sh
brew install xcodegen cmake meson ninja autoconf automake libtool pkgconf rust
```

`Vendor/check-tools.sh` names anything missing. Export `DEVELOPER_DIR` before you run `swift`, `xcodebuild` or
`make`:

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
make vendor   # build FFmpeg, libwebp, the SVG renderer, qpdf and libarchive from pinned sources
make app      # build an ad-hoc-signed Debug app under build/DerivedData
```

| Step | Command |
|---|---|
| Unit tests | `make test` (runs `swift test` in `Packages/ZivletKit`) |
| Coverage gate | `make coverage` (fails if any gated module drops below 80 % line coverage) |
| Lint | `make lint` (`swift format lint --strict` plus a log-privacy check). `make format` fixes formatting |
| App | `make app` (XcodeGen generates `Zivlet.xcodeproj` from `project.yml`, then xcodebuild builds the Debug app) |
| Bundled libraries | `make vendor` builds every bundled engine: FFmpeg 9.0.2 and its codecs, libwebp, the resvg-based SVG renderer, qpdf, and libarchive with its compression libraries. It rebuilds only what is missing or stale. `make vendor-test` runs the vendor script tests |
| Release check | `make release-check` fails if a Release build refers to a Homebrew path or misses a bundled helper or library |

Sources are downloaded into `Vendor/downloads` and checked against the SHA-256 in `Vendor/versions.lock`. Every app
build copies the bundled `ffmpeg` and `ffprobe` into `Contents/Helpers` and their libraries into
`Contents/Frameworks`. A Debug build looks for ffmpeg in this order:

1. the app's bundled helpers;
2. the directory named by `ZIVLET_FFMPEG_DIR`;
3. a Homebrew install (`brew install ffmpeg`).

Release builds trust only the bundled helpers. Image conversions don't need any external tool.

## Contributing and security

- Contributions are accepted under the Developer Certificate of Origin. See [CONTRIBUTING.md](CONTRIBUTING.md).
- Report vulnerabilities privately. See [SECURITY.md](SECURITY.md).
- Third-party components and their licences are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Licence

Zivlet is free software. You can redistribute it and/or modify it under the terms of the GNU General Public License
as published by the Free Software Foundation, either version 3 of the License or (at your option) any later version.
See [LICENSE](LICENSE).

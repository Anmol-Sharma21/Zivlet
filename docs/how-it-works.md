# How Zivlet works

What happens to a file between the drop and the result, and how your originals are kept safe.

## From drop to result

```mermaid
flowchart LR
    A["Drag and tap a key"] --> B["Wheel shows what<br/>these files can become"]
    B --> C["Check the files"]
    C --> D["Work on a<br/>private copy"]
    D --> E["Check the output"]
    E --> F["Move it into place"]
    F --> G["Result card<br/>with Undo"]
```

1. **The wheel.** Zivlet watches for a drag of files together with a modifier key. The wheel offers only what every file
   you hold can become.
2. **Checks before work.** A file's contents must match its extension, and there must be enough free space. A locked file
   asks for its password first.
3. **The work.** Output is written to a private staging folder, never straight to its final place.
4. **Checks after work.** The output is opened and checked. A broken or incomplete file is thrown away, not saved.
5. **Saving.** The finished file moves into place in one step, under a name that isn't taken. Nothing is overwritten.
6. **The card.** **Undo** removes the result, or puts moved files back, as long as they haven't changed since.

If a job fails, is cancelled or is cut off by a restart, its temporary files are cleaned up.

## The parts

| Part | What it does |
|---|---|
| App | The wheel, the notch, the Drop Box, Settings, and the job queue |
| Worker | A separate process that opens untrusted images, PDFs, Office files and archives. If a damaged file crashes it, the app carries on and starts a new one |
| FFmpeg helpers | Audio and video. Each run is sandboxed: it reads only its input, writes only to its own folder and has no network |
| Finder extension | The right-click menu. It passes your choice to the app, which does the work |

## The engines

| Kind of file | Engine |
|---|---|
| Images | Apple's ImageIO, with libwebp for writing WebP and resvg for SVG |
| Audio and video | FFmpeg |
| PDF | Apple's PDFKit and Quartz, and qpdf for structure and encryption |
| Word, Excel, PowerPoint | Zivlet's own code for Office's AES-256 password protection |
| Archives | libarchive |
| Text and codes | Apple's Vision, on your Mac |

All of them ship inside the app. Their versions and licences are in
[THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md).

## Passwords

- They are used for the one job and then wiped from Zivlet's memory. They are never saved, logged or put in a file name.
- New locks always use AES-256. Older protection can be opened, but not created.

## Limits on hostile files

Files from the internet can be built to cause harm, so every engine works within limits on size, memory and time. An
archive that unpacks to far more than it should is stopped, and entries that try to write outside their folder are left
out. The result says what was left out.

## Where the code is

| Folder | Contents |
|---|---|
| `App/` | The app: windows, menus and wiring |
| `Packages/ZivletKit/` | Almost all of the code, in small modules with their tests |
| `Worker/` | The worker's entry point |
| `Vendor/` | Build scripts for the bundled libraries, from pinned sources |
| `Scripts/` | Checks, packaging and licences |

In `Packages/ZivletKit/Sources`:

| Module | Role |
|---|---|
| `ZivletCore` | Formats, tools, settings and errors, as plain values |
| `ZivletEngineKit`, `Engine*` | The shared engine interface, and one engine for each kind of file |
| `ZivletRuntime` | The queue, staging, saving, Undo and clean-up |
| `ZivletIPC`, `ZivletWorkerCore` | Messages between the app and the worker. Each side checks what the other sends |
| `ZivletTrigger*`, `ZivletWheel*` | Noticing the drag, and the wheel |
| `ZivletNotch*`, `ZivletShelfCore`, `ZivletBox` | The notch and the Drop Box |
| `ZivletUI`, `ZivletSettings`, `ZivletActions` | Cards, the tool window, Settings, and actions such as AirDrop and Move |

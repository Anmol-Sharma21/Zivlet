# Zivlet in Terminal

`zivlet` does in a terminal what the app does with a drag: it converts files and runs the tools, on your Mac. Your
original files are never changed, and nothing is ever overwritten: if the name is taken, the new file gets a number.

## Install

The tool is inside the app. Open **Settings › Advanced** and press **Install** next to *Command-line tool*. That puts a
link named `zivlet` in the folder `.local/bin` in your home folder. It needs no administrator password. If something
else is called `zivlet` there, Zivlet leaves it alone and says so.

If Terminal answers `command not found`, that folder isn't on your PATH yet. Add this line to the file `.zprofile` in
your home folder, then open a new Terminal window:

```sh
export PATH="$HOME/.local/bin:$PATH"
```

**Uninstall** in the same place removes the link and nothing else. The app doesn't have to be open for the tool to work.

## Convert

```sh
zivlet convert photo.heic --to jpg
zivlet convert *.png --to webp --out-dir web
zivlet convert song.wav --to mp3
zivlet convert report.pdf --to png
```

Each new file is saved beside its original, or in the folder you give with `--out-dir`, which must exist. A PDF becomes
a folder with one picture for each page. The path of each new file is printed on a line of its own.

To see what can become what:

```sh
zivlet formats
zivlet formats --from heic
```

## Tools

| Command | What it does |
|---|---|
| `zivlet merge cover.pdf report.pdf` | Puts PDFs together, in the order you give |
| `zivlet split report.pdf` | One PDF for each page |
| `zivlet split report.pdf --pages 1-2,3-end` | One PDF for each range |
| `zivlet split report.pdf --every 2` | One PDF for every two pages |
| `zivlet split report.pdf --odd-even` | The odd pages in one PDF, the even pages in another |
| `zivlet compress scan.pdf` | A smaller copy |
| `zivlet compress scan.pdf --level strong` | `lossless`, `light`, `balanced` or `strong` |
| `zivlet compress scan.pdf --fit 2MB` | The best quality that fits in that size |
| `zivlet extract photos.zip` | The files in an archive, in a folder of its own |
| `zivlet lock report.pdf` | A copy that needs a password to open |
| `zivlet lock notes.txt Photos` | One locked ZIP of any files and folders |
| `zivlet lock *.pdf --zip` | One locked ZIP, also of files that have a lock of their own |
| `zivlet lock *.txt --zip-each` | A locked ZIP for each file |
| `zivlet unlock "report Locked.pdf"` | A copy without the password, which you need to know |
| `zivlet text receipt.png` | Prints the text in a picture or PDF |
| `zivlet qr poster.png` | Prints what QR codes and barcodes say. Links are never opened |
| `zivlet info song.wav` | Type, size, and pages, pixels or length |
| `zivlet tools --for pdf` | The tools that take a format |

Without `--level` or `--fit`, `compress` uses `balanced`, and `lossless` for a PDF with form fields or a signature. It
can't look into a locked PDF first, so that one gets `balanced`; Zivlet tells you afterwards if fields may have stopped
working. Use `--level lossless` to keep them.

`zivlet --help` lists every command, and
`zivlet split --help` explains one. `zivlet --version` prints the version.

## Archives

```sh
zivlet extract photos.zip backup.tar.gz --out-dir unpacked
zivlet extract film.part*.rar
zivlet convert site.zip --to tar
```

`extract` opens every kind of archive the app opens. Name all parts of a RAR set; together they are one archive.

Zivlet leaves some things out of an archive, and some archives can't be checked for damage. It says so on stderr, after
the path of the folder, and the exit code is still 0. With `--json` the same sentences are in `notes`, so a script can
look there. `"mayBeIncomplete":true` stands beside them when something was left out or couldn't be checked, other than a
Mac's own extras. Check that it is not there before a script deletes the original:

```json
{"data":{"items":[{"bytes":2048,"files":2,"input":"a.tar","mayBeIncomplete":true,"notes":["1 item was left out: 1 link."],"output":"/Users/you/a Extracted"}]},"ok":true,"schema":1}
```

`lock` gives PDF, Word, Excel, PowerPoint and ZIP files a password in their own format. If any other file or a folder is
among them, everything goes into one ZIP with AES-256. If one of the files is missing, no ZIP is made. The names of the
files in a locked ZIP can be read without the password. Tags, Finder comments and other extended attributes aren't put in the
ZIP. `unlock` takes the same five kinds of files.

If a ZIP was locked with the old, weak ZipCrypto, Zivlet says so after opening it, and `zivlet info` tells you before.

## Passwords

Zivlet asks for a password when it needs one. Nothing shows while you type.

A password is never part of the command, because other programs on your Mac can see that. In a script, send it to the
tool instead; the first line is the password, for every file in the command:

```sh
zivlet lock report.pdf --password-stdin < password.txt
```

## In scripts

`--json` prints one JSON document, with the errors in it too. When the command itself was wrong, `data` has only an
`error`:

```sh
zivlet convert photo.heic --to jpg --json
```

```json
{"data":{"items":[{"bytes":123456,"input":"photo.heic","output":"/Users/you/photo.jpg"}]},"ok":true,"schema":1}
```

A result made from several files, as by `merge`, `lock --zip` or a RAR set, has the list `inputs` instead of `input`.

`--progress ndjson` writes the progress to stderr, one JSON object on each line.

`zivlet text` and `zivlet qr` send exactly what the file says to a pipe or a file, hidden control characters included,
because a script needs the real text. A file from a stranger can use those to change what your terminal shows. They are
spelled out only when Zivlet prints straight to a terminal, so don't show piped text there unchecked. `--json` is the
safe form: control characters are always written as escapes in it.

Put `--` before names that begin with a dash: `zivlet convert --to jpg -- -photo.png`.

| Exit code | Meaning |
|---|---|
| 0 | Everything worked |
| 1 | At least one file failed. The others were still saved |
| 2 | The command was not written correctly |
| 3 | Zivlet can't convert or read that kind of file |
| 130 | You stopped it with Control-C. Unfinished files are removed, and what was saved before is still listed |

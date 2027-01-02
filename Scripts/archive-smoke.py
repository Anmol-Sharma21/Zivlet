#!/usr/bin/env python3
"""Archives end to end through the command-line tool of a built app: the real, signed, sandboxed worker extracts, locks,
unlocks and converts, on APFS and on an exFAT disk image. Checks the files against what went in: contents, who may run
them, quarantine, links, a signed app with a framework, and that nothing is left behind. A process that opens libarchive anywhere but in the worker
fails the run. Files are written only into a temporary folder, which is removed.
Usage: Scripts/archive-smoke.py [Zivlet.app]        (default: the Debug app of make app; about one minute)
"""
import fcntl
import io
import os
import shutil
import stat
import struct
import subprocess
import sys
import tarfile
import tempfile
import time
import unicodedata
import zipfile
import zlib

sys.dont_write_bytecode = True  # The next file is beside this one; nothing may be left there.
import archive_smoke_app as signed  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else f"{ROOT}/build/DerivedData/Build/Products/Debug/Zivlet.app")
TOOL = f"{APP}/Contents/MacOS/zivlet-cli"
WORKER = f"{APP}/Contents/XPCServices/ZivletWorker.xpc/Contents/MacOS/ZivletWorker"
# The links that stay: where each is in the folder, and what it says.
LINKS = {"inside": "run.sh", "app": "Tool.app/Contents", "caf\u00e9": "app/MacOS/Tool"}
PASSWORD = "made-up words 12"
QUARANTINE = "0083;65f0a1b2;Safari;"
SCRIPT = b"#!/bin/sh\necho it runs\n"
failures = []


def check(name, holds, detail=""):
    print(("PASS " if holds else "FAIL ") + name + ("" if holds else f": {detail}"), flush=True)
    if not holds:
        failures.append(name)


def run(*arguments, password=False):
    """The path the tool printed, or None."""
    extra = ["--password-stdin"] if password else []
    done = subprocess.run([TOOL, *arguments, *extra], input=PASSWORD + "\n" if password else "", capture_output=True,
                          text=True, timeout=300)
    paths = done.stdout.splitlines()
    return (paths[0] if len(paths) == 1 else paths) if done.returncode == 0 else None, done.stderr


def read(path):
    with open(path, "rb") as file:
        return file.read()


def mode(path):
    return stat.S_IMODE(os.lstat(path).st_mode)


def mark(path):
    done = subprocess.run(["xattr", "-p", "com.apple.quarantine", path], capture_output=True, text=True)
    return done.stdout.strip() if done.returncode == 0 else None


def quarantine(path):
    subprocess.run(["xattr", "-w", "com.apple.quarantine", QUARANTINE, path], check=True)


def everything(folder):
    yield folder
    for top, folders, files in os.walk(folder):
        for name in folders + files:
            if not name.startswith("._"):
                yield os.path.join(top, name)


# An app, a script, a private file and files that must lose a bit. Path, contents, mode in the archive, mode on APFS.
TREE = [
    ("Kit/Tool.app/Contents/Info.plist", b"<plist/>", 0o644, 0o644),
    ("Kit/Tool.app/Contents/MacOS/Tool", SCRIPT, 0o755, 0o755),
    ("Kit/run.sh", SCRIPT, 0o755, 0o755),
    ("Kit/private.key", b"made up", 0o600, 0o600),
    ("Kit/root-tool", SCRIPT, 0o4755, 0o755),
    ("Kit/open.txt", b"made up", 0o666, 0o644),
    ("Kit/.gitignore", b"build\n", 0o644, 0o644),
]


def make_zip(path):
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as archive:
        for name, data, bits, _ in TREE:
            info = zipfile.ZipInfo(name)
            info.external_attr = (stat.S_IFREG | bits) << 16
            archive.writestr(info, data)


def make_tar(path):
    with tarfile.open(path, "w:gz") as archive:
        for name, data, bits, _ in TREE:
            info = tarfile.TarInfo(name)
            info.size, info.mode = len(data), bits
            archive.addfile(info, io.BytesIO(data))
        for name, target in [*LINKS.items(), ("outside", "../../../etc/passwd"), ("root", "/etc"), ("none", "gone"),
                             ("around", "../Kit/run.sh")]:
            info = tarfile.TarInfo(f"Kit/{name}")
            info.type, info.linkname = tarfile.SYMTYPE, target
            archive.addfile(info)
        info = tarfile.TarInfo("Kit/pipe")
        info.type = tarfile.FIFOTYPE
        archive.addfile(info)


def vint(value):
    out = bytearray()
    while True:
        out.append(value & 0x7F | (0x80 if value > 0x7F else 0))
        value >>= 7
        if not value:
            return bytes(out)


def rar_block(kind, flags, fields, data=None):
    header = vint(kind) + vint(flags | (2 if data is not None else 0))
    header += (vint(len(data)) if data is not None else b"") + fields
    sized = vint(len(header)) + header
    return struct.pack("<I", zlib.crc32(sized)) + sized + (data or b"")


def make_rar_set(folder, name, data, count):
    """A RAR5 set that stores one file across all its parts."""
    size = len(data) // count + 1
    paths = []
    for index in range(count):
        part = data[index * size:(index + 1) * size]
        goes_on = index + 1 < count
        fields = vint(2 | 4) + vint(len(data)) + vint(0o100644) + struct.pack("<I", 1_700_000_000)
        fields += struct.pack("<I", zlib.crc32(part if goes_on else data))
        fields += vint(0) + vint(1) + vint(len(name)) + name.encode()
        main = vint(1 | (2 if index else 0)) + (vint(index) if index else b"")
        paths.append(f"{folder}/Set.part{index + 1}.rar")
        with open(paths[-1], "wb") as file:
            file.write(b"Rar!\x1a\x07\x01\x00" + rar_block(1, 0, main)
                       + rar_block(2, (16 if goes_on else 0) | (8 if index else 0), fields, part)
                       + rar_block(5, 0, vint(1 if goes_on else 0)))
    return paths


def links_in(folder):
    return {unicodedata.normalize("NFC", os.path.relpath(path, folder)): os.readlink(path)
            for path in everything(folder) if os.path.islink(path)}


def check_tree(name, folder, marked, keeps_modes, links):
    check(f"{name}: every file", folder is not None and all(
        read(f"{os.path.dirname(folder)}/{path}".replace("/Kit/", f"/{os.path.basename(folder)}/", 1)) == data
        for path, data, _, _ in TREE), folder)
    if folder is None:
        return
    inside = {path: folder + path[len("Kit"):] for path, *_ in TREE}
    if keeps_modes:
        wrong = {path: oct(mode(inside[path])) for path, _, _, bits in TREE if mode(inside[path]) != bits}
        check(f"{name}: who may read and run them", not wrong, wrong)
    wrong = [path for path in everything(folder) if mark(path) != (QUARANTINE if marked else None)]
    check(f"{name}: quarantine {'on every item' if marked else 'on none'}", not wrong, wrong)
    odd = [path for path in everything(folder) if not (os.path.isfile(path) or os.path.isdir(path))]
    check(f"{name}: only files and folders, and links to them", not odd, odd)
    found = links_in(folder)
    check(f"{name}: the links that stay in it and no others", found == links, found)


def check_app(volume, drive, app, keeps_modes):
    """A signed app with a framework comes out as it went in."""
    archive = f"{drive}/Greeter.zip"
    signed.pack(app, archive)
    quarantine(archive)
    done, told = run("extract", archive)
    check(f"{volume}, a signed app: nothing is left out", done is not None and "left out" not in told, told)
    if done is None:
        return
    went_in, came_out = signed.listing(app, keeps_modes), signed.listing(done, keeps_modes)
    wrong = sorted(path for path in went_in.keys() | came_out.keys() if went_in.get(path) != came_out.get(path))
    check(f"{volume}, a signed app: every item and link is the same", went_in and not wrong, wrong)
    check(f"{volume}, a signed app: its signature holds", not signed.verify(done), signed.verify(done))
    # From a copy, and never with its quarantine: the system would ask the user about it.
    copy = f"{os.path.dirname(app)}/{volume}/Greeter.app"
    subprocess.run(["ditto", done, copy], check=True)
    for path in everything(copy):
        if not os.path.islink(path) and mark(path):
            subprocess.run(["xattr", "-d", "com.apple.quarantine", path], check=True)
    answer = "it is still quarantined" if any(map(mark, everything(copy))) else signed.answer(copy)
    check(f"{volume}, a signed app: its program runs", answer.strip() == signed.LINE, answer)


def on(volume, drive, app, keeps_modes):
    """Every step on one drive."""
    plain, tar = f"{drive}/Plain.zip", f"{drive}/Links.tar.gz"
    make_zip(plain)
    make_tar(tar)
    done, _ = run("extract", plain)
    check_tree(f"{volume}, ZIP", done, False, keeps_modes, {})
    if done and keeps_modes:
        out = subprocess.run([f"{done}/Tool.app/Contents/MacOS/Tool"], capture_output=True, text=True).stdout
        check(f"{volume}, ZIP: its program runs", out == "it runs\n", out)
    quarantine(tar)
    done, told = run("extract", tar)
    check_tree(f"{volume}, TAR", done, True, keeps_modes, LINKS)
    check(f"{volume}, TAR: the other links and the pipe are told", "5 items were left out" in told, told)
    converted, told = run("convert", tar, "--to", "zip")
    check(f"{volume}, the links in a ZIP made from it", converted is not None and links_in(
        run("extract", converted)[0] or drive) == LINKS, told)
    check_app(volume, drive, app, keeps_modes)

    data = os.urandom(300_000)
    parts = make_rar_set(drive, "film.bin", data, 3)
    quarantine(parts[1])
    done, told = run("extract", *parts)
    check(f"{volume}, RAR set of three", done is not None and read(done) == data, told)
    check(f"{volume}, RAR set: a part's quarantine", done is not None and mark(done) == QUARANTINE)
    check(f"{volume}, RAR set without a part", run("extract", parts[0], parts[2])[0] is None)

    source = f"{drive}/Source"
    os.makedirs(f"{source}/deep/er")
    for path, contents in [("a.txt", b"made up"), ("deep/er/run.sh", SCRIPT)]:
        with open(f"{source}/{path}", "wb") as file:
            file.write(contents)
    os.chmod(f"{source}/deep/er/run.sh", 0o755)
    os.makedirs(f"{drive}/one")
    with open(f"{drive}/one/note.txt", "wb") as file:
        file.write(b"a note")
    quarantine(f"{drive}/one/note.txt")
    locked, told = run("lock", source, f"{drive}/one/note.txt", "--zip", password=True)
    check(f"{volume}, lock a folder and a file in one ZIP", isinstance(locked, str), told)
    if isinstance(locked, str):
        check(f"{volume}, the locked ZIP has the file's quarantine", mark(locked) == QUARANTINE, mark(locked))
        check(f"{volume}, the locked ZIP is no program", not keeps_modes or mode(locked) == 0o644, oct(mode(locked)))
        check(f"{volume}, it needs the password", run("extract", locked)[0] is None)
        opened, told = run("extract", locked, password=True)
        check(f"{volume}, it opens", opened is not None and read(f"{opened}/Source/a.txt") == b"made up"
              and read(f"{opened}/Source/deep/er/run.sh") == SCRIPT and read(f"{opened}/note.txt") == b"a note", told)
        check(f"{volume}, a locked script stays one", not keeps_modes or (
            opened is not None and mode(f"{opened}/Source/deep/er/run.sh") == 0o755))
        unlocked, told = run("unlock", locked, password=True)
        check(f"{volume}, unlock", unlocked is not None and run("extract", unlocked)[0] is not None, told)
        converted, told = run("convert", locked, "--to", "tar", password=True)
        check(f"{volume}, convert a locked ZIP", converted is not None and "Source/deep/er/run.sh" in "\n".join(
            tarfile.open(converted).getnames()), told)
    each, told = run("lock", source, f"{drive}/one/note.txt", "--zip-each", password=True)
    check(f"{volume}, a ZIP for each", isinstance(each, list) and len(each) == 2, told)
    left = [name for top, folders, files in os.walk(drive) for name in folders + files if name.startswith(".zivlet-")]
    check(f"{volume}, nothing is left behind", not left, left)


# é, Japanese, Korean and Devanagari, and a name that is decomposed in the archive already.
ACCENTS = ["R\u00e9sum\u00e9", "\u30ac\u30d1", "\ud55c\uae00", "\u0958\u095c", "Re\u0301sume\u0301 b"]


def accents(volume, drive):
    """exFAT lists such a name in another form than it was written in, and then removes nothing by the name it listed: what
    a job staged stayed there, hidden, and no other tool could remove the results."""
    folder = f"{drive}/accents"
    os.makedirs(folder)
    plain = f"{folder}/names.zip"
    with zipfile.ZipFile(plain, "w") as archive:
        for name in ACCENTS:
            archive.writestr(f"{name}.txt", b"made up")
            archive.writestr(f"{name}/{name} in/{name}.txt", b"made up")
    start = time.monotonic()
    locked, told = run("lock", plain, password=True)
    check(f"{volume}, lock accented names", locked is not None, told)
    opened, told = run("extract", locked or plain, password=True)
    count = sum(read(path) == b"made up" for path in everything(opened) if os.path.isfile(path)) if opened else 0
    check(f"{volume}, accented names are extracted", count == 2 * len(ACCENTS), (count, told))
    check(f"{volume}, accented names take no time", time.monotonic() - start < 15, time.monotonic() - start)
    check(f"{volume}, nothing is said to be left", "hidden folder" not in told, told)
    left = [name for name in os.listdir(folder) if name.startswith((".zivlet-", "._.zivlet-"))]
    check(f"{volume}, no accented name is left behind", not left, left)
    # -f: the "._" files that macOS keeps beside the items go with them, and rm then misses them under any name.
    removed = opened and subprocess.run(["/bin/rm", "-rf", opened], capture_output=True, text=True)
    check(f"{volume}, rm removes the accented results", removed and not os.path.exists(opened), removed and removed.stderr)


def sole_hindi_item(volume, drive):
    """A dotted letter and a vowel sign: FAT and exFAT list the two marks swapped, which is another text."""
    folder = f"{drive}/hindi"
    os.makedirs(folder)
    word = "\u092b\u093c\u093f\u0932\u094d\u092e"
    for kind, item, inside in [("folder", word, f"{word}/{word}.txt"), ("file", f"{word}.txt", f"{word}.txt")]:
        path = f"{folder}/{kind}.zip"
        with zipfile.ZipFile(path, "w") as archive:
            archive.writestr(inside, b"made up")
        for name in [item, f"{word} 2" if kind == "folder" else f"{word} 2.txt"]:
            opened, told = run("extract", path)
            given = opened and stored_name(opened)
            check(f"{volume}, a sole Hindi {kind} is extracted", given == name, (given, told))
    path = f"{folder}/links.tar"
    with tarfile.open(path, "w") as archive:
        member = tarfile.TarInfo(f"Films/{word}/x")
        member.size = len(b"made up")
        archive.addfile(member, io.BytesIO(b"made up"))
        for name, target in [("to", f"{word}/x"), (f"{word} 2", f"{word}/x")]:
            member = tarfile.TarInfo(f"Films/{name}")
            member.type, member.linkname = tarfile.SYMTYPE, target
            archive.addfile(member)
    opened, told = run("extract", path)
    kept = opened and [os.path.islink(link) and read(link) for link in (f"{opened}/to", f"{opened}/{word} 2")]
    check(f"{volume}, links with Hindi names stay", kept == [b"made up"] * 2 and "left out" not in told, (kept, told))


def twin_drives(box, image):
    """Two drives that macOS takes for one, as sticks written from one image are: both must work while both are there."""
    drives = []
    made = subprocess.run(["hdiutil", "create", "-type", "SPARSE", "-size", "4g", "-fs", "ExFAT", "-volname", "ZIVTWIN", "-quiet", image])
    try:
        for number in (1, 2):
            copy, drive = f"{box}/twin{number}.sparseimage", f"{box}/twin{number}"
            shutil.copyfile(image, copy)
            os.makedirs(drive)
            drives.append(drive)
            subprocess.run(["hdiutil", "attach", copy, "-nobrowse", "-quiet", "-mountpoint", drive])
        check("two exFAT drives with one identity were made", made.returncode == 0 and all(map(os.path.ismount, drives)))
        for drive in drives:
            with zipfile.ZipFile(f"{drive}/a.zip", "w") as archive:
                archive.writestr("a.txt", drive.encode())
        for number, drive in enumerate(drives, 1):
            opened, told = run("extract", f"{drive}/a.zip")
            check(f"drive {number} of two with one identity", opened and read(opened) == drive.encode(), told)
    finally:
        for drive in drives:
            if os.path.ismount(drive):
                subprocess.run(["hdiutil", "detach", drive, "-force", "-quiet"])


def stored_name(path):
    descriptor = os.open(path, os.O_EVTONLY)
    try:
        whole = fcntl.fcntl(descriptor, fcntl.F_GETPATH, bytes(1024)).split(b"\0")[0]
    finally:
        os.close(descriptor)
    return os.path.basename(whole.decode())


def only_the_worker():
    """libarchive's code is in the worker's binary and in no other of the bundle. Its version text is stripped from a
    Release build, so an error message of its reader is looked for."""
    found = []
    for top, _, files in os.walk(APP):
        for name in files:
            path = os.path.join(top, name)
            if not os.path.islink(path) and read(path)[:4] in (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe"):
                if b"Unrecognized archive format" in read(path):
                    found.append(os.path.relpath(path, APP))
    inside = [path for path in found if "ZivletWorker.xpc" in path]
    check("libarchive is in the worker only", inside and inside == found, found)


def main():
    if not os.access(TOOL, os.X_OK):
        sys.exit(f"error: {TOOL} not found; run make app")
    box = os.path.realpath(tempfile.mkdtemp(prefix="zivlet-archive-smoke."))
    image, drive = f"{box}/drive.sparseimage", f"{box}/drive"
    try:
        only_the_worker()
        os.makedirs(f"{box}/apfs")
        os.makedirs(f"{box}/app")
        app = signed.build(f"{box}/app")
        on("APFS", f"{box}/apfs", app, True)
        accents("APFS", f"{box}/apfs")
        sole_hindi_item("APFS", f"{box}/apfs")
        os.makedirs(drive)
        # Large enough for the room a job leaves free; the image itself stays small.
        made = subprocess.run(["hdiutil", "create", "-type", "SPARSE", "-size", "4g", "-fs", "ExFAT", "-volname", "ZIVSMOKE", "-quiet", image])
        mounted = made.returncode == 0 and subprocess.run(
            ["hdiutil", "attach", image, "-nobrowse", "-quiet", "-mountpoint", drive]).returncode == 0
        check("an exFAT drive was made", mounted)
        if mounted:
            on("exFAT", drive, app, False)
            accents("exFAT", drive)
            sole_hindi_item("exFAT", drive)
        twin_drives(box, f"{box}/twin.sparseimage")
    finally:
        if os.path.ismount(drive):
            subprocess.run(["hdiutil", "detach", drive, "-force", "-quiet"])
        shutil.rmtree(box)
    print(f"{len(failures)} failed" + (": " + "; ".join(failures) if failures else ""))
    sys.exit(1 if failures else 0)


main()

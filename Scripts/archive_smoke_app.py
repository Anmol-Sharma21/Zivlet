"""A small real app for Scripts/archive-smoke.py: a program, a framework with versions, and their signatures. Its program
prints a line and ends; it has no window and is never opened as an app."""
import os
import plistlib
import stat
import subprocess

LINE = "the framework answers"
TIMEOUT = 120


def _do(*command, **options):
    subprocess.run(command, check=True, capture_output=True, timeout=TIMEOUT, **options)


def _write(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as file:
        file.write(data)


def _info(name, kind):
    return plistlib.dumps({"CFBundleIdentifier": f"test.zivlet.{name}", "CFBundleName": name, "CFBundleExecutable": name,
                           "CFBundlePackageType": kind, "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0"})


def build(folder):
    """Makes Greeter.app in the folder and returns its path."""
    app, sources = f"{folder}/Greeter.app", f"{folder}/sources"
    framework = f"{app}/Contents/Frameworks/Words.framework"
    version = f"{framework}/Versions/A"
    _write(f"{sources}/words.c", f'const char *words(void) {{ return "{LINE}"; }}\n'.encode())
    _write(f"{sources}/main.c", b'#include <stdio.h>\nconst char *words(void);\nint main(void) { puts(words()); }\n')
    _write(f"{version}/Resources/Info.plist", _info("Words", "FMWK"))
    _write(f"{version}/Headers/Words.h", b"const char *words(void);\n")
    _write(f"{app}/Contents/Info.plist", _info("Greeter", "APPL"))
    os.makedirs(f"{app}/Contents/MacOS")
    _do("xcrun", "clang", "-dynamiclib", f"{sources}/words.c", "-o", f"{version}/Words",
        "-install_name", "@rpath/Words.framework/Versions/A/Words")
    os.symlink("A", f"{framework}/Versions/Current")
    for name in ["Words", "Resources", "Headers"]:
        os.symlink(f"Versions/Current/{name}", f"{framework}/{name}")
    _do("xcrun", "clang", f"{sources}/main.c", "-o", f"{app}/Contents/MacOS/Greeter", "-F", os.path.dirname(framework),
        "-framework", "Words", "-rpath", "@executable_path/../Frameworks")
    for part in [framework, app]:
        _do("codesign", "--force", "--sign", "-", part)
    return app


def pack(app, archive):
    """As Finder's Compress does."""
    _do("ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", app, archive)


def listing(folder, keeps_modes=True):
    """Every item with its kind, its mode and what it holds; a link is its text."""
    found = {}
    for top, folders, files in os.walk(folder):
        for name in folders + files:
            path = os.path.join(top, name)
            info = os.lstat(path)
            kind = stat.S_IFMT(info.st_mode)
            if name.startswith("._"):
                continue
            if kind == stat.S_IFLNK:
                holds = os.readlink(path)
            elif kind == stat.S_IFREG:
                with open(path, "rb") as file:
                    holds = file.read()
            else:
                holds = None
            bits = stat.S_IMODE(info.st_mode) if keeps_modes and kind != stat.S_IFLNK else None
            found[os.path.relpath(path, folder)] = (kind, bits, holds)
    return found


def verify(app):
    """What codesign says against it; empty when the signature holds."""
    done = subprocess.run(["codesign", "--verify", "--deep", "--strict", app], capture_output=True, text=True,
                          timeout=TIMEOUT)
    return "" if done.returncode == 0 else done.stderr or "it failed"


def answer(app):
    done = subprocess.run([f"{app}/Contents/MacOS/Greeter"], capture_output=True, text=True, timeout=TIMEOUT)
    return done.stdout or f"exit {done.returncode}: {done.stderr}"

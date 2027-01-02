#!/usr/bin/env python3
"""The command-line tool end to end, run from a built app that is not installed: real files, the real worker and the
real helpers. Prints every command with its output and exit code, then PASS or FAIL for it, and fails on any FAIL.
It works in a folder of its own, which it removes, and starts and signals only the tool.
Usage: Scripts/cli-smoke.py [Zivlet.app]        (default: the Debug app of make app; about three minutes)
"""
import fcntl
import filecmp
import json
import os
import pty
import re
import select
import shutil
import signal
import subprocess
import sys
import tarfile
import tempfile
import termios
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else f"{ROOT}/build/DerivedData/Build/Products/Debug/Zivlet.app")
TOOL = f"{APP}/Contents/MacOS/zivlet-cli"
JOBS = os.path.expanduser("~/Library/Caches/app.zivlet.Zivlet/Jobs")
PASSWORD = "made-up words 12"
LIMIT = 300
failures = []


def check(name, holds, detail=""):
    print(("PASS " if holds else "FAIL ") + name + ("" if holds else f" {detail}"), flush=True)
    if not holds:
        failures.append(name)


def show(arguments, out, err, code):
    print("\n$ zivlet " + " ".join(json.dumps(a) if re.search(r"[^\w./=-]", a) else a for a in arguments))
    for text in (out, err):
        if text:
            print(text if len(text) < 1500 else text[:700] + "\n[…]\n" + text[-300:], end="" if text.endswith("\n") else "\n")
    print(f"[exit {code}]")


def run(*arguments, stdin="", tool=None, quiet=False):
    done = subprocess.run([tool or LINK, *arguments], input=stdin, capture_output=True, text=True, cwd=WORK, timeout=LIMIT)
    if not quiet:
        show(arguments, done.stdout, done.stderr, done.returncode)
    return done


def leftovers():
    """Staging folders anywhere in the work folder."""
    return [os.path.join(top, name) for top, names, _ in os.walk(WORK) for name in names if name.startswith(".zivlet-")]


def children(pid):
    out = subprocess.run(["pgrep", "-P", str(pid)], capture_output=True, text=True).stdout
    return [int(line) for line in out.split()]


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False


def workers():
    out = subprocess.run(["pgrep", "-f", f"{APP}/Contents/XPCServices/ZivletWorker.xpc"], capture_output=True, text=True)
    return set(out.stdout.split())


def terminal(arguments, steps):
    """Runs the tool on a terminal of its own. Each step waits for a text (or seconds) and then types something."""
    pid, screen = pty.fork()
    if pid == 0:
        os.chdir(WORK)
        os.execv(LINK, [LINK, *arguments])
    seen, started, helpers = b"", time.time(), []
    pending = list(steps)
    waited = time.time()
    while time.time() - started < LIMIT:
        if pending:
            wanted, typed = pending[0]
            ready = time.time() - waited > wanted if isinstance(wanted, (int, float)) else wanted in seen
            if ready:
                helpers = children(pid)
                try:
                    os.write(screen, typed)
                except OSError:  # the tool has ended already
                    break
                waited = time.time()
                pending.pop(0)
        if select.select([screen], [], [], 0.05)[0]:
            try:
                data = os.read(screen, 4096)
            except OSError:
                break
            if not data:
                break
            seen += data
    _, status = os.waitpid(pid, 0)
    text = seen.decode(errors="replace")
    code = os.waitstatus_to_exitcode(status)
    show(arguments, re.sub(r"(\r\x1b\[K\d+%)+", "\r[progress]", text).replace("\r", ""), "", code)
    return text, code, time.time() - waited, helpers


def conversions():
    done = run("convert", "IMG_0042.HEIC", "--to", "jpg")
    check("photo", done.returncode == 0 and done.stdout == f"{WORK}/IMG_0042.jpg\n" and os.path.getsize(f"{WORK}/IMG_0042.jpg") > 1000)
    done = run("convert", "IMG_0042.HEIC", "--to", "jpg")
    check("nothing is overwritten", done.stdout == f"{WORK}/IMG_0042 2.jpg\n")
    done = run("convert", "song.wav", "--to", "mp3", "--out-dir", "out")
    check("sound", done.returncode == 0 and os.path.exists(f"{WORK}/out/song.mp3"))
    done = run("convert", "report.pdf", "--to", "png")
    made = done.stdout.strip()
    check("PDF pages", done.returncode == 0 and os.path.isdir(made) and len(os.listdir(made)) == 3)
    done = run("convert", "small.png", "song.wav", "--to", "jpg", "--json")
    data = json.loads(done.stdout)
    check("one of two", done.returncode == 1 and not data["ok"] and "error" in data["data"]["items"][1])
    done = run("convert", "song.wav", "--to", "flac", "--progress", "ndjson")
    lines = [json.loads(line) for line in done.stderr.splitlines()]
    check("progress", done.returncode == 0 and lines and lines[-1]["fraction"] == 1)


def pdf_tools():
    done = run("lock", "report.pdf", "--password-stdin", stdin=PASSWORD + "\n")
    check("lock", done.returncode == 0 and done.stdout == f"{WORK}/report Locked.pdf\n")
    done = run("unlock", "report Locked.pdf", "--password-stdin", stdin="wrong\n")
    check("wrong password", done.returncode == 1 and not done.stdout)
    done = run("unlock", "report Locked.pdf", "--password-stdin", stdin=PASSWORD + "\n")
    opened = done.stdout.strip()
    check("unlock", done.returncode == 0 and b"/Encrypt" not in open(opened, "rb").read())
    done = run("merge", "report.pdf", "extra.pdf")
    merged = os.path.basename(done.stdout.strip())
    done = run("info", merged)
    check("merge", done.returncode == 0 and "Pages: 4" in done.stdout)
    done = run("split", "report.pdf")
    made = done.stdout.strip()
    check("split", done.returncode == 0 and len(os.listdir(made)) == 3)
    done = run("compress", "report.pdf")
    check("compress", done.returncode == 0)
    text, code, _, _ = terminal(["unlock", "report Locked.pdf"], [(b"Password for", PASSWORD.encode() + b"\n")])
    check("prompt without echo", code == 0 and PASSWORD not in text)
    typed = PASSWORD.encode() + b"\n"
    text, code, _, _ = terminal(["lock", "extra.pdf"], [(b"New password", typed), (b"The same again", typed)])
    opened = run("unlock", "extra Locked.pdf", "--password-stdin", stdin=PASSWORD + "\n")
    check("new password typed twice", code == 0 and PASSWORD not in text and opened.returncode == 0)


def archives():
    done = run("lock", "small.png", "song.wav", "--password-stdin", stdin=PASSWORD + "\n")
    locked = f"{WORK}/2 Files Locked.zip"
    check("lock any files in one ZIP", done.returncode == 0 and done.stdout == locked + "\n")
    check("the ZIP needs its password", run("extract", locked).returncode == 1)
    done = run("extract", locked, "--password-stdin", stdin=PASSWORD + "\n")
    folder = done.stdout.strip()
    check("extract a locked ZIP", done.returncode == 0 and sorted(os.listdir(folder)) == ["small.png", "song.wav"]
          and filecmp.cmp(f"{folder}/song.wav", f"{WORK}/song.wav", shallow=False))
    text, code, _, _ = terminal(["convert", locked, "--to", "tar"], [(b"Password for", PASSWORD.encode() + b"\n")])
    check("a locked ZIP is asked about", code == 0 and PASSWORD not in text)
    done = run("unlock", locked, "--password-stdin", stdin=PASSWORD + "\n")
    check("unlock a ZIP", done.returncode == 0 and run("extract", done.stdout.strip()).returncode == 0)
    done = run("lock", "small.png", folder, "--zip-each", "--password-stdin", stdin=PASSWORD + "\n")
    check("a ZIP for each", done.returncode == 0 and len(done.stdout.splitlines()) == 2)
    with tarfile.open(f"{WORK}/links.tar", "w") as tar:
        tar.add(f"{WORK}/small.png", "small.png")
        tar.add(f"{WORK}/song.wav", "song.wav")
        link = tarfile.TarInfo("link")
        link.type, link.linkname = tarfile.SYMTYPE, "/small.png"
        tar.addfile(link)
    done = run("extract", "links.tar")
    check("what was left out is told", done.returncode == 0 and "1 item was left out: 1 link." in done.stderr)
    item = json.loads(run("extract", "links.tar", "--json").stdout)["data"]["items"][0]
    check("and in the JSON", item["notes"] == ["1 item was left out: 1 link."] and item["mayBeIncomplete"] is True)
    wrong = run("extract", "links.tar", "--json", "--nope")
    check("a wrong command in the JSON", wrong.returncode == 2 and json.loads(wrong.stdout)["ok"] is False)

def reading():
    done = run("text", "sign.png")
    check("text in a picture", done.returncode == 0 and "Fresh bread today" in done.stdout)
    done = run("text", "report.pdf")
    check("text in a PDF", done.returncode == 0 and "The second page" in done.stdout)
    done = run("qr", "code.png")
    check("code", done.stdout == "https://zivlet.example/hello\n")
    for name in ("IMG_0042.HEIC", "song.wav", "report Locked.pdf"):
        check("info " + name, run("info", name).returncode == 0)
    check("info as JSON", json.loads(run("info", "song.wav", "--json").stdout)["data"]["duration"] == 5)


def catalog():
    check("formats", "jpg" in run("formats", "--from", "heic").stdout)
    check("tools", run("tools", "--for", "pdf").stdout.startswith("merge"))
    check("version", re.match(r"zivlet \d+\.\d+.* \(\d+\)\n$", run("--version").stdout))
    check("help", run("convert", "--help").returncode == 0)
    check("usage error", run("convert", "small.png").returncode == 2)
    check("unsupported", run("formats", "--from", "docx").returncode == 3)


def damaged():
    with open(f"{WORK}/IMG_0042.jpg", "rb") as whole, open(f"{WORK}/damaged.jpg", "wb") as cut:
        cut.write(whole.read(400))
    with open(f"{WORK}/damaged.pdf", "wb") as broken:
        broken.write(b"%PDF-1.7\n" + os.urandom(5000))
    for name, target in (("damaged.jpg", "png"), ("damaged.pdf", "png")):
        done = run("convert", name, "--to", target)
        check(name, done.returncode == 1 and done.stderr.startswith(name + ": ") and not done.stdout)
    check("damaged files leave nothing", not leftovers(), leftovers())


def names():
    for name in ("-dash.png", "two\nlines.png", "red\x1b[31m.png"):
        shutil.copy(f"{WORK}/small.png", f"{WORK}/{name}")
        done = run("convert", "--to", "jpg", "--", name)
        check("name " + json.dumps(name), done.returncode == 0 and "\x1b" not in done.stdout and done.stdout.count("\n") == 1)
    done = run("convert", "--to", "jpg", "--", "gone\x1b[31m.png")
    check("no raw escape in an error", done.returncode == 1 and "\x1b" not in done.stderr)


def closed_pipe():
    done = subprocess.run(["/bin/bash", "-c", '"$0" formats | head -1; echo "${PIPESTATUS[0]}"', LINK], capture_output=True, text=True)
    print("\n$ zivlet formats | head -1\n" + done.stdout + done.stderr)
    check("closed pipe", done.stdout.splitlines()[-1] == "0" and not done.stderr)
    ended = subprocess.Popen([LINK, "convert", "small.png", "--to", "tiff"], cwd=WORK, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    ended.stdout.close()
    err = ended.stderr.read()
    check("closed pipe while saving", ended.wait(LIMIT) == 0 and not err and os.path.exists(f"{WORK}/small.tiff"), err)


def interrupted():
    before = set(os.listdir(WORK))
    for name, target in (("long.wav", "mp3"), ("huge.png", "avif")):
        _, code, took, helpers = terminal(["convert", name, "--to", target], [(1.5, b"\x03")])
        time.sleep(0.3)
        print(f"(Ctrl-C after 1.5 s; ended {took:.2f} s later; helpers then: {len(helpers)})")
        check("Ctrl-C " + name, code == 130 and not any(map(alive, helpers)), (code, helpers))
        check("Ctrl-C leaves nothing", set(os.listdir(WORK)) == before, set(os.listdir(WORK)) - before)
    _, code, _, _ = terminal(["convert", "huge.png", "--to", "avif"], [(1.5, b"\x03"), (0.1, b"\x03")])
    check("Ctrl-C twice", code == 130 and set(os.listdir(WORK)) == before, set(os.listdir(WORK)) - before)
    _, code, _, _ = terminal(["unlock", "report Locked.pdf"], [(b"Password for", b"\x03")])
    check("Ctrl-C at the prompt", code == 130)
    process = subprocess.Popen([LINK, "convert", "long.wav", "--to", "mp3"], cwd=WORK, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    time.sleep(1.5)
    process.send_signal(signal.SIGTERM)
    check("SIGTERM", process.wait(20) == 130 and set(os.listdir(WORK)) == before)
    hidden = subprocess.Popen(["nohup", LINK, "convert", "long.wav", "--to", "ogg"], cwd=WORK, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    time.sleep(1)
    hidden.send_signal(signal.SIGHUP)
    check("nohup is respected", hidden.wait(LIMIT) == 0 and os.path.exists(f"{WORK}/long.ogg"), hidden.returncode)


def tty_state(screen_steps, *arguments):
    """Runs the tool in a shell that stays, and has the shell say at the end whether the terminal echoes."""
    script = 'trap : INT QUIT; "$@"; echo "code $?"; stty -a | grep -oE -- "-?echo " | head -1'
    master, slave = pty.openpty()
    shell = subprocess.Popen(["/bin/sh", "-c", script, "sh", LINK, *arguments], cwd=WORK, stdin=slave, stdout=slave, stderr=slave,
                             start_new_session=True, preexec_fn=lambda: fcntl.ioctl(0, termios.TIOCSCTTY, 0))
    os.close(slave)
    seen, pending, started, waited = b"", list(screen_steps), time.time(), time.time()
    while time.time() - started < 60:
        if pending and (pending[0][0] in seen if isinstance(pending[0][0], bytes) else time.time() - waited > pending[0][0]):
            action = pending.pop(0)[1]
            os.write(master, action) if isinstance(action, bytes) else action(shell.pid, master)
            waited = time.time()
        if select.select([master], [], [], 0.01)[0]:
            try:
                data = os.read(master, 4096)
            except OSError:
                break
            if not data:
                break
            seen += data
    shell.wait(10)
    os.close(master)
    return seen.decode(errors="replace")


def echoing(master):
    return bool(termios.tcgetattr(master)[3] & termios.ECHO)


def prompt_signals():
    asked = b"Password for"
    states = []

    def resume(shell, master):
        tool = children(shell)[0]
        state = subprocess.run(["ps", "-o", "state=", "-p", str(tool)], capture_output=True, text=True).stdout.strip()
        states.append((state[:1], echoing(master)))
        settings = termios.tcgetattr(master)
        settings[3] |= termios.ECHO  # as a shell leaves it
        termios.tcsetattr(master, termios.TCSANOW, settings)
        os.kill(tool, signal.SIGCONT)

    def look(_, master):
        states.append(echoing(master))

    text = tty_state([(asked, b"\x1c")], "unlock", "report Locked.pdf")
    check("Ctrl-\\ at the prompt puts the terminal back", "code 130" in text and re.search(r"(^|\s)echo ", text), repr(text))
    text = tty_state([(asked, b"\x03\x03\x03")], "unlock", "report Locked.pdf")
    check("Ctrl-C three times puts the terminal back", "code 130" in text and re.search(r"(^|\s)echo ", text), repr(text))
    steps = [(asked, b"half"), (0.3, b"\x1a"), (0.5, resume), (0.5, look), (0, PASSWORD.encode() + b"\n")]
    text = tty_state(steps, "unlock", "report Locked.pdf")
    check("Ctrl-Z stops with the terminal put back", states[:1] == [("T", True)], states)
    check("going on hides the password again", states[1:] == [False] and "code 0" in text and PASSWORD not in text, (states, repr(text)))


def folders_in_temp():
    """The tool's scratch folders; other tools may be running, so only new ones count."""
    return {name for name in os.listdir(os.path.realpath(tempfile.gettempdir())) if re.match(r"zivlet-cli-\d+-", name)}


def scratch():
    """A name with a line break is read from a copy, which no ending may leave behind."""
    shutil.copy(f"{WORK}/huge.png", f"{WORK}/two\nhuge.png")
    before = folders_in_temp()
    _, code, _, _ = terminal(["convert", "two\nhuge.png", "--to", "avif"], [(1.5, b"\x03"), (0.1, b"\x03")])
    check("Ctrl-C twice leaves no copy", code == 130 and not folders_in_temp() - before, folders_in_temp() - before)
    process = subprocess.Popen([LINK, "convert", "two\nhuge.png", "--to", "avif"], cwd=WORK, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    time.sleep(1.5)
    process.kill()
    process.wait()
    left = folders_in_temp() - before
    done = run("convert", "small.png", "--to", "bmp")
    after = folders_in_temp() - before
    check("what a killed tool left is swept by the next", len(left) == 1 and done.returncode == 0 and not after, (left, after))
    os.remove(f"{WORK}/two\nhuge.png")


def callers():
    """The worker of a copy of the app answers the tool's own identifier and the app's, and no other."""
    copy = f"{os.path.dirname(WORK)}/Copy.app"
    shutil.copytree(APP, copy, symlinks=True, ignore=shutil.ignore_patterns("PlugIns", "Sparkle.framework"))
    tool = f"{copy}/Contents/MacOS/zivlet-cli"
    for identifier, answered in (("app.zivlet.Zivlet.cli", True), ("app.zivlet.Zivlet", True), ("app.zivlet.Zivlet.cli2", False), ("zivlet-cli", False)):
        subprocess.run(["codesign", "--force", "--options", "runtime", "--sign", "-", "--identifier", identifier, tool], check=True, capture_output=True)
        done = run("text", "sign.png", tool=tool, quiet=True)
        print(f"(signed as {identifier}: exit {done.returncode} {done.stderr.strip()})")
        check(f"worker and {identifier}", (done.returncode == 0) == answered and (answered or not done.stdout))


def side_by_side():
    """Two tools at once: the clean-up of the one that starts must not touch the staging of the one that runs."""
    first = subprocess.Popen([LINK, "convert", "long.wav", "--to", "flac"], cwd=WORK, stdout=subprocess.PIPE, text=True)
    staged = False
    while not staged and first.poll() is None:  # A fixed wait can outlast the whole job.
        time.sleep(0.01)
        staged = bool(leftovers())
    second = run("convert", "small.png", "--to", "webp")
    out, _ = first.communicate(timeout=LIMIT)
    print(f"(the first was {'still running' if staged else 'over'} when the second started)\n{out}", end="")
    check("two at once", staged and second.returncode == 0 and first.returncode == 0 and os.path.exists(f"{WORK}/long.flac"))


def main():
    global WORK, LINK
    if not os.access(TOOL, os.X_OK):
        sys.exit(f"error: {TOOL} not found; run make app")
    box = os.path.realpath(tempfile.mkdtemp(prefix="zivlet-cli-smoke."))
    WORK, LINK = f"{box}/work", f"{box}/bin/zivlet"
    try:
        os.makedirs(f"{WORK}/out")
        os.makedirs(os.path.dirname(LINK))
        os.symlink(TOOL, LINK)  # as Settings installs it
        subprocess.run(["xcrun", "swift", f"{ROOT}/Scripts/cli-smoke-inputs.swift", WORK], check=True)
        records = set(os.listdir(JOBS)) if os.path.isdir(JOBS) else set()
        for part in (conversions, pdf_tools, archives, reading, catalog, damaged, names, closed_pipe, interrupted, prompt_signals, scratch, side_by_side, callers):
            part()
        check("no staging folder is left", not leftovers(), leftovers())
        left = (set(os.listdir(JOBS)) if os.path.isdir(JOBS) else set()) - records
        check("no job record is left", not left, left)
        time.sleep(2)
        check("the worker has gone", not workers(), workers())
    finally:
        shutil.rmtree(box)
    print(f"\n{len(failures)} failed" + (": " + ", ".join(failures) if failures else ""))
    sys.exit(1 if failures else 0)


main()

# Security policy

## Supported versions

Only the [latest release](https://github.com/Anmol-Sharma21/Zivlet/releases) and the `main` branch get security fixes.
Please check that the problem still happens there before you report it.

## Reporting a vulnerability

**Please don't open a public issue for a security problem.**

Use GitHub's [private report form](https://github.com/Anmol-Sharma21/Zivlet/security/advisories/new), or open the
repository's **Security** tab and choose **Report a vulnerability**. Only the maintainers can see the report.

Useful details:

- the Zivlet commit or version, the macOS version and the Mac model;
- what an attacker can do, and what they need first (for example, a crafted file the user drops on the wheel);
- the steps to reproduce, with a sample file if one is needed. Strip any personal data from the sample, and never send a real password.

## What to expect

- We aim to acknowledge a report within 7 days.
- We'll keep you updated while we investigate and fix it, and agree a disclosure date with you.
- You'll be credited in the advisory unless you ask us not to credit you.

## Scope

In scope:

- Zivlet's own code;
- how it runs bundled helpers such as ffmpeg (argument handling, input confinement, entitlements);
- how it handles hostile or malformed input files, such as PDFs, Office files, images and archives;
- how it protects passwords, and the files it locks;
- the Finder extension, and the separate worker process;
- the downloads on the Releases page and how they are built.

If a vulnerability is in a third-party component (see `THIRD_PARTY_NOTICES.md`), please report it to that project as
well.

Out of scope: getting past a password by guessing it, problems that need someone to already control your Mac, and
social engineering.

## How Zivlet protects you

- Your files are never uploaded, and there is no account or telemetry.
- Pictures, PDFs, Office files and archives are opened in a separate, sandboxed worker process. A hostile file that
  crashes it doesn't take the app down, and one that takes it over can reach far less than the app could. What the
  sandbox stops, and what it doesn't, is below.
- Passwords are never logged or saved, and are never passed on a command line.
- Every bundled library is built from source pinned by SHA-256.

## The worker's sandbox

The worker runs in Apple's App Sandbox. For each request, Zivlet gives it read-only access to that job's input files and
write access to that job's hidden folder, and the worker gives both back afterwards. If that fails, the job fails: no
file is opened outside the sandbox instead.

We test these refusals on the built app, with a worker that plays a hostile one. It can't:

- list or write in your home folder, read or write a file it was not given, or write beside the input;
- change, delete or rename the input, or change its permissions;
- connect to the network, start a program, or ask for access to more files;
- change a result that is already in its place;
- put a link where the result should be, and so make Zivlet change or publish another file;
- leave anything on a result but its contents: no program bits, hidden flag, access list, "open with", "where from" or
  date. Files from an archive keep the date the archive gives them, and whether they are programs.

The result you get is never a file the worker had. Zivlet copies it into a folder of its own, checks the copy's name
and that it is an ordinary file (not what it says), and moves that one into place. An error's wording is Zivlet's own
too, never the worker's.

A worker that a hostile file has taken over could still:

- read the inputs, and spoil the contents of the outputs, of every job it is given until its process ends. Zivlet ends
  the process after 90 seconds without work, at once if the worker names files that are not the job's, 10 seconds after a
  cancel it does not answer (but for the one-time preparation of text recognition, which has no such limit), and when
  Zivlet quits. While you keep converting files, the same worker goes on;
- read an input again after its job, even once its process has ended. Giving the access back is up to the worker, and
  the permission macOS makes can be saved in the worker's own folder (its container) and used by a later worker that a
  hostile file has taken over. It can read that file then, not change it. We know of no way to withdraw it;
- read all of an open disk image (DMG), when a file it is given is on that image. The permission macOS makes covers both;
- say that a wrong result is right, or make a job fail;
- put programs, or files with any name, in what you extract from an archive. So can the archive itself;
- leave a job hanging until you cancel it;
- see whether a file exists, and its size and dates, anywhere on the Mac;
- read what macOS opens to every sandboxed app, such as installed apps, fonts and system files;
- use system services that the sandbox leaves open, such as the clipboard. It can make another app, such as your
  browser, open a web address, and send data out that way;
- use a bug in macOS itself to leave the sandbox.

Not in this sandbox: the app itself, which shows Quick Look thumbnails, and ffmpeg, which opens video and audio under a
separate sandbox profile.

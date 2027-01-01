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
- PDFs, Office files, scans and archives are opened in a separate worker process, so a hostile file can't bring down the
  app.
- Passwords are never logged or saved, and are never passed on a command line.
- Every bundled library is built from source pinned by SHA-256.

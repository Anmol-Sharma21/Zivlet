# Contributing to Zivlet

Thank you for helping. Bug reports, ideas, documentation and code are all welcome.

## Ways to help

- **Report a bug or a file that won't work:** use the [issue forms](https://github.com/Anmol-Sharma21/Zivlet/issues/new/choose).
- **Suggest a feature:** look at [What's next](README.md#whats-next) first, then open a feature request.
- **Improve the docs:** small fixes can go straight to a pull request.
- **Write code:** pick an open issue. For a large change, open one first, so we can agree on the approach.
- **Found a security problem?** Report it privately, as [SECURITY.md](SECURITY.md) describes.

## Get set up

1. Fork and clone the repository.
2. Install the tools and build the app as [Build from source](README.md#build-from-source) describes.
3. Create a branch, such as `fix/wheel-position`.

| Folder | What is in it |
|---|---|
| `App/` | The app itself: start-up, windows and wiring |
| `Packages/ZivletKit/` | The engines, the wheel, the interface and their tests |
| `Worker/` | The separate, sandboxed process that opens untrusted files |
| `Grants/` | The helper that gives the worker read-only access to a job's files |
| `Extensions/` | The Finder menu |
| `Vendor/` | Scripts that build the bundled libraries from pinned sources |
| `CLI/` | The `zivlet` command |
| `docs/` | The user guide, how Zivlet works and the release notes |

## Rules

| Rule | Detail |
|---|---|
| Sign-off (DCO) | Every commit carries a `Signed-off-by: Your Name <you@example.com>` line, which certifies the [Developer Certificate of Origin](https://developercertificate.org). Use `git commit -s`. There is no CLA, and you keep your copyright. Your contribution is licensed GPL-3.0-or-later. |
| Commit format | Conventional commits: `<type>(<scope>): <description>`, where the type is one of `feat fix refactor docs test chore perf ci`. Example: `fix(media): stop the stall watchdog after cancel`. |
| Tests first | Write the failing Swift Testing test first, watch it fail, then implement. `make coverage` must pass: every gated module stays at or above 80 % line coverage. |
| Style | Run `make format`, then `make lint`. Keep files to about 400 lines (800 at most) and functions under 50 lines. Prefer immutable value types. |
| Privacy | No telemetry, analytics or network calls. Never log passwords, paths, error descriptions that may contain paths, or file contents with `privacy: .public` (`make lint` catches the common cases). |
| Original work | Zivlet is written from scratch. Don't use code, assets, sounds, icons, UI strings or screenshots from other apps. |

## Before you open a pull request

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
make lint test coverage app
```

All four must exit 0. Fill in the pull request template, including the sign-off checkbox, and keep each pull request to
one change. If people can see the change, add screenshots made with sample files.

## Automated checks

`ci.yml` runs on every pull request. `main` is protected: changes reach it through a pull request, and that check must
pass. `make ci-local` runs the same steps in the same order on your Mac; it installs nothing. If the check doesn't
start on GitHub, run `make ci-local` and say in your pull request how it ended.

## Third-party code

If a change adds or updates a dependency, add it to `THIRD_PARTY_NOTICES.md` with its version and licence. The licence
must be compatible with GPL-3.0-or-later. Non-free components (for example fdk-aac, unRAR or any
`--enable-nonfree` ffmpeg build) are not accepted.

## Summary

<!-- What does this change, and why? For anything large, please open an issue first. -->

Closes #

## Type of change

- [ ] New feature (`feat`)
- [ ] Bug fix (`fix`)
- [ ] Documentation (`docs`)
- [ ] Refactoring, performance, tests or tooling (`refactor`, `perf`, `test`, `chore`, `ci`)

## Screenshots

<!-- For changes people can see: before and after, in light and dark mode. Use sample files, never private ones. Otherwise delete this section. -->

## How it was tested

<!-- What did you run and try by hand? Paste the test summary. For documentation only, say so. -->

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
make lint test coverage app
```

- [ ] `make lint test coverage app` passes.
- [ ] New behaviour has a test that failed before the change.
- [ ] For changes to the wheel, drag or windows: I tried it in a Debug build with a real drag from Finder.
- [ ] For changes to windows or controls: they work with the keyboard and VoiceOver.

## Checklist

- [ ] Every commit is signed off (`git commit -s`) under the
      [Developer Certificate of Origin](https://developercertificate.org), and I can share this work under
      GPL-3.0-or-later.
- [ ] Commit messages follow `<type>(<scope>): <description>`.
- [ ] The work is original, as the clean-room rule in
      [CONTRIBUTING.md](https://github.com/Anmol-Sharma21/Zivlet/blob/main/CONTRIBUTING.md) asks.
- [ ] New or updated third-party code is listed in `THIRD_PARTY_NOTICES.md` with a compatible licence.
- [ ] No telemetry or new network requests, and no file paths, contents or passwords in logs.
- [ ] The README and docs match the new behaviour.

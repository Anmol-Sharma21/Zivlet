# Dev entry points. Every target sources Scripts/env.sh.
SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
ENV := source Scripts/env.sh &&
# Builds the CWebP, CZivletSVG, CQPDF and CArchive binary targets when missing or stale, before Swift reads Package.swift.
NATIVE := Vendor/ensure-native.sh &&

.PHONY: test smoke coverage lint format app release-check vendor-test vendor-fetch vendor-media vendor vendor-pack vendor-unpack script-test licence-gate source-bundle fixtures fixtures-check fixtures-test matrix matrix-subset ci-local release-dry-run notch-timing timing drag-replay worker-smoke ocr-check cap-lint fuzz-cfb cli-smoke archive-smoke

test:
	$(ENV) $(NATIVE) cd "$$KIT" && swift test

# Opt-in: run planned argv through a real ffmpeg (ZIVLET_FFMPEG_DIR holds ffmpeg and ffprobe).
smoke:
	$(ENV) : "$${ZIVLET_FFMPEG_DIR:?set ZIVLET_FFMPEG_DIR to a directory with ffmpeg and ffprobe}" && \
	$(NATIVE) cd "$$KIT" && swift test --filter FFmpegSmokeTests

coverage:
	$(ENV) $(NATIVE) Scripts/coverage.sh

lint:
	$(ENV) swift format lint --strict --recursive Packages/ZivletKit/Sources Packages/ZivletKit/Tests App Worker Extensions CLI
	Scripts/check-log-privacy.sh
	Scripts/check-secrets.sh
	Scripts/check-pdf-writes.sh

format:
	$(ENV) swift format format --in-place --recursive Packages/ZivletKit/Sources Packages/ZivletKit/Tests App Worker Extensions CLI

app:
	$(ENV) $(NATIVE) /opt/homebrew/bin/xcodegen generate --spec project.yml && \
	xcodebuild -project Zivlet.xcodeproj -scheme Zivlet -configuration Debug \
	  -derivedDataPath build/DerivedData CODE_SIGN_IDENTITY=- build 2>&1 | grep -v -e DVTPlugIn -e CoreSimulator -e CoreDevice

# The 12 OCR fixtures, the PDF fixtures and Read QR's codes through real Vision;
# opt-in, as the first call compiles a model for minutes. With PDFS=<folder>, your own PDFs are printed
# with their CER.
ocr-check:
	$(ENV) $(NATIVE) cd "$$KIT" && ZIVLET_OCR_FIXTURES=1 ZIVLET_OCR_PDFS="$(if $(PDFS),$(abspath $(PDFS)),)" \
	  swift test --filter "OCRFixtureTests|VisionCapabilitiesTests|PDFTextSourceTests|CodeReaderVisionTests|PDFTextConversionOCRTests"

# libFuzzer on the Office reader for FUZZ_SECONDS; needs ZIVLET_FUZZ_TOOLCHAIN, else it fails with "not run".
fuzz-cfb:
	$(ENV) Scripts/fuzz-cfb.sh $(FUZZ_SECONDS)

# The real-time budgets (ZivletTimingTests), judged only below the load limit; exit 3 = not judged.
timing:
	$(ENV) $(NATIVE) Scripts/timing.sh

# The 50 ms drop budget alone, through the same load guard.
notch-timing:
	$(ENV) $(NATIVE) Scripts/timing.sh NotchHUDTiming

# The notch-proximity rule over synthetic traces; with TRACES=<folder>, also over recorded ones.
drag-replay:
	$(ENV) $(NATIVE) cd "$$KIT" && ZIVLET_DRAG_TRACES="$(if $(TRACES),$(abspath $(TRACES)),)" swift test --filter "NotchProximityReplayTests|ShakeDetectorTests"

# Every default wheel list within 12 slots; with COUNTS=<file>, one count line per list is written there.
cap-lint:
	$(ENV) $(NATIVE) cd "$$KIT" && $(if $(COUNTS),ZIVLET_CAP_COUNTS="$(abspath $(COUNTS))",) \
	  swift test --filter CatalogCapLintTests

release-check:
	$(ENV) $(NATIVE) Vendor/ensure-media.sh && Scripts/check-release-paths.sh

# Vendored sources and builds. vendor-test runs every script test; vendor-fetch downloads and verifies sources.
vendor-test:
	@for t in Vendor/tests/test-*.sh; do bash "$$t" || exit 1; done

vendor-fetch:
	Vendor/fetch.sh

# Builds FFmpeg and the codec libraries from the fetched sources (about 3 minutes clean; does not fetch).
vendor-media:
	$(ENV) Vendor/build-media.sh

# Every vendor output (media stage, CWebP, CZivletSVG, CQPDF), rebuilding only what is missing or stale (cache key).
vendor:
	$(ENV) Vendor/vendor.sh

vendor-pack:
	$(ENV) Vendor/pack.sh

# Restores a packed vendor tree: make vendor-unpack TARBALL=Vendor/out/zivlet-vendor-<key>.tar.xz
vendor-unpack:
	$(ENV) Vendor/unpack.sh "$${TARBALL:?set TARBALL to a zivlet-vendor-<key>.tar.xz}"

# Shell tests of the release and bundle scripts (some need make vendor and make app first).
# The command-line tool end to end from the built app, through a link as Settings makes it; about three minutes.
cli-smoke:
	$(ENV) $(NATIVE) Scripts/cli-smoke.py

# Debug only: the real worker through convert, cancel, crash, retry and idle exit.
worker-smoke:
	Scripts/worker-smoke.sh

# Archives through the command-line tool and the real worker, on APFS and exFAT.
archive-smoke:
	Scripts/archive-smoke.py

script-test:
	@for t in Scripts/tests/test-*.sh; do bash "$$t" || exit 1; done

# Licence manifest against the lock, allowed licences, licence files, no nonfree ffmpeg; then the texts that
# ship in Contents/Resources/Licenses.
# RELEASE=1 (the release workflow) also refuses a licence that is not accepted yet.
licence-gate:
	$(ENV) Scripts/licence-gate.sh $(if $(RELEASE),--release,) && Scripts/collect-licences.sh

# Corresponding source for a release: make source-bundle VERSION=0.1.0 (writes build/release/).
source-bundle:
	$(ENV) Scripts/source-bundle.sh "$${VERSION:?set VERSION, e.g. 0.1.0}"

# Deterministic fixtures in build/fixtures/<set> (SET=small|full); fixtures-check compares them with
# Fixtures/manifest-<set>.sha256 when the vendored ffmpeg made them.
fixtures:
	$(ENV) Fixtures/generate.sh --set "$${SET:-small}"

fixtures-check:
	$(ENV) Fixtures/generate.sh --set "$${SET:-small}" && Fixtures/generate.sh --check --set "$${SET:-small}"

fixtures-test:
	@for t in Fixtures/tests/test-*.sh; do bash "$$t" || exit 1; done

# Every image, audio, video, SVG and PDF pair through the real pipeline with the vendored ffmpeg and the small
# fixtures, then the hostile corpus. ZIVLET_MATRIX=subset (default, one pair per source and target, for PRs) or full
# (every pair).
matrix:
	$(ENV) $(NATIVE) Vendor/ensure-media.sh >/dev/null && Fixtures/generate.sh --set small >/dev/null && \
	Fixtures/hostile/generate.sh >/dev/null && \
	cd "$$KIT" && env -u ZIVLET_FFMPEG_DIR ZIVLET_MATRIX="$${ZIVLET_MATRIX:-subset}" swift test --filter ZivletMatrixTests

matrix-subset:
	ZIVLET_MATRIX=subset $(MAKE) matrix

# The run steps of .github/workflows/ci.yml, in order, on this Mac.
ci-local:
	$(ENV) Scripts/ci-local.sh

# Dry run: the release workflow's steps on this Mac with an ad-hoc signature, into build/release (notarization and
# the signed appcast are skipped, and it says so). VERSION defaults to 0.1.0-dryrun.
release-dry-run:
	$(ENV) Scripts/release-local.sh "$${VERSION:-0.1.0-dryrun}"

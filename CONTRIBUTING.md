# Contributing to Eligo

Thanks for your interest in contributing. This page covers the environment, the workflow, and the conventions.

## Environment

- macOS 15.0 or later.
- `swift build` and `swift test` need only a Swift 6 toolchain.
- Building the full `.app` bundle needs Xcode: `script/generate_app_icon.sh` calls `xcrun actool`, and `script/build_and_run.sh` signs the bundle with `codesign`.

## Build and test

```sh
swift build
swift test
test_bin_path=$(swift build --show-bin-path) && python3 script/test-appkit.py "$test_bin_path/EligoPackageTests.xctest"
python3 script/test-build-and-run.py
bash script/test-routing-recovery.sh
swift build -c release --arch arm64 --arch x86_64
```

On Linux or macOS, run `python3 script/check-portable.py` to check Bash/Python
syntax and resource plist/JSON formats. It needs Bash and Python 3, uses only the
Python standard library, and does not execute the app or build scripts. These
static checks are configured as a separate Linux CI job; they do not
replace the macOS build and behavioral tests above.

The AppKit test command requires Xcode and an active desktop session. It runs the
three foreground tests skipped by the command-line XCTest host, each in a fresh
accessory application process using the same test bundle and assertions. A skipped
hosted test fails this command; the temporary app is unregistered after use.
Before changing workflows, run `actionlint .github/workflows/ci.yml` (CI uses
[actionlint 1.7.12](https://github.com/rhysd/actionlint/releases/tag/v1.7.12)).

To run the app locally:

```sh
./script/build_and_run.sh
```

The script stages and launches a local `Eligo.app` so AppKit and LaunchServices behavior can be exercised for real. By default it replaces `/Applications/Eligo.app`; set `INSTALL_DIR` to stage somewhere else. It also attempts to stop running Eligo processes before building, even with a different `INSTALL_DIR`.

The script tests use temporary repositories and command stubs for installation, process control, registration and launching. They also sign an isolated test executable with `codesign` to inspect Debug and Release entitlements; the executable is never launched. Debugging and in-place bundle usage are described in [README.md](README.md#development).

## Issues and pull requests

- Bugs and feature requests go to [GitHub Issues](https://github.com/xwaynedx/Eligo/issues). For bugs, use the bug report template and include the Support Info it asks for.
- Pull requests are welcome. Keep them focused. GitHub Actions always runs static checks and workflow lint on Linux.
- Pull requests and pushes to `main` skip both macOS jobs only when all changes are in `docs/`, `site/`, or the root files `README.md`, `README.zh-CN.md`, `CONTRIBUTING.md`, `SECURITY.md`, `CONTEXT.md`, and `AGENTS.md`. Changes to either changelog run both jobs.
- Intel macOS 15 (Xcode 16.4) and Apple Silicon macOS 26 (Xcode 26.6) run the debug build, Swift tests, foreground AppKit tests, and routing recovery CLI checks. On pull requests, only macOS 26 runs `Build Universal Release` and `Test local build and installation scripts`. When macOS jobs run on pushes to `main`, both systems run all steps. Manual CI runs and release tags (`v*`) always run the full suite.
- Each job has a 30-minute limit. New PR runs cancel older runs for that PR. Main and manual runs remain independent. Toolchain, build, test, and static-check logs are retained as artifacts for 90 days. Missing logs fail the upload step. The maintainer also archives release acceptance logs.
- Security issues are not public issues — see [SECURITY.md](SECURITY.md).

## Conventions

- Use a short English [Conventional Commits](https://www.conventionalcommits.com/) subject and write any commit body in English.
- Write comments in English in both source code and tests.
- Terminology follows [CONTEXT.md](CONTEXT.md), the canonical glossary for product, code, tests, and documentation. Prefer its terms (Browser Chooser, Open Destination, Domain Rule, …) over inventing synonyms.

## Releases

Releases and notarization are maintainer-only: the signing certificate and notarization credentials never leave the maintainer's machine, and external PRs do not involve `script/release.sh`.

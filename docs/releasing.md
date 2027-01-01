# Eligo release process

Releases produced by this process include the source and a prebuilt universal application ZIP. The app inside the ZIP is ad-hoc signed and not notarized; users must manually allow the app in macOS when they open it after download. Developer ID signing and notarization remain a later upgrade path, not a requirement for the current ad-hoc public release.

## Prepare the version and public source

1. Keep `VERSION` and the planned versions in [CHANGELOG.md](../CHANGELOG.md) and [CHANGELOG.zh-CN.md](../CHANGELOG.zh-CN.md) consistent. Keep the release contents aligned across both languages. While preparing a release, keep the English notes under `Unreleased` and the Chinese notes under `尚未发布`.
2. Push the release candidate to a temporary branch and open a pull request to `main`. Keep the branch up to date with `main`; require `linux-checks`, `build-and-test (macos-15)`, and `build-and-test (macos-26)` to pass on the same candidate before merging. Archive the complete workflow logs with the source-to-public commit mapping.
3. On the release date, update both changelogs in the private source repository. Change their headings to `<version> — YYYY-MM-DD` using the actual publication date. Commit both changelogs together in the private source, export and review a fresh public candidate, then open a pull request. Changelog-only pull requests and the resulting pushes to `main` run `linux-checks` and skip both macOS jobs. After merging, run CI manually on `main` if the macOS jobs were skipped. Verify that all three checks passed on the exact commit to be tagged.
4. Create a `v<version>` tag on the exact commit that passed CI. The tag must be `v` followed by the exact contents of `VERSION`; for example, `v0.3` and `v0.3.0` are different tags and produce different artifact names. Once a tag has been pushed, do not move or delete it.

## Tag-triggered application ZIP workflow

Pushing a `v*` tag starts `.github/workflows/release.yml`. The workflow:

1. Checks that the tag matches `VERSION` exactly after removing the leading `v`, and stops before running CI if that tag already has a published release.
2. Reuses `.github/workflows/ci.yml` on the same commit, so the release candidate is the tested code.
3. Builds the application with `BUILD_NUMBER="$GITHUB_RUN_NUMBER" script/release.sh --adhoc` on `macos-26`.
4. Verifies that `Eligo-<version>-macos-universal.zip` and `Eligo-<version>-macos-universal.zip.sha256` exist and are not empty, that the checksum passes, and that the executable in the ZIP contains both `arm64` and `x86_64`.
5. Creates or reuses the draft release for that tag, uploads the two release assets, and verifies that the uploaded assets are visible, complete, and non-empty. The workflow stops at the draft; it never publishes the release.

When a draft is created, its notes come from [.github/release-notes.md](../.github/release-notes.md), with `{{VERSION}}` replaced by the version. Keep that template aligned with the installation and upgrade steps in both README files.

## Validate the draft and publish manually

The maintainer downloads the application ZIP from the draft in a browser and validates that exact file before publishing. The validated file and the file users receive must be the same. Publish the release manually only after validation succeeds, and confirm that it is not marked as a prerelease.

If the draft assets are overwritten after any validation, that validation is void. Download the replaced application ZIP again and repeat the validation before publishing.

## When a draft has problems

Use one of these two paths:

- **The code is correct, but the release process failed** (for example, upload was interrupted or an asset is damaged): rerun the workflow for the same tag. The workflow overwrites the draft assets. Because the files have changed, all earlier draft validation is void; download and validate the replaced application ZIP before publishing.
- **The content must change** (the app, packaging script, or workflow itself needs a fix): merge the fix, increment `VERSION`, update the changelogs, push a new tag, and validate the new draft. Delete the old draft. Do not move or delete the old tag. A rerun is not enough because it still builds the commit selected by the old tag.

A pushed tag is never moved or deleted, even when its draft is abandoned. The version number can therefore skip a value.

## Local release validation

This verifies the universal Release build, bundle metadata, compiled App Icon asset catalog, Hardened Runtime, resources, and archive without claiming that the app is publicly trusted:

```sh
BUILD_NUMBER=1 script/release.sh --adhoc
```

Outputs are written to `dist/release/`:

- `Eligo.app`
- `Eligo-<version>-macos-universal.zip`
- `Eligo-<version>-macos-universal.zip.sha256`

## Later upgrade path: Developer ID signing and notarization

Developer ID signing and notarization are not required for the current ad-hoc public release. Keep this path ready for a later distribution upgrade.

One-time setup:

1. Replace the default `io.github.xwaynedx.eligo` if you own a different reverse-DNS namespace. Keep the chosen identifier stable across releases.
2. Install a `Developer ID Application` certificate in the login keychain.
3. Store App Store Connect credentials for notarization:

   ```sh
   xcrun notarytool store-credentials Eligo-notary
   ```

Build an application ZIP containing a signed and notarized app:

```sh
BUILD_NUMBER=1 \
SIGNING_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE="Eligo-notary" \
script/release.sh --notarize
```

When this upgrade path is adopted, the notarized release gate is complete only after `notarytool`, stapling, and Gatekeeper assessment all pass. Use a unique, increasing `BUILD_NUMBER` for every submitted build. To publish Apple-Silicon-only intentionally, set `ARCHS=arm64` and disclose that requirement in the release notes.

## Product release checklist

### Before tagging

- Confirm the version in `VERSION`; the workflow uses its run number as the build number.
- For the first prebuilt application release, confirm `VERSION` is higher than `0.2.0`; `0.2.0` was source-only.
- Confirm the final bundle identifier is `io.github.xwaynedx.eligo`.
- Before documenting first-open behavior, start each case in a clean environment and confirm Gatekeeper is enabled with `spctl --status`. Download the candidate ZIP in a browser and confirm the extracted app has a quarantine attribute. Compare opening it directly from Downloads with moving it to Applications in Finder before opening. Repeat the Applications test with only the quarantine attribute removed from a verified test copy. Record the alert, process path, and whether the Welcome Guide appears. A process can exist while macOS is blocking launch. Verify the normal approval steps separately on the draft ZIP.
- Review `README.md`, `README.zh-CN.md`, `CHANGELOG.md`, `CHANGELOG.zh-CN.md`, `docs/privacy.md`, and `docs/support.md`. Confirm that the language-switch links and both chooser screenshots are included in the public source tree.
- Confirm the release notes template matches the installation and upgrade steps in both README files.
- Confirm the public candidate has been reviewed and merged. On the exact `main` commit to be tagged, verify that Linux and both macOS jobs ran and passed. A skipped job does not count. If a changelog, documentation, or website change skipped the macOS jobs, run CI manually on `main` and verify the run's commit SHA and all three results before tagging. Manual runs and the tag workflow always run the full suite.
- Confirm the update-checker tests pass on that exact commit. Verify request headers, the absence of cookies, credentials and incoming link data, redirect handling, and a single request with no automatic retries. Check that overlapping link delivery, activation and manual checks share one in-flight request.
- Use a controlled newer release to check the one-time reminder. Confirm the menu item remains available and restarting Eligo does not repeat the reminder. If a manual check shows you the version first, the automatic reminder should never appear for that version. In a separate run, close, minimize, or fully cover About or Settings before the manual check returns. The next automatic check should still be able to announce that version.
- Check that the reminder waits for the chooser or menu to close and for the icon to reappear when the menu bar is hidden in full screen. Verify that the arrow follows the icon, typing and clicks reach the underlying app, and VoiceOver announces the version once.
- Simulate an unavailable icon when Eligo displays feedback for deferring a link, toggling Always Show Chooser, or checking for updates from the menu bar. These messages should appear briefly near the top of the screen without an arrow.
- Confirm the tag is `v` followed by the exact contents of `VERSION`.

### Before publishing the draft

- Confirm the draft contains `Eligo-<version>-macos-universal.zip` and `Eligo-<version>-macos-universal.zip.sha256`, both non-empty.
- Download the application ZIP from the draft in a browser. Verify its checksum and quarantine behavior, confirm that the executable contains `arm64` and `x86_64`, confirm Hardened Runtime is enabled, and confirm the bundle does not contain `get-task-allow`.
- Validate installation, the macOS approval path, and the upgrade path exactly as written in the README and release notes: quit Eligo, replace the copy in Applications, reopen it, allow it when macOS requires approval, and confirm the version in About Eligo.
- Keep the previous public version in a separate environment for the [post-publication upgrade check](#after-manual-publication). Update Check cannot discover a draft.
- Confirm routing settings, the browser list, default-browser registration, and Launch at Login behavior match the current documentation after replacement.
- Smoke default-browser registration, a Domain Rule, the Browser Chooser, and Launch at Login on the replacement build.
- On a smaller display, check that the Welcome Guide opens horizontally centered on first launch and when reopened from the menu bar. Click **Next** without moving the window in both cases.
- On a clean install, confirm that the Welcome Guide shows the switch selected before any choice is saved. Finish with it on and off in separate runs. Confirm the saved value in Settings → General after relaunch. Skipping or closing the guide must leave the previous value unchanged, including when the switch was changed in the guide.
- Replace both hidden comments in the release notes with highlights in English and Simplified Chinese. Preview the draft and confirm both summaries are visible and match the changelogs.
- Confirm the draft release notes match both README files and name the correct assets.

### After manual publication

- Confirm the release is published as a normal release, not a draft or prerelease, and that GitHub treats it as the latest release.
- After publication and after every edit to the release notes, reopen the public release page. In each language, check that the highlights are visible, follow the installation and changelog links to the correct tag, and expand the instructions to confirm the checksum command appears in a code block and copies correctly.
- Confirm the public assets have the same checksums as the validated draft assets. If they differ, treat the release as unvalidated and resolve it before announcing or relying on it.
- On the previous public version, check for updates. Confirm the new version appears in the menu and survives a relaunch and a failed manual check. Open its release page through the configured browser routing. Upgrade via Finder, check the new version in About Eligo, and confirm the notification is gone.
- On the new version, check from the menu, About Eligo, and Settings → General. Confirm the result matches the latest release and a manual check while offline gives a reason. Where a newer release is available, all three download actions should open the same release page.
- Before the first saved choice and while automatic checks are off, send a web link and confirm that no automatic request starts. Enable checks and confirm the first attempt time is recorded. Within 24 hours, activating Eligo, sending another web link or turning the setting off and on again should leave that time unchanged.
- Confirm checking from the menu does not disturb a link already waiting in the Browser Chooser.
- Record the tool used to observe update traffic and whether the destination was `api.github.com`. Distinguish a local proxy connection from an observed upstream destination. Use the request tests for exact counts.
- Record any abandoned draft, its version, the reason, and which draft-recovery path was used; confirm its tag was not moved or deleted.
- Record the machine, macOS version, and architecture used for acceptance, and state plainly which systems or architectures were built but not validated on real hardware.

### Automatic checks before public promotion

Observe the last automatic attempt time across launches over several days. Keep the system clock unchanged.

1. After a failed automatic check, activate Eligo and send a web link within 24 hours. Confirm the attempt time stays unchanged.
2. Once more than 24 hours have passed and any rate limit has expired, send an HTTP or HTTPS link in the background. Use a Domain Rule that opens it directly. Confirm Eligo stays in the background, the browser receives the link once, and the attempt time advances. Record whether the link launched Eligo or it was already running.
3. Turn off automatic checks. Confirm that relaunching Eligo, activating it and sending web links leave the attempt time unchanged. Verify that manual checks still work.

### Real-browser checks before public promotion

Use the release build and record the browser version, macOS version and CPU architecture. Test each listed destination with the browser quit and again with it running. Use a distinct test URL for each attempt and verify the browser receives it exactly once in the requested mode.

| Browsers | Destinations |
| --- | --- |
| Safari, Chrome Canary, Firefox Developer Edition, Arc, Dia, Opera, Vivaldi, Orion | Normal. Confirm Private is unavailable. |
| Google Chrome, Brave Browser, Helium, stable Firefox, Zen Browser | Normal and Private |
| Microsoft Edge | Normal and Private. Keep its verification status explicit until tested. |

For Private, confirm that a test cookie set in a Normal window is absent in the Private window. Exercise a matching Domain Rule, an unmatched link, a Bypass Destination, and Always Show Chooser. Open a local HTML file and check that the chooser starts on Normal and offers Private only where supported. Record passes, failures and untested cases separately. Firefox Nightly remains outside formal acceptance.

## Publish the website

Website deployment is separate from app releases. Merging a pull request and pushing a version tag leave the live site unchanged.

1. For the first deployment, set **Settings → Pages → Build and deployment → Source** to **GitHub Actions**. Restrict deployments in the `github-pages` environment to the `main` branch.
2. Review both pages in `site/` against the current README files and the latest release. Check the language switch, interactive demo, and installation links.
3. When ready to publish, open **Actions → Publish website → Run workflow**, select `main`, and confirm. The workflow uploads only `site/` from the selected commit.
4. Open the deployment URL and check [简体中文](https://xwaynedx.github.io/Eligo/) and [English](https://xwaynedx.github.io/Eligo/en/). Verify that scripts, styles, and images load without CSP errors or requests to third-party services.

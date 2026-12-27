# Eligo release process

Releases produced by this process include the source and a prebuilt universal application ZIP. The app inside the ZIP is ad-hoc signed and not notarized; users must manually allow the app in macOS when they open it after download. Developer ID signing and notarization remain a later upgrade path, not a requirement for the current ad-hoc public release.

## Prepare the version and public source

1. Keep `VERSION` and the planned versions in [CHANGELOG.md](../CHANGELOG.md) and [CHANGELOG.zh-CN.md](../CHANGELOG.zh-CN.md) consistent. Keep the release contents aligned across both languages. While preparing a release, keep the English notes under `Unreleased` and the Chinese notes under `尚未发布`.
2. Push the release candidate to a temporary branch and open a pull request to `main`. Keep the branch up to date with `main`; require `linux-checks`, `build-and-test (macos-15)`, and `build-and-test (macos-26)` to pass on the same candidate before merging. Archive the complete workflow logs with the source-to-public commit mapping.
3. On the release date, update both changelogs in the private source repository. Change their headings to `<version> — YYYY-MM-DD` using the actual publication date. Commit both changelogs together in the private source, export and review a fresh public candidate, then use the same pull-request process for the reviewed changes. Changing either changelog triggers both macOS jobs. After merging, wait for all three CI checks on the resulting `main` commit.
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
- Review `README.md`, `README.zh-CN.md`, `CHANGELOG.md`, `CHANGELOG.zh-CN.md`, `docs/privacy.md`, and `docs/support.md`. Confirm that the language-switch links and both chooser screenshots are included in the public source tree.
- Confirm the release notes template matches the installation and upgrade steps in both README files.
- Confirm the public candidate has been reviewed and merged. On the exact `main` commit to be tagged, verify that Linux and both macOS jobs ran and passed. A skipped job does not count. If a documentation or website change skipped the macOS jobs, run CI manually on `main` and verify the run's commit SHA and all three results before tagging. Manual runs and the tag workflow always run the full suite.
- Confirm the update-checker tests pass on that exact commit, including the tests that document request headers, the absence of cookies and credentials, redirect handling, and that the checker sends one request for each check without retrying by itself.
- Confirm the tag is `v` followed by the exact contents of `VERSION`.

### Before publishing the draft

- Confirm the draft contains `Eligo-<version>-macos-universal.zip` and `Eligo-<version>-macos-universal.zip.sha256`, both non-empty.
- Download the application ZIP from the draft in a browser. Verify its checksum and quarantine behavior, confirm that the executable contains `arm64` and `x86_64`, confirm Hardened Runtime is enabled, and confirm the bundle does not contain `get-task-allow`.
- Validate installation, the macOS approval path, and the upgrade path exactly as written in the README and release notes: quit Eligo, replace the copy in Applications, reopen it, allow it when macOS requires approval, and confirm the version in About Eligo.
- Confirm routing settings, the browser list, default-browser registration, and Launch at Login behavior match the current documentation after replacement.
- Smoke default-browser registration, a Domain Rule, the Browser Chooser, and Launch at Login on the replacement build.
- Replace both hidden comments in the release notes with highlights in English and Simplified Chinese. Preview the draft and confirm both summaries are visible and match the changelogs.
- Confirm the draft release notes match both README files and name the correct assets.

For the first prebuilt application release, the before-publication part of phase-one acceptance proves the end-to-end download, approval, upgrade, and routing smoke path on the maintainer's machine. Update Check is verified immediately after publication as part of the same chain. The complete real-browser matrix is deferred until before public promotion.

### After manual publication

- Confirm the release is published as a normal release, not a draft or prerelease, and that GitHub treats it as the latest release.
- After publication and after every edit to the release notes, reopen the public release page. In each language, check that the highlights are visible, follow the installation and changelog links to the correct tag, and expand the instructions to confirm the checksum command appears in a code block and copies correctly.
- Confirm the public assets have the same checksums as the validated draft assets. If they differ, treat the release as unvalidated and resolve it before announcing or relying on it.
- Verify Update Check against the real release: a manual check reports the correct result, and its update traffic goes only to `api.github.com`. A manual check with networking unavailable reports a failure reason.
- Confirm automatic checks are off by default. While they are off and no manual check is requested, Eligo produces no update traffic. After automatic checks are enabled, the first attempt records a new attempt time and update traffic goes only to `api.github.com`; reactivation or turning the setting off and on again within 24 hours does not record a new attempt or produce new update traffic.
- Confirm checking from the menu does not disturb a link already waiting in the Browser Chooser.
- Record the network-observation tool and what it showed.
- Record any abandoned draft, its version, the reason, and which draft-recovery path was used; confirm its tag was not moved or deleted.
- Record the machine, macOS version, and architecture used for acceptance, and state plainly which systems or architectures were built but not validated on real hardware.

## Publish the website

Website deployment is separate from app releases. Merging a pull request and pushing a version tag leave the live site unchanged.

1. For the first deployment, set **Settings → Pages → Build and deployment → Source** to **GitHub Actions**. Restrict deployments in the `github-pages` environment to the `main` branch.
2. Review both pages in `site/` against the current README files and the latest release. Check the language switch, interactive demo, and installation links.
3. When ready to publish, open **Actions → Publish website → Run workflow**, select `main`, and confirm. The workflow uploads only `site/` from the selected commit.
4. Open the deployment URL and check [简体中文](https://xwaynedx.github.io/Eligo/) and [English](https://xwaynedx.github.io/Eligo/en/). Verify that scripts, styles, and images load without CSP errors or requests to third-party services.

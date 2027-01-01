# Eligo

English | [简体中文](README.zh-CN.md)

[![CI](https://github.com/xwaynedx/Eligo/actions/workflows/ci.yml/badge.svg)](https://github.com/xwaynedx/Eligo/actions/workflows/ci.yml)

Eligo is a native macOS menu bar app that lets you choose which browser opens a web link. It can also route selected domains directly to a configured browser.

![The Browser Chooser, with per-browser Normal and Private destinations](docs/screenshots/browser-chooser.png)

## Features

- Browser Chooser for HTTP and HTTPS links.
- Full-link copying, hover and Option previews, a pinnable link popover, and a compact chooser whose width stays stable for its browser list.
- Normal browsing, with Private mode on supported browsers.
- Domain Rules and Routing Scope controls, with rule creation from Settings or the Browser Chooser.
- Rule search, browser filters, and inline destination editing, with destinations grouped by Normal and Private mode.
- Default-browser registration for HTTP and HTTPS.
- Prebuilt App Download from GitHub Releases as a universal application ZIP.
- Check for updates from the Eligo menu, About Eligo, or Settings → General. You decide when to download and install a new version.
- Local HTML file handling.
- Browser discovery, ordering, enablement, and custom browser apps.
- English and Simplified Chinese UI.
- Routing settings, language, optional Launch at Login, and the Automatically Check for Updates setting in General, with setup status and configuration recovery actions.

Google Chrome, Brave Browser, Zen Browser, Helium, and stable Firefox have passed Private mode tests on real Macs. Earlier tests also verified cold and warm launches and cookie isolation in Chrome, Brave, and Helium. Eligo offers Private mode for Microsoft Edge, but we have not verified it on a Mac yet.

Firefox Nightly retains Normal and Private opening, but is excluded from formal real-device acceptance testing and carries no stability commitment. Other browsers retain Normal opening until a browser-specific Private path is verified.

The real-device checks used ordinary browser configurations. If a Private launch fails, Eligo does not retry the link in Normal mode. Eligo does not detect policies that disable private browsing. A Chromium-based browser subject to such a policy may handle the Private request in its Normal session. Do not rely on Private routing when such restrictions apply.

## Using the chooser and rules

### Inspecting the full link

Hover over the link or hold Option to preview the full URL in a separate popover. Click the expand button to pin it for reading, selecting text, and scrolling through long links. The host is emphasized in bold. The copy button always copies the original full URL, with confirmation inside the popover. When the popover is open, Esc closes it first; press Esc again to cancel the chooser.

### Keyboard controls and routing hints

| Key | Action |
| --- | --- |
| ↑ / ↓ | Move the current selection |
| First letter of a browser name | Cycle through matching browsers |
| 1–9, 0 (without Shift) | Open the corresponding browser's Normal destination (0 selects the tenth browser) |
| Shift + 1–9, Shift + 0 | Open the corresponding browser's Private destination |
| Shift + Return | Open the selected browser's Private destination |
| ⌘Return | Prefill a rule for this site using the currently highlighted destination |

Private actions and shortcuts are available for HTTP and HTTPS links and local HTML files (`.html`, `.htm`, and `.xhtml`). Local files always show the chooser with Normal mode selected by default.

On layouts such as French AZERTY, typing a top-row digit requires Shift, so that key combination requests Private mode. For Normal mode, use the numeric keypad or select the browser with ↑ / ↓ and press Return.

Requesting Private mode for a browser that does not support it plays an alert sound and leaves the chooser open. Use Tab or Shift + Tab to move between controls. Return, keypad Enter, or Space activates the focused control. For example, pressing Return on Chrome’s Private button asks Chrome to open the link privately. When the chooser itself has focus, Return opens the current selection.

The chooser initially selects the Normal destination of the most recently used browser from a successful manual selection. With Always Show Chooser enabled, a matching Domain Rule or Bypass Destination adds an icon beside its destination. The hint identifies the matched domain, browser, and mode; a bypass target is labeled as the out-of-scope default destination.

### Deferring and returning to a link

Click outside the Browser Chooser or a recovery panel to defer the link. The panel fades out and a brief menu-bar message says the link is still pending. To discard the current link, click Cancel or press Esc. If the URL preview is open, Esc closes it first. Switching apps alone leaves the link in place.

The Eligo menu lists the 10 most recently deferred links, newest first, with their sources when available. Earlier links remain available in a submenu. Deferring the exact same URL again moves it to the top with its latest source and keeps any warning from an earlier attempt. This also applies to local HTML files. Different query strings or fragments count as different links. Choose a link to return to it once the current request is finished. A recalled link always asks for a destination, even when it matches a Domain Rule or the Bypass Destination. If delivery was uncertain before deferral, the chooser warns that the link may already have opened. Continuing the original recovery flow directly skips that warning.

Clear All Deferred Links… asks you to confirm the number of links to discard. It keeps the current link, queued links, and any links deferred while the confirmation is open. Deferred links are stored in memory and cleared when Eligo quits.

### Creating and managing rules

Choose Add Rule… in Settings → Rules, or Create rule for this site… (⌘Return) in the Browser Chooser. The chooser entry prefills the current domain and highlighted destination. After a successful save and editor dismissal, the original link opens once using the saved destination. Canceling the editor or closing Settings returns to the chooser for the original link; later links wait until that link has been handled.

Both entry points use the same rules, with the form and save button explaining the action:

- Reuse an existing rule when the domain, subdomain scope, and destination match. When adding an exact-only rule, if that domain has no exact-only rule but already has a rule including subdomains with the same destination, reuse that rule.
- Explicitly update an existing rule when changing the destination for the same matching scope.
- Expand an existing rule when the domain and destination stay the same and its scope changes from exact-only to including subdomains.
- Keep exact and subdomain rules with different destinations. Exact rules take precedence, and more specific subdomain rules continue to win over broader ones.

Rules supports searching by domain or browser name, filtering by browser, and changing Normal / Private destinations directly in a rule's row. Rules retained for a disabled browser remain searchable by its name, and their destinations keep the browser name with an unavailable label. Edit in the list always edits the selected rule.

### General settings

Settings is divided into General, Browsers, and Rules. General brings together routing settings, language, Launch at Login, and Automatically Check for Updates. Once setup is complete, it shows a compact ready status that can be expanded for details. If Eligo is no longer the default browser, no browser is available, or the saved configuration cannot be read, it shows the relevant setup or recovery action.

## Requirements

- macOS 15.0 or later on an Apple silicon or Intel Mac.
- At least one browser that handles HTTP or HTTPS links.

On an Apple silicon Mac running macOS 26.4, we tested upgrading from Eligo 0.3.0 to 0.4.0. On the same Mac, we tested the full link preview, browser chooser, and update controls in a separate 0.4.1 test build. We also checked rounded corners, shadows, and keyboard focus in a macOS 26.6.2 virtual machine. The universal build targets macOS 15 and Intel Macs. Installation on those configurations still needs testing on real hardware.

## Install

### Download the prebuilt app

> **Safari users**
>
> Before downloading, go to Safari → Settings → General and turn off **Open “safe” files after downloading** to keep the original ZIP for verification. If Safari asks for permission to download from GitHub, click **Allow**. You can restore the setting once both files have downloaded.

1. Under **Assets** on the [latest release](https://github.com/xwaynedx/Eligo/releases/latest), download `Eligo-<version>-macos-universal.zip` and `Eligo-<version>-macos-universal.zip.sha256`. Keep both files in the same folder with their original names.
2. In that folder, open Terminal and run the following command, replacing `<version>` with the version you downloaded. Continue only when the file name is followed by `OK`.

   ```sh
   shasum -a 256 -c Eligo-<version>-macos-universal.zip.sha256
   ```

### First installation

Eligo is ad-hoc signed and has not been notarized by Apple. Only approve a download you trust and have verified.

1. Open the ZIP in Finder. Drag **Eligo** into **Applications** and open it there. If you open it directly from **Downloads**, macOS may use a temporary path.
2. If you see **“Eligo” Not Opened** and Apple says it could not verify that Eligo is free of malware, click **Done**. If Eligo opens, skip to step 4.
3. In **System Settings → Privacy & Security**, find Eligo and click **Open Anyway**. Confirm in the next dialog and authenticate if prompted. [Apple’s guide to these alerts](https://support.apple.com/en-us/102445) explains when to stop.
4. In the menu bar, click the Eligo icon and choose **About Eligo**. Check the version against the release you downloaded.

In the Welcome Guide, set Eligo as your default browser and choose whether to [check for updates automatically](#update-check). To return to the guide, choose **Show Welcome Guide** from the Eligo menu.

If you skipped setup, open **Settings → General** and click **Set** under **Default Browser**. Confirm Eligo when macOS asks. You can also select it in **System Settings → Desktop & Dock → Default web browser**. Try a link from Mail to check that the chooser appears or a matching rule opens the link.

### Upgrade

1. Download and verify the new ZIP as above. Finish any deferred links you want to keep, then choose **Quit** from the Eligo menu.
2. Open the ZIP in Finder. Drag **Eligo** into **Applications** and choose **Replace**.
3. Reopen Eligo from **Applications**. If the verification alert appears again, follow steps 2–3 under [First installation](#first-installation).
4. Open **About Eligo** from the menu bar and confirm the new version.

When we upgraded to Eligo 0.3.0 on macOS 26.4, we had to approve the new download again. The upgrade preserved existing rules, the browser list, the default browser, and the Launch at Login setting. Upgrading leaves your automatic check setting unchanged.

### Terminal troubleshooting

If verification reports `FAILED open or read`, check the folder and file names. If Safari unpacked the ZIP, turn off automatic opening as described above and download the original ZIP again. If the checksum does not match, stop and download both files from the same release.

To check whether the installed app has a download quarantine attribute, run this read-only command.

```sh
xattr -p com.apple.quarantine /Applications/Eligo.app
```

If the command prints a value, the attribute is present. If it reports `No such xattr`, the app bundle has no such attribute. For a missing file, check that you moved Eligo to Applications.

For the verification alert, use **Open Anyway** as described under [First installation](#first-installation). The following command removes the quarantine attribute from Eligo and its contents. In our macOS 26.6.2 virtual machine, the Eligo 0.4.0 release candidate then opened without asking for approval.

Use this command only for troubleshooting. First make sure you downloaded the ZIP from the official release page and verified it before extracting Eligo. Stop if [macOS reports that the app is damaged or will harm your Mac](https://support.apple.com/en-us/102445).

```sh
xattr -dr com.apple.quarantine /Applications/Eligo.app
```

## Update Check

Choose **Check for Updates…** from the Eligo menu, or click **Check for Updates** in **About Eligo** or **Settings → General**. All three share a single check. To open the release page, choose **Update Available** in the menu or follow the **Update available** link marked **↗** in either window. Eligo never downloads or installs updates.

When an automatic check finds a new version, Eligo briefly shows the version number below its menu bar icon. You'll see this reminder only once per version, even across restarts. If a manual check already showed you that version, Eligo skips the reminder. The download page remains available from the menu.

On a fresh install, automatic checks stay off until you save a choice. The last screen of the Welcome Guide shows your previous choice, or preselects **Automatically Check for Updates** if you have never made one.

- Click **Start Using Eligo** to save your choice. The shortcut on that screen (**Add Your First Rule** or **Open Settings**) also saves it. Skipping or closing the guide leaves the setting unchanged.
- You can change the switch at any time in **Settings → General**. Changes there take effect immediately.

When you turn on automatic checks, Eligo determines whether a check is due. It does the same whenever it becomes active or receives an HTTP or HTTPS link. This includes links that open through a rule while Eligo stays in the background.

Eligo sends an automatic request to GitHub only when a check is due. Attempts are normally at least 24 hours apart, even after a failure. Update requests never include your links, and links open without waiting for a response. See [Privacy](docs/privacy.md#update-check) for details.

## Development

### Build from source

Building the app requires macOS 15 or later and a full Xcode installation with a Swift 6 toolchain. The build script compiles the app icon with `xcrun actool`, which the standalone Command Line Tools do not provide.

1. Clone this repository and enter it.

   ```sh
   git clone https://github.com/xwaynedx/Eligo.git
   cd Eligo
   ```

2. Build, install to `/Applications`, and launch.

   ```sh
   ./script/build_and_run.sh
   ```

   The script ad-hoc signs the bundle and replaces `/Applications/Eligo.app`.

### Testing and debugging

Use SwiftPM to build and run the tests.

```sh
swift build
swift test
```

Use [the build script](#build-from-source) to exercise AppKit and LaunchServices with a local `.app` bundle. [CONTRIBUTING.md](CONTRIBUTING.md) has the full contributor setup.

For local debugging, use `./script/build_and_run.sh --debug` (or `debug`). It builds and signs the bundle, replaces the installation in `INSTALL_DIR` (default `/Applications`), verifies it, then opens its executable in LLDB. Set a breakpoint with `breakpoint set --name main`, enter `run`, and use `continue` after it stops.

Debug mode adds `com.apple.security.get-task-allow` to a temporary copy of the entitlements and retains Hardened Runtime. The temporary file is removed on exit; rebuilding in `run` or `verify` mode uses the canonical entitlements without the debugging permission. Release builds also use the canonical entitlements.

To use the built bundle in place, set `INSTALL_DIR="$PWD/dist"`. The build step replaces the entire `dist/Eligo.app`, including anything inside the old bundle. If the install path resolves to the new bundle, including through a relative path or a symlink, installation skips a second deletion and copy. The script attempts to register the new bundle, then launches it or opens it in LLDB according to the selected mode. For other install locations, the script checks the paths after the build. If one bundle is inside the other or either path cannot be resolved, the script stops before the install step deletes the target or copies the new bundle.

## Release

See the [changelog](CHANGELOG.md) for release contents and the [release guide](docs/releasing.md) for the release process, including prebuilt application ZIPs and the later Developer ID signing and notarization path.

## Privacy

Eligo does not use accounts, analytics, or remote telemetry. URLs are passed to the browser selected by the user, and preferences are stored locally on the Mac. Update Check requests go directly from Eligo to GitHub. Opening the release page or downloading the application ZIP in a browser also connects directly to GitHub, not a developer server. See [docs/privacy.md](docs/privacy.md).

## Support

Open `About Eligo` from the menu bar and choose `Support Guide`. Use `Copy Support Info` when reporting a problem, then include the steps to reproduce and the browser involved. More troubleshooting guidance is in [docs/support.md](docs/support.md).

## License

Eligo is source-available software distributed under the [Sustainable Use License, Version 1.0](LICENSE).

Personal use, non-commercial use, and use within your own business are permitted, including modifications for those purposes. You may distribute or provide the software to others only free of charge for non-commercial purposes. Selling Eligo or a modified version requires separate permission from the copyright holder. Copies must retain the license and copyright notices, and modified copies must clearly state that they have been modified.

# Changelog

English | [简体中文](CHANGELOG.zh-CN.md)

## Unreleased

### Changes

- Deferring the same URL again moves it to the top of the list with its latest source and keeps any warning that it may already have opened.

### Fixes

- Fixed a missed first click on a browser row while the full link preview was pinned.
- Fixed bright corners in the shadows of the full link preview, the queued link notice, and the confirmation for clearing deferred links.
- In Settings and About Eligo, the check button stays in place and the previous result stays visible during a recheck. If an automatic check fails, the previous result and any version link remain visible. Manual checks show the reason for a failure. About Eligo opens without focusing a control. With keyboard navigation enabled, press Tab to reach the button or the link to the release page.

## 0.4.0 — 2027-01-01

### Features

- Choose whether to check for updates automatically on the last screen of the Welcome Guide. If you have never chosen, the switch starts on. Finishing the guide saves your choice. Skipping, closing the guide, or upgrading preserves your current setting.
- Check for updates in About Eligo and Settings → General as well as from the menu bar. All three share a single check and link to the same release page when an update is available.
- With automatic checks enabled, Eligo can now check for updates when it receives a web link, even if a rule opens the link while Eligo stays in the background. The link opens without waiting for the result.
- When an automatic check finds a new version, Eligo briefly shows its version number below the menu bar icon. Eligo shows this reminder once per version and skips it if a manual check already showed you that version.

### Fixes

- Fixed an issue where the Welcome Guide opened too far to the right. On smaller screens, the **Next** button could end up off-screen. The guide now opens centered every time, including when you reopen it from the menu bar.
- When the Eligo icon is visible, menu bar messages once again point to it with a small arrow.

## 0.3.0 — 2026-12-27

Eligo 0.3.0 is the first version to include a prebuilt Mac app alongside the source code.

### Features

- Added Prebuilt App Download through GitHub Releases as a universal application ZIP. The app inside the ZIP is ad-hoc signed and requires manual approval in macOS when opened after download.
- Added Update Check: a manual **Check for Updates…** menu item and an optional **Automatically Check for Updates** setting in General. Eligo only checks and prompts; it does not download or install updates.
- Open local HTML files (`.html`, `.htm`, and `.xhtml`) in Private mode on supported browsers. The Browser Chooser still opens with Normal mode selected.

### Changes

- Click outside the Browser Chooser or recovery panel to defer a link. Click **Cancel** or press Esc to discard it. If the URL preview is open, Esc closes the preview first.
- When you defer a link, the menu bar message appears without taking keyboard focus. If another link is queued, you can select a browser by number without clicking the next chooser first.
- Hovering over a link now shows a read-only preview. Click the link or the arrow next to it to pin the preview and show its Copy and Close buttons.
- The status menu shows the 10 most recent deferred links and keeps older ones in a submenu. **Clear All Deferred Links…** keeps any links deferred while you confirm. Quitting Eligo clears all deferred links.
- Once the current request finishes, recall a deferred link to choose its destination, even if a rule matches. If delivery was uncertain, the chooser warns that the link may already have opened.
- Separate launch delivery from activation: accepted launches stop waiting after 2.5 seconds warm or 5 seconds cold, without resending the link. Failed or uncertain delivery keeps the link in a recovery panel with keyboard navigation, explicit retry, and Copy Link and Open Settings.
- When you create a rule from the chooser, Eligo notifies you if another link joins the queue. Switching apps keeps your draft and pending link. Use the status menu to see the queue count, return to the chooser, recovery panel or draft, or stop waiting for browser activation.
- Reduced stuttering when scrolling through long lists of Domain Rules. Eligo now builds each destination menu when you open it or focus it with the keyboard.

### Fixes

- Fixed an issue where the first link could be lost if Eligo was not already running.
- Fixed a bug that could prevent you from turning on **Launch at Login** for the first time in General settings.
- The chooser, recovery panel, URL preview and confirmation for clearing deferred links now appear over full-screen apps without switching desktops.
- Improved window ordering and keyboard focus when opening or canceling links so that Settings stays behind the source app and typing during handoff doesn't change a rule draft.
- Fixed an issue on macOS 15 where Eligo could miss HTML files with relative file URLs.
- Changing a rule's destination in the list now keeps the original destination if the selected browser became unavailable while the menu was open.

### Support scope

- Google Chrome, Brave Browser, Zen Browser, Helium and stable Firefox have real-device Normal and Private verification under ordinary configurations. Chrome, Brave and Helium have also passed cold/warm launches through the current Eligo app and Cookie-isolation checks. Microsoft Edge verification is deferred.

## 0.2.0 — 2026-11-24

Eligo’s first public release is distributed as source code.

### License

- Adopted the [Sustainable Use License, Version 1.0](LICENSE), allowing personal and internal business use while restricting distribution to free, non-commercial purposes.

### Features

- Native macOS menu bar app for choosing which browser opens HTTP, HTTPS and local HTML links.
- Domain Rules, Routing Scope and a Bypass Destination for automatic routing, with an Always Show Chooser override.
- Shared rule creation behavior in Settings and the Browser Chooser, with explicit reuse, updates, and scope expansion. Exact and subdomain rules can coexist with different destinations; list editing remains bound to the selected rule.
- The original link is retained while creating a rule from the Browser Chooser and opens once using the final destination after a successful save. Canceling or closing Settings returns to the original link's chooser, while existing editors and later queued links are preserved.
- Browser discovery, ordering, enablement and custom browser apps, with matching numeric shortcuts in Browsers Settings and the Browser Chooser.
- Full-link copying with brief confirmation. Hover or hold Option to preview the full URL in a separate popover; click expand to pin it, select text, and scroll. The host is emphasized in bold, and copying preserves the original URL.
- Typing a digit without Shift opens the corresponding browser's Normal destination. Shift + a number key requests its Private destination. On layouts that require Shift for top-row digits, use the numeric keypad or the arrow keys followed by Return for Normal mode.
- ⌘Return opens the rule editor with the current domain and highlighted destination filled in for review before saving. Return on a focused browser row opens that browser in Normal mode.
- With Always Show Chooser enabled, routing hints appear beside the matching Normal / Private destination, identifying the matched domain, browser, and mode, or the out-of-scope default destination. Recent Browser still determines the initial selection.
- Rule search by domain or browser name, browser filters, and inline destination editing. Rules retained for disabled browsers keep their browser names and unavailable labels; destination menus are grouped by Normal and Private mode.
- A chooser width determined by its browser list, independent of link and source-caption length; web titles show the scheme, host and non-default port by default.
- Foreground Normal opening, including selecting a newly opened Firefox Nightly tab, while preserving one URL delivery per request.
- Private destinations for supported browsers, neutral resting Private icons, and distinct hover and keyboard-focus states.
- Link Source captions, with Unknown source for unresolved senders and no source caption for local files.
- English and Simplified Chinese, a first-run setup guide, default-browser setup feedback, optional Launch at Login, and local support information.
- General / Browsers / Rules settings layout. General groups routing settings, language, and Launch at Login, with compact setup status and recovery actions for default-browser, available-browser, or configuration problems.
- Bulk Domain Rule editing, multi-selection and deletion, Routing Scope editing, and recovery guidance for unreadable saved routing preferences.

### Support scope

- Google Chrome, Zen Browser, Helium and stable Firefox have real-device Normal and Private verification under ordinary configurations. Brave and Microsoft Edge have declared Private support awaiting real-device verification.
- Firefox Nightly retains Normal and Private opening but is outside the formal real-device acceptance matrix and carries no stability commitment.
- Private restrictions imposed by browser policies are not detected. A restricted Chromium-based browser may handle a Private request in its Normal session; see the [README](README.md#features).
- No prebuilt application download or update-check service is included in this source release.

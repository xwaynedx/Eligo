# Eligo Privacy

Last updated 2026-12-29

Eligo is a local menu bar utility. It does not require an account. Eligo has no server of its own and does not send browsing data to the developer.

## Data handling

- Eligo does not include analytics, advertising, or remote telemetry.
- Web URLs are passed to the browser destination selected by the user. Eligo does not alter or upload the URL.
- Browser preferences, routing rules, language choice, Update Check settings and state, and recent-browser state are stored in local macOS preferences.
- Browser discovery reads installed application metadata and LaunchServices registrations on the Mac.
- Diagnostic information copied from the About window contains only the app version/build, macOS version, and CPU architecture.

Eligo may write operational messages to the local macOS unified log. URL values used for routing are marked private where they are logged; the chooser displays only a shortened host-oriented representation by default.

## Update Check

Eligo can tell you when a newer public release is available. It never downloads or installs updates. You can check manually from the Eligo menu, About Eligo, or Settings → General. Simultaneous checks share one request.

### Your choice

On a fresh install, automatic checks are off until you save a choice. If you have never made a choice, the last screen of the Welcome Guide shows **Automatically Check for Updates** selected. You can clear it before finishing. **Start Using Eligo**, **Add Your First Rule**, and **Open Settings** on that screen all save the switch. Skipping or closing the guide keeps the previous setting. Upgrading also preserves it.

You can change the setting immediately in **Settings → General**. Eligo stores your choice, the time of the last automatic attempt, any rate limit and any known newer release on your Mac. To avoid repeat reminders, it also remembers which versions it has shown you in a reminder or a manual check. This record stays on your Mac.

### When Eligo contacts GitHub

- When you turn on automatic checks, Eligo determines whether a check is due. While the setting is on, Eligo makes the same decision whenever it becomes active or receives an HTTP or HTTPS link, even if a rule opens the link in the background.
- Eligo sends an automatic request only when a check is due. Automatic attempts are normally at least 24 hours apart, even after a failure. Adjusting the system clock can bring one check forward.
- Turning off automatic checks stops future automatic requests. You can still check manually.
- When a check contacts GitHub, Eligo sends a GET request directly to `https://api.github.com/repos/xwaynedx/Eligo/releases/latest`. The request does not pass through a server operated by the developer.
- If a GitHub rate-limit retry time is still active, Eligo reports that state locally and does not send a new request until that time has passed.
- The update request contains no part of the link you opened, including its domain. It does not identify the sending app or the browser you chose.
- Eligo sets the request headers `Accept: application/vnd.github+json`, `User-Agent: Eligo`, and `Accept-Language: en`. The request does not include cookies, credentials, or device or usage information. As with any network request, the receiving server can see the IP address the request comes from.
- Opening the release page or downloading an application ZIP is also a direct connection to GitHub; Eligo does not relay it.
- For update checks and application ZIP downloads, the developer does not receive the requester's IP address or per-request logs.
- For update checks and downloads, the developer can see only aggregate numbers that GitHub provides to repository owners, such as application ZIP download counts and repository page views.
- GitHub's handling of information it receives is governed by GitHub's privacy policy.

## Permissions

Eligo does not request Accessibility, Automation, Contacts, Photos, Location, or other personal-data permissions. Launch at Login uses the macOS Login Items service and may require approval in System Settings.

## Changes

If a future release adds analytics, accounts, or another network feature, this notice must be updated before that feature is distributed.

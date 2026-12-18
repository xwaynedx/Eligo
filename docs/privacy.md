# Eligo Privacy

Last updated: 2026-12-17

Eligo is a local menu bar utility. It does not require an account. Eligo has no server of its own and does not send browsing data to the developer.

## Data handling

- Eligo does not include analytics, advertising, or remote telemetry.
- Web URLs are passed to the browser destination selected by the user. Eligo does not alter or upload the URL.
- Browser preferences, routing rules, language choice, Update Check settings and state, and recent-browser state are stored in local macOS preferences.
- Browser discovery reads installed application metadata and LaunchServices registrations on the Mac.
- Diagnostic information copied from the About window contains only the app version/build, macOS version, and CPU architecture.

Eligo may write operational messages to the local macOS unified log. URL values used for routing are marked private where they are logged; the chooser displays only a shortened host-oriented representation by default.

## Update Check

Eligo can check whether a newer public release exists and report it to the user. It does not download or install updates.

- Update checks happen only after the user chooses **Check for Updates…**, or when an automatic check is due. Automatic checks are considered only if **Automatically Check for Updates** is enabled when Eligo becomes active or the user turns that setting on. They are off by default and usually run at most once a day. If the system time is adjusted, an automatic check may happen once earlier than that schedule.
- When a check contacts GitHub, Eligo sends a GET request directly to `https://api.github.com/repos/xwaynedx/Eligo/releases/latest`. The request does not pass through a server operated by the developer.
- If a GitHub rate-limit retry time is still active, Eligo reports that state locally and does not send a new request until that time has passed.
- Eligo sets the request headers `Accept: application/vnd.github+json`, `User-Agent: Eligo`, and `Accept-Language: en`. The request does not include cookies, credentials, or device or usage information. As with any network request, the receiving server can see the IP address the request comes from.
- Opening the release page or downloading an application ZIP is also a direct connection to GitHub; Eligo does not relay it.
- For update checks and application ZIP downloads, the developer does not receive the requester's IP address or per-request logs.
- For update checks and downloads, the developer can see only aggregate numbers that GitHub provides to repository owners, such as application ZIP download counts and repository page views.
- GitHub's handling of information it receives is governed by GitHub's privacy policy.

## Permissions

Eligo does not request Accessibility, Automation, Contacts, Photos, Location, or other personal-data permissions. Launch at Login uses the macOS Login Items service and may require approval in System Settings.

## Changes

If a future release adds analytics, accounts, or another network feature, this notice must be updated before that feature is distributed.

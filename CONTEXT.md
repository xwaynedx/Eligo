# Eligo

Eligo decides whether a web link should open immediately or pass through a chooser, and which browser destination should receive it. These terms are the canonical language for product, code, tests, and documentation.

## Language

**Installed Browser**:
A browser application discovered on the Mac or added by the user.
_Avoid_: Destination, browser option

**Open Destination**:
A selectable way to open a link, combining an Installed Browser with an opening mode such as Normal or Private.
_Avoid_: Browser when the mode matters

**Normal Destination**:
An Open Destination that uses the Installed Browser's ordinary browsing session.
_Avoid_: Default destination

**Private Destination**:
An Open Destination that asks the Installed Browser to open the link in Private mode. Eligo does not retry a failed Private launch in Normal mode. A Chromium-based browser with Private browsing disabled by policy may handle the request in its Normal session. See the [browser support notes](README.md#features) for verification by browser.
_Avoid_: Incognito browser, anonymous destination

**Experimental Private Destination**:
A temporarily exposed Open Destination used for real-app validation before a browser's Private adapter is verified. It must be labelled as experimental and is not part of the verified support promise.
_Avoid_: Supported Private Destination

**Browser Chooser**:
The transient interface in which the user selects an Open Destination for one link. Its browser list is the set of Installed Browser rows inside the chooser.
_Avoid_: Browser list, picker popup

**Deferred Link**:
A link held in session memory after the user clicks outside the Browser Chooser or a recovery panel. Deferring the same exact URL again replaces the previous entry with a new DeferredID and the latest source. The newest entry keeps any prior warning that the link may already have opened. It remains individually recallable from the status menu until recalled, explicitly cleared, or Eligo quits. If uncertain delivery was recorded before deferral, the possible-prior-open warning appears only in a chooser for the recalled RoutingRequest, not merely when the original recovery flow continues. The Chinese interface uses “已挂起链接” for the links eligible for clearing and “待处理链接” for the broader set of pending links, which can include a frozen active link.
_Avoid_: Saved link, suspended link

**Link Source**:
The application that sent a link into Eligo, resolved from the open-url event at receipt time and shown as a "From <app>" line in the Browser Chooser and recovery panels. A local file open has no Link Source; a sender that cannot be resolved (for example a short-lived script) is shown as Unknown source.
_Avoid_: Trigger source, sender app

**Routing Scope**:
The set of web domains whose links enter Eligo's domain-rule and chooser flow.
_Avoid_: Whitelist, blacklist, blocked domains

**Bypassed Link**:
A link outside the Routing Scope that opens directly in the Bypass Destination without evaluating Domain Rules, unless its RoutingRequest carries Explicit Decision Required after a Deferred Link is recalled.
_Avoid_: Blocked link, ignored link

**Bypass Destination**:
The normal Open Destination used for Bypassed Links. The Browser Chooser labels it “Out-of-scope default destination”（范围外默认目标）.
_Avoid_: System default browser

**Domain Rule**:
A domain matcher that opens an Open Destination directly, unless Always Show Chooser is enabled or the RoutingRequest carries Explicit Decision Required after a Deferred Link is recalled. The chooser labels its destination “Rule target”（规则目标）. In the rule editor, “both scopes” (两种范围) means keeping two Domain Rules for the same host with different Open Destinations. The exact-host rule handles the host itself. The rule that includes subdomains sets their default destination unless a more specific rule matches.
_Avoid_: Routing Scope entry, browser default

**Always Show Chooser**:
A persistent user override that converts every direct-open decision into a Browser Chooser decision. The chooser selects the most recently used browser.
_Avoid_: Ask next time, pause once

**Explicit Decision Required**:
The per-request constraint carried when a Deferred Link is recalled. It suppresses every automatic open for the whole RoutingRequest; neither a Browser Chooser nor a recovery presentation consumes it. A Destination Decision Surface is the Browser Chooser in which the user can select a Normal or Private Open Destination. An Infrastructure Recovery Surface is a pre-decision recovery used to repair scanning, enablement, availability, or configuration infrastructure; completing it must return to a Destination Decision Surface rather than opening automatically. This division covers pre-decision surfaces only: launch recovery happens after an explicit destination choice, so Try Again/Open Again is an explicit open, and the rule editor maps to the existing `UserInteractionSurface.ruleEditor` case. Saving a destination through that editor is also an explicit user choice for that request.
_Avoid_: Always Show Chooser, force chooser

**Recent Browser**:
The browser from the most recent successful choice made explicitly in the Browser Chooser. Domain Rule and Bypassed Link opens do not change it. The chooser always selects its Normal destination.
_Avoid_: Recent destination, rule preselection

**Update Check**:
The feature that checks whether a public release newer than the current version exists and informs the user without downloading or installing it.
_Avoid_: Auto-update, updater

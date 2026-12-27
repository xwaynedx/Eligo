# AGENTS.md

Working conventions for AI coding agents in this repository. The human-facing contribution guide is [CONTRIBUTING.md](CONTRIBUTING.md).

## Commands

- Build: `swift build`
- Test: `swift test`
- Run the app locally: `./script/build_and_run.sh` (stages and launches a local `Eligo.app`; needs Xcode)

## Conventions

- [CONTEXT.md](CONTEXT.md) is the canonical terminology baseline (Browser Chooser, Open Destination, Private Destination, Domain Rule, Routing Scope, Bypass Destination, Link Source, …). Match it in code, comments, tests, and docs; do not invent synonyms.
- Issues are tracked on [GitHub](https://github.com/xwaynedx/Eligo/issues). There is no in-repo tracker; do not add one.
- Contributions are licensed under the [Sustainable Use License, Version 1.0](LICENSE).

## Website

- Keep the finished website in `site/`. Simplified Chinese is at `site/index.html` and English at `site/en/index.html`. Update both together, including language links, installation steps, and social previews.
- Use relative asset paths under `/Eligo/`. Keep styles, images, and the interactive demo script (`c.js`) on this site. Keep the Content Security Policy in both pages. Do not add inline scripts or styles, analytics, ads, or requests to third-party services on page load.
- Keep editing projects, drafts, and video files out of the repository. Link to a published video with an ordinary link, without an embedded player.
- Follow [the manual website publishing steps](docs/releasing.md#publish-the-website) only when the maintainer requests deployment.

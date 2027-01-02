# Privacy Policy

Effective November 6, 2026. This policy covers mirroir-mcp and the mirroir plugin, published by Jean-Francois Arcand.

mirroir runs on your Mac. The publisher runs no server for it, has no accounts, and receives none of your data; mirroir itself collects no analytics. The mirroir.dev website uses Cloudflare Web Analytics.

## What mirroir reads

When your AI client calls its tools, mirroir takes screenshots of the iPhone Mirroring window and reads the text in them on your Mac. That can include personal data: names, messages, email addresses, or anything else your phone is showing. `read_clipboard` copies text on the phone and reads it from your Mac's clipboard, where Universal Clipboard brings it; the text goes to your AI client like any other tool reply and is never written to a log.

## Where your data goes

- **To your AI client.** Screenshots and screen text go to the MCP client that called the tool. That client's own terms and privacy policy decide what happens next, including what it sends to its AI provider.
- **To an AI provider you set up, only if you set one up.** Some features, such as playing a game from screenshots, can call a provider you configure, such as Anthropic or OpenAI, and send it screenshots and screen text. That provider's terms and privacy policy apply. These features stay off until you configure them.
- **To the people you share the iPhone with, only if you share it.** They see the screen live in their browser until the share ends. See [Sharing](sharing.md).
- **To the npm registry, without your screen data.** At most once a day, and each time you run `mirroir doctor`, mirroir asks `registry.npmjs.org` for its newest version. Like any web request, this reveals your IP address to npm. Turn it off with `updateCheck: false` in the settings.
- **To SSLMate, only with `serve --relay`.** About once an hour, `serve` asks SSLMate's Cert Spotter API which certificates were logged for this Mac's relay hostname, which sends that hostname and your IP address to SSLMate. See [Relay](relay.md#certificate-watch).
- **To the addresses you choose.** If you set `yoloModelURL`, mirroir downloads a model from it. Installing through npm downloads the package from npm and the matching binary from this project's GitHub releases. Neither download sends your screen data.

## What mirroir stores on your Mac

These stay on your Mac until you delete them:

- settings, permissions, the update-check result and any models, in `~/.mirroir-mcp`
- an activity log, one file per day in `~/.mirroir-mcp/activity/`, kept 14 days: each tool call's time, tool, who called it (you, the live viewer, or an app by its id), argument names, outcome and duration. It never holds what was typed, a URL, a point or anything read off the screen. Turn it off with `"activityLog": false` in `settings.json`
- who you share the iPhone with, in `~/.mirroir-mcp/sharing/`: the name you typed, the times, their browser and address as reported, and when they watched. The name and address are deleted within the hour once 14 days have passed since the share ended, or as soon as mirroir runs again
- a debug log, at `~/.mirroir-mcp/debug.log` (and the previous one at `~/.mirroir-mcp/debug.log.1` once it passed 10 MB)
- skills you generate or save, which can contain text read from your screen
- screen recordings you start, in the file the tool reports

mirroir does not sync or upload any of them. To remove them, delete the files and `~/.mirroir-mcp`.

## Your controls

- Only read-only tools are available until you allow more in `permissions.json`. See [Permissions](permissions.md).
- `blockedApps` keeps the apps you name closed, and `askApps` asks you on the Mac before one opens.
- **End** or **Stop all sharing** disconnects the people who watch; `mirroir pause` does not.
- `mirroir pause` stops all input while the session stays connected; `mirroir resume` lets it through again.
- Quitting iPhone Mirroring, unlocking the iPhone, locking the Mac's screen, or quitting your MCP client stops all input and capture; an app you quit is never reopened for the agent.

mirroir is not intended for users under 18.

## Contact

Ask questions or report a concern through [GitHub Issues](https://github.com/jfarcand/mirroir-mcp/issues). Changes to this policy appear in this file's [history](https://github.com/jfarcand/mirroir-mcp/commits/main/docs/privacy.md).

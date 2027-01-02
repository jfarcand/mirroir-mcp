<p align="center">
  <img src="website/public/mirroir-wordmark.svg" alt="mirroir-mcp" width="128" />
</p>

<h1 align="center">mirroir-mcp</h1>

<h3 align="center">Let your agent use your real iPhone.</h3>

<p align="center">
  <a href="https://www.npmjs.com/package/mirroir-mcp"><img src="https://img.shields.io/npm/v/mirroir-mcp" alt="npm version" /></a>
  <a href="https://github.com/jfarcand/mirroir-mcp/actions/workflows/build.yml"><img src="https://github.com/jfarcand/mirroir-mcp/actions/workflows/build.yml/badge.svg" alt="Build" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-blue" alt="License" /></a>
  <a href="https://discord.gg/u8ug9QCSqF"><img src="https://img.shields.io/discord/1481795325953048627?logo=discord&label=Discord" alt="Discord" /></a>
</p>

<p align="center">
  <a href="https://mirroir.dev/?utm_source=github&utm_medium=readme&utm_campaign=header">Website</a> ·
  <a href="#skills">Skills</a> ·
  <a href="docs/onboarding.md">Set up with your agent</a> ·
  <a href="docs/tools.md">Tools</a> ·
  <a href="CHANGELOG.md">Changelog</a>
</p>

Claude, Codex, Cursor or any MCP agent taps, types, swipes and reads your iPhone through macOS iPhone Mirroring, with the apps already signed in on it. Nothing to install on the phone.

**Task:** *"Be my DJ on Spotify. Ask me what I'd like to hear, then build a playlist and play it."*

<p align="center">
  <img src="website/public/spotify-dj-playlist.gif" alt="The Claude app and a real iPhone side by side: the agent asks what to play, builds a five-track Gui Boratto-style playlist in Spotify, then starts it" width="100%" />
</p>

## Skills

More things to ask your agent, each a [skill](https://github.com/jfarcand/mirroir-skills#personal-assistant) walked on a real iPhone. Anything that sends, posts, saves or calls waits for your yes:

- [Be my DJ](https://github.com/jfarcand/mirroir-skills/blob/main/skills/apps/spotify/be-my-dj.md): build a Spotify playlist and play it
- [Read today's schedule](https://github.com/jfarcand/mirroir-skills/blob/main/skills/apps/calendar/check-today.md) or [create an event](https://github.com/jfarcand/mirroir-skills/blob/main/skills/apps/calendar/create-event.md)
- [Add a reminder](https://github.com/jfarcand/mirroir-skills/blob/main/skills/apps/reminders/add-reminder.md) or [list today's](https://github.com/jfarcand/mirroir-skills/blob/main/skills/apps/reminders/list-today.md)
- [Summarize unread mail](https://github.com/jfarcand/mirroir-skills/blob/main/skills/apps/mail/read-unread.md), [reply to an email](https://github.com/jfarcand/mirroir-skills/blob/main/skills/apps/mail/reply.md), [find mail from a sender](https://github.com/jfarcand/mirroir-skills/blob/main/skills/apps/mail/search-sender.md)
- [Summarize unread texts](https://github.com/jfarcand/mirroir-skills/blob/main/skills/apps/messages/read-unread.md) or [reply to one](https://github.com/jfarcand/mirroir-skills/blob/main/skills/apps/messages/reply.md)
- [List missed calls](https://github.com/jfarcand/mirroir-skills/blob/main/skills/apps/phone/missed-calls.md), [write a note](https://github.com/jfarcand/mirroir-skills/blob/main/skills/apps/notes/create-note.md), [travel time to a place](https://github.com/jfarcand/mirroir-skills/blob/main/skills/apps/maps/save-directions.md), [the forecast](https://github.com/jfarcand/mirroir-skills/blob/main/skills/apps/weather/check-forecast.md)
- [Post a story from your latest video](https://github.com/jfarcand/mirroir-skills/blob/main/skills/apps/instagram/story-from-latest-video.md) on Instagram
- [Morning briefing](https://github.com/jfarcand/mirroir-skills/blob/main/skills/workflows/morning-briefing.md): weather, agenda and mail in one message
- [Tell me when someone leaves a place](https://github.com/jfarcand/mirroir-skills/blob/main/skills/workflows/find-my-left-place.md), from Find My

All of them, with games, workflows and testing: [mirroir-skills](https://github.com/jfarcand/mirroir-skills).

## Quick start

You need macOS 15 or later and an iPhone connected through [iPhone Mirroring](https://support.apple.com/en-us/120421). Paste this into your coding agent:

```text
Set up mirroir-mcp so you can drive my iPhone: follow https://github.com/jfarcand/mirroir-mcp/blob/main/docs/onboarding.md step by step, and finish by reading back what my iPhone screen shows.
```

Or install it yourself:

```bash
npx -y mirroir-mcp install    # or: brew tap jfarcand/tap && brew install mirroir-mcp
npx -y mirroir-mcp doctor     # names anything left to fix
```

Other clients (Claude Desktop, OpenClaw, Hermes Agent, VS Code): [Install](docs/install.md). To skip the Terminal, use [the Mac app](#the-mac-app).

## The Mac app

In your menu bar, without the Terminal. mirroir runs on your Mac:

- **Connect in one click:** Claude Code, Claude and Codex, on the same Mac.
- **Choose what they may do:** look at the screen only, or look, tap and type.
- **Pick the iPhone apps they may open:** turn your bank off, or have your Mac [ask you first](docs/permissions.md#ask-me-first).

<p align="center">
  <img src="website/public/app-iphone-apps.png" alt="The mirroir app's list of iPhone apps: Bank and Wallet are off, Messages and Photos ask first, and all other apps are on" width="480" />
</p>

[Download mirroir.dmg](https://github.com/jfarcand/mirroir-mcp/releases/latest/download/mirroir.dmg) (Apple silicon, macOS 15 or later). The first time, macOS says it could not verify the app: click Done, then open System Settings > Privacy & Security and click **Open Anyway** ([step by step](docs/install.md#download-the-app)).

## How it works

```text
your agent ──MCP──▶ mirroir ──iPhone Mirroring──▶ your iPhone
                       │
   explore ──▶ SKILL.md ──▶ compile ──▶ replay, no LLM ──▶ CI: pass · fail · DRIFT
```

What your agent does once stays: an exploration becomes a skill, and a skill compiles to a replay that needs no model. The screen is read by local OCR by default, or by your agent's vision model ([how](docs/screen-intelligence.md)).

## The framework

- **[Tools](docs/tools.md).** 47 MCP tools: tap, type, swipe, read the screen, listen, and `run_steps` for a sequence in one call.
- **[Skills](docs/skills-and-ci.md#skills).** Markdown your agent follows; `generate_skill` writes them by exploring an app.
- **[Compiled replay](docs/compiled-skills.md).** `mirroir test` replays a skill with no AI in the loop.
- **[mirroir-run](docs/mirroir-run.md).** One scenario across iPhone, browser and HTTP, with a `DRIFT` verdict.
- **Notes and sharing.** `save_note` keeps one lesson per app for the next session; [`mirroir-mcp serve`](docs/cli.md#serve) shares the phone with agents on other computers over MCP Streamable HTTP, through SSH or, in [public mode](docs/public-mode.md), over HTTPS with each sign-in approved on the Mac.
- **[Live viewer](docs/cli.md#live-viewer).** The phone for clients that can't connect over MCP, from another computer. mirroir speaks the standard VNC protocol (RFB 3.3 to 3.8), so a VNC client, such as a GitHub Actions job through a tunnel, can see and drive the phone (tested with macOS Screen Sharing). A browser page streams it too, so a browser agent can work from the picture. Input from either becomes the same tool calls as an agent's, under the same permissions, and you can watch any run live.
- **[Sharing](docs/sharing.md).** Let a person you name watch the iPhone in their browser, until the time you choose. They can only watch, you see who is there, and you can end it from the Mac or from any browser you signed in.

<p align="center">
  <img src="website/public/viewer-clients.png" alt="The same iPhone screen, Clock's stopwatch, open at once in macOS Screen Sharing over VNC (left) and in the mirroir viewer page in Chrome (right)" width="320" />
</p>

## More demos

<table align="center">
  <tr>
    <td align="center" width="50%">
      <a href="https://mirroir.dev/?utm_source=github&utm_medium=readme&utm_campaign=demos#demo"><img src="website/public/recipe-grocery-list.gif" alt="The Claude app and a real iPhone side by side: the agent opens a saved Instagram recipe reel, listens to it, then writes an eleven-item grocery list in Reminders" width="300" /></a><br />
      <em>A recipe reel becomes a grocery list.</em>
    </td>
    <td align="center" width="50%">
      <a href="https://mirroir.dev/?utm_source=github&utm_medium=readme&utm_campaign=demos#demo"><img src="website/public/chess-vs-maximum.gif" alt="The console and a real iPhone side by side during a full chess game against the Maximum bot on Chess.com, ending in checkmate" width="300" /></a><br />
      <em>Chess against Chess.com's strongest bot.</em>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <a href="https://mirroir.dev/?utm_source=github&utm_medium=readme&utm_campaign=demos#demo"><img src="website/public/video2-waze-slack.gif" alt="An agent reads the commute time in Waze on a real iPhone, then posts it in a Slack channel" width="300" /></a><br />
      <em>Reads the ETA in Waze, posts it in Slack.</em>
    </td>
    <td align="center" width="50%">
      <a href="https://mirroir.dev/?utm_source=github&utm_medium=readme&utm_campaign=demos#demo"><img src="website/public/video1-expo-login.gif" alt="An agent tests a login screen in Expo Go on a real iPhone" width="300" /></a><br />
      <em>Tests a login screen in Expo Go.</em>
    </td>
  </tr>
</table>
<p align="center"><em>Real iPhones, sped up. Play them one at a time in the <a href="https://mirroir.dev/?utm_source=github&utm_medium=readme&utm_campaign=demos#demo">demo carousel</a>; more on <a href="docs/games.md">games</a> and <a href="docs/tools.md#listening">listening</a>.</em></p>

## Safety

- **Read-only by default.** Only the 15 read-only tools are exposed until you allow more in [`permissions.json`](docs/permissions.md); `blockedApps` refuses to open the apps you list, such as Wallet, or tap their icons.
- **Passwords stay yours.** mirroir never answers the Mac's password or Touch ID prompt, and tells agents never to type a password on the phone.
- **No telemetry.** The only default network call is a daily version check (`updateCheck: false` turns it off).
- **Kill switch.** Quit iPhone Mirroring, lock the Mac, or run `mirroir pause`: no further input reaches the phone.

See [Security](docs/security.md) and [SECURITY.md](SECURITY.md).

## Relay (optional)

mirroir needs no relay. To reach your iPhone from anywhere without opening a port, there is one: [relay.mirroir.dev](https://relay.mirroir.dev/), a free beta. You can sign in now to join the waitlist; it opens by invitation in January 2027. It passes on encrypted traffic it cannot read, and each app waits for your approval on the Mac. [How it works](docs/relay.md) · [About the relay](https://mirroir.dev/relay/)

## Documentation

| | |
|---|---|
| [Install](docs/install.md) | Every install path and per-client setup |
| [Tools](docs/tools.md) | What each tool does, with its parameters |
| [Skills and CI](docs/skills-and-ci.md) | Skills, `generate_skill`, `mirroir test` |
| [Games](docs/games.md) | Playing games, frame by frame |
| [Security](docs/security.md) and [permissions](docs/permissions.md) | What mirroir can do, and how to limit it |
| [Troubleshooting](docs/troubleshooting.md) | Debug mode and common issues |

Everything else: [docs/](docs/).

## Community

Join the [Discord server](https://discord.gg/u8ug9QCSqF) to ask questions and share skills. Pull requests are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md). Report a vulnerability privately: see [SECURITY.md](SECURITY.md).

## License

Apache 2.0 - Copyright 2026 [Async-IO](https://async-io.live).

---

> **Why "mirroir"?** — It's the old French spelling of *miroir* (mirror). A nod to the author's roots, not a typo.

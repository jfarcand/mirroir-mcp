<p align="center">
  <img src="website/public/mirroir-wordmark.svg" alt="mirroir-mcp" width="128" />
</p>

# mirroir-mcp

[![npm version](https://img.shields.io/npm/v/mirroir-mcp)](https://www.npmjs.com/package/mirroir-mcp)
[![Build](https://github.com/jfarcand/mirroir-mcp/actions/workflows/build.yml/badge.svg)](https://github.com/jfarcand/mirroir-mcp/actions/workflows/build.yml)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue)](LICENSE)
[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-black?logo=apple)](https://support.apple.com/en-us/120421)
[![Rust 1.99+](https://img.shields.io/badge/Rust-1.99%2B-orange?logo=rust)](runner/README.md)
[![Discord](https://img.shields.io/discord/1481795325953048627?logo=discord&label=Discord)](https://discord.gg/u8ug9QCSqF)
[![jfarcand/mirroir-mcp MCP server](https://glama.ai/mcp/servers/jfarcand/mirroir-mcp/badges/score.svg)](https://glama.ai/mcp/servers/jfarcand/mirroir-mcp)

### Let your agent use your real iPhone: errands across your apps, automations, even games.

**Your phone. Your apps. Your agent.** mirroir drives the iPhone in your pocket, and turns what your agent does once into skills and tests you keep.

<p align="center">
  <a href="https://mirroir.dev/?utm_source=github&utm_medium=readme&utm_campaign=header">Website</a> ·
  <a href="https://mirroir.dev/?utm_source=github&utm_medium=readme&utm_campaign=header#demo">Demos</a> ·
  <a href="docs/onboarding.md">Set up with your agent</a> ·
  <a href="docs/tools.md">Tools</a> ·
  <a href="CHANGELOG.md">Changelog</a> ·
  <a href="https://discord.gg/u8ug9QCSqF">Discord</a>
</p>

<p align="center">
  <img src="website/public/spotify-dj-playlist.gif" alt="The Claude app and a real iPhone side by side: the agent asks what to play, builds a five-track Gui Boratto-style playlist in Spotify, then starts it" width="560" />
</p>
<p align="center"><em>"Be my DJ": the agent asks for a vibe, builds a Gui Boratto-style playlist in Spotify and starts it. A real iPhone, sped up.</em></p>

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

mirroir-mcp drives your iPhone through macOS iPhone Mirroring, with the apps already signed in on it and nothing installed on the phone. It works with Claude, Codex, Cursor and other AI apps that support MCP, through [45 tools](docs/tools.md).

## Quick start

You need macOS 15 or later and an iPhone connected through [iPhone Mirroring](https://support.apple.com/en-us/120421). Paste this into your coding agent (Claude Code, Codex, Cursor, OpenClaw, …):

```text
Set up mirroir-mcp so you can drive my iPhone: follow https://github.com/jfarcand/mirroir-mcp/blob/main/docs/onboarding.md step by step, and finish by reading back what my iPhone screen shows.
```

Or install it yourself:

```bash
npx -y mirroir-mcp install    # or: brew tap jfarcand/tap && brew install mirroir-mcp
npx -y mirroir-mcp doctor     # names anything left to fix
```

OpenClaw, Hermes Agent, Claude Desktop, Cursor, VS Code and the other clients: [Install](docs/install.md).

## How it works

```text
your agent ──MCP──▶ mirroir ──iPhone Mirroring──▶ your iPhone
                       │
   explore ──▶ SKILL.md ──▶ compile ──▶ replay, no LLM ──▶ CI: pass · fail · DRIFT
```

Your agent drives the phone through mirroir's tools. What it learns stays: an exploration becomes a skill, a skill compiles to a replay that needs no model, and the replay runs in CI on a Mac with the phone connected.

## How it reads the screen

`describe_screen` is the agent's eyes, and it has two modes. One setting, `screenDescriberMode` in [`settings.json`](docs/configuration.md), picks between them.

| | Local OCR (default) | AI vision |
|---|---|---|
| What it reads | Text, with exact tap points ([Apple Vision OCR](docs/screen-intelligence.md#apple-vision-ocr-default)); icons by pixel clustering, or an on-device [YOLO model](docs/yolo-models.md) you install | Text and icons by name ("Wi-Fi", "Spotify"), including faint labels and on/off states OCR can miss |
| Where it runs | On your Mac, free | Through your agent ([`embacle`](docs/screen-intelligence.md#ai-vision-mode-embacle) by default), about 25k tokens and a few seconds per read |
| Tap points | Exact | Approximate, so check before tapping near the bottom of the screen |
| Setting | `"screenDescriberMode": "ocr"` | `"screenDescriberMode": "vision"` |

Start with OCR. Switch to vision when the screen is mostly icons, or its text is too faint for OCR.

## The framework

- **[Tools](docs/tools.md).** 45 MCP tools: tap, type, swipe, read the screen, listen, launch, and [`run_steps`](docs/tools.md#tool-list) to repeat a sequence in one call.
- **[Skills](docs/skills-and-ci.md#skills).** `generate_skill` explores an app and writes SKILL.md files your agent follows.
- **[Compiled replay](docs/compiled-skills.md).** `mirroir test` replays a compiled skill from the CLI with no AI in the loop: deterministic, no tokens.
- **[App knowledge](docs/APP.md.spec.md).** APP.md files and [screen recipes](docs/components.md#screen-patterns-recipes) describe an app's screens once, for every agent.
- **[mirroir-run](docs/mirroir-run.md).** One YAML scenario drives the iPhone, a browser, HTTP and subprocesses, with a third verdict beside pass and fail: `DRIFT` (exit 65), when the output moved past its baseline.
- **Notes and sharing.** `save_note` keeps one lesson per app for the next session; [`mirroir-mcp serve`](docs/cli.md#serve) shares the phone with agents on other computers over MCP Streamable HTTP.
- **[Live viewer](docs/cli.md#live-viewer).** The phone for clients that can't connect over MCP, from another computer. mirroir speaks the standard VNC protocol (RFB 3.3 to 3.8), so a VNC client, such as a GitHub Actions job through a tunnel, can see and drive the phone (tested with macOS Screen Sharing). A browser page streams it too, so a browser agent such as Claude in Chrome can work from the picture. Input from either becomes the same tool calls as an agent's, under the same permissions, and you can watch any run live.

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

## Why mirroir

- **Nothing to install on the phone.** The iPhone stays stock: no signing, no provisioning profile, no on-device agent.
- **Your Mac stays yours.** Through macOS 27.2, taps, typing and scrolls reach the mirror without bringing it to the front, so you can keep working. Opening an app, Home, the App Switcher, Spotlight and drags do bring it forward, and on later macOS every action does.
- **It hears the phone, too.** [`listen`](docs/tools.md#listening) turns what the phone plays, a reel's narration or a voice message, into text. macOS transcribes it on the Mac: the audio never leaves it. Needs macOS 26.

## Safety

- **Read-only by default.** Only the 14 read-only tools are exposed until you allow more in [`permissions.json`](docs/permissions.md); `blockedApps` refuses to open the apps you list, such as Wallet, or tap their icons.
- **Passwords stay yours.** mirroir never answers the Mac's password or Touch ID prompt, and tells agents never to type a password on the phone.
- **No telemetry.** The only default network call is a daily version check (`updateCheck: false` turns it off).
- **Kill switch.** Quit iPhone Mirroring, lock the Mac, or run `mirroir pause`: no further input reaches the phone.

See [Security](docs/security.md) and [SECURITY.md](SECURITY.md).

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

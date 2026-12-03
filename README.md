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
  <a href="https://mirroir.dev/?utm_source=github&utm_medium=readme&utm_campaign=header#skills">Skills</a> ·
  <a href="docs/onboarding.md">Set up with your agent</a> ·
  <a href="docs/tools.md">Tools</a> ·
  <a href="CHANGELOG.md">Changelog</a>
</p>

Claude, Codex, Cursor or any MCP agent taps, types, swipes and reads your iPhone through macOS iPhone Mirroring, with the apps already signed in on it. Nothing to install on the phone.

**Task:** *"Be my DJ on Spotify. Ask me what I'd like to hear, then build a playlist and play it."*

<p align="center">
  <img src="website/public/spotify-dj-playlist.gif" alt="The Claude app and a real iPhone side by side: the agent asks what to play, builds a five-track Gui Boratto-style playlist in Spotify, then starts it" width="100%" />
</p>

**More to ask:** read your schedule, reply to an email, catch up on WhatsApp, find food deals, see what your Strava friends did yesterday. [Browse the 52 skills](https://mirroir.dev/?utm_source=github&utm_medium=readme&utm_campaign=skills#skills). Anything that sends, posts, saves or calls waits for your yes.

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

Other clients (Claude Desktop, OpenClaw, Hermes Agent, VS Code): [Install](docs/install.md).

## How it works

```text
your agent ──MCP──▶ mirroir ──iPhone Mirroring──▶ your iPhone
                       │
   explore ──▶ SKILL.md ──▶ compile ──▶ replay, no LLM ──▶ CI: pass · fail · DRIFT
```

What your agent does once stays: an exploration becomes a skill, and a skill compiles to a replay that needs no model. The screen is read by local OCR by default, or by your agent's vision model ([how](docs/screen-intelligence.md)).

## The framework

- **[Tools](docs/tools.md).** 45 MCP tools: tap, type, swipe, read the screen, listen, and `run_steps` for a sequence in one call.
- **[Skills](docs/skills-and-ci.md#skills).** Markdown your agent follows; `generate_skill` writes them by exploring an app.
- **[Compiled replay](docs/compiled-skills.md).** `mirroir test` replays a skill with no AI in the loop.
- **[mirroir-run](docs/mirroir-run.md).** One scenario across iPhone, browser and HTTP, with a `DRIFT` verdict.
- **[Sharing and viewer](docs/cli.md#serve).** Drive the phone from another computer over MCP, VNC or a browser page.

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

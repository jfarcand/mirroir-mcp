# Install

Every way to install mirroir-mcp, the per-client setup, and how to update or remove it. An agent setting it up should follow [Onboarding](onboarding.md).

## Requirements

- macOS 15+ (the npx and `.mcpb` installs are Apple Silicon only; Homebrew and the curl script build from source)
- iPhone connected via [iPhone Mirroring](https://support.apple.com/en-us/120421)

## Install

The fastest path: paste this into your coding agent (Claude Code, Codex, Cursor, OpenClaw, …) and let it do the setup.

```text
Set up mirroir-mcp so you can drive my iPhone: follow https://github.com/jfarcand/mirroir-mcp/blob/main/docs/onboarding.md step by step, and finish by reading back what my iPhone screen shows.
```

Or install it yourself:

```bash
/bin/bash -c "$(curl -fsSL https://mirroir.dev/get-mirroir.sh)"
```

or via [npx](https://www.npmjs.com/package/mirroir-mcp):

```bash
npx -y mirroir-mcp install
```

or via [Homebrew](https://tap.mirroir.dev):

```bash
brew tap jfarcand/tap && brew install mirroir-mcp
```

or as a [Claude Code plugin](https://docs.claude.com/en/docs/claude-code/plugins):

```
/plugin marketplace add jfarcand/mirroir-mcp
/plugin install mirroir@mirroir
/plugin install skills@mirroir   # optional: the community skill library
```

or from [OpenClaw](https://docs.openclaw.ai), with the skill from [ClawHub](https://clawhub.ai/jfarcand/mirroir):

```bash
openclaw skills install @jfarcand/mirroir
brew tap jfarcand/tap && brew install mirroir-mcp
openclaw mcp add mirroir --command mirroir-mcp
```

or, with an approval prompt before every call that can change the phone, as an OpenClaw plugin from a checkout of this repository (OpenClaw 2026.10.9 or later):

```bash
openclaw plugins install --link --force --accept-capabilities ./plugins/openclaw
```

`--force` confirms the local source and `--accept-capabilities` gives the capability consent OpenClaw asks for; a non-interactive install cancels without them. Restart the Gateway afterwards.

The package is [plugins/openclaw](../plugins/openclaw/README.md): the server, the operating manual as a skill, and a `before_tool_call` gate. Read-only tools run unasked, every other mirroir call asks the owner first, and a sender OpenClaw knows is not the owner is refused. Its gate is tested in CI with `node --test`. On OpenClaw 2026.11.8, a Gateway started the server and gave its tools to an agent turn through Tool Search: a read-only call ran unasked, a call that can change the phone waited for the owner in the Control UI and ran after **Allow once**, and with no approval surface connected it was refused.

or from [Hermes Agent](https://github.com/NousResearch/hermes-agent) (tested with 0.23.0), as a plugin that brings the server, the operating manual as a skill, and an approval prompt before every call that can change the phone:

```bash
hermes plugins install jfarcand/mirroir-mcp/plugins/hermes --enable
```

The package is [plugins/hermes](../plugins/hermes/README.md). It is checked in CI against the rules Hermes's loader states, and Hermes 0.23.0 has installed it, started the server and listed its tools: the read-only ones run unasked, every other one asks first. Hermes needs its MCP support (the `mcp` extra) to start the server.

or as an MCP Bundle for Claude Desktop and other MCPB hosts: download `mirroir-mcp.mcpb` from the [latest release](https://github.com/jfarcand/mirroir-mcp/releases/latest) (v0.43.0 and later) and double-click it. The bundle carries the native Apple Silicon binary inside a small app, `mirroir-mcp.app`, so it needs no Node.js. Claude starts the server as its own process, not as part of Claude, so macOS asks for the permissions for **mirroir-mcp** (the robot icon), not for Claude: turn on "mirroir-mcp" in both panes, then quit and reopen Claude. The bundle is signed ad hoc, so macOS may ask again after the extension updates. To build one from a release build: `mcpb/build-mcpb.sh .build/release/mirroir-mcp mirroir-mcp.mcpb` (the binary packages itself with `mirroir-mcp bundle-app`).

### Download the app

mirroir is also a menu bar app, for Apple silicon Macs. It connects Claude Code, Claude and Codex on your Mac to the iPhone. mirroir runs on your Mac.

1. Download [mirroir.dmg](https://github.com/jfarcand/mirroir-mcp/releases/latest/download/mirroir.dmg) and open it.
2. Drag mirroir to Applications.
3. Open mirroir from Applications. macOS says it could not verify the app, because we have no Apple Developer account. Click **Done**, not Move to Trash: that window has no way to open it.
4. Open System Settings > Privacy & Security, scroll down to Security and click **Open Anyway**. The button stays for about an hour after you try to open the app. Enter your Mac password. You do this once ([Apple's guide](https://support.apple.com/guide/mac-help/mh40616/mac)).
5. The "Set up mirroir" window opens. Turn on the two macOS permissions it names, choose what the apps on your Mac may do, then click **Connect** beside each app that may use the iPhone. For another app, **Copy** gives the settings it takes.

**Connect** adds one entry, named `mirroir`, to that app's own settings; for Claude Desktop, the settings file as it was is kept beside it as `claude_desktop_config.json.before-mirroir`. An app that already has mirroir settings is left alone. To connect one later, choose **Connect an app on this Mac…** in the menu.

The choice is **Look at the screen only** or **Look, tap and type**; **Later** keeps them to looking. It writes [`permissions.json`](permissions.md). If you already have rules of your own in that file, mirroir does not ask and changes nothing there. An app that was open when you changed it sees the new tools once you restart it.

To be asked before an iPhone app opens, or to keep it closed, add it under **Permissions…** > **iPhone apps** in the menu ([more](permissions.md#ask-me-first)).

Then mirroir stays in the menu bar. When the bar is full, macOS hides its icon behind **»**: click that, or open mirroir again to show its menu.

When a newer release is out, the mirroir icon carries a small arrow, and **Update to** and its version are at the top of the menu. mirroir looks once a day; **Check for updates** looks now. One click downloads it, checks that we signed it, replaces the app and its background agent, and opens mirroir again. If any check fails, mirroir stays as it is and says why. To stop looking for releases, set [`updateCheck`](configuration.md) to `false`.

To remove it, turn off **Open at login** in the mirroir menu, choose **Quit mirroir**, and delete the app from Applications. The background agent it installed is separate and keeps running. Stop it with `launchctl bootout gui/$(id -u)/dev.mirroir.serve` and delete `~/Library/LaunchAgents/dev.mirroir.serve.plist` (all its files are under [Uninstall](#uninstall)).

The app can also turn on the [relay](relay.md), an optional service for using the iPhone from anywhere. It is off until you turn it on, and needs an invitation. An app that connects that way may only look at the iPhone at first; choose what else it may do when it asks, or later under **Permissions…** ([more](permissions.md#what-each-connected-app-may-do)). `permissions.json` is the most it can do.

To build the image from a release build: `bash scripts/build-dmg.sh .build/release/mirroir-mcp mirroir.dmg` (the binary packages itself with `mirroir-mcp bundle-app --menu-bar`).

### Permissions

The first time you take a screenshot, macOS will prompt for **Screen Recording** and **Accessibility** permissions. Grant both. `mirroir doctor` names the app that needs each grant (the process macOS holds responsible for the server: your terminal or editor, or mirroir-mcp itself when Claude starts it) and links the System Settings pane to open. Apple renamed the Accessibility pane: it is "Device Control and Data Access" on macOS 27.0 to 27.2, and "System & App Protection Override" from 27.3, where you add the app with the + button ([Apple's guide](https://support.apple.com/en-us/149699)).

Every MCP client receives a short operating manual in the server instructions. For the full version as a skill (Claude Code, Codex and OpenClaw), run `npx -y mirroir-mcp skill --install`; `npx -y mirroir-mcp install` does it when it configures either client.

<details>
<summary>Per-client setup</summary>

#### Claude Code

```bash
claude mcp add --transport stdio mirroir -- npx -y mirroir-mcp
```

#### GitHub Copilot (VS Code)

Install from the MCP server gallery: search `@mcp mirroir` in the Extensions view, or add to `.vscode/mcp.json`:

```json
{
  "servers": {
    "mirroir": {
      "type": "stdio",
      "command": "npx",
      "args": ["-y", "mirroir-mcp"]
    }
  }
}
```

#### Cursor

Add to `.cursor/mcp.json` in your project root:

```json
{
  "mcpServers": {
    "mirroir": {
      "command": "npx",
      "args": ["-y", "mirroir-mcp"]
    }
  }
}
```

#### OpenAI Codex

```bash
codex mcp add mirroir -- npx -y mirroir-mcp
```

Or add to `~/.codex/config.toml`:

```toml
[mcp_servers.mirroir]
command = "npx"
args = ["-y", "mirroir-mcp"]
```

#### Goose

Add to `~/.config/goose/config.yaml`:

```yaml
extensions:
  mirroir:
    name: mirroir
    cmd: npx
    args: [-y, mirroir-mcp]
    enabled: true
    type: stdio
    timeout: 300
```

#### Cline

Open **MCP Servers → Configure → Configure MCP Servers** and add to `cline_mcp_settings.json`:

```json
{
  "mcpServers": {
    "mirroir": {
      "command": "npx",
      "args": ["-y", "mirroir-mcp"],
      "disabled": false
    }
  }
}
```

</details>

<details>
<summary>Install from source</summary>

```bash
git clone https://github.com/jfarcand/mirroir-mcp.git
cd mirroir-mcp
./mirroir.sh
```

Use the full path to the binary in your `.mcp.json`: `<repo>/.build/release/mirroir-mcp`.

</details>

## Updating

`mirroir-mcp update` reads how this copy was installed and upgrades it (`--dry-run` prints the command without running it). `status`, `check_health` and `mirroir doctor` say when a newer release is out; `status` and `check_health` ask the npm registry at most once a day, doctor asks each time it runs, and `updateCheck: false` turns all of it off. By hand:

```bash
# curl installer
/bin/bash -c "$(curl -fsSL https://mirroir.dev/get-mirroir.sh)"

# npx: npx keeps the copy it cached, so point your MCP config at mirroir-mcp@latest
npx -y mirroir-mcp@latest install

# Homebrew
brew upgrade mirroir-mcp

# From source
git pull && ./mirroir.sh
```

## Uninstall

```bash
# Homebrew
brew uninstall mirroir-mcp

# From source
./uninstall-mirroir.sh
```

If you installed the [`serve` agent](cli.md#serve), or the menu bar app did, stop and remove it as well; `uninstall-mirroir.sh` does this for you, `brew uninstall` and deleting the app do not:

```bash
launchctl bootout gui/$(id -u)/dev.mirroir.serve
rm ~/Library/LaunchAgents/dev.mirroir.serve.plist ~/.mirroir-mcp/serve-token
rm -f ~/Library/LaunchAgents/dev.mirroir.app.login.plist   # the menu bar app's Open at login
rm -r ~/.mirroir-mcp/oauth    # only after public mode
```

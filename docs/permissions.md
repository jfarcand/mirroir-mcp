# Permissions

The server is **fail-closed by default**. Without a config file, only read-only tools are exposed to the MCP client:

| Always allowed | Requires permission |
|---------------|-------------------|
| `screenshot`, `describe_screen`, `start_recording`, `stop_recording`, `get_orientation`, `status`, `check_health`, `list_targets`, `list_skills`, `get_skill`, `calibrate_component`, `classify_screen`, `get_notes`, `listen`, `notifications` | `tap`, `swipe`, `drag`, `type_text`, `press_key`, `long_press`, `double_tap`, `touch`, `pinch`, `rotate`, `hold_keys`, `shake`, `launch_app`, `open_url`, `press_home`, `press_app_switcher`, `press_back`, `spotlight`, `scroll_to`, `scroll_to_top`, `read_clipboard`, `reset_app`, `restart_mirroring`, `measure`, `set_network`, `switch_target`, `record_step`, `save_compiled`, `generate_skill`, `run_steps`, `save_note`, `open_notification` |

Mutating tools are hidden from `tools/list` entirely — the MCP client never sees them unless you allow them.

A call that does another tool's work is checked as that tool: `describe_screen` or `calibrate_component` with `scroll` needs `swipe` as well as its own permission (a read you put in `deny` stays denied when it scrolls), and Cmd+1, Cmd+2, Cmd+3 or Cmd+4, sent by `press_key`, `hold_keys` or a `run_steps` step, needs `press_home`, `press_app_switcher`, `spotlight` or `set_network`. Sent alone, the shortcut needs only that; with another modifier, another held key or a drag, the call also needs `press_key` or `hold_keys`.

## Config File

Create `~/.mirroir-mcp/permissions.json`, or `<cwd>/.mirroir-mcp/permissions.json` for one project. The two are not merged: a project's file replaces the other for a server started in its folder.

```json
{
  "allow": ["tap", "swipe", "type_text", "press_key", "launch_app"],
  "deny": [],
  "blockedApps": [],
  "askApps": []
}
```

- **`allow`** — whitelist of mutating tools to expose (case-insensitive). Use `["*"]` to allow all.
- **`deny`** — blocklist that overrides allow. A tool in both lists is denied. It also switches off a read-only tool, such as `start_recording`, which is otherwise always available.
- **`blockedApps`** — app names, as the iPhone labels them, that mirroir refuses to open (case-insensitive): `launch_app`, `reset_app` (it opens the app to find its card), `open_url` (Safari; and while `blockedApps` is set, only http and https URLs, since a deep link opens an app that cannot be checked by name), `set_network` (Settings, when it goes through Settings rather than Control Center), `generate_skill(action:"explore")`, a `measure` action that launches it, a `tap`, `double_tap`, `long_press`, `run_steps` or `measure` tap on that app's labelled icon on the Home Screen or in Spotlight, a Return (`press_key`, `hold_keys`, or a newline in `type_text` or a `run_steps` step) while Spotlight's top result is that app, and `open_notification` on a banner of that app (a banner that names no app is not pressed while `blockedApps` or driving mode is set). Icons with no name under them are not checked: the Dock, folders, the App Library and App Switcher cards. List an app under the name the phone shows: on a French iPhone, Wallet is "Portefeuille", so `["Wallet", "Portefeuille"]` blocks it under both. A Return in Spotlight is checked under the typed name and the shown one, so typing "Wallet" is refused there with either name listed. A change applies to the next action, without a restart.
- **`askApps`** — app names, as in `blockedApps`, that open only once you say so on this Mac: see [Ask me first](#ask-me-first). `blockedApps` wins for an app in both.
- **`skipElements`** — texts that are never tapped, such as "Delete Account": a case-insensitive part of the text, or a regular expression between slashes (`"/^delete/"`). It applies to `generate_skill` exploration and to live taps: `tap`, `double_tap`, `long_press`, the start of a `touch`, and the taps of `run_steps` and `measure`. A short entry also matches inside longer words, so prefer whole phrases. A live tap is matched by the text it lands on, so each one reads the screen first while the list is not empty, and a screen that cannot be read is refused. The refusal names the entry and the file it is in. A control with no text, such as a bare trash icon, is not recognized. Drags, key presses and taps made by hand in the live viewer are not checked, and a phone on another Mac follows that Mac's list.
- **`driving`** — driving mode, for a phone on CarPlay: `{ "on": true, "allowedApps": [...] }`. The Mac cannot see CarPlay, so you switch it on yourself, and it is read on every call, so no restart is needed. While it is on, only the apps in `allowedApps` open (by name or by tapping their icon, as for `blockedApps`; no list means no app opens; a tap in the Home Screen's Dock is refused, since its icons carry no name, and `open_url` opens only http and https URLs), and every input first reads the phone's screen and is refused when it shows turn-by-turn navigation or cannot be read. `press_home` and `launch_app` still leave a navigation screen: CarPlay goes on guiding while the phone shows another app. `generate_skill` does not run. `--dangerously-skip-permissions` does not turn it off.
- **`perApp`** — per-app tool allow/deny layered on top of the global `allow`/`deny`. Keys are app names (case-insensitive); values are `{ "allow": […], "deny": […] }`. Per-app `deny` overrides global `allow`; per-app `allow` opens tools the global rules would close. Evaluated during `generate_skill` exploration — if an app's `deny` list blocks tools the explorer needs (`tap`, `swipe`, `type_text`, `press_key`), exploration refuses to start.

### When an edit applies

`blockedApps`, `askApps`, `skipElements` and `driving` are read on every call: an edit applies to the next action. `allow`, `deny` and `perApp` are read when the server starts: restart it after changing them.

When an edit leaves the file unreadable (a missing comma, for example), those four keep the values read before it. If the server started on an unreadable file, it opens no app until the file reads, even with `--dangerously-skip-permissions`; `skipElements` is not applied then. Every input reply says so, and `mirroir-mcp doctor` names the mistake.

## Ask me first

An app of `askApps` stays closed to every route `blockedApps` closes. When an app on this Mac calls `launch_app` for it, or runs a `launch` step of `run_steps`, a window asks you, for 60 seconds:

- **Allow once:** this call only.
- **Allow for now:** until that app's session ends.
- **Refuse,** closing the window, or no answer: it does not open. After a refusal, the same session is refused that app for 5 minutes without a new question. After two questions in a row with no answer, no question is shown for that session for 5 minutes, and the apps it was not allowed stay closed.

Nothing is sent to the iPhone meanwhile, and other apps wait for the answer when they share the background agent. The menu bar app shows the window; without it, macOS shows a dialog with the same choices. Only an app on this Mac can cause the question. One that connects through [public mode](public-mode.md) or the [relay](relay.md) is refused.

In the menu bar app, **Permissions… > iPhone apps** sets each app to **On**, **Ask me** or **Off**. It writes `askApps` and `blockedApps` in `~/.mirroir-mcp/permissions.json` and keeps your other keys. A project's own `permissions.json` replaces that file for a server started in its folder.

This guards against an agent that opens an app without thinking of you, not against one that wants around it: an agent with a shell on your Mac can edit the file or drive the Mac itself.

## What each connected app may do

`permissions.json` is for this Mac as a whole. An app you approve over [public mode](public-mode.md) or the [relay](relay.md) also has access of its own, which only narrows it, `--dangerously-skip-permissions` included. A new app may **look only**. Apps approved before mirroir had these rules keep everything.

<p align="center">
  <img src="../website/public/app-permissions.png" alt="The Permissions window: Marie's Claude, which signs in from claude.ai, may tap and type, and may open Notes only" width="480" />
</p>

- **Everything:** all that `permissions.json` allows, other targets of this Mac included.
- **Look only:** it sees the screen and reads its text, and nothing more. For the live viewer: it watches.
- **Choose**, in the menu bar app under **Permissions…**: tap and type, install apps, read copied text, read notifications, change settings (the Settings app and `set_network`), and the iPhone apps it may open: a switch for each app you list, and one for all others. Picked from the list of apps macOS knows on the iPhone, an app follows its switch under its name in every language; one macOS does not know follows it only under the name you type, so type it as the iPhone shows it.

From a terminal, `mirroir-mcp auth access <grant-id> everything|look-only`. A change applies to the app's next action, without a restart: it stops a long call such as `generate_skill` too, and so does removing the app.

A refused tool stays in `tools/list` and answers who can allow it, so nothing has to reconnect after a change. Recording, listening, reading and saving notes, `switch_target`, `generate_skill` and saving a skill need Everything.

While some iPhone app is closed to it (the App Store is until "Install apps" is on, and Settings until "Change settings" is), a connected app opens others with `launch_app` or by tapping their named icon. The Dock, moving the Home Screen, Spotlight, the App Switcher and drags from the top or bottom edge are refused, and so is any tap when the screen cannot be read. With Command it may press only the keys that edit text or move in it, and Cmd+1. `open_url` opens only web links whose site can be read. Cmd+V needs "Read copied text"; `type_text` does not. List each app under the name shown below its icon.

What this does not stop: it sees whatever is on the screen and can use the app that is open, and a link or a button inside an app can open another: a Settings link, a store link typed in Safari's address bar, or Paste in a text field's own menu. The Home Screen is known by its search button or its grid of icons, and after `press_home` it is taken for granted; a page with only a few icons and its search button off, reached another way, can be taken for an app. There is no switch for buying or for sending messages, since no screen read recognizes those reliably. mirroir's own machine clients (`auth client add`) have everything.

## Examples

Allow all mutating tools:

```json
{
  "allow": ["*"]
}
```

Allow tapping and typing, block banking apps:

```json
{
  "allow": ["tap", "swipe", "type_text", "press_key", "describe_screen"],
  "deny": ["shake"],
  "blockedApps": ["Wallet", "PayPal", "Venmo"]
}
```

Allow everything, and ask before the App Store or Mail opens:

```json
{
  "allow": ["*"],
  "askApps": ["App Store", "Mail"]
}
```

Block Instagram from being launched:

```json
{
  "allow": ["*"],
  "blockedApps": ["Instagram"]
}
```

Driving with the phone on CarPlay, music only:

```json
{
  "allow": ["*"],
  "driving": { "on": true, "allowedApps": ["Spotify"] }
}
```

Allow everything, but disable typing and URL-opening while exploring a banking app:

```json
{
  "allow": ["*"],
  "perApp": {
    "Banking": { "deny": ["type_text", "open_url"] }
  }
}
```

## CLI Flags

For development and testing, bypass the permission system entirely:

```bash
npx -y mirroir-mcp --dangerously-skip-permissions
npx -y mirroir-mcp --yolo   # alias
```

Both flags expose all tools regardless of config. Do not use in production.

[`mirroir-mcp serve`](cli.md#serve) refuses both flags: over HTTP, a tool is opened only by listing it in `~/.mirroir-mcp/permissions.json`.

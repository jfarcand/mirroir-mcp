# Permissions

The server is **fail-closed by default**. Without a config file, only read-only tools are exposed to the MCP client:

| Always allowed | Requires permission |
|---------------|-------------------|
| `screenshot`, `describe_screen`, `start_recording`, `stop_recording`, `get_orientation`, `status`, `check_health`, `list_targets`, `list_skills`, `get_skill`, `calibrate_component`, `classify_screen`, `get_notes`, `listen`, `notifications` | `tap`, `swipe`, `drag`, `type_text`, `press_key`, `long_press`, `double_tap`, `touch`, `pinch`, `rotate`, `hold_keys`, `shake`, `launch_app`, `open_url`, `press_home`, `press_app_switcher`, `press_back`, `spotlight`, `scroll_to`, `scroll_to_top`, `read_clipboard`, `reset_app`, `restart_mirroring`, `measure`, `set_network`, `switch_target`, `record_step`, `save_compiled`, `generate_skill`, `run_steps`, `save_note`, `open_notification` |

Mutating tools are hidden from `tools/list` entirely — the MCP client never sees them unless you allow them.

A call that does another tool's work is checked as that tool: `describe_screen` or `calibrate_component` with `scroll` needs `swipe` as well as its own permission (a read you put in `deny` stays denied when it scrolls), and Cmd+1, Cmd+2 or Cmd+3, sent by `press_key`, `hold_keys` or a `run_steps` step, needs `press_home`, `press_app_switcher` or `spotlight`. Sent alone, the shortcut needs only that; with another modifier, another held key or a drag, the call also needs `press_key` or `hold_keys`.

## Config File

Create `~/.mirroir-mcp/permissions.json` (or `<cwd>/.mirroir-mcp/permissions.json` for project-local overrides):

```json
{
  "allow": ["tap", "swipe", "type_text", "press_key", "launch_app"],
  "deny": [],
  "blockedApps": []
}
```

- **`allow`** — whitelist of mutating tools to expose (case-insensitive). Use `["*"]` to allow all.
- **`deny`** — blocklist that overrides allow. A tool in both lists is denied. It also switches off a read-only tool, such as `start_recording`, which is otherwise always available.
- **`blockedApps`** — app names, as the iPhone labels them, that mirroir refuses to open (case-insensitive): `launch_app`, `reset_app` (it opens the app to find its card), `open_url` (Safari; and while `blockedApps` is set, only http and https URLs, since a deep link opens an app that cannot be checked by name), `set_network` (Settings, when it goes through Settings rather than Control Center), `generate_skill(action:"explore")`, a `measure` action that launches it, a `tap`, `double_tap`, `long_press`, `run_steps` or `measure` tap on that app's labelled icon on the Home Screen or in Spotlight, a Return (`press_key`, `hold_keys`, or a newline in `type_text` or a `run_steps` step) while Spotlight's top result is that app, and `open_notification` on a banner of that app (a banner that names no app is not pressed while `blockedApps` or driving mode is set). Icons with no name under them are not checked: the Dock, folders, the App Library and App Switcher cards. List an app under the name the phone shows: on a French iPhone, Wallet is "Portefeuille", so `["Wallet", "Portefeuille"]` blocks it under both. A Return in Spotlight is checked under the typed name and the shown one, so typing "Wallet" is refused there with either name listed. The file is read when the server starts: restart it after a change.
- **`skipElements`** — element text patterns the explorer should never tap (case-insensitive containment match). Useful for preventing the explorer from tapping destructive elements like "Delete Account".
- **`driving`** — driving mode, for a phone on CarPlay: `{ "on": true, "allowedApps": [...] }`. The Mac cannot see CarPlay, so you switch it on yourself, and it is read on every call, so no restart is needed. While it is on, only the apps in `allowedApps` open (by name or by tapping their icon, as for `blockedApps`; no list means no app opens; a tap in the Home Screen's Dock is refused, since its icons carry no name, and `open_url` opens only http and https URLs), and every input first reads the phone's screen and is refused when it shows turn-by-turn navigation or cannot be read. `press_home` and `launch_app` still leave a navigation screen: CarPlay goes on guiding while the phone shows another app. `generate_skill` does not run. `--dangerously-skip-permissions` does not turn it off.
- **`perApp`** — per-app tool allow/deny layered on top of the global `allow`/`deny`. Keys are app names (case-insensitive); values are `{ "allow": […], "deny": […] }`. Per-app `deny` overrides global `allow`; per-app `allow` opens tools the global rules would close. Evaluated during `generate_skill` exploration — if an app's `deny` list blocks tools the explorer needs (`tap`, `swipe`, `type_text`, `press_key`), exploration refuses to start.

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

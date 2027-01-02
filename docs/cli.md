# CLI tools

The recorder, doctor and keyboard configuration commands, and the HTTP server for an agent on another machine.

### Conventions

`mirroir-mcp` with no command is the MCP server. `mirroir-mcp --help` lists the commands, and `mirroir-mcp --version` prints the version. Every install (npm, Homebrew, the install script) also adds `mirroir`, the same program under a shorter name, so `mirroir doctor` and `mirroir-mcp doctor` are one command. Every command behaves the same way:

- `--help` or `-h`, anywhere on the line, prints that command's usage and exits 0 without running anything.
- An option the command does not define is refused by name with exit code **2**, and nothing runs. Options are never abbreviated: `--dry-ru` is refused, not read as `--dry-run`.
- Exit code **1** means the command ran and failed. Exit code **0** means it succeeded.
- Output is plain text unless it goes to a terminal. `--no-color` and a non-empty `NO_COLOR` turn colors off in a terminal as well. `mirroir-run` follows the same rule.

### Recorder

Record a walk by hand and emit it as a replayable iOS scenario — the same
`.mirroir/apps/<app>/scenarios/<flow>.ios.yaml` that `generate_skill … emit=true`
writes, declared in `SAMPLE.md` and the plan:

```bash
mirroir record --app Calculator --name calculator-add --output-dir ~/code/my-repo
```

The app is reset and launched first, so the walk starts where its replay
starts. Tap, long-press, swipe and type on the mirrored phone, then press
Ctrl+C. Each interaction is stored with the OCR text of the screen it acted on,
so taps replay by label and each screen a tap reaches gets a `wait_for:`.

- `--app` and `--name` are required; `--name`'s slug names the scenario file.
- `--output-dir` is the consumer repo root; without it the nearest `.mirroir/`
  above the working directory is used (`~/.mirroir` is refused).
- Every session is saved first to
  `~/.mirroir-mcp/recordings/<app>/<flow>.recording.json`. When the emit is
  refused — a tap OCR could not name, say — the error names the step and the
  recording is kept.
- `--from-recording <file>` re-renders a saved recording without the device
  (the file names its own app and flow, so `--app`/`--name` are refused with it).
- `--no-ocr` is refused: a walk without OCR names no element for any tap.

### Doctor

Verify your setup:

```bash
mirroir doctor
mirroir doctor --json    # machine-readable output
mirroir doctor --fix     # walk through each missing permission
mirroir doctor --grants  # check only the two permissions
```

Each permission hint names what macOS checks the grant against: the process it holds *responsible* for the server. A terminal or an editor answers for what it starts, so a server started from iTerm needs iTerm turned on. Claude starts its servers through a helper that disclaims responsibility, so each one answers for itself and the pane lists **mirroir-mcp** (the Claude extension's `mirroir-mcp.app`, or the bare binary); `check_health` run inside that client names it. The serve agent answers for itself as "mirroir serve".

`--fix` takes the missing grants one at a time, Accessibility first: it says which app to turn on, opens the pane in System Settings, and waits (up to `grantWaitUs`, five minutes) until a newly started `mirroir-mcp doctor --grants` sees the switch on, because a running process keeps its old Screen Recording answer until it restarts. It then says which app to quit and reopen. Run from a terminal, it checks the terminal's grants.

### Pause and resume

Stop the agent without ending the session:

```bash
mirroir pause                      # refuse all input to the iPhone
mirroir pause --reason "on a call" # the agent is told why
mirroir resume                     # input reaches the iPhone again
```

While paused, every tool that sends input is refused in every running server, work already running (`run_steps`, a `generate_skill` exploration, and the `test`, `compile` and `record` commands) stops at its next input, and `status` says so. Lifting a held finger (`touch` end or cancel) still goes through. Screen reads keep working, and `--dangerously-skip-permissions` does not lift the pause. It is the file `~/.mirroir-mcp/paused.json`, read on every call.

### Configure

Set up your keyboard layout for non-US keyboards:

```bash
mirroir configure
```

iPhone Mirroring forwards physical keys, and the iPhone turns them into characters with its own hardware-keyboard layout. `keyboardLayout` names that layout, so `type_text` presses the key that produces each character there — on `Canadian-CSA`, `/` is the key left of `Z`, not US QWERTY's `/` key (which types `é`). Set it in `settings.json` or with the `IPHONE_KEYBOARD_LAYOUT` environment variable; it must match the layout chosen on the iPhone under Settings › General › Keyboard › Hardware Keyboard:

```jsonc
// .mirroir-mcp/settings.json
{ "keyboardLayout": "Canadian-CSA" }   // or "com.apple.keylayout.Canadian-CSA"; "" or "US" = US QWERTY
{ "keyboardLayout": ["Canadian-CSA", "US"] }   // iPhones with different keyboards take turns on this Mac
```

With a list, characters the layouts type with different keys are pasted until `type_text` gets `keyboard_layout` for the connected phone; see [limitations](limitations.md#iphones-with-different-keyboards-on-one-mac).

A character the layout types with a dead key (`ê` is `^` then `e` on Canadian-CSA) is typed as that key pair. A character the layout has no keys for (emoji, CJK, `<` on Canadian-CSA) goes through the clipboard, which needs Universal Clipboard.

### Window capture

`mirroir-mcp ax-capture <name> [--out <dir>] [--watch <seconds>]` saves what Accessibility reports for the iPhone Mirroring window as a tagged test fixture. It reads only; nothing is pressed. See [Testing](testing.md#capturing-the-mirroring-window) for when to use it and what to check before committing a capture.

### Recognize text

`mirroir-mcp recognize-text <image>` reads the text in a PNG or JPEG with Apple Vision, using your OCR settings, and prints the lines as JSON (text, normalized bounding box with a bottom-left origin, confidence). mirroir runs it itself to read a frame in a fresh process when its own Vision reads keep failing ([Troubleshooting](troubleshooting.md)).

### Serve

By default mirroir-mcp talks to one MCP client on standard input and output and opens no network port. `mirroir-mcp serve` is for the other case: the agent runs on another machine and the phone is next to your Mac.

```bash
mirroir-mcp install-agent                 # writes the LaunchAgent and its app bundle, creates the token
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/dev.mirroir.serve.plist
```

The agent then serves MCP over HTTP at `http://127.0.0.1:8765/mcp`. It listens on loopback, so from the other machine you forward the port and point the client at the forward:

```bash
ssh -N -L 8765:127.0.0.1:8765 you@your-mac
claude mcp add --transport http mirroir http://127.0.0.1:8765/mcp \
  --header "Authorization: Bearer <contents of ~/.mirroir-mcp/serve-token on the Mac>"
```

For a client that reaches the Mac directly, such as claude.ai, [public mode](#public-mode) adds an HTTPS listener with OAuth. Any client that speaks MCP Streamable HTTP and can send a fixed `Authorization` header works the same way over the forward. Both the `2026-07-28` revision and the `2025-11-25` `initialize` handshake are served. Each message is one POST, answered with one JSON object unless a tool call asks for progress (below). There is no session, so a long call such as `generate_skill` holds its connection until it finishes, and the next call waits behind it. A client that gives up and disconnects while its call waits has that call dropped; it is not run later.

`serve` takes these options:

| Option | Meaning |
|---|---|
| `--port <n>` | Port to listen on. Default 8765. |
| `--token-file <path>` | File holding the bearer token. Default `~/.mirroir-mcp/serve-token`. It must be a regular file that only you can read (`chmod 600`), with at least 32 characters. |
| `--allow-origin <origin>` | Accept requests whose `Origin` header is this value, for a non-browser client that sends one. Repeatable. A page in a browser still cannot call `/mcp`: no CORS preflight is answered. With `--viewer`, it is also the origin (and host) the viewer accepts, e.g. a `tailscale serve` URL. |
| `--viewer` | Also serve the [live viewer](#live-viewer). Same as `"viewer": true` in `settings.json`. |
| `--viewer-port <n>` | Port of the viewer's page and WebSocket. Default 8766. |
| `--vnc-port <n>` | Port for VNC clients. Default 5901. |
| `--public-url <url>` | Turn on [public mode](#public-mode): also serve `https://<host>/mcp`, OAuth and, with `--viewer`, `https://<host>/viewer/`, on every interface. `https`, a host and nothing else (a port is accepted, but claude.ai needs 443). Same as `servePublicURL` in `settings.json`. |
| `--public-port <n>` | Port the public listener binds. Default 443. |
| `--tls-cert <path>` | Certificate chain it serves. Default `~/.mirroir-mcp/tls/fullchain.pem`. |
| `--tls-key <path>` | Its EC private key, mode 0600. Default `~/.mirroir-mcp/tls/privkey.pem`. |
| `--relay` | Also hold a tunnel to a [relay](relay.md), so clients reach public mode without an inbound port on this Mac. Needs `--public-url` and `mirroir-mcp relay enroll` first. Same as `"serveRelay": true`. |
| `--relay-ca-file <path>` | PEM certificates trusted for the relay's own certificate when a private authority issued it. |
| `--acme-agree-tos` | With `--relay`: accept the ACME authority's terms of service and obtain and renew the assigned hostname's certificate through the relay ([Relay](relay.md#certificate)). Same as `"acmeAgreeTOS": true`. |
| `--acme-directory <url>` | The ACME directory, `https` only. Default Let's Encrypt production. |
| `--acme-email <address>` | An address the authority may write to about the account. |
| `--acme-ca-file <path>` | PEM certificates trusted for the ACME directory's own certificate, for a test authority. |

What to know before relying on it:

- **Closing the connection cancels the call.** `run_steps`, `scroll_to`, `measure` and `generate_skill` explore stop at their next check, between two actions on the phone, never during one. A tool call that sends a `progressToken` and accepts `text/event-stream` gets its progress as events, then its response as the last event; every other reply is one JSON body. Over stdio, a `notifications/cancelled` does the same.
- **Permissions are the same file.** `serve` reads `permissions.json` as the stdio server does: `.mirroir-mcp/` in the directory it was started from, then `~/.mirroir-mcp/`. launchd starts the agent in `/`, so the agent uses the one in your home; started by hand inside a project, `serve` uses that project's. It refuses `--dangerously-skip-permissions`. With no file, only the read-only tools are served.
- **Why a LaunchAgent.** Screen capture and input belong to the Mac's login session. launchd starts the agent inside that session; a command typed into an SSH shell runs outside it. `install-agent` only writes the file and prints the two `launchctl` commands; it starts nothing.
- **The Mac must be logged in and unlocked, with iPhone Mirroring connected.** Measured on macOS 26.5: once the screen locks, `status` says "the Mac's screen is locked" and asks for it to be unlocked; capture keeps working for about 30 seconds, then fails until the Mac is unlocked, and recovers on its own after. This is for a Mac that stays awake next to the phone, not for an unattended one.
- **The agent runs from its own app bundle.** `install-agent` copies the binary into `~/.mirroir-mcp/mirroir serve.app`, with an Info.plist and the robot icon, signs it, and the LaunchAgent runs that copy. So macOS lists the agent as "mirroir serve" with its icon, and because its path differs from the Homebrew one, a local stdio client and the agent can capture at the same time (measured: seven captures alternating between the two, all answered).
- **Screen Recording and Accessibility must be granted to "mirroir serve".** Under launchd no terminal or editor stands in front of mirroir-mcp, so the grants the stdio server uses do not carry over. Measured on macOS 26.5: the first `status` call raises an Accessibility dialog and the first capture a Screen Recording one, both naming "mirroir serve"; click Open System Settings, not Deny (Deny records a refusal and macOS does not ask again), and turn it on in Privacy & Security › Accessibility ("Device Control and Data Access" on macOS 27.0 to 27.2, and "System & App Protection Override" from 27.3) and in Screen & System Audio Recording. Restart the agent after the Screen Recording grant: `launchctl kickstart -k gui/$(id -u)/dev.mirroir.serve`. Until both are on, `status` says "No window" and capture fails; `check_health` names the pane. macOS may also skip the dialog and list "mirroir serve" switched off, or not list it at all: then turn it on, or add it with + (the folder is hidden: press ⌘⇧. in the file picker to see `.mirroir-mcp`). macOS also lists the agent under General › Login Items & Extensions › Allow in the Background, as "mirroir serve", "Item from unidentified developer", with a generic icon (only an app signed by an Apple developer team gets its own there); that entry lets it run and is not a privacy grant.
- **The grants survive upgrades because of the signature.** macOS ties each grant to the signature of the app it was given to, not to its name. `install-agent` signs the bundle with a self-signed certificate, "mirroir serve local signing", which it creates in your login keychain the first time and reuses after; the grant then names that certificate, which every later build meets. Measured on macOS 26.5: with both grants given, a bundle rebuilt from a different build and signed again kept both, with no dialog. The first signing asks whether codesign may use the key; choose Always Allow and later installs sign silently. The certificate is trusted by nothing else and signs nothing but this bundle. After upgrading mirroir-mcp, run `install-agent` again (the agent keeps running the copy it was given) and restart the agent.
- **A bundle from an earlier install-agent was signed ad hoc**, and macOS pinned its grants to that one build: measured, a rebuilt ad-hoc bundle lost both, and turning the switch off and on keeps the old pin. `install-agent` says so when it replaces one; remove the old entries once with `tccutil reset All dev.mirroir.serve`, restart the agent, and turn "mirroir serve" on again in both panes.
- **`install-agent` works from any install, npx included**: the agent runs its own copy, so it does not need the npx cache afterwards. `install-agent --print` shows the plist without writing anything.
- **To stop and remove it:** `launchctl bootout gui/$(id -u)/dev.mirroir.serve` (measured: the port closes at once), then delete `~/Library/LaunchAgents/dev.mirroir.serve.plist`, `~/.mirroir-mcp/mirroir serve.app`, `~/.mirroir-mcp/serve-token` and, after public mode, `~/.mirroir-mcp/oauth/`, remove "mirroir serve" from both privacy panes (`tccutil reset All dev.mirroir.serve`), and delete the certificate "mirroir serve local signing" from the login keychain. `uninstall-mirroir.sh` does all of it.

#### Connect an app on this Mac

`mirroir-mcp connect` serves MCP over stdio and passes each message to the background agent, so an app on the same Mac needs no macOS permission of its own and keeps no token in its settings. It also tells the agent the name the app gives itself, so an app of [`askApps`](permissions.md#ask-me-first) can be asked about:

```bash
claude mcp add --scope user mirroir -- mirroir-mcp connect
```

It reads the agent's port and token for each message, waits up to 20 seconds for an agent that is starting, and never sends a call twice once the agent may have read it. With no agent, each request gets an error that says to open the mirroir app. The app is the owner here: the `permissions.json` in your home applies, never a project's, because it is the agent that reads it.

#### Public mode

`serve --public-url https://phone.example.com` (or `install-agent --public-url …`) adds one HTTPS listener, port 443 of every interface, for clients that reach the Mac without SSH: claude.ai as a custom connector at `https://phone.example.com/mcp`, or a CI job. It takes OAuth access tokens only, never the serve token; mirroir is its own OAuth 2.1 server, and you approve each application on the Mac with `mirroir-mcp auth approve`. The loopback ports keep working as above. Setup (DNS, port forward, certificate, claude.ai) is in [Public mode](public-mode.md).

`mirroir-mcp auth` manages who may use it:

| Command | Does |
|---|---|
| `auth approve` | Wait for an application to ask and list it with a code; type that code on its page, in the browser that opened it, to approve it, or `no` to refuse. Browsers that ask to sign in as you, to see and end [sharing](sharing.md), are listed too |
| `auth list` | The grants applications hold, and what each may do; then the browsers signed in as you |
| `auth access <grant-id> everything` / `look-only` | Say what one application may do; one just approved may only look ([more](permissions.md#what-each-connected-app-may-do)) |
| `auth revoke <id>` / `--all` | Withdraw one grant, or sign one browser out; `--all` withdraws every grant, ends every share and signs out every browser |
| `auth client add <name>` | Make a machine client (client credentials) and print its `client_id` and `client_secret` once |
| `auth client list` / `remove <id>` | List or remove clients |

#### Relay

`mirroir-mcp relay` sets this Mac up with a relay, screen by screen, then shows the live panel: the phone, the tunnel, who asks for access and who has it ([Set up](relay.md#set-up)). For scripts, `mirroir-mcp relay enroll --relay <url>` pairs this Mac with your account on a relay (or enrols it with `--token-stdin`), and `mirroir-mcp relay status` shows the hostname it was assigned; `serve --relay` then holds the tunnel. `serve --relay` also watches Certificate Transparency for that hostname and stops using the relay when a certificate it did not order appears; `mirroir-mcp relay trust-certificate <sha256-prefix>` accepts one you did order ([Certificate watch](relay.md#certificate-watch)). With `--acme-agree-tos`, `serve` obtains and renews the hostname's certificate itself. The relay forwards TLS as it is, so the certificate, OAuth and the phone stay on the Mac. A hosted relay, relay.mirroir.dev, opens as a free beta in January 2027 to people on its waitlist. See [Relay](relay.md).

#### Share

`mirroir-mcp share` lets a person you name watch the iPhone in their browser, through a relay or public mode: `share add <name>` prints their link, `share admit <name>` shows the code you read to them on a call, `share list` says who is watching, and `share end <name>` or `share stop` ends it. They can only watch. The menu bar app and `mirroir-mcp relay` do the same. See [Sharing the iPhone](sharing.md).

#### Live viewer

`serve --viewer` puts you on the same MCP server as your agent: you watch every tap it makes on the phone, live, and when it is not driving you drive, with the mouse, a touch screen or the keyboard, from a browser or a VNC client. Your input becomes the same MCP tool calls, under the same `permissions.json`, in turn with the agent's. Start it with `install-agent --viewer` (the LaunchAgent gets `--viewer`, and the VNC password `~/.mirroir-mcp/viewer-password` is created). Started by hand, `serve --viewer` refuses to start until that file exists: run `install-agent --viewer` once.

![From another machine, a VNC client, a browser tab and an MCP client over Streamable HTTP reach one mirroir serve on the host Mac](viewer-architecture.svg)

How it works:

```
browser ── WebSocket, port 8766 (you allow it) ─┐
                                                ├─> serve ─> tap, swipe, type_text… ─> iPhone Mirroring ─> iPhone
VNC client ── port 5901 (VNC password) ─────────┘   (the same tool calls as an agent, under permissions.json)
```

The screen comes back the other way: H.264 in Safari and Chrome (WebCodecs), JPEG in other browsers, changed areas to a VNC client.

**On the Mac:** choose **Watch the iPhone** in the mirroir menu, or run `mirroir-mcp viewer`: the page opens already connected, with a link that works once, within a minute. Opened any other way, `http://127.0.0.1:8766/` has a **Connect** button: the Mac asks you, and you click Allow if its window shows the page's number. The browser stays allowed until `serve` restarts or you sign out. Or open `vnc://127.0.0.1:5901` in macOS Screen Sharing with the VNC password.

**From another Mac:** both ports listen on loopback, so tunnel them over SSH, or, in [public mode](#public-mode), open `https://<host>/viewer/` and sign in; you approve it on the Mac (VNC still needs the tunnel), and it only watches until you allow it more with `auth access`. Over Tailscale, use the Mac's tailnet name as the SSH host:

```bash
ssh -N -L 8766:127.0.0.1:8766 -L 5901:127.0.0.1:5901 you@your-mac
```

Then get a link from the host Mac, `ssh you@your-mac mirroir-mcp viewer --print --url http://localhost:8766/`, and open it on the other Mac within a minute, or open `vnc://localhost:5901`. Keep the same port numbers on both ends: the page checks that the `Host` names its own port. To serve the page through `tailscale serve --bg 8766` instead, run `serve --viewer --allow-origin https://<mac>.<tailnet>.ts.net` by hand (`install-agent` does not pass `--allow-origin`) and open the link `mirroir-mcp viewer --print --url https://<mac>.<tailnet>.ts.net/` prints: a page reached that way cannot make the Mac ask; the VNC port still needs the tunnel.

| Input | Reaches the phone as |
|---|---|
| Click | `tap` |
| Hold half a second | `long_press` |
| Drag | `touch` (`viewerDragMode` `handback`, the default) or one `swipe` on release (`scroll`) |
| Wheel or trackpad scroll | `swipe` |
| Characters (with Shift or Option), or the page's text field | `type_text`, typed with the keys of the iPhone's layout (`keyboardLayout`) |
| Return, Delete, arrows, Command or Control chords | `press_key` |
| ⌘1, ⌘2, ⌘3, or the page's buttons | Home, App Switcher, Spotlight, checked as `press_home`, `press_app_switcher`, `spotlight` |
| ⌘4, the page's Resume button, or a click on the paused screen | Resume a paused iPhone Mirroring |
| Text pasted into the page | the Mac's pasteboard, then the phone by Universal Clipboard, when `type_text` is allowed; the phone's copies come back when `read_clipboard` is |

Text copied on the phone shows in the page. Shift+Escape moves the keyboard off the screen.

- **The Mac is left alone** (through macOS 27.2; see `windowInput`). Clicks, holds, the wheel, keys, ⌘1 to ⌘4 and Resume do not change the Mac's front app or move its pointer. A `handback` drag borrows both for the length of the drag and gives them back; a `scroll` drag never takes them.
- **Permissions:** every input is one of the tool calls above under the same `permissions.json`. With none of them allowed you can watch but not drive: the page shows why each input was refused.
- **An agent wins.** Connect the agent to this serve's `/mcp`. While one of its tool calls runs, the page says "An agent is driving the phone" and viewer input is dropped, not queued. A stdio mirroir-mcp is a separate process: the viewer cannot see its calls.
- **Paused:** when iPhone Mirroring shows "Connection Paused", press Resume on the page (or click the paused screen): it presses Resume without taking the Mac's front app. Other input waits until the phone is back. A locked Mac or an iPhone in use needs the person there; the page says which.
- **Picker wheels** (dates, timers) ignore scroll gestures: drag them, in `handback` mode.
- **Keyboard layout:** keys typed into the iPhone Mirroring window itself, at the Mac or through a Screen Sharing session of the whole Mac, use the iPhone's own hardware-keyboard layout (on a French CSA phone a US `/` types `é`). The viewer instead sends characters, which `type_text` types for the layout in `keyboardLayout`; `press_key` chords use US key positions.
- **First read after an upgrade:** on macOS 27 the first screen read of a new build compiles Vision's text model, from about 45 seconds to several minutes. The viewer keeps streaming meanwhile; an agent's call waits for it.

Security in short: on loopback the page needs a one-time link or your Allow on the Mac, and the VNC port its own password; in public mode the page needs an OAuth sign-in approved on the Mac, and VNC stays on loopback; input is limited by `permissions.json`. Whoever you let in controls the phone. Read [Security](security.md#network-exposure) before turning this on.

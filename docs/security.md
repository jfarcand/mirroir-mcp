# Security

## What This Tool Does

This gives an AI agent full control of your iPhone screen. It can tap anything, type anything, open any app — autonomously. That includes banking apps, messages, and payments.

## Kill Switch

mirroir can act only through a live iPhone Mirroring session, and four things end it at once:

- **Quit iPhone Mirroring.** An app the server saw running and then gone is never reopened by the agent: `status` and every input say it was quit and that only you can open it again. (The server does open the app once, in the background, when it was not running when the server started and an agent's first action needs it.)
- **Pick up the iPhone and unlock it.** Mirroring disconnects while the phone is in use and cannot reconnect until it is locked again.
- **Lock the Mac's screen.** Mirroring stops with it.
- **End the server.** Quit the MCP client that started it; for the `serve` agent described below, `launchctl bootout gui/$(id -u)/dev.mirroir.serve`.

To stop the agent without ending the session, run `mirroir pause` (optionally `--reason "…"`): every input tool is refused until `mirroir resume`, while screen reads keep working. A read that scrolls (`describe_screen` or `calibrate_component` with `scroll: true`) sends swipes, so it is refused too, and it needs the `swipe` permission and passes driving mode's check like a swipe. See [CLI](cli.md#pause-and-resume).

By default nothing runs in the background: the server lives and dies with the MCP client that started it. The one exception is the `serve` agent, which you install yourself and which keeps running until you remove it.

## Network Exposure

By default the MCP server communicates exclusively via stdin/stdout with the MCP client. It opens no network port and listens on no socket, so remote access is not possible.

`mirroir-mcp serve` is the opt-in exception. It is never started for you: not by the installers, not by the plugins, not by the server itself. When you run it:

- **It listens on `127.0.0.1` by default.** To reach it from another machine you forward the port over SSH (`ssh -N -L 8765:127.0.0.1:8765 you@your-mac`), so the traffic travels inside your SSH session. `--public-url` adds a second, HTTPS listener on every interface that takes OAuth access tokens only; it is covered under [Public mode](#public-mode). The points below are about the loopback listeners.
- **Every request needs a bearer token.** The token is 32 random bytes kept in `~/.mirroir-mcp/serve-token`. `serve` refuses to start if that file is a symlink, belongs to another user, or is readable by anyone but you. The token is never printed or logged.
- **No browser can call `/mcp`.** A request carrying an `Origin` header is refused with 403 unless you named that origin with `--allow-origin`, and no CORS preflight is answered, so a page cannot call it even from an allowed origin.
- **The live viewer (`--viewer`) is opt-in, and also on `127.0.0.1`** (in public mode, also under `/viewer/` on the public listener). Its page is a browser page, so it is guarded differently:
  - every request must carry a `Host` of `127.0.0.1:<port>`, `localhost:<port>` or an `--allow-origin` host, which defeats DNS rebinding. The page's files hold no secret.
  - the WebSocket that carries the screen and the input also needs an `Origin` of that same address (or an allowed one) and the serve token, sent in `Sec-WebSocket-Protocol`, compared in constant time and never echoed. The page keeps the token in the tab's `sessionStorage`, never in the URL.
- **Viewer input is tool calls under `permissions.json`**, like an agent's: a viewer can do only what the file allows. Its clipboard follows the same file and the owner's pause: text pasted into the page needs `type_text`, and text the phone copies reaches the page only when `read_clipboard` is allowed.
- **The VNC port needs its own password**, `~/.mirroir-mcp/viewer-password`. VNC authentication uses only its first 8 characters, so wrong guesses are braked: each failure in a row doubles the wait before the answer, five in a row lock the port for a minute (doubling, up to an hour), and at most two connections may be authenticating at once. Keep it behind SSH.
- **The permission file still decides.** Over HTTP the tools are the ones `permissions.json` allows, read exactly as on stdio (`.mirroir-mcp/` in the directory `serve` was started from, then `~/.mirroir-mcp/`; the LaunchAgent starts in `/`, so it uses the one in your home). `serve` refuses `--dangerously-skip-permissions`: there is no way to open every tool to a token holder from the command line.
- **One tool call runs at a time**, in the order the requests arrived, as on stdio. A call whose client disconnects while it waits its turn is dropped, not run late against a screen that has changed.
- **Nothing is read from a caller without the token.** Path, method, origin and token are judged from the headers; the body of a refused request is never read.

What this does not protect against, stated plainly:

- **Whoever holds the token controls the phone** within what `permissions.json` allows: messages, purchases, anything those tools can reach. The server asks for no per-action approval; consent is whatever the remote agent's host enforces.
- **The serve token is static.** It has no scope and no expiry, which is why the public listener never accepts it. To rotate it, delete the file, run `mirroir-mcp install-agent` again, restart the agent and update your client.
- **Any process running as you can read the token file**, and any local process of any user can connect to the port; only the token stops it.
- **The client cannot tell who answers on the port.** If the agent is not running, another local user's process can listen on the same port and collect the token from the next request. This design assumes a Mac you do not share.
- **The loopback connection is plain HTTP.** That is safe on loopback and inside an SSH forward. Do not put it behind a proxy that exposes it without TLS: the token and every screenshot would cross the network in clear text. The same goes for the viewer's ports; `tailscale serve` adds TLS.
- **Screen contents leave the Mac.** Screenshots and screen text, including one-time codes and messages, go to wherever the remote agent runs, and the viewer streams the live screen to every client that connects.
- **A LaunchAgent is persistent background access.** Once installed it starts at every login until you run `launchctl bootout gui/$(id -u)/dev.mirroir.serve` and delete `~/Library/LaunchAgents/dev.mirroir.serve.plist`. It runs from its own app bundle, `~/.mirroir-mcp/mirroir serve.app`, which holds its own Accessibility and Screen Recording grants under the name "mirroir serve": removing the agent does not remove them, so turn them off in Privacy & Security too.
- **The bundle is signed with a certificate in your login keychain.** `install-agent` creates a self-signed code-signing certificate, "mirroir serve local signing", so the grants hold across upgrades. macOS grants them to whatever bundle with the identifier `dev.mirroir.serve` that certificate signs: any process running as you can use the key to sign other code under that identifier and inherit both grants. A process running as you can already read the token and drive the agent, so this adds no access, but delete the certificate when you remove the agent.

The [kill switch](#kill-switch) is the same as on stdio: unlock the iPhone, lock the Mac, or stop the agent. See [CLI tools](cli.md#serve) for setup.

## Public mode

`serve --public-url https://<host>` puts `/mcp`, OAuth 2.1 and (with `--viewer`) the viewer on one HTTPS listener, port 443 of every interface. Setup is in [Public mode](public-mode.md). Native VNC never joins it: 5901 stays on loopback ([#100](https://github.com/jfarcand/mirroir-mcp/issues/100)).

How it is guarded:

- **TLS 1.2 or later, HSTS.** The certificate and its EC key are read from files you supply; the key must be yours and mode 0600, is held in memory only and never enters the keychain.
- **Every request must name the public host.** A `Host` other than the URL's authority gets 421, which defeats DNS rebinding.
- **OAuth tokens only.** The serve token is refused on this listener, and OAuth tokens are refused on loopback. Tokens are opaque random values; only their SHA-256 hashes are stored (`~/.mirroir-mcp/oauth/`, mode 0700, files 0600), and access tokens and codes live in memory only.
- **Each token is for one resource.** A token for `/mcp` is refused on the viewer's WebSocket and the other way round (RFC 8707). The viewer's resource is reserved to the viewer page's own client.
- **Short-lived, rotating, revocable.** Access tokens last an hour. Refresh tokens rotate on every use; a reused one revokes its whole grant, as does a reused authorization code. `mirroir-mcp auth revoke` withdraws grants, and closes their viewer sessions, within a second. A viewer session also ends within a second of its access token expiring or its client being removed; the page refreshes its token and reconnects.
- **Only the owner approves.** The authorize page asks for the owner key, a 128-bit random value stored as a hash. Wrong keys are braked per address (an IPv6 /64 counts as one): each failure doubles that address's wait, five in a row lock it out for 15 seconds (doubling, up to a minute), one attempt at a time. Another address keeps its own count, so a stranger's guesses never lock the owner out. The page has no JavaScript, refuses framing, sends a strict Content-Security-Policy, and accepts its form only from its own origin.
- **No open redirect.** Nothing is sent to a `redirect_uri` until the client and that exact URI are known; until then errors are shown as a page. PKCE (S256) is required, and every redirect carries `iss` (RFC 9207).
- **Self-registration is limited.** Clients registered at `/oauth/register` may use only the authorization-code and refresh grants, and get nothing until the owner approves; at most 16 from one address (an IPv6 /64 counts as one) wait unapproved, and a 17th forgets that address's oldest, never another address's; past 256 waiting in all, a registration from an address with none waiting is refused with 429 until one expires; a client stops waiting once the owner approves it; they expire after a day unapproved, and each address may register 10 a minute. Only clients made with `mirroir-mcp auth client add` may use client credentials.
- **Every OAuth endpoint is rate-limited per address** (IPv6 by /64), and OAuth bodies are capped at 64 KiB. OAuth answers on its own queue, so a long tool call does not hold up a sign-in.
- **The viewer's WebSocket** needs an `Origin` exactly equal to the public URL and an access token in `Sec-WebSocket-Protocol`, never in the URL; the page keeps its tokens in the tab's `sessionStorage`.

What it does not protect against:

- **The Mac is on the internet.** Anyone can reach port 443 and try. The rules above, not your network, are what stop them.
- **The owner key opens everything.** Whoever has it can approve any application. If it leaks: `auth owner-key --rotate`, then `auth revoke --all` (rotating alone keeps the grants already made).
- **A machine client's secret is a standing credential.** It works until `auth client remove`, and `revoke --all` does not touch it. Keep it in the job's secret store.
- **Client metadata documents are fetched from a URL a client chose.** The fetch happens only after the owner approved; it must be https on the default port, every address the host resolves to must be public, redirects are refused, and it is cut at 5 seconds or 64 KiB. One gap remains: the system resolves the host again when it connects, so a DNS server that answers with a public address for the check and a private one for the connection (DNS rebinding) could aim the fetch at your network. Only the owner's approval can trigger it.
- **A grant lives up to 180 days** if its client keeps refreshing. `auth list` shows them.

## No Root Required

The MCP server runs as a regular user process. Input is posted as CGEvents and, through macOS 27.2, as event records addressed to the iPhone Mirroring window. Accessibility is the grant it needs: no root privileges, no kernel extensions, and no daemon unless you install the opt-in `serve` agent.

## Fail-Closed Permissions

Without a config file, only the 14 read-only tools (`screenshot`, `describe_screen`, `status`, etc.) are exposed. Mutating tools (`tap`, `type_text`, `launch_app`, etc.) are hidden from the MCP client entirely — it never sees them unless you explicitly allow them.

The config loader checks the project-local directory (`<cwd>/.mirroir-mcp/permissions.json`) first, then the global directory (`~/.mirroir-mcp/permissions.json`). A malformed config is treated as no config: the loader logs a warning and falls back to read-only defaults, so a broken file fails closed rather than opening everything up.

Beyond the `allow` whitelist, the config supports:

- **`deny`** — a blocklist that overrides `allow`. A tool in `deny` is refused even if it is also in `allow` (or if `allow` is `"*"`).
- **`perApp`** — per-app `allow`/`deny` rules layered on top of the global lists during exploration of a named app. A per-app `deny` blocks a globally-allowed tool; a per-app `allow` opens a globally-denied tool. Useful for locking down typing or URL opening while exploring a sensitive app.
- **`skipElements`** — element text patterns the explorer must never tap (case-insensitive containment).
- **`blockedApps`** — app names mirroir refuses to open, by any route it can check: `launch_app` (including the app Spotlight's top hit would open), `reset_app`, `measure`, `run_steps`, a tap on the app's labelled icon, and `open_url` deep links. See [permissions.md](permissions.md) for the full list and what is not covered.

To bypass all permission gating, pass `--dangerously-skip-permissions` (alias `--yolo`) on the command line; this exposes every tool regardless of config.

See [Permissions](permissions.md) for configuration details and examples.

## Recommendations

- **Use a separate macOS Space** for iPhone Mirroring to isolate it from your work.
- **Configure `blockedApps`** to prevent the AI from opening sensitive apps (banking, payments).
- **Start with a narrow allow list** — only enable the tools your workflow actually needs.
- **Review skills before running them** — `get_skill` shows the full skill content before execution.

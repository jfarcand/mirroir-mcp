# Security

## What This Tool Does

This gives an AI agent full control of your iPhone screen. It can tap anything, type anything, open any app — autonomously. That includes banking apps, messages, and payments.

## Kill Switch

mirroir can act only through a live iPhone Mirroring session, and four things end it at once:

- **Quit iPhone Mirroring.** An app the server saw running and then gone is never reopened by the agent: `status` and every input say it was quit and that only you can open it again. (The server does open the app once, in the background, when it was not running when the server started and an agent's first action needs it.)
- **Pick up the iPhone and unlock it.** Mirroring disconnects while the phone is in use and cannot reconnect until it is locked again.
- **Lock the Mac's screen.** Mirroring stops with it.
- **End the server.** Quit the MCP client that started it; for the `serve` agent described below, `launchctl bootout gui/$(id -u)/dev.mirroir.serve`.

To stop the agent without ending the session, run `mirroir pause` (optionally `--reason "…"`): every input tool is refused until `mirroir resume`, while screen reads keep working. A read that scrolls (`describe_screen` or `calibrate_component` with `scroll: true`) sends swipes, so it is refused too, and it needs the `swipe` permission as well as its own and passes driving mode's check like a swipe. See [CLI](cli.md#pause-and-resume).

By default nothing runs in the background: the server lives and dies with the MCP client that started it. The one exception is the `serve` agent, which you install yourself and which keeps running until you remove it.

## Network Exposure

By default the MCP server communicates exclusively via stdin/stdout with the MCP client. It opens no network port and listens on no socket, so remote access is not possible.

`mirroir-mcp serve` is the opt-in exception. It is never started for you: not by the installers, not by the plugins, not by the server itself. When you run it:

- **It listens on `127.0.0.1` by default.** To reach it from another machine you forward the port over SSH (`ssh -N -L 8765:127.0.0.1:8765 you@your-mac`), so the traffic travels inside your SSH session. `--public-url` adds a second, HTTPS listener on every interface that takes OAuth access tokens only; it is covered under [Public mode](#public-mode). The points below are about the loopback listeners.
- **Every request needs a bearer token.** The token is 32 random bytes kept in `~/.mirroir-mcp/serve-token`. `serve` refuses to start if that file is a symlink, belongs to another user, or is readable by anyone but you. The token is never printed or logged.
- **No browser can call `/mcp`.** A request carrying an `Origin` header is refused with 403 unless you named that origin with `--allow-origin`, and no CORS preflight is answered, so a page cannot call it even from an allowed origin.
- **The live viewer (`--viewer`) is opt-in, and also on `127.0.0.1`** (in public mode, also under `/viewer/` on the public listener). Its page is a browser page, so it is guarded differently:
  - every request must carry a `Host` of `127.0.0.1:<port>`, `localhost:<port>` or an `--allow-origin` host, which defeats DNS rebinding. The page's files hold no secret.
  - the WebSocket that carries the screen and the input also needs an `Origin` of that same address (or an allowed one) and a viewer token, sent in `Sec-WebSocket-Protocol` and never echoed. A viewer token opens the viewer only, never `/mcp`, and the serve token does not open the viewer.
  - a browser gets a viewer token in one of two ways. **A one-time link** (the menu's Watch, or `mirroir-mcp viewer`): its code is signed with the serve token, works once and expires after a minute. It sits in the URL's fragment, which is in no request, and the page removes it once read. **Your click on Allow**, in a macOS dialog on the Mac that shows the same number as the page. Anything but that click means no; after a no, or two questions left unanswered, the Mac does not ask for five minutes.
  - only a page opened at the Mac's own address can make it ask: another site's page and a page behind an `--allow-origin` proxy cannot.
  - the page keeps its token in the browser's `localStorage`, so one browser is asked once. `serve` keeps only its hash, in memory: a restart or Sign out ends it, and Sign out disconnects every page open in that browser.
- **Viewer input is tool calls under `permissions.json`**, like an agent's: a viewer can do only what the file allows. Its clipboard follows the same file and the owner's pause: text pasted into the page needs `type_text`, and text the phone copies reaches the page only when `read_clipboard` is allowed.
- **The VNC port needs its own password**, `~/.mirroir-mcp/viewer-password`. VNC authentication uses only its first 8 characters, so wrong guesses are braked: each failure in a row doubles the wait before the answer, five in a row lock the port for a minute (doubling, up to an hour), and at most two connections may be authenticating at once. Keep it behind SSH.
- **The permission file still decides.** Over HTTP the tools are the ones `permissions.json` allows, read exactly as on stdio (`.mirroir-mcp/` in the directory `serve` was started from, then `~/.mirroir-mcp/`; the LaunchAgent starts in `/`, so it uses the one in your home). `serve` refuses `--dangerously-skip-permissions`: there is no way to open every tool to a token holder from the command line.
- **One tool call runs at a time**, in the order the requests arrived, as on stdio. A call whose client disconnects while it waits its turn is dropped, not run late against a screen that has changed.
- **Nothing is read from a caller without the token.** Path, method, origin and token are judged from the headers; the body of a refused request is never read.

What this does not protect against, stated plainly:

- **Whoever holds the serve token, or was let into the viewer, controls the phone** within what `permissions.json` allows: messages, purchases, anything those tools can reach. The server asks for no per-action approval; consent is whatever the remote agent's host enforces.
- **The serve token is static.** It has no scope and no expiry, which is why the public listener never accepts it. To rotate it, delete the file, run `mirroir-mcp install-agent` again, restart the agent and update your client.
- **Any process running as you can read the token file**, and so can make a viewer link, and any local process of any user can connect to the port; only the token stops it.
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
- **What one client ran is not read back to another.** The `run_steps` draft of a `task` and the offer to batch a repeated sequence quote steps, typed text included, so both are kept per grant: a task label is a name, not a key, and what you type in the viewer is never kept. The target a client switched to (`switch_target`), its `generate_skill` exploration and the skill it is compiling are its own too: another client's calls neither use, change nor end them. So is a touch it holds, which only you can also cancel. A screen recording is stopped, and its file named, only for the client that started it or for you; while it runs, another client's `start_recording` is refused. A client here is one grant: everything that presents the serve token counts as you, and shares one of each. What `generate_skill` saves on disk is shared: an app's explored graph, which a fresh `explore` of the same app replaces. Clients still share the one phone: what one does on the screen, the next one sees. A phone on another Mac (`mirroir-remote`) sees every client of this Mac as one.
- **An approved application may only look until you say otherwise.** Its access is asked at every tool call, step and viewer input, before `permissions.json`; an access file that is missing or cannot be read leaves every application looking only. A call under way stops at its next action once the application is withdrawn, its client is removed or its access is narrowed. See [what each connected app may do](permissions.md#what-each-connected-app-may-do) and its limits.
- **Short-lived, rotating, revocable.** Access tokens last an hour. Refresh tokens rotate on every use; a reused one revokes its whole grant, as does a reused authorization code. `mirroir-mcp auth revoke` withdraws grants, and closes their viewer sessions, within a second. A viewer session also ends within a second of its access token expiring or its client being removed; the page refreshes its token and reconnects.
- **The Mac shows the code, the browser types it.** A request is stored, and gets a code, the same way whether or not `mirroir-mcp auth approve` waits on the Mac, so the sign-in page says nothing of whether you are approving. The terminal lists each waiting request with its code, those asked before the wait began included; the code reaches it through a socket in a directory only you can open, and no page, log, header or address ever holds it. You approve a request by typing its code on that request's page, in the browser that opened it: showing the code is your consent, typing it binds the approval to that browser. There is no second confirmation on the Mac. The code must arrive while `auth approve` still waits; the terminal then says which request was approved, the other waiting requests are refused, and the wait ends. A wait that stops by itself leaves its requests waiting until their five minutes pass. A code is 8 letters from 20 (20^8, about 2.6e10 codes) and approves one request once; five wrong codes refuse that request, so a guess succeeds with probability about 2e-10 per request. Wrong codes are also counted per party, where a party is an IPv4 address or an IPv6 /48 (one site): ten in ten minutes refuse every request of that party, which opens none until then. Other parties' requests are not touched, so no one can end or block your sign-in by sending wrong codes. Its page takes at most 60 requests a minute from one party. The page posts only to itself (`form-action 'self'`), and the code is heard only with the request's host-only `SameSite=Lax` cookie, which a form posted by another site does not carry, and only with an `Origin` equal to the public URL when the browser sends one. A request the Mac dropped (another one approved, refused, five minutes passed, it gave its place to another party's, too many wrong codes) answers its browser with `access_denied`, or a page for a client whose metadata document was never fetched. Sixteen requests wait at once, two per party at most. A party's only request keeps its place; when every place is taken, only a party's second request can give way to another party's, and when none can, a new request is answered 503. A prefetch stores none. The terminal and the page show the host the browser returns to first; an application's name is shown as its claim ("claims to be"), unless you registered it. Text a client supplied is shown without characters that hide or reorder it, and a redirect address outside ASCII, or with a host too long to show whole, is refused. The pages have no JavaScript, refuse framing and send a strict Content-Security-Policy.
- **No open redirect.** Nothing is sent to a `redirect_uri` until the client and that exact URI are known; until then errors are shown as a page. PKCE (S256) is required, and every redirect carries `iss` (RFC 9207).
- **Self-registration is limited.** Clients registered at `/oauth/register` may use only the authorization-code and refresh grants, and get nothing until the owner approves; at most 16 from one party (an IPv4 address, an IPv6 /48) wait unapproved, and a 17th forgets that address's oldest, never another address's; past 256 waiting in all, a registration from an address with none waiting is refused with 429 until one expires; a client stops waiting once the owner approves it; they expire after a day unapproved, and each address may register 10 a minute. Only clients made with `mirroir-mcp auth client add` may use client credentials.
- **Every OAuth endpoint is rate-limited per party** (an IPv4 address, an IPv6 /48), and OAuth bodies are capped at 64 KiB. OAuth answers on its own queue, so a long tool call does not hold up a sign-in. When the public listener's connections are all taken, a client from a less busy address takes the place of an idle connection that has not signed in; a connection that has signed in is never closed to make room.
- **The viewer's WebSocket** needs an `Origin` exactly equal to the public URL and an access token in `Sec-WebSocket-Protocol`, never in the URL; the page keeps its tokens in the tab's `sessionStorage`.

What it does not protect against:

- **The Mac is on the internet.** Anyone can reach port 443 and try. The rules above, not your network, are what stop them.
- **Your user account on the Mac sees the codes.** Any program running as you there can run `auth approve` and read them, including an agent that can read a terminal on that Mac.
- **Reading a code out.** A stranger can open a request in their own browser while you wait; their page shows no code, but your terminal lists their request with one. Anyone who gets you to read that code out, or to type it on a page they sent you, gets the access. Type a code only on a page you opened yourself, just now, and check the client, the host it returns to and where it was asked from. A stranger's requests can also take the free places, or the two of your own party; `no` clears them. Requests from as many parties as there are places can fill them all; a flood from that many sources is for the network in front of the Mac to stop.
- **Not yet measured.** The form, the cookie, the `Origin` check and the refresh that sends the browser on are tested with unit tests only, not yet in a real browser, with claude.ai or on a phone.
- **A machine client's secret is a standing credential.** It works until `auth client remove`, and `revoke --all` does not touch it. Keep it in the job's secret store.
- **Client metadata documents are fetched from a URL a client chose.** The fetch happens only after the owner approved; it must be https on the default port, every address the host resolves to must be public, redirects are refused, and it is cut at 5 seconds or 64 KiB. One gap remains: the system resolves the host again when it connects, so a DNS server that answers with a public address for the check and a private one for the connection (DNS rebinding) could aim the fetch at your network. Only the owner's approval can trigger it.
- **A grant lives up to 180 days** if its client keeps refreshing. `auth list` shows them.

## Sharing

[Sharing](sharing.md) lets people you name watch through the public listener. They hold no token of any kind.

- **Watching is all there is.** A guest's connection carries the picture out. What it sends is the start of the protocol, the picture formats it takes and requests for frames. Taps, keys and text are dropped, whatever `permissions.json` allows. Text copied on the phone, agents' calls and refusals are not sent to guests, nor is a window that is not the iPhone's.
- **A link lets nobody in.** It works once, for one browser, until its time is over, and only with a six-digit code that exists while your Mac shows it. The browser shows a mark to compare, so a code read out cannot be used by another browser. Two browsers on one link, or five wrong codes, cancel the link.
- **Each guest is apart.** The cookie of one share opens that share only, and neither `/mcp`, the viewer nor your own page. What one guest uses of the limits is not taken from another or from your applications, except that people behind one internet address share the limits of that address. One place is kept for you.
- **An end holds.** It counts before it is saved, resets the connection at once whatever the guest's browser is sending, so that nothing queued is delivered, and is checked again while a guest watches. If the list cannot be read, nobody watches.
- **Your own page can only end.** It cannot share, give time or let anyone in. Its cookie is `HttpOnly`; each action needs that page's own token, and a page another site opened has no buttons.
- **No script on the pages** but the one that shows the picture; each has a content security policy that names what it loads.

What it does not protect against is in [Sharing](sharing.md#what-it-does-not-protect-against).

## Relay

`serve --relay` reaches public mode through an outbound tunnel to a [relay](relay.md). A hosted relay, relay.mirroir.dev, opens as a free beta in January 2027 to people on its waitlist.

- **The relay forwards TLS as it is.** The certificate and its key, the OAuth sign-in, the approval code and the phone stay on the Mac; the relay sees encrypted bytes and the hostname a client asked for, so it cannot read the traffic. Everything under [Public mode](#public-mode) applies to relayed clients unchanged.
- **It learns which connections signed in.** For a connection whose request carried a valid OAuth access token, `serve` tells the relay so, never the token.
- **The tunnel is TLS 1.3**, checked against the system roots, or against the `--ca-file` alone when you gave one, with no option to skip the check. The Mac proves itself with a device key made in the Secure Enclave.
- **The certificate is ordered on the Mac.** With `--acme-agree-tos`, the certificate's key and the ACME account key are made on the Mac and never leave it; the account key is in the Secure Enclave. The `tls-alpn-01` check reaches a loopback listener only while an order waits for it.

### Certificate watch

The relay routes this Mac's hostname, so its operator, someone who takes over its DNS, or a thief of this Mac's relay key could get a publicly trusted certificate for the name and intercept clients. `serve --relay` watches Certificate Transparency for its own hostname through SSLMate's Cert Spotter API, about once an hour. A certificate whose key this Mac did not make (the key is recorded before each order, and the installed certificate's key is read from disk) raises an alarm: a notification, a log line, and the tunnel closed until the owner accepts the certificate with `relay trust-certificate` or pairs again. See [Relay](relay.md#certificate-watch).

What it does not do:

- **It is detection, not prevention.** A misissued certificate works until someone acts. It reaches the logs within their maximum merge delay (24 hours), and the watch reads them about once an hour.
- **It depends on Cert Spotter.** When the API is down, rate-limited or answers what cannot be read, serving goes on and `doctor` says when the logs were last read. Cert Spotter sees the hostname and the Mac's IP address.
- **It does not judge what was logged before it existed.** Its first check excuses certificates for exactly this hostname issued before the one installed now, so a certificate misissued before the watch existed and before this Mac's current one goes unseen. Every certificate logged after that first check is judged.
- **CAA does not close the gap.** mirroir.dev's CAA record allows only Let's Encrypt to issue. RFC 8657's `accounturi` could bind issuance to one ACME account, but the relay controls the DNS of every hostname under it, so it cannot pin one account per Mac in a way the relay could not change.

## No Root Required

The MCP server runs as a regular user process. Input is posted as CGEvents and, through macOS 27.2, as event records addressed to the iPhone Mirroring window. Accessibility is the grant it needs: no root privileges, no kernel extensions, and no daemon unless you install the opt-in `serve` agent.

## Fail-Closed Permissions

Without a config file, only the 15 read-only tools (`screenshot`, `describe_screen`, `status`, etc.) are exposed. Mutating tools (`tap`, `type_text`, `launch_app`, etc.) are hidden from the MCP client entirely — it never sees them unless you explicitly allow them.

The config loader checks the project-local directory (`<cwd>/.mirroir-mcp/permissions.json`) first, then the global directory (`~/.mirroir-mcp/permissions.json`). A malformed file fails closed: a server that starts with one exposes only read-only tools and opens no app, and a running one keeps the last lists it could read.

Beyond the `allow` whitelist, the config supports:

- **`deny`** — a blocklist that overrides `allow`. A tool in `deny` is refused even if it is also in `allow` (or if `allow` is `"*"`).
- **`perApp`** — per-app `allow`/`deny` rules layered on top of the global lists during exploration of a named app. A per-app `deny` blocks a globally-allowed tool; a per-app `allow` opens a globally-denied tool. Useful for locking down typing or URL opening while exploring a sensitive app.
- **`skipElements`** — texts that are never tapped, by the explorer or by a live tap (case-insensitive containment). A control that shows no text is not recognized.
- **`blockedApps`** — app names mirroir refuses to open, by any route it can check: `launch_app` (including the app Spotlight's top hit would open), `reset_app`, `measure`, `run_steps`, a tap on the app's labelled icon, `open_notification` on its banner, and `open_url` deep links. See [permissions.md](permissions.md) for the full list and what is not covered.
- **`askApps`** — app names that open only after you allow it in a window on the Mac, for one call or one session. See [Ask me first](permissions.md#ask-me-first), which also says what it does not stop.

To bypass all permission gating, pass `--dangerously-skip-permissions` (alias `--yolo`) on the command line; this exposes every tool regardless of config.

See [Permissions](permissions.md) for configuration details and examples.

## Recommendations

- **Use a separate macOS Space** for iPhone Mirroring to isolate it from your work.
- **Configure `blockedApps`** to prevent the AI from opening sensitive apps (banking, payments).
- **Start with a narrow allow list** — only enable the tools your workflow actually needs.
- **Review skills before running them** — `get_skill` shows the full skill content before execution.

# Relay

[Public mode](public-mode.md) needs an inbound port on your Mac: a public IPv4 address and a port forward. A relay removes that need. Your Mac dials out to the relay and holds one connection to it; the relay sends each client that asks for your Mac's hostname down that connection.

The relay forwards TLS as it is. The certificate and its private key, the OAuth sign-in, the approval of each application and the phone's screen stay on your Mac, and the relay sees encrypted bytes, the hostname a client asked for, and which connections signed in ([What to know](#what-to-know)). Everything [public mode](public-mode.md) says about OAuth, approval and `permissions.json` applies unchanged.

A hosted relay, relay.mirroir.dev, opens as a free beta in January 2027: sign in there with GitHub, Google or your e-mail to join the waitlist. Like any relay, it forwards each client's TLS connection as it is: the certificate and its key, the OAuth sign-in and the phone stay on your Mac, so the relay cannot read the traffic. This page covers the Mac side, which ships in mirroir-mcp.

**Status: the Mac side is built and unit-tested against the relay's wire specification. On macOS 27 the tunnel has run against a relay on the internet: enrolment with a token, an OAuth token, and MCP calls that read, opened an app and tapped on a real iPhone, before approval moved to the Mac (it used an owner key, which this version no longer has). Pairing with an account, and approving claude.ai with a code, have run against relay.mirroir.dev on macOS 27 (2026-12-16), and so has the setup below with its launchd agent (2026-12-18). The viewer through a relay and macOS 26 have not been measured.**

## What you need

- A relay and its URL, and either an account on it or a one-time enrolment token from its operator. An account holds a limited number of Macs (10 unless the operator sets another); past it, enrolment is refused. Revoke a Mac to free a place.
- A certificate on your Mac for the hostname the relay assigns you, in the same files public mode uses (`~/.mirroir-mcp/tls/`). `serve --relay --acme-agree-tos` obtains and renews it by itself ([Certificate](#certificate)); otherwise you put it there. The relay never holds it or its key.
- Nothing else: the device key is made in the Secure Enclave and never leaves it. `~/.mirroir-mcp/relay/` keeps a file only you can read, which is useless on another Mac. Pairing needs a Mac with Apple silicon or a T2 chip, the same Macs iPhone Mirroring needs. A Mac paired by an earlier version with a key in a file keeps working; `doctor` and `relay status` ask it to pair again with `--new-key`.

## Set up

```bash
mirroir-mcp relay    # installed with npx: npx -y mirroir-mcp relay
```

In a terminal, also over ssh, this opens the setup screens: it checks this Mac, pairs it with your account at relay.mirroir.dev, asks you to accept the certificate authority's terms, installs and starts the launchd agent, and shows the address to add to your agent. A step that is already done is skipped.

Once the Mac is set up, the same command opens the live panel: the iPhone, the relay and the certificate, the clients asking for access with the code each one's page wants, and the clients that have access. A client may only look at the screen until you allow it more ([how](permissions.md#what-each-connected-app-may-do)). Enter shows a client's details, and only there does `d` remove its access. Closing the panel stops nothing; while it is open it does what `auth approve` does.

The screens need a build that has them: the released binaries and Homebrew do, and a build from source does when `cargo` is installed. Without them, or with no terminal, the command prints the steps, which the rest of this page describes one by one.

## Enrol

**With an account.**

```bash
mirroir-mcp relay enroll --relay https://relay.example
```

The command shows an address on the relay, a code and a fingerprint. Open the address, sign in, type the code, and check that the page shows the same fingerprint. Without an invitation, your first sign-in asks for access, and the page says you are on the list. Once the operator approves, relay.mirroir.dev e-mails you; sign in again within 30 days. The command then shows the account the relay names and asks you to type `yes`. The relay supplies that name; your Mac cannot check it.

If the relay is busy the command waits and tries again; the code stays good. If the Mac sleeps meanwhile the code may run out: run the command again. The command opens no link, and shows nothing if the address is not on the relay you named. It needs a terminal and a relay on port 443. A Mac that is already enrolled does not pair again. A relay without accounts says so: use a token.

**With a token.**

```bash
printf '%s' '<token>' | mirroir-mcp relay enroll --relay https://relay.example --token-stdin
```

The token can also come from `--token <token>` (it ends up in your shell history) or from the `MIRROIR_RELAY_TOKEN` environment variable. It is used once and is never written to disk or to a log.

Enrolling makes this Mac's device key, proves it to the relay, and prints the hostname the relay assigned. The relay's URL and that hostname are stored in `~/.mirroir-mcp/relay/enrolment.json` (mode 0600; it holds no secret). `mirroir-mcp relay status` shows them, the device key's thumbprint, and what the tunnel last did; `mirroir-mcp doctor` checks the same.

| Option | Does |
|---|---|
| `--relay <url>` | The relay: `https`, a host and an optional port. |
| `--token <token>` / `--token-stdin` | The one-time token, as an argument or on standard input. |
| `--ca-file <path>` | PEM certificates trusted for the relay's own certificate when a private authority issued it, instead of the system roots. The file must be yours or root's, writable by nobody else, and not a symlink. Remembered for `serve`. |
| `--new-key` | Enrol with a new device key. Needed after this Mac was revoked. The old key keeps working until the relay has accepted the new one, so an enrolment that fails changes nothing. |

## Serve

```bash
mirroir-mcp serve --relay --public-url https://<assigned hostname>
```

`--relay` (or `"serveRelay": true` in `settings.json`) needs public mode, and the public URL's host must be the assigned hostname; `serve` refuses to start otherwise and says which one it expected. `--relay-ca-file <path>` (`relayCAFile`) overrides the CA file given at enrolment.

`mirroir-mcp install-agent` takes `--relay`, `--relay-ca-file` and the `--acme-*` flags below too, beside the public mode flags, and writes them into the agent.

Clients then use `https://<assigned hostname>/mcp` exactly as in public mode. The tunnel reconnects by itself, with a growing delay, and `~/.mirroir-mcp/debug.log` has one `relay` line each time it comes up, goes down or stops for good (a revoked device, a second Mac using the same key, a relay that speaks another protocol version). When the tunnel stops, `serve` keeps serving its other listeners.

A relay certificate that does not validate (expired, unknown authority, wrong name) is the one cause with its own rule, the certificate back-off. A running `serve` sends nothing to that relay, tries again every 150 to 300 seconds for as long as it runs, and brings the tunnel up by itself once the certificate validates. The log, `relay status` and `doctor` say so once when it begins and once when it ends, not at every attempt. `relay enroll` does not wait: it fails at once with the certificate error. Only the relay's own certificate is in this rule: a reset, a timeout, a relay that asks this Mac for a client certificate or rejects one, or any other TLS failure gets the ordinary growing delay.

## Certificate

```bash
mirroir-mcp serve --relay --acme-agree-tos --public-url https://<assigned hostname>
```

With `--acme-agree-tos`, `serve` gets the certificate for the assigned hostname from an ACME authority, Let's Encrypt by default, and renews it. Its key is made on the Mac and never leaves it. The authority checks that the name is yours with the `tls-alpn-01` challenge: it opens TLS to the hostname on port 443, through the relay, asking for the `acme-tls/1` protocol. The tunnel sends such a connection to a challenge listener on loopback only while an order is waiting for that check; at any other time it is refused. Every other connection goes to the public listener as before.

**What you agree to.** `--acme-agree-tos` (`"acmeAgreeTOS": true`) means you accept the terms of service the authority's directory names in its `meta.termsOfService`; for Let's Encrypt, its Subscriber Agreement at <https://letsencrypt.org/repository/>. `serve` creates the ACME account with that agreement; without the flag it orders nothing, and the `--acme-*` options alone are refused. An authority that needs an external account binding is not supported.

**In order.** `serve` brings the tunnel up first, since the authority's check comes through it. With no servable certificate yet, the public listener waits; it starts once the certificate is written. A certificate that is already there and valid is served at once. Files are written whole, key first, both mode 0600, in `--tls-cert` and `--tls-key`; the listener's file watcher picks up a renewed one.

**Renewal.** If the directory offers ACME Renewal Information (RFC 9773), `serve` renews at a random time inside the window the authority suggests; otherwise at two thirds of the certificate's lifetime. It checks at least every 12 hours.

**Limits.** Let's Encrypt allows 5 failed validations per name per hour and 5 certificates per exact set of names per week. `serve` stays under both: at most 3 failed validations per hour and 4 certificates per week for a name, and after a failure it waits 15 minutes, doubling up to 24 hours, before the next order. That history is kept in `~/.mirroir-mcp/acme/state.json`, so a restart, or launchd restarting the agent, does not reset it. It never orders in a loop.

**What it logs.** One line in `~/.mirroir-mcp/debug.log` per step: ordered, validated, issued and installed, renewal due, backing off. Never a key, a token, a nonce or a key authorization. `relay status` and `doctor` show the certificate: missing or its expiry, the next renewal, the last ACME error and when the next order may go out.

| Option | Setting | Does |
|---|---|---|
| `--acme-agree-tos` | `acmeAgreeTOS` | Accept the authority's terms and turn issuance on. Needs `--relay`. |
| `--acme-directory <url>` | `acmeDirectoryURL` | The ACME directory, `https` only. Default Let's Encrypt production; Let's Encrypt staging or a test authority such as Pebble for trials. |
| `--acme-email <address>` | `acmeContactEmail` | An address the authority may write to about the account. Default none. |
| `--acme-ca-file <path>` | `acmeCAFile` | PEM certificates trusted for the directory's own certificate, instead of the system roots, for a test authority. |

The account key is a P-256 key in the Secure Enclave, one per directory URL; `~/.mirroir-mcp/acme/<authority>/account.enclave-key` (mode 0600) holds a blob only this Mac can use. An account key an earlier version kept in `account.key` is replaced by itself: serve makes a new key, registers a new account with it, and removes the old file once the authority has accepted the account. The certificate's own key stays a 0600 file beside the certificate, and a new one is made at each renewal. `uninstall-mirroir.sh` removes `~/.mirroir-mcp/acme/`.

**Status: tested against Pebble, a test ACME authority, which validated the challenge through a relay tunnel on loopback and issued. On macOS 27 it has also obtained a Let's Encrypt certificate through relay.mirroir.dev (2026-12-16), which the launchd agent serves. A renewal and macOS 26 have not been measured.**

## Certificate watch

The relay routes this Mac's hostname, so whoever controls the relay's DNS, or holds this Mac's relay key, could get a publicly trusted certificate for that name and impersonate this Mac. Every public certificate is logged in Certificate Transparency, so `serve --relay` watches those logs for its own hostname, wildcards that cover it included.

**What it checks.** About once an hour, the first time at a random minute within an hour of `serve` starting, it asks SSLMate's [Cert Spotter](https://sslmate.com/certspotter/) API which certificates were logged for the hostname since its last check. A certificate is this Mac's when its key is one this Mac made: `serve` records the SHA-256 of each certificate key in `~/.mirroir-mcp/acme/certificate-keys.json` before the certificate request leaves the Mac, and the key of the certificate installed in `--tls-cert`. On the very first check only, certificates logged before the watch existed are excused when already expired, issued during an order this Mac recorded as issued, or for exactly this hostname and issued before the certificate installed now (the one it renewed). Anything else is foreign.

**The alarm.** A foreign certificate is recorded in `~/.mirroir-mcp/relay/certificate-watch.json`, macOS shows a notification, the debug log says so, and `serve` closes the tunnel and does not reconnect, also after a restart, until you act. Loopback and public mode without the relay keep serving. `relay status` and `doctor` show the certificate and what to do:

- **You ordered it** (another Mac or tool of yours): `mirroir-mcp relay trust-certificate <sha256-prefix>`, with the start of the SHA-256 status shows. Its key is then known, and `serve` uses the relay at its next start.
- **You do not recognise it:** someone who controls the relay's DNS or holds this Mac's relay key may be able to impersonate this Mac. Keep relay serving off, serve public mode directly if you need it, and pair again with `mirroir-mcp relay enroll --relay <url> --new-key`.

**When a check fails.** No answer, a timeout, HTTP 429 or 5xx, or a reply that does not read never stops serving: `relay status` and `doctor` say "not checked since <time>" with the reason (also when no check has finished for three hours, as when `serve --relay` is not running), and the next check comes about an hour later, later still when Cert Spotter asks for it with `Retry-After`. Its free API needs no key; `certSpotterAPIKey` gives one for a higher rate limit ([Configuration](configuration.md#relay)).

**Its limits.** It detects; it does not prevent. A certificate can be used before it shows in the logs, up to the logs' maximum merge delay (24 hours), plus the hour between checks. It relies on Cert Spotter being up and honest. Each check sends the hostname and the Mac's IP address to SSLMate. See [Security](security.md#certificate-watch).

## What to know

- **Each client keeps its own address.** The tunnel tells the public listener which address the relay saw for each client, so the per-address limits and the log count relayed clients one by one. Only the tunnel can do that: the same claim from any other connection is a refused connection.
- **The relay learns which connections signed in.** When a request on a relayed connection carries a valid OAuth access token, `serve` tells the relay so, once per connection. It never sends the token.
- **It learns nothing of who you share with.** The people you [share the iPhone with](sharing.md) come as encrypted connections like the others. `serve` tells the relay that a guest's or your own page is signed in, so that it is not closed to make room, never whose it is.
- **The public listener still binds every interface**, on `--public-port`. A relay makes the inbound port unnecessary; your firewall or router decides whether it is reachable.
- **The connection to the relay is TLS 1.3**, checked against the system roots, or against the `--ca-file` alone when one is given. There is no option to skip that check. A certificate that fails it gets no HELLO, no token and no key material.
- **One machine holds the tunnel.** When another machine attaches with this Mac's device key, the relay gives it the tunnel and this Mac stops: macOS shows a notification at once, the log and `mirroir-mcp doctor` say so, and serve does not reconnect. If it was another serve of yours, stop it and start serve again. If not, the key may be stolen: revoke this Mac on the relay's Macs page and enrol again with `--new-key`.
- **To remove it:** delete `~/.mirroir-mcp/relay/` and revoke the device on the relay's site, or ask its operator. `uninstall-mirroir.sh` removes the directory too.

# Public mode

`mirroir-mcp serve --public-url https://phone.example.com` lets a client reach the phone directly, without an SSH tunnel: claude.ai as a custom connector, or a CI job with its own credentials. It adds one HTTPS listener, on port 443 of every interface, that serves:

- `/mcp`, the same MCP endpoint as on loopback;
- `/.well-known/oauth-authorization-server`, `/.well-known/oauth-protected-resource` and `/oauth/*`: mirroir is its own OAuth 2.1 authorization server;
- `/share`, `/share/code`, `/watch` (with its files, `/watch/state` and the WebSocket `/watch/socket`) and `/owner/sharing`: the pages of people you [share the iPhone with](sharing.md), and yours to see and end it;
- with `--viewer`, the live viewer's page at `https://phone.example.com/viewer/` and its WebSocket, `/rfb`.

`/mcp` and the viewer take OAuth access tokens only. The serve token is refused there, and access tokens are refused on the loopback ports. The loopback listeners (8765, 8766, 5901) keep running as before for SSH. Native VNC (5901) stays on loopback only ([#100](https://github.com/jfarcand/mirroir-mcp/issues/100)); to reach it from another machine, use an SSH tunnel.

**Tested so far:** unit tests, and an integration test that runs the whole OAuth exchange against a real HTTPS listener on loopback with a test certificate authority. **Tested on a real iPhone** (macOS 27.2.1, iPhone XR, 2026-12-03), before approval moved to the Mac (sign-ins then used an owner key, which no longer exists): claude.ai end to end (screen reads, an app launch and a tap), and the viewer's sign-in and live screen in a real browser. **Approval with the Mac's code typed on the page has not yet run with claude.ai, in a real browser or on a phone.** **Not yet tested:** the LaunchAgent binding port 443, and macOS 26.

## What claude.ai needs

claude.ai connects from Anthropic's cloud, not from your browser or phone, so the Mac must be reachable from the internet:

- **Port 443, with no port in the URL.** claude.ai does not connect to `https://host:8443/mcp`.
- **A public IPv4 address.** The host name needs an `A` record, and every address it resolves to must be public. A host with only IPv6 addresses cannot be reached.
- **A certificate from a public authority.** Let's Encrypt works; a self-signed certificate does not.
- **No carrier-grade NAT.** If your provider gives you no public IPv4 address, a direct connection cannot work; use the [SSH route](cli.md#serve), or a [relay](relay.md), which needs no inbound port (relay.mirroir.dev opens in January 2027).

## Setup

1. **DNS.** Give a name you own, such as `phone.example.com`, an `A` record with your public IPv4 address.
2. **Router.** Forward TCP 443 to port 443 of the Mac. To use another port on the Mac, forward to that port and pass `--public-port <n>`; the URL keeps no port.
3. **Certificate.** mirroir reads `~/.mirroir-mcp/tls/fullchain.pem` and `~/.mirroir-mcp/tls/privkey.pem` (`--tls-cert`, `--tls-key` to change them). The key must be EC (P-256 or P-384), owned by you and mode 0600; RSA keys are refused. certbot runs as root, so a deploy hook copies each renewal to your user:

   ```bash
   sudo certbot certonly --key-type ecdsa -d phone.example.com \
     --deploy-hook 'install -o you -m 0644 "$RENEWED_LINEAGE/fullchain.pem" /Users/you/.mirroir-mcp/tls/fullchain.pem; install -o you -m 0600 "$RENEWED_LINEAGE/privkey.pem" /Users/you/.mirroir-mcp/tls/privkey.pem'
   ```

   With acme.sh, run as yourself, use `--install-cert` with `--key-file` and `--fullchain-file` pointing at the same two files, and check that the key is mode 0600. A running serve loads a renewed certificate within 60 seconds.
4. **Approval.** Nothing to set up. While `mirroir-mcp auth approve` waits on the Mac, it lists each application that asks, or asked in the last five minutes, with a code. You type that code on the application's page, in the browser that opened it. The page never shows a code.
5. **The agent.** `mirroir-mcp install-agent --public-url https://phone.example.com` (add `--viewer` for the viewer), then the `launchctl bootstrap` command it prints. `install-agent` creates `~/.mirroir-mcp/tls/` with mode 0700 and prints these steps for your host. `serve` refuses to start with a certificate that does not load, has expired or does not cover the host.
6. **Check.** `mirroir-mcp doctor` checks the URL, the approval socket, the certificate (covers the host, trusted, expiry), the DNS records, and a request to the public URL from the Mac. That last one cannot prove that Anthropic can reach you: many routers do not loop a request back to their own address.
7. **claude.ai.** On the Mac, run `mirroir-mcp auth approve`. Then add a custom connector with the URL `https://phone.example.com/mcp`, path included. claude.ai opens a page that asks for a code: type the code the terminal shows beside that request. It may then only look at the screen: `mirroir-mcp auth list` shows its grant id, and `mirroir-mcp auth access <grant-id> everything` lets it tap. Away from the Mac you need a shell on it (SSH). This flow has been tested with unit tests only, not yet with claude.ai, a real browser or a phone.

Public mode can also come from `settings.json` (`servePublicURL`, `servePublicPort`, `serveTLSCertificate`, `serveTLSKey`); a flag wins over its setting.

## Machine clients and CI

A job with no person at a browser uses the OAuth client-credentials grant (MCP extension `io.modelcontextprotocol/oauth-client-credentials`, which `serve` advertises in public mode):

```bash
mirroir-mcp auth client add ci    # prints client_id and client_secret, once
```

Store both as secrets of the job. It trades them for an access token, valid one hour, with no refresh token:

```bash
curl -s -u "$PHONE_CLIENT_ID:$PHONE_CLIENT_SECRET" \
  -d grant_type=client_credentials -d resource=https://phone.example.com/mcp \
  https://phone.example.com/oauth/token
```

and sends it as `Authorization: Bearer <access_token>` to `https://phone.example.com/mcp`. A machine client can reach `/mcp` only, never the viewer.

A mirroir-mcp on another Mac, such as a macOS CI runner, can do this for you: a `mirroir-remote` target in its `targets.json` names the two environment variables, and it finds the token endpoint, caches the token and asks for a new one when it is refused ([tools](tools.md#a-phone-on-another-mac)):

```json
{ "targets": { "phone": { "type": "mirroir-remote", "url": "https://phone.example.com/mcp",
  "client_id_env": "PHONE_CLIENT_ID", "client_secret_env": "PHONE_CLIENT_SECRET" } } }
```

`mirroir test`, compiled replay and `mirroir-run`'s iOS blocks drive the targets of the Mac they run on, so they do not go through a remote target.

## Clients that sign in

claude.ai and other MCP clients find the authorization server from the 401 `/mcp` answers. They identify themselves with a client metadata document (an `https` URL as `client_id`, fetched only after you approve) or register at `/oauth/register`. Either way nothing is issued until you type the code the Mac shows on the request's page. Every token is bound to one resource (`/mcp`, or the viewer's `/rfb`) and is refused for the other.

| Item | Lifetime |
|---|---|
| Authorization code | 60 seconds, once |
| Access token | 1 hour, kept in memory only (a restart makes clients refresh) |
| Refresh token | 30 days from its last use, 180 days at most from the approval; each one works once, and a reused one revokes the whole grant |

## Managing access

| Command | Effect |
|---|---|
| `mirroir-mcp auth list` | The grants: id, client, resource, created, last used, when it ends, what it may do |
| `mirroir-mcp auth access <grant-id> everything` | Let one application do all this Mac allows; `look-only` takes it back. An application you just approved may only look ([what each may do](permissions.md#what-each-connected-app-may-do)). |
| `mirroir-mcp auth revoke <grant-id>` | Withdraw one grant. Its tokens stop working and its viewer sessions close within a second. |
| `mirroir-mcp auth revoke --all` | Withdraw every grant, end every share and sign out every browser. Machine clients keep working until removed. |
| `mirroir-mcp auth approve` | Wait for an application to ask and list it with a code; type that code on its page to approve it, or `no` here to refuse. |
| `mirroir-mcp auth client list` / `remove <id>` | The registered clients; removing one stops its tokens, and closes their viewer sessions, within a second. |

The state lives in `~/.mirroir-mcp/oauth/` and, for sharing, `~/.mirroir-mcp/sharing/` (mode 0700, files 0600, no token, link or code). `uninstall-mirroir.sh` removes both and names `~/.mirroir-mcp/tls/` instead of deleting your certificate. See [Security](security.md#public-mode) for the threat model.

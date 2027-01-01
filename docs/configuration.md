# Configuration

All settings live in `settings.json` — project-local (`.mirroir-mcp/settings.json`) or global (`~/.mirroir-mcp/settings.json`). Project-local settings override global ones.

```json
{
  "screenDescriberMode": "ocr",
  "agent": "embacle",
  "visionImageWidth": 500,
  "ocrBackend": "auto",
  "keystrokeDelayUs": 20000,
  "clickHoldUs": 100000
}
```

Every setting has a corresponding environment variable (e.g. `MIRROIR_SCREEN_DESCRIBER_MODE`, `MIRROIR_KEYSTROKE_DELAY_US`). Resolution order: project-local `settings.json` → global `settings.json` → environment variable → built-in default.

`MIRROIR_SETTINGS_FILE` names a single settings file to load instead of the project-local and global ones. A path where no file exists loads no settings at all, which is how the unit tests keep a developer's settings out.

Env-var names are derived from the camelCase key by inserting `_` before every uppercase letter and screaming-snake-casing the result. This means adjacent capitals in an acronym are each split: `openAITimeoutSeconds` → `MIRROIR_OPEN_A_I_TIMEOUT_SECONDS` and `defaultAIMaxTokens` → `MIRROIR_DEFAULT_A_I_MAX_TOKENS`. A handful of keys override this with a fixed env var (e.g. `keyboardLayout` → `IPHONE_KEYBOARD_LAYOUT`, `mirroringBundleID` → `MIRROIR_BUNDLE_ID`).

## Screen Intelligence

| Setting | Default | Description |
|---------|---------|-------------|
| `screenDescriberMode` | `"ocr"` | `"ocr"` uses local OCR + YOLO. `"vision"` uses AI vision through the configured `agent` (`embacle` when none is set) |
| `agent` | `""` | AI agent name for vision mode and diagnosis (e.g. `"embacle"`, `"embacle:claude"`) |
| `agentTransport` | `"auto"` | Agent transport: `"auto"` runs an `embacle` agent whose model is a bare Copilot model id on the embedded Rust FFI when it is linked, HTTP otherwise. A `runner:model` embacle model (e.g. `embacle:claude` → `claude:sonnet`), a bare embacle-server runner name (`claude`, `copilot`, `gemini`, …, meaning that runner's default model) and every Anthropic, OpenAI and Ollama agent always use HTTP. `"http"` forces HTTP for everything |
| `visionImageWidth` | `500` | Target image width in pixels for vision API calls (screenshots are resized before sending) |
| `visionModel` | `""` | Override the model name sent in vision chat completion requests. Empty = the agent's own model. The value also decides the transport under the `agentTransport` rule |
| `ocrBackend` | `"auto"` | OCR backend: `"auto"` (Vision + YOLO when a model is installed), `"vision"` (text only) or `"yolo"` (icons only). Another value is logged and read as the default |
| `ocrRecognitionLevel` | `"accurate"` | Apple Vision OCR quality: `"accurate"` or `"fast"` |
| `ocrReadTimeoutSeconds` | `15` | How long a tool waits for one Vision read in the server's own process. Past it, or while an earlier read is still running (Vision compiling its model, or a stuck compiler service), the frame is read in a fresh process at the `"fast"` level, which reads only English, French, German, Italian, Spanish and Portuguese; `describe_screen` then says so in `_meta` (`recognition_level=fast ocr_fallback=…`). The running read is left to finish, so the next reads are `"accurate"` again |
| `ocrLanguageCorrection` | `true` | Enable language correction during OCR text recognition |
| `ocrMinImageWidth` | `600` | Minimum screenshot pixel width before OCR. Images narrower than this are upscaled before text recognition to improve detection on small zoom modes |
| `ocrLanguages` | your Mac's languages, then `en-US` | BCP-47 language codes for `VNRecognizeTextRequest.recognitionLanguages`. Unset, OCR reads your Mac's preferred languages plus English, so a Korean or Japanese Mac reads Korean or Japanese screens. Set it when the phone's language differs from the Mac's (e.g. `["ja-JP","en-US"]`). Codes are matched to the ones Vision lists (`fr` reads as `fr-FR`). Also configurable via `MIRROIR_OCR_LANGUAGES` env var (comma-separated) |
| `describeScreenOmitScreenshot` | `false` | Omit the screenshot image from `describe_screen` responses to save context window space in long automation sessions |
| `yoloModelURL` | `""` | URL to download a YOLO `.mlmodel` on first use |
| `yoloModelSHA256` | `""` | SHA-256 the downloaded model must have; required for a download |
| `yoloModelPath` | `""` | Local path to a pre-compiled `.mlmodelc` directory (overrides download) |
| `yoloConfidenceThreshold` | `0.3` | Minimum confidence for YOLO element detections (0.0–1.0) |

## Input Timing

| Setting | Default | Description |
|---------|---------|-------------|
| `keystrokeDelayUs` | `15000` | Delay between keystrokes in microseconds |
| `pasteboardSyncUs` | `1500000` | Wait after writing the Mac pasteboard before `type_text` presses Cmd+V, so Universal Clipboard can carry it to the iPhone (microseconds) |
| `pasteVerifyTimeoutUs` | `2000000` | Longest wait after Cmd+V for a pasted run to appear on screen; past it `type_text` fails instead of reporting success (microseconds) |
| `pasteVerifyPollUs` | `250000` | Gap between OCR reads while waiting for a pasted run (microseconds) |
| `pasteVerifyWindowChars` | `6` | Trailing OCR-readable characters of the entered line, ending with the pasted run, that must appear on screen to count a paste as delivered |
| `stepSettlingDelayMs` | `500` | Pause after an action for the screen to settle before it is read again: skill steps, explorer taps and swipes, app-switcher and Control Center moves (milliseconds) |
| `networkChangeTimeoutUs` | `5000000` | Longest wait after `set_network` taps a tile or switch for it to read the asked state; it is read again every `stepSettlingDelayMs` until then. Wi-Fi's tile keeps showing the network a moment while it disconnects (microseconds) |
| `clickHoldUs` | `50000` | Click hold duration in microseconds |
| `deadKeyDelayUs` | `30000` | Delay between dead-key trigger and base character for accented input (microseconds) |
| `windowGeometryRecheckUs` | `250000` | When a tap, swipe or drag point falls outside the window size just read, the window is read twice more, this long apart, before refusing: a window caught mid-animation (Mission Control, a hot corner, a move) reads at a passing size. The call goes ahead only when both reads agree and the point fits; reads that disagree are refused as a window being moved or resized (microseconds) |
| `defaultDragDurationMs` | `1000` | Default drag gesture duration in milliseconds |
| `defaultLongPressDurationMs` | `500` | Default long press duration in milliseconds |
| `defaultSwipeDurationMs` | `300` | Default swipe duration in milliseconds |

## Scroll & Swipe

| Setting | Default | Description |
|---------|---------|-------------|
| `swipeDistanceFraction` | `0.3` | Swipe distance as a fraction of window height |
| `scrollSwipeFromYFraction` | `0.56` | Scroll start Y as a fraction of window height |
| `scrollSwipeToYFraction` | `0.11` | Scroll end Y as a fraction of window height |
| `defaultScrollMaxAttempts` | `10` | Maximum scroll attempts for `scroll_to` before giving up |
| `axTreeMaxNodes` | `2000` | Most elements read from a macOS app's accessibility tree in one `describe_screen`; a larger window is cut there and reported as truncated |
| `axTreeMessagingTimeoutMs` | `1000` | Milliseconds a macOS app has to answer one accessibility request before its tree is given up as unreadable; also the limit on the hit test that asks which app a click would reach |
| `scrollEndConfirmations` | `2` | Earlier reads the current one must agree with before `scroll_to` reports the end of the content |
| `scrollRevisitDepth` | `4` | Earlier reads each read is compared with; a list at its end is not at rest on every read |
| `scrollUnchangedTextShare` | `0.6` | Share of the text in the scrolling area that must sit where it sat for two reads to agree |
| `scrollUnchangedPositionTolerance` | `4` | Points a text may move between two reads and still count as in place |
| `scrollDedupStrategy` | `"exact"` | Dedup strategy for scroll-collected elements: `"exact"`, `"levenshtein"`, `"proximity"` |
| `scrollDedupLevenshteinMax` | `3` | Maximum Levenshtein edit distance for fuzzy text dedup (used by `"levenshtein"` strategy) |
| `scrollDedupProximityPt` | `15.0` | Maximum Euclidean distance in points for coordinate proximity dedup (used by `"proximity"` strategy) |

## Listen

| Setting | Default | Description |
|---------|---------|-------------|
| `listenSilencePeak` | `0.01` | Loudest sample (0 to about 1, here about -40 dBFS) that `listen` still takes as silence |
| `listenSilentStartSeconds` | `4.0` | Seconds of silence from the start after which `listen` stops and replies that nothing is playing (a muted or paused video) |
| `listenTrailingSilenceSeconds` | `3.0` | Seconds of silence after sound after which `listen` stops and transcribes what it heard: the sound has ended |

## Viewer

| Setting | Default | Description |
|---------|---------|-------------|
| `viewer` | `false` | Run the live viewer with `mirroir-mcp serve`, as `--viewer` does |
| `viewerPort` | `8766` | Loopback port of the viewer's page and WebSocket (`--viewer-port` overrides it) |
| `vncPort` | `5901` | Loopback port for native VNC clients such as macOS Screen Sharing (`--vnc-port` overrides it) |
| `viewerDragMode` | `handback` | How a viewer press-and-drag reaches the phone: `handback` borrows the Mac's front app and pointer for the drag and gives them back after; `scroll` sends the drag as one swipe when you let go, which never touches the Mac's front app (picker wheels need `handback`). A click, keys and the scroll wheel never take the front app in either mode |
| `viewerMaxFps` | `30` | Most frames per second the live viewer's window stream captures (1 to 60) |
| `viewerVideoBitrate` | `4000000` | Average H.264 bitrate of the live viewer's video, in bits per second |

## Serve public mode

[Public mode](public-mode.md) of `mirroir-mcp serve`. Each has a flag of the same meaning, which wins over the setting.

| Setting | Default | Description |
|---------|---------|-------------|
| `servePublicURL` | `""` | The public URL, e.g. `https://phone.example.com`; set, it turns public mode on (`--public-url`) |
| `servePublicPort` | `443` | Port of the public HTTPS listener, on every interface (`--public-port`) |
| `serveTLSCertificate` | `~/.mirroir-mcp/tls/fullchain.pem` | Certificate chain the public listener serves (`--tls-cert`) |
| `serveTLSKey` | `~/.mirroir-mcp/tls/privkey.pem` | Its EC private key, owned by you and mode 0600 (`--tls-key`) |
| `servePublicHandshakeTimeoutSeconds` | `10` | Seconds a connection to the public listener has to finish its TLS handshake before it is closed |
| `servePublicIdleTimeoutSeconds` | `15` | Seconds a connection to the public listener may stay silent while its request is awaited. A request that is whole, an event stream and the viewer's socket are not idle |
| `servePublicHeadTimeoutSeconds` | `10` | Seconds a connection to the public listener has, once its handshake is done, to send its whole request head. Bytes that trickle in do not extend it |
| `servePublicMinimumBodyBytesPerSecond` | `4096` | Bytes per second a request body sent to the public listener must arrive at; a body gets five seconds plus its length at this rate |
| `servePublicMaxConnections` | `64` | Connections the public listener serves at once. When all are taken, a client from an address holding fewer takes the place of an idle connection that has not signed in; one that has is never closed for it. Otherwise one more is answered 503 |
| `servePublicMaxConnectionsPerAddress` | `8` | Connections one client party (an IPv4 address, an IPv6 /48) may hold on the public listener at once; one more is closed without an answer. Through a relay, the address is the client's, not the relay's |

## Relay

Reaching public mode through a [relay](relay.md). A hosted one, relay.mirroir.dev, opens as a free beta in January 2027 to people on its waitlist. Each has a `serve` flag of the same meaning, which wins over the setting.

| Setting | Default | Description |
|---------|---------|-------------|
| `serveRelay` | `false` | `serve` also holds a tunnel to the relay this Mac is enrolled with (`--relay`) |
| `relayCAFile` | `""` | PEM certificates trusted for the relay's own certificate when a private authority issued it, instead of the system roots (`--relay-ca-file`). Empty uses the file given at enrolment, if any |
| `certSpotterAPIKey` | `""` | An SSLMate Cert Spotter API key for the [certificate watch](relay.md#certificate-watch), sent as a bearer token for a higher rate limit. Also read from `MIRROIR_CERT_SPOTTER_API_KEY`. Empty uses the free API. Never logged: the configuration logged at startup shows only whether it is set |
| `acmeAgreeTOS` | `false` | Accept the ACME authority's terms of service (its directory's `meta.termsOfService`) and let `serve --relay` obtain and renew the hostname's certificate (`--acme-agree-tos`). See [Relay](relay.md#certificate) |
| `acmeDirectoryURL` | `https://acme-v02.api.letsencrypt.org/directory` | The ACME directory certificates are ordered from, `https` only (`--acme-directory`). Let's Encrypt production by default |
| `acmeContactEmail` | `""` | An email address the authority may write to about the account (`--acme-email`). Empty sends none |
| `acmeCAFile` | `""` | PEM certificates trusted for the ACME directory's own certificate, instead of the system roots, for a test authority such as Pebble (`--acme-ca-file`) |

## Exploration

| Setting | Default | Description |
|---------|---------|-------------|
| `explorationMaxDepth` | `6` | Maximum BFS depth: screens at this depth or deeper are not queued |
| `explorationMaxScreens` | `30` | Maximum distinct screens before stopping exploration |
| `explorationMaxTimeSeconds` | `300` | Maximum wall-clock seconds before stopping exploration |
| `componentDetection` | `"llm_first_screen"` | Component detection mode: `"heuristic"`, `"llm_first_screen"`, `"llm_every_screen"`, `"llm_fallback"` |
| `calibrationStrict` | `false` | Fail exploration if too many elements are unclassified after calibration |
| `calibrationUnclassifiedThreshold` | `0.5` | Maximum fraction of unclassified content elements (0.0–1.0) before calibration fails |
| `compiledTapArrivalMinTexts` | `3` | Fewest multi-character structural texts the screen a coordinate-only (icon) tap leads to must hold. `record_step` refuses a barer destination and replay fails it, since such a screen cannot prove the tap worked |
| `compiledTapPositionTolerance` | `5.0` | Points (per axis) a labeled compiled tap's element may sit from its recorded position and still be tapped there; farther away, replay taps the element where OCR finds it now. An element OCR cannot find fails the step |

## Keyboard Layout

| Setting | Default | Description |
|---------|---------|-------------|
| `keyboardLayout` | `""` | iPhone hardware-keyboard layout; `type_text` presses the key that types each character on it (e.g. `"Canadian-CSA"`, `"French"`, `"SwissGerman"`); the name macOS shows (`"Swiss German"`) works too. Empty or `"US"` = US QWERTY. A name no macOS layout answers to is left out, and `check_health` fails on it. A list (`["Canadian-CSA", "US"]`) for iPhones with different keyboards on one Mac: see [limitations](limitations.md#iphones-with-different-keyboards-on-one-mac). `IPHONE_KEYBOARD_LAYOUT` takes a comma-separated list |

## App Identity

| Setting | Default | Env Var | Description |
|---------|---------|---------|-------------|
| `mirroringBundleID` | `"com.apple.ScreenContinuity"` | `MIRROIR_BUNDLE_ID` | Bundle ID of the window to target. Override to point at a stand-in app (e.g. FakeMirroring) for local/CI runs |
| `notificationCenterBundleID` | `"com.apple.notificationcenterui"` | `MIRROIR_NOTIFICATION_CENTER_BUNDLE_ID` | App that draws notification banners: a click waits while one covers the target, and `notifications` reads the banners from its Accessibility tree |
| `iphoneNotificationStore` | `~/Library/Group Containers/group.com.apple.UserNotifications/Library/UserNotifications/Remote/default` | `MIRROIR_IPHONE_NOTIFICATION_STORE` | Folder where macOS keeps the iPhone's delivered notifications; a banner is listed only when its text is here |
| `keepDisplayAwake` | `true` | `MIRROIR_KEEP_DISPLAY_AWAKE` | Keep the Mac's display awake (the assertion `caffeinate -d` holds: no display sleep, no screen saver) while a tool call, a `test`, `compile` or `record` run, or a screen recording is active. Synthetic input does not reset the idle timer, so without it the screen saver covers the mirror mid-run. Nothing is held between tool calls (run `caffeinate -d` for a run of many short calls), and a lock you trigger still wins |
| `windowInput` | `"auto"` | `MIRROIR_WINDOW_INPUT` | How taps, keys and swipes reach iPhone Mirroring. `auto` sends them to its window, so your front app stays in front (a swipe also goes to the window while another app is in front; when a swipe moves nothing, the retry goes through HID, taking the front app for the gesture and handing it back), on the macOS versions that was measured on (through macOS 27.2), and uses HID input, which brings iPhone Mirroring to the front, on later ones. `on` and `off` force the window path or HID input. `mirroir-mcp doctor` shows the path in use |
| `debugLogging` | `false` | `MIRROIR_DEBUG` | Verbose logging, as `--debug` turns on. The Claude extension's **Debug logging** option sets the variable |
| `grantPollUs` | `2000000` | `MIRROIR_GRANT_POLL_US` | How often `mirroir doctor --fix` starts a new process to see whether a permission is on |
| `grantWaitUs` | `300000000` | `MIRROIR_GRANT_WAIT_US` | How long `mirroir doctor --fix` waits for each permission before moving on |
| `activityLog` | `true` | `MIRROIR_ACTIVITY_LOG` | Record every tool call in `~/.mirroir-mcp/activity/<date>.jsonl`: time, tool, argument names, outcome, duration and server pid. Argument values (typed text, URLs, coordinates, the target name) and screen content are never written |
| `activityLogRetentionDays` | `14` | `MIRROIR_ACTIVITY_LOG_RETENTION_DAYS` | Days of activity log kept; older days' files are deleted |
| `debugLogMaxBytes` | `10485760` | `MIRROIR_DEBUG_LOG_MAX_BYTES` | Size of `~/.mirroir-mcp/debug.log`, in bytes, past which a starting server moves it to `debug.log.1`. The log is never truncated |
| `updateCheck` | `true` | `MIRROIR_UPDATE_CHECK` | Ask the npm registry, at most once a day (two-second timeout, answer cached in `~/.mirroir-mcp/update-check.json`), whether a newer mirroir-mcp is published; `status` and `check_health` then say so. `mirroir doctor`, each time it runs, and **Check for updates** in the menu bar app ask the registry then, so they never repeat a day-old answer. Nothing else is sent. `false` turns it off |
| `macSpotlightLaunch` | `false` | `MIRROIR_MAC_SPOTLIGHT_LAUNCH` | `true` makes `launch_app` on iPhone Mirroring first open the app from the Mac's Spotlight "From iPhone" row (macOS 27), showing the Spotlight panel and clicking on the Mac. `macSpotlightResultsTimeoutUs` (3000000) bounds the wait for that row and `macSpotlightOpenTimeoutUs` (5000000) the wait for the iPhone screen to change after the click. A launch with no such row (Apple's own apps, a name a Mac app also has) takes 2–6 s longer before the iPhone's Spotlight runs |

## AI Provider Timeouts

| Setting | Default | Description |
|---------|---------|-------------|
| `openAITimeoutSeconds` | `30` | Timeout for OpenAI API requests |
| `anthropicTimeoutSeconds` | derived (`450`) | Timeout for one Anthropic API request. Requests are non-streaming, so the deadline must cover a reply that uses the request's whole `max_tokens` budget. Unset, it is derived from the `max_tokens` the request sends (`anthropicMaxTokens` for the built-in agents, a profile's own `max_tokens` otherwise) at the Anthropic SDKs' planning rate of 128000 output tokens per hour: 16000 tokens -> 450 s, never below 30 s and never above 600 s. 600 s is the SDKs' ~10-minute non-streaming limit, past which an idle connection is dropped, so a budget above ~21000 tokens is unsupported: it needs streaming, which mirroir does not use. Set it only to pin a fixed deadline for every Anthropic request |
| `ollamaTimeoutSeconds` | `120` | Timeout for Ollama API requests |
| `embacleTimeoutSeconds` | `60` | Timeout for embacle FFI/API requests |
| `commandTimeoutSeconds` | `60` | Timeout for command-based AI agent processes |
| `defaultAIMaxTokens` | `1024` | Maximum tokens for AI model responses |
| `anthropicMaxTokens` | `16000` | Maximum tokens for the built-in Anthropic agents (and Anthropic YAML profiles without `max_tokens`). Higher than `defaultAIMaxTokens` so a Claude model that thinks before it answers is not cut off |
| `visionMaxTokens` | `8192` | Maximum tokens for vision chat-completion responses. Higher than `defaultAIMaxTokens` because home screens with 20+ elements need more output room |

## System Prompts

The AI system prompts are built into the binary. To replace one, drop a same-named Markdown file into a prompt directory. The file is read on every call, so an override takes effect immediately:

| File | Replaces |
|------|----------|
| `diagnosis.md` | The failure-diagnosis prompt sent with `mirroir test --agent` |
| `screen-describe.md` | The vision prompt used by AI vision mode (`describe_screen` via embacle). Keep its output contract: a JSON array of objects with `label`, `x`, `y`, and `type` |

Prompt directories are searched in order, and the first non-empty file wins:

1. `<cwd>/.mirroir-mcp/prompts/` (project-local)
2. `~/.mirroir-mcp/prompts/` (global)
3. The built-in prompt

An agent profile's `system_prompt` key takes precedence over `diagnosis.md` for that agent.

An override replaces the built-in prompt completely, so it also hides every later improvement to it. Older `mirroir.sh` installs copied both `diagnosis.md` and `screen-describe.md` into `~/.mirroir-mcp/prompts/`; unless you edited a copy yourself, delete it so the built-in prompt takes effect. `mirroir doctor` lists each active override file by path.

## Patterns

Patterns are not configured via `settings.json` — they are file-based. See [Patterns & Skills](components.md) for:

- **Element patterns** (`patterns/elements/`) — row-level UI recognition definitions
- **Screen patterns** (`patterns/screens/`) — archetype recipes matching element compositions to navigation models
- **App patterns** (`patterns/apps/`) — APP.md files with `archetype`, obstacles, skip lists, and credentials

Element patterns are discovered from both the project-local `.mirroir-mcp/skills/patterns/elements/` and the home `~/.mirroir-mcp/skills/patterns/elements/` directories, so a `git clone … ~/.mirroir-mcp/skills` install is picked up automatically. The MCP home directory `.mirroir-mcp/` is distinct from the runner consumer dotfile `.mirroir/`.

## Advanced Tuning

Additional low-level tuning constants (icon detection, scroll deduplication, tap point calculation, grid overlay) are available in [`TimingConstants.swift`](../Sources/HelperLib/TimingConstants.swift) and [`EnvConfigFeatures.swift`](../Sources/HelperLib/EnvConfigFeatures.swift).

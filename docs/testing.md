# Testing

How iPhone Mirroir MCP achieves reliable CI testing without a physical iPhone.

## The Problem

iPhone Mirroir MCP controls a real iPhone through macOS iPhone Mirroring — an app that streams the iPhone display and forwards touch/keyboard input over AirPlay + Bluetooth LE. Every core feature (screenshots, OCR, tap, swipe, menu traversal) depends on a live mirroring session with a physical device.

CI runners have no iPhones. Testing the install-and-run path without hardware requires a different approach.

## The Solution: FakeMirroring

`FakeMirroring` is a lightweight macOS app that stands in for iPhone Mirroring during CI. It provides the same macOS API surface the MCP server depends on:

| API Surface | iPhone Mirroring | FakeMirroring |
|-------------|-----------------|---------------|
| `NSWorkspace.runningApplications` (process discovery) | `com.apple.ScreenContinuity` | `com.jfarcand.FakeMirroring` |
| `AXUIElement` main window | 410×898pt mirrored display | 410×898pt NSWindow |
| `CGWindowListCopyWindowInfo` (window ID) | Continuity compositor window | Standard NSWindow |
| `screencapture -l <windowID>` | iPhone screen pixels | Dark background with text labels |
| Vision OCR (`VNRecognizeTextRequest`) | Real iOS UI text | Rendered labels from the loaded `## Simulator` scene, e.g. "Settings", "General", "9:41" |
| AX menu bar traversal | View > Home Screen, Spotlight, App Switcher | View > Home Screen, Spotlight, App Switcher |

FakeMirroring is **not a mock** — it is a real macOS app exercising real macOS APIs. The MCP server calls the same `AXUIElement`, `CGWindowList`, `screencapture`, and Vision APIs it would use against iPhone Mirroring. The only difference is which process those APIs target.

### APP.md-Driven Multi-App Simulator

FakeMirroring is not a static screen renderer. At startup it scans the configured skills directory for `APP.md` files and loads every one that declares a `## Simulator` block into an `AppPack`. The `AppRegistry` holds all loaded packs, tracks which is foreground, and brokers Spotlight launches and force-quits — so the same binary can simulate Settings, Safari, or any other app whose APP.md ships a simulator spec. App Switcher renders launched-but-not-quit packs as cards.

A `## Simulator` block in APP.md is parsed by `SimulatorSpecParser` into a typed `SimulatorSpec` — a declarative scene graph of every screen, element, and obstacle the simulator reproduces. Tapping an element follows the scene's navigation edges, so BFS exploration tests drive a realistic multi-screen app, not a fixed home grid. There is no legacy hardcoded scenario layer (no `Scenarios.swift`, `FakeScenario` enum, or `NavigationMap`); behaviour comes entirely from APP.md.

**Ref:** `Sources/FakeMirroring/AppRegistry.swift`, `Sources/FakeMirroring/AppPack.swift`, `Sources/HelperLib/SimulatorSpec.swift`, `Sources/HelperLib/SimulatorSpecParser.swift`

### How Targeting Works

The MCP server discovers the mirroring app by bundle ID. One environment variable controls this:

```
MIRROIR_BUNDLE_ID=com.jfarcand.FakeMirroring
```

When unset, it defaults to `com.apple.ScreenContinuity` — the real app. This is the same `EnvConfig` system used for all runtime configuration (timing constants, keyboard parameters, etc.), so there is no test-only code path in production.

**Ref:** `Sources/HelperLib/EnvConfig.swift`

### What FakeMirroring Renders

What appears on screen depends on which `## Simulator` scene is foreground. The integration tests reset to the Settings app's cold-launch scene (see `IntegrationTestHelper.resetScenario(..., to: "Settings")`), whose root screen renders a settings-style list:

```
┌──────────────────────────────────────────┐
│                 FakeMirroring            │  ← title bar
├──────────────────────────────────────────┤
│                  9:41                    │  ← status bar text
│                                          │
│   Settings                               │  ← screen title
│                                          │
│   General                              > │  ← row label + chevron
│   Display & Brightness                 > │
│   Privacy & Security                   > │
│                                          │
│              (dark background)           │
│                                          │
└──────────────────────────────────────────┘
  410pt × 898pt, white text on dark bg
```

Element labels, rows, and navigation come from the loaded `SimulatorSpec`; the renderer draws whatever scene the foreground `AppPack` declares. Row labels are rendered at 18pt regular weight on a dark background — high enough contrast for reliable Vision OCR detection across macOS versions.

**Ref:** `Sources/FakeMirroring/main.swift`, `Sources/FakeMirroring/SceneRenderer.swift`

### App Bundle Packaging

FakeMirroring is built as a Swift executable, then packaged into a `.app` bundle with a proper `Info.plist` so macOS registers its bundle ID:

```bash
swift build -c release --product FakeMirroring
./scripts/package-fake-app.sh
open .build/release/FakeMirroring.app
```

The packaging script creates the standard `Contents/MacOS/` + `Contents/Info.plist` structure and verifies the bundle ID matches `com.jfarcand.FakeMirroring`.

**Ref:** `scripts/package-fake-app.sh`, `Resources/FakeMirroring/Info.plist`

## Test Tiers

### Unit Tests (`scripts/unit-tests.sh`)

Run without any external dependencies, and without the developer's own configuration: the script points the home directory at a throwaway folder and loads no `settings.json`, so `~/.mirroir-mcp` and a project-local settings file cannot change a result. It makes one pass per test runner (`xctest`, then `swift-testing`), because the two deadlock in one invocation; anything after the runner name goes to `swift test`. With no options, the XCTest pass runs one `xctest` process per test class, as many at once as the Mac has cores; the swift-testing pass runs serially. Three test targets:

| Target | Tests | What It Validates |
|--------|-------|-------------------|
| `HelperLibTests` | Key maps, layout mapper, permission policy, tap point calculator, grid overlay, MCP protocol types | Shared library logic |
| `MCPServerTests` | JSON-RPC dispatch, tool registration, permission enforcement, protocol negotiation, edge classification, vision describer mode resolution, embacle FFI integration | MCP server behavior using protocol-based test doubles |
| `TestRunnerTests` | Skill parsing, step execution, element matching, recording → scenario, event classification, JUnit/console reporters | Test runner (`mirroir test`) and recorder (`mirroir record`) |

Unit tests use **protocol-based dependency injection** — protocols (`WindowBridging`/`MenuActionCapable`, `InputProviding`, `ScreenCapturing`, `ScreenRecording`, `ScreenDescribing`, `ExplorationStrategy`, `ComponentClassifying`) have stub implementations for test isolation. See `Tests/MCPServerTests/TestDoubles.swift`.

### Integration Tests (`swift test --filter IntegrationTests`)

All require FakeMirroring to be running. The filter runs the entire `IntegrationTests` target — roughly 80 test functions across 14+ files, not just the FakeMirroring smoke tests. They exercise real macOS APIs end-to-end against the simulator:

| Suite | What It Validates |
|-------|-------------------|
| `FakeMirroringIntegrationTests` | Process discovery, AX window access, screencapture, OCR, orientation, menu traversal (smoke tests, below) |
| `BFSExplorationIntegrationTests` | BFS exploration drives the simulator's scene graph and backtracks correctly |
| `GenerateSkillIntegrationTests` | `generate_skill` explore loop produces SKILL.md output against a loaded AppPack |
| `ComponentE2ETests` | Component classification and calibration against rendered scenes |
| `CompiledSkillIntegrationTests`, `CompiledTapFlowTests`, `ReplayReliabilityTests` | Compiled-skill replay, OCR-verified tap, and reliability |
| `TapNavigationTests`, `CoordinateStabilityTests`, `InputPipelineTests` | Tap navigation, coordinate stability, and the input pipeline |
| `AssertIntegrityTests`, `ExplorationCoverageTests`, `DiagnosisValueTests` | Assertion semantics, exploration coverage, and diagnosis values |

The FakeMirroring smoke tests within `FakeMirroringIntegrationTests` are the foundation the rest build on:

| Test | What It Validates |
|------|-------------------|
| `testFindProcess` | `NSWorkspace.runningApplications` finds FakeMirroring by bundle ID |
| `testGetWindowInfo` | `AXUIElement` retrieves window position, size (410×898pt), and `CGWindowID` |
| `testGetState` | AX child-count heuristic correctly reports `.connected` for empty content view |
| `testGetOrientation` | Window dimensions → `.portrait` orientation detection |
| `testTriggerMenuAction` | AX menu bar traversal: View > Spotlight succeeds |
| `testCaptureBase64` | `screencapture -l <windowID>` produces valid PNG (base64 prefix check) |
| `testDescribeScreen` | Vision OCR detects "settings", "general", "9:41" in the captured screenshot |
| `testOCRCoordinateAccuracy` | All OCR tap coordinates fall within window bounds with ≥0.5 confidence |

Because the broader suites drive the APP.md scene graph, CI must clone `mirroir-skills` as a sibling and symlink it into `.mirroir-mcp/skills` so FakeMirroring loads the Settings (and other) AppPacks — without it every integration test lands on an empty screen.

**Ref:** `Tests/IntegrationTests/FakeMirroringIntegrationTests.swift`, `Tests/IntegrationTests/`

### End-to-End MCP Tests (CI workflow)

Exercise the **installed binary** via JSON-RPC over stdio:

```bash
# MCP initialize — verifies server starts and responds
echo '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' \
  | .build/release/mirroir-mcp 2>/dev/null \
  | python3 -c "..." # assert serverInfo.name == 'mirroir-mcp'

# MCP tools/call screenshot — verifies full pipeline (binary → AX → screencapture → base64)
printf '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}\n...' \
  | .build/release/mirroir-mcp --dangerously-skip-permissions 2>/dev/null \
  | python3 -c "..." # assert response contains image content block
```

These tests prove the installed binary (from any install path) can discover FakeMirroring, capture its window, and return a valid screenshot through the MCP protocol.

### mirroir-run → mirroir-mcp (CI workflow)

The `Build` workflow's macOS job, with FakeMirroring already running, also installs the Rust
toolchain, builds `mirroir-run`, and runs `crates/mirroir-run/samples/ios-fixture` with `MIRROIR_MCP_BIN`
pointing at the release `mirroir-mcp`. The scenario is one `target: { kind: ios }` block plus a
`cross_surface:` step that compares the block's live OCR capture against committed expected
text. The step fails unless the log shows the hand-off to mirroir-mcp, the capture being
written, the pairwise comparison, and `verdict=pass`, so a skipped block cannot pass as green.
It also requires mirroir-mcp's `capture: sck=N fallback=0` summary (N ≥ 1): a capture that fell
back to the `screencapture` CLI fails the lane. The step is bounded by `timeout-minutes`, and
mirroir-run itself kills a block that outlives the budget its steps earn.
It is the one lane where the Swift and Rust sides of that boundary run together; the report
format itself is also pinned by `PlaywrightReportWriterTests` against the fixture the runner's
ingest tests read. See [Web and iOS in one scenario](web-and-ios.md).

Two more steps hold the emitter to the runner. The first pipes JSON-RPC into the release
`mirroir-mcp` to run `generate_skill(action: "explore", app_name: "Clock", emit: true)` against
the Clock pack on FakeMirroring, writing into a scratch consumer repo under `$RUNNER_TEMP`. The
budget is small (depth 2, 4 screens, 120 s), the seed is fixed, and
`MIRROIR_COMPONENT_DETECTION=heuristic`, `MIRROIR_AGENT_TRANSPORT=http` and
`MIRROIR_SCREEN_DESCRIBER_MODE=ocr` keep models out of the walk. It fails on an error result, a
result with no emitted `.mirroir/` leg, a tree with no `tap:` step, or a flow that does not open
`reset_app: "Clock"` then `launch: "Clock"` — that pair, not the lane, returns Clock to its root
before each replay. It also confirms no server of that binary is still holding
ScreenCaptureKit's per-binary slot. The second runs `mirroir-run --sample` on the emitted
`apps/clock/`. It requires the hand-off, `verdict=pass` and `capture: sck=N fallback=0`, plus
one mirroir-mcp `Steps — PASSED: N, FAILED: 0, NOT EVALUATED: 0, SKIPPED: 0` summary per
scenario, with the PASSED counts summing to the emitted step count (the opening `target:` and
`reset_app:` included, since mirroir-mcp executes both; the own-app reset needs no
`--confirm-destructive`). It also checks that the rendered `ios-block.yaml` files carried a
`reset_app:`, a `tap:` and a `wait_for:` across the bridge. The emitted tree and both logs are
uploaded as the `clock-emit-contract` artifact.

## Capturing the Mirroring Window

Whether a session is live or blocked is read from the iPhone Mirroring window's Accessibility tree: "iPhone in Use", "Timed Out", "Connection Paused", a Touch ID sheet. None of these screens can be produced on demand in a test run, so the tests replay captures of the real window:

```bash
mirroir-mcp ax-capture connection-interrupted --out Tests/Fixtures/mirroring-ax/macos-26.5-en
```

The command is read-only. It writes `<name>.axwindow.json`: the exact tree the session-state check reads, tagged with the macOS version and build, the app's version, and the Mac's language (with the app's strings in that language, so a French capture replays on an English CI runner). It also records what the binary made of the window, a state and a move. `--watch <seconds>` writes one numbered file per distinct window, for screens that pass too fast to catch by hand.

Before committing a capture:

1. **Compare the printed state and move with what was on screen.** They are written by the code under test, so a capture is only evidence when a person confirmed it.
2. **Read the printed labels.** The repository is public, and some screens name the iPhone: replace the name with `iPhone` in the file.
3. **File it under `macos-<major.minor>-<language>/`.** `AXWindowCaptureCorpusTests` checks the folder against the tags inside the file, and replays every capture through the state check and the block classifier.
4. **Delete the hand-built twin** in `Tests/MCPServerTests/InterstitialFixtures.swift`, if the screen had one. Only screens nobody has captured yet stay built by hand.

## CI Workflow: `installers.yml`

Three parallel jobs test each installation method end-to-end on `macos-15` runners. Each job installs the embacle FFI dependency (`brew install embacle-ffi`, symlink `libembacle.a`), clones `mirroir-skills` as a sibling and symlinks it into `.mirroir-mcp/skills` so FakeMirroring has AppPacks to load, then runs the full `IntegrationTests` target. After building, the workflow verifies the FFI is statically linked (`nm .build/release/mirroir-mcp | grep embacle_init`), and the relay terminal app too (`mirroir_relay_tui_draw`).

### Job 1: `source-install` — mirroir.sh

Tests the one-line installer script that users run after cloning.

```
install embacle-ffi → clone+symlink mirroir-skills →
  ./mirroir.sh → verify embacle FFI linked → build FakeMirroring → launch →
  swift test --filter IntegrationTests →
  MCP initialize → MCP tools/call screenshot
```

### Job 2: `homebrew-install` — Local Homebrew formula

Tests the Homebrew installation path using a local tap.

```
install embacle-ffi → clone+symlink mirroir-skills →
  git archive tarball → brew tap-new local/test →
  generate formula with file:// URL (depends_on embacle-ffi) → brew install local/test/mirroir-mcp →
  build FakeMirroring → launch →
  swift test --filter IntegrationTests →
  MCP initialize → MCP tools/call screenshot
```

### Job 3: `npx-install` — NPM package

Tests the npm/npx installation path.

```
install embacle-ffi → clone+symlink mirroir-skills →
  swift build → stage binary into npm/bin/ →
  build FakeMirroring → launch →
  swift test --filter IntegrationTests →
  MCP initialize → MCP tools/call screenshot
```

### What Each Job Proves

| Checkpoint | source-install | homebrew-install | npx-install |
|-----------|---------------|-----------------|-------------|
| Binary builds from source | `mirroir.sh` | Homebrew formula `swift build` | Direct `swift build` |
| embacle FFI statically linked | `nm … grep embacle_init` | `nm … grep embacle_init` | `nm … grep embacle_init` |
| Relay terminal app linked | `nm … grep mirroir_relay_tui_draw` | `nm … grep mirroir_relay_tui_draw` | `nm … grep mirroir_relay_tui_draw` |
| Binary location correct | `.build/release/` | `/opt/homebrew/bin/` | `npm/bin/` |
| Process discovery works | Integration test | Integration test | Integration test |
| AX window access works | Integration test | Integration test | Integration test |
| Screenshot capture works | Integration test + MCP | Integration test + MCP | Integration test + MCP |
| OCR pipeline works | Integration test | Integration test | Integration test |
| MCP protocol correct | MCP initialize + screenshot | MCP initialize + screenshot | MCP initialize + screenshot |

## Running Locally

To run the same tests CI runs:

```bash
# 1. Build and launch FakeMirroring
swift build -c release --product FakeMirroring
./scripts/package-fake-app.sh
open .build/release/FakeMirroring.app

# 2. Run integration tests
MIRROIR_BUNDLE_ID=com.jfarcand.FakeMirroring \
swift test --filter IntegrationTests
```

FakeMirroring needs APP.md AppPacks to render scenes. It auto-discovers a `mirroir-skills/patterns/apps` directory sibling to the workspace, or you can point it explicitly:

```bash
MIRROIR_SKILLS_PATH=/path/to/mirroir-skills/patterns/apps \
open .build/release/FakeMirroring.app
```

Without a skills directory the simulator loads no packs and integration tests land on an empty screen.

## Design Rationale

**Why FakeMirroring and not an app-UI test target?** The suite tests a CLI driving a third-party macOS window through Accessibility, CGWindow and Vision, which an app-UI test target does not exercise.

**Why not mock the APIs?** Mocking `AXUIElement`, `CGWindowListCopyWindowInfo`, and `VNRecognizeTextRequest` would test the mock, not the integration. FakeMirroring exercises the real API call chain — if Apple changes how `AXUIElementCopyAttributeValue` works in a new macOS version, the tests catch it.

**Why environment variables instead of a protocol?** The target app identity is a process-level concern, not a per-call concern. Every subsystem (`MirroringBridge`, `ScreenCapture`, `ScreenDescriber`) needs to agree on which app to target. Environment variables set once at process startup are simpler than threading a configuration object through every initializer.

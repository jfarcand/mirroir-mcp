# mirroir-mcp

**An MCP server that drives a real iPhone through macOS iPhone Mirroring**: tap, swipe, type,
read the screen by OCR, and record and replay skills. A Swift package (the MCP server and its
CLI, `Sources/`), a Rust scenario runner (`crates/mirroir-run/`, mirroir-run), the npm installer (`npm/`)
and the website (`website/`). See [README.md](README.md) and [CONTRIBUTING.md](CONTRIBUTING.md).

## Project map

- `Sources/` — Swift targets: the `mirroir-mcp` server and CLI, `HelperLib` (types shared with
  the tests), `FakeMirroring` (the stand-in for the iPhone that CI drives).
- `Tests/` — XCTest and swift-testing suites, run by `scripts/unit-tests.sh`.
- `crates/` — the Cargo workspace members (`crates/mirroir-run/`, which replays scenarios on Linux
  CI); the workspace manifest, `Cargo.lock` and the Rust toolchain files sit at the repo root.
- `.asyncio/` — git submodule of the public `Async-IO/build-config`: the shared hooks, the
  validation and the limitation-register gates (`.asyncio/vendor/llm-registre`).

This is the public floor. The maintainer's rules, skills and subagents live in the private
`Async-IO/savoir`, cloned (git-ignored) at `.savoir/`, imported at the end of this file;
`.claude/skills` and `.claude/agents` point into it. An outside contributor works under this
floor and CONTRIBUTING.md alone.

## Before anything else

No `PRIVATE-RULES-LOADED:` line in your context means the private rules did not load (no
clone, or one made after this session started: imports load before hooks). If you have access
to `Async-IO/savoir`, get them, then read and follow them as if they were this file:

```bash
git submodule update --init --recursive    # .asyncio carries savoir.sh
bash .asyncio/ci/savoir.sh sync            # clones or refreshes .savoir/
```

Then read `.savoir/mirroir-mcp/AGENTS.md`. On the web, attach `Async-IO/savoir` too: `savoir.sh`
clones the attached `../savoir`. If that fails, tell the user and work under this floor.

## Rules that always hold

- Never `--no-verify`: the hooks enforce the commit format, the headers and the register gates.
- No AI attribution in commit messages, pull request bodies or code comments.
- Never rewrite commit authorship; keep the configured git identity.
- Never commit a secret, token or credential: they live in the git-ignored `.envrc`.

## Which Keyboard Shortcuts Reach iOS

Key events DO reach iOS through mirroring. What decides the outcome is whether
the focused iOS app implements that shortcut — not whether the keystroke arrives.
Do not assume "keyboard never works"; assume "only shortcuts iOS itself defines
work", and verify on the device.

**Verified working** (on-device, 2026-08-31, in a focused text field):
- `Cmd+A` select all, `Cmd+C` copy, `Cmd+V` paste — a full
  type → Cmd+A → Cmd+C → Cmd+A → delete → Cmd+V round-trip restores the text.
- `Cmd+L` selects Safari's address bar — `open_url` has always depended on this.

These are the standard iOS text-editing and Safari shortcuts. `type_text` RELIES
on `Cmd+V`: characters with no keycode (CJK, emoji) are routed through the
clipboard, because CGEvent cannot drive an input method — see the next
paragraph for the failure mode that comes with it.

**Universal Clipboard is the fragile part, not the keystroke.** `Cmd+V` pastes the
*iPhone's* clipboard. Getting the Mac's pasteboard onto the phone is Continuity:
Handoff on both ends, Bluetooth + Wi-Fi, same iCloud account. With it off, the
paste silently produces nothing; worse, the sync is asynchronous, so a paste
issued too soon pastes the device's PREVIOUS clipboard value and looks like it
worked. `type_text` types every character it has a key for, pastes only the runs it has
no key for, and OCR-confirms each paste on screen before the next clipboard
write; a paste it cannot see (or cannot read back, like emoji) fails the call.

The other direction, phone to Mac, carries `read_clipboard`: Cmd+C on the phone reaches
the Mac's pasteboard about a second later, marked `com.apple.is-remote-clipboard`
(measured on the XR, 2026-11-28: a Safari text field and Calculator's Copy). A text
field's copy is UTF-8 plain text; Calculator's is `public.plain-text` only. Spotlight's
field never sends its copy to the Mac.

**Back navigation.** `press_key(key: "[", modifiers: ["command"])`
does NOT navigate back: `Cmd+[` is a macOS convention that iOS apps do not
implement, so the event arrives and nothing handles it. Back navigation is
OCR-detecting the "<" chevron in the top 15% of the screen and tapping it. The
explorers use `tapBackButton()`; desktop targets, which DO implement `Cmd+[`,
use it via `DesktopAppStrategy`.

**Gestures** remain the way to drive app UI: tap, swipe, drag, long press,
double tap, and `type_text` (which needs a focused text field on the iPhone).

**Not yet verified**: the shortcuts above were confirmed in system UI (Spotlight)
and, for `Cmd+L`, in Safari. Behaviour inside an arbitrary third-party app has
not been measured — if you depend on a shortcut there, test it first.

---

## MCP Restart After Code Changes

After modifying any Swift source files, the running MCP server still uses the **old binary**. Ask the user to run `/mcp` to restart the server before testing with MCP tools (`generate_skill`, `tap`, `describe_screen`, etc.). Without a restart, your code changes have no effect on MCP tool behavior.

---

## Sibling Repositories

This project has companion repos on the same machine. Reference them when needed:

| Repo | Local Path | Purpose |
|------|-----------|---------|
| [mirroir-skills](https://github.com/jfarcand/mirroir-skills) | `../mirroir-skills` | Community patterns and skills in Markdown — `patterns/` (`elements/`, `screens/` `*.recipe.md`, `apps/<app>/APP.md`) and `skills/` (`apps/`, `workflows/`, `testing/`, `ci/`) — plus `legacy/` holding the old YAML skills |

A compiled skill is a `.compiled.json` written next to its source (`check-about.md` →
`check-about.compiled.json`); the skills repo tracks none.

## Setup After Clone

```bash
git submodule update --init --recursive   # .asyncio: hooks, validation, the llm-registre gates
bash .asyncio/ci/bootstrap-repo.sh        # core.hooksPath=.asyncio/hooks, submodule.recurse, .savoir/ sync
brew install ripgrep                      # required by the register gates
```

The shared hooks in `.asyncio/hooks/` check every commit (conventional format, license and
ABOUTME headers, secrets) and run this repo's own checks after them. The limitation-register
gates ([llm-registre](https://github.com/dravr-ai/llm-registre)) run at pre-push and in CI;
`registre.toml` at the repo root configures them (private tracker, scanned extensions,
`scan_dirs`, 500-line cap, inline clippy allow-list).

## Package Manager: Swift Package Manager

This project uses **Swift Package Manager** (SPM) exclusively. The `Package.swift` manifest defines all targets and dependencies.

### Commands
| Task | Command |
|------|---------|
| Build | `swift build` |
| Build release | `swift build -c release` |
| Run tests | `scripts/unit-tests.sh` — see [Tier 2](#tier-2-pre-commit-before-committing). A bare `swift test` deadlocks. |
| Clean | `swift package clean` |
| Resolve dependencies | `swift package resolve` |

## Rust Workspace: `crates/`

The Cargo workspace is the repo root (`Cargo.toml`, `Cargo.lock`, build output in `target/`);
its members live under `crates/`. `crates/mirroir-run/` holds **mirroir-run**, a Rust binary
that replays mirroir YAML scenarios against web (Playwright), generic process, and HTTP
targets. It exists so mirroir scenarios can run on Linux CI without macOS-only
AppKit dependencies; the private rules link its design spec.

### Toolchain

| Task | Command (run from the repo root) |
|------|------------------------------|
| Format check | `cargo fmt --all -- --check` |
| Lint (zero warnings) | `cargo clippy --all-targets --all-features -- -D warnings` |
| Test | `cargo test --all-targets` |
| Security / license / source audit | `cargo deny check` |
| Build release (static-musl Linux) | `cargo build --release --target=x86_64-unknown-linux-musl` |

The toolchain is pinned in `rust-toolchain.toml` at the repo root; `.asyncio/validation/validate.sh`
(run from the repo root, its default Cargo directory) fails on a copy of the version that drifts
from the pin, and on the patterns below.

### Error Handling

All fallible operations return `crate::error::Result<T>` (alias for
`std::result::Result<T, RunnerError>`). New error categories add a variant to
`RunnerError` (thiserror-derived enum in `crates/mirroir-run/src/error.rs`) with structured
fields and a `#[source]` for chaining where applicable. External crate errors
are converted via `#[from]` or `.map_err(|source| RunnerError::Variant { ..., source })`.

When constructing errors:

1. **Return a structured `RunnerError` variant** — never a stringly-typed error.
2. **Let `?` / `#[from]` do the conversion** — don't hand-build `.into()` chains
   the trait impls already cover.
3. **Add a new variant if none fits** — with structured fields and a `#[source]`,
   not a `Message(String)` catch-all that re-introduces stringly errors.
4. **Carry context as fields, not as `.context()`** — `anyhow::Context` is a hard
   clippy fail here (`clippy.toml` at the repo root); the context lives in the variant's
   fields.

```rust
// GOOD — structured variant, ? handles conversion
let scenario = load_scenario(&path)?;                 // From<io::Error> on RunnerError
return Err(RunnerError::TargetUnreachable {
    target: target.name.clone(),
    source: e,
});

// GOOD — map an external error into a structured variant with fields
serde_yaml::from_str(&raw)
    .map_err(|source| RunnerError::ScenarioParse { path: path.clone(), source })?;

// FORBIDDEN — CI (clippy + the limitation-register gates) fails on detection:
anyhow!("target {target} unreachable")        // anyhow! macro
something().context("loading scenario")?       // anyhow::Context
fallible().unwrap()                            // unwrap in production
```

### Test Code

Tests inline in `#[cfg(test)] mod tests` follow the same rules as production
code. Pattern: each `#[test]` function returns `Result<(), E>` where `E` is
the error variant the test produces; `?` propagates failures; `assert!`,
`assert_eq!`, `assert_matches!` for assertions; no `unwrap()`, no `expect()`,
no `panic!()`. Test functions returning Result have worked in Rust since the
2018 edition; this is the modern idiom.

### File Conventions

- Every `.rs` file starts with the Async-IO Apache 2.0 license block, then a
  **two-line `// ABOUTME:` header** (same as Swift files in `Sources/`; see
  CONTRIBUTING.md for the exact block).
- Max **500 lines** per file (enforced by the limitation-register gates for
  every scanned language). Past 400 lines, extract a focused helper module.
- No `#![allow(...)]` at crate root. Allows are inline at the smallest scope
  that needs them, from the `allowed_inline_allows` list in `registre.toml` only.
- `use` imports at the top of file (`clippy::absolute_paths = "deny"`).
- Public APIs documented (`missing_docs = "warn"`).

## Architecture

This project follows established decomposition patterns. When adding new functionality, match these patterns — do not invent new structural idioms.

### File Size Limit

No file should exceed **500 lines** (enforced mechanically by the limitation-register gates, pre-push and in CI). If a type is growing past this threshold, extract a focused helper type or enum. Reference: `LandmarkPicker` and `ActionStepFormatter` were extracted from `SkillMdGenerator` for this reason.

### Pattern Catalog

Apply the pattern whose trigger condition matches your situation:

| Trigger | Pattern | Example |
|---------|---------|---------|
| New MCP tool category | **Extension-Based Tool Registration**: create `XxxTools.swift` with `registerXxxTools()`, wire from `ToolHandlers.registerTools()` | `InputTools.swift`, `ScreenTools.swift` |
| Tool handler needs business logic | **Thin Registration → Delegate**: tool file owns schema + arg parsing only; separate type owns logic | `InputTools.swift` → `InputSimulation.swift` |
| New system boundary (hardware, OS API, network) | **Protocol Abstraction**: define protocol in its boundary family's `*Protocols.swift`, implement in concrete type | `WindowBridging`/`MirroringBridge`, `InputProviding`/`InputSimulation` |
| Pure transformation (filter, format, match, compute) | **Enum Namespace**: stateless enum, all `static func`, no stored properties | `LandmarkPicker`, `ActionStepFormatter`, `ElementMatcher` |
| Multi-step stateful workflow (start/accumulate/finalize) | **Session Accumulator**: `final class` with `NSLock`, explicit lifecycle methods | `ExplorationSession` |
| Wrapping a protocol to add observation/caching | **Decorator**: new type conforming to same protocol, forwarding + adding behavior | `RecordingDescriber` wraps `ScreenDescribing` |
| Two input formats producing related models | **Separate Parsers per Format**: one parser per format, each emitting the model that format supports | `SkillParser` (YAML) → `SkillDefinition`/`[SkillStep]`; `SkillMdParser` (SKILL.md) → `SkillHeader` + markdown body |
| Generator building structured output from data | **Pipeline with Composable Stages**: generator delegates filtering/formatting to enum-namespace helpers | `SkillMdGenerator` uses `LandmarkPicker` + `ActionStepFormatter` |
| CLI subcommand | **Command Enum**: `enum XxxCommand` with `static func run(arguments:) -> Int32` | `DoctorCommand`, `MigrateCommand`, `CompileCommand` |
| Types shared across `mirroir-mcp` and test targets | **HelperLib target**: value types, enums, utilities in `Sources/HelperLib/` | `EnvConfig`, `MCPProtocol`, `PermissionPolicy` |

### Decision Sequence for New Code

When creating a new type or file, walk this checklist in order:

1. **Does it cross a system boundary?** → Protocol in its boundary family's `*Protocols.swift` + concrete implementation file.
2. **Is it an MCP tool?** → `XxxTools.swift` with `registerXxxTools()`, wired from `ToolHandlers`. Business logic in a separate type.
3. **Is it a pure transformation?** → Enum with `static` methods. No init, no stored properties.
4. **Is it a stateful workflow?** → Session accumulator with explicit lifecycle and `NSLock`.
5. **Is it growing past 400 lines?** → Stop and extract. Identify the secondary concern and move it to its own enum-namespace helper.

### Prohibited Structural Choices

- NEVER put business logic directly inside a tool registration handler. The handler parses args and delegates.
- NEVER define a new protocol outside the protocol files, unless it is internal to a single file. System-boundary protocols go in one file per boundary family: `WindowProtocols.swift` (target window and session), `InputProtocols.swift` (input), `CaptureProtocols.swift` (capture, OCR, describers) and `Protocols.swift` (outside services: vision model, scene picker, HTTP). A family that outgrows its file, or a boundary that fits none, gets its own `<Family>Protocols.swift`. Exploration-domain protocols (strategy, explorer, navigation graph, backtracking, lifecycle, advising) go in `ExplorationProtocols.swift`.
- NEVER add a new SPM target without discussing with ChefFamille first.
- NEVER put types used only by `mirroir-mcp` into `HelperLib`. HelperLib is for cross-target shared types only.

# Writing code

- Never commit with `--no-verify`: the hooks are what enforce the commit format and the register gates.
- We prefer simple, clean, maintainable solutions over clever or complex ones, even if the latter are more concise or performant. Readability and maintainability are primary concerns.
- Make the smallest reasonable changes to get to the desired outcome. You MUST ask permission before reimplementing features or systems from scratch instead of updating the existing implementation.
- When modifying code, match the style and formatting of surrounding code, even if it differs from standard style guides. Consistency within a file is more important than strict adherence to external standards.
- NEVER make code changes that aren't directly related to the task you're currently assigned. If you notice something that should be fixed but is unrelated to your current task, document it in a new issue instead of fixing it immediately.
- NEVER remove code comments unless you can prove that they are actively false. Comments are important documentation and should be preserved even if they seem redundant or unnecessary to you.
- Every Swift and Rust file opens with the Async-IO Apache 2.0 license block, the same block Atmosphere uses: `/*`, ` * Copyright 2026 Async-IO.org`, the Apache 2.0 notice, ` */`. Copy it from any existing file or from CONTRIBUTING.md ("File Headers"). mirroir is developed by Async-IO (https://async-io.live); never write a personal name or email as the copyright holder. The pre-commit hook rejects a staged Swift or Rust file without it (Package.swift excepted, since `swift-tools-version` must be its first line).
- All code files should start with a brief 2 line comment explaining what the file does, right after the license block. Each line of the comment should start with the string "ABOUTME: " to make it easy to grep for.
- When writing comments, avoid referring to temporal context about refactors or recent changes. Comments should be evergreen and describe the code as it is, not how it evolved or was recently changed.
- When fixing a bug, a compile error or any other issue, don't throw the existing implementation away and rewrite it; get explicit permission first.
- NEVER name things as 'improved' or 'new' or 'enhanced', etc. Code naming should be evergreen. What is new today will be "old" someday.
- NEVER add placeholder or dead code or mock or name variable starting with _
- Do not hard code magic values
- Do not leave implementation with "In future versions" or "Implement the code" or "Fall back". Always implement the real thing.
- Commit without AI assistant-related commit messages. Do not reference AI assistance in git commits.
- Do not add AI-generated commit text in commit messages
- **Commit messages MUST use conventional commit format:** `type(scope): description`
  - Types: `feat`, `fix`, `chore`, `docs`, `test`, `refactor`, `ci`, `style`, `perf`, `build`, `revert`
  - Scope is optional. Multi-scope with `|` is permitted: `fix(module|context): description`
  - Examples: `feat: add check_health tool`, `fix(skills): handle YAML block scalars`, `docs: update architecture guide`
  - The shared `commit-msg` hook (`.asyncio/hooks/commit-msg`) enforces this: subject at most 100 characters,
    a blank line 2, at most 2 non-blank lines, and no AI attribution of any kind.
- Always run validation after making changes: `swift build`, then `scripts/unit-tests.sh` (both test passes, Tier 2 below). A bare `swift test --skip IntegrationTests` deadlocks.

## Security Engineering Rules

### Logging Hygiene
- NEVER log: access tokens, refresh tokens, API keys, passwords, client secrets
- Redact or hash sensitive fields before logging

## Required Pre-Commit Validation

### Tiered Validation Approach

#### Tier 1: Quick Iteration (during development)
Run after each code change to catch errors fast:
```bash
# 1. Build
swift build

# 2. Run ONLY tests related to your changes. The script runs them under a
#    throwaway home, so your own ~/.mirroir-mcp and settings.json cannot change
#    a result; options after the runner name go to `swift test`.
scripts/unit-tests.sh xctest --filter <TestClassName>/<testMethodName>
# Example: scripts/unit-tests.sh xctest --filter HelperLibTests.EnvConfigReadNumberTests

# A swift-testing @Suite (e.g. AppleVisionTextRecognizerTests) runs in the other
# runner. Filtering one in the XCTest runner reports "Executed 0 tests" — which
# is a FAILED verification, not a pass. Always confirm the test count is greater than zero.
scripts/unit-tests.sh swift-testing --filter AppleVisionTextRecognizerTests
```

#### Tier 2: Pre-Commit (before committing)
Run before creating a commit:
```bash
# 1. Full build
swift build

# 2. Run the unit tests (integration tests run on CI only). The script makes
#    TWO passes, because XCTest and swift-testing deadlock when run together in
#    parallel, and it runs both under a throwaway home. This is exactly what
#    every workflow in .github/workflows/ runs — never a bare `swift test`:
#    outside the script, the isolation guard tests fail and name it. The
#    XCTest pass runs one xctest process per class across the cores; the
#    swift-testing pass stays serial, because its Vision and CoreML tests
#    block pool threads and hang a parallel run on 3-core CI runners.
scripts/unit-tests.sh
```

#### Tier 3: Full Validation (before merge only)
Run the full suite when preparing to merge:
```bash
swift build -c release
scripts/unit-tests.sh
```

### Test Output Verification - MANDATORY

**After running ANY test command, you MUST verify tests actually ran.**

**Red Flags - STOP and investigate if you see:**
- `Executed 0 tests` - Wrong filter or no tests found
- All tests skipped or filtered out

**Verification checklist:**
1. Confirm test count > 0 in the summary
2. Confirm all tests passed
3. If 0 tests ran, the validation FAILED - do not proceed

**Never claim "tests pass" if 0 tests ran - that is a failure, not a success.**

## Error Handling Requirements

### Acceptable Error Handling
- Swift `throws` / `try` / `catch` for error propagation
- `Result<T, Error>` for async or callback-based error handling
- Custom error types conforming to `Error` protocol
- Optional chaining and `guard let` for nil checks

### Prohibited Error Handling
- `try!` except for static data known to be valid at compile time
- `fatalError()` except in unreachable code paths or test assertions
- Force unwrapping (`!`) except for:
  - Static data known to be valid at compile time
  - Test code with clear failure expectations

## Mock Policy

### Real Implementation Preference
- PREFER real implementations over mocks in all production code
- NEVER implement mock modes for production features

### Acceptable Mock Usage (Test Code Only)
Mocks are permitted ONLY in test code for:
- Testing error conditions that are difficult to reproduce consistently
- Simulating network failures or timeout scenarios
- Testing against external APIs with rate limits during CI/CD
- Simulating hardware failures or edge cases

### Mock Requirements
- All mocks MUST be clearly documented with reasoning
- Mock usage MUST be isolated to test modules only
- Mock implementations MUST be realistic and representative of real behavior
- Tests using mocks MUST also have integration tests with real implementations

## Documentation Standards

### Code Documentation
- All public APIs MUST have comprehensive doc comments
- Use `///` for public API documentation
- Use `//` for inline implementation comments
- Document error conditions and thrown errors
- Include usage examples for complex APIs

### Module Documentation
- Each file MUST have the ABOUTME header explaining its purpose
- Document the relationship between modules
- Explain design decisions and trade-offs

### README Requirements
- Keep README.md current with actual functionality
- Include setup instructions that work from a clean environment
- Document all environment variables and configuration options
- Provide troubleshooting section for common issues

## Test Integrity: No Skipping, No Ignoring

**All tests must run and pass.**

### Forbidden Patterns
- **Swift**: NEVER use `XCTSkip` or comment out test methods to make tests pass
- **CI Workflows**: NEVER use `continue-on-error: true` on test jobs
- **Any language**: NEVER comment out tests to make CI pass

### If a Test Fails
1. **Fix the code** - not the test
2. **Fix the test** - only if the test itself is wrong
3. **Ask for help** - if you're stuck, don't skip

### Rationale
Skipped/ignored tests become forgotten tech debt. A red CI that gets ignored is worse than no CI at all.

@.savoir/mirroir-mcp/AGENTS.md

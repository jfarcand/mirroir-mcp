# Skills & Marketplace

Skills are files that describe multi-step iPhone automation flows as intents, not scripts. A skill is a **SKILL.md** file: prose steps an AI follows, and a `## Replay` block of the same steps that `mirroir test` runs without one. The MCP server provides the tools; skills teach the AI what to do with them.

## Overview

The system has two layers:

1. **This repository** (`mirroir-mcp`) — provides 45 MCP tools for iPhone interaction
2. **Skill repositories** (e.g., [jfarcand/mirroir-skills](https://github.com/jfarcand/mirroir-skills)) — provide reusable SKILL.md skill files + plugin discovery

Skills are intentionally simple. Steps like `tap: "Email"` don't specify pixel coordinates — the AI uses `describe_screen` for fuzzy OCR matching and adapts to unexpected dialogs, layout changes, and timing differences.

## Plugin Discovery

Skills can be installed via AI coding assistant plugin systems or manually.

### Claude Code

```bash
claude plugin marketplace add jfarcand/mirroir-mcp
claude plugin install skills@mirroir
```

The `mirroir` marketplace is `.claude-plugin/marketplace.json` in the mirroir-mcp repository. It lists both the `mirroir` plugin (the MCP server) and the `skills` plugin, which it installs from the skill repository. The `SKILL.md` file in the skill repo teaches Claude how to interpret skill steps.

### GitHub Copilot CLI

```bash
copilot plugin marketplace add jfarcand/mirroir-skills
copilot plugin install skills@mirroir-skills
```

Plugin metadata lives in `.github/plugin/marketplace.json` in the skill repository.

### Manual Installation

Clone or copy SKILL.md files into one of the scan directories:

```bash
# Global — available in all projects
git clone https://github.com/jfarcand/mirroir-skills.git \
    ~/.mirroir-mcp/skills/

# Project-local — available only in current project
mkdir -p .mirroir-mcp/skills/
cp my-skill.md .mirroir-mcp/skills/
```

Project-local skills with the same filename override global ones.

`list_skills` lists only skills: a SKILL.md whose front matter names `name` and `app`. Other Markdown in the tree (README, `APP.md`, `patterns/`) is not listed, and a skill directory holds no YAML skills: a `.yaml` file there is neither listed nor resolved by name. A `.yaml` step file still runs when `mirroir test` is given its path.

## Skill Format

A skill is a SKILL.md: YAML front matter for metadata, a markdown body with natural-language steps for an AI, and a `## Replay` section holding one fenced `yaml` block whose content is `steps:` followed by the step list in the [step grammar](#step-types) below.

### SKILL.md Format

````markdown
---
version: 1
name: Send Slack Message
app: Slack
tags: ["messaging", "slack"]
---

Send a direct message to a contact in Slack.

## Steps

1. Launch **Slack**
2. Wait for "Home" to appear
3. Tap "Direct Messages"
4. Wait for "${RECIPIENT}" to appear
5. Tap "${RECIPIENT}"
6. Wait for "Message" to appear
7. Tap "Message"
8. Type "${MESSAGE:-Hey, just checking in!}"
9. Press **Return**
10. Screenshot: "message_sent"

## Replay

```yaml
steps:
  - launch: "Slack"
  - wait_for: "Home"
  - tap: "Direct Messages"
  - wait_for: "${RECIPIENT}"
  - tap: "${RECIPIENT}"
  - wait_for: "Message"
  - tap: "Message"
  - type: "${MESSAGE:-Hey, just checking in!}"
  - press_key: "return"
  - screenshot: "message_sent"
```
````

`mirroir test` replays a SKILL.md from its fresh `.compiled.json` when it has one (the speed cache [compiling](compiled-skills.md) writes), else from its `## Replay` block. A SKILL.md with neither is not replayable, and `mirroir test` names the missing block. An AI given the skill by `get_skill` follows the `## Steps` prose.

Convert YAML skills with `mirroir migrate`: it writes the prose steps and a `## Replay` block holding the YAML steps verbatim.

```bash
mirroir migrate skill.yaml                            # convert a single file
mirroir migrate --dir path/to/skills/                 # convert all YAML files in a directory
mirroir migrate --output-dir ./converted/ skill.yaml  # write .md files to alternate directory
mirroir migrate --dry-run skill.yaml                  # preview without writing
```

### Step File Format

The `## Replay` block, and a `.yaml` step file given to `mirroir test` by path (a CI fixture, or the `ios` block `mirroir-run` hands over), use the YAML step grammar. A step file carries these fields:

### Required Fields

| Field | Type | Description |
|-------|------|-------------|
| `name` | string | Human-readable skill name |
| `app` | string | Target app(s), comma-separated for cross-app flows |
| `description` | string | What the skill does |
| `steps` | list | Ordered list of step objects |

### Optional Metadata

| Field | Type | Description |
|-------|------|-------------|
| `version` | integer | Skill format version (default: 1). Used for future format evolution. |
| `ios_min` | string | Minimum iOS version (e.g., `"17.0"`) |
| `locale` | string | Expected device locale (e.g., `"fr-CA"`) |
| `tags` | list | Categorization tags (e.g., `["productivity", "messaging"]`) |

### Example

```yaml
name: Send Slack Message
app: Slack
description: Send a direct message to a contact in Slack

steps:
  - launch: "Slack"
  - wait_for: "Home"
  - tap: "Direct Messages"
  - wait_for: "${RECIPIENT}"
  - tap: "${RECIPIENT}"
  - wait_for: "Message"
  - tap: "Message"
  - type: "${MESSAGE:-Hey, just checking in!}"
  - press_key: "return"
  - screenshot: "message_sent"
```

## Step Types

Each step is a single key-value pair in the `steps` list. The AI interprets each step using the appropriate MCP tool.

| Step Type | Value | MCP Tool Used | Description |
|-----------|-------|---------------|-------------|
| `launch` | App name (string) | `launch_app` | Open an app via Spotlight search |
| `tap` | Element text (string) | `describe_screen` + `tap` | Find element by OCR text match, tap its coordinates |
| `type` | Text to type (string) | `type_text` | Type text into the currently focused field; it adds to what the field holds |
| `clear_field` | none (bare step) | `type_text` (`clear: true`) | Empty the focused field (Cmd+A, then Delete) before a `type` into a pre-filled field |
| `press_key` | Key name (string) | `press_key` | Press a special key (return, escape, tab, etc.) with optional modifiers |
| `swipe` | Direction (string) | `swipe` | Swipe in a direction (up, down, left, right) |
| `wait_for` | Element text (string) | `describe_screen` (poll) | Wait until text appears on screen (retry with describe_screen) |
| `assert_visible` | Element text (string) | `describe_screen` | Verify text is visible; fail the skill if not found |
| `assert_not_visible` | Element text (string) | `describe_screen` | Verify text is NOT visible; fail the skill if found |
| `screenshot` | Label (string) | `screenshot` | Capture a screenshot with a descriptive label |
| `shake` | `true` | `shake` | Trigger a shake gesture (debug menus, undo) |
| `press_home` | `true` | `press_home` | Return to the home screen |
| `open_url` | URL (string) | `open_url` | Open a URL in Safari |
| `scroll_to` | Element text (string) | `scroll_to` | Scroll until a text element becomes visible via OCR |
| `reset_app` | App name (string) | `reset_app` | Force-quit an app via the App Switcher |
| `set_network` | Mode (string) | `set_network` | Toggle network settings (airplane_on/off, wifi_on/off, cellular_on/off) |
| `measure` | Object with `action`, `until`, `max`? | `measure` | Time a screen transition after an action |
| `scene` | Object with `skill` and `max_frames`, `max_tokens`, `max_seconds` | _(scene loop)_ | Play a `kind: game` skill frame by frame under a hard budget — see [Scenes](#scenes) |
| `target` | Target name (string) | `switch_target` | Switch to a different automation target window |
| `remember` | Instruction (string) | _(AI-interpreted)_ | Tell the AI to extract and remember data from the current screen |
| `verify` | Instruction (string) | _(AI-interpreted)_ | Tell the AI to confirm a non-textual condition holds (cannot run deterministically) |
| `summarize` | Instruction (string) | _(AI-interpreted)_ | Tell the AI to summarize the current screen content (cannot run deterministically) |
| `long_press` | Element text (string) | `describe_screen` + `long_press` | Find element by OCR, long press on it |
| `drag` | Object with `from`/`to` | `describe_screen` + `drag` | Find elements by OCR, drag between them |
| `condition` | Object with `if_visible`/`if_not_visible` + `then`/`else` | `describe_screen` | Branch based on screen state — see below |
| `repeat` | Object with loop mode + `max` + `steps` | `describe_screen` (poll) | Loop over steps until a screen condition is met — see below |

### Scenes

A game's playfield has almost no text and one touch at a time, so it is not a
list of steps: it is a `kind: game` skill that a `scene:` step plays. Each frame
is read once by local OCR, which judges the skill's `success` and `fail`
predicates; the vision model (the `sceneAgent` setting, the built-in Anthropic
agent by default, which needs `ANTHROPIC_API_KEY`) only names one action per
frame, and exactly that action is made. The step stops at its first limit:

```yaml
- scene: { skill: "brawl-stars-probe", max_frames: 12, max_tokens: 288000, max_seconds: 240 }
```

| Verdict | When | Step |
|---|---|---|
| pass | the `success` text shows | PASS |
| fail | a `fail` text shows, a frame cannot be read, the model reports no token usage, a touch cannot be posted, or the move picker fails (`decider_failed`) | FAIL |
| inconclusive | the budget runs out first | INCONCLUSIVE — a failure, never a pass |

The step's budget may only narrow the skill's own `budget:`. Every scene step
is checked before any step runs (`SceneStepGate`): an unknown or invalid scene
skill, a wider budget, a scene inside `measure`, no configured vision model, or
a move picker that does not fit the skill refuses the whole run. A scene is
never compiled, and `mirroir-mcp test` given a `kind: game` skill directly
refuses it. Each frame's PNG and a `frames.jsonl` line (OCR, reply, action,
move-picker answer, touch, tokens) are written under the run's screenshot
directory.

The scene skill declares its predicates and calibrated controls, in window
fractions so they follow the window's orientation:

```markdown
---
kind: game
surface: scene
playable: single-control
controls: [move, fire]
budget: { max_frames: 12, max_tokens: 288000, max_seconds: 240 }
success: { visible: "VICTOIRE" }
fail: { visible: "DÉFAITE" }
---

## Objective

What the model plays toward.

## Controls

- move: drag from 0.18,0.80 radius 0.08
- fire: tap at 0.85,0.72
```

`success` and `fail` each take one text or a list, met when any text shows:
`fail: { visible: ["Vous avez perdu", "Jouer contre des bots"] }`. An optional
`image_width: 800` (200 to 2000) sends the model a larger frame, for a board
whose squares must be read.

#### Actions

| Reply | Touch |
|---|---|
| `{"control": "fire", "rationale": "..."}` | a tap or hold control |
| `{"control": "move", "direction": "up-left", "rationale": "..."}` | a drag control, in one of 8 directions |
| `{"control": "board", "cells": ["e2", "e4"], "rationale": "..."}` | a grid control: 1 to 4 cells, tapped in order |
| `{"control": "none", "rationale": "..."}` | nothing: wait one frame, counted as a `wait` |

A board is one grid control, its top-left and bottom-right corners calibrated:

```markdown
- board: grid 8x8 from 0.019,0.350 to 0.981,0.795
```

A cell is named by its position on screen: column `a` is the leftmost, row `1`
the bottom (`a1` bottom-left). The cells of one action are tapped with a pause
between them (the `sceneCellTapGapMs` setting, 300 ms). When the game shows the board turned around
(playing Black), the move picker translates.

#### Move picker

A model reading a board is good; a model choosing a chess move is weak. A skill
that declares `decider: required` splits the two: the model only reads each
frame into the text its Objective defines (a FEN, for chess), and a program you
name chooses the action. The program comes from your scenario, never from the
skill, so a downloaded skill cannot make mirroir run anything:

```yaml
- scene: { skill: "chess-vs-computer", max_frames: 100, max_tokens: 400000, max_seconds: 1200, decider: "/path/to/picker --depth 12" }
```

or `MIRROIR_SCENE_DECIDER="/path/to/picker --depth 12"` when the step names
none. The command is split on spaces and run without a shell, once per frame:

- stdin: `{"run_id": "<same for the whole scene>", "frame": 1, "reading": "<the model's reading>", "ocr": ["...", ...], "controls": [{"name": "board", "kind": "grid", "cols": 8, "rows": 8}]}`
- stdout: one action from the table above (`rationale` optional); `{"control": "none"}` waits for a fresh read.

A program that exits non-zero, answers no allowed action, or runs past its time
(at most the time the budget has left) fails the scene with `decider_failed`.
The gate refuses a `decider: required` skill with no move picker, a move picker
given to a skill that chooses its own actions, and a program that cannot be
found. The report counts `waits` and `decider_calls`.

### Conditions

Skills can branch using `condition` steps. The AI calls `describe_screen` to evaluate the condition, then executes the matching branch:

```yaml
- condition:
    if_visible: "Unread"        # or if_not_visible
    then:
      - tap: "Unread"
      - tap: "Archive"
    else:                       # optional
      - screenshot: "empty"
```

If the condition is true, the `then` steps execute. If false and `else` is present, those steps execute instead. Steps inside branches are regular steps, including nested conditions.

### Repeats

Skills can loop using `repeat` steps. The AI checks a screen condition before each iteration and stops when the condition fails or `max` is reached:

```yaml
- repeat:
    while_visible: "Unread"     # or until_visible, or times: N
    max: 10                      # required safety bound
    steps:
      - tap: "Unread"
      - tap: "Archive"
      - tap: "< Back"
```

Loop modes: `while_visible: "Label"` (continue while present), `until_visible: "Label"` (continue until appears), `times: N` (fixed count). The `max` field is always required to prevent infinite loops. Steps inside are regular steps, including conditions and nested repeats.

## Variable Substitution

### Environment Variables: `${VAR}`

Variables wrapped in `${...}` are resolved from environment variables at `get_skill` time (before the AI sees the skill content). This works for the prose steps and the `## Replay` block alike.

```yaml
- type: "${TEST_EMAIL}"           # Required — left as ${TEST_EMAIL} if unset
- type: "${CITY:-Montreal}"       # Optional — defaults to "Montreal" if unset
```

| Syntax | Behavior |
|--------|----------|
| `${VAR}` | Substituted with env var value. Left as-is if unset (AI flags it as missing). |
| `${VAR:-default}` | Substituted with env var value. Uses `default` if env var is unset. |

### AI-Remembered Data: `{var}`

Single-brace variables are placeholders for data the AI extracts during skill execution via `remember:` steps:

```yaml
- remember: "Read the commute time and ETA from the navigation screen."
# AI extracts: commute_time = "35 min", eta = "9:15 AM"

- type: "On my way! {commute_time} to the office (ETA {eta})"
# AI substitutes: "On my way! 35 min to the office (ETA 9:15 AM)"
```

These are never resolved by the server — they exist in the YAML for the AI to interpret contextually.

## AI Execution Model

Skills are executed by AI, not by a deterministic runner. This is by design:

**Why AI instead of a script runner:**
- **Fuzzy matching:** `tap: "Email"` works even if the actual text is "Email Address" or "E-mail"
- **Scroll discovery:** If an element isn't visible, the AI knows to scroll down and re-scan
- **Dialog dismissal:** Unexpected permission dialogs, update prompts, or alerts are handled naturally
- **Retry logic:** Network timeouts, slow animations, and loading states are handled contextually
- **Layout adaptation:** Different iPhone models, font sizes, and orientations are handled without pixel-perfect coordinates

**The remember/recall pattern:**
1. A `remember:` step tells the AI to extract specific data from the current screen
2. The AI uses `describe_screen` to read the screen content
3. The AI stores the extracted values internally
4. Later `{variable}` references in `type:` steps use those stored values

This enables cross-app data flows — read data from one app, switch apps, then use that data in another.

## Skill Validation

Skill files should be validated for:

- **Required fields:** `name`, `app`, `description`, `steps` must all be present
- **Step types:** Each step key must be a recognized step type
- **Variable syntax:** `${VAR}` patterns must have valid identifier names
- **Non-empty steps:** The `steps` list must contain at least one step

## Available Skills

Skills are maintained in the [mirroir-skills](https://github.com/jfarcand/mirroir-skills) repository. Install them via the plugin system (see [Plugin Discovery](#plugin-discovery) above) or clone manually into `~/.mirroir-mcp/skills/`.

The mirroir-skills repository is automatically tagged and released with each mirroir-mcp release. Plugin marketplace installations always get a compatible version. If you cloned manually, run `git pull` after upgrading mirroir-mcp to stay in sync.

## Contributing a Skill

Checklist for adding a new skill:

1. **Create the SKILL.md** with its `## Steps` prose and its `## Replay` block in the appropriate directory under `skills/`
   - `apps/<app-name>/` for app-specific skills
   - `testing/<framework>/` for test automation skills
   - `workflows/` for multi-app or cross-cutting flows
   - `ci/` for continuous-integration skills

2. **Include all required fields:** `name`, `app`, `description`, `steps`

3. **Use environment variables** for user-specific data (`${RECIPIENT}`, `${MESSAGE}`)

4. **Provide defaults** for optional parameters (`${CITY:-Montreal}`)

5. **Add verification steps:**
   - `wait_for:` after navigation to confirm the expected screen loaded
   - `assert_visible:` to verify the action succeeded
   - `screenshot:` at key points for visual confirmation

6. **Test the skill** end-to-end on a real device with `get_skill` + manual execution

7. **Keep steps intent-based** — describe *what* to do, not *how* to do it. Let the AI handle coordinates, scrolling, and timing.

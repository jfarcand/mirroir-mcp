# Judge profile registry

The `judge:` step scores a captured response against an "expected signal"
using an LLM. Source of truth: `JudgeProfile` and `builtin_profiles()` live in
`crates/mirroir-run/src/oracle/judge_profiles.rs` (`crates/mirroir-run/src/oracle/judge.rs` re-exports
them); the scoring call itself is `crates/mirroir-run/src/oracle/judge.rs`. CI uses
**Ollama** exclusively — no remote LLM, no secret keys.

## Built-in profiles

| Name | Base URL | `api_target` | Model | API key env | Timeout |
|---|---|---|---|---|---|
| `fast-ci` | `https://api.openai.com` | `openai` | `gpt-4o-mini` | `OPENAI_API_KEY` | 30 s |
| `byte-stable` | `http://127.0.0.1:11434` | `ollama` | `qwen2.5:0.5b` | *(none — local)* | 60 s |
| `cheap-local` | `http://127.0.0.1:11434` | `ollama` | `qwen2.5:0.5b` | *(none — local)* | 30 s |

CI (`runner-e2e` lane) installs Ollama, starts the daemon, pulls
`qwen2.5:0.5b`, and points scenarios at the `byte-stable` profile. The
`fast-ci` profile is provided for users who want hosted scoring locally;
it is not exercised by CI to keep runs free of remote-LLM dependencies.

## Wire format

A profile's `api_target` picks the client (`crates/mirroir-run/src/oracle/llm_client.rs`,
one `LlmClient` trait) and the endpoint's path. `base_url` is the provider's
host without a path, as in mirroir-mcp's agent profiles; the request goes to
`base_url` followed by the path below:

| `api_target` | Endpoint | Auth | Request |
|---|---|---|---|
| `openai` (default) | chat completions, `/v1/chat/completions` | `Authorization: Bearer` from `api_key_env` | system + user messages, `temperature: 0.0` |
| `anthropic` | Messages, `/v1/messages` | `x-api-key` from `api_key_env`, `anthropic-version: 2026-10-21` | top-level `system`, one user message, `max_tokens: 256`, no sampling parameters (that API version rejects them) |
| `ollama` | native chat, `/api/chat` | none | system + user messages, `stream: false`, `options.temperature: 0.0` |

An Anthropic reply that stops with `refusal` is a decode error, never a score.
A home profile reaching Anthropic directly:

```yaml
version: 1
profiles:
  - name: claude-judge
    base_url: https://api.anthropic.com
    api_target: anthropic
    model: claude-haiku-5-5
    api_key_env: ANTHROPIC_API_KEY
```

A repo-local overlay may not change `api_target`, for the same reason it may
not change `base_url`.

## Prompt template

The runner builds the prompt verbatim from this template
(`crates/mirroir-run/src/oracle/judge.rs::build_prompt`):

```
You are a deterministic test oracle. Given an AI agent's response,
score how well it matches the expected outcome. Return ONLY a single
decimal number between 0.0 (total failure) and 1.0 (perfect match),
with at most three decimal places. Do not include any other text,
justification, or punctuation.

Expected outcome: <expected_signal | default fallback>

Agent response:
```
<response_text>
```

Score:
```

The `user_prompt_template_hash` field on the YAML `judge:` step pins the
SHA-256 of the canonical prompt template (formatted `sha256:<hex>`). The runner
verifies it on **every** invocation: `verify_template_hash` runs first thing in
`run_judge` (`crates/mirroir-run/src/oracle/judge.rs::run_judge`), and a mismatch hard-fails
the step with `OracleError::TemplateMismatch` — the scenario must be
re-pinned. This keeps a score calibrated against one prompt from silently
running against a changed prompt.

## System prompt pin

Every profile carries a system prompt pinned by sha256. The built-ins use the
canonical prompt compiled in from `crates/mirroir-run/src/oracle/prompts/judge-system.md`.
A `profiles.yaml` entry may name its own, relative to that file, with its pin:

```yaml
version: 1
profiles:
  - name: byte-stable
    base_url: http://127.0.0.1:11434
    api_target: ollama
    model: qwen2.5:0.5b
    system_prompt: strict.md
    system_prompt_sha256: "sha256:<hex of strict.md>"
```

`JudgeRegistry::load` hashes every profile's prompt and logs
`judge system prompt matches pin`; a prompt that does not match its pin fails
the load with `SystemPromptMismatch`, and a `system_prompt` without its
`system_prompt_sha256` (or the reverse) fails it with `SystemPromptUnpinned`.
A profiles file or prompt that cannot be read fails with `ProfilesRead`, and a
profiles file that is not YAML with `ProfilesParse`, which carries the
parser's line and column. A
repo-local overlay may set a pinned prompt: it changes scores, not where
prompts and keys are sent.

## Score parsing

The runner is tolerant of typical model formatting:

- leading/trailing whitespace
- a leading `Score:` / `score:` prefix
- a trailing period

Anything that doesn't parse as a finite `f64` in `[0, 1]` is rejected
with `OracleError::Decode`. Out-of-range values (e.g., `1.5`) also
reject — protects against hallucinated scores. A provider that answers with an
error status fails with `OracleError::ProviderStatus` (its code and body), and
one whose body is not JSON with `OracleError::ReplyNotJson`.

## Threshold logic

```yaml
- judge:
    profile: byte-stable
    pass_threshold: 0.8
    pass_threshold_tolerance: 0.05    # optional
    ...
```

Effective threshold = `pass_threshold - tolerance`. If `pass_threshold = 0.8`
and `tolerance = 0.05`, scores ≥ 0.75 pass. The tolerance band absorbs
hosted-model stochasticity (less relevant for local Ollama at temperature=0,
but kept for consistency).

`OracleError::BelowThreshold` is raised when `score < effective`.

## Adding a custom profile

The built-in registry covers the common cases. The canonical way to add your
own is an `oracles/profiles.yaml` overlay:

1. Create `~/.mirroir/oracles/profiles.yaml` with a required `version: 1`
   and a `profiles:` list (versioning rules:
   [scenario-grammar.md](scenario-grammar.md#versioning)).
2. Add an entry with `name`, `base_url` (the host, without a path), `model`, `api_key_env`
   (omit for local providers), and optionally `timeout_s` (default 30 s).
3. Scenarios reference the new name via `judge.profile: <name>`.

```yaml
version: 1
profiles:
  - name: my-judge
    base_url: https://example.test
    model: my-model
    api_key_env: MY_KEY
    timeout_s: 45
```

To change a built-in's endpoint or credential binding, redeclare its `name`
in the same file. (Built-ins can also be added directly in
`crates/mirroir-run/src/oracle/judge_profiles.rs::builtin_profiles()`.)

## Profile trust model

Overlay files are loaded by trust level (`JudgeRegistry::load` in
`crates/mirroir-run/src/oracle/judge_profiles.rs`), so a checked-out repository cannot
redirect judge prompts and API keys to an attacker-controlled host:

- **Trusted** — built-in profiles and `~/.mirroir/oracles/profiles.yaml` (the
  user's own machine config). May set every field — `base_url`, `api_key_env`,
  `model`, `timeout_s` — override a built-in's endpoint, and define brand-new
  profiles.
- **Untrusted** — `<repo>/oracles/profiles.yaml` and
  `<repo>/.mirroir/oracles/profiles.yaml` (repo-local config). May only tune
  `model` / `timeout_s` of an **existing** profile. A repo-local `base_url` /
  `api_key_env` change or a brand-new profile name is ignored with a warning,
  keeping the trusted endpoint and credential binding intact.

The repo-local `.mirroir/oracles/profiles.yaml` here is the runner's consumer
dotfile (`.mirroir/`), distinct from the Swift MCP's home directory
(`.mirroir-mcp/`).

## Local development setup (matches CI)

```bash
# 1. Install Ollama (macOS) — the cask bundles llama-server; the
#    Homebrew formula bottle omits it, which makes the judge return HTTP 500.
brew install --cask ollama-app

# 1. Install Ollama (Linux)
curl -fsSL https://ollama.com/install.sh | sh

# 2. Start the daemon
ollama serve &

# 3. Pull the CI-pinned model
ollama pull qwen2.5:0.5b

# 4. Sanity probe
curl -sf http://127.0.0.1:11434/api/version | jq .
```

Once Ollama is up, scenarios using `profile: byte-stable` (or `cheap-local`)
work without any additional flags.

## Drift detection alongside `judge:`

Every judge step feeds the scenario's drift session, so drift detection runs
**after** the judge passes — a second gate on top of LLM scoring. By default
the comparison is against `.harness/last-green.json`; `drift_baseline_file`
names an explicit file to compare against instead, and
`response_drift.max_levenshtein_pct` overrides the resolved ceiling for that one
step. Implementation lives in
`crates/mirroir-run/src/oracle/drift.rs` (Jaccard fingerprint + normalized Levenshtein
distance, pure functions, no I/O).

Drift verdict:

- `Match` when `levenshtein_pct ≤ max_levenshtein_pct`.
- `Drift` otherwise; the scenario ends with the `DRIFT` verdict (exit 65).

See [scenario-grammar.md](scenario-grammar.md) for the `response_drift`
field shape.

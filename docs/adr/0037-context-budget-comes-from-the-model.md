# ADR 0037 — The context budget comes from the model

- Status: accepted
- Date: 2026-12-10
- Tags: context, compaction, engine, claude-code
- karr: k211 (needs `langertha#453`; related k210, k206, k203)

## Context

The application gives every raider `max_context_tokens => 40_000` at a threshold of 0.7,
whatever the model. The number was chosen for a different concern: it keeps a session under
a provider's per-minute input rate limit (the POD names Anthropic's 50k input tokens per
minute on Haiku). As a context budget it is wrong in both directions — a model with a
200k or 1M window starts forgetting at 28k, and nothing says it fits a small local model.

When the threshold is crossed, two things happen today:

- **Between raids** `compress_history_f` asks a model to summarise the whole history with a
  five-line generic prompt and replaces the history with that one message.
- **Inside a raid** `_compact_conversation` drops the oldest tool exchanges whole, with no
  summary and no trace for the model that anything is gone.

Raider is built first to behave like Claude Code (ADR 0035), which works up to the model's
window and compacts shortly before it.

## Decision

### 1. Where the budget comes from

In this order:

1. **An explicit value** from the configuration or the constructor.
2. **The context window core knows for the model** — from the provider's model listing, the
   provider manifest or an engine attribute. Core answers "unknown" rather than guessing
   (`langertha#453`).
3. **48 000 tokens** when the window is unknown.

Langertha will not know every model; the fallback is a fixed part of the design, not a
stopgap.

### 2. A rate-limit cap is a separate, optional setting

The reason for the old 40 000 — staying under a per-minute input limit — is a different
concern from the context window and gets its own optional cap. When set, the effective
budget is the smaller of the two. It is off by default.

### 3. Compaction shortly before the limit, never silently

Compaction triggers at a fraction of the budget, as today. What changes is what it does:
tool rounds shrink first, in stages, and a model-written summary comes last (ADR 0038).
Dropping tool exchanges without leaving a trace in the conversation ends.

The summary prompt becomes a structured one — what was asked, what was done, which files
were touched, what is still open — instead of the generic five lines. It stays replaceable
(`compression_prompt`), and compaction becomes a point of the hook pipeline (ADR 0036) with
`PreCompact`/`PostCompact` for shell hooks (k174).

### 4. Safety net: compact and retry once

A provider's "context too long" error — core's error kind `context_exceeded` — compacts and
retries the call once. A second failure ends the run with that error. This is what makes
the 48 000 fallback and an imprecise token estimate safe.

## Left open

Decided by the slice that builds it, recorded as an addendum:

- **The threshold value.** Today 0.7 of the budget. Whether a large window wants a
  different fraction, or an absolute reserve for the answer and the next tool results, is
  tuned against the parity bench (`langertha-holmgang#115`), not guessed here.
- **The name and place of the rate-limit cap** in the configuration.
- **Whether the fallback is lowered** for a session after a `context_exceeded` on a model
  with an unknown window.

## Addendum — slice 1 (k211, 2026-12-10)

Choices of the worker who built sections 1, 2 and 4; not maintainer decisions.

- **The rate-limit cap** is `max_context_tokens_cap`: a raider key of the config file
  (top level, `default:` or an engine section, like any other; `-o
  max_context_tokens_cap=`) and a constructor argument of the application. It sits
  next to `max_context_tokens`, which is read from the same places and is the explicit
  budget. A value that is no positive integer is ignored and listed by `config explain`.
- **The threshold** stays 0.7.
- **The model's window** is asked for in one place, `Application::_model_context_window`.
  Until `langertha#453` it knows one public source: an engine that was told its
  `context_size` (`Langertha::Role::ContextSize`). The provider manifest carries no
  window.
- **The fallback is not lowered** after a `context_exceeded`. The safety net runs again
  on every later turn that is refused, each costing one refused request. Lowering needs
  a number, and the only ones at hand are raider's estimate of the refused request and
  the provider's count of the last accepted one; which to use is left to the slice that
  has the bench. Still open.
- **What compact-and-retry does:** it aims at half of the conversation's estimated
  size — nothing says by how much the request was too long. The oldest tool exchanges of
  the running raid go first, as in-loop compaction drops them (ADR 0038 replaces that);
  when that is not enough, the history from before the raid is summarised with the
  prompt there is and replaces those messages in the request. With nothing to compact
  the run ends at once. The event is `context.compacted` (`reason`, `dropped`,
  `summarized`, `tokens`), not journaled.

## Consequences

- With a known window, a session keeps far more in context and costs more per call. That is
  only acceptable together with prompt caching (k206); the two should land close together.
- Until `langertha#453` exists, the budget is the explicit value or 48 000.
- `Langertha::Raider`'s public attributes `max_context_tokens` and
  `context_compress_threshold` (ADR 0017) keep their names and meaning; the application's
  default for the first changes, and `Changes` says so.

## Source

Maintainer decisions of 2026-12-09/10 (design grilling, Q8 and Q16: derive from the model
with Langertha's help, a fixed minimum "if unknown", 48k rather than 32k). Audit of
2026-12-09. Builds on ADR 0009 (budgets live in raider) and ADR 0035.

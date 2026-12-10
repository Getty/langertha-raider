# ADR 0035 — Claude Code behaviour comes first

- Status: accepted
- Date: 2026-12-10
- Tags: vision, profiles, priorities, claude-code
- karr: k217

## Context

ADR 0002 describes raider as two things from one kernel: an **assistant** in the home
directory (Telegram, cron, Hall, remembers the user) and a **project agent** working inside
a repository the way Claude Code does. `CONTEXT.md` presents both as equals. Since then the
Claude Code side has taken most of the decisions (ADRs 0019–0034), while much of the
assistant behaviour is being cut back. Nothing recorded which side decides when the two
pull in different directions, so every kernel change had to weigh both.

An audit of the base construction on 2026-12-09 showed where raider is furthest from Claude
Code — not in what it reads (layout, settings, hooks, skills, agents, MCP are largely
there), but in how the model works inside it: what stays in its context, how the context
budget is set, what the prompt says, where Perl code can extend the loop.

## Decision

- **Raider is built first to behave like Claude Code.** Every decision about the kernel —
  the loop, the context, the tools, the prompt, the extension points — is taken for the
  project agent in a Claude Code project. This is the reference product.
- **"Behaves like Claude Code" means the model's working conditions first**: what it sees
  from earlier turns, how tool results are kept and shortened, the context budget, prompt
  and tool texts, the loop's reactions. Reading Claude Code's files the way Claude Code does
  (ADR 0019 and its followers) stays as decided and is extended where the behaviour needs
  it. Wire parity of the machine stream and ACP continues on its own cards.
- **The reference model is Claude through the Anthropic engine.** Prompt and tools are tuned
  against it. Another model family gets a deviation only where it is shown to be needed, and
  as data, not as a branch in the code.
- **Raider differs from Claude Code on purpose in one direction: it is open.** Every stage
  of the loop is a point Perl code can extend (ADR 0036), and the stock tools themselves can
  be replaced or wrapped. Where openness and likeness conflict, the default behaves like
  Claude Code and the extension changes it.
- **The assistant side is looked at later.** ADR 0002 stands: one kernel, profiles are not
  code paths, the daemon is optional. Hall, Telegram, cron and the assistant profile keep
  working and are maintained, but they do not drive a kernel decision for now. When the two
  sides conflict, the Claude Code side decides, and the cost to the assistant side is noted
  on a card instead of being designed around.

## Consequences

- Cards are ordered by this: a card that brings the model's working conditions closer to
  Claude Code outranks one that adds an assistant feature.
- A tuning card is accepted against a measure, not by taste: the parity bench that runs the
  same tasks through `claude -p` and through `raider` (`langertha-holmgang#115`).
- `CONTEXT.md`'s Vision says which side leads.
- What of the assistant behaviour is cut, kept or rebuilt is not decided here; it gets its
  own decision when it is looked at.

## Source

Maintainer decision of 2026-12-09/10 (design grilling of the base construction): "we
concentrate primarily on the Claude Code behaviour … think of Claude Code first in
everything; the assistant behaviour we look at later." Amends the reading of ADR 0002;
builds on ADR 0019.

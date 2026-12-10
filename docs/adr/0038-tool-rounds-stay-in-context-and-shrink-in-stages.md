# ADR 0038 — Tool rounds stay in the model's context and shrink in stages

- Status: accepted
- Date: 2026-12-10
- Tags: context, history, compaction, sessions, claude-code
- karr: k210 (needs k211 / ADR 0037; related k206, k208)

## Context

Raider keeps two histories. `history` is what the next model call gets; `session_history`
is the full record. At the end of a raid `_finish_raid_f` pushes into `history` only the
user messages, injections and the **final assistant text**. Every tool call, every tool
result and all intermediate assistant text of that raid go to `session_history` and the
journal only. A resume replays only the journal's `message` events (`history_messages`).

So in turn N+1 the model no longer sees what it did in turn N: which files it read, what a
command printed, what it edited. It has its own summary sentence and nothing else, and reads
everything again. Claude Code keeps the whole exchange in context until compaction. This is
the largest single difference in how the model works in raider compared with Claude Code
(ADR 0035).

Keeping everything is expensive, and tool results are where the bulk is.

## Decision

### 1. The whole exchange stays in context

Tool calls, tool results and intermediate assistant text of a raid stay in the model's
context across turns, and a resumed session gets them back from the journal. The model sees
its earlier work the way Claude Code's does.

### 2. Only tool rounds shrink; what people and the model wrote does not

Text written by the person and by the model is never shortened by anything short of a full
summary. Tool rounds shrink, in three stages, the first two without a model call:

1. **Recent tool rounds stay complete.**
2. **Older tool rounds keep the call and lose the result.** The call with its arguments
   stays; the result is replaced by a short stub that says a result was removed, how big it
   was, and that the tool can be called again if it is needed. A call never stands without
   a result, so no provider rejects the conversation.
3. **Only when that is not enough, the model summarises** (ADR 0037 §3).

### 3. Stage 2 runs in batches

Rewriting an old message changes the prefix of the conversation and discards the provider's
prompt cache from that point on (k206). So stage 2 does not run on every turn: it runs when
a threshold is crossed and then clears a batch of old results at once, so that the prefix
stays stable in between.

### 4. The journal keeps everything

Shrinking changes what the model is sent, never what is recorded. The journal (ADR 0015)
holds every call and every result in full, whatever the model's context looks like.

## Left open

Decided by the slice that builds it, recorded as an addendum:

- **How many recent rounds stay complete**, and whether the measure is rounds or tokens.
- **Which results are never stubbed** — candidates: results the model was told to keep,
  skill bodies, the last result of each file.
- **The wire format of kept tool rounds when the engine changes.** `history` holds messages
  in the active engine's wire dialect; a tool round kept from one provider is not valid for
  another (`switch_engine`, a resume with another model). Either the kept rounds are stored
  in a neutral form and rendered per engine, or they are collapsed to text on a switch. Not
  decided; the first slice must not ignore it.
- **Thinking blocks across turns** (k209): whether they are kept with the tool rounds or
  dropped at the end of a raid, per provider rule.
- **The fate of `history` versus `session_history`** once both hold the full exchange:
  one record with a view for the model, or two as today.

## Consequences

- A session costs more input tokens per call than today. It lands with the model-derived
  budget (ADR 0037) and is only economical with prompt caching (k206).
- The resume path changes: the journal's `tool.call` / `tool.result` events become part of
  what is replayed. The journal format itself does not change (ADR 0015).
- In-loop compaction as it is (`_compact_conversation`, dropping whole exchanges) is
  replaced by stage 2.
- Mid-turn input (k208) builds on this.
- `Langertha::Raider`'s `history` is public (ADR 0017); that it now carries tool messages is
  a deliberate change that `Changes` names. Knarr's `Handler::Raider` uses `raid_f` and
  `Result`; whether it reads `history` is checked before the slice lands.

## Source

Maintainer decisions of 2026-12-09/10 (design grilling, Q7 and Q15: keep it, but
effectively — compress the tool calls, not the rest). Audit of 2026-12-09. Builds on
ADR 0003, 0015, 0035 and 0037.

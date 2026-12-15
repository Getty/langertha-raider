# ADR 0036 — One Perl hook pipeline for every stage of the loop

- Status: accepted
- Date: 2026-12-10
- Tags: hooks, plugins, api, structure, claude-code
- karr: k212 (follow-ups k213, k214, k215, k174, k204, k205)

## Context

Raider is meant to be a Claude Code that Perl code can extend at every point (ADR 0035).
Today it has three ways to attach to a run, and they do not add up to that:

1. **Core's plugin chain** (`Langertha::Plugin`, public through core): `plugin_before_raid`,
   `plugin_build_conversation`, `plugin_before_llm_call`, `plugin_after_llm_response`,
   `plugin_before_tool_call`, `plugin_after_tool_call`, `plugin_after_raid`.
   `plugin_llm_call_failed` exists in core and raider never fires it; `plugin_after_raid`
   is skipped when a raid is cancelled, aborted, paused or fails.
2. **Two private slots on the engine**, `_tool_gate` (permissions, ADR 0005/0021) and
   `_tool_hook` (`PreToolUse`, ADR 0022): constructor-only, one coderef each, not a chain.
3. **Inline calls** for everything else: `UserPromptSubmit`, `SessionStart` and `Stop` in
   `Application::run_prompt`, `SubagentStart`/`SubagentStop` in `Subagent`, the task events
   in `TodoTools`.

The Claude Code shell hooks (ADR 0022) are therefore not built on a general mechanism: they
ride the plugin chain for `PostToolUse`, a private slot for `PreToolUse`, and inline calls
for the rest. Perl code has no point at all for system-prompt assembly, tool-set assembly,
the request parameters, the permission decision, compaction, session create/open/replay/
save, subagent start and stop, run start and end, prompt submit, stop, output rendering, or
the endings other than success.

A third party cannot attach either: the application's plugin list is fixed in
`Application::run_plugins`, and the only route is subclassing `Application`, which is
internal (ADR 0017).

The two modules that hold all of this are `Application.pm` (about 5000 lines, some twenty
responsibilities) and `Raider.pm` (about 3400).

## Decision

### 1. One pipeline

There is **one hook pipeline in Perl**, and every stage of a run is a named **point** on it.
Raider's own behaviour at a stage — the permission gate, the shell hooks, nested memory,
event reporting — attaches to the point the same way a third party's code does. No stage
keeps a private slot or an inline call as its only way in.

### 2. Three kinds of point

Every point is exactly one of:

- **observe** — the subscriber is told; what it returns changes nothing (logging, events,
  tracing).
- **transform** — the subscriber receives a value and returns it, changed or not: the
  prompt, the tool set, the request, a tool's arguments, a tool's result. Subscribers run
  in order, each on what the one before returned.
- **decide** — the subscriber answers allow, deny, ask, or nothing. **A deny wins, whoever
  says it**; then ask; then allow — the order of permission rules (ADR 0021), for the same
  reason. A point of this kind may also carry a transform of its input where Claude Code's
  event does (`PreToolUse` and `updatedInput`).

The order of subscribers is the order of registration.

### 3. The stages that become points

| Stage | Kind | Today |
|---|---|---|
| session create / open / replay / save / end | observe | none (`SessionStart` inline) |
| run start, run end — every ending: final, cancelled, aborted, paused, failed | observe | `plugin_before_raid`, `plugin_after_raid` (success only) |
| prompt submit | decide + transform | inline (`UserPromptSubmit`) |
| system-prompt assembly, section by section | transform | none |
| tool-set assembly | transform | none |
| conversation before a model call | transform | `plugin_build_conversation`, `plugin_before_llm_call` |
| request parameters before send | transform | none |
| model response | transform | `plugin_after_llm_response` |
| model call failed | observe | in core, never fired (k204) |
| before a tool call | decide + transform | `plugin_before_tool_call`, `_tool_hook` |
| permission decision | decide | `_tool_gate`, hard-wired |
| tool result | transform | `plugin_after_tool_call` |
| stop (the model's final answer) | decide | inline (`Stop`) |
| compaction, before and after | observe + transform | none |
| subagent start and stop | decide + transform | inline in `Subagent` |
| task created / completed | decide | callback in `TodoTools` |
| output rendering | transform | fixed `Trace` plugin and CLI output classes |

The seven hooks of core's `Langertha::Plugin` keep their names and contract; they are core's
(ADR 0017 rule 3). The table is the list of stages, not the list of names: a point gets its
name and its payload in the slice that builds it, recorded as an addendum here.

### 4. Shell hooks are an adapter

The Claude Code hooks of ADR 0022 become **one subscriber** of this pipeline: it subscribes
to the points that correspond to Claude Code's events, translates the payload to Claude
Code's input, runs the commands and translates the answer back. Claude Code's event set is
a subset of raider's points; an event Claude Code has and raider does not yet fire (k174)
is added by building the point, after which the adapter subscribes. ADR 0022's rules for
the runner — sources, matchers, merging, timeouts, the words of a denial, the Claude layout
as the condition — are unchanged.

### 5. Public API

Point names and payloads are **public and versioned** (ADR 0017): a third party's plugin
relies on them. A payload gains fields without a new version; a field removed or changed in
meaning is a deliberate change that `Changes` names. How a plugin is registered (config key,
flag, namespace, approval for a project's plugins) is k213.

### 6. The pipeline is the cut for the two big modules

`Application.pm` and `Raider.pm` are not restructured in a slice of their own. **A stage
that gets a point moves into its own module in the same slice.** The order starts with the
two that hurt most:

1. `_tool_gate` and `_tool_hook` become subscribers of the before-tool-call and
   permission points; the private slots go.
2. The run lifecycle in `Application::run_prompt` (prompt submit, session start, stop)
   becomes points; the inline hook calls go.

Each slice leaves the suite green and Claude Code's observable behaviour unchanged: the
scenario tests of the Claude layout (`t/181`, `t/200`, the hook tests) are the guard.

## Left open

Not decided here; the first slice decides and records it as an addendum:

- **Where the raider-only points live.** Core's `Langertha::Plugin` is the existing base
  class of every plugin. Either the new points are raider's (a raider plugin base class that
  extends core's, no core change) or core grows them (a card on core's board, skill
  `langertha-coordination`). The author's proposal, not the maintainer's decision: raider's
  own base class, because the points are about raider's run, session and permissions, which
  core does not know.
- **The names of the points** and whether Claude Code's event names are reused where a
  point corresponds to one.
- **Whether a subagent runs the same subscribers as its parent** or its own set (related:
  k205, one builder for both).
- **Errors in a subscriber**: whether a dying subscriber fails the run, is reported and
  skipped, or depends on the kind of point.

## Consequences

- Replacing or wrapping a stock tool (k214) and swapping the file backend (k215) are built
  on the tool-set point and are not possible before it exists.
- The permission gate becomes a subscriber like any other, but it stays the place where
  "permissions never come from prompts" (ADR 0005) is enforced: a plugin can deny or ask at
  the decide point; whether a plugin's allow may lift a deny rule is the same question ADR
  0022 §4 answered for shell hooks (it may not), and that answer holds for Perl subscribers.
- Langfuse tracing, today woven through the loop in `Raider.pm`, can become a subscriber
  once the points it needs exist. Not part of the first slices.
- More points mean more calls per iteration. A point with no subscriber must cost next to
  nothing; that is a requirement on the implementation.

## Source

Maintainer decisions of 2026-12-09/10 (design grilling of the base construction, Q3, Q14,
Q20); the read-only audit of the same day (loop, extension points, hook coverage, structure).
Builds on ADR 0005, 0017, 0021, 0022 and ADR 0035.

## Update (2026-12-15, retry)

`Langertha::Raider`'s constructor-only `_on_retry` slot (k203), through which the
application reports `model.retry`, is a future **observe** point of the pipeline ("model
call failed, sent again"), next to the "model call failed" row of §3. Until the pipeline
exists it stays the private slot it is.

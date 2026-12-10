# ADR 0039 — Stock tools have two names and can be replaced or wrapped

- Status: accepted
- Date: 2026-12-10
- Tags: tools, claude-code, extension, naming
- karr: k214 (needs k212 / ADR 0036, k213; related k215)

## Context

In every layout mode the model sees raider's own tool names — `read_file`, `edit_file`,
`bash` — with raider's arguments (`path`, a timeout in seconds). ADR 0018 and 0025 built a
translation table (`ToolNames`) so that hooks and permission rules can speak Claude Code's
names (`Read`, `Edit`, `Bash`, `file_path`); they never renamed anything for the model. A
Claude Code project's skills, `CLAUDE.md` and agent files name the tools the Claude way,
and the model has to translate in its head.

A stock tool also cannot be replaced. When two sources offer the same name the first in
gather order wins and the other is dropped with a warning (`_gather_tools_f`); a configured
MCP server is always `mcp__server__tool` and never collides (ADR 0029). The only wrap that
exists is internal (`_follow_working_root`). Claude Code has no way to replace a built-in
tool at all; raider is meant to (ADR 0035): the maintainer's case is virtualising `Read`
and `Write`.

## Decision

### 1. Two names, no translation layer

Every stock tool that has a Claude Code counterpart has **two names of equal standing**: its
raider name and its Claude name (`read_file` / `Read`). Raider resolves either to the same
tool, everywhere a tool is looked up by name. There is no mapping step between "the name
inside" and "the name outside": the person knows which setup they run and uses its names.

A tool without a Claude counterpart (`list_files`, `multi_edit`, `bash_output`, the perl,
hall and cron tools) has its raider name only.

### 2. What the model sees follows the layout

- **Claude layout**: the Claude name, **Claude's arguments** (`file_path`, a timeout in
  milliseconds, `task_id`, …) and descriptions that speak those names.
- **raider layout** and the others: the raider name and raider's arguments, as today.

### 3. A call is recorded under the name the model used

The journal, the machine stream and the events carry the name and the arguments **as the
model called the tool**. In the Claude layout that is `Read` with `file_path`; in the raider
layout `read_file` with `path`. A session resumed in the other layout still resolves,
because both names are known.

### 4. Replacing and wrapping

An extension that registers a tool under a stock tool's name — **either name** — replaces
that tool, in every layout, the Claude layout included.

- The replacement is **handed the original** and can call it: wrapping is the normal case,
  rewriting the exception.
- **Description, schema and execution are replaceable one by one**; what the extension does
  not give stays the original's.
- Permission rules, hooks, tool effects and the concurrent-read marking keep matching by
  name, so the replacement inherits them unless it declares otherwise.
- `/context` and `config explain` show which tool was replaced by what.

### 5. Who may replace

- From the **person's scope** — home config, a flag, the person's own plugin — always.
- From a **project** only when the person allowed it: a switch in the home config, per
  workspace, after the pattern of `project_tools` and `mcp_approvals`. Off by default, so a
  fresh clone cannot swap a stock tool by accident. This is a guard against surprise, not a
  security boundary: what is in the person's scope is everywhere anyway.
- A configured MCP server stays `mcp__server__tool` and never displaces a stock tool.

## Left open

Decided by the slice that builds it, recorded as an addendum:

- **Which form a wrapper is called with** when the model used the other name's arguments:
  the form of the name it registered under, or always one. (The author's proposal, not the
  maintainer's decision: the form of the name the extension registered under, so a wrapper
  written for `Read` gets `file_path` whatever the layout.)
- **What "the original" is** for a tool that runs through an `async_tools` handler today
  (`bash`, `agent`, `send_message`), for the per-working-root file tools (ADR 0032), and for
  a subagent, which builds its own file and search tools. A replacement must reach all of
  them; a wrapped `bash` must not silently lose Loadguard or the background shells.
- **Several replacements of one name** (home plugin and project plugin): a chain in
  registration order, or a conflict.
- **`ask_user`**, whose Claude shape (`AskUserQuestion`) has no lossless mapping.
- **Result and prompt texts that name a tool** ("Use read_file …"): they follow the name
  the model sees.

## Consequences

- The names in the journal and the machine stream depend on the layout. Both are public
  formats (ADR 0013, 0015, 0017); this is a deliberate change that `Changes` names. A
  consumer of the stream sees `Read` or `read_file` for the same tool.
- Everything keyed on the raider name has to resolve both: the permission rule families and
  path tools, tool effects, hooks, the agent files' `tools:` lists, `async_tools`, the
  concurrent-read registry, slash commands, the ACP permission kinds. `ToolNames` becomes
  the alias table those look-ups share rather than a translator at two call sites.
- Hooks and permission rules already speak Claude's names in the Claude layout (ADR 0021,
  0022); with this ADR the model, the journal and the person's rules use the same words.
- Built on the tool-set point of the hook pipeline (ADR 0036) and on plugin registration
  (k213); not possible before them. The Claude names for the model (§1–§3) do not need the
  pipeline and can land first.
- Many tests name tools; the scenario tests of the Claude layout change their expected
  names.

## Source

Maintainer decisions of 2026-12-09/10 (design grilling, Q9, Q17, Q18, Q23–Q25, Q28): no
mapping — the person knows their setup; replace under either name; record what the model
used; "we probably have zero users", so the public formats may change. Research of
2026-12-10 on how tools are built, named and dispatched. Builds on ADR 0005, 0018, 0025,
0029, 0035, 0036.

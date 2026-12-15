# Langertha::Raider — CLAUDE.md

## Status: assembled, redesign decided, implementation starting

The extraction is done: this dist ships the `Langertha::Raider` engine (from `langertha`
core) plus the former `App::Raider` CLI/Hall/ACP app as `Langertha::Raider::*`
(`App::Raider` → `Langertha::Raider::CLI`; the six old `App::Raider*` names ship as
reserved stubs). Sibling-dist pattern like `langertha-knarr` / `langertha-skeid`
(`requires 'Langertha'`, never the other way round). Repo: github.com/Getty/langertha-raider.

The code works but is structurally messy; the redesign is decided and lands in small
vertical slices. Where things live:

- **`CONTEXT.md`** — vision and vocabulary. Read before any non-trivial change.
- **`docs/adr/`** — every decision. Anything not recorded there is not decided.
- **karr board** — all open work, defects and slices (`karr list --compact`).
- `docs/RAIDER-REDESIGN-HANDOFF.md` — frozen research input the ADRs cite (fixtures
  F01–F40, prompts). A proposal, not a spec. Its "S0" (`STATE-AND-VISION.md`) and the
  old `TODO.md` / `MIGRATION-FROM-LANGERTHA.md` were folded into the above and removed;
  read them via `git show f939a69:<file>` if ever needed.

Don't create new planning/status files in the repo root: decisions become ADRs, open work
becomes tickets.

## Delegation

Delegate behavior-relevant code to the right agent instead of touching it yourself —
the principle is the bundle rule `.claude/rules/.local.agent-delegation.md`, the lanes
are in `.claude/rules/raider-rules.md`.

| Task | Agent |
|---|---|
| Implement / refactor / debug behavior-relevant code | `raider-worker` (default) |
| Standalone binary: packing, `scripts/*-binary*.sh`, release-binaries workflow, packed-only failures | `raider-binary-worker` |
| Write/extend tests | `raider-test-writer` |
| Commits, `Changes`, card → done, pre-release audit | `raider-release-manager` |
| Read-only research, audit, gap analysis | `raider-worker` ("read-only, change nothing") |
| Provider reality before a plan or ADR — read-only | `langertha-llm-advisor` (shared, from core) |

`OWNERS` maps every path to its one write owner — look it up before delegating or reviewing.

Every subagent is a team agent (`raider-*` or the shared `langertha-llm-advisor`) — never
the built-in `general-purpose`/`Explore`/`Plan`.

The agents carry their skills via `skills:` (see `.claude/agents/`); the main
agent delegates rather than loading them. Two skills are this repo's own and tracked:
`raider-core` and `raider-single-binary` (`.claude/skills/`). All other skills, the shared
advisor (`.claude/agents/.local.langertha-llm-advisor.md`) and the house rules (bundle
`getty-cpan-dist@getty` → `.claude/rules/.local.*.md`) are installed by skilletor from
`.claude/skilletor.json` (sources getty, karr, langertha) — gitignored build artifacts;
change them in their source repo and `skilletor sync`, never edit the installed copy.
Raider-only rules: `.claude/rules/raider-rules.md`. Work that touches core or another
sibling: skill `langertha-coordination`.

# Raider House Rules

The shared house rules come from skilletor — bundle `getty-cpan-dist@getty`: engineering
discipline, the delegation lock, the publish gate, karr coordination, CPAN release. They load
as `.claude/rules/.local.*.md`; if they are missing, run `skilletor sync` and publish nothing
until they load. This file adds what is true only here, and wins where it differs. Skill
content is never restated here: the agents get their skills force-loaded via `skills:`.

## Agent team

| Task | Agent |
|---|---|
| Implement / refactor / debug behavior-relevant code | `raider-worker` (default) |
| Standalone binary: packing, verify-binary, packed-only failures | `raider-binary-worker` |
| Write/extend tests | `raider-test-writer` |
| Commits, `Changes`, card → done, pre-release audit | `raider-release-manager` |
| Read-only research, audit, gap analysis, codebase sweep | `raider-worker` (say "read-only, change nothing") |
| Provider reality before a plan or ADR (wire quirks, tool calling, models) — read-only | `langertha-llm-advisor` (shared, from core) |

`OWNERS` (repo root) is the authoritative write map: before assigning and before review, look up every touched path in it; an unknown owner is fixed in `OWNERS` first.

Behavior-relevant = runtime behavior, public API, the agent loop, MCP tool calling, CLI/Hall/ACP
behavior, tests, performance. Pure prose docs and `Changes` notes are not.

## Langertha family

Raider is one of the Langertha sibling distributions. Ownership, the one-way dependency on
core, filing a core need on core's board, pins and release order: skill
`langertha-coordination`. Cross-repo work is a card on that repo's board, never a direct edit.

## Release

Here the dzil release is bigger than CPAN. Without `DZIL_DOCKER_API_SKIP=1` every `dzil build`
and `dzil test` also builds the `raudssus/raider` image through the container engine at
`DOCKER_HOST` (bundle Docker::API, see `dist.ini`) — a heavy run, only when the image itself is
to be checked; `DZIL_DOCKER_API_SKIP=1 dzil build` / `dzil test` are fine anytime. `dzil
release` uploads to CPAN, pushes the Docker Hub image and creates a GitHub release; the same
go-ahead covers a standalone `docker push` and `gh release`. For anything heading toward
release: stop and ask.

## Deviations from the house rules

- **Public tracker (`github.com/Getty/langertha-raider`; the old `Getty/raider` is archived) —
  not even reading on your own initiative.** No listing, viewing, commenting, editing, closing
  or creating unless the user explicitly says to handle a specific item, and every write is
  confirmed first.
- **Before new code** also read `CONTEXT.md`, the relevant ADRs in `docs/adr/`, the karr
  ticket, and the nearest analogous module in `langertha-knarr` or `langertha-skeid`.

## Raider-specific hazards

Mechanism and background: skill `raider-core`. These are the locks:

- **Decided means an ADR.** Do not invent architecture beyond what `docs/adr/` records — flag
  gaps as karr tickets or questions instead of guessing. Work in the small slices the tickets
  describe; no big-bang rewrite.
- **Don't move the core tool-calling foundation** (`Role::Tools`, `Plugin.pm`, `Chat.pm`, …)
  into this repo; it's shared, not Raider-specific.
- **Naming is resolved:** `Langertha::Raider` = engine + main_module, the CLI is
  `Langertha::Raider::CLI`. Old `App::Raider*` names are reserved stubs only — never put code
  back there.

## Perl specifics — reference, don't restate

Module loading, Moose house patterns, cpanfile versioning, POD directives, MCP protocol
details, and commit style live in the briefed skills (`getty-perl-core`, `perl-ai-langertha`,
`getty-perl-moose`, `perl-io-async-future`, `perl-mcp`, `getty-perl-release-author-getty`,
`getty-git-commit-style`). Do not duplicate that content here.

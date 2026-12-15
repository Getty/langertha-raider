# ADR 0041 — A host an untrusted source chose never gets the person's keys

- Status: accepted
- Date: 2026-12-15
- Tags: security, config, engines, mcp
- karr: k237 (maintainer decision, option a); applied in k238, k239, k240, k241, k242

## Context

Raider reads the person's API keys from several places: the environment (`OPENAI_API_KEY`,
`LANGERTHA_<NAME>_API_KEY`, `LANGERTHA_ENGINE_<NAME>_API_KEY`, the web search and Langfuse
keys), `api_key:` of the home config, and the constructor / `-k` / `-o api_key=`. The host
the key goes to can come from somewhere else: a `url:` in a project's `.raider.yml` or
`.raider/config.yml`, a `config_file:` with `engine.base_url`, a `langfuse_url:`, the `url` and
`headers` of a project's MCP server, or a project's `.claude/settings.json` `env`. A cloned
repository carries those files, so whoever wrote it chose the host.

Before this ADR, a project `url:` plus a key in the environment sent the key to the
project's host. Core Langertha 0.600 refuses the legacy key for a url its own config moved
(`LANGERTHA_ENGINE_<NAME>_URL`, `engine.base_url`; k218). A url passed to the constructor
gets no such check, so core still read `LANGERTHA_<NAME>_API_KEY` itself.

## Decision

**A host chosen by a source the person did not write never gets a key the person holds.**
The maintainer chose this (option a of k237) and asked that every path be audited by the
same rule.

- The person's own sources are the environment, the home config, the constructor, `-k`,
  `-o …`, and the CLI's arguments. A project's files, a cloned repository, the Claude
  settings' `env` and anything a client or a model sends are not.
- **Engine url (k237).** When the url comes from the project (`url:` of the project file
  or a `config_file:` it names whose `engine.base_url` sets the url), `engine_args` passes
  `api_key => undef`, so the engine class reads none from the environment either. Only a
  key the caller gave (`-k`, `-o api_key=`) or the project file itself gave still goes
  there. A `url:` of the home file and `-o url=` are the person's own.
- **Langfuse (k238).** A `langfuse_url:` from the project file turns Langfuse off
  (`langfuse_enabled => 0`), unless both Langfuse keys are the project's own or the
  caller's. Otherwise core would fill the person's keys from the environment and send
  them, and the prompts, to the project's host.
- **MCP servers (k241).** Every key raider reads itself expands to the empty string in a
  remote server's `url` and `headers` (ADR 0029 §4, update).
- **Claude settings `env` (k242).** A `CLAUDE_CONFIG_DIR` that only a project's settings set
  does not count as the person's. MCP approvals use the value from before `apply_env`
  (ADR 0029, update under the approval table).
- **Project `plugins:` (k239).** A `plugins:` of a project's `.raider.yml` or
  `.raider/config.yml` (top level, `default:` or an engine section) is not passed to the
  engine and nothing of it is constructed: core loads any `+Class` and hands it the
  engine's arguments. `config explain` lists it as ignored; a `plugins:` of the home file
  and `-o plugins=` still pass. A project can bring plugins only once it can be approved
  for them (k213).
- **Claude settings `env` (k240).** The `env` of a project's `.claude/settings.json` and
  `.claude/settings.local.json` is applied only in a trusted folder (ADR 0029 §7 trust,
  computed from the person's own environment before any `env` is applied); the user's own
  settings `env` applies everywhere (ADR 0019 §3, update).
- What the person passes explicitly wins. Raider never blocks a key the person handed to a
  host they named.

## Consequences

- A project that relied on the person's environment key for its own `url:` now gets no
  key. The engine then fails with the provider's auth error. The fix is a `-k`, `-o
  api_key=` or `-o url=` by the person, or an `api_key:` in the project file.
- A project that loaded engine plugins from its own config file loses them; the person
  puts them in the home file or passes `-o plugins=`.
- A project whose `.claude/settings*.json` `env` raider used to apply gets it only after
  the folder is trusted in Claude Code (or the person sets the variables themselves).

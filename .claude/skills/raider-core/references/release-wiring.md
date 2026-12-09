# Release wiring — what `dist.ini` adds to the bundle

`dist.ini` is `[@Author::GETTY]` plus what this repo adds:

- `.claude/`, `CLAUDE.md`, `CONTEXT.md`, `.github/` and `misc/agent-context/` ship with the
  dist (the bundle default). `gather_exclude_match` keeps `^docs/`, `^scripts/`, `^maint/`
  and `^assets/` out — `Git::GatherDir` gathers every tracked file, so a new top-level
  directory ships unless it gets its own line.
- `docker_image = raudssus/raider` with `docker_tags = latest %V %v` — the bundle's
  Docker::API talks to the container engine at `DOCKER_HOST` over the Engine HTTP API (no
  docker binary; rootless Podman works) and builds the image from the built dist in
  **every** build — `dzil build`, `dzil test` and `dzil release` alike.
  `DZIL_DOCKER_API_SKIP=1 dzil build` skips the engine contact; `dzil release` refuses to run with it.
- `GitHub::CreateRelease` publishes the GitHub release once the tag is pushed: the Changes
  section as notes, the CPAN tarball attached, the token from `~/.github-identity`. **Never
  create the release from `run_after_release`** — that hook runs before the tag exists, so
  `gh` puts the tag on the old remote head and `Git::Push` then fails on it.
- No build arguments are passed: `RAIDER_DOCKER_BUILD_ARGS` is gone. The published image is
  the Dockerfile's **last** stage (`runtime-root`) — keep it last, the bundle builds no
  other. The GitHub release is what fires `.github/workflows/release-binaries.yml`.
- The standalone binary is a separate lane: `scripts/build-binary.sh` (PAR::Packer) plus
  `verify-binary.sh` and `check-binary-libs.sh`. That is skill `raider-single-binary` and
  `raider-binary-worker`'s lane — not this one's.

Where Langertha-Raider falls in the family's release order, and the rule that a release
pinning an unreleased core goes out after that core: skill `langertha-coordination`.

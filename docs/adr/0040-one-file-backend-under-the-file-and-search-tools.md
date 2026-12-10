# ADR 0040 — One file backend under the file and search tools

- Status: accepted
- Date: 2026-12-10
- Tags: tools, files, extension, virtualisation
- karr: k215 (needs k212 / ADR 0036, k214 / ADR 0039)

## Context

The maintainer wants to virtualise reading and writing — the model works on files that are
not on the local disk, or not as they are there. Claude Code cannot do that. Wrapping
`Read` and `Write` one by one (ADR 0039) is not enough: `edit_file`, `multi_edit`,
`list_files`, `glob` and `grep` would still see the real disk, and the model would get two
worlds that contradict each other.

Today the file and search tools reach the filesystem directly (`Path::Tiny`, `opendir`,
`stat`), and so do the things around them: the path resolution and confinement, the
read-before-write state (ADR 0023), and the permission policy's own path checks. `grep`
shells out to ripgrep when it is installed and falls back to an in-process Perl search;
`read_file` hands a real path to `pdftotext` for page ranges. A subagent builds its own
file and search tools from the application's builders.

The operations the file and search tools actually use are few: exists, is-file, is-dir,
is-symlink, stat (size, modification time), read bytes, write bytes, make directories, list
a directory, resolve a real path.

## Decision

### 1. One backend, replaceable as a whole

There is **one file backend** beneath every file and search tool — `read_file`,
`write_file`, `edit_file`, `multi_edit`, `list_files`, `glob`, `grep`. The default backend
is the real disk and behaves exactly as today. An extension replaces the backend as a
whole, and then all of these tools work on it consistently.

Wrapping a single tool (ADR 0039) stays for one-off cases.

### 2. What goes through the backend in the first step

**What the model does through the file and search tools**, including what belongs to those
calls: path resolution and confinement, and the read-before-write state.

**Not through the backend, still from the real disk:** the project context raider loads
itself — `CLAUDE.md` and nested memory, skills, agent files, settings, configuration — and
the session journal. Whether the project context should come from a backend too is a later
decision of its own.

### 3. Search and PDF on a backend that is not the real disk

- `grep` runs **in Perl over the backend's read and list operations**, unless the backend
  brings a search of its own. Ripgrep is used only on the real disk.
- A PDF page range needs `pdftotext` on a real file; on another backend `read_file` says it
  is not available there.

### 4. Bash is the extension's business

`bash` and the background shells always work on the real disk and do not see a virtual
file. Raider builds no rule of its own for that: the extension **replaces `bash` or
switches it off** (ADR 0039). A backend can declare that it is not the real disk; then a
note goes into the prompt saying so. Nothing more.

## Left open

Decided by the slice that builds it, recorded as an addendum:

- **Whether the backend sits below the path logic or owns it**: realpath, symlink rules and
  confinement to the working root are spread over six places today (the file tools, the
  search tools, `PathConfine`, the permission policy, `Role::RealPath`, slash commands).
- **The permission policy's path checks** (`outside_paths`, the main-checkout refusal, the
  Read-rule hider of the search tools) resolve against the real disk, independent of the
  tool. Against a backend they must ask the backend, or they check paths that mean
  something else.
- **Read state against a backend**: what modification time, size and content hash mean
  there, and the seeding from instruction files that were read from the real disk.
- **One backend per application, per working root or per subagent**, whether it can change
  in a session (`/reload`), and what `enter_worktree` (ADR 0032, git on the real disk) does
  with a backend that is not the disk.
- **What hooks are told**: their input carries `cwd` and an absolute `file_path` that mean
  nothing outside the real disk.
- **The exact operation set** of the backend interface and whether a backend may offer
  optional ones (search, native glob).

## Consequences

- The file and search tools stop calling the filesystem directly; every such call goes
  through the backend. With the default backend nothing changes for the model.
- A subagent must get the same backend as its parent — the builders it uses take it, not
  the mounted tool objects (related: k205).
- A virtual backend without a replaced or disabled `bash` gives the model two worlds. That
  is the extension author's responsibility, and the prompt note is the only help raider
  gives.
- NestedMemory reacts to a file tool's `path` and reads the nested `CLAUDE.md` from the
  real disk; by §2 it keeps doing so, which is wrong for a path that exists only in the
  backend. Accepted for the first step; noted for the later decision on project context.
- Built on the tool-set point of the hook pipeline (ADR 0036) and on ADR 0039; not possible
  before them.

## Source

Maintainer decisions of 2026-12-09/10 (design grilling, Q17, Q21, Q22, Q26, Q27):
"important for me is that I can virtualise read and write — that does not work with Claude
Code"; bash is switched off or replaced by the extension. Research of 2026-12-10 (file
access inventory). Builds on ADR 0023, 0032, 0035, 0036, 0039.

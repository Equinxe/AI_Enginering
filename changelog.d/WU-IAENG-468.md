### Added

- The installation writes the project's contract and its state file. `setup-project-bootstrap.sh`, step 1 of `setup-project.sh`, writes a minimal `CLAUDE.md` from the block of `Templates/PROJECT_CLAUDE.md`, so the adoption commit carries it: the sections that need no answer about the project, every framework path written under the framework's path from the project root, and a To Complete section that lists what the contract Work Unit adds. It also writes `.ia-engineering/SESSION_STATE.md`, gitignored, with its Blocked On and Governance Deviations in Force sections, through `create-session-state.sh --at-install`, before the first commit (#560, WU-IAENG-468)

### Changed

- Neither file is ever overwritten, `--force` included: an existing `CLAUDE.md` or state file is left byte for byte and one line says so, and a second run changes nothing. No `CLAUDE.md` is written beside a `.claude/CLAUDE.md`, or where an `AGENTS.md`, tracked or not yet, would stop being read, whatever the case of either name (`Claude.md`, `Agents.md`). A template missing or changed in shape fails the bootstrap, nothing written (#560, WU-IAENG-468)
- `setup-project-bootstrap.sh` run from a framework that is not inside the project now exits 1, `--dry-run` included, where it exited 0: the contract names the framework by its path from the project root, so it is not written, and the run says why (#560, WU-IAENG-468)

### Notes

- A project that adopted an earlier version keeps its `CLAUDE.md` and its `.ia-engineering/SESSION_STATE.md` as they are when it re-runs `setup-project-bootstrap.sh <stack>` at the upgrade: each is reported `already exists: left as it is, byte for byte`. A project that still has neither gets both from that run: commit the new `CLAUDE.md` with the files that run installed, never the state file, and have the contract Work Unit complete the contract (#560, WU-IAENG-468)

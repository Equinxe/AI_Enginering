### Fixed

- `Registry/work-units.yml`: the 87 unquoted `title:` values that held ` #`, which YAML reads as the start of a comment, are quoted in double quotes, with no character of the text changed. A YAML reader no longer cuts them at the first ` #`; each one reads back to its exact text and the file parses (#589, WU-IAENG-480)

### Documentation

- `Adapters/ai-runtimes/claude-code/hooks/README.md`, Generic Dispatch Guard, and `Adapters/ai-runtimes/claude-code/TROUBLESHOOTING.md`, entry D, say that `block-generic-dispatch.sh` covers the `Agent` and `Task` tool only: a skill with `context: fork`, a background session and `claude -p` do not go through it (#589, WU-IAENG-480)
- `Governance/TROUBLESHOOTING.md`, entry Y: after adding from a local clone, `git submodule update --remote` also needs `-c protocol.file.allow=always`, because git runs its fetch on behalf of the project. A `git fetch` run by hand inside the submodule does not need it (#589, WU-IAENG-480)
- `Core/CONTEXT_BUDGET.md`: the Read First paragraph says the document is read first and that the Main Agent re-reads its conduct after every compaction, and rule 3 gives the measured size of `Core/` (163,904 characters, about 41 k tokens, 22 Dec 2026). Core change approved by the Director (`Governance/CONTRIBUTING.md` section 4) (WU-IAENG-480)
- The next milestone is named Économie, targeting v0.0.18, in `VERSION.md`, `CLAUDE.md`, `README.md` and the registry entries that read `TBD` (WU-IAENG-480)

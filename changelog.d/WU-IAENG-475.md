### Changed

- Every generated Employee caps its own context. `generate-agents.sh` writes `autoCompactWindow: 150000` and `maxTurns: 150` into each agent's frontmatter, from one named constant each. On the first project that adopted v0.0.16, re-reading the context on every call was about 99 % of the tokens spent. Nine of its 30 subagents made more than 300 calls each, grew to 600k to 955k tokens of context and made 83 % of the agents' reads (1.4B of 1.68B). A replay put a 150,000 cap at about 60 % fewer agent reads. The main session keeps the model's 1M window (WU-IAENG-475)

### Added

- `hooks/block-generic-dispatch.sh`, a `PreToolUse` guard on `Agent` (and `Task`, its earlier name). It refuses a subagent dispatch whose type is empty, `general-purpose` or `fork`, none of which carries an Employee or the cap, with one line naming `Core/MAIN_AGENT_CONDUCT.md`, Dispatch Discipline. Every other type passes, and an unreadable payload fails closed. All nine of those subagents were `general-purpose` (WU-IAENG-475)

### Notes

- Upgrading a project installed at v0.0.16: re-run `generate-agents.sh`, which the session start asks for, since the agents change, then `install-hooks.sh`, which adds the new `PreToolUse` group beside the project's own entries. A Claude Code older than 2.1.296 ignores `autoCompactWindow`, and one older than 2.1.246 does not mark a `maxTurns` stop as partial; the agents still load there (WU-IAENG-475)

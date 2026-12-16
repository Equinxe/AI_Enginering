### Changed

- The session start says plainly when the project's contract is missing while work has landed. `session-start.sh` reads the contract as `setup-project-bootstrap.sh` does: `CLAUDE.md` or `.claude/CLAUDE.md`, whatever the letter case of the name, is the contract, and an `AGENTS.md` or a framework outside the project are the installer's two other answers. With no contract and commits landed since the adoption commit, item 1 is a WARNING: the number of commits, merges not counted, that no contract of the project is loaded in the session or its subagents, and the command that writes the minimal `CLAUDE.md` and the state file, run as printed from the project root, with the recorded stack when it is one of the installer's. With an `AGENTS.md` it says what `Templates/PROJECT_CLAUDE.md` says for that case, and with a framework outside the project that the bootstrap refuses there, never a command. Before the adoption commit, or when the count cannot be known (not a work tree, a shallow clone, files installed and never committed), the line stays neutral. It appears at every start and after every compaction (#560, WU-IAENG-469)
- One order, contract first: with no contract, the state file's line says to create it after the contract, where it said "before any other action" after every compaction, against the Director's order (#560, WU-IAENG-469)

### Notes

- The adoption commit is the oldest commit of the history that added `.ia-engineering/stack`. A project whose history never committed that file gets no warning, only the neutral line (#560, WU-IAENG-469)

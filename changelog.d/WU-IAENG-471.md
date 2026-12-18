### Changed

- The Main Agent's conduct is no longer read once. `Core/MAIN_AGENT_CONDUCT.md` has a new section, Re-reading This Conduct: the Main Agent reads it in full at the start of a session and again after every compaction, before it dispatches anything, compares what it did since the last reading with it, says "Re-read: MAIN_AGENT_CONDUCT. Deviations: none." or the list, and writes each deviation in the state file with the condition that ends it. On the first adopter of v0.0.16 it was opened once in two days and five compactions, and a re-read the Director asked for found five deviations within minutes (#561, WU-IAENG-471)
- The session start asks for that reading on every source, and after a compaction, and only then, adds one line asking for the re-read now and for the line that names the deviations (#561, WU-IAENG-471)
- An Employee's first read is `Core/AGENT_CONDUCT.md` in full: Read First names it as item 1, and its line becomes "Read: AGENT_CONDUCT, brief WU-…, Standards …, SESSION_STATE (dated …). Doing: …". Each generated agent asks for it first and names it in that line; none of the first adopter's 31 subagents had opened it (#561, WU-IAENG-471)

### Notes

- The agents change: after the upgrade, the session start names them as stale and gives the command that regenerates them, as for any framework upgrade (#561, WU-IAENG-471)

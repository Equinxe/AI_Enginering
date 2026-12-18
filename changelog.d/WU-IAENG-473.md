### Added

- `Core/MAIN_AGENT_CONDUCT.md`, a section Gestures Reserved to the Director: the actions that belong to the Director alone (a label that approves, the acceptance of a High or Critical risk, a merge to `main`, a tag, what the runtime's permissions deny to an agent) are named in the plan and the brief before the work, asked in one list at the end of each round with the ready command, the date first asked and the Work Units that wait; the queue puts first the work no gesture blocks; the state file's Blocked On carries the same list; a gesture is never obtained another way, and a delegation exists only as a line of the Director's decision log (#563, WU-IAENG-473)

### Changed

- `Core/MAIN_AGENT_CONDUCT.md`, Presenting a Decision to the Director, item 5: in an adopting project, an answer that decides a rule or a choice becomes the next line of `.ia-engineering/DIRECTOR_DECISIONS.md` in the commit of the first Work Unit that applies it, and later briefs cite its identifier (#562, #563, WU-IAENG-473)
- `Templates/EMPLOYEE_BRIEF.md` gains a Director's gestures needed line, and `Templates/SESSION_STATE.md`'s Blocked On asks for the date first asked and the ready command of each entry (#563, WU-IAENG-473)

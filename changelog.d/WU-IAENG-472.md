### Added

- `Templates/DIRECTOR_DECISIONS.md`: an adopting project keeps one versioned log of the Director's decisions, `.ia-engineering/DIRECTOR_DECISIONS.md`, committed. One line per decision, with an identifier that never restarts, the date, the Director's words quoted word for word, a status and what replaces it. A rule the Director gives is a line there first and `CLAUDE.md` cites it; a brief cites the identifier, never the conversation; a review covers the lines added; a line is replaced, never rewritten. The template says what never goes in it: secrets, real data, a deviation in force, which stays in the never-committed state file (#562, WU-IAENG-472)

### Changed

- `Templates/PROJECT_CLAUDE.md`, `Templates/EMPLOYEE_BRIEF.md`, `Templates/SESSION_STATE.md`, `Workflows/ONBOARDING.md` and `Workflows/CODE_REVIEW.md` point to the log: the contract's Director section names it, a brief lists the decisions a Work Unit applies by identifier, an answered Blocked On entry becomes a line of the log, onboarding creates the log with the contract's first rule from the Director or names in `CLAUDE.md` the log a project already keeps, and a review of the log reads only what a change adds (#562, WU-IAENG-472)

### Notes

- A project that adopted an earlier version gets the log's pointer in its `CLAUDE.md` only by hand: copy the new last paragraph of the Template block's `# Director` section of `Templates/PROJECT_CLAUDE.md` into its own `# Director` section, framework paths written as its other sections write them. The installer never rewrites an existing `CLAUDE.md` (#562, WU-IAENG-472)

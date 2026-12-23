### Changed

- `Templates/PROJECT_CHARTER.md` has twelve sections, one for each Phase A question of `Workflows/PROJECT_BOOTSTRAP.md`: Section 12, What Counts as Proof, was missing. It is stored in `.ia-engineering/PROJECT_CHARTER.md`, beside the domain glossary and the Director decision log, not in a root `Governance/charters/` folder (#571, F11, WU-IAENG-503)
- `Templates/PROJECT_GLOSSARY.md`: a term with several meanings keeps one section with one scope block for each meaning, and a use that fits no scope is a question (#571, F12, WU-IAENG-503)
- `Workflows/ARCHITECTURE_DECISION.md`: the Stack Decision ADR of a new project informs no Engineering Manager, a role that Onboarding Step 4 activates after it; the ADR is that step's input (#571, F14, WU-IAENG-503)
- `Templates/DIRECTOR_DECISIONS.md` and `Workflows/ONBOARDING.md`: rounds of questions are numbered continuously across the project (#571, F13, WU-IAENG-503)
- `Templates/TEST_PLAN.md` and `Workflows/FEATURE_DEVELOPMENT.md` Step 7: the on-screen acceptance of every list or table view uses a realistic volume of rows (several dozen at least) and the users' real screen size (#571, C42, WU-IAENG-503)

### Notes

- Not taken, for the Director or Core: F31, F40, C2, F42. The Clarification Round template in `Employees/Specialized/BUSINESS_ANALYST.md` still reads `[N]` and is compatible with the continuous numbering; `Adapters/scripts/validate-framework.sh` still exempts `Governance/charters/` from its path check, now unused.

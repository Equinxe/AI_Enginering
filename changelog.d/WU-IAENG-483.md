### Changed

- The documents now say that the installer (`setup-project-bootstrap.sh`) writes `.ia-engineering/SESSION_STATE.md` even where it writes no `CLAUDE.md`: in a project that has an `AGENTS.md`, and when the contract could not be written. The session state is never lost (Director decision, 22 December 2026, item 1 of #589). `Templates/SESSION_STATE.md`, `Workflows/ONBOARDING.md`, `Workflows/PROJECT_BOOTSTRAP.md`, `README.md`, `Adapters/README.md` and the hooks README carry the exception to the order "contract first, then the state file". No script or hook changed.

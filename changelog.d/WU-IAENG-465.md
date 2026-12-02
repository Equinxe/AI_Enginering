### Added

- `/ia-init`: once the framework is a submodule (`git submodule add https://github.com/Equinxe/AI_Enginering ia-engineering`), a new project types `/add-dir ia-engineering` then `/ia-init` in Claude Code (v2.1.257 or later), once, and the framework is installed. The skill ships in the framework at `.claude/skills/ia-init/`, so nothing is installed at the user's level. It runs README's two checks, pins the latest release tag and says which (a tag of the release form whose commit is on the framework's `main`: any other tag is never checked out), asks the stack, runs `setup-project.sh` once and points at `/create-project`. An existing repository is not automated: it says so and points at the adoption route. It never upgrades (#554, WU-IAENG-465)
- `Adapters/scripts/setup-project.sh <stack>`: the four installation scripts (`setup-project-bootstrap.sh`, `generate-agents.sh`, `install-hooks.sh`, `install-skills.sh`) in one command, announced, then run in order. Each step's refusals reach the terminal unchanged. It stops at the first step that fails, naming it and its exit status, and says how to resume. It never forces anything and writes nothing of its own, so running it again resumes. Before step 1 it refuses a `core.hooksPath` that is not the framework's own hooks (#554, WU-IAENG-465)

### Changed

- README Getting Started gives the short route first (`git submodule add`, `/add-dir ia-engineering`, `/ia-init`) and keeps the manual route for another runtime and for an existing repository (#554, WU-IAENG-465)

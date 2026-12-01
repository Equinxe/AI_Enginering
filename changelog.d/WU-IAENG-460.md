### Changed

- `README.md` no longer reads as if the framework wrote no code. Its opening says that the AI Employees write the code and that the framework governs everything around it, and "What this is not" says **Not only a code generator**: the Backend Engineer, the Frontend Engineer and the others implement, test and commit (Director's wording, 26 Nov 2026, WU-IAENG-460)
- `README.md`, Which model runs which task: the Frontier row names Fable 5.2, and the column is dated 1 Dec 2026. Haiku 5.5, Sonnet 5.5 and Opus 5.5 are still the current models (WU-IAENG-460)
- The existing-repository route, in `README.md` Getting Started and `Workflows/ONBOARDING.md` (0.0.20, The adoption route), covers a project that already has an agent of its own at an Employee's agent path. `generate-agents.sh` leaves it, exits 1 and names it; `--dry-run` shows it first. The rename is the project's change, decided with the Director, and the renamed file takes an anchored rule in `.ia-engineering/data-policy.allow` in the adoption commit (#533, WU-IAENG-460)
- The same route says to run `generate-agents.sh` again after `git switch develop` and `git pull --ff-only` when the project had its own file at an agent's path: the switch writes the project's tracked file over the generated agent, and the pull deletes it (#534, WU-IAENG-460)
- The same route ends by deleting `chore/adopt-ia-engineering`, locally and on the remote, after the two `git merge-base` checks of `Workflows/FEATURE_DEVELOPMENT.md` Step 8 (#541, WU-IAENG-460)
- `Adapters/ai-runtimes/claude-code/DAILY_USE.md` (0.0.2): Step 3 says that the Main Agent chooses between waiting and isolating, and how the Director asks for a worktree when approving the plan (#538). Step 4 says that a worktree Employee's report goes in the Pull Request description. Step 7 covers a reviewer's worktree with no branch: the checks, then the removal of the worktree and its `worktree-<name>` branch (#541, WU-IAENG-460)
- `Templates/EMPLOYEE_BRIEF.md` (0.0.14): the report's Destination for an Employee dispatched into a worktree of its own is the Pull Request description, never a path in the main checkout, which it cannot write to (#540, WU-IAENG-460)

### Fixed

- `README.md` Getting Started, `Workflows/ONBOARDING.md` Step 1 item 4 and `Workflows/PROJECT_BOOTSTRAP.md` (0.0.18) Step 4 give `git config --get core.hooksPath` for the first adoption check, and README gives `git config --show-origin --get core.hooksPath`. The framework's Claude Code hooks refuse the read without `--get` when the command also holds a quoted path (#535, WU-IAENG-460)

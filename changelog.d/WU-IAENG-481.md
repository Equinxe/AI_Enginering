### Fixed

- Every job of the framework's workflows (`.github/workflows/`), of the installed templates (`Adapters/github-actions/`) and of the review bot (`Adapters/ai-runtimes/claude-code/review-bot.yml`) sets `timeout-minutes`. A hung job used to run to GitHub's 360-minute default, as the shellcheck step of PR Checks did for 46 minutes on 22 Dec 2026, and every minute of it is billed. Each value is about three times the longest successful run measured on this repository's last 30 runs, rounded up to 5 minutes and at least 10: Control Path Guard, Data Policy and Framework Validation 10, PR Checks, Script Tests and Hook Tests 15. The templates with no run history here, `ci-build-test.yml`, `ghcr-publish.yml` and the review bot, take a conservative 30, stated in the file (#604, WU-IAENG-481)
- The shellcheck step of PR Checks has its own `timeout-minutes: 10`. A step timeout fails the step and the steps after it still run, so the job's report names shellcheck; a job timeout alone would cancel the job and report nothing (#604, WU-IAENG-481)

### Added

- `Adapters/scripts/validate-framework.sh` section 25 fails when a job of any of those workflow files sets no `timeout-minutes`, or sets one that is not a whole number of minutes. A step's own timeout does not count for its job, and a job that calls a reusable workflow is counted apart. Cases in `Adapters/scripts/tests/run.sh` (#604, WU-IAENG-481)

### Notes

- The installed workflows changed: `pr-validation.yml`, `framework-validation.yml`, `data-policy.yml` and `control-path-guard.yml`, and the optional `ci-build-test.yml`, `ghcr-publish.yml` and `review-bot.yml` where a project installed them. On upgrade, copy them again from `Adapters/github-actions/` (and the review bot from `Adapters/ai-runtimes/claude-code/`) into the project's `.github/workflows/`. A project whose own CI takes longer than a template's value raises that job's `timeout-minutes` in its copy

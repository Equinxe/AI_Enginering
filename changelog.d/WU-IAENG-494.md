### Added

- `Workflows/FEATURE_DEVELOPMENT.md` Step 8 states the response to a required check that GitHub cut or that never completed (cancelled, runner shutdown, timeout with no test failure in the log, issue #604): re-run it with `gh run rerun <run-id> --failed`; it is never merged through and never counted as a pass; a re-run that fails on a real test failure is a real failure. No `Core/` file changed.

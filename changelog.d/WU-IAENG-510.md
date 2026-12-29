### Removed

- `Adapters/scripts/validate-framework.sh` section 9 no longer exempts `Governance/charters/` from its path check. No document has named that path since the Project Charter moved to `.ia-engineering/PROJECT_CHARTER.md` (WU-IAENG-503), so the exemption could only hide a reference added later. A test in `Adapters/scripts/tests/run.sh` runs the real validator on a fixture that names the directory and a file under it, and requires both to be reported. It also requires the two paths still exempt to stay silent (WU-IAENG-510)

### Changed

- The message of the `post-edit-lint.sh` hook when shellcheck is not installed, and the validator's message for a missing `Registry/work-units.yml`, call Shellcheck Adapters and Work Unit Exists a check, not a CI job. They are steps of the `PR Checks` job now (WU-IAENG-510)

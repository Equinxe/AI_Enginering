### Changed

- Five sentences that called a check a "CI job" now say "check", since the short checks are steps of the `PR Checks` job: the `Shellcheck Adapters` check in the hooks README, the `Employee Trailer` check in `Governance/TROUBLESHOOTING.md` entry B, in `Registry/README.md` and in `Templates/DOMAIN_EMPLOYEE.md`, and one generic "CI job" of `Registry/README.md` that now reads "CI check" (issue #587, Texts; WU-IAENG-504)

### Notes

- When you move the submodule to a tag, check before `git add ia-engineering` that the tag resolved to the commit the framework's repository holds for it: `git -C ia-engineering rev-parse HEAD` must print the same commit as `git -C ia-engineering ls-remote origin 'refs/tags/<tag>^{}' 'refs/tags/<tag>'` prints (the `^{}` line when present, otherwise the plain line, for an annotated or a lightweight tag) (WU-IAENG-504)

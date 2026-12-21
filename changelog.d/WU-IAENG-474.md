### Added

- `data-policy-scan.sh` refuses an absolute user-profile path in what a commit or a Pull Request adds: `X:\Users\<name>`, `X:/Users/<name>`, `/x/Users/<name>`, `/mnt/x/Users/<name>`, `/Users/<name>` and `/home/<name>`, in `--staged`, in `--history` and in merge-authored lines. The refusal names the file and line, never the name. Placeholders pass through a short list documented in the script's header (`<you>`, `$USER`, `%USERNAME%`, `user`, `username`, `you`, `me`, `name`, `runner`, `public`, `default`, `shared`, and a name that starts with `<`, `$`, `%`, `{`, `[`, `*`, `.`, `~` or `…`), and a `content:` rule of `.ia-engineering/data-policy.allow` lifts a refusal. Twice in two days such a path reached versioned reports and review comments without the check seeing it (WU-IAENG-474)
- `Adapters/ai-runtimes/claude-code/TROUBLESHOOTING.md`, entry G: a personal datum pushed or posted by mistake. Stop pushing, redo the branch from a clean base and close the Pull Request, the Director deletes the old branch, comments are corrected with `gh api` and their earlier versions deleted from the edit history by the Director, and shared history is never rewritten without him (WU-IAENG-474)

### Changed

- `Templates/WORK_UNIT_REPORT.md`, `Templates/EMPLOYEE_BRIEF.md`, `Employees/Specialized/CODE_REVIEWER.md` and `Employees/Quality/QA_ENGINEER.md` say what a report, a brief, a review comment and a QA report never carry: an absolute workstation path, which names the account, and a document's metadata (author, company, last editor). Paths are relative to the repository; tests use invented names (WU-IAENG-474)
- Five comments of the tree that showed a real-looking name in a workstation path now carry a placeholder (WU-IAENG-474)

### Notes

- `--tree` stays path-only: the new refusal reads added lines, so a project that adopts this version is not turned red by a path already in its tree. A path in a Pull Request body or a comment never passes through the check; there the rule is the author's (WU-IAENG-474)

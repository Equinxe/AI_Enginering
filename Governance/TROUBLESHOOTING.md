# Troubleshooting Catalog

---

# Purpose

This catalog records the failures this framework has met — in its own repository and in the projects and sibling frameworks it learned from — as **symptom → cause → remedy → prevention**. It exists because a failure understood once and written nowhere is a failure paid for twice, and because the framework's own history shows that the same defect class reproduces inside its own remediation until the class, not the instance, is named.

An entry is worth writing when someone else could meet the same symptom and would not immediately know the cause. It is not a changelog: `CHANGELOG.md` says what changed; this says what went wrong, why, and what now stops it.

---

# Scope

Every incident that produced a Work Unit, a rejected review, a red check, or a rule. Entries are added by the Work Unit that fixes the incident (`Governance/CONTRIBUTING.md`, Section 7 — the learning loop), never later from memory.

Project-specific incidents belong in the project's own catalog (a `TROUBLESHOOTING.md` in the project, or the Errors and Traps section of `.ia-engineering/SESSION_STATE.md` while they are fresh). Entries here are the ones that generalise.

---

# How to Read an Entry

| Field | Meaning |
|---|---|
| **Symptom** | What was observed. What a person searching this file would type. |
| **Cause** | The mechanism, not the mistake. "The hook could not resolve the roster" — not "someone forgot". |
| **Remedy** | What fixed the instance. |
| **Prevention** | The control that now catches the class — a validator check, a CI job, a rule with a name. An entry with no Prevention is an entry whose incident will recur. |

---

# Catalog

## A. Checks that report success without evaluating anything

**Symptom.** A validator, installer, or CI step is green; the condition it names is not met. Discovered only when a downstream failure makes someone read the check.

**Cause.** When a condition turns out not to apply — the file is absent, the set is empty, the tool is not installed, git is unavailable — the path of least resistance is to print a pass and move on. Sixteen instances were found in one milestone; four were introduced by fixes to earlier instances.

**Remedy.** Each instance rewritten so the unevaluated condition fails, or is named in an allow-list with a reason.

**Prevention.** The Check Convention in `Adapters/README.md`: (1) an unevaluated condition is a failure, not a pass; (2) exceptions are named allow-lists, never fall-throughs; (3) a check that iterates a set reports its denominator; (4) a claim about a mechanism's behaviour is testable — enumerate the alternatives, then run the falsifier. `Standards/RISK_STANDARD.md` lists "a failure is swallowed and reported as success" as a High product hazard for the same reason.

---

## B. A hook is installed and enforces nothing

**Symptom.** Commits with `Employee: executor`, or with no trailer, land locally without complaint. The hook file is present and executable.

**Cause.** The hook could not resolve `Registry/employees.yml` (submodule not checked out, non-standard layout) and an earlier draft fell back to a hardcoded list — or to nothing.

**Remedy.** Fail closed: a roster that cannot be found is a rejection with the paths that were tried.

**Prevention.** `Adapters/git-hooks/commit-msg` fails closed; `install.sh` probes the installed hook with a valid and an invalid trailer and reports "installed but not enforcing" when both pass; the `Employee Trailer` CI job re-validates server-side, since a hook is skippable by `--no-verify` or by never being installed. The same shape applies to `pre-commit`: it fails closed when the scanner cannot be resolved, and `install.sh` probes it against a throwaway index.

---

## C. A CRLF checkout breaks the parsing contract

**Symptom.** On Windows, the hook rejects every valid Employee name; on a Linux runner, a shipped script fails with `bad interpreter`.

**Cause.** `core.autocrlf` rewrote line endings. Every roster name carried a trailing `\r`, so `grep -qxF` matched nothing; a shebang line ending in `\r` names an interpreter that does not exist.

**Remedy.** `.gitattributes` forces LF for `Adapters/**`, `Registry/**`, `.github/**`; consumers strip `\r` defensively as well.

**Prevention.** `install.sh` appends the same rules to an adopting project's `.gitattributes`; `Workflows/PROJECT_BOOTSTRAP.md` Step 3 writes them before the first commit. Probes that use `^X$` patterns on possibly-CRLF files are probe artefacts, not validator holes — verify with CRLF-aware patterns before concluding a check is blind.

---

## D. Scripts work locally and fail in CI with "permission denied"

**Symptom.** Every shipped script runs on the developer machine; the CI job cannot execute any of them.

**Cause.** All scripts were committed with mode `100644`. Windows filesystems have no executable bit, so nothing local ever noticed.

**Remedy.** `git update-index --chmod=+x` on every shipped script and hook.

**Prevention.** Validator section 11 fails when any shipped script or hook is not `100755` in the index; `install.sh` chmods hooks it wires. New scripts are added with the chmod in the same commit.

---

## E. The same glob sorts differently on Windows and Linux

**Symptom.** A check that compares two ordered lists passes locally and fails in CI, or the reverse, with identical content.

**Cause.** Shell glob and `sort` collation depend on the locale; case ordering differs between platforms.

**Remedy.** `export LC_ALL=C` at the top of every script that orders anything.

**Prevention.** Present in `validate-framework.sh`, `data-policy-scan.sh`, and required by review for any new script that sorts or globs.

---

## F. A path reference passes on Windows and fails on Linux

**Symptom.** The validator's cross-reference check is green locally; CI reports `Core/GLOSSARY.MD` does not exist.

**Cause.** A case-insensitive filesystem resolved the wrong-case path. The reference had been correct once and drifted.

**Remedy.** Exclude `CHANGELOG.md` from the reference scan, because it quotes historical paths on purpose — and resolve references against `git ls-files` rather than with `[ -e ]`, which asks a filesystem that answers case-insensitively on Windows.

**Prevention.** Validator section 9 resolves against tracked content, case-exactly, so a local run and CI answer the same question; `KNOWN_ABSENT` names the deliberate exceptions with reasons; and this catalog is excluded from the scan for the same categorical reason as the changelog, since the symptom line above quotes the broken path on purpose.

**Second instance (7 September 2026).** This entry's own remedy line used to claim the check already resolved against tracked content. It did not — WU-IAENG-151 did the changelog exclusion and never touched the `[ -e ]` test, so the case-sensitivity half went undone while the catalog said it was done. The gap surfaced the moment CI first ran on the Convergence branch, and it surfaced *on this entry*, whose symptom line was read as a live reference. A catalog entry that misdescribes its own remedy is worse than no entry: it tells the next reader to stop looking.

---

## G. `git log --format='%(trailers:key=Work Unit)'` returns nothing

**Symptom.** Tooling that reads the `Work Unit:` trailer through git's trailer parser sees no trailer, on commits that visibly carry one.

**Cause.** A trailer token cannot contain a space; git never parses `Work Unit:` as a trailer, and one unparseable line in the final paragraph invalidates the whole block — including the valid `Employee:` line beside it. Measured: 28 of 30 commits parsed only in the separated layout.

**Remedy.** The separated layout — `Work Unit:` paragraph, blank line, `Employee:` paragraph — so the final paragraph is a valid trailer block. Readers of `Work Unit:` use `grep`, not `%(trailers)`.

**Prevention.** `Standards/COMMIT_STANDARD.md` documents the layout with the measurement, and records the rename to `Work-Unit:` as a dated Director question. The generated agent template emits the separated layout.

---

## H. A quoted example line at column 0 is validated as a claim

**Symptom.** The hook rejects a commit whose body quotes `Employee: executor` as an example of what not to write; or, before the fix, a quoted valid name masked a real invalid trailer and the commit was accepted.

**Cause.** Choosing one `Employee:` line by position (`head -1`, then `tail -1`) was bypassable from whichever end was not chosen. Both bypasses were reproduced.

**Remedy.** Validate **every** line beginning `Employee: `; refuse more than one `Work Unit:` line at column 0 (One Work Unit = One Commit makes a second claim malformed, not ambiguous).

**Prevention.** Rule 3 in `commit-msg`, mirrored in the `Work Unit Exists` check and in `release.sh` (a multi-claim commit gets no verdict). Quoted examples are indented — the hook's rejection text says so.

---

## I. A merge commit is rejected by the commit hook

**Symptom.** `git merge` fails at the commit step: "subject line does not follow the Commit Standard".

**Cause.** Git's auto-generated merge subject can never match Conventional Commits or carry an Employee trailer.

**Remedy.** The hook exits 0 when `MERGE_HEAD` exists (resolved via `git rev-parse --git-path`, so worktrees work). CI excludes merges with `--no-merges`.

**Prevention.** Documented in the hook. Corollary caught later: `install.sh`'s hook probes run *through* the exception during a merge and would report a correct hook as "not enforcing" — the probes are skipped during a merge, and the skip is announced.

---

## J. Setting `core.hooksPath` silently disables a project's own hooks

**Symptom.** After `install.sh`, a project's pre-existing `.git/hooks/*` stop running. Nothing reports it.

**Cause.** `core.hooksPath` makes git ignore `.git/hooks` entirely.

**Remedy.** Detect non-sample files in the real hooks directory — derived from `--absolute-git-dir`, not `--git-path hooks`, which resolves to the *configured* path once set — and warn before switching.

**Prevention.** In `install.sh`. The second-run trap (inspecting the framework's own hooks and reporting them as shadowed project hooks) is documented in the code.

---

## K. Two green PRs merge into a red `develop`

**Symptom.** Each PR passes every check; after both land, the roster and a document disagree.

**Cause.** A merge produces a state neither parent had. PR-only validation never sees it.

**Remedy.** `framework-validation.yml` runs on push to `main` and `develop`, not only on `pull_request`.

**Prevention.** Same. Also: `Registry/employees.yml` must be a regeneration no-op — a hand-edited roster that is self-consistent passes every check while breaking the `--regenerate-roster` path the next contributor is told to use.

---

## L. A bootstrap that did everything right exits 1

**Symptom.** `setup-project-bootstrap.sh` reports failure on a clean new project.

**Cause.** `install.sh` counted "replace the `OWNER/REPO` placeholders" as a problem, and the bootstrap had just started propagating `install.sh`'s exit status (previously discarded with `|| true`, which hid every real fault).

**Remedy.** Two counters: `warn()` for installation faults (fatal), `todo()` for actions the adopting project must take next (reported, exit 0).

**Prevention.** The distinction is documented in `install.sh`. The general rule: a caller that discards a check's exit status has turned the check into ceremony.

---

## M. Real data committed "temporarily" and found in history weeks later

**Symptom.** A client document appears in the hosting platform's history. It was `git rm`'d long ago and noted as "never pushed".

**Cause.** It was pushed in the meantime. `.gitignore` ignores untracked files only; `git ls-files` inspects the current tree only; the blob travelled with every clone.

**Remedy.** Revoke (if credential), bundle backup, `git filter-repo`, force-push every ref with protection lifted, re-create every clone, record the incident.

**Prevention.** `Standards/DATA_PROTECTION_STANDARD.md`: local data directory from the first commit, anchored `SYNTHETIC_` marker, the `pre-commit` hook, and the `Data Policy` CI job scanning the objects a branch *introduced* (`git rev-list --objects`), not only the tree. Three sub-lessons from the first hook's review, carried into `data-policy-scan.sh`: a non-ASCII filename escaped the pattern because git quoted it (`core.quotePath=false`); a `synthetic/` directory exempted its whole contents (the marker is anchored to the basename); a noisy content scan provoked `--no-verify`, which disarms every hook at once (high-confidence shapes only, values never printed).

---

## N. A count in prose drifts from the thing it counts

**Symptom.** A document says "three rules" or "six checks" after a fourth rule or seventh check was added. Usually found by a reviewer, sometimes by the same author two Work Units later.

**Cause.** Literal counts are a second copy of a fact. Two copies drift.

**Remedy.** Fix the count in the same Work Unit as the change; where possible, derive it (the validator checks roster counts quoted in prose against the Registry).

**Prevention.** Validator section 3 for roster counts. For everything else, the review habit: any change that adds to an enumerated set searches for the set's count. This catalog's own Work Unit fixed one ("the one `# shellcheck disable`" — there were two).

---

## O. A script hangs forever on a Windows machine

**Symptom.** A shell script that calls `python` blocks with no output and no error.

**Cause.** The Windows Store `python` stub reads stdin and waits; nothing is installed behind it.

**Remedy.** Kill it. Rewrite the step in `awk` or pure bash.

**Prevention.** Shipped scripts depend on POSIX tools and git only — `Registry/README.md`'s parsing contract exists so that hooks need nothing but `grep` and `sed`.

---

## P. A delegated Employee reports done; the work is not done

**Symptom.** "Done" returned. On inspection: a claim unverified, a step skipped, a finding reported that the evidence contradicts ("no attribution trailers" on four commits that each carried one).

**Cause.** No report format demanded evidence, so none was produced; the Main Agent accepted the word.

**Remedy.** Re-verify from the repository, not from the report.

**Prevention.** `Templates/WORK_UNIT_REPORT.md`: a bare "Done" is a failed Work Unit; gate evidence is pasted; "What was NOT done" is written explicitly. `Core/MAIN_AGENT_CONDUCT.md` Verification Over Waiting: the Main Agent re-verifies regardless.

---

## Q. A large heredoc or multi-command shell call fails opaquely

**Symptom.** In an AI-driven session on Git Bash for Windows, a command with a large heredoc, or several heredocs in one invocation, fails with "unexpected EOF" or writes a truncated file. A perl replacement containing `$(` produced a numeric group ID in the output.

**Cause.** Quoting and interpolation across the tool boundary: the shell expanded `$(...)` inside a double-quoted program; multiple heredocs in one call confused the terminator handling.

**Remedy.** One heredoc per call; large files via a file-writing tool rather than a heredoc; edits via a dedicated edit tool rather than `perl -pe` with `$` in the pattern.

**Prevention.** Recorded here and in the operator's runtime memory; a symptom class rather than a framework defect, but one every AI-driven session on Windows meets.

**The specific case that has now cost two commit messages:** a backtick inside a double-quoted `git commit -m "…"` is command substitution. The backticked text is *executed* and replaced by its output — usually empty — so the message is committed with a hole exactly where the code sample was, and the hole is only visible after the commit is pushed. Two commits in this repository carry one (`WU-IAENG-200`, `WU-IAENG-211`), and neither is worth a force-push to correct, so the rule is procedural:

> Write any commit message longer than a subject line to a **file** and use `git commit -F <file>`. Never pass prose containing backticks, `$(`, or `!` through `-m` in double quotes.

The same applies to `--body` on `gh pr create` and `gh pr comment`; `--body-file` is the equivalent. This is the one trap in this catalog with no mechanical guard: the `commit-msg` hook cannot tell a hole from an author who wrote nothing there.

---

## R. A guard blocks the command that documents it

**Symptom.** The escape-hatch hook refuses `git commit -m "..."` whose message *mentions* `--no-verify` in order to forbid it. The single-line case passed every test; the real commit did not.

**Cause.** Quoted-string stripping was a regex pass. Per line, it left the inner lines of a multi-line `-m "…"` unstripped. Over the whole text, it mis-paired the quotes of the shell idiom `'"'"'` (a literal apostrophe inside single quotes) and inverted every double-quoted region after it. Both shapes came from the same commit command — the one committing the hook.

**Remedy.** Replace the regex passes with a shell lexer: a state machine that walks the text once, tracking outside / single-quoted / double-quoted / heredoc-body, with backslash escapes where the shell honours them. Quoting is a state machine; only a state machine reads it.

**Prevention.** In `block-escape-hatches.sh` with the reason in its header. General rule for any text guard: do not approximate a grammar with a regex when the grammar has nesting or escapes, and make the test corpus include the multi-line and the `'"'"'` shapes of every construct the guard strips — the single-line shape is the one the author thinks of.

---

## S. A CI-only tool was never run locally

**Symptom.** Every local check is green; the `Shellcheck Adapters` check fails on the first CI run — or, on a stacked Pull Request whose base is not a protected branch, does not run at all, so the failure waits for the retarget.

**Cause.** The tool was not installed on the developer machine, and "no output" from a tool that is absent reads like a pass. On a stacked branch there is additionally no CI signal until the base changes.

**Remedy.** Fetch the tool's portable binary into a scratch directory and run **the exact command the CI job runs** — same flags, same globs — before pushing. Fix findings without directives: the two here were an awk program held in a quoted shell string (moved to its own `.awk` file, so no shell quoting applies) and a `source=` directive the tool could not resolve (`-P SCRIPTDIR` in the CI command, which is configuration, not suppression).

**Prevention.** `Adapters/ai-runtimes/claude-code/hooks/README.md`, Verifying, states the command. A check that a shipped script passes shellcheck locally is only evidence if shellcheck actually ran; `post-edit-lint.sh` says "shellcheck not installed" for the same reason.

---

## T. A check reports that everything fails

**Symptom.** A newly written check reports every item in a set as failing, on a set the author has just confirmed by hand is fine. `grep: unknown option` appears in the output, easy to miss among the failures.

**Cause.** The search pattern began with a hyphen — `grep -qxF '- Standards First'` — so grep parsed the pattern as an option bundle, exited 2 without searching, and the caller read the non-zero status as "not found". The check never looked at a single file.

**Remedy.** Anchor the pattern so it does not start with `-` (`grep -qE '^- Standards First'`), or pass `--` before it.

**Prevention.** Universal failure is a signal about the check, not about the set: when every item fails, verify the check runs at all before believing its verdict. This is class A wearing the opposite mask — instead of passing without evaluating, it failed without evaluating, and both come from reading an exit status whose meaning was assumed rather than checked.

---

## U. Process substitution hides the producer's failure

**Symptom.** A gate is green and reports a plausible-looking zero: "0 files changed", "0 lines to review", "scanned 0 paths — clean". Nothing in the log looks like an error, and `set -euo pipefail` is at the top of the script.

**Cause.** `while read …; do … done < <(producer)` puts the producer in a background process whose exit status the shell never inspects. When the producer fails — an unfetchable SHA, a missing ref, a permissions error — the loop simply receives no input and the counters stay at their initial values. `set -e` sees nothing; `pipefail` covers pipelines, not process substitution.

**Remedy.** Capture the producer's output first, in a variable or a file, and make its failure fatal; then feed the loop from that. Where the producer legitimately may be empty, decide explicitly what an empty set means and say it.

**Prevention.** This is class A with a specific mechanism, and the mechanism is worth naming because the code *looks* defended. Two rules: a set-iterating check treats a zero denominator as the absence of evidence, not as success (Check Convention, rule 3); and any `< <(...)` whose producer can fail is rewritten to capture-then-iterate. Found by review in the `PR Size` gate, where an unfetchable base SHA made a required check pass on every Pull Request it could not measure.

---

## V. An object walk is not a path walk

**Symptom.** A history scan reports clean on exactly the case it was written for — a protected file added and deleted again inside the range. The same file with different content is caught.

**Cause.** `git rev-list --objects` enumerates each **object** once, with one associated path. A blob already reachable from the excluded side of the range is never listed, so its path is never classified. An *empty* file hits this every time: the empty blob exists in almost every repository.

**Remedy.** Enumerate paths, not objects: `git log --name-only --diff-filter=ACMR <range>` lists what each commit touched regardless of whether the blob is new. Union the two rather than swapping one for the other, so a path reachable as an object but named by no diff is still seen.

**Prevention.** When a check's subject is *paths*, its enumeration must be over paths. The general form: verify that the thing being counted is the thing the claim is about — the same question that separates `git ls-files` from `git rev-list --all --objects` in entry M.

---

## W. A guard's first version matches everywhere

**Symptom.** A newly added rule in a text guard refuses a legitimate command — one that *mentions* the forbidden thing rather than doing it. Searching the documentation for a banned flag, or editing a file that names it, is blocked.

**Cause.** The rule was written as a bare substring match. The thing being forbidden is an *action in a context*; the pattern tested only for the *word*.

**Remedy.** Scope the pattern to the context that makes it an action — for a git escape hatch, `git[^|;&]*<thing>` rather than `<thing>`, which keeps the match inside a pipeline segment that actually starts with `git`.

**Prevention.** Two facts make this worth its own entry rather than a footnote to the rules it keeps appearing in. First, a noisy guard is a *defeated* guard: the response to a control that fires on reading about a rule is to stop running the control. Second, it recurred immediately — the same session that fixed this for `--no-verify`, after review flagged it, reintroduced it one rule later for `core.hooksPath`, and the new rule blocked the very commit that was recording the fix. **Every new rule in a text guard needs a paired allow-case in the corpus**, written at the same time: one command that does the forbidden thing and one that only names it. The corpus is where the pairing is enforced.

---

## X. A check that short-circuits a large producer reads its SIGPIPE as a result

**Symptom.** A check passes locally on a small fixture and gives the *wrong* answer on a real, larger repository: `check-risk-map.sh --range` reports no `RISK:` record when one is plainly in the range; a dead-entry error names a zone whose files exist; a registered Work Unit is called unregistered. The larger the input, the more reliable the wrong answer.

**Cause.** `producer | grep -q PATTERN` under `set -o pipefail`. `grep -q` exits on its **first** match and closes the pipe. If the producer — `git log` over a range, `git ls-files`, a roster — has more to write than the ~64 KB pipe buffer holds, it takes SIGPIPE on the next write. `pipefail` then reports the pipeline's status as that failure, **even though grep matched**. Below the buffer size the producer finishes before grep exits, no signal fires, and the bug is invisible — which is why every fixture small enough to read passes. The threshold is lower than 64 KB when the producer is a bash-builtin `printf` or `echo`: a builtin writes through a ~4 KB stdio buffer, so a variable of about 4 KB or more is flushed in several `write()` calls and the SIGPIPE can land on the second. Whether it does depends on how the two processes are scheduled, so between 4 KB and 64 KB the failure is intermittent, not deterministic. The same applies to any early-exiting consumer at the end of a pipe: `awk '... exit ...'` or `head -1` as well as `grep -q`.

**Remedy.** Do not run `grep -q` as the tail of a pipeline whose producer can be large. Capture first, then match with a here-string, which is not a pipeline and to which `pipefail` does not apply: `out="$(producer)"; if grep -qE PATTERN <<< "$out"; then`. A here-string was verified correct at 5.9 MB.

**Prevention.** The tell is `| grep -q` with a variable-size producer. A single filename or a fixed label list is safe; anything read from the repository — commit messages, tracked paths, a registry, a pasted comment — is not, because it grows with the project and the developer who wrote the check never has a repository large enough to see it fail. This is a member of class A (a check that reports without evaluating): here the check *did* evaluate and then discarded the answer. It was found while testing an unrelated assertion whose own `printf | grep -q` gave a false negative — the test caught the class before the shipped scripts shipped it to an adopter, which is the entire argument for testing checks by running them (`Adapters/scripts/tests/run.sh`).

**Recurrence (WU-IAENG-319).** The validator's own cross-reference check still carried the pattern, in `resolves()`: `printf '%s\n' "$TRACKED_PATHS" | grep -qxF -- "$p"` over a ~6.7 KB `git ls-files` list. Required check *Framework Validation* failed intermittently on PR #174 (run 36870284039, attempt 1: `printf: write error: Broken pipe`, then `documents reference paths that do not exist: Adapters/git-hooks/pre-push`) and on PR #182 (run 36995593625, attempt 1, `Templates/PULL_REQUEST.md`); both paths exist and a re-run of the identical commit passed. The `awk` fallback behind it, which exits at its first hit, was exposed the same way for directory references. The fix is `has_line` (pure bash) and a here-string, and `Adapters/scripts/tests/run.sh` now runs `resolves()` against a 100 KB list 50 times so the failure is deterministic.

---

## Y. `git submodule add` of a local path fails with `transport 'file' not allowed`

**Symptom.** Adopting the framework from a directory on disk (a clone, a mirror, a path on a shared drive) instead of its URL:

```
git submodule add ../AI_Enginering ia-engineering
fatal: transport 'file' not allowed
```

**Cause.** Since git 2.38.1 (CVE-2022-39253) the `file` transport is refused by default when git runs a clone on behalf of a submodule, because a hostile repository can use a local-path submodule to read files from the machine that clones it. The failure is git's security default doing its job, not a broken install.

**Remedy.** Adopt from the network URL when you can (`README.md` Getting Started). It needs no exception, and it is the URL every other clone of the project will fetch from.

When you must use a local clone, do so only if it is a repository you trust. Allow the transport for that one command, never in a configuration file. Then put the network URL in `.gitmodules` before you commit:

```
git -c protocol.file.allow=always submodule add <local clone> ia-engineering
git config -f .gitmodules submodule.ia-engineering.url https://github.com/Equinxe/AI_Enginering
git add .gitmodules
```

Git writes the URL into `.gitmodules` exactly as you typed it, and `.gitmodules` is committed with the adoption. If you leave a local path there, the data-policy scan refuses the commit when the path is an absolute user-profile path (`Adapters/scripts/data-policy-scan.sh`, since WU-IAENG-474). Every other clone of the project would also fail to fetch the submodule. After the second command, `.gitmodules` holds the network URL. Your own `.git/config` and the submodule's `origin` keep pointing at the local clone, which `.git` keeps out of every commit, so they still read the local clone. `git -C ia-engineering fetch`, run by hand, works without an exception, because git runs it in the submodule's own repository. `git submodule update --remote` runs the fetch on behalf of the project and fails with the same `transport 'file' not allowed`, so it takes the exception too: `git -c protocol.file.allow=always submodule update --remote` (checked on git 2.54.0 with a local clone as `origin`). Do not run `git submodule sync` afterwards: it copies the `.gitmodules` URL over both and points them at the network.

A URL relative to the project, such as `../<clone>`, is resolved against the project's `origin` remote, and against the project's own directory only while the project has no remote. Use one in two cases only:

- The project has no remote yet. `../<clone>` then reads the local clone, but it points somewhere else once a remote is added.
- The framework is a sibling repository on the project's own forge. With `origin` at `<forge>/<org>/<project>`, `../AI_Enginering` resolves to `<forge>/<org>/AI_Enginering`.

When the project has a remote on another host, `../<clone>` does not read the local clone. Git resolves it against that remote, and the add fails, or it clones a repository of the same name if one exists there.

Do not set `protocol.file.allow=always` globally (`git config --global`): that lifts the protection for every repository you will ever clone. The setting is a per-command `-c`, as above, and the pin (`git -C ia-engineering checkout <tag>`) is unaffected.

**Prevention.** `README.md` Getting Started gives the URL form and links here. The exception is deliberately per-command so it cannot outlive the one trusted path it was granted for.

---

## Z. I committed on `develop` by mistake, and the push is refused

**Symptom.** `git push` from `develop` (or `main`, or a `release/*` branch) fails:

```
pre-push: rejected — direct push to 'develop' is not allowed.
  Per Standards/BRANCH_STANDARD.md, changes reach 'develop' only
  through a reviewed Pull Request merged on the remote.
  Open a feature/fix/hotfix branch and submit a PR instead.
```

On a `release/*` branch the message differs: `pre-push: rejected — direct push to existing release branch '<name>' is not allowed.` The cause and the remedy are the same.

**Cause.** The commit was made while `develop` was checked out. The `pre-push` hook (`Adapters/git-hooks/pre-push`) refuses any update of an existing protected branch, and the server-side branch protection would refuse it too where it applies (the repository owner's role is exempt in a single-identity setup, per `SECURITY.md`); the commit itself is fine, only its branch is wrong.

**Remedy.** Keep the commit, move the work to a branch where it belongs, and never rewrite anything:

1. Create the feature branch at the current commit, so the commit is now reachable from a branch of its own: `git branch feature/x` (`feature/short-description`, or `docs/short-description` for documentation only: `Standards/BRANCH_STANDARD.md`).
2. `git switch feature/x`, then push it and open a Pull Request: `git push -u origin feature/x`.
3. Leave local `develop` alone. It holds a commit the remote does not; the hook stops that commit being pushed from it, and nothing is lost because the commit is on `feature/x`. After the Pull Request is merged with a merge commit, `git switch develop` then `git pull --ff-only` brings it level.
4. If you want local `develop` back at the remote state now, or if `git pull --ff-only` refuses after a squash merge, move the branch pointer while `develop` is **not** checked out: `git branch -f develop origin/develop`. This does not appear in the Escape Hatches table of `Standards/GIT_STANDARD.md` and the Claude Code hook does not block it, and it discards nothing here because step 1 already made the commit reachable from `feature/x` (check with `git log origin/develop..feature/x`). If the commit is not on another branch, do not run it.

Do **not** use `git reset --hard origin/develop` or `git push --force`: both are Escape Hatches in `Standards/GIT_STANDARD.md`. The hook message is the control telling you the branch is wrong, not a prompt to override it. If a commit was already pushed to the remote's `develop` by someone with the right to bypass, that is an incident for the Director, not a local fix.

**Prevention.** `pre-push` locally and branch protection on the remote already stop the push. What stops the mistake earlier is the habit the Feature Development workflow starts with: create the feature branch before the first edit (`Workflows/FEATURE_DEVELOPMENT.md` Step 2), and read `git branch --show-current` before committing.

---

## AA. `bash` in PowerShell is WSL, not Git Bash

**Symptom.** A framework script that works from Git Bash fails from PowerShell or cmd: `bash Adapters/scripts/usage-dashboard.sh` stops with `execvpe(/bin/bash) failed`, and typing `.\Adapters\scripts\usage-dashboard.sh` opens the file in an editor instead of running it.

**Cause.** Outside Git Bash, `bash` resolves to `C:\Windows\System32\bash.exe`, the WSL launcher, which needs a Linux distribution and does not see Git for Windows. Windows runs a `.sh` file by its file association, not by its shebang.

**Remedy.** Run the script from Git Bash, or call Git for Windows' bash by its full path: `& "$env:ProgramFiles\Git\bin\bash.exe" Adapters/scripts/usage-dashboard.sh --open`. For the usage dashboard, `Adapters\scripts\usage-dashboard.cmd` does this for you.

**Prevention.** A script the Director runs by hand on Windows gets a `.cmd` launcher that resolves Git for Windows' `bin\bash.exe` itself and never runs the PATH's `bash`; `Adapters/scripts/tests/run.sh` pins this for `usage-dashboard.cmd`.

---

## AB. In a git worktree of an adopting project, no git hook runs

**Symptom.** In an adopting project, a commit made in a linked worktree (`git worktree add`, or an Employee that Claude Code isolates with `isolation: worktree` under `.claude/worktrees/`) goes through when the main checkout refuses the same commit. Examples are `Employee: Claude` and a staged `.xlsx`. Nothing prints, not even `data-policy: clean`. In the worktree, `ia-engineering/` is an empty directory.

**Cause.** A linked worktree shares the repository's configuration, but its submodules are not initialised: the framework is not there. Before WU-IAENG-414, `install.sh` set `core.hooksPath` to the relative `ia-engineering/Adapters/git-hooks`, and git reads a relative value from the root of the worktree that runs the hook. In a linked worktree that directory does not exist, and git runs no hook at all, with no message. The framework's own repository never showed it: there `core.hooksPath` names tracked files, present in every worktree.

**Remedy.** In the main checkout, re-run `./ia-engineering/Adapters/scripts/install.sh`. It sets `core.hooksPath` to the main checkout's framework hooks, as an absolute path, so every worktree of the clone runs them, initialised submodule or not. `install.sh --check` reports the old relative value as `differs`, and the session-start drift check as a path that does not work. Initialising the submodule in each worktree (`git submodule update --init`) also works, but it clones the framework again for every worktree, can fail on Windows with `Filename too long` (entry AE), and leaves a worktree that `git worktree remove` refuses without `--force`. The commits already made in a worktree were never checked. Before pushing them, run these from the **main checkout**, where the framework is present, naming the worktree's branch: `./ia-engineering/Adapters/scripts/check-employee-trailers.sh develop <branch>` and `./ia-engineering/Adapters/scripts/data-policy-scan.sh --history develop..<branch>`. They cannot run inside the worktree, where `ia-engineering/` is empty.

**Prevention.** `install.sh` writes the absolute value in an adopting project, from the main working tree even when run from a worktree. That holds for a standalone clone, for a project that is itself a submodule, and for a bare repository with worktrees, where the value names the framework of the worktree it was run from. `commit-msg` reads the roster of the framework it belongs to before the worktree's own `ia-engineering/` path, so a roster planted in an empty submodule directory is not read. `Adapters/scripts/tests/run.sh` (WU-IAENG-414) commits in a worktree whose framework is not initialised and requires the refusals. The Claude Code hooks are not affected: a worktree subagent's hooks run with `$CLAUDE_PROJECT_DIR` set to the main checkout, where the framework is initialised. If the checkout itself is moved, the absolute value names a directory that no longer exists. The drift check reports it at the next session start, and re-running `install.sh` repairs it. In a bare repository with worktrees, `<project>/.git` included, there is no main working tree, and the value names the framework of the worktree `install.sh` ran from. If that worktree is removed or moved, the other worktrees run no hook. No drift check can say so from them either, because their `ia-engineering/` is empty. The only warning is the one `install.sh` prints when it runs. Re-run `install.sh` from another worktree first.

---

## AC. A commit the hooks refuse is created when its output is piped into `head`

**Symptom.** Under Git for Windows, `git commit … 2>&1 | head -1` (or `| head -n 0`) creates a commit that the same command without the pipe refuses: a commit signed `Employee: Claude`, or one staging an `.xlsx`. The pipeline exits 0, and HEAD moves.

**Cause.** `head` closes the pipe early. The hook's first write of its refusal goes to that closed pipe, and SIGPIPE kills the hook. Under Git for Windows (MSYS), git reads a hook killed by a signal as exit 0, so the refusal is lost along with its exit code. No `--no-verify` is involved, and the escape-hatch guard sees nothing to block.

**Remedy.** If such a command was run before the fix, check what it committed: `git log -1`, the `Employee:` line, and `git show --stat` for a document or data file. Take out what should not be there with a new commit, before any push.

**Prevention.** `commit-msg`, `pre-commit`, `pre-push` and `data-policy-scan.sh` ignore SIGPIPE (`trap '' PIPE`, WU-IAENG-414, #397). A write to a closed pipe then only fails, and the hook's own `exit 1` decides. `Adapters/scripts/tests/run.sh` commits through `| head -n 0` and requires HEAD not to move. The class is a control whose verdict rides on being able to write its message. Any script a hook or guard execs needs the same trap.

---

## AD. On a private repository on GitHub Free, GitHub refuses branch protection and nothing requires the checks

**Symptom.** `setup-branch-protection.sh` stops with `GitHub refuses branch protection and rulesets on <owner>/<repo>`, after GitHub answered HTTP 403 `Upgrade to GitHub Pro or make this repository public to enable this feature.` Or, where the script never ran, a Pull Request whose `PR Checks` check is red (its `Employee Trailer` or `Work Unit Exists` step failed, for example) can still be merged.

**Cause.** GitHub offers branch protection and rulesets on a private repository only with a paid plan. The REST docs (*Branch protection*) say: "Protected branches are available in public repositories with GitHub Free and GitHub Free for organizations, and in public and private repositories with GitHub Pro, GitHub Team, GitHub Enterprise Cloud, and GitHub Enterprise Server." On a private repository on GitHub Free, nothing on the server can make a check required. Before WU-IAENG-433 the script stopped on gh's raw 403 line and said nothing about what it meant (#448).

**Remedy.** The repository's owner chooses one of three:

- **Make the repository public**, if nothing in it must stay private (`Standards/DATA_PROTECTION_STANDARD.md`). Protection is then available, and standard runners are free.
- **Move to a plan that has protection on private repositories**: GitHub Pro for a personal account, GitHub Team for an organization. One community thread (github.com/orgs/community/discussions/209198) started from a personal private repository on GitHub Free. Its settings page warned that the rules would not be enforced until the repository moved to a GitHub Team organization. A later reply, from an account on Pro, says the warning disappeared once Pro was active. After the change, check Settings > Branches, then run the script again.
- **Stay private on Free.** Then only two things enforce the framework's rules, and neither is a boundary (`SECURITY.md`, Where the boundary is):
  - the local git hooks (`commit-msg`, `pre-commit`, `pre-push`), on each clone where `install.sh` installed them. A clone without them, or `--no-verify`, goes around them;
  - the CI checks. They still run on every Pull Request and still turn red, but they cannot be *required*, so a red check does not block a merge. Whoever merges reads them first.

  Nothing on GitHub then stops a direct push, a force-push or the deletion of `main`, `develop` or `release/*` from a clone without the hooks. And the hooks never run on a merge made on GitHub, with the web button or `gh pr merge`: only the person who merges checks that merge.

  Also turn off Settings > General > *Automatically delete head branches* by hand. On such a repository nothing else stops a merge from deleting a release branch (`Workflows/RELEASE.md` Step 10).

**What the checks cost on a private repository.** On a public repository, standard GitHub-hosted runners are free. On a private one, every job draws from the plan's included Actions usage. GitHub Free includes $12 USD a month (GitHub Docs, *GitHub Actions billing*), which is 2,000 minutes on the standard Linux runner at $0.006 USD a minute. "GitHub rounds the minutes and partial minutes each job uses up to the nearest whole minute" (GitHub Docs, *Actions runner pricing*). Since WU-IAENG-467 (#559), a push to a Pull Request's branch in an adopting project starts four of the framework's jobs: PR Checks (the nine short checks of PR Validation, as steps of one job), Framework Validation, Data Policy and Control Path Guard. PR Checks ran 80 seconds in the framework's own repository, where its shellcheck reads every script of the framework, so it bills 2 minutes there; on an adopting project it is expected to bill 1 or 2 (an estimate, not a measurement), and each of the other three bills 1. A push bills about 4 to 5 minutes. Hook Tests and Script Tests are skipped there and bill nothing, unless the Pull Request moves the framework pin; such a push adds about 7 minutes. The project's own build comes on top. An edit of the title or description re-runs PR Checks and Framework Validation; a label change re-runs PR Checks and Control Path Guard; and a newer push cancels the runs it replaces. So the 2,000 minutes cover about 400 to 500 pushes a month. Before WU-IAENG-467 a push started 14 jobs: measured on this repository on 4 Nov 2026 (the heads of #436 and #437), one such run took 6.4 to 6.8 minutes of runner time and billed 18 minutes, 3 each for Script Tests and Hook Tests and 1 each for the other 12, about 110 runs a month. A merge into `main` or `develop` adds 2 more minutes (Framework Validation and Data Policy on push). "If your account does not have a valid payment method on file, usage is blocked once you consume the included compute usage". From then on, the checks do not run at all.

**Prevention.** `setup-branch-protection.sh` reads every protection before it writes anything. A 403 carrying GitHub's upgrade message stops it with this explanation, nothing changed, exit 1. A private repository with neither `main` nor `develop` on GitHub is refused too, because no read could show whether its plan enforces a ruleset (WU-IAENG-433, #448). `Adapters/scripts/tests/run.sh` pins both against a fake `gh` that answers as GitHub does.

---

## AE. On Windows, git fails in a nested worktree with `Filename too long`

**Symptom.** On Windows, a git command that writes files deep inside a worktree nested in the project fails on a long path. The case met: `git submodule update --init` in a worktree under `.claude/worktrees/<name>/`, which checks the framework out at `.claude/worktrees/<name>/ia-engineering/…`. With git 2.54.0 on Windows, it prints `fatal: cannot create directory at '<dir>': Filename too long`, then `fatal: Unable to checkout '<sha>' in submodule path 'ia-engineering'` (observed on 24 November 2026, in the Code Review of PR #493). The review that first met it, the Security review of PR #387 (issue #402), recorded only that the 260-character path limit was reached.

**Cause.** Git for Windows handles a path longer than 260 characters only when `core.longpaths` is `true`, and the option is off unless someone sets it. A nested worktree puts its own path, `.claude/worktrees/<name>/`, in front of every path in the repository, and the framework's own paths are long already.

**Remedy.** The Director sets the option in his own git configuration, in a terminal:

```
git config --global core.longpaths true
```

`--global` sets it for every repository of that user on the machine. That scope is the one that works. The framework is a submodule, a repository with its own configuration, and the project's configuration does not reach it. Set in the project's configuration, as issue #402 wrote it (`git config core.longpaths true`), the option leaves `git submodule update --init` in the nested worktree failing as above. Set with `--global`, the submodule checks out. Measured on 24 November 2026 in two reviews of PR #493: the Code Review ran both cases, and the DevOps review found the project's setting absent from the submodule's configuration. Issue #402 asks that the Director set it himself, never an agent.

**Prevention.** The usual dispatch no longer meets it. Since WU-IAENG-430, an Employee in a worktree reads the framework from the main checkout ("Where the Framework Is" in its definition), and its git hooks come from the main checkout (entry AB), so nothing checks the framework out inside its worktree. Two remedies still do, and both point here: entry AB's alternative, and `Adapters/ai-runtimes/claude-code/TROUBLESHOOTING.md` entry C, remedy 1.

---

## AF. A Pull Request's `PR Checks` stays "Expected — Waiting for status to be reported"

**Symptom.** The merge box lists `PR Checks` as "Expected — Waiting for status to be reported", and it never turns green or red. Re-running the checks does not change it. The mirror case: the Pull Request reports `PR Checks`, and the merge box waits in the same way on one or more of `PR Compliance`, `Work Unit Exists`, `Employee Trailer`, `Shellcheck Adapters`, `Validate Workflow YAML` and `PR Size`.

**Cause.** WU-IAENG-467 (#559) changed the required names: `PR Checks` replaced those six, in `pr-validation.yml` and in the protection `setup-branch-protection.sh` writes. The names a Pull Request reports come from the workflow its run used. The names it waits on come from the protection of its base branch. GitHub waits on a required name that nothing reports, for ever: it cannot tell "not yet" from "never".
- Waiting on `PR Checks`: the branch still carries the old workflow. Its last run was made before its base took the new one, or the repository's protection was changed before the branch merged its base. A re-run repeats that run, with the same workflow, so it reports the old names again.
- Waiting on the old names: the branch carries the new workflow, and the protection of its base still requires the old names. It was not re-applied yet: for `develop` before the upgrade merges into it, for `main` and the `release/*` ruleset before the upgrade reaches them.

**Remedy.** What the Pull Request's author does:
- Waiting on `PR Checks`: merge the base branch into the Pull Request's branch and push (`git fetch origin`, `git merge origin/<base>`, `git push`). The new run uses the new workflow and reports `PR Checks`.
- Waiting on the old names: change nothing on the branch. Ask whoever administers the repository to re-apply the protection of the base, in the order the release's changelog Notes give: `setup-branch-protection.sh --only develop` for `develop`; with no option for `main` and the `release/*` ruleset. The merge box then reads the `PR Checks` result already reported.

To see what a branch requires (read-only): `gh api repos/<owner>/<repo>/branches/<branch>/protection/required_status_checks`, or `gh api repos/<owner>/<repo>/rules/branches/<branch>` for a branch a ruleset protects.

**Prevention.** The changelog Notes of WU-IAENG-467 give the order: the protection of each branch changes just before the workflow change merges into it. `setup-branch-protection.sh` removes the six old names only in the write that requires `PR Checks`, and prints each one it removed (`retired on <branch>`). `Adapters/scripts/tests/run.sh` fails when a `REQUIRED_CHECKS` name is not the name of a job in an installed workflow, so the framework cannot ship a required name that nothing reports.

---

## AG. A check stays displayed "in progress" although it succeeded

**Symptom.** A check of a Pull Request is listed as in progress (a yellow dot) long after it should have ended, and waiting on the checks, with `gh pr checks --watch` or the merge box, never returns. The log of the job, opened by hand, shows every step finished and the job green (journal entry D4 of the first deployment, issue #574).

**Cause.** Not established. The status shown on the Pull Request is not the one the job's run holds, and the journal does not say why they diverged. What is established is the state, not the mechanism: the run completed, and the Pull Request kept the earlier state of its check.

**Remedy.** First tell this case from a real wait. `gh run view <run-id> --json status,conclusion` says whether the run completed. A run whose status is `in_progress` or `queued` is waiting for real, and nothing is wrong. A run whose status is `completed` and conclusion `success`, under a check still shown in progress, is this case: re-run that job with `gh run rerun <run-id> --job <job-id>` (the job id is the job's `databaseId`: read it with `gh run view <run-id> --json jobs --jq '.jobs[] | {name, databaseId}'`), and read the new result. Re-run the whole run with `gh run rerun <run-id>` only when the job id cannot be found. A re-run that ends red is a real failure, handled as any failed check. Only a completed green run counts as a pass (`Workflows/FEATURE_DEVELOPMENT.md`, Step 8).

**Prevention.** None in the framework, because the cause is not known. Step 8 of `Workflows/FEATURE_DEVELOPMENT.md` already sends a required check that GitHub cut or that never completed to a re-run, and this entry adds the case where the run completed and the display did not. An Employee that waits on checks hands back after five minutes (Economy Rule 4) and names this entry when the run is complete.

---

# Adding an Entry

1. The Work Unit that fixes the incident adds the entry — same commit, or the fix is not complete (`Governance/CONTRIBUTING.md`, Section 7).
2. Fill all four fields. An entry without a Prevention is returned.
3. Generalise: name the mechanism, not the person or the project. If it does not generalise, it belongs in the project's catalog.
4. If the entry is the second of its class, the class gets a name and a rule — the Check Convention was written after the eleventh instance of class A; the aim is to write the rule after the second.

---

# Related Documents

- `Governance/CONTRIBUTING.md` — Section 7, the learning loop that feeds this catalog
- `Adapters/README.md` — the Check Convention (class A)
- `Standards/DATA_PROTECTION_STANDARD.md` — class M
- `Standards/COMMIT_STANDARD.md` — classes G and H
- `Templates/WORK_UNIT_REPORT.md` — class P
- `Templates/SESSION_STATE.md` — where a project's fresh incidents live before they generalise
- `Adapters/ai-runtimes/claude-code/TROUBLESHOOTING.md` — failures specific to the Claude Code runtime, such as a compaction setting that seems ignored; kept out of this catalog by `Core/AI_MANIFEST.md`, Principle X

---

# Metadata

Owner: IA Engineering

Version: 0.0.14

Status: Draft

Category: Governance

Severity: Recommended

Depends On:

- `Governance/CONTRIBUTING.md`
- `Adapters/README.md`

Referenced By:

- `Standards/GIT_STANDARD.md`
- `Governance/CONTRIBUTING.md`

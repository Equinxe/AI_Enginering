---
name: ia-init
description: Install IA Engineering into this project, once, after `git submodule add https://github.com/Equinxe/AI_Enginering ia-engineering` and `/add-dir ia-engineering`. Runs README's two checks, pins the latest release tag, asks the stack, then runs the framework's installer, setup-project.sh.
disable-model-invocation: true
argument-hint: "[stack]"
---

# Install IA Engineering into this project

**This skill points at the README and at one script. It does not contain the installation.**

`README.md`, Getting Started, in `ia-engineering/` is the authority for every check and step below, and `ia-engineering/Adapters/scripts/setup-project.sh` runs the installation itself. If anything here appears to contradict the README, the README is right and this file is a defect.

Announce each action before you take it. Never pass `--force`, never edit a file the installer refused to touch, never commit.

Run every command below with the Bash tool, never PowerShell: section 5 pipes through `grep -E` and `head`, and section 7's installer is a bash script. "Section N" is a `##` heading of this file; the numbered items inside section 5 are its steps, and the installer's four steps are its own.

---

## 1. Where you are

The session's working directory must be the root of the project, and the framework its submodule `ia-engineering/`:

```
git rev-parse --show-toplevel
ls ia-engineering/Adapters/scripts/setup-project.sh
```

- The working directory is the IA Engineering checkout itself (`Core/AI_MANIFEST.md` at its root): stop. `/ia-init` installs the framework into a project that imports it.
- Not a git repository, or `ia-engineering/` absent: stop and point at README Getting Started (`git init -b main`, then `git submodule add`).

## 2. Has it run here before?

If `.ia-engineering/stack` exists, the installer ran here before, completely or until a step failed. Say so, with the stack it holds. Then:

- Do not move the pin (section 5): `/ia-init` never upgrades. Moving to a newer release is README, **Which ref to pin**, a reviewed change of its own.
- The stack is the one recorded, but the file is project content: use it only if, with surrounding blanks removed, it is exactly one word of the `VALID_STACKS` line of `ia-engineering/Adapters/scripts/setup-project-bootstrap.sh`. Anything else (two words, other characters, an empty file): say what the file holds, put none of it in a command line, and stop.
- Ask the user whether to run the installer again (section 7) with that stack: it changes nothing that is current and runs the steps a failed run did not reach.
- If `main` has since been pushed to the remote, this run stops at section 4 all the same, before it reaches section 7: to `/ia-init` the project is then an existing repository. Say so when you report the previous run, so that the user does not wait for a rerun that will not come.

## 3. README's two checks

Run each on its own and read both results before anything else (README Getting Started, "First, two checks"). The first:

```
git config --get core.hooksPath
```

It must print nothing and exit 1, the key unset. A path: stop, unless section 2 found a previous run and the path is this project's `ia-engineering/Adapters/git-hooks`. An empty line with exit 0 is a `core.hooksPath` set to an empty value: stop too, and say so in those words, since the line shows nothing (the installer refuses it the same way, printing it as `''`). Relay README's paragraph on it: the project runs hooks of its own, and the Director decides how both sets run.

The second reads the remote, so first `git remote`. No `origin`: a new repository with no remote yet, and the check has nothing to read; say so and go on. With an `origin`:

```
git ls-remote --symref origin HEAD
```

- It prints nothing: a remote with no branch yet, a new repository. Go on.
- Its first line is not `ref: refs/heads/main` (or `develop`): stop, as README says.

## 4. An existing repository is not automated

If `main` is already on the remote (`git ls-remote --heads origin main` prints a line), stop. Say that this repository adopts by README's route for **An existing repository**, on a branch merged into `develop` by Pull Request, with its git steps dispatched to the DevOps Engineer (`Workflows/ONBOARDING.md`, The adoption route), and that `/ia-init` does not automate that route. Nothing was changed by `/ia-init`; `git status` shows what `git submodule add` staged.

## 5. Pin the latest release tag

README, **Which ref to pin**: a release tag, never a moving branch.

A tag alone is not a release. Anyone able to create a tag on the framework's repository can make one name any commit, including one that no Pull Request brought to `main`, and section 7 runs the pinned commit's installer, which sets this project's git hooks and Claude Code hooks. A release is a tag of the form `vMAJOR.MINOR.MILESTONE` or `vMAJOR.MINOR.MILESTONE.FIX`, digits only (`ia-engineering/Governance/VERSIONING_POLICY.md`, Format), whose commit is on the framework's `main`, which only a reviewed Pull Request reaches. Refs are named in full (`refs/tags/...`, `refs/remotes/origin/main`): git reads a tag named `origin/main` before the branch of that name.

1. `git -C ia-engineering status --porcelain` must print nothing. Otherwise stop: the framework checkout has local changes.
2. Fetch the tags and the framework's `main`:

   ```
   git -C ia-engineering fetch --tags origin
   git -C ia-engineering fetch origin refs/heads/main:refs/remotes/origin/main
   ```

   Either exits non-zero: stop. Say that the framework's tags or its `main` could not be fetched, with git's message, and that nothing was checked out. Do not go on to step 3: without the fetch, it reads the tags already there, and would report the wrong reason or pin an older release.

3. The latest release tag is the one line this prints. A tag of any other form is not a release and is never pinned:

   ```
   git -C ia-engineering tag --list "v[0-9]*" --sort=-version:refname | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+(\.[0-9]+)?$' | head -1
   ```

   Nothing printed: stop, and say that the framework has no release tag. From here on `<tag>` is that line, always written in double quotes.
4. Its commit:

   ```
   git -C ia-engineering rev-parse --verify --quiet "refs/tags/<tag>^{commit}"
   ```

   It prints a 40-character commit id, `<commit>`. Every command after this one names `<commit>`, never `<tag>`. Nothing printed, or a non-zero exit: stop. Say that `"<tag>"` could not be resolved to a commit, and that nothing was checked out; do not go on to step 5, which would read the empty id as a commit that is not on `main`.
5. That commit must be on `main`:

   ```
   git -C ia-engineering merge-base --is-ancestor <commit> refs/remotes/origin/main
   ```

   Exit 0: go on. Any other status: stop. Say that `"<tag>"` names a commit that is not on the framework's `main`, so it is not a release, and that nothing was checked out. Do not fall back to an older tag: what that tag is, is for the framework's maintainers to say.
6. `git -C ia-engineering cat-file -e "<commit>:Adapters/scripts/setup-project.sh"` must succeed. If it fails, that release predates the installer: do not check it out. Tell the user, and let them choose between pinning `"<tag>"` and following README's manual route at that tag, and keeping the commit the submodule has now (README: an early adopter may pin a specific `develop` commit). Stop if they choose the manual route.
7. Say which tag you pin, with its commit, and what the submodule held before (`git -C ia-engineering describe --tags --always`). Then:

   ```
   git -C ia-engineering checkout --quiet --detach <commit>
   git add ia-engineering
   ```

8. `git -C ia-engineering rev-parse HEAD` prints `<commit>`. Tell the user which tag is pinned, and its commit.

## 6. The stack

What the user typed after `/ia-init`: `$ARGUMENTS`. If that is exactly one word of the stack list below, use it. Otherwise ask, and never guess the stack from the files: README explains why. The stacks are those of the `VALID_STACKS` line of `ia-engineering/Adapters/scripts/setup-project-bootstrap.sh`, and README Getting Started says what each means: **`web` is a static front end**, a different stack from `node`, which ships a running process. Whatever the source, the stack that goes into section 7's command line is one word of that line, as it is written there, and nothing else.

## 7. Run the installer once

From the project root, with the Bash tool and a timeout of 600000 ms:

```
./ia-engineering/Adapters/scripts/setup-project.sh <stack>
```

Run it exactly once, as written, with no option. It announces its four steps, runs them in order, and stops at the first that fails. If the timeout cuts it off, say so and ask before running it again; it is safe to run again.

## 8. Relay what it printed

- Its list of steps, and its closing lines, verbatim.
- Every line that starts with `!`, verbatim: a step's refusal, or a file it left as it was.
- Exit 1: the step that failed and its status, as it printed them. Then stop. Do not fix what the step refused and do not run anything else: a linked `.claude`, a project's own agent at an Employee's name, or a project's own `core.hooksPath` is the Director's decision, and README Getting Started says what each needs.
- Exit 2: what it printed, then stop.

## 9. Exit 0

Tell the user:

- The framework is installed, pinned to `<tag>`. Nothing is committed yet.
- Start a new Claude Code session in this project: the hooks and the skills it installed are read at session start.
- Then type `/create-project`. It runs `Workflows/PROJECT_BOOTSTRAP.md`, the adoption commit and `CLAUDE.md` included.
- `/ia-init` itself is not installed in the project. Run again later, it changes nothing that is current, and it never upgrades (README, **Which ref to pin**).

---

## Why this file lives where it does

Claude Code offers a skill that sits in a subdirectory's `.claude/skills/` only once that directory is added with `/add-dir` (Claude Code v2.1.257 or later) or a file in it is read ([code.claude.com/docs/en/skills](https://code.claude.com/docs/en/skills), Load skills in monorepos and subdirectories). So `/ia-init` ships at the framework's own `.claude/skills/ia-init/`, beside the runtime configuration of the framework repository, and exists in every adopter's submodule before anything is installed: nothing is written at the user's level.

`install-skills.sh` does not copy it into the project. It is used once per project, from the submodule, and a copy would stay at the version of the day it was copied while the submodule moves on.

Slash commands are a Claude Code feature (`Core/AI_MANIFEST.md` Principle X): the installation itself is `setup-project.sh`, which a person runs from a terminal without Claude Code, and the README's manual route remains.

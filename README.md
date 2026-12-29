# IA Engineering

> **Building AI teammates, not AI tools.**

IA Engineering is an AI-agnostic Software Engineering Framework that transforms AI assistants into professional engineering teammates.

IA Engineering does not stop at code generation: its AI Employees write the code, and the framework governs everything around it — standards, workflows, reviews and releases.

---

## Getting Started

IA Engineering is imported into a project as a git submodule. It does not
replace your stack, your CI, or your tooling — it adds standards, workflows and
a roster of named Employees on top of them.

**What you need first.** `git`, and `bash` to run the scripts. On Windows,
that is the Git Bash that comes with Git for Windows. The `bash` that
PowerShell finds is WSL, not Git Bash
([`Governance/TROUBLESHOOTING.md`](Governance/TROUBLESHOOTING.md) entry AA).
With Claude Code you also need `jq`: `install-hooks.sh` uses it to merge into an
existing `.claude/settings.json` and to check that file. On GitHub,
`setup-branch-protection.sh` needs the GitHub CLI, `gh`, signed in
(`gh auth status`), and `jq`, which reads what GitHub answers. Git for
Windows does not include `jq`: install it with `winget install jqlang.jq`
(macOS: `brew install jq`; Debian or Ubuntu: `sudo apt-get install jq`).

**A new project, with Claude Code.** From the root of the project, a git
repository (`git init -b main` first if it is not one yet):

```bash
git submodule add https://github.com/Equinxe/AI_Enginering ia-engineering
```

Then open Claude Code in the project and type, once per project:

```
/add-dir ia-engineering
/ia-init
```

`/add-dir` makes Claude Code offer the commands the framework ships in
`ia-engineering/.claude/skills/`; it needs **Claude Code v2.1.257 or later**
([code.claude.com/docs/en/skills](https://code.claude.com/docs/en/skills),
Load skills in monorepos and subdirectories). Starting the session with
`claude --add-dir ia-engineering` does the same. `/ia-init` runs the two
checks below, pins the latest release tag and says which, asks the stack
(or `/ia-init node`), then runs
`./ia-engineering/Adapters/scripts/setup-project.sh <stack>`. That one
command runs the four installation scripts of the manual route below, in
their order, and passes on every refusal they make. It stops at the first
that fails, names it and says how to resume, and never uses `--force`.
Nothing is written under `~/.claude` and nothing is committed. Then start a
new session and type `/create-project`: it asks the project questions and
confirms the stack that `/ia-init` declared (`Workflows/PROJECT_BOOTSTRAP.md`,
Step 2). An existing repository is not
automated: `/ia-init` says so and stops, and the route below applies.

**Open Claude Code in the repository folder.** The guards and the commands
load from the folder where the session is opened, so open it in the folder that
holds `.git`, where the submodule was added. If your project folder keeps the
repository in a subfolder, next to data or documentation folders, opening
Claude Code one level up loads nothing, and nothing says so.

**A specification received as a Word, Excel or PDF file** cannot enter the
repository: the data policy refuses `.docx`, `.xlsx` and `.pdf` files at commit.
Keep the original outside the repository, and write a Markdown version of it in
`docs/`, which is what the project then reads and versions.

**Duration.** The time the installation takes depends on the load of the
machine, mostly on the agents it generates. Do not read it as a fixed figure.

**The manual route** is for a runtime other than Claude Code and for an
existing repository. It is the same installation, command by command.

**An existing repository**, one whose `main` is already on its remote, adopts
on a branch and merges it into `develop` through a Pull Request. `main`
receives the adoption at the project's first release, never before (Director
decision, 4 November 2026). The bootstrap installs a `pre-push` hook that
refuses every update of an existing `main`, so an adoption committed on `main`
could never be pushed.

**A project that adopted v0.0.15 by this route** read the framework's
documents from the framework repository's `develop`, as this page then said,
and keeps every Employee in the main checkout. It upgrades as `CHANGELOG.md`
says for v0.0.16 (Upgrading from v0.0.15): from that version it reads the
documents from its pinned submodule, and item 7 there replaces the worktree
paragraph its `CLAUDE.md` took word for word.

Every git step of the route, up to the opened Pull Request, is the DevOps
Engineer's: the Main Agent dispatches them and never runs them itself
(`Workflows/ONBOARDING.md`, The adoption route, which also names who reviews
and who merges).

First, two checks, from the repository's root. Run them on their own and read
both results before anything else:

```bash
git config --get core.hooksPath       # must print nothing
git ls-remote --symref origin HEAD    # first line must be: ref: refs/heads/main (or develop)
```

- If `git config --get core.hooksPath` prints a path, the project already runs git
  hooks of its own from there (husky, for example, sets `.husky/_`).
  `install.sh`, which the bootstrap runs, points that setting at the
  framework's hooks without looking at the project's (issue #280), and the
  project's hooks then stop running with no message. Stop: go on only once
  the Director has decided how both sets of hooks will run.
  `git config --show-origin --get core.hooksPath` names the file that sets it.
  Keep `--get` in both reads: where the framework's Claude Code hooks are
  already installed, they refuse the read without it when the command also
  holds a quoted path.
- If `git ls-remote` names another default branch, `master` for example,
  stop. The hooks, the checks and `Workflows/RELEASE.md` name `main` (a
  default of `develop` is part of the same model), and renaming the default
  branch is the Director's decision. The route starts once `main` is the
  remote's default.

Then, with both checks passed, create `develop` and the adoption branch (where
the remote already has a `develop`, replace the two `develop` lines with
`git switch develop` and `git pull --ff-only`):

```bash
git switch main
git pull --ff-only
git switch -c develop                      # develop starts as a copy of main
git push -u origin develop
git switch -c chore/adopt-ia-engineering   # every adoption commit goes here
```

```bash
# from the root of your project (skip git init if it is already a repository)
git init -b main
git submodule add https://github.com/Equinxe/AI_Enginering ia-engineering
git -C ia-engineering checkout v0.0.17   # pin a release tag: see "Which ref to pin" below
git add ia-engineering                   # records the pinned commit

# CI checks, git hooks, data-protection rules, PR and issue templates
./ia-engineering/Adapters/scripts/setup-project-bootstrap.sh <stack>

# turn the 42 Employee definitions into agents your runtime can dispatch to
./ia-engineering/Adapters/ai-runtimes/generate-agents.sh
```

**A project's own agent at an Employee's name.** `generate-agents.sh` writes
each Employee's agent in `.claude/agents/`, for example `code-reviewer.md` for
the Code Reviewer. An existing project may already have an agent of its own at
one of those paths. The run then leaves that file as it is, writes the other
agents and exits 1. It names the file on a line that starts with `!` and says
`not a generated agent`, and that Employee has no agent. To see this before
anything is written, run `generate-agents.sh --dry-run` first: it writes
nothing and names the same files.

- Renaming the project's agent is the project's change. It renames an agent the
  team already uses, so the Director decides it, and the new name.
- Rename the file with `git mv`, and change the `name:` in its frontmatter if
  it has one. Then run `generate-agents.sh` again. It now writes that
  Employee's agent.
- The installed pre-commit hook then refuses the renamed file: agents in
  `.claude/agents/` are generated in each clone and never committed. Add an
  anchored rule for that one file to `.ia-engineering/data-policy.allow`, as
  one line such as `^\.claude/agents/acme-code-reviewer\.md$`, and commit it
  with the rename in the adoption commit. Every later commit that changes that
  agent needs the same rule (`Adapters/ai-runtimes/README.md`, "In an adopting
  project the agents are per clone").

**Which ref to pin.** A submodule records one exact commit, and the framework
promises nothing across versions yet: `VERSION.md` Status is Active Development
and no backward-compatibility guarantee applies
(`Governance/VERSIONING_POLICY.md`). So pin a release tag, never a moving
branch; the latest is `v0.0.17`. A fix that lands on `develop` after a tag
reaches you only with the next tag. An early adopter who needs one sooner pins
a specific `develop` commit instead, and moves to the next tag when it is cut.
Upgrading is a deliberate `git -C ia-engineering checkout <newer tag>` followed
by `git add ia-engineering`, reviewed like any other change. Before the
`git add`, check that the tag resolved to the commit the framework's repository
holds for it: `git -C ia-engineering rev-parse HEAD` and
`git -C ia-engineering ls-remote origin 'refs/tags/<tag>^{}' 'refs/tags/<tag>'` must
print the same commit: take the `^{}` line when it is present (an annotated tag),
otherwise the plain line (a lightweight tag). If they
differ, stop and do not record the pin. Then re-run
`setup-project-bootstrap.sh <stack>` (the value in `.ia-engineering/stack`)
**without `--force`**: it adds what the new version needs, appends missing
rules to `.gitattributes` and `.gitignore` (commit them with the upgrade), and
lists with `!` each existing file it left alone. Leave the `already exists`
stack files as they are. Copy an Adapter by hand over a file that `differs from
the Adapter` only if you never edited that file, since `--force` replaces every
existing file the script manages at once, your Dockerfile and Work Unit
registry included. Then re-run `install-hooks.sh` and `install-skills.sh`, and
then `generate-agents.sh`: an Employee definition that changed upstream reaches
your agents only through that run. `generate-agents.sh --check` exits 0 once
every agent is current. The version's `CHANGELOG.md` entry says what changed.

If the framework comes from a local directory instead of a URL, `git submodule
add` fails with `fatal: transport 'file' not allowed`; see
[`Governance/TROUBLESHOOTING.md`](Governance/TROUBLESHOOTING.md) entry Y.

On Windows, `git submodule add` may also print `warning: in the working copy of
'.gitmodules', LF will be replaced by CRLF the next time Git touches it`. That
comes from Git for Windows' default `core.autocrlf=true` and concerns your
working copy only: the committed `.gitmodules` keeps LF. Nothing needs doing.

`<stack>` is one of `node`, `web`, `python`, `go`, `jvm`, `dotnet`, `php`,
`generic`. **`web` is a static front end** — a site or single-page application
built to files and served by a web server — and it is a different stack from
`node`, which ships a running process. Neither can be told from the other by
looking at `package.json`, which is why the choice is recorded rather than
guessed.

Using Claude Code as the runtime? Two more, both **required for Claude Code** (without them no hook or `/create-project` skill is loaded) and not needed for any other runtime:

```bash
./ia-engineering/Adapters/ai-runtimes/claude-code/install-hooks.sh   # refuse before, not report after
./ia-engineering/Adapters/ai-runtimes/claude-code/install-skills.sh  # adds /create-project and /dashboard
```

With Claude Code, the four scripts are also one command from a terminal,
once the release tag is pinned and the two checks pass:
`./ia-engineering/Adapters/scripts/setup-project.sh <stack>`, the command
`/ia-init` runs. Exit `0` every step done, `1` a step failed or
`core.hooksPath` is the project's own, `2` it could not start, with nothing
run. Run again, it changes nothing that is current.

### Which model runs which task

Each Employee has a default tier: Strategic Judgment or Standard Execution. The
Main Agent sets the tier for each Work Unit from the task itself, and only
reaches Frontier with the Director's approval each time
([`Core/CAPABILITY_TIERS.md`](Core/CAPABILITY_TIERS.md)). Your project's tier
map turns each tier into a model. On a real project, choose the model per task
(Director decision, 28 Oct 2026):

| Tier | The task | Claude Code alias | On the Anthropic API, 1 Dec 2026 |
|---|---|---|---|
| Lightweight Execution | a lookup, a status check, a mechanical edit with a pass/fail result | `haiku` | Haiku 5.5 |
| Standard Execution | implementation against an existing contract, documentation, a test plan, review of a non-sensitive change | `sonnet` | Sonnet 5.5 |
| Strategic Judgment | a tradeoff with no precedent, cross-cutting work, security, compliance or financial risk | `opus` | Opus 5.5 |
| Frontier | Strategic work that has fallen short, with the Director's approval each time | `fable` | Fable 5.2 |

Record that choice in `.ia-engineering/tier-map`, regenerate the agents, check
the result, and commit the file:

```
# .ia-engineering/tier-map: the model follows the task (who decided, and when)
map=strategic=opus,standard=sonnet,lightweight=haiku,frontier=fable
effort-map=strategic=high,standard=,lightweight=,frontier=
```

```bash
./ia-engineering/Adapters/ai-runtimes/generate-agents.sh                   # rewrites the agents from the map
./ia-engineering/Adapters/ai-runtimes/generate-agents.sh --print-tier-map  # first line: # mapping: file (...)
```

**Without the file**, `generate-agents.sh` uses its own defaults: `opus` for
the Strategic Judgment Employees, `sonnet` for every other Employee, and
`haiku` and `fable` only when a Work Unit's tier is overridden.
`--print-tier-map` then starts with `# mapping: defaults (target claude-code;
no .ia-engineering/tier-map in the project)`. Those defaults belong to the
framework, not to your project: they apply without anyone having chosen them.
To see which mapping is in force at any time, run `--print-tier-map`. The
Claude Code session-start hook prints the same mapping as `Tier map in force`
at the start of every session. `generate-agents.sh --check` reports agents
generated with another mapping as differing in the tier mapping only.

Write the aliases, not full model IDs. A Tier Override passes the model on
each dispatch, and a Claude Code dispatch takes an alias, so a full ID such as
`claude-sonnet-5-5` makes every override that changes the model stop and ask
the Director. An alias moves to the newer model when one ships. On Amazon
Bedrock, Google Cloud's Agent Platform, Microsoft Foundry and Claude Platform
on AWS, `sonnet` and `haiku` resolve to older models
([code.claude.com/docs/en/model-config](https://code.claude.com/docs/en/model-config)),
so pin them there with the provider's `ANTHROPIC_DEFAULT_*_MODEL` variable.
[`Adapters/ai-runtimes/README.md`](Adapters/ai-runtimes/README.md) has the
file's rules and the provider details.

### Branch protection

On GitHub, one command configures the five required status checks, branch
protection, and the release-branch ruleset:

```bash
./ia-engineering/Adapters/scripts/setup-branch-protection.sh
```

On any other forge it changes nothing and prints the equivalent as a checklist
to apply by hand.

On a repository that already has protection, a run keeps it. Its required
checks become the union of the project's and the framework's, each keeps the
app it is tied to, and no setting is lowered, required signed commits
included. The one exception is the six names the `PR Checks` job replaced in
WU-IAENG-467: they are removed in the write that requires `PR Checks`. The
default branch must be `main` or `develop`; for any other, the
script refuses and names it. On a private repository on GitHub Free, GitHub
refuses branch protection. The script says so, changes nothing and exits 1.
Only the local hooks and the CI checks then enforce the rules, and the checks
cannot be required ([`Governance/TROUBLESHOOTING.md`](Governance/TROUBLESHOOTING.md)
entry AD, which also gives their cost in Actions minutes). What that changes: a
red check no longer stops a merge, so whoever merges reads the checks first. The
choices open to the Director, and the merge policy for this case, are the
subject of issue #567 and are not decided here.

### The steps that are not commands

First, decide what to keep of what the bootstrap wrote for a new, containerised
project. Two of its files may not suit an existing one:

- `./Dockerfile`, the stack's starter. The bootstrap writes it only where the
  project has none, and lists an existing one with `!` as left untouched.
- `.github/workflows/ghcr-publish.yml`. On every push to `main` and every `v*`
  tag it builds `./Dockerfile` and publishes the image to
  `ghcr.io/<owner>/<repo>`. On a private repository each run spends Actions
  minutes.

To decline one, delete it before the adoption commit, so it never enters the
repository. Declining the starter `Dockerfile` means declining
`ghcr-publish.yml` too, since it builds that file, and deleting the
`Dockerfile` zone from `.ia-engineering/risk-map.yml`, because
`check-risk-map.sh` fails on a zone that matches no file. The drift check
cannot yet tell a declined file from a missing one: every session start
reports each deleted file as one to act on, and advises re-running the
bootstrap (issue #464). Do not re-run it for that line. To stop
`ghcr-publish.yml` without that line, keep the file and make it run only when
someone starts it: replace its `on:` block, the four lines down to
`tags: ['v*']`, with the line `on: workflow_dispatch`. The drift check reads
only that the file exists.

Make the adoption commit: the submodule, the installed tooling and the minimal
`CLAUDE.md` the installation wrote, signed `Employee: DevOps Engineer`
(`Workflows/PROJECT_BOOTSTRAP.md` Step 4), with a `Work Unit:` line naming the
adoption Work Unit, registered in `Registry/work-units.yml` in that same commit.
Its message also carries a `RISK:` record (`Standards/RISK_STANDARD.md`, The
Risk Record), because the commit adds CI workflows, which the starter Risk Map
classes as sensitive. For example, at the start of a line:
`RISK: adds the CI checks and git hooks this project's changes are judged by | tier=Medium | mitigation=the framework's Adapters as shipped; the project's own files left untouched | decided_by=Director`.
In a new repository it is your first commit, and it goes to `main` without a
Pull Request, so the trailer checks (`Work Unit Exists`, `Employee Trailer`),
which run on Pull Requests only, never read it: the `commit-msg` hook refuses
an unregistered Work Unit, but not a missing line. In an existing repository
it is the first commit of `chore/adopt-ia-engineering`, and both checks read it
on the Pull Request below.

The installation has written a minimal `CLAUDE.md` from the fenced block under
**Template** in `Templates/PROJECT_CLAUDE.md`, ending with a To Complete
section. Have the Main Agent dispatch the DevOps Engineer to complete it with
your answers (where the installation wrote none, to create it from the block's
contents only, not the whole file, whose other sections explain how to fill it
in). The Main Agent never writes
the file itself (`Core/MAIN_AGENT_CONDUCT.md`, Dispatch Discipline). If your
project already has a `CLAUDE.md`, it is kept, and the block is merged into it
as that template's section **A project that already has a `CLAUDE.md`** says,
so your build commands and conventions stay. It is the contract every session
reads first; a project without one starts every session with no context and
no rules. The DevOps Engineer commits it on its own, after the adoption
commit, signed `Employee: DevOps Engineer` (Director decision, 4 November
2026), so every commit of the adoption has the same signer. That commit
carries a `Work Unit:` line of its own, registered in that commit, because the
hook does not require the line. In an existing repository it is the second
commit of `chore/adopt-ia-engineering`.

An existing repository then merges the adoption into `develop`. Push the
branch with `git push -u origin chore/adopt-ia-engineering` and open a Pull
Request from it to `develop`, its description filled in from the installed
`.github/PULL_REQUEST_TEMPLATE.md`. A project that already had a pull
request template of its own keeps it: the bootstrap leaves it as it is and
does not fail on it, and `install.sh --check` lists one action, to copy into
it by hand the framework's parts it lacks (the `Work Unit:` line, Merge
danger, How to test, the Falsifiability item) from
`ia-engineering/Adapters/github/PULL_REQUEST_TEMPLATE.md` (issue #472). The Pull Request runs the CI workflows
that the adoption commit adds, and `Work Unit Exists` and `Employee Trailer`
read the two adoption commits and none from before them. The adoption is
larger than the 1,500-line review limit: its first commit alone adds about
1,700 lines of the framework's files (1,660 and 1,741 in the two replays of
WU-IAENG-436), before the merged `CLAUDE.md`. So `PR Size` fails until the
Director applies the `size/approved` label to the Pull Request
(`Standards/PULL_REQUEST_STANDARD.md`, Reviewability), creating the label
first if the repository has none. The
advisory `Risk Map` check is a warning in the `PR Checks` job until the map is
complete, as said below, and does not hold the merge. Merge the Pull Request
only when the Code Reviewer has approved it, the Director has applied
`size/approved`, and the five checks `setup-branch-protection.sh` makes
required all pass: PR Checks (whose steps are PR Compliance, Work Unit Exists,
Employee Trailer, Shellcheck Adapters, Validate Workflow YAML and PR Size),
Hook Tests, Script Tests, Framework Validation and Data Policy. Who merges is `Workflows/FEATURE_DEVELOPMENT.md` Step 8. Merge with a
merge commit, never a squash, which would fold the two signed commits into one
(`Standards/COMMIT_STANDARD.md`). On a private repository on
GitHub Free, GitHub offers no branch protection, so nothing can make a check
required: only the local git hooks and the CI checks enforce the rules there,
a red check does not block the merge, and whoever merges reads the checks
first.

Then `git switch develop` and `git pull --ff-only`. The switch prints
`warning: unable to rmdir 'ia-engineering': Directory not empty`, because the
local `develop` has no submodule until the pull brings in the merge. That
warning needs nothing done.

If the project had its own agent at an Employee's name (above), run
`./ia-engineering/Adapters/ai-runtimes/generate-agents.sh` again after the
pull. The switch checks out the `develop` from before the adoption, which
still tracks the project's file at that path. Git writes a tracked file over
an ignored one without asking, so the switch replaces the generated agent with
the project's file, with no message. The pull then brings in the rename and
deletes the file at that path. That Employee has no agent until the agents are
generated again, and session start says one is missing.

Then delete the adoption branch, locally and on the remote.
`Workflows/FEATURE_DEVELOPMENT.md` Step 8 (items 5 and 6) does this for every
merged branch, and names who runs it. Both checks must print `merged` first:

```bash
git merge-base --is-ancestor chore/adopt-ia-engineering origin/develop && echo merged          # prints merged
git merge-base --is-ancestor origin/chore/adopt-ia-engineering origin/develop && echo merged   # prints merged
git branch -d chore/adopt-ia-engineering
git push origin --delete chore/adopt-ia-engineering
```

A check that prints nothing means commits of the branch that never reached
`develop`. Then delete nothing, locally or on the remote, and bring the branch
to the Director.

Then create
`.ia-engineering/SESSION_STATE.md`, and copy into its Governance Deviations in
Force section any deviation the `CLAUDE.md` merge recorded. The helper
`./ia-engineering/Adapters/scripts/create-session-state.sh` creates the file: it
refuses before the first commit and never overwrites an existing file, writes the
fenced block with the project name and today's date in the form described below,
and checks that the file is gitignored. By hand, it comes from the fenced block under **Template** in
`Templates/SESSION_STATE.md`: the block's contents only, not the whole file,
whose other sections explain how to keep the state file and are not part of
it. Fill in the placeholders, and at least the `_Last updated:` line with
today's absolute date in the form `6 October 2026` (day, English month name,
year). The session-start hook reads the date from that line and reports a
date it cannot parse, the placeholder included. It also reads a Next Step or
Blocked On section shaped as the template's placeholder, one bracketed text,
as not filled in, rather than copying it as the step to take, and shows its
first line. This file is the project's dated operational state,
read right after `CLAUDE.md` on every resume, and never committed (the install
gitignores it). The installer (`setup-project-bootstrap.sh`) has already written it, before the adoption commit, also where it writes no `CLAUDE.md`, so the session state is never lost. Where it did not, create it **after** those two commits, not before: the session-start
hook compares the file's modification time with the latest commit, so a file
that predates the first commit is reported as "1 commit(s) behind" on the very
first session. In an existing repository, create it once `git pull --ff-only`
has brought the merge into `develop`, since the merge commit is newer than
both. `Workflows/PROJECT_BOOTSTRAP.md` walks
through the questions behind it — including the one that decides whether your
project needs a Domain Employee of its own.

Until the first release, an existing repository's `main` stays as it was
before the adoption. Whatever deploys from `main` keeps deploying that code,
and work merged into `develop` reaches production only through a release
(`Workflows/RELEASE.md`), which the Director may cut as soon as the adoption
is merged. `release.sh`, which that workflow runs, reads a `VERSION.md` and a
`CHANGELOG.md` that the adoption does not install. Before that release's
Step 1, one Work Unit creates `CHANGELOG.md`, with an
`## [Unreleased] - Bootstrap` section that names each Work Unit the release
carries, and the release's Step 2 creates `VERSION.md`.
`Workflows/RELEASE.md`, An Adopting Project's First Release, gives both
files' shape. Run the script from the project's root as
`./ia-engineering/Adapters/scripts/release.sh`: it then releases the project.
The framework's `ghcr-publish.yml` does not run before the first release,
since it runs on pushes to `main` and on tags. A workflow of the project's own that runs only
for Pull Requests to `main` does not run for those to `develop` until
`develop` is added to its branches. A fix cannot go through
`Workflows/HOTFIX.md` before that release. A branch cut from `main` has no
`Registry/work-units.yml`, so the `commit-msg` hook refuses a commit there
that claims a Work Unit. Do not create the registry on `main` to get around
this: it would adopt `main` in part, against the route above, and collide
with `develop`'s registry at the back-merge. A fix that cannot wait goes out
in that first release.

Complete `.ia-engineering/risk-map.yml` in one of your first Work Units. The
bootstrap's starter maps only the files it installed. Until each of the eight
categories of `Standards/RISK_STANDARD.md` is either mapped to your project's
paths or declared absent with a reason someone else can check
([`Templates/RISK_MAP.md`](Templates/RISK_MAP.md)),
`./ia-engineering/Adapters/scripts/check-risk-map.sh .` fails with one error
per category it cannot find: "category '…' is neither mapped to a path nor
declared absent". The **Risk Map (advisory)** CI check runs that command on
every Pull Request, as a step of the `PR Checks` job. It does not block a
merge, but it is a warning on every Pull Request until the map is complete,
and a warning that is always there teaches everyone to ignore warnings.

### Daily use

Once the adoption is merged, the daily loop with Claude Code is in
[`Adapters/ai-runtimes/claude-code/DAILY_USE.md`](Adapters/ai-runtimes/claude-code/DAILY_USE.md):
how a Work Unit starts, where you approve its plan, how an Employee works in
its own worktree, who reviews and who runs `gh pr merge`, how the worktree and
the branch are cleaned up, and where you run a command that a guard refuses.
[`Adapters/ai-runtimes/claude-code/TROUBLESHOOTING.md`](Adapters/ai-runtimes/claude-code/TROUBLESHOOTING.md)
starts with an index from a refusal's text to its entry.

### Working on the framework itself

Everything above is for *consuming* IA Engineering inside another project. If you
have instead been handed *this* repository to work on the framework itself, start
with two documents: `CLAUDE.md` — the operating contract every session in this
repository reads first — and
[`Governance/CONTRIBUTING.md`](Governance/CONTRIBUTING.md), which defines how a
change to the framework is proposed, reviewed, and landed.

---

## What this is not

- **Not a prompt library.** There are no prompts to paste. The content is
  standards, workflows and role definitions that an AI reads as its operating
  rules.
- **Not only a code generator.** Its Employees do write code: the Backend
  Engineer, the Frontend Engineer and the others implement, test and commit.
  What the framework adds is how that work is decomposed, reviewed and
  released.
- **Not tied to one AI.** The framework content names no vendor. Everything
  runtime-specific lives under `Adapters/ai-runtimes/`, and today only the
  Claude Code adapter has been executed end to end.
- **Not a substitute for engineers.** The Director makes every final decision,
  and several gates exist specifically to stop an agent passing them alone.

## What is proven, and what is not

Honest scope, because adopting a framework on a false claim costs more than
skipping it:

| | |
|---|---|
| **Proven by execution** | as of v0.0.17: 212 framework self-validation checks, 4237 behaviour tests over the check scripts, 2870 over the runtime hooks, and five required CI checks — all green on every merge, on Linux |
| **Proven once, end to end** | a fresh project importing the framework, bootstrapping, generating its 42 agents, installing hooks that refuse a bad commit and accept a good one |
| **Not yet proven** | **the framework has only ever been used on itself.** No third-party project has adopted it. The first one will find things `Governance/TROUBLESHOOTING.md` does not yet contain |
| **Not yet proven** | 24 of the 42 Employees have never been dispatched. Their definitions are careful; carefulness is not evidence |

---

## Why?

Modern AI can generate code.

Professional software engineering requires much more.

Successful projects depend on:

- Architecture
- Collaboration
- Documentation
- Git discipline
- Code reviews
- Small and reviewable changes
- Maintainability

IA Engineering teaches AI how to work inside a real engineering team.

---

## Core Principles

- Human First
- Engineering Before Automation
- Incremental Development
- Reviewability
- Transparency
- Maintainability
- Continuous Improvement
- AI Agnostic

See `Core/AI_MANIFEST.md` for the complete manifesto.

---

## Framework

```

AI Manifest
↓
Standards
↓
Employees
↓
Workflows
↓
Project Context
↓
Implementation

```

Each layer extends the previous one without violating its rules.

---

## Current Status

Current Version

```

v0.0.17 - Premier déploiement

```

Completed

- ✅ Core (AI Manifest, Glossary, Decision Tree, Main Agent Conduct, Agent Conduct, Orchestration, Agent Chains, Employee Selection, Capability Tiers, Context Budget)
- ✅ Standards (Standards First, Git, Commit, Branch, Pull Request, Documentation, Code Quality, Testing, Risk, Data Protection)
- ✅ Employees (42 AI Employee definitions across 8 categories, each with a Default Complexity Tier; projects add Domain Employees for their own business domain)
- ✅ Workflows (10 engineering workflows, from feature development to incident response, project bootstrap, and multi-session autonomous delivery)
- ✅ Templates (Work Unit, Work Unit Report, Pull Request, ADR, Incident Report, Test Plan, Employee Brief, Pole Brief, Domain Employee, Project Charter, Project CLAUDE.md, Project Glossary, Session State, Risk Map, Root Cause Analysis, Director Decisions)
- ✅ Orchestration (Main Agent dispatch protocol, 6 named Agent Chains)
- ✅ Examples (6 end-to-end chain walkthroughs on a single fictional project)
- ✅ Capability Tiers (AI-agnostic execution tiers matching capability to Work Unit complexity)
- ✅ Adapters (GitHub git hooks, Actions CI checks, PR template, branch protection setup script, CI/CD + GHCR publishing, GitHub Issue Templates, data-policy scanner, PR size gate, Claude Code runtime hooks, independent review bot)
- ✅ Project Bootstrap (dedicated bootstrap workflow, Project Charter template, CI/CD + GHCR publishing adapters, GitHub Issue Templates, compliance and business/product hardening)
- ✅ Governance (Contributing, Versioning Policy, Deprecation Policy, Troubleshooting Catalog, Dispatch in Practice)
- ✅ Registry (machine-readable roster, agent chains, workflow steps and gates, Work Units — derived from the governed documents, never authoritative over them)
- ✅ Automation (framework self-validation in CI, one-command Adapter installation, release-workflow automation up to the Director gate, runtime agent generation from the Employee definitions)
- ✅ Convergence (governance concepts absorbed from sibling frameworks and made framework-wide: a shared Risk scale with stop tiers, structural Data Protection with a pre-commit hook and a history-scanning CI check, the Work Unit Report and Session State contracts, Domain Employees with a project roster, a review-size gate, the escape-hatch ban list enforced by Claude Code hooks, multi-lens review, the dependent-task queue, the conductor/pole Autonomous Delivery workflow, and the Troubleshooting Catalog with its learning loop)
- ✅ Portability (the framework made runnable off its own repository: the four Pull Request checks extracted from CI into scripts any forge can run with a real behaviour suite, a host seam where the host fetches and acts but never decides, seven first-class stacks each pinned to a starter Dockerfile, the Risk Map by which a project classifies its own paths, and an already-started-project adoption path that never overwrites the project's own work)
- ✅ Precision (the framework made exact and usable: every front-facing surface audited and pinned against drift by the validator, the controls that grade a Pull Request attacked from the inside and each finding closed as a check, a hook rule or a stated limit, the newcomer path dogfooded on real adoptions, and a local usage dashboard for roster and chain tuning)
- ✅ Adoption (the framework prepared for a project other than its own: an adopting project's drift from the framework shown at every session start, the adoption rehearsal's Blocker and Majors fixed, the context and guard hooks made to hold under parallel agents, and the Director's Core and Standards texts committed verbatim)
- ✅ Usage (the framework made usable day to day on a project other than its own: an existing repository adopting through a Pull Request to `develop` and releasing with the framework's own script, Employees working in git worktrees from agents that name the framework, the guards lightened for six parallel subagents per machine under a stated cap, and installers that keep what they find)
- ✅ Premier déploiement (what the framework's first deployment on a real project taught: a one-command installation that writes the project's contract and state file, installed CI that is green and costs about a fifth of what it did, the conduct re-read after every compaction, one versioned log of the Director's decisions, Employees that cap their own context, a guard that refuses a generic dispatch, and workstation profile paths refused by the data-policy check)

Planned

- Économie — the next milestone, targeting v0.0.18, named by the Director on 22 December 2026

---

## Repository Structure

```

Core/
Standards/
Employees/
Workflows/
Templates/
Examples/
Governance/
Registry/
Prompts/
Adapters/

```

---

## Roadmap

- Foundation
- Engineering Standards
- Employee System
- Workflow Engine
- Templates
- Orchestration
- Examples
- Capability Tiers
- Adapters
- Governance
- Automation
- Convergence
- Portability
- Precision
- Adoption
- Usage
- Public Release

---

## Contributing

See **[`Governance/CONTRIBUTING.md`](Governance/CONTRIBUTING.md)**: how a change
to the framework is proposed and reviewed, what a new Employee, Workflow,
Template or Standard must contain, the higher bar for anything under `Core/`,
the Code of Conduct, and the learning loop that turns an incident into a rule
and a rule into a mechanical control.

Two things worth knowing before opening a Pull Request:

- **Every commit carries a `Work Unit:` and an `Employee:` trailer**, and CI
  resolves both against `Registry/` on every Pull Request. The `commit-msg` hook
  refuses the commit before it exists when the `Employee:` name is not on the
  roster or the `Work Unit:` id is not in `Registry/work-units.yml` as staged,
  so register the Work Unit in the same commit. A commit with no `Work Unit:`
  line passes the hook; only the CI check refuses it.
- **The review limit is 1,500 changed lines.** Past that a review is a skim.
  Split the change, or the Director accepts the size explicitly with a label.

---

## License

Licensed under the Apache License, Version 2.0. See `LICENSE.md` for the full text.

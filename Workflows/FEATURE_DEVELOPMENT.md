# Feature Development Workflow

---

# Purpose

This workflow defines the end-to-end process for delivering a feature from business requirement to production-ready code.

It governs every engineer involved in feature development and ensures that every change passes through design, implementation, review, and validation before reaching the shared codebase.

---

# Trigger

- Director or Product Manager requests a new feature.
- The Main Agent plans a feature (`Core/ORCHESTRATION.md` Step 3).

---

# Actors

| Actor | Role in this workflow |
|---|---|
| Main Agent | Decomposes the feature into Work Units and chooses each one's Employee (Step 1) — its own Orchestration Step 3, not a dispatch; may execute the Step 8 merge itself under the Director's standing exception, only on its conditions (`Core/MAIN_AGENT_CONDUCT.md`, Git Execution via Named Employee) |
| Engineering Manager | Decomposes the feature instead of the Main Agent only when it is multi-pole work — work the Director has mandated under `Workflows/AUTONOMOUS_DELIVERY.md`; resolves the escalations below; may merge (Step 8) |
| Business Analyst | Documents acceptance criteria before the workflow begins |
| Software Architect | Reviews architecture impact, approves ADR if needed |
| Engineer | The implementing Employee chosen per `Core/EMPLOYEE_SELECTION.md` — most often a Development Employee, not only one (`Core/AGENT_CHAINS.md`, The Engineer Step). Implements the assigned Work Unit |
| Code Reviewer | Reviews the Pull Request |
| QA Engineer | Validates the implementation against acceptance criteria |
| Technical Lead | Resolves technical blockers, bridges architect and engineers |
| Compliance Engineer | Consulted when the Work Unit's scope involves regulated or sensitive data (PII, payment data, health data) or a named regulatory framework (GDPR, HIPAA, PCI-DSS, SOC 2, ISO 27001) |
| Security Engineer | Consulted when the Work Unit's scope involves authentication or authorisation, secrets or credentials, a trust boundary between systems, cryptography, or user-supplied input reaching a query, a filesystem path or a command |

---

# Prerequisites

Before this workflow begins:

- The feature has documented acceptance criteria from the Business Analyst or Product Manager.
- The Software Architect has reviewed the feature for architectural impact.
- If the feature introduces architectural changes, an ADR is approved before implementation begins.

---

# Steps

## Step 1 — Work Unit Definition

**Actor:** Main Agent (`Core/ORCHESTRATION.md` Step 3)

1. Receive the feature request with acceptance criteria.
2. Decompose the feature into atomic Work Units (one independently reviewable engineering task each).
3. For each Work Unit, define:
   - Objective
   - Context
   - Inputs
   - Outputs
   - Definition of Done
   - Standards applicable
   - Expected commit message
4. Choose each Work Unit's implementing Employee per `Core/EMPLOYEE_SELECTION.md`.

**Output:** Work Units defined, each with its Employee.

**Handoff to:** Step 2 (each Employee works their assigned Work Unit independently).

This step is the Main Agent's own planning, not a dispatch, and its plan is the one `Core/ORCHESTRATION.md` Step 3 presents to the Director before anything is dispatched. That plan states the estimated token cost of each Work Unit, as set out in Economy Rules, rule 5. When the feature is multi-pole work — the Director has mandated it under `Workflows/AUTONOMOUS_DELIVERY.md`, which the Main Agent never decides alone — the Main Agent dispatches the Engineering Manager to define the Work Units instead, and the run continues under that Workflow (`Core/AGENT_CHAINS.md`, Work Unit Decomposition).

---

## Step 2 — Branch Creation

**Actor:** Engineer

1. Checkout the latest `develop` branch.
2. Create a feature branch following the Branch Standard: `feature/short-description`. For a documentation-only Work Unit, use `docs/short-description` instead (`Standards/BRANCH_STANDARD.md`).
3. Confirm the Work Unit objective and acceptance criteria before writing any code.

**Output:** Feature branch ready for development.

**Handoff to:** Step 3.

---

## Step 3 — Implementation

**Actor:** Engineer

1. Implement the Work Unit following the Code Quality Standard.
2. Write tests following the Testing Standard. Tests must be written alongside the code, not after.
3. Verify the implementation meets the Work Unit's Definition of Done.
4. Run locally the tests that cover the change first: the test file, or the section of the suite, that exercises it, where the suite can run one. Run at most one full suite at a time, never in the background or fanned out, and bound it with a timeout; a run the timeout ended is not evaluated, never passed. The required CI checks on the Pull Request run every suite (`Templates/EMPLOYEE_BRIEF.md`, Constraints and Boundaries).

**Output:** Implementation complete, the tests that cover the change passing locally.

**Handoff to:** Step 4.

---

## Step 4 — Commit

**Actor:** Engineer

1. Stage only the files relevant to this Work Unit.
2. If the Work Unit is not already registered, add it to `Registry/work-units.yml` (id, employee, title, milestone, delivers) in this same commit. In a project that imported the framework this is the PROJECT's own registry (the bootstrap writes an empty starter; the check never reads the framework's). The required `Work Unit Exists` CI check resolves every commit's `Work Unit:` trailer against that file and fails the Pull Request if the ID is not registered there — see `Registry/README.md`. For the `milestone` value: in the framework repository, the current in-progress milestone is declared in `VERSION.md` ("Next Milestone") — a new Work Unit's `milestone:` uses that name. A project that imported the framework has no framework milestones, and no `VERSION.md` before its first release: its `milestone:` is the project's own release or iteration label. Every Work Unit merged before that first release, the adoption Work Unit included, uses `Bootstrap` (`Registry/README.md`, Work Unit `milestone` in a Consuming Project; `Workflows/RELEASE.md`, An Adopting Project's First Release). A plan's Work Units may instead be registered up front, in one bookkeeping Pull Request merged before any of them is dispatched; each Work Unit's own Pull Request then edits only its own entry, and a reserved Work Unit not delivered by the release is moved to a later milestone or removed (`Adapters/scripts/release.sh check`, condition 1, refuses a milestone with one undelivered).
3. Write a commit message following the Commit Standard (Conventional Commits).
4. One Work Unit = one commit. Do not bundle unrelated changes.

**Output:** Commit on the feature branch.

**Handoff to:** Step 5.

---

## Step 5 — Pull Request

**Actor:** Engineer

1. Push the feature branch to remote.
2. Open a Pull Request targeting `develop`.
3. Fill in the PR description: what changed, why, how to test, linked Work Unit.
4. Assign the Code Reviewer.
5. Open it ready for review, not as a draft, when its checks are needed. In the first deployment a draft Pull Request started no check, and nothing on the page said so: the Employee waited for results that never came (issue #574, F28). None of the five check workflows the bootstrap installs (`pr-validation.yml`, `framework-validation.yml`, `data-policy.yml`, `control-path-guard.yml`, `ci-build-test.yml`) holds a draft condition; only the optional review bot (`review-bot.yml`) skips drafts. A draft that starts no check in a project therefore comes from that project's own workflows or settings. When no check appears, look at whether the Pull Request is a draft before anything else, and mark it ready for review.
6. Do not read a slow start as a failure. Checks started more than 15 minutes after a push in that deployment (#574, F28), and a Pull Request with no check yet is not a Pull Request with a red one. An Employee waiting on them hands back as Economy Rule 4 says and does not poll.
7. Know what an edit re-runs. Editing the title or description re-runs `PR Checks` and `Framework Validation` only. `Data Policy` and `Control Path Guard` listen to `opened`, `synchronize` and `reopened` (and `Control Path Guard` to the label events), not to `edited`. To re-run all of them, push.
8. When the Pull Request touches a control path (`Adapters/scripts/check-control-paths.sh` lists them), ask the Director for `control-change/approved` once, when the branch no longer moves: after the last push, the last merge of `develop` into the branch, and the last change to any other label. The Control Path Guard accepts only a `labeled` event for that label, sent by the Director, on the current head commit. Any later push, and any later label added or removed, judges the Pull Request without it and turns the guard red again, so a label asked for early is lost at the next update and has to be asked for again (#574, F24). Registry conflicts make a branch move several times: finish them first.

**Output:** Pull Request open and ready for review.

**Handoff to:** Step 6 (Code Review Workflow).

---

## Step 6 — Code Review

**Actor:** Code Reviewer

Follow the **Code Review Workflow**.

**Output:** Pull Request approved or changes requested.

**Handoff to:** Step 7 (if approved and the Pull Request changes executable behaviour, as Step 7 defines it), Step 8 (if approved and it does not), or back to Step 3 (if changes requested).

---

## Step 7 — QA Validation

**Actor:** QA Engineer

This step runs when the Pull Request changes executable behaviour, and is skipped when it does not. Step 8 lists the approvals that apply either way.

A Pull Request **changes executable behaviour** when it changes anything a program runs or parses to decide what it does: code, scripts, hooks, CI workflows, tooling, generator inputs (such as `.ia-engineering/tier-map`), or the structure of a `Registry/` file. Prose in any directory (Core, Standards, Governance, Workflows, Templates, Employees, Examples, documentation), and new or edited `Registry/` entries that keep the file's existing structure, do not. When unclear, it changes executable behaviour: QA runs.

1. Pull the feature branch.
2. Validate the implementation against the acceptance criteria defined in the Work Unit, and for each falsifiable criterion replay at least one red run the Work Unit Report pastes (`Standards/TESTING_STANDARD.md`, Falsifiability): a sample, not every test. A replay that does not fail as reported is a defect.
3. Execute the test plan for the feature. For every list or table view the Pull Request adds or changes, run the on-screen acceptance of the Test Plan (`Templates/TEST_PLAN.md`, Test Environment) with a realistic volume of data, several dozen rows at least, and at the users' real screen size. A run with a few rows does not pass it.
4. Report findings:
   - If all criteria pass: sign off.
   - If criteria fail: open a defect and return to Step 3.

**Output:** QA sign-off or defect report.

**Handoff to:** Step 8 (if signed off) or Step 3 (if defect found).

---

## Step 8 — Merge

**Actor:** Engineering Manager or Technical Lead — or the Main Agent itself, under the Director's standing exception and only on its conditions, which add to items 1–3 (`Core/MAIN_AGENT_CONDUCT.md`, Git Execution via Named Employee)

1. Confirm PR is approved by Code Reviewer.
2. When the Pull Request changes executable behaviour (Step 7), confirm the QA sign-off is documented. A Pull Request that does not change executable behaviour needs none.
3. Whatever the Pull Request changes, confirm every other approval a rule requires: the Prompt Engineer's approval where a rule requires one, and the Director's content approval for any `Core/*.md` change (`Governance/CONTRIBUTING.md` §4), given directly by the Director as `Core/MAIN_AGENT_CONDUCT.md` (Git Execution via Named Employee) defines.
4. Merge the Pull Request into `develop`.
5. Before anything is removed or deleted, confirm that `develop` has every commit of the feature branch, both the local branch and its copy on the remote. After `git fetch origin`, `git merge-base --is-ancestor <branch> origin/develop` must exit 0, and so must `git merge-base --is-ancestor origin/<branch> origin/develop` for a branch that was pushed. When either does not, stop and report it to the Director: that is work that never reached `develop`, and the branch is deleted neither locally nor on the remote. Then, if a linked worktree has the feature branch checked out, such as the worktree a runtime made for the Engineer, remove that worktree first, with `git worktree remove <path>` and never with `--force`. Git refuses to delete a branch that a worktree has checked out. `git worktree remove` deletes the worktree's ignored files, such as a `.env`, without refusing: list them first with `git -C <path> status --short --ignored`, and move out anything still needed. When git refuses to remove the worktree, because it holds uncommitted changes or untracked files, holds an initialised submodule, or is locked, stop and report it to the Director: what it holds is work, and the decision about it is the Director's.
6. Delete the feature branch after item 5, never before it: locally with `git branch -d <branch>`, and on the remote with `git push origin --delete <branch>`. Whoever ran item 5 runs this item, right after it: Step 8's actor, the Employee the Main Agent dispatched item 5 to, or the Director in a terminal (`Adapters/ai-runtimes/claude-code/DAILY_USE.md`, Step 7, Who). `git branch -d` does not show that `develop` has the branch, which is why item 5 checks first. It refuses a branch that is not fully merged into its upstream, or into `HEAD` when the branch has no upstream, and after `git push -u` the upstream is the branch's own copy on the remote. The merge of item 4 takes no delete option, such as `gh pr merge --delete-branch`. The host's automatic deletion of merged branches stays off (`Adapters/scripts/setup-branch-protection.sh`), because it also deletes a release branch when the release merges. This item never deletes `main`, `develop` or a `release/*` branch: the Release Workflow merges a release branch and keeps it (Steps 6 and 10). When the runtime refuses the remote deletion, as Claude Code's auto mode did (issue #577, finding C5), the branch is not deleted another way. The Employee reports the refusal with its command, and if the Director decides the branch goes, a human runs that command by hand (`Adapters/ai-runtimes/claude-code/DAILY_USE.md`, Where a Human Runs a Refused Command).

A required check that GitHub cut or that never completed (cancelled, runner shutdown, or timeout with no test failure in the log) is re-run before item 4, with `gh run rerun <run-id> --failed` (issue #604). Such a check is never merged through and never counted as a pass: only a completed green run is one. A re-run that fails on a real test failure is a real failure, handled as any failed check.

When the Main Agent executes this merge, an approval given before a merge of `develop` into the branch counts only as condition 1 of `Core/MAIN_AGENT_CONDUCT.md` (Git Execution via Named Employee) allows. Its standing exception there names the merge and the deletion of the merged branch, not the removal of a worktree, so after a merge it executed, the Main Agent dispatches item 5 to the Engineering Manager or Technical Lead, or the Director runs it (issue #490). That Employee works in the main checkout, not in an isolated worktree of its own, and the Main Agent runs no git command there until it reports (`Core/MAIN_AGENT_CONDUCT.md`, Workspace Isolation, Wait). `Adapters/ai-runtimes/claude-code/DAILY_USE.md` (Step 7) gives the commands and git's refusals for a Claude Code project.

**Output:** Feature merged into `develop`.

**Handoff to:** Release Workflow when the sprint or release cycle concludes.

---

# Stacked Pull Requests

A stack is a Pull Request B whose branch was cut from the branch of an open Pull Request A. Avoid it when the work can be cut into Work Units that each start from `develop`; use it only when B needs A's commits (issue #574, F37). Two Pull Requests of a stack that change the same lines conflict by construction, and the procedure below keeps that cost bounded.

1. **Base.** Open A against `develop`. Open B against A's branch and name A in B's description. Do not open B against `develop` while A is open: its diff would then carry A's commits.
2. **Checks.** The framework's workflows run on Pull Requests whose base is `main`, `develop` or `release/**`. B, whose base is A's branch, gets no check until it is retargeted (`Governance/TROUBLESHOOTING.md`, entry S). Its author runs the checks locally in the meantime, and nothing is asked of the Director for B before they have run on it.
3. **Order.** A merges first (Step 8). B is then retargeted to `develop`: GitHub does it when A's branch is deleted after the merge, and `gh pr edit <B> --base develop` does it when it did not. Check the base on the Pull Request page before anything else.
4. **Update.** Merge `develop` into B's branch and push; never rebase a branch that was pushed. Resolve the conflicts the merge shows, those of `Registry/work-units.yml` and `changelog.d/` first. The push starts B's checks.
5. **Approvals.** The merge in item 4 is a push: it cancels `control-change/approved` on B, and an approval given before it counts only as `Core/MAIN_AGENT_CONDUCT.md` (Git Execution via Named Employee) allows. B goes to review, and to the Director's label, after its checks are green, once (Step 5 item 8).
6. **Next.** Repeat items 3 to 5 for each further Pull Request of the stack, one at a time. A stack of n Pull Requests costs n - 1 updates and n label requests, one per Pull Request.

---

# Economy Rules

A Work Unit costs tokens at every dispatch. These five rules keep that cost proportionate to the change. They add no step and drop no gate: the participants and approvals above stay as they are (Director decision, 23 December 2026, issue #578 findings E2, E3 and E7).

1. **Model by task.** The Main Agent sets the model from the tier the task needs (`Core/CAPABILITY_TIERS.md`, Tier Override), mapped by the project's own tier map (`Adapters/ai-runtimes/README.md`). The author and the first review of a change to a hook, a check or a security control run at Strategic Judgment. A delta re-review, a document review and QA run at Standard Execution. A mechanical step, such as commit or merge plumbing, runs at Lightweight Execution.
2. **Review size follows the change.** A Pull Request that does not change executable behaviour (Step 7) gets one review at Standard Execution and no QA, except on the Express Path, where that section's tier applies. QA runs only when executable behaviour changes. `Core/AGENT_CHAINS.md` and Step 7 already say so; this rule adds nothing to them.
3. **A correction round reuses its reviewer.** The Main Agent resumes the reviewer who asked for the correction and gives it only the delta, rather than starting a fresh reviewer that reads everything again. Exception: when that reviewer's context is already large, about 150,000 tokens (the condensation threshold of `Adapters/ai-runtimes/claude-code/hooks/README.md`), a fresh reviewer with a short brief of the delta costs less.
4. **No Employee waits more than five minutes on its own context.** For CI, a test suite or a review, it hands back with what it is waiting for, and the Main Agent resumes it when the result is there. A context that waits longer expires from the prompt cache and is written again at about 25 times the price of reading it (a factor measured on one model, #578 E7, not stated for every model). While it waits it sends one line, never its report again, and the Main Agent reads an Employee's last message and the real state of its branch before it sends that Employee a duplicate or starts a second one for the same Work Unit (`Templates/EMPLOYEE_BRIEF.md`, Your Report; issue #575, findings F41 and C39).
5. **The plan states its estimated cost.** Every plan presented to the Director before a Work Unit is launched gives that Work Unit's estimated token cost (Director decision, 23 December 2026, "cost announced first"). The estimate is built from what drives cost: the number of Employees dispatched (author, reviewers, QA), the tier each runs at, and the rounds expected. The measured reference is the range of #578 finding E2: about 0.3 M tokens for one review and one round, up to about 1.8 M for two reviewers and three rounds. The estimate is an order of magnitude, not a quote. When the measured cost of the finished Work Unit is known, its Work Unit Report may compare it with the estimate; this is optional and needs no new mechanism or script.

---

# Trivial / Mechanical Changes (Express Path)

For a typo, a one-line fix, or a doc tweak, this workflow does not change. Every participant and every gate above still applies: Business Analyst (Prerequisites), Architect impact review (Prerequisites), Code Reviewer (Step 6), QA Validation (Step 7) when the Pull Request changes executable behaviour as Step 7 defines it, and the Director delivery gate at the end of the Feature Chain (`Core/AGENT_CHAINS.md`). A doc tweak changes none, so it needs no QA Validation — that is Step 7's own condition, not a relaxation made here. No participant is dropped, no gate is skipped, and no step here is made conditional by this section.

What changes is execution capability, not workflow shape. A Work Unit that is genuinely mechanical — bounded, unambiguous, with no tradeoff to weigh — is dispatched at the **Lightweight Execution** tier (`Core/CAPABILITY_TIERS.md`, Tier Override) for its entire path through this workflow, rather than the Standard Execution tier most Work Units default to. Each step becomes a fast confirmation instead of a full pass: the Architect's impact review is a quick triviality check rather than a design review; Code Review is a quick correctness pass; QA Validation (Step 7), where it runs, is a quick pass/fail of the change against its acceptance criteria rather than a full test-plan execution. The genuinely conditional steps already in this workflow — Compliance Engineer and Security Engineer (Actors, above) and the ADR (Prerequisites, above) — are untouched by this section and still trigger only against their own existing criteria.

Code Review and QA Validation are not on `Core/CAPABILITY_TIERS.md`'s sign-off/gate floor (a Director delivery gate, a release approval, a merge approval to main), so the Director's 23 Sep decision runs them at Lightweight here — except that guardrail 1 still applies in full: a change in a Sensitive change zone or carrying a Medium-or-higher RISK runs Code Review and QA, where it runs, at Standard Execution.

It is still a Work Unit in the full sense: the Commit Standard, Work Unit registration (`Registry/work-units.yml`, Step 4), and every required CI check still apply, and Exit Criteria below still governs completion. **Less load, not fewer controls: this is lighter execution of every step, not fewer steps.**

`Governance/CONTRIBUTING.md` §1 (Change Tiers) is where this same mechanical/non-mechanical distinction is framed for changes to the framework repository itself, rather than to a project built on it.

---

# Exit Criteria

This workflow is complete when:

- The Pull Request is merged into `develop`.
- All acceptance criteria are verified by the QA Engineer, when the Pull Request changes executable behaviour (Step 7).
- The feature branch is deleted, locally and on the remote, once `develop` was confirmed to have every commit of it and any worktree that had it checked out was removed.
- The Work Unit is marked as complete.

---

# Escalation

| Situation | Escalate to |
|---|---|
| Architectural impact discovered during implementation | Software Architect |
| Work Unit scope is unclear or contradicts acceptance criteria | Engineering Manager → Product Manager |
| Code review cannot reach agreement after two cycles | Engineering Manager |
| QA finds a critical defect that requires rework | Engineering Manager + Director notified |
| Work Unit involves PII, payment data, health data, or a named regulatory framework (GDPR, HIPAA, PCI-DSS, SOC 2, ISO 27001) | Compliance Engineer |
| Work Unit involves authentication or authorisation, secrets or credentials, a trust boundary, cryptography, or user input reaching a query, path or command | Security Engineer |


Both of those trigger a **consultation during implementation**, not a second review. `Workflows/CODE_REVIEW.md` already escalates a security finding to the Security Engineer and a compliance-relevant one to the Compliance Engineer, and that stays true — but a review can only find what the design already committed to. An authentication scheme, where a secret lives, or which side of a trust boundary a component sits on are decided while the Work Unit is being built; by review time the cost of changing them is the cost of rebuilding it. The same reasoning put Compliance Engineer here rather than leaving it to review, and it applies to security without modification.

The two entries are deliberately parallel. `Workflows/CODE_REVIEW.md` treats the two Employees identically, and an asymmetry here would read as a claim that security matters later than compliance does, which nothing in the Standards supports — `Standards/RISK_STANDARD.md` and `Standards/DATA_PROTECTION_STANDARD.md` bind every Employee from the first commit.
---

# Related Workflows

- Code Review Workflow
- Release Workflow
- Hotfix Workflow (for defects discovered post-merge)
- Architecture Decision Workflow (when an ADR is required)

---

# Metadata

Owner: IA Engineering

Version: 0.0.19

Status: Draft

Category: Workflow — Development

Severity: Mandatory

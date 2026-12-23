---
name: create-project
description: Start a new project under IA Engineering. Runs Workflows/PROJECT_BOOTSTRAP.md end to end — Phase A discovery, Project Charter, stack decision ADR, Adapter installation, and the first Work Unit. Use when the user asks to create, bootstrap, scaffold or start a new project, repository, application, service or site.
---

# Create a project under IA Engineering

**This skill points at a workflow. It does not contain one.**

`Workflows/PROJECT_BOOTSTRAP.md` is the authority for every step, question and gate below. Read it and follow it. Nothing here paraphrases it, because a paraphrase is a second copy that goes stale — and this repository has already watched an Example drift from the Workflow it demonstrated within hours of that Workflow changing.

If anything in this file appears to contradict the Workflow, the Workflow is right and this file is a defect.

---

## 1. Locate the framework

It is normally a submodule at `ia-engineering/`. Confirm before starting:

```
ls ia-engineering/Workflows/PROJECT_BOOTSTRAP.md
```

If it is somewhere else, use that path throughout. If it is nowhere, the project has not imported IA Engineering yet, and that — not bootstrapping — is the first thing to fix.

## 2. Read the Workflow, then follow it

Read `Workflows/PROJECT_BOOTSTRAP.md` in full before asking the user anything. It defines the phases, the Actors for each, the Coverage Checklist, and the Exit Criteria.

Two points it makes that are easy to skip under time pressure, repeated here only because skipping them is what goes wrong:

- **Phase A question 12 — what constitutes PROOF** for this project's domain. Its answer is what decides whether the project needs a Domain Employee (`Templates/DOMAIN_EMPLOYEE.md`). A project that never answers it discovers the gap much later, when an Employee produces domain output nobody can verify.
- **The confidential-data question is asked at inception**, not after the first file exists. `Standards/DATA_PROTECTION_STANDARD.md` is structural: the local data directory and the ignore rules have to exist before there is anything to protect.

Four more points, each stated in full in the Workflow and listed here so the first minute of the session goes right:

- **Open with what already exists.** The first thing you ask is whether a specification, mock-ups, a brief or any other document already exists, not question 1. Read what the Director gives you, then ask only what it does not settle, in one numbered batch (Step 1, Before the questions).
- **A short project gets a short framing.** When the Director says the project is small or due in days, or asks for fewer questions, do not run the rounds one by one: propose a default answer to each question in one block and let the Director correct it. A default is a proposal: nothing is recorded as decided until the Director has replied, and questions 3, 6, 7, 10 and 12 (scope, compliance, data sensitivity, decision authority, proof) are always asked, never defaulted (Step 1, Short framing).
- **One order.** Install first (`/ia-init`, or the manual route of the README, which asks the stack), then `/create-project`: Phase A, then Phase B, which confirms the declared stack in the Stack Decision ADR. Say this order at the start, so the Director knows where the session stands (Step 2, Order with the installation).
- **Propose the roles the workflows require.** Besides what the scope calls for, propose by default the Release Manager and the Engineering Manager: `Workflows/RELEASE.md` needs both, and a project that left them out finds out on the eve of its first release. Say also that an agent is installed for every Employee, but only the roster written in `CLAUDE.md` is active on the project: an agent absent from that list is installed and not yet proposed, not missing (Step 7, Active roster).

## 3. Run the mechanical half

Three commands, from the project root:

```
./ia-engineering/Adapters/scripts/setup-project-bootstrap.sh <stack>
./ia-engineering/Adapters/ai-runtimes/generate-agents.sh
./ia-engineering/Adapters/ai-runtimes/claude-code/install-hooks.sh
```

`<stack>` is one of `node`, `web`, `python`, `go`, `jvm`, `dotnet`, `php`, `generic`. **`web` is a static front end** — a site or single-page application that builds to files served by a web server — and it is a different stack from `node`, which ships a running process. Neither can be inferred from `package.json`, which is why the bootstrap records the choice.

`setup-project-bootstrap.sh` prints the Coverage Checklist items it cannot complete itself. **Read that list.** Each one needs a decision, a Director, or an authenticated API call, and the Exit Criteria requires every one of them.

## 4. Do not skip the project's own contract

The installation writes a minimal `CLAUDE.md` from the block of `Templates/PROJECT_CLAUDE.md`, ending with a To Complete section; the contract Work Unit completes it. It is the first thing every future session reads, so a project without one starts every session with no context and no rules.

## 5. Stop at the gates

`Workflows/PROJECT_BOOTSTRAP.md` names its Director gates. They are decisions, not confirmations — do not pass one by summarising it and continuing.

---

## Why this file lives where it does

Slash commands are a Claude Code feature. `Core/AI_MANIFEST.md` Principle X requires the framework itself to stay AI-agnostic, so this skill lives under `Adapters/ai-runtimes/claude-code/` with the rest of the runtime-specific integration, and `install-skills.sh` places it in a project's `.claude/skills/`.

The framework content proper never mentions it. A different runtime writes its own wrapper beside this one and the Workflow is untouched — which is the whole point of the Adapter layer.

# Project Charter Template

---

# Usage

A Project Charter is the durable, reviewable record of the business and project answers gathered before any tech-stack discussion begins.

It captures Phase A of the Project Bootstrap Workflow: the business goal, users, scope, success criteria, constraints, compliance, data sensitivity, scale, lifecycle, stakeholders, assumptions & risks, and what counts as proof for a new project — before any technology is chosen.

It has twelve sections, one for each of the twelve Phase A questions of `Workflows/PROJECT_BOOTSTRAP.md`, in the same order. Section N answers question N. A section is never merged into another and never skipped: a section with no answer yet says so, and its question goes to Section 11 as an open risk.

The Project Charter does not contain technology decisions. The tech-stack decision (Phase B of the Project Bootstrap Workflow) is captured separately as an Architecture Decision Record. Do not add a stack or technical section to this document.

Complete this template with the Director before starting implementation. An implementation that begins without an approved Project Charter has skipped a mandatory step.

The frameworks named in Section 6 (GDPR, HIPAA, PCI, SOC 2, ISO 27001, etc.) are engineering-discovery prompts meant to surface what needs architectural and control attention — they are not a statement of legal completeness, and compliance-engineering interpretation of them is not a substitute for qualified legal counsel. See the Compliance Engineer's Failure Modes for the same caveat applied to that Employee's own output.

---

# Template

```markdown
## Project Charter — [PROJECT-NAME]

**Date:** [YYYY-MM-DD]
**Status:** [Draft | Approved]
**Author:** [Employee name — e.g., Product Manager, Software Architect]
**Approved by:** [Director]

---

### 1. Business Goal

[The problem this project solves, in plain language. One-sentence value proposition: what value exists after this project ships that does not exist today.]

---

### 2. Target Users / Consumers

[Who uses or consumes this system: end users, internal teams, other systems/APIs. Be specific — not "everyone."]

---

### 3. Scope & Non-Goals

**In scope for v1** (MoSCoW-prioritized):
- **Must have:** [Capability 1]
- **Should have:** [Capability 2]
- **Could have:** [Capability 3]

**Explicitly out of scope:**
- [Non-goal 1 — and why it is excluded]
- [Non-goal 2]

---

### 4. Success Criteria

[How "working" is measured. The launch definition of done.]

- [ ] [Measurable criterion 1 — e.g., "increase customer retention by 10% within two quarters after launch"]
- [ ] [Measurable criterion 2]
- [ ] [Launch definition of done]

---

### 5. Constraints

**Deadline:** [date or "none"]
**Budget:** [amount or "none"]
**Team size:** [number of engineers/employees available]
**Existing systems to integrate with:** [system 1, system 2, or "none"]

---

### 6. Compliance / Regulatory

[Applicable regulatory or legal requirements. This list is an engineering-discovery prompt, not a statement of legal completeness — it is not a substitute for qualified legal counsel:]

- **Jurisdictions of operation / data-subject residency:** [whose laws apply — not just where data physically sits, e.g. "none"]
- **GDPR:** [applies / does not apply — details]
- **HIPAA:** [applies / does not apply — details]
- **PCI:** [applies / does not apply — details]
- **Other applicable frameworks (SOC 2, ISO 27001, …):** [applies / does not apply — details]
- **Data residency:** [requirement or "none"]
- **Licensing:** [constraints on dependencies/licenses, or "none"]

---

### 7. Data Sensitivity

[What data this system will hold and how sensitive it is:]

- **PII:** [yes/no — what fields]
- **Special-category data:** [yes/no — which, e.g. health, biometric, or other GDPR Art. 9 categories]
- **Secrets:** [what secrets/credentials the system will manage]
- **Retention:** [how long data must be kept, and how it must be deleted]

---

### 8. Scale Expectations

| Dimension | At launch | At horizon ([timeframe]) |
|---|---|---|
| Users | [estimate] | [estimate] |
| Requests | [estimate] | [estimate] |
| Data volume | [estimate] | [estimate] |

---

### 9. Lifecycle

[Is this a prototype, a product, or a long-lived system?]

**Classification:** [Prototype | Product | Long-lived system]
**Maintenance expectations:** [who maintains it after launch, and for how long]

---

### 10. Stakeholders & Decision Authority

**Director:** [name — final decision authority]
**Other approvers:** [name and role — e.g., Compliance Engineer and Security Engineer for compliance sign-off on Sections 6-7]
**Escalation path:** [who to escalate to if the Director is unavailable]

---

### 11. Assumptions & Risks

[What must be true for this project to succeed, and what could cause it to fail:]

- **Key assumptions:** [what must be true for this to succeed, or "none identified"]
- **Biggest risk to delivery:** [the single largest risk, and its likely impact]
- **Other known risks:** [additional risks worth tracking, or "none"]

---

### 12. What Counts as Proof

[For each output the project produces that someone will act on — a report, a total, a classification, a recommendation — what, concretely, shows it is correct. "The pipeline ran without error" is never the answer.]

| Output | What shows it is correct | Reference it is checked against | Who confirms |
|---|---|---|---|
| [output 1] | [e.g., a reconciling total, agreement with an authoritative table, sign-off on a named sample] | [the named source of truth] | [domain expert or Employee] |

**Not answerable yet:** [yes — recorded as the first open risk in Section 11 | no]
```

---

# Field Reference

| Field | Purpose | Common mistakes |
|---|---|---|
| Business Goal | States the "why" this project exists at all | Describing a feature instead of the underlying problem |
| Target Users | Defines who the system serves | "Everyone" — too vague to design for |
| Scope & Non-Goals | Bounds v1 — what is deliberately excluded | No non-goals listed, leading to scope creep |
| Success Criteria | Defines what "done" and "working" mean | Subjective criteria that cannot be measured |
| Constraints | Real-world limits on delivery | Omitting team size or existing systems |
| Compliance / Regulatory | Legal and regulatory obligations | Assuming "not applicable" without verifying |
| Data Sensitivity | What data the system must protect | Missing PII or secrets that exist implicitly |
| Scale Expectations | Sizes the system correctly from the start | No horizon estimate — only launch-day numbers |
| Lifecycle | Sets maintenance and investment expectations | Treating every project as a permanent product |
| Stakeholders & Decision Authority | Establishes who approves what | No named Director or escalation path |
| Assumptions & Risks | Surfaces what must be true for success and the biggest threat to delivery | Skipping this because "everything is uncertain at inception" — that is precisely why it must be captured |
| What Counts as Proof | Names, for each output someone will act on, what shows it is correct. It decides whether the project needs a Domain Employee (`Templates/DOMAIN_EMPLOYEE.md`) and what that Employee reconciles against | "The pipeline ran without error"; a proof nobody has agreed to; leaving the section out because the project is "only a tool" |

---

# Relationship to Other Documents

The Project Charter is Phase A of the Project Bootstrap Workflow — the business and project questions asked before any technology is discussed.

Phase B — the tech-stack decision — is recorded separately using the ADR Template (`Templates/ADR.md`). The Project Charter does not duplicate that content.

---

# Storage Convention

The Project Charter is stored in `.ia-engineering/PROJECT_CHARTER.md`, committed.

- **One place for the framing documents.** The Project Charter, the domain glossary (`Templates/PROJECT_GLOSSARY.md`) and the Director decision log (`Templates/DIRECTOR_DECISIONS.md`) all sit in `.ia-engineering/`, beside the declared stack, the Risk Map and the roster. The framework creates no other root folder for them, so a brief, a review or a search names each file without asking where this project put it.
- **One file.** A repository holds one project, so its charter has one fixed name. A repository that holds two projects (`Workflows/PROJECT_BOOTSTRAP.md`, Project Profiles) keeps one charter per project, each named `PROJECT_CHARTER-[kebab-case-project-name].md` in the same folder.
- **A project that already keeps a charter** keeps it where it is. Its `CLAUDE.md` names that path in place of this one: a second copy here would be two copies of the same fact, which drift.

---

# Metadata

Owner: IA Engineering

Version: 0.0.10

Status: Draft

Category: Template — Product

Severity: Mandatory

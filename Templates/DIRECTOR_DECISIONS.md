# Director Decisions Template

---

# Usage

The Director gives most of a project's rules in conversation: the working language, what may be kept on a workstation, which option of a question round to take. A conversation is not versioned. A rule that lives only there reaches the work only through the Main Agent's briefs, and a review of `CLAUDE.md` rightly removes it, because nothing the reviewer can read shows that the Director said it.

The Director decision log is the project's one versioned record of those decisions. Each line quotes one decision word for word, with its date, an identifier and a status. `CLAUDE.md` and every brief cite a line's identifier, never the conversation.

## Why it exists

The first project that adopted v0.0.16 had no such form and built its own log, which passed 120 lines in two days (issue #562). Without a framework form:

- each added line reopened a review of the whole document: six review passes on the same file in one morning;
- a brief filed one of the Director's sentences among a third party's answers;
- rules the Director had given in conversation were removed from `CLAUDE.md` for lack of a versioned source;
- each round of questions restarted its own numbering, so an answer by letter did not name the same option twice.

## Where it lives

`.ia-engineering/DIRECTOR_DECISIONS.md`, committed.

- **Committed, because it is a source.** A rule in `CLAUDE.md` needs a source that a review can read and that history dates. `.ia-engineering/SESSION_STATE.md` is never committed (`Templates/SESSION_STATE.md`), so a decision recorded only there is no source for a committed file.
- **Beside what is true of the project.** `.ia-engineering/` already holds the declared stack, the Risk Map, the roster and the domain glossary, all committed (`Templates/PROJECT_GLOSSARY.md`, Where it lives). One fixed path lets a brief or a review name the file without asking where this project put it.
- **Created with the first decision it records**, never empty.
- **A project that already keeps a log of the Director's decisions** names it in `CLAUDE.md` instead, as a project with its own domain glossary does (`Workflows/ONBOARDING.md`, Step 2). Briefs and reviews then cite that log's identifiers.

## The log and the state file

What concerns the Director is split between two files:

| File | Holds | Committed? |
|---|---|---|
| `.ia-engineering/SESSION_STATE.md` | What still waits on the Director (Blocked On), and a relaxation the Director keeps for now (Governance Deviations in Force) | Never |
| `.ia-engineering/DIRECTOR_DECISIONS.md` | What the Director has decided, one line per decision | Yes |

When the Director answers a question that Blocked On holds, the answer becomes the log's next line and the Blocked On entry is deleted. The state file's Journal line for that day names the line's identifier. The log never points to the state file: a committed file cannot cite a file the repository does not hold.

## What never goes in it

The log is committed, so `Standards/DATA_PROTECTION_STANDARD.md` decides what it may hold.

- **No secret and no real data:** no credential or token, no client document, no real person's personal data.
- **No current weakness.** A decision that keeps a rule relaxed is a deviation in force. It goes to the state file's Governance Deviations in Force with its restoration condition (Operational State Is Also Sensitive), not here.
- **No detail of a machine:** no account name, home path or host name. A rule about workstations is quoted in the terms that hold on every one.
- **No open question.** It stays in Blocked On, or in `CLAUDE.md`'s Open Questions when it is of substance.
- **No one else's words.** A line quotes the Director only. An answer from a domain expert or a client goes where it settles something, such as a domain glossary entry or an ADR.

Where the Director's words hold one of these, the line quotes the rest and writes `[withheld: <reason>]` in place of the part left out. A decision that is wholly one of these has no line.

## Who writes it

The Work Unit that first applies a decision adds its line, in the same commit as the change that applies it. Its brief carries the Director's words once, word for word, as the line to add; every later brief cites the identifier. A decision that no Work Unit applies yet gets a log-only Work Unit, dispatched to the Technical Writer. The Main Agent never writes or commits the file itself (`Core/MAIN_AGENT_CONDUCT.md`, Dispatch Discipline).

## How a change to it is reviewed

The reviewer reads what the change adds, never the whole file again:

- **Each added line:** the next identifier, an absolute date, the words exactly as the Pull Request description quotes them from the brief, the status `in force`, and a place in Where said.
- **Each changed line:** only its Status and Replaced by cells, and only to name a line the same change adds.

Any other change to an existing line is sent back: a line is replaced, never rewritten (`Workflows/CODE_REVIEW.md`, Step 6).

---

# Template

Copy only the contents of the fenced block below into `.ia-engineering/DIRECTOR_DECISIONS.md`, then replace its example row with the first decision, `D-001`. The rules at the top of the block are part of the file: they are what a reader of the project sees.

```markdown
# [Project Name] — Director Decisions

The Director's decisions on this project, one line each, quoted word for word.
Template and reasons: `ia-engineering/Templates/DIRECTOR_DECISIONS.md`.

1. A rule the Director gives is a line here first. `CLAUDE.md` states it where
   it applies and cites the line's identifier, for example (D-004).
2. A brief cites the identifier, never the conversation.
3. A line is never rewritten or deleted. A decision that changes is a new
   line; in the same commit, the old line's Status becomes `replaced` or
   `withdrawn` and its Replaced by names the new line. Nothing else of an
   existing line changes.
4. A review covers the lines a change adds and the Status and Replaced by
   cells it changes, never the whole file.
5. An identifier is `D-` and three digits, the next after the last line. It
   never restarts and is never reused.
6. Never here: a secret, real data, a current weakness or a deviation in
   force, a machine's names or paths, an open question, another person's
   words. A part of the Director's words left out for one of these reasons
   reads `[withheld: <reason>]`. A `|` in the words is written `\|`, or it
   splits the row.

| ID | Date | The Director's words | Status | Replaced by | Where said |
|---|---|---|---|---|---|
| D-001 | [6 October 2026] | "[the words as said, in the language said]" | in force | — | [session of 6 October 2026, round 2, question B] |
```

## An invented example

Three lines of an invented project, to show a replacement. The second decision changed the first, so the first line's Status and Replaced by changed in the commit that added the third line, and nothing else of it did.

```markdown
| ID | Date | The Director's words | Status | Replaced by | Where said |
|---|---|---|---|---|---|
| D-001 | 2 March 2026 | "Documents in English, our conversations in French." | replaced | D-003 | session of 2 March 2026, round 1, question A |
| D-002 | 2 March 2026 | "No production export on a laptop, ever." | in force | — | session of 2 March 2026, round 1, question C |
| D-003 | 9 March 2026 | "From now on, conversations in English too." | in force | — | Pull Request #14, comment of 9 March 2026 |
```

`CLAUDE.md` then reads, under `# Standards in Force`: "Documents and conversations are in English (D-003)."

---

# Field Reference

| Field | Purpose | Common mistakes |
|---|---|---|
| ID | Names one decision for good, across every round of questions | Restarting at each round; reusing the identifier of a replaced line; naming a decision by "round 2, B" instead |
| Date | When the Director decided | A relative date ("yesterday"); the date the line was written instead of the date the decision was given |
| The Director's words | The decision itself, as said | A paraphrase; a translation; a third party's answer filed as the Director's; a `\|` left unescaped, which splits the row |
| Status | `in force`, `replaced` or `withdrawn` | A line deleted instead of marked; a status changed with no new line that explains it |
| Replaced by | The line that replaced or withdrew this one, or `—` | Left at `—` on a line marked `replaced` or `withdrawn` |
| Where said | Lets a reviewer find the source. Round numbers run continuously across the whole project: the next round is one more than the highest round already cited in this column or in the state file's Journal, whatever Work Unit asks it, so "round 14, question 2" names one question for good | A round numbered from 1 again in each Work Unit; "In conversation", with no date; a path on a workstation |

---

# When to Use This Template

When the Director first gives a decision on a project: an answer to a question round, a rule for the contract, a choice between options. `Workflows/ONBOARDING.md` creates the log in Step 1 item 2 for the contract's rules, and Step 2 adds each later answer. A decision recorded only in a conversation, a brief or the state file is not a source a review or a later session can rely on.

---

# Relationship to Other Documents

| Document | Relationship |
|---|---|
| `Templates/PROJECT_CLAUDE.md` | The contract states each rule where it applies and cites its line here |
| `Templates/SESSION_STATE.md` | Holds what still waits on the Director and the deviations in force; never cited by the log |
| `Templates/EMPLOYEE_BRIEF.md` | A brief cites the lines a Work Unit applies, by identifier |
| `Workflows/ONBOARDING.md` | Step 1 item 2 creates the log; Step 2 adds each answer |
| `Workflows/CODE_REVIEW.md` | Step 6 reviews a change to the log on what it adds |
| `Standards/DATA_PROTECTION_STANDARD.md` | Decides what a committed file may hold, and so what never goes here |
| `Templates/PROJECT_GLOSSARY.md` | The other committed record of what the Director settles: the meaning of domain words |

---

# Metadata

Owner: IA Engineering

Version: 0.0.17

Status: Draft

Category: Template — Onboarding

Severity: Mandatory

#!/usr/bin/env bash
# IA Engineering — setup-project-bootstrap.sh
#
# Scaffolds a project, new or adopting the framework, so that running this
# script, plus setup-branch-protection.sh, actually satisfies
# Workflows/PROJECT_BOOTSTRAP.md's Coverage Checklist — rather than leaving
# items on it that no script performs.
#
# Run from the root of the target project.
#
# Usage:
#   ./setup-project-bootstrap.sh <stack> [--dry-run] [--force]
#   ./setup-project-bootstrap.sh [<stack>] --check [--quiet]
#     where <stack> is one of: node | web | python | go | jvm | dotnet | php | generic
#
#     `web` is a static front end (React, Vue, Svelte, Astro, a site
#     generator): it builds with Node and ships files behind a web
#     server, with no Node in the runtime image. It is the one stack that
#     cannot be inferred, because a site and a server both have
#     package.json — which is why the chosen stack is recorded.
#
# What it installs:
#   everything install.sh installs (hooks, CI, templates, line endings)
#   Adapters/github-actions/ci-build-test.yml -> .github/workflows/
#   Adapters/github-actions/ghcr-publish.yml  -> .github/workflows/
#   Adapters/dockerfiles/<stack>.Dockerfile   -> ./Dockerfile
#   .ia-engineering/stack, .ia-engineering/risk-map.yml  (starters)
#   Registry/work-units.yml                   (starter, empty: the project's own
#                                              Work Unit registry, read by the
#                                              required Work Unit Exists check)
#   CLAUDE.md                                 (minimal contract, from the block of
#                                              Templates/PROJECT_CLAUDE.md; the
#                                              contract Work Unit completes it)
#   .ia-engineering/SESSION_STATE.md          (create-session-state.sh; gitignored)
#
# CLAUDE.md and SESSION_STATE.md are NEVER overwritten, --force included: an
# existing one is left byte for byte, and one line says so. No CLAUDE.md is
# written beside a .claude/CLAUDE.md, or where an AGENTS.md would stop being
# read, whatever the case of either name. Neither is in --check: session start
# reports a missing one.
#
# Run from a framework that is not inside the project, it exits 1, --dry-run
# included: CLAUDE.md names the framework by its path from the project root,
# so it is not written, and the run says why.
#
# Still not installed here, deliberately: branch protection. It mutates shared
# repository settings through the GitHub API and needs an authenticated `gh`;
# run Adapters/scripts/setup-branch-protection.sh once per repository.
#
# --check (WU-IAENG-353) writes nothing. It runs `install.sh --check` (its
# records, its closing `#` line and its exit code, documented in install.sh's
# header), then adds one record per file this script owns:
#
#   project-file TAB present|absent TAB <path> TAB <detail>
#
# Those files are the project's own once written (an existing one is left
# untouched without --force), so presence is this script's whole decision and
# the whole check: `absent` is drift (re-run this script without --force),
# `present` is not compared with anything. A second `#` line counts them.
# The stack is optional under --check, since no project-owned file is
# compared with a stack template. --quiet prints nothing when nothing needs
# acting on. Exit: 0 nothing to act on, 3 drift, 1 a fault (the worse of the
# two halves wins: 1 over 3 over 0), 2 usage. It is a building block for the
# drift checks that run on their own in a session, not a flag to type.
#
# --help prints the header down to this line. What follows is history, which
# a newcomer read for about 45 lines before Usage (issue #367).
#
# WHAT CHANGED IN WU-IAENG-142, and why it mattered:
#
# This script previously installed only the two CI workflows and a Dockerfile,
# and carried a TODO deferring its issue-template step to a follow-up Work Unit
# pending files that were being written concurrently. Those files shipped in
# v0.0.10 and the TODO was never removed, so the script stayed permanently one
# step short of the workflow that points at it. PROJECT_BOOTSTRAP.md Step 6
# requires issue templates and its Coverage Checklist lists them, but the
# script named as the mechanism silently skipped them. A project bootstrapped
# by following the workflow exactly ended up without them, with nothing
# reporting the omission.
#
# It also left Step 4's pr-validation.yml and PR template to be copied by hand,
# so the checklist could only ever be completed with manual steps the workflow
# did not spell out.
#
# The host-agnostic half is now delegated to install.sh rather than duplicated:
# git hooks, pr-validation.yml, framework-validation.yml, the PR template, the
# issue templates, and the .gitattributes LF rules. This script owns only what
# genuinely depends on the stack chosen in PROJECT_BOOTSTRAP.md Phase B, which
# is the one thing install.sh cannot know.
#
# Why `set -e` (Standards/CODE_QUALITY_STANDARD.md, The Check Convention,
# Shell Scripts rule 2): exit 0 is this script's claim that the project is
# scaffolded as it reports, or, under --check, that nothing needs acting on.
# What decides an outcome is tested explicitly: install.sh's exit is
# captured, never discarded, and each project-owned file's presence is a
# condition. A command left untested does the work: it writes into the
# project (a mkdir, a cp, a file written), makes a temporary file, or prints
# a report line, and fails only when the project cannot be scaffolded or
# reported as this script says. set -e then stops it
# there, non-zero, with that command's own error: a run that did not finish
# never exits 0, and stopping before the next step keeps it from reporting
# files it did not write.

set -euo pipefail

VALID_STACKS="node web python go jvm dotnet php generic"

STACK=""
PASSTHROUGH=()
CHECK=0
QUIET=0

for arg in "$@"; do
  case "$arg" in
    --dry-run|--force) PASSTHROUGH+=("$arg") ;;
    --check) CHECK=1 ;;
    --quiet) QUIET=1 ;;
    --help|-h)
      # The header down to the line that says where the history begins.
      sed -n '2,$p' "$0" | awk '/^# --help prints the header down to this line/ || !/^#/ {exit} {print}'
      exit 0
      ;;
    -*)
      echo "Unknown option: $arg (try --help)" >&2
      exit 2
      ;;
    *)
      if [ -n "$STACK" ]; then
        echo "Error: more than one stack given ('$STACK' and '$arg')." >&2
        exit 2
      fi
      STACK="$arg"
      ;;
  esac
done

if [ "$CHECK" -eq 1 ] && [ "${#PASSTHROUGH[@]}" -gt 0 ]; then
  echo "Error: --check reports and writes nothing; it cannot be combined with --dry-run or --force." >&2
  exit 2
fi
if [ "$QUIET" -eq 1 ] && [ "$CHECK" -eq 0 ]; then
  echo "Error: --quiet only applies to --check." >&2
  exit 2
fi

if [ -z "$STACK" ] && [ "$CHECK" -eq 0 ]; then
  echo "Usage: $0 <stack> [--dry-run] [--force]   (stack: $VALID_STACKS)" >&2
  exit 1
fi

# Validate the requested stack against the known set. An empty stack reaches
# here only under --check (refused above otherwise), which needs none.
# A stack is one word of VALID_STACKS, compared whole, as setup-project.sh
# compares it: a search for " $STACK " in the list took "node web", two
# adjacent words, and wrote it into .ia-engineering/stack before failing on
# a Dockerfile of that name (#557).
if [ -n "$STACK" ]; then
  read -r -a STACK_WORDS <<< "$VALID_STACKS"
  KNOWN=""
  for word in "${STACK_WORDS[@]}"; do
    if [ "$STACK" = "$word" ]; then KNOWN=yes; fi
  done
  if [ -z "$KNOWN" ]; then
    echo "Error: unknown stack '$STACK'. Expected one of: $VALID_STACKS" >&2
    echo "  Workflows/PROJECT_BOOTSTRAP.md's Escalation table covers this case:" >&2
    echo "  a stack outside the list above uses the Generic fallback" >&2
    echo "  template as a starting point, with any gaps documented." >&2
    exit 1
  fi
fi

# Resolve the Adapters directory relative to this script, so the script works
# regardless of the caller's current directory.
#
# `cd ... && pwd` here — without `-P` — resolves through `.`/`..` but NOT
# through a symlink: bash's own logical `$PWD` keeps a symlinked path
# component (e.g. a project's `ia-engineering -> ../elsewhere/ia-engineering`
# checkout) intact as the name it was invoked through, rather than rewriting
# it to the link's physical target. SCRIPT_DIR relies on that: it is used
# below to print a path the reader can act on, and a project sees its own
# framework checkout by the link name, not by wherever that link happens to
# point on this machine.
SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ADAPTERS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

# Computes a relative path from directory $1 to path $2 by comparing path
# segments as strings — no realpath, and no symlink resolution. GNU
# `realpath --relative-to` CANONICALIZES both sides first, so a caller
# reached through a symlinked directory gets back a path through the link's
# physical target instead of the link name (e.g. `../actual-target/...`
# instead of `./ia-engineering/...`); `realpath` is also not present on every
# platform this script targets (Git Bash, Linux, macOS — the earlier
# `--relative-to` call fell back to an absolute path when it failed). Both
# inputs must already be absolute (SCRIPT_DIR and the caller's `pwd` both are,
# from plain non -P `cd`/`pwd`).
relpath() {
  local from="$1" to="$2" i=0 up="" rest="" j
  local -a from_parts to_parts
  IFS='/' read -r -a from_parts <<<"$from"
  IFS='/' read -r -a to_parts <<<"$to"
  while [ "$i" -lt "${#from_parts[@]}" ] && [ "$i" -lt "${#to_parts[@]}" ] \
        && [ "${from_parts[$i]}" = "${to_parts[$i]}" ]; do
    i=$((i + 1))
  done
  j="$i"
  while [ "$j" -lt "${#from_parts[@]}" ]; do
    up="../$up"
    j=$((j + 1))
  done
  j="$i"
  while [ "$j" -lt "${#to_parts[@]}" ]; do
    rest="$rest${to_parts[$j]}/"
    j=$((j + 1))
  done
  rest="${rest%/}"
  if [ -z "$up$rest" ]; then
    printf '.'
  else
    printf '%s%s' "$up" "$rest"
  fi
}

DRY_RUN=0
for arg in "${PASSTHROUGH[@]+"${PASSTHROUGH[@]}"}"; do
  [ "$arg" = "--dry-run" ] && DRY_RUN=1
done

# The files this script owns, named once: the write steps below and --check
# both read these names, so the check cannot drift from what is written.
CI_BUILD_TEST_FILE=".github/workflows/ci-build-test.yml"
GHCR_PUBLISH_FILE=".github/workflows/ghcr-publish.yml"
STACK_FILE=".ia-engineering/stack"
RISK_MAP_FILE=".ia-engineering/risk-map.yml"
WU_REGISTRY_FILE="Registry/work-units.yml"
DOCKERFILE_FILE="Dockerfile"
PROJECT_OWNED_FILES="$CI_BUILD_TEST_FILE $GHCR_PUBLISH_FILE $STACK_FILE $RISK_MAP_FILE $WU_REGISTRY_FILE $DOCKERFILE_FILE"

# --- --check: report, write nothing (WU-IAENG-353) --------------------------
# The decision for each project-owned file is presence alone (each write step
# below leaves an existing file untouched without --force), so presence is
# what is reported. The host-agnostic half is install.sh's own --check: the
# same records, the same exit codes, nothing re-implemented here.
if [ "$CHECK" -eq 1 ]; then
  INSTALL_ARGS=(--check)
  [ "$QUIET" -eq 1 ] && INSTALL_ARGS+=(--quiet)
  INSTALL_RC=0
  "$SCRIPT_DIR/install.sh" "${INSTALL_ARGS[@]}" || INSTALL_RC=$?

  # Built in the shell, without a subshell per file: this runs inside session
  # hooks with a time budget, and every fork is slow on Git for Windows.
  OWN_PRESENT=""
  OWN_ABSENT_ROWS=""
  OWN_ABSENT=0
  OWN_TOTAL=0
  for f in $PROJECT_OWNED_FILES; do
    OWN_TOTAL=$((OWN_TOTAL + 1))
    if [ -f "$f" ]; then
      OWN_PRESENT="${OWN_PRESENT}project-file"$'\t'"present"$'\t'"$f"$'\t'"project-owned once written; presence only"$'\n'
    else
      OWN_ABSENT=$((OWN_ABSENT + 1))
      OWN_ABSENT_ROWS="${OWN_ABSENT_ROWS}project-file"$'\t'"absent"$'\t'"$f"$'\t'"written by setup-project-bootstrap.sh; re-run it without --force"$'\n'
    fi
  done
  if [ "$QUIET" -eq 0 ] || [ "$OWN_ABSENT" -gt 0 ]; then
    if [ "$QUIET" -eq 1 ]; then
      printf '%s' "$OWN_ABSENT_ROWS"
    else
      printf '%s%s' "$OWN_PRESENT" "$OWN_ABSENT_ROWS"
    fi
    LINE="# setup-project-bootstrap.sh --check: $OWN_ABSENT to act on. $OWN_TOTAL project-owned file(s): $((OWN_TOTAL - OWN_ABSENT)) present, $OWN_ABSENT absent."
    if [ "$OWN_ABSENT" -gt 0 ]; then
      LINE="$LINE absent: re-run $(relpath "$(pwd)" "$SCRIPT_DIR")/setup-project-bootstrap.sh <stack> without --force; it writes what is absent and overwrites nothing."
    fi
    printf '%s\n' "$LINE"
  fi

  # The worse half wins: a fault (1) over drift (3) over nothing to act on (0).
  if [ "$INSTALL_RC" -ne 0 ] && [ "$INSTALL_RC" -ne 3 ]; then
    exit "$INSTALL_RC"
  fi
  if [ "$INSTALL_RC" -eq 3 ] || [ "$OWN_ABSENT" -gt 0 ]; then
    exit 3
  fi
  exit 0
fi

echo "IA Engineering — project bootstrap (stack: $STACK)"
echo

# 1. Everything host-agnostic, via the single installer.
#
# The exit status is CAPTURED, not discarded. It previously ended in
# `|| true`, which threw away the two conditions install.sh works hardest to
# detect: pre-existing hooks in .git/hooks that core.hooksPath will make git
# ignore entirely and silently, and — worse — its own negative probe result,
# "the commit-msg hook ACCEPTED 'Employee: executor' ... installed but not
# enforcing". That probe is the strongest single piece of evidence either
# script produces, and its verdict was being deleted one line after it was
# computed.
#
# Because this script then ended on an echo, its exit status was that echo's:
# zero. So a project could follow Workflows/PROJECT_BOOTSTRAP.md Step 4
# exactly, receive exit 0, and have a commit-msg hook installed and not
# enforcing. Step 4 was rewritten in this same milestone to say this script
# "verifies the installed commit-msg hook actually rejects an invalid Employee
# trailer" — true of install.sh, false of the script the workflow told you to
# run. Found in review.
#
# `|| true` was load-bearing only because of `set -euo pipefail`: the goal is
# to survive the failure and finish the stack-specific half, not to forget it.
# A hook problem should not stop the Dockerfile being installed.
#
# install.sh also appends one record per decision to INSTALL_REPORT (the
# --check record format, documented in its header). The closing message reads
# it to name the files that differ and to keep the hook wording for real hook
# faults (issue #262): before, any non-zero exit was blamed on the hooks,
# including a run whose only problem was two Adapter files that differed and
# whose own hook verification had passed. Kept outside the project.
echo "--- Host-agnostic Adapters (install.sh) ---"
INSTALL_REPORT="$(mktemp)"
trap 'rm -f "$INSTALL_REPORT"' EXIT
INSTALL_RC=0
IAENG_FROM_BOOTSTRAP=1 IAENG_INSTALL_REPORT="$INSTALL_REPORT" \
  "$SCRIPT_DIR/install.sh" ${PASSTHROUGH[@]+"${PASSTHROUGH[@]}"} || INSTALL_RC=$?
echo

# 2. Stack-dependent CI and container publishing.
echo "--- Stack Adapters ---"

copy_into() {
  local src="$1" dest="$2"
  if [ ! -f "$src" ]; then
    echo "Error: $src is missing from the framework." >&2
    exit 1
  fi
  # AN EXISTING FILE IS THE PROJECT'S OWN WORK, and is left untouched without
  # --force. This matters most when adopting into an ALREADY-STARTED project:
  # if it happens to have a file at one of these paths, overwriting it silently
  # would discard real work — the same reason the Dockerfile below is guarded.
  # Greenfield projects have none of these, so nothing changes for them.
  if [ -f "$dest" ] && ! printf '%s\n' "${PASSTHROUGH[@]+"${PASSTHROUGH[@]}"}" | grep -qx -- '--force'; then
    echo "  ! $dest already exists — left untouched (the project's own). Re-run with --force to replace it with the framework's." >&2
    return
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "  [dry-run] cp $src $dest"
    return
  fi
  mkdir -p "$(dirname "$dest")"
  cp "$src" "$dest"
  echo "  + $dest"
}

copy_into "$ADAPTERS_DIR/github-actions/ci-build-test.yml" "$CI_BUILD_TEST_FILE"
copy_into "$ADAPTERS_DIR/github-actions/ghcr-publish.yml" "$GHCR_PUBLISH_FILE"

# THE STACK IS RECORDED, NOT LEFT TO BE GUESSED LATER.
#
# ci-build-test.yml used to infer the stack from whichever manifest file it
# found first. That works only while one manifest means one stack, and it
# stops working the moment two stacks share one: a React site and a Node
# server both have package.json, and no rule over file names can tell them
# apart without guessing. Guessing in a build gate is the defect class this
# framework catalogues everywhere else.
#
# This script already knows the answer — it was given it as an argument — so
# it writes it down. CI reads the declaration and only falls back to sniffing
# manifests when there is none, which keeps an existing project that never ran
# this script working exactly as before.
#
# .ia-engineering/ is where a project keeps what is true of it, and part of
# that directory is already committed and read by CI: the project roster at
# .ia-engineering/Registry/employees.yml, which the Employee Trailer check
# unions in. Only SESSION_STATE.md is gitignored. So this file belongs there
# and must be COMMITTED — a declaration CI cannot read declares nothing.
# (STACK_FILE is named with the other project-owned files near the top.)
if [ -f "$STACK_FILE" ] && ! printf '%s\n' "${PASSTHROUGH[@]+"${PASSTHROUGH[@]}"}" | grep -qx -- '--force'; then
  echo "  ! $STACK_FILE already exists (declares '$(tr -d '[:space:]' < "$STACK_FILE")') — left untouched." >&2
  echo "    Re-run with --force to change the declared stack." >&2
elif [ "$DRY_RUN" -eq 1 ]; then
  echo "  [dry-run] write $STACK_FILE containing '$STACK'"
else
  mkdir -p "$(dirname "$STACK_FILE")"
  printf '%s\n' "$STACK" > "$STACK_FILE"
  echo "  + $STACK_FILE ($STACK)  — commit this; CI reads it"
fi

# A STARTER RISK MAP, FOR THE FILES THIS SCRIPT JUST INSTALLED — AND ONLY THOSE.
#
# Standards/RISK_STANDARD.md: a project without a Risk Map is unclassified, not
# safe, and the Risk Map CI check says so on the first Pull Request. That is the
# right behaviour and it is also the first thing an adopter meets, so the
# mechanical part is done here: the workflows, the Dockerfile and the
# .gitattributes this script wrote are infrastructure, and the map itself is the
# one file whose errors are invisible by construction.
#
# WHAT THIS DELIBERATELY DOES NOT DO is declare any category absent. Only the
# project knows whether it authenticates anyone or stores personal data, and a
# false declaration of absence switches the category off — the Standard calls
# that worse than an omission. So the `absent:` block is left empty on purpose,
# and check-risk-map.sh will list the unaccounted categories by name until the
# project searches for each one. An honest incomplete map that says what is
# missing beats a complete-looking one that guesses.
# (RISK_MAP_FILE is named with the other project-owned files near the top.)
if [ -f "$RISK_MAP_FILE" ] && ! printf '%s\n' "${PASSTHROUGH[@]+"${PASSTHROUGH[@]}"}" | grep -qx -- '--force'; then
  echo "  ! $RISK_MAP_FILE already exists — left untouched. It is the project's own" >&2
  echo "    classification; re-run with --force to replace it with the starter." >&2
elif [ "$DRY_RUN" -eq 1 ]; then
  echo "  [dry-run] write $RISK_MAP_FILE (starter: installed files only, no category declared absent)"
else
  mkdir -p "$(dirname "$RISK_MAP_FILE")"
  cat > "$RISK_MAP_FILE" <<'RISKMAP'
# Risk Map — STARTER, written by setup-project-bootstrap.sh
#
# Change-zone levels per Standards/RISK_STANDARD.md: routine | standard | sensitive.
# Patterns are matched in order and the FIRST match wins. `*` crosses `/`.
# How to finish this, and the five ways a map goes wrong: Templates/RISK_MAP.md.
#
# This starter classifies ONLY the files the bootstrap installed. It declares no
# category absent, because only this project knows what it authenticates, stores
# or spends — and a false declaration of absence switches a category off.
# `check-risk-map.sh` will name the unaccounted categories until each is either
# mapped to paths below or declared absent with a reason someone else can check.
#
# Verify after committing (the check reads tracked files):
#   ./ia-engineering/Adapters/scripts/check-risk-map.sh
#   ./ia-engineering/Adapters/scripts/check-risk-map.sh --explain

version: 1

zones:
  - pattern: ".ia-engineering/risk-map.yml"
    level: sensitive
    category: core_architecture
    reason: >
      This file. A wrong map does not fail: it classifies something important
      as ordinary, and every control that reads it then behaves correctly on
      a false input.

  - pattern: ".github/workflows/*"
    level: sensitive
    category: infrastructure_and_ci
    reason: >
      The CI gates. Loosening a trigger or a check is invisible in the diff of
      the thing it stops guarding.

  - pattern: "Dockerfile"
    level: sensitive
    category: infrastructure_and_ci
    reason: >
      What ships. A change here changes the runtime image for every deploy,
      and the build passing says nothing about what the image contains.

  # install.sh installs more infrastructure that belongs here ONCE YOU CONFIRM
  # IT EXISTS — .gitattributes (LF enforcement the hooks depend on), the git
  # hooks themselves, the PR and issue templates. They are NOT mapped by the
  # starter because install.sh is a separate step that can fail, and a zone for
  # a file that is not there is a dead entry (Templates/RISK_MAP.md, trap 4).
  # When you have committed them, add:
  #
  #   - pattern: ".gitattributes"
  #     level: sensitive
  #     category: infrastructure_and_ci
  #     reason: LF enforcement the hooks depend on; a CRLF hook is skipped silently.

  # ---- YOUR PROJECT'S OWN ZONES GO ABOVE THIS LINE -------------------------
  # Authentication, authorisation, payments, personal data, migrations,
  # secrets, the modules the deliverable depends on: search for each of the
  # eight categories in Standards/RISK_STANDARD.md and map what you find.

  - pattern: "*"
    level: standard
    reason: >
      The documented default for everything not classified above. A new path
      lands here rather than nowhere.

# Each of the eight categories is either mapped above, with its paths, or
# declared here with a reason someone else can verify. NOTHING is declared
# absent by the bootstrap: that is a judgement about your project, and a false
# declaration of absence is worse than an omission. The check names what is
# still unaccounted for.
absent: []
RISKMAP
  echo "  + $RISK_MAP_FILE (starter — installed files only; the check will name what remains)"
fi

# A STARTER WORK UNIT REGISTRY, BECAUSE THE REQUIRED `Work Unit Exists` CHECK
# READS THE PROJECT'S AND NEVER THE FRAMEWORK'S.
#
# check-work-units.sh used to fall back to ia-engineering/Registry/work-units.yml
# when the project had none, which failed the adopter's first Pull Request and
# let a commit claiming a framework Work Unit pass (DEF-1, issue #181). It now
# fails with the file to create instead, so this script creates it.
#
# The location is Registry/work-units.yml at the project root: it is the path
# Workflows/FEATURE_DEVELOPMENT.md Step 4 already tells every project to
# register Work Units in, and the path the check reads, so no new convention is
# introduced. The list is EMPTY, not seeded with an example: an example ID would
# be a registered Work Unit that nobody performed, which is the false pass this
# file exists to prevent. A bare `work_units:` key (not `[]`) so entries can be
# appended beneath it as valid YAML.
# (WU_REGISTRY_FILE is named with the other project-owned files near the top.)
if [ -f "$WU_REGISTRY_FILE" ] && ! printf '%s\n' "${PASSTHROUGH[@]+"${PASSTHROUGH[@]}"}" | grep -qx -- '--force'; then
  echo "  ! $WU_REGISTRY_FILE already exists — left untouched (the project's own)." >&2
  WU_REGISTRY_NOTE="already present, left untouched (the project's own)"
  echo "    Re-run with --force to replace it with the empty starter." >&2
elif [ "$DRY_RUN" -eq 1 ]; then
  WU_REGISTRY_NOTE="would be written (dry run)"
  echo "  [dry-run] write $WU_REGISTRY_FILE (starter: empty Work Unit list)"
else
  WU_REGISTRY_NOTE="starter written above"
  mkdir -p "$(dirname "$WU_REGISTRY_FILE")"
  cat > "$WU_REGISTRY_FILE" <<'WUREGISTRY'
# Work Unit Registry — STARTER, written by setup-project-bootstrap.sh
#
# The Work Units executed in THIS project. The required `Work Unit Exists` check
# resolves each commit's `Work Unit:` trailer against this file, and never
# against the framework's own Registry/work-units.yml.
#
# Register a Work Unit in the SAME commit that performs it, one entry per Work
# Unit, appended below the `work_units:` line:
#
#   - id: WU-<PROJECT>-001
#     employee: <an Employee name from the roster>
#     title: <what the Work Unit does>
#     milestone: <milestone or release label>
#     delivers: <paths this Work Unit changes>
#
# PARSING CONTRACT — read this before reformatting. Consumers read these lines
# with grep and sed: keep `  - id: <WU-ID>` as each entry's first line, two
# leading spaces, unquoted. IDs follow Templates/WORK_UNIT.md.

work_units:
WUREGISTRY
  echo "  + $WU_REGISTRY_FILE (starter — empty; register each Work Unit in the commit that performs it)"
fi

DOCKERFILE_SRC="$ADAPTERS_DIR/dockerfiles/$STACK.Dockerfile"
if [ ! -f "$DOCKERFILE_SRC" ]; then
  echo "Error: no starter Dockerfile for stack '$STACK' at $DOCKERFILE_SRC" >&2
  exit 1
fi
if [ -f "$DOCKERFILE_FILE" ] && ! printf '%s\n' "${PASSTHROUGH[@]+"${PASSTHROUGH[@]}"}" | grep -qx -- '--force'; then
  echo "  ! ./Dockerfile already exists — left untouched. A bootstrapped project" >&2
  echo "    gets a starter Dockerfile; an existing one is the project's own and" >&2
  echo "    overwriting it silently would discard real work. Re-run with --force" >&2
  echo "    to replace it with the $STACK starter." >&2
else
  copy_into "$DOCKERFILE_SRC" "./$DOCKERFILE_FILE"
fi
echo

# 3. THE PROJECT'S CONTRACT AND ITS STATE FILE, FROM INSTALLATION (issue #560,
#    WU-IAENG-468).
#
#    The first project to adopt v0.0.16 worked for a day and a half with no
#    CLAUDE.md and no .ia-engineering/SESSION_STATE.md. Its contract was an
#    ordinary Pull Request, queued behind product work; nothing created the
#    state file. Claude Code loaded no contract, and sixteen questions for the
#    Director and eleven deviations in force lived only in the context. So
#    the installation writes both, and the adoption commit carries the
#    contract.
#
#    CLAUDE.md is MINIMAL, not a page of placeholders: the sections of the
#    template's block that need no answer about the project (Framework, Main
#    Agent, Working Method, Director, Domain Glossary), word for word but for
#    one thing: every framework path is written under the framework's path
#    from the project root, a bare one (`Standards/...`) included, so each
#    resolves from there; the project's own .ia-engineering/ is never
#    rewritten. Then a To Complete section that names every other section of
#    the block. The contract Work Unit (Workflows/ONBOARDING.md Step 1 item 2)
#    writes those and deletes To Complete. Five whole lines of the block are
#    replaced, the title and four holding a bracketed field; if the block no
#    longer holds each of them, and each kept section, exactly once, nothing
#    is written and the run fails, as create-session-state.sh does for its
#    two lines.
#
#    NEVER OVERWRITTEN, --force included: a project mid-work holds its own
#    contract and its own state. An existing file is left byte for byte and
#    one line says so. Nor is a CLAUDE.md written where the project's contract
#    is .claude/CLAUDE.md (a second contract beside it), or where it has an
#    AGENTS.md: Claude Code stops reading AGENTS.md once a CLAUDE.md exists
#    (Templates/PROJECT_CLAUDE.md, A project with an AGENTS.md and no
#    CLAUDE.md), and the contract Work Unit imports it.
#
#    The state file is create-session-state.sh's, run with --at-install: the
#    installation precedes the adoption commit. It is never committed:
#    install.sh, run above, appends its .gitignore rule, the helper refuses a
#    path git does not ignore, and the pre-commit hook refuses it by name.
echo "--- Project contract and state ---"
FRAMEWORK_DIR="$(cd "$ADAPTERS_DIR/.." && pwd)"
FW_REL="$(relpath "$(pwd)" "$FRAMEWORK_DIR")"
CLAUDE_TEMPLATE="$FRAMEWORK_DIR/Templates/PROJECT_CLAUDE.md"
CLAUDE_FILE="CLAUDE.md"
STATE_FILE=".ia-engineering/SESSION_STATE.md"
CONTRACT_MARK="# To Complete"
CONTRACT_PROBLEMS=""
contract_problem() {
  CONTRACT_PROBLEMS="$CONTRACT_PROBLEMS$1"$'\n'
  echo "  ! $1" >&2
}

# claude_md_content — the minimal contract into $CLAUDE_TMP; on failure, the
# reason in CLAUDE_FAIL and a non-zero status. Called as a command, never in
# a command substitution, so CLAUDE_FAIL reaches the caller. The block is read as
# create-session-state.sh reads its own: the fence after "# Template", line
# ending CRs dropped. Every value reaches awk through ENVIRON, never -v, so a
# name holding a backslash is written as typed.
CLAUDE_FAIL=""
claude_md_content() {
  local block name
  if [ ! -r "$CLAUDE_TEMPLATE" ]; then
    CLAUDE_FAIL="template not found or unreadable: $CLAUDE_TEMPLATE"
    return 1
  fi
  if ! block="$(awk '
    { sub(/\r$/, "") }
    /^# Template$/              { t = 1; next }
    t && !f && /^````markdown$/ { f = 1; next }
    f && /^````$/               { done = 1; exit }
    f                           { print }
    END { if (!done) exit 3 }
  ' "$CLAUDE_TEMPLATE")"; then
    CLAUDE_FAIL="no complete \`\`\`\`markdown block under \"# Template\" in $CLAUDE_TEMPLATE"
    return 1
  fi
  name="$(basename "$(pwd)")"
  name="${name//[[:cntrl:]]/ }"
  CLAUDE_FAIL="$(
    O1='# [Project Name]' N1="# $name" \
    O2="> [One sentence: what this project is for, in the Director's words.]" \
    N2="> This project's contract, minimal as the IA Engineering installer wrote it. To Complete, at the end, says what the contract Work Unit adds." \
    O3='[Name or role.] The Director makes all final decisions.' \
    N3='The Director makes all final decisions.' \
    O4='Enforcement installed here: [git hooks via `core.hooksPath`; the CI checks' \
    N4='Enforcement installed here: git hooks via `core.hooksPath`; the CI checks' \
    O5='`Adapters/ai-runtimes/<runtime>/`]. In every fresh clone, and on every' \
    N5='`Adapters/ai-runtimes/<runtime>/`. In every fresh clone, and on every' \
    FW="$FW_REL" awk '
      # fwpath — each framework path in s, written under the framework path
      # from the project root: "ia-engineering/" after neither "." nor a name
      # character (".ia-engineering/" is the project'"'"'s own directory, never
      # rewritten), and a framework directory cited bare just after a backtick
      # (`Standards/...`), which does not resolve from the project root. The
      # leading space lets a path at the start of the line match too.
      function fwpath(s,   r, m) {
        r = ""
        s = " " s
        while (match(s, /[^.A-Za-z0-9_-]ia-engineering\/|`(Adapters|Core|Standards|Templates|Workflows)\//)) {
          m = substr(s, RSTART, RLENGTH)
          r = r substr(s, 1, RSTART) fw "/"
          if (m !~ /ia-engineering\/$/) r = r substr(m, 2)
          s = substr(s, RSTART + RLENGTH)
        }
        return substr(r s, 2)
      }
      BEGIN {
        nk = split("Framework|Main Agent|Working Method|Director|Domain Glossary", kn, "|")
        for (i = 1; i <= nk; i++) keep[kn[i]] = 1
        fw = ENVIRON["FW"]
      }
      {
        line = $0
        if (line ~ /^```/) fence = !fence
        if (!fence && line ~ /^# /) {
          h++
          name = substr(line, 3)
          if (h == 1) sec = ""
          else { sec = name; if (name in keep) seen[name]++; else todo[++nt] = name }
        }
        for (i = 1; i <= 5; i++) if (line == ENVIRON["O" i]) { line = ENVIRON["N" i]; hit[i]++ }
        if (h == 1 || (sec in keep)) out[++no] = fwpath(line)
      }
      END {
        bad = ""
        for (i = 1; i <= 5; i++) if (hit[i] != 1) bad = bad "\n  the line: " ENVIRON["O" i]
        for (i = 1; i <= nk; i++) if (seen[kn[i]] != 1) bad = bad "\n  the section: # " kn[i]
        if (bad != "") { print "the block of the template changed shape; it no longer holds, once:" bad > "/dev/stderr"; exit 3 }
        for (i = 1; i <= no; i++) print out[i]
        print "# To Complete"
        print ""
        print "The IA Engineering installer wrote this file from the block of"
        print "`" fw "/Templates/PROJECT_CLAUDE.md`, with the sections that need no"
        print "answer about this project. The contract Work Unit completes it"
        print "(`" fw "/Workflows/ONBOARDING.md` Step 1 item 2). It adds each section"
        print "below from that block, answered from the Project Charter and the Stack"
        print "Decision ADR, or, in an existing project, from its code, its documents"
        print "and the Director. It writes the Director'"'"'s name or role at the start of"
        print "`# Director`. Then it deletes this section."
        print ""
        for (i = 1; i <= nt; i++) print "- `# " todo[i] "`"
        print ""
        print "Until then, nothing in this file says what this project is for: ask the"
        print "Director, and never assume it."
      }
    ' <<< "$block" 2>&1 >"$CLAUDE_TMP"
  )" || { CLAUDE_FAIL="${CLAUDE_FAIL:-could not fill the template block} (Templates/PROJECT_CLAUDE.md changed shape; update setup-project-bootstrap.sh with it)"; return 1; }
  CLAUDE_FAIL=""
}

# found_ci <path> — the entry at <path>, whatever the case of its file name,
# printed as it is named; nothing when there is none. On a case-sensitive file
# system Claude.md is not CLAUDE.md to `[ -e ]`, yet a project with one must
# not get a second contract beside it: the two collide on a Windows or macOS
# checkout. The exact name is still tested last, link or dangling link
# included, so this only widens what counts as present.
found_ci() {
  local d b hit
  d="$(dirname -- "$1")"
  b="$(basename -- "$1")"
  hit="$(
    shopt -s nocaseglob nullglob
    set -- "$d"/["${b:0:1}"]"${b:1}"
    if [ "$#" -gt 0 ]; then printf '%s' "${1#./}"; fi
  )"
  if [ -z "$hit" ] && { [ -e "$1" ] || [ -L "$1" ]; }; then hit="$1"; fi
  [ -n "$hit" ] && printf '%s\n' "$hit"
}

CLAUDE_NOTE=""
AGENTS_FOUND=""
for a in AGENTS.md .claude/AGENTS.md; do
  if [ -z "$AGENTS_FOUND" ]; then AGENTS_FOUND="$(found_ci "$a" || true)"; fi
done
# An AGENTS.md below the root, tracked or not yet (a new project before its
# first add), in any case; the framework's own files are not the project's.
if [ -z "$AGENTS_FOUND" ]; then
  AGENTS_SPEC=(':(icase)AGENTS.md' ':(icase)*/AGENTS.md')
  case "$FW_REL" in .|..|../*) ;; *) AGENTS_SPEC+=(":(exclude)$FW_REL") ;; esac
  AGENTS_FOUND="$(git ls-files --cached --others --exclude-standard -- "${AGENTS_SPEC[@]}" 2>/dev/null | head -n 1 || true)"
fi
CLAUDE_FOUND="$(found_ci "$CLAUDE_FILE" || true)"
DOT_CLAUDE_FOUND="$(found_ci .claude/CLAUDE.md || true)"
if [ -n "$CLAUDE_FOUND" ]; then
  CLAUDE_NOTE=own
  if awk -v m="$CONTRACT_MARK" '{ sub(/\r$/, "") } $0 == m { f = 1; exit } END { exit !f }' "$CLAUDE_FOUND" 2>/dev/null; then
    CLAUDE_NOTE=minimal
  fi
  echo "  = $CLAUDE_FOUND already exists: left as it is, byte for byte."
elif [ -n "$DOT_CLAUDE_FOUND" ]; then
  CLAUDE_NOTE=dotclaude
  echo "  = $CLAUDE_FILE not written: $DOT_CLAUDE_FOUND is this project's contract, left as it is."
elif [ -n "$AGENTS_FOUND" ]; then
  CLAUDE_NOTE=agents
  echo "  = $CLAUDE_FILE not written: this project has an AGENTS.md ($AGENTS_FOUND), which Claude Code stops reading once a CLAUDE.md exists."
else
  case "$FW_REL" in
    .|..|../*)
      CLAUDE_NOTE=failed
      contract_problem "$CLAUDE_FILE not written: the framework ($FRAMEWORK_DIR) is not inside this project, and the contract names it by its path from the project root." ;;
    *)
      CLAUDE_TMP="$(mktemp)"
      trap 'rm -f "$INSTALL_REPORT" "$CLAUDE_TMP"' EXIT
      if ! claude_md_content; then
        CLAUDE_NOTE=failed
        contract_problem "$CLAUDE_FILE not written: $CLAUDE_FAIL"
      elif [ "$DRY_RUN" -eq 1 ]; then
        CLAUDE_NOTE=dry
        echo "  [dry-run] write $CLAUDE_FILE (minimal contract, from the block of Templates/PROJECT_CLAUDE.md)"
      # noclobber: a file that appeared since the test above is not overwritten.
      elif ( set -C; cat "$CLAUDE_TMP" > "$CLAUDE_FILE" ) 2>/dev/null; then
        CLAUDE_NOTE=written
        echo "  + $CLAUDE_FILE (minimal contract, from the block of Templates/PROJECT_CLAUDE.md — commit it; its To Complete section says what the contract Work Unit adds)"
      else
        CLAUDE_NOTE=failed
        contract_problem "$CLAUDE_FILE not written: it exists now, or the directory is not writable."
      fi ;;
  esac
fi

STATE_NOTE=""
if [ -e "$STATE_FILE" ] || [ -L "$STATE_FILE" ]; then
  STATE_NOTE=present
  echo "  = $STATE_FILE already exists: left as it is, byte for byte."
elif [ "$DRY_RUN" -eq 1 ]; then
  STATE_NOTE=dry
  echo "  [dry-run] write $STATE_FILE (create-session-state.sh --at-install; gitignored)"
elif CSS_OUT="$(bash "$SCRIPT_DIR/create-session-state.sh" --at-install 2>&1)"; then
  STATE_NOTE=written
  echo "  + $STATE_FILE (gitignored, never committed: install.sh's .gitignore rule; the pre-commit hook refuses it)"
else
  STATE_NOTE=failed
  contract_problem "$STATE_FILE not written: $(printf '%s\n' "$CSS_OUT" | head -n 1)"
  printf '%s\n' "$CSS_OUT" | sed '1d; s/^/    /' >&2
fi
echo

# 4. Report the Coverage Checklist items this script cannot complete, so they
#    are visible rather than assumed done. PROJECT_BOOTSTRAP.md's Exit Criteria
#    requires every checklist item, and the items below need a decision, a
#    Director, or an authenticated API call — not a file copy.
#
#    Three items depend on the project as found (issue #453, WU-IAENG-436). An
#    EXISTING REPOSITORY with main already on a remote cannot push main again:
#    pre-push refuses every update of an existing main, so the line that tells
#    a new project to push it names the adoption route instead. (The state
#    file no longer waits for that route's merge: step 3 writes it, issue
#    #560.) The evidence is
#    a remote-tracking main, <remote>/main exactly, so a branch such as
#    origin/feature/main is not taken for it. `|| true` keeps a directory that
#    is not a repository, or has no such ref, on the new-project lines. And a
#    project that already has a CLAUDE.md merges the template's block into it:
#    told to create one "from Templates/PROJECT_CLAUDE.md", an adopter could
#    copy the block over its own contract.
#
#    AN EXISTING REPOSITORY WHOSE DEFAULT BRANCH IS NOT main (review of PR #465).
#    One on master has no <remote>/main, so it used to get the new-project
#    lines and their `git push -u origin main`. The hooks, the checks and
#    Workflows/RELEASE.md name main and develop only, so the report names the
#    branch and stops at the Director, whose decision a rename is. The default
#    is <remote>/HEAD, which a clone records; develop is a default the model
#    allows. With no <remote>/HEAD, a <remote>/master and no <remote>/main
#    mark the same case.
#
#    A STALE <remote>/HEAD. git fetch never moves it, so a clone made before
#    its remote renamed master to main still names master. Where that
#    remote's main exists too, the report asks for the record to be refreshed
#    (git remote set-head <remote> --auto) and this script run again, rather
#    than stopping on a default that may no longer be the remote's.
REMOTE_REFS="$(git for-each-ref --format='%(refname:lstrip=2) %(symref:lstrip=2)' refs/remotes 2>/dev/null || true)"
REMOTE_MAIN="$(printf '%s\n' "$REMOTE_REFS" | sed 's/ .*//' | grep -m1 -E '^[^/]+/main$' || true)"
REMOTE_DEFAULT="$(printf '%s\n' "$REMOTE_REFS" | sed -n 's|^[^/ ]*/HEAD \([^ ]*\)$|\1|p' | head -n 1 || true)"
NOT_MAIN_DEFAULT=""
case "$REMOTE_DEFAULT" in
  ''|*/main|*/develop) ;;
  *) NOT_MAIN_DEFAULT="$REMOTE_DEFAULT" ;;
esac
if [ -z "$REMOTE_DEFAULT" ] && [ -z "$REMOTE_MAIN" ]; then
  NOT_MAIN_DEFAULT="$(printf '%s\n' "$REMOTE_REFS" | sed 's/ .*//' | grep -m1 -E '^[^/]+/master$' || true)"
fi
echo "--- Remaining Coverage Checklist items (Workflows/PROJECT_BOOTSTRAP.md) ---"
echo "  Branch protection      ./$(relpath "$(pwd)" "$SCRIPT_DIR")/setup-branch-protection.sh"
DEFAULT_REMOTE="${NOT_MAIN_DEFAULT%%/*}"
if [ -n "$NOT_MAIN_DEFAULT" ] && printf '%s\n' "$REMOTE_REFS" | grep -qx -- "$DEFAULT_REMOTE/main "; then
  echo "  main + develop         $DEFAULT_REMOTE/HEAD names $NOT_MAIN_DEFAULT, yet $DEFAULT_REMOTE/main exists: run"
  echo "                         git remote set-head $DEFAULT_REMOTE --auto, then this script again. If the"
  echo "                         default is still not main, stop: renaming it is the Director's decision"
  echo "                         (Workflows/ONBOARDING.md, The adoption route)"
elif [ -n "$NOT_MAIN_DEFAULT" ]; then
  echo "  main + develop         the remote's default branch is $NOT_MAIN_DEFAULT, not main: the hooks,"
  echo "                         the checks and Workflows/RELEASE.md name main. Stop: renaming it is the"
  echo "                         Director's decision (Workflows/ONBOARDING.md, The adoption route)"
elif [ -n "$REMOTE_MAIN" ]; then
  echo "  main + develop         main is already on a remote ($REMOTE_MAIN): never push it, pre-push"
  echo "                         refuses every update of it. Adopt on a branch cut from develop and"
  echo "                         merge it into develop by Pull Request; main receives it at the first"
  echo "                         release (Workflows/ONBOARDING.md, The adoption route)"
else
  echo "  main + develop created make the first commit first (git branch fails with none), then"
  echo "                         git push -u origin main && git branch develop && git push -u origin develop"
  echo "                         (pre-push allows creating them; every later change goes by PR)"
fi
echo "  README.md              from the Phase A answers (project identity)"
echo "  .gitignore             stack-appropriate for $STACK"
echo "  Project Charter        Templates/PROJECT_CHARTER.md, from Phase A"
echo "  Stack Decision ADR     Templates/ADR.md, Accepted before this step per"
echo "                         Workflows/ARCHITECTURE_DECISION.md"
echo "  Risk Map               .ia-engineering/risk-map.yml — the starter covers the installed"
echo "                         files only; map your own zones and account for all eight"
echo "                         categories (Templates/RISK_MAP.md), then run check-risk-map.sh"
# CLAUDE.md and SESSION_STATE.md: what step 3 above did (WU-IAENG-468).
case "$CLAUDE_NOTE" in
  own)
    echo "  CLAUDE.md              already present: merge the Template block of Templates/PROJECT_CLAUDE.md"
    echo "                         into it, never copy the block over it (that file's section \"A project"
    echo "                         that already has a CLAUDE.md\"; Workflows/ONBOARDING.md Step 1 item 2)" ;;
  dotclaude)
    echo "  CLAUDE.md              not written, $DOT_CLAUDE_FOUND is the contract: merge the Template block"
    echo "                         of Templates/PROJECT_CLAUDE.md into $DOT_CLAUDE_FOUND, never copy the block"
    echo "                         over it (that file's section \"A project that already has a CLAUDE.md\";"
    echo "                         Workflows/ONBOARDING.md Step 1 item 2)" ;;
  agents)
    echo "  CLAUDE.md              not written, the project has an AGENTS.md: the contract Work Unit writes"
    echo "                         it and imports each AGENTS.md (Templates/PROJECT_CLAUDE.md, A project with"
    echo "                         an AGENTS.md and no CLAUDE.md; Workflows/ONBOARDING.md Step 1 item 2)" ;;
  failed)
    echo "  CLAUDE.md              NOT written (the ! line above says why): fix the cause, then run this"
    echo "                         script again; it writes what is missing and overwrites nothing" ;;
  *)
    echo "  CLAUDE.md              minimal, from Templates/PROJECT_CLAUDE.md: commit it with the files this run installed."
    echo "                         The contract Work Unit completes it as its To Complete section says,"
    echo "                         before Onboarding Step 4 (Workflows/ONBOARDING.md Step 1 item 2)" ;;
esac
if [ "$STATE_NOTE" = failed ]; then
  echo "  SESSION_STATE.md       NOT written (the ! line above says why): once fixed, run"
  echo "                         ./$(relpath "$(pwd)" "$SCRIPT_DIR")/create-session-state.sh --at-install"
else
  echo "  SESSION_STATE.md       $STATE_FILE, gitignored, never committed: keep Blocked On"
  echo "                         (what waits on the Director) and Governance Deviations in Force"
  echo "                         current from now (Workflows/ONBOARDING.md Step 1 item 3)"
fi
echo "  Adoption commit        signed Employee: DevOps Engineer; registers an adoption Work Unit"
echo "                         and carries a RISK: record (milestone: Bootstrap;"
echo "                         Workflows/PROJECT_BOOTSTRAP.md Step 4 item 5)"
echo "  Roster                 Workflows/ONBOARDING.md Step 4"
echo "  Work Unit registry     Registry/work-units.yml — $WU_REGISTRY_NOTE; register each"
echo "                         Work Unit in the commit that performs it"
echo "  First Work Unit        Workflows/ONBOARDING.md Step 6, Director-approved"
echo

# The closing report is what PROJECT_BOOTSTRAP.md Step 4 item 3 tells the
# reader to confirm, so a failure in either half is named here rather than left
# for them to notice — and the exit status carries it, so a wrapper or CI job
# sees it too.
#
# Each cause is named from install.sh's records, and only the causes that
# occurred are described (issue #262). A non-zero exit with no recorded cause
# is said as such, never explained away (the Check Convention, rule 1).
if [ "$INSTALL_RC" -ne 0 ]; then
  FORCED=0
  printf '%s\n' "${PASSTHROUGH[@]+"${PASSTHROUGH[@]}"}" | grep -qx -- '--force' && FORCED=1
  # Under --force a differing file was overwritten, not left behind.
  DIFFERS_ROWS=""
  if [ "$FORCED" -eq 0 ]; then
    DIFFERS_ROWS="$(awk -F '\t' '$1 == "file" && $2 == "differs" { print $3 "\t" $4 }' "$INSTALL_REPORT")"
  fi
  HOOK_FAULTS="$(awk -F '\t' '$1 == "git-hooks" && $2 == "fault"' "$INSTALL_REPORT" | grep -c . || true)"
  OTHER_FAULTS="$(awk -F '\t' '$1 != "git-hooks" && $2 == "fault" { print $3 ": " $4 }' "$INSTALL_REPORT")"
  CHECK_CMD="./$(relpath "$(pwd)" "$SCRIPT_DIR")/setup-project-bootstrap.sh --check"

  echo "--- Problems reported ---" >&2
  echo "  install.sh exited $INSTALL_RC. The stack Adapters above were installed regardless." >&2
  if [ -n "$DIFFERS_ROWS" ]; then
    echo "  $(printf '%s\n' "$DIFFERS_ROWS" | grep -c .) installed file(s) differ from the framework's Adapter and were left untouched:" >&2
    while IFS=$'\t' read -r dest src; do
      echo "    $dest" >&2
      echo "      review: diff $src $dest" >&2
    done <<< "$DIFFERS_ROWS"
    echo "  For each one: if this project never edited it, copy the Adapter over it" >&2
    echo "  (cp <source> <path>); if it did, keep it and carry the upstream change in" >&2
    echo "  by hand. --force is the wrong tool for one file: it replaces every managed" >&2
    echo "  file at once, this project's own Dockerfile, Risk Map, stack declaration" >&2
    echo "  and Work Unit registry included. To list them again without writing" >&2
    echo "  anything: $CHECK_CMD" >&2
  fi
  if [ "$HOOK_FAULTS" -gt 0 ]; then
    echo "  $HOOK_FAULTS git hook problem(s): see the '!' lines under Git hooks and" >&2
    echo "  Verification above. The two that matter most are pre-existing hooks in" >&2
    echo "  .git/hooks that core.hooksPath now shadows, and a commit-msg hook that is" >&2
    echo "  installed but not enforcing." >&2
  fi
  if [ -n "$OTHER_FAULTS" ]; then
    echo "  Other problem(s):" >&2
    printf '%s\n' "$OTHER_FAULTS" | sed 's/^/    /' >&2
  fi
  if [ -n "$CONTRACT_PROBLEMS" ]; then
    echo "  Project contract and state:" >&2
    printf '%s' "$CONTRACT_PROBLEMS" | sed 's/^/    /' >&2
  fi
  if [ -z "$DIFFERS_ROWS" ] && [ "$HOOK_FAULTS" -eq 0 ] && [ -z "$OTHER_FAULTS" ]; then
    echo "  install.sh recorded no cause for this exit status: scroll up to its" >&2
    echo "  '!' lines. Nothing here is known to be current." >&2
  fi
  echo >&2
  echo "Review the copied workflows and ./Dockerfile, then commit them." >&2
  exit "$INSTALL_RC"
fi

# install.sh passed, but CLAUDE.md or the state file could not be written:
# exit 0 would claim the project scaffolded as reported.
if [ -n "$CONTRACT_PROBLEMS" ]; then
  echo "--- Problems reported ---" >&2
  echo "  Project contract and state:" >&2
  printf '%s' "$CONTRACT_PROBLEMS" | sed 's/^/    /' >&2
  echo "  Fix the cause, then run this script again: it writes what is missing and overwrites nothing." >&2
  echo >&2
  echo "Review the copied workflows and ./Dockerfile, then commit them." >&2
  exit 1
fi

echo "Review the copied workflows and ./Dockerfile, then commit them."

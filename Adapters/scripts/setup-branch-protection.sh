#!/usr/bin/env bash
# IA Engineering — setup-branch-protection.sh
#
# Configures GitHub branch protection on main, develop, and release/* via the
# GitHub API instead of relying on written policy alone, matching:
#   - Standards/BRANCH_STANDARD.md — no direct push to protected branches
#   - Workflows/CODE_REVIEW.md — a Pull Request must be reviewed before merge
#   - Adapters/github-actions/pr-validation.yml,
#     Adapters/github-actions/framework-validation.yml and
#     Adapters/github-actions/data-policy.yml — their blocking jobs (PR
#     Checks, Hook Tests, Script Tests, Framework Validation, Data Policy)
#     become required status checks once this script has run, on main,
#     develop, AND release/*; the six names PR Checks replaced are removed
#     in the same write (RETIRED_CHECKS)
#   - the Director's decision of 22 Oct 2026 (issue #299) — `strict` (a
#     branch must be up to date with its base before merging) is ON for main
#     and release/* and OFF for develop. See strict_for() below.
#   - Workflows/RELEASE.md — "The release branch `release/vX.X.X` is never
#     deleted. It serves as a permanent snapshot of the exact state released
#     to production." This script is what makes `allow_deletions: false`
#     mechanically true for release branches, not just written policy.
#
# Requires: GitHub CLI (`gh`), authenticated (`gh auth status`), and `jq`,
# which reads every answer GitHub gives. Git for Windows does not include jq.
#
# This mutates shared repository settings. Review the payload below before
# running it against a real repository.
#
# IMPORTANT — single-identity constraint: GitHub does not allow a PR author to
# formally "Approve" their own PR. In an IA Engineering project where every
# Employee (and the Director) acts through the same authenticated `gh`
# identity, there is no second account available to provide that approval —
# requiring a formal approving review deadlocks every PR. The real review gate
# here is the Code Reviewer Employee's documented review comment
# (Workflows/CODE_REVIEW.md) plus the required status checks, not a
# GitHub-native approval count. `required_approving_review_count` is therefore
# 0, and `enforce_admins` is false so the repository owner (Director) can
# still merge. If a project later has genuinely separate human/bot GitHub
# accounts reviewing each other, raise these back up.
#
# The same single-identity rationale applies to release/* below: its ruleset
# also uses `required_approving_review_count: 0` and grants the repository
# admin role an "always" bypass — the closest ruleset equivalent to classic
# protection's `enforce_admins: false` — for the identical reason: there is no
# second `gh` identity available to formally approve, and the Director must
# still be able to merge a PR-based defect fix into a release branch.
#
# Those values apply only where a repository requires nothing more. On a
# repository with protection of its own, a run keeps it: the required checks
# become the union of the project's and the framework's, and no count or
# setting is lowered (issue #447, WU-IAENG-433). The one exception is the
# short list RETIRED_CHECKS: names the framework itself used to require, and
# removes only in the write that requires their replacement. See "Reading
# before writing" below.
#
# Usage:
#   ./setup-branch-protection.sh [owner/repo] [--only main|develop|release]
#   ./setup-branch-protection.sh [owner/repo] --check-actions-policy
#
# If owner/repo is omitted, it is detected from the current directory's git
# remote via `gh repo view`.
#
# --only writes the protection of one target alone: main, develop, or the
# release/* ruleset. Everything is still read first, and automatic head-branch
# deletion is still turned off. A branch it names that does not exist on
# GitHub stops the run, non-zero, before any write. It exists for a change of
# the required names (WU-IAENG-467): develop takes the new name when the
# change merges into it,
# while main and release/* keep the old names until the release brings them
# the workflow that reports the new one.
#
# On a public repository the Control Path Guard runs only where an Actions
# event policy allows pull_request_target (issue #584). Every run checks it,
# read-only, and exits 1 after applying the protection when it is missing.
# --check-actions-policy makes that check alone: it reads the repository and
# its Actions policies, writes nothing, and exits 0 when the guard can run, or
# when the repository is private or internal, where GitHub does not block the
# event; 1 when it cannot, or the policies cannot be read. See "THE CONTROL
# PATH GUARD NEEDS AN ACTIONS EVENT POLICY" below.
#
# Why `set -e` (Standards/CODE_QUALITY_STANDARD.md, The Check Convention,
# Shell Scripts rule 2): this run changes shared repository settings, one
# write after another, and exit 0 is its claim that every write was applied.
# Every `gh api` and `jq` call is tested explicitly, and a refusal says what
# GitHub answered and what was already applied (refuse_read,
# stop_after_write, apply). What is left untested comes before the first
# write or between two of them: `gh repo view`, naming the repository when
# no argument does, and local work (mktemp, a temporary file written or
# read). It fails only when the run cannot go on as written. set -e then
# stops it there, non-zero, with that command's own error, before the next
# write: no setting is built from a value that was not computed, and the run
# never exits 0 on protection it did not apply.

set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

# THIS SCRIPT IS THE GITHUB IMPLEMENTATION, and now establishes that before it
# acts. The host is resolved here; what to do about a different one is decided
# after REQUIRED_CHECKS is defined, because the checklist enumerates it.
if [ -x "$SCRIPT_DIR/resolve-host.sh" ]; then
  HOST="$(bash "$SCRIPT_DIR/resolve-host.sh" . 2>/dev/null || echo unknown)"
else
  HOST=github
  echo "resolve-host.sh not found beside this script; assuming github." >&2
fi

# The arguments: a repository, --only with its target, and
# --check-actions-policy. Anything else stops the run before anything is read.
ONLY=""
REPO_ARG=""
CHECK_POLICY=""
while [ $# -gt 0 ]; do
  case "$1:${2:-}" in
    --check-actions-policy:*) CHECK_POLICY=yes; shift ;;
    --only:main | --only:develop | --only:release)
      [ -z "$ONLY" ] || { echo "setup-branch-protection.sh: one --only only, not '$ONLY' and '$2'. Nothing was changed." >&2; exit 1; }
      ONLY="$2"; shift 2 ;;
    --only:*) echo "setup-branch-protection.sh: --only takes main, develop or release, not '${2:-}'. Nothing was changed." >&2; exit 1 ;;
    -*) echo "setup-branch-protection.sh: unknown option '$1'. Nothing was changed." >&2; exit 1 ;;
    *)
      [ -z "$REPO_ARG" ] || { echo "setup-branch-protection.sh: one repository only, not '$REPO_ARG' and '$1'. Nothing was changed." >&2; exit 1; }
      REPO_ARG="$1"; shift ;;
  esac
done
if [ -n "$CHECK_POLICY" ] && [ -n "$ONLY" ]; then
  echo "setup-branch-protection.sh: --check-actions-policy writes nothing, so --only has no target there. Nothing was changed." >&2
  exit 1
fi

REPO=""
if [ "$HOST" = "github" ]; then
  REPO="$REPO_ARG"
  if [ -z "$REPO" ]; then
    REPO="$(gh repo view --json nameWithOwner -q .nameWithOwner)"
  fi
fi


# The blocking checks every protected branch requires, kept in one place so
# main, develop, and the release/* ruleset cannot drift apart.
#
# "Employee Trailer" and "Framework Validation" were added in WU-IAENG-144.
# Employee Trailer shipped in v0.0.10.1 but was left out of the required set
# pending a decision, which meant the server-side backstop for Dispatch
# Discipline reported its result and blocked nothing — a commit with no
# Employee attribution could still merge past a red check.
#
# "Script Tests" was added in WU-IAENG-229, after the four PR checks moved out
# of pr-validation.yml and into Adapters/scripts/check-*.sh. Without it the
# move would have been a downgrade: the logic portable and covered by 80 cases,
# and none of them run by anything that blocks a merge. Requiring the suite is
# what makes the extraction an improvement rather than a relocation.
#
# It was added ONLY AFTER the job had reported on a real Pull Request. A
# required check that has never reported blocks every merge on a status that
# cannot appear, and GitHub offers no way to distinguish "not yet run" from
# "will never run" — this repository has already had to sequence a merge before
# a protection change once for exactly that reason.
#
# "Review Recorded (advisory)" is deliberately NOT here. It matches comment
# text, which is softer evidence than a native gate and can be satisfied by
# pasting the block; making it required would buy false confidence. Promoting
# it stays a Director decision, as its own job comment states.
#
# "PR Checks" REPLACED SIX NAMES in WU-IAENG-467 (#559). PR Compliance, Work
# Unit Exists, Employee Trailer, Shellcheck Adapters, Validate Workflow YAML
# and PR Size were one job each, and GitHub bills every job by the started
# minute: on a private adopter the free minutes of a month went in two days.
# They are now steps of pr-validation.yml's one job, `PR Checks`, and that job
# is the required check. Every name here must be the name of a job some
# installed workflow runs: a required name nothing reports blocks every Pull
# Request with no reason shown ("Expected — Waiting for status to be
# reported"), and Adapters/scripts/tests/run.sh fails when one is not.
REQUIRED_CHECKS=(
  "PR Checks"
  "Hook Tests"
  "Script Tests"
  "Framework Validation"
  "Data Policy"
)

# RETIRED_CHECKS — names this script used to require and no workflow reports
# any more. They are the only exception to the union (see "Reading before
# writing"): a branch or ruleset that requires one has it removed, and only
# in the write that also requires RETIRED_BY, and only when it is tied to
# GitHub Actions, to any app or to none; tied to another app, it is a
# project's own check of the same name, and it is kept. A repository's
# protection then never requires a name that is not reported, and never loses
# one of them without its replacement. Every other name a repository requires
# is kept.
# A name goes here only when the framework stops reporting it, and never one
# a project could have chosen for a check of its own without the framework.
RETIRED_BY="PR Checks"
RETIRED_CHECKS=(
  "PR Compliance"
  "Work Unit Exists"
  "Employee Trailer"
  "Shellcheck Adapters"
  "Validate Workflow YAML"
  "PR Size"
)

# The two lists are checked against each other before anything is read: a
# retired name that is also required, or a replacement that is not required,
# would remove a check with nothing in its place.
REQUIRED_LINES="$(printf '%s\n' "${REQUIRED_CHECKS[@]}")"
for c in "${RETIRED_CHECKS[@]}"; do
  if grep -qxF -- "$c" <<< "$REQUIRED_LINES"; then
    echo "setup-branch-protection.sh: '$c' is both required and retired. Nothing was changed." >&2
    exit 1
  fi
done
if ! grep -qxF -- "$RETIRED_BY" <<< "$REQUIRED_LINES"; then
  echo "setup-branch-protection.sh: the retired checks are replaced by '$RETIRED_BY', which is not in REQUIRED_CHECKS. Nothing was changed." >&2
  exit 1
fi

# Branch protection is the FIFTH forge-dependent operation, alongside the four
# in Adapters/scripts/hosts/. It is not under hosts/ yet, and that is a
# deliberate stop rather than an oversight: moving two hundred lines of GitHub
# API calls into a directory shaped for a second forge, with no second forge to
# verify the shape against, is motion that cannot be checked. It gets its fifth
# operation when there is an instance to prove it on.
#
# What changes now is the FAILURE. Run on another forge, this used to call the
# GitHub API against it and fail with whatever that API said. It recognises the
# host first now and prints what a human must configure by hand — the same
# bargain the `none` implementations make, because an adopter off GitHub
# deserves a checklist rather than an authentication error.
if [ "$HOST" != "github" ] && [ -n "$CHECK_POLICY" ]; then
  echo "host '$HOST': the Actions event policy is a GitHub setting, and the Control Path Guard"
  echo "runs on GitHub Actions only: there is nothing to check here. Nothing was read or changed."
  exit 0
fi
if [ "$HOST" != "github" ]; then
  echo "host '$HOST': this script configures GitHub branch protection and cannot" >&2
  echo "configure yours. Nothing was changed." >&2
  echo >&2
  echo "Configure the equivalent by hand on main, develop and release/*:" >&2
  echo >&2
  echo "  - require these status checks to pass before merging:" >&2
  for c in "${REQUIRED_CHECKS[@]}"; do
    echo "      $c" >&2
  done
  echo "    and, in the same change, stop requiring these, which $RETIRED_BY replaced:" >&2
  for c in "${RETIRED_CHECKS[@]}"; do
    echo "      $c" >&2
  done
  echo "  - require the branch to be up to date with its base before merging, on main" >&2
  echo "    and release/* only: NOT on develop (Director, 22 Oct 2026)" >&2
  echo "  - refuse force-pushes" >&2
  echo "  - refuse branch deletion" >&2
  echo "  - require a pull request for every change" >&2
  echo "  - turn OFF automatic head-branch deletion on merge, if your forge has" >&2
  echo "    it. On GitHub that setting bypasses the deletion rule entirely, and" >&2
  echo "    Workflows/RELEASE.md Step 10 is unconditional: release branches are" >&2
  echo "    never deleted." >&2
  echo >&2
  echo "'Review Recorded (advisory)' is deliberately NOT in that list: it matches" >&2
  echo "comment text, which can be satisfied by pasting the block, so requiring it" >&2
  echo "would buy false confidence." >&2
  exit 1
fi

# jq reads every answer GitHub gives (see "Reading before writing"). Without
# it the script cannot tell what a repository already enforces, so it stops
# before it reads anything but the repository's name.
if ! command -v jq > /dev/null 2>&1; then
  echo "setup-branch-protection.sh needs jq to read GitHub's answers, and jq is not installed." >&2
  echo "Nothing was changed. Install jq, then run this script again:" >&2
  echo "  Windows (Git for Windows does not include it): winget install jqlang.jq" >&2
  echo "  macOS: brew install jq" >&2
  echo "  Debian or Ubuntu: sudo apt-get install jq" >&2
  echo "  anything else: https://jqlang.org/download/" >&2
  exit 1
fi

if [ -n "$CHECK_POLICY" ]; then
  echo "Checking the Actions event policy the Control Path Guard needs on $REPO (read-only: nothing is written)"
elif [ -n "$ONLY" ]; then
  echo "Configuring branch protection on $REPO for: $ONLY only (--only); the other targets are read, not written. Automatic head-branch deletion is still turned off if it is on"
else
  echo "Configuring branch protection on $REPO for: main, develop, release/*"
fi

# The two GitHub APIs used below want the same list in different shapes:
# classic branch protection takes a bare array of context strings, while the
# Rulesets API takes objects. Both are derived from this one list, given to
# both merge programs below, so the release/* ruleset cannot end up requiring
# a different set than main/develop.

json_list() {
  local out="" c
  for c in "$@"; do
    out="$out, \"$c\""
  done
  printf '%s' "${out#, }"
}
contexts_json() { json_list "${REQUIRED_CHECKS[@]}"; }
retired_json() { json_list "${RETIRED_CHECKS[@]}"; }

# strict_for <branch> — whether <branch> requires a Pull Request's head to be
# up to date with it before merging (`required_status_checks.strict`).
#
# ON FOR main, OFF FOR develop. The Director set develop to strict=false on
# 22 Oct 2026 and kept main and release/* strict (issue #299). Until
# WU-IAENG-384 this script sent `"strict": true` for both, so re-running it
# quietly undid that decision. The value now lives here, per branch, and
# Adapters/scripts/tests/run.sh asserts the body sent for each.
#
# What the setting changes: with strict on, a Pull Request cannot merge until
# its branch contains the base's tip, so every merge into the base sends every
# other open Pull Request back for an update and a fresh run of its checks.
# With it off, a Pull Request on develop merges once its required checks have
# passed on its own head. main and release/* keep strict: what merges there is
# what ships.
#
# This is the framework's value, and it never turns strict off. Where a
# branch's own protection already has strict on, it stays on, develop
# included (WU-IAENG-433): the merge below takes the repository's value OR
# this one. So a run never makes develop strict, and never undoes a project
# that made it so.
#
# release/* is not set here: its ruleset sets
# `strict_required_status_checks_policy: true` in RULESET_JQ below.
# A branch with no decided value fails rather than getting a guessed one.
#
# No run of this script reaches that refusal: the loop below names main and
# develop only. Adapters/scripts/tests/run.sh therefore extracts this function,
# from its `strict_for() {` line to the first `}` at the start of a line, and
# calls it alone with a release branch (issue #329). Keep that shape, or the
# test stops finding the function and fails.
strict_for() {
  case "$1" in
    main) echo true ;;
    develop) echo false ;;
    *)
      echo "strict_for: no strict value decided for branch '$1'" >&2
      return 1
      ;;
  esac
}

# --- Reading before writing --------------------------------------------------
#
# AN EXISTING REPOSITORY KEEPS WHAT IT ALREADY ENFORCES (issue #447). Until
# WU-IAENG-433 this script sent GitHub's PUT a body built from constants, and
# that PUT replaces a branch's protection whole. A project's own required
# checks were dropped, its approvals set to 0 and enforce_admins turned off,
# and every setting the body left out went back to its default. On a real
# repository that is a destructive change to a security boundary.
#
# Each branch's protection is now read first, then merged by PROTECTION_JQ.
# The required checks are the union of the project's and REQUIRED_CHECKS,
# less RETIRED_CHECKS: those are dropped only when the same body requires
# RETIRED_BY, and the run names each one it drops ("retired on <branch>").
# Every setting the project turned on stays on, every count stays at least
# what it was, and the framework's rules are added: no force-push, no
# deletion, stale reviews dismissed, strict per strict_for. Nothing is
# lowered. The release/* ruleset is merged the same way, by RULESET_JQ.
#
# EVERY READ COMES BEFORE THE FIRST WRITE, and every read fails closed. A
# read that fails stops the run with nothing changed. It is never taken for
# "no protection" or "no such branch", which `2>/dev/null || true` and an
# unconditional "skipped" used to make of it.
#
# EVERY ANSWER IS READ BY jq, THE SAME ONE THE TESTS RUN. gh fetches the raw
# JSON (`gh api`, never `-q`) and the system jq evaluates it. Until round 2 of
# WU-IAENG-433 the merge ran in gh's own engine (`gh api -q`, gojq), which
# refused PROTECTION_JQ's syntax that jq accepts, while the tests ran jq: they
# passed and the script protected nothing. Now the engine is the same, and
# the suite's fake gh refuses `-q`, so a filter given to gh fails the tests.
# A branch with no protection gets the same program run on `{}`, so one
# program builds both bodies. Each program is passed on one line: a line
# break inside an argument is the part of a command line least sure to reach
# jq.exe intact on Windows. jq's line-ending CR, on Windows, is removed.
#
# EACH REQUIRED CHECK KEEPS THE APP IT IS TIED TO. The body sends `checks`,
# each with its `app_id` (REST docs, Update branch protection: "The ID of the
# GitHub App that must provide this check"). A check the repository already
# requires keeps the app its protection names. One GitHub returns with no app
# accepts any source, and is sent back with -1, the documented value for "any
# app", so it stays so. A check listed in `contexts` alone has no app to keep
# and is sent without one, which lets GitHub choose, as `contexts` does. The
# framework's own checks, where the repository does not require them yet, are
# tied to GitHub Actions, the app that runs them (ACTIONS_APP_ID below).
#
# THE BODY SENDS `checks` ALONE, never `contexts` beside it. The REST docs
# (Update branch protection, required_status_checks) give `contexts` a
# "Closing down notice" and say "Use checks instead of contexts for more
# fine-grained control". Two clients report that GitHub refuses a body with
# both lists: google/go-github#2276 ("If you provide both or neither, you will
# get an Invalid Request error") and #2976 (a raw PUT refused with both, and
# accepted with checks alone), and sigmavirus24/github3.py#1112 (422, "More
# than one subschema in \"oneOf\" matched"). Nothing is lost: a check with no
# `app_id` gets the app GitHub selects, as `contexts` would. After each write
# the script reads the required checks back and stops unless every one is
# there with the app it was sent with (verify_checks).
#
# SIGNED COMMITS. The PUT body has no field for required signatures (REST
# docs, Update branch protection; they have their own endpoint). Where a
# branch requires them, the run requires them again after the PUT with
# `POST .../protection/required_signatures`, which only ever turns them on.

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
APPLIED=""

# gh_read <api path> [gh flag...] — GET, the raw answer in $TMP_DIR/out and
# gh's stderr in $TMP_DIR/err; returns gh's exit status. On an HTTP error gh
# writes the response body to stdout and "gh: <message> (HTTP <status>)" to
# stderr, so answered() looks in both.
gh_read() { gh api "$@" > "$TMP_DIR/out" 2> "$TMP_DIR/err"; }
answered() { grep -qF -- "$1" "$TMP_DIR/out" "$TMP_DIR/err"; }

# from_answer <jq argument...> — jq over the last answer ($TMP_DIR/out), the
# result in $TMP_DIR/val, jq's own error in $TMP_DIR/err; returns jq's exit
# status. A line-ending CR, which a native jq.exe writes, is removed (Check
# Convention, shell rule 3).
from_answer() {
  jq -rc "$@" < "$TMP_DIR/out" 2> "$TMP_DIR/err" | sed $'s/\r$//' > "$TMP_DIR/val"
}

# shown — stdin to stdout, safe to print: every control byte but TAB and the
# line feed is removed, ESC and CR among them, and a C1 control (the UTF-8
# pairs \xc2\x80 to \xc2\x9f, CSI among them) becomes a space, as flat() does
# in install.sh (#293). GitHub's messages and the project's check names reach
# the terminal through it, never raw.
shown() { LC_ALL=C tr -d '\000-\010\013-\037\177' | LC_ALL=C sed $'s/\xc2[\x80-\x9f]/ /g'; }

# GitHub's answer when the repository's plan has no branch protection: HTTP
# 403, "Upgrade to GitHub Pro or make this repository public to enable this
# feature." (issue #448).
refused_for_plan() { answered "Upgrade to GitHub" || answered "make this repository public"; }

say_applied() {
  if [ -z "$APPLIED" ]; then
    echo "Nothing was changed."
  else
    echo "Already applied before the refusal: $APPLIED."
  fi
}

# A private repository on GitHub Free (issue #448). The REST docs: "Protected
# branches are available in public repositories with GitHub Free and GitHub
# Free for organizations, and in public and private repositories with GitHub
# Pro, GitHub Team, GitHub Enterprise Cloud, and GitHub Enterprise Server."
refuse_plan() {
  {
    echo "GitHub refuses branch protection and rulesets on $REPO. It answered:"
    shown < "$TMP_DIR/err" | sed 's/^/  /'
    echo
    echo "GitHub offers them on a private repository only with a paid plan (GitHub Pro,"
    echo "Team or Enterprise): on GitHub Free they exist on public repositories only."
    say_applied
    echo
    echo "Until the repository is public or on such a plan, nothing on GitHub enforces"
    echo "the framework's rules. What still does is not a boundary:"
    echo "  - the local git hooks, on each clone where install.sh installed them. A clone"
    echo "    without them, or --no-verify, goes around them;"
    echo "  - the CI checks. They still run on every Pull Request, but they cannot be required:"
    echo "    a red check does not block a merge."
    echo "On a private repository the checks also spend the plan's Actions minutes."
    echo "This run stopped before turning off Settings > General > Automatically delete"
    echo "head branches: turn it off by hand, or a merge can delete a release branch."
    echo "See Governance/TROUBLESHOOTING.md, entry AD, for the cost and the options."
  } >&2
  exit 1
}

# refuse_read <what> — a read failed: say what, and what GitHub answered.
refuse_read() {
  refused_for_plan && refuse_plan
  {
    echo "setup-branch-protection.sh: cannot read $1. GitHub answered:"
    if [ -s "$TMP_DIR/err" ]; then shown < "$TMP_DIR/err" | sed 's/^/  /'; else echo "  (nothing)"; fi
    echo "Every read comes before the first write, so this stops the run."
    say_applied
  } >&2
  exit 1
}

# stop_after_write <message> — a check made after a write failed: say it, what
# GitHub answered if anything, and what was already applied.
stop_after_write() {
  {
    echo "setup-branch-protection.sh: $1"
    if [ -s "$TMP_DIR/err" ]; then
      echo "GitHub answered:"
      shown < "$TMP_DIR/err" | sed 's/^/  /'
    fi
    say_applied
  } >&2
  exit 1
}

# apply <what> <gh api arguments...> — one write; a refusal stops the run and
# says what was already applied.
apply() {
  local what="$1"
  shift
  if ! gh api "$@" > /dev/null 2> "$TMP_DIR/err"; then
    : > "$TMP_DIR/out"
    refused_for_plan && refuse_plan
    {
      echo "   FAILED: GitHub refused the change to $what. It answered:"
      shown < "$TMP_DIR/err" | sed 's/^/     /'
      say_applied
    } >&2
    exit 1
  fi
  APPLIED="${APPLIED:+$APPLIED, }$what"
}

# PROTECTION_JQ — merge_protection($strict; $ours; $branch; $app; $retired;
# $by) reads a branch's protection as GitHub's GET returns it, or {} for none,
# and prints: the PUT body; what it kept that the framework does not require
# and which retired names it dropped ("-" for neither); the strict value the
# body sends; whether the branch requires
# signed commits; then one line per required check sent, its name and app as
# jq's @tsv writes them, for verify_checks. Field names: REST docs, Get and
# Update branch protection. The GET answers with objects ({"enabled": true},
# users with a login, teams and apps with a slug); the PUT takes booleans and
# lists of names. A setting that is off in the GET is left out of the body,
# which GitHub reads as its default, off.
#
# The project's checks are read from both lists the GET returns, `checks`
# and `contexts`, never from one with the other as a fallback: jq's `//` takes
# an empty list for a present one, so `contexts: []` beside a filled `checks`
# would have dropped every check. No `#` comment in here: the program is
# joined onto one line.
#
# A RETIRED NAME IS DROPPED ONLY WHEN IT IS THE FRAMEWORK'S: tied to GitHub
# Actions ($app), to -1 (any app), or to no app. The same name tied to
# another app is a project's own check, which happens to share the name, and
# it is kept (Security Engineer, SEC-IAENG-467-07). The condition that
# empties $drop unless $ours requires $by cannot be false as the script runs:
# the shell refuses, before any call, lists where RETIRED_BY is not required.
# It is kept as defence in depth, so the merge itself never drops a retired
# name without its replacement whatever lists it is given. The same holds for
# merge_ruleset below.
PROTECTION_JQ="$(cat <<'JQ'
def logins: [(. // [])[] | .login];
def slugs: [(. // [])[] | .slug];
def actors: {users: (.users | logins), teams: (.teams | slugs), apps: (.apps | slugs)};
def merge_protection($strict; $ours; $branch; $app; $retired; $by):
  . as $cur
  | (if any($ours[]; . == $by) then $retired else [] end) as $drop
  | ($cur.required_pull_request_reviews // {}) as $rpr
  | ($cur.required_status_checks // {}) as $rsc
  | ($rsc.checks // []) as $pinned
  | ([$pinned[] | {context, app_id: (.app_id // -1)}]
     + [(($rsc.contexts // []) - [$pinned[] | .context])[] | {context: .}]) as $found_checks
  | [$found_checks[] | select((.context | IN($drop[])) and ((.app_id // -1) | IN(-1, $app)))] as $dropped
  | [$dropped[] | .context] as $retired_here
  | [$found_checks[] | select(IN($dropped[]) | not)] as $kept_checks
  | [$kept_checks[] | .context] as $have
  | ($kept_checks + [($ours - $have)[] | {context: ., app_id: $app}]) as $checks
  | ({
      required_status_checks: {
        strict: (($rsc.strict // false) or $strict),
        checks: $checks
      },
      enforce_admins: ($cur.enforce_admins.enabled // false),
      required_pull_request_reviews: (
        {
          required_approving_review_count: ($rpr.required_approving_review_count // 0),
          dismiss_stale_reviews: true
        }
        + ({
            require_code_owner_reviews: ($rpr.require_code_owner_reviews // false),
            require_last_push_approval: ($rpr.require_last_push_approval // false)
          } | with_entries(select(.value == true)))
        + (if $rpr.dismissal_restrictions then {dismissal_restrictions: ($rpr.dismissal_restrictions | actors)} else {} end)
        + (if $rpr.bypass_pull_request_allowances then {bypass_pull_request_allowances: ($rpr.bypass_pull_request_allowances | actors)} else {} end)
      ),
      restrictions: (if $cur.restrictions then ($cur.restrictions | actors) else null end),
      allow_force_pushes: false,
      allow_deletions: false
    }
    + ({
        required_linear_history: ($cur.required_linear_history.enabled // false),
        block_creations: ($cur.block_creations.enabled // false),
        required_conversation_resolution: ($cur.required_conversation_resolution.enabled // false),
        lock_branch: ($cur.lock_branch.enabled // false),
        allow_fork_syncing: ($cur.allow_fork_syncing.enabled // false)
      } | with_entries(select(.value == true))))
    as $body
  | [ (($have - $ours) | select(length > 0) | "required checks of its own: " + join(", ")),
      (($rpr.required_approving_review_count // 0) | select(. > 0) | "required approvals: " + tostring),
      (select($cur.enforce_admins.enabled == true) | "enforce_admins"),
      (select(($rsc.strict // false) and ($strict | not)) | "strict, up to date before merging"),
      (select($rpr.require_code_owner_reviews == true) | "code-owner review"),
      (select($rpr.require_last_push_approval == true) | "last-push approval"),
      (select($rpr.dismissal_restrictions) | "who may dismiss reviews"),
      (select($rpr.bypass_pull_request_allowances) | "who may bypass reviews"),
      (select($cur.restrictions) | "push restrictions"),
      (select($cur.required_linear_history.enabled == true) | "linear history"),
      (select($cur.required_conversation_resolution.enabled == true) | "conversation resolution"),
      (select($cur.block_creations.enabled == true) | "block_creations"),
      (select($cur.lock_branch.enabled == true) | "lock_branch"),
      (select($cur.allow_fork_syncing.enabled == true) | "allow_fork_syncing"),
      (select($cur.required_signatures.enabled == true) | "signed commits")
    ] as $kept
  | ($body | tojson),
    ([ (select(($kept | length) > 0) | "kept on " + $branch + ": " + ($kept | join("; "))),
       (select(($retired_here | length) > 0) | "retired on " + $branch + ", replaced by " + $by + ": " + ($retired_here | join(", "))) ]
     | if length > 0 then join(". ") else "-" end),
    ($body.required_status_checks.strict | tostring),
    ($cur.required_signatures.enabled == true | tostring),
    ($checks[] | [.context, ((.app_id // "") | tostring)] | @tsv);
JQ
)"
PROTECTION_JQ="$(printf '%s' "$PROTECTION_JQ" | tr '\n' ' ')"

# merge_answer <name> <what> <jq argument...> — run a merge program over the
# last answer and keep its lines: the body in $TMP_DIR/<name>.json, the kept
# line in <name>.kept, and for a branch the strict value in <name>.strict, the
# signed-commits flag in <name>.signatures and the checks sent in
# <name>.sent. A merge jq cannot run, or a body that is not a JSON object, is
# a failed read of <what>, never an empty body.
merge_answer() {
  local name="$1" what="$2"
  shift 2
  from_answer "$@" || refuse_read "$what: jq could not read the answer"
  sed -n 1p "$TMP_DIR/val" > "$TMP_DIR/$name.json"
  sed -n 2p "$TMP_DIR/val" > "$TMP_DIR/$name.kept"
  sed -n 3p "$TMP_DIR/val" > "$TMP_DIR/$name.strict"
  sed -n 4p "$TMP_DIR/val" > "$TMP_DIR/$name.signatures"
  sed -n '5,$p' "$TMP_DIR/val" > "$TMP_DIR/$name.sent"
  case "$(cat "$TMP_DIR/$name.json")" in
    "{"*"}") ;;
    *)
      : > "$TMP_DIR/out"
      : > "$TMP_DIR/err"
      refuse_read "$what: the answer is not a JSON object"
      ;;
  esac
}

# The repository: its default branch, its visibility, and whether GitHub
# deletes a head branch on merge (read here, before any write; used at the
# end).
gh_read "repos/$REPO" || refuse_read "the repository $REPO"
# One value per line: `read` with a TAB in IFS would merge an empty field
# into the next, and a missing default branch would read as the visibility.
from_answer '(.default_branch // ""), (.visibility // ""), (.delete_branch_on_merge | tostring)' \
  || refuse_read "the repository $REPO: jq could not read the answer"
shown < "$TMP_DIR/val" > "$TMP_DIR/repo"
DEFAULT_BRANCH="$(sed -n 1p "$TMP_DIR/repo")"
VISIBILITY="$(sed -n 2p "$TMP_DIR/repo")"
DELETE_ON_MERGE="$(sed -n 3p "$TMP_DIR/repo")"

# THE CONTROL PATH GUARD NEEDS AN ACTIONS EVENT POLICY ON A PUBLIC REPOSITORY
# (issue #584, WU-IAENG-509). The guard (control-path-guard.yml) runs on
# pull_request_target. Since 2 December 2026 GitHub blocks that event by
# default on a public repository unless an Actions event policy allows it;
# private and internal repositories are not affected (GitHub changelog,
# 2026-11-02, "pull_request_target blocked by default December 2", https://
# blog.github.com/changelog/2026-11-02-pull_request_target-blocked-by-default-december-2/).
# A blocked guard does not run, so it does not fail: a Pull Request that changes a
# control path merges with no guard at all. This is read only: no policy and
# no setting is ever written here.
#
# Public or private is the repository's own `visibility` (REST docs, Get a
# repository): private and internal are skipped, and nothing is read for
# them. Every other answer is checked: public, and an empty or unknown value,
# which fails closed.
#
# The policies are GitHub's answers to GET /repos/{owner}/{repo}/actions/policies
# and, for each, GET .../actions/policies/{id}, which alone holds its
# conditions and rules. GET .../actions/permissions is not read: it says which
# actions may run, not which events. A restrict_action_events rule is an
# allowlist, so the policy that allows pull_request_target is scoped to the
# guard's file alone, or it would block every other event of every other
# workflow. The guard is established when an active policy names the file
# exactly, excludes nothing, and has at least one event rule, every one of
# which allows pull_request_target; and when no active policy that may reach
# the file has an event rule without it. A policy may reach the file unless
# every entry of its include list is a plain path other than the guard's, or
# it excludes the guard's file by its exact path. ~ALL (every workflow, REST
# docs, workflow_path.include), a pattern, and any entry that is not a plain
# path are not evaluated here: each counts as reaching the file, so what
# cannot be evaluated fails closed. How GitHub combines two
# policies is not assumed: a second one that could block the event fails the
# check. A policy in evaluate mode enforces nothing and counts for neither. A
# policy's name is printed with its tabs and line breaks as spaces, so a name
# cannot forge a verdict line.
#
# The verdict never stops branch protection, which does not depend on it: a
# full run applies it, then prints the verdict and exits 1 if the guard is not
# established. --check-actions-policy reads and prints the verdict alone.
GUARD_WORKFLOW=".github/workflows/control-path-guard.yml"
POLICY_JQ="$(cat <<'JQ'
def rules_allow: [(.rules // [])[] | select(.type == "restrict_action_events")
  | any((.parameters.allowed_events // [])[]; . == "pull_request_target")];
def incl: (.conditions.workflow_path.include // []);
def excl: (.conditions.workflow_path.exclude // []);
def names_guard: any(incl[]; . == $guard);
def literal: type == "string" and test("^[A-Za-z0-9._/-]+$");
def may_reach: ((incl | length) == 0 or any(incl[]; . == $guard or (literal | not))) and (any(excl[]; . == $guard) | not);
.[] | select(.enforcement == "active")
| (if names_guard and (excl | length) == 0 and (rules_allow | length) > 0 and (rules_allow | all)
   then "allow" elif may_reach and (rules_allow | any(. == false)) then "block" else empty end)
  + "\t" + (.name // "" | tostring | gsub("[\\t\\n\\r]"; " ")) + " (id " + (.id | tostring) + ")"
JQ
)"
POLICY_JQ="$(printf '%s' "$POLICY_JQ" | tr '\n' ' ')"

# policy_verdict — $TMP_DIR/policy.verdict (ok, absent, blocked, unread or
# skipped) and $TMP_DIR/policy.note (one line: what was found).
policy_verdict() {
  printf '%s\n' "$1" > "$TMP_DIR/policy.verdict"
  printf '%s\n' "$2" | shown > "$TMP_DIR/policy.note"
}

check_actions_policy() {
  case "$VISIBILITY" in
    private | internal)
      policy_verdict skipped "not needed: $REPO is $VISIBILITY, and GitHub's default block on pull_request_target applies to public repositories only."
      return 0 ;;
  esac
  local id ids
  if ! gh_read "repos/$REPO/actions/policies" --paginate || ! from_answer '.policies[]? | .id'; then
    policy_verdict unread "GitHub's Actions policies of $REPO could not be read: $(shown < "$TMP_DIR/err" | head -n 1)"
    return 0
  fi
  ids="$(cat "$TMP_DIR/val")"
  : > "$TMP_DIR/policies"
  for id in $ids; do
    case "$id" in
      *[!0-9]*)
        policy_verdict unread "GitHub's Actions policies of $REPO name a policy whose id is not a number."
        return 0 ;;
    esac
    if ! gh_read "repos/$REPO/actions/policies/$id"; then
      policy_verdict unread "the Actions policy $id of $REPO could not be read: $(shown < "$TMP_DIR/err" | head -n 1)"
      return 0
    fi
    cat "$TMP_DIR/out" >> "$TMP_DIR/policies"
  done
  if ! jq -rs --arg guard "$GUARD_WORKFLOW" "$POLICY_JQ" < "$TMP_DIR/policies" 2> "$TMP_DIR/err" \
      | sed $'s/\r$//' > "$TMP_DIR/val"; then
    policy_verdict unread "the Actions policies of $REPO could not be read: jq could not read the answer."
    return 0
  fi
  if grep -q '^block' "$TMP_DIR/val"; then
    policy_verdict blocked "the active policy $(grep '^block' "$TMP_DIR/val" | head -n 1 | cut -f2) has an event rule that does not allow pull_request_target and may apply to $GUARD_WORKFLOW."
  elif grep -q '^allow' "$TMP_DIR/val"; then
    policy_verdict ok "the active policy $(grep '^allow' "$TMP_DIR/val" | head -n 1 | cut -f2) allows pull_request_target for $GUARD_WORKFLOW."
  else
    policy_verdict absent "no active Actions policy of $REPO allows pull_request_target for $GUARD_WORKFLOW."
  fi
}

# policy_report — prints the verdict; returns 1 when the guard is not
# established on a repository where the default block applies.
policy_report() {
  local verdict
  verdict="$(cat "$TMP_DIR/policy.verdict")"
  case "$verdict" in
    ok | skipped)
      echo "Actions event policy for the Control Path Guard: $(cat "$TMP_DIR/policy.note")"
      return 0 ;;
  esac
  {
    echo "The Control Path Guard is NOT established on $REPO: $(cat "$TMP_DIR/policy.note")"
    echo "On a public repository GitHub blocks pull_request_target unless an Actions event"
    echo "policy allows it (since 2 December 2026). Blocked, the guard does not run, and a"
    echo "Pull Request that changes a control path merges unguarded."
    [ -n "$VISIBILITY" ] || echo "GitHub did not state the repository's visibility, so it is checked as public."
    echo
    echo "What the Director does, by hand, in GitHub (this script never changes a policy):"
    echo "  1. Open https://github.com/$REPO/settings/actions/rules (Settings > Actions, policies)."
    echo "  2. Create a policy, enforcement Active, that targets workflows by path and includes"
    echo "     exactly $GUARD_WORKFLOW, with nothing excluded."
    echo "  3. Give it the rule that restricts action events, allowing pull_request_target."
    echo "     Scope it to that one file: the rule is an allowlist, and over every workflow"
    echo "     it would block their other events."
    echo "  4. If another active policy restricts events for that file, or for every file,"
    echo "     without allowing pull_request_target, change or remove it."
    echo "  5. Check again, read-only: setup-branch-protection.sh $REPO --check-actions-policy"
  } >&2
  return 1
}

check_actions_policy
if [ -n "$CHECK_POLICY" ]; then
  policy_report && exit 0
  exit 1
fi

if [ -z "$DEFAULT_BRANCH" ]; then
  : > "$TMP_DIR/err"
  refuse_read "the default branch of $REPO: the answer names none"
fi

# THE DEFAULT BRANCH IS PROTECTED, OR THE RUN REFUSES (issue #447). The script
# protects main, develop and release/* (Standards/BRANCH_STANDARD.md). A
# default branch with another name, master for example, would stay
# unprotected while the run reported done. Protecting it with main's rules
# would be a guess at what it is, the same guess strict_for() refuses.
case "$DEFAULT_BRANCH" in
  main | develop) ;;
  *)
    {
      echo "The default branch of $REPO is '$DEFAULT_BRANCH'. This script protects main, develop"
      echo "and release/* (Standards/BRANCH_STANDARD.md), so '$DEFAULT_BRANCH' would stay unprotected."
      echo "Nothing was changed."
      echo
      echo "Either make main the default branch, a decision for the project (GitHub Docs,"
      echo "\"Renaming a branch\"), then run this script again; or protect '$DEFAULT_BRANCH' by hand"
      echo "in Settings > Branches with the rules main gets here."
    } >&2
    exit 1
    ;;
esac

# ACTIONS_APP_ID — the app the framework's own checks are tied to: GitHub
# Actions runs them (pr-validation.yml, framework-validation.yml,
# data-policy.yml). A required check names its app by id (REST docs, Update
# branch protection, checks[].app_id; Rules, required_status_checks
# integration_id). The id is read from GitHub, from the app whose slug is
# github-actions (REST docs, Apps, Get an app: GET /apps/{app_slug}), so it is
# right wherever the script runs, GitHub Enterprise Server included.
gh_read "apps/github-actions" || refuse_read "the GitHub Actions app (apps/github-actions)"
from_answer '.id' || refuse_read "the GitHub Actions app (apps/github-actions): jq could not read the answer"
ACTIONS_APP_ID="$(head -n 1 "$TMP_DIR/val")"
case "$ACTIONS_APP_ID" in
  "" | *[!0-9]*)
    : > "$TMP_DIR/out"
    : > "$TMP_DIR/err"
    refuse_read "the GitHub Actions app (apps/github-actions): its id is not a number"
    ;;
esac

BRANCHES=()
for branch in main develop; do
  strict="$(strict_for "$branch")" || exit 1
  if ! gh_read "repos/$REPO/branches/$branch"; then
    if answered "Branch not found"; then
      # The one target --only names must be written, or the run did not do
      # what was asked: it stops here, before any write.
      if [ "$ONLY" = "$branch" ]; then
        echo "setup-branch-protection.sh: --only $branch, and branch '$branch' does not exist on $REPO. Nothing was changed." >&2
        exit 1
      fi
      echo "-> $branch: branch not found on remote, skipped."
      continue
    fi
    refuse_read "branch '$branch' of $REPO"
  fi
  if gh_read "repos/$REPO/branches/$branch/protection"; then
    :
  elif answered "Branch not protected"; then
    printf '{}\n' > "$TMP_DIR/out"
  else
    refuse_read "the protection of branch '$branch' of $REPO"
  fi
  merge_answer "$branch" "the protection of branch '$branch' of $REPO" \
    --argjson strict "$strict" --argjson ours "[$(contexts_json)]" --arg branch "$branch" \
    --argjson app "$ACTIONS_APP_ID" --argjson retired "[$(retired_json)]" --arg by "$RETIRED_BY" \
    "$PROTECTION_JQ merge_protection(\$strict; \$ours; \$branch; \$app; \$retired; \$by)"
  BRANCHES+=("$branch")
done

# --- release/* -------------------------------------------------------------
#
# Why this needs a different API than main/develop above:
#
# The classic protection endpoint used for main and develop
# (`PUT /repos/{owner}/{repo}/branches/{branch}/protection`) takes an exact,
# already-existing branch name in its path — it has no concept of a wildcard
# pattern, so it can only ever protect one already-created branch at a time.
# Release branches (`release/vX.X.X`, see Workflows/RELEASE.md) are cut fresh
# for every release and never deleted, so the set of branches matching
# `release/*` keeps growing — calling the classic endpoint per existing
# branch would miss every future release branch not yet created.
#
# GitHub's newer Repository Rulesets API
# (`/repos/{owner}/{repo}/rulesets`) solves this: a ruleset's
# `conditions.ref_name.include` accepts a glob pattern (`refs/heads/release/*`)
# and is evaluated against every ref, present or future, matching that
# pattern — exactly the "release/*" wildcard this Work Unit's audit finding
# calls for. This is still a plain `gh api` REST call (POST to create, PUT to
# update by id), consistent with how main and develop are protected above —
# no GraphQL needed.
#
# Rule choices, mapped to the Definition of Done:
#   - "deletion"          -> blocks branch deletion (the literal audit fix:
#                            `allow_deletions: false` for release/*, matching
#                            Workflows/RELEASE.md's "never deleted" policy).
#   - "non_fast_forward"  -> blocks force-pushes, same as main/develop.
#   - "pull_request"      -> blocks direct pushes; changes must land via a
#                            Pull Request, which is exactly the "minor defect
#                            fix" workflow this Work Unit exists to enable
#                            (PR-based fix targeting the release branch
#                            itself, reviewed like everywhere else, instead of
#                            the unreviewed direct push that happened during
#                            the v0.0.10 release).
#
#   - "required_status_checks" -> the same REQUIRED_CHECKS as main and develop.
#
# That last rule was previously absent, and the reason was sound at the time:
# pr-validation.yml was scoped to `[main, develop]`, so it never triggered for
# a PR targeting a release branch, and requiring a check that can never be
# reported deadlocks the PR forever on "Expected — waiting for status to be
# reported". The note here flagged widening that trigger as a candidate
# follow-up.
#
# WU-IAENG-144 did the widening. pr-validation.yml and
# framework-validation.yml now include `release/**`, so the checks do report on
# release-branch PRs and can safely be required. This closes a real hole rather
# than a theoretical one: Workflows/RELEASE.md Step 4 routes every
# release-branch defect fix through a PR, so those were the only PRs in the
# entire process running with no validation at all — on the branch that
# becomes the production release.
#
# AN EXISTING release-branch-protection RULESET IS MERGED, NOT REPLACED
# (issue #447), as main and develop are. Its own required checks stay, each
# with the app it must come from (`integration_id`). Its approval count stays
# at least what it was, and a rule the project added stays. Its bypass list is
# kept as it is: the admin bypass below goes only into a ruleset this script
# creates, never back into one whose bypass a project removed. Only the
# repository's own ruleset of that name is updated: the list also returns an
# organization's rulesets (`includes_parents` is true by default, REST docs,
# Get all repository rulesets), and is read whole (`--paginate`), so a
# ruleset past the first page is found. A framework check the ruleset does not
# require yet is tied to GitHub Actions, as on main and develop.
RELEASE_RULESET_NAME="release-branch-protection"

# RULESET_JQ — merge_ruleset($name; $ours; $app; $retired; $by) reads a
# ruleset as GitHub's GET returns it, or {} for a new one, and prints the body
# and the kept line, as merge_protection does, retired names included: one is
# dropped only when its `integration_id` is GitHub Actions, -1 or absent, and
# $drop is empty unless $ours requires $by (defence in depth, as there).
# Field names: REST docs, Rules (Get and Update a repository ruleset, and the
# pull_request and required_status_checks rule parameters).
RULESET_JQ="$(cat <<'JQ'
def merge_ruleset($name; $ours; $app; $retired; $by):
  . as $cur
  | (if any($ours[]; . == $by) then $retired else [] end) as $drop
  | ($cur.rules // []) as $rules
  | ([$rules[] | select(.type == "pull_request")][0].parameters // {}) as $pr
  | ([$rules[] | select(.type == "required_status_checks")][0].parameters // {}) as $sc
  | ($sc.required_status_checks // []) as $found
  | [$found[] | select((.context | IN($drop[])) and ((.integration_id // -1) | IN(-1, $app)))] as $dropped
  | [$dropped[] | .context] as $retired_here
  | [$found[] | select(IN($dropped[]) | not)] as $have
  | [$have[] | .context] as $have_names
  | ($cur.conditions.ref_name.include // []) as $include
  | [$rules[] | select(.type | IN("deletion", "non_fast_forward", "pull_request", "required_status_checks") | not)
      | {type} + (if has("parameters") then {parameters} else {} end)] as $others
  | {
      name: $name,
      target: "branch",
      enforcement: "active",
      bypass_actors: (if ($cur | has("id")) then ($cur.bypass_actors // [])
                      else [{actor_id: 5, actor_type: "RepositoryRole", bypass_mode: "always"}] end),
      conditions: {ref_name: {
        include: ($include + (["refs/heads/release/*"] - $include)),
        exclude: ($cur.conditions.ref_name.exclude // [])
      }},
      rules: (
        [ {type: "deletion"},
          {type: "non_fast_forward"},
          {type: "pull_request", parameters: ($pr + {
            required_approving_review_count: ($pr.required_approving_review_count // 0),
            dismiss_stale_reviews_on_push: true,
            require_code_owner_review: ($pr.require_code_owner_review // false),
            require_last_push_approval: ($pr.require_last_push_approval // false),
            required_review_thread_resolution: ($pr.required_review_thread_resolution // false)
          })},
          {type: "required_status_checks", parameters: ($sc + {
            strict_required_status_checks_policy: true,
            required_status_checks: ($have + [($ours - $have_names)[] | {context: ., integration_id: $app}])
          })}
        ] + $others
      )
    } as $body
  | [ (($have_names - $ours) | select(length > 0) | "required checks of its own: " + join(", ")),
      (($pr.required_approving_review_count // 0) | select(. > 0) | "required approvals: " + tostring),
      (select(($cur | has("id")) and (($cur.bypass_actors // []) | length) == 0) | "no bypass"),
      ([$others[] | .type] | select(length > 0) | "rules of its own: " + join(", "))
    ] as $kept
  | ($body | tojson),
    ([ (select(($kept | length) > 0) | "kept on release/*: " + ($kept | join("; "))),
       (select(($retired_here | length) > 0) | "retired on release/*, replaced by " + $by + ": " + ($retired_here | join(", "))) ]
     | if length > 0 then join(". ") else "-" end);
JQ
)"
RULESET_JQ="$(printf '%s' "$RULESET_JQ" | tr '\n' ' ')"

# RULESET_ID_JQ — the id of the repository's own ruleset named $name. In a
# quoted heredoc like the other programs: $name is jq's, not the shell's.
RULESET_ID_JQ="$(cat <<'JQ'
.[] | select(.name == $name and .source_type == "Repository") | .id
JQ
)"

# --paginate: each page is one JSON array, and jq reads them one after the
# other.
gh_read "repos/$REPO/rulesets" --paginate || refuse_read "the rulesets of $REPO"
from_answer --arg name "$RELEASE_RULESET_NAME" "$RULESET_ID_JQ" \
  || refuse_read "the rulesets of $REPO: jq could not read the answer"
RULESET_ID="$(head -n 1 "$TMP_DIR/val")"
case "$RULESET_ID" in
  "")
    printf '{}\n' > "$TMP_DIR/out"
    ;;
  *[!0-9]*)
    : > "$TMP_DIR/out"
    : > "$TMP_DIR/err"
    refuse_read "the rulesets of $REPO: the id of $RELEASE_RULESET_NAME is not a number"
    ;;
  *)
    gh_read "repos/$REPO/rulesets/$RULESET_ID" || refuse_read "the ruleset $RELEASE_RULESET_NAME of $REPO"
    ;;
esac
merge_answer release "the ruleset $RELEASE_RULESET_NAME of $REPO" \
  --arg name "$RELEASE_RULESET_NAME" --argjson ours "[$(contexts_json)]" --argjson app "$ACTIONS_APP_ID" \
  --argjson retired "[$(retired_json)]" --arg by "$RETIRED_BY" \
  "$RULESET_JQ merge_ruleset(\$name; \$ours; \$app; \$retired; \$by)"

# A PRIVATE REPOSITORY WITH NEITHER main NOR develop ON GITHUB YET (issue
# #448). The plan refusal above shows on a protection read, and with no
# branch to read there was none. A ruleset created on a private repository
# whose plan lacks rulesets may be accepted and still not enforced, which
# would read as protection and be none. A public repository has protection on
# every plan (REST docs, Branch protection), so only a non-public one stops.
if [ "${#BRANCHES[@]}" -eq 0 ] && [ "$VISIBILITY" != public ]; then
  {
    echo "setup-branch-protection.sh: cannot tell whether GitHub enforces branch protection on $REPO."
    echo "It is ${VISIBILITY:-not public}, and neither main nor develop exists on GitHub yet, so no protection"
    echo "could be read. Push main first, then run this script again."
    say_applied
  } >&2
  exit 1
fi

# --- Writing ------------------------------------------------------------------
#
# Every read above succeeded. A write that fails now stops the run, and the
# message names what was already applied.
show_kept() {
  local kept
  kept="$(shown < "$TMP_DIR/$1.kept")"
  [ "$kept" = "-" ] || echo "   $kept"
}

# verify_checks <branch> — read the branch's required checks back after its
# PUT, and stop unless each one sent is there with the app it was sent with:
# the same app id; for -1 (any app) no app or -1; for none, any. Both sides
# are compared as jq's @tsv writes them, name and app on one line. When it
# stops, the branch's new protection is already written: the message says so,
# and says where to restore it by hand.
verify_checks() {
  local branch="$1" line ctx app gline state bad=""
  local written="The new protection of $branch is already written: check it in
Settings > Branches, and restore by hand any setting it should not have changed."
  gh_read "repos/$REPO/branches/$branch/protection/required_status_checks" \
    || stop_after_write "cannot read back the required checks of $branch.
$written"
  from_answer '(.checks // [])[] | [.context, ((.app_id // "") | tostring)] | @tsv' \
    || stop_after_write "cannot read back the required checks of $branch: jq could not read the answer.
$written"
  while IFS= read -r line; do
    ctx="${line%%$'\t'*}"
    app="${line#*$'\t'}"
    state=missing
    while IFS= read -r gline; do
      [ "${gline%%$'\t'*}" = "$ctx" ] || continue
      state=kept
      case "$app" in
        "") ;;
        -1) [ "${gline#*$'\t'}" = "" ] || [ "${gline#*$'\t'}" = -1 ] || state="app changed" ;;
        *) [ "${gline#*$'\t'}" = "$app" ] || state="app changed" ;;
      esac
      break
    done < "$TMP_DIR/val"
    [ "$state" = kept ] || bad="${bad:+$bad, }$ctx ($state)"
  done < "$TMP_DIR/$branch.sent"
  if [ -n "$bad" ]; then
    : > "$TMP_DIR/err"
    stop_after_write "GitHub did not keep these required checks of $branch as sent: $(printf '%s' "$bad" | shown).
$written"
  fi
}

# ${BRANCHES[@]+...}: an empty array under `set -u` is an error in bash
# before 4.4, macOS's /bin/bash 3.2 among them.
for branch in ${BRANCHES[@]+"${BRANCHES[@]}"}; do
  if [ -n "$ONLY" ] && [ "$ONLY" != "$branch" ]; then
    echo "-> $branch: not written (--only $ONLY)."
    continue
  fi
  echo "-> $branch (strict: $(cat "$TMP_DIR/$branch.strict"))"
  show_kept "$branch"
  apply "$branch" --method PUT -H "Accept: application/vnd.github+json" \
    "repos/$REPO/branches/$branch/protection" --input - < "$TMP_DIR/$branch.json"
  if [ "$(cat "$TMP_DIR/$branch.signatures")" = true ]; then
    apply "signed commits on $branch" --method POST -H "Accept: application/vnd.github+json" \
      "repos/$REPO/branches/$branch/protection/required_signatures"
  fi
  verify_checks "$branch"
  echo "   protected."
done

if [ -n "$ONLY" ] && [ "$ONLY" != release ]; then
  echo "-> release/* (ruleset): not written (--only $ONLY)."
else
  echo "-> release/* (ruleset)"
  show_kept release
  if [ -n "$RULESET_ID" ]; then
    apply "release/*" --method PUT -H "Accept: application/vnd.github+json" \
      "repos/$REPO/rulesets/$RULESET_ID" --input - < "$TMP_DIR/release.json"
  else
    apply "release/*" --method POST -H "Accept: application/vnd.github+json" \
      "repos/$REPO/rulesets" --input - < "$TMP_DIR/release.json"
  fi
  echo "   protected."
fi

# --- Automatic head-branch deletion -----------------------------------------
#
# THE RULESET'S `deletion` RULE DOES NOT STOP THE ONE DELETION THAT HAPPENS.
#
# `release/*` carries a deletion rule, and on 8 September 2026 merging a
# release Pull Request deleted `release/v0.0.12` anyway. GitHub's automatic
# head-branch deletion is performed by the platform itself and is not evaluated
# against rulesets. So the rule stops a human or a token running
# `git push --delete`, and does nothing about the only realistic way a release
# branch disappears.
#
# CLAUDE.md and Workflows/RELEASE.md Step 10 both say release branches are
# never deleted. A protection that reads as enforcement and is not one is worse
# than no protection, because it is trusted.
#
# THE SETTING IS REPOSITORY-WIDE, and that cost is real: feature branches stop
# being tidied up on merge too. It is applied rather than offered because the
# framework's rule is unconditional — a project that prefers the tidy-up can
# turn it back on, having read this, and accept that release branches then
# depend on nobody clicking the button.
#
# Its value was read with the repository, before the first write. The change
# goes through apply(), so a refusal names what was already applied, and its
# read-back through gh_read(), so a failed read is said rather than taken for
# a value.
echo "-> repository: automatic head-branch deletion"

if [ "$DELETE_ON_MERGE" = "false" ]; then
  echo "   already off."
else
  apply "automatic head-branch deletion" --method PATCH -H "Accept: application/vnd.github+json" \
    "repos/$REPO" --input - <<< '{"delete_branch_on_merge": false}'

  # VERIFIED, NOT ASSUMED. install.sh proves the hook it installed rejects an
  # invalid trailer rather than asserting that copying a file worked; the same
  # standard applies to an API call whose failure mode is silence.
  gh_read "repos/$REPO" || stop_after_write "cannot read back automatic head-branch deletion."
  from_answer '.delete_branch_on_merge | tostring' \
    || stop_after_write "cannot read back automatic head-branch deletion: jq could not read the answer."
  after="$(shown < "$TMP_DIR/val")"
  if [ "$after" = "false" ]; then
    echo "   turned off (was: ${DELETE_ON_MERGE:-unknown})."
  else
    : > "$TMP_DIR/err"
    stop_after_write "delete_branch_on_merge is still '$after' after the update. Release branches
will be deleted on merge despite the release/* deletion rule, which does not apply
to GitHub's own automatic deletion. Fix this in Settings > General > Pull Requests
before running a release."
  fi
fi

if ! policy_report; then
  echo "Branch protection is applied (verify at: https://github.com/$REPO/settings/branches), but the" >&2
  echo "Control Path Guard is not established: see above. Exit 1." >&2
  exit 1
fi
echo "Done. Verify at: https://github.com/$REPO/settings/branches"

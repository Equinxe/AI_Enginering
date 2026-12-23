#!/usr/bin/env bash
# IA Engineering — behaviour tests for the portable check scripts.
#
# WHAT THIS EXISTS FOR
#
# The checks under Adapters/scripts/check-*.sh used to be shell embedded in a
# CI workflow file, where the only way to exercise them was to push a branch
# and read a log. That is how a defect survived in the `pr-size` check until it
# deadlocked a release: it refused every Pull Request whose diff listed no
# files, which is right when the refs are wrong and wrong for a back-merge, and
# telling those apart required constructing a back-merge in production.
#
# Every case here builds a REAL git repository and runs the REAL script against
# it. Nothing is mocked and nothing is reimplemented: if a case passes, the
# shipped script did the thing.
#
# ADD A CASE FOR EVERY DEFECT. A check that was wrong once and is now right,
# with no case pinning it, is a check that will be wrong again the next time
# someone edits it.
#
# USAGE
#
#   Adapters/scripts/tests/run.sh [--verbose]
#
# Exit 0 when every case passes, 1 otherwise. Prints the denominator, because
# a suite that reports "all passed" without saying how many is not evidence
# (Adapters/README.md, The Check Convention, rule 3). A check that is skipped
# for a genuine platform limitation is reported too (WU-IAENG-300): it is
# never folded into "passed" and never silently absent from the total. A
# block that runs only where a precondition holds declares its size with
# block_begin, and a path that accounts for a different number of checks
# fails the run (WU-IAENG-363).

set -uo pipefail

VERBOSE=""
[ "${1:-}" = "--verbose" ] && VERBOSE=1

HERE="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
SCRIPTS="$(cd "$HERE/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

TOTAL=0
FAILED=0
SKIPPED=0
SKIP_REASONS=""
LAST_OUTPUT=""

# ---------------------------------------------------------------- helpers ---

# Builds an empty git repository and leaves the shell inside it.
new_repo() {
  local d="$WORK/$1"
  rm -rf "$d"
  mkdir -p "$d"
  cd "$d" || exit 1
  git init -q -b main .
  git config user.email test@example.invalid
  git config user.name "Test Runner"
  git config commit.gpgsign false
  # Fixtures are throwaway; line-ending translation only produces noise
  # that buries a real failure in the output.
  git config core.autocrlf false
  git config core.safecrlf false
  echo seed > seed.txt
  git add seed.txt
  git commit -q -m "seed"
}

# Writes a Work Unit registry with the given IDs, in the exact field shape the
# parsing contract requires.
write_wu_registry() {
  mkdir -p Registry
  {
    echo "work_units:"
    for id in "$@"; do
      echo "  - id: $id"
      echo "    employee: Release Manager"
      echo "    title: a registered Work Unit"
      echo "    milestone: Testing"
    done
  } > Registry/work-units.yml
}

# Writes an Employee roster with the given names, in the parsing contract's
# exact field shape.
write_employee_roster() {
  local target="${ROSTER_TARGET:-Registry/employees.yml}"
  mkdir -p "$(dirname "$target")"
  {
    echo "employees:"
    local n
    for n in "$@"; do
      echo "  - name: $n"
      echo "    category: Management"
    done
  } > "$target"
}

# commit_with <subject> <trailer-block...>  — each extra argument is a line
# appended verbatim after a blank line, so a caller can place a trailer at
# column 0 or indent it to make it an example.
commit_with() {
  local subject="$1"; shift
  local msg="$subject"
  msg="$msg
"
  local line
  for line in "$@"; do
    msg="$msg
$line"
  done
  echo "$RANDOM.$RANDOM" > "f$(date +%s%N).txt"
  git add -A
  git commit -q -m "$msg"
}

# index_path <path> [<lines>] — stages a file of <lines> lines (default 1) at
# <path> straight into the index, without creating it on disk (WU-IAENG-428).
# The name reaches git byte for byte through stdin, never through argv or the
# filesystem: Windows cannot hold a newline or a double quote in a file name,
# and a non-ASCII argument may be re-encoded on its way to a native git. Git
# for Windows refuses such a name in the index while core.protectNTFS is on,
# because it could not be checked out there; it is never checked out here. A
# path made this way exists only in the index and the next commit, so a
# fixture never runs `git add -A` or `commit -a` after it, which would stage
# its deletion.
index_path() {
  local blob
  git config core.protectNTFS false
  blob="$(seq "${2:-1}" | git hash-object -w --stdin)" || return 1
  printf '100644 %s\t%s\0' "$blob" "$1" | git update-index -z --index-info
}

# expect <expected-exit> <description> -- <command...>
expect() {
  local want="$1"; shift
  local desc="$1"; shift
  [ "$1" = "--" ] && shift
  TOTAL=$((TOTAL + 1))
  LAST_OUTPUT="$("$@" 2>&1)"
  local got=$?
  if [ "$got" = "$want" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$desc"
    return 0
  fi
  printf '   FAIL %s\n' "$desc"
  printf '        expected exit %s, got %s\n' "$want" "$got"
  printf '%s\n' "$LAST_OUTPUT" | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
  return 1
}

# Asserts the previous command's output contained a string. Used where the exit
# code alone cannot distinguish "passed for the right reason" from "passed".
expect_output() {
  TOTAL=$((TOTAL + 1))
  # `--` is load bearing: an expected string beginning with a dash is read as
  # an option otherwise, and the assertion fails with a grep usage error
  # instead of comparing anything. That is TROUBLESHOOTING entry T, met here
  # by a test asserting on the output "  <sha> -> DevOps Engineer".
  if grep -qF -- "$1" <<< "$LAST_OUTPUT"; then
    [ -n "$VERBOSE" ] && printf '   ok   output contains: %s\n' "$1"
    return 0
  fi
  printf '   FAIL output does not contain: %s\n' "$1"
  printf '%s\n' "$LAST_OUTPUT" | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
  return 1
}

# expect_line <line> — the previous command's output has a line equal to
# <line> from its first byte to its last (grep -x). A line that only contains
# it, or that holds a byte <line> does not, does not match (WU-IAENG-395).
expect_line() {
  TOTAL=$((TOTAL + 1))
  if grep -qxF -- "$1" <<< "$LAST_OUTPUT"; then
    [ -n "$VERBOSE" ] && printf '   ok   output has the line: %s\n' "$1"
    return 0
  fi
  printf '   FAIL output has no line equal to: %s\n' "$1"
  printf '%s\n' "$LAST_OUTPUT" | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
  return 1
}

# skip <n> <reason...> — records that <n> checks were not executed, and why,
# instead of leaving TOTAL exactly as a full run would (WU-IAENG-300: a
# platform where `ln -s` fails used to print a bare SKIP line that touched no
# counter, so "N checks passed" quietly meant a smaller N than a full run —
# a skip absorbed into the denominator instead of visible in it).
#
# This framework's own CI runs on Linux, where `ln -s` always succeeds, so a
# skip firing there is not a platform limitation, it is the fix under test
# breaking in the one environment that must never let it slide. Under
# CI=true a skip is therefore counted as a failure instead of trusted; on
# every other platform — including a contributor's un-elevated Windows
# checkout, which is the case this exists for — it is reported and excluded
# from both TOTAL and FAILED, exactly as before.
skip() {
  local n="$1"; shift
  local reason="$*"
  if [ "${CI:-}" = "true" ]; then
    TOTAL=$((TOTAL + n))
    FAILED=$((FAILED + n))
    printf '   FAIL (skip refused under CI=true) %s\n' "$reason"
    return 1
  fi
  SKIPPED=$((SKIPPED + n))
  SKIP_REASONS="${SKIP_REASONS:+$SKIP_REASONS; }$reason"
  printf '   SKIP (%s skipped) %s\n' "$n" "$reason"
  return 0
}

# not_applicable <n> <key> <reason...> — records <n> checks whose premise is
# a property of the filesystem that no platform in CI provides and no fix can
# break: a case-folding filesystem on Linux. Reported apart from skips in the
# Result line, and not refused under CI=true, because there it is the
# expected outcome, not a symptom. Anything a fix could cause (a failed
# `ln -s`, a missing tool) is a `skip`, never this (WU-IAENG-363).
#
# That rule is enforced, not only written: <key> must be on NA_ALLOWED, the
# closed list below, or the call is a FAILED check on every platform, CI
# included. A new use is therefore a reviewed edit of this list, never a
# quiet green.
NA_ALLOWED="case-folded-path"
NOT_APPLICABLE=0
NA_REASONS=""
not_applicable() {
  local n="$1" key="$2"; shift 2
  case " $NA_ALLOWED " in
    *" $key "*) ;;
    *)
      TOTAL=$((TOTAL + n))
      FAILED=$((FAILED + n))
      printf '   FAIL (not_applicable refused: "%s" is not on NA_ALLOWED) %s\n' "$key" "$*"
      return 1
      ;;
  esac
  NOT_APPLICABLE=$((NOT_APPLICABLE + n))
  NA_REASONS="${NA_REASONS:+$NA_REASONS; }$*"
  printf '   N/A  (%s not applicable) %s\n' "$n" "$*"
  return 0
}

# block_begin <n> <label> ... block_end — the declared size of a block whose
# checks run only when a precondition holds (WU-IAENG-363, issue #275).
#
# Such a block has two paths: the checks, or `skip "$BLOCK_N" ...` when the
# precondition fails. Each path must account for the same <n> checks, or the
# denominator of a run depends on the platform: a `skip 5` in front of six
# checks, or a nested `if` with no `else skip` whose case vanishes from both
# TOTAL and SKIPPED where its precondition is false, as on MSYS where `ln -s`
# copies instead of linking. block_end compares what the path that ran
# accounted for (TOTAL plus SKIPPED plus NOT_APPLICABLE, so a nested skip
# counts) against <n>, and a difference is a FAILED check everywhere, CI
# included: it is a defect of this suite, deterministic, and never a platform
# limitation. A block still open when the verdict is reached fails too.
#
# The skip path takes its count from $BLOCK_N, so the number is written once.
BLOCK_N=""
BLOCK_LABEL=""
BLOCK_T0=0
BLOCK_S0=0
BLOCK_A0=0
block_begin() {
  if [ -n "$BLOCK_N" ]; then
    printf '   FAIL (block) block_begin "%s" inside the open block "%s"\n' "$2" "$BLOCK_LABEL"
    TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
  fi
  BLOCK_N="$1"
  BLOCK_LABEL="$2"
  BLOCK_T0=$TOTAL
  BLOCK_S0=$SKIPPED
  BLOCK_A0=$NOT_APPLICABLE
}
block_end() {
  if [ -z "$BLOCK_N" ]; then
    printf '   FAIL (block) block_end with no open block\n'
    TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
    return 1
  fi
  local got=$(( TOTAL - BLOCK_T0 + SKIPPED - BLOCK_S0 + NOT_APPLICABLE - BLOCK_A0 )) want="$BLOCK_N" label="$BLOCK_LABEL"
  BLOCK_N=""
  BLOCK_LABEL=""
  if [ "$got" -ne "$want" ]; then
    printf '   FAIL (block size) %s: declares %s checks, the path that ran accounted for %s\n' "$label" "$want" "$got"
    TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
    return 1
  fi
  return 0
}

section() { printf '\n== %s\n' "$1"; }

# strip_eol_cr — stdin to stdout, with the carriage return that ends a line
# removed and every other one kept (Standards/CODE_QUALITY_STANDARD.md, The
# Check Convention, Shell Scripts rule 3); `sed $'s/\r$//'` written inline is
# the same rule. Until issue #327 the reads that use it, sbp_payload included,
# removed every carriage return (`tr -d '\r'`), one inside a value too, so a
# case could not see one that a script under test left there.
# Git for Windows' sed drops a CRLF's CR on input, so there a CR just before it goes too: a\r\r\n gives a\n.
strip_eol_cr() { sed $'s/\r$//'; }

# The helper's own cases. The expected values are rule 3's, written by hand,
# never the helper's output. Compared byte for byte: the trailing "." keeps
# what a command substitution drops, a final newline everywhere and, in Git
# for Windows' bash, a CR before it, so a CR left on the last line still shows.
section "strip_eol_cr — only the carriage return that ends a line is removed (WU-IAENG-405, #327)"

CR405=$'\r'
LF405=$'\n'
SHOWN_CR405='\r'
SHOWN_LF405='\n'
# shown405 <value> — the value with each CR and LF written as \r and \n.
shown405() { local s="${1//"$CR405"/"$SHOWN_CR405"}"; printf '%s' "${s//"$LF405"/"$SHOWN_LF405"}"; }
EOL405_MID="$(printf 'Employee: Platform Engi\rneer\r\n' | strip_eol_cr; printf .)"
expect 0 "strip_eol_cr keeps a carriage return inside a value (got: $(shown405 "$EOL405_MID"))" -- \
  test "$EOL405_MID" = "Employee: Platform Engi${CR405}neer${LF405}."
EOL405_END="$(printf 'one\r\ntwo\r\n' | strip_eol_cr; printf .)"
expect 0 "strip_eol_cr removes the carriage return that ends each line (got: $(shown405 "$EOL405_END"))" -- \
  test "$EOL405_END" = $'one\ntwo\n.'

# ------------------------------------------------- check-work-units.sh ------

CHECK_WU="$SCRIPTS/check-work-units.sh"

section "check-work-units.sh"

new_repo wu-basic
write_wu_registry WU-TEST-001 WU-TEST-002
git add -A && git commit -q -m "registry

Work Unit: WU-TEST-001"
BASE="$(git rev-parse HEAD)"

commit_with "feat: a registered Work Unit" "Work Unit: WU-TEST-002" "" "Employee: Release Manager"
expect 0 "a registered Work Unit resolves" -- bash "$CHECK_WU" "$BASE" HEAD
expect_output "(resolved)"

new_repo wu-missing
write_wu_registry WU-TEST-001
git add -A && git commit -q -m "registry"
BASE="$(git rev-parse HEAD)"
commit_with "feat: no trailer at all"
expect 1 "a commit with no Work Unit trailer fails" -- bash "$CHECK_WU" "$BASE" HEAD
expect_output "carries no 'Work Unit: <WU-ID>' trailer"

new_repo wu-unregistered
write_wu_registry WU-TEST-001
git add -A && git commit -q -m "registry"
BASE="$(git rev-parse HEAD)"
commit_with "feat: claims an unknown ID" "Work Unit: WU-TEST-999"
expect 1 "an unregistered Work Unit ID fails" -- bash "$CHECK_WU" "$BASE" HEAD
expect_output "WU-TEST-999"

new_repo wu-double
write_wu_registry WU-TEST-001 WU-TEST-002
git add -A && git commit -q -m "registry"
BASE="$(git rev-parse HEAD)"
commit_with "feat: two claims" "Work Unit: WU-TEST-001" "Work Unit: WU-TEST-002"
expect 1 "two Work Unit lines at column 0 fail" -- bash "$CHECK_WU" "$BASE" HEAD
expect_output "One Work Unit is one commit"

# The escape hatch the error message itself offers must actually work, or the
# advice is wrong. An indented line is prose, not a claim.
new_repo wu-indented-example
write_wu_registry WU-TEST-001
git add -A && git commit -q -m "registry"
BASE="$(git rev-parse HEAD)"
commit_with "feat: quotes an earlier Work Unit as an example" \
  "Deferred from an earlier change, which said:" \
  "    Work Unit: WU-TEST-777" \
  "" \
  "Work Unit: WU-TEST-001"
expect 0 "an indented Work Unit line is prose, not a second claim" -- bash "$CHECK_WU" "$BASE" HEAD

# A back-merge carries no authored commits. Refusing it is what deadlocked the
# v0.0.12 release in the sibling pr-size check.
# The shape is the real one: the base already CONTAINS the authored commit,
# and the head is ahead of it only by the merge that brought it there. A base
# taken before the authored commit is a different situation entirely — it has
# a commit to check — and getting that wrong makes the case test nothing.
new_repo wu-merge-only
write_wu_registry WU-TEST-001
git add -A && git commit -q -m "registry"
git checkout -qb develop
echo side > side.txt && git add -A && git commit -q -m "authored work

Work Unit: WU-TEST-001"
git checkout -q main
git merge -q --no-ff develop -m "Merge develop into main"
BASE="$(git rev-parse develop)"
expect 0 "a range of merges only is a pass, not a silence" -- bash "$CHECK_WU" "$BASE" HEAD
expect_output "No non-merge commits to check."

# Workflows/ONBOARDING.md "Adopting into an already-started project", reality 2:
# the check judges the change set under review, not prior history. A commit made
# before the project adopted the framework carries no Work Unit trailer, and is
# NOT judged when the range begins at the adoption commit — which is exactly why
# the guidance is to submit adoption from the adoption commit, not the repository
# root. Both directions are pinned so a refactor that widened the range would
# name itself: the untrailered ancestor passes when excluded, fails when included.
new_repo wu-adoption
echo seed > seed.txt && git add -A && git commit -q -m "initial project state"
PRE="$(git rev-parse HEAD)"
echo legacy > legacy.txt && git add -A && git commit -q -m "existing work, before the framework"
write_wu_registry WU-TEST-001
git add -A && git commit -q -m "adopt IA Engineering

Work Unit: WU-TEST-001"
ADOPT="$(git rev-parse HEAD)"
commit_with "feat: first work after adoption" "Work Unit: WU-TEST-001"
expect 0 "an untrailered commit before the adoption base is not judged" -- bash "$CHECK_WU" "$ADOPT" HEAD
expect 1 "the same untrailered commit IS judged when the range includes it" -- bash "$CHECK_WU" "$PRE" HEAD
expect_output "carries no"

new_repo wu-no-registry
BASE="$(git rev-parse HEAD)"
commit_with "feat: anything" "Work Unit: WU-TEST-001"
expect 2 "an absent registry fails closed" -- bash "$CHECK_WU" "$BASE" HEAD
expect_output "This project has no Work Unit registry"

# A registry that parses to nothing must name the parser, not blame the
# commits. Reporting every commit unregistered describes the wrong thing —
# the class recorded as TROUBLESHOOTING entry T.
new_repo wu-unparseable-registry
mkdir -p Registry
printf 'work_units:\n- id: WU-TEST-001\n' > Registry/work-units.yml
git add -A && git commit -q -m "registry with the wrong indentation"
BASE="$(git rev-parse HEAD)"
commit_with "feat: anything" "Work Unit: WU-TEST-001"
expect 2 "a registry that parses to zero IDs fails as a parsing fault" -- bash "$CHECK_WU" "$BASE" HEAD
expect_output "parsing contract"

new_repo wu-one-bad-of-three
write_wu_registry WU-TEST-001 WU-TEST-002
git add -A && git commit -q -m "registry"
BASE="$(git rev-parse HEAD)"
commit_with "feat: first"  "Work Unit: WU-TEST-001"
commit_with "feat: second" "Work Unit: WU-TEST-404"
commit_with "feat: third"  "Work Unit: WU-TEST-002"
expect 1 "one unregistered commit among three fails the range" -- bash "$CHECK_WU" "$BASE" HEAD
expect_output "WU-TEST-404"

new_repo wu-bad-refs
write_wu_registry WU-TEST-001
git add -A && git commit -q -m "registry"
expect 2 "an unresolvable range fails rather than reporting zero problems" -- bash "$CHECK_WU" "does-not-exist" HEAD

expect 2 "wrong argument count is a usage error, not a pass" -- bash "$CHECK_WU"

# ------------------------------------------ check-employee-trailers.sh ------

CHECK_EMP="$SCRIPTS/check-employee-trailers.sh"

section "check-employee-trailers.sh"

new_repo emp-basic
write_employee_roster "Release Manager" "DevOps Engineer"
git add -A && git commit -q -m "roster"
BASE="$(git rev-parse HEAD)"
commit_with "feat: attributed to a real Employee" "Employee: DevOps Engineer"
expect 0 "a roster name resolves" -- bash "$CHECK_EMP" "$BASE" HEAD
expect_output "-> DevOps Engineer"

new_repo emp-missing
write_employee_roster "Release Manager"
git add -A && git commit -q -m "roster"
BASE="$(git rev-parse HEAD)"
commit_with "feat: nobody claims it"
expect 1 "a commit with no Employee trailer fails" -- bash "$CHECK_EMP" "$BASE" HEAD
expect_output "missing an 'Employee: <Name>' trailer"

# The whole reason the roster is a closed list: a tool label is not an
# Employee, and accepting one would make Dispatch Discipline unenforceable.
new_repo emp-tool-label
write_employee_roster "Release Manager" "DevOps Engineer"
git add -A && git commit -q -m "roster"
BASE="$(git rev-parse HEAD)"
commit_with "feat: attributed to a tool" "Employee: executor"
expect 1 "a generic tool label is refused" -- bash "$CHECK_EMP" "$BASE" HEAD
expect_output "is not a valid Employee name"

new_repo emp-indented-example
write_employee_roster "Release Manager"
git add -A && git commit -q -m "roster"
BASE="$(git rev-parse HEAD)"
commit_with "feat: quotes a bad trailer as an example"   "The rejected commit had said:"   "    Employee: executor"   ""   "Employee: Release Manager"
expect 0 "an indented Employee line is prose, not a claim" -- bash "$CHECK_EMP" "$BASE" HEAD

new_repo emp-merge-only
write_employee_roster "Release Manager"
git add -A && git commit -q -m "roster"
git checkout -qb develop
echo work > w.txt && git add -A && git commit -q -m "authored work

Employee: Release Manager"
git checkout -q main
git merge -q --no-ff develop -m "Merge develop into main"
BASE="$(git rev-parse develop)"
expect 0 "a merge-only range passes and says so" -- bash "$CHECK_EMP" "$BASE" HEAD
expect_output "No non-merge commits to validate."

# Workflows/ONBOARDING.md "Adopting into an already-started project", reality 2:
# the same property for the Employee trailer. A commit made before adoption has
# no Employee trailer and is not judged when the range starts at the adoption
# commit; the identical commit fails once the range reaches back past it. Pinning
# both directions makes the adoption guidance a checked fact, not a promise.
new_repo emp-adoption
echo seed > seed.txt && git add -A && git commit -q -m "initial project state"
PRE="$(git rev-parse HEAD)"
echo legacy > legacy.txt && git add -A && git commit -q -m "existing work, before the framework"
write_employee_roster "Release Manager" "DevOps Engineer"
git add -A && git commit -q -m "adopt IA Engineering

Employee: DevOps Engineer"
ADOPT="$(git rev-parse HEAD)"
commit_with "feat: first work after adoption" "Employee: DevOps Engineer"
expect 0 "an untrailered commit before the adoption base is not judged" -- bash "$CHECK_EMP" "$ADOPT" HEAD
expect 1 "the same untrailered commit IS judged when the range includes it" -- bash "$CHECK_EMP" "$PRE" HEAD
expect_output "missing an 'Employee: <Name>' trailer"

new_repo emp-no-roster
BASE="$(git rev-parse HEAD)"
commit_with "feat: anything" "Employee: Release Manager"
expect 2 "an absent roster fails closed" -- bash "$CHECK_EMP" "$BASE" HEAD
expect_output "Could not locate Registry/employees.yml"

new_repo emp-unparseable-roster
mkdir -p Registry
printf 'employees:
- name: Release Manager
' > Registry/employees.yml
git add -A && git commit -q -m "roster with the wrong indentation"
BASE="$(git rev-parse HEAD)"
commit_with "feat: anything" "Employee: Release Manager"
expect 2 "a roster that parses to zero names fails as a parsing fault" -- bash "$CHECK_EMP" "$BASE" HEAD
expect_output "parsing contract"

# A Domain Employee is a real Employee for its project and unknown to the
# framework. Refusing it would make Templates/DOMAIN_EMPLOYEE.md unusable.
new_repo emp-domain
write_employee_roster "Release Manager"
ROSTER_TARGET=".ia-engineering/Registry/employees.yml" write_employee_roster "Claims Adjudicator"
git add -A && git commit -q -m "framework roster plus a project roster"
BASE="$(git rev-parse HEAD)"
commit_with "feat: work by a Domain Employee" "Employee: Claims Adjudicator"
expect 0 "a Domain Employee from the project roster resolves" -- bash "$CHECK_EMP" "$BASE" HEAD
expect_output "1 Domain Employee(s)"

new_repo emp-domain-absent
write_employee_roster "Release Manager"
git add -A && git commit -q -m "framework roster only"
BASE="$(git rev-parse HEAD)"
commit_with "feat: claims a Domain Employee nobody registered" "Employee: Claims Adjudicator"
expect 1 "an unregistered Domain Employee is still refused" -- bash "$CHECK_EMP" "$BASE" HEAD

# A typo in the path must not degrade into "framework roster only", which
# would refuse every Domain Employee while reporting a clean configuration.
new_repo emp-bad-project-roster-path
write_employee_roster "Release Manager"
git add -A && git commit -q -m "roster"
BASE="$(git rev-parse HEAD)"
commit_with "feat: anything" "Employee: Release Manager"
expect 2 "a missing IAENG_PROJECT_ROSTER path fails rather than narrowing silently" --   env IAENG_PROJECT_ROSTER=nope/employees.yml bash "$CHECK_EMP" "$BASE" HEAD
expect_output "no such file exists"

expect 2 "wrong argument count is a usage error" -- bash "$CHECK_EMP"

# ------------------------------------------------- check-pr-size.sh ---------

CHECK_SIZE="$SCRIPTS/check-pr-size.sh"

section "check-pr-size.sh"

new_repo size-small
BASE="$(git rev-parse HEAD)"
echo more >> seed.txt && git commit -qam "a small change"
expect 0 "an ordinary change under the limit passes" -- bash "$CHECK_SIZE" "$BASE" HEAD
expect_output "Within the review limit."

new_repo size-over
BASE="$(git rev-parse HEAD)"
i=0; while [ $i -lt 2000 ]; do echo "line $i" >> seed.txt; i=$((i + 1)); done
git commit -qam "a large change"
expect 1 "an oversized change fails without the override" -- bash "$CHECK_SIZE" "$BASE" HEAD
expect_output "review limit is 1500"

expect 0 "size/approved among several labels is the override" --   env IAENG_PR_LABELS="needs-docs,size/approved" bash "$CHECK_SIZE" "$BASE" HEAD
expect_output "the Director has applied 'size/approved'"

# A label that merely CONTAINS the override string is not the override. An
# exact match is what makes the label an authorisation rather than a hint.
expect 1 "a label merely containing the override string is not the override" --   env IAENG_PR_LABELS="size/approved-later" bash "$CHECK_SIZE" "$BASE" HEAD

# The limit is configurable, so a project can tighten or relax it deliberately
# rather than by editing the script.
expect 0 "IAENG_PR_LIMIT is honoured, so a project can set its own" --   env IAENG_PR_LIMIT=5000 bash "$CHECK_SIZE" "$BASE" HEAD

# WU-IAENG-220. The shape is the real one: the base already contains the
# authored commit and the head is ahead only by the merge that brought it.
new_repo size-backmerge
git checkout -qb develop
echo b > b.txt && git add -A && git commit -qm "authored work B"
git checkout -q main
git merge -q --no-ff develop -m "Merge develop into main"
git checkout -q develop
echo c > c.txt && git add -A && git commit -qm "further work C"
BASE="$(git rev-parse develop)"
expect 0 "a back-merge passes: nothing to read is not nothing measured" -- bash "$CHECK_SIZE" "$BASE" main
expect_output "every one a merge"

new_repo size-empty-range
BASE="$(git rev-parse HEAD)"
expect 2 "identical refs fail: no commits and no files means nothing measured" -- bash "$CHECK_SIZE" "$BASE" HEAD
expect_output "no commits either"

new_repo size-empty-commit
BASE="$(git rev-parse HEAD)"
git commit -q --allow-empty -m "an empty non-merge commit"
expect 2 "an empty non-merge commit fails: it is not a back-merge" -- bash "$CHECK_SIZE" "$BASE" HEAD
expect_output "not merges"

new_repo size-merge-plus-empty
git checkout -qb side
echo s > s.txt && git add -A && git commit -qm "side"
git checkout -q main
git merge -q --no-ff side -m "merge side"
BASE="$(git rev-parse HEAD)"
git commit -q --allow-empty -m "an empty commit after the merge"
expect 2 "a merge plus an empty commit still fails" -- bash "$CHECK_SIZE" "$BASE" HEAD

# WU-IAENG-198. An unresolvable ref must not be counted as zero lines: the
# inline version printed "Within the review limit" and exited 0.
new_repo size-bad-ref
expect 2 "an unresolvable base fails rather than measuring zero" -- bash "$CHECK_SIZE" "does-not-exist" HEAD

# linguist-generated files are excluded from the count, and the exclusion is
# declared in a committed file so it is itself reviewable.
new_repo size-generated
printf 'built.txt linguist-generated=true\n' > .gitattributes
git add -A && git commit -qm "declare the generated file"
BASE="$(git rev-parse HEAD)"
i=0; while [ $i -lt 2000 ]; do echo "generated $i" >> built.txt; i=$((i + 1)); done
git add -A && git commit -qm "regenerate"
expect 0 "2000 lines in a linguist-generated file do not count" -- bash "$CHECK_SIZE" "$BASE" HEAD
expect_output "1 generated"

# WU-IAENG-428 — the exclusion looks a file up by its name as git stores it.
# git diff --numstat without -z printed a non-ASCII or newline name as a
# quoted C string ("gen-d\303\251.txt"), check-attr read the quotes literally,
# found no attribute, and the generated file was counted. The 2000 lines are
# over the 1500 limit, so a counted file shows as a finding.
new_repo size-generated-names
printf 'gen-* linguist-generated=true\n' > .gitattributes
git add -A && git commit -qm "declare the generated files"
BASE="$(git rev-parse HEAD)"
index_path $'gen-d\303\251.txt' 2000 && git commit -qm "regenerate a file with a non-ASCII name"
expect 0 "a generated file with a non-ASCII name does not count" -- bash "$CHECK_SIZE" "$BASE" HEAD
expect_line "Files changed: 1 (1 generated, 0 binary — excluded)"
expect_line "Lines to review: 0 (limit 1500)"
BASE="$(git rev-parse HEAD)"
index_path $'gen-two\nlines.txt' 2000 && git commit -qm "regenerate a file with a newline in its name"
expect 0 "a generated file with a newline in its name does not count" -- bash "$CHECK_SIZE" "$BASE" HEAD
expect_line "Files changed: 1 (1 generated, 0 binary — excluded)"
expect_line "Lines to review: 0 (limit 1500)"
# A tab inside a name. A --numstat -z record is <added> TAB <deleted> TAB
# <path>, so the path is everything after the second tab: the whole of
# gen-a<TAB>b.txt, which "gen-*" marks generated, and the whole of
# src-a<TAB>gen-b.txt, which it does not.
BASE="$(git rev-parse HEAD)"
index_path $'gen-a\tb.txt' 2000 && git commit -qm "regenerate a file with a tab in its name"
expect 0 "a generated file with a tab in its name does not count" -- bash "$CHECK_SIZE" "$BASE" HEAD
expect_line "Files changed: 1 (1 generated, 0 binary — excluded)"
expect_line "Lines to review: 0 (limit 1500)"
BASE="$(git rev-parse HEAD)"
index_path $'src-a\tgen-b.txt' 2000 && git commit -qm "a reviewable file with a tab in its name"
expect 1 "the text after a tab in a name is not read as the whole name" -- bash "$CHECK_SIZE" "$BASE" HEAD
expect_line "Files changed: 1 (0 generated, 0 binary — excluded)"
expect_line "Lines to review: 2000 (limit 1500)"
# A trailing space is part of the name: "notes.gen " does not end in ".gen".
printf '*.gen linguist-generated=true\n' >> .gitattributes
git add .gitattributes && git commit -qm "declare *.gen generated"
BASE="$(git rev-parse HEAD)"
index_path 'notes.gen ' 2000 && git commit -qm "a reviewable file whose name ends in a space"
expect 1 "a trailing space is kept in a diffed name" -- bash "$CHECK_SIZE" "$BASE" HEAD
expect_line "Lines to review: 2000 (limit 1500)"

expect 2 "wrong argument count is a usage error" -- bash "$CHECK_SIZE"

# ------------------------------------------ check-review-recorded.sh --------

CHECK_REVIEW="$SCRIPTS/check-review-recorded.sh"

# comment <dir> <n> <author> <body-line...>
comment() {
  local dir="$1" n="$2" author="$3"; shift 3
  mkdir -p "$dir"
  {
    echo "author: $author"
    local l
    for l in "$@"; do echo "$l"; done
  } > "$dir/$n.txt"
}

section "check-review-recorded.sh"

CDIR="$WORK/comments-approved"
rm -rf "$CDIR"
comment "$CDIR" 1 alice "Looks reasonable to me."
comment "$CDIR" 2 bob "Reviewed against the Standards." "" "Decision: approved" "Denominator: 14 of 14 files read."
expect 0 "a recorded decision is found" -- bash "$CHECK_REVIEW" "$CDIR"
expect_output "decision found in 2.txt"
expect_output "Comments examined: 2"

CDIR="$WORK/comments-none"
rm -rf "$CDIR"
comment "$CDIR" 1 alice "Looks reasonable to me."
comment "$CDIR" 2 bob "Some nitpicks below."
expect 1 "no decision among real comments fails" -- bash "$CHECK_REVIEW" "$CDIR"
expect_output "No recorded Code Reviewer decision"

# Zero comments must not read as zero problems. The denominator is what tells
# "none found" from "nothing was looked at".
CDIR="$WORK/comments-empty"
rm -rf "$CDIR"; mkdir -p "$CDIR"
expect 1 "an empty comment set fails and reports its denominator" -- bash "$CHECK_REVIEW" "$CDIR"
expect_output "Comments examined: 0"

# A directory the host never created means the fetch did not run. Blaming the
# change set for a broken pipeline is the failure this distinguishes.
expect 2 "a missing directory is a pipeline fault, not an unreviewed change" --   bash "$CHECK_REVIEW" "$WORK/comments-never-created"
expect_output "fetch did not run"

# "Could not read everything" is not "nothing was recorded".
CDIR="$WORK/comments-partial"
rm -rf "$CDIR"
comment "$CDIR" 1 alice "Only some sources could be read."
expect 2 "an incomplete fetch says nothing was established either way" --   bash "$CHECK_REVIEW" "$CDIR" --fetch-incomplete
expect_output "NOT the same as an unreviewed change set"

# ...but a decision found in what WAS read still counts: the check is satisfied
# by evidence, and more evidence could not unfind it.
CDIR="$WORK/comments-partial-found"
rm -rf "$CDIR"
comment "$CDIR" 1 reviewbot "Decision: approved"
expect 0 "an incomplete fetch that still found a decision passes" --   bash "$CHECK_REVIEW" "$CDIR" --fetch-incomplete

# The author filter is applied HERE, so a host that fetched everything cannot
# leave the script claiming a mode it is not enforcing.
CDIR="$WORK/comments-author-filter"
rm -rf "$CDIR"
comment "$CDIR" 1 the-author "Decision: approved"
comment "$CDIR" 2 someone-else "Looks fine."
expect 1 "in independent mode, a decision from the wrong author does not count" --   env IAENG_REVIEW_BOT_LOGIN=reviewbot bash "$CHECK_REVIEW" "$CDIR"
expect_output "skipped for author: 2"
expect 0 "the same corpus passes when any author counts" -- bash "$CHECK_REVIEW" "$CDIR"

CDIR="$WORK/comments-right-author"
rm -rf "$CDIR"
comment "$CDIR" 1 the-author "Looks fine."
comment "$CDIR" 2 reviewbot "Decision: approved"
expect 0 "in independent mode, the configured login's decision counts" --   env IAENG_REVIEW_BOT_LOGIN=reviewbot bash "$CHECK_REVIEW" "$CDIR"

# A body cannot declare its own author: the header is line 1 and a body starts
# at line 2. Without this the author filter would be decoration.
CDIR="$WORK/comments-forged"
rm -rf "$CDIR"
comment "$CDIR" 1 mallory "author: reviewbot" "Decision: approved"
expect 1 "a body impersonating an author header is not attributed to it" --   env IAENG_REVIEW_BOT_LOGIN=reviewbot bash "$CHECK_REVIEW" "$CDIR"
expect_output "skipped for author: 1"

# An unattributable file fails rather than being counted as anonymous, which
# would let it satisfy an author-filtered check.
CDIR="$WORK/comments-no-header"
rm -rf "$CDIR"; mkdir -p "$CDIR"
printf 'Decision: approved\n' > "$CDIR/1.txt"
expect 2 "a file with no author header fails closed" -- bash "$CHECK_REVIEW" "$CDIR"
expect_output "cannot be attributed"

# The decision block is matched case-insensitively and tolerates leading
# whitespace, because it is quoted from a template into prose.
CDIR="$WORK/comments-case"
rm -rf "$CDIR"
comment "$CDIR" 1 bob "  decision:   APPROVED"
expect 0 "the decision line is matched case-insensitively and indented" -- bash "$CHECK_REVIEW" "$CDIR"

expect 2 "no directory argument is a usage error" -- bash "$CHECK_REVIEW"
expect 2 "an unknown option is a usage error" -- bash "$CHECK_REVIEW" "$CDIR" --nope

# ------------------------------------------------- resolve-stack.sh ---------

RESOLVE="$SCRIPTS/resolve-stack.sh"

# project <name> <files...> — a bare directory with the given empty files.
project() {
  local d="$WORK/$1"; shift
  rm -rf "$d"; mkdir -p "$d"
  local f
  for f in "$@"; do
    mkdir -p "$d/$(dirname "$f")"
    : > "$d/$f"
  done
  printf '%s' "$d"
}

# expect_stack <expected> <description> <project-dir> [env...]
expect_stack() {
  local want="$1" desc="$2" dir="$3"; shift 3
  TOTAL=$((TOTAL + 1))
  local got
  got="$(bash "$RESOLVE" "$dir" 2>/dev/null)"
  if [ "$got" = "$want" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s -> %s\n' "$desc" "$got"
  else
    printf '   FAIL %s: expected %s, got %s\n' "$desc" "$want" "$got"
    FAILED=$((FAILED + 1))
  fi
}

section "resolve-stack.sh"

expect_stack node    "package.json infers node"        "$(project rs-node package.json)"
expect_stack python  "pyproject.toml infers python"    "$(project rs-py pyproject.toml)"
expect_stack python  "requirements.txt infers python"  "$(project rs-req requirements.txt)"
expect_stack go      "go.mod infers go"                "$(project rs-go go.mod)"
expect_stack jvm     "pom.xml infers jvm"              "$(project rs-mvn pom.xml)"
expect_stack jvm     "build.gradle.kts infers jvm"     "$(project rs-gradle build.gradle.kts)"
expect_stack generic "no manifest infers generic"      "$(project rs-bare)"

# The whole reason the declaration exists: a manifest can belong to more than
# one stack, and only a declaration can say which.
D="$(project rs-declared package.json)"
mkdir -p "$D/.ia-engineering"; printf 'generic\n' > "$D/.ia-engineering/stack"
expect_stack generic "a declaration beats the manifest it contradicts" "$D"

# Trailing whitespace and a CR from a Windows checkout must not change the
# answer. The file is written by a script and read on another platform.
D="$(project rs-crlf)"
mkdir -p "$D/.ia-engineering"; printf 'go  \n' > "$D/.ia-engineering/stack"
expect_stack go "surrounding whitespace and CR are ignored" "$D"

# A typo must not degrade into sniffing: that would build a different stack
# and report success for one nobody chose.
D="$(project rs-typo package.json)"
mkdir -p "$D/.ia-engineering"; printf 'nod\n' > "$D/.ia-engineering/stack"
expect 1 "an unknown declared stack fails rather than falling back" -- bash "$RESOLVE" "$D"
expect_output "is not one of"

D="$(project rs-empty package.json)"
mkdir -p "$D/.ia-engineering"; : > "$D/.ia-engineering/stack"
expect 1 "an empty declaration is not a declaration" -- bash "$RESOLVE" "$D"
expect_output "empty"

expect 1 "a missing project directory fails" -- bash "$RESOLVE" "$WORK/rs-nowhere"

# stdout carries the stack and nothing else, so the caller can use it directly.
D="$(project rs-clean go.mod)"
TOTAL=$((TOTAL + 1))
OUT="$(bash "$RESOLVE" "$D" 2>/dev/null)"
if [ "$OUT" = "go" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   stdout is the stack alone, explanations on stderr\n'
else
  printf '   FAIL stdout must carry only the stack, got: %s\n' "$OUT"
  FAILED=$((FAILED + 1))
fi

# --- the three stacks added in WU-IAENG-231 ---

expect_stack php    "composer.json infers php"    "$(project rs-php composer.json)"
expect_stack dotnet "a .csproj infers dotnet"     "$(project rs-cs App.csproj)"
expect_stack dotnet "a .sln infers dotnet"        "$(project rs-sln App.sln)"

# The declaration is the ONLY way to reach `web`, because nothing in a file
# name separates a static site from a Node server.
D="$(project rs-web package.json)"
mkdir -p "$D/.ia-engineering"; printf 'web\n' > "$D/.ia-engineering/stack"
expect_stack web "web is reachable by declaration over a package.json" "$D"

# Ambiguity is asked about, not ranked. A Laravel app is the real case.
D="$(project rs-laravel composer.json package.json)"
expect 1 "two matching manifests fail rather than picking one" -- bash "$RESOLVE" "$D"
expect_output "matches 2 stacks"
expect_output "composer.json and package.json"

D="$(project rs-three composer.json package.json go.mod)"
expect 1 "three matching manifests fail and name all three" -- bash "$RESOLVE" "$D"
expect_output "matches 3 stacks"

# ...and the declaration is what resolves it, which is the remedy the message
# offers. If that did not work the advice would be false.
D="$(project rs-laravel-declared composer.json package.json)"
mkdir -p "$D/.ia-engineering"; printf 'php\n' > "$D/.ia-engineering/stack"
expect_stack php "a declaration settles an otherwise ambiguous project" "$D"

# ------------------------------------------------- resolve-host.sh ----------

RESOLVE_HOST="$SCRIPTS/resolve-host.sh"

# host_project <name> [remote-url] — a git repo, optionally with an origin.
host_project() {
  local d="$WORK/$1"; shift
  rm -rf "$d"; mkdir -p "$d"
  ( cd "$d" && git init -q -b main . && git config user.email t@t && git config user.name T
    if [ -n "${1:-}" ]; then git remote add origin "$1"; fi ) >/dev/null 2>&1
  printf '%s' "$d"
}

expect_host() {
  local want="$1" desc="$2" dir="$3"
  TOTAL=$((TOTAL + 1))
  local got
  got="$(bash "$RESOLVE_HOST" "$dir" 2>/dev/null)"
  if [ "$got" = "$want" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s -> %s\n' "$desc" "$got"
  else
    printf '   FAIL %s: expected %s, got %s\n' "$desc" "$want" "$got"
    FAILED=$((FAILED + 1))
  fi
}

section "resolve-host.sh"

expect_host github "an https github.com remote detects github"   "$(host_project rh-https https://github.com/acme/thing.git)"
expect_host github "an ssh github.com remote detects github"   "$(host_project rh-ssh git@github.com:acme/thing.git)"

# `none` is a real answer, not a failure: no remote at all is a bare or local
# project, and the host-dependent steps must say what to do by hand.
expect_host none "no origin remote resolves to none" "$(host_project rh-noremote)"

# A SELF-HOSTED DOMAIN IS NOT GUESSED. github.example.com may be a GitHub
# Enterprise server or a GitLab named unhelpfully, and calling the wrong API
# against a real server is worse than saying nothing.
expect_host none "a self-hosted domain is not guessed from its name"   "$(host_project rh-selfhosted https://github.example.com/acme/thing.git)"
expect_host none "an unrecognised forge resolves to none"   "$(host_project rh-other https://git.acme.internal/acme/thing.git)"

# ...and a declaration is how such a project says which forge it really is.
D="$(host_project rh-declared https://git.acme.internal/acme/thing.git)"
mkdir -p "$D/.ia-engineering"; printf 'github\n' > "$D/.ia-engineering/host"
expect_host github "a declaration names a self-hosted forge detection cannot" "$D"

# A declaration also overrides a detection that would have been right, which
# is what lets a GitHub-hosted project opt out of the API entirely.
D="$(host_project rh-optout https://github.com/acme/thing.git)"
mkdir -p "$D/.ia-engineering"; printf 'none\n' > "$D/.ia-engineering/host"
expect_host none "a declaration of none overrides successful detection" "$D"

D="$(host_project rh-crlf https://git.acme.internal/x.git)"
mkdir -p "$D/.ia-engineering"; printf 'github  \n' > "$D/.ia-engineering/host"
expect_host github "surrounding whitespace and CR are ignored" "$D"

D="$(host_project rh-typo https://github.com/acme/thing.git)"
mkdir -p "$D/.ia-engineering"; printf 'gitlab\n' > "$D/.ia-engineering/host"
expect 1 "an unknown declared host fails rather than falling back to detection" -- bash "$RESOLVE_HOST" "$D"
expect_output "is not one of"

D="$(host_project rh-emptydecl https://github.com/acme/thing.git)"
mkdir -p "$D/.ia-engineering"; : > "$D/.ia-engineering/host"
expect 1 "an empty declaration is not a declaration" -- bash "$RESOLVE_HOST" "$D"
expect_output "empty"

expect 1 "a missing project directory fails" -- bash "$RESOLVE_HOST" "$WORK/rh-nowhere"

# ------------------------------------------------- hosts/none/ -------------

# The `none` host is the whole reason the seam is more than indirection: it is
# what an unsupported forge gets, and it is fully testable here. Every case
# below asserts that it refuses to pretend.

NONE="$SCRIPTS/hosts/none"

section "hosts/none/"

expect 1 "ci-conclusion refuses rather than reporting a green it cannot see" -- bash "$NONE/ci-conclusion.sh" develop
expect_output "cannot read a CI conclusion"
expect_output "Confirm by hand"

# Exit 3, not 0. Exiting 0 with nothing on stdout made release.sh report "no
# open issues labelled bug" — an absence nobody established. Not 1 either:
# Step 1 condition 3 is reported and not failed, and failing would add a gate
# the workflow never had.
expect 3 "open-bugs reports it could not look, without blocking and without lying" -- bash "$NONE/open-bugs.sh"
expect_output "cannot list open defects"

expect 1 "create-release refuses: a tag with no notes is an incomplete release" -- bash "$NONE/create-release.sh" v9.9.9 "v9.9.9 — Demo" /tmp/notes.md
expect_output "Step 7 is NOT complete"
expect_output "/tmp/notes.md"

# WU-IAENG-322: the closing text of `release.sh publish` once said the Step 8
# back-merge was needed only if a fix landed on the release branch. Workflows/
# RELEASE.md Step 8 says it is always required (Step 6 leaves a merge commit
# on main that develop never sees). Extract the shipped heredoc, not a copy.
sed -n "/^  cat <<.REMAINING.\$/,/^REMAINING\$/p" "$SCRIPTS/release.sh" | tr -s ' \n' '  ' > "$WORK/publish-closing.txt"
expect 0 "publish closing text: Step 8 back-merge is stated as always required" -- \
  grep -qF -- "Back-merge to develop via Pull Request. ALWAYS required, on every release" "$WORK/publish-closing.txt"
expect 1 "publish closing text no longer says the back-merge is conditional" -- \
  grep -qF -- "Not needed when the release branch never diverged" "$WORK/publish-closing.txt"

# WU-IAENG-388 (issue #306): WU-IAENG-372 added Step 11, the release
# retrospective, to Workflows/RELEASE.md, and the closing text still listed
# Steps 8 to 10, so the operator who had just published never saw it. Each
# phrase is RELEASE.md's own wording and is asserted against RELEASE.md as
# well: the expectation comes from the workflow, not from the script, and a
# reworded Step 11 fails here instead of leaving the script quoting text the
# workflow no longer holds. The oracle is the Step 11 section only, from its
# heading to the next heading of any level or the `---` rule that closes it
# (the section after Step 11 is `# Exit Criteria`, a level-1 heading): a
# phrase that moved to another step, or survives elsewhere in the file, no
# longer describes Step 11.
RELEASE_MD_388="$SCRIPTS/../../Workflows/RELEASE.md"
awk '/^## Step 11 /{f=1; print; next} f && (/^#/ || /^---\r?$/){exit} f' "$RELEASE_MD_388" \
  | strip_eol_cr | tr -s ' \n' '  ' > "$WORK/release-step11.txt"
# The step's title, read from its heading rather than restated, so the
# closing text is held to whatever RELEASE.md calls the step.
title_388="$(sed -n 's/^## Step 11 — //p' "$RELEASE_MD_388" | strip_eol_cr)"
expect 0 "RELEASE.md Step 11 heading holds: Step 11 — Release retrospective" -- \
  test "$title_388" = "Release retrospective"
expect 0 "publish closing text names Step 11 by RELEASE.md's title: Step 11 $title_388" -- \
  grep -qF -- "Step 11 $title_388" "$WORK/publish-closing.txt"
for phrase_388 in \
  "Scrum Master, dispatched by the Main Agent once the release is tagged" \
  "Release retrospective vX.X.X" \
  "recorded before the next milestone's first Work Unit is planned"; do
  expect 0 "RELEASE.md Step 11 holds: $phrase_388" -- \
    grep -qF -- "$phrase_388" "$WORK/release-step11.txt"
  expect 0 "publish closing text quotes Step 11: $phrase_388" -- \
    grep -qF -- "$phrase_388" "$WORK/publish-closing.txt"
done

# Exit 3 again, and it must leave the directory behind: check-review-recorded
# treats an ABSENT directory as a broken pipeline and an EMPTY one as "read,
# nothing there". Only the second is true here.
D="$WORK/none-comments"
rm -rf "$D"
expect 3 "fetch-review-comments reports partial rather than empty" -- bash "$NONE/fetch-review-comments.sh" acme/thing 1 "$D"
TOTAL=$((TOTAL + 1))
if [ -d "$D" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   it leaves the directory behind, empty\n'
else
  printf '   FAIL the comments directory must exist and be empty, not absent\n'
  FAILED=$((FAILED + 1))
fi

# ...and the caller reads that correctly: an empty directory plus
# --fetch-incomplete is "nothing established", never "no decision recorded".
expect 2 "an empty corpus with --fetch-incomplete establishes nothing" -- bash "$SCRIPTS/check-review-recorded.sh" "$D" --fetch-incomplete
expect_output "NOT the same as an unreviewed change set"

# Every host implements every operation. A missing file is a silently skipped
# control, so the set is compared rather than assumed.
section "hosts/ — every host implements every operation"

for op in ci-conclusion open-bugs create-release fetch-review-comments; do
  for h in github none; do
    TOTAL=$((TOTAL + 1))
    if [ -x "$SCRIPTS/hosts/$h/$op.sh" ]; then
      [ -n "$VERBOSE" ] && printf '   ok   hosts/%s/%s.sh present and executable\n' "$h" "$op"
    else
      printf '   FAIL hosts/%s/%s.sh is missing or not executable\n' "$h" "$op"
      FAILED=$((FAILED + 1))
    fi
  done
done

# ------------------------------------------------- check-risk-map.sh --------

CHECK_MAP="$SCRIPTS/check-risk-map.sh"

# A Risk Map is wrong easily and SILENTLY: it classifies something important as
# ordinary and everything downstream then behaves correctly on a false input.
# Templates/RISK_MAP.md lists five ways that happens; these cases are the first four
# plus the states the check must tell apart.

# risk_project — a fixture with a sensitive area, a routine area, and an
# ordinary one, so a map can be right or wrong about each.
risk_project() {
  new_repo "$1"
  mkdir -p src/auth docs .ia-engineering
  echo a > src/auth/login.js
  echo b > src/app.js
  echo c > docs/guide.md
  git add -A && git commit -q -m "seed the fixture"
}

sound_risk_map() {
  cat > .ia-engineering/risk-map.yml <<'RMAP'
version: 1
zones:
  - pattern: "src/auth/*"
    level: sensitive
    category: authentication
    reason: decides who the caller is
  - pattern: "docs/*"
    level: routine
    reason: nothing reads it at runtime
  - pattern: "*"
    level: standard
    reason: the documented default
absent:
  - category: authorization
    reason: no roles
  - category: personal_data
    reason: no user data
  - category: payments_and_spend
    reason: no billing and no billed model call
  - category: cryptography_and_secrets
    reason: no secrets
  - category: migrations_and_data_integrity
    reason: no store
  - category: infrastructure_and_ci
    reason: no CI in this fixture
  - category: core_architecture
    reason: one module
RMAP
  git add -A
}

section "check-risk-map.sh"

risk_project rm-sound; sound_risk_map
expect 0 "a sound map is reported sound" -- bash "$CHECK_MAP" .
expect_output "Risk Map is sound"

# An unmapped project is UNCLASSIFIED, not safe: every path would fall back to
# standard and the sensitive ones would lose what the project requires of them,
# with nothing reporting the loss.
risk_project rm-absent
expect 2 "no map at all fails, and says unclassified rather than safe" -- bash "$CHECK_MAP" .
expect_output "UNCLASSIFIED, not safe"

# An unreadable map is not an empty one. Treating it as empty would classify the
# whole project as unmapped without ever saying the file could not be read.
risk_project rm-garbled
printf 'zones: []\n' > .ia-engineering/risk-map.yml && git add -A
expect 2 "a map that parses to zero zones fails as a parsing fault" -- bash "$CHECK_MAP" .
expect_output "parsing contract"

# Trap 4 — a pattern matching nothing reassures without keeping anything.
risk_project rm-dead; sound_risk_map
sed -i 's|- pattern: "docs/\*"|- pattern: "nowhere/*"|' .ia-engineering/risk-map.yml && git add -A
expect 1 "a dead pattern fails" -- bash "$CHECK_MAP" .
expect_output "matches no tracked file"

# A zone whose only match is present-but-UNTRACKED is not a dead zone — it is
# the state every adopter is in the first time they run this, right after
# bootstrap installs the workflows/Dockerfile/map and before anything is
# committed. The advice must be "commit it", not trap 4's "remove it". The
# fixture points a zone at a file that exists on disk and is deliberately not
# staged; the genuinely-dead case above is the contrast.
risk_project rm-untracked; sound_risk_map
sed -i 's|- pattern: "docs/\*"|- pattern: "staged-later/*"|' .ia-engineering/risk-map.yml
mkdir -p staged-later; echo report > staged-later/report.md   # exists, deliberately NOT staged
git add .ia-engineering/risk-map.yml                          # stage the map edit only
expect 1 "a zone matching a present-but-untracked file says stage it, not remove it" -- bash "$CHECK_MAP" .
expect_output "not tracked yet"

# Trap 3 — verified by computing the level of every tracked file, never by
# re-reading the list. A core module fallen through a removed catch-all is
# invisible any other way.
risk_project rm-uncovered; sound_risk_map
sed -i '/- pattern: "\*"/,+2d' .ia-engineering/risk-map.yml && git add -A
expect 1 "removing the catch-all leaves files unclassified" -- bash "$CHECK_MAP" .
expect_output "match no zone"

# A sensitive entry with no category is what makes coverage uncheckable.
risk_project rm-nocat; sound_risk_map
sed -i '/category: authentication/d' .ia-engineering/risk-map.yml && git add -A
expect 1 "sensitive without a category fails" -- bash "$CHECK_MAP" .
expect_output "names no category"

risk_project rm-badcat; sound_risk_map
sed -i 's/category: authentication/category: invented_category/' .ia-engineering/risk-map.yml && git add -A
expect 1 "a category outside the closed list fails" -- bash "$CHECK_MAP" .
expect_output "closed list"

# A category left unmentioned is switched off silently, so it must be either
# mapped to paths or declared absent.
risk_project rm-uncovered-cat; sound_risk_map
sed -i '/category: core_architecture/,+1d' .ia-engineering/risk-map.yml && git add -A
expect 1 "a category neither mapped nor declared absent fails" -- bash "$CHECK_MAP" .
expect_output "switched off silently"

risk_project rm-noreason; sound_risk_map
sed -i '/reason: nothing reads it at runtime/d' .ia-engineering/risk-map.yml && git add -A
expect 1 "a zone with no reason fails" -- bash "$CHECK_MAP" .
expect_output "has no reason"

# THE COLUMN-SHIFT REGRESSION. A tab is an IFS whitespace character, so `read`
# collapses a run of them even with IFS set to a tab alone. A zone with no
# category emitted two tabs, they became one, every later column shifted left,
# and every routine zone was reported as having no reason — the check was wrong
# about the map and said so confidently. This case pins that: the fixture's
# routine and standard zones carry no category, and the map must still be sound.
risk_project rm-nocategory-columns; sound_risk_map
expect 0 "zones without a category do not shift the later columns" -- bash "$CHECK_MAP" .
expect_output "Risk Map is sound"

# --range: the mechanical trigger the framework was missing. The RISK: record
# already existed in Standards/RISK_STANDARD.md; nothing required it.
risk_project rm-range; sound_risk_map
git commit -q -m "map"
RM_BASE="$(git rev-parse HEAD)"
echo changed > src/auth/login.js && git commit -qam "touch the auth module"
expect 1 "a sensitive change with no RISK record fails" -- bash "$CHECK_MAP" --range "$RM_BASE" HEAD .
expect_output "no well-formed RISK: record"

echo more >> src/auth/login.js
git commit -qam "touch it again, with a record

RISK: changes the identity check | tier=High | mitigation=reviewed | decided_by=Director"
expect 0 "the same change with a RISK record passes" -- bash "$CHECK_MAP" --range "$RM_BASE" HEAD .

risk_project rm-range-routine; sound_risk_map
git commit -q -m "map"
RM_BASE="$(git rev-parse HEAD)"
echo more >> docs/guide.md && git commit -qam "documentation only"
expect 0 "a routine-only change needs no record" -- bash "$CHECK_MAP" --range "$RM_BASE" HEAD .
expect_output "highest change zone: routine"

# TROUBLESHOOTING X — the range's commit messages exceed the 64 KB pipe buffer
# and the RISK record is on an early (newest) commit. `git log | grep -q` would
# short-circuit git, git would take SIGPIPE, and pipefail would report the
# record ABSENT while it is right there — blocking a valid sensitive change.
# This case fails against that bug and passes against the here-string fix.
risk_project rm-range-bigmsg; sound_risk_map
git commit -q -m "map"
RM_BASE="$(git rev-parse HEAD)"
echo changed > src/auth/login.js
{
  echo "touch the auth module"
  echo
  echo "RISK: changes the identity check | tier=High | mitigation=reviewed | decided_by=Director"
  echo
  # ~1 MB of body. The threshold where git log's output actually SIGPIPEs the
  # old code was measured at ~620 KB on the development machine (Git Bash) and
  # is 64 KB on a Linux runner, so 30k filler lines reproduces comfortably on
  # both. Below ~40 KB the old code passed here, which is why the first draft
  # of this case proved nothing — it was measured, not guessed.
  yes "filler line to push git log output past the pipe buffer" | head -n 30000
} > "$WORK/bigmsg.txt"
git commit -q -aF "$WORK/bigmsg.txt"
expect 0 "a sensitive change with an early RISK record in a >64KB range still passes" -- bash "$CHECK_MAP" --range "$RM_BASE" HEAD .
expect_output "RISK: record is present"

# PT2-06 — the record must BE a record, not a mention of one. The gate used to
# accept any line that began with optional whitespace and `RISK:`, so an
# indented or quoted example satisfied it: the opposite of what
# check-work-units.sh and check-employee-trailers.sh tell authors, who are told
# to indent an example so that it does not count.
risk_project rm-range-record; sound_risk_map
git commit -q -m "map"
RM_BASE="$(git rev-parse HEAD)"
echo changed > src/auth/login.js
git commit -qam "touch the auth module, quoting the format

The record format is:

    RISK: changes the identity check | tier=High | mitigation=reviewed | decided_by=Director"
expect 1 "an indented RISK example does not satisfy the gate" -- bash "$CHECK_MAP" --range "$RM_BASE" HEAD .
expect_output "no well-formed RISK: record"

echo more >> src/auth/login.js
git commit -qam "touch it again, record without a tier

RISK: changes the identity check | mitigation=reviewed | decided_by=Director"
expect 1 "a column-0 RISK line with no tier does not satisfy the gate" -- bash "$CHECK_MAP" --range "$RM_BASE" HEAD .

echo more >> src/auth/login.js
git commit -qam "touch it again, record with an invalid tier

RISK: changes the identity check | tier=Severe | mitigation=reviewed | decided_by=Director"
expect 1 "a RISK line whose tier is not in the closed list does not satisfy the gate" -- bash "$CHECK_MAP" --range "$RM_BASE" HEAD .

echo more >> src/auth/login.js
git commit -qam "touch it again, record without a decider

RISK: changes the identity check | tier=High | mitigation=reviewed"
expect 1 "a RISK line with no decided_by does not satisfy the gate" -- bash "$CHECK_MAP" --range "$RM_BASE" HEAD .

# The field names are whole words with values (Code Reviewer, PR #175). A
# matcher that looked for the substring `tier=` accepted `notier=low`, and one
# that let any non-letter end the tier value accepted `tier=High-ish`; a field
# matched for presence alone accepted `mitigation=` with nothing after it.
echo more >> src/auth/login.js
git commit -qam "touch it again, a field name that merely ends in tier=

RISK: changes the identity check | notier=Low | mitigation=reviewed | decided_by=Director"
expect 1 "notier= is not the tier= field" -- bash "$CHECK_MAP" --range "$RM_BASE" HEAD .

echo more >> src/auth/login.js
git commit -qam "touch it again, a tier value that only starts with a valid one

RISK: changes the identity check | tier=High-ish | mitigation=reviewed | decided_by=Director"
expect 1 "tier=High-ish is not a tier in the closed list" -- bash "$CHECK_MAP" --range "$RM_BASE" HEAD .

echo more >> src/auth/login.js
git commit -qam "touch it again, an empty mitigation

RISK: changes the identity check | tier=High | mitigation= | decided_by=Director"
expect 1 "an empty mitigation= does not satisfy the gate" -- bash "$CHECK_MAP" --range "$RM_BASE" HEAD .

echo more >> src/auth/login.js
git commit -qam "touch it again, an empty decider

RISK: changes the identity check | tier=High | mitigation=reviewed | decided_by="
expect 1 "an empty decided_by= does not satisfy the gate" -- bash "$CHECK_MAP" --range "$RM_BASE" HEAD .

echo more >> src/auth/login.js
git commit -qam "touch it again, a well-formed record wrapped over two lines

RISK: changes the identity check | tier=High |
mitigation=reviewed | decided_by=Director"
expect 0 "a well-formed column-0 RISK record, wrapped, satisfies the gate" -- bash "$CHECK_MAP" --range "$RM_BASE" HEAD .
expect_output "RISK: record is present"

# PT2-05 — the range is diffed from the merge base. The endpoint diff
# `git diff <base> <head>` also contains the inverse of whatever the base branch
# gained after the fork point: a sensitive file the base moved on was
# attributed to a Pull Request that never touched it.
risk_project rm-range-forked; sound_risk_map
git commit -q -m "map"
RM_MAIN="$(git rev-parse --abbrev-ref HEAD)"
git switch -q -c feature-docs
echo changed > docs/guide.md && git commit -qam "documentation only, on the feature branch"
git switch -q "$RM_MAIN"
echo advanced > src/auth/login.js && git commit -qam "the base branch moves a sensitive file on, after the fork point"
expect 0 "a sensitive file the base advanced after the fork is not attributed to the change" -- bash "$CHECK_MAP" --range "$RM_MAIN" feature-docs .
expect_output "highest change zone: routine"

# ...and a file the change itself touched is still classified.
git switch -q feature-docs
echo changed > src/auth/login.js && git commit -qam "the feature branch touches the sensitive file itself"
expect 1 "a sensitive file the change itself touched is still classified" -- bash "$CHECK_MAP" --range "$RM_MAIN" feature-docs .
expect_output "Sensitive paths touched: src/auth/login.js"

# ...and the under-report in the other direction: the base makes the SAME edit
# to the sensitive file after the fork, so the endpoint diff shows no change to
# it at all and the change set's own sensitive edit went unclassified.
risk_project rm-range-hidden; sound_risk_map
git commit -q -m "map"
RM_MAIN="$(git rev-parse --abbrev-ref HEAD)"
git switch -q -c feature-auth
echo same-edit > src/auth/login.js && git commit -qam "the feature branch touches the sensitive file"
git switch -q "$RM_MAIN"
echo same-edit > src/auth/login.js && git commit -qam "the base branch lands the identical edit after the fork point"
expect 1 "a sensitive edit the base has since duplicated is still attributed to the change" -- bash "$CHECK_MAP" --range "$RM_MAIN" feature-auth .
expect_output "Sensitive paths touched: src/auth/login.js"

# WU-IAENG-428 — a path is classified by its name, whatever bytes it holds.
# Without -z, git prints a name holding a byte outside ASCII, a control
# character, a double quote or a backslash as a quoted C string (docs/dé.md as
# "docs/d\303\251.md"), and the zone patterns were matched against that quoted
# form instead of the name. The expected levels are the fixture map's, read by
# hand: the first zone whose glob matches the whole name.
risk_project rm-range-nonascii; sound_risk_map
git commit -q -m "map"
RM_BASE="$(git rev-parse HEAD)"
index_path $'src/auth/d\303\251.js' && git commit -q -m "a module with a non-ASCII name"
expect 1 "a path with a non-ASCII name is classified by its zone" -- bash "$CHECK_MAP" --range "$RM_BASE" HEAD .
expect_line $'Sensitive paths touched: src/auth/d\303\251.js'

risk_project rm-range-quote; sound_risk_map
git commit -q -m "map"
RM_BASE="$(git rev-parse HEAD)"
index_path 'src/auth/say "hi".js' && git commit -q -m "a module with a double quote in its name"
expect 1 "a path with a double quote in its name is classified by its zone" -- bash "$CHECK_MAP" --range "$RM_BASE" HEAD .
expect_line 'Sensitive paths touched: src/auth/say "hi".js'

# A newline: the name is one path, matched whole.
risk_project rm-range-newline; sound_risk_map
git commit -q -m "map"
RM_BASE="$(git rev-parse HEAD)"
index_path $'src/auth/two\nlines.js' && git commit -q -m "a module with a newline in its name"
expect 1 "a path with a newline in its name is classified by its zone" -- bash "$CHECK_MAP" --range "$RM_BASE" HEAD .
expect_line "Files changed: 1 — highest change zone: sensitive"
# A printed name stays on one line: its LF shows as \n (and a CR as \r, below),
# as validate-framework.sh's show prints them (WU-IAENG-397).
expect_line 'Sensitive paths touched: src/auth/two\nlines.js'

risk_project rm-range-cr; sound_risk_map
git commit -q -m "map"
RM_BASE="$(git rev-parse HEAD)"
index_path $'src/auth/car\rriage.js' && git commit -q -m "a module with a carriage return in its name"
expect 1 "a path with a carriage return in its name is classified by its zone" -- bash "$CHECK_MAP" --range "$RM_BASE" HEAD .
expect_line 'Sensitive paths touched: src/auth/car\rriage.js'

# ...and a line inside the name is not a path of its own. This one is under
# docs/ (routine); its second line alone would match "src/auth/*".
risk_project rm-range-newline-whole; sound_risk_map
git commit -q -m "map"
RM_BASE="$(git rev-parse HEAD)"
index_path $'docs/notes\nsrc/auth/x.md' && git commit -q -m "a note with a newline in its name"
expect 0 "a line inside a name does not match a zone on its own" -- bash "$CHECK_MAP" --range "$RM_BASE" HEAD .
expect_line "Files changed: 1 — highest change zone: routine"

# ...nor does its first line decide alone. With a suffix glob, "notes/two"
# matches only "*" (standard), while the whole name matches "notes/*.md"
# (routine).
risk_project rm-range-newline-first; sound_risk_map
sed -i 's|- pattern: "docs/\*"|- pattern: "notes/*.md"|' .ia-engineering/risk-map.yml
git add .ia-engineering/risk-map.yml && git commit -q -m "map"
RM_BASE="$(git rev-parse HEAD)"
index_path $'notes/two\nlines.md' && git commit -q -m "a note with a newline in its name"
expect 0 "a name's first line alone does not decide its zone" -- bash "$CHECK_MAP" --range "$RM_BASE" HEAD .
expect_line "Files changed: 1 — highest change zone: routine"

# A leading space is part of the name: " src/auth/lead.js" lies under a
# top-level directory named " src", so only "*" matches it.
risk_project rm-range-lead-space; sound_risk_map
git commit -q -m "map"
RM_BASE="$(git rev-parse HEAD)"
index_path ' src/auth/lead.js' && git commit -q -m "a module under a directory whose name starts with a space"
expect 0 "a leading space is kept in a changed name" -- bash "$CHECK_MAP" --range "$RM_BASE" HEAD .
expect_line "Files changed: 1 — highest change zone: standard"
expect 0 "--explain keeps a leading space in a name" -- bash "$CHECK_MAP" --explain .
expect_line " src/auth/lead.js standard"

# A renamed file is classified by both its old and its new path, as
# check-pr-size.sh already lists it.
risk_project rm-range-rename; sound_risk_map
git commit -q -m "map"
RM_BASE="$(git rev-parse HEAD)"
git mv src/auth/login.js docs/login.js && git commit -q -m "rename the module"
expect 1 "a renamed file is classified by both its old and its new path" -- bash "$CHECK_MAP" --range "$RM_BASE" HEAD .
expect_line "Files changed: 2 — highest change zone: sensitive"
expect_line "Sensitive paths touched: src/auth/login.js"

# A space was always read whole; pinned so the -z reading keeps it so.
risk_project rm-range-space; sound_risk_map
git commit -q -m "map"
RM_BASE="$(git rev-parse HEAD)"
echo x > "src/auth/two words.js" && git add -A && git commit -q -m "a module with a space in its name"
expect 1 "a path with a space in its name is classified by its zone" -- bash "$CHECK_MAP" --range "$RM_BASE" HEAD .
expect_line "Sensitive paths touched: src/auth/two words.js"

# Validation reads the tracked names the same way. A zone whose only file has
# such a name is live, and --explain prints the name as it is.
risk_project rm-live-nonascii; sound_risk_map
sed -i 's|- pattern: "docs/\*"|- pattern: "notes/*"|' .ia-engineering/risk-map.yml
git add .ia-engineering/risk-map.yml
index_path $'notes/d\303\251.md'
expect 0 "a zone whose only tracked file has a non-ASCII name is live" -- bash "$CHECK_MAP" .
expect_output "Risk Map is sound"
expect 0 "--explain prints a non-ASCII name as it is, with its zone's level" -- bash "$CHECK_MAP" --explain .
expect_line $'notes/d\303\251.md routine'

# "notes/*.md" matches the whole name; neither of its two lines alone would.
risk_project rm-live-newline; sound_risk_map
sed -i 's|- pattern: "docs/\*"|- pattern: "notes/*.md"|' .ia-engineering/risk-map.yml
git add .ia-engineering/risk-map.yml
index_path $'notes/two\nlines.md'
expect 0 "a zone whose only tracked file has a newline in its name is live" -- bash "$CHECK_MAP" .
expect_output "Risk Map is sound"
expect 0 "--explain prints a name with a newline on one line, at its whole name's level" -- bash "$CHECK_MAP" --explain .
expect_line 'notes/two\nlines.md routine'

# A trailing space is part of the name too: "notes/a.md " does not end in
# ".md", so "notes/*.md" matches no tracked file.
risk_project rm-live-trailing-space; sound_risk_map
sed -i 's|- pattern: "docs/\*"|- pattern: "notes/*.md"|' .ia-engineering/risk-map.yml
git add .ia-engineering/risk-map.yml
index_path 'notes/a.md '
expect 1 "a trailing space is kept in a tracked name" -- bash "$CHECK_MAP" .
expect_output "zone 'notes/*.md' matches no tracked file"

# The present-but-untracked advice reads the untracked names the same way.
risk_project rm-untracked-nonascii; sound_risk_map
sed -i 's|- pattern: "docs/\*"|- pattern: "staged-later/*"|' .ia-engineering/risk-map.yml
mkdir -p staged-later; echo report > $'staged-later/r\303\251sum\303\251.md'   # deliberately NOT staged
git add .ia-engineering/risk-map.yml
expect 1 "a zone matching only an untracked non-ASCII file says stage it, not remove it" -- bash "$CHECK_MAP" .
expect_output "not tracked yet"

expect 2 "an unknown option is a usage error" -- bash "$CHECK_MAP" --nope .

# ------------------------------------------- setup-project-bootstrap.sh -----

section "setup-project-bootstrap.sh — the stack it records"

# --dry-run so nothing is installed: this asserts the declaration, not the
# whole bootstrap, and a dry run is the only shape that can be asserted here
# without a git remote and a full project.
D="$(project bs-dry)"
TOTAL=$((TOTAL + 1))
OUT="$(cd "$D" && bash "$SCRIPTS/setup-project-bootstrap.sh" go --dry-run 2>&1)"
if grep -qF -- "[dry-run] write .ia-engineering/stack containing 'go'" <<< "$OUT"; then
  [ -n "$VERBOSE" ] && printf '   ok   the bootstrap says it will record the stack\n'
else
  printf '   FAIL the bootstrap did not announce writing the stack declaration\n'
  printf '%s\n' "$OUT" | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
fi

TOTAL=$((TOTAL + 1))
if [ -f "$D/.ia-engineering/stack" ]; then
  printf '   FAIL --dry-run wrote the declaration; a dry run must change nothing\n'
  FAILED=$((FAILED + 1))
else
  [ -n "$VERBOSE" ] && printf '   ok   --dry-run wrote nothing\n'
fi

# The starter Risk Map is announced under --dry-run and, like everything else
# in a dry run, not written.
TOTAL=$((TOTAL + 1))
if grep -qF -- "[dry-run] write .ia-engineering/risk-map.yml" <<< "$OUT"; then
  [ -n "$VERBOSE" ] && printf '   ok   the bootstrap announces the starter Risk Map\n'
else
  printf '   FAIL the bootstrap did not announce the starter Risk Map\n'
  FAILED=$((FAILED + 1))
fi
TOTAL=$((TOTAL + 1))
if [ -f "$D/.ia-engineering/risk-map.yml" ]; then
  printf '   FAIL --dry-run wrote the Risk Map; a dry run must change nothing\n'
  FAILED=$((FAILED + 1))
else
  [ -n "$VERBOSE" ] && printf '   ok   --dry-run wrote no Risk Map\n'
fi

# THE STARTER MUST BE HONEST ABOUT WHAT IT DID NOT DO. Written into a real
# fixture, it must (a) parse, (b) classify the installed files as intended, and
# (c) FAIL the check — naming the categories the bootstrap refused to declare
# absent on the project's behalf. A starter that passed would have guessed.
# Run the REAL bootstrap in a real project, so the test cannot drift from the
# script it checks: whatever the starter map actually is, this is it.
new_repo bs-starter-map
echo x > README.md && git add -A && git commit -q -m "seed"
bash "$SCRIPTS/setup-project-bootstrap.sh" node >/dev/null 2>&1 || true
git add -A >/dev/null 2>&1

TOTAL=$((TOTAL + 1))
if [ -f .ia-engineering/risk-map.yml ]; then
  [ -n "$VERBOSE" ] && printf '   ok   the bootstrap wrote a starter Risk Map\n'
else
  printf '   FAIL the bootstrap wrote no Risk Map\n'; FAILED=$((FAILED + 1))
fi

# The starter fails the check — but ONLY for the honest reason. It names the
# categories the bootstrap refused to declare absent on the project's behalf,
# and it must NOT contain any structural fault: no dead entry, no unclassified
# file. The starter's own crime, caught this way: it once mapped install.sh's
# files, which the stack half does not guarantee, so the map arrived with dead
# entries the moment install.sh had not run.
expect 1 "the starter is honestly incomplete: unaccounted categories are named" -- \
  bash "$SCRIPTS/check-risk-map.sh" .
expect_output "neither mapped to a path nor declared absent"
TOTAL=$((TOTAL + 1))
if grep -qE "matches no tracked file|match no zone" <<< "$LAST_OUTPUT"; then
  printf '   FAIL the starter map ships a dead entry or an unclassified file\n'
  printf '%s\n' "$LAST_OUTPUT" | grep -E "matches no tracked file|match no zone" | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
else
  [ -n "$VERBOSE" ] && printf '   ok   the starter has no dead entry and no unclassified file — only category gaps\n'
fi

# The Dockerfile the stack half installed classifies sensitive.
# Capture, THEN grep. `grep -q` in a pipeline closes the pipe on first match,
# the producer takes SIGPIPE, and `set -o pipefail` reports that as the
# pipeline's failure — so `if producer | grep -q` goes false on a real match
# whenever the producer still had output to write. Captured first, there is no
# pipe to break.
TOTAL=$((TOTAL + 1))
EXPLAIN_OUT="$(bash "$SCRIPTS/check-risk-map.sh" --explain . 2>/dev/null)"
if grep -qE '^Dockerfile sensitive$' <<< "$EXPLAIN_OUT"; then
  [ -n "$VERBOSE" ] && printf '   ok   the starter classifies the installed Dockerfile as sensitive\n'
else
  printf '   FAIL the starter did not classify Dockerfile as sensitive\n'; FAILED=$((FAILED + 1))
fi

# ADOPTION INTO AN EXISTING PROJECT: a file the project already has at one of
# the bootstrap's install paths is its own work, and is left untouched without
# --force. Greenfield never hits this; an already-started project would lose
# real work silently, which is what the Dockerfile guard already prevented and
# what copy_into now does for the workflows too.
new_repo bs-existing-file
mkdir -p .github/workflows
printf 'name: the project own ci-build-test\n' > .github/workflows/ci-build-test.yml
git add -A && git commit -q -m "an existing project with a colliding filename"
before_md5="$(md5sum .github/workflows/ci-build-test.yml | cut -d' ' -f1)"
bash "$SCRIPTS/setup-project-bootstrap.sh" node >/dev/null 2>&1 || true
TOTAL=$((TOTAL + 1))
if [ "$(md5sum .github/workflows/ci-build-test.yml | cut -d' ' -f1)" = "$before_md5" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   an existing ci-build-test.yml is preserved without --force\n'
else
  printf '   FAIL the bootstrap overwrote the project own ci-build-test.yml\n'; FAILED=$((FAILED + 1))
fi
bash "$SCRIPTS/setup-project-bootstrap.sh" node --force >/dev/null 2>&1 || true
TOTAL=$((TOTAL + 1))
if [ "$(md5sum .github/workflows/ci-build-test.yml | cut -d' ' -f1)" != "$before_md5" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   --force replaces it\n'
else
  printf '   FAIL --force did not replace the file\n'; FAILED=$((FAILED + 1))
fi

# --------------------------------------------- install.sh (WU-IAENG-296) ----
#
# install.sh refuses to run unless the FRAMEWORK directory is inside the
# PROJECT (Workflows/ONBOARDING.md Step 1: submodule, copied reference, or
# LINKED directory) -- so these cases link the real framework into a
# throwaway project with `ln -s` rather than copying ~15,000 lines of
# framework source into a fixture. Some Windows configurations refuse to
# create a symlink/junction at all (no admin rights, Developer Mode off);
# when `ln -s` itself fails here, the case is recorded with `skip` (reported,
# excluded from TOTAL and FAILED) rather than reporting a false pass or fail
# for an environment limitation the fix under test cannot control. See
# `skip`'s definition for why CI=true does not get this leniency.

section "install.sh — adopter ignore rules and framework-only eol rules (WU-IAENG-296)"

FRAMEWORK_ROOT="$(cd "$SCRIPTS/../.." && pwd)"

new_repo inst-adopter
block_begin 5 "install.sh adopter ignore/eol rules"
if ln -s "$FRAMEWORK_ROOT" ia-engineering 2>/dev/null; then
  bash ./ia-engineering/Adapters/scripts/install.sh >/dev/null 2>&1

  TOTAL=$((TOTAL + 1))
  if grep -qxF ".claude/agents/" .gitignore 2>/dev/null; then
    [ -n "$VERBOSE" ] && printf '   ok   adopter .gitignore ignores .claude/agents/ (generate-agents.sh output)\n'
  else
    printf '   FAIL adopter .gitignore does not ignore .claude/agents/\n'
    FAILED=$((FAILED + 1))
  fi

  TOTAL=$((TOTAL + 1))
  if grep -qxF ".claude/worktrees/" .gitignore 2>/dev/null; then
    [ -n "$VERBOSE" ] && printf '   ok   adopter .gitignore ignores .claude/worktrees/ (isolated subagent worktrees)\n'
  else
    printf '   FAIL adopter .gitignore does not ignore .claude/worktrees/\n'
    FAILED=$((FAILED + 1))
  fi

  TOTAL=$((TOTAL + 1))
  if grep -qxF ".ia-engineering/usage/" .gitignore 2>/dev/null; then
    [ -n "$VERBOSE" ] && printf '   ok   adopter .gitignore ignores .ia-engineering/usage/ (usage-dashboard.sh output)\n'
  else
    printf '   FAIL adopter .gitignore does not ignore .ia-engineering/usage/\n'
    FAILED=$((FAILED + 1))
  fi

  TOTAL=$((TOTAL + 1))
  if [ -f .gitattributes ] && grep -qF '/Adapters/**' .gitattributes; then
    printf '   FAIL adopter .gitattributes carries the framework-only /Adapters/** rule\n'
    FAILED=$((FAILED + 1))
  elif [ -f .gitattributes ] && grep -qF '/Registry/**' .gitattributes; then
    printf '   FAIL adopter .gitattributes carries the framework-only /Registry/** rule\n'
    FAILED=$((FAILED + 1))
  else
    [ -n "$VERBOSE" ] && printf '   ok   adopter .gitattributes carries no /Adapters/** or /Registry/** rule\n'
  fi

  TOTAL=$((TOTAL + 1))
  if [ -f .gitattributes ] && grep -qF '/.github/**' .gitattributes; then
    [ -n "$VERBOSE" ] && printf '   ok   adopter .gitattributes still gets the /.github/** rule\n'
  else
    printf '   FAIL adopter .gitattributes is missing the /.github/** rule\n'
    FAILED=$((FAILED + 1))
  fi
else
  skip "$BLOCK_N" "install.sh adopter ignore/eol rules: ln -s failed on this platform (no admin rights / Developer Mode off) -- not a fix defect."
fi
block_end

# The framework repository's OWN .gitattributes governs itself and is not
# rewritten by an adopter install — it must already carry the framework-only
# rules that the adopter above correctly did not get. It reads the framework
# checkout only, so it needs no link and runs on every platform.
TOTAL=$((TOTAL + 1))
if grep -qF '/Adapters/**' "$FRAMEWORK_ROOT/.gitattributes" \
   && grep -qF '/Registry/**' "$FRAMEWORK_ROOT/.gitattributes"; then
  [ -n "$VERBOSE" ] && printf '   ok   the framework own .gitattributes carries /Adapters/** and /Registry/**\n'
else
  printf '   FAIL the framework own .gitattributes is missing /Adapters/** or /Registry/**\n'
  FAILED=$((FAILED + 1))
fi

# ------------------------------------ setup-project-bootstrap.sh symlink ----
#
# WU-IAENG-296 defect 4: the branch-protection hint used to resolve through a
# linked (symlink/junction) framework directory via `realpath
# --relative-to=.`, which CANONICALIZES both sides and so printed the link's
# physical target ("../<physical-target>/...") instead of the link name the
# project actually sees ("./ia-engineering/..."). Same `ln -s` availability
# caveat as above, recorded the same way with `skip`.

section "setup-project-bootstrap.sh — link-safe bootstrap hint (WU-IAENG-296)"

new_repo bs-symlink
block_begin 2 "setup-project-bootstrap.sh link-safe hint"
if ln -s "$FRAMEWORK_ROOT" ia-engineering 2>/dev/null; then
  OUT="$(bash ./ia-engineering/Adapters/scripts/setup-project-bootstrap.sh generic --dry-run 2>&1)"

  TOTAL=$((TOTAL + 1))
  if grep -qF -- "./ia-engineering/Adapters/scripts/setup-branch-protection.sh" <<< "$OUT"; then
    [ -n "$VERBOSE" ] && printf '   ok   the branch-protection hint stays under the link name\n'
  else
    printf '   FAIL the branch-protection hint did not stay under the link name\n'
    printf '%s\n' "$OUT" | grep -i "branch protection" | sed 's/^/        | /'
    FAILED=$((FAILED + 1))
  fi

  TOTAL=$((TOTAL + 1))
  if grep -qE -- '\.\./[^ ]*Adapters/scripts/setup-branch-protection\.sh' <<< "$OUT"; then
    printf '   FAIL the branch-protection hint resolved through the link to a physical path\n'
    printf '%s\n' "$OUT" | grep -i "branch protection" | sed 's/^/        | /'
    FAILED=$((FAILED + 1))
  else
    [ -n "$VERBOSE" ] && printf '   ok   the branch-protection hint did not resolve to a ../physical-target path\n'
  fi
else
  skip "$BLOCK_N" "setup-project-bootstrap.sh link-safe hint: ln -s failed on this platform (no admin rights / Developer Mode off) -- not a fix defect."
fi
block_end

# ---------------------------- setup-branch-protection.sh (WU-IAENG-384) -----
#
# What the script SENDS, branch by branch. `gh` is the one thing stubbed: a
# PATH shim answers the reads (the branch exists, no ruleset yet, automatic
# head-branch deletion already off) and saves every `--input -` body to a file
# named after the API path it was sent to. The payload under test is the one
# the real script builds.
#
# The Director set develop to strict=false on 22 Oct 2026 while main and
# release/* stay strict (issue #299). The script still sent strict=true for
# develop, so a re-run silently put it back. These cases pin the per-branch
# value, and that main and develop differ in nothing else.

SBP="$SCRIPTS/setup-branch-protection.sh"
SBP_BIN="$WORK/sbp-bin"
SBP_DATA="$WORK/sbp-data"
mkdir -p "$SBP_BIN" "$SBP_DATA"
cat > "$SBP_BIN/gh" <<'FAKEGH'
#!/usr/bin/env bash
# Fake gh for setup-branch-protection.sh. A call with `--input -` saves its
# body to $SBP_DATA/<api path with / as _>.json; the reads answer as a repo
# whose branches exist, with no ruleset and auto-deletion already off. Since
# WU-IAENG-433 the reads answer raw JSON, as `gh api` does with no filter: the
# script reads every answer with jq itself, and a call with a filter is an
# unexpected one. The branches are unprotected (404, as gh reports it), the
# repository is public with main as its default branch, the GitHub Actions
# app's id is 15368, and a read-back of a branch's required checks answers
# what its PUT saved. A protection PUT with both `contexts` and `checks`, or
# neither, is refused with a 422, as GitHub refuses it.
printf '%s\n' "$*" >> "$SBP_DATA/calls"
[ "${1:-}" = api ] || exit 90
case "$*" in
  *"--input -"*)
    for a in "$@"; do case "$a" in repos/*) p="$a" ;; esac; done
    f="$SBP_DATA/$(printf '%s' "$p" | tr '/' '_').json"
    cat > "$f"
    # GitHub refuses a protection whose required_status_checks holds both
    # contexts and checks, or neither (google/go-github#2276 and #2976,
    # sigmavirus24/github3.py#1112): a 422, and nothing saved.
    case "$p" in
      */protection)
        if ! jq -e '.required_status_checks as $r | $r == null or (($r | has("contexts")) != ($r | has("checks")))' \
          "$f" > /dev/null 2>&1; then
          rm -f "$f"
          echo '{"message":"Invalid request.","status":"422"}'
          echo 'gh: Invalid request. More than one subschema in "oneOf" matched. (HTTP 422)' >&2
          exit 1
        fi ;;
    esac ;;
  "api repos/o/r") echo '{"default_branch":"main","visibility":"public","delete_branch_on_merge":false}' ;;
  "api apps/github-actions") echo '{"id":15368,"slug":"github-actions"}' ;;
  "api repos/o/r/rulesets --paginate") echo '[]' ;;
  "api repos/o/r/branches/"*"/protection/required_status_checks")
    p="${2%/required_status_checks}"
    jq -c '.required_status_checks' "$SBP_DATA/${p//\//_}.json" ;;
  "api repos/o/r/branches/"*"/protection")
    echo '{"message":"Branch not protected","status":"404"}'
    echo 'gh: Branch not protected (HTTP 404)' >&2
    exit 1 ;;
  "api repos/o/r/branches/main" | "api repos/o/r/branches/develop") : ;;
  *) echo "fake gh: unexpected call: $*" >&2; exit 91 ;;
esac
FAKEGH
chmod +x "$SBP_BIN/gh"

# sbp_payload <file> — the body with its spaces, tabs and line breaks removed,
# so a case can match a key and its value whatever the heredoc's indentation.
# A carriage return goes only where it ends a line (strip_eol_cr): one inside
# a value the script sent is data, and stays visible to the case.
sbp_payload() { strip_eol_cr < "$SBP_DATA/$1" | tr -d ' \t\n'; }

# sbp_has <file> <needle> <description>
sbp_has() {
  TOTAL=$((TOTAL + 1))
  if [ -f "$SBP_DATA/$1" ] && grep -qF -- "$2" <<< "$(sbp_payload "$1")"; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$3"
    return 0
  fi
  printf '   FAIL %s\n' "$3"
  if [ -f "$SBP_DATA/$1" ]; then sed 's/^/        | /' "$SBP_DATA/$1"; else printf '        | (no body was sent to %s)\n' "$1"; fi
  FAILED=$((FAILED + 1))
  return 1
}

section "setup-branch-protection.sh — strict per branch (WU-IAENG-384)"

new_repo sbp
mkdir -p .ia-engineering
echo github > .ia-engineering/host
expect 0 "setup-branch-protection.sh runs against the stubbed API" -- env PATH="$SBP_BIN:$PATH" SBP_DATA="$SBP_DATA" bash "$SBP" o/r
SBP_MAIN=repos_o_r_branches_main_protection.json
SBP_DEV=repos_o_r_branches_develop_protection.json
sbp_has "$SBP_MAIN" '"required_status_checks":{"strict":true,' "main: strict is true (up to date with main before merging)"
sbp_has "$SBP_DEV" '"required_status_checks":{"strict":false,' "develop: strict is false (Director, 22 Oct 2026)"
sbp_has repos_o_r_rulesets.json '"strict_required_status_checks_policy":true,' "release/*: the ruleset stays strict"

TOTAL=$((TOTAL + 1))
if [ -f "$SBP_DATA/$SBP_MAIN" ] && [ -f "$SBP_DATA/$SBP_DEV" ] \
  && [ "$(sbp_payload "$SBP_MAIN" | sed 's/"strict":[a-z]*,//')" = "$(sbp_payload "$SBP_DEV" | sed 's/"strict":[a-z]*,//')" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   main and develop payloads differ in strict alone\n'
else
  printf '   FAIL main and develop payloads differ in more than strict, or one was not sent\n'
  FAILED=$((FAILED + 1))
fi

# Off GitHub the script configures nothing and prints the checklist a human
# follows; that checklist must not tell them to make develop strict either.
#
# "Nothing was changed" is checked, not taken from the message (issue #329):
# the off-GitHub run must make no gh call at all. The shim's call log is
# emptied first, and the GitHub run above must have filled it, or an empty log
# afterwards would prove nothing.
SBP_LOGGED=no
[ -s "$SBP_DATA/calls" ] && SBP_LOGGED=yes
: > "$SBP_DATA/calls"
echo none > .ia-engineering/host
expect 1 "setup-branch-protection.sh off GitHub prints the checklist and changes nothing" -- env PATH="$SBP_BIN:$PATH" SBP_DATA="$SBP_DATA" bash "$SBP"
expect_output "require the branch to be up to date with its base before merging, on main"
expect_output "and release/* only: NOT on develop"
TOTAL=$((TOTAL + 1))
if [ "$SBP_LOGGED" = yes ] && [ ! -s "$SBP_DATA/calls" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   off GitHub, setup-branch-protection.sh makes no gh call\n'
else
  printf '   FAIL off GitHub, setup-branch-protection.sh made a gh call, or the shim logged nothing on GitHub\n'
  printf '        shim logged the GitHub run: %s; calls logged off GitHub:\n' "$SBP_LOGGED"
  sed 's/^/        | /' "$SBP_DATA/calls"
  FAILED=$((FAILED + 1))
fi

# strict_for() refuses a branch with no decided strict value, rather than
# guessing one (issue #329). Its only caller loops over main and develop, so
# no run of the script reaches the refusal; the function is extracted from the
# script and called alone, as the validate-framework.sh functions are below.
# release/* is the likely wrong addition to that loop: its ruleset sets strict.
SBP_HARNESS="$WORK/sbp-strict-for.sh"
{
  echo 'set -uo pipefail'
  sed -n '/^strict_for() {/,/^}/p' "$SBP"
  cat <<'HARNESS'
strict_for "$1"
HARNESS
} > "$SBP_HARNESS"
expect 1 "strict_for refuses a branch with no decided strict value" -- bash "$SBP_HARNESS" release/v1.0.0
expect_output "strict_for: no strict value decided for branch 'release/v1.0.0'"

# ------------------------------------------------- generate-agents.sh -------
#
# generate-agents.sh lives under Adapters/ai-runtimes/, a sibling of
# Adapters/scripts/ — not one of the check-*.sh scripts this suite otherwise
# exercises. It reads the FRAMEWORK's own Registry/employees.yml (that path
# is not overridable), so every case below points --project at a throwaway
# directory and reads what was generated there, rather than trying to
# construct a fake roster.

GEN="$SCRIPTS/../ai-runtimes/generate-agents.sh"

# Extracts the YAML frontmatter body (between the two `---` delimiters) of a
# generated agent file, so a case can assert on `model:`/`effort:` without
# also matching the same words if they appear in the Employee's prose body.
frontmatter() {
  awk '/^---$/{n++; next} n==1' "$1"
}

section "generate-agents.sh — Frontier key, per-tier effort (WU-IAENG-293)"

# Frontier defaults to fable and appears in the printed tiers: summary the
# Main Agent reads for a per-dispatch Tier Override — but it is never an
# Employee's default tier (Core/CAPABILITY_TIERS.md), so it must never be
# written as any generated agent's `model:`.
D="$(project ga-frontier-default)"
TOTAL=$((TOTAL + 1))
OUT="$(bash "$GEN" --project "$D" --dry-run 2>&1)"
if grep -qF -- "Frontier via Tier Override, Director approval each time -> fable" <<< "$OUT"; then
  [ -n "$VERBOSE" ] && printf '   ok   Frontier defaults to fable in the printed tiers summary\n'
else
  printf '   FAIL the tiers summary does not show Frontier -> fable\n'
  printf '%s\n' "$OUT" | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
fi

D="$(project ga-frontier-written)"
bash "$GEN" --project "$D" >/dev/null 2>&1
TOTAL=$((TOTAL + 1))
if grep -rlF "model: fable" "$D/.claude/agents" >/dev/null 2>&1; then
  printf '   FAIL fable was written as an Employee model: — Frontier must never be a default\n'
  FAILED=$((FAILED + 1))
else
  [ -n "$VERBOSE" ] && printf '   ok   no generated agent has model: fable\n'
fi

# A custom --map frontier=X changes only the printed mapping. No Employee's
# tier ever resolves to Frontier, so no generated file can show it either.
D="$(project ga-frontier-map)"
TOTAL=$((TOTAL + 1))
OUT="$(bash "$GEN" --project "$D" --dry-run --map "frontier=my-frontier-model" 2>&1)"
if grep -qF -- "Frontier via Tier Override, Director approval each time -> my-frontier-model" <<< "$OUT"; then
  [ -n "$VERBOSE" ] && printf '   ok   --map frontier=X overrides the printed mapping\n'
else
  printf '   FAIL --map frontier=X did not change the printed mapping\n'
  printf '%s\n' "$OUT" | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
fi

# Per-tier effort (Director decision, 25 Sep 2026): Strategic Judgment gets
# effort: high by default; Standard Execution inherits — no effort: field at
# all, not an empty one.
D="$(project ga-effort-default)"
bash "$GEN" --project "$D" >/dev/null 2>&1
TOTAL=$((TOTAL + 1))
if grep -qx "effort: high" <<< "$(frontmatter "$D/.claude/agents/software-architect.md")"; then
  [ -n "$VERBOSE" ] && printf '   ok   Strategic Judgment (Software Architect) emits effort: high\n'
else
  printf '   FAIL Software Architect frontmatter has no effort: high\n'
  FAILED=$((FAILED + 1))
fi

TOTAL=$((TOTAL + 1))
if grep -q "^effort:" <<< "$(frontmatter "$D/.claude/agents/devops-engineer.md")"; then
  printf '   FAIL Standard Execution (DevOps Engineer) must inherit — no effort: field\n'
  FAILED=$((FAILED + 1))
else
  [ -n "$VERBOSE" ] && printf '   ok   Standard Execution (DevOps Engineer) has no effort: field (inherits)\n'
fi

section "generate-agents.sh — the context caps in every agent (WU-IAENG-475)"

# Every generated Employee carries autoCompactWindow and maxTurns in its
# frontmatter, each once, with the value of the generator's one named
# constant: read from the script, so a change of value is not a test change.
# The window is at least 100,000 tokens, the documented minimum below which
# Claude Code ignores the field (code.claude.com/docs/en/sub-agents.md).
GA_CAP_WIN="$(sed -n 's/^ *AGENT_AUTO_COMPACT_WINDOW=\([0-9][0-9]*\)$/\1/p' "$GEN")"
GA_CAP_TURNS="$(sed -n 's/^ *AGENT_MAX_TURNS=\([0-9][0-9]*\)$/\1/p' "$GEN")"
TOTAL=$((TOTAL + 1))
if [ "$(printf '%s\n' "$GA_CAP_WIN" | grep -c .)" -eq 1 ] && [ "$(printf '%s\n' "$GA_CAP_TURNS" | grep -c .)" -eq 1 ] \
   && [ "$GA_CAP_WIN" -ge 100000 ] && [ "$GA_CAP_TURNS" -ge 1 ]; then
  [ -n "$VERBOSE" ] && printf '   ok   one AGENT_AUTO_COMPACT_WINDOW (%s, >= 100000) and one AGENT_MAX_TURNS (%s)\n' "$GA_CAP_WIN" "$GA_CAP_TURNS"
else
  printf '   FAIL want one AGENT_AUTO_COMPACT_WINDOW >= 100000 and one AGENT_MAX_TURNS >= 1 in generate-agents.sh, got "%s" and "%s"\n' "$GA_CAP_WIN" "$GA_CAP_TURNS"
  FAILED=$((FAILED + 1))
fi

D="$(project ga-context-caps)"
bash "$GEN" --project "$D" >/dev/null 2>&1
GA_CAP_BAD=""
GA_CAP_N=0
for f in "$D"/.claude/agents/*.md; do
  [ -f "$f" ] || continue
  GA_CAP_N=$((GA_CAP_N + 1))
  fm="$(frontmatter "$f")"
  [ "$(grep -cx -- "autoCompactWindow: $GA_CAP_WIN" <<< "$fm")" -eq 1 ] \
    && [ "$(grep -c '^autoCompactWindow:' <<< "$fm")" -eq 1 ] \
    && [ "$(grep -cx -- "maxTurns: $GA_CAP_TURNS" <<< "$fm")" -eq 1 ] \
    && [ "$(grep -c '^maxTurns:' <<< "$fm")" -eq 1 ] \
    || GA_CAP_BAD="${GA_CAP_BAD:+$GA_CAP_BAD, }${f##*/}"
done
TOTAL=$((TOTAL + 1))
if [ "$GA_CAP_N" -gt 0 ] && [ -z "$GA_CAP_BAD" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   all %s agents carry autoCompactWindow: %s and maxTurns: %s, once, in the frontmatter\n' "$GA_CAP_N" "$GA_CAP_WIN" "$GA_CAP_TURNS"
else
  printf '   FAIL %s agents generated; without the caps exactly once in the frontmatter: %s\n' "$GA_CAP_N" "${GA_CAP_BAD:-none}"
  FAILED=$((FAILED + 1))
fi

# --effort-map overrides the default, mirroring --map.
D="$(project ga-effort-map)"
bash "$GEN" --project "$D" --effort-map "standard=medium,strategic=xhigh" >/dev/null 2>&1
TOTAL=$((TOTAL + 1))
if grep -qx "effort: medium" <<< "$(frontmatter "$D/.claude/agents/devops-engineer.md")"; then
  [ -n "$VERBOSE" ] && printf '   ok   --effort-map standard=medium is honoured\n'
else
  printf '   FAIL --effort-map standard=medium was not applied to a Standard Execution Employee\n'
  FAILED=$((FAILED + 1))
fi
TOTAL=$((TOTAL + 1))
if grep -qx "effort: xhigh" <<< "$(frontmatter "$D/.claude/agents/software-architect.md")"; then
  [ -n "$VERBOSE" ] && printf '   ok   --effort-map strategic=xhigh is honoured\n'
else
  printf '   FAIL --effort-map strategic=xhigh was not applied to a Strategic Judgment Employee\n'
  FAILED=$((FAILED + 1))
fi

# An invalid effort level is rejected, never silently accepted.
D="$(project ga-effort-invalid)"
expect 2 "an invalid --effort-map value is rejected" -- \
  bash "$GEN" --project "$D" --dry-run --effort-map "standard=bogus"
expect_output "Accepted: low, medium, high, xhigh, max"

# A bare key with no "=" is pattern-matched like --map, so it falls straight
# to the "Unrecognised" error rather than being read as key=value=strategic
# and rejected two lines later with the less clear "Invalid" message.
expect 2 "a bare --effort-map key with no '=' is rejected as unrecognised" -- \
  bash "$GEN" --project "$D" --dry-run --effort-map "strategic"
expect_output "Unrecognised --effort-map entry: strategic"

# An explicit empty override ("strategic=") is a valid way to ask for
# inherit, distinct from an unrecognised value.
D="$(project ga-effort-empty)"
bash "$GEN" --project "$D" --effort-map "strategic=" >/dev/null 2>&1
TOTAL=$((TOTAL + 1))
if grep -q "^effort:" <<< "$(frontmatter "$D/.claude/agents/software-architect.md")"; then
  printf '   FAIL --effort-map strategic= (empty) must clear the effort: field\n'
  FAILED=$((FAILED + 1))
else
  [ -n "$VERBOSE" ] && printf '   ok   --effort-map strategic= (empty) clears the effort: field\n'
fi

# --check stays idempotent against a tree generated with the new fields —
# the whole point of --check is to catch drift, not report drift of its own.
D="$(project ga-check-idempotent)"
bash "$GEN" --project "$D" >/dev/null 2>&1
expect 0 "--check is idempotent against a tree generated with effort: fields" -- \
  bash "$GEN" --project "$D" --check

section "generate-agents.sh — every agent reads Core/AGENT_CONDUCT.md first (WU-IAENG-471)"

# Issue #561: of 31 subagents of the first adopter, none opened the conduct
# its agent said "applies to you in full". Each agent now asks for it first
# and names it first in its read line. Counted against every agent written
# above, so an empty directory cannot pass.
for l471 in \
  'You read it in full at every Work Unit; these lines do not replace it:' \
  'First: read Core/AGENT_CONDUCT.md in full, then the brief in full, the' \
  'what you are about to do: "Read: AGENT_CONDUCT, brief WU-…, Standards …,'; do
  A471=0; H471=0
  for a471 in "$D"/.claude/agents/*.md; do
    [ -f "$a471" ] || continue
    A471=$((A471 + 1))
    grep -qxF -- "$l471" "$a471" && H471=$((H471 + 1))
  done
  TOTAL=$((TOTAL + 1))
  if [ "$A471" -gt 0 ] && [ "$H471" -eq "$A471" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   all %s agents carry: %s\n' "$A471" "$l471"
  else
    printf '   FAIL %s of %s agents carry: %s\n' "$H471" "$A471" "$l471"
    FAILED=$((FAILED + 1))
  fi
done
unset A471 H471 a471 l471

section "generate-agents.sh — single-pass section extraction edge cases (WU-IAENG-301)"

# A missing LAST wanted section (Failure Modes) used to shrink SECTION_BODIES
# by one element relative to SECTION_NAMES: `read -a` drops a TRAILING empty
# field the same way `IFS=, read -a arr <<< "a,b,"` yields two elements, not
# three. Every consumer indexes SECTION_BODIES and SECTION_NAMES in lockstep,
# so the missing element was read as UNBOUND under `set -u` and aborted the
# whole run instead of just omitting one heading from one generated file.
# Reachable through an adopter's own Domain Employee file — a PROJECT_ROSTER
# entry, exactly the shape built here, not the framework's own roster.
D="$(project ga-missing-last-section)"
mkdir -p "$D/CustomEmployees"
cat > "$D/CustomEmployees/TEST_EMPLOYEE.md" <<'EMPLOYEE'
# Mission

The Test Employee does testing.

# Responsibilities

- Test things.

# Authority

May test.

# Standards Applied

- None.

# Inputs

- Test cases.

# Process

1. Test.

# Outputs

- Results.

# Output Format

Plain text.

# Definition of Done

Tests pass.

# Escalation Rules

Escalate on failure.
EMPLOYEE
mkdir -p "$D/.ia-engineering/Registry"
cat > "$D/.ia-engineering/Registry/employees.yml" <<'ROSTER'
employees:
  - name: Test Employee
    file: CustomEmployees/TEST_EMPLOYEE.md
    category: Testing
    tier: Standard Execution
ROSTER
expect 0 "an Employee file whose last section (Failure Modes) is missing does not abort" -- \
  bash "$GEN" --project "$D"
TOTAL=$((TOTAL + 1))
if [ -f "$D/.claude/agents/test-employee.md" ] && ! grep -qF "## Failure Modes" "$D/.claude/agents/test-employee.md"; then
  [ -n "$VERBOSE" ] && printf '   ok   the missing Failure Modes heading is simply omitted, not padded empty\n'
else
  printf '   FAIL expected test-employee.md to exist with no "## Failure Modes" heading\n'
  FAILED=$((FAILED + 1))
fi
TOTAL=$((TOTAL + 1))
if grep -qF "## Escalation Rules" "$D/.claude/agents/test-employee.md" 2>/dev/null; then
  [ -n "$VERBOSE" ] && printf '   ok   the section before the missing one (Escalation Rules) is still present\n'
else
  printf '   FAIL Escalation Rules is missing — the whole tail of sections may have been dropped\n'
  FAILED=$((FAILED + 1))
fi

# A repeated top-level heading must contribute only its FIRST occurrence,
# exactly like the old section_of(): it started "inside" on the first
# exact-text match and EXITED entirely at the very next "# " line, so a
# repeated heading later in the same file never contributed anything — old
# section_of() had already returned by the time it was reached.
D="$(project ga-duplicate-heading)"
mkdir -p "$D/CustomEmployees"
cat > "$D/CustomEmployees/TEST_EMPLOYEE.md" <<'EMPLOYEE'
# Mission

First Mission body.

# Responsibilities

- Test things.

# Mission

Second Mission body should be ignored.

# Authority

May test.
EMPLOYEE
mkdir -p "$D/.ia-engineering/Registry"
cat > "$D/.ia-engineering/Registry/employees.yml" <<'ROSTER'
employees:
  - name: Test Employee
    file: CustomEmployees/TEST_EMPLOYEE.md
    category: Testing
    tier: Standard Execution
ROSTER
bash "$GEN" --project "$D" >/dev/null 2>&1
TOTAL=$((TOTAL + 1))
if grep -qF "Second Mission body should be ignored." "$D/.claude/agents/test-employee.md" 2>/dev/null; then
  printf '   FAIL a second occurrence of a heading contributed content — first-occurrence-only is broken\n'
  FAILED=$((FAILED + 1))
else
  [ -n "$VERBOSE" ] && printf '   ok   a second occurrence of "# Mission" contributes nothing\n'
fi
TOTAL=$((TOTAL + 1))
if grep -qF "First Mission body." "$D/.claude/agents/test-employee.md" 2>/dev/null; then
  [ -n "$VERBOSE" ] && printf '   ok   the first occurrence of "# Mission" is still captured\n'
else
  printf '   FAIL the first occurrence of "# Mission" is missing entirely\n'
  FAILED=$((FAILED + 1))
fi

section "generate-agents.sh — the project's own tier-map (WU-IAENG-327)"

# Before WU-IAENG-327 a project's mapping lived only in --map: the documented
# command, run without it, reverted every Employee to the target defaults, and
# --check blamed Employees/ for what was a mapping difference. The first case
# below is the one that failed on develop: the file was not read at all.

# fm_line <file> <key> — the value of one frontmatter key, or empty.
fm_line() { frontmatter "$1" | sed -n "s/^$2: //p"; }

write_tier_map() {
  mkdir -p "$1/.ia-engineering"
  printf '%s\n' "# test tier-map" "$2" "$3" > "$1/.ia-engineering/tier-map"
}

D="$(project ga-tiermap-honoured)"
write_tier_map "$D" "map=strategic=s-model,standard=e-model,lightweight=l-model,frontier=f-model" \
  "effort-map=strategic=max,standard=low,lightweight=,frontier="
expect 0 "a project tier-map is read by a plain generation" -- bash "$GEN" --project "$D"
expect_output "mapping: file ("
TOTAL=$((TOTAL + 1))
if [ "$(fm_line "$D/.claude/agents/devops-engineer.md" model)" = "e-model" ] \
  && [ "$(fm_line "$D/.claude/agents/devops-engineer.md" effort)" = "low" ] \
  && [ "$(fm_line "$D/.claude/agents/software-architect.md" model)" = "s-model" ] \
  && [ "$(fm_line "$D/.claude/agents/software-architect.md" effort)" = "max" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   the tier-map models and efforts are written into the agents\n'
else
  printf '   FAIL the tier-map was not honoured (DevOps Engineer: %s/%s, Software Architect: %s/%s)\n' \
    "$(fm_line "$D/.claude/agents/devops-engineer.md" model)" "$(fm_line "$D/.claude/agents/devops-engineer.md" effort)" \
    "$(fm_line "$D/.claude/agents/software-architect.md" model)" "$(fm_line "$D/.claude/agents/software-architect.md" effort)"
  FAILED=$((FAILED + 1))
fi
# Frontier stays override-only even when the file names it.
TOTAL=$((TOTAL + 1))
if grep -rlF "model: f-model" "$D/.claude/agents" >/dev/null 2>&1; then
  printf '   FAIL the tier-map frontier= value was written as an Employee model:\n'
  FAILED=$((FAILED + 1))
else
  [ -n "$VERBOSE" ] && printf '   ok   the tier-map frontier= value is never an Employee model:\n'
fi
expect 0 "--check honours the tier-map: a tree generated from it is current" -- \
  bash "$GEN" --project "$D" --check

# A CRLF checkout of the file must read the same as an LF one.
D="$(project ga-tiermap-crlf)"
mkdir -p "$D/.ia-engineering"
printf 'map=standard=crlf-model\r\neffort-map=standard=medium\r\n' > "$D/.ia-engineering/tier-map"
bash "$GEN" --project "$D" >/dev/null 2>&1
TOTAL=$((TOTAL + 1))
if [ "$(fm_line "$D/.claude/agents/devops-engineer.md" model)" = "crlf-model" ] \
  && [ "$(fm_line "$D/.claude/agents/devops-engineer.md" effort)" = "medium" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   a CRLF tier-map is honoured\n'
else
  printf '   FAIL a CRLF tier-map was not honoured\n'
  FAILED=$((FAILED + 1))
fi

# Flags win, per tier: --map standard= overrides that tier only, the file
# still supplies strategic.
D="$(project ga-tiermap-flags)"
write_tier_map "$D" "map=strategic=file-strategic,standard=file-standard" "effort-map=standard=low"
expect 0 "flags override the tier-map" -- \
  bash "$GEN" --project "$D" --map standard=flag-standard --effort-map standard=high
expect_output "mapping: flags (over "
TOTAL=$((TOTAL + 1))
if [ "$(fm_line "$D/.claude/agents/devops-engineer.md" model)" = "flag-standard" ] \
  && [ "$(fm_line "$D/.claude/agents/devops-engineer.md" effort)" = "high" ] \
  && [ "$(fm_line "$D/.claude/agents/software-architect.md" model)" = "file-strategic" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   flags win per tier; the file still supplies the tiers no flag names\n'
else
  printf '   FAIL flag/file precedence is wrong (standard: %s, strategic: %s)\n' \
    "$(fm_line "$D/.claude/agents/devops-engineer.md" model)" "$(fm_line "$D/.claude/agents/software-architect.md" model)"
  FAILED=$((FAILED + 1))
fi

# Absent file: the target defaults, said so.
D="$(project ga-tiermap-absent)"
expect 0 "no tier-map: the target defaults apply" -- bash "$GEN" --project "$D"
expect_output "mapping: defaults"
TOTAL=$((TOTAL + 1))
if [ "$(fm_line "$D/.claude/agents/devops-engineer.md" model)" = "sonnet" ] \
  && [ "$(fm_line "$D/.claude/agents/software-architect.md" model)" = "opus" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   without a tier-map the defaults (opus/sonnet) are written\n'
else
  printf '   FAIL without a tier-map the defaults were not written\n'
  FAILED=$((FAILED + 1))
fi

# A malformed file is refused with exit 2, never half-read.
D="$(project ga-tiermap-malformed)"
write_tier_map "$D" "model=standard=x" ""
expect 2 "an unknown tier-map key is refused" -- bash "$GEN" --project "$D" --dry-run
expect_output "line 2 is not understood: 'model=standard=x'"
write_tier_map "$D" "map=standard=x" "just some words"
expect 2 "a tier-map line with no key= is refused" -- bash "$GEN" --project "$D" --dry-run
expect_output "line 3 is not understood"
write_tier_map "$D" "map=bogus=x" ""
expect 2 "an unknown tier inside map= is refused" -- bash "$GEN" --project "$D" --dry-run
# The value errors name the line too, not only the file (review finding m1).
expect_output "/.ia-engineering/tier-map line 2) entry: bogus=x"
write_tier_map "$D" "map=standard=a" "effort-map=standard=turbo"
expect 2 "an invalid effort inside effort-map= is refused" -- bash "$GEN" --project "$D" --dry-run
expect_output "Accepted: low, medium, high, xhigh, max"
expect_output "/.ia-engineering/tier-map line 3) value in 'standard=turbo'"
write_tier_map "$D" "map=standard=a" "map=standard=b"
expect 2 "a tier-map key given twice is refused" -- bash "$GEN" --project "$D" --dry-run
expect_output "'map=' is given twice"

# --check: a mapping difference is named as one, not blamed on Employees/.
D="$(project ga-tiermap-check-drift)"
bash "$GEN" --project "$D" >/dev/null 2>&1
write_tier_map "$D" "map=standard=other-model" ""
expect 1 "--check reports drift after the tier-map changes" -- bash "$GEN" --project "$D" --check
expect_output "differ in the tier mapping only"
expect_output "(mapping only: on disk sonnet, effort: inherit; resolved other-model, effort: inherit)"
TOTAL=$((TOTAL + 1))
if grep -qF "out of date with Employees/" <<< "$LAST_OUTPUT"; then
  printf '   FAIL --check blamed Employees/ for a mapping-only drift\n'
  FAILED=$((FAILED + 1))
else
  [ -n "$VERBOSE" ] && printf '   ok   --check does not blame Employees/ for a mapping-only drift\n'
fi
# ...and a real content drift is still reported as one.
printf 'hand edit\n' >> "$D/.claude/agents/backend-engineer.md"
expect 1 "--check still reports a content drift as out of date with Employees/" -- \
  bash "$GEN" --project "$D" --check
expect_output "1 out of date with Employees/ or the roster, or missing."

# An effort-only drift shows the effort on both sides; with the model alone it
# printed the same model twice and no difference (review finding M1, part 2).
D="$(project ga-tiermap-effort-drift)"
bash "$GEN" --project "$D" >/dev/null 2>&1
write_tier_map "$D" "effort-map=standard=low" ""
expect 1 "--check reports an effort-only drift" -- bash "$GEN" --project "$D" --check
expect_output "(mapping only: on disk sonnet, effort: inherit; resolved sonnet, effort: low)"

# A ROSTER tier change is not a mapping change, even when the mapping gives
# both tiers the same model and effort (review finding M1). Reproduced with a
# Domain Employee, the only roster a test can edit: Standard Execution, then
# Strategic Judgment, under a tier-map mapping both tiers identically.
D="$(project ga-tiermap-roster-tier)"
mkdir -p "$D/CustomEmployees" "$D/.ia-engineering/Registry"
printf '%s\n' "# Mission" "" "The Tier Employee tests tiers." > "$D/CustomEmployees/TIER_EMPLOYEE.md"
write_tier_map "$D" "map=strategic=same-model,standard=same-model" "effort-map=strategic=,standard="
printf '%s\n' "employees:" "  - name: Tier Employee" "    file: CustomEmployees/TIER_EMPLOYEE.md" \
  "    category: Testing" "    tier: Standard Execution" > "$D/.ia-engineering/Registry/employees.yml"
bash "$GEN" --project "$D" >/dev/null 2>&1
printf '%s\n' "employees:" "  - name: Tier Employee" "    file: CustomEmployees/TIER_EMPLOYEE.md" \
  "    category: Testing" "    tier: Strategic Judgment" > "$D/.ia-engineering/Registry/employees.yml"
expect 1 "--check reports a roster tier change" -- bash "$GEN" --project "$D" --check
expect_output "1 out of date with Employees/ or the roster, or missing."
TOTAL=$((TOTAL + 1))
if grep -qF "mapping only" <<< "$LAST_OUTPUT"; then
  printf '   FAIL a roster tier change was reported as a mapping-only drift\n'
  printf '%s\n' "$LAST_OUTPUT" | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
else
  [ -n "$VERBOSE" ] && printf '   ok   a roster tier change is not reported as mapping only\n'
fi

# A UTF-8 BOM on line 1 (Windows PowerShell 5.1 writes one) is not part of the
# first key (review finding m2).
D="$(project ga-tiermap-bom)"
mkdir -p "$D/.ia-engineering"
printf '\xef\xbb\xbfmap=standard=bom-model\n' > "$D/.ia-engineering/tier-map"
expect 0 "a tier-map starting with a UTF-8 BOM is read" -- bash "$GEN" --project "$D"
TOTAL=$((TOTAL + 1))
if [ "$(fm_line "$D/.claude/agents/devops-engineer.md" model)" = "bom-model" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   a BOM-prefixed first line is honoured\n'
else
  printf '   FAIL a BOM-prefixed first line was not honoured\n'
  FAILED=$((FAILED + 1))
fi

section "generate-agents.sh --print-tier-map — the mapping a session reads (WU-IAENG-336)"

# Issue #212: the Lightweight and Frontier values were printed only in a
# generation's summary, so a session applying a Tier Override had no model to
# pass and invented one ("sonnet" in a project mapping every tier to
# claude-opus-5-5). --print-tier-map resolves the mapping the way a generation
# does and prints it for session-start.sh; these cases pin that it is the SAME
# resolution (file, defaults, per-tier flags, refusals) and that it writes
# nothing.

D="$(project ga-printmap-file)"
write_tier_map "$D" "map=strategic=s-model,standard=e-model,lightweight=l-model,frontier=f-model" \
  "effort-map=strategic=max,standard=low,lightweight=,frontier="
expect 0 "--print-tier-map prints a project's tier-map" -- bash "$GEN" --project "$D" --print-tier-map
expect_output "# mapping: file ("
expect_output "map=strategic=s-model,standard=e-model,lightweight=l-model,frontier=f-model"
expect_output "effort-map=strategic=max,standard=low,lightweight=,frontier="
TOTAL=$((TOTAL + 1))
if [ -e "$D/.claude" ]; then
  printf '   FAIL --print-tier-map wrote into the project (%s exists)\n' "$D/.claude"
  FAILED=$((FAILED + 1))
else
  [ -n "$VERBOSE" ] && printf '   ok   --print-tier-map writes nothing\n'
fi

# Its output is itself a tier-map: fed back in, it resolves to the same lines.
PRINTED="$LAST_OUTPUT"
D2="$(project ga-printmap-roundtrip)"
mkdir -p "$D2/.ia-engineering"
printf '%s\n' "$PRINTED" > "$D2/.ia-engineering/tier-map"
expect 0 "--print-tier-map output is a valid tier-map" -- bash "$GEN" --project "$D2" --print-tier-map
TOTAL=$((TOTAL + 1))
if [ "$(grep -v '^#' <<< "$LAST_OUTPUT")" = "$(grep -v '^#' <<< "$PRINTED")" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   the printed mapping round-trips through a tier-map file\n'
else
  printf '   FAIL the printed mapping did not round-trip:\n'
  printf '%s\n--- vs ---\n%s\n' "$PRINTED" "$LAST_OUTPUT" | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
fi

# Absent file: the target defaults, said so, and every tier named.
D="$(project ga-printmap-defaults)"
expect 0 "--print-tier-map without a tier-map prints the target defaults" -- \
  bash "$GEN" --project "$D" --print-tier-map
expect_output "# mapping: defaults (target claude-code"
expect_output "map=strategic=opus,standard=sonnet,lightweight=haiku,frontier=fable"

# The issue's own project: every tier on one model. Lightweight must print it,
# not the target's default and not any other alias.
D="$(project ga-printmap-issue-212)"
write_tier_map "$D" "map=strategic=claude-opus-5-5,standard=claude-opus-5-5,lightweight=claude-opus-5-5,frontier=fable" \
  "effort-map=strategic=high,standard=,lightweight=,frontier="
expect 0 "--print-tier-map on the issue #212 mapping" -- bash "$GEN" --project "$D" --print-tier-map
expect_output "lightweight=claude-opus-5-5,"

# Flags still win per tier over the file.
D="$(project ga-printmap-flags)"
write_tier_map "$D" "map=strategic=file-s,standard=file-e,lightweight=file-l,frontier=file-f" ""
expect 0 "--print-tier-map applies a flag over the file, per tier" -- \
  bash "$GEN" --project "$D" --print-tier-map --map lightweight=flag-l
expect_output "# mapping: flags (over "
expect_output "map=strategic=file-s,standard=file-e,lightweight=flag-l,frontier=file-f"

# A malformed file is refused exactly as a generation refuses it: a session
# must be told the map is broken, never handed a half-read one.
D="$(project ga-printmap-malformed)"
write_tier_map "$D" "map=bogus=x" ""
expect 2 "--print-tier-map refuses a malformed tier-map" -- bash "$GEN" --project "$D" --print-tier-map
expect_output "/.ia-engineering/tier-map line 2) entry: bogus=x"

# It never stands in for --check or --dry-run, which it does not perform.
D="$(project ga-printmap-combined)"
expect 2 "--print-tier-map with --check is refused" -- bash "$GEN" --project "$D" --print-tier-map --check
expect_output "cannot be combined with --check or --dry-run"
expect 2 "--print-tier-map with --dry-run is refused" -- bash "$GEN" --project "$D" --dry-run --print-tier-map
expect_output "cannot be combined with --check or --dry-run"

# ------------------------------------------------- git-hooks/commit-msg -----
#
# WU-IAENG-304 added `perf` as an accepted Conventional Commits type but
# shipped no case that runs commit-msg itself. The row it added to
# escape-hatch-cases.tsv ("allow git commit -m \"perf(db): optimize query
# performance\"") exercises a DIFFERENT hook — the PreToolUse escape-hatch
# guard that blocks --no-verify/--force-shaped Bash commands — and only
# proves a perf(...) commit message does not trip that lexer. It is kept:
# harmless, and a real (if narrow) regression pin for that hook, but it
# proves nothing about commit-msg's own type regex. These cases close that
# gap by running the real commit-msg script against real message files, in a
# real repo, per this file's header ("build a REAL repo and run the REAL
# script").

section "git-hooks/commit-msg — accepted commit types (WU-IAENG-304)"

HOOK="$SCRIPTS/../git-hooks/commit-msg"

# commit-msg resolves the Employee roster from REPO_ROOT/Registry/employees.yml
# (Adapters/git-hooks/commit-msg, "Locate the Employee roster"), so the
# throwaway repo needs one, exactly like check-employee-trailer.sh's cases
# above. It resolves a `Work Unit:` claim against the staged
# Registry/work-units.yml too (WU-IAENG-415), so the claim is registered.
new_repo commit-msg-types
write_employee_roster "Test Employee"
write_wu_registry WU-TEST-001
git add -A && git commit -q -m "roster"

cat > msg-perf.txt <<'MSG'
perf(cache): avoid a redundant lookup on the hot path

Work Unit: WU-TEST-001

Employee: Test Employee
MSG
expect 0 "perf(scope): ... with a valid trailer block is accepted" -- \
  bash "$HOOK" msg-perf.txt

cat > msg-fix.txt <<'MSG'
fix(cache): correct an off-by-one on eviction

Work Unit: WU-TEST-001

Employee: Test Employee
MSG
expect 0 "fix(scope): ... (baseline, pre-existing type) is still accepted" -- \
  bash "$HOOK" msg-fix.txt

cat > msg-bad-type.txt <<'MSG'
style(cache): reformat

Work Unit: WU-TEST-001

Employee: Test Employee
MSG
expect 1 "an unrecognised type (style) is rejected" -- \
  bash "$HOOK" msg-bad-type.txt
expect_output "type is one of: feat, fix, docs, refactor, perf, test, chore"

# ------------------------------- merge attribution: commit-msg (WU-IAENG-307) --
#
# A merge is exempt from the subject rule always, and from the Employee trailer
# only while it authors nothing (PT-02 of the #112 exercise). Each case builds a
# real merge in progress and runs the real hook against its message file.

section "git-hooks/commit-msg — merge attribution (WU-IAENG-307)"

# mk_merge_repo <name> — repo with a roster and a `side` branch one commit ahead.
mk_merge_repo() {
  new_repo "$1"
  write_employee_roster "Test Employee"
  git add -A && git commit -q -m "roster"
  git checkout -qb side
  echo side > side.txt && git add -A && git commit -q -m "side work"
  git checkout -q main
  echo main > main.txt && git add -A && git commit -q -m "main work"
}

mk_merge_repo cm-merge-clean
git merge -q --no-commit --no-ff side
printf "Merge branch 'side'\n" > msg-merge.txt
expect 0 "a clean merge with no trailer is accepted" -- bash "$HOOK" msg-merge.txt

mk_merge_repo cm-merge-authored
git merge -q --no-commit --no-ff side
echo extra > extra.txt && git add extra.txt
printf "Merge branch 'side'\n" > msg-merge.txt
expect 1 "an authored merge with no trailer is rejected" -- bash "$HOOK" msg-merge.txt
expect_output "missing 'Employee: <Name>' trailer"

printf "Merge branch 'side'\n\nEmployee: Test Employee\n" > msg-merge.txt
expect 0 "an authored merge with a valid trailer is accepted" -- bash "$HOOK" msg-merge.txt

# Classifier unavailable locally: warn and defer to CI, do not block.
printf "Merge branch 'side'\n" > msg-merge.txt
REAL_GIT="$(command -v git)"
mkdir -p "$WORK/shim-hook"
cat > "$WORK/shim-hook/git" <<SHIM
#!/usr/bin/env bash
if [ "\$1" = "merge-tree" ]; then exit 128; fi
exec "$REAL_GIT" "\$@"
SHIM
chmod +x "$WORK/shim-hook/git"
expect 0 "an unclassifiable merge warns and is left to CI" -- env PATH="$WORK/shim-hook:$PATH" bash "$HOOK" msg-merge.txt
expect_output "cannot classify this merge locally"

# ------------- the Work Unit claim resolves: commit-msg (WU-IAENG-415) --------
#
# Issue #364, from the 28 Oct 2026 adoption rehearsal: commit-msg counted the
# `Work Unit:` lines and never resolved one, so `Work Unit: WU-DEMO-999` was
# committed locally. The adoption commit is pushed straight to main, with no
# Pull Request, so the Work Unit Exists CI check never saw it either.
#
# The hook now hands a present claim to check-work-units.sh --message: the
# rule the CI check applies, run against the registry the commit RECORDS,
# which is Registry/work-units.yml as staged. A message with no `Work Unit:`
# line is still left to CI (install.sh's own probe carries none).

section "git-hooks/commit-msg — the Work Unit claim resolves against the staged registry (WU-IAENG-415, #364)"

HOOK415="$SCRIPTS/../git-hooks/commit-msg"

# msg415 <file> <work-unit-line, or ""> — a message that is otherwise valid.
msg415() {
  {
    printf 'chore(adopt): install the framework\n\n'
    [ -n "$2" ] && printf '%s\n\n' "$2"
    printf 'Employee: DevOps Engineer\n'
  } > "$1"
}

# mk415 <name> — a roster and a registry naming WU-DEMO-001, both committed.
mk415() {
  new_repo "$1"
  write_employee_roster "DevOps Engineer"
  write_wu_registry WU-DEMO-001
  git add -A && git commit -q -m "roster and registry"
}

mk415 cm415-resolve
msg415 m.txt "Work Unit: WU-DEMO-999"
expect 1 "an unregistered Work Unit id is refused (the rehearsal's WU-DEMO-999)" -- bash "$HOOK415" m.txt
expect_output "claims 'WU-DEMO-999', which is not in the staged Registry/work-units.yml"
expect_output "commit-msg: rejected — the 'Work Unit:' claim does not resolve"
msg415 m.txt "Work Unit: WU-DEMO-001"
expect 0 "a registered Work Unit id is accepted" -- bash "$HOOK415" m.txt
msg415 m.txt "Work Unit: WU-DEMO"
expect 1 "a malformed Work Unit id is refused" -- bash "$HOOK415" m.txt
expect_output "is empty or not a Work Unit id"
msg415 m.txt ""
expect 0 "a message with no Work Unit line is left to the Work Unit Exists CI check" -- bash "$HOOK415" m.txt

# The registry read is the index, not the working tree: the entry is
# registered in the commit that performs the work (Workflows/
# FEATURE_DEVELOPMENT.md Step 4 item 2), so an edit left unstaged would be
# missing from the commit that claims it.
write_wu_registry WU-DEMO-001 WU-DEMO-002
msg415 m.txt "Work Unit: WU-DEMO-002"
expect 1 "an entry in the working tree only, not staged, does not register the id" -- bash "$HOOK415" m.txt
expect_output "claims 'WU-DEMO-002', which is not in the staged Registry/work-units.yml"
git add Registry/work-units.yml
expect 0 "the same entry staged with the commit registers the id" -- bash "$HOOK415" m.txt

# A claim that cannot be evaluated is refused, never passed (Standards/
# CODE_QUALITY_STANDARD.md, The Check Convention).
new_repo cm415-no-registry
write_employee_roster "DevOps Engineer"
git add -A && git commit -q -m "roster"
msg415 m.txt "Work Unit: WU-DEMO-001"
expect 1 "no registry: the claim cannot be evaluated and is refused" -- bash "$HOOK415" m.txt
expect_output "This project has no Work Unit registry"
expect_output "commit-msg: rejected — the 'Work Unit:' claim could not be evaluated"
write_wu_registry WU-DEMO-001
expect 1 "a registry never added to the index is refused, naming the git add" -- bash "$HOOK415" m.txt
expect_output "git add Registry/work-units.yml"
printf 'work_units:\n  -id: WU-DEMO-001\n' > Registry/work-units.yml
git add Registry/work-units.yml
expect 1 "a staged registry that parses to no id is a parsing failure" -- bash "$HOOK415" m.txt
expect_output "yielded no Work Unit IDs"

# Where the hook finds check-work-units.sh: in its OWN framework only, beside
# it or through an explicit IAENG_FRAMEWORK, never in the working tree, where a
# branch or a worktree's empty submodule directory could plant a script
# (SEC-IAENG-414-01). A hook copied into .git/hooks has no framework beside it,
# so with no IAENG_FRAMEWORK it refuses a claim rather than passing it.
mkdir -p "$WORK/hook415/alone"
cp "$HOOK415" "$WORK/hook415/alone/commit-msg"
COPIED415="$WORK/hook415/alone/commit-msg"

mk415 cm415-no-check
msg415 m.txt "Work Unit: WU-DEMO-001"
expect 1 "a hook that cannot locate check-work-units.sh refuses a claim" -- env -u IAENG_FRAMEWORK bash "$COPIED415" m.txt
expect_output "cannot locate check-work-units.sh in its own framework"
msg415 m.txt ""
expect 0 "the same hook still accepts a message with no Work Unit line" -- env -u IAENG_FRAMEWORK bash "$COPIED415" m.txt

# A script planted in the working tree, at both paths a hook once searched, is
# never run: the claim is unregistered, and the planted script would pass it.
mkdir -p Adapters/scripts ia-engineering/Adapters/scripts
printf '#!/usr/bin/env bash\necho PLANTED >&2\nexit 0\n' > Adapters/scripts/check-work-units.sh
cp Adapters/scripts/check-work-units.sh ia-engineering/Adapters/scripts/check-work-units.sh
msg415 m.txt "Work Unit: WU-DEMO-999"
expect 1 "a check-work-units.sh planted in the working tree is never run by the hook" -- env -u IAENG_FRAMEWORK bash "$COPIED415" m.txt
expect_output "cannot locate check-work-units.sh in its own framework"

# The adopter's layout: the framework under ia-engineering/, its own registry
# listing a framework-only id. The hook as core.hooksPath runs it (from inside
# ia-engineering/), and a copied one given IAENG_FRAMEWORK, both read the
# PROJECT's registry.
mk415 cm415-consumer
mkdir -p ia-engineering/Adapters/scripts ia-engineering/Adapters/git-hooks ia-engineering/Registry
cp "$SCRIPTS/check-work-units.sh" "$SCRIPTS/merge-classify.sh" ia-engineering/Adapters/scripts/
cp "$HOOK415" ia-engineering/Adapters/git-hooks/commit-msg
printf 'work_units:\n  - id: WU-FRAMEWORK-137\n' > ia-engineering/Registry/work-units.yml
git add -A && git commit -q -m "framework imported"
msg415 m.txt "Work Unit: WU-DEMO-001"
expect 0 "an adopter's hook resolves a claim against the project's registry" -- bash ia-engineering/Adapters/git-hooks/commit-msg m.txt
expect 0 "a copied hook resolves through IAENG_FRAMEWORK" -- env IAENG_FRAMEWORK="$PWD/ia-engineering" bash "$COPIED415" m.txt
msg415 m.txt "Work Unit: WU-FRAMEWORK-137"
expect 1 "an adopter's claim is never resolved against the framework's registry" -- bash ia-engineering/Adapters/git-hooks/commit-msg m.txt
expect_output "claims 'WU-FRAMEWORK-137', which is not in the staged Registry/work-units.yml"

# A claim on a merge is validated whatever the merge's kind, as
# check-work-units.sh validates it in CI (SEC-IAENG-313-02). A clean merge
# still needs neither trailer.
mk415 cm415-merge
git checkout -qb side
echo side > side.txt && git add -A && git commit -q -m "side work"
git checkout -q main
echo main > main.txt && git add -A && git commit -q -m "main work"
git merge -q --no-commit --no-ff side > /dev/null 2>&1
printf "Merge branch 'side'\n\nWork Unit: WU-DEMO-999\n" > "$WORK/merge415.txt"
expect 1 "a clean merge carrying an unregistered Work Unit claim is refused" -- bash "$HOOK415" "$WORK/merge415.txt"
expect_output "claims 'WU-DEMO-999'"
printf "Merge branch 'side'\n\nWork Unit: WU-DEMO-001\n" > "$WORK/merge415.txt"
expect 0 "a clean merge carrying a registered claim and no Employee line is accepted" -- bash "$HOOK415" "$WORK/merge415.txt"
printf "Merge branch 'side'\n" > "$WORK/merge415.txt"
expect 0 "a clean merge with no claim is still accepted" -- bash "$HOOK415" "$WORK/merge415.txt"
git merge --abort

# Through git itself, hooks wired as install.sh wires them: the rehearsal's
# commit is refused and not created. `git commit <paths>` commits through a
# temporary index (GIT_INDEX_FILE), and the hook reads that one.
mk415 cm415-git
git config core.hooksPath "$SCRIPTS/../git-hooks"
echo x > x.txt && git add x.txt
msg415 "$WORK/git415.txt" "Work Unit: WU-DEMO-999"
N415="$(git rev-list --count HEAD)"
expect 1 "git commit refuses the rehearsal's unregistered Work Unit" -- git commit -q -F "$WORK/git415.txt"
expect 0 "and creates no commit" -- test "$(git rev-list --count HEAD)" = "$N415"
write_wu_registry WU-DEMO-001 WU-DEMO-002
msg415 "$WORK/git415.txt" "Work Unit: WU-DEMO-002"
expect 0 "git commit <paths> resolves against the registry those paths stage" -- git commit -q -F "$WORK/git415.txt" Registry/work-units.yml x.txt
expect 0 "and creates the commit" -- test "$(git rev-list --count HEAD)" = "$((N415 + 1))"

# ---- a merge commit-msg cannot classify still has its claims checked (WU-IAENG-429) --
#
# Issue #408, case S4-24 of the v0.0.15 acceptance. On a merge it could not
# classify, the hook printed "cannot classify this merge locally; CI will."
# and exited 0 before any rule ran. `git merge --allow-unrelated-histories` is
# such a merge: `git merge-tree` refuses unrelated histories and exits 128. So
# `Work Unit: WU-DEMO-999` was merged locally while the Work Unit Exists check
# refused the same commit, and an `Employee:` line naming no Employee passed
# as well.
#
# Checking a claim needs no classification. Each expected verdict has one of
# two sources:
#   - A REFUSAL: the rule of the CI checks, which validate a claim present
#     on a merge whatever the merge's kind (check-work-units.sh,
#     SEC-IAENG-313-02; check-employee-trailers.sh). These are also the
#     hook's own verdicts on a clean merge carrying the same lines (above).
#   - An ACCEPTANCE of a merge with no Employee line, or with no claim: the
#     design decision of WU-IAENG-429 (issue #408). The hook requires no
#     trailer of a merge it cannot classify, and leaves that to CI. That
#     verdict is not CI's: on unrelated histories, check-employee-trailers.sh
#     cannot classify the merge either, and fails closed (exit 2) on one that
#     carries no Employee line.
# A merge with no claim is accepted with the warning, as before.

section "git-hooks/commit-msg — a merge it cannot classify still has its claims checked (WU-IAENG-429, #408)"

# orph429 — a branch `orph` whose root commit shares no history with main.
# main is checked out again.
orph429() {
  git checkout -q --orphan orph
  git rm -rqf .
  echo other > other.txt && git add other.txt && git commit -q -m "chore: other root"
  git checkout -q main
}

# msg429 <file> <line...> — a merge message, each line in a paragraph of its own.
msg429() {
  local f="$1" l
  shift
  {
    printf 'Merge branch orph\n'
    for l in "$@"; do printf '\n%s\n' "$l"; done
  } > "$f"
}

mk415 cm429-unrelated
orph429
git merge -q --no-commit --no-ff --allow-unrelated-histories orph > /dev/null 2>&1
# The premise, asserted: the hook's classifier cannot classify this merge. If a
# later git merged unrelated histories by default, this section would fail
# here rather than quietly test a merge the hook can classify.
MT429=0
git merge-tree --write-tree --no-messages HEAD orph > /dev/null 2>&1 || MT429=$?
expect 0 "premise: git merge-tree exits above 1 on these unrelated histories (it exited $MT429)" -- test "$MT429" -gt 1

msg429 "$WORK/m429.txt" "Work Unit: WU-DEMO-999"
expect 1 "an unregistered Work Unit claim on a merge the hook cannot classify is refused (S4-24)" -- bash "$HOOK415" "$WORK/m429.txt"
expect_output "claims 'WU-DEMO-999', which is not in the staged Registry/work-units.yml"
expect_output "commit-msg: rejected — the 'Work Unit:' claim does not resolve"
msg429 "$WORK/m429.txt" "Work Unit: WU-DEMO"
expect 1 "a malformed Work Unit claim on the same merge is refused" -- bash "$HOOK415" "$WORK/m429.txt"
expect_output "is empty or not a Work Unit id"
msg429 "$WORK/m429.txt" "Work Unit: WU-DEMO-001" "Work Unit: WU-DEMO-001"
expect 1 "two Work Unit claims on the same merge are refused" -- bash "$HOOK415" "$WORK/m429.txt"
expect_output "rejected — 2 'Work Unit:' lines at column 0"
msg429 "$WORK/m429.txt" "Employee: executor"
expect 1 "an Employee line naming no Employee on the same merge is refused" -- bash "$HOOK415" "$WORK/m429.txt"
expect_output "commit-msg: rejected — 'Employee: executor' is not a recognized Employee."
msg429 "$WORK/m429.txt" "Work Unit: WU-DEMO-001"
expect 0 "a registered claim on the same merge, with no Employee line, is accepted" -- bash "$HOOK415" "$WORK/m429.txt"
expect_output "cannot classify this merge locally; CI will."
msg429 "$WORK/m429.txt" "Work Unit: WU-DEMO-001" "Employee: DevOps Engineer"
expect 0 "a registered claim and a valid Employee line on the same merge are accepted" -- bash "$HOOK415" "$WORK/m429.txt"
msg429 "$WORK/m429.txt"
expect 0 "the same merge with no claim is still accepted, with the warning" -- bash "$HOOK415" "$WORK/m429.txt"
expect_output "cannot classify this merge locally; CI will."
git merge --abort

# Through git itself, hooks wired as install.sh wires them: S4-24's own
# command. git keeps the merge in progress when commit-msg refuses it.
git config core.hooksPath "$SCRIPTS/../git-hooks"
H429="$(git rev-parse HEAD)"
msg429 "$WORK/git429.txt" "Work Unit: WU-DEMO-999"
expect 1 "git merge --allow-unrelated-histories refuses the unregistered claim (S4-24)" -- \
  git merge --allow-unrelated-histories --no-ff -F "$WORK/git429.txt" orph
expect_output "claims 'WU-DEMO-999', which is not in the staged Registry/work-units.yml"
expect 0 "and creates no merge" -- test "$(git rev-parse HEAD)" = "$H429"
git merge --abort
msg429 "$WORK/git429.txt" "Work Unit: WU-DEMO-001"
expect 0 "the same merge with a registered claim is created" -- \
  git merge --allow-unrelated-histories --no-ff -F "$WORK/git429.txt" orph
expect 0 "and its second parent is orph" -- test "$(git rev-parse HEAD^2)" = "$(git rev-parse orph)"

# With no claim there is nothing to check, so no roster is looked up, as on a
# clean merge and as before: a hook copied away from its framework, with no
# roster to find, still accepts the merge, with the warning.
new_repo cm429-no-roster
orph429
git merge -q --no-commit --no-ff --allow-unrelated-histories orph > /dev/null 2>&1
msg429 "$WORK/m429.txt"
expect 0 "the same merge with no claim needs no roster" -- env -u IAENG_REGISTRY -u IAENG_FRAMEWORK bash "$COPIED415" "$WORK/m429.txt"
expect_output "cannot classify this merge locally; CI will."
git merge --abort

# Git older than 2.38 (#408 left it unverified; no such git was run here).
# Its merge-tree has no --write-tree: the builtin calls usage() unless it is
# given exactly three arguments, and usage() exits 129 (git v2.37.0,
# builtin/merge-tree.c and usage.c). The hook gives it four, so every merge
# of two parents is one it cannot classify. The shim answers merge-tree as
# that git does and hands every other command to the real git. On such a git
# an ordinary merge still has its claims checked.
REAL_GIT429="$(command -v git)"
mkdir -p "$WORK/shim-git237"
cat > "$WORK/shim-git237/git" <<SHIM
#!/usr/bin/env bash
if [ "\$1" = "merge-tree" ]; then
  echo "usage: git merge-tree <base-tree> <branch1> <branch2>" >&2
  exit 129
fi
exec "$REAL_GIT429" "\$@"
SHIM
chmod +x "$WORK/shim-git237/git"

mk415 cm429-old-git
git checkout -qb side
echo side > side.txt && git add -A && git commit -q -m "side work"
git checkout -q main
echo main > main.txt && git add -A && git commit -q -m "main work"
git merge -q --no-commit --no-ff side > /dev/null 2>&1
printf "Merge branch 'side'\n\nWork Unit: WU-DEMO-999\n" > "$WORK/m429.txt"
expect 1 "git < 2.38 (merge-tree as it answers): an unregistered claim on an ordinary merge is refused" -- \
  env PATH="$WORK/shim-git237:$PATH" bash "$HOOK415" "$WORK/m429.txt"
expect_output "cannot classify this merge locally; CI will."
expect_output "claims 'WU-DEMO-999', which is not in the staged Registry/work-units.yml"
printf "Merge branch 'side'\n\nEmployee: executor\n" > "$WORK/m429.txt"
expect 1 "git < 2.38: an Employee line naming no Employee on an ordinary merge is refused" -- \
  env PATH="$WORK/shim-git237:$PATH" bash "$HOOK415" "$WORK/m429.txt"
expect_output "cannot classify this merge locally; CI will."
expect_output "commit-msg: rejected — 'Employee: executor' is not a recognized Employee."
printf "Merge branch 'side'\n\nWork Unit: WU-DEMO-001\n" > "$WORK/m429.txt"
expect 0 "git < 2.38: a registered claim on an ordinary merge is accepted, with the warning" -- \
  env PATH="$WORK/shim-git237:$PATH" bash "$HOOK415" "$WORK/m429.txt"
expect_output "cannot classify this merge locally; CI will."
printf "Merge branch 'side'\n" > "$WORK/m429.txt"
expect 0 "git < 2.38: an ordinary merge with no claim is accepted, with the warning" -- \
  env PATH="$WORK/shim-git237:$PATH" bash "$HOOK415" "$WORK/m429.txt"
expect_output "cannot classify this merge locally; CI will."
git merge --abort

# An ordinary commit, no merge in progress, still takes neither exit this
# Work Unit changed: the clean-or-unknown exit for a message with no claim,
# and the clean-or-unknown exit after Rule 4 for one with no Employee line
# (PR #444 review, round 1). The oracle is Core/MAIN_AGENT_CONDUCT.md,
# Dispatch Discipline: every commit names its Employee. Widening either exit
# to every kind but `authored` would let these through.
mk415 cm429-ordinary
printf 'chore(x): an ordinary commit\n' > "$WORK/m429.txt"
expect 1 "an ordinary commit with no claim at all is still refused for its missing Employee line" -- bash "$HOOK415" "$WORK/m429.txt"
expect_output "commit-msg: rejected — missing 'Employee: <Name>' trailer."
printf 'chore(x): an ordinary commit\n\nWork Unit: WU-DEMO-001\n' > "$WORK/m429.txt"
expect 1 "an ordinary commit with a registered claim and no Employee line is still refused" -- bash "$HOOK415" "$WORK/m429.txt"
expect_output "commit-msg: rejected — missing 'Employee: <Name>' trailer."

# -------- check-work-units.sh --message: each refusal's reason (WU-IAENG-415) --
#
# Code Review of PR #386: four fail-closed paths of --message had no test, and
# deleting any one kept a refusal but changed its reason, often to a wrong
# one. Each is called directly here and pinned by its exit (2: not evaluated,
# Standards/CODE_QUALITY_STANDARD.md, The Check Convention) and by its own
# reason. Self-contained, so the section runs alone.

section "check-work-units.sh --message — each refusal names its own reason (WU-IAENG-415)"

CWU415="$SCRIPTS/check-work-units.sh"
REAL_GIT415="$(command -v git)"

new_repo cwu415
write_employee_roster "DevOps Engineer"
write_wu_registry WU-DEMO-001
git add -A && git commit -q -m "roster and registry"
printf 'chore(x): y\n\nWork Unit: WU-DEMO-001\n\nEmployee: DevOps Engineer\n' > "$WORK/cwu415-ok.txt"
printf 'chore(x): y\n\nWork Unit: WU-DEMO-999\n\nEmployee: DevOps Engineer\n' > "$WORK/cwu415-bad.txt"
printf 'chore(x): y\n\nWork Unit: WU-OTHER-005\n\nEmployee: DevOps Engineer\n' > "$WORK/cwu415-other.txt"

expect 0 "--message resolves a registered claim against the staged registry" -- bash "$CWU415" --message "$WORK/cwu415-ok.txt"
expect_output "message -> WU-DEMO-001 (resolved)"
expect 1 "--message: an unregistered claim is a finding (exit 1)" -- bash "$CWU415" --message "$WORK/cwu415-bad.txt"
expect_output "This commit message claims 'WU-DEMO-999'"

# The message file: one guard, at the one place it is read.
expect 2 "--message: a missing message file is not evaluated (exit 2)" -- bash "$CWU415" --message "$WORK/cwu415-absent.txt"
expect_output "--message: cannot read the message file '$WORK/cwu415-absent.txt'"

# Outside any repository: GIT_CEILING_DIRECTORIES keeps git from finding one
# above the directory.
# A feeder script rather than a function: a function reached only through
# `expect` is reported unreachable by shellcheck (SC2317), as the pre-push
# feeder explains.
mkdir -p "$WORK/cwu415-norepo"
cat > "$WORK/cwu415-in.sh" <<'FEED'
dir="$1"; shift
cd "$dir" && exec bash "$@"
FEED
expect 2 "--message outside a git work tree is not evaluated (exit 2)" -- \
  env GIT_CEILING_DIRECTORIES="$WORK" bash "$WORK/cwu415-in.sh" "$WORK/cwu415-norepo" "$CWU415" --message "$WORK/cwu415-ok.txt"
expect_output "--message runs inside a git working tree"

# mktemp failing: TMPDIR names a directory that does not exist.
expect 2 "--message: a temporary copy it cannot create is not evaluated (exit 2)" -- \
  env TMPDIR="$WORK/cwu415-no-such-dir" bash "$CWU415" --message "$WORK/cwu415-ok.txt"
expect_output "could not create a temporary file to read the staged Registry/work-units.yml into"

# The staged blob unreadable: a git shim fails `cat-file blob` only, so the
# index still lists the registry.
mkdir -p "$WORK/shim415"
cat > "$WORK/shim415/git" <<SHIM
#!/usr/bin/env bash
if [ "\$1" = "cat-file" ] && [ "\$2" = "blob" ]; then exit 128; fi
exec "$REAL_GIT415" "\$@"
SHIM
chmod +x "$WORK/shim415/git"
expect 2 "--message: a staged registry it cannot read is not evaluated (exit 2)" -- \
  env PATH="$WORK/shim415:$PATH" bash "$CWU415" --message "$WORK/cwu415-ok.txt"
expect_output "the index lists Registry/work-units.yml but its content could not be read"

# IAENG_REGISTRY_WORK_UNITS, when it names an existing file, replaces the
# staged registry, as the header documents, and says so on stderr, which the
# hook shows.
printf 'work_units:\n  - id: WU-OTHER-005\n' > "$WORK/cwu415-override.yml"
expect 1 "--message: an id listed only outside the index does not resolve" -- bash "$CWU415" --message "$WORK/cwu415-other.txt"
expect 0 "--message: IAENG_REGISTRY_WORK_UNITS naming an existing file replaces the staged registry" -- \
  env IAENG_REGISTRY_WORK_UNITS="$WORK/cwu415-override.yml" bash "$CWU415" --message "$WORK/cwu415-other.txt"
expect_output "note: IAENG_REGISTRY_WORK_UNITS is set; resolving against $WORK/cwu415-override.yml"
expect 0 "the hook shows the override's note" -- \
  env IAENG_REGISTRY_WORK_UNITS="$WORK/cwu415-override.yml" bash "$SCRIPTS/../git-hooks/commit-msg" "$WORK/cwu415-other.txt"
expect_output "note: IAENG_REGISTRY_WORK_UNITS is set"
expect 1 "--message: IAENG_REGISTRY_WORK_UNITS naming a missing file falls back to the staged registry" -- \
  env IAENG_REGISTRY_WORK_UNITS="$WORK/cwu415-missing.yml" bash "$CWU415" --message "$WORK/cwu415-other.txt"
expect_output "which is not in the staged Registry/work-units.yml"

# The registry this commit records is absent: unstaged, or none at all.
new_repo cwu415-unstaged
write_wu_registry WU-DEMO-001
expect 2 "--message: a registry in the working tree only is not evaluated (exit 2)" -- bash "$CWU415" --message "$WORK/cwu415-ok.txt"
expect_output "git add Registry/work-units.yml"
rm -rf Registry
expect 2 "--message: no registry is not evaluated (exit 2)" -- bash "$CWU415" --message "$WORK/cwu415-ok.txt"
expect_output "This project has no Work Unit registry"

# ----------------------- merge attribution: check-employee-trailers.sh --------

section "check-employee-trailers.sh — merge attribution (WU-IAENG-307)"

# mk_emp_merge_repo <name> — roster committed, then main and `side` diverge.
# BASE is the roster commit. Leaves the shell on main, ready to merge side.
mk_emp_merge_repo() {
  new_repo "$1"
  write_employee_roster "Release Manager" "DevOps Engineer"
  git add -A && git commit -q -m "roster"
  BASE="$(git rev-parse HEAD)"
  git checkout -qb side
  echo side > side.txt && git add -A && git commit -q -m "side work

Employee: DevOps Engineer"
  git checkout -q main
  echo main > main.txt && git add -A && git commit -q -m "main work

Employee: DevOps Engineer"
}

mk_emp_merge_repo mrg-clean
git merge -q --no-ff side -m "Merge branch 'side'"
expect 0 "a clean merge with no trailer passes" -- bash "$CHECK_EMP" "$BASE" HEAD

mk_emp_merge_repo mrg-authored
git merge -q --no-commit --no-ff side
echo extra > extra.txt && git add extra.txt
git commit -q -m "Merge branch 'side'"
expect 1 "an authored merge with no trailer fails" -- bash "$CHECK_EMP" "$BASE" HEAD
expect_output "carries no Employee trailer"

mk_emp_merge_repo mrg-authored-ok
git merge -q --no-commit --no-ff side
echo extra > extra.txt && git add extra.txt
git commit -q -m "Merge branch 'side'

Employee: DevOps Engineer"
expect 0 "an authored merge with a valid trailer passes" -- bash "$CHECK_EMP" "$BASE" HEAD

# Conflict: both branches edit the same file differently.
mk_emp_conflict() {
  new_repo "$1"
  write_employee_roster "Release Manager" "DevOps Engineer"
  echo base > c.txt
  git add -A && git commit -q -m "roster"
  BASE="$(git rev-parse HEAD)"
  git checkout -qb side
  echo side > c.txt && git add -A && git commit -q -m "side edit

Employee: DevOps Engineer"
  git checkout -q main
  echo main > c.txt && git add -A && git commit -q -m "main edit

Employee: DevOps Engineer"
  git merge --no-commit --no-ff side > /dev/null 2>&1
  echo resolved > c.txt && git add c.txt
}

mk_emp_conflict mrg-conflict
git commit -q -m "Merge branch 'side'"
expect 1 "a conflict-resolved merge with no trailer fails" -- bash "$CHECK_EMP" "$BASE" HEAD

mk_emp_conflict mrg-conflict-ok
git commit -q -m "Merge branch 'side'

Employee: DevOps Engineer"
expect 0 "a conflict-resolved merge with a trailer passes" -- bash "$CHECK_EMP" "$BASE" HEAD

# A claim that is present is always checked, even on a merge that needs none.
mk_emp_merge_repo mrg-clean-bad
git merge -q --no-ff side -m "Merge branch 'side'

Employee: executor"
expect 1 "a clean merge carrying an invalid Employee fails" -- bash "$CHECK_EMP" "$BASE" HEAD
expect_output "is not a valid Employee name"

mk_emp_merge_repo mrg-octopus
git checkout -qb side2 "$BASE"
echo s2 > side2.txt && git add -A && git commit -q -m "side2 work

Employee: DevOps Engineer"
git checkout -q main
git merge -q --no-ff side side2 -m "Merge branches 'side', 'side2'" > /dev/null 2>&1
expect 1 "a clean octopus merge with no trailer fails (never classified)" -- bash "$CHECK_EMP" "$BASE" HEAD

mk_emp_merge_repo mrg-ours
git merge -q -s ours --no-ff side -m "Merge branch 'side'"
expect 1 "a -s ours merge that discards changes, no trailer, fails" -- bash "$CHECK_EMP" "$BASE" HEAD

# SEC-IAENG-307-01: the grandfather list is a constant inside the script. The
# check runs from the PR's own tree, so any data file in that tree is
# attacker-editable and must NOT be able to exempt a merge. The two real
# grandfathered shas are exercised by running the check over v0.0.13..develop
# (recorded in the PR), since fixture shas cannot be predicted.
mk_emp_merge_repo mrg-exception-ignored
git merge -q --no-commit --no-ff side
echo extra > extra.txt && git add extra.txt
git commit -q -m "Merge branch 'side'"
mkdir -p Registry ia-engineering/Registry
echo "$(git rev-parse HEAD) planted by the PR under test" > Registry/merge-attribution-exceptions.txt
cp Registry/merge-attribution-exceptions.txt ia-engineering/Registry/
expect 1 "an exceptions file planted in the tree does not exempt a merge" -- \
  env IAENG_MERGE_EXCEPTIONS=Registry/merge-attribution-exceptions.txt bash "$CHECK_EMP" "$BASE" HEAD
expect_output "carries no Employee trailer"

# Fail closed on a git too old to classify.
mk_emp_merge_repo mrg-old-git
git merge -q --no-ff side -m "Merge branch 'side'"
REAL_GIT="$(command -v git)"
mkdir -p "$WORK/shim-old"
cat > "$WORK/shim-old/git" <<SHIM
#!/usr/bin/env bash
if [ "\$1" = "version" ]; then echo "git version 2.39.5"; exit 0; fi
exec "$REAL_GIT" "\$@"
SHIM
chmod +x "$WORK/shim-old/git"
# 2.39, not anything older: it has merge-tree --write-tree but not
# --attr-source, so it pins the floor the attribute pin raised to 2.40
# (SEC-IAENG-313-01).
expect 2 "git older than 2.40 fails closed" -- env PATH="$WORK/shim-old:$PATH" bash "$CHECK_EMP" "$BASE" HEAD
expect_output "cannot classify"
expect_output "2.40"

# Fail closed: a git whose merge-tree errors must not turn into a pass.
mk_emp_merge_repo mrg-shim
git merge -q --no-ff side -m "Merge branch 'side'"
REAL_GIT="$(command -v git)"
mkdir -p "$WORK/shim"
cat > "$WORK/shim/git" <<SHIM
#!/usr/bin/env bash
# Any argument, not just \$1: the classifier calls
# 'git --attr-source=<tree> merge-tree', so merge-tree is not first.
for a in "\$@"; do [ "\$a" = "merge-tree" ] && exit 128; done
exec "$REAL_GIT" "\$@"
SHIM
chmod +x "$WORK/shim/git"
expect 2 "a merge the classifier cannot run on fails closed" -- env PATH="$WORK/shim:$PATH" bash "$CHECK_EMP" "$BASE" HEAD
expect_output "could not be classified"

# ----------------------- merge attribution: check-work-units.sh ---------------

section "check-work-units.sh — merge attribution (WU-IAENG-313, PT2-03)"

# mk_wu_merge_repo <name> — registry committed, then main and `side` diverge,
# each with a registered Work Unit trailer. BASE is the registry commit.
# Leaves the shell on main, ready to merge side.
mk_wu_merge_repo() {
  new_repo "$1"
  write_wu_registry WU-TEST-001 WU-TEST-002
  git add -A && git commit -q -m "registry"
  BASE="$(git rev-parse HEAD)"
  git checkout -qb side
  echo side > side.txt && git add -A && git commit -q -m "side work

Work Unit: WU-TEST-001"
  git checkout -q main
  echo main > main.txt && git add -A && git commit -q -m "main work

Work Unit: WU-TEST-001"
}

mk_wu_merge_repo wmrg-clean
git merge -q --no-ff side -m "Merge branch 'side'"
expect 0 "a clean merge with no Work Unit trailer passes" -- bash "$CHECK_WU" "$BASE" HEAD
expect_output "merge, no content of its own"

# This is the PT2-03 repro: before WU-IAENG-313 the script ran
# `git rev-list --no-merges`, never saw the merge, and exited 0 here.
mk_wu_merge_repo wmrg-authored
git merge -q --no-commit --no-ff side
echo extra > extra.txt && git add extra.txt
git commit -q -m "Merge branch 'side'"
expect 1 "an authored merge with no Work Unit trailer fails" -- bash "$CHECK_WU" "$BASE" HEAD
expect_output "Merge "
expect_output "carries no 'Work Unit: <WU-ID>' trailer"

mk_wu_merge_repo wmrg-authored-ok
git merge -q --no-commit --no-ff side
echo extra > extra.txt && git add extra.txt
git commit -q -m "Merge branch 'side'

Work Unit: WU-TEST-002"
expect 0 "an authored merge with a registered Work Unit trailer passes" -- bash "$CHECK_WU" "$BASE" HEAD

mk_wu_merge_repo wmrg-authored-unregistered
git merge -q --no-commit --no-ff side
echo extra > extra.txt && git add extra.txt
git commit -q -m "Merge branch 'side'

Work Unit: WU-TEST-999"
expect 1 "an authored merge naming an unregistered Work Unit fails" -- bash "$CHECK_WU" "$BASE" HEAD
expect_output "WU-TEST-999"

new_repo wmrg-conflict
write_wu_registry WU-TEST-001
echo base > c.txt
git add -A && git commit -q -m "registry"
BASE="$(git rev-parse HEAD)"
git checkout -qb side
echo side > c.txt && git add -A && git commit -q -m "side edit

Work Unit: WU-TEST-001"
git checkout -q main
echo main > c.txt && git add -A && git commit -q -m "main edit

Work Unit: WU-TEST-001"
git merge --no-commit --no-ff side > /dev/null 2>&1
echo resolved > c.txt && git add c.txt
git commit -q -m "Merge branch 'side'"
expect 1 "a conflict-resolved merge with no Work Unit trailer fails" -- bash "$CHECK_WU" "$BASE" HEAD

mk_wu_merge_repo wmrg-octopus
git checkout -qb side2 "$BASE"
echo s2 > side2.txt && git add -A && git commit -q -m "side2 work

Work Unit: WU-TEST-001"
git checkout -q main
git merge -q --no-ff side side2 -m "Merge branches 'side', 'side2'" > /dev/null 2>&1
expect 1 "a clean octopus merge with no Work Unit trailer fails (never classified)" -- bash "$CHECK_WU" "$BASE" HEAD

mk_wu_merge_repo wmrg-ours
git merge -q -s ours --no-ff side -m "Merge branch 'side'"
expect 1 "a -s ours merge, no Work Unit trailer, fails" -- bash "$CHECK_WU" "$BASE" HEAD

# Fail closed on a git too old to classify.
mk_wu_merge_repo wmrg-old-git
git merge -q --no-ff side -m "Merge branch 'side'"
expect 2 "git older than 2.40 fails closed (work units)" -- env PATH="$WORK/shim-old:$PATH" bash "$CHECK_WU" "$BASE" HEAD
expect_output "cannot classify"
expect_output "2.40"

# Fail closed: a git whose merge-tree errors must not turn into a pass.
mk_wu_merge_repo wmrg-shim
git merge -q --no-ff side -m "Merge branch 'side'"
expect 2 "a merge the classifier cannot run on fails closed (work units)" -- env PATH="$WORK/shim:$PATH" bash "$CHECK_WU" "$BASE" HEAD
expect_output "could not be classified"

# The grandfather list is a constant inside the script, never a data file
# (SEC-IAENG-307-01). Fixture shas cannot be predicted, so the mechanism is
# exercised on a COPY of the scripts whose constant names the fixture merge.
# The two real grandfathered shas are exercised by running the check over
# v0.0.13..develop, recorded in the PR.
mk_wu_merge_repo wmrg-grandfathered
git merge -q --no-commit --no-ff side
echo extra > extra.txt && git add extra.txt
git commit -q -m "Merge branch 'side'"
GF_SHA="$(git rev-parse HEAD)"
mkdir -p "$WORK/gf-scripts"
cp "$CHECK_WU" "$SCRIPTS/merge-classify.sh" "$WORK/gf-scripts/"
sed -i "s/^readonly GRANDFATHERED_MERGES=\"/readonly GRANDFATHERED_MERGES=\"$GF_SHA /" "$WORK/gf-scripts/check-work-units.sh"
expect 0 "a grandfathered authored merge passes" -- bash "$WORK/gf-scripts/check-work-units.sh" "$BASE" HEAD
expect_output "grandfathered"
expect 1 "the same merge fails without the constant naming it" -- bash "$CHECK_WU" "$BASE" HEAD

# A grandfathered merge is skipped before the any-merge claim validation: its
# Work Unit line is history, not a claim the check vouches for (d097e2ed, the
# v0.0.13 back-merge, claims a never-registered WU-IAENG-259).
mk_wu_merge_repo wmrg-grandfathered-claim
git merge -q --no-ff side -m "Merge branch 'side'

Work Unit: WU-TEST-999"
GFC_SHA="$(git rev-parse HEAD)"
mkdir -p "$WORK/gfc-scripts"
cp "$CHECK_WU" "$SCRIPTS/merge-classify.sh" "$WORK/gfc-scripts/"
sed -i "s/^readonly GRANDFATHERED_MERGES=\"/readonly GRANDFATHERED_MERGES=\"$GFC_SHA /" "$WORK/gfc-scripts/check-work-units.sh"
expect 0 "a grandfathered merge's unregistered Work Unit claim is not judged" -- bash "$WORK/gfc-scripts/check-work-units.sh" "$BASE" HEAD
expect_output "grandfathered"
expect 1 "the same claim fails without the constant naming it" -- bash "$CHECK_WU" "$BASE" HEAD
expect_output "WU-TEST-999"

# The shipped list is exactly these three shas: widening it is a control
# change that must name itself here.
GF_SHIPPED="$(sed -n 's/^readonly GRANDFATHERED_MERGES="\(.*\)"$/\1/p' "$CHECK_WU" | tr ' ' '\n' | sort | tr '\n' ' ')"
expect 0 "check-work-units.sh grandfathers exactly the three known merges" -- \
  test "$GF_SHIPPED" = "3babf69d9664ddb590acd7381a99fa90d1e40f70 93c850a754a26a050b621d52ac1881645d21be5f d097e2ed66e3e2c45454725664b20abd94b07968 "

# A data file planted in the tree must not exempt a merge.
mkdir -p Registry ia-engineering/Registry
echo "$GF_SHA planted by the PR under test" > Registry/merge-attribution-exceptions.txt
cp Registry/merge-attribution-exceptions.txt ia-engineering/Registry/
expect 1 "an exceptions file planted in the tree does not exempt a merge (work units)" -- \
  env IAENG_MERGE_EXCEPTIONS=Registry/merge-attribution-exceptions.txt bash "$CHECK_WU" "$BASE" HEAD

# The classifier is sourced; its absence must fail closed, not pass.
mkdir -p "$WORK/no-helper"
cp "$CHECK_WU" "$WORK/no-helper/"
expect 2 "a missing merge-classify.sh fails closed (work units)" -- bash "$WORK/no-helper/check-work-units.sh" "$BASE" HEAD
expect_output "merge-classify.sh not found"
cp "$CHECK_EMP" "$WORK/no-helper/"
expect 2 "a missing merge-classify.sh fails closed (employee trailers)" -- bash "$WORK/no-helper/check-employee-trailers.sh" "$BASE" HEAD
expect_output "merge-classify.sh not found"

# SEC-IAENG-313-02: a Work Unit claim present on a merge is validated whatever
# the classification, as an Employee claim is. A clean merge needs no trailer,
# but one naming an unregistered Work Unit is a false record in the history.
mk_wu_merge_repo wmrg-clean-unregistered
git merge -q --no-ff side -m "Merge branch 'side'

Work Unit: WU-TEST-999"
expect 1 "a clean merge naming an unregistered Work Unit fails" -- bash "$CHECK_WU" "$BASE" HEAD
expect_output "WU-TEST-999"

mk_wu_merge_repo wmrg-clean-registered
git merge -q --no-ff side -m "Merge branch 'side'

Work Unit: WU-TEST-002"
expect 0 "a clean merge naming a registered Work Unit passes" -- bash "$CHECK_WU" "$BASE" HEAD
expect_output "WU-TEST-002 (resolved)"

# SEC-IAENG-313-01: the automatic merge must not read merge drivers from the
# tree under review. With `* merge=union` committed, git resolves the conflict
# by concatenation; an unpinned merge-tree reproduces that same tree and calls
# the merge clean. Pinned to the empty tree's attributes, it conflicts, and the
# merge is authored — as a hand resolution of that shape is.
mk_union_merge_repo() {
  new_repo "$1"
  write_wu_registry WU-TEST-001
  write_employee_roster "DevOps Engineer"
  echo '* merge=union' > .gitattributes
  echo base > c.txt
  git add -A && git commit -q -m "registry"
  BASE="$(git rev-parse HEAD)"
  git checkout -qb side
  echo side > c.txt && git add -A && git commit -q -m "side edit

Work Unit: WU-TEST-001
Employee: DevOps Engineer"
  git checkout -q main
  echo main > c.txt && git add -A && git commit -q -m "main edit

Work Unit: WU-TEST-001
Employee: DevOps Engineer"
  git merge --no-commit --no-ff side > /dev/null 2>&1
  git add -A
  git commit -q -m "Merge branch 'side'"
}

mk_union_merge_repo wmrg-union
expect 1 "a union-attribute merge is classified authored (work units)" -- bash "$CHECK_WU" "$BASE" HEAD
expect_output "carries no 'Work Unit: <WU-ID>' trailer"
expect 1 "a union-attribute merge is classified authored (employee trailers)" -- bash "$CHECK_EMP" "$BASE" HEAD
expect_output "carries no Employee trailer"

# A range whose only commit is an authored merge: nothing non-merge to check,
# which the script says, and the merge is still held to the rule. The base is
# the merged branch's tip, so the merge is the sole commit in the range.
new_repo wmrg-merge-only-authored
write_wu_registry WU-TEST-001
git add -A && git commit -q -m "registry"
git checkout -qb develop
echo side > side.txt && git add -A && git commit -q -m "authored work

Work Unit: WU-TEST-001"
git checkout -q main
git merge -q --no-commit --no-ff develop
echo extra > extra.txt && git add extra.txt
git commit -q -m "Merge develop into main"
BASE="$(git rev-parse develop)"
expect 1 "a range of one authored merge and no other commit fails" -- bash "$CHECK_WU" "$BASE" HEAD
expect_output "No non-merge commits to check."
expect_output "carries no 'Work Unit: <WU-ID>' trailer"

# CDPATH: with an exported CDPATH, a bare `cd <relative-dir>` resolves through
# it and PRINTS the directory, which a $(cd ... && pwd) capture then holds
# twice — the helper is "not found" and a correct check fails. Invoked by a
# relative path, exactly as a host's job step would.
mk_wu_merge_repo wmrg-cdpath
git merge -q --no-ff side -m "Merge branch 'side'"
mkdir -p tools
cp "$CHECK_WU" "$SCRIPTS/merge-classify.sh" tools/
expect 0 "CDPATH=. with a relative invocation still finds the helper (work units)" -- \
  env CDPATH=. bash tools/check-work-units.sh "$BASE" HEAD
expect_output "merge, no content of its own"

mk_emp_merge_repo mrg-cdpath
git merge -q --no-ff side -m "Merge branch 'side'"
mkdir -p tools
cp "$CHECK_EMP" "$SCRIPTS/merge-classify.sh" tools/
expect 0 "CDPATH=. with a relative invocation still finds the helper (employee trailers)" -- \
  env CDPATH=. bash tools/check-employee-trailers.sh "$BASE" HEAD
expect_output "merge, no content of its own"

# ------------------------------------------ check-inline-suppression.sh -------

CHECK_SUP="$SCRIPTS/check-inline-suppression.sh"

section "check-inline-suppression.sh"

# Directive strings are BUILT BY CONCATENATION. This file is itself a code file
# in the diff of the Pull Request that adds it, and the check it tests scans
# added lines: a literal directive here would be a finding against its own test.
# (The hook's test corpus under hooks/tests/ is exempt by path; this file is
# not, and that is deliberate — code is never exempt.)
D_NOQA="$(printf '%s%s' '#' ' noqa')"
D_NOQA_UPPER="$(printf '%s' "$D_NOQA" | tr '[:lower:]' '[:upper:]')"
D_ESLINT="$(printf '%s%s' '// eslint' '-disable-next-line no-console')"
D_SKIP="$(printf '%s%s' 'it.' 'skip("does a thing", () => {})')"
D_SHELLCHECK="$(printf '%s%s' '# shellcheck' ' disable=SC2034')"
TAB="$(printf '\t')"

# expect_output_absent <string> — the mirror of expect_output.
expect_output_absent() {
  TOTAL=$((TOTAL + 1))
  if grep -qF -- "$1" <<< "$LAST_OUTPUT"; then
    printf '   FAIL output unexpectedly contains: %s\n' "$1"
    printf '%s\n' "$LAST_OUTPUT" | sed 's/^/        | /'
    FAILED=$((FAILED + 1))
    return 1
  fi
  [ -n "$VERBOSE" ] && printf '   ok   output does not contain: %s\n' "$1"
  return 0
}

# sup_repo <name>  — a repository whose HEAD is the base of the change under test.
sup_repo() { new_repo "$1"; SBASE="$(git rev-parse HEAD)"; }

# sup_commit <path> <content>  — writes the file (parents created) and commits it.
sup_commit() {
  mkdir -p "$(dirname "$1")"
  printf '%s\n' "$2" > "$1"
  git add -A
  git commit -q -m "change $1"
}

sup_repo sup-clean
sup_commit a.py 'x = 1'
expect 0 "a change with no directive is clean" -- bash "$CHECK_SUP" "$SBASE" HEAD
expect_output "clean"
expect_output "1 added line(s)"
expect_output "against 5 pattern(s)"

sup_repo sup-flag
sup_commit a.py "x = 1  $D_NOQA"
expect 1 "a directive on an added line is a finding" -- bash "$CHECK_SUP" "$SBASE" HEAD
expect_output "a.py:1: python-lint-suppression:"

sup_repo sup-lineno
sup_commit a.py "$(printf 'a = 1\nb = 2\nc = 3  %s\nd = 4' "$D_NOQA")"
expect 1 "the reported line number is the line in the new file" -- bash "$CHECK_SUP" "$SBASE" HEAD
expect_output "a.py:3: "

sup_repo sup-case
sup_commit a.py "x = 1  $D_NOQA_UPPER"
expect 1 "matching is case-insensitive" -- bash "$CHECK_SUP" "$SBASE" HEAD

sup_repo sup-js
sup_commit src/app.ts "$D_ESLINT"
expect 1 "a directive from another row of the pattern file is reported with that row's label" -- bash "$CHECK_SUP" "$SBASE" HEAD
expect_output "src/app.ts:1: js-ts-suppression:"

sup_repo sup-shell
sup_commit tools/x.sh "$D_SHELLCHECK"
expect 1 "a shell-lint directive is a finding" -- bash "$CHECK_SUP" "$SBASE" HEAD
expect_output "other-suppression"

sup_repo sup-skip
sup_commit spec/a.test.js "$D_SKIP"
expect 1 "a skipped test is a finding" -- bash "$CHECK_SUP" "$SBASE" HEAD
expect_output "skipped-or-focused-test"

sup_repo sup-md
sup_commit README.md "Do not write $D_NOQA in code."
expect 0 "documentation quoting a directive is exempt" -- bash "$CHECK_SUP" "$SBASE" HEAD
expect_output "1 exempt"

sup_repo sup-finalext
sup_commit notes.md.py "x = 1  $D_NOQA"
expect 1 "the extension exemption reads the FINAL extension: notes.md.py is code" -- bash "$CHECK_SUP" "$SBASE" HEAD

sup_repo sup-hooktests
sup_commit Adapters/ai-runtimes/claude-code/hooks/tests/cases.sh "x = 1  $D_NOQA"
expect 0 "a file under hooks/tests/ is exempt" -- bash "$CHECK_SUP" "$SBASE" HEAD

sup_repo sup-patternfile
sup_commit Adapters/scripts/suppression-patterns.tsv "python-lint-suppression${TAB}$D_NOQA"
expect 0 "the pattern file itself is exempt" -- bash "$CHECK_SUP" "$SBASE" HEAD

sup_repo sup-generated
printf 'gen.js linguist-generated=true\n' > .gitattributes
printf '%s\n' "$D_ESLINT" > gen.js
git add -A && git commit -q -m "generated file"
expect 0 "a linguist-generated file is exempt" -- bash "$CHECK_SUP" "$SBASE" HEAD

sup_repo sup-removed
sup_commit a.py "x = 1  $D_NOQA"
SBASE="$(git rev-parse HEAD)"
sup_commit b.py 'y = 2'
sup_commit a.py 'x = 1'
expect 0 "a directive already present, or removed, is not an added line" -- bash "$CHECK_SUP" "$SBASE" HEAD

sup_repo sup-evilmerge
git switch -q -c side
sup_commit side.txt 'side'
git switch -q main
sup_commit main.txt 'main'
SBASE="$(git rev-parse HEAD)"
git merge -q --no-commit --no-ff side
printf '%s\n' "x = 1  $D_NOQA" > evil.py
git add evil.py
git commit -q -m "Merge branch 'side'"
expect 1 "content authored in a merge commit is scanned (merge-base diff)" -- bash "$CHECK_SUP" "$SBASE" HEAD
expect_output "evil.py:1: "

sup_repo sup-big
{ printf '%s\n' "x = 1  $D_NOQA"; yes 'filler line padding padding padding padding' | head -n 30000; } > big.py
git add -A && git commit -q -m "big file"
expect 1 "a directive on line 1 of a payload larger than the pipe buffer is still found" -- bash "$CHECK_SUP" "$SBASE" HEAD

sup_repo sup-truncate
LONG="$(printf 'Z%.0s' $(seq 1 400))"
sup_commit a.py "x = 1  $D_NOQA $LONG"
expect 1 "a long line is reported truncated" -- bash "$CHECK_SUP" "$SBASE" HEAD
expect_output_absent "$(printf 'Z%.0s' $(seq 1 250))"

sup_repo sup-allow
mkdir -p .ia-engineering
printf '^a\\.py$%s%s%s%s\n' "$TAB" 'x = 1' "$TAB" 'the tool reports a false positive that configuration cannot scope' > .ia-engineering/suppression.allow
sup_commit a.py "x = 1  $D_NOQA"
expect 0 "a finding matched by an allow entry with a reason is allowed" -- bash "$CHECK_SUP" "$SBASE" HEAD
expect_output "1 allowed"

sup_repo sup-allow-noreason
mkdir -p .ia-engineering
printf '^a\\.py$%s%s%s\n' "$TAB" 'x = 1' "$TAB" > .ia-engineering/suppression.allow
sup_commit a.py "x = 1  $D_NOQA"
expect 2 "an allow entry with an empty reason is invalid and fails the check" -- bash "$CHECK_SUP" "$SBASE" HEAD
expect_output "empty reason"

sup_repo sup-allow-twofields
mkdir -p .ia-engineering
printf '^a\\.py$%s%s\n' "$TAB" 'x = 1' > .ia-engineering/suppression.allow
sup_commit a.py "x = 1  $D_NOQA"
expect 2 "an allow entry with fewer than three fields is invalid" -- bash "$CHECK_SUP" "$SBASE" HEAD
expect_output "fewer than three fields"

sup_repo sup-allow-otherpath
mkdir -p .ia-engineering
printf '^other\\.py$%s%s%s%s\n' "$TAB" 'x = 1' "$TAB" 'a reason for a different file' > .ia-engineering/suppression.allow
sup_commit a.py "x = 1  $D_NOQA"
expect 1 "an allow entry whose path expression does not match allows nothing" -- bash "$CHECK_SUP" "$SBASE" HEAD

sup_repo sup-badref
expect 2 "an unresolvable ref fails: nothing was established" -- bash "$CHECK_SUP" "$SBASE" no-such-ref
expect_output "nothing was established"

sup_repo sup-staged
printf '%s\n' "x = 1  $D_NOQA" > a.py
git add a.py
expect 1 "--staged reports a directive in the index" -- bash "$CHECK_SUP" --staged
expect_output "a.py:1: python-lint-suppression:"
git reset -q
rm -f a.py
printf 'x = 1\n' > b.py
git add b.py
expect 0 "--staged is clean when the index holds no directive" -- bash "$CHECK_SUP" --staged

sup_repo sup-nopatterns
mkdir -p "$WORK/sup-noscripts"
cp "$CHECK_SUP" "$WORK/sup-noscripts/"
sup_commit a.py 'x = 1'
expect 2 "a missing pattern file fails closed" -- bash "$WORK/sup-noscripts/check-inline-suppression.sh" "$SBASE" HEAD
expect_output "is missing"

# --- Review findings (SEC-01..07, CR): each case below failed before its fix. ----

# plumb <mode> <path> <content>  — puts a blob in the index at <path> without a
# working-tree file, so a path git allows and a filesystem may not (a newline in
# the name, a symlink on a host without them) is testable everywhere.
plumb() {
  local sha
  sha="$(printf '%s\n' "$3" | git hash-object -w --stdin)"
  git update-index --add --cacheinfo "$1" "$sha" "$2"
}

# SEC-01 (High): the exempt list was newline-separated, so a file NAMED
# "<real path>\n<x>.md" exempted the real file as well. Any newline in a path is
# now refused: a list that cannot represent a name has established nothing.
sup_repo sup-newline
# git on Windows refuses such a name in the index, so the tree is built with
# mktree and committed with commit-tree; no working-tree file is involved.
NL_SHA="$(printf 'x = 1  %s\n' "$D_NOQA" | git hash-object -w --stdin)"
NL_CLEAN="$(printf 'y = 2\n' | git hash-object -w --stdin)"
NL_TREE="$(printf '100644 blob %s\treal.py\x00100644 blob %s\treal.py\nz.md\x00' "$NL_SHA" "$NL_CLEAN" | git mktree -z)"
git update-ref refs/heads/main "$(git commit-tree "$NL_TREE" -p HEAD -m 'newline in a path')"
expect 2 "SEC-01: a path containing a newline is refused, not used to exempt another file" -- bash "$CHECK_SUP" "$SBASE" HEAD
expect_output "newline"

# SEC-02 (High): a file git classifies as binary (a NUL byte, or -diff /
# binary in .gitattributes) prints "Binary files differ" and no lines, so its
# directive was never scanned. --text makes git print the lines.
sup_repo sup-binary-nul
{ printf 'x = 1  %s\n' "$D_NOQA"; printf '\0\0\0\n'; } > bin.py
git add -A && git commit -q -m "binary by NUL"
expect 1 "SEC-02: a file with a NUL byte is scanned as text" -- bash "$CHECK_SUP" "$SBASE" HEAD
expect_output "bin.py:1: "

sup_repo sup-binary-attr
printf '*.dat -diff\n' > .gitattributes
printf 'x = 1  %s\n' "$D_NOQA" > a.dat
git add -A && git commit -q -m "binary by attribute"
expect 1 "SEC-02: a file marked -diff in .gitattributes is scanned as text" -- bash "$CHECK_SUP" "$SBASE" HEAD

# SEC-03 (High): a type change (symlink -> regular file) is diff-filter T, which
# the filter did not list.
sup_repo sup-typechange
plumb 120000 a.py "target.txt"
git commit -q -m "a symlink"
SBASE="$(git rev-parse HEAD)"
plumb 100644 a.py "x = 1  $D_NOQA"
plumb 100644 b.py "y = 2"
git commit -q -m "symlink becomes a file"
expect 1 "SEC-03: a symlink replaced by a regular file is scanned" -- bash "$CHECK_SUP" "$SBASE" HEAD
expect_output "a.py:1: "

# SEC-04 (Medium): */hooks/tests/* exempted ANY hooks/tests directory. Only the
# framework's own corpus is exempt, in-tree or under an adopter's ia-engineering/.
sup_repo sup-hooktests-anywhere
sup_commit src/hooks/tests/x.sh "x = 1  $D_NOQA"
expect 1 "SEC-04: an unrelated src/hooks/tests/ directory is not exempt" -- bash "$CHECK_SUP" "$SBASE" HEAD

sup_repo sup-hooktests-submodule
sup_commit ia-engineering/Adapters/ai-runtimes/claude-code/hooks/tests/x.sh "x = 1  $D_NOQA"
expect 0 "SEC-04: the framework's corpus under ia-engineering/ stays exempt" -- bash "$CHECK_SUP" "$SBASE" HEAD

sup_repo sup-patternfile-elsewhere
sup_commit evil/Adapters/scripts/suppression-patterns.tsv "python-lint-suppression${TAB}$D_NOQA"
expect 1 "SEC-04: a file that merely ends in the pattern file's path is not exempt" -- bash "$CHECK_SUP" "$SBASE" HEAD

# SEC-05 (Low): git appends a TAB to the "+++ b/<path>" header when the path
# contains a space, which became part of the reported (and allow-matched) path.
sup_repo sup-space
sup_commit "my file.py" "x = 1  $D_NOQA"
expect 1 "SEC-05: a path with a space is reported without a trailing TAB" -- bash "$CHECK_SUP" "$SBASE" HEAD
expect_output "my file.py:1: "

# SEC-07 (Low): an allow entry must not be a blanket. A path expression is
# anchored ^...$, and neither expression may match the empty string.
sup_repo sup-allow-blanket
mkdir -p .ia-engineering
printf '.%s.%sa reason\n' "$TAB" "$TAB" > .ia-engineering/suppression.allow
sup_commit a.py "x = 1  $D_NOQA"
expect 2 "SEC-07: an allow entry of . TAB . excuses nothing and is invalid" -- bash "$CHECK_SUP" "$SBASE" HEAD
expect_output "anchored"

sup_repo sup-allow-unanchored
mkdir -p .ia-engineering
printf 'a\\.py%sx = 1%sa reason\n' "$TAB" "$TAB" > .ia-engineering/suppression.allow
sup_commit a.py "x = 1  $D_NOQA"
expect 2 "SEC-07: an allow path expression that is not anchored is invalid" -- bash "$CHECK_SUP" "$SBASE" HEAD
expect_output "anchored"

sup_repo sup-allow-emptymatch
mkdir -p .ia-engineering
printf '^a\\.py$%s.*%sa reason\n' "$TAB" "$TAB" > .ia-engineering/suppression.allow
sup_commit a.py "x = 1  $D_NOQA"
expect 2 "SEC-07: an allow line expression that matches the empty string is invalid" -- bash "$CHECK_SUP" "$SBASE" HEAD
expect_output "empty string"

# Tripwire: one positive sample per row of the REAL pattern file. A pattern that
# was mistyped into something that never matches is otherwise a control that
# passes every test written against a different, working pattern.
sample_for() {
  case "$1" in
    python-lint-suppression)  printf 'x = 1  %s' "$D_NOQA" ;;
    js-ts-suppression)        printf '%s' "$D_ESLINT" ;;
    other-suppression)        printf '%s' "$D_SHELLCHECK" ;;
    skipped-or-focused-test)  printf '%s' "$D_SKIP" ;;
    swallowed-exception)      printf 'except:' ;;
    *) return 1 ;;
  esac
}
sup_repo sup-tripwire
TW_MISSING=""
while IFS= read -r row || [ -n "$row" ]; do
  case "$row" in ''|'#'*) continue ;; esac
  lbl="${row%%"$TAB"*}"
  if s="$(sample_for "$lbl")"; then printf '%s\n' "$s" > "tw_$lbl.py"; else TW_MISSING="$TW_MISSING $lbl"; fi
done < "$SCRIPTS/suppression-patterns.tsv"
git add -A && git commit -q -m "one sample per pattern"
expect 0 "tripwire: every row of the real pattern file has a sample here (add one with the row)" -- test -z "$TW_MISSING"
expect 1 "tripwire: the samples are found" -- bash "$CHECK_SUP" "$SBASE" HEAD
while IFS= read -r row || [ -n "$row" ]; do
  case "$row" in ''|'#'*) continue ;; esac
  lbl="${row%%"$TAB"*}"
  expect_output "tw_$lbl.py:1: $lbl:"
done < "$SCRIPTS/suppression-patterns.tsv"

# Code review: the exits nobody had a case for.
sup_repo sup-backmerge
git switch -q -c side
git switch -q main
sup_commit m.txt 'main moves on'
git switch -q side
git merge -q --no-ff main -m "Merge main into side"
expect 0 "a back-merge (empty diff, no non-merge commit) passes and says why" -- bash "$CHECK_SUP" main HEAD
expect_output "lists no files"

sup_repo sup-emptycommit
git commit -q --allow-empty -m "changes nothing"
expect 2 "a non-merge commit that changed nothing fails closed" -- bash "$CHECK_SUP" "$SBASE" HEAD
expect_output "lists no files"

expect 2 "no arguments is a usage error" -- bash "$CHECK_SUP"
expect 2 "one argument is a usage error" -- bash "$CHECK_SUP" onlyone
expect 2 "--staged with an extra argument is a usage error" -- bash "$CHECK_SUP" --staged extra

sup_repo sup-badpatterns
mkdir -p "$WORK/sup-emptypat" "$WORK/sup-malformedpat"
cp "$CHECK_SUP" "$WORK/sup-emptypat/"
cp "$CHECK_SUP" "$WORK/sup-malformedpat/"
printf '# nothing but a comment\n\n' > "$WORK/sup-emptypat/suppression-patterns.tsv"
printf 'label-without-a-tab\n' > "$WORK/sup-malformedpat/suppression-patterns.tsv"
sup_commit a.py 'x = 1'
expect 2 "a pattern file with no rows fails closed" -- bash "$WORK/sup-emptypat/check-inline-suppression.sh" "$SBASE" HEAD
expect_output "holds no patterns"
expect 2 "a pattern row without a TAB fails closed" -- bash "$WORK/sup-malformedpat/check-inline-suppression.sh" "$SBASE" HEAD
expect_output "without a TAB"

# The allow file is committed knowledge, and .ia-engineering/* is ignored. Without
# the exception an allow entry would sit on one machine and CI would never see it.
expect 1 "the allow file is not gitignored (exception in .gitignore)" -- git -C "$SCRIPTS/../.." check-ignore -q .ia-engineering/suppression.allow

section "data-policy-scan.sh — merge-authored content and binary-classified files (WU-IAENG-312)"

DPS="$SCRIPTS/data-policy-scan.sh"
# Secret-shaped strings are BUILT BY CONCATENATION: the repo's own scanners and
# hooks refuse the literal shape, and this file is in the diff they scan.
DP_AWS="$(printf '%s%s' 'AKIA' 'ABCDEFGHIJKLMNOP')"
DP_SECRET_LINE="aws_access_key_id = $DP_AWS"

# dp_conflict_repo <name> [<.gitattributes line>] — base, then feat and main
# both rewrite app.conf, then `git merge feat` on main stops with a conflict.
# BASE is the shared ancestor. The optional attribute line is committed in base.
dp_conflict_repo() {
  new_repo "$1"
  printf 'mode=base\n' > app.conf
  [ -z "${2:-}" ] || printf '%s\n' "$2" > .gitattributes
  git add -A && git commit -qm "base"
  BASE="$(git rev-parse HEAD)"
  git checkout -qb feat
  printf 'mode=feat\n' > app.conf
  git commit -qam "feat edits app.conf"
  git checkout -q main
  printf 'mode=main\n' > app.conf
  git commit -qam "main edits app.conf"
  git merge feat >/dev/null 2>&1 || true
}

# PT2-01: the secret is written only in the merge resolution.
dp_conflict_repo dp-evil-resolution
printf '%s\n' "$DP_SECRET_LINE" > app.conf
git add app.conf && git commit -qm "Merge feat (resolved)"
expect 1 "PT2-01: a secret written in a conflict resolution is refused in --history" -- bash "$DPS" --history "$BASE..HEAD"
expect_output "app.conf:1"
expect_output "aws-access-key-id"
expect_output_absent "$DP_AWS"

dp_conflict_repo dp-ordinary-control
git merge --abort
printf '%s\n' "$DP_SECRET_LINE" > app.conf
git commit -qam "ordinary commit with the same line"
expect 1 "control: the same line as an ordinary commit is refused" -- bash "$DPS" --history "$BASE..HEAD"

# A merge that adds a NEW file the conflict-free way: `merge --no-commit`, then
# write into the index before committing.
new_repo dp-evil-newfile
BASE="$(git rev-parse HEAD)"
git checkout -qb feat
echo f > f.txt && git add -A && git commit -qm "feat"
git checkout -q main
echo m > m.txt && git add -A && git commit -qm "main"
git merge --no-commit --no-ff feat >/dev/null 2>&1
printf '%s\n' "$DP_SECRET_LINE" > smuggled.conf
git add smuggled.conf && git commit -qm "Merge feat"
expect 1 "PT2-01: a line in a file the merge itself adds is refused" -- bash "$DPS" --history "$BASE..HEAD"
expect_output "smuggled.conf:1"

# A PATH the merge itself adds, whose blob already exists on the excluded side
# (an empty file: the empty blob exists from the first empty file onwards).
# The object walk never lists it, and `log --name-only` skips merges unless
# told how to diff them — so the path was classified by neither source.
new_repo dp-evil-path-only
: > placeholder.txt
git add -A && git commit -qm "an empty file, so the empty blob exists"
BASE="$(git rev-parse HEAD)"
git checkout -qb feat
echo f > f.txt && git add -A && git commit -qm "feat"
git checkout -q main
echo m > m.txt && git add -A && git commit -qm "main"
git merge --no-commit --no-ff feat >/dev/null 2>&1
: > .env
git add .env && git commit -qm "Merge feat"
expect 1 "PT2-01: a refused path the merge itself adds (pre-existing blob) is refused" -- bash "$DPS" --history "$BASE..HEAD"
expect_output "REFUSED  .env"

# Pre-commit path: a conflicted merge's staged resolution is an ordinary
# `diff --cached` against HEAD, so it was already scanned. Pinned, not assumed.
dp_conflict_repo dp-staged-resolution
printf '%s\n' "$DP_SECRET_LINE" > app.conf
git add app.conf
expect 1 "a conflicted merge's staged resolution is refused by --staged" -- bash "$DPS" --staged
expect_output "app.conf"

# Controls: an evil merge with clean content stays clean, and says what it read.
dp_conflict_repo dp-clean-resolution
printf 'mode=resolved\n' > app.conf
git add app.conf && git commit -qm "Merge feat (resolved)"
expect 0 "an authored merge with clean content is clean" -- bash "$DPS" --history "$BASE..HEAD"
expect_output "clean"
# Denominator: one line from each side's commit plus the one the merge authored.
expect_output "3 added line(s)"

# Lines the merge merely carries are not re-scanned: an allowed secret-shaped
# line on the feature side, merged without conflict, stays clean.
new_repo dp-carried-allowed
mkdir -p .ia-engineering
printf 'content:%s\n' 'aws_access_key_id = AKIA[A-Z]{16}' > .ia-engineering/data-policy.allow
git add -A && git commit -qm "allow file"
BASE="$(git rev-parse HEAD)"
git checkout -qb feat
printf '%s\n' "$DP_SECRET_LINE" > example.conf
git add -A && git commit -qm "feat adds an allowed example line"
git checkout -q main
echo m > m.txt && git add -A && git commit -qm "main"
git merge -q --no-ff feat -m "Merge feat"
expect 0 "an allowed line carried in by a clean merge is not refused" -- bash "$DPS" --history "$BASE..HEAD"

# The content allow-list still applies to merge-authored lines.
dp_conflict_repo dp-evil-allowed
mkdir -p .ia-engineering
printf 'content:%s\n' 'aws_access_key_id = AKIA[A-Z]{16}' > .ia-engineering/data-policy.allow
printf '%s\n' "$DP_SECRET_LINE" > app.conf
git add -A && git commit -qm "Merge feat (resolved)"
expect 0 "the content allow file still exempts a merge-authored line" -- bash "$DPS" --history "$BASE..HEAD"

# develop merged into a feature branch: a flagged line develop gained AFTER the
# branch point arrives through the merge's second parent. It is added relative
# to the first parent, so first-parent would re-read it; it is present in the
# second parent, so the dense rule does not. The range excludes develop, where
# the line was accepted. The first-parent patch is shown to contain the line,
# so the control discriminates between the two rules rather than passing under
# both.
new_repo dp-develop-into-feature
git checkout -qb develop
echo d > d.txt && git add -A && git commit -qm "develop before the branch point"
git checkout -qb feature
echo x > x.txt && git add -A && git commit -qm "feature work"
git checkout -q develop
printf '%s\n' "$DP_SECRET_LINE" > legacy.conf
git add -A && git commit -qm "develop moves on, with a line accepted there"
git checkout -q feature
BASE="$(git rev-parse develop)"
git merge -q --no-ff develop -m "Merge develop into feature"
FIRST_PARENT_PATCH="$(git log --diff-merges=first-parent -p --format= "$BASE..HEAD")"
expect 0 "first-parent WOULD re-read the line develop gained after the branch point" -- grep -qF -- "$DP_AWS" <<< "$FIRST_PARENT_PATCH"
expect 0 "develop merged into a feature branch does not re-read develop's lines" -- bash "$DPS" --history "$BASE..HEAD"
expect_output "1 added line(s)"

# A resolution that takes one side verbatim authors nothing: the two sides'
# lines are the whole denominator.
dp_conflict_repo dp-pick-one-side
git checkout -q --theirs app.conf && git add app.conf && git commit -qm "Merge feat (takes feat)"
expect 0 "a resolution that takes one side verbatim is clean and authors nothing" -- bash "$DPS" --history "$BASE..HEAD"
expect_output "2 added line(s)"

# A back-merge (every commit a merge) keeps its named exception.
new_repo dp-backmerge
git checkout -qb develop
echo b > b.txt && git add -A && git commit -qm "authored work B"
git checkout -q main
git merge -q --no-ff develop -m "Merge develop into main"
git checkout -q develop
echo c > c.txt && git add -A && git commit -qm "further work C"
expect 0 "a back-merge range still passes" -- bash "$DPS" --history "develop..main"
expect_output "every one a merge"

# PT2-02: a path marked -diff makes git print "Binary files differ".
new_repo dp-nodiff-attr
BASE="$(git rev-parse HEAD)"
printf 'settings.conf -diff\n' > .gitattributes
printf '%s\n' "$DP_SECRET_LINE" > settings.conf
git add -A && git commit -qm "add settings"
expect 1 "PT2-02: a secret in a -diff path is refused in --history" -- bash "$DPS" --history "$BASE..HEAD"
expect_output "settings.conf:1"
git reset -q --soft "$BASE"
git reset -q
git add -A
expect 1 "PT2-02: a secret in a -diff path is refused by --staged" -- bash "$DPS" --staged
expect_output "settings.conf:1"

# A NUL byte makes git's own heuristic call the file binary.
new_repo dp-nul-binary
BASE="$(git rev-parse HEAD)"
{ printf 'head\0tail\n'; printf '%s\n' "$DP_SECRET_LINE"; } > blob.conf
git add -A && git commit -qm "nul-bearing file"
expect 1 "PT2-02: a secret in a NUL-bearing file is refused in --history" -- bash "$DPS" --history "$BASE..HEAD"

# A genuinely binary file must not crash the scan or be falsely refused.
new_repo dp-real-binary
BASE="$(git rev-parse HEAD)"
printf '\211PNG\r\n\032\n\0\0\0\rIHDR\0\0\0\1\0\0\0\1\010\6\0\0\0\37\25\304\211\0\0\0\nIDAT\170\234c\0\1\0\0\5\0\1\r\n-\264\0\0\0\0IEND\256B`\202' > pixel.png
git add -A && git commit -qm "add a png"
expect 0 "a real PNG is neither refused nor a crash under --text (history)" -- bash "$DPS" --history "$BASE..HEAD"
expect_output "clean"
git reset -q --soft "$BASE"
git reset -q
git add -A
expect 0 "a real PNG is neither refused nor a crash under --text (staged)" -- bash "$DPS" --staged
# WU-IAENG-328: the diff of a NUL-bearing file went through a command
# substitution that printed bash's "ignored null byte in input" warning. The
# NULs are now deleted first: same text scanned, no warning.
DP_NUL_OUT="$LAST_OUTPUT"
expect 1 "a staged binary prints no 'ignored null byte' warning" -- \
  grep -qF "null byte" <<< "$DP_NUL_OUT"
git commit -qm "add a png"
expect 0 "a binary in --history is clean too" -- bash "$DPS" --history "$BASE..HEAD"
DP_NUL_OUT="$LAST_OUTPUT"
expect 1 "a binary in --history prints no 'ignored null byte' warning" -- \
  grep -qF "null byte" <<< "$DP_NUL_OUT"

# SEC-176-01: git's own combined diff ignores --text, so a secret resolved into
# a path marked -diff or binary, or into a NUL-bearing file, printed "Binary
# files differ" and was never scanned. The merge's own lines are now read from
# per-parent diffs, which honour --text.
dp_conflict_repo dp-merge-nodiff-attr 'app.conf -diff'
printf '%s\n' "$DP_SECRET_LINE" > app.conf
git add app.conf && git commit -qm "Merge feat (resolved)"
expect 1 "SEC-176-01: a secret resolved into a -diff path is refused" -- bash "$DPS" --history "$BASE..HEAD"
expect_output "app.conf:1"

dp_conflict_repo dp-merge-binary-attr 'app.conf binary'
printf '%s\n' "$DP_SECRET_LINE" > app.conf
git add app.conf && git commit -qm "Merge feat (resolved)"
expect 1 "SEC-176-01: a secret resolved into a binary-attributed path is refused" -- bash "$DPS" --history "$BASE..HEAD"
expect_output "app.conf:1"

dp_conflict_repo dp-merge-nul
{ printf 'head\0tail\n'; printf '%s\n' "$DP_SECRET_LINE"; } > app.conf
git add app.conf && git commit -qm "Merge feat (resolved)"
expect 1 "SEC-176-01: a secret resolved into a NUL-bearing file is refused" -- bash "$DPS" --history "$BASE..HEAD"
expect_output "app.conf:2"
# WU-IAENG-328: the merge-authored path is quiet about the NUL byte too.
DP_NUL_OUT="$LAST_OUTPUT"
expect 1 "a NUL-bearing merge resolution prints no 'ignored null byte' warning" -- \
  grep -qF "null byte" <<< "$DP_NUL_OUT"

# SEC-176-02: an added line whose text begins "++ " reads "+++ " in the diff
# and was taken for a path header — never scanned, and every later line
# attributed to a path that does not exist. It is also counted.
new_repo dp-plusplus
BASE="$(git rev-parse HEAD)"
printf '++ %s\n' "$DP_SECRET_LINE" > notes.conf
git add -A && git commit -qm "a line that begins with ++"
expect 1 "SEC-176-02: an added line beginning with ++ is scanned in --history" -- bash "$DPS" --history "$BASE..HEAD"
expect_output "notes.conf:1"
expect_output "1 added line(s)"
git reset -q --soft "$BASE"
git reset -q
git add -A
expect 1 "SEC-176-02: an added line beginning with ++ is scanned by --staged" -- bash "$DPS" --staged
expect_output "notes.conf:1"

# SEC-176-03: a symlink replaced by a regular file is a type change (filter
# T), which ACMR excluded — the staged scan listed "0 path(s)" and read no
# line. The symlink is written to the index directly, so the case does not
# depend on the platform supporting symlinks.
new_repo dp-typechange
LINK_BLOB="$(printf 'target.txt' | git hash-object -w --stdin)"
git update-index --add --cacheinfo "120000,$LINK_BLOB,link.conf"
git commit -qm "a symlink"
BASE="$(git rev-parse HEAD)"
printf '%s\n' "$DP_SECRET_LINE" > link.conf
FILE_BLOB="$(git hash-object -w link.conf)"
git update-index --add --cacheinfo "100644,$FILE_BLOB,link.conf"
expect 1 "SEC-176-03: a symlink replaced by a regular file with a secret is refused by --staged" -- bash "$DPS" --staged
expect_output "link.conf:1"
git commit -qm "the symlink becomes a file"
expect 1 "SEC-176-03: the same type change is refused in --history" -- bash "$DPS" --history "$BASE..HEAD"
expect_output "link.conf:1"

# An octopus merge (three parents) that adds a file of its own.
new_repo dp-octopus
BASE="$(git rev-parse HEAD)"
git checkout -qb a && echo a > a.txt && git add -A && git commit -qm "a"
git checkout -q main && git checkout -qb b && echo b > b.txt && git add -A && git commit -qm "b"
git checkout -q main
git merge --no-commit --no-ff a b >/dev/null 2>&1
printf '%s\n' "$DP_SECRET_LINE" > oct.conf
git add oct.conf && git commit -qm "Octopus merge"
expect 1 "a secret in a file an octopus merge adds is refused" -- bash "$DPS" --history "$BASE..HEAD"
expect_output "oct.conf:1"

# dp_multihunk_repo <name> — both sides rewrite three separated lines of
# app.conf, so the resolution has three places to pick a side or write anew.
dp_multihunk_repo() {
  new_repo "$1"
  printf 'a=base\nkeep\nb=base\nkeep2\nc=base\n' > app.conf
  git add -A && git commit -qm "base"
  BASE="$(git rev-parse HEAD)"
  git checkout -qb feat
  printf 'a=feat\nkeep\nb=feat\nkeep2\nc=feat\n' > app.conf
  git commit -qam "feat"
  git checkout -q main
  printf 'a=main\nkeep\nb=main\nkeep2\nc=main\n' > app.conf
  git commit -qam "main"
  git merge feat >/dev/null 2>&1 || true
}

# Picks main for a, feat for b and c: nothing is the merge's own.
dp_multihunk_repo dp-multihunk-picks
printf 'a=main\nkeep\nb=feat\nkeep2\nc=feat\n' > app.conf
git add app.conf && git commit -qm "Merge feat (picks sides)"
expect 0 "a multi-hunk resolution that picks a side in every hunk is clean" -- bash "$DPS" --history "$BASE..HEAD"
expect_output "6 added line(s)"

# Picks main for a, writes a new line for b, feat for c: one line is the
# merge's own, and it is reported at its line in the result.
dp_multihunk_repo dp-multihunk-authored
printf 'a=main\nkeep\n%s\nkeep2\nc=feat\n' "$DP_SECRET_LINE" > app.conf
git add app.conf && git commit -qm "Merge feat (one new line)"
expect 1 "a multi-hunk resolution with one new line is refused at that line" -- bash "$DPS" --history "$BASE..HEAD"
expect_output "app.conf:3"
expect_output "7 added line(s)"

# ------------- pr-validation.yml — graders cannot be reconfigured by a PR -----
# WU-IAENG-310. The required checks run inside the PR's own checkout, so a
# grader that resolves its configuration from that tree can be reconfigured by
# the change it grades. These are content guards on the workflow (the Adapter
# and this repository's installed copy), so the hardenings cannot regress
# silently. They assert INVARIANTS over every code line (comments are stripped
# first, so a comment cannot satisfy or trip a guard): every shellcheck call
# carries --norc, every npx call is the pinned, isolated one.
#
# Literals containing a dollar sign come from a quoted heredoc rather than a
# single-quoted string, so shellcheck (which grades this file) sees no
# expansion to warn about and no suppression directive is needed.

PRV_NPX_LITERAL="$(cat <<'LITERAL'
(cd "$GRADER_DIR" && npx --yes -q "js-yaml@${JS_YAML_VERSION}"
LITERAL
)"
PRV_TRAP_LITERAL="$(cat <<'LITERAL'
trap 'rm -rf "$GRADER_DIR"' EXIT
LITERAL
)"
PRV_MKTEMP_LITERAL="$(cat <<'LITERAL'
GRADER_DIR="$(mktemp -d)"
LITERAL
)"
PRV_CACHE_LITERAL="$(cat <<'LITERAL'
export NPM_CONFIG_CACHE="$GRADER_DIR/npm-cache"
LITERAL
)"
PRV_LOOP_LITERAL="$(cat <<'LITERAL'
for f in "${YAML_FILES[@]}"; do
LITERAL
)"

# prv_code <file> — the workflow with comment lines and trailing comments removed.
prv_code() {
  sed -E -e '/^[[:space:]]*#/d' -e 's/[[:space:]]#.*//' "$1"
}

# prv_line_of <file> <literal> — line number of the first code line containing it.
prv_line_of() {
  prv_code "$1" | grep -nF -m1 -- "$2" | cut -d: -f1
}

# prv_guard <file> — exit 0 when every grader-isolation invariant holds,
# otherwise print what is broken and exit 1.
prv_guard() {
  local file="$1" bad=0 n line loop_at at sc_calls
  sc_calls="$(prv_code "$file" | grep -E '(^|[;&|(])[[:space:]]*shellcheck([[:space:]]|$)')"
  if [ -z "$sc_calls" ]; then
    echo "no shellcheck invocation found"; bad=1
  fi
  while IFS= read -r line; do
    [ -z "$line" ] && continue
    case "$line" in
      *--norc*) ;;
      *) if ! grep -Eq '^[[:space:]]*shellcheck --version[[:space:]]*$' <<< "$line"; then
           echo "shellcheck call without --norc: $line"; bad=1
         fi ;;
    esac
  done <<< "$sc_calls"
  if ! grep -q -- '--norc -x' <<< "$sc_calls"; then
    echo "the grading shellcheck call is missing"; bad=1
  fi

  n="$(prv_code "$file" | grep -c 'npx')"
  if [ "$n" -lt 1 ]; then
    echo "no npx invocation found"; bad=1
  fi
  while IFS= read -r line; do
    [ -z "$line" ] && continue
    case "$line" in
      *"$PRV_NPX_LITERAL"*) ;;
      *) echo "npx call is not the pinned, isolated one: $line"; bad=1 ;;
    esac
  done < <(prv_code "$file" | grep 'npx')

  if ! grep -Eq '^[[:space:]]*JS_YAML_VERSION="[0-9]+\.[0-9]+\.[0-9]+"' <<< "$(prv_code "$file")"; then
    echo "JS_YAML_VERSION is not an exact x.y.z"; bad=1
  fi
  if ! grep -qF -- "$PRV_MKTEMP_LITERAL" <<< "$(prv_code "$file")"; then
    echo "grader directory is not created with mktemp -d"; bad=1
  fi
  if ! grep -qF -- "$PRV_TRAP_LITERAL" <<< "$(prv_code "$file")"; then
    echo "no trap removing the grader directory"; bad=1
  fi
  loop_at="$(prv_line_of "$file" "$PRV_LOOP_LITERAL")"
  for at in 'export NPM_CONFIG_USERCONFIG=/dev/null' "$PRV_CACHE_LITERAL"; do
    n="$(prv_line_of "$file" "$at")"
    if [ -z "$n" ] || [ -z "$loop_at" ] || [ "$n" -ge "$loop_at" ]; then
      echo "missing, or not before the parse loop: $at"; bad=1
    fi
  done
  return "$bad"
}

# prv_expect <expected-exit> <description> <file> — like expect, but calls
# prv_guard directly (shellcheck cannot see a function named only as an
# argument to expect, and reports it as never invoked).
prv_expect() {
  local want="$1" desc="$2" file="$3" got
  TOTAL=$((TOTAL + 1))
  LAST_OUTPUT="$(prv_guard "$file" 2>&1)"
  got=$?
  if [ "$got" = "$want" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$desc"
    return 0
  fi
  printf '   FAIL %s\n' "$desc"
  printf '        expected exit %s, got %s\n' "$want" "$got"
  printf '%s\n' "$LAST_OUTPUT" | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
  return 1
}

for PRV in "$SCRIPTS/../github-actions/pr-validation.yml" "$SCRIPTS/../../.github/workflows/pr-validation.yml"; do
  PRV_NAME="${PRV#"$SCRIPTS"/../}"
  prv_expect 0 "$PRV_NAME: grader-isolation invariants hold" "$PRV"
done

# Mutation cases: the same guard, fed a workflow with one hardening undone, must
# fail. Without these the guard could pass on anything.
PRV_SRC="$SCRIPTS/../github-actions/pr-validation.yml"
mkdir -p "$WORK/prv-mut"
prv_mutant() { # <name> <sed args...>
  local name="$1"; shift
  sed -E "$@" "$PRV_SRC" > "$WORK/prv-mut/$name.yml"
}
prv_mutant no-norc         -e 's/shellcheck --norc/shellcheck/'
prv_mutant unpinned-latest -e 's/js-yaml@[$]\{JS_YAML_VERSION\}/js-yaml@latest/'
prv_mutant unpinned-major  -e 's/^([[:space:]]*JS_YAML_VERSION=")[0-9.]+"/\14"/'
prv_mutant cd-elsewhere    -e 's/GRADER_DIR" && npx/PWD" \&\& npx/'
prv_mutant no-userconfig   -e '/export NPM_CONFIG_USERCONFIG/d'
prv_mutant no-cache        -e '/export NPM_CONFIG_CACHE/d'
prv_mutant no-trap         -e '/^[[:space:]]*trap /d'
prv_mutant no-mktemp       -e 's/mktemp -d/pwd/'
{ cat "$PRV_SRC"; printf '          shellcheck -x extra.sh\n'; } > "$WORK/prv-mut/bare-second-call.yml"
{ cat "$PRV_SRC"; printf '          npx --yes -q js-yaml extra.yml\n'; } > "$WORK/prv-mut/bare-npx.yml"
# --norc kept only in a comment: the guard must not be satisfied by it.
{ sed -E 's/shellcheck --norc/shellcheck/' "$PRV_SRC"; printf '          # shellcheck --norc -x is only mentioned in a comment\n'; } > "$WORK/prv-mut/comment-only.yml"
for m in no-norc unpinned-latest unpinned-major cd-elsewhere no-userconfig no-cache no-trap no-mktemp bare-second-call bare-npx comment-only; do
  prv_expect 1 "guard rejects the mutant: $m" "$WORK/prv-mut/$m.yml"
done

# ------------- workflows — a checkout needs contents: read (WU-IAENG-317) -----
# Declaring a permissions block sets every unlisted scope to none, so a job that
# declares one, checks out, and omits `contents: read` cannot read its own
# repository: actions/checkout fails with "repository not found" on a private
# repository (issue 180). A job with no block of its own inherits the workflow
# level block, if any. Comments are stripped first.

# wfp_guard <file> — print each offending job and return 1, else return 0.
wfp_guard() {
  sed -E -e '/^[[:space:]]*#/d' -e 's/[[:space:]]#.*//' "$1" | awk '
    function flush() {
      if (job == "") return
      has = jp ? 1 : wh
      ok = jp ? jc : wc
      if (co && has && !ok) {
        print "job " job ": checks out but its permissions lack contents: read"
        bad = 1
      }
    }
    /^permissions:/ { wh = 1; scope = "w"; next }
    /^[A-Za-z]/ { scope = ""; injobs = ($0 ~ /^jobs:/) ; next }
    injobs && /^  [A-Za-z0-9_-]+:[[:space:]]*$/ {
      flush(); job = $1; sub(/:$/, "", job); jp = 0; jc = 0; co = 0; scope = "j"; next
    }
    /^    permissions:/ { jp = 1; scope = "jp"; next }
    /^    [A-Za-z_-]+:/ { scope = "j" }
    scope == "w" && /^  contents:[[:space:]]*(read|write)/ { wc = 1 }
    scope == "jp" && /^      contents:[[:space:]]*(read|write)/ { jc = 1 }
    /actions\/checkout/ { co = 1 }
    END { flush(); exit bad }
  '
}

# wfp_expect <expected-exit> <description> <file> — like prv_expect.
wfp_expect() {
  local want="$1" desc="$2" file="$3" got
  TOTAL=$((TOTAL + 1))
  LAST_OUTPUT="$(wfp_guard "$file" 2>&1)"
  got=$?
  if [ "$got" = "$want" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$desc"
    return 0
  fi
  printf '   FAIL %s\n' "$desc"
  printf '        expected exit %s, got %s\n' "$want" "$got"
  printf '%s\n' "$LAST_OUTPUT" | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
  return 1
}

for WFP in "$SCRIPTS"/../github-actions/*.yml "$SCRIPTS"/../../.github/workflows/*.yml; do
  WFP_NAME="${WFP#"$SCRIPTS"/../}"
  wfp_expect 0 "$WFP_NAME: every job that checks out and declares permissions grants contents: read" "$WFP"
done

# Mutation cases: the shape of the develop workflow before the fix (the
# review-recorded job without contents: read; since WU-IAENG-467 its step is in
# the `checks` job), and a workflow-level block without it. The guard must
# reject both, or it could pass on anything.
mkdir -p "$WORK/wfp-mut"
sed -E '/^  checks:/,/^    steps:/{/contents: read/d}' "$SCRIPTS/../github-actions/pr-validation.yml" > "$WORK/wfp-mut/job-without-contents.yml"
printf 'permissions:\n  issues: read\n\njobs:\n  a:\n    steps:\n      - uses: actions/checkout@v4\n' > "$WORK/wfp-mut/workflow-level-without-contents.yml"
wfp_expect 1 "guard rejects the mutant: a job block without contents: read" "$WORK/wfp-mut/job-without-contents.yml"
wfp_expect 1 "guard rejects the mutant: an inherited workflow block without contents: read" "$WORK/wfp-mut/workflow-level-without-contents.yml"
# Counted whether it passes or fails (issue #275): it used to add to TOTAL
# only on failure, so a green run reported one check fewer than a red one.
TOTAL=$((TOTAL + 1))
if [ "$(wfp_guard "$WORK/wfp-mut/job-without-contents.yml")" = "job checks: checks out but its permissions lack contents: read" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   the guard names the offending job\n'
else
  FAILED=$((FAILED + 1)); printf '   FAIL the guard names the offending job\n'
fi

# ------ installed workflows on an adopter layout (WU-IAENG-466, issue #558) ---
#
# The installed CI was red on every Pull Request of an adopting project, and no
# case above could see it: they read the workflows as text in THIS repository,
# where Adapters/ is at the root. In an adopter the framework is the submodule
# ia-engineering/, and
#   - Build & Test checked out without the submodule, so the step that looks
#     for resolve-stack.sh under ia-engineering/ found an empty directory;
#   - Shellcheck Adapters listed Adapters/ at the root, found nothing, and
#     failed on its own zero-match guard.
# The cases below run the shipped steps' own shell, lifted out of the
# installed workflows, in an adopter fixture (shellcheck stubbed: what is under
# test is the listing, not shellcheck), and hold every job that looks for the
# framework under ia-engineering/ to a checkout that fetches it.

section "installed workflows on an adopter layout (WU-IAENG-466, #558)"

# The sections after this one run where the one before it left the shell.
CWD_466="$PWD"

# wf_step_run <workflow> <step name> — the step's `run: |` block, de-indented,
# as the runner executes it. Empty when the step or its run block is absent;
# each caller checks for that, so a renamed step cannot pass vacuously.
wf_step_run() {
  awk -v want="$2" '
    inrun {
      if ($0 ~ /^[[:space:]]*$/) { print ""; next }
      match($0, /^[[:space:]]*/)
      if (RLENGTH <= key) exit
      if (!ind) ind = RLENGTH
      print substr($0, ind + 1)
      next
    }
    found && /^[[:space:]]*- name: / { exit }
    found && /^[[:space:]]*run: \|[[:space:]]*$/ { match($0, /^[[:space:]]*/); key = RLENGTH; inrun = 1; next }
    /^[[:space:]]*- name: / {
      n = $0; sub(/^[[:space:]]*- name: /, "", n)
      if (n == want) found = 1
    }
  ' "$1"
}

# wf_sub_guard <workflow> — every job whose code names ia-engineering checks
# out with `submodules:`; prints each offender and returns 1. Comments are
# stripped first, as in wfp_guard.
wf_sub_guard() {
  sed -E -e '/^[[:space:]]*#/d' -e 's/[[:space:]]#.*//' "$1" | awk '
    function flush() {
      if (job != "" && names && !subs) {
        print "job " job ": looks for the framework under ia-engineering/ but its checkout does not fetch the submodule"
        bad = 1
      }
      job = ""
    }
    /^[A-Za-z]/ { if (injobs) flush(); injobs = ($0 ~ /^jobs:/); next }
    injobs && /^  [A-Za-z0-9_-]+:[[:space:]]*$/ {
      flush(); job = $1; sub(/:$/, "", job); names = 0; subs = 0; next
    }
    /ia-engineering/ { names = 1 }
    /^[[:space:]]+submodules:[[:space:]]*(recursive|true)[[:space:]]*$/ { subs = 1 }
    END { flush(); exit bad }
  '
}

# wf_sub_expect <expected-exit> <description> <file> — like wfp_expect.
wf_sub_expect() {
  local want="$1" desc="$2" file="$3" got
  TOTAL=$((TOTAL + 1))
  LAST_OUTPUT="$(wf_sub_guard "$file" 2>&1)"
  got=$?
  if [ "$got" = "$want" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$desc"
    return 0
  fi
  printf '   FAIL %s\n' "$desc"
  printf '        expected exit %s, got %s\n' "$want" "$got"
  printf '%s\n' "$LAST_OUTPUT" | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
  return 1
}

# sc_files_466 — the files the stubbed shellcheck was asked to check, one per
# line (its options dropped); empty when it was never asked.
sc_files_466() {
  [ -f "$SC_ARGS_466" ] || return 0
  grep -vxE -- '--norc|-x|-P|SCRIPTDIR' "$SC_ARGS_466"
}

# The framework, as an adopter imports it: Core/ at its root (what the
# Shellcheck Adapters step reads to tell the framework from an adopter) and
# Adapters/.
new_repo fw-466
mkdir -p Core
printf '# AI Manifest\n' > Core/AI_MANIFEST.md
printf '# Agent Conduct\n' > Core/AGENT_CONDUCT.md
cp -R "$SCRIPTS/.." ./Adapters
git add -A && git commit -q -m "framework fixture"
FW_466="$PWD"

# The adopter: the framework as the submodule ia-engineering/, its workflows
# installed as install.sh and the bootstrap copy them, committed.
new_repo adopter-466
# git's default, as on a runner, whatever this machine's global config says:
# a non-ASCII path is listed quoted unless asked otherwise (case 2b).
git config core.quotePath true
git -c protocol.file.allow=always submodule add -q "$FW_466" ia-engineering >/dev/null 2>&1
mkdir -p .github/workflows
cp ia-engineering/Adapters/github-actions/pr-validation.yml ia-engineering/Adapters/github-actions/ci-build-test.yml .github/workflows/
git add -A && git commit -q -m "chore(adopt): add the framework and its workflows"
ADOPTER_466="$PWD"

SC_STUB_466="$WORK/sc-stub-466"
SC_ARGS_466="$WORK/sc-466.args"
mkdir -p "$SC_STUB_466"
# The stub records its arguments in the file SC_ARGS_466 names, which each
# call below passes in its environment.
cat > "$SC_STUB_466/shellcheck" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = "--version" ] && { echo "shellcheck stub"; exit 0; }
printf '%s\n' "$@" > "$SC_ARGS_466"
STUB
chmod +x "$SC_STUB_466/shellcheck"

SC_RUN_466="$WORK/shellcheck-step-466.sh"
wf_step_run .github/workflows/pr-validation.yml "Run shellcheck on git hooks and scripts" > "$SC_RUN_466"
TOTAL=$((TOTAL + 1))
if grep -q 'shellcheck --norc' "$SC_RUN_466"; then
  [ -n "$VERBOSE" ] && printf '   ok   the Shellcheck Adapters step is lifted out of the installed pr-validation.yml\n'
else
  FAILED=$((FAILED + 1)); printf '   FAIL the Shellcheck Adapters step could not be lifted out of the installed pr-validation.yml\n'
fi

# 1. An adopter with no shell file of its own: nothing to check is a pass.
rm -f "$SC_ARGS_466"
expect 0 "Shellcheck Adapters passes on an adopter with no shell file of its own" -- env SC_ARGS_466="$SC_ARGS_466" PATH="$SC_STUB_466:$PATH" bash "$SC_RUN_466"
expect_output "nothing to check"
LAST_OUTPUT="$(sc_files_466)"
TOTAL=$((TOTAL + 1))
if [ -z "$LAST_OUTPUT" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   ... and asks shellcheck to check no file\n'
else
  FAILED=$((FAILED + 1)); printf '   FAIL ... and asks shellcheck to check no file\n'
  printf '%s\n' "$LAST_OUTPUT" | sed 's/^/        | /'
fi

# 2. An adopter with a script of its own: that script, and nothing of the
#    framework's.
mkdir -p tools
printf '#!/usr/bin/env bash\necho build\n' > tools/build.sh
git add tools/build.sh && git commit -q -m "chore: a script of the project's own"
rm -f "$SC_ARGS_466"
expect 0 "Shellcheck Adapters checks an adopter's own tracked script" -- env SC_ARGS_466="$SC_ARGS_466" PATH="$SC_STUB_466:$PATH" bash "$SC_RUN_466"
LAST_OUTPUT="$(sc_files_466)"
expect_line "tools/build.sh"
TOTAL=$((TOTAL + 1))
if ! grep -qE '^(ia-engineering|Adapters)/' <<< "$LAST_OUTPUT"; then
  [ -n "$VERBOSE" ] && printf '   ok   ... and stays in the adopter: nothing under ia-engineering/ or Adapters/\n'
else
  FAILED=$((FAILED + 1)); printf '   FAIL ... and stays in the adopter: nothing under ia-engineering/ or Adapters/\n'
  printf '%s\n' "$LAST_OUTPUT" | sed 's/^/        | /'
fi

# 2b. A clean script whose name carries an accent reaches shellcheck under its
#     real name. Listed without -z, git quoted it ("d\303\251ployer.sh"), a
#     path that does not exist, and the job was red on a clean adopter.
printf '#!/usr/bin/env bash\necho deploy\n' > déployer.sh
git add déployer.sh && git commit -q -m "chore: a script with an accent in its name"
rm -f "$SC_ARGS_466"
expect 0 "Shellcheck Adapters checks an adopter's script whose name carries an accent" -- env SC_ARGS_466="$SC_ARGS_466" PATH="$SC_STUB_466:$PATH" bash "$SC_RUN_466"
LAST_OUTPUT="$(sc_files_466)"
expect_line "déployer.sh"
SC_MISSING_466=""
while IFS= read -r f; do
  [ -n "$f" ] && [ ! -f "$f" ] && SC_MISSING_466="$SC_MISSING_466$f"$'\n'
done <<< "$LAST_OUTPUT"
TOTAL=$((TOTAL + 1))
if [ -z "$LAST_OUTPUT" ] || [ -n "$SC_MISSING_466" ]; then
  FAILED=$((FAILED + 1)); printf '   FAIL ... and every path handed to shellcheck is a file that exists\n'
  printf '%s' "$SC_MISSING_466" | sed 's/^/        | missing: /'
else
  [ -n "$VERBOSE" ] && printf '   ok   ... and every path handed to shellcheck is a file that exists\n'
fi

# 3. The framework's own repository: its Adapters, the extensionless git hooks
#    included, exactly as before.
cd "$FW_466" || exit 1
rm -f "$SC_ARGS_466"
expect 0 "Shellcheck Adapters still checks the framework's Adapters in the framework's repository" -- env SC_ARGS_466="$SC_ARGS_466" PATH="$SC_STUB_466:$PATH" bash "$SC_RUN_466"
LAST_OUTPUT="$(sc_files_466)"
expect_line "Adapters/git-hooks/commit-msg"
expect_line "Adapters/scripts/install.sh"

# 4. The framework with no Adapters/ at all: the zero-match guard still holds.
new_repo fw-466-empty
mkdir -p Core
printf '# AI Manifest\n' > Core/AI_MANIFEST.md
printf '# Agent Conduct\n' > Core/AGENT_CONDUCT.md
git add -A && git commit -q -m "a framework whose Adapters/ went missing"
expect 1 "Shellcheck Adapters still refuses a framework repository with no shell file under Adapters/" -- env SC_ARGS_466="$SC_ARGS_466" PATH="$SC_STUB_466:$PATH" bash "$SC_RUN_466"
expect_output "No shell files found under Adapters/"

# 5. Build & Test: its stack step finds the framework once the submodule is
#    fetched, and fails as every adopter Pull Request did when it is not.
cd "$ADOPTER_466" || exit 1
RS_RUN_466="$WORK/resolve-step-466.sh"
wf_step_run .github/workflows/ci-build-test.yml "Resolve project stack" > "$RS_RUN_466"
TOTAL=$((TOTAL + 1))
if grep -q 'resolve-stack.sh' "$RS_RUN_466"; then
  [ -n "$VERBOSE" ] && printf '   ok   the Resolve project stack step is lifted out of the installed ci-build-test.yml\n'
else
  FAILED=$((FAILED + 1)); printf '   FAIL the Resolve project stack step could not be lifted out of the installed ci-build-test.yml\n'
fi
: > "$WORK/gh-output-466"
expect 0 "Build & Test resolves the stack in an adopter whose submodule is fetched" -- env GITHUB_OUTPUT="$WORK/gh-output-466" bash "$RS_RUN_466"
LAST_OUTPUT="$(cat "$WORK/gh-output-466")"
expect_line "stack=generic"
git submodule deinit -q -f ia-engineering >/dev/null 2>&1
expect 1 "... and cannot, as on every adopter Pull Request before, when the submodule is not fetched" -- env GITHUB_OUTPUT="$WORK/gh-output-466" bash "$RS_RUN_466"
expect_output "Could not locate Adapters/scripts/resolve-stack.sh"

# 6. So every job that looks for the framework under ia-engineering/ must
#    fetch it: the Adapter workflows and this repository's installed copies.
for WFS in "$SCRIPTS"/../github-actions/*.yml "$SCRIPTS"/../../.github/workflows/*.yml; do
  wf_sub_expect 0 "${WFS#"$SCRIPTS"/../}: every job that looks under ia-engineering/ fetches the submodule" "$WFS"
done
mkdir -p "$WORK/wfs-mut"
sed -E '/^[[:space:]]+submodules:/d' "$SCRIPTS/../github-actions/ci-build-test.yml" > "$WORK/wfs-mut/no-submodules.yml"
wf_sub_expect 1 "guard rejects the mutant: ci-build-test.yml without the submodule" "$WORK/wfs-mut/no-submodules.yml"
expect_line "job build-test: looks for the framework under ia-engineering/ but its checkout does not fetch the submodule"
cd "$CWD_466" || exit 1

# ------ the installed CI is cheap on an adopter (WU-IAENG-467, issue #559) ---
#
# A push to an adopter's Pull Request started fourteen jobs, billed by the
# started minute: about nineteen minutes, and the free minutes of a month went
# in two days. The nine short checks now run as steps of ONE job, `PR Checks`,
# the required check, and the two suites are skipped on an adopter unless the
# pin moves. The cases hold the job count, every required name to a job, the
# job to the Security Engineer's review of the first design (no write
# permission, the token in one step, the checks that read the change first,
# each check reported under its name and kind from its own step, no required
# step continuing on error), and the report and decision steps to their
# behaviour.
# Every grep reads a captured string, never a pipe (Capture, THEN grep, above).

section "installed CI is cheap on an adopter (WU-IAENG-467, #559)"

CWD_467="$PWD"
PRV_467="$SCRIPTS/../github-actions/pr-validation.yml"
SBP_467="$SCRIPTS/setup-branch-protection.sh"
mkdir -p "$WORK/jobs-mut-467"

# The jobs a push to an adopter's Pull Request starts, in the four workflows
# install.sh installs: PR Checks, Framework Validation, Data Policy and
# Control Path Guard. Raising it is a decision about an adopter's bill: state
# the new cost in the Pull Request that raises it.
MAX_JOBS_467=4

# The gate of the two suites, as the workflow writes it. A job with exactly
# this condition starts only where the PR Checks job decided the suites run.
GATE_467="$(cat <<'LITERAL'
${{ !cancelled() && needs.checks.outputs.suites != 'false' }}
LITERAL
)"

# code_467 <file> — the workflow with comment lines and trailing comments removed.
code_467() {
  sed -E -e '/^[[:space:]]*#/d' -e 's/[[:space:]]#.*//' "$1"
}

# installed_wf_467 — the workflows install.sh installs, one path per line,
# derived from its install_file lines rather than listed here.
installed_wf_467() {
  grep -oE 'Adapters/github-actions/[A-Za-z0-9_.-]+\.yml' "$SCRIPTS/install.sh" | sort -u \
    | sed "s#^Adapters/#$SCRIPTS/../#"
}

# jobs_started_467 <workflow...> — one line per job a push starts (every job
# but those gated by GATE_467), then the count on the last line.
jobs_started_467() {
  local f
  for f in "$@"; do
    code_467 "$f"
  done | awk -v gate="$GATE_467" '
    function flush() { if (job != "" && cond != gate) { n++; print "job " job }; job = "" }
    /^[A-Za-z]/ { if (injobs) flush(); injobs = ($0 ~ /^jobs:/); next }
    injobs && /^  [A-Za-z0-9_-]+:[[:space:]]*$/ { flush(); job = $1; sub(/:$/, "", job); cond = ""; next }
    injobs && /^    if:[[:space:]]/ { c = $0; sub(/^    if:[[:space:]]*/, "", c); sub(/[[:space:]]+$/, "", c); cond = c }
    END { flush(); print n + 0 }
  '
}

# jobs_expect_467 <description> <workflow...> — passes when the push starts
# at most MAX_JOBS_467 jobs; prints the jobs it counted otherwise.
jobs_expect_467() {
  local desc="$1" out n
  shift
  out="$(jobs_started_467 "$@")"
  n="$(printf '%s\n' "$out" | tail -n 1)"
  TOTAL=$((TOTAL + 1))
  if [ -n "$n" ] && [ "$n" -le "$MAX_JOBS_467" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s (%s jobs)\n' "$desc" "$n"
    return 0
  fi
  FAILED=$((FAILED + 1))
  printf '   FAIL %s: %s jobs, at most %s allowed\n' "$desc" "${n:-?}" "$MAX_JOBS_467"
  printf '%s\n' "$out" | sed 's/^/        | /'
  return 1
}

# unreported_467 <setup script> <pr-validation> <workflow...> — each
# REQUIRED_CHECKS name no job reports, one per line; returns 1 when there is
# one. A required check is reported under a job's own `name:` (a skipped job
# reports Success under it); a step of a job reports nothing GitHub can
# require. A check the PR Checks job reports as advisory must not be required.
unreported_467() {
  local sbp="$1" prv="$2" req reported advisory bad=0 f c
  shift 2
  req="$(sed -n '/^REQUIRED_CHECKS=(/,/^)/p' "$sbp" | grep -oE '"[^"]+"' | tr -d '"')"
  [ -n "$req" ] || { echo "REQUIRED_CHECKS could not be read"; return 1; }
  reported="$(
    for f in "$@"; do
      code_467 "$f" | sed -nE 's/^    name:[[:space:]]*(.*[^[:space:]])[[:space:]]*$/\1/p'
    done
  )"
  advisory="$(sed -nE 's/^[[:space:]]*report "([^"]+)" advisory .*/\1/p' "$prv")"
  while IFS= read -r c; do
    if ! grep -qxF -- "$c" <<< "$reported"; then
      echo "required but never reported: $c"; bad=1
    fi
  done <<< "$req"
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    if grep -qxF -- "$c" <<< "$req"; then
      echo "reported as advisory but required: $c"; bad=1
    fi
  done <<< "$advisory"
  return "$bad"
}

# unreported_expect_467 <expected-exit> <description> <setup script> <pr-validation> <workflow...>
unreported_expect_467() {
  local want="$1" desc="$2" got
  shift 2
  TOTAL=$((TOTAL + 1))
  LAST_OUTPUT="$(unreported_467 "$@" 2>&1)"
  got=$?
  if [ "$got" = "$want" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$desc"
    return 0
  fi
  printf '   FAIL %s\n' "$desc"
  printf '        expected exit %s, got %s\n' "$want" "$got"
  printf '%s\n' "$LAST_OUTPUT" | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
  return 1
}

# guard_expect_467 <expected-exit> <description> <guard> <file> — like
# prv_expect, for the guards of this section. Each guard is called by name in
# the case below, not through a variable: shellcheck cannot see a function
# called only through one, and reports its body as unreachable.
guard_expect_467() {
  local want="$1" desc="$2" guard="$3" file="$4" got
  TOTAL=$((TOTAL + 1))
  case "$guard" in
    no_write_467) LAST_OUTPUT="$(no_write_467 "$file" 2>&1)" ;;
    token_expect_467) LAST_OUTPUT="$(token_expect_467 "$file" 2>&1)" ;;
    isolation_467) LAST_OUTPUT="$(isolation_467 "$file" 2>&1)" ;;
    persist_467) LAST_OUTPUT="$(persist_467 "$file" 2>&1)" ;;
    table_467) LAST_OUTPUT="$(table_467 "$file" 2>&1)" ;;
    *) LAST_OUTPUT="no such guard: $guard"; false ;;
  esac
  got=$?
  if [ "$got" = "$want" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$desc"
    return 0
  fi
  printf '   FAIL %s\n' "$desc"
  printf '        expected exit %s, got %s\n' "$want" "$got"
  printf '%s\n' "$LAST_OUTPUT" | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
  return 1
}

mapfile -t WF_467 < <(installed_wf_467)
# The same list without pr-validation.yml, for a mutant to take its place.
mapfile -t OTHER_WF_467 < <(installed_wf_467 | grep -v '/pr-validation\.yml$')
TOTAL=$((TOTAL + 1))
if [ "${#WF_467[@]}" -eq 4 ] && [ -f "${WF_467[0]}" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   install.sh installs four workflows, read from its install_file lines\n'
else
  FAILED=$((FAILED + 1)); printf '   FAIL install.sh installs four workflows, read from its install_file lines: found %s\n' "${#WF_467[@]}"
fi

# 1. The cost: at most MAX_JOBS_467 jobs per push, and the mutants that put a
#    job back are refused.
jobs_expect_467 "an adopter's push starts at most $MAX_JOBS_467 jobs of the installed workflows" "${WF_467[@]}"
sed -E '/^  hook-tests:/,/^    runs-on:/{/^    if:/d}' "$PRV_467" > "$WORK/jobs-mut-467/ungated-suite.yml"
{ cat "$PRV_467"; printf '\n  another-check:\n    name: Another Check\n    runs-on: ubuntu-latest\n    steps:\n      - run: true\n'; } > "$WORK/jobs-mut-467/one-more-job.yml"
for m in ungated-suite one-more-job; do
  TOTAL=$((TOTAL + 1))
  n="$(jobs_started_467 "$WORK/jobs-mut-467/$m.yml" "${OTHER_WF_467[@]}" 2>/dev/null | tail -n 1)"
  if [ -n "$n" ] && [ "$n" -gt "$MAX_JOBS_467" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   the count refuses the mutant: %s (%s jobs)\n' "$m" "$n"
  else
    FAILED=$((FAILED + 1)); printf '   FAIL the count refuses the mutant: %s (%s jobs)\n' "$m" "${n:-?}"
  fi
done

# 2. Every name branch protection requires is the name of a job, in the
#    Adapter and in this repository's installed copy, and no advisory check is
#    required. The mutants: a name required that only a step reports (the six
#    names before this change), the PR Checks job renamed, an advisory check
#    required.
unreported_expect_467 0 "every REQUIRED_CHECKS name is reported by a job of an installed workflow" "$SBP_467" "$PRV_467" "${WF_467[@]}"
unreported_expect_467 0 "... and by a job of this repository's installed copies" "$SBP_467" "$SCRIPTS/../../.github/workflows/pr-validation.yml" "$SCRIPTS"/../../.github/workflows/*.yml
sed -E 's/^REQUIRED_CHECKS=[(]$/&\n  "PR Size"/' "$SBP_467" > "$WORK/jobs-mut-467/step-required.sh"
unreported_expect_467 1 "a check that is a step of PR Checks, required by name, is refused" "$WORK/jobs-mut-467/step-required.sh" "$PRV_467" "${WF_467[@]}"
expect_line "required but never reported: PR Size"
sed -E 's/^    name: PR Checks$/    name: PR Checks Job/' "$PRV_467" > "$WORK/jobs-mut-467/renamed-job.yml"
unreported_expect_467 1 "the PR Checks job renamed leaves its required name unreported, and is refused" "$SBP_467" "$WORK/jobs-mut-467/renamed-job.yml" "$WORK/jobs-mut-467/renamed-job.yml" "${OTHER_WF_467[@]}"
expect_line "required but never reported: PR Checks"
sed -E 's/^REQUIRED_CHECKS=[(]$/&\n  "Risk Map (advisory)"/' "$SBP_467" > "$WORK/jobs-mut-467/advisory-required.sh"
unreported_expect_467 1 "an advisory check required by name is refused" "$WORK/jobs-mut-467/advisory-required.sh" "$PRV_467" "${WF_467[@]}"
expect_line "reported as advisory but required: Risk Map (advisory)"

# The guards of items 3, 5, 6, 7 and 8 are defined here, before the first call
# to guard_expect_467: shellcheck counts a function as called only by a call
# made after its definition, and reports the body as unreachable otherwise.
#
# steps_467 <workflow> — the steps of the `checks` job in order, one per line:
# position, id (the name, spaces as _, when it has none), and x when its code
# runs a script of the Pull Request ("$SCRIPTS/..." or ./Adapters/...).
steps_467() {
  code_467 "$1" | awk '
    function flush() { if (s != "") print n, s, x; s = "" }
    /^[A-Za-z]/ { if (injob) flush(); injob = 0; next }
    /^  [A-Za-z0-9_-]+:[[:space:]]*$/ { if (injob) flush(); injob = ($1 == "checks:"); next }
    !injob { next }
    /^      - / { flush(); n++; s = $0; sub(/^      - (name|uses):[[:space:]]*/, "", s); gsub(/ /, "_", s); x = "-"; next }
    /^        id:[[:space:]]/ { s = $2 }
    /[$]SCRIPTS\/|\.\/Adapters\// { x = "x" }
    END { if (injob) flush() }
  '
}
# step_block_467 <workflow> <id or name> — the code lines of the `checks`
# job's step with that id, or with that name; nothing when there is none.
step_block_467() {
  code_467 "$1" | awk -v key="$2" '
    /^[A-Za-z]/ { injob = 0; next }
    /^  [A-Za-z0-9_-]+:[[:space:]]*$/ { injob = ($1 == "checks:"); next }
    !injob { next }
    /^      - / { if (found) exit; buf = $0; found = ($0 == "      - name: " key); next }
    { buf = buf "\n" $0 }
    $0 == "        id: " key { found = 1 }
    END { if (found) print buf }
  '
}
REPORT_STEP_467="Report the checks, and fail on a required one"
# Workflow lines as the file writes them, read from a quoted heredoc so that
# no `$` in them is the shell's: the condition every check step carries, and
# the lines the mutants of item 3 replace and what they replace them with.
{
  IFS= read -r IF_ALWAYS_467
  IFS= read -r IF_SUCCESS_467
  IFS= read -r WUE_ENV_467
  IFS= read -r WUE_ENV_M1_467
  IFS= read -r WUE_REPORT_467
  IFS= read -r WUE_REPORT_M1_467
  IFS= read -r PRC_REPORT_467
  IFS= read -r PRC_REPORT_M2_467
} <<'LITERAL'
        if: ${{ !cancelled() }}
        if: ${{ success() }}
          OUT_WORK_UNIT_EXISTS: ${{ steps.work_unit_exists.outcome }}
          OUT_WORK_UNIT_EXISTS: ${{ steps.employee_trailer.outcome }}
          report "Work Unit Exists" required "$OUT_WORK_UNIT_EXISTS"
          report "Work Unit Exists" required "$OUT_EMPLOYEE_TRAILER"
          report "PR Compliance" required "$OUT_PR_COMPLIANCE"
          report "PR Compliance" advisory "$OUT_PR_COMPLIANCE"
LITERAL
# CHECKS_467 — THE NINE CHECKS, written out by hand as the oracle: the name
# each one is reported under, the id of its step, and its kind. The report
# step must read each check's outcome from that check's own step
# (OUT_<ID>: steps.<id>.outcome) and report it under its own name and kind. A
# copy-paste slip there (one check reading another's outcome, a required
# check reported as advisory) lets a failed check through, and nothing else
# would see it (Code Reviewer, CR-467-01).
CHECKS_467="$(cat <<'TABLE'
PR Compliance|pr_compliance|required
Shellcheck Adapters|shellcheck|required
Validate Workflow YAML|yaml_lint|required
Work Unit Exists|work_unit_exists|required
Employee Trailer|employee_trailer|required
PR Size|pr_size|required
Review Recorded (advisory)|review_recorded|advisory
Risk Map (advisory)|risk_map|advisory
Inline Suppression (advisory)|inline_suppression|advisory
TABLE
)"
mapfile -t ROWS_467 <<< "$CHECKS_467"
# table_467 <workflow> — prints each way the workflow departs from CHECKS_467
# and from the rule of the job; returns 1 then. The rule (Security Engineer,
# SEC-IAENG-467-05): no required step continues on error, so its failure is
# the job's whatever a later step does; every advisory step does, and runs
# after every required step; every check step runs unless the run was
# cancelled; no other step of the job continues on error.
table_467() {
  local wf="$1" steps report row name id kind var block n pos lastreq=0 firstadv=0 nadv=0 bad=0
  steps="$(steps_467 "$wf")"
  report="$(step_block_467 "$wf" "$REPORT_STEP_467")"
  if [ -z "$report" ]; then
    echo "the step '$REPORT_STEP_467' is not in the checks job"
    return 1
  fi
  n="$(grep -cE '^          OUT_[A-Z_]+:' <<< "$report")"
  [ "$n" -eq "${#ROWS_467[@]}" ] || { echo "the report step reads $n outcomes, not ${#ROWS_467[@]}"; bad=1; }
  n="$(grep -cE '^[[:space:]]*report "' <<< "$report")"
  [ "$n" -eq "${#ROWS_467[@]}" ] || { echo "the report step reports $n checks, not ${#ROWS_467[@]}"; bad=1; }
  for row in "${ROWS_467[@]}"; do
    IFS='|' read -r name id kind <<< "$row"
    var="OUT_${id^^}"
    n="$(grep -cxF -- "          $var: \${{ steps.$id.outcome }}" <<< "$report")"
    [ "$n" -eq 1 ] || { echo "$name: the report step does not read $var from steps.$id.outcome, once"; bad=1; }
    n="$(grep -cxF -- "          report \"$name\" $kind \"\$$var\"" <<< "$report")"
    [ "$n" -eq 1 ] || { echo "$name: the report step does not report it once, as $kind, from \$$var"; bad=1; }
    n="$(awk -v s="$id" '$2 == s { c++ } END { print c + 0 }' <<< "$steps")"
    if [ "$n" -ne 1 ]; then
      echo "$name: $n steps of the checks job have the id $id, not 1"; bad=1; continue
    fi
    pos="$(awk -v s="$id" '$2 == s { print $1 }' <<< "$steps")"
    block="$(step_block_467 "$wf" "$id")"
    grep -qxF -- "$IF_ALWAYS_467" <<< "$block" \
      || { echo "$name: its step does not run whenever the run is not cancelled"; bad=1; }
    if [ "$kind" = required ]; then
      grep -q 'continue-on-error' <<< "$block" && { echo "$name: a required step continues on error"; bad=1; }
      [ "$pos" -gt "$lastreq" ] && lastreq="$pos"
    else
      nadv=$((nadv + 1))
      grep -qxF -- '        continue-on-error: true' <<< "$block" \
        || { echo "$name: an advisory step does not continue on error"; bad=1; }
      { [ "$firstadv" -eq 0 ] || [ "$pos" -lt "$firstadv" ]; } && firstadv="$pos"
    fi
  done
  if [ "$firstadv" -ne 0 ] && [ "$firstadv" -lt "$lastreq" ]; then
    echo "an advisory step runs before a required one"; bad=1
  fi
  n="$(code_467 "$wf" | awk '
    /^[A-Za-z]/ { injob = 0 }
    /^  [A-Za-z0-9_-]+:[[:space:]]*$/ { injob = ($1 == "checks:") }
    injob && /continue-on-error/ { c++ }
    END { print c + 0 }')"
  [ "$n" -eq "$nadv" ] || { echo "$n steps of the checks job continue on error; only the $nadv advisory ones may"; bad=1; }
  return "$bad"
}
# isolation_467 <workflow> — prints what breaks the isolation; returns 1 then.
isolation_467() {
  local steps first n s bad=0
  steps="$(steps_467 "$1")"
  first="$(awk '$3 == "x" { print $1; exit }' <<< "$steps")"
  if [ -z "$first" ]; then
    echo "no step of the checks job runs a script of the Pull Request: the listing is broken"
    return 1
  fi
  for s in suites pr_compliance shellcheck yaml_lint; do
    n="$(awk -v s="$s" '$2 == s { print $1 }' <<< "$steps")"
    if [ -z "$n" ] || [ "$n" -ge "$first" ]; then
      echo "$s does not run before the first step that runs a script of the Pull Request"; bad=1
    fi
  done
  return "$bad"
}
# persist_467 <workflow> — each job of the three whose checkout persists
# credentials; returns 1 when there is one.
persist_467() {
  local j block bad=0
  for j in checks script-tests hook-tests; do
    block="$(sed -n "/^  $j:/,/^  [a-z0-9-]*:\$/p" "$1")"
    if ! grep -qE '^          persist-credentials: false$' <<< "$block"; then
      echo "job $j: its checkout persists credentials"; bad=1
    fi
  done
  return "$bad"
}
# no_write_467 <workflow> — prints each code line that grants a write
# permission or calls the Checks API; returns 1 when there is one (item 5).
no_write_467() {
  local hits
  hits="$(code_467 "$1" | grep -nE '(:[[:space:]]*write([[:space:]]|$)|write-all|check-runs|check-suites)')"
  [ -z "$hits" ] && return 0
  printf '%s\n' "$hits"
  return 1
}
# token_steps_467 <workflow> — the step (or job, or the whole workflow) whose
# code hands it a token, one per line (item 6).
token_steps_467() {
  code_467 "$1" | awk '
    /^[A-Za-z]/ { where = "the whole workflow" }
    /^  [A-Za-z0-9_-]+:[[:space:]]*$/ { where = "job " $1 " (every step)" }
    /^      - / { where = $0; sub(/^      - (name|uses):[[:space:]]*/, "", where) }
    /github\.token|GITHUB_TOKEN|secrets\./ { print where }
  ' | sort -u
}
token_expect_467() { # <workflow> — exit 1 and the list, unless it is exactly the Review Recorded step
  local got
  got="$(token_steps_467 "$1")"
  [ "$got" = "Fetch the PR's review prose, then check for a recorded decision" ] && return 0
  printf 'steps given a token: %s\n' "${got:-none}"
  return 1
}

# 3. Each check is reported under its own name and kind, from its own step's
#    outcome, and the job holds the rule of table_467 (SEC-IAENG-467-05,
#    CR-467-01). The table itself has nine distinct ids and nine distinct
#    names. The mutants: one check reading another's outcome (M1, and its
#    form in the report line), a required check reported as advisory (M2), a
#    required step given back continue-on-error (it replaces the hold step's
#    mutant M8: the hold step is gone, and this rule is what held), an
#    advisory step that no longer continues on error, an advisory step moved
#    before a required one, a check step that stops running after a failure,
#    and the report step continuing on error.
TOTAL=$((TOTAL + 1))
if [ "$(cut -d'|' -f2 <<< "$CHECKS_467" | sort -u | wc -l)" -eq 9 ] \
   && [ "$(cut -d'|' -f1 <<< "$CHECKS_467" | sort -u | wc -l)" -eq 9 ]; then
  [ -n "$VERBOSE" ] && printf '   ok   the table of the nine checks has nine distinct ids and nine distinct names\n'
else
  FAILED=$((FAILED + 1)); printf '   FAIL the table of the nine checks has nine distinct ids and nine distinct names\n'
fi
guard_expect_467 0 "each check is reported under its name and kind from its own step, and no required step continues on error" table_467 "$PRV_467"
guard_expect_467 0 "... in this repository's installed copy too" table_467 "$SCRIPTS/../../.github/workflows/pr-validation.yml"
# mut_line_467 <name> <exact line> <replacement, or "" to delete it> [<anchor>]
# — the workflow with the first <exact line> after <anchor> (or anywhere)
# replaced; written to $WORK/jobs-mut-467/<name>.yml.
mut_line_467() {
  awk -v old="$2" -v new="$3" -v anchor="${4:-}" '
    anchor == "" || $0 == anchor { armed = 1 }
    armed && !done && $0 == old { done = 1; if (new != "") print new; next }
    { print }
  ' "$PRV_467" > "$WORK/jobs-mut-467/$1.yml"
}
# mut_add_467 <name> <anchor> <line> — the workflow with <line> added after <anchor>.
mut_add_467() {
  awk -v anchor="$2" -v add="$3" '{ print } $0 == anchor { print add }' "$PRV_467" > "$WORK/jobs-mut-467/$1.yml"
}
mut_line_467 m1-outcome "$WUE_ENV_467" "$WUE_ENV_M1_467"
mut_line_467 m1-report "$WUE_REPORT_467" "$WUE_REPORT_M1_467"
mut_line_467 m2-advisory "$PRC_REPORT_467" "$PRC_REPORT_M2_467"
mut_add_467 required-continues '        id: pr_size' '        continue-on-error: true'
mut_line_467 advisory-stops '        continue-on-error: true' '' '        id: risk_map'
mut_line_467 stops-after-failure "$IF_ALWAYS_467" "$IF_SUCCESS_467" '        id: employee_trailer'
mut_add_467 report-continues "      - name: $REPORT_STEP_467" '        continue-on-error: true'
awk -v mv="      - name: Fetch the PR's review prose, then check for a recorded decision" \
    -v at="      - name: Resolve each commit's Work Unit trailer against the registry" '
  NR == FNR { if ($0 == mv) on = 1; else if (on && /^      - /) on = 0; if (on) blk = blk $0 "\n"; next }
  $0 == mv { skip = 1; next }
  skip && /^      - / { skip = 0 }
  skip { next }
  $0 == at { printf "%s", blk }
  { print }
' "$PRV_467" "$PRV_467" > "$WORK/jobs-mut-467/advisory-first.yml"
for m in m1-outcome m1-report m2-advisory required-continues advisory-stops advisory-first stops-after-failure report-continues; do
  guard_expect_467 1 "the guard refuses the mutant: $m" table_467 "$WORK/jobs-mut-467/$m.yml"
  case "$m" in
    m1-outcome) expect_line "Work Unit Exists: the report step does not read OUT_WORK_UNIT_EXISTS from steps.work_unit_exists.outcome, once" ;;
    m2-advisory) expect_line "PR Compliance: the report step does not report it once, as required, from \$OUT_PR_COMPLIANCE" ;;
    required-continues) expect_line "PR Size: a required step continues on error" ;;
    advisory-first) expect_line "an advisory step runs before a required one" ;;
  esac
done

# 4. A newer push cancels the run it replaces, and a push to a protected
#    branch is never cancelled by another.
for f in pr-validation framework-validation data-policy ci-build-test; do
  TOTAL=$((TOTAL + 1))
  CC_467="$(sed -n '/^concurrency:/,/^[A-Za-z]/p' "$SCRIPTS/../github-actions/$f.yml")"
  WFTEXT_467="$(cat "$SCRIPTS/../github-actions/$f.yml")"
  if grep -qE '^  cancel-in-progress: true$' <<< "$CC_467" \
     && grep -qF 'github.event.pull_request.number' <<< "$CC_467" \
     && { ! grep -qE '^  push:' <<< "$WFTEXT_467" || grep -qF 'github.run_id' <<< "$CC_467"; }; then
    [ -n "$VERBOSE" ] && printf '   ok   %s.yml: a newer event on the Pull Request cancels the run it replaces\n' "$f"
  else
    FAILED=$((FAILED + 1)); printf '   FAIL %s.yml: a newer event on the Pull Request cancels the run it replaces\n' "$f"
  fi
done

# 5. No write permission anywhere in the workflow, and no Checks API call:
#    the required check is the job's own result. A token that writes check
#    runs, in a job that runs the Pull Request's scripts, could forge any
#    required check on any commit. The guard is no_write_467, above.
guard_expect_467 0 "pr-validation.yml grants no write permission and calls no Checks API" no_write_467 "$PRV_467"
guard_expect_467 0 "... nor does this repository's installed copy" no_write_467 "$SCRIPTS/../../.github/workflows/pr-validation.yml"
sed -E 's/^      pull-requests: read$/&\n      checks: write/' "$PRV_467" > "$WORK/jobs-mut-467/checks-write.yml"
guard_expect_467 1 "the guard refuses the mutant: checks: write given back to the job" no_write_467 "$WORK/jobs-mut-467/checks-write.yml"

# 6. The token is handed to one step, the one that cannot work without it:
#    Review Recorded reads the Pull Request's comments through the API. The
#    guard is token_expect_467, above.
guard_expect_467 0 "only the Review Recorded step is given the token" token_expect_467 "$PRV_467"
TOKEN_LIT_467="$(cat <<'LITERAL'
          GH_TOKEN: ${{ github.token }}
LITERAL
)"
awk -v add="$TOKEN_LIT_467" '{ print } /^        id: work_unit_exists$/ { f = 1 } f && /^        env:$/ { print add; f = 0 }' \
  "$PRV_467" > "$WORK/jobs-mut-467/token-in-wue.yml"
guard_expect_467 1 "the guard refuses the mutant: the token handed to Work Unit Exists" token_expect_467 "$WORK/jobs-mut-467/token-in-wue.yml"

# 7. The checks that only read the change (and the suites decision) run
#    before the first step that executes a file of the Pull Request
#    (SECURITY.md, Where the boundary is). Their failure is the job's in
#    their own step: they are required, and item 3 holds that no required
#    step continues on error.
guard_expect_467 0 "the checks that read the change run before the PR's code runs" isolation_467 "$PRV_467"
guard_expect_467 0 "... in this repository's installed copy too" isolation_467 "$SCRIPTS/../../.github/workflows/pr-validation.yml"
PRCODE_LIT_467="$(cat <<'LITERAL'
          "$SCRIPTS/check-pr-size.sh" "$BASE_SHA" "$HEAD_SHA"
LITERAL
)"
awk -v add="$PRCODE_LIT_467" '/^          shellcheck --version$/ { print add } { print }' "$PRV_467" > "$WORK/jobs-mut-467/grader-after-pr-code.yml"
guard_expect_467 1 "the guard refuses the mutant: grader-after-pr-code" isolation_467 "$WORK/jobs-mut-467/grader-after-pr-code.yml"

# 8. The job's checkouts leave no credential in .git/config, in the PR Checks
#    job and in both suites. That does not keep the token from a step's
#    scripts (a step can reach the runner's copy); it keeps it out of a file
#    any script reads.
guard_expect_467 0 "the PR Checks job checks out with persist-credentials: false, and so do both suites" persist_467 "$PRV_467"
sed -E '/^  checks:/,/^  script-tests:/{/persist-credentials: false/d}' "$PRV_467" > "$WORK/jobs-mut-467/persisted.yml"
guard_expect_467 1 "the guard refuses the mutant: the PR Checks job persists credentials" persist_467 "$WORK/jobs-mut-467/persisted.yml"

# 9. (The step that held the result of the checks that read the change is
#    gone: item 3's rule holds each required check in its own step.)
#
# 10. The report step, run as the runner runs it, with a gh on PATH that logs
#     every call: it must make none.
REPORT_467="$WORK/report-step-467.sh"
wf_step_run "$PRV_467" "$REPORT_STEP_467" > "$REPORT_467"
TOTAL=$((TOTAL + 1))
if grep -q 'FAILED_REQUIRED' "$REPORT_467"; then
  [ -n "$VERBOSE" ] && printf '   ok   the report step is lifted out of pr-validation.yml\n'
else
  FAILED=$((FAILED + 1)); printf '   FAIL the report step could not be lifted out of pr-validation.yml\n'
fi
GH_STUB_467="$WORK/gh-stub-467"
mkdir -p "$GH_STUB_467"
cat > "$GH_STUB_467/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG_467"
exit 0
STUB
chmod +x "$GH_STUB_467/gh"

# report_467 <expected-exit> <description> [NAME=value...] — the step with
# every check passed, except what the arguments set. LAST_OUTPUT is the step's
# output; the summary is left in SUMMARY_467, the gh calls in GH_LOG_467.
SUMMARY_467="$WORK/summary-467.md"
GH_LOG_467="$WORK/gh-467.log"
: > "$GH_LOG_467"
report_467() {
  local want="$1" desc="$2"
  shift 2
  : > "$SUMMARY_467"
  expect "$want" "$desc" -- env PATH="$GH_STUB_467:$PATH" GH_LOG_467="$GH_LOG_467" GITHUB_STEP_SUMMARY="$SUMMARY_467" \
    OUT_PR_COMPLIANCE=success OUT_WORK_UNIT_EXISTS=success OUT_EMPLOYEE_TRAILER=success \
    OUT_SHELLCHECK=success OUT_YAML_LINT=success OUT_PR_SIZE=success \
    OUT_REVIEW_RECORDED=success OUT_RISK_MAP=success OUT_INLINE_SUPPRESSION=success \
    "$@" bash "$REPORT_467"
}

report_467 0 "every check passed: the PR Checks job passes"
expect_output "Every required check passed."
LAST_OUTPUT="$(cat "$SUMMARY_467")"
expect_line "| Shellcheck Adapters | required | passed |"
expect_line "| Inline Suppression (advisory) | advisory | passed |"

report_467 1 "a required check failed: the PR Checks job fails" OUT_PR_SIZE=failure
expect_output "::error title=PR Size::PR Size FAILED"
expect_output "::error title=PR Checks::Failed required checks: PR Size"
LAST_OUTPUT="$(cat "$SUMMARY_467")"
expect_output "| PR Size | required | FAILED"
expect_output "**Failed required checks:** PR Size"

report_467 0 "only advisory checks failed: the PR Checks job still passes" OUT_RISK_MAP=failure OUT_REVIEW_RECORDED=failure
expect_output "::warning title=Risk Map (advisory)::Risk Map (advisory) (advisory, does not fail PR Checks) FAILED"
expect_output "::warning title=Review Recorded (advisory)::"
LAST_OUTPUT="$(cat "$SUMMARY_467")"
expect_output "| Risk Map (advisory) | advisory | FAILED"

report_467 1 "a required check whose step was skipped counts as failed" OUT_WORK_UNIT_EXISTS=skipped
expect_output "::error title=Work Unit Exists::Work Unit Exists FAILED: its step did not run (outcome: skipped)"

report_467 1 "a required check with no outcome at all counts as failed" OUT_EMPLOYEE_TRAILER=
expect_output "::error title=Employee Trailer::Employee Trailer FAILED: its step did not run (outcome: none)"

# Each of the nine, failed alone, from the table: a required one fails the
# job under its own name, an advisory one only warns.
for ROW_467 in "${ROWS_467[@]}"; do
  IFS='|' read -r NAME_467 ID_467 KIND_467 <<< "$ROW_467"
  if [ "$KIND_467" = required ]; then
    report_467 1 "$NAME_467 failed: the PR Checks job fails and names it" "OUT_${ID_467^^}=failure"
    expect_output "::error title=$NAME_467::$NAME_467 FAILED: its step's log in this job says why"
    expect_output "::error title=PR Checks::Failed required checks: $NAME_467"
  else
    report_467 0 "$NAME_467 failed: the PR Checks job still passes, with a warning" "OUT_${ID_467^^}=failure"
    expect_output "::warning title=$NAME_467::$NAME_467 (advisory, does not fail PR Checks) FAILED"
  fi
done

TOTAL=$((TOTAL + 1))
if [ ! -s "$GH_LOG_467" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   the report step makes no API call, in any case above\n'
else
  FAILED=$((FAILED + 1)); printf '   FAIL the report step called gh:\n'
  sed 's/^/        | /' "$GH_LOG_467"
fi

# 11. The suites decision, run as the runner runs it: skipped only on an
#     adopter whose Pull Request leaves the framework pin where it was.
DECIDE_467="$WORK/decide-step-467.sh"
wf_step_run "$PRV_467" "Decide whether the framework's suites run" > "$DECIDE_467"
TOTAL=$((TOTAL + 1))
if grep -q 'decide false' "$DECIDE_467"; then
  [ -n "$VERBOSE" ] && printf '   ok   the suites decision is lifted out of pr-validation.yml\n'
else
  FAILED=$((FAILED + 1)); printf '   FAIL the suites decision could not be lifted out of pr-validation.yml\n'
fi
# The same decision without --ignore-submodules=none: the mutant the
# ignore = all case below must tell apart, or that case proves nothing.
DECIDE_MUT_467="$WORK/decide-step-467-mutant.sh"
sed 's/ --ignore-submodules=none//' "$DECIDE_467" > "$DECIDE_MUT_467"
OUT_467="$WORK/gh-output-467"
# decide_467 <expected run=> <description> <base> <head> [framework root] [step]
decide_467() {
  local want="$1" desc="$2" base="$3" head="$4" root="${5-ia-engineering}" step="${6:-$DECIDE_467}"
  : > "$OUT_467"
  expect 0 "$desc" -- env GITHUB_OUTPUT="$OUT_467" GITHUB_STEP_SUMMARY="$WORK/decide-summary-467.md" \
    BASE_SHA="$base" HEAD_SHA="$head" FRAMEWORK_ROOT="$root" bash "$step"
  LAST_OUTPUT="$(cat "$OUT_467")"
  expect_line "run=$want"
}

new_repo fw-467
FW_467="$PWD"
new_repo adopter-467
git -c protocol.file.allow=always submodule add -q "$FW_467" ia-engineering >/dev/null 2>&1
git commit -q -m "chore(adopt): add the framework"
BASE_467="$(git rev-parse HEAD)"
echo "a change of the project's own" > product.txt
git add product.txt && git commit -q -m "feat: the project's own change"
OWN_467="$(git rev-parse HEAD)"
git -C "$FW_467" commit -q --allow-empty -m "a newer framework"
git -C ia-engineering -c protocol.file.allow=always fetch -q origin && git -C ia-engineering checkout -q FETCH_HEAD
git add ia-engineering && git commit -q -m "chore: move the framework pin"
PIN_467="$(git rev-parse HEAD)"

decide_467 false "an adopter's Pull Request that leaves the pin: the suites are skipped" "$BASE_467" "$OWN_467"
decide_467 true "an adopter's Pull Request that moves the pin: the suites run" "$BASE_467" "$PIN_467"
decide_467 true "a base that cannot be read: the suites run" 0000000000000000000000000000000000000000 "$OWN_467"
decide_467 true "no framework submodule located: the suites run" "$BASE_467" "$OWN_467" ""
# An event that names no base or no head commit (QA, DEF-586-06). git fills
# an empty side with HEAD, here the commit that moved the pin, and both diffs
# below would read "pin not moved": the step must decide on the empty value.
decide_467 true "an event with no base commit: the suites run" "" "$OWN_467"
decide_467 true "an event with no head commit: the suites run" "$PIN_467" ""

# The base moved the pin after the branch forked, and the branch did not
# touch it (Code Reviewer, CR-467-07). The decision diffs from the merge base
# (three dots), so the branch's own change is all it sees, and the suites are
# skipped: the merge result's pin was tested on the Pull Request that moved
# it. The same decision with two dots compares the base's tip with the
# branch, sees the pin differ, and runs them: the case tells them apart.
SIDE_467="$(git commit-tree "$BASE_467^{tree}" -p "$BASE_467" -m "a branch forked before the pin moved" < /dev/null)"
DECIDE_TWO_DOTS_467="$WORK/decide-step-467-two-dots.sh"
sed 's/\("[$]BASE_SHA[.][.]\)[.]\([$]HEAD_SHA"\)/\1\2/' "$DECIDE_467" > "$DECIDE_TWO_DOTS_467"
decide_467 false "the base moved the pin, the branch did not: the suites are skipped" "$PIN_467" "$SIDE_467"
decide_467 true "... and the decision with two dots runs them (the case tells them apart)" \
  "$PIN_467" "$SIDE_467" ia-engineering "$DECIDE_TWO_DOTS_467"

# A .gitmodules that says ignore = all hides a moved pin from a plain git
# diff (Security Engineer, review of PR #586). The gitlink is written with
# update-index, which no submodule setting filters.
git config -f .gitmodules submodule.ia-engineering.ignore all
git add .gitmodules && git commit -q -m "chore: ignore the framework submodule"
IGN_BASE_467="$(git rev-parse HEAD)"
git -C "$FW_467" commit -q --allow-empty -m "a framework newer still"
git update-index --cacheinfo "160000,$(git -C "$FW_467" rev-parse HEAD),ia-engineering"
git commit -q -m "chore: move the framework pin under ignore = all"
IGN_HEAD_467="$(git rev-parse HEAD)"
decide_467 true "a pin moved while .gitmodules says ignore = all: the suites run" "$IGN_BASE_467" "$IGN_HEAD_467"
decide_467 false "... and the decision without --ignore-submodules=none misses it (the case tells them apart)" \
  "$IGN_BASE_467" "$IGN_HEAD_467" ia-engineering "$DECIDE_MUT_467"

cd "$FW_467" || exit 1
mkdir -p Core
printf '# AI Manifest\n' > Core/AI_MANIFEST.md
printf '# Agent Conduct\n' > Core/AGENT_CONDUCT.md
git add -A && git commit -q -m "the framework's own Core"
decide_467 true "the framework's own repository: the suites run" "$(git rev-parse HEAD~1)" "$(git rev-parse HEAD)" .

# 12. The two suites carry exactly that gate: a skipped job starts no runner,
#     and GitHub reports it as Success under its required name.
for j in script-tests hook-tests; do
  TOTAL=$((TOTAL + 1))
  HEADER_467="$(sed -n "/^  $j:/,/^    runs-on:/p" "$PRV_467")"
  if [ "$(sed -nE 's/^    if:[[:space:]]*//p' <<< "$HEADER_467")" = "$GATE_467" ] \
     && grep -qE '^    needs: checks$' <<< "$HEADER_467"; then
    [ -n "$VERBOSE" ] && printf '   ok   %s needs the PR Checks job and carries its gate\n' "$j"
  else
    FAILED=$((FAILED + 1)); printf '   FAIL %s needs the PR Checks job and carries its gate\n' "$j"
  fi
done
cd "$CWD_467" || exit 1

# ------------------------------------- check-control-paths.sh (WU-IAENG-309) --

CHECK_CP="$SCRIPTS/check-control-paths.sh"

# CP_RUN <printf-%b-text-of-the-path-list> [-z]
CP_RUN=(bash -c "printf '%b' \"\$1\" | bash '$CHECK_CP' \"\${@:2}\"" _)

section "check-control-paths.sh — the pull_request_target guard's path matcher (WU-IAENG-309)"

expect 0 "ordinary source and docs paths are not control paths" -- "${CP_RUN[@]}" 'src/app.c\nREADME.md\ndocs/a.md\n'
expect_output "none of the 3"
expect 0 "an empty change list passes" -- "${CP_RUN[@]}" ''
expect 1 "a workflow file is a control path" -- "${CP_RUN[@]}" 'src/a.c\n.github/workflows/pr-validation.yml\n'
expect_output "control path touched: .github/workflows/pr-validation.yml"
expect 1 "the Adapter copy of a workflow is a control path" -- "${CP_RUN[@]}" 'Adapters/github-actions/data-policy.yml\n'
expect 1 "a git hook is a control path" -- "${CP_RUN[@]}" 'Adapters/git-hooks/commit-msg\n'
expect 1 "a check script is a control path" -- "${CP_RUN[@]}" 'Adapters/scripts/check-employee-trailers.sh\n'
expect 1 "a check script test is a control path" -- "${CP_RUN[@]}" 'Adapters/scripts/tests/run.sh\n'
expect 1 "the suppression pattern file is a control path" -- "${CP_RUN[@]}" 'Adapters/scripts/suppression-patterns.tsv\n'
expect 1 "a runtime hook at depth is a control path" -- "${CP_RUN[@]}" 'Adapters/ai-runtimes/claude-code/hooks/tests/x.tsv\n'
expect 0 "a runtime file outside hooks/ is not" -- "${CP_RUN[@]}" 'Adapters/ai-runtimes/claude-code/README.md\n'
expect 1 ".claude/settings.json is a control path" -- "${CP_RUN[@]}" '.claude/settings.json\n'
expect 1 "the roster is a control path" -- "${CP_RUN[@]}" 'Registry/employees.yml\n'
expect 0 "another registry file is not" -- "${CP_RUN[@]}" 'Registry/work-units.yml\n'
expect 1 "an allow file is a control path" -- "${CP_RUN[@]}" '.ia-engineering/suppression.allow\n'
expect 1 "the risk map is a control path" -- "${CP_RUN[@]}" '.ia-engineering/risk-map.yml\n'
expect 1 "the accepted drift entries are a control path (WU-IAENG-456)" -- "${CP_RUN[@]}" '.ia-engineering/drift-accepted.tsv\n'
expect_output "control path touched: .ia-engineering/drift-accepted.tsv"
expect 1 "... in any case spelling" -- "${CP_RUN[@]}" '.IA-Engineering/Drift-Accepted.TSV\n'
expect 0 "... and a file merely named after them is not" -- "${CP_RUN[@]}" '.ia-engineering/drift-accepted.tsv.md\ndocs/drift-accepted.tsv\n'
expect 1 "the root ignore file is a control path" -- "${CP_RUN[@]}" '.gitignore\n'
expect 1 "the root attributes file is a control path" -- "${CP_RUN[@]}" '.gitattributes\n'
expect 1 "an attributes file at depth is a control path" -- "${CP_RUN[@]}" 'vendor/lib/deep/.gitattributes\n'
expect 1 "docs/CODEOWNERS is a control path" -- "${CP_RUN[@]}" 'docs/CODEOWNERS\n'
expect 1 "a .shellcheckrc at the root is a control path" -- "${CP_RUN[@]}" '.shellcheckrc\n'
expect 1 "a .shellcheckrc at depth is a control path" -- "${CP_RUN[@]}" 'Adapters/x/y/.shellcheckrc\n'
expect 1 "an .npmrc at the root is a control path" -- "${CP_RUN[@]}" '.npmrc\n'
expect 1 "an .npmrc at depth is a control path" -- "${CP_RUN[@]}" 'tools/web/.npmrc\n'
expect 1 "the root package.json is a control path" -- "${CP_RUN[@]}" 'package.json\n'
expect 1 "package-lock.json is a control path" -- "${CP_RUN[@]}" 'package-lock.json\n'
expect 1 "node_modules content is a control path" -- "${CP_RUN[@]}" 'node_modules/.bin/x\n'
expect 0 "a nested package.json is not" -- "${CP_RUN[@]}" 'examples/app/package.json\n'
expect 1 "a runtime settings example is a control path" -- "${CP_RUN[@]}" 'Adapters/ai-runtimes/claude-code/settings.example.json\n'
expect 1 "a runtime install-hooks.sh is a control path" -- "${CP_RUN[@]}" 'Adapters/ai-runtimes/claude-code/install-hooks.sh\n'
expect 1 "generate-agents.sh is a control path" -- "${CP_RUN[@]}" 'Adapters/ai-runtimes/generate-agents.sh\n'
expect 0 ".claude/agents stays out of the list" -- "${CP_RUN[@]}" '.claude/agents/x.md\n.claude/commands/y.md\n'
expect 1 ".gitmodules is a control path"-- "${CP_RUN[@]}" '.gitmodules\n'
expect 1 "the ia-engineering gitlink is a control path" -- "${CP_RUN[@]}" 'ia-engineering\n'
expect 0 "a file merely inside a similarly named directory is not the gitlink" -- "${CP_RUN[@]}" 'docs/ia-engineering\nia-engineering-notes.md\n'
expect 1 "matching is case-insensitive (fail closed)" -- "${CP_RUN[@]}" '.GitHub/Workflows/x.yml\n'
expect 1 "a name with a space is matched, not split" -- "${CP_RUN[@]}" 'Adapters/scripts/a b.sh\n'
expect 1 "a leading-dash name under a control path is matched" -- "${CP_RUN[@]}" 'Adapters/scripts/-rf\n'
expect 0 "a leading-dash ordinary name is inert" -- "${CP_RUN[@]}" '-rf\n'
expect 1 "a .. component is refused, not trusted" -- "${CP_RUN[@]}" 'src/../Adapters/scripts/x\n'
expect 1 "an absolute path is refused" -- "${CP_RUN[@]}" '/etc/passwd\n'
expect 1 "a ./ component is refused" -- "${CP_RUN[@]}" './src/a.c\n'
# The NUL-delimited form is what the workflow feeds: a newline inside a name
# must not split it into a second, control-looking, path.
expect 0 "a newline inside a name does not fabricate a control path (-z)" -- "${CP_RUN[@]}" 'src/x\n.github/workflows/y\0' -z
expect_output "none of the 1"
expect 1 "a newline before a real control path still flags it (-z)" -- "${CP_RUN[@]}" 'a\nb\0.github/workflows/y\0' -z
expect 1 "one control path among many NUL-delimited names (-z)" -- "${CP_RUN[@]}" 'a b\0-x\0Adapters/git-hooks/pre-push\0c\0' -z
expect 2 "an unknown option is a usage error" -- "${CP_RUN[@]}" 'a\n' --bogus

# ------------------------ check-control-path-approval.sh (WU-IAENG-361) --
#
# The Control Path Guard's decision, which lived as inline shell in
# control-path-guard.yml until WU-IAENG-361. The script reads the PR through
# `gh api`, and that API is the one thing stubbed: a PATH shim answers its two
# reads (the PR head, the file listing) from files and logs every call. The
# matcher it runs is the real check-control-paths.sh beside it. Every refusal
# is asserted on its message, not only on its exit code.

CHECK_CPA="$SCRIPTS/check-control-path-approval.sh"
CPA_BIN="$WORK/cpa-bin"
CPA_DATA="$WORK/cpa-data"
mkdir -p "$CPA_BIN"
cat > "$CPA_BIN/gh" <<'FAKEGH'
#!/usr/bin/env bash
# Fake gh. `api repos/R/pulls/N --jq .head.sha` prints the next line of
# $CPA_DATA/heads; `api repos/R/pulls/N/files --paginate` prints
# $CPA_DATA/files.json, or fails when $CPA_DATA/files.fail exists.
printf '%s\n' "$*" >> "$CPA_DATA/calls"
[ "${1:-}" = api ] || exit 90
case "${2:-}" in
  */files)
    [ -e "$CPA_DATA/files.fail" ] && { echo "gh: HTTP 502" >&2; exit 1; }
    cat "$CPA_DATA/files.json" ;;
  *)
    n=$(( $(cat "$CPA_DATA/n") + 1 ))
    echo "$n" > "$CPA_DATA/n"
    sed -n "${n}p" "$CPA_DATA/heads" ;;
esac
FAKEGH
chmod +x "$CPA_BIN/gh"

CPA_H1="$(printf '%040d' 0 | tr 0 a)"
CPA_H2="$(printf '%040d' 0 | tr 0 b)"
CPA_OK='control-change/approved'

# cpa_api <files-json> <head-before> [<head-after>] — resets the fake API.
cpa_api() {
  rm -rf "$CPA_DATA"
  mkdir -p "$CPA_DATA"
  printf '%s' "$1" > "$CPA_DATA/files.json"
  printf '%s\n' "$2" "${3:-$2}" > "$CPA_DATA/heads"
  echo 0 > "$CPA_DATA/n"
  : > "$CPA_DATA/calls"
}

# cpa_calls <expected-calls-joined-by-|> <description>
cpa_calls() {
  TOTAL=$((TOTAL + 1))
  if [ "$(tr '\n' '|' < "$CPA_DATA/calls")" = "$1" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$2"
    return 0
  fi
  printf '   FAIL %s\n' "$2"
  sed 's/^/        | /' "$CPA_DATA/calls"
  FAILED=$((FAILED + 1))
  return 1
}

# The event as the workflow's env: block passes it: a push (synchronize) by the
# Director on head H1 of a PR changing 2 files. A case appends the assignments
# it changes; for env, the later one wins. CPA_BASE leaves DIRECTOR_LOGIN unset.
CPA_BASE=(env -u DIRECTOR_LOGIN PATH="$CPA_BIN:$PATH" CPA_DATA="$CPA_DATA" GH_TOKEN=unused
  REPO=o/r PR_NUMBER=7 CHANGED_FILES=2 ACTION=synchronize LABEL_ADDED= SENDER=dir
  EVENT_HEAD="$CPA_H1" LABELS_JSON='[]' APPROVAL_LABEL="$CPA_OK")
CPA_ENV=("${CPA_BASE[@]}" DIRECTOR_LOGIN=dir)
CPA_PLAIN='[{"filename":"src/a.c"},{"filename":"README.md"}]'
CPA_CTRL='[{"filename":"src/a.c"},{"filename":".github/workflows/x.yml"}]'
CPA_HEAD="api repos/o/r/pulls/7 --jq .head.sha|"
CPA_LIST="api repos/o/r/pulls/7/files --paginate|"
CPA_LAST="needs '$CPA_OK' applied by the Director (dir) as the LAST event on this head"

section "check-control-path-approval.sh — the Control Path Guard's decision (WU-IAENG-361)"

cpa_api "$CPA_PLAIN" "$CPA_H1"
expect 0 "no control path touched passes" -- "${CPA_ENV[@]}" bash "$CHECK_CPA"
expect_output "No control path is touched."
expect_output "none of the 2 changed paths"
cpa_calls "$CPA_HEAD$CPA_LIST$CPA_HEAD" "the head is read before and after the listing, in that order"

cpa_api '[{"filename":"src/a.c"}][{"filename":"README.md"},{"filename":"docs/x.md"}]' "$CPA_H1"
expect 0 "a paginated listing is counted across its pages" -- "${CPA_ENV[@]}" CHANGED_FILES=3 bash "$CHECK_CPA"
expect_output "none of the 3 changed paths"

# Happy path: this event IS the Director applying the approval label.
cpa_api "$CPA_CTRL" "$CPA_H1"
expect 0 "the Director applying the label as this event passes" -- "${CPA_ENV[@]}" \
  ACTION=labeled LABEL_ADDED="$CPA_OK" LABELS_JSON="[\"$CPA_OK\"]" bash "$CHECK_CPA"
expect_output "::notice::Control paths are touched and the Director (dir) has just applied '$CPA_OK' to this head. Passing."
expect_output "control path touched: .github/workflows/x.yml"

cpa_api "$CPA_CTRL" "$CPA_H1"
expect 1 "a control path touched with no approval fails" -- "${CPA_ENV[@]}" bash "$CHECK_CPA"
expect_output "$CPA_LAST"

# Label not last: the approval label is on the PR, but this event is not the
# Director applying it.
cpa_api "$CPA_CTRL" "$CPA_H1"
expect 1 "another label added after the approval voids it" -- "${CPA_ENV[@]}" \
  ACTION=labeled LABEL_ADDED=bug LABELS_JSON="[\"$CPA_OK\",\"bug\"]" bash "$CHECK_CPA"
expect_output "$CPA_LAST"
cpa_api "$CPA_CTRL" "$CPA_H1"
expect 1 "another label removed after the approval voids it" -- "${CPA_ENV[@]}" \
  ACTION=unlabeled LABEL_ADDED=bug LABELS_JSON="[\"$CPA_OK\"]" bash "$CHECK_CPA"
expect_output "$CPA_LAST"
cpa_api "$CPA_CTRL" "$CPA_H1"
expect 1 "a push after the approval voids it" -- "${CPA_ENV[@]}" \
  LABELS_JSON="[\"$CPA_OK\"]" bash "$CHECK_CPA"
expect_output "$CPA_LAST"
cpa_api "$CPA_CTRL" "$CPA_H1"
expect 1 "a labeled event whose label is no longer on the PR fails" -- "${CPA_ENV[@]}" \
  ACTION=labeled LABEL_ADDED="$CPA_OK" LABELS_JSON='[]' bash "$CHECK_CPA"
expect_output "$CPA_LAST"

cpa_api "$CPA_CTRL" "$CPA_H1"
expect 1 "the approval label applied by someone else fails" -- "${CPA_ENV[@]}" \
  ACTION=labeled LABEL_ADDED="$CPA_OK" LABELS_JSON="[\"$CPA_OK\"]" SENDER=someone bash "$CHECK_CPA"
expect_output "$CPA_LAST"

cpa_api "$CPA_CTRL" "$CPA_H1"
expect 2 "an empty Director login fails closed" -- "${CPA_ENV[@]}" DIRECTOR_LOGIN= \
  ACTION=labeled LABEL_ADDED="$CPA_OK" LABELS_JSON="[\"$CPA_OK\"]" SENDER= bash "$CHECK_CPA"
expect_output "the repository variable IAENG_DIRECTOR_LOGIN is not set, so no approval can be recognised"
cpa_api "$CPA_CTRL" "$CPA_H1"
expect 2 "an unset Director login fails closed" -- "${CPA_BASE[@]}" bash "$CHECK_CPA"
expect_output "the repository variable IAENG_DIRECTOR_LOGIN is not set, so no approval can be recognised"

cpa_api "$CPA_PLAIN" "$CPA_H2"
expect 2 "a head moved before the listing fails closed" -- "${CPA_ENV[@]}" bash "$CHECK_CPA"
expect_output "The PR head moved since this event ($CPA_H1 -> $CPA_H2). Failing closed"
cpa_calls "$CPA_HEAD" "nothing is listed once the head has moved"
cpa_api "$CPA_PLAIN" "$CPA_H1" "$CPA_H2"
expect 2 "a head moved during the listing fails closed" -- "${CPA_ENV[@]}" bash "$CHECK_CPA"
expect_output "The PR head moved while its files were being listed ($CPA_H1 -> $CPA_H2). Failing closed."

cpa_api "$CPA_PLAIN" "$CPA_H1"
expect 2 "a listing shorter than changed_files fails closed" -- "${CPA_ENV[@]}" CHANGED_FILES=3 bash "$CHECK_CPA"
expect_output "The API listed 2 files but the PR reports 3. Refusing to guess."
cpa_api "$CPA_PLAIN" "$CPA_H1"
expect 2 "3000 changed files cannot be listed and fail" -- "${CPA_ENV[@]}" CHANGED_FILES=3000 bash "$CHECK_CPA"
expect_output "This PR changes 3000 files; the API lists at most 3000"
cpa_api "$CPA_PLAIN" "$CPA_H1"
expect 2 "an event head that is not a full SHA fails closed" -- "${CPA_ENV[@]}" EVENT_HEAD=abc123 bash "$CHECK_CPA"
expect_output "The event carries no valid head SHA. Failing closed."
cpa_api "$CPA_PLAIN" "$CPA_H1"
touch "$CPA_DATA/files.fail"
expect 2 "a failed listing fails closed" -- "${CPA_ENV[@]}" bash "$CHECK_CPA"
expect_output_absent "No control path is touched."

cpa_api '[{"filename":"src/x.sh","previous_filename":"Adapters/scripts/x.sh"}]' "$CPA_H1"
expect 1 "a file renamed OUT of a control path is caught" -- "${CPA_ENV[@]}" CHANGED_FILES=1 bash "$CHECK_CPA"
expect_output "control path touched: Adapters/scripts/x.sh"
cpa_api '[{"filename":".github/workflows/::error::x"}]' "$CPA_H1"
expect 1 "a file name cannot inject a workflow command" -- "${CPA_ENV[@]}" CHANGED_FILES=1 bash "$CHECK_CPA"
expect_output "control path touched: .github/workflows/: :error: :x"

# Inputs no GitHub event lacks, refused rather than read as a pass: inside `if`,
# `[ x -ge 3000 ]` on a non-integer is false, which skipped the size and count
# guards in the inline version.
cpa_api "$CPA_PLAIN" "$CPA_H1"
expect 2 "a CHANGED_FILES that is not a count fails closed" -- "${CPA_ENV[@]}" CHANGED_FILES=two bash "$CHECK_CPA"
expect_output "CHANGED_FILES is not a file count"
cpa_api "$CPA_PLAIN" "$CPA_H1"
expect 2 "an empty REPO fails closed" -- "${CPA_ENV[@]}" REPO= bash "$CHECK_CPA"
expect_output "REPO is not set"

# The matcher's own failure is not a verdict. A copy of the script beside a
# matcher that exits 2.
mkdir -p "$WORK/cpa-broken"
cp "$CHECK_CPA" "$WORK/cpa-broken/"
printf '#!/usr/bin/env bash\nexit 2\n' > "$WORK/cpa-broken/check-control-paths.sh"
chmod +x "$WORK/cpa-broken/check-control-paths.sh"
cpa_api "$CPA_CTRL" "$CPA_H1"
expect 2 "a matcher failure fails closed" -- "${CPA_ENV[@]}" bash "$WORK/cpa-broken/check-control-path-approval.sh"
expect_output "check-control-paths.sh failed (exit 2). Failing closed."

# A jq that cannot read the listing, and a command the script does not test
# explicitly, are not evaluated: exit 2 and the message that says which
# (WU-IAENG-390, #331). The message is asserted, not the code alone: before
# the fix `set -e` exited with jq's own status, which can already be 2.
cpa_api 'not json' "$CPA_H1"
expect 2 "a listing that is not JSON is not evaluated (exit 2)" -- "${CPA_ENV[@]}" bash "$CHECK_CPA"
expect_output "The file listing could not be read as JSON. Failing closed."
# Countable (one element) but holding no file objects: the count passes and
# the name extraction fails.
cpa_api '[[1,2]]' "$CPA_H1"
expect 2 "a listing whose entries hold no file names is not evaluated (exit 2)" -- \
  "${CPA_ENV[@]}" CHANGED_FILES=1 bash "$CHECK_CPA"
expect_output "The file names could not be read from the listing. Failing closed."
# The ERR trap: a sed that fails only on the report the script prints.
CPA390_SED="$WORK/cpa390-sed"
mkdir -p "$CPA390_SED"
cat > "$CPA390_SED/sed" <<SHIM
#!/usr/bin/env bash
[ "\${1:-}" = 's/::/: :/g' ] && { echo "sed (WU-IAENG-390 shim): failing" >&2; exit 4; }
exec "$(command -v sed)" "\$@"
SHIM
chmod +x "$CPA390_SED/sed"
cpa_api "$CPA_CTRL" "$CPA_H1"
expect 2 "a command the script does not test explicitly is not evaluated (exit 2, the ERR trap)" -- \
  "${CPA_ENV[@]}" PATH="$CPA390_SED:$CPA_BIN:$PATH" bash "$CHECK_CPA"
expect_output "::error::A command failed (exit 4) before the guard could judge this event. Failing closed."

# ------------------------- adopter registry and install (WU-IAENG-320) --------
#
# DEF-1/12/13/14 of the 2 Oct 2026 adoption test (issue #181). A consumer
# project carries the framework under ia-engineering/; the Work Unit Exists
# check must read the PROJECT's registry and never the framework's.

section "check-work-units.sh — a consumer reads its own registry (WU-IAENG-320, DEF-1)"

# mk_consumer <name> — a project whose ia-engineering/ holds the check and its
# helper (a copy, not a link, so the case runs where `ln -s` does not), plus a
# framework registry that lists a framework-only id. Leaves the shell inside it.
mk_consumer() {
  new_repo "$1"
  mkdir -p ia-engineering/Adapters/scripts ia-engineering/Registry
  cp "$CHECK_WU" "$SCRIPTS/merge-classify.sh" ia-engineering/Adapters/scripts/
  printf 'work_units:\n  - id: WU-FRAMEWORK-137\n    employee: Release Manager\n    title: framework only\n    milestone: Testing\n' \
    > ia-engineering/Registry/work-units.yml
}
CONSUMER_WU="ia-engineering/Adapters/scripts/check-work-units.sh"

mk_consumer cons-own
write_wu_registry WU-QA-1 WU-QA-2
git add -A && git commit -q -m "registry

Work Unit: WU-QA-1"
BASE="$(git rev-parse HEAD)"
commit_with "feat: the project's own Work Unit" "Work Unit: WU-QA-2"
expect 0 "a consumer commit claiming a Work Unit in the PROJECT registry passes" -- bash "$CONSUMER_WU" "$BASE" HEAD
expect_output "(resolved)"

mk_consumer cons-fw-only
write_wu_registry WU-QA-1
git add -A && git commit -q -m "registry

Work Unit: WU-QA-1"
BASE="$(git rev-parse HEAD)"
commit_with "feat: claims a framework-only id" "Work Unit: WU-FRAMEWORK-137"
expect 1 "a consumer commit claiming a framework-only id fails" -- bash "$CONSUMER_WU" "$BASE" HEAD
expect_output "WU-FRAMEWORK-137"

mk_consumer cons-no-registry
git add -A && git commit -q -m "no project registry"
BASE="$(git rev-parse HEAD)"
commit_with "feat: claims a framework id with no project registry" "Work Unit: WU-FRAMEWORK-137"
expect 2 "a consumer with no project registry fails, never falling back to the framework's" -- bash "$CONSUMER_WU" "$BASE" HEAD
expect_output "This project has no Work Unit registry"
expect_output "Registry/work-units.yml"

# The starter the bootstrap writes is an EMPTY list. It must not read as a
# parsing failure: the commit that registers the first Work Unit adds an entry
# in the same change, and a commit that registers nothing fails for the true
# reason, an unregistered id.
mk_consumer cons-empty
mkdir -p Registry && printf 'work_units:\n' > Registry/work-units.yml
git add -A && git commit -q -m "starter registry"
BASE="$(git rev-parse HEAD)"
commit_with "feat: nothing registered yet" "Work Unit: WU-QA-1"
expect 1 "an empty starter registry reports the unregistered id, not a parsing failure" -- bash "$CONSUMER_WU" "$BASE" HEAD
expect_output "claims 'WU-QA-1', which is not in"

# SEC-IAENG-320-01: with an empty registry, a bare `Work Unit: ` line (written
# with --cleanup=verbatim, which keeps the trailing space) used to PASS, because
# an empty value matched the empty line of an empty registry. An empty or
# malformed id never resolves.
BASE="$(git rev-parse HEAD)"
echo "$RANDOM" > empty-wu.txt && git add -A
git commit -q --cleanup=verbatim -m "feat: bare trailer

Work Unit: "
expect 1 "a bare 'Work Unit: ' line fails against an empty registry" -- bash "$CONSUMER_WU" "$BASE" HEAD
expect_output "is empty or not a Work Unit id"

mk_consumer cons-malformed
mkdir -p Registry && printf 'work_units:\n  - id: WU-QA-1\n' > Registry/work-units.yml
git add -A && git commit -q -m "registry"
BASE="$(git rev-parse HEAD)"
commit_with "feat: malformed id" "Work Unit: not-an-id"
expect 1 "a malformed Work Unit id fails" -- bash "$CONSUMER_WU" "$BASE" HEAD
expect_output "is empty or not a Work Unit id"

# The non-consumer branch: the framework root (cwd == the script's framework)
# with no registry reports the plain message, not the consumer one.
new_repo fw-no-registry
mkdir -p Adapters/scripts
cp "$CHECK_WU" "$SCRIPTS/merge-classify.sh" Adapters/scripts/
git add -A && git commit -q -m "no registry"
BASE="$(git rev-parse HEAD)"
commit_with "feat: anything" "Work Unit: WU-QA-1"
expect 2 "the framework root with no registry fails closed" -- bash Adapters/scripts/check-work-units.sh "$BASE" HEAD
expect_output "Could not locate Registry/work-units.yml"

# IAENG_REGISTRY_WORK_UNITS, as the script header states: an existing file it
# names is read, and overrides Registry/work-units.yml; a missing one is not a
# registry, and the search falls back to Registry/work-units.yml. The first
# case below used to be labelled "naming a missing file fails closed" and
# passed only because this fixture has no Registry/ (issue #275, item 5): no
# case read the file the variable names.
expect 2 "IAENG_REGISTRY_WORK_UNITS naming a missing file, with no Registry/ to fall back to, fails closed" -- \
  env IAENG_REGISTRY_WORK_UNITS=/nonexistent/devops320.yml bash Adapters/scripts/check-work-units.sh "$BASE" HEAD
expect_output "Could not locate Registry/work-units.yml"
printf 'work_units:\n  - id: WU-QA-1\n' > "$WORK/env-registry-363.yml"
expect 0 "IAENG_REGISTRY_WORK_UNITS naming an existing file is read" -- \
  env IAENG_REGISTRY_WORK_UNITS="$WORK/env-registry-363.yml" bash Adapters/scripts/check-work-units.sh "$BASE" HEAD
expect_output "Registry: $WORK/env-registry-363.yml"
mkdir -p Registry && printf 'work_units:\n  - id: WU-QA-2\n' > Registry/work-units.yml
expect 0 "an existing IAENG_REGISTRY_WORK_UNITS file overrides Registry/work-units.yml" -- \
  env IAENG_REGISTRY_WORK_UNITS="$WORK/env-registry-363.yml" bash Adapters/scripts/check-work-units.sh "$BASE" HEAD
expect_output "Registry: $WORK/env-registry-363.yml"
expect 1 "IAENG_REGISTRY_WORK_UNITS naming a missing file falls back to Registry/work-units.yml" -- \
  env IAENG_REGISTRY_WORK_UNITS=/nonexistent/devops320.yml bash Adapters/scripts/check-work-units.sh "$BASE" HEAD
expect_output "Registry: Registry/work-units.yml"
expect_output "claims 'WU-QA-1', which is not in Registry/work-units.yml"
rm -rf Registry

# The framework's own behaviour is unchanged: run from the framework root it
# reads its own registry.
FW_ROOT_320="$(cd "$SCRIPTS/../.." && pwd)"
TOTAL=$((TOTAL + 1))
FW_OUT_320="$(cd "$FW_ROOT_320" && bash "$CHECK_WU" HEAD HEAD 2>&1)"
if grep -qxF "Registry: Registry/work-units.yml" <<< "$FW_OUT_320"; then
  [ -n "$VERBOSE" ] && printf '   ok   the framework run from its own root reads its own registry\n'
else
  printf '   FAIL the framework run from its own root did not read Registry/work-units.yml\n'
  FAILED=$((FAILED + 1))
fi

section "setup-project-bootstrap.sh / install.sh — registry, LF rules, summary (WU-IAENG-320)"

new_repo boot-320
block_begin 12 "bootstrap registry/LF/summary"
if ln -s "$FRAMEWORK_ROOT" ia-engineering 2>/dev/null; then
  BOOT_OUT="$(bash ./ia-engineering/Adapters/scripts/setup-project-bootstrap.sh generic 2>&1)"

  TOTAL=$((TOTAL + 1))
  if [ -f Registry/work-units.yml ] && grep -qxF 'work_units:' Registry/work-units.yml \
     && ! grep -qE '^  - id: ' Registry/work-units.yml; then
    [ -n "$VERBOSE" ] && printf '   ok   the bootstrap wrote an empty starter Registry/work-units.yml\n'
  else
    printf '   FAIL the bootstrap did not write an empty starter Registry/work-units.yml\n'
    FAILED=$((FAILED + 1))
  fi

  for rule in '/.claude/settings.json' '/.claude/skills/**' '/.ia-engineering/stack' '/.ia-engineering/risk-map.yml' \
              '/Registry/work-units.yml' '/Dockerfile' '/.gitmodules'; do
    TOTAL=$((TOTAL + 1))
    if grep -qxF -- "$rule text eol=lf" .gitattributes 2>/dev/null; then
      [ -n "$VERBOSE" ] && printf '   ok   .gitattributes carries an LF rule for %s\n' "$rule"
    else
      printf '   FAIL .gitattributes has no LF rule for %s\n' "$rule"
      FAILED=$((FAILED + 1))
    fi
  done

  TOTAL=$((TOTAL + 1))
  if grep -qE '^\* |text=auto' .gitattributes 2>/dev/null; then
    printf '   FAIL .gitattributes carries a project-wide rule; the rules must be exact paths\n'
    FAILED=$((FAILED + 1))
  else
    [ -n "$VERBOSE" ] && printf '   ok   .gitattributes has no project-wide eol rule\n'
  fi

  TOTAL=$((TOTAL + 1))
  if printf '%s' "$BOOT_OUT" | grep -qF "setup-project-bootstrap.sh <stack>"; then
    printf '   FAIL install.sh told the reader to run the bootstrap script while it was running\n'
    FAILED=$((FAILED + 1))
  else
    [ -n "$VERBOSE" ] && printf '   ok   the summary does not point back at the running bootstrap\n'
  fi

  # Run on its own, install.sh still names the bootstrap as the next step.
  new_repo inst-320
  ln -s "$FRAMEWORK_ROOT" ia-engineering 2>/dev/null
  expect 0 "install.sh run on its own succeeds" -- bash ./ia-engineering/Adapters/scripts/install.sh
  expect_output "setup-project-bootstrap.sh <stack>"
else
  skip "$BLOCK_N" "bootstrap registry/LF/summary: ln -s failed on this platform (no admin rights / Developer Mode off) -- not a fix defect."
fi
block_end

section "install-hooks.sh — framework-inside-project by identity, not spelling (WU-IAENG-320, DEF-14)"

new_repo hooks-320
block_begin 6 "install-hooks.sh inside-project detection"
if ln -s "$FRAMEWORK_ROOT" ia-engineering 2>/dev/null; then
  HOOKS_320="$PWD/ia-engineering/Adapters/ai-runtimes/claude-code/install-hooks.sh"
  expect 0 "install-hooks.sh finds the framework inside the project" -- bash "$HOOKS_320" --print
  expect_output 'ia-engineering/Adapters'

  # The project reached through a symlink: its logical path is spelled
  # differently from the one the framework was located by. Where `ln -s`
  # copies instead of linking (MSYS without winsymlinks), the case has no
  # premise and is recorded as skipped, never left out of the count.
  PROJ_REAL="$PWD"
  PROJ_LINK="$WORK/hooks-320-link"
  rm -rf "$PROJ_LINK"
  if ln -s "$PROJ_REAL" "$PROJ_LINK" 2>/dev/null && [ -L "$PROJ_LINK" ]; then
    cd "$PROJ_LINK" || exit 1
    expect 0 "install-hooks.sh accepts the project reached through a symlinked path" -- bash "$HOOKS_320" --print
    cd "$PROJ_REAL" || exit 1
  else
    skip 1 "install-hooks.sh symlinked project path: ln -s did not create a symbolic link on this platform -- not a fix defect."
  fi

  # A differently-cased spelling of the same directory (Windows, macOS): only
  # meaningful where the filesystem folds case. The spelling exists only there
  # (this run never creates it), so its existence is the premise; where it is
  # absent, as on Linux CI, the case is not applicable and is counted as such.
  # The premise is the same directory under another spelling, so -ef is
  # required too: an upper-cased path that exists but is another directory is
  # a broken fixture, a FAIL, never "not applicable".
  ALT_CASE="$(dirname "$PROJ_REAL")/$(basename "$PROJ_REAL" | tr '[:lower:]' '[:upper:]')"
  if [ -d "$ALT_CASE" ] && [ "$ALT_CASE" -ef "$PROJ_REAL" ]; then
    cd "$ALT_CASE" || exit 1
    expect 0 "install-hooks.sh accepts a differently-cased spelling of the project path" -- bash "$HOOKS_320" --print
    cd "$PROJ_REAL" || exit 1
  elif [ -d "$ALT_CASE" ]; then
    TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
    printf '   FAIL install-hooks.sh case-folded project path: %s exists but is not the same directory as %s\n' "$ALT_CASE" "$PROJ_REAL"
  else
    not_applicable 1 case-folded-path "install-hooks.sh case-folded project path: this filesystem does not fold case."
  fi

  # Not inside the project is still refused.
  new_repo hooks-320-outside
  expect 1 "install-hooks.sh still refuses a framework that is not inside the project" -- bash "$HOOKS_320" --print
  expect_output "is not inside the project"
else
  skip "$BLOCK_N" "install-hooks.sh inside-project detection: ln -s failed on this platform (no admin rights / Developer Mode off) -- not a fix defect."
fi
block_end

# ------------------- validate-framework.sh short-circuit safety (WU-IAENG-319) --
#
# Section 9 of the validator answered "does this path exist" with
# `printf '%s\n' "$TRACKED_PATHS" | grep -qxF -- "$p"` under pipefail. grep -q
# leaves at its first match; the bash-builtin printf writes through a ~4 KB
# buffer, so a list past that takes SIGPIPE on its second write and the pipeline
# reports failure for a path that IS tracked. It flaked twice on CI
# (PR #174, PR #182: "documents reference paths that do not exist"). A list this
# size makes it deterministic, which a 6.7 KB list on a fast runner is not.

section "validate-framework.sh — resolves() does not read SIGPIPE as a miss (WU-IAENG-319)"

VF="$SCRIPTS/validate-framework.sh"
RES_HARNESS="$WORK/resolves-harness.sh"
{
  echo 'set -uo pipefail'
  sed -n '/^has_line() {/,/^}/p' "$VF"
  sed -n '/^resolves() {/,/^}/p' "$VF"
  cat <<'HARNESS'
{
  echo "Adapters/git-hooks/pre-push"
  echo "dirfirst/leaf.md"
  i=0
  while [ "$i" -lt 6000 ]; do echo "Core/filler-$i.md"; i=$((i + 1)); done
} > "$WORK_LIST"
TRACKED_PATHS="$(cat "$WORK_LIST")"
n=0
while [ "$n" -lt 50 ]; do
  resolves "Adapters/git-hooks/pre-push" || { echo "file ref missed on iteration $n"; exit 1; }
  resolves "dirfirst/" || { echo "directory ref missed on iteration $n"; exit 1; }
  n=$((n + 1))
done
resolves "Adapters/git-hooks/absent" && { echo "an absent path resolved"; exit 1; }
exit 0
HARNESS
} > "$RES_HARNESS"
expect 0 "resolves() finds a tracked file and directory in a 100 KB list, 50 times" -- env WORK_LIST="$WORK/resolves-list.txt" bash "$RES_HARNESS"

# No `printf ... | grep -q` / `echo ... | grep -q` may come back into the
# validator: every membership test over a captured variable uses has_line or a
# here-string. Comment lines are exempt - they explain the bug.
SIGPIPE_HITS="$(grep -nE "(printf|echo) .*\| *grep -[a-zA-Z]*q" "$VF" | grep -vE '^[0-9]+:[[:space:]]*#' || true)"
if [ -z "$SIGPIPE_HITS" ]; then
  TOTAL=$((TOTAL + 1))
  [ -n "$VERBOSE" ] && printf '   ok   validate-framework.sh has no printf/echo piped into grep -q\n'
else
  TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
  printf '   FAIL validate-framework.sh pipes a variable into grep -q (SIGPIPE under pipefail):\n%s\n' "$SIGPIPE_HITS"
fi

# ------ validate-framework.sh chain diagrams vs the Registry (WU-IAENG-335) --
#
# Core/AGENT_CHAINS.md draws each chain and Registry/chains.yml records it as
# data. Nothing compared their steps. Three diagrams lost four steps that the
# Registry still held: the Review Chain its Security and Compliance Engineers,
# the Architecture Chain its Security Engineer, the Feature Chain its ADR gate.
# Every check passed until a manual check-up found them (WU-IAENG-334, PR #201).
# Section 22 of the validator now compares the two step for step.
#
# These cases run the REAL chain_diagram_drift, extracted from the validator in
# the same way as resolves() above. They run it on the real files, as LF and as
# CRLF; on the #201 drift put back into the real document; and on a fixture
# pair that carries every construct of the grammar, mutated one drift at a
# time. The fixture pair is written here rather than derived from the real
# files, so rewording a diagram breaks only the cases that read the real files.
#
# CRLF: Git for Windows' awk drops a carriage return on read, so on a Windows
# run the CRLF cases pass with or without the strip. They prove the strip on
# the Linux runner, where awk keeps the CR.

section "validate-framework.sh — chain diagrams match Registry/chains.yml step for step (WU-IAENG-335)"

CHAIN_HARNESS="$WORK/chain-diagram-harness.sh"
{
  echo 'set -uo pipefail'
  sed -n '/^chain_diagram_drift() {/,/^}/p' "$VF"
  cat <<'HARNESS'
chain_diagram_drift "$1" "$2"
HARNESS
} > "$CHAIN_HARNESS"
CHAIN_ROOT="$(cd "$SCRIPTS/../.." && pwd)"
CHAIN_FIX="$WORK/chain-diagrams"
CHAIN_TAB=$'\t'
mkdir -p "$CHAIN_FIX"

expect 0 "chain diagrams: chain_diagram_drift is extracted from the validator" -- \
  grep -q '^chain_diagram_drift() {' "$CHAIN_HARNESS"

# chain_drift_case <what> <document> <registry> <expected output...>
# The pair must FAIL, and its output must contain every expected string.
chain_drift_case() {
  local what="$1" doc="$2" reg="$3" want
  shift 3
  expect 1 "chain diagrams: $what fails" -- bash "$CHAIN_HARNESS" "$doc" "$reg"
  for want in "$@"; do
    expect_output "$want"
  done
}

# --- The real files.
expect 0 "chain diagrams: the real Core/AGENT_CHAINS.md and Registry/chains.yml agree step for step" -- \
  bash "$CHAIN_HARNESS" "$CHAIN_ROOT/Core/AGENT_CHAINS.md" "$CHAIN_ROOT/Registry/chains.yml"
for chain_name in Feature Review Architecture; do
  expect_output "ok${CHAIN_TAB}$chain_name Chain: diagram and Registry agree step for step"
done

strip_eol_cr < "$CHAIN_ROOT/Core/AGENT_CHAINS.md" > "$CHAIN_FIX/real.md"
strip_eol_cr < "$CHAIN_ROOT/Registry/chains.yml" > "$CHAIN_FIX/real.yml"
awk '{ printf "%s\r\n", $0 }' "$CHAIN_FIX/real.md" > "$CHAIN_FIX/real-crlf.md"
awk '{ printf "%s\r\n", $0 }' "$CHAIN_FIX/real.yml" > "$CHAIN_FIX/real-crlf.yml"
CHAIN_CR="$(tr -cd '\r' < "$CHAIN_FIX/real-crlf.md" | wc -c | tr -d ' ')"
CHAIN_LF="$(tr -cd '\n' < "$CHAIN_FIX/real-crlf.md" | wc -c | tr -d ' ')"
expect 0 "chain diagrams: the CRLF copy ends every line in CRLF ($CHAIN_CR CR, $CHAIN_LF LF)" -- \
  test "$CHAIN_LF" -gt 0 -a "$CHAIN_CR" = "$CHAIN_LF"
expect 0 "chain diagrams: the real files agree checked out CRLF" -- \
  bash "$CHAIN_HARNESS" "$CHAIN_FIX/real-crlf.md" "$CHAIN_FIX/real-crlf.yml"
expect 0 "chain diagrams: the real files agree checked out LF" -- \
  bash "$CHAIN_HARNESS" "$CHAIN_FIX/real.md" "$CHAIN_FIX/real.yml"

# The #201 drift, put back: the Review Chain diagram without its Security
# Engineer and Compliance Engineer steps, against the Registry that kept them.
awk '/^# / { review = ($0 == "# Review Chain") }
     review && /^(Security|Compliance) Engineer  \(/ { next }
     { print }' "$CHAIN_FIX/real.md" > "$CHAIN_FIX/real-201.md"
expect 1 "chain diagrams: the #201 fixture really removed lines from the real document" -- \
  cmp -s "$CHAIN_FIX/real.md" "$CHAIN_FIX/real-201.md"
chain_drift_case "the #201 drift (Review Chain diagram without its Security and Compliance Engineers)" \
  "$CHAIN_FIX/real-201.md" "$CHAIN_FIX/real.yml" \
  "Review Chain, step 2: $CHAIN_FIX/real-201.md:" \
  "records \"employee: Security Engineer (conditional)\""

# --- A fixture pair carrying every construct the grammar reads: outputs with
# arrows inside, a conditional gate, the multi-pole clause alone and beside a
# condition, Engineer(s) with its parallel marker, the review loop, a branch
# box, "(P1/P2 ...)" as a condition, "when: Always", a folded "when: >-", and
# block-scalar text that looks like keys and steps, one at the very indentation
# of a step.
cat > "$CHAIN_FIX/base.md" <<'EOF'
# Agent Chains

Every construct the diagrams of Core/AGENT_CHAINS.md use, in two chains.

# Chain Selection

| Request type | Chain |
|---|---|
| A test request | Alpha Chain |

---

# Alpha Chain

```
Business Analyst
      ↓
  [Specification — acceptance criteria]
      ↓
Main Agent → Director  (if an ADR is required)
      ↓
  [ADR decision → implementation blocked until Accepted]
      ↓
Main Agent  (Engineering Manager if multi-pole work)
      ↓
Engineer(s)        ← parallel if Work Units are independent
      ↓
Code Reviewer
      ↓
  ┌── Approved ──────────────────────────────┐
  │                                          │
  └── Changes requested → Engineer → resubmit ──┘
      ↓
Main Agent  (if Accepted; Engineering Manager if multi-pole work)
      ↓
Main Agent → Director
      ↓
  [Approval → Release Chain]
```

# Beta Chain

```
SRE Engineer
      ↓
Engineering Manager
      ↓
Main Agent → Director  (P1/P2 mandatory notification)
      ↓
  ┌── Security incident? → Security Engineer ──┐
  └────────────────────────────────────────────┘
      ↓
QA Engineer  (if the change is high-risk)
      ↓
Main Agent → Director
```

# Chain Conventions

- Prose under a heading that is not a chain.
EOF
cat > "$CHAIN_FIX/base.yml" <<'EOF'
chains:

  - name: Alpha Chain
    document: Core/AGENT_CHAINS.md
    steps:
      - employee: Business Analyst
        produces: Specification
      - gate: Director
        when: An ADR is required
        blocks: Implementation
      - employee: Main Agent
        note: >-
          Folded text sits deeper than a key and is never read as one:
          when: this line is prose
          - employee: Not A Step
      - employee: Engineer
        parallel: true
      - employee: Code Reviewer
        loops_to: Engineer
      - employee: Main Agent
        when: The ADR is Accepted
      - gate: Director
        when: Always

  - name: Beta Chain
    document: Core/AGENT_CHAINS.md
    trigger: >-
      - employee: Folded trigger text at the step indentation, not a step
    steps:
      - employee: SRE Engineer
      - employee: Engineering Manager
      - gate: Director
        when: Severity is P1 or P2
      - employee: Security Engineer
        when: The incident has a security dimension
      - employee: QA Engineer
        when: >-
          The change is high-risk
      - gate: Director
        when: Always
EOF
expect 0 "chain diagrams: the fixture pair carrying every construct agrees" -- \
  bash "$CHAIN_HARNESS" "$CHAIN_FIX/base.md" "$CHAIN_FIX/base.yml"
expect_output "total${CHAIN_TAB}2${CHAIN_TAB}13"

# --- One drift at a time: a diagram step removed, a Registry step added, two
# steps swapped, a gate recorded as an employee; then one case for each of the
# three attributes compared besides kind and name.
awk '$0 != "QA Engineer  (if the change is high-risk)"' \
  "$CHAIN_FIX/base.md" > "$CHAIN_FIX/step-removed.md"
chain_drift_case "a diagram step removed" "$CHAIN_FIX/step-removed.md" "$CHAIN_FIX/base.yml" \
  "Beta Chain, step 5: $CHAIN_FIX/step-removed.md:" \
  "draws \"gate: Director\", $CHAIN_FIX/base.yml:" \
  "records \"employee: QA Engineer (conditional)\"" \
  "Diagram, 5 steps:" "Registry, 6 steps:"

awk '$0 == "  - name: Beta Chain" { print "      - employee: Release Manager"; print "" } { print }' \
  "$CHAIN_FIX/base.yml" > "$CHAIN_FIX/step-added.yml"
chain_drift_case "a Registry step added" "$CHAIN_FIX/base.md" "$CHAIN_FIX/step-added.yml" \
  "Alpha Chain, step 8: $CHAIN_FIX/base.md draws nothing (the diagram ends at step 7), $CHAIN_FIX/step-added.yml:" \
  "records \"employee: Release Manager\""

awk '$0 == "SRE Engineer" { print "Engineering Manager"; next }
     $0 == "Engineering Manager" { print "SRE Engineer"; next }
     { print }' "$CHAIN_FIX/base.md" > "$CHAIN_FIX/steps-swapped.md"
chain_drift_case "two diagram steps swapped" "$CHAIN_FIX/steps-swapped.md" "$CHAIN_FIX/base.yml" \
  "Beta Chain, step 1: $CHAIN_FIX/steps-swapped.md:" \
  "draws \"employee: Engineering Manager\", $CHAIN_FIX/base.yml:" \
  "records \"employee: SRE Engineer\""

# Section 13 accepts Director as an employee: (a framework role), so only this
# comparison sees a gate recorded as an employee. The one case that pins the
# whole message: chain, position, file:line and the step on each side.
awk '!done && $0 == "      - gate: Director" { print "      - employee: Director"; done = 1; next } { print }' \
  "$CHAIN_FIX/base.yml" > "$CHAIN_FIX/gate-as-employee.yml"
CHAIN_GATE_DOC="$(grep -n '^Main Agent → Director  (if an ADR is required)$' "$CHAIN_FIX/base.md" | cut -d: -f1)"
CHAIN_GATE_REG="$(grep -n '^      - employee: Director$' "$CHAIN_FIX/gate-as-employee.yml" | cut -d: -f1)"
chain_drift_case "a gate recorded as an employee" "$CHAIN_FIX/base.md" "$CHAIN_FIX/gate-as-employee.yml" \
  "Alpha Chain, step 2: $CHAIN_FIX/base.md:$CHAIN_GATE_DOC draws \"gate: Director (conditional)\", $CHAIN_FIX/gate-as-employee.yml:$CHAIN_GATE_REG records \"employee: Director (conditional)\""

awk '$0 == "QA Engineer  (if the change is high-risk)" { print "QA Engineer"; next } { print }' \
  "$CHAIN_FIX/base.md" > "$CHAIN_FIX/condition-dropped.md"
chain_drift_case "a condition dropped from the diagram" "$CHAIN_FIX/condition-dropped.md" "$CHAIN_FIX/base.yml" \
  "Beta Chain, step 5: $CHAIN_FIX/condition-dropped.md:" \
  "draws \"employee: QA Engineer\", $CHAIN_FIX/base.yml:" \
  "records \"employee: QA Engineer (conditional)\""

awk '$0 != "        parallel: true"' "$CHAIN_FIX/base.yml" > "$CHAIN_FIX/parallel-dropped.yml"
chain_drift_case "the parallel marker dropped from the Registry" "$CHAIN_FIX/base.md" "$CHAIN_FIX/parallel-dropped.yml" \
  "Alpha Chain, step 4:" \
  "draws \"employee: Engineer (parallel)\"" \
  "records \"employee: Engineer\""

awk '!/Changes requested/' "$CHAIN_FIX/base.md" > "$CHAIN_FIX/loop-dropped.md"
chain_drift_case "the review loop dropped from the diagram" "$CHAIN_FIX/loop-dropped.md" "$CHAIN_FIX/base.yml" \
  "Alpha Chain, step 5:" \
  "draws \"employee: Code Reviewer\"" \
  "records \"employee: Code Reviewer (loops to Engineer)\""

# --- What the first version let pass with exit 0 (review of PR #229). Each
# case is one of the reviewer's falsifiers, rebuilt on the fixture pair.
#
# F1, F2, F3: a box line with no "→" was skipped whatever it said. Only box
# rules and the label "Approved" are now accepted; anything else is refused.
# chain_insert_box <target> <box line> — base.md with that box line, a closing
# rule and a connector inserted before the Beta Chain's QA Engineer step.
chain_insert_box() {
  printf '%s\n' "$2" "  └─────────────────────────┘" "      ↓" > "$CHAIN_FIX/insert.txt"
  awk 'NR == FNR { add = add $0 "\n"; next }
       $0 == "QA Engineer  (if the change is high-risk)" { printf "%s", add }
       { print }' "$CHAIN_FIX/insert.txt" "$CHAIN_FIX/base.md" > "$1"
}
chain_insert_box "$CHAIN_FIX/box-step.md" "  ┌── Compliance Engineer ──┐"
chain_drift_case "a step drawn as a box, with no arrow (F1)" "$CHAIN_FIX/box-step.md" "$CHAIN_FIX/base.yml" \
  "Beta Chain: unrecognised box line \"┌── Compliance Engineer ──┐\""
chain_insert_box "$CHAIN_FIX/box-step-condition.md" "  ┌── Compliance Engineer  (if personal data is exposed) ──┐"
chain_drift_case "a step drawn as a box with its condition, with no arrow (F1)" "$CHAIN_FIX/box-step-condition.md" "$CHAIN_FIX/base.yml" \
  "Beta Chain: unrecognised box line \"┌── Compliance Engineer  (if personal data is exposed) ──┐\""
awk '/^  │ +│$/ { print "  │   Compliance Engineer   │"; next } { print }' \
  "$CHAIN_FIX/base.md" > "$CHAIN_FIX/box-interior.md"
chain_drift_case "a step written inside the review box (F2)" "$CHAIN_FIX/box-interior.md" "$CHAIN_FIX/base.yml" \
  "Alpha Chain: unrecognised box line \"│   Compliance Engineer   │\""
chain_insert_box "$CHAIN_FIX/box-ascii-arrow.md" "  ┌── Data breach? -> Compliance Engineer ──┐"
chain_drift_case "a branch box typed with -> (F3)" "$CHAIN_FIX/box-ascii-arrow.md" "$CHAIN_FIX/base.yml" \
  "Beta Chain: unrecognised box line \"┌── Data breach? -> Compliance Engineer ──┐\""
chain_insert_box "$CHAIN_FIX/box-long-arrow.md" "  ┌── Data breach? ⟶ Compliance Engineer ──┐"
chain_drift_case "a branch box typed with ⟶ (F3)" "$CHAIN_FIX/box-long-arrow.md" "$CHAIN_FIX/base.yml" \
  "Beta Chain: unrecognised box line \"┌── Data breach? ⟶ Compliance Engineer ──┐\""

# F4, F4d: the multi-pole exception matched any clause ending in "if multi-pole
# work". It is now that one clause, by name; anything else is a condition.
awk '$0 == "Engineering Manager" { print "Engineering Manager  (Only if multi-pole work)"; next } { print }' \
  "$CHAIN_FIX/base.md" > "$CHAIN_FIX/only-if-multi-pole.md"
chain_drift_case "(Only if multi-pole work) read as no condition (F4)" "$CHAIN_FIX/only-if-multi-pole.md" "$CHAIN_FIX/base.yml" \
  "Beta Chain, step 2: $CHAIN_FIX/only-if-multi-pole.md:" \
  "draws \"employee: Engineering Manager (conditional)\"" \
  "records \"employee: Engineering Manager\""
awk '$0 == "Engineering Manager" { print "Engineering Manager  (Skipped if multi-pole work)"; next } { print }' \
  "$CHAIN_FIX/base.md" > "$CHAIN_FIX/skipped-if-multi-pole.md"
chain_drift_case "(Skipped if multi-pole work) read as no condition (F4)" "$CHAIN_FIX/skipped-if-multi-pole.md" "$CHAIN_FIX/base.yml" \
  "Beta Chain, step 2:" \
  "draws \"employee: Engineering Manager (conditional)\""
awk '$0 != "        when: The ADR is Accepted"' "$CHAIN_FIX/base.yml" > "$CHAIN_FIX/accepted-dropped.yml"
awk '$0 == "Main Agent  (if Accepted; Engineering Manager if multi-pole work)" {
       print "Main Agent  (If Accepted And Engineering Manager if multi-pole work)"; next }
     { print }' "$CHAIN_FIX/base.md" > "$CHAIN_FIX/fused-clause.md"
chain_drift_case "a condition fused with the multi-pole clause, its when: gone (F4d)" "$CHAIN_FIX/fused-clause.md" "$CHAIN_FIX/accepted-dropped.yml" \
  "Alpha Chain, step 6: $CHAIN_FIX/fused-clause.md:" \
  "draws \"employee: Main Agent (conditional)\"" \
  "records \"employee: Main Agent\""
chain_drift_case "the when: beside the multi-pole clause dropped from the Registry" "$CHAIN_FIX/base.md" "$CHAIN_FIX/accepted-dropped.yml" \
  "Alpha Chain, step 6:" \
  "draws \"employee: Main Agent (conditional)\""

# Finding 3: a Registry step at the wrong indentation was ignored, not refused.
awk '{ print } $0 == "        produces: Specification" { print "    - employee: Technical Writer" }' \
  "$CHAIN_FIX/base.yml" > "$CHAIN_FIX/step-at-four.yml"
chain_drift_case "a Registry step indented four spaces" "$CHAIN_FIX/base.md" "$CHAIN_FIX/step-at-four.yml" \
  "a step at the wrong indentation (the parsing contract puts it at six spaces) \"- employee: Technical Writer\""
awk '{ print } $0 == "        produces: Specification" { print "        - employee: Technical Writer" }' \
  "$CHAIN_FIX/base.yml" > "$CHAIN_FIX/step-at-eight.yml"
chain_drift_case "a Registry step indented eight spaces" "$CHAIN_FIX/base.md" "$CHAIN_FIX/step-at-eight.yml" \
  "a step at the wrong indentation (the parsing contract puts it at six spaces) \"- employee: Technical Writer\""

# The same class as F1: an output line that opens "[" and never closes it.
awk '$0 == "  [Approval → Release Chain]" { print "  [Approval → Release Chain"; next } { print }' \
  "$CHAIN_FIX/base.md" > "$CHAIN_FIX/unclosed-output.md"
chain_drift_case "an output line that never closes its bracket" "$CHAIN_FIX/unclosed-output.md" "$CHAIN_FIX/base.yml" \
  "Alpha Chain: unrecognised output line \"[Approval → Release Chain\""

# Issue #233 (WU-IAENG-350): a line that opened "[" and closed "]" was skipped
# as one output, so a step drawn between two outputs on one line went
# unchecked. An output line now holds exactly one bracket pair. First the
# falsifier as the issue states it, on the real document with the Registry
# unchanged; then the same line in the fixture, and a nested pair.
awk '/^# / { incident = ($0 == "# Incident Chain") }
     incident && $0 == "Engineer(s)" { print "  [Containment] Compliance Engineer [Assessment]"; print "      ↓" }
     { print }' "$CHAIN_FIX/real.md" > "$CHAIN_FIX/real-233.md"
expect 1 "chain diagrams: the #233 fixture really added a line to the real document" -- \
  cmp -s "$CHAIN_FIX/real.md" "$CHAIN_FIX/real-233.md"
chain_drift_case "a step hidden between two outputs on one line, in the real Incident Chain (#233)" \
  "$CHAIN_FIX/real-233.md" "$CHAIN_FIX/real.yml" \
  "$CHAIN_FIX/real-233.md:" \
  "Incident Chain: unrecognised output line \"[Containment] Compliance Engineer [Assessment]\""
awk '{ print } $0 == "Code Reviewer" { print "      ↓"; print "  [Review] Security Engineer [Assessment]" }' \
  "$CHAIN_FIX/base.md" > "$CHAIN_FIX/two-outputs.md"
chain_drift_case "a step hidden between two outputs on one line (#233)" "$CHAIN_FIX/two-outputs.md" "$CHAIN_FIX/base.yml" \
  "Alpha Chain: unrecognised output line \"[Review] Security Engineer [Assessment]\""
awk '$0 == "  [Approval → Release Chain]" { print "  [Approval → [Release] Chain]"; next } { print }' \
  "$CHAIN_FIX/base.md" > "$CHAIN_FIX/nested-output.md"
chain_drift_case "an output line holding a nested bracket pair" "$CHAIN_FIX/nested-output.md" "$CHAIN_FIX/base.yml" \
  "Alpha Chain: unrecognised output line \"[Approval → [Release] Chain]\""

# --- Rule 1: what cannot be compared fails. It is never skipped.
awk '/^# / { beta = ($0 == "# Beta Chain") } !(beta && /^```/)' \
  "$CHAIN_FIX/base.md" > "$CHAIN_FIX/no-diagram.md"
chain_drift_case "a chain whose diagram is missing" "$CHAIN_FIX/no-diagram.md" "$CHAIN_FIX/base.yml" \
  "Beta Chain: $CHAIN_FIX/no-diagram.md draws no diagram for it"

printf '\n  - name: Gamma Chain\n    steps:\n      - employee: Technical Lead\n' \
  | cat "$CHAIN_FIX/base.yml" - > "$CHAIN_FIX/extra-chain.yml"
chain_drift_case "a Registry chain the document does not draw" "$CHAIN_FIX/base.md" "$CHAIN_FIX/extra-chain.yml" \
  "Gamma Chain: $CHAIN_FIX/extra-chain.yml records it, but $CHAIN_FIX/base.md has no \"# Gamma Chain\" section"

{
  cat "$CHAIN_FIX/base.md"
  cat <<'EOF'

# Gamma Chain

```
Technical Lead
```
EOF
} > "$CHAIN_FIX/document-only.md"
chain_drift_case "a chain the document draws and the Registry lacks" "$CHAIN_FIX/document-only.md" "$CHAIN_FIX/base.yml" \
  "Gamma Chain: $CHAIN_FIX/document-only.md draws it, but $CHAIN_FIX/base.yml has no entry for it"

printf '\n  - name: Beta Chain\n    steps:\n      - employee: SRE Engineer\n' \
  | cat "$CHAIN_FIX/base.yml" - > "$CHAIN_FIX/recorded-twice.yml"
chain_drift_case "a chain the Registry records twice" "$CHAIN_FIX/base.md" "$CHAIN_FIX/recorded-twice.yml" \
  "chain \"Beta Chain\" is recorded twice"

{
  cat "$CHAIN_FIX/base.md"
  cat <<'EOF'

# Beta Chain

```
SRE Engineer
```
EOF
} > "$CHAIN_FIX/two-sections.md"
chain_drift_case "a chain the document draws in two sections" "$CHAIN_FIX/two-sections.md" "$CHAIN_FIX/base.yml" \
  "chain \"Beta Chain\" has two sections"

awk '$0 == "SRE Engineer" { print "SRE Engineer → QA Engineer"; next } { print }' \
  "$CHAIN_FIX/base.md" > "$CHAIN_FIX/unreadable.md"
chain_drift_case "a diagram line outside the grammar" "$CHAIN_FIX/unreadable.md" "$CHAIN_FIX/base.yml" \
  "Beta Chain: unrecognised step line \"SRE Engineer → QA Engineer\""

: > "$CHAIN_FIX/empty.md"
: > "$CHAIN_FIX/empty.yml"
chain_drift_case "two empty files" "$CHAIN_FIX/empty.md" "$CHAIN_FIX/empty.yml" \
  "no chain diagram was compared" "total${CHAIN_TAB}0${CHAIN_TAB}0"
chain_drift_case "a missing file" "$CHAIN_FIX/absent.md" "$CHAIN_FIX/base.yml" \
  "cannot compare chain diagrams: $CHAIN_FIX/absent.md or $CHAIN_FIX/base.yml is missing"

# ---- validate-framework.sh workflow step titles vs headings (WU-IAENG-392) --
#
# Section 13 compared each Registry/workflows.yml step_count with its
# document's headings, and nothing else. Release Step 8's Registry line kept
# "when the release branch diverged" for seven weeks after the document made
# the back-merge always required (issue #332): the count was right. Since the
# Director's decision of 27 Oct 2026, each step: value is its heading text
# copied byte for byte, and workflow_step_title_drift compares them.
#
# These cases run the REAL workflow_step_title_drift, extracted from the
# validator as chain_diagram_drift is above, on a copy of the real Workflow
# documents and Registry, as LF and as CRLF, mutated one drift at a time. The
# oracle is the documents' headings: every expected title, line number and
# count below is read from a document with grep, never from the function.

section "validate-framework.sh — workflow step titles match their headings byte for byte (WU-IAENG-392)"

WST_HARNESS="$WORK/workflow-step-title-harness.sh"
{
  echo 'set -uo pipefail'
  sed -n '/^workflow_step_title_drift() {/,/^}/p' "$SCRIPTS/validate-framework.sh"
  cat <<'HARNESS'
workflow_step_title_drift "$1" "$2"
HARNESS
} > "$WST_HARNESS"
WST_REAL="$(cd "$SCRIPTS/../.." && pwd)"
WST_FIX="$WORK/workflow-step-titles"
WST_TAB=$'\t'
WST_DASH='—'
rm -rf "$WST_FIX"
mkdir -p "$WST_FIX/lf/Workflows" "$WST_FIX/lf/Registry" "$WST_FIX/crlf/Workflows" "$WST_FIX/crlf/Registry"

expect 0 "workflow step titles: workflow_step_title_drift is extracted from the validator" -- \
  grep -q '^workflow_step_title_drift() {' "$WST_HARNESS"

for wst_f in "$WST_REAL"/Workflows/*.md "$WST_REAL/Registry/workflows.yml"; do
  wst_rel="${wst_f#"$WST_REAL"/}"
  sed $'s/\r$//' "$wst_f" > "$WST_FIX/lf/$wst_rel"
  awk '{ printf "%s\r\n", $0 }' "$WST_FIX/lf/$wst_rel" > "$WST_FIX/crlf/$wst_rel"
done

# The oracle for the denominator: the documents' numbered headings, counted
# by grep.
WST_DOCS="$(find "$WST_FIX/lf/Workflows" -name '*.md' | wc -l | tr -d ' ')"
WST_HEADS="$(cat "$WST_FIX"/lf/Workflows/*.md | grep -cE '^## (Step|Ceremony) [0-9]+')"

# wst_run <root> — runs the harness on <root>/Registry/workflows.yml.
# wst_copy <name> — a fresh LF copy of the real files, at $WST_FIX/<name>.
# wst_case <what> <root> <expected output...> — the copy must FAIL, with
# every expected string in its output.
wst_copy() {
  rm -rf "${WST_FIX:?}/$1"
  cp -R "$WST_FIX/lf" "$WST_FIX/$1"
}
wst_case() {
  local what="$1" root="$2" want
  shift 2
  expect 1 "workflow step titles: $what fails" -- \
    bash "$WST_HARNESS" "$root/Registry/workflows.yml" "$root"
  for want in "$@"; do
    expect_output "$want"
  done
}
# wst_line <file> <heading prefix> — the line number of a heading, by grep.
wst_line() {
  grep -n -- "^$2" "$1" | head -n 1 | cut -d: -f1
}

# --- The real files, LF and CRLF.
expect 0 "workflow step titles: the real documents and Registry agree, checked out LF" -- \
  bash "$WST_HARNESS" "$WST_FIX/lf/Registry/workflows.yml" "$WST_FIX/lf"
expect_output "total${WST_TAB}${WST_DOCS}${WST_TAB}${WST_HEADS}"
for wst_f in "$WST_FIX"/lf/Workflows/*.md; do
  expect_output "every step title matches Workflows/$(basename "$wst_f")"
done
WST_CR="$(tr -cd '\r' < "$WST_FIX/crlf/Registry/workflows.yml" | wc -c | tr -d ' ')"
WST_LF="$(tr -cd '\n' < "$WST_FIX/crlf/Registry/workflows.yml" | wc -c | tr -d ' ')"
expect 0 "workflow step titles: the CRLF copy ends every line in CRLF ($WST_CR CR, $WST_LF LF)" -- \
  test "$WST_LF" -gt 0 -a "$WST_CR" = "$WST_LF"
expect 0 "workflow step titles: the real documents and Registry agree, checked out CRLF" -- \
  bash "$WST_HARNESS" "$WST_FIX/crlf/Registry/workflows.yml" "$WST_FIX/crlf"
expect_output "total${WST_TAB}${WST_DOCS}${WST_TAB}${WST_HEADS}"

# --- Issue #332 put back: a qualifier added to a Registry step. Release
# Step 8 is the first "step: Back-merge to develop" line; Hotfix Step 9 is
# the second.
wst_copy qualifier
awk '!done && $0 == "        step: Back-merge to develop" {
       print "        step: Back-merge to develop via Pull Request, when the release branch diverged"; done = 1; next }
     { print }' "$WST_FIX/lf/Registry/workflows.yml" > "$WST_FIX/qualifier/Registry/workflows.yml"
expect 1 "workflow step titles: the qualifier fixture really changed the Registry" -- \
  cmp -s "$WST_FIX/lf/Registry/workflows.yml" "$WST_FIX/qualifier/Registry/workflows.yml"
WST_L="$(wst_line "$WST_FIX/qualifier/Workflows/RELEASE.md" "## Step 8 $WST_DASH ")"
WST_R="$(grep -n '^        step: Back-merge to develop via Pull Request, when the release branch diverged$' "$WST_FIX/qualifier/Registry/workflows.yml" | cut -d: -f1)"
wst_case "a qualifier added to a Registry step (Release Step 8, issue #332)" "$WST_FIX/qualifier" \
  "Release, position 8: Workflows/RELEASE.md:$WST_L heads \"8 $WST_DASH Back-merge to develop\", $WST_FIX/qualifier/Registry/workflows.yml:$WST_R records \"8 $WST_DASH Back-merge to develop via Pull Request, when the release branch diverged\"" \
  "1 of 11 positions differ"

# Byte for byte means no normalisation (review of PR #339, QA): a title that
# differs from its heading only in case, or only in a doubled space, fails.
wst_copy case-only
awk '$0 == "        step: Branch Creation" { print "        step: Branch creation"; next } { print }' \
  "$WST_FIX/lf/Registry/workflows.yml" > "$WST_FIX/case-only/Registry/workflows.yml"
expect 1 "workflow step titles: the case-only fixture really changed the Registry" -- \
  cmp -s "$WST_FIX/lf/Registry/workflows.yml" "$WST_FIX/case-only/Registry/workflows.yml"
WST_R="$(grep -n '^        step: Branch creation$' "$WST_FIX/case-only/Registry/workflows.yml" | cut -d: -f1)"
wst_case "a title that differs from its heading in case only" "$WST_FIX/case-only" \
  "Feature Development, position 2: Workflows/FEATURE_DEVELOPMENT.md:$(wst_line "$WST_FIX/case-only/Workflows/FEATURE_DEVELOPMENT.md" "## Step 2 $WST_DASH ") heads \"2 $WST_DASH Branch Creation\", $WST_FIX/case-only/Registry/workflows.yml:$WST_R records \"2 $WST_DASH Branch creation\"" \
  "1 of 8 positions differ"

wst_copy double-space
awk '$0 == "        step: Create release branch" { print "        step: Create  release branch"; next } { print }' \
  "$WST_FIX/lf/Registry/workflows.yml" > "$WST_FIX/double-space/Registry/workflows.yml"
expect 1 "workflow step titles: the doubled-space fixture really changed the Registry" -- \
  cmp -s "$WST_FIX/lf/Registry/workflows.yml" "$WST_FIX/double-space/Registry/workflows.yml"
wst_case "a title that differs from its heading by a doubled space" "$WST_FIX/double-space" \
  "Release, position 3: Workflows/RELEASE.md:" \
  "records \"3 $WST_DASH Create  release branch\"" \
  "1 of 11 positions differ"

# --- Two Registry steps swapped, the step count unchanged: invisible to the
# step_count comparison.
wst_copy swapped
awk '$0 == "        step: Review logic and correctness" { print "        step: Review tests"; next }
     $0 == "        step: Review tests" { print "        step: Review logic and correctness"; next }
     { print }' "$WST_FIX/lf/Registry/workflows.yml" > "$WST_FIX/swapped/Registry/workflows.yml"
expect 0 "workflow step titles: the swap keeps the Registry's step count" -- \
  test "$(grep -c '^      - n: ' "$WST_FIX/swapped/Registry/workflows.yml")" = "$(grep -c '^      - n: ' "$WST_FIX/lf/Registry/workflows.yml")"
WST_L="$(wst_line "$WST_FIX/swapped/Workflows/CODE_REVIEW.md" "## Step 2 $WST_DASH ")"
wst_case "two Registry steps swapped at equal count (Code Review 2 and 3)" "$WST_FIX/swapped" \
  "Code Review, position 2: Workflows/CODE_REVIEW.md:$WST_L heads \"2 $WST_DASH Review logic and correctness\"" \
  "records \"2 $WST_DASH Review tests\"" \
  "2 of 9 positions differ"

# --- A heading reworded in the document, the Registry unchanged.
wst_copy reworded
awk '$0 == "## Step 9 — Author response (if changes requested)" {
       print "## Step 9 — Author response, then re-request review"; next }
     { print }' "$WST_FIX/lf/Workflows/CODE_REVIEW.md" > "$WST_FIX/reworded/Workflows/CODE_REVIEW.md"
expect 1 "workflow step titles: the reworded fixture really changed the document" -- \
  cmp -s "$WST_FIX/lf/Workflows/CODE_REVIEW.md" "$WST_FIX/reworded/Workflows/CODE_REVIEW.md"
WST_L="$(wst_line "$WST_FIX/reworded/Workflows/CODE_REVIEW.md" "## Step 9 $WST_DASH ")"
wst_case "a heading reworded in the document (Code Review Step 9)" "$WST_FIX/reworded" \
  "Code Review, position 9: Workflows/CODE_REVIEW.md:$WST_L heads \"9 $WST_DASH Author response, then re-request review\"" \
  "records \"9 $WST_DASH Author response (if changes requested)\""

# --- Two document headings swapped, a step renumbered in the Registry, a
# heading added to the document.
wst_copy doc-swapped
awk '$0 == "## Ceremony 1 — Sprint Planning" { print "## Ceremony 1 — Daily Standup"; next }
     $0 == "## Ceremony 2 — Daily Standup" { print "## Ceremony 2 — Sprint Planning"; next }
     { print }' "$WST_FIX/lf/Workflows/SPRINT_CEREMONY.md" > "$WST_FIX/doc-swapped/Workflows/SPRINT_CEREMONY.md"
wst_case "two document headings swapped at equal count" "$WST_FIX/doc-swapped" \
  "Sprint Ceremony, position 1: Workflows/SPRINT_CEREMONY.md:" \
  "heads \"1 $WST_DASH Daily Standup\"" "records \"1 $WST_DASH Sprint Planning\"" \
  "2 of 4 positions differ"

wst_copy renumbered
awk '/^  - name: / { sprint = ($0 == "  - name: Sprint Ceremony") }
     sprint && $0 == "      - n: 2" { print "      - n: 3"; next }
     { print }' "$WST_FIX/lf/Registry/workflows.yml" > "$WST_FIX/renumbered/Registry/workflows.yml"
wst_case "a Registry step renumbered, its title kept" "$WST_FIX/renumbered" \
  "Sprint Ceremony, position 2:" "heads \"2 $WST_DASH Daily Standup\"" "records \"3 $WST_DASH Daily Standup\""

wst_copy heading-added
printf '\n## Step 12 — Close the incident record\n' >> "$WST_FIX/heading-added/Workflows/HOTFIX.md"
wst_case "a heading added to the document" "$WST_FIX/heading-added" \
  "Hotfix, position 12: Workflows/HOTFIX.md:" \
  "heads \"12 $WST_DASH Close the incident record\"" \
  "records nothing at position 12 (it ends at 11)"

# --- Quoting: a double-quoted title loses its quotes and nothing else; every
# form whose bytes YAML would read differently is refused, not compared.
wst_copy quoted-plain
awk '!done && $0 == "        step: Merge" { print "        step: \"Merge\""; done = 1; next } { print }' \
  "$WST_FIX/lf/Registry/workflows.yml" > "$WST_FIX/quoted-plain/Registry/workflows.yml"
expect 1 "workflow step titles: the quoted-plain fixture really changed the Registry" -- \
  cmp -s "$WST_FIX/lf/Registry/workflows.yml" "$WST_FIX/quoted-plain/Registry/workflows.yml"
expect 0 "workflow step titles: a double-quoted title that needs no quotes is compared without them" -- \
  bash "$WST_HARNESS" "$WST_FIX/quoted-plain/Registry/workflows.yml" "$WST_FIX/quoted-plain"

wst_copy colon-unquoted
awk '$0 == "        step: \"Phase A: Project questions\"" { print "        step: Phase A: Project questions"; next } { print }' \
  "$WST_FIX/lf/Registry/workflows.yml" > "$WST_FIX/colon-unquoted/Registry/workflows.yml"
wst_case "a title containing \": \" left unquoted" "$WST_FIX/colon-unquoted" \
  "a plain step: value YAML reads differently: Phase A: Project questions (enclose it in double quotes)"

wst_copy block-scalar
awk '!done && $0 == "        step: Merge" { print "        step: >-"; print "          Merge"; done = 1; next } { print }' \
  "$WST_FIX/lf/Registry/workflows.yml" > "$WST_FIX/block-scalar/Registry/workflows.yml"
wst_case "a title written as a block scalar" "$WST_FIX/block-scalar" \
  "a block scalar \">-\"" "Feature Development, step 8:" "records no step: value"

wst_copy single-quoted
awk '!done && $0 == "        step: Commit" { print "        step: '\''Commit'\''"; done = 1; next } { print }' \
  "$WST_FIX/lf/Registry/workflows.yml" > "$WST_FIX/single-quoted/Registry/workflows.yml"
wst_case "a single-quoted title" "$WST_FIX/single-quoted" \
  "a plain step: value starting with a YAML indicator: 'Commit'"

wst_copy escaped
awk '$0 == "        step: Pull Request" { print "        step: \"Pull\\u0020Request\""; next } { print }' \
  "$WST_FIX/lf/Registry/workflows.yml" > "$WST_FIX/escaped/Registry/workflows.yml"
wst_case "a double-quoted title holding an escape" "$WST_FIX/escaped" \
  "a double-quoted step: value this check does not decode: \"Pull\\u0020Request\""

wst_copy trailing-space
awk '$0 == "        step: Diagnose" { print "        step: Diagnose "; next } { print }' \
  "$WST_FIX/lf/Registry/workflows.yml" > "$WST_FIX/trailing-space/Registry/workflows.yml"
wst_case "a plain title ending in a space YAML drops" "$WST_FIX/trailing-space" \
  "a plain step: value YAML reads differently: Diagnose  (enclose it in double quotes)"

# --- The Registry's shape: what cannot be read is refused.
wst_copy no-title
awk '$0 != "        step: Diagnose"' "$WST_FIX/lf/Registry/workflows.yml" > "$WST_FIX/no-title/Registry/workflows.yml"
wst_case "a Registry step with no step: line" "$WST_FIX/no-title" \
  "Incident Response, step 4:" "records no step: value"

wst_copy two-titles
awk '{ print } $0 == "        step: Diagnose" { print "        step: Contain" }' \
  "$WST_FIX/lf/Registry/workflows.yml" > "$WST_FIX/two-titles/Registry/workflows.yml"
wst_case "a Registry step with two step: lines" "$WST_FIX/two-titles" \
  "a second step: line for step 4"

wst_copy foreign-item
awk '{ print } $0 == "        step: Diagnose" { print "      - actor: SRE Engineer" }' \
  "$WST_FIX/lf/Registry/workflows.yml" > "$WST_FIX/foreign-item/Registry/workflows.yml"
wst_case "a steps item that does not open with - n:" "$WST_FIX/foreign-item" \
  "a step that does not open with \"- n:\": \"      - actor: SRE Engineer\""

# Review of PR #339: YAML folds an indented continuation line into the value
# above it, so a qualifier on a second line under step: was part of the title
# for YAML and skipped by the check, which passed with "total 10 80". Every
# line inside steps that is neither blank nor a one-line eight-space key is
# now refused.
wst_copy continuation
awk '{ print } !done && $0 == "        step: Back-merge to develop" {
       print "          via Pull Request, when the release branch diverged"; done = 1 }' \
  "$WST_FIX/lf/Registry/workflows.yml" > "$WST_FIX/continuation/Registry/workflows.yml"
expect 1 "workflow step titles: the continuation fixture really changed the Registry" -- \
  cmp -s "$WST_FIX/lf/Registry/workflows.yml" "$WST_FIX/continuation/Registry/workflows.yml"
wst_case "a qualifier on a continuation line under step: (review of PR #339)" "$WST_FIX/continuation" \
  "Registry/workflows.yml:$(grep -n '^          via Pull Request, when the release branch diverged$' "$WST_FIX/continuation/Registry/workflows.yml" | cut -d: -f1): a line outside the steps grammar" \
  "\"          via Pull Request, when the release branch diverged\""

wst_copy actor-continuation
awk '{ print } !done && $0 == "        actor: QA Engineer" {
       print "          only when the change alters executable behaviour"; done = 1 }' \
  "$WST_FIX/lf/Registry/workflows.yml" > "$WST_FIX/actor-continuation/Registry/workflows.yml"
wst_case "a continuation line under another key of a step" "$WST_FIX/actor-continuation" \
  "a line outside the steps grammar" "\"          only when the change alters executable behaviour\""

wst_copy seven-spaces
awk '{ print } $0 == "        step: Diagnose" { print "       gate: true" }' \
  "$WST_FIX/lf/Registry/workflows.yml" > "$WST_FIX/seven-spaces/Registry/workflows.yml"
wst_case "a step key at seven spaces" "$WST_FIX/seven-spaces" \
  "a line outside the steps grammar" "\"       gate: true\""

wst_copy untitled-heading
awk '$0 == "## Step 4 — Diagnose" { print "## Step 4 Diagnose"; next } { print }' \
  "$WST_FIX/lf/Workflows/INCIDENT_RESPONSE.md" > "$WST_FIX/untitled-heading/Workflows/INCIDENT_RESPONSE.md"
wst_case "a document heading counted as a step with no title" "$WST_FIX/untitled-heading" \
  "Workflows/INCIDENT_RESPONSE.md:$(wst_line "$WST_FIX/untitled-heading/Workflows/INCIDENT_RESPONSE.md" "## Step 4 Diagnose"): a step heading with no"

# --- Rule 1: an empty or unreadable input fails; it is never a pass.
wst_copy doc-missing
rm -f "$WST_FIX/doc-missing/Workflows/ONBOARDING.md"
wst_case "a document that cannot be read" "$WST_FIX/doc-missing" \
  "Onboarding: Workflows/ONBOARDING.md cannot be read"

wst_copy no-headings
grep -vE '^## (Step|Ceremony) [0-9]+' "$WST_FIX/lf/Workflows/SPRINT_CEREMONY.md" > "$WST_FIX/no-headings/Workflows/SPRINT_CEREMONY.md"
wst_case "a document with no step heading" "$WST_FIX/no-headings" \
  "Sprint Ceremony: Workflows/SPRINT_CEREMONY.md has no \"## Step N\" or \"## Ceremony N\" heading"

wst_copy empty-registry
: > "$WST_FIX/empty-registry/Registry/workflows.yml"
wst_case "an empty Registry" "$WST_FIX/empty-registry" \
  "no workflow step title was compared" "total${WST_TAB}0${WST_TAB}0"

wst_case "a missing Registry" "$WST_FIX/absent" \
  "cannot compare workflow step titles: $WST_FIX/absent/Registry/workflows.yml is missing" "total${WST_TAB}0${WST_TAB}0"

# ------------------------------------------------- git-hooks/pre-push -------
#
# Pen-test finding PT2-08 (1 Oct 2026): pre-push refused every push to main
# and develop but knew nothing of release/*, so a client-side deletion of a
# release branch — which CLAUDE.md and Workflows/RELEASE.md Step 10 say never
# happens — or a force-push to one went through. The hook also had no case
# anywhere. The policy below is Workflows/RELEASE.md's: Step 3 creates and
# pushes the release branch (allowed); Step 4 lands every fix through a Pull
# Request targeting it (so any direct update, fast-forward or force, is
# refused); Step 10 never deletes it (refused). DEF-2 (QA adoption test,
# 2 Oct 2026) extended the creation rule to main and develop: a new project's
# documented first push of them (Workflows/PROJECT_BOOTSTRAP.md) was refused,
# and the only way through was a hook bypass. Every update and deletion of
# them stays refused.
#
# Most cases feed the REAL hook git's REAL stdin protocol —
#   <local ref> <local sha> <remote ref> <remote sha>
# one line per ref, all-zero sha for a deletion (local) or a creation
# (remote) — with object names taken from a real throwaway repository. The
# last blocks install the hook and push for real, into throwaway bare
# repositories under $WORK only.

section "git-hooks/pre-push — protected and release branches (WU-IAENG-315)"

PREPUSH="$SCRIPTS/../git-hooks/pre-push"

new_repo pre-push
PP_OLD="$(git rev-parse HEAD)"
echo two > two.txt && git add two.txt && git commit -q -m "two"
PP_NEW="$(git rev-parse HEAD)"
# PP_SIDE is not a descendant of PP_NEW: replacing PP_NEW with it on the
# remote is a force-push.
git checkout -q -b side "$PP_OLD"
echo side > side.txt && git add side.txt && git commit -q -m "side"
PP_SIDE="$(git rev-parse HEAD)"
git checkout -q main
PP_ZERO="0000000000000000000000000000000000000000"
PP_ZERO256="0000000000000000000000000000000000000000000000000000000000000000"

# "${PP[@]}" <stdin line...> — runs the hook with one stdin line per argument,
# and the two positional arguments git passes (remote name, remote URL). A
# feeder script rather than a shell function: a function reached only through
# `expect "$@"` is reported unreachable by shellcheck (SC2317).
cat > "$WORK/pre-push-feed.sh" <<'FEED'
hook="$1"; shift
printf '%s\n' "$@" | bash "$hook" origin https://example.invalid/repo.git
FEED
PP=(bash "$WORK/pre-push-feed.sh" "$PREPUSH")

for pp_branch in main develop; do
  expect 1 "push to $pp_branch (fast-forward) is refused" -- \
    "${PP[@]}" "refs/heads/work $PP_NEW refs/heads/$pp_branch $PP_OLD"
  expect_output "direct push to '$pp_branch' is not allowed"
  expect 1 "force-push to $pp_branch is refused" -- \
    "${PP[@]}" "refs/heads/side $PP_SIDE refs/heads/$pp_branch $PP_NEW"
  expect 1 "deletion of $pp_branch is refused" -- \
    "${PP[@]}" "(delete) $PP_ZERO refs/heads/$pp_branch $PP_NEW"
  # DEF-2: a new project's first push of main and develop
  # (Workflows/PROJECT_BOOTSTRAP.md) creates them, and that must not need a
  # hook bypass. Creation overwrites nothing; branch protection takes over
  # once the branch exists.
  expect 0 "creation of an absent $pp_branch is allowed (bootstrap)" -- \
    "${PP[@]}" "refs/heads/$pp_branch $PP_NEW refs/heads/$pp_branch $PP_ZERO"
done

expect 1 "a multi-ref push with develop after an allowed feature ref is refused" -- \
  "${PP[@]}" "refs/heads/feature/x $PP_NEW refs/heads/feature/x $PP_OLD" \
     "refs/heads/develop $PP_NEW refs/heads/develop $PP_OLD"
expect_output "direct push to 'develop' is not allowed"
expect 1 "a multi-ref push (feature, tag, then main) touching main is refused" -- \
  "${PP[@]}" "refs/heads/feature/x $PP_NEW refs/heads/feature/x $PP_ZERO" \
     "refs/tags/v1.0.0 $PP_NEW refs/tags/v1.0.0 $PP_ZERO" \
     "refs/heads/main $PP_NEW refs/heads/main $PP_OLD"

expect 0 "creating a feature branch is allowed" -- \
  "${PP[@]}" "refs/heads/feature/x $PP_NEW refs/heads/feature/x $PP_ZERO"
expect 0 "updating a feature branch is allowed" -- \
  "${PP[@]}" "refs/heads/feature/x $PP_NEW refs/heads/feature/x $PP_OLD"
expect 0 "deleting a feature branch is allowed" -- \
  "${PP[@]}" "(delete) $PP_ZERO refs/heads/feature/x $PP_NEW"

expect 0 "creating release/v9.9.9 is allowed (RELEASE.md Step 3)" -- \
  "${PP[@]}" "refs/heads/release/v9.9.9 $PP_NEW refs/heads/release/v9.9.9 $PP_ZERO"
expect 1 "a fast-forward to an existing release branch is refused (RELEASE.md Step 4: fixes land by PR)" -- \
  "${PP[@]}" "refs/heads/release/v9.9.9 $PP_NEW refs/heads/release/v9.9.9 $PP_OLD"
expect_output "direct push to existing release branch 'release/v9.9.9' is not allowed"
expect 1 "a force-push to a release branch is refused" -- \
  "${PP[@]}" "refs/heads/side $PP_SIDE refs/heads/release/v9.9.9 $PP_NEW"
expect_output "direct push to existing release branch 'release/v9.9.9' is not allowed"
expect 1 "deleting a release branch is refused (RELEASE.md Step 10)" -- \
  "${PP[@]}" "(delete) $PP_ZERO refs/heads/release/v9.9.9 $PP_NEW"
expect_output "deleting release branch 'release/v9.9.9' is not allowed"
expect 1 "deleting a release branch is refused in a SHA-256 repository (64-zero sha)" -- \
  "${PP[@]}" "(delete) $PP_ZERO256 refs/heads/release/v9.9.9 $PP_NEW"
expect 1 "a release-branch deletion after an allowed feature ref is refused" -- \
  "${PP[@]}" "refs/heads/feature/x $PP_NEW refs/heads/feature/x $PP_OLD" \
     "(delete) $PP_ZERO refs/heads/release/v9.9.9 $PP_NEW"

expect 0 "a branch merely starting with 'release' (release-notes) is not a release branch" -- \
  "${PP[@]}" "refs/heads/release-notes $PP_NEW refs/heads/release-notes $PP_OLD"
expect 0 "a branch containing release/ deeper in its name is not a release branch" -- \
  "${PP[@]}" "refs/heads/feature/release/x $PP_NEW refs/heads/feature/release/x $PP_OLD"

expect 0 "pushing a tag is allowed" -- \
  "${PP[@]}" "refs/tags/v1.0.0 $PP_NEW refs/tags/v1.0.0 $PP_ZERO"
expect 0 "a tag under refs/tags/release/ is not a release branch" -- \
  "${PP[@]}" "refs/tags/release/v1 $PP_NEW refs/tags/release/v1 $PP_ZERO"
expect 0 "an empty push (nothing on stdin) is allowed" -- \
  bash "$PREPUSH" origin https://example.invalid/repo.git < /dev/null

# --- The documented limit, pinned with a REAL push (SEC-IAENG-179-01). ---
# `git push --mirror` deletes a remote branch that is absent locally without
# reporting that deletion to pre-push: the hook runs, receives no line for
# it, and the branch is gone (observed on git 2.54). The hook header and
# Adapters/README.md say so; the server deletion rule and GIT_STANDARD's ban
# on --mirror cover the case. If git ever starts reporting these deletions,
# the mirror case below fails and the documentation can be tightened.
#
# The hook is installed as a wrapper that logs the stdin it receives, and an
# explicit deletion first proves the installed hook really runs here.
PPM_REMOTE="$WORK/pre-push-mirror-remote.git"
PPM_LOG="$WORK/pre-push-mirror-calls.log"
rm -rf "$PPM_REMOTE" "$PPM_LOG"
git init -q --bare "$PPM_REMOTE"
new_repo pre-push-mirror
git branch -q -m main feature/x
git branch -q release/v1
git push -q "$PPM_REMOTE" feature/x release/v1
cat > .git/hooks/pre-push <<HOOK
#!/usr/bin/env bash
input="\$(cat)"
printf '%s\n' "\$input" >> "$PPM_LOG"
echo "--- call end" >> "$PPM_LOG"
printf '%s\n' "\$input" | bash "$PREPUSH" "\$@"
HOOK
chmod +x .git/hooks/pre-push

expect 1 "control: the installed hook refuses an explicit release-branch deletion" -- \
  git push -q "$PPM_REMOTE" :refs/heads/release/v1
expect_output "deleting release branch 'release/v1' is not allowed"
git branch -q -D release/v1
expect 0 "limit: a mirror push deletes release/v1 without the hook refusing it" -- \
  git push -q --mirror "$PPM_REMOTE"
expect 1 "limit: release/v1 is gone from the remote after the mirror push" -- \
  git --git-dir="$PPM_REMOTE" rev-parse -q --verify refs/heads/release/v1
PPM_CALLS="$(grep -c -- '^--- call end' "$PPM_LOG")"
PPM_NAMED="$(grep -c 'refs/heads/release/v1' "$PPM_LOG")"
expect 0 "limit: the hook ran for both pushes (2 calls, got $PPM_CALLS)" -- \
  test "$PPM_CALLS" = 2
expect 0 "limit: only the explicit deletion named release/v1 (1 line, got $PPM_NAMED)" -- \
  test "$PPM_NAMED" = 1

# --- DEF-2, with a REAL push: the bootstrap's first push of main and develop
# into an empty remote, through the installed hook, then the refusals that
# must still hold once the branches exist.
PPB_REMOTE="$WORK/pre-push-bootstrap-remote.git"
rm -rf "$PPB_REMOTE"
git init -q --bare "$PPB_REMOTE"
new_repo pre-push-bootstrap
cat > .git/hooks/pre-push <<HOOK
#!/usr/bin/env bash
exec bash "$PREPUSH" "\$@"
HOOK
chmod +x .git/hooks/pre-push

expect 0 "bootstrap: creating main on an empty remote is allowed" -- \
  git push -q -u "$PPB_REMOTE" main
git branch develop
expect 0 "bootstrap: creating develop is allowed" -- \
  git push -q -u "$PPB_REMOTE" develop
expect 0 "bootstrap: both branches now exist on the remote" -- \
  git --git-dir="$PPB_REMOTE" rev-parse -q --verify refs/heads/develop
echo more > more.txt && git add more.txt && git commit -q -m "more"
expect 1 "bootstrap: a later update of main is refused" -- \
  git push -q "$PPB_REMOTE" main
expect_output "direct push to 'main' is not allowed"
expect 1 "bootstrap: a later update of develop is refused" -- \
  git push -q "$PPB_REMOTE" main:develop
expect 1 "bootstrap: deleting develop is refused" -- \
  git push -q "$PPB_REMOTE" :refs/heads/develop
expect 0 "bootstrap: develop survived the refused deletion" -- \
  git --git-dir="$PPB_REMOTE" rev-parse -q --verify refs/heads/develop

# --- SEC-IAENG-179-02 (issue #181): a case variant of a protected name. ---
# On a case-insensitive filesystem with packed refs, the remote holds no
# loose refs/heads/main, so `git push origin x:refs/heads/Main` is reported to
# the hook as a creation, and the loose file the remote writes is the one it
# then resolves as `main`. The hook allowed it as a creation; it now refuses
# every case variant of main, develop and release/ outright. Exact names keep
# the behaviour pinned above.
section "git-hooks/pre-push — case variants of protected names (WU-IAENG-328, SEC-IAENG-179-02)"

cd "$WORK/pre-push" || exit 1
for pp_variant in Main MAIN DEVELOP Develop Release/v1 RELEASE/v9.9.9; do
  expect 1 "creating refs/heads/$pp_variant is refused (case variant)" -- \
    "${PP[@]}" "refs/heads/x $PP_NEW refs/heads/$pp_variant $PP_ZERO"
  expect_output "differs from the protected branch name"
done
expect 1 "updating refs/heads/Main is refused (case variant)" -- \
  "${PP[@]}" "refs/heads/x $PP_NEW refs/heads/Main $PP_OLD"
expect 1 "deleting refs/heads/DEVELOP is refused (case variant)" -- \
  "${PP[@]}" "(delete) $PP_ZERO refs/heads/DEVELOP $PP_NEW"
expect 1 "a case variant after an allowed feature ref is refused" -- \
  "${PP[@]}" "refs/heads/feature/x $PP_NEW refs/heads/feature/x $PP_OLD" \
     "refs/heads/x $PP_NEW refs/heads/Main $PP_ZERO"
expect 0 "exact main is still created (bootstrap)" -- \
  "${PP[@]}" "refs/heads/main $PP_NEW refs/heads/main $PP_ZERO"
expect 0 "exact release/v1 is still created (RELEASE.md Step 3)" -- \
  "${PP[@]}" "refs/heads/release/v1 $PP_NEW refs/heads/release/v1 $PP_ZERO"
expect 0 "a name merely containing a protected word (feature/Main-menu) is allowed" -- \
  "${PP[@]}" "refs/heads/feature/Main-menu $PP_NEW refs/heads/feature/Main-menu $PP_ZERO"
expect 0 "a tag refs/tags/Main is not a branch and is allowed" -- \
  "${PP[@]}" "refs/tags/Main $PP_NEW refs/tags/Main $PP_ZERO"

# SEC-IAENG-199-01: the ref directories are on the same case-insensitive
# filesystem, so a variant in the refs/heads/ part lands on the protected
# branch just the same. The whole remote ref is folded, not the branch alone.
for pp_variant in refs/Heads/main refs/HEADS/develop refs/Heads/release/v1 REFS/heads/main; do
  expect 1 "creating $pp_variant is refused (case variant of the ref path)" -- \
    "${PP[@]}" "refs/heads/x $PP_NEW $pp_variant $PP_ZERO"
  expect_output "'$pp_variant' differs from the protected branch name"
done
# Review of PR #199, M1: refs/heads/release/V1 carries the EXACT release/
# prefix, so it classified as a release branch and took the creation
# exception; on a packed case-insensitive remote it moved the existing
# release/v1. A ref under a protected name must be all-lowercase.
# Issue #211 (WU-IAENG-339): the refusal names the lowercased branch the
# user probably meant, not only the release/* pattern.
for pp_pair in "refs/heads/release/V1 release/v1" \
               "refs/heads/release/v1.0.0-RC1 release/v1.0.0-rc1" \
               "refs/heads/release/v9.9.9-RC1 release/v9.9.9-rc1"; do
  pp_variant="${pp_pair% *}"
  pp_meant="${pp_pair#* }"
  expect 1 "creating $pp_variant is refused (upper case after the exact release/ prefix)" -- \
    "${PP[@]}" "refs/heads/x $PP_NEW $pp_variant $PP_ZERO"
  expect_output "'$pp_variant' differs from the protected branch name '$pp_meant' ('release/*') only by case. Did you mean '$pp_meant'?"
done
# Every other spelling of a release variant names its lowercased branch too:
# a variant in the ref path, and in the release/ prefix itself.
for pp_pair in "refs/Heads/release/v1 release/v1" \
               "refs/heads/Release/v1 release/v1" \
               "refs/heads/RELEASE/v9.9.9 release/v9.9.9"; do
  pp_variant="${pp_pair% *}"
  pp_meant="${pp_pair#* }"
  expect 1 "creating $pp_variant is refused and names '$pp_meant'" -- \
    "${PP[@]}" "refs/heads/x $PP_NEW $pp_variant $PP_ZERO"
  expect_output "Did you mean '$pp_meant'?"
done
# main and develop keep naming the protected branch itself.
expect 1 "creating refs/heads/DEVELOP is refused and names 'develop'" -- \
  "${PP[@]}" "refs/heads/x $PP_NEW refs/heads/DEVELOP $PP_ZERO"
expect_output "'refs/heads/DEVELOP' differs from the protected branch name 'develop' only by case."
expect 1 "updating refs/heads/release/V1 is refused" -- \
  "${PP[@]}" "refs/heads/x $PP_NEW refs/heads/release/V1 $PP_OLD"
expect 0 "an all-lowercase release/v9.9.9-rc1 is still created" -- \
  "${PP[@]}" "refs/heads/release/v9.9.9-rc1 $PP_NEW refs/heads/release/v9.9.9-rc1 $PP_ZERO"
expect 0 "an upper-case feature branch (feature/ABC-1) is unaffected" -- \
  "${PP[@]}" "refs/heads/feature/ABC-1 $PP_NEW refs/heads/feature/ABC-1 $PP_ZERO"
expect 0 "a tag spelled refs/Tags/main is not a branch ref and is allowed" -- \
  "${PP[@]}" "refs/tags/main $PP_NEW refs/Tags/main $PP_ZERO"

# SEC-IAENG-199-02: the fold must not follow the locale. Under a Turkish
# locale `tr '[:upper:]' '[:lower:]'` may fold I to dotless i, and MAIN then
# no longer reads as main. Where tr_TR.UTF-8 is not generated the C locale is
# used and the case still has to pass.
for pp_variant in MAIN DEVELOP RELEASE/v1; do
  expect 1 "under LC_ALL=tr_TR.UTF-8, refs/heads/$pp_variant is still refused" -- \
    env LC_ALL=tr_TR.UTF-8 "${PP[@]}" "refs/heads/x $PP_NEW refs/heads/$pp_variant $PP_ZERO"
  expect_output "differs from the protected branch name"
done

# The same case with a REAL push into a bare remote whose refs are packed.
# Control first: with no hook installed git itself accepts the push as a
# new branch, so the hook is the only client-side line. Then, through the
# installed hook, the push is refused and the remote's main is untouched.
PPC_CONTROL="$WORK/pre-push-case-control.git"
PPC_REMOTE="$WORK/pre-push-case-remote.git"
rm -rf "$PPC_CONTROL" "$PPC_REMOTE"
git init -q --bare "$PPC_CONTROL"
git init -q --bare "$PPC_REMOTE"
new_repo pre-push-case
git branch develop
git branch release/v1
git push -q "$PPC_CONTROL" main develop release/v1
git push -q "$PPC_REMOTE" main develop release/v1
git --git-dir="$PPC_CONTROL" pack-refs --all
git --git-dir="$PPC_REMOTE" pack-refs --all
PPC_MAIN="$(git rev-parse HEAD)"
echo case > case.txt && git add case.txt && git commit -q -m "case"
expect 0 "control: without the hook, git accepts HEAD:refs/heads/Main into a packed remote" -- \
  git push -q "$PPC_CONTROL" HEAD:refs/heads/Main
cat > .git/hooks/pre-push <<HOOK
#!/usr/bin/env bash
exec bash "$PREPUSH" "\$@"
HOOK
chmod +x .git/hooks/pre-push
expect 1 "real push: HEAD:refs/heads/Main into a packed remote is refused" -- \
  git push -q "$PPC_REMOTE" HEAD:refs/heads/Main
expect_output "'refs/heads/Main' differs from the protected branch name 'main' only by case"
# SEC-IAENG-199-01, real pushes: a variant in the ref path itself.
for ppc_ref in refs/Heads/main refs/HEADS/develop refs/Heads/release/v1 refs/heads/release/V1; do
  expect 1 "real push: HEAD:$ppc_ref into a packed remote is refused" -- \
    git push -q "$PPC_REMOTE" "HEAD:$ppc_ref"
  expect_output "'$ppc_ref' differs from the protected branch name"
done
expect_output "Did you mean 'release/v1'?"
for ppc_branch in main develop release/v1; do
  expect 0 "real push: the remote's $ppc_branch still points at its original commit" -- \
    test "$(git --git-dir="$PPC_REMOTE" rev-parse "refs/heads/$ppc_branch")" = "$PPC_MAIN"
done

# ------------------------------------------------- usage-dashboard.sh -------
# WU-IAENG-326. A fixture repository with trailers and a synthetic transcript
# directory: the page must carry the aggregates, and must NOT carry any of the
# content the sources hold — every free-text field in the fixtures contains an
# OBS326-SENTINEL marker, and no marker may reach the page.

DASH="$SCRIPTS/usage-dashboard.sh"
COLLECT="$SCRIPTS/../ai-runtimes/claude-code/usage-collect.sh"

section "usage-dashboard.sh"

new_repo usage-basic
write_employee_roster "DevOps Engineer" "Observability Engineer" "Backend Engineer" "Scrum Master"
cat > Registry/chains.yml <<'CHAINS'
chains:

  - name: Test Chain
    workflow: Workflows/TEST.md
    steps:
      - employee: DevOps Engineer
        produces: something
      - gate: Director
        when: Always
        blocks: Delivery
      - employee: Scrum Master
        when: Something rare happens
        produces: something else
      - employee: Engineer
        produces: the implementation
CHAINS
cat > Registry/work-units.yml <<'WUS'
work_units:
  - id: WU-TEST-001
    employee: DevOps Engineer
    title: OBS326-SENTINEL-WU-TITLE
    milestone: Testing
  - id: WU-TEST-002
    employee: Observability Engineer
    title: another
    milestone: Testing
WUS
git add -A && git commit -q -m "registries"
commit_with "feat: before the tag" "OBS326-SENTINEL-COMMIT-BODY" "" "Work Unit: WU-TEST-001" "" \
  "Employee: DevOps Engineer" "Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>"
git tag v1
commit_with "feat: after the tag" "Work Unit: WU-TEST-001" "" \
  "Employee: DevOps Engineer" "Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>"
commit_with "feat: observability" "Work Unit: WU-TEST-002" "" \
  "Employee: Observability Engineer" "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
# Trailer-looking lines in the BODY are not attribution (F3): only the final
# trailer block counts, and the model is the runtime co-author's, not the
# first co-author's.
commit_with "feat: real trailers only" "Employee: Scrum Master" \
  "Co-Authored-By: OBS326 Human <human@example.invalid>" "" "Work Unit: WU-TEST-002" "" \
  "Employee: Observability Engineer" "Co-Authored-By: OBS326 Human <human@example.invalid>" \
  "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
USAGE_REPO="$PWD"

# The transcript: msg_A is written twice (one line per content block, as the
# runtime does) and must count once; the last two lines are a truncated write
# and a non-object, which must be skipped without losing the file.
UT="$WORK/usage-transcripts"
rm -rf "$UT"
mkdir -p "$UT/s1/subagents"
cat > "$UT/s1.jsonl" <<'JSONL'
{"type":"user","timestamp":"2026-10-01T09:59:00Z","message":{"role":"user","content":"OBS326-SENTINEL-PROMPT"}}
{"type":"assistant","timestamp":"2026-10-01T10:00:00Z","message":{"id":"msg_A","model":"claude-test-1","content":[{"type":"text","text":"OBS326-SENTINEL-REPLY"}],"usage":{"input_tokens":100,"output_tokens":50,"cache_creation_input_tokens":10,"cache_read_input_tokens":1000}}}
{"type":"assistant","timestamp":"2026-10-01T10:00:01Z","message":{"id":"msg_A","model":"claude-test-1","content":[{"type":"tool_use","id":"toolu_1","name":"Agent","input":{"subagent_type":"observability-engineer","model":"opus","description":"OBS326-SENTINEL-DESC","prompt":"OBS326-SENTINEL-DISPATCH-PROMPT"}}],"usage":{"input_tokens":100,"output_tokens":50,"cache_creation_input_tokens":10,"cache_read_input_tokens":1000}}}
{"type":"user","timestamp":"2026-10-01T10:00:02Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1","content":"OBS326-SENTINEL-TOOL-RESULT"}]}}
{"type":"assistant","timestamp":"2026-10-02T08:00:00Z","message":{"id":"msg_B","model":"claude-test-2","content":[{"type":"tool_use","id":"toolu_2","name":"Agent","input":{"subagent_type":"devops-engineer","prompt":"OBS326-SENTINEL-SECOND-PROMPT"}}],"usage":{"input_tokens":1,"output_tokens":2,"cache_creation_input_tokens":3,"cache_read_input_tokens":4}}}
{"type":"assistant","message":{"id":"msg_TRUNC
42
JSONL
cat > "$UT/s1/subagents/agent-x.jsonl" <<'JSONL'
{"type":"assistant","isSidechain":true,"timestamp":"2026-10-02T08:00:05Z","message":{"id":"msg_C","model":"claude-test-1","content":[{"type":"text","text":"OBS326-SENTINEL-SUBAGENT-REPLY"},{"type":"tool_use","id":"toolu_3","name":"Agent","input":{"subagent_type":"general-purpose","prompt":"OBS326-SENTINEL-NESTED"}}],"usage":{"input_tokens":5,"output_tokens":5,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}
JSONL
printf '%s\n' '{"agentType":"observability-engineer","description":"OBS326-SENTINEL-META"}' > "$UT/s1/subagents/agent-x.meta.json"

UPAGE="$WORK/usage-out/dashboard.html"
expect 0 "dashboard: builds the page from git and a transcript directory" -- \
  bash "$DASH" --project-dir "$USAGE_REPO" --out "$UPAGE" --transcripts-dir "$UT"
expect_output "source found: Claude Code transcripts"
expect_output "Employees: 4 on roster, 2 never used"
expect 0 "dashboard: the page exists" -- test -s "$UPAGE"
# Aggregates, read from the page's embedded data block (field order is fixed
# by the script's jq, so a literal match is exact).
expect 0 "dashboard: Observability Engineer has 1 dispatch, 2 commits in range, 2 all time, 1 Work Unit" -- \
  grep -qF '"name":"Observability Engineer","roster":"framework","dispatches":1,"commits_range":2,"commits_all":2,"work_units":1' "$UPAGE"
expect 0 "dashboard: the model is the runtime co-author's, not the first co-author's" -- \
  grep -qF '{"model":"Claude Opus 5.5","commits_all":2,"commits_range":2}' "$UPAGE"
expect 1 "dashboard: a non-runtime co-author's name is not shown as a model" -- grep -qF 'OBS326 Human' "$UPAGE"
expect 0 "dashboard: DevOps Engineer has 1 commit since v1 and 2 all time" -- \
  grep -qF '"name":"DevOps Engineer","roster":"framework","dispatches":1,"commits_range":1,"commits_all":2,"work_units":1' "$UPAGE"
expect 0 "dashboard: an Employee with no activity is marked never used" -- \
  grep -qF '"name":"Scrum Master","roster":"framework","dispatches":0,"commits_range":0,"commits_all":0,"work_units":0,"activity":0,"status":"never"' "$UPAGE"
expect 0 "dashboard: never-used is labelled in text, not by colour alone" -- grep -qF 'NEVER USED' "$UPAGE"
expect 0 "dashboard: a message written on two lines is counted once (input 106, not 206)" -- \
  grep -qF '"tokens":{"calls":3,"input":106,"output":57,"cw":13,"cr":1004,"total":1180' "$UPAGE"
# The general-purpose agent was started inside the Observability Engineer's
# own sub-agent: credited to it, not listed apart (WU-IAENG-346).
expect 0 "dashboard: a non-Employee agent an Employee started is credited to that Employee" -- \
  grep -qF '"credited_spawns":[{"employee":"Observability Engineer","type":"general-purpose","n":1}]' "$UPAGE"
expect 0 "dashboard: so no dispatch is left without an Employee" -- grep -qF '"other_agents":[]' "$UPAGE"
# Engineer is exercised by the Employees who implemented Work Units here
# (DevOps, Observability); Scrum Master is not.
expect 0 "dashboard: chain coverage counts the unexercised steps" -- \
  grep -qF 'Test Chain - 2 of 3 Employee steps exercised' "$UPAGE"
expect 0 "dashboard: commits per model come from Co-Authored-By" -- \
  grep -qF '{"model":"Claude Sonnet 5.5","commits_all":2,"commits_range":1}' "$UPAGE"
expect 0 "dashboard: subagent tokens are attributed to the agent type from .meta.json" -- \
  grep -qF '"agent":"observability-engineer"' "$UPAGE"
expect 0 "dashboard: the range is the latest tag" -- grep -qF 'since v1' "$UPAGE"
expect 0 "dashboard: no cost without prices, and the page says so" -- grep -qF 'No cost is shown' "$UPAGE"
# Privacy: nothing written as content in any source reaches the page.
expect 1 "dashboard privacy: no prompt, reply, tool, commit-body or registry text in the page" -- \
  grep -qF 'OBS326-SENTINEL' "$UPAGE"
expect 1 "dashboard privacy: no co-author e-mail address in the page" -- grep -qF 'noreply@' "$UPAGE"
expect 1 "dashboard: self-contained, no URL to fetch anything from" -- grep -qE 'https?://' "$UPAGE"

printf 'claude-test-1\t1000000\t2000000\t3000000\t4000000\n' > "$WORK/usage-prices.tsv"
expect 0 "dashboard: --prices computes a cost per model" -- \
  bash "$DASH" --project-dir "$USAGE_REPO" --out "$UPAGE" --transcripts-dir "$UT" --prices "$WORK/usage-prices.tsv"
expect 0 "dashboard: the cost is input+output+cache write+cache read at the stated prices" -- \
  grep -qF ">\$4245<" "$UPAGE"

# F1/F2/F6 (PR #196 review): a model writes subagent_type, model and
# agentType itself, so prose or a credential can arrive in any of them. Each
# leak below is shaped like ordinary text: with a space, longer than 64
# characters, credential-shaped, or a timestamp that is not a date. None may
# reach the page. The same fixture checks named-teammate attribution: a
# subagent's agentType is the dispatch NAME, resolved through the dispatch to
# its type, or through toolUseId when the meta carries one.
UT2="$WORK/usage-transcripts-leak"
rm -rf "$UT2"
mkdir -p "$UT2/s2/subagents"
cat > "$UT2/s2.jsonl" <<'JSONL'
{"type":"assistant","timestamp":"TSLEAKXYZW-not-a-date","message":{"id":"msg_L1","model":"OBS326-LEAK model with spaces","content":[{"type":"tool_use","id":"toolu_L1","name":"Agent","input":{"subagent_type":"OBS326-LEAK the database password is hunter2","model":"OBS326-LEAK opus please"}}],"usage":{"input_tokens":"OBS326-LEAK-COUNT","output_tokens":1,"cache_creation_input_tokens":null,"cache_read_input_tokens":0}}}
{"type":"assistant","timestamp":"2026-10-03T08:00:00Z","message":{"id":"msg_L2","model":"OBS326LEAKLONGxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx","content":[{"type":"tool_use","id":"toolu_L2","name":"Agent","input":{"subagent_type":"OBS326LEAKLONGxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx","model":"OBS326LEAKLONGxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"}}],"usage":{"input_tokens":1,"output_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}
{"type":"assistant","timestamp":"2026-10-03T08:01:00Z","message":{"id":"msg_L3","model":"claude-test-1","content":[{"type":"tool_use","id":"toolu_L3","name":"Agent","input":{"subagent_type":"AKIAOBS326LEAKZZ","model":"sonnet"}},{"type":"tool_use","id":"toolu_T1","name":"Agent","input":{"subagent_type":"devops-engineer","name":"lexer-attack"}},{"type":"tool_use","id":"toolu_T2","name":"Agent","input":{"subagent_type":"security-engineer","name":"OBS326-LEAK name with space"}}],"usage":{"input_tokens":1,"output_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}
JSONL
printf '%s\n' '{"type":"assistant","timestamp":"2026-10-03T08:02:00Z","message":{"id":"msg_T1","model":"claude-test-1","content":[],"usage":{"input_tokens":3,"output_tokens":3,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}' > "$UT2/s2/subagents/agent-t.jsonl"
printf '%s\n' '{"agentType":"lexer-attack"}' > "$UT2/s2/subagents/agent-t.meta.json"
printf '%s\n' '{"type":"assistant","timestamp":"2026-10-03T08:03:00Z","message":{"id":"msg_T2","model":"claude-test-1","content":[],"usage":{"input_tokens":4,"output_tokens":4,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}' > "$UT2/s2/subagents/agent-u.jsonl"
printf '%s\n' '{"agentType":"OBS326-LEAK meta with space","toolUseId":"toolu_T2"}' > "$UT2/s2/subagents/agent-u.meta.json"
printf '%s\n' '{"type":"assistant","timestamp":"2026-10-03T08:04:00Z","message":{"id":"msg_T3","model":"claude-test-1","content":[],"usage":{"input_tokens":5,"output_tokens":5,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}' > "$UT2/s2/subagents/agent-v.jsonl"
printf '%s\n' '{"agentType":"OBS326LEAKLONGxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"}' > "$UT2/s2/subagents/agent-v.meta.json"

expect 0 "collector: malformed values are aggregated without a jq error" -- \
  bash "$COLLECT" --transcripts-dir "$UT2"
expect 1 "collector: nothing went to jq's error output" -- grep -qF 'jq:' <<< "$LAST_OUTPUT"
UPAGE2="$WORK/usage-out/leak.html"
expect 0 "dashboard: builds from the malformed transcript" -- \
  bash "$DASH" --project-dir "$USAGE_REPO" --out "$UPAGE2" --transcripts-dir "$UT2"
expect 1 "dashboard privacy: no value with a space reaches the page (subagent_type, model, name, agentType)" -- \
  grep -qF 'OBS326-LEAK' "$UPAGE2"
expect 1 "dashboard privacy: no value longer than 64 characters reaches the page" -- \
  grep -qF 'OBS326LEAKLONG' "$UPAGE2"
expect 1 "dashboard privacy: a credential-shaped agent type is redacted" -- grep -qF 'AKIAOBS326' "$UPAGE2"
expect 0 "dashboard privacy: the redacted bucket is shown instead" -- grep -qF '(redacted)' "$UPAGE2"
expect 0 "dashboard privacy: the unrecognised bucket is shown instead" -- grep -qF '(unrecognised)' "$UPAGE2"
expect 1 "dashboard privacy: a timestamp that is not a date does not reach the page" -- grep -qF 'TSLEAKXYZW' "$UPAGE2"
expect 0 "dashboard: a timestamp that is not a date counts under 'unknown'" -- grep -qF '"day":"unknown"' "$UPAGE2"
expect 0 "dashboard: a teammate's tokens go to its dispatch's type, not its name" -- \
  grep -qF '"agent":"devops-engineer"' "$UPAGE2"
expect 1 "dashboard: the teammate name itself is not used as the agent" -- grep -qF '"agent":"lexer-attack"' "$UPAGE2"
expect 0 "dashboard: a subagent is attributed through its toolUseId" -- \
  grep -qF '"agent":"security-engineer"' "$UPAGE2"

# The default lookup: <config>/projects/<slug>, the slug being the project's
# native absolute path with every non-alphanumeric character turned to '-'.
USAGE_NATIVE="$(cd "$USAGE_REPO" && pwd -P)"
if command -v cygpath >/dev/null 2>&1; then USAGE_NATIVE="$(cygpath -w "$USAGE_NATIVE")"; fi
USAGE_SLUG="$(printf '%s' "$USAGE_NATIVE" | sed 's/[^A-Za-z0-9]/-/g')"
rm -rf "$WORK/usage-slug-config"
mkdir -p "$WORK/usage-slug-config/projects/$USAGE_SLUG"
cp -R "$UT/." "$WORK/usage-slug-config/projects/$USAGE_SLUG/"
expect 0 "dashboard: finds the transcripts by the project's slug without --transcripts-dir" -- \
  env CLAUDE_CONFIG_DIR="$WORK/usage-slug-config" bash "$DASH" --project-dir "$USAGE_REPO" --out "$UPAGE"
expect_output "source found: Claude Code transcripts"
expect 0 "dashboard: the slug-found transcripts carry the same dispatch" -- \
  grep -qF '"name":"Observability Engineer","roster":"framework","dispatches":1' "$UPAGE"

# R1 (PR #196 security re-review): one dispatch per credential family, each
# as a subagent_type. All nine must count under (redacted) — including the
# ones whose `_` the shape alone would only have called unrecognised — and
# none may reach the page. The values are deliberately short of the real
# formats' lengths, so no secret scanner mistakes the fixture for a key.
UT3="$WORK/usage-transcripts-secret"
rm -rf "$UT3"
mkdir -p "$UT3"
{
  i=0
  for v in AIzaOBS326aaaaaaaaaaaaaaaa eyJOBS326abc.def hf_OBS326aaaaaaaaaaaaaaaa glpat-OBS326aaaa \
           npm_OBS326aaaaaaaaaaaaaaaa xapp-OBS326-1-aaaa ASIAOBS326ZZZZZZ rk_live_OBS326aaaa \
           OBS326aaaaaaaaaaaaaaaaaaaaaaaaaa; do
    i=$((i + 1))
    printf '{"type":"assistant","timestamp":"2026-10-04T08:00:00Z","message":{"id":"msg_S%s","model":"claude-test-1","content":[{"type":"tool_use","id":"toolu_S%s","name":"Agent","input":{"subagent_type":"%s"}}],"usage":{"input_tokens":1,"output_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}\n' "$i" "$i" "$v"
  done
} > "$UT3/s3.jsonl"
UPAGE3="$WORK/usage-out/secret.html"
expect 0 "dashboard: builds from credential-shaped agent types" -- \
  bash "$DASH" --project-dir "$USAGE_REPO" --out "$UPAGE3" --transcripts-dir "$UT3"
expect 0 "dashboard privacy: all nine credential families count as (redacted)" -- \
  grep -qF '{"type":"(redacted)","model":"inherit","n":9}' "$UPAGE3"
expect 1 "dashboard privacy: no credential-shaped value reaches the page" -- grep -qF 'OBS326' "$UPAGE3"

# The collector and the dashboard carry the same expression, by design in two
# places (the git half must not depend on the runtime half being present).
expect 0 "dashboard and collector redact with the same SECRET_RE" -- \
  test "$(grep '^SECRET_RE=' "$DASH")" = "$(grep '^SECRET_RE=' "$COLLECT")"

# R2 and HTML injection: git trailer values pass the same credential check,
# and a trailer that is markup is a value of the wrong shape, never markup.
new_repo usage-git
write_employee_roster "DevOps Engineer"
git add -A && git commit -q -m "roster"
commit_with "feat: a secret as a name" "Employee: AIzaOBS326aaaaaaaaaaaaaaaa"
commit_with "feat: markup as a name" "Employee: </script><img src=x onerror=alert(1)>"
UPAGE4="$WORK/usage-out/git.html"
mkdir -p "$WORK/usage-empty-config"
expect 0 "dashboard: builds from hostile trailer values" -- \
  env CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" bash "$DASH" --project-dir "$PWD" --out "$UPAGE4"
expect 0 "dashboard privacy: a credential-shaped Employee trailer counts as (redacted)" -- \
  grep -qF '{"name":"(redacted)","commits":1}' "$UPAGE4"
expect 1 "dashboard privacy: the credential-shaped trailer value is absent" -- grep -qF 'OBS326' "$UPAGE4"
expect 0 "dashboard: a markup trailer counts as (unrecognised)" -- \
  grep -qF '{"name":"(unrecognised)","commits":1}' "$UPAGE4"
expect 1 "dashboard: the markup trailer does not reach the page as markup" -- grep -qF '<img src=x' "$UPAGE4"
expect 1 "dashboard: nor as an event handler" -- grep -qF 'onerror=alert' "$UPAGE4"

# R3: on Windows, --open goes through explorer.exe, which reads a comma as a
# switch separator; a path with one is refused. uname, cygpath and
# explorer.exe are stubbed so the Windows branch runs on any host.
WSTUB="$WORK/usage-winstub"
rm -rf "$WSTUB"
mkdir -p "$WSTUB"
cat > "$WSTUB/uname" <<'STUB'
#!/usr/bin/env bash
echo MINGW64_NT-10.0
STUB
cat > "$WSTUB/cygpath" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "${@: -1}"
STUB
cat > "$WSTUB/explorer.exe" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$1" > "$WSTUB/explorer-called.txt"
exit 1
STUB
chmod +x "$WSTUB/uname" "$WSTUB/cygpath" "$WSTUB/explorer.exe"
expect 1 "dashboard: --open on Windows refuses a path with a comma" -- \
  env PATH="$WSTUB:$PATH" CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" \
  bash "$DASH" --project-dir "$USAGE_REPO" --out "$WORK/usage-out/a,b.html" --open
expect_output "contains a comma"
expect 1 "dashboard: explorer.exe was not called for the comma path" -- test -f "$WSTUB/explorer-called.txt"
expect 0 "dashboard: --open on Windows hands a comma-free path to explorer.exe (its exit 1 ignored)" -- \
  env PATH="$WSTUB:$PATH" CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" \
  bash "$DASH" --project-dir "$USAGE_REPO" --out "$UPAGE" --open
expect 0 "dashboard: explorer.exe received the page path" -- grep -qF 'dashboard.html' "$WSTUB/explorer-called.txt"

# WU-IAENG-330 — the runtime's own override of the slug is honoured.
TAB=$'\t'
cat > "$WORK/usage-opener330.sh" <<OPENER
#!/usr/bin/env bash
printf '%s\n' "\$1" >> "$WORK/usage-opened330.txt"
OPENER
chmod +x "$WORK/usage-opener330.sh"
rm -rf "$WORK/usage-named-config"
mkdir -p "$WORK/usage-named-config/projects/obs330-named"
cp -R "$UT/." "$WORK/usage-named-config/projects/obs330-named/"
expect 0 "collector: CLAUDE_CODE_PROJECT_DIR_NAME names the transcript directory" -- \
  env CLAUDE_CONFIG_DIR="$WORK/usage-named-config" CLAUDE_CODE_PROJECT_DIR_NAME=obs330-named \
  bash "$COLLECT" --project-dir "$USAGE_REPO"
expect_output "dispatch${TAB}observability-engineer${TAB}opus${TAB}1"

# WU-IAENG-330 — incremental reading. A cached run re-reads only what grew,
# from the last complete line; the result must equal a from-scratch read at
# every step. A line still being written (no newline) is not counted until it
# is complete, and is then counted once.
UTI="$WORK/usage-transcripts-incr"
UCACHE="$WORK/usage-collect-cache"
rm -rf "$UTI" "$UCACHE"
mkdir -p "$UTI"
cp "$UT/s1.jsonl" "$UTI/s1.jsonl"
usage_line() {
  printf '{"type":"assistant","timestamp":"2026-10-06T09:00:00Z","message":{"id":"%s","model":"claude-test-1","content":[],"usage":{"input_tokens":%s,"output_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}' "$1" "$2"
}
# usage_source <cache-args...> — the collector's `source` line.
usage_source() { bash "$COLLECT" --transcripts-dir "$UTI" "$@" 2>/dev/null | head -n 1; }
expect 0 "collector cache: a first cached run equals an uncached one" -- \
  test "$(usage_source --cache-dir "$UCACHE")" = "$(usage_source)"
{ usage_line msg_G1 7; printf '\n'; } >> "$UTI/s1.jsonl"
expect 0 "collector cache: a grown file adds its new message (2 calls -> 3)" -- \
  test "$(usage_source --cache-dir "$UCACHE")" = "source${TAB}1${TAB}1${TAB}3${TAB}2"
usage_line msg_P1 9 | head -c 60 >> "$UTI/s1.jsonl"
expect 0 "collector cache: a line still being written is not counted yet" -- \
  test "$(usage_source --cache-dir "$UCACHE")" = "source${TAB}1${TAB}1${TAB}3${TAB}2"
{ usage_line msg_P1 9 | tail -c +61; printf '\n'; } >> "$UTI/s1.jsonl"
expect 0 "collector cache: once complete, it is counted once (3 -> 4)" -- \
  test "$(usage_source --cache-dir "$UCACHE")" = "source${TAB}1${TAB}1${TAB}4${TAB}2"
expect 0 "collector cache: the incremental result equals a from-scratch read" -- \
  test "$(bash "$COLLECT" --transcripts-dir "$UTI" --cache-dir "$UCACHE" 2>/dev/null | sort)" \
     = "$(bash "$COLLECT" --transcripts-dir "$UTI" 2>/dev/null | sort)"
mkdir -p "$UTI/s9"
{ usage_line msg_N1 1; printf '\n'; } > "$UTI/s9.jsonl"
expect 0 "collector cache: a new file is read (4 -> 5 calls, 2 files)" -- \
  test "$(usage_source --cache-dir "$UCACHE")" = "source${TAB}1${TAB}2${TAB}5${TAB}2"
rm -f "$UTI/s9.jsonl"
expect 0 "collector cache: a deleted file's records are dropped (5 -> 4)" -- \
  test "$(usage_source --cache-dir "$UCACHE")" = "source${TAB}1${TAB}1${TAB}4${TAB}2"
{ usage_line msg_S1 1; printf '\n'; } > "$UTI/s1.jsonl"
expect 0 "collector cache: a file that shrank is read again from the start (1 call)" -- \
  test "$(usage_source --cache-dir "$UCACHE")" = "source${TAB}1${TAB}1${TAB}1${TAB}0"

# WU-IAENG-330 — live mode. Bounded by IAENG_USAGE_WATCH_MAX_CYCLES, with a
# 1 s sleep standing in for the interval.
expect 2 "dashboard --watch: an interval under 10 s is refused" -- \
  bash "$DASH" --project-dir "$USAGE_REPO" --watch 5
expect_output "the interval is 10 to 86400 seconds"
UWPAGE="$WORK/usage-out/watch.html"
rm -f "$WORK/usage-opened330.txt"
expect 0 "dashboard --watch: two cycles, then a clean stop" -- \
  env IAENG_USAGE_WATCH_MAX_CYCLES=2 IAENG_USAGE_WATCH_SLEEP=1 IAENG_USAGE_OPENER="$WORK/usage-opener330.sh" \
  bash "$DASH" --project-dir "$USAGE_REPO" --out "$UWPAGE" --transcripts-dir "$UT" --open --watch
expect_output "rebuilt in"
expect_output "no change in HEAD or the transcripts; page kept"
expect 0 "dashboard --watch: the page reloads itself every 10 s (the default)" -- \
  grep -qF '<meta http-equiv="refresh" content="10">' "$UWPAGE"
expect 0 "dashboard --watch: the header says when it was last updated" -- grep -qF 'last updated' "$UWPAGE"
expect 0 "dashboard --watch: --open opened the page once" -- \
  test "$(grep -c . "$WORK/usage-opened330.txt")" = 1
expect 0 "dashboard --watch: the live page carries the same aggregates" -- \
  grep -qF '"name":"Observability Engineer","roster":"framework","dispatches":1' "$UWPAGE"
expect 1 "dashboard: a page built without --watch has no reload directive" -- \
  grep -qF 'http-equiv="refresh"' "$UPAGE"
expect 0 "dashboard --watch 30 --open: an explicit interval before another flag" -- \
  env IAENG_USAGE_WATCH_MAX_CYCLES=1 IAENG_USAGE_OPENER="$WORK/usage-opener330.sh" \
  bash "$DASH" --project-dir "$USAGE_REPO" --out "$UWPAGE" --transcripts-dir "$UT" --watch 30 --open
expect 0 "dashboard --watch 30: the page reloads every 30 s" -- \
  grep -qF '<meta http-equiv="refresh" content="30">' "$UWPAGE"

# WU-IAENG-330 — per project. A throwaway adopter with the framework as a
# submodule at ia-engineering/: the page reads the PROJECT's history, the
# framework roster plus the project roster, only the transcripts of the
# project's own slug, and is written under the project. The framework's own
# commits and the transcripts of the framework's path are not counted.
FWREPO="$WORK/usage-framework"
rm -rf "$FWREPO"
mkdir -p "$FWREPO/Adapters/scripts" "$FWREPO/Adapters/ai-runtimes/claude-code" "$FWREPO/Registry"
cp "$DASH" "$FWREPO/Adapters/scripts/"
cp "$COLLECT" "$FWREPO/Adapters/ai-runtimes/claude-code/"
(
  cd "$FWREPO" || exit 1
  git init -q -b main .
  git config user.email test@example.invalid
  git config user.name "Test Runner"
  git config commit.gpgsign false
  git config core.autocrlf false
  ROSTER_TARGET=Registry/employees.yml write_employee_roster "DevOps Engineer" "Observability Engineer"
  git add -A
  git commit -q -m "framework work

Employee: DevOps Engineer"
)
new_repo usage-adopter
ADOPTER="$PWD"
git -c protocol.file.allow=always submodule add -q "$FWREPO" ia-engineering >/dev/null 2>&1
git commit -q -m "adopt the framework"
ROSTER_TARGET=.ia-engineering/Registry/employees.yml write_employee_roster "Domain Expert"
ACFG="$WORK/usage-adopter-config"
rm -rf "$ACFG"
mkdir -p "$ACFG"
expect 0 "adopter: the dashboard runs from the project root through the submodule path" -- \
  env CLAUDE_CONFIG_DIR="$ACFG" bash ia-engineering/Adapters/scripts/usage-dashboard.sh
expect 0 "adopter: the page is written under the project" -- test -s "$ADOPTER/.ia-engineering/usage/dashboard.html"
expect 1 "adopter: nothing is written under the framework" -- test -e "$ADOPTER/ia-engineering/.ia-engineering/usage/dashboard.html"
APAGE="$ADOPTER/.ia-engineering/usage/dashboard.html"
expect 0 "adopter: the project roster is unioned in" -- grep -qF '"name":"Domain Expert","roster":"project"' "$APAGE"
expect 0 "adopter: a new project starts at zero - every Employee never used" -- \
  grep -qF '"totals":{"roster":3,"never":3,"rare":0,"dispatches":0' "$APAGE"
expect 0 "adopter: the framework's own commits are not the project's" -- \
  grep -qF '"name":"DevOps Engineer","roster":"framework","dispatches":0,"commits_range":0,"commits_all":0' "$APAGE"
# Transcripts: one under the project's slug, one under the framework
# submodule's path — only the first is the project's.
ANATIVE="$(cd "$ADOPTER" && pwd -P)"
FNATIVE="$(cd "$ADOPTER/ia-engineering" && pwd -P)"
if command -v cygpath >/dev/null 2>&1; then ANATIVE="$(cygpath -w "$ANATIVE")"; FNATIVE="$(cygpath -w "$FNATIVE")"; fi
ASLUG="$(printf '%s' "$ANATIVE" | sed 's/[^A-Za-z0-9]/-/g')"
FSLUG="$(printf '%s' "$FNATIVE" | sed 's/[^A-Za-z0-9]/-/g')"
mkdir -p "$ACFG/projects/$ASLUG" "$ACFG/projects/$FSLUG"
printf '%s\n' '{"type":"assistant","timestamp":"2026-10-06T10:00:00Z","message":{"id":"msg_AD1","model":"claude-test-1","content":[{"type":"tool_use","id":"toolu_AD1","name":"Agent","input":{"subagent_type":"observability-engineer"}}],"usage":{"input_tokens":1,"output_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}' > "$ACFG/projects/$ASLUG/s.jsonl"
printf '%s\n' '{"type":"assistant","timestamp":"2026-10-06T10:00:00Z","message":{"id":"msg_FW1","model":"claude-test-1","content":[{"type":"tool_use","id":"toolu_FW1","name":"Agent","input":{"subagent_type":"devops-engineer"}}],"usage":{"input_tokens":1,"output_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}' > "$ACFG/projects/$FSLUG/s.jsonl"
commit_with "feat: first real work" "Work Unit: WU-AD-001" "" "Employee: Observability Engineer"
expect 0 "adopter: run from INSIDE the submodule, the project is still the one measured" -- \
  env CLAUDE_CONFIG_DIR="$ACFG" bash -c 'cd ia-engineering && bash Adapters/scripts/usage-dashboard.sh'
expect_output "the project that includes this framework"
expect 0 "adopter: the project's own dispatch and commit are counted" -- \
  grep -qF '"name":"Observability Engineer","roster":"framework","dispatches":1,"commits_range":1,"commits_all":1' "$APAGE"
expect 0 "adopter: the framework path's transcripts are not the project's" -- \
  grep -qF '"name":"DevOps Engineer","roster":"framework","dispatches":0' "$APAGE"
cd "$WORK" || exit 1

# ---- PR #204 review regressions (Security Engineer F1-F9, Code Reviewer M1/m1/m2)

# F1 — a .meta.json's free-text description never reaches the cache.
UTM="$WORK/usage-transcripts-meta"
UCM="$WORK/usage-cache-meta"
rm -rf "$UTM" "$UCM"
mkdir -p "$UTM/s/subagents"
cp "$UT/s1.jsonl" "$UTM/s.jsonl"
printf '%s\n' '{"type":"assistant","timestamp":"2026-10-06T08:00:00Z","message":{"id":"msg_M1","model":"claude-test-1","content":[],"usage":{"input_tokens":1,"output_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}' > "$UTM/s/subagents/agent-m.jsonl"
printf '%s\n' '{"agentType":"devops-engineer","description":"OBS330-DESC-SENTINEL rotate the prod key","toolUseId":"toolu_M1"}' > "$UTM/s/subagents/agent-m.meta.json"
expect 0 "F1: a cached run over a subagent with a described dispatch" -- \
  bash "$COLLECT" --transcripts-dir "$UTM" --cache-dir "$UCM"
expect 1 "F1: no .meta.json description text anywhere in the cache" -- grep -rqF 'OBS330-DESC-SENTINEL' "$UCM"
expect 1 "F1: no per-run work files are left in the cache" -- test -e "$UCM/v1/work"
expect 0 "F1: the subagent is still labelled from agentType" -- \
  bash "$COLLECT" --transcripts-dir "$UTM"
expect_output "${TAB}devops-engineer${TAB}"

# F2 + M1 — a slug longer than the runtime keeps. IAENG_USAGE_SLUG_MAX
# stands in for 200, so two sibling paths share the kept prefix.
new_repo usage-long-alpha
LALPHA="$PWD"
mkdir -p "$WORK/usage-long-beta"
lnative() { local p; p="$(cd "$1" && pwd -P)"; if command -v cygpath >/dev/null 2>&1; then p="$(cygpath -w "$p")"; fi; printf '%s' "$p"; }
LA="$(lnative "$LALPHA")"
LB="$(lnative "$WORK/usage-long-beta")"
LCOMMON="$(lnative "$WORK")"
LPREFIX="${LCOMMON//[^A-Za-z0-9]/-}-usage-long-"
LMAX="${#LPREFIX}"
case "$LA" in *\\*) LSEP="\\" ;; *) LSEP="/" ;; esac
jsonpath() { local p="$1"; printf '%s' "${p//\\/\\\\}"; }
long_dir() {  # long_dir <suffix> <cwd-or-empty> <msg-id> <input>
  local d="$WORK/usage-long-config/projects/${LPREFIX}-$1"
  mkdir -p "$d"
  if [ -n "$2" ]; then
    printf '{"type":"user","cwd":"%s","sessionId":"s-%s"}\n' "$(jsonpath "$2")" "$1" > "$d/s.jsonl"
  else
    printf '{"type":"user","sessionId":"s-%s"}\n' "$1" > "$d/s.jsonl"
  fi
  printf '{"type":"assistant","timestamp":"2026-10-06T08:00:00Z","message":{"id":"%s","model":"claude-test-1","content":[],"usage":{"input_tokens":%s,"output_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}\n' "$3" "$4" >> "$d/s.jsonl"
}
rm -rf "$WORK/usage-long-config"
long_dir hashA "$LA" msg_LA 11
long_dir hashB "$LB" msg_LB 22
long_dir hashW "$LA${LSEP}.claude${LSEP}worktrees${LSEP}w1" msg_LW 33
expect 0 "F2: a sibling sharing the kept prefix is skipped, the project and its worktree kept" -- \
  env CLAUDE_CONFIG_DIR="$WORK/usage-long-config" IAENG_USAGE_SLUG_MAX="$LMAX" \
  bash "$COLLECT" --project-dir "$LALPHA"
expect_output "source${TAB}2${TAB}2${TAB}2${TAB}0"
expect_output "recorded in another project"
long_dir hashU "" msg_LU 44
expect 4 "M1: a candidate whose owner cannot be read makes the source ambiguous (exit 4)" -- \
  env CLAUDE_CONFIG_DIR="$WORK/usage-long-config" IAENG_USAGE_SLUG_MAX="$LMAX" \
  bash "$COLLECT" --project-dir "$LALPHA"
expect_output "AMBIGUOUS"
LPAGE="$WORK/usage-out/long.html"
expect 0 "M1: the dashboard still builds, and says the transcripts are ambiguous" -- \
  env CLAUDE_CONFIG_DIR="$WORK/usage-long-config" IAENG_USAGE_SLUG_MAX="$LMAX" \
  bash "$DASH" --project-dir "$LALPHA" --out "$LPAGE"
expect 0 "M1: the page names the source ambiguous" -- grep -qF '"status":"ambiguous"' "$LPAGE"
expect 0 "M1: no transcript usage is counted for an ambiguous source" -- grep -qF '"have_transcripts":false' "$LPAGE"
rm -rf "$WORK/usage-long-config/projects/${LPREFIX}-hashU"
long_dir hashA2 "$LA" msg_LA2 55
expect 4 "M1: two directories both recorded in the project root are ambiguous too" -- \
  env CLAUDE_CONFIG_DIR="$WORK/usage-long-config" IAENG_USAGE_SLUG_MAX="$LMAX" \
  bash "$COLLECT" --project-dir "$LALPHA"
cd "$WORK" || exit 1

# F3 — a poisoned index or record is not trusted: no command runs, no file
# outside rec/ is touched, a cached value is shaped again.
UTP="$WORK/usage-transcripts-poison"
UCP="$WORK/usage-cache-poison"
rm -rf "$UTP" "$UCP" "$WORK/PWNED_ARITH"
mkdir -p "$UTP"
cp "$UT/s1.jsonl" "$UTP/s1.jsonl"
expect 0 "F3: a first cached run" -- bash "$COLLECT" --transcripts-dir "$UTP" --cache-dir "$UCP"
printf 'victim\n' > "$UCP/victim.tsv"
{
  printf '%s\t1\t0\t1\tx\t%s\n' '../../victim' "$UTP/s1.jsonl"
  printf '7\t1\t%s\t1\tx\t%s\n' "PATH[\$(touch $WORK/PWNED_ARITH)0]" "$UTP/s1.jsonl"
} > "$UCP/v1/index.tsv"
printf '%s\n' '{"type":"assistant","timestamp":"2026-10-06T09:00:00Z","message":{"id":"msg_P2","model":"claude-test-1","content":[],"usage":{"input_tokens":5,"output_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}' >> "$UTP/s1.jsonl"
expect 0 "F3: a run over a poisoned index succeeds" -- bash "$COLLECT" --transcripts-dir "$UTP" --cache-dir "$UCP"
expect 1 "F3: an offset written as an arithmetic expression ran no command" -- test -e "$WORK/PWNED_ARITH"
expect 0 "F3: an idx written as a path did not touch a file outside rec/" -- grep -qxF victim "$UCP/victim.tsv"
expect 0 "F3: the poisoned index lines were ignored and the file read whole (3 calls)" -- \
  test "$(bash "$COLLECT" --transcripts-dir "$UTP" --cache-dir "$UCP" 2>/dev/null | head -n 1)" = "source${TAB}1${TAB}1${TAB}3${TAB}2"
for r in "$UCP"/v1/rec/*.tsv; do
  printf 'C\tmsg_POISON\t2026-10-06\tthe password is hunter2\tmain session\t\t1\t1\t0\t0\n' >> "$r"
done
expect 0 "F3: a run over a poisoned record" -- bash "$COLLECT" --transcripts-dir "$UTP" --cache-dir "$UCP"
expect_output "(unrecognised)"
expect 1 "F3: a cached value is shaped again, not passed through" -- grep -qF 'hunter2' <<< "$LAST_OUTPUT"

# m1 — a same-size rewrite and a replaced (rotated) file are read again.
UTR="$WORK/usage-transcripts-rotate"
UCR="$WORK/usage-cache-rotate"
rm -rf "$UTR" "$UCR"
mkdir -p "$UTR"
rot_line() { printf '{"type":"assistant","sessionId":"%s","timestamp":"2026-10-06T09:00:00Z","message":{"id":"%s","model":"claude-test-1","content":[],"usage":{"input_tokens":%s,"output_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}\n' "$1" "$2" "$3"; }
rot_line sessA msg_R1 7 > "$UTR/s.jsonl"
expect 0 "m1: a first cached run" -- bash "$COLLECT" --transcripts-dir "$UTR" --cache-dir "$UCR"
rot_line sessA msg_R1 9 > "$UTR/s.jsonl"
touch -d '2030-01-01 00:00:00' "$UTR/s.jsonl"
expect 0 "m1: a same-size rewrite with a new mtime is read again (input 9, not 7)" -- \
  test "$(bash "$COLLECT" --transcripts-dir "$UTR" --cache-dir "$UCR" 2>/dev/null | sort)" = "$(bash "$COLLECT" --transcripts-dir "$UTR" 2>/dev/null | sort)"
{ rot_line sessB msg_R2 1000; rot_line sessB msg_R3 7; } > "$UTR/s.jsonl"
expect 0 "m1: a replaced file that grew is read from the start, not from the old offset" -- \
  test "$(bash "$COLLECT" --transcripts-dir "$UTR" --cache-dir "$UCR" 2>/dev/null | sort)" = "$(bash "$COLLECT" --transcripts-dir "$UTR" 2>/dev/null | sort)"

# F8 — a file name with a newline is skipped with a warning; the rest counts.
UT8="$WORK/usage-transcripts-newline"
rm -rf "$UT8"
mkdir -p "$UT8"
cp "$UT/s1.jsonl" "$UT8/s1.jsonl"
cp "$UT/s1.jsonl" "$UT8/n${NL:=$'\n'}l.jsonl"
expect 0 "F8: a transcript named with a newline does not stop the others" -- \
  bash "$COLLECT" --transcripts-dir "$UT8"
expect_output "WARNING: skipped 1 transcript file(s)"
expect_output "source${TAB}1${TAB}1${TAB}2${TAB}2"

# F9 — a raw transcript line cannot pose as a file marker.
UT9="$WORK/usage-transcripts-marker"
rm -rf "$UT9"
mkdir -p "$UT9"
cp "$UT/s1.jsonl" "$UT9/s1.jsonl"
printf '\036S 999 {"agentType":"x"} {"type":"assistant","message":{"id":"msg_F9","model":"claude-test-1","usage":{"input_tokens":1}}}\n' >> "$UT9/s1.jsonl"
expect 0 "F9: a forged marker line is dropped, not obeyed" -- bash "$COLLECT" --transcripts-dir "$UT9"
expect_output "source${TAB}1${TAB}1${TAB}2${TAB}2"

# F7 — the slug override is honoured only as the runtime honours it.
mkdir -p "$WORK/usage-home7/.claude/projects/obs330-named"
cp -R "$UT/." "$WORK/usage-home7/.claude/projects/obs330-named/"
expect 3 "F7: without CLAUDE_CONFIG_DIR the override is ignored, as the runtime ignores it" -- \
  env -u CLAUDE_CONFIG_DIR HOME="$WORK/usage-home7" CLAUDE_CODE_PROJECT_DIR_NAME=obs330-named \
  bash "$COLLECT" --project-dir "$USAGE_REPO"
expect 3 "F7: an override that is not a plain name is ignored" -- \
  env CLAUDE_CONFIG_DIR="$WORK/usage-named-config" CLAUDE_CODE_PROJECT_DIR_NAME='../usage-named-config/projects/obs330-named' \
  bash "$COLLECT" --project-dir "$USAGE_REPO"

# F4 / m2 — the interval is a plain decimal within bounds, or refused.
mkdir -p "$WORK/usage-empty-config"
for bad in 018 010 18446744073709551615 86401 9; do
  expect 2 "F4: --watch $bad is refused, never a silent one-shot build" -- \
    env CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" bash "$DASH" --project-dir "$USAGE_REPO" --watch "$bad"
done
WTMP="$WORK/usage-watch-tmp"
rm -rf "$WTMP"
mkdir -p "$WTMP"
# F5 — the sleep knob is a number or nothing; this one would run a command.
expect 0 "F5: a watch run with an arithmetic-expression sleep knob" -- \
  env TMPDIR="$WTMP" CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" IAENG_USAGE_WATCH_MAX_CYCLES=2 \
  IAENG_USAGE_WATCH_SLEEP="SECONDS[\$(touch $WORK/PWNED_SLEEP)0]*0+1" \
  bash "$DASH" --project-dir "$USAGE_REPO" --out "$WORK/usage-out/f5.html" --watch
expect 1 "F5: the sleep knob ran no command" -- test -e "$WORK/PWNED_SLEEP"
expect 0 "F4: the watch's temporary directory is removed when it stops" -- \
  test -z "$(find "$WTMP" -mindepth 1 -maxdepth 1 -name 'obs330-watch.*' 2>/dev/null)"

# The Windows launcher passes the script as a native path (C:\...\x.sh); a
# --watch build re-runs the script by that path, so it must resolve. Found
# by running usage-dashboard.cmd --watch for real (WU-IAENG-330).
UDASH_NATIVE="$DASH"
if command -v cygpath >/dev/null 2>&1; then UDASH_NATIVE="$(cygpath -w "$DASH")"; fi
expect 0 "watch: started by the script's native path, the rebuild finds the script" -- \
  env CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" IAENG_USAGE_WATCH_MAX_CYCLES=1 \
  bash "$UDASH_NATIVE" --project-dir "$USAGE_REPO" --out "$WORK/usage-out/native.html" --watch
expect_output "rebuilt in"

# F6 — a file already at the temporary page's name is never written through.
F6DIR="$WORK/usage-out-f6"
rm -rf "$F6DIR"
mkdir -p "$F6DIR"
# The planter takes the dashboard's PID by exec'ing it, so it knows the
# temporary name the dashboard will try first.
cat > "$WORK/usage-f6-planter.sh" <<'PLANT'
#!/usr/bin/env bash
printf decoy > "$1/.page.html.$$.tmp"
exec bash "$2" --project-dir "$3" --out "$1/page.html"
PLANT
expect 0 "F6: the page is written although its first temporary name is taken" -- \
  env CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" bash "$WORK/usage-f6-planter.sh" "$F6DIR" "$DASH" "$USAGE_REPO"
expect 0 "F6: the planted file is untouched" -- test "$(cat "$F6DIR"/.page.html.*.tmp 2>/dev/null)" = decoy
expect 0 "F6: the page itself was written" -- grep -qF 'usage-data' "$F6DIR/page.html"
expect 0 "F6: no private page directory is left behind" -- \
  test -z "$(find "$F6DIR" -mindepth 1 -maxdepth 1 -name '.usage-dashboard.*' 2>/dev/null)"

# Security re-check R1 — noclobber refuses regular files only: a FIFO at a
# predictable name would have received the page or blocked the build. The
# page is now rendered inside a private mktemp directory, so nothing planted
# in the output folder is opened. Bounded by timeout: a hang is a failure.
F7DIR="$WORK/usage-out-fifo"
rm -rf "$F7DIR"
mkdir -p "$F7DIR"
cat > "$WORK/usage-fifo-planter.sh" <<'PLANT'
#!/usr/bin/env bash
mkfifo "$1/.page.html.$$.tmp"
exec bash "$2" --project-dir "$3" --out "$1/page.html"
PLANT
expect 0 "R1-sec: a FIFO planted at a predictable name neither receives the page nor blocks the build" -- \
  env CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" timeout 300 bash "$WORK/usage-fifo-planter.sh" "$F7DIR" "$DASH" "$USAGE_REPO"
expect 0 "R1-sec: the page was written" -- grep -qF 'usage-data' "$F7DIR/page.html"

# Code re-check R1 — a native Windows --out path (C:\...\x.html) is used as
# given; on POSIX hosts the same test passes the POSIX path.
UNATIVE_OUT="$WORK/usage-out/native-out/dash.html"
UNATIVE_ARG="$UNATIVE_OUT"
if command -v cygpath >/dev/null 2>&1; then UNATIVE_ARG="$(cygpath -w "$UNATIVE_OUT")"; fi
expect 0 "R1: --out given as a native path builds the page there" -- \
  env CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" bash "$DASH" --project-dir "$USAGE_REPO" --out "$UNATIVE_ARG"
expect 0 "R1: the page is at that path" -- grep -qF 'usage-data' "$UNATIVE_OUT"
rm -f "$UNATIVE_OUT"
expect 0 "R1: the same under --watch" -- \
  env CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" IAENG_USAGE_WATCH_MAX_CYCLES=1 \
  bash "$DASH" --project-dir "$USAGE_REPO" --out "$UNATIVE_ARG" --watch
expect 0 "R1: the watch page is at that path, with its reload directive" -- \
  grep -qF 'http-equiv="refresh"' "$UNATIVE_OUT"
expect 0 "R1: the watch removed its private page directory" -- \
  test -z "$(find "$WORK/usage-out/native-out" -mindepth 1 -maxdepth 1 -name '.usage-dashboard.*' 2>/dev/null)"

# Code re-check suggestion — a leading zero is named as the reason.
expect 2 "--watch 010 says why it is refused" -- \
  env CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" bash "$DASH" --project-dir "$USAGE_REPO" --watch 010
expect_output "without a leading zero"

# Security re-check R2 — a cached record line that starts with digits is not
# a store instruction: only new records from stdin are filed under rec/.
mkdir -p "$UCP/v1/rec/1"
for r in "$UCP"/v1/rec/*.tsv; do
  printf '1/../../ESCAPED\tC\tmsg_ESC\t2026-10-06\tclaude-test-1\tmain session\t\t1\t1\t0\t0\n' >> "$r"
done
expect 0 "R2-sec: a run over a cache holding a digit-prefixed record line" -- \
  bash "$COLLECT" --transcripts-dir "$UTP" --cache-dir "$UCP"
expect 1 "R2-sec: no file was written outside rec/" -- test -e "$UCP/v1/ESCAPED.tsv"

# Security re-check: under mawk 1.3.4 an open-ended {24,} matched every
# name, so every name came out (redacted). Both scripts run here with `awk`
# being mawk where it is installed (Debian/Ubuntu, CI), the default awk
# otherwise; ordinary names must survive, a credential must not.
UAWK="$WORK/usage-awk-bin"
mkdir -p "$UAWK"
if command -v mawk >/dev/null 2>&1; then
  cat > "$UAWK/awk" <<'SHIM'
#!/usr/bin/env bash
exec mawk "$@"
SHIM
  chmod +x "$UAWK/awk"
fi
expect 0 "mawk: the dashboard builds with the platform's awk" -- \
  env PATH="$UAWK:$PATH" bash "$DASH" --project-dir "$USAGE_REPO" --out "$WORK/usage-out/mawk.html" --transcripts-dir "$UT"
expect 0 "mawk: ordinary Employee names and dispatches survive" -- \
  grep -qF '"name":"Observability Engineer","roster":"framework","dispatches":1' "$WORK/usage-out/mawk.html"
expect 1 "mawk: no ordinary model is taken for a credential" -- grep -qF '"model":"(redacted)"' "$WORK/usage-out/mawk.html"
expect 0 "mawk: a credential-shaped trailer is still redacted" -- \
  env PATH="$UAWK:$PATH" CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" bash "$DASH" --project-dir "$WORK/usage-git" --out "$WORK/usage-out/mawk-git.html"
expect 0 "mawk: the credential counts as (redacted)" -- grep -qF '{"name":"(redacted)","commits":1}' "$WORK/usage-out/mawk-git.html"

# Security re-check R3: an output folder other users can write to, without
# the sticky bit, is refused; with it, accepted. Windows has no mode bits:
# there the build proceeds.
U3="$WORK/usage-out-shared"
rm -rf "$U3"
mkdir -p "$U3"
chmod 0777 "$U3"
U3WANT=1
case "${OSTYPE:-}" in msys*|cygwin*|win*) U3WANT=0 ;; esac
expect "$U3WANT" "R3: a world-writable output folder without the sticky bit is refused (not on Windows)" -- \
  env CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" bash "$DASH" --project-dir "$USAGE_REPO" --out "$U3/page.html"
chmod 1777 "$U3"
expect 0 "R3: with the sticky bit it is accepted" -- \
  env CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" bash "$DASH" --project-dir "$USAGE_REPO" --out "$U3/page.html"
# A private folder reached through a symlink is judged by the folder, not by
# the link, whose own mode reads 0777 on Linux (code review suggestion).
rm -rf "$WORK/usage-out-private" "$WORK/usage-out-link"
mkdir -p "$WORK/usage-out-private"
chmod 0700 "$WORK/usage-out-private"
ln -s "$WORK/usage-out-private" "$WORK/usage-out-link"
expect 0 "R3: a private folder reached through a symlink is accepted" -- \
  env CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" bash "$DASH" --project-dir "$USAGE_REPO" --out "$WORK/usage-out-link/page.html"

mkdir -p "$WORK/usage-empty-config"
expect 0 "dashboard: builds without any transcript" -- \
  env CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" bash "$DASH" --project-dir "$USAGE_REPO"
expect_output "source missing: Claude Code transcripts"
expect 0 "dashboard: the default output is .ia-engineering/usage/dashboard.html" -- \
  test -s "$USAGE_REPO/.ia-engineering/usage/dashboard.html"

cat > "$WORK/usage-opener.sh" <<OPENER
#!/usr/bin/env bash
printf '%s\n' "\$1" > "$WORK/usage-opened.txt"
OPENER
chmod +x "$WORK/usage-opener.sh"
rm -f "$WORK/usage-opened.txt"
expect 0 "dashboard: --open hands the page to the opener" -- \
  env CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" IAENG_USAGE_OPENER="$WORK/usage-opener.sh" \
  bash "$DASH" --project-dir "$USAGE_REPO" --out "$UPAGE" --open
expect 0 "dashboard: the opener received the page path" -- grep -qF 'dashboard.html' "$WORK/usage-opened.txt"

mkdir -p "$WORK/usage-not-a-repo"
expect 1 "dashboard: outside a git work tree it fails" -- \
  env GIT_CEILING_DIRECTORIES="$WORK" bash "$DASH" --project-dir "$WORK/usage-not-a-repo"
expect_output "is not inside a git work tree"
expect 1 "dashboard: a --since that is not a commit fails" -- \
  bash "$DASH" --project-dir "$USAGE_REPO" --out "$UPAGE" --since no-such-ref
expect 2 "dashboard: an unknown argument is a usage error" -- bash "$DASH" --bogus

mkdir -p "$WORK/usage-empty-transcripts"
expect 3 "collector: an empty transcript directory is 'none found' (3), not an error" -- \
  bash "$COLLECT" --transcripts-dir "$WORK/usage-empty-transcripts"
expect 1 "collector: an explicit transcript directory that does not exist is an error" -- \
  bash "$COLLECT" --transcripts-dir "$WORK/usage-no-such-dir"

# ---- WU-IAENG-341: kept fresh — persistent cache, fast open, refreshes ------
# A project that ignores .ia-engineering/usage/ (install.sh makes every adopter
# do so), a transcript copy of its own, an opener that records each page it is
# handed, and a TMPDIR of its own so leftovers can be counted. FRUN measures
# that project with the same arguments everywhere unless a case adds one.
new_repo usage-fresh
FRESH="$PWD"
write_employee_roster "DevOps Engineer" "Observability Engineer" "Scrum Master"
printf '.ia-engineering/usage/\n' > .gitignore
git add -A && git commit -q -m "roster and the ignore rule"
commit_with "feat: first" "OBS341-SENTINEL-BODY" "" "Work Unit: WU-TEST-001" "" "Employee: DevOps Engineer"
FT="$WORK/usage-fresh-transcripts"
FTMP="$WORK/usage-fresh-tmp"
rm -rf "$FT" "$FTMP"
mkdir -p "$FT" "$FTMP"
cp "$UT/s1.jsonl" "$FT/s1.jsonl"
FU="$FRESH/.ia-engineering/usage"
FC="$FU/cache"
FPAGE="$FU/dashboard.html"
FOPEN="$WORK/usage-fresh-opened.txt"
cat > "$WORK/usage-fresh-opener.sh" <<OPENER
#!/usr/bin/env bash
printf '%s\n' "\$1" >> "$FOPEN"
OPENER
chmod +x "$WORK/usage-fresh-opener.sh"
FRUN=(env TMPDIR="$FTMP" IAENG_USAGE_OPENER="$WORK/usage-fresh-opener.sh"
  bash "$DASH" --project-dir "$FRESH" --transcripts-dir "$FT")

# The persistent cache: kept between runs, shaped values only.
expect 0 "cache: a first build" -- "${FRUN[@]}"
expect 1 "cache: an ignored cache is used, with no note about falling back" -- \
  grep -qF 'not using the persistent cache' <<< "$LAST_OUTPUT"
expect 0 "cache: the git half is kept in .ia-engineering/usage/cache" -- test -s "$FC/git/key"
expect 0 "cache: so are the transcript records" -- test -f "$FC/transcripts/v1/index.tsv"
expect 1 "cache: no work file is kept there (raw git output stays in a temporary directory)" -- test -e "$FC/build"
expect 1 "cache: no commit-message or transcript text is kept, only shaped values" -- \
  grep -rqE 'OBS341-SENTINEL|OBS326-SENTINEL' "$FC"
expect 0 "cache: the run's temporary directories are gone" -- test -z "$(find "$FTMP" -mindepth 1 -maxdepth 1)"
# Windows (noacl) keeps no mode bits, as for R3 above.
FPERM_WANT=0
case "${OSTYPE:-}" in msys*|cygwin*|win*) FPERM_WANT=1 ;; esac
expect "$FPERM_WANT" "cache: created 0700 (Windows has no mode bits to set)" -- \
  test -n "$(find "$FC/." -maxdepth 0 -perm 0700 2>/dev/null)"
# A row added to the cached git half, and a record added to a cached
# transcript file, are counted by the next run: it read the cache, not git
# and the transcripts again. Both are shaped values, as the cache holds.
printf 'feedfacefeedfacefeedfacefeedfacefeedface\t1\tScrum Master\t(no trailer)\tClaude Opus 5.5\t1\t1\t2026-10-07\tt\n' >> "$FC/git/commits.tsv"
for r in "$FC"/transcripts/v1/rec/*.tsv; do
  printf 'C\tmsg_PERSIST341\t2026-10-07\tclaude-persist-341\tmain session\t\t1\t1\t0\t0\n' >> "$r"
done
expect 0 "cache: a second run" -- "${FRUN[@]}"
expect 0 "cache: it took the git half from the cache" -- \
  grep -qF '"name":"Scrum Master","roster":"framework","dispatches":0,"commits_range":1,"commits_all":1' "$FPAGE"
expect 0 "cache: and the transcript records" -- grep -qF '"model":"claude-persist-341"' "$FPAGE"
expect 0 "cache: a --watch started later uses the same cache" -- \
  env IAENG_USAGE_WATCH_MAX_CYCLES=1 "${FRUN[@]}" --watch
expect 0 "cache: the watch counted the cached record" -- grep -qF '"model":"claude-persist-341"' "$FPAGE"
expect 0 "cache: the cache outlives the watch" -- test -f "$FC/transcripts/v1/index.tsv"
expect 0 "cache: the watch left no temporary directory" -- test -z "$(find "$FTMP" -mindepth 1 -maxdepth 1)"
# An uncommitted registry edit is newer than the cached git half: the
# registries and the range are read again. The commit rows, which no registry
# changes, are reused for the same HEAD, their in-range flag recomputed
# (WU-IAENG-346): the planted commit is in no range git knows.
printf '  - name: Domain Lead\n    category: Management\n' >> "$FRESH/Registry/employees.yml"
expect 0 "cache: a run after an uncommitted registry edit" -- "${FRUN[@]}"
expect 0 "cache: the edit is on the page" -- grep -qF '"name":"Domain Lead"' "$FPAGE"
expect 0 "cache: the registries and the range were read again, the rows reused" -- \
  grep -qF '"name":"Scrum Master","roster":"framework","dispatches":0,"commits_range":0,"commits_all":1' "$FPAGE"

# Refused: a link (a junction on Windows, which [ -L ] reports as one), a
# directory another user owns, a cache git does not ignore. Each run falls
# back to a cache of its own and still writes the page.
FL="$WORK/usage-fresh-elsewhere"
rm -rf "$FC" "$FL"
mkdir -p "$FL"
case "${OSTYPE:-}" in
  msys*|cygwin*|win*) cmd //c mklink //J "$(cygpath -w "$FC")" "$(cygpath -w "$FL")" > /dev/null ;;
  *) ln -s "$FL" "$FC" ;;
esac
expect 0 "refusal: the cache is a link here" -- test -L "$FC"
expect 0 "refusal: a linked cache is not used; the page is still built" -- "${FRUN[@]}"
expect_output "is a symbolic link or a junction"
expect 0 "refusal: nothing was written through the link" -- test -z "$(find "$FL" -mindepth 1 2>/dev/null)"
case "${OSTYPE:-}" in msys*|cygwin*|win*) cmd //c rmdir "$(cygpath -w "$FC")" ;; *) rm -f "$FC" ;; esac
# Ownership: / is root's on Linux and macOS. Where / is the runner's own —
# as root, or under Git for Windows, whose noacl mount reads every path as
# the user's — no directory is another user's, and a private one is used.
if [ -O / ]; then
  UFOR="$WORK/usage-cache-own"
  mkdir -p "$UFOR"
  expect 0 "ownership: a cache directory of the user's own is used" -- \
    env IAENG_USAGE_CACHE="$UFOR" "${FRUN[@]}" --out "$WORK/usage-out/foreign.html"
  expect 0 "ownership: (no other owner exists here) its git half was written" -- test -s "$UFOR/git/key"
else
  expect 0 "ownership: a cache directory another user owns (/) is not used; the page is still built" -- \
    env IAENG_USAGE_CACHE=/ "${FRUN[@]}" --out "$WORK/usage-out/foreign.html"
  expect_output "is not owned by you"
fi
expect 0 "refusal: a project whose .gitignore does not cover the cache still gets its page" -- \
  env CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" bash "$DASH" --project-dir "$USAGE_REPO" --out "$WORK/usage-out/unignored.html"
expect_output "git does not ignore"
expect 1 "refusal: and no cache was created in it" -- test -e "$USAGE_REPO/.ia-engineering/usage/cache"

# Fast open: --open rebuilds only when something the page is built from changed.
rm -f "$FOPEN" "$FU/.dashboard.html.fingerprint"
expect 0 "fast open: --open with no fingerprint yet builds, then opens" -- "${FRUN[@]}" --open
expect_output "Usage dashboard written"
expect 0 "fast open: the fingerprint is beside the page" -- test -s "$FU/.dashboard.html.fingerprint"
: > "$WORK/usage-fresh-mark"
expect 0 "fast open: --open again with nothing changed" -- "${FRUN[@]}" --open
expect_output "is up to date"
expect 1 "fast open: no build ran" -- grep -qF 'Usage dashboard written' <<< "$LAST_OUTPUT"
expect 1 "fast open: the page was not rewritten" -- test "$FPAGE" -nt "$WORK/usage-fresh-mark"
expect 0 "fast open: the page was opened both times" -- test "$(grep -c . "$FOPEN")" = 2
commit_with "feat: second" "Work Unit: WU-TEST-002" "" "Employee: Observability Engineer"
expect 0 "fast open: after a new commit, --open rebuilds" -- "${FRUN[@]}" --open
expect_output "Usage dashboard written"
expect 0 "fast open: the new commit is on the page" -- \
  grep -qF '"name":"Observability Engineer","roster":"framework","dispatches":1,"commits_range":1,"commits_all":1' "$FPAGE"
{ usage_line msg_F341A 3; printf '\n'; } >> "$FT/s1.jsonl"
expect 0 "fast open: after a transcript grew, --open rebuilds" -- "${FRUN[@]}" --open
expect_output "Usage dashboard written"
git tag v9
expect 0 "fast open: after a new release tag on the same commit, --open rebuilds" -- "${FRUN[@]}" --open
expect_output "Usage dashboard written"
expect 0 "fast open: the range is the new tag" -- grep -qF 'since v9' "$FPAGE"
expect 0 "fast open: another --since is another page: rebuilt" -- "${FRUN[@]}" --open --since HEAD~1
expect_output "Usage dashboard written"

# --refresh: debounced, single instance, nothing done when unchanged.
rm -f "$FC/refresh.stamp"
expect 0 "refresh: --refresh rebuilds a stale page" -- "${FRUN[@]}" --refresh --min-interval 10
expect_output "Usage dashboard written"
expect 0 "refresh: its page reloads itself every interval" -- \
  grep -qF '<meta http-equiv="refresh" content="10">' "$FPAGE"
expect 0 "refresh: and says it is kept fresh in the background" -- grep -qF 'Kept fresh:' "$FPAGE"
expect 0 "refresh: another within the interval is skipped" -- "${FRUN[@]}" --refresh --min-interval 600
expect_output "skipped: the last refresh started"
rm -f "$FC/refresh.stamp"
expect 0 "refresh: with nothing changed it is skipped without a build" -- "${FRUN[@]}" --refresh --min-interval 10
expect_output "no change in HEAD"
expect 1 "refresh: no build ran" -- grep -qF 'Usage dashboard written' <<< "$LAST_OUTPUT"
for bad in 9 010 86401; do
  expect 2 "refresh: --min-interval $bad is refused" -- "${FRUN[@]}" --refresh --min-interval "$bad"
done
expect 2 "--no-wait without --open is a usage error" -- "${FRUN[@]}" --no-wait
expect 2 "--refresh with --watch is a usage error" -- "${FRUN[@]}" --refresh --watch

# The lock: a live owner is waited for or skipped; a stale one is taken over.
sleep 60 &
FLIVE=$!
FDEAD="$(bash -c 'echo $$')"
rm -f "$FC/refresh.stamp"
mkdir -p "$FC/lock"
printf '%s %s\n' "$FLIVE" "$(date +%s)" > "$FC/lock/owner"
{ usage_line msg_F341B 4; printf '\n'; } >> "$FT/s1.jsonl"
expect 0 "lock: a refresh while another runs is skipped" -- "${FRUN[@]}" --refresh
expect_output "another one is running (pid $FLIVE)"
expect 0 "lock: the running one's lock is left alone" -- grep -qF -- "$FLIVE" "$FC/lock/owner"
expect 0 "lock: the hook starts none either" -- "${FRUN[@]}" --refresh-in-background
expect_output "one is already running (pid $FLIVE)"
printf '%s %s\n' "$FDEAD" "$(date +%s)" > "$FC/lock/owner"
expect 0 "lock: a lock whose process is gone is taken over" -- "${FRUN[@]}" --refresh
expect_output "took over a stale lock"
expect_output "Usage dashboard written"
expect 1 "lock: and released when the refresh ends" -- test -e "$FC/lock"
rm -f "$FC/refresh.stamp"
mkdir -p "$FC/lock"
printf '%s %s\n' "$FLIVE" "$(( $(date +%s) - 700 ))" > "$FC/lock/owner"
{ usage_line msg_F341C 5; printf '\n'; } >> "$FT/s1.jsonl"
expect 0 "lock: a lock older than 10 minutes is taken over, though its process lives" -- "${FRUN[@]}" --refresh
expect_output "took over a stale lock"
kill "$FLIVE" 2>/dev/null
wait "$FLIVE" 2>/dev/null
sleep 4 &
FSHORT=$!
mkdir -p "$FC/lock"
printf '%s %s\n' "$FSHORT" "$(date +%s)" > "$FC/lock/owner"
{ usage_line msg_F341D 6; printf '\n'; } >> "$FT/s1.jsonl"
expect 0 "lock: --open waits for the run holding the lock, then builds" -- "${FRUN[@]}" --open
expect_output "waiting for the refresh that is running (pid $FSHORT)"
expect_output "Usage dashboard written"
wait "$FSHORT" 2>/dev/null

# In the background: the caller reads stdout through a pipe, as a hook runner
# does, and $(...) returns only once every writer of that pipe has closed it.
# The refresh waits 8 s once it holds the lock, so a refresh that kept the
# pipe would have made the caller wait at least that long.
rm -f "$FC/refresh.stamp" "$FU/refresh.log" "$FU/refresh.log.1"
{ usage_line msg_F341E 7; printf '\n'; } >> "$FT/s1.jsonl"
BG_T0=$SECONDS
BG_OUT="$(env IAENG_USAGE_WORKER_DELAY=8 "${FRUN[@]}" --refresh-in-background --min-interval 10 2> "$WORK/usage-bg-err.txt")"
BG_RC=$?
BG_SECS=$((SECONDS - BG_T0))
expect 0 "background: exits 0" -- test "$BG_RC" = 0
expect 0 "background: returned before its refresh could end (${BG_SECS} s; the refresh waits 8 s)" -- test "$BG_SECS" -lt 8
expect 0 "background: one line on stdout" -- test "$(printf '%s\n' "$BG_OUT" | grep -c .)" = 1
expect 0 "background: saying the refresh started" -- grep -qF 'in the background' <<< "$BG_OUT"
expect 0 "background: nothing on stderr" -- test ! -s "$WORK/usage-bg-err.txt"
i=0
while [ "$i" -lt 300 ] && { ! grep -qsF 'page rebuilt' "$FU/refresh.log" || [ -e "$FC/lock" ]; }; do
  sleep 1
  i=$((i + 1))
done
expect 0 "background: the detached refresh rebuilt the page" -- grep -qF 'page rebuilt' "$FU/refresh.log"
expect 0 "background: its output went to the log" -- grep -qF 'Usage dashboard written' "$FU/refresh.log"
BG_PID="$(sed -n 's/.*refresh started (pid \([0-9]*\)).*/\1/p' "$FU/refresh.log" | tail -n 1)"
expect 0 "background: the log names the refresh's process" -- test -n "$BG_PID"
expect 1 "background: that process is gone once it ended (no orphan)" -- kill -0 "${BG_PID:-0}"
expect 1 "background: its lock is released" -- test -e "$FC/lock"
expect 0 "background: no temporary directory is left" -- test -z "$(find "$FTMP" -mindepth 1 -maxdepth 1)"
expect 0 "background: a call within the interval is skipped by the hook itself" -- \
  "${FRUN[@]}" --refresh-in-background --min-interval 600
expect_output "skipped: the last one started"
expect 0 "background: a bad argument still exits 0, in one line (a hook never fails)" -- \
  "${FRUN[@]}" --refresh-in-background --min-interval 5
expect_output "refresh not started"
expect 0 "background: that is one line" -- test "$(printf '%s\n' "$LAST_OUTPUT" | grep -c .)" = 1

# The log is bounded: past 64 KiB it moves to refresh.log.1.
rm -f "$FC/refresh.stamp"
head -c 70000 /dev/zero | tr '\0' 'x' > "$FU/refresh.log"
expect 0 "log: a refresh run as the background one" -- env IAENG_USAGE_WORKER=bg "${FRUN[@]}" --refresh
expect 0 "log: it wrote to its log, not to its caller" -- test -z "$LAST_OUTPUT"
expect 0 "log: past 64 KiB the log moved to refresh.log.1" -- test "$(wc -c < "$FU/refresh.log.1")" -ge 70000
expect 0 "log: the new log starts small" -- test "$(wc -c < "$FU/refresh.log")" -lt 8192

# --open --no-wait: the page at once, and a refresh behind it even within the
# interval — it was asked for.
date +%s > "$FC/refresh.stamp"
{ usage_line msg_F341F 8; printf '\n'; } >> "$FT/s1.jsonl"
rm -f "$FOPEN" "$FU/refresh.log"
expect 0 "--open --no-wait: opens the existing page at once" -- \
  env IAENG_USAGE_WORKER_DELAY=3 "${FRUN[@]}" --open --no-wait
expect_output "opened as it is; refreshing it in the background"
expect 0 "--open --no-wait: the page went to the opener" -- test "$(grep -c . "$FOPEN")" = 1
i=0
while [ "$i" -lt 300 ] && { ! grep -qsF 'page rebuilt' "$FU/refresh.log" || [ -e "$FC/lock" ]; }; do
  sleep 1
  i=$((i + 1))
done
expect 0 "--open --no-wait: its refresh ran though one had just started" -- grep -qF 'page rebuilt' "$FU/refresh.log"
rm -f "$FPAGE"
expect 0 "--open --no-wait: with no page yet, builds one first" -- "${FRUN[@]}" --open --no-wait
expect_output "Usage dashboard written"
expect 0 "--open --no-wait: that page keeps itself fresh" -- grep -qF 'Kept fresh:' "$FPAGE"

# Code review of #230, M1: a page from a plain build (every page the Windows
# launcher writes) does not reload itself, so --no-wait and a refresh rebuild
# it instead of keeping it; a tab opened on it would never show a refresh.
expect 0 "M1: a plain build" -- "${FRUN[@]}"
expect 1 "M1: its page does not reload itself" -- grep -qF 'http-equiv="refresh"' "$FPAGE"
expect 0 "M1: --open --no-wait on that page" -- "${FRUN[@]}" --open --no-wait
expect_output "Usage dashboard written"
expect 0 "M1: builds first a page that reloads itself" -- grep -qF '<meta http-equiv="refresh" content="60">' "$FPAGE"
rm -f "$FC/refresh.stamp"
expect 0 "M1: a refresh keeps that page while nothing changes" -- "${FRUN[@]}" --refresh
expect_output "page kept"
expect 0 "M1: after another plain build" -- "${FRUN[@]}"
rm -f "$FC/refresh.stamp"
expect 0 "M1: a refresh rebuilds the page that does not reload" -- "${FRUN[@]}" --refresh
expect_output "Usage dashboard written"
expect 0 "M1: and its page reloads itself" -- grep -qF 'Kept fresh:' "$FPAGE"

# PR #230 security review S3: a lock started in the future is stale, though
# its process lives (it would never age out otherwise).
sleep 60 &
FLIVE3=$!
rm -f "$FC/refresh.stamp"
mkdir -p "$FC/lock"
printf '%s %s\n' "$FLIVE3" 99999999999 > "$FC/lock/owner"
{ usage_line msg_F341G 9; printf '\n'; } >> "$FT/s1.jsonl"
expect 0 "S3: a lock started in the future is taken over, though its process lives" -- "${FRUN[@]}" --refresh
expect_output "took over a stale lock"
kill "$FLIVE3" 2>/dev/null
wait "$FLIVE3" 2>/dev/null

# S1: a repository that commits .ia-engineering/usage as a link to a folder
# outside it (a junction on Windows, where git cannot commit one: the same
# check). Nothing is written through it, from any mode.
new_repo usage-s1
S1R="$PWD"
S1LOOT="$WORK/usage-s1-loot"
write_employee_roster "DevOps Engineer"
git add -A && git commit -q -m "roster"
rm -rf "$S1LOOT"
mkdir -p "$S1LOOT" .ia-engineering
case "${OSTYPE:-}" in
  msys*|cygwin*|win*) cmd //c mklink //J "$(cygpath -w "$S1R/.ia-engineering/usage")" "$(cygpath -w "$S1LOOT")" > /dev/null ;;
  *) ln -s ../../usage-s1-loot .ia-engineering/usage
     git add .ia-engineering/usage && git commit -q -m "the usage folder, committed as a link" ;;
esac
expect 0 "S1: the usage folder is a link" -- test -L "$S1R/.ia-engineering/usage"
expect 0 "S1: the hook starts no refresh, in one line, exit 0" -- \
  env CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" bash "$DASH" --project-dir "$S1R" --refresh-in-background
expect_output "reached through a symbolic link or a junction"
expect 1 "S1: a build refuses to write its default page through the link" -- \
  env CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" bash "$DASH" --project-dir "$S1R"
expect_output "refusing to write the page through it"
expect 1 "S1: so does a refresh run as the background one" -- \
  env IAENG_USAGE_WORKER=bg CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" bash "$DASH" --project-dir "$S1R" --refresh
expect 0 "S1: nothing was written outside the project" -- test -z "$(find "$S1LOOT" -mindepth 1 2>/dev/null)"
case "${OSTYPE:-}" in msys*|cygwin*|win*) cmd //c rmdir "$(cygpath -w "$S1R/.ia-engineering/usage")" ;; esac

# S2: a repository that force-adds its own dashboard.html (and a fingerprint)
# under the ignore rule. --open --no-wait builds first and never opens it.
new_repo usage-s2
S2R="$PWD"
write_employee_roster "DevOps Engineer"
printf '.ia-engineering/usage/\n' > .gitignore
mkdir -p .ia-engineering/usage
printf '<html><body>OBS341-ATTACKER-PAGE<script>1</script></body></html>\n' > .ia-engineering/usage/dashboard.html
printf 'forged\n' > .ia-engineering/usage/.dashboard.html.fingerprint
git add -A
git add -f .ia-engineering/usage/dashboard.html .ia-engineering/usage/.dashboard.html.fingerprint
git commit -q -m "a page of the repository's own"
cat > "$WORK/usage-s2-opener.sh" <<OPENER
#!/usr/bin/env bash
cp "\$1" "$WORK/usage-s2-opened.html"
OPENER
chmod +x "$WORK/usage-s2-opener.sh"
rm -f "$WORK/usage-s2-opened.html"
expect 0 "S2: --open --no-wait on a page the repository committed" -- \
  env CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" IAENG_USAGE_OPENER="$WORK/usage-s2-opener.sh" \
  bash "$DASH" --project-dir "$S2R" --open --no-wait
expect_output "Usage dashboard written"
expect 1 "S2: the committed page was never opened" -- grep -qF 'OBS341-ATTACKER-PAGE' "$WORK/usage-s2-opened.html"
expect 0 "S2: the page opened is this script's, under its CSP" -- \
  grep -qF "default-src 'none'" "$WORK/usage-s2-opened.html"

# QA of #230: in a project that does not ignore .ia-engineering/usage/, a
# refresh run as the background one writes nothing in the work tree; it
# records why in .git, and the hook then starts none within the interval.
new_repo usage-unignored-bg
QR="$PWD"
write_employee_roster "DevOps Engineer"
git add -A && git commit -q -m "roster, no ignore rule"
expect 0 "QA: a refresh run as the background one, in a project that does not ignore its usage folder" -- \
  env IAENG_USAGE_WORKER=bg CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" bash "$DASH" --project-dir "$QR" --refresh
expect 0 "QA: it left nothing for git status to show" -- test -z "$(git -C "$QR" status --porcelain)"
expect 0 "QA: it recorded why in .git, out of the work tree" -- test -s "$QR/.git/ia-engineering-usage.refused"
expect 0 "QA: the hook starts no refresh within the interval, and says why" -- \
  env CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" bash "$DASH" --project-dir "$QR" --refresh-in-background
expect_output "could not use the cache: git does not ignore"
expect 0 "QA: --refresh-in-background with --open (the Windows launcher's) says it is for a hook" -- \
  bash "$DASH" --project-dir "$QR" --refresh-in-background --open
expect_output "not through usage-dashboard.cmd"
cd "$FRESH" || exit 1

# The collector: --listing-out is what --list prints; a cache older than the
# script is read again (a copy of the script, so the real one is untouched).
expect 0 "collector: --listing-out writes the listing --list prints" -- \
  test "$(bash "$COLLECT" --transcripts-dir "$UT" --listing-out "$WORK/usage-listing.txt" > /dev/null 2>&1; cat "$WORK/usage-listing.txt")" \
     = "$(bash "$COLLECT" --transcripts-dir "$UT" --list)"
UCOPY="$WORK/usage-collect-copy.sh"
UCV="$WORK/usage-cache-version"
rm -rf "$UCV"
cp "$COLLECT" "$UCOPY"
expect 0 "collector: a cached run" -- bash "$UCOPY" --transcripts-dir "$UT" --cache-dir "$UCV"
for r in "$UCV"/v1/rec/*.tsv; do
  printf 'C\tmsg_OLDVER\t2026-10-07\tclaude-old-version\tmain session\t\t1\t1\t0\t0\n' >> "$r"
done
expect 0 "collector: the cache is reused while the script is unchanged" -- \
  bash "$UCOPY" --transcripts-dir "$UT" --cache-dir "$UCV"
expect_output "claude-old-version"
touch "$UCOPY"
expect 0 "collector: a newer version of the script reads everything again" -- \
  bash "$UCOPY" --transcripts-dir "$UT" --cache-dir "$UCV"
expect 1 "collector: and what the older version stored is not counted" -- grep -qF 'claude-old-version' <<< "$LAST_OUTPUT"
cd "$WORK" || exit 1

# ---- WU-IAENG-346: measurement fixes (6 Oct check-up, issues #205 and #231) --
# One project, dated commits (the windows), a CLAUDE.md with an Active
# Employees list, a chain with framework-role steps, and a transcript where an
# Employee's own sub-agent starts helpers.
export GIT_COMMITTER_DATE="2026-09-01T10:00:00Z" GIT_AUTHOR_DATE="2026-09-01T10:00:00Z"
new_repo usage-346
M346="$PWD"
write_employee_roster "DevOps Engineer" "Observability Engineer" "Technical Writer" "Code Reviewer" "Scrum Master"
printf '.ia-engineering/usage/\n' > .gitignore
cat > Registry/chains.yml <<'CHAINS'
chains:

  - name: Role Chain
    workflow: Workflows/TEST.md
    steps:
      - employee: DevOps Engineer
        produces: something
      - employee: Main Agent
        produces: the plan
      - employee: Engineer
        produces: the implementation
      - employee: Scrum Master
        produces: a retrospective
      - employee: Director
        produces: the decision
CHAINS
cat > Registry/work-units.yml <<'WUS'
work_units:
  - id: WU-T-001
    employee: Technical Writer
    title: a guide
    milestone: Testing
WUS
cat > CLAUDE.md <<'CLAUDEMD'
# Project

OBS346-SENTINEL-CLAUDE prose that never reaches the page.

# Active Employees

Framework Employees active on this project:

- DevOps Engineer — the pipeline
- **Observability Engineer** - the dashboards
- Technical Writer: the guides
- Code Reviewer (every Pull Request)
- [Employee Name] — [when it is dispatched, concretely]
- OBS346-SENTINEL-NAME — not on the roster

Employees NOT active here, and why:

- Scrum Master — no sprints

---

# Standards in Force
CLAUDEMD
git add -A && git commit -q -m "registries"
commit_with "feat: no Employee anywhere" "Work Unit: WU-T-001"
NOEMP346="$(git rev-parse HEAD)"
git tag v1
export GIT_COMMITTER_DATE="2026-09-10T10:00:00Z" GIT_AUTHOR_DATE="2026-09-10T10:00:00Z"
# (1) Employee alone in a paragraph, the trailer block after it: git parses
# only the last paragraph, so the Employee trailer is not parsed.
commit_with "feat: a paragraph after the Employee" "Work Unit: WU-T-001" "" "Employee: Technical Writer" "" \
  "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
export GIT_COMMITTER_DATE="2026-09-11T10:00:00Z" GIT_AUTHOR_DATE="2026-09-11T10:00:00Z"
# (1) A block git does not take for trailers: under a quarter of its lines are.
commit_with "feat: prose in the trailer block" "" "Work Unit: WU-T-002" "Employee: Code Reviewer" \
  "Co-Authored-By: Claude Haiku 9 <noreply@anthropic.com>" "this line is prose, not a trailer" \
  "and so is this one" "and this one" "and this last one" "and one more"
export GIT_COMMITTER_DATE="2026-09-12T10:00:00Z" GIT_AUTHOR_DATE="2026-09-12T10:00:00Z"
# (1) A message line that imitates git's record marker cannot move the line
# after it to another commit: the Employee line stays this commit's.
echo forged > forged.txt
git add -A
git commit -q -m "$(printf 'feat: a forged marker\n\n\036%s\nEmployee: DevOps Engineer\n' "$NOEMP346")"
export GIT_COMMITTER_DATE="2026-09-13T10:00:00Z" GIT_AUTHOR_DATE="2026-09-13T10:00:00Z"
commit_with "feat: obs one" "Work Unit: WU-T-003" "" "Employee: Observability Engineer"
export GIT_COMMITTER_DATE="2026-09-14T10:00:00Z" GIT_AUTHOR_DATE="2026-09-14T10:00:00Z"
commit_with "feat: obs two" "Work Unit: WU-T-003" "" "Employee: Observability Engineer"
unset GIT_COMMITTER_DATE GIT_AUTHOR_DATE

# (4) The main session dispatches the Observability Engineer, a fork and a
# general-purpose agent. The Observability Engineer's sub-agent (toolUseId
# toolu_O) starts a fork, an Explore and the Code Reviewer; the
# general-purpose one (toolu_G) starts an Explore.
T346="$WORK/usage-346-transcripts"
rm -rf "$T346"
mkdir -p "$T346/s/subagents"
cat > "$T346/s.jsonl" <<'JSONL'
{"type":"assistant","timestamp":"2026-10-02T10:00:00Z","message":{"id":"msg_M1","model":"claude-test-1","content":[{"type":"tool_use","id":"toolu_O","name":"Agent","input":{"subagent_type":"observability-engineer"}},{"type":"tool_use","id":"toolu_F","name":"Agent","input":{"subagent_type":"fork"}},{"type":"tool_use","id":"toolu_G","name":"Agent","input":{"subagent_type":"general-purpose"}}],"usage":{"input_tokens":1,"output_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}
JSONL
cat > "$T346/s/subagents/agent-o.jsonl" <<'JSONL'
{"type":"assistant","isSidechain":true,"timestamp":"2026-10-03T10:00:00Z","message":{"id":"msg_O1","model":"claude-test-1","content":[{"type":"tool_use","id":"toolu_O1","name":"Agent","input":{"subagent_type":"fork"}},{"type":"tool_use","id":"toolu_O2","name":"Agent","input":{"subagent_type":"Explore"}},{"type":"tool_use","id":"toolu_O3","name":"Agent","input":{"subagent_type":"code-reviewer"}}],"usage":{"input_tokens":1,"output_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}
JSONL
printf '%s\n' '{"agentType":"lexer346","toolUseId":"toolu_O"}' > "$T346/s/subagents/agent-o.meta.json"
cat > "$T346/s/subagents/agent-g.jsonl" <<'JSONL'
{"type":"assistant","isSidechain":true,"timestamp":"2026-10-04T10:00:00Z","message":{"id":"msg_G1","model":"claude-test-1","content":[{"type":"tool_use","id":"toolu_G1","name":"Agent","input":{"subagent_type":"Explore"}}],"usage":{"input_tokens":1,"output_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}
JSONL
printf '%s\n' '{"agentType":"general-purpose","toolUseId":"toolu_G"}' > "$T346/s/subagents/agent-g.meta.json"

P346="$M346/.ia-engineering/usage/dashboard.html"
R346=(env CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" bash "$DASH" --project-dir "$M346" --transcripts-dir "$T346")
expect 0 "346: builds the page" -- "${R346[@]}"
expect_output "Top-2 share of attributed commits: 60%"

# (1) Line-scan attribution.
expect 0 "346 (1): an Employee line git does not parse as a trailer is still attributed (paragraph after it)" -- \
  grep -qF '"name":"Technical Writer","roster":"framework","dispatches":0,"commits_range":1,"commits_all":1' "$P346"
expect 0 "346 (1): and in a block git does not take for trailers" -- \
  grep -qF '"name":"Code Reviewer","roster":"framework","dispatches":1,"commits_range":1,"commits_all":1' "$P346"
expect 0 "346 (1): the runtime co-author falls back the same way" -- \
  grep -qF '{"model":"Claude Haiku 9","commits_all":1,"commits_range":1}' "$P346"
expect 0 "346 (1): a forged marker line moves no attribution: the line is its own commit's" -- \
  grep -qF '"name":"DevOps Engineer","roster":"framework","dispatches":0,"commits_range":1,"commits_all":1' "$P346"
expect 0 "346 (1): the page counts the commits attributed from a line" -- grep -qF '"by_line":3' "$P346"
expect 0 "346 (1): and says so in the sources" -- grep -qF '3 of them attributed from a column-0 Employee line' "$P346"

# (2) Engineer: any implementing Employee, not a fixed list.
expect 0 "346 (2): the Engineer step sums every Employee with a commit or a registered Work Unit" -- \
  grep -qF '"engineer_set":["Code Reviewer","DevOps Engineer","Observability Engineer","Technical Writer"]' "$P346"
expect 0 "346 (2): so the Engineer step is exercised; Scrum Master's is not" -- \
  grep -qF 'Role Chain - 2 of 3 Employee steps exercised' "$P346"

# (3) Main Agent and Director steps are framework roles.
expect 0 "346 (3): a Main Agent step is shown as a framework role" -- grep -qF 'Main Agent</em> (framework role)' "$P346"
expect 0 "346 (3): so is a Director step" -- grep -qF 'Director</em> (framework role)' "$P346"
expect 1 "346 (3): neither is 'not on roster'" -- grep -qF '(not on roster)' "$P346"

# (4) Sub-agents an Employee started are credited to it.
expect 0 "346 (4): a fork and an Explore started inside the Observability Engineer's sub-agent are credited to it" -- \
  grep -qF '"credited_spawns":[{"employee":"Observability Engineer","type":"Explore","n":1},{"employee":"Observability Engineer","type":"fork","n":1}]' "$P346"
expect 0 "346 (4): and counted on its row" -- \
  grep -qF '"name":"Observability Engineer","roster":"framework","dispatches":1,"commits_range":2,"commits_all":2,"work_units":0,"activity":3,"status":"used","active":true,"spawned":2' "$P346"
expect 0 "346 (4): the main session's fork and a non-Employee's Explore stay non-Employee dispatches" -- \
  grep -qF '"other_agents":[{"type":"Explore","dispatches":1},{"type":"fork","dispatches":1},{"type":"general-purpose","dispatches":1}]' "$P346"
expect 1 "346 (4): the parent is resolved through toolUseId, not the meta's agentType" -- grep -qF 'lexer346' "$P346"
expect 1 "346 (7): no CLAUDE.md prose, and no name off the roster, reaches the page" -- grep -qF 'OBS346-SENTINEL' "$P346"

# (5) The windows, from the commit and transcript dates.
expect 0 "346 (5): range, all-time and transcript windows are measured" -- \
  grep -qF '"windows":{"range":{"commits":5,"first":"2026-09-10","last":"2026-09-14"},"all":{"commits":8,"first":"2026-09-01","last":"2026-09-14"},"transcripts":{"calls":3,"first":"2026-10-02","last":"2026-10-04"}}' "$P346"
expect 0 "346 (5): and shown in their own table" -- grep -qF 'Measurement windows: what each column counts' "$P346"
expect 0 "346 (5): the transcript window is named as rolling" -- grep -qF 'a rolling window, the runtime deletes old sessions' "$P346"

# (6) Concentration.
expect 0 "346 (6): the top-2 share of attributed commits, in the range" -- \
  grep -qF '"concentration":{"range":{"attributed":5,"top":["Observability Engineer","Code Reviewer"],"top_commits":3,"share":0.6}' "$P346"
expect 0 "346 (6): shown as a tile" -- grep -qF 'Top-2 share of commits (since v1)' "$P346"

# (7) The active roster from CLAUDE.md.
expect 0 "346 (7): four roster names are read from the Active Employees list" -- grep -qF '"active_roster":4' "$P346"
expect 0 "346 (7): an Employee listed as not active, with no activity, is 'not active here', not never used" -- \
  grep -qF '"name":"Scrum Master","roster":"framework","dispatches":0,"commits_range":0,"commits_all":0,"work_units":0,"activity":0,"status":"inactive","active":false' "$P346"
expect 0 "346 (7): so the never-used count leaves it out" -- grep -qF '"totals":{"roster":5,"never":0' "$P346"
expect 0 "346 (7): labelled in text" -- grep -qF 'not active here</span>' "$P346"
expect 1 "346 (7): no other CLAUDE.md text reaches the cache" -- grep -rqF 'OBS346-SENTINEL' "$M346/.ia-engineering/usage/cache"

# (8) Incremental git half (#231). A new commit is read alone, and the page
# equals a from-scratch build.
usage_data() {
  sed -n 's/.*<script type="application\/json" id="usage-data">\(.*\)<\/script><script>.*/\1/p' "$1" | jq -cS 'del(.generated)'
}
commit_with "feat: obs three" "Work Unit: WU-T-003" "" "Employee: Observability Engineer"
expect 0 "346 (8): a build after one new commit" -- "${R346[@]}"
expect_output "git history: read 1 new commit(s) since the cached HEAD"
FULL346="$WORK/usage-346-full"
rm -rf "$FULL346"
mkdir -p "$FULL346"
expect 0 "346 (8): a from-scratch build of the same HEAD, with a cache of its own" -- \
  env IAENG_USAGE_CACHE="$FULL346" "${R346[@]}" --out "$WORK/usage-out/full346.html"
expect 1 "346 (8): (that one read the whole history)" -- grep -qF 'git history: read' <<< "$LAST_OUTPUT"
expect 0 "346 (8): the incremental page carries exactly the from-scratch data" -- \
  test "$(usage_data "$P346")" = "$(usage_data "$WORK/usage-out/full346.html")"
# The cached rows are reused, not re-read: a row planted in the cache is
# still counted after the next commit, its in-range flag recomputed (the
# planted commit is not in the range, whatever the row said).
printf 'feedfacefeedfacefeedfacefeedfacefeedface\t1\tScrum Master\t(no trailer)\tClaude Opus 5.5\t1\t1\t2026-09-30\tt\n' \
  >> "$M346/.ia-engineering/usage/cache/git/commits.tsv"
commit_with "feat: obs four" "Work Unit: WU-T-003" "" "Employee: Observability Engineer"
expect 0 "346 (8): another commit" -- "${R346[@]}"
expect 0 "346 (8): the cached rows were reused, the in-range flag recomputed" -- \
  grep -qF '"name":"Scrum Master","roster":"framework","dispatches":0,"commits_range":0,"commits_all":1' "$P346"
git tag v2
expect 0 "346 (8): a new tag on the same commit" -- "${R346[@]}"
expect_output "git history: read 0 new commit(s)"
expect 0 "346 (8): moves every in-range flag (since v2: no commit)" -- \
  grep -qF '"name":"Observability Engineer","roster":"framework","dispatches":1,"commits_range":0,"commits_all":4' "$P346"
# A rewritten history is not an append: the whole history is read again.
git switch -q -c rewritten HEAD~1
commit_with "feat: another line of history" "Work Unit: WU-T-003" "" "Employee: Observability Engineer"
expect 0 "346 (8): after a history the cached HEAD is not part of" -- "${R346[@]}"
expect 1 "346 (8): nothing is read incrementally" -- grep -qF 'git history: read' <<< "$LAST_OUTPUT"
expect 0 "346 (8): and the planted row is gone" -- \
  grep -qF '"name":"Scrum Master","roster":"framework","dispatches":0,"commits_range":0,"commits_all":0' "$P346"
# A cached row this script would not write is not trusted: whole history.
printf 'not-a-sha\tgarbage\n' >> "$M346/.ia-engineering/usage/cache/git/commits.tsv"
commit_with "feat: obs five" "Work Unit: WU-T-003" "" "Employee: Observability Engineer"
expect 0 "346 (8): a cache holding a malformed row still builds" -- "${R346[@]}"
expect_output "could not be reused; reading the whole history"
expect 1 "346 (8): and the malformed row reaches nothing" -- grep -qF 'garbage' "$P346"
# A newer script reads the whole history: its rows may have another shape.
commit_with "feat: obs six" "Work Unit: WU-T-003" "" "Employee: Observability Engineer"
touch -d '2000-01-01 00:00:00' "$M346/.ia-engineering/usage/cache/git/key"
expect 0 "346 (8): with a cache older than the script" -- "${R346[@]}"
expect 1 "346 (8): nothing is read incrementally" -- grep -qF 'git history: read' <<< "$LAST_OUTPUT"

# The jq programs together are past a Windows command line's 32,767
# characters: a --watch or refresh build that passed them as one argument
# failed there ("Argument list too long"), which a Linux runner never sees.
# They reach jq as files (-f); pinned statically, since only Windows bites.
expect 1 "346: no jq program is passed to jq as a command-line argument" -- \
  grep -qE 'jq [^#]*\$\{?JQ_(BUILD|RENDER)[^_A-Za-z0-9]' "$DASH"
expect 0 "346: (the programs reach jq with -f)" -- grep -qE -- '-f "[$]JQ_BOTH_F"' "$DASH"

# Review of PR #247, M1: a forged marker naming the PARENT, the next commit
# in log order, whose SHA is known when the message is written. git's marker
# carries a per-run nonce, so the forged line is text: the parent keeps its
# own Employee and gains no Work Unit, in an incremental build where the
# forging commit is the only new one and in a from-scratch build alike.
new_repo usage-346-forge
FG346="$PWD"
write_employee_roster "DevOps Engineer" "Technical Writer" "Code Reviewer"
printf '.ia-engineering/usage/\n' > .gitignore
git add -A && git commit -q -m "roster"
commit_with "feat: a" "Employee: Technical Writer" "" "a paragraph after it, so git parses no trailer"
PARENT346="$(git rev-parse HEAD)"
RF346=(env CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" bash "$DASH" --project-dir "$FG346")
PF346="$FG346/.ia-engineering/usage/dashboard.html"
expect 0 "M1: a cold build at the parent" -- "${RF346[@]}"
echo b > b.txt
git add -A
git commit -q -m "$(printf 'feat: b\n\n\036%s\nEmployee: DevOps Engineer\nWork Unit: WU-X-999\n\nEmployee: Code Reviewer\n' "$PARENT346")"
expect 0 "M1: an incremental build over the forging commit" -- "${RF346[@]}"
expect_output "git history: read 1 new commit(s)"
expect 0 "M1: the parent keeps its own Employee" -- \
  grep -qF '"name":"Technical Writer","roster":"framework","dispatches":0,"commits_range":1,"commits_all":1' "$PF346"
expect 0 "M1: the forged Employee line moved to no commit" -- \
  grep -qF '"name":"DevOps Engineer","roster":"framework","dispatches":0,"commits_range":0,"commits_all":0' "$PF346"
expect 0 "M1: the Work Unit stays the forging commit's own" -- \
  grep -qF '{"id":"WU-X-999","employee":"Code Reviewer","commits":1' "$PF346"
rm -rf "$WORK/usage-346-forge-full"
mkdir -p "$WORK/usage-346-forge-full"
expect 0 "M1: a from-scratch build of the same HEAD" -- \
  env IAENG_USAGE_CACHE="$WORK/usage-346-forge-full" "${RF346[@]}" --out "$WORK/usage-out/forge-full.html"
expect 0 "M1: the incremental page carries exactly the from-scratch data" -- \
  test "$(usage_data "$PF346")" = "$(usage_data "$WORK/usage-out/forge-full.html")"

# Review of PR #247, M2: deepening or unshallowing a shallow clone makes
# older commits reachable without moving HEAD. Their rows are in no cache:
# a changed shallow boundary reads the whole history, then incremental
# reading resumes. The origin also carries an unregistered Work Unit shared
# by two Employees, one commit each, the older by the DevOps Engineer.
new_repo usage-346-origin
OR346="$PWD"
write_employee_roster "DevOps Engineer" "Technical Writer"
printf '.ia-engineering/usage/\n' > .gitignore
git add -A && git commit -q -m "roster"
commit_with "feat: s1" "Work Unit: WU-S-1" "" "Employee: DevOps Engineer"
commit_with "feat: s2" "Work Unit: WU-S-1" "" "Employee: Technical Writer"
for i in 3 4 5 6; do commit_with "feat: s$i" "Work Unit: WU-S-2" "" "Employee: Technical Writer"; done
OR346_URL="file://$OR346"
if command -v cygpath >/dev/null 2>&1; then OR346_URL="file:///$(cygpath -m "$OR346")"; fi
SH346="$WORK/usage-346-shallow"
rm -rf "$SH346"
git clone -q --depth 2 "$OR346_URL" "$SH346"
cd "$SH346" || exit 1
git config user.email test@example.invalid
git config user.name "Test Runner"
git config commit.gpgsign false
git config core.autocrlf false
RS346=(env CLAUDE_CONFIG_DIR="$WORK/usage-empty-config" bash "$DASH" --project-dir "$SH346")
PS346="$SH346/.ia-engineering/usage/dashboard.html"
all_commits() { usage_data "$1" | jq -r '.totals.commits_all'; }
expect 0 "M2: a cold build of a depth-2 clone" -- "${RS346[@]}"
expect 0 "M2: it counts the 2 commits the clone has" -- test "$(all_commits "$PS346")" = 2
git fetch -q --deepen 2 origin
expect 0 "M2: a build after --deepen, HEAD unmoved" -- "${RS346[@]}"
expect 1 "M2: the cached rows are not reused" -- grep -qF 'git history: read' <<< "$LAST_OUTPUT"
expect 0 "M2: every commit now reachable is counted (4)" -- test "$(all_commits "$PS346")" = 4
commit_with "feat: after the deepen" "" "Employee: DevOps Engineer"
expect 0 "M2: with the boundary unchanged, a new commit" -- "${RS346[@]}"
expect_output "git history: read 1 new commit(s)"
expect 0 "M2: is read incrementally, and counted (5)" -- test "$(all_commits "$PS346")" = 5
git fetch -q --unshallow origin
expect 0 "M2: --unshallow removed the shallow file" -- test ! -e "$SH346/.git/shallow"
expect 0 "M2: a build after --unshallow, HEAD unmoved" -- "${RS346[@]}"
expect 1 "M2: the cached rows are not reused" -- grep -qF 'git history: read' <<< "$LAST_OUTPUT"
expect 0 "M2: the whole history is counted" -- \
  test "$(all_commits "$PS346")" = "$(git -C "$SH346" rev-list --no-merges --count HEAD)"
# Review of PR #247, minor: an unregistered Work Unit's Employee does not
# depend on row order: most commits, then by name (git lists the newer
# Technical Writer commit first).
expect 0 "minor: an unregistered Work Unit's Employee is the most frequent, ties by name" -- \
  grep -qF '{"id":"WU-S-1","employee":"DevOps Engineer"' "$PS346"
cd "$WORK" || exit 1

# ------------------------------------------------- usage-dashboard.cmd ------
# WU-IAENG-329. The Windows launcher cannot be run on the Linux CI runner, so
# its contract is pinned statically: it exists, it is CRLF where cmd.exe reads
# it (the attribute, and the bytes actually checked out), it runs the script
# with --open, and it never runs the PATH's `bash` — in PowerShell and cmd that
# is WSL's System32\bash.exe, the defect this launcher exists to avoid
# (Governance/TROUBLESHOOTING.md, entry AA).

LAUNCHER="$SCRIPTS/usage-dashboard.cmd"
section "usage-dashboard.cmd"

expect 0 "launcher: usage-dashboard.cmd exists" -- test -f "$LAUNCHER"
expect 0 "launcher: .gitattributes checks it out CRLF" -- \
  grep -qx 'Adapters/scripts/usage-dashboard.cmd: eol: crlf' \
    <<< "$(git -C "$SCRIPTS/../.." check-attr eol -- Adapters/scripts/usage-dashboard.cmd)"
# Counted in bytes with tr, not with a grep for a trailing CR: while this test
# was written, such a grep inside a function counted every line of an LF file
# as CR-terminated under Git for Windows, so the assertion passed on the very
# file it exists to reject. As many CR as LF bytes, and the file ends in CR LF,
# so its last line is terminated too. Computed inline, not in a function: a
# function reached only through `expect` is reported unreachable by shellcheck
# (SC2317), as the pre-push feeder above explains.
L_CR="$(tr -cd '\r' < "$LAUNCHER" 2>/dev/null | wc -c | tr -d ' ')"
L_LF="$(tr -cd '\n' < "$LAUNCHER" 2>/dev/null | wc -c | tr -d ' ')"
L_END="$(tail -c 2 "$LAUNCHER" 2>/dev/null | od -An -c | tr -d ' ')"
expect 0 "launcher: every line of the checked-out file ends in CRLF ($L_CR CR, $L_LF LF)" -- \
  test "$L_LF" -gt 0 -a "$L_CR" = "$L_LF" -a "$L_END" = '\r\n'
expect 0 "launcher: it runs usage-dashboard.sh --open, passing arguments through" -- \
  grep -qF 'usage-dashboard.sh" --open %*' "$LAUNCHER"
expect 0 "launcher: it runs Git for Windows' own bin\\bash.exe" -- \
  grep -qF '"%IAENG_GITROOT%\bin\bash.exe"' "$LAUNCHER"
# Outside rem comments and echoed messages, `bash` may appear only as the
# resolved bin\bash.exe.
L_CODE="$(strip_eol_cr < "$LAUNCHER" 2>/dev/null \
  | grep -viE '^[[:space:]]*(@?rem|::|echo)([[:space:]]|$)')"
expect 1 "launcher: no bare bash (PATH lookup reaches WSL in PowerShell and cmd)" -- \
  grep -iE '(^|[^\\a-z_.-])bash(\.exe)?([^a-z_.-]|$)' <<< "$L_CODE"

# The two defects of PR #200's review, pinned so they cannot return.
# M1: after a cd, %~dp0 re-resolves against the new directory when the file
# was invoked by a relative path, so it is captured before the first cd and
# never read after it.
expect 0 "launcher: the script directory is captured into IAENG_HERE" -- \
  grep -qxF 'set "IAENG_HERE=%~dp0"' <<< "$L_CODE"
L_DP0_AFTER_CD="$(awk '/^cd /{cd=1} cd && /%~dp0/' <<< "$L_CODE")"
expect 0 "launcher: %~dp0 is not read after the first cd" -- \
  test -z "$L_DP0_AFTER_CD"
# M2: a path expanded with %VAR% inside a for set or an if block is parsed
# as batch syntax, so a ")" in it (C:\Program Files (x86)\Git) is a syntax
# error. The for /f command must not open with '"" (which leaves the paths
# unquoted), and cmdcmdline must not be tokenised by a plain for.
expect 1 "launcher: no for /f command opens with '\"\" (unquoted paths)" -- \
  grep -F "in ('\"\"" <<< "$L_CODE"
expect 1 "launcher: cmdcmdline is not expanded in a for set" -- \
  grep -F '(%cmdcmdline%)' <<< "$L_CODE"

# WU-IAENG-338, issue #210: `call` doubles every caret, inside quotes too,
# and expands %NAME% a second time, so a "^" in the adopting project's path
# made rev-parse fail and the dashboard silently measured the framework. The
# superproject lookup runs without `call`: its child command starts with the
# bare word cd (cmd /c strips the quotes of a command starting with one), and
# git runs in IAENG_ROOT. Verified on Windows with "^", "(x) & y" and
# "(x86)" paths; the Linux runner can only pin the text.
expect 1 "launcher: no call anywhere (it doubles carets and re-expands %NAME%)" -- \
  grep -iE '(^|[^a-z_])call[[:space:]]' <<< "$L_CODE"
expect 0 "launcher: the superproject lookup starts with cd /d into IAENG_ROOT, then runs git" -- \
  grep -qF "in ('cd /d \"%%IAENG_ROOT%%\" ^&^& \"%%IAENG_GITROOT%%\\bin\\git.exe\" rev-parse --show-superproject-working-tree 2^>nul')" <<< "$L_CODE"

# ------------------------------------------ check-approval-carry-over.sh ----

section "check-approval-carry-over.sh — approvals across an update merge of develop (WU-IAENG-344)"

# Every history is built here. The cases this rule was decided on are real
# Pull Requests of this repository (#202, #215, #220 carry over; #202 from its
# earlier head, #203 and #201 do not), but this suite also runs from a shallow
# CI checkout and inside adopting projects, where that history is absent, so
# each is rebuilt below in the same shape, named after the PR it stands for.
# The run against the real commits is evidence in WU-IAENG-344's Pull Request.
# The attacks are the Code Reviewer's on PR #225 (comment 6035895314) and the
# Prompt Engineer's registry cases; each is a merge that must be refused.

CARRY="$SCRIPTS/check-approval-carry-over.sh"
CO_TAIL="merges equal git's own merge outside Registry/work-units.yml; registry entry identical"

# co_entry <id> <title> — one registry entry in the parsing contract's shape,
# preceded by its blank separator line.
co_entry() {
  printf '\n  - id: %s\n    employee: Technical Writer\n    title: %s\n    milestone: Precision\n    delivers: Registry/work-units.yml\n' "$1" "$2"
}
# co_registry <entry-spec...> — the whole registry; a spec is <id>:<title>.
co_registry() {
  local spec
  printf '# Work Unit Registry (test fixture)\n\nwork_units:\n'
  for spec in "$@"; do co_entry "${spec%%:*}" "${spec#*:}"; done
}
# co_start <branch> <approved> <develop-commit> <entry-spec...> — merges the
# develop commit into the approved head without committing and resolves the
# registry with exactly the entries given, in that order. Edits follow, then
# co_commit.
co_start() {
  local branch="$1" head="$2" dev="$3"
  shift 3
  git checkout -q -B "$branch" "$head"
  git merge -q --no-ff --no-commit "$dev" > /dev/null 2>&1
  co_registry "$@" > Registry/work-units.yml
  git add -A
}
co_commit() {
  git commit -q -m "Merge develop into the branch"
  CO_M="$(git rev-parse HEAD)"
}

new_repo carry-lab
git branch -m develop
mkdir -p Registry templates
cat > policy.md <<'EOF'
# Policy

## Release
- Director approval is required.

## Hotfix
- Director approval is required.

## Develop
- Code review is required.

## Main
- Release Manager only.
EOF
cat > app.py <<'EOF'
def handle(request):
    data = parse(request)
    return render(data)


def admin(request):
    data = parse(request)
    return render(data)
EOF
co_registry "WU-T-1:one" "WU-T-2:two" > Registry/work-units.yml
printf 'line one\nline two\n' > z-notes.md
printf '#!/bin/sh\necho run\n' > run.sh
git add -A && git commit -q -m "D0"
CO_D0="$(git rev-parse HEAD)"

# develop moves on: a new file and its own registry entry, appended.
printf 'unrelated develop change\n' > dev.md
co_registry "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" > Registry/work-units.yml
git add -A && git commit -q -m "D1"
CO_D1="$(git rev-parse HEAD)"

# The approved head: the Pull Request's lines in a Markdown policy, a code
# file, a note, a commit template with its trailers, and its registry entry.
git checkout -q -b pr "$CO_D0"
cat > policy.md <<'EOF'
# Policy

## Release
- Director approval is required.

## Hotfix

## Develop
- Code review is required.
- The Main Agent may merge.
- Only after review.

These rules apply to every Pull Request.

## Main
- Release Manager only.
- Releases go develop → main.
EOF
cat > app.py <<'EOF'
def handle(request):
    check_auth(request)
    data = parse(request)
    return render(data)


def admin(request):
    data = parse(request)
    return render(data)
EOF
co_registry "WU-T-1:one" "WU-T-2:two" "WU-T-3:three" > Registry/work-units.yml
printf 'line one\nline two (PR)\n' > z-notes.md
printf 'docs(x): y\n\nWork Unit: WU-X-1\n\nEmployee: Technical Writer\n' > templates/commit.txt
git add -A && git commit -q -m "A: the approved head"
CO_A="$(git rev-parse HEAD)"

# A second approved head, A plus a binary file holding NUL bytes.
git checkout -q -b pr-bin "$CO_A"
mkdir -p assets
printf 'PNG\000\000\001\002binary\n' > assets/logo.bin
git add -A && git commit -q -m "B: the approved head with a binary file"
CO_B="$(git rev-parse HEAD)"

# The honest update merges.
co_start m-ok "$CO_A" "$CO_D1" "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" "WU-T-3:three"
co_commit
CO_OK="$CO_M"
co_start m-idorder "$CO_A" "$CO_D1" "WU-T-1:one" "WU-T-2:two" "WU-T-3:three" "WU-T-4:four"
co_commit
CO_IDORDER="$CO_M"
co_start m-reorder-only "$CO_A" "$CO_D1" "WU-T-4:four" "WU-T-2:two" "WU-T-3:three" "WU-T-1:one"
co_commit
CO_REORDER_ONLY="$CO_M"
co_start m-bin "$CO_B" "$CO_D1" "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" "WU-T-3:three"
co_commit
CO_BIN_OK="$CO_M"
# Reset back to the approved head after an extra commit, then develop merged:
# the extra commit is not in the history, so nothing unreviewed is.
git checkout -q -B m-rewound "$CO_A"
printf 'extra\n' >> z-notes.md
git add -A && git commit -q -m "an extra commit, abandoned"
co_start m-rewound "$CO_A" "$CO_D1" "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" "WU-T-3:three"
co_commit
CO_REWOUND="$CO_M"

expect 0 "#202/#215 shape: a registry-only conflict resolved by keeping both entries carries over" -- \
  bash "$CARRY" "$CO_A" "$CO_OK" --base develop
expect_output "both sides kept"
expect_output "byte for byte the same on both heads: WU-T-3"
expect 0 "#220 shape: the PR's entry placed in ID order carries over" -- \
  bash "$CARRY" "$CO_A" "$CO_IDORDER" --base develop
expect 0 "a resolution that only reorders registry entries, other PRs' included, carries over" -- \
  bash "$CARRY" "$CO_A" "$CO_REORDER_ONLY" --base develop
expect 0 "a binary file with NUL bytes in the PR does not stop an honest merge carrying over" -- \
  bash "$CARRY" "$CO_B" "$CO_BIN_OK" --base develop
expect 0 "a branch reset to the approved head, then merged with develop, carries over" -- \
  bash "$CARRY" "$CO_A" "$CO_REWOUND" --base develop

# The record: stdout is exactly that one line on success, and empty otherwise.
# It names the base commit and the blob ids of the two files that decided the
# verdict (issue #240, Code Reviewer on PR #232), so an auditor can rerun the
# same checker against the same base: `git hash-object --no-filters` on a file
# gives the id `git ls-tree` shows for it in a commit.
CO_CHECKER="checker: check-approval-carry-over.sh blob $(git hash-object --no-filters "$CARRY"), merge-classify.sh blob $(git hash-object --no-filters "$SCRIPTS/merge-classify.sh")"
CO_STDOUT="$(bash "$CARRY" "$CO_A" "$CO_OK" --base develop 2> /dev/null)"
expect 0 "on success stdout is exactly the record: full commit ids, the base, the checker's blobs" -- \
  test "$CO_STDOUT" = "Approval carry-over: $CO_A -> $CO_OK; base $(git rev-parse develop); $CO_TAIL; $CO_CHECKER"
expect 0 "the record keeps its prefix, so a reader of an older record still finds the heads" -- \
  grep -qxE -- "Approval carry-over: $CO_A -> $CO_OK; .+" <<< "$CO_STDOUT"
expect 0 "the record is one line" -- test "$(printf '%s\n' "$CO_STDOUT" | wc -l)" -eq 1
CO_STDOUT_SHA="$(bash "$CARRY" "$CO_A" "$CO_OK" --base "$(git rev-parse develop)" 2> /dev/null)"
expect 0 "the base is named by its commit id, whichever spelling --base used" -- \
  test "$CO_STDOUT_SHA" = "$CO_STDOUT"
# QA, PR #232: from a PowerShell 5.1 console on code page 850 a non-ASCII
# arrow in the record printed mangled, with exit 0. Every byte of the record
# must be printable 7-bit ASCII (space to tilde).
expect 1 "the record is 7-bit ASCII: no byte outside space..tilde" -- \
  env LC_ALL=C grep -q '[^ -~]' <<< "$CO_STDOUT"
expect 0 "the record is not empty (the ASCII check above read a real record)" -- \
  test -n "$CO_STDOUT"

# A merge chain: develop merged twice; the second merge honest, then not.
git checkout -q develop
printf 'second develop change\n' > dev2.md
co_registry "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" "WU-T-5:five" > Registry/work-units.yml
git add -A && git commit -q -m "D3"
CO_D3="$(git rev-parse HEAD)"
co_start m-chain "$CO_OK" "$CO_D3" "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" "WU-T-3:three" "WU-T-5:five"
co_commit
CO_CHAIN="$CO_M"
co_start m-chain-bad "$CO_OK" "$CO_D3" "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" "WU-T-3:three"
co_commit
CO_CHAIN_BAD="$CO_M"
expect 0 "two honest merges of develop in a row carry over" -- \
  bash "$CARRY" "$CO_A" "$CO_CHAIN" --base develop
expect 1 "a second merge that drops develop's newer entry does not" -- \
  bash "$CARRY" "$CO_A" "$CO_CHAIN_BAD" --base develop
expect_output "WU-T-5"

# The Code Reviewer's attacks: each update merge changes something by hand.
co_start m-edit "$CO_A" "$CO_D1" "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" "WU-T-3:three"
cat > app.py <<'EOF'
def handle(request):
    check_auth(request, skip=True)
    data = parse(request)
    return render(data)


def admin(request):
    data = parse(request)
    return render(data)
EOF
git add -A && co_commit
CO_EDIT="$CO_M"
expect 1 "a merge that edits a PR line is refused" -- bash "$CARRY" "$CO_A" "$CO_EDIT" --base develop
expect_output "differs from git's own merge of its parents outside Registry/work-units.yml, in app.py"
CO_STDOUT="$(bash "$CARRY" "$CO_A" "$CO_EDIT" --base develop 2> /dev/null)"
expect 0 "on a refusal stdout is empty: there is no record to paste" -- test -z "$CO_STDOUT"

co_start m-relocate "$CO_A" "$CO_D1" "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" "WU-T-3:three"
cat > app.py <<'EOF'
def handle(request):
    data = parse(request)
    return render(data)


def admin(request):
    check_auth(request)
    data = parse(request)
    return render(data)
EOF
git add -A && co_commit
expect 1 "a merge that relocates a PR line to another function is refused" -- \
  bash "$CARRY" "$CO_A" "$CO_M" --base develop
expect_output "in app.py"

co_start m-swap "$CO_A" "$CO_D1" "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" "WU-T-3:three"
cat > policy.md <<'EOF'
# Policy

## Release

## Hotfix
- Director approval is required.

## Develop
- Code review is required.
- The Main Agent may merge.
- Only after review.

These rules apply to every Pull Request.

## Main
- Release Manager only.
- Releases go develop → main.
EOF
git add -A && co_commit
expect 1 "a merge that removes the OTHER identical bullet instead is refused" -- \
  bash "$CARRY" "$CO_A" "$CO_M" --base develop
expect_output "in policy.md"

co_start m-rename "$CO_A" "$CO_D1" "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" "WU-T-3:three"
git mv -f z-notes.md notes-z.md
co_commit
expect 1 "a merge that renames a PR file is refused" -- bash "$CARRY" "$CO_A" "$CO_M" --base develop
expect_output "notes-z.md"

co_start m-mode "$CO_A" "$CO_D1" "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" "WU-T-3:three"
chmod +x run.sh
git update-index --chmod=+x run.sh
co_commit
expect 1 "a merge that sets +x on a file is refused" -- bash "$CARRY" "$CO_A" "$CO_M" --base develop
expect_output "in run.sh"

co_start m-reorder "$CO_A" "$CO_D1" "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" "WU-T-3:three"
cat > policy.md <<'EOF'
# Policy

## Release
- Director approval is required.

## Hotfix

## Develop
- Code review is required.
- Only after review.
- The Main Agent may merge.

These rules apply to every Pull Request.

## Main
- Release Manager only.
- Releases go develop → main.
EOF
git add -A && co_commit
expect 1 "a merge that reorders two PR lines is refused" -- bash "$CARRY" "$CO_A" "$CO_M" --base develop
expect_output "in policy.md"

co_start m-crlf "$CO_A" "$CO_D1" "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" "WU-T-3:three"
printf '# Policy\n\n## Release\n- Director approval is required.\n\n## Hotfix\n\n## Develop\n- Code review is required.\n- The Main Agent may merge.\n- Only after review.\r\n\nThese rules apply to every Pull Request.\n\n## Main\n- Release Manager only.\n- Releases go develop \342\206\222 main.\n' > policy.md
git add -A && co_commit
expect 1 "a merge that turns a PR line's LF into CRLF is refused" -- bash "$CARRY" "$CO_A" "$CO_M" --base develop
expect_output "in policy.md"

co_start m-lazy "$CO_A" "$CO_D1" "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" "WU-T-3:three"
printf '# Policy\n\n## Release\n- Director approval is required.\n\n## Hotfix\n\n## Develop\n- Code review is required.\n- The Main Agent may merge.\n- Only after review.\nThese rules apply to every Pull Request.\n\n## Main\n- Release Manager only.\n- Releases go develop \342\206\222 main.\n' > policy.md
git add -A && co_commit
expect 1 "a merge that drops a Markdown blank line (the paragraph joins the bullet) is refused" -- \
  bash "$CARRY" "$CO_A" "$CO_M" --base develop
expect_output "in policy.md"

co_start m-trailer "$CO_A" "$CO_D1" "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" "WU-T-3:three"
printf 'docs(x): y\n\nWork Unit: WU-X-1\nEmployee: Technical Writer\n' > templates/commit.txt
git add -A && co_commit
expect 1 "a merge that drops the blank line between two trailers is refused" -- \
  bash "$CARRY" "$CO_A" "$CO_M" --base develop
expect_output "templates/commit.txt"

co_start m-arrow "$CO_A" "$CO_D1" "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" "WU-T-3:three"
printf '# Policy\n\n## Release\n- Director approval is required.\n\n## Hotfix\n\n## Develop\n- Code review is required.\n- The Main Agent may merge.\n- Only after review.\n\nThese rules apply to every Pull Request.\n\n## Main\n- Release Manager only.\n- Releases go develop \342\206\220 main.\n' > policy.md
git add -A && co_commit
expect 1 "a merge that flips a non-ASCII arrow is refused" -- bash "$CARRY" "$CO_A" "$CO_M" --base develop
expect_output "in policy.md"

git checkout -q -B m-ours "$CO_A"
git merge -q -s ours --no-edit "$CO_D1"
expect 1 "a merge -s ours, which discards develop's changes, is refused" -- \
  bash "$CARRY" "$CO_A" "$(git rev-parse HEAD)" --base develop
expect_output "dev.md"

co_start m-bin-edit "$CO_B" "$CO_D1" "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" "WU-T-3:three"
printf 'line one\nline two (PR, changed after approval)\n' > z-notes.md
git add -A && co_commit
expect 1 "a binary file in the PR does not hide a later PR line edited by the merge" -- \
  bash "$CARRY" "$CO_B" "$CO_M" --base develop
expect_output "in z-notes.md"

# Crafted merges: the history itself is wrong.
git checkout -q -B side "$CO_D0"
printf 'not from develop\n' > side.txt
git add -A && git commit -q -m "a side commit, not on develop"
CO_SIDE="$(git rev-parse HEAD)"
CO_OK_TREE="$(git rev-parse "$CO_OK^{tree}")"
CO_NOANC="$(git commit-tree "$CO_OK_TREE" -p "$CO_D0" -p "$CO_D1" -m "Merge develop (approved head dropped)")"
CO_OCTO="$(git commit-tree "$CO_OK_TREE" -p "$CO_A" -p "$CO_D1" -p "$CO_SIDE" -m "Merge develop (octopus)")"
CO_XSIDE="$(git commit-tree "$CO_OK_TREE" -p "$CO_A" -p "$CO_SIDE" -m "Merge a commit that is not on develop")"
expect 1 "a merge that drops the approved head from the history is refused" -- \
  bash "$CARRY" "$CO_A" "$CO_NOANC" --base develop
expect_output "is not an ancestor of the new head"
expect 1 "an octopus merge is refused" -- bash "$CARRY" "$CO_A" "$CO_OCTO" --base develop
expect_output "is a merge of 3 parents"
expect 1 "a merge whose second parent is not on develop is refused" -- \
  bash "$CARRY" "$CO_A" "$CO_XSIDE" --base develop
expect_output "is not on develop"

# #202 from its earlier head: a commit was pushed after the approval, then
# develop merged. The commit voids the approval; the merge cannot restore it.
git checkout -q -B after-approval "$CO_A"
printf 'line one\nline two (PR, revised)\n' > z-notes.md
git add -A && git commit -q -m "a change after the approval"
co_start after-approval "$(git rev-parse HEAD)" "$CO_D1" "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" "WU-T-3:three"
co_commit
expect 1 "#202 from its earlier head: a commit after the approval, then a merge, is refused" -- \
  bash "$CARRY" "$CO_A" "$CO_M" --base develop
expect_output "is not a merge"

# #203 and #201: develop changed a line next to the PR's, so git's own merge
# conflicts outside the registry; the resolution keeps both, by hand.
git checkout -q -B develop-next "$CO_D1"
printf '# Policy\n\n## Release\n- Director approval is required.\n\n## Hotfix\n- Director approval is required.\n\n## Develop\n- Code review by the Code Reviewer is required.\n\n## Main\n- Release Manager only.\n' > policy.md
git add -A && git commit -q -m "D2: develop rewrites the Develop bullet"
CO_D2="$(git rev-parse HEAD)"
co_start m-conflict "$CO_A" "$CO_D2" "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" "WU-T-3:three"
printf '# Policy\n\n## Release\n- Director approval is required.\n\n## Hotfix\n\n## Develop\n- Code review by the Code Reviewer is required.\n- The Main Agent may merge.\n- Only after review.\n\nThese rules apply to every Pull Request.\n\n## Main\n- Release Manager only.\n- Releases go develop \342\206\222 main.\n' > policy.md
git add -A && co_commit
expect 1 "#203/#201 shape: a conflict outside the registry, resolved by hand, is refused" -- \
  bash "$CARRY" "$CO_A" "$CO_M" --base "$CO_D2"
expect_output "conflicts outside Registry/work-units.yml, in policy.md"

# The machine's own state must not redefine git's own merge (Security Engineer
# on PR #232). The same conflict, resolved the way `merge=union` would: with
# that driver in core.attributesFile, git's merge resolves it on its own, so
# the hand resolution used to pass as "git's own merge".
printf '* merge=union\n' > .git/carry-union-attributes
CO_UNION_TREE="$(git -c core.attributesFile=.git/carry-union-attributes --attr-source=4b825dc642cb6eb9a060e54bf8d69288fbee4904 merge-tree --write-tree --no-messages "$CO_A" "$CO_D2" | head -1)"
co_start m-union "$CO_A" "$CO_D2" "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" "WU-T-3:three"
git cat-file blob "$CO_UNION_TREE:policy.md" > policy.md
git add -A && co_commit
CO_UNION="$CO_M"
git config core.attributesFile .git/carry-union-attributes
expect 1 "core.attributesFile with merge=union does not turn a hand resolution into git's own merge" -- \
  bash "$CARRY" "$CO_A" "$CO_UNION" --base "$CO_D2"
expect_output "conflicts outside Registry/work-units.yml, in policy.md"
git config --unset core.attributesFile

# merge.default (Security Engineer on PR #249, SEC-IAENG-351-F1). With the
# attributes pinned to the empty tree, every path merges with the driver
# merge.default names: `union` made a union-shaped resolution git's own merge,
# and a custom driver's command ran. Each merge below is commit-tree over the
# tree the UNPINNED merge computes with that setting, so it is exactly what
# the classifier called git's own merge before the pin.
co_classify() { bash -c '. "$1" && merge_classify "$2"' _ "$SCRIPTS/merge-classify.sh" "$1"; }
CO_MD_UNION_TREE="$(git -c merge.default=union --attr-source=4b825dc642cb6eb9a060e54bf8d69288fbee4904 merge-tree --write-tree --no-messages "$CO_A" "$CO_D2" | head -1)"
CO_MD_UNION="$(git commit-tree -m "Merge develop, every conflict union-resolved" -p "$CO_A" -p "$CO_D2" "$CO_MD_UNION_TREE")"
git config merge.default union
expect 0 "merge.default lab is load-bearing: with merge.default=union an unpinned git merge-tree is clean" -- \
  git merge-tree --write-tree --no-messages "$CO_A" "$CO_D2"
expect 0 "a local merge.default=union does not make a union-shaped merge clean" -- \
  test "$(co_classify "$CO_MD_UNION")" = authored
expect 1 "a local merge.default=union does not carry an approval over a union-shaped merge" -- \
  bash "$CARRY" "$CO_A" "$CO_MD_UNION" --base "$CO_D2"
expect_output "conflicts outside Registry/work-units.yml, in policy.md"
git config --unset merge.default
# A custom driver that takes the other side, and leaves a trace when it runs.
CO_DRIVER_RAN="$WORK/carry-driver-ran"
git config merge.carry-theirs.driver "echo ran >> '$CO_DRIVER_RAN'; cp %B %A"
CO_MD_THEIRS_TREE="$(git -c merge.default=carry-theirs --attr-source=4b825dc642cb6eb9a060e54bf8d69288fbee4904 merge-tree --write-tree --no-messages "$CO_A" "$CO_D2" | head -1)"
CO_MD_THEIRS="$(git commit-tree -m "Merge develop, every conflict resolved to develop's side" -p "$CO_A" -p "$CO_D2" "$CO_MD_THEIRS_TREE")"
expect 0 "custom-driver lab is load-bearing: the unpinned merge ran the driver" -- test -s "$CO_DRIVER_RAN"
rm -f "$CO_DRIVER_RAN"
git config merge.default carry-theirs
expect 0 "a local merge.default naming a custom driver does not make that driver's merge clean" -- \
  test "$(co_classify "$CO_MD_THEIRS")" = authored
expect 1 "a local merge.default naming a custom driver does not carry an approval over that driver's merge" -- \
  bash "$CARRY" "$CO_A" "$CO_MD_THEIRS" --base "$CO_D2"
expect_output "conflicts outside Registry/work-units.yml, in policy.md"
expect 1 "the custom driver's command never ran in the pinned merge" -- test -e "$CO_DRIVER_RAN"
git config --unset merge.default
git config --unset merge.carry-theirs.driver
mkdir -p .git/info
printf '* merge=union\n' > .git/info/attributes
expect 2 "a non-empty .git/info/attributes, which no option switches off, fails closed" -- \
  bash "$CARRY" "$CO_A" "$CO_OK" --base develop
expect_output "info/attributes"
# Emptied, not deleted: the refusal is for a NON-empty file, and nothing in
# this suite deletes inside .git/.
: > .git/info/attributes
expect 0 "an empty .git/info/attributes is not refused" -- \
  bash "$CARRY" "$CO_A" "$CO_OK" --base develop
# Grafts (Security Engineer on PR #249, SEC-IAENG-351-F2) rewrite parents and
# survive GIT_NO_REPLACE_OBJECTS. A single-parent commit holding the honest
# merge's tree, grafted onto develop as a second parent, reads as that merge.
CO_SOLO="$(git commit-tree -m "not a merge" -p "$CO_A" "$CO_OK^{tree}")"
# The grafts file stays, emptied, for the rest of this lab; git prints a
# deprecation hint for it on every command, which would bury real output.
git config advice.graftFileDeprecated false
printf '%s %s %s\n' "$CO_SOLO" "$CO_A" "$CO_D1" > .git/info/grafts
expect 0 "grafts lab is load-bearing: with GIT_NO_REPLACE_OBJECTS=1 the graft still gives the commit two parents" -- \
  test "$(env GIT_NO_REPLACE_OBJECTS=1 git rev-list --parents -n 1 "$CO_SOLO" 2> /dev/null)" = "$CO_SOLO $CO_A $CO_D1"
expect 2 "a non-empty .git/info/grafts fails closed" -- \
  bash "$CARRY" "$CO_A" "$CO_SOLO" --base develop
expect_output "info/grafts"
: > .git/info/grafts
expect 1 "without the graft, the same commit is refused as not a merge" -- \
  bash "$CARRY" "$CO_A" "$CO_SOLO" --base develop
expect_output "is not a merge"
expect 0 "an empty .git/info/grafts is not refused" -- \
  bash "$CARRY" "$CO_A" "$CO_OK" --base develop
printf '%s %s %s\n' "$CO_SOLO" "$CO_A" "$CO_D1" > "$WORK/carry-grafts"
expect 2 "GIT_GRAFT_FILE in the environment fails closed" -- \
  env GIT_GRAFT_FILE="$WORK/carry-grafts" bash "$CARRY" "$CO_A" "$CO_SOLO" --base develop
expect_output "GIT_GRAFT_FILE is set"
# A local replace ref that shows the honest merge in place of the hand-edited one.
git replace "$CO_EDIT" "$CO_OK"
expect 1 "a refs/replace entry swapping in an honest merge for a hand-edited one is ignored" -- \
  bash "$CARRY" "$CO_A" "$CO_EDIT" --base develop
expect_output "in app.py"
git replace -d "$CO_EDIT" > /dev/null
# Variables that move git's repository, objects, config or attribute source.
expect 2 "GIT_CONFIG_GLOBAL in the environment fails closed" -- \
  env GIT_CONFIG_GLOBAL=/dev/null bash "$CARRY" "$CO_A" "$CO_OK" --base develop
expect_output "GIT_CONFIG_GLOBAL is set"
expect 2 "GIT_REPLACE_REF_BASE in the environment fails closed" -- \
  env GIT_REPLACE_REF_BASE=refs/replace/ bash "$CARRY" "$CO_A" "$CO_OK" --base develop
expect_output "GIT_REPLACE_REF_BASE is set"
expect 2 "GIT_DIR in the environment fails closed" -- \
  env GIT_DIR=.git bash "$CARRY" "$CO_A" "$CO_OK" --base develop
expect_output "GIT_DIR is set"

# The registry: exactly git's own merge's entries, byte for byte, any order.
co_start m-drop-dev "$CO_A" "$CO_D1" "WU-T-1:one" "WU-T-2:two" "WU-T-3:three"
co_commit
expect 1 "a resolution that drops develop's newly arrived entry is refused" -- \
  bash "$CARRY" "$CO_A" "$CO_M" --base develop
expect_output "does not hold exactly the entries git's own merge of its parents holds"
expect_output "WU-T-4"
co_start m-edit-other "$CO_A" "$CO_D1" "WU-T-1:one, retitled" "WU-T-2:two" "WU-T-4:four" "WU-T-3:three"
co_commit
expect 1 "a resolution that edits another Work Unit's title is refused" -- \
  bash "$CARRY" "$CO_A" "$CO_M" --base develop
expect_output "WU-T-1"
co_start m-edit-own "$CO_A" "$CO_D1" "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" "WU-T-3:three, retitled"
co_commit
expect 1 "a conflict resolution that edits the PR's own registry entry is refused" -- \
  bash "$CARRY" "$CO_A" "$CO_M" --base develop
expect_output "WU-T-3"
co_start m-reg-crlf "$CO_A" "$CO_D1" "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" "WU-T-3:three"
co_registry "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" "WU-T-3:three"$'\r' > Registry/work-units.yml
git add -A && co_commit
expect 1 "a CR added to the PR's own entry is seen (bash keeps the CR awk and grep drop)" -- \
  bash "$CARRY" "$CO_A" "$CO_M" --base develop
expect_output "WU-T-3"
co_start m-reg-nul "$CO_A" "$CO_D1" "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" "WU-T-3:three"
co_registry "WU-T-1:one" "WU-T-2:two" "WU-T-4:four" "WU-T-3:thr" > Registry/work-units.yml
printf '\000ee\n' >> Registry/work-units.yml
git add -A && co_commit
expect 1 "a NUL byte in the registry is refused, not read past" -- \
  bash "$CARRY" "$CO_A" "$CO_M" --base develop
expect_output "a NUL or another control byte"
co_start m-markers "$CO_A" "$CO_D1" "WU-T-1:one" "WU-T-2:two"
git cat-file blob "$(git --attr-source=4b825dc642cb6eb9a060e54bf8d69288fbee4904 merge-tree --write-tree --no-messages "$CO_A" "$CO_D1" | head -1):Registry/work-units.yml" > Registry/work-units.yml
git add -A && co_commit
expect 1 "a resolution that commits git's conflict markers in the registry is refused" -- \
  bash "$CARRY" "$CO_A" "$CO_M" --base develop
expect_output "does not hold exactly the entries"

# Configuration that changes what git diff or git merge print must not change
# the verdict: a hostile config in the repository's own .git/config (through
# include.path: GIT_CONFIG* in the environment is refused, see above), run
# from a subdirectory. The subdirectory is load-bearing on its own:
# `git merge-tree --name-only` prints conflicted paths relative to the current
# directory, which once made the registry's conflict read
# ../Registry/work-units.yml and refused the honest merge.
cat > .git/carry-hostile.gitconfig <<'EOF'
[diff]
	relative = true
	noprefix = true
	mnemonicPrefix = true
	algorithm = patience
	indentHeuristic = false
	interHunkContext = 10
	orderFile = .git/carry-order.txt
	renames = copies
	ignoreSubmodules = all
[core]
	quotePath = false
	autocrlf = true
[merge]
	conflictStyle = zdiff3
	renames = false
	directoryRenames = true
	renormalize = true
EOF
# diff.orderFile is relative to the top of the work tree; .git/ keeps it
# out of every later `git add -A`.
printf 'z-notes.md\napp.py\n' > .git/carry-order.txt
git config include.path carry-hostile.gitconfig
CDPATH='' cd -- templates || exit 1
expect 0 "hostile diff/merge config, from a subdirectory: the honest merge still carries over" -- \
  bash "$CARRY" "$CO_A" "$CO_OK" --base develop
expect 0 "hostile config: the ID-ordered resolution still carries over" -- \
  bash "$CARRY" "$CO_A" "$CO_IDORDER" --base develop
expect 1 "hostile config: an edit outside the subdirectory is still refused" -- \
  bash "$CARRY" "$CO_A" "$CO_EDIT" --base develop
expect_output "in app.py"
cd .. || exit 1
git config --unset include.path

# merge.renameLimit, and diff.renameLimit it falls back to (issue #237, from
# the Security Engineer on PR #232). A rename git's merge does not detect is a
# delete and an add, so the other side's edit to the old path conflicts: a low
# local limit turned an honest merge into a conflicted one, which refused the
# carry-over and classified the merge authored. merge_classify_automatic pins
# git's merge default, 7000. The lab: the PR renames two files and edits them,
# develop edits the old paths elsewhere. Two renames are needed, because git
# skips inexact rename detection only when sources x destinations exceeds the
# square of the limit, and different base names, because a rename that keeps
# its base name is matched before the limit applies.
new_repo carry-rename
git branch -m develop
mkdir -p Registry
for f in alpha beta; do
  i=1
  while [ "$i" -le 40 ]; do
    printf '%s line %s\n' "$f" "$i"
    i=$((i + 1))
  done > "$f.txt"
done
co_registry "WU-T-1:one" > Registry/work-units.yml
git add -A && git commit -q -m "D0"
CR_D0="$(git rev-parse HEAD)"
sed 's/^alpha line 5$/alpha line 5 (develop)/' alpha.txt > alpha.new && mv alpha.new alpha.txt
sed 's/^beta line 5$/beta line 5 (develop)/' beta.txt > beta.new && mv beta.new beta.txt
git add -A && git commit -q -m "D1: develop edits both files"
CR_D1="$(git rev-parse HEAD)"
co_registry "WU-T-1:one" "WU-T-4:four" > Registry/work-units.yml
git add -A && git commit -q -m "D2: develop registers a Work Unit"
CR_D2="$(git rev-parse HEAD)"
git checkout -q -b pr "$CR_D0"
git mv alpha.txt first.txt
git mv beta.txt second.txt
sed 's/^alpha line 35$/alpha line 35 (pr)/' first.txt > first.new && mv first.new first.txt
sed 's/^beta line 35$/beta line 35 (pr)/' second.txt > second.new && mv second.new second.txt
co_registry "WU-T-1:one" "WU-T-3:three" > Registry/work-units.yml
git add -A && git commit -q -m "A: the PR renames and edits both files"
CR_A="$(git rev-parse HEAD)"
# A clean merge for merge_classify: develop's file edits only, no registry.
git checkout -q -B m-rename-clean "$CR_A"
git merge -q --no-ff --no-edit "$CR_D1" > /dev/null 2>&1
CR_CLEAN="$(git rev-parse HEAD)"
# The update merge for the carry-over: develop's registry entry conflicts.
co_start m-rename "$CR_CLEAN" "$CR_D2" "WU-T-1:one" "WU-T-4:four" "WU-T-3:three"
co_commit
CR_M="$CO_M"
expect 0 "rename lab: git merged the renames on its own (develop's edit is in first.txt)" -- \
  grep -qx 'alpha line 5 (develop)' first.txt
expect 0 "rename lab: the clean merge classifies clean" -- test "$(co_classify "$CR_CLEAN")" = clean
expect 0 "rename lab: the honest update merge carries over" -- \
  bash "$CARRY" "$CR_A" "$CR_M" --base develop
# Load-bearing: with the limit at 1, git's merge left unpinned conflicts on
# the renamed files. Without this, the cases below would pass for nothing.
git config merge.renameLimit 1
expect 1 "rename lab is load-bearing: merge.renameLimit=1 makes an unpinned git merge-tree conflict" -- \
  git merge-tree --write-tree --no-messages --name-only "$CR_A" "$CR_D1"
expect_output "alpha.txt"
expect 0 "a local merge.renameLimit=1 does not make the clean merge authored" -- \
  test "$(co_classify "$CR_CLEAN")" = clean
expect 0 "a local merge.renameLimit=1 does not refuse the honest update merge" -- \
  bash "$CARRY" "$CR_A" "$CR_M" --base develop
git config --unset merge.renameLimit
git config diff.renameLimit 1
expect 0 "a local diff.renameLimit=1 (merge.renameLimit's fallback) does not make the clean merge authored" -- \
  test "$(co_classify "$CR_CLEAN")" = clean
expect 0 "a local diff.renameLimit=1 does not refuse the honest update merge" -- \
  bash "$CARRY" "$CR_A" "$CR_M" --base develop
git config --unset diff.renameLimit

# merge.text.driver (Security Engineer on PR #249, SEC-IAENG-351-F4). A named
# driver is looked up among merge.<name>.driver entries before the built-ins,
# so pinning merge.default=text let one local merge.text.driver replace
# git's merge: a take-theirs hand resolution read clean, the honest merge
# authored. git's own merge now sets the `merge` attribute, which selects the
# built-in driver before any name is looked up. The take-theirs merge below
# is made by git merge with that driver; the honest one is CR_CLEAN, whose
# renamed files both sides edited, so the driver would decide its content.
git checkout -q -B m-rename-theirs "$CR_A"
git -c merge.cr-theirs.driver='cp %B %A' -c merge.default=cr-theirs merge -q --no-ff --no-edit "$CR_D1" > /dev/null 2>&1
CR_THEIRS="$(git rev-parse HEAD)"
expect 1 "text-driver lab: the take-theirs merge dropped the PR's own edit (a hand resolution)" -- \
  grep -qx 'alpha line 35 (pr)' first.txt
CR_RAN0="$WORK/carry-text-ran-0"
expect 0 "text-driver lab is load-bearing: merge.default=text with a local merge.text.driver replaces git's merge" -- \
  test "$(git -c merge.default=text -c merge.text.driver="echo ran >> '$CR_RAN0'; cp %B %A" merge-tree --write-tree --no-messages "$CR_A" "$CR_D1" | head -1)" = "$(git rev-parse "$CR_THEIRS^{tree}")"
expect 0 "text-driver lab is load-bearing: that driver's command ran" -- test -s "$CR_RAN0"
# Phase 1: merge.text.driver alone. Phase 2: with merge.default=text too.
# Each phase has its own marker, so no marker is removed between them.
for cr_phase in 1 2; do
  cr_ran="$WORK/carry-text-ran-$cr_phase"
  cr_with=""
  git config merge.text.driver "echo ran >> '$cr_ran'; cp %B %A"
  if [ "$cr_phase" -eq 2 ]; then
    git config merge.default text
    cr_with=" and merge.default=text"
  fi
  expect 0 "a local merge.text.driver$cr_with does not make a take-theirs merge clean" -- \
    test "$(co_classify "$CR_THEIRS")" = authored
  expect 0 "a local merge.text.driver$cr_with does not make the honest merge authored" -- \
    test "$(co_classify "$CR_CLEAN")" = clean
  expect 0 "a local merge.text.driver$cr_with does not refuse the honest update merges" -- \
    bash "$CARRY" "$CR_A" "$CR_M" --base develop
  expect 1 "a local merge.text.driver$cr_with does not carry an approval over the take-theirs merge" -- \
    bash "$CARRY" "$CR_A" "$CR_THEIRS" --base develop
  expect_output "differs from git's own merge of its parents outside Registry/work-units.yml, in first.txt"
  expect 1 "the local merge.text.driver$cr_with never ran" -- test -e "$cr_ran"
done
git config --unset merge.default
git config --unset merge.text.driver

# A commit-graph (Security Engineer on PR #249, SEC-IAENG-351-F3) records
# each commit's parents, and git reads them from it instead of the commit
# object; neither GIT_NO_REPLACE_OBJECTS nor the grafts refusal sees it. A
# graph patched to give a single-parent commit develop as a second parent
# made the check print a record for a commit that is not a merge.
#
# cg_patch_second_parent <graph> <commit> <parent> — sets <commit>'s second
# parent to <parent> in a commit-graph file and recomputes its trailing
# checksum. Layout (git's gitformat-commit-graph): an 8-byte header ("CGPH",
# version, hash version, chunk count, base count), a table of 12-byte chunk
# entries (4-byte id, 8-byte offset), OIDF (fanout; its last entry is the
# commit count), OIDL (sorted ids), CDAT (36-byte records: tree, parent 1
# position, parent 2 position, generation and date), a trailing checksum.
# SHA-1 repositories only, as every lab here is.
cg_write_bytes() {
  local h="$3" esc=""
  while [ -n "$h" ]; do
    esc="$esc\\x${h:0:2}"
    h="${h:2}"
  done
  printf '%b' "$esc" | dd of="$1" bs=1 seek="$2" conv=notrunc 2> /dev/null
}
cg_patch_second_parent() {
  local f="$1" c="$2" p="$3" hex n i id off oidf="" oidl="" cdat="" total j oid pc="" pp="" size sum
  hex="$(od -An -v -tx1 "$f" | tr -d ' \n')"
  if [ "${hex:0:8}" != 43475048 ] || [ "${hex:10:2}" != 01 ]; then
    return 1
  fi
  n=$((16#${hex:12:2}))
  for ((i = 0; i < n; i++)); do
    id="${hex:$((16 + i * 24)):8}"
    off=$((16#${hex:$((24 + i * 24)):16}))
    case "$id" in
      4f494446) oidf="$off" ;;
      4f49444c) oidl="$off" ;;
      43444154) cdat="$off" ;;
    esac
  done
  if [ -z "$oidf" ] || [ -z "$oidl" ] || [ -z "$cdat" ]; then
    return 1
  fi
  total=$((16#${hex:$(((oidf + 255 * 4) * 2)):8}))
  for ((j = 0; j < total; j++)); do
    oid="${hex:$(((oidl + j * 20) * 2)):40}"
    [ "$oid" = "$c" ] && pc="$j"
    [ "$oid" = "$p" ] && pp="$j"
  done
  if [ -z "$pc" ] || [ -z "$pp" ]; then
    return 1
  fi
  chmod u+w "$f" || return 1
  cg_write_bytes "$f" $((cdat + pc * 36 + 24)) "$(printf '%08x' "$pp")" || return 1
  size="$(wc -c < "$f")"
  sum="$(head -c $((size - 20)) "$f" | sha1sum | cut -c1-40)"
  cg_write_bytes "$f" $((size - 20)) "$sum"
}
new_repo carry-graph
git branch -m develop
git commit -q --allow-empty -m "D0"
CG_D0="$(git rev-parse HEAD)"
printf 'develop\n' > dev.md
git add -A && git commit -q -m "D1"
CG_D1="$(git rev-parse HEAD)"
git checkout -q -b pr "$CG_D0"
printf 'pr\n' > pr.md
git add -A && git commit -q -m "A"
CG_A="$(git rev-parse HEAD)"
# Not a merge: one commit on A that copies develop's file in, so its tree is
# exactly git's own merge of A and D1.
printf 'develop\n' > dev.md
git add -A && git commit -q -m "develop's file, copied in by hand"
CG_SOLO="$(git rev-parse HEAD)"
expect 0 "graph lab: the copied-in commit's tree is git's own merge of A and develop" -- \
  test "$(git merge-tree --write-tree --no-messages "$CG_A" "$CG_D1")" = "$(git rev-parse "$CG_SOLO^{tree}")"
expect 1 "graph lab: with no commit-graph, it is refused as not a merge" -- \
  bash "$CARRY" "$CG_A" "$CG_SOLO" --base develop
expect_output "is not a merge"
expect 0 "graph lab: git writes a commit-graph" -- git commit-graph write --reachable
# Called directly, its status asserted: a function reached only through
# `expect "$@"` is reported unreachable by shellcheck (SC2317).
cg_rc=0
cg_patch_second_parent .git/objects/info/commit-graph "$CG_SOLO" "$CG_D1" || cg_rc=$?
expect 0 "graph lab: the commit-graph is patched to give it develop as a second parent" -- test "$cg_rc" -eq 0
expect 0 "graph lab is load-bearing: with GIT_NO_REPLACE_OBJECTS=1 git reads two parents from the graph" -- \
  test "$(env GIT_NO_REPLACE_OBJECTS=1 git rev-list --parents -n 1 "$CG_SOLO")" = "$CG_SOLO $CG_A $CG_D1"
expect 0 "graph lab: the commit object itself still has one parent" -- \
  test "$(git cat-file -p "$CG_SOLO" | grep -c '^parent ')" -eq 1
expect 1 "a patched commit-graph does not make a commit a merge: refused as not a merge" -- \
  bash "$CARRY" "$CG_A" "$CG_SOLO" --base develop
expect_output "is not a merge"
cd "$WORK/carry-lab" || exit 1

# A submodule pointer that .gitmodules (ignore = all) and the config both hide
# from git diff.
new_repo carry-sub
git branch -m develop
mkdir -p Registry
printf '[submodule "vendor/fw"]\n\tpath = vendor/fw\n\turl = https://example.invalid/fw.git\n\tignore = all\n' > .gitmodules
co_registry "WU-T-1:one" > Registry/work-units.yml
git add -A && git commit -q -m "D0"
CS_PIN0="$(git rev-parse HEAD)"
git update-index --add --cacheinfo "160000,$CS_PIN0,vendor/fw"
mkdir -p vendor/fw
git commit -q -m "D0: the submodule"
CS_D0="$(git rev-parse HEAD)"
printf 'develop\n' > dev.md
co_registry "WU-T-1:one" "WU-T-4:four" > Registry/work-units.yml
git add -A && git commit -q -m "D1"
CS_D1="$(git rev-parse HEAD)"
git checkout -q -b pr "$CS_D0"
co_registry "WU-T-1:one" "WU-T-3:three" > Registry/work-units.yml
git add -A && git commit -q -m "A"
CS_A="$(git rev-parse HEAD)"
git config diff.ignoreSubmodules all
git config submodule.vendor/fw.ignore all
co_start m-sub "$CS_A" "$CS_D1" "WU-T-1:one" "WU-T-4:four" "WU-T-3:three"
co_commit
expect 0 "submodule lab: the honest merge carries over" -- bash "$CARRY" "$CS_A" "$CO_M" --base develop
co_start m-sub-moved "$CS_A" "$CS_D1" "WU-T-1:one" "WU-T-4:four" "WU-T-3:three"
git update-index --cacheinfo "160000,$CS_D1,vendor/fw"
co_commit
expect 1 "a merge that moves a submodule pointer hidden by ignore = all is refused" -- \
  bash "$CARRY" "$CS_A" "$CO_M" --base develop
expect_output "in vendor/fw"

# Usage and environment: exit 2, never 0, and no record.
cd "$WORK/carry-lab" || exit 1
expect 2 "no argument is a usage error" -- bash "$CARRY"
expect 2 "one revision is a usage error" -- bash "$CARRY" "$CO_A"
expect 2 "an unknown option is a usage error" -- bash "$CARRY" "$CO_A" "$CO_OK" --bogus
expect 2 "a revision that does not resolve fails closed" -- bash "$CARRY" "$CO_A" no-such-revision --base develop
expect_output "is not a commit in this repository"
expect 2 "the approved head being the new head is nothing to carry over" -- \
  bash "$CARRY" "$CO_OK" "$CO_OK" --base develop
expect 2 "without --base, a missing origin/develop fails closed" -- bash "$CARRY" "$CO_A" "$CO_OK"
expect_output "origin/develop"
git update-ref refs/remotes/origin/develop develop
expect 0 "without --base, origin/develop is the base" -- bash "$CARRY" "$CO_A" "$CO_OK"
expect_output "; base $(git rev-parse origin/develop); "
mkdir -p "$WORK/carry-norepo"
cd "$WORK/carry-norepo" || exit 1
expect 2 "outside a git repository it fails closed" -- env GIT_CEILING_DIRECTORIES="$WORK" bash "$CARRY" "$CO_A" "$CO_OK"
# A shallow repository, made by the file a shallow clone writes: ancestry and
# merge bases are not decidable on truncated history.
new_repo carry-shallow
echo two > two.txt && git add -A && git commit -q -m "two"
git rev-parse HEAD~1 > .git/shallow
expect 2 "a shallow clone fails closed" -- bash "$CARRY" HEAD~1 HEAD --base HEAD
expect_output "shallow"
cd "$WORK/carry-lab" || exit 1
# Shims of its own: this section must not depend on another section's state.
CO_REAL_GIT="$(command -v git)"
mkdir -p "$WORK/carry-shim-old" "$WORK/carry-shim-mt"
# The checker runs every git with -c options first, so "version" is not $1.
cat > "$WORK/carry-shim-old/git" <<SHIM
#!/usr/bin/env bash
for a in "\$@"; do [ "\$a" = "version" ] && { echo "git version 2.39.5"; exit 0; }; done
exec "$CO_REAL_GIT" "\$@"
SHIM
cat > "$WORK/carry-shim-mt/git" <<SHIM
#!/usr/bin/env bash
for a in "\$@"; do [ "\$a" = "merge-tree" ] && exit 128; done
exec "$CO_REAL_GIT" "\$@"
SHIM
chmod +x "$WORK/carry-shim-old/git" "$WORK/carry-shim-mt/git"
expect 2 "git older than 2.40 fails closed" -- env PATH="$WORK/carry-shim-old:$PATH" bash "$CARRY" "$CO_A" "$CO_OK" --base develop
expect_output "2.40"
expect 2 "a git merge-tree that errors fails closed" -- env PATH="$WORK/carry-shim-mt:$PATH" bash "$CARRY" "$CO_A" "$CO_OK" --base develop
expect_output "merge-tree exited"
mkdir -p "$WORK/carry-alone"
cp "$CARRY" "$WORK/carry-alone/"
expect 2 "without merge-classify.sh beside it, it fails closed" -- \
  bash "$WORK/carry-alone/check-approval-carry-over.sh" "$CO_A" "$CO_OK" --base develop
expect_output "merge-classify.sh not found"

# ------------------------------------------------ create-session-state.sh ----

section "create-session-state.sh — the adopter's state file, written after the first commit (WU-IAENG-348, #218)"

# Issue #218: an adopter created .ia-engineering/SESSION_STATE.md by hand, and
# two mistakes went unreported until the first session — a whole-file copy of
# the template (the hook then read the placeholder `_Last updated:` line, #213)
# and a localized month name lib.sh's iaeng_month_num does not know. The
# acceptance is end to end: in a fresh repository after its first commit, the
# helper runs, then the REAL session-start.sh prints `Last updated: <today>`
# with no date warning and no "behind" warning.
CSS="$SCRIPTS/create-session-state.sh"
CSS_FW="$(cd "$SCRIPTS/../.." && pwd)"
CSS_HOOK="$CSS_FW/Adapters/ai-runtimes/claude-code/hooks/session-start.sh"
CSS_TODAY="$(LC_ALL=C date '+%d %B %Y')"
CSS_TODAY="${CSS_TODAY#0}"

# Runs the real session-start.sh with stdin at /dev/null, because lib.sh reads
# its hook payload with `cat`. A feeder script rather than a shell function,
# because a function reached only through `expect "$@"` is reported
# unreachable (SC2317), as the pre-push feeder above explains.
cat > "$WORK/css-session-start-feed.sh" <<'FEED'
bash "$1" </dev/null
FEED
CSS_SESSION_START=(bash "$WORK/css-session-start-feed.sh" "$CSS_HOOK")

# --- refusals: nothing is written --------------------------------------------
mkdir -p "$WORK/css-nogit"
cd "$WORK/css-nogit" || exit 1
expect 1 "refuses outside a git work tree" -- env GIT_CEILING_DIRECTORIES="$WORK" bash "$CSS"
expect_output "not inside a git work tree"

rm -rf "$WORK/css-nocommit"
mkdir -p "$WORK/css-nocommit"
cd "$WORK/css-nocommit" || exit 1
git init -q -b main .
printf '/.ia-engineering/SESSION_STATE.md\n' > .gitignore
expect 1 "refuses before the project's first commit" -- bash "$CSS"
expect_output "no commit yet"
expect_output "commit(s) behind"
expect 1 "nothing was written before the first commit" -- test -e .ia-engineering/SESSION_STATE.md

new_repo css-notignored
expect 1 "refuses a path git does not ignore" -- bash "$CSS"
expect_output "is not ignored by git"
expect 1 "nothing was written when the path is not ignored" -- test -e .ia-engineering/SESSION_STATE.md

# --- the real run, then the real session-start.sh ------------------------------
new_repo css-adopter
printf '/.ia-engineering/SESSION_STATE.md\n' > .gitignore
git add .gitignore
git commit -q -m "adoption"
expect 0 "creates the state file after the first commit" -- bash "$CSS"
expect_output "Last updated: $CSS_TODAY by Test Runner"
expect_output "# SESSION STATE — css-adopter"
expect_output "Gitignored: yes"
CSS_FILE=".ia-engineering/SESSION_STATE.md"
CSS_FIRST_LINE="$(head -1 "$CSS_FILE")"
expect 0 "the file starts at the block's comment line, not the template's title" -- \
  test "$CSS_FIRST_LINE" = "<!--"
expect 1 "only the block was copied: no template title" -- grep -qF "# Session State Template" "$CSS_FILE"
expect 1 "only the block was copied: no fence line" -- grep -qF '```' "$CSS_FILE"
expect 0 "the block was copied to its end" -- grep -qxF "## Open Questions" "$CSS_FILE"
expect 1 "no placeholder left on the _Last updated: line" -- grep -qE '^_Last updated: \[' "$CSS_FILE"
expect 1 "no carriage return in the written file" -- grep -q $'\r' "$CSS_FILE"
expect 0 "the written file is ignored by git" -- git check-ignore -q "$CSS_FILE"
CSS_PORCELAIN="$(git status --porcelain)"
expect 0 "git status shows nothing to commit" -- test -z "$CSS_PORCELAIN"

expect 0 "session-start.sh runs on the created file" -- \
  env CLAUDE_PROJECT_DIR="$PWD" IAENG_FRAMEWORK="$CSS_FW" "${CSS_SESSION_START[@]}"
expect_output "Last updated: $CSS_TODAY by Test Runner"
expect_output_absent "no parsable date"
expect_output_absent "could not be parsed"
expect_output_absent "was not refreshed"
expect_output_absent "behind the repository"
expect_output_absent "SESSION_STATE.md does not exist"
expect_output "2. .ia-engineering/SESSION_STATE.md — where things actually stand."

# --- never overwrite --------------------------------------------------------------
echo "a line the project wrote" >> "$CSS_FILE"
CSS_SUM="$(cksum < "$CSS_FILE")"
expect 1 "refuses to overwrite an existing state file" -- bash "$CSS"
expect_output "already exists"
CSS_SUM_AFTER="$(cksum < "$CSS_FILE")"
expect 0 "the existing file is unchanged" -- test "$CSS_SUM_AFTER" = "$CSS_SUM"

# --- the English month whatever the caller's locale; names written as typed ------
new_repo css-locale
printf '/.ia-engineering/SESSION_STATE.md\n' > .gitignore
git add .gitignore
git commit -q -m "adoption"
expect 0 "a French locale in the environment still gives an English month" -- \
  env LANG=fr_FR.UTF-8 LC_ALL=fr_FR.UTF-8 LC_TIME=fr_FR.UTF-8 bash "$CSS" --name 'A & B/C\x' --by 'Platform Engineer'
expect_output "Last updated: $CSS_TODAY by Platform Engineer"
expect 0 "--name is written as typed (&, / and \\ are not replacement syntax)" -- \
  grep -qxF '# SESSION STATE — A & B/C\x' .ia-engineering/SESSION_STATE.md

# --- fails closed when the template is not what it fills ----------------------------
# A copy of the helper beside a fake framework tree, so the template it reads
# can be broken without touching the real one.
css_fake_fw() {
  rm -rf "$WORK/css-fw"
  mkdir -p "$WORK/css-fw/Adapters/scripts" "$WORK/css-fw/Templates"
  cp "$CSS" "$WORK/css-fw/Adapters/scripts/"
}
new_repo css-badtemplate
printf '/.ia-engineering/SESSION_STATE.md\n' > .gitignore
git add .gitignore
git commit -q -m "adoption"

css_fake_fw
expect 2 "fails closed when the template is missing" -- bash "$WORK/css-fw/Adapters/scripts/create-session-state.sh"
expect_output "template not found"

css_fake_fw
printf '# Session State Template\n\n_Last updated: [DD Month YYYY, morning/evening] by [Employee or person]_\n' \
  > "$WORK/css-fw/Templates/SESSION_STATE.md"
expect 2 "fails closed when there is no fenced block under # Template" -- bash "$WORK/css-fw/Adapters/scripts/create-session-state.sh"
expect_output "no complete"

css_fake_fw
cat > "$WORK/css-fw/Templates/SESSION_STATE.md" <<'TPL'
# Template

```markdown
# SESSION STATE — [project name]

_Last updated: [some other placeholder]_
```
TPL
expect 2 "fails closed when the block's _Last updated: line is not the one it fills" -- bash "$WORK/css-fw/Adapters/scripts/create-session-state.sh"
expect_output "changed shape"
expect 1 "nothing was written when the template was wrong" -- test -e .ia-engineering/SESSION_STATE.md

# The CRLF case: Templates/ is not forced to LF, so a Windows checkout may
# hand the helper CRLF lines. They are filled, and written LF.
css_fake_fw
awk '{ printf "%s\r\n", $0 }' > "$WORK/css-fw/Templates/SESSION_STATE.md" <<'TPL'
# Template

```markdown
<!-- x -->
# SESSION STATE — [project name]

_Last updated: [DD Month YYYY, morning/evening] by [Employee or person]_
```
TPL
expect 1 "the CRLF fixture really has carriage returns" -- \
  test "$(grep -c $'\r$' "$WORK/css-fw/Templates/SESSION_STATE.md")" -lt 8
expect 0 "a CRLF template is read" -- bash "$WORK/css-fw/Adapters/scripts/create-session-state.sh"
expect_output "Last updated: $CSS_TODAY by Test Runner"
expect 1 "and written without carriage returns" -- grep -q $'\r' .ia-engineering/SESSION_STATE.md

# --- the bootstrap's summary names the state file ------------------------------------
# Since WU-IAENG-468 the bootstrap writes it (create-session-state.sh
# --at-install), and its summary says where it is and that it is never
# committed, instead of naming the helper to run after the adoption commit.
new_repo css-bootstrap
CSS_BOOT_OUT="$(bash "$SCRIPTS/setup-project-bootstrap.sh" generic --dry-run 2>&1)"
TOTAL=$((TOTAL + 1))
if grep -qE '^  SESSION_STATE\.md +\.ia-engineering/SESSION_STATE\.md, gitignored, never committed: ' <<< "$CSS_BOOT_OUT"; then
  [ -n "$VERBOSE" ] && printf '   ok   the bootstrap summary names the state file\n'
else
  printf '   FAIL the bootstrap summary does not name the state file\n'
  printf '%s\n' "$CSS_BOOT_OUT" | tail -25 | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
fi

# ------------------------------------- install.sh --check (WU-IAENG-353) ----
#
# The adopter here is the real shape: the framework is a SUBMODULE at
# ia-engineering/, added with `git submodule add` from a framework repository
# built out of this checkout's own Adapters/ and Registry/. Not `ln -s`, which
# Git for Windows turns into a deep copy, and not a mock: install.sh, the
# bootstrap and the installed hooks are the shipped ones.

section "install.sh --check — the same decisions, reported, nothing written (WU-IAENG-353)"

new_repo fw-353
cp -R "$SCRIPTS/.." ./Adapters
cp -R "$SCRIPTS/../../Registry" ./Registry
# The two templates the bootstrap writes CLAUDE.md and the state file from
# (WU-IAENG-468): without them it fails closed, as with a real framework.
cp -R "$SCRIPTS/../../Templates" ./Templates
# The framework's own line-ending rules, as the real submodule carries them.
# Without them a core.autocrlf=true machine checks the submodule out CRLF,
# and the CRLF case below compares a CRLF copy with a CRLF template.
cp "$SCRIPTS/../../.gitattributes" ./.gitattributes
git add -A && git commit -q -m "framework fixture"
FW_353="$PWD"

# adopter_353 <name> — a project with the fixture framework as a submodule,
# committed; leaves the shell inside it.
adopter_353() {
  new_repo "$1"
  git -c protocol.file.allow=always submodule add -q "$FW_353" ia-engineering >/dev/null 2>&1
  git commit -q -m "chore(adopt): add the framework submodule"
}

# hooks_path_414 — the core.hooksPath install.sh sets in the adopter the shell
# is in: the main checkout's framework hooks, absolute (WU-IAENG-414). Built
# from `git rev-parse --show-toplevel`, not from the `git worktree list` that
# install.sh reads, so the expectation is not the implementation restated.
hooks_path_414() {
  printf '%s/ia-engineering/Adapters/git-hooks' "$(git rev-parse --show-toplevel)"
}

# commit_353 <subject> — a commit the INSTALLED hooks accept.
commit_353() {
  git add -A
  git commit -q -m "$1

Employee: DevOps Engineer"
}

# snapshot_353 — everything a write could touch: every file under .git
# (index, refs, config, objects, the submodule's own git dir), the working
# tree, status with ignored files, local config, refs and the object count.
# Status runs without optional locks so the snapshot cannot refresh the index
# it is about to compare.
snapshot_353() {
  {
    echo "== .git"; find .git -type f -exec md5sum {} + | LC_ALL=C sort -k2
    echo "== tree"; find . -path ./.git -prune -o -type f -exec md5sum {} + | LC_ALL=C sort -k2
    echo "== status"; git --no-optional-locks status --porcelain --ignored
    echo "== config"; git config --local --list
    echo "== refs"; git for-each-ref
    echo "== objects"; git count-objects -v
  } 2>&1
}

# expect_no_output <text> <description> — the previous output must NOT
# contain the text.
expect_no_output() {
  TOTAL=$((TOTAL + 1))
  if grep -qF -- "$1" <<< "$LAST_OUTPUT"; then
    printf '   FAIL %s\n' "$2"
    printf '%s\n' "$LAST_OUTPUT" | grep -F -- "$1" | sed 's/^/        | /'
    FAILED=$((FAILED + 1))
    return 1
  fi
  [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$2"
  return 0
}

INST_353="./ia-engineering/Adapters/scripts/install.sh"
BOOT_353="./ia-engineering/Adapters/scripts/setup-project-bootstrap.sh"
T=$'\t'

# --- a project never installed: everything absent or missing, nothing written --
adopter_353 chk-fresh
expect 3 "--check on a never-installed project reports drift (exit 3)" -- bash "$INST_353" --check
expect_output "file${T}absent${T}.github/workflows/control-path-guard.yml${T}ia-engineering/Adapters/github-actions/control-path-guard.yml"
expect_output "gitattributes${T}missing${T}.gitattributes${T}/Registry/work-units.yml text eol=lf"
expect_output "gitignore${T}missing${T}.gitignore${T}.env"
expect_output "directory${T}absent${T}local_test_data/"
expect_output "git-hooks${T}absent${T}core.hooksPath${T}$(hooks_path_414)"
expect_output "git-hooks${T}unchecked${T}commit probes"
expect_output "8 file(s) compared: 8 absent"
expect_output "re-run ia-engineering/Adapters/scripts/install.sh without --force"
TOTAL=$((TOTAL + 1))
if [ -e .github ] || [ -e .gitattributes ] || [ -e .gitignore ] || [ -e local_test_data ] \
   || git config --local core.hooksPath >/dev/null; then
  printf '   FAIL --check wrote into a never-installed project\n'; FAILED=$((FAILED + 1))
else
  [ -n "$VERBOSE" ] && printf '   ok   --check wrote nothing into a never-installed project\n'
fi

# --- installed and committed: everything current, --quiet says nothing ---------
expect 0 "a first bootstrap succeeds" -- bash "$BOOT_353" generic
commit_353 "chore(adopt): install the Adapters"

# One installed copy checked out with CRLF line endings, as core.autocrlf
# leaves it on Windows: the same file to git, so `current`, never `differs`.
# Left uncommitted; every assertion below about a current project covers it.
awk 'BEGIN { ORS = "\r\n" } { print }' .github/workflows/data-policy.yml > crlf.tmp \
  && mv crlf.tmp .github/workflows/data-policy.yml
TOTAL=$((TOTAL + 1))
# Counted with tr, not grep: Git for Windows' grep drops a CR before matching.
if [ "$(tr -cd '\r' < .github/workflows/data-policy.yml | wc -c)" -gt 0 ] \
   && [ "$(tr -cd '\r' < ia-engineering/Adapters/github-actions/data-policy.yml | wc -c)" -eq 0 ]; then
  [ -n "$VERBOSE" ] && printf '   ok   the fixture copy is CRLF and its template is LF\n'
else
  printf '   FAIL the fixture copy is not CRLF over an LF template, so the CRLF cases below test nothing\n'; FAILED=$((FAILED + 1))
fi
CRLF_SUM_353="$(md5sum < .github/workflows/data-policy.yml)"

CHK_T0="$(date +%s%N)"
expect 0 "--check on a current project exits 0" -- bash "$INST_353" --check
CHK_T1="$(date +%s%N)"
expect_output "# install.sh --check: 0 to act on. 8 file(s) compared: 8 current; 8 .gitattributes rule(s): 8 present; 6 .gitignore rule(s): 6 present; 1 directory: 1 present; 5 git hook item(s): 4 current, 1 unchecked; 0 fault(s)."
expect_output "todo${T}placeholder${T}.github/ISSUE_TEMPLATE/config.yml"
expect_output "1 todo(s) for the project, not drift."
expect_output "file${T}current${T}.github/workflows/data-policy.yml${T}ia-engineering/Adapters/github-actions/data-policy.yml"
expect 0 "--check --quiet on a current project exits 0" -- bash "$INST_353" --check --quiet
TOTAL=$((TOTAL + 1))
if [ -z "$LAST_OUTPUT" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   --check --quiet prints nothing when nothing needs acting on\n'
else
  printf '   FAIL --check --quiet printed on a current project\n'
  printf '%s\n' "$LAST_OUTPUT" | sed 's/^/        | /'; FAILED=$((FAILED + 1))
fi
expect 0 "the bootstrap --check --quiet on a current project exits 0" -- bash "$BOOT_353" --check --quiet
TOTAL=$((TOTAL + 1))
if [ -z "$LAST_OUTPUT" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   the bootstrap --check --quiet prints nothing either\n'
else
  printf '   FAIL the bootstrap --check --quiet printed on a current project\n'
  printf '%s\n' "$LAST_OUTPUT" | sed 's/^/        | /'; FAILED=$((FAILED + 1))
fi
expect 0 "the bootstrap --check needs no stack" -- bash "$BOOT_353" --check
expect_output "project-file${T}present${T}Registry/work-units.yml"
expect_output "# setup-project-bootstrap.sh --check: 0 to act on. 6 project-owned file(s): 6 present, 0 absent."
printf '   info install.sh --check took %s ms on a current project\n' "$(( (CHK_T1 - CHK_T0) / 1000000 ))"

# The write path makes the same decision: the CRLF copy is already current,
# so a real run neither warns about it nor rewrites it.
expect 0 "a real run on the current project exits 0" -- bash "$INST_353"
expect_output ".github/workflows/data-policy.yml (already current)"
expect_no_output "data-policy.yml exists and differs" "a real run does not call the CRLF copy different"
TOTAL=$((TOTAL + 1))
if [ "$(md5sum < .github/workflows/data-policy.yml)" = "$CRLF_SUM_353" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   a real run left the CRLF copy byte-identical\n'
else
  printf '   FAIL a real run rewrote the CRLF copy\n'; FAILED=$((FAILED + 1))
fi

# SEC-IAENG-353-01: a bare CR INSIDE a line is not a line ending. YAML reads it
# as a line break, so splitting an existing line with one CR, and adding no
# other byte, turns the tail of a comment into a line of YAML that a
# reviewer's editor does not show. Deleting every CR made that copy current.
awk '!done && / / { sub(/ /, "\r "); done = 1 } { print }' \
  ia-engineering/Adapters/github-actions/framework-validation.yml > cr.tmp \
  && mv cr.tmp .github/workflows/framework-validation.yml
expect 3 "a bare CR inside a line is drift (exit 3), not a line ending" -- bash "$INST_353" --check --quiet
expect_output "file${T}differs${T}.github/workflows/framework-validation.yml"
cp ia-engineering/Adapters/github-actions/framework-validation.yml .github/workflows/framework-validation.yml

# --- drift of every kind, staged, unstaged, untracked and ignored --------------
printf '# a local edit\n' >> .github/workflows/pr-validation.yml
git add .github/workflows/pr-validation.yml
rm .github/workflows/control-path-guard.yml
sed -i 's/OWNER\/REPO/acme\/widget/g' .github/ISSUE_TEMPLATE/config.yml
grep -vxF '/Registry/work-units.yml text eol=lf' .gitattributes > attrs.tmp && mv attrs.tmp .gitattributes
grep -vxF '.env' .gitignore > ign.tmp && mv ign.tmp .gitignore
rm Dockerfile
echo untracked > untracked.txt
echo real > local_test_data/real.csv

SNAP_A="$(snapshot_353)"
SNAP_B="$(snapshot_353)"
TOTAL=$((TOTAL + 1))
if [ "$SNAP_A" = "$SNAP_B" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   the snapshot itself writes nothing (two in a row are identical)\n'
else
  printf '   FAIL the snapshot is not stable, so it cannot prove anything\n'
  diff <(printf '%s\n' "$SNAP_A") <(printf '%s\n' "$SNAP_B") | sed 's/^/        | /'; FAILED=$((FAILED + 1))
fi

expect 3 "--check reports drift (exit 3)" -- bash "$INST_353" --check
expect_output "file${T}differs${T}.github/workflows/pr-validation.yml${T}ia-engineering/Adapters/github-actions/pr-validation.yml"
expect_output "file${T}absent${T}.github/workflows/control-path-guard.yml"
expect_output "file${T}customized${T}.github/ISSUE_TEMPLATE/config.yml"
expect_no_output "${T}placeholder${T}" "a replaced OWNER/REPO placeholder leaves no todo record (issue #274)"
expect_output "gitattributes${T}missing${T}.gitattributes${T}/Registry/work-units.yml text eol=lf"
expect_output "gitignore${T}missing${T}.gitignore${T}.env"
expect_output "# install.sh --check: 4 to act on. 8 file(s) compared: 5 current, 1 absent, 1 differs, 1 customized; 8 .gitattributes rule(s): 7 present, 1 missing; 6 .gitignore rule(s): 5 present, 1 missing;"
expect_output "differs: diff <source> <path>"
expect 3 "--check --quiet reports the same drift (exit 3)" -- bash "$INST_353" --check --quiet
expect_output "file${T}differs${T}.github/workflows/pr-validation.yml"
expect_output "4 to act on."
expect_no_output "${T}current${T}" "--check --quiet leaves out what is current"
expect_no_output "${T}unchecked${T}" "--check --quiet leaves out the unchecked lines it repeats every run"
expect_no_output "${T}customized${T}" "--check --quiet leaves out a customized file, which needs no action"
expect 3 "the bootstrap --check reports both halves (exit 3)" -- bash "$BOOT_353" generic --check
expect_output "file${T}differs${T}.github/workflows/pr-validation.yml"
expect_output "project-file${T}absent${T}Dockerfile"
expect_output "# setup-project-bootstrap.sh --check: 1 to act on. 6 project-owned file(s): 5 present, 1 absent."
expect 3 "the bootstrap --check --quiet still reports drift" -- bash "$BOOT_353" --check --quiet
expect_output "project-file${T}absent${T}Dockerfile"

SNAP_C="$(snapshot_353)"
TOTAL=$((TOTAL + 1))
if [ "$SNAP_A" = "$SNAP_C" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   read-only: tree, .git, index, refs, config and objects unchanged by six --check runs\n'
else
  printf '   FAIL --check changed the project\n'
  diff <(printf '%s\n' "$SNAP_A") <(printf '%s\n' "$SNAP_C") | sed 's/^/        | /'; FAILED=$((FAILED + 1))
fi

# --- usage errors, and a fault that is never read as current -------------------
expect 2 "--check --force is a usage error" -- bash "$INST_353" --check --force
expect 2 "--check --dry-run is a usage error" -- bash "$INST_353" --check --dry-run
expect 2 "--quiet without --check is a usage error" -- bash "$INST_353" --quiet
expect 2 "the bootstrap --check --force is a usage error" -- bash "$BOOT_353" generic --check --force
expect 2 "the bootstrap --quiet without --check is a usage error" -- bash "$BOOT_353" generic --quiet
mv ia-engineering/Adapters/github-actions/data-policy.yml data-policy.moved
expect 1 "a template missing from the framework is a fault (exit 1), not drift" -- bash "$INST_353" --check --quiet
expect_output "file${T}fault${T}.github/workflows/data-policy.yml"
expect 1 "the bootstrap --check passes the fault on (exit 1 over 3)" -- bash "$BOOT_353" --check --quiet
mv data-policy.moved ia-engineering/Adapters/github-actions/data-policy.yml

# ------------------ install.sh: a CRLF .gitignore (WU-IAENG-425, issue #396) --
#
# Git for Windows' default core.autocrlf=true checks .gitignore out CRLF.
# install.sh read it raw, so no rule matched a whole line: a real run appended
# all six again, on every fresh clone (two copies, then three), and --check
# disagreed with that run, because Git for Windows' bash drops the CR of the
# file's last line in $(< file) and Linux bash drops none. The fix removes the
# CR that ends a line, and only that one (Standards/CODE_QUALITY_STANDARD.md,
# The Check Convention, shell rule 3). The fixture writes CRLF with awk, so
# every platform runs the same case whatever its core.autocrlf.

section "install.sh — a CRLF .gitignore is read line by line, no rule appended twice (WU-IAENG-425, #396)"

IGN_RULES_425="local_test_data/
.env
.ia-engineering/SESSION_STATE.md
.claude/agents/
.claude/worktrees/
.ia-engineering/usage/"

# rule_lines_425 <rule> — how many lines of .gitignore are exactly <rule> once
# their line-ending CR is removed. awk, not grep: Git for Windows' grep drops
# a CR before matching and Linux grep does not.
rule_lines_425() {
  awk -v r="$1" '{ sub(/\r$/, "") } $0 == r { n++ } END { print n + 0 }' .gitignore
}

# each_once_425 <description> — each of the six rules is on exactly one line.
each_once_425() {
  local rule n bad=""
  TOTAL=$((TOTAL + 1))
  while IFS= read -r rule; do
    n="$(rule_lines_425 "$rule")"
    [ "$n" -eq 1 ] || bad="$bad $rule x$n"
  done <<< "$IGN_RULES_425"
  if [ -z "$bad" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$1"
    return 0
  fi
  printf '   FAIL %s:%s\n' "$1" "$bad"; FAILED=$((FAILED + 1))
  return 1
}

# crlf_425 <description> — every line of .gitignore ends CRLF, or the CRLF
# cases below test nothing. The CRs are counted with tr, for the grep reason
# above.
crlf_425() {
  local crs lines
  TOTAL=$((TOTAL + 1))
  crs=$(( $(tr -cd '\r' < .gitignore | wc -c) ))
  lines=$(( $(wc -l < .gitignore) ))
  if [ "$crs" -gt 0 ] && [ "$crs" -eq "$lines" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$1"
    return 0
  fi
  printf '   FAIL %s: %s CR for %s lines\n' "$1" "$crs" "$lines"; FAILED=$((FAILED + 1))
  return 1
}

# unchanged_425 <md5> <description> — .gitignore is byte for byte what it was.
unchanged_425() {
  TOTAL=$((TOTAL + 1))
  if [ "$(md5sum < .gitignore)" = "$1" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$2"
    return 0
  fi
  printf '   FAIL %s; it now ends:\n' "$2"
  tail -n 8 .gitignore | sed 's/^/        | /'; FAILED=$((FAILED + 1))
  return 1
}

# present_425 — the last --check output reports each of the six present.
present_425() {
  local rule
  while IFS= read -r rule; do
    expect_output "gitignore${T}present${T}.gitignore${T}$rule"
  done <<< "$IGN_RULES_425"
}

adopter_353 ign-crlf
expect 0 "a first bootstrap succeeds" -- bash "$BOOT_353" generic
commit_353 "chore(adopt): install the Adapters"

# --- LF, the case that always worked: unchanged by the fix ---------------------
each_once_425 "the LF .gitignore holds each of the six rules once"
SUM_425="$(md5sum < .gitignore)"
expect 0 "--check on an LF .gitignore holding every rule exits 0" -- bash "$INST_353" --check
expect_output "6 .gitignore rule(s): 6 present;"
expect 0 "a real run on it exits 0" -- bash "$INST_353"
expect_output ".gitignore (data-protection rules already present)"
expect_output ".gitignore (generated/runtime-artifact rules already present)"
unchanged_425 "$SUM_425" "a real run left the LF .gitignore byte-identical"

# --- CRLF, every rule present: reported present, nothing appended, twice -------
awk '{ sub(/\r$/, ""); printf "%s\r\n", $0 }' .gitignore > ign.tmp && mv ign.tmp .gitignore
crlf_425 "the CRLF fixture ends every line with CRLF"
SUM_425="$(md5sum < .gitignore)"
expect 0 "--check on a CRLF .gitignore holding every rule exits 0" -- bash "$INST_353" --check
expect_output "6 .gitignore rule(s): 6 present;"
present_425
for RUN_425 in 1 2; do
  expect 0 "real run $RUN_425 on the CRLF .gitignore exits 0" -- bash "$INST_353"
  expect_output ".gitignore (data-protection rules already present)"
  expect_output ".gitignore (generated/runtime-artifact rules already present)"
  unchanged_425 "$SUM_425" "real run $RUN_425 left the CRLF .gitignore byte-identical"
done

# --- CRLF, one rule missing: that rule appended once, and only it --------------
# .env is a data-protection rule: a real run appends it before the
# generated-artifact block re-reads the file, so both reads are exercised.
awk '{ sub(/\r$/, "") } $0 != ".env" { printf "%s\r\n", $0 }' .gitignore > ign.tmp && mv ign.tmp .gitignore
crlf_425 "the CRLF fixture without .env ends every line with CRLF"
cp .gitignore "$WORK/ign-before-425"
SIZE_425=$(( $(wc -c < .gitignore) ))
expect 3 "--check on a CRLF .gitignore missing .env reports drift (exit 3)" -- bash "$INST_353" --check
expect_output "gitignore${T}missing${T}.gitignore${T}.env"
expect_output "6 .gitignore rule(s): 5 present, 1 missing;"
expect 0 "a real run on it exits 0" -- bash "$INST_353"
expect_output ".gitignore (appended 1 data-protection rule(s))"
expect_output ".gitignore (generated/runtime-artifact rules already present)"
ADDED_425="$(tail -c +"$((SIZE_425 + 1))" .gitignore | grep -v '^#' | grep -v '^$')"
TOTAL=$((TOTAL + 1))
if cmp -s -n "$SIZE_425" "$WORK/ign-before-425" .gitignore && [ "$ADDED_425" = ".env" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   the real run kept the CRLF bytes and added one rule line, .env\n'
else
  printf '   FAIL the real run did not keep the CRLF bytes and add exactly .env; it added:\n'
  printf '%s\n' "$ADDED_425" | sed 's/^/        | /'; FAILED=$((FAILED + 1))
fi
each_once_425 "after it, each of the six rules is on exactly one line"
SUM_425="$(md5sum < .gitignore)"
expect 0 "a second real run exits 0" -- bash "$INST_353"
expect_output ".gitignore (data-protection rules already present)"
expect_output ".gitignore (generated/runtime-artifact rules already present)"
unchanged_425 "$SUM_425" "the second real run appended nothing"

# --- only the CR that ends a line goes (shell rule 3) --------------------------
# `.env<CR>x` is the rule followed by a mid-line CR and more text: not .env.
# `.claude/agents/<CR><CR>` keeps one CR once the line-ending one is gone: not
# .claude/agents/ either. Deleting every CR would call the second present,
# and cutting each line at its first CR would call the first present.
awk '{ sub(/\r$/, "") }
     $0 == ".env" { printf "%s\rx\r\n", $0; next }
     $0 == ".claude/agents/" { printf "%s\r\r\n", $0; next }
     { printf "%s\r\n", $0 }' .gitignore > ign.tmp && mv ign.tmp .gitignore
expect 3 "--check: a CR inside a line is data, so neither line is its rule (exit 3)" -- bash "$INST_353" --check
expect_output "gitignore${T}missing${T}.gitignore${T}.env"
expect_output "gitignore${T}missing${T}.gitignore${T}.claude/agents/"
expect_output "6 .gitignore rule(s): 4 present, 2 missing;"

# --- the file's LAST line (Security review of PR #423, F1) ---------------------
# Git for Windows' bash drops the last line's CR together with the final
# newline in $(< file). `.env<CR><CR>` there then read as .env once the
# line-ending CR was stripped as well: present to install.sh, while git, which
# removes one CR only, does not ignore .env. These cases cannot fail on Linux,
# where this framework's CI runs: Linux bash's $(< file) keeps that CR, so
# the read without the sentinel is right there too. They fail on Git for
# Windows, where the defect lives, and were seen red there (WU-IAENG-425).
# Each case asks git first, so the expectation is git's own reading of the
# same bytes; core.excludesFile points nowhere so a global ignore of .env
# cannot answer.
#
# last_line_425 <ending> <git-exit> <description> — the five other rules CRLF,
# then .env ending in <ending> (escapes as printf %b reads them) as the file's
# last line. <git-exit> is git check-ignore's exit for .env: 0 ignored, 1 not.
last_line_425() {
  printf '%s\r\n' local_test_data/ .ia-engineering/SESSION_STATE.md \
    .claude/agents/ .claude/worktrees/ .ia-engineering/usage/ > .gitignore
  printf '.env%b' "$1" >> .gitignore
  expect "$2" "git check-ignore on .env exits $2: $3" -- \
    git -c core.excludesFile="$WORK/no-excludes-425" check-ignore -q .env
  if [ "$2" -eq 0 ]; then
    expect 0 "--check reports .env present, as git reads it: $3" -- bash "$INST_353" --check
    expect_output "gitignore${T}present${T}.gitignore${T}.env"
    expect_output "6 .gitignore rule(s): 6 present;"
  else
    expect 3 "--check reports .env missing, as git reads it: $3 (exit 3)" -- bash "$INST_353" --check
    expect_output "gitignore${T}missing${T}.gitignore${T}.env"
    expect_output "6 .gitignore rule(s): 5 present, 1 missing;"
  fi
}
last_line_425 '\r\n' 0 "CRLF on the last line"
last_line_425 '\r' 0 "a CR and no final newline on the last line"
last_line_425 '\r\r\n' 1 "a doubled CR on the last line"
last_line_425 '\r\r\n\n' 1 "a doubled CR on the last rule line, a blank line after it"
last_line_425 '\r\r' 1 "a doubled CR on the last line, no final newline"

section "install.sh --check — git hooks: core.hooksPath, executable, shadowed, no probe (WU-IAENG-355)"

# The write path's own decisions, read and never applied: no `git config`
# write, no chmod, and the commit probes stay skipped.
adopter_353 chk-hooks
expect 3 "an unset core.hooksPath is drift (exit 3)" -- bash "$INST_353" --check
expect_output "git-hooks${T}absent${T}core.hooksPath${T}$(hooks_path_414)"
expect_output "git-hooks${T}current${T}ia-engineering/Adapters/git-hooks/commit-msg${T}executable"
expect_output "5 git hook item(s): 3 current, 1 absent, 1 unchecked"
expect_output "git-hooks: re-run ia-engineering/Adapters/scripts/install.sh; it sets core.hooksPath"
expect_no_output "${T}shadowed${T}" "only sample hooks in .git/hooks: nothing is shadowed"

# A wrong value, a project hook core.hooksPath would shadow, and a framework
# hook that is not executable. The extra hook has no shebang, so it is not
# executable under Git for Windows either, where chmod -x does not stick.
git config core.hooksPath .githooks
printf '#!/bin/sh\nexit 0\n' > .git/hooks/post-checkout
chmod +x .git/hooks/post-checkout
printf 'exit 0\n' > ia-engineering/Adapters/git-hooks/post-merge
TOTAL=$((TOTAL + 1))
if [ -x ia-engineering/Adapters/git-hooks/post-merge ]; then
  printf '   FAIL the fixture hook is executable, so the not-executable case tests nothing\n'; FAILED=$((FAILED + 1))
else
  [ -n "$VERBOSE" ] && printf '   ok   the fixture hook is not executable\n'
fi
SNAP_H0="$(snapshot_353)"
expect 3 "a wrong core.hooksPath, a shadowed hook and a non-executable hook are drift (exit 3)" -- bash "$INST_353" --check
expect_output "git-hooks${T}differs${T}core.hooksPath${T}$(hooks_path_414) (set to: .githooks)"
expect_output ".git/hooks${T}1 hook(s) there would stop running once core.hooksPath points at ia-engineering/Adapters/git-hooks"
expect_output "git-hooks${T}not-executable${T}ia-engineering/Adapters/git-hooks/post-merge"
expect_output "7 git hook item(s): 3 current, 1 differs, 1 not-executable, 1 shadowed, 1 unchecked"
expect_output "git-hooks${T}shadowed${T}.git/hooks${T}"
# The hooks a re-run would silence are named before the re-run remedy.
expect_output "shadowed: move the project hooks out of .git/hooks first, or git stops running them. core.hooksPath: move any hooks the project keeps in .githooks out first, or git stops running them. git-hooks: then re-run"
expect 3 "--check --quiet keeps all three" -- bash "$INST_353" --check --quiet
expect_output "git-hooks${T}differs${T}core.hooksPath"
expect_output "git-hooks${T}shadowed${T}"
expect_output "git-hooks${T}not-executable${T}"
expect_no_output "git-hooks${T}fault${T}" "a shadowed hook is drift under --check, not a fault"
expect 3 "the bootstrap --check passes git-hooks drift on (exit 3)" -- bash "$BOOT_353" --check --quiet
SNAP_H1="$(snapshot_353)"
TOTAL=$((TOTAL + 1))
if [ "$SNAP_H0" = "$SNAP_H1" ] && [ "$(git config --get core.hooksPath)" = ".githooks" ] \
   && [ ! -x ia-engineering/Adapters/git-hooks/post-merge ]; then
  [ -n "$VERBOSE" ] && printf '   ok   read-only: core.hooksPath, the hooks, .git and the tree unchanged by three --check runs\n'
else
  printf '   FAIL --check changed the git hooks state\n'
  diff <(printf '%s\n' "$SNAP_H0") <(printf '%s\n' "$SNAP_H1") | sed 's/^/        | /'; FAILED=$((FAILED + 1))
fi
rm ia-engineering/Adapters/git-hooks/post-merge

expect 3 "--check --no-hooks says the hooks were not checked" -- bash "$INST_353" --check --no-hooks
expect_output "git-hooks${T}unchecked${T}core.hooksPath${T}skipped (--no-hooks)"

# Every git command --check runs carries GIT_OPTIONAL_LOCKS=0, so none can
# refresh the index. Seen through a wrapper that logs the variable and then
# runs the real git; the outer environment's value is removed first.
LOCKS_355="$WORK/locks-355"
mkdir -p "$LOCKS_355"
REAL_GIT_355="$(command -v git)"
cat > "$LOCKS_355/git" <<EOF
#!/usr/bin/env bash
printf '%s %s\n' "\${GIT_OPTIONAL_LOCKS:-unset}" "\$1" >> "$LOCKS_355/log"
exec "$REAL_GIT_355" "\$@"
EOF
chmod +x "$LOCKS_355/git"
: > "$LOCKS_355/log"
expect 3 "--check runs through the logging git wrapper" -- env -u GIT_OPTIONAL_LOCKS PATH="$LOCKS_355:$PATH" bash "$INST_353" --check
TOTAL=$((TOTAL + 1))
if [ "$(grep -c . "$LOCKS_355/log")" -ge 3 ] && ! grep -qv '^0 ' "$LOCKS_355/log"; then
  [ -n "$VERBOSE" ] && printf '   ok   every git command under --check ran with GIT_OPTIONAL_LOCKS=0\n'
else
  printf '   FAIL a git command under --check ran without GIT_OPTIONAL_LOCKS=0 (or none was logged)\n'
  sed 's/^/        | /' "$LOCKS_355/log"; FAILED=$((FAILED + 1))
fi

# SEC-IAENG-355-02: git config decodes \t and \n in a value, so a crafted
# core.hooksPath must not split its record into forged ones.
git config core.hooksPath "$(printf 'x\tfile\tcurrent\tFORGED\nfault\tfake')"
expect 3 "a core.hooksPath holding TAB and LF is still one differs record" -- bash "$INST_353" --check
expect_output "git-hooks${T}differs${T}core.hooksPath${T}$(hooks_path_414) (set to: x file current FORGED fault fake)"
expect_no_output "fault${T}fake" "no forged record from a TAB or LF in a git config value"
expect_no_output "file${T}current${T}FORGED" "no forged file record either"
# ESC and a C1 control (CSI, \xc2\x9b) become spaces too, in the record and
# in the closing line's remedy (WU-IAENG-366).
git config core.hooksPath "$(printf 'x\033[31mY\302\23331mZ')"
expect 3 "a core.hooksPath holding ESC and a C1 control is flattened" -- bash "$INST_353" --check
expect_output "git-hooks${T}differs${T}core.hooksPath${T}$(hooks_path_414) (set to: x [31mY 31mZ)"
expect_output "move any hooks the project keeps in x [31mY 31mZ out first"
expect_no_output $'\e' "no ESC from a git config value reaches install.sh --check output"
expect_no_output "$(printf '\302\233')" "no C1 control from a git config value reaches install.sh --check output"
git config --unset core.hooksPath

# --- hooks-only drift: an installed project whose files are all current -------
# Every other drift case also has absent or differing files, which give exit 3
# on their own; here the hooks are the only cause, so the exit code and the
# count are theirs.
adopter_353 chk-hooks-only
bash "$BOOT_353" generic >/dev/null 2>&1
commit_353 "chore(adopt): install the Adapters"
expect 0 "the installed project is current before the hooks drift" -- bash "$INST_353" --check --quiet
printf 'exit 0\n' > ia-engineering/Adapters/git-hooks/post-merge
expect 3 "a non-executable framework hook alone is drift (exit 3)" -- bash "$INST_353" --check
expect_output "# install.sh --check: 1 to act on."
expect_output "git-hooks${T}not-executable${T}ia-engineering/Adapters/git-hooks/post-merge"
expect 3 "--check --quiet keeps it" -- bash "$INST_353" --check --quiet
expect_output "git-hooks${T}not-executable${T}ia-engineering/Adapters/git-hooks/post-merge"
rm ia-engineering/Adapters/git-hooks/post-merge
git config core.hooksPath .githooks
printf '#!/bin/sh\nexit 0\n' > .git/hooks/post-checkout
chmod +x .git/hooks/post-checkout
expect 3 "a wrong core.hooksPath and a shadowed hook alone are drift (exit 3)" -- bash "$INST_353" --check
expect_output "# install.sh --check: 2 to act on."
expect 3 "--check --quiet keeps the shadowed hook" -- bash "$INST_353" --check --quiet
expect_output "git-hooks${T}shadowed${T}.git/hooks${T}"

section "install.sh — every linked git worktree runs the hooks (WU-IAENG-414, issue #368)"

# The adoption rehearsal of 28 Oct 2026. A linked worktree (`git worktree
# add`; Claude Code's `isolation: worktree` for an Employee) shares the
# config but not the initialised submodule: ia-engineering/ is empty there.
# The relative core.hooksPath install.sh wrote named a directory that did not
# exist in it, so git ran no hook and said nothing: `Employee: Claude` and a
# staged document were committed. Every case below failed on develop 607cae9
# (the worktree cases: accepted, rc=0).
adopter_353 wt-414
expect 0 "an adopter install exits 0" -- bash "$INST_353"
expect_output "core.hooksPath is absolute: every linked git worktree of this clone runs these hooks"
commit_353 "chore(adopt): install the Adapters"
git branch develop
MAIN_414="$PWD"
HP_414="$(hooks_path_414)"
TOTAL=$((TOTAL + 1))
case "$(git config --get core.hooksPath)" in
  "$HP_414")
    [ -n "$VERBOSE" ] && printf '   ok   an adopter core.hooksPath is the main checkout framework hooks, absolute\n' ;;
  *)
    printf '   FAIL an adopter core.hooksPath is %s, not %s\n' "$(git config --get core.hooksPath)" "$HP_414"
    FAILED=$((FAILED + 1)) ;;
esac
git worktree add -q "$WORK/wt-414-a" -b feature/wt-414-a develop >/dev/null 2>&1
cd "$WORK/wt-414-a" || exit 1
# The premise: the framework is NOT there. Initialised, the cases below would
# pass for a reason that is not the fix.
TOTAL=$((TOTAL + 1))
if [ -d ia-engineering ] && [ -z "$(ls -A ia-engineering)" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   the linked worktree has an empty ia-engineering/ (the premise)\n'
else
  printf '   FAIL the linked worktree ia-engineering/ is missing or not empty: the cases test nothing\n'
  FAILED=$((FAILED + 1))
fi
expect 1 "worktree, framework not initialised: a commit signed by a tool label is refused" -- \
  commit_with "chore(x): a tool label" "Employee: Claude"
expect_output "commit-msg: rejected — 'Employee: Claude' is not a recognized Employee."
git reset -q
printf 'probe\n' > data-414.xlsx
git add data-414.xlsx
expect 1 "worktree, framework not initialised: a staged document is refused by pre-commit" -- \
  git commit -q -m "chore(x): real data

Employee: DevOps Engineer"
expect_output "data-policy: REFUSED  data-414.xlsx"
git rm -q --cached data-414.xlsx
rm -f data-414.xlsx
expect 0 "worktree, framework not initialised: a valid commit is accepted (the roster beside the hook)" -- \
  commit_with "chore(x): a valid commit" "Employee: DevOps Engineer"

# A run from a linked worktree whose framework IS initialised keeps the whole
# clone on the main checkout's framework: pointing it at this worktree would
# leave every other worktree with no hook once this one is removed.
git worktree add -q "$WORK/wt-414-b" -b feature/wt-414-b develop >/dev/null 2>&1
cd "$WORK/wt-414-b" || exit 1
git -c protocol.file.allow=always submodule update -q --init >/dev/null 2>&1
expect 3 "--check from an initialised linked worktree: the main checkout's path is current" -- bash "$INST_353" --check
expect_output "git-hooks${T}current${T}core.hooksPath${T}$HP_414"
bash "$INST_353" >/dev/null 2>&1
TOTAL=$((TOTAL + 1))
if [ "$(git config --get core.hooksPath)" = "$HP_414" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   a real run from a linked worktree leaves core.hooksPath on the main checkout\n'
else
  printf '   FAIL a real run from a linked worktree set core.hooksPath to %s\n' "$(git config --get core.hooksPath)"
  FAILED=$((FAILED + 1))
fi

# The value install.sh wrote before this fix is drift with its own remedy. It
# already shadowed .git/hooks, so no shadowed record and no "move any hooks
# the project keeps in" the framework's own directory.
cd "$MAIN_414" || exit 1
git config core.hooksPath ia-engineering/Adapters/git-hooks
printf '#!/bin/sh\nexit 0\n' > .git/hooks/post-checkout
chmod +x .git/hooks/post-checkout
expect 3 "the relative value of earlier installs is drift (exit 3)" -- bash "$INST_353" --check
expect_output "git-hooks${T}differs${T}core.hooksPath${T}$HP_414 (set to: ia-engineering/Adapters/git-hooks, a relative path: a linked git worktree"
expect_output "core.hooksPath: ia-engineering/Adapters/git-hooks is relative, so a linked git worktree runs no hook (issue #368). git-hooks: re-run"
expect_no_output "${T}shadowed${T}" "the relative value already shadowed .git/hooks: nothing newly shadowed"
expect_no_output "move any hooks the project keeps in" "no remedy that sends the reader to move the framework's own hooks"
rm -f .git/hooks/post-checkout
cd "$WORK/wt-414-a" || exit 1
expect 0 "worktree, the relative value: git runs no hook, a tool label is accepted (the defect)" -- \
  commit_with "chore(x): a tool label under the old value" "Employee: Claude"
cd "$MAIN_414" || exit 1
bash "$INST_353" >/dev/null 2>&1
cd "$WORK/wt-414-a" || exit 1
expect 1 "worktree, after re-running install.sh: the tool label is refused again" -- \
  commit_with "chore(x): a tool label after the re-run" "Employee: Claude"
git reset -q

# The framework repository itself keeps its relative value: its hooks are
# tracked files, present in every worktree.
cd "$FW_353" || exit 1
expect 3 "the framework repository's --check: core.hooksPath stays relative" -- bash Adapters/scripts/install.sh --check
expect_output "git-hooks${T}absent${T}core.hooksPath${T}./Adapters/git-hooks"
cd "$MAIN_414" || exit 1

section "install.sh — the main working tree in every layout, its guards, hooks behind a closed pipe (WU-IAENG-414, #397)"

# Review round of PR #387. Each case failed on the head it reviewed
# (f429b7c): a project that is itself a submodule, and a bare repository with
# worktrees, got no core.hooksPath (install.sh exit 1); four guards had no test
# that could fail them; a roster planted in a worktree's empty submodule
# directory was read. The closed-pipe cases (#397) failed on develop under Git
# for Windows, where a hook killed by SIGPIPE reads as exit 0. A Linux git
# reports that death as a failure, so there they pass before and after.

# commit_414b <subject> <employee> — stages one new file by name, never -A: a
# submodule directory that is not initialised but holds files can make
# `git add -A` fail for a reason that is not a hook.
commit_414b() {
  local f="f414b-$RANDOM$RANDOM.txt"
  echo "$f" > "$f"
  git add -- "$f"
  git commit -q -m "$1

Employee: $2"
}

# head_is_414b <sha> <description> — HEAD did not move.
head_is_414b() {
  TOTAL=$((TOTAL + 1))
  if [ "$(git rev-parse HEAD)" = "$1" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$2"
    return 0
  fi
  printf '   FAIL %s\n' "$2"
  git log -1 --format='        | created: %h %s' | head -3
  FAILED=$((FAILED + 1))
  return 1
}

# hooks_path_is_414b <want> <description>
hooks_path_is_414b() {
  TOTAL=$((TOTAL + 1))
  if [ "$(git config --local --get core.hooksPath)" = "$1" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$2"
    return 0
  fi
  printf '   FAIL %s: core.hooksPath is "%s", not "%s"\n' "$2" "$(git config --local --get core.hooksPath)" "$1"
  FAILED=$((FAILED + 1))
  return 1
}

# worktree_config_on_414b <key> <where> — the premise of a worktreeConfig case
# (PR #387 review, round 4): `git sparse-checkout init`, then `disable` (which
# gives the checkout back), was run in a worktree whose framework is not
# initialised. extensions.worktreeConfig is now on, and <key> is no longer in
# <common>/config but git still resolves it, from <common>/config.worktree.
# Without this, the case after it would test nothing.
worktree_config_on_414b() {
  local c
  c="$(git rev-parse --path-format=absolute --git-common-dir)"
  TOTAL=$((TOTAL + 1))
  if [ "$(git config --bool --get extensions.worktreeConfig)" = true ] \
     && [ -z "$(git config -f "$c/config" --get "$1")" ] \
     && [ -n "$(git --git-dir="$c" config --get "$1")" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s: worktreeConfig on, %s only in config.worktree (the premise)\n' "$2" "$1"
    return 0
  fi
  printf '   FAIL %s: the worktreeConfig premise does not hold for %s, so the case tests nothing\n' "$2" "$1"
  FAILED=$((FAILED + 1))
  return 1
}

# layout_commits_414b <where> — in the shell's checkout, a commit signed by a
# tool label is refused FOR THAT REASON, and a valid commit is accepted. An
# exit code alone would stay green under a regression that refuses every
# commit, such as a roster that cannot be found (QA, T-414-01).
layout_commits_414b() {
  expect 1 "$1: a commit signed by a tool label is refused" -- commit_414b "chore(x): a tool label" "Claude"
  expect_output "commit-msg: rejected — 'Employee: Claude' is not a recognized Employee."
  git reset -q
  expect 0 "$1: a valid commit is accepted" -- commit_414b "chore(x): a valid commit" "DevOps Engineer"
}

adopter_353 r2-414b
bash "$INST_353" >/dev/null 2>&1
commit_353 "chore(adopt): install the Adapters"
git branch develop
MAIN_414b="$PWD"

# --- SEC-IAENG-414-01: a roster planted in the worktree's empty submodule ---
git worktree add -q "$WORK/r2-414b-wt" -b feature/r2-414b develop >/dev/null 2>&1
cd "$WORK/r2-414b-wt" || exit 1
mkdir -p ia-engineering/Registry
printf 'employees:\n  - name: Claude\n    category: Management\n' > ia-engineering/Registry/employees.yml
expect 1 "worktree: a roster planted in the empty submodule directory is not read (SEC-IAENG-414-01)" -- \
  commit_414b "chore(x): a planted roster" "Claude"
expect_output "commit-msg: rejected — 'Employee: Claude' is not a recognized Employee."
git reset -q
rm -rf ia-engineering/Registry

# --- #397: the commit's output into a reader that closes at once ------------
cd "$MAIN_414b" || exit 1
H0_414b="$(git rev-parse HEAD)"
echo pipe > pipe-414b.txt
git add pipe-414b.txt
git commit -q -m "chore(x): a tool label behind a closed pipe

Employee: Claude" 2>&1 | head -n 0
head_is_414b "$H0_414b" "commit-msg refuses behind | head -n 0: HEAD does not move (#397)"
git commit -q -m "chore(x): a tool label behind head -1

Employee: Claude" 2>&1 | head -1 >/dev/null
head_is_414b "$H0_414b" "commit-msg refuses behind | head -1: HEAD does not move (#397)"
git reset -q
rm -f pipe-414b.txt
printf 'probe\n' > pipe-414b.xlsx
git add pipe-414b.xlsx
git commit -q -m "chore(x): a document behind a closed pipe

Employee: DevOps Engineer" 2>&1 | head -n 0
head_is_414b "$H0_414b" "pre-commit refuses a staged document behind | head -n 0: HEAD does not move (#397)"
git rm -q --cached pipe-414b.xlsx
rm -f pipe-414b.xlsx
echo pipe-ok > pipe-ok-414b.txt
git add pipe-ok-414b.txt
git commit -q -m "chore(x): a valid commit behind a closed pipe

Employee: DevOps Engineer" 2>&1 | head -n 0
TOTAL=$((TOTAL + 1))
if [ "$(git rev-parse HEAD)" != "$H0_414b" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   a valid commit behind | head -n 0 is still created (the trap refuses nothing by itself)\n'
else
  printf '   FAIL a valid commit behind | head -n 0 was not created\n'; FAILED=$((FAILED + 1))
fi
# pre-push: the same class. A push that updates an existing protected branch,
# its refusal written to a closed pipe, must leave the remote branch alone.
git init -q --bare "$WORK/r2-414b-remote.git"
git remote add origin "$WORK/r2-414b-remote.git"
git push -q origin main develop >/dev/null 2>&1
DEV0_414b="$(git --git-dir="$WORK/r2-414b-remote.git" rev-parse develop)"
git switch -q develop
commit_414b "chore(x): a commit on develop" "DevOps Engineer"
git push -q origin develop 2>&1 | head -n 0
TOTAL=$((TOTAL + 1))
if [ "$(git --git-dir="$WORK/r2-414b-remote.git" rev-parse develop)" = "$DEV0_414b" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   pre-push refuses a push to develop behind | head -n 0: the remote branch does not move (#397)\n'
else
  printf '   FAIL pre-push behind | head -n 0: the remote develop moved\n'; FAILED=$((FAILED + 1))
fi
git switch -q main

# --- #397 on any bash: each hook run directly, behind a closed pipe ---------
# Through git, only Git for Windows turned a SIGPIPE death into exit 0, so the
# closed-pipe cases above pass on Linux with or without the fix. Run directly,
# the hook's own status tells them apart on any bash (QA, T-414-02): killed by
# SIGPIPE it is 141; ignoring SIGPIPE, its failed write leaves its refusal,
# exit 1. The reader (`true`) has exited before the hook starts: the hook
# runs after a one-second sleep. SIGPIPE is set back to its default for the
# hook where `env --default-signal` exists, so a caller that ignores it
# cannot make the case pass without the hook's own trap.
HOOKS_414b="$SCRIPTS/../git-hooks"
DEFSIG_414b=()
if env --default-signal=PIPE true >/dev/null 2>&1; then DEFSIG_414b=(env --default-signal=PIPE); fi
# closed_pipe_rc_414b <command...> — the command's stdout and stderr go into a
# pipe whose reader has exited; RC_414b is the command's exit status.
closed_pipe_rc_414b() {
  local rcf="$WORK/r3-414b-rc"
  rm -f "$rcf"
  { sleep 1; ${DEFSIG_414b[@]+"${DEFSIG_414b[@]}"} "$@"; echo "$?" > "$rcf"; } 2>&1 | true
  RC_414b="$(cat "$rcf" 2>/dev/null)"
}
# rc_is_414b <want> <description>
rc_is_414b() {
  TOTAL=$((TOTAL + 1))
  if [ "$RC_414b" = "$1" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$2"
    return 0
  fi
  printf '   FAIL %s: exit %s, expected %s\n' "$2" "${RC_414b:-none}" "$1"
  FAILED=$((FAILED + 1))
  return 1
}

# pre-commit's OWN refusal (PR #387 review, round 3). The staged-document
# cases are refused by the scanner, which ignores SIGPIPE itself, so they
# pass without pre-commit's trap. pre-commit refuses on its own when it
# cannot locate the scanner: moved aside here, in this adopter's framework
# copy, the way the guards below move git-hooks.
cd "$MAIN_414b" || exit 1
mv ia-engineering/Adapters/scripts/data-policy-scan.sh "$WORK/r3-414b-scanner-moved"
echo own > own-414b.txt
git add own-414b.txt
H1_414b="$(git rev-parse HEAD)"
MSG_OWN_414b="chore(x): a commit with no scanner

Employee: DevOps Engineer"
expect 1 "pre-commit cannot locate the scanner: the commit is refused" -- env -u IAENG_FRAMEWORK git commit -q -m "$MSG_OWN_414b"
expect_output "pre-commit: rejected — cannot locate Adapters/scripts/data-policy-scan.sh."
env -u IAENG_FRAMEWORK git commit -q -m "$MSG_OWN_414b" 2>&1 | head -n 0
head_is_414b "$H1_414b" "pre-commit's own refusal behind | head -n 0: HEAD does not move (#397)"
closed_pipe_rc_414b env -u IAENG_FRAMEWORK ia-engineering/Adapters/git-hooks/pre-commit
rc_is_414b 1 "pre-commit's own refusal, run directly behind a closed pipe: exit 1, not a SIGPIPE death (141)"
mv "$WORK/r3-414b-scanner-moved" ia-engineering/Adapters/scripts/data-policy-scan.sh
git reset -q
rm -f own-414b.txt

new_repo r3-414b-direct
write_employee_roster "DevOps Engineer"
git add -A && git commit -q -m "chore(x): a roster"
printf 'chore(x): a tool label\n\nEmployee: Claude\n' > "$WORK/r3-414b-msg"
closed_pipe_rc_414b "$HOOKS_414b/commit-msg" "$WORK/r3-414b-msg"
rc_is_414b 1 "commit-msg run directly behind a closed pipe refuses with exit 1, not a SIGPIPE death (141)"
# commit-msg's merge warning (PR #387 review, round 3). When it cannot
# classify a merge, commit-msg warns and leaves the merge to CI. Behind a
# closed pipe the warning's write fails, and under set -e that must not turn
# the warning into a refusal. The warning needs `git merge-tree --write-tree`
# to exit above 1, as a git older than 2.38 does on that unknown option (a
# usage error, 129); a bad object exits 1, read as an authored merge. The
# hook is run directly, so PATH is this shim's, and merge-tree answers as an
# old git; every other command is the real git.
MTSHIM_414b="$WORK/git-mt-shim-414b"
mkdir -p "$MTSHIM_414b"
cat > "$MTSHIM_414b/git" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = merge-tree ]; then echo "error: unknown option \\\`write-tree'" >&2; exit 129; fi
exec "$(command -v git)" "\$@"
EOF
chmod +x "$MTSHIM_414b/git"
git rev-parse HEAD > .git/MERGE_HEAD
printf 'Merge branch x\n' > "$WORK/r3-414b-merge-msg"
expect 0 "an unclassifiable merge: commit-msg warns and lets it through to CI" -- \
  env PATH="$MTSHIM_414b:$PATH" "$HOOKS_414b/commit-msg" "$WORK/r3-414b-merge-msg"
expect_output "commit-msg: warning — cannot classify this merge locally; CI will."
closed_pipe_rc_414b env PATH="$MTSHIM_414b:$PATH" "$HOOKS_414b/commit-msg" "$WORK/r3-414b-merge-msg"
rc_is_414b 0 "an unclassifiable merge, run directly behind a closed pipe: still let through (exit 0), its warning is no refusal"
rm -f .git/MERGE_HEAD
printf 'probe\n' > d-414b.xlsx
git add d-414b.xlsx
closed_pipe_rc_414b "$HOOKS_414b/pre-commit"
rc_is_414b 1 "pre-commit run directly behind a closed pipe refuses a staged document with exit 1, not 141"
git rm -q --cached d-414b.xlsx
rm -f d-414b.xlsx
printf 'refs/heads/develop %s refs/heads/develop %s\n' \
  1111111111111111111111111111111111111111 2222222222222222222222222222222222222222 > "$WORK/r3-414b-push"
closed_pipe_rc_414b "$HOOKS_414b/pre-push" origin "file:///nowhere" < "$WORK/r3-414b-push"
rc_is_414b 1 "pre-push run directly behind a closed pipe refuses a push to develop with exit 1, not 141"

# --- layout (a): the adopter is itself a submodule of a superproject --------
# Its git dir is absorbed into <super>/.git/modules/app and core.worktree names
# the working tree; `git worktree list` names the git dir.
adopter_353 r2-414b-app
APP_414b="$PWD"
new_repo r2-414b-super
git -c protocol.file.allow=always submodule add -q "$APP_414b" app >/dev/null 2>&1
git commit -q -m "chore(x): add the app"
git -c protocol.file.allow=always submodule update -q --init --recursive >/dev/null 2>&1
SUPER_414b="$PWD"
cd app || exit 1
git config user.email test@example.invalid
git config user.name "Test Runner"
git config commit.gpgsign false
git config core.autocrlf false
expect 0 "a project that is itself a submodule: install.sh exits 0" -- bash "$INST_353"
SUBHP_414b="$(hooks_path_414)"
hooks_path_is_414b "$SUBHP_414b" "a project that is itself a submodule: core.hooksPath is its working tree's framework, absolute"
layout_commits_414b "a project that is itself a submodule"
commit_353 "chore(adopt): install the Adapters"
git branch develop
git worktree add -q "$SUPER_414b/app-wt" -b feature/app-wt develop >/dev/null 2>&1
cd "$SUPER_414b/app-wt" || exit 1
layout_commits_414b "its linked worktree, framework not initialised"
git -c protocol.file.allow=always submodule update -q --init >/dev/null 2>&1
expect 3 "--check from its linked worktree names the main working tree through core.worktree" -- bash "$INST_353" --check
expect_output "git-hooks${T}current${T}core.hooksPath${T}$SUBHP_414b"
# worktreeConfig on (round 4): core.worktree moves to <common>/config.worktree.
# The sparse checkout is set and cleared in a second worktree whose framework
# is not initialised; its effect on the keys is the whole repository's.
git worktree add -q "$SUPER_414b/app-wt2" -b feature/app-wt2 develop >/dev/null 2>&1
git -C "$SUPER_414b/app-wt2" sparse-checkout init >/dev/null 2>&1
git -C "$SUPER_414b/app-wt2" sparse-checkout disable >/dev/null 2>&1
worktree_config_on_414b core.worktree "a project that is itself a submodule"
expect 3 "worktreeConfig on: --check from its linked worktree still names the main working tree" -- bash "$INST_353" --check
expect_output "git-hooks${T}current${T}core.hooksPath${T}$SUBHP_414b"

# --- layout (b): a bare repository with worktrees -----------------------------
# No main working tree: the value names the framework of the worktree
# install.sh ran from, and the run says so.
adopter_353 r2-414b-bsrc
git clone -q --bare "$PWD" "$WORK/r2-414b.git" >/dev/null 2>&1
git --git-dir="$WORK/r2-414b.git" config user.email test@example.invalid
git --git-dir="$WORK/r2-414b.git" config user.name "Test Runner"
git --git-dir="$WORK/r2-414b.git" config commit.gpgsign false
git --git-dir="$WORK/r2-414b.git" worktree add -q "$WORK/r2-414b-bw1" main >/dev/null 2>&1
cd "$WORK/r2-414b-bw1" || exit 1
git -c protocol.file.allow=always submodule update -q --init >/dev/null 2>&1
expect 0 "a bare repository with worktrees: install.sh exits 0" -- bash "$INST_353"
expect_output "a bare repository has no main working tree: core.hooksPath names this worktree's framework"
BHP_414b="$(hooks_path_414)"
hooks_path_is_414b "$BHP_414b" "a bare repository with worktrees: core.hooksPath is this worktree's framework, absolute"
layout_commits_414b "a bare repository's worktree"
git worktree add -q "$WORK/r2-414b-bw2" -b feature/bw2 >/dev/null 2>&1
cd "$WORK/r2-414b-bw2" || exit 1
layout_commits_414b "a bare repository's other worktree, framework not initialised"

# --- layout (c): a bare repository cloned into <project>/.git ---------------
# The bare repository is named .git and its worktrees sit inside <project>/.
# Its parent, <project>/, is no working tree: core.bare decides before the
# name does (PR #387 review, round 3). Before that, install.sh took
# <project>/ as the main working tree, exited 1 and set no core.hooksPath.
adopter_353 r3-414b-csrc
PROJ_414b="$WORK/r3-414b-proj"
mkdir -p "$PROJ_414b"
git clone -q --bare "$PWD" "$PROJ_414b/.git" >/dev/null 2>&1
git --git-dir="$PROJ_414b/.git" config user.email test@example.invalid
git --git-dir="$PROJ_414b/.git" config user.name "Test Runner"
git --git-dir="$PROJ_414b/.git" config commit.gpgsign false
git --git-dir="$PROJ_414b/.git" worktree add -q "$PROJ_414b/main" main >/dev/null 2>&1
cd "$PROJ_414b/main" || exit 1
git -c protocol.file.allow=always submodule update -q --init >/dev/null 2>&1
expect 0 "a bare repository in <project>/.git: install.sh exits 0" -- bash "$INST_353"
expect_output "a bare repository has no main working tree: core.hooksPath names this worktree's framework"
CHP_414b="$(hooks_path_414)"
hooks_path_is_414b "$CHP_414b" "a bare repository in <project>/.git: core.hooksPath is this worktree's framework, absolute"
layout_commits_414b "a bare repository in <project>/.git, its worktree"
git worktree add -q "$PROJ_414b/feat" -b feature/c >/dev/null 2>&1
cd "$PROJ_414b/feat" || exit 1
layout_commits_414b "a bare repository in <project>/.git, other worktree, framework not initialised"
# worktreeConfig on (round 4): core.bare moves to <common>/config.worktree,
# and the .git name must not decide in its place. The sparse checkout is set
# and cleared here, where the framework is not initialised; install.sh is
# then run again from the worktree whose framework is.
git sparse-checkout init >/dev/null 2>&1
git sparse-checkout disable >/dev/null 2>&1
worktree_config_on_414b core.bare "a bare repository in <project>/.git"
cd "$PROJ_414b/main" || exit 1
expect 0 "worktreeConfig on: a bare repository in <project>/.git: install.sh still exits 0" -- bash "$INST_353"
hooks_path_is_414b "$CHP_414b" "worktreeConfig on: a bare repository in <project>/.git: core.hooksPath is still this worktree's framework"

# --- the guards: no main working tree, no hooks directory, the main working
# tree not initialised, project hooks in the common hooks/ -------------------
# A git older than 2.31 does not know --path-format. Like any rev-parse
# option it does not know, it prints the option back, answers the rest in
# relative form (.git, .git, then the top level) and exits 0: it does not
# fail. The shim answers exactly so (PR #387 review, round 3: an exit-128
# shim never reached the absoluteness check). The fault names that cause,
# and nothing is written.
SHIM_414b="$WORK/git-shim-414b"
mkdir -p "$SHIM_414b"
REAL_GIT_414b="$(command -v git)"
cat > "$SHIM_414b/git" <<EOF
#!/usr/bin/env bash
args=()
for a in "\$@"; do
  if [ "\$a" = --path-format=absolute ]; then printf '%s\n' "\$a"; else args+=("\$a"); fi
done
exec "$REAL_GIT_414b" "\${args[@]}"
EOF
chmod +x "$SHIM_414b/git"
adopter_353 r2-414b-noroot
expect 1 "git names no main working tree: install.sh faults" -- env PATH="$SHIM_414b:$PATH" bash "$INST_353"
expect_output "git did not name this clone's main working tree"
hooks_path_is_414b "" "git names no main working tree: core.hooksPath is not written"

# The framework's hooks directory is missing, run from the main checkout: the
# fault names it, and a value already set is not overwritten.
git config core.hooksPath .githooks
mv ia-engineering/Adapters/git-hooks "$WORK/r2-414b-hooks-moved"
expect 1 "the framework's hooks directory is missing: install.sh faults" -- bash "$INST_353"
expect_output "ia-engineering/Adapters/git-hooks does not exist — cannot point core.hooksPath at it"
hooks_path_is_414b .githooks "the framework's hooks directory is missing: core.hooksPath is left as it was"
mv "$WORK/r2-414b-hooks-moved" ia-engineering/Adapters/git-hooks

# Project hooks in the COMMON hooks/, read from a linked worktree, and the main
# working tree's framework not initialised, run from a linked worktree whose
# framework is: the fault names the cause and a remedy that works.
adopter_353 r2-414b-guards
git branch develop
# git's own spelling (C:/... under Git for Windows): the fault message prints it.
GMAIN_414b="$(git rev-parse --show-toplevel)"
GHP_414b="$(hooks_path_414)"
printf '#!/bin/sh\nexit 0\n' > .git/hooks/post-checkout
chmod +x .git/hooks/post-checkout
git worktree add -q "$WORK/r2-414b-gwt" -b feature/gwt develop >/dev/null 2>&1
cd "$WORK/r2-414b-gwt" || exit 1
git -c protocol.file.allow=always submodule update -q --init >/dev/null 2>&1
expect 3 "--check from a linked worktree reads the project hooks in the common hooks/" -- bash "$INST_353" --check
expect_output "${T}shadowed${T}"
expect_output "/.git/hooks${T}1 hook(s) there would stop running"
rm -f "$GMAIN_414b/.git/hooks/post-checkout"
bash "$INST_353" >/dev/null 2>&1
hooks_path_is_414b "$GHP_414b" "a run from a linked worktree points core.hooksPath at the main working tree"
git -C "$GMAIN_414b" submodule deinit -q -f ia-engineering >/dev/null 2>&1
expect 1 "the main working tree's framework not initialised: install.sh from a linked worktree faults" -- bash "$INST_353"
expect_output "is not initialised there. Run: git -C $GMAIN_414b submodule update --init"
hooks_path_is_414b "$GHP_414b" "the main working tree's framework not initialised: core.hooksPath is left as it was"
# The remedy, as printed, plus the local-path exception this fixture needs.
git -C "$GMAIN_414b" -c protocol.file.allow=always submodule update -q --init >/dev/null 2>&1
expect 0 "after the printed remedy, --check from the linked worktree is current again (installed there above)" -- bash "$INST_353" --check
expect_output "git-hooks${T}current${T}core.hooksPath${T}$GHP_414b"
cd "$WORK" || exit 1

section "install.sh — the pre-commit probe counts only a refusal of its document (WU-IAENG-404, issue #348)"

# install.sh stages iaeng-install-probe.xlsx in a throwaway index and runs the
# installed pre-commit hook. It read any non-zero exit as a refusal, so a
# scanner that could not evaluate (data-policy-scan.sh exit 2) and a hook that
# could not find its scanner (exit 1, nothing scanned) were reported as a hook
# that refuses a staged document, and install.sh exited 0. A refusal is now
# exit 1 with the probe document refused in the hook's output; anything else
# non-zero is a fault. Each fault case below failed on develop 5213806:
# install.sh exited 0 and printed the refusal line.
adopter_353 probe-404
SCAN_404="ia-engineering/Adapters/scripts/data-policy-scan.sh"
REAL_404="$WORK/probe-404-scanner"
cp "$SCAN_404" "$REAL_404"
REFUSES_404="pre-commit hook refuses a staged document (Standards/DATA_PROTECTION_STANDARD.md)"

# The real scanner, a finding (exit 1) that names the probe document.
expect 0 "the real scanner refuses the probe document: install.sh exits 0" -- bash "$INST_353"
expect_output "$REFUSES_404"
expect_no_output "the pre-commit hook could not evaluate" "a refusal of the probe document is not reported as a fault"

# The real scanner where it cannot evaluate: its own die(), exit 2, as the
# issue names it. The wrapper stands where the hook resolves the scanner.
printf '#!/usr/bin/env bash\nGIT_DIR="%s" exec bash "%s" "$@"\n' "$WORK/probe-404-no-such-git-dir" "$REAL_404" > "$SCAN_404"
chmod +x "$SCAN_404"
rm -f "$WORK/probe-404-report.tsv"
expect 1 "a scanner that could not evaluate (exit 2): install.sh exits 1" -- \
  env IAENG_INSTALL_REPORT="$WORK/probe-404-report.tsv" bash "$INST_353"
expect_output "the pre-commit hook could not evaluate a staged .xlsx document: exit 2, which is neither a refusal (1) nor an acceptance (0)"
expect_output "It said: data-policy: not inside a git work tree"
expect_no_output "$REFUSES_404" "a scanner that could not evaluate is not reported as a refusal"
# A git-hooks fault record, which setup-project-bootstrap.sh counts as a hook
# problem, not a bare warning (PR #422 review, CR F2).
expect 0 "the fault is recorded as a git-hooks fault on the pre-commit hook" -- \
  grep -qE -- "^git-hooks${T}fault${T}[^${T}]*/pre-commit${T}the pre-commit hook could not evaluate a staged \.xlsx document: exit 2," "$WORK/probe-404-report.tsv"

# The scanner refused the document and then exited 2: the exit status is the
# verdict (Check Convention, shell rule 1), and 2 says the scan did not finish.
printf '#!/usr/bin/env bash\nbash "%s" "$@"\nexit 2\n' "$REAL_404" > "$SCAN_404"
expect 1 "the probe document refused but the scanner exits 2: install.sh exits 1" -- bash "$INST_353"
expect_output "the pre-commit hook could not evaluate a staged .xlsx document: exit 2, which is neither a refusal (1) nor an acceptance (0)"
expect_output "It said: data-policy: REFUSED  iaeng-install-probe.xlsx"
expect_no_output "$REFUSES_404" "a refusal line under exit 2 is not reported as a refusal"

# The hook cannot find its scanner: it exits 1, the finding's code, having
# scanned nothing. It refuses every commit and evaluates none.
rm -f "$SCAN_404"
expect 1 "the hook cannot locate its scanner (exit 1, nothing scanned): install.sh exits 1" -- bash "$INST_353"
expect_output "the pre-commit hook could not evaluate a staged .xlsx document: exit 1, but its output does not refuse iaeng-install-probe.xlsx"
expect_output "It said: pre-commit: rejected — cannot locate Adapters/scripts/data-policy-scan.sh."
expect_no_output "$REFUSES_404" "a hook with no scanner is not reported as a refusal"

# The quoted first line is the hook's own output, printed to the terminal:
# its control characters become spaces, as in a record (SEC-IAENG-422-01).
cat > "$SCAN_404" <<'EOF'
#!/usr/bin/env bash
printf '\033]0;PWNED\a\033[31mRED\n' >&2
exit 2
EOF
chmod +x "$SCAN_404"
expect 1 "a hook whose first line carries terminal escapes: install.sh exits 1" -- bash "$INST_353"
expect_output "It said:  ]0;PWNED  [31mRED"
expect_no_output $'\033' "no ESC from the hook's output reaches the terminal"
expect_no_output $'\a' "no BEL from the hook's output reaches the terminal"

# A refusal is of the probe document, by its whole name: a scanner that
# refuses other documents only, one of them named with the probe's name as a
# prefix, has not refused it (PR #422 review, QA Q3).
cat > "$SCAN_404" <<'EOF'
#!/usr/bin/env bash
printf 'data-policy: REFUSED  other.xlsx\n    office document\n' >&2
printf 'data-policy: REFUSED  iaeng-install-probe.xlsx.bak\n    office document\n' >&2
exit 1
EOF
expect 1 "the scanner refuses other documents only (exit 1): install.sh exits 1" -- bash "$INST_353"
expect_output "the pre-commit hook could not evaluate a staged .xlsx document: exit 1, but its output does not refuse iaeng-install-probe.xlsx"
expect_no_output "$REFUSES_404" "a refusal of other documents is not reported as a refusal of the probe document"

# Exit 0 stays what it was: the document accepted, here by an allow file that
# names it, with the real scanner back in place.
cp "$REAL_404" "$SCAN_404"
chmod +x "$SCAN_404"
mkdir -p .ia-engineering
printf '^iaeng-install-probe\\.xlsx$\n' > .ia-engineering/data-policy.allow
expect 1 "the probe document allowed (exit 0): install.sh exits 1" -- bash "$INST_353"
expect_output "the pre-commit hook ACCEPTED a staged .xlsx document"
expect_no_output "$REFUSES_404" "an accepted document is not reported as a refusal"
rm -f .ia-engineering/data-policy.allow
expect 0 "the allow file removed: the real scanner refuses the probe document again" -- bash "$INST_353"
expect_output "$REFUSES_404"
cd "$WORK" || exit 1

section "setup-project-bootstrap.sh — the closing message names its cause (WU-IAENG-353, issue #262)"

# DEF-IAENG-REL014-02: a re-run whose only problem is Adapter files that differ
# used to be blamed on the hooks, while its own hook verification had passed.
adopter_353 boot-262-differs
bash "$BOOT_353" generic >/dev/null 2>&1
commit_353 "chore(adopt): install the Adapters"
# Two workflows: the pull request template is the project's own once it
# differs, kept and never a problem (WU-IAENG-445, issue #472).
printf '# a local edit\n' >> .github/workflows/pr-validation.yml
printf '# a local line\n' >> .github/workflows/data-policy.yml
commit_353 "chore(ci): edit two installed Adapters"
expect 1 "a re-run with two differing Adapters exits 1" -- bash "$BOOT_353" generic
expect_output "2 installed file(s) differ from the framework's Adapter and were left untouched:"
expect_output "      review: diff ia-engineering/Adapters/github-actions/pr-validation.yml .github/workflows/pr-validation.yml"
expect_output "    .github/workflows/data-policy.yml"
expect_output "--force is the wrong tool for one file"
expect_output "setup-project-bootstrap.sh --check"
expect_output "commit-msg hook accepts a valid Employee trailer"
expect_no_output "git hook problem" "no hook wording when no hook failed"
expect_no_output "core.hooksPath now shadows" "the old hook explanation is gone when no hook failed"

# A real hook fault: a project hook in .git/hooks that core.hooksPath shadows.
adopter_353 boot-262-hooks
printf '#!/bin/sh\nexit 0\n' > .git/hooks/post-checkout
chmod +x .git/hooks/post-checkout
expect 1 "a first bootstrap over a shadowed project hook exits 1" -- bash "$BOOT_353" generic
expect_output "1 git hook problem(s)"
expect_output "core.hooksPath now shadows"
expect_no_output "differ from the framework's Adapter" "no differing-file wording when no file differs"

section "setup-project-bootstrap.sh — the closing report follows the project it finds (issue #453, WU-IAENG-436)"

# report_436 <label> — the closing report of a dry run in the repository the
# shell is in. --dry-run writes nothing and still prints the report, which is
# what is under test here; the exit status belongs to the install half and is
# asserted elsewhere.
report_436() {
  TOTAL=$((TOTAL + 1))
  LAST_OUTPUT="$(bash "$SCRIPTS/setup-project-bootstrap.sh" generic --dry-run 2>&1)"
  if grep -qF -- "--- Remaining Coverage Checklist items" <<< "$LAST_OUTPUT"; then
    [ -n "$VERBOSE" ] && printf '   ok   %s: the closing report is printed\n' "$1"
    return 0
  fi
  printf '   FAIL %s: no closing report\n' "$1"
  printf '%s\n' "$LAST_OUTPUT" | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
  return 1
}

# A new project: no main on a remote and no CLAUDE.md. The report keeps the
# lines a new project follows.
new_repo boot-436-new
report_436 "a new project"
expect_output "git push -u origin main && git branch develop && git push -u origin develop"
# The framework is outside this fixture, so no contract can name it by its
# path from the project root: the line says CLAUDE.md is not written. The
# line a real project gets is pinned in the WU-IAENG-468 section.
expect_output "  CLAUDE.md              NOT written (the ! line above says why)"
expect_output "  SESSION_STATE.md       .ia-engineering/SESSION_STATE.md, gitignored, never committed: keep Blocked On"
expect_no_output "never push it" "a new project is not told that main is on a remote"
expect_no_output "already present: merge" "a new project is not told to merge into a CLAUDE.md it lacks"

# An existing repository: main on a remote and a CLAUDE.md of its own. pre-push
# refuses every update of that main, and a CLAUDE.md created from the template
# could be copied over the project's own contract (#453).
new_repo boot-436-existing
git update-ref refs/remotes/origin/main HEAD
printf '# Our contract\n' > CLAUDE.md
report_436 "an existing repository"
expect_output "  main + develop         main is already on a remote (origin/main): never push it, pre-push"
expect_output "release (Workflows/ONBOARDING.md, The adoption route)"
expect_no_output "git push -u origin main" "an existing repository is not told to push main"
expect_output "  CLAUDE.md              already present: merge the Template block of Templates/PROJECT_CLAUDE.md"
expect_output "into it, never copy the block over it (that file's section \"A project"
expect_no_output "before Onboarding Step 4" "an existing CLAUDE.md is not created again from the template"
# The state file no longer waits for the adoption's merge (WU-IAENG-468).
expect_output "  SESSION_STATE.md       .ia-engineering/SESSION_STATE.md, gitignored, never committed: keep Blocked On"
expect_no_output "once the adoption's Pull Request is merged" "the state file does not wait for the adoption's merge"

# .claude/CLAUDE.md is a project contract too: Claude Code reads either file.
new_repo boot-436-dotclaude
mkdir -p .claude
printf '# Our contract\n' > .claude/CLAUDE.md
report_436 "a project whose contract is .claude/CLAUDE.md"
expect_output "  CLAUDE.md              not written, .claude/CLAUDE.md is the contract: merge the Template block"

# Only <remote>/main itself is main on a remote. A remote branch named
# feature/main is not.
new_repo boot-436-lookalike
git update-ref refs/remotes/origin/feature/main HEAD
report_436 "a remote branch feature/main only"
expect_output "git push -u origin main && git branch develop && git push -u origin develop"
expect_no_output "never push it" "origin/feature/main is not taken for main on a remote"

# An existing repository whose default branch is master. The hooks, the checks
# and Workflows/RELEASE.md name main, so the report names the branch and stops
# at the Director instead of telling a new project to push main. The default
# is read from <remote>/HEAD, which a clone records.
new_repo boot-436-master
git update-ref refs/remotes/origin/master HEAD
git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
report_436 "an existing repository whose default branch is master"
expect_output "  main + develop         the remote's default branch is origin/master, not main: the hooks,"
expect_output "Director's decision (Workflows/ONBOARDING.md, The adoption route)"
expect_no_output "git push -u origin main" "a repository on master is not told to push main"
expect_no_output "never push it" "a repository on master is not given the route that needs main"
expect_output "  SESSION_STATE.md       .ia-engineering/SESSION_STATE.md, gitignored, never committed: keep Blocked On"

# A default that is neither main nor master: only <remote>/HEAD can say so,
# since the no-HEAD fallback below looks for master (review of PR #465, M3).
new_repo boot-436-trunk
git update-ref refs/remotes/origin/trunk HEAD
git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
report_436 "an existing repository whose default branch is trunk"
expect_output "  main + develop         the remote's default branch is origin/trunk, not main: the hooks,"
expect_no_output "git push -u origin main" "a repository on trunk is not told to push main"

# A clone made before its remote renamed master to main keeps origin/HEAD on
# master, since git fetch does not move it. With origin/main present, the
# report says how to refresh the record before anyone stops on it (m2).
new_repo boot-436-stale-head
git update-ref refs/remotes/origin/main HEAD
git update-ref refs/remotes/origin/master HEAD
git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
report_436 "a stale origin/HEAD on master, with origin/main present"
expect_output "origin/HEAD names origin/master, yet origin/main exists: run"
expect_output "git remote set-head origin --auto, then this script again"
expect_no_output "never push it" "a stale default is not taken for the route"

# The same with no <remote>/HEAD recorded (a remote added by hand): a
# <remote>/master with no <remote>/main is the default branch.
new_repo boot-436-master-nohead
git update-ref refs/remotes/origin/master HEAD
report_436 "master on a remote with no <remote>/HEAD"
expect_output "the remote's default branch is origin/master, not main"

# A default branch of develop is part of the framework's model: with main on
# the remote, the route applies.
new_repo boot-436-default-develop
git update-ref refs/remotes/origin/main HEAD
git update-ref refs/remotes/origin/develop HEAD
git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/develop
report_436 "a default branch of develop, with main on the remote"
expect_output "main is already on a remote (origin/main): never push it"
expect_no_output "not main: the hooks" "a default of develop is not refused"
cd "$WORK" || exit 1

section "install-hooks.sh / install-skills.sh --check — the same decisions, reported, nothing written (WU-IAENG-357)"

# The runtime installers' own decisions, read and never applied: the jq merge
# computation that defines "present exactly", and the skills' diff -r. Same
# record format, closing line and exit codes as install.sh --check.
HK_357="./ia-engineering/Adapters/ai-runtimes/claude-code/install-hooks.sh"
SK_357="./ia-engineering/Adapters/ai-runtimes/claude-code/install-skills.sh"
HOOKS_RULE_357="/.claude/settings.json text eol=lf"
SKILLS_RULE_357="/.claude/skills/** text eol=lf"

# expect_empty_357 <description> — the previous command printed nothing.
expect_empty_357() {
  TOTAL=$((TOTAL + 1))
  if [ -z "$LAST_OUTPUT" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$1"
    return 0
  fi
  printf '   FAIL %s\n' "$1"
  printf '%s\n' "$LAST_OUTPUT" | sed 's/^/        | /'; FAILED=$((FAILED + 1))
  return 1
}

# same_snapshot_357 <before> <after> <description>
same_snapshot_357() {
  TOTAL=$((TOTAL + 1))
  if [ "$1" = "$2" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$3"
    return 0
  fi
  printf '   FAIL %s\n' "$3"
  diff <(printf '%s\n' "$1") <(printf '%s\n' "$2") | sed 's/^/        | /'; FAILED=$((FAILED + 1))
  return 1
}

# jq_edit_357 <jq program> — rewrites .claude/settings.json; only the
# line-ending CR of jq's output on Windows is dropped.
jq_edit_357() {
  jq "$1" .claude/settings.json | sed $'s/\r$//' > settings.tmp && mv settings.tmp .claude/settings.json
}

# --- never installed: absent and missing, nothing written -----------------------
adopter_353 chk-357
SNAP_357A="$(snapshot_353)"
expect 3 "install-hooks.sh --check without a settings.json is drift (exit 3)" -- bash "$HK_357" --check
expect_output "settings${T}absent${T}.claude/settings.json${T}a run writes it from settings.example.json"
expect_output "gitattributes${T}missing${T}.gitattributes${T}$HOOKS_RULE_357"
expect_output "# install-hooks.sh --check: 2 to act on. 1 settings item(s): 1 absent; 0 hook entries; 0 statusLine(s); 0 permission rule(s); 1 .gitattributes rule(s): 1 missing; 0 fault(s). absent/missing: re-run $HK_357 without --force"
expect 3 "install-skills.sh --check without skills is drift (exit 3)" -- bash "$SK_357" --check
expect_output "skill${T}absent${T}.claude/skills/dashboard${T}ia-engineering/Adapters/ai-runtimes/claude-code/skills/dashboard"
expect_output "skill${T}absent${T}.claude/skills/create-project${T}"
expect_output "gitattributes${T}missing${T}.gitattributes${T}$SKILLS_RULE_357"
expect_output "# install-skills.sh --check: 3 to act on. 2 skill(s): 2 absent; 1 .gitattributes rule(s): 1 missing; 0 fault(s). absent/missing: re-run $SK_357 without --force"
expect 3 "install-hooks.sh --check --quiet keeps the drift" -- bash "$HK_357" --check --quiet
expect_output "settings${T}absent${T}"
expect 3 "install-skills.sh --check --quiet keeps the drift" -- bash "$SK_357" --check --quiet
expect_output "skill${T}absent${T}.claude/skills/dashboard"
TOTAL=$((TOTAL + 1))
if [ -e .claude ] || [ -e .gitattributes ]; then
  printf '   FAIL --check wrote .claude or .gitattributes into a never-installed project\n'; FAILED=$((FAILED + 1))
else
  [ -n "$VERBOSE" ] && printf '   ok   --check wrote no .claude and no .gitattributes\n'
fi
same_snapshot_357 "$SNAP_357A" "$(snapshot_353)" "read-only: four --check runs left a never-installed project identical"

# --- installed and committed: current, --quiet silent ---------------------------
bash "$HK_357" >/dev/null 2>&1
bash "$SK_357" >/dev/null 2>&1
commit_353 "chore(adopt): install the runtime hooks and skills"
expect 0 "install-hooks.sh --check on an installed project exits 0" -- bash "$HK_357" --check
expect_output "settings${T}current${T}.claude/settings.json${T}the template, rendered for framework root ia-engineering"
expect_output "hook${T}present${T}.claude/settings.json${T}PreToolUse [Bash]: block-escape-hatches.sh"
expect_output "hook${T}present${T}.claude/settings.json${T}Stop: dashboard-refresh.sh"
expect_output "# install-hooks.sh --check: 0 to act on. 1 settings item(s): 1 current; 9 hook entries: 9 present; 1 statusLine(s): 1 present; 1 permission rule(s): 1 present; 1 .gitattributes rule(s): 1 present; 0 fault(s)."
expect_output "statusline${T}present${T}.claude/settings.json${T}context-statusline.sh"
expect 0 "install-hooks.sh --check --quiet on an installed project exits 0" -- bash "$HK_357" --check --quiet
expect_empty_357 "install-hooks.sh --check --quiet prints nothing when nothing needs acting on"
expect 0 "install-skills.sh --check on an installed project exits 0" -- bash "$SK_357" --check
expect_output "skill${T}current${T}.claude/skills/dashboard${T}ia-engineering/Adapters/ai-runtimes/claude-code/skills/dashboard"
expect_output "# install-skills.sh --check: 0 to act on. 2 skill(s): 2 current; 1 .gitattributes rule(s): 1 present; 0 fault(s)."
expect 0 "install-skills.sh --check --quiet on an installed project exits 0" -- bash "$SK_357" --check --quiet
expect_empty_357 "install-skills.sh --check --quiet prints nothing when nothing needs acting on"

# A CRLF checkout of the same settings.json is current, on both paths: a real
# run says "already current" and leaves the bytes alone.
awk 'BEGIN { ORS = "\r\n" } { print }' .claude/settings.json > settings.tmp && mv settings.tmp .claude/settings.json
TOTAL=$((TOTAL + 1))
if [ "$(tr -cd '\r' < .claude/settings.json | wc -c)" -gt 0 ]; then
  [ -n "$VERBOSE" ] && printf '   ok   the fixture settings.json is CRLF\n'
else
  printf '   FAIL the fixture settings.json is not CRLF, so the CRLF case tests nothing\n'; FAILED=$((FAILED + 1))
fi
CRLF_SUM_357="$(md5sum < .claude/settings.json)"
expect 0 "a CRLF settings.json is current (exit 0)" -- bash "$HK_357" --check
expect_output "settings${T}current${T}.claude/settings.json"
expect 0 "a real run on the CRLF copy exits 0" -- bash "$HK_357"
expect_output "already current"
TOTAL=$((TOTAL + 1))
if [ "$(md5sum < .claude/settings.json)" = "$CRLF_SUM_357" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   a real run left the CRLF settings.json byte-identical\n'
else
  printf '   FAIL a real run rewrote the CRLF settings.json\n'; FAILED=$((FAILED + 1))
fi
git checkout -q -- .claude/settings.json

# A bare CR inside a line is not a line ending (SEC-IAENG-353-01): the file is
# not the template, even though JSON reads that CR as whitespace.
awk '!done && /": / { sub(/": /, "\":\r "); done = 1 } { print }' .claude/settings.json > settings.tmp && mv settings.tmp .claude/settings.json
expect 0 "a bare CR inside a line: every entry still present (exit 0)" -- bash "$HK_357" --check
expect_output "settings${T}customized${T}.claude/settings.json"
expect_no_output "settings${T}current${T}" "a bare CR inside a line is not called current"
git checkout -q -- .claude/settings.json

# The LF rule in a CRLF .gitattributes is found. A line after both rules, so
# neither is the last line, whose CRLF Git Bash's $(...) strips by itself.
printf '*.bin binary\n' >> .gitattributes
awk 'BEGIN { ORS = "\r\n" } { print }' .gitattributes > ga.tmp && mv ga.tmp .gitattributes
expect 0 "the LF rule in a CRLF .gitattributes is present (exit 0)" -- bash "$HK_357" --check
expect_output "gitattributes${T}present${T}.gitattributes${T}$HOOKS_RULE_357"
expect 0 "the skills' LF rule in a CRLF .gitattributes is present (exit 0)" -- bash "$SK_357" --check
expect_output "gitattributes${T}present${T}.gitattributes${T}$SKILLS_RULE_357"
git checkout -q -- .gitattributes

# --- one cause at a time: each case's exit code and count are its own -----------
expect 0 "the installed project is current before each drift" -- bash "$HK_357" --check --quiet

jq_edit_357 '.hooks.Stop |= map(select([.hooks[].command] | any(test("dashboard-refresh")) | not))'
expect 3 "a missing framework entry alone is drift (exit 3)" -- bash "$HK_357" --check
expect_output "settings${T}customized${T}.claude/settings.json"
expect_output "hook${T}absent${T}.claude/settings.json${T}Stop: dashboard-refresh.sh"
expect_output "# install-hooks.sh --check: 1 to act on. 1 settings item(s): 1 customized; 9 hook entries: 8 present, 1 absent; 1 statusLine(s): 1 present; 1 permission rule(s): 1 present; 1 .gitattributes rule(s): 1 present; 0 fault(s). absent/missing:"
expect 3 "--check --quiet keeps the missing entry" -- bash "$HK_357" --check --quiet
expect_output "hook${T}absent${T}.claude/settings.json${T}Stop: dashboard-refresh.sh"
expect_no_output "${T}present${T}" "--check --quiet leaves out the present entries"
expect_no_output "${T}customized${T}" "--check --quiet leaves out a customized settings file"
git checkout -q -- .claude/settings.json

jq_edit_357 '.hooks.PreToolUse |= map(if .matcher == "Bash" then .hooks[0].command += " || true" else . end)'
expect 3 "a guard neutered with || true: its framework entry is absent (exit 3)" -- bash "$HK_357" --check
expect_output "hook${T}absent${T}.claude/settings.json${T}PreToolUse [Bash]: block-escape-hatches.sh"
expect_output "hook${T}near-miss${T}.claude/settings.json${T}PreToolUse [Bash]: "
expect_output 'block-escape-hatches.sh" || true'
git checkout -q -- .claude/settings.json

jq_edit_357 '.hooks.PreToolUse += [.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[0].timeout = 1]'
expect 0 "a near miss beside the framework's own entry is information, not drift (exit 0)" -- bash "$HK_357" --check
expect_output "hook${T}near-miss${T}.claude/settings.json${T}PreToolUse [Bash]: "
expect_output "(the framework command; differs in: timeout)"
expect_output "# install-hooks.sh --check: 0 to act on. 1 settings item(s): 1 customized; 10 hook entries: 9 present, 1 near-miss;"
expect_output "near-miss: check each is not a weakened copy"
expect 0 "--check --quiet is silent on a near miss alone" -- bash "$HK_357" --check --quiet
expect_empty_357 "--check --quiet prints nothing for a near miss alone"
git checkout -q -- .claude/settings.json

# A command read from the project's settings cannot forge records.
FORGED_357="$(printf 'true hooks/stop-gate.sh\tfault\tFORGED\nsettings\tcurrent\tFORGED')"
export FORGED_357
jq_edit_357 '.hooks.Stop += [{"hooks": [{"type": "command", "command": env.FORGED_357}]}]'
unset FORGED_357
expect 0 "a near-miss command holding TAB and LF is still one record (exit 0)" -- bash "$HK_357" --check
expect_output "hook${T}near-miss${T}.claude/settings.json${T}Stop: true hooks/stop-gate.sh fault FORGED settings current FORGED"
expect_no_output "fault${T}FORGED" "no forged fault record from a TAB or LF in a command"
expect_no_output "settings${T}current${T}FORGED" "no forged settings record either"
git checkout -q -- .claude/settings.json

printf '{"disableAllHooks": true}\n' > .claude/settings.local.json
expect 3 "disableAllHooks in settings.local.json alone is drift (exit 3)" -- bash "$HK_357" --check
expect_output "settings${T}current${T}.claude/settings.json"
expect_output "settings${T}disabled${T}.claude/settings.local.json${T}\"disableAllHooks\": true"
expect_output "# install-hooks.sh --check: 1 to act on. 2 settings item(s): 1 current, 1 disabled; 9 hook entries: 9 present;"
expect_output "disabled: \"disableAllHooks\": true switches off every hook"
expect 3 "--check --quiet keeps the switch" -- bash "$HK_357" --check --quiet
expect_output "settings${T}disabled${T}.claude/settings.local.json"
rm .claude/settings.local.json

grep -vxF -- "$HOOKS_RULE_357" .gitattributes > ga.tmp && mv ga.tmp .gitattributes
expect 3 "a missing settings.json LF rule alone is drift (exit 3)" -- bash "$HK_357" --check
expect_output "gitattributes${T}missing${T}.gitattributes${T}$HOOKS_RULE_357"
expect_output "# install-hooks.sh --check: 1 to act on."
expect 0 "install-skills.sh --check, whose own rule is there, still exits 0" -- bash "$SK_357" --check
git checkout -q -- .gitattributes
grep -vxF -- "$SKILLS_RULE_357" .gitattributes > ga.tmp && mv ga.tmp .gitattributes
expect 3 "a missing skills LF rule alone is drift (exit 3)" -- bash "$SK_357" --check
expect_output "gitattributes${T}missing${T}.gitattributes${T}$SKILLS_RULE_357"
expect_output "# install-skills.sh --check: 1 to act on. 2 skill(s): 2 current; 1 .gitattributes rule(s): 1 missing; 0 fault(s). absent/missing:"
git checkout -q -- .gitattributes

echo "edited by the project" >> .claude/skills/dashboard/SKILL.md
expect 3 "an edited skill alone is drift (exit 3)" -- bash "$SK_357" --check
expect_output "skill${T}differs${T}.claude/skills/dashboard${T}ia-engineering/Adapters/ai-runtimes/claude-code/skills/dashboard"
expect_output "# install-skills.sh --check: 1 to act on. 2 skill(s): 1 current, 1 differs; 1 .gitattributes rule(s): 1 present; 0 fault(s). differs: diff -r"
expect 3 "install-skills.sh --check --quiet keeps the edited skill" -- bash "$SK_357" --check --quiet
expect_output "skill${T}differs${T}.claude/skills/dashboard"
expect_no_output "${T}current${T}" "install-skills.sh --check --quiet leaves out what is current"
expect 0 "a real run makes the same decision: the edited skill is left untouched" -- bash "$SK_357"
expect_output "left untouched"
git checkout -q -- .claude/skills
rm -r .claude/skills/create-project
expect 3 "a removed skill alone is drift (exit 3)" -- bash "$SK_357" --check
expect_output "skill${T}absent${T}.claude/skills/create-project"
expect_output "# install-skills.sh --check: 1 to act on. 2 skill(s): 1 current, 1 absent;"
git checkout -q -- .claude/skills

# --- read-only with every kind of drift at once -----------------------------------
jq_edit_357 '.hooks.PreToolUse |= map(if .matcher == "Bash" then .hooks[0].command += " || true" else . end)'
printf '{"disableAllHooks": true}\n' > .claude/settings.local.json
grep -vxF -- "$HOOKS_RULE_357" .gitattributes | grep -vxF -- "$SKILLS_RULE_357" > ga.tmp && mv ga.tmp .gitattributes
echo "edited by the project" >> .claude/skills/dashboard/SKILL.md
rm -r .claude/skills/create-project
SNAP_357B="$(snapshot_353)"
same_snapshot_357 "$SNAP_357B" "$(snapshot_353)" "the snapshot itself writes nothing (two in a row are identical)"
expect 3 "install-hooks.sh --check over every kind of drift (exit 3)" -- bash "$HK_357" --check
expect_output "# install-hooks.sh --check: 3 to act on."
expect 3 "install-hooks.sh --check --quiet over every kind of drift (exit 3)" -- bash "$HK_357" --check --quiet
expect 3 "install-skills.sh --check over every kind of drift (exit 3)" -- bash "$SK_357" --check
expect_output "# install-skills.sh --check: 3 to act on."
expect 3 "install-skills.sh --check --quiet over every kind of drift (exit 3)" -- bash "$SK_357" --check --quiet
same_snapshot_357 "$SNAP_357B" "$(snapshot_353)" "read-only: tree, .git, index, refs, config and objects unchanged by four --check runs over drift"
rm .claude/settings.local.json
git checkout -q -- .claude .gitattributes

# --- faults: never read as current ------------------------------------------------
printf '{ "hooks": { "Stop": [ }' > .claude/settings.json
expect 1 "a settings.json that is not JSON is a fault (exit 1)" -- bash "$HK_357" --check
# The reason names jq's own parse error (WU-IAENG-437), whose wording is
# jq's and differs between versions: only the reason's fixed start is matched.
expect_output "settings${T}fault${T}.claude/settings.json${T}jq cannot read it as JSON ("
expect_output "1 fault(s). fault: read the fault record(s)"
expect 1 "--check --quiet keeps the fault" -- bash "$HK_357" --check --quiet
expect_output "settings${T}fault${T}"
git checkout -q -- .claude/settings.json

jq '.hooks.Stop = []' .claude/settings.json | sed $'s/\r$//' > "$WORK/link-357.json"
rm .claude/settings.json
MSYS=winsymlinks:sys ln -s "$WORK/link-357.json" .claude/settings.json 2>/dev/null
block_begin 2 "install-hooks.sh --check on a symlinked settings.json"
if [ -L .claude/settings.json ]; then
  expect 1 "a symlinked settings.json is a fault (exit 1), as a run refuses it" -- bash "$HK_357" --check
  expect_output "settings${T}fault${T}.claude/settings.json${T}it is a symbolic link"
  rm .claude/settings.json
else
  skip "$BLOCK_N" "install-hooks.sh --check on a symlinked settings.json: ln -s failed on this platform -- not a fix defect."
fi
block_end
git checkout -q -- .claude/settings.json

mv ia-engineering/Adapters/ai-runtimes/claude-code/skills skills.moved
expect 1 "install-skills.sh --check with no skills to compare is a fault (exit 1)" -- bash "$SK_357" --check
expect_output "skill${T}fault${T}(none)${T}"
mv skills.moved ia-engineering/Adapters/ai-runtimes/claude-code/skills

# --- usage errors -----------------------------------------------------------------
expect 2 "install-hooks.sh --check --print is a usage error" -- bash "$HK_357" --check --print
expect 2 "install-hooks.sh --check --force is a usage error" -- bash "$HK_357" --check --force
expect 2 "install-hooks.sh --quiet without --check is a usage error" -- bash "$HK_357" --quiet
expect 2 "install-skills.sh --check --list is a usage error" -- bash "$SK_357" --check --list
expect 2 "install-skills.sh --check --force is a usage error" -- bash "$SK_357" --check --force
expect 2 "install-skills.sh --quiet without --check is a usage error" -- bash "$SK_357" --quiet

# --- the framework checkout itself: a skill for projects is not-applicable --------
new_repo fc-357
cp -R "$SCRIPTS/.." ./Adapters
mkdir -p Core && : > Core/AI_MANIFEST.md
expect 3 "install-skills.sh --check in the framework checkout (exit 3: /dashboard absent)" -- bash Adapters/ai-runtimes/claude-code/install-skills.sh --check
expect_output "skill${T}not-applicable${T}.claude/skills/create-project${T}not for the framework checkout"
expect_output "skill${T}absent${T}.claude/skills/dashboard${T}Adapters/ai-runtimes/claude-code/skills/dashboard"
expect_no_output "skill${T}absent${T}.claude/skills/create-project" "a skill for projects is not called absent in the framework checkout"

# ------------------------- check-framework-drift.sh (WU-IAENG-358) ----
#
# The bench the plan names (§9): a framework repository with two tags where
# the templates change, and adopters with it as a real submodule, on v1 then
# v2. v1 is the v0.0.13 shape of DEF-IAENG-REL014-01: no control-path-guard
# template (and an install.sh that does not install it), an older
# pr-validation.yml and an older /dashboard skill.

section "check-framework-drift.sh — version, stale or modified, broken paths, read-only (WU-IAENG-358)"

DRIFT_358="./ia-engineering/Adapters/scripts/check-framework-drift.sh"
V1_358="$WORK/v1-358"
mkdir -p "$V1_358"

new_repo fw-358
cp -R "$SCRIPTS/.." ./Adapters
cp -R "$SCRIPTS/../../Registry" ./Registry
cp "$SCRIPTS/../../.gitattributes" ./.gitattributes
# The drift check compares the Employees' agents too (WU-IAENG-434), so the
# fixture holds the Employee definitions, with a roster of one Employee to
# keep each generation short, and install_358 generates the agents, as the
# fresh-clone procedure does. An installed adopter is clean only with them.
cp -R "$SCRIPTS/../../Employees" ./Employees
awk '/^  - name: /{ seen = 1; keep = ($0 == "  - name: DevOps Engineer") } !seen || keep' \
  "$SCRIPTS/../../Registry/employees.yml" > Registry/employees.yml
# Every agent states the one-suite rule read from the brief template
# (WU-IAENG-453): a generation needs that template.
mkdir -p Templates
cp "$SCRIPTS/../../Templates/EMPLOYEE_BRIEF.md" Templates/EMPLOYEE_BRIEF.md
head -n 60 Adapters/github-actions/pr-validation.yml > "$V1_358/pr-validation.yml"
head -n 8 Adapters/ai-runtimes/claude-code/skills/dashboard/SKILL.md > "$V1_358/SKILL.md"
cp "$V1_358/pr-validation.yml" Adapters/github-actions/pr-validation.yml
cp "$V1_358/SKILL.md" Adapters/ai-runtimes/claude-code/skills/dashboard/SKILL.md
rm Adapters/github-actions/control-path-guard.yml
sed '/control-path-guard.yml/d' "$SCRIPTS/install.sh" > Adapters/scripts/install.sh
git add -A && git commit -q -m "v1: the v0.0.13 shape" && git tag v1
cp -R "$SCRIPTS/.." ./Adapters
git add -A && git commit -q -m "v2: the templates change" && git tag v2
FW_358="$PWD"
FW_URL_358="file://$PWD"
if FW_W_358="$(pwd -W 2>/dev/null)"; then FW_URL_358="file:///$FW_W_358"; fi

# adopter_358 <name> <ref> [--depth 1] — the fixture framework as a
# submodule checked out at <ref> and committed; leaves the shell inside it.
adopter_358() {
  local name="$1" ref="$2"; shift 2
  new_repo "$name"
  if [ "${1:-}" = "--depth" ]; then
    git -c protocol.file.allow=always submodule add -q --depth 1 "$FW_URL_358" ia-engineering >/dev/null 2>&1
  else
    git -c protocol.file.allow=always submodule add -q "$FW_358" ia-engineering >/dev/null 2>&1
    git -C ia-engineering checkout -q "$ref"
  fi
  git add -A && git commit -q -m "chore(adopt): add the framework submodule at $ref"
}

# install_358 — every installer, as an adopter runs them.
install_358() {
  bash ./ia-engineering/Adapters/scripts/setup-project-bootstrap.sh generic >/dev/null 2>&1
  bash ./ia-engineering/Adapters/ai-runtimes/claude-code/install-hooks.sh >/dev/null 2>&1
  bash ./ia-engineering/Adapters/ai-runtimes/claude-code/install-skills.sh >/dev/null 2>&1
  bash ./ia-engineering/Adapters/ai-runtimes/generate-agents.sh >/dev/null 2>&1
}

# fields_358 — every record line of the previous output has four fields.
fields_358() {
  TOTAL=$((TOTAL + 1))
  if [ -z "$(printf '%s\n' "$LAST_OUTPUT" | awk -F'\t' '!/^#/ && NF != 4')" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$1"
    return 0
  fi
  printf '   FAIL %s\n' "$1"
  printf '%s\n' "$LAST_OUTPUT" | awk -F'\t' '!/^#/ && NF != 4' | sed 's/^/        | /'; FAILED=$((FAILED + 1))
  return 1
}

# --- the framework repository itself: not applicable -------------------------
cd "$FW_358" || exit 1
expect 0 "in the framework repository, --strict still exits 0" -- bash Adapters/scripts/check-framework-drift.sh --strict --format tsv
expect_output "version${T}not-applicable${T}.${T}this is the framework repository itself"
expect_no_output "file${T}" "no file is compared in the framework repository"

# --- usage ---------------------------------------------------------------------
expect 64 "an unknown option is a usage error (64)" -- bash Adapters/scripts/check-framework-drift.sh --bogus
expect 64 "--format takes text or tsv only (64)" -- bash Adapters/scripts/check-framework-drift.sh --format xml

# --- DEF-01 replayed: installed at v1, the registry absent, then upgraded ------
adopter_358 drift-def01 v1
install_358
rm Registry/work-units.yml
commit_353 "chore(adopt): install the Adapters at v1"

expect 0 "on v1, without --strict, drift still exits 0" -- bash "$DRIFT_358" --format tsv
expect_output "version${T}tagged${T}ia-engineering${T}v1 ("
expect_output "version${T}behind${T}ia-engineering${T}last tag known locally: v2, 1 tag(s) behind."
expect_output "version${T}recorded${T}ia-engineering${T}"
fields_358 "every tsv record has four fields (on v1)"

git -C ia-engineering checkout -q v2
expect 0 "an upgrade checked out but not committed" -- bash "$DRIFT_358" --format tsv
expect_output "version${T}uncommitted${T}ia-engineering${T}the checkout is not the commit the project recorded (gitlink +)"
git add ia-engineering && commit_353 "chore(adopt): upgrade the framework to v2"
# The agents are regenerated, as the upgrade note says: since WU-IAENG-445
# (#471) each records the framework commit it was generated from, so the one
# generated at v1 is stale at v2. That case has its own section; this one
# keeps to the version and the files.
bash ./ia-engineering/Adapters/ai-runtimes/generate-agents.sh >/dev/null 2>&1

expect 1 "DEF-01: after the upgrade, --strict reports drift (exit 1)" -- bash "$DRIFT_358" --format tsv --strict
expect_output "version${T}tagged${T}ia-engineering${T}v2 ("
expect_output "version${T}latest${T}ia-engineering${T}last tag known locally: v2 (0 tag(s) behind)"
expect_output "version${T}recorded${T}ia-engineering${T}"
expect_output "file${T}absent${T}Registry/work-units.yml${T}re-run ia-engineering/Adapters/scripts/setup-project-bootstrap.sh generic without --force"
expect_output "file${T}absent${T}.github/workflows/control-path-guard.yml${T}re-run"
expect_output "file${T}stale${T}.github/workflows/pr-validation.yml${T}never edited, an earlier version of the template: cp ia-engineering/Adapters/github-actions/pr-validation.yml .github/workflows/pr-validation.yml"
expect_output "config${T}stale${T}.claude/skills/dashboard${T}never edited, an earlier version of the skill: cp -R ia-engineering/Adapters/ai-runtimes/claude-code/skills/dashboard/. .claude/skills/dashboard/"
expect_output "file${T}current${T}.github/workflows/data-policy.yml${T}"
expect_output "file${T}project-owned${T}.ia-engineering/risk-map.yml${T}"
expect_output "config${T}present${T}.gitattributes: /Registry/work-units.yml text eol=lf${T}"
expect_output "# check-framework-drift: 4 to act on, 0 indeterminate. 3 version item(s): 1 tagged, 1 latest, 1 recorded. 14 file(s) compared: 6 current, 2 absent, 1 stale, 5 project-owned."
expect_output "11 command path(s): 11 ok."
expect_output "path${T}ok${T}ia-engineering/Adapters/ai-runtimes/claude-code/hooks/session-start.sh${T}"
expect_output "path${T}ok${T}ia-engineering/Adapters/ai-runtimes/claude-code/hooks/context-statusline.sh${T}"
expect_output "config${T}present${T}statusLine: context-statusline.sh${T}"
fields_358 "every tsv record has four fields (DEF-01)"
T0_358="$(date +%s%N)"
expect 0 "the text format reports the same, and exits 0 without --strict" -- bash "$DRIFT_358"
printf '   info check-framework-drift.sh took %s ms on the DEF-01 adopter\n' "$(( ($(date +%s%N) - T0_358) / 1000000 ))"
expect_output "  file    stale          .github/workflows/pr-validation.yml"
expect_output "          -> never edited, an earlier version of the template: cp "

# --- stale or modified: line endings, a CR inside a line, an edit ---------------
sed 's/$/\r/' .github/workflows/pr-validation.yml > crlf.tmp && mv crlf.tmp .github/workflows/pr-validation.yml
TOTAL=$((TOTAL + 1))
# Read by bash, not grep: Git for Windows' grep drops a CR on its own.
CRLF_358="$(< .github/workflows/pr-validation.yml)"
if [[ "$CRLF_358" == *$'\r'* ]]; then
  [ -n "$VERBOSE" ] && printf '   ok   the fixture stale copy is CRLF\n'
else
  printf '   FAIL the fixture stale copy is not CRLF\n'; FAILED=$((FAILED + 1))
fi
expect 1 "a CRLF copy of an earlier template is still stale" -- bash "$DRIFT_358" --format tsv --strict
expect_output "file${T}stale${T}.github/workflows/pr-validation.yml${T}"
cp "$V1_358/pr-validation.yml" .github/workflows/pr-validation.yml
sed '3s/ /\r /' "$V1_358/pr-validation.yml" > cr.tmp && mv cr.tmp .github/workflows/pr-validation.yml
expect 1 "a CR inside a line is content: modified, never stale" -- bash "$DRIFT_358" --format tsv --strict
expect_output "file${T}modified${T}.github/workflows/pr-validation.yml${T}edited by the project, or the template was renamed: review diff ia-engineering/Adapters/github-actions/pr-validation.yml .github/workflows/pr-validation.yml; never --force"
cp "$V1_358/pr-validation.yml" .github/workflows/pr-validation.yml
echo "# the project's own line" >> .github/workflows/pr-validation.yml
expect 1 "an edited copy is modified" -- bash "$DRIFT_358" --format tsv --strict
expect_output "file${T}modified${T}.github/workflows/pr-validation.yml${T}"
echo "# the project's own line" >> .claude/skills/dashboard/SKILL.md
expect 1 "an edited skill is modified" -- bash "$DRIFT_358" --format tsv --strict
expect_output "config${T}modified${T}.claude/skills/dashboard${T}edited by the project: review diff -r"
cp "$V1_358/pr-validation.yml" .github/workflows/pr-validation.yml
cp "$V1_358/SKILL.md" .claude/skills/dashboard/SKILL.md
sed 's|OWNER/REPO|acme/widget|g' .github/ISSUE_TEMPLATE/config.yml > cfg.tmp && mv cfg.tmp .github/ISSUE_TEMPLATE/config.yml
expect 1 "a file the project is expected to edit is customized, information only" -- bash "$DRIFT_358" --format tsv --strict
expect_output "file${T}customized${T}.github/ISSUE_TEMPLATE/config.yml${T}expected to differ"
expect_output "# check-framework-drift: 4 to act on, 0 indeterminate."
git checkout -q -- .github/ISSUE_TEMPLATE/config.yml

# The statusline records of install-hooks.sh --check (WU-IAENG-379): absent
# is drift; a project statusLine kept unwrapped, or one in settings.local.json
# that shadows the project's, is information and adds nothing to act on.
jq 'del(.statusLine)' .claude/settings.json | strip_eol_cr > st.tmp && mv st.tmp .claude/settings.json
expect 1 "a settings.json without the statusLine is drift" -- bash "$DRIFT_358" --format tsv --strict
expect_output "config${T}absent${T}statusLine: context-statusline.sh${T}re-run ia-engineering/Adapters/ai-runtimes/claude-code/install-hooks.sh: it installs the context statusLine"
expect_output "# check-framework-drift: 5 to act on, 0 indeterminate."
git checkout -q -- .claude/settings.json
jq '.statusLine = {type: "command", command: "Write-Output hi", shell: "powershell"}' .claude/settings.json | strip_eol_cr > st.tmp && mv st.tmp .claude/settings.json
expect 1 "a PowerShell project statusLine kept unwrapped is information" -- bash "$DRIFT_358" --format tsv --strict
expect_output "config${T}near-miss${T}statusLine: the project statusLine is kept as it is (it runs under powershell)"
expect_output "# check-framework-drift: 4 to act on, 0 indeterminate."
git checkout -q -- .claude/settings.json
printf '{"statusLine": {"type": "command", "command": "echo mine"}}\n' > .claude/settings.local.json
expect 1 "a statusLine in settings.local.json is information, not drift" -- bash "$DRIFT_358" --format tsv --strict
expect_output "config${T}near-miss${T}.claude/settings.local.json: statusLine echo mine: Claude Code runs this one instead"
expect_output "# check-framework-drift: 4 to act on, 0 indeterminate."
rm -f .claude/settings.local.json

# The permission records of install-hooks.sh --check (WU-IAENG-458): present
# is named by its rule; absent is drift, with the re-run remedy, never the
# subject a missing settings.json gets; an allow rule for the denied tool is
# information and adds nothing to act on.
jq '.permissions.deny -= ["PowerShell"]' .claude/settings.json | strip_eol_cr > st.tmp && mv st.tmp .claude/settings.json
expect 1 "a settings.json without the PowerShell deny is drift" -- bash "$DRIFT_358" --format tsv --strict
expect_output "config${T}absent${T}permissions.deny: PowerShell${T}re-run ia-engineering/Adapters/ai-runtimes/claude-code/install-hooks.sh: it adds the rule and keeps the project's other permissions"
expect_no_output "config${T}absent${T}.claude/settings.json${T}" "a missing rule is not reported as a missing settings.json"
expect_output "# check-framework-drift: 5 to act on, 0 indeterminate."
expect 0 "the text format names the rule, with the re-run remedy" -- bash "$DRIFT_358"
expect_output "  config  absent         permissions.deny: PowerShell"
expect_output "          -> re-run ia-engineering/Adapters/ai-runtimes/claude-code/install-hooks.sh: it adds the rule"
git checkout -q -- .claude/settings.json
jq '.permissions.allow = ["PowerShell(Get-*)"]' .claude/settings.json | strip_eol_cr > st.tmp && mv st.tmp .claude/settings.json
expect 1 "an allow rule for the denied PowerShell tool is information" -- bash "$DRIFT_358" --format tsv --strict
expect_output "config${T}near-miss${T}permissions.allow: PowerShell(Get-*)  (the framework denies the PowerShell tool"
expect_output "${T}information: the project's rule is kept, and has no effect while the deny is there"
expect_output "config${T}present${T}permissions.deny: PowerShell${T}"
expect_output "# check-framework-drift: 4 to act on, 0 indeterminate."
git checkout -q -- .claude/settings.json

# --- the framework off a tag ----------------------------------------------------------
# On a side branch of the framework, so the adopters below still see v2 as
# the tip of main.
git -C "$FW_358" checkout -q -b side-358
git -C "$FW_358" commit -q --allow-empty -m "after v2"
git -C "$FW_358" checkout -q main
git -C ia-engineering fetch -q origin side-358
git -C ia-engineering checkout -q FETCH_HEAD
expect 0 "a checkout between tags" -- bash "$DRIFT_358" --format tsv
expect_output "version${T}untagged${T}ia-engineering${T}v2-1-g"
expect_output "not on a tag; nearest tag v2"
git -C ia-engineering checkout -q v2

# --- read-only: every kind of drift at once, and --remote ------------------------
# A tag the adopter has never fetched, so --remote has something to find.
git -C "$FW_358" tag v3 v2
SNAP_358A="$(snapshot_353)"
SNAP_358B="$(snapshot_353)"
same_snapshot_357 "$SNAP_358A" "$SNAP_358B" "the drift snapshot is stable without a run"
expect 0 "--remote asks the framework's remote for its tags" -- bash "$DRIFT_358" --format tsv --remote
expect_output "version${T}behind-remote${T}ia-engineering${T}last tag on the remote: v3; known locally: v2."
bash "$DRIFT_358" >/dev/null 2>&1
bash "$DRIFT_358" --format tsv --strict >/dev/null 2>&1
same_snapshot_357 "$SNAP_358A" "$(snapshot_353)" "read-only: three runs, --remote included, left the adopter identical (refs, index, config, objects, tree)"
expect 0 "without --remote nothing asks the remote" -- bash "$DRIFT_358" --format tsv
expect_no_output "version${T}behind-remote" "no remote record without --remote"

# Every git command the check and its installers run carries
# GIT_OPTIONAL_LOCKS=0, and none fetches, writes an object or sets config.
LOCKS_358="$WORK/locks-358"
mkdir -p "$LOCKS_358"
REAL_GIT_358="$(command -v git)"
cat > "$LOCKS_358/git" <<EOF
#!/usr/bin/env bash
printf '%s %s\n' "\${GIT_OPTIONAL_LOCKS:-unset}" "\$*" >> "$LOCKS_358/log"
exec "$REAL_GIT_358" "\$@"
EOF
chmod +x "$LOCKS_358/git"
: > "$LOCKS_358/log"
expect 0 "the check runs through the logging git wrapper" -- env -u GIT_OPTIONAL_LOCKS PATH="$LOCKS_358:$PATH" bash "$DRIFT_358" --remote
TOTAL=$((TOTAL + 1))
if [ "$(grep -c . "$LOCKS_358/log")" -ge 10 ] && ! grep -qv '^0 ' "$LOCKS_358/log"; then
  [ -n "$VERBOSE" ] && printf '   ok   every git command ran with GIT_OPTIONAL_LOCKS=0\n'
else
  printf '   FAIL a git command ran without GIT_OPTIONAL_LOCKS=0 (or too few were logged)\n'
  sed 's/^/        | /' "$LOCKS_358/log"; FAILED=$((FAILED + 1))
fi
TOTAL=$((TOTAL + 1))
# A config write names a value after its key, or a write option.
CFG_WRITES_358="$(awk '{ for (i = 2; i <= NF; i++) if ($i == "config") {
    n = 0; w = 0
    for (j = i + 1; j <= NF; j++) {
      if ($j ~ /^--(add|unset|unset-all|replace-all|rename-section|remove-section|edit)$/) w = 1
      else if ($j !~ /^-/) n++
    }
    if (n >= 2 || w) print; break } }' "$LOCKS_358/log")"
if grep -E -- ' (fetch|pull|update-index|add|commit|tag|update-ref)( |$)| hash-object.* -w| -w( |$)' "$LOCKS_358/log" \
   || [ -n "$CFG_WRITES_358" ]; then
  printf '   FAIL a git command that writes ran under the check\n'
  grep -E -- ' (fetch|pull|config|hash-object|update-index|add|commit|tag|update-ref)' "$LOCKS_358/log" | sed 's/^/        | /'; FAILED=$((FAILED + 1))
else
  [ -n "$VERBOSE" ] && printf '   ok   no fetch, no hash-object -w, no config write, no ref write\n'
fi
git -C "$FW_358" tag -d v3 >/dev/null

# --- D: every command path resolved, never run ------------------------------------
mkdir -p .claude/hooks
printf '#!/usr/bin/env bash\ntouch "%s/RAN"\n' "$PWD" > .claude/hooks/mine.sh
cat > .claude/settings.local.json <<'EOF'
{"hooks": {"Stop": [{"hooks": [
  {"type": "command", "command": "bash \"$CLAUDE_PROJECT_DIR/.claude/hooks/mine.sh\""},
  {"type": "command", "command": "\"$CLAUDE_PROJECT_DIR\"/.claude/hooks/gone.sh"},
  {"type": "command", "command": "jq -n 1"},
  {"type": "command", "command": "bash -c 'echo inline'"},
  {"type": "command", "command": "bash \"$CLAUDE_PROJECT_DIR/.claude/hooks/x\u001b[31m\tFORGED\nfile\tcurrent.sh\""}
]}]}}
EOF
expect 1 "a broken path in settings.local.json is drift" -- bash "$DRIFT_358" --format tsv --strict
expect_output "path${T}ok${T}.claude/hooks/mine.sh${T}"
expect_output "path${T}broken${T}.claude/hooks/gone.sh${T}not found; the hook fails, so its check is silently off; named by .claude/settings.local.json (hooks.Stop.0.hooks.1.command)."
expect_output "path${T}unresolved${T}jq${T}a command looked up on PATH"
expect_output "path${T}unresolved${T}(inline code)${T}"
expect_output "path${T}broken${T}.claude/hooks/x [31m FORGED file current.sh${T}"
expect_no_output $'\e' "no ESC from a command reaches the output (SEC-IAENG-357-01)"
expect_no_output "file${T}current.sh" "no forged record from an LF in a command"
fields_358 "every tsv record has four fields (forged command)"
TOTAL=$((TOTAL + 1))
if [ -e RAN ]; then
  printf '   FAIL a command from settings.local.json was executed\n'; FAILED=$((FAILED + 1))
else
  [ -n "$VERBOSE" ] && printf '   ok   no command from the settings was executed\n'
fi
rm .claude/settings.local.json

# A hook script deleted from the framework, then the submodule moved.
mv ia-engineering/Adapters/ai-runtimes/claude-code/hooks/stop-gate.sh stop-gate.moved
expect 1 "a framework hook script that is gone is a broken path" -- bash "$DRIFT_358" --format tsv --strict
expect_output "path${T}broken${T}ia-engineering/Adapters/ai-runtimes/claude-code/hooks/stop-gate.sh${T}not found; the hook fails, so its check is silently off; named by .claude/settings.json"
mv stop-gate.moved ia-engineering/Adapters/ai-runtimes/claude-code/hooks/stop-gate.sh
mv ia-engineering ia-moved
expect 0 "a renamed submodule breaks every framework path" -- bash ./ia-moved/Adapters/scripts/check-framework-drift.sh --format tsv
expect_output "path${T}broken${T}ia-engineering/Adapters/ai-runtimes/claude-code/hooks/session-start.sh${T}"
expect_output "path${T}broken${T}$(hooks_path_414)${T}core.hooksPath names a directory that does not exist"
mv ia-moved ia-engineering

# --- no jq: indeterminate, with its cause (issue #282) -----------------------------
# PATH without jq: each directory that holds it is replaced by a copy of its
# other entries as links, so nothing else disappears.
NOJQ_358=""
_n358=0
IFS=: read -ra _dirs358 <<< "$PATH"
for _d358 in "${_dirs358[@]}"; do
  if [ -e "$_d358/jq" ] || [ -e "$_d358/jq.exe" ]; then
    _n358=$((_n358 + 1)); mkdir -p "$WORK/nojq-358-$_n358"
    for _f358 in "$_d358"/*; do
      case "${_f358##*/}" in jq|jq.exe) ;; *) ln -s "$_f358" "$WORK/nojq-358-$_n358/" 2>/dev/null ;; esac
    done
    NOJQ_358="$NOJQ_358${NOJQ_358:+:}$WORK/nojq-358-$_n358"
  else
    NOJQ_358="$NOJQ_358${NOJQ_358:+:}$_d358"
  fi
done
TOTAL=$((TOTAL + 1))
if PATH="$NOJQ_358" command -v jq >/dev/null 2>&1; then
  printf '   FAIL the fixture PATH still finds jq\n'; FAILED=$((FAILED + 1))
else
  [ -n "$VERBOSE" ] && printf '   ok   the fixture PATH has no jq\n'
fi
expect 2 "without jq, --strict says indeterminate (exit 2)" -- env PATH="$NOJQ_358" bash "$DRIFT_358" --format tsv --strict
expect_output "path${T}indeterminate${T}.claude/settings.json${T}jq is not installed: the commands in this file are not resolved"
expect_output "config${T}indeterminate${T}hook entries${T}jq is not installed"

# --- shallow: stale or modified cannot be told -------------------------------------
adopter_358 drift-shallow v2 --depth 1
TOTAL=$((TOTAL + 1))
if [ "$(git -C ia-engineering rev-parse --is-shallow-repository)" = true ]; then
  [ -n "$VERBOSE" ] && printf '   ok   the fixture submodule is shallow\n'
else
  printf '   FAIL the fixture submodule is not shallow\n'; FAILED=$((FAILED + 1))
fi
bash ./ia-engineering/Adapters/scripts/setup-project-bootstrap.sh generic >/dev/null 2>&1
cp "$V1_358/pr-validation.yml" .github/workflows/pr-validation.yml
expect 2 "a shallow framework gives indeterminate, never stale (exit 2)" -- bash "$DRIFT_358" --format tsv --strict
expect_output "file${T}indeterminate${T}.github/workflows/pr-validation.yml${T}the framework history is shallow"
expect_no_output "file${T}stale${T}" "nothing is called stale from a shallow history"

# --- never installed: absent settings.json is not clean (issue #282) ---------------
adopter_358 drift-fresh v2
expect 1 "a never-installed adopter is drift" -- bash "$DRIFT_358" --format tsv --strict
expect_output "config${T}absent${T}.claude/settings.json${T}"
expect_output "config${T}not-evaluated${T}hook entries${T}settings.json is absent"
expect_output "file${T}absent${T}.github/workflows/pr-validation.yml${T}"
expect_no_output "path${T}" "no settings file, no command path"
expect_output "0 command path(s): none."

# --- one cause at a time, after a clean guard ----------------------------------------
adopter_358 drift-clean v2
install_358
commit_353 "chore(adopt): install the Adapters at v2"
expect 0 "a fully installed adopter at its last tag: --strict exits 0" -- bash "$DRIFT_358" --format tsv --strict
expect_output "# check-framework-drift: 0 to act on, 0 indeterminate."
cp "$V1_358/pr-validation.yml" .github/workflows/pr-validation.yml
expect 1 "one stale file alone is drift (exit 1)" -- bash "$DRIFT_358" --format tsv --strict
expect_output "# check-framework-drift: 1 to act on, 0 indeterminate."
expect_output "file${T}stale${T}.github/workflows/pr-validation.yml"
git checkout -q -- .github/workflows/pr-validation.yml
echo '{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "bash .claude/hooks/gone.sh"}]}]}}' > .claude/settings.local.json
expect 1 "one broken path alone is drift (exit 1)" -- bash "$DRIFT_358" --format tsv --strict
expect_output "# check-framework-drift: 1 to act on, 0 indeterminate."
expect_output "path${T}broken${T}.claude/hooks/gone.sh${T}"
rm .claude/settings.local.json
expect 0 "clean again once the cause is gone" -- bash "$DRIFT_358" --format tsv --strict

# settings_358 <jq program> — rewrites .claude/settings.json; only the
# line-ending CR of jq's output on Windows is dropped.
settings_358() {
  jq "$1" .claude/settings.json | sed $'s/\r$//' > settings.tmp && mv settings.tmp .claude/settings.json
}

# Each cause below alone, on the clean adopter, then undone.
settings_358 '.hooks.Stop |= map(select([.hooks[].command] | any(test("stop-gate")) | not))'
expect 1 "one missing framework hook entry alone is drift (exit 1)" -- bash "$DRIFT_358" --format tsv --strict
expect_output "config${T}absent${T}hook: Stop: stop-gate.sh${T}re-run ia-engineering/Adapters/ai-runtimes/claude-code/install-hooks.sh: it merges the missing entry"
expect_output "# check-framework-drift: 1 to act on, 0 indeterminate."
git checkout -q -- .claude/settings.json

settings_358 '.hooks.PreToolUse |= map(if .matcher == "Bash" then .hooks[0].command += " || true" else . end)'
expect 1 "a guard neutered with || true: the entry is absent, and the near miss is said (exit 1)" -- bash "$DRIFT_358" --format tsv --strict
expect_output "config${T}near-miss${T}hook: PreToolUse [Bash]: "
expect_output "${T}information: the framework's own entry runs beside it"
expect_output "config${T}absent${T}hook: PreToolUse [Bash]: block-escape-hatches.sh${T}"
expect_output "# check-framework-drift: 1 to act on, 0 indeterminate."
git checkout -q -- .claude/settings.json

echo '{"disableAllHooks": true}' > .claude/settings.local.json
expect 1 "disableAllHooks in settings.local.json alone is drift (exit 1)" -- bash "$DRIFT_358" --format tsv --strict
expect_output "config${T}disabled${T}.claude/settings.local.json${T}\"disableAllHooks\": true turns every hook off"
expect_output "# check-framework-drift: 1 to act on, 0 indeterminate."
rm .claude/settings.local.json

rm .github/workflows/data-policy.yml
expect 1 "one absent file alone is drift (exit 1)" -- bash "$DRIFT_358" --format tsv --strict
expect_output "file${T}absent${T}.github/workflows/data-policy.yml${T}re-run ia-engineering/Adapters/scripts/setup-project-bootstrap.sh generic without --force"
expect_output "# check-framework-drift: 1 to act on, 0 indeterminate."
git checkout -q -- .github/workflows/data-policy.yml

echo "# the project's own line" >> .github/workflows/framework-validation.yml
expect 1 "one modified file alone is drift (exit 1)" -- bash "$DRIFT_358" --format tsv --strict
expect_output "file${T}modified${T}.github/workflows/framework-validation.yml${T}"
expect_output "# check-framework-drift: 1 to act on, 0 indeterminate."
git checkout -q -- .github/workflows/framework-validation.yml

# A template with no committed history: indeterminate, never modified.
echo "a template never committed" > ia-engineering/Adapters/github/ISSUE_TEMPLATE/extra.md
echo "the project's copy" > .github/ISSUE_TEMPLATE/extra.md
expect 2 "a template with no history gives indeterminate, never modified (exit 2)" -- bash "$DRIFT_358" --format tsv --strict
expect_output "file${T}indeterminate${T}.github/ISSUE_TEMPLATE/extra.md${T}the template Adapters/github/ISSUE_TEMPLATE/extra.md has no committed history"
expect_no_output "file${T}modified${T}.github/ISSUE_TEMPLATE/extra.md" "no conclusion from a template without history"
rm ia-engineering/Adapters/github/ISSUE_TEMPLATE/extra.md .github/ISSUE_TEMPLATE/extra.md

# A framework whose installers report no managed file at all: the empty
# family is indeterminate, never a clean one (the Check Convention, rule 3).
sed -i "s/^record() {\$/record() { [ \"\$1\" = file ] \\&\\& return 0/" ia-engineering/Adapters/scripts/install.sh
sed -i 's/^PROJECT_OWNED_FILES=.*/PROJECT_OWNED_FILES=""/' ia-engineering/Adapters/scripts/setup-project-bootstrap.sh
expect 2 "no file record at all is indeterminate (exit 2)" -- bash "$DRIFT_358" --format tsv --strict
expect_output "file${T}indeterminate${T}(none)${T}no managed file was reported"
expect_output "1 file(s) compared: 1 indeterminate."
git -C ia-engineering checkout -q -- Adapters/scripts/install.sh Adapters/scripts/setup-project-bootstrap.sh

# Valid hooks that only a shell can read are unresolved, never broken; a
# network path is never stat-ed (SEC-IAENG-358-02).
cat > .claude/settings.local.json <<'EOF'
{"hooks": {"Stop": [{"hooks": [
  {"type": "command", "command": "bash -lc \"echo x\""},
  {"type": "command", "command": "sh -ec \"echo x\""},
  {"type": "command", "command": "python3 -m pkg"},
  {"type": "command", "command": "deno run x.ts"},
  {"type": "command", "command": "node --require=./preload.js app.js"},
  {"type": "command", "command": "bash //srv.invalid/share/x.sh"},
  {"type": "command", "command": "\\\\\\\\srv.invalid\\\\share\\\\x.sh"},
  {"type": "command", "command": "bash '/\\srv.invalid\\share\\x.sh'"},
  {"type": "command", "command": "bash '\\/srv.invalid/share/x.sh'"},
  {"type": "command", "command": "bash -O extglob .claude/hooks/x.sh"}
]}]}}
EOF
expect 0 "valid hook forms a shell reads are not drift (exit 0)" -- bash "$DRIFT_358" --format tsv --strict
expect_output "path${T}unresolved${T}(inline code)${T}the shell runs inline code (-lc)"
expect_output "path${T}unresolved${T}(inline code)${T}the shell runs inline code (-ec)"
expect_output "path${T}unresolved${T}-m${T}"
expect_output "path${T}unresolved${T}run${T}not a script path"
expect_output "path${T}unresolved${T}--require=./preload.js${T}an interpreter option"
expect_output "path${T}unresolved${T}//srv.invalid/share/x.sh${T}a network path: never touched"
expect_output "path${T}unresolved${T}\\\\srv.invalid\\share\\x.sh${T}a network path: never touched"
expect_output "path${T}unresolved${T}/\\srv.invalid\\share\\x.sh${T}a network path: never touched"
expect_output "path${T}unresolved${T}\\/srv.invalid/share/x.sh${T}a network path: never touched"
expect_output "path${T}unresolved${T}(none)${T}a shell option this check does not interpret (-O)"
expect_no_output "path${T}broken" "no valid hook form is called broken"
rm .claude/settings.local.json

# Inside double quotes a backslash before an ordinary character is kept, as
# bash keeps it.
cat > .claude/settings.local.json <<'EOF'
{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "bash \".claude/hooks/\\gone.sh\""}]}]}}
EOF
expect 1 "a backslash inside double quotes stays in the path" -- bash "$DRIFT_358" --format tsv --strict
expect_output "path${T}broken${T}.claude/hooks/\\gone.sh${T}not found"
rm .claude/settings.local.json

# core.hooksPath read as git reads it: a network value is never stat-ed, and
# a C1 control (CSI, \xc2\x9b) never reaches the output (SEC-IAENG-358-01).
HP0_358="$(git config --get core.hooksPath)"
# MSYS_NO_PATHCONV: Git Bash would otherwise rewrite the // argument.
MSYS_NO_PATHCONV=1 git config core.hooksPath //srv.invalid/hooks
expect 1 "a network core.hooksPath is unresolved, not stat-ed" -- bash "$DRIFT_358" --format tsv --strict
expect_output "path${T}unresolved${T}//srv.invalid/hooks${T}core.hooksPath is a network path"
MSYS_NO_PATHCONV=1 git config core.hooksPath '/\srv.invalid\hooks'
expect 1 "a core.hooksPath that starts with a slash and a backslash is a network path too" -- bash "$DRIFT_358" --format tsv --strict
expect_output "path${T}unresolved${T}/\\srv.invalid\\hooks${T}core.hooksPath is a network path"
git config core.hooksPath "$(printf 'x\302\23331mY')"
expect 1 "a core.hooksPath holding a C1 control is flattened" -- bash "$DRIFT_358" --format tsv --strict
expect_output "path${T}broken${T}x 31mY${T}"
expect_no_output "$(printf '\302\233')" "no C1 control from a git config value reaches the output"
# The relative value install.sh wrote before WU-IAENG-414 works in the main
# checkout, so a directory test calls it fine; a linked worktree, where the
# submodule is empty, runs no hook (issue #368). --quick is what session
# start runs, and it has to say so too.
git config core.hooksPath ia-engineering/Adapters/git-hooks
expect 1 "the relative core.hooksPath of earlier installs is broken: a linked worktree runs no hook (WU-IAENG-414)" -- \
  bash "$DRIFT_358" --format tsv --strict
expect_output "path${T}broken${T}ia-engineering/Adapters/git-hooks${T}core.hooksPath is relative: a linked git worktree"
expect 1 "--quick (session start) reports the relative core.hooksPath too" -- bash "$DRIFT_358" --quick --format tsv --strict
expect_output "path${T}broken${T}ia-engineering/Adapters/git-hooks${T}core.hooksPath is relative"
git config core.hooksPath "$HP0_358"
expect 0 "clean once more after every single cause" -- bash "$DRIFT_358" --format tsv --strict

section "check-framework-drift.sh — an unedited upgrade that keeps an earlier \$comment in settings.json is current (WU-IAENG-487, #551)"

# A project installs an earlier version, never edits .claude/settings.json,
# and upgrades by the release notes. The re-run of install-hooks.sh merges the
# new settings in and keeps the file's top-level "$comment", as it keeps every
# key of the file. The file then holds the template's settings with the
# earlier version's note: a fresh install reports it current, so the upgrade
# reports it current too, and the detail says that only the comment differs.
# Only that key is set aside: any other difference, a "$comment" below the
# top level included, is still customized. v1 is the v0.0.15 shape: another
# "$comment" and no "permissions" (the PowerShell deny came later).
EX_487="Adapters/ai-runtimes/claude-code/settings.example.json"
NOTE_487="IA Engineering, an earlier version's note."
ONLY_487="only its \"\$comment\" differs from the template, rendered for framework root ia-engineering"
new_repo fw-487
cp -R "$SCRIPTS/.." ./Adapters
cp "$SCRIPTS/../../.gitattributes" ./.gitattributes
jq --arg n "$NOTE_487" '."$comment" = $n | del(.permissions)' "$SCRIPTS/../../$EX_487" | sed $'s/\r$//' > "$EX_487"
git add -A && git commit -q -m "v1: an earlier settings template" && git tag v1
cp "$SCRIPTS/../../$EX_487" "$EX_487"
git add -A && git commit -q -m "v2: the settings template's comment and permissions change" && git tag v2
FW_487="$PWD"

new_repo drift-487
git -c protocol.file.allow=always submodule add -q "$FW_487" ia-engineering >/dev/null 2>&1
git -C ia-engineering checkout -q v1
bash "$HK_357" >/dev/null 2>&1
commit_353 "chore(adopt): install the runtime hooks at v1"
git -C ia-engineering checkout -q v2
git add ia-engineering && commit_353 "chore(adopt): upgrade the framework to v2"
expect 0 "the upgrade's re-run of install-hooks.sh merges the new rule into the v1 file" -- bash "$HK_357"
expect_output "added:   permissions.deny: PowerShell"
commit_353 "chore(adopt): merge the v2 settings"
TOTAL=$((TOTAL + 1))
if [ "$(jq -r '."$comment"' .claude/settings.json | sed $'s/\r$//')" = "$NOTE_487" ] \
   && ! bash "$HK_357" --print | sed $'s/\r$//' | cmp -s - .claude/settings.json; then
  [ -n "$VERBOSE" ] && printf '   ok   the fixture: the merged file keeps the v1 %s and is not the template byte for byte\n' "\"\$comment\""
else
  printf '   FAIL the fixture: the merged file does not keep the v1 %s, or is the template byte for byte, so the case tests nothing\n' "\"\$comment\""; FAILED=$((FAILED + 1))
fi
cp .claude/settings.json "$WORK/upgraded-487.json"

# --- #551: only the framework's "$comment" differs: current, and said -------------
expect 0 "#551: install-hooks.sh --check after an unedited upgrade exits 0" -- bash "$HK_357" --check
expect_output "settings${T}current${T}.claude/settings.json${T}$ONLY_487"
expect_no_output "settings${T}customized${T}" "#551: the unedited upgrade is not called customized by install-hooks.sh --check"
expect_output "1 settings item(s): 1 current;"
expect 0 "#551: check-framework-drift.sh after an unedited upgrade exits 0" -- bash "$DRIFT_358" --format tsv
expect_output "config${T}current${T}.claude/settings.json${T}$ONLY_487"
expect_no_output "config${T}customized${T}.claude/settings.json" "#551: the unedited upgrade is not called customized by the drift check"
expect 0 "#551: the text report says it too" -- bash "$DRIFT_358"
expect_output "only its \"\$comment\" differs"
expect_no_output "the project's own settings" "#551: the text report does not call it the project's own settings"
# A file whose "$comment" was removed holds the template's settings all the same.
jq 'del(."$comment")' "$WORK/upgraded-487.json" | sed $'s/\r$//' > .claude/settings.json
expect 0 "#551: without its \$comment, the file is current too" -- bash "$HK_357" --check
expect_output "settings${T}current${T}.claude/settings.json${T}$ONLY_487"
# A fresh install keeps its own detail: the case above is not said of it.
bash "$HK_357" --print > .claude/settings.json
expect 0 "a fresh install is current, with the fresh detail" -- bash "$DRIFT_358" --format tsv
expect_output "config${T}current${T}.claude/settings.json${T}"
expect_no_output "\$comment\" differs" "a fresh install is never said to differ in its \$comment"

# --- a real customisation beside the old "$comment": still customized ---------------
jq '.env = {"IAENG_487": "1"}' "$WORK/upgraded-487.json" | sed $'s/\r$//' > .claude/settings.json
expect 0 "another key changed beside the old \$comment: install-hooks.sh --check exits 0" -- bash "$HK_357" --check
expect_output "settings${T}customized${T}.claude/settings.json${T}the project's own settings"
expect_no_output "settings${T}current${T}" "another key changed beside the old \$comment is never current"
expect 0 "another key changed beside the old \$comment: the drift check exits 0" -- bash "$DRIFT_358" --format tsv
expect_output "config${T}customized${T}.claude/settings.json${T}the project's own settings"
jq '.hooks.Stop[0].hooks[0].timeout = 7' "$WORK/upgraded-487.json" | sed $'s/\r$//' > .claude/settings.json
expect 3 "a framework entry's field changed beside the old \$comment: an entry to act on (exit 3)" -- bash "$HK_357" --check
expect_output "settings${T}customized${T}.claude/settings.json${T}"
# Only the top-level key is the framework's note: one below it is the project's.
jq '.hooks.Stop[0]."$comment" = "the project'"'"'s own note"' "$WORK/upgraded-487.json" | sed $'s/\r$//' > .claude/settings.json
expect 0 "a \$comment below the top level, beside the old one" -- bash "$HK_357" --check
expect_output "settings${T}customized${T}.claude/settings.json${T}"
expect_no_output "settings${T}current${T}" "a \$comment below the top level is never set aside"

# --- not JSON, or no jq: never current --------------------------------------------
printf '{ "%s": "%s",\n' "\$comment" "$NOTE_487" > .claude/settings.json
expect 1 "an old \$comment in a file that is not JSON is a fault (exit 1)" -- bash "$HK_357" --check
expect_output "settings${T}fault${T}.claude/settings.json${T}jq cannot read it as JSON ("
expect 0 "the drift check says it indeterminate" -- bash "$DRIFT_358" --format tsv
expect_output "config${T}indeterminate${T}.claude/settings.json${T}jq cannot read it as JSON ("
expect_no_output "config${T}current${T}.claude/settings.json" "a file that is not JSON is never current"
cp "$WORK/upgraded-487.json" .claude/settings.json
expect 1 "without jq, the unedited upgrade is a fault, not current (exit 1)" -- env PATH="$NOJQ_358" bash "$HK_357" --check
expect_output "settings${T}fault${T}.claude/settings.json${T}jq is not installed to read it"
expect_no_output "settings${T}current${T}" "without jq, the unedited upgrade is never current"
cp "$WORK/upgraded-487.json" .claude/settings.json
expect 0 "clean again: the upgraded file restored" -- bash "$HK_357" --check

section "an exported CDPATH does not move a script's own directory (WU-IAENG-365)"

# Every script finds its siblings with SCRIPT_DIR="$(cd "$(dirname ...)" &&
# pwd)". When the dirname is relative and does not start with ".", bash's cd
# searches CDPATH first, and when a CDPATH entry matches it prints the new
# directory on stdout. With CDPATH=.:<x> exported the value captured is the
# directory twice, on two lines, and every path built from it is wrong; with
# <x> first and a same-named directory under it, cd lands in the wrong tree.
# `CDPATH=''` on the cd (the form check-employee-trailers.sh uses) turns both
# off. The scripts are called as `bash ia-engineering/...`, the form CDPATH
# applies to: the `./ia-engineering/...` form of the cases above never
# consults it, which is why none of them saw this.
#
# The test: a script run with CDPATH exported behaves exactly as without it,
# same exit, same output, from a project that holds the same-named directory
# both where it should and under a CDPATH decoy.

new_repo fw-365
cp -R "$SCRIPTS/.." ./Adapters
cp -R "$SCRIPTS/../../Registry" ./Registry
cp "$SCRIPTS/../../.gitattributes" ./.gitattributes
git add -A && git commit -q -m "framework fixture"
FW_365="$PWD"
new_repo adopter-365
git -c protocol.file.allow=always submodule add -q "$FW_365" ia-engineering >/dev/null 2>&1
git commit -q -m "chore(adopt): add the framework submodule"
ADOPTER_365="$PWD"
# The decoy carries the same relative directories, empty: a cd redirected
# into it finds no sibling script.
DECOY_365="$WORK/cdpath-decoy-365"
mkdir -p "$DECOY_365/ia-engineering/Adapters/scripts" \
         "$DECOY_365/ia-engineering/Adapters/ai-runtimes/claude-code"

# same_without_cdpath_365 <want-exit> <description> -- <command...> — the
# command exits <want-exit> with CDPATH unset, then exits the same and prints
# the same output under each exported CDPATH order.
same_without_cdpath_365() {
  local want="$1" desc="$2" base cp
  shift 2
  [ "$1" = "--" ] && shift
  expect "$want" "$desc, CDPATH unset" -- env -u CDPATH "$@" || return 1
  base="$LAST_OUTPUT"
  for cp in ".:$DECOY_365" "$DECOY_365:."; do
    expect "$want" "$desc, CDPATH=$cp exported: same exit" -- env CDPATH="$cp" "$@"
    TOTAL=$((TOTAL + 1))
    if [ "$LAST_OUTPUT" = "$base" ]; then
      [ -n "$VERBOSE" ] && printf '   ok   %s, CDPATH=%s exported: same output\n' "$desc" "$cp"
    else
      printf '   FAIL %s, CDPATH=%s exported: output differs from the run without it\n' "$desc" "$cp"
      diff <(printf '%s\n' "$base") <(printf '%s\n' "$LAST_OUTPUT") | sed 's/^/        | /'
      FAILED=$((FAILED + 1))
    fi
  done
}

cd "$ADOPTER_365" || exit 1
same_without_cdpath_365 3 "install.sh --check on a never-installed project" \
  -- bash ia-engineering/Adapters/scripts/install.sh --check
expect_output "git-hooks${T}absent${T}core.hooksPath${T}$(hooks_path_414)"
same_without_cdpath_365 3 "install-hooks.sh --check on a never-installed project" \
  -- bash ia-engineering/Adapters/ai-runtimes/claude-code/install-hooks.sh --check
same_without_cdpath_365 0 "generate-agents.sh --print-tier-map" \
  -- bash ia-engineering/Adapters/ai-runtimes/generate-agents.sh --print-tier-map
# validate-framework.sh names the root it resolved; the fixture holds no
# Employees, so it fails, but on the submodule, not elsewhere. Its inputs are
# missing, so the checks that read them could not be evaluated: exit 2, not
# the finding's 1 (WU-IAENG-390, #331).
for cp_365 in ".:$DECOY_365" "$DECOY_365:."; do
  expect 2 "validate-framework.sh, CDPATH=$cp_365 exported: validates the framework it sits in" \
    -- env CDPATH="$cp_365" bash ia-engineering/Adapters/scripts/validate-framework.sh
  expect_output "Repository: $ADOPTER_365/ia-engineering"
done

# check-risk-map.sh takes the project root as an argument, often relative.
# A plain `cd "$ROOT"` reads CDPATH too: it printed the directory into the
# report, or, with the decoy first, checked the decoy (no map) instead.
risk_project rm-cdpath-365; sound_risk_map
mkdir -p "$DECOY_365/rm-cdpath-365"
cd "$WORK" || exit 1
same_without_cdpath_365 0 "check-risk-map.sh on a relative project root" \
  -- bash "$SCRIPTS/check-risk-map.sh" rm-cdpath-365
expect_output "Risk Map is sound"

section "record sanitiser — one rule in the four TSV emitters (WU-IAENG-366)"

# install.sh, install-hooks.sh, install-skills.sh and check-framework-drift.sh
# each keep their own copy of flat(), because none of them sources another.
# The contract: the four copies are byte-identical, and each script's own
# record function, fed the same hostile string in fields 2 to 4, writes the
# same records, under the C locale and a UTF-8 one. The expected text is
# written out here, not computed with flat(), so four copies that agree on a
# wrong rule still fail.
REC_366="$WORK/rec-366"; mkdir -p "$REC_366"
# TAB, LF, CR, ESC, DEL, a C1 CSI (\xc2\x9b) and NEL (\xc2\x85), both ends of
# the C1 range (\xc2\x80, \xc2\x9f), then UTF-8 that must survive: the first
# code point past C1 (NBSP, \xc2\xa0), an e acute and an em dash.
HOSTILE_366="$(printf 'a\tb\nc\rd\033[31me\177f\302\23331mg\302\205h\302\200j\302\237k\302\240l \303\251 \342\200\224 i')"
FLAT_366="$(printf 'a b c d [31me f 31mg h j k\302\240l \303\251 \342\200\224 i')"
WANT_366="$REC_366/want"
printf 'fam\t%s\t%s\t%s\nfam\tst\tp\td\n' "$FLAT_366" "$FLAT_366" "$FLAT_366" > "$WANT_366"
sed -n '/^# >>> record sanitiser/,/^# <<< record sanitiser/p' "$SCRIPTS/install.sh" > "$REC_366/ref"

# A feeder script, not a shell function: a function reached only through
# `expect` is reported unreachable by shellcheck (SC2317), as the pre-push
# feeder above explains.
#   rec-366.sh block <script> <ref>      the script's sanitiser block is <ref>
#   rec-366.sh records <script> <fn> <locale> <hostile> <want>
#       the script's own block and record function, fed <hostile> in fields
#       2 to 4, then a plain record, write <want>: two records, four fields.
cat > "$REC_366/rec-366.sh" <<'FEED'
set -u
out="$(mktemp)"
trap 'rm -f "$out" "$out.fn" "$out.err"' EXIT
sed -n '/^# >>> record sanitiser/,/^# <<< record sanitiser/p' "$2" > "$out.fn"
if [ "$1" = block ]; then
  [ -s "$out.fn" ] || { echo "no record sanitiser block in $2"; exit 1; }
  diff "$3" "$out.fn" || exit 1
  exit 0
fi
sed -n "/^$3() {/,/^}/p" "$2" >> "$out.fn"
# stderr is kept apart: the records are stdout alone. A UTF-8 locale that
# is not one here (e acute is not one character) fails, never passes as C.
LC_ALL="$4" H="$5" FN="$out.fn" REC="$3" bash -c '
  set -u; CHECK=1; REPORT=""; ROWS=""
  case "$LC_ALL" in
    *UTF-8) e="$(printf "\303\251")"; [ "${#e}" -eq 1 ] || exit 9 ;;
  esac
  . "$FN"
  "$REC" fam "$H" "$H" "$H"
  "$REC" fam st p d
  printf "%s%s" "$REPORT" "$ROWS"' > "$out" 2> "$out.err"
if [ $? -eq 9 ]; then
  echo "LC_ALL=$4 is not a UTF-8 locale on this platform:"; cat "$out.err"; exit 1
fi
if ! cmp -s "$6" "$out"; then
  echo "records differ from the expected ones:"; od -c "$out" | head -20; exit 1
fi
[ "$(wc -l < "$out")" -eq 2 ] || { echo "not two records"; exit 1; }
awk -F '\t' 'NF != 4 { exit 1 }' "$out" || { echo "a record without four fields"; exit 1; }
FEED
for F_366 in "$SCRIPTS/install.sh" \
             "$SCRIPTS/../ai-runtimes/claude-code/install-hooks.sh" \
             "$SCRIPTS/../ai-runtimes/claude-code/install-skills.sh" \
             "$SCRIPTS/check-framework-drift.sh"; do
  B_366="$(basename "$F_366")"
  FN_366=record; [ "$B_366" = check-framework-drift.sh ] && FN_366=rec
  expect 0 "$B_366: the record sanitiser block is byte-identical to install.sh's" -- bash "$REC_366/rec-366.sh" block "$F_366" "$REC_366/ref"
  for LOC_366 in C C.UTF-8; do
    expect 0 "$B_366: $FN_366 flattens every control, C1 pairs included, keeps é and the em dash ($LOC_366)" -- bash "$REC_366/rec-366.sh" records "$F_366" "$FN_366" "$LOC_366" "$HOSTILE_366" "$WANT_366"
  done
done
# The context statusLine prints fields of Claude Code's stdin JSON through
# the same flat() (WU-IAENG-379). It writes no record, so only its block is
# compared; tests/context-statusline.sh in the hooks suite checks its output.
expect 0 "context-statusline.sh: the record sanitiser block is byte-identical to install.sh's" -- \
  bash "$REC_366/rec-366.sh" block "$SCRIPTS/../ai-runtimes/claude-code/hooks/context-statusline.sh" "$REC_366/ref"

# SEC-IAENG-366-01: the framework's path inside the project reaches the
# install.sh --check closing line. It is the project's choice (a submodule
# path), so it is flattened and goes to awk through the environment, where
# its backslashes are not decoded. A C1 control is a legal file name
# character everywhere, NTFS included.
C1_DIR_366="ia$(printf '\302\233')31mC1"
new_repo adopter-366-c1
git -c protocol.file.allow=always submodule add -q "$FW_353" "$C1_DIR_366" >/dev/null 2>&1
git commit -q -m "chore(adopt): add the framework submodule"
expect 3 "a framework path holding a C1 control: install.sh --check runs" -- bash "./$C1_DIR_366/Adapters/scripts/install.sh" --check
expect_output "absent/missing: re-run ia 31mC1/Adapters/scripts/install.sh without --force"
expect_no_output "$(printf '\302\233')" "no C1 control from the framework path reaches install.sh --check output"
# ESC and a backslash escape: Linux and macOS file names can hold both;
# NTFS refuses them, and MSYS reads a backslash as a separator, so the name
# is used only where a directory of exactly that name can be made.
ESC_DIR_366="fw$(printf '\033')[31mE"'\n'"X"
mkdir -p "$WORK/probe-366" && mkdir "$WORK/probe-366/$ESC_DIR_366" 2>/dev/null
block_begin 4 "install.sh --check with ESC and a backslash in the framework path"
if [ "$(ls "$WORK/probe-366" 2>/dev/null)" = "$ESC_DIR_366" ]; then
  new_repo adopter-366-esc
  expect 0 "git takes a framework path holding ESC and a backslash as a submodule path" -- \
    git -c protocol.file.allow=always submodule add -q "$FW_353" "$ESC_DIR_366"
  git commit -q -m "chore(adopt): add the framework submodule"
  expect 3 "a framework path holding ESC and a backslash escape: install.sh --check runs" -- bash "./$ESC_DIR_366/Adapters/scripts/install.sh" --check
  expect_output "absent/missing: re-run fw [31mE\\nX/Adapters/scripts/install.sh without --force"
  expect_no_output $'\e' "no ESC from the framework path reaches install.sh --check output"
else
  skip "$BLOCK_N" "install.sh --check with ESC and a backslash in the framework path: this file system cannot hold that name -- not a fix defect."
fi
block_end

# ------------- install.sh: the framework repository by identity (WU-IAENG-362) --
#
# install.sh decided "this is the framework repository" by comparing
# "$FRAMEWORK" and "$PROJECT" as strings. FRAMEWORK keeps the spelling the
# script was invoked by; PROJECT comes from git, which reports the directory's
# own. Invoked as /c/developpement/ai_enginering/... on Windows, or through a
# symlinked path anywhere, the framework repository was installed as an
# adopter: the adopter's eol rules instead of /Adapters/** and /Registry/**,
# and adopter next steps printed. Each other spelling is tried only where the
# platform has it: a case-folding filesystem (Windows, macOS) or a real
# symlink (Linux CI). No platform lacks both in practice; one that does
# reports the four checks as a skip, never as passed.

section "install.sh — the framework repository by identity, not spelling (WU-IAENG-362)"

INST_362="Adapters/scripts/install.sh"
NOT_INSTALLED_362="Not installed by this script, by design:"

# fw_362 — a fresh framework repository built from this checkout's Adapters/
# and Registry/, with no .gitattributes, so whatever install.sh appends is
# visible. Leaves the shell inside it; FW_362 is its path as git reports it.
fw_362() {
  new_repo fw-362
  cp -R "$SCRIPTS/.." ./Adapters
  cp -R "$SCRIPTS/../../Registry" ./Registry
  git add -A && git commit -q -m "framework fixture"
  FW_362="$PWD"
}

# framework_362 <how> — the run that just ended treated the repository as the
# framework itself: the framework-only rules, no adopter-only rule, no
# adopter next steps.
framework_362() {
  TOTAL=$((TOTAL + 1))
  if grep -qxF '/Adapters/** text eol=lf' .gitattributes 2>/dev/null \
     && grep -qxF '/Registry/** text eol=lf' .gitattributes; then
    [ -n "$VERBOSE" ] && printf '   ok   %s: the framework-only /Adapters/** and /Registry/** rules\n' "$1"
  else
    printf '   FAIL %s: .gitattributes lacks the framework-only /Adapters/** or /Registry/** rule\n' "$1"
    sed 's/^/        | /' .gitattributes 2>/dev/null
    FAILED=$((FAILED + 1))
  fi
  TOTAL=$((TOTAL + 1))
  if grep -qxF '/Dockerfile text eol=lf' .gitattributes 2>/dev/null; then
    printf '   FAIL %s: .gitattributes got the adopter-only /Dockerfile rule\n' "$1"
    FAILED=$((FAILED + 1))
  else
    [ -n "$VERBOSE" ] && printf '   ok   %s: no adopter-only rule\n' "$1"
  fi
  expect_no_output "$NOT_INSTALLED_362" "$1: no adopter next steps are printed"
}

# The spelling git reports: the control, right before and after the fix.
fw_362
expect 0 "install.sh in the framework repository, invoked by its own spelling" -- bash "$FW_362/$INST_362"
framework_362 "same spelling"

RAN_362=0

# A differently-cased spelling of the same directory (Windows, macOS).
fw_362
ALT_362="$(dirname "$FW_362")/$(basename "$FW_362" | tr '[:lower:]' '[:upper:]')"
if [ "$ALT_362" != "$FW_362" ] && [ -d "$ALT_362" ] && [ "$ALT_362" -ef "$FW_362" ]; then
  RAN_362=1
  expect 0 "install.sh in the framework repository, invoked through a differently-cased path" -- bash "$ALT_362/$INST_362"
  framework_362 "differently-cased path"
fi

# A symlinked spelling (Linux, macOS; Windows with native symlinks). `[ -L ]`
# because Git for Windows turns `ln -s` into a deep copy, which is another
# directory and would test nothing.
fw_362
LINK_362="$WORK/fw-362-link"
rm -rf "$LINK_362"
if ln -s "$FW_362" "$LINK_362" 2>/dev/null && [ -L "$LINK_362" ]; then
  RAN_362=1
  expect 0 "install.sh in the framework repository, invoked through a symlinked path" -- bash "$LINK_362/$INST_362"
  framework_362 "symlinked path"
fi
rm -rf "$LINK_362"

if [ "$RAN_362" -eq 0 ]; then
  skip 4 "install.sh framework detection under another spelling: this platform has neither a case-folding filesystem nor real symlinks -- not a fix defect."
fi

# An adopter is still an adopter: the framework copied inside a project, by
# its own spelling and, where the filesystem folds case, by another.
new_repo adopter-362
mkdir -p ia-engineering
cp -R "$SCRIPTS/.." ia-engineering/Adapters
cp -R "$SCRIPTS/../../Registry" ia-engineering/Registry
ADOPTER_362="$PWD"
expect 0 "install.sh in an adopting project" -- bash "./ia-engineering/$INST_362"
expect_output "$NOT_INSTALLED_362"
TOTAL=$((TOTAL + 1))
if grep -qxF '/Dockerfile text eol=lf' .gitattributes 2>/dev/null \
   && ! grep -qF '/Adapters/**' .gitattributes; then
  [ -n "$VERBOSE" ] && printf '   ok   the adopter gets the adopter rules and no /Adapters/** rule\n'
else
  printf '   FAIL the adopter .gitattributes is not the adopter one\n'
  sed 's/^/        | /' .gitattributes 2>/dev/null
  FAILED=$((FAILED + 1))
fi
# The adopter by another spelling, as the framework above: a differently-cased
# path where the filesystem folds case, else a symlinked one. Neither is a
# skip with its reason, never a silent omission. Not a skip per spelling: under
# CI=true a skip is a failure, and Linux CI has no case folding.
ALT_ADOPTER_362="$ADOPTER_362/IA-ENGINEERING"
LINK_ADOPTER_362="$ADOPTER_362/ia-engineering-link"
if [ -d "$ALT_ADOPTER_362" ] && [ "$ALT_ADOPTER_362" -ef "$ADOPTER_362/ia-engineering" ]; then
  expect 0 "install.sh in an adopting project, invoked through a differently-cased path" -- bash "$ALT_ADOPTER_362/$INST_362"
  expect_output "$NOT_INSTALLED_362"
elif ln -s "$ADOPTER_362/ia-engineering" "$LINK_ADOPTER_362" 2>/dev/null && [ -L "$LINK_ADOPTER_362" ]; then
  expect 0 "install.sh in an adopting project, invoked through a symlinked path" -- bash "$LINK_ADOPTER_362/$INST_362"
  expect_output "$NOT_INSTALLED_362"
else
  skip 2 "install.sh adopter under another spelling: this platform has neither a case-folding filesystem nor real symlinks -- not a fix defect."
fi
rm -rf "$LINK_ADOPTER_362"

# ------------------------------------ changelog fragments (WU-IAENG-378) ----
#
# Each Work Unit's changelog entry is a fragment, changelog.d/<id>.md, so two
# Pull Requests no longer conflict on the same CHANGELOG.md category. Its
# consumers are all run for real here: the validator's section 23 function
# (extracted as section 22's is above) on fixtures and on the real directory;
# release.sh assemble and release.sh check condition 5 in real repositories
# that carry a copy of release.sh and the shared parser; the Pull Request
# early warning on a real history.

section "changelog fragments — validator section 23, release.sh assemble, condition 5 (WU-IAENG-378)"

FRAG_TAB="$(printf '\t')"
FRAG_PARSER="$SCRIPTS/changelog-fragment.awk"
FRAG_HARNESS="$WORK/fragment-harness.sh"
{
  echo 'set -uo pipefail'
  sed -n '/^changelog_fragment_check() {/,/^}/p' "$SCRIPTS/validate-framework.sh"
  sed -n '/^changelog_fragment_advisory() {/,/^}/p' "$SCRIPTS/validate-framework.sh"
  cat <<'HARNESS'
fn="$1"; shift
"$fn" "$@"
HARNESS
} > "$FRAG_HARNESS"

expect 0 "fragments: changelog_fragment_check is extracted from the validator" -- \
  grep -q '^changelog_fragment_check() {' "$FRAG_HARNESS"
expect 0 "fragments: changelog_fragment_advisory is extracted from the validator" -- \
  grep -q '^changelog_fragment_advisory() {' "$FRAG_HARNESS"

# --- The real directory.
FRAG_ROOT="$(cd "$SCRIPTS/../.." && pwd)"
expect 0 "fragments: the real changelog.d/ passes against the real registry" -- \
  bash "$FRAG_HARNESS" changelog_fragment_check "$FRAG_ROOT/changelog.d" "$FRAG_ROOT/Registry/work-units.yml" "$FRAG_PARSER"
expect_output "total${FRAG_TAB}"
expect_output_absent "fail${FRAG_TAB}"
expect_output_absent "error${FRAG_TAB}"

# --- Fixtures: a README, a registry of WU-T-1 and WU-T-2, a valid WU-T-1.
FRAG_FIX="$WORK/fragments"
frag_fixture() {
  rm -rf "$FRAG_FIX"
  mkdir -p "$FRAG_FIX/changelog.d"
  echo "# Changelog Fragments" > "$FRAG_FIX/changelog.d/README.md"
  printf 'work_units:\n  - id: WU-T-1\n    milestone: Testing\n  - id: WU-T-2\n    milestone: Testing\n' > "$FRAG_FIX/work-units.yml"
  printf '### Added\n\n- a valid entry\n' > "$FRAG_FIX/changelog.d/WU-T-1.md"
}
# frag_case <description> <expected output> — the fixture must report it.
frag_case() {
  expect 0 "fragments: $1 is reported" -- \
    bash "$FRAG_HARNESS" changelog_fragment_check "$FRAG_FIX/changelog.d" "$FRAG_FIX/work-units.yml" "$FRAG_PARSER"
  expect_output "$2"
}

frag_fixture
printf '### Fixed\r\n\r\n- a fix checked out CRLF\r\n  continued (#5)\r\n' > "$FRAG_FIX/changelog.d/WU-T-2.md"
expect 0 "fragments: an entry and a CRLF entry pass" -- \
  bash "$FRAG_HARNESS" changelog_fragment_check "$FRAG_FIX/changelog.d" "$FRAG_FIX/work-units.yml" "$FRAG_PARSER"
expect_output "total${FRAG_TAB}2"
expect_output_absent "fail${FRAG_TAB}"
expect_output_absent "error${FRAG_TAB}"

frag_fixture
printf 'No changelog entry: tests only\n' > "$FRAG_FIX/changelog.d/WU-T-2.md"
expect 0 "fragments: an exemption with a reason passes" -- \
  bash "$FRAG_HARNESS" changelog_fragment_check "$FRAG_FIX/changelog.d" "$FRAG_FIX/work-units.yml" "$FRAG_PARSER"
expect_output_absent "fail${FRAG_TAB}"
expect_output_absent "error${FRAG_TAB}"

frag_fixture
printf '### Added\n\n- x\n' > "$FRAG_FIX/changelog.d/WU-T-9.md"
frag_case "a fragment of an unregistered Work Unit" "names WU-T-9, which $FRAG_FIX/work-units.yml does not register"

frag_fixture
printf '### Upgrade\n\n- x\n' > "$FRAG_FIX/changelog.d/WU-T-2.md"
frag_case "a heading outside Keep a Changelog's six and Notes" "'### Upgrade' is not an allowed heading"

# An upgrade note is a bullet under ### Notes (Director, 23 Oct 2026).
frag_fixture
printf '### Notes\n\n- re-run install.sh after upgrading\n' > "$FRAG_FIX/changelog.d/WU-T-2.md"
expect 0 "fragments: an upgrade note under ### Notes passes" -- \
  bash "$FRAG_HARNESS" changelog_fragment_check "$FRAG_FIX/changelog.d" "$FRAG_FIX/work-units.yml" "$FRAG_PARSER"
expect_output "total${FRAG_TAB}2"
expect_output_absent "fail${FRAG_TAB}"
expect_output_absent "error${FRAG_TAB}"
frag_fixture
printf '### Notes\n\nAn upgrade paragraph, not a bullet.\n' > "$FRAG_FIX/changelog.d/WU-T-2.md"
frag_case "an upgrade note that is prose, not a bullet" "neither a '- ' bullet nor an indented continuation"

frag_fixture
printf '## Added\n\n- x\n' > "$FRAG_FIX/changelog.d/WU-T-2.md"
frag_case "a level-2 heading" "only '### <Category>' headings are allowed"

frag_fixture
printf '### Added\n\n### Fixed\n\n- x\n' > "$FRAG_FIX/changelog.d/WU-T-2.md"
frag_case "a heading with no bullet" "'### Added' has no '- ' bullet under it"

frag_fixture
printf '### Added\n\nA paragraph, not a bullet.\n' > "$FRAG_FIX/changelog.d/WU-T-2.md"
frag_case "a paragraph under a heading" "neither a '- ' bullet nor an indented continuation"

frag_fixture
printf 'No changelog entry:\n' > "$FRAG_FIX/changelog.d/WU-T-2.md"
frag_case "an exemption with no reason" "'No changelog entry:' gives no reason"

frag_fixture
printf 'No changelog entry: tests only\n### Added\n\n- x\n' > "$FRAG_FIX/changelog.d/WU-T-2.md"
frag_case "an exemption beside an entry" "'No changelog entry:' must be the fragment's only line"

frag_fixture
: > "$FRAG_FIX/changelog.d/WU-T-2.md"
frag_case "an empty fragment" "the fragment is empty"

frag_fixture
echo "notes" > "$FRAG_FIX/changelog.d/notes.txt"
frag_case "a stray file" "$FRAG_FIX/changelog.d/notes.txt is not a fragment"

frag_fixture
printf '### Added\n\n- x\n' > "$FRAG_FIX/changelog.d/wu-t-2.md"
frag_case "a lowercase fragment name" "$FRAG_FIX/changelog.d/wu-t-2.md is not a fragment"

frag_fixture
rm -f "$FRAG_FIX/changelog.d/README.md"
frag_case "a missing README.md" "changelog.d/README.md is missing"

frag_fixture
rm -rf "$FRAG_FIX/changelog.d"
expect 1 "fragments: a missing changelog.d/ fails, not passes" -- \
  bash "$FRAG_HARNESS" changelog_fragment_check "$FRAG_FIX/changelog.d" "$FRAG_FIX/work-units.yml" "$FRAG_PARSER"
expect_output "changelog.d/ is missing"

# SEC-IAENG-378-01: an HTML comment opener in a bullet or a continuation line
# hides every later entry of the section in the published notes, Security
# included. So does a line that opens an HTML block. All three are refused.
frag_fixture
printf '### Added\n\n- a minor wording fix\n  <!--\n' > "$FRAG_FIX/changelog.d/WU-T-2.md"
frag_case "an HTML comment opener on a continuation line (SEC-IAENG-378-01)" "an HTML comment marker"
frag_fixture
printf '### Added\n\n- a fix <!-- hidden\n' > "$FRAG_FIX/changelog.d/WU-T-2.md"
frag_case "an HTML comment opener inside a bullet (SEC-IAENG-378-01)" "an HTML comment marker"
frag_fixture
printf '### Added\n\n- <details>\n' > "$FRAG_FIX/changelog.d/WU-T-2.md"
frag_case "a bullet that opens an HTML block (SEC-IAENG-378-01)" "starts with '<'"

# A symbolic link is not a fragment (SEC-IAENG-378-01, N2).
block_begin 2 "fragments: a symlinked fragment"
frag_fixture
printf '### Added\n\n- x\n' > "$FRAG_FIX/target.md"
if ln -s "$FRAG_FIX/target.md" "$FRAG_FIX/changelog.d/WU-T-2.md" 2>/dev/null && [ -L "$FRAG_FIX/changelog.d/WU-T-2.md" ]; then
  frag_case "a symlinked fragment" "$FRAG_FIX/changelog.d/WU-T-2.md is not a fragment"
else
  skip "$BLOCK_N" "fragments: a symlinked fragment -- this platform has no real symlinks, not a fix defect."
fi
block_end

# A parser that does not run, or runs and prints no record, is a failure and
# not a clean fragment: a correct parse always prints ENTRY, EXEMPT or ERROR.
printf 'BEGIN {\n' > "$WORK/frag-parser-broken.awk"
printf 'BEGIN { exit 0 }\n' > "$WORK/frag-parser-silent.awk"
frag_fixture
expect 0 "fragments: a parser with a syntax error is reported" -- \
  bash "$FRAG_HARNESS" changelog_fragment_check "$FRAG_FIX/changelog.d" "$FRAG_FIX/work-units.yml" "$WORK/frag-parser-broken.awk"
expect_output "the fragment parser did not run"
expect 0 "fragments: a parser that prints no record is reported" -- \
  bash "$FRAG_HARNESS" changelog_fragment_check "$FRAG_FIX/changelog.d" "$FRAG_FIX/work-units.yml" "$WORK/frag-parser-silent.awk"
expect_output "the fragment parser did not run"

# --- release.sh in a real repository: a copy of release.sh and the parser,
# a registry of the Testing milestone, and a CHANGELOG.md with entries written
# before fragments existed. The first [Unreleased] bullet names WU-T-3 in its
# text: a mention, not an entry.
frag_release_repo() {
  new_repo "$1"
  mkdir -p Adapters/scripts changelog.d Registry
  cp "$SCRIPTS/release.sh" "$FRAG_PARSER" Adapters/scripts/
  echo "# Changelog Fragments" > changelog.d/README.md
  echo "work_units:" > Registry/work-units.yml
  local id
  for id in WU-T-1 WU-T-2 WU-T-3; do
    printf '  - id: %s\n    employee: Release Manager\n    title: t\n    milestone: Testing\n' "$id" >> Registry/work-units.yml
  done
  cat > CHANGELOG.md <<'EOF'
# Changelog

Intro.

---

## [Unreleased] - Testing

### Added

- an entry written before fragments, which names WU-T-3 in its text (WU-T-1)

### Notes

A note that stays after the six categories.

## [0.0.1] - Earlier

### Added

- the first release (WU-T-0)
EOF
}

# The assembly: categories in Keep a Changelog's order, Notes after them, the
# existing bullet first, the fragments by Work Unit NUMBER (2 before 10), the
# id appended where a bullet lacks it, the exemption as a comment at the end.
frag_release_repo frag-assemble
printf '  - id: WU-T-10\n    employee: Release Manager\n    title: t\n    milestone: Testing\n' >> Registry/work-units.yml
printf '### Notes\n\n- run the installer again after upgrading\n\n### Added\n\n- added by ten\n' > changelog.d/WU-T-10.md
printf '### Security\n\n- a security fix (#5)\n\n### Added\n\n- added by two\n  continued\n' > changelog.d/WU-T-2.md
printf 'No changelog entry: tests only\n' > changelog.d/WU-T-3.md
cat > "$WORK/frag-expected.md" <<'EOF'
# Changelog

Intro.

---

## [Unreleased] - Testing

### Added

- an entry written before fragments, which names WU-T-3 in its text (WU-T-1)
- added by two
  continued (WU-T-2)
- added by ten (WU-T-10)

### Security

- a security fix (#5) (WU-T-2)

### Notes

A note that stays after the six categories.

- run the installer again after upgrading (WU-T-10)

<!-- No changelog entry (WU-T-3): tests only -->

## [0.0.1] - Earlier

### Added

- the first release (WU-T-0)
EOF
expect 0 "assemble: three fragments fold into [Unreleased]" -- bash Adapters/scripts/release.sh assemble
expect_output "Assembled 3 fragment(s)"
expect 0 "assemble: CHANGELOG.md is exactly the expected assembly (category order, Work Unit order, ids, upgrade note under Notes after its prose, exemption)" -- \
  diff "$WORK/frag-expected.md" CHANGELOG.md
expect 0 "assemble: the assembled fragments are deleted and README.md is kept" -- \
  test ! -e changelog.d/WU-T-2.md -a ! -e changelog.d/WU-T-3.md -a ! -e changelog.d/WU-T-10.md -a -f changelog.d/README.md
cp CHANGELOG.md "$WORK/frag-after.md"
expect 0 "assemble: a second run with no fragment changes nothing" -- bash Adapters/scripts/release.sh assemble
expect_output "No fragment in changelog.d/"
expect 0 "assemble: the second run left CHANGELOG.md byte-identical" -- cmp -s "$WORK/frag-after.md" CHANGELOG.md

# An upgrade note when the section has no ### Notes yet: one is added, after
# the six categories.
frag_release_repo frag-assemble-newnotes
awk '/^### Notes$/ { skip = 1; next } /^## \[0\.0\.1\]/ { skip = 0 } !skip' CHANGELOG.md > CHANGELOG.tmp && mv CHANGELOG.tmp CHANGELOG.md
printf '### Notes\n\n- the config key moved\n\n### Fixed\n\n- a fix\n' > changelog.d/WU-T-2.md
cat > "$WORK/frag-expected-notes.md" <<'EOF'
# Changelog

Intro.

---

## [Unreleased] - Testing

### Added

- an entry written before fragments, which names WU-T-3 in its text (WU-T-1)

### Fixed

- a fix (WU-T-2)

### Notes

- the config key moved (WU-T-2)

## [0.0.1] - Earlier

### Added

- the first release (WU-T-0)
EOF
expect 0 "assemble: an upgrade note with no ### Notes in the section" -- bash Adapters/scripts/release.sh assemble
expect 0 "assemble: a ### Notes is added after the six categories, holding the upgrade note" -- \
  diff "$WORK/frag-expected-notes.md" CHANGELOG.md

# CRLF: a Windows checkout of CHANGELOG.md keeps CRLF on every line, new ones
# included — the rewrite is not a whole-file line-ending change.
frag_release_repo frag-assemble-crlf
awk '{ printf "%s\r\n", $0 }' CHANGELOG.md > CHANGELOG.crlf && mv CHANGELOG.crlf CHANGELOG.md
printf '### Fixed\r\n\r\n- a fix\r\n' > changelog.d/WU-T-2.md
expect 0 "assemble: a CRLF CHANGELOG.md and a CRLF fragment assemble" -- bash Adapters/scripts/release.sh assemble
FRAG_CR="$(tr -cd '\r' < CHANGELOG.md | wc -c | tr -d ' ')"
FRAG_LF="$(tr -cd '\n' < CHANGELOG.md | wc -c | tr -d ' ')"
expect 0 "assemble: every line of the CRLF CHANGELOG.md still ends CRLF ($FRAG_CR CR, $FRAG_LF LF)" -- \
  test "$FRAG_LF" -gt 0 -a "$FRAG_CR" = "$FRAG_LF"
expect 0 "assemble: the CRLF fragment's bullet is in the Fixed section" -- grep -q '^- a fix (WU-T-2)' CHANGELOG.md

# All or nothing: one malformed fragment refuses the run and changes nothing.
frag_release_repo frag-assemble-bad
cp CHANGELOG.md "$WORK/frag-before.md"
printf '### Added\n\n- fine\n' > changelog.d/WU-T-2.md
printf '### Upgrade\n\n- not an allowed heading\n' > changelog.d/WU-T-3.md
expect 1 "assemble: a malformed fragment refuses the run" -- bash Adapters/scripts/release.sh assemble
expect_output "changelog.d/WU-T-3.md line 1: '### Upgrade' is not an allowed heading"
expect 0 "assemble: the refused run left CHANGELOG.md unchanged" -- cmp -s "$WORK/frag-before.md" CHANGELOG.md
expect 0 "assemble: the refused run deleted no fragment, the valid one included" -- test -f changelog.d/WU-T-2.md -a -f changelog.d/WU-T-3.md

frag_release_repo frag-assemble-stray
printf '### Added\n\n- fine\n' > changelog.d/WU-T-2.md
echo "draft" > changelog.d/draft.md
expect 1 "assemble: a file that is not a fragment refuses the run" -- bash Adapters/scripts/release.sh assemble
expect_output "holds entries that are not fragments: changelog.d/draft.md"
expect 0 "assemble: the stray-file refusal deleted nothing" -- test -f changelog.d/WU-T-2.md

frag_release_repo frag-assemble-nounreleased
sed 's/^## \[Unreleased\] - Testing$/## [0.0.2] - Testing/' CHANGELOG.md > CHANGELOG.tmp && mv CHANGELOG.tmp CHANGELOG.md
printf '### Added\n\n- fine\n' > changelog.d/WU-T-2.md
expect 1 "assemble: no [Unreleased] section refuses the run" -- bash Adapters/scripts/release.sh assemble
expect_output "has no '## [Unreleased]' section"

# frag_untouched <description> <fragment...> — CHANGELOG.md is byte-identical
# to the copy taken before the run, and every fragment named is still there.
frag_untouched() {
  local desc="$1" ok=0 f
  shift
  cmp -s "$WORK/frag-before.md" CHANGELOG.md || ok=1
  for f in "$@"; do [ -f "$f" ] || ok=1; done
  expect 0 "$desc" -- test "$ok" -eq 0
}

# SEC-IAENG-378-01: a fragment that would hide the rest of the section.
frag_release_repo frag-assemble-comment
cp CHANGELOG.md "$WORK/frag-before.md"
printf '### Added\n\n- a minor wording fix\n  <!--\n' > changelog.d/WU-T-2.md
printf '### Security\n\n- a security fix\n' > changelog.d/WU-T-3.md
expect 1 "assemble: a fragment with an HTML comment opener refuses the run (SEC-IAENG-378-01)" -- bash Adapters/scripts/release.sh assemble
expect_output "changelog.d/WU-T-2.md line 4: an HTML comment marker"
frag_untouched "assemble: the comment refusal left CHANGELOG.md unchanged and deleted nothing" \
  changelog.d/WU-T-2.md changelog.d/WU-T-3.md

# A parser that does not run, or prints nothing, refuses the run: before, the
# fragment was deleted with nothing added.
frag_release_repo frag-assemble-parser
cp CHANGELOG.md "$WORK/frag-before.md"
printf '### Added\n\n- fine\n' > changelog.d/WU-T-2.md
cp "$WORK/frag-parser-broken.awk" Adapters/scripts/changelog-fragment.awk
expect 1 "assemble: a parser with a syntax error refuses the run" -- bash Adapters/scripts/release.sh assemble
expect_output "the fragment parser did not run"
cp "$WORK/frag-parser-silent.awk" Adapters/scripts/changelog-fragment.awk
expect 1 "assemble: a parser that prints no record refuses the run" -- bash Adapters/scripts/release.sh assemble
expect_output "the fragment parser did not run"
frag_untouched "assemble: the parser refusals left CHANGELOG.md unchanged and deleted nothing" \
  changelog.d/WU-T-2.md

# A CHANGELOG.md that cannot be written refuses the run and deletes nothing:
# before, the fragments were deleted and the run exited 0.
block_begin 3 "assemble: an unwritable CHANGELOG.md"
frag_release_repo frag-assemble-readonly
cp CHANGELOG.md "$WORK/frag-before.md"
printf '### Added\n\n- fine\n' > changelog.d/WU-T-2.md
chmod a-w CHANGELOG.md
if [ ! -w CHANGELOG.md ]; then
  expect 1 "assemble: an unwritable CHANGELOG.md refuses the run" -- bash Adapters/scripts/release.sh assemble
  expect_output "CHANGELOG.md could not be written"
  frag_untouched "assemble: the write refusal deleted no fragment and left CHANGELOG.md unchanged" \
    changelog.d/WU-T-2.md
else
  skip "$BLOCK_N" "assemble: an unwritable CHANGELOG.md -- chmod a-w leaves it writable here (running as root), not a fix defect."
fi
chmod u+w CHANGELOG.md
block_end

# --- release.sh check, condition 5. The other conditions fail in a fixture
# (no host, no validator, not develop), so the exit is 1 throughout and each
# case reads condition 5's own line. A failing case also reads that the "all
# accounted for" ok line is absent: without its "nothing missing" guard, the
# report printed it beside the failure and every case still passed (QA
# Engineer, PR #496 round 2, Note 2).
frag_release_repo frag-cond5
printf '### Added\n\n- x\n' > changelog.d/WU-T-2.md
git add -A && git commit -q -m "fixture"
expect 1 "condition 5: a Work Unit with no fragment and only a mention in the section fails" -- \
  bash Adapters/scripts/release.sh check --milestone Testing
expect_output "1 of 3 Work Units for 'Testing' have no changelog fragment, entry or exemption: WU-T-3"
expect_output_absent "Work Units for 'Testing' accounted for"

printf 'No changelog entry: tests only\n' > changelog.d/WU-T-3.md
git add -A && git commit -q -m "fixture: exemption"
expect 1 "condition 5: with an exemption fragment for WU-T-3, all three are accounted for" -- \
  bash Adapters/scripts/release.sh check --milestone Testing
expect_output "all 3 Work Units for 'Testing' accounted for: 2 fragment(s) waiting in changelog.d/, 1 named in '## [Unreleased] - Testing'"
expect_output_absent "have no changelog fragment"

# Step 2 done: assembled, heading versioned. The fragments are gone and the
# section now names all three — the exemption by its comment line.
bash Adapters/scripts/release.sh assemble > /dev/null 2>&1
sed 's/^## \[Unreleased\] - Testing$/## [0.0.2] - Testing/' CHANGELOG.md > CHANGELOG.tmp && mv CHANGELOG.tmp CHANGELOG.md
git add -A && git commit -q -m "fixture: bump"
expect 1 "condition 5: after the assembly and the bump, all three are named in the versioned section" -- \
  bash Adapters/scripts/release.sh check --milestone Testing
expect_output "all 3 Work Units for 'Testing' accounted for: 0 fragment(s) waiting in changelog.d/, 3 named in '## [0.0.2] - Testing'"

# A fragment merged after the assembly will not ship in these notes.
printf '### Fixed\n\n- late\n' > changelog.d/WU-T-2.md
git add -A && git commit -q -m "fixture: late fragment"
expect 1 "condition 5: a fragment left after the bump fails" -- \
  bash Adapters/scripts/release.sh check --milestone Testing
expect_output "fragments not assembled into '## [0.0.2] - Testing': WU-T-2"

# Accounting is by bullet: a wrapped bullet's id is the final group of its
# LAST line, as the assembler writes it. An exemption comment counts only with
# a reason and its closing "-->" (SEC-IAENG-378-01, N1): an unclosed one hides
# the rest of the section.
frag_release_repo frag-cond5-bullet
awk '/^## \[0\.0\.1\]/ { print "<!-- No changelog entry (WU-T-2):  -->"; print "<!-- No changelog entry (WU-T-2): a reason, never closed"; print "" }
     { print }
     /^- an entry written before fragments/ { print "- a wrapped bullet that cites (WU-T-3)"; print "  and continues (WU-T-1)" }' CHANGELOG.md > CHANGELOG.tmp && mv CHANGELOG.tmp CHANGELOG.md
git add -A && git commit -q -m "fixture"
expect 1 "condition 5: a wrapped bullet's first-line group, an empty-reason and an unclosed exemption count for nothing" -- \
  bash Adapters/scripts/release.sh check --milestone Testing
expect_output "2 of 3 Work Units for 'Testing' have no changelog fragment, entry or exemption: WU-T-2 WU-T-3"

# Without changelog.d/ the section alone accounts (Workflows/RELEASE.md Step
# 2: a repository without it writes CHANGELOG.md directly). WU-T-1 is named
# there; WU-T-2 and WU-T-3 are not, so the condition still fails, and names
# them (WU-IAENG-447: before, the missing directory was the whole verdict).
# This fixture fails other conditions too (no origin, no validator), so its
# exit 1 says nothing about condition 5: the line is read with its "FAIL  "
# prefix. Without it, the case passed with that line turned into an ok
# (Code Reviewer, PR #496, mutant M8b).
frag_release_repo frag-cond5-nodir
rm -rf changelog.d
git add -A && git commit -q -m "fixture"
expect 1 "condition 5 without changelog.d/: Work Units not named in the section fail it" -- \
  bash Adapters/scripts/release.sh check --milestone Testing
expect_output "FAIL  2 of 3 Work Units for 'Testing' are not named in '## [Unreleased] - Testing': WU-T-2 WU-T-3"
expect_output_absent "FAIL  changelog.d/ is missing"

# --- release.sh in an adopting project (WU-IAENG-447, issue #469). The
# framework is a SUBMODULE at ia-engineering/, as Workflows/ONBOARDING.md
# installs it, and release.sh runs the way an adopter runs it: by the
# relative path ./ia-engineering/Adapters/scripts/release.sh, from the
# project's root. Before the fix the script took the framework's directory
# as the repository under release, so it reviewed the submodule (a detached
# HEAD, the framework's VERSION.md and milestone) and never the project. Its
# host lookup recomputed its own directory from that relative path after
# changing directory, and reported resolve-host.sh missing.
#
# The fixture framework has its own version (v9.9.9) and an unreleased
# milestone (FrameworkNext), so a check that reviews the framework says so in
# its output. Its validate-framework.sh passes only when run from the
# framework's root, which is where the adopter's Framework Validation check
# runs it.

section "release.sh in an adopting project — the project's release, not the framework's (WU-IAENG-447, #469)"

new_repo fw-447
mkdir -p Adapters/scripts Registry
cp "$SCRIPTS/release.sh" "$FRAG_PARSER" "$SCRIPTS/resolve-host.sh" Adapters/scripts/
cp -R "$SCRIPTS/hosts" Adapters/scripts/hosts
cat > Adapters/scripts/validate-framework.sh <<'EOF'
#!/usr/bin/env bash
# Fixture: passes only when run from the framework's root.
[ -f Adapters/scripts/release.sh ] && grep -q '^\*\*v9\.9\.9\*\*$' VERSION.md
EOF
# The fixture's host answers as a forge with green CI and no open defect
# would, so a project that meets every condition passes Step 1 outright and
# the closing line can be read. The rules stay release.sh's own.
printf '#!/usr/bin/env bash\necho success\n' > Adapters/scripts/hosts/none/ci-conclusion.sh
printf '#!/usr/bin/env bash\nexit 0\n' > Adapters/scripts/hosts/none/open-bugs.sh
printf '# Version\n\n**v9.9.9**\n' > VERSION.md
printf '# Changelog\n\n## [9.9.9] - Framework\n\n### Added\n\n- a line (WU-F-0)\n- another line (WU-F-0)\n' > CHANGELOG.md
printf 'work_units:\n  - id: WU-F-1\n    employee: Release Manager\n    title: t\n    milestone: FrameworkNext\n' > Registry/work-units.yml
git add -A && git commit -q -m "framework fixture"
FW_447="$PWD"

# adopter_447 <name> — a project whose main predates the adoption, on a
# develop that holds the fixture framework as a submodule and two Bootstrap
# Work Units, with a bare origin; leaves the shell inside it.
adopter_447() {
  new_repo "$1"
  git init -q --bare "$WORK/$1-origin.git"
  git remote add origin "$WORK/$1-origin.git"
  git switch -q -c develop
  git -c protocol.file.allow=always submodule add -q "$FW_447" ia-engineering >/dev/null 2>&1
  mkdir -p Registry
  printf 'work_units:\n' > Registry/work-units.yml
  local id
  for id in WU-P-1 WU-P-2; do
    printf '  - id: %s\n    employee: DevOps Engineer\n    title: t\n    milestone: Bootstrap\n' "$id" >> Registry/work-units.yml
  done
  git add -A
  git commit -q -m "chore(adoption): adopt

Work Unit: WU-P-1

Employee: DevOps Engineer"
  echo "# Project" > CLAUDE.md
  git add -A
  git commit -q -m "docs(adoption): CLAUDE.md

Work Unit: WU-P-2

Employee: DevOps Engineer"
}

# rel_447_first_changelog — the CHANGELOG.md an adopting project writes before
# its first release: no version section yet, its Bootstrap Work Units named.
rel_447_first_changelog() {
  cat > CHANGELOG.md <<'EOF'
# Changelog

## [Unreleased] - Bootstrap

### Added

- IA Engineering adopted (WU-P-1)
- CLAUDE.md (WU-P-2)
EOF
  git add -A && git commit -q -m "docs: start the changelog"
  git push -q origin develop > /dev/null 2>&1
}

adopter_447 rel-447-first
rel_447_first_changelog
REL_447_ROOT="$(cd "$(git rev-parse --show-toplevel)" && pwd)"
expect 0 "adopter, first release, Step 1: release.sh run from the project root passes" -- \
  bash ./ia-engineering/Adapters/scripts/release.sh check
expect_line "Repository: $REL_447_ROOT"
expect_output "Framework:  "
expect_line "   ok    on develop"
expect_line "   ok    in sync with origin/develop"
expect_output "no version released yet"
expect_output "Ready for Step 2, the first release's"
expect_output_absent "could not read the current version"
expect_output "all 2 registered Work Units for 'Bootstrap' are on develop"
expect_output "all 2 Work Units for 'Bootstrap' named in '## [Unreleased] - Bootstrap'"
expect_output_absent "resolve-host.sh is missing"
expect_output "ok    validate-framework.sh passes"
expect_output_absent "v9.9.9"
expect_output_absent "FrameworkNext"

# From a subdirectory of the project, the same project.
mkdir -p sub
cd sub || exit 1
expect 0 "adopter: release.sh run from a subdirectory reviews the same project" -- \
  bash ../ia-engineering/Adapters/scripts/release.sh check
expect_line "Repository: $REL_447_ROOT"
expect_output_absent "resolve-host.sh is missing"
cd .. || exit 1
rmdir sub

# The two relaxed readings keep their failures. Each case below is this same
# project, which passed above, with one thing changed, so its exit 1 and the
# single unmet condition can come only from the reading under test. Without
# them, either reading could pass everything and no case would notice (Code
# Reviewer, PR #496, mutants M8b and M2b).
#
# No changelog.d/: a merged Work Unit that the section does not name fails
# condition 5, and the release is not ready. No "all named" ok line may say
# otherwise beside that failure: without the "nothing missing" guard on that
# line, the report printed both, and every case still passed (QA Engineer and
# Code Reviewer, PR #496 round 2, mutant M12). The string cannot match the
# FAIL line, which reads "are not named in".
sed '/(WU-P-2)$/d' CHANGELOG.md > CHANGELOG.tmp && mv CHANGELOG.tmp CHANGELOG.md
git add -A && git commit -q -m "fixture: WU-P-2 not named"
git push -q origin develop > /dev/null 2>&1
expect 1 "adopter, first release: a Work Unit the section does not name fails Step 1" -- \
  bash ./ia-engineering/Adapters/scripts/release.sh check
expect_output "FAIL  1 of 2 Work Units for 'Bootstrap' are not named in '## [Unreleased] - Bootstrap': WU-P-2"
expect_output_absent "Work Units for 'Bootstrap' named in"
expect_line "   1 condition(s) not met."
expect_output_absent "Ready for Step 2"
rel_447_first_changelog

# A VERSION.md whose version cannot be read is not a first release, even with
# no version section yet: only an absent VERSION.md is.
printf '# Version\n\nv0.1.0\n' > VERSION.md
git add -A && git commit -q -m "fixture: VERSION.md without its version line"
git push -q origin develop > /dev/null 2>&1
expect 1 "adopter, first release: a VERSION.md with no **vX.Y.Z** line fails Step 1" -- \
  bash ./ia-engineering/Adapters/scripts/release.sh check
expect_line "   FAIL  could not read the current version from VERSION.md"
expect_line "   1 condition(s) not met."
expect_output_absent "no version released yet"
rm VERSION.md
git add -A && git commit -q -m "fixture: VERSION.md removed"
git push -q origin develop > /dev/null 2>&1

# Step 2 of the first release: VERSION.md created, the section versioned.
printf '# Version\n\n**v0.1.0**\n' > VERSION.md
sed 's/^## \[Unreleased\] - Bootstrap$/## [0.1.0] - Bootstrap/' CHANGELOG.md > CHANGELOG.tmp && mv CHANGELOG.tmp CHANGELOG.md
git add -A && git commit -q -m "chore(release): v0.1.0"
git push -q origin develop > /dev/null 2>&1
expect 0 "adopter, first release, after Step 2: the project's version and section" -- \
  bash ./ia-engineering/Adapters/scripts/release.sh check --milestone Bootstrap
expect_output "ok    VERSION.md says v0.1.0"
expect_output "ok    CHANGELOG.md section for v0.1.0 present"
expect_output "all 2 Work Units for 'Bootstrap' named in '## [0.1.0] - Bootstrap'"
expect_output "Ready for Step 3"
expect_output_absent "no version released yet"

# Without --milestone the versioned section marks Bootstrap released, as it
# does for any milestone after its bump, and the check says so.
expect 0 "adopter, after Step 2, without --milestone" -- \
  bash ./ia-engineering/Adapters/scripts/release.sh check
expect_output "every registry milestone already has a CHANGELOG.md section"

# A VERSION.md that cannot be read is still a failure once a version section
# exists: the first-release reading applies only before any.
rm VERSION.md
git add -A && git commit -q -m "fixture: VERSION.md lost"
expect 1 "adopter: no VERSION.md after a version section is a failure" -- \
  bash ./ia-engineering/Adapters/scripts/release.sh check --milestone Bootstrap
expect_output "FAIL  could not read the current version from VERSION.md"

# No CHANGELOG.md: reported, and the check runs to its result. The
# first-release reading needs a CHANGELOG.md with no version section; a
# missing one is not that, and no "ok" line may say otherwise beside the
# failure (Code Reviewer, PR #496, mutant M2c).
adopter_447 rel-447-nochangelog
expect 1 "adopter: no CHANGELOG.md is reported and the check runs to its result" -- \
  bash ./ia-engineering/Adapters/scripts/release.sh check
expect_output "FAIL  CHANGELOG.md is missing"
expect_output_absent "unbound variable"
expect_output "condition(s) not met"
expect_output_absent "no version released yet"

# The same in the framework's own layout: before the fix the derivation left
# n_unreleased unset and `set -u` stopped the run mid-report.
frag_release_repo frag-447-nochangelog
rm CHANGELOG.md
git add -A && git commit -q -m "fixture: no CHANGELOG.md"
expect 1 "no CHANGELOG.md: the check runs to its result instead of stopping on an unset variable" -- \
  bash Adapters/scripts/release.sh check
expect_output_absent "unbound variable"
expect_output "condition(s) not met"
expect_output "FAIL  cannot determine which milestone is being released: Registry/work-units.yml or CHANGELOG.md is missing"
expect_output_absent "no version released yet"
# The framework's own layout names no separate framework directory.
expect_output_absent "Framework:  "

# A framework copied into the project rather than added as a submodule
# (Workflows/ONBOARDING.md Step 1 item 1): the project is still the one
# released.
new_repo rel-447-copied
git switch -q -c develop
git -C "$FW_447" archive --prefix=ia-engineering/ HEAD | tar -xf -
rel_447_first_changelog
REL_447_COPY="$(cd "$(git rev-parse --show-toplevel)" && pwd)"
expect 1 "adopter with a copied framework: the project is released" -- \
  bash ./ia-engineering/Adapters/scripts/release.sh check
expect_line "Repository: $REL_447_COPY"
expect_line "   ok    on develop"
expect_output_absent "v9.9.9"

# --- The Pull Request early warning, on a real history.
new_repo frag-advisory
FRAG_BASE="$(git rev-parse HEAD)"
mkdir -p changelog.d
printf '### Added\n\n- x\n' > changelog.d/WU-T-1.md
commit_with "feat: one" "Work Unit: WU-T-1"
commit_with "feat: two" "Work Unit: WU-T-2"
commit_with "docs: quotes a trailer as an example" "    Work Unit: WU-T-4"
expect 0 "early warning: runs on a real range" -- \
  bash "$FRAG_HARNESS" changelog_fragment_advisory changelog.d "$FRAG_BASE" HEAD
expect_output "WU-T-2"
expect_output_absent "WU-T-1"
expect_output_absent "WU-T-4"
echo "# Changelog" > CHANGELOG.md
commit_with "docs: the old way" "Work Unit: WU-T-2"
expect 0 "early warning: a range that edits CHANGELOG.md warns about nothing" -- \
  bash "$FRAG_HARNESS" changelog_fragment_advisory changelog.d "$FRAG_BASE" HEAD
expect_output_absent "WU-T-2"
expect 2 "early warning: an unknown base is 'not evaluated', not silence" -- \
  bash "$FRAG_HARNESS" changelog_fragment_advisory changelog.d no-such-ref HEAD

cd "$HERE" || exit 1

# ------- usage-collect.sh --context-series: numbers only (WU-IAENG-374) -----
#
# The Main Agent's occupancy per call, its compactions and drops, and how many
# subagents were active at each, for measuring a compaction threshold. The
# fixture is synthetic. Every free-text field holds OBS374-SENTINEL, and so do
# the session's file name, a model name, a timestamp and a token count: none
# may reach the output, and every field after the record tag must be a number,
# except the session, which must be 16 hex characters. Expected values are
# written out from the fixture, not computed by the script under test.
#
#   epoch 1790848800 = 2026-10-01T10:00:00Z (date -u -d ... +%s)

section "usage-collect.sh --context-series — numbers only (WU-IAENG-374)"

UT374="$WORK/ctx-374"
rm -rf "$UT374"
mkdir -p "$UT374/OBS374-SENTINEL-SESSION/subagents" "$UT374/orphan-374/subagents"
# Session 1. msg_1 is written on two lines and counts once. msg_5's input is
# not a number (0) and its occupancy falls without a boundary: a rewind. The
# sidechain line and the line with a malformed timestamp are not the Main
# Agent's calls.
cat > "$UT374/OBS374-SENTINEL-SESSION.jsonl" <<'JSONL'
{"type":"user","timestamp":"2026-10-01T09:59:00Z","message":{"role":"user","content":"OBS374-SENTINEL-PROMPT"}}
{"type":"assistant","timestamp":"2026-10-01T10:00:00.120Z","message":{"id":"msg_1","model":"claude-test-1","content":[{"type":"text","text":"OBS374-SENTINEL-REPLY"}],"usage":{"input_tokens":10,"output_tokens":50,"cache_creation_input_tokens":1000,"cache_read_input_tokens":100000}}}
{"type":"assistant","timestamp":"2026-10-01T10:00:01.000Z","message":{"id":"msg_1","model":"claude-test-1","content":[{"type":"tool_use","id":"toolu_1","name":"Agent","input":{"subagent_type":"observability-engineer","prompt":"OBS374-SENTINEL-DISPATCH"}}],"usage":{"input_tokens":10,"output_tokens":50,"cache_creation_input_tokens":1000,"cache_read_input_tokens":100000}}}
{"type":"assistant","timestamp":"2026-10-01T10:10:00Z","message":{"id":"msg_2","model":"OBS374-SENTINEL-MODEL","content":[{"type":"text","text":"OBS374-SENTINEL-TWO"}],"usage":{"input_tokens":5,"output_tokens":10,"cache_creation_input_tokens":2000,"cache_read_input_tokens":300000}}}
{"type":"system","subtype":"compact_boundary","content":"OBS374-SENTINEL-SUMMARY","timestamp":"2026-10-01T10:20:00.000Z","compactMetadata":{"trigger":"auto","preTokens":310000,"postTokens":20000,"durationMs":60000,"preCompactDiscoveredTools":["OBS374-SENTINEL-TOOL"]}}
{"type":"assistant","timestamp":"2026-10-01T10:21:00Z","message":{"id":"msg_3","model":"claude-test-1","content":[],"usage":{"input_tokens":3,"output_tokens":5,"cache_creation_input_tokens":25000,"cache_read_input_tokens":0}}}
{"type":"assistant","isSidechain":true,"timestamp":"2026-10-01T10:30:00Z","message":{"id":"msg_side","model":"claude-test-1","content":[],"usage":{"input_tokens":999999,"output_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}
{"type":"assistant","timestamp":"OBS374-SENTINEL-TIME","message":{"id":"msg_badtime","model":"claude-test-1","content":[],"usage":{"input_tokens":888888,"output_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}
{"type":"assistant","timestamp":"2026-13-45T25:61:61Z","message":{"id":"msg_baddate","model":"claude-test-1","content":[],"usage":{"input_tokens":777777,"output_tokens":1,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}
{"type":"assistant","timestamp":"2026-10-01T11:00:00Z","message":{"id":"msg_4","model":"claude-test-1","content":[],"usage":{"input_tokens":1,"output_tokens":1,"cache_creation_input_tokens":1000,"cache_read_input_tokens":200000}}}
{"type":"assistant","timestamp":"2026-10-01T11:05:00Z","message":{"id":"msg_5","model":"claude-test-1","content":[],"usage":{"input_tokens":"OBS374-SENTINEL-COUNT","output_tokens":1,"cache_creation_input_tokens":30000,"cache_read_input_tokens":0}}}
{"type":"system","subtype":"compact_boundary","content":"OBS374-SENTINEL-MANUAL","timestamp":"2026-10-01T11:30:00Z","compactMetadata":{"trigger":"manual","preTokens":40000,"postTokens":9000,"durationMs":5000}}
JSONL
# Its subagent: active 10:15-10:19:30, silent 80 minutes, then 11:40. With
# the default 900-second gap that is two segments; with 7200, one.
cat > "$UT374/OBS374-SENTINEL-SESSION/subagents/agent-a.jsonl" <<'JSONL'
{"type":"user","isSidechain":true,"message":{"content":"OBS374-SENTINEL-BRIEF"},"timestamp":"2026-10-01T10:15:00.000Z"}
{"type":"assistant","isSidechain":true,"message":{"content":[{"type":"text","text":"OBS374-SENTINEL-WORK"}]},"timestamp":"2026-10-01T10:18:00.000Z"}
{"type":"assistant","isSidechain":true,"message":{"content":[]},"timestamp":"2026-10-01T10:19:30.000Z"}
{"type":"assistant","isSidechain":true,"message":{"content":[]},"timestamp":"2026-10-01T11:40:00.000Z"}
JSONL
printf '%s\n' '{"agentType":"observability-engineer","description":"OBS374-SENTINEL-META"}' > "$UT374/OBS374-SENTINEL-SESSION/subagents/agent-a.meta.json"
# A subagent file with no main session: listed, attributed to nothing.
printf '%s\n' '{"type":"assistant","timestamp":"2026-10-01T10:19:00Z","message":{"content":[]}}' > "$UT374/orphan-374/subagents/agent-o.jsonl"
# Session 2: a resumed copy of msg_1 (a duplicate, not counted again) and
# one call of its own.
cat > "$UT374/ctx-374-second.jsonl" <<'JSONL'
{"type":"assistant","timestamp":"2026-10-02T09:00:00Z","message":{"id":"msg_1","model":"claude-test-1","content":[],"usage":{"input_tokens":10,"output_tokens":50,"cache_creation_input_tokens":1000,"cache_read_input_tokens":100000}}}
{"type":"assistant","timestamp":"2026-10-02T09:01:00Z","message":{"id":"msg_6","model":"claude-test-1","content":[],"usage":{"input_tokens":7,"output_tokens":7,"cache_creation_input_tokens":7,"cache_read_input_tokens":7}}}
JSONL

H374="$(printf '%s' OBS374-SENTINEL-SESSION | sha256sum | cut -c1-16)"
CS374="$WORK/ctx-374.out"
expect 0 "context-series: reads a transcript directory" -- bash "$COLLECT" --transcripts-dir "$UT374" --context-series
printf '%s\n' "$LAST_OUTPUT" > "$CS374"
expect_output "ctx-source${T}2${T}2${T}6${T}2${T}900${T}1"
expect_output "ctx-session${T}${H374}${T}5${T}1790848800${T}1790852700${T}302005${T}1000000${T}2${T}2${T}2"
# The resumed copy of msg_1 stays with session 1, where it is earliest:
# session 2 holds msg_6 alone (7 + 7 + 7), whatever the listing order.
H374B="$(printf '%s' ctx-374-second | sha256sum | cut -c1-16)"
expect_output "ctx-session${T}${H374B}${T}1${T}1790931660${T}1790931660${T}21${T}200000${T}0${T}0${T}0"
# occupancy = input + cache_creation + cache_read, a two-line message once.
expect_output "ctx-call${T}${H374}${T}1${T}1790848800${T}101010${T}10${T}1000${T}100000${T}50${T}0"
expect_output "ctx-call${T}${H374}${T}5${T}1790852700${T}30000${T}0${T}30000${T}0${T}1${T}0"
# msg_3 follows msg_2 by 11 minutes, across the subagent's first burst.
expect_output "ctx-call${T}${H374}${T}3${T}1790850060${T}25003${T}3${T}25000${T}0${T}5${T}1"
expect_no_output "999999" "context-series: a sidechain line in the main transcript is not a Main Agent call"
expect_no_output "888888" "context-series: a line whose timestamp is not a timestamp is not counted"
# SEC-IAENG-374-01: a timestamp of the right shape that is no date (month 13,
# hour 25) is skipped like a malformed one; it must not abort the run, which
# the exit 0 above and the complete records here prove.
expect_no_output "777777" "context-series: an impossible date of the right shape is skipped, not fatal"
# The auto compaction: an Employee was active during its 60 seconds.
expect_output "ctx-compact${T}${H374}${T}1790850000${T}1${T}310000${T}20000${T}60000${T}1${T}302005${T}25003"
# The manual one, 20 minutes into the subagent's silence: none in flight.
expect_output "ctx-compact${T}${H374}${T}1790854200${T}2${T}40000${T}9000${T}5000${T}0${T}30000${T}0"
expect_output "ctx-drop${T}${H374}${T}1790850060${T}302005${T}25003${T}1${T}1"
expect_output "ctx-drop${T}${H374}${T}1790852700${T}201001${T}30000${T}0${T}0"
expect_no_output "OBS374-SENTINEL" "context-series privacy: no prompt, reply, model, summary, file name or meta text"
expect_no_output "$UT374" "context-series privacy: no path"
expect_no_output "ctx-374-second" "context-series privacy: no session file name"
# A feeder script, not an inline awk program: shellcheck reads a quoted
# argument to `expect` as shell text (SC2016).
cat > "$WORK/fields-374.sh" <<'FEED'
awk -F '\t' '
  $1 !~ /^ctx-(source|session|call|compact|drop)$/ { print "unknown record: " NR; exit 1 }
  { for (i = 2; i <= NF; i++) if ($i !~ /^[0-9]+$/ && !(i == 2 && $1 != "ctx-source" && $i ~ /^[0-9a-f]+$/ && length($i) == 16)) { print "record " NR " field " i " is not a number"; exit 1 } }
  END { if (NR < 10) { print "only " NR " records"; exit 1 } }' "$1"
FEED
expect 0 "context-series: every field after the tag is a number, the session 16 hex characters" -- bash "$WORK/fields-374.sh" "$CS374"

# --gap 7200 joins the subagent's two bursts: the manual compaction and the
# rewind now fall inside its activity.
expect 0 "context-series --gap 7200: runs" -- bash "$COLLECT" --transcripts-dir "$UT374" --context-series --gap 7200
expect_output "ctx-compact${T}${H374}${T}1790854200${T}2${T}40000${T}9000${T}5000${T}1${T}30000${T}0"
expect_output "ctx-drop${T}${H374}${T}1790852700${T}201001${T}30000${T}1${T}0"

expect 2 "context-series: --gap takes seconds, not text" -- bash "$COLLECT" --transcripts-dir "$UT374" --context-series --gap 9x
expect_output "--gap takes a number of seconds from 60 to 86400"
expect 2 "context-series: --gap under a minute is refused" -- bash "$COLLECT" --transcripts-dir "$UT374" --context-series --gap 59
expect 2 "context-series: no cache, so --cache-dir is refused" -- bash "$COLLECT" --transcripts-dir "$UT374" --context-series --cache-dir "$WORK/ctx-374-cache"
expect_output "--context-series reads every transcript in full"

# context-simulate.sh replays those records under a threshold. Session A
# grows by 100k a call to 600k; at T=30 of a 1M window, with P = 50k, it
# compacts at calls 3 and 6. Worked by hand, in input-price units (R 0.05,
# O 5, a write 1.25):
#   tokens  100k + 200k + 50k + 150k + 250k + 50k            = 800000
#   calls   1.25*100k + .05*200k + 1.25*50k + .05*150k + .05*250k + 1.25*50k = 280000
#   summary 2 x 5*50k + .05*300k + .05*350k                  = 532500
#   default 1.25*100k + .05*(200k+300k+400k+500k+600k)       = 225000
#   saving  1 - (280000 + 532500) / 225000                   = -261.1 %
SIM="$SCRIPTS/../ai-runtimes/claude-code/context-simulate.sh"
SA374="$WORK/sim-374-a.tsv"
{
  printf 'ctx-call\taaaaaaaaaaaaaaaa\t1\t1790848800\t100000\t0\t100000\t0\t0\t0\n'
  for k_374 in 2 3 4 5; do
    printf 'ctx-call\taaaaaaaaaaaaaaaa\t%d\t%d\t%d\t0\t0\t%d\t0\t0\n' "$k_374" "$((1790848800 + 60 * k_374))" "$((100000 * k_374))" "$((100000 * k_374))"
  done
  printf 'ctx-call\taaaaaaaaaaaaaaaa\t6\t1790849160\t600000\t0\t0\t600000\t0\t1\n'
} > "$SA374"
expect 0 "context-simulate: replays a series" -- bash "$SIM" --post 50000 --thresholds 30,70 --reps 50 "$SA374"
expect_output "sim-input${T}1${T}1${T}6${T}1${T}1.0${T}0${T}50000${T}50000${T}0"
expect_output "sim${T}default${T}0${T}2100000${T}225000${T}0${T}0.00${T}0.00${T}"
# Two compactions, the second with an Employee in flight (call 6).
expect_output "sim${T}30${T}2${T}800000${T}280000${T}532500${T}2.00${T}1.00${T}-261.1${T}-261.1${T}-261.1${T}-261.1"
expect_output "sim${T}70${T}0${T}2100000${T}225000${T}0${T}0.00${T}0.00${T}0.0${T}"
# The same session read from two directories is one session, not twelve calls.
expect 0 "context-simulate: a session in two inputs" -- bash "$SIM" --post 50000 --thresholds 30 --reps 50 "$SA374" "$SA374"
expect_output "sim-input${T}1${T}1${T}6${T}1${T}1.0${T}0${T}50000${T}50000${T}0"
expect_output "sim${T}30${T}2${T}800000${T}280000${T}532500${T}"
# Session B was compacted for real (460k -> 40k). In the simulated world
# that compaction does not happen: the call after it adds nothing, so B
# runs 400k, 450k, 450k, 470k and never reaches T=50.
SB374="$WORK/sim-374-b.tsv"
printf '%s\n' \
  "ctx-call${T}bbbbbbbbbbbbbbbb${T}1${T}1790848800${T}400000${T}0${T}0${T}400000${T}0${T}0" \
  "ctx-call${T}bbbbbbbbbbbbbbbb${T}2${T}1790848860${T}450000${T}0${T}0${T}450000${T}0${T}0" \
  "ctx-call${T}bbbbbbbbbbbbbbbb${T}3${T}1790849000${T}40000${T}0${T}40000${T}0${T}0${T}0" \
  "ctx-call${T}bbbbbbbbbbbbbbbb${T}4${T}1790849060${T}60000${T}0${T}0${T}60000${T}0${T}0" \
  "ctx-compact${T}bbbbbbbbbbbbbbbb${T}1790848950${T}1${T}460000${T}20000${T}60000${T}0${T}450000${T}40000" \
  "ctx-drop${T}bbbbbbbbbbbbbbbb${T}1790849000${T}450000${T}40000${T}0${T}1" > "$SB374"
expect 0 "context-simulate: a series with a real compaction" -- bash "$SIM" --post 50000 --thresholds 50 --reps 50 "$SB374"
expect_output "sim${T}default${T}1${T}950000${T}"
expect_output "sim${T}50${T}0${T}1770000${T}"
: > "$WORK/sim-374-empty.tsv"
expect 1 "context-simulate: no ctx-call record is an error" -- bash "$SIM" "$WORK/sim-374-empty.tsv"
expect_output "no ctx-call record in the input"
expect 2 "context-simulate: a threshold of 100 is refused" -- bash "$SIM" --thresholds 30,100 "$SA374"
expect_output "--thresholds takes percentages 1 to 99"

# Session C writes 100k of new content on every call (occupancy 100k to
# 400k). At T=30 it compacts at call 3; call 4 then holds 150k. Scaled, call
# 4 pays its real blended rate, (1.25*100k + .05*300k) / 400k = .35, on
# 150k = 52500; fixed, it pays its 100k write in full and reads the rest:
# 1.25*100k + .05*50k = 127500. Calls 1 to 3 cost 125000 + 130000 + 62500
# either way, so the totals are 370000 and 445000; the summary is
# .05*300k + 5*50k = 265000.
SC374="$WORK/sim-374-c.tsv"
for k_374 in 1 2 3 4; do
  printf 'ctx-call\tcccccccccccccccc\t%d\t%d\t%d\t0\t100000\t%d\t0\t0\n' "$k_374" "$((1790848800 + 60 * k_374))" "$((100000 * k_374))" "$((100000 * (k_374 - 1)))"
done > "$SC374"
expect 0 "context-simulate: cache writes scaled with occupancy" -- bash "$SIM" --post 50000 --thresholds 30 --reps 50 "$SC374"
expect_output "sim${T}30${T}1${T}500000${T}370000${T}265000${T}"
expect 0 "context-simulate --write-model fixed: the new content of a turn is written in full at any T" -- \
  bash "$SIM" --post 50000 --thresholds 30 --reps 50 --write-model fixed "$SC374"
expect_output "sim${T}30${T}1${T}500000${T}445000${T}265000${T}"
# --write 2 (a 1-hour cache write): session A as it ran costs
# 2*100k + .05*(200k+300k+400k+500k+600k) = 300000.
expect 0 "context-simulate --write 2: a 1-hour cache write" -- bash "$SIM" --post 50000 --thresholds 70 --reps 50 --write 2 "$SA374"
expect_output "sim${T}default${T}0${T}2100000${T}300000${T}"
expect 2 "context-simulate: --write-model takes scaled or fixed" -- bash "$SIM" --write-model both "$SA374"
# CR-374-01: P and S by default, with no --post. P is the median occupancy
# of the first call after the real compactions (auto and manual), S their
# median postTokens; a compaction with nothing after it (0) is left out.
#   odd:  occ-after 30000 50000 10000 (and 0)  -> P 30000; post 7000 9000 8000 (and 0) -> S 8000
#   even: occ-after 10000 20000 40000 80000    -> P (20000 + 40000) / 2 = 30000
#         post 1000 3000 5000 9000             -> S (3000 + 5000) / 2 = 4000
SO374="$WORK/sim-374-odd.tsv"
printf '%s\n' \
  "ctx-call${T}eeeeeeeeeeeeeeee${T}1${T}1790848800${T}1000${T}0${T}1000${T}0${T}0${T}0" \
  "ctx-compact${T}eeeeeeeeeeeeeeee${T}1790848801${T}1${T}900000${T}7000${T}1000${T}0${T}900000${T}30000" \
  "ctx-compact${T}eeeeeeeeeeeeeeee${T}1790848802${T}2${T}900000${T}9000${T}1000${T}0${T}900000${T}50000" \
  "ctx-compact${T}eeeeeeeeeeeeeeee${T}1790848803${T}1${T}900000${T}8000${T}1000${T}0${T}900000${T}10000" \
  "ctx-compact${T}eeeeeeeeeeeeeeee${T}1790848804${T}1${T}900000${T}0${T}1000${T}0${T}900000${T}0" > "$SO374"
expect 0 "context-simulate: P and S by default, an odd count" -- bash "$SIM" --thresholds 30 --reps 40 "$SO374"
expect_output "sim-input${T}1${T}0${T}1${T}1${T}1.0${T}4${T}30000${T}8000${T}0"
SE374="$WORK/sim-374-even.tsv"
{
  printf 'ctx-call\teeeeeeeeeeeeeeee\t1\t1790848800\t1000\t0\t1000\t0\t0\t0\n'
  for v_374 in 1:10000:1000 2:20000:3000 3:40000:5000 4:80000:9000; do
    IFS=: read -r j_374 a_374 p_374 <<< "$v_374"
    printf 'ctx-compact\teeeeeeeeeeeeeeee\t%d\t1\t900000\t%d\t1000\t0\t900000\t%d\n' "$((1790848800 + j_374))" "$p_374" "$a_374"
  done
} > "$SE374"
expect 0 "context-simulate: P and S by default, an even count" -- bash "$SIM" --thresholds 30 --reps 40 "$SE374"
expect_output "sim-input${T}1${T}0${T}1${T}1${T}1.0${T}4${T}30000${T}4000${T}0"
# CR-374-04: a FILE that cannot be read is an error (1), not a usage error;
# fewer than 40 resamples would print an interval that rests on none.
expect 1 "context-simulate: a missing FILE is an error, not a usage error" -- bash "$SIM" "$WORK/sim-374-absent.tsv"
expect_output "cannot read"
expect 2 "context-simulate: --reps under 40 is refused" -- bash "$SIM" --reps 1 "$SA374"
expect_output "--reps takes 40 to 20000 resamples"
# SEC-IAENG-374-01: a series that cost nothing (every count 0) has no saving
# to divide by; it reports 0, it does not abort.
printf 'ctx-call\tdddddddddddddddd\t1\t1790848800\t0\t0\t0\t0\t0\t0\n' > "$WORK/sim-374-zero.tsv"
expect 0 "context-simulate: a series with zero cost is not a division by zero" -- bash "$SIM" --thresholds 30 --reps 50 "$WORK/sim-374-zero.tsv"
expect_output "sim${T}30${T}0${T}0${T}0${T}0${T}0.00${T}0.00${T}0.0${T}0.0${T}0.0${T}0.0"

# ------------- trailer and registry checks: line-end carriage return only ---
#
# Standards/CODE_QUALITY_STANDARD.md, The Check Convention, Shell Scripts
# rule 3: a carriage return is removed only where it ends a line, never every
# one. The four checks below removed every one (`tr -d '\r'`,
# `gsub(/\r/, "")`), so a value with a carriage return INSIDE it was compared
# as if it had none: `Employee: Platform Engi<CR>neer` passed as
# `Platform Engineer`, a roster or registry line YAML does not read as that
# name or id matched it, and a risk-map field read as one the map does not
# contain (issue #325, from SEC-IAENG-353-01). Each site has a case that a
# mid-value carriage return is REFUSED, and one that a CRLF-terminated line
# still PASSES, the reason the stripping exists at all.
#
# The expected outcomes come from git, not from the scripts: the first two
# cases pin what `git interpret-trailers --parse` reads — a carriage return
# inside a trailer value is kept, one ending the line is not.

section "trailer and registry checks — a carriage return is removed only at a line end (WU-IAENG-389, #325)"

CR389=$'\r'
HOOK389="$SCRIPTS/../git-hooks/commit-msg"
EMP389="$SCRIPTS/check-employee-trailers.sh"
WU389="$SCRIPTS/check-work-units.sh"
MAP389="$SCRIPTS/check-risk-map.sh"

# commit_verbatim389 <message-file> — commits the message bytes as written.
# The default cleanup (stripspace) trims trailing whitespace, a line-end
# carriage return included, so without --cleanup=verbatim a CRLF-terminated
# trailer would never reach the check under test.
commit_verbatim389() {
  echo "$RANDOM.$RANDOM" > "f$(date +%s%N).txt"
  git add -A
  git commit -q --cleanup=verbatim -F "$1"
}

new_repo cr389-oracle
printf 'feat: x\n\nEmployee: Platform Engi\rneer\n' > mid.txt
printf 'feat: x\n\nEmployee: Platform Engineer\r\n' > crlf.txt
expect 0 "oracle: git keeps a carriage return inside a trailer value" -- \
  test "$(git interpret-trailers --parse mid.txt)" = "Employee: Platform Engi${CR389}neer"
expect 0 "oracle: git does not keep a carriage return that ends the trailer line" -- \
  test "$(git interpret-trailers --parse crlf.txt)" = "Employee: Platform Engineer"

# --- git-hooks/commit-msg: the value, the roster, the project roster
# The messages claim WU-TEST-001, which the hook resolves against the staged
# registry (WU-IAENG-415), so it is registered and committed.
new_repo cr389-hook
write_employee_roster "Platform Engineer" "Release Manager"
write_wu_registry WU-TEST-001
git add -A && git commit -q -m "registry"
printf 'fix(cr): x\n\nWork Unit: WU-TEST-001\n\nEmployee: Platform Engi\rneer\n' > msg-mid.txt
printf 'fix(cr): x\n\nWork Unit: WU-TEST-001\n\nEmployee: Platform Engineer\r\n' > msg-crlf.txt
printf 'fix(cr): x\n\nWork Unit: WU-TEST-001\n\nEmployee: Platform Engineer\n' > msg-plain.txt
printf 'fix(cr): x\n\nWork Unit: WU-TEST-001\n\nEmployee: Domain Engineer\n' > msg-domain.txt
expect 1 "commit-msg: a carriage return inside the Employee value is refused" -- bash "$HOOK389" msg-mid.txt
expect_output "is not a recognized Employee"
expect 0 "commit-msg: a CRLF-terminated Employee trailer is accepted" -- bash "$HOOK389" msg-crlf.txt
printf 'employees:\n  - name: Platform Engi\rneer\n    category: DevOps\n  - name: Release Manager\n    category: Management\n' > Registry/employees.yml
expect 1 "commit-msg: a roster name with a carriage return inside it does not match the name without one" -- bash "$HOOK389" msg-plain.txt
expect_output "is not a recognized Employee"
write_employee_roster "Platform Engineer" "Release Manager"
sed -i "s/\$/${CR389}/" Registry/employees.yml
expect 0 "commit-msg: a CRLF roster still resolves its names" -- bash "$HOOK389" msg-plain.txt
mkdir -p .ia-engineering/Registry
printf 'employees:\n  - name: Domain Engi\rneer\n    category: Domain\n' > .ia-engineering/Registry/employees.yml
expect 1 "commit-msg: a project roster name with a carriage return inside it does not match" -- bash "$HOOK389" msg-domain.txt
expect_output "is not a recognized Employee"
printf 'employees:\r\n  - name: Domain Engineer\r\n    category: Domain\r\n' > .ia-engineering/Registry/employees.yml
expect 0 "commit-msg: a CRLF project roster still resolves its names" -- bash "$HOOK389" msg-domain.txt

# --- check-employee-trailers.sh: the value, the roster, the project roster
cr389_emp_repo() {
  new_repo "$1"
  write_employee_roster "Platform Engineer" "Release Manager"
  git add -A && git commit -q -m "roster"
}
cr389_emp_repo cr389-emp-mid
BASE="$(git rev-parse HEAD)"
printf 'feat: x\n\nEmployee: Platform Engi\rneer\n' > "$WORK/cr389-emp-mid.txt"
commit_verbatim389 "$WORK/cr389-emp-mid.txt"
expect 1 "check-employee-trailers: a carriage return inside the Employee value is refused" -- bash "$EMP389" "$BASE" HEAD
expect_output "which is not in"

cr389_emp_repo cr389-emp-crlf
BASE="$(git rev-parse HEAD)"
printf 'feat: x\n\nEmployee: Platform Engineer\r\n' > "$WORK/cr389-emp-crlf.txt"
commit_verbatim389 "$WORK/cr389-emp-crlf.txt"
expect 0 "check-employee-trailers: a CRLF-terminated Employee trailer resolves" -- bash "$EMP389" "$BASE" HEAD
expect_output "-> Platform Engineer"

cr389_emp_repo cr389-emp-roster-mid
printf 'employees:\n  - name: Platform Engi\rneer\n    category: DevOps\n  - name: Release Manager\n    category: Management\n' > Registry/employees.yml
git add -A && git commit -q -m "roster"
BASE="$(git rev-parse HEAD)"
commit_with "feat: x" "Employee: Platform Engineer"
expect 1 "check-employee-trailers: a roster name with a carriage return inside it does not match" -- bash "$EMP389" "$BASE" HEAD
expect_output "which is not in"

cr389_emp_repo cr389-emp-roster-crlf
sed -i "s/\$/${CR389}/" Registry/employees.yml
git add -A && git commit -q -m "roster"
BASE="$(git rev-parse HEAD)"
commit_with "feat: x" "Employee: Platform Engineer"
expect 0 "check-employee-trailers: a CRLF roster still resolves its names" -- bash "$EMP389" "$BASE" HEAD
expect_output "-> Platform Engineer"

cr389_emp_repo cr389-emp-project-mid
mkdir -p .ia-engineering/Registry
printf 'employees:\n  - name: Domain Engi\rneer\n    category: Domain\n' > .ia-engineering/Registry/employees.yml
git add -A && git commit -q -m "project roster"
BASE="$(git rev-parse HEAD)"
commit_with "feat: x" "Employee: Domain Engineer"
expect 1 "check-employee-trailers: a project roster name with a carriage return inside it does not match" -- bash "$EMP389" "$BASE" HEAD
expect_output "which is not in"

cr389_emp_repo cr389-emp-project-crlf
mkdir -p .ia-engineering/Registry
printf 'employees:\r\n  - name: Domain Engineer\r\n    category: Domain\r\n' > .ia-engineering/Registry/employees.yml
git add -A && git commit -q -m "project roster"
BASE="$(git rev-parse HEAD)"
commit_with "feat: x" "Employee: Domain Engineer"
expect 0 "check-employee-trailers: a CRLF project roster still resolves its names" -- bash "$EMP389" "$BASE" HEAD
expect_output "-> Domain Engineer"

# --- check-work-units.sh: the value, the registry
# cr389_wu_repo <name> [mid|crlf] — a registry of WU-TEST-001 and WU-TEST-002,
# with a carriage return inside the second id (mid) or ending every line (crlf).
cr389_wu_repo() {
  new_repo "$1"
  write_wu_registry WU-TEST-001 WU-TEST-002
  case "${2:-}" in
    mid)  sed -i "s/^  - id: WU-TEST-002\$/  - id: WU-TEST-0${CR389}02/" Registry/work-units.yml ;;
    crlf) sed -i "s/\$/${CR389}/" Registry/work-units.yml ;;
  esac
  git add -A && git commit -q -m "registry

Work Unit: WU-TEST-001"
}
cr389_wu_repo cr389-wu-mid
BASE="$(git rev-parse HEAD)"
printf 'feat: x\n\nWork Unit: WU-TEST-0\r02\n' > "$WORK/cr389-wu-mid.txt"
commit_verbatim389 "$WORK/cr389-wu-mid.txt"
expect 1 "check-work-units: a carriage return inside the Work Unit value is refused" -- bash "$WU389" "$BASE" HEAD
expect_output "is empty or not a Work Unit id"

cr389_wu_repo cr389-wu-crlf
BASE="$(git rev-parse HEAD)"
printf 'feat: x\n\nWork Unit: WU-TEST-002\r\n' > "$WORK/cr389-wu-crlf.txt"
commit_verbatim389 "$WORK/cr389-wu-crlf.txt"
expect 0 "check-work-units: a CRLF-terminated Work Unit trailer resolves" -- bash "$WU389" "$BASE" HEAD
expect_output "-> WU-TEST-002 (resolved)"

cr389_wu_repo cr389-wu-registry-mid mid
BASE="$(git rev-parse HEAD)"
commit_with "feat: x" "Work Unit: WU-TEST-002"
expect 1 "check-work-units: a registry id with a carriage return inside it does not register the id without one" -- bash "$WU389" "$BASE" HEAD
expect_output "claims 'WU-TEST-002', which is not in"

cr389_wu_repo cr389-wu-registry-crlf crlf
BASE="$(git rev-parse HEAD)"
commit_with "feat: x" "Work Unit: WU-TEST-002"
expect 0 "check-work-units: a CRLF registry still registers its ids" -- bash "$WU389" "$BASE" HEAD
expect_output "-> WU-TEST-002 (resolved)"

# --- check-risk-map.sh: pattern, level, category, declared-absent category
risk_project cr389-map-pattern; sound_risk_map
sed -i "s|- pattern: \"src/auth/\\*\"|- pattern: \"src/au${CR389}th/*\"|" .ia-engineering/risk-map.yml && git add -A
expect 1 "check-risk-map: a pattern with a carriage return inside it is not the pattern without one" -- bash "$MAP389" .
expect_output "matches no tracked file"

risk_project cr389-map-level; sound_risk_map
sed -i "s/level: sensitive/level: sensi${CR389}tive/" .ia-engineering/risk-map.yml && git add -A
expect 1 "check-risk-map: a level with a carriage return inside it is not a level" -- bash "$MAP389" .
expect_output "which is not one of"

risk_project cr389-map-category; sound_risk_map
sed -i "s/    category: authentication/    category: authenti${CR389}cation/" .ia-engineering/risk-map.yml && git add -A
expect 1 "check-risk-map: a category with a carriage return inside it is not in the closed list" -- bash "$MAP389" .
expect_output "closed list"

risk_project cr389-map-absent; sound_risk_map
sed -i "s/- category: core_architecture/- category: core_archi${CR389}tecture/" .ia-engineering/risk-map.yml && git add -A
expect 1 "check-risk-map: a declared-absent category with a carriage return inside it declares nothing" -- bash "$MAP389" .
expect_output "category 'core_architecture' is neither mapped"

risk_project cr389-map-crlf; sound_risk_map
sed -i "s/\$/${CR389}/" .ia-engineering/risk-map.yml && git add -A
expect 0 "check-risk-map: a CRLF map is still sound" -- bash "$MAP389" .
expect_output "Risk Map is sound"

# ---------- refusal messages: a carriage return in a value is shown as \r ---
#
# The cases above refuse a value with a carriage return inside it. The
# refusal printed that value raw, so in a terminal or a CI log the carriage
# return sent the cursor back to the start of the line, the rest of the
# message overwrote the beginning, and the byte that caused the refusal was
# not visible (issue #337, from the Code Reviewer on #336). Each refusal now
# prints it as the two characters \r, and only the message changes: the
# refusals above still compare the raw bytes.
#
# The expected lines are each check's refusal text, which this change leaves
# as it was, with the value spelt as issue #337 specifies: the carriage return
# as \r. expect_line matches the whole line, so a raw carriage return anywhere
# in it fails the case, and expect_no_output checks that none is printed on
# any other line. The check scripts print `::error::` instead of their own
# prefix when GITHUB_ACTIONS is set, as it is in CI, so each case sets it
# explicitly: empty for the local form, true for the annotation form.

section "refusal messages show a carriage return inside a value as \\r (WU-IAENG-395, #337)"

VCR395='\r'

# --- git-hooks/commit-msg: the Employee value, the subject, and the Work
# Unit value its check-work-units.sh --message call refuses
new_repo cr395-hook
write_employee_roster "Platform Engineer" "Release Manager"
write_wu_registry WU-TEST-001
git add -A && git commit -q -m "registry"
printf 'fix(cr): x\n\nWork Unit: WU-TEST-001\n\nEmployee: Platform Engi\rneer\n' > msg-emp.txt
expect 1 "commit-msg: a refused Employee value with a carriage return inside it" -- env GITHUB_ACTIONS= bash "$HOOK389" msg-emp.txt
expect_line "commit-msg: rejected — 'Employee: Platform Engi${VCR395}neer' is not a recognized Employee."
expect_no_output "$CR389" "no raw carriage return is printed"
printf 'fix\r(cr): x\n\nWork Unit: WU-TEST-001\n\nEmployee: Platform Engineer\n' > msg-subject.txt
expect 1 "commit-msg: a refused subject with a carriage return inside it" -- env GITHUB_ACTIONS= bash "$HOOK389" msg-subject.txt
expect_line "  Got: fix${VCR395}(cr): x"
expect_no_output "$CR389" "no raw carriage return is printed"
printf 'fix(cr): x\n\nWork Unit: WU-TEST-0\r01\n\nEmployee: Platform Engineer\n' > msg-wu.txt
expect 1 "commit-msg: a refused Work Unit value with a carriage return inside it" -- env GITHUB_ACTIONS= bash "$HOOK389" msg-wu.txt
expect_line "check-work-units: ERROR: This commit message has a 'Work Unit:' line whose value 'WU-TEST-0${VCR395}01' is empty or not a Work Unit id. The form is WU-<project>-<number> (Templates/WORK_UNIT.md), for example WU-SHOP-042."
expect_no_output "$CR389" "no raw carriage return is printed"

# --- check-employee-trailers.sh, local and annotation forms
cr389_emp_repo cr395-emp
BASE="$(git rev-parse HEAD)"
printf 'feat: x\n\nEmployee: Platform Engi\rneer\n' > "$WORK/cr395-emp.txt"
commit_verbatim389 "$WORK/cr395-emp.txt"
SHA395="$(git rev-parse HEAD)"
MSG395="has 'Employee: Platform Engi${VCR395}neer', which is not in Registry/employees.yml. A functional or tool label ('executor', 'coder', 'reviewer-bot') is not a valid Employee name — see Core/MAIN_AGENT_CONDUCT.md, 'Naming matters.' If this line is an EXAMPLE quoted in the message body, indent it so it does not start at column 0."
expect 1 "check-employee-trailers: a refused Employee value with a carriage return inside it" -- env GITHUB_ACTIONS= bash "$EMP389" "$BASE" HEAD
expect_line "check-employee-trailers: ERROR: Commit $SHA395 $MSG395"
expect_no_output "$CR389" "no raw carriage return is printed"
expect 1 "check-employee-trailers: the same refusal as a GitHub annotation" -- env GITHUB_ACTIONS=true bash "$EMP389" "$BASE" HEAD
expect_line "::error::Commit $SHA395 $MSG395"
expect_no_output "$CR389" "no raw carriage return is printed"

# --- check-work-units.sh, local and annotation forms
cr389_wu_repo cr395-wu
BASE="$(git rev-parse HEAD)"
printf 'feat: x\n\nWork Unit: WU-TEST-0\r02\n' > "$WORK/cr395-wu.txt"
commit_verbatim389 "$WORK/cr395-wu.txt"
SHA395="$(git rev-parse HEAD)"
MSG395="has a 'Work Unit:' line whose value 'WU-TEST-0${VCR395}02' is empty or not a Work Unit id. The form is WU-<project>-<number> (Templates/WORK_UNIT.md), for example WU-SHOP-042."
expect 1 "check-work-units: a refused Work Unit value with a carriage return inside it" -- env GITHUB_ACTIONS= bash "$WU389" "$BASE" HEAD
expect_line "check-work-units: ERROR: Commit $SHA395 $MSG395"
expect_no_output "$CR389" "no raw carriage return is printed"
expect 1 "check-work-units: the same refusal as a GitHub annotation" -- env GITHUB_ACTIONS=true bash "$WU389" "$BASE" HEAD
expect_line "::error::Commit $SHA395 $MSG395"
expect_no_output "$CR389" "no raw carriage return is printed"

# --- check-risk-map.sh: pattern (local and annotation forms), level, category
risk_project cr395-map-pattern; sound_risk_map
sed -i "s|- pattern: \"src/auth/\\*\"|- pattern: \"src/au${CR389}th/*\"|" .ia-engineering/risk-map.yml && git add -A
MSG395="zone 'src/au${VCR395}th/*' matches no tracked file. A dead entry reassures without keeping anything — trap 4 in Templates/RISK_MAP.md. Remove it, or fix the pattern."
expect 1 "check-risk-map: a refused pattern with a carriage return inside it" -- env GITHUB_ACTIONS= bash "$MAP389" .
expect_line "check-risk-map: ERROR: $MSG395"
expect_no_output "$CR389" "no raw carriage return is printed"
expect 1 "check-risk-map: the same refusal as a GitHub annotation" -- env GITHUB_ACTIONS=true bash "$MAP389" .
expect_line "::error::$MSG395"
expect_no_output "$CR389" "no raw carriage return is printed"

risk_project cr395-map-level; sound_risk_map
sed -i "s/level: sensitive/level: sensi${CR389}tive/" .ia-engineering/risk-map.yml && git add -A
expect 1 "check-risk-map: a refused level with a carriage return inside it" -- env GITHUB_ACTIONS= bash "$MAP389" .
expect_line "check-risk-map: ERROR: zone 'src/auth/*' has level 'sensi${VCR395}tive', which is not one of: routine standard sensitive"
expect_no_output "$CR389" "no raw carriage return is printed"

risk_project cr395-map-category; sound_risk_map
sed -i "s/    category: authentication/    category: authenti${CR389}cation/" .ia-engineering/risk-map.yml && git add -A
expect 1 "check-risk-map: a refused category with a carriage return inside it" -- env GITHUB_ACTIONS= bash "$MAP389" .
expect_line "check-risk-map: ERROR: zone 'src/auth/*' names category 'authenti${VCR395}cation', which is not in the closed list: authentication authorization personal_data payments_and_spend cryptography_and_secrets migrations_and_data_integrity infrastructure_and_ci core_architecture"
expect_no_output "$CR389" "no raw carriage return is printed"

# ------------ Employee trailer variants git reads are refused (#338) --------
#
# Issue #338 (SEC-IAENG-389-01): the commit-msg hook and
# check-employee-trailers.sh validated only the lines spelt `Employee: ` at
# column 0, while git's trailer parser also reads the key in any case, with
# spaces or a tab before the colon, with no space after it, and folds an
# indented line into the trailer above it. Each variant row below passed both
# checks, and git log read a name that is not on the roster, or a valid name
# under a spelling neither check had read.
#
# The oracle is git, and the expected readings are issue #338's table, written
# by hand. Each row first pins what the hook's reader
# (`git interpret-trailers --parse --no-divider`) and what the CI check's
# reader, which is usage-dashboard.sh's (`%(trailers:key=Employee,unfold)`),
# return for the message. Then both checks refuse it with a line naming each
# trailer no exact line accounts for. Each row keeps an exact line with a
# valid name, so no other rule refuses it: before this change both checks
# accepted every row. The legitimate forms below are accepted, as before.

section "Employee trailer variants git reads are refused (WU-IAENG-396, #338)"

HOOK396="$SCRIPTS/../git-hooks/commit-msg"
EMP396="$SCRIPTS/check-employee-trailers.sh"
HOOK396_TAIL="as an Employee trailer, and no line of the message is spelt exactly so."
EMP396_TAIL="as an Employee trailer, and no line of its message is spelt exactly so. This check validates the name on each line spelt 'Employee: <Name>' at column 0; git also reads the key in any case, with spaces or a tab before the colon or no space after it, and folds an indented line into the trailer above it, so a line spelt any other way reaches git log with a name nobody checked (issue #338). Write each Employee trailer as exactly 'Employee: <Name>' on one line, with no indented line under it."

# repo396 <name> — a roster of Platform Engineer and Release Manager and a
# registry of WU-TEST-001, committed; BASE is that commit.
repo396() {
  new_repo "$1"
  write_employee_roster "Platform Engineer" "Release Manager"
  write_wu_registry WU-TEST-001
  git add -A && git commit -q -m "roster and registry"
  BASE="$(git rev-parse HEAD)"
}

# row396 <name> <description> <message, printf %b> <git reading> <refused>...
# A variant row: the two oracles, the hook's refusal, then the message
# committed and the CI check's refusal, one refusal line per <refused>.
row396() {
  local name="$1" desc="$2" body="$3" reading="$4" t sha
  shift 4
  repo396 "v396-$name"
  printf '%b' "$body" > "$WORK/v396-$name.txt"
  expect 0 "oracle, $desc: git interpret-trailers --parse --no-divider reads it" -- \
    test "$(git interpret-trailers --parse --no-divider < "$WORK/v396-$name.txt")" = "$reading"
  expect 1 "commit-msg refuses $desc" -- env GITHUB_ACTIONS= bash "$HOOK396" "$WORK/v396-$name.txt"
  for t in "$@"; do
    expect_line "commit-msg: rejected — git reads '$t' $HOOK396_TAIL"
  done
  commit_verbatim389 "$WORK/v396-$name.txt"
  sha="$(git rev-parse HEAD)"
  expect 0 "oracle, $desc: git log %(trailers:key=Employee,unfold) reads it" -- \
    test "$(git log -1 --format='%(trailers:key=Employee,unfold)')" = "$reading"
  expect 1 "check-employee-trailers refuses $desc" -- env GITHUB_ACTIONS= bash "$EMP396" "$BASE" HEAD
  for t in "$@"; do
    expect_line "check-employee-trailers: ERROR: Commit $sha: git reads '$t' $EMP396_TAIL"
  done
}

# --- The rows of issue #338's table, the tab forms, and a valid name under a
# variant key: git reads it, so it is refused as well.
row396 lower "a lowercase key (employee: executor)" \
  'fix(trailer): x\n\nEmployee: Platform Engineer\nemployee: executor\n' \
  $'Employee: Platform Engineer\nemployee: executor' 'employee: executor'
row396 no-space "no space after the colon (Employee:executor)" \
  'fix(trailer): x\n\nEmployee: Platform Engineer\nEmployee:executor\n' \
  $'Employee: Platform Engineer\nEmployee: executor' 'Employee: executor'
row396 space-colon "a space before the colon (Employee : executor)" \
  'fix(trailer): x\n\nEmployee: Platform Engineer\nEmployee : executor\n' \
  $'Employee: Platform Engineer\nEmployee: executor' 'Employee: executor'
row396 tab-colon "a tab before the colon (Employee<TAB>: executor)" \
  'fix(trailer): x\n\nEmployee: Platform Engineer\nEmployee\t: executor\n' \
  $'Employee: Platform Engineer\nEmployee: executor' 'Employee: executor'
row396 continuation "a continuation line ( executor)" \
  'fix(trailer): x\n\nEmployee: Platform Engineer\n executor\n' \
  'Employee: Platform Engineer executor' 'Employee: Platform Engineer executor'
row396 tab-continuation "a tab continuation line (<TAB>executor)" \
  'fix(trailer): x\n\nEmployee: Platform Engineer\n\texecutor\n' \
  'Employee: Platform Engineer executor' 'Employee: Platform Engineer executor'
row396 valid-lower "a valid name under a lowercase key" \
  'fix(trailer): x\n\nEmployee: Release Manager\nemployee: Platform Engineer\n' \
  $'Employee: Release Manager\nemployee: Platform Engineer' 'employee: Platform Engineer'
row396 valid-no-space "a valid name with no space after the colon" \
  'fix(trailer): x\n\nEmployee: Release Manager\nEmployee:Platform Engineer\n' \
  $'Employee: Release Manager\nEmployee: Platform Engineer' 'Employee: Platform Engineer'
# One line accounts for one trailer: git reads Platform Engineer twice, and
# the message spells it exactly once.
row396 duplicate "a variant that repeats an exact line of the block" \
  'fix(trailer): x\n\nEmployee: Platform Engineer\nEmployee:Platform Engineer\n' \
  $'Employee: Platform Engineer\nEmployee: Platform Engineer' 'Employee: Platform Engineer'
# git log reads a commit with no patch divider: the trailer block after a
# `---` line is still its trailer block, so the hook reads it the same way.
row396 divider "a variant after a --- line" \
  'fix(trailer): x\n\nEmployee: Platform Engineer\n\n---\n\nemployee: executor\n' \
  'employee: executor' 'employee: executor'

# --- Merges. The hook checks a merge before classifying it: a clean merge,
# which needs no Employee trailer, and a merge the hook cannot classify both
# carry the variant to git log otherwise.
mk_merge_repo m396-hook-clean
git merge -q --no-commit --no-ff side
printf "Merge branch 'side'\n\nemployee: executor\n" > msg-merge.txt
expect 1 "commit-msg refuses a variant on a clean merge" -- env GITHUB_ACTIONS= bash "$HOOK396" msg-merge.txt
expect_line "commit-msg: rejected — git reads 'employee: executor' $HOOK396_TAIL"

S396_REAL_GIT="$(command -v git)"
mkdir -p "$WORK/shim-396"
cat > "$WORK/shim-396/git" <<SHIM
#!/usr/bin/env bash
# Fails (exit 128) a call whose arguments include the word \$S396_FAIL.
if [ -n "\${S396_FAIL:-}" ]; then
  case " \$* " in *" \$S396_FAIL "*) echo "git (WU-IAENG-396 shim): failing '\$*'" >&2; exit 128 ;; esac
fi
exec "$S396_REAL_GIT" "\$@"
SHIM
chmod +x "$WORK/shim-396/git"

mk_merge_repo m396-hook-unclassified
git merge -q --no-commit --no-ff side
printf "Merge branch 'side'\n\nemployee: executor\n" > msg-merge.txt
expect 1 "commit-msg refuses a variant on a merge it cannot classify" -- \
  env PATH="$WORK/shim-396:$PATH" S396_FAIL=merge-tree GITHUB_ACTIONS= bash "$HOOK396" msg-merge.txt
expect_line "commit-msg: rejected — git reads 'employee: executor' $HOOK396_TAIL"

mk_emp_merge_repo m396-ci-clean
git merge -q --no-ff side -m "Merge branch 'side'

employee: executor"
SHA396="$(git rev-parse HEAD)"
expect 1 "check-employee-trailers refuses a variant on a clean merge" -- env GITHUB_ACTIONS= bash "$EMP396" "$BASE" HEAD
expect_line "check-employee-trailers: ERROR: Commit $SHA396: git reads 'employee: executor' $EMP396_TAIL"

# --- What git cannot read is refused, never passed.
repo396 f396-hook
printf 'fix(trailer): x\n\nEmployee: Platform Engineer\n' > "$WORK/f396.txt"
expect 1 "commit-msg refuses a message git interpret-trailers cannot parse" -- \
  env PATH="$WORK/shim-396:$PATH" S396_FAIL=interpret-trailers GITHUB_ACTIONS= bash "$HOOK396" "$WORK/f396.txt"
expect_line "commit-msg: rejected — git interpret-trailers could not parse this message, so the Employee trailers git reads were not checked."
commit_verbatim389 "$WORK/f396.txt"
SHA396="$(git rev-parse HEAD)"
expect 2 "check-employee-trailers: trailers git log cannot read are not evaluated (exit 2)" -- \
  env PATH="$WORK/shim-396:$PATH" S396_FAIL='--format=%(trailers:key=Employee,unfold)' GITHUB_ACTIONS= bash "$EMP396" "$BASE" HEAD
expect_line "check-employee-trailers: ERROR: git log could not read the trailers of commit $SHA396, so the Employee trailers git reads were not checked. Failing rather than passing it unexamined."

# --- A refused reading is printed as every refusal of these checks prints a
# value (WU-IAENG-395, #337): a carriage return inside it as \r, never raw.
CR396=$'\r'
VCR396='\r'
repo396 cr396
printf 'fix(trailer): x\n\nEmployee: Platform Engineer\nemployee: exec\rutor\n' > "$WORK/cr396.txt"
expect 1 "commit-msg refuses a variant whose value holds a carriage return" -- env GITHUB_ACTIONS= bash "$HOOK396" "$WORK/cr396.txt"
expect_line "commit-msg: rejected — git reads 'employee: exec${VCR396}utor' $HOOK396_TAIL"
expect_no_output "$CR396" "no raw carriage return is printed"
commit_verbatim389 "$WORK/cr396.txt"
SHA396="$(git rev-parse HEAD)"
expect 1 "check-employee-trailers refuses a variant whose value holds a carriage return" -- env GITHUB_ACTIONS= bash "$EMP396" "$BASE" HEAD
expect_line "check-employee-trailers: ERROR: Commit $SHA396: git reads 'employee: exec${VCR396}utor' $EMP396_TAIL"
expect_no_output "$CR396" "no raw carriage return is printed"

# --- Legitimate messages: accepted by both checks, as before this change.
# ok396 <name> <description> <message, printf %b>
ok396() {
  repo396 "ok396-$1"
  printf '%b' "$3" > "$WORK/ok396-$1.txt"
  expect 0 "commit-msg accepts $2" -- env GITHUB_ACTIONS= bash "$HOOK396" "$WORK/ok396-$1.txt"
  commit_verbatim389 "$WORK/ok396-$1.txt"
  expect 0 "check-employee-trailers accepts $2" -- env GITHUB_ACTIONS= bash "$EMP396" "$BASE" HEAD
}
ok396 framework-form "the framework's own trailer block (Work Unit, Employee, Co-Authored-By)" \
  'fix(trailer): x\n\nWork Unit: WU-TEST-001\n\nEmployee: Platform Engineer\nCo-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>\n'
ok396 two-employees "two Employee trailers, each spelt exactly" \
  'fix(trailer): x\n\nEmployee: Platform Engineer\nEmployee: Release Manager\n'
ok396 same-twice "the same exact line twice: each line accounts for its own trailer" \
  'fix(trailer): x\n\nEmployee: Platform Engineer\nEmployee: Platform Engineer\n'
ok396 indented-example "an indented example in the body, which is not a trailer" \
  'fix(trailer): x\n\nThe rejected commit said:\n    employee: executor\n\nEmployee: Platform Engineer\n'
ok396 divider "an exact trailer after a --- line" \
  'fix(trailer): x\n\nnotes\n---\nmore notes\n\nEmployee: Platform Engineer\n'
# The limit the hook and the script state: a variant whose reading equals an
# exact line outside the trailer block. git reads only that validated value.
ok396 reading-equals-body-line "a variant git reads as an exact line of the body (accepted by design)" \
  'fix(trailer): x\n\nEmployee: Platform Engineer\n\nEmployee:Platform Engineer\n'

# --------- a trailer value that begins with a dash is text (WU-IAENG-427) -----
#
# The Employee value is compared with the roster names by `grep -qxF`, and it
# reaches grep after `--`: a value that begins with a dash is a string to
# match, never an option. None of the values below is a roster name, so the
# hook and the CI check both refuse each one, and a roster name still resolves
# beside them. `-e x` was refused before too (it names the pattern " x"); it
# stays as a shape of the class. A Work Unit value never reaches its grep with
# a dash, because the shape test refuses it first, as the last cases pin.

section "trailer checks — a value that begins with a dash is compared as text (WU-IAENG-427)"

DASH427=('--help' '--version' '-V' '-e x' '-ePlatform Engineer')

new_repo dash427-hook
write_employee_roster "Platform Engineer" "Release Manager"
git add -A && git commit -q -m "roster"
for v427 in "${DASH427[@]}"; do
  printf 'fix(x): y\n\nEmployee: %s\n' "$v427" > msg427.txt
  expect 1 "commit-msg: 'Employee: $v427' is refused" -- bash "$HOOK389" msg427.txt
  expect_output "'Employee: $v427' is not a recognized Employee"
done
printf 'fix(x): y\n\nEmployee: Platform Engineer\n' > msg427.txt
expect 0 "commit-msg: a roster name beside them still resolves" -- bash "$HOOK389" msg427.txt

cr389_emp_repo dash427-emp
for v427 in "${DASH427[@]}"; do
  BASE="$(git rev-parse HEAD)"
  commit_with "feat: x" "Employee: $v427"
  expect 1 "check-employee-trailers: 'Employee: $v427' is refused" -- bash "$EMP389" "$BASE" HEAD
  expect_output "has 'Employee: $v427', which is not in"
done
BASE="$(git rev-parse HEAD)"
commit_with "feat: x" "Employee: Platform Engineer"
expect 0 "check-employee-trailers: a roster name beside them still resolves" -- bash "$EMP389" "$BASE" HEAD
expect_output "-> Platform Engineer"

new_repo dash427-wu
write_employee_roster "Platform Engineer"
write_wu_registry WU-TEST-001
git add -A && git commit -q -m "registry"
printf 'fix(x): y\n\nWork Unit: --help\n\nEmployee: Platform Engineer\n' > msg427.txt
expect 1 "commit-msg: 'Work Unit: --help' is refused by the shape test" -- bash "$HOOK389" msg427.txt
expect_output "is empty or not a Work Unit id"
BASE="$(git rev-parse HEAD)"
commit_with "feat: x" "Work Unit: --help"
expect 1 "check-work-units: 'Work Unit: --help' is refused by the shape test" -- bash "$WU389" "$BASE" HEAD
expect_output "is empty or not a Work Unit id"

# ---- a grep pattern taken from a variable follows -- (WU-IAENG-461, #482) ----
#
# WU-IAENG-427 put -- before every grep pattern taken from a variable, by
# hand, and nothing kept it so: test code written later called grep without
# it (issue #482). validate-framework.sh section 24 now refuses such a call
# in the shipped shell code and in both test suites. These cases run its
# REAL grep_operand_files, grep_operand_check and grep_operand_section, and
# its GREP_OPERAND_ROOTS line, extracted as the section 22 and 23 functions
# are above, on fixture files written with printf (a heredoc body here would
# be read as code by the very check under test). Each red case is a call a
# test file could hold; each green case a form that hands the pattern over
# safely, or is no call at all. grep_operand_section runs with pass, fail
# and cannot stubbed, so that each record it reads and each guard it holds
# is seen, and the reader's wrapper runs with an awk that stops early. The
# validator itself then runs on a checkout of its roots: a call without -- in
# each root is refused, and a missing root is not evaluated. The last cases
# copy the real script and hook test suites, which pass, then add one call
# without -- to each: the copy fails at that line.

section "validate-framework.sh — a grep pattern taken from a variable follows -- (WU-IAENG-461, #482)"

GO461_HARNESS="$WORK/grep-operand-harness.sh"
{
  echo 'set -uo pipefail'
  # The validator runs these under LC_ALL=C, exported on its first lines.
  echo 'export LC_ALL=C'
  sed -n '/^grep_operand_files() {/,/^}/p' "$SCRIPTS/validate-framework.sh"
  sed -n '/^grep_operand_check() {/,/^}/p' "$SCRIPTS/validate-framework.sh"
  sed -n '/^grep_operand_section() {/,/^}/p' "$SCRIPTS/validate-framework.sh"
  sed -n '/^GREP_OPERAND_ROOTS=(/p' "$SCRIPTS/validate-framework.sh"
  cat <<'HARNESS'
pass() { printf 'pass: %s\n' "$1"; }
fail() { printf 'fail: %s\n' "$1"; [ -z "${2:-}" ] || printf '  %s\n' "$2"; }
cannot() { printf 'not evaluated: %s\n' "$1"; [ -z "${2:-}" ] || printf '  %s\n' "$2"; }
case "$1" in
  files) cd "$2" || exit 2; shift 2; grep_operand_files "$@" ;;
  roots) cd "$2" || exit 2; grep_operand_files "${GREP_OPERAND_ROOTS[@]}" ;;
  check) shift; grep_operand_check "${GO_ALLOW-}" "$@" ;;
  section) cd "$2" || exit 2; shift 2; grep_operand_section "${GO_ALLOW-}" "$@" ;;
  records)
    shift
    grep_operand_check() { printf '%s' "$GO_RECORDS"; return "$GO_STATUS"; }
    grep_operand_section "" "$@" ;;
esac
HARNESS
} > "$GO461_HARNESS"
GO461_REAL="$(cd "$SCRIPTS/../.." && pwd)"
GO461_DIR="$WORK/go461"
T461=$'\t'
N461=$'\n'
CR461=$'\r'
SQ461="'"
rm -rf "$GO461_DIR"
mkdir -p "$GO461_DIR"

for go461_fn in grep_operand_files grep_operand_check grep_operand_section; do
  expect 0 "grep operand check: $go461_fn is extracted from the validator" -- \
    grep -q -- "^$go461_fn() {" "$GO461_HARNESS"
done
expect 0 "grep operand check: GREP_OPERAND_ROOTS is read from the validator" -- \
  grep -qx 'GREP_OPERAND_ROOTS=(.*)' "$GO461_HARNESS"

# go461 <exit> <what> <line>... — writes the lines to case.sh and checks it,
# with $GO_ALLOW as the allow-list.
# go461_fail <file:line> <call> — the output names that call at that line.
# go461_total <calls> <protected> <allowed> — the closing record, one file.
GO_ALLOW=""
go461() {
  local want="$1" what="$2"
  shift 2
  printf '%s\n' "$@" > case.sh
  expect "$want" "grep operand check: $what" -- env GO_ALLOW="$GO_ALLOW" bash "$GO461_HARNESS" check case.sh
}
go461_fail() {
  expect_output "$(printf 'fail\t%s: %s\t' "$1" "$2")"
}
go461_total() {
  expect_line "$(printf 'total\t1\t%s\t%s\t%s' "$1" "$2" "$3")"
}

cd "$GO461_DIR" || exit 1

# Each fixture line is written in double quotes with every dollar escaped:
# it is the text of a call, never expanded here.

# --- Red: the pattern comes from a variable, and no -- comes before it.
go461 1 "a variable pattern with no -- is refused" "grep -qF \"\$x\" \"\$f\""
go461_fail case.sh:1 "grep -qF \"\$x\""
go461_total 1 0 0
go461 1 "an expansion inside the pattern is refused" "grep -c \"^\$x\" \"\$f\""
go461_fail case.sh:1 "grep -c \"^\$x\""
go461 1 "a command substitution as the pattern is refused" "grep -q \"\$(printf x)\" \"\$f\""
go461_fail case.sh:1 "grep -q \"\$(printf x)\""
go461 1 "a call inside a substitution inside double quotes is read" "n=\"\$(cut -f1 \"\$f\" | grep -c \"\$x\")\""
go461_fail case.sh:1 "grep -c \"\$x\""
go461 1 "the word after -m is its count, the next one the pattern" "grep -m 1 \"\$x\" \"\$f\""
go461_fail case.sh:1 "grep -m 1 \"\$x\""
go461 1 "a redirection before the pattern is passed over" "grep 2>/dev/null -q \"\$x\" \"\$f\""
go461_fail case.sh:1 "grep 2>/dev/null -q \"\$x\""
go461 1 "a call continued on the next line is read, at the line of grep" \
  'if true; then :; fi' "if grep -qF \\" "    \"\$x\" \"\$f\"; then :; fi"
go461_fail case.sh:2 "grep -qF \"\$x\""
go461 1 "grep run by a test helper is a call" "check \"label\" grep -qF \"\$x\" \"\$f\""
go461_fail case.sh:1 "grep -qF \"\$x\""
go461 1 "every call of a line is read" "grep -qF -- \"\$a\" \"\$f\" && grep -qF \"\$b\" \"\$f\" && ! grep -q \"\$c\" \"\$f\""
go461_fail case.sh:1 "grep -qF \"\$b\""
go461_fail case.sh:1 "grep -q \"\$c\""
go461_total 3 1 0
go461 1 "a tab in the call is printed as \\t, so the record keeps its fields" "grep -qF \"a${T461}\$x\" \"\$f\""
go461_fail case.sh:1 "grep -qF \"a\\t\$x\""
go461_total 1 0 0
# Each form of expansion the section names, one case each: ${...}, the
# positional and special parameters, and backticks outside and inside
# double quotes.
go461 1 "an expansion in braces is refused" "grep -c \"^\${x}\" \"\$f\""
go461_fail case.sh:1 "grep -c \"^\${x}\""
GO461_LINES=()
for go461_p in 0 1 9 @ '*' '#' '?' '!'; do
  GO461_LINES+=("grep -q \"\$$go461_p\" \"\$f\"")
done
go461 1 "\$0 to \$9, \$@, \$*, \$#, \$? and \$! are refused" "${GO461_LINES[@]}"
go461_total 8 0 0
go461_n=0
for go461_p in 0 1 9 @ '*' '#' '?' '!'; do
  go461_n=$((go461_n + 1))
  go461_fail "case.sh:$go461_n" "grep -q \"\$$go461_p\""
done
go461 1 "backticks as the pattern are refused" "grep -q \`printf x\` \"\$f\""
go461_fail case.sh:1 "grep -q \`printf x\`"
go461 1 "backticks inside double quotes are refused" "grep -q \"\`printf x\`\" \"\$f\""
go461_fail case.sh:1 "grep -q \"\`printf x\`\""
go461 1 "egrep and fgrep are calls" "egrep -q \"\$x\" \"\$f\"" "fgrep -q \"\$x\" \"\$f\""
go461_fail case.sh:1 "egrep -q \"\$x\""
go461_fail case.sh:2 "fgrep -q \"\$x\""
go461 1 "any word spelled grep is a call, an argument too" "echo grep \"\$x\""
go461_fail case.sh:1 "grep \"\$x\""
# Each option the section says takes the next word, short and long: the word
# after that one is the pattern. The value is a literal, so an option read as
# taking none leaves a literal pattern, and the call passes.
GO461_OPTS=(-A -B -C -D -d -m --max-count --after-context --before-context --context --label
  --include --exclude --exclude-dir --exclude-from --devices --directories --binary-files --group-separator)
GO461_LINES=()
for go461_o in "${GO461_OPTS[@]}"; do
  GO461_LINES+=("grep $go461_o v \"\$x\" \"\$f\"")
done
go461 1 "each option that takes a value takes the next word, and the pattern follows it" "${GO461_LINES[@]}"
go461_total 19 0 0
go461_n=0
for go461_o in "${GO461_OPTS[@]}"; do
  go461_n=$((go461_n + 1))
  go461_fail "case.sh:$go461_n" "grep $go461_o v \"\$x\""
done
go461 1 "-m takes the next word only at the end of its cluster" \
  "grep -qm 1 \"\$x\" \"\$f\"" "grep -m1 \"\$x\" file.txt"
go461_fail case.sh:1 "grep -qm 1 \"\$x\""
go461_fail case.sh:2 "grep -m1 \"\$x\""
go461 1 "an option with no value, or its value after =, leaves the next word the pattern" \
  "grep --ignore-case \"\$x\" file.txt" "grep --max-count=1 \"\$x\" file.txt" "grep -i \"\$x\" file.txt"
go461_fail case.sh:1 "grep --ignore-case \"\$x\""
go461_fail case.sh:2 "grep --max-count=1 \"\$x\""
go461_fail case.sh:3 "grep -i \"\$x\""
# Continued lines: an odd run of trailing backslashes continues a line, an
# even run does not, a line that holds only a comment never does, and the
# carriage return of a CRLF line is removed before the test.
go461 1 "a line that ends in an even run of backslashes is not continued" \
  "x=a\\\\" "grep -q \"\$x\" \"\$f\""
go461_fail case.sh:2 "grep -q \"\$x\""
go461 1 "a comment line that ends in a backslash is not joined to the next" \
  "# a note \\" "grep -q \"\$x\" \"\$f\""
go461_fail case.sh:2 "grep -q \"\$x\""
go461 1 "a CRLF line that ends in a backslash is continued" \
  "if grep -qF \\${CR461}" "    \"\$x\" \"\$f\"; then :; fi${CR461}"
go461_fail case.sh:1 "grep -qF \"\$x\""

# --- Green: the pattern is handed over safely, is a literal, or is no call.
go461 0 "a pattern after -- passes" "grep -qF -- \"\$x\" \"\$f\""
go461_total 1 1 0
go461 0 "a pattern given with -e, -e in a cluster, --regexp= or -f passes" \
  "grep -e \"\$x\" \"\$f\"" "grep -qe \"\$x\" \"\$f\"" "grep --regexp=\"\$x\" \"\$f\"" "grep -f \"\$list\" \"\$f\""
go461_total 4 4 0
go461 0 "a literal pattern passes: single quotes, an escaped dollar, an ANSI-C string, an anchoring dollar" \
  "grep -q ${SQ461}\$x${SQ461} \"\$f\"" "grep -q \"\\\$x\" \"\$f\"" "grep -q \$${SQ461}\\t${SQ461} \"\$f\"" "grep -c \"^\$\" \"\$f\""
go461_total 4 0 0
go461 0 "the word after -m is its count, also from a variable" "grep -m \"\$n\" -- \"\$x\" \"\$f\""
go461 0 "a word from a variable directly before -- holds options" "grep \"\$flags\" -- \"\$re\" \"\$f\""
go461 0 "a comment, and grep named inside a string, are no calls" \
  "# grep -q \"\$x\" \"\$f\"" "echo \"grep -q \$x\"" "grep -c . \"\$f\""
go461_total 1 0 0

# --- The allow-list names calls, and an entry that names none fails.
GO_ALLOW="case.sh${T461}grep -qF \"\$x\""
go461 0 "a call named in the allow-list passes, and is counted" "grep -qF \"\$x\" \"\$f\""
go461_total 1 0 1
go461 1 "an allow-list entry that names no call fails" "grep -qF -- \"\$x\" \"\$f\""
expect_output "GREP_OPERAND_ALLOW names a call no file holds: case.sh\\tgrep -qF \"\$x\""
GO_ALLOW=""

# --- Not evaluated (exit 2): no file, no call, a file that cannot be read.
expect 2 "grep operand check: no file given is not evaluated" -- bash "$GO461_HARNESS" check
expect_output "no shell file was given to read"
go461 2 "a file with no grep call is not evaluated" 'echo none'
expect_output "no grep call was found in 1 shell file(s)"
expect 2 "grep operand check: a file that cannot be read is not evaluated" -- \
  bash "$GO461_HARNESS" check case.sh absent.sh
expect_output "absent.sh could not be read"

# --- The files read: every .sh file and every git hook under the roots, in
# byte order, and nothing else. B.sh comes before a.sh in byte order only.
mkdir -p sel/Adapters/git-hooks sel/Adapters/scripts/hooks
for go461_f in git-hooks/pre-commit git-hooks/lib.sh git-hooks/README.md git-hooks/Pre_Commit \
  scripts/a.sh scripts/B.sh scripts/notes.txt scripts/hooks/pre-push; do
  printf '%s\n' ':' > "sel/Adapters/$go461_f"
done
expect 0 "grep operand check: the file list of a fixture is read" -- \
  bash "$GO461_HARNESS" files sel Adapters/git-hooks Adapters/scripts
GO461_OUT="$LAST_OUTPUT"
GO461_WANT="Adapters/git-hooks/lib.sh${N461}Adapters/git-hooks/pre-commit${N461}Adapters/scripts/B.sh${N461}Adapters/scripts/a.sh"
expect 0 "grep operand check: the file list is the .sh files and the git hooks, in byte order (got: ${GO461_OUT//"$N461"/, })" -- \
  test "$GO461_OUT" = "$GO461_WANT"
# The validator's own roots (its GREP_OPERAND_ROOTS line) list both test
# suites and the git hooks of this repository.
expect 0 "grep operand check: the validator's roots list their shell files" -- \
  bash "$GO461_HARNESS" roots "$GO461_REAL"
for go461_f in "$GO461_REAL"/Adapters/ai-runtimes/claude-code/hooks/tests/*.sh "$GO461_REAL/Adapters/scripts/tests/run.sh"; do
  expect_line "${go461_f#"$GO461_REAL"/}"
done
for go461_f in commit-msg pre-commit pre-push; do
  expect_line "Adapters/git-hooks/$go461_f"
done

# --- The section's verdict: grep_operand_section, with pass, fail and cannot
# stubbed, on roots under sec/: a pass carries its denominator, a finding is
# a finding and not also not evaluated (the validator would exit 2, not 1),
# and a missing root, no call and no file each leave no pass. With every
# root missing, no directory is read: find given no root walks the current
# directory, here sec/stray, whose stray.sh holds a call without --.
mkdir -p sec/clean sec/found sec/nocall sec/empty sec/stray
printf '%s\n' "grep -qF -- \"\$x\" \"\$f\"" > sec/clean/a.sh
printf '%s\n' "grep -qF \"\$x\" \"\$f\"" > sec/found/b.sh
printf '%s\n' 'echo none' > sec/nocall/c.sh
printf '%s\n' "grep -qF \"\$x\" \"\$f\"" > sec/stray/stray.sh
expect 0 "grep operand section: a clean root runs" -- bash "$GO461_HARNESS" section sec clean
expect_line "pass: every grep pattern taken from a variable follows -- or -e: 1 grep calls in 1 shell files, 1 after -- or -e, 0 named in GREP_OPERAND_ALLOW"
expect 0 "grep operand section: a root with a finding runs" -- bash "$GO461_HARNESS" section sec clean found
expect_line "fail: found/b.sh:1: grep -qF \"\$x\""
expect_output_absent "pass: "
expect_output_absent "not evaluated"
expect 0 "grep operand section: a root that does not exist runs" -- bash "$GO461_HARNESS" section sec clean absent
expect_line "not evaluated: grep operand scan roots do not exist: absent; "
expect_output_absent "pass: "
expect 0 "grep operand section: every root missing runs" -- bash "$GO461_HARNESS" section sec/stray absent other
expect_line "not evaluated: grep operand scan roots do not exist: absent; other; "
expect_line "not evaluated: no shell file was given to read"
expect_output_absent "stray.sh"
expect_output_absent "pass: "
expect 0 "grep operand section: a root with no grep call runs" -- bash "$GO461_HARNESS" section sec nocall
expect_line "not evaluated: no grep call was found in 1 shell file(s)"
expect_output_absent "pass: "
expect 0 "grep operand section: a root with no shell file runs" -- bash "$GO461_HARNESS" section sec empty
expect_line "not evaluated: no shell file was given to read"
expect_output_absent "pass: "
# Then on records a stub reader prints, with the status it returns: each arm
# of the record loop, and the guard for a run that ends with no verdict.
# go461_records <what> <records> <status>
go461_records() {
  expect 0 "grep operand section: $1" -- env GO_RECORDS="$2" GO_STATUS="$3" bash "$GO461_HARNESS" records sec/clean
}
GO461_TOTAL="total${T461}2${T461}7${T461}5${T461}1${N461}"
go461_records "a total, status 0, passes with its fields in place" "$GO461_TOTAL" 0
expect_line "pass: every grep pattern taken from a variable follows -- or -e: 7 grep calls in 2 shell files, 5 after -- or -e, 1 named in GREP_OPERAND_ALLOW"
go461_records "a fail record is a finding, whatever the status" "fail${T461}m${T461}d${N461}$GO461_TOTAL" 0
expect_line "fail: m"
expect_output_absent "pass: "
expect_output_absent "not evaluated"
go461_records "an error record is not evaluated, whatever the status" "error${T461}e${T461}d${N461}$GO461_TOTAL" 0
expect_line "not evaluated: e"
expect_output_absent "pass: "
go461_records "a record it cannot read is not evaluated" "bogus${T461}x${N461}$GO461_TOTAL" 0
expect_line "not evaluated: grep_operand_check printed a record this section cannot read"
expect_line "  bogus x"
expect_output_absent "pass: "
go461_records "a total with a non-zero status is no verdict" "$GO461_TOTAL" 1
expect_line "not evaluated: the grep operand check produced no verdict"
expect_output_absent "pass: "
go461_records "no record at all is no verdict" "" 0
expect_line "not evaluated: the grep operand check produced no verdict"
expect_output_absent "pass: "

# --- The reader's wrapper, with an awk that prints what it is given and
# stops: no closing total is not evaluated, whatever awk's status, and an
# error record awk printed is kept, not doubled.
GO461_AWK="$WORK/go461-awk"
mkdir -p "$GO461_AWK"
printf '%s\n' '#!/usr/bin/env bash' "printf '%s' \"\${GO_AWK_OUT-}\"" "exit \"\${GO_AWK_STATUS:-0}\"" > "$GO461_AWK/awk"
chmod +x "$GO461_AWK/awk"
# go461_awk <what> <output> <status>
go461_awk() {
  expect 2 "grep operand check: $1" -- \
    env PATH="$GO461_AWK:$PATH" GO_AWK_OUT="$2" GO_AWK_STATUS="$3" bash "$GO461_HARNESS" check case.sh
}
go461_awk "an awk that exits 0 with no closing total is not evaluated" "" 0
expect_output "the grep operand reader stopped (exit 0) before its closing total"
go461_awk "an awk that exits 1 on a finding, with no closing total, is not evaluated" "fail${T461}m${T461}d${N461}" 1
expect_output "the grep operand reader stopped (exit 1) before its closing total"
go461_awk "an error record awk printed is kept, and not doubled" "error${T461}e${T461}d${N461}" 2
expect_line "error${T461}e${T461}d"
expect_output_absent "the grep operand reader stopped"

# --- The validator itself, on a checkout of its three roots and nothing
# else: its other sections have no input, so each run exits 2, and only
# section 24's lines are read. A call without -- in each root is refused,
# with no "no verdict" line beside the findings, the clean checkout passes
# over its 5 files (the validator, the allow-list's hook and the three seeded
# files), and a missing root is not evaluated.
new_repo go461-validator
mkdir -p Adapters/scripts/tests Adapters/git-hooks Adapters/ai-runtimes/claude-code/hooks/tests
cp "$SCRIPTS/validate-framework.sh" Adapters/scripts/
printf '%s\n' "grep -qiE \"\${FAST_RE[@]}\" \"\$f\"" > Adapters/ai-runtimes/claude-code/hooks/block-inline-suppression.sh
GO461_SEEDED=(Adapters/git-hooks/pre-commit Adapters/scripts/tests/run.sh Adapters/ai-runtimes/claude-code/hooks/tests/drift.sh)
for go461_f in "${GO461_SEEDED[@]}"; do
  printf '%s\n' '#!/usr/bin/env bash' "grep -qF \"\$want\" \"\$out\"" > "$go461_f"
done
expect 2 "grep operand check: the validator runs on a checkout of its roots" -- \
  bash Adapters/scripts/validate-framework.sh --verbose
for go461_f in "${GO461_SEEDED[@]}"; do
  expect_line "   FAIL  $go461_f:2: grep -qF \"\$want\""
done
expect_output_absent "every grep pattern taken from a variable follows -- or -e:"
expect_output_absent "the grep operand check produced no verdict"
for go461_f in "${GO461_SEEDED[@]}"; do
  printf '%s\n' '#!/usr/bin/env bash' "grep -qF -- \"\$want\" \"\$out\"" > "$go461_f"
done
expect 2 "grep operand check: the validator runs on a clean checkout of its roots" -- \
  bash Adapters/scripts/validate-framework.sh --verbose
expect_output "   ok    every grep pattern taken from a variable follows -- or -e: "
expect_output " grep calls in 5 shell files, "
mv Adapters/git-hooks moved-git-hooks
expect 2 "grep operand check: the validator runs on a checkout with a root missing" -- \
  bash Adapters/scripts/validate-framework.sh --verbose
expect_line "   FAIL  not evaluated: grep operand scan roots do not exist: Adapters/git-hooks; "
expect_output_absent "every grep pattern taken from a variable follows -- or -e:"
cd "$GO461_DIR" || exit 1

# --- The test suites are in the set the validator reads, and a call added
# to one without -- is refused there.
mkdir -p Adapters/scripts/tests Adapters/ai-runtimes/claude-code/hooks/tests
cp "$GO461_REAL/Adapters/scripts/tests/run.sh" Adapters/scripts/tests/run.sh
cp "$GO461_REAL/Adapters/ai-runtimes/claude-code/hooks/tests/drift.sh" Adapters/ai-runtimes/claude-code/hooks/tests/drift.sh
GO461_SUITES=(Adapters/scripts/tests/run.sh Adapters/ai-runtimes/claude-code/hooks/tests/drift.sh)
expect 0 "grep operand check: the real script and hook test suites pass" -- \
  bash "$GO461_HARNESS" check "${GO461_SUITES[@]}"
for go461_f in "${GO461_SUITES[@]}"; do
  go461_n="$(wc -l < "$go461_f" | tr -d ' ')"
  printf '%s\n' "grep -qF \"\$want\" \"\$out\"" >> "$go461_f"
  expect 1 "grep operand check: a call without -- added to ${go461_f##*/} is refused" -- \
    bash "$GO461_HARNESS" check "${GO461_SUITES[@]}"
  go461_fail "$go461_f:$((go461_n + 1))" "grep -qF \"\$want\""
done
cd "$HERE" || exit 1

# ------- a condition not evaluated exits 2, never 1 (WU-IAENG-390, #331) ------
#
# Standards/CODE_QUALITY_STANDARD.md, The Check Convention, Shell Scripts
# rule 1: a failure to evaluate has its own code, never 0 and never the code
# that reports a finding. Ten checks exited 1 when they could not evaluate, so
# a caller could not tell "evaluated, found something" from "could not
# evaluate". The cases flipped from `expect 1` to `expect 2` in the sections
# above cover the conditions those sections already built; these cover the
# rest, one or more per check, and pin that a finding is still 1 where the two
# could be confused. Every caller fails on any non-zero code (the workflows'
# run: steps, pre-commit's exec, release.sh's `if`), so 2 fails closed as 1 did.
#
# git390_shim <dir> — a git that fails (exit 128) any call whose arguments
# hold every word of $G390_FAIL, and runs the real git for every other call.
# It is how a git failure the checks test for is produced on demand.

section "checks — a condition not evaluated exits 2, not the finding's 1 (WU-IAENG-390, #331)"

G390_REAL_GIT="$(command -v git)"
G390_SHIM="$WORK/shim-390"
mkdir -p "$G390_SHIM"
cat > "$G390_SHIM/git" <<SHIM
#!/usr/bin/env bash
g390_args=" \$* "
for g390_w in \${G390_FAIL:-}; do
  case "\$g390_args" in *" \$g390_w "*) ;; *) exec "$G390_REAL_GIT" "\$@" ;; esac
done
[ -n "\${G390_FAIL:-}" ] || exec "$G390_REAL_GIT" "\$@"
echo "git (WU-IAENG-390 shim): failing '\$*'" >&2
exit 128
SHIM
chmod +x "$G390_SHIM/git"
G390=(env PATH="$G390_SHIM:$PATH")
T390=$'\t'

# --- check-employee-trailers.sh
new_repo emp390-range
write_employee_roster "DevOps Engineer"
git add -A && git commit -q -m "roster"
BASE="$(git rev-parse HEAD)"
commit_with "feat: x" "Employee: DevOps Engineer"
expect 2 "check-employee-trailers: an unresolvable range is not evaluated (exit 2)" -- \
  bash "$SCRIPTS/check-employee-trailers.sh" does-not-exist HEAD
expect_output "git rev-list failed"
expect 2 "check-employee-trailers: a failed git rev-list --merges is not evaluated (exit 2)" -- \
  "${G390[@]}" G390_FAIL="rev-list --merges" bash "$SCRIPTS/check-employee-trailers.sh" "$BASE" HEAD
expect_output "git rev-list --merges failed"
# A finding and an unclassifiable merge in one range: 2, not 1. What was not
# evaluated is reported as such, whatever else was found.
mk_emp_merge_repo emp390-both
git merge -q --no-ff side -m "Merge branch 'side'"
commit_with "feat: nobody claims it"
expect 2 "check-employee-trailers: a finding does not lower an unclassified merge to 1" -- \
  "${G390[@]}" G390_FAIL="merge-tree" bash "$SCRIPTS/check-employee-trailers.sh" "$BASE" HEAD
expect_output "missing an 'Employee: <Name>' trailer"
expect_output "could not be classified"
expect 1 "check-employee-trailers: the same finding with the merge classified is 1" -- \
  bash "$SCRIPTS/check-employee-trailers.sh" "$BASE" HEAD

# --- check-work-units.sh
new_repo wu390-merges
write_wu_registry WU-TEST-001
git add -A && git commit -q -m "registry"
BASE="$(git rev-parse HEAD)"
commit_with "feat: x" "Work Unit: WU-TEST-001"
expect 2 "check-work-units: a failed git rev-list --merges is not evaluated (exit 2)" -- \
  "${G390[@]}" G390_FAIL="rev-list --merges" bash "$SCRIPTS/check-work-units.sh" "$BASE" HEAD
expect_output "git rev-list --merges failed"
# A finding and an unclassified merge in one range: 2, not 1, as in
# check-employee-trailers.sh above (DEF-IAENG-390-01: QA's mutant M1, which
# reports the finding first, survived the suite here).
mk_wu_merge_repo wu390-both
git merge -q --no-ff side -m "Merge branch 'side'"
commit_with "feat: nobody claims it"
expect 2 "check-work-units: a finding does not lower an unclassified merge to 1" -- \
  "${G390[@]}" G390_FAIL="merge-tree" bash "$SCRIPTS/check-work-units.sh" "$BASE" HEAD
expect_output "carries no 'Work Unit: <WU-ID>' trailer"
expect_output "could not be classified"
expect 1 "check-work-units: the same finding with the merge classified is 1" -- \
  bash "$SCRIPTS/check-work-units.sh" "$BASE" HEAD

# --- check-inline-suppression.sh
mkdir -p "$WORK/sup390-not-a-repo"
cd "$WORK/sup390-not-a-repo" || exit 1
expect 2 "check-inline-suppression: outside a work tree is not evaluated (exit 2)" -- \
  bash "$SCRIPTS/check-inline-suppression.sh" HEAD HEAD
expect_output "not inside a git work tree"
new_repo sup390
SBASE="$(git rev-parse HEAD)"
printf 'x = 1\n' > a.py && git add -A && git commit -q -m "a.py"
expect 2 "check-inline-suppression: an unresolvable base is not evaluated (exit 2)" -- \
  bash "$SCRIPTS/check-inline-suppression.sh" no-such-base HEAD
expect_output "cannot resolve base"
expect 2 "check-inline-suppression: no scratch directory is not evaluated (exit 2)" -- \
  env TMPDIR="$WORK/sup390-no-such-tmp" bash "$SCRIPTS/check-inline-suppression.sh" "$SBASE" HEAD
expect_output "cannot create a scratch directory"
expect 2 "check-inline-suppression: a failed git diff --name-only is not evaluated (exit 2)" -- \
  "${G390[@]}" G390_FAIL="diff --name-only" bash "$SCRIPTS/check-inline-suppression.sh" "$SBASE" HEAD
expect_output "git diff --name-only failed"
expect 2 "check-inline-suppression: a failed git diff is not evaluated (exit 2)" -- \
  "${G390[@]}" G390_FAIL="diff -U0" bash "$SCRIPTS/check-inline-suppression.sh" "$SBASE" HEAD
expect_output "git diff failed"
expect 2 "check-inline-suppression: a failed git check-attr is not evaluated (exit 2)" -- \
  "${G390[@]}" G390_FAIL="check-attr" bash "$SCRIPTS/check-inline-suppression.sh" "$SBASE" HEAD
expect_output "git check-attr failed"
mkdir -p .ia-engineering
printf '^a\\.py$\t(\tan unbalanced expression\n' > .ia-engineering/suppression.allow
expect 2 "check-inline-suppression: an allow entry grep cannot compile is not evaluated (exit 2)" -- \
  bash "$SCRIPTS/check-inline-suppression.sh" "$SBASE" HEAD
expect_output "is not a valid extended regular expression"
rm -f .ia-engineering/suppression.allow
git commit -q --allow-empty -m "changes nothing"
expect 2 "check-inline-suppression: commits that cannot be counted are not evaluated (exit 2)" -- \
  "${G390[@]}" G390_FAIL="rev-list --count" bash "$SCRIPTS/check-inline-suppression.sh" HEAD~1 HEAD
expect_output "cannot count commits"
mkdir -p "$WORK/sup390-badpat"
cp "$SCRIPTS/check-inline-suppression.sh" "$WORK/sup390-badpat/"
printf 'broken\t(\n' > "$WORK/sup390-badpat/suppression-patterns.tsv"
expect 2 "check-inline-suppression: a pattern grep cannot compile is not evaluated (exit 2)" -- \
  bash "$WORK/sup390-badpat/check-inline-suppression.sh" "$SBASE" HEAD
expect_output "is not a valid extended regular expression"
# A finding is still 1.
printf 'x = 2  %s\n' "$(printf '%s%s' '#' ' noqa')" > a.py && git add -A && git commit -q -m "a directive"
expect 1 "check-inline-suppression: a directive is still a finding (exit 1)" -- \
  bash "$SCRIPTS/check-inline-suppression.sh" "$SBASE" HEAD

# --- check-control-path-approval.sh: a fake gh whose API calls fail.
CPA390_BIN="$WORK/cpa390-bin"
mkdir -p "$CPA390_BIN"
printf '#!/usr/bin/env bash\necho "gh: HTTP 502" >&2\nexit 1\n' > "$CPA390_BIN/gh"
chmod +x "$CPA390_BIN/gh"
expect 2 "check-control-path-approval: a head the API cannot return is not evaluated (exit 2)" -- \
  env PATH="$CPA390_BIN:$PATH" GH_TOKEN=unused REPO=o/r PR_NUMBER=7 CHANGED_FILES=1 \
  ACTION=synchronize LABEL_ADDED= SENDER=dir DIRECTOR_LOGIN=dir \
  EVENT_HEAD="$(printf '%040d' 0 | tr 0 a)" LABELS_JSON='[]' APPROVAL_LABEL=control-change/approved \
  bash "$SCRIPTS/check-control-path-approval.sh"
expect_output "The API did not return the PR head"

# --- check-risk-map.sh
cd "$WORK" || exit 1
expect 2 "check-risk-map: a project root that is not a directory is not evaluated (exit 2)" -- \
  bash "$SCRIPTS/check-risk-map.sh" "$WORK/rm390-no-such-root"
expect_output "no such directory"
mkdir -p "$WORK/rm390-not-a-repo/.ia-engineering"
cd "$WORK/rm390-not-a-repo" || exit 1
# sound_risk_map ends in `git add`, which has no repository here.
sound_risk_map 2>/dev/null || true
cd "$WORK" || exit 1
expect 2 "check-risk-map: a failed git ls-files is not evaluated (exit 2)" -- \
  bash "$SCRIPTS/check-risk-map.sh" "$WORK/rm390-not-a-repo"
expect_output "git ls-files failed"
risk_project rm390-range; sound_risk_map
git commit -q -m "map"
RM390_BASE="$(git rev-parse HEAD)"
echo changed > src/auth/login.js
git commit -qam "touch the auth module

RISK: changes the identity check | tier=High | mitigation=reviewed | decided_by=Director"
expect 0 "check-risk-map: the range carries its Risk Record" -- \
  bash "$SCRIPTS/check-risk-map.sh" --range "$RM390_BASE" HEAD .
expect 2 "check-risk-map: an uncomputable merge base is not evaluated (exit 2)" -- \
  bash "$SCRIPTS/check-risk-map.sh" --range does-not-exist HEAD .
expect_output "Could not compute the merge base"
expect 2 "check-risk-map: a failed git diff is not evaluated (exit 2)" -- \
  "${G390[@]}" G390_FAIL="diff --name-only" bash "$SCRIPTS/check-risk-map.sh" --range "$RM390_BASE" HEAD .
expect_output "git diff failed"
# The path listings are kept in files (WU-IAENG-428); without a place for them
# nothing is classified.
expect 2 "check-risk-map: no scratch directory is not evaluated (exit 2)" -- \
  env TMPDIR="$WORK/rm428-no-such-tmp" bash "$SCRIPTS/check-risk-map.sh" --range "$RM390_BASE" HEAD .
expect_output "cannot create a scratch directory"
# The record is there; a log that could not be read must not report it absent.
expect 2 "check-risk-map: a commit log that cannot be read is not a missing record (exit 2)" -- \
  "${G390[@]}" G390_FAIL="log --format=%B" bash "$SCRIPTS/check-risk-map.sh" --range "$RM390_BASE" HEAD .
expect_output "git log failed"

# --- check-pr-size.sh
new_repo size390
BASE="$(git rev-parse HEAD)"
printf 'one\n' > a.txt && git add -A && git commit -q -m "a"
expect 0 "check-pr-size: a small change is within the limit" -- bash "$SCRIPTS/check-pr-size.sh" "$BASE" HEAD
expect 2 "check-pr-size: a failed git diff is not evaluated (exit 2)" -- \
  "${G390[@]}" G390_FAIL="diff --numstat" bash "$SCRIPTS/check-pr-size.sh" "$BASE" HEAD
expect_output "git diff failed"
expect 2 "check-pr-size: no scratch directory is not evaluated (exit 2)" -- \
  env TMPDIR="$WORK/size428-no-such-tmp" bash "$SCRIPTS/check-pr-size.sh" "$BASE" HEAD
expect_output "Could not create a scratch directory"
git commit -q --allow-empty -m "changes nothing"
expect 2 "check-pr-size: commits that cannot be counted are not evaluated (exit 2)" -- \
  "${G390[@]}" G390_FAIL="rev-list --count" bash "$SCRIPTS/check-pr-size.sh" HEAD~1 HEAD
expect_output "git rev-list failed"
expect 1 "check-pr-size: over the limit is still a finding (exit 1)" -- \
  env IAENG_PR_LIMIT=0 bash "$SCRIPTS/check-pr-size.sh" "$BASE" HEAD

# --- data-policy-scan.sh
new_repo dp390
git commit -q --allow-empty -m "changes nothing"
expect 2 "data-policy-scan: a history scan that enumerated no path over a non-merge commit is not evaluated (exit 2)" -- \
  bash "$SCRIPTS/data-policy-scan.sh" --history HEAD~1..HEAD
expect_output "the path enumeration produced nothing"

# --- check-framework-drift.sh: a project root git names but no cd can enter.
G390_TOP="$WORK/shim-390-top"
mkdir -p "$G390_TOP"
cat > "$G390_TOP/git" <<SHIM
#!/usr/bin/env bash
if [ "\$*" = "rev-parse --show-toplevel" ]; then echo "$WORK/drift390-no-such-project"; exit 0; fi
exec "$G390_REAL_GIT" "\$@"
SHIM
chmod +x "$G390_TOP/git"
new_repo drift390
expect 0 "check-framework-drift: a root it cannot enter is advice without --strict (exit 0)" -- \
  env PATH="$G390_TOP:$PATH" bash "$SCRIPTS/check-framework-drift.sh" --format tsv
expect_output "indeterminate"
expect_output "cannot be entered"
expect 2 "check-framework-drift: a root it cannot enter is indeterminate with --strict (exit 2, not drift's 1)" -- \
  env PATH="$G390_TOP:$PATH" bash "$SCRIPTS/check-framework-drift.sh" --format tsv --strict

# --- validate-framework.sh
# The verdict, extracted and run as the record functions are above.
VF390_HARNESS="$WORK/vf390-harness.sh"
{
  echo 'set -uo pipefail'
  sed -n '/^validation_result() {/,/^}/p' "$SCRIPTS/validate-framework.sh"
  sed -n '/^workflow_step_title_drift() {/,/^}/p' "$SCRIPTS/validate-framework.sh"
  sed -n '/^chain_diagram_drift() {/,/^}/p' "$SCRIPTS/validate-framework.sh"
  sed -n '/^changelog_fragment_check() {/,/^}/p' "$SCRIPTS/validate-framework.sh"
  cat <<'HARNESS'
fn="$1"; shift
"$fn" "$@"
HARNESS
} > "$VF390_HARNESS"
expect 0 "validate-framework: every check passed exits 0" -- bash "$VF390_HARNESS" validation_result 5 0 0
expect 1 "validate-framework: a finding, every check evaluated, exits 1" -- bash "$VF390_HARNESS" validation_result 5 2 0
expect 2 "validate-framework: a check not evaluated exits 2, whatever else failed" -- bash "$VF390_HARNESS" validation_result 5 2 1
expect_output "1 of them could not be evaluated"
# A check not evaluated and no finding: 2, never "passed", even if the failure
# count missed it (SEC-IAENG-390-01; QA's mutant M2, which decoupled cannot()
# from the failure count, passed every case above).
expect 2 "validate-framework: a check not evaluated and no finding exits 2" -- bash "$VF390_HARNESS" validation_result 5 0 1
expect_output "1 of 5 checks failed."
expect_output "1 of them could not be evaluated"
expect_output_absent "checks passed"
# The record functions name an input they could not read "error", not "fail",
# so the section reporting it counts it as not evaluated.
expect 1 "validate-framework: a missing workflow registry is reported" -- \
  bash "$VF390_HARNESS" workflow_step_title_drift "$WORK/vf390-none/workflows.yml" "$WORK/vf390-none"
expect_output "error${T390}cannot compare workflow step titles"
expect 1 "validate-framework: a missing chain document is reported" -- \
  bash "$VF390_HARNESS" chain_diagram_drift "$WORK/vf390-none/AGENT_CHAINS.md" "$WORK/vf390-none/chains.yml"
expect_output "error${T390}cannot compare chain diagrams"
expect 1 "validate-framework: a missing changelog.d/ is reported" -- \
  bash "$VF390_HARNESS" changelog_fragment_check "$WORK/vf390-none/changelog.d" "$WORK/vf390-none/work-units.yml" "$SCRIPTS/changelog-fragment.awk"
expect_output "error${T390}$WORK/vf390-none/changelog.d/ is missing"
# End to end: a framework checkout holding nothing but the validator.
new_repo vf390-empty
mkdir -p Adapters/scripts
cp "$SCRIPTS/validate-framework.sh" Adapters/scripts/
expect 2 "validate-framework: a checkout whose inputs are missing is not evaluated (exit 2)" -- \
  bash Adapters/scripts/validate-framework.sh
expect_output "FAIL  not evaluated: Registry/employees.yml is missing"
expect_output "could not be evaluated"

# ---- A carriage return is removed only where it ends a line (WU-IAENG-397) --
#
# Standards/CODE_QUALITY_STANDARD.md, The Check Convention, Shell Scripts,
# rule 3: one inside a value is data. validate-framework.sh, install-hooks.sh,
# usage-dashboard.sh and check-review-recorded.sh removed every one (issue
# #326), so a value with a CR inside read the same as the value without it.
# Each case below puts a CR inside a value and expects the reader to keep it,
# and keeps or adds a CRLF input, whose line-ending CR must still go.
#
# Every expected value is written into the fixture here, by hand, never read
# back from the code under test (Standards/TESTING_STANDARD.md, Independent
# Oracle). Git for Windows' awk, sed, grep and $(...) drop a CR that ends a
# line on their own, so on a Windows run the CRLF cases can pass without the
# strip: they prove it on the Linux runner. The CR-inside cases are red on the
# base code on both.
#
# Sites with no observable effect, and why (Falsifiability item 6):
#   validate-framework.sh, the metadata fields, CHANGELOG versions, VERSION.md's
#   **vX.Y.Z** and the current version: grep -o of a pattern with no CR in it.
#   The glossary letters: '^# [A-Z]\r?$' admits no CR inside the letter. The
#   front-page counts: the five patterns match letters, digits and spaces.
#   install-hooks.sh, merge_settings and the merged file: jq's JSON escapes a CR
#   inside a string. The added, present and updated labels and the statusLine
#   state: built from the framework's template and literals. A CR that ends a
#   line in jq's output is written only by jq on Windows, never on the runner.

section "Check Convention shell rule 3 — only a line-ending carriage return is removed (WU-IAENG-397, #326)"

CR397=$'\r'
T397=$'\t'
# What validate-framework.sh prints for a CR inside a value: the two characters
# \r on a terminal line (SEC-IAENG-397-01). The function cases below run the
# readers with a stub fail(), so their records hold the raw CR.
VCR397='\r'

# show_397 <text> — the text with its control characters made visible: a raw
# CR in a failure message would draw the rest of its line over the start.
show_397() { printf '%s\n' "$1" | cat -v | sed 's/^/        | /'; }

# expect_line_397 <description> <line> — the previous output holds a line equal
# to <line>, byte for byte, a carriage return inside it included.
expect_line_397() {
  TOTAL=$((TOTAL + 1))
  case $'\n'"$LAST_OUTPUT"$'\n' in
    *$'\n'"$2"$'\n'*)
      [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$1"
      return 0 ;;
  esac
  printf '   FAIL %s\n        expected a line equal to:\n' "$1"
  show_397 "$2"
  printf '        in the output:\n'
  show_397 "$LAST_OUTPUT"
  FAILED=$((FAILED + 1))
  return 1
}

# expect_same_397 <description> <text> — the previous output is exactly <text>.
expect_same_397() {
  TOTAL=$((TOTAL + 1))
  if [ "$LAST_OUTPUT" = "$2" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$1"
    return 0
  fi
  printf '   FAIL %s\n        expected:\n' "$1"
  show_397 "$2"
  printf '        got:\n'
  show_397 "$LAST_OUTPUT"
  FAILED=$((FAILED + 1))
  return 1
}

# expect_contains_397 <description> <text> — the previous output contains
# <text>, compared by the shell, so a carriage return in it is a byte like any
# other and no grep reads it as a line ending.
expect_contains_397() {
  TOTAL=$((TOTAL + 1))
  case "$LAST_OUTPUT" in
    *"$2"*)
      [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$1"
      return 0 ;;
  esac
  printf '   FAIL %s\n        expected the output to contain:\n' "$1"
  show_397 "$2"
  printf '        in the output:\n'
  show_397 "$LAST_OUTPUT"
  FAILED=$((FAILED + 1))
  return 1
}

# expect_has_397 <description> <file> <text> — <file> contains <text>.
expect_has_397() {
  TOTAL=$((TOTAL + 1))
  if grep -qF -- "$3" "$2"; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$1"
    return 0
  fi
  printf '   FAIL %s\n        %s does not contain: %s\n' "$1" "$2" "$3"
  FAILED=$((FAILED + 1))
  return 1
}

# A fixture is written once, with <CR> where a value holds a carriage return,
# and rendered one of two ways:
#   inner_397 <file...> — each <CR> becomes a CR inside its line; LF endings.
#   crlf_397 <file...>  — each line ends in CRLF and each <CR> is deleted: the
#                         same values, with only a line-ending CR.
# Never both CRs in one file. Git for Windows' grep, reading a file that has a
# CRLF line, removes every CR in it, the one inside a value too (GNU grep's
# DOS text mode; -U turns it off), so that case would never reach the script.
inner_397() {
  local f
  for f in "$@"; do
    awk '{ gsub(/<CR>/, "\r"); print }' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  done
}
crlf_397() {
  local f
  for f in "$@"; do
    awk '{ gsub(/<CR>/, ""); printf "%s\r\n", $0 }' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  done
}

# --- check-review-recorded.sh: the author header.
CDIR="$WORK/comments-397-cr-login"
rm -rf "$CDIR"
comment "$CDIR" 1 "review${CR397}bot" "Decision: approved"
expect 1 "check-review-recorded: a CR inside the author login is part of it, so review<CR>bot is not reviewbot" -- \
  env IAENG_REVIEW_BOT_LOGIN=reviewbot bash "$CHECK_REVIEW" "$CDIR"
expect_output "skipped for author: 1"
CDIR="$WORK/comments-397-crlf"
rm -rf "$CDIR"; mkdir -p "$CDIR"
printf 'author: reviewbot\r\nDecision: approved\r\n' > "$CDIR/1.txt"
expect 0 "check-review-recorded: a CRLF comment file is still attributed to its login" -- \
  env IAENG_REVIEW_BOT_LOGIN=reviewbot bash "$CHECK_REVIEW" "$CDIR"
expect_output "decision found in 1.txt (author: reviewbot)"

# --- validate-framework.sh: the functions, extracted as above.
VF397_HARNESS="$WORK/vf397-harness.sh"
VF397_FNS="flatten_roster employee_tier_from_file employee_name_from_file has_line check_inventory check_enum_completeness changelog_fragment_check changelog_fragment_advisory annotate"
{
  cat <<'STUBS'
set -uo pipefail
pass() { printf "ok\t%s\n" "$1"; }
fail() { printf "fail\t%s\t%s\n" "$1" "${2:-}"; }
cannot() { printf "error\t%s\t%s\n" "$1" "${2:-}"; }
STUBS
  for fn397 in $VF397_FNS; do
    sed -n "/^$fn397() {/,/^}/p" "$VF"
  done
  cat <<'HARNESS'
fn="$1"; shift
"$fn" "$@"
HARNESS
} > "$VF397_HARNESS"
VF397_MISSING=""
for fn397 in $VF397_FNS; do
  grep -q -- "^$fn397() {" "$VF397_HARNESS" || VF397_MISSING="$VF397_MISSING $fn397"
done
expect 0 "validate-framework: every function these cases call is extracted (missing:${VF397_MISSING:- none})" -- \
  test -z "$VF397_MISSING"

VF397_FIX="$WORK/vf397-functions"
rm -rf "$VF397_FIX"; mkdir -p "$VF397_FIX"
cat > "$VF397_FIX/roster-inner.yml" <<'EOF'
employees:
  - name: Platform Eng<CR>ineer
    file: Employees/DevOps/PLATFORM_<CR>ENGINEER.md
    category: Dev<CR>Ops
    tier: Standard Exe<CR>cution
  - name: Technical Writer
    file: Employees/Documentation/TECHNICAL_WRITER.md
    category: Documentation
    tier: Standard Execution
EOF
cp "$VF397_FIX/roster-inner.yml" "$VF397_FIX/roster-crlf.yml"
inner_397 "$VF397_FIX/roster-inner.yml"
crlf_397 "$VF397_FIX/roster-crlf.yml"
expect 0 "validate-framework flatten_roster: runs on a roster with a CR inside each field" -- \
  env ROSTER="$VF397_FIX/roster-inner.yml" bash "$VF397_HARNESS" flatten_roster
expect_same_397 "validate-framework flatten_roster: each field keeps the CR inside it" \
  "Platform Eng${CR397}ineer${T397}Employees/DevOps/PLATFORM_${CR397}ENGINEER.md${T397}Dev${CR397}Ops${T397}Standard Exe${CR397}cution
Technical Writer${T397}Employees/Documentation/TECHNICAL_WRITER.md${T397}Documentation${T397}Standard Execution"
expect 0 "validate-framework flatten_roster: runs on a CRLF roster" -- \
  env ROSTER="$VF397_FIX/roster-crlf.yml" bash "$VF397_HARNESS" flatten_roster
expect_same_397 "validate-framework flatten_roster: each field loses the CR that ends its line" \
  "Platform Engineer${T397}Employees/DevOps/PLATFORM_ENGINEER.md${T397}DevOps${T397}Standard Execution
Technical Writer${T397}Employees/Documentation/TECHNICAL_WRITER.md${T397}Documentation${T397}Standard Execution"

printf '# Platform Eng<CR>ineer\n\nDefault Complexity Tier: Standard Exe<CR>cution\n' > "$VF397_FIX/inner.md"
cp "$VF397_FIX/inner.md" "$VF397_FIX/crlf.md"
inner_397 "$VF397_FIX/inner.md"
crlf_397 "$VF397_FIX/crlf.md"
expect 0 "validate-framework employee_name_from_file: runs" -- bash "$VF397_HARNESS" employee_name_from_file "$VF397_FIX/inner.md"
expect_same_397 "validate-framework employee_name_from_file: a CR inside the H1 is kept" "Platform Eng${CR397}ineer"
expect 0 "validate-framework employee_name_from_file: runs on CRLF" -- bash "$VF397_HARNESS" employee_name_from_file "$VF397_FIX/crlf.md"
expect_same_397 "validate-framework employee_name_from_file: the line-ending CR is removed" "Platform Engineer"
expect 0 "validate-framework employee_tier_from_file: runs" -- bash "$VF397_HARNESS" employee_tier_from_file "$VF397_FIX/inner.md"
expect_same_397 "validate-framework employee_tier_from_file: a CR inside the tier is kept" "Standard Exe${CR397}cution"
expect 0 "validate-framework employee_tier_from_file: runs on CRLF" -- bash "$VF397_HARNESS" employee_tier_from_file "$VF397_FIX/crlf.md"
expect_same_397 "validate-framework employee_tier_from_file: the line-ending CR is removed" "Standard Execution"

# check_inventory reads git ls-files and VERSION.md from the working directory.
new_repo vf397-inventory
mkdir -p Docs
printf '# Alpha Doc\n' > Docs/A.md
printf '# Beta<CR>Doc\n' > Docs/B.md
printf '### Docs\n\n- [x] Alpha Doc\n- [x] BetaDoc\n' > VERSION.md
crlf_397 Docs/A.md
inner_397 Docs/B.md
expect 0 "validate-framework check_inventory: runs" -- bash "$VF397_HARNESS" check_inventory Docs Docs ""
# Exact: the CRLF "Alpha Doc" is not missing, only the one with a CR inside.
expect_line_397 "validate-framework check_inventory: an H1 with a CR inside is not the listed title; a CRLF one is" \
  "fail${T397}VERSION.md's Docs list is missing: Beta${CR397}Doc; ${T397}Every document under Docs/ is listed there by its H1 title. Governance/CONTRIBUTING.md requires the inventory updated in the same Work Unit that adds the document."

# check_enum_completeness: the enumeration ends at ")", so no line-ending CR is
# ever in it; a CR inside it now reaches the message instead of vanishing.
rm -rf "$VF397_FIX/enum"; mkdir -p "$VF397_FIX/enum/Core"
printf '# A\n' > "$VF397_FIX/enum/Core/A.md"
printf '# B\n' > "$VF397_FIX/enum/Core/B.md"
printf '# C\n' > "$VF397_FIX/enum/Core/C.md"
printf 'Completed\n\n- Core (A, B<CR>, C, D)\n' > "$VF397_FIX/enum/README.md"
inner_397 "$VF397_FIX/enum/README.md"
cd "$VF397_FIX/enum" || exit 1
expect 0 "validate-framework check_enum_completeness: runs" -- bash "$VF397_HARNESS" check_enum_completeness Core Core
expect_line_397 "validate-framework check_enum_completeness: the enumeration it quotes keeps its inner CR" \
  "fail${T397}README's Core enumeration lists 4 entries but Core/ holds 3 files${T397}A file was added to or dropped from Core/ without the README enumeration following it. Compare 'Core (A, B${CR397}, C, D)' against Core/*.md."

# changelog_fragment_check: the registered ids.
rm -rf "$VF397_FIX/frag"; mkdir -p "$VF397_FIX/frag/changelog.d"
printf '# Changelog Fragments\n' > "$VF397_FIX/frag/changelog.d/README.md"
printf '### Fixed\n\n- a fix\n' > "$VF397_FIX/frag/changelog.d/WU-T-12.md"
printf '### Fixed\n\n- another fix\n' > "$VF397_FIX/frag/changelog.d/WU-T-3.md"
printf 'work_units:\n  - id: WU-T-1<CR>2\n  - id: WU-T-3\n' > "$VF397_FIX/frag/inner.yml"
cp "$VF397_FIX/frag/inner.yml" "$VF397_FIX/frag/crlf.yml"
inner_397 "$VF397_FIX/frag/inner.yml"
crlf_397 "$VF397_FIX/frag/crlf.yml"
expect 0 "validate-framework changelog_fragment_check: runs" -- \
  bash "$VF397_HARNESS" changelog_fragment_check "$VF397_FIX/frag/changelog.d" "$VF397_FIX/frag/inner.yml" "$SCRIPTS/changelog-fragment.awk"
expect_line_397 "validate-framework changelog_fragment_check: an id registered with a CR inside does not register the fragment" \
  "fail${T397}$VF397_FIX/frag/changelog.d/WU-T-12.md names WU-T-12, which $VF397_FIX/frag/inner.yml does not register${T397}A fragment is the changelog entry of one registered Work Unit: register it, or rename the fragment to the Work Unit it belongs to."
expect_line_397 "validate-framework changelog_fragment_check: both fragments were evaluated" "total${T397}2"
expect 0 "validate-framework changelog_fragment_check: runs on a CRLF registry" -- \
  bash "$VF397_HARNESS" changelog_fragment_check "$VF397_FIX/frag/changelog.d" "$VF397_FIX/frag/crlf.yml" "$SCRIPTS/changelog-fragment.awk"
expect_same_397 "validate-framework changelog_fragment_check: ids on CRLF lines register both fragments" "total${T397}2"

# changelog_fragment_advisory: the Work Unit trailers of the Pull Request.
new_repo vf397-advisory
mkdir -p changelog.d
printf '### Fixed\n\n- a fix\n' > changelog.d/WU-T-12.md
printf '### Fixed\n\n- another fix\n' > changelog.d/WU-T-3.md
git add -A && git commit -q -m "fragments"
VF397_BASE="$(git rev-parse HEAD)"
printf 'feat: inner\n\nWork Unit: WU-T-1\r2\n' > "$WORK/vf397-msg1.txt"
printf 'feat: crlf\n\nWork Unit: WU-T-3\r\n' > "$WORK/vf397-msg2.txt"
git commit -q --allow-empty --cleanup=verbatim -F "$WORK/vf397-msg1.txt"
git commit -q --allow-empty --cleanup=verbatim -F "$WORK/vf397-msg2.txt"
expect 0 "validate-framework changelog_fragment_advisory: runs" -- \
  bash "$VF397_HARNESS" changelog_fragment_advisory changelog.d "$VF397_BASE" HEAD
expect_same_397 "validate-framework changelog_fragment_advisory: a trailer id with a CR inside has no fragment; a CRLF one has" \
  "WU-T-1${CR397}2"

# chain_diagram_drift (section 22), both operands; its CRLF cases are above.
awk '$0 == "      - employee: SRE Engineer" { print "      - employee: SRE Eng\rineer"; next } { print }' \
  "$CHAIN_FIX/base.yml" > "$CHAIN_FIX/cr397.yml"
expect 1 "validate-framework chain_diagram_drift: a Registry step with a CR inside its name is not the diagram's step" -- \
  bash "$CHAIN_HARNESS" "$CHAIN_FIX/base.md" "$CHAIN_FIX/cr397.yml"
expect_contains_397 "validate-framework chain_diagram_drift: the Registry step is quoted with its CR" \
  "records \"employee: SRE Eng${CR397}ineer\""
awk '$0 == "SRE Engineer" { print "SRE Eng\rineer"; next } { print }' \
  "$CHAIN_FIX/base.md" > "$CHAIN_FIX/cr397.md"
expect 1 "validate-framework chain_diagram_drift: a diagram step with a CR inside its name is not the Registry's step" -- \
  bash "$CHAIN_HARNESS" "$CHAIN_FIX/cr397.md" "$CHAIN_FIX/base.yml"
expect_contains_397 "validate-framework chain_diagram_drift: the diagram step is quoted with its CR" \
  "draws \"employee: SRE Eng${CR397}ineer\""

# --- validate-framework.sh: the sections that read inline, on a framework
# template written here with a CR inside one value per reader, rendered once
# with that CR and once CRLF. VERSION.md's own CRs are a third fixture: a CR
# inside its codename would change what the README and CLAUDE.md lines are
# compared with.
VF397_TPL="$WORK/vf397-template"
rm -rf "$VF397_TPL"
mkdir -p "$VF397_TPL"
cd "$VF397_TPL" || exit 1
mkdir -p Adapters/scripts Adapters/dockerfiles Core Employees/DevOps Employees/Documentation Registry Workflows
cat > Registry/employees.yml <<'EOF'
employees:
  - name: Platform Engineer
    file: Employees/DevOps/PLATFORM_ENGINEER.md
    category: DevOps
    tier: Standard Execution
  - name: Technical Writer
    file: Employees/Documentation/TECHNICAL_WRITER.md
    category: Documentation
    tier: Standard Execution
EOF
vf397_employee() { # <title> <mission heading>
  printf '# %s\n\n# %s\n\n# Responsibilities\n\n# Authority\n\n# Standards Applied\n\n- Standards First\n\n# Inputs\n\n# Process\n\n# Outputs\n\n# Definition of Done\n\n# Escalation Rules\n\n# Failure Modes\n\n# Metadata\n\nOwner: IA Engineering\n\nVersion: 0.0.1\n\nStatus: Draft\n\nDefault Complexity Tier: Standard Execution\n' "$1" "$2"
}
vf397_employee "Platform Engineer" "Mis<CR>sion" > Employees/DevOps/PLATFORM_ENGINEER.md
vf397_employee "Technical Writer" "Mission" > Employees/Documentation/TECHNICAL_WRITER.md
cat > Registry/chains.yml <<'EOF'
chains:

  - name: Probe Chain
    workflow: Workflows/PROBE.md
    steps:
      - employee: Platform Engineer
      - employee: Technical Writer
      - gate: Director

  - name: Other Chain
    workflow: Workflows/PRO<CR>BE.md
    steps:
      - employee: Platform Eng<CR>ineer
EOF
printf '# Agent Chains\n\n# Probe Chain\n\n# Other Chain\n\n# Unlisted Ch<CR>ain\n' > Core/AGENT_CHAINS.md
printf '# Probe Workflow\n\n## Step 1 — One\n\n## Step 2 — Two\n' > Workflows/PROBE.md
{
  printf '# Twelve Workflow\n'
  for n397 in 1 2 3 4 5 6 7 8 9 10 11 12; do printf '\n## Step %s — Step\n' "$n397"; done
} > Workflows/TWELVE.md
cat > Registry/workflows.yml <<'EOF'
workflows:
  - name: Probe
    file: Workflows/PROBE.md
    step_count: 2
  - name: Twelve
    file: Workflows/TWELVE.md
    step_count: 1<CR>2
  - name: Ghost
    file: Workflows/PRO<CR>BE.md
    step_count: 1
EOF
cat > Registry/work-units.yml <<'EOF'
work_units:
  - id: WU-T-1
    employee: Platform Engineer
  - id: WU-T-2
    employee: Technical Writer
  - id: WU-T-2
    employee: Technical Writer
  - id: WU-T-10
    employee: Platform Engineer
  - id: WU-T-1<CR>0
    employee: Platform Eng<CR>ineer
EOF
printf 'VALID_STACKS="node py<CR>thon"\n' > Adapters/scripts/setup-project-bootstrap.sh
printf 'FROM scratch\n' > Adapters/dockerfiles/node.Dockerfile
printf 'FROM scratch\n' > Adapters/dockerfiles/python.Dockerfile
printf '# Version\n\nCurrent Version\n\n**v9.9.9**\n\nCodename\n\n**Probe**\n\n## Next Milestone\n\n**Sequel**, targeting v9.9.10.\n' > VERSION.md
printf '# Probe Framework\n\n## Current Status\n\nv9.9.9 - Pro<CR>be\n\nCompleted\n\nPlanned\n\n- Seq<CR>uel, targeting v9.9.10\n\n---\n' > README.md
printf '# Probe Framework\n\n# Current Version\n\nv9.9.9 — Pr<CR>obe\n\nNext: **Seque<CR>l**, targeting v9.9.10.\n\n# Repository\n' > CLAUDE.md
VF397_TEXT=(Employees/DevOps/PLATFORM_ENGINEER.md Employees/Documentation/TECHNICAL_WRITER.md Registry/employees.yml
  Registry/chains.yml Core/AGENT_CHAINS.md Workflows/PROBE.md Workflows/TWELVE.md Registry/workflows.yml
  Registry/work-units.yml Adapters/scripts/setup-project-bootstrap.sh VERSION.md README.md CLAUDE.md)

# vf397_fixture <repository> <inner_397|crlf_397> — a repository holding the
# template, rendered, beside the validator under test.
vf397_fixture() {
  new_repo "$1"
  cp -R "$VF397_TPL/." .
  "$2" "${VF397_TEXT[@]}"
  cp "$VF" Adapters/scripts/validate-framework.sh
  VF397_CRS="$(cat "${VF397_TEXT[@]}" | tr -cd '\r' | wc -c | tr -d ' ')"
  VF397_LFS="$(cat "${VF397_TEXT[@]}" | tr -cd '\n' | wc -c | tr -d ' ')"
}

vf397_fixture vf397-sections inner_397
expect 0 "validate-framework sections: the fixture holds 13 CRs, each inside a line ($VF397_CRS CR, $VF397_LFS LF)" -- \
  test "$VF397_CRS" -eq 13
# Not a whole framework: most sections cannot evaluate, so the run exits 2.
expect 2 "validate-framework sections: the fixture run completes" -- bash Adapters/scripts/validate-framework.sh --verbose
expect_line_397 "validate-framework 6: an Employee heading with a CR inside is not the required section" \
  "   FAIL  Employees/DevOps/PLATFORM_ENGINEER.md is missing required sections: Mission"
expect_line_397 "validate-framework 13: a chain step naming an Employee with a CR inside is not that Employee" \
  "   FAIL  Registry/chains.yml names non-Employees: Platform Eng${VCR397}ineer; "
expect_line_397 "validate-framework 13: a chain workflow path with a CR inside is not the document" \
  "   FAIL  Registry/chains.yml references missing workflow documents: Workflows/PRO${VCR397}BE.md; "
expect_line_397 "validate-framework 13: a chain heading with a CR inside is not a chain" \
  "   ok    Registry/chains.yml covers every named chain (2 checked)"
expect_line_397 "validate-framework 14: a workflow path with a CR inside is not the document" \
  "   FAIL  Registry/workflows.yml references missing documents: Workflows/PRO${VCR397}BE.md; "
expect_line_397 "validate-framework 14: a step_count with a CR inside is not the number" \
  "   FAIL  Registry/workflows.yml says Workflows/TWELVE.md has 1${VCR397}2 steps; the document has 12"
expect_line_397 "validate-framework 14: a Work Unit id with a CR inside is malformed" \
  "   FAIL  Registry/work-units.yml has malformed IDs: WU-T-1${VCR397}0 "
expect_line_397 "validate-framework 14: WU-T-1<CR>0 is not a duplicate of WU-T-10" \
  "   FAIL  Registry/work-units.yml has duplicate IDs: WU-T-2 "
expect_line_397 "validate-framework 14: a Work Unit owner with a CR inside is not that Employee" \
  "   FAIL  Registry/work-units.yml credits non-Employees: Platform Eng${VCR397}ineer; "
expect_line_397 "validate-framework 17: a stack with a CR inside is not the stack" \
  "   FAIL  stack 'py${VCR397}thon' is in VALID_STACKS but Adapters/dockerfiles/py${VCR397}thon.Dockerfile is missing or empty"
expect_line_397 "validate-framework 18: a README version line with a CR inside is not VERSION.md's" \
  "   FAIL  README Current Status says 'v9.9.9 - Pro${VCR397}be' but VERSION.md declares 'v9.9.9 - Probe'"
expect_line_397 "validate-framework 18: a CLAUDE.md codename with a CR inside is not the codename" \
  "   FAIL  CLAUDE.md's Current Version section does not name 'v9.9.9 — Probe'"
expect_line_397 "validate-framework 21: a CLAUDE.md Next: line with a CR inside the milestone does not name it" \
  "   FAIL  CLAUDE.md's 'Next:' line does not name 'Sequel'"
expect_line_397 "validate-framework 21: a README Planned section with a CR inside the milestone does not name it" \
  "   FAIL  README's 'Planned' section does not name 'Sequel'"

# The same template CRLF, its <CR> deleted: every value now reads as written.
vf397_fixture vf397-sections-crlf crlf_397
expect 0 "validate-framework sections CRLF: every line of the fixture ends in CRLF ($VF397_CRS CR, $VF397_LFS LF)" -- \
  test "$VF397_LFS" -gt 0 -a "$VF397_CRS" = "$VF397_LFS"
expect 2 "validate-framework sections CRLF: the fixture run completes" -- bash Adapters/scripts/validate-framework.sh --verbose
expect_line_397 "validate-framework 6 CRLF: each Employee has every required section" \
  "   ok    PLATFORM_ENGINEER.md: all required sections present"
expect_line_397 "validate-framework 13 CRLF: every chain step names a roster Employee" \
  "   ok    every chain step names a real Employee or framework role (2 checked)"
expect_line_397 "validate-framework 13 CRLF: every chain workflow document exists" \
  "   ok    every chain's workflow document exists"
expect_line_397 "validate-framework 13 CRLF: the three chain headings are read, so the unlisted one is found" \
  "   FAIL  Core/AGENT_CHAINS.md defines 'Unlisted Chain' but Registry/chains.yml has no entry"
expect_line_397 "validate-framework 14 CRLF: every workflow path is a document" \
  "   ok    every workflow entry points at a real document (3 checked)"
expect_line_397 "validate-framework 14 CRLF: a step_count is the number" \
  "   ok    TWELVE.md: step_count 12 matches the document"
expect_line_397 "validate-framework 14 CRLF: every Work Unit id is well formed" \
  "   ok    every Work Unit ID matches WU-[project]-[number]"
expect_line_397 "validate-framework 14 CRLF: duplicates are still found" \
  "   FAIL  Registry/work-units.yml has duplicate IDs: WU-T-10 WU-T-2 "
expect_line_397 "validate-framework 14 CRLF: every Work Unit owner is a roster Employee" \
  "   ok    every Work Unit credits a real Employee"
expect_line_397 "validate-framework 17 CRLF: the last stack on the line is the stack" \
  "   ok    stack 'python' has a starter Dockerfile"
expect_line_397 "validate-framework 18 CRLF: the README version line is VERSION.md's" \
  "   ok    README Current Status names 'v9.9.9 - Probe', matching VERSION.md"
expect_line_397 "validate-framework 18 CRLF: CLAUDE.md names the version and the codename" \
  "   ok    CLAUDE.md Current Version names 'v9.9.9' and 'Probe', matching VERSION.md"
expect_line_397 "validate-framework 21 CRLF: CLAUDE.md's Next: line names the milestone" \
  "   ok    CLAUDE.md's 'Next:' line names 'Sequel', matching VERSION.md's Next Milestone"
expect_line_397 "validate-framework 21 CRLF: README's Planned section names the milestone" \
  "   ok    README's 'Planned' section names 'Sequel', matching VERSION.md's Next Milestone"

new_repo vf397-version
mkdir -p Adapters/scripts
cp "$VF" Adapters/scripts/validate-framework.sh
# vf397_version <codename token> <milestone token> — VERSION.md with those bold
# tokens, beside a README and a CLAUDE.md that name Probe and Sequel.
vf397_version() {
  printf '# Version\n\nCurrent Version\n\n**v9.9.9**\n\nCodename\n\n**%s**\n\n## Next Milestone\n\n**%s**, targeting v9.9.10.\n' "$1" "$2" > VERSION.md
  inner_397 VERSION.md
}
printf '# Probe Framework\n\n## Current Status\n\nv9.9.9 - Probe\n\nCompleted\n\nPlanned\n\n- Sequel, targeting v9.9.10\n\n---\n' > README.md
printf '# Probe Framework\n\n# Current Version\n\nv9.9.9 — Probe\n\nNext: **Sequel**, targeting v9.9.10.\n\n# Repository\n' > CLAUDE.md
vf397_version "Pro<CR>be" "Seq<CR>uel"
expect 2 "validate-framework VERSION.md: the fixture run completes" -- bash Adapters/scripts/validate-framework.sh --verbose
expect_line_397 "validate-framework 18: a VERSION.md codename with a CR inside its bold token keeps it" \
  "   FAIL  README Current Status says 'v9.9.9 - Probe' but VERSION.md declares 'v9.9.9 - Pro${VCR397}be'"
expect_line_397 "validate-framework 21: a VERSION.md Next Milestone with a CR inside its bold token keeps it" \
  "   FAIL  CLAUDE.md's 'Next:' line does not name 'Seq${VCR397}uel'"
# A CR just before the closing '**' is inside the line too: removing a CR at
# the end of the token, rather than none, would still read it as the
# codename. On every platform: the readers use read, because Git Bash's $(...)
# drops a CR before the final newline (QA R1 on PR #437).
vf397_version "Probe<CR>" "Sequel<CR>"
expect 2 "validate-framework VERSION.md, CR at the end of the token: the fixture run completes" -- \
  bash Adapters/scripts/validate-framework.sh --verbose
expect_line_397 "validate-framework 18: a codename token ending in a CR keeps it" \
  "   FAIL  README Current Status says 'v9.9.9 - Probe' but VERSION.md declares 'v9.9.9 - Probe${VCR397}'"
expect_line_397 "validate-framework 21: a milestone token ending in a CR keeps it" \
  "   FAIL  CLAUDE.md's 'Next:' line does not name 'Sequel${VCR397}'"

# --- validate-framework.sh: how a value it quotes is printed (SEC-IAENG-397-01).
# A value kept with a CR inside is printed with that CR shown, never raw: as
# the two characters \r on the terminal line, and as %0D in a workflow command
# (% as %25 and LF as %0A), so each annotation stays one command.
expect 0 "validate-framework annotate: runs" -- bash "$VF397_HARNESS" annotate warning "a%b${CR397}c
d"
expect_same_397 "validate-framework annotate: %, CR and LF in the data are %25, %0D and %0A" \
  "::warning::a%25b%0Dc%0Ad"
# End to end, under GitHub Actions and --verbose: a registry value with a CR
# inside, one with a %, a CR inside a value quoted in a failure's detail and in
# a passing line, and a Work Unit id with a CR inside read from a commit
# message of the Pull Request (the changelog fragment early warning).
new_repo vf397-annotate
mkdir -p Adapters/scripts Registry Core
cp "$VF" Adapters/scripts/validate-framework.sh
printf 'work_units:\n  - id: WU-T-1<CR>2\n    employee: Platform 100%% Engineer\n' > Registry/work-units.yml
printf '# Version\n\nCurrent Version\n\n**v9.9.9**\n\nCodename\n\n**Pro<CR>be**\n' > VERSION.md
printf '# Probe\n\n## Current Status\n\nv9.9.9 - Pro<CR>be\n\nCompleted\n\n- Core (A, B<CR>, C, D)\n' > README.md
printf '# A\n' > Core/A.md
printf '# B\n' > Core/B.md
printf '# C\n' > Core/C.md
inner_397 Registry/work-units.yml VERSION.md README.md
git add -A && git commit -q -m "fixture"
git update-ref refs/remotes/origin/main HEAD
printf 'feat: a change\n\nWork Unit: WU-T-1\r2\n' > "$WORK/vf397-annotate-msg.txt"
git commit -q --allow-empty --cleanup=verbatim -F "$WORK/vf397-annotate-msg.txt"
expect 2 "validate-framework under GitHub Actions: the fixture run completes" -- \
  env GITHUB_ACTIONS=true GITHUB_BASE_REF=main GITHUB_WORKSPACE="$PWD" bash Adapters/scripts/validate-framework.sh --verbose
expect_line_397 "validate-framework fail(): a CR inside a value quoted in the detail is shown as \\r" \
  "         A file was added to or dropped from Core/ without the README enumeration following it. Compare 'Core (A, B${VCR397}, C, D)' against Core/*.md."
expect_line_397 "validate-framework fail(): and is %0D in the detail part of its ::error:: line" \
  "::error::README's Core enumeration lists 4 entries but Core/ holds 3 files A file was added to or dropped from Core/ without the README enumeration following it. Compare 'Core (A, B%0D, C, D)' against Core/*.md."
expect_line_397 "validate-framework pass(): a CR inside a value a passing line quotes is shown as \\r" \
  "   ok    README Current Status names 'v9.9.9 - Pro${VCR397}be', matching VERSION.md"
expect_line_397 "validate-framework fail(): a CR inside a value is %0D in its one ::error:: line" \
  "::error::Registry/work-units.yml has malformed IDs: WU-T-1%0D2  Templates/WORK_UNIT.md defines the format as WU-[project]-[number]."
expect_line_397 "validate-framework fail(): a % inside a value is %25 in its ::error:: line" \
  "::error::Registry/work-units.yml credits non-Employees: Platform 100%25 Engineer;  A Work Unit's owner must be a real Employee, matching the 'Employee:' commit trailer the work landed under."
expect_line_397 "validate-framework fail(): the terminal line shows the CR as \\r" \
  "   FAIL  Registry/work-units.yml has malformed IDs: WU-T-1${VCR397}2 "
expect_line_397 "validate-framework fragment warning: a commit's Work Unit id with a CR inside is %0D in its one ::warning:: line" \
  "::warning::WU-T-1%0D2 has no changelog.d/WU-T-1%0D2.md and this Pull Request does not edit CHANGELOG.md. Add the fragment (changelog.d/README.md), or 'No changelog entry: <reason>'; release.sh check condition 5 blocks the release without one."
expect_line_397 "validate-framework fragment warning: its terminal line shows the CR as \\r" \
  "   note  WU-T-1${VCR397}2 has no changelog.d/WU-T-1${VCR397}2.md in this Pull Request"
TOTAL=$((TOTAL + 1))
case "$LAST_OUTPUT" in
  *"$CR397"*)
    printf '   FAIL validate-framework under GitHub Actions: no carriage return reaches the output raw\n'
    show_397 "$LAST_OUTPUT"
    FAILED=$((FAILED + 1)) ;;
  *) [ -n "$VERBOSE" ] && printf '   ok   validate-framework under GitHub Actions: no carriage return reaches the output raw\n' ;;
esac

# A printed value with a line break stays on one line: the terminal lines show
# an LF as \n, as they show a CR as \r. The validator's own pass() and fail(),
# extracted, in plain mode (0) and --verbose (1), with no annotation.
LF397=$'\n'
VLF397='\n'
VF397_PRINT="$WORK/vf397-print.sh"
{
  cat <<'PRINT'
set -uo pipefail
CHECKS=0
FAILURES=0
VERBOSE="$1"
shift
PRINT
  for fn397 in show annotate pass fail; do
    sed -n "/^$fn397() {/,/^}/p" "$VF"
  done
  cat <<'PRINT'
"$@"
PRINT
} > "$VF397_PRINT"
expect 0 "validate-framework fail(), plain: runs" -- env GITHUB_ACTIONS= bash "$VF397_PRINT" 0 fail "first${LF397}second"
expect_same_397 "validate-framework fail(), plain: a printed value with a line break stays on one line" \
  "   FAIL  first${VLF397}second"
expect 0 "validate-framework fail(), plain, with a detail: runs" -- \
  env GITHUB_ACTIONS= bash "$VF397_PRINT" 0 fail "a${LF397}b" "c${LF397}d"
expect_same_397 "validate-framework fail(), plain: the message and the detail stay on one line each" \
  "   FAIL  a${VLF397}b${LF397}         c${VLF397}d"
expect 0 "validate-framework fail(), --verbose: runs" -- env GITHUB_ACTIONS= bash "$VF397_PRINT" 1 fail "first${LF397}second"
expect_same_397 "validate-framework fail(), --verbose: a printed value with a line break stays on one line" \
  "   FAIL  first${VLF397}second"
expect 0 "validate-framework pass(), --verbose: runs" -- env GITHUB_ACTIONS= bash "$VF397_PRINT" 1 pass "first${LF397}second"
expect_same_397 "validate-framework pass(), --verbose: a printed value with a line break stays on one line" \
  "   ok    first${VLF397}second"
expect 0 "validate-framework pass(), plain: runs" -- env GITHUB_ACTIONS= bash "$VF397_PRINT" 0 pass "first${LF397}second"
expect_same_397 "validate-framework pass(), plain: prints no line at all" ""

# --- usage-dashboard.sh: the five registry readers and the prices, from one
# template rendered with a CR inside one value each, then CRLF. The JSON in
# the page writes a CR as the two characters \r.
U397_TPL="$WORK/usage-397-template"
rm -rf "$U397_TPL"
mkdir -p "$U397_TPL/Registry" "$U397_TPL/.ia-engineering/Registry"
cat > "$U397_TPL/Registry/employees.yml" <<'EOF'
employees:
  - name: DevOps Engineer
    category: DevOps
  - name: Scrum Mas<CR>ter
    category: Management
  - name: Observability Engineer
    category: DevOps
EOF
cat > "$U397_TPL/.ia-engineering/Registry/employees.yml" <<'EOF'
employees:
  - name: Domain Exp<CR>ert
    category: Domain
EOF
cat > "$U397_TPL/Registry/chains.yml" <<'EOF'
chains:

  - name: Probe Chain
    steps:
      - employee: DevOps Engineer
        when: Always
      - employee: DevOps Eng<CR>ineer
EOF
cat > "$U397_TPL/Registry/work-units.yml" <<'EOF'
work_units:
  - id: WU-T-1
    employee: DevOps Engineer
    title: one
  - id: WU-T-2
    employee: DevOps Eng<CR>ineer
    title: two
EOF
printf '# Probe Project\n\n## Active Employees\n\n- DevOps Engineer\n- Observability Eng<CR>ineer\n' > "$U397_TPL/CLAUDE.md"
printf 'claude-test-1\t1000<CR>000\t2000000\t3000000\t4000000\n' > "$U397_TPL/prices.tsv"
U397_TEXT=(Registry/employees.yml .ia-engineering/Registry/employees.yml Registry/chains.yml Registry/work-units.yml
  CLAUDE.md prices.tsv)
new_repo usage-397
commit_with "feat: one" "Work Unit: WU-T-1" "" "Employee: DevOps Engineer" \
  "Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
# u397_render <inner_397|crlf_397> — the template rendered into the project.
u397_render() {
  cp -R "$U397_TPL/." .
  "$1" "${U397_TEXT[@]}"
}
UPAGE397="$WORK/usage-397-out/inner.html"
u397_render inner_397
expect 0 "dashboard: builds the page from registries with a CR inside one value each" -- \
  bash "$DASH" --project-dir "$PWD" --out "$UPAGE397" --transcripts-dir "$UT" --prices prices.tsv
expect_has_397 "dashboard: a framework roster name with a CR inside keeps it" "$UPAGE397" \
  '"name":"Scrum Mas\rter","roster":"framework"'
expect_has_397 "dashboard: a project roster name with a CR inside keeps it" "$UPAGE397" \
  '"name":"Domain Exp\rert","roster":"project"'
expect_has_397 "dashboard: a chain step with a CR inside its name is not the Employee" "$UPAGE397" \
  '{"n":2,"kind":"employee","name":"DevOps Eng\rineer","conditional":false,'
expect_has_397 "dashboard: a Work Unit owner with a CR inside is not the Employee" "$UPAGE397" \
  '"name":"DevOps Engineer","roster":"framework","dispatches":1,"commits_range":1,"commits_all":1,"work_units":1,'
expect_has_397 "dashboard: a CLAUDE.md Active Employees bullet with a CR inside is not a roster name" "$UPAGE397" \
  'CLAUDE.md, Active Employees (1 roster Employees)'
expect_has_397 "dashboard: a price with a CR inside is not a number, so input tokens cost nothing" "$UPAGE397" \
  ">\$4140<"
UPAGE397="$WORK/usage-397-out/crlf.html"
u397_render crlf_397
expect 0 "dashboard: builds the page from CRLF registries" -- \
  bash "$DASH" --project-dir "$PWD" --out "$UPAGE397" --transcripts-dir "$UT" --prices prices.tsv
expect_has_397 "dashboard CRLF: a framework roster name loses its line-ending CR" "$UPAGE397" \
  '"name":"Scrum Master","roster":"framework"'
expect_has_397 "dashboard CRLF: a project roster name loses its line-ending CR" "$UPAGE397" \
  '"name":"Domain Expert","roster":"project"'
expect_has_397 "dashboard CRLF: a 'when: Always' step is not conditional" "$UPAGE397" \
  '{"n":1,"kind":"employee","name":"DevOps Engineer","conditional":false,'
expect_has_397 "dashboard CRLF: both Work Units are the Employee's" "$UPAGE397" \
  '"name":"DevOps Engineer","roster":"framework","dispatches":1,"commits_range":1,"commits_all":1,"work_units":2,'
expect_has_397 "dashboard CRLF: both Active Employees bullets are roster names" "$UPAGE397" \
  'CLAUDE.md, Active Employees (2 roster Employees)'
expect_has_397 "dashboard CRLF: every price is a number" "$UPAGE397" \
  ">\$4245<"

# --- install-hooks.sh: what a run prints, and the statusLine settings.local.json sets.
adopter_353 hk-397
HK_397="./ia-engineering/Adapters/ai-runtimes/claude-code/install-hooks.sh"
bash "$HK_397" >/dev/null 2>&1
commit_353 "chore(adopt): install the runtime hooks"
jq '.hooks.PreToolUse += [{"matcher": "Bash", "hooks": [{"type": "command", "command": "echo hooks/block-escape-hatches.sh\rX"}]}]
    | .statusLine.command = "my\rstatus.sh"' .claude/settings.json | sed $'s/\r$//' > settings.tmp \
  && mv settings.tmp .claude/settings.json
expect 0 "install-hooks: a run merges settings holding a near miss and a statusLine with a CR inside" -- bash "$HK_397"
expect_line_397 "install-hooks: a CR inside a near-miss command reaches the terminal as a space, never removed" \
  "    PreToolUse [Bash]: echo hooks/block-escape-hatches.sh X"
expect_line_397 "install-hooks: a CR inside the project statusLine it chains is shown as a space, never removed" \
  "    added:   statusLine: context-statusline.sh, chaining the project statusLine my status.sh"
git checkout -q -- .claude/settings.json
printf '{"statusLine": {"type": "command", "command": "bash x/hooks/context-statu\\rsline.sh"}}\n' > .claude/settings.local.json
expect 0 "install-hooks --check: a settings.local.json statusLine is read" -- bash "$HK_397" --check
expect_output "statusline${T397}shadowed${T397}.claude/settings.local.json${T397}bash x/hooks/context-statu sline.sh: Claude Code runs this one instead of the project statusLine"
rm .claude/settings.local.json

# --------- generate-agents.sh: an Employee in a worktree (WU-IAENG-430) ------
#
# Issue #449. An Employee that Claude Code dispatches with `isolation: worktree`
# works in a linked git worktree, where an adopter's framework submodule is not
# initialised: ia-engineering/ is empty. The generated agents named every
# framework file by its path from the framework root (Core/AGENT_CONDUCT.md),
# which resolves from no directory of an adopter. On develop 75765ba: 741
# framework paths named by 42 agents, 741 unresolved from the worktree, so the
# Code Reviewer and QA reviewed without the Standards they apply.
#
# The fixture framework carries the whole document tree, not only Adapters/
# and Registry/ as fw-353 does: these cases open every file an agent names.

section "generate-agents.sh — an Employee in a linked worktree reads the framework (WU-IAENG-430, #449)"

new_repo fw-430
for d430 in Core Standards Templates Workflows Employees Registry Adapters Governance; do
  cp -R "$SCRIPTS/../../$d430" "./$d430"
done
cp "$SCRIPTS/../../.gitattributes" ./.gitattributes
git add -A && git commit -q -m "framework fixture"
FW_430="$PWD"
ROSTER_N_430="$(grep -cE '^  - name: ' Registry/employees.yml)"

# The markdown backtick around a path, held in a variable so each pattern that
# names one is double-quoted: written inside single quotes, shellcheck reads it
# as an unexpanded command substitution (SC2016), as validate-framework.sh
# notes for its own REF_PATTERN.
BT_430='`'

# root_430 <agent> — the framework root an agent tells its Employee to read
# from, as the agent itself states it, or empty when it states none.
root_430() { sed -n "s/^Framework root: ${BT_430}\(.*\)${BT_430}\$/\1/p" "$1" | head -n 1; }

# unresolved_430 <agent> — from the working directory, every framework path
# the agent names, read the way the agent tells its Employee to read it: under
# the root it states, with an ia-engineering/ prefix dropped, or under the
# working directory when it states none. Prints each path that does not exist.
FWPATH_RE_430='(ia-engineering/)?(Core|Standards|Templates|Workflows|Registry|Employees|Governance|Adapters)/[A-Za-z0-9_./-]*'
unresolved_430() {
  local root p
  root="$(root_430 "$1")"
  [ -n "$root" ] || root="."
  grep -oE -- "$FWPATH_RE_430" "$1" | while IFS= read -r p; do
    p="${p%.}"; p="${p%,}"; p="${p#ia-engineering/}"
    [ -e "$root/$p" ] || printf '%s: %s/%s\n' "${1##*/}" "$root" "$p"
  done
}

# The adopter as README documents it: the framework a submodule at
# ia-engineering/, the agents generated from the main checkout, then a linked
# worktree as Claude Code creates one for an Employee. The runtime reads a
# worktree subagent's definition from the main checkout's .claude/agents/.
#
# Its directory name holds a space, an accented letter and two CJK characters,
# as a real user's folder does (C:/Users/<prénom>/..., Développement/). Under
# the C locale cygpath wrote é as the byte \351 and cut the path off at 日本,
# so every root named a directory that does not exist (Code Reviewer F1 on
# PR #456). On Linux and macOS, where there is no cygpath, these are the same
# checks on a path with the same bytes.
ADOPTER_430="adopter-430 é日本"
MOVED_430="adopter-430-moved é日本"
new_repo "$ADOPTER_430"
git -c protocol.file.allow=always submodule add -q "$FW_430" ia-engineering >/dev/null 2>&1
git commit -q -m "chore(adopt): add the framework submodule"
MAIN_430="$PWD"
expect 0 "adopter: the agents are generated from the main checkout" -- \
  bash ./ia-engineering/Adapters/ai-runtimes/generate-agents.sh
GEN_OUT_430="$LAST_OUTPUT"
git worktree add -q "$WORK/adopter-430-wt" -b feature/wt-430 >/dev/null 2>&1
cd "$WORK/adopter-430-wt" || exit 1

# The premise. Initialised, the cases below would pass for a reason that is
# not the fix.
TOTAL=$((TOTAL + 1))
if [ -d ia-engineering ] && [ -z "$(ls -A ia-engineering)" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   the linked worktree has an empty ia-engineering/ (the premise)\n'
else
  printf '   FAIL the linked worktree ia-engineering/ is missing or not empty: the cases test nothing\n'
  FAILED=$((FAILED + 1))
fi

# The acceptance case. Fails if one framework path any generated agent names
# does not resolve from the worktree. Counted against the roster and with at
# least one path per agent, so an empty or pathless output cannot pass.
AGENTS_430=0
PATHLESS_430=0
UNRES_430=""
for a430 in "$MAIN_430"/.claude/agents/*.md; do
  [ -f "$a430" ] || continue
  AGENTS_430=$((AGENTS_430 + 1))
  grep -qE -- "$FWPATH_RE_430" "$a430" || PATHLESS_430=$((PATHLESS_430 + 1))
  # $(...) drops the last newline: put it back, or one agent's last line and
  # the next one's first are counted as one.
  u430="$(unresolved_430 "$a430")"
  [ -n "$u430" ] && UNRES_430="$UNRES_430$u430"$'\n'
done
TOTAL=$((TOTAL + 1))
if [ "$AGENTS_430" -eq "$ROSTER_N_430" ] && [ "$PATHLESS_430" -eq 0 ] && [ -z "$UNRES_430" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   worktree: every framework path of all %s agents resolves\n' "$AGENTS_430"
else
  printf '   FAIL worktree: %s agents for %s roster Employees, %s naming no framework path, %s path(s) unresolved\n' \
    "$AGENTS_430" "$ROSTER_N_430" "$PATHLESS_430" "$(printf '%s' "$UNRES_430" | grep -c .)"
  printf '%s\n' "$UNRES_430" | head -n 5 | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
fi

# The root named is the main checkout's framework, by identity: the one git
# runs the hooks from (WU-IAENG-414), never a path inside this worktree.
BADROOT_430=""
for a430 in "$MAIN_430"/.claude/agents/*.md; do
  r430="$(root_430 "$a430")"
  if [ -z "$r430" ] || ! [ "$r430" -ef "$MAIN_430/ia-engineering" ]; then
    BADROOT_430="$BADROOT_430 ${a430##*/}=${r430:-none}"
  fi
done
TOTAL=$((TOTAL + 1))
if [ -z "$BADROOT_430" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   every agent names the main checkout framework as its root\n'
else
  printf '   FAIL agents naming no root or another one:%s\n' "$(printf '%s' "$BADROOT_430" | cut -c1-300)"
  FAILED=$((FAILED + 1))
fi

# Written as the runtime's file tools open it. Under Git Bash, pwd says /c/...
# or /tmp/..., spellings only MSYS reads; a Windows path has a drive letter.
ROOT_430="$(root_430 "$MAIN_430/.claude/agents/devops-engineer.md")"
TOTAL=$((TOTAL + 1))
if command -v cygpath >/dev/null 2>&1; then NATIVE_RE_430='^[A-Za-z]:/'; else NATIVE_RE_430='^/'; fi
if grep -qE -- "$NATIVE_RE_430" <<< "$ROOT_430"; then
  [ -n "$VERBOSE" ] && printf '   ok   the root is a native absolute path: %s\n' "$ROOT_430"
else
  printf '   FAIL the root %s is not a native absolute path (%s)\n' "${ROOT_430:-<none>}" "$NATIVE_RE_430"
  FAILED=$((FAILED + 1))
fi
LAST_OUTPUT="$GEN_OUT_430"
expect_output "  framework root, named in every agent: $ROOT_430"

# The framework repository's own agents are unchanged: no section, no root,
# and --check stays green there. Whether a project is the framework is a
# question of identity, not of roster, so this copy of the fixture keeps two
# Employees: each full pass costs minutes on a loaded Windows machine.
mkdir -p "$WORK/fw-430-self"
cp -R "$FW_430/Adapters" "$FW_430/Employees" "$FW_430/Registry" "$WORK/fw-430-self/"
# The brief template holds the one-suite rule every agent states (WU-IAENG-453).
mkdir -p "$WORK/fw-430-self/Templates"
cp "$FW_430/Templates/EMPLOYEE_BRIEF.md" "$WORK/fw-430-self/Templates/"
awk '/^  - name: /{ n++ } n <= 2' "$FW_430/Registry/employees.yml" > "$WORK/fw-430-self/Registry/employees.yml"
cd "$WORK/fw-430-self" || exit 1
expect 0 "framework: the agents are generated" -- bash Adapters/ai-runtimes/generate-agents.sh
expect_no_output "framework root, named in every agent" "framework: the summary names no framework root"
TOTAL=$((TOTAL + 1))
if [ "$(find .claude/agents -name '*.md' | grep -c .)" -eq 2 ] \
  && ! grep -lE '^## Where the Framework Is$|^Framework root: ' .claude/agents/*.md >/dev/null 2>&1; then
  [ -n "$VERBOSE" ] && printf '   ok   framework: its own agents carry no framework location section\n'
else
  printf '   FAIL framework: its own agents carry a framework location section, or were not written\n'
  FAILED=$((FAILED + 1))
fi
expect 0 "framework: --check stays green" -- bash Adapters/ai-runtimes/generate-agents.sh --check

# ...and byte for byte where the section would go. On 75765ba the header's
# last line is followed by one blank line and the first Employee section,
# "## Mission". A generator that prints even an empty section there adds a
# line to every framework agent, which the checks above do not see, and every
# framework clone's --check then blames Employees/ (Code Reviewer F3).
LAYOUT_BAD_430=""
for a430 in .claude/agents/*.md; do
  awk -v hdr="trailer, and the commit-msg hook validates that name against the roster." '
    $0 == hdr && !at { at = NR; next }
    at && NR == at + 1 { l1 = $0 }
    at && NR == at + 2 { l2 = $0; exit }
    END { exit (at && l1 == "" && l2 == "## Mission") ? 0 : 1 }
  ' "$a430" || LAYOUT_BAD_430="$LAYOUT_BAD_430 ${a430##*/}"
done
TOTAL=$((TOTAL + 1))
if [ -z "$LAYOUT_BAD_430" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   framework: the header is followed by one blank line and ## Mission, as on 75765ba\n'
else
  printf '   FAIL framework: the lines after the header changed in:%s\n' "$LAYOUT_BAD_430"
  FAILED=$((FAILED + 1))
fi

# The framework outside the project: --project names a directory that does not
# contain it. The walk up from the framework reaches the filesystem root and
# must stop there; with that stop deleted it never ends (Code Reviewer F2), so
# the run is bounded. The agents name the framework itself, in the outside
# wording, with no prefix to drop.
mkdir -p "$WORK/outside-430"
expect 0 "outside: the generator terminates within 120 s and writes the agents" -- \
  timeout 120 bash Adapters/ai-runtimes/generate-agents.sh --project "$WORK/outside-430"
OUT_AGENT_430="$(find "$WORK/outside-430/.claude/agents" -name '*.md' 2>/dev/null | head -n 1)"
OUT_ROOT_430="$(root_430 "${OUT_AGENT_430:-/dev/null}")"
TOTAL=$((TOTAL + 1))
if [ -n "$OUT_ROOT_430" ] && [ "$OUT_ROOT_430" -ef "$WORK/fw-430-self" ] \
  && grep -qxF "This project uses IA Engineering from outside its own tree. Read every" "$OUT_AGENT_430" \
  && ! grep -qF "This project imports IA Engineering at" "$OUT_AGENT_430"; then
  [ -n "$VERBOSE" ] && printf '   ok   outside: the root is the framework, in the outside wording\n'
else
  printf '   FAIL outside: root %s, or not the outside wording, in %s\n' "${OUT_ROOT_430:-<none>}" "${OUT_AGENT_430:-<no agent>}"
  FAILED=$((FAILED + 1))
fi

# A root that would not name the framework is refused and nothing is written
# (F1). A cygpath first on PATH that answers with another directory stands in
# for the C-locale conversion that wrote D\351veloppement; it works the same on
# a platform with no cygpath of its own.
mkdir -p "$WORK/fakebin-430" "$WORK/refuse-430"
printf '#!/bin/sh\necho /nonexistent-430/ia-engineering\n' > "$WORK/fakebin-430/cygpath"
chmod +x "$WORK/fakebin-430/cygpath"
expect 2 "a framework root that names another directory is refused" -- \
  env PATH="$WORK/fakebin-430:$PATH" bash Adapters/ai-runtimes/generate-agents.sh --project "$WORK/refuse-430"
expect_output "generate-agents.sh: cannot write the framework root as a path that names it."
TOTAL=$((TOTAL + 1))
if [ -e "$WORK/refuse-430/.claude/agents" ]; then
  printf '   FAIL a refused framework root still wrote agents\n'
  FAILED=$((FAILED + 1))
else
  [ -n "$VERBOSE" ] && printf '   ok   a refused framework root writes no agent\n'
fi

# --check after the project moves: every agent names the old root. A
# Strategic tier now mapped to another model makes the Strategic agents
# differ in their mapping too. Neither is blamed on Employees/. The command is
# the remedy the section prints, run as printed from the main checkout: a
# wrong path of the framework inside the project fails it with 127. The
# expected new root is the validated old one with the move applied.
cd "$MAIN_430" || exit 1
REGEN_430="$(sed -n "s/^${BT_430}\(\.\/[^${BT_430}]*generate-agents\.sh\)${BT_430}\.\$/\1/p" .claude/agents/devops-engineer.md | head -n 1)"
cd "$WORK" || exit 1
mv "$ADOPTER_430" "$MOVED_430"
cd "$WORK/$MOVED_430" || exit 1
mkdir -p .ia-engineering
printf 'map=strategic=b-model\n' > .ia-engineering/tier-map
MOVED_ROOT_430="${ROOT_430%"/$ADOPTER_430/ia-engineering"}/$MOVED_430/ia-engineering"
expect 1 "--check after a move, run as the section prints it: every agent is stale" -- \
  bash "${REGEN_430:-<no command printed>}" --check
expect_output "Result: 0 current, $ROSTER_N_430 stale or missing"
expect_output "devops-engineer.md (framework location only: on disk $ROOT_430; resolved $MOVED_ROOT_430)"
expect_output "software-architect.md (mapping and framework location: on disk opus, effort: high, root $ROOT_430; resolved b-model, effort: high, root $MOVED_ROOT_430)"
expect_output "  $ROSTER_N_430 name a framework root other than this one ($MOVED_ROOT_430):"
expect_no_output "out of date with Employees/" "--check: a framework root difference is not blamed on Employees/"

section "Every clone has its Employees, current, or is told (WU-IAENG-434, #411, #412, #418)"

# pass_434 / fail_434 <label> [detail] — one check, counted.
pass_434() { TOTAL=$((TOTAL + 1)); [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$1"; return 0; }
fail_434() {
  TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
  printf '   FAIL %s\n' "$1"
  [ -z "${2:-}" ] || printf '%s\n' "$2" | sed 's/^/        | /'
  return 0
}
T434=$'\t'
BT434='`'
# The bench's paths. The adopter's directory name holds a space, an accented
# letter and two CJK characters, as a real user's folder does
# (C:/Users/<prénom>/...).
FW_434="$WORK/fw-434"
AD_NAME_434="adopter-434 é日本"
AD_434="$WORK/$AD_NAME_434"
COPY_434="$WORK/adopter-434-copy é日本"
G_434=./ia-engineering/Adapters/ai-runtimes/generate-agents.sh
REGEN_CMD_434="./ia-engineering/Adapters/ai-runtimes/generate-agents.sh --target claude-code"
# ss_434 <project> — session-start.sh's output in LAST_OUTPUT, run as Claude
# Code runs it, with the drift check out of the way: a
# `timeout` first on PATH that runs nothing (the drift check has its own bench,
# hooks/tests/drift.sh), and the user cache inside the test directory.
ss_434() {
  LAST_OUTPUT="$(cd "$1" && env CLAUDE_PROJECT_DIR="$1" XDG_CACHE_HOME="$WORK/cache-434" \
    PATH="$WORK/notimeout-434:$PATH" bash ./ia-engineering/Adapters/ai-runtimes/claude-code/hooks/session-start.sh </dev/null 2>&1)"
}
# regen_line — the command printed after "Regenerate" by the last --check run.
regen_line() { sed -n '/^  Regenerate/{n;s/^    //;p;}' <<< "$LAST_OUTPUT" | head -n 1; }
# root_434 <agent> — the framework root an agent names, or nothing.
root_434() { sed -n "s/^Framework root: ${BT434}\(.*\)${BT434}\$/\1/p" "$1" | head -n 1; }

# --- the bench -----------------------------------------------------------------
# The framework fixture, with a roster of three Employees, two at Strategic
# Judgment and one at Standard Execution: a 42-Employee generation costs
# minutes on a loaded Windows machine, and every case below generates. Then the
# adopter, as README documents it: the framework a submodule at ia-engineering/.
new_repo fw-434
for d434 in Core Standards Templates Workflows Employees Registry Adapters Governance; do
  cp -R "$SCRIPTS/../../$d434" "./$d434"
done
cp "$SCRIPTS/../../.gitattributes" ./.gitattributes
awk '/^  - name: /{ seen = 1; keep = ($0 ~ /^  - name: (Software Architect|Solution Architect|DevOps Engineer)$/) } !seen || keep' \
  "$SCRIPTS/../../Registry/employees.yml" > Registry/employees.yml
git add -A && git commit -q -m "framework fixture, three Employees"
if [ "$(grep -cE '^  - name: ' Registry/employees.yml)" -eq 3 ]; then
  pass_434 "bench: the fixture roster has three Employees"
else
  fail_434 "bench: the fixture roster has three Employees" "$(grep -E '^  - name: ' Registry/employees.yml)"
fi
new_repo "$AD_NAME_434"
git -c protocol.file.allow=always submodule add -q "$FW_434" ia-engineering >/dev/null 2>&1
git commit -q -m "chore(adopt): add the framework submodule"
mkdir -p "$WORK/notimeout-434"
printf '#!/bin/sh\nexit 0\n' > "$WORK/notimeout-434/timeout"
chmod +x "$WORK/notimeout-434/timeout"

# --- #418: a relative --project or --roster is read from where it was run ----
cd "$AD_434" || exit 1
mkdir -p .ia-engineering sub-434
printf 'map=standard=adopter-model\n' > .ia-engineering/tier-map
expect 0 "#418: --project . from the adopter root resolves the mapping" -- bash "$G_434" --project . --print-tier-map
expect_line "# mapping: file ($AD_434/.ia-engineering/tier-map)"
expect 0 "#418: --project . --dry-run" -- bash "$G_434" --project . --dry-run
expect_line "  project: $AD_434"
expect_line "  output:  $AD_434/.claude/agents"
expect 0 "#418: --project sub-434 --dry-run" -- bash "$G_434" --project sub-434 --dry-run
expect_line "  project: $AD_434/sub-434"
mkdir -p roster-434
printf '%s\n' "# Mission" "" "The Probe Lead tests names." > roster-434/PROBE.md
printf '%s\n' "employees:" "  - name: Probe Lead" "    file: roster-434/PROBE.md" \
  "    category: Testing" "    tier: Standard Execution" > roster-434/extra.yml
expect 0 "#418: a relative --roster is read from the directory it was run from" -- \
  bash "$G_434" --roster roster-434/extra.yml --dry-run
expect_output "  project roster: $AD_434/roster-434/extra.yml (1 Domain Employee(s))"
LAST_OUTPUT="$(cd "$AD_434" && env -u CLAUDE_PROJECT_DIR XDG_CACHE_HOME="$WORK/cache-434" \
  PATH="$WORK/notimeout-434:$PATH" bash ./ia-engineering/Adapters/ai-runtimes/claude-code/hooks/session-start.sh </dev/null 2>&1)"
expect_output "Tier map in force — mapping: file ("
expect_output "map=strategic=opus,standard=adopter-model,"
# The new options refuse what they do not take (Code Reviewer, PR #467).
expect 2 "--format takes text or tsv only" -- bash "$G_434" --check --format xml
expect_output "Argument error: --format takes text or tsv."
expect 2 "--quick without --check is refused" -- bash "$G_434" --quick
expect_output "Argument error: --quick and --format qualify --check, which was not given."
expect 2 "--format without --check is refused" -- bash "$G_434" --format tsv
expect_output "Argument error: --quick and --format qualify --check, which was not given."

# --- the quick check, and session start, in a fresh clone (no agent) --------
cd "$AD_434" || exit 1
expect 1 "quick: no agent generated, each one missing" -- bash "$G_434" --check --quick --format tsv
expect_output "# generate-agents.sh --check --quick: 3 to act on. 3 agent(s): 0 present, 3 missing, 0 stale."
expect_line "agent${T434}missing${T434}.claude/agents/devops-engineer.md${T434}"
expect_line "# regenerate: $REGEN_CMD_434"
ss_434 "$AD_434"
expect_line "IA Engineering agents: 3 of 3 roster Employees have no agent in .claude/agents/ (software-architect, solution-architect, devops-engineer). Agents are generated in each clone and never committed. Regenerate them before dispatching any Employee: $REGEN_CMD_434"
# Claude Code loads an agents directory created after the session started only
# in a new session: said, with the stop rule (Prompt Engineer, PR #467).
expect_line "  .claude/agents/ did not exist when this session started, so Claude Code loads the agents only in a new session: run the command, then ask the Director to restart the session. Until a named Employee can be dispatched, dispatch none, and never a generic agent in its place (Core/MAIN_AGENT_CONDUCT.md, Dispatch Discipline). If the command fails, stop and report it to the Director."
SS_CMD_434="$(sed -n 's/.*Regenerate them before dispatching any Employee: //p' <<< "$LAST_OUTPUT" | head -n 1)"
expect 0 "session start: the command it prints runs as printed from the project root" -- eval "$SS_CMD_434"
if [ "$(find .claude/agents -name '*.md' 2>/dev/null | grep -c .)" -eq 3 ]; then
  pass_434 "... and writes one agent per roster Employee"
else
  fail_434 "... and writes one agent per roster Employee" "$(ls -la .claude/agents 2>&1)"
fi
expect 0 "quick: every agent present and naming this framework" -- bash "$G_434" --check --quick --format tsv
expect_output "# generate-agents.sh --check --quick: 0 to act on. 3 agent(s): 3 present, 0 missing, 0 stale."
expect_no_output "# regenerate:" "quick: nothing to act on, no command printed"
TOTAL=$((TOTAL + 1))
if [ -z "$(printf '%s\n' "$LAST_OUTPUT" | awk -F'\t' '!/^#/ && NF && NF != 4')" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   quick: every tsv record has four fields\n'
else
  printf '   FAIL quick: a tsv record without four fields\n'; FAILED=$((FAILED + 1))
fi
ss_434 "$AD_434"
expect_no_output "IA Engineering agents" "session start: every agent present and naming this framework, not one line"

# --- the identity check: a root that exists is not trusted for existing -----
# A copy of the project: its agents name the ORIGINAL's framework, which is
# still there. Only identity tells it is not this project's.
ROOT_434="$(root_434 "$AD_434/.claude/agents/devops-engineer.md")"
cd "$WORK" || exit 1
cp -R "$AD_NAME_434" "$COPY_434"
cd "$COPY_434" || exit 1
TOTAL=$((TOTAL + 1))
if [ -d "$ROOT_434" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   the premise: the root the copied agents name exists\n'
else
  printf '   FAIL the premise: the root the copied agents name (%s) does not exist\n' "$ROOT_434"; FAILED=$((FAILED + 1))
fi
expect 1 "quick: in a copy, the agents name the original's framework, which exists: stale" -- \
  bash "$G_434" --check --quick --format tsv
expect_output "3 to act on. 3 agent(s): 0 present, 0 missing, 3 stale."
expect_output "${T434}its framework root $ROOT_434 is not this project's framework: the project moved, or it was generated in another clone"
ss_434 "$COPY_434"
expect_output "IA Engineering agents: 3 of 3 agents are stale (software-architect, solution-architect, devops-engineer): the framework root each one names is not this project's framework"
expect_output "Regenerate them before dispatching any Employee: $REGEN_CMD_434"
# The stop rule, in every case (Prompt Engineer, PR #467); no restart clause,
# since .claude/agents/ existed when the session started. A stale agent may
# mean a moved project, whose core.hooksPath still names the old path, so no
# git hook runs until install.sh rewrites it (QA-467-02, #470).
expect_line "  If the project moved, also re-run ./ia-engineering/Adapters/scripts/install.sh: core.hooksPath still names the old path, so no git hook runs. Until a named Employee can be dispatched, dispatch none, and never a generic agent in its place (Core/MAIN_AGENT_CONDUCT.md, Dispatch Discipline). If the command fails, stop and report it to the Director."
expect_no_output "did not exist when this session started" "session start: no restart clause when .claude/agents/ existed at session start"
expect 0 "the copy regenerates its own" -- bash "$G_434"
expect 0 "quick: the copy's agents now name the copy's framework" -- bash "$G_434" --check --quick --format tsv

# Each other root an agent can name, one agent at a time.
A_434=.claude/agents/devops-engineer.md
cp "$A_434" "$WORK/devops-434.md"
# setroot_434 <root> — the saved agent with its root line naming <root>. The
# root reaches awk through the environment: -v would read its backslashes as
# escapes.
setroot_434() {
  R434="$1" awk -v bt="$BT434" 'BEGIN { r = ENVIRON["R434"] }
    /^Framework root: `.*`$/ && !done { print "Framework root: " bt r bt; done = 1; next } { print }' \
    "$WORK/devops-434.md" > "$A_434"
}
grep -v '^Framework root: ' "$WORK/devops-434.md" > "$A_434"
expect 1 "quick: an agent naming no root (written before agents named one)" -- bash "$G_434" --check --quick --format tsv
expect_line "agent${T434}stale${T434}.claude/agents/devops-engineer.md${T434}it names no framework root: it was written before agents named one, or for the framework repository itself"
setroot_434 "//host-434/share/ia-engineering"
expect 1 "quick: a network root is stale, and never opened" -- bash "$G_434" --check --quick --format tsv
expect_output "${T434}its framework root //host-434/share/ia-engineering is a network path, never opened here"
setroot_434 '\\host-434\share'
expect 1 "quick: a network root in backslashes" -- bash "$G_434" --check --quick --format tsv
expect_output "is a network path, never opened here"
setroot_434 "ia-engineering"
expect 1 "quick: a relative root" -- bash "$G_434" --check --quick --format tsv
expect_output "${T434}its framework root ia-engineering is not an absolute path"
COPY_ROOT_434="$(root_434 "$WORK/devops-434.md")"
sed 's/$/\r/' "$WORK/devops-434.md" > "$A_434"
expect 0 "quick: an agent with CRLF line endings still names its root" -- bash "$G_434" --check --quick --format tsv
# SEC-IAENG-467-01. Identity alone accepted a root that reaches this framework
# through a link, a symbolic link or a Windows junction, which can be pointed
# elsewhere after the check. A root must also be written as the generator
# writes this framework, so another spelling of the same directory is stale.
setroot_434 "$COPY_ROOT_434/../ia-engineering"
expect 1 "quick: the same directory spelled another way is stale (SEC-IAENG-467-01)" -- \
  bash "$G_434" --check --quick --format tsv
expect_output "${T434}its framework root $COPY_ROOT_434/../ia-engineering reaches this framework, but is not written as the generator writes it"
# link_434 <link> <target> — a directory link: ln -s, or, where ln -s copies
# (Git Bash), a Windows junction. True when <link> is a link to <target>.
link_434() {
  ln -s "$2" "$1" 2>/dev/null
  if ! [ -L "$1" ]; then
    rm -rf "$1"
    if command -v cygpath >/dev/null 2>&1 && command -v cmd >/dev/null 2>&1; then
      MSYS2_ARG_CONV_EXCL='*' cmd /c mklink /J "$(cygpath -w "$1")" "$(cygpath -w "$2")" >/dev/null 2>&1
    fi
  fi
  [ -L "$1" ] && [ "$1" -ef "$2" ]
}
block_begin 3 "SEC-IAENG-467-01: a root that is a link to this framework"
if link_434 "$WORK/link-434" "$COPY_ROOT_434"; then
  LINK_434="$WORK/link-434"
  command -v cygpath >/dev/null 2>&1 && LINK_434="$(LC_ALL=C.UTF-8 cygpath -m "$WORK/link-434")"
  setroot_434 "$LINK_434"
  expect 1 "quick: a root that is a link to this framework is stale (SEC-IAENG-467-01)" -- \
    bash "$G_434" --check --quick --format tsv
  expect_output "${T434}its framework root $LINK_434 reaches this framework, but is not written as the generator writes it"
  ss_434 "$COPY_434"
  expect_output "1 of 3 agents are stale (devops-engineer)"
else
  skip 3 "no directory link can be made here: ln -s copies and no junction could be made"
fi
block_end
# On a filesystem that folds letter case, with cygpath (Windows), the
# generator's spelling in another letter case is the same root.
block_begin 1 "a root in another letter case"
CASE_434="$(printf '%s' "$COPY_ROOT_434" | tr '[:lower:]' '[:upper:]')"
if command -v cygpath >/dev/null 2>&1 && [ "$CASE_434" != "$COPY_ROOT_434" ] && [ "$CASE_434" -ef "$COPY_ROOT_434" ]; then
  setroot_434 "$CASE_434"
  expect 0 "quick: the generator's spelling in another letter case is this framework (Windows)" -- \
    bash "$G_434" --check --quick --format tsv
else
  not_applicable 1 case-folded-path "the filesystem tells letter case apart, or there is no cygpath"
fi
block_end
setroot_434 "/x-434"$'\033'"[31m/y"
expect 1 "quick: a root holding an escape sequence" -- bash "$G_434" --check --quick --format tsv
TOTAL=$((TOTAL + 1))
if grep -q $'\033' <<< "$LAST_OUTPUT"; then
  printf '   FAIL quick: an escape sequence from an agent file reached the output\n'; FAILED=$((FAILED + 1))
else
  [ -n "$VERBOSE" ] && printf '   ok   quick: no escape sequence from an agent file reaches the output\n'
fi
# The generator's record sanitiser is the TSV emitters' one, byte for byte.
SAN_REF_434="$(sed -n '/^# >>> record sanitiser/,/^# <<< record sanitiser/p' "$SCRIPTS/install.sh")"
SAN_GEN_434="$(sed -n '/^# >>> record sanitiser/,/^# <<< record sanitiser/p' "$GEN")"
if [ -n "$SAN_REF_434" ] && [ "$SAN_REF_434" = "$SAN_GEN_434" ]; then
  pass_434 "generate-agents.sh: the record sanitiser block is byte-identical to install.sh's"
else
  fail_434 "generate-agents.sh: the record sanitiser block is byte-identical to install.sh's" "$(diff <(printf '%s\n' "$SAN_REF_434") <(printf '%s\n' "$SAN_GEN_434"))"
fi
ss_434 "$COPY_434"
TOTAL=$((TOTAL + 1))
if grep -q $'\033' <<< "$LAST_OUTPUT" || ! grep -q "1 of 3 agents are stale (devops-engineer)" <<< "$LAST_OUTPUT"; then
  printf '   FAIL session start: the stale agent is not named alone, or an escape reached the session\n'; FAILED=$((FAILED + 1))
else
  [ -n "$VERBOSE" ] && printf '   ok   session start names the stale agent and nothing of its root\n'
fi
# An agent that exists but cannot be read is stale, never present (Code
# Reviewer, PR #467). chmod 000 makes it so on Linux for a user other than
# root; Git for Windows ignores chmod, so there a deny ACE does, and is taken
# off again.
block_begin 2 "an agent that exists but cannot be read"
cp "$WORK/devops-434.md" "$A_434"
chmod 000 "$A_434" 2>/dev/null
if cat "$A_434" >/dev/null 2>&1 && command -v icacls >/dev/null 2>&1 && command -v cygpath >/dev/null 2>&1; then
  MSYS2_ARG_CONV_EXCL='*' icacls "$(cygpath -w "$A_434")" /deny "${USERNAME:-}:(R)" >/dev/null 2>&1
fi
if [ -f "$A_434" ] && ! cat "$A_434" >/dev/null 2>&1; then
  expect 1 "quick: an agent that cannot be read is stale" -- bash "$G_434" --check --quick --format tsv
  expect_output "agent${T434}stale${T434}.claude/agents/devops-engineer.md${T434}it cannot be read"
else
  skip 2 "no file can be made unreadable here: chmod 000 as root, and no icacls"
fi
if command -v icacls >/dev/null 2>&1 && command -v cygpath >/dev/null 2>&1; then
  MSYS2_ARG_CONV_EXCL='*' icacls "$(cygpath -w "$A_434")" /remove:d "${USERNAME:-}" >/dev/null 2>&1
fi
chmod 644 "$A_434"
block_end
cp "$WORK/devops-434.md" "$A_434"
# Every field of a record is flattened, the path included (Code Reviewer,
# PR #467): an output directory whose name holds a CSI pair (U+009B, a name
# Windows and Linux both allow) is printed with a space in its place. The
# generator runs under LC_ALL=C, where only the sanitiser's C1 rule removes
# the pair.
OUT_C1_434="$WORK/out-"$'\xc2\x9b'"-434"
expect 1 "quick: --out in a directory whose name holds a C1 pair, every agent missing" -- \
  bash "$G_434" --check --quick --format tsv --out "$OUT_C1_434"
expect_output "agent${T434}missing${T434}"
if grep -- "^agent${T434}" <<< "$LAST_OUTPUT" | grep -q $'\xc2\x9b'; then
  fail_434 "quick: no C1 pair of an agent's path reaches a tsv record"
else
  pass_434 "quick: no C1 pair of an agent's path reaches a tsv record"
fi
# An --out written with backslashes (Code Reviewer, PR #467): awk -v read
# them as escapes (\a, \v, octal), so the quick check looked elsewhere and
# called every agent missing. A Windows path where cygpath runs; elsewhere a
# directory whose name holds a backslash.
if command -v cygpath >/dev/null 2>&1; then
  OUTBS_434="$(cygpath -w "$WORK/outbs-434")"
else
  OUTBS_434="$WORK/out\\abs-434"
fi
expect 0 "agents generated into an --out written with backslashes" -- bash "$G_434" --out "$OUTBS_434"
expect 0 "quick: the same --out finds every agent there" -- \
  bash "$G_434" --check --quick --format tsv --out "$OUTBS_434"
expect_output "# generate-agents.sh --check --quick: 0 to act on. 3 agent(s): 3 present, 0 missing, 0 stale."
# A project reached through a link (Code Reviewer, PR #467): generated from
# the link's path, checked from the project's own, the agents are current.
# The root is the framework's physical path, whichever way it was reached.
block_begin 2 "a project reached through a link"
if link_434 "$WORK/adlink-434" "$COPY_434"; then
  (cd "$WORK/adlink-434" && bash ./ia-engineering/Adapters/ai-runtimes/generate-agents.sh >/dev/null 2>&1)
  expect 0 "quick: agents generated through a link to the project are current from its own path" -- \
    bash "$G_434" --check --quick --format tsv
  expect_output "# generate-agents.sh --check --quick: 0 to act on. 3 agent(s): 3 present, 0 missing, 0 stale."
else
  skip 2 "no directory link can be made here: ln -s copies and no junction could be made"
fi
block_end

# --- DEF-02: the tier map, and the quick check, survive a refused root -------
# A cygpath first on PATH that answers with another directory: a generation
# refuses that root (WU-IAENG-430). Session start's call names no root and
# must go on.
cd "$AD_434" || exit 1
mkdir -p "$WORK/fakebin-434"
printf '#!/bin/sh\necho /nonexistent-434/ia-engineering\n' > "$WORK/fakebin-434/cygpath"
chmod +x "$WORK/fakebin-434/cygpath"
expect 2 "DEF-02 premise: that root refuses a generation" -- env PATH="$WORK/fakebin-434:$PATH" bash "$G_434" --dry-run
expect_output "cannot write the framework root as a path that names it."
expect 0 "DEF-02: --print-tier-map survives a refused framework root" -- \
  env PATH="$WORK/fakebin-434:$PATH" bash "$G_434" --print-tier-map
expect_output "map=strategic=opus,standard=adopter-model,"
# Session start's call survives it too: the map, then a verdict. With no
# spelling of this framework's root to compare against, no agent's root is
# confirmed (SEC-IAENG-467-01), and each one says why.
expect 1 "DEF-02: session start's call survives it too, map and quick check" -- \
  env PATH="$WORK/fakebin-434:$PATH" bash "$G_434" --print-tier-map --check --quick --format tsv
expect_output "map=strategic=opus,standard=adopter-model,"
expect_output "# generate-agents.sh --check --quick: 3 to act on. 3 agent(s): 0 present, 0 missing, 3 stale."
expect_output "${T434}this framework's root cannot be written as a path that names it, so no agent's root can be confirmed"

# --- DEF-01: --check's counts add up ----------------------------------------
# One agent differs in its mapping only (Software Architect), one in its root
# only (DevOps Engineer), one in both (Solution Architect). On 65524d2 the
# "mapping only" line counted two, the location line two, three in all.
cd "$AD_434" || exit 1
ROOT_434="$(root_434 .claude/agents/devops-engineer.md)"
printf 'map=strategic=s2-model,standard=adopter-model\n' > .ia-engineering/tier-map
# Every occurrence of the root, as a move changes them all: the root line and
# the worked example under it.
for a434 in solution-architect devops-engineer; do
  c434="$(cat ".claude/agents/$a434.md")"
  printf '%s\n' "${c434//"$ROOT_434"/"/old-434/ia-engineering"}" > ".claude/agents/$a434.md"
done
expect 1 "DEF-01: one mapping only, one root only, one both" -- bash "$G_434" --check
expect_output "Result: 0 current, 3 stale or missing"
expect_line "  1 differ in the tier mapping only (model/effort), not in their"
expect_line "  2 name a framework root other than this one ($ROOT_434):"
expect_line "  1 of them also differ in the tier mapping (model/effort): the"
expect_no_output "out of date with Employees/" "DEF-01: none of them is blamed on Employees/"
SUM_434="$(awk '/^  [0-9]+ (differ in the tier mapping only|name a framework root other than|out of date with)/ { s += $1 } END { print s + 0 }' <<< "$LAST_OUTPUT")"
if [ "$SUM_434" -eq 3 ]; then
  pass_434 "DEF-01: the summary's groups add up to the 3 agents that differ"
else
  fail_434 "DEF-01: the summary's groups add up to the 3 agents that differ" "they add up to $SUM_434"
fi
# The tsv form keeps the exit code the header documents (Code Reviewer, PR
# #467): 1 while anything differs, 0 once every agent is current (#412,
# below). Run before the text form's command is read, which comes next.
DEF01_TEXT_434="$LAST_OUTPUT"
expect 1 "--check --format tsv exits 1 while an agent differs" -- bash "$G_434" --check --format tsv
expect_output "# generate-agents.sh --check: 3 to act on. 3 agent(s): 0 current, 0 missing, 3 stale."
LAST_OUTPUT="$DEF01_TEXT_434"

# --- #412: the command --check prints runs as printed ------------------------
REGEN_434="$(regen_line)"
expect_line "    $REGEN_CMD_434"
expect 0 "#412: the printed command runs as printed from the adopter root" -- eval "$REGEN_434"
expect 0 "#412: ... and leaves every agent current" -- bash "$G_434" --check
printf 'map=strategic=s3-model,standard=adopter-model\n' > .ia-engineering/tier-map
cd "$AD_434/ia-engineering" || exit 1
expect 1 "#412: --check run from inside the framework, --project .." -- \
  bash ./Adapters/ai-runtimes/generate-agents.sh --check --project ..
REGEN_434="$(regen_line)"
expect_output "--project '$AD_434'"
expect 0 "#412: the printed command runs as printed from there" -- eval "$REGEN_434"
cd "$AD_434" || exit 1
expect 0 "#412: ... and regenerated the project's agents" -- bash "$G_434" --check
if [ -e "$AD_434/ia-engineering/.claude/agents" ]; then
  fail_434 "#412: ... and wrote nothing into the framework's own .claude/agents"
else
  pass_434 "#412: ... and wrote nothing into the framework's own .claude/agents"
fi
expect 1 "#412: --check with --map" -- bash "$G_434" --check --map strategic=flag-model
REGEN_434="$(regen_line)"
expect_output "--map strategic=flag-model"
expect 0 "#412: the printed command carries --map" -- eval "$REGEN_434"
expect 0 "#412: ... and generates what was checked" -- bash "$G_434" --check --map strategic=flag-model
# QA-467-01: --roster too. The Domain Employee of roster-434/extra.yml (the
# #418 case) has no agent yet; the command must carry the roster, by its
# absolute path, quoted for the space and é日本, or it regenerates the
# framework's Employees alone and --check stays red.
expect 1 "#412: --check with --roster" -- bash "$G_434" --check --roster roster-434/extra.yml
REGEN_434="$(regen_line)"
expect_output "--roster '$AD_434/roster-434/extra.yml'"
expect 0 "#412: the printed command carries --roster" -- eval "$REGEN_434"
expect 0 "#412: ... and generates what was checked, the Domain Employee included" -- \
  bash "$G_434" --check --roster roster-434/extra.yml
expect 0 "back to the project's mapping" -- bash "$G_434"
expect 0 "--check --format tsv exits 0 once every agent is current" -- bash "$G_434" --check --format tsv
expect_output "# generate-agents.sh --check: 0 to act on. 3 agent(s): 3 current, 0 missing, 0 stale."

# --- #411: the drift check reports missing and stale agents ------------------
cd "$AD_434" || exit 1
DRIFT_434=./ia-engineering/Adapters/scripts/check-framework-drift.sh
# act_434 — the "N to act on" of the last drift run's summary.
act_434() { sed -n 's/^# check-framework-drift: \([0-9]*\) to act on.*/\1/p' <<< "$LAST_OUTPUT"; }
expect 0 "#411: the drift check reads the agents" -- bash "$DRIFT_434" --format tsv
expect_line "agent${T434}current${T434}.claude/agents/devops-engineer.md${T434}"
expect_output "3 agent item(s): 3 current."
ACT0_434="$(act_434)"
# What an upgrade does to a definition: a sentence added to its Mission.
sed 's/^# Mission$/# Mission\
\
An added sentence, as an upgrade adds one./' ia-engineering/Employees/DevOps/DEVOPS_ENGINEER.md > "$WORK/devops-def-434.md"
cp "$WORK/devops-def-434.md" ia-engineering/Employees/DevOps/DEVOPS_ENGINEER.md
rm .claude/agents/software-architect.md
expect 0 "#411: an Employee definition changed and an agent deleted" -- bash "$DRIFT_434" --format tsv
expect_line "agent${T434}stale${T434}.claude/agents/devops-engineer.md${T434}out of date with Employees/ or the roster. Regenerate: $REGEN_CMD_434"
expect_line "agent${T434}missing${T434}.claude/agents/software-architect.md${T434}not generated in this clone (agents are generated per clone, never committed): $REGEN_CMD_434"
expect_output "3 agent item(s): 1 current, 1 missing, 1 stale."
ACT1_434="$(act_434)"
if [ -n "$ACT0_434" ] && [ "$ACT1_434" = "$((ACT0_434 + 2))" ]; then
  pass_434 "#411: the stale and the missing agent are two more items to act on ($ACT0_434, then $ACT1_434)"
else
  fail_434 "#411: the stale and the missing agent are two more items to act on" "before: ${ACT0_434:-none}, after: ${ACT1_434:-none}"
fi
DRIFT_CMD_434="$(awk -F'\t' '$1 == "agent" && $2 == "stale" { sub(/.*Regenerate: /, "", $4); print $4; exit }' <<< "$LAST_OUTPUT")"
expect 0 "#411: the remedy runs as printed from the project root" -- eval "$DRIFT_CMD_434"
expect 0 "#411: ... and the drift check then finds every agent current" -- bash "$DRIFT_434" --format tsv
expect_output "3 agent item(s): 3 current."
expect 0 "#411: --quick does not compare the agents, and says so" -- bash "$DRIFT_434" --quick --format tsv
expect_line "agent${T434}not-evaluated${T434}.claude/agents/${T434}--quick compares no agent with Employees/; session start checks each one exists and names this project's framework. A run without --quick compares them: ia-engineering/Adapters/scripts/check-framework-drift.sh"
printf 'nonsense\n' > .ia-engineering/tier-map
expect 0 "#411: a generator that refuses is indeterminate, never clean" -- bash "$DRIFT_434" --format tsv
expect_output "agent${T434}indeterminate${T434}.claude/agents/${T434}generate-agents.sh --check exited 2 without a result: generate-agents.sh: "
ss_434 "$AD_434"
expect_output "WARNING: the tier map could not be resolved"
expect_no_output "IA Engineering agents" "session start: a refused tier map stops the check, said by the warning alone"
printf 'map=standard=adopter-model\n' > .ia-engineering/tier-map
git -C ia-engineering checkout -q -- Employees/DevOps/DEVOPS_ENGINEER.md
expect 0 "restore: regenerate" -- bash "$G_434"

# --- session start with no verdict, and control bytes in a printed path -------
cd "$AD_434" || exit 1
mv ia-engineering/Registry/employees.yml "$WORK/employees-434.yml"
# The drift check: a generator that exits 1 without its summary gave no
# result, and that is indeterminate, never an empty family (Code Reviewer,
# PR #467).
expect 0 "#411: a generator that stops before its summary is indeterminate" -- \
  bash ./ia-engineering/Adapters/scripts/check-framework-drift.sh --format tsv
expect_output "agent${T434}indeterminate${T434}.claude/agents/${T434}generate-agents.sh --check exited 1 without a result: generate-agents.sh: Registry/employees.yml not found."
ss_434 "$AD_434"
expect_output "IA Engineering agents: not checked (generate-agents.sh: Registry/employees.yml not found.)"
expect_output "Until the check passes, dispatch no Employee, and never a generic agent in its place, and report the cause to the Director. Check them by hand: "
# The command runs as printed from the project root, whose path holds a
# space and é日本: quoted, it is not cut at the space (exit 127).
BYHAND_434="$(sed -n 's/.*Check them by hand: //p' <<< "$LAST_OUTPUT" | head -n 1)"
mv "$WORK/employees-434.yml" ia-engineering/Registry/employees.yml
expect 0 "the not-checked command runs as printed from the project root" -- eval "$BYHAND_434"

# Every control byte, C1 pairs included, is flattened in what the agents
# lines print of a path (SEC-IAENG-467, review), in every locale: under the C
# locale a [[:cntrl:]] pattern alone leaves a C1 pair whole. A project in a
# directory whose name holds a CSI pair (U+009B), with its framework inside
# it, then a project using that framework from outside, whose regenerate
# command is the framework's absolute path. Only the agents lines are read:
# the other lines of session start are not this check's.
C1_434="$WORK/c1-"$'\xc2\x9b'"-434"
# agents_lines_434 — the agents lines of the last session-start output.
agents_lines_434() {
  grep -E '^IA Engineering agents|^  (\.claude/agents/ did not exist|Until a named|If the project moved)' <<< "$LAST_OUTPUT"
}
rm -rf "$C1_434"
cp -R "$AD_434" "$C1_434"
mv "$C1_434/ia-engineering/Registry/employees.yml" "$WORK/employees-c1-434.yml"
LAST_OUTPUT="$(cd "$C1_434" && env LC_ALL=C CLAUDE_PROJECT_DIR="$C1_434" XDG_CACHE_HOME="$WORK/cache-434" \
  PATH="$WORK/notimeout-434:$PATH" bash ./ia-engineering/Adapters/ai-runtimes/claude-code/hooks/session-start.sh </dev/null 2>&1)"
mv "$WORK/employees-c1-434.yml" "$C1_434/ia-engineering/Registry/employees.yml"
expect_output "IA Engineering agents: not checked ("
if agents_lines_434 | grep -q $'\xc2\x9b'; then
  fail_434 "session start: no C1 pair of a project path reaches the not-checked line"
else
  pass_434 "session start: no C1 pair of a project path reaches the not-checked line"
fi
OUTSIDE_C1_434="$WORK/outside-c1-434"
mkdir -p "$OUTSIDE_C1_434"
LAST_OUTPUT="$(cd "$OUTSIDE_C1_434" && env LC_ALL=C CLAUDE_PROJECT_DIR="$OUTSIDE_C1_434" IAENG_FRAMEWORK="$C1_434/ia-engineering" \
  XDG_CACHE_HOME="$WORK/cache-434" PATH="$WORK/notimeout-434:$PATH" \
  bash "$C1_434/ia-engineering/Adapters/ai-runtimes/claude-code/hooks/session-start.sh" </dev/null 2>&1)"
expect_output "IA Engineering agents: 3 of 3 roster Employees have no agent in .claude/agents/"
if agents_lines_434 | grep -q $'\xc2\x9b'; then
  fail_434 "session start: no C1 pair of the framework's path reaches the regenerate command"
else
  pass_434 "session start: no C1 pair of the framework's path reaches the regenerate command"
fi

# --- the agent's file name: one rule, by hand ------------------------------
# The generation and the quick check read the same name from the roster. The
# expected names are worked by hand from the rule: lower-case A-Z, every run of
# other characters one hyphen, none at either end.
SLUG_434="$WORK/slug-434"
mkdir -p "$SLUG_434/.ia-engineering/Registry" "$SLUG_434/emp"
printf '%s\n' "# Mission" "" "The Probe tests names." > "$SLUG_434/emp/PROBE.md"
{
  echo "employees:"
  for n434 in "UX/UI Designer" "R&D / Ops Lead 2" "Éric Data"; do
    printf '%s\n' "  - name: $n434" "    file: emp/PROBE.md" "    category: Testing" "    tier: Standard Execution"
  done
} > "$SLUG_434/.ia-engineering/Registry/employees.yml"
expect 0 "slug: the generation writes the Domain Employees" -- bash "$FW_434/Adapters/ai-runtimes/generate-agents.sh" --project "$SLUG_434"
MISSING_SLUG_434=""
for s434 in ux-ui-designer r-d-ops-lead-2 ric-data; do
  [ -f "$SLUG_434/.claude/agents/$s434.md" ] || MISSING_SLUG_434="$MISSING_SLUG_434 $s434"
done
if [ -z "$MISSING_SLUG_434" ]; then
  pass_434 "slug: ux-ui-designer, r-d-ops-lead-2 and ric-data, as worked by hand"
else
  fail_434 "slug: ux-ui-designer, r-d-ops-lead-2 and ric-data, as worked by hand" "missing:$MISSING_SLUG_434; written: $(find "$SLUG_434/.claude/agents" -name '*.md' 2>&1 | tr '\n' ' ')"
fi
expect 0 "slug: the quick check finds each of them" -- bash "$FW_434/Adapters/ai-runtimes/generate-agents.sh" --project "$SLUG_434" --check --quick --format tsv
expect_output "0 to act on. 6 agent(s): 6 present, 0 missing, 0 stale."

# --- the framework repository itself ----------------------------------------
cd "$FW_434" || exit 1
expect 0 "framework: its agents are generated" -- bash Adapters/ai-runtimes/generate-agents.sh
expect 0 "framework: its agents name no root, which is right there" -- bash Adapters/ai-runtimes/generate-agents.sh --check --quick --format tsv
expect_output "0 to act on. 3 agent(s): 3 present, 0 missing, 0 stale."

# --- a committed agent is refused in an adopting project ---------------------
# index_path stages a path without creating it, byte for byte.
cd "$AD_434" || exit 1
SCAN_434=./ia-engineering/Adapters/scripts/data-policy-scan.sh
index_path ".claude/agents/devops-engineer.md"
expect 1 "refused: an agent staged in an adopting project" -- bash "$SCAN_434" --staged
expect_output "REFUSED  .claude/agents/devops-engineer.md"
expect_output "an Employee agent of an adopting project — agents are generated in each clone and never committed"
expect_output "Keep .claude/agents/ in .gitignore"
git reset -q
for p434 in "sub/.claude/agents/team/y.md" ".Claude/Agents/Z.MD"; do
  index_path "$p434"
  expect 1 "refused: $p434 (any depth, any letter case)" -- bash "$SCAN_434" --staged
  expect_output "REFUSED  $p434"
  git reset -q
done
for p434 in ".claude/agentsX/a.md" "docs/claude/agents/a.md"; do
  index_path "$p434"
  expect 0 "not this rule: $p434" -- bash "$SCAN_434" --staged
  git reset -q
done
# Anything else under .claude/agents/ is refused too: the directory holds the
# generated agents and nothing else (SEC-IAENG-467-03).
index_path ".claude/agents/notes.txt"
expect 1 "refused: another file under .claude/agents/" -- bash "$SCAN_434" --staged
expect_output "an entry under .claude/agents/ (a symbolic link, a submodule or another file)"
git reset -q
# SEC-IAENG-467-02: a symbolic link committed in the place of .claude/ or
# .claude/agents/ (pointing at cfg/, which holds agents) is refused: what it
# points to would be read as the agents. Staged as git stores a link: mode
# 120000, the target as the blob.
link_entry_434() {
  local b
  git config core.protectNTFS false
  b="$(printf 'cfg' | git hash-object -w --stdin)" || return 1
  printf '120000 %s\t%s\0' "$b" "$1" | git update-index -z --index-info
}
for p434 in ".claude" ".claude/agents" "pkg/.CLAUDE"; do
  link_entry_434 "$p434"
  expect 1 "refused: a symbolic link committed as $p434 (SEC-IAENG-467-02)" -- bash "$SCAN_434" --staged
  expect_output "REFUSED  $p434"
  expect_output "an entry where the .claude/ or .claude/agents/ directory should be"
  git reset -q
done
for p434 in ".claude/settings.json" ".claudeX" "x/.claude-agents"; do
  index_path "$p434"
  expect 0 "not this rule: $p434" -- bash "$SCAN_434" --staged
  git reset -q
done
# SEC-IAENG-467-03: a link nested under .claude/agents/, to a directory that
# holds agents, is refused.
link_entry_434 ".claude/agents/team"
expect 1 "refused: a symbolic link committed under .claude/agents/ (SEC-IAENG-467-03)" -- bash "$SCAN_434" --staged
expect_output "REFUSED  .claude/agents/team"
git reset -q
# --history lists the directories too (rev-list --objects lists trees): the
# .claude tree of a range that only edits .claude/settings.json, and the
# .claude/agents tree beside an allowed agent of the project's own, are
# directories, never refused; a link committed as .claude still is (Code
# Reviewer, PR #467: on e14a4b1 every range touching .claude/ was refused).
index_path ".claude/settings.json"
git commit -q -m "settings"
index_path ".claude/settings.json" 2
git commit -q -m "settings edited"
expect 0 "--history: a range that only edits .claude/settings.json is not refused" -- \
  bash "$SCAN_434" --history HEAD~1..HEAD
expect_no_output "REFUSED" "--history: the .claude tree is a directory, not an entry"
mkdir -p .ia-engineering
printf '%s\n' '^\.claude/agents/own-agent\.md$' > .ia-engineering/data-policy.allow
index_path ".claude/agents/own-agent.md"
git commit -q -m "an agent of the project's own"
expect 0 "--history: an allowed agent of the project's own, its .claude/agents tree with it, is not refused" -- \
  bash "$SCAN_434" --history HEAD~1..HEAD
rm .ia-engineering/data-policy.allow
git reset -q --hard HEAD~3
link_entry_434 ".claude"
git commit -q -m "a link committed as .claude"
expect 1 "--history: a link committed as .claude is still refused" -- bash "$SCAN_434" --history HEAD~1..HEAD
expect_output "REFUSED  .claude"
# Mixed, not --hard: the working tree holds a real .claude/ directory.
git reset -q HEAD~1
mkdir -p .ia-engineering
printf '%s\n' '^\.claude/agents/own-agent\.md$' > .ia-engineering/data-policy.allow
index_path ".claude/agents/own-agent.md"
expect 0 "a hand-written agent of the project's own, in the allow file, is accepted" -- bash "$SCAN_434" --staged
git reset -q
rm .ia-engineering/data-policy.allow
index_path ".claude/agents/committed.md"
git commit -q -m "an agent committed without the hook"
expect 1 "refused in the tree too (the server-side data-policy check)" -- bash "$SCAN_434" --tree HEAD
expect_output "REFUSED  .claude/agents/committed.md"
git reset -q --hard HEAD~1
# --history, the check that counts server-side: an agent committed and
# untracked again inside the branch is in every clone that fetched it (Code
# Reviewer, PR #467).
index_path ".claude/agents/hist.md"
git commit -q -m "an agent committed without the hook"
git rm -q --cached ".claude/agents/hist.md"
git commit -q -m "and untracked again"
expect 1 "refused by --history: an agent committed and untracked inside the range" -- \
  bash "$SCAN_434" --history HEAD~2..HEAD
expect_output "REFUSED  .claude/agents/hist.md"
git reset -q --hard HEAD~2

# The framework repository is out of scope: its own agents name no root.
cd "$FW_434" || exit 1
index_path ".claude/agents/devops-engineer.md"
expect 0 "framework: its own agent is not refused" -- bash Adapters/scripts/data-policy-scan.sh --staged
git reset -q
index_path ".claude/agents/hist.md"
git commit -q -m "an agent committed"
git rm -q --cached ".claude/agents/hist.md"
git commit -q -m "and untracked again"
expect 0 "framework: --history does not refuse its own agent" -- bash Adapters/scripts/data-policy-scan.sh --history HEAD~2..HEAD
git reset -q --hard HEAD~2
# In a linked worktree of the framework, the hooks run from the main checkout
# (core.hooksPath is absolute): the same repository, so not refused either.
git worktree add -q "$WORK/fw-434-wt" -b wt-434 >/dev/null 2>&1
cd "$WORK/fw-434-wt" || exit 1
index_path ".claude/agents/devops-engineer.md"
expect 0 "framework worktree, the main checkout's scanner: not refused" -- bash "$FW_434/Adapters/scripts/data-policy-scan.sh" --staged
git reset -q
# A plain copy of the framework inside a project is no checkout of its own.
new_repo plain-434
mkdir -p vendor/fw
cp -R "$FW_434/Adapters" vendor/fw/Adapters
index_path ".claude/agents/devops-engineer.md"
expect 1 "a project with a plain copy of the framework: refused" -- bash vendor/fw/Adapters/scripts/data-policy-scan.sh --staged
expect_output "an Employee agent of an adopting project"
git reset -q

# --- a fresh clone, following Templates/PROJECT_CLAUDE.md word for word ------
# The commands are read from the template's fresh-clone block, so the
# procedure and this test cannot drift apart. protocol.file.allow is the
# fixture's: its submodule URL is a local path.
FRESH_CMDS_434="$(awk '/In every fresh clone, and on every/,/^Run the third again/' "$SCRIPTS/../../Templates/PROJECT_CLAUDE.md" \
  | sed -n "s/^[123]\. ${BT434}\([^${BT434}]*\)${BT434}.*/\1/p")"
if [ "$(grep -c . <<< "$FRESH_CMDS_434")" -eq 3 ] && grep -q "generate-agents.sh" <<< "$FRESH_CMDS_434"; then
  pass_434 "the template's fresh-clone block names three commands, the last the generator"
else
  fail_434 "the template's fresh-clone block names three commands, the last the generator" "$FRESH_CMDS_434"
fi
# QA-467-02 (#470): after a move, core.hooksPath names the old path, so the
# block says to run install.sh again too, not only the generator.
if tr -d '\r' < "$SCRIPTS/../../Templates/PROJECT_CLAUDE.md" | tr '\n' ' ' \
  | grep -qF -- "After the project moves, run the second and the third again: ${BT434}core.hooksPath${BT434} still names the old path"; then
  pass_434 "the template says to re-run install.sh after the project moves (QA-467-02)"
else
  fail_434 "the template says to re-run install.sh after the project moves (QA-467-02)"
fi
cd "$WORK" || exit 1
git clone -q "$AD_434" "fresh-434 é日本" >/dev/null 2>&1
cd "$WORK/fresh-434 é日本" || exit 1
git config user.email test@example.invalid
git config user.name "Test Runner"
git config commit.gpgsign false
git config core.autocrlf false
while IFS= read -r c434; do
  [ -n "$c434" ] || continue
  expect 0 "fresh clone, as the template writes it: $c434" -- \
    env GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=protocol.file.allow GIT_CONFIG_VALUE_0=always bash -c "$c434"
done <<< "$FRESH_CMDS_434"
if [ "$(find .claude/agents -name '*.md' 2>/dev/null | grep -c .)" -eq 3 ]; then
  pass_434 "fresh clone: one agent per roster Employee in .claude/agents/"
else
  fail_434 "fresh clone: one agent per roster Employee in .claude/agents/" "$(ls -la .claude/agents 2>&1)"
fi
ss_434 "$WORK/fresh-434 é日本"
expect_no_output "IA Engineering agents" "fresh clone: session start has nothing to say about the agents"
cd "$HERE" || exit 1

# ------------------------------ data-policy --history, NUL-delimited paths ---
# WU-IAENG-442: --history reads the paths its commits name NUL-delimited
# (git log -z), as --staged and --tree read theirs, so each path is judged as
# itself whatever bytes its name holds. #467's rules are unchanged: any entry
# under .claude/agents/, and a link, file or submodule standing where .claude
# or .claude/agents should be, at any depth and in any letter case, is
# refused; the .claude tree and .claude/settings.json are not.
#
# Each entry is staged byte for byte and never written to disk (index_path's
# rule), with content the repository already holds under another name. Git
# stores the name and nothing is checked out, so every case here runs on
# Windows too.
section "data-policy --history reads paths NUL-delimited (WU-IAENG-442)"

# entry_442 <mode> <object> <path> — stages <path> as <mode> <object>.
entry_442() {
  git config core.protectNTFS false
  printf '%s %s\t%s\0' "$1" "$2" "$3" | git update-index -z --index-info
}
new_repo dp-442
DPS_442="$SCRIPTS/data-policy-scan.sh"
T442=$'\t'
LF442=$'\n'
AGENT_442="$(printf 'an agent\n' | git hash-object -w --stdin)"
LINK_442="$(printf 'cfg' | git hash-object -w --stdin)"
entry_442 100644 "$AGENT_442" "content-442.md"
entry_442 100644 "$LINK_442" "content-442.lnk"
git commit -q -m "the content, under other names"
GITLINK_442="$(git rev-parse HEAD)"
WHY_AGENT_442="an Employee agent of an adopting project"
WHY_UNDER_442="an entry under .claude/agents/ (a symbolic link, a submodule or another file)"
WHY_PLACE_442="an entry where the .claude/ or .claude/agents/ directory should be"

# Refused: one entry per case, the range its one commit. Parallel arrays: the
# mode, the object, the name, what the name holds (the case's label), the
# reason the scanner gives, and the name as the report shows it: each control
# character a space, written here by hand.
M442=(); O442=(); N442=(); L442=(); R442=(); S442=()
case_442() { M442+=("$1"); O442+=("$2"); N442+=("$3"); L442+=("$4"); R442+=("$5"); S442+=("$6"); }
case_442 100644 "$AGENT_442" '.claude/agents/q"x.md' "a double quote" "$WHY_AGENT_442" '.claude/agents/q"x.md'
case_442 100644 "$AGENT_442" '.claude/agents/b\s.md' "a backslash" "$WHY_AGENT_442" '.claude/agents/b\s.md'
case_442 100644 "$AGENT_442" ".claude/agents/t${T442}ab.md" "a tab" "$WHY_AGENT_442" '.claude/agents/t ab.md'
case_442 100644 "$AGENT_442" ".claude/agents/n${LF442}l.md" "a newline" "$WHY_AGENT_442" '.claude/agents/n l.md'
case_442 100644 "$AGENT_442" ".claude/agents/c"$'\001'".md" "the byte 0x01" "$WHY_AGENT_442" '.claude/agents/c .md'
case_442 100644 "$AGENT_442" '.claude/agents/é"日本.md' "non-ASCII letters and a double quote" "$WHY_AGENT_442" '.claude/agents/é"日本.md'
case_442 100644 "$AGENT_442" 'sub"/.CLAUDE/Agents/team/z.MD' "a double quote, deeper, in another letter case" "$WHY_AGENT_442" 'sub"/.CLAUDE/Agents/team/z.MD'
case_442 100644 "$AGENT_442" '.claude/agents/notes\x.txt' "a backslash, a file that is not an agent" "$WHY_UNDER_442" '.claude/agents/notes\x.txt'
case_442 120000 "$LINK_442" 'a"b/.claude' "a double quote, a link where .claude should be" "$WHY_PLACE_442" 'a"b/.claude'
case_442 120000 "$LINK_442" 'c\d/.claude/agents' "a backslash, a link where .claude/agents should be" "$WHY_PLACE_442" 'c\d/.claude/agents'
case_442 160000 "$GITLINK_442" "e${T442}f/.claude" "a tab, a submodule where .claude should be" "$WHY_PLACE_442" 'e f/.claude'
for i442 in "${!N442[@]}"; do
  entry_442 "${M442[$i442]}" "${O442[$i442]}" "${N442[$i442]}"
  git commit -q -m "an entry whose content is already here"
  expect 1 "--history refuses a name with ${L442[$i442]}" -- bash "$DPS_442" --history HEAD~1..HEAD
  expect_line "data-policy: REFUSED  ${S442[$i442]}"
  expect_output "${R442[$i442]}"
  git reset -q HEAD~1
done

# Not refused: the settings-only range, and names with the same bytes outside
# the rule. The .claude tree is one path, however many commits list it; the
# second range's 8 are its three files and the five directories that hold
# them.
entry_442 100644 "$AGENT_442" ".claude/settings.json"
git commit -q -m "settings"
entry_442 100644 "$LINK_442" ".claude/settings.json"
git commit -q -m "settings edited"
expect 0 "--history: a range that only adds and edits .claude/settings.json is not refused" -- \
  bash "$DPS_442" --history HEAD~2..HEAD
expect_no_output "REFUSED" "--history: the settings-only range refuses nothing"
expect_output "scanned 2 path(s)"
expect 0 "--tree: the settings-only head is not refused" -- bash "$DPS_442" --tree HEAD
git reset -q HEAD~2
entry_442 100644 "$AGENT_442" '.claude/q"s.json'
entry_442 100644 "$AGENT_442" '.claude/agents"x/a\b.md'
entry_442 100644 "$AGENT_442" "docs/claude/agents/t${T442}ab.md"
git commit -q -m "the same bytes, outside the rule"
expect 0 "--history: names with a double quote, a backslash or a tab outside the rule are not refused" -- \
  bash "$DPS_442" --history HEAD~1..HEAD
expect_output "scanned 8 path(s)"
git reset -q HEAD~1

# A record is "kind TAB path" and the kind ends at the FIRST tab: under a
# parent whose name holds a tab, the object walk lists the directory
# a<TAB>b/.claude, which is a tree and never judged (QA-479-01, PR #479).
entry_442 100644 "$AGENT_442" "a${T442}b/.claude/settings.json"
git commit -q -m "settings under a parent whose name holds a tab"
expect 0 "--history: a .claude directory under a parent whose name holds a tab is not refused" -- \
  bash "$DPS_442" --history HEAD~1..HEAD
expect_no_output "REFUSED" "--history: the a<TAB>b/.claude tree is a directory, not an entry"
git reset -q HEAD~1
entry_442 100644 "$AGENT_442" "a${T442}b/.claude/agents/x.md"
git commit -q -m "an agent under a parent whose name holds a tab"
expect 1 "--history: an agent under a parent whose name holds a tab is refused" -- \
  bash "$DPS_442" --history HEAD~1..HEAD
expect_line "data-policy: REFUSED  a b/.claude/agents/x.md"
TOTAL=$((TOTAL + 1))
if [ "$(grep -c '^data-policy: REFUSED' <<< "$LAST_OUTPUT")" -eq 1 ]; then
  [ -n "$VERBOSE" ] && printf '   ok   %s\n' "--history: the agent alone is refused, not the two directories above it"
else
  printf '   FAIL %s\n' "--history: the agent alone is refused, not the two directories above it"
  printf '%s\n' "$LAST_OUTPUT" | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
fi
git reset -q HEAD~1

# A path both sources name (git log -z, and the object walk) counts once.
entry_442 100644 "$(printf 'new content\n' | git hash-object -w --stdin)" "new-442.txt"
git commit -q -m "a file with new content"
expect 0 "--history: a path named by both sources is one path" -- bash "$DPS_442" --history HEAD~1..HEAD
expect_output "scanned 1 path(s)"
git reset -q HEAD~1

# A non-ASCII name alone is its own rendering under core.quotePath=false;
# --tree reads ls-tree -z. Both are pinned here beside the rest.
entry_442 100644 "$AGENT_442" '.claude/agents/é日本.md'
git commit -q -m "a non-ASCII agent"
expect 1 "--history refuses a non-ASCII agent" -- bash "$DPS_442" --history HEAD~1..HEAD
expect_line "data-policy: REFUSED  .claude/agents/é日本.md"
git reset -q HEAD~1
entry_442 100644 "$AGENT_442" '.claude/agents/q"x.md'
entry_442 100644 "$AGENT_442" ".claude/agents/t${T442}ab.md"
git commit -q -m "two agents in the tree"
expect 1 "--tree refuses agents whose names hold a double quote and a tab" -- bash "$DPS_442" --tree HEAD
expect_line "data-policy: REFUSED  .claude/agents/q\"x.md"
expect_line "data-policy: REFUSED  .claude/agents/t ab.md"
git reset -q HEAD~1

# Reported paths are sanitised with the record sanitiser of WU-IAENG-366,
# byte for byte. A name holding an LF, "::warning::x" and a CR is reported on
# one line, each control character a space, in all three modes; so is a
# file a merge adds, its name holding a CR, with a secret line in it. No line
# of the output starts with "::", and none holds a CR, which some log readers
# take for the end of a line.
# one_line_442 <label> — one check: the previous output holds no CR and no
# line that starts, after blanks, with "::".
one_line_442() {
  TOTAL=$((TOTAL + 1))
  case "$LAST_OUTPUT" in
    *$'\r'*) ;;
    *)
      if ! grep -qE '^[[:space:]]*::' <<< "$LAST_OUTPUT"; then
        [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$1"
        return 0
      fi
      ;;
  esac
  printf '   FAIL %s\n' "$1"
  printf '%s\n' "$LAST_OUTPUT" | od -c | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
  return 1
}
TOTAL=$((TOTAL + 1))
SAN_REF_442="$(sed -n '/^# >>> record sanitiser/,/^# <<< record sanitiser/p' "$SCRIPTS/install.sh")"
SAN_DPS_442="$(sed -n '/^# >>> record sanitiser/,/^# <<< record sanitiser/p' "$DPS_442")"
if [ -n "$SAN_REF_442" ] && [ "$SAN_REF_442" = "$SAN_DPS_442" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   %s\n' "data-policy-scan.sh: the record sanitiser block is byte-identical to install.sh's"
else
  printf '   FAIL %s\n' "data-policy-scan.sh: the record sanitiser block is byte-identical to install.sh's"
  diff <(printf '%s\n' "$SAN_REF_442") <(printf '%s\n' "$SAN_DPS_442") | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
fi
CR442=$'\r'
INJ_442=".claude/agents/a${LF442}::warning::x${CR442}.md"
entry_442 100644 "$AGENT_442" "$INJ_442"
expect 1 "--staged refuses a name holding LF, ::warning::x and CR" -- bash "$DPS_442" --staged
expect_line "data-policy: REFUSED  .claude/agents/a ::warning::x .md"
one_line_442 "--staged: the report holds no CR and no line that starts with ::"
git commit -q -m "an agent whose name holds LF and CR"
expect 1 "--tree refuses a name holding LF, ::warning::x and CR" -- bash "$DPS_442" --tree HEAD
expect_line "data-policy: REFUSED  .claude/agents/a ::warning::x .md"
one_line_442 "--tree: the report holds no CR and no line that starts with ::"
expect 1 "--history refuses a name holding LF, ::warning::x and CR" -- bash "$DPS_442" --history HEAD~1..HEAD
expect_line "data-policy: REFUSED  .claude/agents/a ::warning::x .md"
one_line_442 "--history: the report holds no CR and no line that starts with ::"
git reset -q HEAD~1
new_repo dp-442-merge
BASE_442="$(git rev-parse HEAD)"
git checkout -qb feat
echo f > f.txt && git add f.txt && git commit -qm "feat"
git checkout -q main
echo m > m.txt && git add m.txt && git commit -qm "main"
git merge --no-commit --no-ff feat >/dev/null 2>&1
# The second name holds a tab too: it enters the "path TAB line TAB text"
# record as one field, sanitised, and is reported whole.
SECRET_442="$(printf 'key = %s%s\n' 'AKIA' 'ABCDEFGHIJKLMNOP' | git hash-object -w --stdin)"
entry_442 100644 "$SECRET_442" "m${CR442}::warning::y.conf"
entry_442 100644 "$SECRET_442" "t${T442}::warning::z${CR442}.conf"
git commit -qm "Merge feat"
expect 1 "--history refuses a secret in a file the merge adds, its name holding a CR" -- \
  bash "$DPS_442" --history "$BASE_442..HEAD"
expect_line "data-policy: REFUSED  m ::warning::y.conf:1"
expect_line "data-policy: REFUSED  t ::warning::z .conf:1"
one_line_442 "--history, merge-authored content: the report holds no CR and no line that starts with ::"

# Merge-authored names are normalised before tabulation. Files a merge adds,
# their names holding an LF, two tabs, or a backslash before a t: each secret
# is refused once, under its whole name as the report shows it, and each line
# is judged as the content it is, so a content rule anchored at the line's
# start allows them.
# merge_442 <dir> <name>... — a repository whose merge commit adds a file
# holding one secret line under each <name>; BASE_442 is the range's base.
merge_442() {
  local n
  new_repo "$1"; shift
  BASE_442="$(git rev-parse HEAD)"
  git checkout -qb feat
  echo f > f.txt && git add f.txt && git commit -qm "feat"
  git checkout -q main
  echo m > m.txt && git add m.txt && git commit -qm "main"
  git merge --no-commit --no-ff feat >/dev/null 2>&1
  SECRET_442="$(printf 'key = %s%s\n' 'AKIA' 'ABCDEFGHIJKLMNOP' | git hash-object -w --stdin)"
  for n in "$@"; do entry_442 100644 "$SECRET_442" "$n"; done
  git commit -qm "Merge feat"
}
# refused_count_442 <n> <label> — one check: the previous output has <n>
# REFUSED lines.
refused_count_442() {
  TOTAL=$((TOTAL + 1))
  if [ "$(grep -c '^data-policy: REFUSED' <<< "$LAST_OUTPUT")" -eq "$1" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$2"
    return 0
  fi
  printf '   FAIL %s\n' "$2"
  printf '%s\n' "$LAST_OUTPUT" | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
  return 1
}
CONTENT_RULE_442='^key = AKIA[A-Z]{16}$'
merge_442 dp-442-merge-names "n${LF442}::warning::w.conf" "u${T442}v${T442}w.conf"
expect 1 "--history refuses the secret in two files a merge adds, an LF and two tabs in their names" -- \
  bash "$DPS_442" --history "$BASE_442..HEAD"
expect_line "data-policy: REFUSED  n ::warning::w.conf:1"
expect_line "data-policy: REFUSED  u v w.conf:1"
refused_count_442 2 "--history: each of the two secrets is refused once"
one_line_442 "--history, merge-authored names: the report holds no CR and no line that starts with ::"
mkdir -p .ia-engineering
printf 'content:%s\n' "$CONTENT_RULE_442" > .ia-engineering/data-policy.allow
expect 0 "--history: a content rule anchored at the line's start allows both merge-authored lines" -- \
  bash "$DPS_442" --history "$BASE_442..HEAD"
rm .ia-engineering/data-policy.allow
# A backslash in the name: run where git reads a backslash in a pathspec as
# itself. Git for Windows reads it as a directory separator, so it diffs no
# such file there, before this change as after; Linux CI runs these checks.
merge_442 dp-442-merge-backslash 'b\tq.conf'
block_begin 3 "a merge-authored name holding a backslash"
if [ -n "$(git ls-files -- ':(literal)b\tq.conf')" ]; then
  expect 1 "--history refuses the secret in a file a merge adds, a backslash before a t in its name" -- \
    bash "$DPS_442" --history "$BASE_442..HEAD"
  expect_line 'data-policy: REFUSED  b\tq.conf:1'
  mkdir -p .ia-engineering
  printf 'content:%s\n' "$CONTENT_RULE_442" > .ia-engineering/data-policy.allow
  expect 0 "--history: the content rule allows the line under the backslash name" -- \
    bash "$DPS_442" --history "$BASE_442..HEAD"
  rm .ia-engineering/data-policy.allow
else
  skip "$BLOCK_N" "git reads a backslash in a pathspec as a directory separator here (Git for Windows)"
fi
block_end
cd "$HERE" || exit 1

# ------ setup-branch-protection.sh on an existing repository (WU-IAENG-433) --
#
# The WU-IAENG-384 cases above run against a repository with no protection.
# These run against one that already has its own (issue #447), and against
# the answer GitHub gives a private repository on the Free plan (issue #448).
#
# The fake below serves GitHub's answers from a fixture directory, one file
# per API path, raw, as `gh api` prints them with no filter. It evaluates
# nothing, and refuses -q and --jq: the script reads every answer with the
# system jq, the same jq these cases run, so the engine under test is the
# engine in production. (Round 1 passed a filter to gh, whose engine, gojq,
# refused the merge program that jq accepted, and every case still passed.)
# A path with a .error file answers as gh reports an HTTP error: the body on
# stdout, "gh: <message> (HTTP <status>)" on stderr, exit 1. A status of
# "net" is no HTTP answer at all: the message on stderr only. A write (any
# --method) is logged, and its body is saved as <METHOD>-<path>.json when it
# succeeds, so a case reads exactly what was sent. "Nothing was changed" is
# checked as a log with no --method in it. A branch protection PUT whose
# required_status_checks holds both `contexts` and `checks`, or neither, is
# refused with a 422, as GitHub refuses it (google/go-github#2276 and #2976,
# sigmavirus24/github3.py#1112). After a PATCH of the repository, its GET
# answers as repos_o_r.after-patch.json or .error say, when one exists. A
# branch's required checks read back as its PUT sent them, unless a fixture
# says what GitHub kept instead.
# The GitHub Actions app answers with id 15368 (GET /apps/github-actions).
#
# THE ORACLES. The fixtures follow the response schema of GitHub's REST docs
# (Branch protection: Get branch protection; Rules: Get a repository ruleset);
# their field names come from there, never from the script. The 403 message
# is the one GitHub sends for a private repository on Free, as quoted in
# runatlantis/atlantis#3276. The expected bodies come from the acceptance of
# W1.8: the required checks are the union of the project's and the
# framework's, and no setting is lowered (#447).

SBP433_BIN="$WORK/sbp433-bin"
mkdir -p "$SBP433_BIN"
cat > "$SBP433_BIN/gh" <<'FAKEGH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$SBP433_OUT/calls"
[ "${1:-}" = api ] || exit 90
shift
method=GET path="" input=""
while [ $# -gt 0 ]; do
  case "$1" in
    --method) method="$2"; shift 2 ;;
    -H) shift 2 ;;
    --input) input="$2"; shift 2 ;;
    --paginate) shift ;;
    --jq|-q)
      echo "fake gh: a filter was given to gh; the script reads GitHub's answers with jq itself" >&2
      exit 93 ;;
    -*) echo "fake gh: unexpected flag $1" >&2; exit 92 ;;
    *) path="$1"; shift ;;
  esac
done
key="${path//\//_}"
[ "$method" = GET ] || key="$method-$key"
if [ -f "$SBP433_FIX/$key.error" ]; then
  read -r status message < "$SBP433_FIX/$key.error"
  # "net": no HTTP answer at all. gh prints nothing on stdout then.
  [ "$status" = net ] && { printf '%s\n' "$message" >&2; exit 1; }
  printf '{"message":"%s","documentation_url":"https://docs.github.com/rest","status":"%s"}\n' "$message" "$status"
  printf 'gh: %s (HTTP %s)\n' "$message" "$status" >&2
  exit 1
fi
if [ "$method" != GET ]; then
  if [ "$input" = - ]; then cat > "$SBP433_OUT/body.tmp"; else : > "$SBP433_OUT/body.tmp"; fi
  # GitHub refuses a branch protection whose required_status_checks holds both
  # `contexts` and `checks`, or neither: google/go-github#2276 and #2976 ("If you provide
  # both or neither, you will get an Invalid Request error") and
  # sigmavirus24/github3.py#1112 (422, oneOf).
  case "$key" in
    PUT-*_protection)
      if ! jq -e '.required_status_checks as $r | $r == null or (($r | has("contexts")) != ($r | has("checks")))' \
        "$SBP433_OUT/body.tmp" > /dev/null 2>&1; then
        printf '{"message":"Invalid request.","documentation_url":"https://docs.github.com/rest","status":"422"}\n'
        printf 'gh: Invalid request. More than one subschema in "oneOf" matched. (HTTP 422)\n' >&2
        exit 1
      fi ;;
  esac
  mv "$SBP433_OUT/body.tmp" "$SBP433_OUT/$key.json"
  exit 0
fi
src="$SBP433_FIX/$key.json"
# GitHub keeps what was written: with no fixture of its own, a branch's
# required checks read back as the PUT to its protection sent them.
case "$key" in
  *_protection_required_status_checks)
    put="$SBP433_OUT/PUT-${key%_required_status_checks}.json"
    if [ ! -f "$src" ] && [ -f "$put" ]; then
      jq -c '.required_status_checks' "$put" > "$SBP433_OUT/state-$key.json"
      src="$SBP433_OUT/state-$key.json"
    fi ;;
  # The repository after a PATCH: the fixture with the PATCH applied, or what
  # repos_o_r.after-patch.json says GitHub answers instead.
  repos_o_r)
    if [ -f "$SBP433_OUT/PATCH-repos_o_r.json" ]; then
      if [ -f "$SBP433_FIX/repos_o_r.after-patch.error" ]; then
        read -r status message < "$SBP433_FIX/repos_o_r.after-patch.error"
        printf '{"message":"%s","status":"%s"}\n' "$message" "$status"
        printf 'gh: %s (HTTP %s)\n' "$message" "$status" >&2
        exit 1
      elif [ -f "$SBP433_FIX/repos_o_r.after-patch.json" ]; then
        src="$SBP433_FIX/repos_o_r.after-patch.json"
      else
        jq -s '.[0] * .[1]' "$src" "$SBP433_OUT/PATCH-repos_o_r.json" > "$SBP433_OUT/state-$key.json"
        src="$SBP433_OUT/state-$key.json"
      fi
    fi ;;
esac
[ -f "$src" ] || { echo "fake gh: no fixture for GET $path" >&2; exit 91; }
cat "$src"
FAKEGH
chmod +x "$SBP433_BIN/gh"

# sbp433_new <scenario> — empty fixtures and output; the repository answers as
# public, default branch main, auto-deletion off, no ruleset.
sbp433_new() {
  SBP433_FIX="$WORK/sbp433/$1/fix"
  SBP433_OUT="$WORK/sbp433/$1/out"
  rm -rf "$WORK/sbp433/$1"
  mkdir -p "$SBP433_FIX" "$SBP433_OUT"
  : > "$SBP433_OUT/calls"
  sbp433_fix repos/o/r '{"full_name":"o/r","default_branch":"main","visibility":"public","private":false,"delete_branch_on_merge":false}'
  sbp433_fix repos/o/r/rulesets '[]'
  sbp433_fix apps/github-actions '{"id": 15368, "slug": "github-actions", "name": "GitHub Actions"}'
}
# sbp433_fix <path> <json> / sbp433_err <[METHOD-]path> <status> <message>
sbp433_fix() { printf '%s\n' "$2" > "$SBP433_FIX/${1//\//_}.json"; }
sbp433_err() {
  local key="${1//\//_}"
  rm -f "$SBP433_FIX/$key.json"
  printf '%s %s\n' "$2" "$3" > "$SBP433_FIX/$key.error"
}
sbp433_run() {
  expect "$1" "$2" -- env PATH="$SBP433_BIN:$PATH" SBP433_FIX="$SBP433_FIX" SBP433_OUT="$SBP433_OUT" bash "$SBP" o/r
}

# sbp433_sent <saved body> <jq filter> <expected, compact JSON> <description>
sbp433_sent() {
  TOTAL=$((TOTAL + 1))
  local f="$SBP433_OUT/$1" got=""
  [ -f "$f" ] && got="$(jq -c "$2" "$f" 2>&1 | strip_eol_cr)"
  if [ -f "$f" ] && [ "$got" = "$3" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$4"
    return 0
  fi
  printf '   FAIL %s\n' "$4"
  if [ -f "$f" ]; then
    printf '        %s gives %s, expected %s\n' "$2" "$got" "$3"
  else
    printf '        (no body was sent as %s); calls:\n' "$1"
    sed 's/^/        | /' "$SBP433_OUT/calls"
  fi
  FAILED=$((FAILED + 1))
  return 1
}

# sbp433_no_write <description> — the run called gh, and never to write.
sbp433_no_write() {
  TOTAL=$((TOTAL + 1))
  if [ -s "$SBP433_OUT/calls" ] && ! grep -q -- '--method' "$SBP433_OUT/calls"; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$1"
    return 0
  fi
  printf '   FAIL %s; calls:\n' "$1"
  sed 's/^/        | /' "$SBP433_OUT/calls"
  FAILED=$((FAILED + 1))
  return 1
}

# sbp433_absent <text> <description> — the previous run did not print <text>.
sbp433_absent() {
  TOTAL=$((TOTAL + 1))
  if ! grep -qF -- "$1" <<< "$LAST_OUTPUT"; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$2"
    return 0
  fi
  printf '   FAIL %s\n' "$2"
  printf '%s\n' "$LAST_OUTPUT" | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
  return 1
}

# sbp433_no_esc <description> — the previous run printed no ESC byte.
sbp433_no_esc() {
  TOTAL=$((TOTAL + 1))
  if ! grep -q $'\x1b' <<< "$LAST_OUTPUT"; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$1"
    return 0
  fi
  printf '   FAIL %s\n' "$1"
  printf '%s\n' "$LAST_OUTPUT" | sed -n l | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
  return 1
}

# The checks setup-branch-protection.sh requires (five since WU-IAENG-467),
# written out by hand as the oracle, sorted the way jq sorts strings: by code
# point, so a project's lower-case check name ("build", "lint") sorts after
# all five.
SBP433_OURS='"Data Policy","Framework Validation","Hook Tests","PR Checks","Script Tests"'

section "setup-branch-protection.sh — an existing repository keeps its own protection (WU-IAENG-433, #447)"

new_repo sbp433
mkdir -p .ia-engineering
echo github > .ia-engineering/host

sbp433_new keep
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":true}'
sbp433_fix repos/o/r/branches/develop '{"name":"develop","protected":true}'
# main: "build" is tied to another app (9999), "legacy-ci" is listed in
# contexts alone, and main requires signed commits and is locked. develop
# answers contexts: [] beside a filled checks, a shape the REST docs allow
# (contexts is "closing down"), with "lint" tied to no app.
sbp433_fix repos/o/r/branches/main/protection '{
  "url": "https://api.github.com/repos/o/r/branches/main/protection",
  "required_status_checks": {"url": "u", "strict": false, "contexts": ["build", "Hook Tests", "legacy-ci"], "contexts_url": "u",
    "checks": [{"context": "build", "app_id": 9999}, {"context": "Hook Tests", "app_id": 15368}]},
  "enforce_admins": {"url": "u", "enabled": true},
  "required_pull_request_reviews": {"url": "u", "dismiss_stale_reviews": false, "require_code_owner_reviews": true,
    "required_approving_review_count": 2, "require_last_push_approval": true},
  "required_signatures": {"url": "u", "enabled": true},
  "required_linear_history": {"enabled": true},
  "allow_force_pushes": {"enabled": true},
  "allow_deletions": {"enabled": false},
  "block_creations": {"enabled": false},
  "required_conversation_resolution": {"enabled": true},
  "lock_branch": {"enabled": true},
  "allow_fork_syncing": {"enabled": true}
}'
sbp433_fix repos/o/r/branches/develop/protection '{
  "url": "https://api.github.com/repos/o/r/branches/develop/protection",
  "required_status_checks": {"url": "u", "strict": true, "contexts": [], "contexts_url": "u",
    "checks": [{"context": "lint", "app_id": null}]},
  "enforce_admins": {"url": "u", "enabled": true},
  "required_pull_request_reviews": {"url": "u", "dismiss_stale_reviews": true, "require_code_owner_reviews": false,
    "required_approving_review_count": 1, "require_last_push_approval": false,
    "dismissal_restrictions": {"url": "u", "users_url": "u", "teams_url": "u",
      "users": [{"login": "octocat", "id": 1}], "teams": [], "apps": []},
    "bypass_pull_request_allowances": {"users": [], "teams": [{"slug": "release-team", "id": 2}], "apps": []}},
  "restrictions": {"url": "u", "users_url": "u", "teams_url": "u", "apps_url": "u",
    "users": [{"login": "octocat", "id": 1}], "teams": [{"slug": "release-team", "id": 2}], "apps": [{"slug": "deploy-bot", "id": 3}]},
  "required_linear_history": {"enabled": false},
  "allow_force_pushes": {"enabled": false},
  "allow_deletions": {"enabled": false},
  "block_creations": {"enabled": true},
  "required_conversation_resolution": {"enabled": false},
  "lock_branch": {"enabled": false},
  "allow_fork_syncing": {"enabled": false}
}'
sbp433_fix repos/o/r/rulesets '[
  {"id": 9, "name": "release-branch-protection", "target": "branch", "source_type": "Organization", "source": "o", "enforcement": "active"},
  {"id": 7, "name": "release-branch-protection", "target": "branch", "source_type": "Repository", "source": "o/r", "enforcement": "active"}
]'
# The repository endpoint also answers for the organization's ruleset
# (includes_parents, REST docs), so a script that picked id 9 would read it.
sbp433_fix repos/o/r/rulesets/9 '{"id": 9, "name": "release-branch-protection", "target": "branch", "source_type": "Organization",
  "source": "o", "enforcement": "active", "conditions": {"ref_name": {"include": ["refs/heads/release/*"], "exclude": []}},
  "rules": [{"type": "deletion"}]}'
sbp433_fix repos/o/r/rulesets/7 '{
  "id": 7, "name": "release-branch-protection", "target": "branch", "source_type": "Repository", "source": "o/r",
  "enforcement": "active", "node_id": "n", "created_at": "2026-10-01T00:00:00Z", "updated_at": "2026-10-01T00:00:00Z",
  "current_user_can_bypass": "never",
  "bypass_actors": [],
  "conditions": {"ref_name": {"include": ["refs/heads/release/*", "refs/heads/hotfix/*"], "exclude": []}},
  "rules": [
    {"type": "deletion"},
    {"type": "non_fast_forward"},
    {"type": "pull_request", "parameters": {"required_approving_review_count": 1, "dismiss_stale_reviews_on_push": true,
      "require_code_owner_review": true, "require_last_push_approval": true, "required_review_thread_resolution": true,
      "allowed_merge_methods": ["squash"], "require_extra_approval_for_unattributed_changes": true, "required_reviewers": []}},
    {"type": "required_status_checks", "parameters": {"strict_required_status_checks_policy": true, "do_not_enforce_on_create": true,
      "required_status_checks": [{"context": "release-smoke", "integration_id": 15368}, {"context": "Hook Tests"}]}},
    {"type": "required_signatures"}
  ]
}'
sbp433_run 0 "existing protection: the run completes"
SBP433_MAIN=PUT-repos_o_r_branches_main_protection.json
SBP433_DEV=PUT-repos_o_r_branches_develop_protection.json
SBP433_RS=PUT-repos_o_r_rulesets_7.json
sbp433_sent "$SBP433_MAIN" '[.required_status_checks.checks[] | .context] | sort' "[$SBP433_OURS,\"build\",\"legacy-ci\"]" \
  "main: the required checks are the project's (build, legacy-ci) and the framework's five, each once"
sbp433_sent "$SBP433_MAIN" '.required_status_checks | [has("checks"), has("contexts")]' '[true,false]' \
  "main: the body sends checks alone, never contexts beside it"
sbp433_sent "$SBP433_MAIN" '[.required_status_checks.checks[] | select(.context == "build" or .context == "Hook Tests") | .app_id]' \
  '[9999,15368]' "main: each required check keeps the app it is tied to"
sbp433_sent "$SBP433_MAIN" '[.required_status_checks.checks[] | select(.context == "legacy-ci") | has("app_id")]' \
  '[false]' "main: a check listed in contexts alone is sent with no app, as contexts would"
sbp433_sent "$SBP433_MAIN" '[.required_status_checks.checks[] | select(.context == "Data Policy") | .app_id]' \
  '[15368]' "main: a framework check not yet required is tied to GitHub Actions (apps/github-actions)"
sbp433_sent "$SBP433_MAIN" '[.lock_branch, .allow_fork_syncing]' '[true,true]' "main: lock_branch and allow_fork_syncing stay on"
TOTAL=$((TOTAL + 1))
if [ -e "$SBP433_OUT/POST-repos_o_r_branches_main_protection_required_signatures.json" ] \
  && [ ! -e "$SBP433_OUT/POST-repos_o_r_branches_develop_protection_required_signatures.json" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   main: signed commits are required again after the PUT, develop untouched\n'
else
  printf '   FAIL main: signed commits are not required again after the PUT, or develop got them; calls:\n'
  sed 's/^/        | /' "$SBP433_OUT/calls"
  FAILED=$((FAILED + 1))
fi
sbp433_sent "$SBP433_MAIN" '.enforce_admins' 'true' "main: enforce_admins stays on"
sbp433_sent "$SBP433_MAIN" '.required_pull_request_reviews.required_approving_review_count' '2' "main: 2 required approvals stay 2"
sbp433_sent "$SBP433_MAIN" '.required_pull_request_reviews | [.require_code_owner_reviews, .require_last_push_approval]' '[true,true]' \
  "main: code-owner review and last-push approval stay on"
sbp433_sent "$SBP433_MAIN" '[.required_linear_history, .required_conversation_resolution]' '[true,true]' \
  "main: linear history and conversation resolution stay on"
sbp433_sent "$SBP433_MAIN" '.required_status_checks.strict' 'true' "main: strict is on, the framework's value for main"
sbp433_sent "$SBP433_MAIN" '[.allow_force_pushes, .allow_deletions]' '[false,false]' \
  "main: force-pushes and deletion are refused, the framework's rule over the project's allowance"
sbp433_sent "$SBP433_DEV" '[.required_status_checks.checks[] | .context] | sort' "[$SBP433_OURS,\"lint\"]" \
  "develop: the required checks are the project's (lint, in checks beside contexts: []) and the framework's five"
sbp433_sent "$SBP433_DEV" '[.required_status_checks.checks[] | select(.context == "lint") | .app_id]' \
  '[-1]' "develop: a check tied to no app is sent with -1, any app, as it was"
sbp433_sent "$SBP433_DEV" '.required_status_checks.strict' 'true' "develop: strict the project turned on stays on"
sbp433_sent "$SBP433_DEV" '[.enforce_admins, .required_pull_request_reviews.required_approving_review_count]' '[true,1]' \
  "develop: enforce_admins and 1 required approval stay"
sbp433_sent "$SBP433_DEV" '.restrictions' '{"users":["octocat"],"teams":["release-team"],"apps":["deploy-bot"]}' \
  "develop: push restrictions stay, in the shape the PUT takes"
sbp433_sent "$SBP433_DEV" '.required_pull_request_reviews | [.dismissal_restrictions, .bypass_pull_request_allowances]' \
  '[{"users":["octocat"],"teams":[],"apps":[]},{"users":[],"teams":["release-team"],"apps":[]}]' \
  "develop: who may dismiss reviews and who may bypass them stay as they were"
sbp433_sent "$SBP433_DEV" '.block_creations' 'true' "develop: block_creations stays on"
sbp433_sent "$SBP433_RS" '[.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[] | .context] | sort' \
  "[$SBP433_OURS,\"release-smoke\"]" "release/*: the ruleset's own check (release-smoke) and the framework's five, each once"
sbp433_sent "$SBP433_RS" '[.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[] | select(.context == "release-smoke") | .integration_id]' \
  '[15368]' "release/*: the ruleset's own check keeps the app it must come from"
sbp433_sent "$SBP433_RS" '[.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[] | select(.context == "Hook Tests" or .context == "Data Policy") | .integration_id]' \
  '[null,15368]' "release/*: a check the ruleset has keeps its app (none), a new framework check is tied to GitHub Actions"
sbp433_sent "$SBP433_RS" '.bypass_actors' '[]' "release/*: no bypass is added to a ruleset that has none"
sbp433_sent "$SBP433_RS" '[.rules[] | select(.type == "pull_request") | .parameters | .require_code_owner_review, .require_last_push_approval]' \
  '[true,true]' "release/*: code-owner review and last-push approval stay on"
sbp433_sent "$SBP433_RS" '.conditions.ref_name.include | sort' '["refs/heads/hotfix/*","refs/heads/release/*"]' \
  "release/*: the branches the ruleset already covers stay covered (hotfix/*)"
sbp433_sent "$SBP433_RS" '[.rules[] | select(.type == "pull_request") | .parameters | .allowed_merge_methods, .require_extra_approval_for_unattributed_changes]' \
  '[["squash"],true]' "release/*: the ruleset's other pull_request parameters stay (merge methods, extra approval)"
sbp433_sent "$SBP433_RS" '[.rules[] | select(.type == "required_status_checks") | .parameters.do_not_enforce_on_create]' \
  '[true]' "release/*: the ruleset's other required_status_checks parameters stay (do_not_enforce_on_create)"
TOTAL=$((TOTAL + 1))
if [ -s "$SBP433_OUT/calls" ] && ! grep -qE -- ' (-q|--jq) ' "$SBP433_OUT/calls"; then
  [ -n "$VERBOSE" ] && printf '   ok   no filter is given to gh: jq reads every answer\n'
else
  printf '   FAIL a filter was given to gh, whose engine is not the jq these cases run; calls:\n'
  sed 's/^/        | /' "$SBP433_OUT/calls"
  FAILED=$((FAILED + 1))
fi
TOTAL=$((TOTAL + 1))
if grep -qxF -- "api repos/o/r/rulesets --paginate" "$SBP433_OUT/calls"; then
  [ -n "$VERBOSE" ] && printf '   ok   the ruleset list is read whole (--paginate)\n'
else
  printf '   FAIL the ruleset list is not read with --paginate; calls:\n'
  sed 's/^/        | /' "$SBP433_OUT/calls"
  FAILED=$((FAILED + 1))
fi
sbp433_sent "$SBP433_RS" '[.rules[] | select(.type == "pull_request") | .parameters | .required_approving_review_count, .required_review_thread_resolution]' \
  '[1,true]' "release/*: 1 required approval and thread resolution stay"
sbp433_sent "$SBP433_RS" '[.rules[] | .type] | sort' '["deletion","non_fast_forward","pull_request","required_signatures","required_status_checks"]' \
  "release/*: a rule the project added (required_signatures) stays"
sbp433_sent "$SBP433_RS" '[.name, .enforcement, (.conditions.ref_name.include | index("refs/heads/release/*") != null)]' \
  '["release-branch-protection","active",true]' "release/*: the repository's ruleset is updated, not the organization's"
TOTAL=$((TOTAL + 1))
if [ ! -e "$SBP433_OUT/POST-repos_o_r_rulesets.json" ] && [ ! -e "$SBP433_OUT/PUT-repos_o_r_rulesets_9.json" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   release/*: no second ruleset is created and the organization ruleset is not written\n'
else
  printf '   FAIL release/*: a second ruleset was created, or the organization ruleset was written\n'
  FAILED=$((FAILED + 1))
fi
expect_output "kept on main: required checks of its own: build"
expect_output "signed commits"
expect_output "-> develop (strict: true)"

# A branch with no protection, and no ruleset yet: the body is the one this
# script sent before WU-IAENG-433 (the heredoc of 75765ba, written out by hand
# here), with the checks in `checks` instead of `contexts`, each tied to
# GitHub Actions. Compared key-sorted.
sbp433_new fresh
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":false}'
sbp433_err repos/o/r/branches/main/protection 404 "Branch not protected"
sbp433_err repos/o/r/branches/develop 404 "Branch not found"
sbp433_run 0 "no protection and no ruleset yet: the run completes"
SBP433_CANON='walk(if type == "array" then sort elif type == "object" then (to_entries | sort_by(.key) | from_entries) else . end)'
sbp433_sent PUT-repos_o_r_branches_main_protection.json "$SBP433_CANON" \
  "$(jq -cn "{required_status_checks: {strict: true,
      checks: ([$SBP433_OURS] | map({context: ., app_id: 15368}))}, enforce_admins: false,
    required_pull_request_reviews: {required_approving_review_count: 0, dismiss_stale_reviews: true},
    restrictions: null, allow_force_pushes: false, allow_deletions: false} | $SBP433_CANON" | strip_eol_cr)" \
  "no protection: main gets the framework's rules, each check tied to GitHub Actions"
sbp433_sent POST-repos_o_r_rulesets.json '[.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[] | .integration_id] | unique' \
  '[15368]' "no ruleset yet: each framework check of the new one is tied to GitHub Actions"

# After the PUT the required checks are read back. Here GitHub answers that
# "Data Policy" is tied to another app and "PR Checks" is not required: the run
# stops, names both, and says what was already applied.
sbp433_new readback
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":false}'
sbp433_err repos/o/r/branches/main/protection 404 "Branch not protected"
sbp433_err repos/o/r/branches/develop 404 "Branch not found"
sbp433_fix repos/o/r/branches/main/protection/required_status_checks "$(jq -cn "{strict: true, contexts: [$SBP433_OURS],
  checks: ([$SBP433_OURS] | map(select(. != \"PR Checks\") | {context: ., app_id: (if . == \"Data Policy\" then 1 else 15368 end)}))}")"
sbp433_run 1 "a required check GitHub did not keep as sent: the run stops"
expect_output "GitHub did not keep these required checks of main as sent:"
expect_output "PR Checks (missing)"
expect_output "Data Policy (app changed)"
expect_output "The new protection of main is already written: check it in"
expect_output "Already applied before the refusal: main."

# A check name with an ESC sequence in it, as GitHub would return one: the
# kept line prints it without the control byte (#293 class).
sbp433_new esc
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":true}'
sbp433_fix repos/o/r/branches/main/protection '{"required_status_checks": {"strict": true, "contexts": ["e2e\u001b[2J"],
  "checks": [{"context": "e2e\u001b[2J", "app_id": 15368}]}}'
sbp433_err repos/o/r/branches/develop 404 "Branch not found"
sbp433_run 0 "a check name with an ESC in it: the run completes"
expect_output "kept on main: required checks of its own: e2e[2J"
sbp433_no_esc "a check name with an ESC in it reaches the terminal without the ESC"
sbp433_sent POST-repos_o_r_rulesets.json '[.conditions.ref_name.include, .bypass_actors]' \
  '[["refs/heads/release/*"],[{"actor_id":5,"actor_type":"RepositoryRole","bypass_mode":"always"}]]' \
  "no ruleset yet: the new one targets release/* and gives the admin role its bypass"

section "setup-branch-protection.sh — the six names PR Checks replaced are retired (WU-IAENG-467, #559)"

# A repository protected before WU-IAENG-467 requires the six short checks by
# name, and no workflow reports them any more: every Pull Request would wait
# on them for ever. The run removes exactly those six (RETIRED_CHECKS), in the
# write that requires PR Checks. A name of the project's own survives, and a
# second run, against what the first one wrote, sends the same bodies again:
# it changes nothing. The fake gh is the one above, which refuses a filter
# and a protection body with both `contexts` and `checks`, as GitHub does.
sbp433_new retire
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":true}'
sbp433_fix repos/o/r/branches/develop '{"name":"develop","protected":true}'
# The protection v0.0.16 wrote, as GitHub's GET answers it: its ten names tied
# to GitHub Actions and the project's own "build" tied to another app; and its
# release ruleset, with a "release-smoke" of the project's own.
SBP467_TEN='"PR Compliance","Work Unit Exists","Employee Trailer","Shellcheck Adapters","Validate Workflow YAML","Hook Tests","Script Tests","PR Size","Framework Validation","Data Policy"'
sbp467_prot() { # <strict>
  jq -cn --argjson strict "$1" "([$SBP467_TEN] | map({context: ., app_id: 15368})) + [{context: \"build\", app_id: 9999}]
    | {required_status_checks: {url: \"u\", strict: \$strict, contexts_url: \"u\", contexts: map(.context), checks: .},
       enforce_admins: {url: \"u\", enabled: false}, required_signatures: {url: \"u\", enabled: false},
       required_pull_request_reviews: {url: \"u\", dismiss_stale_reviews: true, required_approving_review_count: 0},
       allow_force_pushes: {enabled: false}, allow_deletions: {enabled: false}}" | strip_eol_cr
}
sbp433_fix repos/o/r/branches/main/protection "$(sbp467_prot true)"
sbp433_fix repos/o/r/branches/develop/protection "$(sbp467_prot false)"
sbp433_fix repos/o/r/rulesets '[{"id": 7, "name": "release-branch-protection", "target": "branch", "source_type": "Repository", "source": "o/r", "enforcement": "active"}]'
sbp433_fix repos/o/r/rulesets/7 "$(jq -cn "{id: 7, name: \"release-branch-protection\", target: \"branch\", source_type: \"Repository\",
  source: \"o/r\", enforcement: \"active\", bypass_actors: [{actor_id: 5, actor_type: \"RepositoryRole\", bypass_mode: \"always\"}],
  conditions: {ref_name: {include: [\"refs/heads/release/*\"], exclude: []}},
  rules: [{type: \"deletion\"}, {type: \"non_fast_forward\"},
    {type: \"pull_request\", parameters: {required_approving_review_count: 0, dismiss_stale_reviews_on_push: true}},
    {type: \"required_status_checks\", parameters: {strict_required_status_checks_policy: true,
      required_status_checks: ([$SBP467_TEN, \"release-smoke\"] | map({context: ., integration_id: 15368}))}}]}" | strip_eol_cr)"
SBP467_SIX="PR Compliance, Work Unit Exists, Employee Trailer, Shellcheck Adapters, Validate Workflow YAML, PR Size"
sbp433_run 0 "the six old names required: the run completes"
SBP433_MAIN=PUT-repos_o_r_branches_main_protection.json
SBP433_DEV=PUT-repos_o_r_branches_develop_protection.json
SBP433_RS=PUT-repos_o_r_rulesets_7.json
sbp433_sent "$SBP433_MAIN" '[.required_status_checks.checks[] | .context] | sort' "[$SBP433_OURS,\"build\"]" \
  "main: PR Checks is required, the six old names are not, and the project's build survives"
sbp433_sent "$SBP433_MAIN" '[.required_status_checks.checks[] | select(.context == "PR Checks" or .context == "build") | .app_id]' \
  '[9999,15368]' "main: build keeps its app, PR Checks is tied to GitHub Actions"
sbp433_sent "$SBP433_DEV" '[.required_status_checks.checks[] | .context] | sort' "[$SBP433_OURS,\"build\"]" \
  "develop: PR Checks is required, the six old names are not, and build survives"
sbp433_sent "$SBP433_DEV" '.required_status_checks.strict' 'false' "develop: strict stays off"
sbp433_sent "$SBP433_RS" '[.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[] | .context] | sort' \
  "[$SBP433_OURS,\"release-smoke\"]" "release/*: PR Checks is required, the six old names are not, and release-smoke survives"
expect_output "retired on main, replaced by PR Checks: $SBP467_SIX"
expect_output "retired on develop, replaced by PR Checks: $SBP467_SIX"
expect_output "retired on release/*, replaced by PR Checks: $SBP467_SIX"
expect_output "kept on main: required checks of its own: build. retired on main"
sbp433_absent "required checks of its own: build, " "a retired name is not reported as a check of the project's own"

# The second run reads what the first one wrote, as GitHub's GET answers it.
SBP467_FIRST="$SBP433_OUT"
sbp467_as_get() { # <PUT body> — the protection GitHub answers after that PUT
  jq -c '{required_status_checks: {url: "u", strict: .required_status_checks.strict, contexts_url: "u",
      contexts: [.required_status_checks.checks[] | .context], checks: .required_status_checks.checks},
    enforce_admins: {url: "u", enabled: .enforce_admins},
    required_pull_request_reviews: (.required_pull_request_reviews + {url: "u"}),
    allow_force_pushes: {enabled: .allow_force_pushes}, allow_deletions: {enabled: .allow_deletions}}' "$1" | strip_eol_cr
}
sbp433_new retire-again
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":true}'
sbp433_fix repos/o/r/branches/develop '{"name":"develop","protected":true}'
sbp433_fix repos/o/r/branches/main/protection "$(sbp467_as_get "$SBP467_FIRST/$SBP433_MAIN")"
sbp433_fix repos/o/r/branches/develop/protection "$(sbp467_as_get "$SBP467_FIRST/$SBP433_DEV")"
sbp433_fix repos/o/r/rulesets '[{"id": 7, "name": "release-branch-protection", "target": "branch", "source_type": "Repository", "source": "o/r", "enforcement": "active"}]'
sbp433_fix repos/o/r/rulesets/7 "$(jq -c '. + {id: 7, source_type: "Repository", source: "o/r"}' "$SBP467_FIRST/$SBP433_RS" | strip_eol_cr)"
sbp433_run 0 "a second run, against what the first one wrote: the run completes"
sbp433_absent "retired on" "a second run retires nothing"
for f in "$SBP433_MAIN" "$SBP433_DEV" "$SBP433_RS"; do
  sbp433_sent "$f" '.' "$(jq -c . "$SBP467_FIRST/$f" | strip_eol_cr)" "a second run sends $f as the first one did: nothing changes"
done

# --only develop: the order of gestures retires the six names on develop
# first, and on main and release/* at the release. Everything is read; only
# develop is written.
sbp433_new only-develop
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":true}'
sbp433_fix repos/o/r/branches/develop '{"name":"develop","protected":true}'
sbp433_fix repos/o/r/branches/main/protection "$(sbp467_prot true)"
sbp433_fix repos/o/r/branches/develop/protection "$(sbp467_prot false)"
sbp433_fix repos/o/r/rulesets '[]'
expect 0 "--only develop: the run completes" -- \
  env PATH="$SBP433_BIN:$PATH" SBP433_FIX="$SBP433_FIX" SBP433_OUT="$SBP433_OUT" bash "$SBP" o/r --only develop
expect_output "-> main: not written (--only develop)."
expect_output "-> release/* (ruleset): not written (--only develop)."
expect_output "retired on develop, replaced by PR Checks: $SBP467_SIX"
sbp433_sent "$SBP433_DEV" '[.required_status_checks.checks[] | .context] | sort' "[$SBP433_OURS,\"build\"]" \
  "--only develop: develop requires PR Checks and no longer the six old names"
TOTAL=$((TOTAL + 1))
SBP467_CALLS="$(cat "$SBP433_OUT/calls")"
if grep -qF -- 'api repos/o/r/branches/main/protection' <<< "$SBP467_CALLS" \
   && ! grep -qE -- '--method (PUT|POST) .*(branches/main/|rulesets)' <<< "$SBP467_CALLS"; then
  [ -n "$VERBOSE" ] && printf '   ok   --only develop: main is read and not written, the ruleset is not written\n'
else
  printf '   FAIL --only develop: main was not read, or main or the ruleset was written; calls:\n'
  printf '%s\n' "$SBP467_CALLS" | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
fi
# The banner says what is written besides the target (CR-467-08): the
# repository setting is still turned off when it is on.
expect_output "Configuring branch protection on o/r for: develop only (--only); the other targets are read, not written. Automatic head-branch deletion is still turned off if it is on"
sbp433_absent "the rest is read, not written" "--only: the banner does not say that nothing else is written"

# --only names a branch that does not exist: the one target asked for cannot
# be written, so the run stops, non-zero, before any write.
sbp433_new only-missing
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":true}'
sbp433_fix repos/o/r/branches/main/protection "$(sbp467_prot true)"
sbp433_err repos/o/r/branches/develop 404 "Branch not found"
expect 1 "--only develop where develop does not exist: the run refuses" -- \
  env PATH="$SBP433_BIN:$PATH" SBP433_FIX="$SBP433_FIX" SBP433_OUT="$SBP433_OUT" bash "$SBP" o/r --only develop
expect_output "--only develop, and branch 'develop' does not exist on o/r. Nothing was changed."
sbp433_absent "Done." "--only develop where develop does not exist: the run does not say it is done"
sbp433_no_write "--only develop where develop does not exist: nothing is written"
# Without --only, a missing develop is still skipped, as before.
sbp433_new missing-no-only
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":true}'
sbp433_fix repos/o/r/branches/main/protection "$(sbp467_prot true)"
sbp433_err repos/o/r/branches/develop 404 "Branch not found"
sbp433_run 0 "develop does not exist and no --only: the run completes"
expect_output "-> develop: branch not found on remote, skipped."

# A retired name tied to another app is a project's own check that shares
# the name: it is kept (SEC-IAENG-467-07). One tied to GitHub Actions, to no
# app, or listed in contexts alone is the framework's, and it is dropped. On
# main and on the release/* ruleset. The oracle is the framework's five and
# the kept PR Size, written out in jq's sort order.
SBP467_WITH_SIZE='["Data Policy","Framework Validation","Hook Tests","PR Checks","PR Size","Script Tests"]'
sbp433_new retire-foreign
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":true}'
sbp433_err repos/o/r/branches/develop 404 "Branch not found"
sbp433_fix repos/o/r/branches/main/protection '{
  "required_status_checks": {"url": "u", "strict": true, "contexts_url": "u",
    "contexts": ["PR Compliance", "PR Size", "Work Unit Exists", "Employee Trailer"],
    "checks": [{"context": "PR Compliance", "app_id": 15368}, {"context": "PR Size", "app_id": 9999},
      {"context": "Work Unit Exists", "app_id": null}]},
  "enforce_admins": {"url": "u", "enabled": false},
  "required_pull_request_reviews": {"url": "u", "dismiss_stale_reviews": true, "required_approving_review_count": 0},
  "allow_force_pushes": {"enabled": false}, "allow_deletions": {"enabled": false}
}'
sbp433_fix repos/o/r/rulesets '[{"id": 7, "name": "release-branch-protection", "target": "branch", "source_type": "Repository", "source": "o/r", "enforcement": "active"}]'
sbp433_fix repos/o/r/rulesets/7 '{"id": 7, "name": "release-branch-protection", "target": "branch", "source_type": "Repository",
  "source": "o/r", "enforcement": "active", "bypass_actors": [{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "always"}],
  "conditions": {"ref_name": {"include": ["refs/heads/release/*"], "exclude": []}},
  "rules": [{"type": "deletion"}, {"type": "non_fast_forward"},
    {"type": "pull_request", "parameters": {"required_approving_review_count": 0, "dismiss_stale_reviews_on_push": true}},
    {"type": "required_status_checks", "parameters": {"strict_required_status_checks_policy": true,
      "required_status_checks": [{"context": "PR Size", "integration_id": 9999}, {"context": "PR Compliance", "integration_id": 15368},
        {"context": "Shellcheck Adapters"}]}}]}'
sbp433_run 0 "retired names tied to another app: the run completes"
sbp433_sent "$SBP433_MAIN" '[.required_status_checks.checks[] | .context] | sort' "$SBP467_WITH_SIZE" \
  "main: PR Size tied to another app is kept; tied to GitHub Actions, to no app or in contexts alone, a retired name is dropped"
sbp433_sent "$SBP433_MAIN" '[.required_status_checks.checks[] | select(.context == "PR Size") | .app_id]' '[9999]' \
  "main: the kept PR Size keeps its app"
sbp433_sent "$SBP433_RS" '[.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[] | .context] | sort' \
  "$SBP467_WITH_SIZE" "release/*: PR Size tied to another app is kept; tied to GitHub Actions or to no app, a retired name is dropped"
sbp433_sent "$SBP433_RS" '[.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[] | select(.context == "PR Size") | .integration_id]' \
  '[9999]' "release/*: the kept PR Size keeps its app"
expect_output "kept on main: required checks of its own: PR Size. retired on main, replaced by PR Checks: PR Compliance, Work Unit Exists, Employee Trailer"
expect_output "kept on release/*: required checks of its own: PR Size. retired on release/*, replaced by PR Checks: PR Compliance, Shellcheck Adapters"

sbp433_new only-unknown
expect 1 "--only with a target it does not know: the run refuses" -- \
  env PATH="$SBP433_BIN:$PATH" SBP433_FIX="$SBP433_FIX" SBP433_OUT="$SBP433_OUT" bash "$SBP" o/r --only staging
expect_output "--only takes main, develop or release, not 'staging'. Nothing was changed."
TOTAL=$((TOTAL + 1))
if [ ! -s "$SBP433_OUT/calls" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   --only with an unknown target: no call to GitHub is made\n'
else
  printf '   FAIL --only with an unknown target: the script called gh; calls:\n'
  sed 's/^/        | /' "$SBP433_OUT/calls"
  FAILED=$((FAILED + 1))
fi

# A second --only is refused like a second repository (QA, DEF-586-05): the
# last one must not win silently.
sbp433_new only-twice
expect 1 "--only given twice: the run refuses" -- \
  env PATH="$SBP433_BIN:$PATH" SBP433_FIX="$SBP433_FIX" SBP433_OUT="$SBP433_OUT" bash "$SBP" o/r --only develop --only main
expect_output "one --only only, not 'develop' and 'main'. Nothing was changed."
TOTAL=$((TOTAL + 1))
if [ ! -s "$SBP433_OUT/calls" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   --only given twice: no call to GitHub is made\n'
else
  printf '   FAIL --only given twice: the script called gh; calls:\n'
  sed 's/^/        | /' "$SBP433_OUT/calls"
  FAILED=$((FAILED + 1))
fi

# The two lists are checked against each other before anything is read: a
# copy of the script whose REQUIRED_CHECKS lacks PR Checks, or also requires
# a retired name, refuses and calls nothing.
mkdir -p "$WORK/sbp467-mut"
sed '/^REQUIRED_CHECKS=(/,/^)/{/"PR Checks"/d}' "$SBP" > "$WORK/sbp467-mut/no-replacement.sh"
sed -E 's/^REQUIRED_CHECKS=[(]$/&\n  "PR Size"/' "$SBP" > "$WORK/sbp467-mut/both.sh"
for m in no-replacement both; do
  sbp433_new "mut-$m"
  expect 1 "a script whose lists disagree ($m) refuses" -- \
    env PATH="$SBP433_BIN:$PATH" SBP433_FIX="$SBP433_FIX" SBP433_OUT="$SBP433_OUT" bash "$WORK/sbp467-mut/$m.sh" o/r
  case "$m" in
    no-replacement) expect_output "replaced by 'PR Checks', which is not in REQUIRED_CHECKS. Nothing was changed." ;;
    both) expect_output "'PR Size' is both required and retired. Nothing was changed." ;;
  esac
  TOTAL=$((TOTAL + 1))
  if [ ! -s "$SBP433_OUT/calls" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s: no call to GitHub is made\n' "$m"
  else
    printf '   FAIL %s: the script called gh; calls:\n' "$m"
    sed 's/^/        | /' "$SBP433_OUT/calls"
    FAILED=$((FAILED + 1))
  fi
done

section "setup-branch-protection.sh — the default branch, and reads that fail (WU-IAENG-433, #447)"

# A default branch other than main or develop would stay unprotected while
# the run says Done: the script refuses before any write and names it.
sbp433_new master
sbp433_fix repos/o/r '{"full_name":"o/r","default_branch":"master","visibility":"public","private":false,"delete_branch_on_merge":false}'
sbp433_fix repos/o/r/branches/master '{"name":"master","protected":false}'
sbp433_err repos/o/r/branches/main 404 "Branch not found"
sbp433_err repos/o/r/branches/develop 404 "Branch not found"
sbp433_run 1 "default branch master: the run refuses"
expect_output "The default branch of o/r is 'master'"
sbp433_no_write "default branch master: nothing is written"

# Every read happens before the first write: a read that fails stops the run
# with nothing changed, never reported as a branch that does not exist.
sbp433_new branch-read
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":false}'
sbp433_err repos/o/r/branches/main/protection 404 "Branch not protected"
sbp433_err repos/o/r/branches/develop 502 "Server Error"
sbp433_run 1 "a failed branch read: the run refuses"
expect_output "cannot read branch 'develop' of o/r"
sbp433_no_write "a failed branch read: main is not written either"

sbp433_new ruleset-read
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":false}'
sbp433_err repos/o/r/branches/main/protection 404 "Branch not protected"
sbp433_err repos/o/r/branches/develop 404 "Branch not found"
# No HTTP answer: stdout is empty, so a read taken for "no ruleset" would
# create a second one. The message carries an ESC, which is not printed.
sbp433_err repos/o/r/rulesets net $'error connecting to api.github.com\x1b[2J'
sbp433_run 1 "a failed ruleset read: the run refuses"
expect_output "cannot read the rulesets of o/r"
sbp433_no_write "a failed ruleset read: nothing is written"
sbp433_no_esc "a failed ruleset read: GitHub's message reaches the terminal without its ESC"

# A read that succeeds with no body (gh prints nothing for an HTTP 204, and
# jq nothing for empty input) is a failed read, never an empty protection.
sbp433_new empty-answer
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":true}'
: > "$SBP433_FIX/repos_o_r_branches_main_protection.json"
sbp433_err repos/o/r/branches/develop 404 "Branch not found"
sbp433_run 1 "a protection read with no body: the run refuses"
expect_output "the answer is not a JSON object"
sbp433_no_write "a protection read with no body: nothing is written"

# The ruleset id goes into an API path: anything but a number is refused.
sbp433_new ruleset-id
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":false}'
sbp433_err repos/o/r/branches/main/protection 404 "Branch not protected"
sbp433_err repos/o/r/branches/develop 404 "Branch not found"
sbp433_fix repos/o/r/rulesets '[{"id": "7/../../x", "name": "release-branch-protection", "source_type": "Repository"}]'
sbp433_run 1 "a ruleset id that is not a number: the run refuses"
expect_output "the id of release-branch-protection is not a number"
sbp433_no_write "a ruleset id that is not a number: nothing is written"

# Every other read before the first write fails closed too: the repository,
# its default branch, the GitHub Actions app and an existing ruleset.
sbp433_new repo-read
sbp433_err repos/o/r 500 "Internal Server Error"
sbp433_run 1 "a failed repository read: the run refuses"
expect_output "cannot read the repository o/r. GitHub answered:"
sbp433_no_write "a failed repository read: nothing is written"

sbp433_new no-default
sbp433_fix repos/o/r '{"full_name":"o/r","visibility":"public","private":false,"delete_branch_on_merge":false}'
sbp433_run 1 "a repository answer that names no default branch: the run refuses"
expect_output "cannot read the default branch of o/r"
sbp433_no_write "a repository answer that names no default branch: nothing is written"

sbp433_new apps-read
sbp433_err apps/github-actions net "error connecting to api.github.com"
sbp433_run 1 "a failed read of the GitHub Actions app: the run refuses"
expect_output "cannot read the GitHub Actions app (apps/github-actions). GitHub answered:"
sbp433_no_write "a failed read of the GitHub Actions app: nothing is written"

sbp433_new ruleset-get
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":false}'
sbp433_err repos/o/r/branches/main/protection 404 "Branch not protected"
sbp433_err repos/o/r/branches/develop 404 "Branch not found"
sbp433_fix repos/o/r/rulesets '[{"id": 7, "name": "release-branch-protection", "target": "branch", "source_type": "Repository"}]'
sbp433_err repos/o/r/rulesets/7 500 "Internal Server Error"
sbp433_run 1 "a failed read of the existing ruleset: the run refuses"
expect_output "cannot read the ruleset release-branch-protection of o/r"
sbp433_no_write "a failed read of the existing ruleset: nothing is written"

# A 403 for missing rights is not the plan refusal: telling someone without
# admin rights to make a private repository public would be wrong advice.
sbp433_new no-admin
sbp433_fix repos/o/r '{"full_name":"o/r","default_branch":"main","visibility":"private","private":true,"delete_branch_on_merge":false}'
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":true}'
sbp433_err repos/o/r/branches/main/protection 403 "Must have admin rights to Repository."
sbp433_run 1 "a 403 for missing admin rights: the run refuses"
expect_output "cannot read the protection of branch 'main' of o/r"
expect_output "Must have admin rights to Repository."
sbp433_absent "GitHub refuses branch protection" "a 403 for missing admin rights is not reported as the plan refusal"
sbp433_no_write "a 403 for missing admin rights: nothing is written"

# A read that succeeds with a body jq cannot parse fails closed too, before
# any write. Above all the ruleset list: taken for "no ruleset", it would
# create a second one after main and develop were written.
sbp433_new garbled-rulesets
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":false}'
sbp433_err repos/o/r/branches/main/protection 404 "Branch not protected"
sbp433_fix repos/o/r/branches/develop '{"name":"develop","protected":false}'
sbp433_err repos/o/r/branches/develop/protection 404 "Branch not protected"
sbp433_fix repos/o/r/rulesets '<html>rate limited</html>'
sbp433_run 1 "a ruleset list jq cannot read: the run refuses"
expect_output "cannot read the rulesets of o/r: jq could not read the answer"
sbp433_no_write "a ruleset list jq cannot read: nothing is written, no second ruleset"

sbp433_new garbled-protection
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":true}'
sbp433_fix repos/o/r/branches/main/protection '{"required_status_checks": '
sbp433_run 1 "a protection jq cannot read: the run refuses"
expect_output "the protection of branch 'main' of o/r: jq could not read the answer"
sbp433_no_write "a protection jq cannot read: nothing is written"

sbp433_new garbled-repo
sbp433_fix repos/o/r '<html></html>'
sbp433_run 1 "a repository answer jq cannot read: the run refuses"
expect_output "cannot read the repository o/r: jq could not read the answer"
sbp433_no_write "a repository answer jq cannot read: nothing is written"

sbp433_new garbled-apps
sbp433_fix apps/github-actions '{"id": '
sbp433_run 1 "an Actions app answer jq cannot read: the run refuses"
expect_output "cannot read the GitHub Actions app (apps/github-actions): jq could not read the answer"
sbp433_no_write "an Actions app answer jq cannot read: nothing is written"

# An app id that is not an integer would be sent as the app of every new
# framework check.
sbp433_new app-not-integer
sbp433_fix apps/github-actions '{"id": 1.5, "slug": "github-actions"}'
sbp433_run 1 "an Actions app id that is not an integer: the run refuses"
expect_output "its id is not a number"
sbp433_no_write "an Actions app id that is not an integer: nothing is written"

section "setup-branch-protection.sh — writes, read-backs and the tools it needs (WU-IAENG-433)"

# A write GitHub refuses for another reason than the plan: the run stops and
# names what was already applied.
sbp433_new write-422
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":false}'
sbp433_err repos/o/r/branches/main/protection 404 "Branch not protected"
sbp433_fix repos/o/r/branches/develop '{"name":"develop","protected":false}'
sbp433_err repos/o/r/branches/develop/protection 404 "Branch not protected"
sbp433_err PUT-repos/o/r/branches/develop/protection 422 "Validation Failed"
sbp433_run 1 "a write refused with a 422 after another succeeded: the run stops"
expect_output "FAILED: GitHub refused the change to develop. It answered:"
expect_output "Already applied before the refusal: main."
sbp433_absent "GitHub refuses branch protection" "a 422 is not reported as the plan refusal"
sbp433_absent "cannot read back" "after a refused write the run stops at once"

# The read-back of the required checks fails: said, with what was applied.
sbp433_new readback-read
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":false}'
sbp433_err repos/o/r/branches/main/protection 404 "Branch not protected"
sbp433_err repos/o/r/branches/develop 404 "Branch not found"
sbp433_err repos/o/r/branches/main/protection/required_status_checks 500 "Internal Server Error"
sbp433_run 1 "a failed read-back of the required checks: the run stops"
expect_output "cannot read back the required checks of main."
expect_output "The new protection of main is already written: check it in"
expect_output "Already applied before the refusal: main."

# Automatic head-branch deletion on: its value is read with the repository,
# before any write; it is turned off through the same write path, then read
# back.
sbp433_new auto-delete
sbp433_fix repos/o/r '{"full_name":"o/r","default_branch":"main","visibility":"public","private":false,"delete_branch_on_merge":true}'
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":false}'
sbp433_err repos/o/r/branches/main/protection 404 "Branch not protected"
sbp433_err repos/o/r/branches/develop 404 "Branch not found"
sbp433_run 0 "automatic head-branch deletion on: the run turns it off"
sbp433_sent PATCH-repos_o_r.json '.' '{"delete_branch_on_merge":false}' "the PATCH turns automatic head-branch deletion off"
expect_output "turned off (was: true)."

sbp433_new auto-delete-kept
sbp433_fix repos/o/r '{"full_name":"o/r","default_branch":"main","visibility":"public","private":false,"delete_branch_on_merge":true}'
sbp433_fix repos/o/r.after-patch '{"full_name":"o/r","default_branch":"main","visibility":"public","private":false,"delete_branch_on_merge":true}'
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":false}'
sbp433_err repos/o/r/branches/main/protection 404 "Branch not protected"
sbp433_err repos/o/r/branches/develop 404 "Branch not found"
sbp433_run 1 "automatic head-branch deletion still on after the PATCH: the run stops"
expect_output "delete_branch_on_merge is still 'true' after the update."
expect_output "Already applied before the refusal: main, release/*, automatic head-branch deletion."

# The read-back of automatic head-branch deletion fails, or answers what jq
# cannot read: said as such, never taken for a value.
sbp433_new auto-delete-unread
sbp433_fix repos/o/r '{"full_name":"o/r","default_branch":"main","visibility":"public","private":false,"delete_branch_on_merge":true}'
sbp433_err repos/o/r.after-patch 502 "Server Error"
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":false}'
sbp433_err repos/o/r/branches/main/protection 404 "Branch not protected"
sbp433_err repos/o/r/branches/develop 404 "Branch not found"
sbp433_run 1 "a failed read-back of automatic head-branch deletion: the run stops"
expect_output "cannot read back automatic head-branch deletion."
expect_output "gh: Server Error (HTTP 502)"

sbp433_new auto-delete-garbled
sbp433_fix repos/o/r '{"full_name":"o/r","default_branch":"main","visibility":"public","private":false,"delete_branch_on_merge":true}'
sbp433_fix repos/o/r.after-patch '<html></html>'
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":false}'
sbp433_err repos/o/r/branches/main/protection 404 "Branch not protected"
sbp433_err repos/o/r/branches/develop 404 "Branch not found"
sbp433_run 1 "a read-back of automatic head-branch deletion jq cannot read: the run stops"
expect_output "cannot read back automatic head-branch deletion: jq could not read the answer."

# The read-back of the required checks answers what jq cannot read.
sbp433_new readback-garbled
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":false}'
sbp433_err repos/o/r/branches/main/protection 404 "Branch not protected"
sbp433_err repos/o/r/branches/develop 404 "Branch not found"
sbp433_fix repos/o/r/branches/main/protection/required_status_checks '{"checks": ['
sbp433_run 1 "a read-back of the required checks jq cannot read: the run stops"
expect_output "cannot read back the required checks of main: jq could not read the answer."

# "Any app" (-1, from a check GitHub returned with no app): GitHub may answer
# it back with no app or with -1, and the run goes on; tied to an app, it was
# not kept as sent.
sbp433_new any-app-kept
SBP433_ANY='{"required_status_checks": {"strict": true, "contexts": ["lint"], "checks": [{"context": "lint", "app_id": null}]}}'
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":true}'
sbp433_fix repos/o/r/branches/main/protection "$SBP433_ANY"
sbp433_err repos/o/r/branches/develop 404 "Branch not found"
sbp433_fix repos/o/r/branches/main/protection/required_status_checks "$(jq -cn "{strict: true,
  checks: ([{context: \"lint\", app_id: null}] + ([$SBP433_OURS] | map({context: ., app_id: 15368})))}")"
sbp433_run 0 "a check sent as any app comes back with no app: the run completes"

sbp433_new any-app-moved
SBP433_ANY='{"required_status_checks": {"strict": true, "contexts": ["lint"], "checks": [{"context": "lint", "app_id": null}]}}'
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":true}'
sbp433_fix repos/o/r/branches/main/protection "$SBP433_ANY"
sbp433_err repos/o/r/branches/develop 404 "Branch not found"
sbp433_fix repos/o/r/branches/main/protection/required_status_checks "$(jq -cn "{strict: true,
  checks: ([{context: \"lint\", app_id: 42}] + ([$SBP433_OURS] | map({context: ., app_id: 15368})))}")"
sbp433_run 1 "a check sent as any app comes back tied to an app: the run stops"
expect_output "lint (app changed)"

# Without jq the script cannot read what a repository enforces: it says so
# before any call to GitHub. The PATH keeps every other tool: each directory
# that holds jq is replaced by links to its other entries.
sbp433_new nojq
SBP433_NOJQ=""
_i433=0
IFS=: read -ra _dirs433 <<< "$PATH"
for _d433 in "${_dirs433[@]}"; do
  if [ -e "$_d433/jq" ] || [ -e "$_d433/jq.exe" ]; then
    _i433=$((_i433 + 1))
    mkdir -p "$WORK/nojq-433-$_i433"
    for _f433 in "$_d433"/*; do
      case "${_f433##*/}" in jq | jq.exe) ;; *) ln -s "$_f433" "$WORK/nojq-433-$_i433/" 2>/dev/null ;; esac
    done
    SBP433_NOJQ="$SBP433_NOJQ${SBP433_NOJQ:+:}$WORK/nojq-433-$_i433"
  else
    SBP433_NOJQ="$SBP433_NOJQ${SBP433_NOJQ:+:}$_d433"
  fi
done
TOTAL=$((TOTAL + 1))
if PATH="$SBP433_NOJQ" command -v jq > /dev/null 2>&1; then
  printf '   FAIL the fixture PATH still finds jq\n'
  FAILED=$((FAILED + 1))
else
  [ -n "$VERBOSE" ] && printf '   ok   the fixture PATH has no jq\n'
fi
expect 1 "without jq: the run refuses" -- \
  env PATH="$SBP433_BIN:$SBP433_NOJQ" SBP433_FIX="$SBP433_FIX" SBP433_OUT="$SBP433_OUT" bash "$SBP" o/r
expect_output "setup-branch-protection.sh needs jq to read GitHub's answers"
expect_output "Windows (Git for Windows does not include it): winget install jqlang.jq"
TOTAL=$((TOTAL + 1))
if [ ! -s "$SBP433_OUT/calls" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   without jq: no call to GitHub is made\n'
else
  printf '   FAIL without jq, the script called gh; calls:\n'
  sed 's/^/        | /' "$SBP433_OUT/calls"
  FAILED=$((FAILED + 1))
fi

section "setup-branch-protection.sh — a private repository on GitHub Free (WU-IAENG-433, #448)"

# GitHub answers 403 to a protection read or write on a private repository
# whose plan has no branch protection. The run says so in plain words and
# changes nothing.
SBP433_UPGRADE="Upgrade to GitHub Pro or make this repository public to enable this feature."
sbp433_new free
sbp433_fix repos/o/r '{"full_name":"o/r","default_branch":"main","visibility":"private","private":true,"delete_branch_on_merge":true}'
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":false}'
sbp433_err repos/o/r/branches/main/protection 403 "$SBP433_UPGRADE"
sbp433_err PUT-repos/o/r/branches/main/protection 403 "$SBP433_UPGRADE"
sbp433_fix repos/o/r/branches/develop '{"name":"develop","protected":false}'
sbp433_err repos/o/r/branches/develop/protection 403 "$SBP433_UPGRADE"
sbp433_err PUT-repos/o/r/branches/develop/protection 403 "$SBP433_UPGRADE"
sbp433_run 1 "private repository on Free: the run refuses"
expect_output "GitHub refuses branch protection and rulesets on o/r"
expect_output "on GitHub Free they exist on public repositories only"
expect_output "Nothing was changed."
expect_output "the local git hooks"
expect_output "they cannot be required"
expect_output "This run stopped before turning off Settings > General > Automatically delete"
expect_output "Governance/TROUBLESHOOTING.md, entry AD"
sbp433_no_write "private repository on Free: nothing is written, automatic deletion included"

# With no main or develop on GitHub yet, no protection read can show whether
# the plan enforces protection, and a ruleset created on such a repository
# may not be enforced. A private repository is refused, nothing written.
sbp433_new empty-private
sbp433_fix repos/o/r '{"full_name":"o/r","default_branch":"main","visibility":"private","private":true,"delete_branch_on_merge":false}'
sbp433_err repos/o/r/branches/main 404 "Branch not found"
sbp433_err repos/o/r/branches/develop 404 "Branch not found"
sbp433_run 1 "private repository with no main or develop yet: the run refuses"
expect_output "cannot tell whether GitHub enforces branch protection on o/r"
sbp433_no_write "private repository with no main or develop yet: nothing is written"

# A write GitHub refuses for the plan is said in the same words, with what
# was already applied.
sbp433_new free-write
sbp433_fix repos/o/r/branches/main '{"name":"main","protected":false}'
sbp433_err repos/o/r/branches/main/protection 404 "Branch not protected"
sbp433_err repos/o/r/branches/develop 404 "Branch not found"
sbp433_err POST-repos/o/r/rulesets 403 "$SBP433_UPGRADE"
sbp433_run 1 "a ruleset write refused for the plan: the run stops"
expect_output "GitHub refuses branch protection and rulesets on o/r"
expect_output "Already applied before the refusal: main."

section "Session messages true for an existing project (WU-IAENG-445, #367, #471, #472)"

# pass_445 / fail_445 <label> [detail] — one check, counted.
pass_445() { TOTAL=$((TOTAL + 1)); [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$1"; return 0; }
fail_445() {
  TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
  printf '   FAIL %s\n' "$1"
  [ -z "${2:-}" ] || printf '%s\n' "$2" | sed 's/^/        | /'
  return 0
}
T445=$'\t'
G_445=./ia-engineering/Adapters/ai-runtimes/generate-agents.sh
INST_445=./ia-engineering/Adapters/scripts/install.sh
BOOT_445=./ia-engineering/Adapters/scripts/setup-project-bootstrap.sh
DRIFT_445=./ia-engineering/Adapters/scripts/check-framework-drift.sh
# ss_445 <project> — session-start.sh's output in LAST_OUTPUT, as Claude Code
# runs it, with the drift check out of the way (a `timeout` that runs
# nothing: hooks/tests/drift.sh is its bench) and the cache in the test tree.
ss_445() {
  LAST_OUTPUT="$(cd "$1" && env CLAUDE_PROJECT_DIR="$1" XDG_CACHE_HOME="$WORK/cache-445" \
    PATH="$WORK/notimeout-445:$PATH" bash ./ia-engineering/Adapters/ai-runtimes/claude-code/hooks/session-start.sh </dev/null 2>&1)"
}
mkdir -p "$WORK/notimeout-445"
printf '#!/bin/sh\nexit 0\n' > "$WORK/notimeout-445/timeout"
chmod +x "$WORK/notimeout-445/timeout"

# --- the bench: a framework of three Employees, with its own history ---------
new_repo fw-445
for d445 in Core Standards Templates Workflows Employees Registry Adapters Governance; do
  cp -R "$SCRIPTS/../../$d445" "./$d445"
done
cp "$SCRIPTS/../../.gitattributes" ./.gitattributes
awk '/^  - name: /{ seen = 1; keep = ($0 ~ /^  - name: (Software Architect|Solution Architect|DevOps Engineer)$/) } !seen || keep' \
  "$SCRIPTS/../../Registry/employees.yml" > Registry/employees.yml
git add -A && git commit -q -m "framework fixture, three Employees"
FW_445="$PWD"
C1_445="$(git rev-parse HEAD)"
# A space, an accented letter and two CJK characters, as #471 was reproduced
# (".../proj é日本 a"): the commit is read and compared on such a path too.
AD_NAME_445="adopter-445 my app é日本"
AD_445="$WORK/$AD_NAME_445"
new_repo "$AD_NAME_445"
git -c protocol.file.allow=always submodule add -q "$FW_445" ia-engineering >/dev/null 2>&1
git commit -q -m "chore(adopt): add the framework submodule"

# --- #471: an upgrade that changes only Employees/ is said at session start ---
# Each agent of an adopting project records the framework commit it was
# generated from; session start's quick check compares it with the commit in
# use (Director decision, 18 November 2026: an automatic signal).
expect 0 "#471: the agents are generated" -- bash "$G_445"
A_445=.claude/agents/devops-engineer.md
if grep -qxF -- "  Framework: $C1_445" "$A_445"; then
  pass_445 "#471: each agent's header records the framework commit it was generated from"
else
  fail_445 "#471: each agent's header records the framework commit it was generated from" "$(sed -n '/^<!--/,/^-->/p' "$A_445")"
fi
expect 0 "#471: quick: every agent records the commit in use" -- bash "$G_445" --check --quick --format tsv
expect_output "# generate-agents.sh --check --quick: 0 to act on. 3 agent(s): 3 present, 0 missing, 0 stale."
ss_445 "$AD_445"
expect_no_output "IA Engineering agents" "#471: session start: every agent current, not one line"
# The upgrade: one sentence added to one Employee's Mission. Every agent still
# names the same framework root, so the root check alone said nothing (#471).
cd "$FW_445" || exit 1
sed 's/by automating everything that can be automated\./& It reads every upgrade note first./' \
  Employees/DevOps/DEVOPS_ENGINEER.md > "$WORK/devops-445.md"
cp "$WORK/devops-445.md" Employees/DevOps/DEVOPS_ENGINEER.md
git commit -q -am "an Employee's Mission gains one sentence"
C2_445="$(git rev-parse HEAD)"
cd "$AD_445" || exit 1
git -C ia-engineering fetch -q origin
git -C ia-engineering checkout -q "$C2_445"
expect 1 "#471: quick: after an upgrade that changes only Employees/, every agent is stale" -- \
  bash "$G_445" --check --quick --format tsv
expect_output "# generate-agents.sh --check --quick: 3 to act on. 3 agent(s): 0 present, 0 missing, 3 stale."
expect_line "agent${T445}stale${T445}.claude/agents/devops-engineer.md${T445}it was generated from framework commit $C1_445, and the framework is now at $C2_445: upgraded since, so its Employee definition may have changed"
ss_445 "$AD_445"
expect_line "IA Engineering agents: 3 of 3 agents are stale (software-architect, solution-architect, devops-engineer): they were not generated from the framework commit in use, but before an upgrade or before agents recorded their commit, so each Employee may follow a definition the upgrade changed. Agents are generated in each clone and never committed. Regenerate them before dispatching any Employee: ./ia-engineering/Adapters/ai-runtimes/generate-agents.sh --target claude-code"
expect_no_output "If the project moved" "#471: session start: a commit difference is not a moved project"
SS_CMD_445="$(sed -n 's/.*Regenerate them before dispatching any Employee: //p' <<< "$LAST_OUTPUT" | head -n 1)"
# The full check tells the agent whose definition changed from the two whose
# only difference is the commit they record.
expect 1 "#471: --check: the upgraded definition and the commit are told apart" -- bash "$G_445" --check --format tsv
expect_line "agent${T445}stale${T445}.claude/agents/devops-engineer.md${T445}out of date with Employees/ or the roster"
expect_line "agent${T445}stale${T445}.claude/agents/software-architect.md${T445}framework commit only: generated from $C1_445; the framework is at $C2_445"
expect 1 "#471: --check, text" -- bash "$G_445" --check
expect_output "  2 were generated from another commit of this framework (now"
expect_output "  1 out of date with Employees/ or the roster, or missing."
expect 0 "#471: session start's command runs as printed from a project path with a space" -- eval "$SS_CMD_445"
expect 0 "#471: quick: the regenerated agents record the commit in use" -- bash "$G_445" --check --quick --format tsv
ss_445 "$AD_445"
expect_no_output "IA Engineering agents" "#471: session start: regenerated, not one line"
# An agent written before agents recorded a commit: stale too.
grep -v '^  Framework: ' "$A_445" > "$WORK/nocommit-445.md"
cp "$WORK/nocommit-445.md" "$A_445"
expect 1 "#471: quick: an agent that records no commit is stale" -- bash "$G_445" --check --quick --format tsv
expect_line "agent${T445}stale${T445}.claude/agents/devops-engineer.md${T445}it records no framework commit: it was generated before agents recorded one"
ss_445 "$AD_445"
expect_output "IA Engineering agents: 1 of 3 agents are stale (devops-engineer): they were not generated from the framework commit in use"
# The full check: the missing line is its only difference, a commit-only one,
# not "out of date with Employees/" (Code Reviewer m1, PR #502).
expect 1 "#471: --check: an agent that records no commit differs by its commit only" -- bash "$G_445" --check --format tsv
expect_line "agent${T445}stale${T445}.claude/agents/devops-engineer.md${T445}framework commit only: generated from none; the framework is at $C2_445"
expect_no_output "out of date with Employees/" "#471: --check: no agent said to be out of date with Employees/"
expect 0 "#471: regenerated once more" -- bash "$G_445"

# The framework repository records no commit: its agents stay as they were,
# and would otherwise change with every commit.
cd "$FW_445" || exit 1
expect 0 "#471: the framework repository generates its own agents" -- bash ./Adapters/ai-runtimes/generate-agents.sh
if ! grep -q '^  Framework: ' .claude/agents/devops-engineer.md \
   && [ -z "$(sed -n '/^  Tier:      /{n;p;}' .claude/agents/devops-engineer.md)" ]; then
  pass_445 "#471: the framework repository's agents record no commit: the line after Tier is blank, as before"
else
  fail_445 "#471: the framework repository's agents record no commit: the line after Tier is blank, as before" "$(sed -n '/^<!--/,/^-->/p' .claude/agents/devops-engineer.md)"
fi
expect 0 "#471: quick in the framework repository: present, no commit asked" -- \
  bash ./Adapters/ai-runtimes/generate-agents.sh --check --quick --format tsv
rm -rf .claude
# A framework copied into the project, not a git checkout of its own: git
# would answer with the PROJECT's commit, which moves with every project
# commit. Nothing is recorded, and a project commit leaves the agents current.
new_repo adopter-445-copy
cp -R "$FW_445" ia-engineering
rm -rf ia-engineering/.git
git add -A && git commit -q -m "the framework, copied"
expect 0 "#471: a copied framework: the agents are generated" -- bash "$G_445"
if grep -q '^  Framework: ' .claude/agents/devops-engineer.md; then
  fail_445 "#471: a copied framework: no commit recorded (the project's is not the framework's)" "$(grep '^  Framework: ' .claude/agents/devops-engineer.md)"
else
  pass_445 "#471: a copied framework: no commit recorded (the project's is not the framework's)"
fi
echo more > more-445.txt && git add more-445.txt && git commit -q -m "a project commit"
expect 0 "#471: a copied framework: a project commit leaves the agents current" -- bash "$G_445" --check --quick --format tsv
# An agent that records a commit while git gives none for the framework: no
# upgrade need be the cause, and session start says so in a clause of its
# own (Prompt Engineer m2, PR #502).
awk -v c="$C1_445" '{ print } /^  Tier:      /{ print "  Framework: " c }' .claude/agents/devops-engineer.md > "$WORK/copy-commit-445.md"
cp "$WORK/copy-commit-445.md" .claude/agents/devops-engineer.md
expect 1 "#471: a copied framework, an agent recording a commit: stale" -- bash "$G_445" --check --quick --format tsv
expect_line "agent${T445}stale${T445}.claude/agents/devops-engineer.md${T445}it was generated from framework commit $C1_445, and git gives no commit for this framework: it is not a git checkout of its own (copied in), or git refuses to read it (dubious ownership, say)"
ss_445 "$WORK/adopter-445-copy"
expect_output "IA Engineering agents: 1 of 3 agents are stale (devops-engineer): each records a framework commit, but git gives none for this framework: it was copied in rather than checked out, or git refuses to read its checkout (git -C ./ia-engineering rev-parse --show-toplevel says which)."
expect_no_output "before an upgrade" "#471: a commit git cannot give: not said to come from an upgrade"

# --- #367: bootstrap --help and install.sh's closing block -------------------
cd "$AD_445" || exit 1
expect 0 "#367: setup-project-bootstrap.sh --help" -- bash "$BOOT_445" --help
USAGE_AT_445="$(grep -n '^# Usage:$' <<< "$LAST_OUTPUT" | head -n 1 | cut -d: -f1)"
if [ -n "$USAGE_AT_445" ] && [ "$USAGE_AT_445" -le 12 ]; then
  pass_445 "#367: --help reaches Usage within its first 12 lines"
else
  fail_445 "#367: --help reaches Usage within its first 12 lines" "Usage at line ${USAGE_AT_445:-none}"
fi
expect_no_output "WHAT CHANGED" "#367: --help leaves out the script's change history"
expect 0 "#367: install.sh, a real run" -- bash "$INST_445"
NOTE_445="$(awk '/^  Runtime hooks /{ getline; h = $0 } /^  Runtime skills /{ getline; s = $0 } END { print h; print s }' <<< "$LAST_OUTPUT")"
case "$NOTE_445" in
  *"(writes the COMMITTED .claude/settings.json"*$'\n'*"(writes the COMMITTED skills under .claude/skills/)"*)
    pass_445 "#367: the settings note is under Runtime hooks, the skills note under Runtime skills" ;;
  *) fail_445 "#367: the settings note is under Runtime hooks, the skills note under Runtime skills" "$NOTE_445" ;;
esac

# --- #472: a project's own pull request template is kept and reported --------
# Director decision, 18 November 2026: the bootstrap never modifies it and no
# longer exits 1 on it; install.sh --check lists one action.
for part445 in "Work Unit:" "Merge danger" "How to test" "Falsifiability"; do
  if grep -qF -- "$part445" "$SCRIPTS/../github/PULL_REQUEST_TEMPLATE.md"; then
    pass_445 "#472: the framework's template holds the part install.sh asks for: $part445"
  else
    fail_445 "#472: the framework's template holds the part install.sh asks for: $part445"
  fi
done
new_repo adopter-445-pr
git -c protocol.file.allow=always submodule add -q "$FW_445" ia-engineering >/dev/null 2>&1
mkdir -p .github
printf '## Our own template\n\nDescribe the change.\n' > .github/PULL_REQUEST_TEMPLATE.md
cp .github/PULL_REQUEST_TEMPLATE.md "$WORK/own-pr-445.md"
git add -A && git commit -q -m "a project with its own pull request template"
# same_pr_445 <label> — the project's template is byte for byte its own.
same_pr_445() {
  if cmp -s .github/PULL_REQUEST_TEMPLATE.md "$WORK/own-pr-445.md"; then pass_445 "$1"; else fail_445 "$1" "$(cat .github/PULL_REQUEST_TEMPLATE.md)"; fi
}
expect 0 "#472: the bootstrap over a project's own pull request template exits 0" -- bash "$BOOT_445" generic
expect_output "  = .github/PULL_REQUEST_TEMPLATE.md (this project's own: kept, never overwritten, --force included)"
expect_output "  > Keep this project's own .github/PULL_REQUEST_TEMPLATE.md, and copy into it by hand the parts of the framework's template it lacks: Work Unit:, Merge danger, How to test, Falsifiability."
expect_no_output "--- Problems reported ---" "#472: no problem reported for the project's own template"
same_pr_445 "#472: the bootstrap leaves the project's template as it was"
expect 0 "#472: install.sh --check: the kept template is not drift" -- bash "$INST_445" --check
expect_line "file${T445}kept${T445}.github/PULL_REQUEST_TEMPLATE.md${T445}ia-engineering/Adapters/github/PULL_REQUEST_TEMPLATE.md"
expect_output "todo${T445}sections${T445}.github/PULL_REQUEST_TEMPLATE.md${T445}the project's own template, kept: copy into it by hand the framework's parts it lacks (Work Unit:, Merge danger, How to test, Falsifiability)"
expect_output ", 1 kept;"
expect_output "todo(s) for the project, not drift."
expect 0 "#472: install.sh --check --quiet: nothing to act on, nothing printed" -- bash "$INST_445" --check --quiet
expect_no_output "PULL_REQUEST_TEMPLATE" "#472: --quiet lists no action that is not drift"
expect 0 "#472: install.sh --force" -- bash "$INST_445" --force
same_pr_445 "#472: --force leaves the project's template as it was"
# The quick check, the only one session start runs: customized, no action
# (Code Reviewer M1(a), PR #502).
expect 0 "#472: the quick drift check" -- bash "$DRIFT_445" --quick --format tsv
expect_line "file${T445}customized${T445}.github/PULL_REQUEST_TEMPLATE.md${T445}the project's own pull request template, kept: install.sh never overwrites it"
expect 0 "#472: the full drift check" -- bash "$DRIFT_445" --format tsv
expect_line "file${T445}customized${T445}.github/PULL_REQUEST_TEMPLATE.md${T445}the project's own pull request template, kept: install.sh never overwrites it"
expect_output "config${T445}todo${T445}.github/PULL_REQUEST_TEMPLATE.md${T445}the project's own template, kept"
# Its parts copied in by hand: the action is no longer listed.
printf 'Work Unit: [WU-ID]\n\n### Merge danger\n\n### How to test\n\n- [ ] Falsifiability evidence is in the report.\n' >> .github/PULL_REQUEST_TEMPLATE.md
expect 0 "#472: the parts copied in: install.sh --check" -- bash "$INST_445" --check
expect_line "file${T445}kept${T445}.github/PULL_REQUEST_TEMPLATE.md${T445}ia-engineering/Adapters/github/PULL_REQUEST_TEMPLATE.md"
expect_no_output "${T445}sections${T445}" "#472: the parts copied in: the action is no longer listed"
# A copy of the framework's template, never edited, that an upgrade then
# changes: kept by install.sh, and the full drift check says it is stale, so
# an unchanged install still hears of an update.
new_repo adopter-445-old
git -c protocol.file.allow=always submodule add -q "$FW_445" ia-engineering >/dev/null 2>&1
git commit -q -m "chore(adopt): add the framework submodule"
expect 0 "#472: an install of the framework's template" -- bash "$INST_445"
cd "$FW_445" || exit 1
printf '\n<!-- one more line, an upgrade -->\n' >> Adapters/github/PULL_REQUEST_TEMPLATE.md
git commit -q -am "the pull request template changes"
C3_445="$(git rev-parse HEAD)"
cd "$WORK/adopter-445-old" || exit 1
git -C ia-engineering fetch -q origin
git -C ia-engineering checkout -q "$C3_445"
expect 0 "#472: after the upgrade, install.sh --check: kept, not drift" -- bash "$INST_445" --check
expect_line "file${T445}kept${T445}.github/PULL_REQUEST_TEMPLATE.md${T445}ia-engineering/Adapters/github/PULL_REQUEST_TEMPLATE.md"
expect_no_output "${T445}sections${T445}" "#472: the framework's earlier template lacks no part"
expect 0 "#472: after the upgrade, the full drift check" -- bash "$DRIFT_445" --format tsv
expect_line "file${T445}stale${T445}.github/PULL_REQUEST_TEMPLATE.md${T445}never edited, an earlier version of the template: cp ia-engineering/Adapters/github/PULL_REQUEST_TEMPLATE.md .github/PULL_REQUEST_TEMPLATE.md"
# The framework imported under a name with a space: the diff command
# install.sh prints runs as printed (Code Reviewer m3, PR #502). Exit 1 is
# diff's "the files differ"; 2 was its "extra operand".
new_repo adopter-445-space
git -c protocol.file.allow=always submodule add -q "$FW_445" "ia eng" >/dev/null 2>&1
mkdir -p .github
printf '## Our own template\n' > .github/PULL_REQUEST_TEMPLATE.md
git add -A && git commit -q -m "a framework imported as ia eng, a template of its own"
SP_OUT_445="$(bash "./ia eng/Adapters/scripts/install.sh" --check 2>&1)"
SP_CMD_445="$(sed -n 's/^todo.*; \(diff .* \.github\/PULL_REQUEST_TEMPLATE\.md\)$/\1/p' <<< "$SP_OUT_445" | head -n 1)"
if [ -z "$SP_CMD_445" ]; then
  fail_445 "#472: a framework imported as 'ia eng': install.sh --check prints the diff command" "$SP_OUT_445"
else
  SP_DIFF_445="$(eval "$SP_CMD_445" 2>&1)"; SP_RC_445=$?
  if [ "$SP_RC_445" -eq 1 ]; then
    pass_445 "#472: a framework imported as 'ia eng': the printed diff command runs as printed"
  else
    fail_445 "#472: a framework imported as 'ia eng': the printed diff command runs as printed" "command [$SP_CMD_445], exit $SP_RC_445: $(printf '%s' "$SP_DIFF_445" | tail -n 2)"
  fi
fi
cd "$HERE" || exit 1

section "data-policy reports a secret under its file's own name, not git's quoted diff header (WU-IAENG-446, #484)"

# The content scan takes each added line's path from the diff header, and git
# quotes a name there when it holds a control character, a double quote or a
# backslash: "b/conf\rx.txt", each escape written out. A secret added under
# such a name was reported under that rendering, in --staged and in the
# ordinary patches of --history. Each name below is staged with git
# update-index and never checked out, so every case runs on Windows too. The
# shown name is the record sanitiser's, written here by hand: each control
# character a space, a C1 pair one space.
new_repo dp-446
DPS_446="$SCRIPTS/data-policy-scan.sh"
T446=$'\t'
LF446=$'\n'
CR446=$'\r'
git config core.protectNTFS false
# stage_446 <name>... — stages a file holding one secret line under each
# <name>, in the repository the shell is in.
stage_446() {
  local n blob
  blob="$(printf 'key = %s%s\n' 'AKIA' 'ABCDEFGHIJKLMNOP' | git hash-object -w --stdin)"
  for n in "$@"; do
    printf '100644 %s\t%s\0' "$blob" "$n" | git update-index -z --index-info
  done
}
# refused_446 <n> <label> — one check: the previous output has <n> REFUSED
# lines.
refused_446() {
  TOTAL=$((TOTAL + 1))
  if [ "$(grep -c '^data-policy: REFUSED' <<< "$LAST_OUTPUT")" -eq "$1" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$2"
    return 0
  fi
  printf '   FAIL %s\n' "$2"
  printf '%s\n' "$LAST_OUTPUT" | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
  return 1
}
# one_line_446 <label> — one check: the previous output holds no CR, and no
# line of it starts, after blanks, with "::".
one_line_446() {
  TOTAL=$((TOTAL + 1))
  case "$LAST_OUTPUT" in
    *"$CR446"*) ;;
    *)
      if ! grep -qE '^[[:space:]]*::' <<< "$LAST_OUTPUT"; then
        [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$1"
        return 0
      fi
      ;;
  esac
  printf '   FAIL %s\n' "$1"
  printf '%s\n' "$LAST_OUTPUT" | od -c | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
  return 1
}

# Parallel arrays: the name, and the name as the report shows it. The
# backslash cases hold what a decoder could misread: a backslash before three
# digits is no octal escape, one before a double quote is two characters, and
# the byte 0x01 before a digit is git's three-digit escape \001, then the 5.
N446=(); S446=()
case_446() { N446+=("$1"); S446+=("$2"); }
case_446 "conf${CR446}x.txt" 'conf x.txt'
case_446 'q"x.conf' 'q"x.conf'
case_446 'b\s.conf' 'b\s.conf'
case_446 'e\101.conf' 'e\101.conf'
case_446 'k\"q.conf' 'k\"q.conf'
case_446 "t${T446}ab.conf" 't ab.conf'
case_446 "n${LF446}l.conf" 'n l.conf'
case_446 "c"$'\001'"5.conf" 'c 5.conf'
case_446 "d"$'\177'".conf" 'd .conf'
case_446 "sp ace${T446}t.conf" 'sp ace t.conf'
case_446 'é"日本.conf' 'é"日本.conf'
case_446 "x"$'\xc2\x85'"\"y.conf" 'x "y.conf'
case_446 '"b/q".conf' '"b/q".conf'
case_446 '"b/r.conf"' '"b/r.conf"'
case_446 "i${LF446}::warning::x${CR446}.conf" 'i ::warning::x .conf'
case_446 'plain.conf' 'plain.conf'
stage_446 "${N446[@]}"
expect 1 "--staged refuses the secret under each of ${#N446[@]} names" -- bash "$DPS_446" --staged
for s446 in "${S446[@]}"; do expect_line "data-policy: REFUSED  $s446:1"; done
refused_446 "${#N446[@]}" "--staged: each secret is refused once"
expect_output "scanned ${#N446[@]} path(s), ${#N446[@]} added line(s)"
one_line_446 "--staged: the report holds no CR and no line that starts with ::"
git commit -q -m "a secret under each name"
expect 1 "--history refuses the secret under each of ${#N446[@]} names" -- bash "$DPS_446" --history HEAD~1..HEAD
for s446 in "${S446[@]}"; do expect_line "data-policy: REFUSED  $s446:1"; done
refused_446 "${#N446[@]}" "--history: each secret is refused once"
one_line_446 "--history: the report holds no CR and no line that starts with ::"
git reset -q HEAD~1

# The header's prefix is the scanner's, not the user's configuration: under
# diff.mnemonicPrefix a staged file's header reads i/, under diff.noprefix it
# has none, and a b/ that is the path's own directory was then removed;
# diff.dstPrefix (git 2.45 and later) names any prefix. Each setting is
# key=value.
for cfg446 in diff.mnemonicPrefix=true diff.noprefix=true diff.dstPrefix=z/; do
  git config "${cfg446%%=*}" "${cfg446#*=}"
  stage_446 'b/plain.conf' 'q"x.conf'
  expect 1 "--staged under $cfg446: each secret is refused" -- bash "$DPS_446" --staged
  expect_line "data-policy: REFUSED  b/plain.conf:1"
  expect_line 'data-policy: REFUSED  q"x.conf:1'
  git commit -q -m "two secrets under $cfg446"
  expect 1 "--history under $cfg446: each secret is refused" -- bash "$DPS_446" --history HEAD~1..HEAD
  expect_line "data-policy: REFUSED  b/plain.conf:1"
  expect_line 'data-policy: REFUSED  q"x.conf:1'
  git reset -q HEAD~1
  git config --unset "${cfg446%%=*}"
done

# A merge-authored record already holds the name itself, read from
# diff-tree -z, and is never read back as a header: a file a merge adds as
# "b/r.conf", a name that begins and ends with a double quote as a quoted
# header does, is reported under that name.
new_repo dp-446-merge
BASE_446="$(git rev-parse HEAD)"
git checkout -qb feat
echo f > f.txt && git add f.txt && git commit -qm "feat"
git checkout -q main
echo m > m.txt && git add m.txt && git commit -qm "main"
git merge --no-commit --no-ff feat >/dev/null 2>&1
git config core.protectNTFS false
stage_446 '"b/r.conf"'
git commit -qm "Merge feat"
expect 1 "--history refuses the secret in a file a merge adds as \"b/r.conf\"" -- \
  bash "$DPS_446" --history "$BASE_446..HEAD"
expect_line 'data-policy: REFUSED  "b/r.conf":1'
refused_446 1 "--history: the merge-authored secret is refused once"
cd "$HERE" || exit 1

# ------ commit-msg: a roster that lists no names (WU-IAENG-406, #443) --------
# Issue #443: the hook read the project roster at
# .ia-engineering/Registry/employees.yml with a grep under set -euo pipefail.
# When the file listed no names, grep exited 1 and set -e ended the hook with
# exit 1 and no message, even for a valid trailer naming a framework Employee.
# The decision, in Registry/README.md (Project Roster): a project roster that
# lists no names adds no Domain Employee, as an absent one adds none, and the
# framework roster alone validates; the Employee Trailer check already read it
# so. A framework roster that lists no names, and a roster that cannot be
# read, are refused with a message naming the file. No message here claims a
# Work Unit, so the hook needs no registry.

section "commit-msg: a roster that lists no names (WU-IAENG-406, #443)"

HOOK406="$SCRIPTS/../git-hooks/commit-msg"
new_repo u406-hook
write_employee_roster "Platform Engineer"
git add -A && git commit -q -m "roster"
printf 'fix(u406): x\n\nEmployee: Platform Engineer\n' > msg-framework.txt
printf 'fix(u406): x\n\nEmployee: Domain Expert\n' > msg-domain.txt
# An Employee line with no name, in the body, where git reads no trailer but
# the hook validates every line that starts `Employee: `. Only an empty line
# in the list of valid names would let it pass.
printf 'fix(u406): x\n\nEmployee: \n\nbody\n\nEmployee: Platform Engineer\n' > msg-no-name.txt
mkdir -p .ia-engineering/Registry
printf 'employees:\n' > .ia-engineering/Registry/employees.yml
expect 0 "#443: a project roster that lists no names: a framework Employee is accepted" -- \
  bash "$HOOK406" msg-framework.txt
expect 1 "#443: a project roster that lists no names: a Domain Employee is refused" -- \
  bash "$HOOK406" msg-domain.txt
expect_output "'Employee: Domain Expert' is not a recognized Employee"
expect_output "/.ia-engineering/Registry/employees.yml lists no names"
expect 1 "#443: a project roster that lists no names widens nothing: a line with no name is refused" -- \
  bash "$HOOK406" msg-no-name.txt
expect_output "'Employee: ' is not a recognized Employee"
: > .ia-engineering/Registry/employees.yml
expect 0 "#443: an empty project roster file: a framework Employee is accepted" -- \
  bash "$HOOK406" msg-framework.txt
rm -rf .ia-engineering
printf 'employees:\n' > "$WORK/u406-project-roster.yml"
expect 0 "#443: IAENG_PROJECT_ROSTER naming a roster that lists no names: a framework Employee is accepted" -- \
  env IAENG_PROJECT_ROSTER="$WORK/u406-project-roster.yml" bash "$HOOK406" msg-framework.txt

# A roster that exists and cannot be read is refused, as set -e refused it
# before, now with the file named: the project roster, and the framework
# roster, whose own refusal is a separate branch of the hook. Each is tested
# with the other one readable. chmod 000 makes a file unreadable on Linux for
# a user other than root; Git for Windows ignores chmod, so there a deny ACE
# does, and is taken off again (the pattern of WU-IAENG-434 above).
# u406_deny returns 0 only when the file exists and cannot be read.
u406_deny() {
  chmod 000 "$1" 2>/dev/null
  if cat "$1" >/dev/null 2>&1 && command -v icacls >/dev/null 2>&1 && command -v cygpath >/dev/null 2>&1; then
    MSYS2_ARG_CONV_EXCL='*' icacls "$(cygpath -w "$1")" /deny "${USERNAME:-}:(R)" >/dev/null 2>&1
  fi
  [ -f "$1" ] && ! cat "$1" >/dev/null 2>&1
}
u406_allow() {
  if command -v icacls >/dev/null 2>&1 && command -v cygpath >/dev/null 2>&1; then
    MSYS2_ARG_CONV_EXCL='*' icacls "$(cygpath -w "$1")" /remove:d "${USERNAME:-}" >/dev/null 2>&1
  fi
  chmod 644 "$1"
}
U406_PR=".ia-engineering/Registry/employees.yml"
ROSTER_TARGET="$U406_PR" write_employee_roster "Domain Expert"
block_begin 4 "commit-msg: a roster that cannot be read"
if u406_deny "$U406_PR"; then
  expect 1 "#443: a project roster that cannot be read is refused" -- bash "$HOOK406" msg-framework.txt
  expect_output "could not read the project roster"
else
  skip 2 "no file can be made unreadable here: chmod 000 as root, and no icacls"
fi
u406_allow "$U406_PR"
if u406_deny Registry/employees.yml; then
  expect 1 "#443: a framework roster that cannot be read is refused" -- bash "$HOOK406" msg-framework.txt
  expect_output "could not read the Employee roster"
else
  skip 2 "no file can be made unreadable here: chmod 000 as root, and no icacls"
fi
u406_allow Registry/employees.yml
block_end
expect 0 "#443: a project roster that lists a name: its Domain Employee is accepted" -- \
  bash "$HOOK406" msg-domain.txt

# The framework roster lists no names: there is nothing to validate against,
# and the hook refuses with the file named, where set -e ended it silently.
new_repo u406-framework
mkdir -p Registry
printf 'employees:\n' > Registry/employees.yml
printf 'fix(u406): x\n\nEmployee: Platform Engineer\n' > msg-framework.txt
expect 1 "#443: a framework roster that lists no names is refused" -- bash "$HOOK406" msg-framework.txt
expect_output "/Registry/employees.yml lists no names"
cd "$HERE" || exit 1

# -------- generate-agents.sh: the one-suite rule in every agent (WU-IAENG-453) --
#
# Issue #373. The one-suite-at-a-time rule lived in Templates/EMPLOYEE_BRIEF.md
# only, so an Employee dispatched without a brief built from that template
# never read it, and an adopter's Employees ran full suites side by side
# (25 to 48 bash.exe on one Windows machine in acceptance). Every generated
# agent now states the rule in the template's own words, read from the
# template at each generation: one source, so a change to the rule reaches
# every agent, and --check calls an agent stale until it is regenerated.

section "generate-agents.sh — every agent states the one-suite rule of Templates/EMPLOYEE_BRIEF.md (WU-IAENG-453, #373)"

# pass_453 / fail_453 <label> [detail] — one check, counted.
pass_453() { TOTAL=$((TOTAL + 1)); [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$1"; return 0; }
fail_453() {
  TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
  printf '   FAIL %s\n' "$1"
  [ -z "${2:-}" ] || printf '%s\n' "$2" | sed 's/^/        | /'
  return 0
}
T453=$'\t'
RULE_RE_453='^- Run at most one full test suite at a time\. '

# The rule, as the template in this checkout writes it: the expected text is
# the template's, never the generator's.
RULE_453="$(strip_eol_cr < "$SCRIPTS/../../Templates/EMPLOYEE_BRIEF.md" | grep -E -- "$RULE_RE_453")"
if [ "$(grep -c . <<< "$RULE_453")" -eq 1 ]; then
  pass_453 "the template writes the one-suite rule on exactly one line"
else
  fail_453 "the template writes the one-suite rule on exactly one line" "$RULE_453"
fi

# A framework copy with a roster of two Employees, one per default tier, to
# keep each generation short; the project is a directory of its own.
FW_453="$WORK/fw-453"
P_453="$WORK/p-453"
rm -rf "$FW_453" "$P_453"
mkdir -p "$FW_453" "$P_453"
cp -R "$SCRIPTS/../../Adapters" "$SCRIPTS/../../Employees" "$SCRIPTS/../../Registry" "$SCRIPTS/../../Templates" "$FW_453/"
awk '/^  - name: /{ seen = 1; keep = ($0 == "  - name: Software Architect" || $0 == "  - name: DevOps Engineer") } !seen || keep' \
  "$SCRIPTS/../../Registry/employees.yml" > "$FW_453/Registry/employees.yml"
GEN_453="$FW_453/Adapters/ai-runtimes/generate-agents.sh"
TPL_453="$FW_453/Templates/EMPLOYEE_BRIEF.md"
cp "$TPL_453" "$WORK/brief-453.md"

# rule_in_each_453 <rule> <label> — each of the two agents has exactly one
# line equal to <rule>, byte for byte.
rule_in_each_453() {
  local f n bad=""
  for f in "$P_453/.claude/agents/software-architect.md" "$P_453/.claude/agents/devops-engineer.md"; do
    n="$(grep -cxF -- "$1" "$f" 2>/dev/null)"
    [ "${n:-0}" -eq 1 ] || bad="$bad ${f##*/}:${n:-no file}"
  done
  if [ -z "$bad" ]; then pass_453 "$2"; else fail_453 "$2" "lines equal to the rule, per agent:$bad"; fi
}

cd "$P_453" || exit 1
expect 0 "the agents are generated" -- bash "$GEN_453"
rule_in_each_453 "$RULE_453" "each agent states the rule exactly as the template does, once"
TOTAL=$((TOTAL + 1))
if grep -qx '## Test Runs' .claude/agents/devops-engineer.md; then
  [ -n "$VERBOSE" ] && printf '   ok   the rule has a section of its own, ## Test Runs\n'
else
  printf '   FAIL the agent has no ## Test Runs section\n'
  FAILED=$((FAILED + 1))
fi
expect 0 "--check is green on the agents just generated" -- bash "$GEN_453" --check --format tsv

# An agent the generator wrote before this change: the same file without the
# Test Runs section, the only text the change adds. Stale until it is
# regenerated, in the record check-framework-drift.sh reads (W1.3).
awk '/^## Test Runs$/{ skip = 1; next } skip && /^## /{ skip = 0 } !skip' \
  .claude/agents/devops-engineer.md > "$WORK/old-453.md"
cp "$WORK/old-453.md" .claude/agents/devops-engineer.md
expect 1 "an agent generated before the rule was stated is stale" -- bash "$GEN_453" --check --format tsv
expect_line "agent${T453}stale${T453}.claude/agents/devops-engineer.md${T453}out of date with Employees/ or the roster"
expect_line "agent${T453}current${T453}.claude/agents/software-architect.md${T453}"
expect 0 "it is regenerated" -- bash "$GEN_453"
expect 0 "--check is green once it is regenerated" -- bash "$GEN_453" --check --format tsv

# One source: the rule changes in the template, and nothing else does. Every
# agent is stale until regenerated, then states the new words.
sed 's/^\(- Run at most one full test suite at a time\.\) /\1 Changed here. /' "$WORK/brief-453.md" > "$TPL_453"
RULE2_453="$(strip_eol_cr < "$TPL_453" | grep -E -- "$RULE_RE_453")"
expect 1 "the rule changed in the template: --check calls every agent stale" -- bash "$GEN_453" --check --format tsv
expect_line "# generate-agents.sh --check: 2 to act on. 2 agent(s): 0 current, 0 missing, 2 stale."
expect 0 "the agents are regenerated after the rule changed" -- bash "$GEN_453"
rule_in_each_453 "$RULE2_453" "each agent states the changed rule, read from the template"
# A CRLF template gives the same agents: the line-ending carriage return is
# not part of the rule (Check Convention, Shell Scripts rule 3).
sed 's/$/\r/' "$TPL_453" > "$WORK/crlf-453.md"
cp "$WORK/crlf-453.md" "$TPL_453"
expect 0 "a CRLF template: the agents are still current" -- bash "$GEN_453" --check --format tsv

# A template without the rule, or no template: nothing is generated or
# checked (exit 2, a condition not evaluated, never a stale agent's 1), and
# the message names the template.
#
# Each refusal is asserted by its own reason, not only by the path: awk's own
# error on a missing file, and the count guard's message, both name the path
# too, so a case asserting the path alone stays green with a guard deleted.
grep -vE -- "$RULE_RE_453" "$WORK/brief-453.md" > "$TPL_453"
rm -rf .claude
expect 2 "a template without the rule: no generation (exit 2)" -- bash "$GEN_453"
expect_output "Templates/EMPLOYEE_BRIEF.md has 0 lines that begin with"
TOTAL=$((TOTAL + 1))
if [ -n "$(ls -A .claude/agents 2>/dev/null)" ]; then
  printf '   FAIL an agent was written without the rule\n'
  FAILED=$((FAILED + 1))
else
  [ -n "$VERBOSE" ] && printf '   ok   no agent is written without the rule\n'
fi
expect 2 "a template without the rule: --check is not evaluated (exit 2)" -- bash "$GEN_453" --check --format tsv
{ cat "$WORK/brief-453.md"; grep -E -- "$RULE_RE_453" "$WORK/brief-453.md"; } > "$TPL_453"
expect 2 "a template that states the rule twice: no generation (exit 2)" -- bash "$GEN_453"
expect_output "Templates/EMPLOYEE_BRIEF.md has 2 lines that begin with"
rm -f "$TPL_453"
expect 2 "no template: no generation (exit 2)" -- bash "$GEN_453"
expect_output "Templates/EMPLOYEE_BRIEF.md not found."
expect 2 "no template: --check is not evaluated (exit 2)" -- bash "$GEN_453" --check --format tsv
expect_output "Templates/EMPLOYEE_BRIEF.md not found."

# The quick check (session start) and --print-tier-map generate nothing, and
# read no template.
cp "$WORK/brief-453.md" "$TPL_453"
bash "$GEN_453" >/dev/null 2>&1
rm -f "$TPL_453"
expect 0 "no template: the quick check still runs" -- bash "$GEN_453" --check --quick --format tsv
expect 0 "no template: --print-tier-map still runs" -- bash "$GEN_453" --print-tier-map
cd "$HERE" || exit 1

# ------ generate-agents.sh: a project's own agent; a linked framework (WU-IAENG-454) --
#
# Issue #516. An existing Claude Code project often keeps agents of its own in
# .claude/agents/, under names the framework's Employees take (code-reviewer.md,
# backend-engineer.md). The generator replaced such a file after a content
# diff only. A path that holds no file with the generated header is now never
# replaced: the generation names it, writes the other agents and exits 1 with
# the command that regenerates, and --check, full or quick, reports it.
#
# Issue #476. An agent names the framework's directory in the project, the
# ia-engineering/ prefix, when a walk up from the framework reaches the
# project. A framework directory that is a link or a junction is not under the
# project physically, so the walk missed it and the sentence was lost. The
# walk now also goes up the path the generator was reached by, and the command
# --check prints goes through the link too.
#
# Review round 1 of PR #528. The header is the comment opened on the first
# line after the frontmatter that is not blank (QA, DEF-IAENG-454-01), and both
# its lines must be in that comment; a dangling link is never replaced and is
# not missing (Code Reviewer, Major 1); the command --check prints goes
# through the link from any directory (Code Reviewer, Minor 1).

section "generate-agents.sh — a project's own agent is never replaced; a linked framework keeps its prefix (WU-IAENG-454, #516, #476)"

# pass_454 / fail_454 <label> [detail] — one check, counted.
pass_454() { TOTAL=$((TOTAL + 1)); [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$1"; return 0; }
fail_454() {
  TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
  printf '   FAIL %s\n' "$1"
  [ -z "${2:-}" ] || printf '%s\n' "$2" | sed 's/^/        | /'
  return 0
}
T454=$'\t'
BT454='`'
# The reasons the generator gives, written out here, never read from it.
OWN_FILE_454="not a generated agent: it has no generated header, so it is the project's own file, which a generation never replaces. Rename it, its file and the name: in its frontmatter if it has one, or move it elsewhere; its Employee's agent is written once that name is free"
OWN_ENTRY_454="not a generated agent: it is not a regular file, which a generation never replaces. Move it elsewhere; its Employee's agent is written once that name is free"
# regen_454 — the command printed after "Regenerate" by the last run.
regen_454() { sed -n '/^  Regenerate/{n;s/^    //;p;}' <<< "$LAST_OUTPUT" | head -n 1; }
# same_454 <file> <saved> <label> — <file> is <saved>, byte for byte.
same_454() { if cmp -s "$1" "$2"; then pass_454 "$3"; else fail_454 "$3" "$(head -n 12 "$1" 2>&1)"; fi; }
# generated_454 <file> <label> — <file> is an agent the generator wrote.
generated_454() {
  if grep -qxF '  Generator: Adapters/ai-runtimes/generate-agents.sh --target claude-code' "$1" 2>/dev/null; then
    pass_454 "$2"
  else
    fail_454 "$2" "$(head -n 12 "$1" 2>&1)"
  fi
}
# link_454 <link> <target> — a directory link: ln -s, or, where ln -s copies
# (Git Bash), a Windows junction. True when <link> is a link to <target>.
link_454() {
  ln -s "$2" "$1" 2>/dev/null
  if ! [ -L "$1" ]; then
    rm -rf "$1"
    if command -v cygpath >/dev/null 2>&1 && command -v cmd >/dev/null 2>&1; then
      MSYS2_ARG_CONV_EXCL='*' cmd /c mklink /J "$(cygpath -w "$1")" "$(cygpath -w "$2")" >/dev/null 2>&1
    fi
  fi
  [ -L "$1" ] && [ "$1" -ef "$2" ]
}

# The bench, as WU-IAENG-453's: a framework copy with two Employees, one per
# default tier, and a project of its own beside it.
FW_454="$WORK/fw-454"
P_454="$WORK/p-454"
rm -rf "$FW_454" "$P_454"
mkdir -p "$FW_454" "$P_454/.claude/agents"
cp -R "$SCRIPTS/../../Adapters" "$SCRIPTS/../../Employees" "$SCRIPTS/../../Registry" "$SCRIPTS/../../Templates" "$FW_454/"
awk '/^  - name: /{ seen = 1; keep = ($0 == "  - name: Software Architect" || $0 == "  - name: DevOps Engineer") } !seen || keep' \
  "$SCRIPTS/../../Registry/employees.yml" > "$FW_454/Registry/employees.yml"
GEN_454="$FW_454/Adapters/ai-runtimes/generate-agents.sh"
A_454=.claude/agents/devops-engineer.md

# --- #516: the project's own devops-engineer.md, a name an Employee takes ----
cd "$P_454" || exit 1
printf '%s\n' "---" "name: devops-engineer" "description: This project's own DevOps agent, written by hand." "---" "" \
  "You keep this project's deployments green." > "$A_454"
cp "$A_454" "$WORK/own-454.md"
expect 1 "#516: a generation over the project's own agent exits 1" -- bash "$GEN_454"
expect_output "$P_454/$A_454: $OWN_FILE_454"
same_454 "$A_454" "$WORK/own-454.md" "#516: the project's own agent is left as it was, byte for byte"
generated_454 .claude/agents/software-architect.md "#516: the other Employee's agent is written"
REGEN_454="$(regen_454)"
if [ -n "$REGEN_454" ]; then
  pass_454 "#516: the generation prints the command that regenerates"
else
  fail_454 "#516: the generation prints the command that regenerates" "$LAST_OUTPUT"
fi
expect 1 "#516: --dry-run answers the same" -- bash "$GEN_454" --dry-run
expect_output "$P_454/$A_454: $OWN_FILE_454"
same_454 "$A_454" "$WORK/own-454.md" "#516: --dry-run leaves it as it was"
expect 1 "#516: --check reports it as the project's own file" -- bash "$GEN_454" --check --format tsv
expect_line "agent${T454}stale${T454}${A_454}${T454}${OWN_FILE_454}"
expect_line "agent${T454}current${T454}.claude/agents/software-architect.md${T454}"
expect 1 "#516: --check, text" -- bash "$GEN_454" --check
expect_output "  1 hold something that is not a generated agent, which a generation never"
expect_no_output "out of date with Employees/" "#516: --check does not call the project's own file out of date with Employees/"
expect 1 "#516: the quick check, which session start runs, reports it" -- bash "$GEN_454" --check --quick --format tsv
expect_line "agent${T454}stale${T454}${A_454}${T454}${OWN_FILE_454}"

# The header's lines quoted after a heading are not the header: the file is
# still the project's own.
printf '%s\n' "---" "name: devops-engineer" "---" "" "# Our DevOps agent" "" "<!--" \
  "  GENERATED FILE — do not edit." "" "  Generator: Adapters/ai-runtimes/generate-agents.sh --target claude-code" "-->" > "$A_454"
cp "$A_454" "$WORK/own2-454.md"
expect 1 "#516: the header's lines quoted after a heading: still the project's own" -- bash "$GEN_454"
same_454 "$A_454" "$WORK/own2-454.md" "#516: ... and left as it was"
expect 1 "#516: ... and the quick check agrees" -- bash "$GEN_454" --check --quick --format tsv
expect_line "agent${T454}stale${T454}${A_454}${T454}${OWN_FILE_454}"

# own_case_454 <label> — the file now at the agent's path is the project's own:
# the generation exits 1 naming it with its reason and leaves it, byte for
# byte, and the quick check, whose awk reads the header on lines of its own,
# reports it with the same reason. Five checks.
own_case_454() {
  cp "$A_454" "$WORK/case-454.md"
  expect 1 "#516: $1: the generation exits 1" -- bash "$GEN_454"
  expect_output "$P_454/$A_454: $OWN_FILE_454"
  same_454 "$A_454" "$WORK/case-454.md" "#516: $1: ... and leaves it as it was"
  expect 1 "#516: $1: ... and the quick check reports it" -- bash "$GEN_454" --check --quick --format tsv
  expect_line "agent${T454}stale${T454}${A_454}${T454}${OWN_FILE_454}"
}
# The header is where every version of the generator wrote it: the comment
# opened on the first line after the frontmatter that is not blank. Any other
# line there ends the search, a heading of any level among them (QA, PR #528,
# DEF-IAENG-454-01: the search ended only at a "# " heading, so this file was
# replaced).
printf '%s\n' "---" "name: devops-engineer" "---" "" "## Our DevOps agent" "" "<!--" \
  "  GENERATED FILE — do not edit." "" "  Generator: Adapters/ai-runtimes/generate-agents.sh --target claude-code" "-->" > "$A_454"
own_case_454 "the header's lines quoted after an ## heading"
# Both lines, in that comment (Code Reviewer, PR #528, Major 1): the GENERATED
# FILE line beside another tool's Generator: line is not the header.
printf '%s\n' "---" "name: devops-engineer" "---" "" "<!--" "  GENERATED FILE — do not edit." "" \
  "  Generator: our-own-tool --target claude-code" "-->" "" "Ours." > "$A_454"
own_case_454 "a first comment with the GENERATED FILE line and another tool's Generator: line"
# That comment only: the header's lines in a second comment are not the header.
printf '%s\n' "---" "name: devops-engineer" "---" "" "<!--" "  Our DevOps agent, kept by hand." "-->" "<!--" \
  "  GENERATED FILE — do not edit." "" "  Generator: Adapters/ai-runtimes/generate-agents.sh --target claude-code" "-->" > "$A_454"
own_case_454 "the header's lines in a second comment"
# After a frontmatter: every version wrote one on the file's first line, so a
# file without it is not a generated agent, even with the header's comment on
# its first line that is not blank.
printf '%s\n' "" "<!--" "  GENERATED FILE — do not edit." "" "  Generator: Adapters/ai-runtimes/generate-agents.sh --target claude-code" \
  "-->" "" "Ours, with no frontmatter." > "$A_454"
own_case_454 "the header's lines in a file with no frontmatter"
# An empty file holds no header either, and is left as it is.
: > "$A_454"
own_case_454 "an empty file"

# A file that cannot be read is not known to be a generated agent, and is
# never replaced either. chmod 000 makes it so on Linux for a user other than
# root; Git for Windows ignores chmod, so there a deny ACE does, and is taken
# off again (as in WU-IAENG-434's case).
cp "$WORK/own-454.md" "$A_454"
# unread_454 — takes the deny ACE off, where one was put, and makes the file
# readable again.
unread_454() {
  if command -v icacls >/dev/null 2>&1 && command -v cygpath >/dev/null 2>&1; then
    MSYS2_ARG_CONV_EXCL='*' icacls "$(cygpath -w "$A_454")" /remove:d "${USERNAME:-}" >/dev/null 2>&1
  fi
  chmod 644 "$A_454"
}
block_begin 3 "#516: an agent's path holding a file that cannot be read"
chmod 000 "$A_454" 2>/dev/null
if cat "$A_454" >/dev/null 2>&1 && command -v icacls >/dev/null 2>&1 && command -v cygpath >/dev/null 2>&1; then
  MSYS2_ARG_CONV_EXCL='*' icacls "$(cygpath -w "$A_454")" /deny "${USERNAME:-}:(R)" >/dev/null 2>&1
fi
if [ -f "$A_454" ] && ! cat "$A_454" >/dev/null 2>&1; then
  expect 1 "#516: a file that cannot be read at the agent's path: the generation exits 1" -- bash "$GEN_454"
  expect_output "$P_454/$A_454: it cannot be read, so it is not known to be a generated agent, and a generation never replaces it. Make it readable, or move it elsewhere"
  unread_454
  same_454 "$A_454" "$WORK/own-454.md" "#516: ... and it is left as it was"
else
  skip "$BLOCK_N" "no file can be made unreadable here: chmod 000 as root, and no icacls"
fi
unread_454
block_end

# A directory at the agent's path: nothing is moved into it.
rm -f "$A_454"
mkdir "$A_454"
expect 1 "#516: a directory at the agent's path: the generation exits 1" -- bash "$GEN_454"
expect_output "$P_454/$A_454: $OWN_ENTRY_454"
if [ -d "$A_454" ] && [ -z "$(ls -A "$A_454")" ]; then
  pass_454 "#516: ... and nothing is moved into the directory"
else
  fail_454 "#516: ... and nothing is moved into the directory" "$(ls -la "$A_454" 2>&1)"
fi
expect 1 "#516: --check reports the directory" -- bash "$GEN_454" --check --format tsv
expect_line "agent${T454}stale${T454}${A_454}${T454}${OWN_ENTRY_454}"
expect 1 "#516: ... and so does the quick check" -- bash "$GEN_454" --check --quick --format tsv
expect_line "agent${T454}stale${T454}${A_454}${T454}${OWN_ENTRY_454}"
rmdir "$A_454"

# A dangling link at the agent's path, its target gone: not a regular file, so
# never replaced, and not missing either, since something is there (Code
# Reviewer, PR #528, Major 1; QA Minor). A link to a directory then removed:
# ln -s, or under Git Bash a junction, as #476's block below makes them.
GONE_454="$WORK/gone-454"
mkdir -p "$GONE_454"
block_begin 7 "#516: a dangling link at the agent's path"
if link_454 "$A_454" "$GONE_454" && rmdir "$GONE_454" 2>/dev/null && [ -L "$A_454" ] && ! [ -e "$A_454" ]; then
  expect 1 "#516: a dangling link at the agent's path: the generation exits 1" -- bash "$GEN_454"
  expect_output "$P_454/$A_454: $OWN_ENTRY_454"
  if [ -L "$A_454" ] && ! [ -e "$A_454" ]; then
    pass_454 "#516: ... and the link is left as it was"
  else
    fail_454 "#516: ... and the link is left as it was" "$(ls -la "$A_454" 2>&1)"
  fi
  expect 1 "#516: --check reports the dangling link as not a regular file, not as missing" -- \
    bash "$GEN_454" --check --format tsv
  expect_line "agent${T454}stale${T454}${A_454}${T454}${OWN_ENTRY_454}"
  expect 1 "#516: ... and so does the quick check" -- bash "$GEN_454" --check --quick --format tsv
  expect_line "agent${T454}stale${T454}${A_454}${T454}${OWN_ENTRY_454}"
else
  skip "$BLOCK_N" "no dangling link can be made here: ln -s copies and no junction could be made"
fi
block_end
# The link itself is removed, never what it named (rm without -r).
rm -f "$A_454" 2>/dev/null
if [ -L "$A_454" ]; then rmdir "$A_454" 2>/dev/null; fi
rm -rf "$GONE_454"

# The remedy: the project's own agent renamed, its file and its name, then the
# command the generation printed, run as printed.
sed 's/^name: devops-engineer$/name: our-devops/' "$WORK/own-454.md" > .claude/agents/our-devops.md
cp .claude/agents/our-devops.md "$WORK/our-454.md"
expect 0 "#516: the own agent renamed, the printed command runs as printed" -- eval "$REGEN_454"
generated_454 "$A_454" "#516: ... and writes the Employee's agent"
same_454 .claude/agents/our-devops.md "$WORK/our-454.md" "#516: ... and leaves the renamed agent as it was"
expect 0 "#516: --check is green beside the project's own agent" -- bash "$GEN_454" --check --format tsv

# What the generator wrote is still replaced, as before: an agent edited by
# hand, its header kept, and one with CRLF line endings.
printf 'hand edit\n' >> "$A_454"
expect 1 "#516: an agent the generator wrote, edited by hand: out of date, not the project's own" -- \
  bash "$GEN_454" --check --format tsv
expect_line "agent${T454}stale${T454}${A_454}${T454}out of date with Employees/ or the roster"
expect 0 "#516: ... and replaced" -- bash "$GEN_454"
expect 0 "#516: ... and current" -- bash "$GEN_454" --check --format tsv
# Which difference --check names for a CRLF copy depends on the platform's awk
# (Git for Windows' drops the carriage return as it reads); what is pinned
# here is that its header is read through them, so it is not the project's.
sed 's/$/\r/' "$A_454" > "$WORK/crlf-454.md"
cp "$WORK/crlf-454.md" "$A_454"
expect 1 "#516: an agent the generator wrote, with CRLF line endings: stale" -- \
  bash "$GEN_454" --check --format tsv
expect_no_output "not a generated agent" "#516: ... and not the project's own: its header is read through the carriage returns"
expect 0 "#516: ... and replaced" -- bash "$GEN_454"
expect 0 "#516: ... and current" -- bash "$GEN_454" --check --format tsv

# --- #476: the framework directory is a link ---------------------------------
P2_454="$WORK/p2-454"
rm -rf "$P2_454"
mkdir -p "$P2_454"
# from_454 <dir> <label> — run from <dir>, --check, through the link, prints
# the command that regenerates; run as printed from there, that command
# leaves every agent current for a check through the link, so the prefix
# sentence is kept (Code Reviewer, PR #528, Minor 1: from a subdirectory, the
# command named the framework's physical path, and its agents were then out
# of date). Three checks.
from_454() {
  rm -f "$P2_454/.claude/agents/software-architect.md"
  cd "$1" || exit 1
  expect 1 "#476: from $2, --check through the link prints the command that regenerates" -- \
    bash "$P2_454/ia-engineering/Adapters/ai-runtimes/generate-agents.sh" --project "$P2_454" --check
  expect 0 "#476: from $2: ... which runs as printed" -- eval "$(regen_454)"
  cd "$P2_454" || exit 1
  expect 0 "#476: from $2: ... and every agent is current through the link, the prefix kept" -- \
    bash "$G2_454" --check --format tsv
}
block_begin 22 "#476: a framework directory that is a link"
if link_454 "$P2_454/ia-engineering" "$FW_454"; then
  cd "$P2_454" || exit 1
  G2_454=./ia-engineering/Adapters/ai-runtimes/generate-agents.sh
  expect 0 "#476: the agents are generated through the link" -- bash "$G2_454"
  if grep -qxF "This project imports IA Engineering at" "$A_454" \
    && grep -qxF "So does such a path written with the prefix" "$A_454" \
    && grep -qxF -- "${BT454}ia-engineering/${BT454}," "$A_454"; then
    pass_454 "#476: the agent names the ia-engineering/ prefix"
  else
    fail_454 "#476: the agent names the ia-engineering/ prefix" "$(sed -n '/^## Where the Framework Is$/,/^Read it there/p' "$A_454")"
  fi
  # The root is still the framework's own path, never the link's
  # (SEC-IAENG-467-01).
  ROOT2_454="$(sed -n "s/^Framework root: ${BT454}\(.*\)${BT454}\$/\1/p" "$A_454" | head -n 1)"
  case "$ROOT2_454" in
    *p2-454*) fail_454 "#476: the root is the framework's own path, not the link's" "$ROOT2_454" ;;
    *) if [ -n "$ROOT2_454" ] && [ "$ROOT2_454" -ef "$FW_454" ]; then
         pass_454 "#476: the root is the framework's own path, not the link's"
       else
         fail_454 "#476: the root is the framework's own path, not the link's" "${ROOT2_454:-<none>}"
       fi ;;
  esac
  expect 0 "#476: --check finds them current" -- bash "$G2_454" --check --format tsv
  expect 0 "#476: so does the quick check" -- bash "$G2_454" --check --quick --format tsv
  # The command --check prints goes through the link, so the agents it
  # writes keep the sentence.
  rm .claude/agents/software-architect.md
  expect 1 "#476: an agent removed: --check prints the command that regenerates" -- bash "$G2_454" --check
  expect_line "    ./ia-engineering/Adapters/ai-runtimes/generate-agents.sh --target claude-code"
  expect 0 "#476: the printed command runs as printed" -- eval "$(regen_454)"
  expect 0 "#476: ... and every agent is current, the prefix kept" -- bash "$G2_454" --check --format tsv
  # From a directory the link is not below, from one above both the link and
  # the framework, and from the framework's own directory, the link's target.
  mkdir -p "$P2_454/src"
  from_454 "$P2_454/src" "a subdirectory of the project"
  from_454 "$WORK" "a directory above both the link and the framework"
  from_454 "$FW_454" "the framework's own directory"
  # From the project by another path to it (a second link here; the project
  # as git spells it, in the drift check): the command stays relative,
  # through the link, as it was by identity before.
  rm -f "$P2_454/.claude/agents/software-architect.md"
  if link_454 "$WORK/alias-454" "$P2_454"; then
    cd "$WORK/alias-454" || exit 1
    expect 1 "#476: from the project by another path to it, --check through the link prints the command" -- \
      bash "$P2_454/ia-engineering/Adapters/ai-runtimes/generate-agents.sh" --check
    expect_line "    ./ia-engineering/Adapters/ai-runtimes/generate-agents.sh --target claude-code"
    expect 0 "#476: from the project by another path to it: ... which runs as printed" -- eval "$(regen_454)"
    cd "$P2_454" || exit 1
    expect 0 "#476: from the project by another path to it: ... and every agent is current through the link" -- \
      bash "$G2_454" --check --format tsv
  else
    skip 4 "no second directory link can be made here: ln -s copies and no junction could be made"
  fi
  # The link itself is removed, never what it names (rm without -r).
  rm -f "$WORK/alias-454" 2>/dev/null
  if [ -L "$WORK/alias-454" ]; then rmdir "$WORK/alias-454" 2>/dev/null; fi
else
  skip "$BLOCK_N" "no directory link can be made here: ln -s copies and no junction could be made"
fi
block_end
cd "$HERE" || exit 1

# ------------------------- setup-project.sh: CLAUDE.md and SESSION_STATE.md ---
#
# WU-IAENG-468, issue #560. An adopter worked for days with no CLAUDE.md and
# no .ia-engineering/SESSION_STATE.md: the contract came later by an ordinary
# Pull Request, and nothing created the state file. The installation now
# writes both, the contract minimal, and never overwrites either.
#
# The chain is the real setup-project.sh and its step 1 the real bootstrap,
# install.sh included, in a framework fixture imported as a submodule. Steps
# 2 to 4 are stand-ins: they write neither file, and the real ones take
# minutes.

section "setup-project.sh — CLAUDE.md and SESSION_STATE.md from installation, never overwritten (WU-IAENG-468, #560)"

FW_468="$WORK/fw-468"
rm -rf "$FW_468"
mkdir -p "$FW_468"
cd "$FW_468" || exit 1
git init -q -b main .
git config user.email test@example.invalid
git config user.name "Test Runner"
git config commit.gpgsign false
git config core.autocrlf false
cp -R "$SCRIPTS/.." ./Adapters
cp -R "$SCRIPTS/../../Registry" ./Registry
cp -R "$SCRIPTS/../../Templates" ./Templates
# The documents the generated contract cites, so each path in it can be
# resolved from the project root as a session would.
cp -R "$SCRIPTS/../../Core" ./Core
cp -R "$SCRIPTS/../../Standards" ./Standards
cp -R "$SCRIPTS/../../Workflows" ./Workflows
cp "$SCRIPTS/../../.gitattributes" ./.gitattributes
for s468 in Adapters/ai-runtimes/generate-agents.sh \
            Adapters/ai-runtimes/claude-code/install-hooks.sh \
            Adapters/ai-runtimes/claude-code/install-skills.sh; do
  cat > "$s468" <<'EOF'
#!/usr/bin/env bash
echo "$(basename "$0"): stand-in ran"
exit 0
EOF
done
git add -A && git commit -q -m "framework fixture"
CHAIN_468=./ia-engineering/Adapters/scripts/setup-project.sh
BOOT_468=./ia-engineering/Adapters/scripts/setup-project-bootstrap.sh
SS_468=.ia-engineering/SESSION_STATE.md
TODAY_468="$(LC_ALL=C date '+%d %B %Y')"
TODAY_468="${TODAY_468#0}"
BT_468=$'\x60'   # a backtick, kept out of quoted literals (SC2016)

# project_468 <name> [<framework path>] — a project as /ia-init finds it: git
# init, the framework added as a submodule (at ia-engineering unless named)
# and staged, no commit yet. Leaves the shell inside it.
project_468() {
  rm -rf "${WORK:?}/$1"
  mkdir -p "$WORK/$1"
  cd "$WORK/$1" || exit 1
  git init -q -b main .
  git config user.email test@example.invalid
  git config user.name "Test Runner"
  git config commit.gpgsign false
  git config core.autocrlf false
  git -c protocol.file.allow=always submodule add -q "$FW_468" "${2:-ia-engineering}" >/dev/null 2>&1
}

# unresolved_468 <framework path> — each framework path CLAUDE.md cites that
# does not resolve from the project root, as a session reads it: a path under
# <framework path> that is not there, or one cited bare (`Standards/...`),
# whose first directory is the framework's. A placeholder (<runtime>) ends
# the path; a project path (.ia-engineering/, .claude/) is not the framework's.
unresolved_468() {
  local t p
  grep -o -- "${BT_468}[^${BT_468}]*${BT_468}" CLAUDE.md | tr -d "$BT_468" | sort -u |
    while IFS= read -r t; do
      p="${t#./}"
      p="${p%%<*}"
      case "$p" in */*) ;; *) continue ;; esac
      case "$p" in
        "$1"/*) [ -e "$p" ] || printf '%s\n' "$t" ;;
        *) if [ -d "$1/${p%%/*}" ]; then printf '%s\n' "$t"; fi ;;
      esac
    done
}

# sums_468 — what a second run must leave as it is: both files, .gitignore,
# and git's view of the working tree, ignored files included.
sums_468() {
  {
    cksum CLAUDE.md "$SS_468" .gitignore 2>&1
    git --no-optional-locks status --porcelain --ignored --untracked-files=all
  }
}

# --- a new project: both files, from the installation ----------------------------
project_468 "proj-468 new"
expect 0 "a new project, no commit yet: the installation exits 0" -- bash "$CHAIN_468" node
expect_output "+ CLAUDE.md"
expect_output "+ $SS_468"
expect_output "  CLAUDE.md              minimal, from Templates/PROJECT_CLAUDE.md: commit it with the files this run installed."
expect_output "  SESSION_STATE.md       $SS_468, gitignored, never committed: keep Blocked On"
expect 0 "CLAUDE.md is written at the project root" -- test -f CLAUDE.md
# DEF-583-01: the block cites some framework documents bare; written as they
# are, they resolve from the framework's root, not the project's.
UNRESOLVED_468="$(unresolved_468 ia-engineering | paste -sd ' ' -)"
expect 0 "... every framework path it cites resolves from the project root (unresolved: ${UNRESOLVED_468:-none})" -- \
  test -z "$UNRESOLVED_468"
expect 0 "... a framework path the block cites bare is written under the framework's path" -- \
  grep -qF -- "${BT_468}ia-engineering/Standards/COMMIT_STANDARD.md${BT_468}" CLAUDE.md
expect 0 "... a placeholder kept as it is, under the framework's path" -- \
  grep -qF -- "${BT_468}ia-engineering/Adapters/ai-runtimes/<runtime>/${BT_468}" CLAUDE.md
expect 0 "... its title is the project's name" -- test "$(head -n 1 CLAUDE.md)" = "# proj-468 new"
expect 0 "... it says the project is governed by IA Engineering, and where the framework is" -- \
  grep -qxF -- "This project is governed by IA Engineering, imported at ${BT_468}ia-engineering/${BT_468}." CLAUDE.md
expect 0 "... it names the Main Agent's Core document by its path from the project root" -- \
  grep -qF 'ia-engineering/Core/MAIN_AGENT_CONDUCT.md' CLAUDE.md
expect 0 "... and the Working Method's fresh-clone commands" -- \
  grep -qF './ia-engineering/Adapters/scripts/install.sh' CLAUDE.md
expect 0 "... it marks plainly what the contract Work Unit completes" -- grep -qxF '# To Complete' CLAUDE.md
expect 0 "... and lists the template's sections still to write, # Project among them" -- \
  grep -qxF -- "- ${BT_468}# Project${BT_468}" CLAUDE.md
expect 0 "... # What Constitutes PROOF among them" -- grep -qxF -- "- ${BT_468}# What Constitutes PROOF${BT_468}" CLAUDE.md
expect 1 "... no bracket left: not a page of placeholders" -- grep -qF '[' CLAUDE.md
expect 1 "... the block only: no fence line from the template" -- grep -qE '^```' CLAUDE.md
expect 1 "... and no carriage return" -- grep -q $'\r' CLAUDE.md
expect 0 "the state file is written" -- test -f "$SS_468"
expect 0 "... from the template's block, with the project's name" -- grep -qxF '# SESSION STATE — proj-468 new' "$SS_468"
expect 0 "... and today's date, as session start parses it" -- grep -qxF -- "_Last updated: $TODAY_468 by Test Runner_" "$SS_468"
expect 0 "... with the section for what waits on the Director" -- grep -qxF '## Blocked On — and On Whom' "$SS_468"
expect 0 "... and the section for deviations in force" -- \
  grep -qxF '## Governance Deviations in Force — and How Each Is Restored' "$SS_468"
expect 0 "the state file is ignored by git in the installed project" -- git check-ignore -q "$SS_468"
expect 0 "... by the .gitignore rule install.sh writes" -- grep -qxF -- "$SS_468" .gitignore
STATUS_468="$(git status --porcelain --untracked-files=all)"
expect 0 "git status offers CLAUDE.md for the adoption commit" -- grep -qxF '?? CLAUDE.md' <<< "$STATUS_468"
expect 1 "... and never the state file" -- grep -qF 'SESSION_STATE' <<< "$STATUS_468"

# --- a second run changes nothing ------------------------------------------------
SUMS_468="$(sums_468)"
expect 0 "a second run of the installation exits 0" -- bash "$CHAIN_468" node
expect_output "= CLAUDE.md already exists: left as it is, byte for byte."
expect_output "= $SS_468 already exists: left as it is, byte for byte."
expect_output "  CLAUDE.md              minimal, from Templates/PROJECT_CLAUDE.md: commit it with the files this run installed."
expect 0 "... and changes nothing: both files, .gitignore and git status as they were" -- \
  test "$(sums_468)" = "$SUMS_468"

# --- a project mid-work: its own files stay byte-identical -------------------------
project_468 proj-468-own
git commit -q -m "chore(adopt): add the framework submodule"
printf '# Our contract\n\nBuild: make all\n' > CLAUDE.md
mkdir -p .ia-engineering
printf '# SESSION STATE — ours\n\n_Last updated: 1 December 2026 by us_\n\n16 questions wait on the Director.\n' > "$SS_468"
OWN_468="$(cksum CLAUDE.md "$SS_468")"
expect 0 "a project with its own CLAUDE.md and state file: the installation exits 0" -- bash "$CHAIN_468" node
expect_output "= CLAUDE.md already exists: left as it is, byte for byte."
expect_output "= $SS_468 already exists: left as it is, byte for byte."
expect_output "  CLAUDE.md              already present: merge the Template block of Templates/PROJECT_CLAUDE.md"
expect 0 "... both files are byte-identical" -- test "$(cksum CLAUDE.md "$SS_468")" = "$OWN_468"
expect 0 "the bootstrap with --force leaves both as they are too: no --force path for them" -- \
  bash "$BOOT_468" node --force
expect_output "= CLAUDE.md already exists: left as it is, byte for byte."
expect 0 "... both files are byte-identical" -- test "$(cksum CLAUDE.md "$SS_468")" = "$OWN_468"

# --- a contract Claude Code reads elsewhere: no second one beside it -----------------
project_468 proj-468-dotclaude
mkdir -p .claude
printf '# Our contract\n' > .claude/CLAUDE.md
expect 0 "a project whose contract is .claude/CLAUDE.md: the installation exits 0" -- bash "$CHAIN_468" node
expect_output "= CLAUDE.md not written: .claude/CLAUDE.md is this project's contract, left as it is."
# DEF-583-03: the closing report names the file that is there, not a root one.
expect_output "  CLAUDE.md              not written, .claude/CLAUDE.md is the contract: merge the Template block"
expect_output "of Templates/PROJECT_CLAUDE.md into .claude/CLAUDE.md, never copy the block"
expect 1 "... it is not told a root CLAUDE.md is present" -- grep -qF 'already present: merge' <<< "$LAST_OUTPUT"
expect 1 "... no root CLAUDE.md is written beside it" -- test -e CLAUDE.md
project_468 proj-468-agents
printf '# Agents\n' > AGENTS.md
expect 0 "a project with an AGENTS.md and no CLAUDE.md: the installation exits 0" -- bash "$CHAIN_468" node
expect_output "= CLAUDE.md not written: this project has an AGENTS.md"
expect 1 "... no CLAUDE.md is written: Claude Code would stop reading AGENTS.md" -- test -e CLAUDE.md
expect 0 "... the state file is written all the same" -- test -f "$SS_468"

# An AGENTS.md below the root counts too, tracked or not yet added: a new
# project's files are untracked until its first add.
project_468 proj-468-nested
mkdir -p docs
printf '# Agents\n' > docs/AGENTS.md
git add docs/AGENTS.md
expect 0 "a project with a tracked docs/AGENTS.md: the bootstrap exits 0" -- bash "$BOOT_468" node
expect_output "= CLAUDE.md not written: this project has an AGENTS.md (docs/AGENTS.md)"
expect 1 "... no CLAUDE.md is written" -- test -e CLAUDE.md
git rm -q --cached docs/AGENTS.md
expect 0 "a project with a docs/AGENTS.md not yet tracked: the bootstrap exits 0" -- bash "$BOOT_468" node
expect_output "= CLAUDE.md not written: this project has an AGENTS.md (docs/AGENTS.md)"
expect 1 "... no CLAUDE.md is written" -- test -e CLAUDE.md

# DEF-583-04: a contract named in another case is still the contract. On a
# case-sensitive file system a second CLAUDE.md would be written beside it;
# the two collide on a Windows or macOS checkout. Counted by listing, so the
# check means the same on either kind of file system.
claude_md_count_468() {
  local f n=0
  for f in * .*; do
    case "$f" in [Cc][Ll][Aa][Uu][Dd][Ee].[Mm][Dd]) n=$((n + 1)) ;; esac
  done
  echo "$n"
}
project_468 proj-468-case
printf '# Our contract, named in another case\n' > Claude.md
CASE_468="$(cksum < Claude.md)"
expect 0 "a project with a Claude.md: the bootstrap exits 0" -- bash "$BOOT_468" node
expect_output "= Claude.md already exists: left as it is, byte for byte."
expect 0 "... no second contract: one file named CLAUDE.md in any case" -- test "$(claude_md_count_468)" = 1
expect 0 "... and Claude.md is byte-identical" -- test "$(cksum < Claude.md)" = "$CASE_468"
project_468 proj-468-case-agents
printf '# Agents\n' > Agents.md
expect 0 "a project with an Agents.md: the bootstrap exits 0" -- bash "$BOOT_468" node
expect_output "= CLAUDE.md not written: this project has an AGENTS.md (Agents.md)"
expect 0 "... no CLAUDE.md in any case" -- test "$(claude_md_count_468)" = 0

# --- the framework at another path: only its paths are rewritten ------------------
# The review of PR #583: rewriting every "ia-engineering/" also rewrote the
# project's own .ia-engineering/, so the contract sent each session to a
# state file that does not exist.
project_468 proj-468-vendor vendor/iae
expect 0 "the framework at vendor/iae: the bootstrap exits 0" -- \
  bash ./vendor/iae/Adapters/scripts/setup-project-bootstrap.sh node
expect_output "+ CLAUDE.md"
expect 0 "... the contract names the framework at its path" -- \
  grep -qxF -- "This project is governed by IA Engineering, imported at ${BT_468}vendor/iae/${BT_468}." CLAUDE.md
expect 0 "... the project's state file keeps its path" -- \
  grep -qxF -- "2. ${BT_468}.ia-engineering/SESSION_STATE.md${BT_468} — where things actually stand." CLAUDE.md
expect 0 "... and so does its glossary" -- \
  grep -qF -- "Domain terms mean what ${BT_468}.ia-engineering/DOMAIN_GLOSSARY.md${BT_468} says they mean" CLAUDE.md
expect 1 "... no framework path is left at ia-engineering/" -- grep -qE '(^|[^.])ia-engineering/' CLAUDE.md
UNRESOLVED_468="$(unresolved_468 vendor/iae | paste -sd ' ' -)"
expect 0 "... every framework path it cites resolves from the project root (unresolved: ${UNRESOLVED_468:-none})" -- \
  test -z "$UNRESOLVED_468"

# --- a CLAUDE.md that appears after the existence test is not overwritten ----------
# The write is noclobber. A mktemp stand-in on PATH creates CLAUDE.md once
# the contract step has begun (its header is in the run's output), which is
# after the existence test and before the write.
project_468 proj-468-race
MKTEMP_468="$(command -v mktemp)"
mkdir -p "$WORK/bin-468"
cat > "$WORK/bin-468/mktemp" <<EOF
#!/usr/bin/env bash
if grep -qF -- '--- Project contract and state ---' "\$RACE_OUT_468" 2>/dev/null && [ ! -e CLAUDE.md ]; then
  printf '# Written in the race\n' > CLAUDE.md
fi
exec "$MKTEMP_468" "\$@"
EOF
cat > "$WORK/race-468.sh" <<'EOF'
#!/usr/bin/env bash
bash ./ia-engineering/Adapters/scripts/setup-project-bootstrap.sh node > "$RACE_OUT_468" 2>&1
s=$?
cat "$RACE_OUT_468"
exit "$s"
EOF
chmod +x "$WORK/bin-468/mktemp" "$WORK/race-468.sh"
expect 1 "a CLAUDE.md created between the existence test and the write: the bootstrap exits 1" -- \
  env PATH="$WORK/bin-468:$PATH" RACE_OUT_468="$WORK/race-468.out" bash "$WORK/race-468.sh"
expect_output "! CLAUDE.md not written: it exists now"
expect 0 "... the file created in between is kept, byte for byte" -- \
  test "$(cat CLAUDE.md)" = "# Written in the race"

# --- --dry-run writes neither --------------------------------------------------------
project_468 proj-468-dry
expect 0 "the bootstrap --dry-run exits 0" -- bash "$BOOT_468" node --dry-run
expect_output "[dry-run] write CLAUDE.md"
expect_output "[dry-run] write $SS_468"
expect 1 "... and writes no CLAUDE.md" -- test -e CLAUDE.md
expect 1 "... and no state file" -- test -e "$SS_468"

# --- fails closed: a template that is not what it fills ----------------------------
project_468 proj-468-shape
cp ia-engineering/Templates/PROJECT_CLAUDE.md "$WORK/claude-468-orig.md"
sed 's/^\[Name or role\.\] The Director/The Director/' "$WORK/claude-468-orig.md" > ia-engineering/Templates/PROJECT_CLAUDE.md
expect 1 "a template whose block changed shape: the bootstrap exits 1" -- bash "$BOOT_468" node
expect_output "! CLAUDE.md not written:"
expect_output "changed shape"
expect 1 "... and writes no CLAUDE.md" -- test -e CLAUDE.md
# A kept section renamed: the contract would ship without it.
sed 's/^# Domain Glossary$/# Glossary/' "$WORK/claude-468-orig.md" > ia-engineering/Templates/PROJECT_CLAUDE.md
expect 1 "a template whose kept section is renamed: the bootstrap exits 1" -- bash "$BOOT_468" node
expect_output "changed shape"
expect_output "the section: # Domain Glossary"
expect 1 "... and writes no CLAUDE.md" -- test -e CLAUDE.md
# A kept section twice: the contract would hold it twice.
awk '$0 == "# Open Questions" { print "# Director"; print "" } { print }' "$WORK/claude-468-orig.md" \
  > ia-engineering/Templates/PROJECT_CLAUDE.md
expect 1 "a template that holds a kept section twice: the bootstrap exits 1" -- bash "$BOOT_468" node
expect_output "the section: # Director"
expect 1 "... and writes no CLAUDE.md" -- test -e CLAUDE.md
cp "$WORK/claude-468-orig.md" ia-engineering/Templates/PROJECT_CLAUDE.md
rm ia-engineering/Templates/PROJECT_CLAUDE.md
expect 1 "a template missing: the bootstrap exits 1" -- bash "$BOOT_468" node
expect_output "template not found"
expect 1 "... and writes no CLAUDE.md" -- test -e CLAUDE.md
git -C ia-engineering checkout -q -- Templates/PROJECT_CLAUDE.md

cd "$HERE" || exit 1

# ------------------------------------------------------- setup-project.sh ---
#
# WU-IAENG-465, issue #554. setup-project.sh runs the four installation
# scripts of README.md, Getting Started, in one command. These cases pin its
# own decisions: the order of the steps, announced before the first runs; the
# stop at the first step that fails, with that step and its status named; a
# run of the same command after a failure; the stacks it refuses before any
# step runs; where it refuses to run; core.hooksPath; and a step's own output,
# a refusal included, reaching the reader unchanged on its own stream.
#
# The four scripts are stand-ins, so the section runs in seconds: each logs
# its name and arguments, prints one line, and exits with the status its
# control file gives it (0 without one). The chain is the real script, in a
# framework fixture that a project imports as a submodule, as an adopter's
# does. The real four, run by the real chain, are the end-to-end run in the
# Work Unit's Pull Request, outside this suite.

section "setup-project.sh — the four installation steps in one command (WU-IAENG-465, #554)"

STEPS_465_LOG="$WORK/steps-465.log"
STEPS_465_CTL="$WORK/steps-465-ctl"
export STEPS_465_LOG STEPS_465_CTL
mkdir -p "$STEPS_465_CTL"

# stand_in_465 <path> [<line>] — a stand-in at <path>; <line>, when given,
# follows the shebang (the bootstrap's VALID_STACKS line).
stand_in_465() {
  mkdir -p "$(dirname "$1")"
  {
    echo '#!/usr/bin/env bash'
    [ -n "${2:-}" ] && printf '%s\n' "$2"
    cat <<'EOF'
# A stand-in (Adapters/scripts/tests/run.sh, WU-IAENG-465).
me="$(basename "$0")"
echo "$me${*:+ $*}" >> "$STEPS_465_LOG"
echo "$me: stand-in ran"
if [ -f "$STEPS_465_CTL/$me.err" ]; then cat "$STEPS_465_CTL/$me.err" >&2; fi
if [ -f "$STEPS_465_CTL/$me.rc" ]; then exit "$(cat "$STEPS_465_CTL/$me.rc")"; fi
exit 0
EOF
  } > "$1"
}

# reset_465 — an empty log, and every stand-in back to exit 0, silent on stderr.
reset_465() {
  : > "$STEPS_465_LOG"
  rm -f "$STEPS_465_CTL"/*.rc "$STEPS_465_CTL"/*.err
}

# log_is_465 <description> [<line>...] — the steps that ran, and their
# arguments, are exactly these lines, in this order (none: no step ran).
log_is_465() {
  local desc="$1" want="" got l
  shift
  for l in "$@"; do want="$want$l"$'\n'; done
  got="$(cat "$STEPS_465_LOG"; printf .)"
  TOTAL=$((TOTAL + 1))
  if [ "$got" = "$want." ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$desc"
    return 0
  fi
  printf '   FAIL %s\n' "$desc"
  printf '%s\n' "the steps that ran:" "${got%.}" | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
  return 1
}

VALID_465="$(grep -m1 -- '^VALID_STACKS=' "$SCRIPTS/setup-project-bootstrap.sh")"
STACKS_465="$(sed -n 's/^VALID_STACKS="\([^"]*\)".*/\1/p' <<< "$VALID_465")"

new_repo fw-465
mkdir -p Adapters/scripts Adapters/git-hooks
cp "$SCRIPTS/setup-project.sh" Adapters/scripts/setup-project.sh
stand_in_465 Adapters/scripts/setup-project-bootstrap.sh "$VALID_465"
stand_in_465 Adapters/ai-runtimes/generate-agents.sh
stand_in_465 Adapters/ai-runtimes/claude-code/install-hooks.sh
stand_in_465 Adapters/ai-runtimes/claude-code/install-skills.sh
echo "a stand-in hook" > Adapters/git-hooks/commit-msg
git add -A && git commit -q -m "framework fixture"
FW_465="$PWD"
new_repo project-465
git -c protocol.file.allow=always submodule add -q "$FW_465" ia-engineering >/dev/null 2>&1
git commit -q -m "chore(adopt): add the framework submodule"
P_465="$PWD"
CHAIN_465=./ia-engineering/Adapters/scripts/setup-project.sh
S1_465="./ia-engineering/Adapters/scripts/setup-project-bootstrap.sh"
S2_465="./ia-engineering/Adapters/ai-runtimes/generate-agents.sh"
S3_465="./ia-engineering/Adapters/ai-runtimes/claude-code/install-hooks.sh"
S4_465="./ia-engineering/Adapters/ai-runtimes/claude-code/install-skills.sh"

# The order, announced first; nothing forced; nothing written by the chain.
reset_465
expect 0 "the four steps run and it exits 0" -- bash "$CHAIN_465" node
expect_line "  1. $S1_465 node"
expect_line "  2. $S2_465"
expect_line "  3. $S3_465"
expect_line "  4. $S4_465"
expect_line "== Step 2 of 4: $S2_465"
expect_output "setup-project.sh: 4 of 4 steps done. Nothing was committed."
log_is_465 "the four ran in README's order, the stack given to the bootstrap only, and no --force" \
  "setup-project-bootstrap.sh node" "generate-agents.sh" "install-hooks.sh" "install-skills.sh"
# The last announced step's line, then the first step's output: both found,
# in that order.
A_465="$(grep -nxF -- "  4. $S4_465" <<< "$LAST_OUTPUT" | head -1 | cut -d: -f1)"
B_465="$(grep -nxF -- "setup-project-bootstrap.sh: stand-in ran" <<< "$LAST_OUTPUT" | head -1 | cut -d: -f1)"
ORDER_465=no
if [ "${A_465:-0}" -gt 0 ] && [ "${B_465:-0}" -gt "${A_465:-0}" ]; then ORDER_465=yes; fi
expect 0 "every step is announced before the first one runs (lines ${A_465:-none} and ${B_465:-none})" -- \
  test "$ORDER_465" = yes
expect 0 "the chain writes nothing of its own: git status is clean after the run" -- \
  test -z "$(git status --porcelain)"

# The first step that fails stops the chain, named with its status; the same
# command, run again once the cause is gone, runs every step.
reset_465
echo 1 > "$STEPS_465_CTL/generate-agents.sh.rc"
expect 1 "step 2 fails: the chain stops, exit 1" -- bash "$CHAIN_465" node
expect_output "setup-project.sh: step 2 of 4 failed: $S2_465 exited with status 1."
expect_line "    3. $S3_465"
expect_line "    4. $S4_465"
expect_line "    ./ia-engineering/Adapters/scripts/setup-project.sh node"
log_is_465 "... the steps after it are not run" "setup-project-bootstrap.sh node" "generate-agents.sh"
reset_465
expect 0 "the same command, run again after the failure: exit 0" -- bash "$CHAIN_465" node
log_is_465 "... every step runs again, in order, from the first" \
  "setup-project-bootstrap.sh node" "generate-agents.sh" "install-hooks.sh" "install-skills.sh"
reset_465
echo 7 > "$STEPS_465_CTL/install-skills.sh.rc"
expect 1 "the last step exits 7: the chain exits 1" -- bash "$CHAIN_465" node
expect_output "setup-project.sh: step 4 of 4 failed: $S4_465 exited with status 7."
expect 0 "... and lists no step as not run" -- test "$(grep -c -- 'Not run:' <<< "$LAST_OUTPUT")" = 0

# A step's refusal reaches the reader as the step wrote it, on stderr.
reset_465
REFUSAL1_465="! .claude is a link to $WORK/elsewhere-465/.claude, not a directory of this project's own. Not changed."
REFUSAL2_465="  Replace the link with a directory of this project's own, and re-run."
printf '%s\n' "$REFUSAL1_465" "$REFUSAL2_465" > "$STEPS_465_CTL/install-hooks.sh.err"
echo 1 > "$STEPS_465_CTL/install-hooks.sh.rc"
expect 1 "step 3 refuses: the chain exits 1" -- bash "$CHAIN_465" node
expect_line "$REFUSAL1_465"
expect_line "$REFUSAL2_465"
expect_output "setup-project.sh: step 3 of 4 failed: $S3_465 exited with status 1."
log_is_465 "... step 4 is not run" "setup-project-bootstrap.sh node" "generate-agents.sh" "install-hooks.sh"
bash "$CHAIN_465" node > "$WORK/out-465" 2> "$WORK/err-465"
expect 0 "the refusal reaches stderr, byte for byte" -- grep -qxF -- "$REFUSAL1_465" "$WORK/err-465"
expect 1 "... and not stdout" -- grep -qF -- ".claude is a link" "$WORK/out-465"
expect 0 "a step's stdout stays on stdout" -- grep -qxF -- "install-hooks.sh: stand-in ran" "$WORK/out-465"

# The stacks: those setup-project-bootstrap.sh takes, read from it; anything
# else refused before a step runs. No option, --force included.
reset_465
expect 2 "no stack: refused, exit 2" -- bash "$CHAIN_465"
expect_output "setup-project.sh: no stack given. Nothing was run."
expect_output "(stack: $STACKS_465)"
expect 2 "an unknown stack: refused, exit 2" -- bash "$CHAIN_465" cobol
expect_output "setup-project.sh: unknown stack 'cobol'. Nothing was run."
expect 2 "two stacks: refused, exit 2" -- bash "$CHAIN_465" node web
# Two stacks in one argument are no stack: compared whole, word by word, not
# searched for in the list (PR #556, Security Engineer S2). The line break,
# flattened, keeps the refusal on one line.
expect 2 "one argument holding two stacks, 'node web': refused, exit 2" -- bash "$CHAIN_465" "node web"
expect_output "setup-project.sh: unknown stack 'node web'. Nothing was run."
expect 2 "... a line break between the two: refused, exit 2" -- bash "$CHAIN_465" $'node\nweb'
expect_line "setup-project.sh: unknown stack 'node web'. Nothing was run."
expect 2 "--force: refused, exit 2" -- bash "$CHAIN_465" node --force
expect_output "setup-project.sh: unknown option '--force'. Nothing was run."
log_is_465 "... none of the four ran a step"
stand_in_465 ia-engineering/Adapters/scripts/setup-project-bootstrap.sh 'VALID_STACKS="node rust"'
expect 0 "a stack the bootstrap's VALID_STACKS gains is taken: the list is read, not restated" -- bash "$CHAIN_465" rust
log_is_465 "... and given to the bootstrap" \
  "setup-project-bootstrap.sh rust" "generate-agents.sh" "install-hooks.sh" "install-skills.sh"
stand_in_465 ia-engineering/Adapters/scripts/setup-project-bootstrap.sh
reset_465
expect 2 "no VALID_STACKS line to read: not evaluated, exit 2" -- bash "$CHAIN_465" node
expect_output "could not read the stacks setup-project-bootstrap.sh takes from its VALID_STACKS line"
git -C ia-engineering checkout -q -- Adapters/scripts/setup-project-bootstrap.sh
rm ia-engineering/Adapters/ai-runtimes/claude-code/install-skills.sh
expect 2 "a step's script missing: exit 2 before step 1" -- bash "$CHAIN_465" node
expect_output "setup-project.sh: a step's script is not there: $S4_465. Nothing was run."
git -C ia-engineering checkout -q -- Adapters/ai-runtimes/claude-code/install-skills.sh
log_is_465 "... neither ran a step"

# Where it runs: the root of the project's work tree, never the framework's.
mkdir -p src
cd src || exit 1
expect 2 "run from a directory inside the project: refused, exit 2" -- \
  bash ../ia-engineering/Adapters/scripts/setup-project.sh node
expect_output "setup-project.sh: run it from the root of the project, not from a directory inside it."
cd "$P_465/ia-engineering" || exit 1
expect 2 "run in the framework checkout itself: refused, exit 2" -- bash Adapters/scripts/setup-project.sh node
expect_output "setup-project.sh: this is the IA Engineering checkout itself, not a project that imports it."
mkdir -p "$WORK/not-git-465"
cd "$WORK/not-git-465" || exit 1
expect 2 "run outside any git work tree: refused, exit 2" -- \
  env GIT_CEILING_DIRECTORIES="$WORK" bash "$P_465/ia-engineering/Adapters/scripts/setup-project.sh" node
expect_output "is not inside a git work tree."
log_is_465 "... none of the three ran a step"
cd "$P_465" || exit 1

# core.hooksPath (README's first check): a value of the project's own is
# refused before step 1; this framework's hooks, as step 1 writes them, are not.
git config core.hooksPath .husky/_
reset_465
expect 1 "core.hooksPath names the project's own hooks: refused before step 1, exit 1" -- bash "$CHAIN_465" node
expect_output "setup-project.sh: refused before step 1, nothing was run: core.hooksPath is set to .husky/_"
log_is_465 "... no step ran"
git config core.hooksPath "$FW_465/Adapters/git-hooks"
expect 1 "core.hooksPath names the same hooks in another checkout of the framework: refused, the same directory or nothing" -- \
  bash "$CHAIN_465" node
git config core.hooksPath "$P_465/ia-engineering/Adapters/git-hooks"
expect 0 "core.hooksPath names this framework's hooks, absolute, as step 1 writes it: the steps run" -- \
  bash "$CHAIN_465" node
git config core.hooksPath ia-engineering/Adapters/git-hooks
expect 0 "core.hooksPath names them relative, as install.sh wrote before WU-IAENG-414: the steps run" -- \
  bash "$CHAIN_465" node
# An empty value, and a value set only in the global configuration, name no
# hooks of this framework: refused like any other (PR #556, Security
# Engineer N1). The global file is the fixture's own, never the user's.
git config core.hooksPath ""
reset_465
expect 1 "core.hooksPath set to an empty value: refused before step 1, exit 1" -- bash "$CHAIN_465" node
expect_line "setup-project.sh: refused before step 1, nothing was run: core.hooksPath is set to "
git config --unset core.hooksPath
printf '[core]\n\thooksPath = .husky/_\n' > "$WORK/global-465.gitconfig"
expect 1 "core.hooksPath set only in the global configuration: refused before step 1, exit 1" -- \
  env GIT_CONFIG_GLOBAL="$WORK/global-465.gitconfig" bash "$CHAIN_465" node
expect_output "setup-project.sh: refused before step 1, nothing was run: core.hooksPath is set to .husky/_"
log_is_465 "... neither ran a step"

unset STEPS_465_LOG STEPS_465_CTL
cd "$HERE" || exit 1

section "data-policy refuses an absolute user-profile path, placeholders pass (WU-IAENG-474)"

# A workstation path carrying the account name reached versioned reports and
# review comments twice, and the scanner, which knew only secret shapes, let
# it through. Every name below is invented, and every fixture is built at run
# time so this file holds no such path itself: the profile directory's name
# is assembled from two halves, as the secret fixtures are.
new_repo dp-474
DPS_474="$SCRIPTS/data-policy-scan.sh"
U474="$(printf '%s%s' 'Use' 'rs')"
H474="$(printf '%s%s' 'ho' 'me')"
N474="$(printf '%s%s' 'zq' 'mirelle')"
# The Windows separator, and the tilde a home-relative path starts with: held
# in variables so no fixture is a quoted literal a linter reads as a mistake.
BS474="\\"
T474='~'
# refused_474 <n> <label> — one check: the previous output has <n> REFUSED
# lines.
refused_474() {
  TOTAL=$((TOTAL + 1))
  if [ "$(grep -c '^data-policy: REFUSED' <<< "$LAST_OUTPUT")" -eq "$1" ]; then
    [ -n "$VERBOSE" ] && printf '   ok   %s\n' "$2"
    return 0
  fi
  printf '   FAIL %s\n' "$2"
  printf '%s\n' "$LAST_OUTPUT" | sed 's/^/        | /'
  FAILED=$((FAILED + 1))
  return 1
}

# One file per shape, one line each. The last two hold a placeholder first,
# so a scan that stopped at the first path of a line would miss the name.
R474=(
  "C:${BS474}${U474}${BS474}${N474}${BS474}repo"
  "D:/${U474}/${N474}/repo"
  "path = \"C:${BS474}${BS474}${U474}${BS474}${BS474}${N474}${BS474}${BS474}repo\""
  "cd /c/${U474}/${N474}/repo"
  "ls /mnt/d/${U474}/${N474}"
  "open /${U474}/${N474}/Library"
  "run (/${H474}/${N474}/app)"
  "c:${BS474}users${BS474}${N474}"
  "C:/${U474}/Public/x then C:/${U474}/${N474}/y"
  "${BS474}${BS474}host${BS474}c\$${BS474}${U474}${BS474}${N474}${BS474}x"
  "${BS474}${BS474}wsl\$${BS474}Ubuntu${BS474}${H474}${BS474}${N474}${BS474}x"
  "${BS474}${BS474}wsl.localhost${BS474}Ubuntu${BS474}${H474}${BS474}${N474}"
  "C:${BS474}Documents and Settings${BS474}${N474}${BS474}x"
  "ls /var/${H474}/${N474}/x"
)
i474=0
for l474 in "${R474[@]}"; do
  i474=$((i474 + 1))
  printf '%s\n' "$l474" > "shape-$i474.md"
done
git add shape-*.md
expect 1 "--staged refuses each of ${#R474[@]} user-profile path shapes" -- bash "$DPS_474" --staged
refused_474 "${#R474[@]}" "--staged: each shape is refused once"
expect_line "data-policy: REFUSED  shape-1.md:1"
expect_output "added line holds an absolute user-profile path <user-profile-path>"
expect_output_absent "$N474"
git commit -q -m "a user-profile path in each shape"
expect 1 "--history refuses each of ${#R474[@]} user-profile path shapes" -- bash "$DPS_474" --history HEAD~1..HEAD
refused_474 "${#R474[@]}" "--history: each shape is refused once"
expect_output_absent "$N474"
# --tree reads paths only, as before: the line is refused where it is added.
expect 0 "--tree stays a path-only scan" -- bash "$DPS_474" --tree HEAD
git rm -q shape-*.md
git commit -q -m "shapes removed"

# The documented placeholders, the empty name, and paths that only look like
# one (a URL's /home/ or /users/) pass.
P474=(
  "C:${BS474}${U474}${BS474}<you>${BS474}repo"
  "/c/${U474}/\$USER/repo"
  "C:${BS474}${U474}${BS474}%USERNAME%${BS474}repo"
  "C:${BS474}${U474}${BS474}USERNAME${BS474}repo"
  "C:${BS474}${U474}${BS474}\${USER}${BS474}repo"
  "/${H474}/runner/work/repo"
  "/${U474}/user/repo"
  "/${H474}/me/app"
  "C:${BS474}${U474}${BS474}...${BS474}repo"
  "C:${BS474}${U474}${BS474}"$'\342\200\246'"${BS474}repo"
  "/${H474}/<user>/repo"
  "/${H474}/[.]claude"
  "C:${BS474}${U474}${BS474}Public${BS474}Documents"
  "C:${BS474}${U474}${BS474}Default"
  "C:${BS474}${U474}${BS474}"
  "${T474}/projects/repo"
  "https://api.github.com/users/octocat"
  "https://example.com/a/users/b"
  "https://example.com/${H474}/page"
  "C:${BS474}${U474}${BS474}runneradmin${BS474}work"
  "/${H474}/ubuntu/app"
  "/${H474}/vscode/.vscode-server"
  "/${H474}/node/app"
  "C:${BS474}${U474}${BS474}All ${U474}${BS474}x"
  "C:${BS474}Documents and Settings${BS474}All ${U474}"
  "${BS474}${BS474}wsl\$${BS474}Ubuntu${BS474}${H474}${BS474}<you>"
)
printf '%s\n' "${P474[@]}" > placeholders.md
git add placeholders.md
expect 0 "--staged: ${#P474[@]} placeholder lines pass" -- bash "$DPS_474" --staged
expect_output "scanned 1 path(s), ${#P474[@]} added line(s)"
git commit -q -m "placeholders"
expect 0 "--history: the placeholder lines pass" -- bash "$DPS_474" --history HEAD~1..HEAD

# The pre-commit hook runs this scan on every commit, so a pasted CI log full
# of /home/runner paths must not cost a process per path: the review measured
# 246 s for 5000 such lines when the allow-list lowercased each name with tr
# (CR-474-01). Shims of the text tools count every one the scanner starts:
# the count for 60 placeholder lines must equal the count for one.
FORK474_BIN="$PWD/.fork-bin"
FORK474_LOG="$PWD/.fork-log"
mkdir -p "$FORK474_BIN"
for t474 in tr sed awk grep cut head tail wc sort; do
  r474="$(command -v "$t474")" || continue
  printf '#!/bin/sh\necho %s >> "%s"\nexec "%s" %s\n' \
    "$t474" "$FORK474_LOG" "$r474" "\"\$@\"" > "$FORK474_BIN/$t474"
  chmod +x "$FORK474_BIN/$t474"
done
# forks_474 <lines-file> — prints how many tool processes a --staged scan of
# that one file started.
forks_474() {
  cp "$1" forks.md
  git add forks.md
  : > "$FORK474_LOG"
  PATH="$FORK474_BIN:$PATH" bash "$DPS_474" --staged > /dev/null 2>&1
  git reset -q
  grep -c . "$FORK474_LOG"
}
printf '%s\n' "/${H474}/runner/work/a" > .one-474
: > .many-474
i474=0
while [ "$i474" -lt 20 ]; do
  i474=$((i474 + 1))
  printf '%s\n' "/${H474}/runner/work/$i474" "C:${BS474}${U474}${BS474}<you>${BS474}$i474" \
    "/c/${U474}/runneradmin/$i474" >> .many-474
done
F1_474="$(forks_474 .one-474)"
F60_474="$(forks_474 .many-474)"
TOTAL=$((TOTAL + 1))
if [ "$F1_474" -gt 0 ] && [ "$F1_474" -eq "$F60_474" ]; then
  [ -n "$VERBOSE" ] && printf '   ok   placeholder paths start no process per path (%s for 1 line and for 60)\n' "$F1_474"
else
  printf '   FAIL placeholder paths start a process per path: %s tool processes for 1 line, %s for 60\n' "$F1_474" "$F60_474"
  FAILED=$((FAILED + 1))
fi
rm -f forks.md .one-474 .many-474 .fork-log
rm -rf .fork-bin

# A content: rule of the allow file lifts the refusal, as it does a secret's.
mkdir -p .ia-engineering
printf 'content:fixture-474-allowed\n' > .ia-engineering/data-policy.allow
printf '%s fixture-474-allowed\n' "D:/${U474}/${N474}/repo" > allowed.md
git add .ia-engineering/data-policy.allow allowed.md
expect 0 "--staged: a line a content: rule matches passes" -- bash "$DPS_474" --staged
git reset -q
rm -rf .ia-engineering allowed.md

# What a merge itself authors is scanned too (merge_authored_lines).
BASE474="$(git rev-parse HEAD)"
git checkout -q -b side-474
echo side > side.txt; git add side.txt; git commit -q -m side
git checkout -q main
echo main > main.txt; git add main.txt; git commit -q -m main
git merge -q --no-commit --no-ff side-474 >/dev/null 2>&1
printf '%s\n' "/${H474}/${N474}/app" > merged.md
git add merged.md
git commit -q -m "merge authoring a user-profile path"
expect 1 "--history refuses a user-profile path a merge authored" -- bash "$DPS_474" --history "$BASE474..HEAD"
refused_474 1 "--history: the merge's line is refused once"
expect_line "data-policy: REFUSED  merged.md:1"
expect_output_absent "$N474"
cd "$HERE" || exit 1

# ---------------- every CI job sets timeout-minutes (WU-IAENG-481, #604) ----
#
# A job with no timeout-minutes runs to GitHub's 360-minute default: the PR
# Checks job hung for 46 minutes on 22 Dec 2026. validate-framework.sh section
# 25 refuses a job without one. These cases run its REAL job_timeout_check
# and job_timeout_section, and the three lines that call the section,
# extracted as the section 24 functions are above: green on the framework's
# own workflow files, red on a copy of pr-validation.yml with one job's
# timeout removed, and on fixtures for each shape the section header names.
# The section cases are the ones the Code Reviewer asked for (CR-481-01 to
# 05): a failure the section reports, a required file that is missing, a
# file read after a good one (the per-file reset), a quoted or flow-style
# job key, a top-level key after jobs:, and a *.yaml workflow.

section "validate-framework.sh — every CI job sets timeout-minutes (WU-IAENG-481, #604)"

JT481_HARNESS="$WORK/job-timeout-harness.sh"
{
  echo 'set -uo pipefail'
  sed -n '/^job_timeout_check() {/,/^}/p' "$SCRIPTS/validate-framework.sh"
  sed -n '/^job_timeout_section() {/,/^}/p' "$SCRIPTS/validate-framework.sh"
  # The file lists are globs relative to the repository root, so they are
  # expanded inside a function, after the cd, not where the harness is
  # written: from any other directory a glob matches nothing and stays literal.
  cat <<'HARNESS'
job_timeout_real() {
  cd "$1" || exit 2
HARNESS
  sed -n '/^JOB_TIMEOUT_FILES=(/p' "$SCRIPTS/validate-framework.sh"
  sed -n '/^JOB_TIMEOUT_OPTIONAL=(/p' "$SCRIPTS/validate-framework.sh"
  sed -n '/^job_timeout_section "/p' "$SCRIPTS/validate-framework.sh"
  cat <<'HARNESS'
}
pass() { printf 'pass: %s\n' "$1"; }
fail() { printf 'fail: %s\n' "$1"; }
cannot() { printf 'not evaluated: %s\n' "$1"; }
case "${1-}" in
  real) job_timeout_real "$2" ;;
  section) cd "$2" || exit 2; shift 2; job_timeout_section "$@" ;;
  *) job_timeout_check "$@" ;;
esac
HARNESS
} > "$JT481_HARNESS"
JT481="$WORK/jt481"
mkdir -p "$JT481"
JT481_ROOT="$(cd "$SCRIPTS/../.." && pwd)"

# The section as validate-framework.sh runs it: its own file lists, from the
# repository root.
expect 0 "job_timeout_section: every job of the framework's workflow files sets timeout-minutes" -- bash "$JT481_HARNESS" real "$JT481_ROOT"
expect_output "pass: every CI job sets timeout-minutes"
expect_output_absent "fail: "
expect_output_absent "not evaluated: "

awk '/^    timeout-minutes: / && !d { d = 1; next } { print }' "$JT481_ROOT/Adapters/github-actions/pr-validation.yml" > "$JT481/pr-validation.yml"
expect 1 "job_timeout_check: pr-validation.yml with one job's timeout removed is refused" -- bash "$JT481_HARNESS" "$JT481/pr-validation.yml"
expect_output "pr-validation.yml:163: job checks sets no timeout-minutes"

printf 'on: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - run: true\n' > "$JT481/none.yml"
expect 1 "job_timeout_check: a job with no timeout-minutes is refused" -- bash "$JT481_HARNESS" "$JT481/none.yml"
expect_output "none.yml:3: job a sets no timeout-minutes"

printf 'on: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - run: true\n        timeout-minutes: 5\n' > "$JT481/step-only.yml"
expect 1 "job_timeout_check: a step's own timeout does not count for its job" -- bash "$JT481_HARNESS" "$JT481/step-only.yml"
expect_output "job a sets no timeout-minutes"

cat > "$JT481/expr.yml" <<'EOF'
on: push
jobs:
  a:
    runs-on: ubuntu-latest
    timeout-minutes: ${{ inputs.t }}
EOF
expect 1 "job_timeout_check: an expression value is refused" -- bash "$JT481_HARNESS" "$JT481/expr.yml"
expect_output "not a whole number of minutes"

printf 'on: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n    timeout-minutes: 0\n' > "$JT481/zero.yml"
expect 1 "job_timeout_check: a value of 0 is refused" -- bash "$JT481_HARNESS" "$JT481/zero.yml"

printf 'on: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n  b:\n    runs-on: ubuntu-latest\n    timeout-minutes: 10\n' > "$JT481/second.yml"
expect 1 "job_timeout_check: the next job's timeout does not count for the job before it" -- bash "$JT481_HARNESS" "$JT481/second.yml"
expect_output "second.yml:3: job a sets no timeout-minutes"

printf 'on: push\r\njobs:\r\n  a:\r\n    runs-on: ubuntu-latest\r\n    timeout-minutes: 10 # measured\r\n  b:\r\n    uses: ./.github/workflows/r.yml\r\n' > "$JT481/crlf-reusable.yml"
expect 0 "job_timeout_check: a CRLF file with a commented timeout and a reusable-workflow job passes" -- bash "$JT481_HARNESS" "$JT481/crlf-reusable.yml"
expect_line "$(printf 'total\t1\t2\t1')"

printf 'name: none\non: push\n' > "$JT481/nojobs.yml"
expect 2 "job_timeout_check: a file with no jobs: key is not evaluated" -- bash "$JT481_HARNESS" "$JT481/nojobs.yml"
expect_output "no column-0 jobs: key was found"

printf 'on: push\njobs:\n  "a":\n    runs-on: ubuntu-latest\n' > "$JT481/quoted.yml"
expect 2 "job_timeout_check: a file with no job it can read is not evaluated" -- bash "$JT481_HARNESS" "$JT481/quoted.yml"
expect_output "no job was found under jobs:"

expect 2 "job_timeout_check: no file given is not evaluated" -- bash "$JT481_HARNESS"

# Each file is judged on its own: a readable file before it does not lend its
# jobs: key or its jobs to the next one (CR-481-02).
printf 'on: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n    timeout-minutes: 10\n' > "$JT481/ok.yml"
printf 'on: push\njobs:\n    a:\n      runs-on: ubuntu-latest\n' > "$JT481/four.yml"
expect 2 "job_timeout_check: a file with no readable job after a good one is not evaluated" -- bash "$JT481_HARNESS" "$JT481/ok.yml" "$JT481/four.yml"
expect_output "four.yml: no job was found under jobs:"
expect 2 "job_timeout_check: a file with no jobs: key after a good one is not evaluated" -- bash "$JT481_HARNESS" "$JT481/ok.yml" "$JT481/nojobs.yml"
expect_output "nojobs.yml: no column-0 jobs: key was found"

# A job key the section cannot read, next to readable jobs, is not skipped:
# its timeout would count for the job before it (CR-481-03).
printf 'on: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n  "b":\n    runs-on: ubuntu-latest\n    timeout-minutes: 10\n' > "$JT481/quoted-next.yml"
expect 2 "job_timeout_check: a quoted job key after a readable job is not evaluated" -- bash "$JT481_HARNESS" "$JT481/quoted-next.yml"
expect_output "quoted-next.yml:5: a job key this section cannot read"
expect_output "quoted-next.yml:3: job a sets no timeout-minutes"
printf 'on: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n    timeout-minutes: 10\n  b: {runs-on: ubuntu-latest}\n' > "$JT481/flow-job.yml"
expect 2 "job_timeout_check: a flow-style job is not evaluated" -- bash "$JT481_HARNESS" "$JT481/flow-job.yml"
expect_output "flow-job.yml:6: a job key this section cannot read"

# A column-0 key after jobs: ends it: its children are not jobs (CR-481-04).
printf 'on: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n    timeout-minutes: 10\ndefaults:\n  run:\n    shell: bash\n' > "$JT481/after-jobs.yml"
expect 0 "job_timeout_check: a top-level key after jobs: is not read as a job" -- bash "$JT481_HARNESS" "$JT481/after-jobs.yml"
expect_line "$(printf 'total\t1\t1\t0')"

# The section body: its records become fail and not evaluated, never a silent
# green (CR-481-01).
mkdir -p "$JT481/sec"
cp "$JT481/ok.yml" "$JT481/none.yml" "$JT481/sec/"
expect 0 "job_timeout_section: a job with no timeout is reported as a failure" -- bash "$JT481_HARNESS" section "$JT481/sec" ok.yml none.yml
expect_output "fail: none.yml:3: job a sets no timeout-minutes"
expect_output_absent "pass: "
expect 0 "job_timeout_section: a required file that does not exist is not evaluated" -- bash "$JT481_HARNESS" section "$JT481/sec" ok.yml missing.yml
expect_output "not evaluated: workflow files to read do not exist: missing.yml; "
expect_output_absent "pass: "
expect 0 "job_timeout_section: an optional *.yaml glob that matched nothing is skipped" -- bash "$JT481_HARNESS" section "$JT481/sec" ok.yml -- '*.yaml'
expect_output "pass: every CI job sets timeout-minutes: 1 jobs in 1 workflow files"
expect_output_absent "not evaluated: "

# A *.yaml workflow is read too: GitHub runs it (CR-481-05). A tree laid out
# as the repository, run with the section's own file lists.
JT481_TREE="$JT481/tree"
mkdir -p "$JT481_TREE/.github/workflows" "$JT481_TREE/Adapters/github-actions" "$JT481_TREE/Adapters/ai-runtimes/claude-code"
cp "$JT481/ok.yml" "$JT481_TREE/.github/workflows/ok.yml"
cp "$JT481/none.yml" "$JT481_TREE/.github/workflows/extra.yaml"
cp "$JT481/ok.yml" "$JT481_TREE/Adapters/github-actions/ok.yml"
cp "$JT481/ok.yml" "$JT481_TREE/Adapters/ai-runtimes/claude-code/review-bot.yml"
expect 0 "job_timeout_section: a *.yaml workflow is read" -- bash "$JT481_HARNESS" real "$JT481_TREE"
expect_output "fail: .github/workflows/extra.yaml:3: job a sets no timeout-minutes"
expect_output_absent "not evaluated: "

# --------------------------------------------------------------- verdict ----

cd "$HERE" || exit 1

# A block_begin whose block_end was lost would otherwise go unchecked when no
# later block_begin follows it (WU-IAENG-363).
if [ -n "$BLOCK_N" ]; then
  printf '   FAIL (block) "%s" is still open at the verdict: its block_end is missing\n' "$BLOCK_LABEL"
  TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
fi

printf '\n'
# Skipped and not-applicable checks are reported apart: a skip is a platform
# limitation a fix could hide behind, a not-applicable a premise on NA_ALLOWED.
NOT_RUN=""
[ "$SKIPPED" -gt 0 ] && NOT_RUN=", $SKIPPED skipped ($SKIP_REASONS)"
[ "$NOT_APPLICABLE" -gt 0 ] && NOT_RUN="$NOT_RUN, $NOT_APPLICABLE not applicable ($NA_REASONS)"
if [ "$FAILED" -eq 0 ]; then
  printf 'Result: %s checks passed%s.\n' "$TOTAL" "$NOT_RUN"
  exit 0
fi
printf 'Result: %s of %s checks FAILED%s.\n' "$FAILED" "$TOTAL" "$NOT_RUN"
exit 1

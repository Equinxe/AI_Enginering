#!/usr/bin/env bash
# IA Engineering — setup-project.sh
#
# Installs the framework into a project in one command, once the framework is
# a submodule of it: the four installation scripts of README.md, Getting
# Started, run in their order, for one stack.
#
#   1. Adapters/scripts/setup-project-bootstrap.sh <stack>
#   2. Adapters/ai-runtimes/generate-agents.sh
#   3. Adapters/ai-runtimes/claude-code/install-hooks.sh
#   4. Adapters/ai-runtimes/claude-code/install-skills.sh
#
# WHY (issue #554, WU-IAENG-465)
#
# README asked a new project for eight commands typed one after the other,
# four of them these scripts. Each was right, but an adopter had to copy them
# in order, and a command typed in the wrong directory did the wrong thing
# (it happened during the first installation of v0.0.16). This script is the
# one line after the submodule and its pin. Claude Code's /ia-init
# (.claude/skills/ia-init/SKILL.md) runs it; so can a person, from a terminal.
#
# WHY THE NAME
#
# The setup- scripts are the ones a person runs deliberately, once per
# project: setup-project-bootstrap.sh, setup-branch-protection.sh. The
# install- scripts each install one family of Adapters, in every clone, and
# each has a --check mode; this one installs no family of its own and has no
# --check. Its first step is setup-project-bootstrap.sh, the bootstrap part of
# setting up a project, which is what this name says.
#
# WHAT IT DOES, AND WHAT IT LEAVES TO THE FOUR SCRIPTS
#
#   - It announces the four steps before it runs the first one, then each
#     step as it starts.
#   - Each step's own output reaches the terminal as the step prints it, on
#     the step's own stdout and stderr: nothing is captured, filtered or
#     reworded. A refusal of a step (a .claude that is a link, a project's own
#     agent at an Employee's name, a skill the project edited) is read as the
#     step wrote it.
#   - It stops at the first step that exits other than 0, names that step and
#     its exit status, lists the steps not run, and says how to resume.
#   - It never passes --force, and takes no option that would: an existing
#     file a step finds is left as that step leaves it without --force.
#   - It writes nothing itself and keeps no state between runs. Running it
#     again runs the four steps again, and each of them leaves what is
#     already current as it is. So a run that stopped is resumed by running
#     the same command once the cause is fixed.
#
# THE ONE CHECK IT MAKES BEFORE STEP 1: core.hooksPath (README.md, Getting
# Started, the first of the two checks). Step 1 runs install.sh, which points
# core.hooksPath at the framework's hooks without looking at the value already
# there (issue #280), and a project's own hooks then stop running with no
# message. So a value already set is refused, nothing run, unless it names
# this framework's own Adapters/git-hooks (the same directory, by -ef), which
# is what a previous run of step 1 wrote. Run from a linked worktree, where
# the value names the main checkout's framework, that is refused too: run it
# from the main checkout. The second README check, the remote's default
# branch, needs the network and a remote this script does not assume; /ia-init
# makes it, and README gives it to a person.
#
# Usage, from the root of the project that imports the framework:
#   ./ia-engineering/Adapters/scripts/setup-project.sh <stack>
#     where <stack> is one of the stacks setup-project-bootstrap.sh takes,
#     read from its VALID_STACKS line, never restated here:
#     node | web | python | go | jvm | dotnet | php | generic today.
#   ./ia-engineering/Adapters/scripts/setup-project.sh --help
#
# Exit codes (Standards/CODE_QUALITY_STANDARD.md, The Check Convention, Shell
# Scripts rule 1: the POSIX convention, 0 / 1 / 2):
#   0  the four steps ran, in order, and each exited 0.
#   1  refused or failed: core.hooksPath names hooks other than this
#      framework's (nothing run), or a step exited other than 0. That step and
#      its status are named; the steps after it were not run.
#   2  usage, or could not start, nothing run: no stack, an unknown stack
#      (anything but one word of the list, whole: "node web" given as one
#      argument included), more than one, an unknown option; not run from
#      the root of a git work tree; run in the framework checkout itself;
#      one of the four scripts, or the stack list, not found; core.hooksPath
#      unreadable.
#
# set -u and pipefail, not -e (Shell Scripts rule 2): each step's status is
# read and reported, which -e would pre-empt.

set -uo pipefail

ME="setup-project.sh"

usage_line() {
  echo "Usage: $ME <stack>   (stack: ${STACKS:-the stacks setup-project-bootstrap.sh takes})"
}

# flat <text> — a C0 control, DEL, a C1 control written in UTF-8 and the
# two Unicode separators become a space, so a value read from git config or
# a path can neither split a line nor carry a terminal escape into what this
# prints. It reads bytes, whatever the caller's locale: [[:cntrl:]] takes C0
# and DEL there. A C1 control (U+009B, ESC [ in one character, is one) is
# taken by its two UTF-8 bytes, C2 80 to C2 9F, and U+2028 and U+2029, the
# line and paragraph separators some viewers break a line on, by their
# three, E2 80 A8 and E2 80 A9: bash's class sees both only in a UTF-8
# locale (#557).
#
# Its limit: a byte 80 to 9F that follows no C2 passes. A single-byte
# charset such as ISO-8859-1 reads it as a C1 control, but it is also the
# second byte of a UTF-8 letter (s with acute, U+015B, is C5 9B), and only
# decoding UTF-8 tells the two apart. Every value is the user's own (#625,
# item 3).
flat() {
  local LC_ALL=C
  FLAT="${1//[[:cntrl:]]/ }"
  FLAT="${FLAT//$'\302'[$'\200'-$'\237']/ }"
  FLAT="${FLAT//$'\342\200'[$'\250\251']/ }"
}

cannot() {
  echo "$ME: $1 Nothing was run." >&2
  shift
  local line
  for line in "$@"; do echo "  $line" >&2; done
  exit 2
}

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
FW="$(CDPATH='' cd -- "$SCRIPT_DIR/../.." && pwd)"
BOOTSTRAP_ABS="$FW/Adapters/scripts/setup-project-bootstrap.sh"

STACKS=""
if [ -f "$BOOTSTRAP_ABS" ]; then
  STACKS="$(sed -n 's/^VALID_STACKS="\([^"]*\)".*/\1/p' "$BOOTSTRAP_ABS" | head -1)"
fi

STACK=""
for arg in "$@"; do
  case "$arg" in
    --help|-h)
      sed -n '2,$p' "$0" | awk '/^#/{print; next} {exit}' | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    -*)
      flat "$arg"
      cannot "unknown option '$FLAT'." "$(usage_line)" \
        "It takes no option: it never forces a step, and each step says what it left as it was."
      ;;
    *)
      if [ -n "$STACK" ]; then
        flat "$STACK $arg"
        cannot "more than one stack given ($FLAT)." "$(usage_line)"
      fi
      STACK="$arg"
      ;;
  esac
done

if [ -z "$STACKS" ]; then
  flat "$BOOTSTRAP_ABS"
  cannot "could not read the stacks setup-project-bootstrap.sh takes from its VALID_STACKS line ($FLAT)." \
    "The framework checkout is incomplete or that line moved. Check the submodule: git submodule status"
fi
if [ -z "$STACK" ]; then
  cannot "no stack given." "$(usage_line)" \
    "web is a static front end built to files; node ships a running process (README.md, Getting Started)."
fi
# A stack is one word of that list, compared whole. A search for " $STACK "
# in " $STACKS " would take one argument holding two adjacent words ("node
# web") and run step 1 with it, which then records that stack in
# .ia-engineering/stack where no rerun without --force replaces it.
read -r -a STACK_WORDS <<< "$STACKS"
KNOWN=""
for word in "${STACK_WORDS[@]}"; do
  [ "$STACK" = "$word" ] && KNOWN=yes
done
if [ -z "$KNOWN" ]; then
  flat "$STACK"
  cannot "unknown stack '$FLAT'." "$(usage_line)" \
    "A stack is one word of that list, as it is written there."
fi

# --- where it runs -------------------------------------------------------------
# The root of a git work tree, and not the framework's: a command run from the
# wrong directory is how issue #554 began.
if [ "$(git rev-parse --is-inside-work-tree 2>/dev/null)" != "true" ]; then
  flat "$PWD"
  cannot "$FLAT is not inside a git work tree." \
    "Run it from the root of the project that imports the framework, after git init and git submodule add (README.md, Getting Started)."
fi
PREFIX="$(git rev-parse --show-prefix 2>/dev/null)" || cannot "git could not say where this directory is in its work tree."
if [ -n "$PREFIX" ]; then
  flat "$(git rev-parse --show-toplevel 2>/dev/null)"
  cannot "run it from the root of the project, not from a directory inside it." "The root is: $FLAT"
fi
PROJECT="$PWD"
if [ "$PROJECT" -ef "$FW" ]; then
  cannot "this is the IA Engineering checkout itself, not a project that imports it." \
    "Run it from the root of the project, where the framework is a submodule (ia-engineering/)."
fi

# The steps as a person types them from the project root, when the framework
# is inside the project (./ia-engineering/...); its absolute path otherwise.
# Each runs by that same path, so what is announced is what runs.
case "$FW/" in
  "$PROJECT"/*) BASE="./${FW#"$PROJECT"/}" ;;
  *) BASE="$FW" ;;
esac
STEP_PATH=(
  "$BASE/Adapters/scripts/setup-project-bootstrap.sh"
  "$BASE/Adapters/ai-runtimes/generate-agents.sh"
  "$BASE/Adapters/ai-runtimes/claude-code/install-hooks.sh"
  "$BASE/Adapters/ai-runtimes/claude-code/install-skills.sh"
)
STEP_ARGS=("$STACK" "" "" "")
N=${#STEP_PATH[@]}

missing=""
for p in "${STEP_PATH[@]}"; do
  [ -f "$p" ] || missing="$missing $p"
done
if [ -n "$missing" ]; then
  flat "$missing"
  cannot "a step's script is not there:$FLAT." \
    "The framework checkout is incomplete. Check the submodule: git submodule status"
fi

# step_line <i> — the command of step <i> (0-based), as it is run.
step_line() {
  local s="${STEP_PATH[$1]}"
  [ -n "${STEP_ARGS[$1]}" ] && s="$s ${STEP_ARGS[$1]}"
  flat "$s"
  printf '%s' "$FLAT"
}

# --- before step 1: core.hooksPath ------------------------------------------------
HP="$(git config --get core.hooksPath)"
case $? in
  0)
    case "$HP" in
      /*|[A-Za-z]:[/\\]*) HP_DIR="$HP" ;;
      *) HP_DIR="$PROJECT/$HP" ;;
    esac
    if ! { [ -d "$HP_DIR" ] && [ "$HP_DIR" -ef "$FW/Adapters/git-hooks" ]; }; then
      flat "$HP"
      {
        echo "$ME: refused before step 1, nothing was run: core.hooksPath is set to '$FLAT'"
        echo "  That is not this framework's Adapters/git-hooks. A project that runs git hooks of its own"
        echo "  from there (husky sets .husky/_, for example) would stop running them with no message:"
        echo "  step 1 runs install.sh, which points core.hooksPath at the framework's hooks."
        echo "  Go on only once the Director has decided how both sets of hooks will run"
        echo "  (README.md, Getting Started, the first of the two checks)."
        echo "  git config --show-origin --get core.hooksPath names the file that sets it."
        echo "  If it names this framework's hooks in the main checkout of this repository, run $ME there."
      } >&2
      exit 1
    fi
    ;;
  1) ;;
  *) cannot "git config could not read core.hooksPath." "Fix the git configuration it names, then run this again." ;;
esac

# --- the steps -------------------------------------------------------------------
flat "$PROJECT"
echo "$ME: installs IA Engineering into $FLAT, stack $STACK, in $N steps, in this order:"
for ((i = 0; i < N; i++)); do
  echo "  $((i + 1)). $(step_line "$i")"
done
echo "It stops at the first step that fails. Nothing is forced: each step leaves a file it finds already there as it is, and says so."

for ((i = 0; i < N; i++)); do
  echo ""
  echo "== Step $((i + 1)) of $N: $(step_line "$i")"
  if [ -n "${STEP_ARGS[$i]}" ]; then
    bash "${STEP_PATH[$i]}" "${STEP_ARGS[$i]}"
  else
    bash "${STEP_PATH[$i]}"
  fi
  rc=$?
  if [ "$rc" -ne 0 ]; then
    {
      echo ""
      echo "$ME: step $((i + 1)) of $N failed: $(step_line "$i") exited with status $rc."
      echo "  Its own output, above, says why."
      if [ $((i + 1)) -lt "$N" ]; then
        echo "  Not run:"
        for ((j = i + 1; j < N; j++)); do
          echo "    $((j + 1)). $(step_line "$j")"
        done
      fi
      echo "  To resume, fix what step $((i + 1)) reports, then run the same command again:"
      echo "    $(flat "$BASE/Adapters/scripts/$ME $STACK"; printf '%s' "$FLAT")"
      echo "  Every step can run again: one already done leaves what it wrote as it is."
      echo "  Or run step $((i + 1)) and the steps after it yourself, in order, as listed above."
    } >&2
    exit 1
  fi
  echo "== Step $((i + 1)) of $N done."
done

echo ""
echo "$ME: $N of $N steps done. Nothing was committed."
echo "  Start a new Claude Code session in this project: it reads the hooks (.claude/settings.json)"
echo "  and the skills (.claude/skills/) at session start. Then /create-project runs"
echo "  Workflows/PROJECT_BOOTSTRAP.md: the adoption commit, which carries the minimal"
echo "  CLAUDE.md step 1 wrote, then the contract Work Unit that completes it."
exit 0

#!/usr/bin/env bash
# IA Engineering — install.sh
#
# Installs every host-agnostic Adapter into a project, in one command.
#
# Adapters/README.md's Installation section previously listed six `cp` and
# `chmod` invocations to run by hand, with a parenthetical warning that "every
# clone must repeat this — hooks are not transmitted by git itself". A
# multi-step manual procedure that must be repeated per clone is a procedure
# that gets skipped, and a skipped hook installation is silent: commits land
# with no Employee attribution and nothing complains until a server-side check
# catches it later, or nobody does.
#
# WHY core.hooksPath INSTEAD OF COPYING INTO .git/hooks:
#
# Copying produces a second, forkable version of each hook. The copy is frozen
# at the framework version current when it was made, so a project that
# installed hooks at v0.0.9 keeps validating against a v0.0.9 roster forever
# while its submodule moves on — and nothing reports the mismatch.
# core.hooksPath points git directly at the framework's own hooks, so the hook
# in force is always the hook in the imported framework version. There is one
# copy of each hook, in one place, under version control.
#
# WHY THE VALUE IS ABSOLUTE IN AN ADOPTING PROJECT (WU-IAENG-414, issue #368):
#
# git reads a relative core.hooksPath from the root of the worktree that runs
# the hook. A linked worktree (`git worktree add`, and Claude Code's
# `isolation: worktree` for an Employee) shares the repository's config but
# not its initialised submodules: ia-engineering/ is empty there. So the
# relative value ia-engineering/Adapters/git-hooks named a directory that did
# not exist, and git ran no hook at all, with no message. A commit signed
# `Employee: Claude`, or one that staged real data, went through.
#
# So in an adopting project core.hooksPath names the MAIN working tree's
# framework, as an absolute path (how the main working tree is found, for a
# standalone clone, a project that is itself a submodule, and a bare
# repository with worktrees, is under "Git hooks" below). Every worktree of
# the clone runs those hooks, initialised submodule or not, and the hook in
# force is still the framework's own file, never a copy. The cost: a value tied to where the
# checkout is. If the checkout is moved, git runs no hook until install.sh is
# re-run. Moving a checkout already breaks its linked worktrees, and both the
# session-start drift check and --check below report that value. In the
# framework repository the value stays relative (./Adapters/git-hooks): those
# hooks are tracked files, present in every worktree.
#
# This does not make hooks travel with a clone. Nothing can: git deliberately
# never transmits hooks or local config, because a repository that could
# install executables on clone would be a remote-code-execution vector. Every
# clone still runs this script once. The difference is that it is one command
# that cannot be half-done, instead of six that can.
#
# WHAT THIS SCRIPT DOES NOT DO:
#
#   - Branch protection. Adapters/scripts/setup-branch-protection.sh mutates
#     shared repository settings through the GitHub API and needs an
#     authenticated `gh`. Mutating settings every collaborator sees does not
#     belong in a routine per-clone install; run it deliberately, once per
#     repository.
#   - Stack-specific CI and containers. ci-build-test.yml, ghcr-publish.yml,
#     and the Dockerfile depend on a stack this script has no way to know.
#     Adapters/scripts/setup-project-bootstrap.sh owns those and calls this
#     script for the host-agnostic part.
#   - AI-runtime hooks and agents. Adapters/ai-runtimes/<runtime>/ depends on
#     which runtime the project uses, which this script has no way to know,
#     and the Claude Code hooks are installed into a COMMITTED
#     .claude/settings.json — a file that decides what the model may do and
#     that a project reviews like code, not something a per-clone installer
#     should write unasked. Run
#     ./ia-engineering/Adapters/ai-runtimes/claude-code/install-hooks.sh and
#     ./ia-engineering/Adapters/ai-runtimes/generate-agents.sh once, per
#     project. Listing only the two exclusions above let a reader conclude the
#     hooks were covered here.
#
# Usage:
#   ./ia-engineering/Adapters/scripts/install.sh [options]
#
#   --dry-run     print every action without performing it
#   --no-hooks    skip hook configuration (CI/templates only)
#   --force       overwrite existing files that differ from the Adapter
#   --check       report what each install decision finds, write nothing
#   --quiet       with --check: print nothing at all when nothing needs acting on
#   --help
#
# Run from the root of the project being set up.
#
# --check (WU-IAENG-353): THE SAME DECISIONS, REPORTED INSTEAD OF APPLIED.
#
# A building block for the drift checks that run on their own in a session
# (session start, end of turn), not a flag anyone is expected to type. Hence
# a stable record format, stable exit codes, and --quiet, which is silent
# when there is nothing to do. A person can still run it; the output is the
# same records.
#
# Each decision below (install_file, the .gitattributes rules, the .gitignore
# rules, the local data directory) records the state it found, as one line
# per item, and in --check mode that is all it does. There is no second list
# of managed files and no second comparison: a file --check calls `differs`
# is the file a real run would leave untouched and warn about. The record:
#
#   <family> TAB <status> TAB <path> TAB <framework source or detail>
#
#   file           current | absent | differs | customized | kept
#                  (current: identical to the Adapter, line endings aside;
#                  kept: the project's own pull request template, never
#                  overwritten, issue #472)
#   gitattributes  present | missing          (detail: the rule)
#   gitignore      present | missing          (detail: the rule)
#   directory      present | absent
#   git-hooks      current | absent | differs   (path core.hooksPath; detail:
#                                                the value a run would set)
#                  current | not-executable     (path: each framework hook)
#                  shadowed                     (path: the .git/hooks holding
#                                                project hooks a run would
#                                                stop git from running)
#                  unchecked                    (the commit probes, below)
#   todo           placeholder | sections     (a next step for the project, as
#                                              a real run's `>` line: never
#                                              drift, never in the exit code;
#                                              sections: the framework's parts
#                                              a kept template lacks)
#   any family     fault                      (detail: what went wrong)
#
# ACTIONABLE means absent, differs, missing, not-executable, shadowed or
# fault. Without --quiet every
# record is printed; with it, only the actionable ones. Either way a closing
# `#` line gives the counts per family, the number to act on, and the remedy
# for each kind — unless --quiet found nothing to act on, when the output is
# empty. Exit codes, stable for a calling hook:
#
#   0  every item evaluated, nothing to act on
#   3  every item evaluated, drift found (absent, differs, missing,
#      not-executable or shadowed)
#   1  a fault: something could not be evaluated (a template missing from
#      the framework, not a git repository, ...) — never read as current
#   2  usage error (--check cannot be combined with --dry-run or --force,
#      which describe writes; --quiet needs --check)
#
# The git hooks section (WU-IAENG-355) makes the write path's decisions and
# reads only: `git config` is read, never set, and nothing is chmod-ed. A
# shadowed .git/hooks is a `fault` on a real run, which then goes on to set
# core.hooksPath; --check calls it `shadowed`, because it was evaluated and
# needs action (drift, exit 3), and exit 1 means something could not be
# evaluated. In an adopting project the relative value install.sh wrote
# before WU-IAENG-414 (ia-engineering/Adapters/git-hooks) is `differs`, with
# its own remedy and no shadowed record: it already shadowed .git/hooks.
#
# What --check does NOT evaluate, and says so with an `unchecked` record
# rather than leaving it out (Adapters/README.md, the Check Convention, rule
# 1): the commit probes, which run the hooks and write a blob into the object
# store — skipped exactly as --dry-run skips them — and, under --no-hooks, the
# hooks section. --quiet does not repeat the line: it is the same on every
# run, and a hook that prints the same lines every session teaches its reader
# to skip it.
#
# Read-only is a tested claim (Adapters/scripts/tests/run.sh, WU-IAENG-353:
# the working tree, every file under .git, the index, refs, local config and
# the object count are identical before and after). Every write below is
# gated by the mode, run() refuses outright in it, and git is told not to
# take optional locks (GIT_OPTIONAL_LOCKS=0, git's own equivalent of
# `git --no-optional-locks`), so nothing refreshes the index.
#
# IAENG_INSTALL_REPORT=<file>: a real run (or --dry-run) appends the same
# records to that file. setup-project-bootstrap.sh reads it to name the
# files that differ and to tell a hook fault from a differing file in its
# closing message (issue #262).

set -uo pipefail

DRY_RUN=0
NO_HOOKS=0
FORCE=0
CHECK=0
QUIET=0

for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    --check) CHECK=1 ;;
    --quiet) QUIET=1 ;;
    --no-hooks) NO_HOOKS=1 ;;
    --force) FORCE=1 ;;
    --help|-h)
      sed -n '2,$p' "$0" | awk '/^#/{print; next} /^$/{print; next} {exit}'
      exit 0
      ;;
    *)
      echo "Unknown argument: $arg (try --help)" >&2
      exit 2
      ;;
  esac
done

if [ "$CHECK" -eq 1 ] && { [ "$DRY_RUN" -eq 1 ] || [ "$FORCE" -eq 1 ]; }; then
  echo "install.sh: --check reports and writes nothing; it cannot be combined with --dry-run or --force." >&2
  exit 2
fi
if [ "$QUIET" -eq 1 ] && [ "$CHECK" -eq 0 ]; then
  echo "install.sh: --quiet only applies to --check." >&2
  exit 2
fi

# Before the first git command: under --check no git command may take an
# optional lock, the one that refreshes the index as a side effect included.
# The variable is git's own spelling of `git --no-optional-locks`, and it
# reaches every git command below, however it is invoked.
[ "$CHECK" -eq 1 ] && export GIT_OPTIONAL_LOCKS=0

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
FRAMEWORK="$(cd "$SCRIPT_DIR/../.." && pwd)"

if ! PROJECT="$(git rev-parse --show-toplevel 2>/dev/null)"; then
  echo "install.sh: not inside a git repository." >&2
  echo "  Run this from the root of the project you are setting up. The Git" >&2
  echo "  Standard (Standards/GIT_STANDARD.md) makes git mandatory, and every" >&2
  echo "  Adapter installed here enforces a git-level rule." >&2
  exit 1
fi

cd "$PROJECT" || exit 1

# Re-derive the project root from the shell after cd. On Windows, `git
# rev-parse --show-toplevel` reports a native path ("C:/Developpement/x") while
# `pwd` reports the shell's own form ("/c/Developpement/x"). The two never
# compare equal as strings, so the framework-inside-project test below would
# reject a perfectly correct layout. Both paths now come from the same source.
PROJECT="$(pwd)"

# HOOKS_REL is the framework's path relative to the project root. Records and
# messages name every framework file by it, so they read the same on any
# machine. The value written to core.hooksPath is relative only in the
# framework repository itself. In an adopting project it is absolute: it
# names the main checkout's framework, because a relative value runs no hook
# in a linked git worktree. See "Git hooks" below (WU-IAENG-414, issue #368).
#
# THE RELATION IS ESTABLISHED BY WALKING, NOT BY COMPARING SPELLINGS.
#
# A string prefix test asks whether one path is written like another, which is
# a different question from whether one directory contains another. It was
# wrong here twice, in two different ways:
#
#   `git rev-parse --show-toplevel` reports "C:/Developpement/x" on Windows
#   while `pwd` reports "/c/Developpement/x". Fixed earlier by deriving both
#   from `pwd` — see the comment above.
#
#   The two can still differ in CASE. PROJECT begins as git's recorded
#   spelling and FRAMEWORK is resolved from this script's own path, so a
#   Windows checkout reachable as both "C--Foo" and "c--Foo" produced
#   "/tmp/.../C--Foo/proj/ia-engineering" and "/tmp/.../c--Foo/proj". Neither
#   is wrong; they are the same directory. install.sh refused a correct
#   installation and told the adopter to move their framework.
#
# So the containment test walks up from the framework and asks `-ef` at each
# step: are these the same file, by device and inode. That is immune to case,
# to /c/ against C:/, to a trailing slash, and to a symlinked checkout — none
# of which a prefix test survives. The relative path is accumulated on the way
# up, so it is built from the real components rather than from a substring.
HOOKS_REL=""
_probe="$FRAMEWORK"
_rel=""
while :; do
  if [ "$_probe" -ef "$PROJECT" ]; then
    HOOKS_REL="${_rel:-.}"
    break
  fi
  _parent="$(dirname "$_probe")"
  # dirname of the root is the root: stop rather than loop forever.
  [ "$_parent" = "$_probe" ] && break
  _rel="$(basename "$_probe")${_rel:+/$_rel}"
  _probe="$_parent"
done
unset _probe _rel _parent

if [ -z "$HOOKS_REL" ]; then
  echo "install.sh: the framework at $FRAMEWORK is not inside, and is not," >&2
  echo "  the project at $PROJECT. Workflows/ONBOARDING.md Step 1 imports the" >&2
  echo "  framework as a submodule, copied reference, or linked directory" >&2
  echo "  inside the project, so its path can be recorded relative to the" >&2
  echo "  project root. Move it inside the project and re-run." >&2
  echo "  (Checked by walking parents and comparing device and inode, so a" >&2
  echo "  difference in spelling or letter case is not what caused this.)" >&2
  exit 1
fi

# Whether this run installs into the framework repository itself, read from
# the walk above: HOOKS_REL is "." exactly when the framework and the project
# are the same directory by device and inode. Both places that act on it (the
# framework-only .gitattributes rules, the adopter's next steps) read this one
# answer. They used to compare "$FRAMEWORK" and "$PROJECT" as strings, the
# question the walk was written to stop asking: run as
# /c/developpement/ai_enginering/Adapters/scripts/install.sh, the framework
# repository differed from its own `pwd` only in case and was installed as an
# adopter — the adopter's eol rules, none of /Adapters/** and /Registry/**,
# and next steps that do not apply to it (WU-IAENG-362).
if [ "$HOOKS_REL" = . ]; then
  FRAMEWORK_IS_PROJECT=1
else
  FRAMEWORK_IS_PROJECT=0
fi

CHANGED=0
SKIPPED=0
PROBLEMS=0
ACTIONS=0

say()  { printf '  %s\n' "$1"; }
did()  { CHANGED=$((CHANGED + 1)); printf '  + %s\n' "$1"; }
same() { SKIPPED=$((SKIPPED + 1)); printf '  = %s\n' "$1"; }

# A real installation fault. Counted, and it makes this script exit non-zero,
# which setup-project-bootstrap.sh now propagates (WU-IAENG-159).
warn() { PROBLEMS=$((PROBLEMS + 1)); printf '  ! %s\n' "$1" >&2; }

# Something the ADOPTING PROJECT must do next — reported, never fatal.
#
# This distinction exists because the first version of the exit-status fix did
# not have it. The only warning a clean, correct install emits is the
# OWNER/REPO placeholder in ISSUE_TEMPLATE/config.yml, which the Adapter ships
# deliberately and instructs the adopter to replace afterwards. Counting it as
# a problem made every correct first bootstrap exit 1 — a false failure on the
# happy path, introduced by the fix for a false success. Caught in testing
# before it shipped, but it is the same inversion the review warned about for
# the MERGE_HEAD probe: tightening an exit status turns every benign warning
# into a blocker unless benign is defined first.
todo() { ACTIONS=$((ACTIONS + 1)); printf '  > %s\n' "$1"; }

# --check sends the human-readable output (every echo, say, same, did and todo
# below) to /dev/null and keeps the real stdout on fd 3 for the records, so
# the report is the records alone and no output line needs its own guard.
# Faults still reach stderr through warn.
REPORT=""
if [ "$CHECK" -eq 1 ]; then
  exec 3>&1 >/dev/null
fi

# record <family> <status> <path> <detail> — the state one decision found.
# Kept in REPORT, which --check prints at the end (all of it, or under
# --quiet the actionable part), and appended to $IAENG_INSTALL_REPORT on a
# run that names one.
#
# Built without a subshell: --check runs inside session hooks with a time
# budget, and on Git for Windows every fork costs tens of milliseconds.
#
# A TAB or LF in a field would split one record into several, and a field
# can carry a value read from git config, which decodes \t and \n escapes
# (SEC-IAENG-355-02), the git directory, or a command line (fault from run).
# flat() flattens fields 2 to 4; field 1, the family, is always a literal.
# >>> record sanitiser — byte-identical in install.sh, install-hooks.sh,
# install-skills.sh and check-framework-drift.sh: none of them sources
# another, and Adapters/scripts/tests/run.sh compares the four (WU-IAENG-366).
# flat <text> — every control character (TAB, LF, CR, ESC, ...) becomes a
# space: a record is one line and carries no terminal escape.
# The C1 controls (U+0080-U+009F, CSI among them) are UTF-8 pairs \xc2\x80 to
# \xc2\x9f: a pair becomes one space. A lone byte in that range is part of
# another character and is left alone (SEC-IAENG-358-01). For these the
# result is the same under the C locale and a UTF-8 one; a UTF-8 locale also
# flattens a few other code points, U+2028 and U+2029 among them.
C1_LEAD=$'\xc2'
flat() {
  FLAT="${1//[[:cntrl:]]/ }"
  FLAT="${FLAT//"$C1_LEAD"[$'\x80'-$'\x9f']/ }"
}
# <<< record sanitiser
record() {
  local f2 f3 f4 line
  flat "$2"; f2="$FLAT"; flat "$3"; f3="$FLAT"; flat "$4"; f4="$FLAT"
  line="$1"$'\t'"$f2"$'\t'"$f3"$'\t'"$f4"
  REPORT="$REPORT$line
"
  if [ "$CHECK" -eq 0 ] && [ -n "${IAENG_INSTALL_REPORT:-}" ]; then
    printf '%s\n' "$line" >> "$IAENG_INSTALL_REPORT"
  fi
}

# fault <family> <path> <message> — a warn that is also a record, so a caller
# can tell a hook fault from a file that differs without parsing prose.
fault() { record "$1" fault "$2" "$3"; warn "$3"; }

run() {
  # Belt and braces: every write is already gated by the mode, but a write
  # added later through run() must not reach the disk under --check either.
  if [ "$CHECK" -eq 1 ]; then
    fault internal "$*" "--check refused to run a write: $*"
    return 1
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    printf '  [dry-run] %s\n' "$*"
    return 0
  fi
  "$@"
}

# Copies a shipped Adapter into place, but never silently overwrites a file the
# project has diverged from — a project may have deliberately extended a
# workflow, and destroying that without a word is worse than not installing.
#
# Third argument: pass "customized" for an Adapter the project is *expected* to
# edit after installing. ISSUE_TEMPLATE/config.yml is the case that exists
# today — it ships OWNER/REPO placeholders and instructs the adopter to replace
# them, so a divergent installed copy is the correct end state, not drift.
# Reporting it as a problem on every run would train the reader to ignore the
# script's warnings, which is how a real warning gets missed.
#
# Pass "kept" for a file a project may already have of its own before it
# adopts: .github/PULL_REQUEST_TEMPLATE.md (issue #472, Director decision, 18
# November 2026: keep and report). Installed where it is absent; one that
# differs is recorded `kept` and left as it is, --force included, never a
# problem: a first adoption over the project's own template exited 1 and was
# told to "carry the upstream change in", when that file was never the
# framework's. What the project still has to do is a separate `todo` record
# (below the call). INSTALL_STATE is the state found, for that caller.
install_file() {
  local src="$1" dest="$2" kind="${3:-strict}" state shown

  # The source as the project reaches it, e.g. ia-engineering/Adapters/...,
  # so a record can be acted on from the project root on any machine.
  shown="${src#"$FRAMEWORK"/}"
  [ "$shown" != "$src" ] && shown="$HOOKS_REL/$shown"

  if [ ! -f "$src" ]; then
    fault file "$dest" "$src is missing from the framework — nothing to install at $dest"
    return
  fi

  # The decision, made once. --check stops after recording it.
  #
  # Line endings are not a difference. A copy checked out as CRLF (core.autocrlf
  # on Windows, before the /.github/** LF rule existed) is the same file to git,
  # which normalizes it on commit; calling it `differs` would send its reader to
  # review a diff that is all carriage returns, on every run. The exact compare
  # comes first, so the normalized one costs a fork only when the bytes differ.
  #
  # Only a CR that ends a line is dropped, never a bare one inside a line: YAML
  # reads a lone CR as a line break, so a CR mid-line can hide a whole line of
  # a control workflow from a reviewer, and `tr -d '\r'` would have called
  # that copy current (SEC-IAENG-353-01). The CR is passed as a real byte
  # ($'...'), because BSD sed does not read `\r` as one.
  if [ ! -f "$dest" ]; then
    state=absent
  elif diff -q "$src" "$dest" > /dev/null 2>&1 \
       || cmp -s <(sed $'s/\r$//' "$src") <(sed $'s/\r$//' "$dest"); then
    state=current
  elif [ "$kind" = "customized" ]; then
    state=customized
  elif [ "$kind" = "kept" ]; then
    state=kept
  else
    state=differs
  fi
  INSTALL_STATE="$state"
  record file "$state" "$dest" "$shown"
  [ "$CHECK" -eq 1 ] && return

  case "$state" in
    current)
      same "$dest (already current)"
      return
      ;;
    customized)
      if [ "$FORCE" -eq 0 ]; then
        same "$dest (customized for this project, left alone)"
        return
      fi
      ;;
    kept)
      same "$dest (this project's own: kept, never overwritten, --force included)"
      return
      ;;
    differs)
      if [ "$FORCE" -eq 0 ]; then
        warn "$dest exists and differs from the Adapter — left untouched. Review 'diff $src $dest', then re-run with --force to overwrite."
        return
      fi
      ;;
  esac

  run mkdir -p "$(dirname "$dest")"
  if run cp "$src" "$dest"; then
    did "$dest"
  else
    fault file "$dest" "failed to write $dest"
  fi
}

echo "IA Engineering — installing Adapters"
echo "  framework: $FRAMEWORK"
echo "  project:   $PROJECT"
[ "$DRY_RUN" -eq 1 ] && echo "  mode:      dry run (nothing will be written)"
echo

# --- Git hooks -------------------------------------------------------------

echo "Git hooks"
if [ "$NO_HOOKS" -eq 1 ]; then
  # Said rather than left out: an absent line would read as "nothing to
  # report" (the Check Convention, rule 1).
  [ "$CHECK" -eq 1 ] && record git-hooks unchecked core.hooksPath "skipped (--no-hooks)"
  say "skipped (--no-hooks)"
else
  # HOOKS_DIR names the hooks as the project reaches them, for records and
  # messages. HOOKS_PATH is the value core.hooksPath gets. HOOKS_ABS is the
  # directory that value names, where the hooks are checked and probed.
  HOOKS_DIR="$HOOKS_REL/Adapters/git-hooks"
  MAIN_ROOT=""
  MAIN_BARE=0
  if [ "$FRAMEWORK_IS_PROJECT" -eq 1 ]; then
    HOOKS_PATH="$HOOKS_DIR"
    HOOKS_ABS="$PROJECT/$HOOKS_DIR"
  else
    # The main working tree, in git's own spelling (C:/... under Git for
    # Windows, which the git that runs the hooks reads), wherever this runs:
    #   - from the main working tree, whose git dir IS the common dir: its
    #     own top level. That holds for a standalone clone, for a project that
    #     is itself a submodule (git dir absorbed into the superproject's
    #     .git/modules/), and for a separate git dir;
    #   - from a linked worktree of a bare repository (core.bare, whatever the
    #     repository's name, <project>/.git included): there is no main
    #     working tree, so the worktree this runs from, said below;
    #   - from any other linked worktree: the common dir's core.worktree when
    #     it is set (an absorbed submodule's main working tree), else the
    #     parent of a common dir named .git.
    # Not the first entry of `git worktree list`: for an absorbed submodule it
    # is the git dir, and for a bare repository the repository itself, and
    # install.sh then failed where it used to install (PR #387 review).
    # Every answer is checked to be absolute: a git older than 2.31 does not
    # know --path-format.
    _gd="" _cd="" _top=""
    { IFS= read -r _gd; IFS= read -r _cd; IFS= read -r _top; } \
      < <(git rev-parse --path-format=absolute --git-dir --git-common-dir --show-toplevel 2>/dev/null)
    for _p in "$_gd" "$_cd" "$_top"; do
      case "$_p" in /*|[A-Za-z]:[/\\]*) ;; *) _gd="" ;; esac
    done
    unset _p
    if [ -z "$_gd" ]; then
      :
    elif [ "$_gd" = "$_cd" ]; then
      MAIN_ROOT="$_top"
    else
      # core.bare first: a bare repository can itself be named .git, cloned
      # into <project>/.git with its worktrees inside <project>/, and its
      # parent is then no working tree at all (PR #387 review, round 3).
      # Both keys are read as git resolves them for the main working tree
      # (--git-dir on the common dir), never from the one file
      # <common>/config: once extensions.worktreeConfig is on (`git
      # sparse-checkout init` turns it on), git keeps them in
      # <common>/config.worktree (PR #387 review, round 4).
      _cw="$(git --git-dir="$_cd" config --get core.worktree 2>/dev/null || true)"
      if [ "$(git --git-dir="$_cd" config --bool --get core.bare 2>/dev/null || true)" = true ]; then
        MAIN_ROOT="$_top"
        MAIN_BARE=1
      elif [ -n "$_cw" ]; then
        MAIN_ROOT="$(git -C "$_cd" -C "$_cw" rev-parse --show-toplevel 2>/dev/null || true)"
      elif [ "${_cd##*/}" = .git ]; then
        MAIN_ROOT="${_cd%/.git}"
      fi
      unset _cw
    fi
    unset _gd _cd _top
    HOOKS_PATH="$MAIN_ROOT/$HOOKS_DIR"
    HOOKS_ABS="$HOOKS_PATH"
  fi

  if [ "$FRAMEWORK_IS_PROJECT" -eq 0 ] && [ -z "$MAIN_ROOT" ]; then
    fault git-hooks core.hooksPath "git did not name this clone's main working tree, so the absolute core.hooksPath every worktree needs cannot be built (git 2.31 or later is needed). Run install.sh from the main working tree"
  elif [ ! -d "$HOOKS_ABS" ]; then
    if [ "$FRAMEWORK_IS_PROJECT" -eq 0 ] && ! [ "$PROJECT" -ef "$MAIN_ROOT" ]; then
      fault git-hooks "$HOOKS_DIR" "$HOOKS_ABS does not exist: core.hooksPath names the MAIN checkout's framework, and it is not initialised there. Run: git -C $MAIN_ROOT submodule update --init"
    else
      fault git-hooks "$HOOKS_DIR" "$HOOKS_DIR does not exist — cannot point core.hooksPath at it"
    fi
  else
    CURRENT="$(git config --local core.hooksPath || true)"

    # The value install.sh wrote before WU-IAENG-414: the framework's hooks,
    # relative. It already shadows .git/hooks, so switching it shadows
    # nothing new; it is drift because a linked worktree runs no hook.
    LEGACY_HOOKS=0
    if [ "$FRAMEWORK_IS_PROJECT" -eq 0 ] && [ -n "$CURRENT" ] \
       && { [ "$CURRENT" = "$HOOKS_DIR" ] || [ "$CURRENT" = "./$HOOKS_DIR" ]; }; then
      LEGACY_HOOKS=1
    fi

    # Setting core.hooksPath makes git ignore .git/hooks entirely. If the
    # project has its own hooks there, they would stop running with no error
    # and no output — exactly the silent-degradation failure this framework
    # keeps repairing. Detect it and say so rather than breaking them quietly.
    #
    # The directory is git's DEFAULT hooks directory, NOT
    # "git rev-parse --git-path hooks": once core.hooksPath is set, --git-path
    # resolves to that configured value, so a second run would inspect the
    # framework's own hooks directory and report its two hooks as pre-existing
    # project hooks about to be shadowed. It is the COMMON git directory's
    # hooks/: git runs the hooks of every worktree from there, so a run from a
    # linked worktree inspects the right directory, not .git/worktrees/<name>/
    # (WU-IAENG-414). Checked only when the setting is not already correct,
    # since the question is only meaningful before switching.
    if [ "$CURRENT" != "$HOOKS_PATH" ] && [ "$LEGACY_HOOKS" -eq 0 ]; then
      GIT_HOOKS_SHOWN="$(git rev-parse --git-common-dir)/hooks"
      case "$GIT_HOOKS_SHOWN" in
        /*|[A-Za-z]:[/\\]*) REAL_HOOKS="$GIT_HOOKS_SHOWN" ;;
        *) REAL_HOOKS="$PROJECT/$GIT_HOOKS_SHOWN" ;;
      esac
      EXISTING="$(find "$REAL_HOOKS" -maxdepth 1 -type f ! -name '*.sample' 2>/dev/null \
                    | wc -l | tr -d ' ')"
      if [ "$EXISTING" -gt 0 ]; then
        if [ "$CHECK" -eq 1 ]; then
          # Project-relative when git can say so, like every other record path.
          record git-hooks shadowed "$GIT_HOOKS_SHOWN" "$EXISTING hook(s) there would stop running once core.hooksPath points at $HOOKS_DIR; move them into $HOOKS_DIR (or into a directory of your own that also contains the framework's hooks) first"
        else
          fault git-hooks "$REAL_HOOKS" "$EXISTING hook(s) already in $REAL_HOOKS. Setting core.hooksPath makes git ignore that directory entirely, so those hooks would stop running silently. Move them into $HOOKS_DIR (or into a directory of your own that also contains the framework's hooks) before continuing."
        fi
      fi
    fi
    if [ "$CURRENT" = "$HOOKS_PATH" ]; then
      record git-hooks current core.hooksPath "$HOOKS_PATH"
      same "core.hooksPath = $HOOKS_PATH"
    else
      if [ -z "$CURRENT" ]; then
        record git-hooks absent core.hooksPath "$HOOKS_PATH"
      elif [ "$LEGACY_HOOKS" -eq 1 ]; then
        record git-hooks differs core.hooksPath "$HOOKS_PATH (set to: $CURRENT, a relative path: a linked git worktree, where the framework submodule is empty, runs no hook)"
      else
        record git-hooks differs core.hooksPath "$HOOKS_PATH (set to: $CURRENT)"
      fi
      if [ "$CHECK" -eq 1 ]; then
        :
      elif run git config --local core.hooksPath "$HOOKS_PATH"; then
        did "core.hooksPath = $HOOKS_PATH${CURRENT:+ (was: $CURRENT)}"
      else
        fault git-hooks core.hooksPath "could not set core.hooksPath"
      fi
    fi

    # A bare repository has no main working tree, so the value names the
    # framework of the worktree this ran from, and that worktree must outlive
    # the others' need for it.
    if [ "$MAIN_BARE" -eq 1 ]; then
      say "a bare repository has no main working tree: core.hooksPath names this worktree's framework. Before removing this worktree, re-run install.sh from another one"
    fi

    # A hook that is not executable is a hook git skips without complaint.
    for h in "$HOOKS_ABS"/*; do
      [ -f "$h" ] || continue
      if [ -x "$h" ]; then
        record git-hooks current "$HOOKS_DIR/${h##*/}" executable
      else
        record git-hooks not-executable "$HOOKS_DIR/${h##*/}" "git skips a hook that is not executable"
        [ "$CHECK" -eq 1 ] || { run chmod +x "$h" && did "chmod +x $(basename "$h")"; }
      fi
    done
  fi
fi
echo

# --- CI workflows ----------------------------------------------------------

echo "CI workflows"
install_file "$FRAMEWORK/Adapters/github-actions/pr-validation.yml" \
             ".github/workflows/pr-validation.yml"
install_file "$FRAMEWORK/Adapters/github-actions/framework-validation.yml" \
             ".github/workflows/framework-validation.yml"
install_file "$FRAMEWORK/Adapters/github-actions/data-policy.yml" \
             ".github/workflows/data-policy.yml"
install_file "$FRAMEWORK/Adapters/github-actions/control-path-guard.yml" \
             ".github/workflows/control-path-guard.yml"
echo

# --- GitHub templates ------------------------------------------------------

echo "GitHub templates"
INSTALL_STATE=""
install_file "$FRAMEWORK/Adapters/github/PULL_REQUEST_TEMPLATE.md" \
             ".github/PULL_REQUEST_TEMPLATE.md" kept
# The project's own template, kept: one action for the project, said for as
# long as the template lacks a part of the framework's (issue #472), never a
# fault and never drift. Each part is a fixed text of the framework's
# template, looked for line by line in the shell, without a process:
# --check runs inside the session-start drift check's time budget.
# Adapters/scripts/tests/run.sh holds that each one is in the framework's
# template, so a renamed section fails a test instead of being asked for.
if [ "$INSTALL_STATE" = kept ]; then
  PR_PARTS=("Work Unit:" "Merge danger" "How to test" "Falsifiability")
  PR_SEEN=()
  while IFS= read -r pr_line || [ -n "$pr_line" ]; do
    for pr_i in "${!PR_PARTS[@]}"; do
      [[ "$pr_line" == *"${PR_PARTS[pr_i]}"* ]] && PR_SEEN[pr_i]=1
    done
  done < .github/PULL_REQUEST_TEMPLATE.md
  PR_MISSING=""
  for pr_i in "${!PR_PARTS[@]}"; do
    [ -n "${PR_SEEN[pr_i]:-}" ] || PR_MISSING="${PR_MISSING:+$PR_MISSING, }${PR_PARTS[pr_i]}"
  done
  if [ -n "$PR_MISSING" ]; then
    PR_SRC="$HOOKS_REL/Adapters/github/PULL_REQUEST_TEMPLATE.md"
    # The diff command runs as printed: the path single-quoted when it holds
    # a character a shell reads specially, such as the space of a framework
    # imported as "ia eng" (Code Reviewer, PR #502; issue #417).
    PR_SRC_W="$PR_SRC"
    PR_Q="'"; PR_E="'\\''"
    case "$PR_SRC_W" in
      *[!A-Za-z0-9_./:=,+@%-]*) PR_SRC_W="$PR_Q${PR_SRC_W//"$PR_Q"/"$PR_E"}$PR_Q" ;;
    esac
    record todo sections ".github/PULL_REQUEST_TEMPLATE.md" "the project's own template, kept: copy into it by hand the framework's parts it lacks ($PR_MISSING) from $PR_SRC; diff $PR_SRC_W .github/PULL_REQUEST_TEMPLATE.md"
    todo "Keep this project's own .github/PULL_REQUEST_TEMPLATE.md, and copy into it by hand the parts of the framework's template it lacks: $PR_MISSING. They are in $PR_SRC, and diff $PR_SRC_W .github/PULL_REQUEST_TEMPLATE.md shows them. Every Pull Request description gives its Work Unit, and the required PR Compliance check reads that ID."
  fi
fi

if [ -d "$FRAMEWORK/Adapters/github/ISSUE_TEMPLATE" ]; then
  for t in "$FRAMEWORK/Adapters/github/ISSUE_TEMPLATE"/*; do
    [ -f "$t" ] || continue
    base="$(basename "$t")"
    if [ "$base" = "config.yml" ]; then
      install_file "$t" ".github/ISSUE_TEMPLATE/$base" customized
      if [ -f ".github/ISSUE_TEMPLATE/$base" ] \
         && grep -q 'OWNER/REPO' ".github/ISSUE_TEMPLATE/$base"; then
        record todo placeholder ".github/ISSUE_TEMPLATE/$base" "replace the OWNER/REPO placeholders with this project's own owner and name"
        todo "Replace the OWNER/REPO placeholders in .github/ISSUE_TEMPLATE/config.yml with this project's own owner and name. The Adapter ships them deliberately; until they are replaced, the Questions and Security Vulnerability contact links point at a repository that does not exist."
      fi
    else
      install_file "$t" ".github/ISSUE_TEMPLATE/$base"
    fi
  done
else
  fault file ".github/ISSUE_TEMPLATE/" "Adapters/github/ISSUE_TEMPLATE/ is missing from the framework"
fi
echo

# --- Line endings ----------------------------------------------------------
# The Adapters are shell scripts and CI configs. A CRLF checkout breaks a
# shebang on a Linux runner, and it breaks the Registry parsing contract that
# the commit-msg hook depends on (see Registry/README.md). Appended rather than
# written, so a project's own .gitattributes rules survive.

echo "Line endings"
# /Adapters/** and /Registry/** are the FRAMEWORK repository's own top-level
# paths — install.sh copies individual files out of Adapters/ into a project,
# it does not create an Adapters/ or Registry/ directory in the project being
# set up, so an adopting project has nothing at either path for a
# .gitattributes rule to match. Only /.github/** is meaningful there. The two
# framework-only rules are appended only when FRAMEWORK_IS_PROJECT below, i.e.
# only when this script installs into the framework repository itself, which
# is where /Adapters/** and /Registry/** actually exist.
#
# Beyond /.github/**, an adopting project gets an LF rule for each file the
# bootstrap (setup-project-bootstrap.sh, install-hooks.sh) writes, and
# .gitmodules, and that a hook or a CI job parses: under core.autocrlf=true git would
# otherwise check them out as CRLF (DEF-13, issue #181). They are EXACT paths,
# not `* text=auto` or a wildcard over the project: this script has no claim
# on the rest of the project's files and their line endings are its own.
# /.claude/skills/** is the one directory: install-skills.sh writes it whole,
# and its launchers are bash scripts (issue #242). install-hooks.sh and
# install-skills.sh append their own line too when it is missing, for a
# project that runs them without this script; each finds the other's.
ATTR_RULES="/.github/** text eol=lf
/.claude/settings.json text eol=lf
/.claude/skills/** text eol=lf
/.ia-engineering/stack text eol=lf
/.ia-engineering/risk-map.yml text eol=lf
/Registry/work-units.yml text eol=lf
/Dockerfile text eol=lf
/.gitmodules text eol=lf"
FRAMEWORK_ONLY_ATTR_RULES="/Adapters/** text eol=lf
/Registry/** text eol=lf
/.github/** text eol=lf"

# Appends whichever lines of $1 (newline-separated) are missing from
# .gitattributes, reporting $2 as the "nothing to do" message. Shared by both
# branches below so the append/dry-run/report logic exists once.
append_gitattributes_rules() {
  local rules="$1" same_msg="$2" missing="" content=""
  # Read once and matched in the shell, as `grep -F` matched it before: the
  # rule anywhere in the file. One read instead of one grep per rule keeps
  # --check inside a hook's time budget on Git for Windows.
  [ -f .gitattributes ] && content="$(< .gitattributes)"
  while IFS= read -r rule; do
    if [ ! -f .gitattributes ] || [[ "$content" != *"$rule"* ]]; then
      missing="$missing$rule
"
      record gitattributes missing .gitattributes "$rule"
    else
      record gitattributes present .gitattributes "$rule"
    fi
  done <<< "$rules"

  if [ "$CHECK" -eq 1 ]; then
    return
  elif [ -z "$missing" ]; then
    same "$same_msg"
  elif [ "$DRY_RUN" -eq 1 ]; then
    printf '  [dry-run] append to .gitattributes:\n'
    printf '%s' "$missing" | sed 's/^/    /'
  else
    {
      echo ""
      echo "# IA Engineering Adapters — installed by Adapters/scripts/install.sh."
      echo "# The Adapters are shell scripts and CI configs: a CRLF checkout breaks a"
      echo "# shebang on a Linux runner, and breaks the Registry parsing contract the"
      echo "# commit-msg hook depends on (Registry/README.md)."
      printf '%s' "$missing"
    } >> .gitattributes
    did ".gitattributes (appended $(printf '%s' "$missing" | grep -c .) LF rule(s))"
  fi
}

if [ "$FRAMEWORK_IS_PROJECT" -eq 1 ]; then
  append_gitattributes_rules "$FRAMEWORK_ONLY_ATTR_RULES" \
    ".gitattributes (framework repository governs its own paths)"
else
  append_gitattributes_rules "$ATTR_RULES" ".gitattributes (LF rules already present)"
fi
echo

# --- Data protection ---------------------------------------------------------
# Standards/DATA_PROTECTION_STANDARD.md: the local data directory, the
# environment file, and the operational state file are ignored from the first
# commit, before any of them exists. .gitignore is the advisory layer — the
# pre-commit hook and data-policy.yml refuse the same paths if it is ever
# bypassed — but it is the layer that stops `git add -A` from staging them in
# the first place. Appended, so a project's own rules survive. The framework
# repository carries these rules in its own .gitignore and is reported as-is.

echo "Data protection"
LOCAL_DATA_DIR="${IAENG_LOCAL_DATA_DIR:-local_test_data}"
IGNORE_RULES="$LOCAL_DATA_DIR/
.env
.ia-engineering/SESSION_STATE.md"

# ignore_has <rule> — true when .gitignore has the rule as a whole line, as
# `grep -qxF` decided before; the file is read once (IGNORE_CONTENT), not once
# per rule, for the same time budget as the .gitattributes rules above.
#
# read_ignore — (re)loads IGNORE_CONTENT with the CR that ends a line removed,
# and only that one (Standards/CODE_QUALITY_STANDARD.md, The Check Convention,
# shell rule 3). Git for Windows' default core.autocrlf=true checks .gitignore
# out CRLF. Read raw, a CRLF line never matched its rule (only the file's last
# line could, its CR dropped by Git for Windows' bash in $(< file)), so every
# real run appended the rules again and --check disagreed with that run
# (WU-IAENG-425, #396). The file is read with a sentinel after it, because
# command substitution strips the trailing newlines and Git for Windows' bash
# a CR with them: a last line `.env<CR><CR>` read as .env, which git does not
# ignore (Security review of PR #423, F1). The content is then framed by a
# newline on each side, so the substitution is ${line%$'\r'} on every line,
# as git reads the file: a CR inside a line stays data, `.env<CR>x` is not
# `.env`, and `.env<CR><CR>` is not either.
read_ignore() {
  IGNORE_CONTENT=""
  [ -f .gitignore ] || return 0
  IGNORE_CONTENT="$(cat .gitignore; printf x)"
  IGNORE_CONTENT=$'\n'"${IGNORE_CONTENT%x}"$'\n'
  IGNORE_CONTENT="${IGNORE_CONTENT//$'\r\n'/$'\n'}"
}
read_ignore
ignore_has() { [ -f .gitignore ] && [[ "$IGNORE_CONTENT" == *$'\n'"$1"$'\n'* ]]; }

MISSING_IGNORES=""
while IFS= read -r rule; do
  if ! ignore_has "$rule"; then
    MISSING_IGNORES="$MISSING_IGNORES$rule
"
    record gitignore missing .gitignore "$rule"
  else
    record gitignore present .gitignore "$rule"
  fi
done <<< "$IGNORE_RULES"

if [ "$CHECK" -eq 1 ]; then
  :
elif [ -z "$MISSING_IGNORES" ]; then
  same ".gitignore (data-protection rules already present)"
elif [ "$DRY_RUN" -eq 1 ]; then
  printf '  [dry-run] append to .gitignore:\n'
  printf '%s' "$MISSING_IGNORES" | sed 's/^/    /'
else
  {
    echo ""
    echo "# IA Engineering — Standards/DATA_PROTECTION_STANDARD.md (installed by"
    echo "# Adapters/scripts/install.sh). Real data lives only in the local data"
    echo "# directory; secrets only in the environment; operational state is never"
    echo "# committed. The pre-commit hook and data-policy.yml refuse the same paths."
    printf '%s' "$MISSING_IGNORES"
  } >> .gitignore
  did ".gitignore (appended $(printf '%s' "$MISSING_IGNORES" | grep -c .) data-protection rule(s))"
fi

# The pre-commit hook refuses the local data directory but cannot create it;
# a developer who has nowhere sanctioned to put a real file will put it
# somewhere unsanctioned.
DATA_DIR_STATE=absent
[ -d "$LOCAL_DATA_DIR" ] && DATA_DIR_STATE=present
record directory "$DATA_DIR_STATE" "$LOCAL_DATA_DIR/" "the local data directory (Standards/DATA_PROTECTION_STANDARD.md)"
if [ "$CHECK" -eq 1 ]; then
  :
elif [ "$DATA_DIR_STATE" = present ]; then
  same "$LOCAL_DATA_DIR/ exists"
else
  run mkdir -p "$LOCAL_DATA_DIR" && did "$LOCAL_DATA_DIR/ created (gitignored; the only place for real data on this machine)"
fi
echo

# --- Generated and runtime artifacts ----------------------------------------
# .claude/agents/ holds Adapters/ai-runtimes/generate-agents.sh's output —
# Employees/ and Registry/employees.yml rendered into one file per Employee,
# roughly 9,000 lines of derived content. It is a build artifact, not a
# source, the same way a compiled binary is not a source: every Employee edit
# would otherwise carry a large mechanical diff beside the real one. This
# repository ignores it for that reason (.gitignore,
# Adapters/ai-runtimes/README.md, "Generated Output Is a Build Artifact").
# In an adopting project the generated agents must stay ignored: each names
# the absolute framework root of the clone that generated it (WU-IAENG-430),
# so the files belong to one clone. Committed, they would fail
# `generate-agents.sh --check` in every other clone, CI included, and publish
# the generating user's path, which often holds the user name. Each clone
# runs the generator, and `--check` runs in the clone, never in CI.
#
# No rule here ignores them. The generator writes .claude/agents/.gitignore,
# which names each agent it wrote there and no other file, so an agent the
# project adds there is seen by git. The rule `.claude/agents/` this block
# wrote before WU-IAENG-491 hid every file of the directory, the project's
# own agents too (#525). A .gitignore that holds it keeps it, since this
# script appends rules and never removes one, so an upgrade changes nothing
# git shows. A run says what the line hides and when to delete it: after the
# generator has written its own .gitignore. Deleted before, the agents
# generated earlier show as untracked, and the pre-commit hook refuses them.
#
# .claude/worktrees/ is where this runtime creates isolated git worktrees for
# subagents (the Agent tool's `isolation: "worktree"`). It is per-session
# scratch state, not specific to this framework — any Claude Code project
# that uses isolated subagents gets the same untracked directory.
#
# .ia-engineering/usage/ is where usage-dashboard.sh writes its page by
# default. The page is regenerable from git and the local runtime
# transcripts, and it describes how ONE machine's sessions used the
# project — local, derived, and no business of the repository.
#
# Appended rather than written, so a project's own .gitignore rules survive,
# and skipped for the framework repository itself: its own .gitignore already
# carries these rules and is reported as-is, the same pattern as Data
# protection above.

echo "Generated and runtime artifacts"
ARTIFACT_IGNORE_RULES=".claude/worktrees/
.ia-engineering/usage/"

MISSING_ARTIFACT_IGNORES=""
# Re-read: the data-protection block above may have just appended to it.
read_ignore
while IFS= read -r rule; do
  if ! ignore_has "$rule"; then
    MISSING_ARTIFACT_IGNORES="$MISSING_ARTIFACT_IGNORES$rule
"
    record gitignore missing .gitignore "$rule"
  else
    record gitignore present .gitignore "$rule"
  fi
done <<< "$ARTIFACT_IGNORE_RULES"

if [ "$CHECK" -eq 1 ]; then
  :
elif [ -z "$MISSING_ARTIFACT_IGNORES" ]; then
  same ".gitignore (generated/runtime-artifact rules already present)"
elif [ "$DRY_RUN" -eq 1 ]; then
  printf '  [dry-run] append to .gitignore:\n'
  printf '%s' "$MISSING_ARTIFACT_IGNORES" | sed 's/^/    /'
else
  {
    echo ""
    echo "# IA Engineering — generated and runtime artifacts (installed by"
    echo "# Adapters/scripts/install.sh). .claude/worktrees/ is this runtime's own"
    echo "# per-session scratch state for isolated subagents. .ia-engineering/usage/"
    echo "# is usage-dashboard.sh's locally generated page. The agents generate-agents.sh"
    echo "# writes are ignored by the .gitignore it writes in .claude/agents/."
    printf '%s' "$MISSING_ARTIFACT_IGNORES"
  } >> .gitignore
  did ".gitignore (appended $(printf '%s' "$MISSING_ARTIFACT_IGNORES" | grep -c .) generated/runtime-artifact rule(s))"
fi
# The rule an earlier run wrote (#525, above): kept, and explained. Not a
# record: it is not drift, and nothing breaks while it stays.
if [ "$CHECK" -eq 0 ] && [ "$FRAMEWORK_IS_PROJECT" -eq 0 ] && ignore_has ".claude/agents/"; then
  say ".gitignore's .claude/agents/ line, written by an earlier install.sh, hides the"
  say "  project's own agents there from git too (#525). generate-agents.sh now names"
  say "  each agent it writes in .claude/agents/.gitignore. To let git see the project's"
  say "  own agents, run ./$HOOKS_REL/Adapters/ai-runtimes/generate-agents.sh, then"
  say "  delete the .claude/agents/ line from .gitignore. Until then git ignores the"
  say "  whole directory, as before."
fi
echo

# --- Verify ----------------------------------------------------------------
# Core/MAIN_AGENT_CONDUCT.md's Verification Over Waiting requires confirming
# real state rather than trusting a report. An installer that prints "done"
# without checking anything is the same defect. This proves the hook is live by
# running it, rather than asserting that copying a file made it work.

echo "Verification"

# The probes invoke the commit-msg hook directly, and that hook exits 0
# unconditionally while a merge is in progress — its MERGE_HEAD exception,
# which exists because an auto-generated merge subject can never carry an
# Employee trailer. So during a merge the negative probe passes straight
# through the exception, the hook "accepts" `Employee: executor`, and this
# script would report a correctly-installed hook as "installed but not
# enforcing".
#
# That false warning was harmless while setup-project-bootstrap.sh discarded
# this script's exit status. WU-IAENG-159 stops discarding it, which would have
# converted a false warning into a false FAILURE on a correct bootstrap run
# during a merge. The probes are skipped instead — and the skip is announced,
# because an unannounced skip is the defect this milestone has spent eleven
# fixes removing.
MERGE_IN_PROGRESS=0
if [ -f "$(git rev-parse --git-path MERGE_HEAD 2>/dev/null || echo /nonexistent)" ]; then
  MERGE_IN_PROGRESS=1
fi

if [ "$CHECK" -eq 1 ]; then
  record git-hooks unchecked "commit probes" "skipped by --check, as by --dry-run: the probes run the hooks and write a blob into the object store"
elif [ "$DRY_RUN" -eq 1 ]; then
  say "skipped (dry run)"
elif [ "$NO_HOOKS" -eq 1 ]; then
  say "hooks not installed — nothing to verify"
elif [ "$MERGE_IN_PROGRESS" -eq 1 ]; then
  say "hook probes skipped: a merge is in progress."
  say "  The commit-msg hook exits 0 unconditionally under MERGE_HEAD, by"
  say "  design, so both probes would pass regardless of whether the hook"
  say "  actually enforces anything. Re-run install.sh after the merge"
  say "  completes to verify enforcement."
else
  # The directory git runs the hooks from: core.hooksPath as set, absolute in
  # an adopting project (see Git hooks), relative to the project otherwise.
  PROBE_HOOKS="$(git config --local core.hooksPath || echo '.git/hooks')"
  case "$PROBE_HOOKS" in
    /*|[A-Za-z]:[/\\]*)
      # Said for an adopter, whose Employees commit from linked worktrees
      # where the framework submodule is empty (WU-IAENG-414).
      if [ "$FRAMEWORK_IS_PROJECT" -eq 0 ]; then
        say "core.hooksPath is absolute: every linked git worktree of this clone runs these hooks"
      fi
      ;;
    *) PROBE_HOOKS="$PROJECT/$PROBE_HOOKS" ;;
  esac
  HOOK="$PROBE_HOOKS/commit-msg"
  if [ ! -x "$HOOK" ]; then
    fault git-hooks "$HOOK" "commit-msg hook is not executable at $HOOK"
  else
    PROBE="$(mktemp)"
    printf 'chore(install): probe\n\nEmployee: DevOps Engineer\n' > "$PROBE"
    if "$HOOK" "$PROBE" > /dev/null 2>&1; then
      say "commit-msg hook accepts a valid Employee trailer"
    else
      fault git-hooks "$HOOK" "the commit-msg hook rejected a well-formed probe commit. It usually means it cannot resolve Registry/employees.yml. Run: $HOOK $PROBE"
    fi

    printf 'chore(install): probe\n\nEmployee: executor\n' > "$PROBE"
    if "$HOOK" "$PROBE" > /dev/null 2>&1; then
      fault git-hooks "$HOOK" "the commit-msg hook ACCEPTED 'Employee: executor', which is a tool label and not an Employee. The hook is installed but not enforcing — check that it resolves the roster."
    else
      say "commit-msg hook rejects a generic tool label"
    fi
    rm -f "$PROBE"
  fi

  # The pre-commit hook reads the index, so it is probed against a THROWAWAY
  # index (GIT_INDEX_FILE) seeded from HEAD plus one staged document — the
  # real index and working tree are untouched. Proves the hook resolves the
  # scanner and that the scanner refuses, rather than that a file was copied.
  #
  # Only a REFUSAL counts (issue #348): exit 1, the scanner's finding, with
  # the probe document refused in the output, on the scanner's own line. Any
  # other non-zero status is a hook that did not evaluate the document: the
  # scanner's 2 (could not evaluate), and the hook's own 1 when it cannot
  # locate the scanner, having scanned nothing. Reading those as "refuses"
  # reported a hook that enforces nothing as healthy, and an unevaluated
  # condition is a failure, not a pass (Standards/CODE_QUALITY_STANDARD.md,
  # The Check Convention, rule 1). The line matched is data-policy-scan.sh's
  # report_path output; the test that the real scanner's refusal is reported
  # as one (Adapters/scripts/tests/run.sh, WU-IAENG-404) fails if it changes.
  PRE_COMMIT="$PROBE_HOOKS/pre-commit"
  if [ ! -x "$PRE_COMMIT" ]; then
    fault git-hooks "$PRE_COMMIT" "pre-commit hook is not executable at $PRE_COMMIT"
  else
    PROBE_NAME="iaeng-install-probe.xlsx"
    PROBE_INDEX="$(mktemp)"
    rm -f "$PROBE_INDEX"
    if git rev-parse --verify --quiet HEAD >/dev/null; then
      GIT_INDEX_FILE="$PROBE_INDEX" git read-tree HEAD
    fi
    PROBE_BLOB="$(printf 'probe\n' | git hash-object -w --stdin)"
    GIT_INDEX_FILE="$PROBE_INDEX" git update-index --add \
      --cacheinfo "100644,$PROBE_BLOB,$PROBE_NAME"
    PROBE_RC=0
    PROBE_OUT="$(GIT_INDEX_FILE="$PROBE_INDEX" "$PRE_COMMIT" 2>&1)" || PROBE_RC=$?
    if [ "$PROBE_RC" -eq 0 ]; then
      fault git-hooks "$PRE_COMMIT" "the pre-commit hook ACCEPTED a staged .xlsx document. The hook is installed but not enforcing — check that it resolves Adapters/scripts/data-policy-scan.sh."
    elif [ "$PROBE_RC" -eq 1 ] && [[ $'\n'"$PROBE_OUT"$'\n' == *$'\n'"data-policy: REFUSED  $PROBE_NAME"$'\n'* ]]; then
      say "pre-commit hook refuses a staged document (Standards/DATA_PROTECTION_STANDARD.md)"
    else
      if [ "$PROBE_RC" -eq 1 ]; then
        PROBE_WHY="exit 1, but its output does not refuse $PROBE_NAME"
      else
        PROBE_WHY="exit $PROBE_RC, which is neither a refusal (1) nor an acceptance (0)"
      fi
      PROBE_SAID="${PROBE_OUT%%$'\n'*}"
      PROBE_SAID="${PROBE_SAID%$'\r'}"
      # The hook's own output, printed to the terminal by warn: its control
      # characters become spaces, as in a record (SEC-IAENG-422-01).
      flat "$PROBE_SAID"; PROBE_SAID="$FLAT"
      fault git-hooks "$PRE_COMMIT" "the pre-commit hook could not evaluate a staged .xlsx document: $PROBE_WHY. The hook is installed but its verdict is unknown, and that is not a refusal. It said: ${PROBE_SAID:-nothing}"
    fi
    rm -f "$PROBE_INDEX"
  fi
fi
echo

# --- Result ----------------------------------------------------------------

# --check closes with the count per family (the Check Convention, rule 3), the
# number to act on and the remedy for each kind, then exits 0 (nothing to act
# on), 3 (drift) or 1 (a fault) — the codes in the header.
if [ "$CHECK" -eq 1 ]; then
  if [[ "$REPORT" != *$'\n'file$'\t'* && "$REPORT" != file$'\t'* ]]; then
    # Zero files compared is the absence of evidence, never a clean report.
    fault file "(none)" "no managed file was compared: the framework's Adapter list is empty or unreadable"
  fi
  ACTIONABLE=""
  while IFS=$'\t' read -r _fam _status _rest; do
    case "$_status" in
      absent|differs|missing|not-executable|shadowed|fault) ACTIONABLE="$ACTIONABLE$_fam"$'\t'"$_status"$'\t'"$_rest"$'\n' ;;
    esac
  done <<< "$REPORT"
  ACTIONABLE="${ACTIONABLE%$'\n'}"
  if [ "$QUIET" -eq 1 ] && [ -z "$ACTIONABLE" ]; then
    exit 0
  fi
  {
    if [ "$QUIET" -eq 1 ]; then
      printf '%s\n' "$ACTIONABLE"
    else
      printf '%s' "$REPORT"
    fi
    # The framework's path and the configured hooks directory reach awk
    # through the environment, not -v, which would decode their backslashes;
    # each is flattened as a record field is (SEC-IAENG-366-01).
    flat "$HOOKS_REL"; _rel_flat="$FLAT"
    flat "${CURRENT:-}"
    IAENG_REL="$_rel_flat" IAENG_HOOKS_NOW="$FLAT" IAENG_HOOKS_LEGACY="${LEGACY_HOOKS:-0}" awk -F '\t' '
      NF == 0 { next }
      { n[$1]++; s[$1 FS $2]++; if ($2 ~ /^(absent|differs|missing|not-executable|shadowed|fault)$/) act++ }
      function part(fam, label, statuses,   k, i, out, sep, st) {
        out = n[fam] + 0 " " label
        k = split(statuses, st, " ")
        sep = ": "
        for (i = 1; i <= k; i++) if (s[fam FS st[i]]) { out = out sep s[fam FS st[i]] " " st[i]; sep = ", " }
        return out
      }
      END {
        line = "# install.sh --check: " (act + 0) " to act on. " part("file", "file(s) compared", "current absent differs customized kept fault")
        line = line "; " part("gitattributes", ".gitattributes rule(s)", "present missing")
        line = line "; " part("gitignore", ".gitignore rule(s)", "present missing")
        line = line "; " part("directory", "directory", "present absent")
        line = line "; " part("git-hooks", "git hook item(s)", "current absent differs not-executable shadowed unchecked fault")
        f = 0; for (key in s) if (key ~ (FS "fault$")) f += s[key]
        line = line "; " f " fault(s)."
        if (n["todo"]) line = line " " n["todo"] " todo(s) for the project, not drift."
        if (s["file" FS "absent"] || s["gitattributes" FS "missing"] || s["gitignore" FS "missing"] || s["directory" FS "absent"])
          line = line " absent/missing: re-run " ENVIRON["IAENG_REL"] "/Adapters/scripts/install.sh without --force; it adds them and overwrites nothing."
        if (s["file" FS "differs"])
          line = line " differs: diff <source> <path>; copy the source over a copy the project never edited, never --force."
        # The hooks a re-run would silence come first, so the re-run remedy is
        # never read before them (SEC-IAENG-355-01, interim: issue #280).
        first = 0
        if (s["git-hooks" FS "shadowed"]) {
          line = line " shadowed: move the project hooks out of .git/hooks first, or git stops running them."; first = 1 }
        # The relative value install.sh itself wrote before WU-IAENG-414 names
        # the framework, so there is nothing of the project to move out.
        if (s["git-hooks" FS "differs"] && ENVIRON["IAENG_HOOKS_LEGACY"] == "1")
          line = line " core.hooksPath: " ENVIRON["IAENG_HOOKS_NOW"] " is relative, so a linked git worktree runs no hook (issue #368)."
        else if (s["git-hooks" FS "differs"]) {
          line = line " core.hooksPath: move any hooks the project keeps in " ENVIRON["IAENG_HOOKS_NOW"] " out first, or git stops running them."; first = 1 }
        if (s["git-hooks" FS "absent"] || s["git-hooks" FS "differs"] || s["git-hooks" FS "not-executable"])
          line = line " git-hooks: " (first ? "then " : "") "re-run " ENVIRON["IAENG_REL"] "/Adapters/scripts/install.sh; it sets core.hooksPath and makes the framework hooks executable."
        if (f) line = line " fault: read the fault record(s); nothing is current until they are fixed."
        print line
      }' <<< "$REPORT"
  } >&3
  [ "$PROBLEMS" -gt 0 ] && exit 1
  [ -n "$ACTIONABLE" ] && exit 3
  exit 0
fi

echo "Result"
printf '  %s installed/updated, %s already current' "$CHANGED" "$SKIPPED"
if [ "$PROBLEMS" -gt 0 ]; then
  printf ', %s problem(s)' "$PROBLEMS"
fi
if [ "$ACTIONS" -gt 0 ]; then
  printf ', %s action(s) for this project' "$ACTIONS"
fi
printf '\n'

# Stated explicitly so the two lines are never conflated by a reader or by a
# caller: `>` items are next steps for the adopting project and do not affect
# the exit status; `!` items are faults and do.
if [ "$ACTIONS" -gt 0 ] && [ "$PROBLEMS" -eq 0 ]; then
  echo "  The '>' items above are next steps for this project, not installation"
  echo "  faults — this run succeeded and exits 0."
fi

if [ "$FRAMEWORK_IS_PROJECT" -eq 0 ]; then
  echo
  echo "Not installed by this script, by design:"
  echo "  Branch protection   ./$HOOKS_REL/Adapters/scripts/setup-branch-protection.sh"
  echo "                      (mutates shared repository settings; run once per repo)"
  # Suppressed when setup-project-bootstrap.sh is the caller: it is the script
  # that installs the stack half, and naming it as the thing to run next, while
  # it is running, sent the reader in a circle (DEF-12, issue #181).
  if [ -z "${IAENG_FROM_BOOTSTRAP:-}" ]; then
    echo "  Stack CI/container  ./$HOOKS_REL/Adapters/scripts/setup-project-bootstrap.sh <stack>"
    echo "                      (needs the stack decided in Workflows/PROJECT_BOOTSTRAP.md Phase B)"
  fi
  # Each note under the script it describes: install-hooks.sh writes the
  # settings, install-skills.sh the skills (issue #367).
  echo "  Runtime hooks       ./$HOOKS_REL/Adapters/ai-runtimes/claude-code/install-hooks.sh"
  echo "                      (writes the COMMITTED .claude/settings.json, which decides what"
  echo "                       the model may do — a project reviews that like code)"
  echo "  Runtime skills      ./$HOOKS_REL/Adapters/ai-runtimes/claude-code/install-skills.sh"
  echo "                      (writes the COMMITTED skills under .claude/skills/)"
  echo "  Runtime agents      ./$HOOKS_REL/Adapters/ai-runtimes/generate-agents.sh"
  echo "                      (depends on which AI runtime the project uses)"
fi

[ "$PROBLEMS" -gt 0 ] && exit 1
exit 0

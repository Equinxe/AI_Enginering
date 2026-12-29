#!/usr/bin/env bash
# IA Engineering — clean-worktrees.sh
#
# Lists the linked git worktrees whose work has reached the remote's develop
# or main, and removes them when asked to (issue #577, D3).
#
# WHAT THIS IS FOR
#
# A runtime that gives each Employee its own worktree leaves one behind per
# Work Unit. About eighty of them had piled up in the framework repository by
# 3 December 2026, and were removed by hand. One of them still had main
# checked out, and Step 7 of a release could not switch to main (D2, which
# release.sh check now reports). Workflows/FEATURE_DEVELOPMENT.md Step 8 item
# 5 says how one merged worktree is removed; this applies that rule to all of
# them at once.
#
# Usage:
#   ./Adapters/scripts/clean-worktrees.sh            # dry run: removes nothing
#   ./Adapters/scripts/clean-worktrees.sh --remove   # removes those it lists
#
#   Run it from the repository whose worktrees are to be cleaned (any of its
#   worktrees). In an adopting project: ./ia-engineering/Adapters/scripts/...
#
# A WORKTREE IS REMOVED ONLY WHEN ALL OF THESE HOLD, and is otherwise listed
# as kept, with the reason:
#   - it is not the main checkout, and not the worktree this runs from;
#   - git does not report it locked (a running agent locks its own) or
#     prunable (its directory is gone: `git worktree prune` drops the record);
#   - it is on a branch, and that branch is an ancestor of origin/develop or
#     origin/main, as is origin/<branch> when it exists (FEATURE_DEVELOPMENT
#     Step 8 item 5). origin is fetched first;
#   - `git status` shows no uncommitted change and no untracked file;
#   - no initialised submodule and no other worktree lies inside it.
#
# WHAT THIS NEVER DOES
#
#   - delete a branch, local or remote: a removed worktree's branch stays,
#     and `git branch -d` is Step 8 item 6;
#   - pass --force to git, so git's own refusals still hold;
#   - prune a worktree record, or remove anything without --remove. Its only
#     write without --remove is `git fetch origin`.
#
# `git worktree remove` deletes the worktree's IGNORED files without refusing
# (a .env, a local .omc/). The dry run lists them for each worktree it would
# remove: move out anything still needed before running --remove.
#
# Exit codes:
#   0 — every worktree was evaluated and none needs action: nothing to remove
#       (dry run), or every one listed was removed (--remove)
#   1 — at least one needs action: one would be removed (dry run), one git
#       refused to remove (--remove), or one whose directory is gone
#   2 — error: bad usage, not a git repository, the worktrees could not be
#       listed, neither origin/develop nor origin/main exists, or a worktree
#       could not be read (it is kept, and the rest are still reported)

set -uo pipefail

REMOVE=0
case "${1:-}" in
  "")       ;;
  --remove) REMOVE=1 ;;
  *) echo "Usage: $0 [--remove]" >&2; exit 2 ;;
esac
[ "$#" -le 1 ] || { echo "Usage: $0 [--remove]" >&2; exit 2; }

TOP="$(git rev-parse --show-toplevel 2>/dev/null)" || {
  echo "clean-worktrees.sh: not inside a git working tree." >&2
  exit 2
}

if [ "$REMOVE" -eq 1 ]; then
  echo "IA Engineering — merged worktree clean-up (--remove)"
else
  echo "IA Engineering — merged worktree clean-up (dry run: nothing is removed)"
fi
echo "Run from: $TOP"

git fetch --quiet origin 2>/dev/null \
  || echo "could not fetch origin: compared with the remote-tracking branches as last fetched"

TARGETS=()
for t in develop main; do
  git rev-parse --verify --quiet "refs/remotes/origin/$t" > /dev/null && TARGETS+=("refs/remotes/origin/$t")
done
if [ "${#TARGETS[@]}" -eq 0 ]; then
  echo "clean-worktrees.sh: neither origin/develop nor origin/main exists, so nothing can be shown merged." >&2
  exit 2
fi
echo "Merged means: an ancestor of ${TARGETS[*]#refs/remotes/}"
echo

# merged <ref> — true when <ref> is an ancestor of one of TARGETS.
merged() {
  local t
  for t in "${TARGETS[@]}"; do
    git merge-base --is-ancestor "$1" "$t" 2>/dev/null && return 0
  done
  return 1
}

# The listing, one record per worktree: a blank line ends each in the
# porcelain format, and the one added after it ends the last, which $(...)
# stripped. The first record is always the main checkout.
LISTING="$(git worktree list --porcelain 2>/dev/null)" || {
  echo "clean-worktrees.sh: git worktree list failed." >&2
  exit 2
}
PATHS=() BRANCHES=() STATES=()
wt="" br="" st=""
while IFS= read -r line; do
  line="${line%$'\r'}"
  case "$line" in
    "worktree "*) wt="${line#worktree }" ;;
    "branch "*)   br="${line#branch refs/heads/}" ;;
    bare)         st="bare" ;;
    detached)     [ -n "$st" ] || st="detached" ;;
    locked*)      why="${line#locked}"; why="${why# }"; st="locked${why:+: $why}" ;;
    prunable*)    st="prunable" ;;
    "")
      if [ -n "$wt" ]; then PATHS+=("$wt"); BRANCHES+=("$br"); STATES+=("$st"); fi
      wt="" br="" st="" ;;
  esac
done <<< "$LISTING"$'\n'
if [ "${#PATHS[@]}" -eq 0 ]; then
  echo "clean-worktrees.sh: git worktree list named no worktree." >&2
  exit 2
fi

# Every worktree listed is counted once: listed = merged and clean + kept,
# and, under --remove, merged and clean = removed + refused (Check
# Convention rule 3). One git refuses to remove stays in place, and is
# reported refused, not counted again as kept.
REMOVED=0 CANDIDATES=0 KEPT=0 REFUSED=0 GONE=0 UNREAD=0

kept() { KEPT=$((KEPT + 1)); printf '   kept          %s%s: %s\n' "$1" "$2" "$3"; }

# The reason worktree <index> must stay, on stdout, or nothing when it may go.
reason_to_keep() {
  local i="$1" wt="${PATHS[$1]}" br="${BRANCHES[$1]}" st="${STATES[$1]}"
  local j sub gitdir status changes
  [ "$i" -eq 0 ] && { echo "the main checkout"; return; }
  [ "$wt" -ef "$TOP" ] && { echo "the worktree this runs from"; return; }
  case "$st" in
    bare)      echo "a bare repository"; return ;;
    prunable)  echo "its directory is gone: git worktree prune drops the record"; return ;;
    locked*)   echo "$st"; return ;;
    detached)  echo "detached HEAD: no branch to compare with origin"; return ;;
  esac
  [ -n "$br" ] || { echo "no branch could be read"; return; }
  merged "refs/heads/$br" || { echo "not merged into ${TARGETS[*]#refs/remotes/}"; return; }
  if git rev-parse --verify --quiet "refs/remotes/origin/$br" > /dev/null \
     && ! merged "refs/remotes/origin/$br"; then
    echo "origin/$br has commits not merged"; return
  fi
  for j in "${!PATHS[@]}"; do
    [ "$j" -ne "$i" ] || continue
    case "${PATHS[$j]}/" in
      "$wt/"?*) echo "the worktree ${PATHS[$j]} lies inside it"; return ;;
    esac
  done
  # --untracked-files and --ignore-submodules override a configuration that
  # would hide untracked files or submodule changes from this check.
  if ! status="$(git -C "$wt" status --porcelain --untracked-files=normal --ignore-submodules=none 2>/dev/null)" \
     || ! gitdir="$(git -C "$wt" rev-parse --absolute-git-dir 2>/dev/null)"; then
    echo "git could not read it"; return
  fi
  changes="$(printf '%s\n' "$status" | grep -c .)"
  [ "$changes" -eq 0 ] || { echo "$changes uncommitted or untracked change(s)"; return; }
  # git refuses a worktree with an initialised submodule: a modules/ directory
  # in its git directory, or a gitlink whose directory holds a .git
  # (validate_no_submodules, git's builtin/worktree.c).
  [ -d "$gitdir/modules" ] && { echo "it holds an initialised submodule, which git removes only with --force"; return; }
  while IFS= read -r sub; do
    [ -n "$sub" ] && [ -e "$wt/$sub/.git" ] \
      && { echo "it holds an initialised submodule ($sub), which git removes only with --force"; return; }
  done < <(git -C "$wt" ls-files --stage 2>/dev/null | awk '$1 == "160000" { sub(/^[^\t]*\t/, ""); print }')
}

for i in "${!PATHS[@]}"; do
  wt="${PATHS[$i]}"
  label=""
  [ -n "${BRANCHES[$i]}" ] && label=" (branch ${BRANCHES[$i]})"
  why="$(reason_to_keep "$i")"
  if [ -n "$why" ]; then
    case "$why" in
      "its directory is gone"*) GONE=$((GONE + 1)) ;;
      "git could not read it")  UNREAD=$((UNREAD + 1)) ;;
    esac
    kept "$wt" "$label" "$why"
    continue
  fi
  CANDIDATES=$((CANDIDATES + 1))
  # What `git worktree remove` deletes without asking.
  ignored="$(git -C "$wt" status --porcelain --ignored --untracked-files=normal 2>/dev/null \
    | sed -n 's/^!! //p' | tr '\n' ' ')"
  if [ "$REMOVE" -eq 0 ]; then
    printf '   would remove  %s%s\n' "$wt" "$label"
  elif err="$(git worktree remove "$wt" 2>&1)"; then
    REMOVED=$((REMOVED + 1))
    printf '   removed       %s%s\n' "$wt" "$label"
  else
    REFUSED=$((REFUSED + 1))
    printf '   refused       %s%s: git refused to remove it: %s\n' "$wt" "$label" "${err//$'\n'/ }"
    continue
  fi
  [ -z "$ignored" ] || printf '                 with its ignored files: %s\n' "${ignored% }"
done

echo
echo "${#PATHS[@]} worktree(s) listed: $CANDIDATES merged and clean, $KEPT kept."
if [ "$REMOVE" -eq 0 ]; then
  [ "$CANDIDATES" -eq 0 ] \
    || echo "Nothing was removed. Move out any ignored file still needed, then run again with --remove."
else
  echo "$REMOVED removed, $REFUSED refused by git. Their branches are kept: git branch -d deletes a merged one (Workflows/FEATURE_DEVELOPMENT.md Step 8 item 6)."
fi
[ "$UNREAD" -eq 0 ] || exit 2
[ "$GONE" -eq 0 ] || exit 1
[ "$REFUSED" -eq 0 ] || exit 1
[ "$REMOVE" -eq 1 ] || [ "$CANDIDATES" -eq 0 ] || exit 1
exit 0

#!/usr/bin/env bash
# IA Engineering — check-pr-size.sh
#
# A change set stays within the review limit: additions plus deletions across
# the files a reviewer must actually READ (Standards/PULL_REQUEST_STANDARD.md,
# Reviewability).
#
# WHY THE LIMIT EXISTS
#
# A review is a reading. Past a certain size it becomes a skim, and a skim that
# approves what it did not read is worth less than no approval, because it is
# trusted. Excluded from the count:
#
#   - files marked `linguist-generated` in .gitattributes, which is the hosting
#     platform's own convention for "collapsed in the diff view because no
#     human reads it" — lockfiles, snapshots, built assets, generated clients.
#     Declared in a committed file, so the exclusion list is itself reviewed;
#   - binary files, which have no line count.
#
# THIS FILE EXISTS BECAUSE THE LOGIC WAS UNTESTABLE WHERE IT LIVED
#
# It was 90-odd lines inside Adapters/github-actions/pr-validation.yml. Two
# defects reached production there, and neither was findable by reading:
#
#   The loop was fed by process substitution, which hid `git diff`'s failure
#   from `set -euo pipefail`. With an unfetchable base SHA the loop saw no
#   input, counted zero lines, and this REQUIRED check printed "Within the
#   review limit" and exited 0 (WU-IAENG-198).
#
#   It then refused every change set whose diff listed no files. That is right
#   when the refs are wrong and wrong for a back-merge, which changes no files
#   by construction — so this check and Workflows/RELEASE.md Step 8 deadlocked
#   the v0.0.12 release against each other (WU-IAENG-220). Diagnosing it
#   required writing a separate program to lift the `run:` block out of the
#   YAML so it could be executed at all.
#
# Both are pinned as cases in Adapters/scripts/tests/run.sh now.
#
# USAGE
#
#   check-pr-size.sh <base-ref> <head-ref>
#
#   IAENG_PR_LIMIT    review limit in lines (default 1500)
#   IAENG_PR_LABELS   comma-separated labels on the change set, supplied by the
#                     host adapter. `size/approved` among them is the Director's
#                     override.
#   IAENG_PR_BASE_BRANCH
#                     the base branch, read as refs/remotes/origin/<name> to
#                     measure a stacked change set against its base as it
#                     stands now (below). Default: GITHUB_BASE_REF, which
#                     GitHub sets on a pull_request event. Set but empty: off.
#
# THE OVERRIDE IS A LABEL, NOT TEXT. Applying a label requires write permission
# on the repository; pasting a sentence into a description requires nothing.
# A host with no label concept simply supplies none, and the override is then
# unavailable — the change set must be split. That is a real reduction in what
# the check can offer off-platform, and it is stated rather than papered over
# with a weaker substitute.
#
# EXIT CODES (Standards/CODE_QUALITY_STANDARD.md, The Check Convention, Shell
# Scripts rule 1)
#   0  within the limit, a back-merge, or over it with `size/approved`
#   1  a finding: over the limit without `size/approved`
#   2  could not evaluate, or a usage error: the merge base, `git diff` or
#      `git rev-list` failed, no scratch directory could be created for the
#      diff, or the diff lists no files while the range holds no commits or a
#      non-merge commit. The size was never measured.

set -uo pipefail

# See check-work-units.sh for why this helper is duplicated rather than sourced.
err() {
  if [ -n "${GITHUB_ACTIONS:-}" ]; then
    printf '::error::%s\n' "$1" >&2
  else
    printf 'check-pr-size: ERROR: %s\n' "$1" >&2
  fi
}

note() {
  if [ -n "${GITHUB_ACTIONS:-}" ]; then
    printf '::notice::%s\n' "$1"
  else
    printf 'check-pr-size: %s\n' "$1"
  fi
}

if [ "$#" -ne 2 ]; then
  echo "Usage: $0 <base-ref> <head-ref>" >&2
  echo "  IAENG_PR_LIMIT (default 1500), IAENG_PR_LABELS (comma-separated)." >&2
  exit 2
fi

BASE_REF="$1"
HEAD_REF="$2"
LIMIT="${IAENG_PR_LIMIT:-1500}"
LABELS="${IAENG_PR_LABELS:-}"

# A STACKED CHANGE SET IS MEASURED AGAINST ITS BASE BRANCH AS IT STANDS NOW
# (WU-IAENG-492, issue #564). The host passes the base it recorded on its
# event, and the event, or a re-run of it, keeps that base after the change
# sets this one was stacked on have merged: their commits were counted again,
# 5,000 lines for a change of 400. The tip of the base branch as fetched here
# replaces <base-ref> only when all three hold:
#
#   - <base-ref> is an ancestor of the tip: the branch moved forward, it was
#     not rewritten;
#   - fewer commits of <head-ref> are missing from the tip than from
#     <base-ref>: some of this change set's commits are already on the base
#     branch, merged through another change set;
#   - at least one is still missing: a change set merged in full is measured
#     as before.
#
# NEVER MORE PERMISSIVE FOR A CHANGE SET NONE OF WHOSE COMMITS IS ON THE TIP.
# Its merge base with the tip IS then its merge base with <base-ref>, so the
# switch could change nothing: it is not made, and the measurement is the one
# before this rule, to the byte. A change set that merged its base branch into
# itself since <base-ref> (a back-merge) does hold such commits, so it switches
# too: the lines it merged in, already on the branch, are no longer counted,
# and all of its own still are. The branch not named, not fetched, rewritten,
# or a read here failing: <base-ref>, as before. A parent merged by squash or
# rebase lands as new commits, so its lines are still counted; that change set
# is split, or the Director decides. `[ -n ]` is fail-fast: check-ref-format
# refuses the empty name too.
BASE_BRANCH="${IAENG_PR_BASE_BRANCH-${GITHUB_BASE_REF:-}}"
if [ -n "$BASE_BRANCH" ] &&
   git check-ref-format "refs/remotes/origin/$BASE_BRANCH" &&
   BASE_TIP="$(git rev-parse --verify -q "refs/remotes/origin/$BASE_BRANCH^{commit}")" &&
   git merge-base --is-ancestor "$BASE_REF" "$BASE_TIP" 2>/dev/null &&
   AHEAD_OF_EVENT="$(git rev-list --count "$BASE_REF..$HEAD_REF" 2>/dev/null)" &&
   AHEAD_OF_TIP="$(git rev-list --count "$BASE_TIP..$HEAD_REF" 2>/dev/null)" &&
   [ "$AHEAD_OF_TIP" -gt 0 ] && [ "$AHEAD_OF_TIP" -lt "$AHEAD_OF_EVENT" ]; then
  note "Measured against origin/$BASE_BRANCH as fetched now ($BASE_TIP), not the base recorded on the event ($BASE_REF): $((AHEAD_OF_EVENT - AHEAD_OF_TIP)) of the $AHEAD_OF_EVENT commits ahead of that base are already on $BASE_BRANCH."
  BASE_REF="$BASE_TIP"
fi

# THE RANGE IS THE MERGE BASE, not the base branch tip. A two-dot diff against
# the tip also contains the inverse of commits this change never touched once
# the base branch advances: the count is then wrong in both directions and a
# change set can be blocked by someone else's churn.
if ! MERGE_BASE="$(git merge-base "$BASE_REF" "$HEAD_REF")"; then
  err "Could not compute the merge base of $BASE_REF and $HEAD_REF. The size was therefore never measured; failing rather than reporting a size of zero."
  exit 2
fi

# THE DIFF IS CAPTURED BEFORE IT IS COUNTED, and its failure is fatal. Feeding
# the loop from process substitution hid this failure from `set -euo pipefail`,
# and the check reported success having measured nothing.
#
# --no-renames because `git diff --numstat` writes a rename as `d/{old => new}`,
# which `git check-attr` reads literally and reports as unspecified — a renamed
# generated file was counted as reviewable. The add/delete counts it produces
# instead are also the ones a reviewer actually reads.
#
# -z for the same reason: git prints each name exactly as it is, ended by a
# NUL, and core.quotePath=false is stated as well. Without it, a name holding a
# byte outside ASCII, a control character, a double quote or a backslash came
# as a quoted C string — gen-dé.txt as "gen-d\303\251.txt" — which check-attr
# also read literally, so a generated file with such a name was counted
# (WU-IAENG-428). A shell variable cannot hold a NUL byte, so the diff is
# captured in a file of a scratch directory.
if ! SCRATCH="$(mktemp -d)"; then
  err "Could not create a scratch directory for the diff. The size was never measured; failing rather than reporting a size of zero."
  exit 2
fi
trap 'rm -rf "$SCRATCH"' EXIT
if ! git -c core.quotePath=false diff --numstat --no-renames -z "$MERGE_BASE" "$HEAD_REF" > "$SCRATCH/numstat"; then
  err "git diff failed between $MERGE_BASE and $HEAD_REF. The size was never measured; failing rather than reporting a size of zero."
  exit 2
fi

TAB="$(printf '\t')"
TOTAL=0; FILES=0; GENERATED=0; BINARY=0
while IFS= read -r -d '' rec; do
  # <added> TAB <deleted> TAB <path>. The counts never hold a tab; the path
  # may, so it is everything after the second one.
  added="${rec%%"$TAB"*}"; rec="${rec#*"$TAB"}"
  deleted="${rec%%"$TAB"*}"; path="${rec#*"$TAB"}"
  [ -n "$path" ] || continue
  FILES=$((FILES + 1))
  if [ "$added" = "-" ]; then
    BINARY=$((BINARY + 1)); continue
  fi
  attr="$(git check-attr linguist-generated -- "$path" | sed 's/.*: //')"
  if [ "$attr" = "set" ] || [ "$attr" = "true" ]; then
    GENERATED=$((GENERATED + 1)); continue
  fi
  TOTAL=$((TOTAL + added + deleted))
done < "$SCRATCH/numstat"

# A DIFF OF ZERO FILES HAS TWO CAUSES AND THEY ARE NOT THE SAME THING.
#
# Wrong refs, a force-push, a cross-fork head the runner could not fetch:
# nothing was measured, and reporting a size of zero would be this codebase's
# own named defect class. That fails.
#
# A back-merge measures zero because there is genuinely nothing to review.
# Workflows/RELEASE.md Step 8 carries the release branch's history back through
# a change set whose only content is a merge commit. It changes no files by
# construction, and refusing it deadlocked the release process against itself.
#
# The two are told apart by the COMMITS, not the files. No commits at all is
# the broken-refs case. All commits being merges is the back-merge. A range
# holding an ordinary commit that changed nothing is neither, and still fails.
if [ "$FILES" -eq 0 ]; then
  if ! RANGE_COMMITS="$(git rev-list --count "$MERGE_BASE..$HEAD_REF")"; then
    err "git rev-list failed over $MERGE_BASE..$HEAD_REF, so the reason for the empty diff was never established. Failing rather than guessing which of the two it was."
    exit 2
  fi
  if ! NONMERGE_COMMITS="$(git rev-list --count --no-merges "$MERGE_BASE..$HEAD_REF")"; then
    err "git rev-list --no-merges failed over $MERGE_BASE..$HEAD_REF, so the reason for the empty diff was never established. Failing rather than guessing which of the two it was."
    exit 2
  fi

  if [ "$RANGE_COMMITS" -eq 0 ]; then
    err "The diff between $MERGE_BASE and $HEAD_REF lists no changed files, and the range holds no commits either. Nothing was measured — check the base and head refs."
    exit 2
  fi
  if [ "$NONMERGE_COMMITS" -gt 0 ]; then
    err "The diff between $MERGE_BASE and $HEAD_REF lists no changed files, yet $NONMERGE_COMMITS of its $RANGE_COMMITS commits are not merges. A non-merge commit that changes nothing is not a back-merge; check the base and head refs, or drop the empty commits."
    exit 2
  fi
  note "No file changes, and the range holds $RANGE_COMMITS commit(s), every one a merge — a back-merge (Workflows/RELEASE.md Step 8). There is nothing for a reviewer to read, so the review limit does not apply."
  exit 0
fi

echo "Merge base: $MERGE_BASE"
echo "Files changed: $FILES ($GENERATED generated, $BINARY binary — excluded)"
echo "Lines to review: $TOTAL (limit $LIMIT)"

if [ "$TOTAL" -le "$LIMIT" ]; then
  echo "Within the review limit."
  exit 0
fi

if grep -qxF 'size/approved' <<< "${LABELS//,/$'\n'}"; then
  note "$TOTAL lines exceed the $LIMIT-line review limit, and the Director has applied 'size/approved'. Passing on that decision — it is recorded by the label's audit trail."
  exit 0
fi

err "This change set is $TOTAL lines outside generated files; the review limit is $LIMIT (Standards/PULL_REQUEST_STANDARD.md, Reviewability). Split it into Work Units that can each be read, or — if the size is genuinely irreducible — the Director applies the 'size/approved' label. Files that no human reads (lockfiles, snapshots, built output) are excluded when marked 'linguist-generated' in .gitattributes."
exit 1

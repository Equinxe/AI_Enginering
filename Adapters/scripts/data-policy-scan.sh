#!/usr/bin/env bash
# IA Engineering — data-policy-scan.sh
#
# Mechanically enforces Standards/DATA_PROTECTION_STANDARD.md: real data,
# secrets, and operational state never enter version control.
#
# ONE SCRIPT, THREE MODES, so the client-side hook and the server-side CI job
# apply the same patterns. Two copies of a pattern list drift; the hook would
# then pass what CI rejects, or the reverse, and the developer learns which one
# is authoritative only by being surprised.
#
#   --staged              paths and added lines about to be committed
#                         (called by Adapters/git-hooks/pre-commit)
#   --tree [<rev>]        every path in a tree (default HEAD)
#   --history <range>     every path INTRODUCED by the commits in <range>,
#                         including paths added and deleted again, plus every
#                         added line — this is the check that counts, because a
#                         file added and removed within a branch is absent from
#                         the tree and present in every clone that fetched it
#
# WHAT IS FLAGGED (paths):
#   - anything under the local data directory (default local_test_data/)
#   - .ia-engineering/SESSION_STATE.md — operational state, never committed
#   - .env and .env.* (except .env.example / .env.sample / .env.template /
#     .env.dist, which hold variable NAMES only)
#   - SSH private key names and key-material extensions
#   - office document formats, database dumps, archives of dumps
#   - text data formats (csv, json, xml, sql, ...) whose NAME is evocative of
#     a real export: dump, export, backup, client, customer, patient, payroll,
#     invoice, prod. Plain `src/export.ts` is not flagged: the name test applies
#     to data-bearing extensions only, because a hook that fires on ordinary
#     source files is a hook developers learn to bypass — and --no-verify
#     disarms every other hook in the same motion.
#   - in an ADOPTING project only, an entry under a .claude/agents/
#     directory, at any depth (WU-IAENG-434): a .md file there is an agent,
#     and any other entry, a link to a directory of agents among them, is
#     refused with it (SEC-IAENG-467-03). Those are the Employees' agents,
#     generated in each clone: each names the absolute framework root of the
#     clone that generated it, so a committed one is wrong in every other
#     clone (and publishes that path, often with a user's name in it).
#     The .gitignore generate-agents.sh writes in .claude/agents/ keeps them
#     out, each by name (WU-IAENG-491); this refuses the commit that gets past
#     it (git add -f, a rule removed).
#     So is an entry standing where .claude/ or .claude/agents/ should be,
#     such as a symbolic link to a directory holding agents (SEC-IAENG-467-02).
#     Claude Code reads .claude/agents/ recursively, hence any depth. The
#     framework repository itself is out of scope: its agents name no root.
#     It is recognised as the repository the scanner belongs to: the
#     scanner's framework is the root of its own checkout (-ef), of the same
#     git common directory, which holds in its linked worktrees too, whose
#     hooks run from the main checkout. A directory is never such an entry
#     (--history lists trees too). Decided only when such a path is met, so
#     no other commit pays for it.
#
# WHAT IS FLAGGED (content, added lines only):
#   High-confidence secret shapes: private key blocks, AWS access key IDs,
#   GitHub tokens, Slack tokens, Stripe live/test keys. No entropy heuristics —
#   see the noise argument above. The matched VALUE is never printed; the path,
#   the line number, and the pattern's name are. The path is the file's own
#   name, read back from the diff header's quoting (see header_path), and every
#   reported path is sanitised: printed on one line, each control character a
#   space.
#   Lines are read as text whatever git thinks of the file (--text), so a path
#   marked -diff or binary in .gitattributes, or holding a NUL byte, is scanned
#   like any other. In --history, what a MERGE itself authored (a conflict
#   resolution, a line or a file added in the merge commit) is scanned too:
#   for every path the dense combined diff names (`diff-tree --cc`), the merge
#   result is diffed against EACH parent, as text, and a line added relative
#   to every parent is the merge's own. That is the rule git's combined diff
#   applies, computed from per-parent diffs because git's combined diff itself
#   ignores --text and prints "Binary files differ" for exactly the files
#   above. What a merge merely carries from a parent is not re-read — it was
#   scanned where it was authored, or it sits on the excluded side of the
#   range. --diff-merges=first-parent was the alternative and was rejected: it
#   re-reads everything the second parent brought in, so `develop` merged into
#   a feature branch would be re-scanned and could be refused for lines an
#   earlier review or the allow file settled.
#
#   An absolute user-profile path (WU-IAENG-474): a workstation path that
#   carries an account name, which a report, a test or a comment copied from
#   a terminal. The shapes are a drive path, X:\Users\<name> or X:/Users/<name>
#   (any number of separators, so the doubled backslash of a JSON or C string
#   too), a UNC administrative share \\host\c$\Users\<name>, the Windows XP
#   root X:\Documents and Settings\<name>, the Git Bash and WSL forms
#   /x/Users/<name> and /mnt/x/Users/<name>, a WSL share
#   \\wsl$\<distro>\home\<name> or \\wsl.localhost\<distro>\home\<name>, macOS
#   /Users/<name>, and Linux /home/<name> or /var/home/<name>. The macOS and
#   Linux forms only where the slash begins the path (start of line, or after
#   a character that cannot be part of a host or a directory name), so a URL
#   such as host/home/x or the API route /users/x is not one. As with a
#   secret, the name is never printed. --tree stays a path-only scan: it reads
#   no content, so a tree that already holds such a line is reported where
#   the line was added.
#   A name that is a placeholder is not a finding. The allow-list is short and
#   closed: a name beginning with < $ % { [ * . ~ or an ellipsis (<you>, $USER,
#   %USERNAME%, ${USER}, [.]claude, ...), an empty name, or one of these words
#   in any case: user username you me name runner runneradmin ubuntu vscode
#   node public default shared all (runner and runneradmin are the accounts of
#   GitHub's hosted runners, ubuntu, vscode and node those of common cloud and
#   container images, public, default, shared and All Users Windows' own
#   profiles). The word all is there for the Windows All Users folder,
#   C:\Users\All Users, whose name ends at its space; it lets /home/all,
#   /Users/all and every other form of that name pass too (#589 item 17).
#   Any other generic account name (admin, for one) is
#   refused; a content: rule of the allow file, which lifts a refusal as it
#   does a secret's, is the way to keep one.
#   Known limit: the check is aimed at the ACCIDENTAL leak, a path pasted as a
#   terminal printed it. A deliberate spelling gets past it: a name glued
#   behind an allow-listed prefix (~<name>, .<name>), a . or .. segment
#   before the name (/home/./<name>, C:\Users\Public\..\<name>), a placeholder
#   written against the real path with no separator between them, a path
#   built at run time, or a form not listed above (~<name>/ among them).
#
# EXEMPTIONS — named, never fall-throughs:
#   - a basename beginning with SYNTHETIC_ (anchored: a directory called
#     synthetic/ exempts nothing, a file renamed to contain the word exempts
#     nothing)
#   - a committed allow file, default .ia-engineering/data-policy.allow, one
#     extended regular expression per line matched against the full path;
#     lines beginning with "content:" are matched against flagged content
#     lines instead; "#" comments and blank lines ignored. The file is
#     committed so every developer and CI share one list.
#
# Filenames are read with core.quotePath=false and NUL separators where git
# offers them (diff, ls-tree, and log in --history; the object walk of
# --history is the one newline-separated source, see there), so a non-ASCII
# or otherwise unusual name is matched as itself rather than as git's quoted
# rendering of it — a real file once escaped a pattern that way. A patch has
# no NUL-separated form: the content scan takes a line's path from its diff
# header, and a finding's path is read back from git's quoting there.
#
# Configuration (environment, all optional):
#   IAENG_LOCAL_DATA_DIR    directory name treated as local-only (local_test_data)
#   IAENG_DATA_ALLOW_FILE   allow file path (.ia-engineering/data-policy.allow)
#
# Exit codes: 0 clean, 1 findings, 2 usage or environment error, or a scan
# that could not evaluate: a --history scan that enumerated no path over a
# range holding a non-merge commit (Standards/CODE_QUALITY_STANDARD.md, The
# Check Convention, Shell Scripts rule 1).
# Always prints what it scanned (path count, added-line count) so a clean
# result shows its denominator rather than just an exit status.

set -uo pipefail
# SIGPIPE ignored (#397, SEC-IAENG-414-05): defence in depth, not the guard.
# On the hook path the guard is pre-commit's own trap. A signal ignored there
# stays ignored across its exec of this scanner, so this line changes nothing
# for a commit (an equivalent mutant there, PR #387 review). It acts when the
# scanner is run any other way: with its output going to a closed pipe, a
# failed write is only a failed write, and the explicit exit 1 (findings) or
# exit 0 (clean) at the end decides.
trap '' PIPE
export LC_ALL=C

LOCAL_DATA_DIR="${IAENG_LOCAL_DATA_DIR:-local_test_data}"
ALLOW_FILE="${IAENG_DATA_ALLOW_FILE:-.ia-engineering/data-policy.allow}"

DOC_EXTENSIONS="xlsx xls xlsm xlsb pdf docx doc pptx ppt odt ods odp rtf"
DUMP_EXTENSIONS="sqlite sqlite3 db dump bak mdb accdb pst ost sav"
KEY_EXTENSIONS="pem key p12 pfx jks keystore ppk"
TEXT_DATA_EXTENSIONS="csv tsv json jsonl ndjson xml sql txt parquet"
EVOCATIVE_NAMES='(dump|export|backup|client|customer|patient|payroll|salar|invoice|facture|prod)'

# name|ERE — the name is what gets printed; the value never is.
SECRET_PATTERNS=(
  'private-key-block|-----BEGIN [A-Z ]*PRIVATE KEY-----'
  'aws-access-key-id|AKIA[0-9A-Z]{16}'
  'github-token|gh[pousr]_[A-Za-z0-9]{36,}'
  'slack-token|xox[baprs]-[0-9A-Za-z-]{10,}'
  'stripe-key|sk_(live|test)_[0-9A-Za-z]{20,}'
)

usage() {
  # Stop at the first line that is not a comment, rather than at a hard-coded
  # line number. The number was 66 and the header had grown past it, so --help
  # ended by printing `set -uo pipefail` and `export LC_ALL=C` — a range that
  # silently stops describing the file it documents the moment either changes.
  sed -n '2,$p' "$0" | sed -n '/^#/!q; s/^# \{0,1\}//p'
}

die() { printf 'data-policy: %s\n' "$1" >&2; exit 2; }

# Every path the scanner reports, and the line number beside it, goes through
# flat below: it is printed on one line, each control character a space. A
# name is the committer's to choose, and a CR or LF in it would otherwise
# start a line of its own in a CI log. The block is the record sanitiser of
# WU-IAENG-366, byte for byte (Adapters/scripts/tests/run.sh compares it with
# install.sh's).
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

MODE=""
ARG=""
case "${1:-}" in
  --staged)  MODE=staged ;;
  --tree)    MODE=tree;    ARG="${2:-HEAD}" ;;
  --history) MODE=history; ARG="${2:-}"; [ -n "$ARG" ] || die "--history needs a <range>" ;;
  --help|-h) usage; exit 0 ;;
  "")        usage >&2; exit 2 ;;
  *)         die "unknown option '$1' (see --help)" ;;
esac

git rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "not inside a git work tree"

# --- Allow list ----------------------------------------------------------------

PATH_ALLOW=()
CONTENT_ALLOW=()
if [ -f "$ALLOW_FILE" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    case "$line" in
      ''|'#'*) continue ;;
      content:*) CONTENT_ALLOW+=("${line#content:}") ;;
      *) PATH_ALLOW+=("$line") ;;
    esac
  done < "$ALLOW_FILE"
fi

allowed_path() {
  local p="$1" re
  for re in ${PATH_ALLOW[@]+"${PATH_ALLOW[@]}"}; do
    if grep -qE -- "$re" <<< "$p"; then return 0; fi
  done
  return 1
}

allowed_content() {
  local l="$1" re
  for re in ${CONTENT_ALLOW[@]+"${CONTENT_ALLOW[@]}"}; do
    if grep -qE -- "$re" <<< "$l"; then return 0; fi
  done
  return 1
}

# --- Path classification -------------------------------------------------------
# Prints the reason a path is refused; prints nothing for an acceptable path.

# agent_path <path> — true for a path the agents rule judges, at any depth and
# in any letter case (git on Windows reads the .gitignore rule without case,
# and so does the filesystem Claude Code reads the agents from):
#   - anything under a .claude/agents/ directory: the agents generated in
#     each clone and nothing else, so a .md file there is an agent, and any
#     other entry, a symbolic link to a directory of agents among them
#     (SEC-IAENG-467-03), is refused with it;
#   - an entry whose path IS .claude or .claude/agents (SEC-IAENG-467-02).
#     A file entry stands where the directory should be: a symbolic link (to
#     a cfg/ holding agents, say), a file or a submodule, and what it points
#     to would be read as the project's agents.
# The path of a DIRECTORY never is such an entry: --history also lists trees,
# which classify_path is told and never judges by this rule (Code Reviewer,
# PR #467: every range that edited .claude/settings.json was refused).
agent_path() {
  case "/$1" in
    */.[Cc][Ll][Aa][Uu][Dd][Ee]|*/.[Cc][Ll][Aa][Uu][Dd][Ee]/[Aa][Gg][Ee][Nn][Tt][Ss]) return 0 ;;
    */.[Cc][Ll][Aa][Uu][Dd][Ee]/[Aa][Gg][Ee][Nn][Tt][Ss]/*) return 0 ;;
  esac
  return 1
}

# agents_rule_init — AGENTS_PER_CLONE is 1 in an adopting project (agents are
# refused) and 0 in the framework repository itself, decided once and only
# when a path under .claude/agents/ is met: called by the scan loops, in this
# shell, so the $(classify_path) subshells inherit the answer. The framework
# repository is the one this scanner belongs to: the scanner's framework is
# the root of its own git checkout (-ef), and that checkout is of the
# repository being scanned (the same git common directory). That holds in the
# framework's main checkout and in each of its linked worktrees, which run the
# main checkout's hooks (core.hooksPath is absolute). A framework imported as
# a submodule has a git directory of its own, and a plain copy is the root of
# no checkout: both are an adopting project. Anything git cannot answer
# refuses.
AGENTS_PER_CLONE=""
agents_rule_init() {
  [ -n "$AGENTS_PER_CLONE" ] && return 0
  AGENTS_PER_CLONE=1
  local src="${BASH_SOURCE[0]}" fw common="" fw_top="" fw_common=""
  case "$src" in */*) fw="${src%/*}/../.." ;; *) fw="../.." ;; esac
  common="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"
  { IFS= read -r fw_top; IFS= read -r fw_common; } \
    < <(git -C "$fw" rev-parse --path-format=absolute --show-toplevel --git-common-dir 2>/dev/null)
  if [ -n "$common" ] && [ -n "$fw_top" ] && [ "$fw_top" -ef "$fw" ] && [ "$fw_common" -ef "$common" ]; then
    AGENTS_PER_CLONE=0
  fi
  return 0
}

# classify_path <path> [<kind>] — <kind> is "tree" for a directory (--history
# lists them), empty or "-" for an entry git tracks.
classify_path() {
  local p="$1" kind="${2:-}" base lower ext
  base="${p##*/}"

  case "$base" in SYNTHETIC_*) return 0 ;; esac
  if allowed_path "$p"; then return 0; fi

  case "/$p" in
    */"$LOCAL_DATA_DIR"/*)
      printf 'inside the local data directory %s/ — that directory is never committed\n' "$LOCAL_DATA_DIR"; return 0 ;;
  esac
  case "$p" in
    .ia-engineering/SESSION_STATE.md|SESSION_STATE.md)
      printf 'operational state file — never committed (Templates/SESSION_STATE.md)\n'; return 0 ;;
  esac
  # AGENTS_PER_CLONE is set by agents_rule_init, which the scan loops call for
  # such a path before this; anything but 0 refuses. A tree is a directory,
  # never an entry standing in for one.
  if [ "$kind" != tree ] && agent_path "$p" && [ "${AGENTS_PER_CLONE:-1}" != 0 ]; then
    case "/$p" in
      */.[Cc][Ll][Aa][Uu][Dd][Ee]/[Aa][Gg][Ee][Nn][Tt][Ss]/*.[Mm][Dd])
        printf '%s\n' "an Employee agent of an adopting project — agents are generated in each clone and never committed: each names the framework root of the clone that generated it, wrong in every other clone. Leave them to the .gitignore generate-agents.sh writes in .claude/agents/, which ignores each one by name, and run generate-agents.sh in each clone; a hand-written agent of the project's own takes an anchored rule in the allow file" ;;
      */.[Cc][Ll][Aa][Uu][Dd][Ee]/[Aa][Gg][Ee][Nn][Tt][Ss]/*)
        printf '%s\n' "an entry under .claude/agents/ (a symbolic link, a submodule or another file) — that directory holds the agents generated in each clone and nothing is committed there: what a link points to would be read as agents. Commit none, and run generate-agents.sh in each clone; a file of the project's own there takes an anchored rule in the allow file" ;;
      *)
        printf '%s\n' "an entry where the .claude/ or .claude/agents/ directory should be (a symbolic link, a file or a submodule) — what it points to would be read as the project's agents, which are generated in each clone and never committed. Commit the directory's own files instead, and run generate-agents.sh in each clone" ;;
    esac
    return 0
  fi

  lower="$(printf '%s' "$base" | tr '[:upper:]' '[:lower:]')"

  case "$lower" in
    .env.example|.env.sample|.env.template|.env.dist) return 0 ;;
    .env|.env.*) printf 'environment file — secrets live outside the repository (.env.example holds names only)\n'; return 0 ;;
    id_rsa|id_dsa|id_ecdsa|id_ed25519) printf 'SSH private key\n'; return 0 ;;
  esac

  ext="${lower##*.}"
  [ "$ext" = "$lower" ] && ext=""
  [ -n "$ext" ] || return 0

  case " $DOC_EXTENSIONS " in *" $ext "*)
    printf 'document format (.%s) — real documents belong in %s/; a synthetic fixture carries the SYNTHETIC_ prefix\n' "$ext" "$LOCAL_DATA_DIR"; return 0 ;;
  esac
  case " $DUMP_EXTENSIONS " in *" $ext "*)
    printf 'database dump or mailbox format (.%s)\n' "$ext"; return 0 ;;
  esac
  case " $KEY_EXTENSIONS " in *" $ext "*)
    printf 'key material format (.%s)\n' "$ext"; return 0 ;;
  esac
  case " $TEXT_DATA_EXTENSIONS " in *" $ext "*)
    if grep -qE -- "$EVOCATIVE_NAMES" <<< "$lower"; then
      printf 'text data (.%s) with a name that reads like a real export — rename with SYNTHETIC_ if it is synthetic, move to %s/ if it is not\n' "$ext" "$LOCAL_DATA_DIR"; return 0
    fi ;;
  esac
  return 0
}

# --- Content scan --------------------------------------------------------------
# Reads a unified diff on stdin; prints "path<TAB>lineno<TAB>text" for EVERY
# added line. The matcher and the denominator both read this list, so they
# count the same lines — an empty added line or one whose text begins "++ "
# included.
#
# "+++ " is a path header only between a "diff --" line and its first hunk. An
# added line whose text begins "++ " reads "+++ " in the diff; taking it for a
# header skipped that line and attributed every later line to a path that does
# not exist. The trailing TAB git puts on the header of a path with spaces is
# stripped. A header git quotes ("b/conf\rx.txt") is kept as it is: it holds
# no TAB and no LF, so the record stays one line, and header_path reads the
# name back from it when the line is reported.

added_lines() {
  awk '
    /^diff --/          { inhdr = 1; next }
    inhdr && /^\+\+\+ / { path = substr($0, 5); sub(/^b\//, "", path); sub(/\t$/, "", path); next }
    /^@@ /              { inhdr = 0; split($0, h, /\+/); split(h[2], n, /[, ]/); ln = n[1] - 1; next }
    inhdr               { next }
    /^\\/               { next }
    /^\+/               { ln++; print path "\t" ln "\t" substr($0, 2); next }
    /^[^-]/             { ln++ }
  '
}

# Keeps the added lines whose TEXT matches a secret pattern. The path and the
# line number columns are not matched — a path is judged by classify_path.
# Values are never echoed by the caller.
match_secret_lines() {
  local re_all="" entry
  for entry in "${SECRET_PATTERNS[@]}"; do
    re_all="$re_all|${entry#*|}"
  done
  re_all="${re_all#|}"
  awk -v re="$re_all" '{ t = $0; sub(/^[^\t]*\t[^\t]*\t/, "", t); if (t ~ re) print }'
}

# match_profile_lines — the records that may hold a user-profile path, a cheap
# first pass over every added line; profile_name_found decides. The record's
# path field may match the grep too: that only costs a second look.
#
# The awk drops a record whose every profile directory (a separator, Users,
# home or Documents and Settings, separators) is followed by a placeholder of
# profile_placeholder's list, read in lower case; any other name keeps the
# record. It reads every such directory of the text, a superset of what the
# PROFILE_RE_* shapes match, and ends a name where PROFILE_NAME ends it, so
# it never drops a line profile_name_found would refuse. It exists for speed:
# bash costs a few hundred microseconds a line on Windows, and a pasted CI log
# of 5000 /home/runner paths took 2 s through the bash loop alone, against
# half a second for the whole scan before (CR-474-01). The two lists of words
# are one rule: change both or neither.
match_profile_lines() {
  { grep -a -E '[Uu][Ss][Ee][Rr][Ss][/\\]|[/\\][Hh][Oo][Mm][Ee][/\\]|/Users/|[Ss][Ee][Tt][Tt][Ii][Nn][Gg][Ss][/\\]' || true; } |
    awk '
      BEGIN {
        n = split("user username you me name runner runneradmin ubuntu vscode node public default shared all", w, " ")
        for (i = 1; i <= n; i++) ph[w[i]] = 1
        dir = "[\\\\/](users|home|documents and settings)[\\\\/]+"
        stop = "[\\\\/ \t\r\v\f\"\047`(),;:|=&]"
        ell = "\342\200\246"
      }
      {
        t = $0
        sub(/^[^\t]*\t[^\t]*\t/, "", t)
        rest = tolower(t)
        while ((s = match(rest, dir)) > 0) {
          name = substr(rest, s + RLENGTH)
          rest = substr(rest, s + 1)
          e = match(name, stop)
          if (e > 0) name = substr(name, 1, e - 1)
          if (name == "" || (name in ph) || index(name, ell) == 1) continue
          if (index("<$%{[*.~", substr(name, 1, 1)) > 0) continue
          print
          next
        }
      }'
}

# The shapes of an absolute user-profile path (see WHAT IS FLAGGED). The name
# ends at a separator, a space or a character that delimits a path in text.
# Inside a bracket expression a backslash is itself. DRIVE also reads the
# administrative share of a UNC path (\\host\c$\Users\<name>) and the
# Windows XP profile root (Documents and Settings).
PROFILE_NAME=$'([^\\\\/[:space:]"\'`(),;:|=&]*)'
PROFILE_RE_DRIVE="[A-Za-z](:|\\\$)[\\\\/]+([Uu][Ss][Ee][Rr][Ss]|[Dd][Oo][Cc][Uu][Mm][Ee][Nn][Tt][Ss] [Aa][Nn][Dd] [Ss][Ee][Tt][Tt][Ii][Nn][Gg][Ss])[\\\\/]+$PROFILE_NAME"
PROFILE_RE_MSYS="(^|[^A-Za-z0-9_.~-]|/mnt)/[A-Za-z]/[Uu][Ss][Ee][Rr][Ss]/+$PROFILE_NAME"
PROFILE_RE_UNIX="(^|[^A-Za-z0-9_.~-])(/var)?/(Users|home)/+$PROFILE_NAME"
PROFILE_RE_WSL="[Ww][Ss][Ll](\\\$|\\.[Ll][Oo][Cc][Aa][Ll][Hh][Oo][Ss][Tt])[\\\\/]+[^\\\\/[:space:]]+[\\\\/]+[Hh][Oo][Mm][Ee][\\\\/]+$PROFILE_NAME"

# profile_placeholder <name> — true when <name> is a placeholder rather than
# an account name: the closed allow-list documented in the header. It runs
# once per path found, so it forks nothing: the words are matched in any case
# by bracket patterns, not lowercased by tr (WU-IAENG-474 review, CR-474-01).
profile_placeholder() {
  local n="$1"
  [ -n "$n" ] || return 0
  case "$n" in
    '<'* | '$'* | '%'* | '{'* | '['* | '*'* | '.'* | '~'* | $'\342\200\246'*) return 0 ;;
    [Uu][Ss][Ee][Rr] | [Uu][Ss][Ee][Rr][Nn][Aa][Mm][Ee] | [Yy][Oo][Uu] | [Mm][Ee] | [Nn][Aa][Mm][Ee]) return 0 ;;
    [Rr][Uu][Nn][Nn][Ee][Rr] | [Rr][Uu][Nn][Nn][Ee][Rr][Aa][Dd][Mm][Ii][Nn]) return 0 ;;
    [Uu][Bb][Uu][Nn][Tt][Uu] | [Vv][Ss][Cc][Oo][Dd][Ee] | [Nn][Oo][Dd][Ee]) return 0 ;;
    [Pp][Uu][Bb][Ll][Ii][Cc] | [Dd][Ee][Ff][Aa][Uu][Ll][Tt] | [Ss][Hh][Aa][Rr][Ee][Dd] | [Aa][Ll][Ll]) return 0 ;;
  esac
  return 1
}

# profile_name_found <text> — true when <text> holds at least one user-profile
# path whose name is not a placeholder. Every occurrence on the line is read.
profile_name_found() {
  local re rest m n
  for re in "$PROFILE_RE_DRIVE" "$PROFILE_RE_MSYS" "$PROFILE_RE_UNIX" "$PROFILE_RE_WSL"; do
    rest="$1"
    while [[ $rest =~ $re ]]; do
      m="${BASH_REMATCH[0]}"
      n="${BASH_REMATCH[${#BASH_REMATCH[@]}-1]}"
      profile_placeholder "$n" || return 0
      rest="${rest#*"$m"}"
    done
  done
  return 1
}

count_lines() {
  if [ -n "$1" ]; then printf '%s\n' "$1" | wc -l | tr -d '[:space:]'; else printf 0; fi
}

# MERGE-AUTHORED LINES of every merge commit in $ARG, as "path<TAB>lineno<TAB>text".
#
# `log -p` prints nothing for a merge, so a line typed while resolving a
# conflict, or smuggled into a merge commit, was in no patch at all. The rule
# that names the merge's own lines is the dense combined diff's (--cc): a line
# of the result that is added relative to EVERY parent. A line present in one
# parent was already in a commit of this range (scanned with the ordinary
# patches) or on the excluded side (accepted there), and a resolution that
# copies it is not re-read.
#
# The rule is computed here from per-parent diffs rather than read from
# `log --cc`: git's combined diff ignores --text and prints "Binary files
# differ" for a path marked -diff or binary, or holding a NUL byte — exactly
# the files PT2-02 is about — so a secret resolved into such a file was still
# unscanned. `git diff --text <parent> <merge> -- <path>` honours --text, and
# a result line is identified by its line number, which is the same in every
# parent's diff because the result side is the same file. The paths come from
# `diff-tree --cc --name-only -z`: it names a path only when the result
# differs from every parent (a clean merge, or a resolution that takes one side
# verbatim, names nothing — the all-merge back-merge range stays empty), and
# -z hands the name over unquoted. ":(literal)" keeps a name that starts with
# ":" or contains a glob character from being read as pathspec magic.
#
# Choosing --diff-merges=first-parent instead would re-scan everything a merge
# brought in from the other side, including a whole `develop` merged into a
# feature branch, and could refuse lines the allow file or an earlier review
# already settled. The content allow file applies to these lines exactly as to
# ordinary added lines (same scan_content).
merge_authored_lines() {
  local sha parents p np path
  while IFS= read -r sha; do
    parents="$(git rev-list --parents -n 1 "$sha")"
    parents="${parents#* }"
    np=0
    for p in $parents; do np=$((np + 1)); done
    while IFS= read -r -d '' path; do
      [ -n "$path" ] || continue
      # Merge-authored names are normalised before tabulation: the record is
      # "path TAB line TAB text", so the name goes in as flat shows it (see
      # the record sanitiser), one field on one line, and reaches awk through
      # the environment, which reads no backslash escape where -v would. git
      # is still given the name itself.
      flat "$path"
      for p in $parents; do
        # tr -d '\0': the caller's command substitution would drop these NULs
        # anyway, with bash's "ignored null byte" warning. Deleting them here
        # leaves line numbers and the per-parent comparison unchanged.
        git -c core.quotePath=false diff --text -U0 --no-color --no-ext-diff --no-textconv "$p" "$sha" -- ":(literal)$path" \
          | tr -d '\0' | added_lines
      done | DP_RECORD_PATH="$FLAT" awk -F'\t' -v np="$np" '
          { k = $0; sub(/^[^\t]*\t/, "", k); c[k]++; if (c[k] == np) print ENVIRON["DP_RECORD_PATH"] "\t" k }
        '
    done < <(git -c core.quotePath=false diff-tree --cc --no-commit-id --name-only -z -r "$sha")
  done < <(git rev-list --merges "$ARG")
}

name_of_pattern() {
  local l="$1" entry
  for entry in "${SECRET_PATTERNS[@]}"; do
    if grep -qE -- "${entry#*|}" <<< "$l"; then printf '%s' "${entry%%|*}"; return 0; fi
  done
  printf 'secret'
}

# --- Collect inputs per mode ---------------------------------------------------

FINDINGS=0
PATHS_SCANNED=0
LINES_SCANNED=0

# The path and the line number are printed as flat shows them (see the record
# sanitiser above); the reason and the pattern's name are the scanner's own.
report_path() { flat "$1"; FINDINGS=$((FINDINGS + 1)); printf 'data-policy: REFUSED  %s\n    %s\n' "$FLAT" "$2" >&2; }
report_line() {
  local shown
  flat "$1"; shown="$FLAT"; flat "$2"
  FINDINGS=$((FINDINGS + 1))
  printf 'data-policy: REFUSED  %s:%s\n    added line matches secret pattern <%s> — revoke it first, then remove it\n' "$shown" "$FLAT" "$3" >&2
}
# The account name is never printed, as a secret's value is not.
report_profile() {
  local shown
  flat "$1"; shown="$FLAT"; flat "$2"
  FINDINGS=$((FINDINGS + 1))
  # The advice's $USER is the placeholder's own spelling, passed escaped so
  # it is printed as is and no single-quoted format holds an unexpanded $.
  printf 'data-policy: REFUSED  %s:%s\n    added line holds an absolute user-profile path <user-profile-path> — write it relative to the repository, or with a placeholder (<you>, %s, %%USERNAME%%)\n' "$shown" "$FLAT" "\$USER" >&2
}

scan_paths_nul() {
  local p reason
  while IFS= read -r -d '' p; do
    [ -n "$p" ] || continue
    PATHS_SCANNED=$((PATHS_SCANNED + 1))
    agent_path "$p" && agents_rule_init
    reason="$(classify_path "$p")"
    [ -z "$reason" ] || report_path "$p" "$reason"
  done
}

# scan_paths_kinds_nul — reads NUL-terminated "<kind> TAB <path>" records,
# <kind> "tree" or "-". The kind ends at the FIRST tab: a path may hold one.
scan_paths_kinds_nul() {
  local r kind p reason
  while IFS= read -r -d '' r || [ -n "$r" ]; do
    kind="${r%%$'\t'*}"
    p="${r#*$'\t'}"
    [ "$p" != "$r" ] || continue
    [ -n "$p" ] || continue
    PATHS_SCANNED=$((PATHS_SCANNED + 1))
    agent_path "$p" && agents_rule_init
    reason="$(classify_path "$p" "$kind")"
    [ -z "$reason" ] || report_path "$p" "$reason"
  done
}

# header_path <path> — sets HEADER_PATH to the file's own name, read back from
# <path> as added_lines takes it from a "+++ " header (#484). Git quotes a
# name in a header when it holds a control character, a double quote or a
# backslash (core.quotePath=false leaves every other byte as it is), and its
# b/ prefix goes inside the quotes: "b/conf\rx.txt". The escapes are C's \a
# \b \t \n \v \f \r \" \\ and an octal one of exactly three digits, so \0015
# is the byte 0x01, then a 5. Every backslash inside the quotes begins an
# escape, a backslash of the name itself being written \\. An unquoted header
# path is already the name: added_lines removed its b/. The prefix is b/
# whatever the user's configuration, because both diffs below pin it.
#
# One diff per staged path, each named from diff --name-only -z, would read
# no header, and was rejected. Git for Windows reads a backslash in a
# pathspec as a directory separator, so the diff of a file whose name holds
# one would be empty there and its secret never scanned; a pathspec also
# hides a rename's old side, so a renamed file would be scanned whole; and it
# costs one git process per path, at every commit. The one diff scans every
# file as before, and only a finding's path is read back.
header_path() {
  local q="$1" name="" lit c
  case "$q" in
    \"*\") q="${q:1:${#q}-2}" ;;
    *) HEADER_PATH="$q"; return 0 ;;
  esac
  while [ -n "$q" ]; do
    lit="${q%%\\*}"
    name+="$lit"
    q="${q:${#lit}}"
    [ -n "$q" ] || break
    case "${q:1:1}" in
      [0-7]) printf -v c '%b' "\\0${q:1:3}"; name+="$c"; q="${q:4}"; continue ;;
      a) c=$'\a' ;;
      b) c=$'\b' ;;
      t) c=$'\t' ;;
      n) c=$'\n' ;;
      v) c=$'\v' ;;
      f) c=$'\f' ;;
      r) c=$'\r' ;;
      *) c="${q:1:1}" ;;
    esac
    name+="$c"
    q="${q:2}"
  done
  HEADER_PATH="${name#b/}"
}

# scan_content [header] — reads "path TAB line TAB text" records and reports
# the lines that no content rule allows. "header": each path is as
# added_lines took it from a diff header, and the name is read back from it
# (header_path) before it is reported. Without it, each path is already the
# name, as merge_authored_lines writes it, and a name that begins and ends
# with a double quote is the name.
scan_content() {
  local from="${1:-}" path ln text
  while IFS=$'\t' read -r path ln text; do
    allowed_content "$text" && continue
    if [ "$from" = header ]; then header_path "$path"; path="$HEADER_PATH"; fi
    report_line "$path" "$ln" "$(name_of_pattern "$text")"
  done
}

# scan_profile [header] — scan_content's twin for user-profile paths
# (WU-IAENG-474): the same records, the same content rules, one finding per
# line however many such paths it holds.
scan_profile() {
  local from="${1:-}" path ln text
  while IFS=$'\t' read -r path ln text; do
    profile_name_found "$text" || continue
    allowed_content "$text" && continue
    if [ "$from" = header ]; then header_path "$path"; path="$HEADER_PATH"; fi
    report_profile "$path" "$ln"
  done
}

case "$MODE" in
  staged)
    # T (type change): a symlink replaced by a regular file holding a secret
    # is a staged change like any other; ACMR alone listed no path for it.
    scan_paths_nul < <(git -c core.quotePath=false diff --cached --name-only --diff-filter=ACMRT -z)
    # --text: see the history branch below. A file git classifies as binary
    # (a NUL byte, or -diff / binary in .gitattributes) prints "Binary files
    # differ" and no lines, so a secret added to it would never be scanned.
    # tr -d '\0': a command substitution drops NUL bytes anyway and bash warns
    # "ignored null byte in input" each time it does. Deleting them first is the
    # same text with no warning. The pipeline's exit status is not checked
    # here, with or without tr, so this changes nothing about how a git
    # failure is handled.
    # --src-prefix and --dst-prefix: the header's prefix is a/ and b/ whatever
    # the user's diff.noprefix, diff.mnemonicPrefix (i/ for the index) or
    # diff.dstPrefix says, so the b/ added_lines and header_path remove is
    # always the prefix, never a directory of the path's own.
    DIFF="$(git -c core.quotePath=false diff --cached --text -U0 --no-color --no-ext-diff --no-textconv --src-prefix=a/ --dst-prefix=b/ --diff-filter=ACMRT | tr -d '\0')"
    ADDED_LINES="$(printf '%s\n' "$DIFF" | added_lines)"
    scan_content header < <(printf '%s\n' "$ADDED_LINES" | match_secret_lines)
    scan_profile header < <(printf '%s\n' "$ADDED_LINES" | match_profile_lines)
    LINES_SCANNED="$(count_lines "$ADDED_LINES")"
    ;;
  tree)
    git rev-parse --verify --quiet "$ARG^{tree}" >/dev/null || die "cannot resolve tree '$ARG'"
    scan_paths_nul < <(git -c core.quotePath=false ls-tree -r -z --name-only "$ARG")
    ;;
  history)
    # rev-list --objects lists "sha path" for every blob and tree reachable in
    # the range and not from its excluded side — so a file added in commit 3
    # and deleted in commit 4 is still listed. Commits have no path field and
    # are dropped by the NF test. Its paths are newline-separated: rev-list's
    # own -z exists only in a recent git, and this scanner runs on the git a
    # project has. A newline inside a filename splits that line there; the
    # same path is also named by the commits' diffs below, read NUL-delimited,
    # and judged whole.
    git rev-list --objects "$ARG" >/dev/null 2>&1 || die "cannot resolve range '$ARG'"

    # TWO SOURCES, UNIONED, because neither alone is complete.
    #
    # `rev-list --objects` enumerates each OBJECT once. A blob already
    # reachable from the excluded side is never listed, so its path is never
    # classified — and an empty file hits this every time, because the empty
    # blob almost always already exists. Demonstrated: `.env` added empty and
    # deleted again inside a two-commit range scanned 0 paths and reported
    # clean. That is the exact scenario this mode exists for.
    #
    # `log --name-only --diff-filter=ACMR` enumerates each PATH touched by
    # each commit, regardless of whether its blob is new, which covers that
    # gap. It is unioned with the object walk rather than replacing it, so a
    # path reachable as an object but not named by any diff in the range is
    # still classified. -z: the paths are read NUL-delimited, as --staged and
    # --tree read theirs, so each is judged as itself whatever bytes its name
    # holds (WU-IAENG-442).
    #
    # `--cc` (PT2-01): without it `log --name-only` prints nothing for a merge
    # commit, so a path the MERGE ITSELF added (`git merge --no-commit`, then
    # `git add .env`) was named by no diff — and when its blob already existed
    # on the excluded side (an empty .env always does, once any empty file
    # has) the object walk missed it too. The combined diff names only paths
    # whose merge result differs from EVERY parent: a clean merge, or a
    # resolution that takes one side verbatim, names nothing, so the all-merge
    # back-merge range below still enumerates zero paths. T: a type change
    # (symlink to regular file) is a path introduced like any other.
    #
    # Each path travels with its kind: "tree" for a directory the object walk
    # lists, "-" for every other entry (log --name-only names files only). The
    # object's type is read by one cat-file --batch-check over the walk. The
    # agents rule judges entries, never directories: the .claude tree of a
    # range that edits .claude/settings.json is a directory, while a link
    # committed as .claude is an entry (Code Reviewer, PR #467). A path that
    # is a directory in one commit and an entry in another is listed under
    # both kinds, so both are judged.
    #
    # Every record is "<kind> TAB <path>" and NUL-terminated, from both
    # sources, so one sort -z -u unions them: the object walk's lines are
    # turned into records by tr, the commits' paths by the read loop.
    scan_paths_kinds_nul < <(
      {
        git -c core.quotePath=false log -z --cc --format= --name-only --diff-filter=ACMRT "$ARG" \
          | while IFS= read -r -d '' p; do [ -z "$p" ] || printf -- '-\t%s\0' "$p"; done
        git -c core.quotePath=false rev-list --objects "$ARG" \
          | awk 'NF > 1' \
          | git cat-file --batch-check='%(objecttype) %(rest)' \
          | awk '{ t = $1; sub(/^[^ ]+ /, ""); print (t == "tree" ? "tree" : "-") "\t" $0 }' \
          | tr '\n' '\0'
      } | sort -z -u
    )
    # --text (PT2-02): a path marked -diff or binary in .gitattributes, or a
    # file with a NUL byte, otherwise prints "Binary files differ" and no
    # lines; the secret added to it would never reach the matcher. The added
    # lines are scanned as text whatever git thinks of the file. A genuinely
    # binary file then yields garbage "lines", which only matter if they match
    # a secret shape — the same trade the suppression check makes.
    # --no-textconv and --no-ext-diff stay: a configured converter or external
    # driver must not rewrite the bytes being scanned.
    # tr -d '\0': same as the staged branch — no "ignored null byte" warning.
    # The prefixes are pinned, and a finding's path read back from the
    # header, as in the staged branch.
    DIFF="$(git -c core.quotePath=false log -p --text -U0 --no-color --no-ext-diff --no-textconv --src-prefix=a/ --dst-prefix=b/ --format= "$ARG" | tr -d '\0')"
    ADDED_LINES="$(printf '%s\n' "$DIFF" | added_lines)"
    scan_content header < <(printf '%s\n' "$ADDED_LINES" | match_secret_lines)
    scan_profile header < <(printf '%s\n' "$ADDED_LINES" | match_profile_lines)

    # MERGE-AUTHORED CONTENT (PT2-01): see merge_authored_lines. Its lines are
    # part of the reported denominator.
    MERGE_LINES="$(merge_authored_lines)"
    scan_content < <(printf '%s\n' "$MERGE_LINES" | match_secret_lines)
    scan_profile < <(printf '%s\n' "$MERGE_LINES" | match_profile_lines)
    LINES_SCANNED=$(( $(count_lines "$ADDED_LINES") + $(count_lines "$MERGE_LINES") ))
    ;;
esac

# --- Verdict -----------------------------------------------------------------

# A ZERO-PATH SCAN OVER A NON-EMPTY RANGE IS A FAILURE, not a clean result.
# The Check Convention's third rule — a check that iterates a set reports its
# denominator — is only worth anything if a denominator of zero is treated as
# the absence of evidence it is. This scan printed "scanned 0 path(s)" and
# "clean" over a two-commit range while the defect above hid a staged `.env`.
#
# WITH ONE EXCEPTION, ESTABLISHED THE SAME WAY THE RULE WAS. A range whose
# commits are ALL merges introduces no objects and touches no paths, by
# construction: every blob in it is already reachable from the excluded side,
# which is what makes it a merge rather than a change. Workflows/RELEASE.md
# Step 8 carries `main` back into `develop` through exactly such a range, and
# in the normal case that is the only kind of Pull Request that produces one.
# Refusing it made this required check unsatisfiable for the back-merge, which
# in turn made the NEXT release unmergeable once `main` required branches to
# be up to date — found on v0.0.12, alongside the same defect in PR Size.
#
# The exception is a named allow-list of one shape, not a fall-through: a
# range holding even one non-merge commit and still enumerating no paths is
# the original defect and still fails. Nothing is waved through on the
# strength of its own emptiness.
if [ "$MODE" = history ] && [ "$PATHS_SCANNED" -eq 0 ]; then
  COMMITS="$(git rev-list --count "$ARG" 2>/dev/null || echo 0)"
  NONMERGE="$(git rev-list --count --no-merges "$ARG" 2>/dev/null || echo 0)"
  if [ "${COMMITS:-0}" -gt 0 ] && [ "${NONMERGE:-0}" -eq 0 ]; then
    printf 'data-policy: mode=history scanned 0 path(s) over %s commit(s), every one a merge — a back-merge introduces no objects, so there is nothing to scan.\n' "$COMMITS"
  elif [ "${COMMITS:-0}" -gt 0 ]; then
    printf 'data-policy: mode=history scanned 0 path(s) over %s commit(s), %s of them not merges — the path enumeration produced nothing for a range that is not empty.\n' "$COMMITS" "$NONMERGE" >&2
    printf '  This is reported rather than passed: a scan that examined nothing has established nothing.\n' >&2
    exit 2
  fi
fi

printf 'data-policy: mode=%s scanned %s path(s), %s added line(s), allow-file=%s (%s path rule(s), %s content rule(s))\n' \
  "$MODE" "$PATHS_SCANNED" "$LINES_SCANNED" \
  "$([ -f "$ALLOW_FILE" ] && printf '%s' "$ALLOW_FILE" || printf 'none')" \
  "${#PATH_ALLOW[@]}" "${#CONTENT_ALLOW[@]}"

if [ "$FINDINGS" -gt 0 ]; then
  {
    printf 'data-policy: %s finding(s). Standards/DATA_PROTECTION_STANDARD.md governs.\n' "$FINDINGS"
    printf '  Real data      -> git rm --cached <path>; move it to %s/ (gitignored)\n' "$LOCAL_DATA_DIR"
    printf '  Synthetic      -> rename so the basename starts with SYNTHETIC_\n'
    printf '  Legitimate     -> add an anchored regex to %s and commit that file\n' "$ALLOW_FILE"
    printf '  Secret         -> REVOKE it before anything else; then remove it\n'
    printf '  Personal path  -> make it relative to the repository, or a placeholder (<you>, %s)\n' "\$USER"
    printf '  Never          -> git commit --no-verify: it disarms every other hook too\n'
  } >&2
  exit 1
fi

printf 'data-policy: clean\n'
exit 0

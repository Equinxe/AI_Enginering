#!/usr/bin/env bash
# IA Engineering — Claude Code PreToolUse hook (matcher: Bash)
#
# Mechanically enforces Standards/GIT_STANDARD.md, Escape Hatches: refuses a
# shell command that would make a control stop applying with nothing recording
# that it did. The table in that Standard is the source; this file is its
# executable form.
#
# WHAT IS STRIPPED BEFORE MATCHING: single-quoted strings, double-quoted
# strings, and heredoc bodies. A commit message that *mentions* --no-verify
# (this framework's own Standards do) is not a use of it; matching the raw
# command text blocked exactly such commits in a sibling kit's first version.
#
# WHAT IS NOT HERE: --force-with-lease is treated as --force. The Risk Standard
# classifies force-pushing a protected branch as Critical even with the lease,
# and this hook cannot see which branch a bare `git push -f` targets — so it
# refuses all of them and the human runs the sanctioned one (the data-purge
# protocol) by hand.
#
# WHAT A CALL COSTS (WU-IAENG-431, issue #385). This hook runs on every Bash
# call, and on Windows every process it starts is the latency under parallel
# agents (Governance/BLOCKING_HOOK_LATENCY_MEASUREMENT.md). It started 84 per
# call: one grep for each rule. The rules are now matched by bash itself. A
# call starts lib.sh's cat and one jq; the lexer's awk when the command holds
# one of the ten bytes the lexer rewrites (a command without them skips it); a
# second awk, the lexer in KEEPQ mode, for a gh pr|issue edit|create with a
# label flag, a gh alias set|import, a gh label edit|create in a command that
# holds a $ or a backtick, or a gh api write in a command that names a label,
# as written or as the lexer reads it, or holds a $ or a backtick
# (WU-IAENG-450), a GraphQL query with $variables included; one tr for each of
# those texts that holds a byte above 0x7F (non-ASCII input is mapped once, in
# linear time); and one grep -o, the only process a rule starts, for a command that names
# commit.gpgsign in a git -c or --config-env option. jq, the awks, tr and
# grep -o read their text from a pipe, never a here-string, so each adds the
# bash that runs printf (split_into, below). A carriage return is removed before matching,
# as bash removes it before running. The rule patterns are unchanged; only
# the engine that runs them moved. tests/run.sh counts what a call starts.

# This hook's own directory, never the working directory (issue #344). It is
# taken from $0 when $0 holds a / or \, because the environment cannot set $0.
# A bare $0 means bash found the hook through PATH or in the working
# directory, where dirname "$0" would name the working directory; then
# BASH_SOURCE[0], the path bash found, is used. BASH_SOURCE is not taken first
# because bash 5.3 imports it from the environment (SEC-IAENG-400-01). Both
# separators count, as Git Bash's dirname reads both. Every file this hook
# loads comes from here.
HOOKS_DIR="$0"
case "$HOOKS_DIR" in */*|*\\*) ;; *) HOOKS_DIR="${BASH_SOURCE[0]}" ;; esac
case "$HOOKS_DIR" in
  */*|*\\*) HOOKS_DIR="${HOOKS_DIR%[/\\]*}" ;;
  *) HOOKS_DIR=. ;;
esac
# shellcheck source=lib.sh
. "$HOOKS_DIR/lib.sh"

# ONE jq FOR BOTH FIELDS. iaeng_field starts a jq per field. Here one jq prints
# a first line, `other` when the tool name is a string that is neither empty
# nor Bash (the call is another tool's, not this hook's) and `bash` otherwise,
# then the command exactly as `iaeng_field '.tool_input.command'` prints it.
# The command is everything after that first line; the $(...) drops a NUL and
# the trailing newlines, as it did around iaeng_field. A payload jq cannot read,
# or whose first value is not an object, prints nothing: no command, refused
# below. A stream of several values is judged as if its commands were one
# (each value adds a line), which can only refuse more. Without jq, lib.sh's
# fallback reads each field, as before.
#
# jq built for Windows writes its output in text mode: every line break it
# prints is CR LF, the ones inside the command included, and Git Bash's $(...)
# drops only the last pair. So the first line may end in a CR, which is
# removed before it is compared.
if iaeng_have_jq; then
  PAYLOAD="$(printf '%s\n' "$IAENG_INPUT" | jq -r 'if (.tool_name | type) == "string" and .tool_name != "" and .tool_name != "Bash" then "other" else "bash" end, (.tool_input.command // empty)' 2>/dev/null)"
  PAYLOAD_TOOL="${PAYLOAD%%$'\n'*}"
  [ "${PAYLOAD_TOOL%$'\r'}" = other ] && exit 0
  case "$PAYLOAD" in *$'\n'*) CMD="${PAYLOAD#*$'\n'}" ;; *) CMD="" ;; esac
else
  TOOL="$(iaeng_field '.tool_name')"
  [ -z "$TOOL" ] || [ "$TOOL" = "Bash" ] || exit 0
  CMD="$(iaeng_field '.tool_input.command')"
fi
# A CARRIAGE RETURN IS REMOVED BEFORE MATCHING, as bash removes it before
# running: Git Bash drops every raw CR when it parses a command line
# (SEC-IAENG-431-01). Every CR goes, wherever it stands, so the lexer and the
# rules read the command bash runs. The CRs jq on Windows writes before each
# line break go with them.
CMD="${CMD//$'\r'/}"
if [ -z "$CMD" ]; then
  # An empty command is either a malformed payload or an input this helper
  # could not read. Neither is a reason to allow.
  iaeng_block "cannot read tool_input.command from the hook payload (is jq installed?)" \
    "Adapters/ai-runtimes/claude-code/hooks/README.md — the hook fails closed rather than allowing what it could not inspect."
fi

# --- Strip quoted strings and heredoc bodies ----------------------------------
# strip-quotes.awk is a small shell lexer, not a regex pass: it walks the text
# once, tracking outside / single-quoted / double-quoted / heredoc-body, and
# prints only what the shell would parse as words. Two earlier regex versions
# were defeated by real commands from this repository's own history (see the
# awk file's header and Governance/TROUBLESHOOTING.md, entry R). It is a
# separate file so that no shell quoting applies to the program itself. Only
# text OUTSIDE quotes and heredoc bodies reaches the rules below.
LEXER="$HOOKS_DIR/strip-quotes.awk"
if [ ! -f "$LEXER" ]; then
  iaeng_block "strip-quotes.awk is missing next to this hook — cannot separate quoted text from commands" \
    "Adapters/ai-runtimes/claude-code/hooks/README.md — the hook fails closed rather than matching raw text, which blocks every command that merely mentions a forbidden flag."
fi
#
# THE LEXER IS SKIPPED ONLY WHERE IT WOULD CHANGE NOTHING (WU-IAENG-431). The
# lexer rewrites a command only at ten bytes: a backslash, a `$`, a backtick,
# either quote, a `<` (a heredoc), a `{` (brace expansion), and the three
# control characters it uses itself — \001 (its record separator), \002 and
# \003 (its marks for a literal brace, printed back as { and }). Every other
# byte that can reach it, it copies to its output as it found it. (A carriage
# return cannot reach it: it is removed above. gawk built for Windows would
# turn CR LF into LF.) So a command with none of those ten bytes lexes to
# itself, and STRIPPED is the command. Most plain commands are of that kind
# (`git status`, `ls -la x`, a `cd ... && git log`), and they skip the awk.
# Every other command goes through the lexer, as before. tests/run.sh holds a
# command with each of the ten, which must start the lexer, and a case for
# each that can change a verdict, refused only because the lexer ran; and a
# property check lexes every other byte value and requires the output to
# equal the input, so a lexer that starts rewriting one fails it too.
#
# AN awk THAT FAILS IS A COMMAND NOT READ (SEC-IAENG-431-04). run_lexer NAME
# KEEPQ sets NAME to the lexer's output for the command, in KEEPQ mode when
# KEEPQ is 1. A command that is only quoted text with spaces, such as a lone
# quoted path, lexes to nothing but a line break, matches no rule, and is
# allowed, as on develop; $(...) would make that output look like none at
# all. So the lexer is asked for an end mark (MARK), which it prints once,
# after everything else: a non-zero exit, or an output without the mark,
# refuses the call, since an emptied command would match no rule. The mark
# and the line break the hook added are removed after.
#
# The lexer prints a BEL before the end mark when its third reading found a
# substitution inside another (strip-quotes.awk, note_nested), and the hook
# sets LEX_NESTED; the core.hooksPath rule then removes no read from a command
# (hookspath_rest). A BEL of the command's own at the end of the output (a
# quote left open drops the line break the hook added) reads as the mark too,
# which can only withhold that removal, never grant it. KEEPQ mode makes no
# third reading and is not asked.
#
# Mode 2 is mode 0 with DROPMARK set: each quoted region the readings drop
# leaves \016 (strip-quotes.awk, dropped). Only the core.hooksPath rule reads
# it (the marked view).
#
# Mode 3 is mode 0 with NOV3 set: the first two readings only, with no
# substitution read as empty (WU-IAENG-488). Only the rm rule reads it, to
# choose its reason (rm_root_by_sub_only).
LEX_NESTED=0
run_lexer() {
  local _lx _kq=()
  [ "$2" = 1 ] && _kq=(-v KEEPQ=1)
  [ "$2" = 1 ] || _kq=(-v NESTMARK=$'\a')
  if [ "$2" = 2 ]; then _kq+=(-v DROPMARK=$'\016'); fi
  if [ "$2" = 3 ]; then _kq+=(-v NOV3=1); fi
  _lx="$(printf '%s\n' "$CMD" | awk ${_kq[@]+"${_kq[@]}"} -v MARK=. -f "$LEXER")" || _lx=""
  case "$_lx" in
    *.) _lx="${_lx%.}" ;;
    *) iaeng_block "the lexer (awk) failed or printed nothing for this command, so it could not be read" \
         "Adapters/ai-runtimes/claude-code/hooks/README.md — unread input is refused rather than allowed. Check that awk runs in this shell." ;;
  esac
  if [ "$2" != 1 ]; then
    case "$_lx" in
      *$'\a') _lx="${_lx%$'\a'}"; LEX_NESTED=1 ;;
    esac
  fi
  printf -v "$1" '%s' "${_lx%$'\n'}"
}
case "$CMD" in
  *[\\\$\`\'\"\<\{$'\001\002\003']*) run_lexer STRIPPED 0 ;;
  *) STRIPPED="$CMD" ;;
esac

# The lexer emits this marker instead of a partial result when it reaches one
# of its expansion bounds. A bound that silently truncates is a bound an
# attacker clears by typing one more comma — measured: eight alternatives
# blocked and nine were allowed, while the shell produced the flag in both.
# Reaching a bound means the command was not fully read, and unread input is
# refused, which is the contract every other path in these hooks follows.
case "$STRIPPED" in
  *__IAENG_LEXER_LIMIT__*)
    iaeng_block "this command expands to more alternatives than the hook will enumerate, so it could not be read in full" \
      "Adapters/ai-runtimes/claude-code/hooks/README.md — unread input is refused rather than allowed. Write the command without the brace expansion."
    ;;
esac

# --- Matching in bash ------------------------------------------------------------
# Every rule below was `grep -qE PATTERN <<< "$TEXT"`: true when the pattern
# matches at least one LINE of the text. rx_any keeps that meaning with bash's
# own matcher, [[ =~ ]], which is POSIX extended regular expressions as grep
# -E is: the text is split into its lines once, and each line is tested alone,
# so ^ and $ still anchor at line ends and no match runs across a line break.
# Empty lines are not tested: every pattern here names literal text, so none
# matches an empty line. Case is folded for check_key with nocasematch, which
# applies to =~, and is restored before rx_any returns.
#
# No carriage return reaches the rules: every one is removed from the command
# before the lexer, as bash removes it before running (above).
#
# A PATTERN BASH CANNOT COMPILE IS A REFUSAL. grep returned 2 for a pattern it
# could not compile, and `grep -q` in an `if` read that as "no match", so a
# rule could switch itself off silently. Here a status other than 0 or 1 from
# [[ =~ ]] refuses the call: a rule that cannot run has not said the command
# is safe.
#
# split_into SEPARATORS TEXT sets the array SPLIT to the pieces of TEXT
# between SEPARATORS, by the shell's word splitting, which is the splitting
# `read -a` did: empty pieces between two newlines are dropped, and no piece is
# expanded as a file name. The caller copies SPLIT into its own array.
#
# NO TEXT IS PASSED THROUGH A HERE-STRING. On Git for Windows, a here-string
# of 65,536 to 65,663 bytes never finishes, so a command of that size held
# the call until the guard's timeout. The hook splits its texts in the shell,
# and hands them to jq, awk, tr and grep through a pipe from printf, which
# finishes at every size (Governance/BLOCKING_HOOK_LATENCY_MEASUREMENT.md).
# Each of the four reads its whole input, so pipefail cannot read an early
# exit of the reader as a failure, as it did for `printf | grep -q` (check,
# below); a reader that does fail is refused where it is called.
SPLIT=()
split_into() {
  local IFS="$1" _w _noglob=0
  case "$-" in *f*) _noglob=1 ;; esac
  SPLIT=()
  set -f
  for _w in $2; do SPLIT+=("$_w"); done
  [ "$_noglob" -eq 1 ] || set +f
  return 0
}

# rx_any FOLD ERE LINE... — true when ERE matches one of the LINEs. FOLD is 1
# to ignore case (grep -i), 0 otherwise.
#
# Every text rx_any reads has been through ascii_map first (below).
rx_any() {
  local fold="$1" re="$2" line rc
  shift 2
  [ "$fold" -eq 1 ] && shopt -s nocasematch
  for line in "$@"; do
    [[ $line =~ $re ]]
    rc=$?
    if [ "$rc" -eq 0 ]; then shopt -u nocasematch; return 0; fi
    if [ "$rc" -ne 1 ]; then
      shopt -u nocasematch
      iaeng_block "a rule's pattern does not compile in this shell, so the command could not be checked" \
        "Adapters/ai-runtimes/claude-code/hooks/README.md — a rule that cannot run has not said the command is safe. Report the bash version with this message."
    fi
  done
  shopt -u nocasematch
  return 1
}

# THE RULE CLASSES MATCH THE SAME BYTES AS GREP DID (SEC-IAENG-431-02), AND
# NON-ASCII INPUT IS MAPPED ONCE, IN LINEAR TIME (SEC-IAENG-431-03). Under
# LC_ALL=C, grep puts no byte from 0x80 to 0xFF in any class. bash's matcher
# on Git for Windows puts some of them in [[:space:]] and [[:alnum:]]. So
# ascii_map replaces each such byte, in the variable it is named, by \006: a
# byte no pattern names and no class holds, as no class held the byte under
# grep. It runs once per text, before the text is split, in one pass of tr;
# a text with no such byte is left as it is and starts no process. The texts
# the rules read are the lexed command (its lines, its segments and the
# grep -o tokens all come from it), the KEEPQ view, and the raw lines of
# check_raw. tests/run.sh compares this function, followed by rx_any, with
# grep on every byte value, for every class the rules use, and times a
# 256 KB line of non-ASCII text.
#
# A tr THAT FAILS IS A TEXT NOT READ (SEC-IAENG-431-04). tr maps byte for
# byte, so its output has the length of its input. A non-zero exit, or an
# output of another length (none at all included), refuses the call: an
# emptied text would match no rule.
ascii_map() {
  local _am _in="${!1}"
  case "$_in" in
    *[![:ascii:]]*)
      _am="$(printf '%s\n' "$_in" | LC_ALL=C tr '\200-\377' '\006' && printf x)"
      case "$_am" in
        *$'\n'x) _am="${_am%$'\n'x}" ;;
        *) _am="" ;;
      esac
      if [ "${#_am}" -ne "${#_in}" ]; then
        iaeng_block "the byte mapping (tr) failed, so the command could not be read" \
          "Adapters/ai-runtimes/claude-code/hooks/README.md — unread input is refused rather than allowed. Check that tr runs in this shell."
      fi
      printf -v "$1" '%s' "$_am"
      ;;
  esac
}

ascii_map STRIPPED
split_into $'\n' "$STRIPPED"
STRIPPED_LINES=(${SPLIT[@]+"${SPLIT[@]}"})

# --- Segments, and their cap (SEC-IAENG-410-01) ----------------------------------
# Two rules below judge the command one pipeline segment at a time: the
# stripped text split on `;`, `&`, `|` and line breaks. SEGS holds those
# segments, split once. `&&` leaves an empty segment between its two
# characters, which no rule matches. A quoted or escaped `;`, `&` or `|` does
# not end a command, so the lexer's third reading prints it as \005, and a
# substitution's own `;` is not in that reading: `git -C "a;b" config …` and
# `git -C "$(true; true)" config …` stay one segment there (WU-IAENG-450).
#
# A COMMAND WITH MORE THAN MAX_SEGMENTS SEGMENTS IS REFUSED. The per-segment
# work grows with the count, and a call that runs past the guard's 120 s
# timeout is refused with no reason given, or, on a Claude Code older than
# 2.1.295, allowed (Governance/BLOCKING_HOOK_LATENCY_MEASUREMENT.md). This cap
# bounds the number of segments, on every version; it does not bound time. A
# long line is bounded by the rest being linear in its length (non-ASCII
# input is mapped once, above), and tests/run.sh requires a 256 KB line to be
# judged within 30 s; past the guard's timeout, the version decides, as just
# said. 2,000 is four times the most segments seen in 4,504 real commands of
# this repository (463, where a brace expansion multiplied a 1,235-character
# command; the 99.9th percentile is 137, the median 5). The count is taken
# after the lexer, so brace alternatives count, and so do the lexer's second
# and third readings of a command, when it prints them (WU-IAENG-440,
# WU-IAENG-450). At the cap, the heaviest command measured on 24 November 2026,
# on a loaded Windows machine, was 1,999 `gh api` label writes: 6.8 s of CPU,
# 9.9 s of wall time. 666 git segments read three times, each with a quoted
# value and a substitution, took 0.3 s of CPU, once the lexer found the word
# before a quote without splitting all the text before it (strip-quotes.awk,
# last_word). The large inputs timed when the cap was set are in that
# Governance document.
MAX_SEGMENTS=2000
split_into $';&|\n' "$STRIPPED"
SEGS=(${SPLIT[@]+"${SPLIT[@]}"})
if [ "${#SEGS[@]}" -gt "$MAX_SEGMENTS" ]; then
  iaeng_block "this command has more than $MAX_SEGMENTS pipeline segments after expansion, more than the hook will read" \
    "Adapters/ai-runtimes/claude-code/hooks/README.md — unread input is refused rather than allowed. Split the command, or write it to a script file and run that."
fi

# --- Rules: pattern → reason ----------------------------------------------------
# Each is matched against the stripped command. [^|;&]* keeps a match inside one
# pipeline segment so `git push origin x && echo -f` is not misread.
#
# G  matches `git` plus any GLOBAL options before the subcommand — `git -C dir
#    push`, `git -c key=value commit`. Without this, prefixing a global option
#    walked straight past every rule below; `git -C . push --force` was allowed
#    until this was added.
# S  one whitespace character.
# E  what may END a flag: whitespace, a command separator, or end of text.
#    `git push --force;` was allowed while this was whitespace-or-end alone.
# WIDENED under Purple exercise #112, PT-05: the previous G recognised only
# -C, -c, --git-dir=, --work-tree=, --no-pager and -P as global options, so
# any OTHER real git global option prefixing the subcommand — --no-replace-
# objects, --literal-pathspecs, -p (the short spelling of --paginate),
# --no-optional-locks, the space form of --git-dir, --namespace=,
# --config-env= — walked straight past every rule below, exactly as a bare
# `-C` once did. `--[a-z][a-z-]*` covers every no-argument long option by
# shape rather than by name, so a future git release's global option needs no
# hook change; `-[pP]` covers -p/-P (paginate); the explicit alternation
# covers the options that take a value, in both `=value` and `SPACE value`
# form. Verified not to over-match: `git --version` has nothing after the
# option for G's own mandatory trailing whitespace to consume, so it never
# satisfies `${G}<subcommand>` for any rule; `git -p add` reads as `git
# --paginate add` (the -p consumed as global, not as add's -p/--patch
# argument), which is correctly NOT the interactive-add rule below, because
# that rule's own -p match sits strictly after the subcommand.
#
# AN OPTION'S VALUE MAY BE ABSENT FROM THE STRIPPED TEXT, since the lexer
# drops quoted text (strip-quotes.awk). G accepts -C and -c without a value,
# and an `=` with nothing after it, so a git global option with an
# empty-looking value no longer hides the subcommand. This only over-matches:
# G still accepts every form it did.
#
# GX, DEVELOP'S G, IS FOR THE EXEMPTIONS (SEC-IAENG-431-05). A rule that
# refuses may over-match; an exemption that allows may not. So the read
# exemptions (the core.hooksPath reads; the stash rule earns no exemption since
# WU-IAENG-440, see there) read the global
# options with GX, where -C, -c and the `=` form of the long options below
# require a value: -C and -c take the next word, and `=` takes what follows
# it, so that word is never read as the subcommand that earns the
# exemption. The space form of those long options is read either way, as on
# develop: the generic --[a-z][a-z-]* alternative may read the option alone.
#
# A QUOTED VALUE THAT HOLDS A SPACE IS A VALUE (WU-IAENG-450, #477). The lexer
# drops a quoted region with whitespace, which left `-C` with no value, so GX
# took the subcommand for it and `git -C "/c/Program Files/r" config --get
# core.hooksPath` was refused. After an option that takes a value, the lexer
# now leaves \005 where such a region was (a value context, strip-quotes.awk),
# and GX reads it as the value. A region that holds only whitespace, or is
# empty, still leaves nothing (SEC-IAENG-431-05). In the third reading, which
# reads a substitution as empty, a substitution that stands for the whole
# value leaves \005 too, so `git -C "$(pwd)" config --get core.hooksPath` is
# still read as the read it is.
#
# GIT_NAME IS THE COMMAND NAME, IN EVERY SPELLING THE SHELL RUNS (WU-IAENG-440).
# On Windows the file system folds case and the shell finds git.exe by either
# name, so `GIT`, `Git.EXE` and `git.exe` run git as `git` does; G and GX
# accept each of them. A subcommand is still matched case-sensitively, as git
# reads it. A git named by a path is matched by its last component, and a
# quoted path with a space reaches the rules as that component, with a /
# before it (strip-quotes.awk).
#
# GEXT IS EVERY EXTENSION WINDOWS RUNS A COMMAND BY (WU-IAENG-450). The shell
# runs a git.cmd, git.com or git.bat on the PATH by its name as it runs
# git.exe, so each is git to G and GX, in any case spelling.
#
# A DASHED GIT IS GIT (WU-IAENG-450). git-push, git-stash, git-commit and every
# other git-<subcommand> in git's exec path run that subcommand: the program
# reads the subcommand from its own name. G reads `git-` as `git ` plus no
# global option, so every rule's subcommand follows it as it follows `git `,
# under any directory (/mingw64/libexec/git-core/git-push) and with any GEXT
# extension, which the rules whose subcommand is followed by a fixed set of
# bytes (stash, filter-branch) accept after it. The byte before `git-` must
# not be a letter, a digit, `_`, `.` or `-`, so .git-blame-ignore-revs and
# simple-git-hooks are not git. A word that only ends in /git-<subcommand>,
# such as a branch named feat/git-stash, is read as that command: an
# over-refusal, in the direction this hook errs. The read exemptions (GX) do
# not read the dashed form, so a dashed core.hooksPath read is refused.
GEXT='(\.([Ee][Xx][Ee]|[Cc][Mm][Dd]|[Cc][Oo][Mm]|[Bb][Aa][Tt]))?'
GIT_NAME="[Gg][Ii][Tt]${GEXT}"
G="(${GIT_NAME}"'([[:space:]]+(-[Cc]([[:space:]]+[^[:space:]]+)?|--(git-dir|work-tree|namespace|exec-path|config-env|super-prefix|attr-source)(=[^[:space:]]*|[[:space:]]+[^[:space:]]+)|--[a-z][a-z-]*|-[pP]))*[[:space:]]+|(^|[^[:alnum:]_.-])[Gg][Ii][Tt]-)'
GX="$GIT_NAME"'([[:space:]]+(-[Cc][[:space:]]+[^[:space:]]+|--(git-dir|work-tree|namespace|exec-path|config-env|super-prefix|attr-source)(=|[[:space:]]+)[^[:space:]]+|--[a-z][a-z-]*|-[pP]))*[[:space:]]+'
S='[[:space:]]'
E='([[:space:]]|;|&|\||\)|$)'

# check ERE — true when ERE matches a line of the stripped command. It was a
# grep over a here-string (never `printf | grep -q`, which pipefail misread on
# a large input: TROUBLESHOOTING X); it is now rx_any over the lines split
# above, and starts no process.
check() { rx_any 0 "$1" ${STRIPPED_LINES[@]+"${STRIPPED_LINES[@]}"}; }

# Case-insensitive variant, for git CONFIG KEYS only. Git treats the section
# and key parts of a config name case-insensitively — `git -c
# commit.gpgSign=false` disables signing exactly as the lowercase spelling
# does, and was allowed while the lowercase one was blocked. Command names and
# flags stay case-sensitive, because git's are.
check_key() { rx_any 1 "$1" ${STRIPPED_LINES[@]+"${STRIPPED_LINES[@]}"}; }

# --no-verify is scoped to a git command rather than matched anywhere, so that
# searching the documentation for the string — `grep -rn -- --no-verify
# Standards/` — is not refused. A hook that fires on reading about a rule is a
# hook that teaches people to work around it.
if check "${G}[a-z][a-z-]*[^|;&]*--no-verify"; then
  iaeng_block "--no-verify disables the commit-msg and pre-commit hooks — attribution and data protection in one motion" \
    "Standards/GIT_STANDARD.md, Escape Hatches. Fix what the hook refuses; if the hook is wrong, that is a Work Unit against the hook."
fi
if check '--no-gpg-sign' \
   || check_key "commit\.gpgsign[[:space:]]*[= ][[:space:]]*(false|0|off|no)"; then
  iaeng_block "disabling commit signing" "Standards/GIT_STANDARD.md, Escape Hatches. Fix the signing setup."
fi
# core.hooksPath is --no-verify spelled as configuration: `git -c
# core.hooksPath=/dev/null commit` runs no hook at all, and `git config
# core.hooksPath …` does it for every later command in the clone. The rule
# fires on any write of the setting, including the empty value. install.sh is
# unaffected — this hook sees the script's invocation, not the git commands
# inside it — and pointing the setting at the framework's own hooks is what
# that script is for.
#
# SCOPED TO A GIT COMMAND, for the same reason --no-verify is. The first
# version of this rule matched the string anywhere and immediately refused a
# `sed` that merely mentioned the setting while editing a state file — the
# exact false positive review had just flagged for --no-verify, reintroduced
# one rule later by the same hand. `git[^|;&]*` keeps the match inside a
# pipeline segment that actually starts with git, so `grep core.hooksPath
# Standards/` and `git config --get core.editor` both pass.
#
# READS ARE NOT WRITES. The first version of this rule matched the setting
# anywhere in a git command, so `git config --local core.hooksPath` — which
# prints the value and changes nothing — was refused, and refused the very
# diagnostic someone runs to check whether the hooks are installed. The read
# forms are a named allow-list, not a fall-through: --get, --get-all,
# --get-regexp, --list, -l, and the dashless `get`/`list` subcommands git now
# also accepts. Everything else touching the key is treated as a write,
# including --unset, which removes the setting and so disables the
# framework's hooks just as surely as pointing it elsewhere.
#
# CASE-INSENSITIVE (Purple #112, PT-03). git treats a config section and key
# case-insensitively — core.hooksPath, core.HooksPath and CORE.HOOKSPATH all
# disable the same hook — and the previous `check` (case-sensitive) missed
# every spelling but the lowercase one; `check_key` closes that the same way
# it already does for commit.gpgsign, below.
#
# ANCHORED READ EXEMPTION (Purple #112, PT-06). The previous exemption
# matched a read flag and `core\.hooksPath` ANYWHERE in the command, in either
# order, with nothing tying the two together, so a read flag that was only
# another key's VALUE exempted a commit that separately carried a hooksPath
# override. The exemption is now a positive match on one segment: the
# segment's own `git ... config` invocation, then only options from a closed
# list, then a read keyword (--get, --get-all, --get-regexp, --list, -l, get,
# list), then only options from the same list, then core.hooksPath. The
# closed list is deliberate: an option that takes a free-form value (such as
# --comment) is not in it, so its value can never be mistaken for the read
# keyword and the segment falls through to the block.
#
# PER SEGMENT (review of WU-IAENG-306). The stripped command is split on
# `;`, `&`, `|` and newline and each segment is judged alone, so a read in one
# segment cannot exempt a write to the same key in another. A segment is
# blocked when it names core.hooksPath in a git command and either fails the
# read match or carries a `-c` / `--config-env` that names hooksPath (a write
# layered under a read, never exempted).
#
# AN OPTION'S VALUE IS ONE WORD THE SHELL PASSES (WU-IAENG-455, review of PR
# #529, SEC-IAENG-455-01). READ_VAL holds no <, >, backtick or parenthesis: a
# value glued to a redirection (`--type=path> --get`) made the redirection's
# target, which git never sees, read as the read keyword.
READ_VAL='[^[:space:]<>`()]+'
READ_OPT="(--(global|system|local|worktree|show-origin|show-scope|includes|no-includes|null|name-only)|-z|--(file|blob|type|default)(=|${S}+)${READ_VAL})"
# A QUOTED GIT PATH (WU-IAENG-440). The lexer reads a quoted command path that
# holds a space by its last component with a / before it, `/git.exe`, so GXP
# is GX after an optional /.
#
# AN UNQUOTED PATH TO GIT IS GIT (WU-IAENG-488, issue #530). G reads git by
# its last path component, so `/usr/bin/git config core.hooksPath x` is
# refused; the read exemptions read git where it begins a word, so the read
# `/usr/bin/git config --get core.hooksPath` was refused too. GXP now reads
# git after directories made of path characters only (GPATH): letters,
# digits, _ . ~ + : @ and -, each ending in /. No $, quote, backslash, =,
# brace, glob or parenthesis is one, so a directory the shell would expand
# is none, and such a read stays refused, as before. The one exception is a
# leading ~, which the shell expands to a home directory: it is accepted
# because `~/git` still expands to a path that ends in /git, so the read is
# still a read.
#
# The third reading reads a substitution as empty and joins the text around
# it (strip-quotes.awk, close_sub), so `a$(true)/git` reads `a/git` there, a
# path the shell never runs. A command in which a substitution's close, or a
# quote, backslash or $ after one, is glued to a path character or a / gets
# no GPATH: GXP is then GX after an optional /, as on develop, and such a
# read stays refused.
GPATH='([[:alnum:]_.~+:@-]*/)*'
GLUED_SUB_RE='(\)|`)["'"'"'\\$]*[[:alnum:]_.~+:@/-]'
if [[ "$CMD" =~ $GLUED_SUB_RE ]]; then GPATH='/?'; fi
GXP="${GPATH}${GX}"
READ_HOOKSPATH="^[[:space:](\`{]*([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*${S}+)*${GXP}config${S}+(${READ_OPT}${S}+)*(--get(-all|-regexp)?|--list|-l|get|list)${S}+(${READ_OPT}${S}+)*core\.hooksPath"
# LEGACY POSITIONAL GET (Refs #181). `git config [scope] core.hooksPath` with
# NOTHING after the key reads the value, as `--get` does. It is exempt on the same
# terms: the closed option list only, then the key, then end of segment. Any value
# after the key makes it a set, and --add, --replace-all, --unset, --unset-all and
# set are not in the list, so they fall through to the block.
#
# THE EXEMPTION IS GRANTED ONLY TO A PLAIN COMMAND (SEC-IAENG-316-01, -02). The
# lexer drops quoted text and the segment split hides what follows a newline, so
# the stripped text cannot tell a read from a write whose value or key was typed
# in a form the lexer rewrites: `core.hooksPath ""` (an empty value), `co""re.
# hooksPath ""` (an empty quote pair splitting the key), and a value on the next
# line after a backtick. A real legacy read never needs any of those, so when the
# RAW command contains a quote, a backslash, a backtick, `$(` or a newline the
# exemption is withheld and the old behaviour (block) applies. A brace or glob
# character (`{ } , [ ] ? *`) withholds it too (SEC-IAENG-316-06): the lexer
# prints brace alternatives on separate lines, so `core.hooks{P,}ath` strips to
# the bare read while bash expands it to a set. Fails closed: a
# commit message that mentions the key beside a quote, or `x=$(git config
# core.hooksPath)`, is refused; `--get` and the other keyword reads above are not
# affected.
READ_HOOKSPATH_LEGACY="^[[:space:](\`{]*([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*${S}+)*${GXP}config${S}+(${READ_OPT}${S}+)*core\.hooksPath${S}*\$"
WRITE_HOOKSPATH_VIA_C="git[^|;&]*(-c${S}+|--config-env(=|${S}+))core\.hooksPath"
case "$CMD" in
  *\'*|*\"*|*\\*|*'`'*|*\$\(*|*$'\n'*|*\{*|*\}*|*,*|*\[*|*\]*|*\?*|*\**) LEGACY_OK=0 ;;
  *) LEGACY_OK=1 ;;
esac
# A READ IN ANOTHER COMMAND'S ARGUMENTS (WU-IAENG-455, issue #272). The lexer
# prints a substitution's commands where the substitution stood, so `echo
# "$(git config --get core.hooksPath)"`, its backtick form and printf's reach
# the rules as `echo  git config --get core.hooksPath `: the read does not
# begin its segment, and the anchored exemption above does not see it. A
# segment those exemptions refuse is judged again on HOOKSPATH_REST, the
# segment with each such read of the key replaced by \005, a byte no rule
# names (hookspath_rest). READ_HOOKSPATH_AT is the read, after a word boundary
# instead of at the start.
#
# A READ IS REMOVED ONLY WHERE ITS WORDS ARE THE WORDS GIT RECEIVES (reviews
# of PR #529, rounds 1 and 2). A word removed with the read is gone from the
# rest the rule then judges, so a removed read must be one whose words are
# the arguments git receives, as the shell forms them, and whose output is
# the value the setting holds. Five conditions are required; when one fails,
# the segment is judged whole, and refused:
#
# - The command holds no substitution inside another (LEX_NESTED). The first
#   two readings print a nested substitution's commands as words of the one
#   around it: in `echo $(git config $(--get) core.hooksPath x)`, --get is a
#   command whose output is empty, and git receives a write
#   (SEC-IAENG-455-01). A redirection's target is no word either; no word of
#   a removed read can hold a redirection, since each is fixed text (next).
# - The read is a --get, --get-all or get read of the key, with only a scope
#   option (--global, --system, --local, --worktree), --includes,
#   --no-includes, --null, -z, or a --type whose value is one of git's type
#   names, around its keyword (READ_SAFE_OPT). Every word from config to the
#   key is then fixed text. --get-regexp, --list, list and --name-only print
#   key names, and --default, --file and --blob print a value the command
#   text chooses: `git config "$(git config --name-only --get-regexp
#   core.hooksPath)" /dev/null` is a write whose key is the read's output.
#   A --type value that the shell expands, a brace, a glob, a `$` or a `~`,
#   may become several words, and one may take the keyword as its own value
#   (SEC-IAENG-455-02), so only git's names are read (READ_TYPE). The
#   anchored exemption keeps its own list, since a read that begins its
#   segment prints to no command.
# - No quoted region the lexer drops lies in the read (review of PR #529,
#   round 2, B1). A dropped region prints nothing in the readings, yet it is
#   a word git receives: before `get`, it is the key of a legacy set. When a
#   removal allowed a segment, the command is lexed again with DROPMARK, where
#   each dropped region leaves \016, and its segments are judged again
#   (hookspath_judge). A mark is no whitespace and no part of a word the read
#   is made of, so a read with a dropped region in it is not removed there,
#   and the segment is refused.
# - No word that begins with - follows the first removed read in the rest. A
#   ) or a backtick that ends the substitution is printed as a space, so an
#   option after the key may be the read's own (`--default=/` after it makes
#   the read print `/`).
# - The rest names no git command and no `config` word (HOOKSPATH_GIT_WORD,
#   HOOKSPATH_CONFIG_WORD). A read's output is then no argument of a git
#   command in the text the hook reads; one carried by a pipe, a variable or
#   a file is a runtime value (README.md, Not an adversary boundary).
#
# A -c or --config-env write is judged on the whole segment
# (WRITE_HOOKSPATH_VIA_C). A key joined across a substitution
# (`core.hooks$(…)Path x`) is read whole in the third reading, where the
# substitution is empty, and judged there. A legacy read is not removed: one
# in a substitution stays refused, as a legacy read beside a `$(` or a
# backtick is (LEGACY_OK), and gets the read hint (READ_HOOKSPATH_LEGACY_AT).
#
# The removal goes from left to right, at most HOOKSPATH_MAX_READS times in a
# segment, so its cost stays linear in the segment's length; a segment with
# more reads keeps the others and is refused. A pattern bash cannot compile
# ends the removal, which leaves the key, and the segment is refused.
# git's type names (git-config(1), --type). The pattern after a READ_SAFE_OPT
# is whitespace, so a name glued to anything else is not one of them.
READ_TYPE='(bool|int|bool-or-int|path|expiry-date|color)'
READ_SAFE_OPT="(--(global|system|local|worktree|includes|no-includes|null)|-z|--type(=|${S}+)${READ_TYPE})"
READ_HOOKSPATH_AT="(^|[[:space:](\`{])${GXP}config${S}+(${READ_SAFE_OPT}${S}+)*(--get(-all)?|get)${S}+(${READ_SAFE_OPT}${S}+)*core\.hooksPath"
READ_HOOKSPATH_LEGACY_AT="(^|[[:space:](\`{])${GXP}config${S}+(${READ_OPT}${S}+)*core\.hooksPath${S}*\$"
# A word that names git, as G reads it: git and its dashed and extension
# forms, under a path or after a quote, never .git or digit. And config.
HOOKSPATH_GIT_WORD='(^|[^[:alnum:]_.-])[Gg][Ii][Tt]([^[:alnum:]_]|$)'
HOOKSPATH_CONFIG_WORD='(^|[^[:alnum:]_.-])[Cc][Oo][Nn][Ff][Ii][Gg]([^[:alnum:]_.-]|$)'
HOOKSPATH_MAX_READS=16
HOOKSPATH_REST=""
HOOKSPATH_NREAD=0
hookspath_rest() {
  local _todo="$1" _done="" _m _pre _n=0
  HOOKSPATH_NREAD=0
  if [ "$LEX_NESTED" -eq 1 ]; then HOOKSPATH_REST="$1"; return 0; fi
  shopt -s nocasematch
  while [ "$_n" -lt "$HOOKSPATH_MAX_READS" ] && [[ $_todo =~ $READ_HOOKSPATH_AT ]]; do
    shopt -u nocasematch
    _m="${BASH_REMATCH[0]}"
    _pre="${_todo%%"$_m"*}"
    _done="${_done}${_pre}${BASH_REMATCH[1]}"$'\005'
    _todo="${_todo:$((${#_pre} + ${#_m}))}"
    _n=$((_n + 1))
    shopt -s nocasematch
  done
  shopt -u nocasematch
  HOOKSPATH_REST="${_done}${_todo}"
  HOOKSPATH_NREAD=$_n
}
# hookspath_rest_names_more — true when HOOKSPATH_REST names git or config,
# or holds a word that begins with - after its first removed read (above).
hookspath_rest_names_more() {
  local _after
  rx_any 1 "$HOOKSPATH_GIT_WORD" "$HOOKSPATH_REST" && return 0
  rx_any 1 "$HOOKSPATH_CONFIG_WORD" "$HOOKSPATH_REST" && return 0
  case "$HOOKSPATH_REST" in
    *$'\005'*) _after="${HOOKSPATH_REST#*$'\005'}"
               rx_any 0 '(^|[[:space:]])-' "$_after" && return 0 ;;
  esac
  return 1
}
HOOKSPATH_WRITE=0
# A refused segment that is shaped like the legacy read (nothing after the key)
# and was refused only because LEGACY_OK withheld the exemption. The refusal
# stands; the message gains the unambiguous read to run instead (WU-IAENG-328,
# NEW-3), since "setting core.hooksPath" misdescribes what was typed. The
# hint is printed only when NO refused segment is a real write: one message
# covers the whole command, so a read beside a set must not suggest the
# command was only a read.
HOOKSPATH_READ_HINT=0
HOOKSPATH_REAL_WRITE=0
# A segment refused only because a read in it was not removed for the
# conditions above: the rest names git or config, or an option follows the
# read. Its message says to run the read as a command of its own.
HOOKSPATH_READ_ARG=0
# A segment allowed only because a read was removed from it. The command is
# then judged again on the marked view (below).
HOOKSPATH_REMOVED=0
# hookspath_judge SEG... — judges each segment that names the key, and sets the
# flags above.
hookspath_judge() {
  local _seg
  for _seg in "$@"; do
    rx_any 1 "git[^|;&]*core\.hooksPath" "$_seg" || continue
    if rx_any 1 "$READ_HOOKSPATH" "$_seg" \
       || { [ "$LEGACY_OK" -eq 1 ] && rx_any 1 "$READ_HOOKSPATH_LEGACY" "$_seg"; }; then
      :
    else
      hookspath_rest "$_seg"
      if rx_any 1 "git[^|;&]*core\.hooksPath" "$HOOKSPATH_REST"; then
        HOOKSPATH_WRITE=1
        if rx_any 1 "$READ_HOOKSPATH_LEGACY_AT" "$HOOKSPATH_REST"; then
          HOOKSPATH_READ_HINT=1
        else
          HOOKSPATH_REAL_WRITE=1
        fi
      elif hookspath_rest_names_more; then
        HOOKSPATH_WRITE=1
        HOOKSPATH_READ_ARG=1
      elif [ "$HOOKSPATH_NREAD" -gt 0 ]; then
        HOOKSPATH_REMOVED=1
      fi
    fi
    if rx_any 1 "$WRITE_HOOKSPATH_VIA_C" "$_seg"; then
      HOOKSPATH_WRITE=1
      HOOKSPATH_REAL_WRITE=1
    fi
  done
}
# Gate: a command whose stripped text never contains the key (any case) cannot
# trip the loop, so skip its forks. Judged on STRIPPED, where a split key is
# already rejoined; bash 3.2 has no ${var,,}, so the case is folded by the pattern.
#
# THE MARKED VIEW (review of PR #529, round 2, B1). When a removal allowed a
# segment and the command holds a quote, the command is lexed again with
# DROPMARK (run_lexer, mode 2), where each quoted region the readings drop
# leaves \016, and every segment of that view is judged again. The view can
# only add a refusal: a mark breaks a read's words apart, and no rule allows a
# segment for holding one. A read the first view removed whose words a
# dropped region sits among is not removed in the marked view, and its
# segment is refused there. The view has the segment cap of the first.
case "$STRIPPED" in
  *[hH][oO][oO][kK][sS][pP][aA][tT][hH]*)
    hookspath_judge ${SEGS[@]+"${SEGS[@]}"}
    if [ "$HOOKSPATH_WRITE" -eq 0 ] && [ "$HOOKSPATH_REMOVED" -eq 1 ]; then
      case "$CMD" in
        *\'*|*\"*)
          run_lexer HOOKSPATH_MARKED 2
          ascii_map HOOKSPATH_MARKED
          split_into $';&|\n' "$HOOKSPATH_MARKED"
          if [ "${#SPLIT[@]}" -gt "$MAX_SEGMENTS" ]; then
            iaeng_block "the marked view of this command, which the core.hooksPath rule reads, has more than $MAX_SEGMENTS segments, more than the hook will read" \
              "Adapters/ai-runtimes/claude-code/hooks/README.md — unread input is refused rather than allowed. Split the command, or write it to a script file and run that."
          fi
          hookspath_judge ${SPLIT[@]+"${SPLIT[@]}"}
          ;;
      esac
    fi
    ;;
esac
if [ "$HOOKSPATH_WRITE" -eq 1 ]; then
  HOOKSPATH_REASON="setting core.hooksPath disables every git hook — the same effect as --no-verify, written as configuration"
  if [ "$HOOKSPATH_READ_HINT" -eq 1 ] && [ "$HOOKSPATH_REAL_WRITE" -eq 0 ]; then
    HOOKSPATH_REASON="$HOOKSPATH_REASON; if this is a read, run \`git config --get core.hooksPath\`"
  fi
  if [ "$HOOKSPATH_READ_ARG" -eq 1 ] && [ "$HOOKSPATH_REAL_WRITE" -eq 0 ]; then
    HOOKSPATH_REASON="$HOOKSPATH_REASON; a read of it in another command's arguments passes only when that command runs no git and no option follows the read: run \`git config --get core.hooksPath\` as a command of its own"
  fi
  iaeng_block "$HOOKSPATH_REASON" \
    "Standards/GIT_STANDARD.md, Escape Hatches. The sanctioned write of this setting is ./ia-engineering/Adapters/scripts/install.sh, which points it at the framework's hooks."
fi
# GIT_CONFIG_PARAMETERS encodes an arbitrary number of git config pairs —
# `GIT_CONFIG_PARAMETERS="'core.hooksPath' '/dev/null'"` disables hooks for
# every git command that inherits the variable — in a counted, escaped format
# this hook has no reliable way to decode from stripped command text (Purple
# #112, PT-03). Rather than parse that encoding and risk the same silent
# under-read every earlier lexer version fell to, the variable is refused as
# a token: unread input is refused, not assumed safe, same contract as the
# lexer's own LIMIT marker above.
#
# ASSIGNING BUILTINS (WU-IAENG-316, pen-test PT2-07). The `NAME=` token is one way
# to set a variable; a builtin that takes the NAME as its operand is another, and
# leaves no `NAME=` in the text: `printf -v`, `read`, `mapfile`/`readarray`,
# `export`/`readonly`/`declare`/`typeset`/`local`, and the loop/option forms
# `for NAME in`, `getopts opts NAME`, `${NAME:=…}`. The same set is refused for
# GIT_CONFIG_KEY_<n>. Only the name as a direct OPERAND of such a builtin, at
# command position, is refused, so reading the variable (`printenv`, `echo
# "$VAR"`, `declare -p`), removing it (`unset`) and searching for it (`grep`)
# stay allowed. Judgement calls, each tested in escape-hatch-cases.tsv:
#   - the operand list of read/mapfile/readarray/getopts/declare-class builtins
#     may carry other names and options first (`read -r a GIT_CONFIG_PARAMETERS`,
#     `export A B GIT_CONFIG_PARAMETERS`): every name there is assigned;
#   - the declare-class options allowed before the name are the ones that keep it
#     an assignment (-a -A -g -i -l -r -t -u -x). -p, -f, -F (print/functions)
#     and -n are not, so `declare -p NAME` is a read and `export -n NAME`, which
#     only REMOVES the export attribute and sets no value, stays allowed;
#   - VALUE_<n> and COUNT are not here: written inline they are allowed too, and
#     the key is what decides the risk. A KEY_<n> given as the BARE operand
#     (`export GIT_CONFIG_KEY_0`, `read -r GIT_CONFIG_KEY_0`) has a key this
#     hook cannot read, so it is refused. `export GIT_CONFIG_KEY_0=…` carries
#     the key in the text and is judged by the literal-key rule below, exactly
#     as the inline form is: a literal safe.directory passes, `=$K` is refused.
# NOT SEEN: the NAME inside quotes (`export "GIT_CONFIG_PARAMETERS"` loses the
# name to the lexer), a nameref (`declare -n r=GIT_CONFIG_PARAMETERS; r=…`), and a
# value built indirectly (`eval "$S"`, a script file) — the hook README says so.
#
# GCN: the variable names; KEY_<n> may be followed by `$var` (an index). GCN_END:
# what may follow the name for PARAMETERS; GCN_END_K the same for KEY, minus `=`
# and `+` so a KEY given a value is left to the literal-key rule.
GCN_END='([[:space:]=+;&|)]|$)'
GCN_END_K='([[:space:];&|)]|$)'
GCN="(GIT_CONFIG_PARAMETERS${GCN_END}|GIT_CONFIG_KEY_([0-9]|\\\$)[^[:space:];&|)=+]*${GCN_END_K})"
# GCN_CP: command position — line start, after a separator or an opening
# bracket, or after a keyword that introduces a command — then any VAR=x prefixes.
GCN_CP='((^|[;&|()`{])|(^|[[:space:]])(then|do|else|elif|if|while|until|builtin|command|coproc|time|!)[[:space:]])[[:space:]]*([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*'
# GCN_WORDS: read/mapfile/readarray/getopts assign every word of their operand
# list, so any words may precede the name; a redirection or separator ends it.
GCN_WORDS='([[:space:]]+[^[:space:];&|]+)*'
# GCN_DECL_OPT: export/declare-class options that keep the operand an assignment
# (-aAgilrtux and their + forms, --), then other names (with or without =value).
GCN_DECL_OPT='([[:space:]]+(--|[-+][aAgilrtux]+))*([[:space:]]+[A-Za-z_][A-Za-z0-9_]*(=[^[:space:]]*)?)*'
if check "${GCN_CP}(printf([[:space:]]+-[A-Za-z-]*)*[[:space:]]+-v[[:space:]]*|(read|mapfile|readarray|getopts)${GCN_WORDS}[[:space:]]+|(export|readonly|declare|typeset|local)${GCN_DECL_OPT}[[:space:]]+|(for|select)[[:space:]]+)${GCN}" \
   || check '\$\{GIT_CONFIG_PARAMETERS:?=' \
   || check '(^|[[:space:];&|(])GIT_CONFIG_PARAMETERS\+?='; then
  iaeng_block "GIT_CONFIG_PARAMETERS (or an assigning builtin naming GIT_CONFIG_KEY_<n>) sets arbitrary git config for every git command in scope, in a form this hook cannot verify is safe from stripped command text" \
    "Standards/GIT_STANDARD.md, Escape Hatches. Set the value some other way and describe why in the commit, or ask a human to run it."
fi
# GIT_CONFIG_KEY_<n> (paired with GIT_CONFIG_VALUE_<n>) names one git config
# key per pair of variables, the indexed alternative to GIT_CONFIG_PARAMETERS.
# A key written as literal text is judged by the case-insensitive hooksPath
# rule above. This rule refuses the assignment when the key is not fully
# literal in the stripped command: the value is empty or ends at a separator,
# or it contains a `$` (a variable or command substitution, whole or as part
# of the key). A fully literal, non-hooksPath key such as safe.directory is
# unaffected.
#
# A KEY BUILT IN PIECES (WU-IAENG-349 review, F1). `GIT_CONFIG_KEY_0=core.hooks
# GIT_CONFIG_KEY_0+=Path` is two literals, neither of them a listed key, and
# bash joins them before git reads the variable; the same holds in the export,
# declare, typeset, readonly, local and env forms and across separate
# statements. The key git reads is literal nowhere in the text, so an append to
# GIT_CONFIG_KEY_<n> is refused whatever is appended. `${GIT_CONFIG_KEY_<n>:=…}`
# and `${GIT_CONFIG_KEY_<n>=…}` assign without a `NAME=` token the rules here
# match (exported under `set -a`), so they are refused the same way, as
# GIT_CONFIG_PARAMETERS's are. An append to GIT_CONFIG_VALUE_<n> or
# GIT_CONFIG_COUNT stays allowed: the key decides the risk.
if check 'GIT_CONFIG_KEY_[0-9]+\+?=([[:space:];&|]|$|[^[:space:];&|]*\$)' \
   || check 'GIT_CONFIG_KEY_[0-9]+\+=' \
   || check '\$\{GIT_CONFIG_KEY_[0-9]+:?='; then
  iaeng_block "GIT_CONFIG_KEY_<n> names a git config key this hook cannot read after quote-stripping (empty, substituted, appended with +=, or assigned by \${…:=}) — refused rather than assumed to be something other than core.hooksPath" \
    "Standards/GIT_STANDARD.md, Escape Hatches. Write the key literally in the command so it can be reviewed, or ask a human to run it."
fi
# VARIABLE INDEX (WU-IAENG-349, issue #236; option B, Director, 20 Oct 2026).
# `GIT_CONFIG_KEY_$i=…`, `GIT_CONFIG_KEY_${i}=…`, `GIT_CONFIG_KEY_$(…)=…` and
# the backtick form name a variable this hook cannot read. To bash such a word
# is not an assignment, but export, declare, typeset, readonly, local and env
# receive the expanded word and set the variable. The two rules above key on a
# literal index, so `export GIT_CONFIG_KEY_$i=$K` walked past both. Refused in
# every form. The lexer prints a `$(…)` or backtick index as separate words
# (`GIT_CONFIG_KEY_ echo 0 =…`), which is also what a prefix search such as
# `grep GIT_CONFIG_KEY_ dir` leaves, so that shape is refused only when the RAW
# command shows the substitution right after the name; a quoted mention is gone
# from the stripped text and cannot satisfy the first half. Reading or removing
# with a variable index (`printenv GIT_CONFIG_KEY_$i`, `unset GIT_CONFIG_KEY_$i`)
# has no `=` and stays allowed; a bare operand of an assigning builtin
# (`export GIT_CONFIG_KEY_$i`) is already refused by GCN above.
# check_raw ERE — check, on the lines of the RAW command.
check_raw() {
  local raw_text="$CMD"
  ascii_map raw_text
  split_into $'\n' "$raw_text"
  rx_any 0 "$1" ${SPLIT[@]+"${SPLIT[@]}"}
}
if check 'GIT_CONFIG_KEY_[^[:space:];&|=+]*\$[^[:space:];&|=+]*\+?=' \
   || { check 'GIT_CONFIG_KEY_[0-9]*([[:space:]]|$)' \
        && check_raw 'GIT_CONFIG_KEY_[0-9]*(\$\(|`)'; }; then
  iaeng_block "GIT_CONFIG_KEY_<n> with a variable or substituted index names a git config key variable this hook cannot read after quote-stripping — refused rather than assumed to be something other than core.hooksPath" \
    "Standards/GIT_STANDARD.md, Escape Hatches. Write the index and the key literally in the command so they can be reviewed, or ask a human to run it."
fi
# KEYS THAT TURN OFF OR REDIRECT A CONTROL (WU-IAENG-349, issue #236; option B,
# Director, 20 Oct 2026). A literal key was judged only against core.hooksPath,
# so `GIT_CONFIG_KEY_0=commit.gpgsign GIT_CONFIG_VALUE_0=false` turned signing
# off past the gpgsign rule (the value sits in a different variable), and
# include.path, includeIf.<condition>.path, alias.<name> and core.fsmonitor
# load another config file, redefine a command or run a program, none of it
# visible in the command text. These keys are refused when written literally as
# the value of GIT_CONFIG_KEY_<n> in any form (prefix, export, declare, typeset,
# readonly, local, env) and as the key of a `git -c` or `--config-env` global
# option, whatever the value, in any case spelling. One exception, through
# `git -c` only: commit.gpgsign passes as the bare key or a literal true (true,
# yes, on, 1), when EVERY such option in the command is one. That turns signing
# ON, and `-c commit.gpgsign=true` is an allow case older than this rule. A false
# spelling is the gpgsign rule's; an empty value (git reads it as false), a `$`
# value, any other word and --config-env (the value sits in another variable)
# are refused, and as a GIT_CONFIG_KEY_<n> value the key is always refused,
# because the value is in GIT_CONFIG_VALUE_<n>. The value is judged on the
# STRIPPED text, where a quoted or escaped `;` `|` `&` `)` or space inside it
# has become a token boundary, so `true;x` is judged as `true`. That is safe here
# only because git dies on a non-boolean commit.gpgsign value.
# core.fsmonitor has NO such exception (PR #258 review F5): git reads a
# non-boolean value as a hook path and runs it, so `-c core.fsmonitor=false\;x`
# would be judged `false` while git runs x. A literal-false exception (issue
# #268) needs the value judged on the raw text first; until then every
# `-c core.fsmonitor` is refused, `=false` included. Not repeated here:
#   - core.hooksPath. The hooksPath rule above refuses it in both places already:
#     its per-segment `git…core.hooksPath` match is case-insensitive, so the
#     variable name GIT_CONFIG_KEY_<n> supplies the `git`. Tests pin both forms.
#   - `git config alias.x …` and the other persistent writes, which stay with
#     the alias rule below; a subcommand's own -c (`git show -c x`) is not a
#     config option and is not matched, because G admits only global options
#     between `git` and the -c.
# GIT_CONFIG_GLOBAL, GIT_CONFIG_SYSTEM and a config file that includes another
# reach the same keys through a file this hook never reads; a text hook cannot
# close that route (issue #245).
# DANGER_KEY for a GIT_CONFIG_KEY_<n> value; DANGER_KEY_C, the same list less
# commit.gpgsign, for git -c / --config-env, where gpgsign is judged by value
# (c_value_unsafe).
DANGER_KEY='(commit\.gpgsign([[:space:];&|)=]|$)|include\.|includeif\.|alias\.|core\.fsmonitor([[:space:];&|)=]|$))'
DANGER_KEY_C='(include\.|includeif\.|alias\.|core\.fsmonitor([[:space:];&|)=]|$))'
# c_value_unsafe KEY SAFE — true when some git -c / --config-env option in the
# command names KEY (a whole key: `core.fsmonitorHookVersion` is not
# `core.fsmonitor`) with anything other than SAFE, the ERE for the safe `=value`
# (or the empty string). Every such option is extracted and judged alone, so
# one safe option cannot exempt an unsafe one beside it. The extraction is
# still `grep -o`: it runs only for a command that passes the check_key gate
# (a git -c or --config-env naming KEY), and grep -o's way of cutting a line
# into successive matches has no counterpart in [[ =~ ]], which reports a match
# but not where it starts.
#
# A grep THAT FAILS IS A TEXT NOT READ (SEC-IAENG-431-04). The gate has found
# such an option on a line, and grep -o cuts the same lines with the same
# option shape, so it prints at least one: a non-zero exit, or no output,
# refuses the call. An empty list of options would judge none and allow.
c_value_unsafe() {
  local key="$1" safe="$2" toks tok
  check_key "${G}(-c${S}+|--config-env(=|${S}+))${key}([[:space:];&|)=]|\$)" || return 1
  if ! toks="$(printf '%s\n' "$STRIPPED" | grep -oiE -- "(-c${S}+|--config-env(=|${S}+))${key}(=[^[:space:];&|)]*)?([[:space:];&|)]|\$)")" \
     || [ -z "$toks" ]; then
    iaeng_block "the option extraction (grep -o) failed or printed nothing for this command, so it could not be read" \
      "Adapters/ai-runtimes/claude-code/hooks/README.md — unread input is refused rather than allowed. Check that grep runs in this shell."
  fi
  split_into $'\n' "$toks"
  for tok in ${SPLIT[@]+"${SPLIT[@]}"}; do
    rx_any 1 "^-c[[:space:]]+${key}${safe}([[:space:];&|)])?\$" "$tok" || return 0
  done
  return 1
}
if check_key "GIT_CONFIG_KEY_[0-9]+\+?=${DANGER_KEY}" \
   || check_key "${G}(-c${S}+|--config-env(=|${S}+))${DANGER_KEY_C}" \
   || c_value_unsafe 'commit\.gpgsign' '(=(true|yes|on|1))?'; then
  iaeng_block "GIT_CONFIG_KEY_<n> or git -c / --config-env sets commit.gpgsign, include.*, includeIf.*, alias.* or core.fsmonitor — keys that turn off signing, load config this hook cannot read, redefine a command or run a program — refused in every form, whatever the value (git -c commit.gpgsign passes only as the bare key or a literal true)" \
    "Standards/GIT_STANDARD.md, Escape Hatches. Use the setting the project already has, or ask a human to run it and describe why in the commit."
fi
# THE STASH READ EXEMPTION IS JUDGED FOR EACH git stash (WU-IAENG-440). A
# `stash` reached by G is refused unless the word after it is `list` or
# `show`: STASH_OTHER matches the end of the line, a separator, or any other
# word. One pattern, matched on every line, so each occurrence is judged on
# its own: a read in one segment, or a `git … stash list` that is only text
# inside another command, exempts nothing else. Every reading G allows is
# tried, so an occurrence is refused when any of them reaches a word other
# than `list` or `show`. Case is not folded: `stash LIST` is refused. A quoted
# word right after `stash` that holds a space, which the lexer drops, leaves
# \005 in its place (a value context, strip-quotes.awk), so `git stash "-m a
# b" list` is refused: `list` is not the word after `stash` (WU-IAENG-450).
STASH_OTHER="(${S}*\$|${S}*[;&|)]|${S}+([^[:space:];&|)ls]|l([^i]|\$)|li([^s]|\$)|lis([^t]|\$)|list[^[:space:];&|)]|s([^h]|\$)|sh([^o]|\$)|sho([^w]|\$)|show[^[:space:];&|)]))"
if check "${G}stash${GEXT}${STASH_OTHER}"; then
  iaeng_block "git stash sets work aside with no record; it is local, unlabelled, and lost with the clone" \
    "Standards/GIT_STANDARD.md, Escape Hatches. Commit as work in progress on the feature branch, or open a second branch."
fi
# THE SUBCOMMAND ENDS ITS WORD (WU-IAENG-455, issue #261). `commit` was matched
# as a prefix, so `git commit-tree -p <parent>`, where -p names a parent
# commit, was refused as interactive; commit-graph and checkout-index were
# read the same way. The subcommand is now followed by an optional GEXT, for a
# dashed git (`git-commit.exe -p`), and then whitespace, so a longer command
# name is that other command.
#
# A WORD GLUED TO THE SUBCOMMAND MAY EXPAND TO NOTHING (review of PR #529). The
# lexer prints an expansion as written, without the quotes around it, so
# `git commit$X -p`, `git commit"$X" -p`, `git rebase${X} -i`, `git
# checkout${x:-} -p` and `git add$1 -p` reach the rules with the expansion
# glued to the subcommand, and an empty one leaves the subcommand alone. So the
# subcommand may be followed by a $, a quote or a backtick, and the rest of its
# word. add--interactive is git add -i's own helper, where git still has it
# (it was removed in 2.40), and is read as add is.
#
# A REDIRECTION GLUED TO THE SUBCOMMAND ENDS ITS WORD (review of PR #529, round
# 2, m1). The shell splits `<` and `>` off the word, so `git commit>/dev/null
# -p` and `git rebase<x -i` pass the subcommand alone. A < or > may follow it
# too. `git commit2>x -p` is not matched: its word is commit2.
INTERACTIVE_GLUED="([\$\`\"'<>][^[:space:]|;&]*)?"
if check "${G}(rebase|add|add--interactive|commit|checkout|reset)${GEXT}${INTERACTIVE_GLUED}${S}([^|;&]*${S})?(-i|--interactive|-p|--patch)$E"; then
  iaeng_block "interactive git command in a non-interactive session — it hangs or does nothing, and the session assumes a result" \
    "Standards/GIT_STANDARD.md, Escape Hatches. Use the non-interactive equivalent and verify with git log / git status."
fi
# `-n` is --no-verify for git commit and --dry-run for git push, so the rule is
# scoped to commit. Same escape hatch as the long form, one character wide.
if check "${G}commit[^|;&]*${S}-n$E"; then
  iaeng_block "git commit -n is --no-verify in short form — it disables the commit-msg and pre-commit hooks" \
    "Standards/GIT_STANDARD.md, Escape Hatches. Fix what the hook refuses."
fi
if check "${G}push[^|;&]*${S}(-f|--force|--force-with-lease(=[^[:space:]]*)?|--mirror)$E"; then
  iaeng_block "force-push or mirror-push — rewrites history every collaborator has" \
    "Standards/GIT_STANDARD.md, Escape Hatches; Standards/RISK_STANDARD.md (Critical). The one sanctioned rewrite is the data-purge protocol, run by a human on a Director decision."
fi
# A refspec prefixed with + forces the update with no -f anywhere on the line:
# `git push origin +main`, `git push origin +HEAD:main`. Same effect, same rule.
# A + glued to a substitution, `+$(git branch --show-current)`, names its ref
# by the substitution's output: the first reading prints the substitution's
# commands after the +, and the third reads it as empty, so either reading
# leaves a + that ends its word. A word that begins with + is enough
# (WU-IAENG-450).
if check "${G}push[^|;&]*${S}\+"; then
  iaeng_block "a + prefix on a push refspec forces the update — a force-push written without --force" \
    "Standards/GIT_STANDARD.md, Escape Hatches; Standards/RISK_STANDARD.md (Critical). Push without the +, and if the remote refuses, that refusal is information."
fi
# The remote may come before or after the flag — `push origin --delete X` and
# `push --delete origin X` are both valid — so the branch is matched anywhere
# after the flag rather than at a fixed position. It was matched at a fixed
# position, and `git push origin --delete release/v1` walked past. The branch
# name is anchored on whitespace so `feature-main` is not read as `main`.
PROT="(refs/heads/)?(main$E|develop$E|release/)"
if check "${G}push[^|;&]*${S}(-d|--delete)[^|;&]*${S}$PROT"; then
  iaeng_block "deleting a protected branch on the remote" \
    "Standards/BRANCH_STANDARD.md; Standards/GIT_STANDARD.md, Escape Hatches. Release branches are never deleted."
fi
if check "${G}reset[^|;&]*${S}--hard$E"; then
  iaeng_block "git reset --hard discards uncommitted work and moves the branch without a record" \
    "Standards/GIT_STANDARD.md, Escape Hatches; Standards/RISK_STANDARD.md (High). Inspect first; prefer a new branch or a single-path checkout."
fi
if check "${G}clean[^|;&]*${S}(-[a-zA-Z]*f|--force)"; then
  iaeng_block "git clean -f deletes untracked files that may not be yours" \
    "Standards/GIT_STANDARD.md, Escape Hatches; Standards/RISK_STANDARD.md (High). Surface unexpected files instead of deleting them."
fi
# `:/` is the magic pathspec for the repository root, so `git restore :/` from
# any subdirectory discards every working-tree change — the same act as
# `restore .` at the top, spelled so the `.` pattern cannot see it.
if check "${G}(checkout|restore)[^|;&]*${S}(--${S}+)?(\.|:/)$E"; then
  iaeng_block "discarding every working-tree change at once (checkout -- . / restore . / restore :/)" \
    "Standards/GIT_STANDARD.md, Escape Hatches. Restore the one path you mean, by name."
fi
# -d and --force in either order is -D. `git branch -d --force x` deletes an
# unmerged branch that plain -d refuses, which is the whole point of the rule.
if check "${G}branch[^|;&]*${S}(-D$E|(-d|--delete)[^|;&]*${S}(-f|--force)$E|(-f|--force)[^|;&]*${S}(-d|--delete)$E)"; then
  iaeng_block "force-deleting a branch discards unmerged commits" \
    "Standards/GIT_STANDARD.md, Escape Hatches. Use -d, which refuses when the branch is unmerged — that refusal is information."
fi
# `git push origin :main` is the old spelling of a remote branch deletion, and
# Standards/GIT_STANDARD.md names remote deletion of a protected branch. It
# carries no -d and no --delete, so the rule above cannot see it.
if check "${G}push[^|;&]*${S}:(refs/heads/)?(main|develop|release/)"; then
  iaeng_block "an empty source in a refspec deletes the remote branch — the old spelling of --delete, on a protected branch" \
    "Standards/BRANCH_STANDARD.md; Standards/GIT_STANDARD.md, Escape Hatches. Release branches are never deleted."
fi
# `git checkout --force <branch>` throws away uncommitted work to switch, and
# `git update-ref -d` deletes a ref with no reflog entry for the deletion.
# Both are the operational catalog's "discarding work that is not yours" and
# "history rewrite" rows in a spelling the other rules do not reach.
if check "${G}(checkout|switch)[^|;&]*${S}(-f|--force)$E"; then
  iaeng_block "checkout --force discards every uncommitted change to switch" \
    "Standards/GIT_STANDARD.md, Escape Hatches; Standards/RISK_STANDARD.md (High). Commit or report the changes first — losing someone else's work is not recoverable."
fi
# An ALIAS is persistent configuration that disables a control — the category
# core.hooksPath sits in — and unlike variable indirection it is reachable,
# because the alias value is literal text in the command. The lexer surfaces
# that value as command text (is_command_context matches `alias.`), so the
# forbidden flag appears here and the two conditions together identify it
# without blocking ordinary aliases. The hooksPath alternative is matched
# case-insensitively (check_key), same reason as the standalone hooksPath
# rule above (Purple #112, PT-03) — this branch is a second path to the same
# text, redundant with that rule for most inputs, and kept exact-match for
# the case-sensitive flags because git's own flag spellings are.
if check "${G}config[^|;&]*${S}alias\." \
   && { check '(--force|--no-verify|--no-gpg-sign|--hard|--mirror|-D|filter-repo|filter-branch)' \
        || check_key 'core\.hooksPath'; }; then
  iaeng_block "writing a git alias whose value is an escape hatch — the alias outlives the command and disables the control for every later use" \
    "Standards/GIT_STANDARD.md, Escape Hatches. An alias for a forbidden command is the forbidden command with a shorter name."
fi
if check "${G}update-ref[^|;&]*${S}(-d|--delete)$E"; then
  iaeng_block "update-ref -d deletes a ref outright" \
    "Standards/GIT_STANDARD.md, Escape Hatches; Standards/RISK_STANDARD.md (High). Branch deletion goes through the branch commands, which refuse when the branch is unmerged."
fi
if check "${G}filter-(branch|repo)${GEXT}$E"; then
  iaeng_block "history rewrite" \
    "Standards/DATA_PROTECTION_STANDARD.md, purge protocol — a Director decision executed by a human, with a bundle backup first."
fi
# Long spellings and a trailing glob are the same command: `rm --recursive
# --force /` and `rm -rf /*` were both allowed while this matched only the
# bundled short form followed by an exact path.
#
# RM IS RECOGNISED BY ITS LAST PATH COMPONENT (WU-IAENG-450), as git is: /bin/rm,
# /usr/bin/rm, ./rm, a quoted path read by its last component (strip-quotes.awk)
# and rm.exe, in any case spelling, which Windows resolves alike. A path
# separator may be / or \. The command may follow a subshell's ( or a lone &,
# as well as a space, a ; or a |, and its target may end at a ; & | or ), as
# well as at a space or the end of the line: `(rm -rf /)`, `rm -rf /;x`.
#
# THE REASON SAYS WHAT WAS TYPED (WU-IAENG-455, issue #235). The rule refuses an
# rm of a path under .git with no -r too, such as the stale .git/index.lock a
# session that ended mid-command leaves behind; whether to allow that is a
# Director decision not yet taken, so the verdict is unchanged. The reason no
# longer calls such a command recursive. It is the recursive reason when an rm
# the rule matches carries a recursive flag (RMREC), before its target or
# after it in the same command, and otherwise a reason that names the path and
# the remedy. GNU rm, the one Git for Windows and Linux ship, reads an option
# after an operand too, up to a `--`, after which every word is an operand: a
# flag after the path is read up to the first --, and `rm -f
# .git/index.lock -- -r` is not recursive (review of PR #529). A POSIX rm (BSD
# and macOS, or GNU's with POSIXLY_CORRECT) stops at the first operand, so a
# flag after the path is a file name there; the reason follows GNU rm, where
# the same command removes recursively, and the verdict is the same in both.
RMFLAG="(-[a-zA-Z]*r[a-zA-Z]*|--recursive|--force|-[a-zA-Z]*f[a-zA-Z]*)"
RMREC="(-[a-zA-Z]*[rR][a-zA-Z]*|--recursive)"
RM_NAME='([^[:space:];&|]*[/\\])?[Rr][Mm](\.[Ee][Xx][Ee])?'
RM_AT="(^|[[:space:];&|(])${RM_NAME}(${S}+${RMFLAG})*${S}+"
# A word of the same command that is not `--`.
RM_NOT_DD='([^[:space:]|;&)-][^[:space:]|;&)]*|-([^[:space:]|;&)-][^[:space:]|;&)]*)?|--[^[:space:]|;&)]+)'
# A PATH THAT STARTS WITH A SUBSTITUTION (WU-IAENG-488, issue #521). The third
# reading reads a substitution as empty, so `rm -rf "$(pwd)"/*` and `rm -rf
# $(mktemp -d)/*` read `rm -rf /*` there. The shell removes /* too when the
# substitution prints nothing, so the verdict stands; whether to allow such a
# removal is a Director decision not yet taken. The reason now says so: when
# a substitution's close is glued to a / or a .git (RM_GLUED_RE, past any
# quote) and the first two readings alone (mode 3) do not match, the root or
# .git comes only from a substitution read as empty, and the reason names
# it. `rm -rf $(mktemp -d) /` names the root as a word of its own and keeps
# the reason it had.
RM_ROOT="${RM_AT}(/|\.git)([/*;&|)]|${S}|$)"
RM_GLUED_RE='(\)|`)["'"'"'\\$]*(/|\.git)'
rm_root_by_sub_only() {
  local _rm2
  [[ "$CMD" =~ $RM_GLUED_RE ]] || return 1
  run_lexer _rm2 3
  ascii_map _rm2
  split_into $'\n' "$_rm2"
  ! rx_any 0 "$RM_ROOT" ${SPLIT[@]+"${SPLIT[@]}"}
}
if check "$RM_ROOT"; then
  if rm_root_by_sub_only; then
    iaeng_block "removal whose path starts with a command substitution, which leaves the filesystem root or the repository metadata (.git) as the path when the substitution prints nothing" \
      "Standards/RISK_STANDARD.md, operational catalog (Critical). Check the output first and remove a variable: d=\"\$(mktemp -d)\" && [ -n \"\$d\" ] && rm -rf \"\$d\"/*"
  fi
  if check "(^|[[:space:];&|(])${RM_NAME}(${S}+${RMFLAG})*${S}+${RMREC}(${S}+${RMFLAG})*${S}+(/|\.git)([/*;&|)]|${S}|$)" \
     || check "${RM_AT}(/|\.git)([/*][^[:space:]|;&)]*)?(${S}+${RM_NOT_DD})*${S}+${RMREC}([[:space:];&|)]|$)"; then
    iaeng_block "recursive removal of the repository metadata or the filesystem root" \
      "Standards/RISK_STANDARD.md, operational catalog (Critical)."
  fi
  iaeng_block "removing the repository metadata (.git), a path under it, or the filesystem root" \
    "Standards/RISK_STANDARD.md, operational catalog (Critical). For a stale .git/index.lock left by another session: wait until that session has finished, or ask a human to remove the lock by hand."
fi

# --- Approval labels (WU-IAENG-311) --------------------------------------------
# control-change/approved and size/approved are Director-only: the pull-request
# guard passes a change when the Director applies one. Agents run under the
# Director's own GitHub identity, so the server cannot tell the two apart; this
# rule is the local SPEED BUMP the Security Engineer asked for, and nothing more.
# The Bash tool can build the command indirectly (variable, eval, a script, curl,
# GraphQL, a JSON file) and none of that is read here — hooks/README.md,
# Approval Label Guard, says so. The real control is a server-side check of who
# applied the label, once the identities are separate.
#
# Judged per segment, on the stripped text, so a quoted MENTION (a commit message,
# a comment body, echo) is not a use — same contract as every rule above. Label
# names are case-insensitive and may be URL-encoded (%2F) in an API path.
# Applying is refused; REMOVING (--remove-label, DELETE) is allowed because it
# can only withdraw an approval; reads are allowed; creating the label is refused
# (the Director creates it; `create --force` would redefine what the guard trusts).
#
# GATE: the whole block costs nothing for a command with no `gh` in it — a
# builtin pattern test, no fork. Case is folded by the pattern itself (bash 3.2
# has no ${var,,}).
#
# QUOTED LABEL LISTS. The lexer drops a quoted region that contains whitespace,
# so `--add-label "help wanted,size/approved"` — the form gh's own --help shows
# — leaves nothing after the flag in the stripped text. Only when the STRIPPED
# segment is already a gh pr|issue edit|create carrying a label flag (or a gh
# alias set|import) is the command lexed a second time in KEEPQ mode
# (strip-quotes.awk): quoted regions are kept as single words with their inner
# whitespace replaced by a placeholder, heredoc bodies still skipped. A flag or
# a `gh` that only appears inside quoted prose (a --body, a --title, a commit
# message) has no whitespace boundary left and cannot match; a real flag's
# quoted value is one word and is matched by the same label pattern. Quoted
# `;`, `&` and `|` are folded into the placeholder too, so they cannot split it.
LBL='(control-change(/|%2f)approved|size(/|%2f)approved)'
LEND='([[:space:]]|,|;|&|\||\)|$)'
LVAL="([^[:space:],]*,)*${LBL}${LEND}"
GHB='(^|[[:space:];&|(`/])gh(\.exe)?'
# gh's repo flag may sit before or inside the subcommand: `gh -R o/r pr edit`,
# `gh pr --repo=o/r edit`. Any long flag or -R/--repo with a value.
GHF="(${S}+(-R|--repo)(=|${S}+)[^[:space:]]+|${S}+--[a-z][a-z-]*)*"
GHEDIT="${GHB}${GHF}${S}+(pr|issue)${GHF}${S}+(edit|create)"
LABEL_FLAG="(${S}--add-label(=|${S}+)|${S}--label(=|${S}+)|${S}-l(=|${S}*))"
WRITE_M="${S}(-X${S}*|--method(=|${S}+))(POST|PUT|PATCH)${E}"
READ_M="${S}(-X${S}*|--method(=|${S}+))(GET|DELETE)${E}"
# kept_view sets KEPT, the command lexed in KEEPQ mode, and KEPT_SEGS, its
# pipeline segments. The text is mapped by ascii_map BEFORE it is split, as
# every text the rules read is: tests/run.sh checks the segments this function
# returns.
kept_view() {
  run_lexer KEPT 1
  ascii_map KEPT
  split_into $';&|\n' "$KEPT"
  KEPT_SEGS=(${SPLIT[@]+"${SPLIT[@]}"})
}

#
# A LABEL THAT IS NOT A STATIC LITERAL IS REFUSED (WU-IAENG-450). A label value
# built from a variable or a substitution can expand to either approval label,
# so a gh pr|issue edit|create label flag whose value holds one, and a gh api
# write that sets labels from one, is refused, with a reason of its own
# (LABEL_DYN). It is read in the KEEPQ view, where a variable keeps its `$`
# and a substitution leaves a `$` where it opens (strip-quotes.awk), glued to
# the text before it: `--add-label "control-change/$(echo approved)"` reads
# `--add-label control-change/$ echo approved`. For gh api, the value is one
# that sets labels: a field whose key names labels (labels[]=, labels=), the
# name or new_name of a /labels endpoint, or, on an issue, pull request or
# labels endpoint, any field whose key holds a `$` before its `=`: a variable
# (`"$K=$V"`), a substitution (`"$(echo labels)[]=$V"`, `lab$(echo e)ls[]=`),
# whose commands the KEEPQ view prints after the `$`. A -F value read from a
# file (`=@file`) is not a literal either. A literal `$` in a single-quoted
# label reads the same and is refused too. A field whose key is a literal that
# names no labels and whose quoted value holds a substitution (`-f
# "body=$(cat c.md)"`) reads `-f body=$ cat c.md`, a key with no `$`, and is
# allowed. The issue endpoint is read with or without a number after it: the
# endpoint that creates an issue (`repos/o/r/issues`) takes labels too.
#
# A label created or renamed from one is refused the same way: the --name (-n)
# value of gh label edit, and any word after gh label create, as the literal
# rules above read either. A create whose description or color holds a `$`
# is refused with it. The KEEPQ view is made for these only when the command
# holds a `$` or a backtick (GH_LABEL_NAME).
#
# The KEEPQ view is made for an api write only when the command names a label
# (any case), as written or as the lexer read it (STRIPPED), or holds a `$` or
# a backtick (API_KEEPQ). A key spelled `$'\x6c'abels[]` or `$K` needs the `$`,
# one built by a backtick substitution the backtick; a key or an endpoint split
# by a quote or a backslash (`"la"bels[]`, `la''bels[]`, `la\bels[]`) names a
# label only as the lexer reads it. A comment posted with gh api and no `$`
# starts no second awk.
LDYN='[^[:space:]]*\$'
API_FIELD="${S}(-f|-F|--field|--raw-field)(=|${S}*)"
APPROVAL_LABEL=0
LABEL_DYN=0
GH_EDIT_LABELFLAG=0
GH_ALIAS=0
GH_API_LABEL=0
GH_LABEL_NAME=0
case "$STRIPPED" in *[gG][hH]*) GH_SEEN=1 ;; *) GH_SEEN=0 ;; esac
if [ "$GH_SEEN" -eq 1 ]; then
  case "$CMD" in
    *[lL][aA][bB][eE][lL]*|*'$'*|*'`'*) API_KEEPQ=1 ;;
    *) case "$STRIPPED" in *[lL][aA][bB][eE][lL]*) API_KEEPQ=1 ;; *) API_KEEPQ=0 ;; esac ;;
  esac
  case "$CMD" in *'$'*|*'`'*) CMD_SUBST=1 ;; *) CMD_SUBST=0 ;; esac
  for SEG in ${SEGS[@]+"${SEGS[@]}"}; do
    rx_any 1 "${GHB}${S}" "$SEG" || continue
    if rx_any 1 "${GHEDIT}[^|;&]*${LABEL_FLAG}${LVAL}" "$SEG" \
       || rx_any 1 "${GHB}${GHF}${S}+label${GHF}${S}+edit[^|;&]*${S}(--name|-n)(=|${S}*)${LBL}${LEND}" "$SEG" \
       || rx_any 1 "${GHB}${GHF}${S}+label${GHF}${S}+create${S}([^|;&]*${S})?${LBL}${LEND}" "$SEG" \
       || rx_any 1 "${GHB}${GHF}${S}+label${GHF}${S}+clone${S}([^|;&]*${S})?(-f|--force)${E}" "$SEG"; then
      APPROVAL_LABEL=1
    fi
    rx_any 1 "${GHEDIT}[^|;&]*${LABEL_FLAG}" "$SEG" && GH_EDIT_LABELFLAG=1
    rx_any 1 "${GHB}${GHF}${S}+alias${GHF}${S}+(set|import)${E}" "$SEG" && GH_ALIAS=1
    [ "$CMD_SUBST" -eq 1 ] && rx_any 1 "${GHB}${GHF}${S}+label${GHF}${S}+(edit|create)${E}" "$SEG" \
      && GH_LABEL_NAME=1
    # The read exemption applies only when no write method is also present.
    if rx_any 1 "${GHB}${GHF}${S}+api${S}" "$SEG" \
       && { ! rx_any 1 "$READ_M" "$SEG" || rx_any 1 "$WRITE_M" "$SEG"; }; then
      WRITE_OPT="${WRITE_M}|${S}(-f|-F|--field|--raw-field|--input)"
      if rx_any 1 "(^|[^[:alnum:]_-])${LBL}${LEND}" "$SEG" \
         && rx_any 1 "$WRITE_OPT" "$SEG"; then
        APPROVAL_LABEL=1
      fi
      [ "$API_KEEPQ" -eq 1 ] && rx_any 1 "$WRITE_OPT" "$SEG" && GH_API_LABEL=1
      # --input names a file this hook cannot read: refused on the endpoints that
      # set labels, since unread input is refused (see the lexer LIMIT contract).
      if rx_any 1 "${S}--input" "$SEG" \
         && rx_any 1 "(issues|pulls)/[0-9]+(/labels)?${E}|/labels${E}" "$SEG"; then
        APPROVAL_LABEL=1
      fi
    fi
  done
  if [ "$GH_EDIT_LABELFLAG" -eq 1 ] || [ "$GH_ALIAS" -eq 1 ] || [ "$GH_API_LABEL" -eq 1 ] \
     || [ "$GH_LABEL_NAME" -eq 1 ]; then
    # The KEEPQ view of the command: quoted regions kept as single words, their
    # inner whitespace replaced by PH, heredoc bodies still skipped. A flag or a
    # `gh` that sits INSIDE quoted prose has lost its whitespace boundary, so
    # only a real flag is matched; a real flag's quoted value is one word.
    kept_view
    PHC=$'\004'
    LENDK="([[:space:]]|,|;|&|\||\)|$|${PHC})"
    LVALK="([^[:space:],]*,)*${PHC}*${LBL}${LENDK}"
    for SEG in ${KEPT_SEGS[@]+"${KEPT_SEGS[@]}"}; do
      if [ "$GH_EDIT_LABELFLAG" -eq 1 ] \
         && rx_any 1 "${GHEDIT}[^|;&]*${LABEL_FLAG}${LVALK}" "$SEG"; then
        APPROVAL_LABEL=1
      fi
      if [ "$GH_EDIT_LABELFLAG" -eq 1 ] \
         && rx_any 1 "${GHEDIT}[^|;&]*${LABEL_FLAG}${LDYN}" "$SEG"; then
        LABEL_DYN=1
      fi
      if [ "$GH_API_LABEL" -eq 1 ] \
         && rx_any 1 "${GHB}${GHF}${S}+api${S}" "$SEG" \
         && { ! rx_any 1 "$READ_M" "$SEG" || rx_any 1 "$WRITE_M" "$SEG"; } \
         && { rx_any 1 "${API_FIELD}[^=[:space:]]*label[^=[:space:]]*=(${LDYN}|@)" "$SEG" \
              || { rx_any 1 "/labels([/?[:space:]]|\$)" "$SEG" \
                   && rx_any 1 "${API_FIELD}(name|new_name)=(${LDYN}|@)" "$SEG"; } \
              || { rx_any 1 "(issues|pulls)([/?[:space:]]|\$)|/labels" "$SEG" \
                   && rx_any 1 "${API_FIELD}[^=[:space:]]*\\\$" "$SEG"; }; }; then
        LABEL_DYN=1
      fi
      if [ "$GH_LABEL_NAME" -eq 1 ] \
         && { rx_any 1 "${GHB}${GHF}${S}+label${GHF}${S}+edit[^|;&]*${S}(--name|-n)${S}*${LDYN}" "$SEG" \
              || rx_any 1 "${GHB}${GHF}${S}+label${GHF}${S}+create${S}([^|;&]*${S})?${LDYN}" "$SEG"; }; then
        LABEL_DYN=1
      fi
      if [ "$GH_ALIAS" -eq 1 ] \
         && rx_any 1 "${GHB}${GHF}${S}+alias${GHF}${S}+(set|import)${E}" "$SEG" \
         && rx_any 1 "(^|[^[:alnum:]_-])${LBL}" "$SEG"; then
        APPROVAL_LABEL=1
      fi
    done
  fi
fi
if [ "$APPROVAL_LABEL" -eq 1 ]; then
  iaeng_block "applying control-change/approved or size/approved — only the Director applies these approval labels" \
    "Adapters/ai-runtimes/claude-code/hooks/README.md, Approval Label Guard. Ask the Director to apply the label; removing it, listing labels and mentioning it in text are allowed."
fi
if [ "$LABEL_DYN" -eq 1 ]; then
  iaeng_block "applying a label built from a variable or a substitution — it can expand to control-change/approved or size/approved, which only the Director applies" \
    "Adapters/ai-runtimes/claude-code/hooks/README.md, Approval Label Guard. Write the label as a literal in the command, so it can be read."
fi

exit 0

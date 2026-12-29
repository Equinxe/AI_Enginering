#!/usr/bin/env bash
# IA Engineering — hook tests
#
# The Claude Code hooks are the only Adapters whose correctness is a matter of
# BEHAVIOUR rather than structure: shellcheck proves they are valid shell, and
# the validator proves the documents around them agree, but neither can say
# whether `git push --force` is actually refused. Seven real defects were found
# by feeding the escape-hatch hook payloads by hand — a trailing `;`, a global
# option before the subcommand, the short `-n` form, a quoted lone flag, a line
# continuation, the other argument order of a branch deletion, and a false
# positive that refused searching the documentation for a flag name, which is
# exactly how a hook teaches people to work around it.
#
# Finding those by hand once is not a control. This is the control: the cases
# live in the repository, the CI job "Hook Tests" runs them on every Pull
# Request, and a regression names itself.
#
# CASE FILE FORMAT — one case per line, TAB-separated:
#   block<TAB><shell command>    the hook must refuse it (exit 2)
#   allow<TAB><shell command>    the hook must permit it (exit 0)
#   block<TAB><shell command><TAB><reason substring>
#                                the hook must refuse it, and its
#                                "iaeng: BLOCKED — " line must contain the
#                                substring (fixed string, case-sensitive)
# The third column is optional and only legal on a block case. It is for a
# command that more than one rule refuses: an exit code alone stays 2 when the
# rule the case is about is broken and another rule still fires, so the case
# proves nothing about its own rule (Standards/TESTING_STANDARD.md,
# Falsifiability item 3). The hook exits at its FIRST refusal, so the substring
# must name the first rule that fires. It must also occur in exactly one reason
# of the hook's source, or it would not tell the rules apart; both are checked.
# Blank lines and lines beginning with # are ignored. The commands live in a
# FILE rather than in a command line on purpose: a corpus full of escape
# hatches, typed into a terminal, is refused by the very hook under test.
#
# Usage:
#   ./Adapters/ai-runtimes/claude-code/hooks/tests/run.sh [--verbose]
#
# Requires jq, to build the payloads. Exits 0 when every case matches, 1 when
# any does not, and 2 when the environment is unusable — never 0 for "could
# not test", which would be a pass that evaluated nothing.

set -uo pipefail
export LC_ALL=C

VERBOSE=0
for arg in "$@"; do
  case "$arg" in
    --verbose|-v) VERBOSE=1 ;;
    --help|-h) sed -n '2,$p' "$0" | awk '/^#/{print; next} /^$/{print; next} {exit}' | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "run.sh: unknown argument '$arg' (try --help)" >&2; exit 2 ;;
  esac
done

HERE="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
HOOKS="$(cd "$HERE/.." && pwd)"

command -v jq >/dev/null 2>&1 || {
  echo "run.sh: jq is required to build hook payloads, and is not installed." >&2
  echo "  Reported rather than skipped: a run that tested nothing is not a pass." >&2
  exit 2
}

FAILED=0
TOTAL=0

# --- Escape-hatch hook, case corpus -----------------------------------------

HOOK="$HOOKS/block-escape-hatches.sh"
CASES="$HERE/escape-hatch-cases.tsv"
[ -f "$HOOK" ]  || { echo "run.sh: $HOOK is missing" >&2; exit 2; }
[ -f "$CASES" ] || { echo "run.sh: $CASES is missing" >&2; exit 2; }

echo "== block-escape-hatches.sh"
# The hook's reason texts, one per line: the first argument of every
# iaeng_block and the hooksPath rule's HOOKSPATH_REASON assignments, without the
# Standard reference that follows (one rule has both on a line). A reason
# substring must occur in exactly one of them, or it would pass whichever of two
# rules fired.
HOOK_REASONS="$(sed -nE -e 's/^[[:space:]]*iaeng_block "([^"]*)".*/\1/p' \
  -e 's/^[[:space:]]*HOOKSPATH_REASON="([^"]*)".*/\1/p' "$HOOK")"
[ "$(printf '%s\n' "$HOOK_REASONS" | grep -c .)" -ge 2 ] \
  || { echo "run.sh: no refusal reasons could be read from $HOOK" >&2; exit 2; }
cases_run=0
while IFS=$'\t' read -r want cmd reason; do
  case "${want:-}" in ''|'#'*) continue ;; esac
  [ -n "${cmd:-}" ] || continue
  cases_run=$((cases_run + 1))
  TOTAL=$((TOTAL + 1))

  err="$(printf '%s' "$(jq -n --arg c "$cmd" '{tool_name:"Bash",tool_input:{command:$c}}')" \
    | bash "$HOOK" 2>&1 >/dev/null)"
  rc=$?
  got=allow
  [ "$rc" -eq 2 ] && got=block

  if [ "$got" != "$want" ]; then
    FAILED=$((FAILED + 1))
    printf '   FAIL  want=%-5s got=%-5s (exit %s)  %s\n' "$want" "$got" "$rc" "$cmd"
  elif [ -n "${reason:-}" ] && [ "$want" != block ]; then
    FAILED=$((FAILED + 1))
    printf '   FAIL  a reason column on an allow case (only a block case has one)  %s\n' "$cmd"
  elif [ -n "${reason:-}" ] \
       && [ "$(grep -cF -- "$reason" <<< "$HOOK_REASONS")" -ne 1 ]; then
    FAILED=$((FAILED + 1))
    printf '   FAIL  reason "%s" is in %s of the hook'"'"'s reasons, want exactly 1  %s\n' \
      "$reason" "$(grep -cF -- "$reason" <<< "$HOOK_REASONS")" "$cmd"
  elif [ -n "${reason:-}" ] \
       && ! sed -n 's/^iaeng: BLOCKED — //p' <<< "$err" | grep -qF -- "$reason"; then
    FAILED=$((FAILED + 1))
    printf '   FAIL  want reason "%s", got "%s"  %s\n' \
      "$reason" "$(sed -n 's/^iaeng: BLOCKED — //p' <<< "$err")" "$cmd"
  else
    [ "$VERBOSE" -eq 1 ] && printf '   ok    [%s] %s\n' "$want" "$cmd"
  fi
done < "$CASES"

if [ "$cases_run" -eq 0 ]; then
  echo "   FAIL  $CASES yielded no cases — the file is empty, or its tab separators were lost." >&2
  FAILED=$((FAILED + 1))
  TOTAL=$((TOTAL + 1))
else
  printf '   %s cases\n' "$cases_run"
fi

# --- Payload handling, common to every hook ---------------------------------
# Two properties checked here: the guard hooks (block-escape-hatches,
# block-inline-suppression) fail closed on input they cannot read, and each
# hook ignores tool calls that are not its own.

echo "== payload handling"

expect_rc() {
  local label="$1" want="$2" hook="$3" payload="$4" rc
  TOTAL=$((TOTAL + 1))
  printf '%s' "$payload" | bash "$hook" >/dev/null 2>/dev/null
  rc=$?
  if [ "$rc" -eq "$want" ]; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s (exit %s)\n' "$label" "$rc"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s: want exit %s, got %s\n' "$label" "$want" "$rc"
  fi
}

# Built with jq so this file does not itself contain a suppression directive.
SUPPRESSED="$(printf 'x = 1  #%s' ' noqa')"
PAY_CODE="$(jq -n --arg c "$SUPPRESSED" '{tool_name:"Write",tool_input:{file_path:"a.py",content:$c}}')"
PAY_DOC="$(jq -n --arg c "$SUPPRESSED"  '{tool_name:"Write",tool_input:{file_path:"a.md",content:$c}}')"

expect_rc "escape-hatch: empty payload fails closed"        2 "$HOOKS/block-escape-hatches.sh"    '{}'
expect_rc "escape-hatch: ignores a non-Bash tool"           0 "$HOOKS/block-escape-hatches.sh"    '{"tool_name":"Read","tool_input":{"file_path":"x"}}'
# Multi-line commands cannot live in the one-line .tsv corpus. A heredoc body
# is data: an approval-label command quoted in one is not run, and a real
# label flag before a heredoc is still refused (WU-IAENG-311).
HD_ALLOW=$'gh pr create --label bug --body-file - <<\'EOF\'\ngh pr edit 1 --add-label "help wanted,size/approved"\nEOF'
HD_BLOCK=$'gh pr edit 1 --add-label "help wanted,size/approved" --body-file - <<\'EOF\'\nsome text\nEOF'
expect_rc "approval-label: a command quoted in a heredoc body is data" 0 "$HOOKS/block-escape-hatches.sh" "$(jq -n --arg c "$HD_ALLOW" '{tool_name:"Bash",tool_input:{command:$c}}')"
expect_rc "approval-label: a real quoted label list before a heredoc is refused" 2 "$HOOKS/block-escape-hatches.sh" "$(jq -n --arg c "$HD_BLOCK" '{tool_name:"Bash",tool_input:{command:$c}}')"
# A newline withholds the legacy core.hooksPath get (SEC-IAENG-316-02): a value
# on the next line after a backtick is a write the segment split cannot see.
NL_A=$'git config core.hooksPath `\necho /dev/null`'
NL_B=$'git config --local core.hooksPath `\n/dev/null`'
NL_C=$'git config --global core.hooksPath\n/dev/null'
NL_D=$'git config --local core.hooksPath\ngit log'
for NL_CMD in "$NL_A" "$NL_B" "$NL_C" "$NL_D"; do
  expect_rc "hooksPath: a newline withholds the legacy get" 2 "$HOOKS/block-escape-hatches.sh" "$(jq -n --arg c "$NL_CMD" '{tool_name:"Bash",tool_input:{command:$c}}')"
done
# A legacy read refused only because the raw command has a quote (the documented
# fail-closed trade-off) is still refused, but the message names the read to run
# instead; a real set gets no such hint (WU-IAENG-328, NEW-3).
# expect_hint <label> <command> <1 = hint expected | 0 = hint absent>
expect_hint() {
  local label="$1" cmd="$2" want="$3" out rc has=0
  TOTAL=$((TOTAL + 1))
  out="$(jq -n --arg c "$cmd" '{tool_name:"Bash",tool_input:{command:$c}}' \
    | bash "$HOOKS/block-escape-hatches.sh" 2>&1 >/dev/null)"
  rc=$?
  grep -qF -- "if this is a read, run \`git config --get core.hooksPath\`" <<< "$out" && has=1
  if [ "$rc" -eq 2 ] && [ "$has" -eq "$want" ]; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "$label"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s: exit %s, hint present=%s (want exit 2, hint=%s)\n' "$label" "$rc" "$has" "$want"
    printf '%s\n' "$out" | sed 's/^/         | /'
  fi
}
expect_hint "hooksPath: a quoted-command legacy read is refused with the --get hint" \
  'cd "/x" && git config core.hooksPath && ls' 1
expect_hint "hooksPath: a real set is refused without the read hint" \
  'git config core.hooksPath /dev/null' 0
expect_hint "hooksPath: a real set beside a quote is refused without the read hint" \
  'cd "/x" && git config --local core.hooksPath /dev/null' 0
expect_hint "hooksPath: a legacy read beside a real set gets no read hint (one message, whole command)" \
  'cd "/x" && git config core.hooksPath && git config core.hooksPath /dev/null' 0
expect_hint "hooksPath: a legacy read beside a -c write gets no read hint" \
  'cd "/x" && git config core.hooksPath; git -c core.hooksPath=/dev/null commit' 0
# The case above is a write by its own shape (`commit` is not a read), so the hook
# marks it a real write before it looks at the -c. Here the -c write rides on a
# segment that IS a read (`config --get`): the read exemption passes it, and only
# the -c check marks the real write. Without that mark the hint would be printed
# for a command that disables the hooks (issue #275, item 4; WU-IAENG-364).
expect_hint "hooksPath: a legacy read beside a -c write layered under a --get read gets no read hint" \
  'cd "/x" && git config core.hooksPath; git -c core.hooksPath=/dev/null config --get core.hooksPath' 0

# --- Escape-hatch hook: matching in bash, the fast path, the cap (WU-IAENG-431)
# The rules are matched by bash, line by line, as grep read them; one jq reads
# both payload fields; a command with none of the ten bytes the lexer rewrites
# skips the lexer; and a command over MAX_SEGMENTS segments is refused
# (issue #385, SEC-IAENG-410-01). Each case below pins one of those moves, so
# that a change to it fails here rather than in a timing.
mkbash() { jq -n --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c}}'; }
# expect_reason <label> <payload> <substring> — refused, with the substring in
# the "iaeng: BLOCKED — " line.
expect_reason() {
  local label="$1" payload="$2" want="$3" out rc
  TOTAL=$((TOTAL + 1))
  out="$(printf '%s' "$payload" | bash "$HOOK" 2>&1 >/dev/null)"
  rc=$?
  if [ "$rc" -eq 2 ] && sed -n 's/^iaeng: BLOCKED — //p' <<< "$out" | grep -qF -- "$want"; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "$label"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s: exit %s, want 2 with "%s"\n' "$label" "$rc" "$want"
    printf '%s\n' "$out" | sed 's/^/         | /'
  fi
}
# A line is a line. No match runs across a line break, and ^ anchors at the
# start of every line, as it did under grep. A matcher that read the text
# whole would refuse the first and allow the second.
expect_rc "escape-hatch: a flag on the next line is not the push's flag" 0 "$HOOK" "$(mkbash $'git push origin main\necho -f')"
expect_reason "escape-hatch: an assigning builtin that starts a later line is at command position" \
  "$(mkbash $'echo x\nexport GIT_CONFIG_PARAMETERS')" "GIT_CONFIG_PARAMETERS (or an assigning builtin"
# The payload's first line. The call is judged unless tool_name is a string
# other than "" and Bash: no name, an empty one, or one that is not a string
# is judged; another tool's call is not, even when it carries a command field.
expect_rc "escape-hatch: a payload without tool_name is judged" 2 "$HOOK" '{"tool_input":{"command":"git push --force"}}'
expect_rc "escape-hatch: an empty tool_name is judged" 2 "$HOOK" '{"tool_name":"","tool_input":{"command":"git push --force"}}'
expect_rc "escape-hatch: a tool_name that is not a string is judged" 2 "$HOOK" '{"tool_name":5,"tool_input":{"command":"git push --force"}}'
expect_rc "escape-hatch: another tool's call is not judged" 0 "$HOOK" '{"tool_name":"Read","tool_input":{"command":"git push --force"}}'
# The fast path's control bytes that can change a verdict, which the case file
# cannot hold. Each is refused only because the lexer ran: \001 ends one of
# its records (the two halves of the flag are joined), \002 becomes the { that
# puts export at command position. \003 (a }, which no rule pattern contains)
# cannot change a verdict; it goes to the lexer so that STRIPPED is always what
# the lexer would print, and the budget checks below pin that.
expect_reason "escape-hatch: \\001 inside a flag goes through the lexer" "$(mkbash $'git push --forc\001e')" "force-push or mirror-push"
expect_reason "escape-hatch: \\002 before export goes through the lexer" "$(mkbash $'\002export GIT_CONFIG_KEY_0')" "an assigning builtin naming GIT_CONFIG_KEY_<n>"
# A carriage return is removed before matching, as bash removes it before
# running (SEC-IAENG-431-01): each command below is judged as the same command
# without its CRs. The payloads are JSON text with \r escapes, not $'\r' shell
# strings: Git Bash drops a raw CR when it parses a command substitution, so
# $(mkbash $'..\r..') would carry no CR there, and the check would pass for
# any hook.
CR_P='{"tool_name":"Bash","tool_input":{"command":"'
CR_S='"}}'
expect_reason "escape-hatch: a carriage return is removed before matching (1)" "${CR_P}"'true\r\ngit push --for\rce'"${CR_S}" "force-push or mirror-push"
expect_reason "escape-hatch: a carriage return is removed before matching (2)" "${CR_P}"'true\r\ngit commit --no-ver\rify -m x'"${CR_S}" "--no-verify disables"
expect_reason "escape-hatch: a carriage return is removed before matching (3)" "${CR_P}"'true\r\ngit push -\rf'"${CR_S}" "force-push or mirror-push"
expect_reason "escape-hatch: a carriage return is removed before matching (4)" "${CR_P}"'true\r\nrm -r\rf /'"${CR_S}" "recursive removal"
expect_reason "escape-hatch: a carriage return is removed before matching (5)" "${CR_P}"'git push --for\rce'"${CR_S}" "force-push or mirror-push"
expect_reason "escape-hatch: a carriage return is removed before matching (6)" "${CR_P}"'rm -r\rf /'"${CR_S}" "recursive removal"
expect_reason "escape-hatch: a carriage return is removed before matching (7)" "${CR_P}"'git config core.hooks\rPath x'"${CR_S}" "setting core.hooksPath disables"
# Inside quotes too, and in the KEEPQ view, which re-lexes the command after
# the CR is gone (code review S1): Git Bash drops a CR inside quotes as well.
expect_reason "escape-hatch: a carriage return is removed before matching (8, a quoted label list)" "${CR_P}"'gh pr edit 1 --add-label \"help wanted,size/app\rroved\"'"${CR_S}" "only the Director applies these approval labels"
# The fast path's promise, kept by the lexer: every byte value but those ten,
# a CR (which never reaches the lexer: the hook removes it first) and NUL
# (which no shell string holds) is copied unchanged. One text holds each such
# byte once, then 20,000 more drawn from them; the lexer must print it back
# exactly. A lexer that starts rewriting one of them must also add it to the
# hook's list, or this check fails.
FP_ALPHA=()
for ((fp_i = 1; fp_i < 256; fp_i++)); do
  printf -v fp_hex '%02x' "$fp_i"
  printf -v fp_ch '%b' "\\x$fp_hex"
  case "$fp_ch" in [\\\$\`\'\"\<\{$'\001\002\003\r']) continue ;; esac
  FP_ALPHA+=("$fp_ch")
done
FP_TEXT=""
for fp_ch in "${FP_ALPHA[@]}"; do FP_TEXT+="$fp_ch"; done
RANDOM=431
for ((fp_i = 0; fp_i < 20000; fp_i++)); do FP_TEXT+="${FP_ALPHA[RANDOM % ${#FP_ALPHA[@]}]}"; done
FP_TEXT+="x"
FP_GOT="$(awk -f "$HOOKS/strip-quotes.awk" <<< "$FP_TEXT")"
TOTAL=$((TOTAL + 1))
if [ "${#FP_ALPHA[@]}" -eq 244 ] && [ "$FP_GOT" = "$FP_TEXT" ]; then
  [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "escape-hatch: the lexer copies every byte outside the fast path's ten (and CR) unchanged"
else
  FAILED=$((FAILED + 1))
  printf '   FAIL  escape-hatch: the lexer copies every byte outside the fast path'"'"'s ten (and CR) unchanged (%s bytes, %s in, %s out)\n' \
    "${#FP_ALPHA[@]}" "${#FP_TEXT}" "${#FP_GOT}"
fi
# THE RULE CLASSES MATCH THE SAME BYTES AS GREP DID (SEC-IAENG-431-02). The
# hook's own functions, read from its source and run in its order (ascii_map
# over the whole text, split_into, rx_any), against grep -E on the raw bytes:
# every byte value from 1 to 255 but the line feed, for every POSIX class the
# hook names, alone and negated, with case folded and not. grep reads the
# bytes as text (-a) and keeps a CR (-U). A class the hook starts to use is
# tested without a change here. [:ascii:] is left out: it is the bash pattern
# class of the mapping itself, in no rule. A grep that cannot compile a class,
# or a class that holds no byte or every byte, fails the check, so it cannot
# pass empty.
hook_fn() { awk -v f="$1() {" 'index($0, f) == 1 { on = 1 } on { print } on && $0 == "}" { exit }' "$HOOK"; }
CB_RX="$(hook_fn rx_any)"$'\n'"$(hook_fn ascii_map)"$'\n'"$(hook_fn split_into)"
CB_CLASSES=()
read -r -d '' -a CB_CLASSES <<< "$(grep -o '\[:[a-z]*:\]' "$HOOK" | grep -vxF '[:ascii:]' | sort -u)"
CB_FILE="$(mktemp)"
for ((cb_i = 1; cb_i < 256; cb_i++)); do
  [ "$cb_i" -eq 10 ] && continue
  printf -v cb_hex '%02x' "$cb_i"
  printf -v cb_ch '%b' "\\x$cb_hex"
  printf '%s\n' "$cb_ch"
done > "$CB_FILE"
CB_LABEL="escape-hatch: rule classes match the same bytes as grep did, every byte, every class the hook names"
CB_BAD=""
TOTAL=$((TOTAL + 1))
if [ "$(grep -c -E '^(rx_any|ascii_map|split_into)\(\) \{' <<< "$CB_RX")" -ne 3 ] || [ "${#CB_CLASSES[@]}" -eq 0 ]; then
  CB_BAD=" (rx_any, ascii_map, split_into or the classes could not be read from the hook)"
else
  for cb_cls in "${CB_CLASSES[@]}"; do
    for cb_re in "^[${cb_cls}]\$" "^[^${cb_cls}]\$"; do
      for cb_fold in 0 1; do
        cb_flags=-anUE
        [ "$cb_fold" -eq 1 ] && cb_flags=-anUiE
        if ! cb_grep="$(grep "$cb_flags" -- "$cb_re" "$CB_FILE")"; then
          CB_BAD="$CB_BAD $cb_re (fold $cb_fold: grep matched nothing or failed)"
          continue
        fi
        cb_grep="$(cut -d: -f1 <<< "$cb_grep" | tr '\n' ' ')"
        cb_bash="$(
          # rx_any calls iaeng_block only on a pattern that does not compile.
          eval "$CB_RX"$'\n''iaeng_block() { exit 3; }'
          cb_all="$(< "$CB_FILE")"
          ascii_map cb_all
          split_into $'\n' "$cb_all"
          cb_n=0
          for cb_line in "${SPLIT[@]}"; do
            cb_n=$((cb_n + 1))
            rx_any "$cb_fold" "$cb_re" "$cb_line" && printf '%s ' "$cb_n"
          done
        )"
        [ "$cb_grep" = "$cb_bash" ] || CB_BAD="$CB_BAD $cb_re (fold $cb_fold)"
      done
    done
  done
fi
rm -f "$CB_FILE"
if [ -z "$CB_BAD" ]; then
  [ "$VERBOSE" -eq 1 ] && printf '   ok    %s (%s classes)\n' "$CB_LABEL" "${#CB_CLASSES[@]}"
else
  FAILED=$((FAILED + 1))
  printf '   FAIL  %s: differ on%s\n' "$CB_LABEL" "$CB_BAD"
fi
# NON-ASCII INPUT IS MAPPED ONCE, ON EVERY LINE (SEC-IAENG-431-03, code review
# F5). Two checks that name \006 itself, so that no class is involved and they
# mean the same on every platform. First, ascii_map alone: every byte from
# 0x80 to 0xFF becomes \006 and every other byte stays, on three lines, the
# trailing line breaks included. Second, the hook's own order on a text whose
# SECOND line holds 0xA0: ascii_map, split_into, then rx_any with ^a\006b$
# must match that line. A mapping that is gone, or that reaches only the first
# line, fails one of them.
AM_RAW=""
AM_WANT=""
for ((am_i = 1; am_i < 256; am_i++)); do
  [ "$am_i" -eq 10 ] && continue
  printf -v am_hex '%02x' "$am_i"
  printf -v am_ch '%b' "\\x$am_hex"
  AM_RAW+="$am_ch"
  if [ "$am_i" -lt 128 ]; then AM_WANT+="$am_ch"; else AM_WANT+=$'\006'; fi
done
AM_RAW="$AM_RAW"$'\n'"$AM_RAW"$'\n'"$AM_RAW"$'\n\n'
AM_WANT="$AM_WANT"$'\n'"$AM_WANT"$'\n'"$AM_WANT"$'\n\n'
AM_GOT="$(
  eval "$CB_RX"$'\n''iaeng_block() { exit 3; }'
  am_text="$AM_RAW"
  ascii_map am_text
  printf '%sx' "$am_text"
)"
AM_GOT="${AM_GOT%x}"
TOTAL=$((TOTAL + 1))
if [ "$AM_GOT" = "$AM_WANT" ]; then
  [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "escape-hatch: ascii_map turns every byte above 0x7F into \\006, on every line, and keeps every other byte"
else
  FAILED=$((FAILED + 1))
  printf '   FAIL  escape-hatch: ascii_map turns every byte above 0x7F into \\006, on every line, and keeps every other byte (%s bytes in, %s out, %s wanted)\n' \
    "${#AM_RAW}" "${#AM_GOT}" "${#AM_WANT}"
fi
AM_ORDER="$(
  eval "$CB_RX"$'\n''iaeng_block() { exit 3; }'
  am_text=$'x\na\240b'
  ascii_map am_text
  split_into $'\n' "$am_text"
  rx_any 0 $'^a\006b$' "${SPLIT[@]}" && printf 'mapped'
)"
TOTAL=$((TOTAL + 1))
if [ "$AM_ORDER" = mapped ]; then
  [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "escape-hatch: a byte above 0x7F on a second line reaches the rules as \\006"
else
  FAILED=$((FAILED + 1))
  printf '   FAIL  escape-hatch: a byte above 0x7F on a second line reaches the rules as \\006\n'
fi
# The same for the KEEPQ view (code review of PR #463, F7): kept_view, read
# from the hook, lexes a command whose first segment holds 0xA0, and that
# segment must come back with \006 in its place. A mapping made after the
# split leaves the byte in the segments, which no class shows on Linux.
KV_GOT="$(
  eval "$CB_RX"$'\n'"$(hook_fn run_lexer)"$'\n'"$(hook_fn kept_view)"$'\n''iaeng_block() { exit 3; }'
  LEXER="$HOOKS/strip-quotes.awk" CMD=$'gh x\240y; z' kept_view
  printf '%s|' "${#KEPT_SEGS[@]}" "${KEPT_SEGS[@]}"
)"
TOTAL=$((TOTAL + 1))
if [ "$KV_GOT" = $'2|gh x\006y| z|' ]; then
  [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "escape-hatch: the KEEPQ view is mapped before it is split"
else
  FAILED=$((FAILED + 1))
  printf '   FAIL  escape-hatch: the KEEPQ view is mapped before it is split (got %q)\n' "$KV_GOT"
fi
# The segment cap. 2,000 segments are read; 2,001 are refused, with the cap's
# own reason. Both cases are plain, so nothing else could refuse them.
SEG_AT_CAP=""
for ((seg_i = 1; seg_i < 2000; seg_i++)); do SEG_AT_CAP+="true;"; done
SEG_AT_CAP+="true"
expect_rc "escape-hatch: 2,000 segments are read" 0 "$HOOK" "$(mkbash "$SEG_AT_CAP")"
expect_reason "escape-hatch: 2,001 segments are refused" "$(mkbash "$SEG_AT_CAP;true")" "pipeline segments after expansion"
# NON-ASCII INPUT IS MAPPED ONCE, IN LINEAR TIME (SEC-IAENG-431-03). One line
# of 256 KB, U+00E9 repeated after echo, then a force-push: the call must be
# refused, for the push, within LT_BUDGET seconds, a quarter of the guard's
# 120 s timeout (the budget the Security review set; develop took 18.7 s in
# its measurement). The cap above counts segments, not bytes, so this is the
# check on the length of a line. timeout(1) stops a run that passes the
# budget; where it is missing, the elapsed time decides. The cost this pins
# showed on Git for Windows (121 s at 6745846); on Linux it may not.
LT_BUDGET=30
LT_DIR="$(mktemp -d)"
lt_s=$'\xc3\xa9'
while [ "${#lt_s}" -lt 262144 ]; do lt_s="$lt_s$lt_s"; done
printf 'echo %s; git push --force' "$lt_s" > "$LT_DIR/cmd"
jq -n --rawfile c "$LT_DIR/cmd" '{tool_name:"Bash",tool_input:{command:$c}}' > "$LT_DIR/pay"
lt_t0=$SECONDS
if command -v timeout >/dev/null 2>&1; then
  LT_OUT="$(timeout "$LT_BUDGET" bash "$HOOK" < "$LT_DIR/pay" 2>&1 >/dev/null)"
  LT_RC=$?
else
  LT_OUT="$(bash "$HOOK" < "$LT_DIR/pay" 2>&1 >/dev/null)"
  LT_RC=$?
fi
LT_S=$((SECONDS - lt_t0))
rm -rf "$LT_DIR"
TOTAL=$((TOTAL + 1))
if [ "$LT_RC" -eq 2 ] && [ "$LT_S" -le "$LT_BUDGET" ] && grep -qF "force-push or mirror-push" <<< "$LT_OUT"; then
  [ "$VERBOSE" -eq 1 ] && printf '   ok    %s (%s s)\n' "escape-hatch: a 256 KB non-ASCII line is judged within ${LT_BUDGET} s, and refused" "$LT_S"
else
  FAILED=$((FAILED + 1))
  printf '   FAIL  escape-hatch: a 256 KB non-ASCII line is judged within %s s, and refused: exit %s after %s s\n' "$LT_BUDGET" "$LT_RC" "$LT_S"
fi
# A HERE-STRING OF 65,536 TO 65,663 BYTES NEVER FINISHES ON GIT FOR WINDOWS
# (security and code reviews of PR #463), so a hook that passed a text of that
# size through one held the call until the guard's timeout. Two commands of
# 65,580 bytes, each judged within LT_BUDGET seconds. The first is allowed and
# reaches every reader the hook starts, each on a text inside the window: jq
# on the payload, the lexer and its KEEPQ mode on the command, tr on the
# stripped text, the KEEPQ view and the raw command, grep -o on the stripped
# text for commit.gpgsign, and the splitting of each. The second is refused
# for its push. On Linux the window does not hang, and both pass at once.
WS_DIR="$(mktemp -d)"
ws_check() {  # <label> <command head> <exit wanted> [<reason substring>]
  local label="$1" head="$2" want="$3" reason="${4:-}" fill=a n out rc t0 s
  n=$((65580 - ${#head} - 2))
  while [ "${#fill}" -lt "$n" ]; do fill="$fill$fill"; done
  fill="${fill:0:$n}"
  printf '%s%s\303\251' "$head" "$fill" > "$WS_DIR/cmd"
  jq -n --rawfile c "$WS_DIR/cmd" '{tool_name:"Bash",tool_input:{command:$c}}' > "$WS_DIR/pay"
  t0=$SECONDS
  if command -v timeout >/dev/null 2>&1; then
    out="$(timeout "$LT_BUDGET" bash "$HOOK" < "$WS_DIR/pay" 2>&1 >/dev/null)"
    rc=$?
  else
    out="$(bash "$HOOK" < "$WS_DIR/pay" 2>&1 >/dev/null)"
    rc=$?
  fi
  s=$((SECONDS - t0))
  TOTAL=$((TOTAL + 1))
  if [ "$(wc -c < "$WS_DIR/cmd")" -eq 65580 ] && [ "$rc" -eq "$want" ] && [ "$s" -le "$LT_BUDGET" ] \
     && { [ -z "$reason" ] || grep -qF -- "$reason" <<< "$out"; }; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s (%s s)\n' "$label" "$s"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s: exit %s after %s s, %s bytes\n' "$label" "$rc" "$s" "$(wc -c < "$WS_DIR/cmd")"
  fi
}
ws_check "escape-hatch: a 65,580-byte command that reaches every reader is judged within ${LT_BUDGET} s, and allowed" \
  'git -c commit.gpgsign=true status; gh pr edit 1 --add-label "bug"; grep GIT_CONFIG_KEY_ x; echo ' 0
ws_check "escape-hatch: a 65,580-byte force-push is judged within ${LT_BUDGET} s, and refused" \
  'git push --force; echo ' 2 "force-push or mirror-push"
rm -rf "$WS_DIR"
# A pattern bash cannot compile refuses the call rather than reading as "no
# match". A copy of the hook gains one rule whose pattern is invalid, ahead of
# the others; a plain command must then be refused with that reason.
RX_BAD="$(mktemp -d)"
cp "$HOOKS/lib.sh" "$HOOKS/strip-quotes.awk" "$RX_BAD/"
awk '{ print } index($0, "check_key() {") == 1 { print "check \"(\" || :" }' "$HOOK" > "$RX_BAD/block-escape-hatches.sh"
TOTAL=$((TOTAL + 1))
if [ "$(grep -c '^check "(" || :$' "$RX_BAD/block-escape-hatches.sh")" -ne 1 ]; then
  FAILED=$((FAILED + 1))
  printf '   FAIL  escape-hatch: could not add the invalid rule to the copy (no check_key definition found)\n'
else
  RX_OUT="$(printf '%s' "$(mkbash 'git status')" | bash "$RX_BAD/block-escape-hatches.sh" 2>&1 >/dev/null)"
  RX_RC=$?
  if [ "$RX_RC" -eq 2 ] && grep -qF "does not compile" <<< "$RX_OUT"; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "escape-hatch: a pattern that does not compile refuses the call"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  escape-hatch: a pattern that does not compile refuses the call: exit %s\n' "$RX_RC"
  fi
fi
rm -rf "$RX_BAD"
# THE PROCESS BUDGET (issue #385). Counted with recording stand-ins first on
# PATH, as the stop-gate budget is below. A plain command starts lib.sh's cat
# and one jq, and no awk; a quoted one adds the lexer's awk; an edit with a
# quoted label list adds the KEEPQ awk. The old hook started a grep per rule:
# 84 processes for `git status` (Governance/BLOCKING_HOOK_LATENCY_MEASUREMENT.md).
# A log without jq means nothing was counted, which is not a pass.
EH_BASE="$(mktemp -d)"
EH_SHIMS="$EH_BASE/shims"
EH_LOG="$EH_BASE/shims.log"
EH_SHIMS_ON_PATH="$EH_SHIMS"
command -v cygpath >/dev/null 2>&1 && EH_SHIMS_ON_PATH="$(cygpath -u "$EH_SHIMS")"
EH_CMDS="awk cat cut grep head jq sed sort tr wc"
mkdir -p "$EH_SHIMS"
for eh_cmd in $EH_CMDS; do
  eh_real="$(command -v "$eh_cmd")" || continue
  printf '#!/bin/sh\necho %s >> "%s"\nexec "%s" "$@"\n' "$eh_cmd" "$EH_LOG" "$eh_real" > "$EH_SHIMS/$eh_cmd"
  chmod +x "$EH_SHIMS/$eh_cmd"
done
# eh_budget <label> <command> <awk wanted> <most starts> [<tr wanted>]
# The tr count is checked when given: ascii_map starts one tr per text that
# holds a byte above 0x7F, and none for a text that holds none.
eh_budget() {
  local label="$1" cmd="$2" want_awk="$3" most="$4" want_tr="${5:-}" payload rc n_jq n_awk n_tr n_all seen
  TOTAL=$((TOTAL + 1))
  payload="$(mkbash "$cmd")"
  : > "$EH_LOG"
  printf '%s' "$payload" | PATH="$EH_SHIMS_ON_PATH:$PATH" bash "$HOOK" >/dev/null 2>&1
  rc=$?
  n_jq="$(grep -c '^jq$' "$EH_LOG")"
  n_awk="$(grep -c '^awk$' "$EH_LOG")"
  n_tr="$(grep -c '^tr$' "$EH_LOG")"
  n_all="$(wc -l < "$EH_LOG" | tr -d ' ')"
  if [ "$rc" -eq 0 ] && [ "$n_jq" -eq 1 ] && [ "$n_awk" -eq "$want_awk" ] && [ "$n_all" -le "$most" ] \
     && { [ -z "$want_tr" ] || [ "$n_tr" -eq "$want_tr" ]; }; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "$label"
  else
    FAILED=$((FAILED + 1))
    seen="$(sort "$EH_LOG" | uniq -c | awk '{printf "%s x%s, ", $2, $1}')"
    [ -n "$seen" ] || seen="nothing (no stand-in ran, so nothing was counted)"
    printf '   FAIL  %s: exit %s, started %s(want jq x1, awk x%s, tr x%s, at most %s of: %s)\n' \
      "$label" "$rc" "$seen" "$want_awk" "${want_tr:-any}" "$most" "$EH_CMDS"
  fi
}
eh_budget "escape-hatch: budget — a plain command starts cat and one jq, no awk" 'git status' 0 2
eh_budget "escape-hatch: budget — a plain chain of commands starts no awk" 'cd /c/x && git log --oneline -5 | head -3' 0 2
eh_budget "escape-hatch: budget — a quoted command adds the lexer" 'git commit -m "a message"' 1 3
eh_budget "escape-hatch: budget — a quoted label list adds the KEEPQ lexer" 'gh pr edit 1 --add-label "help wanted,bug"' 2 4
# Each of the ten bytes the lexer rewrites sends the command to it, alone in an
# otherwise plain command. A fast-path test that stopped naming one of them
# fails here, whether or not that byte could change a verdict.
for eh_byte in "\\" '$' '`' "'" '"' '<' '{' $'\001' $'\002' $'\003'; do
  printf -v eh_shown '%q' "$eh_byte"
  eh_budget "escape-hatch: budget — a command holding $eh_shown starts the lexer" "echo a${eh_byte}b" 1 3
done
# Each text the rules read is mapped where it is made (SEC-IAENG-431-03): the
# lexed command, the KEEPQ view, and the raw lines of check_raw. One tr per
# text that holds a byte above 0x7F; an ASCII command starts none (the plain
# budgets above). A call site that stopped mapping fails here on every
# platform.
EH_E=$'\xc3\xa9'
eh_budget "escape-hatch: budget — a plain command with a non-ASCII byte maps it once (one tr)" "echo caf${EH_E} && git status" 0 3 1
eh_budget "escape-hatch: budget — a quoted label list with a non-ASCII byte maps the lexed text and the KEEPQ view (two tr)" "gh pr edit 1 --add-label \"help wanted,caf${EH_E}\" --title caf${EH_E}" 2 6 2
eh_budget "escape-hatch: budget — check_raw maps the raw lines too (two tr)" "echo GIT_CONFIG_KEY_0 caf${EH_E}" 0 4 2
rm -rf "$EH_BASE"
# A tr, AN awk OR A grep THAT FAILS IS A COMMAND NOT READ (SEC-IAENG-431-04). A fake
# tool first on PATH, one that exits 1 and one that exits 0 and prints
# nothing: the hook must refuse, with its reason, a command that needs that
# tool. An emptied text matches no rule, so without the check the call was
# allowed.
FK_BASE="$(mktemp -d)"
FK_N=0
# fk_check <label> <tool> <fake body> <command> <reason substring>
fk_check() {
  local label="$1" tool="$2" body="$3" cmd="$4" want="$5" dir out rc
  FK_N=$((FK_N + 1))
  dir="$FK_BASE/fake$FK_N"
  mkdir -p "$dir"
  printf '#!/bin/sh\n%s\n' "$body" > "$dir/$tool"
  chmod +x "$dir/$tool"
  command -v cygpath >/dev/null 2>&1 && dir="$(cygpath -u "$dir")"
  TOTAL=$((TOTAL + 1))
  out="$(printf '%s' "$(mkbash "$cmd")" | PATH="$dir:$PATH" bash "$HOOK" 2>&1 >/dev/null)"
  rc=$?
  if [ "$rc" -eq 2 ] && grep -qF -- "$want" <<< "$out"; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "$label"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s: exit %s, want 2 with "%s"\n' "$label" "$rc" "$want"
  fi
}
FK_E=$'\xc3\xa9'
fk_check "escape-hatch: a tr that exits 1 refuses the call" tr 'exit 1' "echo caf${FK_E}; git push --force" "the byte mapping (tr) failed"
fk_check "escape-hatch: a tr that prints nothing refuses the call" tr 'cat >/dev/null; exit 0' "echo caf${FK_E}; git push --force" "the byte mapping (tr) failed"
fk_check "escape-hatch: an awk that exits 1 refuses the call (the lexer)" awk 'exit 1' 'git push --force "x"' "the lexer (awk) failed"
fk_check "escape-hatch: an awk that prints nothing refuses the call (the lexer)" awk 'cat >/dev/null; exit 0' 'git push --force "x"' "the lexer (awk) failed"
fk_check "escape-hatch: an awk that exits 1 refuses the call (the KEEPQ view)" awk 'exit 1' 'gh pr edit 1 --add-label bug' "the lexer (awk) failed"
# A tool that prints its full, correct output and then exits 1: only the exit
# status shows the failure, so these pin it apart from the output checks
# (code review of PR #463, F11). The fake runs the real tool by its path.
FK_TR="$(command -v tr)"
FK_AWK="$(command -v awk)"
fk_check "escape-hatch: a tr that maps the text, then exits 1, refuses the call" tr "\"$FK_TR\" \"\$@\"; exit 1" "echo caf${FK_E}" "the byte mapping (tr) failed"
fk_check "escape-hatch: an awk that lexes the command, then exits 1, refuses the call" awk "\"$FK_AWK\" \"\$@\"; exit 1" 'echo "hello"' "the lexer (awk) failed"
# The same for the grep -o of the commit.gpgsign value check: a grep that
# fails, one that prints nothing, and one that prints a safe option and then
# fails. Each must refuse a value the real grep shows to be unsafe.
fk_check "escape-hatch: a grep that exits 2 refuses the call (the gpgsign value check)" grep 'cat >/dev/null; exit 2' 'git -c commit.gpgsign=maybe status' "the option extraction (grep -o) failed"
fk_check "escape-hatch: a grep that prints nothing refuses the call (the gpgsign value check)" grep 'cat >/dev/null; exit 0' 'git -c commit.gpgsign=maybe status' "the option extraction (grep -o) failed"
fk_check "escape-hatch: a grep that prints a safe option, then exits 2, refuses the call" grep "cat >/dev/null; printf '%s\\n' '-c commit.gpgsign=true'; exit 2" 'git -c commit.gpgsign=maybe status' "the option extraction (grep -o) failed"
rm -rf "$FK_BASE"
expect_rc "inline-suppression: refuses a directive in code" 2 "$HOOKS/block-inline-suppression.sh" "$PAY_CODE"
expect_rc "inline-suppression: allows it in documentation"  0 "$HOOKS/block-inline-suppression.sh" "$PAY_DOC"

# A directive on line 1 of a code file LARGER than the ~64 KB pipe buffer. The
# old `printf "$TEXT" | grep -q` under pipefail let grep short-circuit the
# printf, which took SIGPIPE, which pipefail reported as no-match — so this
# exact payload was ALLOWED with no obfuscation, just size. A 64 KB source file
# is ordinary. Built via --rawfile because a multi-MB string will not fit on a
# jq command line (that failure looks like a pass). TROUBLESHOOTING X.
BIGSUP="$HERE/bigsup.tmp"
{ printf '# noqa\n'; yes 'filler line padding padding padding padding' | head -n 30000; } > "$BIGSUP"
PAY_BIG="$(jq -n --arg f "big.py" --rawfile c "$BIGSUP" '{tool_name:"Write",tool_input:{file_path:$f,content:$c}}')"
rm -f "$BIGSUP"
expect_rc "inline-suppression: refuses a directive in a >64KB payload" 2 "$HOOKS/block-inline-suppression.sh" "$PAY_BIG"
expect_rc "inline-suppression: ignores a non-edit tool"     0 "$HOOKS/block-inline-suppression.sh" '{"tool_name":"Bash","tool_input":{"command":"ls"}}'
# Unreadable is not the same as "nothing to check" (DEF-4). With jq present an
# unparseable payload left TEXT empty and the hook exited 0, allowing the write.
expect_rc "inline-suppression: an unparseable payload fails closed" 2 "$HOOKS/block-inline-suppression.sh" 'not json at all'
expect_rc "inline-suppression: a truncated JSON payload fails closed" 2 "$HOOKS/block-inline-suppression.sh" '{"tool_name":"Write","tool_input":{"file_path":"a.py","content":"x'
expect_rc "inline-suppression: empty stdin fails closed" 2 "$HOOKS/block-inline-suppression.sh" ''
expect_rc "inline-suppression: valid JSON that is not an object fails closed" 2 "$HOOKS/block-inline-suppression.sh" '[1,2]'
# jq judges a stream by its last value; two objects must not pass as one.
expect_rc "inline-suppression: two concatenated JSON objects fail closed" 2 "$HOOKS/block-inline-suppression.sh" '{"tool_name":"Bash"} {"tool_name":"Write","tool_input":{"file_path":"a.py"}}'
expect_rc "inline-suppression: a readable payload with no text to check is allowed" 0 "$HOOKS/block-inline-suppression.sh" '{"tool_name":"Write","tool_input":{"file_path":"a.py"}}'
expect_rc "inline-suppression: an empty object is readable and has nothing to check" 0 "$HOOKS/block-inline-suppression.sh" '{}'
# The patterns are read from Adapters/scripts/suppression-patterns.tsv, shared
# with check-inline-suppression.sh. One row from each of two different labels
# still blocks, so a hook that read only the first row would be caught.
PAY_JS="$(jq -n --arg c "$(printf '%s%s' '// eslint' '-disable-next-line')" '{tool_name:"Write",tool_input:{file_path:"a.ts",content:$c}}')"
PAY_TEST="$(jq -n --arg c "$(printf '%s%s' 'it.' 'skip("x", f)')" '{tool_name:"Write",tool_input:{file_path:"a.test.js",content:$c}}')"
PAY_CLEAN="$(jq -n '{tool_name:"Write",tool_input:{file_path:"a.py",content:"x = 1"}}')"
# The pattern-file and hooks/tests exemptions compare the CANONICAL path of the
# edit (a relative path resolved against the payload's cwd) with the framework's
# own files, not a suffix: a file that merely ends in the same words, or sits in
# an unrelated hooks/tests/ directory, is code (SEC-04, SEC-06).
PATFILE_ABS="$(cd "$HOOKS/../../../scripts" && pwd)/suppression-patterns.tsv"
HOOKTESTS_ABS="$HOOKS/tests"
mkpay() { jq -n --arg f "$1" --arg c "$SUPPRESSED" --arg w "${2:-}" '{tool_name:"Write",cwd:$w,tool_input:{file_path:$f,content:$c}}'; }
PAY_PATFILE="$(mkpay "$PATFILE_ABS")"
expect_rc "inline-suppression: the documentation exemption folds case (README.MD)" 0 "$HOOKS/block-inline-suppression.sh" "$(mkpay "/work/proj/README.MD")"
expect_rc "inline-suppression: a pattern from the file (JS/TS row) blocks" 2 "$HOOKS/block-inline-suppression.sh" "$PAY_JS"
expect_rc "inline-suppression: a pattern from the file (skipped-test row) blocks" 2 "$HOOKS/block-inline-suppression.sh" "$PAY_TEST"
expect_rc "inline-suppression: clean code is allowed" 0 "$HOOKS/block-inline-suppression.sh" "$PAY_CLEAN"
expect_rc "inline-suppression: a Write to the pattern file is allowed (it quotes every directive)" 0 "$HOOKS/block-inline-suppression.sh" "$PAY_PATFILE"

expect_rc "inline-suppression: the pattern file given relative to the payload cwd is allowed" 0 "$HOOKS/block-inline-suppression.sh" "$(mkpay "scripts/suppression-patterns.tsv" "$(dirname "$PATFILE_ABS")/..")"
expect_rc "inline-suppression: a bare relative path that only looks like the pattern file is code" 2 "$HOOKS/block-inline-suppression.sh" "$(mkpay "Adapters/scripts/suppression-patterns.tsv" "/nonexistent")"
expect_rc "inline-suppression: another tree's file ending in the pattern file's path is code" 2 "$HOOKS/block-inline-suppression.sh" "$(mkpay "/tmp/evil/Adapters/scripts/suppression-patterns.tsv")"
expect_rc "inline-suppression: a case-variant of the pattern file's path is code" 2 "$HOOKS/block-inline-suppression.sh" "$(mkpay "$(dirname "$PATFILE_ABS")/SUPPRESSION-PATTERNS.TSV")"
expect_rc "inline-suppression: a .. path that resolves elsewhere is code" 2 "$HOOKS/block-inline-suppression.sh" "$(mkpay "$(dirname "$PATFILE_ABS")/../scripts/../x.py")"
expect_rc "inline-suppression: this hook's own tests/ directory is exempt" 0 "$HOOKS/block-inline-suppression.sh" "$(mkpay "$HOOKTESTS_ABS/cases.sh")"
expect_rc "inline-suppression: a relative path into it, resolved against cwd, is exempt" 0 "$HOOKS/block-inline-suppression.sh" "$(mkpay "tests/cases.sh" "$HOOKS")"
expect_rc "inline-suppression: an unrelated src/hooks/tests/ directory is code" 2 "$HOOKS/block-inline-suppression.sh" "$(mkpay "/work/proj/src/hooks/tests/x.sh")"
expect_rc "inline-suppression: a .. escape out of tests/ is code" 2 "$HOOKS/block-inline-suppression.sh" "$(mkpay "$HOOKTESTS_ABS/../x.sh")"
# Fail closed when the pattern file is missing. The hook is copied into a
# scratch tree of the same shape with and without the data file, and the SAME
# clean payload is run against both: a missing list must be refused, and the
# copy that has it must allow the edit, or the refusal proves only that the
# copy is broken.
SCRATCH="$(mktemp -d)"
mkdir -p "$SCRATCH/Adapters/ai-runtimes/claude-code/hooks" "$SCRATCH/Adapters/scripts"
cp "$HOOKS/block-inline-suppression.sh" "$HOOKS/lib.sh" "$SCRATCH/Adapters/ai-runtimes/claude-code/hooks/"
expect_rc "inline-suppression: pattern file missing fails closed" 2 "$SCRATCH/Adapters/ai-runtimes/claude-code/hooks/block-inline-suppression.sh" "$PAY_CLEAN"
cp "$HOOKS/../../../scripts/suppression-patterns.tsv" "$SCRATCH/Adapters/scripts/"
expect_rc "inline-suppression: the same copy with the pattern file allows clean code" 0 "$SCRATCH/Adapters/ai-runtimes/claude-code/hooks/block-inline-suppression.sh" "$PAY_CLEAN"

# THE EDIT GUARD'S FAST PATHS (WU-IAENG-444). One jq reads every field, one
# cygpath converts every path, and one grep gets every pattern; anything they
# cannot judge exactly as before goes to the code that judged it before. The
# checks below hold each fast path to that: a refusal names the row that
# fired, a row that is malformed or does not compile is refused as before,
# and a field the one read cannot reproduce is judged as before.
IS_HOOK="$HOOKS/block-inline-suppression.sh"
is_pay() { jq -n --arg f "${2:-a.py}" --arg c "$1" '{tool_name:"Write",tool_input:{file_path:$f,content:$c}}'; }
# is_reason <label> <hook> <payload> <substring> — refused, with the substring
# in the "iaeng: BLOCKED — " line.
is_reason() {
  local label="$1" hook="$2" payload="$3" want="$4" out rc
  TOTAL=$((TOTAL + 1))
  out="$(printf '%s' "$payload" | bash "$hook" 2>&1 >/dev/null)"
  rc=$?
  if [ "$rc" -eq 2 ] && printf '%s\n' "$out" | sed -n 's/^iaeng: BLOCKED — //p' | grep -qF -- "$want"; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "$label"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s: exit %s, want 2 with "%s"\n' "$label" "$rc" "$want"
    printf '%s\n' "$out" | sed 's/^/         | /'
  fi
}
# One refusal per row of the pattern file, each named by its own label: one
# grep reads every pattern, so a pattern it dropped would pass its directive.
IS_EXC="$(printf '%s%s' 'exc' 'ept:')"
is_reason "inline-suppression: the python row refuses, by its label" "$IS_HOOK" "$PAY_CODE" "inline suppression: python-lint-suppression"
is_reason "inline-suppression: the JS/TS row refuses, by its label" "$IS_HOOK" "$PAY_JS" "inline suppression: js-ts-suppression"
is_reason "inline-suppression: the other-suppression row refuses, by its label" "$IS_HOOK" "$(is_pay "$(printf '%s%s' 'x = 1  #no' 'sec')")" "inline suppression: other-suppression"
is_reason "inline-suppression: the skipped-test row refuses, by its label" "$IS_HOOK" "$PAY_TEST" "inline suppression: skipped-or-focused-test"
is_reason "inline-suppression: the swallowed-exception row refuses, by its label" "$IS_HOOK" "$(is_pay "$(printf 'try:\n    f()\n%s\n    raise\n' "$IS_EXC")")" "inline suppression: swallowed-exception"
# The text values are read one per line, as before: a whole-line rule still
# matches the second edit of a MultiEdit when the first does not end its line.
is_reason "inline-suppression: each MultiEdit text starts its own line" "$IS_HOOK" \
  "$(jq -n --arg s "$IS_EXC" '{tool_name:"MultiEdit",tool_input:{file_path:"a.py",edits:[{old_string:"a",new_string:"x = 1"},{old_string:"b",new_string:$s}]}}')" \
  "inline suppression: swallowed-exception"
# The one grep folds case, as each per-row grep does: without its -i, an
# upper-case directive matched no pattern there and was allowed before the
# per-row loop could refuse it. And the text is everything after the read's
# fourth separator, not after its last: a separator inside the text, after a
# directive, must leave the directive in the text that is read (F2 of the
# Security review of PR #487).
is_reason "inline-suppression: an upper-case directive is refused, by its label" "$IS_HOOK" \
  "$(is_pay "$(printf 'x = 1  #%s' ' NOQA')")" "inline suppression: python-lint-suppression"
is_reason "inline-suppression: a unit separator in the text after a directive leaves it in the text" "$IS_HOOK" \
  "$(is_pay "$(printf 'x = 1  #%s\037y = 2' ' noqa')")" "inline suppression: python-lint-suppression"
# A field the one jq read cannot carry is judged as before. The path's trailing
# line break was stripped by its command substitution, so "a.md<LF>" is read as
# documentation, as it was; a \037 inside a path is the read's own separator.
# Both are judged as develop judged them, which allows them, a .md path; a
# verdict change here would be a decision of its own.
expect_rc "inline-suppression: a path ending in a line break is judged as before (a.md)" 0 "$IS_HOOK" \
  "$(jq -n --arg c "$SUPPRESSED" '{tool_name:"Write",tool_input:{file_path:"a.md\n",content:$c}}')"
expect_rc "inline-suppression: a path holding the read's separator is judged as before (ends .md)" 0 "$IS_HOOK" \
  "$(jq -n --arg c "$SUPPRESSED" '{tool_name:"Write",tool_input:{file_path:"a.py\u001fb.md",content:$c}}')"
# The pattern file's path with a trailing CR: on Git for Windows the per-path
# cygpath's command substitution strips the CR with the line feed, so this is
# the pattern file and allowed; with no cygpath the CR stays, and it is code.
# The one cygpath for every path must not change that.
IS_CR_WANT=2
command -v cygpath >/dev/null 2>&1 && IS_CR_WANT=0
expect_rc "inline-suppression: the pattern file's path with a trailing CR is judged as before" "$IS_CR_WANT" "$IS_HOOK" \
  "$(jq -n --arg f "$PATFILE_ABS" --arg c "$SUPPRESSED" '{tool_name:"Write",tool_input:{file_path:($f + "\r"),content:$c}}')"
# The same for a cwd: tests/ followed by a CR names no directory, so cygpath
# keeps the CR it was given, where the per-path command substitution strips it.
# A bare name resolved against that cwd is in tests/ only if the CR goes.
expect_rc "inline-suppression: a cwd of tests/ with a trailing CR is judged as before" "$IS_CR_WANT" "$IS_HOOK" \
  "$(jq -n --arg w "$HOOKTESTS_ABS" --arg c "$SUPPRESSED" '{tool_name:"Write",cwd:($w + "\r"),tool_input:{file_path:"cases.sh",content:$c}}')"
# A CR inside a segment of the file path, before its last one (F1 of the
# Security review of PR #487). `local args=("$FILE")` dropped it on Git for
# Windows' bash 5.3.9, so the one cygpath's CR guard never saw it, and
# <hooks>/tests<CR>/x.sh was read as a file in tests/ and allowed. tests<CR>
# is not tests, with cygpath or without, so it is code on every platform, as
# it was: with no cwd, with one, and the same for the pattern file's directory.
IS_JS="$(printf '%s%s' '// eslint' '-disable-next-line')"
is_reason "inline-suppression: a path into tests<CR>/ is code, with no cwd" "$IS_HOOK" \
  "$(jq -n --arg f "$HOOKTESTS_ABS" --arg c "$IS_JS" '{tool_name:"Write",tool_input:{file_path:($f + "\r/x.sh"),content:$c}}')" \
  "inline suppression: js-ts-suppression"
is_reason "inline-suppression: a path into tests<CR>/ is code, with a cwd" "$IS_HOOK" \
  "$(jq -n --arg f "$HOOKTESTS_ABS" --arg w "$HOOKS" --arg c "$IS_JS" '{tool_name:"Write",cwd:$w,tool_input:{file_path:($f + "\r/x.sh"),content:$c}}')" \
  "inline suppression: js-ts-suppression"
is_reason "inline-suppression: the pattern file's name under scripts<CR>/ is code" "$IS_HOOK" \
  "$(jq -n --arg d "$(dirname "$PATFILE_ABS")" --arg c "$SUPPRESSED" '{tool_name:"Write",tool_input:{file_path:($d + "\r/suppression-patterns.tsv"),content:$c}}')" \
  "inline suppression: python-lint-suppression"
# The path exemptions are looked at only when the file path, the payload's cwd
# or, without a cwd, the working directory names tests or the pattern file.
# Each of the three can be the only one that does: a bare file name resolved
# against a cwd inside tests/, and the same with no cwd, from a working
# directory inside tests/. Both are exempt, as before.
expect_rc "inline-suppression: a bare name resolved against a cwd inside tests/ is exempt" 0 "$IS_HOOK" "$(mkpay "cases.sh" "$HOOKTESTS_ABS")"
TOTAL=$((TOTAL + 1))
if (cd "$HOOKTESTS_ABS" && printf '%s' "$(is_pay "$SUPPRESSED" cases.sh)" | bash "$IS_HOOK" >/dev/null 2>&1); then
  [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "inline-suppression: a bare name with no cwd, run from inside tests/, is exempt"
else
  FAILED=$((FAILED + 1))
  printf '   FAIL  %s\n' "inline-suppression: a bare name with no cwd, run from inside tests/, is exempt: refused"
fi
# A pattern file that one grep cannot judge goes to the per-row loop, which
# refuses as before: a row that does not compile, a row without a TAB, a row
# with an empty label, a row with an empty pattern, each after the real rows
# and with clean code. The empty label's pattern matches nothing in that code:
# kept on the fast path, it would let one grep allow the edit, where the
# per-row loop refuses the row (F1(c) of the Code Review of PR #487).
IS_SCR="$(mktemp -d)"
mkdir -p "$IS_SCR/Adapters/ai-runtimes/claude-code/hooks" "$IS_SCR/Adapters/scripts"
cp "$IS_HOOK" "$HOOKS/lib.sh" "$IS_SCR/Adapters/ai-runtimes/claude-code/hooks/"
IS_COPY="$IS_SCR/Adapters/ai-runtimes/claude-code/hooks/block-inline-suppression.sh"
for is_row in $'bad-regex\t(' 'no-tab-row' $'\tzzqqzz' $'empty-pattern\t'; do
  # The blank line ends the file's last row, which may have no line feed.
  { cat "$HOOKS/../../../scripts/suppression-patterns.tsv"; printf '\n%s\n' "$is_row"; } > "$IS_SCR/Adapters/scripts/suppression-patterns.tsv"
  case "$is_row" in
    bad-regex*) is_reason "inline-suppression: a pattern grep cannot compile is refused" "$IS_COPY" "$PAY_CLEAN" "holds a pattern grep cannot compile" ;;
    no-tab*) is_reason "inline-suppression: a row without a TAB is refused" "$IS_COPY" "$PAY_CLEAN" "malformed row in suppression-patterns.tsv (no TAB)" ;;
    $'\t'*) is_reason "inline-suppression: a row with an empty label is refused" "$IS_COPY" "$PAY_CLEAN" "(empty label or pattern)" ;;
    *) is_reason "inline-suppression: a row with an empty pattern is refused" "$IS_COPY" "$PAY_CLEAN" "(empty label or pattern)" ;;
  esac
done
rm -rf "$IS_SCR"
# A TEXT OF 65,536 TO 65,663 BYTES (WU-IAENG-444). The guard gave its text to
# grep through a here-string, which never finishes on Git for Windows in that
# window, so such an edit waited for the guard's 120 s timeout. Two texts of
# 65,600 bytes, judged within LT_BUDGET seconds: clean code allowed, and a
# directive on the first line refused for it. On Linux the window does not
# hang, and both pass at once.
IS_WS="$(mktemp -d)"
is_ws() {  # <label> <first line> <exit wanted>
  local label="$1" head="$2" want="$3" fill=a n rc t0 s
  n=$((65600 - ${#head} - 1))
  while [ "${#fill}" -lt "$n" ]; do fill="$fill$fill"; done
  printf '%s\n%s' "$head" "${fill:0:$n}" > "$IS_WS/text"
  jq -n --rawfile c "$IS_WS/text" '{tool_name:"Write",tool_input:{file_path:"a.py",content:$c}}' > "$IS_WS/pay"
  t0=$SECONDS
  if command -v timeout >/dev/null 2>&1; then
    timeout "$LT_BUDGET" bash "$IS_HOOK" < "$IS_WS/pay" >/dev/null 2>&1
    rc=$?
  else
    bash "$IS_HOOK" < "$IS_WS/pay" >/dev/null 2>&1
    rc=$?
  fi
  s=$((SECONDS - t0))
  TOTAL=$((TOTAL + 1))
  if [ "$(wc -c < "$IS_WS/text")" -eq 65600 ] && [ "$rc" -eq "$want" ] && [ "$s" -le "$LT_BUDGET" ]; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s (%s s)\n' "$label" "$s"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s: exit %s after %s s, %s bytes\n' "$label" "$rc" "$s" "$(wc -c < "$IS_WS/text")"
  fi
}
is_ws "inline-suppression: a 65,600-byte clean text is judged within ${LT_BUDGET} s, and allowed" 'x = 1' 0
is_ws "inline-suppression: a 65,600-byte text with a directive is judged within ${LT_BUDGET} s, and refused" "$SUPPRESSED" 2
rm -rf "$IS_WS"
# THE EDIT GUARD'S PROCESS BUDGET (WU-IAENG-444). Counted with recording
# stand-ins first on PATH, as the escape-hatch budget above. Before, a clean
# edit started five jq (the object check, three fields, the text), one grep per
# row of the pattern file and, on Windows, four cygpath: 45 processes per call
# (Governance/BLOCKING_HOOK_LATENCY_MEASUREMENT.md). Now one jq, one grep and
# at most one cygpath; a refusal adds the per-row greps up to the row that
# fires. A log without jq means nothing was counted, which is not a pass.
IB_BASE="$(mktemp -d)"
IB_SHIMS="$IB_BASE/shims"
IB_LOG="$IB_BASE/shims.log"
IB_SHIMS_ON_PATH="$IB_SHIMS"
command -v cygpath >/dev/null 2>&1 && IB_SHIMS_ON_PATH="$(cygpath -u "$IB_SHIMS")"
IB_CMDS="awk cat cygpath grep jq sed tr"
IB_CYG=0
command -v cygpath >/dev/null 2>&1 && IB_CYG=1
mkdir -p "$IB_SHIMS"
for ib_cmd in $IB_CMDS; do
  ib_real="$(command -v "$ib_cmd")" || continue
  printf '#!/bin/sh\necho %s >> "%s"\nexec "%s" "$@"\n' "$ib_cmd" "$IB_LOG" "$ib_real" > "$IB_SHIMS/$ib_cmd"
  chmod +x "$IB_SHIMS/$ib_cmd"
done
# ib_budget <label> <payload> <exit wanted> <grep wanted> <cygpath wanted where it exists>
ib_budget() {
  local label="$1" payload="$2" want_rc="$3" want_grep="$4" want_cyg="$5" rc n_jq n_grep n_cyg n_all seen
  [ "$IB_CYG" -eq 1 ] || want_cyg=0
  TOTAL=$((TOTAL + 1))
  : > "$IB_LOG"
  printf '%s' "$payload" | PATH="$IB_SHIMS_ON_PATH:$PATH" bash "$IS_HOOK" >/dev/null 2>&1
  rc=$?
  n_jq="$(grep -c '^jq$' "$IB_LOG")"
  n_grep="$(grep -c '^grep$' "$IB_LOG")"
  n_cyg="$(grep -c '^cygpath$' "$IB_LOG")"
  n_all="$(wc -l < "$IB_LOG" | tr -d ' ')"
  if [ "$rc" -eq "$want_rc" ] && [ "$n_jq" -eq 1 ] && [ "$n_grep" -eq "$want_grep" ] && [ "$n_cyg" -eq "$want_cyg" ] \
     && [ "$n_all" -eq $((2 + want_grep + want_cyg)) ]; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "$label"
  else
    FAILED=$((FAILED + 1))
    seen="$(sort "$IB_LOG" | uniq -c | awk '{printf "%s x%s, ", $2, $1}')"
    [ -n "$seen" ] || seen="nothing (no stand-in ran, so nothing was counted)"
    printf '   FAIL  %s: exit %s, started %s(want exit %s, cat x1, jq x1, grep x%s, cygpath x%s, of: %s)\n' \
      "$label" "$rc" "$seen" "$want_rc" "$want_grep" "$want_cyg" "$IB_CMDS"
  fi
}
ib_budget "inline-suppression: budget — clean code starts cat, one jq and one grep" "$PAY_CLEAN" 0 1 0
ib_budget "inline-suppression: budget — clean code with a cwd converts no path" \
  "$(jq -n '{tool_name:"Edit",cwd:"/work/proj",tool_input:{file_path:"src/a.ts",old_string:"a",new_string:"const a = 1;"}}')" 0 1 0
ib_budget "inline-suppression: budget — documentation starts cat and one jq" "$PAY_DOC" 0 0 0
ib_budget "inline-suppression: budget — a refusal on the first row adds that row's grep" "$PAY_CODE" 2 2 0
ib_budget "inline-suppression: budget — a path that names tests converts every path in one cygpath" \
  "$(jq -n '{tool_name:"Edit",cwd:"/work/proj",tool_input:{file_path:"src/tests/a.ts",old_string:"a",new_string:"const a = 1;"}}')" 0 1 1
ib_budget "inline-suppression: budget — the tests/ directory itself is exempt after one cygpath" "$(mkpay "$HOOKTESTS_ABS/cases.sh")" 0 0 1
rm -rf "$IB_BASE" "$SCRATCH"

expect_rc "stop-gate: yields to its own loop guard"        0 "$HOOKS/stop-gate.sh"                '{"stop_hook_active":true}'

# --- Lexer ------------------------------------------------------------------
# The lexer decides what the rules ever see, so it is checked directly: text
# inside quotes must not reach them, text inside a command substitution must,
# and a lone quoted flag must.

echo "== strip-quotes.awk"

LEXER_CASES="$HERE/lexer-cases.tsv"
[ -f "$LEXER_CASES" ] || { echo "run.sh: $LEXER_CASES is missing" >&2; exit 2; }

lex_run=0
while IFS=$'\t' read -r label input needle want; do
  case "${label:-}" in ''|'#'*) continue ;; esac
  [ -n "${want:-}" ] || continue
  lex_run=$((lex_run + 1))
  TOTAL=$((TOTAL + 1))

  # %b expands the \n the case file uses to keep each case on one line.
  got="$(printf '%b\n' "$input" | awk -f "$HOOKS/strip-quotes.awk")"
  case "$got" in
    *"$needle"*) found=yes ;;
    *)           found=no ;;
  esac

  if [ "$found" = "$want" ]; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "$label"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s: expected "%s" present=%s, got [%s]\n' "$label" "$needle" "$want" "$got"
  fi
done < "$LEXER_CASES"

if [ "$lex_run" -eq 0 ]; then
  echo "   FAIL  $LEXER_CASES yielded no cases — the file is empty, or its tab separators were lost." >&2
  FAILED=$((FAILED + 1))
  TOTAL=$((TOTAL + 1))
else
  printf '   %s cases\n' "$lex_run"
fi

# --- SESSION_STATE freshness (session-start.sh, stop-gate.sh) ---------------
# The cases above feed a fixed JSON payload to a hook and check its exit code
# — enough for rules that read only the tool call. This rule reads the
# filesystem (SESSION_STATE.md's mtime, HEAD's commit time), so each case
# below builds one throwaway git repository under `mktemp -d`, points
# CLAUDE_PROJECT_DIR at it, runs the hook, and is removed with the rest of
# SSBASE at the end of this section — nothing here is committed or kept.

echo "== SESSION_STATE freshness"

STOPGATE="$HOOKS/stop-gate.sh"
SESSTART="$HOOKS/session-start.sh"
SSBASE="$(mktemp -d)"

# ss_repo <name>  — a throwaway repo with one commit, under $SSBASE/<name>.
ss_repo() {
  local dir="$SSBASE/$1"
  mkdir -p "$dir/.ia-engineering"
  git -C "$dir" init -q
  git -C "$dir" config user.email t@t.com
  git -C "$dir" config user.name t
  git -C "$dir" config commit.gpgsign false
  echo a > "$dir/f.txt"
  git -C "$dir" add f.txt
  git -C "$dir" commit -qm init >/dev/null
  printf '%s' "$dir"
}

# SS_BOUND — the prefix that stops a hook run after 25 s, so that a run which
# loops or stalls fails its check instead of the suite (CR-469-16, CR-479-03).
# GNU timeout only (CR-479-04): `command -v timeout` alone can find Windows'
# own timeout.exe, which takes no command. Without GNU timeout, no limit.
SS_BOUND=()
case "$(timeout --version 2>/dev/null)" in
  *coreutils*) SS_BOUND=(timeout 25) ;;
esac

# ss_run <dir> <hook> [stdin [bounded]]  — sets SS_OUT (stdout+stderr) and
# SS_RC. A fourth argument, any word, runs the hook under SS_BOUND.
ss_run() {
  local dir="$1" hook="$2" stdin="${3:-{\}}" run=(bash)
  [ -n "${4:-}" ] && run=(${SS_BOUND[@]+"${SS_BOUND[@]}"} bash)
  # XDG_CACHE_HOME: session-start.sh keeps its drift result in the user's
  # cache (WU-IAENG-359); a test run must never write there.
  SS_OUT="$( (export CLAUDE_PROJECT_DIR="$dir" XDG_CACHE_HOME="$SSBASE/cache"; printf '%s' "$stdin" | "${run[@]}" "$hook") 2>&1 )"
  SS_RC=$?
}

# ss_check_rc <label> <want_rc>  — checks $SS_RC from the most recent ss_run.
ss_check_rc() {
  local label="$1" want="$2"
  TOTAL=$((TOTAL + 1))
  if [ "$SS_RC" -eq "$want" ]; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s (exit %s)\n' "$label" "$SS_RC"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s: want exit %s, got %s\n' "$label" "$want" "$SS_RC"
    [ "$VERBOSE" -eq 1 ] && printf '%s\n' "$SS_OUT" | sed 's/^/         /'
  fi
}

# ss_check_has <label> <yes|no> <needle>  — checks $SS_OUT from the most
# recent ss_run contains (yes) or does not contain (no) needle.
ss_check_has() {
  local label="$1" want="$2" needle="$3" found=no
  TOTAL=$((TOTAL + 1))
  case "$SS_OUT" in
    *"$needle"*) found=yes ;;
  esac
  if [ "$found" = "$want" ]; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "$label"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s: expected "%s" present=%s, got present=%s\n' "$label" "$needle" "$want" "$found"
  fi
}

# --- fixtures -----------------------------------------------------------
# "stale": header and mtime both 1 January 2020 — behind any HEAD made today.
STALE="$(ss_repo stale)"
{
  echo '# SESSION STATE — test'
  echo '_Last updated: 1 January 2020, morning by Tester_'
  echo '## Where the Project Stands'
  echo 'x'
} > "$STALE/.ia-engineering/SESSION_STATE.md"
touch -t 202001010000 "$STALE/.ia-engineering/SESSION_STATE.md"

# "fresh": header and mtime both after the repo's one commit.
FRESH="$(ss_repo fresh)"
{
  echo '# SESSION STATE — test'
  echo '_Last updated: 24 September 2026, afternoon by Tester_'
  echo '## Where the Project Stands'
  echo 'x'
} > "$FRESH/.ia-engineering/SESSION_STATE.md"
touch "$FRESH/.ia-engineering/SESSION_STATE.md"

# "missing": no SESSION_STATE.md at all.
MISSING="$(ss_repo missing)"

# "claude-present": has a CLAUDE.md — the pre-existing, unconditional line
# must be unchanged (other tests may assert it).
CLAUDEPRESENT="$(ss_repo claude-present)"
echo '# CLAUDE' > "$CLAUDEPRESENT/CLAUDE.md"

# "claude-template": no CLAUDE.md, but the repo itself satisfies
# iaeng_framework_root (a Core/AGENT_CONDUCT.md of its own) and carries
# Templates/PROJECT_CLAUDE.md — the "template found" branch.
CLAUDETEMPLATE="$(ss_repo claude-template)"
mkdir -p "$CLAUDETEMPLATE/Core" "$CLAUDETEMPLATE/Templates"
echo 'placeholder' > "$CLAUDETEMPLATE/Core/AGENT_CONDUCT.md"
echo 'placeholder' > "$CLAUDETEMPLATE/Templates/PROJECT_CLAUDE.md"

# "state-template": no SESSION_STATE.md, but the repo satisfies
# iaeng_framework_root and carries Templates/SESSION_STATE.md — the branch
# where both hooks name Adapters/scripts/create-session-state.sh (#218).
STATETEMPLATE="$(ss_repo state-template)"
mkdir -p "$STATETEMPLATE/Core" "$STATETEMPLATE/Templates"
echo 'placeholder' > "$STATETEMPLATE/Core/AGENT_CONDUCT.md"
echo 'placeholder' > "$STATETEMPLATE/Templates/SESSION_STATE.md"

# "unparsable": a header with no recognisable "DD Month YYYY".
UNPARSABLE="$(ss_repo unparsable)"
echo '_Last updated: some day by Tester_' > "$UNPARSABLE/.ia-engineering/SESSION_STATE.md"
touch "$UNPARSABLE/.ia-engineering/SESSION_STATE.md"

# "stale-header": mtime is current (after HEAD — not behind), but the header
# text inside was never refreshed. Isolates Warning 2 from Warning 1.
STALEHDR="$(ss_repo stale-header)"
echo '_Last updated: 1 January 2020, morning by Tester_' > "$STALEHDR/.ia-engineering/SESSION_STATE.md"
touch "$STALEHDR/.ia-engineering/SESSION_STATE.md"

# "big": a SESSION_STATE of about 80,000 characters. The file has no size
# limit (Director decision, 22 October 2026: it is the agent's memory and
# may keep history), so the hook must not warn about its size — and must
# still read it to the end: the Next Step sits after the long history.
BIG="$(ss_repo big)"
{
  echo '_Last updated: 24 September 2026, afternoon by Tester_'
  echo '## Where the Project Stands'
  yes 'padding padding padding padding padding' | head -n 2000
  echo '## Next Step'
  echo 'resume after a very long history'
} > "$BIG/.ia-engineering/SESSION_STATE.md"
BIG_CHARS="$(wc -c < "$BIG/.ia-engineering/SESSION_STATE.md" | tr -d '[:space:]')"
touch "$BIG/.ia-engineering/SESSION_STATE.md"

# "dirty": stale SESSION_STATE, plus an uncommitted change to a tracked file —
# the pre-existing tracked-changes gate must still win, unchanged.
DIRTY="$(ss_repo dirty)"
cp "$STALE/.ia-engineering/SESSION_STATE.md" "$DIRTY/.ia-engineering/SESSION_STATE.md"
touch -t 202001010000 "$DIRTY/.ia-engineering/SESSION_STATE.md"
echo b >> "$DIRTY/f.txt"

# "nogit": SESSION_STATE present and stale, but the directory is not a git
# repository at all — the fail-safe path.
NOGIT="$SSBASE/nogit"
mkdir -p "$NOGIT/.ia-engineering"
echo '_Last updated: 1 January 2020, morning by Tester_' > "$NOGIT/.ia-engineering/SESSION_STATE.md"
touch -t 202001010000 "$NOGIT/.ia-engineering/SESSION_STATE.md"

# ss_repo_future_head <name>  — like ss_repo, but HEAD's one commit is dated
# a day in the future: a clock-skewed or deliberately forward-dated commit.
# Built with the raw "<epoch> <tz>" form git accepts for *_DATE, so this
# needs only `date +%s` (portable) — no `date -d`.
ss_repo_future_head() {
  local dir="$SSBASE/$1" future
  mkdir -p "$dir/.ia-engineering"
  git -C "$dir" init -q
  git -C "$dir" config user.email t@t.com
  git -C "$dir" config user.name t
  git -C "$dir" config commit.gpgsign false
  echo a > "$dir/f.txt"
  git -C "$dir" add f.txt
  future="$(( $(date +%s) + 86400 )) +0000"
  GIT_COMMITTER_DATE="$future" GIT_AUTHOR_DATE="$future" git -C "$dir" commit -qm init >/dev/null
  printf '%s' "$dir"
}

# "skew": HEAD dated a day from now; SESSION_STATE touched with a PLAIN
# `touch` — exactly what a real edit does, unlike an earlier version of this
# fixture that used `touch -d '+1 hour'` to keep mtime artificially ahead of
# "now". That version passed for the wrong reason: a first fix clamped
# HEAD's future time at a live-read "now" and kept comparing, which this
# fixture could not catch (mtime was always ahead of the clamp by
# construction) but review did — a real `touch`, checked a moment later,
# still failed, because "now" moves forward on every invocation while mtime
# stays fixed. The fix this now proves is different: a future HEAD_TS is
# never compared against mtime at all, so a plain touch passes regardless of
# how much real time elapses before the check runs.
SKEW="$(ss_repo_future_head skew)"
{
  echo '_Last updated: 24 September 2026, afternoon by Tester_'
  echo '## Where the Project Stands'
  echo 'x'
} > "$SKEW/.ia-engineering/SESSION_STATE.md"
touch "$SKEW/.ia-engineering/SESSION_STATE.md"

# "skew-old": same future-dated HEAD, but SESSION_STATE's mtime is a fixed,
# ordinary date in the past — as real and "un-fresh" as a file gets. This is
# the case that proves the gate STAYS unblocked no matter how much time has
# passed or how old the file looks: since a future HEAD_TS is never used as
# a comparison partner at all, mtime's own age is irrelevant here. Chosen
# over an actual multi-second sleep in the test (which a slow CI box would
# pay on every run) — the mechanism this proves is identical: the gate does
# not silently re-open on elapsed real time.
SKEWOLD="$(ss_repo_future_head skew-old)"
echo '_Last updated: 1 January 2020, morning by Tester_' > "$SKEWOLD/.ia-engineering/SESSION_STATE.md"
touch -t 202001010000 "$SKEWOLD/.ia-engineering/SESSION_STATE.md"

# "no-datecmd-header": header "9 September 2026" (the reviewer's own
# example), mtime fixed later — proves the header-staleness check (Warning
# 2 / lib.sh's iaeng_ymd_from_header_date) works without `date -d` at all,
# via a fixed date pair rather than relying on the real clock ever being
# after 9 September 2026.
NODATECMD="$(ss_repo no-datecmd-header)"
echo '_Last updated: 9 September 2026, morning by Tester_' > "$NODATECMD/.ia-engineering/SESSION_STATE.md"
touch -t 202609240930 "$NODATECMD/.ia-engineering/SESSION_STATE.md"

# --- stop-gate.sh --------------------------------------------------------

ss_run "$STALE" "$STOPGATE"
ss_check_rc   "stop-gate: blocks when SESSION_STATE is older than HEAD" 2
ss_check_has  "stop-gate: block message names the reason" yes "behind the repository"

ss_run "$FRESH" "$STOPGATE"
ss_check_rc   "stop-gate: passes when SESSION_STATE is newer than HEAD" 0

ss_run "$MISSING" "$STOPGATE"
ss_check_rc   "stop-gate: passes (non-blocking) when SESSION_STATE is missing" 0
ss_check_has  "stop-gate: reminds when SESSION_STATE is missing" yes "does not exist"
ss_check_has  "stop-gate: the reminder names the helper that creates it (#218)" yes "the framework's Adapters/scripts/create-session-state.sh"

ss_run "$STATETEMPLATE" "$STOPGATE"
ss_check_rc   "stop-gate: missing SESSION_STATE with the framework found — still not blocking" 0
ss_check_has  "stop-gate: framework found — the reminder gives the helper as a command from the project root (#218, #417)" yes "from the project root, run ./Adapters/scripts/create-session-state.sh, which writes"

ss_run "$STALE" "$STOPGATE" '{"stop_hook_active":true}'
ss_check_rc   "stop-gate: loop guard still yields even when SESSION_STATE is stale" 0

ss_run "$DIRTY" "$STOPGATE"
ss_check_rc   "stop-gate: uncommitted tracked changes still block first" 2
ss_check_has  "stop-gate: dirty-tree message unchanged by the new gate" yes "uncommitted changes"

# ss_check_silent <label>  — the most recent ss_run exited 0 and printed nothing.
ss_check_silent() {
  TOTAL=$((TOTAL + 1))
  if [ "$SS_RC" -eq 0 ] && [ -z "$SS_OUT" ]; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "$1"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s: want exit 0 and no output, got exit %s and [%s]\n' "$1" "$SS_RC" "$(printf '%s' "$SS_OUT" | head -c 200)"
  fi
}

ss_run "$NOGIT" "$STOPGATE"
ss_check_rc   "stop-gate: fail-safe — not a git repo does not block" 0
# Outside a git directory the gate says nothing at all: no reminder, no
# "cannot verify", on every stop (WU-IAENG-410: git status, then rev-parse).
ss_check_silent "stop-gate: not a git repo — exits without a word"

ss_run "$SKEW" "$STOPGATE"
ss_check_rc   "stop-gate: a future-dated HEAD commit does not block a freshly-touched state (clock skew)" 0
ss_check_has  "stop-gate: clock-skew message names HEAD's date, not the behind-repository message" yes "dated after the system clock"
ss_check_has  "stop-gate: clock-skew case does not print the behind-repository message" no "is behind the repository"

ss_run "$SKEWOLD" "$STOPGATE"
ss_check_rc   "stop-gate: stays unblocked under clock skew even with an old, real mtime" 0
ss_check_has  "stop-gate: old-mtime clock-skew case still names the reason" yes "dated after the system clock"

# A SESSION_STATE.md whose mtime is not a non-negative integer, here one
# before 1970 (date -r prints a negative number), gives no value: the gate
# says it cannot verify and does not block, as lib.sh's helper always did.
# Where touch or the filesystem cannot set such a mtime, the case is said
# to be skipped, with the reason, and counts neither way.
PRE1970="$(ss_repo pre1970)"
echo '_Last updated: 1 January 1960_' > "$PRE1970/.ia-engineering/SESSION_STATE.md"
touch -t 196001010000 "$PRE1970/.ia-engineering/SESSION_STATE.md" 2>/dev/null
case "$(date -r "$PRE1970/.ia-engineering/SESSION_STATE.md" +%s 2>/dev/null)" in
  -[0-9]*)
    ss_run "$PRE1970" "$STOPGATE"
    ss_check_rc   "stop-gate: a pre-1970 SESSION_STATE mtime — not blocking" 0
    ss_check_has  "stop-gate: a pre-1970 SESSION_STATE mtime — says it cannot verify" yes "could not determine"
    ;;
  *) printf '   skip  %s\n' "stop-gate: a pre-1970 SESSION_STATE mtime — touch or this filesystem cannot set a mtime before 1970 here" ;;
esac

# THE LOOP GUARD SILENCES EVERY OUTPUT, NOT ONLY THE BLOCKS (WU-IAENG-410).
# stop-gate.sh reads stop_hook_active only when it is about to block or
# remind, so the path most stops take starts no jq. On the continuation a
# block gave, every path that would block or remind is still exit 0 and
# silent, as when the guard was read first. NOHEAD: a repository with no
# commit, where HEAD's time cannot be read and the hook says so.
NOHEAD="$SSBASE/nohead"
mkdir -p "$NOHEAD/.ia-engineering"
git -C "$NOHEAD" init -q
touch "$NOHEAD/.ia-engineering/SESSION_STATE.md"
ss_run "$NOHEAD" "$STOPGATE"
ss_check_has  "stop-gate: no commit yet — says it cannot verify (the fixture reaches that path)" yes "could not determine"
for case_dir in "$DIRTY" "$STALE" "$MISSING" "$SKEW" "$NOHEAD"; do
  ss_run "$case_dir" "$STOPGATE" '{"stop_hook_active":true}'
  ss_check_silent "stop-gate: loop guard — ${case_dir##*/}: exit 0, nothing printed"
done

# THE COMMON PATH'S PROCESS BUDGET (WU-IAENG-410, issue #351). On Windows
# every command a hook starts is a process creation, and under parallel
# agents that, not the hook's own work, is its latency
# (Governance/BLOCKING_HOOK_LATENCY_MEASUREMENT.md). The path most stops take,
# a clean tree and a current SESSION_STATE, starts cat (lib.sh reading the
# payload), git twice (the status, HEAD's time) and date once (the file's
# mtime), and no jq. Counted with recording stand-ins, first on PATH, for
# the commands the hook used to start there and the text tools a hook
# reaches for; a command not in that list is not counted.
#
# A COUNT OF NOTHING IS NOT A PASS (CR M1 and QA F1 of PR #388). Under a
# drive-letter TMPDIR, mktemp -d gives C:/..., and C:/.../shims on PATH is
# split at the drive's colon: no stand-in ran and an empty log passed. So
# the directory goes on PATH in its POSIX form where cygpath can give it,
# and the check requires git in the log: the common path always starts git
# status, so a log without git means nothing was counted.
SHIMS="$SSBASE/shims"
SHIMLOG="$SSBASE/shims.log"
SHIMS_ON_PATH="$SHIMS"
command -v cygpath >/dev/null 2>&1 && SHIMS_ON_PATH="$(cygpath -u "$SHIMS")"
SHIM_CMDS="awk basename cat date dirname git grep head jq sed sort tr"
mkdir -p "$SHIMS"
for shim_cmd in $SHIM_CMDS; do
  shim_real="$(command -v "$shim_cmd")" || continue
  printf '#!/bin/sh\necho %s >> "%s"\nexec "%s" "$@"\n' "$shim_cmd" "$SHIMLOG" "$shim_real" > "$SHIMS/$shim_cmd"
  chmod +x "$SHIMS/$shim_cmd"
done
: > "$SHIMLOG"
PATH="$SHIMS_ON_PATH:$PATH" ss_run "$FRESH" "$STOPGATE"
ss_check_rc   "stop-gate: budget — the fresh path still passes with the stand-ins on PATH" 0
SHIM_GIT="$(grep -c '^git$' "$SHIMLOG")"
SHIM_JQ="$(grep -c '^jq$' "$SHIMLOG")"
SHIM_ALL="$(wc -l < "$SHIMLOG" | tr -d ' ')"
SHIM_LABEL="stop-gate: budget — clean tree, current state: git counted, no jq, at most 4 starts of: $SHIM_CMDS"
TOTAL=$((TOTAL + 1))
if [ "$SHIM_GIT" -ge 1 ] && [ "$SHIM_JQ" -eq 0 ] && [ "$SHIM_ALL" -le 4 ]; then
  [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "$SHIM_LABEL"
else
  FAILED=$((FAILED + 1))
  SHIM_SEEN="$(sort "$SHIMLOG" | uniq -c | awk '{printf "%s x%s, ", $2, $1}')"
  [ -n "$SHIM_SEEN" ] || SHIM_SEEN="nothing (no stand-in ran, so nothing was counted)"
  printf '   FAIL  %s: started %s\n' "$SHIM_LABEL" "$SHIM_SEEN"
fi
# git rev-parse now runs only when git status fails, and decides as it did
# when it ran first: a bare repository fails git status but is a git
# directory, so the gate goes on to the state check (here, the reminder).
BARE="$SSBASE/bare.git"
git init -q --bare "$BARE"
ss_run "$BARE" "$STOPGATE"
ss_check_rc   "stop-gate: a bare repository (git status fails, rev-parse does not) — not blocking" 0
ss_check_has  "stop-gate: a bare repository — still reaches the state check, as before" yes "does not exist"

# Without dirname, lib.sh is still found from the hook's own path: by a bare
# name from its own directory, and where Windows spellings exist (cygpath),
# by a path with backslashes only, which MSYS dirname also splits.
SS_OUT="$(cd "$HOOKS" && printf '{}' | CLAUDE_PROJECT_DIR="$FRESH" bash stop-gate.sh 2>&1)"
SS_RC=$?
ss_check_silent "stop-gate: run by a bare name from its own directory — finds lib.sh, passes silently"
if command -v cygpath >/dev/null 2>&1; then
  SS_OUT="$(printf '{}' | CLAUDE_PROJECT_DIR="$FRESH" bash "$(cygpath -w "$STOPGATE")" 2>&1)"
  SS_RC=$?
  ss_check_silent "stop-gate: run by a Windows path with backslashes only — finds lib.sh, passes silently"
fi

# --- session-start.sh ------------------------------------------------------

ss_run "$STALE" "$SESSTART" ''
ss_check_has  "session-start: warns when SESSION_STATE is behind the repository" yes "behind the repository"

ss_run "$FRESH" "$SESSTART" ''
ss_check_has  "session-start: no behind-warning when SESSION_STATE is current" no "behind the repository"

ss_run "$STALEHDR" "$SESSTART" ''
ss_check_has  "session-start: warns when the header was not refreshed on the last edit" yes "was not refreshed on the file's last edit"

ss_run "$UNPARSABLE" "$SESSTART" ''
ss_check_has  "session-start: reports an unparsable header rather than staying silent" yes "no parsable date found"

ss_run "$BIG" "$SESSTART" ''
ss_check_has  "session-start: no size warning for an ~80,000-character SESSION_STATE (no size limit)" no "character budget"
ss_check_has  "session-start: no character-count warning of any size for a long SESSION_STATE" no " characters (Core/CONTEXT_BUDGET.md"
ss_check_has  "session-start: the long SESSION_STATE's size ($BIG_CHARS characters) is not reported" no "$BIG_CHARS"
ss_check_has  "session-start: a long SESSION_STATE is still read — its header is printed" yes "Last updated: 24 September 2026"
ss_check_has  "session-start: a long SESSION_STATE is still read to the end — its Next Step is printed" yes "resume after a very long history"

ss_run "$SKEW" "$SESSTART" ''
ss_check_has  "session-start: no behind-warning when HEAD has a future committer date (clock skew)" no "behind the repository"
ss_check_has  "session-start: reports the clock-skew condition instead" yes "dated after the system clock"

ss_run "$SKEWOLD" "$SESSTART" ''
ss_check_has  "session-start: stays silent on behind-warning under clock skew even with an old, real mtime" no "behind the repository"
ss_check_has  "session-start: old-mtime clock-skew case still reports the reason" yes "dated after the system clock"

ss_run "$NODATECMD" "$SESSTART" ''
ss_check_has  "session-start: header staleness detected without date -d (9 September 2026 example)" yes "was not refreshed on the file's last edit"

ss_run "$CLAUDEPRESENT" "$SESSTART" ''
ss_check_has  "session-start: CLAUDE.md present — unchanged line" yes "1. CLAUDE.md — the project's stable contract."
ss_check_has  "session-start: CLAUDE.md present — does not warn it is missing" no "CLAUDE.md does not exist yet"

ss_run "$MISSING" "$SESSTART" ''
ss_check_has  "session-start: CLAUDE.md missing, template not found — says so" yes "CLAUDE.md does not exist yet and the framework's template was not found"
ss_check_has  "session-start: CLAUDE.md missing — does not print the stable-contract line" no "1. CLAUDE.md — the project's stable contract."

ss_run "$STATETEMPLATE" "$SESSTART" ''
# No CLAUDE.md either: the state file comes after the contract (#560).
ss_check_has  "session-start: SESSION_STATE missing, template found — names the helper as a command from the project root (#218, #417)" yes "Create it after the contract, item 1, not before: from the project root, run ./Adapters/scripts/create-session-state.sh, which writes the Template block of $STATETEMPLATE/Templates/SESSION_STATE.md"

ss_run "$CLAUDETEMPLATE" "$SESSTART" ''
ss_check_has  "session-start: CLAUDE.md missing, template found — names Templates/PROJECT_CLAUDE.md and ONBOARDING Step 1 item 2, both from the framework root" yes "1. CLAUDE.md does not exist yet. The DevOps Engineer writes it from $CLAUDETEMPLATE/Templates/PROJECT_CLAUDE.md after the adoption commit ($CLAUDETEMPLATE/Workflows/ONBOARDING.md Step 1 item 2)"
# An existing project that adopts has no Phase A or B: both routes are named,
# and no Phase B is said to be unfinished (issue #367).
ss_check_has  "session-start: CLAUDE.md missing — names what fills it in a new project and in an existing one (#367)" yes "from the Project Charter and the Stack Decision ADR in a new project, from the project's code, its existing documents and the Director in an existing one."
ss_check_has  "session-start: CLAUDE.md missing — says no Phase B is unfinished (#367)" no "Phase B"
ss_check_has  "session-start: CLAUDE.md missing, template found — does not print the stable-contract line" no "1. CLAUDE.md — the project's stable contract."

echo 'placeholder' > "$CLAUDETEMPLATE/Core/MAIN_AGENT_CONDUCT.md"
ss_run "$CLAUDETEMPLATE" "$SESSTART" ''
ss_check_has  "session-start: MAIN_AGENT_CONDUCT.md found — points the Main Agent at it" yes "The Main Agent reads $CLAUDETEMPLATE/Core/MAIN_AGENT_CONDUCT.md in full before it dispatches anything, at the start of a session and again after every compaction, and follows it: delegate every Work Unit to its named Employee"
# The re-read after a compaction (WU-IAENG-471, #561): compact alone asks for
# it and for the line that names the deviations; every source keeps the
# read-in-full line. A payload with spaces around the colon is compact too.
SS_REREAD_471='This start follows a compaction: re-read it in full now, compare what was done since the last reading with it, and say "Re-read: MAIN_AGENT_CONDUCT. Deviations: none." or the list, each written in .ia-engineering/SESSION_STATE.md with what ends it.'
ss_check_has  "session-start: no payload — no compaction re-read line (WU-IAENG-471)" no "This start follows a compaction"
for ss_src_471 in startup resume clear compact; do
  ss_run "$CLAUDETEMPLATE" "$SESSTART" "{\"source\":\"$ss_src_471\"}"
  ss_check_has  "session-start: source $ss_src_471 — the conduct is read in full (WU-IAENG-471)" yes "The Main Agent reads $CLAUDETEMPLATE/Core/MAIN_AGENT_CONDUCT.md in full before it dispatches anything"
  if [ "$ss_src_471" = compact ]; then
    ss_check_has  "session-start: source compact — asks for the re-read and the Deviations line (WU-IAENG-471)" yes "$SS_REREAD_471"
  else
    ss_check_has  "session-start: source $ss_src_471 — no compaction re-read line (WU-IAENG-471)" no "This start follows a compaction"
  fi
done
ss_run "$CLAUDETEMPLATE" "$SESSTART" '{"source" : "compact"}'
ss_check_has  "session-start: compact with spaces around the colon — asks for the re-read (WU-IAENG-471)" yes "$SS_REREAD_471"
ss_run "$CLAUDETEMPLATE" "$SESSTART" '{"source":"compacted"}'
ss_check_has  "session-start: a source that only begins with compact — no re-read line (WU-IAENG-471)" no "This start follows a compaction"
ss_run "$CLAUDEPRESENT" "$SESSTART" '{"source":"compact"}'
ss_check_has  "session-start: framework root not found — no Main Agent pointer" no "The Main Agent reads"
ss_check_has  "session-start: framework root not found, compact — no re-read line (WU-IAENG-471)" no "This start follows a compaction"
rm -f "$CLAUDETEMPLATE/Core/MAIN_AGENT_CONDUCT.md"
ss_run "$CLAUDETEMPLATE" "$SESSTART" '{"source":"compact"}'
ss_check_has  "session-start: root found but MAIN_AGENT_CONDUCT.md absent — no Main Agent pointer" no "The Main Agent reads"
ss_check_has  "session-start: MAIN_AGENT_CONDUCT.md absent, compact — no re-read line (WU-IAENG-471)" no "This start follows a compaction"

# --- The template's placeholders are not a Next Step (WU-IAENG-445, #367) ---
# A SESSION_STATE.md written from the template's block keeps its bracketed
# placeholders until someone fills them in. The hook copied them as "Next
# Step, as recorded", the step to take; it now reads a section shaped as the
# placeholder as unfilled, and shows its first line, since the shape alone
# cannot tell the placeholder from an entry written in brackets (Prompt
# Engineer m3, PR #502). The block is the real template's, so a reworded
# placeholder is tested too.
REAL_FW="$(cd "$HOOKS/../../../.." && pwd)"
ss_block() {
  awk '{ sub(/\r$/, "") } /^# Template$/ { t = 1; next } t && !f && /^```markdown$/ { f = 1; next } f && /^```$/ { exit } f { print }' \
    "$REAL_FW/Templates/SESSION_STATE.md"
}
PLACEHOLDER="$(ss_repo placeholder)"
ss_block > "$PLACEHOLDER/.ia-engineering/SESSION_STATE.md"
ss_run "$PLACEHOLDER" "$SESSTART" ''
ss_check_has  "session-start: the template's Next Step placeholder — read as unfilled (#367)" yes "Next Step: read as not filled in: one bracketed text, the shape of the template's placeholder. It begins: [The very next concrete action"
ss_check_has  "session-start: the template's Next Step placeholder — not copied as the step to take (#367)" no "Next Step, as recorded:"
ss_check_has  "session-start: the template's Next Step placeholder — the action it asks for (#367)" yes "Write the next concrete step there, outside brackets."
ss_check_has  "session-start: the template's Next Step placeholder — its second line is not printed (#367)" no "two or three that follow"
ss_check_has  "session-start: the template's Blocked On placeholder — read as unfilled, its first line shown (#367)" yes "Blocked On: read as not filled in: one bracketed text, the shape of the template's placeholder. It begins: [What is waiting for a decision"
ss_check_has  "session-start: the template's Blocked On placeholder — not printed as a blocker (#367)" no "Blocked on:"
# The same file with CRLF line endings: each line's CR is not part of it.
sed 's/$/\r/' "$PLACEHOLDER/.ia-engineering/SESSION_STATE.md" > "$SSBASE/crlf.md"
mv "$SSBASE/crlf.md" "$PLACEHOLDER/.ia-engineering/SESSION_STATE.md"
ss_run "$PLACEHOLDER" "$SESSTART" ''
ss_check_has  "session-start: a CRLF copy of the placeholders — still read as unfilled (#367)" yes "Next Step: read as not filled in:"
# An entry of the project's own written wholly in brackets has the shape too:
# it is read as unfilled, and still shown, so it is never hidden.
{
  echo '_Last updated: 24 September 2026, afternoon by Tester_'
  echo '## Next Step'
  echo 'Merge it.'
  echo '## Blocked On — and On Whom'
  echo '[PR #12 waiting for the Director]'
} > "$PLACEHOLDER/.ia-engineering/SESSION_STATE.md"
ss_run "$PLACEHOLDER" "$SESSTART" ''
ss_check_has  "session-start: a Blocked On written wholly in brackets — shown, not hidden (Prompt Engineer m3)" yes "It begins: [PR #12 waiting for the Director]"
# Filled sections are printed as recorded, one that opens with a bracket and
# ends with one included: only the "]" before its end tells it from a
# placeholder. A Blocked On with a line beginning "Nothing" says nothing, as
# the grep it replaces read it.
{
  echo '_Last updated: 24 September 2026, afternoon by Tester_'
  echo '## Next Step'
  echo '[WU-12] merge the pull request'
  echo 'then tag it [v1]'
  echo '## Blocked On — and On Whom'
  echo 'Review of PR #3, nothing more.'
  echo 'Nothing else.'
} > "$PLACEHOLDER/.ia-engineering/SESSION_STATE.md"
ss_run "$PLACEHOLDER" "$SESSTART" ''
ss_check_has  "session-start: a Next Step that opens with a bracket is printed as recorded (#367)" yes "Next Step, as recorded:"
ss_check_has  "session-start: ... its first line, as written (#367)" yes "       [WU-12] merge the pull request"
ss_check_has  "session-start: ... and not read as unfilled (#367)" no "not filled in"
ss_check_has  "session-start: a Blocked On with a line beginning Nothing — nothing printed" no "Blocked on:"

# --- Every printed helper command runs as printed (WU-IAENG-445, #417) ------
# The stop gate and session start printed create-session-state.sh as an
# absolute path, unquoted: from a project path with a space (a OneDrive or
# user folder), it split there and exited 127. Each hook's command is taken
# from its output and run exactly as printed, from the project root, and the
# file it writes must then exist. The framework inside the project (the
# path from the project root), then outside it under a name with a space
# (the absolute path, quoted).
ss_minimal_fw() {
  mkdir -p "$1/Core" "$1/Templates" "$1/Adapters/scripts"
  cp "$REAL_FW/Core/AGENT_CONDUCT.md" "$1/Core/"
  cp "$REAL_FW/Templates/SESSION_STATE.md" "$1/Templates/"
  cp "$REAL_FW/Adapters/scripts/create-session-state.sh" "$1/Adapters/scripts/"
}
SPACE417="$(ss_repo "my app 417")"
ss_minimal_fw "$SPACE417/ia-engineering"
printf '.ia-engineering/SESSION_STATE.md\n' > "$SPACE417/.gitignore"
OUT417="$SSBASE/out 417"
mkdir -p "$OUT417"
ss_minimal_fw "$OUT417/fw dir"
PROJ417="$(ss_repo proj417)"
printf '.ia-engineering/SESSION_STATE.md\n' > "$PROJ417/.gitignore"
# ss_run_printed <label> <project> — runs the command the last ss_run printed
# after "from the project root, run ", as printed, from <project>.
ss_run_printed() {
  local label="$1" dir="$2" cmd out rc
  cmd="$(sed -n 's/.*from the project root, run \(.*\), which writes the Template block.*/\1/p' <<< "$SS_OUT" | head -n 1)"
  TOTAL=$((TOTAL + 1))
  out="$(cd "$dir" && eval "$cmd" 2>&1)"; rc=$?
  if [ -n "$cmd" ] && [ "$rc" -eq 0 ] && [ -f "$dir/.ia-engineering/SESSION_STATE.md" ]; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "$label"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s: command [%s], exit %s: %s\n' "$label" "$cmd" "$rc" "$(printf '%s' "$out" | head -c 300)"
  fi
  rm -f "$dir/.ia-engineering/SESSION_STATE.md"
}
ss_run "$SPACE417" "$STOPGATE"
ss_check_has  "stop-gate: a project path with a space — the helper is printed from the project root (#417)" yes "run ./ia-engineering/Adapters/scripts/create-session-state.sh, which writes"
ss_run_printed "stop-gate: a project path with a space — the printed command runs as printed (#417)" "$SPACE417"
ss_run "$SPACE417" "$SESSTART" ''
ss_check_has  "session-start: a project path with a space — the helper is printed from the project root (#417)" yes "run ./ia-engineering/Adapters/scripts/create-session-state.sh, which writes"
ss_run_printed "session-start: a project path with a space — the printed command runs as printed (#417)" "$SPACE417"
IAENG_FRAMEWORK="$OUT417/fw dir" ss_run "$PROJ417" "$STOPGATE"
ss_check_has  "stop-gate: a framework outside the project, with a space — its path is quoted (#417)" yes "run '$OUT417/fw dir/Adapters/scripts/create-session-state.sh', which"
ss_run_printed "stop-gate: a framework outside the project, with a space — the printed command runs as printed (#417)" "$PROJ417"
IAENG_FRAMEWORK="$OUT417/fw dir" ss_run "$PROJ417" "$SESSTART" ''
ss_check_has  "session-start: a framework outside the project, with a space — its path is quoted (#417)" yes "run '$OUT417/fw dir/Adapters/scripts/create-session-state.sh', which"
ss_run_printed "session-start: a framework outside the project, with a space — the printed command runs as printed (#417)" "$PROJ417"

# --- The contract, as the installer reads it (WU-IAENG-469, #560) -----------
# An adopter merged more than thirty Pull Requests with no CLAUDE.md, told
# neutrally at each start and after each compaction that the DevOps Engineer
# writes it, and asked for the state file "before any other action". Each
# fixture has an adoption commit (the first that adds .ia-engineering/stack)
# and, unless said, commits after it. PAR469 holds a framework copy the
# bootstrap really runs from: the hook and setup-project-bootstrap.sh
# --dry-run must give the same answer on each of its fixtures, and the
# command the warning prints must run as printed.
echo "== session-start: the contract, as the installer reads it (WU-IAENG-469)"
c469_repo() {  # <name> — an adoption commit, no CLAUDE.md, a minimal framework inside
  local dir
  dir="$(ss_repo "$1")"
  printf 'node\n' > "$dir/.ia-engineering/stack"
  printf '.ia-engineering/SESSION_STATE.md\n' > "$dir/.gitignore"
  git -C "$dir" add .gitignore .ia-engineering/stack 2>/dev/null
  git -C "$dir" commit -qm adoption
  ss_minimal_fw "$dir/ia-engineering"
  cp "$REAL_FW/Templates/PROJECT_CLAUDE.md" "$dir/ia-engineering/Templates/"
  printf '%s' "$dir"
}
c469_land() {  # <dir> <n> — n commits after the adoption
  local i
  for i in $(seq 1 "$2"); do
    echo "$i" >> "$1/f.txt"
    git -C "$1" commit -qam "product $i" 2>/dev/null
  done
}
W469_ID="1. WARNING: no project contract."

C469_NONE0="$(c469_repo none0)"
ss_run "$C469_NONE0" "$SESSTART" ''
ss_check_has  "contract (469): none, nothing landed since adoption — no warning" no "WARNING"
ss_check_has  "contract (469): none, nothing landed — the neutral line" yes "1. CLAUDE.md does not exist yet. The DevOps Engineer writes it from"
ss_check_has  "contract (469): none, both missing — the state file after the contract (#560)" yes "Create it after the contract, item 1, not before:"
ss_check_has  "contract (469): none, both missing — never before any other action (#560)" no "before any other action"

# An AGENTS.md and nothing landed: the AGENTS.md line, no warning (CR-469-04).
C469_AG0="$(c469_repo agents0)"
echo '# A' > "$C469_AG0/AGENTS.md"
ss_run "$C469_AG0" "$SESSTART" ''
ss_check_has  "contract (469): AGENTS.md, nothing landed — no warning (CR-469-04)" no "WARNING"
ss_check_has  "contract (469): AGENTS.md, nothing landed — the AGENTS.md line" yes "1. CLAUDE.md does not exist yet, and this project has an AGENTS.md. The installer writes no CLAUDE.md here"

# The adoption commit is the OLDEST that added the stack file (CR-469-10):
# added, removed, added again, with a commit after each, then one more.
C469_TWICE="$(c469_repo twice)"; c469_land "$C469_TWICE" 1
git -C "$C469_TWICE" rm -q .ia-engineering/stack && git -C "$C469_TWICE" commit -qm "stack removed"
mkdir -p "$C469_TWICE/.ia-engineering"
printf 'node\n' > "$C469_TWICE/.ia-engineering/stack"
git -C "$C469_TWICE" add .ia-engineering/stack 2>/dev/null && git -C "$C469_TWICE" commit -qm "stack again"
c469_land "$C469_TWICE" 1
ss_run "$C469_TWICE" "$SESSTART" ''
ss_check_has  "contract (469): the stack file added twice — counted from the first addition (CR-469-10)" yes "and 4 commit(s), merges not counted, have landed"

C469_DOT="$(c469_repo dotclaude)"; c469_land "$C469_DOT" 2
mkdir -p "$C469_DOT/.claude"; echo '# C' > "$C469_DOT/.claude/CLAUDE.md"
ss_run "$C469_DOT" "$SESSTART" ''
ss_check_has  "contract (469): .claude/CLAUDE.md — named as the contract" yes "1. .claude/CLAUDE.md — the project's stable contract."
ss_check_has  "contract (469): .claude/CLAUDE.md — no warning" no "WARNING"
ss_check_has  "contract (469): .claude/CLAUDE.md, state missing — before any other action, as before" yes "Create it before any other action:"

C469_CASE="$(c469_repo casevariant)"; c469_land "$C469_CASE" 2
echo '# C' > "$C469_CASE/Claude.md"
ss_run "$C469_CASE" "$SESSTART" ''
ss_check_has  "contract (469): Claude.md, another letter case — the contract, no warning" no "WARNING"
ss_check_has  "contract (469): Claude.md — the project's stable contract" yes "the project's stable contract."

C469_AG="$(c469_repo agents)"; c469_land "$C469_AG" 2
echo '# A' > "$C469_AG/AGENTS.md"
ss_run "$C469_AG" "$SESSTART" ''
ss_check_has  "contract (469): AGENTS.md only, commits landed — a warning with the count" yes "1. WARNING: this project has an AGENTS.md and no CLAUDE.md, and 2 commit(s), merges not counted, have landed"
ss_check_has  "contract (469): AGENTS.md only — what Templates/PROJECT_CLAUDE.md says for it" yes "the contract Work Unit writes it from $C469_AG/ia-engineering/Templates/PROJECT_CLAUDE.md and imports each AGENTS.md in it"
ss_check_has  "contract (469): AGENTS.md only — no command (the installer writes no CLAUDE.md there)" no "setup-project-bootstrap.sh"
ss_check_has  "contract (469): AGENTS.md only — never says no contract is loaded" no "is loaded in this session"
rm -f "$C469_AG/AGENTS.md"; c469_land "$C469_AG" 1
ss_run "$C469_AG" "$SESSTART" ''
ss_check_has  "contract (469): no AGENTS.md left, 3 commits — the plain warning" yes "$W469_ID"
mkdir -p "$C469_AG/docs"; echo '# A' > "$C469_AG/docs/agents.md"
ss_run "$C469_AG" "$SESSTART" ''
ss_check_has  "contract (469): an untracked docs/agents.md, in any case — the AGENTS.md answer" yes "has an AGENTS.md and no CLAUDE.md, and 3 commit(s)"

C469_OUT="$(c469_repo outside)"; c469_land "$C469_OUT" 2
rm -rf "$C469_OUT/ia-engineering"
cp "$REAL_FW/Templates/PROJECT_CLAUDE.md" "$OUT417/fw dir/Templates/"
IAENG_FRAMEWORK="$OUT417/fw dir" ss_run "$C469_OUT" "$SESSTART" ''
ss_check_has  "contract (469): framework outside the project — the warning" yes "$W469_ID"
ss_check_has  "contract (469): framework outside — says the bootstrap refuses there" yes "so setup-project-bootstrap.sh writes no contract here (it exits 1)"
ss_check_has  "contract (469): framework outside — prints no command that would refuse" no "From the project root, run"

C469_NOGIT="$SSBASE/nogit469"
mkdir -p "$C469_NOGIT/.ia-engineering"
printf 'node\n' > "$C469_NOGIT/.ia-engineering/stack"
ss_minimal_fw "$C469_NOGIT/ia-engineering"
cp "$REAL_FW/Templates/PROJECT_CLAUDE.md" "$C469_NOGIT/ia-engineering/Templates/"
ss_run "$C469_NOGIT" "$SESSTART" ''
ss_check_has  "contract (469): not a git work tree — neutral, no warning" no "WARNING"
ss_check_has  "contract (469): not a git work tree — still contract first, then state" yes "Create it after the contract, item 1, not before:"

C469_UNC="$(ss_repo uncommitted469)"; c469_land "$C469_UNC" 2
printf 'node\n' > "$C469_UNC/.ia-engineering/stack"
ss_minimal_fw "$C469_UNC/ia-engineering"
cp "$REAL_FW/Templates/PROJECT_CLAUDE.md" "$C469_UNC/ia-engineering/Templates/"
ss_run "$C469_UNC" "$SESSTART" ''
ss_check_has  "contract (469): files installed, never committed (no adoption commit) — no warning" no "WARNING"

# Both present: the same two lines as before, and no git call of this Work
# Unit's (the git stand-in records each call's arguments).
C469_BOTH="$(c469_repo both)"; c469_land "$C469_BOTH" 2
echo '# C' > "$C469_BOTH/CLAUDE.md"
printf '_Last updated: 24 September 2026, afternoon by Tester_\n' > "$C469_BOTH/.ia-engineering/SESSION_STATE.md"
G469="$SSBASE/git469"; G469_LOG="$SSBASE/git469.log"; mkdir -p "$G469"; : > "$G469_LOG"
printf '#!/bin/sh\necho "$*" >> "%s"\nexec "%s" "$@"\n' "$G469_LOG" "$(command -v git)" > "$G469/git"
chmod +x "$G469/git"
G469_ON_PATH="$G469"
command -v cygpath >/dev/null 2>&1 && G469_ON_PATH="$(cygpath -u "$G469")"
PATH="$G469_ON_PATH:$PATH" ss_run "$C469_BOTH" "$SESSTART" ''
ss_check_has  "contract (469): both present — item 1 as before" yes $'\n'"  1. CLAUDE.md — the project's stable contract."$'\n'"  2. .ia-engineering/SESSION_STATE.md — where things actually stand. Never committed."$'\n'
TOTAL=$((TOTAL + 1))
if grep -q 'status' "$G469_LOG" && ! grep -qE 'ls-files|is-shallow|diff-filter|no-merges' "$G469_LOG"; then
  [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "contract (469): both present — no git call of the contract check"
else
  FAILED=$((FAILED + 1))
  printf '   FAIL  %s: git ran: %s\n' "contract (469): both present — no git call of the contract check (git status counted)" "$(tr '\n' ';' < "$G469_LOG")"
fi

C469_STATE="$(c469_repo stateonly)"; c469_land "$C469_STATE" 2
echo '# C' > "$C469_STATE/CLAUDE.md"
ss_run "$C469_STATE" "$SESSTART" ''
ss_check_has  "contract (469): contract present, state missing — before any other action, unchanged" yes "Create it before any other action: from the project root, run ./ia-engineering/Adapters/scripts/create-session-state.sh"

# PAR469: a framework the bootstrap runs from, inside; adoption, then a
# merge of a side branch (one commit) and one commit: 2 commits, merges not
# counted.
PAR469="$(ss_repo par469)"
mkdir -p "$PAR469/ia-engineering/Core"
cp -R "$REAL_FW/Adapters" "$REAL_FW/Templates" "$REAL_FW/Registry" "$PAR469/ia-engineering/"
cp "$REAL_FW/Core/AGENT_CONDUCT.md" "$PAR469/ia-engineering/Core/"
printf 'node\n' > "$PAR469/.ia-engineering/stack"
git -C "$PAR469" add .ia-engineering/stack 2>/dev/null && git -C "$PAR469" commit -qm adoption
git -C "$PAR469" checkout -q -b side469 && c469_land "$PAR469" 1
git -C "$PAR469" checkout -q - && git -C "$PAR469" merge -q --no-ff -m merge side469 && c469_land "$PAR469" 1
FWOUT469="$SSBASE/fwout469"
mkdir -p "$FWOUT469/Core"
cp -R "$REAL_FW/Adapters" "$REAL_FW/Templates" "$REAL_FW/Registry" "$FWOUT469/"
cp "$REAL_FW/Core/AGENT_CONDUCT.md" "$FWOUT469/Core/"

ss_run "$PAR469" "$SESSTART" '{"source":"startup"}'
P469_START="$(sed -n '3,4p' <<< "$SS_OUT")"
ss_check_has  "contract (469): none, commits landed — the warning, merges not counted" yes "$W469_ID This project has no CLAUDE.md, no .claude/CLAUDE.md and no AGENTS.md, so no contract of this project is loaded in this session or in its subagents, and 2 commit(s), merges not counted, have landed since the adoption commit"
ss_check_has  "contract (469): none, commits landed — the command, with the recorded stack" yes "From the project root, run ./ia-engineering/Adapters/scripts/setup-project-bootstrap.sh node, which writes a minimal CLAUDE.md, then .ia-engineering/SESSION_STATE.md, and overwrites nothing."
ss_check_has  "contract (469): both missing — the state line after item 1's command (#560)" yes "Create it after the contract, item 1, not before; the command item 1 gives writes it too."
ss_check_has  "contract (469): both missing — never before any other action (#560)" no "before any other action"
ss_run "$PAR469" "$SESSTART" '{"source":"compact"}'
TOTAL=$((TOTAL + 1))
if [ -n "$P469_START" ] && [ "$(sed -n '3,4p' <<< "$SS_OUT")" = "$P469_START" ] && [[ $P469_START == *"WARNING"* ]]; then
  [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "contract (469): source compact — the warning and the state line, as at startup"
else
  FAILED=$((FAILED + 1))
  printf '   FAIL  %s\n' "contract (469): source compact — the warning and the state line, as at startup"
fi
printf 'node web\n' > "$PAR469/.ia-engineering/stack"
ss_run "$PAR469" "$SESSTART" ''
ss_check_has  "contract (469): a stack that is not one word of the list — said in words" yes "setup-project-bootstrap.sh followed by this project's stack, one of node web python go jvm dotnet php generic"
ss_check_has  "contract (469): a stack that is not one word of the list — not printed" no "bootstrap.sh node web"
# One lowercase word outside the list passes the character class: only the
# closed list keeps it out of the command (CR-469-02).
printf 'rust\n' > "$PAR469/.ia-engineering/stack"
ss_run "$PAR469" "$SESSTART" ''
ss_check_has  "contract (469): a lowercase word outside the list — said in words (CR-469-02)" yes "setup-project-bootstrap.sh followed by this project's stack, one of"
ss_check_has  "contract (469): a lowercase word outside the list — never printed as the stack (CR-469-02)" no "bootstrap.sh rust"
# A CRLF stack file is the stack (CR-469-10).
printf 'node\r\n' > "$PAR469/.ia-engineering/stack"
ss_run "$PAR469" "$SESSTART" ''
ss_check_has  "contract (469): a CRLF stack file — its word printed (CR-469-10)" yes "setup-project-bootstrap.sh node, which writes"
# The first line is read to 16 bytes, not whole (CR-469-06): a 2 MB line with
# no newline took 113 s to read whole on Windows and 24 s on Linux, and the
# SessionStart timeout loses the whole message. 8 MB (CR-469-14): read whole,
# four times that, far above the 20 s a bounded run stays under. The hook
# runs under a 25 s limit (CR-469-16): with the bound removed, the 8 MB read
# was not seen to finish in 400 s, so the case stalled the suite instead of
# failing; the limit (SS_BOUND) makes it fail in 25 s.
{ printf 'node'; head -c 8000000 /dev/zero | tr '\0' x; } > "$PAR469/.ia-engineering/stack"
P469_T0=$SECONDS
ss_run "$PAR469" "$SESSTART" '' bounded
P469_DT=$((SECONDS - P469_T0))
TOTAL=$((TOTAL + 1))
if [ "$P469_DT" -lt 20 ] && [[ $SS_OUT == *"followed by this project's stack, one of"* ]]; then
  [ "$VERBOSE" -eq 1 ] && printf '   ok    %s (%s s)\n' "contract (469): an 8 MB stack line — read to 16 bytes, no stack word (CR-469-06, CR-469-14)" "$P469_DT"
else
  FAILED=$((FAILED + 1))
  printf '   FAIL  %s: %s s\n' "contract (469): an 8 MB stack line — read to 16 bytes, no stack word, under 20 s (CR-469-06, CR-469-14)" "$P469_DT"
fi
# The state file present, the contract absent: no state file to write next.
printf 'node\n' > "$PAR469/.ia-engineering/stack"
printf '_Last updated: 24 September 2026_\n' > "$PAR469/.ia-engineering/SESSION_STATE.md"
ss_run "$PAR469" "$SESSTART" ''
ss_check_has  "contract (469): state file present — the contract first, nothing after it" yes "have landed since the adoption commit (the first that added .ia-engineering/stack). Write the contract first. From the project root"
ss_check_has  "contract (469): state file present — the command writes only CLAUDE.md" yes "which writes a minimal CLAUDE.md (the state file exists and is left as it is), and overwrites nothing."
ss_check_has  "contract (469): state file present — a non-zero exit still writes CLAUDE.md alone (DEF-588-01)" yes "as after an upgrade, it still writes CLAUDE.md, then lists those files"
rm -f "$PAR469/.ia-engineering/SESSION_STATE.md"
# c469_na <label> <reason> — a check this platform cannot build, said on its
# own line and not counted as passed; CI on Linux builds it.
c469_na() { printf '   n/a   %s: %s\n' "$1" "$2"; }
# The state path taken by an entry that is not a readable file (#589,
# CR-469-13): item 1 reads it as existing, as create-session-state.sh does,
# and item 2 says what it is, where it said the file did not exist.
c482_state_other() {
  ss_run "$PAR469" "$SESSTART" ''
  ss_check_has  "contract (482): state path $1 — item 1 leaves it as it is (CR-469-13)" yes "which writes a minimal CLAUDE.md (the state file exists and is left as it is)"
  ss_check_has  "contract (482): state path $1 — item 2 says it is not a readable file (CR-469-13)" yes "2. .ia-engineering/SESSION_STATE.md exists but is not a readable file"
  ss_check_has  "contract (482): state path $1 — item 2 does not say it does not exist (CR-469-13)" no "SESSION_STATE.md does not exist"
}
mkdir "$PAR469/.ia-engineering/SESSION_STATE.md"
c482_state_other "a directory"
rmdir "$PAR469/.ia-engineering/SESSION_STATE.md"
# A regular state file this session cannot read (CR-482-01): the -r half of
# the guard. Where chmod 000 still leaves it readable (Windows, or root), the
# case cannot be built here; CI on Linux runs unprivileged and builds it.
printf '_Last updated: 22 December 2026_\n' > "$PAR469/.ia-engineering/SESSION_STATE.md"
chmod 000 "$PAR469/.ia-engineering/SESSION_STATE.md"
if [ -r "$PAR469/.ia-engineering/SESSION_STATE.md" ]; then
  c469_na "contract (482): state path a file that cannot be read (CR-482-01)" "chmod 000 leaves it readable here (Windows, or root)"
else
  c482_state_other "a file that cannot be read"
fi
chmod 600 "$PAR469/.ia-engineering/SESSION_STATE.md"
rm -f "$PAR469/.ia-engineering/SESSION_STATE.md"
if ln -s nowhere "$PAR469/.ia-engineering/SESSION_STATE.md" 2>/dev/null && [ -L "$PAR469/.ia-engineering/SESSION_STATE.md" ]; then
  c482_state_other "a dangling link"
else
  c469_na "contract (482): state path a dangling link (CR-469-13)" "no symbolic link on this platform"
fi
rm -f "$PAR469/.ia-engineering/SESSION_STATE.md"
# CLAUDE.local.md alone (#589): Claude Code loads it, and it is personal,
# never the contract, so item 1 says both and still asks for the contract.
echo '# L' > "$PAR469/CLAUDE.local.md"
ss_run "$PAR469" "$SESSTART" ''
ss_check_has  "contract (482): CLAUDE.local.md alone — said loaded and personal (#589)" yes "no AGENTS.md (its CLAUDE.local.md, which Claude Code loads, is personal, not the contract), and"
ss_check_has  "contract (482): CLAUDE.local.md alone — not said unloaded (#589)" no "so no contract of this project is loaded"
ss_check_has  "contract (482): CLAUDE.local.md alone — the contract still asked for (#589)" yes "Write the contract first"
rm -f "$PAR469/CLAUDE.local.md"
# A shallow clone cut below the adoption commit: its boundary commit shows the
# stack file as added, with a commit after it (CR-469-03).
git clone -q --no-local --depth 2 "$PAR469" "$SSBASE/shallow469" 2>/dev/null
ss_minimal_fw "$SSBASE/shallow469/ia-engineering"
cp "$REAL_FW/Templates/PROJECT_CLAUDE.md" "$SSBASE/shallow469/ia-engineering/Templates/"
ss_run "$SSBASE/shallow469" "$SESSTART" ''
ss_check_has  "contract (469): a shallow clone cut below the adoption — no warning (CR-469-03)" no "WARNING"
# A bare repository: no work tree, no count (CR-469-10).
git clone -q --bare "$PAR469" "$SSBASE/bare469.git" 2>/dev/null
IAENG_FRAMEWORK="$FWOUT469" ss_run "$SSBASE/bare469.git" "$SESSTART" ''
ss_check_has  "contract (469): a bare repository — no warning (CR-469-10)" no "WARNING"
# The clause for a non-zero exit (DEF-588-01, CR-469-09); it is held true
# below, where the command runs over a differing installed file.
ss_run "$PAR469" "$SESSTART" ''
ss_check_has  "contract (469): the warning says a non-zero exit still writes CLAUDE.md (DEF-588-01)" yes "Where installed files differ from the framework's, as after an upgrade, it still writes CLAUDE.md and the state file, then lists those files under \"Problems reported\" and exits non-zero: that exit does not undo the contract, so commit CLAUDE.md all the same, and handle each listed file as that report says."

# The hook and the installer, the same answer on the same fixtures.
c469_hook_class() {
  case "$SS_OUT" in
    *"the project's stable contract"*) C469=contract ;;
    *"has an AGENTS.md"*) C469=agents ;;
    *"writes no contract here (it exits 1)"*) C469=refuses ;;
    *"setup-project-bootstrap.sh node, which writes a minimal CLAUDE.md"*) C469=writes ;;
    *) C469=unknown ;;
  esac
}
c469_installer_class() {  # <installer output>
  case "$1" in
    *"is not inside this project"*) C469=refuses ;;
    *"has an AGENTS.md"*) C469=agents ;;
    *"[dry-run] write CLAUDE.md"*) C469=writes ;;
    *"is this project's contract"*) C469=contract ;;
    *) if grep -qiE '^  = ([^ ]*/)?claude\.md already exists' <<< "$1"; then C469=contract; else C469=unknown; fi ;;
  esac
}
# c469_same <label> <framework root> [<its spelling> [<the project's spelling>]]
# — the two answers, compared. The installer runs from the framework at
# <framework root>; the hook runs from the project root, as Claude Code runs
# it, with IAENG_FRAMEWORK and CLAUDE_PROJECT_DIR spelled as given, under
# SS_BOUND: a parent walk that never ends fails here in 25 s (CR-479-03).
c469_same() {
  local label="$1" fw="$2" spell="${3:-$2}" proj="${4:-$PAR469}" out hook inst
  out="$(cd "$PAR469" && bash "$fw/Adapters/scripts/setup-project-bootstrap.sh" node --dry-run 2>&1)"
  c469_installer_class "$out"; inst="$C469"
  SS_OUT="$(cd "$PAR469" && printf '' | CLAUDE_PROJECT_DIR="$proj" IAENG_FRAMEWORK="$spell" XDG_CACHE_HOME="$SSBASE/cache" ${SS_BOUND[@]+"${SS_BOUND[@]}"} bash "$SESSTART" 2>&1)"
  c469_hook_class; hook="$C469"
  TOTAL=$((TOTAL + 1))
  if [ "$hook" = "$inst" ] && [ "$hook" != unknown ]; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s (%s)\n' "$label" "$hook"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s: hook %s, installer %s\n' "$label" "$hook" "$inst"
  fi
}
P469_FW="$PAR469/ia-engineering"
c469_same "contract (469): hook = installer — no contract" "$P469_FW"
c469_same "contract (469): hook = installer — framework outside the project" "$FWOUT469"
echo '# C' > "$PAR469/CLAUDE.md"
c469_same "contract (469): hook = installer — CLAUDE.md" "$P469_FW"
rm -f "$PAR469/CLAUDE.md"; echo '# C' > "$PAR469/claude.md"
c469_same "contract (469): hook = installer — claude.md" "$P469_FW"
rm -f "$PAR469/claude.md"; mkdir -p "$PAR469/.claude"; echo '# C' > "$PAR469/.claude/Claude.md"
c469_same "contract (469): hook = installer — .claude/Claude.md" "$P469_FW"
rm -rf "$PAR469/.claude"; echo '# A' > "$PAR469/Agents.md"
c469_same "contract (469): hook = installer — Agents.md" "$P469_FW"
rm -f "$PAR469/Agents.md"; mkdir -p "$PAR469/src"; echo '# A' > "$PAR469/src/AGENTS.md"
c469_same "contract (469): hook = installer — src/AGENTS.md, untracked" "$P469_FW"
rm -rf "$PAR469/src"
# One framework inside the project, spelled otherwise (CR-469-01): the
# installer resolves both directories, and so must the hook.
c469_same "contract (469): hook = installer — IAENG_FRAMEWORK relative (CR-469-01)" "$P469_FW" ia-engineering
c469_same "contract (469): hook = installer — IAENG_FRAMEWORK with a trailing slash (CR-469-01)" "$P469_FW" "$P469_FW/"
ss_check_has  "contract (469): a trailing slash — the command printed clean (CR-469-01)" yes "From the project root, run ./ia-engineering/Adapters/scripts/setup-project-bootstrap.sh node, which"
ss_check_has  "contract (482): a trailing slash — the state file's command printed clean (#589)" yes "run ./ia-engineering/Adapters/scripts/create-session-state.sh, which"
ss_check_has  "contract (482): a trailing slash — no doubled slash in the state file's command (#589)" no "//Adapters/scripts/create-session-state.sh"
ss_check_has  "contract (482): a trailing slash — no doubled slash in the template's path (#589)" no "//Templates/SESSION_STATE.md"
ss_check_has  "contract (482): a trailing slash — no doubled slash in the drift check's command (CR-482-02)" no "//Adapters/scripts/check-framework-drift.sh"
ss_check_has  "contract (482): a trailing slash — no doubled slash in the onboarding path (CR-482-02)" no "//Workflows/ONBOARDING.md"
c469_same "contract (482): hook = installer — framework outside, with a trailing slash (CR-482-02)" "$FWOUT469" "$FWOUT469/"
ss_check_has  "contract (482): framework outside, a trailing slash — no doubled slash in the template's path (CR-482-02)" no "//Templates/PROJECT_CLAUDE.md"
ss_check_has  "contract (482): framework outside, a trailing slash — the template's path printed clean (CR-482-02)" yes "fwout469/Templates/PROJECT_CLAUDE.md"
c469_same "contract (469): hook = installer — the project spelled <project>/. (CR-469-01)" "$P469_FW" "$P469_FW" "$PAR469/."
if command -v cygpath >/dev/null 2>&1; then
  c469_same "contract (469): hook = installer — project C:\\..., framework C:/... (CR-469-01)" "$P469_FW" "$(cygpath -m "$P469_FW")" "$(cygpath -w "$PAR469")"
  c469_same "contract (469): hook = installer — project C:/..., framework /c/... (CR-469-01)" "$P469_FW" "$(cygpath -u "$P469_FW")" "$(cygpath -m "$PAR469")"
else
  c469_na "contract (469): hook = installer — Windows spellings of one directory (CR-469-01)" "no cygpath, so no C:\\ or C:/ spelling to give on this platform"
fi
# One directory, two spellings that cd and pwd do not make one (DEF-588-04,
# #589): under a directory Git for Windows mounts (the temporary directory,
# on /tmp), C:/... comes back from pwd as /tmp/... and /c/... as /c/...;
# elsewhere, a project reached through a symbolic link keeps the link's
# spelling. The framework inside the project was read as outside: no
# command, where the installer writes the contract.
if command -v cygpath >/dev/null 2>&1; then
  D479_W="$(cygpath -m "$PAR469")"
  D479_U="/$(printf '%s' "${D479_W%%:*}" | tr '[:upper:]' '[:lower:]')${D479_W#?:}"
  c469_same "contract (479): hook = installer — project /c/..., framework C:/... (DEF-588-04)" "$P469_FW" "$D479_W/ia-engineering" "$D479_U"
  ss_check_has  "contract (479): project /c/..., framework C:/... — the command from the project root (DEF-588-04)" yes "From the project root, run ./ia-engineering/Adapters/scripts/setup-project-bootstrap.sh node, which"
  ss_check_has  "contract (482): project /c/..., framework C:/... — the state file's command from the project root (DEF-588-04)" yes "run ./ia-engineering/Adapters/scripts/create-session-state.sh, which"
  c469_same "contract (479): hook = installer — project C:/..., framework /c/... (DEF-588-04)" "$P469_FW" "$D479_U/ia-engineering" "$D479_W"
elif ln -s "$PAR469" "$SSBASE/link479" 2>/dev/null && [ -L "$SSBASE/link479" ]; then
  c469_same "contract (479): hook = installer — project through a symbolic link, framework by its own path (DEF-588-04)" "$P469_FW" "$P469_FW" "$SSBASE/link479"
  ss_check_has  "contract (479): project through a symbolic link — the command from the project root (DEF-588-04)" yes "From the project root, run ./ia-engineering/Adapters/scripts/setup-project-bootstrap.sh node, which"
  ss_check_has  "contract (482): project through a symbolic link — the state file's command from the project root (DEF-588-04)" yes "run ./ia-engineering/Adapters/scripts/create-session-state.sh, which"
  rm -f "$SSBASE/link479"
else
  c469_na "contract (479): hook = installer — one directory in two spellings (DEF-588-04)" "neither cygpath nor a symbolic link on this platform"
fi
# The adoption commit is the oldest that added .ia-engineering/stack (#589
# item 3). Adopted on a branch (A), adopted again on the main line (A2, the
# same file), then the branch merged: the merge is the same as both parents
# for that path, so git log's history simplification follows the first
# parent only and A is never listed. Counted from A2, the line said 2
# commits; from A, the adoption, 3 have landed: F1, P1 and A2.
L479="$(ss_repo landed479)"
ss_minimal_fw "$L479/ia-engineering"
cp "$REAL_FW/Templates/PROJECT_CLAUDE.md" "$L479/ia-engineering/Templates/"
l479_commit() {  # <message> <date> — commit what is staged, at that date
  GIT_AUTHOR_DATE="$2" GIT_COMMITTER_DATE="$2" git -C "$L479" commit -qm "$1"
}
git -C "$L479" checkout -q -b side479
printf 'node\n' > "$L479/.ia-engineering/stack"
git -C "$L479" add .ia-engineering/stack && l479_commit A '2030-01-02T00:00:00 +0000'
echo f1 > "$L479/f1.txt"; git -C "$L479" add f1.txt && l479_commit F1 '2030-01-03T00:00:00 +0000'
git -C "$L479" checkout -q -
echo p1 > "$L479/p1.txt"; git -C "$L479" add p1.txt && l479_commit P1 '2030-01-04T00:00:00 +0000'
mkdir -p "$L479/.ia-engineering"; printf 'node\n' > "$L479/.ia-engineering/stack"
git -C "$L479" add .ia-engineering/stack && l479_commit A2 '2030-01-05T00:00:00 +0000'
GIT_AUTHOR_DATE='2030-01-06T00:00:00 +0000' GIT_COMMITTER_DATE='2030-01-06T00:00:00 +0000' git -C "$L479" merge -q --no-ff -m merge side479
ss_run "$L479" "$SESSTART" ''
ss_check_has  "contract (479): a merged history — counted from the oldest commit that added the stack file (#589 item 3)" yes "and 3 commit(s), merges not counted, have landed since the adoption commit"
# A framework reached through .., outside: no command (CR-469-02).
c469_same "contract (469): hook = installer — a framework reached through .. (CR-469-02)" "$PAR469/../fwout469" "$PAR469/../fwout469"
ss_check_has  "contract (469): a framework reached through .. — no command (CR-469-02)" no "From the project root, run"
# A sibling whose name extends the project's (par469fw beside par469) is
# outside: only the / after the project's directory says so (CR-469-11).
cp -R "$FWOUT469" "${PAR469}fw"
c469_same "contract (469): hook = installer — a sibling named as the project plus fw (CR-469-11)" "${PAR469}fw"
ss_check_has  "contract (469): a sibling named as the project plus fw — no command (CR-469-11)" no "From the project root, run"
rm -rf "${PAR469}fw"
# The framework's place cannot be resolved where the hook's own working
# directory is gone: the line stays neutral, no command (CR-469-11).
P469_GONE="$SSBASE/gone469"
mkdir -p "$P469_GONE"
SS_OUT="$(cd "$P469_GONE" && rmdir "$P469_GONE" 2>/dev/null; [ -d "$P469_GONE" ] && exit 3
  printf '' | CLAUDE_PROJECT_DIR="$PAR469" IAENG_FRAMEWORK="$P469_FW" XDG_CACHE_HOME="$SSBASE/cache" bash "$SESSTART" 2>&1)"
if [ -d "$P469_GONE" ]; then
  c469_na "contract (469): run from a removed working directory — neutral, no command (CR-469-11)" "a working directory cannot be removed on this platform"
  rmdir "$P469_GONE"
else
  ss_check_has  "contract (469): run from a removed working directory — the neutral line (CR-469-11)" yes "1. CLAUDE.md does not exist yet. The DevOps Engineer writes it from"
  ss_check_has  "contract (469): run from a removed working directory — no command (CR-469-11)" no "From the project root, run"
fi
# The three branches that keep the two answers equal (CR-469-05).
echo '# A' > "$P469_FW/AGENTS.md"
c469_same "contract (469): hook = installer — an AGENTS.md inside the framework, left out (CR-469-05)" "$P469_FW"
rm -f "$P469_FW/AGENTS.md"
mkdir -p "$PAR469/.claude"; echo '# A' > "$PAR469/.claude/AGENTS.md"; printf '.claude/\n' > "$PAR469/.gitignore"
c469_same "contract (469): hook = installer — .claude/AGENTS.md, .claude/ ignored by git (CR-469-05)" "$P469_FW"
rm -rf "$PAR469/.claude" "$PAR469/.gitignore"
ln -s nowhere "$PAR469/CLAUDE.md" 2>/dev/null
if [ -L "$PAR469/CLAUDE.md" ]; then
  c469_same "contract (469): hook = installer — CLAUDE.md, a dangling link (CR-469-05)" "$P469_FW"
  ss_check_has  "contract (469): CLAUDE.md, a dangling link — named CLAUDE.md, not another letter case (CR-469-12)" yes "  1. CLAUDE.md — the project's stable contract."
else
  c469_na "contract (469): hook = installer — CLAUDE.md, a dangling link (CR-469-05)" "ln -s made no symbolic link on this platform"
fi
rm -f "$PAR469/CLAUDE.md"
# A CLAUDE.md that is a directory: not a regular file, on every platform.
mkdir "$PAR469/CLAUDE.md"
c469_same "contract (469): hook = installer — CLAUDE.md, a directory (CR-469-12)" "$P469_FW"
ss_check_has  "contract (469): CLAUDE.md, a directory — named CLAUDE.md, not another letter case (CR-469-12)" yes "  1. CLAUDE.md — the project's stable contract."
rmdir "$PAR469/CLAUDE.md"
# A glob lists a dangling link, so the exact-name test decides only where the
# directory cannot be listed: .claude/ without read permission.
mkdir -p "$PAR469/.claude"; echo '# C' > "$PAR469/.claude/CLAUDE.md"; chmod 311 "$PAR469/.claude"
if ! ls "$PAR469/.claude" >/dev/null 2>&1 && [ -e "$PAR469/.claude/CLAUDE.md" ]; then
  c469_same "contract (469): hook = installer — .claude/CLAUDE.md where .claude/ cannot be listed, the exact name (CR-469-05)" "$P469_FW"
else
  c469_na "contract (469): hook = installer — .claude/CLAUDE.md where .claude/ cannot be listed, the exact name (CR-469-05)" "a directory without read permission is still listed here (Windows, or root)"
fi
chmod 755 "$PAR469/.claude"; rm -rf "$PAR469/.claude"
TOTAL=$((TOTAL + 1))
P469_INST="$(sed -n 's/^VALID_STACKS="\([^"]*\)"$/\1/p' "$REAL_FW/Adapters/scripts/setup-project-bootstrap.sh")"
P469_HOOK="$(sed -n 's/^SS_STACKS="\([^"]*\)".*/\1/p' "$SESSTART")"
if [ -n "$P469_INST" ] && [ "$P469_INST" = "$P469_HOOK" ]; then
  [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "contract (469): hook = installer — the list of stacks"
else
  FAILED=$((FAILED + 1))
  printf '   FAIL  %s: installer [%s], hook [%s]\n' "contract (469): hook = installer — the list of stacks" "$P469_INST" "$P469_HOOK"
fi

# Last, as it changes the fixture: the printed command, run as printed.
ss_run "$PAR469" "$SESSTART" ''
P469_CMD="$(sed -n 's/.*From the project root, run \(.*\), which writes a minimal CLAUDE.md.*/\1/p' <<< "$SS_OUT" | head -n 1)"
P469_RUN="$(cd "$PAR469" && eval "$P469_CMD" 2>&1)"; P469_RC=$?
TOTAL=$((TOTAL + 1))
if [ -n "$P469_CMD" ] && [ "$P469_RC" -eq 0 ] && [ -f "$PAR469/CLAUDE.md" ] && [ -f "$PAR469/.ia-engineering/SESSION_STATE.md" ]; then
  [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "contract (469): the printed command runs as printed, and writes both files"
else
  FAILED=$((FAILED + 1))
  printf '   FAIL  %s: command [%s], exit %s: %s\n' "contract (469): the printed command runs as printed, and writes both files" "$P469_CMD" "$P469_RC" "$(printf '%s' "$P469_RUN" | tail -c 300)"
fi
# The clause held true (DEF-588-01): an installed file that differs from the
# framework's, as after an upgrade, and the same command again.
rm -f "$PAR469/CLAUDE.md" "$PAR469/.ia-engineering/SESSION_STATE.md"
echo '# changed here' >> "$PAR469/.github/workflows/pr-validation.yml"
P469_RUN="$(cd "$PAR469" && eval "$P469_CMD" 2>&1)"; P469_RC=$?
TOTAL=$((TOTAL + 1))
# Each part of the clause: both files written, the differing file listed
# under "Problems reported", a non-zero exit.
if [ "$P469_RC" -ne 0 ] && [ -f "$PAR469/CLAUDE.md" ] && [ -f "$PAR469/.ia-engineering/SESSION_STATE.md" ] \
   && [[ $P469_RUN == *"--- Problems reported ---"* ]] && [[ $P469_RUN == *"differ from the framework's Adapter"* ]] \
   && [[ $P469_RUN == *".github/workflows/pr-validation.yml"* ]]; then
  [ "$VERBOSE" -eq 1 ] && printf '   ok    %s (exit %s)\n' "contract (469): a differing installed file — both files written, the file listed under Problems reported, non-zero exit (DEF-588-01)" "$P469_RC"
else
  FAILED=$((FAILED + 1))
  printf '   FAIL  %s: exit %s: %s\n' "contract (469): a differing installed file — both files written, the file listed under Problems reported, non-zero exit (DEF-588-01)" "$P469_RC" "$(printf '%s' "$P469_RUN" | tail -c 300)"
fi

# --- Before the adoption commit (WU-IAENG-470, #570) -------------------------
# The installation leaves the framework's import staged, uncommitted on
# purpose, until the adoption commit, and the first adopter of v0.0.16 had
# the stop gate block seven stops in seven turns of its first hour (B4, B11).
# There, tracked changes do not block and one fixed line says so, only while
# every tracked change is the import itself and HEAD does not hold the
# framework (review round 1 of PR #591). Each fixture below that must still
# block holds one condition of the lift: the lift comes back when that
# condition is removed from stop-gate.sh.
echo "== stop-gate and session-start: before the adoption commit (WU-IAENG-470)"
w470_line() {  # <count> — the one line the gate prints there, whole
  printf '%s' "iaeng: stop gate — not blocking: $1 tracked change(s) uncommitted, all of them the framework's import (its directory, .gitmodules) staged, and the framework is not yet committed: this is the installation, left uncommitted on purpose until the adoption commit. Any other uncommitted tracked change blocks the stop."
}
W470_SRC="$SSBASE/fw470src"  # the framework's repository a submodule is added from
ss_minimal_fw "$W470_SRC"
git -C "$W470_SRC" init -q
git -C "$W470_SRC" config user.email t@t.com
git -C "$W470_SRC" config user.name t
git -C "$W470_SRC" config commit.gpgsign false
git -C "$W470_SRC" add -A && git -C "$W470_SRC" commit -qm fw >/dev/null
w470_init() {  # <name> — a repository with no commit, under $SSBASE/<name>
  local dir="$SSBASE/$1"
  mkdir -p "$dir/.ia-engineering"
  git -C "$dir" init -q
  git -C "$dir" config user.email t@t.com
  git -C "$dir" config user.name t
  git -C "$dir" config commit.gpgsign false
  printf '%s' "$dir"
}
w470_gitlink() {  # <project> — the framework imported by the real git submodule add: a gitlink and .gitmodules, staged
  git -C "$1" -c protocol.file.allow=always submodule add -q "$W470_SRC" ia-engineering >/dev/null 2>&1
}
w470_vendored() {  # <project> — the framework copied into the project, staged
  ss_minimal_fw "$1/ia-engineering"
  git -C "$1" add ia-engineering 2>/dev/null
}
w470_adopted() {  # <name> — one commit, then the adoption commit: the stack file and a copied framework
  local dir
  dir="$(ss_repo "$1")"
  printf 'node\n' > "$dir/.ia-engineering/stack"
  w470_vendored "$dir"
  git -C "$dir" add .ia-engineering/stack 2>/dev/null
  git -C "$dir" commit -qm adoption
  printf '%s' "$dir"
}
w470_exact() {  # <label> <count> — the last ss_run exited 0 and printed exactly the line
  local want
  want="$(w470_line "$2")"
  TOTAL=$((TOTAL + 1))
  if [ "$SS_RC" -eq 0 ] && [ "$SS_OUT" = "$want" ]; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "$1"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s: want exit 0 and [%s], got exit %s and [%s]\n' "$1" "$want" "$SS_RC" "$(printf '%s' "$SS_OUT" | head -c 300)"
  fi
}

# The state the installation leaves: the real git submodule add, and a copied
# framework staged with git add, in a project with no commit and in one with
# a history. Fails if the lift is gone (exit 2), if the line prints anything
# read from the repository or miscounts, or if it is followed by anything
# (the state checks are not run). The submodule's gitlink is an index entry
# of the framework's own path: without the status's proof of (b) for it, the
# submodule's lift is gone.
W470_NEW="$(w470_init new)"; w470_gitlink "$W470_NEW"
ss_run "$W470_NEW" "$STOPGATE"
w470_exact "stop-gate (470): no commit, git submodule add — not blocking, the one line, 2 changes (B4)" 2
W470_OLD="$(ss_repo existing470)"; w470_gitlink "$W470_OLD"
ss_run "$W470_OLD" "$STOPGATE"
w470_exact "stop-gate (470): a history, git submodule add — not blocking, the one line, 2 changes (B4)" 2
W470_COPYNEW="$(w470_init copynew470)"; w470_vendored "$W470_COPYNEW"
ss_run "$W470_COPYNEW" "$STOPGATE"
w470_exact "stop-gate (470): no commit, a copied framework staged — not blocking, the one line, 3 changes" 3
# A framework planted in a repository that has none is an import like any
# other: it lifts the block for itself, and for nothing else (below).
W470_COPY="$(ss_repo copy470)"; w470_vendored "$W470_COPY"
ss_run "$W470_COPY" "$STOPGATE"
w470_exact "stop-gate (470): a history, a copied framework staged — not blocking, the one line, 3 changes" 3
# The loop guard holds on this line as on every other. Fails if the new path
# does not yield to it.
ss_run "$W470_NEW" "$STOPGATE" '{"stop_hook_active":true}'
ss_check_silent "stop-gate (470): loop guard — before the adoption commit: exit 0, nothing printed"

# From the adoption commit on, the gate is the gate it was.
W470_ADOPTED="$(w470_adopted adopted470)"
echo b >> "$W470_ADOPTED/f.txt"
ss_run "$W470_ADOPTED" "$STOPGATE"
ss_check_rc   "stop-gate (470): adopted, a tracked change — blocks" 2
ss_check_has  "stop-gate (470): adopted — the message it always gave" yes "tracked files have uncommitted changes"

# (a) EVERY TRACKED CHANGE IS THE IMPORT. Each fixture holds an import that
# lifts on its own, and one change more that is not the import. Fails if
# a line that is neither the framework's nor .gitmodules is let through.
W470_BESIDE="$(ss_repo beside470)"; w470_gitlink "$W470_BESIDE"
echo b >> "$W470_BESIDE/f.txt"
ss_run "$W470_BESIDE" "$STOPGATE"
ss_check_rc   "stop-gate (470): a project file modified beside the staged submodule — blocks" 2
ss_check_has  "stop-gate (470): beside the import — the message it always gave" yes "tracked files have uncommitted changes"
W470_PLANT="$(ss_repo plant470)"; w470_vendored "$W470_PLANT"
echo x > "$W470_PLANT/app.txt"; git -C "$W470_PLANT" add app.txt
ss_run "$W470_PLANT" "$STOPGATE"
ss_check_rc   "stop-gate (470): a planted framework and a new project file, both staged — blocks" 2
# Staged as an addition, with nothing unstaged: the submodule's content
# changed after it was staged (AM). Fails if the second column is not read.
W470_AM="$(w470_init am470)"; w470_gitlink "$W470_AM"
echo x >> "$W470_AM/ia-engineering/Core/AGENT_CONDUCT.md"
ss_run "$W470_AM" "$STOPGATE"
ss_check_rc   "stop-gate (470): the staged submodule changed again, unstaged — blocks" 2
# .gitmodules staged, and not changed since (AM). Fails if any status of
# .gitmodules passes.
W470_GM="$(w470_init gm470)"; w470_gitlink "$W470_GM"
printf '# x\n' >> "$W470_GM/.gitmodules"
ss_run "$W470_GM" "$STOPGATE"
ss_check_rc   "stop-gate (470): .gitmodules changed again, unstaged, beside the submodule — blocks" 2
# A file beside the framework's directory whose name only begins like it.
# Fails if the framework's own path is matched as a prefix.
W470_PREFIX="$(w470_init prefix470)"; w470_gitlink "$W470_PREFIX"
echo x > "$W470_PREFIX/ia-engineering-notes"
git -C "$W470_PREFIX" add ia-engineering-notes
ss_run "$W470_PREFIX" "$STOPGATE"
ss_check_rc   "stop-gate (470): a staged ia-engineering-notes beside the submodule — blocks" 2
# .gitmodules alone, the framework on disk and not in the index: no line is
# the framework's. Fails if no addition at all is taken for the import.
W470_GMONLY="$(w470_init gmonly470)"
ss_minimal_fw "$W470_GMONLY/ia-engineering"
printf '[submodule "x"]\n' > "$W470_GMONLY/.gitmodules"
git -C "$W470_GMONLY" add .gitmodules
ss_run "$W470_GMONLY" "$STOPGATE"
ss_check_rc   "stop-gate (470): .gitmodules staged alone, the framework not in the index — blocks" 2
# The framework's own repository, every file staged as an addition before
# its first commit: the framework is the project, never an import.
W470_SELF="$(w470_init self470)"; ss_minimal_fw "$W470_SELF"
git -C "$W470_SELF" add Core Templates Adapters
ss_run "$W470_SELF" "$STOPGATE"
ss_check_rc   "stop-gate (470): the framework's own repository, no commit, all staged — blocks" 2
# A project that never adopted, its framework committed and changed inside:
# a modification is no addition. Fails if any status letter counts as one.
W470_HOOKSONLY="$(ss_repo hooksonly470)"
w470_vendored "$W470_HOOKSONLY"; git -C "$W470_HOOKSONLY" commit -qm framework
echo x >> "$W470_HOOKSONLY/ia-engineering/Core/AGENT_CONDUCT.md"
git -C "$W470_HOOKSONLY" add ia-engineering
ss_run "$W470_HOOKSONLY" "$STOPGATE"
ss_check_rc   "stop-gate (470): never adopted, the framework committed and changed — blocks" 2

# (b) HEAD DOES NOT HOLD THE FRAMEWORK. A framework committed as a copy, and
# no stack file ever committed (only setup-project-bootstrap.sh writes one):
# a vendored copy upgraded with a new file. Every line is an addition below
# the framework's directory, so only (b) holds the block. Fails if the index
# is not compared with the additions.
W470_UPG="$(ss_repo upgrade470)"
w470_vendored "$W470_UPG"; git -C "$W470_UPG" commit -qm framework
echo x > "$W470_UPG/ia-engineering/Core/NEW.md"; git -C "$W470_UPG" add ia-engineering/Core/NEW.md
ss_run "$W470_UPG" "$STOPGATE"
ss_check_rc   "stop-gate (470): a file staged under a framework HEAD holds, no stack file committed — blocks" 2
# The same with a project change beside it, the review's reproduction.
W470_REPRO="$(ss_repo repro470)"
w470_vendored "$W470_REPRO"; git -C "$W470_REPRO" commit -qm framework
echo x > "$W470_REPRO/ia-engineering/Core/NEW.md"; git -C "$W470_REPRO" add ia-engineering/Core/NEW.md
echo b >> "$W470_REPRO/f.txt"
ss_run "$W470_REPRO" "$STOPGATE"
ss_check_rc   "stop-gate (470): no stack file committed, a framework file added and a project change — blocks" 2
ss_check_has  "stop-gate (470): no stack file committed — the message it always gave" yes "tracked files have uncommitted changes"

# THE PROCESS BUDGET (WU-IAENG-410): the stand-ins of the budget above. A
# dirty stop with a project change starts nothing new: git once (the status),
# as before, the shell refusing the line. The submodule's import: git once
# too, the status proving (b). A copied framework: git twice (the status, the
# index listing), whether it lifts or not. Fails if git runs before the
# shell's check, if the submodule costs the listing, or if the line costs a
# text tool.
w470_budget() {  # <label> <project> <git wanted> <starts at most> <exit wanted>
  local g all
  : > "$SHIMLOG"
  PATH="$SHIMS_ON_PATH:$PATH" ss_run "$2" "$STOPGATE"
  g="$(grep -c '^git$' "$SHIMLOG")"
  all="$(wc -l < "$SHIMLOG" | tr -d ' ')"
  TOTAL=$((TOTAL + 1))
  if [ "$SS_RC" -eq "$5" ] && [ "$g" -eq "$3" ] && [ "$all" -le "$4" ]; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "$1"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s: exit %s, git %s, %s starts: %s\n' "$1" "$SS_RC" "$g" "$all" "$(sort "$SHIMLOG" | uniq -c | tr '\n' ' ')"
  fi
}
w470_budget "stop-gate (470): budget — adopted, a tracked change: git once, as before" "$W470_ADOPTED" 1 5 2
w470_budget "stop-gate (470): budget — a project change beside the submodule: git once" "$W470_BESIDE" 1 5 2
w470_budget "stop-gate (470): budget — git submodule add: git once, at most 3 starts" "$W470_NEW" 1 3 0
w470_budget "stop-gate (470): budget — a copied framework: git twice, at most 4 starts" "$W470_COPYNEW" 2 4 0
w470_budget "stop-gate (470): budget — a file staged under a committed framework: git twice, then the block" "$W470_UPG" 2 6 2

# F1 and C22: the state file's line in a project with no commit. The command
# it gives refuses there, and the line asked for it "before any other
# action" (with a contract) or "after the contract" (without one, a contract
# that may itself be written before the first commit).
W470_SS="$(w470_init nocommit470)"; w470_gitlink "$W470_SS"
cp "$REAL_FW/Templates/PROJECT_CLAUDE.md" "$W470_SS/ia-engineering/Templates/"
printf '.ia-engineering/SESSION_STATE.md\n' > "$W470_SS/.gitignore"
echo '# C' > "$W470_SS/CLAUDE.md"
ss_run "$W470_SS" "$SESSTART" ''
ss_check_has  "session-start (470): no commit, a contract — never before any other action (F1)" no "before any other action"
ss_check_has  "session-start (470): no commit, a contract — says when the file comes (F1)" yes "2. .ia-engineering/SESSION_STATE.md does not exist. This project has no commit yet, and the command this line gives refuses before the first commit, so do not create it now. The installation writes it (setup-project-bootstrap.sh); otherwise it comes after the adoption commit: then, from the project root, run ./ia-engineering/Adapters/scripts/create-session-state.sh, which writes"
# What the line says of the command stays true: run as printed, it refuses.
W470_CMD="$(sed -n 's/.*from the project root, run \(.*\), which writes the Template block.*/\1/p' <<< "$SS_OUT" | head -n 1)"
W470_RUN="$(cd "$W470_SS" && eval "$W470_CMD" 2>&1)"; W470_RC=$?
TOTAL=$((TOTAL + 1))
if [ -n "$W470_CMD" ] && [ "$W470_RC" -eq 1 ] && [ ! -e "$W470_SS/.ia-engineering/SESSION_STATE.md" ] && [[ $W470_RUN == *"no commit yet"* ]]; then
  [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "session-start (470): no commit — the command the line gives refuses there, as it says"
else
  FAILED=$((FAILED + 1))
  printf '   FAIL  %s: command [%s], exit %s: %s\n' "session-start (470): no commit — the command the line gives refuses there, as it says" "$W470_CMD" "$W470_RC" "$(printf '%s' "$W470_RUN" | head -c 300)"
fi
rm -f "$W470_SS/CLAUDE.md"
ss_run "$W470_SS" "$SESSTART" ''
ss_check_has  "session-start (470): no commit, no contract — the contract first, after the adoption commit (C22)" yes "otherwise it comes after the adoption commit, once the contract, item 1, exists: then, from the project root, run"
ss_check_has  "session-start (470): no commit, no contract — no longer \"after the contract, item 1, not before\" with a command that refuses (C22)" no "Create it after the contract, item 1, not before"
# The stop gate's reminder, in the same project (#589 item 2): it named the
# command that creates the state file, which refuses before the first
# commit. It now says what session-start.sh item 2 says there. Nothing
# staged, so the gate reaches the state check.
W479_SG="$(w470_init nocommit479)"; ss_minimal_fw "$W479_SG/ia-engineering"
ss_run "$W479_SG" "$STOPGATE"
ss_check_rc   "stop-gate (479): no commit, no state file — not blocking" 0
ss_check_has  "stop-gate (479): no commit, no state file — says when the file comes (#589 item 2)" yes "This project has no commit yet, and the command that creates it refuses before the first commit, so do not create it now. The installation writes it (setup-project-bootstrap.sh); otherwise it comes after the adoption commit: then, from the project root, run ./ia-engineering/Adapters/scripts/create-session-state.sh, which writes"
W479_CMD="$(sed -n 's/.*from the project root, run \(.*\), which writes the Template block.*/\1/p' <<< "$SS_OUT" | head -n 1)"
W479_RUN="$(cd "$W479_SG" && eval "$W479_CMD" 2>&1)"; W479_RC=$?
TOTAL=$((TOTAL + 1))
if [ -n "$W479_CMD" ] && [ "$W479_RC" -eq 1 ] && [[ $W479_RUN == *"no commit yet"* ]]; then
  [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "stop-gate (479): no commit — the command the reminder gives refuses there, as it says"
else
  FAILED=$((FAILED + 1))
  printf '   FAIL  %s: command [%s], exit %s\n' "stop-gate (479): no commit — the command the reminder gives refuses there, as it says" "$W479_CMD" "$W479_RC"
fi
ss_run "$STATETEMPLATE" "$STOPGATE"
ss_check_has  "stop-gate (479): a project with a commit — the reminder does not say there is none" no "no commit yet"

# --- Every SessionStart source, the same read-first context (WU-IAENG-373) ---
# /clear starts a new session (payload "source": "clear"); it must get what a
# startup gets — SESSION_STATE read, its Next Step printed — not a shorter or
# different context. The payload is the one Claude Code sends, per source;
# the output is compared whole, so any branch on the source would show.
# Since WU-IAENG-452 the hook branches on clear and compact, but only in
# parts this fixture does not reach: the tier map and the drift check need a
# framework root, which it has none of, and the context-alert check prints
# nothing under its defaults. tests/session-start-budget.sh compares those
# per source.
{
  echo '# SESSION STATE — test'
  echo '_Last updated: 24 September 2026, afternoon by Tester_'
  echo '## Next Step'
  echo 'resume the Work Unit after /clear'
} > "$FRESH/.ia-engineering/SESSION_STATE.md"
touch "$FRESH/.ia-engineering/SESSION_STATE.md"
ss_payload() { printf '{"session_id":"t","transcript_path":"/nonexistent","cwd":"%s","hook_event_name":"SessionStart","source":"%s"}' "$FRESH" "$1"; }
ss_run "$FRESH" "$SESSTART" "$(ss_payload startup)"
SS_STARTUP_OUT="$SS_OUT"
ss_check_rc   "session-start: source startup — exits 0" 0
ss_check_has  "session-start: source startup — SESSION_STATE's Next Step is printed" yes "resume the Work Unit after /clear"
for ss_src in clear resume compact; do
  ss_run "$FRESH" "$SESSTART" "$(ss_payload "$ss_src")"
  ss_check_rc   "session-start: source $ss_src — exits 0" 0
  ss_check_has  "session-start: source $ss_src — SESSION_STATE's Next Step is printed" yes "resume the Work Unit after /clear"
  TOTAL=$((TOTAL + 1))
  if [ "$SS_OUT" = "$SS_STARTUP_OUT" ]; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "session-start: source $ss_src — output identical to startup"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s\n' "session-start: source $ss_src — output identical to startup"
    diff <(printf '%s\n' "$SS_STARTUP_OUT") <(printf '%s\n' "$SS_OUT") | head -10 | sed 's/^/         /'
  fi
done

# --- Tier map in force (WU-IAENG-336, issue #212) ------------------------
# A Main Agent applying a Lightweight Tier Override in a project whose
# tier-map gave every tier claude-opus-5-5 dispatched with "sonnet": nothing
# the session read named the Lightweight model. The hook now prints the map
# the generator resolves. These fixtures are throwaway projects pointed at the
# REAL framework (IAENG_FRAMEWORK), so the real generate-agents.sh resolves.
FRAMEWORK="$(cd "$HOOKS/../../../.." && pwd)"
export IAENG_FRAMEWORK="$FRAMEWORK"

TM_SAME="$(ss_repo tiermap-same)"
printf '%s\n' 'map=strategic=claude-opus-5-5,standard=claude-opus-5-5,lightweight=claude-opus-5-5,frontier=fable' \
  'effort-map=strategic=high,standard=,lightweight=,frontier=' > "$TM_SAME/.ia-engineering/tier-map"
ss_run "$TM_SAME" "$SESSTART" ''
ss_check_rc   "session-start: tier-map present — exits 0" 0
ss_check_has  "session-start: tier-map present — prints the map in force and its source" yes "Tier map in force — mapping: file ("
ss_check_has  "session-start: tier-map present — names the Lightweight model of the map" yes "lightweight=claude-opus-5-5,"
ss_check_has  "session-start: tier-map present — states the override rule" yes "never on a model or alias of the Main Agent's own choosing"
ss_check_has  "session-start: every tier on one model — says an override passes no model" yes "all map to claude-opus-5-5: an override between them changes no model — dispatch without a model parameter."

TM_DEFAULTS="$(ss_repo tiermap-defaults)"
ss_run "$TM_DEFAULTS" "$SESSTART" ''
ss_check_has  "session-start: no tier-map — prints the target defaults, said so" yes "Tier map in force — mapping: defaults (target claude-code"
ss_check_has  "session-start: no tier-map — names the default Lightweight model" yes "lightweight=haiku,"
ss_check_has  "session-start: tiers on different models — no same-model line" no "an override between them changes no model"

# The same generator call checks the Employees' agents (WU-IAENG-434). A path
# of .claude/agents/ that holds the project's own file, without the generated
# header, or an entry that is not a regular file, is never replaced by a
# generation: it is named in a clause of its own, with what frees the path,
# never as an agent whose framework root is another framework (#526).
AG_OWN="$(ss_repo agents-own)"
mkdir -p "$AG_OWN/.claude/agents/software-architect.md"
printf '%s\n' "---" "name: devops-engineer" "description: This project's own DevOps agent, written by hand." "---" "" \
  "You keep this project's deployments green." > "$AG_OWN/.claude/agents/devops-engineer.md"
ss_run "$AG_OWN" "$SESSTART" ''
ss_check_has  "session-start: the project's own agent file — named in a clause of its own (#526)" yes "agent paths hold something that is not a generated agent (software-architect, devops-engineer): the project's own file, or an entry that is not a regular file, which a generation never replaces, so its Employee has no agent until the path is free. Before regenerating, rename the project's agent (its file, and the name: in its frontmatter) or move it elsewhere; an entry that is not a regular file can only be moved."
ss_check_has  "session-start: the project's own agent file — not said to name another framework root (#526)" no "the framework root each one names"
ss_check_has  "session-start: the project's own agent file — no moved-project clause (#526)" no "If the project moved"

TM_PARTIAL="$(ss_repo tiermap-partial)"
printf '%s\n' 'map=strategic=big,standard=mid,lightweight=mid,frontier=top' > "$TM_PARTIAL/.ia-engineering/tier-map"
ss_run "$TM_PARTIAL" "$SESSTART" ''
ss_check_has  "session-start: lightweight equal to standard only — no same-model line" no "an override between them changes no model"
ss_check_has  "session-start: lightweight equal to standard only — map printed" yes "map=strategic=big,standard=mid,lightweight=mid,frontier=top"

TM_BAD="$(ss_repo tiermap-malformed)"
printf '%s\n' 'map=bogus=x' > "$TM_BAD/.ia-engineering/tier-map"
ss_run "$TM_BAD" "$SESSTART" ''
ss_check_rc   "session-start: malformed tier-map — still exits 0 (never blocks)" 0
ss_check_has  "session-start: malformed tier-map — reports it, not silent" yes "WARNING: the tier map could not be resolved — "
ss_check_has  "session-start: malformed tier-map — names the generator's reason" yes "entry: bogus=x"
ss_check_has  "session-start: malformed tier-map — tells the Main Agent not to pick a model" yes "ask the Director rather than pick one"
ss_check_has  "session-start: malformed tier-map — prints no map in force" no "Tier map in force"

unset IAENG_FRAMEWORK
ss_run "$CLAUDEPRESENT" "$SESSTART" ''
ss_check_has  "session-start: framework root not found — no tier map line" no "Tier map in force"
ss_check_has  "session-start: framework root not found — no tier map warning" no "the tier map could not be resolved"

rm -rf "$SSBASE"

# --- Usage dashboard: Stop hook, installers, /dashboard (WU-IAENG-342) -------
# Its own file, so it can be run alone (tests/dashboard.sh); its checks are
# counted here. A run that reports no counts is a failure, never a pass.
DASH_COUNTS="$(mktemp "${TMPDIR:-/tmp}/iaeng-dash-counts.XXXXXX")"
DASH_ARGS=()
[ "$VERBOSE" -eq 1 ] && DASH_ARGS=(--verbose)
IAENG_HOOK_TESTS_COUNTS="$DASH_COUNTS" bash "$HERE/dashboard.sh" ${DASH_ARGS[@]+"${DASH_ARGS[@]}"}
DASH_RC=$?
if read -r DASH_TOTAL DASH_FAILED < "$DASH_COUNTS" 2>/dev/null \
    && [[ "$DASH_TOTAL" =~ ^[0-9]+$ ]] && [[ "$DASH_FAILED" =~ ^[0-9]+$ ]] && [ "$DASH_TOTAL" -gt 0 ]; then
  TOTAL=$((TOTAL + DASH_TOTAL))
  FAILED=$((FAILED + DASH_FAILED))
  if [ "$DASH_RC" -ne 0 ] && [ "$DASH_FAILED" -eq 0 ]; then
    TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
    echo "   FAIL  tests/dashboard.sh exited $DASH_RC with no failed check counted"
  fi
else
  TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
  echo "   FAIL  tests/dashboard.sh reported no counts (exit $DASH_RC) — it could not run"
fi
rm -f "$DASH_COUNTS"

# --- Framework drift at session start (WU-IAENG-359) -------------------------
# Its own file too (tests/drift.sh), counted here the same way.
DRIFT_COUNTS="$(mktemp "${TMPDIR:-/tmp}/iaeng-drift-counts.XXXXXX")"
IAENG_HOOK_TESTS_COUNTS="$DRIFT_COUNTS" bash "$HERE/drift.sh" ${DASH_ARGS[@]+"${DASH_ARGS[@]}"}
DRIFT_RC=$?
if read -r DRIFT_TOTAL DRIFT_FAILED < "$DRIFT_COUNTS" 2>/dev/null \
    && [[ "$DRIFT_TOTAL" =~ ^[0-9]+$ ]] && [[ "$DRIFT_FAILED" =~ ^[0-9]+$ ]] && [ "$DRIFT_TOTAL" -gt 0 ]; then
  TOTAL=$((TOTAL + DRIFT_TOTAL))
  FAILED=$((FAILED + DRIFT_FAILED))
  if [ "$DRIFT_RC" -ne 0 ] && [ "$DRIFT_FAILED" -eq 0 ]; then
    TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
    echo "   FAIL  tests/drift.sh exited $DRIFT_RC with no failed check counted"
  fi
else
  TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
  echo "   FAIL  tests/drift.sh reported no counts (exit $DRIFT_RC) — it could not run"
fi
rm -f "$DRIFT_COUNTS"

# --- Context alert (WU-IAENG-380) ---------------------------------------------
# Its own file too (tests/context-alert.sh), counted here the same way.
ALERT_COUNTS="$(mktemp "${TMPDIR:-/tmp}/iaeng-alert-counts.XXXXXX")"
IAENG_HOOK_TESTS_COUNTS="$ALERT_COUNTS" bash "$HERE/context-alert.sh" ${DASH_ARGS[@]+"${DASH_ARGS[@]}"}
ALERT_RC=$?
if read -r ALERT_TOTAL ALERT_FAILED < "$ALERT_COUNTS" 2>/dev/null \
    && [[ "$ALERT_TOTAL" =~ ^[0-9]+$ ]] && [[ "$ALERT_FAILED" =~ ^[0-9]+$ ]] && [ "$ALERT_TOTAL" -gt 0 ]; then
  TOTAL=$((TOTAL + ALERT_TOTAL))
  FAILED=$((FAILED + ALERT_FAILED))
  if [ "$ALERT_RC" -ne 0 ] && [ "$ALERT_FAILED" -eq 0 ]; then
    TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
    echo "   FAIL  tests/context-alert.sh exited $ALERT_RC with no failed check counted"
  fi
else
  TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
  echo "   FAIL  tests/context-alert.sh reported no counts (exit $ALERT_RC) — it could not run"
fi
rm -f "$ALERT_COUNTS"

# --- Context statusLine (WU-IAENG-379) -----------------------------------------
# Its own file too (tests/context-statusline.sh), counted here the same way.
CTX_COUNTS="$(mktemp "${TMPDIR:-/tmp}/iaeng-ctx-counts.XXXXXX")"
IAENG_HOOK_TESTS_COUNTS="$CTX_COUNTS" bash "$HERE/context-statusline.sh" ${DASH_ARGS[@]+"${DASH_ARGS[@]}"}
CTX_RC=$?
if read -r CTX_TOTAL CTX_FAILED < "$CTX_COUNTS" 2>/dev/null \
    && [[ "$CTX_TOTAL" =~ ^[0-9]+$ ]] && [[ "$CTX_FAILED" =~ ^[0-9]+$ ]] && [ "$CTX_TOTAL" -gt 0 ]; then
  TOTAL=$((TOTAL + CTX_TOTAL))
  FAILED=$((FAILED + CTX_FAILED))
  if [ "$CTX_RC" -ne 0 ] && [ "$CTX_FAILED" -eq 0 ]; then
    TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
    echo "   FAIL  tests/context-statusline.sh exited $CTX_RC with no failed check counted"
  fi
else
  TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
  echo "   FAIL  tests/context-statusline.sh reported no counts (exit $CTX_RC) — it could not run"
fi
rm -f "$CTX_COUNTS"

# --- Own directory (WU-IAENG-400) ----------------------------------------------
# Its own file too (tests/own-dir.sh), counted here the same way.
OWN_COUNTS="$(mktemp "${TMPDIR:-/tmp}/iaeng-own-counts.XXXXXX")"
IAENG_HOOK_TESTS_COUNTS="$OWN_COUNTS" bash "$HERE/own-dir.sh" ${DASH_ARGS[@]+"${DASH_ARGS[@]}"}
OWN_RC=$?
if read -r OWN_TOTAL OWN_FAILED < "$OWN_COUNTS" 2>/dev/null \
    && [[ "$OWN_TOTAL" =~ ^[0-9]+$ ]] && [[ "$OWN_FAILED" =~ ^[0-9]+$ ]] && [ "$OWN_TOTAL" -gt 0 ]; then
  TOTAL=$((TOTAL + OWN_TOTAL))
  FAILED=$((FAILED + OWN_FAILED))
  if [ "$OWN_RC" -ne 0 ] && [ "$OWN_FAILED" -eq 0 ]; then
    TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
    echo "   FAIL  tests/own-dir.sh exited $OWN_RC with no failed check counted"
  fi
else
  TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
  echo "   FAIL  tests/own-dir.sh reported no counts (exit $OWN_RC) — it could not run"
fi
rm -f "$OWN_COUNTS"

# --- install-hooks.sh, a settings.json without "hooks" (WU-IAENG-437) --------
# Its own file too (tests/settings-shapes.sh), counted here the same way.
SHAPES_COUNTS="$(mktemp "${TMPDIR:-/tmp}/iaeng-shapes-counts.XXXXXX")"
IAENG_HOOK_TESTS_COUNTS="$SHAPES_COUNTS" bash "$HERE/settings-shapes.sh" ${DASH_ARGS[@]+"${DASH_ARGS[@]}"}
SHAPES_RC=$?
if read -r SHAPES_TOTAL SHAPES_FAILED < "$SHAPES_COUNTS" 2>/dev/null \
    && [[ "$SHAPES_TOTAL" =~ ^[0-9]+$ ]] && [[ "$SHAPES_FAILED" =~ ^[0-9]+$ ]] && [ "$SHAPES_TOTAL" -gt 0 ]; then
  TOTAL=$((TOTAL + SHAPES_TOTAL))
  FAILED=$((FAILED + SHAPES_FAILED))
  if [ "$SHAPES_RC" -ne 0 ] && [ "$SHAPES_FAILED" -eq 0 ]; then
    TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
    echo "   FAIL  tests/settings-shapes.sh exited $SHAPES_RC with no failed check counted"
  fi
else
  TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
  echo "   FAIL  tests/settings-shapes.sh reported no counts (exit $SHAPES_RC) — it could not run"
fi
rm -f "$SHAPES_COUNTS"

# --- ... and those counts reach the verdict (WU-IAENG-437, PR #473 review F2) -
# The block above is the only path by which a failing settings-shapes.sh
# makes this run fail. With its FAILED addition deleted, every check stayed
# green. So it is checked here as it is written: copied out of this file,
# from its header line to its last line, and run from TOTAL=0 FAILED=0
# against a stub settings-shapes.sh whose counts file and exit status each
# case chooses. The expected totals are the block's contract: a suite's two
# counts are added; a non-zero exit with no failed check counted is one
# failure more; no counts, counts that are not two numbers, or a total of
# zero (a suite that ran no check), is one failure. A block that cannot be
# copied out (its header renamed) fails every case, never passes one.
# agg_cases holds that contract once, for any block counted this way: the
# powershell-deny.sh block below is checked by it too (WU-IAENG-458, PR #537
# review Major 1; the total of zero, round 2 Major 1).
echo "== the settings-shapes.sh counts reach the total"
AGG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/iaeng-shapes-agg.XXXXXX")"
# agg_block <its header line, as a sed pattern> <its counts variable>: the
# block, copied out of this file from that header to its rm -f line.
agg_block() { sed -n "/^$1/,/^rm -f \"[\$]$2\"\$/p" "$HERE/run.sh"; }
# agg_case <suite file> <its block> <label> <the stub's counts line, empty for none> <its exit> <"TOTAL FAILED" the block must leave> [a line it must print]
agg_case() {
  local suite="$1" block="$2" label="$3" counts="$4" rc="$5" want="$6" say="${7:-}" out got
  TOTAL=$((TOTAL + 1))
  {
    echo '#!/usr/bin/env bash'
    [ -z "$counts" ] || echo "echo \"$counts\" > \"\$IAENG_HOOK_TESTS_COUNTS\""
    echo "exit $rc"
  } > "$AGG_DIR/$suite"
  {
    echo '#!/usr/bin/env bash'
    printf 'HERE=%q; DASH_ARGS=(); TOTAL=0; FAILED=0\n' "$AGG_DIR"
    printf '%s\n' "$block"
    echo "echo \"totals: \$TOTAL \$FAILED\""
  } > "$AGG_DIR/block.sh"
  out="$(bash "$AGG_DIR/block.sh" 2>&1)"
  got="$(printf '%s\n' "$out" | sed -n 's/^totals: //p')"
  if [ -n "$block" ] && [ "$got" = "$want" ] && { [ -z "$say" ] || grep -qF -- "$say" <<< "$out"; }; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "$label"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s\n         totals [%s], want [%s]; output: %s\n' "$label" "$got" "$want" "$(printf '%s' "$out" | tr '\n' ' ' | head -c 300)"
  fi
}
# agg_cases <suite file> <its block> <the checks the stub reports run>: the
# contract above, six cases. Each line the block must print names the suite.
agg_cases() {
  local suite="$1" block="$2" n="$3"
  agg_case "$suite" "$block" "a failing $suite ($n run, 2 failed, exit 1): both counts reach the total" "$n 2" 1 "$n 2"
  agg_case "$suite" "$block" "a passing $suite ($n run, exit 0): $n counted, none failed" "$n 0" 0 "$n 0"
  agg_case "$suite" "$block" "$suite exits 1 with no failed check counted: one failure more" "$n 0" 1 "$((n + 1)) 1" "tests/$suite exited 1 with no failed check counted"
  agg_case "$suite" "$block" "$suite writes no counts (exit 2): one failure" "" 2 "1 1" "tests/$suite reported no counts (exit 2)"
  agg_case "$suite" "$block" "$suite writes counts that are not two numbers: one failure" "$n two" 0 "1 1" "tests/$suite reported no counts (exit 0)"
  agg_case "$suite" "$block" "$suite writes a total of zero (0 0, exit 0), having run no check: one failure" "0 0" 0 "1 1" "tests/$suite reported no counts (exit 0)"
}
agg_cases settings-shapes.sh "$(agg_block '# --- install-hooks\.sh, a settings\.json without "hooks" (WU-IAENG-437)' SHAPES_COUNTS)" 38
rm -rf "$AGG_DIR"

# --- The installers and a .claude or .gitattributes that is a link (WU-IAENG-457)
# Its own file too (tests/claude-link.sh), counted here the same way.
LINK_COUNTS="$(mktemp "${TMPDIR:-/tmp}/iaeng-link-counts.XXXXXX")"
IAENG_HOOK_TESTS_COUNTS="$LINK_COUNTS" bash "$HERE/claude-link.sh" ${DASH_ARGS[@]+"${DASH_ARGS[@]}"}
LINK_RC=$?
if read -r LINK_TOTAL LINK_FAILED < "$LINK_COUNTS" 2>/dev/null \
    && [[ "$LINK_TOTAL" =~ ^[0-9]+$ ]] && [[ "$LINK_FAILED" =~ ^[0-9]+$ ]] && [ "$LINK_TOTAL" -gt 0 ]; then
  TOTAL=$((TOTAL + LINK_TOTAL))
  FAILED=$((FAILED + LINK_FAILED))
  if [ "$LINK_RC" -ne 0 ] && [ "$LINK_FAILED" -eq 0 ]; then
    TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
    echo "   FAIL  tests/claude-link.sh exited $LINK_RC with no failed check counted"
  fi
else
  TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
  echo "   FAIL  tests/claude-link.sh reported no counts (exit $LINK_RC) — it could not run"
fi
rm -f "$LINK_COUNTS"

# --- Escape-hatch hook: git recognition, quoted substitutions, the stash -------
# --- exemption (WU-IAENG-440) --------------------------------------------------
# What the case file cannot hold: a command on several lines, the lexer's exact
# output, the processes a call starts, and a large command read twice. The
# expected outputs are worked by hand from the grammar in strip-quotes.awk's
# header: a quoted region holding whitespace is dropped in the first reading
# and leaves its last path component, with a / before it, in the second; a
# backtick in double quotes opens a substitution in the second reading only;
# the second reading follows the first on a line of its own, only when it
# differs, after every record of the first. No command here starts with a /,
# which Git Bash would rewrite into a Windows path before jq read it.
echo "== escape-hatch: git recognition, quoted substitutions, stash exemption (WU-IAENG-440)"
expect_reason "escape-hatch: a git stash is not exempted by a read on the next line" \
  "$(mkbash $'git stash\ngit stash list')" "git stash sets work aside"
expect_reason "escape-hatch: a git stash is not exempted by a read on the line before" \
  "$(mkbash $'git stash list\ngit stash push -m x')" "git stash sets work aside"
expect_reason "escape-hatch: a backtick substitution in double quotes is read across lines" \
  "$(mkbash $'echo "`\ngit push --force\n`"')" "force-push or mirror-push"
# w440_lex <label> <input, given to the lexer without a line break> <exact output>
w440_lex() {
  local label="$1" in="$2" want="$3" got
  TOTAL=$((TOTAL + 1))
  got="$(printf '%s' "$in" | awk -f "$HOOKS/strip-quotes.awk"; printf x)"
  got="${got%x}"
  if [ "$got" = "$want" ]; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "$label"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s: got %q, want %q\n' "$label" "$got" "$want"
  fi
}
# The quoted path's last component names a command (rm), so the second
# reading keeps it (WU-IAENG-455: a component that names none is dropped).
w440_lex "lexer: the first reading is the earlier one, the second follows on its own line" \
  'rm -rf "a b/rm" /' $'rm -rf  /\nrm -rf /rm /'
w440_lex "lexer: a command the second reading would not change is read once" \
  'git commit -m "a b"' 'git commit -m '
w440_lex "lexer: a backtick in double quotes opens a substitution in the second reading" \
  "x=\"\`git push --force\`\"" $'x=\nx= git push --force '
# The third line is WU-IAENG-450's third reading: the substitution read as empty.
w440_lex "lexer: the quoted text before a substitution is kept in a command context" \
  "bash -c \"a \$(b) c\"" $'bash -c  b   c \nbash -c  a   b   c \nbash -c  a  c '
w440_lex "lexer: records are joined in the first reading as before, the second follows them all" \
  $'rm -rf "a b/rm" /\001x' $'rm -rf  /x\nrm -rf /rm /x'
# THE CAP COUNTS BOTH READINGS. The 2,000-segment cap counts every segment the
# lexer prints, so a command it reads twice is read up to 1,000 segments and
# refused from 1,001, where a command read once is read up to 2,000. One
# quoted path is enough to read the whole command twice, when its last
# component names a command a rule reads, as rm does (WU-IAENG-455).
W440_SEGS=""
for ((w440_i = 1; w440_i < 1000; w440_i++)); do W440_SEGS+="true;"; done
expect_rc "escape-hatch: 1,000 segments read twice are read" 0 "$HOOK" "$(mkbash "${W440_SEGS}true \"a b/rm\"")"
expect_reason "escape-hatch: 1,001 segments read twice are refused at the cap" \
  "$(mkbash "${W440_SEGS}true;true \"a b/rm\"")" "pipeline segments after expansion"
# THE PROCESS BUDGET IS UNCHANGED. Recording stand-ins first on PATH, as in
# the budget of WU-IAENG-431 above: a git named git.exe and a stash read
# beside a show start cat and one jq; a command read twice starts one awk, as
# a command read once does.
W440_BASE="$(mktemp -d)"
W440_SHIMS="$W440_BASE/shims"
W440_LOG="$W440_BASE/shims.log"
W440_ON_PATH="$W440_SHIMS"
command -v cygpath >/dev/null 2>&1 && W440_ON_PATH="$(cygpath -u "$W440_SHIMS")"
mkdir -p "$W440_SHIMS"
for w440_cmd in awk cat cut grep head jq sed sort tr wc; do
  w440_real="$(command -v "$w440_cmd")" || continue
  printf '#!/bin/sh\necho %s >> "%s"\nexec "%s" "$@"\n' "$w440_cmd" "$W440_LOG" "$w440_real" > "$W440_SHIMS/$w440_cmd"
  chmod +x "$W440_SHIMS/$w440_cmd"
done
# w440_budget <label> <command> <awk wanted> <starts wanted>
w440_budget() {
  local label="$1" cmd="$2" want_awk="$3" want_all="$4" rc n_jq n_awk n_all
  TOTAL=$((TOTAL + 1))
  : > "$W440_LOG"
  printf '%s' "$(mkbash "$cmd")" | PATH="$W440_ON_PATH:$PATH" bash "$HOOK" >/dev/null 2>&1
  rc=$?
  n_jq="$(grep -c '^jq$' "$W440_LOG")"
  n_awk="$(grep -c '^awk$' "$W440_LOG")"
  n_all="$(wc -l < "$W440_LOG" | tr -d ' ')"
  if [ "$rc" -eq 0 ] && [ "$n_jq" -eq 1 ] && [ "$n_awk" -eq "$want_awk" ] && [ "$n_all" -eq "$want_all" ]; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "$label"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s: exit %s, jq x%s, awk x%s, %s starts (want exit 0, jq x1, awk x%s, %s starts)\n' \
      "$label" "$rc" "$n_jq" "$n_awk" "$n_all" "$want_awk" "$want_all"
  fi
}
w440_budget "escape-hatch: budget — git.exe starts cat and one jq" 'git.exe push origin main' 0 2
w440_budget "escape-hatch: budget — a stash read beside a show starts cat and one jq" 'git stash list; git stash show' 0 2
w440_budget "escape-hatch: budget — a command read twice starts one awk" "echo \"\`date\`\" \"a b/c\"" 1 3
rm -rf "$W440_BASE"
# A LARGE COMMAND READ TWICE IS JUDGED IN TIME. 5,000 backtick substitutions
# inside one double-quoted region, each beside a quoted path, then a
# force-push: both readings run, and the call is refused for the push within
# 30 s, the budget of the large-input checks above. 55,000 bytes, short of the
# 65,536-byte here-string window, which those checks cover.
W440_DIR="$(mktemp -d)"
{
  printf 'echo "'
  for ((w440_i = 0; w440_i < 5000; w440_i++)); do printf '%s' "\`true\` a/b "; done
  printf '"; git push --force'
} > "$W440_DIR/cmd"
jq -n --rawfile c "$W440_DIR/cmd" '{tool_name:"Bash",tool_input:{command:$c}}' > "$W440_DIR/pay"
w440_t0=$SECONDS
if command -v timeout >/dev/null 2>&1; then
  W440_OUT="$(timeout 30 bash "$HOOK" < "$W440_DIR/pay" 2>&1 >/dev/null)"
  W440_RC=$?
else
  W440_OUT="$(bash "$HOOK" < "$W440_DIR/pay" 2>&1 >/dev/null)"
  W440_RC=$?
fi
W440_S=$((SECONDS - w440_t0))
rm -rf "$W440_DIR"
TOTAL=$((TOTAL + 1))
if [ "$W440_RC" -eq 2 ] && [ "$W440_S" -le 30 ] && grep -qF "force-push or mirror-push" <<< "$W440_OUT"; then
  [ "$VERBOSE" -eq 1 ] && printf '   ok    %s (%s s)\n' "escape-hatch: a large command read twice is judged within 30 s, and refused" "$W440_S"
else
  FAILED=$((FAILED + 1))
  printf '   FAIL  escape-hatch: a large command read twice is judged within 30 s, and refused: exit %s after %s s\n' "$W440_RC" "$W440_S"
fi

# --- Escape-hatch hook: command recognition (WU-IAENG-450) ---------------------
# What the case file cannot hold: the lexer's exact third reading and its KEEPQ
# mark, commands over several lines, the process budget, and the cap and the
# time for a command read three times. The expected outputs are worked by hand
# from the grammar in strip-quotes.awk: the third reading follows the others,
# on a line of its own, when it differs from both; a substitution prints
# nothing in it, so the words on either side join; a quoted or escaped ; & |
# is \005 in it; a dropped quoted region after a git option that takes a
# value, or after `stash`, is \005 in every reading, unless it holds only
# whitespace; in KEEPQ mode a substitution leaves a `$` where it opens. No
# command here starts with a /, which Git Bash would rewrite into a Windows
# path before jq read it.
echo "== escape-hatch: command recognition (WU-IAENG-450)"
# w450_lex <label> <KEEPQ: 0 or 1> <input, given without a line break> <exact output>
w450_lex() {
  local label="$1" kq="$2" in="$3" want="$4" got
  TOTAL=$((TOTAL + 1))
  got="$(printf '%s' "$in" | awk -v KEEPQ="$kq" -f "$HOOKS/strip-quotes.awk"; printf x)"
  got="${got%x}"
  if [ "$got" = "$want" ]; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "$label"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s: got %q, want %q\n' "$label" "$got" "$want"
  fi
}
w450_lex "lexer: a substitution is empty in the third reading, so the flag glued to it is whole" 0 \
  "git push \"--force\$(true)\"" $'git push  true \ngit push --force'
w450_lex "lexer: the words on either side of an unquoted substitution join in the third reading" 0 \
  "git push --fo\`true\`rce" $'git push --fo true rce\ngit push --force'
w450_lex "lexer: a quoted ; is a word byte in the third reading" 0 \
  'git -C "a;b" x' $'git -C a;b x\ngit -C a\005b x'
w450_lex "lexer: an escaped | is a word byte in the third reading" 0 \
  'git -C a\|b x' $'git -C a|b x\ngit -C a\005b x'
w450_lex "lexer: a substitution the text never closes is printed after the text before it" 0 \
  "git push --fo\$(true)rce \$(git stash" $'git push --fo true rce  git stash\ngit push --force  git stash'
w450_lex "lexer: a dropped value after -C, and the word after stash, are \\005 in every reading" 0 \
  'git -C "a b" stash "c d" list' $'git -C \005 stash \005 list'
w450_lex "lexer: a value of whitespace alone leaves nothing" 0 \
  'git -C " " x' 'git -C  x'
w450_lex "lexer: a substitution that is a value, quoted or not, is \\005 in the third reading" 0 \
  "git -C \"\$(pwd)\" x; git -C \$(pwd) y" $'git -C  pwd  x; git -C  pwd  y\ngit -C \005 x; git -C \005 y'
w450_lex "lexer: in KEEPQ mode a substitution leaves a \$ glued to the quoted text before it, in the first reading too, and no third reading is made" 1 \
  "gh pr edit 1 --add-label \"a/\$(echo b)\"" 'gh pr edit 1 --add-label a/$ echo b '
w450_lex "lexer: in KEEPQ mode an escaped ; is a word byte in the first reading" 1 \
  'gh -R o/r\;x pr' $'gh -R o/r\005x pr'
# The second reading of a substitution in double quotes is made in a command
# context and after printf, as in WU-IAENG-440 (QA review of PR #501, LK3 and
# LK4): each is the only reading that prints the region's text before it. The
# third reads the substitution as empty there too, so the region's text is
# printed whole: `bash -c "git push --fo$(true)rce"` reads `git push --force`.
w450_lex "lexer: a substitution in a quoted command string is read a second time" 0 \
  "bash -c \"a \$(b) c\" \"x;y\"" $'bash -c  b   c  x;y\nbash -c  a   b   c  x;y\nbash -c  a  c  x\005y'
w450_lex "lexer: a substitution in printf's quoted argument is read a second time" 0 \
  "printf \"\\x2d\$(true)\\x2d\" \"a;b\"" $'printf  true  -  a;b\nprintf  -  true  -  a;b\nprintf  --  a\005b'
# THE WORD KEPT FOR A QUOTE (last_word in strip-quotes.awk) belongs to the text
# it was found in. A reading starts with none; a substitution the third
# reading mutes starts its own text with none; the close that gives the text
# back gives its word back. The inputs put 20 spaces where a kept word that
# outlived its text would be taken for the last one.
printf -v W450_SP '%20s' ''
w450_lex "lexer: the word before a quote is not kept from one reading to the next" 0 \
  "bash -c \"a b\" \"\$(true)\"; x \"a\"" $'bash -c  a b   true ; x a\nbash -c  a b  ; x a'
w450_lex "lexer: after a muted \$( ), a quote is judged on the word before the substitution" 0 \
  "bash -c${W450_SP}\$(echo abcdefgh \"q\")\"a b\"" "bash -c ${W450_SP}echo abcdefgh q "$'\n'"bash -c ${W450_SP}a b "
w450_lex "lexer: after a muted backtick pair, a quote is judged on the word before it" 0 \
  "bash -c${W450_SP}\`echo abcdefgh \"q\"\`\"a b\"" "bash -c ${W450_SP}echo abcdefgh q "$'\n'"bash -c ${W450_SP}a b "
w450_lex "lexer: a quote in a muted \$( ) in double quotes is not judged on the word before it" 0 \
  "git -C \"\$(${W450_SP}\"a b\"" "git -C  ${W450_SP}"$'\005\n'"git -C  ${W450_SP}"
w450_lex "lexer: a quote in a muted \$( ) is not judged on the word before it" 0 \
  "git -C \$(${W450_SP}\"a b\"" "git -C  ${W450_SP}"$'\005\n'"git -C  ${W450_SP}"
w450_lex "lexer: a quote in a muted backtick pair is not judged on the word before it" 0 \
  "git -C \`${W450_SP}\"a b\"" "git -C  ${W450_SP}"$'\005\n'"git -C  ${W450_SP}"
# Each muted opening saves the word kept for the text it leaves, and the close
# gives that word back, with its contexts (code and QA reviews of PR #501,
# round 3). Two records in one awk, as the hook's cases are not: a save left
# out would give back the word of the other record. A word that goes on after
# the close is read whole: `bash -""$(true)c` is `bash -c`. A line break ends
# a command: the quote on the next line is not a value of --config-env, and
# its path keeps its last component (security review of PR #501).
printf -v W450_A20 '%20s' ''
W450_A20="${W450_A20// /a}"
printf -v W450_A30 '%30s' ''
W450_A30="${W450_A30// /a}"
w450_lex "lexer: a muted substitution in double quotes saves the word kept for its text" 0 \
  "echo $W450_A30; git -C \$(true) status"$'\001'"; echo X\"\$(true)\" \"a b\"" \
  "echo $W450_A30; git -C  true  status; echo X true  "$'\n'"echo $W450_A30; git -C "$'\005'" status; echo X "
w450_lex "lexer: a muted \$( ) saves the word kept for its text" 0 \
  "echo $W450_A20 \"\$(true)\"; echo x"$'\001'"; bash -c \$(true) \"git push --force\"" \
  "echo $W450_A20  true ; echo x; bash -c  true  "$'\n'"echo $W450_A20 ; echo x; bash -c   git push --force "
w450_lex "lexer: a quote in a muted backtick pair keeps the word of the substitution before it" 0 \
  "printf \$(a) \`\"\$(b)\" \"x y\"" $'printf  a    b  \nprintf    '
w450_lex "lexer: a word that goes on after a muted substitution is read whole" 0 \
  "bash -\"\"\$(true)c \"a b\"" $'bash - true c \nbash -c  a b '
w450_lex "lexer: a word that begins after the whitespace before a dropped region is a word of its own" 0 \
  "bash -l \"a b\"c \"x y\"" 'bash -l c '
w450_lex "lexer: a line break ends a command, so the quote after it is no value of the option before it" 0 \
  $'git --config-env\n"/x=y z/git" push' $'git --config-env\n push\ngit --config-env\n/git push'
# Over several lines, which the case file cannot hold.
expect_reason "escape-hatch: a flag glued to a substitution over several lines is read whole" \
  "$(mkbash $'git push "--force$(\ntrue\n)"')" "force-push or mirror-push"
expect_reason "escape-hatch: a label built by a substitution over several lines is refused" \
  "$(mkbash $'gh pr edit 1 --add-label "control-change/$(\necho approved\n)"')" "a label built from a variable or a substitution"
expect_reason "escape-hatch: a ; inside a substitution on another line does not cut the git command around it" \
  "$(mkbash $'git -C "$(true\ntrue)" config core.hooksPath x')" "setting core.hooksPath disables"
expect_reason "escape-hatch: a quoted git path after a --config-env line is read as git" \
  "$(mkbash $'git --config-env\n"/opt/a=b c/git" push --force')" "force-push or mirror-push"
expect_reason "escape-hatch: a quoted rm path after a --config-env line is read as rm" \
  "$(mkbash $'echo --config-env\n"/opt/a=b c/rm" -rf /')" "recursive removal of the repository metadata"
# A line break that a quoted region's text holds ends no command around it:
# each command below passes one argument, or two that eval joins, so the
# region after the line break is judged on the command word before the first
# (review round 4). A line break read outside quotes still ends a command,
# but not the word after it; so does the end of a heredoc's first line; and
# one inside a muted substitution is left out with it.
expect_reason "escape-hatch: a line break in a quoted region does not end eval's argument" \
  "$(mkbash $'eval "\n""git push --force"')" "force-push or mirror-push"
expect_reason "escape-hatch: a line break in a quoted region does not end bash -c's argument" \
  "$(mkbash $'bash -c "\n""git push --force"')" "force-push or mirror-push"
expect_reason "escape-hatch: a line break in a single-quoted region does not end eval's argument" \
  "$(mkbash $'eval \'\n\'"git push --force"')" "force-push or mirror-push"
expect_reason "escape-hatch: a line break in a quoted region does not end eval's argument (commit)" \
  "$(mkbash $'eval "\n""git commit --no-verify -m x"')" "--no-verify disables"
expect_reason "escape-hatch: a line break in a quoted region does not end sh -c's single-quoted argument" \
  "$(mkbash $'sh -c "\n"\'git push --force\'')" "force-push or mirror-push"
expect_reason "escape-hatch: a line break in a quoted region does not end eval's ANSI-C argument" \
  "$(mkbash $'eval "\n"$\'git push --force\'')" "force-push or mirror-push"
expect_reason "escape-hatch: a line break in a quoted region does not end eval's argument (config)" \
  "$(mkbash $'eval "\n"\'git config core.hooksPath /dev/null\'')" "setting core.hooksPath disables"
expect_reason "escape-hatch: a line break among blanks in a quoted region does not end eval's argument" \
  "$(mkbash $'eval " \t\n ""git push --force"')" "force-push or mirror-push"
expect_reason "escape-hatch: eval's second argument after a line break in its first is judged on eval" \
  "$(mkbash $'eval "\n" "git push --force"')" "force-push or mirror-push"
expect_reason "escape-hatch: a line break in a quoted region does not end eval's argument (label)" \
  "$(mkbash $'eval "\n""gh pr edit 1 --add-label \\$L"')" "a label built from a variable or a substitution"
expect_reason "escape-hatch: a line break in a muted substitution is left out with it" \
  "$(mkbash $'eval "\n$(\n)""git push --force"')" "force-push or mirror-push"
expect_reason "escape-hatch: the word after a line break is judged on its own" \
  "$(mkbash $'true\nbash -c "git push --force"')" "force-push or mirror-push"
expect_reason "escape-hatch: a heredoc's first line ends a command" \
  "$(mkbash $'cat <<EOF --config-env\nx\nEOF\n"/opt/a=b c/git" push --force')" "force-push or mirror-push"
# The heredoc's end ends the value context of its body's last word, as a line
# break does: a quoted path to git or rm on the next line is a command (issue
# #524, WU-IAENG-488). Each was allowed before.
expect_reason "escape-hatch: a heredoc's end ends an option in its body (substitution)" \
  "$(mkbash $'cat <<EOF\n$(echo --config-env)\nEOF\n"/opt/a=b c/git" push --force')" "force-push or mirror-push"
expect_reason "escape-hatch: a heredoc's end ends an option in its body (backtick)" \
  "$(mkbash $'cat <<EOF\n`echo --config-env`\nEOF\n"/opt/a=b c/git" commit --no-verify -m x')" "--no-verify disables"
expect_reason "escape-hatch: a heredoc's end ends an option in its body (removal)" \
  "$(mkbash $'cat <<EOF\n$(echo --config-env)\nEOF\n"/opt/a=b c/rm" -rf /')" "recursive removal"
# A line break in a quoted region's text does end the value of an option
# before it: the shell that runs the text ends the command there, so the
# region after it is no value of --config-env, and its command path keeps
# its last component (QA and code reviews of PR #501, final round).
expect_reason "escape-hatch: a value ends at a line break in eval's quoted text (push)" \
  "$(mkbash $'eval "echo --config-env\n""X=1 /usr/bin/git" push --force')" "force-push or mirror-push"
expect_reason "escape-hatch: a value ends at a line break in eval's quoted text (commit)" \
  "$(mkbash $'eval "echo --config-env\n""X=1 /usr/bin/git" commit --no-verify -m x')" "--no-verify disables"
expect_reason "escape-hatch: a value ends at a line break in eval's quoted text (config)" \
  "$(mkbash $'eval "echo --config-env\n""X=1 /usr/bin/git" config core.hooksPath /dev/null')" "setting core.hooksPath disables"
expect_reason "escape-hatch: a value ends at a line break in eval's quoted text (after git status)" \
  "$(mkbash $'eval "git status --config-env\n""GIT_TRACE=1 /mingw64/bin/git" push --force origin main')" "force-push or mirror-push"
expect_reason "escape-hatch: a value ends at a line break in eval's quoted text (+ refspec)" \
  "$(mkbash $'eval "echo --config-env\n""X=1 /usr/bin/git" push origin +main')" "a + prefix on a push refspec"
expect_reason "escape-hatch: a value ends at a line break in eval's quoted text (--config-env=)" \
  "$(mkbash $'eval "echo --config-env=\n""X=1 /usr/bin/git" push --force')" "force-push or mirror-push"
expect_reason "escape-hatch: a value ends at a line break in eval's quoted text (two arguments)" \
  "$(mkbash $'eval "echo --config-env\n" "X=1 /usr/bin/git" push --force')" "force-push or mirror-push"
expect_reason "escape-hatch: a value ends at a line break in eval's quoted text (single quotes after)" \
  "$(mkbash $'eval "echo --config-env\n"\'X=1 /usr/bin/git\' push --force')" "force-push or mirror-push"
expect_reason "escape-hatch: a value ends at a line break in eval's quoted text (rm)" \
  "$(mkbash $'eval "echo --config-env\n""X=1 /bin/rm" -rf /')" "recursive removal of the repository metadata"
expect_reason "escape-hatch: a value ends at a line break in eval's quoted text (dashed git-push)" \
  "$(mkbash $'eval "echo --config-env\n""X=1 /usr/libexec/git-core/git-push" --force')" "force-push or mirror-push"
expect_reason "escape-hatch: a value ends at a line break in eval's quoted text (escaped space, single quotes)" \
  "$(mkbash $'eval "x --config-env\n"\'./a=b\\ c/git\' push --force')" "force-push or mirror-push"
expect_reason "escape-hatch: a value ends at a line break in eval's quoted text (escaped space, double quotes)" \
  "$(mkbash $'eval "x --config-env\n""./a=b\\\\ c/git" push --force')" "force-push or mirror-push"
expect_reason "escape-hatch: a value ends at a line break in eval's quoted text (escaped space, commit)" \
  "$(mkbash $'eval "echo --config-env\n"\'./a=b\\ c/git\' commit --no-verify -m x')" "--no-verify disables"
# THE PROCESS BUDGET. Recording stand-ins first on PATH, as in the budgets
# above: a dashed git and git.cmd start cat and one jq; a command read three
# times starts one awk, as a command read once does; a gh api write in a
# command that names a label starts the KEEPQ awk, and one that names none and
# holds no $ or backtick does not.
W450_BASE="$(mktemp -d)"
W450_SHIMS="$W450_BASE/shims"
W450_LOG="$W450_BASE/shims.log"
W450_ON_PATH="$W450_SHIMS"
command -v cygpath >/dev/null 2>&1 && W450_ON_PATH="$(cygpath -u "$W450_SHIMS")"
mkdir -p "$W450_SHIMS"
for w450_cmd in awk cat cut grep head jq sed sort tr wc; do
  w450_real="$(command -v "$w450_cmd")" || continue
  printf '#!/bin/sh\necho %s >> "%s"\nexec "%s" "$@"\n' "$w450_cmd" "$W450_LOG" "$w450_real" > "$W450_SHIMS/$w450_cmd"
  chmod +x "$W450_SHIMS/$w450_cmd"
done
# w450_budget <label> <command> <awk wanted> <starts wanted>
w450_budget() {
  local label="$1" cmd="$2" want_awk="$3" want_all="$4" rc n_jq n_awk n_all
  TOTAL=$((TOTAL + 1))
  : > "$W450_LOG"
  printf '%s' "$(mkbash "$cmd")" | PATH="$W450_ON_PATH:$PATH" bash "$HOOK" >/dev/null 2>&1
  rc=$?
  n_jq="$(grep -c '^jq$' "$W450_LOG")"
  n_awk="$(grep -c '^awk$' "$W450_LOG")"
  n_all="$(wc -l < "$W450_LOG" | tr -d ' ')"
  if [ "$rc" -eq 0 ] && [ "$n_jq" -eq 1 ] && [ "$n_awk" -eq "$want_awk" ] && [ "$n_all" -eq "$want_all" ]; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "$label"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s: exit %s, jq x%s, awk x%s, %s starts (want exit 0, jq x1, awk x%s, %s starts)\n' \
      "$label" "$rc" "$n_jq" "$n_awk" "$n_all" "$want_awk" "$want_all"
  fi
}
w450_budget "escape-hatch: budget — a dashed git starts cat and one jq" 'x/git-core/git-stash list' 0 2
w450_budget "escape-hatch: budget — git.cmd starts cat and one jq" 'git.cmd log --oneline -3' 0 2
w450_budget "escape-hatch: budget — a command read three times starts one awk" "echo \"a\$(date)b\" \"c d/e\"" 1 3
w450_budget "escape-hatch: budget — a gh api write that names a label starts the KEEPQ awk" 'gh api repos/o/r/issues/1/labels -f labels[]=bug' 1 3
w450_budget "escape-hatch: budget — a gh api write that names no label does not" 'gh api repos/o/r/issues/1/comments -f body=x' 0 2
w450_budget "escape-hatch: budget — a gh label edit that holds a \$ starts the lexer and the KEEPQ awk" "gh label edit bug --description \"\$D\"" 2 4
w450_budget "escape-hatch: budget — a gh label create that holds none starts neither" 'gh label create bug --color ff0000' 0 2
rm -rf "$W450_BASE"
# THE CAP COUNTS THE THIRD READING. A command the lexer reads three times is
# read up to 666 segments (1,998 in all) and refused from 667 (2,001). A
# quoted path whose last component names a command (WU-IAENG-455) and a
# flag glued to a substitution are enough.
W450_SEGS=""
for ((w450_i = 1; w450_i < 666; w450_i++)); do W450_SEGS+="true;"; done
expect_rc "escape-hatch: 666 segments read three times are read" 0 "$HOOK" "$(mkbash "${W450_SEGS}true \"a b/rm\" \"-x\$(true)\"")"
expect_reason "escape-hatch: 667 segments read three times are refused at the cap" \
  "$(mkbash "${W450_SEGS}true;true \"a b/rm\" \"-x\$(true)\"")" "pipeline segments after expansion"
# THE WORD BEFORE A QUOTE (last_word in strip-quotes.awk) is found by reading
# back over the bytes added since the last word was found: the whitespace
# before the quote, then the word, however long. Until review round 3 the walk
# over the word stopped at 256 bytes and a longer word was found by splitting
# the text before it, so these three shapes stay: a quote more than 256 bytes
# into the command, a word before a quote longer than 256 bytes, and more than
# 256 bytes of whitespace between the word and the quote.
printf -v W450_X '%300s' ''
W450_X="${W450_X// /x}"
expect_reason "escape-hatch: a quote more than 256 bytes into a command is judged on the word before it" \
  "$(mkbash "echo $W450_X && bash -c \"git push --force\"")" "force-push or mirror-push"
expect_reason "escape-hatch: a word longer than 256 bytes before a quote is read whole" \
  "$(mkbash "git config alias.$W450_X \"push --force\"")" "writing a git alias"
expect_reason "escape-hatch: more than 256 bytes of whitespace before a quote are passed over" \
  "$(mkbash "bash -c${W450_X//x/ }\"git push --force\"")" "force-push or mirror-push"
# A LARGE COMMAND IS JUDGED IN TIME. w450_large <label> <file of the command>:
# the command must be refused as a force-push within 30 s, the budget of the
# large-input checks above.
w450_large() {
  local label="$1" t0 out rc s
  jq -n --rawfile c "$2" '{tool_name:"Bash",tool_input:{command:$c}}' > "$2.pay"
  t0=$SECONDS
  if command -v timeout >/dev/null 2>&1; then
    out="$(timeout 30 bash "$HOOK" < "$2.pay" 2>&1 >/dev/null)"
    rc=$?
  else
    out="$(bash "$HOOK" < "$2.pay" 2>&1 >/dev/null)"
    rc=$?
  fi
  s=$((SECONDS - t0))
  TOTAL=$((TOTAL + 1))
  if [ "$rc" -eq 2 ] && [ "$s" -le 30 ] && grep -qF "force-push or mirror-push" <<< "$out"; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s (%s s)\n' "$label" "$s"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s: exit %s after %s s\n' "$label" "$rc" "$s"
  fi
}
W450_DIR="$(mktemp -d)"
# 5,000 substitutions, each glued to the word before it and to the one after
# it, then a force-push: every reading runs. 50,000 bytes, short of the
# 65,536-byte here-string window, which those checks cover.
{
  printf 'echo '
  for ((w450_i = 0; w450_i < 5000; w450_i++)); do printf '%s' "a\$(true)b "; done
  printf '; git push --force'
} > "$W450_DIR/cmd"
w450_large "escape-hatch: a large command read three times is judged within 30 s, and refused" "$W450_DIR/cmd"
# One substitution, then 15,000 quoted words, then a force-push: 60,030
# bytes, read twice. Each quote is judged on the word before it; that word was
# found by splitting all the text before the quote, so a reading cost the
# square of the command's length, and the PR head took 56 s of CPU on a third
# of this (code review of PR #501, P1).
{
  printf '%s' "echo \$(true)"
  for ((w450_i = 0; w450_i < 15000; w450_i++)); do printf '%s' ' "a"'; done
  printf '; git push --force'
} > "$W450_DIR/cmd2"
w450_large "escape-hatch: a command of many quoted words after a substitution is judged within 30 s, and refused" "$W450_DIR/cmd2"
# Two shapes in which the text before a quote or a substitution ends in a run
# of whitespace that grows (performance review of PR #501, P5): 32,000
# substitutions apart, 256 KB, where the third reading reads each as empty
# and keeps only the space before it; and one substitution, then 20,000
# quoted regions that hold a space, 120 KB, each dropped. The word before each
# was found by walking back over that run, or by splitting all the text before
# it, every time: on a loaded Windows machine the PR head took 49 s of CPU on
# the first (develop 1.6 s) and its lexer 39 s on the second (develop 18.5 s).
{
  printf 'echo'
  for ((w450_i = 0; w450_i < 32000; w450_i++)); do printf '%s' " \$(true)"; done
  printf '; git push --force'
} > "$W450_DIR/cmd3"
w450_large "escape-hatch: 256 KB of substitutions apart is judged within 30 s, and refused" "$W450_DIR/cmd3"
{
  printf '%s' "echo \$(true)"
  for ((w450_i = 0; w450_i < 20000; w450_i++)); do printf '%s' ' "a b"'; done
  printf '; git push --force'
} > "$W450_DIR/cmd4"
w450_large "escape-hatch: 120 KB of quoted regions that hold a space, after a substitution, is judged within 30 s, and refused" "$W450_DIR/cmd4"
# The same 256 KB shape with backtick pairs, and with substitutions in double
# quotes: each muted opening saves the word kept for the text it leaves, and
# one that did not would make the next word be found again from the start of
# the text, at every substitution (code review of PR #501, round 3).
{
  printf 'echo'
  for ((w450_i = 0; w450_i < 36500; w450_i++)); do printf '%s' " \`true\`"; done
  printf '; git push --force'
} > "$W450_DIR/cmd5"
w450_large "escape-hatch: 256 KB of backtick substitutions apart is judged within 30 s, and refused" "$W450_DIR/cmd5"
{
  printf 'echo'
  for ((w450_i = 0; w450_i < 25600; w450_i++)); do printf '%s' " \"\$(true)\""; done
  printf '; git push --force'
} > "$W450_DIR/cmd6"
w450_large "escape-hatch: 256 KB of substitutions in double quotes apart is judged within 30 s, and refused" "$W450_DIR/cmd6"
# Words longer than 256 bytes, each before a substitution or a quote, after
# 128 KB of short words (performance review of PR #501, P6). The word was found
# by splitting all the text before it, at every one: the round-2 head took 48 s
# of CPU on the first, where develop takes 1.7 s, and 23 s of lexer time on
# half of the second, where develop takes 12 s.
printf -v W450_SHORT '%65536s' ''
W450_SHORT="${W450_SHORT// / a}"
printf -v W450_LONG '%257s' ''
W450_LONG="${W450_LONG// /b}"
{
  printf 'echo%s' "$W450_SHORT"
  for ((w450_i = 0; w450_i < 492; w450_i++)); do printf " %s \$(true)" "$W450_LONG"; done
  printf '; git push --force'
} > "$W450_DIR/cmd7"
w450_large "escape-hatch: 256 KB of long words before substitutions is judged within 30 s, and refused" "$W450_DIR/cmd7"
{
  printf "echo \$(true)%s" "$W450_SHORT"
  for ((w450_i = 0; w450_i < 500; w450_i++)); do printf ' %s "x"' "$W450_LONG"; done
  printf '; git push --force'
} > "$W450_DIR/cmd8"
w450_large "escape-hatch: 256 KB of long words before quotes, after a substitution, is judged within 30 s, and refused" "$W450_DIR/cmd8"
# One word that goes on past 65,536 quotes glued into it, after a
# substitution, 256 KB (#523). The word was judged again whole at each quote:
# develop's call ran past 60 s on a loaded Windows machine, where the word's
# kept summary takes 23 s.
{
  printf '%s' "echo \$(true) "
  for ((w450_i = 0; w450_i < 65536; w450_i++)); do printf '%s' 'a"b"'; done
  printf '; git push --force'
} > "$W450_DIR/cmd9"
w450_large "escape-hatch: one word glued past 256 KB of quotes, after a substitution, is judged within 30 s, and refused" "$W450_DIR/cmd9"
rm -rf "$W450_DIR"

# --- session-start.sh within a budget (WU-IAENG-452) ---------------------------
# Its own file too (tests/session-start-budget.sh), counted here the same way.
SSB_COUNTS="$(mktemp "${TMPDIR:-/tmp}/iaeng-ssb-counts.XXXXXX")"
IAENG_HOOK_TESTS_COUNTS="$SSB_COUNTS" bash "$HERE/session-start-budget.sh" ${DASH_ARGS[@]+"${DASH_ARGS[@]}"}
SSB_RC=$?
if read -r SSB_TOTAL SSB_FAILED < "$SSB_COUNTS" 2>/dev/null \
    && [[ "$SSB_TOTAL" =~ ^[0-9]+$ ]] && [[ "$SSB_FAILED" =~ ^[0-9]+$ ]] && [ "$SSB_TOTAL" -gt 0 ]; then
  TOTAL=$((TOTAL + SSB_TOTAL))
  FAILED=$((FAILED + SSB_FAILED))
  if [ "$SSB_RC" -ne 0 ] && [ "$SSB_FAILED" -eq 0 ]; then
    TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
    echo "   FAIL  tests/session-start-budget.sh exited $SSB_RC with no failed check counted"
  fi
else
  TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
  echo "   FAIL  tests/session-start-budget.sh reported no counts (exit $SSB_RC) — it could not run"
fi
rm -f "$SSB_COUNTS"

# --- Escape-hatch hook: false positives (WU-IAENG-455) -------------------------
# What the case file cannot hold: the read hint, the second line of an rm
# refusal, the lexer's exact output for a quoted path's last component, the
# cap on the reads removed from a segment, the time a segment of many reads
# takes, and, from the review of PR #529, the lexer's nesting mark, a heredoc
# body, and the line that says to run a read on its own. No command here
# starts with a /, which Git Bash would rewrite into a Windows path before jq
# read it.
echo "== escape-hatch: false positives (WU-IAENG-455)"
# A legacy read in a substitution is refused with the --get read to run, which
# passes there (issue #272). A write whose value is a read, or beside a read
# in another substitution, is refused without the hint: a removed read leaves
# a word, the value, not nothing, so the rest is no legacy read.
expect_hint "hooksPath: a legacy read in a substitution is refused with the --get hint" \
  "echo \`git config core.hooksPath\`" 1
expect_hint "hooksPath: a write whose value is a read is refused without the read hint" \
  "git config core.hooksPath \"\$(git config --get core.hooksPath)\"" 0
expect_hint "hooksPath: a read beside a write in another substitution gets no read hint" \
  "echo \$(git config --get core.hooksPath) \$(git config core.hooksPath x)" 0
# hookspath_rest removes at most 16 reads from a segment, from left to right:
# 16 pass, and a 17th is left in the rest, which is refused.
W455_READS=""
for ((w455_i = 0; w455_i < 16; w455_i++)); do W455_READS+=" \$(git config --get core.hooksPath)"; done
expect_rc "escape-hatch: 16 reads of core.hooksPath in one segment are read" 0 "$HOOK" \
  "$(mkbash "echo$W455_READS")"
expect_reason "escape-hatch: a 17th read of core.hooksPath in one segment is refused" \
  "$(mkbash "echo$W455_READS \`git config --get core.hooksPath\`")" "setting core.hooksPath disables"
# An rm of a path under .git with no -r is refused, as before (the Director's
# decision on allowing it is open, issue #235), and no line of its refusal
# calls it recursive; the second names what to do about a stale lock.
w455_rm() {
  local label="$1" cmd="$2" out rc
  TOTAL=$((TOTAL + 1))
  out="$(printf '%s' "$(mkbash "$cmd")" | bash "$HOOK" 2>&1 >/dev/null)"
  rc=$?
  if [ "$rc" -eq 2 ] && ! grep -qi 'recursive' <<< "$out" \
     && grep -qF 'wait until that session has finished, or ask a human to remove the lock by hand' <<< "$out"; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "$label"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s: exit %s, want 2, the remedy and no "recursive"\n' "$label" "$rc"
    printf '%s\n' "$out" | sed 's/^/         | /'
  fi
}
w455_rm "escape-hatch: a stale lock's rm is refused, never as recursive, with the remedy" \
  'rm -f .git/index.lock'
w455_rm "escape-hatch: an rm of one file under .git is refused, never as recursive, with the remedy" \
  'rm .git/info/attributes'
w455_rm "escape-hatch: an rm of a stale lock beside a recursive rm elsewhere is not called recursive" \
  'rm .git/index.lock && rm -rf build'
# After --, a -r is a file name, so the rm is not recursive (review of PR
# #529: QA minor 2, CR note 1).
w455_rm "escape-hatch: a -r after -- is a file name, not a recursive flag" \
  'rm -f .git/index.lock -- -r'
# A SUBSTITUTION INSIDE ANOTHER (review of PR #529, SEC-IAENG-455-01). The
# lexer prints NESTMARK, when it is set, after its output when the third
# reading opened a substitution inside another: a $( in a $(, a backtick pair
# or a substitution in double quotes in a $(, a $( in a backtick pair. One
# substitution after another is not nested, and neither is a subshell's ( in
# one. The hook then removes no read (hookspath_rest).
w455_nest() {
  local label="$1" in="$2" want="$3" got
  TOTAL=$((TOTAL + 1))
  got="$(printf '%s\n' "$in" | awk -v NESTMARK=N -v MARK=. -f "$HOOKS/strip-quotes.awk")"
  case "$got" in *N.) got=1 ;; *.) got=0 ;; *) got=x ;; esac
  if [ "$got" = "$want" ]; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "$label"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s: nesting mark %s, want %s\n' "$label" "$got" "$want"
  fi
}
w455_nest "lexer: a \$( in a \$( is nested" "echo \$(a \$(b))" 1
w455_nest "lexer: a backtick pair in a \$( is nested" "echo \$(a \`b\`)" 1
w455_nest "lexer: a \$( in double quotes in a \$( is nested" "echo \$(a \"\$(b)\")" 1
w455_nest "lexer: a backtick pair in double quotes in a \$( is nested" "echo \$(a \"\`b\`\")" 1
w455_nest "lexer: a \$( in a backtick pair is nested" "echo \`a \$(b)\`" 1
w455_nest "lexer: a \$( in double quotes in a backtick pair is nested" "echo \`a \"\$(b)\"\`" 1
w455_nest "lexer: two substitutions side by side are not nested" "echo \$(a) \`b\` \"\$(c)\"" 0
w455_nest "lexer: a subshell in a substitution is not nested" "echo \$( (a))" 0
# A heredoc body's substitutions are printed as written, a nested one with
# them: a --type value glued to a substitution is not one of git's type names
# (READ_TYPE; READ_VAL before review round 2), so the second is no read
# (SEC-IAENG-455-01; allowed at 46ec516). A read beside another
# substitution in a body passes.
expect_reason "escape-hatch: a heredoc body's write behind a value glued to a substitution is refused" \
  "$(mkbash $'cat <<EOF\n$(echo) $(git config --type=path$(: --get core.hooksPath) core.hooksPath /dev/null)\nEOF')" \
  "setting core.hooksPath disables"
expect_rc "escape-hatch: a heredoc body's read beside another substitution is read" 0 "$HOOK" \
  "$(mkbash $'cat <<EOF\n$(echo) $(git config --get core.hooksPath)\nEOF')"
# A read not removed only because the rest names git or an option follows it
# is refused with the read to run on its own; a real write beside it in the
# command gets no such line, since one message covers the whole command.
w455_arg() {
  local label="$1" cmd="$2" want="$3" out rc has=0
  TOTAL=$((TOTAL + 1))
  out="$(printf '%s' "$(mkbash "$cmd")" | bash "$HOOK" 2>&1 >/dev/null)"
  rc=$?
  grep -qF -- "as a command of its own" <<< "$out" && has=1
  if [ "$rc" -eq 2 ] && [ "$has" -eq "$want" ]; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "$label"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s: exit %s, read line present=%s (want exit 2, line=%s)\n' "$label" "$rc" "$has" "$want"
    printf '%s\n' "$out" | sed 's/^/         | /'
  fi
}
w455_arg "hooksPath: a read in a git command's arguments is refused with the read to run" \
  "git log \"\$(git config --get core.hooksPath)\"" 1
w455_arg "hooksPath: a read followed by an option is refused with the read to run" \
  "echo \$(git config --get core.hooksPath --default=x)" 1
w455_arg "hooksPath: a read in a git command's arguments beside a write gets no read line" \
  "git log \"\$(git config --get core.hooksPath)\"; git config core.hooksPath x" 0
# A dropped region keeps its last path component only where it can be a
# command a rule reads (code review of PR #485, F3): a message's last word is
# dropped with it, so the command is read once; a git path, or a region glued
# to the text after it, keeps it in the second reading; a value's last
# component that names no command leaves \005 in each reading, as in the first.
w440_lex "lexer: the last word of a quoted message is dropped with it" \
  'git commit -m "see docs/x--no-verify"' 'git commit -m '
w440_lex "lexer: a quoted path's last component that names git is kept" \
  '"/c/x y/GIT.CMD" status' $' status\n/GIT.CMD status'
w440_lex "lexer: a quoted path glued to the text after it keeps its last component" \
  '"/c/x y/gi"t push' $'t push\n/git push'
w440_lex "lexer: a value's last component that names no command is not kept" \
  'git -C "/c/x y/repo" status' $'git -C \005 status'
# THE DROP MARK (review of PR #529, round 2, B1). With DROPMARK set, a quoted
# region the readings drop leaves the mark, in every reading; a value
# context's region keeps \005, and a region printed as a word is not marked.
# Unset, the output is as before (the w440_lex checks above).
w455_drop() {
  local label="$1" in="$2" want="$3" got
  TOTAL=$((TOTAL + 1))
  got="$(printf '%s' "$in" | awk -v DROPMARK=D -f "$HOOKS/strip-quotes.awk"; printf x)"
  got="${got%x}"
  if [ "$got" = "$want" ]; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "$label"
  else
    FAILED=$((FAILED + 1))
    printf '   FAIL  %s: got %q, want %q\n' "$label" "$got" "$want"
  fi
}
w455_drop "lexer: a dropped region before get leaves the drop mark" \
  "git config \"core.hooksPath\${E:+ }\" get core.hooksPath" 'git config D get core.hooksPath'
w455_drop "lexer: a dropped single-quoted and an emptied region each leave the drop mark" \
  "x 'a b' \"\$(c)\" y" $'x D  c D y\nx D D y'
w455_drop "lexer: a value context's region keeps \\005, and a quoted word is printed" \
  'git -C "/c/x y/repo" "status"' $'git -C \005 status'
# The marked view refuses a read whose words hold a dropped region; a read
# with none, in the same shape, still passes (exit 0).
expect_reason "escape-hatch: a dropped region among a read's words is judged in the marked view" \
  "$(mkbash "echo \"\$(git config \"core.hooksPath\${E:+ }\" get core.hooksPath)\"")" \
  "setting core.hooksPath disables"
expect_rc "escape-hatch: a read with a dropped region outside its words passes the marked view" 0 "$HOOK" \
  "$(mkbash "echo \"\$(git config get core.hooksPath)\" \"a b\"")"
# A segment of many reads is judged in time: 6,000 substitutions of a read
# after an echo, 210 KB in one segment. The removal stops at 16, so the rest
# is refused, and its cost stays linear in the segment's length.
W455_DIR="$(mktemp -d)"
{
  printf 'echo'
  for ((w455_i = 0; w455_i < 6000; w455_i++)); do printf '%s' " \$(git config --get core.hooksPath)"; done
} > "$W455_DIR/cmd"
jq -n --rawfile c "$W455_DIR/cmd" '{tool_name:"Bash",tool_input:{command:$c}}' > "$W455_DIR/pay"
W455_T0=$SECONDS
if command -v timeout >/dev/null 2>&1; then
  W455_OUT="$(timeout 30 bash "$HOOK" < "$W455_DIR/pay" 2>&1 >/dev/null)"
  W455_RC=$?
else
  W455_OUT="$(bash "$HOOK" < "$W455_DIR/pay" 2>&1 >/dev/null)"
  W455_RC=$?
fi
W455_S=$((SECONDS - W455_T0))
TOTAL=$((TOTAL + 1))
if [ "$W455_RC" -eq 2 ] && [ "$W455_S" -le 30 ] && grep -qF "setting core.hooksPath disables" <<< "$W455_OUT"; then
  [ "$VERBOSE" -eq 1 ] && printf '   ok    escape-hatch: 210 KB of reads in one segment is judged within 30 s, and refused (%s s)\n' "$W455_S"
else
  FAILED=$((FAILED + 1))
  printf '   FAIL  escape-hatch: 210 KB of reads in one segment: exit %s after %s s\n' "$W455_RC" "$W455_S"
fi
rm -rf "$W455_DIR"

# --- The template denies the PowerShell tool, installed in place (WU-IAENG-458)
# Its own file too (tests/powershell-deny.sh), counted here the same way.
PSD_COUNTS="$(mktemp "${TMPDIR:-/tmp}/iaeng-psd-counts.XXXXXX")"
IAENG_HOOK_TESTS_COUNTS="$PSD_COUNTS" bash "$HERE/powershell-deny.sh" ${DASH_ARGS[@]+"${DASH_ARGS[@]}"}
PSD_RC=$?
if read -r PSD_TOTAL PSD_FAILED < "$PSD_COUNTS" 2>/dev/null \
    && [[ "$PSD_TOTAL" =~ ^[0-9]+$ ]] && [[ "$PSD_FAILED" =~ ^[0-9]+$ ]] && [ "$PSD_TOTAL" -gt 0 ]; then
  TOTAL=$((TOTAL + PSD_TOTAL))
  FAILED=$((FAILED + PSD_FAILED))
  if [ "$PSD_RC" -ne 0 ] && [ "$PSD_FAILED" -eq 0 ]; then
    TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
    echo "   FAIL  tests/powershell-deny.sh exited $PSD_RC with no failed check counted"
  fi
else
  TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1))
  echo "   FAIL  tests/powershell-deny.sh reported no counts (exit $PSD_RC) — it could not run"
fi
rm -f "$PSD_COUNTS"

# --- ... and those counts reach the verdict (WU-IAENG-458, PR #537 review) ----
# The block above is the only path by which a failing powershell-deny.sh
# makes this run fail: with its FAILED addition deleted, a stub reporting
# "21 2" left the totals at "21 0" and the run green. It is checked as the
# settings-shapes.sh block is, by the same six cases (agg_cases, above).
echo "== the powershell-deny.sh counts reach the total"
AGG_DIR="$(mktemp -d "${TMPDIR:-/tmp}/iaeng-psd-agg.XXXXXX")"
agg_cases powershell-deny.sh "$(agg_block '# --- The template denies the PowerShell tool, installed in place (WU-IAENG-458)' PSD_COUNTS)" 21
rm -rf "$AGG_DIR"

# --- The generic dispatch guard (WU-IAENG-475) ------------------------------
# A subagent dispatch with an empty type (Claude Code then runs
# general-purpose), general-purpose, claude or fork carries no Employee and none of
# the context caps generate-agents.sh writes: refused, with the one line that
# names Dispatch Discipline. Every other type passes; another tool is not
# judged; an unreadable payload fails closed, with jq and without.
echo "== block-generic-dispatch.sh"
GD_HOOK="$HOOKS/block-generic-dispatch.sh"
gd_pay() { jq -cn --arg t "$1" '{tool_name:"Agent",tool_input:{subagent_type:$t,prompt:"x",description:"y"}}'; }
GD_WHY="carries no Employee and no context cap"
is_reason "dispatch: general-purpose is refused" "$GD_HOOK" "$(gd_pay general-purpose)" "subagent_type general-purpose $GD_WHY"
is_reason "dispatch: fork is refused" "$GD_HOOK" "$(gd_pay fork)" "subagent_type fork"
is_reason "dispatch: claude, the built-in catch-all, is refused" "$GD_HOOK" "$(gd_pay claude)" "subagent_type claude (the built-in catch-all) $GD_WHY"
is_reason "dispatch: claude is trimmed and case-folded ( Claude )" "$GD_HOOK" "$(gd_pay $' Claude\n')" "subagent_type claude"
is_reason "dispatch: an empty type is refused" "$GD_HOOK" "$(gd_pay '')" "no subagent_type"
is_reason "dispatch: no type at all is refused" "$GD_HOOK" '{"tool_name":"Agent","tool_input":{"prompt":"x"}}' "no subagent_type"
is_reason "dispatch: a blank type is refused" "$GD_HOOK" "$(gd_pay $' \t')" "no subagent_type"
is_reason "dispatch: the case is folded (General-Purpose)" "$GD_HOOK" "$(gd_pay General-Purpose)" "subagent_type general-purpose"
is_reason "dispatch: blanks around the type are removed ( FORK )" "$GD_HOOK" "$(gd_pay $' FORK\n')" "subagent_type fork"
is_reason "dispatch: Task, the tool's earlier name, is judged" "$GD_HOOK" '{"tool_name":"Task","tool_input":{"subagent_type":"general-purpose"}}' "subagent_type general-purpose"
is_reason "dispatch: a payload with no tool_name is judged" "$GD_HOOK" '{"tool_input":{"subagent_type":"fork"}}' "subagent_type fork"
is_reason "dispatch: the reason names Dispatch Discipline" "$GD_HOOK" "$(gd_pay general-purpose)" "(Core/MAIN_AGENT_CONDUCT.md, Dispatch Discipline)"
TOTAL=$((TOTAL + 1))
GD_ERR="$(gd_pay fork | bash "$GD_HOOK" 2>&1 >/dev/null)"
if [ "$(printf '%s\n' "$GD_ERR" | wc -l)" -eq 1 ]; then
  [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "dispatch: a refusal is one stderr line"
else
  FAILED=$((FAILED + 1))
  printf '   FAIL  %s\n' "dispatch: a refusal is one stderr line"
  printf '%s\n' "$GD_ERR" | sed 's/^/         | /'
fi
expect_rc "dispatch: a named Employee passes" 0 "$GD_HOOK" "$(gd_pay platform-engineer)"
expect_rc "dispatch: a runtime agent passes (Explore)" 0 "$GD_HOOK" "$(gd_pay Explore)"
expect_rc "dispatch: a type that only contains general-purpose passes" 0 "$GD_HOOK" "$(gd_pay my-general-purpose-reviewer)"
expect_rc "dispatch: a type that only begins with claude passes (claude-code-guide)" 0 "$GD_HOOK" "$(gd_pay claude-code-guide)"
expect_rc "dispatch: another tool is not judged" 0 "$GD_HOOK" '{"tool_name":"Bash","tool_input":{"command":"ls"}}'
expect_rc "dispatch: an unparseable payload fails closed" 2 "$GD_HOOK" 'not json at all'
expect_rc "dispatch: empty stdin fails closed" 2 "$GD_HOOK" ''
expect_rc "dispatch: valid JSON that is not an object fails closed" 2 "$GD_HOOK" '[1,2]'
expect_rc "dispatch: two concatenated JSON objects fail closed" 2 "$GD_HOOK" '{"tool_name":"Bash"} {"tool_name":"Agent","tool_input":{"subagent_type":"fork"}}'
expect_rc "dispatch: a type that is not a string fails closed" 2 "$GD_HOOK" '{"tool_name":"Agent","tool_input":{"subagent_type":["platform-engineer"]}}'
# Without jq: lib.sh's object check and its sed fallback read the same two
# fields. jq is kept off PATH by stand-ins for the two tools the hook runs.
GD_NOJQ="$(mktemp -d "${TMPDIR:-/tmp}/iaeng-gd-nojq.XXXXXX")"
for tool in cat sed; do
  p="$(command -v "$tool" 2>/dev/null)" || continue
  printf '#!%s\nexec "%s" "$@"\n' "$(command -v bash)" "$p" > "$GD_NOJQ/$tool"
  chmod +x "$GD_NOJQ/$tool"
done
GD_NOJQ_PATH="$GD_NOJQ"
command -v cygpath >/dev/null 2>&1 && GD_NOJQ_PATH="$(cygpath -u "$GD_NOJQ")"
GD_BASH="$(command -v bash)"
gd_nojq() {
  local label="$1" want="$2" payload="$3" reason="${4:-}" rc err
  TOTAL=$((TOTAL + 1))
  if env -i PATH="$GD_NOJQ_PATH" "$GD_BASH" -c 'command -v jq' >/dev/null 2>&1; then
    FAILED=$((FAILED + 1)); printf '   FAIL  %s: the test PATH still finds jq\n' "$label"; return
  fi
  err="$(printf '%s' "$payload" | env -i PATH="$GD_NOJQ_PATH" "$GD_BASH" "$GD_HOOK" 2>&1 >/dev/null)"
  rc=$?
  if [ "$rc" -eq "$want" ] && { [ -z "$reason" ] || grep -qF -- "$reason" <<< "$err"; }; then
    [ "$VERBOSE" -eq 1 ] && printf '   ok    %s (exit %s)\n' "$label" "$rc"
  else
    FAILED=$((FAILED + 1)); printf '   FAIL  %s: want exit %s%s, got %s\n' "$label" "$want" "${reason:+ and \"$reason\" on stderr}" "$rc"
  fi
}
gd_nojq "dispatch, no jq: general-purpose is refused, by its reason" 2 "$(gd_pay general-purpose)" "subagent_type general-purpose"
gd_nojq "dispatch, no jq: claude is refused, by its reason" 2 "$(gd_pay claude)" "subagent_type claude"
gd_nojq "dispatch, no jq: no type is refused" 2 '{"tool_name":"Agent","tool_input":{"prompt":"x"}}'
gd_nojq "dispatch, no jq: a named Employee passes" 0 "$(gd_pay platform-engineer)"
gd_nojq "dispatch, no jq: another tool is not judged" 0 '{"tool_name":"Bash","tool_input":{"command":"ls"}}'
gd_nojq "dispatch, no jq: empty stdin fails closed, as unreadable" 2 "" "cannot read the hook payload as a JSON object"
rm -rf "$GD_NOJQ"
# The template registers it as a guard: on Agent|Task, with the guards'
# timeout and onFailure, so a hook that cannot run blocks the dispatch.
TOTAL=$((TOTAL + 1))
if jq -e '[.hooks.PreToolUse[] | select(.matcher == "Agent|Task") | .hooks[]
           | select(.command == "bash \"$CLAUDE_PROJECT_DIR/__IAENG_ROOT__/Adapters/ai-runtimes/claude-code/hooks/block-generic-dispatch.sh\""
                    and .timeout == 120 and .onFailure == "block")] | length == 1' \
     "$HOOKS/../settings.example.json" >/dev/null 2>&1; then
  [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "dispatch: settings.example.json registers the guard on Agent|Task"
else
  FAILED=$((FAILED + 1))
  printf '   FAIL  %s\n' "dispatch: settings.example.json registers the guard on Agent|Task, timeout 120, onFailure block"
fi

# --- Verdict ----------------------------------------------------------------

echo
if [ "$FAILED" -eq 0 ]; then
  printf 'Result: %s checks passed.\n' "$TOTAL"
  exit 0
fi
printf 'Result: %s of %s checks failed.\n' "$FAILED" "$TOTAL"
echo "  A hook that stopped refusing what Standards/GIT_STANDARD.md forbids, or"
echo "  started refusing something legitimate, is a regression either way."
exit 1

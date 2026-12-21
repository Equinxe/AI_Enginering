#!/usr/bin/env bash
# IA Engineering — hook tests: the usage dashboard's Stop hook, its settings
# entry, the two installers, and the /dashboard command (WU-IAENG-342)
#
# Run by tests/run.sh, whose result counts these checks, and on its own:
#
#   ./Adapters/ai-runtimes/claude-code/hooks/tests/dashboard.sh [--verbose]
#
# What is proved, and how:
#
#   - dashboard-refresh.sh never fails, never prints and never holds the
#     runtime's pipes. Every call runs under a command substitution that
#     receives BOTH stdout and stderr, so the substitution ends only when
#     every holder of either pipe has closed it: an exit status other than 0,
#     a byte of output, or a child that kept a pipe open would each show.
#     The fake dashboard script used here prints on both streams, leaves a
#     child running for seconds and exits 3 — everything the hook must absorb.
#   - The same with the REAL usage-dashboard.sh, for a project that does not
#     exist, is not a git work tree, or has a cache git does not ignore (that
#     last one waits for the refresh it started to refuse, and checks it wrote
#     nothing in the work tree).
#   - The settings entry: run as Claude Code runs it (bash -c), with the hook
#     present and with the hook missing (a framework pinned before it).
#   - install-hooks.sh adds the entry once, keeps a project's own entries,
#     counts an entry present only when the same event and matcher hold it
#     equal in every field (a decoy, a neutered copy, another matcher, or the
#     exact command with another timeout or an extra field gets the real
#     entry added beside it and is reported; key order and the spelling of
#     the project directory do not count), warns on stderr and in its report
#     when "disableAllHooks": true is set in settings.json or
#     settings.local.json without changing it (issue #241), and refuses a
#     symbolic link.
#   - install-skills.sh installs /dashboard, quietly on a re-run, and in the
#     framework checkout installs it alone; SKILL.md is well formed and
#     names the command its allowed-tools permits; the launcher prints one
#     line and calls --open --no-wait for the project it is installed in.
#   - Both installers add their LF rule to the project's .gitattributes once
#     (a CRLF .gitattributes, or one without a final newline, included), and
#     a clone made with core.autocrlf=true checks the installed files out LF
#     while a file no rule covers comes out CRLF (issue #242).
#   - The reads the checks compare drop only the carriage return that ends a
#     line (strip_eol_cr, issue #327), so a check can see one that a script
#     under test leaves inside a value.
#
# Nothing is skipped. Exit 0 when every check passes, 1 when any fails, 2 when
# the environment is unusable. With IAENG_HOOK_TESTS_COUNTS set to a file,
# "<total> <failed>" is written there for run.sh.

set -uo pipefail
export LC_ALL=C

VERBOSE=0
for arg in "$@"; do
  case "$arg" in
    --verbose|-v) VERBOSE=1 ;;
    --help|-h) sed -n '2,$p' "$0" | awk '/^#/{print; next} /^$/{print; next} {exit}' | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "dashboard.sh: unknown argument '$arg' (try --help)" >&2; exit 2 ;;
  esac
done

HERE="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
HOOKS="$(cd "$HERE/.." && pwd)"
CC="$(cd "$HOOKS/.." && pwd)"
FRAMEWORK="$(cd "$CC/../../.." && pwd)"

for dep in jq git; do
  command -v "$dep" >/dev/null 2>&1 || {
    echo "dashboard.sh: $dep is required and is not installed. Reported rather than skipped." >&2
    exit 2
  }
done

FAILED=0
TOTAL=0
ok() { TOTAL=$((TOTAL + 1)); [ "$VERBOSE" -eq 1 ] && printf '   ok    %s\n' "$1"; return 0; }
bad() { TOTAL=$((TOTAL + 1)); FAILED=$((FAILED + 1)); printf '   FAIL  %s\n' "$1"; [ -z "${2:-}" ] || printf '         %s\n' "$2"; return 0; }
check() { local label="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$label"; else bad "$label"; fi; }

# strip_eol_cr — stdin to stdout, with the carriage return that ends a line
# removed and every other one kept (Standards/CODE_QUALITY_STANDARD.md, The
# Check Convention, Shell Scripts rule 3). Every jq, git or file read below
# that a check compares goes through it: jq for Windows ends each line in CRLF.
# Until issue #327 these reads ran `tr -d '\r'`, which deleted a carriage
# return inside a value too, so a check could not see one that a script under
# test left there. Its own checks are the first section.
# Git for Windows' sed drops a CRLF's CR on input, so there a CR just before it goes too: a\r\r\n gives a\n.
strip_eol_cr() { sed $'s/\r$//'; }

T="$(mktemp -d "${TMPDIR:-/tmp}/iaeng-dash342.XXXXXX")" || { echo "dashboard.sh: mktemp failed" >&2; exit 2; }
T="$(cd "$T" && pwd)"
trap 'cd / && rm -rf "$T"' EXIT

# Milliseconds, from bash's own clock where it has one (no process started).
now_ms() {
  if [ -n "${EPOCHREALTIME:-}" ]; then
    local us="${EPOCHREALTIME/./}"
    printf '%s' "$((10#$us / 1000))"
  else
    printf '%s000' "$(date +%s)"
  fi
}

# A hook is "fast" well under the 10 s timeout its settings entry carries,
# on a loaded CI runner.
FAST_MS=5000
PAYLOAD='{"hook_event_name":"Stop","stop_hook_active":false}'

# run_cmd <cmd...> — runs it with the payload on stdin, stdout and stderr
# both into one command substitution; sets RUN_RC, RUN_OUT, RUN_MS.
run_cmd() {
  local s e
  s="$(now_ms)"
  RUN_OUT="$(printf '%s' "$PAYLOAD" | "$@" 2>&1)"
  RUN_RC=$?
  e="$(now_ms)"
  RUN_MS=$((e - s))
}

# quiet_fast <label> — the last run_cmd exited 0, printed nothing on either
# stream, and released both pipes within FAST_MS.
quiet_fast() {
  if [ "$RUN_RC" -eq 0 ] && [ -z "$RUN_OUT" ] && [ "$RUN_MS" -lt "$FAST_MS" ]; then
    ok "$1 (${RUN_MS} ms)"
  else
    bad "$1" "exit=$RUN_RC ms=$RUN_MS output=[$(printf '%s' "$RUN_OUT" | head -c 300)]"
  fi
}

# wait_lines <file> <n> [seconds] — until the file has at least n lines.
wait_lines() {
  local f="$1" n="$2" max="${3:-30}" i=0
  while [ "$i" -lt "$max" ]; do
    [ -f "$f" ] && [ "$(wc -l < "$f" | tr -d ' ')" -ge "$n" ] && return 0
    sleep 1; i=$((i + 1))
  done
  return 1
}

new_repo() {
  mkdir -p "$1" && git -C "$1" init -q \
    && git -C "$1" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
}

# =============================================================================
echo "== strip_eol_cr — only the carriage return that ends a line is removed (issue #327)"

# The expected bytes are rule 3's, written by hand, never the helper's own
# output. The value is read through jq, as every value below is, and compared
# byte for byte: the trailing "." keeps the final newline that a command
# substitution would drop.
EOL_MID="$(jq -r '.command' <<< '{"command":"bash stop-gate\r.sh"}' | strip_eol_cr; printf .)"
if [ "$EOL_MID" = $'bash stop-gate\r.sh\n.' ]; then ok "strip_eol_cr: a carriage return inside a value is kept (jq -r of \"bash stop-gate\\r.sh\")"; else bad "strip_eol_cr: a carriage return inside a value is kept (jq -r of \"bash stop-gate\\r.sh\")" "got:$(printf '%s' "$EOL_MID" | od -An -c)"; fi
EOL_END="$(printf 'Stop\r\nPreToolUse\r\n' | strip_eol_cr; printf .)"
if [ "$EOL_END" = $'Stop\nPreToolUse\n.' ]; then ok "strip_eol_cr: the carriage return that ends each line is removed"; else bad "strip_eol_cr: the carriage return that ends each line is removed" "got:$(printf '%s' "$EOL_END" | od -An -c)"; fi

# =============================================================================
echo "== dashboard-refresh.sh (Stop hook), with a misbehaving fake dashboard script"

FW="$T/fw"
mkdir -p "$FW/Adapters/ai-runtimes/claude-code/hooks" "$FW/Adapters/scripts"
cp "$HOOKS/dashboard-refresh.sh" "$FW/Adapters/ai-runtimes/claude-code/hooks/"
FHOOK="$FW/Adapters/ai-runtimes/claude-code/hooks/dashboard-refresh.sh"
CALLS="$T/calls"
# Prints on both streams, leaves a child running with its streams, exits 3:
# everything the hook must absorb. The child leaves the fixture directory so
# that it never keeps it from being removed.
cat > "$FW/Adapters/scripts/usage-dashboard.sh" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_CALLS"
echo "fake usage-dashboard: a line on stdout"
echo "fake usage-dashboard: a line on stderr" >&2
( cd / && exec sleep 8 ) &
exit 3
FAKE
export FAKE_CALLS="$CALLS"

P="$T/proj"
new_repo "$P" || { echo "dashboard.sh: git init failed" >&2; exit 2; }

rm -f "$CALLS"
CLAUDE_PROJECT_DIR="$P" run_cmd bash "$FHOOK"
quiet_fast "hook: exits 0, prints nothing, releases its pipes although the script prints, lingers and exits 3"
if wait_lines "$CALLS" 1; then
  check "hook: calls the script with --refresh-in-background --project-dir \$CLAUDE_PROJECT_DIR" \
    [ "$(tail -n 1 "$CALLS")" = "--refresh-in-background --project-dir $P" ]
else
  bad "hook: calls the script" "no call recorded in 30 s"
fi

rm -f "$CALLS"
CLAUDE_PROJECT_DIR="$P" run_cmd bash "$FHOOK" --bogus 'x y' -- ';exit 9' '--project-dir' "$T"
quiet_fast "hook: arguments given to it are ignored — still exit 0 and silent"
PAYLOAD_SAVED="$PAYLOAD"
PAYLOAD=""
CLAUDE_PROJECT_DIR="$P" run_cmd bash "$FHOOK"
PAYLOAD="$PAYLOAD_SAVED"
quiet_fast "hook: no payload on stdin (closed) — exit 0 and silent"
if wait_lines "$CALLS" 2; then
  check "hook: no argument of its own reaches the script" \
    [ "$(sort -u "$CALLS")" = "--refresh-in-background --project-dir $P" ]
else
  bad "hook: calls the script with junk arguments or no stdin" "fewer than 2 calls recorded in 30 s"
fi

# Opt-out: none of these may start the script. A normal call afterwards is
# the sentinel: once it is recorded, the file holds exactly what was started.
rm -f "$CALLS"
for v in 0 off OFF false False no NO; do
  IAENG_USAGE_AUTO_REFRESH="$v" CLAUDE_PROJECT_DIR="$P" run_cmd bash "$FHOOK"
  quiet_fast "hook: IAENG_USAGE_AUTO_REFRESH=$v — exit 0 and silent"
done
mkdir -p "$P/.ia-engineering"
: > "$P/.ia-engineering/usage-auto-refresh.off"
CLAUDE_PROJECT_DIR="$P" run_cmd bash "$FHOOK"
quiet_fast "hook: .ia-engineering/usage-auto-refresh.off present — exit 0 and silent"
rm -f "$P/.ia-engineering/usage-auto-refresh.off"
IAENG_USAGE_AUTO_REFRESH=on CLAUDE_PROJECT_DIR="$P" run_cmd bash "$FHOOK"
quiet_fast "hook: IAENG_USAGE_AUTO_REFRESH=on — exit 0 and silent"
if wait_lines "$CALLS" 1; then
  sleep 1
  check "hook: opted out (env 0/off/false/no in any case, or the marker file) — the script is never started; 'on' starts it" \
    [ "$(wc -l < "$CALLS" | tr -d ' ')" -eq 1 ]
else
  bad "hook: IAENG_USAGE_AUTO_REFRESH=on starts the script" "no call recorded in 30 s"
fi

# Without CLAUDE_PROJECT_DIR (run by hand): the current directory.
rm -f "$CALLS"
if ( cd "$P" && unset CLAUDE_PROJECT_DIR && run_cmd bash "$FHOOK" && [ "$RUN_RC" -eq 0 ] && [ -z "$RUN_OUT" ] ); then ok "hook: without CLAUDE_PROJECT_DIR — exit 0 and silent"; else bad "hook: without CLAUDE_PROJECT_DIR — exit 0 and silent"; fi
if wait_lines "$CALLS" 1; then
  check "hook: without CLAUDE_PROJECT_DIR the project is the current directory" \
    [ "$(tail -n 1 "$CALLS")" = "--refresh-in-background --project-dir $P" ]
else
  bad "hook: without CLAUDE_PROJECT_DIR the script is called" "no call recorded in 30 s"
fi

# The dashboard script absent beside the hook: a framework pinned before it.
FW2="$T/fw-old"
mkdir -p "$FW2/Adapters/ai-runtimes/claude-code/hooks"
cp "$HOOKS/dashboard-refresh.sh" "$FW2/Adapters/ai-runtimes/claude-code/hooks/"
CLAUDE_PROJECT_DIR="$P" run_cmd bash "$FW2/Adapters/ai-runtimes/claude-code/hooks/dashboard-refresh.sh"
quiet_fast "hook: dashboard script missing — skipped silently, exit 0"

# =============================================================================
echo "== dashboard-refresh.sh with the real usage-dashboard.sh"

[ -f "$FRAMEWORK/Adapters/scripts/usage-dashboard.sh" ] \
  || { echo "dashboard.sh: $FRAMEWORK/Adapters/scripts/usage-dashboard.sh is missing" >&2; exit 2; }

CLAUDE_PROJECT_DIR="$T/does-not-exist" run_cmd bash "$HOOKS/dashboard-refresh.sh"
quiet_fast "real script: a project directory that does not exist — exit 0 and silent"
mkdir -p "$T/plain"
CLAUDE_PROJECT_DIR="$T/plain" run_cmd bash "$HOOKS/dashboard-refresh.sh"
quiet_fast "real script: a directory that is not a git work tree — exit 0 and silent"

# A cache git does not ignore: the refresh the hook starts must refuse it,
# record why in the git directory, and write nothing in the work tree.
NI="$T/not-ignored"
new_repo "$NI" || { echo "dashboard.sh: git init failed" >&2; exit 2; }
CLAUDE_PROJECT_DIR="$NI" run_cmd bash "$HOOKS/dashboard-refresh.sh"
quiet_fast "real script: a project whose .ia-engineering/usage/ git does not ignore — exit 0 and silent"
i=0
while [ "$i" -lt 180 ] && [ ! -f "$NI/.git/ia-engineering-usage.refused" ]; do sleep 1; i=$((i + 1)); done
if [ -f "$NI/.git/ia-engineering-usage.refused" ]; then
  sleep 1
  ok "real script: the refresh the hook started refused the cache and recorded why in .git (${i} s)"
  check "real script: nothing was written in that project's work tree" \
    [ -z "$(git -C "$NI" status --porcelain --untracked-files=all 2>/dev/null)" ]
  CLAUDE_PROJECT_DIR="$NI" run_cmd bash "$HOOKS/dashboard-refresh.sh"
  quiet_fast "real script: called again within the interval after a refusal — exit 0 and silent"
else
  bad "real script: the refresh the hook started refused the cache and recorded why in .git" "no record after 180 s"
fi

# =============================================================================
echo "== settings.example.json — the Stop entry"

TPL="$CC/settings.example.json"
check "template: is valid JSON" jq -e 'type == "object"' "$TPL"
STOP_SCRIPTS="$(jq -r '[.hooks.Stop[] | [.hooks[].command | capture("hooks/(?<n>[A-Za-z0-9._-]+[.]sh)").n] | join(",")] | join(" ")' "$TPL" | strip_eol_cr)"
check "template: Stop runs stop-gate.sh, then dashboard-refresh.sh, each in its own group" \
  [ "$STOP_SCRIPTS" = "stop-gate.sh dashboard-refresh.sh" ]
DCMD="$(jq -r '.hooks.Stop[].hooks[] | select(.command | test("dashboard-refresh[.]sh")) | .command' "$TPL" | strip_eol_cr)"
DTIMEOUT="$(jq -r '.hooks.Stop[].hooks[] | select(.command | test("dashboard-refresh[.]sh")) | .timeout' "$TPL" | strip_eol_cr)"
case "$DCMD" in
  *'dashboard-refresh.sh" >/dev/null 2>&1 || true') ok "template: the refresh command discards both streams and cannot fail, even with the hook file missing" ;;
  *) bad "template: the refresh command discards both streams and cannot fail" "command: $DCMD" ;;
esac
if [[ "$DTIMEOUT" =~ ^[0-9]+$ ]] && [ "$DTIMEOUT" -ge 1 ] && [ "$DTIMEOUT" -le 10 ]; then ok "template: the refresh entry carries a timeout of at most 10 s"; else bad "template: the refresh entry carries a timeout of at most 10 s"; fi
check "template: dashboard-refresh.sh is registered under Stop only (not SubagentStop, see hooks/README.md)" \
  [ "$(jq -r '[.hooks | to_entries[] | select([.value[].hooks[].command] | any(test("dashboard-refresh"))) | .key] | join(",")' "$TPL" | strip_eol_cr)" = "Stop" ]

# The command as Claude Code runs it: bash -c, CLAUDE_PROJECT_DIR set.
SP3="$T/settings-project"
mkdir -p "$SP3"
cp -R "$FW" "$SP3/ia-engineering"
RCMD="${DCMD//__IAENG_ROOT__/ia-engineering}"
rm -f "$CALLS"
CLAUDE_PROJECT_DIR="$SP3" run_cmd bash -c "$RCMD"
quiet_fast "settings command: run as Claude Code runs it — exit 0 and silent"
if wait_lines "$CALLS" 1; then
  check "settings command: reaches the hook, which calls the script for \$CLAUDE_PROJECT_DIR" \
    [ "$(tail -n 1 "$CALLS")" = "--refresh-in-background --project-dir $SP3" ]
else
  bad "settings command: reaches the hook" "no call recorded in 30 s"
fi
mkdir -p "$T/no-framework"
CLAUDE_PROJECT_DIR="$T/no-framework" run_cmd bash -c "$RCMD"
quiet_fast "settings command: the hook file itself missing (older framework pin) — exit 0 and silent"

if [ -f "$FRAMEWORK/.claude/settings.json" ] && [ -f "$FRAMEWORK/Core/AI_MANIFEST.md" ]; then
  check "this repository's .claude/settings.json is the template rendered for '.' (install-hooks.sh output)" \
    [ "$(cat "$FRAMEWORK/.claude/settings.json")" = "$(sed 's#__IAENG_ROOT__#.#g' "$TPL")" ]
else
  bad "this repository's .claude/settings.json exists" "$FRAMEWORK/.claude/settings.json not found"
fi

# =============================================================================
echo "== install-hooks.sh — merge into an existing settings.json"

IP="$T/hooks-project"
IFW="$IP/ia-engineering/Adapters/ai-runtimes/claude-code"
mkdir -p "$IFW/hooks"
cp -p "$CC/install-hooks.sh" "$CC/settings.example.json" "$IFW/"
cp -p "$HOOKS"/*.sh "$IFW/hooks/"
chmod +x "$IFW"/hooks/*.sh "$IFW/install-hooks.sh"
SET="$IP/.claude/settings.json"
inst() { ( cd "$IP" && bash "$IFW/install-hooks.sh" "$@" ) > "$T/inst.out" 2> "$T/inst.err"; INST_RC=$?; }
count_cmd() { jq -r --arg ev "$1" --arg n "$2" '[.hooks[$ev][]?.hooks[]?.command | select(contains($n))] | length' "$SET" | strip_eol_cr; }

SET_RULE='/.claude/settings.json text eol=lf'
GA="$IP/.gitattributes"
# rule_count <file> <rule> — lines equal to the rule, a CR at the end ignored.
rule_count() { strip_eol_cr 2>/dev/null < "$1" | grep -cxF -- "$2"; }

inst --print
if [ "$INST_RC" -eq 0 ] && [ ! -e "$SET" ] && [ ! -e "$GA" ]; then ok "--print: exit 0 and writes nothing (no settings.json, no .gitattributes)"; else bad "--print: exit 0 and writes nothing (no settings.json, no .gitattributes)"; fi
cp "$T/inst.out" "$T/rendered.json"

inst
if [ "$INST_RC" -eq 0 ] && cmp -s "$SET" "$T/rendered.json"; then ok "fresh project: settings.json written, equal to --print"; else bad "fresh project: settings.json written, equal to --print"; fi
if [ "$(rule_count "$GA" "$SET_RULE")" = 1 ] && grep -qF -- "+ .gitattributes: $SET_RULE" "$T/inst.out"; then ok "#242: fresh project — .gitattributes gets the settings.json LF rule, reported"; else bad "#242: fresh project — .gitattributes gets the settings.json LF rule, reported" "$(cat "$GA" 2>/dev/null)"; fi
cp "$SET" "$T/before.json"
cp "$GA" "$T/ga.before"
inst
if [ "$INST_RC" -eq 0 ] && grep -q "already current" "$T/inst.out" && cmp -s "$SET" "$T/before.json"; then ok "re-run on a current file: exit 0, 'already current', byte-identical"; else bad "re-run on a current file: exit 0, 'already current', byte-identical"; fi
if cmp -s "$GA" "$T/ga.before" && ! grep -q "gitattributes" "$T/inst.out"; then ok "#242: re-run — .gitattributes byte-identical, nothing said about it"; else bad "#242: re-run — .gitattributes byte-identical, nothing said about it"; fi

# The rule already there in a CRLF .gitattributes: found, not appended again.
printf '*.png binary\r\n/.claude/settings.json text eol=lf\r\n' > "$GA"
cp "$GA" "$T/ga.before"
inst
if [ "$INST_RC" -eq 0 ] && cmp -s "$GA" "$T/ga.before"; then ok "#242: the rule in a CRLF .gitattributes is found — the file is left byte-identical"; else bad "#242: the rule in a CRLF .gitattributes is found — the file is left byte-identical" "$(od -c "$GA" | head -5)"; fi
# A .gitattributes without a final newline: the rule goes on a line of its own.
printf '*.png binary' > "$GA"
inst
if [ "$INST_RC" -eq 0 ] && [ "$(head -n 1 "$GA")" = '*.png binary' ] && [ "$(rule_count "$GA" "$SET_RULE")" = 1 ]; then ok "#242: no final newline — the project's last line kept intact, the rule on its own line"; else bad "#242: no final newline — the project's last line kept intact, the rule on its own line" "$(cat "$GA")"; fi
inst
check "#242: and a re-run still holds it exactly once" [ "$(rule_count "$GA" "$SET_RULE")" = 1 ]

# A file from the previous template, plus the project's own entries.
jq '.hooks.Stop |= map(select([.hooks[].command] | any(test("dashboard-refresh")) | not))
    | .hooks.Stop += [{"hooks":[{"type":"command","command":"bash ./tools/my-stop.sh"}]}]
    | .hooks.PreToolUse += [{"matcher":"Read","hooks":[{"type":"command","command":"bash ./tools/my-own-hook.sh"}]}]
    | .env = {"FOO":"1"}
    | .permissions = {"allow":["Bash(ls)"]}' "$T/rendered.json" | strip_eol_cr > "$SET"
inst
if [ "$INST_RC" -eq 0 ] && grep -q "Stop: dashboard-refresh.sh" "$T/inst.out"; then ok "older file: exit 0, reports the entry it added"; else bad "older file: exit 0, reports the entry it added"; fi
check "older file: dashboard-refresh.sh added exactly once" [ "$(count_cmd Stop dashboard-refresh.sh)" = 1 ]
FIRST_STOP="$(jq -r '.hooks.Stop[0].hooks[0].command | contains("stop-gate.sh")' "$SET" | strip_eol_cr)"
if [ "$(count_cmd Stop stop-gate.sh)" = 1 ] && [ "$FIRST_STOP" = true ]; then ok "older file: stop-gate.sh still exactly once, and still first under Stop"; else bad "older file: stop-gate.sh still exactly once, and still first under Stop"; fi
if [ "$(count_cmd Stop my-stop.sh)" = 1 ] && [ "$(count_cmd PreToolUse my-own-hook.sh)" = 1 ]; then ok "older file: the project's own Stop and PreToolUse hooks are kept"; else bad "older file: the project's own Stop and PreToolUse hooks are kept"; fi
check "older file: the project's env and permissions are kept, the template's deny rule added (WU-IAENG-458)" \
  [ "$(jq -c '[.env, .permissions]' "$SET" | strip_eol_cr)" = '[{"FOO":"1"},{"allow":["Bash(ls)"],"deny":["PowerShell"]}]' ]
check "older file: every other framework hook still exactly once" \
  [ "$(count_cmd SessionStart session-start.sh)$(count_cmd PreToolUse block-escape-hatches.sh)$(count_cmd PreToolUse block-inline-suppression.sh)$(count_cmd PostToolUse post-edit-lint.sh)" = 1111 ]
if grep -q "^  Hooks: " "$T/inst.out"; then bad "older file: the report lists only what was added or found, not a fixed list"; else ok "older file: the report lists only what was added or found, not a fixed list"; fi
cp "$SET" "$T/merged.json"
inst
if [ "$INST_RC" -eq 0 ] && grep -q "every IA Engineering hook entry is present exactly" "$T/inst.out" && cmp -s "$SET" "$T/merged.json"; then ok "re-run after a merge: exit 0, nothing added, byte-identical"; else bad "re-run after a merge: exit 0, nothing added, byte-identical"; fi
if [ ! -s "$T/inst.err" ]; then ok "re-run after a merge: no near-miss warning"; else bad "re-run after a merge: no near-miss warning" "$(head -c 300 "$T/inst.err")"; fi

# SESSIONSTART FIRES ON /clear TOO (WU-IAENG-373). Claude Code starts a new
# session on /clear with source "clear", which the SessionStart matcher must
# name or the session starts without the read-first context. An adopter whose
# file holds the framework's earlier entry, exactly, gets its matcher updated
# in place: appending the current entry beside it would leave two groups
# running session-start.sh on startup, resume and compact (the hooks
# reference says a handler defined in several settings FILES runs once; it
# says nothing of two groups in one file). Anything other than that exact
# earlier entry is the project's, and is left as it is.
SS_OLD='startup|resume|compact'
SS_NEW='startup|resume|clear|compact'
TPL_SS_M="$(jq -r '.hooks.SessionStart[0].matcher' "$TPL" | strip_eol_cr)"
if [ "$TPL_SS_M" = "$SS_NEW" ]; then ok "#373: the template's SessionStart matcher is $SS_NEW (clear included)"; else bad "#373: the template's SessionStart matcher is $SS_NEW (clear included)" "got: $TPL_SS_M"; fi
# ss_groups — the SessionStart groups of $SET, as "matcher|count-of-entries" lines.
ss_groups() { jq -r '.hooks.SessionStart[] | "\(.matcher // "")#\(.hooks | length)"' "$SET" | strip_eol_cr; }
# The earlier file: the template of WU-IAENG-372 and before, the project's own entries kept.
jq --arg m "$SS_OLD" '.hooks.SessionStart[0].matcher = $m
    | .hooks.PreToolUse += [{"matcher":"Read","hooks":[{"type":"command","command":"bash ./tools/my-own-hook.sh"}]}]
    | .env = {"FOO":"1"}' "$T/rendered.json" | strip_eol_cr > "$SET"
cp "$SET" "$T/ss-old.json"
inst --check
if [ "$INST_RC" -eq 3 ] && grep -qF -- "hook	absent	.claude/settings.json	SessionStart [$SS_NEW]: session-start.sh" "$T/inst.out" \
    && grep -qF -- "a run updates the framework's earlier entry under [$SS_OLD] in place" "$T/inst.out"; then
  ok "#373: --check on the earlier entry — drift (exit 3), the entry absent, the in-place update named"
else
  bad "#373: --check on the earlier entry — drift (exit 3), the entry absent, the in-place update named" "rc=$INST_RC $(cat "$T/inst.out")"
fi
if grep -q "near-miss" "$T/inst.out"; then bad "#373: --check — the framework's own earlier entry is not reported as a near miss" "$(grep near-miss "$T/inst.out")"; else ok "#373: --check — the framework's own earlier entry is not reported as a near miss"; fi
inst
if [ "$INST_RC" -eq 0 ] && [ "$(ss_groups)" = "$SS_NEW#1" ]; then ok "#373: the earlier entry — upgraded in place: one SessionStart group, matcher $SS_NEW"; else bad "#373: the earlier entry — upgraded in place: one SessionStart group, matcher $SS_NEW" "rc=$INST_RC groups: $(ss_groups | tr '\n' ' ')"; fi
if grep -qF -- "updated: SessionStart [$SS_NEW]: session-start.sh" "$T/inst.out" && ! grep -q -- "^ *added: " "$T/inst.out"; then ok "#373: ... reported as updated, nothing reported as added"; else bad "#373: ... reported as updated, nothing reported as added" "$(cat "$T/inst.out")"; fi
if [ ! -s "$T/inst.err" ]; then ok "#373: ... and no near-miss warning"; else bad "#373: ... and no near-miss warning" "$(head -c 300 "$T/inst.err")"; fi
if [ "$(jq -S --arg m "$SS_NEW" '.hooks.SessionStart[0].matcher = $m' "$T/ss-old.json" | strip_eol_cr)" = "$(jq -S . "$SET" | strip_eol_cr)" ]; then ok "#373: ... the matcher is the only change (the project's own entries, env, every other hook kept)"; else bad "#373: ... the matcher is the only change (the project's own entries, env, every other hook kept)"; fi
cp "$SET" "$T/ss-upgraded.json"
inst
if [ "$INST_RC" -eq 0 ] && grep -q "present exactly" "$T/inst.out" && cmp -s "$SET" "$T/ss-upgraded.json"; then ok "#373: re-run after the upgrade — present exactly, byte-identical"; else bad "#373: re-run after the upgrade — present exactly, byte-identical" "$(cat "$T/inst.out")"; fi
inst --check
if [ "$INST_RC" -eq 0 ]; then ok "#373: --check after the upgrade — nothing to act on (exit 0)"; else bad "#373: --check after the upgrade — nothing to act on (exit 0)" "rc=$INST_RC $(cat "$T/inst.out")"; fi

# Not the framework's exact earlier entry: never rewritten. The current entry
# is added beside it and the other one is reported, as for any near miss.
# (a) the earlier matcher with another timeout;
jq --arg m "$SS_OLD" '.hooks.SessionStart[0].matcher = $m | .hooks.SessionStart[0].hooks[0].timeout = 1' \
  "$T/rendered.json" | strip_eol_cr > "$SET"
inst
if [ "$INST_RC" -eq 0 ] && [ "$(ss_groups | tr '\n' ' ')" = "$SS_OLD#1 $SS_NEW#1 " ] && [ "$(jq -r '.hooks.SessionStart[0].hooks[0].timeout' "$SET" | strip_eol_cr)" = 1 ] \
    && grep -qF -- "SessionStart [$SS_OLD]: " "$T/inst.err"; then
  ok "#373: the earlier matcher with another timeout — kept as it is, the current entry added beside it, near miss reported"
else
  bad "#373: the earlier matcher with another timeout — kept as it is, the current entry added beside it, near miss reported" "groups: $(ss_groups | tr '\n' ' ') err: $(head -c 300 "$T/inst.err")"
fi
# (b) the earlier matcher, the group also holding the project's own hook;
jq --arg m "$SS_OLD" '.hooks.SessionStart[0].matcher = $m | .hooks.SessionStart[0].hooks += [{"type":"command","command":"bash ./tools/my-start.sh"}]' \
  "$T/rendered.json" | strip_eol_cr > "$SET"
inst
if [ "$INST_RC" -eq 0 ] && [ "$(ss_groups | tr '\n' ' ')" = "$SS_OLD#2 $SS_NEW#1 " ] && grep -qF -- "SessionStart [$SS_OLD]: " "$T/inst.err"; then ok "#373: the earlier matcher, with the project's own hook in the group — the group kept as it is, the current entry added, near miss reported"; else bad "#373: the earlier matcher, with the project's own hook in the group — the group kept as it is, the current entry added, near miss reported" "groups: $(ss_groups | tr '\n' ' ') err: $(head -c 300 "$T/inst.err")"; fi
# (c) the earlier entry AND the current one: nothing duplicated, nothing removed.
jq --arg m "$SS_OLD" '.hooks.SessionStart = [(.hooks.SessionStart[0] | .matcher = $m)] + .hooks.SessionStart' \
  "$T/rendered.json" | strip_eol_cr > "$SET"
cp "$SET" "$T/ss-both.json"
inst
if [ "$INST_RC" -eq 0 ] && cmp -s "$SET" "$T/ss-both.json" && [ "$(ss_groups | tr '\n' ' ')" = "$SS_OLD#1 $SS_NEW#1 " ] && grep -qF -- "SessionStart [$SS_OLD]: " "$T/inst.err"; then ok "#373: the earlier entry beside the current one — the file left byte-identical (no second current group), near miss reported"; else bad "#373: the earlier entry beside the current one — the file left byte-identical (no second current group), near miss reported" "groups: $(ss_groups | tr '\n' ' ') out: $(cat "$T/inst.out") err: $(head -c 300 "$T/inst.err")"; fi
# (e) the earlier group, exactly the template's entries, plus one key of its own.
jq --arg m "$SS_OLD" '.hooks.SessionStart[0].matcher = $m | .hooks.SessionStart[0]["$comment"] = "the project'"'"'s note"' \
  "$T/rendered.json" | strip_eol_cr > "$SET"
inst
if [ "$INST_RC" -eq 0 ] && [ "$(ss_groups | tr '\n' ' ')" = "$SS_OLD#1 $SS_NEW#1 " ] && [ "$(jq -r '.hooks.SessionStart[0]["$comment"]' "$SET" | strip_eol_cr)" = "the project's note" ] \
    && grep -qF -- "SessionStart [$SS_OLD]: " "$T/inst.err"; then
  ok "#373: the earlier group with a key of its own (\$comment) — kept as it is, the current entry added beside it, near miss reported"
else
  bad "#373: the earlier group with a key of its own (\$comment) — kept as it is, the current entry added beside it, near miss reported" "groups: $(ss_groups | tr '\n' ' ') err: $(head -c 300 "$T/inst.err")"
fi
# (d) another matcher altogether (the project's choice): kept, current added.
jq '.hooks.SessionStart[0].matcher = "startup"' "$T/rendered.json" | strip_eol_cr > "$SET"
inst
if [ "$INST_RC" -eq 0 ] && [ "$(ss_groups | tr '\n' ' ')" = "startup#1 $SS_NEW#1 " ] && ! grep -q "updated: " "$T/inst.out"; then ok "#373: a matcher that was never the framework's (startup) — not rewritten, the current entry added"; else bad "#373: a matcher that was never the framework's (startup) — not rewritten, the current entry added" "groups: $(ss_groups | tr '\n' ' ')"; fi

# THE GUARDS' NEW FIELDS ARE ADDED IN PLACE, NOT DOUBLED (WU-IAENG-410).
# The template gives both PreToolUse guards a timeout and "onFailure":
# "block", so a guard that times out, cannot start or exits other than 0 or
# 2 blocks the call instead of letting it through. An adopter whose file
# holds the framework's earlier guard entry, exactly (the template's without
# those two fields), gets them in place: appending the current entry beside
# it would run each guard twice per call, doubling the processes that are
# the guards' latency (Governance/BLOCKING_HOOK_LATENCY_MEASUREMENT.md).
# Anything else under the guards' matchers is the project's, left as it is.
G_BASH='Bash'
G_EDIT='Edit|Write|MultiEdit'
TPL_GUARDS="$(jq -r '[.hooks.PreToolUse[] | select(.matcher == "Bash" or .matcher == "Edit|Write|MultiEdit") | .hooks[0]
                      | select((.timeout | type) == "number" and .timeout >= 1 and .timeout < 600 and .onFailure == "block")] | length' "$TPL" | strip_eol_cr)"
check "#410: template — both guards carry \"onFailure\": \"block\" and a timeout under the 600 s default" [ "$TPL_GUARDS" = 2 ]
check "#410: template — no Stop entry carries onFailure (it has no effect on Stop)" \
  [ "$(jq -r '[.hooks.Stop[].hooks[] | select(has("onFailure"))] | length' "$TPL" | strip_eol_cr)" = 0 ]
# guard_groups — the PreToolUse groups of $SET, as "matcher#entries#timeout#onFailure" lines.
guard_groups() { jq -r '.hooks.PreToolUse[] | "\(.matcher // "")#\(.hooks | length)#\(.hooks[0].timeout // "-")#\(.hooks[0].onFailure // "-")"' "$SET" | strip_eol_cr; }
G_TO="$(jq -r '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[0].timeout' "$TPL" | strip_eol_cr)"
G_DISPATCH='Agent|Task'
G_CUR="$G_BASH#1#$G_TO#block $G_EDIT#1#$G_TO#block $G_DISPATCH#1#$G_TO#block"
# The earlier file: the guards without the two fields, the project's own entries kept.
jq '.hooks.PreToolUse |= map(if .matcher == "Bash" or .matcher == "Edit|Write|MultiEdit" then .hooks[0] |= del(.timeout, .onFailure) else . end)
    | .hooks.PreToolUse += [{"matcher":"Read","hooks":[{"type":"command","command":"bash ./tools/my-own-hook.sh"}]}]
    | .env = {"FOO":"1"}' "$T/rendered.json" | strip_eol_cr > "$SET"
inst --check
if [ "$INST_RC" -eq 3 ] \
    && grep -qF -- "hook	absent	.claude/settings.json	PreToolUse [$G_BASH]: block-escape-hatches.sh  (a run updates the framework's earlier entry without timeout, onFailure in place)" "$T/inst.out" \
    && grep -qF -- "hook	absent	.claude/settings.json	PreToolUse [$G_EDIT]: block-inline-suppression.sh  (a run updates the framework's earlier entry without timeout, onFailure in place)" "$T/inst.out" \
    && ! grep -q "near-miss" "$T/inst.out"; then
  ok "#410: --check on the earlier guards — drift (exit 3), both named for an in-place update, no near miss"
else
  bad "#410: --check on the earlier guards — drift (exit 3), both named for an in-place update, no near miss" "rc=$INST_RC $(cat "$T/inst.out")"
fi
inst
if [ "$INST_RC" -eq 0 ] && [ "$(guard_groups | tr '\n' ' ')" = "$G_CUR Read#1#-#- " ]; then ok "#410: the earlier guards — upgraded in place: one group each, with the timeout and onFailure, the project's own kept"; else bad "#410: the earlier guards — upgraded in place: one group each, with the timeout and onFailure, the project's own kept" "rc=$INST_RC groups: $(guard_groups | tr '\n' ' ')"; fi
if grep -qF -- "updated: PreToolUse [$G_BASH]: block-escape-hatches.sh  (added: timeout, onFailure)" "$T/inst.out" \
    && grep -qF -- "updated: PreToolUse [$G_EDIT]: block-inline-suppression.sh  (added: timeout, onFailure)" "$T/inst.out" \
    && ! grep -q "^ *added: " "$T/inst.out" && [ ! -s "$T/inst.err" ]; then
  ok "#410: ... reported as updated, nothing added, no near-miss warning"
else
  bad "#410: ... reported as updated, nothing added, no near-miss warning" "$(cat "$T/inst.out" "$T/inst.err")"
fi
if [ "$(jq -S '.hooks.PreToolUse += [{"matcher":"Read","hooks":[{"type":"command","command":"bash ./tools/my-own-hook.sh"}]}] | .env = {"FOO":"1"}' "$T/rendered.json" | strip_eol_cr)" = "$(jq -S . "$SET" | strip_eol_cr)" ]; then ok "#410: ... the two fields are the only change"; else bad "#410: ... the two fields are the only change"; fi
cp "$SET" "$T/g-upgraded.json"
inst
if [ "$INST_RC" -eq 0 ] && grep -q "present exactly" "$T/inst.out" && cmp -s "$SET" "$T/g-upgraded.json"; then ok "#410: re-run after the upgrade — present exactly, byte-identical"; else bad "#410: re-run after the upgrade — present exactly, byte-identical" "$(cat "$T/inst.out")"; fi
# The project directory spelled ${CLAUDE_PROJECT_DIR}: still the earlier entry, its spelling kept.
jq '.hooks.PreToolUse |= map(if .matcher == "Bash" then .hooks[0] |= (del(.timeout, .onFailure) | .command |= gsub("[$]CLAUDE_PROJECT_DIR"; "${CLAUDE_PROJECT_DIR}")) else . end)' \
  "$T/rendered.json" | strip_eol_cr > "$SET"
inst
if [ "$INST_RC" -eq 0 ] && [ "$(guard_groups | tr '\n' ' ')" = "$G_CUR " ] \
    && jq -e '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[0].command | contains("${CLAUDE_PROJECT_DIR}")' "$SET" >/dev/null; then
  ok "#410: the earlier guard with \${CLAUDE_PROJECT_DIR} — upgraded in place, its spelling kept"
else
  bad "#410: the earlier guard with \${CLAUDE_PROJECT_DIR} — upgraded in place, its spelling kept" "groups: $(guard_groups | tr '\n' ' ')"
fi
# Not the framework's exact earlier entry: never rewritten. The current entry
# is added beside it and the other one is reported, as for any near miss.
# (a) a timeout of its own; (b) "onFailure": "continue", the failure let through.
for g_case in '.timeout = 1' '.onFailure = "continue"'; do
  jq --arg m "$G_BASH" '.hooks.PreToolUse |= map(if .matcher == $m then .hooks[0] |= del(.timeout, .onFailure) else . end)' "$T/rendered.json" \
    | jq ".hooks.PreToolUse |= map(if .matcher == \"Bash\" then .hooks[0] |= ($g_case) else . end)" | strip_eol_cr > "$SET"
  inst
  if [ "$INST_RC" -eq 0 ] && [ "$(guard_groups | grep -c -- "^$G_BASH#")" = 2 ] && [ "$(guard_groups | grep -c -- "^$G_BASH#1#$G_TO#block$")" = 1 ] \
      && grep -qF -- "PreToolUse [$G_BASH]: " "$T/inst.err" && ! grep -q -- "updated: " "$T/inst.out"; then
    ok "#410: the earlier guard with $g_case — kept as it is, the current entry added beside it, near miss reported"
  else
    bad "#410: the earlier guard with $g_case — kept as it is, the current entry added beside it, near miss reported" "groups: $(guard_groups | tr '\n' ' ') err: $(head -c 300 "$T/inst.err")"
  fi
done
# (c) the earlier guard group also holding the project's own hook.
jq '.hooks.PreToolUse |= map(if .matcher == "Bash" then (.hooks[0] |= del(.timeout, .onFailure)) | .hooks += [{"type":"command","command":"bash ./tools/my-bash-hook.sh"}] else . end)' \
  "$T/rendered.json" | strip_eol_cr > "$SET"
inst
if [ "$INST_RC" -eq 0 ] && [ "$(guard_groups | grep -c -- "^$G_BASH#2#-#-$")" = 1 ] && [ "$(guard_groups | grep -c -- "^$G_BASH#1#$G_TO#block$")" = 1 ] && grep -qF -- "PreToolUse [$G_BASH]: " "$T/inst.err"; then ok "#410: the earlier guard with the project's own hook in its group — the group kept as it is, the current entry added, near miss reported"; else bad "#410: the earlier guard with the project's own hook in its group — the group kept as it is, the current entry added, near miss reported" "groups: $(guard_groups | tr '\n' ' ')"; fi
# (d) the earlier guard AND the current one: nothing duplicated, nothing removed.
jq '.hooks.PreToolUse = [(.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[0] |= del(.timeout, .onFailure))] + .hooks.PreToolUse' \
  "$T/rendered.json" | strip_eol_cr > "$SET"
cp "$SET" "$T/g-both.json"
inst
if [ "$INST_RC" -eq 0 ] && cmp -s "$SET" "$T/g-both.json" && grep -qF -- "PreToolUse [$G_BASH]: " "$T/inst.err"; then ok "#410: the earlier guard beside the current one — the file left byte-identical (no second current group), near miss reported"; else bad "#410: the earlier guard beside the current one — the file left byte-identical (no second current group), near miss reported" "groups: $(guard_groups | tr '\n' ' ') out: $(cat "$T/inst.out")"; fi

# PRESENCE IS EXACT (PR #239 security review, F1). The template commands:
TPL_ESC="$(jq -r '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[0].command' "$T/rendered.json" | strip_eol_cr)"
TPL_SUP="$(jq -r '.hooks.PreToolUse[] | select(.matcher == "Edit|Write|MultiEdit") | .hooks[0].command' "$T/rendered.json" | strip_eol_cr)"
TPL_GATE="$(jq -r '.hooks.Stop[0].hooks[0].command' "$T/rendered.json" | strip_eol_cr)"
TPL_DASH="$(jq -r '.hooks.Stop[1].hooks[0].command' "$T/rendered.json" | strip_eol_cr)"
# exact_count <event> <matcher, empty for none> <command> — groups running it exactly.
exact_count() {
  jq -r --arg ev "$1" --arg m "$2" --arg c "$3" \
    '[.hooks[$ev][]? | select((.matcher // "") == $m) | .hooks[]? | select(.command == $c)] | length' "$SET" | strip_eol_cr
}

# Row 1: the escape-hatch guard under a matcher that never fires.
jq --arg c "$TPL_ESC" '.hooks.PreToolUse |= map(select(.matcher != "Bash"))
    | .hooks.PreToolUse += [{"matcher":"NoSuchTool","hooks":[{"type":"command","command":$c}]}]' \
  "$T/rendered.json" | strip_eol_cr > "$SET"
inst
if [ "$INST_RC" -eq 0 ] && [ "$(exact_count PreToolUse Bash "$TPL_ESC")" = 1 ] && grep -q 'added: *PreToolUse \[Bash\]: block-escape-hatches.sh' "$T/inst.out"; then ok "F1: a guard under a matcher that never fires — the real Bash entry is added and reported"; else bad "F1: a guard under a matcher that never fires — the real Bash entry is added and reported" "rc=$INST_RC $(cat "$T/inst.out")"; fi
if grep -q 'PreToolUse \[NoSuchTool\]: .*block-escape-hatches.sh' "$T/inst.err"; then ok "F1: ... and the NoSuchTool entry is reported as a near miss"; else bad "F1: ... and the NoSuchTool entry is reported as a near miss"; fi

# Row 2: the guard neutered with "|| true" (its exit 2 can block nothing).
jq --arg c "$TPL_ESC" '.hooks.PreToolUse |= map(if .matcher == "Bash" then .hooks[0].command = ($c + " || true") else . end)' \
  "$T/rendered.json" | strip_eol_cr > "$SET"
inst
if [ "$INST_RC" -eq 0 ] && [ "$(exact_count PreToolUse Bash "$TPL_ESC")" = 1 ] && [ "$(exact_count PreToolUse Bash "$TPL_ESC || true")" = 1 ]; then ok "F1: a guard neutered with || true — the real entry is added beside it, the project's kept"; else bad "F1: a guard neutered with || true — the real entry is added beside it, the project's kept"; fi
if grep -q 'block-escape-hatches.sh" || true' "$T/inst.err"; then ok "F1: ... and the neutered command is reported as a near miss"; else bad "F1: ... and the neutered command is reported as a near miss"; fi

# Row 3: decoys that only name the scripts.
jq '.hooks.PreToolUse = [{"matcher":"Bash","hooks":[{"type":"command","command":"echo hooks/block-escape-hatches.sh hooks/block-inline-suppression.sh"}]}]
    | .hooks.Stop = [{"hooks":[{"type":"command","command":"true # hooks/stop-gate.sh hooks/dashboard-refresh.sh"}]}]' \
  "$T/rendered.json" | strip_eol_cr > "$SET"
inst
if [ "$INST_RC" -eq 0 ] && [ "$(exact_count PreToolUse Bash "$TPL_ESC")" = 1 ] && [ "$(exact_count PreToolUse 'Edit|Write|MultiEdit' "$TPL_SUP")" = 1 ] \
    && [ "$(exact_count Stop '' "$TPL_GATE")" = 1 ] && [ "$(exact_count Stop '' "$TPL_DASH")" = 1 ]; then
  ok "F1: echo / true # decoys naming the scripts — all four real entries are added"
else
  bad "F1: echo / true # decoys naming the scripts — all four real entries are added" "$(cat "$T/inst.out")"
fi
if [ "$(grep -c '^ *added: ' "$T/inst.out")" -eq 5 ] && grep -q 'echo hooks/block-escape-hatches.sh' "$T/inst.err" && grep -q 'true # hooks/stop-gate.sh' "$T/inst.err"; then ok "F1: ... reported as five additions (the dispatch guard too), the decoys as near misses"; else bad "F1: ... reported as five additions (the dispatch guard too), the decoys as near misses"; fi

# Row 4 (PR #239 code review): the project's own script of the same name
# under another hooks/ folder is not the framework's stop gate.
jq '.hooks.Stop = [{"hooks":[{"type":"command","command":"bash ./scripts/hooks/stop-gate.sh"}]}]' \
  "$T/rendered.json" | strip_eol_cr > "$SET"
inst
if [ "$INST_RC" -eq 0 ] && [ "$(exact_count Stop '' "$TPL_GATE")" = 1 ] && [ "$(exact_count Stop '' "bash ./scripts/hooks/stop-gate.sh")" = 1 ]; then ok "a project's own scripts/hooks/stop-gate.sh: the framework stop gate is still added, the project's kept"; else bad "a project's own scripts/hooks/stop-gate.sh: the framework stop gate is still added, the project's kept" "$(cat "$T/inst.out")"; fi
if grep -q 'scripts/hooks/stop-gate.sh' "$T/inst.err"; then ok "a project's own scripts/hooks/stop-gate.sh: reported as a near miss"; else bad "a project's own scripts/hooks/stop-gate.sh: reported as a near miss"; fi

# The project directory's spelling alone does not make a different entry.
jq '.hooks.Stop |= map(.hooks |= map(.command |= gsub("[$]CLAUDE_PROJECT_DIR"; "${CLAUDE_PROJECT_DIR}")))' \
  "$T/rendered.json" | strip_eol_cr > "$SET"
inst
if [ "$INST_RC" -eq 0 ] && grep -q "present exactly" "$T/inst.out" && [ ! -s "$T/inst.err" ] && [ "$(count_cmd Stop stop-gate.sh)" = 1 ]; then ok "\${CLAUDE_PROJECT_DIR} for \$CLAUDE_PROJECT_DIR: still the same entry, nothing added, no warning"; else bad "\${CLAUDE_PROJECT_DIR} for \$CLAUDE_PROJECT_DIR: still the same entry, nothing added, no warning"; fi

# EVERY FIELD OF THE ENTRY, NOT ITS COMMAND ALONE (issue #241, L1).
# entry_count <event> <matcher, empty for none> <entry as JSON> — entries equal to it.
entry_count() {
  jq -r --arg ev "$1" --arg m "$2" --argjson e "$3" \
    '[.hooks[$ev][]? | select((.matcher // "") == $m) | .hooks[]? | select(. == $e)] | length' "$SET" | strip_eol_cr
}
E_ESC="$(jq -c '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[0]' "$T/rendered.json" | strip_eol_cr)"
E_GATE="$(jq -c '.hooks.Stop[0].hooks[0]' "$T/rendered.json" | strip_eol_cr)"
E_DASH="$(jq -c '.hooks.Stop[1].hooks[0]' "$T/rendered.json" | strip_eol_cr)"

# Row 5: the escape-hatch guard, its exact command, a one-second timeout.
jq '.hooks.PreToolUse |= map(if .matcher == "Bash" then .hooks[0].timeout = 1 else . end)' \
  "$T/rendered.json" | strip_eol_cr > "$SET"
inst
if [ "$INST_RC" -eq 0 ] && [ "$(entry_count PreToolUse Bash "$E_ESC")" = 1 ] \
    && [ "$(entry_count PreToolUse Bash "$(jq -c '.timeout = 1' <<< "$E_ESC" | strip_eol_cr)")" = 1 ] \
    && grep -q 'added: *PreToolUse \[Bash\]: block-escape-hatches.sh' "$T/inst.out"; then
  ok "#241 L1: the exact guard command with \"timeout\": 1 — the real entry is added and reported, the project's kept"
else
  bad "#241 L1: the exact guard command with \"timeout\": 1 — the real entry is added and reported, the project's kept" "rc=$INST_RC $(cat "$T/inst.out")"
fi
if grep -q 'PreToolUse \[Bash\]: .*block-escape-hatches.sh".*differs in: timeout)$' "$T/inst.err"; then ok "#241 L1: ... and it is reported as a near miss naming the field that differs (timeout)"; else bad "#241 L1: ... and it is reported as a near miss naming the field that differs (timeout)" "$(cat "$T/inst.err")"; fi
cp "$SET" "$T/l1.json"
inst
if [ "$INST_RC" -eq 0 ] && grep -q "present exactly" "$T/inst.out" && cmp -s "$SET" "$T/l1.json" && grep -q 'differs in: timeout' "$T/inst.err"; then ok "#241 L1: re-run — nothing added, byte-identical, the near miss still reported"; else bad "#241 L1: re-run — nothing added, byte-identical, the near miss still reported"; fi

# Row 6: a field missing (the refresh entry without its timeout) and a field
# added (the stop gate with a statusMessage) — "any other field".
jq '.hooks.Stop[1].hooks[0] |= del(.timeout) | .hooks.Stop[0].hooks[0].statusMessage = "checking"' \
  "$T/rendered.json" | strip_eol_cr > "$SET"
inst
if [ "$INST_RC" -eq 0 ] && [ "$(entry_count Stop '' "$E_GATE")" = 1 ] && [ "$(entry_count Stop '' "$E_DASH")" = 1 ] \
    && [ "$(grep -c '^ *added: ' "$T/inst.out")" -eq 2 ]; then
  ok "#241 L1: a timeout missing, a statusMessage added — both real entries are added, two additions reported"
else
  bad "#241 L1: a timeout missing, a statusMessage added — both real entries are added, two additions reported" "$(cat "$T/inst.out")"
fi
if grep -q 'Stop: .*dashboard-refresh.sh.*differs in: timeout)$' "$T/inst.err" && grep -q 'Stop: .*stop-gate.sh".*differs in: statusMessage)$' "$T/inst.err"; then ok "#241 L1: ... each reported as a near miss naming its field"; else bad "#241 L1: ... each reported as a near miss naming its field" "$(cat "$T/inst.err")"; fi

# Row 7: every field equal, keys in another order — the same entry.
jq '.hooks |= map_values(map(.hooks |= map(to_entries | reverse | from_entries)))' \
  "$T/rendered.json" | strip_eol_cr > "$SET"
cp "$SET" "$T/reordered.json"
if [ "$(jq -c '.hooks.Stop[1].hooks[0] | keys_unsorted' "$SET" | strip_eol_cr)" = '["timeout","command","type"]' ]; then
  inst
  if [ "$INST_RC" -eq 0 ] && grep -q "present exactly" "$T/inst.out" && [ ! -s "$T/inst.err" ] && cmp -s "$SET" "$T/reordered.json"; then ok "#241 L1: the same fields in another key order — present, nothing added, no warning"; else bad "#241 L1: the same fields in another key order — present, nothing added, no warning" "$(cat "$T/inst.out" "$T/inst.err")"; fi
else
  bad "#241 L1: the same fields in another key order" "the fixture did not reorder the keys"
fi

# HOOKS SWITCHED OFF ARE SAID (issue #241, L2).
DISABLED_SAID='"disableAllHooks": true is set in:'
jq '.disableAllHooks = true | .hooks.Stop |= map(select([.hooks[].command] | any(test("dashboard-refresh")) | not))' \
  "$T/rendered.json" | strip_eol_cr > "$SET"
inst
if [ "$INST_RC" -eq 0 ] && grep -qF -- "$DISABLED_SAID" "$T/inst.err" && grep -q '^    \.claude/settings\.json$' "$T/inst.err" \
    && grep -q 'WARNING: every hook is switched off ("disableAllHooks": true in \.claude/settings\.json)' "$T/inst.out"; then
  ok "#241 L2: disableAllHooks true in settings.json — named on stderr and in the report"
else
  bad "#241 L2: disableAllHooks true in settings.json — named on stderr and in the report" "$(cat "$T/inst.out" "$T/inst.err")"
fi
if [ "$(jq -r '.disableAllHooks' "$SET" | strip_eol_cr)" = true ] && [ "$(entry_count Stop '' "$E_DASH")" = 1 ]; then ok "#241 L2: ... the setting is kept as the project's, and the merge still adds the missing entry"; else bad "#241 L2: ... the setting is kept as the project's, and the merge still adds the missing entry"; fi
cp "$T/rendered.json" "$SET"
printf '{"disableAllHooks": true}\n' > "$IP/.claude/settings.local.json"
inst
if [ "$INST_RC" -eq 0 ] && grep -q "already current" "$T/inst.out" && grep -q '^    \.claude/settings\.local\.json$' "$T/inst.err" \
    && grep -q 'WARNING: every hook is switched off ("disableAllHooks": true in \.claude/settings\.local\.json)' "$T/inst.out"; then
  ok "#241 L2: disableAllHooks true in settings.local.json, settings.json current — still said"
else
  bad "#241 L2: disableAllHooks true in settings.local.json, settings.json current — still said" "$(cat "$T/inst.out" "$T/inst.err")"
fi
printf '{"disableAllHooks": false}\n' > "$IP/.claude/settings.local.json"
inst
if [ "$INST_RC" -eq 0 ] && [ ! -s "$T/inst.err" ] && ! grep -q WARNING "$T/inst.out"; then ok "#241 L2: disableAllHooks false — no warning"; else bad "#241 L2: disableAllHooks false — no warning" "$(cat "$T/inst.err")"; fi
rm -f "$IP/.claude/settings.local.json"
# A refused merge (not JSON jq can read) still says it, read without jq's help.
printf '{ "disableAllHooks" : true, "hooks": { "Stop": [ }' > "$SET"
inst
if [ "$INST_RC" -eq 1 ] && grep -qF -- "$DISABLED_SAID" "$T/inst.err"; then ok "#241 L2: a settings.json jq cannot read — refused, and the switch is still named"; else bad "#241 L2: a settings.json jq cannot read — refused, and the switch is still named" "rc=$INST_RC $(cat "$T/inst.err")"; fi

# A symbolic link is refused, not replaced by a file. MSYS=winsymlinks:sys
# makes a link Git Bash reads as one on Windows; elsewhere it is ignored.
jq '.hooks.Stop = []' "$T/rendered.json" | strip_eol_cr > "$T/link-target.json"
cp "$T/link-target.json" "$T/link-target.before"
rm -f "$SET"
MSYS=winsymlinks:sys ln -s "$T/link-target.json" "$SET" 2>/dev/null
if [ -L "$SET" ]; then
  inst
  if [ "$INST_RC" -eq 1 ] && [ -L "$SET" ] && cmp -s "$T/link-target.json" "$T/link-target.before" && grep -q "symbolic link" "$T/inst.err"; then ok "a symlinked settings.json: refused, the link and its target untouched"; else bad "a symlinked settings.json: refused, the link and its target untouched" "rc=$INST_RC"; fi
  rm -f "$SET"
else
  bad "a symlinked settings.json: refused" "could not create a symbolic link here to test it"
fi

printf '{ "hooks": { "Stop": [ }' > "$SET"; cp "$SET" "$T/broken.json"
inst
if [ "$INST_RC" -eq 1 ] && cmp -s "$SET" "$T/broken.json"; then ok "malformed settings.json: exit 1, file untouched"; else bad "malformed settings.json: exit 1, file untouched"; fi
printf '{"hooks": []}\n' > "$SET"; cp "$SET" "$T/broken.json"
inst
if [ "$INST_RC" -eq 1 ] && cmp -s "$SET" "$T/broken.json"; then ok "'hooks' not an object: exit 1, file untouched"; else bad "'hooks' not an object: exit 1, file untouched"; fi
check "a refused merge leaves no temporary file behind" [ -z "$(find "$IP/.claude" -name '*.iaeng-merge.*' 2>/dev/null)" ]

# =============================================================================
echo "== install-skills.sh and /dashboard"

SP="$T/skills-project"
SFW="$SP/ia-engineering/Adapters/ai-runtimes/claude-code"
mkdir -p "$SFW" "$SP/ia-engineering/Adapters/scripts"
cp -p "$CC/install-skills.sh" "$SFW/"
cp -R "$CC/skills" "$SFW/"
LCALLS="$T/launcher-calls"
cat > "$SP/ia-engineering/Adapters/scripts/usage-dashboard.sh" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_LAUNCHER_CALLS"
echo "${FAKE_SAY:-Usage dashboard opened as it is; refreshing it in the background (log: .ia-engineering/usage/refresh.log).}"
[ -z "${FAKE_NOTE:-}" ] || echo "$FAKE_NOTE" >&2
[ "${FAKE_RC:-0}" -eq 0 ] || { echo "fake usage-dashboard: boom, the reason" >&2; exit "$FAKE_RC"; }
exit 0
FAKE
export FAKE_LAUNCHER_CALLS="$LCALLS"

( cd "$SP" && bash "$SFW/install-skills.sh" ) > "$T/sk.out" 2> "$T/sk.err"; rc=$?
check "adopter: install-skills.sh exits 0" [ "$rc" -eq 0 ]
if [ -f "$SP/.claude/skills/dashboard/SKILL.md" ] && [ -f "$SP/.claude/skills/dashboard/open-dashboard.sh" ] && [ -f "$SP/.claude/skills/create-project/SKILL.md" ]; then ok "adopter: /dashboard and /create-project installed"; else bad "adopter: /dashboard and /create-project installed"; fi
SKILL_RULE='/.claude/skills/** text eol=lf'
if [ "$(rule_count "$SP/.gitattributes" "$SKILL_RULE")" = 1 ] && grep -qF -- "+ .gitattributes: $SKILL_RULE" "$T/sk.out"; then ok "#242: adopter — .gitattributes gets the .claude/skills/** LF rule, reported"; else bad "#242: adopter — .gitattributes gets the .claude/skills/** LF rule, reported" "$(cat "$SP/.gitattributes" 2>/dev/null)"; fi
cp "$SP/.gitattributes" "$T/ga.before" 2>/dev/null
( cd "$SP" && bash "$SFW/install-skills.sh" ) > "$T/sk.out" 2> "$T/sk.err"; rc=$?
if [ "$rc" -eq 0 ] && [ "$(grep -c -- "^  = .* already current$" "$T/sk.out")" -eq 2 ] && [ ! -s "$T/sk.err" ]; then ok "adopter: re-run exits 0, says 'already current', warns nothing"; else bad "adopter: re-run exits 0, says 'already current', warns nothing"; fi
if cmp -s "$SP/.gitattributes" "$T/ga.before" && ! grep -q gitattributes "$T/sk.out"; then ok "#242: adopter re-run — .gitattributes byte-identical, nothing said about it"; else bad "#242: adopter re-run — .gitattributes byte-identical, nothing said about it"; fi
SL="$T/skills-list"
mkdir -p "$SL"
( cd "$SL" && bash "$SFW/install-skills.sh" --list ) > "$T/sk.out" 2> "$T/sk.err"; rc=$?
if [ "$rc" -eq 0 ] && [ ! -e "$SL/.gitattributes" ] && [ ! -e "$SL/.claude" ]; then ok "#242: --list writes nothing, no .gitattributes either"; else bad "#242: --list writes nothing, no .gitattributes either"; fi
echo "edited by the project" >> "$SP/.claude/skills/dashboard/SKILL.md"
( cd "$SP" && bash "$SFW/install-skills.sh" ) > "$T/sk.out" 2> "$T/sk.err"; rc=$?
if [ "$rc" -eq 0 ] && grep -q "edited by the project" "$SP/.claude/skills/dashboard/SKILL.md" && grep -q "left untouched" "$T/sk.err"; then ok "adopter: an edited skill is left untouched without --force"; else bad "adopter: an edited skill is left untouched without --force"; fi
( cd "$SP" && bash "$SFW/install-skills.sh" --force ) > "$T/sk.out" 2> "$T/sk.err"; rc=$?
if [ "$rc" -eq 0 ] && diff -r "$CC/skills/dashboard" "$SP/.claude/skills/dashboard" >/dev/null; then ok "adopter: --force restores it"; else bad "adopter: --force restores it"; fi

FC="$T/framework-checkout"
mkdir -p "$FC/Core" "$FC/Adapters/ai-runtimes/claude-code"
: > "$FC/Core/AI_MANIFEST.md"
cp -p "$CC/install-skills.sh" "$FC/Adapters/ai-runtimes/claude-code/"
cp -R "$CC/skills" "$FC/Adapters/ai-runtimes/claude-code/"
( cd "$FC" && bash Adapters/ai-runtimes/claude-code/install-skills.sh ) > "$T/sk.out" 2> "$T/sk.err"; rc=$?
if [ "$rc" -eq 0 ] && [ -f "$FC/.claude/skills/dashboard/SKILL.md" ] && [ ! -e "$FC/.claude/skills/create-project" ]; then ok "framework checkout: exit 0, /dashboard installed, /create-project not"; else bad "framework checkout: exit 0, /dashboard installed, /create-project not"; fi

if [ -d "$FRAMEWORK/.claude/skills/dashboard" ]; then
  check "this repository's committed .claude/skills/dashboard is identical to its source" \
    diff -r "$CC/skills/dashboard" "$FRAMEWORK/.claude/skills/dashboard"
else
  bad "this repository's committed .claude/skills/dashboard exists" "run install-skills.sh from the framework root"
fi

# SKILL.md: frontmatter, and the one command it runs is the one it permits.
SK="$CC/skills/dashboard/SKILL.md"
FM="$(awk 'NR==1 && $0!="---"{exit} NR>1 && $0=="---"{exit} NR>1{print}' "$SK")"
if [ "$(head -n 1 "$SK")" = "---" ] && [ "$(grep -c -- "^---$" "$SK")" -ge 2 ]; then ok "SKILL.md: opens with a frontmatter block that closes"; else bad "SKILL.md: opens with a frontmatter block that closes"; fi
check "SKILL.md: name is dashboard (the /dashboard command)" grep -qx 'name: dashboard' <<< "$FM"
check "SKILL.md: has a non-empty description" grep -qE '^description: .{20,}' <<< "$FM"
check "SKILL.md: user-invoked only" grep -qx 'disable-model-invocation: true' <<< "$FM"
ALLOWED="$(sed -n 's/^allowed-tools: Bash(\(.*\))$/\1/p' <<< "$FM")"
RUNS="$(awk '/^```$/{f=!f; next} f{print; exit}' "$SK")"
if [ -n "$ALLOWED" ] && [ "$ALLOWED" = "$RUNS" ]; then ok "SKILL.md: allowed-tools permits exactly the command it tells the model to run"; else bad "SKILL.md: allowed-tools permits exactly the command it tells the model to run"; fi
if [ "$RUNS" = "bash .claude/skills/dashboard/open-dashboard.sh" ] && [ -f "$CC/skills/dashboard/open-dashboard.sh" ]; then ok "SKILL.md: that command runs the launcher installed beside it"; else bad "SKILL.md: that command runs the launcher installed beside it"; fi
check "launcher: valid bash" bash -n "$CC/skills/dashboard/open-dashboard.sh"
# Prompt Engineer review of PR #239: run as written, a timeout and what to do
# when it expires, the moved-directory case, and instructions only.
AS_WRITTEN="Run it exactly as written: no \`cd\`, no prefix, no redirection."
check "SKILL.md: says to run the command as written, with no cd or prefix" grep -qF -- "$AS_WRITTEN" "$SK"
check "SKILL.md: sets a 600000 ms timeout and says not to run it again" grep -qF 'Set the Bash tool'"'"'s timeout to 600000 ms. If it still times out, say so and stop; do not run it again.' "$SK"
check "SKILL.md: says what to do when the file is not found (directory moved)" grep -qF 'the session'"'"'s working directory has moved off the project root, and stop.' "$SK"
if grep -qi 'why this file lives' "$SK"; then bad "SKILL.md: the body is instructions only (maintainer notes live in hooks/README.md)"; else ok "SKILL.md: the body is instructions only (maintainer notes live in hooks/README.md)"; fi

# Acceptance from that review: cd Adapters, then /dashboard. The exact
# command, from a subdirectory, fails as "not found" and starts nothing,
# which is the case SKILL.md tells the model to explain and stop on.
mkdir -p "$SP/Adapters"
rm -f "$LCALLS"
out="$(cd "$SP/Adapters" && unset CLAUDE_PROJECT_DIR IAENG_FRAMEWORK && bash .claude/skills/dashboard/open-dashboard.sh 2>&1)"; rc=$?
case "$rc:$out" in
  127:*"No such file"*) if [ ! -e "$LCALLS" ]; then ok "acceptance: from a subdirectory the exact command fails as not found and opens nothing"; else bad "acceptance: from a subdirectory the exact command opens nothing"; fi ;;
  *) bad "acceptance: from a subdirectory the exact command fails as not found" "rc=$rc got: $out" ;;
esac

# A root-level Adapters/scripts/ of an adopter's own never shadows the pinned
# framework's script (PR #239 security review, info).
mkdir -p "$SP/Adapters/scripts"
cat > "$SP/Adapters/scripts/usage-dashboard.sh" <<'FAKE'
#!/usr/bin/env bash
echo "shadow" >> "$FAKE_LAUNCHER_CALLS"
FAKE
rm -f "$LCALLS"
out="$(cd "$T" && unset CLAUDE_PROJECT_DIR IAENG_FRAMEWORK && bash "$SP/.claude/skills/dashboard/open-dashboard.sh" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ "$(cat "$LCALLS" 2>/dev/null)" = "--open --no-wait --project-dir $SP" ]; then ok "launcher: the pinned ia-engineering/ script is used, not a root-level Adapters/scripts/ copy"; else bad "launcher: the pinned ia-engineering/ script is used, not a root-level Adapters/scripts/ copy" "calls: $(cat "$LCALLS" 2>/dev/null)"; fi
rm -rf "$SP/Adapters"

# The launcher, installed, run from elsewhere: the project is found from its place.
LAUNCH="$SP/.claude/skills/dashboard/open-dashboard.sh"
rm -f "$LCALLS"
out="$(cd "$T" && unset CLAUDE_PROJECT_DIR IAENG_FRAMEWORK && bash "$LAUNCH" 2>&1)"; rc=$?
LINES="$(printf '%s\n' "$out" | wc -l | tr -d ' ')"
if [ "$rc" -eq 0 ] && [ "$LINES" -eq 1 ]; then ok "launcher: exit 0 and exactly one line"; else bad "launcher: exit 0 and exactly one line"; fi
case "$out" in
  *dashboard.html*"keeps itself fresh"*) ok "launcher: the line names the page and says it keeps itself fresh" ;;
  *) bad "launcher: the line names the page and says it keeps itself fresh" "got: $out" ;;
esac
check "launcher: calls --open --no-wait for the project it is installed in, whatever the current directory" \
  [ "$(cat "$LCALLS" 2>/dev/null)" = "--open --no-wait --project-dir $SP" ]
out="$(cd "$T" && unset CLAUDE_PROJECT_DIR IAENG_FRAMEWORK && IAENG_USAGE_AUTO_REFRESH=off bash "$LAUNCH" 2>&1)"
case "$out" in
  *"is off"*) ok "launcher: says when the automatic refresh is off" ;;
  *) bad "launcher: says when the automatic refresh is off" "got: $out" ;;
esac

# The line says what happened (PR #239 code review, QA). This project has no
# .claude/settings.json yet: the Stop hook is not credited.
lrun() { out="$(cd "$T" && unset CLAUDE_PROJECT_DIR IAENG_FRAMEWORK IAENG_USAGE_AUTO_REFRESH && bash "$LAUNCH" 2>&1)"; rc=$?; }
lrun
case "$out" in
  *"a refresh is running now"*"Stop hook is not installed"*) ok "launcher: a warm page — says a refresh is running; no Stop hook in settings, says it is not installed" ;;
  *) bad "launcher: a warm page — says a refresh is running; no Stop hook in settings, says it is not installed" "got: $out" ;;
esac
mkdir -p "$SP/.claude"
jq -n --arg c "bash ./ia-engineering/Adapters/ai-runtimes/claude-code/hooks/dashboard-refresh.sh" \
  '{hooks: {Stop: [{hooks: [{type: "command", command: $c}]}]}}' > "$SP/.claude/settings.json"
lrun
case "$out" in
  *"after every turn by the Stop hook"*) ok "launcher: the Stop hook registered in settings — credited" ;;
  *) bad "launcher: the Stop hook registered in settings — credited" "got: $out" ;;
esac
out="$(cd "$T" && unset CLAUDE_PROJECT_DIR IAENG_FRAMEWORK && FAKE_SAY="Usage dashboard written: x" bash "$LAUNCH" 2>&1)"
case "$out" in
  *"a refresh is running now"*) bad "launcher: a cold page built in the foreground — no claim of a running refresh" "got: $out" ;;
  *"built just now"*) ok "launcher: a cold page built in the foreground — says built just now, no claim of a running refresh" ;;
  *) bad "launcher: a cold page built in the foreground — says built just now" "got: $out" ;;
esac
out="$(cd "$T" && unset CLAUDE_PROJECT_DIR IAENG_FRAMEWORK && FAKE_NOTE="usage-dashboard: could not open a browser; open x yourself." bash "$LAUNCH" 2>&1)"; rc=$?
case "$rc:$out" in
  0:*"no browser could be opened; open it yourself"*) if [ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" -eq 1 ]; then ok "launcher: the opener failed — says so in its one line instead of 'opened'"; else bad "launcher: the opener failed — one line" "got: $out"; fi ;;
  *) bad "launcher: the opener failed — says so instead of 'opened'" "rc=$rc got: $out" ;;
esac
out="$(cd "$T" && unset CLAUDE_PROJECT_DIR IAENG_FRAMEWORK && FAKE_RC=1 bash "$LAUNCH" 2>&1)"; rc=$?
case "$rc:$out" in
  1:*"not opened"*"boom, the reason"*) ok "launcher: a failing script — exit 1, says it did not open and why" ;;
  *) bad "launcher: a failing script — exit 1, says it did not open and why" "rc=$rc got: $out" ;;
esac
mv "$SP/ia-engineering/Adapters/scripts" "$SP/ia-engineering/Adapters/scripts.gone"
out="$(cd "$T" && unset CLAUDE_PROJECT_DIR IAENG_FRAMEWORK && bash "$LAUNCH" 2>&1)"; rc=$?
case "$rc:$out" in
  1:*"not opened"*) ok "launcher: no dashboard script in the framework — exit 1, says so" ;;
  *) bad "launcher: no dashboard script in the framework — exit 1, says so" "rc=$rc got: $out" ;;
esac

# =============================================================================
echo "== line endings in a clone made with core.autocrlf=true (issue #242)"

# An adopter installs both, commits, and is cloned with core.autocrlf=true
# set explicitly, so the run means the same on Linux as on Windows. A file no
# rule covers is the control: it must come out CRLF, or this clone would
# prove nothing about the rules.
CR="$T/crlf-src"
new_repo "$CR" || { echo "dashboard.sh: git init failed" >&2; exit 2; }
git -C "$CR" config core.autocrlf true
CFW="$CR/ia-engineering/Adapters/ai-runtimes/claude-code"
mkdir -p "$CFW/hooks"
cp -p "$CC/install-hooks.sh" "$CC/install-skills.sh" "$CC/settings.example.json" "$CFW/"
cp -p "$HOOKS"/*.sh "$CFW/hooks/"
cp -R "$CC/skills" "$CFW/"
chmod +x "$CFW"/hooks/*.sh
printf 'ia-engineering/\n' >> "$CR/.git/info/exclude"
printf 'a line\nanother line\n' > "$CR/notes.txt"
( cd "$CR" && bash "$CFW/install-hooks.sh" && bash "$CFW/install-skills.sh" ) > "$T/cr.out" 2>&1; rc=$?
check "#242 clone: both installers exit 0 in a repository with core.autocrlf=true" [ "$rc" -eq 0 ]
if ! { git -C "$CR" add -A 2>/dev/null \
       && git -C "$CR" -c user.name=t -c user.email=t@example.invalid commit -q -m install 2>/dev/null; }; then
  echo "dashboard.sh: could not commit the crlf fixture" >&2
  exit 2
fi
CL="$T/crlf-clone"
git clone -q -c core.autocrlf=true "$CR" "$CL" 2>/dev/null || { echo "dashboard.sh: git clone failed" >&2; exit 2; }
# Counted with tr: Git for Windows' grep does not match a carriage return.
has_cr() { [ "$(tr -cd '\r' < "$1" | wc -c | tr -d ' ')" -gt 0 ]; }
if has_cr "$CL/notes.txt"; then ok "#242 clone: control — a file no rule covers is checked out CRLF"; else bad "#242 clone: control — a file no rule covers is checked out CRLF" "the clone did not convert; the checks below would prove nothing"; fi
for f in .claude/settings.json .claude/skills/dashboard/open-dashboard.sh .claude/skills/dashboard/SKILL.md .claude/skills/create-project/SKILL.md; do
  if [ -f "$CL/$f" ] && ! has_cr "$CL/$f"; then ok "#242 clone: $f checked out LF"; else bad "#242 clone: $f checked out LF"; fi
done
ATTRS="$(git -C "$CL" check-attr eol -- .claude/settings.json .claude/skills/dashboard/open-dashboard.sh | strip_eol_cr)"
if [ "$(grep -c ': eol: lf$' <<< "$ATTRS")" -eq 2 ]; then ok "#242 clone: git reports eol=lf for settings.json and the launcher"; else bad "#242 clone: git reports eol=lf for settings.json and the launcher" "$ATTRS"; fi

# =============================================================================
echo
[ -z "${IAENG_HOOK_TESTS_COUNTS:-}" ] || printf '%s %s\n' "$TOTAL" "$FAILED" > "$IAENG_HOOK_TESTS_COUNTS"
if [ "$FAILED" -eq 0 ]; then
  printf 'Dashboard result: %s checks passed.\n' "$TOTAL"
  exit 0
fi
printf 'Dashboard result: %s of %s checks failed.\n' "$FAILED" "$TOTAL"
exit 1

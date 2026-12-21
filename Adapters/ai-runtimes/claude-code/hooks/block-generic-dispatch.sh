#!/usr/bin/env bash
# IA Engineering — Claude Code PreToolUse hook (matcher: Agent|Task)
#
# Mechanically enforces Core/MAIN_AGENT_CONDUCT.md, Dispatch Discipline, where
# it costs the most: refuses a subagent dispatch whose subagent_type is empty
# (Claude Code then runs general-purpose), general-purpose, claude (the
# built-in catch-all: every tool and no Employee, as general-purpose), or
# fork. Every other type passes: the framework's named Employees, and the
# runtime's own narrow agents (Explore, Plan, web-fetch, ...).
#
# WHY (WU-IAENG-475). On the first project that adopted v0.0.16 (14-21 Dec
# 2026), the context re-read on every call was about 99 % of the tokens spent,
# and the subagents that grew to 600k-955k tokens were all general-purpose:
# none of them carried the context cap generate-agents.sh writes into every
# Employee (autoCompactWindow, maxTurns). A fork is refused too: it inherits
# the parent's whole conversation instead of starting from its brief
# (code.claude.com/docs/en/sub-agents.md, Fork the current conversation).
#
# The tool is Agent; Task is its name before Claude Code 2.1.63, kept as an
# alias, so the matcher names both. A payload for any other tool is allowed:
# a matcher set wider by hand must not block every tool call. A payload with
# no tool_name is judged, so that "could not tell" is never an allow.
#
# FAILS CLOSED, as the sibling guards do (lib.sh, iaeng_require_object): a
# payload that is not one JSON object, or whose subagent_type is not a
# string, is refused. The type is compared with its surrounding blanks
# removed and its case folded, so " General-Purpose" is refused as well.
#
# One jq, as block-inline-suppression.sh reads (WU-IAENG-444): it checks the
# object and prints the tool name and the type, so a dispatch starts cat (lib.sh)
# and this jq, no more. Without jq, lib.sh's checks and its sed fallback
# read the same two fields for every payload the runtime sends; they differ
# from jq only on a JSON escape in a value or a nested key of the same name,
# which the runtime does not produce.

# This hook's own directory, never the working directory (issue #344): $0
# when it holds a / or \, which the environment cannot set, else
# BASH_SOURCE[0] (hooks/README.md, Design Rules).
HOOKS_DIR="$0"
case "$HOOKS_DIR" in */*|*\\*) ;; *) HOOKS_DIR="${BASH_SOURCE[0]}" ;; esac
case "$HOOKS_DIR" in
  */*|*\\*) HOOKS_DIR="${HOOKS_DIR%[/\\]*}" ;;
  *) HOOKS_DIR=. ;;
esac
# shellcheck source=lib.sh
. "$HOOKS_DIR/lib.sh"

UNREAD="Adapters/ai-runtimes/claude-code/hooks/README.md, Design Rules — the hook fails closed rather than allowing what it could not read."

if iaeng_have_jq; then
  # F, then the tool name and the type, separated by \037. A type that is
  # not a string or null prints no F: refused below.
  READ="$(printf '%s' "$IAENG_INPUT" | jq -rjs '
    if length == 1 and (.[0] | type == "object") then
      .[0] as $o | ($o.tool_input | if type == "object" then .subagent_type else null end) as $t
      | if ($t | type) == "string" or $t == null
        then "F\u001f" + (($o.tool_name // "") | tostring) + "\u001f" + ($t // "")
        else empty end
    else empty end' 2>/dev/null)"
  case "$READ" in
    F$'\037'*) ;;
    *) iaeng_block "cannot read the dispatch payload as a JSON object with a string subagent_type — an input that could not be inspected is not allowed" "$UNREAD" ;;
  esac
  READ="${READ#F$'\037'}"
  TOOL="${READ%%$'\037'*}"
  TYPE="${READ#*$'\037'}"
else
  iaeng_require_object
  TOOL="$(iaeng_field '.tool_name')"
  TYPE="$(iaeng_field '.tool_input.subagent_type')"
fi

case "$TOOL" in Agent|Task|'') ;; *) exit 0 ;; esac

# Blanks removed at both ends; the case is folded by the patterns, as
# lib.sh's month table folds it (no process, and no ${x,,}, which bash 3.2
# refuses with an exit 1 that Claude Code reads as a non-blocking error).
TYPE="${TYPE#"${TYPE%%[![:space:]]*}"}"
TYPE="${TYPE%"${TYPE##*[![:space:]]}"}"

case "$TYPE" in
  '') SAID="no subagent_type (Claude Code then runs general-purpose)" ;;
  [Gg][Ee][Nn][Ee][Rr][Aa][Ll]-[Pp][Uu][Rr][Pp][Oo][Ss][Ee]) SAID="subagent_type general-purpose" ;;
  [Ff][Oo][Rr][Kk]) SAID="subagent_type fork (it inherits this whole conversation)" ;;
  [Cc][Ll][Aa][Uu][Dd][Ee]) SAID="subagent_type claude (the built-in catch-all)" ;;
  *) exit 0 ;;
esac

printf 'iaeng: BLOCKED — a dispatch with %s carries no Employee and no context cap: dispatch the named Employee whose agent generate-agents.sh wrote (Core/MAIN_AGENT_CONDUCT.md, Dispatch Discipline).\n' "$SAID" >&2
exit 2

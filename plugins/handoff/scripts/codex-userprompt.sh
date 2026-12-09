#!/bin/bash
# Codex UserPromptSubmit.
#  $handoff:now [model] [effort] [note] (or /handoff:now typed as text): a manual handoff (manual_find / manual_arm in
#    handoff-lib.sh, the same request/mention rules as for Claude). A request arms it and gives this turn the writing
#    request; codex-stop.sh hands off once the document is written. T3 Code and the Codex TUI send a skill mention as
#    plain text, so the prompt carries the mention itself. A mere mention arms nothing and the user is told so.
#  T3_DEFER (see defer_on_prompt in handoff-lib.sh): hold the message when a deferred handoff is armed for this session
#    and start it; the message is re-sent into the fresh session.
# Fast no-op otherwise.
IN="$(cat)"
SID="$(jq -r .session_id <<<"$IN")"; CWD="$(jq -r '.cwd // empty' <<<"$IN")"
ST="${CWD:-$PWD}/.claude/handoff/state"
MAN=""; case "$IN" in *'$handoff:now'*|*"/handoff:now"*) MAN=1;; esac
[ -n "$MAN" ] || [ -f "$ST/defer/$SID" ] || [ -f "$ST/$SID.held" ] || exit 0
export CLAUDE_PROJECT_DIR="${CWD:-$PWD}" HANDOFF_AGENT=codex
source "$(dirname "$0")/handoff-lib.sh"
P="$(jq -r '.prompt // empty' <<<"$IN")"
if [ -n "$MAN" ] && ! is_tombstoned "$SID"; then
  # the skill mention first; /handoff:now only when the message has no $handoff:now at all
  manual_find "$P" '$handoff:now'
  [ "$MF_KIND" = none ] && manual_find "$P" /handoff:now
  case "$MF_KIND" in
    start|line|inline) rm -f "$ST/$SID.held"; manual_arm "$SID" "$MF_ARGS" "$MF_KIND"; exit 0;;
    mention) [ -f "$ST/defer/$SID" ] || [ -f "$ST/$SID.held" ] || { manual_warn "$MF_WHY"; exit 0; };;
  esac
fi
defer_on_prompt "$SID" "$P" "$HANDOFF_DIR/sessions/$SID.md" "$SID"
exit 0

#!/bin/bash
# $handoff:status (Codex): the plugin's state for a project and a Codex session, as plain text for the model to
# summarize. Usage: codex-status.sh [project dir] [session id]; the session id defaults to CODEX_THREAD_ID (Codex sets
# it in the environment of the commands it runs; a Codex thread id is its session id).
export CLAUDE_PROJECT_DIR="${1:-$PWD}" HANDOFF_AGENT=codex
SID="${2:-${CODEX_THREAD_ID:-}}"
source "$(dirname "$0")/handoff-lib.sh"
echo "Project: $ROOT"
echo "Codex session: ${SID:-unknown (CODEX_THREAD_ID not set)}"
echo
echo "Config files (later wins; env HANDOFF_<KEY> wins over all): $HANDOFF_CONF $( [ -f "$HANDOFF_CONF" ] || echo '(missing)'), $HANDOFF_DIR/handoff.conf $( [ -f "$HANDOFF_DIR/handoff.conf" ] || echo '(missing)'), $HANDOFF_DIR/codex.conf $( [ -f "$HANDOFF_DIR/codex.conf" ] || echo '(missing)')"
printf 'Effective config:'
for k in THRESHOLD:300000 LIVE_FROM:0 LIVE_EVERY:20000 LOOP_GUARD:true T3_AUTOCLEAR:false T3_NUDGE_TURN:true T3_DEFER:off MAX_DOC_CHARS:200000 MAX_DOC_SHARE:25; do
  printf ' %s=%s' "${k%%:*}" "$(cfg "${k%%:*}" "${k#*:}")"
done
echo " (THRESHOLD is capped at 70% of the model window)"
echo
if [ "$(cfg T3_AUTOCLEAR false)" = true ]; then
  echo "T3 layer preflight: $(HANDOFF_AGENT=codex bash "$T3SH" "$ROOT" /dev/null "$SID" check 2>&1 | tail -n 1)"
else
  echo "T3 layer: off (T3_AUTOCLEAR=false): at the threshold Codex writes the document and you start a new session yourself"
fi
echo
if [ -n "$SID" ]; then
  F="$HANDOFF_DIR/sessions/$SID.md"
  if [ -s "$F" ]; then echo "Handoff document of this session: $F (written $(date -r "$(mtime "$F")" '+%Y-%m-%d %H:%M'), $(wc -c <"$F" | tr -d ' ') chars; missing sections: $(missing_sections "$F" | paste -sd ',' - | sed 's/^$/none/'))"
  else echo "Handoff document of this session: none yet ($F)"; fi
  echo "Per-session state: $(cat "$HANDOFF_DIR/state/$SID.json" 2>/dev/null || echo none)"
  echo "Manual handoff armed (\$handoff:now, waits for the end of the turn): $(cat "$MANUAL_DIR/$SID.json" 2>/dev/null || echo no)"
  echo "Automatic T3 handoff outcome: $(cat "$HANDOFF_DIR/state/$SID.t3clear" 2>/dev/null || echo none)"
  is_tombstoned "$SID" && echo "This session was already handed off (tombstoned; continued by $(tombstone_get "$SID" continued_by))"
fi
echo
echo "Newest handoff documents in $HANDOFF_DIR/sessions:"
L="$(ls -lt "$HANDOFF_DIR/sessions/"*.md 2>/dev/null | head -n 5)"; echo "${L:-  (none)}"
echo
echo "Last hook log lines ($LOG):"
tail -n 15 "$LOG" 2>/dev/null || echo "(no log yet)"

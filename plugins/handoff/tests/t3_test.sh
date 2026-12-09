#!/bin/bash
# Tests for the T3 Code layer: t3.sh (check / nudge / clear / model / recover, preflight incl. the T3 Code >= 0.1.10
# requirement, /clear chain), the Stop hook's separate-turn nudge and automatic fresh-session handoff, SessionStart's
# adoption, warning and stale-session note, and the UserPromptSubmit recover/block. Uses a fake t3ctl on PATH and a tiny
# v2 sqlite state db.
# Pure bash, macOS. Run: bash plugins/handoff/tests/t3_test.sh
DIR="$(cd "$(dirname "$0")/.." && pwd)"          # plugins/handoff
SCR="$DIR/scripts"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf 'ok   - %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf 'FAIL - %s\n' "$1"; [ -n "${2:-}" ] && printf '        %s\n' "$2"; }

TMP="$(mktemp -d)"; trap 'pkill -f "t3.sh $TMP" 2>/dev/null; rm -rf "$TMP"' EXIT
export CLAUDE_PROJECT_DIR="$TMP"
export CLAUDE_HANDOFF_NESTED=""
unset T3CODE_THREAD_ID   # set per case: T3 Code exports it to its agent processes (and this suite may run inside T3)
export HANDOFF_THRESHOLD=1000 HANDOFF_LIVE_FROM=0
export HANDOFF_LOOP_GUARD=false HANDOFF_MAX_DOC_SHARE=0   # both covered in guards_test.sh
export HANDOFF_T3_AUTOCLEAR=true
export __CFBundleIdentifier=com.t3tools.t3code      # host guard: pretend T3 Code spawned us
export HANDOFF_T3_DB="$TMP/statev2.sqlite"
export HANDOFF_T3_SEND_TIMEOUT=25 HANDOFF_T3_CLEAR_WAIT=3
export T3_FAKE_LOG="$TMP/t3ctl.calls" T3_FAKE_BUSY="$TMP/busy" T3_FAKE_VERSION=0.1.10 T3_FAKE_FRESH=1 T3_FAKE_ROOT="$TMP" T3_FAKE_TX="$TMP/tx" T3_FAKE_LIVE="$TMP/live" T3_FAKE_SCR="$(cd "$(dirname "$0")/../scripts" && pwd)"
HD="$TMP/.claude/handoff"; LOG="$HD/hooks.log"

# fake t3ctl: logs every call (stdin bodies to $T3_FAKE_LOG.stdin, all of them appended to .sent). `env` reports
# $T3_FAKE_VERSION (empty = no server). `threads list -i X`: idle, titled "Title of X", worktree $T3_FAKE_ROOT (or
# $T3_FAKE_WT), missing when X = $T3_FAKE_MISSING. `threads send` fails while $T3_FAKE_BUSY exists. `env` advertises
# capabilities.freshContext when $T3_FAKE_FRESH is set; `--version` prints $T3_FAKE_CTL_VERSION (0.8.0). A `threads send
# --fresh` plays T3's fresh session (seen live on 0.1.9 … 0.1.15): exit 7 when $T3_FAKE_FRESH_RC7 is set; refused while
# $T3_FAKE_FRESH_REJECT exists (background work); accepted but no new session when $T3_FAKE_NOADOPT is set; else the old
# process ($T3_FAKE_LIVE, else the session the db maps the thread to; it owns current.md) ends with SessionEnd(other), a
# new process starts SessionStart(startup) of FRSn with T3CODE_THREAD_ID=<thread> (stdout to $T3_FAKE_TX/FRSn.ss, its
# pid to .ss.pid), and T3 records FRSn for the thread (prefix $T3_FAKE_FRESH_PREFIX instead of FRS when set).
mkdir -p "$TMP/bin"
cat > "$TMP/bin/t3ctl" <<'EOF2'
#!/bin/bash
echo "$*" >> "$T3_FAKE_LOG"
case "$1 $2" in
  "env ") [ -n "$T3_FAKE_VERSION" ] || { echo '{"error":{"code":"no_server"}}'; exit 3; }
          caps=""; [ -n "$T3_FAKE_FRESH" ] && caps=',"capabilities":{"freshContext":true}'
          echo "{\"serverVersion\":\"$T3_FAKE_VERSION\",\"supported\":true$caps}"; exit 0;;
  "--version ") echo "${T3_FAKE_CTL_VERSION-0.8.0}"; exit 0;;
  "projects ") echo "[{\"id\":\"P1\",\"workspaceRoot\":\"$T3_FAKE_ROOT\"}]"; exit 0;;
  "threads list") id="${4:-}"; st=idle; [ "$id" = "${T3_FAKE_MISSING:-}" ] && st=missing
                  echo "[{\"id\":\"$id\",\"modelSelection\":{\"instanceId\":\"${T3_FAKE_SEL_I:-claudeAgent}\",\"model\":\"${T3_FAKE_SEL_M:-claude-opus-5-5}\"},\"status\":\"$st\",\"title\":\"Title of $id\",\"projectId\":\"P1\",\"worktreePath\":\"${T3_FAKE_WT:-$T3_FAKE_ROOT}\"}]"; exit 0;;
  "threads wait") exit 0;;
  "models ") echo '[{"instanceId":"claudeAgent","provider":"Claude","model":"claude-opus-5-5","aliases":"opus,opus-5.5","effort":"low|medium*|high|xhigh|max"},
                    {"instanceId":"claudeAgent","provider":"Claude","model":"claude-sonnet-5-5","aliases":"sonnet,sonnet-5.5","effort":"low|medium*|high"},
                    {"instanceId":"claudeAgent","provider":"Claude","model":"claude-haiku-4-5","aliases":"","effort":""},
                    {"instanceId":"claudeAgent","provider":"Claude","model":"claude-fable-5-2","aliases":"fable,fable-5.2","effort":"low|high"},
                    {"instanceId":"claudeAgent","provider":"Claude","model":"claude-fable-5-1","aliases":"fable*,fable-5.1","effort":"low|high"},
                    {"instanceId":"claudeAgent","provider":"Claude","model":"claude-fable-5","aliases":"","effort":"low|high"},
                    {"instanceId":"claudeAgent","provider":"Claude","model":"claude-opus-5","aliases":"opus-5,claude-opus-5-0","effort":"low|high"},
                    {"instanceId":"claudeAgent","provider":"Claude","model":"claude-opus-4-8","aliases":"opus*,opus-4.8","effort":"low|high"},
                    {"instanceId":"claudeAgent","provider":"Claude","model":"claude-opus-4-7","aliases":"opus-4.7","effort":"low|high"},
                    {"instanceId":"claudeAgent","provider":"Claude","model":"claude-sonnet-5","aliases":"sonnet-5,claude-sonnet-5-0","effort":"low|high"},
                    {"instanceId":"claudeAgent","provider":"Claude","model":"claude-sonnet-4-6","aliases":"sonnet*,sonnet-4.6","effort":"low|high"},
                    {"instanceId":"codex","provider":"Codex","model":"gpt-6.2-sol","aliases":"","effort":"low|high"}]'; exit 0;;
  "threads send") [ -e "$T3_FAKE_BUSY" ] && { echo "thread is running" >&2; exit 1; }
                  case " $* " in *" --fresh "*)
                    [ -n "$T3_FAKE_FRESH_RC7" ] && { echo '{"error":{"code":"incompatible_server","message":"this T3 Code does not support fresh sessions"}}'; exit 7; }
                    # as t3ctl prints it against T3 0.1.10: the reason is nested inside the RPC error's message (seen live)
                    [ -e "$T3_FAKE_FRESH_REJECT" ] && { echo '{"error":{"code":"rpc_error","message":"orchestration.dispatchCommand failed: [{\"_tag\":\"Fail\",\"error\":{\"_tag\":\"OrchestrationV2DispatchCommandError\",\"commandId\":\"c-1\",\"commandType\":\"message.dispatch\",\"message\":\"The current session is still running background agents or commands, and a fresh session would end them. Wait for them to finish, or press Stop, then send the message again.\",\"detail\":\"The current session is still running background agents or commands, and a fresh session would end them. Wait for them to finish, or press Stop, then se","rpc":"orchestration.dispatchCommand"}}'; echo 't3ctl: orchestration.dispatchCommand failed: [{"_tag":"Fail" …' >&2; exit 1; };; esac
                  case " $* " in *" --stdin "*) cat > "$T3_FAKE_LOG.stdin"; { cat "$T3_FAKE_LOG.stdin"; echo; echo "--"; } >> "$T3_FAKE_LOG.sent";; esac
                  case " $* " in *" --fresh "*)
                    [ -n "$T3_FAKE_NOADOPT" ] && exit 0
                    tid="$3"; live="$(cat "$T3_FAKE_LIVE" 2>/dev/null)"
                    [ -n "$live" ] || live="$(sqlite3 "$HANDOFF_T3_DB" "select json_extract(payload_json,'\$.nativeThreadRef.nativeId') from orchestration_v2_projection_provider_threads where thread_id='$tid' order by updated_at desc limit 1")"
                    bash -c 'bash "$T3_FAKE_ROOT/bin/cpid.sh" > "$1"; printf "%s" "$2" | bash "$3" >/dev/null' _ "$T3_FAKE_ROOT/.claude/handoff/current.owner" "{\"reason\":\"other\",\"session_id\":\"$live\",\"transcript_path\":\"$T3_FAKE_TX/$live.jsonl\"}" "$T3_FAKE_SCR/handoff-sessionend.sh"
                    px="${T3_FAKE_FRESH_PREFIX:-FRS}"; n=$(( $(cat "$T3_FAKE_TX/.f$px" 2>/dev/null || echo 0) + 1 )); echo $n > "$T3_FAKE_TX/.f$px"; new="$px$n"; : > "$T3_FAKE_TX/$new.jsonl"
                    T3CODE_THREAD_ID="$tid" bash -c 'bash "$T3_FAKE_ROOT/bin/cpid.sh" > "$3.pid"; printf "%s" "$1" | bash "$2" > "$3"' _ "{\"source\":\"startup\",\"session_id\":\"$new\",\"transcript_path\":\"$T3_FAKE_TX/$new.jsonl\"}" "$T3_FAKE_SCR/handoff-sessionstart.sh" "$T3_FAKE_TX/$new.ss"
                    sqlite3 "$HANDOFF_T3_DB" "insert into orchestration_v2_projection_provider_threads values('$tid','2026-11-12T00:00:$(printf %02d $n)Z','{\"nativeThreadRef\":{\"nativeId\":\"$new\"}}')"
                    echo "$new" > "$T3_FAKE_LIVE"; exit 0;; esac
                  exit 0;;
esac
exit 0
EOF2
chmod +x "$TMP/bin/t3ctl"; export PATH="$TMP/bin:$PATH"
# cpid.sh: prints the CPID a hook started by the same parent computes (claude_pid walks up to a `claude` executable;
# when this suite runs inside Claude Code that is the outer claude, not the parent shell)
printf '#!/bin/bash\nsource "$T3_FAKE_SCR/handoff-lib.sh"; echo "$CPID"\n' > "$TMP/bin/cpid.sh"

# T3 Code (Beta) >= 0.1.0 state db: thread <-> Claude session via payload_json.nativeThreadRef.nativeId
V2T=orchestration_v2_projection_provider_threads
v2row() { sqlite3 "$HANDOFF_T3_DB" "insert into $V2T values('$1','${3:-2026-10-25T08:00:00Z}','{\"nativeThreadRef\":{\"nativeId\":\"$2\"}}');"; }
sqlite3 "$HANDOFF_T3_DB" "create table $V2T(thread_id text, updated_at text, payload_json text);"
v2row THREAD1 SID1

# shellcheck disable=SC1090
source "$SCR/handoff-lib.sh"
hook() { echo "$2" | bash "$SCR/$1"; }
big_transcript() { printf '%s\n' '{"type":"assistant","message":{"usage":{"input_tokens":5000}}}' > "$1"; }
# wait_for <grep -F pattern> <file> [secs]
wait_for() { local i=0; while [ $i -lt $((${3:-12}*4)) ]; do grep -qsF -- "$1" "$2" 2>/dev/null && return 0; sleep 0.25; i=$((i+1)); done; return 1; }
reset_fake() { rm -f "$T3_FAKE_LOG" "$T3_FAKE_LOG.stdin" "$T3_FAKE_LOG.sent" "$T3_FAKE_BUSY" "$T3_FAKE_LIVE"; }
mkdir -p "$TMP/tx"
full_doc() { printf '# Handoff\n## Goal\ng\n## Standing instructions\ns\n## Decisions log\nd\n## Current state\nc\n## In progress\ni\n## Next steps\nn\n## Key files & symbols\nk\n## Gotchas / dead ends\nx\n## Open questions for the user\no\n' > "$1"; }
stop_in() { echo "{\"transcript_path\":\"$T\",\"session_id\":\"$1\",\"stop_hook_active\":false}"; }

T="$TMP/t.jsonl"; big_transcript "$T"

# --- A. Stop at threshold in T3 mode: nudge goes out as its own turn, not as additionalContext ----
reset_fake; export T3CODE_THREAD_ID=THREAD1
OUT="$(hook handoff-stop.sh "$(stop_in SID1)")"
echo "$OUT" | grep -q additionalContext && bad "A: no additionalContext when the T3 turn is scheduled" "$OUT" || ok "A: no in-turn nudge"
echo "$OUT" | grep -q "separate T3 turn" && ok "A: systemMessage says separate turn" || bad "A: systemMessage" "$OUT"
grep -q "nudge scheduled for thread THREAD1 (matched by session id" "$LOG" && ok "A: helper resolved by session id" || bad "A: helper log" "$(tail -3 "$LOG")"
wait_for "threads send THREAD1 --stdin" "$T3_FAKE_LOG" && ok "A: t3ctl send --stdin called" || bad "A: t3ctl send not called" "$(cat "$T3_FAKE_LOG" 2>/dev/null)"
grep -q "threads wait THREAD1" "$T3_FAKE_LOG" && ok "A: waited for idle first" || bad "A: no wait"
grep -q '^\[handoff plugin\]' "$T3_FAKE_LOG.stdin" && grep -q "Write the handoff document" "$T3_FAKE_LOG.stdin" \
  && ok "A: nudge body carries the instruction" || bad "A: nudge body" "$(head -c 300 "$T3_FAKE_LOG.stdin" 2>/dev/null)"

# --- C. busy thread: nudge send fails, helper retries after the next idle -----------------------------
reset_fake; touch "$T3_FAKE_BUSY"; CLOG="$TMP/c.log"; echo "body" > "$TMP/n.txt"; export T3CODE_THREAD_ID=THREADC
v2row THREADC SIDC
bash "$SCR/t3.sh" "$TMP" "$CLOG" SIDC nudge "$TMP/n.txt" >/dev/null
wait_for "failed (thread busy?): thread is running; retrying" "$CLOG" 6 && ok "C: retry logged while busy" || bad "C: no retry" "$(tail -3 "$CLOG")"
rm -f "$T3_FAKE_BUSY"
wait_for "sent handoff nudge turn to THREADC" "$CLOG" 12 && ok "C: sent once the thread went idle" || bad "C: never sent" "$(tail -3 "$CLOG")"

# --- D. session re-check: thread remapped before the retry -> nothing done ----------------------------
reset_fake; touch "$T3_FAKE_BUSY"; DLOG="$TMP/d.log"
bash "$SCR/t3.sh" "$TMP" "$DLOG" SIDC nudge "$TMP/n.txt" >/dev/null
wait_for "failed (thread busy?): thread is running; retrying" "$DLOG" 6 >/dev/null
v2row THREADC OTHER 2026-10-25T09:00:00Z     # newer row wins
rm -f "$T3_FAKE_BUSY"
wait_for "now maps to session 'OTHER', not SIDC; handoff nudge NOT sent" "$DLOG" 12 && ok "D: remapped thread is left alone" || bad "D: re-check" "$(tail -3 "$DLOG")"

# --- E. dry-run resolves but never waits or sends -----------------------------------------------------
reset_fake; export T3CODE_THREAD_ID=THREADE
v2row THREADE SIDE; full_doc "$HD/sessions/SIDE.md"
R="$(HANDOFF_T3_DRYRUN=1 bash "$SCR/t3.sh" "$TMP" "$LOG" SIDE clear "$HD/sessions/SIDE.md")"
case "$R" in *"scheduled for thread THREADE"*) ok "E: dry-run reports the thread";; *) bad "E: dry-run output" "$R";; esac
sleep 1; grep -qsE "threads (send|wait) [A-Z]" "$T3_FAKE_LOG" && bad "E: dry-run must not act" "$(cat "$T3_FAKE_LOG")" || ok "E: dry-run only reads"
[ -e "$HD/state/SIDE.t3clear" ] && bad "E: dry-run leaves no state" || ok "E: dry-run leaves no state"

# --- F. unknown session / T3 off: Stop hook falls back to the in-turn nudge ---------------------------
reset_fake
OUT="$(hook handoff-stop.sh "$(stop_in SID9)")"
echo "$OUT" | grep -q additionalContext && ok "F: unknown session -> additionalContext fallback" || bad "F: fallback missing" "$OUT"
echo "$OUT" | grep -q "T3 turn not used: .*not found in T3 state db" && ok "F: fallback names the reason" || bad "F: reason" "$OUT"
OUT="$(HANDOFF_T3_AUTOCLEAR=false hook handoff-stop.sh "$(stop_in SID8)")"
echo "$OUT" | grep -q additionalContext && ! echo "$OUT" | grep -q "T3 turn" && ok "F: T3_AUTOCLEAR=false keeps the plain in-turn nudge" || bad "F: non-T3 path" "$OUT"
OUT="$(HANDOFF_T3_NUDGE_TURN=false hook handoff-stop.sh "$(stop_in SID7)")"
echo "$OUT" | grep -q "T3 turn not used: T3_NUDGE_TURN=false" && ok "F: T3_NUDGE_TURN=false -> in-turn nudge, reason named" || bad "F: T3_NUDGE_TURN=false" "$OUT"
grep -qsE "threads (send|wait) [A-Z]" "$T3_FAKE_LOG" && bad "F: fallback cases must not act" "$(cat "$T3_FAKE_LOG")" || ok "F: nothing sent in fallback cases"

# --- G. bad mode / missing files are refused up front --------------------------------------------------
R="$(bash "$SCR/t3.sh" "$TMP" "$LOG" SID1 bogus)"; case "$R" in *"unknown mode"*) ok "G: unknown mode refused";; *) bad "G: unknown mode" "$R";; esac
R="$(bash "$SCR/t3.sh" "$TMP" "$LOG" SID1 nudge "$TMP/nope.txt")"; case "$R" in *"missing or empty"*) ok "G: missing nudge file refused";; *) bad "G: missing file" "$R";; esac
R="$(bash "$SCR/t3.sh" "$TMP" "$LOG" SID1 clear "$TMP/nope.md")"; case "$R" in *"missing or empty"*) ok "G: missing handoff doc refused";; *) bad "G: missing doc" "$R";; esac

# --- H. /clear ancestor chain (sessions /cleared in place by plugin <= 0.5) ------------------------------
v2row THREADV2 V2A; export T3CODE_THREAD_ID=THREADV2
tombstone_set V2A 1 >/dev/null; tombstone_link V2A V2B >/dev/null; tombstone_set V2B 1 >/dev/null; tombstone_link V2B V2C >/dev/null
R="$(bash "$SCR/t3.sh" "$TMP" "$LOG" V2C check)"
case "$R" in *"V2C -> thread THREADV2 (idle, matched by pre-clear ancestor V2A, 2 /clear(s) back"*) ok "H: post-clear session resolved via tombstone chain";; *) bad "H: chain" "$R";; esac
R="$(bash "$SCR/t3.sh" "$TMP" "$LOG" V2Z check)"; case "$R" in *"not found in T3 state db statev2.sqlite"*) ok "H: unrelated session skipped";; *) bad "H: unrelated" "$R";; esac
[ "$(chain_tail V2A)" = "V2C" ] && ok "H: chain_tail follows to the newest session" || bad "H: chain_tail" "$(chain_tail V2A)"

# --- I. Stop hook: a skipped handoff does not latch; retried on the next Stop; a fresh session that never adopts is reported --
reset_fake; export T3CODE_THREAD_ID=THREAD6
full_doc "$HD/sessions/SID6.md"; state_set SID6 final_written_ctx 5000
OUT="$(hook handoff-stop.sh "$(stop_in SID6)")"
echo "$OUT" | grep -q "Automatic T3 handoff skipped" && ok "I: unknown session -> skipped" || bad "I: skip msg" "$OUT"
[ -z "$(state_get SID6 t3_clear)" ] && ok "I: not latched on skip" || bad "I: latched"
v2row THREAD6 SID6
export T3_FAKE_NOADOPT=1
hook handoff-stop.sh "$(stop_in SID6)" | grep -q "sends /handoff:resume to this thread in a fresh session" && ok "I: retried and scheduled on the next Stop" || bad "I: retry"
wait_for "handoff of THREAD6 failed: no fresh session adopted the handoff within 3s" "$LOG" 15 && ok "I: fresh session that never adopts is detected" || bad "I: fail log" "$(tail -3 "$LOG")"
unset T3_FAKE_NOADOPT
OUT="$(hook handoff-stop.sh "$(stop_in SID6)")"
echo "$OUT" | grep -q "automatic T3 handoff failed (no fresh session adopted" && echo "$OUT" | grep -q "/handoff:resume" && ok "I: later Stop reports the failure + manual path" || bad "I: failure msg" "$OUT"

# --- J. preflight: each broken moving part is refused with a reason naming it -----------------------------
chk() { bash "$SCR/t3.sh" "$TMP" "$TMP/j.log" "$@" 2>&1; }
R="$(chk "" check)"; RC=$?; [ $RC -eq 0 ] && case "$R" in "ok: T3 Code 0.1.10"*) true;; *) false;; esac && ok "J: check ok on a healthy setup" || bad "J: check ok" "rc=$RC $R"
R="$(HANDOFF_T3_DB="$TMP/nope.sqlite" chk SID1 check)"; case "$R" in *"not found; T3 automation needs T3 Code (Beta) >= 0.1.10: update T3 Code to 0.1.10 or later"*) ok "J: missing db named, requirement stated";; *) bad "J: missing db" "$R";; esac
mkdir -p "$TMP/oldhome/.t3/userdata"; touch "$TMP/oldhome/.t3/userdata/state.sqlite"
R="$(HOME="$TMP/oldhome" HANDOFF_T3_DB= chk SID1 check)"; RC=$?; [ $RC -eq 1 ] && case "$R" in *"only the legacy T3 db"*"T3 Code too old"*) true;; *) false;; esac && ok "J: legacy-only T3 called too old (rc=1)" || bad "J: legacy" "rc=$RC $R"
sqlite3 "$TMP/empty.sqlite" "create table x(a);"
R="$(HANDOFF_T3_DB="$TMP/empty.sqlite" chk SID1 check)"; case "$R" in *"has no table $V2T"*) ok "J: missing table named";; *) bad "J: table" "$R";; esac
sqlite3 "$TMP/cols.sqlite" "create table $V2T(thread_id text, updated_at text);"
R="$(HANDOFF_T3_DB="$TMP/cols.sqlite" chk SID1 check)"; case "$R" in *"lacks column payload_json"*) ok "J: missing column named";; *) bad "J: column" "$R";; esac
echo "not a db" > "$TMP/junk.sqlite"
R="$(HANDOFF_T3_DB="$TMP/junk.sqlite" chk SID1 check)"; case "$R" in *"cannot read T3 db"*) ok "J: corrupt db reported";; *) bad "J: junk" "$R";; esac
sqlite3 "$TMP/shape.sqlite" "create table $V2T(thread_id text, updated_at text, payload_json text); insert into $V2T values('T','x','{\"other\":1}');"
R="$(HANDOFF_T3_DB="$TMP/shape.sqlite" chk SID1 check)"; case "$R" in *"carry no payload_json.nativeThreadRef.nativeId"*) ok "J: payload shape change reported";; *) bad "J: shape" "$R";; esac
R="$(T3_FAKE_VERSION= chk SID1 check)"; case "$R" in *"not reachable via t3ctl within 5 s (no_server)"*) ok "J: T3 server down reported";; *) bad "J: no server" "$R";; esac
R="$(T3_FAKE_VERSION=0.1.9 chk SID1 check)"; RC=$?; [ $RC -eq 1 ] && case "$R" in "T3 Code 0.1.9 is too old: T3 automation needs T3 Code (Beta) >= 0.1.10: update T3 Code to 0.1.10 or later") true;; *) false;; esac && ok "J: T3 Code 0.1.9 refused: update to 0.1.10 or later (rc=1)" || bad "J: old version" "rc=$RC $R"
R="$(T3_FAKE_MISSING=THREAD1 chk SID1 check)"; case "$R" in *"does not know that thread"*) ok "J: thread unknown to T3 refused";; *) bad "J: missing thread" "$R";; esac
R="$(T3_FAKE_WT=/somewhere/else chk SID1 check)"; case "$R" in *"works in /somewhere/else, not in this project dir"*) ok "J: thread of another dir refused";; *) bad "J: other dir" "$R";; esac
R="$(PATH="/usr/bin:/bin" chk SID1 check)"; case "$R" in *"t3ctl not on PATH"*) ok "J: missing t3ctl named";; *) bad "J: t3ctl" "$R";; esac

# --- K. SessionStart: early warning when broken; stale-session note names where the work continues -------
OUT="$(hook handoff-sessionstart.sh '{"source":"startup","session_id":"SSK1"}')"
echo "$OUT" | grep -q "will not work" && bad "K: healthy setup must not warn" "$OUT" || ok "K: healthy -> no warning"
OUT="$(T3_FAKE_VERSION= hook handoff-sessionstart.sh '{"source":"resume","session_id":"SSK1"}')"
echo "$OUT" | jq -e '.systemMessage | test("will not work here \\(T3 Code server not reachable")' >/dev/null 2>&1 && ok "K: broken -> systemMessage names the reason" || bad "K: warn" "$OUT"
OUT="$(hook handoff-sessionstart.sh '{"source":"resume","session_id":"V2A"}')"
echo "$OUT" | grep -q 'claude --resume V2C' && ok "K: stale note names the newest session of the chain" || bad "K: chain tail" "$OUT"

# --- L. UserPromptSubmit: zombie of a /clear chain (plugin <= 0.5) -> blocked, recovered in a fresh session -------
reset_fake; export T3CODE_THREAD_ID=THREADV2 T3_FAKE_FRESH_PREFIX=LFR
OUT="$(hook handoff-userprompt.sh '{"session_id":"SIDC","prompt":"hi"}')"
[ -z "$OUT" ] && ! grep -q "userprompt" "$LOG" && ok "L: live session -> silent no-op" || bad "L: no-op" "$OUT"
OUT="$(HANDOFF_T3_AUTOCLEAR=false hook handoff-userprompt.sh '{"session_id":"V2A","prompt":"x"}')"
[ -z "$OUT" ] && ok "L: T3 off -> never blocks" || bad "L: off" "$OUT"
# chain V2A -> V2B -> V2C, T3 resumed V2A; newest handoff is V2B's; V2C's transcript has later messages
reset_fake; echo V2A > "$T3_FAKE_LIVE"; full_doc "$HD/sessions/V2B.md"; touch -t 202610250800 "$HD/sessions/V2B.md"; echo '{}' > "$TMP/tx/V2A.jsonl"
printf '%s\n' '{"type":"user","timestamp":"2026-10-25T09:00:00Z","message":{"role":"user","content":"please also bump the chart"}}' \
  '{"type":"assistant","timestamp":"2026-10-25T09:01:00Z","message":{"role":"assistant","content":[{"type":"text","text":"Bumped chart to 1.2.3."}]}}' \
  '{"type":"user","timestamp":"2026-10-25T09:02:00Z","message":{"role":"user","content":"<command-name>/clear</command-name>"}}' > "$TMP/tx/V2C.jsonl"
OUT="$(hook handoff-userprompt.sh "{\"session_id\":\"V2A\",\"prompt\":\"status?\",\"transcript_path\":\"$TMP/tx/V2A.jsonl\"}")"
echo "$OUT" | jq -e '.decision=="block" and (.reason|test("restoring it: /handoff:resume from the latest handoff"))' >/dev/null && ok "L: zombie prompt blocked with reason" || bad "L: block" "$OUT"
wait_for "handoff of THREADV2 to fresh session" "$LOG" && ok "L: fresh /handoff:resume sent" || bad "L: flow" "$(tail -5 "$LOG")"
REC="$HD/sessions/V2A.md"
grep -q "Recovery note" "$REC" && grep -q "## Goal" "$REC" && grep -q "please also bump the chart" "$REC" && ok "L: recovery handoff = newest chain doc + inlined digest" || bad "L: rec doc" "$(ls "$HD/sessions/")"
grep -q "please also bump the chart" "$HD/current.md" && ok "L: recovery handoff adopted by the fresh session" || bad "L: staged"
DIG="$HD/recovery/V2A-digest.md"
grep -q "Bumped chart to 1.2.3" "$DIG" && ! grep -q "command-name" "$DIG" && ok "L: digest has later user+assistant text, no command noise" || bad "L: digest" "$(cat "$DIG" 2>/dev/null)"
N="$(cat "$T3_FAKE_LIVE")"
[ ! -L "$TMP/tx/V2A.jsonl" ] && is_tombstoned V2A && [ "$(chain_tail V2A)" = "$N" ] && ok "L: no alias; V2A stays tombstoned, chain ends at the fresh session $N" || bad "L: chain" "$(chain_tail V2A)"
grep -q "^/handoff:resume This thread was just recovered" "$T3_FAKE_LOG.sent" && grep -q "status?" "$T3_FAKE_LOG.sent" && ok "L: /handoff:resume carries the user's message" || bad "L: resume args" "$(cat "$T3_FAKE_LOG.sent")"
OUT="$(hook handoff-userprompt.sh '{"session_id":"V2A","prompt":"again"}')"
echo "$OUT" | jq -e '.decision=="block" and (.reason|test("replaced Claude session"))' >/dev/null && ok "L: a later prompt into V2A is blocked (the thread maps to $N), not recovered twice" || bad "L: second prompt" "$OUT"
unset T3_FAKE_FRESH_PREFIX

# =====================================================================================================================
# 0.7: T3 Code >= 0.1.9 fresh sessions (freshContext). Same thread, new process: SessionEnd(other) of the old one,
# SessionStart(startup) of the new one; T3 records the new session id itself.
export T3_FAKE_FRESH=1
own() { cat "$HD/current.owner" 2>/dev/null; }

# --- M. preflight: fresh sessions are required (no /clear fallback since 0.12.0); each missing piece is named ----------
v2row THREADF SIDF
R="$(T3CODE_THREAD_ID=THREADF chk SIDF check)"; RC=$?; [ $RC -eq 0 ] && case "$R" in "ok: T3 Code 0.1.10; session SIDF -> thread THREADF (idle, matched by session id)") true;; *) false;; esac && ok "M: freshContext + thread env -> ok" || bad "M: fresh check" "rc=$RC $R"
R="$(T3CODE_THREAD_ID=THREADF chk "" check)"; case "$R" in "ok: T3 Code 0.1.10, statev2.sqlite readable, t3ctl 0.8.0 ready") ok "M: sid-less check ok";; *) bad "M: sid-less" "$R";; esac
R="$(T3_FAKE_FRESH= T3CODE_THREAD_ID=THREADF chk SIDF check)"; RC=$?; [ $RC -eq 1 ] && case "$R" in *"T3 Code 0.1.10 offers no fresh sessions (server capability freshContext)"*) true;; *) false;; esac && ok "M: no freshContext -> refused, reason named" || bad "M: no cap" "rc=$RC $R"
R="$(env -u T3CODE_THREAD_ID bash "$SCR/t3.sh" "$TMP" "$TMP/j.log" SIDF check)"; case "$R" in *"T3CODE_THREAD_ID not set in this process"*) ok "M: no thread env -> refused";; *) bad "M: no env" "$R";; esac
R="$(T3CODE_THREAD_ID=THREAD1 chk SIDF check)"; case "$R" in *"this process's T3CODE_THREAD_ID THREAD1 is not thread THREADF"*) ok "M: thread env of another thread -> refused";; *) bad "M: env mismatch" "$R";; esac
R="$(T3_FAKE_CTL_VERSION=0.7.1 T3CODE_THREAD_ID=THREADF chk SIDF check)"; case "$R" in *"t3ctl 0.7.1 has no send --fresh (needs >= 0.8.0; update t3ctl)"*) ok "M: old t3ctl -> refused";; *) bad "M: old t3ctl" "$R";; esac

# --- N. automatic handoff in a fresh session ------------------------------------------------------------------------
export T3CODE_THREAD_ID=THREADF
reset_fake; full_doc "$HD/sessions/SIDF.md"; state_set SIDF final_written_ctx 5000; echo '{"orig":"SIDF"}' > "$TMP/tx/SIDF.jsonl"
OUT="$(hook handoff-stop.sh "$(stop_in SIDF)")"
echo "$OUT" | grep -q "sends /handoff:resume to this thread in a fresh session" && ok "N: Stop says fresh session" || bad "N: Stop message" "$OUT"
wait_for "handoff of THREADF to fresh session FRS1 complete" "$LOG" && ok "N: fresh handoff done" || bad "N: flow" "$(grep '\[t3\]' "$LOG" | tail -5)"
grep -q "threads send THREADF --fresh --stdin" "$T3_FAKE_LOG" && [ "$(cat "$T3_FAKE_LOG.sent")" = "$(printf '/handoff:resume\n--')" ] && ok "N: exactly one send: /handoff:resume with --fresh" || bad "N: sends" "$(cat "$T3_FAKE_LOG" "$T3_FAKE_LOG.sent")"
[ ! -L "$TMP/tx/SIDF.jsonl" ] && [ ! -e "$TMP/tx/SIDF.jsonl.pre-handoff" ] && [ ! -e "$HD/state/aliased-by/FRS1" ] && ok "N: no alias, no symlink" || bad "N: alias made" "$(ls -la "$TMP/tx" | grep SIDF)"
grep -q "T3 records session FRS1 for thread THREADF" "$LOG" && ok "N: T3's record checked = the fresh session" || bad "N: record" "$(grep '\[t3\]' "$LOG" | tail -3)"
NP="$(cat "$TMP/tx/FRS1.ss.pid")"
[ "$(own)" = "$NP" ] && cmp -s "$HD/by-pid/$NP.md" "$HD/sessions/SIDF.md" && cmp -s "$HD/current.md" "$HD/sessions/SIDF.md" && ok "N: fresh session adopted the doc (by-pid/<new pid>, current.md, owner)" || bad "N: adopt" "owner=$(own) np=$NP $(head -2 "$HD/current.md")"
grep -q "adopted the handoff staged for T3 thread THREADF (from session SIDF)" "$LOG" && ok "N: adoption logged" || bad "N: adopt log"
[ ! -s "$TMP/tx/FRS1.ss" ] && ok "N: no 'invoke resume' note on the automatic path (its message is /handoff:resume)" || bad "N: note" "$(cat "$TMP/tx/FRS1.ss")"
[ ! -e "$HD/by-thread/THREADF.md" ] && ls "$HD/by-thread/consumed/" | grep -q '^THREADF-' && [ ! -e "$HD/state/t3-fresh/THREADF" ] && ok "N: per-thread doc consumed, marker gone" || bad "N: consume" "$(ls -R "$HD/by-thread" "$HD/state/t3-fresh" 2>&1)"
is_tombstoned SIDF && [ "$(tombstone_get SIDF continued_by)" = "FRS1" ] && ok "N: old session tombstoned -> FRS1" || bad "N: tombstone" "$(cat "$HD/state/tombstones/SIDF.json" 2>/dev/null)"
[ "$(cat "$HD/state/SIDF.t3clear")" = "done:FRS1" ] && ok "N: outcome done" || bad "N: outcome" "$(cat "$HD/state/SIDF.t3clear")"
# next window in FRS1: resolved by its own session id, nudged for sessions/FRS1.md
reset_fake; echo FRS1 > "$T3_FAKE_LIVE"
OUT="$(hook handoff-stop.sh "$(stop_in FRS1)")"
wait_for "threads send THREADF --stdin" "$T3_FAKE_LOG" && grep -q "Write the handoff document with the Write tool to $HD/sessions/FRS1.md" "$T3_FAKE_LOG.stdin" && ok "N: next window nudges for sessions/FRS1.md" || bad "N: next window" "$OUT"
grep -q "nudge scheduled for thread THREADF (matched by session id, session FRS1)" "$LOG" && ok "N: fresh session resolved by its own id" || bad "N: resolve" "$(grep '\[t3\]' "$LOG" | tail -2)"
# T3 respawns the thread: --resume FRS1 (live), a resume of SIDF would be the stale one
OUT="$(hook handoff-sessionstart.sh '{"source":"resume","session_id":"FRS1"}')"; echo "$OUT" | grep -q STOP && bad "N: respawn of FRS1 is live" "$OUT" || ok "N: respawn of the fresh session is live"
OUT="$(hook handoff-sessionstart.sh '{"source":"resume","session_id":"SIDF"}')"; echo "$OUT" | grep -q "STOP.*claude --resume FRS1" && ok "N: resume of the old session is stopped, names FRS1" || bad "N: zombie" "$OUT"
# second handoff, from FRS1: FRS2, tombstone chain SIDF -> FRS1 -> FRS2
reset_fake; echo FRS1 > "$T3_FAKE_LIVE"; full_doc "$HD/sessions/FRS1.md"; state_set FRS1 final_written_ctx 5000
hook handoff-stop.sh "$(stop_in FRS1)" >/dev/null
wait_for "handoff of THREADF to fresh session FRS2 complete" "$LOG" && [ "$(chain_tail SIDF)" = "FRS2" ] && ok "N: second fresh handoff, chain SIDF -> FRS1 -> FRS2" || bad "N: second" "$(grep '\[t3\]' "$LOG" | tail -3)"
# /handoff:now from FRS2 with a model, effort and note (the fake t3ctl has no model list: armed unchecked)
reset_fake; echo FRS2 > "$T3_FAKE_LIVE"
OUT="$(hook handoff-userprompt.sh '{"session_id":"FRS2","prompt":"/handoff:now sonnet high then run the e2e suite"}')"
echo "$OUT" | grep -q "manual handoff armed (model claude-sonnet-5-5, effort high)" && echo "$OUT" | grep -q "sessions/FRS2.md" && ok "N: /handoff:now armed" || bad "N: /handoff:now arm" "$OUT"
full_doc "$HD/sessions/FRS2.md"
OUT="$(hook handoff-stop.sh "$(stop_in FRS2)")"
wait_for "handoff of THREADF to fresh session FRS3 complete" "$LOG" && ok "N: /handoff:now -> fresh session FRS3" || bad "N: /handoff:now flow" "$OUT $(grep '\[t3\]' "$LOG" | tail -3)"
grep -q "threads send THREADF --fresh -m claudeAgent/claude-sonnet-5-5 -e high --stdin" "$T3_FAKE_LOG" && grep -q "then run the e2e suite" "$T3_FAKE_LOG.sent" && ok "N: fresh send carries -m/-e and the note" || bad "N: /handoff:now send" "$(cat "$T3_FAKE_LOG" "$T3_FAKE_LOG.sent")"

# --- N2. /handoff:now model resolution (t3.sh model) against the fake catalog -------------------------------------------
mres() { T3CODE_THREAD_ID=THREADF T3CTL_CONFIG_DIR="$TMP/t3cfg" bash "$SCR/t3.sh" "$TMP" "$LOG" X model "$1" "$2"; }
mkdir -p "$TMP/t3cfg"; echo '{"modelAliases":{"quick":"claude-haiku-4-5"}}' > "$TMP/t3cfg/config.json"
[ "$(mres sonnet "")" = "ok claudeAgent/claude-sonnet-5-5 -" ] && ok "N2: catalog alias" || bad "N2: alias" "$(mres sonnet "")"
[ "$(mres claude_sonnet_5.5 low)" = "ok claudeAgent/claude-sonnet-5-5 low" ] && ok "N2: normalized slug (._ -> -)" || bad "N2: norm" "$(mres claude_sonnet_5.5 low)"
[ "$(mres quick "")" = "ok claudeAgent/claude-haiku-4-5 -" ] && ok "N2: user t3ctl alias" || bad "N2: user alias" "$(mres quick "")"
[ "$(mres "" max)" = "ok - max" ] && ok "N2: effort only, checked against the thread's model" || bad "N2: effort only" "$(mres "" max)"
mres "" ultra | grep -q '^error: effort "ultra" is not offered by claude-opus-5-5' && ok "N2: bad effort for the thread's model" || bad "N2: bad effort" "$(mres "" ultra)"
mres sonnet max | grep -q '^error: effort "max" is not offered by claude-sonnet-5-5' && ok "N2: bad effort for the new model" || bad "N2: bad effort new" "$(mres sonnet max)"
mres gpt-6.2-sol "" | grep -q "^error: gpt-6.2-sol runs on provider Codex" && ok "N2: other provider refused" || bad "N2: provider" "$(mres gpt-6.2-sol "")"
mres nope "" | grep -q '^error: unknown model "nope"' && ok "N2: unknown model" || bad "N2: unknown" "$(mres nope "")"
# family [major[.minor]] (manual_parse joins "opus 4.8" to opus-4.8): bare family = newest, major = newest of that series
# (wins over T3's opus-5 = 5.0 alias), major.minor = exact
for c in "opus claude-opus-5-5" "opus5 claude-opus-5-5" "opus-5 claude-opus-5-5" "opus4 claude-opus-4-8" "opus-4 claude-opus-4-8" \
         "opus-4.8 claude-opus-4-8" "opus4.8 claude-opus-4-8" "Opus-4.7 claude-opus-4-7" "opus-5.0 claude-opus-5" "claude-opus-5-0 claude-opus-5" \
         "fable claude-fable-5-2" "fable5 claude-fable-5-2" "fable-5.1 claude-fable-5-1" "fable-5.0 claude-fable-5" \
         "sonnet claude-sonnet-5-5" "sonnet5 claude-sonnet-5-5" "sonnet-5 claude-sonnet-5-5" "sonnet-5.5 claude-sonnet-5-5" \
         "sonnet-5.0 claude-sonnet-5" "sonnet4 claude-sonnet-4-6" "sonnet-4.6 claude-sonnet-4-6"; do
  set -- $c; [ "$(mres "$1" "")" = "ok claudeAgent/$2 -" ] && ok "N2: $1 -> $2" || bad "N2: $1" "$(mres "$1" "")"
done
mres opus-4.9 "" | grep -q '^error: unknown model "opus-4.9"' && ok "N2: missing minor version is unknown" || bad "N2: opus-4.9" "$(mres opus-4.9 "")"
mres sonnet-4.5 "" | grep -q '^error: unknown model "sonnet-4.5"' && ok "N2: sonnet-4.5 unknown" || bad "N2: sonnet-4.5" "$(mres sonnet-4.5 "")"
mres opus3 "" | grep -q '^error: unknown model "opus3"' && ok "N2: missing series is unknown" || bad "N2: opus3" "$(mres opus3 "")"
[ "$(mres claude-haiku-4-5 xhigh)" = "ok claudeAgent/claude-haiku-4-5 xhigh" ] && ok "N2: model without an effort list: effort left to T3" || bad "N2: no list" "$(mres claude-haiku-4-5 xhigh)"

# --- N3. Codex: model resolution without T3CODE_THREAD_ID (thread from the db by session id); -m/-e on the fresh send ---
v2row THREADX CODEXSID
xres() { env -u T3CODE_THREAD_ID HANDOFF_AGENT=codex T3_FAKE_SEL_I=codex T3_FAKE_SEL_M=gpt-6.2-sol T3CTL_CONFIG_DIR="$TMP/t3cfg" bash "$SCR/t3.sh" "$TMP" "$LOG" CODEXSID model "$1" "$2"; }
[ "$(xres gpt-6.2-sol high)" = "ok codex/gpt-6.2-sol high" ] && ok "N3: codex model resolved on the codex thread" || bad "N3: codex model" "$(xres gpt-6.2-sol high)"
[ "$(xres gpt_6.2_sol "")" = "ok codex/gpt-6.2-sol -" ] && ok "N3: codex slug normalized" || bad "N3: codex norm" "$(xres gpt_6.2_sol "")"
xres "" max | grep -q '^error: effort "max" is not offered by gpt-6.2-sol' && ok "N3: effort checked against the codex thread's model" || bad "N3: codex effort" "$(xres "" max)"
xres sonnet "" | grep -q "^error: claude-sonnet-5-5 runs on provider Claude, this thread on codex" && ok "N3: claude model refused on a codex thread" || bad "N3: provider" "$(xres sonnet "")"
reset_fake; rm -f "$T3_FAKE_LIVE"; echo "# doc" > "$TMP/codex-doc.md"; echo "the note" > "$TMP/codex-note.txt"
R="$(env -u T3CODE_THREAD_ID HANDOFF_AGENT=codex HANDOFF_FRESH_MODEL=codex/gpt-6.2-sol HANDOFF_FRESH_EFFORT=high HANDOFF_RESUME_ARGS="$TMP/codex-note.txt" bash "$SCR/t3.sh" "$TMP" "$LOG" CODEXSID clear "$TMP/codex-doc.md")"
echo "$R" | grep -q "document sent as a fresh session, model codex/gpt-6.2-sol effort high" && ok "N3: codex handoff scheduled with model/effort" || bad "N3: codex schedule" "$R"
wait_for "codex handoff of THREADX to fresh session" "$LOG" 8 && ok "N3: codex fresh session recorded" || bad "N3: codex fresh" "$(grep '\[t3\]' "$LOG" | tail -3)"
grep -q "threads send THREADX --fresh -m codex/gpt-6.2-sol -e high --stdin" "$T3_FAKE_LOG" && ok "N3: codex fresh send carries -m/-e" || bad "N3: codex -m/-e" "$(grep 'threads send THREADX' "$T3_FAKE_LOG")"
grep -q "the note" "$T3_FAKE_LOG.sent" && ok "N3: note appended to the inline document" || bad "N3: note" "$(tail -5 "$T3_FAKE_LOG.sent")"

# --- O. fresh send refused while background work runs: retried, then named ---------------------------------------
v2row THREADG SIDG; export T3CODE_THREAD_ID=THREADG
reset_fake; rm -f "$T3_FAKE_LIVE"; touch "$TMP/freject"; export T3_FAKE_FRESH_REJECT="$TMP/freject"
full_doc "$HD/sessions/SIDG.md"; state_set SIDG final_written_ctx 5000
hook handoff-stop.sh "$(stop_in SIDG)" >/dev/null
wait_for "fresh /handoff:resume to THREADG failed (thread busy?): The current session is still running background agents" "$LOG" 8 && ok "O: background-work refusal logged, retrying" || bad "O: retry" "$(grep '\[t3\]' "$LOG" | tail -3)"
wait_for "asked the agent in THREADG to end its background work" "$LOG" 4 && ok "O: agent asked to end its background work" || bad "O: ask" "$(grep '\[t3\]' "$LOG" | tail -3)"
grep -qx "threads send THREADG --stdin" "$T3_FAKE_LOG" && grep -q "^\[handoff plugin\] The handoff document is written and staged, but T3 Code will not start the fresh session" "$T3_FAKE_LOG.sent" \
  && ok "O: the ask is a normal turn (no --fresh) naming the blocker" || bad "O: ask send" "$(cat "$T3_FAKE_LOG")"
i=0; while [ "$(grep -c "fresh /handoff:resume to THREADG failed" "$LOG")" -lt 2 ] && [ $i -lt 40 ]; do sleep 0.25; i=$((i+1)); done
[ "$(grep -c "asked the agent in THREADG to end its background work" "$LOG")" = 1 ] && [ "$(grep -cx "threads send THREADG --stdin" "$T3_FAKE_LOG")" = 1 ] && ok "O: asked once, not on every refusal" || bad "O: ask once" "$(grep -c "asked the agent" "$LOG")"
rm -f "$TMP/freject"
wait_for "handoff of THREADG to fresh session" "$LOG" 15 && ok "O: sent once the background work ended" || bad "O: never sent" "$(grep '\[t3\]' "$LOG" | tail -3)"
# refusal that never ends: outcome names it, marker removed, later Stop reports it
v2row THREADH2 SIDH2; export T3CODE_THREAD_ID=THREADH2
reset_fake; rm -f "$T3_FAKE_LIVE"; touch "$TMP/freject"
full_doc "$HD/sessions/SIDH2.md"; state_set SIDH2 final_written_ctx 5000
HANDOFF_T3_SEND_TIMEOUT=3 hook handoff-stop.sh "$(stop_in SIDH2)" >/dev/null
wait_for "handoff of THREADH2 failed: /handoff:resume in a fresh session not sent: gave up after 3s, last refusal: The current session is still running background agents" "$LOG" 12 && ok "O: persistent refusal -> named failure" || bad "O: giveup" "$(grep '\[t3\]' "$LOG" | tail -3)"
[ ! -e "$HD/state/t3-fresh/THREADH2" ] && ok "O: auto marker removed on failure" || bad "O: marker left"
grep -q "Stop this session's background agents/commands first: T3 refuses a fresh session (the composer's /clear too)" "$HD/state/SIDH2.t3clear" && ok "O: failure names the fix (stop background work first)" || bad "O: failure hint" "$(cat "$HD/state/SIDH2.t3clear")"
OUT="$(hook handoff-stop.sh "$(stop_in SIDH2)")"; echo "$OUT" | grep -q "automatic T3 handoff failed (/handoff:resume in a fresh session not sent: gave up" && ok "O: next Stop reports it + manual path" || bad "O: report" "$OUT"
rm -f "$TMP/freject"; unset T3_FAKE_FRESH_REJECT
# exit 7 (incompatible) is not retried
v2row THREADI7 SIDI7; export T3CODE_THREAD_ID=THREADI7; reset_fake; rm -f "$T3_FAKE_LIVE"
full_doc "$HD/sessions/SIDI7.md"; state_set SIDI7 final_written_ctx 5000
T3_FAKE_FRESH_RC7=1 hook handoff-stop.sh "$(stop_in SIDI7)" >/dev/null
wait_for "handoff of THREADI7 failed: /handoff:resume in a fresh session not sent: T3 refused: this T3 Code does not support fresh sessions" "$LOG" 6 && ok "O: incompatible server -> immediate named failure" || bad "O: rc7" "$(grep '\[t3\]' "$LOG" | tail -3)"

# --- P. manual T3 path: composer /clear (arms freshContext) + /handoff:resume, base layer only -----------------------
export T3CODE_THREAD_ID=THREADM; reset_fake
full_doc "$HD/sessions/SIDM.md"; echo "manual marker M" >> "$HD/sessions/SIDM.md"; state_set SIDM final_written_ctx 5000
OUT="$(HANDOFF_T3_AUTOCLEAR=false hook handoff-stop.sh "$(stop_in SIDM)")"
echo "$OUT" | grep -q "Type /clear, then /handoff:resume" && [ -s "$HD/by-thread/THREADM.md" ] && jq -e '.sid=="SIDM"' "$HD/by-thread/THREADM.json" >/dev/null && ok "P: staged per thread (with the staging session)" || bad "P: stage" "$OUT"
# T3 detaches the old process: SessionEnd(other) as the owner of current.md -> the 0.6 reset that broke it
HANDOFF_T3_AUTOCLEAR=false bash -c 'bash "$T3_FAKE_ROOT/bin/cpid.sh" > "$1"; printf "%s" "$2" | bash "$3" >/dev/null' _ "$HD/current.owner" '{"reason":"other","session_id":"SIDM"}' "$SCR/handoff-sessionend.sh"
grep -q "(none)" "$HD/current.md" && ok "P: (old process reset current.md, as live on 0.1.9)" || bad "P: reset precondition" "$(head -3 "$HD/current.md")"
OUT="$(HANDOFF_T3_AUTOCLEAR=false bash -c 'bash "$T3_FAKE_ROOT/bin/cpid.sh" > "$1"; printf "%s" "$2" | bash "$3"' _ "$TMP/m.pid" '{"source":"startup","session_id":"NEWM"}' "$SCR/handoff-sessionstart.sh")"
MP="$(cat "$TMP/m.pid")"
grep -q "manual marker M" "$HD/by-pid/$MP.md" && grep -q "manual marker M" "$HD/current.md" && [ "$(own)" = "$MP" ] && ok "P: fresh session adopted the doc" || bad "P: adopt" "$(ls "$HD/by-pid") $(head -2 "$HD/current.md")"
echo "$OUT" | grep -q "invoke the handoff:resume skill" && ok "P: manual path gets the 'invoke resume' note" || bad "P: note" "$OUT"
is_tombstoned SIDM && [ "$(tombstone_get SIDM continued_by)" = "NEWM" ] && ok "P: old session tombstoned -> NEWM" || bad "P: tombstone"
# the resume skill's loader: by-pid of its claude process, else the thread's staged doc, else current.md
LOADER="$(sed -n 's/^!`\(.*\)`$/\1/p' "$DIR/skills/resume/SKILL.md")"
full_doc "$HD/by-thread/THREADM.md"; echo "loader marker" >> "$HD/by-thread/THREADM.md"
OUT="$(CLAUDE_PROJECT_DIR="$TMP" bash -c "$LOADER")"; echo "$OUT" | grep -q "loader marker" && ok "P: resume loader falls back to the thread's staged doc" || bad "P: loader" "$OUT"
rm -f "$HD/by-thread/THREADM.md"
OUT="$(CLAUDE_PROJECT_DIR="$TMP" bash -c "$LOADER")"; echo "$OUT" | grep -q "manual marker M" && ok "P: …else current.md" || bad "P: loader current" "$OUT"
# outside T3 (plain CLI) a startup adopts nothing; another thread's startup adopts nothing
full_doc "$HD/by-thread/THREADM.md"; echo '{"sid":"SIDM2"}' > "$HD/by-thread/THREADM.json"
OUT="$(env -u T3CODE_THREAD_ID HANDOFF_T3_AUTOCLEAR=false bash "$SCR/handoff-sessionstart.sh" <<<'{"source":"startup","session_id":"CLIX"}')"
[ -s "$HD/by-thread/THREADM.md" ] && ! echo "$OUT" | grep -q "invoke the handoff" && ok "P: CLI startup adopts nothing" || bad "P: cli" "$OUT"
OUT="$(T3CODE_THREAD_ID=OTHERT HANDOFF_T3_AUTOCLEAR=false bash "$SCR/handoff-sessionstart.sh" <<<'{"source":"startup","session_id":"OTX"}')"
[ -s "$HD/by-thread/THREADM.md" ] && ! is_tombstoned SIDM2 && ok "P: other thread's startup adopts nothing" || bad "P: other thread" "$OUT"
OUT="$(HANDOFF_T3_AUTOCLEAR=false bash "$SCR/handoff-sessionstart.sh" <<<'{"source":"resume","session_id":"RSX"}')"
[ -s "$HD/by-thread/THREADM.md" ] && ok "P: a resume (respawn) adopts nothing" || bad "P: resume"
rm -f "$HD/by-thread/THREADM."*

# --- Q. an in-process /clear (Claude side) and compact consume the per-thread doc ------------------------------------
v2row THREADQ SIDQ; export T3CODE_THREAD_ID=THREADQ; reset_fake; echo '{}' > "$TMP/tx/SIDQ.jsonl"
full_doc "$HD/sessions/SIDQ.md"
hook handoff-sessionend.sh "{\"reason\":\"clear\",\"session_id\":\"SIDQ\",\"transcript_path\":\"$TMP/tx/SIDQ.jsonl\"}" >/dev/null
[ -s "$HD/by-thread/THREADQ.md" ] && ok "Q: SessionEnd(clear) stages the doc per thread too" || bad "Q: stage" "$(ls "$HD/by-thread")"
hook handoff-sessionstart.sh "{\"source\":\"clear\",\"session_id\":\"CLRQ\",\"transcript_path\":\"$TMP/tx/CLRQ.jsonl\"}" >/dev/null
[ ! -e "$HD/by-thread/THREADQ.md" ] && grep -q "dropped staged doc of thread THREADQ (clear in pid" "$LOG" && ok "Q: SessionStart(clear) drops the per-thread doc" || bad "Q: drop" "$(ls "$HD/by-thread")"
[ ! -L "$TMP/tx/SIDQ.jsonl" ] && [ ! -e "$HD/state/aliased-by/CLRQ" ] && [ "$(tombstone_get SIDQ continued_by)" = CLRQ ] && ! grep -q "threads send" "$T3_FAKE_LOG" 2>/dev/null && ok "Q: /clear links SIDQ -> CLRQ; no alias, nothing sent" || bad "Q: alias" "$(ls -la "$TMP/tx" | grep SIDQ)"
full_doc "$HD/by-thread/THREADQ.md"
hook handoff-sessionstart.sh '{"source":"compact","session_id":"CLRQ"}' >/dev/null
[ ! -e "$HD/by-thread/THREADQ.md" ] && ok "Q: compact drops it too" || bad "Q: compact"

# --- R. recovery of a stale thread uses the fresh flow where available ----------------------------------------------
v2row THREADR RZ1; export T3CODE_THREAD_ID=THREADR; reset_fake; echo RZ1 > "$T3_FAKE_LIVE"
tombstone_set RZ1 1 >/dev/null; tombstone_link RZ1 RZ2 >/dev/null; full_doc "$HD/sessions/RZ2.md"; echo '{}' > "$TMP/tx/RZ1.jsonl"
OUT="$(hook handoff-userprompt.sh "{\"session_id\":\"RZ1\",\"prompt\":\"where are we?\",\"transcript_path\":\"$TMP/tx/RZ1.jsonl\"}")"
echo "$OUT" | jq -e '.decision=="block"' >/dev/null && ok "R: stale prompt blocked" || bad "R: block" "$OUT"
grep -q "recovering thread THREADR .*in a fresh session" "$LOG" && ok "R: recovery picks the fresh flow" || bad "R: flow" "$(grep '\[t3\]' "$LOG" | tail -2)"
wait_for "handoff of THREADR to fresh session" "$LOG" && ok "R: recovered into a fresh session" || bad "R: recover" "$(grep '\[t3\]' "$LOG" | tail -3)"
N="$(cat "$T3_FAKE_LIVE")"
grep -q "^/handoff:resume This thread was just recovered" "$T3_FAKE_LOG.sent" && grep -q "where are we?" "$T3_FAKE_LOG.sent" && ! grep -q "^/clear" "$T3_FAKE_LOG.sent" && ok "R: one fresh /handoff:resume carrying the user's message" || bad "R: sends" "$(cat "$T3_FAKE_LOG.sent")"
[ ! -L "$TMP/tx/RZ1.jsonl" ] && is_tombstoned RZ1 && [ "$(chain_tail RZ1)" = "$N" ] && ok "R: no alias; stale session stays tombstoned, chain ends at $N" || bad "R: state" "$(chain_tail RZ1)"
grep -q "Recovery note" "$HD/current.md" && ok "R: the fresh session loads the recovery doc" || bad "R: doc" "$(head -3 "$HD/current.md")"
unset T3CODE_THREAD_ID

# =====================================================================================================================
# 0.12.0: T3 Code >= 0.1.10 required (it records the session a Claude-side /clear starts, #35054); no alias code.
# --- S. version gate of the preflight ---------------------------------------------------------------------------------
export T3CODE_THREAD_ID=THREADF
for c in 0.1.10:ok 0.1.11:ok 0.1.15:ok 0.2.0:ok 1.0.0:ok 0.1.10-nightly.20261117.10:ok 0.1.16-nightly.20261208.1:ok \
         0.1.9:old 0.1.2:old 0.0.9:old 0.1.9-nightly.20261101.1:old; do
  v="${c%%:*}"; want="${c##*:}"; R="$(T3_FAKE_VERSION="$v" chk "" check)"; RC=$?
  case "$RC:$R" in "0:ok: T3 Code $v,"*) got=ok;; "1:T3 Code $v is too old: "*"update T3 Code to 0.1.10 or later") got=old;; *) got="?? rc=$RC $R";; esac
  [ "$got" = "$want" ] && ok "S: T3 $v -> $want" || bad "S: T3 $v -> want $want" "$got"
done
# T3 0.1.9: no T3 auto-handoff at all; the Stop names the reason, nothing is sent; SessionStart warns early
v2row THREADS9 SIDS9; export T3CODE_THREAD_ID=THREADS9; reset_fake
OUT="$(T3_FAKE_VERSION=0.1.9 hook handoff-stop.sh "$(stop_in SIDS9)")"
echo "$OUT" | grep -q "T3 turn not used: T3 Code 0.1.9 is too old: .*update T3 Code to 0.1.10 or later" && echo "$OUT" | grep -q additionalContext && ok "S: 0.1.9 -> in-turn nudge, reason named" || bad "S: 0.1.9 nudge" "$OUT"
full_doc "$HD/sessions/SIDS9.md"
OUT="$(T3_FAKE_VERSION=0.1.9 hook handoff-stop.sh "$(stop_in SIDS9)")"
echo "$OUT" | grep -q "Automatic T3 handoff skipped (T3 Code 0.1.9 is too old: .*update T3 Code to 0.1.10 or later; clear skipped); type /clear, then /handoff:resume" && ok "S: 0.1.9 -> handoff skipped, manual path, reason named" || bad "S: 0.1.9 skip" "$OUT"
[ -z "$(state_get SIDS9 t3_clear)" ] && ! grep -qsE "threads (send|wait) " "$T3_FAKE_LOG" && ok "S: 0.1.9 -> nothing sent, not latched" || bad "S: 0.1.9 sent" "$(cat "$T3_FAKE_LOG")"
OUT="$(T3_FAKE_VERSION=0.1.9 hook handoff-sessionstart.sh '{"source":"startup","session_id":"SSS9"}')"
echo "$OUT" | jq -e '.systemMessage | test("will not work here \\(T3 Code 0.1.9 is too old: .*update T3 Code to 0.1.10 or later\\)")' >/dev/null 2>&1 && ok "S: 0.1.9 -> SessionStart warns with the reason" || bad "S: 0.1.9 warn" "$OUT"
OUT="$(env -u T3CODE_THREAD_ID T3_FAKE_VERSION=0.1.9 HANDOFF_T3_AUTOCLEAR=false __CFBundleIdentifier= bash "$SCR/handoff-sessionstart.sh" <<<'{"source":"startup","session_id":"CLI9"}')"
[ -z "$OUT" ] && ok "S: plain CLI (T3_AUTOCLEAR off) unaffected" || bad "S: cli" "$OUT"

# --- T. Claude-side /clear inside a T3 thread: T3 >= 0.1.10 runs the next turn in a new process resuming the new
# session; the per-session copy (by-session) carries the doc there. No alias, no symlink.
export T3CODE_THREAD_ID=THREADT; v2row THREADT SIDT; reset_fake; echo '{"orig":"SIDT"}' > "$TMP/tx/SIDT.jsonl"
full_doc "$HD/sessions/SIDT.md"; echo "T marker" >> "$HD/sessions/SIDT.md"
hook handoff-sessionend.sh "{\"reason\":\"clear\",\"session_id\":\"SIDT\",\"transcript_path\":\"$TMP/tx/SIDT.jsonl\"}" >/dev/null
OUT="$(hook handoff-sessionstart.sh "{\"source\":\"clear\",\"session_id\":\"NT\",\"transcript_path\":\"$TMP/tx/NT.jsonl\"}")"
echo "$OUT" | grep -q "invoke the handoff:resume skill" && ok "T: post-/clear session told to resume" || bad "T: note" "$OUT"
[ -s "$HD/by-session/NT.md" ] && is_tombstoned SIDT && [ "$(tombstone_get SIDT continued_by)" = NT ] && ok "T: per-session copy kept; SIDT tombstoned -> NT" || bad "T: clear" "$(ls "$HD/by-session" 2>&1)"
[ ! -L "$TMP/tx/SIDT.jsonl" ] && [ ! -e "$TMP/tx/SIDT.jsonl.pre-handoff" ] && [ ! -e "$HD/state/aliased-by/NT" ] && ! grep -q "alias" "$LOG" && ok "T: no symlink, no alias state, no alias step" || bad "T: alias" "$(ls -la "$TMP/tx" | grep SIDT)"
v2row THREADT NT 2026-11-18T00:00:00Z
bash -c 'bash "$T3_FAKE_ROOT/bin/cpid.sh" > "$1"; printf "%s" "$2" | bash "$3" >/dev/null' _ "$TMP/tx/NT.rs.pid" '{"source":"resume","session_id":"NT"}' "$SCR/handoff-sessionstart.sh"
RP="$(cat "$TMP/tx/NT.rs.pid" 2>/dev/null)"
[ -n "$RP" ] && grep -q "T marker" "$HD/by-pid/$RP.md" && grep -q "T marker" "$HD/current.md" && [ "$(own)" = "$RP" ] && ok "T: the replacement process adopted the doc (by-pid/<new pid>, current.md, owner)" || bad "T: adopt" "rp=$RP owner=$(own) $(head -2 "$HD/current.md")"
grep -q "adopted the handoff staged at the /clear of session NT" "$LOG" && [ ! -e "$HD/by-session/NT.md" ] && ok "T: adoption logged, per-session copy consumed" || bad "T: by-session" "$(ls "$HD/by-session" 2>&1)"
# per-session copy: dropped by the first Stop when that turn ran in-process; a resume without one adopts nothing
mkdir -p "$HD/by-session"; full_doc "$HD/by-session/BSX.md"
hook handoff-stop.sh "$(stop_in BSX)" >/dev/null; [ ! -e "$HD/by-session/BSX.md" ] && ok "T: first Stop drops the per-session copy" || bad "T: stop drop"
hook handoff-sessionstart.sh '{"source":"resume","session_id":"BSY"}' >/dev/null
! grep -q "staged at the /clear of session BSY" "$LOG" && ok "T: a resume without a per-session copy adopts nothing" || bad "T: resume adopt"
# outside T3 (no thread env) SessionStart(clear) keeps no per-session copy
echo "OLDCLI" > "$HD/state/pid-cleared/$(bash "$TMP/bin/cpid.sh")"; full_doc "$HD/by-pid/$(bash "$TMP/bin/cpid.sh").md"
env -u T3CODE_THREAD_ID HANDOFF_T3_AUTOCLEAR=false bash "$SCR/handoff-sessionstart.sh" <<<'{"source":"clear","session_id":"CLICLR"}' >/dev/null
[ ! -e "$HD/by-session/CLICLR.md" ] && ok "T: CLI /clear keeps no per-session copy" || bad "T: cli by-session"

# --- U. a thread aliased by plugin 0.6 (T3 < 0.1.10), now on T3 >= 0.1.10: T3 resumes RU, whose transcript is a link to
# the later session NU's; the process reports RU, so its state and doc are keyed by RU itself (no aliased-by lookup).
# The plugin leaves the link, the .pre-handoff original and the old alias files alone.
export T3CODE_THREAD_ID=THREADU; v2row THREADU RU; reset_fake
echo '{"orig":"RU"}' > "$TMP/tx/RU.jsonl.pre-handoff"; echo '{"new":"NU"}' > "$TMP/tx/NU.jsonl"; ln -s NU.jsonl "$TMP/tx/RU.jsonl"
mkdir -p "$HD/state/aliases" "$HD/state/aliased-by"; echo NU > "$HD/state/aliases/RU"; echo RU > "$HD/state/aliased-by/NU"
full_doc "$HD/sessions/RU.md"; echo "U marker" >> "$HD/sessions/RU.md"; state_set RU final_written_ctx 5000
OUT="$(hook handoff-sessionstart.sh '{"source":"resume","session_id":"RU"}')"
echo "$OUT" | grep -q STOP && bad "U: resume of T3's id RU is live" "$OUT" || ok "U: resume of T3's id RU is live (not a zombie)"
OUT="$(hook handoff-stop.sh "$(stop_in RU)")"
echo "$OUT" | grep -q "sends /handoff:resume to this thread in a fresh session" && ok "U: RU's own doc (sessions/RU.md) and state found: handoff scheduled" || bad "U: stop" "$OUT"
wait_for "handoff of THREADU to fresh session" "$LOG" && grep -q "U marker" "$HD/current.md" && ok "U: fresh session adopted RU's doc" || bad "U: flow" "$(grep '\[t3\]' "$LOG" | tail -3)"
N="$(cat "$T3_FAKE_LIVE")"
is_tombstoned RU && [ "$(tombstone_get RU continued_by)" = "$N" ] && ok "U: RU tombstoned -> $N" || bad "U: tombstone" "$(cat "$HD/state/tombstones/RU.json" 2>/dev/null)"
[ "$(readlink "$TMP/tx/RU.jsonl")" = NU.jsonl ] && grep -q '"orig":"RU"' "$TMP/tx/RU.jsonl.pre-handoff" && [ "$(cat "$HD/state/aliased-by/NU")" = RU ] && [ "$(cat "$HD/state/aliases/RU")" = NU ] \
  && ok "U: link, .pre-handoff original and old alias files untouched" || bad "U: touched" "$(ls -la "$TMP/tx" | grep RU)"
unset T3CODE_THREAD_ID

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]

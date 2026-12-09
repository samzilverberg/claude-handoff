#!/bin/bash
# Skill files: every !`…` command of /handoff:status must exit 0 (Claude Code aborts the skill on a non-zero exit), also
# in a project with no .claude/handoff at all, or one without by-thread/ (0.11.0: `ls` of a missing by-thread/ failed
# the skill) and outside T3 Code (the T3 preflight exits 1 there). Usage: bash tests/skills_test.sh
cd "$(dirname "$0")/.." || exit 1
ROOTP="$PWD"
P=0; F=0
ok()  { echo "ok   - $1"; P=$((P+1)); }
bad() { echo "FAIL - $1"; F=$((F+1)); }

W="$(mktemp -d -t handoff-skills)"; trap 'rm -rf "$W"' EXIT
unset T3CODE_THREAD_ID
export CLAUDE_PLUGIN_ROOT="$ROOTP" CLAUDE_CODE_SESSION_ID=s1 HANDOFF_CONF="$W/none.conf" HANDOFF_T3_DB="$W/no-t3.sqlite"
# commands: the !`…` spans of a skill file, one per line
commands() { grep -o '!`[^`]*`' "$1" | sed -e 's/^!`//' -e 's/`$//'; }
run_all() {  # <label> <skill file> <project dir>
  local n=0 c rc out
  while IFS= read -r c; do
    n=$((n+1)); out="$(CLAUDE_PROJECT_DIR="$3" bash -c "$c" 2>&1)"; rc=$?
    if [ $rc -eq 0 ]; then ok "$1: command $n exits 0"; else bad "$1: command $n exits $rc: $c => $(head -1 <<<"$out")"; fi
  done < <(commands "$2")
  [ $n -gt 0 ] || bad "$1: no commands found in $2"
}
S="$ROOTP/skills/status/SKILL.md"
E="$W/empty"; mkdir -p "$E"
run_all "status, no .claude/handoff" "$S" "$E"
H="$W/partial"; mkdir -p "$H/.claude/handoff/sessions" "$H/.claude/handoff/state/manual"; echo '{"at":1}' > "$H/.claude/handoff/state/manual/s1.json"
run_all "status, no by-thread/ or by-pid/" "$S" "$H"
O="$(CLAUDE_PROJECT_DIR="$H" bash -c "$(commands "$S" | grep '^ls ')" 2>&1)"
if grep -q "by-thread" <<<"$O" && grep -q "created when first needed" <<<"$O"; then ok "status: missing dir reported, not fatal"; else bad "status: ls output ($O)"; fi

echo "-----"; echo "passed: $P  failed: $F"; [ $F -eq 0 ]

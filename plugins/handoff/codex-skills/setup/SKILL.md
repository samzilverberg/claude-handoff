---
name: setup
description: One-time project setup for the handoff plugin under Codex: create .claude/handoff, gitignore it, and optionally write the handoff config (threshold, T3 Code automatic handoff). Only when the user invokes it.
---

# Handoff setup (Codex)

Set up the handoff plugin in the project root (the current working directory):

1. `mkdir -p .claude/handoff/sessions`.
2. Make sure `.gitignore` contains the line `.claude/handoff/` (append it if missing; create `.gitignore` if needed).
3. Configuration. Codex plugins have no settings UI: the plugin reads `KEY=VALUE` lines (`#` comments) from
   `~/.codex/handoff.conf` (all projects), overridden per project by `.claude/handoff/codex.conf`, then by environment
   variables `HANDOFF_<KEY>`. If the user passed settings after the skill mention (for example `threshold 250000`,
   `t3`, `project`), write them; otherwise show the current files and ask before writing anything. Common keys:
   - `THRESHOLD=300000`: hand off at the end of the turn whose context reaches this many tokens (capped at 70% of the
     model's window, ahead of Codex's own auto-compact). `0` turns it off.
   - `T3_AUTOCLEAR=true`: under T3 Code, continue the thread in a fresh Codex session automatically once the handoff
     document is written (needs T3 Code >= 0.1.9 and t3ctl >= 0.8.0 on PATH).
   - `LIVE_FROM`, `LIVE_EVERY`, `T3_DEFER` (`off`/`resume`/`all`), `T3_NUDGE_TURN`: see the plugin README.
   Write to `~/.codex/handoff.conf` unless the user asked for this project only (then `.claude/handoff/codex.conf`).
   Keep existing lines; replace a key that is already there instead of adding it twice.
4. Report what you changed, and remind the user that Codex runs plugin hooks only once they are trusted, and again
   after every plugin upgrade: `/hooks` in the Codex TUI, or `python3 <plugin dir>/scripts/codex-trust.py --yes`
   (the plugin dir is two levels above this `SKILL.md`). Hooks load when a session starts: running sessions keep the
   old set. Manual handoff: `$handoff:now [model] [effort] [note]`; state: `$handoff:status`.

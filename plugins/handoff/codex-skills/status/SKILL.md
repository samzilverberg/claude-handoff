---
name: status
description: Show the handoff plugin's state for this project and this Codex session: effective config, T3 preflight, staged handoff documents, armed manual handoff, recent hook log.
---

# Handoff status

Run the plugin's status script and summarize its output. The script lives in this plugin, two directories above this
`SKILL.md`: `<directory of this SKILL.md>/../../scripts/codex-status.sh`. Run it from the project root:

```
bash "<directory of this SKILL.md>/../../scripts/codex-status.sh" "$PWD"
```

(It reads `CODEX_THREAD_ID`, which Codex sets in your shell, to find this session.)

Then summarize for the user in a few lines: the threshold and whether live state is on; whether `T3_AUTOCLEAR` is on
and, if so, whether the T3 preflight is ok or what blocks it; whether a handoff document exists for this session and
when it was written; whether a `$handoff:now` is armed (model, effort, note); whether the hook log shows the hooks
running (no recent `codex-stop` lines at all usually means the plugin hooks are not trusted: `/hooks` in the Codex TUI,
or `python3 <plugin>/scripts/codex-trust.py --yes`).

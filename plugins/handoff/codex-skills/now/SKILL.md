---
name: now
description: Hand this conversation off to a fresh context now, before the context threshold, optionally continuing on another model or effort (T3 Code). Usage: $handoff:now [model] [effort] [note]. Only when the user invokes it.
---

# Manual handoff

The user asked to hand this conversation off now (`$handoff:now …`), before the context threshold: it continues in a
fresh context (under T3 Code with `T3_AUTOCLEAR=true`, a fresh session of this thread, on the model and effort they
named, if any).

The handoff plugin's UserPromptSubmit hook added a note to this prompt with the exact document path and its sections.
Write the handoff document now, as that note says (as a file: apply_patch, or a shell heredoc), then stop. Do not
continue the task in this context, and do not act on the model or effort yourself: the plugin passes them, and the
user's note, on to the fresh session.

If there is no such note from the handoff plugin in this turn, its hook did not run (plugin hooks not trusted, an old
plugin version, or a session started before the plugin was installed): tell the user so in one line (`$handoff:status`
shows the hook log and trust state) and stop.

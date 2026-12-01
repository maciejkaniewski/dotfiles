---
name: handover
description: Write or update the handover a fresh session needs to continue this work, as one untracked HANDOVER.md, and pick one up. Use when asked for a handover or handoff, a "where we stopped" note, something to continue from tomorrow or in a new session, when the context is getting long, or to read and continue from HANDOVER.md.
---

# Handover

One file per piece of work, `HANDOVER.md`. In a repo it sits at the git root. Outside a repo it
sits in the session's `~/Workbench/<ticket-or-topic>/` directory. It is rewritten each time, never
appended to and never committed. A SessionStart hook tells the next session that it exists, so
nothing about it goes in memory.

## Writing it

1. In a repo, put it at `$(git rev-parse --show-toplevel)/HANDOVER.md`. Keep it out of
   `git status` without touching the shared `.gitignore`, by adding `HANDOVER.md` to
   `$(git rev-parse --path-format=absolute --git-common-dir)/info/exclude` if it is not listed
   there yet. Without the absolute form, `git -C <repo>` gives a `.git` relative to the shell.
2. Rewrite the whole file. The first line is
   `# <repo or topic> handover, updated <YYYY-MM-DD> (never commit it)`. Then come these sections,
   each only when it has something in it.
   - **Where things stand.** Tickets and their states, branches and what is pushed, pipelines,
     releases, and what is waiting on whom.
   - **Decided.** What was settled and why, a line each, so the next session does not reopen it.
   - **Next.** The first concrete step, then the rest in order.
   - **Loose ends.** Uncommitted files, local-only branches, and what to delete when the work
     lands.
3. At most about 80 lines. Hashes, numbers and links, not the story of the session.
4. End with a one-line prompt for the next session. Suggest `/clear` when the work moves to a new
   session, and `/compact` when the same work goes on here. `/clear` carries the session's name
   over, so a `/rename` before it leaves two sessions with one name. If the user wants a name,
   suggest `/rename <ticket or topic>` right after `/clear`. That names the new session and leaves
   this one as it was.

## Picking it up

Read `HANDOVER.md`, then check its claims against `git status`, `git log` and the ticket states,
which may have moved since it was written. Say what differs, then start from **Next**. Delete the
file once the work it covers has landed.

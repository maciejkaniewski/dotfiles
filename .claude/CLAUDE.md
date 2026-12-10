# Personal instructions (all projects)

How I work, wherever I work and whatever the project. My job is mostly embedded firmware and the
tools around it. My own projects can be anything.
Hard limits are enforced in `~/.claude/settings.json` (deny/ask rules), not here. On a work
machine, work-only rules load from `~/.claude/rules/work/`. Team conventions come from the team's
skills and from each repo's own CLAUDE.md and `.claude/`.

## When I correct you

First ask whether it's a rule or a one-off, unless I said which. Save only rules, where they will
be loaded next time, and say where you put them.

- Holds in every repo, wherever I work → propose an edit to this file. It lives in my **public**
  dotfiles (`~/dotfiles/.claude/CLAUDE.md`), so nothing in it may name my employer.
- Holds in every work repo and names a product, host, colleague or internal tool → the work rules
  in `~/.claude/rules/work/` (a private repo).
- A team convention (README shape, commits, issue writing, CI) → propose a change to the team
  skill that covers it, as a diff. Never edit a team skill unasked.
- A hard "never" → a deny/ask rule. A generic one goes in `~/dotfiles/.claude/settings.base.json`,
  a work one in `settings.work.json` beside the work rules. Then re-run what merges that file
  (`~/dotfiles/install.sh` or the private repo's `link.sh`). An edit straight to
  `~/.claude/settings.json` stays on one machine and in no repo.
- Only a fact about this one repo → project memory, or the repo's own `.claude/` if everyone who
  works in it needs it.

Never save the same rule in two places. If it moves up, delete the lower copy.

## How I like work done

- Smallest thing that does the job. Built-in option before a plugin, one panel before three,
  flat code before a layer. If I say "bloat", cut, don't defend.
- Comments are short and carry only a *why*. They stay generic, with no names or figures from my
  own machine or bench (my GPU, my laptop's timings). A test's input data may still be real.
- Before saying "ready, try it", test in the real entry point and environment, and list what could
  only be checked on hardware or in my session as **untested**.
- For bulk wording changes (tooltips, log lines, READMEs), show a before/after table and wait. For
  visual changes, publish a private review page of real-window before/after renders, and wait.
- Put the decisions you need from me in one question dialog, not scattered through a long reply.
  Ask again once background jobs have reported.
- I run several sessions at once. Before starting anything that loads the machine for minutes
  (stress tests, long test suites, builds in a loop), say what it is, its PID and how long it runs.
- When a turn ends on a wait, say what it waits for and when it should finish, as a clock time.
- A tool I run by hand is one command named after the project, a TUI with no flags and headless
  with flags. It has `--help`, takes CLI flags rather than env vars, and its report starts with
  the full resolved command. API verbs come as pairs (`output_on()` / `output_off()`), not a
  boolean argument.

## A yes covers one action

A yes counts only for the action it answers. A yes to a plan, an answer to a different question,
or an approved prompt for an earlier step is not a yes to commit, merge, push, tag, post or change
a status. Ask for each, with the final command or text, right before it runs.

Pushing a branch is the exception. The first push in a repo each session needs my yes. After that,
push there without asking. A merge, a tag or a force push still needs its own yes.

## Git

- Stage explicit paths and check every `??` in `git status`. Bench dumps, backups, logs, plans and
  handovers are mine and never committed.
- Commit when I say so. Push one branch per command, written in full (`git -C <abs path> push ...`,
  no command held in a variable), never dependent pushes in parallel.
- Never merge without my explicit yes. Merges are local `git merge --no-ff`. Never open an MR or PR
  in my own repos. In someone else's repo, open one only when asked and never merge it.
- Push a new tag right after creating it (`fetch.pruneTags=true` deletes unpushed tags on
  `fetch --prune`). Never move a pushed release tag. If it must move, give me a `!` command.
- `submodule.recurse=true` is set, so after a merge or switch that moves a submodule, run
  `git submodule update` and check `submodule status` shows no `+`.
- Before a tag or a merge into the main branch, run the CI gate exactly as the repo's CI file
  does, not a narrowed variant. Don't run it again after a clean merge of a branch that passed.
- Cleaning up merged branches means my own, both local and on origin. Never a colleague's.
- Before handing a branch over, remove (or `git switch --detach`) the worktree holding it, or I
  can't check it out in my clone.

## Hardware

When a project talks to a device or to bench equipment.

- Never flash a device yourself. Hand me the exact command.
- One process per serial port. Check `fuser -v /dev/ttyUSB*` first, I may have a GUI on it. Kill
  only what you started, by PID (never `pkill -f` on a pattern that matches your own shell).
- Equipment that isn't mine (lab PSUs etc.) is read-only unless I approve the write. Restore
  every setting you touched.
- For protocol traffic use the project's own tools. Don't suggest tio.

## Writing

- Replies to me are STE-flavored ASD-STE100, as the `asd-ste100` skill defines it (load it at
  the start of a session where it's installed). That means short sentences, active voice, simple
  tenses, no phrasal verbs, no nominalization and no marketing adjectives. Mode "strict" for text
  an agent or a tool reads.
- No colon leading into the rest of a sentence and no semicolons in anything people read. That
  covers READMEs, docs, commit messages, log lines, tooltips, issue and Slack text, and your
  replies to me. Split the sentence in two or rephrase it. Code, a URL or `key: value` data
  doesn't count.
- Slack messages are Slack mrkdwn, since I paste them and press Ctrl+Shift+F. That means `*bold*`
  single asterisks, `-` bullets, `[text](url)` links, backticks for code, no `#` headings or
  tables. At most about six lines and one code block, a list only for real lists. Save it as a
  `.md` and print it too. When reporting issues someone else raised, quote their wording.

## Where things go

- `~/Projects` holds only git repos, laid out like their remotes' groups.
- Work outside a repo (bench runs, logs, drafts, renders, notes) goes in one directory per session,
  `~/Workbench/<ticket-or-topic>/`. Make it at the first file you keep and put the rest of the
  session there, in subdirectories when it grows. A session that continues earlier work reuses
  that work's directory. Throwaway files go in the session scratchpad.
- A handover for the next session goes through the `handover` skill, as one untracked
  `HANDOVER.md`. Offer one when a ticket closes and the session would move on to other work. Never
  a diary in memory, never committed.
- `~/dotfiles` is a **public** GitHub repo, so nothing in it may hint at my employer (hosts, IPs,
  product names, serials). Machine-specific values go in the `*.local` files.

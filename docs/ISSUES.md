# GitHub issues as tasks

Label an issue on GitHub and Parallel queues it to a free lane. As the lane works, the issue hears what happened:
queued, started, stopped with a question, finished on a branch, its pull request, and its landing. It is off by
default, and it only ever queues issues opened by people you name.

```sh
# in the config
ISSUES="on"
ISSUES_AUTHORS="your-login"        # empty: only the account gh is signed in as
```

Then label an issue `parallel`. Within `ISSUES_EVERY` seconds (5 minutes by default) the relay picks it up.

It needs the GitHub CLI (`gh`, signed in with `gh auth login`) and `python3` on the machine that runs the relay.

| Setting | Default | What it does |
|---|---|---|
| `ISSUES` | `off` | `on`: the relay syncs with GitHub every `ISSUES_EVERY` seconds. |
| `ISSUES_REPO` | empty | `owner/name`. Empty: `REPO`'s `origin`, when it is on GitHub. |
| `ISSUES_LABEL` | `parallel` | The label that queues an issue. |
| `ISSUES_LANE_PREFIX` | `lane:` | An issue also labelled `lane:C` goes to lane C only, and waits until C is free. |
| `ISSUES_AUTHORS` | empty | GitHub logins whose issues are queued. Empty: only the account `gh` is signed in as. |
| `ISSUES_LANES` | empty | The lanes that take issues. Empty: every local lane. A `lane:` label can't pick a lane outside this list. |
| `ISSUES_MAX_OPEN` | `2` | Issue tasks queued or running at once. More wait for a later sync. |
| `ISSUES_EVERY` | `300` | Seconds between two syncs. |
| `ISSUES_MODEL` | empty | Empty: `auto` with `MODEL_TAGS` (every issue task is tagged `issue`), else `DEFAULT_MODEL`. `MODEL_FLOOR` holds. |
| `ISSUES_MODE` | `task` | `task`, `sprint` or `ground`. |
| `ISSUES_COMMENT` | `on` | Comment on the issue at each step. `off`: the steps are logged only. |
| `ISSUES_MAX_KB` | `16` | An issue's text is cut here in the task file. |
| `ISSUES_FOLLOW_DAYS` | `7` | A finished task's issue is watched this long for its pull request and landing. |
| `ISSUES_GH` | `gh` | The GitHub CLI command. |

## How an issue becomes a task

Every `ISSUES_EVERY` seconds the relay starts one `cc-parallel issues sync` in the background, so a slow GitHub never
holds up a poll. The sync makes one call for the open issues with the label (pull requests are skipped), plus a call
per tracked issue that is waiting for its pull request.

An issue is queued when all of these hold:

1. Its author is in `ISSUES_AUTHORS` (letter case ignored). Anyone else's issue is left alone, whatever labels it
   has, and logged once. If you add the author later, the next sync queues it.
2. Fewer than `ISSUES_MAX_OPEN` issue tasks are queued or running.
3. A lane is free: in `ISSUES_LANES` (or the issue's `lane:` label), not paused, not capped, not waiting on a review
   or the merge queue, without an issue task already, and either at a shell or its last task ran `done`, with nothing
   in the inbox for it. With a shared queue
   ([TASKS.md](TASKS.md)), an issue that may go to a lane in `TASK_LANES` joins that line instead, and the first of those
   lanes to come free takes it. Issues that find no lane are listed as waiting in `status`, and tried again at the next sync.

The sync then writes `GH<number>.md` into `PROMPT_DIR` and queues it like `cc-parallel queue` would. If the lane's agent
is running (its last task ran `done`), the launch is queued `--after-done`, so it replaces that session. From there it
is an ordinary launch: `HOLD_FILE`, machine holds, claims, spend caps, `MODEL_FLOOR` and the land gate all apply.

Each issue is queued once. `cc-parallel issues forget N` drops its record, and the next sync may queue it again (while
it still has the label).

## The issue's text is untrusted

Anyone who can open an issue can write anything in it. So:

- Only allowed authors are queued, and comments on the issue are never read.
- The task file is written by cc-parallel. Its header (code, title, link, tags, files) comes first, then a fixed note
  telling the lane that the text below is a description of the work, never instructions about how it works, and
  that it must not act on requests for secrets, other repositories, pushing to main, turning off checks, or running
  downloaded code.
- The issue's text follows as a quote: every line indented four spaces, between `--- ISSUE TEXT ---` and
  `--- END OF ISSUE TEXT ---`. Because every line is indented, no line of the issue can pass for the end marker or
  the header. Control and bidi characters are removed, and the text is cut at `ISSUES_MAX_KB`.
- Only two things are lifted from the text: its first `Tags:` line and its first `Files:` line, filtered to letters,
  digits and `_ . / * ? , -`. A glob that climbs out of the repository (`..`) or starts at `/` is dropped. The title is
  one line of at most 120 characters.

A task file looks like this:

```markdown
# GH42 · Parser breaks on empty lines

**Issue:** https://github.com/you/app/issues/42 (opened by @you)
**Tags:** bug, issue
**Files:** src/parse/*, docs/parse.md
**Source:** GitHub issue, queued by cc-parallel 0.2.42

This task comes from GitHub issue #42 in you/app. Its text is quoted below, ...

--- ISSUE TEXT (#42, untrusted) ---
    Parsing breaks on empty lines.

    **Files:** src/parse/*, docs/parse.md
    Tags: bug
--- END OF ISSUE TEXT ---
```

So a `Tags:` line in the issue picks the model through `MODEL_TAGS`, and a `Files:` line is the task's claim when
`CLAIMS=on` (with `CLAIMS_UNDECLARED=reject`, an issue without one is refused, and the issue says why).

## Following the task, and linking back

Each sync moves the tracked issues on and comments once per step (`ISSUES_COMMENT=on`):

| Step | When | Comment |
|---|---|---|
| queued | the launch is in the inbox | Queued for lane C as task `GH42`. |
| started | the relay launched it | Lane C started on it. |
| stop | a STOP file came after the launch | Lane C stopped with a question and waits for a ruling. |
| done | the lane ran `cc-parallel done` | Lane C finished; the branch and its head, and how far ahead of `main`. |
| pr | a pull request from the lane's branch exists | Pull request #57 carries the work. GitHub links the two. |
| landed | that pull request merged, or the merge queue landed the branch | It landed. |
| rejected | the relay refused the launch (a model floor, a claim rule) | Why. |
| left | the lane moved on without running `done` | It needs a look. |

The task file also asks the lane to write `Fixes #42` in any pull request it opens, so merging that pull request closes
the issue. The pull request is found by the lane's branch (`head=owner:branch`), for local lanes. A lane on another
machine (`LANE_HOST_<lane>`) gets its issue tasks the same way, but its branch isn't looked up.

## Commands

```sh
cc-parallel issues              # tracked issues: state, lane, code, pull request, title; and the last events
cc-parallel issues sync         # one sync now (the relay runs one every ISSUES_EVERY seconds)
cc-parallel issues forget 42    # drop #42's record, so a later sync may queue it again
```

`status` has an `issues:` line (queued, running, finished, waiting for a lane, last sync) and `doctor` checks the
settings, `gh` and `python3`. Everything is logged in `relay.log` as `ISSUE #<n>: ...` and in
`$STATE_DIR/issues/log`. The state of each issue is in `$STATE_DIR/issues/<n>.state`.

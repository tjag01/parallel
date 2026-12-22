# Cross-lane review and the merge queue

Parallel lanes finish work on their own branches. Two settings turn that into reviewed, landed work without you in
the loop:

- **`REVIEW=on`**: when a lane runs `cc-parallel done` with commits ahead of the target branch, someone else reviews
  them first: a headless Claude Code round (`REVIEW_BY=round`, the default) or another free lane
  (`REVIEW_BY=lane`). A "changes" verdict goes back to the lane that wrote the code, which fixes it and runs `done`
  again; that starts the next round.
- **`MERGE_QUEUE=on`**: approved work (or, with `REVIEW` off, any finished work) lands on `MERGE_TARGET` one branch at
  a time, in the order it finished. Each branch is rebased onto the target in a worktree of the queue's own, tested
  with `MERGE_TEST`, and only then fast-forwarded in. A conflict or a failing test goes back to the lane.

Both are off by default. Neither touches a lane's worktree or branch: the review only reads, and the queue works in
`$STATE_DIR/merge/work`.

```bash
# ~/.config/cc-parallel/config
REVIEW="on"
REVIEW_MODEL="opus"            # MODEL_FLOOR applies, as to every launch
MERGE_QUEUE="on"
MERGE_TEST="bash tests/smoke.sh"
```

Restart the relay (only its window) after changing them.

## The flow

```
lane B runs `cc-parallel done T12`
  └─ relay: B has 3 commits ahead of main → review B-1a2b3c4d5e6f queued; B's --after-done launch waits (LAND_GATE)
       └─ reviewer: VERDICT: changes → T12_REVIEW_1.md typed into lane B ("read it and follow it")
            └─ lane B fixes, commits, runs done again → round 2 → VERDICT: approve
                 └─ merge queue: rebase onto main, MERGE_TEST, fast-forward main → MERGED event; B's next task starts
```

Every step is a line in `relay.log` (`REVIEW`, `SEND-BACK`, `MERGE`, `GATE`) and, with `WAKE_CMD`, a wake event:
`REVIEW <verdict file>`, `MERGED <log>` or `MERGE_FAILED <log>`. `ON_CHANGE` runs with `EVENT=review-approve`,
`review-changes`, `review-error`, `merged`, `merge-conflict` or `merge-failed`.

## Review

What counts: the commits the lane made since it was launched on the task, as its worktree's reflog records them (made,
amended, or replayed by its own rebase). Commits of other lanes that it pulled or rebased onto are left out, and work it
has pushed itself still counts. When those lie between others' landings, the diff is one patch per commit. With no such
record (no launch time, or commits made elsewhere), it is everything since the target branch, local or on
`MERGE_REMOTE`, whichever is nearer. Uncommitted changes do not count; the relay logs that they were left. A `done` with no commits ahead (a read-only task) is noted and skipped. Dones from
before `REVIEW` was turned on are never reviewed.

The reviewer gets the task file the lane was launched on, the commit log and the whole diff (cut at
`REVIEW_MAX_DIFF_KB`, 400 KB; it can read the rest with git), and the lane's worktree to read around each change. It
writes one file whose first line is `VERDICT: approve` or `VERDICT: changes`, with numbered findings citing
`file:line`. The prompt is `$CONF_DIR/review-prompt.txt`, written on first use; edit it to suit your project.

- **`REVIEW_BY=round`**: `claude -p` in the author's worktree, `--permission-mode dontAsk`, allowed to read, run
  `git log`, `git show` and `git diff`, and write only its verdict file. One round at a time, oldest first, and only
  while `HOLD_FILE` and the machine-pressure checks say the machine is free. Stopped after `REVIEW_TIMEOUT` (1800 s).
  A round that fails opens the gate: the work goes on unreviewed, with a `review-error` event. Three failures in a row
  show in `status` and fail `doctor`; the reviewer's own words are in `$STATE_DIR/reviews/<id>/round.log`.
- **`REVIEW_BY=lane`**: the relay picks a lane from `REVIEW_LANES` (empty: every local lane) that is not the author,
  is local, is not capped, has nothing queued, and is free (at a shell, or its task ran `done`). It writes
  `REVIEW-<lane>-<sha>.md` into `PROMPT_DIR` and queues it there as a read-only (`ground`) task with `REVIEW_MODEL`.
  The lane writes `REVIEW-<lane>-<sha>_VERDICT.md` into `PROMPT_DIR`; the relay collects it. Any agent can review,
  so a Codex lane can review Claude Code's work and the other way round. No lane free for `REVIEW_LANE_WAIT` (600 s):
  a round reviews it instead. A reviewing lane needs to be allowed to read the author's worktree and
  `$STATE_DIR/reviews`.

On "changes", with `REVIEW_SEND_BACK=on` (the default), the findings go into `PROMPT_DIR/<code>_REVIEW_<round>.md` and
the relay types "read it and follow it" into the author lane, as `cc-parallel send` would. That happens only while the
lane is still on that task and only for the first `REVIEW_MAX_ROUNDS - 1` rounds (3 rounds in all by default); after
that, or with send-back off, the verdict waits for you (and the wake).

`cc-parallel review` lists recent verdicts and any lane the gate holds. `cc-parallel review B` reviews lane B's
commits now, in the foreground, whatever `REVIEW` says.

## The merge queue

`$STATE_DIR/merge/queue` holds one line per finished branch, oldest first. The relay starts a runner every
`MERGE_EVERY` (3) polls while it has entries. For the entry at the head, the runner:

1. waits while the machine is held (`HOLD_FILE`, machine pressure), as launches do;
2. checks out the exact commit that was reviewed in `$STATE_DIR/merge/work`, and rebases it onto the target when the
   target has moved (`git rebase`; a conflict is aborted cleanly and reported with the files);
3. runs `MERGE_TEST` there (`sh -c`, stopped after `MERGE_TIMEOUT`);
4. lands it:
   - `MERGE_LAND=local` moves the target branch in `REPO` with a compare-and-swap `update-ref`, so a target that moved
     meanwhile is retried, never overwritten. When the target is checked out (in the main checkout, typically the first
     lane's), it is fast-forwarded there only while that worktree is clean and its lane is not working; otherwise the
     entry waits.
   - `MERGE_LAND=push` fetches `MERGE_REMOTE` first and pushes the result to its target branch. A push is never forced:
     a rejected push is retried on a later run (five tries in all).

One branch at a time, so the second branch is rebased onto, and tested with, the first one's landing. A branch that
conflicts or fails its tests is taken off the queue, and with `MERGE_SEND_BACK=on` goes back to its lane (still on that
task) as `<code>_MERGE_<time>.md` with the end of the queue's log. The next `done` puts it through review and the queue
again. Every run's log is in `$STATE_DIR/merge/runs/`.

**The conflict radar** sees the landing: once a branch lands, the relay rescans overlaps right away, and `relay.log`
names every other lane that is changing files that just landed ("they should rebase onto main"), with the files.

`cc-parallel merge` shows the queue and recent landings. `cc-parallel merge add B` queues lane B's HEAD by hand
(unreviewed), `merge remove B` takes it off, and `merge run` processes the queue now, in the foreground.

## The gate (`LAND_GATE`)

While a lane's finished work is in review, waiting for its fixes, or waiting in the queue, a launch queued for that
lane with `--after-done` waits, and `status` says why. That keeps the session that wrote the code alive to receive the
review's findings or the queue's conflict. The gate opens when the work lands, when a verdict or failure will not be
sent back, or by hand: `cc-parallel review release B`. `LAND_GATE=off` lets the next task start at once; findings
then reach you through the wake instead.

## Settings

| Setting | Default | |
|---|---|---|
| `REVIEW` | `off` | Review finished lane work before it lands. |
| `REVIEW_BY` | `round` | `round` (headless Claude Code) or `lane` (another free lane, read-only). |
| `REVIEW_MODEL` | `opus` | The reviewer's model; `MODEL_FLOOR` raises or refuses it. |
| `REVIEW_LANES` | empty | Lane mode: lanes that may review (empty: all local lanes). |
| `REVIEW_LANE_WAIT` | `600` | Lane mode: seconds with no free lane before a round reviews instead. |
| `REVIEW_TIMEOUT` | `1800` | A round is stopped, or a reviewing lane given up on, after this. |
| `REVIEW_MAX_ROUNDS` | `3` | Reviews of one task in one lane; the last "changes" waits for you. |
| `REVIEW_SEND_BACK` | `on` | Send "changes" findings to the author lane. |
| `REVIEW_MAX_DIFF_KB` | `400` | The diff given to the reviewer is cut here. |
| `MERGE_QUEUE` | `off` | Land finished work in order: rebase, test, fast-forward. |
| `MERGE_TARGET` | empty | The branch it lands on; empty: `main` or `master`. |
| `MERGE_TEST` | empty | Run before landing; empty lands untested (`doctor` warns). |
| `MERGE_TIMEOUT` | `1800` | `MERGE_TEST` is stopped after this. |
| `MERGE_LAND` | `local` | `local` (move the branch in `REPO`) or `push` (to `MERGE_REMOTE`). |
| `MERGE_REMOTE` | `origin` | The remote for `MERGE_LAND=push`. |
| `MERGE_SEND_BACK` | `on` | Send a conflict or failed test back to the lane. |
| `MERGE_EVERY` | `3` | Polls between the relay's looks at the queue. |
| `LAND_GATE` | `on` | Hold a lane's `--after-done` launch while its work is in review or the queue. |

## Limits

- Local lanes only. A lane on another machine (`LANE_HOST_<lane>`) is logged and skipped.
- The queue lands what was reviewed: the commit the lane's `done` pointed at. Commits made after `done` wait for the
  next `done`.
- After a rebased landing, the lane's own branch still holds the original commits. Its next task should start from
  the target (`git rebase main`); a later rebase drops commits that already landed.
- No pull requests: the queue lands branches itself. With `MERGE_LAND=push` and branch protection on the target, use
  a branch the queue may push to as `MERGE_TARGET`.

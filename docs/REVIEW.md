# Cross-lane review and the merge queue

Parallel lanes finish work on their own branches. Two settings turn that into reviewed, landed work without you in
the loop:

- **`REVIEW=on`**: when a lane runs `cc-parallel done` with commits ahead of the target branch, someone else reviews
  them first: a headless Claude Code round (`REVIEW_BY=round`, the default) or another free lane
  (`REVIEW_BY=lane`). A "changes" verdict goes back to the lane that wrote the code, which fixes it and runs `done`
  again; that starts the next round.
- **`MERGE_QUEUE=on`**: approved work (or, with `REVIEW` off, any finished work) lands on `MERGE_TARGET` in the
  order it finished, one branch at a time or several together (`MERGE_BATCH`). Each branch is rebased onto the target in a worktree of the queue's own, tested
  with `MERGE_TEST`, and only then fast-forwarded in. A conflict or a failing test goes back to the lane.

Both are off by default. Neither touches a lane's worktree or branch: the review only reads, and the queue works in
`$STATE_DIR/merge/work`. When that folder is missing or broken the queue makes it again; no other worktree's entry in the
repository is touched, so a lane whose disk is away for a while is not forgotten. When landed work would replace a file of
yours that git ignores (a `.env`) in the checkout of the target, the queue waits, without running the tests again, and
`cc-parallel status` and `relay.log` name the file to move.

```bash
# ~/.config/cc-parallel/config
REVIEW="on"
REVIEW_MODEL="opus"            # MODEL_FLOOR applies, as to every launch
MERGE_QUEUE="on"
MERGE_TEST="bash tests/smoke.sh"
```

Restart the relay (only its window) after changing them.

If your lanes push to the shared branch themselves, a review comes after the fact and can stop nothing. For that, see
[hand-over](#hand-over-review-before-anything-is-pushed).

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
  Three failures in a row
  show in `status` and fail `doctor`; the reviewer's own words are in `$STATE_DIR/reviews/<id>/round.log`.
- **`REVIEW_BY=lane`**: the relay picks a lane from `REVIEW_LANES` (empty: every local lane) that is not the author,
  is local, is not capped, has nothing queued, and is free (at a shell, or its task ran `done`). It writes
  `REVIEW-<lane>-<sha>.md` into `PROMPT_DIR` and queues it there as a read-only (`ground`) task with `REVIEW_MODEL`.
  The lane writes `REVIEW-<lane>-<sha>_VERDICT.md` into `PROMPT_DIR`; the relay collects it. Any agent can review,
  so a Codex lane can review Claude Code's work and the other way round. No lane free for `REVIEW_LANE_WAIT` (600 s):
  a round reviews it instead. A reviewing lane needs to be allowed to read the author's worktree and
  `$STATE_DIR/reviews`.

**A review that could not run** (the round failed or timed out, wrote no verdict, or a reviewing lane never answered) is
tried again once, as a round, after `REVIEW_RETRY_WAIT` (60) seconds; `REVIEW_RETRIES` sets how often, 0 never. The gate
waits meanwhile. If it fails again, that is a `review-error` event and the gate opens: without hand-over the work goes on
unreviewed, with it the work stays unpushed. `cc-parallel review B` runs a failed review again.

**When the relay or the machine stops.** A done the relay was taking in when it was killed is taken in again by the next
relay: one review, or one place in the queue, for the commit the lane stood at then. After five tries that fail or are cut
off, `relay.log` says it was given up and the gate opens. A round runs on without the relay, so a restart never disturbs
it. When a round's own runner is gone (`kill -9`, a reboot), the relay sees it within a few polls:

- the round had written its verdict: it is used; the round itself still runs: it is left to finish;
- otherwise the review goes back in line, with a line in `relay.log` (`runner was stopped before the review was
  done; back in line`), at most twice. After that it counts as a review that could not run, as above, so a round that takes the
  machine down each time cannot go on for ever;
- a review you started by hand is not run again unasked: it ends as an error, and `cc-parallel review B` repeats it;
- a runner killed while it acts on a verdict (queueing the work, sending findings back) or on a landing: that is done
  again, so a note or an event may come twice, but the work joins the queue and lands once;
- a review that a version before 0.2.68 left half done is not run again, as its work may be out of date: it ends as an
  error with a line in `relay.log`, and its gate opens.

On "changes", with `REVIEW_SEND_BACK=on` (the default), the findings go into `PROMPT_DIR/<code>_REVIEW_<round>.md` and
the relay types "read it and follow it" into the author lane, as `cc-parallel send` would. That happens only while the
lane is still on that task and only for the first `REVIEW_MAX_ROUNDS - 1` rounds (3 rounds in all by default); after
that, or with send-back off, the verdict waits for you (and the wake).

`cc-parallel review` lists recent verdicts and any lane the gate holds. `cc-parallel review B` reviews lane B's
commits now, in the foreground, whatever `REVIEW` says.

## Hand-over: review before anything is pushed

Lanes often push to the shared branch as they go, because their task file or kickoff says so. Then the review reads work
that has landed. With one switch, lanes hand their work over and Parallel pushes it once it is approved:

```bash
HANDOVER="on"                  # sets REVIEW=on, MERGE_QUEUE=on and MERGE_LAND=push, whatever the lines above it say
MERGE_TARGET="main"
MERGE_TEST="make test"
```

- **The lane** is told in its kickoff to commit each step, skip every push, and run `done`, which hands the work over. A
  push to `MERGE_REMOTE` from its session fails, with an error that says to run `done`. That is a git setting in the
  session's environment (`pushInsteadOf`, git 2.31 or later): nothing is written to the repository, fetching works, and
  so do pushes to other repositories (in tests, say). It stops a habit, not an agent set on getting round it; for a hard
  rule, use branch protection.
- **The review** covers every commit that would land, not only the task's own. A lane may still carry commits from an
  earlier task that were never approved, and pushing its branch would push those too.
- **Approved**: the merge queue rebases it onto the remote's target, tests it and pushes it.
- **Changes asked for**, a conflict or a failed test: nothing is pushed. The note tells the lane to fix it, commit and run
  `done` again.
- **No review could run**, even on the retry: nothing is pushed, but the lane goes on to its next task, and that task's
  review covers the waiting commits too. To deal with it sooner, `cc-parallel review B` runs the review again and
  `cc-parallel merge add B` pushes it unreviewed (you can, a lane cannot).
- **Handed over twice**: when a lane runs `done` on the same task again, only the newest hand-over can land.

It applies from each lane's next launch or resume. A lane already running can still push; its work is then reviewed after
the fact and `relay.log` says `HANDOVER`. Lanes on other machines are not covered and push as before; `doctor` names them.
Task files need no change, except where a step needs its own push to have happened, such as "push, then wait for CI":
move such checks into `MERGE_TEST`, or run them after the landing.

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

The second branch is rebased onto, and tested with, the first one's landing. While the target cannot be moved (checked
out with work going on), nothing is tested either. A branch that
conflicts or fails its tests is taken off the queue, and with `MERGE_SEND_BACK=on` goes back to its lane (still on that
task) as `<code>_MERGE_<time>.md` with the end of the queue's log. The next `done` puts it through review and the queue
again. Every run's log is in `$STATE_DIR/merge/runs/`.

### Several at once (`MERGE_BATCH`)

With one full test run per branch, a slow `MERGE_TEST` decides how much work lands in a day. `MERGE_BATCH=8` lets the
runner take up to eight waiting branches together. It never waits for a batch to fill: it takes what is queued, which
is whatever finished while the last batch was tested.

```
queue: T1 T2 T3 T4 → stacked on main: main─T1─T2─T3─T4 → MERGE_TEST once at T4
  passes → all four land in one move (one push)
  fails  → MERGE_TEST at T2: passes → MERGE_TEST at T3: fails → T3 is the one
             → T1 and T2 land now; T3 goes back to its lane; T4 is stacked again without T3
```

- **Finding the bad one** takes about log2 of the batch more test runs (three for eight branches), not one per branch.
  The branches before it land first, so it is judged, as without batches, on top of what is really on the target.
- **Conflicts.** A branch that conflicts with another one of the batch is left out and keeps its place in the queue. It
  is sent back only if it conflicts with the target itself, so never over work that did not land.
- **What is tested** is the batch as a whole. When it passes, the commits between its branches were not tested one by
  one: a branch that fails alone but is fixed by a later one of the same batch lands with it.
- **The record** is the same: every branch has its own line in `$STATE_DIR/merge/log`, its own `MERGED` or
  `MERGE_FAILED` event, its own log, and with `MERGE_BUMP` its own version. A landed line ends in `in a batch of 3 (T1, T2, T3)`.
- A machine hold (`HOLD_FILE`, pressure) is also looked at between the test runs of a split: what has passed lands, the
  rest waits. `merge remove` during a test keeps that branch from landing.

Start with 4 or so. If many batches fail, each split costs extra runs, and a smaller batch is faster.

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
| `REVIEW_RETRIES` | `1` | Times a review that could not run is tried again. |
| `REVIEW_RETRY_WAIT` | `60` | Seconds before it is. |
| `HANDOVER` | `off` | Lanes push nothing; approved work is pushed by the merge queue. Sets `REVIEW`, `MERGE_QUEUE` and `MERGE_LAND=push`. |
| `MERGE_QUEUE` | `off` | Land finished work in order: rebase, test, fast-forward. |
| `MERGE_TARGET` | empty | The branch it lands on; empty: `main` or `master`. |
| `MERGE_TEST` | empty | Run before landing; empty lands untested (`doctor` warns). |
| `MERGE_BATCH` | `1` | How many waiting branches are tested together and landed at once; a failing batch is split. |
| `MERGE_TIMEOUT` | `1800` | `MERGE_TEST` is stopped after this, each time it runs. |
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

# Lessons: lanes learn from each other's tasks

A lane that trips over something (a check CI enforces, a command that hangs, a rule the repository keeps) usually
says so in its report, and the next lane trips over it again. With lessons on, a lane writes that down in one
sentence, you (or your supervisor) approve it, and every later launch it applies to gets it in its kickoff. Each
lesson then keeps a record of how the tasks that were given it landed, so one that does not help shows.

Off until you set `LESSONS=on` in the config.

## How a lesson travels

1. **A lane records it.** Every kickoff ends with one line telling the agent how:

   ```
   cc-parallel lesson --code T101 "Run make fmt before you commit; CI rejects unformatted code."
   cc-parallel lesson --code T101 --scope tag:docs "Docs pages need a front-matter title."
   ```

   It goes into `status/<lane>.lesson` (on a lane's own host for a remote lane; the relay copies it back). At most
   `LESSONS_PER_TASK` (3) per task, counted since its launch, each cut to `LESSON_LEN` (280) characters, one line, no control characters.
2. **The relay proposes it.** Every few polls (and whenever you run `cc-parallel lessons` or a launch starts) new
   lines go into `proposed.md`, each with an id and where it came from. A lesson that says what an active, proposed
   or retired one already says (case and punctuation aside) is skipped, so a rejected lesson does not come back.
   The wake gets a `LESSON` event, quiet by default (it rides along with the next `DONE` or `STOP`).
3. **You review it.**

   ```
   cc-parallel lessons                 # active ones with their record, proposed ones, and the effect
   cc-parallel lessons approve L7 L8   # or: approve all
   cc-parallel lessons reject L9
   cc-parallel lessons drop L3         # retire an active one
   cc-parallel lessons add --scope lane:C "Lane C builds with --release."   # your own, active at once
   cc-parallel lessons for C T102.md   # exactly what a launch of T102.md on lane C would be given
   ```

4. **Launches get it.** Each launch appends the active lessons that match it to its kickoff (or puts them where
   its template says `{lessons}`), most specific first, then newest: a `tag:` match, then `lane:`, then `mode:` or
   `agent:`, then `all`. At most `LESSONS_MAX` (6) lessons and `LESSONS_CHARS` (1500) characters, so the kickoff
   never balloons. A plan's planner round gets the `all` and `mode:plan` ones.
5. **Each lesson keeps score.** The launch notes which lessons it gave (`status/<lane>.lessons-used`); when the
   task closes, `sprints.log` gets a 13th field (how many it was given) and each lesson counts the outcome:
   `used 5: 4 done, 1 stop`. One given to three or more tasks that stopped at least half the time is flagged
   `! stopped after it ...: check it`. `lessons` also compares tasks given lessons with tasks given none over
   `METRICS_DAYS`:

   ```
   effect (tasks closed in the last 30 days): given lessons 14, 12 done (86%), 1 stop; given none 9, 6 done (67%), 2 stop
   ```

   It is a record, not proof: the lessons are only one thing that differs between those tasks.

## Scopes

`all`, or a comma list of `lane:<L>`, `tag:<t>` (the task file's `**Tags:**` line, as `MODEL_TAGS` reads it),
`mode:<task|sprint|ground|resume|plan>` and `agent:<claude|codex|...>`. A lesson matches a launch when any of its
terms does. `doctor` warns about a scope in `lessons.md` that no launch can match.

## Who may do what

| Who | `lesson` | `lessons add` | `approve`, `reject`, `drop` |
|---|---|---|---|
| a lane's agent (`CC_PARALLEL_LANE` set) | proposes | refused | refused |
| a `WAKE_CMD` run | — | proposes (adds active with `LESSONS_REVIEW=supervisor`) | refused (allowed with `supervisor`) |
| you, at a shell | — | active at once | yes |

`LESSONS_REVIEW=off` makes a lane's lesson active at once; you still see each one in `relay.log`
(`LESSON A T101 L7 lessons: ...`) and can drop it. These checks keep honest agents in their lane; they are not a
security boundary against an agent that sets out to get round them.

A `WAKE_CMD` run gets `WAKE_LESSONS` and `WAKE_LESSONS_PROPOSED`, the two files' paths, so a supervisor prompt can
read them, review what came in and, when you allow it, approve or add.

## The files

All in `LESSONS_DIR` (empty: `$STATE_DIR/lessons`), plain Markdown you may edit by hand at any time:

| File | What |
|---|---|
| `lessons.md` | the active lessons: `- L7 [tag:docs] Docs pages need a front-matter title.  <!-- lane A · T101 · 2026-12-18 -->` |
| `proposed.md` | waiting for review |
| `retired.md` | rejected or dropped; kept so the same text is not proposed again |
| `stats` | `<id> <used> <done> <stop> <left>` per lesson |

A hand-written line without an id (`- [all] text`) is used too; it just has no record. Point two sessions'
`LESSONS_DIR` at one directory to share lessons between them (only when they work on the same repository).

## Settings

| Setting | Default | |
|---|---|---|
| `LESSONS` | `off` | `on`: lanes may record lessons, launches get the matching ones |
| `LESSONS_REVIEW` | `you` | `you`, `supervisor` or `off`, above |
| `LESSONS_MAX`, `LESSONS_CHARS` | `6`, `1500` | the most lessons, and characters of them, in one kickoff |
| `LESSONS_PER_TASK` | `3` | the most lessons one task may record |
| `LESSON_LEN` | `280` | a longer lesson is cut |
| `LESSONS_DIR` | empty | where the files live |

Kickoff templates written before 0.2.40 have no `{lessons}`; the block then goes after the kickoff's text.

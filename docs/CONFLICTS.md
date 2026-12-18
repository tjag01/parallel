# Keeping lanes off each other's files

Lanes work in separate worktrees, so they never trip over each other while they work. They meet when their branches
merge. Some conflicts can't be avoided, but most come from three habits that can: two lanes starting on the same files,
an overlap that goes unnoticed until the merge, and every lane bumping the same version line and changelog. Parallel
has one setting for each. All three are off by default. Together with the merge queue ([REVIEW.md](REVIEW.md)), which
lands one branch at a time and sends a conflict back to its lane, a conflict reaches a lane early and small, and never
reaches `main`.

| Setting | Default | What it does |
|---|---|---|
| `CLAIMS` | `off` | `on`: a task's `**Files:**` line claims what it will change, and the relay won't launch a task onto another lane's files. |
| `CLAIMS_UNDECLARED` | `run` | A task with no `**Files:**` line: `run` (it claims nothing) or `reject` (the relay refuses it, and says how to fix it). |
| `CONFLICT_ACT` | `off` | When the conflict radar sees a new overlap: `tell` the lane that started later to keep it small, or `pause` it. |
| `MERGE_BUMP` | `off` | `on`: the merge queue sets the version and changelog as each branch lands, so lanes never edit them. |

## 1. Claims: don't start on files another lane is changing

Add a `**Files:**` line to a task file, in its first 12 lines, next to `**Tags:**`:

```markdown
# T42 · Rate limits for the API
**Tags:** backend
**Files:** src/api/*, docs/API.md, tests/api/
```

Each entry is a glob matched against paths in the repository (`*` matches across `/`), or a directory, which covers
everything under it. Entries are separated by commas or spaces; backticks are ignored.

With `CLAIMS=on`, when the relay launches the task it records the claim in `$STATE_DIR/status/<lane>.claims`. The
claim stands until that task runs `cc-parallel done`, or the lane moves on to another task. Before it launches any
other task (or sprint), the relay checks the new task's claims against:

- **every other lane's standing claim.** Two claims overlap when one's literal start (the part before any `*`, `?` or
  `[`) begins the other's, so `src/*` and `src/api.txt` overlap, and `src/` and `docs/` don't. This errs on the side of
  an overlap.
- **every file another lane has changed that isn't on the base yet**, as the conflict radar last saw it (its branch
  since `main`, plus uncommitted and untracked files). This covers a lane that already ran `done` but whose work hasn't
  landed. A file that is now the same as on the base (it landed, or was put back) doesn't count.

When either meets the new claims, the launch waits in the inbox, and `status` and `relay.log` say why:

```
HOLD C-20261218T081828-00-launch.txt: its Files (src/api.txt) overlap lane B's open task T5 (src/*,docs/API.md); waits for B to run done (or: cc-parallel claims let C)
```

It goes on the first poll after the other lane is done (or its change lands). `HELD_WARN_MIN` still warns about one
that waits too long. The lane's kickoff names its claims, so the agent knows which files are its own.

A `ground` (read-only) or `resume` launch claims nothing and is never held, and neither is a review task. A task with no
`**Files:**` line claims nothing; with `CLAIMS_UNDECLARED=reject` the relay refuses it instead, so every task has to
say what it will touch. A hand-typed `cc-parallel launch` is not held, but records its claim.

```
cc-parallel claims                       the claims standing now
cc-parallel claims check LANE FILE [MODE]   would this launch wait, and why (works with CLAIMS off too)
cc-parallel claims let LANE              let the lane's next launch through once, whatever it meets
cc-parallel claims release LANE          drop the lane's claim (say, its task was abandoned without done)
```

The radar ([RELAY.md](RELAY.md#the-conflict-radar)) is what sees changed files; with `CONFLICT_RADAR=off` only claims
count. Lanes on other machines have claims too, but the radar does not read their files.

## 2. Acting on an overlap while it is small

The conflict radar already notices when two lanes have changed the same file. With `CONFLICT_ACT`, the relay also acts
on a new pair. Of the two lanes, the one on an unfinished task (not done since it started) that started later gets a
note, typed into its session like any relay (a file `<code>_OVERLAP_<time>.md` in `PROMPT_DIR`). The relay never types
anything else into a lane. The note names the other lane, its task and the files, and says:

- `tell`: if your task doesn't need these files, put them back as on the base; otherwise keep your changes to them
  small (no reformatting, renaming or moving code you don't need to touch), commit often, and rebase when the other
  lane's work lands. Carry on meanwhile.
- `pause`: the same first step; otherwise stop editing, commit what you have (a work-in-progress commit is fine), and
  end your turn without new edits until told to carry on, or until the person says so.

Each pair gets one note while it lasts (`$STATE_DIR/status/conflicts.d/<pair>.act`). The told lane gets a second note,
`<code>_REBASE_<time>-<lane>.md` (rebase onto the base now, run the tests, carry on, and with `pause` "your pause is
over"), when:

- the other lane's work lands through the merge queue,
- the pair clears (neither changes those files now), or
- with `pause` and no merge queue, the other lane runs `done`.

With `CONFLICT_ACT` set, any lane still on its task that is changing files that just landed through the merge queue
gets the same rebase note, overlap or not. Lanes that already ran `done` are left alone: the merge queue rebases their
work when it lands. Every note is logged as `OVERLAP <lane>: ...` in `relay.log`.

## 3. The version and changelog, at merge time

When every lane bumps the version and adds a changelog section, every pair of branches conflicts on those lines, even
when their real work doesn't touch. With `MERGE_BUMP=on` (and `MERGE_QUEUE=on`), lanes leave them alone and the merge
queue settles them as each branch lands, after the rebase and before `MERGE_TEST`, in one extra commit:

| Setting | Default | |
|---|---|---|
| `MERGE_VERSION_FILE` | empty | The file holding the version, e.g. `VERSION`, `package.json` or `bin/tool`. Its first `x.y.z` (on the first line matching `MERGE_VERSION_LINE`, an ERE, when set) gets its patch number raised by one. Empty: no version. |
| `MERGE_VERSION_LINE` | empty | Picks the version's line, e.g. `'^VERSION="'` or `'"version":'`. |
| `MERGE_CHANGELOG` | `CHANGELOG.md` | A `## <version> (<date>)` section (`## <code> (<date>)` without a version) goes above the newest `## ` section; the file is made if missing. |
| `MERGE_CHANGES_DIR` | `changes` | Each lane writes its entry, as markdown bullet lines, to `changes/<code>.md`. Different tasks write different files, so these never conflict. The queue moves every entry file into the section and deletes it. With none, the entry is `- <code>: <last commit's subject>`. |
| `MERGE_BUMP_CMD` | empty | Your own step instead: a command (`sh -c`) run in the merge worktree, with `MERGE_LANE`, `MERGE_CODE` and `MERGE_TARGET_SHA` set. The queue commits whatever it changes. |

With `MERGE_BUMP` on, each kickoff tells the lane not to change the version or changelog, and where to write its entry.
A step that fails (no version found, the command exits non-zero) doesn't land the branch, isn't sent back to the lane
(it isn't the lane's fault), and is logged as `MERGE <lane>: ... failed: MERGE_BUMP failed: <why>`. `doctor` checks the
version file on the target. A landing is logged with its version: `landed: on main, rebased, as v1.4.11, tests passed`.

Tests: `tests/claims-smoke.sh` (36 checks).

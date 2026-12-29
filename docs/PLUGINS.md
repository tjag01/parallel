# When you change a skill or a plugin: do running lanes pick it up?

Skills yes, mostly. Plugins no: a running lane keeps the plugin it started with. Parallel tells you which lane that is.

| What you changed | What a running lane does | What Parallel says |
|---|---|---|
| A skill of your own, in `~/.claude/skills` | Picks it up by itself. If the lane has used the skill already, the old text stands until it uses it again | Nothing: there is nothing to do |
| A plugin: updated, turned off or removed | Keeps the old one until you type `/reload-plugins` in the lane, or it restarts | Names the lane, the plugin and both versions |
| A plugin you added | An idle lane often loads it by itself; if not, the same as above | Names it until the lane has loaded it |
| A skill on claude.ai | Reaches this machine when some Claude Code session starts here. After that, as a skill of your own | Names it once the new copy is here, if it came after the lane started |
| A skill in the project, `.claude/skills` | The lane has its own branch's copy, so a change on main arrives when that branch is updated | Names the skill while main's copy is newer |

`cc-parallel status` shows it under the lanes, as one line for all the lanes it is true of:

```
lanes A, C: plugin demo changed since the start (old 1.2, now 1.3): the lane uses the old one until you type /reload-plugins in the lane or it restarts (its next launch does that)
```

`cc-parallel doctor` shows the same line, as a warning for a plugin and a plain note for a skill. Without asking, you see
`old plugin` in the lane's status bar and the whole line on the lane's card on the [dash](DASH.md); the relay looks once
a minute for those two. Nothing is held up by it, and nothing goes to your phone.

**What to do.** Usually nothing: every launch starts a new session, so the lane's next task has the new version. If the
task it is on needs it now, type `/reload-plugins` in the lane while it waits at its prompt. The line goes once Claude Code
says it has reloaded. If it answers that the reload changes MCP tools, `/reload-plugins --force` goes ahead (its next
message then reads the whole conversation again).

## How it knows

A launch and a resume write `~/.local/state/cc-parallel/status/<lane>.loaded`: the names of the plugins that are on, their
versions, and hashes. Later that is compared with what is there now. No file's text is stored, and nothing leaves the
machine. A plugin from a marketplace that is a folder of yours loads from that folder, so there the files are compared,
whatever the version says. Folders named `logs`, `target` or `node_modules` and `*.log` files do not count.

`STALE_CHECK="off"` in the config turns it off.

## What it does not see

- **Lanes on other machines** are not checked: their plugins are on that machine.
- Lanes that run another agent, lanes launched before this version, and lanes that ran `done` or were exited (their next
  task starts a new session) have no line.
- A change on claude.ai that has not reached this machine yet.
- Plugins turned on by managed settings, `--settings`, `--add-dir` or `--plugin-dir`, and folders with more than 2000 files or 20 MB.
- That a lane reloaded is read from the lane's transcript. If a later Claude Code words it differently,
  the line stays until the lane's next launch.
- It needs `python3`. Without it, or when Claude Code's files are missing or have a form Parallel does not know, it says nothing.

This rests on Claude Code's own pages on [skills](https://code.claude.com/docs/en/skills),
[how plugins load](https://code.claude.com/docs/en/plugins/loading) and
[`/reload-plugins`](https://code.claude.com/docs/en/plugins/cli-reference#reload-plugins).

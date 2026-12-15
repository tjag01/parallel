# Autostart: Parallel back after a boot

Parallel runs inside tmux, so it needs no terminal window, but a reboot or a power cut ends the tmux server and
someone has to run `cc-parallel up` again. `cc-parallel autostart` does that for you. It is off until you install it.

```
cc-parallel autostart install            # write the service and enable it for the next boot or login
cc-parallel autostart install --linger   # ... and turn on lingering, so it starts at boot, before anyone logs in
cc-parallel autostart install --now      # ... and also run it now (harmless when the session is already up)
cc-parallel autostart status             # installed or not, enabled/active, lingering, the hold, the last runs
cc-parallel autostart remove             # disable and delete it; the running session and its lanes keep running
```

## What runs at boot

The service runs `cc-parallel autostart run`, which:

1. waits while `HOLD_FILE` says anything but `FREE` on line 1. It is fail-closed, as a launch is: a missing,
   unreadable, empty or unknown hold file waits too. It looks every `AUTOSTART_POLL` seconds (30) and logs each new
   reason once;
2. waits while the first lane's directory is missing (a disk not mounted yet);
3. runs `CC_PARALLEL_NO_ATTACH=1 cc-parallel up`: the tmux session, the lane windows and the relay. Because the hold
   is already FREE, `up` resumes each lane's Claude Code session as it does after any reboot (`RESTORE_SESSIONS`).

Everything it does goes to `<STATE_DIR>/relay/log/autostart.log` (and, on Linux, the journal:
`journalctl --user -u cc-parallel-<SESSION>`). `up` is a no-op for a session that is already up, so running `up`
by hand before or after the service does no harm.

## One service per config

Each config gets its own service, named after its `SESSION`: `cc-parallel-<SESSION>.service`. Run `install` with
the config you want, the same way you run `up` for it:

```
cc-parallel autostart install                                                   # ~/.config/cc-parallel/config
CC_PARALLEL_CONF=~/.config/cc-parallel-other/config cc-parallel autostart install   # a second session
```

The service is written with the config's path and with the `PATH`, `TMUX_TMPDIR`, `SHELL` and `XDG_*` directories
of the shell you ran `install` from, so it finds `claude`, `tmux` and the same tmux socket you use. If you change
any of those later (say, `claude` moves), run `install` again: it rewrites the file.

## Linux: a systemd user service

The file is `~/.config/systemd/user/cc-parallel-<SESSION>.service`. Its choices:

- `Type=simple` with `RemainAfterExit=yes`: a long hold does not keep the rest of your login waiting, and the unit
  stays active once `up` has run.
- `KillMode=process`: stopping the unit (or `autostart remove`) ends only a run still waiting for FREE. tmux, the
  relay and the lanes keep running.
- `Restart=on-failure` after 60 s, at most five times an hour, for an `up` that failed (tmux missing, say).

A systemd *user* manager starts when you log in. To have it start at boot without a login, turn on lingering for
your user, once: `cc-parallel autostart install --linger`, or `loginctl enable-linger $USER`. `status` says which.

On WSL, systemd must be on (`[boot] systemd=true` in `/etc/wsl.conf`, then `wsl --shutdown`), and a WSL distro
itself only starts when something opens it, so autostart there means "when WSL starts".

## macOS: a LaunchAgent

The file is `~/Library/LaunchAgents/io.github.tjag01.cc-parallel-<SESSION>.plist`, with `RunAtLoad`, so it runs at
each login (a LaunchAgent has no "before login"). `AbandonProcessGroup` keeps tmux running when the job ends.
`install --now` loads it at once with `launchctl bootstrap`; `remove` unloads and deletes it.

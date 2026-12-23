# Awake while there is work

Parallel's relay runs on your machine. When a laptop sleeps, the relay and every lane on it stop, and lanes on other
machines finish their task and get nothing new. Closing the lid is enough. `KEEP_AWAKE` stops that while the laptop is
plugged in. It is off until you set it, in `~/.config/cc-parallel/config`:

```bash
KEEP_AWAKE="work"
```

Restart the relay for it to take effect.

| Setting | Default | What it does |
|---|---|---|
| `KEEP_AWAKE` | `off` | `work`: no sleep while there is work. `on`: no sleep whenever the machine is plugged in |
| `KEEP_AWAKE_GRACE` | `900` | with `work`: seconds to stay awake after the last work, so a follow-on can still be queued |
| `KEEP_AWAKE_BATTERY` | empty | empty: only on mains power. A number: on battery too, down to this charge in percent |
| `KEEP_AWAKE_LOCK` | `on` | lock the screen when the lid closes while kept awake (Linux) |

**Work** means: a lane is working, something waits in the inbox or the shared queue (also when it waits for memory or
for another task), or a review, the merge queue or a wake round is running. What you hold or pause by hand does not
count, nor does a lane whose machine cannot be reached.

With `work`, a laptop whose lanes have all run dry goes to sleep, and then nothing outside can queue more. If a
supervisor sends tasks at any hour, use `on`.

## What still puts it to sleep

- **Unplugging it.** With the lid closed it goes to sleep within seconds, as it always did. So a laptop you put in a
  bag does not run hot there.
- **You.** Choosing Suspend or Shut down works as before.
- **Work running out**, with `work`: with the lid closed it sleeps once the grace is over.

Leave a closed laptop that builds where air can reach it. `HOLD_MAX_TEMP_C` ([RELAY.md](RELAY.md#machine-pressure))
holds new launches when it gets hot.

## The screen

A laptop that sleeps locks its screen; one that is kept awake would not. So when the lid closes while it is kept awake,
Parallel locks the desktop session. Lanes go on behind the lock. If you turned GNOME's screen lock off, it stays off.

## How it works

- **Linux:** the relay starts a small process under `systemd-inhibit` that holds the `handle-lid-switch` and `idle`
  locks. systemd grants that to a user who is logged in at the desktop; before the first login after a boot it is
  refused, and the relay tries again every five minutes.
- **macOS:** the same with `caffeinate -is`. A MacBook still sleeps when its lid closes, unless a display is connected.
- **WSL:** Windows decides about sleep; set it in Windows' power settings.

The process lets go when the relay says so, and by itself when the relay has been gone for a minute. A relay that
restarts into an update keeps the lock across the restart.

`cc-parallel status` shows an `awake:` line with the reason, `relay.log` notes each change, and `doctor` tests that the
lock can be had.

## After a restart

Staying awake does not help after a reboot or a power cut: Parallel is down until `cc-parallel up`. Install the
autostart service too, once per config: `cc-parallel autostart install --linger` ([AUTOSTART.md](AUTOSTART.md)).

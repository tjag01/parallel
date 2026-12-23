# Parallel from your phone

Two parts, each optional:

- **The dash on a phone.** The dash's page is laid out for a phone: a **Needs you** box at the top, a header that stays
  in view, one column of lanes, buttons big enough for a thumb, room for the notch. See [DASH.md](DASH.md).
- **Notifications through [ntfy](https://ntfy.sh).** When a lane stops, waits for you or hits its cap, when you hold
  launches, or when a review or a landing goes wrong, the relay sends your phone a notification. With the dash's
  controls on, it carries buttons: **Pause C**, **Lift caps**, **Release launches**, **Let next task start**. A tap
  goes through the same checked path as a dash button. Nothing types into a lane.

## What needs you

The dash's **Needs you** box and the notifications read the same list:

| Kind | When | Button |
|---|---|---|
| `stop` | A lane wrote a STOP file (`STOP_GLOB`): it needs a ruling | Pause the lane |
| `waiting` | A lane's agent has waited for you for two minutes (a permission prompt, or idle mid-task) | Pause the lane |
| `capped` | A lane went over its own spend cap | Lift caps (a plan's cap: `cc-parallel budget lift --plan CODE`) |
| `held` | A launch has waited in the inbox `NTFY_HELD_MIN` minutes, with the relay's reason | Release launches, when the hold is yours |
| `hold` | You (or a dash button) held every launch by hand | Release launches |
| `rollback` | A Parallel update broke the relay, and Parallel went back to the version before ([UPDATE.md](UPDATE.md)) | none |
| `machine` | `HOLD_FILE` or machine pressure holds launches (off by default: that hold is routine) | none: Parallel never touches `HOLD_FILE` |
| `paused` | A lane is paused (on the dash; not sent by default) | Resume the lane |
| `gate` | A lane's next task waits on its review or the merge queue (on the dash; not sent by default) | Let next task start |
| `review` | A review asked for changes, or could not finish | Let next task start |
| `merge` | Work conflicted or failed `MERGE_TEST` and did not land | none |
| `signin` | The Claude Code sign-in on the relay's machine ends soon, can end any time, may have ended, or is gone ([below](#warnings-before-lanes-break)) | none: sign in there |
| `reviews` | Three or more reviews in a row failed, so nothing is being reviewed | none |
| `offline` | A lane's machine ([REMOTE.md](REMOTE.md)) has been unreachable `NTFY_OFFLINE_MIN` minutes while work of its lanes waits | Pause the lane, when it is one |
| `memory` | Swap is at least 90% full and under an eighth of the RAM is available on the relay's machine (Linux and WSL) | none |
| `merged`, `approved` | Work landed; a review approved (not sent by default) | none |

Each is sent **once**. A notification is sent again only when the thing happens again (a newer STOP file, a new wait,
a new cap), and a relay restart sends nothing it has sent already (`$STATE_DIR/ntfy/seen`). At most four are sent
per poll; more than that become one "N more need you".

**Let next task start** is what `cc-parallel review release LANE` does: a launch queued `--after-done` for that lane
starts without waiting for the review's fix or the merge queue. It does not land anything.

## Warnings before lanes break

**`signin`.** Lanes, reviews and wake rounds all stop when the Claude Code sign-in ends, and using Claude Code does not
extend it. The relay asks Claude Code itself once an hour (`claude auth status --text`, 2.1.318 or later): it reads no
credential file, and neither keeps nor logs the account. You hear `SIGNIN_WARN_DAYS` days before the earliest date
it can end, again when it can end any day, and if it has ended or is gone. Run `claude auth login` on that machine.
`cc-parallel signin` says what was last found, `cc-parallel signin check` asks now, and `status` and `doctor` show it.
"Signed out" needs two answers ten minutes apart, on a machine that was seen signed in. It covers the relay's machine,
not the hosts of remote lanes.

**`reviews`.** A failed review is sent as `review`. From the third in a row there is one `reviews` notification
for the whole run of failures instead of one each; a review that works ends the run.

**`offline`.** A machine closed with nothing to do is no news. You hear only when a lane there was mid-task, or has a
launch or relay queued, once per outage and at most once in 12 hours for a machine that comes and goes. Closed it on
purpose? Pause the lane and it stays quiet. While a machine is off, launches for it are told as `offline`, not also as `held`.

**`memory`.** The system may soon stop programs to free memory. It comes and goes with each build, so it is sent at most
once in 12 hours. `HOLD_MIN_FREE_MB` keeps new launches off a machine that is short of memory; it does not see builds
inside lanes that already run.

## Setting it up

1. Pick a topic. On the public server, anyone who knows a topic's name can read it, so make it long and random:

   ```bash
   echo "parallel-$(openssl rand -hex 12)"
   ```

   Or run your own ntfy server, or use an account with an access token (better: the topic is then yours alone).

2. Subscribe to it in the ntfy app on your phone (Android or iOS).

3. In `~/.config/cc-parallel/config`:

   ```bash
   NTFY_URL="https://ntfy.sh/parallel-<your random part>"
   NTFY_TOKEN_FILE="$HOME/.config/cc-parallel/ntfy.token"   # only if your server wants a token; chmod 600
   ```

   The token file holds just the token. It goes to ntfy in a header written to a file only you can read, never on a
   command line, and is never logged or shown.

4. Restart the relay (only its window), then check it:

   ```bash
   cc-parallel ntfy test     # one test notification now
   cc-parallel status        # the ntfy: line
   cc-parallel doctor        # its checks
   ```

Notifications need `curl`.

## Buttons

Buttons need the dash's controls, and a dash your phone can reach:

```bash
DASH="on"
DASH_CONTROLS="on"
DASH_BIND="0.0.0.0"        # your phone on the same network; or keep loopback and use a tunnel (below)
```

Then open `cc-parallel dash url` once on your phone, as [DASH.md](DASH.md) says, so the page itself works there too.

**How a button stays safe.** The dash's token never goes to ntfy: a notification travels through someone's server,
and may be kept there. Instead, each button is a link to `<dash>/act/<name>`, where the name is 144 random bits the
relay made for that one button. Its file in `$STATE_DIR/ntfy/act/` (readable by you alone) names one control, one
lane and when it expires (`NTFY_ACTION_TTL`, an hour). When the ntfy app sends the tap, the dash's server takes the
file (so a second tap, even at the same moment, finds nothing), checks it again exactly as it checks a dash button
(one of six controls, a lane of `LANES`), and writes the same request into `$RELAY/control/`. The relay checks it a
third time and applies it on its next poll. So someone who reads your topic can at most press, once, a button you
were shown, within the hour, and only if they can reach your dash.

- `cc-parallel ntfy revoke`: every button already sent stops working.
- A tap that is late or repeated is answered `410`, and changes nothing.
- The six controls are pause, resume, lift caps, hold, release, and let the next task start. No button launches,
  sends, types, deletes or edits a file.

**Away from home.** The ntfy app sends the tap from your phone, so the phone has to reach the dash. On another
network, put the dash on a private network you trust (Tailscale, WireGuard) and tell Parallel the address the phone
uses:

```bash
NTFY_DASH_URL="http://laptop.your-tailnet.ts.net:8765/"
```

Do not forward the dash's port to the internet. Without a reachable dash, notifications still come, with no buttons.

## What a notification holds

A title (`Parallel: lane C stopped`), a line of text, a priority, and the buttons. The text holds the lane's
status-line label (its model and the first words of its task title); `NTFY_DETAIL="short"` leaves that out too.
Never a prompt, a task file's text, a pane's screen, a path under `~/.config`, the dash token or the ntfy token.
`relay.log` records each one as `NTFY <kind>: sent to <host>`, never the topic.

## Settings

| Setting | Default | |
|---|---|---|
| `NTFY_URL` | empty | The topic's url. Empty: no notifications. |
| `NTFY_TOKEN_FILE` | empty | A file holding an ntfy access token. |
| `NTFY_EVENTS` | `stop waiting capped held hold review merge rollback signin reviews offline disk memory` | What is sent. `disk`: space is low and cleanup cannot fix it. Add `merged`, `approved`, `machine`, `paused`, `gate` or `tasks` (the shared task queue runs low). |
| `NTFY_HELD_MIN` | `10` | A launch held this many minutes is sent (`held`). |
| `NTFY_OFFLINE_MIN` | `15` | A lane's machine unreachable this many minutes, with work waiting, is sent (`offline`). |
| `SIGNIN_CHECK` | `on` | Ask Claude Code hourly when its sign-in ends (only with `NTFY_URL` or `DASH=on`). |
| `SIGNIN_WARN_DAYS` | `3` | Warn this many days before the earliest date it can end. |
| `NTFY_ACTIONS` | `on` | Buttons, when `DASH_CONTROLS=on` and the dash can be reached. |
| `NTFY_ACTION_TTL` | `3600` | Seconds a button works (once). |
| `NTFY_DASH_URL` | empty | The dash's address as the phone reaches it. Empty: `cc-parallel dash url`'s, for a bind off loopback. |
| `NTFY_DETAIL` | `label` | `short`: lane and state only, no task label. |

`ON_CHANGE` still runs as before; ntfy is in addition, and needs no script of yours.

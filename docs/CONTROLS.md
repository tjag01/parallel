# Controls: hold, pause, and the dash's buttons

Two holds you set and lift yourself, from the command line or from buttons on the dash. Neither one types into a lane.
A session that is running finishes its turn; it just gets nothing new until you lift the hold.

| Command | What waits |
|---|---|
| `cc-parallel hold [WHY]` | Every launch of this session, as when `HOLD_FILE` says HOLD: queued launches, plan launches, wake retries, the relay's self-update. Relays to running sessions still go. |
| `cc-parallel release` | Lifts the hand hold. It never touches `HOLD_FILE`: if that says HOLD, launches still wait, and `release` tells you so. |
| `cc-parallel pause LANE [WHY]` | That lane alone: the relay sends it no launch and no relay. What is queued for it stays in the inbox, held. |
| `cc-parallel resume LANE` | Lifts the pause. The held files go out on the relay's next poll. |

To take a queued launch back instead of holding it: `cc-parallel withdraw LANE [WHY]` ([RELAY.md](RELAY.md#taking-one-back)).

`status` shows `+PAUSED` on a paused lane and a `pause:` line with who paused it and why, and a `hold:   HAND HOLD`
line while launches are held by hand. The lane's tmux status line and the dash say `paused` too. Every change is a
`CONTROL` line in `relay.log`.

The hand hold lives in `$STATE_DIR/hold.hand` and a pause in `$STATUS/<lane>.paused`. Both last across relay restarts
and reboots until lifted.

## On the dash

```bash
# in ~/.config/cc-parallel/config
DASH="on"
DASH_CONTROLS="on"
```

Restart the relay. Each lane's card then has a **Pause** (or **Resume**) button, and **Lift caps** when the lane is
capped by its own budget (a lane capped by its plan's budget is lifted with `cc-parallel budget lift --plan CODE`).
The machine box has **Hold all launches** (or **Release launches**). The **Needs you** box at the top repeats the
button that fits each item, and has **Let next task start** for a lane whose next launch waits on its review or the
merge queue (what `cc-parallel review release LANE` does). The same controls can be buttons on a phone notification:
see [PHONE.md](PHONE.md).

How a click is kept safe:

- **A token, even on loopback.** With controls on, the relay makes the token file (`dash.token`, readable by you
  alone). Open the address `cc-parallel dash url` prints once; the server sets a cookie (`HttpOnly`,
  `SameSite=Strict`, one name per port) and moves you to `/`. Without it, the page still shows on loopback, but with
  no buttons, only a line saying how to sign in. Off loopback, nothing shows without the token, as before.
- **Through the relay.** The server does not change anything itself. A click writes one request file,
  `ACTION [LANE]`, into `$RELAY/control/`; the relay checks it again (the action is one of six, the lane is one of
  `LANES`) and applies it on its next poll, before it looks at the inbox. More than 20 waiting requests are refused.
- **No forged clicks.** Every button carries a form key derived from the token, which only a signed-in page holds; a
  request whose `Origin` is not the dash's own is refused; the cookie is never sent by another site. The page still
  has no script (its Content-Security-Policy allows none), and forms may post only to the dash itself.
- **Only these six.** pause, resume, hold, release, lift a lane's caps, and let a lane's next task start (`ungate`).
  There is no button that launches, sends,
  types, deletes, or edits a file.

Scripts can use it too, with the token as a bearer (no form key needed, since browsers cannot send that header for
another site):

```bash
curl -H "Authorization: Bearer $(cat ~/.config/cc-parallel/dash.token)" -d action=pause -d lane=C http://127.0.0.1:8765/control
```

It answers `202` once the request is written; `400` for an unknown action or lane, `401` without the token, `403`
for a wrong origin or form key, `429` when 20 requests already wait.

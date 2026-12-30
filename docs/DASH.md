# The dash: the wall as a web page

`DASH="on"` in the config gives you the wall in a browser: every lane's state, task and time on it, then the relay,
the machine hold, what waits in the inbox and why, recent rejects, the wake, running plans and the sprint metrics.
It is the same picture as `cc-parallel status`, laid out for a phone, in light or dark as the phone is set. At the
top, **Needs you** lists every lane that is stopped, waiting for you, capped, paused or held at its gate, and any hold
on launches, each with its button when the controls are on. On a phone the header stays in view, lanes are one
column, buttons are thumb-sized and the page keeps clear of the notch. To have your phone told when something needs
you, with buttons in the notification, see [PHONE.md](PHONE.md).
A lane that still runs an old plugin or skill says so on its card ([PLUGINS.md](PLUGINS.md)).
Bottom-left it carries the status bar's `PARALLEL v<version>` badge: the running relay's version, red with
`installed vX: restart relay` when that is not the installed one.

It is **read-only** unless you turn on its controls. The page has no script, no form and no button, and the server
answers `GET` and `HEAD` for `/` alone. Nothing on it can type into a lane, queue a launch or change a file.

With `DASH_CONTROLS="on"` the page gains a few buttons: pause or resume a lane, hold or release every launch, lift a
capped lane's caps. They need the token even on loopback, and each click goes to the relay as a checked request.
Nothing on the page can still type into a lane or launch anything. See [CONTROLS.md](CONTROLS.md).

## Turning it on

```bash
# in ~/.config/cc-parallel/config
DASH="on"
```

Then restart the relay (with tmux: kill the relay window, then `cc-parallel up`). The relay writes
`~/.local/state/cc-parallel/dash/index.html` every `DASH_EVERY` (30) seconds, in a process of its own so a slow
render never holds up a poll, and runs the server, which needs `python3` (its standard library only). The page
reloads itself every `DASH_REFRESH` (15) seconds. When the relay stops, so does the server; a page left more than a
few minutes old says so in red at the top.

Open `http://127.0.0.1:8765/` (`cc-parallel dash url` prints it).

## From your phone, on your own network

By default the page listens on loopback only, so only this machine can open it. To reach it from a phone on the
same network:

```bash
DASH_BIND="0.0.0.0"      # or one LAN address of this machine
```

Off loopback a token is needed. The relay makes one the first time, in `~/.config/cc-parallel/dash.token` (readable by
you alone). `cc-parallel dash url` prints the address with the token in it: open that once on the phone. The server
answers with a cookie and moves the page to `/`, so the token leaves the address bar; bookmark that page. Requests with
no token or a wrong one get `401`. Scripts can send `Authorization: Bearer <token>` instead.

- `cc-parallel dash token --new` makes a fresh token (the old one stops working at once); open the new url again.
- Plain HTTP: the token and the page travel unencrypted on your network. Use it on a network you trust, or put it
  behind something that adds TLS (Tailscale, a reverse proxy). Do not forward the port to the internet.
- A second session on the same machine (its own config, e.g. `CC_PARALLEL_CONF`) needs its own `DASH_PORT`.

## What it never shows

No prompt or task file text (a task appears only as its status-line label: model and the title's first words), no
pane screen (`relay/panes/`), no Claude Code argument, no command line from the config (`WAKE_CMD`, `ON_CHANGE`), no
token or file under `~/.config`. Labels and every other text are HTML-escaped. The server logs no request, since a
url may hold the token. On loopback it also refuses a request whose `Host` is not a loopback name, so a web page
elsewhere cannot read it through DNS rebinding. Responses carry `Cache-Control: no-store`, `X-Frame-Options: DENY`
and a Content-Security-Policy that allows no script.

## Commands

| Command | |
|---|---|
| `cc-parallel dash render` | Write the page now. |
| `cc-parallel dash serve` | Serve it in the foreground (what the relay runs). |
| `cc-parallel dash url` | The address to open. Off loopback it holds the token: keep it to yourself. |
| `cc-parallel dash token [--new]` | Make the token file, or a fresh token. Prints only where it is. |

`status` shows a `dash:` line (on or off, the address, the server's pid, the page's age); `doctor` checks `python3`,
the bind, the token file's permissions and that the page is fresh.

## Settings

| Setting | Default | |
|---|---|---|
| `DASH` | `off` | `on`: the relay writes and serves the page. |
| `DASH_BIND` | `127.0.0.1` | Where it listens. Anything but loopback needs the token. |
| `DASH_PORT` | `8765` | Its port. |
| `DASH_TOKEN_FILE` | `~/.config/cc-parallel/dash.token` | The token's file. |
| `DASH_EVERY` | `30` | Seconds between renders. |
| `DASH_REFRESH` | `15` | Seconds between the page's own reloads. |
| `DASH_CONTROLS` | `off` | `on`: pause/resume, hold/release and lift buttons, token needed ([CONTROLS.md](CONTROLS.md)). |

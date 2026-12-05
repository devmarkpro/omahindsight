# Hindsight for the Omarchy bar

See how your [Hindsight](https://github.com/hindsightai/hindsight) memory server is doing without leaving the desktop. A brain icon in the Omarchy bar tells you whether the server answers and how much work it has queued. Click it for a week of memory and LLM activity, what the server is working on right now, and every memory bank.

It works with any Hindsight server, self-hosted or hosted, whether or not you use the coding-agent plugin.

![The Hindsight panel in the Tokyo Night theme](preview.png)

## What you get

In the bar:

- A brain icon in the bar's color while the server is healthy, dimmed when it does not answer, and in the theme's urgent color when it needs attention (failed operations, an unhealthy server, or a rejected API key).
- The number of queued operations beside the icon, while there are any. On a vertical bar the color carries the state alone.
- A tooltip with the status and the queued and failed counts.

In the panel:

- Status and server version, and a "What's new in Hindsight" row when a newer release is out.
- Totals across all banks: queued and failed operations, memories waiting for consolidation, memories, observations, and documents.
- Memories added over the last 7 days. The solid part of each bar is facts, as extracted. The lighter part on top is observations, which is what consolidation made of them. A week of empty bars means nothing is writing to the server.
- LLM tokens over the last 7 days, with a dot on days that had failed calls. The header gives the week's tokens, calls, and failures.
- Running now: operations in progress, such as a consolidation, with a progress bar when the server reports one.
- Every memory bank with its memory count, queued and failed operations, and when it was last written to.
- Server details: version, uptime, database pool use, and memory in use.

Hover a bar in a chart to see that day's numbers.

## Install

You need Omarchy 4.5 or later and a Hindsight server the machine can reach.

Find Hindsight on the [Omarchy plugin marketplace](https://plugins.omarchy.org/), or install it straight from GitHub:

```sh
omarchy plugin add https://github.com/devmarkpro/omahindsight.git --enable
```

The icon lands in the right section of the bar. To move it:

```sh
omarchy bar move io.github.devmarkpro.hindsight --section center
```

With a local server on the default port (`http://127.0.0.1:8888`) there is nothing else to set up.

## Configure

Change settings in the bar settings, on the widget's entry in `~/.config/omarchy/shell.json`, or from a terminal:

```sh
omarchy bar set io.github.devmarkpro.hindsight apiUrl http://192.168.1.20:8888
```

Changes apply as soon as they are saved.

| Setting | Default | What it does |
| --- | --- | --- |
| `apiUrl` | `http://127.0.0.1:8888` | Base URL of the Hindsight API. Plain `http` or `https`, without credentials, query, or fragment. |
| `apiTokenFile` | empty | Path to a file holding only the API key. `~` is expanded. Used before `apiToken`. |
| `apiToken` | empty | The API key itself, when you'd rather not use a file. |
| `dashboardUrl` | `http://127.0.0.1:9999` | Opened by right-click and the Open dashboard row. Leave it empty to hide both. |
| `refreshIntervalSec` | `30` | How often the icon refreshes while the panel is closed, from 10 to 3600 seconds. |
| `pollInBackground` | `true` | Turn it off and nothing is fetched until you open the panel. |
| `showQueueCount` | `true` | Show the queued count beside the icon. |
| `checkForUpdates` | `true` | Look up the latest Hindsight release once a day. |

For example, a local server polled once a minute:

```json
{ "id": "io.github.devmarkpro.hindsight", "refreshIntervalSec": 60 }
```

### Hosted Hindsight and API keys

For a hosted or remote server, set `apiUrl` to its address and give the widget an API key. Put the key in a file rather than in `shell.json`, which is plain text and often ends up in a dotfiles repository:

```sh
mkdir -p ~/.config/hindsight
install -m 600 /dev/null ~/.config/hindsight/api-key
$EDITOR ~/.config/hindsight/api-key   # paste the key on the first line
```

```json
{
  "id": "io.github.devmarkpro.hindsight",
  "apiUrl": "https://api.hindsight.vectorize.io",
  "apiTokenFile": "~/.config/hindsight/api-key",
  "dashboardUrl": ""
}
```

The widget sends the key as `Authorization: Bearer <key>`, the same header the Hindsight clients use. It rereads the file when it changes, so rotating a key needs no reload.

The key only travels over `https`, or over plain `http` to this machine. With any other `http` address the widget sends nothing and says so in the panel. When the server turns a request down, the panel says whether the key is missing, rejected, or unreadable from the file. A hosted server may not offer the charts or the server details; the rest of the panel still works.

## Use

| Input | Action |
| --- | --- |
| Left click | Open or close the panel |
| Middle click | Refresh now |
| Right click | Open the dashboard |
| `R` in the panel | Refresh |
| `D` in the panel | Open the dashboard |
| `U` in the panel | Open the release notes, when an update is out |
| Arrow keys and Enter | Move between the panel's actions and run one |
| Esc | Close |

To open it from a keybinding:

```sh
omarchy-shell io.github.devmarkpro.hindsight toggle
```

## In every theme

The panel takes its colors from the current Omarchy theme.

| Ethereal | Catppuccin Latte | Gruvbox | Rosé Pine |
| --- | --- | --- | --- |
| ![Ethereal](docs/screenshots/ethereal.png) | ![Catppuccin Latte](docs/screenshots/catppuccin-latte.png) | ![Gruvbox](docs/screenshots/gruvbox.png) | ![Rosé Pine](docs/screenshots/rose-pine.png) |

The screenshots use a demo server with made-up banks.

## Privacy

The widget talks to your Hindsight server and nothing else, apart from one anonymous request a day to GitHub to look up the latest Hindsight release. That request carries no API key and nothing about your server. Set `checkForUpdates` to `false` to turn it off. The widget starts no programs of its own except `xdg-open`, when you open the dashboard or the release notes.

[How it works](docs/architecture.md) lists every request it makes and how it handles what comes back.

## Update and remove

```sh
omarchy plugin update io.github.devmarkpro.hindsight
```

```sh
omarchy plugin disable io.github.devmarkpro.hindsight
omarchy plugin remove io.github.devmarkpro.hindsight
```

The plugin keeps no other state. If you made a key file, delete it yourself.

## More

- [How it works](docs/architecture.md): the parts, every request, security rules, and the update check.
- [Development](docs/development.md): tests, linting, trying a change in the bar, and new screenshots.

## License

MIT. See [LICENSE](LICENSE).

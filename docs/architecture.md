# How it works

This page is for anyone reviewing the plugin or changing it. It covers the parts, every request the widget makes, how it treats what comes back, and the update check. For installing and configuring, see the [README](../README.md).

## The parts

The plugin is one bar widget that runs inside `omarchy-shell`. It starts no second Quickshell process. It reaches the bar only through the shell's `PluginBarApi` facade and `qs.Ui` components.

```text
manifest.json    Plugin manifest: the bar widget and its settings schema
Panel.qml        The bar icon and the panel, built on Ui.Panel and Ui.KeyboardPanel
Service.qml      Polls the Hindsight HTTP API: status, history, running operations
Fetcher.qml      One GET with a size cap, JSON parsing, and an abort that silences callbacks
UpdateCheck.qml  The daily lookup of the latest Hindsight release on GitHub
Model.js         Parsing, validation, and formatting, with no QML and no I/O
i18n/en.json     Every string the widget shows
tests/           Unit tests for Model.js, run with node
tools/           A demo Hindsight server for screenshots
```

`Model.js` holds every decision that does not need QML: which URLs and keys are acceptable, how responses become numbers, how the status is worked out, and how values are formatted. Keeping it pure is what lets the tests run under plain `node`.

Each widget instance owns its own `Service` and `UpdateCheck`. With two monitors there are two bars, so two instances and twice the polling. The shell gives third-party plugins no way to share one service between widgets. Against a local server that costs a few small GETs every 30 seconds per bar.

## Status polling

`Service.refresh()` feeds the bar icon. With the defaults it runs at startup, every 30 seconds while the panel is closed, and every 5 seconds while it is open. With `pollInBackground` off, nothing runs on its own until the panel opens: not at startup, not on a settings change, not on a timer. A middle click still refreshes.

1. `GET /health`. If that fails, the poll stops and the widget shows Offline. A 401 or 403 here means the server wants a key, and a 503 means it is up but unhealthy.
2. Otherwise, all at once:
   - `GET /version`, for the version and feature flags.
   - `GET /v1/default/banks?limit=50`, then `GET /v1/default/banks/<id>/stats` for each bank.
   - `GET /metrics`, only while the panel is open.

Results land together when the last request settles, so the bar never shows half an update. A refresh asked for while one is running is folded into one more pass afterwards. Changing the URL or the key drops a poll that is under way, so none of its later requests go to the new server.

The status comes from `Model.status()`:

| Status | When |
| --- | --- |
| offline | `/health` did not answer |
| unauthorized | the server answered 401 or 403 |
| degraded | it answered but is not healthy or has no database, answered `/health` with 503, could not list its banks, or redirected to another address |
| failed | healthy, with failed operations on record |
| busy | healthy, with operations queued |
| idle | healthy and caught up |

## Panel insights

While the panel is open, each status poll also calls `Service.refreshInsights()`:

- `GET /v1/default/banks/<id>/operations?status=processing&exclude_parents=true&limit=10`, for banks with queued or running work only. The bank's stats report both: `pending_operations` counts queued work, and `operations_by_status.processing` running work. At most 5 running operations are shown.
- `GET /v1/default/banks/<id>/stats/memories-timeseries?period=7d` for each bank.
- `GET /v1/default/banks/<id>/llm-requests/stats?period=7d` for each bank, only when `/version` reports `llm_trace`.

The two history endpoints return daily numbers, so they are fetched at most once a minute, or sooner when the set of banks changes. `Model.history()` adds the banks up per UTC day, because that is how the server buckets them. Insights have their own `Fetcher`, so a status poll never cancels them, and a timeout keeps the last complete week on screen. Closing the panel stops all of this.

## Limits and untrusted data

Everything the server returns is treated as untrusted:

- Every request has a time limit: 5 seconds for a status poll, 10 for an insights pass. A response over 2 MB is cut off by `curl --max-filesize` as it downloads, and checked again before parsing.
- Requests run through `curl --disable` without `-L`, so user curl configuration files are ignored and redirects are never followed automatically. A redirect to another origin (scheme, host, or port) is refused before any follow-up request is sent, so the API key never leaves the configured origin, and the widget stops talking to that server until the URL or key changes. Same-origin redirects are followed up to 3 hops. To fix a server that redirects elsewhere, set `apiUrl` to the address that answers.
- Counts go through `Model.count()`, which turns anything that is not a finite, non-negative number into 0.
- Names are trimmed, stripped of control characters, and cut to 120 characters. Lists are capped: 50 banks, 400 buckets per response, 5 running operations.
- Every `Text` element uses `Text.PlainText`, so a bank name that looks like HTML stays literal text. The tests check this with markup-shaped input.
- Bank ids go into URLs through `encodeURIComponent`, so an id such as `../../health` cannot change the path. The id used in requests is exactly what the server sent; only the name shown is cleaned.

## Settings and API keys

`Model.normalizeBaseUrl()` accepts `http(s)://host[:port][/path]` and nothing else: no credentials, no query, no fragment, at most 200 characters. Anything else shows as an invalid URL and nothing is sent.

The key comes from `apiTokenFile` when that is set, otherwise from `apiToken`:

- The file is read with Quickshell's `FileView`, watched for changes. Only its first line counts.
- `Model.cleanToken()` drops a pasted `Bearer ` prefix and refuses anything with spaces or control characters, which could not be a key and could split the header.
- `Model.tokenAllowed()` lets the key go only over `https`, or over `http` to `localhost`, `127.x.x.x`, or `[::1]`. With any other `http` address the widget sends no request at all.
- The key is sent as `Authorization: Bearer <key>` to the configured server only. It never appears in the bar, the panel, or the log, and the update check never sends it.

Settings arrive as separate bindings, URL first and key second. A 150 ms settle timer waits for both, so the first request never goes out without its key.

## Update check

`UpdateCheck.qml` asks GitHub for the latest release at most once a day:

- One anonymous `GET https://api.github.com/repos/hindsightai/hindsight/releases/latest`, 30 seconds after the shell starts and then every 24 hours by the wall clock, so a laptop that slept catches up. After a failure it tries again in 6 hours.
- It sends no API key, no server address, and nothing about your banks. The response is capped at 1 MB.
- `Model.release()` ignores drafts and pre-releases and accepts only a `vMAJOR.MINOR.PATCH` tag. The release notes link is built from that version, not taken from the response.
- The panel shows the update when the release is newer than the `api_version` your server reports in `/version`.
- `checkForUpdates: false` stops it, and nothing contacts GitHub.

## Programs it starts

- `curl`, through `Quickshell.Io.Process` with an argument list (never a shell string), for HTTP GET requests. It passes `--disable` as the first argument so user `.curlrc` files cannot change redirect or tracing behavior, runs without `-L` so off-origin redirects are refused before a second request goes out, bypasses proxies (`--noproxy *`) on loopback addresses so an inherited `http_proxy` or `ALL_PROXY` cannot carry a local key off the machine, unsets `SSLKEYLOGFILE`, and passes `Authorization` through the process environment (`--variable` and `--expand-header`) rather than command-line arguments.
- `xdg-open`, through `Quickshell.execDetached` with an argument list (never a shell string), for the dashboard URL and the release notes page. The dashboard URL goes through the same `normalizeBaseUrl()` check as the API URL.

## Security baseline

The plugin follows the Omarchy marketplace baseline: no symlinks, no `curl` or `wget` piped to a shell, no unpinned remote installs, no sudoers rules, and no PID files. It needs no root, installs no packages, and writes no files.

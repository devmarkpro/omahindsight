# Development

How to work on the plugin: run the checks, try a change in the bar, and take new screenshots. [How it works](architecture.md) explains the parts.

## Checks

Three checks should pass before a change goes in:

```sh
node --test tests/
omarchy plugin validate .
```

and qmllint against the shell's real types. `qmllint -I "$OMARCHY_PATH/shell"` cannot resolve the shell's `qs.*` modules, because it looks for them under a `qs/` folder. Point it at a folder with a `qs` link to the shell instead, and keep that link outside the plugin folder (Omarchy refuses symlinks inside one):

```sh
QS_IMPORTS=$(mktemp -d) && ln -s "$OMARCHY_PATH/shell" "$QS_IMPORTS/qs"
qmllint -W 0 -I "$QS_IMPORTS" Panel.qml Service.qml Fetcher.qml UpdateCheck.qml
```

`-W 0` makes any warning fail the run. On Arch, qmllint lives in `/usr/lib/qt6/bin/`.

Logic that does not need QML belongs in `Model.js`, with a test in `tests/model.test.mjs`. The tests load `Model.js` as it ships, so there is no build step.

## Trying a change in the bar

Copy the checkout into the plugins folder. Copy rather than link, because Omarchy refuses symlinks inside a plugin folder:

```sh
rsync -a --delete --exclude .git --exclude .gitignore ./ ~/.config/omarchy/plugins/io.github.devmarkpro.hindsight/
omarchy plugin enable io.github.devmarkpro.hindsight
```

Saving a file there reloads the plugin's strings, but not its QML. On Omarchy 4.5 even `omarchy-shell shell rescanPlugins` brings the widget back from the shell's cached copy of the old code, because the shell clears that cache only where `Qt.clearComponentCache` exists. To see a QML change, restart the shell:

```sh
omarchy-restart-shell
```

Settings are different: a change to the widget's entry in `~/.config/omarchy/shell.json` applies right away.

The panel takes keyboard focus when it opens, and a click outside it closes it. When you open it over IPC for a screenshot, keep your hands off the mouse and keyboard, or your next key press lands in the panel.

`console.log` from the widget does not show up in the journal. The shell's full log does have its errors and layer events:

```sh
quickshell log -r "*.debug=true" /run/user/$UID/quickshell/by-id/<instance>/log.qslog
```

`quickshell list --all` names the running instance.

## Screenshots

The screenshots in `docs/screenshots/` and `preview.png` come from `tools/demo_server.py`, a small read-only Hindsight API with made-up banks, a believable week of activity, a running consolidation, and an older server version, so the update notice shows. Using it keeps real bank names out of the repository.

1. Start it: `python3 tools/demo_server.py 18890`.
2. Point the widget at it: `omarchy bar set io.github.devmarkpro.hindsight apiUrl http://127.0.0.1:18890`.
3. Wait at least 30 seconds after the shell starts, so the update check has run.
4. For each theme: `omarchy theme set <theme>`, then `omarchy-shell io.github.devmarkpro.hindsight open`, then `grim`, and crop to the panel.
5. Set `apiUrl` back and stop the server.

`preview.png` at the repository root is the image the Omarchy marketplace shows for the listing.

## Publishing

The marketplace wants one plugin per public GitHub repository, with `manifest.json`, `README.md`, and `LICENSE` at the root and an optional `preview.png`. Before submitting or updating a listing, run the checks above, then use the forms on the [publish page](https://plugins.omarchy.org/publish.html). The marketplace verifies a specific commit, so later commits show as unverified until they go through its update form.

Bump `version` in `manifest.json` for every release.

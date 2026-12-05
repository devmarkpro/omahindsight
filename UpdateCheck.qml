import QtQuick
import "Model.js" as Model

// Looks up the latest Hindsight release on GitHub, at most once a day. It
// sends no API key and nothing about the server: one anonymous GET to
// Model.RELEASES_API. Turned off by the checkForUpdates setting.
Item {
  id: check

  property bool active: true
  property int intervalMs: 24 * 3600 * 1000
  // After a failure, try again sooner than a full day.
  property int retryMs: 6 * 3600 * 1000
  // Give the shell and the network a moment at login.
  property int startDelayMs: 30000

  // { version, url } of the latest release, or null when unknown.
  property var latest: null
  property double checkedAt: 0
  property double _nextAt: 0

  onActiveChanged: if (!active) {
    fetcher.abortAll()
    latest = null
    _nextAt = 0
  }

  function checkNow() {
    if (!active) return
    fetcher.abortAll()
    _nextAt = Date.now() + retryMs
    fetcher.get(Model.RELEASES_API, { "Accept": "application/vnd.github+json" }, function(ok, data) {
      const found = ok ? Model.release(data) : null
      if (!found) return
      check.latest = found
      check.checkedAt = Date.now()
      check._nextAt = check.checkedAt + check.intervalMs
    })
  }

  // A release response is about 100 KB; anything near the cap is not one.
  Fetcher { id: fetcher; maxResponseBytes: 1024 * 1024 }

  Timer {
    interval: check.startDelayMs
    running: check.active && check._nextAt === 0
    onTriggered: check.checkNow()
  }

  // Wall-clock based, so a suspended laptop catches up after it wakes.
  Timer {
    interval: 15 * 60 * 1000
    repeat: true
    running: check.active && check._nextAt > 0
    onTriggered: if (Date.now() >= check._nextAt) check.checkNow()
  }

  Component.onDestruction: fetcher.abortAll()
}

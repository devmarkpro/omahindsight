pragma ComponentBehavior: Bound
import QtQuick
import Quickshell.Io
import "Model.js" as Model

// The widget's one way to make a GET: a size cap, JSON parsing, no automatic
// redirects, and an abort that silences callbacks. Each caller owns a Fetcher,
// so aborting one batch of requests never cancels another's.
//
// Runs `curl --disable` without `-L` so user .curlrc files are ignored, an
// off-origin redirect is refused before any follow-up request is issued, and an
// Authorization header never leaves the configured origin. Credentials go
// through the process environment via curl's --variable/--expand-header rather
// than argv.
QtObject {
  id: fetcher

  property int maxResponseBytes: 2 * 1024 * 1024
  property int timeoutMs: 10000
  property int maxRedirects: 3
  property int _nextId: 1
  property var _inflight: []

  // done(ok, dataOrErrorCode) runs at most once, and never after abortAll().
  // Error codes: "unreachable", "too-large", "bad-json", "redirected",
  // "http-<status>".
  function get(url, headers, done, rawText) {
    const wantOrigin = Model.origin(url)
    if (wantOrigin === "") {
      Qt.callLater(function() { done(false, "unreachable") })
      return
    }
    const entry = {
      id: _nextId++,
      wantOrigin: wantOrigin,
      headers: headers || {},
      done: done,
      rawText: !!rawText,
      hopsLeft: fetcher.maxRedirects,
      proc: null,
      cancelled: false,
      settled: false
    }
    _inflight.push(entry)
    _startHop(entry, url)
  }

  function _startHop(entry, currentUrl) {
    if (entry.cancelled || entry.settled) return
    // Model.curlRequest puts --disable first so user .curlrc files cannot
    // enable redirect following, credential forwarding, or request tracing.
    const req = Model.curlRequest(currentUrl, entry.headers, fetcher.timeoutMs, fetcher.maxResponseBytes)

    // Pass only the integer requestId into the QML object so the JS entry
    // stays in _inflight without round-tripping through QVariantMap.
    const proc = requestComponent.createObject(fetcher, {
      command: req.command,
      environment: req.environment,
      requestId: entry.id
    }) as Process
    if (!proc) {
      _finish(entry, false, "unreachable")
      return
    }
    entry.proc = proc
    proc.running = true
  }

  function _findEntry(requestId) {
    for (let i = 0; i < _inflight.length; i++) {
      if (_inflight[i].id === requestId) return _inflight[i]
    }
    return null
  }

  function _onProcessDone(requestId, proc, exitCode, outText) {
    proc.destroy()
    const entry = _findEntry(requestId)
    if (!entry) return
    if (entry.proc === proc) entry.proc = null
    if (entry.cancelled || entry.settled) return

    const res = Model.parseCurlResponse(outText, exitCode, entry.wantOrigin, fetcher.maxResponseBytes)
    if (res.redirect) {
      if (entry.hopsLeft > 0) {
        entry.hopsLeft--
        _startHop(entry, res.redirect)
      } else {
        _finish(entry, false, "redirected")
      }
      return
    }
    if (!res.ok) {
      _finish(entry, false, res.error)
      return
    }
    if (entry.rawText) {
      _finish(entry, true, res.body)
      return
    }
    let data = null
    try { data = JSON.parse(res.body) } catch (e) {
      _finish(entry, false, "bad-json")
      return
    }
    _finish(entry, true, data)
  }

  function _finish(entry, ok, data) {
    if (entry.settled || entry.cancelled) return
    entry.settled = true
    _forget(entry)
    entry.done(ok, data)
  }

  function abortAll() {
    const list = _inflight
    _inflight = []
    for (let i = 0; i < list.length; i++) {
      list[i].cancelled = true
      const p = list[i].proc
      list[i].proc = null
      if (p) {
        p.requestId = 0
        if (p.running) p.running = false
        p.destroy()
      }
    }
  }

  function _forget(entry) {
    for (let i = 0; i < _inflight.length; i++) {
      if (_inflight[i].id === entry.id) {
        _inflight.splice(i, 1)
        return
      }
    }
  }

  property Component _requestComponent: Component {
    id: requestComponent

    Process {
      id: proc
      property int requestId: 0
      property bool exited: false
      property bool stdoutDone: false
      property int code: -1
      property string outText: ""

      stdout: StdioCollector {
        id: stdoutCollector
        waitForEnd: true
        onStreamFinished: {
          proc.outText = String(stdoutCollector.text || "")
          proc.stdoutDone = true
          proc.tryFinish()
        }
      }

      onExited: function(exitCode) {
        proc.code = exitCode
        proc.exited = true
        proc.tryFinish()
      }

      onRunningChanged: {
        if (!proc.running && !proc.exited) {
          proc.code = -1
          proc.exited = true
          proc.stdoutDone = true
          proc.tryFinish()
        }
      }

      function tryFinish() {
        if (!proc.exited || !proc.stdoutDone) return
        if (proc.requestId !== 0) {
          const rid = proc.requestId
          proc.requestId = 0
          fetcher._onProcessDone(rid, proc, proc.code, proc.outText)
        }
      }
    }
  }

  Component.onDestruction: abortAll()
}

import QtQuick
import "Model.js" as Model

// The widget's one way to make a GET: a size cap, JSON parsing, and an abort
// that silences callbacks. Each caller owns a Fetcher, so aborting one batch
// of requests never cancels another's.
QtObject {
  id: fetcher

  property int maxResponseBytes: 2 * 1024 * 1024
  property var _inflight: []

  // done(ok, dataOrErrorCode) runs at most once, and never after abortAll().
  // Error codes: "unreachable", "too-large", "bad-json", "redirected",
  // "http-<status>".
  function get(url, headers, done, rawText) {
    const xhr = new XMLHttpRequest()
    const entry = { xhr: xhr, cancelled: false, settled: false }
    const wantOrigin = Model.origin(url)
    _inflight.push(entry)

    function finish(ok, data) {
      if (entry.settled || entry.cancelled) return
      entry.settled = true
      fetcher._forget(entry)
      done(ok, data)
    }

    function fail(code) {
      finish(false, code)
      try { xhr.abort() } catch (e) {}
    }

    // Qt's XMLHttpRequest follows redirects by itself, request headers
    // included, and offers no way to stop it. responseURL is the only sign
    // that one happened. A response from another origin is refused, so its
    // data is never used, and Service stops talking to the server.
    function leftOrigin() {
      return xhr.responseURL !== undefined && xhr.responseURL !== ""
        && Model.origin(xhr.responseURL) !== wantOrigin
    }

    xhr.onreadystatechange = function() {
      if (entry.settled || entry.cancelled) return
      if (xhr.readyState === XMLHttpRequest.HEADERS_RECEIVED) {
        if (Number(xhr.getResponseHeader("Content-Length")) > fetcher.maxResponseBytes) fail("too-large")
        return
      }
      if (xhr.readyState === XMLHttpRequest.LOADING) {
        // A server that sends no Content-Length, or a false one, is cut off
        // as soon as the body passes the cap.
        if (leftOrigin()) fail("redirected")
        else if ((xhr.responseText || "").length > fetcher.maxResponseBytes) fail("too-large")
        return
      }
      if (xhr.readyState !== XMLHttpRequest.DONE) return
      if (leftOrigin()) { finish(false, "redirected"); return }
      if (xhr.status === 0) { finish(false, "unreachable"); return }
      if (xhr.status < 200 || xhr.status >= 300) { finish(false, "http-" + xhr.status); return }
      const body = xhr.responseText || ""
      if (body.length > fetcher.maxResponseBytes) { finish(false, "too-large"); return }
      if (rawText) { finish(true, body); return }
      let data = null
      try { data = JSON.parse(body) } catch (e) { finish(false, "bad-json"); return }
      finish(true, data)
    }

    xhr.open("GET", url)
    for (const name in headers) xhr.setRequestHeader(name, headers[name])
    xhr.send()
  }

  function abortAll() {
    const list = _inflight
    _inflight = []
    for (let i = 0; i < list.length; i++) {
      list[i].cancelled = true
      try {
        if (list[i].xhr.readyState !== XMLHttpRequest.DONE) list[i].xhr.abort()
      } catch (e) {}
    }
  }

  function _forget(entry) {
    const i = _inflight.indexOf(entry)
    if (i !== -1) _inflight.splice(i, 1)
  }
}

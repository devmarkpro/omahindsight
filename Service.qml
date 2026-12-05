import QtQuick
import "Model.js" as Model

// Polls a Hindsight server's HTTP API. One instance per bar widget: the shell
// gives third-party plugins no way to share a service between widgets, and
// the requests are a handful of small GETs.
//
// refresh() is the status poll behind the bar icon. It asks /health first;
// only if that answers does it go on to /version, the bank list and each
// bank's /stats (and /metrics when asked). Results land together, when the
// last request settles, so the bar never shows half an update.
//
// refreshInsights() feeds the open panel: 7 days of memory and LLM history
// per bank, and the operations running right now. It has its own requests,
// so a status poll never cancels it.
Item {
  id: service

  property string baseUrl: "http://127.0.0.1:8888"
  // Sent as "Authorization: Bearer <apiToken>" when set. Never logged or shown.
  property string apiToken: ""
  // Hard limits on what one request may take or return.
  property int timeoutMs: 5000
  property int maxResponseBytes: 2 * 1024 * 1024
  // History changes slowly (daily buckets); refetch it at most this often.
  property int historyMaxAgeMs: 60000
  // Whether startup and settings changes may fetch on their own. Off, only
  // an explicit refresh() (the open panel, a click) talks to the server.
  property bool autoRefresh: true

  readonly property string url: Model.normalizeBaseUrl(baseUrl)
  readonly property bool urlValid: url !== ""
  readonly property string token: Model.cleanToken(apiToken)
  readonly property bool hasToken: token !== ""
  // A key is never sent over plain http to another machine.
  readonly property bool tokenBlocked: hasToken && urlValid && !Model.tokenAllowed(url)

  property bool loading: false
  property bool loaded: false
  property bool reachable: false
  property var health: Model.health(null)
  property string apiVersion: ""
  // Feature flags from /version, booleans only.
  property var features: ({})
  readonly property bool llmTrace: features.llm_trace === true
  property var banks: []
  property var totals: Model.totals([])
  property var metrics: Model.parseMetrics("")
  property double updatedAt: 0
  // "", "invalid-url", "insecure-url", "unauthorized", "unhealthy" (a 503
  // from /health), "banks-unavailable", "redirected", "unreachable",
  // "too-large", "bad-json" or "http-<code>". Diagnostic, never shown raw.
  property string error: ""
  readonly property string status: loaded ? Model.status(reachable, health, totals, error) : "loading"
  readonly property bool usable: loaded && reachable && error === ""

  // Insights for the open panel.
  property var history: Model.history([], [], Date.now())
  property double historyAt: 0
  property var running: []

  property int _generation: 0
  property bool _wantMetrics: false
  property bool _queued: false
  property bool _queuedMetrics: false
  property int _insightGeneration: 0
  property bool _insightsLoading: false
  property string _historyBanks: ""
  // Set when the server tries to redirect to another origin: Fetcher refuses
  // the redirect before issuing any follow-up request, and nothing more goes
  // to this server until the URL or key changes.
  property bool _redirectBlocked: false

  // Settings arrive as separate bindings (URL, then key). Wait for them to
  // settle, so a key never trails behind its first, keyless request.
  onUrlChanged: _settingsChanged()
  onTokenChanged: _settingsChanged()
  onUsableChanged: if (!usable) _resetInsights()

  // A batch under way belongs to the old URL and key: drop it, so none of
  // its later requests (bank stats, say) go to the new server, and forget
  // what the old one said.
  function _settingsChanged() {
    _generation++
    watchdog.stop()
    statusFetcher.abortAll()
    loading = false
    loaded = false
    _queued = false
    _redirectBlocked = false
    _resetInsights()
    scheduleRefresh(_wantMetrics)
  }

  function scheduleRefresh(includeMetrics) {
    _queuedMetrics = _queuedMetrics || !!includeMetrics
    settleTimer.restart()
  }

  function refresh(includeMetrics) {
    if (loading) {
      // Coalesce: one more pass once this one lands.
      _queued = true
      _queuedMetrics = _queuedMetrics || !!includeMetrics
      return
    }
    _wantMetrics = !!includeMetrics
    if (!urlValid) {
      _finish({ reachable: false, error: "invalid-url" })
      return
    }
    if (tokenBlocked) {
      _finish({ reachable: false, error: "insecure-url" })
      return
    }

    if (_redirectBlocked) {
      _finish(_answered("redirected"))
      return
    }

    const gen = ++_generation
    loading = true
    watchdog.restart()
    _get(statusFetcher, "/health", gen, function(ok, data) {
      if (!ok) {
        if (_isAuthError(data)) _finish(_answered("unauthorized"))
        // Hindsight answers /health with 503 when it is up but unhealthy.
        else if (data === "http-503") _finish(_answered("unhealthy"))
        else if (data === "redirected") _finish(_answered("redirected"))
        else _finish({ reachable: false, error: data })
        return
      }
      _collect(gen, Model.health(data))
    })
  }

  // The server answered, but with nothing more to show than this error.
  function _answered(error) {
    return { reachable: true, error: error, health: Model.health(null), apiVersion: "", features: {}, banks: [], metrics: null }
  }

  function _collect(gen, healthState) {
    const result = { reachable: true, error: "", health: healthState, apiVersion: "", features: {}, banks: [], metrics: null }
    let pending = 2 + (_wantMetrics ? 1 : 0)
    const bankRows = []

    function settle() {
      if (gen !== service._generation) return
      if (--pending > 0) return
      result.banks = Model.sortBanks(bankRows)
      service._finish(result)
    }

    _get(statusFetcher, "/version", gen, function(ok, data) {
      if (ok) {
        result.apiVersion = Model.version(data)
        result.features = _flags(data && data.features)
      }
      settle()
    })

    _get(statusFetcher, "/v1/default/banks?limit=" + Model.MAX_BANKS, gen, function(ok, data) {
      if (!ok) {
        // Some servers leave /health open and guard the API behind the key.
        // Any other failure means the bank list is missing, not empty.
        result.error = _isAuthError(data) ? "unauthorized" : "banks-unavailable"
        settle()
        return
      }
      const list = Model.bankList(data)
      pending += list.length
      list.forEach(function(bank) {
        _get(statusFetcher, Model.bankPath(bank.bank_id), gen, function(statsOk, stats) {
          bankRows.push(Model.bankFromStats(bank, statsOk ? stats : null))
          settle()
        })
      })
      settle()
    })

    if (_wantMetrics) {
      _get(statusFetcher, "/metrics", gen, function(ok, text) {
        result.metrics = Model.parseMetrics(ok ? text : "")
        settle()
      }, true)
    }
  }

  function _flags(raw) {
    const out = {}
    if (raw && typeof raw === "object") {
      for (const k in raw) if (raw[k] === true || raw[k] === false) out[k] = raw[k]
    }
    return out
  }

  function _isAuthError(code) {
    return code === "http-401" || code === "http-403"
  }

  function _finish(result) {
    watchdog.stop()
    statusFetcher.abortAll()
    reachable = !!result.reachable
    error = result.reachable && _redirectBlocked ? "redirected" : (result.error || "")
    if (result.reachable) {
      health = result.health
      apiVersion = result.apiVersion
      features = result.features
      banks = result.banks
      totals = Model.totals(result.banks)
      if (result.metrics) metrics = result.metrics
      else if (result.error === "unauthorized") metrics = Model.parseMetrics("")
    } else {
      health = Model.health(null)
      apiVersion = ""
      features = {}
      banks = []
      totals = Model.totals([])
      metrics = Model.parseMetrics("")
    }
    loaded = true
    loading = false
    // Last, so a handler on updatedAt sees the finished state.
    updatedAt = Date.now()
    if (_queued) {
      const withMetrics = _queuedMetrics
      _queued = false
      _queuedMetrics = false
      Qt.callLater(function() { service.refresh(withMetrics) })
    }
  }

  // ---- Insights -------------------------------------------------------------

  // Running operations every call, for banks with queued or running work
  // only; history when it is older than historyMaxAgeMs or the set of banks
  // changed.
  function refreshInsights() {
    if (!usable || _insightsLoading) return
    const bankKey = banks.map(function(b) { return b.id }).join("\n")
    const wantHistory = bankKey !== _historyBanks || Date.now() - historyAt >= historyMaxAgeMs
    const busy = banks.filter(function(b) { return b.pending > 0 || b.processing > 0 }).slice(0, Model.MAX_RUNNING)
    if (!wantHistory && busy.length === 0) {
      running = []
      return
    }

    const gen = ++_insightGeneration
    const list = banks.slice()
    const memory = [], llm = [], ops = []
    let pending = busy.length + (wantHistory ? list.length * (llmTrace ? 2 : 1) : 0)
    if (pending === 0) {
      _finishInsights(gen, wantHistory, bankKey, memory, llm, ops)
      return
    }
    _insightsLoading = true
    insightWatchdog.restart()

    function settle() {
      if (gen !== service._insightGeneration) return
      if (--pending > 0) return
      service._finishInsights(gen, wantHistory, bankKey, memory, llm, ops)
    }

    busy.forEach(function(bank) {
      _get(insightFetcher, _bankBase(bank.id) + "/operations?status=processing&exclude_parents=true&limit=10", gen, function(ok, data) {
        if (ok) ops.push({ bankName: bank.name, response: data })
        settle()
      }, false, true)
    })
    if (wantHistory) {
      list.forEach(function(bank) {
        _get(insightFetcher, _bankBase(bank.id) + "/stats/memories-timeseries?period=7d", gen, function(ok, data) {
          if (ok) memory.push(data)
          settle()
        }, false, true)
        if (llmTrace) {
          _get(insightFetcher, _bankBase(bank.id) + "/llm-requests/stats?period=7d", gen, function(ok, data) {
            if (ok) llm.push(data)
            settle()
          }, false, true)
        }
      })
    }
  }

  function _finishInsights(gen, withHistory, bankKey, memory, llm, ops) {
    if (gen !== _insightGeneration) return
    insightWatchdog.stop()
    insightFetcher.abortAll()
    running = Model.runningOperations(ops)
    if (withHistory) {
      history = Model.history(memory, llm, Date.now())
      historyAt = Date.now()
      _historyBanks = bankKey
    }
    _insightsLoading = false
  }

  function _resetInsights() {
    _insightGeneration++
    insightWatchdog.stop()
    insightFetcher.abortAll()
    _insightsLoading = false
    _historyBanks = ""
    historyAt = 0
    history = Model.history([], [], Date.now())
    running = []
  }

  function _bankBase(bankId) {
    return "/v1/default/banks/" + encodeURIComponent(String(bankId))
  }

  // ---- Requests -------------------------------------------------------------

  function _headers(rawText) {
    const h = { "Accept": rawText ? "text/plain" : "application/json" }
    if (hasToken && !tokenBlocked) h["Authorization"] = "Bearer " + token
    return h
  }

  // GET url + path through one of the fetchers. done(ok, dataOrErrorCode)
  // runs unless a newer generation has started since.
  function _get(fetcher, path, gen, done, rawText, insight) {
    if (_redirectBlocked) {
      done(false, "redirected")
      return
    }
    fetcher.get(url + path, _headers(rawText), function(ok, data) {
      if (!ok && data === "redirected") service._redirectBlocked = true
      if (gen !== (insight ? service._insightGeneration : service._generation)) return
      done(ok, data)
    }, rawText)
  }

  Fetcher { id: statusFetcher; maxResponseBytes: service.maxResponseBytes; timeoutMs: service.timeoutMs }
  Fetcher { id: insightFetcher; maxResponseBytes: service.maxResponseBytes; timeoutMs: 10000 }

  Timer {
    id: settleTimer
    interval: 150
    onTriggered: {
      const withMetrics = service._queuedMetrics
      service._queuedMetrics = false
      if (service.autoRefresh) service.refresh(withMetrics)
    }
  }

  Timer {
    id: watchdog
    interval: service.timeoutMs
    onTriggered: {
      service._generation++
      service._finish({ reachable: false, error: "unreachable" })
    }
  }

  // Insights are a nice-to-have: on a timeout, drop this pass and keep
  // showing the last complete one.
  Timer {
    id: insightWatchdog
    interval: service.timeoutMs * 2
    onTriggered: {
      service._insightGeneration++
      insightFetcher.abortAll()
      service._insightsLoading = false
    }
  }

  Component.onDestruction: {
    _generation++
    _insightGeneration++
    statusFetcher.abortAll()
    insightFetcher.abortAll()
  }
}

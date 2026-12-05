.pragma library

// Pure helpers for the Hindsight widget: no QML, no I/O, so tests/model.test.mjs
// can run them under node. Everything the server sends is untrusted; these
// functions bound, clean and coerce it before the UI sees it.

var MAX_BANKS = 50
var MAX_TEXT = 120
var MAX_URL = 200
var HISTORY_DAYS = 7
var MAX_RUNNING = 5
// Where releases are published. The page link is built from a validated tag,
// never taken from the response.
var RELEASES_API = "https://api.github.com/repos/hindsightai/hindsight/releases/latest"
var RELEASE_PAGE = "https://github.com/hindsightai/hindsight/releases/tag/"

function cleanText(value, max) {
  var limit = max > 0 ? max : MAX_TEXT
  var s = value === undefined || value === null ? "" : String(value)
  // Control characters (newlines included) would break a one-line row.
  s = s.replace(/[\u0000-\u001f\u007f-\u009f]+/g, " ").trim()
  if (s.length > limit) s = s.slice(0, limit - 1) + "…"
  return s
}

function count(value) {
  var n = Number(value)
  if (!isFinite(n) || n < 0) return 0
  return Math.min(Math.floor(n), 1e15)
}

// Accepts http(s)://host[:port][/path] and nothing else: no credentials, no
// query, no fragment. Returns "" when the value cannot be used.
function normalizeBaseUrl(value) {
  var s = String(value === undefined || value === null ? "" : value).trim()
  if (s.length === 0 || s.length > MAX_URL) return ""
  var m = /^(https?):\/\/([A-Za-z0-9.-]+|\[[0-9A-Fa-f:]+\])(:[0-9]{1,5})?(\/[A-Za-z0-9._~\/-]*)?$/.exec(s)
  if (!m) return ""
  if (m[3] && Number(m[3].slice(1)) > 65535) return ""
  return s.replace(/\/+$/, "")
}

// An API key as sent in "Authorization: Bearer <key>". Takes the first line,
// drops a pasted "Bearer " prefix, and refuses anything with spaces or
// control characters, which could not be a key and could split the header.
function cleanToken(value) {
  var s = String(value === undefined || value === null ? "" : value)
  s = s.split(/\r?\n/)[0].trim().replace(/^bearer\s+/i, "")
  if (s.length === 0 || s.length > 4096) return ""
  return /^[\x21-\x7e]+$/.test(s) ? s : ""
}

function isLoopbackUrl(url) {
  var m = /^(https?):\/\/(\[[^\]]+\]|[^/:?#@]+)(?::\d+)?(?:[/?#]|$)/i.exec(String(url || ""))
  if (!m) return false
  var host = m[2].toLowerCase()
  return host === "localhost" || host === "[::1]" || /^127\.\d{1,3}\.\d{1,3}\.\d{1,3}$/.test(host)
}

// A key goes only over https, or over plain http to this machine.
function tokenAllowed(url) {
  var m = /^(https?):\/\/(\[[^\]]+\]|[^/:?#@]+)(?::\d+)?(?:[/?#]|$)/i.exec(String(url || ""))
  if (!m) return false
  if (m[1].toLowerCase() === "https") return true
  return isLoopbackUrl(url)
}

// "~/x" -> home + "/x". Returns "" for a relative or unusable path.
function expandPath(path, home) {
  var s = String(path === undefined || path === null ? "" : path).trim()
  if (s.length === 0 || s.length > 1024 || /[\u0000-\u001f]/.test(s)) return ""
  if (s === "~" || s.indexOf("~/") === 0) {
    if (!home || String(home).charAt(0) !== "/") return ""
    s = String(home).replace(/\/+$/, "") + s.slice(1)
  }
  return s.charAt(0) === "/" ? s : ""
}

// "https://Host:443/x" -> "https://host:443": scheme, host and port, with the
// default port filled in, for telling whether a redirect leaves the server.
// Rejects userinfo ("user@host"), invalid ports, and anything not http(s).
function origin(url) {
  var m = /^(https?):\/\/(\[[^\]]+\]|[^/:?#@]+)(?::(\d+))?(?:[/?#]|$)/i.exec(String(url || ""))
  if (!m) return ""
  var scheme = m[1].toLowerCase()
  var port = m[3] ? Number(m[3]) : (scheme === "https" ? 443 : 80)
  if (port < 1 || port > 65535) return ""
  return scheme + "://" + m[2].toLowerCase() + ":" + port
}

// Builds { command, environment } for one curl GET hop.
// --disable must stay curl's first argument so user .curlrc files cannot turn
// on automatic redirect following, credential forwarding, or request tracing.
// Loopback requests add --noproxy * so an inherited http_proxy/ALL_PROXY cannot
// route a plain-HTTP loopback bearer token off-machine, and SSLKEYLOGFILE is
// unset (null in Quickshell Process.environment) so TLS keys are not logged.
function curlRequest(url, headers, timeoutMs, maxResponseBytes) {
  var target = String(url === undefined || url === null ? "" : url)
  var timeoutSec = Math.max(1, Math.ceil((Number(timeoutMs) || 10000) / 1000))
  var maxBytes = Math.max(1, Math.floor(Number(maxResponseBytes) || (2 * 1024 * 1024)))
  var cmd = [
    "curl", "--disable", "-sS", "--globoff",
    "--proto", "=http,https",
    "--max-time", String(timeoutSec),
    "--max-filesize", String(maxBytes),
    "-w", "\n%{http_code}\n%{redirect_url}"
  ]
  if (isLoopbackUrl(target)) {
    cmd.push("--noproxy", "*")
  }
  var env = { "SSLKEYLOGFILE": null }
  var hdrs = headers && typeof headers === "object" ? headers : {}
  for (var name in hdrs) {
    var val = String(hdrs[name] === undefined || hdrs[name] === null ? "" : hdrs[name])
    if (!val || /[\r\n\u0000]/.test(name) || /[\r\n\u0000]/.test(val)) continue
    if (name.toLowerCase() === "authorization") {
      // Environment + --variable keeps the bearer token out of /proc/<pid>/cmdline.
      env["OMAHINDSIGHT_AUTH"] = val
      cmd.push("--variable", "%OMAHINDSIGHT_AUTH", "--expand-header", "Authorization: {{OMAHINDSIGHT_AUTH}}")
    } else {
      cmd.push("-H", name + ": " + val)
    }
  }
  cmd.push("--", target)
  return { command: cmd, environment: env }
}

// Parses stdout from `curl --disable -w "\n%{http_code}\n%{redirect_url}"` without -L.
// Returns { ok: true, body }, { ok: false, redirect }, or { ok: false, error }.
// Off-origin redirects fail here before any follow-up request is issued.
function parseCurlResponse(raw, exitCode, wantOrigin, maxResponseBytes) {
  if (exitCode === 63) return { ok: false, error: "too-large" }
  if (exitCode !== 0) return { ok: false, error: "unreachable" }
  var text = typeof raw === "string" ? raw : ""
  var i2 = text.lastIndexOf("\n")
  if (i2 <= 0) return { ok: false, error: "unreachable" }
  var i1 = text.lastIndexOf("\n", i2 - 1)
  if (i1 < 0) return { ok: false, error: "unreachable" }
  var status = Number(text.slice(i1 + 1, i2))
  var redirectUrl = text.slice(i2 + 1)
  var body = text.slice(0, i1)
  if (!isFinite(status) || status <= 0) return { ok: false, error: "unreachable" }
  if (status === 301 || status === 302 || status === 303 || status === 307 || status === 308) {
    if (redirectUrl && !/[\u0000-\u001f\u007f]/.test(redirectUrl) && wantOrigin && origin(redirectUrl) === wantOrigin) {
      return { ok: false, redirect: redirectUrl }
    }
    return { ok: false, error: "redirected" }
  }
  if (status < 200 || status >= 300) return { ok: false, error: "http-" + status }
  if (maxResponseBytes > 0 && body.length > maxResponseBytes) return { ok: false, error: "too-large" }
  return { ok: true, body: body }
}

function bankPath(bankId) {
  return "/v1/default/banks/" + encodeURIComponent(String(bankId)) + "/stats"
}

// Milliseconds since the epoch, or 0 for anything that is not a sane ISO time.
function parseTime(value) {
  if (typeof value !== "string" || value.length > 40) return 0
  var t = Date.parse(value)
  return isFinite(t) && t > 0 ? t : 0
}

// ---- History (the panel's 7-day charts) ------------------------------------

// The last HISTORY_DAYS UTC dates, oldest first, as "YYYY-MM-DD". The server
// buckets by UTC day, so the keys must too.
function dayKeys(nowMs) {
  var keys = []
  for (var i = HISTORY_DAYS - 1; i >= 0; i--)
    keys.push(new Date(nowMs - i * 86400000).toISOString().slice(0, 10))
  return keys
}

// "2026-12-05" -> { year, month (1-12), day }, for a local Date that shows the
// same calendar day in every time zone.
function dayParts(key) {
  var m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(key || ""))
  return m ? { year: Number(m[1]), month: Number(m[2]), day: Number(m[3]) } : null
}

function _buckets(response) {
  return response && response.buckets instanceof Array ? response.buckets.slice(0, 400) : []
}

// Sums every bank's memories-timeseries and llm-requests/stats responses into
// one row per day. Facts are world facts and experiences, as extracted;
// observations are what consolidation made of them.
function history(memoryResponses, llmResponses, nowMs) {
  var index = {}
  var days = dayKeys(nowMs).map(function(key) {
    var d = { date: key, facts: 0, observations: 0, memories: 0,
              tokens: 0, inputTokens: 0, outputTokens: 0, calls: 0, errors: 0 }
    index[key] = d
    return d
  })
  var h = { days: days, facts: 0, observations: 0, memories: 0, tokens: 0, inputTokens: 0,
            outputTokens: 0, calls: 0, errors: 0, maxMemories: 0, maxTokens: 0,
            memoryAvailable: false, llmAvailable: false }

  ;(memoryResponses || []).forEach(function(r) {
    if (r && r.buckets instanceof Array) h.memoryAvailable = true
    _buckets(r).forEach(function(b) {
      var d = b && typeof b.time === "string" ? index[b.time.slice(0, 10)] : undefined
      if (!d) return
      d.facts += count(b.world) + count(b.experience)
      d.observations += count(b.observation)
    })
  })
  ;(llmResponses || []).forEach(function(r) {
    if (r && r.buckets instanceof Array) h.llmAvailable = true
    _buckets(r).forEach(function(b) {
      var d = b && typeof b.time === "string" ? index[b.time.slice(0, 10)] : undefined
      if (!d) return
      var t = b.tokens && typeof b.tokens === "object" ? b.tokens : {}
      var input = count(t.input), output = count(t.output)
      d.inputTokens += input
      d.outputTokens += output
      d.tokens += count(t.total) || input + output
      d.calls += count(b.total)
      var statuses = b.statuses && typeof b.statuses === "object" ? b.statuses : {}
      for (var k in statuses) if (k !== "success") d.errors += count(statuses[k])
    })
  })

  days.forEach(function(d) {
    d.memories = d.facts + d.observations
    h.facts += d.facts
    h.observations += d.observations
    h.tokens += d.tokens
    h.inputTokens += d.inputTokens
    h.outputTokens += d.outputTokens
    h.calls += d.calls
    h.errors += d.errors
    h.maxMemories = Math.max(h.maxMemories, d.memories)
    h.maxTokens = Math.max(h.maxTokens, d.tokens)
  })
  h.memories = h.facts + h.observations
  return h
}

// ---- Running operations -----------------------------------------------------

var OPERATION_KINDS = ["retain", "batch_retain", "consolidation", "refresh_mental_model",
                       "file_convert_retain", "webhook_delivery", "graph_maintenance"]

// "refreshing_mental_models" -> "refreshing mental models".
function humanize(value) {
  return cleanText(value, 60).replace(/_+/g, " ").trim()
}

// entries: [{ bankName, response }] from GET .../operations?status=processing.
// Returns at most MAX_RUNNING rows, longest-running first.
function runningOperations(entries) {
  var out = []
  ;(entries || []).forEach(function(e) {
    var ops = e && e.response && e.response.operations instanceof Array ? e.response.operations.slice(0, 50) : []
    ops.forEach(function(op) {
      if (!op || op.status !== "processing") return
      var type = typeof op.operation_type === "string" ? op.operation_type : ""
      var p = op.progress && typeof op.progress === "object" ? op.progress : null
      var processed = p ? count(p.processed) : 0
      var total = p ? count(p.total) : 0
      out.push({
        bank: cleanText(e.bankName),
        kind: OPERATION_KINDS.indexOf(type) !== -1 ? type : "other",
        label: humanize(type),
        stage: p ? humanize(p.stage) : "",
        processed: Math.min(processed, total),
        total: total,
        startedAt: parseTime(op.started_at)
      })
    })
  })
  out.sort(function(a, b) { return (a.startedAt || Infinity) - (b.startedAt || Infinity) })
  return out.slice(0, MAX_RUNNING)
}

// ---- Releases ---------------------------------------------------------------

// "v1.3.1" or "1.3.1" -> [1, 3, 1]; null for anything else, pre-releases included.
function parseVersion(value) {
  var m = /^v?(\d{1,6})\.(\d{1,6})\.(\d{1,6})$/.exec(String(value === undefined || value === null ? "" : value).trim())
  return m ? [Number(m[1]), Number(m[2]), Number(m[3])] : null
}

// > 0 when a is newer than b, 0 when equal or either does not parse.
function compareVersions(a, b) {
  var pa = parseVersion(a), pb = parseVersion(b)
  if (!pa || !pb) return 0
  for (var i = 0; i < 3; i++) if (pa[i] !== pb[i]) return pa[i] - pb[i]
  return 0
}

// The releases/latest response -> { version, url }, or null.
function release(response) {
  if (!response || typeof response !== "object" || response.draft || response.prerelease) return null
  var v = parseVersion(response.tag_name)
  if (!v) return null
  var version = v.join(".")
  return { version: version, url: RELEASE_PAGE + "v" + version }
}

function bankFromStats(bank, stats) {
  var s = stats && typeof stats === "object" ? stats : {}
  var byStatus = s.operations_by_status && typeof s.operations_by_status === "object" ? s.operations_by_status : {}
  // The id goes back into request paths, so it stays exactly as the server
  // sent it (bankList has checked it). Only the name is cleaned for display.
  var id = bank && typeof bank.bank_id === "string" ? bank.bank_id : ""
  var name = cleanText(bank && (bank.name || bank.bank_id), MAX_TEXT)
  return {
    id: id,
    name: name !== "" ? name : cleanText(id, MAX_TEXT),
    memories: count(s.total_nodes),
    observations: count(s.total_observations),
    documents: count(s.total_documents),
    pending: count(s.pending_operations),
    // Running now. pending_operations counts only queued work.
    processing: count(byStatus.processing),
    failed: count(s.failed_operations),
    pendingConsolidation: count(s.pending_consolidation),
    failedConsolidation: count(s.failed_consolidation),
    lastWriteAt: parseTime(s.last_memory_write_at),
    lastConsolidatedAt: parseTime(s.last_consolidated_at),
    statsOk: !!stats
  }
}

// The bank list response, bounded. Returns [{ bank_id, name }].
function bankList(response) {
  var raw = response && response.banks instanceof Array ? response.banks : []
  var out = []
  for (var i = 0; i < raw.length && out.length < MAX_BANKS; i++) {
    var b = raw[i]
    if (!b || typeof b.bank_id !== "string" || b.bank_id.length === 0 || b.bank_id.length > 200) continue
    out.push({ bank_id: b.bank_id, name: typeof b.name === "string" ? b.name : b.bank_id })
  }
  return out
}

function totals(banks) {
  var t = { banks: 0, memories: 0, observations: 0, documents: 0, pending: 0, failed: 0,
            pendingConsolidation: 0, failedConsolidation: 0, lastWriteAt: 0 }
  for (var i = 0; i < banks.length; i++) {
    var b = banks[i]
    t.banks++
    t.memories += b.memories
    t.observations += b.observations
    t.documents += b.documents
    t.pending += b.pending
    t.failed += b.failed
    t.pendingConsolidation += b.pendingConsolidation
    t.failedConsolidation += b.failedConsolidation
    if (b.lastWriteAt > t.lastWriteAt) t.lastWriteAt = b.lastWriteAt
  }
  return t
}

// Busiest first, then the most recently written, then by name.
function sortBanks(banks) {
  return banks.slice().sort(function(a, b) {
    var qa = a.pending + a.failed, qb = b.pending + b.failed
    if (qa !== qb) return qb - qa
    if (a.lastWriteAt !== b.lastWriteAt) return b.lastWriteAt - a.lastWriteAt
    return a.name < b.name ? -1 : (a.name > b.name ? 1 : 0)
  })
}

function health(response) {
  var r = response && typeof response === "object" ? response : {}
  return {
    healthy: r.status === "healthy",
    databaseOk: r.database === "connected",
    poolInUse: count(r.db_pool_in_use),
    poolMax: count(r.db_pool_max),
    poolWaiting: count(r.db_pool_waiting)
  }
}

function version(response) {
  var v = response && typeof response.api_version === "string" ? response.api_version : ""
  return /^[0-9A-Za-z.+-]{1,32}$/.test(v) ? v : ""
}

// Reads the handful of Prometheus series the panel shows. Bounded by the
// caller's response-size limit; lines that do not parse are skipped.
function parseMetrics(text) {
  var m = { available: false, llmCalls: 0, llmFailures: 0, inputTokens: 0, outputTokens: 0,
            cachedTokens: 0, rssBytes: 0, startedAt: 0 }
  if (typeof text !== "string" || text.length === 0) return m
  var lines = text.split("\n")
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i]
    if (line.length === 0 || line.charAt(0) === "#") continue
    var match = /^([a-zA-Z_:][a-zA-Z0-9_:]*)(\{[^}]*\})?\s+([-+0-9.eE]+|NaN|\+Inf|-Inf)$/.exec(line)
    if (!match) continue
    var name = match[1], labels = match[2] || "", value = Number(match[3])
    if (!isFinite(value) || value < 0) continue
    if (name === "hindsight_llm_calls_total") {
      m.available = true
      m.llmCalls += value
      if (labels.indexOf('success="false"') !== -1) m.llmFailures += value
    } else if (name === "hindsight_llm_tokens_input_tokens_total") {
      m.available = true
      m.inputTokens += value
    } else if (name === "hindsight_llm_tokens_output_tokens_total") {
      m.available = true
      m.outputTokens += value
    } else if (name === "hindsight_llm_tokens_cached_input_tokens_total") {
      m.cachedTokens += value
    } else if (name === "process_resident_memory_bytes") {
      m.available = true
      m.rssBytes = value
    } else if (name === "process_start_time_seconds") {
      m.startedAt = value * 1000
    }
  }
  return m
}

// offline       - the server did not answer /health
// unauthorized  - it answered 401 or 403: no API key, or a rejected one
// degraded      - it answered, but is not healthy, has no database, answered
//                 /health with 503, could not list its banks, or redirected
// failed        - healthy, with failed operations on record
// busy          - healthy, with operations queued
// idle          - healthy and caught up
function status(reachable, h, t, error) {
  if (!reachable) return "offline"
  if (error === "unauthorized") return "unauthorized"
  if (error) return "degraded"
  if (!h || !h.healthy || !h.databaseOk) return "degraded"
  if (t && (t.failed > 0 || t.failedConsolidation > 0)) return "failed"
  if (t && t.pending > 0) return "busy"
  return "idle"
}

// { value, unit } with value already rounded for display: 950 -> 950,
// 1234 -> 1.2 k, 2500000 -> 2.5 M. The caller formats value for the locale.
function compact(n) {
  var v = Number(n) || 0
  var units = [["G", 1e9], ["M", 1e6], ["k", 1e3]]
  for (var i = 0; i < units.length; i++) {
    if (v >= units[i][1]) {
      var scaled = v / units[i][1]
      return { value: scaled >= 100 ? Math.round(scaled) : Math.round(scaled * 10) / 10, unit: units[i][0], decimals: scaled >= 100 ? 0 : 1 }
    }
  }
  return { value: Math.round(v), unit: "", decimals: 0 }
}

function bytes(n) {
  var v = Number(n) || 0
  var units = [["GB", 1073741824], ["MB", 1048576], ["KB", 1024]]
  for (var i = 0; i < units.length; i++) {
    if (v >= units[i][1]) return { value: Math.round(v / units[i][1] * 10) / 10, unit: units[i][0], decimals: 1 }
  }
  return { value: Math.round(v), unit: "B", decimals: 0 }
}

// { unit: "now"|"minutes"|"hours"|"days"|"never", count }.
function ago(timeMs, nowMs) {
  if (!(timeMs > 0)) return { unit: "never", count: 0 }
  var s = Math.max(0, (nowMs - timeMs) / 1000)
  if (s < 60) return { unit: "now", count: 0 }
  if (s < 3600) return { unit: "minutes", count: Math.floor(s / 60) }
  if (s < 86400) return { unit: "hours", count: Math.floor(s / 3600) }
  return { unit: "days", count: Math.floor(s / 86400) }
}

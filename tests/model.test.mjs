// Unit tests for Model.js. Run: node --test tests/
import { test } from "node:test"
import assert from "node:assert/strict"
import { spawnSync } from "node:child_process"
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"

const source = readFileSync(new URL("../Model.js", import.meta.url), "utf8").replace(/^\.pragma library\s*/m, "")
const names = [...source.matchAll(/^(?:function|var)\s+([A-Za-z_]\w*)/gm)].map(m => m[1])
const Model = new Function(`${source}\nreturn { ${names.join(", ")} }`)()

test("normalizeBaseUrl accepts plain http(s) hosts and strips trailing slashes", () => {
  assert.equal(Model.normalizeBaseUrl("http://127.0.0.1:8888/"), "http://127.0.0.1:8888")
  assert.equal(Model.normalizeBaseUrl(" https://memory.example.com/api "), "https://memory.example.com/api")
  assert.equal(Model.normalizeBaseUrl("http://[::1]:8888"), "http://[::1]:8888")
})

test("normalizeBaseUrl refuses anything else", () => {
  for (const bad of ["", "file:///etc/passwd", "javascript:alert(1)", "http://user:pw@host",
                     "http://host?x=1", "http://host#f", "http://host:99999", "ftp://host",
                     "http://host/$(reboot)", "http://" + "a".repeat(300)]) {
    assert.equal(Model.normalizeBaseUrl(bad), "", bad)
  }
})

test("bankPath encodes ids such as coding-agent::repo", () => {
  assert.equal(Model.bankPath("coding-agent::omahindsight"), "/v1/default/banks/coding-agent%3A%3Aomahindsight/stats")
  assert.equal(Model.bankPath("../../health"), "/v1/default/banks/..%2F..%2Fhealth/stats")
})

test("cleanText strips control characters and bounds length", () => {
  assert.equal(Model.cleanText("a\nb\tc"), "a b c")
  assert.equal(Model.cleanText("x".repeat(500), 10).length, 10)
  assert.equal(Model.cleanText(null), "")
})

test("markup-shaped bank names stay literal text (rendered as PlainText)", () => {
  const evil = '<img src="https://example.invalid/tracker">'
  const bank = Model.bankFromStats({ bank_id: evil, name: evil }, { total_nodes: 1 })
  assert.equal(bank.name, evil)
})

test("bankList drops malformed entries and caps the count", () => {
  const banks = Array.from({ length: 80 }, (_, i) => ({ bank_id: "b" + i }))
  banks.splice(3, 0, { bank_id: 42 }, null, { name: "no id" })
  const list = Model.bankList({ banks })
  assert.equal(list.length, Model.MAX_BANKS)
  assert.ok(list.every(b => typeof b.bank_id === "string"))
  assert.deepEqual(Model.bankList({}), [])
})

test("bankFromStats coerces counts and times", () => {
  const b = Model.bankFromStats({ bank_id: "x" }, {
    total_nodes: 181, total_observations: "122", pending_operations: -4, failed_operations: "nope",
    last_memory_write_at: "2026-12-05T12:45:24.735309+00:00", last_consolidated_at: 12
  })
  assert.equal(b.memories, 181)
  assert.equal(b.observations, 122)
  assert.equal(b.pending, 0)
  assert.equal(b.failed, 0)
  assert.ok(b.lastWriteAt > 0)
  assert.equal(b.lastConsolidatedAt, 0)
  assert.equal(Model.bankFromStats({ bank_id: "y" }, null).statsOk, false)
})

test("totals and status", () => {
  const a = Model.bankFromStats({ bank_id: "a" }, { total_nodes: 5, pending_operations: 2 })
  const b = Model.bankFromStats({ bank_id: "b" }, { total_nodes: 7, failed_operations: 1 })
  const t = Model.totals([a, b])
  assert.equal(t.memories, 12)
  assert.equal(t.pending, 2)
  const healthy = Model.health({ status: "healthy", database: "connected" })
  assert.equal(Model.status(false, healthy, t), "offline")
  assert.equal(Model.status(true, Model.health({ status: "unhealthy" }), t), "degraded")
  assert.equal(Model.status(true, healthy, t), "failed")
  assert.equal(Model.status(true, healthy, Model.totals([a])), "busy")
  assert.equal(Model.status(true, healthy, Model.totals([])), "idle")
})

test("sortBanks puts queued work first", () => {
  const quiet = Model.bankFromStats({ bank_id: "quiet" }, { last_memory_write_at: "2026-12-05T12:00:00Z" })
  const busy = Model.bankFromStats({ bank_id: "busy" }, { pending_operations: 3 })
  assert.deepEqual(Model.sortBanks([quiet, busy]).map(b => b.id), ["busy", "quiet"])
})

test("parseMetrics sums the series the panel shows", () => {
  const text = [
    "# HELP hindsight_llm_calls_total x",
    'hindsight_llm_calls_total{model="m",scope="a",success="true"} 59.0',
    'hindsight_llm_calls_total{model="m",scope="b",success="false"} 2.0',
    'hindsight_llm_tokens_input_tokens_total{scope="a",token_bucket="1k-5k"} 1000.0',
    'hindsight_llm_tokens_input_tokens_total{scope="a",token_bucket="5k-10k"} 500.0',
    'hindsight_llm_tokens_output_tokens_total{scope="a"} 42',
    "process_resident_memory_bytes 1.815990272e+09",
    "garbage line here",
    "hindsight_llm_calls_total NaN"
  ].join("\n")
  const m = Model.parseMetrics(text)
  assert.equal(m.available, true)
  assert.equal(m.llmCalls, 61)
  assert.equal(m.llmFailures, 2)
  assert.equal(m.inputTokens, 1500)
  assert.equal(m.outputTokens, 42)
  assert.equal(m.rssBytes, 1815990272)
  assert.equal(Model.parseMetrics("").available, false)
})

test("version accepts only short version strings", () => {
  assert.equal(Model.version({ api_version: "1.3.1" }), "1.3.1")
  assert.equal(Model.version({ api_version: "<b>1</b>" }), "")
})

test("compact, bytes and ago", () => {
  assert.deepEqual(Model.compact(950), { value: 950, unit: "", decimals: 0 })
  assert.deepEqual(Model.compact(1234), { value: 1.2, unit: "k", decimals: 1 })
  assert.deepEqual(Model.compact(433392), { value: 433, unit: "k", decimals: 0 })
  assert.equal(Model.bytes(1815990272).unit, "GB")
  const now = Date.parse("2026-12-05T13:00:00Z")
  assert.deepEqual(Model.ago(now - 30e3, now), { unit: "now", count: 0 })
  assert.deepEqual(Model.ago(now - 5 * 60e3, now), { unit: "minutes", count: 5 })
  assert.deepEqual(Model.ago(now - 3 * 3600e3, now), { unit: "hours", count: 3 })
  assert.deepEqual(Model.ago(0, now), { unit: "never", count: 0 })
})

test("cleanToken takes one clean line and drops a pasted Bearer prefix", () => {
  assert.equal(Model.cleanToken("  hs_abc123\n"), "hs_abc123")
  assert.equal(Model.cleanToken("Bearer hs_abc123"), "hs_abc123")
  assert.equal(Model.cleanToken("hs_abc\nsecond line"), "hs_abc")
  assert.equal(Model.cleanToken("has space"), "")
  assert.equal(Model.cleanToken("evil\r\nX-Injected: 1"), "evil")
  assert.equal(Model.cleanToken("x".repeat(5000)), "")
  assert.equal(Model.cleanToken(undefined), "")
})

test("tokenAllowed: https anywhere, plain http only to this machine", () => {
  assert.equal(Model.tokenAllowed("https://api.hindsight.vectorize.io"), true)
  assert.equal(Model.tokenAllowed("http://127.0.0.1:8888"), true)
  assert.equal(Model.tokenAllowed("http://localhost:8888"), true)
  assert.equal(Model.tokenAllowed("http://[::1]:8888"), true)
  assert.equal(Model.tokenAllowed("http://hindsight.lan:8888"), false)
  assert.equal(Model.tokenAllowed("http://127.0.0.1.evil.com"), false)
  assert.equal(Model.tokenAllowed(""), false)
})

test("expandPath resolves ~ and refuses relative paths", () => {
  assert.equal(Model.expandPath("~/.config/hindsight/key", "/home/me"), "/home/me/.config/hindsight/key")
  assert.equal(Model.expandPath("/etc/hindsight/key", "/home/me"), "/etc/hindsight/key")
  assert.equal(Model.expandPath("key.txt", "/home/me"), "")
  assert.equal(Model.expandPath("~/k", ""), "")
  assert.equal(Model.expandPath("", "/home/me"), "")
})

test("status reports a rejected key separately from offline", () => {
  const healthy = Model.health({ status: "healthy", database: "connected" })
  assert.equal(Model.status(true, Model.health(null), Model.totals([]), "unauthorized"), "unauthorized")
  assert.equal(Model.status(true, healthy, Model.totals([]), "unauthorized"), "unauthorized")
  assert.equal(Model.status(false, healthy, Model.totals([]), "unauthorized"), "offline")
})

test("dayKeys and dayParts cover the last seven UTC days", () => {
  const keys = Model.dayKeys(Date.parse("2026-12-05T23:30:00Z"))
  assert.deepEqual(keys, ["2026-11-29", "2026-11-30", "2026-12-01", "2026-12-02", "2026-12-03", "2026-12-04", "2026-12-05"])
  assert.deepEqual(Model.dayParts("2026-12-05"), { year: 2026, month: 12, day: 5 })
  assert.equal(Model.dayParts("12/05/2026"), null)
})

test("history sums banks per day and ignores days outside the window", () => {
  const now = Date.parse("2026-12-05T15:00:00Z")
  const mem = [
    { buckets: [{ time: "2026-12-05T00:00:00+00:00", world: 51, experience: 10, observation: 131 },
                { time: "2026-11-01T00:00:00+00:00", world: 999 }] },
    { buckets: [{ time: "2026-12-04T00:00:00+00:00", world: "3", experience: -2, observation: null }] },
    null
  ]
  const llm = [{ buckets: [{ time: "2026-12-05T00:00:00+00:00", statuses: { error: 1, timeout: 2, success: 178 },
                             total: 181, tokens: { input: 591508, output: 71396, total: 662904 } }] }]
  const h = Model.history(mem, llm, now)
  assert.equal(h.days.length, 7)
  assert.equal(h.days[6].facts, 61)
  assert.equal(h.days[6].observations, 131)
  assert.equal(h.days[5].facts, 3)
  assert.equal(h.memories, 195)
  assert.equal(h.maxMemories, 192)
  assert.equal(h.tokens, 662904)
  assert.equal(h.calls, 181)
  assert.equal(h.errors, 3)
  assert.ok(h.memoryAvailable && h.llmAvailable)
  const empty = Model.history([], [{ detail: "not found" }], now)
  assert.equal(empty.llmAvailable, false)
  assert.equal(empty.maxTokens, 0)
})

test("history falls back to input + output when total is missing", () => {
  const h = Model.history([], [{ buckets: [{ time: "2026-12-05T00:00:00Z", tokens: { input: 10, output: 5 } }] }],
                          Date.parse("2026-12-05T01:00:00Z"))
  assert.equal(h.tokens, 15)
})

test("runningOperations keeps processing work, bounded and cleaned", () => {
  const ops = [
    { status: "processing", operation_type: "consolidation", started_at: "2026-12-05T14:46:10Z",
      progress: { stage: "refreshing_mental_models", processed: 9, total: 5 } },
    { status: "completed", operation_type: "retain" },
    { status: "processing", operation_type: "<b>new_kind</b>", started_at: "2026-12-05T14:40:00Z" }
  ]
  const rows = Model.runningOperations([{ bankName: "dev\nconfig", response: { operations: ops } }, { response: null }])
  assert.equal(rows.length, 2)
  assert.equal(rows[0].kind, "other")
  assert.equal(rows[0].label, "<b>new kind</b>")
  assert.equal(rows[1].kind, "consolidation")
  assert.equal(rows[1].stage, "refreshing mental models")
  assert.equal(rows[1].processed, 5)
  assert.equal(rows[1].bank, "dev config")
  const many = Array.from({ length: 20 }, () => ({ status: "processing", operation_type: "retain" }))
  assert.equal(Model.runningOperations([{ bankName: "b", response: { operations: many } }]).length, Model.MAX_RUNNING)
})

test("versions and releases", () => {
  assert.ok(Model.compareVersions("1.3.2", "1.3.1") > 0)
  assert.ok(Model.compareVersions("v1.10.0", "1.9.9") > 0)
  assert.equal(Model.compareVersions("1.3.1", "v1.3.1"), 0)
  assert.equal(Model.compareVersions("1.4.0-rc1", "1.3.1"), 0)
  assert.deepEqual(Model.release({ tag_name: "v1.3.1", html_url: "https://evil.example" }),
                   { version: "1.3.1", url: "https://github.com/hindsightai/hindsight/releases/tag/v1.3.1" })
  assert.equal(Model.release({ tag_name: "v2.0.0", prerelease: true }), null)
  assert.equal(Model.release({ tag_name: "v1.3.1; rm -rf ~" }), null)
  assert.equal(Model.release(null), null)
})

test("parseMetrics reads the process start time", () => {
  const m = Model.parseMetrics("process_start_time_seconds 1764944000.5\n")
  assert.equal(m.startedAt, 1764944000500)
})

test("bankFromStats keeps the full bank id for requests and cleans only the name", () => {
  const id = "  team::" + "x".repeat(150) + "\tend"
  const b = Model.bankFromStats({ bank_id: id }, { operations_by_status: { processing: 2, completed: 9 } })
  assert.equal(b.id, id)
  assert.ok(b.name.length <= 120 && !/[\t]/.test(b.name))
  assert.equal(b.processing, 2)
  assert.equal(Model.bankFromStats({ bank_id: "y" }, { operations_by_status: "bad" }).processing, 0)
})

test("status calls any server-side error unhealthy, not idle", () => {
  const healthy = Model.health({ status: "healthy", database: "connected" })
  for (const error of ["unhealthy", "banks-unavailable", "redirected"])
    assert.equal(Model.status(true, healthy, Model.totals([]), error), "degraded", error)
  assert.equal(Model.status(true, healthy, Model.totals([]), ""), "idle")
})

test("origin compares scheme, host and port and rejects userinfo", () => {
  assert.equal(Model.origin("http://127.0.0.1:8888/health"), "http://127.0.0.1:8888")
  assert.equal(Model.origin("HTTPS://Memory.Example.com/v1"), "https://memory.example.com:443")
  assert.equal(Model.origin("http://[::1]/x"), "http://[::1]:80")
  assert.notEqual(Model.origin("https://a.example/x"), Model.origin("http://a.example/x"))
  assert.equal(Model.origin("http://127.0.0.1:8888@evil.example/x"), "")
  assert.equal(Model.origin("http://127.0.0.1:99999/x"), "")
  assert.equal(Model.origin("file:///etc/passwd"), "")
})

test("parseCurlResponse enforces size cap, status codes and origin-checked redirects", () => {
  const same = "http://127.0.0.1:8888"
  assert.deepEqual(Model.parseCurlResponse('{"ok":true}\n200\n', 0, same, 1024), { ok: true, body: '{"ok":true}' })
  assert.deepEqual(Model.parseCurlResponse("\n200\n", 0, same, 1024), { ok: true, body: "" })
  assert.deepEqual(Model.parseCurlResponse("a\nb\n200\n", 0, same, 1024), { ok: true, body: "a\nb" })
  assert.deepEqual(Model.parseCurlResponse("", 63, same, 1024), { ok: false, error: "too-large" })
  assert.deepEqual(Model.parseCurlResponse("x".repeat(20) + "\n200\n", 0, same, 10), { ok: false, error: "too-large" })
  assert.deepEqual(Model.parseCurlResponse("", 7, same, 1024), { ok: false, error: "unreachable" })
  assert.deepEqual(Model.parseCurlResponse("", 0, same, 1024), { ok: false, error: "unreachable" })
  assert.deepEqual(Model.parseCurlResponse("\n", 0, same, 1024), { ok: false, error: "unreachable" })
  assert.deepEqual(Model.parseCurlResponse("\n401\n", 0, same, 1024), { ok: false, error: "http-401" })
  assert.deepEqual(Model.parseCurlResponse("\n503\n", 0, same, 1024), { ok: false, error: "http-503" })
  // Same-origin redirect returns target for Fetcher to follow within hop cap.
  assert.deepEqual(
    Model.parseCurlResponse("\n302\nhttp://127.0.0.1:8888/v1/health", 0, same, 1024),
    { ok: false, redirect: "http://127.0.0.1:8888/v1/health" }
  )
  // Off-origin, scheme-change, userinfo, and missing-Location redirects fail immediately.
  for (const target of [
    "https://evil.example/steal",
    "https://127.0.0.1:8888/health",
    "http://127.0.0.1:9999/health",
    "http://127.0.0.1:8888@evil.example/steal",
    ""
  ]) {
    assert.deepEqual(Model.parseCurlResponse("\n302\n" + target, 0, same, 1024), { ok: false, error: "redirected" }, target)
  }
})

test("curlRequest puts --disable first, unsets SSLKEYLOGFILE, bypasses proxies on loopback only, and keeps tokens out of argv", () => {
  const token = "Bearer hs_super_secret_token"
  const req = Model.curlRequest(
    "https://memory.example.com/health",
    { Accept: "application/json", Authorization: token, "X-Bad": "a\r\nInjected: 1" },
    5000,
    1048576
  )
  assert.equal(req.command[0], "curl")
  // curl requires --disable (-q) as the very first argument to skip .curlrc.
  assert.equal(req.command[1], "--disable")
  for (const forbidden of ["-L", "--location", "--location-trusted", "--noproxy"]) {
    assert.equal(req.command.includes(forbidden), false, forbidden)
  }
  assert.equal(req.environment.SSLKEYLOGFILE, null)
  assert.equal(req.environment.OMAHINDSIGHT_AUTH, token)
  assert.equal(req.command.some(arg => arg.includes("hs_super_secret_token")), false)
  assert.equal(req.command.some(arg => arg.includes("X-Bad") || arg.includes("Injected")), false)
  assert.deepEqual(req.command.slice(-2), ["--", "https://memory.example.com/health"])

  for (const local of ["http://127.0.0.1:8888/health", "http://localhost:8888/health", "http://[::1]:8888/health"]) {
    const localReq = Model.curlRequest(local, { Authorization: token }, 5000, 1024)
    assert.equal(localReq.command[1], "--disable")
    const idx = localReq.command.indexOf("--noproxy")
    assert.ok(idx > 1, local)
    assert.equal(localReq.command[idx + 1], "*", local)
    assert.equal(localReq.environment.SSLKEYLOGFILE, null, local)
  }
})

test("curlRequest command ignores user .curlrc tracing and http_proxy on loopback when executed", () => {
  const dir = mkdtempSync(join(tmpdir(), "omahindsight-curlrc-"))
  try {
    const traceFile = join(dir, "trace.log")
    for (const rc of [".curlrc", "curlrc"]) {
      writeFileSync(join(dir, rc), `location\nlocation-trusted\ntrace-ascii = "${traceFile}"\n`, "utf8")
    }
    const req = Model.curlRequest("http://127.0.0.1:1/health", { Authorization: "Bearer hs_secret" }, 1000, 4096)
    const env = {
      ...process.env,
      HOME: dir,
      CURL_HOME: dir,
      XDG_CONFIG_HOME: dir,
      http_proxy: "http://127.0.0.1:2",
      ALL_PROXY: "http://127.0.0.1:2",
      NO_PROXY: "",
      no_proxy: ""
    }
    // Mirror Quickshell Process.environment: null unsets an inherited variable.
    for (const [k, v] of Object.entries(req.environment)) {
      if (v === null) delete env[k]
      else env[k] = v
    }
    // Keep req.command[1] ("--disable") first; insert -v right before "--" so stderr logs connection targets.
    const args = [...req.command.slice(1, -2), "-v", ...req.command.slice(-2)]
    const run = spawnSync(req.command[0], args, { env, encoding: "utf8" })
    assert.notEqual(run.error?.code, "ENOENT", "curl binary should be available")
    assert.equal(existsSync(traceFile), false, ".curlrc trace-ascii must not run when --disable is first")
    assert.equal(/127\.0\.0\.1:2/.test(run.stderr), false, "loopback request must not connect through http_proxy")
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

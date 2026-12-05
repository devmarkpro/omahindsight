# Demo Hindsight API with made-up banks and a believable week, for screenshots.
# Run: python3 tools/demo_server.py 18890, then point the widget's apiUrl at
# http://127.0.0.1:18890. It listens on 127.0.0.1 only and has no write endpoints.
import json, sys, datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, unquote

now = datetime.datetime.now(datetime.timezone.utc)
today = now.replace(hour=0, minute=0, second=0, microsecond=0)
days = [today - datetime.timedelta(days=6 - i) for i in range(7)]
iso = lambda d: d.isoformat()

BANKS = {
  "personal-assistant": dict(name="personal-assistant", nodes=2481, obs=1210, docs=164, pending=3, failed=0, pc=12,
      facts=[22, 41, 35, 18, 52, 47, 30], o=[30, 55, 44, 20, 61, 58, 26], mins=2),
  "coding-agent::my-app": dict(name="coding-agent::my-app", nodes=1312, obs=702, docs=88, pending=0, failed=0, pc=0,
      facts=[14, 9, 25, 31, 12, 28, 19], o=[18, 10, 30, 37, 15, 33, 21], mins=14),
  "research-notes": dict(name="research-notes", nodes=905, obs=388, docs=211, pending=0, failed=0, pc=0,
      facts=[5, 0, 12, 8, 3, 15, 6], o=[4, 0, 10, 9, 2, 14, 3], mins=95),
  "support-bot": dict(name="support-bot", nodes=436, obs=180, docs=37, pending=0, failed=1, pc=0,
      facts=[3, 6, 2, 0, 4, 5, 1], o=[2, 4, 1, 0, 3, 4, 0], mins=60 * 26),
}
TOKENS = [182000, 241000, 205000, 133000, 298000, 276000, 164000]
CALLS = [61, 83, 70, 44, 102, 95, 52]
ERRORS = [0, 0, 2, 0, 0, 1, 0]

def stats(bid, b):
  return {"bank_id": bid, "total_nodes": b["nodes"], "total_observations": b["obs"], "total_documents": b["docs"],
          "pending_operations": b["pending"], "failed_operations": b["failed"], "pending_consolidation": b["pc"],
          "failed_consolidation": 0, "last_memory_write_at": iso(now - datetime.timedelta(minutes=b["mins"]))}

METRICS = """# demo
hindsight_llm_calls_total{success="true"} 4021
hindsight_llm_calls_total{success="false"} 3
hindsight_llm_tokens_input_tokens_total 10483000
hindsight_llm_tokens_output_tokens_total 1294000
process_resident_memory_bytes 1288490188
process_start_time_seconds %d
""" % int((now - datetime.timedelta(days=3, hours=4)).timestamp())

class H(BaseHTTPRequestHandler):
  def log_message(self, *a): pass
  def send(self, body, ctype="application/json"):
    data = body.encode() if isinstance(body, str) else json.dumps(body).encode()
    self.send_response(200); self.send_header("Content-Type", ctype); self.send_header("Content-Length", str(len(data)))
    self.end_headers(); self.wfile.write(data)
  def do_GET(self):
    u = urlparse(self.path); p = u.path
    if p == "/health": return self.send({"status": "healthy", "database": "connected", "db_pool_in_use": 3, "db_pool_max": 20, "db_pool_waiting": 0})
    if p == "/version": return self.send({"api_version": "1.2.3", "features": {"llm_trace": True, "observations": True}})
    if p == "/metrics": return self.send(METRICS, "text/plain")
    if p == "/v1/default/banks": return self.send({"banks": [{"bank_id": k, "name": v["name"]} for k, v in BANKS.items()]})
    parts = p.split("/")
    if len(parts) >= 6 and parts[1:4] == ["v1", "default", "banks"]:
      bid = unquote(parts[4]); b = BANKS.get(bid); rest = "/".join(parts[5:])
      if not b: self.send_response(404); self.end_headers(); return
      if rest == "stats": return self.send(stats(bid, b))
      if rest == "stats/memories-timeseries":
        return self.send({"bank_id": bid, "period": "7d", "trunc": "day", "buckets": [
          {"time": iso(d), "world": int(f * 0.7), "experience": f - int(f * 0.7), "observation": o} for d, f, o in zip(days, b["facts"], b["o"])]})
      if rest == "llm-requests/stats":
        share = b["nodes"] / sum(x["nodes"] for x in BANKS.values())
        return self.send({"bank_id": bid, "period": "7d", "trunc": "day", "start": iso(days[0]), "retention_days": 7, "buckets": [
          {"time": iso(d), "statuses": {"success": round(c * share) - (e if bid == "personal-assistant" else 0), **({"error": e} if bid == "personal-assistant" and e else {})},
           "total": round(c * share), "tokens": {"input": round(t * share * 0.88), "output": round(t * share * 0.12), "total": round(t * share)}}
          for d, t, c, e in zip(days, TOKENS, CALLS, ERRORS)]})
      if rest == "operations":
        ops = []
        if bid == "personal-assistant":
          ops = [{"status": "processing", "operation_type": "consolidation", "started_at": iso(now - datetime.timedelta(minutes=2)),
                  "progress": {"stage": "refreshing_mental_models", "processed": 3, "total": 5}}]
        return self.send({"bank_id": bid, "total": len(ops), "operations": ops})
    self.send_response(404); self.end_headers()

ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()

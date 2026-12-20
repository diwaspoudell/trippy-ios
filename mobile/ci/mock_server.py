"""A tiny in-memory stand-in for Trippy's server API, for simulator runs in CI.
It answers /api/trips (op create) and /api/sync the way the real server does; everything else
answers 503, so the app falls back to Apple Maps and the on-device model. CI only."""
import json, secrets, sys, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

TRIPS, RECORDS, SEQ = {}, {}, [0]

class H(BaseHTTPRequestHandler):
    def send(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code); self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(data))); self.end_headers(); self.wfile.write(data)

    def do_GET(self): self.send(200, {"ok": True})

    def do_POST(self):
        n = int(self.headers.get("content-length") or 0)
        try: body = json.loads(self.rfile.read(n) or b"{}")
        except ValueError: return self.send(400, {"error": "bad request"})
        path = self.path.split("?")[0]
        if path == "/api/trips" and body.get("op") == "create":
            tid, key = secrets.token_hex(4), secrets.token_hex(10)
            TRIPS[tid] = key; RECORDS[tid] = {}
            return self.send(200, {"trip": tid, "key": key, "code": f"{tid}-{key}"})
        if path == "/api/sync":
            tid = self.headers.get("x-trip-id") or ""
            if TRIPS.get(tid) != self.headers.get("x-trip-key"): return self.send(401, {"error": "passcode"})
            rows, sent = RECORDS[tid], []
            for op in body.get("ops") or []:
                if not isinstance(op, dict) or not isinstance(op.get("id"), str): continue
                sent.append(op["id"]); old = rows.get(op["id"])
                if old and old["ts"] > (op.get("ts") or 0): continue
                SEQ[0] += 1
                rows[op["id"]] = {"id": op["id"], "kind": op.get("kind"), "data": op.get("data") or {}, "deleted": bool(op.get("deleted")),
                                  "ts": op.get("ts") or time.time() * 1000, "seq": SEQ[0]}
            since = int(body.get("since") or 0)
            out = sorted([r for r in rows.values() if r["seq"] > since or r["id"] in sent], key=lambda r: r["seq"])
            seq = max([since] + [r["seq"] for r in out if r["seq"] > since])
            return self.send(200, {"seq": seq, "records": [{k: v for k, v in r.items() if k != "seq"} for r in out], "accepted": len(sent), "rejected": []})
        return self.send(503, {"error": "Not available in this test server."})

    def log_message(self, *a): pass

ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1]) if len(sys.argv) > 1 else 5173), H).serve_forever()

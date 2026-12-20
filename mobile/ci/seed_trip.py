"""Makes a real two-city trip (Frankfurt, then Lisbon) on the local test server, as the app's
setup would, and prints "<id>:<key>" for -TrippyDebugTrip. CI only."""
import json, sys, time, urllib.request

BASE = sys.argv[1] if len(sys.argv) > 1 else "http://localhost:5173"

def post(path, body, headers=None):
    req = urllib.request.Request(BASE + path, data=json.dumps(body).encode(), headers={"content-type": "application/json", **(headers or {})})
    return json.load(urllib.request.urlopen(req, timeout=30))

t = post("/api/trips", {"op": "create"})
trip, key = t["trip"], t["key"]
now = int(time.time() * 1000)
def rec(id, kind, data): return {"id": id, "kind": kind, "data": data, "ts": now}
ops = [
    rec("trip", "trip", {"title": "Frankfurt and Lisbon", "start": "2027-05-10", "end": "2027-05-16", "summary": "", "interests": ["food", "history", "photography"],
                         "pace": "relaxed", "budget": "mid", "notes": "", "countries": ["DE", "PT"]}),
    rec("city_fra", "city", {"name": "Frankfurt", "ll": [50.1109, 8.6821], "country": "DE", "osm": "", "order": 0}),
    rec("city_lis", "city", {"name": "Lisbon", "ll": [38.7223, -9.1393], "country": "PT", "osm": "", "order": 1}),
    rec("person_a", "person", {"name": "Diwas", "diet": "any", "order": 0}),
    rec("person_b", "person", {"name": "Sam", "diet": "vegetarian", "order": 1}),
    rec("leg_fra", "leg", {"from": "2027-05-10", "to": "2027-05-12", "city": "city_fra", "where": "Near Frankfurt Hbf", "who": [], "approx": False, "order": 0}),
    rec("leg_lis", "leg", {"from": "2027-05-12", "to": "2027-05-16", "city": "city_lis", "where": "Baixa", "who": [], "approx": False, "order": 1}),
    rec("spot_klein", "spot", {"name": "Kleinmarkthalle", "cat": "eat", "hood": "", "note": "Market hall lunch", "tags": [], "who": [], "ll": [50.1129, 8.6836], "order": 0}),
    rec("spot_tom", "spot", {"name": "Time Out Market Lisboa", "cat": "eat", "hood": "", "note": "", "tags": ["vegan"], "who": [], "ll": [38.7071, -9.1458], "order": 1}),
    rec("exp_1", "expense", {"title": "Kleinmarkthalle lunch", "amount": 38.5, "currency": "EUR", "date": "2027-05-11", "category": "food", "paidBy": "person_a", "split": [], "note": ""}),
    rec("exp_2", "expense", {"title": "Hotel near Hbf", "amount": 240, "currency": "EUR", "date": "2027-05-10", "category": "stay", "paidBy": "person_b", "split": [], "note": ""}),
    rec("plan_1", "plan", {"date": "2027-05-11", "time": "12:30", "title": "Lunch at Kleinmarkthalle", "kind": "meal", "spot": "spot_klein", "who": [], "order": 0}),
]
out = post("/api/sync", {"since": 0, "ops": ops}, {"x-trip-id": trip, "x-trip-key": key})
assert out.get("accepted") == len(ops) and not out.get("rejected"), out
print(f"{trip}:{key}")

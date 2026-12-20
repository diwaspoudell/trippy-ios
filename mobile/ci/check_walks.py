"""Reads walkcheck.json from the app and checks the walks. CI only.
A two-hour loop from Frankfurt Hbf has to reach the old town (Roemerberg, the cathedral,
Paulskirche or the Main bridge), not only what is next to the station."""
import json, math, sys

def m(a, b):
    r = math.pi / 180
    h = math.sin((b[0] - a[0]) * r / 2) ** 2 + math.cos(a[0] * r) * math.cos(b[0] * r) * math.sin((b[1] - a[1]) * r / 2) ** 2
    return 2 * 6371000 * math.asin(math.sqrt(h))

data = json.load(open(sys.argv[1]))
CENTRES = {
    "Frankfurt": [(50.1106, 8.6820), (50.1107, 8.6852), (50.1115, 8.6809), (50.1078, 8.6837), (50.1136, 8.6787)],  # Roemerberg, Dom, Paulskirche, Eiserner Steg, Hauptwache
    "Roma": [(41.9009, 12.4833), (41.8976, 12.4984), (41.8902, 12.4922), (41.9022, 12.4964)],  # Trevi, Santa Maria Maggiore, Colosseum, Quirinale
}
ok = True
for w in data:
    print(f"== {w['start']}")
    if "error" in w:
        print("   error:", w["error"]); ok = ok and not w["start"].startswith("Frankfurt"); continue
    walk = w["walk"]
    print(f"   {len(walk['stops'])} stops, {walk['km']} km, {walk['minutes']['total']} min of {walk['budget']}, routed={walk['routed']}, pool={walk.get('pool')}, reach={walk.get('reachKm')} km")
    for line in walk.get("debug", []): print("   .", line[:230])
    for i, s in enumerate(walk["stops"], 1):
        print(f"   {i}. {s['name']} ({s['desc']}) {int(m(w['ll'], s['ll']))} m from start")
    for city, pts in CENTRES.items():
        if w["start"].startswith(city):
            near = [s["name"] for s in walk["stops"] if any(m(s["ll"], p) < 350 for p in pts)]
            print(f"   reaches the old town: {', '.join(near) if near else 'NO'}")
            ok = ok and bool(near) and walk["minutes"]["total"] <= walk["budget"] * 1.1
    junk = [s["name"] for s in walk["stops"] if any(k in s["name"].lower() for k in ("stolperstein", "pietra d'inciampo", "gedenkstein", "bürohaus"))]
    if junk: print("   minor stops that should be filtered:", ", ".join(junk)); ok = False
# The Ask tool loop (Dec 20): of 12 alternating calls, 2 run, 4 are repeats, 6 are stopped.
import os
tl = os.path.join(os.path.dirname(sys.argv[1]), "toolloop.json")
loop = json.load(open(tl))
print("== Ask tool loop:", loop)
ok = ok and loop == {"ran": 2, "repeats": 4, "stopped": 6}
sys.exit(0 if ok else 1)

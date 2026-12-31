"""Stands in for the PC: checks the packets the app sends in the simulator.
Usage: pc.py film|eyes <longest wait in seconds>. Stops as soon as it has seen enough."""
import json, math, socket, sys, time
mode, wait = sys.argv[1], float(sys.argv[2])
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("127.0.0.1", 5231))
s.settimeout(1)
fine = lambda p: len(p) == 3 and all(math.isfinite(v) for v in p)
good = bad = n = late = 0
aims, marks, known, first, end = set(), None, None, None, time.time() + wait
# filming: 12 s of positions covers the app's pretend recording
need = 700 if mode == "film" else 300
while time.time() < end and good < need:
    try:
        data, who = s.recvfrom(4096)
    except socket.timeout:
        continue
    m, n = json.loads(data), n + 1
    first = first or time.time()
    say = b"ok"
    if m["k"] != "123456": bad += 1
    elif mode == "eyes":
        if fine(m["l"]) and fine(m["r"]): good += 1
        else: bad += 1
    elif "aim" in m: aims.add(m["aim"])
    elif m["id"] != known:
        if "c" in m: marks, known = m["c"], m["id"]
        else: say = b"need"
    else:
        late += "c" in m          # should stop once we have answered
        if fine(m["p"]): good += 1
        else: bad += 1
    if known: say = b"cal %d 1.60 0.90" % known
    if n % 20 == 1 or "c" in m: s.sendto(say, who)
took = time.time() - (first or time.time())
print(f"{mode}: good {good}, bad {bad}, {n / max(took, 1e-9):.0f} a second, targets {sorted(aims)}, marks sent again {late}")
if marks: print("marks", json.dumps(marks))
sys.exit(0 if good >= need and not bad and (mode == "eyes" or (aims == {0, 1, 2, 3} and late < 30)) else 1)

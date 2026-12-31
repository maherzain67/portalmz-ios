"""Stands in for the PC: checks the packets the app sends in the simulator."""
import json, math, socket, sys, time
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("127.0.0.1", 5231))
s.settimeout(1)
good = bad = 0
first = last = None
end = time.time() + float(sys.argv[1])
while time.time() < end:
    try:
        data, who = s.recvfrom(2048)
    except socket.timeout:
        continue
    m = json.loads(data)
    ok = m["k"] == "123456" and all(len(m[e]) == 3 and all(math.isfinite(v) for v in m[e]) for e in "lr")
    good, bad = good + ok, bad + (not ok)
    last = time.time()
    first = first or last
    if good % 20 == 1:
        s.sendto(b"ok", who)
rate = good / max(1e-9, (last or 1) - (first or 0))
print(f"good {good}, bad {bad}, {rate:.0f} a second", flush=True)
sys.exit(0 if good > 200 and not bad else 1)

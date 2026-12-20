#!/usr/bin/env python3
# Bilan : pour chaque étape (marqueurs), la plus longue coupure et la plus longue réponse.
import sys, time
rows = [l.split() for l in open(sys.argv[1])]
rows = [(float(a), k, int(c), float(d)) for a, k, c, d in rows]
marks = [(float(l.split(' ', 1)[0]), l.split(' ', 1)[1].strip()) for l in open(sys.argv[2])]
ok = {'filtre': lambda c: c == 200, 'internet': lambda c: c == 200, 'adulte': lambda c: c == 403}
def gaps(samples, good):
    worst, start, n = 0.0, None, 0
    for t, c, d in samples:
        if not good(c):
            n += 1
            if start is None: start = t
            worst = max(worst, t + d - start)
        else:
            start = None
    return n, worst
print(f"{'étape':<44}{'filtre':>16}{'internet':>16}{'site adulte':>22}")
for i, (t0, name) in enumerate(marks):
    t1 = marks[i + 1][0] if i + 1 < len(marks) else float('inf')
    cells = []
    for k in ('filtre', 'internet', 'adulte'):
        s = [(t, c, d) for t, kk, c, d in rows if kk == k and t0 <= t < t1]
        n, worst = gaps(s, ok[k])
        slow = max([d for _, c, d in s if ok[k](c)], default=0)
        if k == 'adulte':
            passed = sum(1 for _, c, _ in s if c == 200)
            cells.append(f"{passed} passé(s)/{len(s)}" + (f", {n - passed} échec" if n - passed else ""))
        else:
            cells.append((f"coupé {worst:.1f} s" if n else "0 coupure") + f" (max {slow:.1f} s)")
    print(f"{name:<44}{cells[0]:>16}{cells[1]:>16}{cells[2]:>22}")

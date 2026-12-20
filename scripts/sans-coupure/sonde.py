#!/usr/bin/env python3
# Sonde : mesure chaque coupure à travers un proxy local. Lecture seule, aucun réglage modifié.
#   sonde.py PORT DUREE FICHIER   -> écrit une ligne par mesure : heure, type, code, durée
import sys, time, threading, http.client
port, dur, out = int(sys.argv[1]), float(sys.argv[2]), sys.argv[3]
lock = threading.Lock(); f = open(out, 'w')
def req(url, timeout):
    t = time.time()
    try:
        c = http.client.HTTPConnection('127.0.0.1', port, timeout=timeout)
        c.request('GET', url); r = c.getresponse(); r.read(256); code = r.status; c.close()
    except Exception:
        code = 0
    return t, code, time.time() - t
def loop(kind, url, every, timeout):
    end = time.time() + dur
    while time.time() < end:
        t, code, d = req(url, timeout)
        with lock: f.write(f"{t:.3f} {kind} {code} {d:.3f}\n"); f.flush()
        time.sleep(max(0.0, every - (time.time() - t)))
ths = [threading.Thread(target=loop, args=a) for a in [
    ('filtre', 'http://p.p/', 0.2, 2.0),            # le filtre répond-il ? (page interne de Privoxy)
    ('internet', 'http://example.org/', 1.0, 4.0),  # un vrai site à travers le filtre
    ('adulte', 'http://pornhub.com/', 1.0, 4.0)]]   # doit être bloqué (403) quand le filtrage est actif
[t.start() for t in ths]; [t.join() for t in ths]

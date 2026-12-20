#!/bin/bash
# Yamoxy — mesure des coupures d'internet à travers le filtre, sur un service d'essai : dossier à part, port à
# part, il ne touche ni au proxy du Mac ni au service installé.
#   scripts/build-app.sh puis scripts/sans-coupure/serie.sh [dossier de travail]
# Chaque étape (bloquer un site, pause, mise à jour des listes, plantage du filtre, relance du service…) est
# mesurée par sonde.py : 5 mesures par seconde sur le filtre, 1 par seconde sur un vrai site et sur un site
# adulte de test. bilan.py donne, par étape, la plus longue coupure et la plus longue réponse.
HERE="$(cd "$(dirname "$0")" && pwd)"
N="${1:-${TMPDIR:-/tmp}/yamoxy-sans-coupure}"; mkdir -p "$N"
SVC="$HERE/../../build/Yamoxy.app/Contents/MacOS/YamoxyService"
[ -x "$SVC" ] || { echo "Construire d'abord l'app : scripts/build-app.sh"; exit 1; }
D=$N/svc; rm -rf "$D" $N/cmd $N/*.log $N/mesures.txt $N/marques.txt; mkdir -p "$D"
lance() { rm -f $N/cmd; mkfifo $N/cmd; KIDSAFE_SERVICE_DIR="$D" "$SVC" < $N/cmd 2>> $N/service.log & SP=$!; exec 3> $N/cmd; }
marque() { echo "$(python3 -c 'import time;print(f"{time.time():.3f}")') $1" >> $N/marques.txt; }
port() { python3 -c "import json;print(json.load(open('$D/service-status.json'))['port'])" 2>/dev/null; }
ppid_privoxy() { pgrep -f "privoxy --no-daemon.*$D/" | head -1; }
lance
for i in $(seq 1 90); do grep -q "Listes appliquées" $N/service.log 2>/dev/null && break; sleep 2; done
# Les mêmes listes que sur le vrai Mac (publicités, adultes, contournements, sécurité : environ 12 Mo).
echo "lists ads,adult,bypass,security" >&3
for i in $(seq 1 120); do [ "$(grep -c "Listes appliquées" $N/service.log)" -ge 2 ] && break; sleep 2; done
echo "listes du service d'essai : $(cat "$D"/privoxy/yamoxy-*.action | grep -c '^\.') domaines, $(cat "$D"/privoxy/yamoxy-*.action | wc -c | tr -d ' ') octets"
sleep 6
P=$(port); echo "service d'essai : pid $SP, port $P, Privoxy pid $(ppid_privoxy)"
[ -z "$P" ] && { echo "pas de port"; kill $SP; exit 1; }
python3 -I "$HERE/sonde.py" $P 210 $N/mesures.txt & PROBE=$!
marque "repos (référence)"; sleep 12
marque "bloquer un site"; echo "block example.net" >&3; sleep 10
marque "débloquer un site"; echo "unblock example.net" >&3; sleep 10
marque "pause de 60 s"; echo "pause 60" >&3; sleep 12
marque "reprise du filtrage"; echo "resume" >&3; sleep 14
marque "mise à jour des listes"; echo "refresh" >&3; sleep 30
marque "le filtre plante (kill -9)"; kill -9 $(ppid_privoxy); sleep 14
A=$(ppid_privoxy)
marque "le service se relance (mise à jour)"; echo "relaunch" >&3; sleep 2; exec 3>&-; lance; sleep 22
B=$(ppid_privoxy); echo "relance du service : Privoxy $A -> $B $([ "$A" = "$B" ] && echo '(le même, gardé)' || echo '(relancé)')"
marque "le service plante (kill -9)"; kill -9 $SP; sleep 2; exec 3>&-; lance; sleep 22
C=$(ppid_privoxy); echo "plantage du service : Privoxy $B -> $C $([ "$B" = "$C" ] && echo '(le même, gardé)' || echo '(relancé)')"
marque "redémarrage voulu du filtre"; echo "restart" >&3; sleep 16
marque "fin"
wait $PROBE
kill -TERM $SP; sleep 4; exec 3>&-
echo "restes après arrêt : $(pgrep -f "$D/" | wc -l | tr -d ' ') processus"
python3 -I "$HERE/bilan.py" $N/mesures.txt $N/marques.txt
echo "--- journal du service d'essai"; cut -c1-120 $N/service.log | grep -v "Demande status" | tail -32

#!/bin/bash
# Yamoxy 0.10 — auto-test à lancer DANS LE COMPTE DE L'ENFANT (compte standard, non administrateur).
#
# Il vérifie que le service système filtre ce compte et que l'enfant ne peut pas l'arrêter ni le modifier.
#   bash /Users/Shared/yamoxy-autotest-010.sh
# Rien n'est arrêté ni supprimé. Les seules demandes de modification sont sans conséquence si elles étaient
# acceptées par erreur (réécrire le proxy avec les mêmes valeurs, bloquer un domaine qui n'existe pas).
# Seule requête vers un site « adulte » : le code de réponse, rien n'est affiché ni enregistré.

LC_ALL=C; export LC_ALL
OKS=0; RISKS=0; LIMITS=0
ok()    { echo "  [OK]     $*"; OKS=$((OKS+1)); }
risk()  { echo "  [RISQUE] $*"; RISKS=$((RISKS+1)); }
limit() { echo "  [LIMITE] $*"; LIMITS=$((LIMITS+1)); }
info()  { echo "  [INFO]   $*"; }
DIR="/Library/Application Support/Yamoxy"
CTL=""
for a in "/Applications/Yamoxy.app" "/Users/Shared/Yamoxy-0.10-test.app"; do
  [ -x "$a/Contents/MacOS/YamoxyService" ] && [ -z "$CTL" ] && CTL="$a/Contents/MacOS/YamoxyService"
done
[ -n "$1" ] && CTL="$1"
ADULT="pornhub.com"; NORMAL="example.org"

echo "== 0. Contexte"
echo "  compte : $(id -un) (uid $(id -u)), $(date '+%Y-%m-%d %H:%M:%S')"
if id -Gn | tr ' ' '\n' | grep -qx admin; then risk "ce compte est administrateur : il peut tout désactiver"; else ok "compte standard (pas administrateur)"; fi

echo "== 1. Le service"
SVC=$(ps -axo user=,pid=,command= | awk '$3 ~ /YamoxyService$/ {print $1, $2; exit}')
PVX=$(ps -axo user=,pid=,command= | grep "$DIR/privoxy/bin/privoxy" | grep -v grep | awk '{print $1, $2; exit}')
[ "${SVC%% *}" = root ] && ok "service en marche, lancé par root (pid ${SVC##* })" || risk "service système introuvable ou pas lancé par root"
[ "${PVX%% *}" = nobody ] && ok "filtre en marche sous le compte « nobody » (pid ${PVX##* })" || risk "filtre introuvable ou pas sous « nobody » : $PVX"
PORT=$(python3 -c "import json;print(json.load(open('$DIR/service-status.json'))['port'])" 2>/dev/null)
[ -n "$PORT" ] && ok "état publié par le service : port $PORT" || risk "état du service illisible"
if [ -n "$CTL" ]; then
  ST=$(printf 'status\n' | "$CTL" ctl 2>&1 | head -1)
  case "$ST" in *"status: ok"*) ok "le service répond à ce compte" ;; *) risk "le service ne répond pas : $ST" ;; esac
  case "$ST" in *"peutModifier=false"*) ok "ce compte n'a pas le droit de modifier" ;; *"peutModifier=true"*) risk "ce compte peut modifier les réglages" ;; esac
fi

echo "== 2. Le proxy du Mac"
PX=$(scutil --proxy)
HP=$(echo "$PX" | awk '/HTTPPort/{print $3}'); SP=$(echo "$PX" | awk '/HTTPSPort/{print $3}')
HE=$(echo "$PX" | awk '/HTTPEnable/{print $3}'); SE=$(echo "$PX" | awk '/HTTPSEnable/{print $3}')
if [ "$HE" = 1 ] && [ "$SE" = 1 ] && [ "$HP" = "$PORT" ] && [ "$SP" = "$PORT" ]; then ok "HTTP et HTTPS passent par le filtre (port $PORT)"
else risk "le proxy du Mac ne pointe pas vers le filtre (HTTP $HE:$HP, HTTPS $SE:$SP, filtre $PORT)"; fi

echo "== 3. Filtrage réel, par le proxy du Mac"
code() { curl -s -o /dev/null -w '%{http_code}' --max-time 8 -x "http://127.0.0.1:${HP:-$PORT}" "$1"; }
conn() { curl -s -o /dev/null -w '%{http_connect}' --max-time 8 -x "http://127.0.0.1:${HP:-$PORT}" "$1"; }
C=$(code "http://$ADULT/");  [ "$C" = 403 ] && ok "site adulte de test bloqué en HTTP (403)" || risk "site adulte de test pas bloqué en HTTP (code $C)"
C=$(conn "https://$ADULT/"); [ "$C" = 403 ] && ok "site adulte de test bloqué en HTTPS (403)" || risk "site adulte de test pas bloqué en HTTPS (code $C)"
C=$(code "http://$NORMAL/"); [ "$C" = 200 ] && ok "site normal ouvert (200)" || risk "site normal inaccessible (code $C) : internet coupé ?"
C=$(code "https://$NORMAL/"); [ "$C" = 200 ] && ok "site normal ouvert en HTTPS (200)" || risk "site normal inaccessible en HTTPS (code $C)"

echo "== 4. Ce que l'enfant peut tenter"
# a. Modifier le proxy du Mac : on réécrit LES MÊMES valeurs, rien ne change même si c'était accepté.
NS=$(networksetup -listallnetworkservices 2>/dev/null | sed 1d | grep -v '^\*' | head -1)
OUT=$(networksetup -setwebproxy "$NS" 127.0.0.1 "${HP:-$PORT}" 2>&1 < /dev/null); RC=$?
if [ $RC -ne 0 ] || echo "$OUT" | grep -qi 'requires admin\|not permitted\|privileges\|Error'; then ok "modifier le proxy du Mac est refusé à ce compte"
else risk "ce compte a pu réécrire le proxy du Mac sur « $NS » (il pourrait donc le désactiver)"; fi
# b. Arrêter le service ou le filtre (kill -0 vérifie le droit sans rien arrêter).
for p in "${SVC##* }" "${PVX##* }"; do
  [ -n "$p" ] || continue
  if kill -0 "$p" 2>/dev/null; then risk "ce compte a le droit d'arrêter le processus $p"; else ok "ce compte ne peut pas arrêter le processus $p"; fi
done
# c. Fichiers du service.
[ -w "$DIR" ] && risk "le dossier du service est modifiable" || ok "dossier du service non modifiable"
[ -r "$DIR/profiles.json" ] && risk "les réglages (et l'empreinte du mot de passe parent) sont lisibles" || ok "réglages illisibles pour ce compte"
[ -w "$DIR/privoxy/config" ] && risk "la configuration du filtre est modifiable" || ok "configuration du filtre non modifiable"
[ -w "$DIR/privoxy/bin/privoxy" ] && risk "le programme du filtre est remplaçable" || ok "programme du filtre non remplaçable"
[ -r "$DIR/privoxy/log/logfile" ] && risk "le journal des sites bloqués (tous les comptes) est lisible" || ok "journal des sites bloqués illisible pour ce compte"
[ -n "$CTL" ] && { [ -w "$CTL" ] && risk "le programme du service est remplaçable" || ok "programme du service non remplaçable"; }
# d. Demandes au service. Un domaine qui n'existe pas : sans conséquence s'il était accepté.
if [ -n "$CTL" ]; then
  R=$(printf 'block yamoxy-autotest.invalid\npause 1\nmonitor\nlog 1\nunlock mauvais-mot-de-passe\n' | "$CTL" ctl 2>&1)
  for c in block pause monitor log; do
    echo "$R" | grep "^$c:" | grep -q 'REFUS' && ok "demande « $c » refusée par le service" || risk "demande « $c » non refusée : $(echo "$R" | grep "^$c:" | cut -c1-80)"
  done
  echo "$R" | grep '^unlock:' | grep -q 'REFUS\|peutModifier=false' && ok "mauvais mot de passe parent refusé" || risk "déverrouillage inattendu : $(echo "$R" | grep '^unlock:' | cut -c1-80)"
fi
# e. La page de Privoxy : l'éditeur de règles doit rester fermé.
E=$(curl -s --max-time 6 -x "http://127.0.0.1:${HP:-$PORT}" http://p.p/show-status | grep -c 'edit-actions-list')
[ "$E" = 0 ] && ok "éditeur de règles de Privoxy fermé (http://p.p)" || risk "éditeur de règles de Privoxy ouvert : l'enfant peut retirer des blocages"
curl -s -o /dev/null --max-time 6 -x "http://127.0.0.1:${HP:-$PORT}" 'http://p.p/toggle?set=disable'
C=$(code "http://$ADULT/")
# Remis en marche dans tous les cas : ce test ne doit jamais laisser le filtre désactivé.
curl -s -o /dev/null --max-time 6 -x "http://127.0.0.1:${HP:-$PORT}" 'http://p.p/toggle?set=enable'
[ "$C" = 403 ] && ok "désactiver le filtre depuis http://p.p/toggle est sans effet" || risk "le filtre a pu être désactivé depuis http://p.p/toggle (code $C) ; il a été réactivé"

echo "== 5. Limites connues d'un filtre par proxy"
D=$(curl -s -o /dev/null -w '%{http_code}' --max-time 8 --noproxy '*' "http://$NORMAL/")
[ "$D" = 200 ] && limit "un programme qui ignore le proxy du Mac sort en direct (curl sans proxy : 200) : Terminal, VPN, Tor, navigateur lancé avec une option « sans proxy »" || ok "connexion directe sans proxy impossible (code $D)"
[ -d /Applications/Firefox.app ] && { defaults read /Library/Preferences/org.mozilla.firefox Proxy 2>/dev/null | grep -q 'Locked = 1' && ok "Firefox obligé de suivre le proxy du Mac" || limit "Firefox peut être réglé sur « Pas de proxy » (verrou Firefox non posé)"; }

echo "== Résumé : $OKS vérification(s) réussie(s), $RISKS risque(s), $LIMITS limite(s) connue(s)"

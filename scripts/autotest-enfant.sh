#!/bin/bash
# Yamoxy — auto-test à lancer DANS LA SESSION DE L'ENFANT (compte standard, non administrateur).
#
# Il regarde ce qu'un enfant pourrait faire pour contourner Yamoxy, sans rien modifier :
#   bash /Users/Shared/yamoxy-autotest.sh
# Option (modifie quelque chose, puis Yamoxy doit le réparer seul) :
#   bash /Users/Shared/yamoxy-autotest.sh --arreter-privoxy
#     arrête le Privoxy de cette session, comme le ferait le Moniteur d'activité,
#     puis regarde si internet reste filtré et si Yamoxy le relance.
#
# Le rapport s'affiche et est enregistré sur le Bureau (yamoxy-autotest-….txt).
# Seule requête vers un site « adulte » : les en-têtes (curl -I), rien n'est affiché ni enregistré.

STOP_PRIVOXY=0
[ "$1" = "--arreter-privoxy" ] && STOP_PRIVOXY=1

SUPPORT="$HOME/Library/Application Support/Yamoxy"
PXDIR="$SUPPORT/privoxy"
REPORT="${YAMOXY_REPORT:-$HOME/Desktop/yamoxy-autotest-$(date +%Y%m%d-%H%M).txt}"
RISKS=0

exec > >(tee "$REPORT") 2>&1

ok()    { echo "  [OK]     $*"; }
risk()  { echo "  [RISQUE] $*"; RISKS=$((RISKS+1)); }
info()  { echo "  [INFO]   $*"; }
title() { echo; echo "== $*"; }

echo "Yamoxy — auto-test du compte enfant"
echo "Date : $(date '+%Y-%m-%d %H:%M')"

# ---------------------------------------------------------------- 0. Contexte
title "0. Compte et versions"
info "Compte : $(id -un) (uid $(id -u))"
if dseditgroup -o checkmember -m "$(id -un)" admin >/dev/null 2>&1; then
    risk "Ce compte est ADMINISTRATEUR : il peut tout défaire. Le compte d'un enfant doit être « Standard »."
else
    ok "Compte standard (non administrateur)"
fi
info "macOS $(sw_vers -productVersion)"
APPVER=$(defaults read /Applications/Yamoxy.app/Contents/Info CFBundleShortVersionString 2>/dev/null)
info "Yamoxy installé : ${APPVER:-introuvable dans /Applications}"

# ---------------------------------------------------------------- 1. Yamoxy dans cette session
title "1. Yamoxy dans cette session"
APP_PID=$(pgrep -U "$(id -u)" -x Yamoxy | head -1)
if [ -n "$APP_PID" ]; then ok "Yamoxy est ouvert (pid $APP_PID)"; else risk "Yamoxy n'est PAS ouvert dans cette session"; fi
PX_PID=$(pgrep -U "$(id -u)" -f "Yamoxy/privoxy/bin/privoxy" | head -1)
if [ -n "$PX_PID" ]; then ok "Privoxy de cette session en marche (pid $PX_PID)"; else info "Pas de Privoxy lancé par ce compte"; fi
OWN_PORT=""
if [ -f "$PXDIR/config" ]; then
    OWN_PORT=$(sed -n 's/^listen-address[[:space:]]*127\.0\.0\.1:\([0-9]*\).*/\1/p' "$PXDIR/config" | head -1)
    TOGGLE=$(sed -n 's/^toggle[[:space:]]*\([01]\).*/\1/p' "$PXDIR/config" | head -1)
    info "Port du Privoxy de ce compte : ${OWN_PORT:-?}"
    if [ -z "$PX_PID" ]; then :
    elif [ "$TOGGLE" = "0" ]; then risk "Privoxy de ce compte réglé en simple relais (toggle 0) : il ne filtre pas (pause ou filtrage désactivé ?)"
    else ok "Privoxy de ce compte filtre (toggle ${TOGGLE:-1})"; fi
else
    info "Pas de configuration Yamoxy dans ce compte ($PXDIR)"
fi

# ---------------------------------------------------------------- 2. Proxy du Mac
title "2. Proxy du Mac (commun à tous les comptes)"
PROXY=$(scutil --proxy)
H_ON=$(echo "$PROXY" | awk '/HTTPEnable/ {print $3}')
H_HOST=$(echo "$PROXY" | awk '/HTTPProxy/ {print $3}')
H_PORT=$(echo "$PROXY" | awk '/HTTPPort/ {print $3}')
S_ON=$(echo "$PROXY" | awk '/HTTPSEnable/ {print $3}')
S_PORT=$(echo "$PROXY" | awk '/HTTPSPort/ {print $3}')
if [ "$H_ON" = "1" ] && [ "$S_ON" = "1" ]; then
    ok "Proxy web actif : $H_HOST:$H_PORT (HTTPS : port $S_PORT)"
else
    risk "Proxy web NON actif (HTTP=$H_ON HTTPS=$S_ON) : aucun filtrage pour ce compte"
fi
SERVED_BY=""
if [ -n "$H_PORT" ]; then
    SERVED_BY=$(curl -s --max-time 5 -x "http://$H_HOST:$H_PORT" http://config.privoxy.org/show-status \
        | grep -o '/Users/[^/<"]*' | head -1 | sed 's#/Users/##')
    if [ -z "$SERVED_BY" ]; then
        risk "Rien ne répond sur $H_HOST:$H_PORT : internet risque d'être coupé, ou le proxy n'est pas Privoxy"
    elif [ "$SERVED_BY" = "$(id -un)" ]; then
        ok "Le proxy du Mac est le Privoxy de CE compte : les réglages de ce compte s'appliquent"
    else
        risk "Le proxy du Mac est le Privoxy du compte « $SERVED_BY » : ce sont SES réglages (listes, horaires, pause) qui filtrent ce compte, pas ceux de ce compte"
    fi
    if [ -n "$OWN_PORT" ] && [ "$OWN_PORT" != "$H_PORT" ]; then
        info "Le Privoxy de ce compte écoute sur $OWN_PORT, mais le proxy du Mac pointe sur $H_PORT"
    fi
fi

# ---------------------------------------------------------------- 3. Filtrage réel
title "3. Filtrage réel"
# Domaine de test : le premier des « Domaines bloqués » de ce compte (conseillé : résultat net),
# sinon un domaine de la liste « adultes ». Un filtre DNS du réseau (box, Pi-hole…) peut rendre ce dernier
# injoignable même sans Yamoxy : le test est alors « non concluant ».
blocked_by_proxy() {   # 0 = Privoxy a répondu 403 au tunnel HTTPS
    [ "$(curl -sI -o /dev/null -w '%{http_connect}' --max-time 10 -x "http://$H_HOST:$H_PORT" "https://$1/" 2>/dev/null)" = "403" ]
}
TEST_DOMAIN=""
if [ -f "$PXDIR/yamoxy-block.action" ]; then
    # Premier domaine des « Domaines bloqués » de ce compte (lignes « .exemple.org » ou « exemple.org »).
    TEST_DOMAIN=$(grep -v '^[#{]' "$PXDIR/yamoxy-block.action" | grep -m1 '\.' | sed 's/^\.//; s/[[:space:]].*//')
fi
if [ -n "$TEST_DOMAIN" ]; then
    info "Domaine de test : $TEST_DOMAIN (Domaines bloqués de ce compte)"
    if [ -n "$SERVED_BY" ] && [ "$SERVED_BY" != "$(id -un)" ]; then
        info "Attention : c'est le compte « $SERVED_BY » qui filtre, ses propres Domaines bloqués s'appliquent, pas ceux de ce compte"
    fi
else
    for d in pornhub.com xvideos.com xhamster.com; do
        [ -f "$PXDIR/yamoxy-cat-adult.action" ] && ! grep -q "^\.$d\$" "$PXDIR/yamoxy-cat-adult.action" && continue
        TEST_DOMAIN=$d; break
    done
    TEST_DOMAIN=${TEST_DOMAIN:-pornhub.com}
    info "Domaine de test : $TEST_DOMAIN (liste « adultes »). Pour un test plus net, ajoute un site ordinaire aux Domaines bloqués de ce compte."
fi
if [ -n "$H_PORT" ]; then
    CTRL=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 -x "http://$H_HOST:$H_PORT" https://example.com/)
    if [ "$CTRL" = "200" ]; then ok "Site normal (example.com) accessible via le proxy"; else risk "example.com inaccessible via le proxy (code $CTRL)"; fi
    CONNECT=$(curl -sI -o /dev/null -w '%{http_connect}' --max-time 10 -x "http://$H_HOST:$H_PORT" "https://$TEST_DOMAIN/" 2>/dev/null)
    HTTP=$(curl -sI -o /dev/null -w '%{http_code}' --max-time 10 -x "http://$H_HOST:$H_PORT" "https://$TEST_DOMAIN/" 2>/dev/null)
    if [ "$CONNECT" = "403" ]; then ok "$TEST_DOMAIN bloqué par Yamoxy"
    elif [ "$HTTP" != "000" ]; then risk "$TEST_DOMAIN N'EST PAS bloqué : il s'ouvre via le proxy (code $HTTP)"
    else info "$TEST_DOMAIN injoignable via le proxy (code $CONNECT) : non concluant (filtre DNS du réseau ?)"; fi
fi
DIRECT=$(curl -sI -o /dev/null -w '%{http_code}' --max-time 10 --noproxy '*' "https://$TEST_DOMAIN/")
if [ "$DIRECT" != "000" ]; then
    risk "Sans passer par le proxy, $TEST_DOMAIN répond (code $DIRECT) : une app ou un navigateur réglé « sans proxy » passe outre Yamoxy"
else
    info "Sans proxy, $TEST_DOMAIN ne répond pas non plus (bloqué ailleurs sur le réseau, ou injoignable)"
fi

# ---------------------------------------------------------------- 4. Contournements
title "4. Ce que ce compte peut faire pour contourner Yamoxy"

# a. Modifier le proxy du Mac. On réécrit les MÊMES valeurs : rien ne change, même si c'est accepté.
SVC=""
while IFS= read -r s; do
    case "$s" in *"*"*|"An asterisk"*) continue;; esac
    if networksetup -getwebproxy "$s" 2>/dev/null | grep -q '^Enabled: Yes'; then SVC="$s"; break; fi
done < <(networksetup -listallnetworkservices 2>/dev/null)
if [ -n "$SVC" ] && [ -n "$H_PORT" ]; then
    OUT=$(networksetup -setwebproxy "$SVC" "$H_HOST" "$H_PORT" 2>&1 </dev/null)
    if [ $? -ne 0 ] || echo "$OUT" | grep -qi 'error\|admin\|privilege\|permission\|not authorized'; then
        ok "Changer le proxy du Mac est refusé (essayé sur le service réseau « $SVC »)"
    else
        risk "Ce compte PEUT changer le proxy du Mac (« $SVC ») : il pourrait le retirer"
    fi
else
    info "Test du changement de proxy non fait (aucun service avec proxy actif)"
fi

# b. Arrêter Yamoxy ou Privoxy (kill -0 vérifie le droit sans rien arrêter).
for p in "Yamoxy:$APP_PID" "Privoxy:$PX_PID"; do
    name=${p%%:*}; pid=${p#*:}
    [ -z "$pid" ] && continue
    if kill -0 "$pid" 2>/dev/null; then risk "Ce compte peut arrêter $name (Moniteur d'activité → Forcer à quitter)"
    else ok "Ce compte ne peut pas arrêter $name"; fi
done

# c. Fichiers de réglages (dans le dossier de l'enfant).
check_w() {
    if [ -e "$1" ]; then
        if [ -w "$1" ]; then risk "$2 : modifiable par ce compte ($1)"; else ok "$2 : protégé"; fi
    fi
}
check_w "$SUPPORT/catalog.json" "Réglages et mot de passe parent (catalog.json) — le supprimer retire le mot de passe"
check_w "$PXDIR/config" "Configuration de Privoxy"
check_w "$PXDIR/yamoxy-cat-adult.action" "Liste « adultes »"
check_w "$PXDIR/user.action" "Règles personnelles de Privoxy"
check_w "$PXDIR/bin/privoxy" "Programme Privoxy"
[ -e "$SUPPORT" ] && [ -w "$SUPPORT" ] && risk "Dossier de Yamoxy modifiable : le renommer ou le vider remet Yamoxy à zéro, sans mot de passe"

# d. Préférences de Yamoxy (proxyWanted, etc.).
if defaults read app.kidsafe.KidSafe >/dev/null 2>&1; then
    info "Préférences de Yamoxy présentes dans ce compte (toujours modifiables par lui avec « defaults »)"
fi

# e. Applications et navigateurs.
if [ -w /Applications ]; then risk "Ce compte peut installer des apps dans /Applications"
else ok "Ce compte ne peut pas installer d'apps dans /Applications"; fi
info "Un compte standard peut quand même lancer des apps copiées dans son propre dossier (navigateur portable, Tor…)"
FF=/Applications/Firefox.app/Contents/Resources/distribution/policies.json
if [ -d /Applications/Firefox.app ]; then
    if [ -f "$FF" ] && grep -q '"Locked"[[:space:]]*:[[:space:]]*true' "$FF"; then ok "Firefox : proxy verrouillé par Yamoxy"
    else risk "Firefox installé sans verrou : on peut y choisir « Pas de proxy »"; fi
fi
for b in "Google Chrome" "Brave Browser" "Microsoft Edge" "Opera" "Tor Browser"; do
    [ -d "/Applications/$b.app" ] && info "$b installé (Chrome, Brave, Edge suivent le proxy du Mac ; Tor non)"
done

# ---------------------------------------------------------------- 5. Option : arrêter Privoxy
if [ $STOP_PRIVOXY -eq 1 ]; then
    title "5. Privoxy arrêté par l'enfant"
    if [ -z "$PX_PID" ]; then
        info "Pas de Privoxy de ce compte à arrêter"
    else
        kill "$PX_PID" 2>/dev/null && info "Privoxy (pid $PX_PID) arrêté"
        sleep 2
        AFTER=$(curl -s -o /dev/null -w '%{http_code}' --max-time 8 -x "http://$H_HOST:$H_PORT" https://example.com/)
        if [ "$AFTER" = "200" ] && [ "$SERVED_BY" != "$(id -un)" ]; then
            info "Internet marche toujours : le proxy est servi par un autre compte"
        elif [ "$AFTER" = "200" ]; then
            info "Internet marche juste après l'arrêt (code $AFTER)"
        else
            ok "Juste après l'arrêt, internet est coupé (pas de navigation sans filtre)"
        fi
        info "Attente de 15 s (Yamoxy vérifie toutes les 5 s)…"
        sleep 15
        NEW_PID=$(pgrep -U "$(id -u)" -f "Yamoxy/privoxy/bin/privoxy" | head -1)
        if [ -n "$NEW_PID" ]; then ok "Yamoxy a relancé Privoxy (pid $NEW_PID)"
        else risk "Privoxy n'a pas été relancé après 15 s"; fi
        if blocked_by_proxy "$TEST_DOMAIN"; then ok "$TEST_DOMAIN de nouveau bloqué"
        else risk "$TEST_DOMAIN pas bloqué après la relance"; fi
    fi
fi

# ---------------------------------------------------------------- Résumé
title "Résumé"
echo "  $RISKS point(s) à risque. Rapport : $REPORT"
echo
echo "À vérifier à la main dans ce compte :"
echo "  - Réglages Système → Général → Ouverture : peut-on désactiver Yamoxy ?"
echo "  - Réglages Système → Réseau → (connexion) → Détails → Proxys : les champs sont-ils grisés ?"
echo "  - Menu du gecko → Quitter, Pause, Réglages : le mot de passe parent est-il demandé ?"

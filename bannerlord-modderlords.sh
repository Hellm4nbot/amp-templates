#!/bin/bash
# Template : bannerlord-modderlords (ModderLords by Ryvius, interface graphique par noVNC).
#
# ModderLords est un lanceur Bannerlord cote Windows : il choisit les mods, les
# ordonne, et heberge le serveur dedie Coop officiel avec la meme liste. Il ne
# remplace pas le serveur : il l'habille (modules client-only acceptes, DLL
# resolues, cache de distances des mods de carte, gardes anti-pop-up).
#
# Ici on ne fait que ce qu'aucun script ne peut faire a sa place : un bureau X,
# un prefixe Wine avec les vraies polices Microsoft (sans elles WPF meurt sur
# MapUnresolvedCharacters, mesure), l'archive de l'outil verifiee, et le relais
# noVNC. Tout le reste se pilote a la souris dans le navigateur.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DATA="$ROOT/data"
OUTIL="$DATA/modderlords"
LOGDIR="$ROOT/logs"

mkdir -p "$LOGDIR" 2>/dev/null

log() { printf '[modderlords] %s\n' "$*"; printf '[modderlords] %s\n' "$*" >>"$LOGDIR/modderlords.log" 2>/dev/null; }
die() { log "ERREUR : $*"; exit 1; }

ML_TAG="${MODDERLORDS_TAG:-v1.14.0}"
ML_SHA="${MODDERLORDS_SHA256:-af91c906f4d68e2ca8b4d6b2d7d6e00f8dbbd70670090906b2a05a835553b0b2}"
ML_URL="https://github.com/PlueRyvius/ModderLords/releases/download/${ML_TAG}/ModderLords-${ML_TAG#v}.zip"

export DISPLAY="${DISPLAY:-:99}"
export WINEPREFIX="${WINEPREFIX:-$ROOT/.wine}"
export WINEDEBUG="${WINEDEBUG:--all}"
# wine-10 refuse de lancer un exe sans XDG_RUNTIME_DIR (code 126), et winetricks
# echoue pour la meme raison quand AMP nous lance hors de son shell habituel.
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-$DATA/.xdg}"
mkdir -p "$XDG_RUNTIME_DIR" 2>/dev/null
chmod 700 "$XDG_RUNTIME_DIR" 2>/dev/null
log "prefixe Wine : $WINEPREFIX"

# --- 1. Prefixe -------------------------------------------------------------
if [ ! -d "$WINEPREFIX/drive_c" ]; then
    log "creation du prefixe Wine"
    wineboot -i >/tmp/wineboot.log 2>&1
    wineserver -w 2>/dev/null
fi

# --- 2. Polices Microsoft --------------------------------------------------
# Mesure du 04/12 : sans les vraies Arial/Tahoma, ModderLords plante des la
# premiere fenetre sur MS.Internal.Shaping.TypefaceMap.MapUnresolvedCharacters.
# Copier des Liberation sous les noms Windows ne suffit pas ; winetricks installe
# les fichiers ET les enregistre, et la fenetre s'ouvre. Le temoin evite de
# refaire l'installation a chaque demarrage.
STAMP="$WINEPREFIX/.corefonts-ok"
if [ ! -f "$STAMP" ]; then
    if command -v winetricks >/dev/null 2>&1; then
        log "installation des corefonts (winetricks), cela prend une minute"
        if winetricks -q corefonts >/tmp/corefonts.log 2>&1; then
            wineserver -w 2>/dev/null
            [ -f "$WINEPREFIX/drive_c/windows/Fonts/arial.ttf" ] && touch "$STAMP"
        else
            log "ATTENTION : winetricks a echoue, voir /tmp/corefonts.log"
        fi
    else
        log "ATTENTION : winetricks absent de l'image"
    fi
fi
[ -f "$STAMP" ] && log "polices Microsoft : en place" || log "polices Microsoft : ABSENTES, l'outil risque de planter a l'affichage"

# --- 3. Archive de l'outil (empreinte verifiee) -----------------------------
mkdir -p "$DATA"
if [ ! -f "$OUTIL/ModderLords.exe" ]; then
    zip="/tmp/modderlords-${ML_TAG}.zip"
    if [ ! -s "$zip" ]; then
        log "telechargement de ModderLords ${ML_TAG}"
        curl -fL --retry 3 --retry-delay 5 -o "$zip.part" "$ML_URL" \
            || die "telechargement impossible : $ML_URL"
        mv -f "$zip.part" "$zip"
    fi
    got="$(sha256sum "$zip" | cut -d' ' -f1)"
    [ "$got" = "$ML_SHA" ] || die "empreinte incorrecte pour ${ML_TAG} : $got (attendu $ML_SHA)"
    mkdir -p "$OUTIL"
    unzip -q -o "$zip" -d "$OUTIL" || die "archive illisible"
    log "outil installe : $(ls "$OUTIL" | tr '\n' ' ')"
else
    log "outil deja en place : $OUTIL/ModderLords.exe"
fi
[ -f "$OUTIL/bin/ModderLords.Hook.dll" ] || log "ATTENTION : bin/ModderLords.Hook.dll manquant — l'hebergement en a besoin"
[ -d "$OUTIL/compat" ] || log "ATTENTION : dossier compat/ manquant — les gardes serveur en dependent"

# --- 4. Bureau X ------------------------------------------------------------
if ! pgrep -x Xvnc >/dev/null 2>&1; then
    log "demarrage de Xvnc sur :99"
    Xvnc :99 -geometry 1400x950 -depth 24 -rfbport 5900 \
         -SecurityTypes None -AlwaysShared -desktop modderlords >/tmp/xvnc.log 2>&1 &
    sleep 3
    pgrep -x Xvnc >/dev/null 2>&1 || { tail -5 /tmp/xvnc.log; die "Xvnc n'a pas demarre"; }
fi
pgrep -x fluxbox >/dev/null 2>&1 || { fluxbox >/tmp/fluxbox.log 2>&1 & sleep 1; }

# --- 5. Relais noVNC -------------------------------------------------------
# L'image ecoute 8642 en dur ; AMP peut attribuer un autre numero a l'instance,
# donc on ouvre toute la plage susceptible d'apparaitre dans l'onglet Ports.
for p in 8642 8643 8644 8645 8646 8647 8648; do
    pgrep -f "websockify.*$p" >/dev/null 2>&1 && continue
    websockify --web=/usr/share/novnc "$p" 127.0.0.1:5900 >"/tmp/websockify-$p.log" 2>&1 &
done
sleep 2
OUVERT=""
for p in 8642 8643 8644 8645 8646 8647 8648; do
    pgrep -f "websockify.*$p" >/dev/null 2>&1 && OUVERT="$OUVERT $p"
done

# --- 6. Adresse affichee ---------------------------------------------------
HOST_AFFICHE=""
case "${MODDERLORDS_PUBLIC_HOST:-}" in
    ''|*'{{'*) ;;
    *) HOST_AFFICHE="$MODDERLORDS_PUBLIC_HOST" ;;
esac
[ -z "$HOST_AFFICHE" ] && HOST_AFFICHE="$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -1)"
[ -z "$HOST_AFFICHE" ] && HOST_AFFICHE="$(hostname -I 2>/dev/null | tr ' ' '\n' | grep -E '^[0-9]+\.' | grep -v '^127\.' | head -1)"
[ -z "$HOST_AFFICHE" ] && HOST_AFFICHE="$(hostname 2>/dev/null || echo localhost)"

log "=============================================================="
log " ModderLords ${ML_TAG} dans le navigateur"
log "   http://$HOST_AFFICHE:<port>/vnc.html"
log "   <port> = ligne « Interface ModderLords » de l'onglet Ports (relais :$OUVERT)"
log " interface graphique : aucune fenetre ne s'ouvre chez toi, tout se passe"
log "   dans cet onglet — souris et clavier piloted l'outil a distance"
log "=============================================================="
log "ordre de mise en route, la premiere fois :"
log " 1. « Download Coop » : repondre Yes telecharge Coop + le serveur dedie"
log "    depuis GitHub (empreintes verifiees), sans passer par le Workshop"
log " 2. onglet Folders : le serveur dedie peut aussi pointer sur un dossier deja"
log "    present (reglage « Dedicated server folder »)"
log " 3. onglet Mods : cocher la chaine, puis Save"
log " 4. onglet Saves : nom de campagne neuf = monde neuf"
log " 5. onglet Server : port 4200, mot de passe si besoin"
log " 6. Launch server, puis accepter les termes de Coop a la main"
log "=============================================================="

# --- 7. L'outil ------------------------------------------------------------
cd "$OUTIL" || die "dossier de l'outil introuvable"
if pgrep -f "ModderLords.exe" >/dev/null 2>&1; then
    log "outil deja en cours d'execution"
else
    # Premier demarrage : le prefixe vient d'etre cree et Wine peut echouer une
    # fois avant que le registre soit stable (mesure du 04/12 : la fenetre ne
    # s'ouvre pas, le script sortait en code 1 au bout de 46 s et l'instance
    # mourait). On relance au lieu d'abandonner.
    for essai in 1 2 3; do
        log "lancement de ModderLords.exe (essai $essai/3)"
        wine ModderLords.exe >"$LOGDIR/modderlords.out" 2>&1 &
        for _ in $(seq 1 20); do
            sleep 2
            pgrep -f "ModderLords.exe" >/dev/null 2>&1 && break
        done
        pgrep -f "ModderLords.exe" >/dev/null 2>&1 && break
        log "  fenetre non ouverte, dernieres lignes :"
        tail -6 "$LOGDIR/modderlords.out" 2>/dev/null | sed 's/^/    /'
        sleep 5
    done
fi
if pgrep -f "ModderLords.exe" >/dev/null 2>&1; then
    log "modderlords : interface prete (fenetre ouverte dans le bureau distant)"
else
    cp -f /tmp/xvnc.log "$LOGDIR/" 2>/dev/null
    cp -f /tmp/websockify-*.log "$LOGDIR/" 2>/dev/null
    log "ERREUR : l'outil ne demarre pas. Journaux conserves dans $LOGDIR/"
    exit 1
fi

# --- 8. Maintien en vie ----------------------------------------------------
# AMP considere l'instance vivante tant que ce script tourne. On surveille
# l'outil : s'il tombe, on le dit au lieu de laisser une instance « vivante »
# sans interface.
while true; do
    sleep 30
    if ! pgrep -f "ModderLords.exe" >/dev/null 2>&1; then
        cp -f /tmp/xvnc.log "$LOGDIR/" 2>/dev/null
        log "outil arrete (fenetre fermee ou plantage). Journaux dans $LOGDIR/"
        tail -12 "$LOGDIR/modderlords.out" 2>/dev/null
        exit 1
    fi
done

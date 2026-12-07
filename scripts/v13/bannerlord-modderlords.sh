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

ML_TAG="${MODDERLORDS_TAG:-v1.16.0}"
ML_SHA="${MODDERLORDS_SHA256:-45fec49154628e0191054b224a58dbb9d005b454ffbd8bb9575658dc2893a842}"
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
# Rendu logiciel de WPF : avec l'acceleration, les popups (la liste deroulante du champ
# Profile) sont des fenetres a transparence que Wine ne compose pas — la liste s'ouvre
# sans jamais s'afficher. Desactiver dwmapi casse le demarrage de l'outil, cette cle-ci
# non : elle force le rendu logiciel et les popups redeviennent de simples fenetres.
# La cle vit dans le prefixe : on la rejoue a chaque demarrage pour survivre a un
# prefixe recree (Update qui remplace .wine).
if ! wine reg query 'HKCU\Software\Microsoft\Avalon.Graphics' 2>/dev/null | grep -q DisableHWAcceleration; then
    wine reg add 'HKCU\Software\Microsoft\Avalon.Graphics' /v DisableHWAcceleration \
        /t REG_DWORD /d 1 /f >/dev/null 2>&1 && log "rendu WPF : acceleration desactivee (popups visibles)"
fi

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

# --- 3bis. Mods de contenu et module de compatibilite ----------------------
# Les mods vivent dans data/Modules, comme dans tout serveur dedie Bannerlord.
# Chaque entree de « Mods archive » est une URL, ou URL|sha256, separees par des
# points-virgules. On extrait proprement : l'archive Nexus contient tantot le
# dossier du module a la racine, tantot un dossier intermediaire, donc on cherche
# le SubModule.xml plutot que de deviner.
CACHE_MODS="$ROOT/mods-cache"

poser_un_mod() {   # $1 archive, $2 temoin, $3 empreinte, $4 racine (defaut Modules)
    a="$1"; stamp="$2"; sha="$3"; racine="${4:-Modules}"
    if [ -f "$stamp" ]; then
        IFS='|' read -r sha_connu liste_connue < "$stamp" || true
        if [ "$sha_connu" = "$sha" ] && [ -n "${liste_connue:-}" ] &&            printf '%s\n' "$liste_connue" | tr ',' '\n' | while IFS= read -r n; do
               [ -n "$n" ] || continue
               [ -d "$DATA/$racine/$n" ] || exit 1
           done; then
            log "  deja installe : $liste_connue"
            return 0
        fi
    fi
    work="/tmp/mods/x-$$"; rm -rf "$work"; mkdir -p "$work"
    case "$a" in
        *.7z)  7z x -y -o"$work" "$a" >/dev/null 2>&1 ;;
        *.zip) unzip -q -o "$a" -d "$work" >/dev/null 2>&1 ;;
        *) log "  format inconnu : $(basename "$a")"; return 1 ;;
    esac
    # Tous les modules de l'archive, pas seulement le premier : un pack serveur en
    # contient une vingtaine. On garde le chemin le plus court pour chaque nom, ce
    # qui absorbe les archives a double niveau (ButterLib/ButterLib/SubModule.xml).
    map="$(find "$work" -maxdepth 4 -name SubModule.xml -printf '%d\t%h\n' 2>/dev/null | sort -n)"
    if [ -z "$map" ]; then
        log "  aucun SubModule.xml dans $(basename "$a"), archive ignoree"
        rm -rf "$work"; return 1
    fi
    poses=""
    while IFS=$'\t' read -r prof ondeur; do
        [ -n "${ondeur:-}" ] || continue
        nom_mod="$(basename "$ondeur")"
        case ",$poses," in *",$nom_mod,"*) continue ;; esac
        # racine : un dossier de tete nomme Modules* impose la sienne (packs mixtes)
        rel="${ondeur#$work/}"; tete="${rel%%/*}"
        case "$tete" in
            Modules*) [ "$tete" != "$rel" ] && cible="$tete" || cible="$racine" ;;
            *)        cible="$racine" ;;
        esac
        mkdir -p "$DATA/$cible"
        rm -rf "$DATA/$cible/$nom_mod"
        if mv "$ondeur" "$DATA/$cible/$nom_mod"; then
            log "  module pose : $cible/$nom_mod"
            poses="${poses:+$poses,}$nom_mod"
        fi
    done <<EOF
$map
EOF
    [ -n "$poses" ] && printf '%s|%s\n' "$sha" "$poses" > "$stamp" 2>/dev/null
    rm -rf "$work"
}

poser_mods() {
    [ -n "${MODDERLORDS_MODS_ARCHIVE:-}" ] || return 0
    mkdir -p "$CACHE_MODS" "$DATA/Modules"
    printf '%s\n' "$MODDERLORDS_MODS_ARCHIVE" | tr ';' '\n' | while IFS= read -r entree; do
        entree="$(printf '%s' "$entree" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
        [ -n "$entree" ] || continue
        case "$entree" in *exemple*|*example.com*|*example.org*) continue ;; esac
        # trois champs possibles : URL | sha256 | racine cible (Modules par defaut)
        url="${entree%%|*}"; reste=""
        case "$entree" in *"|"*) reste="${entree#*|}" ;; esac
        sha=""; racine="Modules"
        case "$reste" in
            "") ;;
            *"|"*) sha="$(printf '%s' "${reste%%|*}" | tr -d '[:space:]')"
                   racine="$(printf '%s' "${reste#*|}" | tr -d '[:space:]')" ;;
            *)     sha="$(printf '%s' "$reste" | tr -d '[:space:]')" ;;
        esac
        case "$racine" in Modules*|"") ;; *) racine="Modules" ;; esac
        nom="$(basename "${url%%\?*}")"
        local_file="$CACHE_MODS/$nom"
        if [ ! -s "$local_file" ]; then
            log "telechargement : $nom"
            curl -fL --retry 3 --retry-delay 5 -o "$local_file.part" "$url" >/dev/null 2>&1 \
                || { log "  ECHEC du telechargement, entree ignoree"; rm -f "$local_file.part"; continue; }
            mv -f "$local_file.part" "$local_file"
        else
            log "deja en cache : $nom"
        fi
        if [ -n "$sha" ]; then
            got="$(sha256sum "$local_file" | cut -d' ' -f1)"
            if [ "$got" != "$sha" ]; then
                log "  empreinte incorrecte pour $nom, entree ignoree"
                rm -f "$local_file"
                continue
            fi
        else
            sha="$(sha256sum "$local_file" | cut -d' ' -f1)"
        fi
        poser_un_mod "$local_file" "$local_file.stamp" "$sha" "$racine"
    done
}

# Le cache des archives vit avec l'instance (mods-cache), pas dans /tmp : sinon
# chaque demarrage retelechargerait plusieurs gigaoctets.

# ModderLords relie a coup de jonctions Windows, que Wine ne sait pas creer
# (« Could not create junction … Failed to open », mesure du 04/12 ; la commande
# mklink /J echoue de la meme facon). Il en demande trois sortes :
#   overlay\<profil>\<mod>\bin\Win64_Shipping_Server -> bin client du mod
#   overlay\<profil>\<mod>\<sous-dossier>             -> sous-dossier du mod
#   <serveur>\engine\Modules\<mod>                    -> dossier du mod
# On les pose en liens Unix : le serveur lit exactement la meme chose, sans
# dependre de l'API de reparation de Wine. Les modules vanilla sont exclus.
MODULES_VANILLE=" Native SandBoxCore SandBox StoryMode CustomBattle Multiplayer BirthAndDeath ModderLords.Compat "

est_vanille() {
    case "$MODULES_VANILLE" in *" $1 "*) return 0 ;; esac
    return 1
}

# Wine stable ne sait pas creer de jonction NTFS : les versions precedentes
# posaient donc des liens Unix ou des copies dures a la place, en vain. Wine
# STAGING (patchs ntdll de Erich Hoover) sait faire un vrai point de reparse,
# l'outil relie donc ses mods lui-meme. On se contente de retirer les artefacts
# des versions precedentes, qui empecheraient l'outil de creer ses jonctions.
nettoyer_pour_jonctions() {
    ov="$WINEPREFIX/drive_c/users/amp/AppData/Local/ModderLords/overlay"
    if [ -d "$ov" ]; then
        rm -rf "$ov" && log "overlay purge (l'outil le reconstruit en jonctions)"
    fi
    srv="$(find "$WINEPREFIX/drive_c/users" -maxdepth 1 -type d -name "BannerlordCoop Dedicated Server*" 2>/dev/null | head -1)"
    [ -n "$srv" ] || return 0
    for mod in "$DATA/Modules"/*/; do
        nom="$(basename "$mod")"
        est_vanille "$nom" && continue
        for d in "$srv/engine/Modules/$nom" "$srv/Modules/$nom"; do
            [ -e "$d" ] || continue
            rm -rf "$d" && log "artefact retire : ${d#$srv/}"
        done
    done
}

poser_mods
nettoyer_pour_jonctions


# --- 4. Bureau X, avec le mot de passe du panneau ---------------------------
# L'entree de l'image (/coodsz-desktop.sh) demarre son propre Xvnc AVANT que
# l'agent AMP n'injecte les reglages du template : elle ne peut donc jamais voir
# le mot de passe du panneau et genere le sien. On reprend le bureau comme le
# fait le template TAOM : on ecrit mot de passe + rfbauth, on relance Xvnc, et on
# affiche le mot de passe dans la console.
VNC_HOME="${HOME:-/home/amp}"
PW_FILE="$VNC_HOME/.coodsz-vnc.pass"
RFB_FILE="$VNC_HOME/.coodsz-vnc.rfbauth"
vncpw=""
origine=""
case "${COODSZ_VNC_PASSWORD:-}" in
    ''|*'{{'*) ;;
    *) vncpw="$COODSZ_VNC_PASSWORD"; origine="reglage VNC Password du panneau" ;;
esac
if [ -z "$vncpw" ] && [ -s "$PW_FILE" ]; then
    read -r vncpw < "$PW_FILE" || true
    [ -n "$vncpw" ] && origine="mot de passe conserve avec l'instance"
fi
if [ -z "$vncpw" ]; then
    vncpw="$(tr -dc 'A-Za-z0-9' </dev/urandom 2>/dev/null | head -c 12)"
    origine="genere maintenant"
fi
printf '%s' "$vncpw" > "$PW_FILE" 2>/dev/null; chmod 600 "$PW_FILE" 2>/dev/null
printf '%s\n' "$vncpw" | vncpasswd -f > "$RFB_FILE" 2>/dev/null; chmod 600 "$RFB_FILE" 2>/dev/null

pkill -x fluxbox 2>/dev/null
pkill -x Xvnc 2>/dev/null
sleep 1
log "demarrage de Xvnc sur :99 (authentification par mot de passe)"
Xvnc :99 -geometry 1280x900 -depth 24 -rfbport 5900 \
     -rfbauth "$RFB_FILE" -SecurityTypes VncAuth -AlwaysShared \
     -desktop modderlords >/tmp/xvnc.log 2>&1 &
sleep 3
if ! pgrep -x Xvnc >/dev/null 2>&1; then
    tail -5 /tmp/xvnc.log 2>/dev/null
    die "Xvnc n'a pas demarre"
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
log "   mot de passe : ${vncpw}   (${origine})"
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
nettoyer_pour_jonctions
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
        wine explorer /desktop=ml,1280x900 ModderLords.exe >"$LOGDIR/modderlords.out" 2>&1 &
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
# AMP considere l'instance vivante tant que ce script tourne. L'outil est une
# application de bureau : elle peut mourir sur une boite de dialogue Windows que
# Wine ne sait pas honorer (mesure du 04/12 : « Parcourir » -> Microsoft.Win32.
# OpenFolderDialog -> AllocateComObject -> 0xC0000005, processus tue). Plutot que
# de laisser l'instance mourir avec elle, on la relance : l'operateur retrouve sa
# fenetre au lieu d'un shard arrete.
relances=0
while true; do
    sleep 30
    pgrep -f "ModderLords.exe" >/dev/null 2>&1 && continue
    cp -f /tmp/xvnc.log "$LOGDIR/" 2>/dev/null
    cp -f "$LOGDIR/modderlords.out" "$LOGDIR/modderlords.out.dernier" 2>/dev/null
    log "outil arrete (fenetre fermee ou plantage). Dernieres lignes :"
    tail -6 "$LOGDIR/modderlords.out" 2>/dev/null | sed 's/^/    /'
    relances=$((relances + 1))
    if [ "$relances" -gt 20 ]; then
        log "ERREUR : l'outil est tombe $relances fois, arret. Journaux dans $LOGDIR/"
        exit 1
    fi
    log "relance de l'outil ($relances/20)"
    ( cd "$OUTIL" && wine explorer /desktop=ml,1280x900 ModderLords.exe >>"$LOGDIR/modderlords.out" 2>&1 & )
    for _ in $(seq 1 15); do
        sleep 2
        pgrep -f "ModderLords.exe" >/dev/null 2>&1 && break
    done
    pgrep -f "ModderLords.exe" >/dev/null 2>&1 && log "fenetre de nouveau ouverte"
done

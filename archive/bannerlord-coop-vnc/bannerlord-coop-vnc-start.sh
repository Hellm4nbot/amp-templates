#!/bin/bash
# Lance l'outil Coodsz Coop and Friends dans l'ecran virtuel monte par l'image coodsz-amp:amp3.
# Template : bannerlord-coop-vnc (Bannerlord Coop, interface graphique par noVNC).
#
# Execute par l'agent AMP 3 avec les variables du template : DISPLAY=:99,
# WINEPREFIX=<racine de l'instance>.wine, WINEDEBUG=-all.
# Le prefixe Wine est prepare ici et non a la construction de l'image : il doit
# appartenir a l'utilisateur de l'instance et survivre aux recreations du
# conteneur.
set -u

ROOT="$(cd "$(dirname "$0")" && pwd)"
# Journal durable des decisions du template : la console AMP ne garde pas
# toujours la sortie, et sans trace on ne peut pas dire si le superviseur a vu la
# demande de demarrage de l'outil. Ecrase a chaque demarrage de l'instance.
TRACE="${ROOT:-/amp/bannerlordcoopvnc}/coodsz-template.log"
if [ -d "${ROOT:-/amp/bannerlordcoopvnc}" ]; then
    printf '=== %s demarrage de l instance ===\n' "$(date '+%Y-%m-%d %H:%M:%S')" > "$TRACE" 2>/dev/null || TRACE=""
fi
log() {
    echo "[coodsz] $*"
    [ -n "${TRACE:-}" ] && printf '%s %s\n' "$(date '+%H:%M:%S')" "$*" >> "$TRACE" 2>/dev/null
    return 0
}

EXE="$(find "$ROOT/app" -maxdepth 4 -name 'Coodsz Coop Client Launcher.exe' -printf '%T@\t%p\n' 2>/dev/null | sort -rn | head -1 | cut -f2-)"
# Plusieurs copies peuvent coexister : celle posee par la mise a jour du template
# et celle que l'outil ecrit quand il se met a jour lui-meme depuis son interface.
# On lance la plus recente, sinon une mise a jour faite dans l'outil serait
# silencieusement ignoree au demarrage suivant — l'ancienne version reviendrait.
NB_EXE="$(find "$ROOT/app" -maxdepth 4 -name 'Coodsz Coop Client Launcher.exe' 2>/dev/null | wc -l)"
[ "${NB_EXE:-0}" -gt 1 ] && log "plusieurs copies de l'outil ($NB_EXE) : la plus recente est utilisee"
if [ -z "$EXE" ]; then
    log "outil absent. Lance une mise a jour (Update) : l'archive officielle sera telechargee depuis GitHub."
    exit 1
fi

export DISPLAY="${DISPLAY:-:99}"
export WINEPREFIX="${WINEPREFIX:-$ROOT/.wine}"
export WINEDEBUG="${WINEDEBUG:--all}"
# wine-10 refuse de lancer un exe sans XDG_RUNTIME_DIR (« error: XDG_RUNTIME_DIR
# is invalid or not set », code 126) : visible seulement hors du lancement
# normal d'AMP, donc on le fixe ici une fois pour toutes.
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-$ROOT/data/.xdg}"
mkdir -p "$XDG_RUNTIME_DIR" 2>/dev/null
chmod 700 "$XDG_RUNTIME_DIR" 2>/dev/null
log "prefixe Wine : $WINEPREFIX"

# --- 1. Prefixe ---
if [ ! -d "$WINEPREFIX/drive_c" ]; then
    log "creation du prefixe Wine"
    wineboot -i >/tmp/wineboot.log 2>&1
    wineserver -w 2>/dev/null
fi

# --- 2. Polices ---
# Sans les vraies Arial/Times/Courier, WPF meurt sur MapUnresolvedCharacters.
FD="$WINEPREFIX/drive_c/windows/Fonts"
mkdir -p "$FD"
# Garde sur un temoin, jamais sur arial.ttf : le repli Liberation ecrit ce meme
# fichier, donc un garde sur arial.ttf ferait sauter winetricks pour toujours
# apres un premier echec, et WPF replanterait sans que rien ne le signale.
STAMP="$WINEPREFIX/.corefonts-ok"
if [ ! -f "$STAMP" ]; then
    if command -v winetricks >/dev/null 2>&1; then
        log "installation des corefonts (winetricks), cela prend une minute"
        if winetricks -q corefonts >/tmp/corefonts.log 2>&1; then
            wineserver -w 2>/dev/null
            [ -f "$FD/arial.ttf" ] && touch "$STAMP"
        else
            log "winetricks a echoue, voir /tmp/corefonts.log"
        fi
    fi
fi
if [ ! -f "$STAMP" ]; then
    # Repli : Liberation est metriquement compatible et suffit a WPF pour demarrer.
    LIB=/usr/share/fonts/truetype/liberation
    log "corefonts indisponibles, repli sur Liberation"
    cp -f "$LIB/LiberationSans-Regular.ttf"     "$FD/arial.ttf"    2>/dev/null
    cp -f "$LIB/LiberationSans-Bold.ttf"        "$FD/arialbd.ttf"  2>/dev/null
    cp -f "$LIB/LiberationSans-Italic.ttf"      "$FD/ariali.ttf"   2>/dev/null
    cp -f "$LIB/LiberationSans-BoldItalic.ttf"  "$FD/arialbi.ttf"  2>/dev/null
    cp -f "$LIB/LiberationSerif-Regular.ttf"    "$FD/times.ttf"    2>/dev/null
    cp -f "$LIB/LiberationSerif-Bold.ttf"       "$FD/timesbd.ttf"  2>/dev/null
    cp -f "$LIB/LiberationMono-Regular.ttf"     "$FD/cour.ttf"     2>/dev/null
    cp -f "$LIB/LiberationSans-Regular.ttf"     "$FD/segoeui.ttf"  2>/dev/null
    cp -f "$LIB/LiberationSans-Bold.ttf"        "$FD/segoeuib.ttf" 2>/dev/null
    cp -f "$LIB/LiberationSans-Regular.ttf"     "$FD/tahoma.ttf"   2>/dev/null
    cp -f "$LIB/LiberationSans-Regular.ttf"     "$FD/calibri.ttf"  2>/dev/null
    cp -f "$LIB/LiberationSans-Bold.ttf"        "$FD/calibrib.ttf" 2>/dev/null
fi
log "polices presentes : $(ls "$FD" 2>/dev/null | wc -l) fichiers"

# --- 2a-bis. Runtime Visual C++ 2015-2022 ------------------------------------
# L'outil refuse de demarrer le serveur si le runtime installe est plus ancien
# que celui qu'il exige (« 14.42 installe, 14.44 requis ») : c'est la version de
# msvcp140.dll dans le prefixe, et Wine fournit la sienne, figee en 14.42.
#
# winetricks ne convient pas ici : son installateur echoue sous Wine (status 126,
# faute de XDG_RUNTIME_DIR) et les DLL du paquet 64 bits ne portent pas le suffixe
# _x64 attendu mais _amd64. On fait donc ce que fait winetricks en interne :
# cabextract sur le paquet officiel, puis pose des DLL et surcharge « native ».
STAMP_VC="$WINEPREFIX/.vcrun2022-ok"
version_fichier() {
    python3 - "$1" <<'PYV' 2>/dev/null
import re, sys
try:
    b = open(sys.argv[1], "rb").read()
except OSError:
    sys.exit()
vus = []
for m in re.finditer(rb"(?:\d\x00){1,2}\.\x00(?:\d\x00){1,2}\.\x00(?:\d\x00){4,5}", b):
    v = m.group().decode("utf-16-le")
    if v not in vus:
        vus.append(v)
print(vus[-1] if vus else "")
PYV
}

DLLS_VC="msvcp140.dll msvcp140_1.dll msvcp140_2.dll msvcp140_atomic_wait.dll msvcp140_codecvt_ids.dll vcruntime140.dll vcruntime140_1.dll concrt140.dll"

pose_vcpp() {
    # pose_vcpp <paquet> <suffixe> <repertoire cible>
    local paquet="$1" suffixe="$2" cible="$3"
    local brut="/tmp/vcpp-brut" dll="/tmp/vcpp-dll" charge=""
    rm -rf "$brut" "$dll"; mkdir -p "$brut" "$dll"
    cabextract -q --directory="$brut" "$paquet" >/dev/null 2>&1
    for f in "$brut"/*; do
        [ -f "$f" ] || continue
        if cabextract -l -q "$f" 2>/dev/null | grep -q "msvcp140.dll${suffixe}"; then
            charge="$f"; break
        fi
    done
    [ -n "$charge" ] || return 1
    cabextract -q --directory="$dll" "$charge" >/dev/null 2>&1
    local d
    for d in $DLLS_VC; do
        [ -f "$dll/${d}${suffixe}" ] && cp -f "$dll/${d}${suffixe}" "$cible/$d"
    done
    return 0
}

V0="$(version_fichier "$WINEPREFIX/drive_c/windows/system32/msvcp140.dll")"
case "$V0" in
    14.4[4-9].*|14.[5-9].*|1[5-9].*) DEJA_BON=1 ;;
    *) DEJA_BON=0 ;;
esac
if [ ! -f "$STAMP_VC" ] || [ "${DEJA_BON:-0}" = 0 ]; then
    ARCH_VC="$ROOT/data/.archives"
    mkdir -p "$ARCH_VC"
    for paire in "x64:https://aka.ms/vs/17/release/vc_redist.x64.exe" "x86:https://aka.ms/vs/17/release/vc_redist.x86.exe"; do
        nom="${paire%%:*}"; url="${paire#*:}"
        [ -s "$ARCH_VC/vc_redist.$nom.exe" ] && continue
        log "telechargement du runtime Visual C++ ($nom) : 3 Mo a 25 Mo"
        curl -fsSL --retry 3 -o "$ARCH_VC/vc_redist.$nom.exe.part" "$url" \
            && mv "$ARCH_VC/vc_redist.$nom.exe.part" "$ARCH_VC/vc_redist.$nom.exe"
    done
    [ -s "$ARCH_VC/vc_redist.x64.exe" ] && pose_vcpp "$ARCH_VC/vc_redist.x64.exe" _amd64 "$WINEPREFIX/drive_c/windows/system32"
    [ -s "$ARCH_VC/vc_redist.x86.exe" ] && pose_vcpp "$ARCH_VC/vc_redist.x86.exe" _x86 "$WINEPREFIX/drive_c/windows/syswow64"
    # surcharge : sans elle, Wine continue de charger ses propres DLL.
    for d in msvcp140 msvcp140_1 msvcp140_2 msvcp140_atomic_wait msvcp140_codecvt_ids vcruntime140 vcruntime140_1 concrt140; do
        WINEPREFIX="$WINEPREFIX" wine reg add 'HKCU\Software\Wine\DllOverrides' /v "$d" /d native,builtin /f >/dev/null 2>&1
    done
    wineserver -w 2>/dev/null
    V="$(version_fichier "$WINEPREFIX/drive_c/windows/system32/msvcp140.dll")"
    [ -n "$V" ] && echo "$V" > "$STAMP_VC"
fi
V="$(version_fichier "$WINEPREFIX/drive_c/windows/system32/msvcp140.dll")"
if [ -n "$V" ]; then
    log "runtime Visual C++ : $V"
    case "$V" in
        14.4[4-9].*|14.[5-9].*|1[5-9].*) ;;
        *) log "ATTENTION : l'outil demande 14.44 ou plus, $V est installe." ;;
    esac
else
    log "runtime Visual C++ : version illisible"
fi

# --- 2b. Mot de passe VNC : appliquer le reglage du panneau, et l'afficher ---
# L'entrypoint de l'image (PID 1) ne recoit pas les variables du template : il
# choisit le mot de passe sans jamais voir le reglage « VNC Password ». Ici elles
# arrivent, puisque c'est l'agent AMP qui nous lance avec App.EnvironmentVariables.
# Donc : quand le reglage est renseigne, on reecrit le fichier d'authentification
# et on redemarre Xvnc — necessaire, Xvnc ne lit son rfbauth qu'au demarrage.
# Sans reglage, on ne touche a rien : le mot de passe de l'entrypoint, conserve
# avec l'instance, reste en vigueur.
VNC_HOME="${HOME:-/home/amp}"
PW_FILE="$VNC_HOME/.coodsz-vnc.pass"
RFB_FILE="$VNC_HOME/.coodsz-vnc.rfbauth"
vncpw=""
origine=""

case "${COODSZ_VNC_PASSWORD:-}" in
    ''|*'{{'*)
        # vide, ou jeton que AMP n'a pas substitue : ne pas le prendre au mot
        ;;
    *)
        vncpw="$COODSZ_VNC_PASSWORD"
        origine="reglage VNC Password"
        ;;
esac

if [ -z "$vncpw" ]; then
    if [ -s "$PW_FILE" ]; then
        vncpw="$(cat "$PW_FILE")"
        origine="conserve avec l'instance"
    else
        vncpw="$(head -c 32 /dev/urandom | base64 | tr -d '/+=' | cut -c1-12)"
        printf '%s' "$vncpw" > "$PW_FILE"
        chmod 600 "$PW_FILE" 2>/dev/null
        origine="genere maintenant, conserve dans $PW_FILE"
    fi
fi

# Fiabilite d'abord : si le redemarrage de Xvnc ne prend pas, on le signale et on
# laisse le mot de passe precedent plutot que d'annoncer un mot de passe faux.
if [ "$origine" = "reglage VNC Password" ] && [ "$vncpw" != "$(cat "$PW_FILE" 2>/dev/null || true)" ]; then
    log "reglage VNC Password different de celui en vigueur : redemarrage de Xvnc"
    pkill -x fluxbox 2>/dev/null
    pkill -x Xvnc 2>/dev/null
    for _ in $(seq 1 20); do pgrep -x Xvnc >/dev/null 2>&1 || break; sleep 0.5; done
    rm -f /tmp/.X99-lock /tmp/.X11-unix/X99 2>/dev/null
    printf '%s\n' "$vncpw" | vncpasswd -f > "$RFB_FILE" 2>/dev/null
    chmod 600 "$RFB_FILE" 2>/dev/null
    Xvnc :99 -geometry 1280x900 -depth 24 -rfbport 5900 \
         -rfbauth "$RFB_FILE" -SecurityTypes VncAuth \
         -AlwaysShared -desktop coodsz >/tmp/xvnc.log 2>&1 &
    sleep 3
    if pgrep -x Xvnc >/dev/null 2>&1; then
        log "Xvnc redemarre : le reglage VNC Password est applique"
    else
        log "ATTENTION : Xvnc n'a pas redemarre (voir /tmp/xvnc.log) — mot de passe inchange"
        vncpw="$(cat "$PW_FILE" 2>/dev/null || echo '?')"
        origine="precedent, le redemarrage de Xvnc a echoue"
    fi
    fluxbox >/tmp/fluxbox.log 2>&1 &
    sleep 1
fi

# Adresse a afficher : celle que l'operateur ouvrira reellement. Le conteneur ne
# peut pas deviner le nom de domaine servi par un reverse proxy, d'ou le reglage
# « Public Address » ; a defaut on prend l'adresse liee a la route par defaut,
# qui est celle de la machine sur le LAN.
HOST_AFFICHE=""
case "${COODSZ_PUBLIC_HOST:-}" in
    ''|*'{{'*) ;;                       # vide, ou jeton non substitue
    *) HOST_AFFICHE="$COODSZ_PUBLIC_HOST" ;;
esac
if [ -z "$HOST_AFFICHE" ]; then
    HOST_AFFICHE="$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -1)"
fi
if [ -z "$HOST_AFFICHE" ]; then
    # Repli sans iproute2 : premiere IPv4 non locale de la machine.
    HOST_AFFICHE="$(hostname -I 2>/dev/null | tr ' ' '\n' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | grep -v '^127\.' | head -1)"
fi
[ -z "$HOST_AFFICHE" ] && HOST_AFFICHE="$(hostname 2>/dev/null || echo localhost)"

# Port de l'interface : celui de l'onglet Ports. AMP 3 publie 1:1, et l'image
# ecoute 8642 en dur ; la variable ne sert que si le template en declare un autre.
WEBPORT="${COODSZ_WEB_PORT:-8642}"
case "$WEBPORT" in ''|*'{{'*) WEBPORT=8642 ;; esac

# L'image ecoute noVNC sur 8642 en dur, mais AMP peut attribuer un autre numero
# a cette instance (8642 deja pris par une voisine, meme arretee) : le navigateur
# tombe alors sur un port publie mais ferme. On ouvre donc un relais sur toute la
# plage que l'onglet Ports est susceptible d'afficher. Inoffensif : seuls les
# numeros reellement publies par AMP sont joignables depuis l'exterieur.
# Plage de relais : 8642 (le port code en dur dans l'image) jusqu'a 8660, plus
# le numero declare au template s'il tombe en dehors. AMP fige le port publie a la
# creation de l'instance et le nom du port n'est pas toujours celui qu'attend la
# variable : plutot que de deviner, on couvre la plage. 19 processus websockify
# de quelques megaoctets, et seuls les ports reellement publies sont joignables.
CANDIDATS="8642 8643 8644 8645 8646 8647 8648 8649 8650 8651 8652 8653 8654 8655 8656 8657 8658 8659 8660"
case "$WEBPORT" in
    ''|*[!0-9]*) : ;;
    *) case " $CANDIDATS " in *" $WEBPORT "*) : ;; *) CANDIDATS="$CANDIDATS $WEBPORT" ;; esac ;;
esac
for p in $CANDIDATS; do
    pgrep -f "websockify.*$p" >/dev/null 2>&1 && continue
    websockify --web=/usr/share/novnc "$p" 127.0.0.1:5900 >"/tmp/websockify-$p.log" 2>&1 &
done
sleep 2
OUVERT=""
for p in $CANDIDATS; do
    pgrep -f "websockify.*$p" >/dev/null 2>&1 && OUVERT="$OUVERT $p"
done
log "noVNC : disponible sur$OUVERT (prends le numero de l'onglet Ports)"

log "=============================================================="
log " interface de l'outil : http://$HOST_AFFICHE:<port>/vnc.html"
log "   <port> = celui de la ligne « Interface de l'outil » dans l'onglet Ports"
log "   relais actifs dans le conteneur :$OUVERT"
log "   autre adresse a afficher (domaine, IP publique) : reglage \"Public Address\""
log " mot de passe VNC : $vncpw"
log "   origine : $origine"
log "=============================================================="


# --- 3. Documents du profil Wine partages avec le panneau --------------------
# L'outil exporte et importe par des boites de dialogue Windows qui s'ouvrent
# dans Documents. L'onglet Fichiers d'AMP ne montre que le dossier de donnees de
# l'instance : on pointe donc Documents vers data/partage, dans les deux sens.
UTILISATEUR_WINE_NOM="$(id -un 2>/dev/null || echo amp)"
DOCS_WINE="$WINEPREFIX/drive_c/users/$UTILISATEUR_WINE_NOM/Documents"
mkdir -p "$ROOT/data/partage" 2>/dev/null
if [ -L "$DOCS_WINE" ] || [ ! -e "$DOCS_WINE" ]; then
    rm -rf "$DOCS_WINE" 2>/dev/null
    mkdir -p "$(dirname "$DOCS_WINE")" 2>/dev/null
    ln -sfn "$ROOT/data/partage" "$DOCS_WINE" 2>/dev/null \
        && log "Documents de l'outil partage avec le panneau : data/partage"
else
    log "Documents de l'outil : dossier reel conserve ($DOCS_WINE)"
fi

# --- 3b. Consignes pour les joueurs -----------------------------------------
bloc_joueurs() {
    PORT_JEU="${COODSZ_GAME_PORT:-4254}"
    log "---------------------------------------------------------------"
    log "a dire aux joueurs :"
    log "  jeu        : Bannerlord 1.5.7, betas Steam sur « Aucune »"
    log "  mod Coop   : 0.1.8, exactement la meme version que le serveur"
    log "  connexion  : multijoueur, onglet Coop, connexion directe"
    log "  adresse    : $HOST_AFFICHE port $PORT_JEU"
    log "  reseau local : 192.168.1.13 port $PORT_JEU"
    log "  lanceur    : github.com/Coodsz/Coodsz-Coop-and-Friends/releases/latest"
    log "  verification : le serveur compare la liste des modules et refuse"
    log "                 toute difference — d'ou la version identique exigee"
    log "---------------------------------------------------------------"
}
bloc_joueurs

# --- 4. Sauvegardes fournies par URL ---------------------------------------
# --- 4b. Sauvegardes fournies par URL ---------------------------------------
# L'outil ne sait pas televerser : il ouvre une fenetre de choix de fichier sur
# le profil Wine. On depose donc les sauvegardes la ou cette fenetre s'ouvre,
# dans Documents. Le panneau accepte une liste separee par des points-virgules,
# chaque entree URL ou URL|sha256.
preparer_sauvegardes() {
    [ -n "${COODSZ_SAVES:-}" ] || return 0
    SAVES_WINE="$WINEPREFIX/drive_c/users/$UTILISATEUR_WINE_NOM/Documents/Mount and Blade II Bannerlord/Game Saves"
    if ! mkdir -p "$SAVES_WINE" 2>/dev/null; then
        log "sauvegardes : dossier impossible a creer ($SAVES_WINE)"
        return 0
    fi
    log "sauvegardes : depot dans ${SAVES_WINE##*/drive_c/}"
    COODSZ_SAVES="$COODSZ_SAVES" DEST_SAVES="$SAVES_WINE" python3 - <<'PYSAVES'
import hashlib, os, urllib.request
dest = os.environ["DEST_SAVES"]
brut = os.environ.get("COODSZ_SAVES", "").replace("\n", ";").replace("\r", ";")
entrees = [e.strip() for e in brut.split(";") if e.strip()]
for i, entree in enumerate(entrees, 1):
    url, _, sha = entree.partition("|")
    url, sha = url.strip(), sha.strip().lower()
    nom = os.path.basename(url.split("?")[0].rstrip("/")) or "sauvegarde-%d.sav" % i
    chemin = os.path.join(dest, nom)
    if os.path.isfile(chemin) and os.path.getsize(chemin) > 0:
        if not sha:
            print("[coodsz] sauvegarde deja presente : %s" % nom)
            continue
        if hashlib.sha256(open(chemin, "rb").read()).hexdigest() == sha:
            print("[coodsz] sauvegarde deja presente et verifiee : %s" % nom)
            continue
        print("[coodsz] %s ne correspond plus a l empreinte : retelechargement" % nom)
    try:
        print("[coodsz] telechargement : %s" % nom)
        tmp = chemin + ".part"
        urllib.request.urlretrieve(url, tmp)
        if sha:
            obtenu = hashlib.sha256(open(tmp, "rb").read()).hexdigest()
            if obtenu != sha:
                os.remove(tmp)
                print("[coodsz] empreinte incorrecte pour %s (attendue %s, obtenue %s) : fichier ecarte"
                      % (nom, sha[:12], obtenu[:12]))
                continue
        os.replace(tmp, chemin)
        print("[coodsz] sauvegarde prete : %s (%.1f Mo)" % (nom, os.path.getsize(chemin) / 1048576.0))
    except Exception as ex:
        print("[coodsz] echec du telechargement de %s : %s" % (url, ex))
PYSAVES
    NOMBRE="$(find "$SAVES_WINE" -maxdepth 1 -name '*.sav' 2>/dev/null | wc -l)"
    log "sauvegardes disponibles dans l'outil (« Parcourir ») : $NOMBRE"
}
preparer_sauvegardes

cd "$(dirname "$EXE")" || exit 1

# --- 5. Lancement du serveur Coop par le template (option) ---

preparer_sauvegardes


# --- 4c. Mods fournis par URL ------------------------------------------------
# Un mod Nexus n'est telecharge par personne ici : l'outil Coodsz ne voit que ce
# qui est deja dans Modules. On depose donc les archives aux deux endroits qui
# comptent — Modules du jeu et Modules du serveur dedie — et l'operateur les
# coche ensuite un par un dans l'outil, qui ecrit la liste du serveur.
# Entrees separees par des points-virgules, chaque entree URL ou URL|sha256.
preparer_mods() {
    [ -n "${COODSZ_MODS_ARCHIVE:-}" ] || return 0
    MODS_JEU="$ROOT/data/Modules"
    MODS_SRV="$ROOT/data/partage/coop018/engine/Modules"
    CACHE_MODS="$ROOT/data/.archives/mods"
    mkdir -p "$MODS_JEU" "$CACHE_MODS" 2>/dev/null
    log "mods : archives fournies par URL, vers $MODS_JEU (telechargement puis extraction, la console se remplit au fil de l'eau)"
    # python3 -u : sans desamorcage de tampon, la console reste muette pendant
    # tout le telechargement et l'extraction (une archive de 8 Go, c'est long).
    COODSZ_MODS_ARCHIVE="$COODSZ_MODS_ARCHIVE" MODS_JEU="$MODS_JEU" MODS_SRV="$MODS_SRV" \
        CACHE_MODS="$CACHE_MODS" python3 -u - <<'PYMODS'
import hashlib, json, os, shutil, subprocess, sys, tempfile, urllib.request, zipfile

brut = os.environ.get("COODSZ_MODS_ARCHIVE", "").replace("\n", ";").replace("\r", ";")
entrees = [e.strip() for e in brut.split(";") if e.strip()]
jeu = os.environ["MODS_JEU"]
srv = os.environ["MODS_SRV"]
cache = os.environ["CACHE_MODS"]

def log(m):
    print("[coodsz] %s" % m)

def empreinte(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()

def extraire(archive, dest):
    try:
        with zipfile.ZipFile(archive) as z:
            z.extractall(dest)
        return True
    except Exception:
        pass
    for outil in ("7z", "7za"):
        if shutil.which(outil):
            r = subprocess.run([outil, "x", "-y", "-o" + dest, archive],
                               capture_output=True, text=True)
            if r.returncode == 0:
                return True
    return False

def _utile(d):
    return [e for e in sorted(os.listdir(d))
            if e not in ("__MACOSX", "Thumbs.db") and not e.startswith(".")]

def dossiers_modules(tmp, nom_archive):
    """Rend [(chemin du module, nom du dossier)] quel que soit le rangement de
    l'archive : Modules/Nom, Enveloppe/Modules/Nom, un seul dossier, ou des
    fichiers a plat. Une archive peut porter plusieurs modules."""
    racine = tmp
    entrees = _utile(racine)
    dernier = None
    for _ in range(3):
        if len(entrees) == 1 and os.path.isdir(os.path.join(racine, entrees[0])) \
                and entrees[0].lower() != "modules":
            dernier = entrees[0]
            racine = os.path.join(racine, entrees[0])
            entrees = _utile(racine)
            continue
        break
    for e in entrees:
        if e.lower() == "modules" and os.path.isdir(os.path.join(racine, e)):
            d = os.path.join(racine, e)
            mods = [x for x in _utile(d) if os.path.isdir(os.path.join(d, x))]
            if mods:
                return [(os.path.join(d, x), x) for x in mods]
    if len(entrees) == 1 and os.path.isdir(os.path.join(racine, entrees[0])):
        return [(os.path.join(racine, entrees[0]), entrees[0])]
    return [(racine, dernier or os.path.splitext(nom_archive)[0])]

for i, entree in enumerate(entrees, 1):
    url, _, sha = entree.partition("|")
    url, sha = url.strip(), sha.strip().lower()
    nom = os.path.basename(url.split("?")[0].rstrip("/")) or "mod-%d.zip" % i
    archive = os.path.join(cache, nom)
    tampon = archive + ".pose.json"
    etat = {}
    if os.path.isfile(tampon):
        try:
            with open(tampon, encoding="utf-8") as f:
                etat = json.load(f)
        except Exception:
            etat = {}
    # Meme archive deja posee : on ne retelecharge pas, on ne reextrait pas. Les
    # 21 Go d'archives d'un serveur modde ne doivent pas etre redeplies a chaque
    # demarrage. Une empreinte differente dans le reglage force la remise en place.
    if etat.get("jeu") and etat.get("modules") and (not sha or etat.get("sha") == sha):
        log("deja en place : %s (%s)" % (nom, ", ".join(etat["modules"])))
        if os.path.isdir(srv) and not etat.get("srv"):
            for m in etat["modules"]:
                src = os.path.join(jeu, m)
                if not os.path.isdir(src):
                    continue
                dst = os.path.join(srv, m)
                if os.path.isdir(dst):
                    shutil.rmtree(dst)
                shutil.copytree(src, dst)
                log("copie cote serveur : %s" % dst)
            etat["srv"] = True
            with open(tampon, "w", encoding="utf-8") as f:
                json.dump(etat, f)
        continue

    if not (os.path.isfile(archive) and os.path.getsize(archive) > 0
            and (not sha or empreinte(archive) == sha)):
        try:
            log("telechargement : %s" % nom)
            partiel = archive + ".part"
            urllib.request.urlretrieve(url, partiel)
            if sha and empreinte(partiel) != sha:
                os.remove(partiel)
                log("empreinte incorrecte pour %s : archive ecartee" % nom)
                continue
            os.replace(partiel, archive)
        except Exception as ex:
            log("echec du telechargement de %s : %s" % (nom, ex))
            continue
    else:
        log("archive deja en cache : %s" % nom)

    tmp = tempfile.mkdtemp(prefix="mods-", dir=cache)
    if not extraire(archive, tmp):
        log("extraction impossible pour %s" % nom)
        shutil.rmtree(tmp, ignore_errors=True)
        continue
    if not any(f for _, _, fs in os.walk(tmp) for f in fs):
        log("archive vide, rien a poser : %s" % nom)
        shutil.rmtree(tmp, ignore_errors=True)
        continue
    modules = dossiers_modules(tmp, nom)
    if len(modules) > 1:
        log("%s contient %d modules : %s" % (nom, len(modules), ", ".join(m[1] for m in modules)))
    serveur_pret = os.path.isdir(srv)
    if not serveur_pret:
        log("cote serveur : %s absent (Prepare server pas encore fait) — mod pose dans le jeu seulement" % srv)
    for source, nom_module in modules:
        for etiquette, cible in ([("jeu", jeu), ("serveur", srv)] if serveur_pret else [("jeu", jeu)]):
            os.makedirs(cible, exist_ok=True)
            dest = os.path.join(cible, nom_module)
            if os.path.isdir(dest):
                shutil.rmtree(dest)
            shutil.copytree(source, dest)
            log("pose cote %s : %s" % (etiquette, dest))
    shutil.rmtree(tmp, ignore_errors=True)
    with open(tampon, "w", encoding="utf-8") as f:
        json.dump({"sha": sha, "modules": [m[1] for m in modules],
                   "jeu": True, "srv": serveur_pret}, f)
log("mods en place : l'outil les voit dans sa page Mods, a cocher un par un")
PYMODS
}
preparer_mods

# --- 4e. Le jeu sous son vrai nom -------------------------------------------
# Le selecteur de dossier de l'outil exige un dossier NOMME « Mount & Blade II
# Bannerlord » : c'est ainsi que Steam l'installe. steamcmd, lui, ecrit dans
# data/ (force_install_dir). On pose donc un lien portant le nom attendu, sinon
# l'outil refuse le dossier et le serveur ne peut pas etre configure.
if [ -d "$ROOT/data/bin/Win64_Shipping_Client" ]; then
    ln -sfn "$ROOT/data" "$ROOT/Mount & Blade II Bannerlord" 2>/dev/null \
        && log "jeu pointe par : Z:\\amp\\$(basename "$ROOT")\\Mount & Blade II Bannerlord" \
        || log "lien du dossier de jeu non cree (droits) — utilise Z:\\amp\\$(basename "$ROOT")\\data"
fi

# --- 5. Lancement de l'outil -----------------------------------------------
EXE="$(find "$ROOT/app" -maxdepth 4 -name 'Coodsz Coop Client Launcher.exe' -printf '%T@\t%p\n' 2>/dev/null | sort -rn | head -1 | cut -f2-)"
if [ -z "$EXE" ]; then
    log "outil absent de $ROOT/app : lance une mise a jour (Update) avant de demarrer"
    exit 1
fi
log "lancement de $EXE"

traiter_signal() {
    log "arret demande : fermeture de l'outil"
    pkill -f 'Coop Client Launcher' 2>/dev/null
    sleep 2
    exit 0
}
trap traiter_signal TERM INT

cd "$(dirname "$EXE")" || exit 1
wine "$EXE" &
TOOL_PID=$!
wait "$TOOL_PID"
log "l'outil s'est ferme (code $?) — l'instance reste en marche jusqu'a Stop"

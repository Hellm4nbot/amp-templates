#!/bin/bash
# Lance l'outil Coodsz TAOM dans l'ecran virtuel monte par l'image coodsz-amp:amp3.
# Template : bannerlord-taom-vnc (Bannerlord TAOM, interface graphique par noVNC).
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
TRACE="${ROOT:-/amp/bannerlordtaomvnc}/coodsz-template.log"
if [ -d "${ROOT:-/amp/bannerlordtaomvnc}" ]; then
    printf '=== %s demarrage de l instance ===\n' "$(date '+%Y-%m-%d %H:%M:%S')" > "$TRACE" 2>/dev/null || TRACE=""
fi
log() {
    echo "[coodsz] $*"
    [ -n "${TRACE:-}" ] && printf '%s %s\n' "$(date '+%H:%M:%S')" "$*" >> "$TRACE" 2>/dev/null
    return 0
}

EXE="$(find "$ROOT/app" -maxdepth 4 -name 'Coodsz TAOM Server Tool.exe' -printf '%T@\t%p\n' 2>/dev/null | sort -rn | head -1 | cut -f2-)"
# Plusieurs copies peuvent coexister : celle posee par la mise a jour du template
# et celle que l'outil ecrit quand il se met a jour lui-meme depuis son interface.
# On lance la plus recente, sinon une mise a jour faite dans l'outil serait
# silencieusement ignoree au demarrage suivant — l'ancienne version reviendrait.
NB_EXE="$(find "$ROOT/app" -maxdepth 4 -name 'Coodsz TAOM Server Tool.exe' 2>/dev/null | wc -l)"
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
for p in 8643 8644 8645 8646 8647 8648; do
    pgrep -f "websockify.*$p" >/dev/null 2>&1 && continue
    websockify --web=/usr/share/novnc "$p" 127.0.0.1:5900 >"/tmp/websockify-$p.log" 2>&1 &
done
sleep 2
OUVERT=""
for p in 8642 8643 8644 8645 8646 8647 8648; do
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

# --- 2d. Consignes pour les joueurs ----------------------------------------
# Les numeros sont lus sur le disque, pas recopies a la main : le jour ou le
# pack change de version, la console suit. Un joueur qui n'a pas exactement les
# memes versions est refuse a la connexion, donc autant les afficher ensemble.
version_module() {
    # version_module <chemin du SubModule.xml> : renvoie la valeur de <Version>
    python3 - "$1" <<'PYV' 2>/dev/null
import re, sys
try:
    t = open(sys.argv[1], encoding='utf-8-sig', errors='replace').read()
except OSError:
    sys.exit()
m = re.search(r'<Version\s+value="([^"]+)"', t)
if m:
    print(m.group(1).lstrip('vV'))
PYV
}

if [ -f "$ROOT/data/bin/Win64_Shipping_Client/Bannerlord.exe" ]; then
    V_TAOM="$(version_module "$ROOT/data/Modules/TAOM/SubModule.xml")"
    V_COOP="$(version_module "$ROOT/data/Modules/Coop/SubModule.xml")"
    V_DEP="$(version_module "$ROOT/data/Modules/TAOM.Dependencies/SubModule.xml")"
    V_ARM="$(version_module "$ROOT/data/Modules/LOTRLOME_Armory/SubModule.xml")"
    MOTDEPASSE="$(
        python3 - "$ROOT/data/partage/Mount and Blade II Bannerlord/CoopData/DedicatedServer/server-config.json" <<'PYJ' 2>/dev/null
import json, sys
try:
    d = json.load(open(sys.argv[1], encoding='utf-8-sig'))
except Exception:
    sys.exit()
for k in ("password", "Password", "serverPassword"):
    v = d.get(k) if isinstance(d, dict) else None
    if v:
        print(v)
        break
PYJ
    )"
    log "------------------ consignes pour les joueurs ------------------"
    log " connexion directe : $HOST_AFFICHE:${COODSZ_GAME_PORT:-4240} en UDP"
    if [ -n "${MOTDEPASSE:-}" ]; then
        log " mot de passe du serveur : $MOTDEPASSE"
    else
        log " sans mot de passe"
    fi
    log " les trois versions doivent etre identiques chez tout le monde :"
    log "   Bannerlord 1.5.7 (version Steam par defaut)"
    log "   TAOM ${V_TAOM:-?} (Armory ${V_ARM:-?}, dependances ${V_DEP:-?})"
    log "   Coop ${V_COOP:-0.1.8}"
    log " a verifier avant de rejoindre :"
    log "   Bannerlord 1.5.7, onglet Betas de Steam sur « Aucune »"
    log "   avoir lance le jeu sans mod jusqu'a la carte de campagne une premiere fois"
    log " installation : supprimer les anciens dossiers TAOM, TAOM.Dependencies,"
    log "   TAOM_Map, LOTRLOME_Armory et DualWield, puis installer la ${V_TAOM:-2.0.42}"
    log " DLL bloquees par Windows : dans Modules, ouvrir powershell et lancer"
    log "   gci -Recurse | Unblock-File"
    log " ordre de chargement : TAOM.Dependencies, Harmony, ButterLib, UIExtenderEx, MCM,"
    log "   Native, SandboxCore, Sandbox, StoryMode, CustomBattle, Birth and Aging,"
    log "   LOTRLOME_Armory, DualWield, TAOM_Map, TAOM, puis Coop et CoopCompat"
    log "   decocher War Sails (NavalDLC) : TAOM ne demarre pas s'il est actif"
    log " shaders, si vous avez deja joue a TAOM, supprimer le dossier"
    log "   C:\\ProgramData\\Mount and Blade II Bannerlord\\Shaders\\TerrainShaders\\TAOM_Map"
    log " premier lancement : de 10 minutes a 2 heures, c'est la compilation des shaders"
    log " la liste de mods se partage depuis l'outil : Mods > Plus > Partager la liste"
    log " Linux / Steam Deck : guide dedie, Proton-GE obligatoire"
    # Les liens sont ceux que le template utilise lui-meme pour installer : le
    # joueur telecharge donc exactement les fichiers du serveur, sans chasse au
    # bon zip. Un champ vide retombe sur le lien public de la release.
    url_archive() { printf '%s' "${1%%|*}" ; }
    U_TAOM="$(url_archive "${COODSZ_TAOM_ARCHIVE:-}")"
    U_COOP="$(url_archive "${COODSZ_COOPCLIENT_ARCHIVE:-}")"
    log " telechargements, les memes fichiers que ceux du serveur :"
    [ -n "$U_TAOM" ] && log "   TAOM ${V_TAOM:-2.0.42} : $U_TAOM"
    [ -z "$U_TAOM" ] && log "   TAOM ${V_TAOM:-2.0.42} : via le TAOM Launcher ou ModDB"
    [ -n "$U_COOP" ] && log "   Coop ${V_COOP:-0.1.8} : $U_COOP"
    [ -z "$U_COOP" ] && log "   Coop ${V_COOP:-0.1.8} : github.com/Bannerlord-Coop-Team/BannerlordCoop/releases"
    log "   outil Coodsz, hote et joueurs : github.com/Coodsz/Coodsz-TAOM/releases/latest"
    log "---------------------------------------------------------------"
fi

# --- 3. Registre : substitutions de polices et rendu WPF sans GPU ---
for paire in "Segoe UI:Liberation Sans" "Arial:Liberation Sans" "Calibri:Liberation Sans" "Tahoma:Liberation Sans" "Times New Roman:Liberation Serif" "Courier New:Liberation Mono"; do
    nom=${paire%%:*}
    remp=${paire#*:}
    wine reg add "HKCU\\Software\\Wine\\Fonts\\Replacements" /v "$nom" /d "$remp" /f >/dev/null 2>&1
done
wine reg add "HKCU\\Software\\Microsoft\\Avalon.Graphics" /v DisableHWAcceleration \
    /t REG_DWORD /d 1 /f >/dev/null 2>&1

# --- 3b. Dossier serveur prerempli dans host.json ---
# L'outil garde ses reglages dans %LOCALAPPDATA%\Coodsz\Coop\host.json, et le
# chemin du serveur dedie est la cle ServerExecutable (bouton « Set server
# folder »). Le preremplir evite la boite de dialogue de fichiers sous Wine, qui
# est penible en VNC. Rien n'est touche si l'operateur a deja choisi un chemin
# valide, ni si le fichier n'existe pas encore (l'outil le cree a son premier
# lancement : le preremplissage prend effet au demarrage suivant).
SERVER_EXE="$ROOT/server/DedicatedServer/BannerlordCoopServer.exe"
UTILISATEUR_WINE_NOM="$(id -un 2>/dev/null || echo amp)"

# --- 3a-bis. Documents partages avec le panneau ------------------------------
# L'outil exporte et importe par des boites de dialogue Windows qui s'ouvrent
# dans Documents. Or l'onglet Fichiers d'AMP ne montre que le dossier de donnees
# de l'instance : ce qui est ecrit dans le profil Wine est hors de portee. On
# pointe donc Documents vers data/partage, visible dans le panneau — ce que
# l'outil exporte (liste de mods, sauvegardes) y apparait, et ce qu'on y depose
# se retrouve dans ses dialogues.
# --- 3a-ter. Lecteur Y: sur le dossier de jeu --------------------------------
# L'outil place ses donnees d'hote a une adresse qu'il fabrique lui-meme :
# Z:\TAOM-Coop-Host\Data-v0325\Game Saves (noms verifies dans le binaire :
# TAOM-Coop-Host, Data-v0325, Server-v0325-Coop-v016-r2). Avec le jeu sur Z:,
# cela tombe a la racine du conteneur, ou l'instance n'a pas le droit d'ecrire —
# d'ou « Acces refuse au chemin Z:\TAOM-Coop-Host\\Data-v0325\Game Saves ».
# On expose donc le dossier de donnees comme lecteur Y: : l'outil ecrit alors
# dans l'instance, la ou c'est permis et la ou cela survit aux redemarrages.
mkdir -p "$WINEPREFIX/dosdevices" 2>/dev/null
ln -sfn "$ROOT/data" "$WINEPREFIX/dosdevices/y:" 2>/dev/null
mkdir -p "$ROOT/data/TAOM-Coop-Host/Data-v0325/Game Saves" 2>/dev/null

# Le serveur Coop annonce aux clients le port ecrit dans son server-config.json,
# et son defaut est 4200 — alors qu'AMP publie un autre numero. Le client frappe
# donc la bonne porte, se voit repondre « va voir sur 4200 », et reste bloque sur
# « Contacting the server... ». On aligne le fichier sur le port reellement publie.
CFG_SRV="$ROOT/data/TAOM-Coop-Host/Data-v0325/server-config.json"
if [ -f "$CFG_SRV" ]; then
    python3 - "$CFG_SRV" "${COODSZ_GAME_PORT:-4240}" <<'PYP' 2>/dev/null
import re, sys
chemin, port = sys.argv[1], sys.argv[2]
t = open(chemin, encoding='utf-8-sig').read()
avant = t
t = re.sub(r'^\s*"port"\s*:\s*[0-9]+\s*,?\s*$\n?', '', t, flags=re.M)
i = t.index('{')
t = t[:i+1] + '\n  "port": %s,' % port + t[i+1:]
if t != avant:
    open(chemin, 'w', encoding='utf-8').write(t)
    print('ok')
PYP
    log "port annonce par le serveur aligne sur $COODSZ_GAME_PORT"
fi
log "lecteur Y: expose sur le dossier de jeu (donnees d'hote de l'outil)"
# L'outil vise Z:\TAOM-Coop-Host\\Data-v0325, donc la racine du conteneur : on
# signale l'etat au lieu de laisser l'operateur decouvrir un « Acces refuse ».
if [ -w "/TAOM-Coop-Host/Data-v0325/Game Saves" ]; then
    log "donnees d'hote de l'outil : /TAOM-Coop-Host accessible en ecriture"
else
    log "ATTENTION : /TAOM-Coop-Host non accessible en ecriture."
    log "   « Nommer la copie serveur » echouera. A corriger dans l'image (dossier"
    log "   a creer en 777) : voir la note du template."
fi

# Les donnees d'hote vivent a la racine du conteneur, donc hors de l'onglet
# Fichiers d'AMP qui ne montre que le dossier de donnees. On en tient une copie
# dans data/partage : l'operateur peut ainsi lire et recuperer ces fichiers
# depuis le panneau, sans droit particulier.
(
    while :; do
        if [ -d /TAOM-Coop-Host ]; then
            mkdir -p "$ROOT/data/partage/Donnees-hote-outil" 2>/dev/null
            cp -au /TAOM-Coop-Host/. "$ROOT/data/partage/Donnees-hote-outil/" 2>/dev/null
        fi
        sleep 60
    done
) &
log "copie des donnees d'hote dans data/partage/Donnees-hote-outil (onglet Fichiers)"

PARTAGE="$ROOT/data/partage"
DOCS_WINE="$WINEPREFIX/drive_c/users/$UTILISATEUR_WINE_NOM/Documents"
mkdir -p "$PARTAGE" 2>/dev/null
if [ -d "$DOCS_WINE" ] && [ ! -L "$DOCS_WINE" ]; then
    # Deja un vrai dossier (profil existant) : on en reprend le contenu avant de
    # le remplacer par le lien, sinon les fichiers deja exportes disparaitraient.
    cp -a "$DOCS_WINE/." "$PARTAGE/" 2>/dev/null
    rm -rf "$DOCS_WINE"
fi
if [ ! -L "$DOCS_WINE" ]; then
    ln -sfn "$PARTAGE" "$DOCS_WINE" 2>/dev/null \
        && log "Documents de l'outil partage avec le panneau : data/partage"
fi

# Le nouvel outil range ses donnees sous %LOCALAPPDATA%\Coodsz\TAOM (mesure sur
# l'exe 1.2.24 : Coodsz/TAOM/Server et Coodsz/TAOM/payload). On prend le host.json
# existant s'il y en a un, sinon l'emplacement attendu du TAOM : un prefixe neuf
# n'en a aucun, et c'est justement le cas ou il faut le pre-remplir.
HOST_JSON="$WINEPREFIX/drive_c/users/$UTILISATEUR_WINE_NOM/AppData/Local/Coodsz/TAOM/host.json"
HOST_JSON_EXISTANT="$(find "$WINEPREFIX/drive_c/users/$UTILISATEUR_WINE_NOM/AppData/Local/Coodsz" -maxdepth 2 -name 'host.json' 2>/dev/null | head -1)"
[ -n "$HOST_JSON_EXISTANT" ] && HOST_JSON="$HOST_JSON_EXISTANT"
# Les modules vivent a deux endroits selon l'age de l'installation : Modules/ a la
# racine du serveur (copie d'origine, souvent vide) et engine/Modules (la ou
# l'outil range les modules qu'il gere). Ne regarder que le premier fait croire a
# tort que le module Sandbox manque.
MODULES="$ROOT/server/DedicatedServer/Modules"
MODULES_ENGINE="$ROOT/server/DedicatedServer/engine/Modules"

# 3b-0. Premiere instance, prefixe neuf : l'outil n'a pas encore ecrit host.json.
# Sans ce squelette, il s'ouvre avec un dossier serveur vide (erreur rouge
# « DedicatedServer.exe missing »), ses propres ports (4200/7210) et notre
# alignement n'a rien a corriger. On ecrit donc l'ossature AVANT de le lancer :
# il la relit, la complete, et garde les valeurs du panneau.
if [ -f "$SERVER_EXE" ] && [ ! -f "$HOST_JSON" ] && command -v python3 >/dev/null 2>&1; then
    mkdir -p "$(dirname "$HOST_JSON")" 2>/dev/null
    ZWIN="Z:$(printf '%s' "$SERVER_EXE" | tr '/' '\\')"
    python3 - "$HOST_JSON" "$ZWIN" "${COODSZ_GAME_PORT:-4240}" "${COODSZ_ENGINE_PORT:-7248}" <<'PYSEED'
import json
import sys

chemin, exe, jeu, moteur = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
profil = {
    "Name": "Default",
    "SaveName": "",
    "NewCampaign": False,
    "EnginePort": int(moteur),
    "CoopPort": int(jeu),
    "Region": "EU",
    "SteamLobbyName": "",
    "ServerAddress": "",
    "CampaignMap": "Vanilla",
    "Password": None,
    "AutosaveMinutes": 5,
    "McmFolder": "",
    "PlayersOwnSettings": [],
    "Locked": False,
    "ModuleOrder": ["Native", "DedicatedServer.Windows", "SandBoxCore", "SandBox", "Coop"],
    "DisabledModules": [],
    "Rbm": None,
    "RestartOnCrash": False,
}
squelette = {
    "GamePath": "",
    "ServerExecutable": exe,
    "AccessMode": "Banlist",
    "ActiveProfile": "Default",
    "AcceptedEulaSha256": "",
    "OpenRouterPort": True,
    "SteamLobbyAutoOn": False,
    "StreamerMode": False,
    "AutoRestartSaved": False,
    "Broadcasts": [],
    "FavouriteCheats": [],
    "RecentCommands": [],
    "Profiles": [profil],
}
try:
    with open(chemin, "w", encoding="utf-8", newline="\r\n") as f:
        json.dump(squelette, f, indent=2, ensure_ascii=False)
    print("[coodsz] host.json absent : squelette ecrit (dossier serveur, ports %s/%s)" % (jeu, moteur))
except Exception as e:
    print("[coodsz] impossible d ecrire host.json : %s" % e)
PYSEED
fi
if [ -f "$SERVER_EXE" ] && [ -f "$HOST_JSON" ] && command -v python3 >/dev/null 2>&1; then
    ZWIN="Z:$(printf '%s' "$SERVER_EXE" | tr '/' '\\\\')"
    python3 - "$HOST_JSON" "$ZWIN" "$MODULES" "$MODULES_ENGINE" <<'PYSQL'
import json, os, sys
chemin, exe, modules, modules_engine = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]

try:
    d = json.load(open(chemin))
except Exception as e:
    print("[coodsz] host.json illisible (%s) : laisse tel quel" % e)
    raise SystemExit(0)

modifie = False

# 1. Dossier serveur : « Set server folder », evite la boite de dialogue sous Wine.
actuel = d.get("ServerExecutable") or ""
# Z: est la racine du conteneur : un chemin deja renseigne se verifie sur place.
if actuel and os.path.exists(actuel.replace("Z:", "", 1).replace("\\", "/")):
    print("[coodsz] dossier serveur deja renseigne : %s" % actuel)
else:
    d["ServerExecutable"] = exe
    modifie = True
    print("[coodsz] dossier serveur prerempli dans host.json : %s" % exe)

# 2. Carte de campagne : sans elle, « Demarrer le serveur » refuse de partir.
# Le module Sandbox fournit la carte Vanilla ; on ne remplit que les profils qui
# n'ont rien choisi, un choix explicite de l'operateur n'est jamais ecrase.
def dossier_module(nom, bases):
    """Trouve un module sans tenir compte de la casse : TaleWorlds ecrit SandBox
    (majuscule au B) alors que l'outil affiche Sandbox, et Linux distingue."""
    for base in bases:
        try:
            entrees = os.listdir(base)
        except Exception:
            continue
        for e in entrees:
            if e.lower() == nom.lower() and os.path.isdir(os.path.join(base, e)):
                return os.path.join(base, e)
    return None

carte_ok = dossier_module("sandbox", (modules, modules_engine)) is not None
remplis = []
for profil in d.get("Profiles") or []:
    if not (profil.get("CampaignMap") or "").strip():
        if carte_ok:
            profil["CampaignMap"] = "Vanilla"
            remplis.append(profil.get("Name") or "?")
if remplis:
    modifie = True
    print("[coodsz] carte de campagne reglee sur Vanilla : %s" % ", ".join(remplis))
elif not carte_ok:
    print("[coodsz] module Sandbox introuvable (Modules et engine/Modules) : carte non reglee")

if modifie:
    tmp = chemin + ".tmp"
    json.dump(d, open(tmp, "w"), indent=2)
    os.replace(tmp, chemin)
PYSQL
fi

# --- 3c. Diagnostic du dossier serveur ---
# Un serveur qui demarre puis sort avec le code 0 ne dit rien dans la console de
# l'outil : on imprime donc ici, a chaque demarrage, ce sans quoi il ne peut pas
# tourner. Trois lignes courtes, lisibles dans la console AMP.
DS="$ROOT/server/DedicatedServer"
if [ -d "$DS" ]; then
    api="absent"
    [ -n "$(find "$DS" -maxdepth 3 -name 'steam_api64.dll' 2>/dev/null | head -1)" ] && api="present"
    nb_mods=$(find "$DS/Modules" "$DS/engine/Modules" -maxdepth 3 -name 'SubModule.xml' 2>/dev/null | wc -l)
    noms_mods="$(find "$DS/Modules" "$DS/engine/Modules" -maxdepth 3 -name 'SubModule.xml' 2>/dev/null | sed 's#/[^/]*$##; s#.*/##' | sort -u | tr '\n' ' ')"
    log "verif : steam_api64.dll $api, $nb_mods modules, exe $([ -f "$DS/BannerlordCoopServer.exe" ] && echo present || echo ABSENT)"
    [ -n "$noms_mods" ] && log "verif : modules presents : $noms_mods"
    # Le runtime .NET utile est celui que le serveur embarque : engine/dotnet/dotnet.exe.
    # Interroger « dotnet » tout court ne prouve rien (absent du prefixe).
    if [ -f "$DS/engine/dotnet/dotnet.exe" ] && command -v wine >/dev/null 2>&1; then
        dv="$(WINEPREFIX="$WINEPREFIX" wine "$DS/engine/dotnet/dotnet.exe" --list-runtimes 2>/dev/null | tr -d '\r' | grep -oE 'Microsoft\.NETCore\.App [0-9.]+' | sort -u | tr '\n' ' ')"
        log "verif : runtime .NET embarque : ${dv:-aucun}"
    else
        log "verif : runtime .NET embarque absent (engine/dotnet/dotnet.exe)"
    fi
    dernier="$(find "$DS" "$WINEPREFIX/drive_c/users" -name '*.log' -newermt '-2 days' 2>/dev/null | head -3 | tr '\n' ' ')"
    [ -n "$dernier" ] && log "verif : journaux recents : $dernier"
fi
# 3d. Versions et ports reellement utilises. Sans ce garde-fou, une mise a jour de
# l'atelier change le socle en silence : le jour ou Coop passera en 1.5.7, le script
# de Coodsz lancera un moteur et des modules d'une autre version sans que personne
# ne l'ait decide.
REL_INFO="$ROOT/server/DedicatedServer/release-info.txt"
if [ -f "$REL_INFO" ]; then
    VERSION_PAQUET="$(tr -d '\r' < "$REL_INFO" | grep -E '^(Built|Paired Coop|Game version):' | tr '\n' ' ')"
    log "version du paquet Coop : ${VERSION_PAQUET:-illisible}"
    # Le paquet d'atelier identifie le Coop par un commit, pas par « 0.1.7 » : la
    # comparaison precedente annoncait donc un ecart a chaque demarrage, y compris
    # sur le paquet officiel. On nomme le build, et on n'alerte que si le jeu
    # n'est pas la version attendue.
    COOP_LIGNE="$(tr -d '\r' < "$REL_INFO" | sed -n 's/^Paired Coop:[[:space:]]*//p' | head -1)"
    JEU_LIGNE="$(tr -d '\r' < "$REL_INFO" | sed -n 's/^Game version:[[:space:]]*//p' | head -1)"
    COOP_SHA="$(printf '%s' "$COOP_LIGNE" | sed -n 's/.*commit[[:space:]]\{1,\}\([0-9a-f]\{7,\}\).*/\1/p')"
    JEU_NORM="$(printf '%s' "$JEU_LIGNE" | sed 's/^.*: Bannerlord[[:space:]]*//; s/^[[:space:]]*[vV]//; s/[[:space:]]*$//')"
    if [ -n "$COOP_SHA" ]; then
        log "build Coop du paquet : commit $(printf '%s' "$COOP_SHA" | cut -c1-8)"
    fi
    if [ -n "$JEU_NORM" ] && [ "$JEU_NORM" != "1.5.7" ]; then
        log "ATTENTION : paquet construit pour le jeu ${JEU_NORM}, la version validee est 1.5.7"
        log "  les sauvegardes et les modules d'une autre version peuvent ne pas correspondre."
    fi
fi
CFG_SERVEUR="$WINEPREFIX/drive_c/users/$(printf '%s' "$HOST_JSON" | sed 's#.*/drive_c/users/\([^/]*\)/.*#\1#')/Documents/Mount and Blade II Bannerlord/CoopData/DedicatedServer/server-config.json"

# --- 3e. Ports : aligner l'outil et le serveur sur ce que le panneau publie ---
# AMP 3 publie les ports en 1:1 : le numero du panneau doit etre celui que le
# serveur ecoute. L'outil garde les siens dans host.json (profil actif) et le
# serveur dans server-config.json. Sans cet alignement, un serveur qui affiche
# SERVING reste injoignable parce qu'il ecoute a cote de la publication. On ecrit
# AVANT de lancer l'outil : il relit host.json a son demarrage et ecraserait
# sinon nos valeurs.
PANNEAU_JEU="${COODSZ_GAME_PORT:-}"
PANNEAU_JEU2="${COODSZ_GAME_PORT2:-}"
PANNEAU_MOTEUR="${COODSZ_ENGINE_PORT:-}"
if [ -n "$PANNEAU_JEU" ] || [ -n "$PANNEAU_MOTEUR" ]; then
    python3 - "$HOST_JSON" "$CFG_SERVEUR" "$PANNEAU_JEU" "$PANNEAU_MOTEUR" <<'PYA'
import json
import os
import re
import shutil
import sys
import time

hote_p, conf_p, jeu, moteur = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
horo = time.strftime("%Y%m%d-%H%M")


def sans_commentaires(texte):
    sortie, i, chaine, echappe = [], 0, False, False
    while i < len(texte):
        c = texte[i]
        if chaine:
            sortie.append(c)
            if echappe:
                echappe = False
            elif c == "\\":
                echappe = True
            elif c == '"':
                chaine = False
        elif c == '"':
            chaine = True
            sortie.append(c)
        elif c in "/" and i + 1 < len(texte) and texte[i + 1] == "/":
            while i < len(texte) and texte[i] != "\n":
                i += 1
            continue
        else:
            sortie.append(c)
        i += 1
    return "".join(sortie)


def charge(p):
    try:
        return json.load(open(p, encoding="utf-8-sig"))
    except Exception:
        try:
            t = sans_commentaires(open(p, encoding="utf-8-sig").read())
            t = re.sub(r",\s*([}\]])", r"\1", t)
            return json.loads(t)
        except Exception:
            return None


def ecrit(p, d):
    shutil.copy2(p, "%s.ports-%s.bak" % (p, horo))
    with open(p, "w", encoding="utf-8", newline="\r\n") as f:
        json.dump(d, f, indent=2, ensure_ascii=False)


hote = charge(hote_p)
if isinstance(hote, dict):
    nom = hote.get("ActiveProfile") or ""
    profil = next((x for x in (hote.get("Profiles") or []) if x.get("Name") == nom), None)
    if profil is None:
        print("[coodsz] host.json : profil actif introuvable, ports non alignes")
    else:
        avant = (profil.get("CoopPort"), profil.get("EnginePort"))
        neuf = False
        if jeu and str(profil.get("CoopPort")) != str(jeu):
            profil["CoopPort"] = int(jeu)
            neuf = True
        if moteur and str(profil.get("EnginePort")) != str(moteur):
            profil["EnginePort"] = int(moteur)
            neuf = True
        if neuf:
            ecrit(hote_p, hote)
            print("[coodsz] ports de l'outil alignes sur le panneau : jeu %s -> %s, moteur %s -> %s"
                  % (avant[0], profil.get("CoopPort"), avant[1], profil.get("EnginePort")))
        else:
            print("[coodsz] ports de l'outil deja conformes : jeu %s, moteur %s"
                  % (profil.get("CoopPort"), profil.get("EnginePort")))
else:
    print("[coodsz] host.json illisible : l'outil gardera ses propres ports")

conf = charge(conf_p)
if isinstance(conf, dict) and jeu and str(conf.get("port")) != str(jeu):
    ancien = conf.get("port")
    conf["port"] = int(jeu)
    ecrit(conf_p, conf)
    print("[coodsz] port du serveur aligne : %s -> %s (server-config.json)" % (ancien, jeu))
elif not isinstance(conf, dict) and jeu:
    # Premier demarrage : le mod creerait ce fichier avec le port 4200 par defaut,
    # alors que le panneau publie autre chose, et le serveur serait injoignable
    # jusqu au demarrage suivant. On le cree donc avec le bon port.
    try:
        os.makedirs(os.path.dirname(conf_p), exist_ok=True)
        with open(conf_p, "w", encoding="utf-8") as f:
            f.write("{\n"
                    "  // Ecrit par le template AMP : le serveur doit ecouter le port que le\n"
                    "  // panneau publie (AMP 3 publie les ports en 1:1). Le mod complete ce\n"
                    "  // fichier au premier demarrage et le garde ensuite.\n"
                    '  "saveName": %s,\n'
                    '  "autosaveMinutes": 5,\n'
                    '  "password": "",\n'
                    '  "port": %s,\n'
                    '  "logFile": true,\n'
                    '  "steam": false,\n'
                    "}\n" % (json.dumps(os.environ.get("COODSZ_SAVE_NAME", "") or "saveauto1"), jeu))
        print("[coodsz] server-config.json absent : cree avec le port %s" % jeu)
    except Exception as e:
        print("[coodsz] impossible de creer server-config.json : %s" % e)
PYA
    if [ -n "$PANNEAU_JEU2" ] && [ -n "$PANNEAU_JEU" ] && [ "$PANNEAU_JEU2" != "$((PANNEAU_JEU + 1))" ]; then
        log "ATTENTION : le deuxieme port publie est $PANNEAU_JEU2, le serveur utilisera $((PANNEAU_JEU + 1))."
        log "  corriger l'onglet Ports : le second port doit valoir le premier + 1."
    fi
    if [ -z "$PANNEAU_JEU2" ]; then
        log "ATTENTION : aucun second port publie : la moitie des connexions echouera."
        log "  recreer l'instance (ou rafraichir sa definition) pour publier $((PANNEAU_JEU + 1))."
    fi
fi
python3 - "$HOST_JSON" "$CFG_SERVEUR" <<'PYV'
import json, re, sys


def sans_commentaires(texte):
    """Retire les commentaires // et /* */ sans toucher a l'interieur des chaines."""
    sortie = []
    i = 0
    dans_chaine = False
    echappe = False
    while i < len(texte):
        c = texte[i]
        if dans_chaine:
            sortie.append(c)
            if echappe:
                echappe = False
            elif c == "\\":
                echappe = True
            elif c == '"':
                dans_chaine = False
            i += 1
            continue
        if c == '"':
            dans_chaine = True
            sortie.append(c)
            i += 1
            continue
        if c == "/" and i + 1 < len(texte) and texte[i + 1] == "/":
            while i < len(texte) and texte[i] not in "\r\n":
                i += 1
            continue
        if c == "/" and i + 1 < len(texte) and texte[i + 1] == "*":
            i += 2
            while i + 1 < len(texte) and not (texte[i] == "*" and texte[i + 1] == "/"):
                i += 1
            i += 2
            continue
        sortie.append(c)
        i += 1
    return "".join(sortie)


def charge(chemin):
    try:
        texte = open(chemin, encoding="utf-8-sig").read()
    except Exception:
        return None
    try:
        return json.loads(texte)
    except Exception:
        texte = sans_commentaires(texte)
        texte = re.sub(r",\s*([}\]])", r"\1", texte)
        try:
            return json.loads(texte)
        except Exception:
            return None


hote = charge(sys.argv[1]) or {}
conf = charge(sys.argv[2]) or {}
nom = hote.get("ActiveProfile") or ""
profil = next((x for x in (hote.get("Profiles") or []) if x.get("Name") == nom), {})
print("[coodsz] ports de l'outil : jeu=%s moteur=%s" % (
    profil.get("CoopPort") or "?", profil.get("EnginePort") or "?"))
if conf:
    print("[coodsz] ports du serveur : jeu=%s monde=%s (server-config.json)" % (
        conf.get("port", "?"), conf.get("saveName", "?")))
else:
    print("[coodsz] server-config.json absent ou illisible")
PYV

log "lancement de $EXE"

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
# Pourquoi ce detour : le bouton « Demarrer le serveur » de l'outil lance
# ServerExecutable avec des arguments PowerShell. Or PowerShell 7 sous Wine exige
# une console : sans pty, ConsoleHost leve une NullReferenceException et le
# process sort en code 0 en 55 ms, sans rien faire (mesure). L'outil redirigeant
# les flux, son bouton ne peut pas fonctionner ici. On lance donc le serveur
# nous-memes, avec un pty, tout en laissant l'outil comme interface.
# Active par defaut : c'est le seul moyen d'avoir un serveur qui tourne, le
# bouton de l'outil ne pouvant pas aboutir sous Wine.
# Seules deux choses l'empechent, et elles sont explicites : la valeur « 0 » ou le
# fichier disable-server-autostart. Toute autre valeur laisse le serveur demarrer,
# y compris « False » — un AMP qui a la definition en cache passe la case decochee
# sous cette forme, et la prendre pour un arret rendait la correction inoperante.
case "${COODSZ_SERVER_AUTOSTART:-1}" in
    0) AUTOSTART=0 ;;
    *) AUTOSTART=1 ;;
esac
if [ -f "$ROOT/disable-server-autostart" ]; then
    AUTOSTART=0
    log "serveur non lance : fichier disable-server-autostart present"
fi

if [ "$AUTOSTART" != "1" ]; then
    log "autostart desactive : l'outil seul est lance"
    exec wine "$EXE"
fi
log "autostart actif : le serveur Coop sera lance par le template"

# 5a. PowerShell 7 dans le prefixe (une seule fois, ~110 Mo)
PWSH_DIR="$WINEPREFIX/drive_c/pwsh"
PWSH_WIN='C:\pwsh\pwsh.exe'
if [ ! -f "$PWSH_DIR/pwsh.exe" ]; then
    ZIP="$ROOT/pwsh-win-x64.zip"
    if [ ! -s "$ZIP" ]; then
        log "installation de PowerShell 7 dans le prefixe (110 Mo, une fois)"
        curl -fsSL -o "$ZIP" \
            https://github.com/PowerShell/PowerShell/releases/download/v7.4.6/PowerShell-7.4.6-win-x64.zip \
            || { log "telechargement de PowerShell echoue : server non lance"; exec wine "$EXE"; }
    fi
    mkdir -p "$PWSH_DIR"
    python3 -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])' "$ZIP" "$PWSH_DIR" \
        || { log "extraction de PowerShell echouee : serveur non lance"; exec wine "$EXE"; }
    log "PowerShell 7 en place : $PWSH_WIN"
fi

# 5b. Outil en tache de fond — avant toute lecture de host.json, parce que c'est
# lui qui reecrit ce fichier a son demarrage : mesure sur l'instance, SaveName
# vide juste apres un Update, rempli des que l'outil tourne. Lire avant lui, c'est
# lire un etat perime et refuser de demarrer alors qu'une sauvegarde existe.
wine "$EXE" >/tmp/coodsz-tool.log 2>&1 &
TOOL_PID=$!
trap 'kill "$TOOL_PID" 2>/dev/null' EXIT INT TERM
log "outil lance en tache de fond (journal : /tmp/coodsz-tool.log)"

# --- 5b-bis. Veille de partage ----------------------------------------------
# Le dialogue d'export memorise son dernier dossier : si la liste de mods a ete
# enregistree ailleurs que dans Documents (Bureau, dossier de l'outil), elle est
# rapatriee dans data/partage pour rester recuperable depuis l'onglet Fichiers.
surveiller_partage() {
    while :; do
        sleep 20
        for f in $(find "$WINEPREFIX/drive_c/users" "$ROOT" -maxdepth 6 \
                     -name '*mod-list*.json' -newermt '-1 hour' 2>/dev/null | head -5); do
            DEST="$PARTAGE/${f##*/}"
            [ "$f" = "$DEST" ] && continue
            cmp -s "$f" "$DEST" 2>/dev/null && continue
            cp -f "$f" "$DEST" 2>/dev/null \
                && log "liste de mods rapatriee dans data/partage/${f##*/}"
        done
    done
}
surveiller_partage >/dev/null 2>&1 &

# --- 5b-ter. Dossier de jeu pour l'outil (archives fournies par URL) ---------
# L'outil ne fabrique un serveur 1.5.7 qu'a partir du TAOM installe dans un
# dossier de jeu : il n'embarque que son prereglage 1.4.8. On lui prepare donc ce
# dossier depuis des archives fournies par URL, sans jamais toucher a l'outil.
# Format d'un champ : URL ou URL|sha256. Telechargement unique, extraction une
# fois (marqueur), et tout atterrit sous Documents : les dialogues de l'outil s'y
# ouvrent, donc l'operateur designe le dossier sans avoir a taper un chemin.
aplatir() {
    local d="$1"
    local entrees seul
    entrees="$(find "$d" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l)"
    seul="$(find "$d" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | head -1)"
    if [ "$entrees" = "1" ] && [ -n "$seul" ]; then
        mv "$seul"/* "$seul"/.[!.]* "$d"/ 2>/dev/null
        rmdir "$seul" 2>/dev/null
    fi
}

preparer_jeu() {
    local champ="$1" dest="$2" etiquette="$3"
    [ -n "$champ" ] || return 0
    local url sha nom arch marqueur obtenu
    url="${champ%%|*}"
    sha=""
    [ "$champ" != "$url" ] && sha="${champ#*|}"
    sha="$(printf '%s' "$sha" | tr 'A-Z' 'a-z')"
    nom="$(basename "${url%%\?*}")"
    [ -n "$nom" ] || { log "jeu : URL sans nom de fichier ($etiquette)"; return 0; }
    arch="$ARCHIVES/$nom"
    marqueur="$dest/.pose-$nom"
    if [ -f "$marqueur" ]; then
        log "jeu : $etiquette deja en place"
        return 0
    fi
    if [ ! -s "$arch" ]; then
        # Un fichier .part present = un telechargement interrompu : on reprend la
        # ou il s'est arrete au lieu de repartir de zero. C'est le point qui evite
        # de consommer 22 Go de donnees a chaque redemarrage.
        local rc=0
        if [ -s "$arch.part" ]; then
            log "jeu : reprise du telechargement de $etiquette a $(du -h "$arch.part" 2>/dev/null | cut -f1)"
            curl -fsSL --retry 3 --retry-delay 5 -C - -o "$arch.part" "$url" || rc=$?
        else
            log "jeu : telechargement de $etiquette ($nom)"
            curl -fsSL --retry 3 --retry-delay 5 -o "$arch.part" "$url" || rc=$?
        fi
        if [ "$rc" != "0" ]; then
            log "jeu : echec du telechargement de $etiquette (le .part est garde pour reprendre)"
            return 0
        fi
        mv "$arch.part" "$arch"
    fi
    if [ -n "$sha" ]; then
        obtenu="$(sha256sum "$arch" | cut -d' ' -f1)"
        if [ "$obtenu" != "$sha" ]; then
            log "jeu : empreinte incorrecte pour $etiquette (attendue ${sha:0:12}, obtenue ${obtenu:0:12}) : archive ecartee"
            rm -f "$arch"
            return 0
        fi
        log "jeu : empreinte verifiee pour $etiquette"
    fi
    mkdir -p "$dest" 2>/dev/null
    log "jeu : extraction de $etiquette (plusieurs minutes possibles)"
    case "$nom" in
        *.7z)   7z x -y -o"$dest" "$arch" >/tmp/jeu-extraction.log 2>&1 ;;
        *.zip)  unzip -q -o "$arch" -d "$dest" >/tmp/jeu-extraction.log 2>&1 ;;
        *)      log "jeu : format inconnu pour $nom, archive laissee telle quelle"; return 0 ;;
    esac
    if [ $? -ne 0 ]; then
        log "jeu : echec de l'extraction de $etiquette, voir /tmp/jeu-extraction.log"
        return 0
    fi
    aplatir "$dest"
    touch "$marqueur" 2>/dev/null
    log "jeu : $etiquette en place dans ${dest#$ROOT/}"
}

preparer_tout_le_jeu() {
    ARCHIVES="$ROOT/data/.archives"
    mkdir -p "$ARCHIVES" 2>/dev/null
    preparer_jeu "${COODSZ_JEU_ARCHIVE:-}"  "$ROOT/data"                  "modules du jeu"
    preparer_jeu "${COODSZ_TAOM_ARCHIVE:-}" "$ROOT/data"                  "TAOM"
    preparer_jeu "${COODSZ_COOP_ARCHIVE:-}" "$ROOT/data/partage/coop018" "serveur dedie Coop"
    preparer_jeu "${COODSZ_COOPCLIENT_ARCHIVE:-}" "$ROOT/data/Modules"   "modules Coop 0.1.8"
    if [ -n "${COODSZ_JEU_ARCHIVE:-}${COODSZ_TAOM_ARCHIVE:-}${COODSZ_COOP_ARCHIVE:-}${COODSZ_COOPCLIENT_ARCHIVE:-}" ]; then
        log "jeu : dossier pret pour « Preparer le serveur » : data/ et Documents/coop018"
    fi
}
preparer_tout_le_jeu &

# Le jeu vient de l'etape SteamCMD du panneau, pas d'une archive : on dit ou il
# est et quel chemin Windows designer dans l'outil, sinon l'operateur cherche.
# L'executable n'est pas a la racine du dossier de jeu mais dans
# bin/Win64_Shipping_Client/ : c'est ce chemin que Steam installe.
joue_installe() { [ -f "$ROOT/data/bin/Win64_Shipping_Client/Bannerlord.exe" ]; }
if joue_installe; then
    CHEMIN_WIN="Z:$(printf '%s' "$ROOT/data" | sed 's|/|\\|g')"
    log "jeu : Bannerlord present, dossier a designer dans l'outil : $CHEMIN_WIN"
else
    log "jeu : aucun Bannerlord.exe — lance un Update (etape « Jeu Bannerlord (SteamCMD) »)"
fi




# 5c. Attente du choix de sauvegarde, 40 s au plus.
lit_save_actif() {
    python3 - "$HOST_JSON" <<'PYSAVE'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    print("")
    raise SystemExit(0)
nom = d.get("ActiveProfile") or ""
p = next((x for x in (d.get("Profiles") or []) if x.get("Name") == nom), {})
print((p.get("SaveName") or "").strip())
PYSAVE
}
attente=0
while [ "$attente" -lt 20 ]; do
    [ -n "$(lit_save_actif)" ] && break
    kill -0 "$TOOL_PID" 2>/dev/null || break
    sleep 2
    attente=$((attente + 1))
done
[ "$attente" -gt 0 ] && log "sauvegarde disponible apres $((attente * 2)) s d'attente"

# 5d. Parametres du profil actif, lus dans host.json
# L'outil ecrit son script de lancement lui-meme ; son nom a change d'une version
# a l'autre (Coodsz-Start-ModdedServer.ps1, Coodsz-Start-Server.ps1...). On prend
# celui qui existe plutot que d'en supposer un.
PS1_LOCAL="$(find "$ROOT/server/DedicatedServer" -maxdepth 1 -name 'Coodsz-Start*.ps1' 2>/dev/null | head -1)"
PS1_LOCAL="${PS1_LOCAL:-$ROOT/server/DedicatedServer/Coodsz-Start-ModdedServer.ps1}"
PS1_WIN="Z:$(printf '%s' "$PS1_LOCAL" | tr '/' '\\')"
PROFIL="$(python3 - "$HOST_JSON" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
except Exception:
    print("|7248|EU|"); raise SystemExit(0)
nom = d.get("ActiveProfile") or ""
p = next((x for x in (d.get("Profiles") or []) if x.get("Name") == nom), {})
save = (p.get("SaveName") or "").strip()
neuf = "1" if p.get("NewCampaign") else ""
print("%s|%s|%s|%s" % (save, p.get("EnginePort") or 7248, p.get("Region") or "EU", neuf))
PY
)"
SAVE_HJ="${PROFIL%%|*}"; RESTE="${PROFIL#*|}"
PORT="${RESTE%%|*}"; RESTE="${RESTE#*|}"
REGION="${RESTE%%|*}"; NEUF_HJ="${RESTE#*|}"
# Le port moteur fait foi depuis le panneau : l'outil reecrit host.json avec ses
# propres valeurs au demarrage, et le serveur finissait par ecouter 7210 quand le
# panneau publiait 7212.
[ -n "${COODSZ_ENGINE_PORT:-}" ] && PORT="$COODSZ_ENGINE_PORT"

# 5b-bis. D'ou vient la sauvegarde a charger, par ordre de fiabilite :
# 1. le reglage Save Name (il vit avec l'instance, pas avec l'outil) ;
# 2. le profil actif de host.json ;
# 3. la memoire du dernier demarrage reussi, ecrite ici.
# L'outil vide SaveName dans host.json a chaque remise de ses fichiers (mesure :
# quatre profils, tous a vide, apres un Update) ; sans ces deux replis, un Update
# oblige a rechoisir la sauvegarde a la main a chaque fois.
SAVE=""; ORIGINE=""
case "${COODSZ_SAVE_NAME:-}" in
    ""|*"{{"*) : ;;
    *) SAVE="${COODSZ_SAVE_NAME}"; ORIGINE="reglage Save Name" ;;
esac
if [ -z "$SAVE" ] && [ -n "$SAVE_HJ" ]; then
    SAVE="$SAVE_HJ"; ORIGINE="profil actif de l'outil"
fi
if [ -z "$SAVE" ] && [ -s "$ROOT/.coodsz-save" ]; then
    SAVE="$(head -1 "$ROOT/.coodsz-save" | tr -d '\r\n')"
    ORIGINE="dernier demarrage enregistre"
fi
if [ -z "$SAVE" ]; then
    log "aucune sauvegarde connue : serveur non lance"
    log "choisis une sauvegarde dans l'outil, ou renseigne le reglage Save Name"
    exec wine "$EXE"
fi
printf '%s\n' "$SAVE" > "$ROOT/.coodsz-save" 2>/dev/null || true

# La campagne demandee existe-t-elle deja sur le disque ? Le drapeau NewCampaign
# de l'outil reste a true apres la creation du monde (mesure : campagne « test »
# creee, drapeau toujours true), et le script de Coodsz refuse alors avec « A
# server campaign named 'test' already exists ». On tranche donc sur le fichier :
# presence de <nom>.sav dans l'un des deux dossiers de sauvegardes.
UTILISATEUR_WINE="$(printf '%s' "$HOST_JSON" | sed 's#.*/drive_c/users/\([^/]*\)/.*#\1#')"
SAVES_COOP="$WINEPREFIX/drive_c/users/$UTILISATEUR_WINE/Documents/Mount and Blade II Bannerlord/CoopData/DedicatedServer/Game Saves"
SAVES_SRV="$ROOT/server/DedicatedServer/server-data/Game Saves"
SAVE_DEJA=""
if [ -f "$SAVES_COOP/$SAVE.sav" ] || [ -f "$SAVES_SRV/$SAVE.sav" ]; then
    SAVE_DEJA="1"
fi

# Decision prise sur le disque seulement. La condition ajoutait « NewCampaign = true
# dans host.json » : notre squelette de host.json l'ecrit a false, donc la premiere
# campagne partait en -SaveName et le script repondait
#   Save 'save' was not found or is incompatible with the selected module set
SAVEOPT="-SaveName"
if [ -z "$SAVE_DEJA" ]; then
    SAVEOPT="-NewSaveName"
fi
log "serveur Coop : sauvegarde=$SAVE ($([ -n "$SAVE_DEJA" ] && echo 'deja sur le disque, chargement' || echo 'nouvelle campagne')) origine : $ORIGINE"
log "serveur Coop : port moteur=$PORT region=$REGION"

# Adresse et ports a donner aux joueurs. Le mod Coop n'enregistre aucun schema
# d'URL (pas de Meta.EndpointURIFormat possible), donc ce bandeau est la seule
# source : il doit sortir AVANT le passage au pty, sinon il n'apparait jamais.
JEU="${COODSZ_GAME_PORT:-4240}"
JEU_PLUS="${COODSZ_GAME_PORT2:-}"
case "$JEU" in ''|*'{{'*) JEU=4240 ;; esac
case "$JEU_PLUS" in ''|*'{{'*) JEU_PLUS="" ;; esac
# Deux adresses, comme le panneau d'AMP les presente : celle du reseau local pour
# les joueurs chez soi, celle d'Internet pour les autres. L'une n'a pas de sens
# sans l'autre, et l'operateur ne doit pas avoir a deviner laquelle donner.
LAN="$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -1)"
if [ -z "$LAN" ]; then
    LAN="$(hostname -I 2>/dev/null | tr ' ' '\n' | grep -E '^[0-9]+\.' | grep -v '^127\.' | head -1)"
fi
PUB="$HOST_AFFICHE"
if [ -z "${COODSZ_PUBLIC_HOST:-}" ] || [ "$PUB" = "$LAN" ]; then
    # Reglage vide, ou rempli avec l'adresse locale : on demande l'IP publique,
    # sans en faire une dependance (timeout court, repli silencieux).
    PUB="$(curl -fsS --max-time 4 https://api.ipify.org 2>/dev/null || true)"
fi
log "=============================================================="
log " COMMENT JOUER"
if [ -n "$PUB" ] && [ "$PUB" != "$LAN" ]; then
    log "  Internet        $PUB:$JEU"
fi
log "  Ce reseau       ${LAN:-$HOST_AFFICHE}:$JEU"
log "    meme port, meme serveur : l adresse se saisit dans l ecran de connexion du client Coop"
if [ -n "$JEU_PLUS" ]; then
    log "  ports a ouvrir sur le routeur : $JEU et $JEU_PLUS, en UDP, vers cette machine"
else
    log "  port a ouvrir sur le routeur : $JEU en UDP, vers cette machine"
    log "  ATTENTION : le second port de jeu n est pas publie par l instance"
fi
log "  port moteur $PORT : interne, ne sert pas aux joueurs"
log "  cote joueur : Bannerlord 1.5.7, TAOM 2.0.42 et le client Coop du meme build${COOP_SHA:+ (commit $(printf '%s' "$COOP_SHA" | cut -c1-8))}"
log "  monde : $SAVE ($([ -n "$SAVE_DEJA" ] && echo 'chargement' || echo 'creation au premier demarrage'))"
log "=============================================================="

# 5e. Serveur au premier plan sous un pty : c'est la seule facon de faire
# demarrer ConsoleHost, et donc PowerShell 7 sous Wine.
# Licence du serveur Coop : sans DS_ACCEPT_EULA le serveur demande « Accept the
# EULA? [y/N] » au premier demarrage. Le template repond a la place de
# l'exploitant : c'est sa propre instance, et l'outil a deja fait accepter ses
# conditions. Une fois acceptee, le serveur ecrit eula=true dans son dossier de
# donnees et ne redemande plus. Pour refuser : retirer cette ligne.
export DS_ACCEPT_EULA=true
# Sans le script de lancement du paquet, pwsh repond « not recognized as the
# name of a script file » et rend 64 : mieux vaut le dire que laisser croire a une
# panne PowerShell.
if [ ! -f "$PS1_LOCAL" ]; then
    log "Coodsz-Start-ModdedServer.ps1 absent : ce script n'est pas dans le paquet d'atelier,"
    log "  c'est l'outil qui l'ecrit quand on clique sur « Demarrer le serveur » dans son interface."
    log "  clic a faire ici : http://$HOST_AFFICHE:$WEBPORT/vnc.html"
    log "  l'outil affichera une erreur PowerShell : c'est normal sous Wine, le script est ecrit."
    log "  l'instance reste en marche et surveille le fichier : le serveur demarrera des qu'il apparait."
    # Ne jamais sortir ici : quitter tue le conteneur, donc l'outil, donc le clic qu'on demande.
    ATTENTE=0
    while [ ! -f "$PS1_LOCAL" ]; do
        sleep 5
        ATTENTE=$((ATTENTE + 5))
        case $((ATTENTE % 120)) in
            0) log "  toujours en attente du script (${ATTENTE}s) : clique sur « Demarrer » dans l'interface" ;;
        esac
    done
    log "script de lancement ecrit par l'outil : demarrage du serveur"
fi
# 5f. Superviseur. Le serveur Coop est un ENFANT du conteneur, pas son processus
# principal : quand il s'arrete (bouton « Arreter » de l'outil, fin de partie,
# plantage), le conteneur doit survivre, sinon X/VNC et l'outil meurent avec lui et
# l'operateur ne peut plus rien regler. Mesure avant ce correctif : arreter le
# serveur depuis l'outil fermait noVNC et tout s'arretait.
# Le programme pty est ecrit sur disque puis execute, pour que l'entree standard du
# serveur reste celle du conteneur et non le source du script.
# --- re-alignement des ports avant CHAQUE lancement -------------------------
# L'outil reecrit host.json avec ses propres ports a son demarrage, et il lance le
# serveur avec ces valeurs (mesure : Start ... EnginePort=7210, Router port 4200,
# alors que le panneau publie 4204/7212). L'alignement fait une fois au demarrage
# ne suffit donc pas : on le refait juste avant chaque lancement.
aligner_ports() {
    [ -f "$HOST_JSON" ] || return 0
    python3 - "$HOST_JSON" "$CFG_SERVEUR" "${COODSZ_GAME_PORT:-}" "${COODSZ_ENGINE_PORT:-}" <<'PYR'
import json, os, re, sys

chemin, conf_p, jeu, moteur = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]


def charge(p):
    try:
        with open(p, encoding="utf-8-sig") as f:
            t = f.read()
    except OSError:
        return None
    t = re.sub(r"/\*.*?\*/", "", t, flags=re.S)
    t = re.sub(r"^\s*//.*$", "", t, flags=re.M)
    t = re.sub(r",(\s*[}\]])", r"\1", t)
    try:
        return json.loads(t)
    except ValueError:
        return None


def ecrit(p, d):
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w", encoding="utf-8") as f:
        json.dump(d, f, indent=2, ensure_ascii=False)
        f.write("\n")


h = charge(chemin)
if isinstance(h, dict):
    profils = h.get("Profiles") or []
    actif = h.get("ActiveProfile")
    cible = None
    for x in profils:
        if isinstance(x, dict) and x.get("Name") == actif:
            cible = x
            break
    if cible is None and profils:
        cible = profils[0]
    change = False
    if isinstance(cible, dict):
        if jeu and str(cible.get("CoopPort")) != str(jeu):
            print("[coodsz] port de jeu de l outil aligne : %s -> %s" % (cible.get("CoopPort"), jeu))
            cible["CoopPort"] = int(jeu)
            change = True
        if moteur and str(cible.get("EnginePort")) != str(moteur):
            print("[coodsz] port moteur de l outil aligne : %s -> %s" % (cible.get("EnginePort"), moteur))
            cible["EnginePort"] = int(moteur)
            change = True
    if change:
        ecrit(chemin, h)

c = charge(conf_p)
if isinstance(c, dict) and jeu and str(c.get("port")) != str(jeu):
    print("[coodsz] port du serveur aligne : %s -> %s (server-config.json)" % (c.get("port"), jeu))
    c["port"] = int(jeu)
    ecrit(conf_p, c)
PYR
}

# --- signaux de relance -----------------------------------------------------
# Le journal de l'outil ecrit « Start » a chaque clic sur Demarrer : c'est le seul
# signal fiable (le script .ps1 n'est PAS reecrit a chaque clic, mesure du 17/11).
HOSTLOG=""
if [ -n "${HOST_JSON:-}" ]; then
    HOSTLOG="$(dirname "$HOST_JSON")/../../../Documents/Mount and Blade II Bannerlord/CoopData/DedicatedServer/logs/host-action.log"
fi
demandes_start() {
    [ -f "$HOSTLOG" ] && grep -c "  Start  " "$HOSTLOG" 2>/dev/null || echo 0
}
outil_ouvert() {
    [ -f "$HOSTLOG" ] && grep -q "  Open  " "$HOSTLOG" 2>/dev/null
}

PTY_PY="$ROOT/.coodsz-serveur-pty.py"
cat > "$PTY_PY" <<'PYP'
import os, pty, select, sys

args = sys.argv[1:]
pid, fd = pty.fork()
if pid == 0:
    try:
        os.execvp(args[0], args)
    finally:
        os._exit(127)

# Sortie du serveur vers la console, et saisie de la console vers le serveur :
# sans ce second sens, une invite (« Accept the EULA? [y/N] ») bloquerait le
# demarrage sans qu'on puisse y repondre depuis AMP.
os.set_blocking(fd, False)
entrees = [fd, 0]
while entrees:
    lisibles, _, _ = select.select(entrees, [], [])
    for source in lisibles:
        if source == fd:
            try:
                data = os.read(fd, 8192)
            except OSError:
                data = b""
            if not data:
                entrees.remove(fd)
                continue
            sys.stdout.write(data.decode("utf-8", "replace"))
            sys.stdout.flush()
        else:
            frappe = os.read(0, 1024)
            if not frappe:
                entrees.remove(0)
                continue
            try:
                os.write(fd, frappe)
            except OSError:
                entrees.remove(0)

_, st = os.waitpid(pid, 0)
sys.exit(os.waitstatus_to_exitcode(st))
PYP
chmod 700 "$PTY_PY" 2>/dev/null || true

lance_serveur() {
    python3 "$PTY_PY" wine "$PWSH_WIN" -NoProfile -ExecutionPolicy Bypass -File "$PS1_WIN" \
        -NoPrompt -Port "$PORT" -Region "$REGION" "$SAVEOPT" "$SAVE"
}

# Deux signaux de relance acceptes :
#  - l'outil reecrit son script de lancement (nouvelle empreinte) quand on clique
#    sur « Demarrer le serveur » ;
#  - le fichier .coodsz-relancer, pour relancer sans passer par l'interface.
empreinte_script() {
    stat -c '%Y-%s' "$PS1_LOCAL" 2>/dev/null || echo absent
}

# L'outil refuse de piloter un serveur demarre avant lui (mesure : « This server was
# started before Coodsz Coop Server Tool was opened, so Save game cannot reach it »).
# On attend donc qu'il ait ecrit sa ligne d'ouverture avant le premier lancement.
ATTENTE=0
while ! outil_ouvert; do
    sleep 3
    ATTENTE=$((ATTENTE + 3))
    if [ "$ATTENTE" -ge 180 ]; then
        log "outil pas encore ouvert apres 3 min : demarrage du serveur quand meme"
        break
    fi
done

AVANT="$(empreinte_script)"
DEMANDE="$(demandes_start)"
while :; do
    aligner_ports
    log "serveur Coop : demarrage (port moteur $PORT, monde $SAVE)"
    lance_serveur
    CODE=$?
    log "=============================================================="
    log " serveur Coop arrete (code $CODE) : l instance et l outil restent en marche"
    log "  regle ce que tu veux dans l'outil, puis relance le serveur :"
    log "    bouton « Demarrer le serveur » dans l'outil, ou Stop/Start de l instance"
    log "  le template relance des que l'outil demande un demarrage (ligne Start dans son journal)"
    log "=============================================================="
    while :; do
        sleep 3
        if [ -f "$ROOT/.coodsz-relancer" ]; then
            rm -f "$ROOT/.coodsz-relancer"
            log "relance demandee (.coodsz-relancer)"
            break
        fi
        NOUVEAU="$(demandes_start)"
        if [ "$NOUVEAU" -gt "$DEMANDE" ]; then
            DEMANDE="$NOUVEAU"
            log "demarrage demande depuis l'outil : relance du serveur"
            break
        fi
        if [ "$(empreinte_script)" != "$AVANT" ]; then
            AVANT="$(empreinte_script)"
            log "script de lancement reecrit par l'outil : relance du serveur"
            break
        fi
    done
done

#!/bin/bash
# Etape de mise a jour du template Bannerlord Coop (outil Coodsz + noVNC).
#
# Telecharge l'archive officielle de l'outil depuis la release GitHub de
# Coodsz/Coodsz-Coop-and-Friends, verifie son empreinte, puis remplace <instance>/app/.
#
# Pourquoi un telechargement et pas des binaires dans le depot ou l'image : la
# licence de Coodsz interdit la redistribution. Aucun miroir, donc : archive
# officielle a chaque fois, et controle par l'empreinte publiee dans la release
# (champ digest de l'API, sinon SHA256SUMS.txt, sinon reglage ToolSha256).
#
# Usage : bannerlord-taom-vnc-update.sh <racine>
#   COODSZ_TOOL_TAG     version a installer : « latest » (defaut) ou un tag, ex. v1.2.24
#   COODSZ_TOOL_SHA256  empreinte attendue, si l'on veut figer l'archive au-dela du tag
set -eu

ROOT="${1:-.}"
DEPOT="Coodsz/Coodsz-Coop-and-Friends"
MOTIF='^Coodsz-Coop-Tools-.*\.zip$'
export MOTIF
TAG_SOUHAITE="${COODSZ_TOOL_TAG:-latest}"
SHA_VOULU="${COODSZ_TOOL_SHA256:-}"

[ -d "$ROOT" ] || { echo "[coodsz] racine introuvable : $ROOT"; exit 1; }
ROOT="$(cd "$ROOT" && pwd)"
APP="$ROOT/app"

case "$TAG_SOUHAITE" in
    ''|*'{{'*|latest|LATEST) API="https://api.github.com/repos/$DEPOT/releases/latest" ;;
    *)                      API="https://api.github.com/repos/$DEPOT/releases/tags/$TAG_SOUHAITE" ;;
esac

echo "[coodsz] racine : $ROOT"
echo "[coodsz] depot  : $DEPOT"
echo "[coodsz] demande : $TAG_SOUHAITE"

J="$(curl -fsSL "$API")" || { echo "[coodsz] GitHub injoignable ($API)"; exit 1; }

TAG="$(printf '%s' "$J" | python3 -c 'import sys,json;print(json.load(sys.stdin).get("tag_name",""))')"
[ -n "$TAG" ] || { echo "[coodsz] release introuvable : $TAG_SOUHAITE"; exit 1; }

read -r URL SIZE <<EOF
$(printf '%s' "$J" | python3 -c '
import os, sys, json, re
m = re.compile(os.environ["MOTIF"])
d = json.load(sys.stdin)
for a in d.get("assets", []):
    if m.match(a["name"]):
        print(a["browser_download_url"], round(a["size"] / 1048576))
        break
')
EOF

SHA="$(printf '%s' "$J" | python3 -c '
import os, sys, json, re
m = re.compile(os.environ["MOTIF"])
d = json.load(sys.stdin)
for a in d.get("assets", []):
    if m.match(a["name"]):
        print((a.get("digest") or "").replace("sha256:", ""))
        break
')"

SUMS_URL="$(printf '%s' "$J" | python3 -c '
import sys, json
d = json.load(sys.stdin)
for a in d.get("assets", []):
    if a["name"] == "SHA256SUMS.txt":
        print(a["browser_download_url"])
        break
')"

[ -n "${URL:-}" ] || { echo "[coodsz] aucune archive ne correspond a $MOTIF dans la release $TAG"; exit 1; }
echo "[coodsz] version $TAG, archive ${SIZE:-?} Mo"

# Empreinte : reglage explicite d'abord, puis digest de l'API, puis SHA256SUMS.txt.
if [ -n "$SHA_VOULU" ]; then
    SHA="$SHA_VOULU"
    echo "[coodsz] empreinte imposee par le reglage ToolSha256"
elif [ -z "$SHA" ] && [ -n "$SUMS_URL" ]; then
    NOM="$(basename "$URL")"
    SHA="$(curl -fsSL "$SUMS_URL" | awk -v n="$NOM" '$2 == n { print $1 }')"
fi

Z="$ROOT/coodsz.zip"
echo "[coodsz] telechargement : $(basename "$URL")"
curl -fsSL "$URL" -o "$Z" || { echo "[coodsz] telechargement echoue"; exit 1; }

if [ -n "$SHA" ]; then
    GOT="$(sha256sum "$Z" | awk '{print $1}')"
    if [ "$GOT" != "$SHA" ]; then
        echo "[coodsz] EMPREINTE NON CONFORME, archive rejetee"
        echo "[coodsz]   attendue : $SHA"
        echo "[coodsz]   obtenue  : $GOT"
        rm -f "$Z"
        exit 1
    fi
    echo "[coodsz] empreinte SHA256 verifiee"
else
    echo "[coodsz] ATTENTION : aucune empreinte publiee, verification impossible"
    echo "[coodsz]   renseigne le reglage ToolSha256 pour figer l'archive"
fi

mkdir -p "$APP"
rm -rf "${APP:?}"/*

# Deux extracteurs, parce que l'archive melange les separateurs : unzip renvoie 1
# sur un simple avertissement (« appears to use backslashes as path separators »)
# alors que l'extraction est complete, et il peut manquer dans l'image. Le repli
# Python aplatit les chemins, ce qui est exactement ce que produit unzip ici.
EXTRAIT=0
if command -v unzip >/dev/null 2>&1; then
    set +e
    unzip -o -q "$Z" -d "$APP" 2>/tmp/coodsz-unzip.log
    RC=$?
    set -e
    [ "$RC" -le 1 ] && EXTRAIT=1
    [ "$RC" -gt 1 ] && echo "[coodsz] unzip a signale le code $RC, tentative Python"
fi
if [ "$EXTRAIT" != "1" ]; then
    python3 - "$Z" "$APP" <<'PYZ'
import os
import sys
import zipfile

archive, dest = sys.argv[1], sys.argv[2]
os.makedirs(dest, exist_ok=True)
with zipfile.ZipFile(archive) as z:
    for info in z.infolist():
        if info.is_dir():
            continue
        # Les noms de cette archive utilisent des antislashs : on ne garde que le
        # dernier segment, comme le fait unzip sur un zip concu pour Windows.
        nom = info.filename.replace("\\", "/").split("/")[-1]
        if not nom:
            continue
        with z.open(info) as src, open(os.path.join(dest, nom), "wb") as out:
            while True:
                bloc = src.read(1 << 20)
                if not bloc:
                    break
                out.write(bloc)
print("[coodsz] extraction Python : %d fichiers" % len(os.listdir(dest)))
PYZ
fi

EXE="$(find "$APP" -maxdepth 3 -name 'Coodsz Coop Client Launcher.exe' | head -1)"
[ -z "$EXE" ] && EXE="$(find "$APP" -maxdepth 3 -name 'Coodsz*.exe' | head -1)"
if [ -z "$EXE" ]; then
    echo "[coodsz] extraction impossible : l'outil n'est pas dans $APP"
    find "$APP" -maxdepth 2 2>/dev/null | head -10
    rm -f "$Z"
    exit 1
fi
rm -f "$Z"

echo "[coodsz] programmes presents :"
find "$APP" -maxdepth 3 -name '*.exe' -printf '  %P\n' 2>/dev/null

# --- Jeu Bannerlord ---------------------------------------------------------
# Le telechargement du jeu n'est plus fait ici : c'est l'etape « Jeu Bannerlord
# (SteamCMD, depot Windows force) » du panneau qui s'en charge, parce que seul
# AMP sait reprendre les identifiants Steam et le code Steam Guard de
# l'operateur. On se contente de constater, pour que le journal dise ou l'on en
# est. Le depot doit rester Windows : le depot Linux ne contient pas
# Bannerlord.exe, donc rien d'exploitable sous Wine.
# L'executable n'est pas a la racine du dossier de jeu mais dans
# bin/Win64_Shipping_Client/ : c'est ce chemin que Steam installe.
joue_installe() { [ -f "$ROOT/data/bin/Win64_Shipping_Client/Bannerlord.exe" ]; }
if joue_installe; then
    echo "[coodsz] jeu : Bannerlord present dans data/ ($(ls -1 "$ROOT/data/Modules" 2>/dev/null | wc -l) modules)"
else
    echo "[coodsz] jeu : pas encore de Bannerlord.exe dans data/ ;"
    echo "[coodsz]      l'etape « Jeu Bannerlord (SteamCMD) » du panneau le telecharge"
fi

printf '%s\n' "$TAG" > "$ROOT/.coodsz-version"
echo "[coodsz] outil pret : $EXE (version $TAG)"

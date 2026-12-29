#!/bin/bash
# Template : fastermp — installe des ressources supplementaires dans <ROOT>/resources.
#
#   fastermp-resources.sh [ROOT]     (liste lue dans l'environnement)
#
# Variables lues :
#   FMP_RES_FREEROAM / FMP_RES_PHONE / FMP_RES_NATIVE   true/false : zip du catalogue fastermp.app
#   FMP_RES_EXTRA                                        liste (; ou retours a la ligne) d'entrees :
#        - un nom du catalogue : freeroam-pack, phone, native-money
#        - une URL de zip : https://exemple/mon-resource.zip  (ajouter |sha256 pour verifier)
#        - une page Releases GitHub : https://github.com/<compte>/<depot>/releases
#          (derniere release, premiere archive .zip, empreinte lue dans l'API)
#
# Compatibilite : pour un nom du catalogue, le zip est choisi a la build du binaire
# installe (fichier fastermp-<nom>-<build>-<rev>.zip de SHA256SUMS.txt, meme site) ;
# s'il n'en existe pas pour cette build, la ressource est signalee et sautee.
# Idempotent : chaque entree est tamponnee (empreinte + dossiers) ; rien n'est
# re-telecharge ni re-ecrase tant que l'empreinte ne change pas.
set -uo pipefail

ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
ROOT="${ROOT%/}"
RESDIR="$ROOT/resources"
BIN="$ROOT/sixm-server/sixm-server"
CACHE="$ROOT/.amp-cache/ressources"
STAMPS="$ROOT/.amp-ressources"
SUMS_URL="https://fastermp.app/downloads/resources/SHA256SUMS.txt"
BASE_URL="https://fastermp.app/downloads/resources/"

log() { printf '[fastermp] ressources : %s\n' "$*"; }
truthy() { case "$(printf '%s' "${1:-}" | tr 'A-Z' 'a-z')" in 1|true|yes|on) return 0 ;; *) return 1 ;; esac; }

BUILD=""
if [ -x "$BIN" ]; then
    BUILD="$("$BIN" --version 2>/dev/null | sed -nE 's/.*build ([0-9]+).*/\1/p' | head -1)"
fi

LIST=""
truthy "${FMP_RES_FREEROAM:-}" && LIST="$LIST
freeroam-pack"
truthy "${FMP_RES_PHONE:-}" && LIST="$LIST
phone"
truthy "${FMP_RES_NATIVE:-}" && LIST="$LIST
native-money"
LIST="$LIST
${FMP_RES_EXTRA:-}"

if [ -z "$(printf '%s' "$LIST" | tr -d ' \t\r\n;')" ]; then
    log "aucune ressource supplementaire demandee"
    exit 0
fi

[ -n "$BUILD" ] || log "ATTENTION : build du serveur illisible ($BIN) ; compatibilite non verifiee"
mkdir -p "$RESDIR" "$CACHE" "$STAMPS" || exit 1

TMP="$(mktemp -d /tmp/fmp-res.XXXXXX)" || exit 1
trap 'rm -rf "$TMP"' EXIT

SUMS=""
sums() {
    if [ -z "$SUMS" ]; then
        curl -fsSL --retry 3 --max-time 60 -o "$TMP/sums.txt" "$SUMS_URL" 2>/dev/null || return 1
        SUMS="$TMP/sums.txt"
    fi
    printf '%s' "$SUMS"
}

# Extrait une archive zip dans un dossier (unzip, sinon python3).
unzip_to() { # $1=archive $2=dossier
    if command -v unzip >/dev/null 2>&1; then
        unzip -q -o "$1" -d "$2" >/dev/null 2>&1 && return 0
    fi
    if command -v python3 >/dev/null 2>&1; then
        python3 - "$1" "$2" <<'PY' && return 0
import sys, zipfile
zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])
PY
    fi
    return 1
}

# Resout une page Releases GitHub en "URL_SHA256".
github_latest() { # $1 = compte/depot ; affiche "url sha"
    local repo="$1" api json url sha
    api="https://api.github.com/repos/$repo/releases/latest"
    json="$(curl -fsSL --retry 2 --max-time 60 -H 'Accept: application/vnd.github+json' "$api" 2>/dev/null)" || return 1
    [ -n "$json" ] || return 1
    if command -v python3 >/dev/null 2>&1; then
        url="$(printf '%s' "$json" | python3 -c 'import json,sys
try:
 r=json.load(sys.stdin)
 a=[x for x in r.get("assets",[]) if str(x.get("name","")).endswith(".zip")]
 print(a[0].get("browser_download_url","") if a else "")
except Exception: print("")' 2>/dev/null)"
        sha="$(printf '%s' "$json" | python3 -c 'import json,sys
try:
 r=json.load(sys.stdin)
 a=[x for x in r.get("assets",[]) if str(x.get("name","")).endswith(".zip")]
 print((a[0].get("digest") or "").replace("sha256:","") if a else "")
except Exception: print("")' 2>/dev/null)"
    else
        url="$(printf '%s' "$json" | grep -E '"browser_download_url"' | grep -E '\.zip"' | head -1 | sed -E 's/.*"(https[^"]+)".*/\1/')"
        sha="$(printf '%s' "$json" | grep -E '"digest"' | head -1 | sed -nE 's/.*"sha256:([0-9a-f]{64})".*/\1/p')"
    fi
    [ -n "$url" ] || return 1
    printf '%s %s\n' "$url" "$sha"
}

FAIL=0
N=0

# La liste est convertie en lignes ; chaque ligne est traitee dans le shell courant
# (pas de pipe) pour que FAIL et N restent visibles.
while IFS= read -r raw; do
    token="$(printf '%s' "$raw" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
    [ -n "$token" ] || continue
    N=$((N+1))

    url=""; sha=""; label="$token"
    case "$token" in
        http://*|https://*)
            url="${token%%|*}"
            case "$token" in *"|"*) sha="${token#*|}" ;; esac
            ;;
        *)
            sf="$(sums)" || { log "SHA256SUMS.txt du catalogue inaccessible ; '$token' saute"; FAIL=1; continue; }
            line=""
            if [ -n "$BUILD" ]; then
                line="$(grep -E "[[:space:]]fastermp-${token}-${BUILD}-[^[:space:]]*\.zip$" "$sf" 2>/dev/null | head -1)"
                if [ -z "$line" ]; then
                    log "ATTENTION : '$token' n'a pas de zip du catalogue pour la build $BUILD (pas de version compatible publiee) ; saute"
                    FAIL=1
                    continue
                fi
            else
                line="$(grep -E "[[:space:]]fastermp-${token}-[^[:space:]]*\.zip$" "$sf" 2>/dev/null | head -1)"
            fi
            [ -n "$line" ] || { log "nom de ressource inconnu : '$token' ; saute"; FAIL=1; continue; }
            sha="$(printf '%s' "$line" | awk '{print $1}')"
            fname="$(printf '%s' "$line" | awk '{print $2}')"
            url="${BASE_URL}${fname}"
            ;;
    esac

    # Page Releases GitHub -> derniere release, asset .zip
    if printf '%s' "$url" | grep -qE '^https?://github\.com/[^/]+/[^/]+/releases(/latest)?/?$'; then
        repo="$(printf '%s' "$url" | sed -E 's#^https?://github\.com/##; s#/releases.*##')"
        res="$(github_latest "$repo")" || { log "release GitHub illisible pour $repo ; '$token' saute"; FAIL=1; continue; }
        url="${res%% *}"
        sha="${res#* }"
        [ "$sha" = "$url" ] && sha=""
    fi

    key="$(printf '%s' "$token" | sha256sum | cut -c1-16)"
    stamp="$STAMPS/$key.ok"
    if [ -n "$sha" ] && [ -f "$stamp" ] && [ "$(cut -d'|' -f1 "$stamp")" = "$sha" ]; then
        folders="$(cut -d'|' -f2 "$stamp")"
        ok=1
        for d in $folders; do [ -f "$RESDIR/$d/resource.toml" ] || ok=0; done
        if [ "$ok" = 1 ]; then
            log "deja installe : $token (empreinte inchangee)"
            continue
        fi
    fi

    fname="$(basename "${url%%\?*}")"
    dest="$CACHE/$fname"
    got=""
    if [ -f "$dest" ]; then got="$(sha256sum "$dest" | awk '{print $1}')"; fi
    if [ -z "$sha" ] || [ -z "$got" ] || [ "$got" != "$sha" ]; then
        log "telechargement : $url"
        if ! curl -fsSL --retry 3 --max-time 600 -o "$dest.part" "$url"; then
            rm -f "$dest.part"; log "ERREUR : telechargement impossible : $url"; FAIL=1; continue
        fi
        mv -f "$dest.part" "$dest" || { log "ERREUR : ecriture cache impossible"; FAIL=1; continue; }
        got="$(sha256sum "$dest" | awk '{print $1}')"
    else
        log "archive en cache : $fname"
    fi
    if [ -n "$sha" ] && [ "$got" != "$sha" ]; then
        log "ERREUR : empreinte differente pour $fname : attendu $sha, obtenu $got ; saute"
        FAIL=1
        continue
    fi
    [ -n "$sha" ] || { sha="$got"; log "empreinte non fournie : archive prise telle quelle (sha256 $got)"; }

    X="$TMP/x$N"
    mkdir -p "$X"
    if ! unzip_to "$dest" "$X"; then
        log "ERREUR : extraction impossible de $fname (zip ?)"; FAIL=1; continue
    fi

    installed=""
    while IFS= read -r toml; do
        [ -n "$toml" ] || continue
        d="$(dirname "$toml")"
        name="$(basename "$d")"
        case "$name" in resources|resources/*) continue ;; esac
        mkdir -p "$RESDIR/$name" || { log "ERREUR : dossier resources/$name impossible"; FAIL=1; continue; }
        cp -a "$d/." "$RESDIR/$name/" || { log "ERREUR : copie de $name impossible"; FAIL=1; continue; }
        installed="$installed $name"
        log "installe : resources/$name"
    done <<EOF
$(find "$X" -maxdepth 4 -type f -name resource.toml 2>/dev/null)
EOF

    if [ -z "$installed" ]; then
        log "ATTENTION : aucun resource.toml dans $fname ; rien installe"
        FAIL=1
        continue
    fi
    printf '%s|%s\n' "$sha" "${installed# }" > "$stamp"
    log "OK : $token ->$installed  (build $BUILD)"
done <<EOF
$(printf '%s' "$LIST" | tr ';' '\n')
EOF

if [ "$FAIL" = 0 ]; then
    log "termine : $N entree(s) traitee(s), tout est en place"
else
    log "termine avec des echecs : voir les lignes ERREUR/ATTENTION ci-dessus ($N entree(s))"
fi
exit "$FAIL"

#!/bin/bash
# Template : fastermp — installe des ressources supplementaires dans <ROOT>/resources.
#
#   fastermp-resources.sh [ROOT]     (liste lue dans l'environnement)
#
# Variables lues :
#   FMP_RES_FREEROAM / FMP_RES_PHONE / FMP_RES_NATIVE   true/false : zip du catalogue fastermp.app
#   FMP_RES_XEL                                          true/false : XEL (framework roleplay, xel-framework/xel)
#   FMP_RES_SAFETY                                       true/false : Server safety tools (catalogue fastermp.app, safety)
#   FMP_XEL_LOCALE                                       fr / en : langue de XEL (config.luau de xel_core)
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
XEL_REPO="xel-framework/xel"
XEL_MIN_BUILD=197
XLOC="${FMP_XEL_LOCALE:-}"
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
truthy "${FMP_RES_XEL:-}" && LIST="$LIST
xel"
truthy "${FMP_RES_SAFETY:-}" && LIST="$LIST
safety"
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


# --- XEL (framework roleplay open source, LGPL-3.0) ---------------------------------
# Le pack xel-serveur.zip est un pack de premiere pose (resources/xel_* + city/ + preparer.sh).
# On n'ecrase jamais server.toml : la ville et sa base ne sont posees que si data/db/xel_core.db
# est absente ; save/car/peds/chat sont desactivees et xel_ground_1..6 lies, comme preparer.sh.
# Mise a jour : un fichier jamais touche est remplace ; un fichier modifie localement reste
# et la nouvelle version arrive a cote en <fichier>.new (suivi par xel.manifest).

xel_preparer() {
    local r f n
    for r in save car peds chat; do
        f="$RESDIR/$r/resource.toml"
        if [ -f "$f" ] && ! grep -q '^autostart = false' "$f"; then
            printf '\nautostart = false\n' >> "$f" && log "XEL : $r desactive (autostart = false)"
        fi
    done
    for n in 1 2 3 4 5 6; do
        if [ -d "$RESDIR/xel_ground/slots/$n" ] && [ ! -e "$RESDIR/xel_ground_$n" ]; then
            ln -s "xel_ground/slots/$n" "$RESDIR/xel_ground_$n" && log "XEL : xel_ground_$n lie"
        fi
    done
}

xel_locale() {
    local c="$RESDIR/xel_core/config/config.luau"
    case "${1:-}" in
        en|fr) ;;
        *) [ -n "${1:-}" ] && log "langue XEL inconnue : $1 (en ou fr) ; ignoree"; return 0 ;;
    esac
    [ -f "$c" ] || return 0
    sed -i -E "s/^([[:space:]]*locale[[:space:]]*=[[:space:]]*)\"[A-Za-z-]+\"/\1\"$1\"/" "$c"
    log "XEL : langue = $1 (resources/xel_core/config/config.luau)"
}

xel_install() {
    local res url sha fname dest got stamp manifest X fresh updated kept new f rel cur oldsha newsha final
    if [ -n "$BUILD" ] && [ "$BUILD" -lt "$XEL_MIN_BUILD" ] 2>/dev/null; then
        log "ATTENTION : XEL exige la build $XEL_MIN_BUILD ou plus (serveur en build $BUILD) ; XEL saute"
        return 1
    fi
    res="$(github_latest "$XEL_REPO")" || { log "release GitHub illisible pour $XEL_REPO ; XEL saute"; return 1; }
    url="${res%% *}"; sha="${res#* }"; [ "$sha" = "$url" ] && sha=""

    stamp="$STAMPS/xel.ok"
    if [ -n "$sha" ] && [ -f "$stamp" ] && [ "$(cut -d'|' -f1 "$stamp")" = "$sha" ] && [ -f "$RESDIR/xel_core/resource.toml" ]; then
        xel_preparer
        xel_locale "$XLOC"
        log "deja installe : xel (empreinte inchangee)"
        return 0
    fi

    fname="$(basename "${url%%\?*}")"
    dest="$CACHE/$fname"
    got=""
    [ -f "$dest" ] && got="$(sha256sum "$dest" | awk '{print $1}')"
    if [ -z "$sha" ] || [ -z "$got" ] || [ "$got" != "$sha" ]; then
        log "telechargement : XEL $url"
        curl -fsSL --retry 3 --max-time 600 -o "$dest.part" "$url" || { rm -f "$dest.part"; log "ERREUR : telechargement XEL impossible"; return 1; }
        mv -f "$dest.part" "$dest" || { log "ERREUR : ecriture cache impossible"; return 1; }
        got="$(sha256sum "$dest" | awk '{print $1}')"
    else
        log "archive en cache : $fname"
    fi
    if [ -n "$sha" ] && [ "$got" != "$sha" ]; then
        log "ERREUR : empreinte XEL differente : attendu $sha, obtenu $got"; return 1
    fi

    X="$TMP/xel"; mkdir -p "$X"
    unzip_to "$dest" "$X" || { log "ERREUR : extraction XEL impossible"; return 1; }
    [ -d "$X/resources" ] || { log "ERREUR : pack XEL sans dossier resources/"; return 1; }

    manifest="$STAMPS/xel.manifest"
    fresh=0
    [ -f "$RESDIR/xel_core/resource.toml" ] || fresh=1
    [ -f "$manifest" ] || fresh=1
    updated=0; kept=0; new=0
    : > "$TMP/xel.manifest.new"

    while IFS= read -r f; do
        [ -n "$f" ] || continue
        rel="${f#$X/resources/}"
        cur="$RESDIR/$rel"
        newsha="$(sha256sum "$f" | awk '{print $1}')"
        if [ ! -f "$cur" ]; then
            mkdir -p "$(dirname "$cur")"; cp -p "$f" "$cur"; new=$((new+1))
        else
            oldsha="$(sha256sum "$cur" | awk '{print $1}')"
            if [ "$oldsha" = "$newsha" ]; then
                :
            elif [ "$fresh" = 1 ] || [ "$oldsha" = "$(awk -v p="$rel" '$2==p {print $1; exit}' "$manifest" 2>/dev/null)" ]; then
                mkdir -p "$(dirname "$cur")"; cp -p "$f" "$cur"; updated=$((updated+1))
            else
                if [ ! -f "$cur.new" ] || [ "$(sha256sum "$cur.new" | awk '{print $1}')" != "$newsha" ]; then
                    cp -p "$f" "$cur.new"; kept=$((kept+1))
                fi
            fi
        fi
        printf '%s  %s\n' "$newsha" "$rel" >> "$TMP/xel.manifest.new"
    done <<EOF2
$(find "$X/resources" -type f 2>/dev/null | sort)
EOF2

    if [ "$fresh" = 1 ]; then
        if [ ! -e "$ROOT/data/db/xel_core.db" ] && [ -d "$X/city/data/db" ]; then
            mkdir -p "$ROOT/data/db"
            cp -n "$X/city/data/db/"*.db "$ROOT/data/db/" && log "XEL : ville et base de depart dans data/db/"
        else
            log "XEL : base deja presente dans data/db/ (conservee)"
        fi
        if [ ! -e "$RESDIR/xel_jobcenter/store.json" ] && [ -f "$X/city/jobcenter.json" ]; then
            cp -n "$X/city/jobcenter.json" "$RESDIR/xel_jobcenter/store.json"
        fi
    fi

    xel_preparer
    xel_locale "$XLOC"

    # manifeste final : empreinte du fichier pose, ou de la version neuve si un .new a ete garde
    : > "$manifest"
    while IFS= read -r rel; do
        [ -n "$rel" ] || continue
        cur="$RESDIR/$rel"
        newsha="$(awk -v p="$rel" '$2==p {print $1; exit}' "$TMP/xel.manifest.new")"
        if [ -f "$cur.new" ] && [ "$(sha256sum "$cur.new" | awk '{print $1}')" = "$newsha" ]; then
            printf '%s  %s\n' "$newsha" "$rel" >> "$manifest"
        elif [ -f "$cur" ]; then
            printf '%s  %s\n' "$(sha256sum "$cur" | awk '{print $1}')" "$rel" >> "$manifest"
        fi
    done <<EOF3
$(awk '{print $2}' "$TMP/xel.manifest.new")
EOF3

    printf '%s|\n' "${sha:-$got}" > "$stamp"
    log "OK : xel -> $new nouveaux, $updated remplaces, $kept modifies gardes (nouvelle version en .new)  (build $BUILD)"
    [ "$kept" = 0 ] || log "XEL : fichiers modifies localement conserves ; comparer les .new puis les supprimer"
    return 0
}

FAIL=0
N=0

# La liste est convertie en lignes ; chaque ligne est traitee dans le shell courant
# (pas de pipe) pour que FAIL et N restent visibles.
while IFS= read -r raw; do
    token="$(printf '%s' "$raw" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
    [ -n "$token" ] || continue
    N=$((N+1))
    if [ "$token" = "xel" ]; then
        xel_install || FAIL=1
        continue
    fi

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
                    # Pas de zip pour cette build (le catalogue suit l'editeur avec du retard) :
                    # prendre le plus recent publie dont la build est <= celle du serveur.
                    alt="$(grep -E "[[:space:]]fastermp-${token}-[0-9]+-[^[:space:]]*\.zip$" "$sf" 2>/dev/null \
                        | sed -nE "s/^([0-9a-f]+)[[:space:]]+fastermp-${token}-([0-9]+)-.*/\2 \1/p" \
                        | awk -v b="$BUILD" '$1+0 <= b+0' | sort -rn | head -1)"
                    if [ -n "$alt" ]; then
                        abuild="${alt%% *}"
                        line="$(grep -E "[[:space:]]fastermp-${token}-${abuild}-[^[:space:]]*\.zip$" "$sf" | head -1)"
                        log "INFO : pas de zip '$token' pour la build $BUILD ; plus recent publie utilise : build $abuild"
                    else
                        log "ATTENTION : '$token' n'a aucun zip du catalogue pour une build <= $BUILD ; saute"
                        FAIL=1
                        continue
                    fi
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
    ver="$sha"
    if printf '%s' "$url" | grep -qE '^https?://github\.com/[^/]+/[^/]+/releases(/latest)?/?$'; then
        repo="$(printf '%s' "$url" | sed -E 's#^https?://github\.com/##; s#/releases.*##')"
        res="$(github_latest "$repo")" || { log "release GitHub illisible pour $repo ; '$token' saute"; FAIL=1; continue; }
        url="${res%% *}"
        sha="${res#* }"
        [ "$sha" = "$url" ] && sha=""
        ver="$sha"
    fi

    # Depot GitHub (https://github.com/<compte>/<depot>) -> archive du dernier commit (HEAD)
    if printf '%s' "$url" | grep -qE '^https?://github\.com/[^/]+/[^/]+/?$'; then
        repo="$(printf '%s' "$url" | sed -E 's#^https?://github\.com/##; s#/$##')"
        csha="$(curl -fsSL --retry 2 --max-time 60 -H 'Accept: application/vnd.github+json' "https://api.github.com/repos/$repo/commits/HEAD" 2>/dev/null | sed -nE 's/^[[:space:]]*"sha": "([0-9a-f]{40})".*/\1/p' | head -1)"
        if [ -z "$csha" ]; then log "commit GitHub illisible pour $repo ; '$token' saute"; FAIL=1; continue; fi
        url="https://github.com/$repo/archive/$csha.zip"
        ver="$csha"
        sha=""
        log "depot GitHub $repo : commit ${csha:0:12}"
    fi

    key="$(printf '%s' "$token" | sha256sum | cut -c1-16)"
    stamp="$STAMPS/$key.ok"
    stamp_ok() { # $1 = version (sha256 ou commit) ; vrai si deja posee et dossiers presents
        [ -f "$stamp" ] && [ "$(cut -d'|' -f1 "$stamp")" = "$1" ] || return 1
        local folders d
        folders="$(cut -d'|' -f2 "$stamp")"
        for d in $folders; do [ -f "$RESDIR/$d/resource.toml" ] || return 1; done
        return 0
    }
    if [ -n "$ver" ] && stamp_ok "$ver"; then
        log "deja installe : $token (version inchangee)"
        continue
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
    if [ -z "$sha" ] && [ -z "$ver" ]; then
        # URL sans empreinte : on prend le contenu tel quel, tamponne par son sha256
        ver="$got"
        if stamp_ok "$ver"; then
            log "deja installe : $token (contenu inchange, sha256 ${got:0:12}...)"
            continue
        fi
        log "empreinte non fournie : contenu telecharge pris tel quel (sha256 $got)"
    fi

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
    printf '%s|%s\n' "$ver" "${installed# }" > "$stamp"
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

#!/bin/bash
# Template : fastermp — installation / mise a jour du serveur dedie FasterMP.
#
# Telecharge l'archive Linux x64 que l'editeur publie sur fastermp.app, verifie
# son empreinte SHA-256 contre le SHA256SUMS.txt publie au meme endroit, puis
# remplace le binaire. Avant de remplacer : sauvegarde de la configuration et
# de l'identite du serveur (cle + certificat) dans Backups/pre-update-*.
# Le dossier resources/ et server.toml ne sont jamais ecrases ici :
# `sixm-server init` ne remplit que ce qui manque.
#
#   fastermp-update.sh [ROOT]     ROOT = dossier de l'instance (defaut : dossier du script)
set -uo pipefail

ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
ROOT="${ROOT%/}"
URL_TAR="https://fastermp.app/downloads/sixm-server-linux-x64.tar.gz"
URL_SUMS="https://fastermp.app/downloads/SHA256SUMS.txt"
BIN="$ROOT/sixm-server/sixm-server"

log() { printf '[fastermp] %s\n' "$*"; }
die() { log "ERREUR : $*"; exit 1; }

TMP="$(mktemp -d /tmp/fastermp-update.XXXXXX)" || die "mktemp impossible"
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$ROOT" || die "impossible de creer $ROOT"

old_ver="nouveau"
old_sha=""
if [ -x "$BIN" ]; then
    old_ver="$("$BIN" --version 2>/dev/null | head -1)"
    [ -n "$old_ver" ] || old_ver="build inconnue"
    old_sha="$(sha256sum "$BIN" | awk '{print $1}')"
fi

log "telechargement de $URL_TAR"
curl -fsSL --retry 3 --max-time 600 -o "$TMP/sixm.tar.gz" "$URL_TAR" || die "telechargement de l'archive impossible"
curl -fsSL --retry 3 --max-time 120 -o "$TMP/SHA256SUMS.txt" "$URL_SUMS" || die "telechargement de SHA256SUMS.txt impossible"

want="$(grep -E '[[:space:]]sixm-server-linux-x64\.tar\.gz$' "$TMP/SHA256SUMS.txt" | awk '{print $1}' | head -1)"
[ -n "$want" ] || die "aucune empreinte publiee pour sixm-server-linux-x64.tar.gz dans SHA256SUMS.txt"
got="$(sha256sum "$TMP/sixm.tar.gz" | awk '{print $1}')"
[ "$want" = "$got" ] || die "empreinte de l'archive differente : attendu $want, obtenu $got"
log "archive verifiee : sha256 $got ($(stat -c %s "$TMP/sixm.tar.gz") o)"

tar -xzf "$TMP/sixm.tar.gz" -C "$TMP" || die "extraction de l'archive impossible"
NEW="$TMP/sixm-server/sixm-server"
[ -f "$NEW" ] || die "l'archive ne contient pas sixm-server/sixm-server"
chmod 755 "$NEW"
new_ver="$("$NEW" --version 2>/dev/null | head -1)"
[ -n "$new_ver" ] || die "le binaire extrait ne repond pas a --version"
new_sha="$(sha256sum "$NEW" | awk '{print $1}')"
log "archive : $new_ver"

if [ -n "$old_sha" ] && [ "$old_sha" = "$new_sha" ]; then
    log "deja a jour : le binaire installe est identique ($new_ver)"
else
    if [ -f "$BIN" ]; then
        stamp="$(date +%Y%m%d-%H%M%S)"
        bnum="$(printf '%s' "$old_ver" | sed -nE 's/.*build ([0-9]+).*/\1/p')"
        [ -n "$bnum" ] && ov="build$bnum" || ov="inconnu"
        BK="$ROOT/Backups/pre-update-$ov-$stamp"
        mkdir -p "$BK" || die "impossible de creer $BK"
        copied=""
        for f in server.toml admins.txt permissions.txt names.txt sixm-server.key sixm-server.cert sixm-server.cert.key; do
            if [ -f "$ROOT/$f" ]; then
                cp -a "$ROOT/$f" "$BK/" || die "sauvegarde de $f impossible"
                copied="$copied $f"
            fi
        done
        if [ -d "$ROOT/data" ]; then
            cp -a "$ROOT/data" "$BK/" || die "sauvegarde de data/ impossible"
            copied="$copied data/"
        fi
        log "sauvegarde avant mise a jour : $BK ->${copied}"
        cp -a "$BIN" "$BIN.old" 2>/dev/null || true
    fi
    mkdir -p "$ROOT/sixm-server" || die "impossible de creer $ROOT/sixm-server"
    cp -f "$NEW" "$BIN.new" || die "copie du nouveau binaire impossible"
    chmod 755 "$BIN.new" || die "chmod du nouveau binaire impossible"
    mv -f "$BIN.new" "$BIN" || die "remplacement du binaire impossible"
    log "binaire installe : $BIN  ($old_ver -> $new_ver)"
fi

if [ ! -f "$ROOT/server.toml" ]; then
    log "premiere installation : sixm-server init (server.toml, admins.txt, permissions.txt, resources/)"
    ( cd "$ROOT" && "$BIN" init >/dev/null ) || die "sixm-server init a echoue"
fi

log "termine : $("$BIN" --version 2>/dev/null | head -1)"

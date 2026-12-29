#!/bin/bash
# Template : fastermp — installation / mise a jour du serveur dedie FasterMP.
#
# Telecharge l'archive Linux x64 publiee sur fastermp.app et verifie :
#   1. la SIGNATURE ed25519 de update.json (cle publique FasterMP, openssl) ;
#   2. l'empreinte SHA-256 de l'archive (SHA256SUMS.txt du site) ;
#   3. l'empreinte SHA-256 du binaire extrait contre update.json signe ; sans
#      openssl, repli sur SHA256SUMS.txt (HTTPS non signe) ;
#   4. que le binaire repond (--version = build annoncee) et que --check-config
#      passe sur le server.toml et les ressources en place.
# Avant de remplacer : sauvegarde de la configuration, de l'identite et de data/
# dans Backups/pre-update-* ; les 3 dernieres sauvegardes sont conservees.
# Le dossier resources/ et server.toml ne sont jamais ecrases ici :
# `sixm-server init` ne remplit que ce qui manque.
#
#   fastermp-update.sh [ROOT]     ROOT = dossier de l'instance (defaut : dossier du script)
set -uo pipefail

ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
ROOT="${ROOT%/}"
URL_TAR="https://fastermp.app/downloads/sixm-server-linux-x64.tar.gz"
URL_SUMS="https://fastermp.app/downloads/SHA256SUMS.txt"
URL_UPD="https://fastermp.app/downloads/update.json"
URL_SIG="https://fastermp.app/downloads/update.sig"
PUBKEY_ED25519="4ff860b1fac61cad8bddc5d74929ec740df2a81506e20d71ad8309efe26e0377"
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

# --- metadonnees signees (cle ed25519 de FasterMP) ---------------------------
signed=0
signed_build=""
signed_bin_sha=""
if command -v openssl >/dev/null 2>&1 \
   && curl -fsSL --retry 2 --max-time 60 -o "$TMP/update.json" "$URL_UPD" \
   && curl -fsSL --retry 2 --max-time 60 -o "$TMP/update.sig" "$URL_SIG"; then
    sig="$(tr -d '[:space:]' < "$TMP/update.sig")"
    if printf '%s' "$sig" | grep -qE '^[0-9a-fA-F]{128}$'; then
        unhex() { printf '%b' "$(sed 's/../\\x&/g' <<<"$1")"; }
        unhex "$sig" > "$TMP/sig.bin"
        unhex "302a300506032b6570032100$PUBKEY_ED25519" > "$TMP/key.der"
        if openssl pkeyutl -verify -pubin -inkey "$TMP/key.der" -keyform DER -rawin \
             -in "$TMP/update.json" -sigfile "$TMP/sig.bin" >/dev/null 2>&1; then
            signed=1
            info="$(tr -d '[:space:]' < "$TMP/update.json")"
            signed_build="$(grep -oE '"build":[0-9]+' <<<"$info" | head -1 | cut -d: -f2)"
            signed_bin_sha="$(grep -oE '"sixm-server-linux-x86_64":"[0-9a-f]{64}"' <<<"$info" | cut -d'"' -f4 | head -1)"
            log "update.json : signature ed25519 verifiee (build $signed_build)"
        else
            log "ATTENTION : signature de update.json invalide ; ignoree (repli sur SHA256SUMS.txt)"
        fi
    else
        log "ATTENTION : update.sig illisible ; repli sur SHA256SUMS.txt"
    fi
else
    log "openssl absent ou update.json/update.sig injoignables ; repli sur SHA256SUMS.txt (non signe)"
fi

want="$(grep -E '[[:space:]]sixm-server-linux-x64\.tar\.gz$' "$TMP/SHA256SUMS.txt" | awk '{print $1}' | head -1)"
[ -n "$want" ] || die "aucune empreinte publiee pour sixm-server-linux-x64.tar.gz dans SHA256SUMS.txt"
got="$(sha256sum "$TMP/sixm.tar.gz" | awk '{print $1}')"
[ "$want" = "$got" ] || die "empreinte de l'archive differente : attendu $want, obtenu $got"
log "archive verifiee : sha256 $got ($(stat -c %s "$TMP/sixm.tar.gz") o)"

tar -xzf "$TMP/sixm.tar.gz" -C "$TMP" || die "extraction de l'archive impossible"
NEW="$TMP/sixm-server/sixm-server"
[ -f "$NEW" ] || die "l'archive ne contient pas sixm-server/sixm-server"
chmod 755 "$NEW"

new_sha="$(sha256sum "$NEW" | awk '{print $1}')"
if [ -n "$signed_bin_sha" ]; then
    [ "$signed_bin_sha" = "$new_sha" ] || die "binaire extrait different de update.json signe : attendu $signed_bin_sha, obtenu $new_sha"
    log "binaire verifie contre update.json signe : sha256 $new_sha"
else
    ref="$(grep -E '[[:space:]]sixm-server-linux-x86_64$' "$TMP/SHA256SUMS.txt" | awk '{print $1}' | head -1)"
    if [ -n "$ref" ]; then
        [ "$ref" = "$new_sha" ] || die "binaire extrait different de SHA256SUMS.txt : attendu $ref, obtenu $new_sha"
        log "binaire verifie contre SHA256SUMS.txt (non signe) : sha256 $new_sha"
    fi
fi

new_ver="$("$NEW" --version 2>/dev/null | head -1)"
[ -n "$new_ver" ] || die "le binaire extrait ne repond pas a --version"
log "archive : $new_ver"
if [ -n "$signed_build" ]; then
    new_build="$(printf '%s' "$new_ver" | sed -nE 's/.*build ([0-9]+).*/\1/p')"
    [ "$new_build" = "$signed_build" ] || die "build annoncee $signed_build, binaire $new_build"
fi

if [ -n "$old_sha" ] && [ "$old_sha" = "$new_sha" ]; then
    log "deja a jour : le binaire installe est identique ($new_ver)"
else
    # le nouveau binaire doit accepter la configuration et les ressources en place
    if [ -f "$ROOT/server.toml" ]; then
        cfg_out="$(cd "$ROOT" && timeout 60 "$NEW" --check-config 2>&1)" || {
            printf '%s\n' "$cfg_out" | tail -5
            die "le nouveau binaire refuse server.toml / les ressources de l'instance ; rien n'est remplace"
        }
        log "check-config OK : $cfg_out"
    fi
    if [ -f "$BIN" ]; then
        stamp="$(date +%Y%m%d-%H%M%S)"
        bnum="$(printf '%s' "$old_ver" | sed -nE 's/.*build ([0-9]+).*/\1/p')"
        [ -n "$bnum" ] && ov="build$bnum" || ov="inconnu"
        BK="$ROOT/Backups/pre-update-$ov-$stamp"
        mkdir -p "$BK" || die "impossible de creer $BK"
        copied=""
        for f in server.toml admins.txt permissions.txt names.txt whitelist-enabled.json whitelist.json sixm-server.key sixm-server.cert sixm-server.cert.key; do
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
        # ne garder que les 3 dernieres sauvegardes pre-update
        ls -1dt "$ROOT"/Backups/pre-update-* 2>/dev/null | tail -n +4 | while IFS= read -r old_bk; do
            rm -rf -- "$old_bk" && log "ancienne sauvegarde supprimee : $old_bk"
        done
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

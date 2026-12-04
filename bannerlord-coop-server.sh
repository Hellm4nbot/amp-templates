#!/bin/bash
# AMP Co-op runtime. Le serveur dedie est installe depuis l archive publiee avec
# la release Coop ; aucun compte Steam n est necessaire.
set +x
set -euo pipefail
umask 077
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
# Greffon : archives de mods a poser et liste des modules a charger.
MODS_ARCHIVE=${MODS_ARCHIVE:-}
EXTRA_MODULES=${EXTRA_MODULES:-}

# Repli par fichier : les reglages d AMP3 n arrivent pas dans les etapes
# d Update (l environnement de l application n y est pas pose), et pas toujours
# au Start pour les champs ajoutes apres la creation de l instance. Chaque
# archive peut donc venir d un fichier dans data/, depose par l onglet Fichiers :
# server-archive.txt, bins.txt, saves.txt, mods.txt.
repli_fichier() {
    local valeur=$1 fichier=$2
    if [[ -z "$valeur" || "$valeur" == *'{{'* ]]; then
        [[ -s "$fichier" ]] && tr '\n' ';' < "$fichier" | sed 's/^;;*//; s/;;*$//'
        return 0
    fi
    printf '%s' "$valeur"
}
MODS_ARCHIVE=$(repli_fichier "${MODS_ARCHIVE:-}" "$ROOT/data/mods.txt")
SERVER_ARCHIVE=$(repli_fichier "${SERVER_ARCHIVE:-}" "$ROOT/data/server-archive.txt")
GAME_BINS_ARCHIVE=$(repli_fichier "${GAME_BINS_ARCHIVE:-}" "$ROOT/data/bins.txt")
SAVES_ARCHIVE=$(repli_fichier "${SAVES_ARCHIVE:-}" "$ROOT/data/saves.txt")

# Recupere une archive : URL distante, ou fichier simplement depose dans data/
# (une archive de 3 Mo n a pas besoin d etre hebergee pour arriver ici).
recuperer_fichier() {
    local src=$1 dest=$2 local f
    src=${src#file://}
    case "$src" in
        http://*|https://*)
            curl -fL --retry 5 --retry-delay 5 -C - -o "$dest" "$src" ;;
        *)
            f=$src
            [[ -f "$f" ]] || f="$ROOT/data/$(basename -- "$src")"
            [[ -f "$f" ]] || return 1
            cp -f -- "$f" "$dest" ;;
    esac
}

# Trace des reglages recus, au demarrage seulement : dans une etape d Update
# l environnement n est pas pose, tout y apparaitrait a zero.
tracer_reglages() {
    local bins=${GAME_BINS_ARCHIVE:-} saves=${SAVES_ARCHIVE:-} srv=${SERVER_ARCHIVE:-}
    printf '[coop] reglages recus : modules=%s mods=%s bins=%s saves=%s serveur=%s caracteres\n' \
        "${#EXTRA_MODULES}" "${#MODS_ARCHIVE}" "${#bins}" "${#saves}" "${#srv}" >&2
}

# Le panneau est la source des reglages ; les fichiers de data/ n en sont que
# le cache. AMP ne transmet rien pendant l Update, donc on recopie ici ce qu on
# vient de recevoir : la prochaine Update lira ces fichiers au lieu de repartir
# de zero. Un champ vide ne touche a rien, il ne peut donc pas effacer un cache.
memoriser_reglages() {
    local paire cle valeur fichier
    for paire in "mods:$MODS_ARCHIVE" "bins:$GAME_BINS_ARCHIVE" \
                 "saves:$SAVES_ARCHIVE" "server-archive:$SERVER_ARCHIVE"; do
        cle=${paire%%:*}
        valeur=${paire#*:}
        fichier="$ROOT/data/$cle.txt"
        [[ -n "$valeur" ]] || continue
        # Meme regle que la pose : une URL d exemple n entre pas dans le cache,
        # et un champ qui n en contient que laisse le cache intact.
        printf '%s' "$valeur" | tr ';' '\n' | sed '/^$/d' \
            | grep -v -e '://exemple' -e 'example\.com' -e 'example\.org' > "$fichier.tmp" || true
        [[ -s "$fichier.tmp" ]] && mv -f -- "$fichier.tmp" "$fichier"
        rm -f -- "$fichier.tmp"
    done
}

die() { printf '[coop] ERROR: %s\n' "$*" >&2; exit 1; }
# Decodage des %XX d une URL, sans outil externe : printf %b interprete les
# sequences \xNN.
urldecode() {
    local s=${1//\\/}
    printf -v s '%b' "${s//%/\\x}"
    printf '%s' "$s"
}

log() { printf '[coop] %s\n' "$*"; }

settings() {
    mkdir -p -- "$ROOT/data"
    if [[ ! -f "$ROOT/data/server-config.json" ]]; then
        printf '%s\n' '{"port":4200,"saveName":"saveauto1","autosaveMinutes":5,"password":"","logFile":true,"steam":false}' > "$ROOT/data/server-config.json"
    fi
    chmod 600 "$ROOT/data/server-config.json"
    jq -e 'type == "object" and
      ((.saveName // "saveauto1") | type == "string" and test("^[A-Za-z0-9_-]{1,80}$")) and
      ((.autosaveMinutes // 5) | type == "number" and floor == . and . >= 1 and . <= 1440) and
      ((has("steam") | not) or (.steam | type == "boolean")) and
      ((has("password") | not) or (.password | type == "string"))' \
      "$ROOT/data/server-config.json" >/dev/null || die 'Invalid data/server-config.json; check save name, autosave, steam flag and password type'
}

on_9p_share() {
    [[ "$(stat -f -c %T "$ROOT" 2>/dev/null)" == v9fs ]]
}

# On Windows hosts the instance folder is a Docker Desktop 9p share, which is
# too slow for building and running a Wine prefix. Keep the prefix in container
# storage there; it is rebuilt automatically when the container is recreated.
wine_prefix() {
    if on_9p_share; then echo /tmp/amp-coop-wine; else printf '%s\n' "$ROOT/.wine"; fi
}

# Telechargement du serveur dedie depuis l archive publiee avec la release Coop.
# C est la source qui va vite : le paquet est servi par leur CDN, sa version est
# explicite dans le reglage, et son empreinte est verifiee. L atelier Steam, que
# le template amont utilisait, reste lent a se mettre a jour.
# Archive par defaut : celle de la release 0.1.8. Le reglage « Server archive »
# la remplace ; s il est vide — instance creee avant l ajout du reglage, champ
# jamais enregistre, variable non substituee — on retombe sur cette valeur plutot
# que d echouer, sinon un Update neuf ne peut jamais aboutir.
ARCHIVE_DEFAUT='https://pub-c80efa34191141fd803f8508e025f726.r2.dev/release/v0.1.8/BannerlordCoop-DedicatedServer-Win64-v0.1.8.7z|2a001ef0bf8ded39a7deb9f315fd7a8f7deccefb588f12feba0c1182eb5421ca'
RUN_SERVER_ARCHIVE=${SERVER_ARCHIVE:-}
case "$RUN_SERVER_ARCHIVE" in
    ''|*'{{'*) RUN_SERVER_ARCHIVE="$ARCHIVE_DEFAUT" ;;
esac

fetch() {
    [[ -n "${RUN_SERVER_ARCHIVE:-}" ]] || die 'Reglage « Server archive » vide : renseigne l URL de l archive du serveur dedie'
    local url sha='' nom cache tmp src
    url=${RUN_SERVER_ARCHIVE%%|*}
    url=$(printf '%s' "$url" | sed 's/^[[:space:];]*//; s/[[:space:];]*$//')
    [[ "$RUN_SERVER_ARCHIVE" == *'|'* ]] && sha=$(printf '%s' "${RUN_SERVER_ARCHIVE#*|}" | tr 'A-Z' 'a-z' | tr -d '[:space:]')
    nom=$(basename -- "${url%%\?*}")
    [[ -n "$nom" && "$nom" != '.' ]] || die 'Nom d archive illisible dans le reglage « Server archive »'
    cache="$ROOT/.server-archive"
    mkdir -p -- "$cache"
    command -v 7z >/dev/null || die '7z absent du conteneur : verifie Meta.ExtraContainerPackages (p7zip-full)'
    if [[ -s "$cache/$nom" ]] && { [[ -z "$sha" ]] || [[ "$(sha256sum "$cache/$nom" | cut -d' ' -f1)" == "$sha" ]]; }; then
        log "archive du serveur deja telechargee : $nom"
    else
        log "telechargement du serveur : $nom"
        curl -fL --retry 5 --retry-delay 5 -C - -o "$cache/$nom.part" "$url" \
            || die "telechargement du serveur impossible : $url"
        if [[ -n "$sha" ]] && [[ "$(sha256sum "$cache/$nom.part" | cut -d' ' -f1)" != "$sha" ]]; then
            rm -f -- "$cache/$nom.part"
            die "empreinte incorrecte pour $nom : le fichier a change de version, mets a jour le reglage"
        fi
        mv -f -- "$cache/$nom.part" "$cache/$nom"
    fi
    # L extraction est mise en cache par empreinte : sans cela chaque Update
    # redepliait 2,5 Go alors que l archive n avait pas change.
    local empreinte extrait
    empreinte=$(sha256sum "$cache/$nom" | cut -d' ' -f1)
    extrait="$cache/extrait-${empreinte:0:12}"
    # Le temoin d extraction vit a cote du dossier, pas dedans : sinon il compte
    # comme une entree et la recherche du dossier d enveloppe descend trop loin.
    if [[ -f "$extrait.ok" ]]; then
        log "extraction deja faite : ${empreinte:0:12}"
    else
        rm -rf -- "$extrait" "$extrait.ok"
        tmp=$(mktemp -d "$cache/x.XXXXXX")
        log 'extraction du serveur'
        7z x -y -o"$tmp" "$cache/$nom" >/dev/null || { rm -rf -- "$tmp"; die "extraction de $nom impossible"; }
        mv -f -- "$tmp" "$extrait" && : > "$extrait.ok"
    fi
    src="$extrait"
    while [[ $(find "$src" -mindepth 1 -maxdepth 1 | wc -l) -eq 1 ]] \
          && [[ -d "$(find "$src" -mindepth 1 -maxdepth 1 | head -1)" ]]; do
        src=$(find "$src" -mindepth 1 -maxdepth 1 | head -1)
    done
    [[ -f "$src/engine/dotnet/dotnet.exe" ]] || die 'archive inattendue : engine/dotnet/dotnet.exe absent'
    # Rien a repoaser si le serveur porte deja la meme archive et que la liste de
    # mods n a pas bouge : une liste modifiee, elle, impose une remise a plat
    # pour que les modules retires disparaissent vraiment.
    if [[ -f "$ROOT/server/.amp-coop-sha" ]] && [[ "$(cat "$ROOT/server/.amp-coop-sha")" == "$empreinte" ]] \
       && [[ -f "$ROOT/server/.amp-coop-mods" ]] && [[ "$(cat "$ROOT/server/.amp-coop-mods")" == "${MODS_ARCHIVE:-}" ]]; then
        log "serveur deja en place, rien a refaire : $nom"
        return 0
    fi
    stage_server "$src"
    printf '%s' "$empreinte" > "$ROOT/server/.amp-coop-sha"
    log "serveur en place : $nom"
}

stage_server() {
    local game=$1 target="$ROOT/server"
    # This is a disposable copy of application files, never the persistent data
    # directory. Refuse symlinks/unmanaged destinations before deleting anything.
    [[ ! -L "$target" ]] || die 'Refusing a symlink as staged server directory'
    if [[ -e "$target" && ! -f "$target/.amp-coop-managed" ]]; then
        die 'server/ is not managed by this template; move it aside before Update'
    fi
    mkdir -p -- "$target"
    touch "$target/.amp-coop-managed"
    rm -f -- "$target/.amp-coop-ready"
    find "$target" -mindepth 1 -maxdepth 1 ! -name .amp-coop-managed -exec rm -rf -- {} +
    cp -a -- "$game/." "$target/"
    [[ -f "$target/engine/dotnet/dotnet.exe" ]] || die 'Staged .NET engine is missing'
    touch "$target/.amp-coop-ready"
}

check_port() {
    local port=$1
    [[ "$port" =~ ^[0-9]+$ ]] || die "Port invalide : $port"
    (( 10#$port >= 1 && 10#$port <= 65535 )) || die "Port hors bornes : $port"
}

prepare_config() {
    local port=$1 data="$ROOT/data" temporary old
    check_port "$port"
    settings
    mkdir -p -- "$data"
    old="$data/server-config.json"
    # AMP maps settings directly into this file. Only normalize engine defaults
    # and the allocated port; never replace UI settings from a second file.
    temporary=$(mktemp "$data/.server-config.XXXXXX")
    # SAVE_NAME force la campagne : indispensable pour tester une nouveaute sans
    # toucher la partie en cours. Sans elle, un essai charge la sauvegarde de
    # production et l ecrase a l autosave (« Forcing load anyway »).
    if [[ -n "${SAVE_NAME:-}" ]]; then
        [[ "$SAVE_NAME" =~ ^[A-Za-z0-9_-]{1,80}$ ]] || die "SAVE_NAME invalide : $SAVE_NAME"
        jq --arg n "$SAVE_NAME" '.saveName = $n' "$old" > "$temporary" && mv -f -- "$temporary" "$old"
        chmod 600 "$old"
        temporary=$(mktemp "$data/.server-config.XXXXXX")
        log "campagne forcee par l environnement : $SAVE_NAME"
    fi
    if ! jq --argjson port "$port" '
      . + {port:$port, saveName:(.saveName // "saveauto1"),
        autosaveMinutes:(.autosaveMinutes // 5), logFile:true, steam:(.steam // false),
        password:(.password // "")}
      ' "$old" > "$temporary"; then
        rm -f -- "$temporary"
        die 'Invalid JSON configuration; existing server-config.json was preserved'
    fi
    chmod 600 "$temporary"
    mv -f -- "$temporary" "$old"
}

# Sauvegardes fournies par URL : un ou plusieurs elements separes par des
# points-virgules, chaque element « URL » ou « URL|sha256 ». Un .sav est pose
# tel quel, une archive est ouverte et tous ses .sav sont poses. Aucune
# sauvegarde existante n est ecrasee : c est la partie en cours du serveur.
poser_sauvegardes() {
    local liste=${SAVES_ARCHIVE:-} entree url sha nom cible cache tmp f
    [[ -n "$liste" && "$liste" != *'{{'* ]] || return 0
    cible="$ROOT/data/Game Saves"
    mkdir -p -- "$cible"
    cache="$ROOT/.saves-cache"
    mkdir -p -- "$cache"
    local IFS=';'
    for entree in $liste; do
        entree=$(printf '%s' "$entree" | tr -d '[:space:]')
        [[ -n "$entree" ]] || continue
        url=${entree%%|*}
        sha=''
        [[ "$entree" == *'|'* ]] && sha=$(printf '%s' "${entree#*|}" | tr 'A-Z' 'a-z')
        nom=$(urldecode "$(basename -- "${url%%\?*}")")
        [[ -n "$nom" ]] || { log 'sauvegarde : entree illisible, ignoree'; continue; }
        if [[ "$nom" == *.sav ]]; then
            if [[ -f "$cible/$nom" ]]; then
                log "sauvegarde deja en place, conservee : $nom"
                continue
            fi
            curl -fL --retry 3 --retry-delay 5 -C - -o "$cache/$nom.part" "$url" \
                || { log "sauvegarde : telechargement impossible : $nom"; continue; }
            if [[ -n "$sha" ]] && [[ "$(sha256sum "$cache/$nom.part" | cut -d' ' -f1)" != "$sha" ]]; then
                rm -f -- "$cache/$nom.part"
                log "sauvegarde : empreinte incorrecte, ignoree : $nom"
                continue
            fi
            mv -f -- "$cache/$nom.part" "$cible/$nom"
            log "sauvegarde posee : $nom"
            continue
        fi
        if [[ ! -f "$cache/$nom" ]]; then
            curl -fL --retry 3 --retry-delay 5 -C - -o "$cache/$nom.part" "$url" \
                || { log "sauvegarde : telechargement impossible : $nom"; continue; }
            mv -f -- "$cache/$nom.part" "$cache/$nom"
        fi
        tmp=$(mktemp -d "$cache/x.XXXXXX")
        if [[ "$nom" == *.zip ]] && command -v unzip >/dev/null; then
            unzip -q -o "$cache/$nom" -d "$tmp" >/dev/null 2>&1 ||                 { rm -rf -- "$tmp"; log "sauvegarde : archive illisible : $nom"; continue; }
        else
            7z x -y -o"$tmp" "$cache/$nom" >/dev/null || \
                { rm -rf -- "$tmp"; log "sauvegarde : archive illisible : $nom"; continue; }
        fi
        while IFS= read -r f; do
            nom=$(basename -- "$f")
            if [[ -f "$cible/$nom" ]]; then
                log "sauvegarde deja en place, conservee : $nom"
            else
                cp -a -- "$f" "$cible/$nom"
                log "sauvegarde posee : $nom"
            fi
        done < <(find "$tmp" -type f -name '*.sav')
        rm -rf -- "$tmp"
    done
}

# Binaires de plateforme des modules du jeu. Le colis serveur du CDN ne les
# contient pas (Modules/Native/bin est absent) : sans eux le moteur s arrete sur
# « Cannot find ..\..\Modules\Native\bin\Win64_Shipping_Server\
# TaleWorlds.MountAndBlade.Platform.PC.dll ». L archive fournie porte des chemins
# Modules/<module>/bin/Win64_Shipping_Server/... et se depose telle quelle dans
# server/engine/.
poser_binaires() {
    [[ -n "${GAME_BINS_ARCHIVE:-}" && "${GAME_BINS_ARCHIVE:-}" != *'{{'* ]] || return 0
    local liste=$GAME_BINS_ARCHIVE entree url sha nom cache tmp f rel m
    [[ -d "$ROOT/server/engine" ]] || { log 'binaires : server/engine absent, pose ignoree'; return 0; }
    cache="$ROOT/.bins-cache"
    mkdir -p -- "$cache"
    local IFS=';'
    for entree in $liste; do
        entree=$(printf '%s' "$entree" | tr -d '[:space:]')
        [[ -n "$entree" ]] || continue
        url=${entree%%|*}
        sha=''
        [[ "$entree" == *'|'* ]] && sha=$(printf '%s' "${entree#*|}" | tr 'A-Z' 'a-z')
        nom=$(urldecode "$(basename -- "${url%%\?*}")")
        if [[ ! -s "$cache/$nom" ]]; then
            log "binaires : telechargement de $nom"
            recuperer_fichier "$url" "$cache/$nom.part" \
                || { rm -f -- "$cache/$nom.part"; log "binaires : archive introuvable : $nom"; continue; }
            if [[ -n "$sha" ]] && [[ "$(sha256sum "$cache/$nom.part" | cut -d' ' -f1)" != "$sha" ]]; then
                rm -f -- "$cache/$nom.part"
                log "binaires : empreinte incorrecte, ignore : $nom"
                continue
            fi
            mv -f -- "$cache/$nom.part" "$cache/$nom"
        fi
        tmp=$(mktemp -d "$cache/x.XXXXXX")
        case "$nom" in
            *.zip) python3 -c 'import sys,zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])' "$cache/$nom" "$tmp" \
                       || { rm -rf -- "$tmp"; log "binaires : archive illisible : $nom"; continue; } ;;
            *)     7z x -y -o"$tmp" "$cache/$nom" >/dev/null \
                       || { rm -rf -- "$tmp"; log "binaires : archive illisible : $nom"; continue; } ;;
        esac
        if [[ -d "$tmp/Modules" ]]; then
            while IFS= read -r f; do
                rel=${f#"$tmp/"}
                mkdir -p -- "$(dirname -- "$ROOT/server/engine/$rel")"
                cp -f -- "$f" "$ROOT/server/engine/$rel"
            done < <(find "$tmp/Modules" -type f)
            log "binaires poses : $(basename -- "$nom")"
        elif [[ -d "$tmp/bin" ]]; then
            m=$(basename -- "$nom"); m="${m%.*}"
            mkdir -p -- "$ROOT/server/engine/Modules/$m/bin"
            cp -a -- "$tmp/bin/." "$ROOT/server/engine/Modules/$m/bin/"
            log "binaires poses : $m"
        else
            log "binaires : aucune arborescence Modules/ ou bin/ dans $nom"
        fi
        rm -rf -- "$tmp"
    done
}

prepare() {
    local port=$1 expected=$2 game="$ROOT/server" data name mid binary
    check_port "$port"
    for binary in wine wineboot wineserver xvfb-run socat timeout; do
        command -v "$binary" >/dev/null || die "Missing container dependency: $binary"
    done
    [[ -f "$game/.amp-coop-managed" && -f "$game/.amp-coop-ready" && -f "$game/engine/dotnet/dotnet.exe" ]] || die 'Complete Update to stage the server before Start'
    activer_binaryformatter
    prepare_config "$port"
    # Le pont ne depend pas des archives de mods : meme sans mods.txt renseigne,
    # DedicatedServer.IGCoopCompat doit recevoir 0Harmony et la pile MonoMod.
    poser_pile_harmony
    data="$ROOT/data"
    name=$(jq -r '.saveName // "saveauto1"' "$data/server-config.json")
    mkdir -p -- "$data/Game Saves"
    poser_sauvegardes
    if [[ ! -f "$data/Game Saves/$name.sav" ]]; then
        cp -- "$game/server-data/Game Saves/default_new_game.sav" "$data/Game Saves/$name.sav"
    fi
    WINEPREFIX=$(wine_prefix)
    export WINEPREFIX WINEARCH=win64 WINEDEBUG=-all WINEDLLOVERRIDES='mshtml='
    # The marker is written only after a complete initialization, so a prefix
    # left behind by an interrupted wineboot is rebuilt instead of reused.
    if [[ ! -f "$WINEPREFIX/.amp-coop-prefix-ok" || ! -f "$WINEPREFIX/system.reg" ]]; then
        [[ ! -L "$WINEPREFIX" ]] || die 'Refusing a symlink as Wine prefix'
        rm -rf -- "$WINEPREFIX"
        # Wine won't create a prefix inside a folder it doesn't own, such as /tmp.
        mkdir -p -m 700 -- "$WINEPREFIX"
        if ! timeout 900 xvfb-run -a wineboot -i; then
            wineserver -k || true
            rm -rf -- "$WINEPREFIX"
            die 'Wine prefix initialization failed'
        fi
        timeout 15 wineserver -k || true
        timeout 15 wineserver -w || true
        [[ -f "$WINEPREFIX/system.reg" ]] || die 'Wine registry missing after initialization'
        touch "$WINEPREFIX/.amp-coop-prefix-ok"
    fi
    mid=$(sed -n 's/.*<Id[[:space:]]*value="\([A-Za-z0-9_.-]*\)".*/\1/p' "$game/engine/Modules/Coop/SubModule.xml" | head -n 1)
    [[ "$mid" =~ ^[A-Za-z0-9_.-]+$ ]] || die 'Cannot read Coop module Id'
    # AMP passe {{CoopModuleId}} ; sur une instance creee avant ce reglage la
    # valeur arrive vide, et l ancien controle bloquait le demarrage pour rien.
    if [[ -z "$expected" || "$expected" == *'{{'* ]]; then
        expected=$mid
        log "CoopModuleId non transmis par AMP : module installe utilise ($mid)"
    fi
    [[ "$expected" =~ ^[A-Za-z0-9_.-]+$ && "$mid" == "$expected" ]] \
        || die "Installed module is $mid; CoopModuleId du template vaut $expected"
    poser_mods
    poser_binaires
    log 'Pre-start preparation complete; AMP will launch the engine directly'
}

# Preserve every original console line. The additional AMP-Coop lines translate
# full @DS@ rosters into the individual events GenericModule understands.

# Pose les mods fournis par URL dans server/engine/Modules. Le dossier server/
# est reconstruit a chaque Update : cette pose a donc lieu a chaque preparation,
# juste apres la copie, et jamais par-dessus une installation utilisateur.
# Entrees separees par des points-virgules, chaque entree URL ou URL|sha256.
# Installe les modules du depot dans server/engine/Modules par liens durs :
# instantane meme pour l armurerie, et une remise a plat de server/ ne coute
# qu une installation, pas une extraction.
# Les modules compiles pour le client (CustomBattle, StoryMode, contenu)
# referencent des assemblies d interface (View, GauntletUI, TwoDimension) que le
# paquet serveur ne fournit pas : le module echoue au chargement des types. Le
# module Coop, lui, les embarque — meme build, on les recopie dans les modules
# qui les demandent mais ne les ont pas.
# Le pont Improved Garrisons <-> Coop (DedicatedServer.IGCoopCompat) exige
# 0Harmony et la pile MonoMod. Trois contraintes mesurees :
#  - 0Harmony doit etre dans SON dossier, et nulle part ailleurs : l hote Coop
#    charge les modules par nom simple et refuse deux assemblies de meme nom ;
#  - MonoMod/Mono.Cecil doivent etre les builds net8.0, ceux livres avec Harmony
#    sont net472 et meurent sur ILGenerator.MarkSequencePoint ;
#  - trouves sur nuget.org, donc reproductibles sans compte.
poser_pile_harmony() {
    local chaine="*${EXTRA_MODULES:-}*"
    [[ "$chaine" == *DedicatedServer.IGCoopCompat* ]] || return 0
    local M="$ROOT/server/engine/Modules"
    local cible="$M/DedicatedServer.IGCoopCompat/bin/Win64_Shipping_Server"
    [[ -d "$cible" ]] || return 0
    local src
    for src in "$M/Bannerlord.Harmony/bin/Win64_Shipping_Server/0Harmony.dll" \
               "$ROOT/mods/Bannerlord.Harmony/bin/Win64_Shipping_Server/0Harmony.dll"; do
        if [[ -f "$src" ]]; then
            cp -f -- "$src" "$cible/0Harmony.dll"
            log "pont IG : 0Harmony pose depuis $(basename -- "$(dirname -- "$(dirname -- "$src")")")"
            break
        fi
    done
    # MonoMod/Mono.Cecil en net8.0 : ceux livres avec Harmony sont net472 et
    # meurent sur ILGenerator.MarkSequencePoint. Servis par le depot du modele,
    # donc sans compte ni limite d API.
    local base="https://raw.githubusercontent.com/Hellm4nbot/amp-templates/main/libs"
    local cache="$ROOT/.nuget-cache" nom f
    mkdir -p -- "$cache"
    for nom in MonoMod.Core.dll MonoMod.Iced.dll MonoMod.Utils.dll MonoMod.ILHelpers.dll \
               MonoMod.Backports.dll Mono.Cecil.dll Mono.Cecil.Rocks.dll \
               Mono.Cecil.Mdb.dll Mono.Cecil.Pdb.dll; do
        f="$cache/$nom"
        if [[ ! -s "$f" ]]; then
            curl -fsSL --retry 3 -o "$f.part" "$base/$nom" \
                || { rm -f -- "$f.part"; log "pont IG : $nom indisponible"; continue; }
            mv -f -- "$f.part" "$f"
        fi
        cp -f -- "$f" "$cible/$nom"
    done
    # unicite : l hote Coop refuse deux assemblies de meme nom
    local autre retires=""
    while IFS= read -r autre; do
        [[ "$autre" == "$cible/0Harmony.dll" ]] && continue
        rm -f -- "$autre"
        local ou; ou=$(echo "$autre" | sed "s#$M/##; s#/bin/.*##")
        [[ " ${retires:-} " == *" $ou "* ]] || log "pont IG : 0Harmony retire de $ou (une seule copie)"
        retires="${retires:-} $ou"
    done < <(find "$M" -name 0Harmony.dll 2>/dev/null)
    local manque="" f2
    for f2 in 0Harmony.dll MonoMod.Core.dll MonoMod.Utils.dll Mono.Cecil.dll; do
        [[ -f "$cible/$f2" ]] || manque="$manque $f2"
    done
    if [[ -n "$manque" ]]; then
        die "pont IG incomplet :$manque absent de DedicatedServer.IGCoopCompat/bin. Verifie que les archives Harmony sont posees et que libs/ du depot repond, puis relance l Update."
    fi
    log "pont IG : pile Harmony prete (0Harmony + MonoMod net8)"
}

completer_assemblies() {
    local ref="$ROOT/server/engine/Modules/Coop/bin/Win64_Shipping_Server"
    local depot="$ROOT/mods" cibles="$ROOT/server/engine/Modules"
    [[ -d "$ref" && -d "$depot" ]] || return 0
    local b m f nom n total=0
    for b in "$depot"/*/bin/Win64_Shipping_Server; do
        [[ -d "$b" ]] || continue
        m=$(basename -- "$(dirname -- "$(dirname -- "$b")")")
        [[ "$m" == "Coop" ]] && continue
        n=0
        for f in "$ref"/TaleWorlds.*.dll; do
            nom=$(basename -- "$f")
            [[ -f "$f" && ! -f "$b/$nom" ]] || continue
            # copie seulement si une DLL du module reclame cette assembly
            grep -aqs -- "${nom%.dll}" "$b"/*.dll || continue
            # deja fournie par un autre module charge : on ne duplique pas,
            # l hote Coop refuse deux assemblies de meme nom
            local autre
            for autre in "$depot"/*/bin/Win64_Shipping_Server; do
                [[ "${autre%/*}" == "$b" ]] && continue
                [[ -f "$autre/$nom" ]] && continue 2
            done
            cp -f -- "$f" "$b/$nom"
            n=$((n + 1))
        done
        if [[ $n -gt 0 ]]; then
            log "assemblies client completees : $m (+$n)"
            # la copie est faite dans le depot : on repose le module installe
            rm -rf -- "$cibles/$m"
            total=$((total + n))
        fi
    done
    [[ $total -gt 0 ]] || true
}

# Harmony (et donc tout mod qui patche) a besoin de BinaryFormatter, que .NET 8
# desactive par defaut : le serveur va jusqu'a « NotSupportedException :
# BinaryFormatter serialization ... disabled » au premier patch. Le reglage vit
# dans les runtimeconfig.json du paquet, reecrits a chaque staging.
activer_binaryformatter() {
    local B="$ROOT/server/engine/bin/Win64_Shipping_Server" f n=0
    for f in "$B"/*.runtimeconfig.json; do
        [[ -f "$f" ]] || continue
        grep -q 'EnableUnsafeBinaryFormatterSerialization": false' "$f" || continue
        sed -i 's/"System.Runtime.Serialization.EnableUnsafeBinaryFormatterSerialization": false/"System.Runtime.Serialization.EnableUnsafeBinaryFormatterSerialization": true/' "$f"
        n=$((n + 1))
    done
    [[ $n -gt 0 ]] && log "BinaryFormatter active dans $n fichiers runtimeconfig"
    return 0
}

installer_depot() {
    local depot="$ROOT/mods" cibles="$ROOT/server/engine/Modules" d m n=0
    [[ -d "$depot" && -d "$cibles" ]] || return 0
    for d in "$depot"/*/; do
        [[ -d "$d" ]] || continue
        m=$(basename -- "$d")
        [[ -n "$m" ]] || continue
        [[ -d "$cibles/$m" ]] && continue
        cp -al -- "$d" "$cibles/$m" 2>/dev/null || cp -a -- "$d" "$cibles/$m"
        n=$((n + 1))
    done
    [[ $n -gt 0 ]] && log "modules installes depuis le depot : $n"
    return 0
}

poser_mods() {
    [[ ! -d "$ROOT/server" ]] || printf '%s' "${MODS_ARCHIVE:-}" > "$ROOT/server/.amp-coop-mods"
    [[ -n "$MODS_ARCHIVE" ]] || return 0
    local cibles="$ROOT/server/engine/Modules" cache="$ROOT/.mods-cache" depot="$ROOT/mods" entree url sha nom tmp dossier m poses_nb=0 poses_liste=""
    [[ -d "$cibles" ]] || { log 'mods : engine/Modules absent, pose ignoree'; return 0; }
    mkdir -p -- "$cache" "$depot"
    log "mods : pose dans $depot"
    IFS=';' read -r -a entrees <<< "$MODS_ARCHIVE"
    for entree in "${entrees[@]}"; do
        entree=$(printf '%s' "$entree" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
        [[ -n "$entree" ]] || continue
        # Une URL d exemple recopiee depuis une description n est pas une archive :
        # l ignorer vaut mieux que bloquer le demarrage sur un domaine inexistant.
        if [[ "$entree" == *"://exemple"* || "$entree" == *"example.com"* || "$entree" == *"example.org"* ]]; then
            log "mods : entree d exemple ignoree ($entree)"
            continue
        fi
        url=${entree%%|*}
        sha=""
        [[ "$entree" == *"|"* ]] && sha=$(printf '%s' "${entree#*|}" | tr 'A-Z' 'a-z')
        nom=$(basename -- "${url%%\?*}")
        [[ -n "$nom" && "$nom" != "." ]] || nom="mod-$(date +%s).zip"
        if [[ ! -s "$cache/$nom" ]] || { [[ -n "$sha" ]] && [[ "$(sha256sum "$cache/$nom" | cut -d' ' -f1)" != "$sha" ]]; }; then
            log "telechargement : $nom"
            # Reprise : une coupure a 7 Go sur l armurerie ne doit pas repartir de
            # zero, d ou le fichier .part et -C -.
            if ! recuperer_fichier "$url" "$cache/$nom.part"; then
                log "echec du telechargement de $nom"; rm -f -- "$cache/$nom.part"; continue
            fi
            if [[ -n "$sha" ]] && [[ "$(sha256sum "$cache/$nom.part" | cut -d' ' -f1)" != "$sha" ]]; then
                log "empreinte incorrecte pour $nom : archive ecartee"; rm -f -- "$cache/$nom.part"; continue
            fi
            mv -f -- "$cache/$nom.part" "$cache/$nom"
        else
            log "archive deja en cache : $nom"
        fi
        # deja pose et toujours present : rien a refaire (l extraction de
        # l armurerie, 8 Go, ne se rejoue pas a chaque demarrage)
        if [[ -f "$cache/$nom.pose" ]]; then
            local deja=1 pm
            while IFS= read -r pm; do
                [[ -n "$pm" && -d "$depot/$pm" ]] || deja=0
            done < "$cache/$nom.pose"
            if [[ $deja -eq 1 ]]; then
                log "deja en place : $nom"
                continue
            fi
        fi
        poses_nb=0
        tmp=$(mktemp -d "$cache/x.XXXXXX")
        if command -v 7z >/dev/null; then
            7z x -y -o"$tmp" "$cache/$nom" >/dev/null 2>&1 || { log "extraction impossible : $nom"; rm -rf -- "$tmp"; continue; }
        elif command -v 7za >/dev/null; then
            7za x -y -o"$tmp" "$cache/$nom" >/dev/null 2>&1 || { log "extraction impossible : $nom"; rm -rf -- "$tmp"; continue; }
        elif command -v unzip >/dev/null; then
            unzip -q -o "$cache/$nom" -d "$tmp" || { log "extraction impossible : $nom"; rm -rf -- "$tmp"; continue; }
        else
            log 'aucun outil d extraction (7z, 7za, unzip) dans le conteneur'; rm -rf -- "$tmp"; continue
        fi
        # Enveloppe eventuelle : on descend tant que le dossier unique n est pas
        # un module (SubModule.xml) ni un dossier Modules.
        while :; do
            seul=$(find "$tmp" -mindepth 1 -maxdepth 1 ! -name '__MACOSX' | head -1)
            [[ -n "$seul" && -d "$seul" ]] || break
            [[ "$(basename -- "$seul")" == "Modules" ]] && break
            [[ -f "$seul/SubModule.xml" ]] && break
            [[ $(find "$tmp" -mindepth 1 -maxdepth 1 ! -name '__MACOSX' | wc -l) -eq 1 ]] || break
            tmp="$seul"
        done
        if [[ -d "$tmp/Modules" ]]; then
            poses="$tmp/Modules"
        elif [[ -f "$tmp/SubModule.xml" ]]; then
            # fichiers a la racine : le dossier porte le nom de l archive, sans extension
            m=$(basename -- "$nom"); m="${m%.*}"
            rm -rf -- "$depot/$m"; cp -a -- "$tmp" "$depot/$m"; log "pose : $m"; poses_nb=$((poses_nb + 1)); poses_liste="$poses_liste $m"; rm -rf -- "$tmp"; continue
        else
            poses="$tmp"
        fi
        for dossier in "$poses"/*/ ; do
            [[ -d "$dossier" ]] || continue
            m=$(basename -- "$dossier")
            [[ -f "$dossier/SubModule.xml" ]] || continue
            rm -rf -- "$depot/$m"
            cp -a -- "$dossier" "$depot/$m"
            log "pose : $m"
            poses_nb=$((poses_nb + 1)); poses_liste="$poses_liste $m"
        done
        if [[ $poses_nb -gt 0 ]]; then
            printf '%s\n' $poses_liste | sort -u > "$cache/$nom.pose"
            poses_liste=""
        else
            log "rien a poser dans $nom (aucun SubModule.xml)"
        fi
        rm -rf -- "$tmp"
    done
    # Les mods du atelier ne livrent que des binaires client ; le serveur cherche
    # les siens dans Win64_Shipping_Server. Sans cette copie, Harmony et les autres
    # echouent au chargement (« Could not load file or assembly 0Harmony »).
    local b
    for b in "$depot"/*/bin; do
        [[ -d "$b/Win64_Shipping_Server" ]] && continue
        [[ -d "$b/Win64_Shipping_Client" ]] || continue
        cp -a -- "$b/Win64_Shipping_Client" "$b/Win64_Shipping_Server"
        log "binaires serveur : $(basename -- "$(dirname -- "$b")")"
    done
    completer_assemblies
    installer_depot
    log 'mods en place : renseigne le reglage « Modules » pour qu ils soient charges'
}

track_players() {
    jq --unbuffered -Rnr '
      def clean_field: gsub("[\u0000-\u001f\u007f]"; " ");
      def valid_roster:
        try (type == "object" and .ev == "players" and (.list | type == "array") and
          all(.list[]; type == "object" and (.id | type == "number") and
            .id >= 0 and .id <= 2147483647 and .id == (.id | floor) and (.name | type == "string") and
            ((.addr // "") | type == "string")) and
          ([.list[].id] | unique | length) == (.list | length)) catch false;
      def changed($a; $b): $a == null or $b == null or $a.name != $b.name or $a.addr != $b.addr;
      def apply_roster($next):
        .players as $old |
        .out += [ $old | to_entries[] | select(changed(.value; $next[.key])) |
          "[AMP-Coop] leave\tpeer-" + .key ] |
        .out += [ $next | to_entries[] | select(changed($old[.key]; .value)) |
          "[AMP-Coop] join\tpeer-" + .key + "\t" + .value.name + "\t" + .value.addr ] |
        .players = $next;
      def snapshot($event):
        .players as $old |
        ($event.list | map(.id | tostring)) as $present |
        (reduce $event.list[] as $p ({};
          ($p.id | tostring) as $id |
          ($p.name | clean_field) as $raw |
          (if $raw != "" and $raw != "(joining)" then $raw
           else $old[$id].rawName // null end) as $name |
          if $name == null then . else
            (if $old[$id].rawName == $name then $old[$id].name else $name end) as $preferred |
            ([.[] | .name] + [$old | to_entries[] |
              select(.key != $id and (.key as $k | $present | index($k)) != null) | .value.name]) as $used |
            (if ($used | index($preferred)) == null then $preferred else
              ($name + " [peer " + $id + "]") |
              until(. as $candidate | ($used | index($candidate)) == null; . + "#") end) as $display |
            .[$id] = {rawName:$name, name:$display, addr:(($p.addr // "") | clean_field)}
          end)) as $next |
        apply_roster($next);
      foreach (inputs, null) as $line (
        {players:{}, buffer:null, out:[]};
        .out = (if $line == null then [] else [$line] end) |
        if $line == null then apply_roster({}) else
          ($line | gsub("\u001b\\[[0-?]*[ -/]*[@-~]"; "") | sub("\r+$"; "")) as $clean |
          ((try ($clean | capture("^\\[DedicatedServer\\] player disconnected: peer (?<id>[0-9]+)(?:\\s|\\(|$)")) catch null) // null) as $disconnect |
          if $disconnect != null then
            .buffer = null | apply_roster(.players | del(.[$disconnect.id]))
          else
            if ($clean | test("^\\s*@DS@")) then
              .buffer = ($clean | sub("^\\s*@DS@"; ""))
            elif .buffer != null then .buffer += $clean
            else . end |
            if .buffer != null then
              if (.buffer | length) > 1048576 then .buffer = null else
                (try {value:(.buffer | fromjson)} catch null) as $parsed |
                if $parsed != null then
                  .buffer = null |
                  if ($parsed.value | valid_roster) then snapshot($parsed.value) else . end
                else . end
              end
            else . end
          end
        end;
        .out[])
    '
}

start() {
    local module=${1:-}
    [[ -n "$module" && "$module" != *'{{'* ]] || module=Coop
    [[ "$module" =~ ^[A-Za-z0-9_.-]+$ ]] || die 'Invalid Coop module Id'
    cd -- "$ROOT/server/engine/bin/Win64_Shipping_Server"
    WINEPREFIX=$(wine_prefix)
    [[ -f "$WINEPREFIX/.amp-coop-prefix-ok" ]] || die 'Wine prefix missing; Start again to rebuild it'
    # Chaine de modules : vanilla, puis les modules du reglage « Modules » dans
    # l ordre saisi, puis le mod Coop. Un nom invalide est refuse plutot que
    # transmis au moteur.
    # Liste complete : le reglage donne l ordre de chargement, les modules
    # vanilla y figurent. Les bibliotheques (Harmony, ButterLib, UIExtenderEx,
    # MCM) doivent donc etre saisies AVANT Native, comme dans le lanceur du jeu.
    local liste=${EXTRA_MODULES:-Native,SandBoxCore,Sandbox} chaine='' extra
    IFS=',' read -r -a extras <<< "$liste"
    for extra in "${extras[@]}"; do
        extra=$(printf '%s' "$extra" | tr -d '[:space:]')
        [[ -n "$extra" ]] || continue
        [[ "$extra" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ && "$extra" != *".."* ]] \
            || die "Nom de module invalide dans le reglage Modules : $extra"
        chaine="${chaine:+$chaine*}$extra"
    done
    [[ -n "$chaine" ]] || die 'Reglage Modules vide : indique au moins Native,SandBoxCore,Sandbox'
    # Un module cite mais absent du disque ne se voit qu au milieu du chargement du
    # moteur, sous la forme d un « Could not load file or assembly » trompeur :
    # on le signale avant, avec la liste exacte des manquants.
    local manquants='' dossier trouve
    for extra in ${chaine//\*/ }; do
        dossier="$ROOT/server/engine/Modules/$extra"
        if [[ ! -d "$dossier" ]]; then
            trouve=''
            for cand in "$ROOT/server/engine/Modules"/*/; do
                [[ "${cand%/}" != *"${dossier##*/}" ]] && [[ "$(basename -- "${cand%/}" | tr 'A-Z' 'a-z')" == "$(printf '%s' "$extra" | tr 'A-Z' 'a-z')" ]] && { trouve=$cand; break; }
            done
            [[ -n "$trouve" ]] || manquants="$manquants $extra"
        fi
    done
    # Modules compiles pour le client : constates sur le serveur dedie, ils
    # echouent au chargement ou au patch. On le dit avant, avec la raison.
    local id client_only=0
    for id in ${chaine//\*/ }; do
        case "$id" in
            Bannerlord.MBOptionScreen)    log "INCOMPATIBLE : $id — interface de reglages (View/GauntletUI absentes)" ;;
            Bannerlord.UIExtenderEx)      log "INCOMPATIBLE : $id — extension d interface, client uniquement" ;;
            Bannerlord.ButterLib)         log "INCOMPATIBLE : $id — exige BLSE.AssemblyResolver, sortie code 5 sinon" ;;
            Bannerlord.Harmony)           log "INCOMPATIBLE : $id — SubModule compile .NET Framework (MarkSequencePoint)" ;;
            MoreNationsRemastered)        log "INCOMPATIBLE : $id — patche des types client (ViewModelCollection)" ;;
            MoreNationsRemasteredFix)     log "INCOMPATIBLE : $id — interface, TwoDimension absente" ;;
            DualWield)                    log "INCOMPATIBLE : $id — depend de TAOM.Dependencies et LOTRLOME_Armory" ;;
            *) : ;;
        esac
    done

    # Modules compiles contre des assemblies client (View, GauntletUI,
    # TwoDimension) : le serveur dedie ne les embarque pas, le chargement echoue
    # au milieu des types. On les signale avant le lancement.
    local client='' extra d asm
    for extra in ${chaine//\*/ }; do
        # Modules du paquet (Native, Coop…) : ils trouvent ces assemblies chez Coop.
        [[ -d "$ROOT/mods/$extra" ]] || continue
        for d in "$ROOT/server/engine/Modules/$extra"/bin/Win64_Shipping_Server/*.dll; do
            [[ -f "$d" ]] || continue
            for asm in TaleWorlds.MountAndBlade.View TaleWorlds.TwoDimension TaleWorlds.MountAndBlade.GauntletUI; do
                grep -aq "$asm" "$d" || continue
                [[ -f "${d%/*}/$asm.dll" ]] && continue
                client="$client $extra (il manque $asm.dll)"
                break 2
            done
        done
    done
    if [[ -n "$client" ]]; then
        log "ATTENTION : modules compiles pour le client (View/GauntletUI/TwoDimension), ils echoueront ici :$client"
    fi
    if [[ -n "$manquants" ]]; then
        log "ATTENTION : modules demandes mais absents de engine/Modules :$manquants"
        log 'Renseigne « Mods archive » pour les deposer, ou retire-les du reglage « Modules »'
    fi
    chaine="$chaine*$module*DedicatedServer.Windows"
    log "modules charges : ${chaine//\*/ , }"
    # Le serveur compare DS_ACCEPT_EULA a « true » : une case AMP peut envoyer
    # 1, on, oui ou True selon la version, d ou la normalisation.
    local eula
    case "$(printf '%s' "${DS_ACCEPT_EULA:-}" | tr 'A-Z' 'a-z')" in
        1|true|yes|on|oui) eula=true ;;
        *) eula=false ;;
    esac
    env "WINEPREFIX=$WINEPREFIX" "BANNERLORD_USER_DIR=Z:$ROOT/data" "COOP_DATA_DIR=Z:$ROOT/data" \
      "DS_ACCEPT_EULA=$eula" \
      "DOTNET_ROOT=Z:$ROOT/server/engine/dotnet" \
      xvfb-run -a socat STDIO \
      "EXEC:wine ../../dotnet/dotnet.exe TaleWorlds.Starter.DotNetCore.dll _MODULES_*$chaine*_MODULES_,pty,setsid,ctty,echo=0,inlcr" \
      | track_players
}

main() {
    command -v jq >/dev/null || die 'jq is required; refresh the AMP container packages'
    case "${1:-}" in
        fetch) fetch ;;
        init) settings ;;
        prepare) [[ $# -ge 2 ]] || die 'Usage: bannerlord-coop-server.sh prepare GAME_PORT [MODULE_ID]'; tracer_reglages; memoriser_reglages; prepare "${2:-}" "${3:-}" ;;
        start) tracer_reglages; memoriser_reglages; start "${2:-}" ;;
        *) die 'Usage: bannerlord-coop-server.sh fetch|init|prepare GAME_PORT MODULE_ID|start MODULE_ID' ;;
    esac
}
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi

#!/bin/bash
# Template : fastermp — lance le serveur dedie FasterMP (sixm-server, binaire Linux x64).
#
# Les reglages du panneau arrivent par variables d'environnement FMP_*.
# Un drapeau de ligne de commande l'emporte sur server.toml (doc officielle) :
# on passe donc en drapeaux ce que le panneau expose, et server.toml reste lu
# pour tout le reste (welcome, admins, resources, convars, [list]...).
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN="$ROOT/sixm-server/sixm-server"
PORT="${FMP_PORT:-30120}"

log() { printf '[fastermp] %s\n' "$*"; }

# Les cases du panneau arrivent en True/False (ou true/false majuscules mêlées).
truthy() { case "$(printf '%s' "${1:-}" | tr 'A-Z' 'a-z')" in 1|true|yes|on) return 0 ;; *) return 1 ;; esac; }

if [ ! -x "$BIN" ]; then
    log "ERREUR : binaire absent ($BIN). Lance une mise a jour (Update) pour l'installer."
    exit 1
fi
cd "$ROOT" || { log "ERREUR : dossier introuvable : $ROOT"; exit 1; }

# Premier demarrage (ou instance neuve) : init ecrit server.toml, admins.txt,
# permissions.txt et resources/ sans jamais ecraser un fichier existant.
if [ ! -f "$ROOT/server.toml" ]; then
    log "server.toml absent : initialisation (sixm-server init)"
    "$BIN" init >/dev/null 2>&1 || log "ATTENTION : sixm-server init a echoue"
fi

# Ressources supplementaires demandees au panneau. Idempotent : tamponnees par
# empreinte (fastermp-resources.sh), rien n'est retélécharge si rien ne change.
want=""
truthy "${FMP_RES_FREEROAM:-}" && want=1
truthy "${FMP_RES_PHONE:-}" && want=1
truthy "${FMP_RES_NATIVE:-}" && want=1
truthy "${FMP_RES_XEL:-}" && want=1
truthy "${FMP_RES_SAFETY:-}" && want=1
[ -n "${FMP_RES_EXTRA:-}" ] && want=1
RS="$ROOT/fastermp-resources.sh"
if [ -n "$want" ] && [ -f "$RS" ]; then
    bash "$RS" "$ROOT" || log "ATTENTION : installation des ressources en echec (le serveur demarre quand meme)"
fi

# nzphone (telephone) bloque le telephone du jeu par la part de monde block_phone :
# world.set_part ne repond qu'en monde vide, sinon la ressource reessaie chaque
# seconde et ecrit "NZ phone blocked" a chaque fois.
if { truthy "${FMP_RES_FREEROAM:-}" || truthy "${FMP_RES_PHONE:-}"; } && ! truthy "${FMP_EMPTY_WORLD:-false}"; then
    log "ATTENTION : nzphone exige le monde vide pour bloquer le telephone du jeu : coche 'Monde vide (scripts)' dans Reglages, sinon il repete 'NZ phone blocked' chaque seconde"
fi

ARGS=(--config=server.toml --no-open-port --bind "0.0.0.0:$PORT")

add() { # add VAR FLAG : ajoute FLAG + valeur de VAR si elle est non vide
    local v="${!1:-}"
    if [ -n "$v" ]; then ARGS+=("$2" "$v"); fi
    return 0
}

add FMP_SERVER_NAME --name
add FMP_WHO --who
add FMP_MAX_PLAYERS --max-players
add FMP_DESCRIPTION --description
add FMP_TAGS --tags
add FMP_PUBLIC --public
add FMP_TIME --time
add FMP_MINUTE_MS --minute-ms
add FMP_WEATHER --weather
add FMP_ANTICHEAT --anticheat
add FMP_TRAFFIC --traffic
add FMP_PEOPLE --people
add FMP_MAX_WANTED --max-wanted

if [ -n "${FMP_SAME_BUILD:-}" ]; then
    if truthy "$FMP_SAME_BUILD"; then ARGS+=(--same-build true); else ARGS+=(--same-build false); fi
fi
truthy "${FMP_AMBIENT:-true}"      || ARGS+=(--no-ambient)
truthy "${FMP_NAMEPLATES:-true}"   || ARGS+=(--no-nameplates)
truthy "${FMP_WANTED:-true}"       || ARGS+=(--no-wanted)
truthy "${FMP_COPS:-true}"         || ARGS+=(--no-cops)
truthy "${FMP_FIRST_JOIN:-false}"  && ARGS+=(--first-join)
truthy "${FMP_EMPTY_WORLD:-false}" && ARGS+=(--empty-world)
truthy "${FMP_ADULT:-false}"       && ARGS+=(--adult-content)
truthy "${FMP_EXPLOSIONS:-false}"            && ARGS+=(--explosions)
truthy "${FMP_SCRIPT_EXPLOSIONS:-false}"     && ARGS+=(--script-explosions)
truthy "${FMP_MUTE_GAME_RADIO:-false}"         && ARGS+=(--mute-game-radio)
truthy "${FMP_NO_GESTURES:-false}"           && ARGS+=(--no-gestures)
truthy "${FMP_NPC_PUNCHES:-false}"           && ARGS+=(--npc-punches)
truthy "${FMP_FUEL_EMPTY_STOPS_ENGINE:-false}" && ARGS+=(--fuel-empty-stops-engine)
# --anticheat-ban : minutes, heures ou jours (30m, 12h, 7d, jusqu'a 3650d)
aban="${FMP_ANTICHEAT_BAN:-}"
if [ -n "$aban" ]; then
    if printf '%s' "$aban" | grep -qE '^[1-9][0-9]{0,3}[mhd]$'; then
        ARGS+=(--anticheat-ban "$aban")
    else
        log "ATTENTION : bannissement anticheat invalide ('$aban') ; attendu 30m, 12h, 7d (max 3650d), ignore"
    fi
fi

log "options : ${ARGS[*]}"
exec "$BIN" "${ARGS[@]}"

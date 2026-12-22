#!/usr/bin/env bash
#
# Push a game's deployment/*.json definition files to the site.
#
#   ./server import-defs --game-dir ../game-fatal-contact
#   ./server import-defs --game-dir ../game-fatal-contact --dry-run
#
# Posts whichever of these exist in <game-dir>/deployment/ (a missing one is skipped):
#   stat-defs.json         -> /api/integration/v1/stats/defs-import        (STATS_WRITE)
#   achievement-defs.json  -> /api/integration/v1/achievements/defs-import (ACHIEVEMENTS_WRITE)
#   leaderboard-defs.json  -> /api/integration/v1/leaderboard/defs-import  (LEADERBOARD_WRITE)
#   game-listing.json      -> /api/integration/v1/listing/import           (LISTING_WRITE)
#
# The stat, achievement and leaderboard routes refuse a file without "game": <app id>. The committed
# files leave it out because the id differs between sites, so it is added here: --game <id> when given,
# else the file's own, else the app the token is scoped to (GET /api/integration/v1/me).
# --dry-run asks the site to validate and report its plan (apply:false) and writes nothing.
# The token is the "integration_token" key of <data>/listing.json (the same file enrollment writes),
# or a file given with --token-file. It goes to curl on stdin, so it never reaches argv, ps or output.
# The achievement, leaderboard and listing routes want a credential scoped to the game itself.
set -euo pipefail

GAME_DIR=""; DATA_DIR="${TMC_DATA_DIR:-data}"; TOKEN_FILE=""; URL=""; DRY=false; GAME_ID=""

die() { echo "error: $*" >&2; exit "${2:-1}"; }

while [ $# -gt 0 ]; do
    case "$1" in
        --game-dir) GAME_DIR="${2:?}"; shift 2 ;;
        --data) DATA_DIR="${2:?}"; shift 2 ;;
        --token-file) TOKEN_FILE="${2:?}"; shift 2 ;;
        --url) URL="${2:?}"; shift 2 ;;
        --dry-run) DRY=true; shift ;;
        --game) GAME_ID="${2:?}"; shift 2 ;;
        *) die "unknown option $1" 2 ;;
    esac
done

[[ "$GAME_ID" =~ ^([1-9][0-9]*)?$ ]] || die "--game takes the app id, a positive number" 2
command -v curl >/dev/null || die "curl is required"
command -v jq >/dev/null || die "jq is required"
[ -n "$GAME_DIR" ] || die "--game-dir needs a game repository directory" 2
DEPLOY="$GAME_DIR/deployment"
[ -d "$DEPLOY" ] || die "$DEPLOY does not exist" 2

LISTING="$DATA_DIR/listing.json"
if [ -z "$TOKEN_FILE" ]; then
    [ -r "$LISTING" ] || die "no token: $LISTING is not readable (or give --token-file)" 2
    jq -e '(.integration_token // "") != ""' "$LISTING" >/dev/null 2>&1 || die "no integration_token in $LISTING (or give --token-file)" 2
fi
if [ -z "$URL" ]; then
    URL="${TMC_SITE_URL:-}"
    [ -z "$URL" ] && [ -r "$LISTING" ] && URL="$(jq -r '.backbone_url // ""' "$LISTING" 2>/dev/null || true)"
    URL="${URL:-https://moddingcommunity.com}"
fi

read_token() {
    if [ -n "$TOKEN_FILE" ]; then tr -d '[:space:]' < "$TOKEN_FILE"
    else jq -r '.integration_token' "$LISTING" | tr -d '[:space:]'; fi
}

apply=true; $DRY && apply=false
resp="$(mktemp)"; trap 'rm -f "$resp"' EXIT
sent=0; failed=0

call() { # curl args..., url last; prints the status code, the body lands in $resp
    printf 'header = "Authorization: Bearer %s"\n' "$(read_token)" | curl -sS -o "$resp" -w '%{http_code}' -K - "$@"
}

# The app the token is scoped to, asked once. Sets TOKEN_APP, or ME_ERROR when it cannot say.
TOKEN_APP=""; ME_ERROR=""
token_app() {
    [ -z "$TOKEN_APP$ME_ERROR" ] || return 0
    local code
    if ! code="$(call "${URL%/}/api/integration/v1/me")"; then ME_ERROR="request failed"; return 0; fi
    [ "$code" = "200" ] || { ME_ERROR="HTTP $code: $(head -c 300 "$resp")"; return 0; }
    TOKEN_APP="$(jq -r 'select(.target.kind == "app") | .target.id' "$resp" 2>/dev/null || true)"
    [ -n "$TOKEN_APP" ] || ME_ERROR="the token is not scoped to a game; use the game's app credential or give --game <app id>"
}

post() { # file path [needs-game]
    local f="$DEPLOY/$1" path="$2" body code game="" own
    [ -f "$f" ] || { echo "skip  $1 (not present)"; return 0; }
    if [ -n "${3:-}" ]; then
        game="$GAME_ID"
        own="$(jq -r '.game // empty' "$f" 2>/dev/null || true)"
        if [ -z "$game" ] && [ -z "$own" ]; then
            token_app
            if [ -z "$TOKEN_APP" ]; then
                echo "FAIL  $1: no app id for \"game\": $ME_ERROR" >&2; failed=$((failed + 1)); return 0
            fi
            game="$TOKEN_APP"
        fi
    fi
    if ! body="$(jq -c --argjson a "$apply" --arg g "$game" '{doc: (if $g == "" then . else . + {game: ($g | tonumber)} end), apply: $a}' "$f" 2>/dev/null)"; then
        echo "FAIL  $1: not valid JSON" >&2; failed=$((failed + 1)); return 0
    fi
    sent=$((sent + 1))
    if ! code="$(call -X POST -H 'Content-Type: application/json' --data-binary "$body" "${URL%/}$path")"; then
        echo "FAIL  $1: request failed" >&2; failed=$((failed + 1)); return 0
    fi
    if [ "$code" != "200" ]; then
        echo "FAIL  $1: HTTP $code: $(head -c 300 "$resp")" >&2; failed=$((failed + 1)); return 0
    fi
    jq -r --arg f "$1" '"ok    \($f): applied=\(.applied) " + ([.plan | to_entries[] | select(.value | type == "array") | "\(.key)=\(.value | length)"] | join(" "))' "$resp"
    jq -r '(.plan.warnings // [])[] | "      warning: \(.)"' "$resp"
    jq -r '(.refused // [])[] | "      refused: \(.)"' "$resp"
}

post stat-defs.json /api/integration/v1/stats/defs-import needs-game
post achievement-defs.json /api/integration/v1/achievements/defs-import needs-game
post leaderboard-defs.json /api/integration/v1/leaderboard/defs-import needs-game
post game-listing.json /api/integration/v1/listing/import

$DRY && echo "dry run: nothing was written on the site"
[ "$failed" -eq 0 ] || exit 1
[ "$sent" -gt 0 ] || echo "nothing to import in $DEPLOY"

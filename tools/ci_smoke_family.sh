#!/usr/bin/env bash
# Lays out, on a machine that is not a family box (the web-shell workflow's hosted runner), the tree that
# tools/publish-web-shell.sh's smoke gate (gs-bootstrap tools/prod_smoke.py gate) reads:
#
#   DIR/gs-bootstrap        prod_smoke.py and its state (prod_known_good.json)
#   DIR/gs-server-deploy    a link to this checkout: the lock floors read the lock the publish pins
#   DIR/<game>              every SHELL_SMOKE_ONLY game: the pins read its tags and origin/main
#
#   tools/ci_smoke_family.sh DIR     prints PROD_SMOKE_CMD=... (append it to $GITHUB_ENV)
#
# Every clone must succeed (exit 1 otherwise): with a checkout missing, prod_smoke only notes "no checkout" and passes,
# which is the gate weakened, not run. URLs come from tools/addons-lock.sh url (the one copy of the owner rule here).
# Before it the gate found no prod_smoke.py on the runner and every web-shell run ended "PUBLISH NOT VERIFIED" (2026-12-11).
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
DIR=${1:?usage: tools/ci_smoke_family.sh DIR}
mkdir -p "$DIR"; DIR=$(cd "$DIR" && pwd)
export GIT_TERMINAL_PROMPT=0
clone() {  # repo, extra clone args
    local repo=$1; shift
    [ -d "$DIR/$repo/.git" ] && return 0
    timeout 300 git clone -q "$@" "$("$HERE/tools/addons-lock.sh" url "$repo")" "$DIR/$repo" </dev/null \
        || { echo "ci_smoke_family: could not clone $repo; the smoke gate cannot run without it" >&2; exit 1; }
}
clone gs-bootstrap --depth 1
[ -e "$DIR/gs-server-deploy" ] || ln -s "$HERE" "$DIR/gs-server-deploy"
# The lock floors read each addon's LEVEL at its locked tag; setup.sh's clones under addons/.repos/ are at the lock.
for r in "$HERE"/addons/.repos/*/; do
    [ -d "$r" ] || continue; r=${r%/}
    [ -e "$DIR/${r##*/}" ] || ln -s "$r" "$DIR/${r##*/}"
done
# Tags and origin/main's log with file names (trees, no blobs): what the pins' fix-freshness check reads.
for g in $(echo "${SHELL_SMOKE_ONLY:-game-playlot,game-fatal-contact,game-hungario}" | tr ',' ' '); do
    clone "$g" --filter=blob:none --no-checkout
done
[ -f "$DIR/gs-bootstrap/tools/prod_smoke.py" ] || { echo "ci_smoke_family: $DIR/gs-bootstrap has no tools/prod_smoke.py" >&2; exit 1; }
echo "PROD_SMOKE_CMD=$DIR/gs-bootstrap/tools/prod_smoke.py"

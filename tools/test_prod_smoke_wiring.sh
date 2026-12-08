#!/usr/bin/env bash
# Regression test for the prod-smoke wiring (no network, no browser): the rotate/overlay checks treat the Playlot prod incident
# ("A map's scene path must point at a PackedScene", the map change failed toast) as fatal, live_sweep.sh runs the map switch
# for games with a solo_map command, and publish-web-shell.sh's smoke_gate fails the publish when prod_smoke is red.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; PASS=0; FAIL=0
chk() { if eval "$2"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL: $1"; fi; }
fatal_re() { sed -n "s|^.*const FATAL = \(/.*/i\);.*|\1|p" "$HERE/browser_solo_rotate_check.mjs" | head -1; }
rx=$(fatal_re)
t() { node -e "const r=$rx; process.exit(r.test(process.argv[1])?0:1)" "$1"; }
chk "rotate FATAL matches the PackedScene error" 't "A map'"'"'s scene path must point at a PackedScene."'
chk "rotate FATAL matches the failed-change toast" 't "the map change failed; extending instead"'
chk "rotate FATAL ignores a clean line" '! t "map ready map=dm_x players=1"'
chk "overlay BROKEN has PackedScene" "grep -q 'must point at a PackedScene' '$HERE/browser_solo_overlay_check.mjs'"
chk "live_sweep switches maps for game-playlot" "grep -q 'game-playlot) echo' '$HERE/live_sweep.sh' && grep -q 'swres=\$(switch' '$HERE/live_sweep.sh'"
chk "live_sweep --only matches a pack id" "grep -q '\",\$ONLY,\" == \*\",\$maps,\"\*' '$HERE/live_sweep.sh'"
# smoke_gate: run the function against a stub prod_smoke
fn=$(sed -n '/^smoke_gate() {/,/^}/p' "$HERE/publish-web-shell.sh")
stub=$(mktemp); trap 'rm -f "$stub"' EXIT
run() { bash -c 'die() { echo "error: $*" >&2; exit 1; }; BUILD=b; PREFIX=p; '"$fn"'; smoke_gate' 2>&1; }
printf 'import sys\nsys.exit(1)\n' > "$stub"; PROD_SMOKE_CMD="$stub" run >/dev/null; chk "a red gate fails the publish" "[ $? = 1 ]"
printf 'import sys\nsys.exit(0)\n' > "$stub"; PROD_SMOKE_CMD="$stub" run >/dev/null; chk "a green gate passes" "[ $? = 0 ]"
echo "test_prod_smoke_wiring: $PASS pass, $FAIL fail"; [ "$FAIL" = 0 ]

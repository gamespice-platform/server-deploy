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
# The gate judges THIS checkout's pin: --sweep names this tools/live_sweep.sh (the family sibling's reads the previous shell,
# 2026-12-11), and SHELL_SMOKE_LOCAL (the hosted runner) adds --local.
args=$(mktemp); trap 'rm -f "$stub" "$args"' EXIT
printf 'import sys\nopen(%s, "a").write(" ".join(sys.argv[1:]) + "\\n")\n' "'$args'" > "$stub"
gate_runs() { bash -c 'die() { exit 1; }; HERE='"'$HERE'"'; BUILD=b; PREFIX=p; '"$fn"'; smoke_gate' >/dev/null 2>&1; }
: > "$args"; PROD_SMOKE_CMD="$stub" SHELL_SMOKE_ONLY=game-x gate_runs
chk "the gate gets --sweep of this checkout" "grep -qx -- 'gate --id game-x --sweep $HERE/live_sweep.sh' '$args'"
: > "$args"; PROD_SMOKE_CMD="$stub" SHELL_SMOKE_ONLY=game-x SHELL_SMOKE_LOCAL=1 gate_runs
chk "SHELL_SMOKE_LOCAL adds --local" "grep -qx -- 'gate --id game-x --sweep $HERE/live_sweep.sh --local' '$args'"
# CI: the web-shell workflow lays out the family tree and sets the gate's env before the publish step (it used to find no
# prod_smoke.py and end every run "PUBLISH NOT VERIFIED"), and ci_smoke_family.sh refuses to leave a checkout missing.
WF="$HERE/../.github/workflows/web-shell.yml"
pre=$(sed -n '/^ *- name: Upload, pin and tag/q;p' "$WF")
chk "web-shell lays out the family tree before the pin" "grep -q 'tools/ci_smoke_family.sh \"\$RUNNER_TEMP/family\" >> \"\$GITHUB_ENV\"' <<<\"\$pre\""
chk "web-shell sets SHELL_SMOKE_LOCAL before the pin" "grep -q 'SHELL_SMOKE_LOCAL=1' <<<\"\$pre\""
chk "web-shell installs playwright-core where the checks look" "grep -q 'prefix \"\$HOME/pw\" playwright-core' <<<\"\$pre\""
chk "addons-lock.sh url gives gs-bootstrap's repository" "[ \"\$('$HERE/addons-lock.sh' url gs-bootstrap)\" = https://github.com/gamespice-platform/bootstrap.git ]"
d1=$(grep -o 'SHELL_SMOKE_ONLY:-[a-z,-]*' "$HERE/publish-web-shell.sh"); d2=$(grep -o 'SHELL_SMOKE_ONLY:-[a-z,-]*' "$HERE/ci_smoke_family.sh")
chk "ci_smoke_family clones the games the gate judges" "[ -n '$d1' ] && [ '$d1' = '$d2' ]"
fam=$(mktemp -d); trap 'rm -f "$stub" "$args"; rm -rf "$fam"' EXIT
mkdir -p "$fam/gs-bootstrap/.git" "$fam/gs-bootstrap/tools"; : > "$fam/gs-bootstrap/tools/prod_smoke.py"
out=$(SHELL_SMOKE_ONLY=game-x GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$fam/none/.insteadOf" GIT_CONFIG_VALUE_0=https://github.com/zees-games/ \
    "$HERE/ci_smoke_family.sh" "$fam" 2>&1); rc=$?
chk "ci_smoke_family fails when a game cannot be cloned" "[ $rc = 1 ] && grep -q 'could not clone game-x' <<<\"\$out\""
mkdir -p "$fam/game-x/.git"; out=$(SHELL_SMOKE_ONLY=game-x "$HERE/ci_smoke_family.sh" "$fam" 2>&1); rc=$?
chk "ci_smoke_family prints PROD_SMOKE_CMD" "[ $rc = 0 ] && [ \"\$out\" = 'PROD_SMOKE_CMD=$fam/gs-bootstrap/tools/prod_smoke.py' ] && [ -L '$fam/gs-server-deploy' ]"
# The solo checks' waits and focus (v0.1.195: pgc_asheville's 1.1 GiB store outran the fixed 150 s per-map wait, and a
# background tab's pointer-lock refusal read as a broken script). tests/test_solo_wait.mjs is the behaviour; these are the wiring.
chk "solo_wait unit test" "node '$HERE/../tests/test_solo_wait.mjs' >/dev/null"
for f in browser_solo_rotate_check browser_solo_overlay_check; do
    chk "$f uses the shared wait window" "grep -q 'waitWindow({' '$HERE/$f.mjs' && grep -q 'watchNetwork(' '$HERE/$f.mjs'"
    chk "$f focuses the page before it loads" "awk '/focusPage\(page\)/ && !f{f=NR} /await page.goto\((u|url)/ && !g{g=NR} END{exit !(f && g && f < g)}' '$HERE/$f.mjs'"
done
chk "rotate check focuses before each click" "grep -B1 'page.mouse.click(640, 360)' '$HERE/browser_solo_rotate_check.mjs' | grep -q focusPage"
chk "rotate check has no fixed per-map deadline" "! grep -q 'Date.now() + secs \* 1000' '$HERE/browser_solo_rotate_check.mjs'"
eval "$(sed -n '/^rot_timeout() {/,/^}/p' "$HERE/live_sweep.sh")"
SECS=240
chk "switch timeout covers start + 3 maps at the 600 s cap" "[ \$(rot_timeout 3) -gt \$((600 + 3 * 600)) ] && grep -q 'timeout \"\$(rot_timeout 3)\"' '$HERE/live_sweep.sh'"
chk "rotate timeout covers start + 4 maps at the 600 s cap" "[ \$(rot_timeout 4) -gt \$((600 + 4 * 600)) ] && grep -q 'timeout \"\$(rot_timeout 4 gpu)\"' '$HERE/live_sweep.sh'"
chk "live_sweep has no fixed 1500 s rotate timeout" "! grep -q 'timeout 1500' '$HERE/live_sweep.sh'"
echo "test_prod_smoke_wiring: $PASS pass, $FAIL fail"; [ "$FAIL" = 0 ]

#!/bin/bash
# One picture per delivered game of a trail another player wears (examples/trail_live), into screenshots/trails.
# Needs the games in dist/ and a real renderer (gpu.sh shot), not --headless.
#   SHOT_GAMES="buses smash" tools/trail_shots.sh
set -u
cd "$(dirname "$0")/.." || exit 1
GODOT="${GODOT:-godot}"
trails="${SHOT_TRAILS:-$(realpath addons/gs_trail)/../../content/gs-trails}"
out="$PWD/screenshots/trails"
mkdir -p "$out" .godot
[ -f "$trails/trails.json" ] || { echo "no trail content at $trails"; exit 1; }
bad=0
for game in ${SHOT_GAMES:-fatalcontact buses deathrun delivery airdrift hideseek murdermystery hungry_classic lookatme playlot prophunt smash wipeout zombiezone}; do
	log=".godot/trail-shots-$game.log"
	timeout 330 xvfb-run -a "$GODOT" --path . --resolution 1280x720 res://examples/trail_live.tscn -- --game "$game" --shots "$out" --trails "$trails" > "$log" 2>&1
	rc=$?
	echo "== $game: exit $rc"
	grep -E "^  (ok|FAIL)|skipped|SCRIPT ERROR|Parse Error|worn here|figure |this peer" "$log" | head -24
	[ $rc = 0 ] || [ $rc = 3 ] || bad=1
done
exit $bad

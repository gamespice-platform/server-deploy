#!/usr/bin/env bash
# Offline test of tools/lock_trees_check.py (addons-lock.sh check-pins): fake tagged addon repos where a game's
# requires.floor.json asks gs-core 56 and names GSLoadBudget. A lock at gs-core v0.1.66 (level 55, no GSLoadBudget)
# fails on both counts; v0.1.67 passes; a repo with no clone is listed, not failed. Run by tools/check.sh.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
eq() { if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "ok   $1"; else fail=$((fail + 1)); echo "FAIL $1: expected [$3] got [$2]"; fi; }
has() { if grep -q -- "$3" <<<"$2"; then pass=$((pass + 1)); echo "ok   $1"; else fail=$((fail + 1)); echo "FAIL $1: no [$3] in: $2"; fi; }
hasnt() { if grep -q -- "$3" <<<"$2"; then fail=$((fail + 1)); echo "FAIL $1: [$3] in: $2"; else pass=$((pass + 1)); echo "ok   $1"; fi; }
g() { git -C "$1" -c user.name=t -c user.email=t@t -c commit.gpgsign=false -c tag.gpgsign=false "${@:2}" >/dev/null; }
mkrepo() { mkdir -p "$T/repos/$1"; git init -q "$T/repos/$1"; }
commit_tag() { g "$1" add -A; g "$1" commit -q -m "$2"; g "$1" tag "$2"; }

C="$T/repos/gs-core"; mkrepo gs-core; mkdir -p "$C/addons/gs_core"
printf 'class_name GSAddonApi\nconst LEVEL := 55\n' > "$C/addons/gs_core/gs_core_api.gd"
printf 'class_name GSLog\nstatic func info(_m): pass\n' > "$C/addons/gs_core/gs_log.gd"
commit_tag "$C" v0.1.66
printf 'class_name GSAddonApi\nconst LEVEL := 56\n' > "$C/addons/gs_core/gs_core_api.gd"
printf 'class_name GSLoadBudget\nstatic func launch_value(): return 1\n' > "$C/addons/gs_core/gs_load_budget.gd"
commit_tag "$C" v0.1.67

G="$T/repos/gs-game"; mkrepo gs-game; mkdir -p "$G/addons/gs_game"
printf 'const LEVEL := 9\n' > "$G/addons/gs_game/gs_game_api.gd"
cat > "$G/addons/gs_game/gs_game_load.gd" <<'GD'
extends Node
# GSNotDefinedInComments is only a comment
var label := "GSNotDefinedInStrings"
const SHADER := """
	// GSNotDefinedInShaderComments: a shader comment inside a multi-line string, seen line by line by git grep
"""
func _ready():
	GSLog.info(GSLoadBudget.launch_value())
	self.GSMemberNotAGlobal = 1
GD
printf '{"format":1,"addons":{"gs_core":56}}\n' > "$G/requires.floor.json"
commit_tag "$G" v0.1.69

lock() { printf '# repo\ttag\ngs-core\t%s\ngs-game\tv0.1.69\n' "$1" > "$T/addons.lock"; }
run() { out="$(python3 -I "$ROOT/tools/lock_trees_check.py" "$T/addons.lock" "$@" 2>&1)"; rc=$?; }

lock v0.1.66; run "$T/repos"
eq "a lock below the game's floor fails" "$rc" 1
has "it names the floor" "$out" "needs gs_core level 56 (requires.floor.json); the lock's gs-core v0.1.66 has level 55"
has "it names the class the locked gs-core lacks" "$out" "names GSLoadBudget"
hasnt "a GS word in a comment is not a use" "$out" "GSNotDefinedInComments"
hasnt "a GS word in a shader // comment is not a use" "$out" "GSNotDefinedInShaderComments"
hasnt "a GS word in a string is not a use" "$out" "GSNotDefinedInStrings"
hasnt "a GS word after a dot is a member" "$out" "GSMemberNotAGlobal"

lock v0.1.67; run "$T/repos"
eq "the lock at the floor passes" "$rc" 0
has "and says what it read" "$out" "read 2 locked trees"

# A floor written without the class use is caught alone; a class use without a floor is caught alone.
printf '{"format":1,"addons":{"gs_core":57}}\n' > "$G/requires.floor.json"; commit_tag "$G" v0.1.70
printf '# repo\ttag\ngs-core\tv0.1.67\ngs-game\tv0.1.70\n' > "$T/addons.lock"; run "$T/repos"
eq "a floor above every gs-core tag fails" "$rc" 1
hasnt "with no class complaint" "$out" "names GS"
rm "$G/requires.floor.json"; commit_tag "$G" v0.1.71
printf '# repo\ttag\ngs-core\tv0.1.66\ngs-game\tv0.1.71\n' > "$T/addons.lock"; run "$T/repos"
eq "a class from a newer gs-core fails with no floor written" "$rc" 1
has "naming the class" "$out" "names GSLoadBudget"

printf '{"format":1,"addons":{"gs_net":3}}\n' > "$G/requires.floor.json"; commit_tag "$G" v0.1.72
printf '# repo\ttag\ngs-core\tv0.1.67\ngs-game\tv0.1.72\n' > "$T/addons.lock"; run "$T/repos"
eq "a floor on an addon the lock lacks fails" "$rc" 1
has "naming it" "$out" "gs-net is not in addons.lock"

# No clone with the tag: listed and skipped, not failed (CI without --fetch).
printf '# repo\ttag\ngs-core\tv0.1.99\ngs-game\tv0.1.69\n' > "$T/addons.lock"; run "$T/repos"
eq "a locked tag with no clone is skipped" "$rc" 0
has "and listed" "$out" "gs-core@v0.1.99"
has "and the class check says it was skipped" "$out" "class check skipped"
run; eq "no tree dir is bad input" "$rc" 2

# addons-lock.sh check-pins finds trees under GS_LOCK_REPOS and fails on the floor.
mkdir -p "$T/root/tools" "$T/root/content-lists"
cp "$ROOT"/tools/{addons-lock.sh,lock_trees_check.py,content_lists.sh} "$T/root/tools/"
printf 'entries:\n  - repo: gs-core\n    pin: v0.1.66\n  - repo: gs-game\n    pin: v0.1.69\n' > "$T/root/content-lists/addons.yml"
printf 'gs-core\tv0.1.66\ngs-game\tv0.1.69\n' > "$T/root/addons.lock"
out="$(cd "$T/root" && GS_LOCK_REPOS="$T/repos" GS_LOCK_TREES="$T/empty" bash tools/addons-lock.sh check-pins 2>&1)"; rc=$?
eq "check-pins fails on the floor" "$rc" 1
has "and says why" "$out" "needs gs_core level 56"
sed -i 's/v0.1.66/v0.1.67/' "$T/root/content-lists/addons.yml" "$T/root/addons.lock"
out="$(cd "$T/root" && GS_LOCK_REPOS="$T/repos" GS_LOCK_TREES="$T/empty" bash tools/addons-lock.sh check-pins 2>&1)"; rc=$?
eq "check-pins passes at the floor" "$rc" 0

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]

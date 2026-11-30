#!/usr/bin/env bash
# Offline test of setup.sh's align_locked_clones (setup without --update): a clean addons/.repos clone at another tag
# is moved to the locked one, fetching the tag a shallow clone lacks; one with edits to tracked files stops setup and is
# left as it was; untracked files do not block it; a checkout outside addons/.repos is never touched. Run by tools/check.sh.
set -uo pipefail
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/setup.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
eq() { if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "ok   $1"; else fail=$((fail + 1)); echo "FAIL $1: expected [$3] got [$2]"; fi; }
has() { if grep -q -- "$3" <<<"$2"; then pass=$((pass + 1)); echo "ok   $1"; else fail=$((fail + 1)); echo "FAIL $1: no [$3] in: $2"; fi; }
g() { git -C "$1" -c user.name=t -c user.email=t@t -c commit.gpgsign=false -c tag.gpgsign=false "${@:2}" >/dev/null 2>&1; }

O="$T/origin/gs-core"; mkdir -p "$O/addons/gs_core"; git init -q "$O"
for v in v0.1.66 v0.1.67; do echo "$v" > "$O/addons/gs_core/version.txt"; g "$O" add -A; g "$O" commit -m "$v"; g "$O" tag "$v"; done
tag_of() { git -C "$O" rev-parse "$1^{commit}"; }
head_of() { git -C "$1" rev-parse HEAD; }
fresh() { rm -rf "$T/addons"; mkdir -p "$T/addons/.repos"; git clone -q --depth 1 --branch v0.1.66 "file://$O" "$T/addons/.repos/gs-core" 2>/dev/null; }

body="$(sed -n '/^align_locked_clones() {/,/^}/p' "$SRC")"
[ -n "$body" ] || { echo "FAIL align_locked_clones not found in setup.sh"; exit 1; }
run() {   # run LOCKED_REF DIR...; prints output, then rc on the last line
    ( ADDONS_REPOS="$T/addons/.repos"; LOCKED="$1"; shift
      die() { printf '%s\n' "$1"; exit "${2:-1}"; }; ok() { printf 'ok %s\n' "$1"; }
      lock_ref() { [ -n "$LOCKED" ] && printf '%s\n' "$LOCKED"; }
      eval "$body"; align_locked_clones "$@" ) 2>&1
    echo "rc=$?"
}
C="$T/addons/.repos/gs-core"

fresh; out="$(run v0.1.67 "$C")"
has "a clean clone at another tag is moved" "$out" "rc=0"
has "and says so" "$out" "moved to the locked tag: gs-core@v0.1.67"
eq "it is at the locked tag (fetched into the shallow clone)" "$(head_of "$C")" "$(tag_of v0.1.67)"
out="$(run v0.1.67 "$C")"
eq "a clone at its locked tag is left alone, quietly" "$out" "rc=0"

fresh; echo edit > "$C/addons/gs_core/version.txt"; out="$(run v0.1.67 "$C")"
has "a clone with edits stops setup" "$out" "rc=5"
has "naming the repo, the tag and the way out" "$out" "addons/.repos/gs-core has local changes and is at .*, not the locked v0.1.67"
has "pointing at --update" "$out" "setup.sh --update"
eq "and is left where it was, edits kept" "$(head_of "$C"):$(cat "$C/addons/gs_core/version.txt")" "$(tag_of v0.1.66):edit"

fresh; echo x > "$C/addons/gs_core/version.txt.uid"; chmod +x "$C/addons/gs_core/version.txt"; out="$(run v0.1.67 "$C")"
has "untracked files and a mode change do not block it" "$out" "rc=0"
eq "it moved" "$(head_of "$C")" "$(tag_of v0.1.67)"

fresh; out="$(run v9.9.9 "$C")"
has "a locked tag that cannot be fetched stops setup" "$out" "rc=5"
has "and says so" "$out" "v9.9.9 could not be fetched"

fresh; out="$(run "" "$C")"
eq "no lock ref (TMC_ADDONS_LOCK=off) leaves it alone" "$out:$(head_of "$C")" "rc=0:$(tag_of v0.1.66)"

mkdir -p "$T/sib"; git clone -q --depth 1 --branch v0.1.66 "file://$O" "$T/sib/gs-core" 2>/dev/null
out="$(run v0.1.67 "$T/sib/gs-core")"
eq "a checkout outside addons/.repos is never moved" "$out:$(head_of "$T/sib/gs-core")" "rc=0:$(tag_of v0.1.66)"

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]

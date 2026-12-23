#!/usr/bin/env bash
# Every game's scripts must parse against the addons.lock tags, not the linked working trees.
# Addons a game links beyond the lock are added at their newest v* tag (else HEAD) and listed.
#   tools/check_pinned_parse.sh [GAME...]   default: every games/<dir> that is a git repo with a project.godot
#   PINNED_REF=origin/main                  the game commit to parse (default: the checkout's HEAD); TMPDIR moves the work trees
# A lock older than a game's main fails to compile on the server, and ./server check only
# sees it at boot (2026-11-03: GameSpice Weapon v0.1.36 under FC calling a v0.1.37 method).
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GODOT="${GODOT:-godot}"
SIB="${TMC_SIBLINGS:-}"
# A worktree (hv, ~/wt/<repo>-<task>) has no siblings beside it: use the ones beside the main clone.
if [ -z "$SIB" ]; then
  _common="$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
  if [ -n "$_common" ] && [ "$(dirname "$_common")" != "$ROOT" ]; then SIB="$(dirname "$(dirname "$_common")")"; else SIB="$ROOT/.."; fi
fi
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
bash "$ROOT/tools/check-pinned.sh" "$W/addons" || { echo "FAIL the pinned set did not build" >&2; exit 1; }
games=("$@")
[ ${#games[@]} -gt 0 ] || while read -r g; do games+=("$(basename "$g")"); done < <(. "$ROOT/tools/game_source.sh"; ls -d "$GAMES_REPOS"/*/ "$GAMES_LEGACY"/*/ 2>/dev/null)
PARSE_ERRORS='PARSE_FAIL|SCRIPT ERROR|Parse Error|not declared|Could not (find|resolve)'
fails=0
for g in "${games[@]}"; do
    src="$SIB/$g"; [ -d "$src/.git" ] && [ -f "$src/project.godot" ] || continue
    p="$W/$g"; mkdir -p "$p"
    ref="$(git -C "$src" rev-parse -q --verify "${PINNED_REF:-HEAD}^{commit}")" || { echo "FAIL $g: no commit ${PINNED_REF:-HEAD}"; fails=$((fails+1)); continue; }
    sha="${ref:0:9}"
    git -C "$src" archive "$ref" | tar -x -C "$p"
    mkdir -p "$p/addons"; for a in "$W"/addons/*; do ln -sfn "$a" "$p/addons/$(basename "$a")"; done
    # Addons the game links but addons.lock does not pin (weapon packs, natural-disasters) are their own
    # repos: take the newest v* tag, else HEAD, and print which; an unavailable one is reported, not hidden.
    extra=""
    for l in "$src"/addons/*; do
        [ -L "$l" ] || continue; d="$(basename "$l")"; [ -e "$p/addons/$d" ] && continue
        repo="$(basename "$(dirname "$(dirname "$(readlink -f "$l")")")")"
        ref="$(git -C "$SIB/$repo" tag -l 'v[0-9]*' --sort=-v:refname 2>/dev/null | head -1)"
        if [ -z "$ref" ]; then ref=HEAD; echo "WARN $g: $repo has no v* tag, using HEAD"; fi
        if [ -d "$SIB/$repo/.git" ] && [ -z "$(git -C "$SIB/$repo" ls-tree "$ref" "addons/$d" 2>/dev/null)" ] &&
           git -C "$SIB/$repo" check-ignore -q "addons/$d" && cp -a "$SIB/$repo/addons/$d" "$p/addons/$d"; then
            # In no tag: a git-ignored download (godot-sqlite, the GDExtension binary gs-sql fetches). Copy it.
            extra="$extra $repo:$d(ignored)"
        elif [ -d "$SIB/$repo/.git" ] && git -C "$SIB/$repo" archive "$ref" "addons/$d" 2>/dev/null | tar -x -C "$p"; then
            extra="$extra $repo@$ref"
        else
            echo "FAIL $g: needs $repo ($d) which is not available at $ref"; fails=$((fails+1)); continue 2
        fi
    done
    [ -z "$extra" ] || echo "     $g also pins:$extra"
    tool="$p/addons/gs_core/tools/gs_parse_all.gd"; [ -f "$tool" ] || { echo "FAIL $g: no gs_parse_all in the pinned gs-core"; fails=$((fails+1)); continue; }
    # A crash or hang during import leaves a half-built class cache, so say so rather than parse on.
    timeout 600 "$GODOT" --headless --path "$p" --import >"$W/$g.import.log" 2>&1; irc=$?
    if [ "$irc" -ge 124 ] || grep -aqE 'handle_crash|Program crashed|Segmentation fault' "$W/$g.import.log"; then
        echo "FAIL $g: --import died (exit $irc; 124 = timeout, 139 = SIGSEGV)"
        grep -aE -A12 'handle_crash|Program crashed' "$W/$g.import.log" | head -20
        fails=$((fails+1)); continue
    fi
    (cd "$p" && find . -name '*.gd' -not -path './.godot/*' -not -path './addons/*' | sed 's|^\./||' > "$W/$g.list")
    PARSE_LIST="$W/$g.list" timeout 900 "$GODOT" --headless --path "$p" --script res://addons/gs_core/tools/gs_parse_all.gd >"$W/$g.log" 2>&1
    # Every line, with the file:line Godot prints under each: a cut list hid a second broken script (2026-12-23).
    bad="$(grep -aE -A1 "$PARSE_ERRORS" "$W/$g.log" | grep -aE "$PARSE_ERRORS|^ +at: ")"
    if ! grep -aq '^PARSED ' "$W/$g.log"; then bad="the parse tool did not finish"; fi
    if [ -n "$bad" ]; then echo "FAIL $g $sha against the pinned addons:"; echo "$bad"; fails=$((fails+1)); else echo "ok   $g $sha $(grep -a '^PARSED ' "$W/$g.log")"; fi
done
exit $((fails > 0))

#!/usr/bin/env bash
# `./server cfg-migrate` over a temporary tree holding every old path GSCfgLegacy reads: each one moves,
# a taken new path is reported and left, nothing is lost, and a second run changes nothing.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2
fails=0
bad() { printf '  FAIL %s\n' "$1"; fails=$((fails + 1)); }
good() { printf '  ok   %s\n' "$1"; }

eval "$(sed -n '/^# cfg_migrate_begin/,/^# cfg_migrate_end/p' tools/server.in)"
note() { printf '%s\n' "$1"; }
warn() { printf '%s\n' "$1"; }
die() { printf '%s\n' "$1"; exit "${2:-1}"; }
abs() { case "$1" in /*) printf '%s' "$1" ;; *) printf '%s/%s' "$PROJECT" "$1" ;; esac; }
uname() { echo Linux; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
PROJECT="$tmp/project" CONFIG_DIR=cfg OPT_GAME=arena GODOT="$tmp/runtime/godot" DRY_RUN=""
HOME="$tmp/home" XDG_DATA_HOME="$tmp/data"
cfg="$PROJECT/cfg" user="$XDG_DATA_HOME/TMC server/cfg"

put() { mkdir -p "$(dirname "$1")"; printf 'v: %s\n' "${2:-${1#"$tmp"/}}" > "$1"; }
# <root> <old path> <new path>, one line per legacy location.
map="$cfg|addons/gs_map/a.yml|server/addon/gs_map/a.yml
$cfg|addons/gs-npc/npc/zed/zed.yml|server/addon/gs-npc/npc/zed/zed.yml
$cfg|addons/gs-spawn/spawner/s.yml|server/addon/gs_spawn/spawner/s.yml
$cfg|server/addons/gs_vote/b.yml|server/addon/gs_vote/b.yml
$cfg|server/gs_log/c.yml|server/addon/gs_log/c.yml
$cfg|server/npc/n.yml|server/addon/gs-npc/npc/n.yml
$cfg|server/class/k.yml|server/addon/gs-player-class/class/k.yml
$cfg|server/box/x.yml|server/addon/gs-profile/box/x.yml
$cfg|server/waves/w.yml|server/addon/gs_npc_ai_director/waves/w.yml
$cfg|server/map_zone/z.yml|server/addon/gs_spawn/map_zone/z.yml
$cfg|server/weapon/rifle/rifle.yml|server/game/arena/weapon/rifle/rifle.yml
$cfg|server/games/arena/gs_map/d.yml|server/game/arena/gs_map/d.yml
$cfg|games/arena/gs_map/e.yml|game/arena/gs_map/e.yml
$cfg|games/arena/config/f.yml|game/arena/config/f.yml
$cfg|games/arena/server.yml|server/game/arena/server.yml
$cfg|game/other/server.yml|server/game/other/server.yml
$cfg|user/addons/gs_menu/g.yml|user/addon/gs_menu/g.yml
$cfg|maps.yml|server/addon/gs_map/maps.yml
$cfg|bot_record.yml|server/addon/gs_bot_record/bot_record.yml
$cfg|vote.yml|server/addon/gs_vote/vote.yml
$cfg|addons.yml|content/addons.yml
$cfg|game_rotation.yml|content/games.yml
$cfg|server.yml|server/server.yml
$user|user/addons/gs_menu/h.yml|user/addon/gs_menu/h.yml
$user|addons/gs_map/i.yml|server/addon/gs_map/i.yml
$user|maps.yml|server/addon/gs_map/maps.yml
$tmp/runtime/cfg|addons/gs_map/j.yml|server/addon/gs_map/j.yml"
while IFS='|' read -r root old _new; do put "$root/$old"; done <<<"$map"
put "$cfg/addons/namespaces.txt" mine
# Taken new paths: a new file, and two old ones for one place (the stronger moves).
put "$cfg/addons/gs_map/taken.yml" old-taken; put "$cfg/server/addon/gs_map/taken.yml" new-taken
put "$cfg/server/addons/gs_map/two.yml" stronger; put "$cfg/addons/gs_map/two.yml" weaker
ln -s nowhere "$cfg/addons/gs_map/link.yml"
printf 'net_port: 1\n' > "$cfg/net.yml"
count() { find "$tmp" -type f ! -path '*.bak/*' | wc -l; }
before="$(count)"
snapshot() { find "$tmp" \( -type f -o -type l \) -exec ls -ld --time-style=+ {} + | awk '{$1=$2=$3=$4=""; print}' | sort; }

first="$(snapshot)"
out="$( (DRY_RUN=1; do_cfg_migrate) 2>&1)" || bad "dry run exits non-zero: $out"
if [ "$(snapshot)" = "$first" ]; then good "dry run changes nothing"; else bad "dry run changed the tree"; fi
grep -q 'conflict: server/addon/gs_map/two.yml' <<<"$out" && good "dry run reports two old files for one path" || bad "dry run misses the double: $out"

out="$( (do_cfg_migrate) 2>&1)" || bad "run exits non-zero: $out"
while IFS='|' read -r root old new; do
    if [ ! -e "$root/$old" ] && [ "$(cat "$root/$new" 2>/dev/null | head -1)" = "v: ${root#"$tmp"/}/$old" ]; then
        good "${root#"$tmp"/}/$old -> $new"
    else
        bad "${root#"$tmp"/}/$old did not reach $new"
    fi
done <<<"$map"
[ "$(cat "$cfg/addon/namespaces.txt" 2>/dev/null)" = "v: mine" ] && good "namespaces.txt is under cfg/addon" || bad "namespaces.txt is not under cfg/addon"
[ "$(cat "$cfg/server/addon/gs_map/taken.yml")" = "v: new-taken" ] && [ "$(cat "$cfg/addons/gs_map/taken.yml")" = "v: old-taken" ] \
    && grep -q 'conflict: server/addon/gs_map/taken.yml' <<<"$out" && good "a new file is kept and reported" || bad "taken.yml: $out"
[ "$(cat "$cfg/server/addon/gs_map/two.yml")" = "v: stronger" ] && [ "$(cat "$cfg/addons/gs_map/two.yml")" = "v: weaker" ] \
    && good "the stronger of two old files moves, the other stays" || bad "two.yml resolved wrongly"
[ -L "$cfg/addons/gs_map/link.yml" ] && grep -q 'link.yml is a link' <<<"$out" && good "a link is left and reported" || bad "link: $out"
grep -q '^net_port: 1' "$cfg/server/server.yml" && [ -f "$cfg.bak/net.yml" ] && good "net.yml is merged, with a copy" || bad "net.yml"
# net.yml is appended into server.yml, so one file fewer.
[ "$(count)" -eq $((before - 1)) ] && good "no file lost" || bad "file count $before -> $(count)"

second="$(snapshot)"
out="$( (do_cfg_migrate) 2>&1)" || bad "second run exits non-zero: $out"
[ "$(snapshot)" = "$second" ] && good "a second run changes nothing" || bad "second run changed the tree: $out"

# With no game known, a game-owned kind stays and is reported.
put "$cfg/server/noblock/q.yml"
out="$( (OPT_GAME=""; do_cfg_migrate) 2>&1)"
[ -f "$cfg/server/noblock/q.yml" ] && grep -q 'server/noblock/: cannot tell' <<<"$out" && good "an unknown kind stays and is reported" || bad "noblock: $out"

# game: in server.yml reaches this as GAME_NOW, in owner/repo@version form too.
out="$( (OPT_GAME="" GAME_NOW=someone/noblock@1.2.0; do_cfg_migrate) 2>&1)"
[ -f "$cfg/server/game/noblock/noblock/q.yml" ] && good "game: from the config file names the game" || bad "game from file: $out"

# A different, older backup is never overwritten.
put "$cfg/vote.yml" second-vote; rm "$cfg/server/addon/gs_vote/vote.yml"
(do_cfg_migrate) >/dev/null 2>&1
[ "$(cat "$cfg.bak/vote.yml.1" 2>/dev/null)" = "v: second-vote" ] && good "an older backup is kept" || bad "backup overwritten"

[ "$fails" -eq 0 ] && { echo "check_cfg_migrate: passed"; exit 0; }
echo "check_cfg_migrate: $fails failed"; exit 1

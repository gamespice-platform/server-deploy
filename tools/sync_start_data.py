#!/usr/bin/env python3
"""Copies each game's start menu data (game/start.json: maps, modes, options) into the client shell.

The shell shows a game's play page before that game is downloaded, so it carries a copy: client/start/<slug>.json, and the
map pictures (game/map_previews/<id>.webp or .jpg, with the marker that keeps a .jpg out of the importer) in client/start/previews/<slug>/. Maps
of map packs are not listed in the copy: the shell reads the published packs. Fatal Contact's published list is a file in the game, so its rows are written from it.

    tools/sync_start_data.py [--games DIR]           write the copies
    tools/sync_start_data.py [--games DIR] --check   fail when a copy differs, or an option's default is not the game's own

DIR holds the game checkouts (default: beside this one). A game that is not there is skipped, and named.
"""
import argparse
import json
import re
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "client" / "start"
KEPT = ("id", "name", "bots", "max_players", "maps", "modes", "options", "collections")
TYPES = {"bool", "int", "float", "string", "choice"}
# Options no *_config.gd holds: gs-bot's own.
SHARED = {"bot_quota", "bot_difficulty"}
# Defaults no config field holds: the client's own fallback, and a cvar named from a table.
ELSEWHERE = {"dd_bots": "0", "pg_max_props": "200", "fc_respawn_min_team1": "0", "fc_respawn_min_team2": "0"}
BUILT_IN = "maps/fc_map_imported.gd"
PUBLISHED = "game/fc_published_packs.json"
PACK_PREFIX = "fc-surf-dm-maps-"
GROUPS = (("surf_", "Combat surf"), ("gg-", "Gun game"), ("cp-", "Control point"), ("cp_", "Control point"),
          ("ctf-", "Capture the flag"), ("ctf_", "Capture the flag"))


def pictures_in(folder: Path) -> dict:
    return {p.name: p for p in sorted(folder.glob("*")) if p.name.endswith((".webp", ".jpg", ".jpg.import"))}


def pretty(map_id: str) -> str:
    """The game's own FcMapsCatalogue.pretty_name."""
    return " ".join(w[:1].upper() + w[1:] if w == w.lower() else w for w in re.split(r"[_\- ]+", map_id) if w)


def published_rows(game: Path) -> list:
    path = game / PUBLISHED
    if not path.is_file():
        return []
    doc = json.loads(path.read_text())
    ids = re.search(r"static func ids\(\)[^\n]*\n\s*return \[([^\]]*)\]", (game / BUILT_IN).read_text())
    rows = [{"id": i, "name": pretty(i.removeprefix("dm_")), "group": "Built in"} for i in re.findall(r'"(\w+)"', ids[1])]
    for key in doc["packs"]:
        pack = key.split("@")[0]
        map_id = pack.split("/")[-1].removeprefix(PACK_PREFIX)
        map_id = doc.get("aliases", {}).get(map_id, map_id)
        row = {"id": map_id, "name": pretty(map_id), "group": next((g for p, g in GROUPS if map_id.startswith(p)), "Deathmatch"),
               "delivery": "game", "pack": pack}
        modes = [m for m in doc.get("modes", {}).get(map_id, "").split(",") if m]
        if modes:
            row["modes"] = modes
        rows.append(row)
    return rows


def rendered(game: Path) -> str:
    data = json.loads((game / "game/start.json").read_text())
    kept = {k: data[k] for k in KEPT if k in data}
    extra = published_rows(game)
    if extra:
        kept["maps"] = kept.get("maps", []) + extra
    lines = []
    for key, value in kept.items():
        if isinstance(value, list):
            rows = ",\n".join("\t\t" + json.dumps(v, ensure_ascii=False) for v in value)
            lines.append(f'\t"{key}": [\n{rows}\n\t]')
        else:
            lines.append(f'\t"{key}": {json.dumps(value, ensure_ascii=False)}')
    return "{\n" + ",\n".join(lines) + "\n}\n"


def defaults(game: Path) -> dict:
    """Every numeric, bool and enum default of the game's config scripts, by field name."""
    found = {}
    for path in sorted((game / "game").glob("*_config.gd")) + sorted((game / "game").glob("*_config_*.gd")):
        text = path.read_text()
        names = {m[1]: m[2].strip() for m in re.finditer(r"^const (\w+)[^=\n]*= *([^#\n]+)", text, re.M)}
        for body in re.findall(r"^enum \w* *\{([^}]*)\}", text, re.M):
            for at, name in enumerate(n.strip() for n in re.sub(r"#.*", "", body).split(",") if n.strip()):
                names[name.split("=")[0].strip()] = name.split("=")[1].strip() if "=" in name else str(at)
        for m in re.finditer(r"^(?:@export\S*(?:\([^\n]*?\))? +)?var (\w+)[^=\n]*= *([^#\n]+)", text, re.M):
            value = m[2].strip()
            found.setdefault(m[1], names.get(value.split(".")[-1], value) if re.fullmatch(r"[A-Za-z_.]+", value) else value)
    return found


def mode_default(game: Path, mode: str, field: str):
    """The default of a field a game sets per mode (`<game>_mode_<mode>_<field>`), or None. Read from the preset script with a function per mode."""
    texts = [p.read_text() for p in sorted((game / "game").glob("*.gd"))]
    for text in texts:
        body = re.search(rf"^static func {re.escape(mode)}\(\).*?(?=^\S|\Z)", text, re.M | re.S)
        own = re.search(rf"^(?:@export.* )?var {re.escape(field)}\b[^=\n]*= *([^#\n]+)", text, re.M)
        if body and own:
            found = re.search(rf"\.{re.escape(field)} = ([^#\n]+)", body[0]) or own
            value = found[1].strip()
            constant = re.compile(rf"^const {re.escape(value.split('.')[-1])}\b[^=\n]*= *([^#\n]+)", re.M)
            return next((m[1].strip() for m in map(constant.search, texts) if m), value)
    return None


def same(want, text: str) -> bool:
    if isinstance(want, bool):
        return text == str(want).lower()
    try:
        return abs(float(want) - float(text)) < 1e-6
    except ValueError:
        return str(want) == text.strip("&\"")


def problems(game: Path) -> list:
    data = json.loads((game / "game/start.json").read_text())
    own = defaults(game)
    modes = {m["id"] for m in data.get("modes", [])}
    out = []
    for spec in data.get("options", []):
        key = spec["key"]
        if spec["type"] not in TYPES:
            out.append(f"{key}: unknown type {spec['type']}")
        if spec["type"] == "choice" and spec["default"] not in [c["value"] for c in spec["choices"]]:
            out.append(f"{key}: the default is not one of the choices")
        if set(spec.get("modes", [])) - modes:
            out.append(f"{key}: names a mode the game does not list")
        field = key.split("_", 1)[1]
        if key in SHARED:
            continue
        if key in ELSEWHERE:
            if not same(spec["default"], ELSEWHERE[key]):
                out.append(f"{key}: default {spec['default']!r}, but the game's own is {ELSEWHERE[key]}")
            continue
        per_mode = re.fullmatch(r"[a-z0-9]+_mode_(\w+)", key)
        mode = next((m for m in modes if per_mode and per_mode[1].startswith(m + "_")), "")
        if mode and field not in own:
            value = mode_default(game, mode, per_mode[1][len(mode) + 1:])
            if value is None:
                out.append(f"{key}: the game has no such setting")
            elif not same(spec["default"], value):
                out.append(f"{key}: default {spec['default']!r}, but the mode's own is {value}")
            continue
        if field not in own:
            text = "\n".join(p.read_text() for p in (game / "game").glob("*.gd"))
            if f'"{key}"' not in text:
                out.append(f"{key}: the game has no such setting")
        elif not same(spec["default"], own[field]):
            out.append(f"{key}: default {spec['default']!r}, but the game's own is {own[field]}")
    return out


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--games", type=Path, default=ROOT.parent)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    bad = 0
    for slug in json.loads((ROOT / "client/start.json").read_text())["games"]:
        game, copy = args.games / slug, OUT / f"{slug}.json"
        if not (game / "game/start.json").is_file():
            print(f"skipped {slug}: no checkout in {args.games}")
            if not copy.is_file():
                print(f"FAIL {slug}: {copy.relative_to(ROOT)} is missing")
                bad += 1
            continue
        for line in problems(game):
            print(f"FAIL {slug}: {line}")
            bad += 1
        text = rendered(game)
        pictures = pictures_in(game / "game/map_previews")
        held = OUT / "previews" / slug
        if args.check:
            stale = not copy.is_file() or copy.read_text() != text
            theirs = pictures_in(held)
            stale = stale or theirs.keys() != pictures.keys() or any(theirs[n].read_bytes() != p.read_bytes() for n, p in pictures.items())
            if stale:
                print(f"FAIL {slug}: the shell's copy differs from the game's; run tools/sync_start_data.py")
                bad += 1
            continue
        OUT.mkdir(parents=True, exist_ok=True)
        copy.write_text(text)
        if pictures:
            held.mkdir(parents=True, exist_ok=True)
        for old in pictures_in(held).values():
            if old.name not in pictures:
                old.unlink()
        for name, path in pictures.items():
            shutil.copyfile(path, held / name)
    print("start data: %s" % ("%d problem(s)" % bad if bad else "ok"))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""What a player downloads before a game is playable the first time, per game, against a budget.

A browser that joined a game once fetched ~912 MiB: every game addon pack and a map pack of 1.5 GB came
with it. Nothing failed, because every file was wanted by somebody. This adds up what one join asks for:

  own pack    files in no download group, plus the largest single group (one map's lightmaps, say)
  addons      the game addons its requires.json (or requires.floor.json) names: in a browser only the
              groups its web_early_groups.json names, whole without that file; natively whole
  map pack    with `maps_delivery: client` in game.yml: files in no group plus the largest map's group,
              or the WHOLE pack when it has no groups. Other games' map packs stay on the server.

Counted as the client fetches it (gs-cloud's downloader): one object per content, small files as one
bundle when most of it is wanted. The framework gs-* addons every game shares (~70 MB) and the store
slices of a converted map (its art, fetched while it loads) are not counted.

  tools/first_join_budget.py                 the published packs against tools/first_join_budgets.json
  tools/first_join_budget.py --update        lower budgets that packs now beat (never raises one)
  tools/first_join_budget.py --tree gamemann/playlot-maps=DIR
                                             as if the pack were published with DIR's groups.json,
                                             web_early_groups.json and pack-exclude-dirs, before publishing it
  tools/first_join_budget.py --selftest      offline check of the arithmetic
"""
import argparse, base64, hashlib, json, os, re, sys, urllib.error, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
ORIGIN = os.environ.get("CONTENT_ORIGIN", "https://content.gamespice.net/content").rstrip("/")
BUDGETS = os.path.join(HERE, "first_join_budgets.json")
MB = 1e6
MARGIN = 1.10  # a budget is the measured size plus this, and at least 1 MB
# Addon directory -> the pack that carries it. Only packs a game downloads on its own; the rest is framework.
ADDON_PACKS = {
    "fc_weapons": "gamemann/fc-weapons",
    "zee_weapons": "gamemann/zee-gs-weapons",
    "zz_modern_weapons": "gamemann/zz-modern-weapons",
    "natural_disasters": "gamemann/natural-disasters",
}
# Groups of a map pack that are not one map's files: raw art for when its store slices are missing, and a whole library.
FALLBACK_GROUP = re.compile(r"(-art|^stores|^library)$")
MOBILE_TEXTURE = re.compile(r"\.(etc2|astc)\.ctex$")


def get(url):
    request = urllib.request.Request(url, headers={"User-Agent": "curl/8 first-join-budget"})
    with urllib.request.urlopen(request, timeout=60) as r:
        return r.read()


def pattern_matches(pattern, path):
    if pattern.endswith("/"):
        return path.startswith(pattern)
    rx = re.escape(pattern).replace(r"\*", ".*").replace(r"\?", ".")
    return re.fullmatch(rx, path, re.S) is not None


def rules_of(doc):
    out = []
    for key, value in doc.items():
        out += [(p, key) for p in value] if isinstance(value, list) else [(key, value)]
    return out


def regroup(files, rules):
    """The groups each file would be published with under groups.json's rules."""
    owners = {}
    for f in files:
        asset = f["path"].removesuffix(".import")
        owners[hashlib.md5(("res://" + asset).encode()).hexdigest()] = asset
    for f in files:
        names = {f["path"], f["path"].removesuffix(".import")}
        if f["path"].startswith("_imported/"):
            names.add(owners.get(f["path"].rsplit("-", 1)[-1][:32], f["path"]))
        f["groups"] = sorted({g for p, g in rules if any(pattern_matches(p, n) for n in names)})


def without_dirs(files, dirs):
    """The files left when the pack leaves out `dirs` (a name at any depth) and what was imported from them."""
    def inside(f):
        return bool(set(f["path"].split("/")[:-1]) & dirs)
    gone = {hashlib.md5(("res://" + f["path"].removesuffix(".import")).encode()).hexdigest() for f in files if inside(f)}
    return [f for f in files if not inside(f)
            and not (f["path"].startswith("_imported/") and f["path"].rsplit("-", 1)[-1][:32] in gone)]


def inherit(files):
    """An imported output with no group takes its asset's, as gs-cloud reads a manifest (API 50)."""
    groups = {}
    for f in files:
        if f.get("groups") and not f["path"].startswith("_imported/"):
            asset = f["path"].removesuffix(".import")
            groups[hashlib.md5(("res://" + asset).encode()).hexdigest()] = f["groups"]
    for f in files:
        if f["path"].startswith("_imported/") and not f.get("groups"):
            f["groups"] = groups.get(f["path"].rsplit("-", 1)[-1][:32], [])


class Pack:
    def __init__(self, manifest, docs, tree=""):
        self.manifest, self.docs, self.tree = manifest, docs, tree
        self.files = [f for f in manifest["files"] if f.get("side", "both") != "server"]
        excluded = re.search(r"pack-exclude-dirs:\s*['\"]?([^'\"\n]+)", self.text(".github/workflows/release.yml")) if tree else None
        if excluded:
            self.files = without_dirs(self.files, set(excluded.group(1).split()))
        rules = self.doc("groups.json") if tree else None
        if rules:
            regroup(self.files, rules_of(rules))
        else:
            inherit(self.files)

    def text(self, path):
        if self.tree and path in ("groups.json", "web_early_groups.json", "game.yml", ".github/workflows/release.yml"):
            file = os.path.join(self.tree, path)
            return open(file, encoding="utf-8").read() if os.path.exists(file) else ""
        return self.docs(self.manifest, path)

    def doc(self, path):
        text = self.text(path)
        return json.loads(text) if text else {}

    def groups(self):
        return sorted({g for f in self.files for g in f.get("groups") or []})

    def wire(self, wanted, web):
        """Bytes fetched for `wanted` groups (None = all): the ungrouped files and those in a wanted group."""
        files = [f for f in self.files
                 if wanted is None or not f.get("groups") or set(f["groups"]) & set(wanted)]
        if web:
            files = [f for f in files if not MOBILE_TEXTURE.search(f["path"])]
        objects = {f["sha256"]: f["size"] for f in files}
        total = sum(objects.values())
        bundle = self.manifest.get("bundle")
        if bundle:
            small = [s for s in objects.values() if s <= bundle["max_object_bytes"]]
            if len(small) >= 8 and sum(small) * 2 >= bundle["size"]:
                total += bundle["size"] - sum(small)
        return total

    def with_largest_group(self, web):
        names = [g for g in self.groups() if not FALLBACK_GROUP.search(g)]
        base = self.wire([], web)
        largest = max(((self.wire([g], web), g) for g in names), default=(base, ""))
        return base, largest[0], largest[1]


def join(game, load, map_packs):
    """{web, native, parts}: bytes of one first join of `game` (a pack id)."""
    own = load(game)
    parts, web, native = [], 0, 0
    base, size, name = own.with_largest_group(True)
    parts.append(("own" + (" +" + name if name else ""), size))
    web += size
    native += own.wire(None, False)
    needs = {a for p in ("requires.json", "requires.floor.json") for a in own.doc(p).get("addons") or {}}
    early = own.doc("web_early_groups.json")
    for addon in sorted(needs & set(ADDON_PACKS)):
        pack = load(ADDON_PACKS[addon])
        named = early.get(addon)
        # A group the published pack does not have yet narrows nothing: its files are ungrouped there.
        size = pack.wire(named if isinstance(named, list) and "*" not in named else None, True)
        parts.append((addon, size))
        web += size
        native += pack.wire(None, False)
    if re.search(r"^\s*maps_delivery:\s*client\b", own.text("game.yml"), re.M):
        for key in map_packs.get(game, []):
            pack = load(key)
            base, size, name = pack.with_largest_group(True)
            parts.append((key.split("/")[1] + (" +" + name if name else " (whole)"), size))
            web += size
            native += pack.with_largest_group(False)[1]
    return {"web": web, "native": native, "parts": parts}


def published(trees):
    cache = {}

    def docs(manifest, path):
        for f in manifest["files"]:
            if f["path"] == path:
                return get("%s/%s/%s/objects/%s/%s" % (ORIGIN, manifest["content_id"], manifest["version"],
                                                       f["sha256"][:2], f["sha256"])).decode("utf-8")
        return ""

    def load(pack_id):
        if pack_id not in cache:
            version = json.loads(get("%s/%s/latest.json" % (ORIGIN, pack_id)))["version"]
            doc = json.loads(get("%s/%s/%s/manifest.json" % (ORIGIN, pack_id, version)))
            if "payload" in doc:
                raw = doc["payload"].replace("-", "+").replace("_", "/")
                doc = json.loads(base64.b64decode(raw + "=" * (-len(raw) % 4)))
            cache[pack_id] = Pack(doc, docs, trees.get(pack_id, ""))
        return cache[pack_id]
    return load


def verdict(sizes, budget):
    """The kinds over budget; a game with no budget is over it, so a new game gets one."""
    return [k for k in ("web", "native") if sizes[k] > (budget or {}).get(k, 0) * MB]


def selftest():
    def f(path, size, groups=None):
        return {"path": path, "size": size, "sha256": hashlib.sha256(path.encode()).hexdigest(), "groups": groups or []}

    def pack(files, texts=None, bundle=None):
        m = {"files": files}
        if bundle:
            m["bundle"] = bundle
        return Pack(m, lambda _m, p: (texts or {}).get(p, ""))
    owner = "_imported/a.png-%s.s3tc.ctex" % hashlib.md5(b"res://m/a.png").hexdigest()
    maps = pack([f("list.json", 1), f("m/a.png.import", 10, ["a"]), f(owner, 100), f("b", 50, ["b"]), f("s", 9000, ["a-art"])])
    game = pack([f("game.pck", 5), f("x.etc2.ctex", 7)], {
        "game.yml": "metadata:\n  maps_delivery: client\n",
        "requires.json": '{"addons": {"zee_weapons": 1, "gs_core": 3}}',
        "web_early_groups.json": '{"zee_weapons": ["g1"]}'})
    zee = pack([f("api.gd", 2), f("g1", 20, ["g1"]), f("g2", 200, ["g2"])])
    load = {"o/g": game, "gamemann/zee-gs-weapons": zee, "o/maps": maps}.__getitem__
    got = join("o/g", load, {"o/g": ["o/maps"]})
    small = [f("s%d" % i, 10) for i in range(10)]
    checks = [
        (got["web"] == 5 + 22 + 111, "a web join: the game, its early weapons, the list and one map"),
        (got["native"] == 12 + 222 + 111, "a native join takes the whole addon"),
        (join("o/g", load, {})["web"] == 27, "no map pack, no map bytes"),
        (pack(small, bundle={"size": 60, "max_object_bytes": 10}).wire(None, True) == 60, "small files come as the bundle"),
        (pack(small[:4], bundle={"size": 60, "max_object_bytes": 10}).wire(None, True) == 40, "a few come one by one"),
        (verdict({"web": 2 * MB, "native": 1}, {"web": 1, "native": 1}) == ["web"], "over budget is said"),
        (verdict({"web": 1, "native": 1}, None) == ["web", "native"], "a game with no budget fails"),
        (pattern_matches("worlds/", "worlds/a/b") and pattern_matches("w*.ctex", "wx/y.ctex") and not pattern_matches("w", "wx"), "patterns read as gs-cloud's"),
        (without_dirs([f("m/a.png.import", 1), f(owner, 100), f("n/b", 3)], {"m"}) == [f("n/b", 3)],
         "a folder left out of the pack takes its imported output with it"),
    ]
    for ok, what in checks:
        print("%s %s" % ("ok  " if ok else "FAIL", what))
    bad = sum(not ok for ok, _ in checks)
    print("first_join_budget: %d checks, %d failed" % (len(checks), bad))
    return 1 if bad else 0


def main():
    ap = argparse.ArgumentParser(description="First-join download per game against a budget")
    ap.add_argument("--update", action="store_true", help="lower the budgets packs now beat; add games with none")
    ap.add_argument("--tree", action="append", default=[], metavar="ID=DIR")
    ap.add_argument("--parts", action="store_true", help="show what each web join is made of")
    ap.add_argument("--selftest", action="store_true")
    args = ap.parse_args()
    if args.selftest:
        return selftest()
    trees = dict(t.split("=", 1) for t in args.tree)
    games = [l.strip() for l in open(os.path.join(HERE, "release_games.txt")) if l.strip() and l[0] != "#"]
    map_packs = json.load(open(os.path.join(HERE, "..", "client", "solo.json")))["maps"]
    budgets = json.load(open(BUDGETS)) if os.path.exists(BUDGETS) else {}
    load = published(trees)
    failed = 0
    try:
        get(ORIGIN + "/" + games[0] + "/latest.json")
    except (urllib.error.URLError, OSError) as e:
        print("SKIP first-join budgets: %s is not reachable (%s)" % (ORIGIN, e))
        return 0
    for game in games:
        try:
            sizes = join(game, load, map_packs)
        except (urllib.error.URLError, OSError, KeyError, ValueError) as e:
            print("FAIL %-32s could not be measured: %s" % (game, e))
            failed += 1
            continue
        if args.update:
            entry = budgets.setdefault(game, {})
            for k in ("web", "native"):
                fit = round(max(sizes[k] / MB * MARGIN, sizes[k] / MB + 1), 1)
                entry[k] = min(entry.get(k, fit), fit)
        over = verdict(sizes, budgets.get(game))
        failed += bool(over)
        b = budgets.get(game) or {}
        print("%s %-32s web %7.1f / %7.1f MB   native %7.1f / %7.1f MB" % (
            "FAIL" if over else "ok  ", game, sizes["web"] / MB, b.get("web", 0), sizes["native"] / MB, b.get("native", 0)))
        if args.parts or over:
            print("       " + ", ".join("%s %.1f" % (n, s / MB) for n, s in sizes["parts"]))
    if args.update:
        with open(BUDGETS, "w") as out:
            json.dump(budgets, out, indent="\t", sort_keys=True)
            out.write("\n")
    if failed:
        print("A first join grew. Put what one map or one weapon needs in its own download group (the pack's groups.json,\n"
              "web_early_groups.json), or say why the game needs it all in the commit that raises the budget by hand.")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Checks the locked addon trees against each other: floors, and classes one names that no locked tree defines.

  lock_trees_check.py LOCK DIR [DIR...]

LOCK is addons.lock (repo<TAB>ref). Each DIR holds clones named by repository (addons/.repos, a shared
--addons-dir, a cache --fetch filled); the first clone whose git has the locked tag is read. Only git objects
at the tag are read (git show / git grep), so a clone's checkout, local edits and untracked files never count.

FAILS (exit 1) on:
  - a repo whose requires.floor.json at its locked tag asks for an addon level above the LEVEL in that addon's
    <name>_api.gd at ITS locked tag, or names an addon the lock does not have (2026-11-30: gs-game v0.1.69
    needs gs-core 56 for GSLoadBudget; the lock had gs-core v0.1.66 at level 55, and the shell smoke failed)
  - a GS* class an addon's scripts name, at its locked tag, that is defined by none of the locked trees (the same
    incident, caught even where the floor was never written). Comments and strings are ignored; a name after a
    `.` is a member, not a global; consts, enums and inner classes count as definitions.
A locked repo with no clone here is listed and skipped (exit 0 when nothing else failed). Exit 2 on bad input.
Cost: one `git show` per api/floor file and one `git grep` per locked tree; no network.
"""
import json
import os
import re
import subprocess
import sys

# Repository -> its addon folder(s), as setup.sh's addon_repo() maps them the other way.
ADDON_DIRS = {"zee-gs-weapons": ["zee_weapons"], "fc-weapons": ["fc_weapons", "arena_weapons"]}  # gs-rename: keep (legacy id)
GS_WORD = re.compile(r"(?<![\w.])GS[A-Z][A-Za-z0-9_]*")
DEFINES = re.compile(r"^\s*(?:class_name|class|const|enum|var|static var)\s+(GS[A-Z]\w*)", re.M)
STRING = re.compile(r'"""[\s\S]*?"""|"(?:[^"\\\n]|\\.)*"|\'(?:[^\'\\\n]|\\.)*\'|&"(?:[^"\\\n]|\\.)*"')
LEVEL = re.compile(r"^const\s+LEVEL\s*:?=\s*(\d+)", re.M)


def git(repo, *args):
    r = subprocess.run(["git", "-C", repo, *args], capture_output=True, text=True, errors="replace")
    return r.stdout if r.returncode == 0 else None


def addon_dirs(repo):
    return ADDON_DIRS.get(repo, [repo.replace("-", "_")])


def repo_of(addon):
    for repo, dirs in ADDON_DIRS.items():
        if addon in dirs:
            return repo
    return addon.replace("_", "-")


def find_tree(repo, ref, roots):
    for root in roots:
        d = os.path.join(root, repo)
        if os.path.isdir(d) and git(d, "rev-parse", "-q", "--verify", "refs/tags/%s^{commit}" % ref):
            return d
    return None


def strip_code(text):
    out = []
    for line in STRING.sub('""', text).splitlines():
        # `#` ends GDScript code; `//` is no GDScript operator, only a comment in shader code held in a multi-line
        # string, which git grep shows one line at a time (gs-player-char v0.1.91 named GSPlayerViewArmsMesh that way).
        out.append(re.sub(r"(#|//).*", "", line))
    return "\n".join(out)


def main(argv):
    if len(argv) < 3:
        print(__doc__.split("\n\n")[1], file=sys.stderr)
        return 2
    lock = {}
    try:
        with open(argv[1], encoding="utf-8") as f:
            for line in f:
                if line.startswith("#") or "\t" not in line:
                    continue
                repo, ref = line.rstrip("\n").split("\t")[:2]
                lock[repo] = ref
    except OSError as e:
        print("lock_trees_check: %s" % e, file=sys.stderr)
        return 2
    roots = argv[2:]

    trees, missing = {}, []
    for repo, ref in sorted(lock.items()):
        d = find_tree(repo, ref, roots)
        if d:
            trees[repo] = d
        else:
            missing.append("%s@%s" % (repo, ref))

    level, used, defined, floors = {}, {}, set(), {}
    for repo, d in trees.items():
        ref = "refs/tags/" + lock[repo]
        for a in addon_dirs(repo):
            api = git(d, "show", "%s:addons/%s/%s_api.gd" % (ref, a, a))
            if api is not None:
                m = LEVEL.search(api)
                level[a] = int(m.group(1)) if m else 1
            elif git(d, "cat-file", "-e", "%s:addons/%s" % (ref, a)) is not None:
                level[a] = 1  # an addon that declares no level is at the baseline (GSAddonApi.BASELINE)
        fl = git(d, "show", "%s:requires.floor.json" % ref)
        if fl is not None:
            try:
                floors[repo] = {str(k): int(v) for k, v in (json.loads(fl).get("addons") or {}).items()}
            except (ValueError, AttributeError) as e:
                print("  !!    %s %s: requires.floor.json does not parse: %s" % (repo, lock[repo], e))
                floors[repo] = None
        # One grep per tree: every .gd line naming a GS* word, file:line kept so a hit can be named.
        specs = ["addons/%s/*.gd" % a for a in addon_dirs(repo)]
        out = git(d, "grep", "-I", "-E", r"GS[A-Z]", ref, "--", *specs) or ""
        by_file = {}
        for line in out.splitlines():
            # ref:path:text
            _, _, rest = line.partition(":")
            path, _, text = rest.partition(":")
            by_file.setdefault(path, []).append(text)
        for path, lines in by_file.items():
            code = strip_code("\n".join(lines))
            defined.update(DEFINES.findall(code))
            for w in GS_WORD.findall(code):
                used.setdefault(w, {}).setdefault(repo, path)

    bad = 0
    for repo, fl in sorted(floors.items()):
        if fl is None:
            bad = 1
            continue
        for addon, need in sorted(fl.items()):
            dep = repo_of(addon)
            if dep not in lock:
                print("  !!    %s %s needs %s level %d, and %s is not in addons.lock" % (repo, lock[repo], addon, need, dep))
                bad = 1
            elif dep not in trees:
                continue  # listed below as not checked
            elif level.get(addon, 0) < need:
                print("  !!    %s %s needs %s level %d (requires.floor.json); the lock's %s %s has level %d"
                      % (repo, lock[repo], addon, need, dep, lock[dep], level.get(addon, 0)))
                bad = 1

    if not missing:
        for w, where in sorted(used.items()):
            if w in defined:
                continue
            for repo, path in sorted(where.items()):
                print("  !!    %s %s names %s (%s), which no locked addon tree defines; the addon that has it is locked at a tag before it"
                      % (repo, lock[repo], w, path))
                bad = 1
    elif used:
        print("  ..    class check skipped: it needs every locked tree, and %d are not here" % len(missing))

    if missing:
        print("  ..    %d locked repos have no clone with their tag here, floors toward them not checked: %s"
              % (len(missing), " ".join(missing[:12]) + (" ..." if len(missing) > 12 else "")))
    if trees:
        print("  ok    read %d locked trees: %d floor files, %d GS classes defined" % (len(trees), len(floors), len(defined)))
    return bad


if __name__ == "__main__":
    sys.exit(main(sys.argv))

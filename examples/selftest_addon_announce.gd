class_name SelftestAddonAnnounce
extends RefCounted

## The addon set a server announces: lock and overlay translation, namespaces, scoped announce and download groups. Run by `selftest.gd`, which keeps the counters: every check goes through its `_check`.

var t: Node


func _init(p_test: Node) -> void:
	t = p_test


func _section(title: String) -> void:
	t._section(title)


func _done() -> void:
	t._done()


func _check(condition: bool, what: String, detail: String = "") -> bool:
	return t._check(condition, what, detail)


func _test_addon_announce() -> void:
	_section("the addon set a server announces")
	var lock := "arena-weapons\tv1.4.10\ngs-core\tv0.1.30\n"  # gs-rename: keep (legacy id, see audit_old_names.allow)
	var out := TmcAddonSet.addon_set_from(lock, PackedStringArray(["arena_weapons", "gs_core"]))  # gs-rename: keep (legacy id, see audit_old_names.allow)
	_check(out.size() == 2 and out[0]["id"] == "gamemann/fc-weapons" and out[0]["repo"] == "fc-weapons" and out[0]["version"] == "1.4.10", "a game addon's pack is announced under its author and published name, at the lock's version")
	var renamed := TmcAddonSet.addon_set_from("fc-weapons\tv1.4.11\n", PackedStringArray(["arena_weapons"]))  # gs-rename: keep (legacy id, see audit_old_names.allow)
	_check(renamed.size() == 1 and renamed[0]["id"] == "gamemann/fc-weapons" and renamed[0]["version"] == "1.4.11", "a lock under the renamed repository's name announces the same pack")
	_check(TmcAddonNamespaces.lock_repo("arena_weapons") == "fc-weapons" and TmcAddonNamespaces.lock_repo("fc_weapons") == "fc-weapons", "fc_weapons and its legacy arena_weapons are both locked as fc-weapons")  # gs-rename: keep (legacy id, see audit_old_names.allow)
	_check(TmcAddonNamespaces.dir_for("fc-weapons") == "fc_weapons" and TmcAddonNamespaces.dir_for("arena-weapons") == "fc_weapons", "fc-weapons, by either repository name, installs to fc_weapons")  # gs-rename: keep (legacy id, see audit_old_names.allow)
	_check(TmcAddonNamespaces.dir_for("fc-weapons", "1.4.51") == "arena_weapons" and TmcAddonNamespaces.dir_for("arena-weapons", "v1.4.10") == "arena_weapons", "a version up to the last legacy tag (1.4.51) holds the legacy arena_weapons")  # gs-rename: keep (legacy id, see audit_old_names.allow)
	_check(TmcAddonNamespaces.dir_for("fc-weapons", "1.4.52") == "fc_weapons" and TmcAddonNamespaces.dir_for("fc-weapons", "1.5.0") == "fc_weapons", "a newer version holds fc_weapons")
	_check(TmcAddonNamespaces._warned.has("arena_weapons@fc-weapons@1.4.51") and not TmcAddonNamespaces._warned.has("fc_weapons@fc-weapons@1.5.0"), "the legacy dir is warned about, naming the ref; the current one is not")  # gs-rename: keep (legacy id, see audit_old_names.allow)
	var current := TmcAddonSet.addon_set_from("fc-weapons\tv1.5.0\n", PackedStringArray(["fc_weapons"]))
	_check(current.size() == 1 and current[0]["dir"] == "fc_weapons" and current[0]["id"] == "gamemann/fc-weapons" and current[0]["version"] == "1.5.0", "an installed fc_weapons is announced as fc-weapons")
	var stale := TmcAddonSet.addon_set_from("fc-weapons\tv1.4.52\nzee-gs-weapons\tv0.1.66\n", PackedStringArray(["arena_weapons", "fc_weapons", "zee_weapons"]))  # gs-rename: keep (legacy id, see audit_old_names.allow)
	_check(stale.size() == 2 and stale[0]["dir"] == "fc_weapons" and stale[1]["dir"] == "zee_weapons", "a leftover legacy arena_weapons the locked fc-weapons (1.4.52+) no longer holds is not announced", str(stale))  # gs-rename: keep (legacy id, see audit_old_names.allow)
	var heard := TmcAddonNamespaces.without_stale_legacy([{"dir": "arena_weapons", "id": "gamemann/fc-weapons", "version": "1.4.52"}, {"dir": "fc_weapons", "id": "gamemann/fc-weapons", "version": "1.4.52"}, {"dir": "arena_weapons", "id": "gamemann/fc-weapons", "version": "1.4.51"}])  # gs-rename: keep (legacy id, see audit_old_names.allow)
	_check(heard.size() == 2 and heard[0]["dir"] == "fc_weapons" and heard[1]["version"] == "1.4.51", "the client drops an announced legacy arena_weapons its version (1.4.52+) no longer holds, and keeps one it does", str(heard))  # gs-rename: keep (legacy id, see audit_old_names.allow)
	var stale_only := TmcAddonSet.addon_set_from("fc-weapons\tv1.4.54\n", PackedStringArray(["arena_weapons"]))  # gs-rename: keep (legacy id, see audit_old_names.allow)
	_check(stale_only.is_empty(), "a stale legacy dir alone announces nothing, so no client builds an overlay from a pack that lacks it", str(stale_only))
	_check(TmcAddonNamespaces._warned.has("arena_weapons@fc-weapons@1.4.11"), "an installed legacy arena_weapons is announced with a warning naming the locked ref")  # gs-rename: keep (legacy id, see audit_old_names.allow)
	_check(out[1]["id"] == "modcommunity/gs-core" and out[1]["repo"] == "gs-core" and out[1]["version"] == "0.1.30", "a gs-* addon is announced under its old id, which every shell takes, at the lock's version")
	var core := TmcAddonNamespaces.pack_for("gs_core")
	_check(core["id"] == "gamespice-platform/core" and core["repo"] == "core" and core["old_id"] == "modcommunity/gs-core", "a gs-* addon's pack is gamespice-platform/<name>, with the modcommunity alias as its old id")
	_check(TmcAddonNamespaces.dir_for_id("gamespice-platform/core") == "gs_core" and TmcAddonNamespaces.dir_for_id("modcommunity/gs-core") == "gs_core" and TmcAddonNamespaces.dir_for_id("gamemann/fc-weapons") == "fc_weapons" and TmcAddonNamespaces.dir_for_id("gamemann/fc-weapons", "1.4.40") == "arena_weapons", "both of an addon's ids find its dir, a renamed one's by version")  # gs-rename: keep (legacy id, see audit_old_names.allow)
	_check(TmcAddonNamespaces.covers(TmcAddonNamespaces.DEFAULTS, "gamespice-platform/core") and TmcAddonNamespaces.covers(TmcAddonNamespaces.DEFAULTS, "modcommunity/gs-core"), "the shell takes the organisation's packs under the new and the old id")
	_check(TmcAddonSet.addon_set_from(lock, PackedStringArray(["natural_disasters"])).is_empty(), "an addon the lock does not name is not announced")

	var cfg := TmcAddonsConfig.new()
	var bad := cfg.read({"overlays": ["alice/gs-x@1.0.0"]})
	_check(not bad.ok, "an overlay whose owner is not under namespaces: is refused")
	cfg = TmcAddonsConfig.new()
	_check(cfg.read({"namespaces": ["alice/"], "overlays": ["alice/gs-x@v1.0.0"]}).ok, "a trusted owner's overlay is read")
	var mixed := TmcAddonSet.merge_overlays(out, cfg.overlay_set())
	_check(mixed.size() == 3 and mixed[2]["dir"] == "gs_x" and mixed[2]["id"] == "alice/gs-x" and mixed[2]["version"] == "1.0.0", "the overlay is announced beside the lock's set")
	cfg = TmcAddonsConfig.new()
	_check(cfg.read({"overlays": ["gamemann/zee-gs-weapons@0.1.63", "gamemann/fc-weapons@1.4.40"]}).ok, "a default owner's game-addon overlay is read")
	var games := cfg.overlay_set()
	_check(games[0]["dir"] == "zee_weapons" and games[1]["dir"] == "arena_weapons" and games[1]["repo"] == "fc-weapons", "a game-addon overlay names the dir its pack carries, not its repository's (fc-weapons 1.4.40: the legacy one)")  # gs-rename: keep (legacy id, see audit_old_names.allow)
	cfg = TmcAddonsConfig.new()
	_check(cfg.read({"overlays": ["gamemann/fc-weapons@1.5.0"]}).ok and cfg.overlay_set()[0]["dir"] == "fc_weapons", "an fc-weapons overlay past the rename names fc_weapons")
	var swapped := TmcAddonSet.merge_overlays(out, games)
	_check(swapped.size() == 3 and swapped[1]["dir"] == "zee_weapons" and swapped[2]["version"] == "1.4.40", "a game-addon overlay replaces the lock's entry for its dir")
	_check(not TmcAddonsConfig.new().read({"namespaces": ["*"]}).ok and not TmcAddonsConfig.new().read({"namespaces": ["alice"]}).ok, "a wildcard or a bare name is not a namespace")

	_item_settings_keys()

	for name in ["gs_trail", "gs_radio"]:
		var author := TmcAddonNamespaces.pack_for(name)
		_check(author["id"] == "gamemann/" + name.replace("_", "-") and author["repo"] == name.replace("_", "-") and author["old_id"] == "", "%s is announced under its author, gamemann/, with no alias" % name)
		_check(TmcAddonNamespaces.covers(TmcAddonNamespaces.DEFAULTS, str(author["id"])) and TmcAddonNamespaces.dir_for_id(str(author["id"])) == name, "the shell takes %s's pack, and its id finds the dir" % name)
	var spaces0 := TmcAddonNamespaces.DEFAULTS
	var ref := TmcAddonsConfig.addon_ref("gamemann/gs-trail@v0.1.5", spaces0)
	_check(ref.ok and ref.value["dir"] == "gs_trail" and ref.value["id"] == "gamemann/gs-trail" and ref.value["version"] == "0.1.5", "addons: gamemann/gs-trail@version resolves to the dir, id and version")
	_check(TmcAddonsConfig.addon_ref("gamemann/gs-radio", spaces0, {"gs-radio": "v0.1.4"}).value["version"] == "0.1.4", "an addons: entry without a version takes the lock's")
	_check(not TmcAddonsConfig.addon_ref("gamemann/gs-radio", spaces0).ok, "an addons: entry with no version anywhere is refused")
	_check(not TmcAddonsConfig.addon_ref("mallory/gs-radio@1.0.0", spaces0).ok, "an addons: entry from an untrusted owner is refused")
	_check(TmcAddonsConfig.addon_ref("gamemann/fc-weapons", spaces0, {"fc-weapons": "v1.4.51"}).value["dir"] == "arena_weapons" and TmcAddonsConfig.addon_ref("gamemann/fc-weapons@1.5.0", spaces0).value["dir"] == "fc_weapons", "an addons: fc-weapons entry takes the dir its version holds (legacy arena_weapons up to 1.4.51)")  # gs-rename: keep (legacy id, see audit_old_names.allow)
	var listed := TmcAddonSet.addons_from_list(PackedStringArray(["gamemann/gs-trail@0.1.5", "gamemann/gs-radio@0.1.4", "mallory/x@1.0.0", "gamemann/gs-radio"]), spaces0, "", PackedStringArray(["gs_trail"]))
	_check(listed["entries"].size() == 1 and listed["errors"].size() == 3, "addons_from_list announces the installed trusted ones and reports each of the rest")
	var hc := TmcConfig.new()
	_check(hc != null and TmcConfig.HOST_KEYS.has("addons"), "addons is a server.yml host key")

	var spaces := TmcAddonNamespaces.resolve(PackedStringArray(["alice/", "bad entry", "modcommunity/"]))
	_check(spaces.size() == TmcAddonNamespaces.DEFAULTS.size() + 1 and TmcAddonNamespaces.covers(spaces, "alice/gs-x") and not TmcAddonNamespaces.covers(spaces, "alicia/gs-x"), "operator namespaces extend the defaults; owner prefix needs the slash")
	_check(TmcAddonNamespaces.parse_lines("# c\nalice/ # me\n\n") == PackedStringArray(["alice/"]), "the namespaces file is one entry per line with comments")
	_check(TmcAddonNamespaces.covers(TmcAddonNamespaces.DEFAULTS, "gamemann/arena-weapons") and not TmcAddonNamespaces.covers(TmcAddonNamespaces.DEFAULTS, "gamemann/arena-weapons-evil"), "the defaults keep their exact-id entries exact")  # gs-rename: keep (legacy id, see audit_old_names.allow)
	for dir: String in ["fc_weapons", "zee_weapons", "zz_modern_weapons", "natural_disasters"]:
		var id := str(TmcAddonNamespaces.pack_for(dir)["id"])
		_check(str(TmcAddonNamespaces.pack_for(dir)["repo"]) == id.get_file(), "%s's pack repo is its id's name, as the addon set requires" % dir)
		_check(TmcAddonNamespaces.dir_for(id.get_file()) == dir and TmcAddonNamespaces.dir_for(TmcAddonNamespaces.lock_repo(dir)) == dir, "%s round-trips through its pack and lock names" % dir)
		_check(TmcAddonNamespaces.covers(TmcAddonNamespaces.DEFAULTS, id), "the shell takes %s's overlay (%s), since it does not carry it" % [dir, id])

	_pack_pins_report(out)
	_addon_download_groups(out)
	_addon_announce_scope(out)
	_done()


## `sv_pack_pins`: what is reported as pinned, and a report too long for one rule sent in parts.
func _pack_pins_report(out: Array) -> void:
	var pins: Variant = JSON.parse_string(TmcAddonSet.pack_pins_json(out, {"modcommunity/gs-core": "9.9.9", "ow/map_a": "1.0.0"}))
	_check(pins is Dictionary and pins.get("ow/map_a") == "1.0.0" and pins.get("modcommunity/gs-core") == "9.9.9", "sv_pack_pins lists mounted packs, and what is mounted wins over the lock")
	_check(pins is Dictionary and pins.get("gamespice-platform/core") == "0.1.30" and not pins.has("gamespice-platform/fc-weapons"), "sv_pack_pins also pins a gs-* addon's version under its new id")
	_check(TmcAddonSet.pack_pins_json([], {}) == "", "nothing pinned reports nothing")
	_check(TmcAddonSet.pack_pins_rules("") == PackedStringArray([""]) and TmcAddonSet.pack_pins_rules('{"a/b":"1"}') == PackedStringArray(['{"a/b":"1"}']), "a report that fits one rule stays plain JSON in sv_pack_pins")
	var many := {}
	for i in 85:
		many["gamespice-platform/pack-%02d" % i] = "0.1.%d" % i
	var json := TmcAddonSet.pack_pins_json([], many)
	var rules := TmcAddonSet.pack_pins_rules(json)
	var longest := 0
	for rule in rules:
		longest = maxi(longest, rule.to_utf8_buffer().size())
	_check(longest <= 255 and rules[0] == "parts=%d chars=%d" % [rules.size() - 1, json.length()], "85 pinned packs are a header and parts the query sends uncut", "longest %d, %s" % [longest, rules[0]])
	_check("".join(rules.slice(1)) == json and (JSON.parse_string("".join(rules.slice(1))) as Dictionary).size() == 85, "the parts join back to every pin")


## `addons_announce: game`: the framework's addons plus what the game's requires.json names; unknown needs announce everything.
func _addon_announce_scope(out: Array) -> void:
	var only := TmcAddonSet.scoped(out, {"arena_weapons": 1})  # gs-rename: keep (legacy id, see audit_old_names.allow)
	_check(only.size() == 2 and only[0]["dir"] == "arena_weapons" and only[1]["dir"] == "gs_core", "a game that needs fc-weapons is announced it and the framework")  # gs-rename: keep (legacy id, see audit_old_names.allow)
	var bare := TmcAddonSet.scoped(out, {})
	_check(bare.size() == 1 and bare[0]["dir"] == "gs_core", "a game that needs no game addon is announced the framework only")
	_check(TmcAddonSet.scoped(out, null).size() == out.size(), "a game whose needs are not known is announced everything, the old behaviour")
	only[0]["version"] = "x"
	_check(out[0]["version"] == "1.4.10", "the scoped set is a copy")
	_check(TmcAddonSet.union_needs([{"a": 1}, {"a": 2, "b": 1}]) == {"a": 2, "b": 1}, "the needs of the current and the next game are unioned at the higher level")
	_check(TmcAddonSet.union_needs([{"a": 1}, null]) == null, "one game with unknown needs makes the union unknown")
	var told := [{"dir": "gs_core", "version": "0.1.30"}]
	var next := [{"dir": "gs_core", "version": "0.1.30"}, {"dir": "zz_modern_weapons", "version": "0.2.0"}]
	var fresh := TmcAddonSet.added(told, next)
	_check(fresh.size() == 1 and fresh[0]["dir"] == "zz_modern_weapons", "a client is sent only what it was not told")
	_check(TmcAddonSet.added(next, told).is_empty() and TmcAddonSet.added(told, [{"dir": "gs_core", "version": "0.1.31"}]).size() == 1, "a narrower set adds nothing; a new version of a told addon does")
	_check(TmcConfig.check_addons_announce("all").ok and TmcConfig.check_addons_announce("game").ok, "addons_announce takes all and game")
	_check(not TmcConfig.check_addons_announce("gam").ok and not TmcConfig.check_addons_announce("").ok, "any other addons_announce refuses boot")
	_check(TmcConfig.HOST_KEYS.has("addons_announce") and TmcConfig.new().addons_announce == TmcConfig.ADDONS_ANNOUNCE_GAME, "addons_announce is a server.yml host key, the current game's by default")
	_check(TmcAddonGroups.ANNOUNCE_KIND == &"tmc.addons", "the mid-session announce has its envelope kind")
	_addon_announce_at_boot(out)


## What [TmcAddonAnnounce] reads of its host, for a server whose current game a test sets.
class BootHost extends RefCounted:
	var config := TmcConfig.new()
	var server := self
	var games := self
	var content = null
	var _pack_requires := {}
	var _mounted_versions := {}
	var _pack_items := {}
	var loaded: GSGameDescriptor = null

	func current() -> GSGameDescriptor:
		return loaded


## A client that joins while the server is still fetching its first game (a restart) is told the framework only, then the game's own addons once its pack is here.
func _addon_announce_at_boot(out: Array) -> void:
	var box := BootHost.new()
	var announce := TmcAddonAnnounce.new(box)
	announce.announced_set = out
	_check(announce._announced_now().size() == 1, "before the first game loads only the framework's addons are announced", str(announce._announced_now()))
	var first := GSGameDescriptor.new()
	first.game_id = "gamemann/first"
	first.content_id = "gamemann/first"
	announce.change_to = first
	box._mounted_versions["gamemann/first"] = "1.0.0"
	_check(announce._announced_now().size() == out.size(), "a first game mounted without a requires.json is announced everything")
	box._pack_requires["gamemann/first"] = {}
	_check(announce._announced_now().size() == 1, "a first game that needs no game addon adds none while it loads")
	box._pack_requires["gamemann/first"] = {"arena_weapons": 1}  # gs-rename: keep (legacy id, see audit_old_names.allow)
	_check(announce._announced_now().size() == 2, "a first game's own addon is announced while it is still loading")
	announce.change_to = null
	box.loaded = first
	_check(announce._announced_now().size() == 2, "and stays announced once it has loaded")
	box.server = null
	box.games = null


## `settings:` as an operator may write it: blank parts say nothing, a bad id is refused, and any spelling of a game reaches gs-cloud as its content id.
func _item_settings_keys() -> void:
	var section := func(items: Variant) -> Dictionary:
		return {"games": {"airdrift-cfg": {"settings": items}}}
	var cfg := TmcAddonsConfig.new()
	var blank := cfg.read(section.call({"a/blank": "", "a/values": {"enabled": true, "values": ""}, "a/on": {"enabled": "", "values": {"x": 1}}}))
	_check(blank.ok and cfg.item_settings["airdrift-cfg"] == {"a/blank": {}, "a/values": {"enabled": true}, "a/on": {"values": {"x": 1}}},
		"a blank item, enabled: or values: under settings: says nothing", str(cfg.item_settings))
	_check(not TmcAddonsConfig.new().read(section.call({"ww2": {"enabled": true}})).ok, "an item that is not <owner>/<pack> is refused")
	_check(not TmcAddonsConfig.new().read(section.call({"a/ww2@1.0.0": {"enabled": true}})).ok, "and so is one with a version")
	_check(not TmcAddonsConfig.new().read(section.call({"a/ww2": {"enabled": "maybe"}})).ok, "and an enabled: that is no switch")
	var game := GSGameDescriptor.new()
	game.game_id = "airdrift-cfg"
	game.content_id = "gamemann/game-airdrift"
	var content := TmcContent.new()
	content.games = [game]
	cfg.item_settings["game-nowhere"] = {"a/x": {}}
	var keyed := cfg.settings_by_content(content)
	_check(keyed.size() == 2 and keyed.has("gamemann/game-airdrift") and keyed.has("game-nowhere"),
		"settings under a game's cfg id are handed on under its content id", str(keyed.keys()))


## Download groups: the game names them per dir, the shell unions what it is about to build.
func _addon_download_groups(out: Array) -> void:
	# Download groups: the game names them per dir, the shell unions what it is about to build.
	var named := TmcAddonSet.with_groups(out, TmcAddonSet.sanitize_groups({"arena_weapons": PackedStringArray(["weapon-b", "weapon-a"]), "gs_nowhere": ["x"], "gs_core": [3]}))  # gs-rename: keep (legacy id, see audit_old_names.allow)
	_check(named[0]["groups"] == ["weapon-b", "weapon-a"] and not named[1].has("groups") and not out[0].has("groups"), "the game's groups ride its dir's entry only, on a copy; a malformed list is dropped")
	var server := [
		{"dir": "arena_weapons", "groups": ["weapon-rifle", "weapon-awp"]}, {"dir": "gs_ui"}, {"dir": "zee_weapons", "groups": ["weapon-awp", "weapon-x"]},  # gs-rename: keep (legacy id, see audit_old_names.allow)
	]
	_check(TmcAddonGroups.needed_groups(server, {"arena_weapons": {}, "gs_ui": {}}) == PackedStringArray(["weapon-awp", "weapon-rifle"]), "an entry without groups adds none to the union")  # gs-rename: keep (legacy id, see audit_old_names.allow)
	_check(TmcAddonGroups.needed_groups(server, {"gs_ui": {}}) == PackedStringArray(["*"]), "nothing named is everything")
	_check(TmcAddonGroups.needed_groups([{"dir": "a", "groups": ["*"]}, {"dir": "b", "groups": ["g"]}], {"a": {}, "b": {}}) == PackedStringArray(["*"]) and TmcAddonGroups.needed_groups([{"dir": "a", "groups": "g"}], {"a": {}}) == PackedStringArray(["*"]), "a wildcard or a malformed field is everything")
	_check(TmcAddonGroups.wanted_groups(server, {"arena_weapons": {}, "zee_weapons": {}}, {"groups": ["weapon-knife"]}) == PackedStringArray(["weapon-awp", "weapon-knife", "weapon-rifle", "weapon-x"]), "never narrower than the running overlay")  # gs-rename: keep (legacy id, see audit_old_names.allow)
	_check(TmcAddonGroups.wanted_groups(server, {"arena_weapons": {}}, {"addons": {}}) == PackedStringArray(["*"]), "a plan from before groups took everything, and keeps it")  # gs-rename: keep (legacy id, see audit_old_names.allow)
	_check(TmcAddonGroups.covers(PackedStringArray(["a", "b"]), PackedStringArray(["b"])) and not TmcAddonGroups.covers(PackedStringArray(["a"]), PackedStringArray(["a", "b"])) and not TmcAddonGroups.covers(PackedStringArray(["a"]), PackedStringArray(["*"])) and TmcAddonGroups.covers(PackedStringArray(["*"]), PackedStringArray(["z"])), "an overlay covers a server only with every group it needs")

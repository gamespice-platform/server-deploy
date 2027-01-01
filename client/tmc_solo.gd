class_name TmcSolo
extends RefCounted

## Solo play: a delivered game run entirely in this process, with no server and no link.

const CHANNEL := "tmc.solo"

## Where the shell publishes the solo session: the map roots it mounted and the way back to
## the menu. A game looks it up by this name, duck-typed; nothing in a pack may name a
## shell class.
const MAPS_SERVICE := &"gs_solo"
## [method maps_answer] values.
const ANSWER_YES := "yes"
const ANSWER_NO := "no"

## The shell's copy of the stock per-game map packs. See the class description.
const SOLO_CONFIG := "res://client/solo.json"

## The user args of a solo game's own server process ([method TmcSoloSession.sim_child_args]):
## the flag that makes this shell that process, and the pack keys it mounts, comma-separated.
const CHILD_FLAG := "--solo-child"
const PACKS_FLAG := "--solo-packs"
const MAPS_FLAG := "--solo-maps"

## The pointer a publish writes beside a pack's versions.
const LATEST_FILE := "latest.json"

## `<owner>/<name>`, each a slug. The same shape `GSCloudManifest.validate_shape()` and the
## site's `BuildPackId` require; anything else is not a pack id and is refused before a
## request is made for it.
const ID_PATTERN := "^[a-z0-9][a-z0-9_-]{0,63}/[a-z0-9][a-z0-9_-]{0,63}$"

## A map id: one slug, as a map pack names its maps and a page's `?map=` carries it.
const MAP_PATTERN := "^[a-z0-9][a-z0-9_-]{0,63}$"

## A version is one path component in a mount path.
const VERSION_PATTERN := "^[0-9A-Za-z][0-9A-Za-z._+-]{0,63}$"


## Whether [param id] is a pack id this shell will ask for.
# hot-script: rules runs when a solo pack is picked, resolved or fetched. Per-tick work here: WRITE IT IN RUST.
static func valid_id(id: String) -> bool:
	var re := RegEx.new()
	re.compile(ID_PATTERN)
	return re.search(id) != null


## Why this client cannot run a game whose `requires.json` reads [param text], or "" when it can. Only the addons this client carries are judged (legacy `dot_*` names read as `gs_*`);
## a game addon the shell lacks is the overlay's business. Asked before ANY pack of the game is fetched, so a game published against a newer API costs one small file, not a maps download.
## A game below the addon's OLDEST is not refused: GSAddonApi.check warns and the game is tried (gs-core API 46).
static func client_refusal(api: GSAddonApi, text: String) -> String:
	var parsed := GSAddonApi.parse(text)
	if not parsed.ok:
		return ""
	var carried := {}
	var renamed := GSCloudLegacyRequirements.rename(parsed.value as Dictionary)
	for addon: String in renamed:
		if api.level_of(addon) > 0:
			carried[addon] = renamed[addon]
	var checked := api.check(carried, "client")
	if checked.ok:
		return ""
	return "%s This game needs to be republished for this client (%s)." % [checked.error.message, checked.error.detail]


## Whether [param map] is a map id a solo game may be started on.
# hot-script: rules runs when a solo pack is picked, resolved or fetched. Per-tick work here: WRITE IT IN RUST.
static func valid_map(map: String) -> bool:
	var re := RegEx.new()
	re.compile(MAP_PATTERN)
	return re.search(map) != null


## Whether [param version] can be a pack version. Empty is allowed: it means the newest.
# hot-script: rules runs when a solo pack is picked, resolved or fetched. Per-tick work here: WRITE IT IN RUST.
static func valid_version(version: String) -> bool:
	if version == "":
		return true
	if version.contains(".."):
		return false
	var re := RegEx.new()
	re.compile(VERSION_PATTERN)
	return re.search(version) != null


## The solo request, `{"id", "version", "map"}`, or an empty id when none was made. The command line
## first (a desktop launch, a suite), then the page's query string. `map` (`--solo-map`, `?map=`) is
## the map to start on, "" for the game's own choice; a malformed one is dropped, not the game.
static func requested() -> Dictionary:
	var args := OS.get_cmdline_user_args()
	var id := _arg(args, "--solo")
	var version := _arg(args, "--solo-version")
	var map := _arg(args, "--solo-map")

	if id == "" and GSPlatform.is_web():
		id = GSWeb.query_param("solo")
		version = GSWeb.query_param("solo_version")
		map = GSWeb.query_param("map")

	id = id.strip_edges().to_lower()
	version = version.strip_edges()
	map = map.strip_edges().to_lower()

	if id == "":
		return {"id": "", "version": "", "map": ""}

	if not valid_id(id) or not valid_version(version):
		GSLog.warn(CHANNEL, "refusing a solo request that is not a pack id", {
			"id": id, "version": version,
		})
		return {"id": "", "version": "", "map": "", "refused": id}

	if map != "" and not valid_map(map):
		GSLog.warn(CHANNEL, "ignoring a start map that is not a map id", {"map": map})
		map = ""

	return {"id": id, "version": version, "map": map}


## Whether this process is a solo game's server, started by the shell that runs the game:
## `--solo-child 1` beside a `--solo` request. A desktop build only; a browser has no second
## process.
static func is_sim_child() -> bool:
	return is_sim_child_for(OS.get_cmdline_user_args())


## [method is_sim_child] for the given user args.
static func is_sim_child_for(args: PackedStringArray) -> bool:
	return _arg(args, CHILD_FLAG) == "1" and _arg(args, "--solo") != ""


## The comma-separated pack keys after [param flag] ([constant PACKS_FLAG], [constant MAPS_FLAG]);
## empty when it is absent.
static func child_keys(flag: String) -> PackedStringArray:
	return child_keys_in(OS.get_cmdline_user_args(), flag)


## [method child_keys] for the given user args.
static func child_keys_in(args: PackedStringArray, flag: String) -> PackedStringArray:
	var out := PackedStringArray()
	for key in _arg(args, flag).split(",", false):
		if key.strip_edges() != "":
			out.append(key.strip_edges())
	return out


static func _arg(args: PackedStringArray, name: String) -> String:
	for i in args.size():
		if args[i] == name and i + 1 < args.size():
			return args[i + 1]
		if args[i].begins_with(name + "="):
			return args[i].substr(name.length() + 1)
	return ""


## True when a pinned version that could not be fetched should give way to the published one.
static func falls_back(pinned: String, latest: String) -> bool:
	return pinned != "" and latest != "" and pinned != latest and valid_version(latest)


## Reads one `latest.json` body: `{version, moved_to}`. Pure, so the selftest drives it. [param hop]
## is how many `moved_to` links were already followed.
# hot-script: rules runs when a solo pack is picked, resolved or fetched. Per-tick work here: WRITE IT IN RUST.
static func follow_pointer(content_id: String, body: Variant, hop: int) -> GSResult:
	if not body is Dictionary:
		return GSResult.fail(GSError.CODE_IO, "%s is not an object" % LATEST_FILE)

	var dict := body as Dictionary
	var moved := str(dict.get("moved_to", "")).strip_edges()

	if moved != "":
		if moved == content_id or hop >= 1:
			return GSResult.fail(
				GSError.CODE_STATE,
				"%s moved to %s, which is a %s." % [content_id, moved,
					"loop" if moved == content_id else "second hop"],
				"%s is followed one hop only; republish the pack under its real id" % LATEST_FILE
			)

		if not moved.contains("/") or moved.contains("..") or moved.contains(" "):
			return GSResult.fail(
				GSError.CODE_INVALID, "%s names a moved_to that is not <owner>/<name>: %s" % [content_id, moved]
			)

		return GSResult.success({"version": "", "moved_to": moved})

	var version := str(dict.get("version", ""))

	if version == "":
		return GSResult.fail(GSError.CODE_IO, "%s named no version" % content_id)

	return GSResult.success({"version": version, "moved_to": ""})


## The newest published version of [param id], from `latest.json` under each base in turn: `{id, version}`. With [param cache_first] a pointer kept on this machine is
## answered at once however old, and refreshed in the background for the next launch: a solo start never waits on a slow origin when it has played this game before.
# hot-script: rules runs when a solo pack is picked, resolved or fetched. Per-tick work here: WRITE IT IN RUST.
static func resolve_latest(host: Node, id: String, bases: PackedStringArray, cache_first: bool = false) -> GSResult:
	var first := await _fetch_pointer(host, id, bases, 0, cache_first)

	if not first.ok:
		return first

	var moved := str((first.value as Dictionary)["moved_to"])

	if moved == "":
		return GSResult.success({"id": id, "version": first.value["version"]})

	GSLog.warn(CHANNEL, "the config names a retired content id; change it", {
		"retired": id, "change_to": moved,
	})
	var second := await _fetch_pointer(host, moved, bases, 1, cache_first)

	if not second.ok:
		return second.wrap("could not follow %s to %s:" % [id, moved])

	return GSResult.success({"id": moved, "version": second.value["version"]})


## Asks [param url] for its pointer and keeps the answer; the background half of a cache-first resolve.
# hot-script: rules runs when a solo pack is picked, resolved or fetched. Per-tick work here: WRITE IT IN RUST.
static func _refresh_pointer(host: Node, url: String) -> void:
	var http := GSHttp.new()
	http.name = "SoloLatestRefresh"
	host.add_child(http)
	var res: GSResult = await http.get_json(url)
	if res.ok and res.value is Dictionary:
		TmcSoloPointers.remember(url, res.value)
	http.queue_free()


# hot-script: rules runs when a solo pack is picked, resolved or fetched. Per-tick work here: WRITE IT IN RUST.
static func _fetch_pointer(host: Node, id: String, bases: PackedStringArray, hop: int, cache_first: bool = false) -> GSResult:
	var http := GSHttp.new()
	http.name = "SoloLatest"
	host.add_child(http)

	var tried := PackedStringArray()

	for base in bases:
		var url := "%s/%s/%s" % [GSCloudClient.resolve_base_url(base).rstrip("/"), id, LATEST_FILE]
		var kept: Variant = TmcSoloPointers.fresh(url)
		if kept == null and cache_first:
			kept = TmcSoloPointers.stale(url)
			if kept != null:
				_refresh_pointer(host, url)
		var res: GSResult = GSResult.success(kept) if kept != null else await http.get_json(url)

		if not res.ok:
			tried.append("%s: %s" % [url, str(res.error)])
			continue

		if kept == null and res.value is Dictionary:
			TmcSoloPointers.remember(url, res.value)

		var followed := follow_pointer(id, res.value, hop)

		if followed.ok and str(followed.value["moved_to"]) == "" and not valid_version(str(followed.value["version"])):
			tried.append("%s named no usable version" % url)
			continue

		if followed.ok or followed.error.code != GSError.CODE_IO:
			http.queue_free()
			return followed

		tried.append("%s: %s" % [url, followed.error.message])

	http.queue_free()

	# Offline: the pointer this machine last saw still names the version it downloaded.
	for base in bases:
		var old: Variant = TmcSoloPointers.stale("%s/%s/%s" % [GSCloudClient.resolve_base_url(base).rstrip("/"), id, LATEST_FILE])
		var followed: GSResult = follow_pointer(id, old, hop) if old != null else null
		if followed != null and followed.ok and (str(followed.value["moved_to"]) != "" or valid_version(str(followed.value["version"]))):
			GSLog.warn(CHANNEL, "the content network was not reachable; using the last pointer seen", {"id": id})
			return followed

	return GSResult.fail(
		GSError.CODE_IO,
		"%s has no published version." % id,
		tried_summary(tried)
	)


## Every address a pointer was asked of and why each said no, one per line. Naming only the LAST base (always the default `/content`) would make a wrong id behind a good
## `--content-url` read as "the flag was ignored".
# hot-script: rules runs when a solo pack is picked, resolved or fetched. Per-tick work here: WRITE IT IN RUST.
static func tried_summary(tried: PackedStringArray) -> String:
	return "no content address is configured" if tried.is_empty() else "\n".join(tried)


## The fields of a pack's `game.yml` that solo needs, read out of the mount. [b]A reader for the
## subset, not a YAML parser.[/b] `host/` (and [TmcYaml]) are not in the client build, and the
## descriptor fields read here are flat: scalars and lists of scalars at the top level.
static func read_descriptor(mount: String) -> GSResult:
	var path := mount.path_join("game.yml")

	if not FileAccess.file_exists(path):
		return GSResult.fail(
			GSError.CODE_IO,
			"This pack has no game.yml, so it is not a game that can be played solo.",
			path
		)

	return GSResult.success(parse_descriptor(FileAccess.get_file_as_string(path)))


## The flat fields of a `game.yml` text: `client_scene`, `name`, `content_id`, `version`,
## and the `dependencies`, `server_dependencies` and `suggested` lists.
static func parse_descriptor(text: String) -> Dictionary:
	var out := {
		"name": "", "content_id": "", "version": "", "client_scene": "",
		"dependencies": PackedStringArray(), "server_dependencies": PackedStringArray(),
		"suggested": PackedStringArray(),
	}
	var list_key := ""

	for raw in text.split("\n"):
		var line := _strip_comment(raw).rstrip(" \t\r")

		if line.strip_edges() == "":
			continue

		var indented := line.begins_with(" ") or line.begins_with("\t")

		if indented:
			var item := line.strip_edges()
			if list_key != "" and item.begins_with("- "):
				# Reassigned, not appended in place: a PackedStringArray read out of a
				# Dictionary is a copy, and appending to the copy changes nothing.
				var grown: PackedStringArray = out[list_key]
				grown.append(_unquote(item.substr(2).strip_edges()))
				out[list_key] = grown
			continue

		list_key = ""
		var colon := line.find(":")
		if colon <= 0:
			continue

		var key := line.substr(0, colon).strip_edges()
		var value := line.substr(colon + 1).strip_edges()

		if not out.has(key):
			continue

		if out[key] is PackedStringArray:
			if value == "":
				list_key = key
			elif value.begins_with("[") and value.ends_with("]"):
				var inline := PackedStringArray()
				for part in value.substr(1, value.length() - 2).split(",", false):
					var one := _unquote(part.strip_edges())
					if one != "":
						inline.append(one)
				out[key] = inline
			continue

		out[key] = _unquote(value)

	return out


static func _strip_comment(line: String) -> String:
	var quote := ""
	for i in line.length():
		var c := line[i]
		if quote != "":
			if c == quote:
				quote = ""
		elif c == "\"" or c == "'":
			quote = c
		elif c == "#" and (i == 0 or line[i - 1] == " " or line[i - 1] == "\t"):
			return line.substr(0, i)
	return line


static func _unquote(value: String) -> String:
	if value.length() >= 2 and (
		(value.begins_with("\"") and value.ends_with("\""))
		or (value.begins_with("'") and value.ends_with("'"))
	):
		return value.substr(1, value.length() - 2)
	return value


## The stock map packs for [param content_id] from `client/solo.json`: pack ids, each with
## an optional `@version` (none means the newest).
static func map_packs(content_id: String) -> PackedStringArray:
	var out := PackedStringArray()

	if not FileAccess.file_exists(SOLO_CONFIG):
		return out

	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(SOLO_CONFIG))
	if not (parsed is Dictionary):
		return out

	var games: Variant = (parsed as Dictionary).get("maps", {})
	if not (games is Dictionary):
		return out

	var list: Variant = (games as Dictionary).get(content_id, [])
	if list is Array:
		for one in list:
			var key := str(one).strip_edges()
			if key != "":
				out.append(key)

	return out


## The one-map pack that stands in for [param bulk_key] when a game starts on [param map]:
## `<bulk owner>/<map>`, the name a map pack's per-map publish gives it. "" when that is no pack id.
static func per_map_key(bulk_key: String, map: String) -> String:
	if map == "" or not valid_map(map):
		return ""
	var id := "%s/%s" % [str(split_key(bulk_key)["id"]).get_slice("/", 0), map]
	return id if valid_id(id) else ""


## The download groups a solo launch asks of a map pack. Natively every group ("*"): a solo host serves any map and a disk holds them. On the web only the files no group holds plus [param map]'s group (none when no start map is named): a tab holds what it fetched in memory, and a game whose maps pack is grouped fetches a course's group when it is played (mg-wipeout's `WoWorld.fetch`), as it does on an online join. A pack without groups is fetched whole either way.
# hot-script: rules runs when a solo pack is picked, resolved or fetched. Per-tick work here: WRITE IT IN RUST.
static func map_groups(web: bool, map: String) -> PackedStringArray:
	if not web:
		return PackedStringArray(["*"])
	return PackedStringArray([map]) if valid_map(map) else PackedStringArray()


## The download groups a solo launch asks of the game's own pack, from [param groups_json] (its `groups.json`, "" when none): natively, or with no per-map baked light, all.
## On the web every group but the other maps' baked light (the client tops those up). A `map-<id>` group with files outside `lightmaps/` stays: the solo host
## reads those before its client asks. Never empty: a pack asked for no group is fetched whole.
static func own_groups(web: bool, map: String, groups_json: String) -> PackedStringArray:
	var out := PackedStringArray()
	var left_out := false
	if web and groups_json != "":
		var json := JSON.new()
		if json.parse(groups_json) != OK or not (json.data is Dictionary):
			return PackedStringArray(["*"])
		var doc := json.data as Dictionary
		for key: String in doc:
			var group: String = key if doc[key] is Array else str(doc[key])
			var baked: bool = group.begins_with(MAP_GROUP) and doc[key] is Array \
					and (doc[key] as Array).all(func(rule: Variant) -> bool: return str(rule).begins_with("lightmaps/"))
			if baked and group != MAP_GROUP + map:
				left_out = true
			elif not out.has(group):
				out.append(group)
	if not left_out:
		return PackedStringArray(["*"])
	if out.is_empty():
		out.append(MAP_GROUP)
	return out


## What a game's own per-map download groups start with (`map-dm_atrium`).
const MAP_GROUP := "map-"


## `<id>@<version>` split, version "" when there is none.
# hot-script: rules runs when a solo pack is picked, resolved or fetched. Per-tick work here: WRITE IT IN RUST.
static func split_key(key: String) -> Dictionary:
	var at := key.rfind("@")
	if at > 0:
		var ver := key.substr(at + 1)
		# "@latest" means the published pointer; used literally it asks for <id>/latest/manifest.json.
		return {"id": key.substr(0, at), "version": "" if ver == "latest" else ver}
	return {"id": key, "version": ""}


## Where the player's solo choices are kept. A shell setting, not a game's: the shell is
## what fetches the packs, and a delivered game may not name a shell class.
const PREFS := "user://tmc_solo.cfg"


## The player's answer to "download this game's maps?" for [param content_id]: [constant ANSWER_YES], [constant ANSWER_NO], or "" when not asked yet. A choice made with the old loading-screen checkbox (`skip_maps`) reads as a no.
static func maps_answer(content_id: String) -> String:
	var cfg := ConfigFile.new()
	if cfg.load(PREFS) != OK:
		return ""
	var answer := str(cfg.get_value("maps_answer", content_id, ""))
	if answer == ANSWER_YES or answer == ANSWER_NO:
		return answer
	return ANSWER_NO if bool(cfg.get_value("skip_maps", content_id, false)) else ""


## Keeps the answer; "" forgets it, so the pop-up asks again on the next start.
static func set_maps_answer(content_id: String, answer: String) -> void:
	var cfg := ConfigFile.new()
	cfg.load(PREFS)  # A missing file is the first choice; any other failure starts clean.
	if cfg.has_section_key("skip_maps", content_id):
		cfg.erase_section_key("skip_maps", content_id)
	if answer == ANSWER_YES or answer == ANSWER_NO:
		cfg.set_value("maps_answer", content_id, answer)
	elif cfg.has_section_key("maps_answer", content_id):
		cfg.erase_section_key("maps_answer", content_id)
	if cfg.save(PREFS) != OK:
		GSLog.warn(CHANNEL, "could not keep the solo maps choice", {"path": PREFS})
		return
	# user:// in a browser is an IndexedDB mirror that is only written when asked.
	GSWeb.sync_filesystem()


## What the in-game session does about the maps once the game is up: "mount" (the player said yes, or the packs are already on the disk), "ask" (new player, never asked) or "none" (said no, or the game has no map pack).
## [param on_demand]: the game downloads each map when the player picks it (it called [method TmcSoloSession.available_maps]), so a new player is not asked to download them all: "Download all maps" stays on the Maps page.
static func maps_plan(answer: String, has_packs: bool, on_disk: bool, on_demand: bool = false) -> String:
	if not has_packs or answer == ANSWER_NO:
		return "none"
	if answer == ANSWER_YES or on_disk:
		return "mount"
	return "none" if on_demand else "ask"


## The maps a map pack's `provides.json` lists (`entries` of kind "map"), as rows a game lists before they are downloaded: `{id, name, map_kind, pack, key}`, where `pack` is [param pack_key] (the bulk pack) and `key` its one-map pack ([method per_map_key], "" when there is none).
static func provided_maps(provides: Dictionary, pack_key: String) -> Array:
	var out: Array = []
	var entries: Variant = provides.get("entries", [])
	if not (entries is Array):
		return out
	for e: Variant in entries:
		if not (e is Dictionary) or str((e as Dictionary).get("kind", "")) != "map":
			continue
		var id := str((e as Dictionary).get("id", ""))
		if not valid_map(id):
			continue
		out.append({
			"id": id,
			"name": str((e as Dictionary).get("name", id)),
			"map_kind": str((e as Dictionary).get("map_kind", "")),
			"pack": pack_key,
			"key": per_map_key(pack_key, id),
		})
	return out


## Whether the map pack whose `provides.json` is [param provides] lists [param map]: what lets a start map with no one-map pack come from its bulk pack.
static func pack_provides_map(provides: Dictionary, map: String) -> bool:
	return provided_maps(provides, "").any(func(row: Dictionary) -> bool: return row["id"] == map)

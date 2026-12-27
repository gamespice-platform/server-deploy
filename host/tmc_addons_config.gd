class_name TmcAddonsConfig
extends RefCounted

## The extra packs a server OWNER adds to a game, from `cfg/content/addons.yml`.

const CHANNEL := "tmc.content"

## The owner's file, under the config directory.
## Shares its file with the download list, which reads `entries:`; this reads `defaults:` and `games:`.
const FILE := "content/addons.yml"
## Before the cfg/ move; read through GSCfgLegacy until its cutoff.
const LEGACY_FILE := "addons.yml"

## The installer's answers, under the data directory: `{"packs": {"<owner>/<pack>": "<version>"}}`.
const RESOLVED_FILE := "content-addons.json"

const SECTION_KEYS: PackedStringArray = ["add", "remove"]
## `games.<game>.settings.<content_id>` takes these.
const ITEM_KEYS: PackedStringArray = ["enabled", "values"]

## `defaults: add:`, as written (`owner/pack` or `owner/pack@version`).
var defaults_add: PackedStringArray = PackedStringArray()

## `namespaces:`, extra owners (`owner/`) or ids whose packs may replace a shell's addons, as written. The same list belongs in the operator's own shell build ([TmcAddonNamespaces]).
var namespaces: PackedStringArray = PackedStringArray()

## `owner/repo[@version]` -> `{dir, repo, id, version}` for an entry of `server.yml`'s `addons:` list, or a loud failure.
## [param namespaces] is [method TmcAddonNamespaces.resolve] of the trusted owners; [param lock_versions] is the lock's `repo -> version`, which an unpinned
## entry takes. The owner has to be trusted (a creator's code is never installed or announced by name alone) and the repository has to be one this box can name a directory for.
static func addon_ref(raw: String, namespaces: PackedStringArray, lock_versions: Dictionary = {}) -> GSResult:
	var parsed := parse_entry(raw)

	if not parsed.ok:
		return GSResult.fail(GSError.CODE_INVALID, "addons: %s" % parsed.error.message, "an addon is owner/repo or owner/repo@version, e.g. gamemann/gs-trail")

	var ref := TmcGameRef.parse(str(parsed.value))
	var id := str(ref["id"])

	if not TmcAddonNamespaces.covers(namespaces, id):
		return GSResult.fail(
			GSError.CODE_INVALID, "addons: '%s' is not from a trusted owner." % id,
			"trusted: %s; add the owner under namespaces: in cfg/content/addons.yml (and the same in your shell build)" % ", ".join(namespaces)
		)

	var repo := id.get_slice("/", 1)
	var dir := TmcAddonNamespaces.dir_for_id(id)
	var version := str(ref["version"]).trim_prefix("v")

	if version == "":
		var lock := TmcAddonNamespaces.lock_repo(dir)
		version = str(lock_versions.get(lock, "")).trim_prefix("v")

	if version == "":
		return GSResult.fail(
			GSError.CODE_INVALID, "addons: %s has no version." % id,
			"write %s@<version>, or add %s to addons.lock" % [id, TmcAddonNamespaces.lock_repo(dir)]
		)

	# The version decides the directory: fc-weapons up to 1.4.51 holds the legacy arena_weapons.  gs-rename: keep
	dir = TmcAddonNamespaces.dir_for_id(id, version)
	return GSResult.success({"dir": dir, "repo": repo, "id": id, "version": version})


## `overlays:`, `owner/repo@version` addon packs to announce to clients beyond `addons.lock`.
var overlays: PackedStringArray = PackedStringArray()

## `games:`, game key as written -> `{"add": PackedStringArray, "remove": PackedStringArray}`.
var games: Dictionary = {}

## `games.<game>.settings:`, game key as written -> `{content_id: {enabled?, values?}}`. The operator's word over a player's item settings.
var item_settings: Dictionary = {}

## `<owner>/<pack>` -> version, from the installer's cache.
var resolved: Dictionary = {}

## Problems found while applying, for the boot report.
var warnings: PackedStringArray = PackedStringArray()


## Reads `cfg/content/addons.yml` and the installer's cache. A missing file is no extra packs.
static func load_from(config_dir: String, data_dir: String) -> GSResult:
	var out := TmcAddonsConfig.new()
	var dir := config_dir.rstrip("/")
	var path := GSCfgLegacy.find("%s/%s" % [dir, LEGACY_FILE], "%s/%s" % [dir, FILE])

	if path != "" and FileAccess.file_exists(path):
		var parsed := TmcYaml.parse_file(path)

		if not parsed.ok:
			return parsed

		var read := out.read(parsed.value as Dictionary)

		if not read.ok:
			return read.wrap("%s:" % path)

	var cache := "%s/%s" % [data_dir.rstrip("/"), RESOLVED_FILE]

	if FileAccess.file_exists(cache):
		var body: Variant = JSON.parse_string(FileAccess.get_file_as_string(cache))

		if body is Dictionary and (body as Dictionary).get("packs") is Dictionary:
			out.resolved = (body as Dictionary)["packs"]

	return GSResult.success(out)


## The `defaults:` section: only `add:`, which becomes [member defaults_add].
func _read_defaults(tree: Dictionary) -> GSResult:
	var defaults: Variant = tree.get("defaults", {})

	if defaults != null and not (defaults is String and str(defaults) == ""):
		if not (defaults is Dictionary):
			return GSResult.fail(GSError.CODE_INVALID, "defaults: must be a mapping with add:.")

		for key: String in (defaults as Dictionary):
			if key != "add":
				return GSResult.fail(
					GSError.CODE_INVALID, "defaults: unknown key '%s'." % key,
					"defaults takes add; remove is per game"
				)

		var added := _read_list("defaults", "add", (defaults as Dictionary).get("add", []))

		if not added.ok:
			return added

		defaults_add = added.value

	return GSResult.success(null)


## Takes a parsed `content/addons.yml` apart, refusing what it would otherwise have to guess at.
func read(tree: Dictionary) -> GSResult:
	for key: String in tree:
		if not key in ["defaults", "games", "namespaces", "overlays", "entries", "merge", "remove"]:
			return GSResult.fail(
				GSError.CODE_INVALID,
				"Unknown top-level key '%s'." % key,
				"expected defaults: and games:; see cfg.example/%s" % FILE
			)

	var read_defaults := _read_defaults(tree)

	if not read_defaults.ok:
		return read_defaults

	var spaces := _read_namespaces(tree.get("namespaces", []))

	if not spaces.ok:
		return spaces

	namespaces = spaces.value
	var over := _read_list("overlays", "overlays", tree.get("overlays", []))

	if not over.ok:
		return over

	for entry in (over.value as PackedStringArray):
		var ref := TmcGameRef.parse(entry)

		if str(ref["version"]) == "" or not TmcAddonNamespaces.covers(TmcAddonNamespaces.resolve(namespaces), str(ref["id"])):
			return GSResult.fail(
				GSError.CODE_INVALID, "overlays: %s needs @version and an owner listed under namespaces:." % entry,
				"a creator's addon is announced only when its owner is trusted"
			)

	overlays = over.value
	return _read_games(tree)


## The `games:` section: each game's `add:` and `remove:` lists, into [member games].
func _read_games(tree: Dictionary) -> GSResult:
	var listed: Variant = tree.get("games", {})

	if listed == null or (listed is String and str(listed) == ""):
		listed = {}

	if not (listed is Dictionary):
		return GSResult.fail(GSError.CODE_INVALID, "games: must map a game id to its packs.")

	for game: String in (listed as Dictionary):
		var section: Variant = (listed as Dictionary)[game]
		var where := "games: " + game
		var entry := {"add": PackedStringArray(), "remove": PackedStringArray()}

		if section is Array:
			section = {"add": section}
		elif section == null or (section is String and str(section) == ""):
			section = {}

		if not (section is Dictionary):
			return GSResult.fail(GSError.CODE_INVALID, "%s must be a mapping with add:, remove: and settings:." % where)

		for key: String in (section as Dictionary):
			if not key in SECTION_KEYS and key != "settings":
				return GSResult.fail(
					GSError.CODE_INVALID, "%s: unknown key '%s'." % [where, key],
					"a game takes add, remove and settings"
				)

		var settings := _read_item_settings(game, (section as Dictionary).get("settings", {}))

		if not settings.ok:
			return settings

		for field in SECTION_KEYS:
			var got := _read_list(where, field, (section as Dictionary).get(field, []))

			if not got.ok:
				return got

			entry[field] = got.value

		games[game] = entry

	return GSResult.success(null)


## One game's `settings:`, into [member item_settings].
func _read_item_settings(game: String, listed: Variant) -> GSResult:
	var where := "games: %s: settings" % game

	if listed == null or (listed is String and str(listed) == ""):
		return GSResult.success(null)

	if not (listed is Dictionary):
		return GSResult.fail(GSError.CODE_INVALID, "%s must map a content id to enabled: and values:." % where)

	var out := {}

	for named: String in (listed as Dictionary):
		var item: Variant = (listed as Dictionary)[named]
		var ref := parse_entry(named)

		if not ref.ok:
			return GSResult.fail(GSError.CODE_INVALID, "%s: %s" % [where, ref.error.message], str(ref.error.detail))

		# The id as the item itself is published: a retired spelling would match nothing.
		var content_id := str(ref.value)

		if content_id.contains("@"):
			return GSResult.fail(GSError.CODE_INVALID, "%s: %s: settings take no version." % [where, named], "write it as %s" % content_id.get_slice("@", 0))

		if out.has(content_id):
			return GSResult.fail(GSError.CODE_INVALID, "%s: %s is listed twice." % [where, content_id])

		if item == null or (item is String and str(item) == ""):
			item = {}

		if not (item is Dictionary):
			return GSResult.fail(GSError.CODE_INVALID, "%s: %s must be a mapping with enabled: and values:." % [where, content_id])

		var row := (item as Dictionary).duplicate(true)

		# A key with nothing under it says nothing, as everywhere else in this file.
		for key: String in ITEM_KEYS:
			if row.has(key) and (row[key] == null or (row[key] is String and str(row[key]) == "")):
				row.erase(key)

		for key: String in row:
			if not key in ITEM_KEYS:
				return GSResult.fail(GSError.CODE_INVALID, "%s: %s: unknown key '%s'." % [where, content_id, key])

		if row.has("enabled") and not (row["enabled"] is bool):
			return GSResult.fail(GSError.CODE_INVALID, "%s: %s: enabled must be true or false." % [where, content_id])

		if row.has("values") and not (row["values"] is Dictionary):
			return GSResult.fail(GSError.CODE_INVALID, "%s: %s: values must be a mapping." % [where, content_id])

		out[content_id] = row

	item_settings[game] = out
	return GSResult.success(null)


## [member item_settings] keyed by content id, which is what gs-cloud compares: it knows no cfg id or former name, though `games:` takes them.
func settings_by_content(content: TmcContent) -> Dictionary:
	var out := {}

	if content != null:
		for descriptor in content.games:
			var section := TmcGameConfig.section_in(item_settings, descriptor)

			if not section.is_empty():
				out[descriptor.effective_content_id().get_slice("@", 0)] = section

	for game: String in item_settings:
		if content == null or not TmcGameConfig.key_matches_any(game, content):
			out[game] = item_settings[game]

	return out


## Hands the games' `settings:` to gs-cloud. Loaded by path: a gs-cloud older than the file has no item settings to override.
func apply_item_settings(content: TmcContent = null) -> void:
	var path := "res://addons/gs_cloud/workshop/gs_cloud_item_settings.gd"
	if ResourceLoader.exists(path):
		(load(path) as GDScript).call("set_overrides", settings_by_content(content))
	elif not item_settings.is_empty():
		GSLog.warn(CHANNEL, "games settings: ignored, this gs-cloud has no item settings.")


## The packs [param descriptor] gets, `owner/pack@version` where a version is known and `owner/pack`
## where it is not yet (install-games pins those).
func entries_for(descriptor: GSGameDescriptor) -> PackedStringArray:
	var own: Dictionary = TmcGameConfig.section_in(games, descriptor)
	var removed := PackedStringArray()
	var by_id := {}
	var order := PackedStringArray()

	for id in (own.get("remove", PackedStringArray()) as PackedStringArray):
		removed.append(_id_of(id))

	for list: PackedStringArray in [defaults_add, own.get("add", PackedStringArray())]:
		for entry in list:
			var id := _id_of(entry)

			if id in removed:
				continue

			if not by_id.has(id):
				order.append(id)

			by_id[id] = entry

	var out := PackedStringArray()

	for id in order:
		out.append(by_id[id])

	return out


## Every pack the file asks for across [param content]'s games, one entry per id and
## the pinned spelling when any game pins it: what the installer resolves and prefetches.
func all_entries(content: TmcContent = null) -> PackedStringArray:
	var by_id := {}
	var order := PackedStringArray()
	var sources: Array[PackedStringArray] = []

	if content != null:
		for descriptor in content.games:
			sources.append(entries_for(descriptor))
	else:
		sources.append(defaults_add)

		for section: Dictionary in games.values():
			sources.append(section["add"])

	for list in sources:
		for entry in list:
			var id := _id_of(entry)

			if not by_id.has(id):
				order.append(id)
				by_id[id] = entry
			elif _version_of(by_id[id]) == "":
				by_id[id] = entry

	var out := PackedStringArray()

	for id in order:
		out.append(by_id[id])

	return out


## Appends every game's packs to its dependencies. Returns how many descriptors changed.
func apply_all(content: TmcContent) -> int:
	var changed := 0

	for descriptor in content.games:
		if apply(descriptor):
			changed += 1

	for key: String in games:
		if not TmcGameConfig.key_matches_any(key, content):
			warnings.append("cfg/%s names the game '%s', which is not on this server" % [FILE, key])

	return changed


## Appends [param descriptor]'s packs to `dependencies`, AFTER what the game lists, without
## repeating a content id it already has. True when anything was added.
func apply(descriptor: GSGameDescriptor) -> bool:
	var have := {}

	for key in descriptor.dependencies:
		have[_id_of(key)] = true

	# The server-only list too: a pack the server already mounts for the game is not
	# fetched twice, but it would still never reach a client if it were left there, so it
	# is only counted as present for the dedupe of an entry that names a SERVER pack.
	var added := PackedStringArray()
	var deps := descriptor.dependencies

	for entry in entries_for(descriptor):
		var id := _id_of(entry)
		var version := _version_of(entry)

		if have.has(id):
			continue

		if version == "":
			version = str(resolved.get(id, ""))

		if version == "":
			warnings.append(
				"%s: the pack %s has no version yet; ./server install-games resolves it" % [
					descriptor.game_id, id]
			)
			continue

		deps.append("%s@%s" % [id, version])
		added.append("%s@%s" % [id, version])
		have[id] = true

	if added.is_empty():
		return false

	# Assigned back: a PackedStringArray is a value, and `deps` is a copy of the property.
	descriptor.dependencies = deps
	GSLog.info(CHANNEL, "extra packs added to a game for this server", {
		"game": descriptor.game_id, "packs": ", ".join(added),
	})
	return true


func describe_lines() -> PackedStringArray:
	var lines := PackedStringArray()
	lines.append("defaults: +%d (%s)" % [defaults_add.size(), ", ".join(defaults_add)])

	for key: String in games:
		var section: Dictionary = games[key]
		lines.append("%s: +%d -%d (%s)" % [
			key, (section["add"] as PackedStringArray).size(),
			(section["remove"] as PackedStringArray).size(), ", ".join(section["add"]),
		])

	lines.append("pinned by install-games: %d" % resolved.size())
	return lines


## `<owner>/<pack>` or `<owner>/<pack>@<version>` -> normalised `id[@version]`, or a failure.
static func parse_entry(raw: String) -> GSResult:
	var ref := TmcGameRef.parse(raw)
	var id := str(ref["id"])
	var segments := id.split("/")

	if segments.size() != 2 or "" in segments:
		return GSResult.fail(
			GSError.CODE_INVALID, "'%s' is not <owner>/<pack>." % raw,
			"a pack here is a published content id, e.g. someone/extra-sounds"
		)

	var version := str(ref["version"])
	return GSResult.success(id if version == "" else "%s@%s" % [id, version])


func _read_list(where: String, field: String, value: Variant) -> GSResult:
	var out := PackedStringArray()

	if value == null or (value is String and str(value) == ""):
		return GSResult.success(out)

	if not (value is Array):
		return GSResult.fail(GSError.CODE_INVALID, "%s: %s must be a list." % [where, field])

	for raw in value:
		var one := parse_entry(str(raw))

		if not one.ok:
			return GSResult.fail(
				GSError.CODE_INVALID, "%s: %s: %s" % [where, field, one.error.message],
				str(one.error.detail)
			)

		if not out.has(str(one.value)):
			out.append(str(one.value))

	return GSResult.success(out)


func _read_namespaces(value: Variant) -> GSResult:
	var out := PackedStringArray()

	if value == null or (value is String and str(value) == ""):
		return GSResult.success(out)

	if not (value is Array):
		return GSResult.fail(GSError.CODE_INVALID, "namespaces: must be a list of owner/ or owner/repo.")

	for raw in value:
		var entry := str(raw).strip_edges()

		if not TmcAddonNamespaces.is_valid(entry):
			return GSResult.fail(
				GSError.CODE_INVALID, "namespaces: '%s' is not owner/ or owner/repo." % entry,
				"no wildcards; an owner ends in a slash"
			)

		if not out.has(entry):
			out.append(entry)

	return GSResult.success(out)


## `{dir, repo, id, version}` for each `overlays:` entry, in the shape `addon_set_from` returns. The directory is [method TmcAddonNamespaces.dir_for] (the inverse of `TmcHost.addon_repo`): an overlay of `gamemann/zee-gs-weapons` replaces the lock's `zee_weapons`, not a `zee_gs_weapons` no pack carries (the shell refused that as "not an addon pack" and joined on its own copy). The version decides a renamed directory: `gamemann/fc-weapons@1.4.40` is the legacy `arena_weapons` (with a warning), a newer one `fc_weapons`.  gs-rename: keep
func overlay_set() -> Array:
	var out: Array = []

	for entry in overlays:
		var ref := TmcGameRef.parse(entry)
		var id := str(ref["id"])
		var repo := id.get_slice("/", 1)
		var version := str(ref["version"]).trim_prefix("v")
		out.append({"dir": TmcAddonNamespaces.dir_for(repo, version), "repo": repo, "id": id, "version": version})

	return out


static func _id_of(entry: String) -> String:
	return str(TmcGameRef.parse(entry)["id"])


static func _version_of(entry: String) -> String:
	return str(TmcGameRef.parse(entry)["version"])

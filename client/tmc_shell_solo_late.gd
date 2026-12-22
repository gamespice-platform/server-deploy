class_name TmcShellSoloLate
extends RefCounted

## A web solo game starts on the addon groups it names as early, and the rest of its addons arrive after the game's gate opens: the 227 MiB weapons overlay was downloaded whole before the game started (~45 s cold), though the first seconds of play draw only the default loadout.
## A game opts in with `web_early_groups.json` in its pack, `{"<addon dir>": ["<group>", ...]}`; the files of the groups named, and every file in no group, go in the overlay the game starts on.
## [method GSCloudAddonSet.late_pack] fetches, packs (a few ms a frame) and mounts the rest once the gate is open. A browser only; a game without the file is unchanged.
## An optional string beside the lists, `"late_with": "<addon dir>"`, names the addon the late groups are drawn through: without that addon nothing would draw them, so they are not fetched
## (Playlot's fc-weapons guns are drawn on zee-gs-weapons' rigs; a player without that pack was sent 430 MB nobody could see).
## A game whose early list is every weapon it hands out writes `"late_with": "none"`: no addon has that name, so the rest never comes.

## The file in the game's pack that names the early groups.
const EARLY_FILE := "web_early_groups.json"

## Seconds after the game starts at which the top-up begins anyway, for a game with no load gate to open.
const START_ANYWAY_SEC := 20.0

var shell: Node = null

## The key in [constant EARLY_FILE] naming the addon the late groups need; a string, so a shell that predates it skips it as no list.
const LATE_WITH := "late_with"

## The addon dir the current game's late groups are drawn through; empty when they are always wanted.
var _late_with := ""
## The top-up is under way or done: a second call finds it so.
var _started := false


func _init(owner_shell: Node) -> void:
	shell = owner_shell


## The groups of [param text] (`{"<dir>": ["<group>", ...]}`), de-duplicated, in the order they are named; empty for anything else.
## An addon naming `*` has no late groups, so any `*` makes the result `["*"]`.
static func groups_in(text: String) -> PackedStringArray:
	var json := JSON.new()
	var out := PackedStringArray()
	if json.parse(text) != OK or not (json.data is Dictionary):
		return out
	for dir: Variant in (json.data as Dictionary):
		var list: Variant = (json.data as Dictionary)[dir]
		if not (list is Array):
			continue
		for group: Variant in list:
			var name := str(group)
			if name == GSCloudFile.ALL_GROUPS:
				return PackedStringArray([GSCloudFile.ALL_GROUPS])
			if name != "" and not out.has(name):
				out.append(name)
	return out


## The addon dir [param text] says its late groups are drawn through ([constant LATE_WITH]), or empty.
static func late_with_in(text: String) -> String:
	var json := JSON.new()
	if json.parse(text) != OK or not (json.data is Dictionary):
		return ""
	var value: Variant = (json.data as Dictionary).get(LATE_WITH, "")
	return value if value is String else ""


## Whether the late groups can be drawn: no addon is named, the overlay's [param addons] hold it, or this shell carries it.
static func late_wanted(late_with: String, addons: Dictionary) -> bool:
	return late_with == "" or addons.has(late_with) or DirAccess.dir_exists_absolute("res://addons/" + late_with)


## The groups the game's overlay should hold on this platform: empty (every group, the default) off the web, or when the game names none.
func early_groups(content_id: String, version: String) -> PackedStringArray:
	_late_with = ""
	if not GSPlatform.is_web() or bool(ProjectSettings.get_setting("tmc/solo/web_late_groups_off", false)):
		return PackedStringArray()
	var game: GSResult = await shell._cloud.resolve_manifest(StringName(content_id), version)
	if not game.ok:
		return PackedStringArray()
	var read: GSResult = await shell._cloud.read_pack_file(game.value as GSCloudManifest, EARLY_FILE)
	if not read.ok:
		return PackedStringArray()
	var text := (read.value as PackedByteArray).get_string_from_utf8()
	_late_with = late_with_in(text)
	return groups_in(text)


## Whether the running overlay left groups out, and which addons it holds: the plan, or an empty dictionary when nothing is late.
static func late_plan() -> Dictionary:
	var plan := GSCloudAddonSet.read_plan()
	var held: Variant = plan.get("groups", [])
	if not GSCloudAddonSet.mounted_this_boot(plan) or not (held is Array) or (held as Array).has(GSCloudFile.ALL_GROUPS):
		return {}
	if not (plan.get("addons", {}) is Dictionary) or (plan["addons"] as Dictionary).is_empty():
		return {}
	return plan


## Called before the game's scene enters the tree: when the overlay it runs on left groups out, says so to the game
## ([constant GSCloudAddonSet.LATE_PENDING]). A game reads it as it registers its weapons in [code]_ready[/code]; marked only in
## [method begin], after the scene was added, every late weapon had already been reported as missing from the pack.
func mark_pending() -> void:
	if not _started and not late_plan().is_empty():
		GSCloudAddonSet.mark_late_pending(true)


## Called as the game goes in: when the overlay it runs on left groups out, says so to the game ([constant GSCloudAddonSet.LATE_PENDING])
## and tops it up once the game's gate opens (or [constant START_ANYWAY_SEC] passes).
func begin() -> void:
	var plan := late_plan()
	if plan.is_empty() or _started:
		return
	GSCloudAddonSet.mark_late_pending(true)
	shell._cover.gate_opened.connect(_start.bind(plan), CONNECT_ONE_SHOT)
	shell.get_tree().create_timer(START_ANYWAY_SEC).timeout.connect(_start.bind(plan), CONNECT_ONE_SHOT)


func _start(plan: Dictionary) -> void:
	if _started:
		return
	_started = true
	if not late_wanted(_late_with, plan["addons"] as Dictionary):
		GSCloudAddonSet.mark_late_pending(false)
		GSLog.info(shell.CHANNEL, "late addon groups not fetched: nothing here draws them", {"without": _late_with})
		return
	var addons := GSCloudAddonSet.new(shell._cloud)
	addons.groups = PackedStringArray(plan.get("groups", []))
	var began := Time.get_ticks_msec()
	var late: GSResult = await addons.late_pack(plan["addons"] as Dictionary)
	GSCloudAddonSet.mark_late_pending(false)
	if late.ok:
		GSLog.info(shell.CHANNEL, "late addon groups mounted", {
			"ms": Time.get_ticks_msec() - began, "files": int((late.value as Dictionary).get("files", 0)),
			"bytes": int((late.value as Dictionary).get("bytes", 0)),
		})
	else:
		GSLog.warn(shell.CHANNEL, "late addon groups not mounted; those weapons stay undrawn", {"why": str(late.error)})

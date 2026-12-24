extends Node
## The saved window, then a loading picture until the shell calls [method drop] with its own screen up.
## An autoload, ready before the addon overlay is mounted, so it names nothing from any addon.

const START := "res://client/start.json"
const SPLASH := "res://client/branding/splash.png"
const BACKGROUND := "res://client/backgrounds/%s.jpg"
## The engine's project settings override (see `project.godot`), written by GameSpice Menu as settings change.
const WINDOW_FILE := "user://window.cfg"
## A shell that never calls [method drop] must still be usable.
const GIVE_UP_MSEC := 60000

var _cover: CanvasLayer = null
var _shown_at: int = 0


func _ready() -> void:
	set_process(false)
	if DisplayServer.get_name() == "headless":
		return
	add_to_group(&"tmc_boot_cover")
	var games := _games()
	var slug := _requested_game()
	if not OS.has_feature("web"):
		_restore_window(games, slug)
	_show_cover(games, slug)
	await RenderingServer.frame_post_draw
	# No `eval`: the game origin's CSP refuses it.
	var page: JavaScriptObject = JavaScriptBridge.get_interface("window") if OS.has_feature("web") else null
	if page != null and page.tmcShellDrawn != null:
		page.tmcShellDrawn()


func drop() -> void:
	set_process(false)
	if _cover != null:
		_cover.queue_free()
		_cover = null


func _process(_delta: float) -> void:
	if Time.get_ticks_msec() - _shown_at > GIVE_UP_MSEC:
		drop()


func _show_cover(games: Dictionary, slug: String) -> void:
	_cover = CanvasLayer.new()
	_cover.layer = 128
	add_child(_cover)
	var back := ColorRect.new()
	back.color = ProjectSettings.get_setting("application/boot_splash/bg_color", Color.BLACK)
	_cover.add_child(back)
	back.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var picture_path := BACKGROUND % slug if games.has(slug) else SPLASH
	if ResourceLoader.exists(picture_path):
		var picture := TextureRect.new()
		picture.texture = load(picture_path) as Texture2D
		picture.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		picture.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED if games.has(slug) else TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		picture.modulate = Color(0.5, 0.5, 0.5) if games.has(slug) else Color.WHITE
		back.add_child(picture)
		picture.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var label := Label.new()
	var entry: Variant = games.get(slug)
	label.text = "Loading %s…" % str((entry as Dictionary).get("name", slug)) if entry is Dictionary else "Loading…"
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.add_theme_font_size_override(&"font_size", 24)
	back.add_child(label)
	label.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE, Control.PRESET_MODE_MINSIZE, 32)
	_shown_at = Time.get_ticks_msec()
	set_process(true)


func _games() -> Dictionary:
	var res: JSON = load(START) as JSON if ResourceLoader.exists(START) else null
	var data: Variant = res.data if res != null else JSON.parse_string(FileAccess.get_file_as_string(START))
	var games: Variant = (data as Dictionary).get("games") if data is Dictionary else null
	return games if games is Dictionary else {}


## The slug of the game this launch names (`--solo`, `--game`, `?solo=`, `?game=`), or "".
func _requested_game() -> String:
	if OS.has_feature("web"):
		var page: JavaScriptObject = JavaScriptBridge.get_interface("window")
		var found := {}
		for pair: String in str(page.location.search).trim_prefix("?").split("&", false):
			found[pair.get_slice("=", 0)] = pair.get_slice("=", 1).uri_decode()
		return str(found.get("solo", found.get("game", ""))).get_file()
	var args := OS.get_cmdline_user_args()
	for flag: String in ["--solo", "--game"]:
		var at := args.find(flag)
		if at >= 0 and at + 1 < args.size():
			return args[at + 1].get_file()
		for arg: String in args:
			if arg.begins_with(flag + "="):
				return arg.get_slice("=", 1).get_file()
	return ""


## The requested game's saved window; with none requested and no override file yet, the newest saved one.
## Any other launch already has its window from the override file.
func _restore_window(games: Dictionary, slug: String) -> void:
	var values := {}
	var entry: Variant = games.get(slug)
	if entry is Dictionary:
		values = _window_values("%s/%s.local.json" % [str((entry as Dictionary).get("settings_dir", "user://settings")),
			str((entry as Dictionary).get("settings", ""))])
	if values.is_empty() and not FileAccess.file_exists(WINDOW_FILE):
		var newest := 0
		for id: Variant in games:
			var game: Dictionary = games[id]
			var path := "%s/%s.local.json" % [str(game.get("settings_dir", "user://settings")), str(game.get("settings", ""))]
			var found := _window_values(path)
			if not found.is_empty() and FileAccess.get_modified_time(path) > newest:
				newest = FileAccess.get_modified_time(path)
				values = found
	if not values.is_empty():
		_apply_window(values)


## `window_mode` and `window_size` from a settings document; empty when it holds neither.
func _window_values(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	var values: Variant = (parsed as Dictionary).get("values") if parsed is Dictionary else null
	if not values is Dictionary:
		return {}
	var out := {}
	for key: String in ["window_mode", "window_size"]:
		if (values as Dictionary).has(key):
			out[key] = str((values as Dictionary)[key])
	return out


## As GameSpice Menu applies them, and written to the override file for the next launch.
func _apply_window(values: Dictionary) -> void:
	var mode := DisplayServer.WINDOW_MODE_WINDOWED
	if values.get("window_mode", "") == "fullscreen":
		mode = DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN
	elif values.get("window_mode", "") == "borderless":
		mode = DisplayServer.WINDOW_MODE_FULLSCREEN
	var parts := str(values.get("window_size", "")).to_lower().split("x")
	var size := Vector2i.ZERO
	if parts.size() == 2 and parts[0].is_valid_int() and parts[1].is_valid_int():
		size = Vector2i(parts[0].to_int(), parts[1].to_int())
	if size.x < 320 or size.y < 240:
		size = Vector2i.ZERO
	var file := ConfigFile.new()
	var _loaded := file.load(WINDOW_FILE)
	file.set_value("display", "window/size/mode", mode)
	if size != Vector2i.ZERO:
		file.set_value("display", "window/size/window_width_override", size.x)
		file.set_value("display", "window/size/window_height_override", size.y)
	elif values.has("window_size"):
		for key: String in ["window/size/window_width_override", "window/size/window_height_override"]:
			if file.has_section_key("display", key):
				file.erase_section_key("display", key)
	var _saved := file.save(WINDOW_FILE)
	if DisplayServer.window_get_mode() != mode:
		DisplayServer.window_set_mode(mode)
	if mode != DisplayServer.WINDOW_MODE_WINDOWED or size == Vector2i.ZERO:
		return
	var screen := DisplayServer.screen_get_usable_rect(DisplayServer.window_get_current_screen())
	if screen.size.x > 0 and screen.size.y > 0:
		size = size.min(screen.size)
	if DisplayServer.window_get_size() != size:
		DisplayServer.window_set_size(size)
		DisplayServer.window_set_position(screen.position + (screen.size - size) / 2)

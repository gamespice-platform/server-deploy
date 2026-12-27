extends RefCounted
## The shell's side of the GameSpice start menu (gs-menu `start/gs_start_menu.gd`): opens it where the
## connect card shows and does what its signals ask. A shell without that addon keeps the connect card.
## `shell._menu` still says whether the menu state is up; the start menu follows its visibility.

const MENU_PATH := "res://addons/gs_menu/start/gs_start_menu.gd"
const TABLE := "res://client/start.json"
const BACKGROUNDS := "res://client/backgrounds/%s.jpg"
const CREDITS := "res://client/credits/%s.json"
## Each game's maps, modes and match options: a copy of its `game/start.json` (`tools/sync_start_data.py`), because the
## game itself is not downloaded yet when the menu asks.
const GAME_DATA := "res://client/start/%s.json"
const PREVIEWS := "res://client/start/previews/%s"
const PREVIEW_TYPES: PackedStringArray = ["webp", "jpg", "png"]
## The choice reaches the match through gs-game's reader; the menu's own half writes it.
const CHOICE_PATH := "res://addons/gs_menu/launch/gs_native_choice.gd"
const CONTENT_PATH := "res://addons/gs_game/runtime/gs_game_start_content.gd"
const DEFAULT_GAME := "game-playlot"
## Read in this order; only a checkout has them (the exports leave `cfg/content` out).
const OVERRIDES: PackedStringArray = [
	"res://cfg/server/content/overrides.yml", "res://cfg.example/server/content/overrides.yml"]
## Fatal Contact's one-map packs are named for their map with this in front.
const MAP_PACK_PREFIX := "fc-surf-dm-maps-"
const JOIN_FAILED_PATH := "res://addons/gs_menu/start/gs_join_failed.gd"
const TOKEN_FILE := "user://gs_auth_tokens.dat"
const PASSWORD_FILE := "user://selfhost_password"
const JOIN_TRIES := 24
const JOIN_WAIT_SEC := 5.0

var shell: Node = null
var menu: Control = null

var _overlay: VBoxContainer = null
var _note: Label = null
var _cancel: Button = null
var _join_address: String = ""
var _join_password: String = ""
var _join_transport: String = ""
var _server_pid: int = -1
var _games: Dictionary = {}
var _signing_in: bool = false
var _maps: Array = []
var _solo_bots: int = -1
## The game picked on the play page of a shell that was not opened for one.
var _picked: String = DEFAULT_GAME
var _pictures: Dictionary = {}
var _manifests: Dictionary = {}
## Manifests being read for the map list, and the last thing the content client said about one: not the player's business.
var _reading: int = 0
var _quiet: String = ""


func _init(owner_shell: Node) -> void:
	shell = owner_shell


func open() -> void:
	if menu != null or shell._menu == null or not ResourceLoader.exists(MENU_PATH):
		return
	var script := load(MENU_PATH) as GDScript
	if script == null or not script.can_instantiate():
		return
	var table: Variant = JSON.parse_string(FileAccess.get_file_as_string(TABLE))
	if table is Dictionary:
		_games = (table as Dictionary).get("games", {})

	menu = script.new() as Control
	menu.name = "Start"
	var layer: Node = shell._menu.get_parent()
	layer.add_child(menu)
	menu.set_anchors_preset(Control.PRESET_FULL_RECT)
	menu.connect(&"join_requested", _on_join)
	menu.connect(&"solo_requested", _on_solo)
	menu.connect(&"exit_requested", _on_exit)
	menu.connect(&"sign_in_requested", _on_sign_in)
	_build_overlay(layer)

	# The card underneath must be neither seen nor focused.
	shell._menu.modulate.a = 0.0
	shell._menu.set(&"focus_behavior_recursive", 1)
	shell._menu.visibility_changed.connect(_follow)
	shell.tree_exiting.connect(_stop_server)
	_follow()
	_maps = _listed_maps(_play_slug())
	_refresh()
	_resume_session()
	_fetch_pack_maps(_play_slug())


## A named server is joined with no menu first; a failed join or leaving it opens the menu.
func before_join(wanted: String) -> void:
	if wanted == "":
		open()
	elif not GSPlatform.is_web():
		await TmcSignInWait.bounded(shell, _resume_session)


## A failed download or scene leaves the socket up and says nothing more, so the join ends here.
## Deferred: a refusal disconnects by itself right after it fails.
func leave_failed_join() -> void:
	var link: GSClientLink = shell.link
	if link != null and link.is_connected_to_server() and link.phase == GSClientLink.Phase.FAILED:
		link.disconnect_from_server(link.last_error.message)


## Back to the menu after a lost link; `address` is set when the link died during a join.
func reopen(address: String) -> void:
	if address.is_empty():
		open()
	else:
		join_failed(address)


## A join of [param address] did not get in: the menu, under a panel saying why.
## Pass [param why] when the sentence is already known: opening the menu writes content progress over the status line.
func join_failed(address: String, why: String = "") -> void:
	open()
	# Deferred: after a lost link the shell writes its sentence after this.
	_show_join_failed.call_deferred(address, why)


func _show_join_failed(address: String, why: String) -> void:
	if menu == null or not shell._menu.visible or not ResourceLoader.exists(JOIN_FAILED_PATH):
		return
	(load(JOIN_FAILED_PATH) as GDScript).call(&"open", menu.get_parent(), address,
			shell._status.text if why.is_empty() else why,
			shell._connect_to.bind(address))


## The password a menu join asked for, for that address only; also pins its transport.
func join_password(link: GSClientLink, address: String) -> String:
	if address != _join_address:
		return ""
	if _join_transport == "udp":
		link.transport_preference = "udp"
	return _join_password


func _slug() -> String:
	var slug: String = shell._user_arg("--game")
	if slug == "" and GSPlatform.is_web():
		slug = GSWeb.query_param("game")
	return slug if _games.has(slug) else ""


## The game a match from this menu is played in.
func _play_slug() -> String:
	var slug := _slug()
	return slug if slug != "" else _picked


## [param slug]'s own start data, empty when none is shipped.
static func game_data(slug: String) -> Dictionary:
	var path := GAME_DATA % slug
	if not FileAccess.file_exists(path):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	return parsed if parsed is Dictionary else {}


## What the play page shows for the game being played: its maps, modes and options.
func _play_context() -> Dictionary:
	var slug := _play_slug()
	var data := game_data(slug)
	var options: Array = []
	if _slug() == "":
		var choices: Array = []
		for key: String in _games:
			choices.append({"value": key, "label": str((_games[key] as Dictionary).get("name", key))})
		options.append({"key": "game", "label": "Game", "type": "choice", "default": slug, "choices": choices, "reloads": true})
	var modes: Array = []
	if ResourceLoader.exists(CHOICE_PATH):
		var choice := load(CHOICE_PATH) as GDScript
		var entry: Dictionary = _games.get(slug, {})
		if entry.has("bots"):
			data["bots"] = entry["bots"]
		options.append_array(choice.call(&"options_from", data))
		modes = data.get("modes", []) if choice.call(&"supported") else []
	var context := {"maps": _maps, "modes": modes, "play_options": options, "maps_note": "", "map_picture": _picture, "option_changed": _on_option}
	if data.has("max_players"):
		context["max_players"] = int(data["max_players"])
	return context


func _on_option(key: String, value: Variant) -> void:
	if key != "game" or str(value) == _picked or not _games.has(str(value)):
		return
	_picked = str(value)
	_maps = _listed_maps(_picked)
	menu.call(&"update_context", _play_context())
	_fetch_pack_maps(_picked)


func _refresh() -> void:
	var slug := _slug()
	var entry: Dictionary = _games.get(slug, {})
	var background: Texture2D = null
	for art: String in [slug, "default"]:
		if background == null and art != "" and ResourceLoader.exists(BACKGROUNDS % art):
			background = load(BACKGROUNDS % art) as Texture2D

	var api_base: String = shell._auth.config.backbone_url if shell._auth != null else ""
	if api_base == "":
		var auth_file: Variant = JSON.parse_string(FileAccess.get_file_as_string(shell.AUTH_CONFIG))
		if auth_file is Dictionary:
			api_base = str((auth_file as Dictionary).get("backbone_url", ""))

	var context := {
		# The site knows a game by its url: `airdrift`, not `game-airdrift`.
		"game_id": slug.trim_prefix("game-").trim_prefix("mg-"),
		"game_slug": slug,
		"game_name": str(entry.get("name", "GameSpice")),
		"api_base": api_base,
		"auth": shell._auth,
		"background": background,
		"is_web": GSPlatform.is_web(),
		"settings_namespace": str(entry.get("settings", "tmc_shell")),
		"default_port": 6070,
		"default_web_port": 6065,
	}
	context.merge(_play_context())
	if entry.has("settings_dir"):
		context["settings_directory"] = str(entry["settings_dir"])
	if slug != "":
		context["credits"] = [CREDITS % slug]
	menu.call(&"setup", context)


## The maps the game itself has and those a server checkout names for [param slug], led by "" (the game's own default).
## An entry that is a whole map pack is left to [method _fetch_pack_maps], which reads what it holds.
func _listed_maps(slug: String) -> Array:
	var out: Array = (game_data(slug).get("maps", []) as Array).duplicate()
	var known: Dictionary = {}
	for row: Dictionary in out:
		known[str(row["id"])] = true
	var content := str((_games.get(slug, {}) as Dictionary).get("content", ""))
	var bulk := TmcSolo.map_packs(content)
	for path: String in OVERRIDES:
		if not FileAccess.file_exists(path):
			continue
		var in_game := false
		var in_maps := false
		for line: String in FileAccess.get_file_as_string(path).split("\n"):
			var text := line.get_slice("#", 0).rstrip(" \r\t")
			var depth := text.length() - text.lstrip(" ").length()
			text = text.strip_edges()
			if text == "":
				continue
			if depth <= 2:
				in_game = text == slug + ":"
				in_maps = false
			elif in_game and depth == 4:
				in_maps = text == "maps:"
			elif in_maps and text.begins_with("- ") and not bulk.has(text.substr(2)):
				var id := text.substr(2).get_slice("/", 1).trim_prefix(MAP_PACK_PREFIX)
				if not known.has(id):
					known[id] = true
					out.append({"id": id, "name": id.capitalize()})
		break
	return _with_default(out)


func _with_default(rows: Array) -> Array:
	if not rows.is_empty() and str((rows[0] as Dictionary).get("id", "")) != "":
		rows.push_front({"id": "", "name": "Default map"})
	return rows


## Adds the maps the game's published map packs and collections hold (lists only, nothing downloaded).
func _fetch_pack_maps(slug: String) -> void:
	var content := str((_games.get(slug, {}) as Dictionary).get("content", ""))
	var packs := TmcSolo.map_packs(content)
	var collections: Array = game_data(slug).get("collections", [])
	if packs.is_empty() and collections.is_empty():
		return
	shell._ensure_cloud()
	menu.call(&"update_context", {"maps_note": "Looking for more maps to download..."})
	var failed := false
	var seen: Dictionary = {}
	for row: Dictionary in _maps:
		seen[str(row["id"])] = true
	var rows: Array = _maps.duplicate()
	for key: String in packs:
		if _manifests.get(key) == null:
			_manifests.erase(key)  # It failed the last time: ask again.
		var manifest := await _manifest(key)
		if manifest == null:
			failed = true
			continue
		for row: Dictionary in TmcSolo.provided_maps(manifest.provides, key):
			if not seen.has(str(row["id"])):
				seen[str(row["id"])] = true
				rows.append({"id": str(row["id"]), "name": str(row["name"]), "pack": key,
					"map_kind": str(row.get("map_kind", ""))})
	for collection: String in collections:
		var ids := await _collection(collection)
		failed = failed or ids.is_empty()
		for id: String in ids:
			if not seen.has(id):
				seen[id] = true
				rows.append((load(CONTENT_PATH) as GDScript).call(&"collection_row", collection, id))
	# Another game was picked while this one's lists were on their way.
	if slug != _play_slug():
		return
	_maps = _with_default(rows)
	menu.call(&"update_context", {"maps": _maps,
		"maps_note": "Could not load the full map list. Maps to download may be missing." if failed else ""})


## The manifest of the latest published version of [param key], or null.
func _manifest(key: String) -> GSCloudManifest:
	if _manifests.has(key):
		return _manifests[key]
	var found: GSCloudManifest = null
	var latest: GSResult = await shell._solo_packs._resolve_solo_key(key)
	if latest.ok:
		if not shell._cloud.phase_changed.is_connected(_on_reading_phase):
			shell._cloud.phase_changed.connect(_on_reading_phase)
		_reading += 1
		var resolved: GSResult = await shell._cloud.resolve_manifest(
			StringName(str(latest.value["id"])), str(latest.value["version"]))
		_reading -= 1
		if resolved.ok:
			found = resolved.value
	_manifests[key] = found
	return found


func _on_reading_phase(_phase: int, text: String) -> void:
	if _reading > 0:
		_quiet = text


func _collection(collection: String) -> PackedStringArray:
	if not ResourceLoader.exists(CONTENT_PATH):
		return PackedStringArray()
	var http := GSHttp.new()
	shell.add_child(http)
	var ids := PackedStringArray()
	for base: String in shell._cloud.resolved_http_base_urls():
		var got: GSResult = await http.get_json("%s/%s/collection.json" % [base.rstrip("/"), collection])
		if got.ok and got.value is Dictionary:
			ids = (load(CONTENT_PATH) as GDScript).call(&"collection_ids", got.value, collection)
			break
	http.queue_free()
	return ids


## A map's preview: this build's copy of the game's picture, else the published pack's `previews/<id>`.
func _picture(row: Dictionary) -> Texture2D:
	var id := str(row.get("id", ""))
	if not ResourceLoader.exists(CONTENT_PATH):
		return null
	var key := str(row.get("pack", ""))
	var held := "%s:%s:%s" % [_play_slug(), key, id]
	if _pictures.has(held):
		return _pictures[held]
	var bundled := (load(CONTENT_PATH) as GDScript).call(&"held_picture", PREVIEWS % _play_slug(), id) as Texture2D
	if bundled != null or key == "":
		_pictures[held] = bundled
		return bundled
	shell._ensure_cloud()
	var got: Texture2D = null
	var manifest := await _manifest(key)
	if manifest != null:
		for type in PREVIEW_TYPES:
			var path := "previews/%s.%s" % [id, type]
			if manifest.files.any(func(file: Object) -> bool: return str(file.get(&"path")) == path):
				var bytes: GSResult = await shell._cloud.read_pack_file(manifest, path)
				if bytes.ok:
					got = (load(CONTENT_PATH) as GDScript).call(&"decode", bytes.value, type)
				break
	_pictures[held] = got
	return got


## A refusal the player sees on the play page as well as in the status line.
func _refuse(message: String) -> void:
	shell._say(message)
	for node: Node in menu.find_children("*", "", true, false):
		if node.has_method(&"options") and node.has_method(&"on_status"):
			node.call(&"on_status", message, "error")


## Hands the choice to the match about to start, or takes it back when [param options] is empty.
func _publish_choice(options: Dictionary) -> void:
	if not ResourceLoader.exists(CHOICE_PATH):
		return
	var choice := load(CHOICE_PATH) as GDScript
	if options.is_empty():
		choice.call(&"clear")
	else:
		choice.call(&"publish", choice.call(&"of", options))


## One option as a console argument: bools are 1 or 0, and a whole number has no point.
static func console_text(value: Variant) -> String:
	if value is bool:
		return "1" if value else "0"
	if value is float and value == floorf(value):
		return str(int(value))
	return str(value)


## The game reads its solo bot count from `offline_bots` in `_ready`; this is set as the node enters,
## before that. Negative stops it.
func _apply_solo_bots(count: int) -> void:
	_solo_bots = count
	var tree: SceneTree = shell.get_tree()
	if count >= 0 and not tree.node_added.is_connected(_on_node_added):
		tree.node_added.connect(_on_node_added)
	elif count < 0 and tree.node_added.is_connected(_on_node_added):
		tree.node_added.disconnect(_on_node_added)


func _on_node_added(node: Node) -> void:
	if &"offline_bots" in node:
		node.set(&"offline_bots", _solo_bots)


func _build_overlay(layer: Node) -> void:
	_overlay = VBoxContainer.new()
	_overlay.name = "StartStatus"
	_overlay.theme = TmcShellStyle.theme()
	_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_overlay.alignment = BoxContainer.ALIGNMENT_END
	layer.add_child(_overlay)
	_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_note = Label.new()
	_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_note.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_overlay.add_child(_note)
	_cancel = Button.new()
	_cancel.text = "Cancel sign-in"
	_cancel.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_cancel.visible = false
	_cancel.pressed.connect(func() -> void: shell._auth.cancel_sign_in())
	_overlay.add_child(_cancel)
	# The shell writes its status into the card's label from many places; mirror it.
	var poll := Timer.new()
	poll.wait_time = 0.25
	poll.autostart = true
	poll.timeout.connect(_mirror_status)
	_overlay.add_child(poll)


func _mirror_status() -> void:
	if not _signing_in and shell._status != null:
		var said: String = shell._status.text
		_note.text = "" if said == _quiet else said


func _follow() -> void:
	var up: bool = shell._menu.visible
	menu.visible = up
	_overlay.visible = up
	# Back from a game: the server this menu started for it goes with it.
	if up and not shell._joining:
		_stop_server()
		_publish_choice({})


func _on_exit() -> void:
	_stop_server()
	shell.get_tree().quit()


func _on_join(target: Dictionary) -> void:
	_apply_solo_bots(-1)
	_publish_choice({})
	var address := "%s:%d" % [str(target.get("host", "")), int(target.get("port", 0))]
	_join_transport = str(target.get("transport", ""))
	if _join_transport in ["ws", "wss"]:
		address = "%s://%s" % [_join_transport, address]
	_join_address = address
	_join_password = str(target.get("password", ""))
	shell._address.text = address
	shell._connect_to(address)


func _on_solo(options: Dictionary) -> void:
	_quiet = ""
	var extra: Dictionary = options.get("extra", {})
	var slug := _slug()
	if slug == "":
		slug = str(extra.get("game", ""))
	_apply_solo_bots(-1)
	if str(options.get("mode", "solo")) == "host":
		_host(slug, options, extra)
		return
	# Solo runs in this process and opens no socket.
	var content := str((_games.get(slug, {}) as Dictionary).get("content", ""))
	if content == "":
		_refuse("This game has no solo pack yet.")
		return
	_apply_solo_bots(int(extra.get("bot_quota", -1)))
	_publish_choice(options)
	shell._solo_flow._start_solo(content, "", str(options.get("map", "")))


## A dedicated server from this checkout's `./server`, joined once it answers.
func _host(slug: String, options: Dictionary, extra: Dictionary) -> void:
	var script := ProjectSettings.globalize_path("res://").path_join("server")
	if OS.has_feature("windows") or GSPlatform.is_web() or not FileAccess.file_exists(script):
		_refuse("Hosting is not in this build. Run ./server from gs-server-deploy on Linux or macOS, then join it from here.")
		return
	_stop_server()
	var port := int(options.get("port", 6070))
	var web: bool = options.get("web_clients", false)
	var web_port := int(options.get("web_port", 6065))
	# Dual listens WebSocket on --port and ENet on --enet-port; without web clients there is only ENet.
	var listen := web_port if web else port
	var args := PackedStringArray(["--game", slug, "--port", str(listen)])
	for pair: Array in [["--bind", options.get("bind_ip", "0.0.0.0")], ["--name", options.get("server_name", "")],
			["--map", options.get("map", "")], ["--max-players", options.get("max_players", "")]]:
		if str(pair[1]) != "":
			args.append_array([str(pair[0]), str(pair[1])])
	args.append_array(["--", "--transport", "dual" if web else "enet"])
	if web:
		args.append_array(["--enet-port", str(port)])
	if options.get("register_tmc", false):
		args.append_array(["+sv_register_tmc", "1"])
	for key: String in extra:
		if key != "game":
			args.append_array(["+" + key, console_text(extra[key])])
	# Never argv: every user on the machine can read it. The host reads the file and deletes it.
	var password := str(options.get("password", ""))
	if password != "":
		var file := FileAccess.open(PASSWORD_FILE, FileAccess.WRITE)
		if file == null:
			_refuse("Could not pass the password to the server.")
			return
		# Closed to others while it is still empty.
		FileAccess.set_unix_permissions(PASSWORD_FILE, FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_WRITE_OWNER)
		file.store_string(password)
		file.close()
		args.append_array(["--password-file", ProjectSettings.globalize_path(PASSWORD_FILE)])

	# Through bash, so a checkout's generated ./server needs no execute bit.
	var command := PackedStringArray([script])
	command.append_array(args)
	_publish_choice(options)
	_server_pid = OS.create_process("bash", command)
	# The server has its copy; this process only joins it.
	_publish_choice({})
	if _server_pid <= 0:
		_refuse("The server did not start.")
		return
	_join_address = "127.0.0.1:%d" % listen if web else "127.0.0.1:%d" % port
	_join_password = password
	_join_transport = "" if web else "udp"
	var bind := str(options.get("bind_ip", "0.0.0.0"))
	if bind not in ["", "*", "0.0.0.0"]:
		_join_address = "%s:%d" % [bind, listen]
	await _join_own_server(_server_pid)


func _join_own_server(pid: int) -> void:
	for attempt in JOIN_TRIES:
		shell._say("Starting your server… (%d)" % (attempt + 1))
		await shell.get_tree().create_timer(JOIN_WAIT_SEC).timeout
		# A newer start, or leaving, ends this one.
		if pid != _server_pid:
			return
		if not OS.is_process_running(pid):
			_refuse("The server stopped. Run ./server in a terminal to see why.")
			return
		shell._address.text = _join_address
		await shell._connect_to(_join_address)
		if pid != _server_pid or (shell.link != null and shell.link.is_connected_to_server()):
			return
	_refuse("Your server is running, but this client could not join it at %s." % _join_address)


func _stop_server() -> void:
	if _server_pid > 0 and OS.is_process_running(_server_pid):
		OS.kill(_server_pid)
	_server_pid = -1


## The auth client, shared by the connect card and the menu.
func build_auth() -> void:
	shell._auth = GSAuthClient.new()
	shell._auth.name = "Auth"
	# The shell drives sign-in itself, at the one moment it makes sense: nothing
	# here should start a login because a node entered the tree.
	shell._auth.auto_sign_in = false
	shell._auth.config = GSAuthConfig.new()
	shell._auth.config.client_name = "TMC Web Player"

	# The backbone comes from a file shipped in the build, like `client/content.json`: a browser has neither env nor argv, and a query-string URL
	# would decide where the single-use sign-in code is redeemed, a credential-forwarding link. (`config_file`'s default is an IndexedDB path no operator can fill.)
	shell._auth.config_file = shell.AUTH_CONFIG if FileAccess.file_exists(shell.AUTH_CONFIG) else ""

	if shell._auth.config_file == "":
		GSLog.info(
			shell.CHANNEL,
			"no auth configuration; signing in against the default backbone",
			{"looked_for": shell.AUTH_CONFIG, "backbone": shell._auth.config.backbone_url}
		)

	shell.add_child(shell._auth)


## A direct launch has no handoff: a stored sign-in is picked up quietly.
func _resume_session() -> void:
	if shell._auth != null or GSPlatform.is_web() or not FileAccess.file_exists(TOKEN_FILE):
		return
	build_auth()
	var res: GSResult = await shell._auth.restore_session()
	if res.ok:
		shell._adopt_identity(res.value)
	if menu != null:
		_refresh()


## The player's own button: the device flow, approved on the TMC site in their browser.
func _on_sign_in() -> void:
	if _signing_in or GSPlatform.is_web():
		return
	_signing_in = true
	if shell._auth == null:
		build_auth()
	shell._auth.device_code_ready.connect(_on_device_code, CONNECT_ONE_SHOT)
	_note.text = "Asking for a sign-in code…"
	_cancel.visible = true
	var res: GSResult = await shell._auth.start_device_login()
	_signing_in = false
	_cancel.visible = false
	if shell._auth.device_code_ready.is_connected(_on_device_code):
		shell._auth.device_code_ready.disconnect(_on_device_code)
	if res.ok:
		shell._adopt_identity(res.value)
		shell._say("")
	else:
		shell._say("Sign-in did not finish: %s" % res.error.message)
	_refresh()


func _on_device_code(user_code: String, uri: String, _expires_in: int) -> void:
	_note.text = "Enter the code %s at %s" % [user_code, uri]
	if uri.begins_with("https://") or uri.begins_with("http://"):
		OS.shell_open(uri)

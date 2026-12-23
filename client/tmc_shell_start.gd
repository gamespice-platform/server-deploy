extends RefCounted
## The shell's side of the GameSpice start menu (gs-menu `start/gs_start_menu.gd`): opens it where the
## connect card shows and does what its signals ask. A shell without that addon keeps the connect card.
## `shell._menu` still says whether the menu state is up; the start menu follows its visibility.

const MENU_PATH := "res://addons/gs_menu/start/gs_start_menu.gd"
const TABLE := "res://client/start.json"
const BACKGROUNDS := "res://client/backgrounds/%s.jpg"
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
	_refresh()
	_resume_session()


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


func _refresh() -> void:
	var slug := _slug()
	var entry: Dictionary = _games.get(slug, {})
	var options: Array = []
	if slug == "":
		var choices: Array = []
		for key: String in _games:
			choices.append({"value": key, "label": str((_games[key] as Dictionary).get("name", key))})
		options.append({"key": "game", "label": "Game", "type": "choice", "default": "game-playlot", "choices": choices})
	options.append({"key": "bot_quota", "label": "Bots (self-host)", "type": "int", "default": 8, "choices": []})

	var background: Texture2D = null
	for art: String in [slug, "default"]:
		if background == null and art != "" and ResourceLoader.exists(BACKGROUNDS % art):
			background = load(BACKGROUNDS % art) as Texture2D

	var api_base: String = shell._auth.config.backbone_url if shell._auth != null else ""
	if api_base == "":
		var auth_file: Variant = JSON.parse_string(FileAccess.get_file_as_string(shell.AUTH_CONFIG))
		if auth_file is Dictionary:
			api_base = str((auth_file as Dictionary).get("backbone_url", ""))

	menu.call(&"setup", {
		"game_id": slug,
		"game_name": str(entry.get("name", "GameSpice")),
		"api_base": api_base,
		"auth": shell._auth,
		"background": background,
		"is_web": GSPlatform.is_web(),
		"maps": [],
		"settings_namespace": slug if slug != "" else "tmc_shell",
		"default_port": 6070,
		"default_web_port": 6065,
		"play_options": options,
	})


func _build_overlay(layer: Node) -> void:
	_overlay = VBoxContainer.new()
	_overlay.name = "StartStatus"
	_overlay.theme = TmcShellStyle.theme()
	_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_overlay.alignment = BoxContainer.ALIGNMENT_END
	layer.add_child(_overlay)
	_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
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
		_note.text = shell._status.text


func _follow() -> void:
	var up: bool = shell._menu.visible
	menu.visible = up
	_overlay.visible = up
	# Back from a game: the server this menu started for it goes with it.
	if up and not shell._joining:
		_stop_server()


func _on_exit() -> void:
	_stop_server()
	shell.get_tree().quit()


func _on_join(target: Dictionary) -> void:
	var address := "%s:%d" % [str(target.get("host", "")), int(target.get("port", 0))]
	_join_transport = str(target.get("transport", ""))
	if _join_transport in ["ws", "wss"]:
		address = "%s://%s" % [_join_transport, address]
	_join_address = address
	_join_password = str(target.get("password", ""))
	shell._address.text = address
	shell._connect_to(address)


func _on_solo(options: Dictionary) -> void:
	var extra: Dictionary = options.get("extra", {})
	var slug := _slug()
	if slug == "":
		slug = str(extra.get("game", ""))
	if str(options.get("mode", "solo")) == "host":
		_host(slug, options, extra)
		return
	# Solo runs in this process and opens no socket.
	var content := str((_games.get(slug, {}) as Dictionary).get("content", ""))
	if content == "":
		shell._say("This game has no solo pack yet.")
		return
	shell._solo_flow._start_solo(content, "", str(options.get("map", "")))


## A dedicated server from this checkout's `./server`, joined once it answers.
func _host(slug: String, options: Dictionary, extra: Dictionary) -> void:
	var script := ProjectSettings.globalize_path("res://").path_join("server")
	if OS.has_feature("windows") or GSPlatform.is_web() or not FileAccess.file_exists(script):
		shell._say("Self-hosting needs the server package (./server from gs-server-deploy) on Linux or macOS.")
		return
	_stop_server()
	var port := int(options.get("port", 6070))
	var web: bool = options.get("web_clients", false)
	var web_port := int(options.get("web_port", 6065))
	# Dual listens WebSocket on --port and ENet on --enet-port; without web clients there is only ENet.
	var listen := web_port if web else port
	var args := PackedStringArray(["--game", slug, "--port", str(listen)])
	for pair: Array in [["--bind", options.get("bind_ip", "0.0.0.0")], ["--name", options.get("server_name", "")],
			["--map", options.get("map", "")]]:
		if str(pair[1]) != "":
			args.append_array([str(pair[0]), str(pair[1])])
	args.append_array(["--", "--transport", "dual" if web else "enet"])
	if web:
		args.append_array(["--enet-port", str(port)])
	if options.get("register_tmc", false):
		args.append_array(["+sv_register_tmc", "1"])
	for key: String in extra:
		if key != "game":
			args.append_array(["+" + key, str(extra[key])])
	# Never argv: every user on the machine can read it. The host reads the file and deletes it.
	var password := str(options.get("password", ""))
	if password != "":
		var file := FileAccess.open(PASSWORD_FILE, FileAccess.WRITE)
		if file == null:
			shell._say("Could not pass the password to the server.")
			return
		file.store_string(password)
		file.close()
		FileAccess.set_unix_permissions(PASSWORD_FILE, FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_WRITE_OWNER)
		args.append_array(["--password-file", ProjectSettings.globalize_path(PASSWORD_FILE)])

	# Through bash, so a checkout's generated ./server needs no execute bit.
	var command := PackedStringArray([script])
	command.append_array(args)
	_server_pid = OS.create_process("bash", command)
	if _server_pid <= 0:
		shell._say("The server did not start.")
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
			shell._say("The server stopped. Run ./server in a terminal to see why.")
			return
		shell._address.text = _join_address
		await shell._connect_to(_join_address)
		if pid != _server_pid or (shell.link != null and shell.link.is_connected_to_server()):
			return
	shell._say("Your server is running, but this client could not join it at %s." % _join_address)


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

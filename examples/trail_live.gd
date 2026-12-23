extends "res://examples/enet_relay.gd"

## A picture of a worn trail in a DELIVERED game: a host, a second player in a process of its own who puts a trail on and walks,
## and this process's client looking at that player. tools/trail_shots.sh runs it for every game.
##   trail_live.tscn -- --game buses --shots <dir> --trails <gs-trail>/content/gs-trails
## Exit 0 with <dir>/<game>.png (HUD hidden, camera on the wearer) and <dir>/<game>_play.png (the player's own view), 3 when the
## game is not published here, 1 when no trail was drawn.

const HttpServer := preload("res://examples/fixtures/ws_http_server.gd")
const WORN := "ember"
const OWN := "frost"
const POINTS := 6
const CORNERS := [Vector3(3.2, 2.6, 3.2), Vector3(-3.2, 2.6, 3.2), Vector3(-3.2, 2.6, -3.2), Vector3(3.2, 2.6, -3.2)]
const LEGS := [KEY_W, KEY_D, KEY_S, KEY_A]
## Games that read the movement keys only while the pointer is captured, which a headless client cannot do: their walker gets a window.
const WINDOWED_WALKER := ["prophunt"]

var _shots := ""
var _trails := ""
var _join_port := 0
var _walker := -1
var _trail_link: TmcTrailLink = null
var _http: Node = null
var _clear := false  ## No wall between the camera and the wearer.


func _ready() -> void:
	var args := OS.get_cmdline_user_args()
	for i in range(args.size() - 1):
		match args[i]:
			"--shots": _shots = args[i + 1]
			"--trails": _trails = args[i + 1]
			"--walk": _join_port = int(args[i + 1])
	super()
	_root += "_walk" if _join_port > 0 else "_look"


func _run() -> void:
	GSPaths.remove_tree(_root)
	for pack: String in PACKS.get(_game, []):
		if not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path("res://dist/" + pack)):
			_skip("dist/%s is not published here" % pack)
			return
	_write_config("")
	var ok := await _boot(CONTENT)
	if ok and _join_port > 0:
		await _walk()
	elif ok:
		ok = await _look()
	if _walker > 0:
		var _killed := OS.kill(_walker)
	await _teardown()
	GSPaths.remove_tree(_root)
	get_tree().quit(0 if ok else 1)


## The second player: this process's own host only mounts the packs; the client joins the first process.
func _walk() -> void:
	PORT = _join_port
	# Nobody looks at this window, and drawing it without a GPU leaves too few frames to walk in.
	get_viewport().disable_3d = true
	if not await _join():
		return
	var until := Time.get_ticks_msec() + 240000
	var leg := 0
	while Time.get_ticks_msec() < until and _gone[0] == "":
		_uncover()
		if leg % 4 == 0:
			_ask(WORN)
			print("  walking: pointer mode %d, %s, %s" % [Input.mouse_mode, _held(), _spots()])
		await _leg(leg)
		leg += 1


## Opens a cover that only waits for its shader warm-up: without a GPU that takes a minute, and nobody looks at this window.
func _uncover() -> void:
	var game: Object = GSRegistry.get_service(GSGameClientAvatars.SERVICE)
	var gate: Object = game.get("gate") if is_instance_valid(game) else null
	if gate != null and gate.has_method("state") and gate.call("state") == GSLoadGate.State.WARMING:
		gate.call("_open")


## What keeps this player still: the game client's loading cover or a menu.
func _held() -> String:
	var game: Object = GSRegistry.get_service(GSGameClientAvatars.SERVICE)
	if not is_instance_valid(game):
		return "no game client"
	var gate: Object = game.get("gate")
	var parts := PackedStringArray()
	for part: String in ["is_input_blocked", "is_shown", "is_menu_open", "_chat_typing", "_busy"]:
		parts.append("%s %s" % [part, game.call(part) if game.has_method(part) else "?"])
	return "cover %s, %s, holds %s, focus %s" % [gate.reasons() if gate != null else "none", ", ".join(parts), game.get("_pointer_holds"), get_window().has_focus()]


func _leg(leg: int) -> void:
	var key: Key = LEGS[leg % LEGS.size()]
	_hold(key, true)
	await _seconds(0.9)
	_hold(key, false)


func _ask(id: String) -> void:
	var sent: GSResult = _trail_link.client.request(id)
	if not sent.ok:
		print("  %s not asked for: %s" % [id, sent.error])


func _join() -> bool:
	_client_side = Node.new()
	_client_side.name = "ClientSide"
	add_child(_client_side)
	get_tree().set_multiplayer(MultiplayerAPI.create_default_interface(), _client_side.get_path())
	_trail_link = TmcTrailLink.new()
	_trail_link.name = "Trails"
	_client_side.add_child(_trail_link)
	_link = GSClientLink.new()
	_link.name = "Server"
	_link.player_name = "Walker" if _join_port > 0 else "Viewer"
	_link.transport_preference = "udp"
	_link.udp_address = "127.0.0.1:%d" % PORT
	_trail_link.attach(_link)
	_client_side.add_child(_link)
	_link.spawned.connect(func() -> void: _spawned[0] = true)
	_link.disconnected.connect(func(reason: String) -> void: _gone[0] = reason)
	var _connecting: Variant = _link.call("connect_to_server", "127.0.0.1:%d" % PORT)
	var _seated := await _until(func() -> bool: return _spawned[0] or _gone[0] != "", 60.0)
	return _check(_spawned[0], "%s is seated" % _link.player_name, _gone[0])


## Serves the images and sells the trails the way the site's catalog does.
func _stock_trails() -> bool:
	_http = HttpServer.new()
	_http.root = _trails
	add_child(_http)
	if not _check(_http.start().ok, "the image host listens"):
		return false
	var set_file: Variant = JSON.parse_string(FileAccess.get_file_as_string(_trails.path_join("trails.json")))
	var rows: Array = set_file["trails"] if set_file is Dictionary else []
	for row: Dictionary in rows:
		row["image_url"] = "%s/%s" % [_http.base_url(), row["image"]]
	var host_trails := _find(_host, "TmcTrail")
	if not _check(host_trails.size() == 1, "the host has its trails node with nothing in trail.yml"):
		return false
	return _check(host_trails[0].get("registry").set_catalog(rows) == rows.size(), "the catalog's trails are on the server", str(rows.size()))


## Two games know a player by account, and both clients here are one guest: the second would take the first one's seat.
func _key_by_session() -> void:
	for name in _server().modules.loaded_names():
		var module: GSModule = _server().modules.get_module(name)
		var bridge: Variant = module.get("bridge") if module != null else null
		if bridge is Object and "key_fn" in (bridge as Object):
			(bridge as Object).set("key_fn", Callable())


func _look() -> bool:
	_key_by_session()
	if not _stock_trails() or not await _join():
		return false
	var log_file := ProjectSettings.globalize_path("user://trail_walker_%s.log" % _game)
	var exe := OS.get_executable_path()
	var args := PackedStringArray(["--path", ProjectSettings.globalize_path("res://"),
		"--log-file", log_file, "res://examples/trail_live.tscn", "--", "--game", _game, "--walk", str(PORT)])
	if _game in WINDOWED_WALKER:
		# A display of its own: this window already holds the pointer of the one it is on.
		_walker = OS.create_process("xvfb-run", PackedStringArray(["-a", exe, "--resolution", "320x180", "--audio-driver", "Dummy"]) + args)
	else:
		_walker = OS.create_process(exe, PackedStringArray(["--headless"]) + args)
	_ask(OWN)
	var me := _client_side.multiplayer.get_unique_id()
	var leg := 0
	var peer := 0
	var until := Time.get_ticks_msec() + 240000
	while Time.get_ticks_msec() < until and peer == 0 and _gone[0] == "":
		await _leg(leg)
		leg += 1
		if leg % 6 == 0:
			_ask(OWN)
		peer = _wearer(me, false)
	if not _check(_gone[0] == "", "the viewer is still on the server", _gone[0]):
		return false
	if not _check(peer != 0, "another player's trail is drawn on this client"):
		print("  worn here: %s" % str(_trail_link.client.worn))
		for actor: int in _trail_link.client.worn:
			var f := GSGameClientAvatars.figure_of(actor)
			var e: Node = _emitter_of(f) if f != null else null
			print("  %d figure %s at %s, %s" % [actor, f, f.get("global_position") if f != null else null,
				e.describe() if e != null and e.has_method("describe") else e])
		var game: Object = GSRegistry.get_service(GSGameClientAvatars.SERVICE)
		var actions: GSGameAvatarActionClient = game.get("avatar_actions") if is_instance_valid(game) else null
		print("  this peer %d, published client %s, sessions known here %s" % [me, game, actions.userids if actions != null else {}])
		peer = _wearer(me, true)
		if peer == 0:
			await _stuck()
		if not _check(peer != 0, "this player's own trail is drawn"):
			return false
	var _image := await _until(func() -> bool: return _trail_link.registry.has_image(_trail_link.client.worn.get(peer, "")), 10.0)
	_check(_image, "with its image downloaded")
	await _picture(peer, me)
	return _failed == 0


## Why nobody has a ribbon: <game>_fail.png, and how far each figure gets while this player walks each way.
func _stuck() -> void:
	DirAccess.make_dir_recursive_absolute(_shots)
	await _save("%s_fail.png" % _game)
	for leg in LEGS.size():
		var from := _spots()
		await _leg(leg)
		var to := _spots()
		for actor: int in from:
			print("  leg %d: %d from %s to %s" % [leg, actor, from[actor], to.get(actor)])


func _spots() -> Dictionary:
	var out := {}
	for actor: int in _trail_link.client.worn:
		var figure := GSGameClientAvatars.figure_of(actor)
		if figure != null:
			out[actor] = figure.get("global_position")
	return out


## A peer whose figure has a ribbon with points on it, or 0.
func _wearer(me: int, own: bool) -> int:
	for actor: int in _trail_link.client.worn:
		if (actor == me) != own:
			continue
		var figure := GSGameClientAvatars.figure_of(actor)
		var emitter := _emitter_of(figure) if figure != null else null
		if emitter != null and emitter.point_count() >= POINTS:
			return actor
	return 0


## The ribbon on a figure, or null. Read from the meta so this runs on the gs-trail that addons.lock pins.
func _emitter_of(figure: Node) -> Node:
	var at: Variant = figure.get_meta(GSTrailClient.EMITTER_META) if figure.has_meta(GSTrailClient.EMITTER_META) else null
	return at as Node if is_instance_valid(at) and not (at as Node).is_queued_for_deletion() else null


## <game>_play.png is the player's own screen. <game>.png is the wearer from beside them, through a viewport of its own: some games
## make their camera current every frame and show their HUD again.
func _picture(peer: int, me: int) -> void:
	DirAccess.make_dir_recursive_absolute(_shots)
	await _save("%s_play.png" % _game)
	var view: Viewport = get_viewport()
	var cam: Node = null
	var best := 0
	var until := Time.get_ticks_msec() + 20000
	while Time.get_ticks_msec() < until:
		await RenderingServer.frame_post_draw
		var figure := GSGameClientAvatars.figure_of(peer)
		var emitter := _emitter_of(figure) if figure != null else null
		if emitter == null or not figure.is_inside_tree():
			continue
		if cam == null:
			if figure is Node3D:
				view = _side_view(figure as Node3D)
				emitter.get("config").set("cull_distance", 0.0)
			cam = Camera2D.new() if figure is Node2D else Camera3D.new()
			view.add_child(cam)
			if peer == me:
				_hold(KEY_W, true)
		if figure is Node2D:
			(cam as Camera2D).global_position = (figure as Node2D).global_position
			(cam as Camera2D).make_current()
			_clear = true
		else:
			var at := (figure as Node3D).global_position
			(cam as Camera3D).look_at_from_position(_clear_view(figure, at), at + Vector3.UP * 0.8)
			(cam as Camera3D).make_current()
		var points: int = emitter.point_count()
		if points > best and (_clear or best == 0):
			await _save("%s.png" % _game, view)
			# A respawn during the frame empties the ribbon: that picture does not count.
			if is_instance_valid(emitter) and emitter.point_count() >= points:
				best = points
	_check(best >= POINTS, "the trail is in front of the camera", "%d points" % best)


func _side_view(figure: Node3D) -> SubViewport:
	var view := SubViewport.new()
	view.size = get_viewport().get_visible_rect().size
	view.world_3d = figure.get_world_3d()
	view.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_child(view)
	return view


## The first of four corners round the wearer with nothing in between; the first corner when all are blocked.
func _clear_view(figure: Node3D, at: Vector3) -> Vector3:
	var space := figure.get_world_3d().direct_space_state
	for corner: Vector3 in CORNERS:
		_clear = true
		for height: float in [0.7, 1.9]:
			var ray := PhysicsRayQueryParameters3D.create(at + corner, at + Vector3.UP * height + corner.normalized() * 0.8)
			ray.hit_from_inside = true
			_clear = _clear and space.intersect_ray(ray).is_empty()
		if _clear:
			return at + corner
	return at + CORNERS[0]


func _save(file: String, view: Viewport = get_viewport()) -> void:
	await RenderingServer.frame_post_draw
	var _saved := view.get_texture().get_image().save_png(_shots.path_join(file))

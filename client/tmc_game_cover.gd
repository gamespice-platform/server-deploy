class_name TmcGameCover
extends Node

## Keeps the shell's loading screen over a game until it is ready to be seen, then draws its
## materials once under it so their shaders compile there and not in the middle of play. Three kinds
## of game, best first: [b]1. A game with a [GSLoadGate][/b] (GameSpice Core).

const CHANNEL := "tmc.game_cover"

## The metadata a [GSLoadGate] looks for on an ancestor; spelled out so this file does not
## depend on the gate's class being present (GameSpice Core's own constant is the same string,
## and the suite checks they agree).
const HOST_META := &"gs_load_gate_host"
## The metadata a gate puts on its parent.
const GATE_META := &"gs_load_gate"

## Physics frames a game with no gate and no contract runs, after its camera appears, before
## it is shown: enough for a body spawned in the air to land and a level built that frame to
## have its collision.
const FALLBACK_SETTLE_FRAMES := 10
## The most a game with no gate is covered for, camera or not.
const FALLBACK_MAX_SEC := 5.0
## Seconds a game on the root contract has, after it is on screen, to say it is ready.
## A game's load gate opened (the first time for each).
signal gate_opened

var warm_wait_sec: float = 20.0

## Seconds the material warm-up may hold the screen, with a warning past it; 0 is no limit. Past it the screen lifts and the warm-up keeps drawing the rest in play, one budgeted round a frame, so nothing is skipped. Checked between frames, so it holds only because [member draw_budget_msec] keeps every frame short. Project setting [code]tmc/cover/draw_max_sec[/code] overrides it.
var draw_max_sec: float = float(ProjectSettings.get_setting("tmc/cover/draw_max_sec", 6.0))

## [member draw_max_sec] while the world is hidden ([member hide_world]); 0 is no limit. Lifting then shows the whole world
## for the first time, so every material the warm-up had not reached compiled in that one frame: 2.9 s (ZZ, 19 programs)
## and 4.0 s (hide-n-seek, 37) on the laptop's 1660 Ti, past the 6 s limit. Waiting longer under the cover costs less.
## Project setting [code]tmc/cover/hidden_draw_max_sec[/code] overrides it.
var hidden_draw_max_sec: float = float(ProjectSettings.get_setting("tmc/cover/hidden_draw_max_sec", 30.0))
## Seconds a hosted gate waits beyond [member hidden_draw_max_sec] (the reveal, a slow last frame).
const HOST_WAIT_SLACK_SEC := 5.0

## Milliseconds each round of the warm-up may cost its frame ([member GSRenderWarmup.budget_msec]); 0 puts every item up at once. Unbudgeted, PLAYLOT's 184 items went up in one round: one frame of serial shader compiles some 12 s long, which no time-out between frames could cut and during which the screen did not move. Project setting [code]tmc/cover/draw_budget_msec[/code] overrides it.
var draw_budget_msec: float = float(ProjectSettings.get_setting("tmc/cover/draw_budget_msec", 50.0))

## Keeps the game's 3D off ([member Viewport.disable_3d]) while this cover holds the screen, and draws the material
## warm-up on a hidden stage that sees only its own layer ([method GSRenderWarmup.put_offstage]). The world drawn
## behind the cover compiled every shader in its first frame: one 6-7 s frame on the web in ZZ, hide-n-seek and
## prop-hunt, no matter how the warm-up was budgeted. The 3D comes back when the cover goes down. Needs GameSpice Core
## API 59; an older one keeps the world drawn. Project setting [code]tmc/cover/hide_world[/code] (default: web only).
var hide_world: bool = bool(ProjectSettings.get_setting("tmc/cover/hide_world", OS.has_feature("web")))

## Frames the world is drawn under the cover, once the hidden warm-up has finished, before the cover lifts
## ([member hide_world]); 0 keeps it hidden until the lift. The warm-up compiles each material once, but the world draws
## some in variants it cannot know (lit by other lights, instanced, an extra light pass): those compiled in the frame
## the cover lifted, 27-34 programs and 2.3-3.5 s on the web (ZZ, hide-n-seek, prop-hunt). Drawn here they cost the
## loading screen a long frame instead of play. Project setting [code]tmc/cover/reveal_frames[/code].
var reveal_frames: int = int(ProjectSettings.get_setting("tmc/cover/reveal_frames", 2))

## Render layer the hidden warm-up draws on ([member hide_world]). Project setting [code]tmc/cover/warm_layer[/code].
var warm_layer: int = int(ProjectSettings.get_setting("tmc/cover/warm_layer", 20))

var loading: TmcLoadingScreen = null
var game_root: Node = null

## gate instance id -> gate
var _gates: Dictionary = {}
## gate instance id -> true while this side is drawing its materials
var _warming: Dictionary = {}
## game instance id -> {"game": Node, "since": msec, "settled": frames}
var _fallback: Dictionary = {}
## True from [method hold_for_game] until [method watch] has seen the game.
var _pending := false
## True while [member hide_world] has the viewport's 3D off.
var _hid_world := false
## Whether GSRenderWarmup has put_offstage: -1 not asked yet.
var _offstage_ok := -1


## Claims the covering job for every gate that enters [param root].
func claim(root: Node) -> void:
	game_root = root
	root.set_meta(HOST_META, self)


## Raises the screen for a game and, with [member hide_world], turns the world's 3D off until it goes down.
func _begin_warm() -> void:
	loading.begin(TmcLoadingScreen.REASON_WARM, "", "", true)
	if not hide_world or not loading.is_showing() or not _can_offstage() or not is_inside_tree():
		return
	var vp := get_viewport()
	if vp.disable_3d:
		return
	vp.disable_3d = true
	_hid_world = true
	if not loading.cover_changed.is_connected(_on_cover_changed):
		loading.cover_changed.connect(_on_cover_changed)


func _on_cover_changed(up: bool) -> void:
	if up or not _hid_world:
		return
	_hid_world = false
	if is_inside_tree():
		get_viewport().disable_3d = false


## True when the pinned GameSpice Core can warm up off stage (API 59).
func _can_offstage() -> bool:
	if _offstage_ok < 0:
		var probe := GSRenderWarmup.new()
		_offstage_ok = 1 if probe.has_method(&"put_offstage") else 0
		probe.free()
	return _offstage_ok == 1


## Keeps the screen up across the gap between signon (the shell ends its own reasons) and the game being on screen to watch: a built-in game is loaded after the spawn, seconds later, and without this the screen went down in between and came back when [method watch] found the game (the late loading screen, a 4 s gap). [method watch] takes over; [method release_hold] ends it when no game will come.
func hold_for_game() -> void:
	if loading == null or _pending:
		return
	_pending = true
	_begin_warm()
	get_tree().create_timer(warm_wait_sec).timeout.connect(func() -> void:
		if _pending:
			GSLog.warn(CHANNEL, "no game came on screen in time; dropping the screen", {"seconds": warm_wait_sec})
			release_hold())


## Ends the screen [method hold_for_game] raised, when no game came (a failed load).
func release_hold() -> void:
	if not _pending:
		return
	_pending = false
	if not _needs_screen():
		loading.end(TmcLoadingScreen.REASON_WARM)


## Starts covering every game under [member game_root] not seen before. Called once a game
## is on screen.
func watch() -> void:
	if game_root == null:
		return
	var was_pending := _pending
	_pending = false
	for game in game_root.get_children():
		if game.has_meta(&"tmc_warm_watched"):
			continue
		game.set_meta(&"tmc_warm_watched", true)
		var gate := _gate_in(game)
		if gate != null:
			_watch_gate(gate)
		elif game.has_signal(&"ready_to_show"):
			_watch_contract(game)
		else:
			_watch_fallback(game)
	# The held screen ends unless a watch still needs it (a game already open, or watched earlier, has nothing to wait for).
	if was_pending and not _needs_screen():
		loading.end(TmcLoadingScreen.REASON_WARM)


## True while a watched game still waits on the screen: a closed gate, a draw, a fallback wait, a contract game not yet shown.
func _needs_screen() -> bool:
	if not _fallback.is_empty() or not _warming.is_empty():
		return true
	for id: int in _gates:
		var g: Object = _gates[id]
		if is_instance_valid(g) and not bool(g.call(&"is_open")):
			return true
	if game_root != null:
		for game in game_root.get_children():
			if game.has_signal(&"ready_to_show") and not _gate_in(game) and not game.has_meta(&"tmc_warmed"):
				return true
	return false


## What [method watch] chose for each game: "gate", "contract", "fallback" or "".
func mode_of(game: Node) -> String:
	if _gate_in(game) != null:
		return "gate"
	if _fallback.has(game.get_instance_id()):
		return "fallback"
	if game.has_meta(&"tmc_warm_watched") and game.has_signal(&"ready_to_show"):
		return "contract"
	return ""



## Called by a [GSLoadGate] entering the tree under [method claim]'s root.
func adopt_load_gate(gate: Object) -> void:
	var id := gate.get_instance_id()
	if _gates.has(id):
		return
	_gates[id] = gate
	_give_host_time(gate)
	gate.connect(&"closed", _on_gate_closed.bind(gate))
	gate.connect(&"ready_to_show", _on_gate_ready.bind(gate))
	gate.connect(&"progress_changed", _on_gate_progress)
	gate.connect(&"opened", _on_gate_opened.bind(gate))
	if gate is Node:
		(gate as Node).tree_exited.connect(_on_gate_gone.bind(id), CONNECT_ONE_SHOT)
	# A gate made after the game was already on the fallback takes over from it.
	for gid: int in _fallback.keys():
		var game: Node = (_fallback[gid] as Dictionary)["game"]
		if is_instance_valid(game) and gate is Node and game.is_ancestor_of(gate as Node):
			_fallback.erase(gid)
			_watch_gate(gate)


## A gate opens on its own [code]host_wait_sec[/code] (gs-core default 10 s) after it is ready;
## a cold web warm-up with the world hidden may take up to [member hidden_draw_max_sec], so a
## gate that would give up sooner gets that long, plus the reveal frames, before it does.
func _give_host_time(gate: Object) -> void:
	var wait: Variant = gate.get(&"host_wait_sec")
	var need := hidden_draw_max_sec + HOST_WAIT_SLACK_SEC
	if wait is float and float(wait) < need:
		gate.set(&"host_wait_sec", need)


func _gate_in(game: Node) -> Object:
	for id: int in _gates:
		var g: Object = _gates[id]
		if is_instance_valid(g) and g is Node and (game == g or game.is_ancestor_of(g as Node)):
			return g
	# A gate made before the shell claimed the root (an older order, a test).
	if game.has_meta(GATE_META):
		var g: Variant = game.get_meta(GATE_META)
		if g is Object and is_instance_valid(g) and (g as Object).has_method(&"hosted_by"):
			(g as Object).call(&"hosted_by", self)
			_give_host_time(g as Object)
			return g
	return null


func _watch_gate(gate: Object) -> void:
	if bool(gate.call(&"is_open")):
		return
	_begin_warm()
	loading.set_progress(float(gate.call(&"progress")), str(gate.call(&"status_text")))
	# Already past its holds: the ready_to_show went before anyone listened.
	if int(gate.call(&"state")) == 1:
		_on_gate_ready(gate)


func _on_gate_closed(gate: Object) -> void:
	_begin_warm()
	if is_instance_valid(gate):
		loading.set_progress(float(gate.call(&"progress")), str(gate.call(&"status_text")))


func _on_gate_progress(fraction: float, text: String) -> void:
	if loading.is_showing():
		loading.set_progress(fraction, text)


func _on_gate_ready(gate: Object) -> void:
	var id := gate.get_instance_id()
	if _warming.has(id):
		return
	_warming[id] = true
	_begin_warm()
	var game: Variant = gate.get(&"game_root")
	var items: Array = []
	# A gate with warm_game_root off warms only its warm_items(); null is a gate from before it.
	if game is Node and is_instance_valid(game) and gate.get(&"warm_game_root") != false:
		items = GSRenderWarmup.collect(game)
	var extra: Variant = gate.call(&"warm_items")
	if extra is Array:
		items.append_array(extra)
	# Lights that appear in play (a muzzle flash, a flashlight) pick other programs: the gate names their passes.
	var lights: Variant = gate.call(&"warm_light_passes") if gate.has_method(&"warm_light_passes") else 0
	await _draw_once(items, int(lights), _game_draw_max(game, gate))
	_warming.erase(id)
	if not is_instance_valid(gate):
		loading.end(TmcLoadingScreen.REASON_WARM)
		return
	# Held again while the materials were drawn: the next ready_to_show comes, and the
	# screen stays up until then.
	if int(gate.call(&"state")) != 1:
		return
	loading.end(TmcLoadingScreen.REASON_WARM)
	gate.call(&"host_finished")


## The gate opens on its own after its host time-out; the screen must not outlive that.
func _on_gate_opened(gate: Object) -> void:
	_warming.erase(gate.get_instance_id())
	gate_opened.emit()
	if loading.is_showing():
		GSLog.warn(CHANNEL, "the gate opened while the screen was still up; dropping it", {
			"step": "warm-up", "status": str(gate.call(&"status_text"))})
		loading.end(TmcLoadingScreen.REASON_WARM)


func _on_gate_gone(id: int) -> void:
	_gates.erase(id)
	_warming.erase(id)
	if _gates.is_empty() and _fallback.is_empty():
		loading.end(TmcLoadingScreen.REASON_WARM)



func _watch_contract(game: Node) -> void:
	game.connect(&"ready_to_show", _on_contract_ready.bind(game))
	var ready := game.has_method(&"is_ready_to_show") and bool(game.call(&"is_ready_to_show"))
	if ready:
		_warm_up(game, true)
	else:
		_begin_warm()
		# A game that never says so must not leave the player behind a picture. The
		# loading screen's own staleness check is 90 s; this is the game's budget.
		get_tree().create_timer(warm_wait_sec).timeout.connect(_contract_wait_over.bind(game))


func _contract_wait_over(game: Node) -> void:
	if is_instance_valid(game) and not game.has_meta(&"tmc_warmed"):
		GSLog.warn(CHANNEL, "the game did not say it was ready to show in time; showing it", {"seconds": warm_wait_sec})
		loading.end(TmcLoadingScreen.REASON_WARM)


## Each later ready_to_show (a map change) warms again without the cover: the content
## screen has usually just lifted, and a second screen over a two-frame warm-up would be a
## flash.
func _on_contract_ready(game: Node) -> void:
	_warm_up(game, not game.has_meta(&"tmc_warmed"))



func _watch_fallback(game: Node) -> void:
	_fallback[game.get_instance_id()] = {"game": game, "since": Time.get_ticks_msec(), "settled": 0}
	_begin_warm()


func _physics_process(_delta: float) -> void:
	for gid: int in _fallback.keys():
		var entry: Dictionary = _fallback[gid]
		# A Variant: a freed game assigned to a typed `Node` is a script error, and a freed game
		# is exactly the case this test exists for (a solo game replaced by another).
		var game: Variant = entry["game"]
		if not is_instance_valid(game):
			_fallback.erase(gid)
			if _fallback.is_empty() and _gates.is_empty():
				loading.end(TmcLoadingScreen.REASON_WARM)
			continue
		if has_camera_in(game):
			entry["settled"] = int(entry["settled"]) + 1
		var waited := Time.get_ticks_msec() - int(entry["since"])
		if int(entry["settled"]) >= FALLBACK_SETTLE_FRAMES or waited > int(FALLBACK_MAX_SEC * 1000.0):
			_fallback.erase(gid)
			GSLog.debug(CHANNEL, "a game with no load gate is shown", {
				"ms": waited, "camera": int(entry["settled"]) > 0})
			# Deferred: a one-shot warm-up, not per-frame work (it draws and awaits frames of its own).
			_warm_up.call_deferred(game, true)


## True when the viewport's current camera (3D, else 2D) is inside [param game].
func has_camera_in(game: Node) -> bool:
	if not is_inside_tree():
		return false
	var vp := get_viewport()
	var c3 := vp.get_camera_3d()
	if c3 != null and game.is_ancestor_of(c3):
		return true
	var c2 := vp.get_camera_2d()
	return c2 != null and game.is_ancestor_of(c2)



func _warm_up(game: Node, covered: bool) -> void:
	if not is_instance_valid(game):
		loading.end(TmcLoadingScreen.REASON_WARM)
		return
	game.set_meta(&"tmc_warmed", true)
	if covered:
		_begin_warm()
	var items := GSRenderWarmup.collect(game)
	if game.has_method(&"warm_up_items"):
		var extra: Variant = game.call(&"warm_up_items")
		if extra is Array:
			items.append_array(extra)
	await _draw_once(items, 0, _game_draw_max(game, null))
	loading.end(TmcLoadingScreen.REASON_WARM)


## The game's own cap on the warm-up under the cover, in seconds: a `warm_draw_max_sec` property on its gate or its root
## (0 is no limit), or -1 when it names none and [member draw_max_sec] applies. A game whose heavy materials need more than the
## shell's default says so itself, since [member draw_max_sec] is read from the shell's project settings.
static func _game_draw_max(game: Variant, gate: Variant) -> float:
	for holder: Variant in [gate, game]:
		if holder is Object and is_instance_valid(holder):
			var value: Variant = (holder as Object).get(&"warm_draw_max_sec")
			if value is float or value is int:
				return float(value)
	return -1.0


## Draws [param items] once in front of the current 3D camera, then once more under each pass of [param lights]
## ([member GSRenderWarmup.light_passes], gs-core 62; an older one has none); returns at once without a camera.
func _draw_once(items: Array, lights: int = 0, max_sec: float = -1.0) -> void:
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam == null:
		return
	var warm := GSRenderWarmup.new()
	warm.name = "Warmup"
	# The camera is often under a body a load gate froze; a disabled warm-up never ends.
	warm.process_mode = Node.PROCESS_MODE_ALWAYS
	warm.budget_msec = maxf(draw_budget_msec, 0.0)
	if lights != 0:
		warm.set(&"light_passes", lights)
	warm.add_items(items)
	var count := warm.item_count()
	# The world is hidden ([member hide_world]): draw on a stage of its own that sees only the warm-up's layer.
	if _hid_world and get_viewport().disable_3d:
		warm.call(&"put_offstage", get_viewport(), warm_layer)
	# Items offered against items drawn: GSRenderWarmup drops those whose pipeline another already compiles.
	var offered := items.size()
	var started := Time.get_ticks_msec()
	if not warm.is_inside_tree():
		cam.add_child(warm)
	warm.start()
	# A Dictionary: a lambda captures a bool by value. The warm-up's own account is read before it frees itself.
	var state := {"done": false, "deferred": false, "placed": 0, "seen": {}}
	warm.finished.connect(func(placed: int) -> void:
		state["done"] = true
		state["placed"] = placed
		state["seen"] = warm.describe()
		if bool(state["deferred"]):
			GSLog.info(CHANNEL, "the deferred material warm-up finished in play", _warm_fields(state["seen"], {"items": count, "placed": placed, "ms": Time.get_ticks_msec() - started})))
	var limit_sec := hidden_draw_max_sec if _hid_world else draw_max_sec
	if max_sec >= 0.0 and not _hid_world:
		limit_sec = max_sec
	var limit_msec := int(limit_sec * 1000.0)
	var frames := 0
	var longest_usec := 0
	var last_usec := Time.get_ticks_usec()
	while not bool(state["done"]) and is_instance_valid(warm) and (limit_msec <= 0 or Time.get_ticks_msec() - started < limit_msec):
		await get_tree().process_frame
		var now := Time.get_ticks_usec()
		longest_usec = maxi(longest_usec, now - last_usec)
		last_usec = now
		frames += 1
	var took := {"items": count, "ms": Time.get_ticks_msec() - started, "frames": frames,
		"longest_frame_ms": roundi(longest_usec / 1000.0), "budget_msec": draw_budget_msec, "offered": offered}
	if not bool(state["done"]):
		# Not cut: the warm-up keeps drawing its rounds in play, each held to the budget, so what it has not reached
		# yet compiles a round at a time instead of on first use in a fight. It logs again when it ends (or, freed
		# with its camera first, GSRenderWarmup warns with what it never drew).
		took = _warm_fields(warm.describe() if is_instance_valid(warm) else {}, took)
		took["seconds"] = limit_sec
		took["step"] = "warm-up"
		if is_instance_valid(warm):
			state["deferred"] = true
			# In play a frame matters more than the finish: hold every dear item seen, so cheap rounds never grow
			# back onto a compile (decay 0.5 let one 32-item round take 2.7 s on staging02). Checked with `in`:
			# a pinned GameSpice Core from before dear_decay lacks it.
			if &"dear_decay" in warm:
				warm.set(&"dear_decay", 1.0)
			GSLog.warn(CHANNEL, "the material warm-up did not finish under the loading screen; lifting it and drawing the rest in play", took)
		else:
			GSLog.warn(CHANNEL, "the material warm-up was freed before it finished; what it did not reach compiles on first use", took)
		return
	took = _warm_fields(state["seen"], took)
	took["placed"] = state["placed"]
	GSLog.info(CHANNEL, "drew the game's materials once under the loading screen", took)
	await _reveal_under_cover()


## Shows the hidden world for [member reveal_frames] drawn frames while the cover still holds the screen, so what the
## warm-up could not reach compiles here and not in the first frame of play.
func _reveal_under_cover() -> void:
	if reveal_frames <= 0 or not _hid_world or not is_inside_tree() or not loading.is_showing():
		return
	var vp := get_viewport()
	if not vp.disable_3d:
		return
	_hid_world = false
	vp.disable_3d = false
	var started := Time.get_ticks_msec()
	var longest_usec := 0
	var last_usec := Time.get_ticks_usec()
	# Process frames, not frame_post_draw (a headless run draws nothing and never sends it): one more than the frames
	# wanted, so that many draws fall between the first and the last.
	for i in reveal_frames + 1:
		await get_tree().process_frame
		var now := Time.get_ticks_usec()
		longest_usec = maxi(longest_usec, now - last_usec)
		last_usec = now
	GSLog.info(CHANNEL, "drew the world under the loading screen before lifting it", {"frames": reveal_frames,
		"ms": Time.get_ticks_msec() - started, "longest_frame_ms": roundi(longest_usec / 1000.0)})


func describe() -> Dictionary:
	return {"gates": _gates.size(), "warming": _warming.size(), "fallback": _fallback.size()}


## [param into] plus the warm-up's own account of its rounds from [param seen] (a [method GSRenderWarmup.describe]).
static func _warm_fields(seen: Dictionary, into: Dictionary) -> Dictionary:
	for key: String in ["deduped", "rounds", "placed", "left", "longest_round_ms", "longest_round_items", "over_budget_rounds"]:
		if seen.has(key):
			into[key] = seen[key]
	return into

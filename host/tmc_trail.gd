class_name TmcTrail
extends Node

## GameSpice Trail on the server, when the addon is linked, unless `trail.yml` turns it off: the site's trail catalog, who wears what, checked against the site's purchases, carried on a GameSpice Server envelope kind so no game's netcode changes. Never fatal.
## The addon is reached through the global class list, as [TmcRadio] does, so this project parses without it.

const CHANNEL := "tmc.trail"
const SERVICE := &"gs_trail_relay"
const CLASSES := ["GSTrailRegistry", "GSTrailStore", "GSTrailEquip", "GSTrailRelay", "GSTrailEnvelope", "GSTrailConfig", "GSTrailClient", "GSTrailBackendHttp"]

## Every key `trail.yml` accepts, with its type; anything else is reported as unknown.
const KEYS := {
	"trail_enabled": TYPE_BOOL, "trail_pack": TYPE_STRING, "trail_store_dir": TYPE_STRING,
	"trail_site_url": TYPE_STRING, "trail_api_key_file": TYPE_STRING,
	"trail_entitlements_path": TYPE_STRING, "trail_equip_cooldown": TYPE_FLOAT,
	"trail_catalog_refresh": TYPE_FLOAT,
}
## Seconds between reads of the site's catalog when trail.yml names none.
const CATALOG_REFRESH := 300.0
## An unknown trail id asks the site for its catalog again at most this often, whoever asks.
const CATALOG_MIN_MS := 10000

signal _catalog_read

var registry: RefCounted = null
var relay: RefCounted = null
var backend: RefCounted = null
## The pack advertised as `sv_trail_pack`, "" for none.
var pack := ""

var _server: GSServer = null
var _cfg: Dictionary = {}
var _sessions: Dictionary = {}
## peer id -> {ids: PackedStringArray, at: msec}
var _owned: Dictionary = {}
var _catalog_at := -CATALOG_MIN_MS
var _reading := false


static func script_named(class_name_: String) -> Script:
	return TmcRadio.script_named(class_name_)


static func available() -> bool:
	for c in CLASSES:
		if script_named(c) == null:
			return false
	return true


## `trail.yml` into [member TmcConfig.trail]; unknown keys are reported, not fatal.
static func apply_config(config: TmcConfig, tree: Dictionary) -> GSResult:
	config.trail = {}
	for key in tree.keys():
		var name := String(key)
		if not KEYS.has(name):
			config.unknown.append("trail.yml: %s" % name)
			continue
		config.trail[name] = tree[key]
	return GSResult.success(null)


## [param site] is the enrolled server's site credential, used when trail.yml names no site of its own; null without one.
static func install(host: Node, p_server: GSServer, config: TmcConfig, data_dir: String, site: GSAuthConfig = null) -> TmcTrail:
	var cfg: Dictionary = config.trail
	if not TmcConfig._truthy(cfg.get("trail_enabled", true)):
		return null
	if not available():
		GSLog.info(CHANNEL, "no trails: gs-trail is not in this build; add `- repo: gs-trail` to cfg/content/addons.yml and run setup", {})
		return null
	var node := TmcTrail.new()
	node.name = "Trails"
	node._server = p_server
	host.add_child(node)
	var started := node.start(cfg, data_dir, site)
	if not started.ok:
		GSLog.error(CHANNEL, "trails did not start", {"why": str(started.error)})
		host.remove_child(node)
		node.free()
		return null
	GSLog.info(CHANNEL, "trails are on", node.describe())
	return node


## Loads the trail set, builds the relay on the server's envelope, advertises the pack.
func start(cfg: Dictionary, data_dir: String, site: GSAuthConfig = null) -> GSResult:
	_cfg = cfg
	registry = script_named("GSTrailRegistry").new()
	registry.config.equip_cooldown = float(cfg.get("trail_equip_cooldown", registry.config.equip_cooldown))
	var dir := str(cfg.get("trail_store_dir", ""))
	dir = dir if not dir.is_empty() else data_dir.path_join("trails")
	if DirAccess.dir_exists_absolute(dir):
		var loaded: GSResult = script_named("GSTrailStore").new(registry).load_dir(dir)
		if not loaded.ok:
			return loaded.wrap("loading trails from " + dir)
	_make_backend(site)
	var equip: RefCounted = script_named("GSTrailEquip").new(registry)
	relay = script_named("GSTrailRelay").create(equip, _groups, _entitlements)
	if _server == null:
		return GSResult.success(self)
	var served: GSResult = script_named("GSTrailEnvelope").serve(_server, relay, _refresh)
	if not served.ok:
		return served
	_server.client_spawned.connect(_on_spawned)
	_server.client_disconnected.connect(_on_left)
	GSRegistry.register(SERVICE, relay)
	pack = str(cfg.get("trail_pack", "")).strip_edges()
	return _advertise()


## The site this server enrolled with, unless trail.yml names another one or a backend is already there.
func use_site(site: GSAuthConfig) -> void:
	if backend == null:
		_make_backend(site)


func _make_backend(site: GSAuthConfig) -> void:
	var url := str(_cfg.get("trail_site_url", "")).strip_edges()
	var key := ""
	if url.is_empty():
		if site == null or site.integration_token.is_empty():
			return
		url = site.backbone_url
		key = site.integration_token
	else:
		var key_file := str(_cfg.get("trail_api_key_file", ""))
		if FileAccess.file_exists(key_file):
			key = FileAccess.get_file_as_string(key_file).strip_edges()
		if key.is_empty():
			GSLog.warn(CHANNEL, "no trail API key; only free and group trails can be worn", {"file": key_file})
			return
	backend = script_named("GSTrailBackendHttp").call(&"make", self, url)
	backend.api_key = key
	var path := str(_cfg.get("trail_entitlements_path", ""))
	if not path.is_empty():
		backend.entitlements_path = path
	var every := float(_cfg.get("trail_catalog_refresh", CATALOG_REFRESH))
	if every > 0.0:
		var timer := Timer.new()
		timer.name = "CatalogRefresh"
		timer.wait_time = maxf(every, CATALOG_MIN_MS / 1000.0)
		timer.autostart = true
		timer.timeout.connect(_read_catalog)
		add_child(timer)
	_read_catalog.call_deferred()


## Takes the site's catalog into [member registry], so every trail sold there can be worn here; the server holds no image, a client downloads the ones it sees. One read at a time: a second caller waits for the first.
func _read_catalog() -> void:
	if backend == null or not registry.has_method(&"set_catalog"):
		return
	if _reading:
		await _catalog_read
		return
	_reading = true
	_catalog_at = Time.get_ticks_msec()
	var res: GSResult = await backend.server_catalog()
	_reading = false
	if res.ok:
		var held: int = registry.set_catalog(res.value["trails"])
		GSLog.debug(CHANNEL, "trail catalog read", {"trails": held})
		for peer: int in relay.peers():
			var _dropped: bool = relay.revalidate(peer)
	else:
		GSLog.warn(CHANNEL, "trail catalog unavailable", {"why": str(res.error)})
	_catalog_read.emit()


## Reads the catalog again when [param id] is not in it: a trail put on sale a moment ago.
func _know(id: String) -> void:
	if id.is_empty() or registry.get_def(id) != null:
		return
	if _reading or Time.get_ticks_msec() - _catalog_at >= CATALOG_MIN_MS:
		await _read_catalog()


func _advertise() -> GSResult:
	if pack.is_empty() or _server.console == null:
		return GSResult.success(self)
	var tc: Object = script_named("GSTrailConfig").new()
	tc.pack = pack
	var res: GSResult = script_named("GSTrailClient").advertise(_server.console, tc)
	return GSResult.success(self) if res.ok else res


func _on_spawned(session: GSClientSession) -> void:
	_sessions[session.peer_id] = session
	relay.add_peer(session.peer_id)
	_wear_chosen(session)


## Puts on the trail the player chose on the site, when this server's set has it.
func _wear_chosen(session: GSClientSession) -> void:
	var peer := session.peer_id
	await _refresh(peer, "")
	var id := str((_owned.get(peer, {}) as Dictionary).get("equipped", ""))
	await _know(id)
	if id.is_empty() or _sessions.get(peer) != session or not String(relay.equip.worn(peer)).is_empty():
		return
	if relay.allows(peer, id):
		relay.receive(peer, id)
	else:
		GSLog.debug(CHANNEL, "the chosen trail is not in this server's set", {"peer": peer, "id": id})


func _on_left(session: GSClientSession, _reason: String) -> void:
	_sessions.erase(session.peer_id)
	_owned.erase(session.peer_id)
	relay.remove_peer(session.peer_id)


func _groups(peer: int) -> PackedStringArray:
	var s: GSClientSession = _sessions.get(peer)
	return s.groups if s != null else PackedStringArray()


func _entitlements(peer: int) -> PackedStringArray:
	return (_owned.get(peer, {}) as Dictionary).get("ids", PackedStringArray())


## The key the site knows a signed-in player by (the session uid is `tmc:<key>`); "" for a guest.
static func player_key(session: GSClientSession) -> String:
	var uid := session.uid() if session != null else ""
	return uid.trim_prefix("tmc:") if uid.begins_with("tmc:") else ""


## Before a refusal: asks the site for a trail this server does not know and what [param peer] owns, at most every 2 s, so a trail bought a moment ago can be worn.
func _refresh(peer: int, id: String) -> void:
	await _know(id)
	var s: GSClientSession = _sessions.get(peer)
	var player := player_key(s)
	if backend == null or player.is_empty():
		return
	var row: Dictionary = _owned.get(peer, {})
	if not row.is_empty() and Time.get_ticks_msec() - int(row["at"]) < 2000:
		return
	var res: GSResult = await backend.entitlements(player)
	if _sessions.get(peer) != s:
		return
	if res.ok:
		_owned[peer] = {"ids": res.value["ids"], "equipped": res.value["equipped"], "at": Time.get_ticks_msec()}
	else:
		GSLog.warn(CHANNEL, "entitlements unavailable", {"peer": peer, "why": str(res.error)})


func describe() -> Dictionary:
	return {"trails": registry.count() if registry != null else 0, "pack": pack, "store": backend != null, "players": _sessions.size()}

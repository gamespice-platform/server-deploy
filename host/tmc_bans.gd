class_name TmcBans
extends Node

## The running game's bans and mutes shared with the site: what the site issued is enforced here, and
## what a moderator issues here reaches the site.
##
## Every game builds its own [GSModerationManager] over a local file. This puts the site's list over
## that file ([GSPunishmentStoreLayered]) for whichever game is running, so no game carries the code
## and an unreachable site leaves the local list in force. Needs the enrolled server's credential;
## without one, or in a build without the layered store, it does nothing.

const CHANNEL := "tmc.bans"
const SERVICE := &"gs_moderation"
const PATH := "moderation"
const NODE := ^"SiteBans"
## The session uid is `tmc:<scoped key>`; the site writes the same key as `backbone:<scoped key>`.
const LOCAL_SUBJECT := "uid:tmc:"
const SITE_SUBJECT := "uid:backbone:"
## The site lists a player's penalties once this server has a key for them, which signing in creates,
## so a join is followed by a read. Joins close together share one.
const JOIN_DELAY := 2.0
const REFRESH_SECONDS := 60.0

## Reads finished, for tests.
var refreshes := 0

var _server: GSServer = null
var _config: GSAuthConfig = null
var _manager: Object = null
var _http: GSHttp = null
var _join_timer: Timer = null
var _busy := false


static func available() -> bool:
	return TmcRadio.script_named("GSPunishmentStoreLayered") != null \
		and TmcRadio.script_named("GSPunishmentStoreRest") != null


## Null without a site credential or without the store. [param config] is the backbone client's.
static func install(host: Node, p_server: GSServer, config: GSAuthConfig) -> TmcBans:
	if config == null or config.integration_token == "" or config.backbone_url == "":
		return null
	if not available():
		GSLog.debug(CHANNEL, "this build has no layered punishment store; bans stay local", {})
		return null
	var node := TmcBans.new()
	node.name = String(NODE)
	node._server = p_server
	node._config = config
	host.add_child(node)
	return node


static func to_site(subject: String) -> String:
	return SITE_SUBJECT + subject.trim_prefix(LOCAL_SUBJECT) if subject.begins_with(LOCAL_SUBJECT) else ""


static func to_local(subject: String) -> String:
	return LOCAL_SUBJECT + subject.trim_prefix(SITE_SUBJECT) if subject.begins_with(SITE_SUBJECT) else subject


func _ready() -> void:
	_http = GSHttp.new()
	_http.name = "SiteBansHttp"
	add_child(_http)

	_join_timer = _timer(JOIN_DELAY, true)
	var every := _timer(REFRESH_SECONDS, false)
	every.start()

	if _server != null:
		_server.client_spawned.connect(_on_spawned)
	GSRegistry.signals().service_registered.connect(_on_service_registered)
	watch(GSRegistry.get_service(SERVICE))


func _exit_tree() -> void:
	var bus := GSRegistry.signals()
	if bus.service_registered.is_connected(_on_service_registered):
		bus.service_registered.disconnect(_on_service_registered)


func _timer(seconds: float, once: bool) -> Timer:
	var timer := Timer.new()
	timer.wait_time = seconds
	timer.one_shot = once
	timer.timeout.connect(refresh)
	add_child(timer)
	return timer


func _on_service_registered(service: StringName, instance: Object) -> void:
	if service == SERVICE:
		watch(instance)


func _on_spawned(session: GSClientSession) -> void:
	if session != null and session.uid() != "" and _join_timer.is_stopped():
		_join_timer.start()


## Puts the site's list over [param manager]'s own store, once. A manager an operator already pointed
## at a shared list is left alone.
func watch(manager: Object) -> void:
	_manager = null
	# A read the last game's manager was freed in the middle of never comes back.
	_busy = false
	if manager == null or not (&"store" in manager) or not manager.has_method(&"load_all"):
		return
	var own: Object = manager.get(&"store")
	if own == null or not own.has_method(&"store_name"):
		return
	var kind := str(own.call(&"store_name"))
	if kind == "rest":
		GSLog.info(CHANNEL, "this game already keeps its punishments on a shared list", {})
		return
	if kind != "layered":
		var remote: RefCounted = TmcRadio.script_named("GSPunishmentStoreRest").new(
			_config.integration_endpoint(PATH), _http)
		remote.set(&"token", "Bearer " + _config.integration_token)
		var layered: RefCounted = TmcRadio.script_named("GSPunishmentStoreLayered").new(own, remote)
		layered.set(&"to_remote", to_site)
		layered.set(&"to_local", to_local)
		manager.set(&"store", layered)
	_manager = manager
	GSLog.info(CHANNEL, "bans and mutes are shared with the site", {"local": kind})
	refresh.call_deferred()


## Reads both lists and removes anybody now banned. A failed read keeps what is in force.
func refresh() -> void:
	if _busy or _manager == null or not is_instance_valid(_manager):
		return
	_busy = true
	var asked := _manager
	var loaded: GSResult = await asked.call(&"load_all")
	if asked != _manager:
		return
	_busy = false
	refreshes += 1
	if loaded.ok and _server != null and is_inside_tree():
		var removed := _server.enforce_bans()
		if removed > 0:
			GSLog.info(CHANNEL, "banned players removed", {"players": removed})

extends Node
## `sv_register_tmc 1`: lists this server in TMC's server browser with nothing added by hand.
## The site takes the address from the request itself, proves it by reading the challenge as an A2S rule, then is kept up to date by a heartbeat.
## Anonymous, like [TmcEnroll]. The protocol is the site's /api/integration/v1/server/register routes. No `class_name`: preload it.

const CHANNEL := "tmc.register"
const CVAR := "sv_register_tmc"
## The A2S rule the challenge is published as.
const RULE := "tmc_register"
const PATH := "/api/integration/v1/server/register"

const TICK_SEC := 1.0
const POLL_MS := 3000
const BACKOFF_MIN_MS := 5000
const BACKOFF_MAX_MS := 300000

var _server: GSServer
var _site := ""
var _public_address := ""
var _http: GSHttp
## Between `register` and `complete`.
var _registration := ""
## The heartbeat secret; held in memory only, so a restart registers again.
var _token := ""
var _due_ms := 0
var _heartbeat_ms := 60000
var _backoff_ms := 0
var _busy := false
var _warned_a2s := false


## The host's half: a registration client under [param owner] for [param server], idle until the cvar is on.
static func attach(owner: Node, server: GSServer, auth: GSAuthServer, public_address: String) -> void:
	var register: Node = (load("res://host/tmc_register.gd") as GDScript).new()
	register.name = "Register"
	var site := auth.config.backbone_url if auth != null and auth.config != null else GSAuthConfig.new().backbone_url
	register.call("setup", server, site, public_address)
	owner.add_child(register)


## The start menu's self-host arguments: the transport, and a join password read from a file (never argv) that is gone once read.
static func apply_args(server_config: Object, transport: String, password_file: String) -> void:
	if transport != "":
		server_config.set("transport_mode", transport)

	if password_file != "" and FileAccess.file_exists(password_file):
		server_config.set("password", FileAccess.get_file_as_string(password_file).trim_suffix("\n"))
		DirAccess.remove_absolute(password_file)


func setup(server: GSServer, site: String, public_address: String) -> void:
	_server = server
	_site = site.trim_suffix("/")
	_public_address = public_address.strip_edges()


func _ready() -> void:
	_http = GSHttp.new()
	_http.name = "Http"
	add_child(_http)

	var timer := Timer.new()
	timer.wait_time = TICK_SEC
	timer.autostart = true
	timer.ignore_time_scale = true
	timer.timeout.connect(_tick)
	add_child(timer)

	_server.drain_fns.append(_remove)


func _wanted() -> bool:
	var cvar := _server.console.find_cvar(CVAR)
	return cvar != null and cvar.get_bool()


func _tick() -> void:
	if _busy:
		return

	_busy = true

	if not _wanted():
		if _token != "" or _registration != "":
			await _remove()
	elif Time.get_ticks_msec() >= _due_ms:
		if _token != "":
			await _beat()
		elif _registration != "":
			await _complete()
		else:
			await _register()

	_busy = false


func _register() -> void:
	var cfg := _server.config

	if not cfg.a2s_enabled:
		if not _warned_a2s:
			_warned_a2s = true
			GSLog.warn(CHANNEL, "sv_register_tmc needs A2S: the site proves this server is here through it", {"fix": "set a2s_enabled"})
		return

	var body := _state()

	if body.is_empty():
		return

	var port := cfg.port
	# A proxied server's players type another port than the one bound here; `net_public_ip` may carry it.
	if _public_address.count(":") == 1 and _public_address.get_slice(":", 1).is_valid_int():
		port = _public_address.get_slice(":", 1).to_int()

	var query := _server.query_source as GSQuerySource
	var content := _server.games.current_content_key()
	body.merge({
		"protocol": 1,
		"app": query.effective_app_url().trim_prefix("game-").trim_prefix("mg-"),
		"game": content,
		"port": port,
		"enet_port": 0 if cfg.transport_mode == "websocket" else cfg.effective_enet_port(),
		"query_port": cfg.effective_a2s_port(),
		"web": cfg.transport_mode != "enet",
		"version": GSServer.VERSION,
	})

	var res := await _http.post_json(_site + PATH, body)

	if not res.ok:
		_fail("the site would not register this server", res.error)
		return

	var answer: Dictionary = res.value if res.value is Dictionary else {}
	_registration = str(answer.get("registration", ""))
	var challenge := str(answer.get("challenge", ""))

	if _registration == "" or challenge == "":
		_registration = ""
		_fail("the site's registration answer was missing its challenge", null)
		return

	_publish(challenge)
	GSLog.info(CHANNEL, "registering with TMC", {"checked_at": answer.get("query_address", "")})


func _complete() -> void:
	var res := await _http.post_json(_site + PATH + "/complete", {"registration": _registration})

	if not res.ok:
		# 404 unknown and 410 expired both mean: start over.
		_registration = ""
		_publish("")
		_fail("the site refused to finish the registration", res.error)
		return

	var answer: Dictionary = res.value if res.value is Dictionary else {}
	var token := str(answer.get("token", ""))

	if token == "":
		GSLog.debug(CHANNEL, "the site has not seen the challenge yet", {"why": answer.get("code", "")})
		_due_ms = Time.get_ticks_msec() + POLL_MS
		return

	_token = token
	_registration = ""
	_backoff_ms = 0
	_publish("")
	_schedule_beat(answer)
	GSLog.info(CHANNEL, "listed in the TMC server browser", {
		"address": "%s:%s" % [answer.get("public_ip", ""), int(answer.get("port", 0))],
	})


func _beat() -> void:
	var body := _state()

	if body.is_empty():
		return

	body["token"] = _token
	var res := await _http.post_json(_site + PATH + "/heartbeat", body)

	if res.ok:
		_backoff_ms = 0
		_schedule_beat(res.value if res.value is Dictionary else {})
		return

	if res.error.http_status == 404:
		# The row expired or our address changed: register again.
		_token = ""

	_fail("the heartbeat was refused", res.error)


## Takes the listing down; also run before a planned quit.
func _remove() -> void:
	var token := _token
	_token = ""
	_registration = ""
	_backoff_ms = 0
	_due_ms = 0
	_publish("")

	if token != "":
		await _http.post_json(_site + PATH + "/remove", {"token": token})


## What a query would answer now, as the site's fields. Empty before a game can be queried.
func _state() -> Dictionary:
	var query := _server.query_source as GSQuerySource

	if query == null or _server.games == null or _server.games.current() == null:
		return {}

	var snapshot := query.snapshot()
	var info: Dictionary = snapshot.info
	return {
		"name": str(info.get("name", _server.config.hostname)),
		"map": str(info.get("map", "")),
		"players": int(info.get("players", 0)),
		"bots": int(info.get("bots", 0)),
		"max_players": int(info.get("max_players", _server.config.max_players)),
		"password": str(info.get("visibility", "public")) != "public",
	}


func _schedule_beat(answer: Dictionary) -> void:
	var seconds := int(answer.get("heartbeat_sec", 0))

	if seconds > 0:
		_heartbeat_ms = seconds * 1000

	_due_ms = Time.get_ticks_msec() + _heartbeat_ms


func _fail(what: String, error: GSError) -> void:
	_backoff_ms = clampi(_backoff_ms * 2, BACKOFF_MIN_MS, BACKOFF_MAX_MS)
	var wait := _backoff_ms

	if error != null and error.retry_after > 0.0:
		wait = maxi(wait, int(error.retry_after * 1000.0))

	_due_ms = Time.get_ticks_msec() + wait
	GSLog.warn(CHANNEL, what, {"why": str(error) if error != null else "", "retry_in_sec": wait / 1000})


## `force_set`, because a notify cvar changed the ordinary way is announced to every player.
func _publish(value: String) -> void:
	var console := _server.console
	var cvar := console.find_cvar(RULE)

	if cvar == null:
		if value == "":
			return
		cvar = console.register_cvar(GSConVar.new(
			RULE, "", "The site's registration challenge, while this server proves where it is.", GSConVar.FLAG_NOTIFY
		))

	cvar.force_set(value)

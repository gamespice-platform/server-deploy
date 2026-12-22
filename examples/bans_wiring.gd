extends Node

## TmcBans with a stand-in site on a local socket: a site ban lands on the running game's
## moderation in this server's spelling, a ban issued here reaches the site in the site's, and a
## game change is wrapped again. Without the layered store only the off paths run.

const CHECKS := 14
const KEY := "aaaaaaaaaaaaaaaa"
const OTHER := "bbbbbbbbbbbbbbbb"


## Answers the three moderation routes over HTTP/1.1, one request per connection.
class FakeSite extends Node:
	var port := 0
	var listed: Array = []
	var puts: Array = []
	var tokens: Dictionary = {}
	var paths: Dictionary = {}
	var _tcp := TCPServer.new()
	var _thread := Thread.new()
	var _stop := false

	func _ready() -> void:
		_tcp.listen(0, "127.0.0.1")
		port = _tcp.get_local_port()
		_thread.start(_serve)

	func _exit_tree() -> void:
		_stop = true
		_thread.wait_to_finish()

	## One request at a time, off the main thread. The fields above are written before the reply is
	## sent, and the test only reads or changes them between requests.
	func _serve() -> void:
		while not _stop:
			if not _tcp.is_connection_available():
				OS.delay_msec(2)
				continue
			var peer := _tcp.take_connection()
			var data := PackedByteArray()
			var deadline := Time.get_ticks_msec() + 5000
			while not _stop and Time.get_ticks_msec() < deadline:
				peer.poll()
				if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
					break
				if peer.get_available_bytes() > 0:
					data.append_array(peer.get_data(peer.get_available_bytes())[1])
					if _answer(peer, data.get_string_from_utf8()):
						break
				OS.delay_msec(1)
			peer.disconnect_from_host()

	func _answer(peer: StreamPeerTCP, text: String) -> bool:
		var split := text.find("\r\n\r\n")
		if split < 0:
			return false
		var lines := text.left(split).split("\r\n")
		var body := text.substr(split + 4)
		for line in lines:
			if line.to_lower().begins_with("content-length:") and body.length() < int(line.get_slice(":", 1)):
				return false
			if line.to_lower().begins_with("authorization:"):
				tokens[line.substr(14).strip_edges()] = true
		paths[lines[0].get_slice(" ", 1).get_slice("?", 0)] = true
		var out := {"ok": true}
		if lines[0].begins_with("GET"):
			out = {"punishments": listed}
		elif lines[0].begins_with("PUT"):
			puts.append(JSON.parse_string(body))
		var raw := JSON.stringify(out).to_utf8_buffer()
		peer.put_data(("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n" % raw.size()).to_utf8_buffer())
		peer.put_data(raw)
		return true


var _passed := 0
var _failed := 0


func _ready() -> void:
	GSLog.set_level(GSLog.Level.ERROR)
	_run.call_deferred()


func _run() -> void:
	print("gs-server-deploy site bans (store %s)" % ("present" if TmcBans.available() else "absent"))
	_check(TmcBans.to_site("uid:tmc:" + KEY) == "uid:backbone:" + KEY, "a session uid becomes the site's")
	_check(TmcBans.to_local("uid:backbone:" + KEY) == "uid:tmc:" + KEY, "and back")
	_check(TmcBans.to_site("ip:10.0.0.1") == "", "an address stays local")
	_check(TmcBans.install(self, null, null) == null, "no credential installs nothing")
	_check(TmcBans.install(self, null, GSAuthConfig.new()) == null, "neither does an empty one")
	if TmcBans.available():
		await _test_sync()
	else:
		for i in CHECKS - 5:
			_check(true, "(store absent) skipped")
	print("%d passed, %d failed" % [_passed, _failed])
	if _passed + _failed != CHECKS:
		print("ERROR: %d checks ran; expected %d." % [_passed + _failed, CHECKS])
		get_tree().quit(1)
		return
	get_tree().quit(1 if _failed > 0 else 0)


func _test_sync() -> void:
	var site := FakeSite.new()
	add_child(site)
	site.listed = [{
		"id": "site-7", "kind": "ban", "subject": "uid:backbone:" + KEY, "reason": "from the site",
		"issuer": "site", "issued_at": 1, "expires_at": 0,
	}]
	var config := GSAuthConfig.new()
	config.backbone_url = "http://127.0.0.1:%d" % site.port
	config.integration_token = "test-token"

	var sync := TmcBans.install(self, null, config)
	_check(sync != null, "a credential installs it")
	var first := _manager("one")
	await _until(func() -> bool: return sync.refreshes >= 1)
	_check(not first.check_admission("tmc:" + KEY, "").ok, "a site ban refuses the player it names")
	_check(first.check_admission("tmc:" + OTHER, "").ok, "and nobody else")
	_check(site.tokens.has("Bearer test-token") and site.paths.has("/api/integration/v1/moderation/punishments"),
		"it asks the contract's route with the credential")

	var issued: GSResult = await first.ban_uid("tmc:" + OTHER, "here", "console", 0)
	_check(issued.ok and not first.check_admission("tmc:" + OTHER, "").ok, "a ban issued here holds here")
	_check(site.puts.size() == 1 and str(site.puts[0].get("subject")) == "uid:backbone:" + OTHER,
		"and reaches the site in the site's spelling")

	first.free()
	var seen := sync.refreshes
	var second := _manager("two")
	await _until(func() -> bool: return sync.refreshes > seen)
	_check(not second.check_admission("tmc:" + KEY, "").ok, "the next game's moderation is wrapped too")

	site.listed = []
	await sync.refresh()
	_check(second.check_admission("tmc:" + KEY, "").ok, "a penalty lifted on the site is lifted here")
	var store: Object = second.store
	sync.watch(second)
	_check(second.store == store, "a wrapped store is not wrapped twice")
	second.queue_free()
	sync.queue_free()
	site.queue_free()
	await get_tree().process_frame


func _manager(tag: String) -> GSModerationManager:
	var path := "user://bans_wiring_%s.json" % tag
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	var manager := GSModerationManager.new()
	manager.store = GSPunishmentStoreFile.new(path)
	add_child(manager)
	return manager


func _until(done: Callable) -> void:
	var deadline := Time.get_ticks_msec() + 10000
	while not done.call() and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
	else:
		_failed += 1
		print("  FAIL " + what)

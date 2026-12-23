extends Node

## Matchmade results reach the ratings: a real GSMatchmaker, a real GSMatch and TmcRating,
## with a fake site. Exits non-zero on any failure.

const DATA := "user://tmc_rating_live"
const KEY_A := "aaaaaaaaaaaaaaaa"
const KEY_B := "bbbbbbbbbbbbbbbb"
const PLAYLIST := &"duel"

const CHECKS := 21

var _passed := 0
var _failed := 0


## The site's three rating routes, as far as the client can tell.
class FakeBackbone extends RefCounted:
	var posted: Array = []

	func get_integration(_path: String, _query: Dictionary = {}) -> GSResult:
		return GSResult.success({"ok": true, "ratings": {}})

	func post_integration(path: String, body: Dictionary) -> GSResult:
		posted.append({"path": path, "body": body})
		var ratings := {}
		if path == "rating/submit":
			ratings[KEY_B] = {"rating": 1900.0, "deviation": 90.0, "volatility": 0.06}
		return GSResult.success({"ok": true, "ratings": ratings})


var _site := FakeBackbone.new()
var _matchmaker: GSMatchmaker = null
var _ratings: TmcRating = null


func _ready() -> void:
	GSLog.set_level(GSLog.Level.ERROR)
	_run.call_deferred()


func _run() -> void:
	print("gs-server-deploy: ratings")
	GSPaths.remove_tree(DATA)

	_matchmaker = GSMatchmaker.new()
	_matchmaker.config = GSMatchmakingConfig.new()
	_matchmaker.config.ratings_file = DATA + "/ratings.json"
	_matchmaker.playlists.append(GSMmPlaylist.of(PLAYLIST, 2, 1))
	var started := _matchmaker.setup()
	_check(started.ok, "the matchmaker starts", str(started.error))
	add_child(_matchmaker)

	_ratings = TmcRating.new()
	add_child(_ratings)
	_ratings.setup(_matchmaker, _site)
	await get_tree().process_frame
	_check(_paths() == ["rating/define"], "the queues are declared to the site", str(_paths()))

	_site.posted.clear()
	_play("keyed", "tmc:" + KEY_A, "tmc:" + KEY_B, false)
	await get_tree().process_frame
	_check(_paths() == ["rating/submit"], "a finished match is submitted", str(_paths()))

	var body: Dictionary = _site.posted[0]["body"] if not _site.posted.is_empty() else {}
	var sides: Array = body.get("sides", [])
	var places: Array = body.get("placements", [])
	var winner_place := -1
	for i in sides.size():
		if str(sides[i][0]["player"]) == KEY_B:
			winner_place = int(places[i])
	_check(winner_place == 0 and places.size() == 2 and places.has(1),
		"by scoped key, the winner placed first", str(body))
	_check(is_equal_approx(_matchmaker.store.fetch("tmc:" + KEY_B, PLAYLIST).rating, 1900.0),
		"the site's answer is what this server holds", "")

	_site.posted.clear()
	_play("guest", "u7", "tmc:" + KEY_B, false)
	await get_tree().process_frame
	_check(_paths().is_empty(), "a match with a guest is not submitted", str(_paths()))
	_check(_matchmaker.store.has_rating("u7", PLAYLIST), "but is rated on this server", "")

	_site.posted.clear()
	_play("late", "tmc:" + KEY_A, "u8", true)
	await get_tree().process_frame
	_check(_paths().is_empty(), "a game already under way is not the queue's match", str(_paths()))
	_check(not _matchmaker.store.has_rating("u8", PLAYLIST), "and rates nobody", "")

	_site.posted.clear()
	_play("seats", "tmc:" + KEY_A, "tmc:" + KEY_B, false, "u")
	await get_tree().process_frame
	_check(_paths() == ["rating/submit"], "a game that keys its board u<userid> is rated too", str(_paths()))

	_check_scores()
	await _check_queue_and_servers()

	_matchmaker.free()
	_ratings.free()
	GSPaths.remove_tree(DATA)

	print("")
	print("%d passed, %d failed" % [_passed, _failed])
	if _passed + _failed != CHECKS:
		print("ERROR: %d checks ran, %d expected." % [_passed + _failed, CHECKS])
		_failed += 1
	get_tree().quit(1 if _failed > 0 else 0)


## Leaving takes a player off the ticket they are on, and a server comes back after its match.
func _check_queue_and_servers() -> void:
	var party := TmcParty.new()
	party.server = GSServer.new()
	party.matchmaker = _matchmaker
	party._config = TmcConfig.new()
	party._config.mm_server_hold_sec = 0.05
	party._config.mm_region = "local"
	party._config.mm_servers = {"one": "127.0.0.1:1"}
	add_child(party)
	var session := GSClientSession.new()
	session.userid = 7
	var queue := _matchmaker.queue_for(PLAYLIST)

	# Queued with a party this server no longer tracks: no backbone, and another ticket id.
	_matchmaker.enqueue("party-gone", PLAYLIST, PackedStringArray(["u7"]), [{"local": 20}])
	_check(queue.ticket_of_player("u7") == "party-gone", "a party's ticket is queued", "")
	party._on_left(session, "")
	_check(queue.ticket_of_player("u7") == "", "and goes when its player disconnects", "")
	_check(not party._leave_queue(session), "after which they are on none", "")

	var list := TmcMmServers.of(party._config)
	_matchmaker.allocator = list
	_ratings.closed.connect(list.give_back)
	var m := GSMmMatch.new()
	m.id = "here"
	m.playlist = PLAYLIST
	m.region = "local"
	list.allocate(m)
	_play("here", "u7", "u9", false)
	_check(list.free_count() == 1, "a match that ends here gives its server back", "")

	m.id = "away"
	list.allocate(m)
	list.hold(m)
	_check(list.free_count() == 0, "one played elsewhere keeps it", "")
	await get_tree().create_timer(0.3).timeout
	_check(list.free_count() == 1, "until its hold is over", "")

	_matchmaker.allocator = null
	party.matchmaker = null
	party.server.free()
	party.free()


## The number the roster and party reports send, from the game's points or its scoreboard.
func _check_scores() -> void:
	var server := GSServer.new()
	var session := GSClientSession.new()
	session.userid = 2
	_check(TmcScore.of(server, session) == 0, "no game, no score", "")

	var game := GSMatch.new()
	game.register_service = false  # as every game builds it
	game.rules = GSMatchRules.team_deathmatch(1)
	game.config = GSMatchConfig.new()
	game.config.auto_start = false
	add_child(game)
	game.scoreboard.record_for("u2", "Bo").score = 7
	_check(TmcScore.of(server, session) == 7, "the running match's u<userid> record", str(TmcScore.of(server, session)))
	game.scoreboard.record_for("2", "Bo").score = 9
	_check(TmcScore.of(server, session) == 9, "and its <userid> record", str(TmcScore.of(server, session)))

	server.scoreboard_fields = func(_s: Object) -> Dictionary: return {"points": 42}
	_check(TmcScore.of(server, session) == 42, "the game's own points come first", str(TmcScore.of(server, session)))
	server.scoreboard_fields = func(_s: Object) -> Dictionary: return {"points": 5_000_000}
	_check(TmcScore.of(server, session) == TmcScore.LIMIT, "within what the site takes", str(TmcScore.of(server, session)))

	game.free()
	server.free()


## A 1v1 team game to one kill, which player 2 gets. [param late]: the queue calls the match
## ready after the game's round has started. [param prefix]: how the game spells a userid.
func _play(id: String, first: String, second: String, late: bool, prefix := "") -> void:
	var game := GSMatch.new()
	game.register_service = false  # as every game builds it
	game.rules = GSMatchRules.team_deathmatch(1)
	game.rules.warmup_sec = 0.1
	game.rules.countdown_sec = 0.1
	game.rules.min_players = 2
	game.config = GSMatchConfig.new()
	game.config.tick_rate = 10
	game.config.auto_start = false
	game.config.log_transitions = false
	game.config.idle_seconds = 0.0
	var manager := GSTeamManager.new()
	manager.teams = GSTeam.standard_pair()
	game.teams = manager
	game.add_child(manager)
	add_child(game)

	var m := GSMmMatch.new()
	m.id = id
	m.playlist = PLAYLIST
	for player in [first, second]:
		m.sides.append([GSMmTicket.solo(player, PLAYLIST, GSMmRating.new(), {}, 0.0)])
	var keys := {first: 1, second: 2}

	game.add_player(prefix + "1", "Ada", 0, 1)
	game.add_player(prefix + "2", "Bo", 0, 2)

	if not late:
		_ratings.track(m, keys)

	game.start(0)
	var tick := 0
	while game.state != GSMatch.State.LIVE and tick < 100:
		tick += 1
		game.tick(tick)

	if late:
		_ratings.track(m, keys)

	game.report_kill(prefix + "2", prefix + "1", &"rifle", tick + 1)
	game.free()


func _paths() -> Array:
	return _site.posted.map(func(p: Dictionary) -> String: return p["path"])


func _check(ok: bool, what: String, detail: String) -> void:
	if ok:
		_passed += 1
		print("  ok    %s" % what)
	else:
		_failed += 1
		print("  FAIL  %s  %s" % [what, detail])

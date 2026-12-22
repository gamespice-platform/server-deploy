class_name TmcRating
extends Node

## Turns a finished [GSMatch] into ratings for the matchmade players in it: the local store
## first, then the site's [code]rating/submit[/code] when there is a backbone client.
##
## [b]The result is what was played, not what was queued.[/b] No game is obliged to seat a
## player on the side the queue drew, so the sides filed are the game's own teams at the end
## (or each player alone in a mode without teams). Only a match that STARTED after the queue
## called it ready counts, and every matched player must be on its scoreboard; otherwise
## nothing is filed, because a wrong rating is worse than a missing one.
##
## [b]Keys.[/b] The site takes the scoped player key, which the server's own introspection
## put in the session uid ([code]tmc:<key>[/code]). A match with anybody without one (a
## guest) is rated locally only.

const CHANNEL := "tmc.rating"
const KEY_PREFIX := "tmc:"
## Matched games waiting for their result; past this the oldest is forgotten. 0 = unlimited.
const MAX_OPEN := 64
const FLUSH_SECONDS := 60.0


## Where the site's ratings land: the matchmaker's store, which knows players by session uid.
class SiteStore extends GSMmRatingStore:
	var target: GSMmRatingStore = null

	func put(player_id: String, playlist: StringName, rating: GSMmRating) -> GSResult:
		return target.put(KEY_PREFIX + player_id, playlist, rating)


var matchmaker: GSMatchmaker = null
## Null without a backbone client.
var backbone: GSMmBackbone = null

## {id, playlist, players: {player id: scoreboard key}, started}
var _open: Array[Dictionary] = []


func setup(p_matchmaker: GSMatchmaker, client: Object) -> void:
	matchmaker = p_matchmaker

	if client != null:
		var store := SiteStore.new()
		store.target = matchmaker.store
		backbone = GSMmBackbone.new(client, store)
		_define.call_deferred()

		var timer := Timer.new()
		timer.wait_time = FLUSH_SECONDS
		timer.autostart = true
		timer.timeout.connect(_flush)
		add_child(timer)

	GSRegistry.signals().service_registered.connect(_on_service_registered)
	var running := GSRegistry.get_service(GSMatch.SERVICE) as GSMatch
	if running != null:
		_watch(running)


func _exit_tree() -> void:
	var bus := GSRegistry.signals()
	if bus.service_registered.is_connected(_on_service_registered):
		bus.service_registered.disconnect(_on_service_registered)


## A match the queue called ready. [param players] maps each player id to the key the game
## knows them by (the userid as a string).
func track(m: GSMmMatch, players: Dictionary) -> void:
	if players.size() != m.player_ids().size():
		return  # somebody is not on this server, so it is not being played here

	_open.append({"id": m.id, "playlist": m.playlist, "players": players, "started": false})

	while MAX_OPEN > 0 and _open.size() > MAX_OPEN:
		_open.pop_front()


## Pulls the site's ratings for [param player_id] in every ranked queue.
func refresh(player_id: String) -> void:
	if backbone == null or not player_id.begins_with(KEY_PREFIX):
		return

	for playlist in matchmaker.playlists:
		if not playlist.ranked:
			continue

		var res: GSResult = await backbone.refresh(
			playlist.id, PackedStringArray([player_id.trim_prefix(KEY_PREFIX)])
		)

		if not res.ok:
			GSLog.debug(CHANNEL, "no rating from the site", {"why": str(res.error)})
			return


func _define() -> void:
	var res: GSResult = await backbone.define(matchmaker.playlists, matchmaker.config)

	if not res.ok:
		GSLog.warn(CHANNEL, "the site would not take the queues", {"why": str(res.error)})


func _flush() -> void:
	if backbone.pending_count() > 0:
		await backbone.flush()


func _on_service_registered(_service: StringName, instance: Object) -> void:
	if instance is GSMatch:
		_watch(instance as GSMatch)


func _watch(game: GSMatch) -> void:
	if game.match_ended.is_connected(_on_match_ended):
		return

	# A new match node is a new game: whatever was running before never ended.
	for entry in _open:
		entry["started"] = false

	game.round_started.connect(_on_round_started)
	game.match_ended.connect(_on_match_ended.bind(game))


func _on_round_started(round_number: int) -> void:
	if round_number != 1:
		return

	for entry in _open:
		entry["started"] = true


func _on_match_ended(winner: int, outcome: GSMatchRules.Outcome, game: GSMatch) -> void:
	if outcome == GSMatchRules.Outcome.ABANDONED:
		return

	var waiting := _open
	_open = []

	for entry in waiting:
		if entry["started"]:
			_rate(entry, game, winner)
		else:
			_open.append(entry)


func _rate(entry: Dictionary, game: GSMatch, winner: int) -> void:
	var playlist: StringName = entry["playlist"]
	var players: Dictionary = entry["players"]
	var records := {}
	var leavers := PackedStringArray()

	for id in players:
		var record := game.scoreboard.find(str(players[id]))

		if record == null or (game.rules.team_based and record.team <= 0):
			GSLog.info(CHANNEL, "a matched player did not play; not rated", {"match": entry["id"]})
			return

		records[id] = record

		if not record.present:
			leavers.append(str(id))

	var sides := []
	var placements := []

	if game.rules.team_based:
		var teams := {}

		for id in records:
			var team: int = (records[id] as GSPlayerScore).team

			if not teams.has(team):
				teams[team] = []

			(teams[team] as Array).append(str(id))

		for team in teams:
			sides.append(teams[team])
			placements.append(0 if winner == 0 or team == winner else 1)
	else:
		var ids := records.keys()
		ids.sort_custom(func(a: String, b: String) -> bool:
			return (records[a] as GSPlayerScore).score > (records[b] as GSPlayerScore).score)

		var place := 0

		for i in ids.size():
			if i > 0 and (records[ids[i]] as GSPlayerScore).score < (records[ids[i - 1]] as GSPlayerScore).score:
				place = i

			sides.append([str(ids[i])])
			placements.append(place)

	if sides.size() < 2:
		GSLog.info(CHANNEL, "the matched players ended on one side; not rated", {"match": entry["id"]})
		return

	var local := matchmaker.report_result(playlist, sides, placements, {}, leavers)

	if not local.ok:
		GSLog.warn(CHANNEL, "the result was not rated", {"why": str(local.error)})
		return

	_submit(playlist, str(entry["id"]), sides, placements, leavers)


func _submit(
	playlist: StringName,
	match_id: String,
	sides: Array,
	placements: Array,
	leavers: PackedStringArray
) -> void:
	var queue := matchmaker.queue_for(playlist)

	if backbone == null or queue == null or not queue.playlist.ranked:
		return

	var keyed := []
	var keyed_leavers := PackedStringArray()

	for side in sides:
		var keys := []

		for id in side:
			if not str(id).begins_with(KEY_PREFIX):
				GSLog.info(CHANNEL, "a player has no site key; rated on this server only", {
					"match": match_id,
				})
				return

			keys.append(str(id).trim_prefix(KEY_PREFIX))

			if leavers.has(str(id)):
				keyed_leavers.append(str(id).trim_prefix(KEY_PREFIX))

		keyed.append(keys)

	var res: GSResult = await backbone.submit(
		playlist, match_id, keyed, placements, {}, keyed_leavers
	)

	if not res.ok:
		GSLog.warn(CHANNEL, "the site did not take the result", {
			"match": match_id,
			"why": str(res.error),
		})

class_name TmcScore
extends RefCounted

## What a player's score is, for the site: the roster report and the party report send
## [member GSClientSession.score], and no game writes it. The game's own points come first (the Tab
## board's `score` or `points` field), then the running [GSMatch]'s scoreboard.

## The Tab board fields that are a score, best first.
const FIELDS: Array[String] = ["score", "points"]
## What the site accepts; one score outside it would refuse the whole report.
const LIMIT := 1_000_000


## Games file a player on their scoreboard as the userid or as "u" and the userid.
static func record_of(board: GSScoreboard, userid: int) -> GSPlayerScore:
	var record := board.find(str(userid))
	return record if record != null else board.find("u%d" % userid)


static func of(server: GSServer, session: GSClientSession) -> int:
	return clampi(_raw(server, session), -LIMIT, LIMIT)


static func _raw(server: GSServer, session: GSClientSession) -> int:
	if server.scoreboard_fields.is_valid():
		var fields: Variant = server.scoreboard_fields.call(session)
		if fields is Dictionary:
			for field in FIELDS:
				var value: Variant = (fields as Dictionary).get(field)
				if value is int or value is float:
					return int(value)

	var game := TmcMatch.current()
	if game != null and game.scoreboard != null:
		var record := record_of(game.scoreboard, session.userid)
		if record != null:
			return record.score

	return session.score


## Writes every playing session's score, before a report reads it.
static func sync(server: GSServer) -> void:
	TmcMatch.follow(server.get_tree())
	for session in server.playing_sessions():
		session.score = of(server, session)

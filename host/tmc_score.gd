class_name TmcScore
extends RefCounted

## What a player's score is, for the site: the roster report and the party report send
## [member GSClientSession.score], and no game writes it. The game's own points come first (the Tab
## board's `score` or `points` field), then the running [GSMatch]'s scoreboard.

## What the site accepts; one score outside it would refuse the whole report.
const LIMIT := 1_000_000


## Games file a player on their scoreboard as the userid or as "u" and the userid.
static func record_of(board: GSScoreboard, userid: int) -> GSPlayerScore:
	var record := board.find(str(userid))
	return record if record != null else board.find("u%d" % userid)


static func of(server: GSServer, session: GSClientSession) -> int:
	return GSSimSiteReport.score_of(server, session, _board())


## Writes every playing session's score, before a report reads it.
static func sync(server: GSServer) -> void:
	TmcMatch.follow(server.get_tree())
	GSSimSiteReport.sync_scores(server, _board())


## Writes the scores and returns the rows a party report carries.
# hot-script: rules runs when a host panel, vote, party or score board is asked for. Per-tick work here: WRITE IT IN RUST.
static func party_rows(server: GSServer) -> Array:
	TmcMatch.follow(server.get_tree())
	return GSSimSiteReport.party_rows(server, _board())


# hot-script: rules runs when a host panel, vote, party or score board is asked for. Per-tick work here: WRITE IT IN RUST.
static func _board() -> GSScoreboard:
	var game := TmcMatch.current()
	return game.scoreboard if game != null else null

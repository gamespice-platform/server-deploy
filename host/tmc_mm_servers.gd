class_name TmcMmServers
extends GSMmAllocatorList

## The `mm_servers` of `matchmaking.yml`, each given back when its match is over.

const CHANNEL := "tmc.party"

## Seconds before an entry is given back for a match nobody here saw end. 0: never.
var hold_sec: float = 0.0


## Gives [param matchmaker] the list, when the configuration names any server.
static func install(matchmaker: GSMatchmaker, config: TmcConfig) -> void:
	if config.mm_servers.is_empty():
		return

	var list := of(config)
	matchmaker.allocator = list
	matchmaker.match_ready.connect(list.hold)


static func of(config: TmcConfig) -> TmcMmServers:
	var list := TmcMmServers.new()
	list.hold_sec = config.mm_server_hold_sec

	for id in config.mm_servers.keys():
		var row: Variant = config.mm_servers[id]
		var d: Dictionary = row if row is Dictionary else {"address": str(row)}
		var allowed: Array = d.get("playlists", []) if d.get("playlists") is Array else []
		list.add_server(
			str(id), str(d.get("address", "")), str(d.get("region", config.mm_region)), allowed
		)

	return list


## Gives back the entry a match was on, if it still has it.
func give_back(match_id: String) -> void:
	if release(match_id):
		GSLog.debug(CHANNEL, "a matchmaking server is free again", {"match": match_id})


## Another server never says its match is over, so its entry is given back after [member hold_sec].
## A match rated here gives it back as it ends.
func hold(m: GSMmMatch) -> void:
	if hold_sec > 0.0:
		var tree := Engine.get_main_loop() as SceneTree
		tree.create_timer(hold_sec).timeout.connect(give_back.bind(m.id))

class_name TmcShellOnlineItems
extends RefCounted

## Item settings on a server: records what the server needed, mounts what the player adds to it, and gives the Workshop page both.

## The shell this works for.
var shell: Node = null

## The server the player is on: `{game, keys, name, required}`; else empty.
var server: Dictionary = {}

## Seconds between looks at a Workshop sync that is still running when the next one is due.
const BUSY_POLL_SEC := 0.25

## Counts syncs asked for, so one overtaken by a newer game or link gives up its place.
var _turn := 0


func _init(owner_shell: Node) -> void:
	shell = owner_shell


## Called for each new link, before it connects.
func attach(link: GSClientLink, target: String) -> void:
	server = {}
	_turn += 1
	# An older gs-server has no hook: the player's own additions then wait for a newer shell.
	if "content_gate" in link:
		link.set("content_gate", _mount_server_extras.bind(link, target))
	var tree := shell.get_tree()
	if not tree.node_added.is_connected(_on_node_added):
		tree.node_added.connect(_on_node_added)


## Awaited by the link after the server's packs are mounted and before the client says it is ready,
## on a join and on every game change. Never fails the join. [param info] is the content sync.
## Loaded by path: an older gs-cloud has neither.
func _mount_server_extras(info: Dictionary, session: GSClientLink, target: String) -> void:
	_turn += 1
	var turn := _turn
	var path := "res://addons/gs_cloud/workshop/gs_cloud_server_items.gd"
	var content := str(info.get("content_key", session.get("content_key"))).get_slice("@", 0)
	if content == "" or not ResourceLoader.exists(path):
		return
	var keys: PackedStringArray = load(path).call("server_keys",
		str(session.get("server_join_audience")), str(session.get("server_id")), target)
	var required := PackedStringArray()
	for pack: Variant in session.get("content_extra"):
		required.append(str(pack))
	var named := str(session.get("server_hostname"))
	server = {"game": content, "keys": keys, "name": named if named != "" else target, "required": required}

	var workshop: Node = shell._ensure_workshop()
	if not workshop.has_method("sync_server"):
		return
	workshop.config.workshop_backbone_url = shell._workshop_site()
	if shell._auth != null and shell._auth.is_signed_in():
		await shell._auth.valid_access_token()
	if not await _workshop_free(workshop, turn):
		return
	var res: GSResult = await workshop.call("sync_server", content, keys, named if named != "" else target, required)
	if not res.ok:
		GSLog.warn(shell.CHANNEL, "the Workshop sync for this server did not run", {"why": str(res.error)})


## Waits out a sync still running for the last game, which the Workshop would refuse this one for. False when a newer one overtook [param turn].
func _workshop_free(workshop: Node, turn: int) -> bool:
	while turn == _turn and is_instance_valid(workshop) and bool(workshop.call("describe").get("syncing", false)):
		await shell.get_tree().create_timer(BUSY_POLL_SEC).timeout
	return turn == _turn and is_instance_valid(workshop)


func _on_node_added(node: Node) -> void:
	if shell.link == null or shell._solo_session != null or not (node is GSMenu) or not shell._game_root.is_ancestor_of(node):
		return
	var menu := node as GSMenu
	(func() -> void:
		if is_instance_valid(menu):
			TmcWorkshopPanel.add_to_menu(menu, shell._make_workshop_panel)
	).call_deferred()


## What the Workshop page is told about the game on screen: the solo session's, else the server's.
func fill(panel: TmcWorkshopPanel) -> void:
	var solo: Variant = shell._solo_session
	if solo != null:
		panel.summary = solo.workshop_summary
		panel.takes_subscriptions = solo.takes_subscriptions
		panel.game_name = solo.display_name
		panel.game_slug = solo.content_id
	elif not server.is_empty():
		panel.workshop = shell._ensure_workshop()
		panel.game_slug = server["game"]
		panel.server_keys = server["keys"]
		panel.server_name = server["name"]
		panel.required = server["required"]

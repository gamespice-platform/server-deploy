## When a booting host starts listening, and how a boot that cannot listen dies.
##
## The first game and its module load on the main thread, for longer than a client's connect timeout,
## so the server's listener stays closed until they are in.
class_name TmcBootListener
extends RefCounted

## True while the host's game module is loading: [method open] waits for it.
var module_loading: bool = false

## The host node (tmc_host.gd), untyped like [TmcAddonAnnounce]'s: it has no class_name.
var _host = null


func _init(host: Node) -> void:
	_host = host


## Before `boot()`. set(), because a gs-server older than API level 26 has no such property
## and listens during boot() as it always did.
func defer() -> void:
	_host.server.set("defer_listen", true)


## Opens what [method defer] left closed. False once the boot has been given up on.
func open() -> bool:
	while module_loading:
		await _host.get_tree().process_frame

	if not _host.server.has_method("open_listener"):
		return true

	var opened: GSResult = _host.server.call("open_listener")

	if not opened.ok:
		die(str(opened.error))

	return opened.ok


## Dies with the exit code a failed boot or listen asks for.
## "Already in use" is the common one and a *port* failure, not a configuration one: treating it as a misconfiguration would stop retrying,
## and the usual cause is the previous instance not having exited yet.
func die(error: String) -> void:
	var why := error.to_lower()
	var port := why.contains("bind") or why.contains("already in use") or why.contains("listening")

	_host._die(_host.EXIT_PORT if port else _host.EXIT_CONFIG, error)

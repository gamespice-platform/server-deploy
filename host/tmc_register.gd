extends RefCounted
## The dedicated host's half of `sv_register_tmc`. The registration client is GameSpice Server Query's
## `register/gs_tmc_register.gd`, shared with a native game's self-hosted server. No `class_name`: preload it.

## Loaded by path: a GameSpice Server Query older than the client still boots, and says why it is not listed.
const CLIENT := "res://addons/gs_server_query/register/gs_tmc_register.gd"


## A registration client under [param owner] for [param server], idle until the cvar is on.
static func attach(owner: Node, server: GSServer, auth: GSAuthServer, public_address: String) -> void:
	if not ResourceLoader.exists(CLIENT):
		_say_missing(server.console.find_cvar("sv_register_tmc") if server.console != null else null)
		return

	var site := auth.config.backbone_url if auth != null and auth.config != null else GSAuthConfig.new().backbone_url
	(load(CLIENT) as GDScript).call(&"attach", owner, server, site, public_address)


## Only for an operator who asked to be listed: every other server boots without a word about it.
static func _say_missing(cvar: GSConVar) -> void:
	if cvar == null:
		return

	var say := func(_old: String, _new: String) -> void:
		if cvar.get_bool():
			GSLog.warn("tmc.register", "sv_register_tmc needs a newer gs-server-query", {"missing": CLIENT})

	cvar.changed.connect(say)
	say.call("", "")


## The start menu's self-host arguments: the transport, and a join password read from a file (never argv) that is gone once read.
static func apply_args(server_config: Object, transport: String, password_file: String) -> void:
	if transport != "":
		server_config.set("transport_mode", transport)

	if password_file != "" and FileAccess.file_exists(password_file):
		server_config.set("password", FileAccess.get_file_as_string(password_file).trim_suffix("\n"))
		DirAccess.remove_absolute(password_file)

extends Node
## The start menu's shell side and the site registration: every script loads, the real shell opens the
## menu, and a self-host's arguments arrive. No script is named at parse time, so one that does not
## parse fails a check and the run still ends.

const SCRIPTS: PackedStringArray = [
	"res://client/shell.gd", "res://client/tmc_shell_start.gd",
	"res://host/tmc_register.gd", "res://host/tmc_content_lists.gd", "res://host/tmc_host.gd"]
const PASSWORD := "user://start_menu_shell_password"
## Seconds before the run is called stuck.
const LIMIT := 90.0

var _passed := 0
var _failed := 0


func _ready() -> void:
	get_tree().create_timer(LIMIT).timeout.connect(func() -> void:
		print("ERROR: start menu shell check did not finish in %d s" % int(LIMIT))
		get_tree().quit(1))
	_run.call_deferred()


func _run() -> void:
	print("gs-server-deploy: the start menu in the shell")
	var all_loaded := true
	for path in SCRIPTS:
		var script := load(path) as GDScript
		var ok := script != null and script.can_instantiate()
		all_loaded = all_loaded and ok
		_check(ok, "%s loads" % path)
	if all_loaded:
		_test_arguments()
		await _test_shell()
	print("\n%d passed, %d failed" % [_passed, _failed])
	get_tree().quit(1 if _failed > 0 or _passed == 0 else 0)


func _test_arguments() -> void:
	var file := FileAccess.open(PASSWORD, FileAccess.WRITE)
	file.store_string(" pass word \n")
	file.close()
	var config := GSServerConfig.new()
	(load("res://host/tmc_register.gd") as GDScript).call(&"apply_args", config, "enet", PASSWORD)
	_check(config.transport_mode == "enet", "the transport argument arrives")
	_check(config.password == " pass word ", "the password arrives as typed")
	_check(not FileAccess.file_exists(PASSWORD), "the password file is gone once read")


func _test_shell() -> void:
	var shell := (load("res://client/shell.tscn") as PackedScene).instantiate()
	add_child(shell)
	for frame in 10:
		await get_tree().process_frame
	var start: RefCounted = shell.get(&"_start_menu")
	var menu: Control = start.get(&"menu") if start != null else null
	_check(menu != null, "the shell opens the start menu")
	if menu == null:
		return
	_check(menu.is_visible_in_tree(), "the start menu is on screen")
	for asked: StringName in [&"join_requested", &"solo_requested", &"exit_requested", &"sign_in_requested"]:
		_check(menu.has_signal(asked) and not menu.get_signal_connection_list(asked).is_empty(), "%s is answered" % asked)
	for id: String in ["home", "play", "browser", "settings", "credits"]:
		menu.call(&"open_page", id)
		await get_tree().process_frame
		_check(str(menu.call(&"current_page")) == ("" if id == "home" else id), "%s opens in the shell" % id)
	var over: Node = menu.get_parent()
	shell.call(&"_fail", "a solo start that failed", false)
	await get_tree().process_frame
	_check(over.get_node_or_null(^"JoinFailed") == null, "a failed solo start raises no join panel")
	shell.call(&"_fail", "a join that failed")
	await get_tree().process_frame
	_check(over.get_node_or_null(^"JoinFailed") != null, "a failed join raises the join panel")
	shell.queue_free()
	await get_tree().process_frame


func _check(ok: bool, what: String) -> void:
	if ok:
		_passed += 1
	else:
		_failed += 1
	print("  %s %s" % ["ok  " if ok else "FAIL", what])

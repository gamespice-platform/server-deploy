class_name TmcTrailLink
extends GSSimTmcTrailLink

## The shell's half of GameSpice Trail: fetches the server's trail pack before the join, carries wear requests on the link's envelope, draws ribbons on figures (downloading a catalog trail's image the first time it is seen) and adds a Trails page to the game's menu.
## Every GameSpice Trail and GameSpice Game class is reached by name, so a shell built without GameSpice Trail parses and simply has no trails.

const CHANNEL := "tmc.trail"
const CLASSES := ["GSTrailRegistry", "GSTrailClient", "GSTrailEnvelope", "GSTrailMenu", "GSTrailBackendHttp", "GSTrailBackendStub"]
const GAME_CLIENT := &"gs_game_client"
const STUB_SAVE := "user://trail_store.json"

## func() -> String: the site's base url, "" offline.
var site_fn: Callable = Callable()
## func() -> String: the signed-in player's site token.
var token_fn: Callable = Callable()
## func() -> Object: the shell's GSCloudClient, made on demand.
var cloud_fn: Callable = Callable()

var registry: RefCounted = null
var client: RefCounted = null
var backend: RefCounted = null
var _menu: Object = null
var _screen: WeakRef = null
var _services_script := GSRegistry
var _menu_script: Script = null
var _tick := 0.0


## The script for a global `class_name`, or null; TmcRadio is host-only and absent from the web export.
static func _script_named(class_name_: String) -> Script:
	for entry in ProjectSettings.get_global_class_list():
		if str(entry.get("class", "")) == class_name_:
			return load(str(entry.get("path", ""))) as Script
	return null


static func available() -> bool:
	for c in CLASSES:
		if _script_named(c) == null:
			return false
	return true


func _ready() -> void:
	if not available():
		set_process(false)
		return
	registry = _script_named("GSTrailRegistry").new()
	client = _script_named("GSTrailClient").new()
	client.registry = registry
	_menu_script = _script_named("GSTrailMenu")
	client.node_for = _figure
	if &"image_fn" in client:
		var http := GSHttp.new()
		http.name = "TrailImages"
		add_child(http)
		client.image_fn = func(url: String, max_bytes: int) -> GSResult: return await http.get_bytes(url, {}, max_bytes)  # hot-script: hook callback for events, setup or a script override, not on a traced tick path. Per-tick work here: WRITE IT IN RUST.
	client.changed.connect(func(_actor: int, _id: String) -> void:
		var screen: Object = _screen.get_ref() if _screen != null else null
		if screen != null:
			screen.server_changed())


## Adds the pack fetch to [param prejoin]'s extra steps; a failed fetch is a warning, never a failed join.
func before_join(prejoin: Object) -> void:
	if client == null or not (&"extra_steps" in prejoin):
		return
	var steps: Array = prejoin.get(&"extra_steps")
	steps.append(func(rules: Dictionary) -> GSResult:
		var cloud: Object = cloud_fn.call() if cloud_fn.is_valid() else null
		if cloud == null:
			return GSResult.success(0)
		return await client.fetch_pack(cloud, rules))


## Routes the trail kind through [param link]; call before the link is added (its credentials advertise the kind).
func attach(link: Object) -> void:
	if client != null:
		GSLog.result(CHANNEL, "trail envelope", _script_named("GSTrailEnvelope").attach(link, client))


## Back to no wearers and no page when the game is left.
func reset() -> void:
	if client != null:
		client.worn.clear()
	_menu = null


func _setup(screen: Object) -> void:
	screen.bind(registry, _backend())
	screen.request_fn = func(id: String) -> GSResult: return client.request(id)
	screen.worn_fn = func() -> String: return str(client.worn.get(multiplayer.get_unique_id(), "")) if multiplayer.has_multiplayer_peer() else ""
	_screen = weakref(screen)
	screen.refresh()


## The site's store when the shell knows the site, else a local stub so the page still works offline.
func _backend() -> RefCounted:
	if backend != null:
		return backend
	var site := str(site_fn.call()) if site_fn.is_valid() else ""
	if not site.is_empty():
		backend = _script_named("GSTrailBackendHttp").call(&"make", self, site, token_fn)
	else:
		backend = _script_named("GSTrailBackendStub").call(&"from_registry", registry, 1000, get_tree())
		backend.save_path = STUB_SAVE
		backend.load_state()
	GSLog.debug(CHANNEL, "trail store", {"site": site, "stub": site.is_empty()})
	return backend


static func _has_static(script: Script, method: StringName) -> bool:
	for m in script.get_script_method_list():
		if StringName(m.get("name", "")) == method:
			return true
	return false

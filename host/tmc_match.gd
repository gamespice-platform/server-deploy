class_name TmcMatch
extends RefCounted

## The [GSMatch] being played. Games build theirs with [member GSMatch.register_service] off (a
## listen server holds two), so [GSRegistry] never has it; this sees it enter the tree.

static var _latest: WeakRef = null


## Idempotent. A match already in the tree is found too.
# hot-script: rules runs when a host panel, vote, party or score board is asked for. Per-tick work here: WRITE IT IN RUST.
static func follow(tree: SceneTree) -> void:
	if tree == null or tree.node_added.is_connected(_on_node_added):
		return
	tree.node_added.connect(_on_node_added)
	for node in tree.root.find_children("*", "", true, false):
		_on_node_added(node)


## The newest match still in the tree, or null.
# hot-script: rules runs when a host panel, vote, party or score board is asked for. Per-tick work here: WRITE IT IN RUST.
static func current() -> GSMatch:
	var found := _latest.get_ref() as GSMatch if _latest != null else null
	return found if found != null and found.is_inside_tree() else null


static func _on_node_added(node: Node) -> void:
	if node is GSMatch:
		_latest = weakref(node)

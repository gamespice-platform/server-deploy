class_name TmcLoadingLook
extends RefCounted

## How [TmcLoadingScreen] is drawn: the near-black and sky blue of the in-game menus, the
## shared UI face, a thin glowing bar with its percentage, over the server's picture.

const BG := Color(0.043, 0.051, 0.067)
const ACCENT := Color(0.36, 0.78, 1.0)
const INK := Color(0.93, 0.95, 0.98)
const MUTED := Color(0.62, 0.67, 0.75)
const DIM := Color(0.553, 0.596, 0.671)

## gs-core's Inter. Loaded by path, so a shell whose pinned gs-core has no font still runs.
const FONT_PATH := "res://addons/gs_core/fonts/InterVariable.ttf"

static var _faces: Dictionary = {}


## The UI face at [param weight], or the engine's own made as heavy where Inter is absent.
static func face(weight: int = 400) -> Font:
	if _faces.has(weight):
		return _faces[weight]
	var base: Font = null
	if ResourceLoader.exists(FONT_PATH):
		base = load(FONT_PATH) as Font
	elif FileAccess.file_exists(FONT_PATH):
		var raw := FontFile.new()
		if raw.load_dynamic_font(FONT_PATH) == OK:
			base = raw
	var out: FontVariation
	if base == null:
		out = TmcShellStyle.bold(0.6 if weight >= 600 else 0.0)
	else:
		out = FontVariation.new()
		out.base_font = base
		var server := TextServerManager.get_primary_interface()
		out.variation_opentype = {server.name_to_tag("wght"): weight}
		out.opentype_features = {server.name_to_tag("tnum"): 1}
	_faces[weight] = out
	return out


## Builds [param screen]'s nodes and hands them to it.
static func build(screen: TmcLoadingScreen) -> void:
	var root := Control.new()
	root.name = "LoadingScreen"
	root.set_anchors_preset(Control.PRESET_FULL_RECT)  # offsets of a new Control are already 0
	# Takes the mouse while it is up: a click on a screen that says "loading" is not a shot.
	root.mouse_filter = Control.MOUSE_FILTER_STOP
	var theme := TmcShellStyle.theme()
	theme.default_font = face(400)
	root.theme = theme
	screen._root = root
	screen.add_child(root)

	screen._backdrop = ColorRect.new()
	screen._backdrop.color = BG
	_fill(root, screen._backdrop)
	_fill(root, _wash(Vector2(0.5, 0.0), Vector2(0.5, 0.8), Color(ACCENT, 0.12), Color(ACCENT, 0.0), true))

	screen._image = TextureRect.new()
	screen._image.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	screen._image.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	_fill(root, screen._image)

	# Darker toward the bottom, where the text is: a bright screenshot behind white text is
	# white text nobody can read, and the owner's picture is not ours to choose.
	_fill(root, _wash(Vector2(0, 0.28), Vector2(0, 0.95), Color(BG, 0.0), Color(BG, 0.96), false))
	_build_words(screen)
	_build_hint(screen)

	# Which client this is, for a bug report that says "the loading screen" and nothing else.
	screen._version = TmcShellVersion.add_corner_label(root)
	screen._powered_by = TmcPoweredBy.add_to(root, screen.site_url)
	screen._identity.build_footer(root)
	screen._sync_identity()


## The identity, title, tip, status and bar along the bottom left.
static func _build_words(screen: TmcLoadingScreen) -> void:
	var bottom := MarginContainer.new()
	bottom.anchor_right = 1.0
	bottom.anchor_top = 1.0
	bottom.anchor_bottom = 1.0
	bottom.offset_top = -250.0
	bottom.grow_vertical = Control.GROW_DIRECTION_BEGIN
	for side in ["left", "right"]:
		bottom.add_theme_constant_override("margin_" + side, 48)
	bottom.add_theme_constant_override("margin_bottom", 44)
	bottom.mouse_filter = Control.MOUSE_FILTER_IGNORE
	screen._root.add_child(bottom)
	screen._block = bottom

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	box.alignment = BoxContainer.ALIGNMENT_END
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bottom.add_child(box)

	screen._identity.build_header(box)
	box.add_child(_gap(6.0))

	var eyebrow := _text(12, ACCENT, 700)
	eyebrow.text = "LOADING"
	box.add_child(eyebrow)

	screen._title = _text(26, INK, 600)
	box.add_child(screen._title)
	# The eyebrow labels the title; with none under it, the status line already says it.
	screen._title.visibility_changed.connect(func() -> void: eyebrow.visible = screen._title.visible)

	screen._tip = _text(15, MUTED, 400)
	screen._tip.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(screen._tip)
	box.add_child(_gap(8.0))

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 16)
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_child(row)
	screen._status = _text(15, INK, 500)
	screen._status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(screen._status)
	var percent := _text(15, ACCENT, 600)
	percent.name = "Percent"
	row.add_child(percent)

	var bar := ProgressBar.new()
	bar.show_percentage = false
	bar.custom_minimum_size = Vector2(0.0, 4.0)
	var fill := _pill(ACCENT)
	fill.shadow_color = Color(ACCENT, 0.5)
	fill.shadow_size = 7
	bar.add_theme_stylebox_override("fill", fill)
	bar.add_theme_stylebox_override("background", _pill(Color(1.0, 1.0, 1.0, 0.09)))
	# A redraw follows both a new value and a turn to indeterminate; only the first signals.
	bar.draw.connect(func() -> void:
		var text := "" if ("indeterminate" in bar and bar.indeterminate) else "%d%%" % roundi(bar.value)
		if percent.text != text:
			percent.text = text)
	screen._bar = bar
	box.add_child(bar)

	screen._detail = _text(12, DIM, 400)
	box.add_child(screen._detail)


## The corner label naming the music key.
static func _build_hint(screen: TmcLoadingScreen) -> void:
	var hint := _text(12, MUTED, 500)
	hint.anchor_left = 1.0
	hint.anchor_right = 1.0
	hint.offset_left = -220.0
	hint.offset_right = -24.0
	hint.offset_top = 20.0
	hint.offset_bottom = 44.0
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	screen._hint = hint
	screen._root.add_child(hint)


static func _text(size: int, color: Color, weight: int) -> Label:
	var label := Label.new()
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", color)
	label.add_theme_font_override("font", face(weight))
	return label


static func _gap(height: float) -> Control:
	var gap := Control.new()
	gap.custom_minimum_size = Vector2(0.0, height)
	gap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return gap


static func _pill(color: Color) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = color
	box.set_corner_radius_all(4)
	return box


## A gradient over the whole screen, from [param from] to [param to] in its own 0..1.
static func _wash(from: Vector2, to: Vector2, start: Color, end: Color, radial: bool) -> TextureRect:
	var gradient := Gradient.new()
	gradient.set_color(0, start)
	gradient.set_color(1, end)
	var texture := GradientTexture2D.new()
	texture.gradient = gradient
	texture.fill = GradientTexture2D.FILL_RADIAL if radial else GradientTexture2D.FILL_LINEAR
	texture.fill_from = from
	texture.fill_to = to
	var rect := TextureRect.new()
	rect.texture = texture
	rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	rect.stretch_mode = TextureRect.STRETCH_SCALE
	return rect


static func _fill(parent: Control, child: Control) -> void:
	child.mouse_filter = Control.MOUSE_FILTER_IGNORE
	TmcLoadingScreen._full(child)
	parent.add_child(child)

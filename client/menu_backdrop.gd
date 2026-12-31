@tool
class_name MenuBackdrop
extends GSSimTmcMenuBackdrop

## The backdrop behind the shell's menu: GameSpice's dark, warmed by two slow glows in the
## flame's colours, with embers rising through it. All drawn here, a handful of rects a
## frame and no textures beyond three gradients, and only while the menu shows.

## The base colour, below everything (the site's `--bg`).
var space := TmcShellStyle.BG

## The wash up from the bottom edge, fading out upwards: the fire the embers rise from.
var wash_top := Color(TmcShellStyle.FLAME_DEEP, 0.38)

## The glow behind the card, which is what lifts it off the dark.
var glow := Color(TmcShellStyle.ACCENT, 0.22)

## The second glow, gold, drifting slowly around the upper left.
var glow_hot := Color(TmcShellStyle.FLAME_HOT, 0.10)

## How dark the corners go.
var vignette := Color(0.0, 0.0, 0.0, 0.6)

## How many embers rise at once. 0 draws none.
var embers := 46

## How fast an ember rises, in canvas pixels per second, before its own variation.
var ember_speed := 26.0

var _time := 0.0
var _wash: GradientTexture2D = null
var _radial: GradientTexture2D = null


func _ready() -> void:
	# ANCHORS AND OFFSETS, not anchors alone.
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	# The sky is scenery. Every press belongs to whatever is in front of it.
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_wash = _linear()
	_radial = _radial_fade()
	_vignette_texture()


## Top-down fade, white to transparent. Tinted by the `modulate` passed at draw time, so
## one texture serves any colour.
func _linear() -> GradientTexture2D:
	var gradient := Gradient.new()
	gradient.set_color(0, Color(1, 1, 1, 1))
	gradient.set_color(1, Color(1, 1, 1, 0))

	var tex := GradientTexture2D.new()
	tex.gradient = gradient
	tex.width = 4
	tex.height = 256
	tex.fill_from = Vector2(0, 0)
	tex.fill_to = Vector2(0, 1)
	return tex


## Bright in the middle, transparent at the edge.
func _radial_fade() -> GradientTexture2D:
	var gradient := Gradient.new()
	gradient.set_color(0, Color(1, 1, 1, 1))
	gradient.set_color(1, Color(1, 1, 1, 0))
	# Pulled in so the falloff is soft rather than a disc with a fuzzy rim.
	gradient.add_point(0.45, Color(1, 1, 1, 0.35))

	var tex := GradientTexture2D.new()
	tex.gradient = gradient
	tex.width = 256
	tex.height = 256
	tex.fill = GradientTexture2D.FILL_RADIAL
	tex.fill_from = Vector2(0.5, 0.5)
	tex.fill_to = Vector2(1.0, 0.5)
	return tex


var _vignette: GradientTexture2D = null


## The inverse of [method _radial_fade]: clear in the middle, solid at the corners.
func _vignette_texture() -> GradientTexture2D:
	if _vignette != null:
		return _vignette

	var gradient := Gradient.new()
	gradient.set_color(0, Color(1, 1, 1, 0))
	gradient.set_color(1, Color(1, 1, 1, 1))
	gradient.add_point(0.55, Color(1, 1, 1, 0.10))

	_vignette = GradientTexture2D.new()
	_vignette.gradient = gradient
	_vignette.width = 256
	_vignette.height = 256
	_vignette.fill = GradientTexture2D.FILL_RADIAL
	_vignette.fill_from = Vector2(0.5, 0.5)
	_vignette.fill_to = Vector2(1.0, 0.5)
	return _vignette

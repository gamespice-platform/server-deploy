@tool
extends GSSimTmcAvatarPart

## One avatar part, drawn rather than modelled.

## What to draw. A string rather than an enum because it crosses a pack boundary and an
## enum's numbering is a thing two versions of a file can disagree about.
@export var shape: String = "pip"

## Filled in from the avatar document's colour channels by [method hungry_dress].
@export var tint_a: Color = Color(0.90, 0.92, 0.96)
@export var tint_b: Color = Color(0.14, 0.15, 0.19)

## Radius the part is drawn at, in world units. The monster sets it as it grows.
@export_range(2.0, 400.0, 0.5) var unit: float = 18.0



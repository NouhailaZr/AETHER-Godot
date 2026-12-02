extends MeshInstance3D
class_name OrbitTrace

const TRACE_COLOR := Color(1.0, 0.15, 0.15, 0.9)
const TRACE_LAYER := 12 ## rendering layer (1-20): not seen by the nucleus mini camera
const TRACE_DAYS := 30.0 ## time span on each side of the observed epoch [days]
const SAMPLES_PER_SIDE := 120
const ARROW_DISTANCE := 0.3 ## arrow tip distance from the nucleus [fraction of the visible area]
const ARROW_SIZE := 0.035 ## arrowhead length [fraction of the visible area]

var _button: Button
var _last_key := ""


func _ready() -> void:
	top_level = true # stays still while the nucleus rotates
	global_transform = Transform3D.IDENTITY
	layers = 1 << (TRACE_LAYER - 1)
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	visible = false
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.albedo_color = TRACE_COLOR
	material_override = material
	mesh = ImmediateMesh.new()
	call_deferred("_connect_button")


## "Orbit" button of the bottom bar (OrbitTraceBtn in hud.tscn, Model tab).
func _connect_button() -> void:
	_button = get_node_or_null("/root/Hud/Body/TabButtons/OrbitTraceBtn") as Button
	if _button:
		_button.pressed.connect(_on_button_pressed)


func _on_button_pressed() -> void:
	visible = not visible
	_button.text = "Orbit: On" if visible else "Orbit: Off"
	_last_key = ""


func _process(_delta: float) -> void:
	if not visible:
		return
	if not Astro.has_scene():
		(mesh as ImmediateMesh).clear_surfaces()
		_last_key = ""
		return
	# rebuild only when the date or the scene scale change
	var comet_pos: PackedFloat64Array = Astro.scene["comet_emit"]
	var key := "%.12f %.12f %.12f %f %f" % [comet_pos[0], comet_pos[1], comet_pos[2], Util.scale, Util.visible_area]
	if key != _last_key:
		_last_key = key
		_rebuild(comet_pos, Astro.scene["comet_vel"])


## Positions around the observed epoch, denser near the nucleus.
func _rebuild(comet_pos: PackedFloat64Array, comet_vel: PackedFloat64Array) -> void:
	var offsets := PackedFloat64Array()
	var dt_min := 1.0 / 1440.0
	for i in range(SAMPLES_PER_SIDE, 0, -1):
		offsets.append(-dt_min * pow(TRACE_DAYS / dt_min, float(i - 1) / (SAMPLES_PER_SIDE - 1)))
	offsets.append(0.0)
	for i in range(1, SAMPLES_PER_SIDE + 1):
		offsets.append(dt_min * pow(TRACE_DAYS / dt_min, float(i - 1) / (SAMPLES_PER_SIDE - 1)))
	var los: Vector3 = Astro.scene["los"]
	var points := PackedVector3Array()
	for dt in offsets:
		var pos: PackedFloat64Array = comet_pos
		if dt != 0.0:
			pos = Astro.propagate(comet_pos, comet_vel, dt, Astro.GM_SUN)[0]
		var p := Astro.au_to_scene(Astro.v_sub(pos, comet_pos))
		points.append(p - los * p.dot(los)) # projection on the sky plane
	var im := mesh as ImmediateMesh
	im.clear_surfaces()
	im.surface_begin(Mesh.PRIMITIVE_LINE_STRIP)
	for p in points:
		im.surface_add_vertex(p)
	im.surface_end()
	_add_arrow(im, points, los)


## Arrowhead in the direction of motion.
func _add_arrow(im: ImmediateMesh, points: PackedVector3Array, los: Vector3) -> void:
	var view := maxf(Util.visible_area, 1e-6)
	var target := ARROW_DISTANCE * view
	for k in range(SAMPLES_PER_SIDE + 1, points.size()):
		if points[k].length() >= target:
			var dir := (points[k] - points[k - 1]).normalized()
			var tip := points[k].normalized() * target
			var side := los.cross(dir).normalized()
			var back := -dir * ARROW_SIZE * view
			var half := side * ARROW_SIZE * view * 0.45
			im.surface_begin(Mesh.PRIMITIVE_LINES)
			im.surface_add_vertex(tip)
			im.surface_add_vertex(tip + back + half)
			im.surface_add_vertex(tip)
			im.surface_add_vertex(tip + back - half)
			im.surface_end()
			return

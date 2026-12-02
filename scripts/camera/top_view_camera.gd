extends Camera3D

const TOP_VIEW_LAYER := 11 ## rendering layer (1-20) reserved to the top view
const TOP_VIEW_MASK := 1 << (TOP_VIEW_LAYER - 1)
const UNITS_PER_AU := 10.0 ## top-view scale: scene units per AU
const ORBIT_SAMPLES := 720
const ARC_STEP_DEG := 0.5 ## angular sampling of the date-range arc [deg]
const CAMERA_DISTANCE := 5000.0

## Symbol sizes as a fraction of the framed height (constant on screen)
const SUN_SCREEN_FRACTION := 0.022
const COMET_SIZE_SCALE := 0.7 ## comet size relative to a planet of scale 1 (like Mercury)

const PLANET_SCREEN_FRACTION := 0.009
## Duration of the animation of the whole date range [s] (Orbit tab)
var animation_seconds := 20.0

## Comet orbit: dark outside the date range, light along it
const COLOR_ORBIT := Color(0.137, 0.541, 0.639, 0.7) ## AetherTheme.ACCENT
const COLOR_ORBIT_DATES := Color(0.6, 0.95, 1.0, 1.0) ## arc of the Settings date range (light cyan)
const COLOR_PLANET_ORBIT := Color(0.55, 0.57, 0.6, 0.28) ## dark grey, barely visible
## Orientation references
const COLOR_SUN_LINE := Color(1.0, 0.95, 0.35, 0.7) ## Sun -> comet (yellow)
const COLOR_EARTH_LINE := Color(0.45, 0.65, 1.0, 0.6) ## Earth -> comet
const COLOR_PERIHELION := Color(1.0, 1.0, 1.0, 0.9)
const PERIHELION_SCREEN_FRACTION := 0.0035 ## radius of the perihelion dot
## Comet orbital plane: translucent, darker below the ecliptic
const COLOR_PLANE := Color(0.35, 0.55, 0.95, 0.12)
const COLOR_PLANE_BELOW := Color(0.12, 0.2, 0.45, 0.14)
const COLOR_NODES := Color(0.8, 0.8, 0.85, 0.45) ## line of nodes
const COLOR_MOTION := Color(0.6, 0.95, 1.0, 0.95) ## direction of motion arrow
const MOTION_ARROW_SCREEN_FRACTION := 0.06 ## arrow length as a fraction of the framed height
## Star background (top view only)
const STAR_COUNT := 1400 ## faint stars (1 px)
const STAR_COUNT_BRIGHT := 175 ## bright stars (2 px)
const STAR_SEED := 20241002
## Planet rotation poles (RA, Dec, IAU)
const PLANET_POLES := {
	"Mercury": Vector2(281.01, 61.45), "Venus": Vector2(272.76, 67.16),
	"Earth": Vector2(0.0, 90.0), "Mars": Vector2(317.68, 52.89),
	"Jupiter": Vector2(268.06, 64.50), "Saturn": Vector2(40.59, 83.54),
	"Uranus": Vector2(257.31, -15.18), "Neptune": Vector2(299.36, 43.46),
}
## Saturn rings: inner and outer radius in Saturn radii (inner C ring - outer A ring)
const SATURN_RING_INNER := 1.239
const SATURN_RING_OUTER := 2.270
const SATURN_RING_TEXTURE := "res://Planet_Textures/8k_saturn_ring_alpha.png"
const EARTH_INDEX := 2 ## index of the Earth in Astro.PLANETS
const SYNC_INTERVAL := 0.1 ## seconds between two updates of the selected date during the animation

@export var sensitivity: float = 0.005 ## mouse rotation sensitivity
@export var zoom_step: float = 1.15 ## zoom factor per wheel step
@export var enabled: bool = false

@onready var sun_mesh: MeshInstance3D = $"../SunMesh"
@onready var top_view_light: OmniLight3D = $"../SunMesh/TopViewLight"

var _root: Node3D ## container of all the top-view objects
var _comet_orbit: MeshInstance3D
var _comet_plane: MeshInstance3D
var _comet_plane_below: MeshInstance3D
var _perihelion_label: Label3D
var _nodes_line: MeshInstance3D
var _motion_arrow: MeshInstance3D
var _sun_line: MeshInstance3D
var _earth_line: MeshInstance3D
var _perihelion_marker: MeshInstance3D
var _stars: Node3D
var _overlay: TopViewOverlay
var _comet_dates_arc: MeshInstance3D
var _comet_marker: Node3D
var _comet_base_scale := Vector3.ONE
var _comet_label: Label3D
var _comet_is_custom := false
var _planet_orbits: Array[MeshInstance3D] = []
var _planet_markers: Array[Node3D] = []
var _planet_base_scales: Array[Vector3] = []
var _user_bodies: Node3D = null ## user-made "TopViewPlanets" node (optional)
var _labels_on := true

# Animation (SIM/PAUSE/STOP/INST in top view)
enum AnimState { STOPPED, PLAYING, PAUSED }
var _anim_state: AnimState = AnimState.STOPPED
var _anim_jd: float = 0.0
var _anim_active := false ## true when the view shows the animation epoch (not the selected date)
var _jd_start: float = 0.0
var _jd_end: float = 0.0
var _entry_jds: PackedFloat64Array = PackedFloat64Array()
var _entry_states: Array = [] ## comet [pos, vel] for every ephemeris row
var _syncing := false ## true while the top view itself changes the selected date
var _sync_timer := 0.0
var _last_synced_index := -1

var _azimuth: float = 0.0
var _elevation: float = PI / 2.0 ## 90° = from above (north ecliptic pole)
var _default_size: float = 60.0
var _is_dragging: bool = false
var _orbit_key: String = "" ## to rebuild the orbit only when the comet changes
var _hidden_overlays: Array[CanvasItem] = []


func _ready() -> void:
	add_to_group("top_view_camera")
	add_to_group("rotating_camera") # receives refresh_camera_transform() when the date changes
	cull_mask = TOP_VIEW_MASK
	projection = PROJECTION_ORTHOGONAL
	far = CAMERA_DISTANCE * 4.0
	_build_scene()
	_set_top_view_visible(false)


#region Object construction
func _build_scene() -> void:
	_root = Node3D.new()
	_root.name = "TopViewObjects"
	get_parent().add_child.call_deferred(_root)

	_comet_orbit = _make_line_mesh(COLOR_ORBIT)
	_comet_dates_arc = _make_line_mesh(COLOR_ORBIT_DATES)
	_sun_line = _make_line_mesh(COLOR_SUN_LINE)
	_earth_line = _make_line_mesh(COLOR_EARTH_LINE)
	_comet_plane = _make_plane_mesh(COLOR_PLANE)
	_comet_plane_below = _make_plane_mesh(COLOR_PLANE_BELOW)
	_perihelion_marker = _make_perihelion_marker()
	_perihelion_label = _make_label("P", COLOR_PERIHELION)
	_perihelion_label.font_size = 22
	_perihelion_label.offset = Vector2(0, 18)
	_nodes_line = _make_line_mesh(COLOR_NODES)
	_motion_arrow = _make_motion_arrow()
	_build_star_background()
	_build_overlay()

	_user_bodies = get_parent().get_node_or_null("TopViewPlanets") as Node3D
	if _user_bodies:
		_set_layers_recursive(_user_bodies)
	for i in range(Astro.PLANETS.size()):
		var col: Color = Astro.PLANETS[i]["color"]
		var planet_name := str(Astro.PLANETS[i]["name"])
		_planet_orbits.append(_make_line_mesh(COLOR_PLANET_ORBIT))
		var custom: Node3D = (_user_bodies.get_node_or_null(planet_name) as Node3D) if _user_bodies else null
		var marker: Node3D = custom if custom else _make_sphere(col)
		_planet_markers.append(marker)
		_planet_base_scales.append(marker.scale if custom else Vector3.ONE)

	# Real rotation axes and Saturn rings
	for i in range(Astro.PLANETS.size()):
		var pole_radec: Vector2 = PLANET_POLES.get(str(Astro.PLANETS[i]["name"]), Vector2(0.0, 90.0))
		var pole := Astro.pole_godot(pole_radec.x, pole_radec.y)
		_planet_markers[i].quaternion = Quaternion(Vector3.UP, pole)
		if str(Astro.PLANETS[i]["name"]) == "Saturn":
			_setup_saturn_rings(_planet_markers[i])

	var custom_comet: Node3D = (_user_bodies.get_node_or_null("Comet") as Node3D) if _user_bodies else null
	_comet_marker = custom_comet if custom_comet else _make_sphere(Color(0.85, 0.85, 0.85))
	_comet_base_scale = custom_comet.scale if custom_comet else Vector3.ONE

	_comet_is_custom = custom_comet != null
	_comet_label = _make_label("Comet", Color(0.85, 1.0, 1.0))

	# Sun: the mesh made in the scene is reused, on the top-view layer only
	if sun_mesh:
		sun_mesh.layers = TOP_VIEW_MASK
		sun_mesh.position = Vector3.ZERO
		# The Sun contains the light: unshaded (user texture kept)
		var user_mat := sun_mesh.get_active_material(0) as BaseMaterial3D
		if user_mat and user_mat.albedo_texture:
			user_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		else:
			var sun_mat := StandardMaterial3D.new()
			sun_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			sun_mat.albedo_color = Color(1.0, 0.85, 0.3)
			sun_mesh.material_override = sun_mat
	# Top-view Sun light: it lights only the top-view objects
	if top_view_light:
		top_view_light.light_cull_mask = TOP_VIEW_MASK
		top_view_light.layers = TOP_VIEW_MASK
		top_view_light.omni_range = 1.0e6
		top_view_light.omni_attenuation = 0.0
		top_view_light.light_energy = 2.0
		top_view_light.shadow_enabled = false


func _set_layers_recursive(node: Node) -> void:
	if node is VisualInstance3D:
		node.layers = TOP_VIEW_MASK
	if node is GeometryInstance3D:
		node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	for child in node.get_children():
		_set_layers_recursive(child)


## Saturn rings in the equatorial plane (uses "SaturnRings" if it exists).
func _setup_saturn_rings(saturn: Node3D) -> void:
	var rings := saturn.get_node_or_null("SaturnRings") as MeshInstance3D
	if rings == null:
		rings = MeshInstance3D.new()
		rings.name = "SaturnRings"
		saturn.add_child(rings)
	var r := _unit_radius(saturn)
	if rings.mesh == null:
		rings.mesh = _make_ring_mesh(SATURN_RING_INNER * r, SATURN_RING_OUTER * r, 160)
	if rings.material_override == null and rings.get_surface_override_material(0) == null:
		var mat := StandardMaterial3D.new()
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.cull_mode = BaseMaterial3D.CULL_DISABLED # visible from above and below
		if ResourceLoader.exists(SATURN_RING_TEXTURE):
			mat.albedo_texture = load(SATURN_RING_TEXTURE)
		else:
			mat.albedo_color = Color(0.85, 0.78, 0.6, 0.7)
		rings.material_override = mat
	rings.layers = TOP_VIEW_MASK
	rings.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


## Ring mesh in the XZ plane, radial UV for the ring texture.
func _make_ring_mesh(inner: float, outer: float, segments: int) -> ArrayMesh:
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var indices := PackedInt32Array()
	for k in range(segments + 1):
		var t := TAU * k / segments
		var dir := Vector3(cos(t), 0.0, sin(t))
		verts.append(dir * inner)
		verts.append(dir * outer)
		normals.append(Vector3.UP)
		normals.append(Vector3.UP)
		uvs.append(Vector2(0.0, 0.5))
		uvs.append(Vector2(1.0, 0.5))
		if k < segments:
			var a := 2 * k
			indices.append_array(PackedInt32Array([a, a + 1, a + 2, a + 1, a + 3, a + 2]))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


func _make_line_mesh(color: Color) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = ImmediateMesh.new()
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.albedo_color = color
	mi.material_override = mat
	mi.layers = TOP_VIEW_MASK
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_root.add_child(mi)
	return mi


## Perihelion dot (the "P" label goes above it).
func _make_perihelion_marker() -> MeshInstance3D:
	var mi := _make_sphere(COLOR_PERIHELION)
	var mat := mi.material_override as StandardMaterial3D
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	return mi


## Unit arrow along local +X (direction of motion).
func _make_motion_arrow() -> MeshInstance3D:
	var mi := _make_line_mesh(COLOR_MOTION)
	_fill_lines(mi, PackedVector3Array([
		Vector3(0.15, 0, 0), Vector3(1, 0, 0),
		Vector3(1, 0, 0), Vector3(0.75, 0, 0.14),
		Vector3(1, 0, 0), Vector3(0.75, 0, -0.14)]))
	return mi


## Translucent surface (triangles), visible from both sides.
func _make_plane_mesh(color: Color) -> MeshInstance3D:
	var mi := _make_line_mesh(color)
	var mat := mi.material_override as StandardMaterial3D
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat.render_priority = -1 # drawn before the orbit lines
	return mi


## Random stars on a plane behind everything, fixed on screen.
func _build_star_background() -> void:
	_stars = Node3D.new()
	_stars.name = "TopViewStars"
	_stars.position = Vector3(0, 0, -CAMERA_DISTANCE * 3.0)
	add_child(_stars)
	var rng := RandomNumberGenerator.new()
	rng.seed = STAR_SEED
	for point_size: float in [1.0, 2.0]:
		var im := ImmediateMesh.new()
		im.surface_begin(Mesh.PRIMITIVE_POINTS)
		var count: int = STAR_COUNT if point_size < 1.5 else STAR_COUNT_BRIGHT
		for k in range(count):
			# mostly faint stars, a few bright ones
			var brightness := 0.25 + 0.75 * pow(rng.randf(), 3.0)
			im.surface_set_color(Color(brightness, brightness, brightness * rng.randf_range(0.9, 1.1)))
			# a square of side 1.5 frame heights covers panels up to 1.5:1
			im.surface_add_vertex(Vector3(rng.randf_range(-0.75, 0.75), rng.randf_range(-0.75, 0.75), 0.0))
		im.surface_end()
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.vertex_color_use_as_albedo = true
		mat.use_point_size = true
		mat.point_size = point_size
		var mi := MeshInstance3D.new()
		mi.mesh = im
		mi.material_override = mat
		mi.layers = TOP_VIEW_MASK
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_stars.add_child(mi)


## 2D overlay of the top view (legend and scale bar), drawn inside the viewport.
func _build_overlay() -> void:
	var layer := CanvasLayer.new()
	layer.name = "TopViewOverlay"
	get_parent().add_child.call_deferred(layer)
	_overlay = TopViewOverlay.new()
	_overlay.camera = self
	_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(_overlay)


func _make_sphere(color: Color) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var sphere := SphereMesh.new()
	sphere.radius = 1.0
	sphere.height = 2.0
	mi.mesh = sphere
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.roughness = 1.0
	mi.material_override = mat
	mi.layers = TOP_VIEW_MASK
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_root.add_child(mi)
	return mi


func _make_label(text_value: String, color: Color) -> Label3D:
	var label := Label3D.new()
	label.text = text_value
	label.modulate = color
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	label.fixed_size = true
	label.pixel_size = 0.0012
	label.font_size = 28
	label.no_depth_test = true
	label.layers = TOP_VIEW_MASK
	label.offset = Vector2(0, 26)
	_root.add_child(label)
	return label
#endregion


#region Activation
## Called by orbit_tab.gd
func enable_top_view(activate: bool) -> void:
	enabled = activate
	_is_dragging = false
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	_set_top_view_visible(activate)
	_set_standard_overlays_visible(not activate)
	var slider := _animation_slider()
	if activate:
		_anim_state = AnimState.STOPPED
		_anim_active = false
		if slider:
			slider.enter_top_view()
		_rebuild_orbits_if_needed()
		_update_dynamic_objects()
		_update_progress_from_selected()
		make_current()
		_update_camera_transform()
	else:
		# leaving during the animation, the reached date becomes the selected one
		if _anim_active:
			_sync_to_index(_nearest_index(_anim_jd))
		_anim_state = AnimState.STOPPED
		_anim_active = false
		if slider:
			slider.exit_top_view()
		for cam in get_tree().get_nodes_in_group("rotating_camera"):
			if cam is RotatingCamera:
				cam.make_current()
				cam.refresh_camera_transform()


func _set_top_view_visible(value: bool) -> void:
	if _root:
		_root.visible = value
	if sun_mesh:
		sun_mesh.visible = value
	if top_view_light:
		top_view_light.visible = value
	if _user_bodies:
		_user_bodies.visible = value
	if _stars:
		_stars.visible = value
	if _overlay:
		_overlay.visible = value


## Hides RA/Dec labels, ruler and CCD image in the top view; restores them on exit.
func _set_standard_overlays_visible(value: bool) -> void:
	var container := get_node_or_null("/root/Hud/Viewport/Panel/CoordinateGrid/AspectRatioContainer")
	if container == null:
		return
	var grid_sprite := container.get_node_or_null("Sprite2D") as CanvasItem
	if not value:
		_hidden_overlays.clear()
		for node_name: String in ["LabelControl", "OverlayImg"]:
			var item := container.get_node_or_null(node_name) as CanvasItem
			if item and item.visible:
				item.visible = false
				_hidden_overlays.append(item)
		if grid_sprite:
			grid_sprite.visible = true
	else:
		for item in _hidden_overlays:
			if is_instance_valid(item):
				item.visible = true
		_hidden_overlays.clear()
		# The RA/Dec labels tell whether the grid was on in the Earth view
		var ra_label := container.get_node_or_null("LabelControl/RACenterLabel") as CanvasItem
		if grid_sprite and ra_label:
			grid_sprite.visible = ra_label.visible


## Date or geometry changed: pauses the animation and shows the selected date.
func refresh_camera_transform() -> void:
	if not enabled:
		return
	_rebuild_orbits_if_needed()
	if _syncing:
		return # date change made by the top view itself
	if _anim_state == AnimState.PLAYING:
		_anim_state = AnimState.PAUSED
		var slider := _animation_slider()
		if slider:
			slider.orbit_paused_externally()
	_anim_active = false
	_update_dynamic_objects()
	_update_progress_from_selected()
#endregion


#region Orbits
var _orb_om := 0.0 ## orientation of the drawn comet orbit [deg] (see _rebuild_orbits_if_needed)
var _orb_w := 0.0
var _orb_incl := 0.0

func _rebuild_orbits_if_needed() -> void:
	if Util.jpl_data == null or Util.jpl_data.size() == 0:
		return
	var key := "%s|%s|%s|%s|%s|%s|%d|%s|%s" % [Util.ec, Util.qr, Util.tp, Util.om, Util.w, Util.incl,
		Util.jpl_data.size(), str(Util.jpl_data[0].get("date", "")),
		Astro.has_state_vectors(Util.jpl_data[int(Util.jpl_data.size() / 2.0)])]
	if key == _orbit_key:
		return
	_orbit_key = key

	# Initial orbit: osculating elements at the middle of the date range
	var mid_entry: Dictionary = Util.jpl_data[int(Util.jpl_data.size() / 2.0)]
	var el := {"e": Util.ec, "q": Util.qr, "om": Util.om, "w": Util.w, "incl": Util.incl}
	if Astro.has_state_vectors(mid_entry):
		var mid := Astro.entry_state(mid_entry)
		el = Astro.state_to_elements(mid["comet_pos"], mid["comet_vel"])
	# Draw the whole orbit, or only an arc for long-period/hyperbolic comets
	var max_r_dates := 0.0
	for entry: Dictionary in Util.jpl_data:
		max_r_dates = maxf(max_r_dates, float(entry.get("sun_distance_r", 0.0)))
	_r_draw_limit = maxf(4.0 * max_r_dates, 6.0)
	_drawn_elements = {}
	var r_draw := _draw_comet_orbit(el)

	# Comet state of every row (date arc and animation)
	_entry_jds = PackedFloat64Array()
	_entry_states.clear()
	for entry: Dictionary in Util.jpl_data:
		var st := Astro.entry_state(entry)
		_entry_jds.append(float(st["jd"]))
		_entry_states.append([st["comet_pos"], st["comet_vel"]])
	_jd_start = _entry_jds[0]
	_jd_end = _entry_jds[_entry_jds.size() - 1]

	# Date arc: one point every ARC_STEP_DEG around the Sun (smooth at perihelion)
	var arc := _comet_dates_arc.mesh as ImmediateMesh
	arc.clear_surfaces()
	if _jd_end > _jd_start:
		arc.surface_begin(Mesh.PRIMITIVE_LINE_STRIP)
		arc.surface_add_vertex(_au_to_view(_entry_states[0][0]))
		for k in range(1, _entry_jds.size()):
			var p0: PackedFloat64Array = _entry_states[k - 1][0]
			var p1: PackedFloat64Array = _entry_states[k][0]
			var swept := acos(clampf(Astro.v_dot(p0, p1) / (Astro.v_len(p0) * Astro.v_len(p1)), -1.0, 1.0))
			var n := clampi(ceili(rad_to_deg(swept) / ARC_STEP_DEG), 1, 200)
			for j in range(1, n + 1):
				var jd := _entry_jds[k - 1] + (_entry_jds[k] - _entry_jds[k - 1]) * j / n
				arc.surface_add_vertex(_au_to_view(_comet_position_at(jd)))
		arc.surface_end()

	# Planet orbits (elements at the start date)
	for i in range(Astro.PLANETS.size()):
		var po := _planet_orbits[i].mesh as ImmediateMesh
		po.clear_surfaces()
		po.surface_begin(Mesh.PRIMITIVE_LINE_STRIP)
		for k in range(361):
			po.surface_add_vertex(_au_to_view(Astro.planet_orbit_point(i, _jd_start, TAU * k / 360.0)))
		po.surface_end()

	# Default framing: the whole drawn orbit, Earth included
	_default_size = 2.3 * maxf(r_draw, 1.2) * UNITS_PER_AU
	size = _default_size


var _r_draw_limit := 6.0 ## farthest drawn distance for open or very long orbits [AU]
var _drawn_elements: Dictionary = {} ## elements of the drawn comet orbit
var _orb_rot: Array[PackedFloat64Array] = [] ## perifocal -> ecliptic rotation of the drawn orbit

## Draws orbit, plane, perihelion and line of nodes; returns the drawn distance [AU].
func _draw_comet_orbit(el: Dictionary) -> float:
	_drawn_elements = el
	var e: float = el["e"]
	var q: float = el["q"]
	_orb_om = el["om"]
	_orb_w = el["w"]
	_orb_incl = el["incl"]
	_orb_rot = Astro._perifocal_to_ecliptic(_orb_om, _orb_w, _orb_incl)
	var p := q * (1.0 + e)
	var r_draw := _r_draw_limit
	var nu_max := PI
	if e < 1.0:
		var aphelion := p / (1.0 - e)
		if aphelion > r_draw:
			nu_max = acos(clampf((p / r_draw - 1.0) / e, -1.0, 1.0))
		else:
			r_draw = aphelion
	else:
		nu_max = acos(clampf((p / r_draw - 1.0) / e, -1.0, 1.0))

	# Orbit points; the plane is filled from the Sun, darker below the ecliptic
	var orbit_pts := PackedVector3Array()
	var above_tris := PackedVector3Array()
	var below_tris := PackedVector3Array()
	var prev := _orbit_point(-nu_max, e, p)
	for i in range(1, ORBIT_SAMPLES + 1):
		var nu := -nu_max + 2.0 * nu_max * i / ORBIT_SAMPLES
		var pt := _orbit_point(nu, e, p)
		orbit_pts.append(prev)
		orbit_pts.append(pt)
		if prev.y + pt.y < 0.0:
			below_tris.append_array(PackedVector3Array([Vector3.ZERO, prev, pt]))
		else:
			above_tris.append_array(PackedVector3Array([Vector3.ZERO, prev, pt]))
		prev = pt
	_fill_lines(_comet_orbit, orbit_pts)
	_fill_triangles(_comet_plane, above_tris)
	_fill_triangles(_comet_plane_below, below_tris)
	_perihelion_marker.position = _orbit_point(0.0, e, p)
	_perihelion_label.position = _perihelion_marker.position
	# Line of nodes: from the descending to the ascending node
	var w_rad := deg_to_rad(_orb_w)
	_fill_lines(_nodes_line, PackedVector3Array([
		_node_point(PI - w_rad, e, p, r_draw), _node_point(-w_rad, e, p, r_draw)]))
	return r_draw


## Osculating orbit of the displayed epoch, redrawn only if the elements change.
func _update_osculating_orbit(pos: PackedFloat64Array, vel: PackedFloat64Array) -> void:
	var el := Astro.state_to_elements(pos, vel)
	if not _drawn_elements.is_empty():
		var same := absf(el["e"] - _drawn_elements["e"]) < 1e-7 \
			and absf(el["q"] - _drawn_elements["q"]) < 1e-7 * maxf(el["q"], 1.0) \
			and absf(angle_difference(deg_to_rad(el["om"]), deg_to_rad(_drawn_elements["om"]))) < 1e-6 \
			and absf(angle_difference(deg_to_rad(el["w"]), deg_to_rad(_drawn_elements["w"]))) < 1e-6 \
			and absf(el["incl"] - _drawn_elements["incl"]) < 1e-4
		if same:
			return
	_draw_comet_orbit(el)


## End of the line of nodes (orbit point, or r_max).
func _node_point(nu: float, e: float, p: float, r_max: float) -> Vector3:
	var denom := 1.0 + e * cos(nu)
	var r := p / denom if denom > 1e-6 else r_max
	r = minf(r, r_max)
	return _au_to_view(Astro._mat_mul(_orb_rot, Astro.vec(r * cos(nu), r * sin(nu), 0.0)))


## Point of the comet orbit for true anomaly nu.
func _orbit_point(nu: float, e: float, p: float) -> Vector3:
	var r := p / (1.0 + e * cos(nu))
	var v := Astro._mat_mul(_orb_rot, Astro.vec(r * cos(nu), r * sin(nu), 0.0))
	return _au_to_view(v)


func _au_to_view(v_au: PackedFloat64Array) -> Vector3:
	return Astro.ecl_to_godot(v_au) * UNITS_PER_AU
#endregion


#region Date-dependent objects
## Shows the selected date or the animation epoch.
func _update_dynamic_objects() -> void:
	if not Astro.has_scene():
		_comet_marker.visible = false
		return
	if _anim_active:
		_show_time(_anim_jd)
		return
	_comet_marker.visible = true
	_place_bodies(Astro.scene["comet_pos"], Astro.scene["comet_vel"], float(Astro.scene["jd"]))
	# at the selected date the legend shows the same values as the Sun panel
	if _overlay:
		_overlay.r_au = float(Astro.scene["r"])
		_overlay.delta_au = float(Astro.scene["delta"])
		_overlay.queue_redraw()


## State shown by the top view, read by the Orbit tab panels
var _displayed: Dictionary = {}

func displayed_state() -> Dictionary:
	if not enabled or _displayed.is_empty() or not Astro.has_scene() or _overlay == null:
		return {}
	var st := _displayed.duplicate()
	st["selected"] = not _anim_active # true: the selected date (Astro.scene)
	st["r"] = _overlay.r_au
	st["delta"] = _overlay.delta_au
	return st


## Places comet and planets at epoch jd (comet at comet_pos_au).
func _place_bodies(comet_pos_au: PackedFloat64Array, comet_vel_au: PackedFloat64Array, jd: float) -> void:
	var comet_pos := _au_to_view(comet_pos_au)
	# direction of motion: heliocentric velocity; the arrow lies in the orbital plane
	var dir := Astro.ecl_to_godot(comet_vel_au).normalized()
	var normal := Astro.ecl_to_godot(Astro.v_cross(comet_pos_au, comet_vel_au)).normalized()
	if dir.length() > 0.5 and normal.length() > 0.5:
		var side := dir.cross(normal).normalized()
		_motion_arrow.transform = Transform3D(Basis(dir, side.cross(dir), side), comet_pos)
		_motion_arrow.visible = true
	else:
		_motion_arrow.visible = false
	_update_osculating_orbit(comet_pos_au, comet_vel_au)
	_comet_marker.position = comet_pos
	_comet_label.position = comet_pos
	_match_comet_to_nucleus()
	_comet_label.text = Astro.target_name if Astro.target_name != "" else "Comet"
	for i in range(Astro.PLANETS.size()):
		var pp := _au_to_view(Astro.planet_position(i, jd))
		_planet_markers[i].position = pp
	if _follow_comet:
		_update_camera_transform()
	_draw_segment(_sun_line, Vector3.ZERO, comet_pos)
	_draw_segment(_earth_line, _planet_markers[EARTH_INDEX].position, comet_pos)
	_displayed = {"jd": jd, "comet_pos": comet_pos_au, "comet_vel": comet_vel_au}
	# r and Delta of the drawn geometry (Orbit tab panels)
	if _overlay:
		_overlay.r_au = Astro.v_len(comet_pos_au)
		_overlay.delta_au = Astro.v_len(Astro.v_sub(Astro.planet_position(EARTH_INDEX, jd), comet_pos_au))
	_update_marker_sizes()


func _draw_segment(line: MeshInstance3D, from: Vector3, to: Vector3) -> void:
	_fill_lines(line, PackedVector3Array([from, to]))


## Replaces the content of a surface mesh with triangles (triples of points).
func _fill_triangles(mesh_instance: MeshInstance3D, points: PackedVector3Array) -> void:
	var im := mesh_instance.mesh as ImmediateMesh
	im.clear_surfaces()
	if points.size() < 3:
		return
	im.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
	for pt in points:
		im.surface_add_vertex(pt)
	im.surface_end()


## Replaces the content of a line mesh with segments (pairs of points).
func _fill_lines(line: MeshInstance3D, points: PackedVector3Array) -> void:
	var im := line.mesh as ImmediateMesh
	im.clear_surfaces()
	if points.size() < 2:
		return
	im.surface_begin(Mesh.PRIMITIVE_LINES)
	for pt in points:
		im.surface_add_vertex(pt)
	im.surface_end()


## Animation epoch jd: positions, displayed date and slider progress.
func _show_time(jd: float) -> void:
	_comet_marker.visible = true
	var st := _comet_state_at(jd)
	_place_bodies(st[0], st[1], jd)
	Util.date_label.text = Astro.jd_to_string(jd)
	var slider := _animation_slider()
	if slider and _jd_end > _jd_start:
		slider.set_progress((jd - _jd_start) / (_jd_end - _jd_start))


## Comet position at any epoch (Kepler from the nearest row).
func _comet_position_at(jd: float) -> PackedFloat64Array:
	return _comet_state_at(jd)[0]


## Comet [position, velocity] at any epoch (see _comet_position_at).
func _comet_state_at(jd: float) -> Array:
	if _entry_jds.is_empty():
		var k := Astro.comet_state(jd)
		return [k["pos"], k["vel"]]
	var idx := _nearest_index(jd)
	var st: Array = _entry_states[idx]
	return Astro.propagate(st[0], st[1], jd - _entry_jds[idx], Astro.GM_SUN)
#endregion


#region Animation (SIM / PAUSE / STOP / INST buttons)
## Animation duration [s] (Duration box of the Orbit tab).
func set_animation_seconds(seconds: float) -> void:
	if seconds > 0.0:
		animation_seconds = seconds


## SIM from the selected date; the selected date follows the animation.
func orbit_play() -> void:
	if _jd_end <= _jd_start:
		return
	var start_jd: float = float(Astro.scene.get("jd", _jd_start))
	if start_jd >= _jd_end - 1e-9:
		start_jd = _jd_start
		_sync_to_index(0)
	_anim_jd = start_jd
	_last_synced_index = _floor_index(_anim_jd)
	_sync_timer = 0.0
	_anim_active = true
	_anim_state = AnimState.PLAYING

func orbit_pause() -> void:
	if _anim_state != AnimState.PLAYING:
		return
	_anim_state = AnimState.PAUSED
	_stop_on_index(_nearest_index(_anim_jd))

## STOP: stops and goes back to the start of the Settings date range.
func orbit_stop() -> void:
	_anim_state = AnimState.STOPPED
	_stop_on_index(0)

## INST: jumps to the end of the date range.
func orbit_instant() -> void:
	_anim_state = AnimState.STOPPED
	_stop_on_index(_entry_jds.size() - 1)

func _stop_on_index(idx: int) -> void:
	_anim_active = false
	_sync_to_index(idx)
	_update_dynamic_objects()
	_update_progress_from_selected()

func _process(delta: float) -> void:
	if not enabled or _anim_state != AnimState.PLAYING:
		return
	var slider := _animation_slider()
	_anim_jd += delta * (_jd_end - _jd_start) / animation_seconds
	if _anim_jd >= _jd_end:
		_anim_state = AnimState.STOPPED
		_stop_on_index(_entry_jds.size() - 1)
		if slider:
			slider.orbit_animation_finished()
		return
	# the selected date follows the animation
	_sync_timer += delta
	var idx := _floor_index(_anim_jd)
	if idx != _last_synced_index and _sync_timer >= SYNC_INTERVAL:
		_sync_to_index(idx)
		_sync_timer = 0.0
	_show_time(_anim_jd)

## Changes the selected date of the program (like the Change Date arrows).
func _sync_to_index(idx: int) -> void:
	if _entry_jds.is_empty():
		return
	idx = clampi(idx, 0, _entry_jds.size() - 1)
	var comet := get_node_or_null("/root/World/CometMesh")
	if comet and comet.has_method("switch_date_to_index"):
		_syncing = true
		comet.switch_date_to_index(idx)
		_syncing = false
	_last_synced_index = idx

## Index of the ephemeris row nearest to epoch jd.
func _nearest_index(jd: float) -> int:
	if _entry_jds.is_empty():
		return 0
	var idx := clampi(_entry_jds.bsearch(jd), 0, _entry_jds.size() - 1)
	if idx > 0 and absf(_entry_jds[idx - 1] - jd) < absf(_entry_jds[idx] - jd):
		idx -= 1
	return idx

## Index of the last ephemeris row not after epoch jd.
func _floor_index(jd: float) -> int:
	if _entry_jds.is_empty():
		return 0
	return clampi(_entry_jds.bsearch(jd, false) - 1, 0, _entry_jds.size() - 1)

func _update_progress_from_selected() -> void:
	var slider := _animation_slider()
	if slider and _jd_end > _jd_start and Astro.has_scene():
		slider.set_progress((float(Astro.scene["jd"]) - _jd_start) / (_jd_end - _jd_start))

func _animation_slider() -> AnimationSlider:
	return get_node_or_null("/root/Hud/Body/TabButtons/AnimationSlider") as AnimationSlider
#endregion


#region Marker size and comet appearance
## Symbols of constant size on screen.
func _update_marker_sizes() -> void:
	if sun_mesh:
		sun_mesh.scale = Vector3.ONE * size * SUN_SCREEN_FRACTION / _unit_radius(sun_mesh)
	_comet_marker.scale = _comet_base_scale * size * PLANET_SCREEN_FRACTION * COMET_SIZE_SCALE / _unit_radius(_comet_marker)
	for i in range(_planet_markers.size()):
		var m := _planet_markers[i]
		m.scale = _planet_base_scales[i] * size * PLANET_SCREEN_FRACTION / _unit_radius(m)
	_perihelion_marker.scale = Vector3.ONE * size * PERIHELION_SCREEN_FRACTION
	var arrow_basis := _motion_arrow.basis.orthonormalized()
	var arrow_len := size * MOTION_ARROW_SCREEN_FRACTION
	_motion_arrow.basis = Basis(arrow_basis.x * arrow_len, arrow_basis.y * arrow_len, arrow_basis.z * arrow_len)
	_stars.scale = Vector3.ONE * size
	if _overlay:
		_overlay.queue_redraw()
	_update_label_visibility()


## Mesh radius of the node (to normalise spheres of any radius).
func _unit_radius(node: Node3D) -> float:
	var mi := node as MeshInstance3D
	if mi and mi.mesh:
		var r := mi.mesh.get_aabb().size.x * 0.5
		if r > 0.0:
			return r
	return 1.0


## Shows the comet label (the only label of the top view).
func _update_label_visibility() -> void:
	if _comet_label:
		_comet_label.visible = _labels_on and _comet_marker.visible


## The top-view comet uses mesh, material and orientation of the nucleus.
func _match_comet_to_nucleus() -> void:
	if _comet_is_custom:
		return
	var nucleus := get_node_or_null("/root/World/CometMesh") as MeshInstance3D
	var marker := _comet_marker as MeshInstance3D
	if nucleus == null or marker == null or nucleus.mesh == null:
		return
	if nucleus.mesh.get_aabb().size.x <= 0.0:
		return # nucleus radius 0: keep the fallback sphere
	if marker.mesh != nucleus.mesh:
		marker.mesh = nucleus.mesh
	var mat := nucleus.get_active_material(0)
	if mat and marker.material_override != mat:
		marker.material_override = mat
	marker.quaternion = nucleus.global_transform.basis.get_rotation_quaternion()

#endregion


#region Camera and controls
func _unhandled_input(event: InputEvent) -> void:
	if not enabled:
		return
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_RIGHT:
			_is_dragging = event.pressed
			Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED if _is_dragging else Input.MOUSE_MODE_VISIBLE)
		elif event.pressed and event.button_index == MOUSE_BUTTON_WHEEL_UP:
			size = maxf(size / zoom_step, 0.01)
			_update_camera_transform()
		elif event.pressed and event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			size = minf(size * zoom_step, CAMERA_DISTANCE)
			_update_camera_transform()
	elif event is InputEventMouseMotion and _is_dragging:
		_azimuth -= event.relative.x * sensitivity
		# elevation from +90° (from above) to -90° (from below)
		_elevation = clampf(_elevation + event.relative.y * sensitivity, -PI / 2.0, PI / 2.0)
		_update_camera_transform()
	elif event is InputEventKey and event.pressed and not event.echo:
		# same actions as the View buttons of the Orbit tab (kept in sync by view_changed)
		match event.keycode:
			KEY_T:
				view_preset("top")
			KEY_E:
				view_preset("edge")
			KEY_R:
				view_preset("reset")
			KEY_F:
				set_follow_comet(not _follow_comet)
			KEY_O:
				set_orbit_plane_visible(not _comet_plane.visible)
			KEY_P:
				set_planet_orbits_visible(_planet_orbits.is_empty() or not _planet_orbits[0].visible)
			KEY_L:
				set_labels_visible(not _labels_on)
			_:
				return
		get_viewport().set_input_as_handled()
		view_changed.emit()


## Orthographic camera looking at the Sun.
func _update_camera_transform() -> void:
	var b := Basis(Vector3.UP, _azimuth) * Basis(Vector3.RIGHT, -_elevation)
	if _follow_comet and _comet_marker:
		_pivot = _comet_marker.position
	transform = Transform3D(b, _pivot + b.z * CAMERA_DISTANCE)
	_update_marker_sizes()


#region View presets and toggles (View buttons of the Orbit tab)
## Emitted when a key changes the view.
signal view_changed

var _pivot := Vector3.ZERO ## point looked at (the Sun, or the comet when followed)
var _follow_comet := false
const FOLLOW_SIZE_AU := 1.5 ## framed height when following the comet [AU]

## "top", "edge" (edge-on) or "reset". Keys T, E, R.
func view_preset(preset: String) -> void:
	match preset:
		"top":
			_elevation = PI / 2.0
		"edge":
			_elevation = 0.0
		"reset":
			_azimuth = 0.0
			_elevation = PI / 2.0
			size = _default_size
			_follow_comet = false
			_pivot = Vector3.ZERO
	_update_camera_transform()

## Keeps the comet at the centre of the view (also during the animation).
func set_follow_comet(active: bool) -> void:
	_follow_comet = active
	if active:
		size = minf(size, FOLLOW_SIZE_AU * UNITS_PER_AU)
	else:
		_pivot = Vector3.ZERO
	_update_camera_transform()

func is_following_comet() -> bool:
	return _follow_comet

## State of the View toggles: {"follow", "plane", "planets", "labels"}.
func view_toggles() -> Dictionary:
	return {"follow": _follow_comet, "plane": _comet_plane != null and _comet_plane.visible,
		"planets": not _planet_orbits.is_empty() and _planet_orbits[0].visible, "labels": _labels_on}

## Orbital plane and line of nodes.
func set_orbit_plane_visible(value: bool) -> void:
	for node: MeshInstance3D in [_comet_plane, _comet_plane_below, _nodes_line]:
		if node:
			node.visible = value

func set_planet_orbits_visible(value: bool) -> void:
	for orbit in _planet_orbits:
		orbit.visible = value

func set_labels_visible(value: bool) -> void:
	_labels_on = value
	_update_label_visibility()
#endregion
#endregion


#region Overlay: legend and scale bar
## Legend and scale bar in AU (1, 2 or 5 x 10^k).
class TopViewOverlay extends Control:
	const MARGIN := 18.0
	const LINE_GAP := 20.0
	const FONT_SIZE := 14
	var camera: Camera3D
	var r_au := -1.0 ## Sun - comet distance
	var delta_au := -1.0 ## Earth - comet distance

	func _draw() -> void:
		if camera == null or camera.size <= 0.0:
			return
		var font := ThemeDB.fallback_font
		var text_color := AetherTheme.TEXT_SECONDARY
		# Scale bar (orthographic camera: the framed height is camera.size units)
		var px_per_au := size.y / camera.size * 10.0 # 10 = UNITS_PER_AU
		var max_px := size.x * 0.22
		var bar_au := 1.0e-6
		var k := -6
		while k <= 3:
			for m: float in [1.0, 2.0, 5.0]:
				var value: float = m * pow(10.0, k)
				if value * px_per_au <= max_px:
					bar_au = value
			k += 1
		var bar_px := bar_au * px_per_au
		var right := size.x - MARGIN
		var y := size.y - MARGIN
		var left := right - bar_px
		draw_line(Vector2(left, y), Vector2(right, y), text_color, 2.0)
		draw_line(Vector2(left, y - 5), Vector2(left, y + 5), text_color, 2.0)
		draw_line(Vector2(right, y - 5), Vector2(right, y + 5), text_color, 2.0)
		var label := "%s AU" % String.num(bar_au, 6)
		var label_w := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_SIZE).x
		draw_string(font, Vector2(right - (bar_px + label_w) * 0.5, y - 8), label, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_SIZE, text_color)
		# Legend: [text, color, symbol: 0 none, 1 line, 2 dot, 3 arrow]
		var entries := [
			["P = perihelion", Color(1, 1, 1, 0.9), 2],
			["Line of nodes", Color(0.8, 0.8, 0.85, 0.7), 1],
			["Direction of motion", Color(0.6, 0.95, 1.0, 0.95), 3],
		]
		# r and Delta values are shown in the Orbit tab panels
		entries.append(["Earth - comet", Color(0.45, 0.65, 1.0, 0.9), 1])
		entries.append(["Sun - comet", Color(1.0, 0.95, 0.35, 0.9), 1])
		var row_y := y - 28.0
		for entry: Array in entries:
			var text: String = entry[0]
			var w := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_SIZE).x
			var x_text := right - w
			var sym_right := x_text - 8.0
			var sym_y := row_y - FONT_SIZE * 0.35
			if entry[2] == 1:
				draw_line(Vector2(sym_right - 22.0, sym_y), Vector2(sym_right, sym_y), entry[1], 2.0)
			elif entry[2] == 2:
				draw_circle(Vector2(sym_right - 5.0, sym_y), 3.0, entry[1])
			elif entry[2] == 3:
				var tip := Vector2(sym_right, sym_y)
				draw_line(Vector2(sym_right - 22.0, sym_y), tip, entry[1], 2.0)
				draw_line(tip, tip + Vector2(-6, -4), entry[1], 2.0)
				draw_line(tip, tip + Vector2(-6, 4), entry[1], 2.0)
			draw_string(font, Vector2(x_text, row_y), text, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_SIZE, text_color)
			row_y -= LINE_GAP
#endregion

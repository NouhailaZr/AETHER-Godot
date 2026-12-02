extends CanvasLayer

const RIGHT_SECTIONS := ["nucleus_model", "run", "date"] ## sections of hud.gd shown on the right (in this order)
const TAB_GROUPS := ["settings_tab", "model_tab", "orbit_tab", "help_tab", "credits_tab"]

## Distances of the layout [px], set in the Inspector of OrbitTab.
@export var left_offset := 10.0 ## left column below the top edge of the view
@export var gap := 28.0 ## between the view and each column
@export var right_gap := 8.0 ## between the sections of the right column
@export var bottom_margin := 12.0 ## between the main view and the bottom of the window

@onready var _fields := {
	"name": %ValName, "date": %ValDate, "days": %ValDays,
	"r": %ValR, "delta": %ValDelta, "speed": %ValSpeed, "rdot": %ValRdot,
	"e": %ValE, "q": %ValQ, "aph": %ValAph, "a": %ValA, "period": %ValPeriod, "tp": %ValTp,
	"incl": %ValIncl, "om": %ValOm, "w": %ValW, "nu": %ValNu,
	"elong": %ValElong, "sto": %ValSto, "ra": %ValRa, "dec": %ValDec,
	"skymot": %ValSkymot, "skypa": %ValSkypa, "psamv": %ValPsamv,
}
@onready var _view_toggles := {"follow": %FollowBtn, "plane": %PlaneBtn, "planets": %PlanetsBtn, "labels": %LabelBtn}
@onready var _left_column: Control = $Control/LeftColumn
@onready var _obs_card: Control = $Control/ObsCard
@onready var _border: Panel = %ViewBorder
@onready var _view_bar: HBoxContainer = %ViewBar
@onready var _duration_edit: LineEdit = %DurationEdit
@onready var _duration_box: HBoxContainer = %DurationBox

var _tabs: TabContainer
var _tab_index := -1
var _active := false
var _top_view_on := false
var _saved_visibility: Dictionary = {}
var _saved_positions: Dictionary = {}
var _last_shown_jd := NAN
var _saved_main_view: Dictionary = {}
var _saved_ratio := 1.0
var _animation_seconds := 20.0 ## last valid value of the Duration box [s]


func _ready() -> void:
	_tabs = get_node("/root/Hud/Body/ModelPanel/Navbar") as TabContainer
	_tab_index = _tabs.get_node("Orbit").get_index()
	# connected after navbar.gd and hud.gd, so this layout wins
	_tabs.tab_changed.connect.call_deferred(_on_tab_changed)
	get_viewport().size_changed.connect(func() -> void: if _active: call_deferred("_apply_layout"))
	_relayout_save_load()
	_duration_edit.text_submitted.connect(func(_text: String) -> void: _apply_duration())
	_duration_edit.focus_exited.connect(_apply_duration)
	_apply_duration.call_deferred()


## Duration box (seconds); invalid values restore the last one.
func _apply_duration() -> void:
	var text := _duration_edit.text.strip_edges().replace(",", ".")
	if text.is_valid_float() and float(text) > 0.0:
		_animation_seconds = float(text)
	_duration_edit.text = str(int(_animation_seconds)) if is_equal_approx(_animation_seconds, roundf(_animation_seconds)) \
		else String.num(_animation_seconds, 2)
	_camera_call("set_animation_seconds", [_animation_seconds])
	if _duration_edit.has_focus():
		_duration_edit.release_focus() # T, E, R, F, O, P, L keys work again


## Moves Save/Load after the last tab (waits two frames for the tab sizes).
func _relayout_save_load() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	_place_save_load()
	get_viewport().size_changed.connect(func() -> void: call_deferred("_place_save_load"))


func _place_save_load() -> void:
	var tab_bar := _tabs.get_tab_bar()
	var bar_rect := tab_bar.get_global_rect()
	if bar_rect.size.x <= 0.0 or tab_bar.tab_count == 0:
		return
	var last := tab_bar.get_tab_rect(tab_bar.tab_count - 1)
	var x := bar_rect.position.x + last.end.x + 14.0
	for k in range(2):
		var button := get_node_or_null("/root/Hud/TopNavigationControls/" + ["SaveBtn", "LoadBtn"][k]) as Control
		if button:
			button.global_position.x = x + k * 44.0


## navbar.gd has already shown the nodes of the new page (groups).
func _on_tab_changed(tab: int) -> void:
	if _active and tab != _tab_index:
		_exit()
	if tab == _tab_index:
		_enter()


func _process(_delta: float) -> void:
	if _active:
		_update_values()


#region Enter / exit
func _enter() -> void:
	_active = true
	_saved_visibility.clear()
	_saved_positions.clear()
	var main_view := get_node("/root/Hud/Viewport/Panel") as Control
	_saved_main_view.clear()
	for property: String in ["anchor_left", "anchor_top", "anchor_right", "anchor_bottom",
			"offset_left", "offset_top", "offset_right", "offset_bottom"]:
		_saved_main_view[property] = main_view.get(property)
	# main viewport and nucleus model (Viewport layer, in the "model_tab" group)
	_show(get_node("/root/Hud/Viewport"))
	# right column: Nucleus Model, Run Model and Change Date sections of the Model tab
	var comet_tab := get_node("/root/Hud/Body/CometTab")
	_show(comet_tab)
	var keep: Array = []
	for section_id: String in RIGHT_SECTIONS:
		for node: Node in _section_nodes(section_id):
			keep.append(node)
	# the Sun, Nucleus and Dust panels share the CometTab layer: hidden
	for child: Node in comet_tab.get_node("Control").get_children():
		if child is CanvasItem and not keep.has(child):
			_hide(child)
	for node: Node in keep:
		_show(node)
	_set_top_view(true)
	_apply_view_toggles()
	_sync_view_toggles() # connects view_changed (keys of the top view)
	# white frame without ticks around the top view
	var grid := get_node_or_null("/root/Hud/Viewport/Panel/CoordinateGrid/AspectRatioContainer/Sprite2D") as CanvasItem
	if grid:
		_hide(grid)
	# the Duration box takes the place of the date
	_hide(Util.date_label)
	var container := _view_container()
	if container:
		_saved_ratio = container.ratio
	_last_shown_jd = NAN
	# after the hud layout of the tab change (deferred as well)
	call_deferred("_apply_layout")


func _exit() -> void:
	_active = false
	_set_top_view(false)
	for node: Control in _saved_positions:
		if is_instance_valid(node):
			node.position = _saved_positions[node]
	for node: Node in _saved_visibility:
		if is_instance_valid(node):
			node.set("visible", _saved_visibility[node])
	_saved_positions.clear()
	_saved_visibility.clear()
	var main_view := get_node("/root/Hud/Viewport/Panel") as Control
	for property: String in _saved_main_view:
		main_view.set(property, _saved_main_view[property])
	var container := _view_container()
	if container:
		container.ratio = _saved_ratio


func _view_container() -> AspectRatioContainer:
	return get_node_or_null("/root/Hud/Viewport/Panel/CoordinateGrid/AspectRatioContainer") as AspectRatioContainer


## Visibility of the tab-group nodes is handled by navbar.gd.
func _show(node: Node) -> void:
	_save_visibility(node)
	node.set("visible", true)


func _hide(node: Node) -> void:
	_save_visibility(node)
	node.set("visible", false)


func _save_visibility(node: Node) -> void:
	for group: String in TAB_GROUPS:
		if node.is_in_group(group):
			return
	if not _saved_visibility.has(node):
		_saved_visibility[node] = node.get("visible")


## Header, body and layout controls of a section of hud.gd.
func _section_nodes(section_id: String) -> Array:
	var hud := get_node("/root/Hud")
	var nodes: Array = []
	var definitions: Dictionary = hud.get("section_definitions")
	var definition: Dictionary = definitions.get(section_id, {})
	if definition.is_empty():
		return nodes
	nodes.append(definition["header"])
	for key: String in ["body", "layout"]:
		for node: Node in definition[key]:
			if not nodes.has(node):
				nodes.append(node)
	return nodes


## Switches from the Earth view to the top view of the solar system and back.
func _set_top_view(active: bool) -> void:
	if active == _top_view_on:
		return
	_top_view_on = active
	# the Earth-view camera ignores mouse and R while the top view is active
	for cam: Node in get_tree().get_nodes_in_group("rotating_camera"):
		if cam is RotatingCamera:
			(cam as RotatingCamera).enabled = not active
	get_tree().call_group("top_view_camera", "enable_top_view", active)
#endregion


#region Layout
## Left column, top view in the middle, right column with equal gaps.
func _apply_layout() -> void:
	if not _active:
		return
	var window := get_viewport().get_visible_rect().size
	# top edge as in the Model tab; bottom at bottom_margin
	var main_view := get_node("/root/Hud/Viewport/Panel") as Control
	for property: String in _saved_main_view:
		main_view.set(property, _saved_main_view[property])
	var top := main_view.get_global_rect().position.y
	var bottom := window.y - bottom_margin
	# left column: slightly below the top edge of the view
	_left_column.global_position.y = top + left_offset
	var left_rect := _left_column.get_global_rect()
	var left_end := left_rect.end.x
	# right column: sections below the Nucleus Model
	var groups: Array = []
	for section_id: String in RIGHT_SECTIONS:
		if section_id == "run":
			groups.append(["obs", Rect2()])
		var nodes := _section_nodes(section_id)
		var rect := Rect2()
		var first := true
		for node: Control in nodes:
			if not _saved_positions.has(node):
				_saved_positions[node] = node.position
			node.position = _saved_positions[node] # measure from the original layout
		for node: Control in nodes:
			var r := node.get_global_rect()
			rect = r if first else rect.merge(r)
			first = false
		groups.append([nodes, rect])
	var right_start := window.x * 0.80
	if groups.size() > 1:
		# Nucleus Model at the top edge, the others below
		var column: Rect2 = groups[0][1]
		right_start = column.position.x
		var cursor := top
		for group: Array in groups:
			if group[0] is String:
				_obs_card.global_position = Vector2(column.position.x, cursor)
				_obs_card.size = Vector2(column.size.x, 0.0)
				cursor += _obs_card.get_combined_minimum_size().y + right_gap
				continue
			var rect: Rect2 = group[1]
			var dy := cursor - rect.position.y
			for node: Control in group[0]:
				# children of a moved container move with it
				if not group[0].has(node.get_parent()):
					node.global_position.y += dy
			cursor += rect.size.y + right_gap
	# top view: rectangle between the two columns, with the white frame
	var view_rect := Rect2(left_end + gap, top, right_start - left_end - 2.0 * gap, bottom - top)
	main_view.set_anchors_preset(Control.PRESET_TOP_LEFT)
	main_view.global_position = view_rect.position
	main_view.size = view_rect.size
	var container := _view_container()
	if container:
		container.ratio = view_rect.size.x / maxf(view_rect.size.y, 1.0)
	_border.global_position = view_rect.position
	_border.size = view_rect.size
	_view_bar.global_position = view_rect.position + Vector2(10.0, 10.0)
	_view_bar.size = _view_bar.get_combined_minimum_size()
	# Duration box in the bottom left corner of the view (in place of the date label)
	_duration_box.size = _duration_box.get_combined_minimum_size()
	_duration_box.global_position = Vector2(view_rect.position.x + 22.0,
		view_rect.end.y - _duration_box.size.y - 10.0)
#endregion


#region View buttons
func _on_top_btn_pressed() -> void:
	_camera_call("view_preset", ["top"])


func _on_edge_btn_pressed() -> void:
	_camera_call("view_preset", ["edge"])


func _on_reset_btn_pressed() -> void:
	_camera_call("view_preset", ["reset"])
	_sync_view_toggles()


func _on_follow_btn_toggled(toggled_on: bool) -> void:
	_camera_call("set_follow_comet", [toggled_on])


func _on_plane_btn_toggled(toggled_on: bool) -> void:
	_camera_call("set_orbit_plane_visible", [toggled_on])


func _on_planets_btn_toggled(toggled_on: bool) -> void:
	_camera_call("set_planet_orbits_visible", [toggled_on])


func _on_label_btn_toggled(toggled_on: bool) -> void:
	_camera_call("set_labels_visible", [toggled_on])


## Buttons in step with the top view (also after the keys T, E, R, F, O, P, L).
func _sync_view_toggles() -> void:
	var cam := get_tree().get_first_node_in_group("top_view_camera")
	if cam == null or not cam.has_method("view_toggles"):
		return
	if not cam.is_connected("view_changed", _sync_view_toggles):
		cam.connect("view_changed", _sync_view_toggles)
	var state: Dictionary = cam.call("view_toggles")
	for key: String in _view_toggles:
		if state.has(key):
			(_view_toggles[key] as Button).set_pressed_no_signal(state[key])


func _camera_call(method: String, args: Array) -> void:
	var cam := get_tree().get_first_node_in_group("top_view_camera")
	if cam and cam.has_method(method):
		cam.callv(method, args)


## The top view shows everything again when it is enabled: apply the toggles.
func _apply_view_toggles() -> void:
	_camera_call("set_orbit_plane_visible", [(_view_toggles["plane"] as Button).button_pressed])
	_camera_call("set_planet_orbits_visible", [(_view_toggles["planets"] as Button).button_pressed])
	_camera_call("set_labels_visible", [(_view_toggles["labels"] as Button).button_pressed])
	_camera_call("set_follow_comet", [(_view_toggles["follow"] as Button).button_pressed])
#endregion


#region Values
## Values at the date shown by the top view.
func _update_values() -> void:
	var cam := get_tree().get_first_node_in_group("top_view_camera")
	if cam == null or not cam.has_method("displayed_state"):
		return
	var st: Dictionary = cam.call("displayed_state")
	if st.is_empty():
		for field: LineEdit in _fields.values():
			field.text = "–"
		_last_shown_jd = NAN
		return
	var jd: float = st["jd"]
	if jd == _last_shown_jd:
		return
	_last_shown_jd = jd
	var pos: PackedFloat64Array = st["comet_pos"]
	var vel: PackedFloat64Array = st["comet_vel"]
	var r := Astro.v_len(pos)
	var km_s := Astro.AU_KM / 86400.0
	var el := Astro.state_to_elements(pos, vel)
	var e: float = el["e"]
	var q: float = el["q"]
	var nu: float = el["nu"]
	var since_perihelion := _time_from_perihelion(nu, e, q)
	_set_field("name", Astro.target_name if Astro.target_name != "" else "–")
	_set_field("date", Astro.jd_to_string(jd))
	_set_field("days", "%+.2f" % since_perihelion)
	_set_field("r", "%.6f" % float(st["r"]))
	_set_field("delta", "%.6f" % float(st["delta"]))
	_set_field("speed", "%.3f" % (Astro.v_len(vel) * km_s))
	_set_field("rdot", "%+.3f" % (Astro.v_dot(pos, vel) / r * km_s))
	_set_field("e", "%.6f" % e)
	_set_field("q", "%.6f" % q)
	if e < 1.0:
		var a := q / (1.0 - e)
		_set_field("a", "%.5f" % a)
		_set_field("aph", "%.5f" % (a * (1.0 + e)))
		_set_field("period", "%.3f" % (sqrt(a * a * a / Astro.GM_SUN) * TAU / 365.25))
	else:
		_set_field("a", "%.5f" % (q / (1.0 - e)) if e > 1.0 else "∞")
		_set_field("aph", "–")
		_set_field("period", "– (open orbit)")
	_set_field("tp", Astro.jd_to_string(jd - since_perihelion))
	_set_field("incl", "%.4f" % float(el["incl"]))
	_set_field("om", "%.4f" % float(el["om"]))
	_set_field("w", "%.4f" % float(el["w"]))
	_set_field("nu", "%.3f" % nu)
	_update_observation(st, pos, vel, jd)


## Observation from Earth at the displayed date.
func _update_observation(st: Dictionary, pos: PackedFloat64Array, vel: PackedFloat64Array, jd: float) -> void:
	var g: Dictionary
	if st.get("selected", false) and Astro.has_scene():
		g = Astro.scene
	else:
		var earth_st := Astro.earth_state_approx(jd)
		g = Astro.observation_from_states(jd, pos, vel, earth_st[0], earth_st[1])
	var earth_pos: PackedFloat64Array = g["earth_pos"]
	var comet: PackedFloat64Array = g["comet_emit"]
	var to_comet := Astro.v_sub(comet, earth_pos)
	var to_sun := Astro.v_scale(earth_pos, -1.0)
	var elong := rad_to_deg(acos(clampf(Astro.v_dot(to_comet, to_sun) / (Astro.v_len(to_comet) * Astro.v_len(to_sun)), -1.0, 1.0)))
	# apparent motion (circular Earth orbit if no Horizons velocity)
	var rel := Astro.relative_velocity(g["comet_vel"], g["earth_vel"], earth_pos)
	var sky_motion := Astro.sky_motion_arcsec_min(rel, to_comet)
	_set_field("elong", "%.2f" % elong)
	_set_field("sto", "%.2f" % float(g["sto"]))
	_set_field("ra", "%.4f" % float(g["ra"]))
	_set_field("dec", "%+.4f" % float(g["dec"]))
	_set_field("skymot", "%.3f" % sky_motion)
	_set_field("skypa", "%.2f" % float(g["sky_mot_pa"]))
	_set_field("psamv", "%.2f" % float(g["psamv"]))


func _set_field(key: String, text: String) -> void:
	if _fields.has(key):
		(_fields[key] as LineEdit).text = text


## Days from perihelion (negative before), from Kepler's equation.
func _time_from_perihelion(nu_deg: float, e: float, q: float) -> float:
	var nu := deg_to_rad(nu_deg)
	var mu := Astro.GM_SUN
	if absf(e - 1.0) < 1e-6:
		var d := tan(nu * 0.5) # Barker's equation (parabola)
		return sqrt(2.0 * q * q * q / mu) * (d + d * d * d / 3.0)
	if e < 1.0:
		var a := q / (1.0 - e)
		var ecc_anom := 2.0 * atan(sqrt((1.0 - e) / (1.0 + e)) * tan(nu * 0.5))
		return (ecc_anom - e * sin(ecc_anom)) / sqrt(mu / (a * a * a))
	var a_h := q / (e - 1.0)
	var x := sqrt((e - 1.0) / (e + 1.0)) * tan(nu * 0.5)
	var hyp_anom := log((1.0 + x) / (1.0 - x)) # 2 atanh(x)
	return (e * sinh(hyp_anom) - hyp_anom) / sqrt(mu / (a_h * a_h * a_h))
#endregion

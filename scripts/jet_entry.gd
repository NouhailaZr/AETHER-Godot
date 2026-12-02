extends Control
class_name JetEntry

var emitter_scene := preload("res://scenes/particle_emitter.tscn")


#entry nodes
var speed_edit: SanitizedEdit
var latitude_edit: SanitizedEdit
var longitude_edit: SanitizedEdit
var density_edit: SanitizedEdit
var diffusion_edit: SanitizedEdit
var color_edit: ColorPickerButton

# entry fields
var jet_id: int = 0
var speed: float = 0:
	get:
		return speed_edit.property_value
var prev_speed: float = 0
var latitude: float = 0:
	get:
		return latitude_edit.property_value
var prev_lat: float = 0
var longitude: float = 0:
	get:
		return longitude_edit.property_value
var prev_long: float = 0
var density: int = 1:
	get:
		return int(density_edit.property_value)
var prev_dens: float = 0
var diffusion: float = 0:
	get:
		return diffusion_edit.property_value
var prev_diff: float = 0
var color: Color = Color.WHITE:
	get:
		return color_edit.color

# Dust fields of this row (created by code)
var grain_diameter_edit: SanitizedEdit
var grain_density_edit: SanitizedEdit
var _beta_label: LineEdit
var _accel_label: LineEdit ## net acceleration (gravity - radiation)
var _rad_label: LineEdit ## radiation acceleration
var grain_diameter: float = 0:
	get:
		return grain_diameter_edit.property_value
var grain_density: float = 0:
	get:
		return grain_density_edit.property_value
	
# emitter node
var emitter: Emitter


# Called when the node enters the scene tree for the first time.
func _ready() -> void:
	# setting nodes
	speed_edit = $SpeedEdit
	latitude_edit = $LatitudeEdit
	longitude_edit = $LongitudeEdit
	density_edit = $DensityEdit
	diffusion_edit = $DiffusionEdit
	color_edit = $ColorPickerButton

	# Setting the color picker shape/features
	var color_picker := $ColorPickerButton.get_picker() as ColorPicker
	color_picker.presets_visible = false
	color_picker.edit_alpha = false
	color_picker.picker_shape = ColorPicker.SHAPE_VHS_CIRCLE
	color_picker.color_modes_visible = false
	color_picker.sampler_visible = false

	# Initialise both the displayed text and the numeric backing values.
	speed_edit.set_value(0.0)
	latitude_edit.set_value(0.0)
	longitude_edit.set_value(0.0)
	density_edit.set_value(1.0)
	diffusion_edit.set_value(0.0)
	$ColorPickerButton.color = Color(randf(), randf(), randf())
	_create_dust_fields()
	

func set_id_label(value: int) -> void:
	jet_id = value
	$JetID.text = str(value)
func set_speed(value: float) -> void:
	speed = value
	speed_edit.set_value(value)
func set_latitude(value: float) -> void:
	latitude = value
	latitude_edit.set_value(value)
func set_longitude(value: float) -> void:
	longitude = value
	longitude_edit.set_value(value)
func set_density(value: float) -> void:
	density_edit.set_value(maxi(1, roundi(value)))
func set_diffusion(value: float) -> void:
	diffusion = value
	diffusion_edit.set_value(value)
func set_color(value: Color) -> void:
	color = value
	color_edit.color = value

	
###################################
# Other buttons (toggle and remove)
###################################

## Calls JetTable.remove_jet_entry
func _on_remove_jet_btn_pressed() -> void:
	get_tree().call_group("jet_table", "remove_jet_entry", self.get_instance_id())


## Calls JetTable.toggle_jet_entry
func _on_toggle_jet_pressed() -> void:
	get_tree().call_group("jet_table", "toggle_jet_entry", self.get_instance_id())


func disable_remove() -> void:
	$RemoveJetBtn.disabled = true
func enable_remove() -> void:
	$RemoveJetBtn.disabled = false


#region Dust per jet
const SANITIZED_EDIT_SCENE := preload("res://scenes/ui/sanitized_edit.tscn")
## Jet columns hidden in the Dust view (replaced by the dust columns)
const JET_COLUMNS := ["SpeedEdit", "LatitudeEdit", "LongitudeEdit", "DensityEdit", "DiffusionEdit"]

## Dust columns: diameter, density, beta, net and radiation acceleration.
func _create_dust_fields() -> void:
	grain_diameter_edit = _make_dust_edit(0.0, 1000.0)
	grain_density_edit = _make_dust_edit(0.0, 100.0)
	_beta_label = _make_dust_readonly()
	_accel_label = _make_dust_readonly()
	_rad_label = _make_dust_readonly()
	var index := $ColorPickerButton.get_index()
	for node: Control in [grain_diameter_edit, grain_density_edit, _beta_label, _accel_label, _rad_label]:
		node.visible = false
		add_child(node)
		move_child(node, index)
		index += 1
	# start from the Dust panel values
	set_grain_diameter(Util.particle_diameter)
	set_grain_density(Util.particle_density)

func _make_dust_edit(low: float, high: float) -> SanitizedEdit:
	var edit := SANITIZED_EDIT_SCENE.instantiate() as SanitizedEdit
	edit.custom_minimum_size = Vector2(48, 0)
	edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	edit.alignment = HORIZONTAL_ALIGNMENT_RIGHT
	edit.lower_bound = low
	edit.higher_bound = high
	return edit

## Read-only field (grey, like Beta and Accel. in the Dust panel)
func _make_dust_readonly() -> LineEdit:
	var field := LineEdit.new()
	field.custom_minimum_size = Vector2(48, 0)
	field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	field.alignment = HORIZONTAL_ALIGNMENT_RIGHT
	field.editable = false
	field.focus_mode = Control.FOCUS_NONE
	field.add_theme_constant_override("minimum_character_width", 0)
	field.text = "N/A"
	return field

func set_grain_diameter(value: float) -> void:
	grain_diameter_edit.set_value(value)

func set_grain_density(value: float) -> void:
	grain_density_edit.set_value(value)

## Shows the jet columns (false) or the dust columns (true).
func set_dust_view(dust_view: bool) -> void:
	for node_name: String in JET_COLUMNS:
		get_node(node_name).visible = not dust_view
	for node: Control in [grain_diameter_edit, grain_density_edit, _beta_label, _accel_label, _rad_label]:
		node.visible = dust_view

## Shows radiation acceleration, beta and net acceleration.
func show_dust_values(acceleration: float, beta_value: float, net_acceleration: float) -> void:
	if beta_value <= 0.0:
		_beta_label.text = "N/A"
		_accel_label.text = "N/A"
		_rad_label.text = "N/A"
		return
	_beta_label.text = "%.4f" % beta_value
	_accel_label.text = _scientific(net_acceleration)
	_rad_label.text = _scientific(acceleration)

## Short scientific notation, e.g. 1.05e-4
static func _scientific(value: float) -> String:
	if value == 0.0:
		return "0"
	var exponent := floori(log(absf(value)) / log(10.0))
	return "%.2fe%d" % [value / pow(10.0, exponent), exponent]
#endregion

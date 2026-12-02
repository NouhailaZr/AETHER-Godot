extends MeshInstance3D
class_name Comet
const SPIN_AXIS_COORDINATES = preload("res://scripts/spin_axis_coordinates.gd")
enum ANIMATION_STATE {
	STARTED,
	PAUSED,
	STOPPED,
	RESUMED,
}

@onready var shader_material: ShaderMaterial = self.get_active_material(0) as ShaderMaterial

#debug/metrics related
var total_sim_time: float = 0.0

#switch dateViewport/Panel/DateLabel
# @onready var switch_date: LineEdit = $"/root/Hud/Body/CometTab/Control/SwitchDate/CurrDateLineEdit"
# @onready var switch_date: Label = $"/root/Hud/Viewport/Panel/DateLabel"
var current_date_index: int = 0


# simulation related
var animation_state: ANIMATION_STATE = ANIMATION_STATE.STOPPED
var n_steps: int = 0
var step_counter: int = 0

var angle_per_step: float = 0
var jet_rate: float = 5.0
var jet_rate_sped_up: float = 0
var num_rotation: float = 0
var frequency: float = 0
var freq_sped_up: float = 0

const EARTH_VIEW = Vector3(0.0, 0.0, 10.0)
var velocity_world_dir: Vector3 = Vector3.ZERO

var axis_scene := preload("res://scenes/axis_arrow.tscn")
var emitter_scene := preload("res://scenes/particle_emitter.tscn")

@onready var x_axis: AxisArrow
@onready var y_axis: AxisArrow
@onready var z_axis: AxisArrow
@onready var reverse_y_axis: AxisArrow
@onready var velocity_axis: AxisArrow
@onready var animation_slider: AnimationSlider = $"/root/Hud/Body/TabButtons/AnimationSlider"

@export var light_source: Light3D
@export var comet_collider: CollisionObject3D
var rotation_enabled := false
var starting_rotation: Vector3

var rotation_angle: float = 0.0

var speed_sim: int = 1

var reload_timer: Timer
var syncing_axis_coordinates := false
var simulation_origin := Quaternion.IDENTITY
var applied_parameters: Array = []
var requested_parameters: Array = []
var rebuilding_simulation := false
var is_holding_next := false
var hold_started_next := false
var is_holding_prev := false
var hold_started_prev := false
@onready var hold_start_timer: Timer = get_node("/root/Hud/Body/CometTab/HoldStartTimer")
@onready var repeat_timer: Timer = get_node("/root/Hud/Body/CometTab/RepeatTimer")

func _ready() -> void:
	add_to_group("state_vectors_listener")
	# Orbit trace in the Earth view, with its "Orbit" button (see orbit_trace.gd)
	add_child(OrbitTrace.new())
	var integration_step_field: SanitizedEdit = get_node_or_null("/root/Hud/Body/JetsTab/Control/JetRateEdit")
	if integration_step_field != null:
		update_jet_rate(maxf(float(integration_step_field.text), Util.MIN_INTEGRATION_STEP_MINUTES))
	var _x_axis := axis_scene.instantiate() as AxisArrow
	add_child(_x_axis)
	_x_axis.add_to_group("toggle_axis")
	_x_axis.set_axis_type(AxisArrow.AXIS_TYPE.X)
	_x_axis.set_height(mesh.height)
	
	var _y_axis := axis_scene.instantiate() as AxisArrow
	add_child(_y_axis)
	_y_axis.add_to_group("toggle_axis")
	_y_axis.set_axis_type(AxisArrow.AXIS_TYPE.Y)
	_y_axis.set_height(mesh.height)
	
	var _z_axis := axis_scene.instantiate() as AxisArrow
	add_child(_z_axis)
	_z_axis.add_to_group("toggle_axis")
	_z_axis.set_axis_type(AxisArrow.AXIS_TYPE.Z)
	_z_axis.set_height(mesh.height)

	var _reverse_y_axis := axis_scene.instantiate() as AxisArrow
	# delete arrow head
	
	add_child(_reverse_y_axis)
	_reverse_y_axis.add_to_group("toggle_axis")
	_reverse_y_axis.set_axis_type(AxisArrow.AXIS_TYPE.REVERSE_Y)
	_reverse_y_axis.set_height(mesh.height)
	
	var _velocity_axis := axis_scene.instantiate() as AxisArrow
	add_child(_velocity_axis)
	_velocity_axis.add_to_group("toggle_axis")
	_velocity_axis.set_axis_type(AxisArrow.AXIS_TYPE.VELOCITY)
	_velocity_axis.set_height(mesh.height)
	_velocity_axis.visible = true
	velocity_axis = _velocity_axis
	
	x_axis = _x_axis
	y_axis = _y_axis
	z_axis = _z_axis
	reverse_y_axis = _reverse_y_axis

	# disabled by default
	x_axis.visible = false
	z_axis.visible = false

	starting_rotation = rotation

	get_tree().call_group("sun", "update_sun_axis", mesh.height)
	
	Util.comet_radius = mesh.radius
	update_comet_orientation()
	reload_timer = Timer.new()
	reload_timer.one_shot = true
	reload_timer.wait_time = 0.2
	reload_timer.timeout.connect(_on_reload_timeout)
	add_child(reload_timer)
	update_velocity_axis()

func request_reload():
	if is_instance_valid(reload_timer) and animation_slider.is_stop_enabled() and not rebuilding_simulation:
		requested_parameters = _simulation_parameters()
		reload_timer.start()

func _on_reload_timeout():
	if not animation_slider.is_stop_enabled():
		return
	var paused := animation_state == ANIMATION_STATE.PAUSED
	rebuilding_simulation = true
	animation_stopped()
	quaternion = simulation_origin
	if frequency <= 0 or num_rotation <= 0 or int(num_rotation * frequency * 60 / jet_rate) <= 0:
		animation_slider._on_stop_btn_pressed()
	else:
		animation_started()
		if paused and Util.is_simulation:
			animation_slider._on_pause_btn_pressed()
	rebuilding_simulation = false

func _simulation_parameters() -> Array:
	var values: Array = [mesh.radius, frequency, num_rotation, jet_rate,
		Util.comet_direction, Util.comet_inclination, Util.alpha_p, Util.delta_p,
		Util.sun_direction_vector, Util.sun_comet_distance,
		Util.particle_diameter, Util.particle_density, Util.albedo, current_date_index]
	for emitter: Emitter in get_tree().get_nodes_in_group("emitter"):
		values.append([emitter.get_instance_id(), emitter.latitude, emitter.longitude,
			emitter.speed, emitter.density, emitter.diffusion, emitter.color, emitter.beta])
	return values
		
# Called every frame. 'delta' is the elapsed time since the previous frame.
func _process(_delta: float) -> void:
	# In top view the buttons animate the orbits: the dust simulation is idle
	if animation_slider.is_top_view_active():
		_hide_sim_label()
		return
	if animation_slider.is_stop_enabled() and not rebuilding_simulation:
		var parameters := _simulation_parameters()
		if parameters != applied_parameters and parameters != requested_parameters:
			request_reload()
		# Do not advance particles whose parameters no longer match their buffers.
		if reload_timer.time_left > 0:
			return
	match animation_state:
		ANIMATION_STATE.STARTED, ANIMATION_STATE.RESUMED:
			if n_steps <= 0:
				animation_state = ANIMATION_STATE.STOPPED
				quaternion = Util.equatorial_rotation
				_print_sim_vs_kepler()
			else:
				for _i in speed_sim:
					if n_steps <= 0:
						break
					tick(step_counter)
					n_steps -= 1
					step_counter += 1
				total_sim_time += _delta
		ANIMATION_STATE.PAUSED, ANIMATION_STATE.STOPPED:
			pass


#region Simulation related

## Single elaboration step of the simulation.
## Each tick spawn a new particle from the jet
func tick(n_iteration: int) -> void:
	# var time_passed: float = (n_iteration - 1) / (60 / jet_rate)
	# comet position at the epoch of this step, computed once for all the jets
	_update_sim_comet_state(n_iteration)
	for emitter: Emitter in get_tree().get_nodes_in_group("emitter"):
		# print("tick:%f"%n_iteration)
		emitter.tick_optimized(n_iteration)
	animation_slider.tick()
	rotate_object_local(Vector3.UP, deg_to_rad(angle_per_step))
	# Only the rotation: the geometry of the selected date does not change during SIM
	apply_velocity_axis_from_world_dir()
	_show_sim_epoch(n_iteration)


## Comet position at the epoch of SIM step n_iteration (read by the jets)
var sim_comet_pos := PackedFloat64Array()
var sim_tick_offset_days := 0.0

func _update_sim_comet_state(n_iteration: int) -> void:
	if not Astro.has_scene():
		sim_comet_pos = PackedFloat64Array()
		sim_tick_offset_days = 0.0
		return
	var steps_to_end := step_counter + n_steps - 1 - n_iteration
	sim_tick_offset_days = -steps_to_end * jet_rate * 60.0 / 86400.0
	var comet_now: Array = Astro.propagate(Astro.scene["comet_emit"], Astro.scene["comet_vel"],
		sim_tick_offset_days, Astro.GM_SUN)
	sim_comet_pos = comet_now[0]

## Instant simulation. Basically it spawns all particles at once, without any delay.
## Then it computes the final position of each particle
func instant_simulation() -> void:
	simulation_setup()
	_hide_sim_epoch()
	# print("Instant simulation with n_steps:%d and angle_per_step:%f" % [n_steps, angle_per_step])
	for emitter: Emitter in get_tree().get_nodes_in_group("emitter"):
		emitter.instant_simulation(n_steps, angle_per_step)
	animation_slider.instant_simulation()

func simulation_setup() -> void:
	jet_rate = maxf(jet_rate, Util.MIN_INTEGRATION_STEP_MINUTES)
	Util.jet_rate = jet_rate
	get_tree().call_group("disable", "disable_btn", "LoadBtn")

	# A stopped simulation may leave emitter state calculated with the previous
	# nucleus size. Always rebuild the radius-dependent values before either a
	# progressive or an instant run.
	for emitter: Emitter in get_tree().get_nodes_in_group("emitter"):
		emitter.update_position(mesh.radius)
		emitter.update_acceleration()

	Util.equatorial_rotation = quaternion
	# look_at needs a point: Sun -> comet direction applied to the comet position
	var up := Vector3.UP if absf(Util.sun_direction_vector.normalized().dot(Vector3.UP)) < 0.99 else Vector3.FORWARD
	look_at(global_position + Util.sun_direction_vector, up)
	rotate(transform.basis.y, deg_to_rad(-90))
	transform.basis = transform.basis.orthonormalized()
	Util.orbital_basis = transform.basis
	Util.orbital_transformation = transform
	quaternion = Util.equatorial_rotation
	starting_rotation = rotation

	n_steps = int(num_rotation * frequency * 60 / jet_rate)
	angle_per_step = 1.0 / (frequency * 60.0 / jet_rate) * 360.0
	animation_slider.set_step_rate(100.0 / n_steps)
	simulation_origin = quaternion
	applied_parameters = _simulation_parameters()
	requested_parameters = applied_parameters.duplicate(true)
	update_orbital_position_from_jpl()

	
## Called by play_animation_slider._on_play_btn_pressed
func can_start_simulation() -> bool:
	return frequency > 0 and num_rotation > 0 and int(num_rotation * frequency * 60 / maxf(jet_rate, Util.MIN_INTEGRATION_STEP_MINUTES)) > 0

func animation_started() -> void:
	if not Util.is_simulation:
		instant_simulation()
		return
	match animation_state:
		ANIMATION_STATE.PAUSED:
			animation_state = ANIMATION_STATE.RESUMED
		ANIMATION_STATE.STOPPED:
			animation_state = ANIMATION_STATE.STARTED
		_:
			print("From RESUME to STARTED should never happen")
			pass
			
	if animation_state == ANIMATION_STATE.STARTED:
		simulation_setup()
		for emitter: Emitter in get_tree().get_nodes_in_group("emitter"):
			emitter.set_number_particles(n_steps)
	
		tick(step_counter)
		step_counter += 1
		n_steps -= 1


## Called by play_animation_slider._on_pause_btn_pressed
func animation_paused() -> void:
	animation_state = ANIMATION_STATE.PAUSED
	pass

## Called by play_animation_slider._on_stop_btn_pressed
func animation_stopped() -> void:
	if is_instance_valid(reload_timer):
		reload_timer.stop()
	animation_state = ANIMATION_STATE.STOPPED
	quaternion = simulation_origin

	#reset_rotation()
	# delete all particles
	for emitter: Emitter in get_tree().get_nodes_in_group("emitter"):
		emitter.update_norm()
		emitter.reset_multimesh()

	animation_slider.reset()
	step_counter = 0
	n_steps = 0
	total_sim_time = 0
	_hide_sim_epoch()

	#quaternion = Util.equatorial_rotation
	get_tree().call_group("enable", "enable_btn", "LoadBtn")

	
## Called by play_animation_slider._on_speed_up_btn_pressed
func speed_up(value: int) -> void:
	speed_sim = value
	freq_sped_up = frequency / value
	jet_rate_sped_up = jet_rate / value
	n_steps = int(num_rotation * freq_sped_up * 60 / jet_rate_sped_up)
	angle_per_step = 1 / (freq_sped_up * 60 / jet_rate_sped_up) * 360

	
#endregion Simulation related

## Called by JetTable._on_add_jet_entry_btn_pressed
func spawn_emitter_at(latitude: float, longitude: float, emitter: Emitter) -> void:
	# print("Latitude:" + str(latitude) + " Longitude:" + str(longitude))
	# +90 so that it spawn correctly
	var emitter_pos := Util.latlon_to_vector3(latitude, longitude + 90, mesh.radius)
	emitter.position = emitter_pos
	emitter.enabled = rotation_enabled
	emitter.comet_collider = comet_collider
	emitter.light_source = light_source
	emitter.add_to_group("emitter")
	add_child(emitter)
	# this is needed so that when I load the data, the particle mesh is updated correctly. 
	# it's after add_child since particle_mesh is initialized in the _ready function
	# the radius is 1/25 of the comet, chosen arbitrarly
	emitter.particle_mesh.mesh.radius = mesh.radius * (1.0 / 25)
	emitter.particle_mesh.mesh.height = emitter.particle_mesh.mesh.radius * 2


## Called by JetTable.remove_jet_entry
func remove_emitter(emitter_id: int) -> void:
	var emitter: Emitter = instance_from_id(emitter_id)
	emitter.remove_from_group("emitter")
	emitter.destroy_multimesh()
	emitter.queue_free()
	pass

func trigger_rotation() -> void:
	rotation_enabled = not rotation_enabled
	for emitter in get_tree().get_nodes_in_group("emitter"):
		emitter.enabled = rotation_enabled
func reset_rotation() -> void:
	rotation_enabled = false
	for emitter in get_tree().get_nodes_in_group("emitter"):
		emitter.enabled = rotation_enabled
	rotation = starting_rotation

func toggle_nucleus_grid() -> void:
	if not shader_material:
		return
	var is_grid_enabled: bool = shader_material.get_shader_parameter("grid_enabled")
	shader_material.set_shader_parameter("grid_enabled", not is_grid_enabled)


## These methods are called by SanitizedEdit through call_group() mechanism
#region Update methods

func update_radius(value: float) -> void:
	#print_debug("[UPDATE RADIUS] Before:"+str(mesh.radius)+" After:"+str(value))
	if Util.PRINT_UPDATE_METHOD: print("Updated comet radius:%f"%value)
	Util.comet_radius = value
	mesh.set_radius(value)
	$CometArea/CometCollisionShape.shape.set_radius(value - 0.0001)
	mesh.set_height(value * 2)
	if x_axis:
		x_axis.set_height(mesh.height)
	if y_axis:
		y_axis.set_height(mesh.height)
	if z_axis:
		z_axis.set_height(mesh.height)
	if reverse_y_axis:
		reverse_y_axis.set_height(mesh.height)
	if velocity_axis:
		velocity_axis.set_height(mesh.height)
	# update position and size of sun axis
	get_tree().call_group("sun", "update_sun_axis", value * 2)
	# print("calling update_position on emitter\n")
	get_tree().call_group("emitter", "update_position", value)
## Deprecated
# func update_height(value: float) -> void:
# 	#print_debug("[UPDATE HEIGHT] Before:"+str(mesh.height)+" After:"+str(value))
# 	mesh.set_height(value)
func update_direction_rotation(value: float) -> void:
	if Util.PRINT_UPDATE_METHOD: print("Updated comet PA:%f"%value)
	Util.comet_direction = fposmod(value, 360.0)
	# The 3D orientation uses the pole RA/Dec: they must be updated first
	update_ra_dec_from_pa_incl()
	update_comet_orientation()
	update_velocity_axis()
	
func update_inclination_rotation(value: float) -> void:
	if Util.PRINT_UPDATE_METHOD: print("Updated comet inclination:%f"%value)
	# The rendering code historically stores the opposite sign internally.
	# The UI and coordinate transformations always use the documented value.
	Util.comet_inclination = - value
	update_ra_dec_from_pa_incl()
	update_comet_orientation()
	update_velocity_axis()
	
#jets related
func update_jet_rate(value: float) -> void:
	var safe_value := maxf(value, Util.MIN_INTEGRATION_STEP_MINUTES)
	if Util.PRINT_UPDATE_METHOD: print("Updated integration step:%f" % safe_value)
	jet_rate = safe_value
	Util.jet_rate = safe_value
func update_num_rotation(value: float) -> void:
	if Util.PRINT_UPDATE_METHOD: print("Updated num_rotation:%f"%value)
	num_rotation = value
func update_frequency(value: float) -> void:
	if Util.PRINT_UPDATE_METHOD: print("Updated frequency:%f"%value)
	frequency = value
func update_scale(value: float) -> void:
	if Util.PRINT_UPDATE_METHOD: print("Updated scale:%f"%value)
	Util.scale = value

# simulation related
func update_albedo(value: float) -> void:
	if Util.PRINT_UPDATE_METHOD: print("Updated albedo:%f"%value)
	Util.albedo = value
	# Qpr = 1 + albedo: beta and accelerations change
	get_tree().call_group("emitter", "update_acceleration")
func update_particle_diameter(value: float) -> void:
	if Util.PRINT_UPDATE_METHOD: print("Updated particle_diameter:%f"%value)
	Util.particle_diameter = value
	get_tree().call_group("emitter", "update_acceleration")
func update_particle_density(value: float) -> void:
	if Util.PRINT_UPDATE_METHOD: print("Updated particle_density:%f"%value)
	Util.particle_density = value
	get_tree().call_group("emitter", "update_acceleration")
func update_sun_comet_distance(value: float) -> void:
	if Util.PRINT_UPDATE_METHOD: print("Updated sun_comet_distance:%f"%value)
	Util.sun_comet_distance = value
	get_tree().call_group("emitter", "update_acceleration")

# jpl related
func update_alpha_p(value: float, booted: bool = true) -> void:
	# to prevent to being called at startup
	if not booted:
		return
	if Util.PRINT_UPDATE_METHOD: print("Updated alpha_p:%f"%value)
	Util.alpha_p = value
	if Util.jpl_data == null or Util.jpl_data.size() == 0:
		Util.create_popup("JPL data not loaded", "Please first load JPL data to compute ecliptic and orbital coordinates.")
		return
	update_pa_incl()
	update_lambda_beta()
	update_i_phi()
	update_subsolar_latitude()
	update_velocity_axis()
func update_delta_p(value: float, booted: bool = true) -> void:
	# to prevent to being called at startup
	if not booted:
		return
	if Util.PRINT_UPDATE_METHOD: print("Updated delta_p:%f"%value)
	Util.delta_p = value
	if Util.jpl_data == null or Util.jpl_data.size() == 0:
		Util.create_popup("JPL data not loaded", "Please first load JPL data to compute ecliptic and orbital coordinates.")
		return
	update_pa_incl()
	update_lambda_beta()
	update_i_phi()
	update_subsolar_latitude()
	update_velocity_axis()
	
func update_pa_incl() -> void:
	if not _has_current_ephemeris():
		return
	var target_ra := float(Util.jpl_data[current_date_index]["right_ascension"])
	var target_dec := float(Util.jpl_data[current_date_index]["declination"])
	var result: Dictionary = SPIN_AXIS_COORDINATES.equatorial_to_sky(
		Util.alpha_p, Util.delta_p, target_ra, target_dec)
	var inclination_ui := float(result["inclination"])

	syncing_axis_coordinates = true
	Util.comet_direction = float(result["pa"])
	Util.comet_inclination = -inclination_ui
	_set_slider_field_without_signal(Util.comet_pa_line_edit, Util.comet_direction)
	_set_slider_field_without_signal(Util.comet_incl_line_edit, inclination_ui)
	syncing_axis_coordinates = false
	update_comet_orientation()
	update_velocity_axis()

func update_ra_dec_from_pa_incl() -> void:
	if syncing_axis_coordinates or not _has_current_ephemeris():
		return
	var target_ra := float(Util.jpl_data[current_date_index]["right_ascension"])
	var target_dec := float(Util.jpl_data[current_date_index]["declination"])
	var inclination_ui := -Util.comet_inclination
	var result: Dictionary = SPIN_AXIS_COORDINATES.sky_to_equatorial(
		Util.comet_direction, inclination_ui, target_ra, target_dec)

	syncing_axis_coordinates = true
	Util.alpha_p = float(result["ra"])
	Util.delta_p = float(result["dec"])
	var ra_field: SliderWithLineEdit = get_node("/root/Hud/Body/CometTab/Control/AlphaPSanEdit")
	var dec_field: SliderWithLineEdit = get_node("/root/Hud/Body/CometTab/Control/DeltaPSanEdit")
	_set_slider_field_without_signal(ra_field, Util.alpha_p)
	_set_slider_field_without_signal(dec_field, Util.delta_p)
	update_lambda_beta()
	update_i_phi()
	update_subsolar_latitude()
	syncing_axis_coordinates = false

func _has_current_ephemeris() -> bool:
	return (Util.jpl_data != null
		and Util.jpl_data.size() > 0
		and current_date_index >= 0
		and current_date_index < Util.jpl_data.size()
		and Util.jpl_data[current_date_index].has("right_ascension")
		and Util.jpl_data[current_date_index].has("declination"))

func _set_slider_field_without_signal(field: SliderWithLineEdit, value: float) -> void:
	field.set_value(value, false)
	field.line_edit.property_value = value
	field.line_edit.previous_value = value
func update_lambda_beta() -> void:
	var alpha_rad := deg_to_rad(Util.alpha_p)
	var delta_rad := deg_to_rad(Util.delta_p)
	const eps := deg_to_rad(23.43929111)
	var lambda := atan2(sin(alpha_rad) * cos(eps) + tan(delta_rad) * sin(eps), cos(alpha_rad))
	var beta := asin(sin(delta_rad) * cos(eps) - cos(delta_rad) * sin(eps) * sin(alpha_rad))
	lambda = fmod(lambda + 2 * PI, 2 * PI)
	# print("Updated lambda:%f beta:%f" % [rad_to_deg(lambda), rad_to_deg(asin(beta))])
	Util.lambda = rad_to_deg(lambda)
	Util.beta = rad_to_deg(beta)
	#  only 2 decimals
	Util.lambda_line_edit.text = str("%.2f" % Util.lambda)
	Util.beta_line_edit.text = str(" %.2f" % Util.beta)
func update_i_phi() -> void:
	var lambda := deg_to_rad(Util.lambda)
	var beta := deg_to_rad(Util.beta)
	var asc_node_long: float = deg_to_rad(Util.om) # Omega
	var incl: float = deg_to_rad(Util.incl) # i
	var arg_perihelion: float = deg_to_rad(Util.w) # omega(w)

	# ecliptic to equatorial conversion
	var x_e := cos(beta) * cos(lambda)
	var y_e := cos(beta) * sin(lambda)
	var z_e := sin(beta)

	var p := Vector3(x_e, y_e, z_e)

	# rotation of Omega around Z
	var rz_omega := Basis(
		Vector3(cos(asc_node_long), -sin(asc_node_long), 0),
		Vector3(sin(asc_node_long), cos(asc_node_long), 0),
		Vector3(0, 0, 1)
	)
	var p1 := rz_omega * p


	# rotation of i around X
	var rx_i := Basis(
		Vector3(1, 0, 0),
		Vector3(0, cos(incl), -sin(incl)),
		Vector3(0, sin(incl), cos(incl))
	)

	var p2 := rx_i * p1

	# rotation of w around Z
	var rz_w := Basis(
		Vector3(cos(arg_perihelion), -sin(arg_perihelion), 0),
		Vector3(sin(arg_perihelion), cos(arg_perihelion), 0),
		Vector3(0, 0, 1)
	)
	var p3 := rz_w * p2

	
	#  back to spherical coordinates
	var phi := atan2(p3.x, p3.y)
	phi = rad_to_deg(phi) + 180
	var I := acos(p3.z)
	I = rad_to_deg(I)
	Util.i_line_edit.text = str("%.2f" % I)
	Util.i = I
	Util.phi_line_edit.text = str("%.2f" % phi)
	Util.phi = phi

func update_subsolar_latitude() -> void:
	var I := deg_to_rad(Util.i)
	var phi := deg_to_rad(Util.phi)
	# if Util.jpl_data == null or Util.jpl_data.size() == 0:
	# 	Util.create_popup("JPL data not loaded", "Please load JPL data to compute ecliptic and orbital elements.")
	# 	return
	var true_anomaly := deg_to_rad(float(Util.jpl_data[current_date_index]["true_anomaly"]))
	# var I := deg_to_rad(133.9)
	# var phi := deg_to_rad(245.1)
	# var true_anomaly := deg_to_rad(272.6)
	Util.subsolar_latitude = asin(sin(I) * sin(true_anomaly + phi))
	# 3D angle Sun - nucleus equator (warns if it differs from the formula above)
	if Astro.has_scene():
		var lat_3d := Astro.subsolar_latitude_deg(Astro.pole_godot(Util.alpha_p, Util.delta_p))
		if absf(lat_3d - rad_to_deg(Util.subsolar_latitude)) > 0.01:
			push_warning("Subsolar latitude: 3D geometry %.3f°, original formula %.3f°" % [lat_3d, rad_to_deg(Util.subsolar_latitude)])
		Util.subsolar_latitude = deg_to_rad(lat_3d)
	Util.subsolar_lat_line_edit.text = str("%.2f" % rad_to_deg(Util.subsolar_latitude))
	# print("I: ", I)
	# print("phi: ", phi)
	# print("true_anomaly: ", true_anomaly)
	# print("Util.subsolar_latitude: ", Util.subsolar_latitude)
	# print("Util.subsolar_lat_line_edit.text: ", Util.subsolar_lat_line_edit.text)

func update_velocity_axis() -> void:
	if not is_node_ready():
		return
	if velocity_axis == null:
		return
	if Util.jpl_data == null or Util.jpl_data.size() == 0:
		return
	if current_date_index < 0 or current_date_index >= Util.jpl_data.size():
		return

	if Astro.has_scene():
		# Velocity relative to the Earth (apparent motion, Horizons Sky_mot_PA)
		velocity_world_dir = Astro.scene["velocity_relative"]
		apply_velocity_axis_from_world_dir()
		return

	var camera: Camera3D = get_node_or_null("/root/Hud/Viewport/Panel/CoordinateGrid/AspectRatioContainer/SubViewportContainer/SubViewport/RotatingCamera")
	if camera == null:
		return

	var entry: Dictionary = Util.jpl_data[current_date_index]
	# The requested velocity arrow represents the apparent motion on the sky.
	# JPL supplies its astronomical position angle in Sky_mot_PA (quantity 47).
	var sky_motion_pa: float = float(entry.get("sky_motion_pa", 0.0))
	var pa_rad: float = deg_to_rad(sky_motion_pa)

	var cam_up: Vector3 = camera.global_transform.basis.y.normalized()
	var cam_right: Vector3 = camera.global_transform.basis.x.normalized()

	velocity_world_dir = (-sin(pa_rad) * cam_right + cos(pa_rad) * cam_up).normalized()

	apply_velocity_axis_from_world_dir()

func apply_velocity_axis_from_world_dir() -> void:
	if velocity_axis == null:
		return
	if velocity_world_dir.length_squared() < 1e-12:
		return

	var local_dir: Vector3 = global_transform.basis.inverse() * velocity_world_dir
	local_dir = local_dir.normalized()

	velocity_axis.set_height(mesh.height)
	velocity_axis.set_velocity_direction(local_dir)

#region switch date
func switch_date_set_date(date: String, reset: bool = false) -> void:
	if Util.jpl_data == null or Util.jpl_data.size() == 0:
		return

	if reset:
		current_date_index = 0
	else:
		for i in range(Util.jpl_data.size()):
			if date == Util.row_date_string(i):
				current_date_index = i
				break

	Util.date_label.text = date
	_hide_sim_label() # the SIM epoch label belongs to the previous date
	Util.nucleus_date_label.text = date

	# Physical geometry (Sun, comet and Earth positions) before everything else
	update_orbital_position_from_jpl()
	update_pa_incl()
	update_lambda_beta()
	update_i_phi()
	update_subsolar_latitude()
	get_tree().call_group("rotating_camera", "refresh_camera_transform")
	
	var current_entry: Dictionary = Util.jpl_data[current_date_index]
	# Sun panel from the 3D geometry; without it, from the ephemeris table
	var geo: Dictionary = Astro.scene
	Util.sun_pa_line_edit.set_value(float(geo.get("sun_pa", current_entry["sun_pa"])))
	Util.psang = float(current_entry.get("psang", current_entry.get("sun_pa", 0.0)))
	Util.psamv = float(current_entry.get("psamv", current_entry.get("sky_motion_pa", 0.0)))
	Util.sky_motion_pa = float(current_entry.get("sky_motion_pa", Util.psamv))
	Util.sun_incl_line_edit.set_value(float(geo.get("sto", current_entry["sto"])))
	Util.sun_dist_line_edit.set_value(float(geo.get("r", current_entry["sun_distance_r"])))
	Util.scale_line_edit.set_value(float(geo.get("delta", current_entry["delta"])))
	# Computed values: read-only while the geometry comes from the ephemerides
	_set_sun_panel_read_only(Astro.has_scene())

	update_velocity_axis()
	update_coordinate_grid_labels()
	if not Util.is_simulation and animation_slider.is_stop_enabled() and not animation_slider.is_top_view_active():
		request_reload()
	
## update grid labels
func update_coordinate_grid_labels() -> void:
	if Util.jpl_data == null or Util.jpl_data.size() == 0:
		return
	var ra: float = float(Util.jpl_data[current_date_index]["right_ascension"])
	var dec: float = float(Util.jpl_data[current_date_index]["declination"])
	if not Util.fov_arcmin:
		return
	var zoom_factor := Util.starting_visible_area / Util.visible_area
	var fov_arcsec := Util.fov_arcmin * 60.0
	fov_arcsec /= zoom_factor
	var fov_deg := fov_arcsec / 3600.0
	# 5 columns -> 4 spaces between labels
	var fov_step := fov_deg / 4.0

	Util.ra_center_label.text = "%.3f°" % ra
	Util.dec_center_label.text = "%.3f°" % dec
	Util.ra_left_label.text = "%.3f°" % (ra - fov_step)
	Util.ra_right_label.text = "%.3f°" % (ra + fov_step)
	Util.dec_left_label.text = "%.3f°" % clamp(dec - fov_step, -90, 90)
	Util.dec_right_label.text = "%.3f°" % clamp(dec + fov_step, -90, 90)

# called by CometTab._on_prev_date_btn_pressed
func switch_date_prev_date() -> void:
	_switch_date_prev_next_date(-1, 0)

func switch_date_first_date() -> void:
	_switch_date_prev_next_date(-1, -1)

func switch_date_last_date() -> void:
	_switch_date_prev_next_date(1, 1)

# called by CometTab._on_next_date_btn_pressed
func switch_date_next_date() -> void:
	_switch_date_prev_next_date(1, 0)


func _switch_date_prev_next_date(prev_next: int, first_last: int) -> void:
	if Util.jpl_data == null or Util.jpl_data.size() == 0:
		Util.create_popup("JPL data not loaded", "Please load JPL data to switch dates.")
		return
	# current_date_index-1 or +1 based on prev_next
	current_date_index += prev_next
	# first/last are checked first: "|<" on the first row must stay there
	if first_last == 1:
		current_date_index = Util.jpl_data.size() - 1
	elif first_last == -1:
		current_date_index = 0
	elif current_date_index < 0:
		current_date_index = Util.jpl_data.size() - 1
	elif current_date_index >= Util.jpl_data.size():
		current_date_index = 0
	switch_date_set_date(Util.row_date_string(current_date_index))

func switch_date_load_saved_date(saved_date: String) -> void:
	if Util.jpl_data == null or Util.jpl_data.size() == 0:
		return

	for i in range(Util.jpl_data.size()):
		if Util.row_date_string(i) == saved_date:
			current_date_index = i
			switch_date_set_date(saved_date)
			return
	# date not found: first row
	push_warning("Saved date not found in the JPL data: " + saved_date)
	current_date_index = 0
	switch_date_set_date(Util.row_date_string(0))

#endregion switch date


#endregion Update methods


func point_y_axis_toward(target_position: Vector3) -> void:
	var current_origin := global_transform.origin
	var direction := target_position - current_origin

	if direction.length_squared() < 1e-12:
		return

	direction = direction.normalized()

# We want the object's local Y-axis (Vector3.UP in its local untransformed space)
# to align with the 'direction' vector (which is in global space).
# The Quaternion(from_vector, to_vector) constructor creates a quaternion
# that represents the shortest rotation from 'from_vector' to 'to_vector'.
# Thanks Gemini 2.5
	var target_orientation_quat := Quaternion(Vector3.UP, direction).normalized()


# Set the object's orientation using this quaternion.
# This directly sets the rotation part of the global_transform.
	# var new_quat := Quaternion(Vector3.UP, direction).normalized()
	quaternion = target_orientation_quat
	
# For debugging:
# var final_basis = Basis(target_orientation_quat)
# print("Target Y (World):%s" % str(final_basis.y)) # Should be 'direction'
# print("New Basis X (World):%s" % str(final_basis.x))
# print("New Basis Z (World):%s" % str(final_basis.z))
# print("New Basis (World):%s\n---" % str(final_basis))

func update_comet_orientation() -> void:
	if not is_node_ready():
		return
	if Astro.has_scene():
		# Spin axis from the pole RA/Dec
		point_y_axis_toward(global_transform.origin + Astro.pole_godot(Util.alpha_p, Util.delta_p))
		get_tree().call_group("emitter", "update_norm")
		simulation_origin = quaternion
		return
	# Without ephemerides: original behaviour based on PA and inclination
	# Convert to radians
	var azimuth_rad := deg_to_rad(Util.comet_direction)
	var inclination_rad := deg_to_rad(-Util.comet_inclination - 90)

	# Spherical to Cartesian conversion
	var x := sin(inclination_rad) * sin(azimuth_rad)
	var y := cos(inclination_rad)
	var z := sin(inclination_rad) * cos(azimuth_rad)

	var direction := Vector3(x, y, z).normalized()
	direction = direction.rotated(Vector3.LEFT, deg_to_rad(-90))
	point_y_axis_toward(global_transform.origin + direction)
	get_tree().call_group("emitter", "update_norm")
	simulation_origin = quaternion

func rerun_instant_simulation_for_new_date() -> void:
	get_tree().call_group("animation", "animation_stopped")
	instant_simulation()


func _on_next_btn_button_down() -> void:
	is_holding_next = true
	switch_date_next_date()
	hold_start_timer.start()

func _on_next_btn_button_up() -> void:
	is_holding_next = false
	hold_start_timer.stop()
	repeat_timer.stop()

func _on_prev_btn_button_down() -> void:
	is_holding_prev = true
	switch_date_prev_date()
	hold_start_timer.start()

func _on_prev_btn_button_up() -> void:
	is_holding_prev = false
	hold_start_timer.stop()
	repeat_timer.stop()

func _on_hold_start_timer_timeout_forward() -> void:
	if is_holding_next or is_holding_prev:
		repeat_timer.start()

func _on_repeat_timer_timeout_forward() -> void:
	if is_holding_next:
		switch_date_next_date()
	elif is_holding_prev:
		switch_date_prev_date()


#region Heliocentric geometry and top view
## Geometry of the selected date (comet at the origin).
func update_orbital_position_from_jpl() -> void:
	if not _has_current_ephemeris():
		return
	Astro.compute_scene_geometry(Util.jpl_data[current_date_index])
	global_position = Vector3.ZERO
	# Same convention as the original code: unit vector Sun -> comet
	Util.sun_direction_vector = -Astro.scene["to_sun"]
	get_tree().call_group("sun", "update_sun_orientation")

#region SIM epoch
## During SIM: light towards the Sun of each step and label with km travelled.
var _sim_label: Label
var _sim_prev_pos := PackedFloat64Array()
var _sim_travelled_km := 0.0

func _show_sim_epoch(n_iteration: int) -> void:
	if not _has_current_ephemeris() or not Astro.has_scene():
		return
	_sim_last_iteration = n_iteration
	var steps_to_end := step_counter + n_steps - 1 - n_iteration
	var dt_days := jet_rate * 60.0 / 86400.0
	var geo := Astro.epoch_geometry(-steps_to_end * dt_days)
	var comet_now: PackedFloat64Array = geo["comet_pos"]
	if n_iteration == 0 or _sim_prev_pos.size() != 3:
		_sim_travelled_km = 0.0
	else:
		_sim_travelled_km += Astro.v_len(Astro.v_sub(comet_now, _sim_prev_pos)) * Astro.AU_KM
	_sim_prev_pos = comet_now
	# light and Sun axis in the direction of the Sun at this epoch
	var to_sun_now: Vector3 = geo["to_sun"]
	var sun_turn := rad_to_deg(to_sun_now.angle_to(Astro.scene["to_sun"]))
	get_tree().call_group("sun", "show_sun_direction", to_sun_now)
	var entry: Dictionary = Util.jpl_data[current_date_index]
	var jd_now := Astro.date_to_jd(str(entry["date"]), str(entry["time"])) - steps_to_end * dt_days
	if _sim_label == null:
		_sim_label = Util.date_label.duplicate() as Label
		_sim_label.name = "SimEpochLabel"
		Util.date_label.get_parent().add_child(_sim_label)
		_sim_label.anchor_top = Util.date_label.anchor_top - 0.032
		_sim_label.anchor_bottom = Util.date_label.anchor_bottom - 0.032
		# smaller than the date label, so the whole line fits in the view
		_sim_label.add_theme_font_size_override("font_size",
			roundi(Util.date_label.get_theme_font_size("font_size") * 0.8))
	_sim_label.add_theme_color_override("font_color", Util.date_label.get_theme_color("font_color"))
	# epoch values in the panels (_show_sim_values)
	_sim_label.text = "SIM | travelled %.2f million km | Sun turned %.1f°" % [
		_sim_travelled_km / 1.0e6, sun_turn]
	_sim_label.visible = true
	_show_sim_values(geo, jd_now)

## SIM epoch label hidden (top view, date changed); shown again at the next SIM step.
func _hide_sim_label() -> void:
	if _sim_label != null and _sim_label.visible:
		_sim_label.visible = false

## Back to the observed date: label hidden, light in the observed Sun direction.
func _hide_sim_epoch() -> void:
	_sim_prev_pos = PackedFloat64Array()
	_sim_travelled_km = 0.0
	_sim_last_iteration = -1
	if _sim_label != null:
		_sim_label.visible = false
	get_tree().call_group("sun", "update_sun_orientation")
	restore_observed_display()

#region SIM values in real time
## During SIM the panels show the values of each step (display only).
var _sim_values_shown := false
var _sim_last_iteration := -1

## SanitizedEdit scripts extend Control on LineEdit nodes: text is set dynamically.
func _show_sim_values(geo: Dictionary, jd_now: float) -> void:
	var date := Astro.jd_to_string(jd_now)
	Util.date_label.text = date
	Util.nucleus_date_label.text = date
	Util.sun_dist_line_edit.set("text", str(float(geo["r"])))
	Util.scale_line_edit.set("text", str(float(geo["delta"])))
	_show_ccd_scale(float(geo["delta"]))
	Util.sun_pa_line_edit.set_value(float(geo["sun_pa"]), false)
	Util.sun_incl_line_edit.set_value(float(geo["sto"]), false)
	var sky: Dictionary = SPIN_AXIS_COORDINATES.equatorial_to_sky(
		Util.alpha_p, Util.delta_p, float(geo["ra"]), float(geo["dec"]))
	Util.comet_pa_line_edit.set_value(float(sky["pa"]), false)
	Util.comet_incl_line_edit.set_value(float(sky["inclination"]), false)
	var pole := Astro.pole_godot(Util.alpha_p, Util.delta_p)
	var to_sun: Vector3 = geo["to_sun"]
	Util.subsolar_lat_line_edit.text = "%.2f" % rad_to_deg(asin(clampf(pole.dot(to_sun), -1.0, 1.0)))
	_show_net_acceleration(float(geo["r"]))
	get_tree().call_group("emitter", "show_dust_at_distance", float(geo["r"]))
	if not _sim_values_shown:
		_sim_values_shown = true
		_set_spin_axis_read_only(true)

## Back to the values of the selected date (STOP, INST, before a save).
func restore_observed_display() -> void:
	if not _sim_values_shown:
		return
	_sim_values_shown = false
	_set_spin_axis_read_only(false)
	if not _has_current_ephemeris() or not Astro.has_scene():
		return
	var date := Util.row_date_string(current_date_index)
	Util.date_label.text = date
	Util.nucleus_date_label.text = date
	Util.sun_dist_line_edit.set("text", str(Util.sun_dist_line_edit.property_value))
	Util.scale_line_edit.set("text", str(Util.scale_line_edit.property_value))
	_show_ccd_scale(Util.earth_comet_delta)
	Util.sun_pa_line_edit.set_value(float(Astro.scene["sun_pa"]), false)
	Util.sun_incl_line_edit.set_value(float(Astro.scene["sto"]), false)
	Util.comet_pa_line_edit.set_value(Util.comet_direction, false)
	Util.comet_incl_line_edit.set_value(-Util.comet_inclination, false)
	Util.subsolar_lat_line_edit.text = "%.2f" % rad_to_deg(Util.subsolar_latitude)
	_show_net_acceleration(Util.sun_comet_distance)
	get_tree().call_group("emitter", "update_acceleration")

## After a save during SIM (navbar.gd): shows again the values of the current epoch.
func refresh_sim_display() -> void:
	if animation_state != ANIMATION_STATE.STOPPED and Util.is_simulation \
			and _sim_last_iteration >= 0 and not animation_slider.is_top_view_active():
		_show_sim_epoch(_sim_last_iteration)

## CCD panel: km/pixel and FOV (km) for a given Delta (text only).
func _show_ccd_scale(delta_au: float) -> void:
	var km_pixel := sin(Util.tel_resolution / 206265) * delta_au * (Util.AU / 1000)
	var km_pixel_field := get_node_or_null("/root/Hud/Body/ScaleTab/Control/TelResLineEdit") as LineEdit
	var fov_km_field := get_node_or_null("/root/Hud/Body/ScaleTab/Control/FOVKmLineEdit") as LineEdit
	if km_pixel_field:
		km_pixel_field.text = str(int(round(km_pixel)))
	if fov_km_field:
		fov_km_field.text = str(int(round(Util.tel_image_size * km_pixel)))

## Dust panel Accel.: net acceleration of the grains (gravity - radiation pressure).
func _show_net_acceleration(distance_au: float) -> void:
	var dust := Util.calculate_dust_radiation(Util.particle_diameter, Util.particle_density, distance_au)
	Util.accel_val_line_edit.text = "N/A" if dust.is_empty() else String.num(float(dust["net"]), 10)

## PA and inclination read-only during SIM.
func _set_spin_axis_read_only(read_only: bool) -> void:
	_set_fields_read_only([Util.comet_pa_line_edit.line_edit, Util.comet_incl_line_edit.line_edit],
		[Util.comet_pa_line_edit.slider, Util.comet_incl_line_edit.slider], read_only)
#endregion
#endregion

## Sun panel and Delta read-only with the ephemerides.
func _set_sun_panel_read_only(read_only: bool) -> void:
	_set_fields_read_only([Util.sun_dist_line_edit, Util.scale_line_edit,
		Util.sun_pa_line_edit.line_edit, Util.sun_incl_line_edit.line_edit],
		[Util.sun_pa_line_edit.slider, Util.sun_incl_line_edit.slider], read_only)

## Fields and sliders read-only, with grey text.
func _set_fields_read_only(edits: Array, sliders: Array, read_only: bool) -> void:
	for edit: Control in edits:
		edit.set("editable", not read_only)
		edit.add_theme_color_override("font_uneditable_color", AetherTheme.TEXT_SECONDARY)
	for slider: Slider in sliders:
		slider.editable = not read_only

## End of SIM: prints for every jet the error of the SIM against Kepler/RK4.
func _print_sim_vs_kepler() -> void:
	if not _has_current_ephemeris() or not Astro.has_scene():
		return
	# results first, so the title can name the reference actually used
	var emitters: Array[Emitter] = []
	var results: Array[Dictionary] = []
	var any_kepler := false
	var any_rk4 := false
	for emitter: Emitter in get_tree().get_nodes_in_group("emitter"):
		var res := emitter.compare_sim_with_kepler()
		if res.is_empty():
			continue
		emitters.append(emitter)
		results.append(res)
		if emitter.beta < 1.0:
			any_kepler = true
		else:
			any_rk4 = true
	if results.is_empty():
		return
	# reference: Kepler if beta < 1, RK4 if beta >= 1
	var title := "SIM vs Kepler/RK4 check" if any_kepler and any_rk4 else ("SIM vs Kepler check" if any_kepler else "SIM vs RK4 check")
	print_rich("[b]%s[/b] (integration step %.1f min, %.2f days simulated): Verlet vs reference solution, central particles" % [
		title, Util.jet_rate, float(results[0]["oldest_days"])])
	for idx: int in range(results.size()):
		var emitter := emitters[idx]
		var res := results[idx]
		var reference := "exact Kepler" if emitter.beta < 1.0 else "RK4 30-min steps"
		print("  jet %d (beta %.4f, reference %s): %d particles; oldest (%.2f days) at %.1f km from the nucleus, error %.4f km (%s of the distance); max error %.4f km, mean %.4f km, max relative error %s" % [
			emitter.jet_id, emitter.beta, reference, int(res["count"]), float(res["oldest_days"]), float(res["oldest_dist_km"]),
			float(res["oldest_err_km"]), _sci(float(res["oldest_err_km"]) / maxf(float(res["oldest_dist_km"]), 1e-12)),
			float(res["max_km"]), float(res["mean_km"]), _sci(float(res["max_rel"]))])

## Scientific notation (e.g. 1.23e-7): GDScript format strings have no %e.
static func _sci(x: float) -> String:
	if x == 0.0:
		return "0"
	var exponent := floori(log(absf(x)) / log(10.0))
	return "%.2fe%d" % [x / pow(10.0, exponent), exponent]

## Key C: comparison between the new and the original law of motion (INST).
func _unhandled_key_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_C:
		Emitter.compare_laws = not Emitter.compare_laws
		if Emitter.compare_laws:
			print_rich("[b]Law comparison: ON[/b] - jet color = solar-gravity law, orange = original law (press C to turn off)")
		else:
			print("Law comparison: OFF")
		if can_start_simulation() and _has_current_ephemeris() and not animation_slider.is_top_view_active():
			rerun_instant_simulation_for_new_date()

## Selects the date of row index (used by the top view).
func switch_date_to_index(index: int) -> void:
	if Util.jpl_data == null or Util.jpl_data.size() == 0:
		return
	index = clampi(index, 0, Util.jpl_data.size() - 1)
	switch_date_set_date(Util.row_date_string(index))

## Horizons state vectors arrived: recomputes the current date.
func on_state_vectors_ready() -> void:
	# by index: the date label may show another epoch (SIM, top view animation)
	if _has_current_ephemeris():
		switch_date_to_index(current_date_index)
#endregion

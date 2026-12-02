
extends Node3D
class_name Emitter
# const N_POINTS = 5
# const N_POINTS = 0

# @onready var comet: MeshInstance3D = $"/root/World/CometMesh"

var _point_mesh: PointMesh

var particle_mesh: MeshInstance3D

# properties of emitter/jet_entry
var jet_id: int
var speed: float
var latitude: float
var longitude: float
## Total number of particles emitted by this jet at each integration step.
var density: int = 1
var diffusion: float
var color: Color

## acceleration of a single particle
var a: float = 0.0
## beta_eff (with albedo), used in the dynamics
var beta: float = 0.0
## Dust of this jet: diameter (mm) and density (g/cm³); <= 0 = Dust panel value
var grain_diameter: float = -1.0
var grain_density: float = -1.0
## Emitted when acceleration and beta of this jet change
signal acceleration_updated(acceleration: float, beta_value: float, net_acceleration: float)

# SIM: position and velocity of every grain relative to the nucleus (AU, AU/day)
var rel_pos: PackedFloat64Array = PackedFloat64Array()
var rel_vel: PackedFloat64Array = PackedFloat64Array()
var _comet_pos_prev_tick: PackedFloat64Array = PackedFloat64Array()
# SIM vs Kepler check: emission epoch (days) and jet velocity of every grain
var _spawn_offset_days: PackedFloat64Array = PackedFloat64Array()
var _spawn_rel_vel: PackedFloat64Array = PackedFloat64Array()
var _tick_offset_days := 0.0

## Key C (INST): new law (jet color) against original law (COMPARE_COLOR)
static var compare_laws: bool = false
const COMPARE_COLOR := Color(1.0, 0.45, 0.1) ## orange: original law

#multimesh
var mm_emitter: MultiMeshInstance3D = MultiMeshInstance3D.new()
var global_positions: Array[Vector3] ## global position of the mm_emitter at each instance spawned
var initial_positions: Array[Vector3] ## initial position of the mm_emitter at each instance spawned
var time_alive: Array[int] = [] # number of ticks each particle has been alive
var total_space: Array[float] = [] # total space travelled by the particles

#sim related
var num_particles: int = 0

var is_lit: bool = true
@export var enabled: bool = true
@export var light_source: Light3D
@export var comet_collider: CollisionObject3D
var norm: Vector3 = Vector3(0, 1, 0)
var initial_norm: Vector3 = Vector3(0, 1, 0)
# Called when the node enters the scene tree for the first time.
func _ready() -> void:
	var unshaded_material := StandardMaterial3D.new()
	unshaded_material.shading_mode = StandardMaterial3D.SHADING_MODE_UNSHADED
	unshaded_material.vertex_color_use_as_albedo = true
	particle_mesh = $ParticleMesh
	
	#$Particle/ParticleArea/ParticleShape.shape.set_radius($Particle.mesh.radius)
	$ParticleMesh/ParticleArea/ParticleShape.shape.set_radius(particle_mesh.mesh.radius)
	particle_mesh.get_surface_override_material(0).albedo_color = color
	
	_point_mesh = PointMesh.new()
	unshaded_material.use_point_size = true
	unshaded_material.point_size = 1
	
	_point_mesh.surface_set_material(0, unshaded_material)
	
	# _box_mesh = BoxMesh.new()
	# _box_mesh.size = Vector3(particle_radius, particle_radius, particle_radius)
	# _box_mesh.surface_set_material(0, unshaded_material)
	# to reduce the polygons

	# longitude is shifted by 90° in spawn_emitter_at
	longitude += 90

	var lat_rad := deg_to_rad(latitude)
	var lon_rad := deg_to_rad(longitude)
 
	initial_norm = Vector3(
		cos(lat_rad) * cos(lon_rad) * 5,
		sin(lat_rad) * 5,
		cos(lat_rad) * sin(lon_rad) * 5
	).normalized()
	norm = initial_norm
	update_norm()

	init_multimesh(mm_emitter)
	add_child(mm_emitter)
	mm_emitter.global_position = Vector3(0, 0, 0)
	# mm_emitter.basis = Util.orbital_basis
	# for top_level = true
	# mm_emitter.global_position = global_position
	
	# norm = norm.rotated(Vector3.RIGHT, deg_to_rad(longitude))
	update_acceleration()

	# get_parent().debug_sphere.global_position = global_transform.origin + norm * 0.5 * 3
func init_multimesh(multi_mesh_istance: MultiMeshInstance3D) -> void:
	# init multimesh object
	multi_mesh_istance.multimesh = MultiMesh.new()
	multi_mesh_istance.multimesh.transform_format = MultiMesh.TRANSFORM_3D
	mm_emitter.multimesh.use_colors = true
	mm_emitter.multimesh.use_custom_data = true
	# init instance count(max particles) to an arbitrary number bc yes lol
	multi_mesh_istance.multimesh.instance_count = 1000
	multi_mesh_istance.multimesh.visible_instance_count = 0 # 0 so no particles are shown at the beginning
	# setting particle radius
	multi_mesh_istance.multimesh.mesh = _point_mesh

	multi_mesh_istance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	multi_mesh_istance.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	multi_mesh_istance.lod_bias = 0.0001
	multi_mesh_istance.ignore_occlusion_culling = true
	# only the second layer is used for the particles, so that MiniCamera doesn't render them
	multi_mesh_istance.set_layer_mask_value(1, false)
	multi_mesh_istance.set_layer_mask_value(2, true)
	mm_emitter.top_level = true
	# mm_emitter.global_position = Vector3(0, 0, 0)
	
func _physics_process(_delta: float) -> void:
	if not visible:
		return
	## Raycasting-based solution
	# var space_state := get_world_3d().direct_space_state
	# var light_pos := light_source.global_position
	# var emitter_pos := global_position
	# var query := PhysicsRayQueryParameters3D.create(light_pos, emitter_pos)
	# query.collide_with_areas = true	
	# query.exclude = [$Particle/ParticleArea.get_rid()]
	# var _result := space_state.intersect_ray(query)
	# if not is_lit and result.is_empty():
	# 	#enabled = true
	# 	#print("LIT\n")
	# 	is_lit = true
	# 	$Particle.get_surface_override_material(0).albedo_color = Color.WHITE
	# elif is_lit and not result.is_empty():
	# 	is_lit = false
	# 	#print("NOT LIT\n"+str(result))
	# 	$Particle.get_surface_override_material(0).albedo_color = Color.RED

	## Dotproduct-based solution
	is_lit = is_lit_math()
	if is_lit:
		particle_mesh.get_surface_override_material(0).albedo_color = color
	else:
		particle_mesh.get_surface_override_material(0).albedo_color = color.darkened(0.5) # shading the color


## True if the jet normal points towards the Sun.
func is_lit_math() -> bool:
	is_lit = (-Util.sun_direction_vector).dot(norm) > 0
	return is_lit

## Lit test with the Sun seen from the comet at comet_pos.
func _is_lit_from(normal_dir: Vector3, comet_pos: PackedFloat64Array) -> bool:
	return Astro.ecl_to_godot(Astro.v_scale(comet_pos, -1.0)).dot(normal_dir) > 0.0

## Same lit test for a given normal (INST).
func is_lit_math2(_n_step: int, _angle_per_step: float, _normal: Vector3) -> bool:
	is_lit = (-Util.sun_direction_vector).dot(_normal) > 0
	return is_lit


#region Simulation related
## Instant simulation of n_steps with angle_per_step each step.
## First, it computes when each particle spawns, then based on that it computes the final position of each particle.
## TODO: fare in modo che instant_simulation supporti posizione di cometa e sole variabile -> ciò dipende da due variabili globali: 
## get_parent().global_transform.origin e Util.sun_direction_vector
func instant_simulation(_n_steps: int, _angle_per_step: float) -> void:
	mm_emitter.multimesh.instance_count = 0
	mm_emitter.multimesh.use_colors = true
	mm_emitter.multimesh.use_custom_data = false
	if density <= 0:
		return

	var particle_transforms: Array[Transform3D] = []
	var _normal_dirs: Array[Vector3] = []
	var time_alive2: Array[int] = []
	var mm_buffer: PackedFloat32Array = PackedFloat32Array()
	# With ephemerides: heliocentric dynamics; otherwise the original law
	var dynamics := _heliocentric_dynamics_available()
	var comet_obs_pos := PackedFloat64Array()
	var comet_obs_vel := PackedFloat64Array()
	var mu_grain := 0.0
	if dynamics:
		comet_obs_pos = Astro.scene["comet_emit"] # comet at the observed epoch (light-time corrected)
		comet_obs_vel = Astro.scene["comet_vel"]
		mu_grain = (1.0 - beta) * Astro.GM_SUN
	var original_basis: Basis = get_parent().global_transform.basis
	# comparison-mode statistics
	var cmp_sum_sep := 0.0
	var cmp_count := 0
	var cmp_oldest_age := -1.0
	var cmp_oldest_new := 0.0
	var cmp_oldest_old := 0.0
	var cmp_oldest_sep := 0.0
	var cmp_oldest_angle := 0.0
	# var start_comet_transform: Transform3D = get_parent().global_transform
	# var start_comet_inclination: float = Util.comet_inclination
	# var start_comet_direction: float = Util.comet_direction
	# var start_sun_inclination: float = Util.sun_inclination
	# var start_sun_direction: float = Util.sun_direction

	# var total_space_cumulative: Array[float] = []
	# for each steps i, compute position of ith particle (if it's spawned)
	# ie: at step 40(out of 100) the emitter is lit and thus spawns a particle -> compute that particle position at the end of simulation (step 100)
	for i in range(_n_steps):
		if dynamics:
			# Emitted N-1-i steps before the observed date, nucleus rotated by i+1 steps
			var past_basis: Basis = original_basis * Basis(Vector3.UP, deg_to_rad((i + 1) * _angle_per_step))
			var emit_normal := update_norm2(initial_norm, past_basis)
			var time_passed: float = (_n_steps - 1 - i) * Util.jet_rate * 60.0
			# Comet at the emission epoch: the jet is lit if the Sun of that epoch is above it
			var comet_at_emission: Array = Astro.propagate(comet_obs_pos, comet_obs_vel, -time_passed / 86400.0, Astro.GM_SUN)
			if not _is_lit_from(emit_normal, comet_at_emission[0]):
				continue
			var displacement := _heliocentric_displacement(emit_normal, time_passed, comet_at_emission, comet_obs_pos, mu_grain)
			# Emission point on the surface, rotated like the normal in update_norm2
			var emit_pos: Vector3 = get_parent().global_position + past_basis * position
			var helio_transform := Transform3D(Util.orbital_basis, emit_pos + displacement)
			if compare_laws:
				# Same emission computed with both laws, central particles only
				var old_displacement := _original_law_displacement(emit_normal, time_passed, Util.orbital_basis)
				_append_data_to_mm_buffer(mm_buffer, helio_transform, color)
				_append_data_to_mm_buffer(mm_buffer, Transform3D(Util.orbital_basis, emit_pos + old_displacement), COMPARE_COLOR)
				var km_per_unit := Util.scale / 1000.0
				var separation := (displacement - old_displacement).length() * km_per_unit
				cmp_sum_sep += separation
				cmp_count += 1
				if cmp_oldest_age < 0.0:
					# the first lit emission is the oldest one
					cmp_oldest_age = time_passed / 86400.0
					cmp_oldest_new = displacement.length() * km_per_unit
					cmp_oldest_old = old_displacement.length() * km_per_unit
					cmp_oldest_sep = separation
					cmp_oldest_angle = rad_to_deg(displacement.angle_to(old_displacement))
				continue
			_normal_dirs.append(emit_normal)
			time_alive2.append(i + 1) # age N-1-i steps in the diffusion estimate below
			particle_transforms.append(helio_transform)
			if diffusion <= 0:
				for _particle_index in range(density):
					_append_data_to_mm_buffer(mm_buffer, helio_transform, color)
			continue
		var comet_basis: Basis = get_parent().global_transform.basis
		comet_basis = comet_basis * Basis(Vector3.UP, deg_to_rad((i + 1) * _angle_per_step))
		var _normal := update_norm2(initial_norm, comet_basis)
		# continue to next 
		if not is_lit_math2(i, _angle_per_step, _normal):
			continue
		_normal_dirs.append(_normal)
		time_alive2.append(i) # time alive is the number of steps left until the end of simulation

		# _n_steps - i so that it correctly defines the time the ith particle has been alive (ie: i=0, nsteps=100 -> particle alive for 100)
		# just "i" would've worked just fine but it wasn't logically correct
		var ith_transform := _accelerate_particle2(_n_steps - i, _normal)
		particle_transforms.append(ith_transform)
		# Without diffusion all particles follow the nominal trajectory. With
		# diffusion the nominal trajectory is only used as the cloud centre and
		# every visible particle is displaced, avoiding a sharp central curve.
		if diffusion <= 0:
			for _particle_index in range(density):
				_append_data_to_mm_buffer(mm_buffer, ith_transform, color)

	# bigger points in comparison mode, to tell the two colors apart
	var point_material := _point_mesh.surface_get_material(0) as StandardMaterial3D
	if point_material:
		point_material.point_size = 2.0 if (compare_laws and dynamics) else 1.0
	if compare_laws and dynamics and cmp_count > 0:
		print("Law comparison - jet %d (%.0f m/s, lat %.0f°): oldest particle (%.2f days) at %.0f km with solar gravity, %.0f km with the original law (%+.2f%%), angle %.2f°, separation %.0f km; mean separation over %d particles: %.0f km" % [
			jet_id, speed, latitude, cmp_oldest_age, cmp_oldest_new, cmp_oldest_old,
			(cmp_oldest_new / maxf(cmp_oldest_old, 1e-9) - 1.0) * 100.0, cmp_oldest_angle, cmp_oldest_sep,
			cmp_count, cmp_sum_sep / cmp_count])

	# print("buffer_size: %d" % mm_buffer.size())
	# numerical integration to reconstruct diffusion particles
	if density > 0 and diffusion > 0 and not (compare_laws and dynamics):
		@warning_ignore("integer_division")
		var SUBSTEPS: int = clamp(_n_steps / 10, 10, 25)
		for idx in range(particle_transforms.size()):
			var final_t := particle_transforms[idx]
			var age := _n_steps - time_alive2[idx] # however you tracked “time_alive2” per particle
			var normal := _normal_dirs[idx] # same for your _normal passed in

			# approximate arc‐length via sampling:
			var travelled_space := 0.0
			var prev_pos := Vector3.ZERO
			if dynamics:
				# heliocentric law: path length estimated from jet speed and radiation acceleration
				var time_passed: float = age * Util.jet_rate * 60.0
				travelled_space = (speed * time_passed + 0.5 * a * (time_passed ** 2)) / Util.scale
			else:
				for s in range(1, SUBSTEPS + 1):
					@warning_ignore("integer_division")
					var sub_age := int(age * s / SUBSTEPS)
					var sub_t := _accelerate_particle2(sub_age, normal)
					var pos := sub_t.origin
					travelled_space += (pos - prev_pos).length()
					prev_pos = pos

			# now generate small cloud around the *true* path‐length:
			var cloud := _generate_diffusion_particles2(travelled_space, final_t.origin)
			for p in cloud:
				_append_data_to_mm_buffer(mm_buffer, p, color)
	# print("mm_buffer size: %d" % mm_buffer.size())
	@warning_ignore("integer_division")
	mm_emitter.multimesh.instance_count = mm_buffer.size() / 16 # 16 is the number of floats per instance (12 for transform, 4 for color)
	# print("Emitter %d multimesh instance count: %d" % [jet_id, mm_emitter.multimesh.instance_count])
	mm_emitter.multimesh.visible_instance_count = -1
	mm_emitter.multimesh.set_buffer(mm_buffer)
func _accelerate_particle2(time_alive2: int, _normal_dir: Vector3) -> Transform3D:
	var new_basis := Util.orbital_basis
	var time_passed: float = time_alive2 * Util.jet_rate * 60.0

	var global_initial_velocity: Vector3 = _normal_dir * speed
	var sun_accel_magnitude: float = 0.5 * a * (time_passed ** 2)

	var local_velocity := global_initial_velocity * new_basis
	var local_displacement := Vector3(local_velocity * time_passed)
	local_displacement.x -= sun_accel_magnitude

	var global_displacement: Vector3 = local_displacement * new_basis.transposed()

	# qui la particella parte davvero dalla posizione dell’emitter
	var scaled_displacement := global_displacement / Util.scale
	var final_global_position: Vector3 = global_position + scaled_displacement

	var final_global_transform := Transform3D(new_basis, final_global_position)
	return final_global_transform
	
func _generate_diffusion_particles2(travelled_space: float, particle_origin: Vector3) -> Array[Transform3D]:
	if density <= 0:
		return []
	var diffusion_particles: Array[Transform3D] = []
	var pc_radius := travelled_space * (diffusion / 100) * randf() # pointcloud radius based on total space travelled by the particle and diffusion factor
	# print("Radius:%f" % pc_radius)
	for i in range(density):
		# generating a random position around the particle
		var new_pos := Util.generate_gaussian_vector(0, 1, pc_radius)
		diffusion_particles.append(Transform3D(Basis(), particle_origin + new_pos))
	return diffusion_particles

## Append data to a multimesh buffer. https://docs.godotengine.org/en/stable/classes/class_renderingserver.html#class-renderingserver-method-multimesh-set-buffer
func _append_data_to_mm_buffer(buffer: PackedFloat32Array, transf: Transform3D, _color: Color) -> void:
	# basis.x.x, basis.y.x, basis.z.x, origin.x, basis.x.y, basis.y.y, basis.z.y, origin.y, basis.x.z, basis.y.z, basis.z.z, origin.z).
	buffer.append(transf.basis.x.x)
	buffer.append(transf.basis.y.x)
	buffer.append(transf.basis.z.x)
	buffer.append(transf.origin.x)
	buffer.append(transf.basis.x.y)
	buffer.append(transf.basis.y.y)
	buffer.append(transf.basis.z.y)
	buffer.append(transf.origin.y)
	buffer.append(transf.basis.x.z)
	buffer.append(transf.basis.y.z)
	buffer.append(transf.basis.z.z)
	buffer.append(transf.origin.z)
	buffer.append(_color.r)
	buffer.append(_color.g)
	buffer.append(_color.b)
	buffer.append(_color.a)
func tick_optimized(_n_iteration: int) -> void:
	if density <= 0:
		return
	var comet_node := get_parent() as Comet
	# emission normal and point (the jet as it is now, without ephemerides)
	var spawn_norm := norm
	var spawn_pos := global_position
	# moving each particle
	if _heliocentric_dynamics_available() and comet_node.sim_comet_pos.size() == 3:
		# Epoch of this step (computed by comet_mesh.gd): the last step is the observed date
		var dt_days := Util.jet_rate * 60.0 / 86400.0
		var comet_pos_now: PackedFloat64Array = comet_node.sim_comet_pos
		_tick_offset_days = comet_node.sim_tick_offset_days
		var mu_grain := (1.0 - beta) * Astro.GM_SUN
		if _comet_pos_prev_tick.size() == 3:
			_advance_particles_heliocentric(_comet_pos_prev_tick, comet_pos_now, mu_grain, dt_days)
		_comet_pos_prev_tick = comet_pos_now
		# Emission as in INST: nucleus rotated by one more step
		var spawn_basis: Basis = comet_node.global_transform.basis * Basis(Vector3.UP, deg_to_rad(comet_node.angle_per_step))
		spawn_norm = update_norm2(initial_norm, spawn_basis)
		spawn_pos = comet_node.global_position + spawn_basis * position
	else:
		for i in range(0, mm_emitter.multimesh.visible_instance_count, density):
			## Accelerate the central particle of each emission group.
			_accelerate_particle(i)
			_generate_diffusion_particles(i)
		
	# if _is_lit:
	# whether to spawn a new particle or not
	# (with the ephemerides: Sun direction at the epoch of this step)
	var lit := _is_lit_from(spawn_norm, _comet_pos_prev_tick) if _comet_pos_prev_tick.size() == 3 else is_lit_math()
	if lit:
		var first_id := mm_emitter.multimesh.visible_instance_count
		if first_id + density <= mm_emitter.multimesh.instance_count:
			_spawn_particle(first_id, spawn_norm, spawn_pos)
			mm_emitter.multimesh.visible_instance_count = first_id + density
	update_norm()


## Update the position of the i-th particle in the multimesh by accelerating it according to the formula in the Vincent's paper.
## The formula is: X = V * t - 1/2 * a * t
## Y= V * t 	Z= V * t
func _accelerate_particle(i: int) -> void:
	# --- 1. Get Particle-Specific Data ---
	var _normal_dir_as_color := mm_emitter.multimesh.get_instance_custom_data(i) as Color
	var _normal_dir := Vector3(_normal_dir_as_color.r, _normal_dir_as_color.g, _normal_dir_as_color.b)
	var new_basis := Util.orbital_basis
	var time_passed: float = time_alive[i] * Util.jet_rate * 60.0
	time_alive[i] += 1
	# --- 2. Calculate Initial Global Velocity and Acceleration Term  in the global space ---
	var global_initial_velocity: Vector3 = _normal_dir * speed
	var sun_accel_magnitude: float = 0.5 * a * (time_passed ** 2)
	# --- 3. Change of Basis ---
	var local_velocity := global_initial_velocity * new_basis
	# --- 4. Calculate Displacement in the new space  ---
	# X = V * t - 1/2 * a * t^2 	Y= V * t 	Z= V * t
	var local_displacement := Vector3(local_velocity * time_passed)
	local_displacement.x -= sun_accel_magnitude
	# --- 5. Convert Local Displacement back to a Global Vector ---
	# This gives us a single displacement vector in the main world space.
	# .transposed() is used to convert the local displacement back to the global space.
	var global_displacement: Vector3 = local_displacement * new_basis.transposed()
	# --- 6. Calculate Final Global Position ---
	var scaled_displacement := global_displacement / Util.scale
	var final_global_position: Vector3 = initial_positions[i] + scaled_displacement

	total_space[i] += (final_global_position - global_positions[i]).length()
	global_positions[i] = final_global_position

	var final_global_transform := Transform3D(new_basis, final_global_position)

	# `set_instance_transform` requires the transform to be LOCAL to the MultiMeshInstance3D node.
	# We convert our desired global transform into a local one.
	# var instance_local_transform := mm_global_inverse * final_global_transform
	var instance_local_transform := final_global_transform
	mm_emitter.multimesh.set_instance_transform(i, instance_local_transform)
## TODO: refactor so that there's only one function that accelerates the particle

## New law (INST): comet back to the emission epoch, grain with comet + jet velocity,
## Kepler orbit with mu = (1 - beta) GM. Returns the displacement from the nucleus.
func _heliocentric_displacement(normal_dir: Vector3, time_passed: float, comet_at_emission: Array, comet_obs_pos: PackedFloat64Array, mu_grain: float) -> Vector3:
	var age_days := time_passed / 86400.0
	var jet_vel := Astro.v_scale(Astro.godot_to_ecl(normal_dir), Astro.m_s_to_au_day(speed))
	var grain_vel: PackedFloat64Array = Astro.v_add(comet_at_emission[1], jet_vel)
	var grain_now: Array = Astro.propagate(comet_at_emission[0], grain_vel, age_days, mu_grain)
	return Astro.au_to_scene(Astro.v_sub(grain_now[0], comet_obs_pos))

## One velocity Verlet step of the grains relative to the nucleus (SIM).
func _advance_particles_heliocentric(rc_prev: PackedFloat64Array, rc_now: PackedFloat64Array, mu_grain: float, dt: float) -> void:
	var gm := Astro.GM_SUN
	var half := dt * 0.5
	var s := Astro.AU_M / maxf(Util.scale, 1e-30) # AU -> scene units
	# nucleus term (the same for every grain), at the previous and current epoch
	var px := rc_prev[0]
	var py := rc_prev[1]
	var pz := rc_prev[2]
	var p2 := px * px + py * py + pz * pz
	var fp := gm / (p2 * sqrt(p2))
	var nx := rc_now[0]
	var ny := rc_now[1]
	var nz := rc_now[2]
	var n2 := nx * nx + ny * ny + nz * nz
	var fn := gm / (n2 * sqrt(n2))
	var basis := Util.orbital_basis
	var mm := mm_emitter.multimesh
	for i in range(0, mm.visible_instance_count, density):
		var k := i * 3
		var x := rel_pos[k]
		var y := rel_pos[k + 1]
		var z := rel_pos[k + 2]
		var vx := rel_vel[k]
		var vy := rel_vel[k + 1]
		var vz := rel_vel[k + 2]
		# half velocity step with the acceleration at the previous epoch
		var gx := px + x
		var gy := py + y
		var gz := pz + z
		var g2 := gx * gx + gy * gy + gz * gz
		var fg := mu_grain / (g2 * sqrt(g2))
		vx += (fp * px - fg * gx) * half
		vy += (fp * py - fg * gy) * half
		vz += (fp * pz - fg * gz) * half
		# full position step
		x += vx * dt
		y += vy * dt
		z += vz * dt
		# half velocity step with the acceleration at the current epoch
		gx = nx + x
		gy = ny + y
		gz = nz + z
		g2 = gx * gx + gy * gy + gz * gz
		fg = mu_grain / (g2 * sqrt(g2))
		vx += (fn * nx - fg * gx) * half
		vy += (fn * ny - fg * gy) * half
		vz += (fn * nz - fg * gz) * half
		rel_pos[k] = x
		rel_pos[k + 1] = y
		rel_pos[k + 2] = z
		rel_vel[k] = vx
		rel_vel[k + 1] = vy
		rel_vel[k + 2] = vz
		time_alive[i] += 1
		# ecliptic -> Godot (x, z, -y), in scene units
		var final_global_position: Vector3 = initial_positions[i] + Vector3(x * s, z * s, -y * s)
		total_space[i] += (final_global_position - global_positions[i]).length()
		global_positions[i] = final_global_position
		mm.set_instance_transform(i, Transform3D(basis, final_global_position))
		_generate_diffusion_particles(i)

## End of SIM: error of every central grain against Kepler (beta < 1) or RK4.
func compare_sim_with_kepler() -> Dictionary:
	if not _heliocentric_dynamics_available() or _spawn_offset_days.is_empty():
		return {}
	var mu_grain := (1.0 - beta) * Astro.GM_SUN
	var rc_end: PackedFloat64Array = Astro.scene["comet_emit"]
	var vc_end: PackedFloat64Array = Astro.scene["comet_vel"]
	var count := 0
	var max_err := 0.0
	var sum_err := 0.0
	var max_rel := 0.0
	var oldest_days := -1.0
	var oldest_err := 0.0
	var oldest_dist := 0.0
	var n := mini(mm_emitter.multimesh.visible_instance_count, _spawn_offset_days.size())
	for i in range(0, n, density):
		var offset := _spawn_offset_days[i]
		if offset >= 0.0:
			continue # emitted at the last step: no motion yet
		var k := i * 3
		var comet_spawn: Array = Astro.propagate(rc_end, vc_end, offset, Astro.GM_SUN)
		var jet := PackedFloat64Array([_spawn_rel_vel[k], _spawn_rel_vel[k + 1], _spawn_rel_vel[k + 2]])
		var grain_end: Array = Astro.propagate(comet_spawn[0], Astro.v_add(comet_spawn[1], jet), -offset, mu_grain)
		var exact_rel := Astro.v_sub(grain_end[0], rc_end)
		var sim_rel := PackedFloat64Array([rel_pos[k], rel_pos[k + 1], rel_pos[k + 2]])
		var err_km := Astro.v_len(Astro.v_sub(sim_rel, exact_rel)) * Astro.AU_KM
		var dist_km := Astro.v_len(exact_rel) * Astro.AU_KM
		count += 1
		sum_err += err_km
		max_err = maxf(max_err, err_km)
		if dist_km > 0.0:
			max_rel = maxf(max_rel, err_km / dist_km)
		if -offset > oldest_days:
			oldest_days = -offset
			oldest_err = err_km
			oldest_dist = dist_km
	if count == 0:
		return {}
	return {"count": count, "max_km": max_err, "mean_km": sum_err / count, "max_rel": max_rel,
		"oldest_days": oldest_days, "oldest_err_km": oldest_err, "oldest_dist_km": oldest_dist}

## Original law X = V t - 1/2 a t^2 (key C).
func _original_law_displacement(normal_dir: Vector3, time_passed: float, basis: Basis) -> Vector3:
	var local_velocity := (normal_dir * speed) * basis
	var local_displacement := Vector3(local_velocity * time_passed)
	local_displacement.x -= 0.5 * a * (time_passed ** 2)
	var global_displacement: Vector3 = local_displacement * basis.transposed()
	return global_displacement / Util.scale

## True when ephemerides and scale are available for the heliocentric dynamics.
func _heliocentric_dynamics_available() -> bool:
	return Astro.has_scene() and Util.scale > 0.0

## Displace every visible particle of an emission group around its nominal trajectory.
## It doesn't update multimesh.visible_instance_count!
func _generate_diffusion_particles(i: int) -> void:
	if density <= 0:
		return # no diffusion particles to generate
	var center_particle := mm_emitter.multimesh.get_instance_transform(i)
	var center_particle_color := mm_emitter.multimesh.get_instance_color(i)
	var pc_radius := total_space[i] * (diffusion / 100) * randf() # pointcloud radius based on total space travelled by the particle and diffusion factor
	# TODO: maybe use compute shader to generate the particles around the center particle
	for j in range(density):
		# generating a random position around the particle
		var new_pos := Util.generate_gaussian_vector(0, 1, pc_radius)
		mm_emitter.multimesh.set_instance_transform(i + j, Transform3D(Basis(), center_particle.origin + new_pos))
		mm_emitter.multimesh.set_instance_color(i + j, center_particle_color)

## Spawns a new particle group in the multimesh at the current emitter position.
## It doesn't update multimesh.visible_instance_count!
func _spawn_particle(first_id: int, spawn_norm: Vector3, spawn_pos: Vector3) -> void:
	var _initial_position := spawn_pos
	var initial_transform := Transform3D(Basis(Vector3.UP, Vector3.LEFT, Vector3.FORWARD), Vector3.ZERO)
	for particle_offset in range(density):
		var particle_id := first_id + particle_offset
		mm_emitter.multimesh.set_instance_color(particle_id, color)
		mm_emitter.multimesh.set_instance_custom_data(particle_id, Color(spawn_norm.x, spawn_norm.y, spawn_norm.z))
		mm_emitter.multimesh.set_instance_transform(particle_id, initial_transform)
		time_alive.append(0)
		global_positions.append(_initial_position)
		initial_positions.append(_initial_position)
		total_space.append(0)
		# heliocentric dynamics: the grain starts from the nucleus with the jet velocity
		rel_pos.append_array(PackedFloat64Array([0.0, 0.0, 0.0]))
		var jet_vel := Astro.v_scale(Astro.godot_to_ecl(spawn_norm), Astro.m_s_to_au_day(speed))
		rel_vel.append_array(jet_vel)
		_spawn_offset_days.append(_tick_offset_days)
		_spawn_rel_vel.append_array(jet_vel)

## Radiation acceleration (Qpr = 1 + albedo) and beta.
func update_acceleration() -> void:
	var values := Util.calculate_dust_radiation(
		Util.particle_diameter, Util.particle_density, Util.sun_comet_distance)
	if values.is_empty():
		Util.accel_val_line_edit.text = "N/A"
		Util.beta_val_line_edit.text = "N/A"
	else:
		Util.accel_val_line_edit.text = String.num(float(values["net"]), 10)
		Util.beta_val_line_edit.text = String.num(float(values["beta"]), 10)
	# a and beta of the jet with its own dust
	_update_jet_acceleration()
	if Util.PRINT_UPDATE_METHOD: print("Acceleration: %.10f m/s²" % a)

func update_initial_norm(_lat: float, _long: float) -> void:
	var lat_rad := deg_to_rad(_lat)
	var lon_rad := deg_to_rad(_long)
	initial_norm = Vector3(
		cos(lat_rad) * cos(lon_rad) * 5,
		sin(lat_rad) * 5,
		cos(lat_rad) * sin(lon_rad) * 5
	).normalized()
	norm = initial_norm
	update_norm()
func update_norm() -> void:
	var rotation_matrix: Basis = get_parent().global_transform.basis
	norm = initial_norm * rotation_matrix.inverse()
	norm = norm.normalized()
	pass
## update_norm that doesn't use global variables. It takes a vector3 and a basis as parameters.
## It returns a normal vector3 that is normalized and transformed by the inverse of the basis.
func update_norm2(v: Vector3, b: Basis) -> Vector3:
	var result := (v * b.inverse())
	return result.normalized()

func set_number_particles(num: int) -> void:
	num_particles = num * maxi(density, 0)
	mm_emitter.multimesh.instance_count = num_particles

# Cleanup methods
func reset_multimesh() -> void:
	mm_emitter.multimesh.instance_count = 0
	mm_emitter.multimesh.visible_instance_count = 0
	mm_emitter.multimesh.use_custom_data = true
	mm_emitter.multimesh.use_colors = true
	total_space.clear()
	global_positions.clear()
	initial_positions.clear()
	time_alive.clear()
	rel_pos.clear()
	rel_vel.clear()
	_comet_pos_prev_tick.clear()
	_spawn_offset_days.clear()
	_spawn_rel_vel.clear()
func destroy_multimesh() -> void:
	mm_emitter.queue_free()
#endregion Simulation related

###################################################################################
# Update methods called when sanitized_edit.sanitized_edit_focus_exited is emitted
# Connection of signals is done in JetTable._on_add_jet_entry_btn_pressed
###################################################################################
#region update methods
## updating the emitter position (and mesh size) on a sphere of radius "radius"
## called when the comet is resized
func update_position(radius: float) -> void:
	var new_pos := Util.latlon_to_vector3(latitude, longitude, radius)

	# the particle mesh is 1/25 of the comet mesh, chosen arbitrarly
	particle_mesh.mesh.radius = radius * (1.0 / 25)
	particle_mesh.mesh.height = particle_mesh.mesh.radius * 2
	$ParticleMesh/ParticleArea/ParticleShape.shape.set_radius(particle_mesh.mesh.radius)

	position = new_pos

	# riallinea anche la normale del jet
	update_initial_norm(latitude, longitude)
	update_norm()
	
func update_speed(_speed: float) -> void:
	if Util.PRINT_UPDATE_METHOD: print("Updated speed:%f"%_speed)
	speed = _speed
	pass
func update_lat(lat: float) -> void:
	if Util.PRINT_UPDATE_METHOD: print("Updated lat:%f"%lat)
	latitude = lat
	var new_pos := Util.latlon_to_vector3(latitude, longitude, Util.comet_radius)
	position = new_pos
	update_initial_norm(latitude, longitude)
	# get_parent().debug_sphere.global_position = global_transform.origin + norm * 0.5 * 3
func update_long(long: float) -> void:
	if Util.PRINT_UPDATE_METHOD: print("Updated long:%f"%long)
	longitude = long + 90
	var new_pos := Util.latlon_to_vector3(latitude, longitude, Util.comet_radius)
	position = new_pos
	update_initial_norm(latitude, longitude)
	# get_parent().debug_sphere.global_position = global_transform.origin + norm * 0.5 * 3
func update_dens(_density: float) -> void:
	density = maxi(roundi(_density), 1)
	if Util.PRINT_UPDATE_METHOD: print("Updated particles per step:%d" % density)
	pass
func update_diff(_diffusion: float) -> void:
	if Util.PRINT_UPDATE_METHOD: print("Updated diffusion:%f"%_diffusion)
	diffusion = _diffusion
	pass
func update_color(_color: Color) -> void:
	if Util.PRINT_UPDATE_METHOD: print("Updated albedo:%s"%str(_color))
	color = _color
#endregion update methods


#region Dust per jet
## Acceleration and beta of this jet with its own dust.
func _update_jet_acceleration() -> void:
	var values := _jet_dust_values(Util.sun_comet_distance)
	if values.is_empty():
		a = 0.0
		beta = 0.0
		acceleration_updated.emit(0.0, 0.0, 0.0)
	else:
		a = float(values["acceleration"])
		beta = float(values["beta_eff"]) # dynamics: radiation with albedo
		acceleration_updated.emit(a, float(values["beta"]), float(values["net"]))

## Radiation acceleration and beta of the grains of this jet at distance_au.
func _jet_dust_values(distance_au: float) -> Dictionary:
	var d := grain_diameter if grain_diameter > 0.0 else Util.particle_diameter
	var rho := grain_density if grain_density > 0.0 else Util.particle_density
	return Util.calculate_dust_radiation(d, rho, distance_au)

## During SIM: dust values of the jet at the distance of the step (display only).
func show_dust_at_distance(distance_au: float) -> void:
	var values := _jet_dust_values(distance_au)
	if values.is_empty():
		acceleration_updated.emit(0.0, 0.0, 0.0)
	else:
		acceleration_updated.emit(float(values["acceleration"]), float(values["beta"]), float(values["net"]))

func update_grain_diameter(value: float) -> void:
	grain_diameter = value
	_update_jet_acceleration()

func update_grain_density(value: float) -> void:
	grain_density = value
	_update_jet_acceleration()
#endregion

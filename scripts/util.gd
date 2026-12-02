extends Node

##Debug
const PRINT_UPDATE_METHOD = false

## current radius of the comet
var comet_radius: float = 0.0
## current inclination rotation angle of the sun
var sun_inclination: float = 0.0
## current direction angle of the sun
var sun_direction: float = 0.0
## current inclination rotation angle of the comet
var comet_inclination: float = 0.0
## current direction angle of the comet
var comet_direction: float = 0.0
## Time interval in minutes between two dust-emission integration steps.
const MIN_INTEGRATION_STEP_MINUTES := 0.5
const DEFAULT_INTEGRATION_STEP_MINUTES := 5.0
var jet_rate: float = DEFAULT_INTEGRATION_STEP_MINUTES
## Sun-comet distance in AU
var sun_comet_distance: float = 0.0
## Sun direction vector in the 3D space
var sun_direction_vector: Vector3 = Vector3.ZERO
## Earth-comet delta in AU
var earth_comet_delta: float = 0.0
## RA and DEC of the comet pole
var alpha_p: float = 0.0
var delta_p: float = 0.0
## Beta and Lambda of the comet pole
var beta: float = 0.0
var lambda: float = 0.0
## Latitude of subsolar point
var subsolar_latitude: float = 0.0

# Scale related properties
#region Scale
## Scale in meters/pixel
var scale: float = 0.0
## Telescope resolution in arcsec/pixel
var tel_resolution: float = 0.0
## Telescope resolution in km/pixel
var tel_res_km_pixel: float = 0.0
## Telescope image size in pixels
var tel_image_size: float = 0.0
## Window field of view in meters
var window_fov: float = 0.0
## Window size in pixels
var window_size: float = 900.0
## FOV in arcmin
var fov_arcmin: float = 0.0
## FOV in km
var fov_km: float = 0.0
## Starting distance of the rotating camera
var starting_distance: float = 0.0
## Visible area in meters at the starting distance of the rotating_camera
var starting_visible_area: float = 0.0
## Visible area in meters at the current distance of the rotating_camera
var visible_area: float = 0.0
#endregion Scale

## JPL Table
var jpl_data: Variant
var ec := 0.0 ## Eccentricity
var qr := 0.0 ## Perihelion distance in AU
var tp := 0.0 ## Time of perihelion passage in JD
var om := 0.0 ## Longitude of ascending node
var w := 0.0 ## Argument of perihelion
var incl := 0.0 ## Inclination
var i := 0.0 ## angle between rotationa xis and the orbital plane in degrees
var phi := 0.0 ## angle between projection of axis direction and sun direction at perihelion in degrees
var psang := 0.0 ## Position angle of the projected extended Sun-to-target radius
var psamv := 0.0 ## Position angle of the projected negative heliocentric velocity (dust-tail direction)
var sky_motion_pa := 0.0
## Orbital comet basis
var orbital_basis: Basis = Basis() ## Orbital basis of the comet in the 3D space

## Orbital transformation 
var orbital_transformation: Transform3D = Transform3D() ## Orbital transformation of the comet in the 3D space

## Equatorial transformation
var equatorial_transformation: Transform3D = Transform3D() ## Equatorial transformation of the comet in the 3D space
var equatorial_rotation: Quaternion ## Equatorial rotation of the comet in the 3D space

#particle properties
var albedo: float = 0.0
var particle_diameter: float = 0.0
var particle_density: float = 0.0

#constants
const AU: float = 149597870700 ## AU. Astronomical Unit expressed in Meters (IAU 2012)
const GRAVITATIONAL_CONSTANT: float = 6.674e-11 ## G. Gravitational Constant expressed in MKS
const SUN_MASS: float = 1.98892e30 ## Ms. Sun mass expressed in Kg
## GM of the Sun [m^3/s^2] (IAU), as Astro.GM_SUN
const GM_SUN: float = 1.32712440018e20
const SUN_LUMINOSITY: float = 3.828e26 ## Ls. Sun Luminosity expressed in J/s
const LIGHT_SPEED: float = 2.99792458e8 ## c. Speed of light Expressed in m/s

## Radiation-pressure acceleration and beta for a spherical dust grain.
## Diameter is expressed in millimetres, density in g/cm³ and distance in AU.
## Qpr = 1 + albedo; "beta" shown without albedo, "beta_eff" used in the dynamics.
## Also returns solar gravity and net acceleration (gravity - radiation).
func calculate_dust_radiation(diameter_mm: float, density_g_cm3: float, distance_au: float) -> Dictionary:
	if diameter_mm <= 0.0 or density_g_cm3 <= 0.0 or distance_au <= 0.0:
		return {}
	var distance_m := distance_au * AU
	var grain_radius_m := diameter_mm / 2000.0
	var density_kg_m3 := density_g_cm3 * 1000.0
	var radiation_pressure := SUN_LUMINOSITY / (4.0 * PI * LIGHT_SPEED * pow(distance_m, 2))
	var qpr := 1.0 + albedo
	var acceleration := 3.0 * qpr * radiation_pressure / (4.0 * grain_radius_m * density_kg_m3)
	var solar_gravity := GM_SUN / pow(distance_m, 2)
	return {
		"acceleration": acceleration,
		"beta": acceleration / qpr / solar_gravity,
		"beta_eff": acceleration / solar_gravity,
		"gravity": solar_gravity,
		"net": solar_gravity - acceleration,
	}

var is_simulation: bool = true ## True: simulation enabled, False: instant simulation enabled

# Labels and LineEdits
@onready var current_camera_label: Label = $"/root/Hud/Viewport/Panel/CurrCameraLabel"
@onready var date_label: Label = $"/root/Hud/Viewport/Panel/CoordinateGrid/AspectRatioContainer/DataControl/DateLabel"
@onready var nucleus_date_label: Label = $"/root/Hud/Viewport/NucleusPanelRect/NucleusDateLabel"
@onready var current_fov_label: Label = $"/root/Hud/Viewport/Panel/CoordinateGrid/AspectRatioContainer/LabelControl/CenterContainer/ScaleLabel"
@onready var beta_val_line_edit: LineEdit = $"/root/Hud/Body/CometTab/Control/BetaValLineEdit"
@onready var accel_val_line_edit: LineEdit = $"/root/Hud/Body/SimTab/Control/AccelValLineEdit"
@onready var comet_incl_line_edit: SliderWithLineEdit = $"/root/Hud/Body/CometTab/Control/EditCometIncl"
@onready var comet_pa_line_edit: SliderWithLineEdit = $"/root/Hud/Body/CometTab/Control/EditCometDir"
@onready var sun_pa_line_edit: SliderWithLineEdit = $"/root/Hud/Body/CometTab/Control/EditSunDir"
@onready var sun_incl_line_edit: SliderWithLineEdit = $"/root/Hud/Body/CometTab/Control/EditSunIncl"
@onready var sun_dist_line_edit: SanitizedEdit = $"/root/Hud/Body/CometTab/Control/EditSunCometDist"
@onready var scale_line_edit: SanitizedEdit = $"/root/Hud/Body/ScaleTab/Control/DeltaAUEdit"
@onready var lambda_line_edit: LineEdit = $"/root/Hud/Body/CometTab/Control/LambdaLineEdit"
@onready var beta_line_edit: LineEdit = $"/root/Hud/Body/CometTab/Control/BetaLineEdit"
@onready var phi_line_edit: LineEdit = $"/root/Hud/Body/CometTab/Control/PhiLineEdit"
@onready var i_line_edit: LineEdit = $"/root/Hud/Body/CometTab/Control/ILineEdit"
@onready var subsolar_lat_line_edit: LineEdit = $"/root/Hud/Body/CometTab/Control/SubsolarPLineEdit"

# coords grid labels
@onready var ra_center_label: Label = $"/root/Hud/Viewport/Panel/CoordinateGrid/AspectRatioContainer/LabelControl/RACenterLabel"
@onready var dec_center_label: Label = $"/root/Hud/Viewport/Panel/CoordinateGrid/AspectRatioContainer/LabelControl/DECCenterLabel"
@onready var ra_left_label: Label = $"/root/Hud/Viewport/Panel/CoordinateGrid/AspectRatioContainer/LabelControl/RALeftLabel"
@onready var ra_right_label: Label = $"/root/Hud/Viewport/Panel/CoordinateGrid/AspectRatioContainer/LabelControl/RARightLabel"
@onready var dec_left_label: Label = $"/root/Hud/Viewport/Panel/CoordinateGrid/AspectRatioContainer/LabelControl/DECLeftLabel"
@onready var dec_right_label: Label = $"/root/Hud/Viewport/Panel/CoordinateGrid/AspectRatioContainer/LabelControl/DECRightLabel"



## Converts Latitude/Longitude (in degrees) to a local 3D position
## vector relative to the center of a sphere with the given radius.
## Assumes Y-Up, Latitude 0 = Equator, Longitude 0 = +X axis.
func latlon_to_vector3(latitude: float, longitude: float, radius: float) -> Vector3:
	# Ensure inputs are valid floats (optional, but good practice)
	if not (typeof(latitude) == TYPE_FLOAT and typeof(longitude) == TYPE_FLOAT and typeof(radius) == TYPE_FLOAT):
		printerr("Latitude, Longitude, and Radius must be floats.")
		return Vector3.ZERO # Or handle error appropriately

	# Convert degrees to radians
	var lat_rad: float = deg_to_rad(latitude)
	var lon_rad: float = deg_to_rad(longitude)

	# Calculate Cartesian coordinates
	# Y is determined by latitude (height above/below equator)
	var y: float = radius * sin(lat_rad)

	# Calculate the radius of the circle projected onto the XZ plane at this latitude
	var xz_radius: float = radius * cos(lat_rad)

	# X and Z are determined by longitude on that projected circle
	var x: float = xz_radius * cos(lon_rad) # cos for X as Lon 0 is on +X
	var z: float = xz_radius * sin(lon_rad) # sin for Z as Lon increases towards +Z

	return Vector3(x, y, z)

func create_popup(title: String, message: String) -> AcceptDialog:
	var popup := AcceptDialog.new()
	popup.title = title
	popup.dialog_text = message
	get_tree().get_root().add_child.call_deferred(popup)
	await popup.ready
	popup.popup_centered()
	return popup

## Random point uniformly distributed inside a sphere of radius _radius.
func generate_gaussian_vector(mean: float, stddev: float, _radius: float) -> Vector3:
	var x := randfn(mean, stddev)
	var y := randfn(mean, stddev)
	var z := randfn(mean, stddev)
	# direction normalize so that the point is on the surface of a sphere
	var direction := Vector3(x, y, z).normalized()
	# cuberoot to ensure uniform distribution in a sphere
	var length := _radius * randf() ** (1.0 / 3.0)
	# scale the direction by the length to get a point inside the sphere
	var point := direction * length
	return point

## Date of row index "YYYY-Mmm-DD HH:MM" (with minutes).
func row_date_string(index: int) -> String:
	return str(jpl_data[index]["date"]) + " " + str(jpl_data[index]["time"]).substr(0, 5)

func has_jpl_data() -> bool:
	if jpl_data == null:
		return false
	if jpl_data is Array and jpl_data.is_empty():
		return false
	return true

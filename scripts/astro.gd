extends RefCounted
class_name Astro

const K_GAUSS: float = 0.01720209895 ## Gaussian gravitational constant [AU^1.5 / day]
const GM_SUN: float = K_GAUSS * K_GAUSS ## GM of the Sun [AU^3 / day^2]
const AU_KM: float = 149597870.7
const AU_M: float = 149597870700.0
const C_AU_PER_DAY: float = 173.1446326846693 ## speed of light [AU / day]
const OBLIQUITY_J2000_DEG: float = 23.4392911 ## obliquity of the ecliptic J2000
const PARABOLIC_TOL: float = 1e-6 ## |e - 1| below this threshold: orbit treated as parabolic
const RK4_STEPS_PER_DAY: float = 48.0 ## RK4 for beta >= 1: one step every 30 minutes

const MONTHS := {
	"Jan": 1, "Feb": 2, "Mar": 3, "Apr": 4, "May": 5, "Jun": 6,
	"Jul": 7, "Aug": 8, "Sep": 9, "Oct": 10, "Nov": 11, "Dec": 12,
}


#region Double-precision vectors
static func vec(x: float, y: float, z: float) -> PackedFloat64Array:
	return PackedFloat64Array([x, y, z])

static func v_add(a: PackedFloat64Array, b: PackedFloat64Array) -> PackedFloat64Array:
	return vec(a[0] + b[0], a[1] + b[1], a[2] + b[2])

static func v_sub(a: PackedFloat64Array, b: PackedFloat64Array) -> PackedFloat64Array:
	return vec(a[0] - b[0], a[1] - b[1], a[2] - b[2])

static func v_scale(a: PackedFloat64Array, s: float) -> PackedFloat64Array:
	return vec(a[0] * s, a[1] * s, a[2] * s)

static func v_dot(a: PackedFloat64Array, b: PackedFloat64Array) -> float:
	return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]

static func v_cross(a: PackedFloat64Array, b: PackedFloat64Array) -> PackedFloat64Array:
	return vec(a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])

static func v_len(a: PackedFloat64Array) -> float:
	return sqrt(v_dot(a, a))

static func v_unit(a: PackedFloat64Array) -> PackedFloat64Array:
	var l := v_len(a)
	if l == 0.0:
		return vec(0.0, 0.0, 0.0)
	return v_scale(a, 1.0 / l)
#endregion


#region Time
## Julian day from Horizons date/time ("2015-Nov-12", "00:00"), Meeus.
static func date_to_jd(date_str: String, time_str: String = "00:00") -> float:
	var parts := date_str.strip_edges().split("-")
	if parts.size() != 3:
		push_error("Astro.date_to_jd: invalid date '%s'" % date_str)
		return 0.0
	var year := int(parts[0])
	var month: int = MONTHS.get(parts[1].substr(0, 3), int(parts[1]))
	var day := float(parts[2])
	var t := time_str.strip_edges().split(":")
	var hours := float(t[0]) if t.size() > 0 else 0.0
	var minutes := float(t[1]) if t.size() > 1 else 0.0
	day += (hours + minutes / 60.0) / 24.0
	return calendar_to_jd(year, month, day)


## Julian day of a calendar date (Gregorian calendar, fractional day; Meeus).
static func calendar_to_jd(year: int, month: int, day: float) -> float:
	if month <= 2:
		year -= 1
		month += 12
	var a := floori(year / 100.0)
	var b := 2 - a + floori(a / 4.0)
	return floor(365.25 * (year + 4716)) + floor(30.6001 * (month + 1)) + day + b - 1524.5


## Delta-T = TT - UT in seconds (valid 1986-2150).
static func delta_t_seconds(jd: float) -> float:
	var y := 2000.0 + (jd - 2451545.0) / 365.25
	if y < 2005.0:
		var t0 := y - 2000.0
		return 63.86 + 0.3345 * t0 - 0.060374 * t0 * t0 + 0.0017275 * pow(t0, 3) + 0.000651814 * pow(t0, 4) + 0.00002373599 * pow(t0, 5)
	if y < 2050.0:
		var t := y - 2000.0
		return 62.92 + 0.32217 * t + 0.005589 * t * t
	var u := (y - 1820.0) / 100.0
	return -20.0 + 32.0 * u * u - 0.5628 * (2150.0 - y)


## State requested in TDB -> same numeric epoch in UT (pos += vel * Delta-T).
static func shift_state_tdb_to_ut(state: Array, jd: float) -> Array:
	var dt_days := delta_t_seconds(jd) / 86400.0
	return [
		float(state[0]) + float(state[3]) * dt_days,
		float(state[1]) + float(state[4]) * dt_days,
		float(state[2]) + float(state[5]) * dt_days,
		state[3], state[4], state[5],
	]
#endregion


#region Keplerian orbit
## True anomaly [rad]: elliptic, parabolic and hyperbolic orbits.
static func true_anomaly(jd: float, e: float, q: float, tp: float) -> float:
	var dt := jd - tp
	if absf(e - 1.0) < PARABOLIC_TOL:
		# Barker's equation: s^3 + 3s = W, with s = tan(nu/2)
		var w := 3.0 * K_GAUSS * dt / sqrt(2.0 * q * q * q)
		var y := pow(w + sqrt(w * w + 4.0), 1.0 / 3.0) if w >= 0.0 else -pow(-w + sqrt(w * w + 4.0), 1.0 / 3.0)
		var s := y - 1.0 / y
		return 2.0 * atan(s)
	var a := q / (1.0 - e)
	if e < 1.0:
		var n := K_GAUSS / pow(a, 1.5)
		var m := fposmod(n * dt + PI, TAU) - PI
		var big_e := m if e < 0.8 else PI * signf(m)
		for _i in range(60):
			var d := (big_e - e * sin(big_e) - m) / (1.0 - e * cos(big_e))
			big_e -= d
			if absf(d) < 1e-14:
				break
		return 2.0 * atan2(sqrt(1.0 + e) * sin(big_e / 2.0), sqrt(1.0 - e) * cos(big_e / 2.0))
	# Hyperbola: M = e sinh(H) - H
	var nh := K_GAUSS / pow(-a, 1.5)
	var mh := nh * dt
	var h := asinh(mh / e)
	for _i in range(60):
		var d := (e * sinh(h) - h - mh) / (e * cosh(h) - 1.0)
		h -= d
		if absf(d) < 1e-14:
			break
	return 2.0 * atan2(sqrt(e + 1.0) * sinh(h / 2.0), sqrt(e - 1.0) * cosh(h / 2.0))


## Heliocentric ecliptic state from the orbital elements (angles in degrees).
static func kepler_state(jd: float, e: float, q: float, tp: float, om_deg: float, w_deg: float, inc_deg: float) -> Dictionary:
	var nu := true_anomaly(jd, e, q, tp)
	var p := q * (1.0 + e) # semi-latus rectum, valid for every conic
	var r := p / (1.0 + e * cos(nu))
	var sqrt_mu_p := sqrt(GM_SUN / p)
	# vectors in the orbital plane (perifocal frame)
	var pos_pf := vec(r * cos(nu), r * sin(nu), 0.0)
	var vel_pf := vec(-sqrt_mu_p * sin(nu), sqrt_mu_p * (e + cos(nu)), 0.0)
	var rot := _perifocal_to_ecliptic(om_deg, w_deg, inc_deg)
	return {
		"pos": _mat_mul(rot, pos_pf),
		"vel": _mat_mul(rot, vel_pf),
		"r": r,
		"nu": rad_to_deg(nu),
	}


## Comet state from the Horizons elements stored in Util.
static func comet_state(jd: float) -> Dictionary:
	return kepler_state(jd, Util.ec, Util.qr, Util.tp, Util.om, Util.w, Util.incl)


## Perifocal -> ecliptic rotation matrix (3x3, by rows).
static func _perifocal_to_ecliptic(om_deg: float, w_deg: float, inc_deg: float) -> Array[PackedFloat64Array]:
	var co := cos(deg_to_rad(om_deg))
	var so := sin(deg_to_rad(om_deg))
	var cw := cos(deg_to_rad(w_deg))
	var sw := sin(deg_to_rad(w_deg))
	var ci := cos(deg_to_rad(inc_deg))
	var si := sin(deg_to_rad(inc_deg))
	var m: Array[PackedFloat64Array] = [
		vec(co * cw - so * sw * ci, -co * sw - so * cw * ci, so * si),
		vec(so * cw + co * sw * ci, -so * sw + co * cw * ci, -co * si),
		vec(sw * si, cw * si, ci),
	]
	return m

static func _mat_mul(m: Array[PackedFloat64Array], v: PackedFloat64Array) -> PackedFloat64Array:
	return vec(v_dot(m[0], v), v_dot(m[1], v), v_dot(m[2], v))
## Osculating elements from a state vector (inverse of kepler_state).
static func state_to_elements(pos: PackedFloat64Array, vel: PackedFloat64Array, mu: float = GM_SUN) -> Dictionary:
	var h := v_cross(pos, vel)
	var h_len := v_len(h)
	var r_len := v_len(pos)
	var e_vec := v_sub(v_scale(v_cross(vel, h), 1.0 / mu), v_scale(pos, 1.0 / r_len))
	var e := v_len(e_vec)
	var incl := acos(clampf(h[2] / h_len, -1.0, 1.0))
	var n := vec(-h[1], h[0], 0.0) # ascending node direction (z x h)
	var n_len := v_len(n)
	var om := 0.0
	var w := 0.0
	if n_len > 1e-12:
		om = atan2(n[1], n[0])
		if e > 1e-10:
			w = acos(clampf(v_dot(n, e_vec) / (n_len * e), -1.0, 1.0))
			if e_vec[2] < 0.0:
				w = TAU - w
	elif e > 1e-10:
		w = atan2(e_vec[1], e_vec[0]) # orbit in the ecliptic plane
	var nu := 0.0
	if e > 1e-10:
		nu = acos(clampf(v_dot(e_vec, pos) / (e * r_len), -1.0, 1.0))
		if v_dot(pos, vel) < 0.0:
			nu = -nu # approaching the perihelion
	return {
		"e": e, "q": h_len * h_len / mu / (1.0 + e),
		"om": fposmod(rad_to_deg(om), 360.0), "w": fposmod(rad_to_deg(w), 360.0), "incl": rad_to_deg(incl),
		"nu": rad_to_deg(nu),
	}
#endregion


#region Reference frame conversions
static func ecl_to_eq(v: PackedFloat64Array) -> PackedFloat64Array:
	var eps := deg_to_rad(OBLIQUITY_J2000_DEG)
	return vec(v[0], v[1] * cos(eps) - v[2] * sin(eps), v[1] * sin(eps) + v[2] * cos(eps))

static func eq_to_ecl(v: PackedFloat64Array) -> PackedFloat64Array:
	var eps := deg_to_rad(OBLIQUITY_J2000_DEG)
	return vec(v[0], v[1] * cos(eps) + v[2] * sin(eps), -v[1] * sin(eps) + v[2] * cos(eps))

## Equatorial unit vector from RA/Dec in degrees.
static func radec_to_unit_eq(ra_deg: float, dec_deg: float) -> PackedFloat64Array:
	var ra := deg_to_rad(ra_deg)
	var dec := deg_to_rad(dec_deg)
	return vec(cos(dec) * cos(ra), cos(dec) * sin(ra), sin(dec))

## RA/Dec in degrees from an equatorial vector.
static func unit_eq_to_radec(v: PackedFloat64Array) -> Vector2:
	var u := v_unit(v)
	return Vector2(fposmod(rad_to_deg(atan2(u[1], u[0])), 360.0), rad_to_deg(asin(clampf(u[2], -1.0, 1.0))))

## Ecliptic -> Godot (x, z, -y). Only for small or scaled vectors.
static func ecl_to_godot(v: PackedFloat64Array) -> Vector3:
	return Vector3(v[0], v[2], -v[1])

static func godot_to_ecl(v: Vector3) -> PackedFloat64Array:
	return vec(v.x, -v.z, v.y)
#endregion


#region Observation geometry
## Earth position from an ephemeris row (astrometric RA/Dec and Delta).
static func earth_position(jd: float, entry: Dictionary) -> PackedFloat64Array:
	var delta := float(entry["delta"])
	var tau := delta / C_AU_PER_DAY
	var comet_emit := comet_state(jd - tau)["pos"] as PackedFloat64Array
	var los_ecl := eq_to_ecl(radec_to_unit_eq(float(entry["right_ascension"]), float(entry["declination"])))
	return v_sub(comet_emit, v_scale(los_ecl, delta))

## Position angle (from North towards East) on the plane of the sky.
static func position_angle(dir_eq: PackedFloat64Array, los_eq: PackedFloat64Array) -> float:
	var los := v_unit(los_eq)
	var north_pole := vec(0.0, 0.0, 1.0)
	var north := v_unit(v_sub(north_pole, v_scale(los, v_dot(north_pole, los))))
	var east := v_unit(v_cross(north_pole, los))
	return fposmod(rad_to_deg(atan2(v_dot(dir_eq, east), v_dot(dir_eq, north))), 360.0)

## True if the row has the Horizons state vectors (comet_state, earth_state).
static func has_state_vectors(entry: Dictionary) -> bool:
	return entry.has("comet_state") and entry.has("earth_state") \
		and (entry["comet_state"] as Array).size() == 6 and (entry["earth_state"] as Array).size() == 6

static func _state_pos(s: Array) -> PackedFloat64Array:
	return vec(float(s[0]), float(s[1]), float(s[2]))

static func _state_vel(s: Array) -> PackedFloat64Array:
	return vec(float(s[3]), float(s[4]), float(s[5]))


## Comet and Earth states of a row: Horizons vectors, or Kepler if missing.
static func entry_state(entry: Dictionary) -> Dictionary:
	var jd := date_to_jd(str(entry["date"]), str(entry["time"]))
	if has_state_vectors(entry):
		return {
			"jd": jd, "source": "horizons",
			"comet_pos": _state_pos(entry["comet_state"]), "comet_vel": _state_vel(entry["comet_state"]),
			"earth_pos": _state_pos(entry["earth_state"]), "earth_vel": _state_vel(entry["earth_state"]),
		}
	var st := comet_state(jd)
	return {
		"jd": jd, "source": "kepler",
		"comet_pos": st["pos"], "comet_vel": st["vel"],
		"earth_pos": earth_position(jd, entry), "earth_vel": PackedFloat64Array(),
	}


## Geometry of an ephemeris row (r, Delta, RA/Dec, STO, Sun PA...) with light time.
static func observation_geometry(entry: Dictionary) -> Dictionary:
	var s := entry_state(entry)
	var comet_pos: PackedFloat64Array = s["comet_pos"]
	var comet_vel: PackedFloat64Array = s["comet_vel"]
	var earth: PackedFloat64Array = s["earth_pos"]
	var comet_emit := comet_pos
	if s["source"] == "horizons":
		# light-time correction: two iterations are enough (tau changes by ~1e-8 days)
		for _i in range(2):
			var tau := v_len(v_sub(comet_emit, earth)) / C_AU_PER_DAY
			comet_emit = v_sub(comet_pos, v_scale(comet_vel, tau))
	else:
		var tau_k := float(entry["delta"]) / C_AU_PER_DAY
		comet_emit = comet_state(float(s["jd"]) - tau_k)["pos"]
	var los_ecl := v_sub(comet_emit, earth) # Earth -> comet
	var los_eq := ecl_to_eq(los_ecl)
	var to_sun_eq := ecl_to_eq(v_scale(comet_emit, -1.0)) # comet -> Sun
	var anti_vel_eq := ecl_to_eq(v_scale(comet_vel, -1.0))
	var phase := rad_to_deg(acos(clampf(v_dot(v_unit(v_scale(comet_emit, -1.0)), v_unit(v_scale(los_ecl, -1.0))), -1.0, 1.0)))
	var radec := unit_eq_to_radec(los_eq)
	var los_jpl := radec_to_unit_eq(float(entry["right_ascension"]), float(entry["declination"]))
	var sep_arcsec := rad_to_deg(acos(clampf(v_dot(v_unit(los_eq), los_jpl), -1.0, 1.0))) * 3600.0
	return {
		"jd": s["jd"], "source": s["source"],
		"comet_pos": comet_pos, "comet_vel": comet_vel, "comet_emit": comet_emit,
		"earth_pos": earth, "earth_vel": s["earth_vel"],
		"los_ecl": los_ecl,
		"r": v_len(comet_emit), "r_jpl": float(entry["sun_distance_r"]),
		"delta": v_len(los_ecl), "delta_jpl": float(entry["delta"]),
		"ra": radec.x, "dec": radec.y, "radec_sep_arcsec": sep_arcsec,
		"sto": phase, "sto_jpl": float(entry["sto"]),
		"sun_pa": position_angle(to_sun_eq, los_eq), "sun_pa_jpl": float(entry["sun_pa"]),
		"psamv": position_angle(anti_vel_eq, los_eq), "psamv_jpl": float(entry["psamv"]),
		"sky_mot_pa": position_angle(ecl_to_eq(relative_velocity(comet_vel, s["earth_vel"], earth)), los_eq),
		"sky_mot_pa_jpl": float(entry.get("sky_motion_pa", NAN)),
	}


## Comet velocity relative to the Earth (circular Earth orbit if no vectors).
static func relative_velocity(comet_vel: PackedFloat64Array, earth_vel: PackedFloat64Array, earth_pos: PackedFloat64Array) -> PackedFloat64Array:
	var ev := earth_vel
	if ev.size() != 3:
		var r := v_len(earth_pos)
		ev = v_scale(v_unit(v_cross(vec(0.0, 0.0, 1.0), earth_pos)), sqrt(GM_SUN / r))
	return v_sub(comet_vel, ev)


## Apparent motion on the sky [arcsec/min] (Horizons Sky_motion).
static func sky_motion_arcsec_min(rel_vel: PackedFloat64Array, los_ecl: PackedFloat64Array) -> float:
	var u := v_unit(los_ecl)
	var transverse := v_sub(rel_vel, v_scale(u, v_dot(rel_vel, u)))
	return v_len(transverse) / v_len(los_ecl) * rad_to_deg(1.0) * 3600.0 / 1440.0


## Earth state from the JPL approximate elements.
static func earth_state_approx(jd: float) -> Array:
	var h := 0.01
	var vel := v_scale(v_sub(planet_position(2, jd + h), planet_position(2, jd - h)), 0.5 / h)
	return [planet_position(2, jd), vel]


## Observation geometry from comet and Earth states, without an ephemeris row.
static func observation_from_states(jd: float, comet_pos: PackedFloat64Array, comet_vel: PackedFloat64Array,
		earth_pos: PackedFloat64Array, earth_vel: PackedFloat64Array) -> Dictionary:
	var date_time := jd_to_string(jd).split(" ")
	return observation_geometry({
		"date": date_time[0], "time": date_time[1],
		"comet_state": [comet_pos[0], comet_pos[1], comet_pos[2], comet_vel[0], comet_vel[1], comet_vel[2]],
		"earth_state": [earth_pos[0], earth_pos[1], earth_pos[2], earth_vel[0], earth_vel[1], earth_vel[2]],
		# placeholders read by observation_geometry (comparison values)
		"right_ascension": "0", "declination": "0", "sun_distance_r": "0", "delta": "0",
		"sto": "0", "sun_pa": "0", "psamv": "0",
	})
#endregion


#region Validation
## Compares the model with the Horizons rows and prints the maximum differences.
static func validate_against_jpl() -> Dictionary:
	var max_err := {"r_km": 0.0, "delta_km": 0.0, "radec_arcsec": 0.0, "sto": 0.0, "sun_pa": 0.0, "psamv": 0.0, "sky_mot_pa": 0.0}
	if Util.jpl_data == null or Util.jpl_data.size() == 0:
		push_warning("Astro.validate_against_jpl: no ephemeris loaded")
		return max_err
	var source := ""
	for entry: Dictionary in Util.jpl_data:
		var g := observation_geometry(entry)
		source = g["source"]
		var err := {
			"r_km": absf(g["r"] - g["r_jpl"]) * AU_KM,
			"delta_km": absf(g["delta"] - g["delta_jpl"]) * AU_KM,
			"radec_arcsec": g["radec_sep_arcsec"],
			"sto": absf(g["sto"] - g["sto_jpl"]),
			"sun_pa": absf(_angle_diff(g["sun_pa"], g["sun_pa_jpl"])),
			"psamv": absf(_angle_diff(g["psamv"], g["psamv_jpl"])),
			"sky_mot_pa": 0.0 if is_nan(g["sky_mot_pa_jpl"]) else absf(_angle_diff(g["sky_mot_pa"], g["sky_mot_pa_jpl"])),
		}
		for k: String in err:
			max_err[k] = maxf(max_err[k], err[k])
	var note := "" if source == "horizons" else " (Delta not independent: Earth derived from Delta)"
	print_rich("[b]Astro vs JPL validation[/b] (source: %s, %d rows) - maximum differences: r %.0f km, Delta %.0f km%s, RA/Dec %.2f\", STO %.4f°, Sun PA %.3f°, PsAMV %.3f°, Sky mot PA %.3f°" % [
		source, Util.jpl_data.size(), max_err["r_km"], max_err["delta_km"], note,
		max_err["radec_arcsec"], max_err["sto"], max_err["sun_pa"], max_err["psamv"], max_err["sky_mot_pa"]])
	return max_err

static func _angle_diff(a: float, b: float) -> float:
	return fposmod(a - b + 180.0, 360.0) - 180.0
#endregion


#region Horizons state vectors
## Reads a Horizons VECTORS table (CSV) -> [x, y, z, vx, vy, vz].
static func parse_vectors_csv(result_text: String) -> Array:
	var rows: Array = []
	var start := result_text.find("$$SOE")
	var end := result_text.find("$$EOE")
	if start == -1 or end == -1 or end < start:
		return rows
	var body := result_text.substr(start + 5, end - start - 5)
	for line in body.split("\n"):
		var cols := line.strip_edges().split(",")
		if cols.size() < 8:
			continue
		var state: Array = []
		for i in range(2, 8):
			state.append(float(cols[i].strip_edges()))
		rows.append(state)
	return rows
#endregion


#region Scene geometry (comet-centred rendering)
## Geometry of the selected date (Godot frame, comet at the origin).
static var scene: Dictionary = {}

## Name of the object searched in Settings (used as label in the top view).
static var target_name: String = ""

## Converts an equatorial vector into a Godot Vector3.
static func eq_to_godot(v_eq: PackedFloat64Array) -> Vector3:
	return ecl_to_godot(eq_to_ecl(v_eq))

## Direction of the north celestial pole in the Godot frame.
static func celestial_north_godot() -> Vector3:
	return eq_to_godot(vec(0.0, 0.0, 1.0)).normalized()

## Spin axis unit vector from the pole RA/Dec (degrees).
static func pole_godot(pole_ra_deg: float, pole_dec_deg: float) -> Vector3:
	return eq_to_godot(radec_to_unit_eq(pole_ra_deg, pole_dec_deg)).normalized()

## Computes the geometry of the ephemeris row and stores it in Astro.scene.
static func compute_scene_geometry(entry: Dictionary) -> Dictionary:
	var g := observation_geometry(entry)
	var comet_emit: PackedFloat64Array = g["comet_emit"]
	var comet_vel: PackedFloat64Array = g["comet_vel"]
	var rel_vel := relative_velocity(comet_vel, g["earth_vel"], g["earth_pos"])
	g["to_sun"] = ecl_to_godot(v_unit(v_scale(comet_emit, -1.0))).normalized() ## comet -> Sun
	g["los"] = ecl_to_godot(v_unit(g["los_ecl"])).normalized() ## Earth -> comet
	g["north"] = celestial_north_godot()
	g["velocity_relative"] = ecl_to_godot(v_unit(rel_vel)).normalized() ## motion relative to the Earth
	scene = g
	return g

static func has_scene() -> bool:
	return not scene.is_empty()

## Geometry dt_days from the selected date (Kepler), used during SIM.
static func epoch_geometry(dt_days: float) -> Dictionary:
	var comet_st := propagate(scene["comet_emit"], scene["comet_vel"], dt_days, GM_SUN)
	var comet_pos: PackedFloat64Array = comet_st[0]
	var earth: PackedFloat64Array = scene["earth_pos"]
	var earth_vel: PackedFloat64Array = scene["earth_vel"]
	if earth_vel.size() != 3:
		# no Horizons vectors: circular Earth orbit, as in relative_velocity
		earth_vel = v_scale(v_unit(v_cross(vec(0.0, 0.0, 1.0), earth)), sqrt(GM_SUN / v_len(earth)))
	var earth_pos: PackedFloat64Array = propagate(earth, earth_vel, dt_days, GM_SUN)[0]
	var los_ecl := v_sub(comet_pos, earth_pos) # Earth -> comet
	var los_eq := ecl_to_eq(los_ecl)
	var to_sun_ecl := v_scale(comet_pos, -1.0) # comet -> Sun
	var radec := unit_eq_to_radec(los_eq)
	return {
		"comet_pos": comet_pos, "comet_vel": comet_st[1],
		"r": v_len(comet_pos), "delta": v_len(los_ecl),
		"sto": rad_to_deg(acos(clampf(v_dot(v_unit(to_sun_ecl), v_unit(v_scale(los_ecl, -1.0))), -1.0, 1.0))),
		"sun_pa": position_angle(ecl_to_eq(to_sun_ecl), los_eq),
		"ra": radec.x, "dec": radec.y,
		"to_sun": ecl_to_godot(v_unit(to_sun_ecl)).normalized(),
	}

## Subsolar latitude (degrees).
static func subsolar_latitude_deg(pole: Vector3) -> float:
	if not has_scene():
		return NAN
	return rad_to_deg(asin(clampf(pole.dot(scene["to_sun"]), -1.0, 1.0)))
#endregion


#region Orbit propagation (dust dynamics)
## Stumpff functions [C, S].
static func _stumpff(z: float) -> PackedFloat64Array:
	if z > 1e-8:
		var sz := sqrt(z)
		return PackedFloat64Array([(1.0 - cos(sz)) / z, (sz - sin(sz)) / (sz * sz * sz)])
	if z < -1e-8:
		var sn := sqrt(-z)
		return PackedFloat64Array([(cosh(sn) - 1.0) / (-z), (sinh(sn) - sn) / (sn * sn * sn)])
	return PackedFloat64Array([0.5 - z / 24.0, 1.0 / 6.0 - z / 120.0])


## Two-body propagation over dt days (universal anomaly, Curtis).
## For grains mu = (1 - beta) GM; RK4 if mu <= 0 (beta >= 1).
static func propagate(r0: PackedFloat64Array, v0: PackedFloat64Array, dt: float, mu: float) -> Array:
	if dt == 0.0:
		return [r0, v0]
	if mu <= 1e-20:
		return _propagate_numeric(r0, v0, dt, mu)
	var rn0 := v_len(r0)
	var vn0 := v_len(v0)
	var vr0 := v_dot(r0, v0) / rn0
	var sm := sqrt(mu)
	var alpha := 2.0 / rn0 - vn0 * vn0 / mu
	var chi := sm * absf(alpha) * dt if absf(alpha) > 1e-12 else sm * dt / rn0
	var cs := _stumpff(alpha * chi * chi)
	for _i in range(100):
		var z := alpha * chi * chi
		cs = _stumpff(z)
		var f_chi := rn0 * vr0 / sm * chi * chi * cs[0] + (1.0 - alpha * rn0) * chi * chi * chi * cs[1] + rn0 * chi - sm * dt
		var df_chi := rn0 * vr0 / sm * chi * (1.0 - z * cs[1]) + (1.0 - alpha * rn0) * chi * chi * cs[0] + rn0
		var d := f_chi / df_chi
		chi -= d
		if absf(d) < 1e-15 * maxf(1.0, absf(chi)):
			break
	var z_end := alpha * chi * chi
	cs = _stumpff(z_end)
	var f := 1.0 - chi * chi / rn0 * cs[0]
	var g := dt - chi * chi * chi * cs[1] / sm
	var r := v_add(v_scale(r0, f), v_scale(v0, g))
	var rn := v_len(r)
	var fdot := sm / (rn * rn0) * (z_end * chi * cs[1] - chi)
	var gdot := 1.0 - chi * chi / rn * cs[0]
	return [r, v_add(v_scale(r0, fdot), v_scale(v0, gdot))]


## RK4 for beta >= 1, one step every 30 min.
static func _propagate_numeric(r0: PackedFloat64Array, v0: PackedFloat64Array, dt: float, mu: float) -> Array:
	var steps := clampi(ceili(absf(dt) * RK4_STEPS_PER_DAY), 20, 20000)
	var h := dt / steps
	var h2 := h * 0.5
	var h6 := h / 6.0
	var x := r0[0]
	var y := r0[1]
	var z := r0[2]
	var vx := v0[0]
	var vy := v0[1]
	var vz := v0[2]
	for _i in range(steps):
		# k1
		var k := -mu / pow(x * x + y * y + z * z, 1.5)
		var a1x := k * x
		var a1y := k * y
		var a1z := k * z
		# k2 (position x + v*h/2, velocity v + a1*h/2)
		var px := x + vx * h2
		var py := y + vy * h2
		var pz := z + vz * h2
		var v2x := vx + a1x * h2
		var v2y := vy + a1y * h2
		var v2z := vz + a1z * h2
		k = -mu / pow(px * px + py * py + pz * pz, 1.5)
		var a2x := k * px
		var a2y := k * py
		var a2z := k * pz
		# k3 (position x + v2*h/2, velocity v + a2*h/2)
		px = x + v2x * h2
		py = y + v2y * h2
		pz = z + v2z * h2
		var v3x := vx + a2x * h2
		var v3y := vy + a2y * h2
		var v3z := vz + a2z * h2
		k = -mu / pow(px * px + py * py + pz * pz, 1.5)
		var a3x := k * px
		var a3y := k * py
		var a3z := k * pz
		# k4 (position x + v3*h, velocity v + a3*h)
		px = x + v3x * h
		py = y + v3y * h
		pz = z + v3z * h
		var v4x := vx + a3x * h
		var v4y := vy + a3y * h
		var v4z := vz + a3z * h
		k = -mu / pow(px * px + py * py + pz * pz, 1.5)
		x += h6 * (vx + 2.0 * v2x + 2.0 * v3x + v4x)
		y += h6 * (vy + 2.0 * v2y + 2.0 * v3y + v4y)
		z += h6 * (vz + 2.0 * v2z + 2.0 * v3z + v4z)
		vx += h6 * (a1x + 2.0 * a2x + 2.0 * a3x + k * px)
		vy += h6 * (a1y + 2.0 * a2y + 2.0 * a3y + k * py)
		vz += h6 * (a1z + 2.0 * a2z + 2.0 * a3z + k * pz)
	return [vec(x, y, z), vec(vx, vy, vz)]


## Velocity conversion from m/s to AU/day.
static func m_s_to_au_day(v: float) -> float:
	return v * 86400.0 / AU_M


## AU displacement -> scene units (Util.scale).
static func au_to_scene(rel_ecl: PackedFloat64Array) -> Vector3:
	var s := AU_M / maxf(Util.scale, 1e-30)
	return Vector3(rel_ecl[0] * s, rel_ecl[2] * s, -rel_ecl[1] * s)
#endregion


#region Planets (JPL approximate positions)
## JPL approximate elements, Table 1 (1800-2050):
## https://ssd.jpl.nasa.gov/planets/approx_pos.html
const PLANETS := [
	{"name": "Mercury", "color": Color(0.7, 0.7, 0.7),
		"el": [0.38709927, 0.20563593, 7.00497902, 252.25032350, 77.45779628, 48.33076593],
		"rate": [0.00000037, 0.00001906, -0.00594749, 149472.67411175, 0.16047689, -0.12534081]},
	{"name": "Venus", "color": Color(0.95, 0.85, 0.6),
		"el": [0.72333566, 0.00677672, 3.39467605, 181.97909950, 131.60246718, 76.67984255],
		"rate": [0.00000390, -0.00004107, -0.00078890, 58517.81538729, 0.00268329, -0.27769418]},
	{"name": "Earth", "color": Color(0.3, 0.55, 1.0),
		"el": [1.00000261, 0.01671123, -0.00001531, 100.46457166, 102.93768193, 0.0],
		"rate": [0.00000562, -0.00004392, -0.01294668, 35999.37244981, 0.32327364, 0.0]},
	{"name": "Mars", "color": Color(0.9, 0.45, 0.3),
		"el": [1.52371034, 0.09339410, 1.84969142, -4.55343205, -23.94362959, 49.55953891],
		"rate": [0.00001847, 0.00007882, -0.00813131, 19140.30268499, 0.44441088, -0.29257343]},
	{"name": "Jupiter", "color": Color(0.85, 0.7, 0.5),
		"el": [5.20288700, 0.04838624, 1.30439695, 34.39644051, 14.72847983, 100.47390909],
		"rate": [-0.00011607, -0.00013253, -0.00183714, 3034.74612775, 0.21252668, 0.20469106]},
	{"name": "Saturn", "color": Color(0.9, 0.8, 0.55),
		"el": [9.53667594, 0.05386179, 2.48599187, 49.95424423, 92.59887831, 113.66242448],
		"rate": [-0.00125060, -0.00050991, 0.00193609, 1222.49362201, -0.41897216, -0.28867794]},
	{"name": "Uranus", "color": Color(0.6, 0.85, 0.9),
		"el": [19.18916464, 0.04725744, 0.77263783, 313.23810451, 170.95427630, 74.01692503],
		"rate": [-0.00196176, -0.00004397, -0.00242939, 428.48202785, 0.40805281, 0.04240589]},
	{"name": "Neptune", "color": Color(0.4, 0.55, 1.0),
		"el": [30.06992276, 0.00859048, 1.77004347, -55.12002969, 44.96476227, 131.78422574],
		"rate": [0.00026291, 0.00005105, 0.00035372, 218.45945325, -0.32241464, -0.00508664]},
]

## Elements of planet i at jd: [a, e, inc, w, om, M].
static func planet_elements(i: int, jd: float) -> PackedFloat64Array:
	var el: Array = PLANETS[i]["el"]
	var rate: Array = PLANETS[i]["rate"]
	var t := (jd - 2451545.0) / 36525.0
	var a: float = el[0] + rate[0] * t
	var e: float = el[1] + rate[1] * t
	var inc: float = el[2] + rate[2] * t
	var l: float = el[3] + rate[3] * t
	var peri: float = el[4] + rate[4] * t
	var node: float = el[5] + rate[5] * t
	return PackedFloat64Array([a, e, inc, peri - node, node, fposmod(l - peri + 180.0, 360.0) - 180.0])

## Heliocentric ecliptic J2000 position [AU] of planet i at time jd.
static func planet_position(i: int, jd: float) -> PackedFloat64Array:
	var p := planet_elements(i, jd)
	var e := p[1]
	var m := deg_to_rad(p[5])
	var big_e := m + e * sin(m)
	for _k in range(30):
		var d := (big_e - e * sin(big_e) - m) / (1.0 - e * cos(big_e))
		big_e -= d
		if absf(d) < 1e-12:
			break
	var x := p[0] * (cos(big_e) - e)
	var y := p[0] * sqrt(1.0 - e * e) * sin(big_e)
	return _mat_mul(_perifocal_to_ecliptic(p[4], p[3], p[2]), vec(x, y, 0.0))

## Point of the orbit of planet i (at time jd) for eccentric anomaly big_e.
static func planet_orbit_point(i: int, jd: float, big_e: float) -> PackedFloat64Array:
	var p := planet_elements(i, jd)
	var e := p[1]
	var x := p[0] * (cos(big_e) - e)
	var y := p[0] * sqrt(1.0 - e * e) * sin(big_e)
	return _mat_mul(_perifocal_to_ecliptic(p[4], p[3], p[2]), vec(x, y, 0.0))


## Date "YYYY-Mmm-DD HH:MM" (Horizons format) from the Julian day (Meeus).
static func jd_to_string(jd: float) -> String:
	var z := floori(jd + 0.5)
	var f := jd + 0.5 - z
	var alpha := floori((z - 1867216.25) / 36524.25)
	var a := z + 1 + alpha - floori(alpha / 4.0)
	var b := a + 1524
	var c := floori((b - 122.1) / 365.25)
	var d := floori(365.25 * c)
	var e := floori((b - d) / 30.6001)
	var day_f := b - d - floori(30.6001 * e) + f
	var day := floori(day_f)
	var month := e - 1 if e < 14 else e - 13
	var year := c - 4716 if month > 2 else c - 4715
	var minutes := roundi((day_f - day) * 1440.0)
	if minutes >= 1440:
		minutes = 1439
	var names := ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
	return "%04d-%s-%02d %02d:%02d" % [year, names[month - 1], day, minutes / 60, minutes % 60]
#endregion

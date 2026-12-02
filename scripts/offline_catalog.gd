extends RefCounted
class_name OfflineCatalog

const CATALOG_PATH := "res://data/AllCometEls.txt" ## copy distributed with the program
## Updated copy downloaded from the MPC (Update MPC catalog button): used if present
const DOWNLOADED_PATH := "user://AllCometEls.txt"
const MPC_URL := "https://www.minorplanetcenter.net/iau/MPCORB/AllCometEls.txt"
## Warn when the dates are this far from the epoch of the elements [days]
const EPOCH_WARNING_DAYS := 365.0
## Most comets listed in the selection menu when the query matches several
const MAX_CHOICES := 40

static var _entries: Array[Dictionary] = []


#region Catalog
## Reads the catalog once (downloaded copy preferred).
static func load_catalog() -> bool:
	if not _entries.is_empty():
		return true
	_entries = parse_file(current_path())
	if _entries.is_empty():
		push_error("Offline catalog not found or empty: %s" % current_path())
	return not _entries.is_empty()


## Path of the catalog in use.
static func current_path() -> String:
	return DOWNLOADED_PATH if FileAccess.file_exists(DOWNLOADED_PATH) else CATALOG_PATH


## Catalog in use, for the interface: "downloaded on yyyy/mm/dd" or "built-in".
static func current_description() -> String:
	if FileAccess.file_exists(DOWNLOADED_PATH):
		var date := Time.get_date_dict_from_unix_time(FileAccess.get_modified_time(DOWNLOADED_PATH))
		return "downloaded on %04d/%02d/%02d" % [date["year"], date["month"], date["day"]]
	return "built-in copy"


## All the valid comets of an MPC file (empty if the file is missing or not valid).
static func parse_file(path: String) -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return entries
	while not file.eof_reached():
		var entry := _parse_line(file.get_line())
		if not entry.is_empty():
			entries.append(entry)
	return entries


## Forgets the parsed catalog: the next search reads the file again.
static func reload() -> void:
	_entries.clear()


## One line of the MPC format (columns are 1-based in the MPC description).
static func _parse_line(line: String) -> Dictionary:
	if line.length() < 102:
		return {}
	var q_str := line.substr(30, 9).strip_edges()
	var e_str := line.substr(41, 8).strip_edges()
	if not q_str.is_valid_float() or not e_str.is_valid_float():
		return {}
	var year := int(line.substr(14, 4))
	var month := int(line.substr(19, 2))
	var day := float(line.substr(22, 7))
	var full_name := line.substr(102, 56).strip_edges()
	var epoch_str := line.substr(81, 8).strip_edges()
	return {
		"name": full_name,
		"designation": _designation_of(full_name),
		"q": float(q_str),
		"e": float(e_str),
		"w": float(line.substr(51, 8)),
		"om": float(line.substr(61, 8)),
		"incl": float(line.substr(71, 8)),
		"tp": Astro.calendar_to_jd(year, month, day), # TT
		"epoch": Astro.calendar_to_jd(int(epoch_str.substr(0, 4)), int(epoch_str.substr(4, 2)), float(epoch_str.substr(6, 2))) if epoch_str.length() == 8 else NAN,
		"epoch_str": epoch_str,
		"epoch_text": "%s/%s/%s" % [epoch_str.substr(0, 4), epoch_str.substr(4, 2), epoch_str.substr(6, 2)] if epoch_str.length() == 8 else epoch_str,
	}


## "67P/Churyumov-Gerasimenko" -> "67P"; "C/2023 A3 (Tsuchinshan-ATLAS)" -> "C/2023 A3"
static func _designation_of(full_name: String) -> String:
	var paren := full_name.find(" (")
	if paren > 0:
		return full_name.substr(0, paren)
	var slash := full_name.find("/")
	if slash > 0 and full_name.substr(0, slash).ends_with("P"):
		return full_name.substr(0, slash)
	return full_name


static func _normalize(text: String) -> String:
	return text.to_lower().replace(" ", "")


## Finds a comet by designation or name; several matches -> {"choices"}.
static func find(query: String) -> Dictionary:
	if not load_catalog():
		return {"error": "Offline catalog not found (%s)." % current_path()}
	var q := _normalize(query)
	if q == "":
		return {"error": "Please enter a valid target name or designation."}
	var exact: Array[Dictionary] = []
	var partial: Array[Dictionary] = []
	for entry in _entries:
		var entry_name := _normalize(entry["name"])
		var designation := _normalize(entry["designation"])
		if designation == q or entry_name == q:
			exact.append(entry)
		elif entry_name.contains(q):
			partial.append(entry)
	if exact.size() >= 1:
		return exact[0]
	if partial.size() == 1:
		return partial[0]
	if partial.is_empty():
		return {"error": "No comet matching \"%s\" in the offline catalog." % query}
	if partial.size() > MAX_CHOICES:
		return {"error": "%d comets match \"%s\". Please be more specific." % [partial.size(), query]}
	return {"choices": partial}
#endregion


#region Ephemeris
## Ephemeris rows in the same format as Horizons.
static func build_ephemeris(el: Dictionary, jd_list: PackedFloat64Array) -> Array:
	var rows: Array = []
	for jd in jd_list:
		rows.append(_ephemeris_row(el, jd))
	return rows


static func _ephemeris_row(el: Dictionary, jd: float) -> Dictionary:
	var jd_tt := jd + Astro.delta_t_seconds(jd) / 86400.0 # the elements use TT
	var k := Astro.kepler_state(jd_tt, el["e"], el["q"], el["tp"], el["om"], el["w"], el["incl"])
	var comet_pos: PackedFloat64Array = k["pos"]
	var comet_vel: PackedFloat64Array = k["vel"]
	# Earth (Earth-Moon barycentre, JPL approximate elements)
	var earth_st := Astro.earth_state_approx(jd_tt)
	var earth_pos: PackedFloat64Array = earth_st[0]
	var earth_vel: PackedFloat64Array = earth_st[1]
	var g := Astro.observation_from_states(jd, comet_pos, comet_vel, earth_pos, earth_vel)
	var date_time := Astro.jd_to_string(jd).split(" ")
	var entry := {
		"date": date_time[0], "time": date_time[1],
		"comet_state": [comet_pos[0], comet_pos[1], comet_pos[2], comet_vel[0], comet_vel[1], comet_vel[2]],
		"earth_state": [earth_pos[0], earth_pos[1], earth_pos[2], earth_vel[0], earth_vel[1], earth_vel[2]],
	}
	var emit: PackedFloat64Array = g["comet_emit"]
	var los: PackedFloat64Array = g["los_ecl"]
	var r: float = g["r"]
	var delta: float = g["delta"]
	var los_unit := Astro.v_unit(los)
	var rel_vel := Astro.v_sub(comet_vel, earth_vel)
	var km_s := Astro.AU_KM / 86400.0
	var sky_motion := Astro.sky_motion_arcsec_min(rel_vel, los)
	# plane angle: elevation of the observer above the comet orbital plane
	var normal := Astro.v_unit(Astro.v_cross(comet_pos, comet_vel))
	var pl_ang := rad_to_deg(asin(clampf(Astro.v_dot(Astro.v_scale(los_unit, -1.0), normal), -1.0, 1.0)))
	var nu := rad_to_deg(Astro.true_anomaly(jd_tt - delta / Astro.C_AU_PER_DAY, el["e"], el["q"], el["tp"]))
	entry["right_ascension"] = "%.5f" % g["ra"]
	entry["declination"] = "%.5f" % g["dec"]
	entry["sun_pa"] = "%.3f" % g["sun_pa"]
	entry["sun_pa_dist"] = "0"
	entry["sun_distance_r"] = "%.9f" % r
	entry["sun_r_dot"] = "%.4f" % (Astro.v_dot(emit, comet_vel) / r * km_s)
	entry["delta"] = "%.9f" % delta
	entry["delta_dot"] = "%.4f" % (Astro.v_dot(los_unit, rel_vel) * km_s)
	entry["sto"] = "%.4f" % g["sto"]
	entry["psang"] = "%.3f" % fposmod(g["sun_pa"] + 180.0, 360.0)
	entry["psamv"] = "%.3f" % g["psamv"]
	entry["pl_ang"] = "%.4f" % pl_ang
	entry["true_anomaly"] = "%.4f" % fposmod(nu, 360.0)
	entry["sky_motion"] = "%.5f" % sky_motion
	entry["sky_motion_pa"] = "%.3f" % g["sky_mot_pa"]
	return entry


## Largest distance [days] between the epoch of the elements and the dates.
static func days_from_epoch(el: Dictionary, jd_list: PackedFloat64Array) -> float:
	var epoch: float = el["epoch"]
	if is_nan(epoch) or jd_list.is_empty():
		return 0.0
	return maxf(absf(jd_list[0] - epoch), absf(jd_list[jd_list.size() - 1] - epoch))
#endregion

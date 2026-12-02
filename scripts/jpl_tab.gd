extends CanvasLayer

const AETHER_THEME = preload("res://scripts/aether_theme.gd")

@onready var search_bar: LineEdit = $Control/SearchBar
@onready var start_date_ledit: LineEdit = $Control/StartDateLineEdit
@onready var end_date_ledit: LineEdit = $Control/EndDateLineEdit
@onready var scroll_container: ScrollContainer = $Control/EphemScroll
@onready var ephem_table: VBoxContainer = $Control/EphemScroll/EphemTable
@onready var des_options_popup: PopupMenu = $Control/DesignOptionsPopupMenu
@onready var loading_label: Label = $Control/LoadingLabel
var http_request: HTTPRequest
var http_request_name: HTTPRequest
## Request of the heliocentric state vectors (comet and Earth) to Horizons
var http_request_vec: HTTPRequest
var _last_command: String = ""
# true during the second search (orbit solutions of the chosen comet)
var _searching_solution := false
var _vec_queue: Array = [] ## queued jobs: [key in jpl_data, Horizons COMMAND, use UT]
var start_date: Date
var end_date: Date
var step_size: float = 24.0
var date_hints: Array[Label] = []
var observation_title: Label
var results_title: Label
var empty_results_label: Label
var empty_results_overlay: CenterContainer
var offline_checkbox: CheckBox ## offline mode: elements from res://data/AllCometEls.txt
var offline_popup: PopupMenu ## selection menu when several comets match the offline query
var manual_checkbox: CheckBox ## manual orbital elements, ephemeris computed by Astro
var mpc_update_btn: Button ## downloads the updated MPC catalog for the offline mode
var mpc_status_label: Label
var _mpc_http: HTTPRequest
var _offline_choices: Array = []
var _offline_fallback := false

func _filter_date_characters(_text: String, edit: LineEdit) -> void:
	var filtered := ""
	var caret := 0
	for i in range(edit.text.length()):
		var character := edit.text[i]
		if (character in "0123456789/") and filtered.length() < 10:
			filtered += character
			if i < edit.caret_column:
				caret += 1
	if filtered != edit.text:
		edit.text = filtered
		edit.caret_column = caret

func parse_input_date(value: String) -> Date:
	var matcher := RegEx.new()
	matcher.compile("^([0-9]{1,2})/([0-9]{1,2})/([0-9]{4})$")
	var result := matcher.search(value.strip_edges())
	if result == null:
		return null
	var day := result.get_string(1).to_int()
	var month := result.get_string(2).to_int()
	var year := result.get_string(3).to_int()
	if year < 1 or month < 1 or month > 12 or day < 1:
		return null
	var days := [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
	if year % 400 == 0 or (year % 4 == 0 and year % 100 != 0):
		days[1] = 29
	if day > days[month - 1]:
		return null
	return Date.new(day, month, year)

func _setup_date_inputs() -> void:
	for index in range(2):
		var edit: LineEdit = start_date_ledit if index == 0 else end_date_ledit
		var prefix := "Start" if index == 0 else "End"
		edit.editable = true
		edit.focus_mode = Control.FOCUS_ALL
		edit.text_changed.connect(_filter_date_characters.bind(edit))
		edit.placeholder_text = "dd/mm/yyyy"
		edit.tooltip_text = "Enter day/month/year, for example 29/02/2028, or use the calendar."
		edit.text_submitted.connect(func(_text: String): _commit_date_input(index))
		edit.focus_exited.connect(_commit_date_input.bind(index))
		var hint: Label = $Control.get_node(prefix + "DateHint")
		date_hints.append(hint)
	_validate_dates(false)
	# Step size in hours, also fractional (min 1 minute)
	$Control/StepSizeSanEdit.set("no_decimal", false)
	$Control/StepSizeSanEdit.set("lower_bound", 1.0 / 60.0)
	_setup_settings_titles()
	_layout_settings_screen()

func _setup_settings_titles() -> void:
	_setup_psamv_option()
	if observation_title != null:
		return
	observation_title = $Control/ObservationTitle
	results_title = $Control/ResultsTitle
	empty_results_overlay = $Control/EmptyResultsOverlay
	empty_results_label = $Control/EmptyResultsOverlay/EmptyResultsLabel
	empty_results_overlay.resized.connect(_layout_loading_label)
	call_deferred("_layout_loading_label")

func _layout_loading_label() -> void:
	if empty_results_overlay == null or loading_label == null:
		return
	Hud._place_control(loading_label, empty_results_overlay.get_rect())
	loading_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	loading_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER

func _setup_psamv_option() -> void:
	if $Control/TableSettings.has_node("cbPsAMV"):
		return
	var checkbox := CheckBox.new()
	checkbox.name = "cbPsAMV"
	checkbox.focus_mode = Control.FOCUS_NONE
	checkbox.button_pressed = true
	checkbox.tooltip_text = "Show the projected dust-tail direction returned by JPL Horizons."
	checkbox.toggled.connect(_on_cb_psamv_toggled)
	$Control/TableSettings.add_child(checkbox)
	var label := Label.new()
	label.name = "cbPsAMVLabel"
	label.text = "Dust-tail direction (PsAMV)"
	label.tooltip_text = "Position angle of the projected negative heliocentric velocity vector."
	label.mouse_filter = Control.MOUSE_FILTER_PASS
	$Control/TableSettings.add_child(label)

func _layout_settings_screen() -> void:
	if not Hud.automatic_layout:
		return
	if observation_title == null:
		return
	var viewport_size := get_viewport().get_visible_rect().size
	$Control.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var left_x := viewport_size.x * 0.024
	var left_width := viewport_size.x * 0.278
	var top := maxf(66.0, viewport_size.y * 0.064)
	var vertical_scale := clampf((viewport_size.y - 80.0) / 780.0, 0.78, 1.0)
	var gap := 18.0 * vertical_scale
	var search_height := 220.0 * vertical_scale
	var orbital_height := 220.0 * vertical_scale
	var table_height := 280.0 * vertical_scale
	var orbital_top := top + search_height + gap
	var table_top := orbital_top + orbital_height + gap

	Hud._place_control($Control/SearchDataPanel, Rect2(left_x, top, left_width, search_height))
	Hud._place_control($Control/OrbitalElemPanel, Rect2(left_x, orbital_top, left_width, orbital_height))
	Hud._place_control($Control/TableSettingsPanel, Rect2(left_x, table_top, left_width, table_height))
	Hud._place_control(observation_title, Rect2(left_x + 20, top + 10, left_width - 40, 28))

	var label_x := left_x + 22.0
	var label_width := left_width * 0.31
	var field_x := left_x + left_width * 0.42
	var right := left_x + left_width - 18.0
	var row_height := 34.0
	var first_row := top + 48.0
	var row_gap := (search_height - 70.0) / 4.0
	_layout_search_row($Control/CometSearchLabel, $Control/CometNameInfoBtn, first_row, label_x, label_width)
	Hud._place_control($Control/SearchBar, Rect2(field_x, first_row, right - field_x - 48, row_height))
	Hud._place_control($Control/SearchBtn, Rect2(right - 40, first_row, 40, row_height))
	for row in range(2):
		var y := first_row + row_gap * (row + 1)
		var label: Label = $Control/StartDateLabel if row == 0 else $Control/EndDateLabel
		var info: TextureButton = $Control/TimespanInfoBtn if row == 0 else null
		_layout_search_row(label, info, y, label_x, label_width)
		var edit: LineEdit = start_date_ledit if row == 0 else end_date_ledit
		var clear: Button = $Control/ClearStartDateBtn if row == 0 else $Control/ClearEndDateBtn
		var calendar: TextureButton = $Control/StartCalendarBtn if row == 0 else $Control/EndCalendarBtn
		Hud._place_control(edit, Rect2(field_x, y, right - field_x - 84, row_height))
		Hud._place_control(clear, Rect2(right - 76, y, 32, row_height))
		Hud._place_control(calendar, Rect2(right - 36, y + 1, 34, 32))
		if row < date_hints.size():
			Hud._place_control(date_hints[row], Rect2(field_x, y + row_height, right - field_x, 16))
	var step_y := first_row + row_gap * 3.0
	_layout_search_row($Control/StepSizeLabel, $Control/StepsizeInfoBtn, step_y, label_x, label_width)
	Hud._place_control($Control/StepSizeSanEdit, Rect2(right - 68, step_y, 68, row_height))
	$Control/HSeparator.hide()
	$Control/HSeparator2.hide()

	_layout_orbital_card(left_x, left_width, orbital_top, orbital_height)
	_layout_table_settings(left_x, left_width, table_top, table_height)

	var results_x := left_x + left_width + 32.0
	var results_width := viewport_size.x - results_x - 32.0
	var results_height := viewport_size.y - top - 26.0
	Hud._place_control($Control/JPLTablePanel, Rect2(results_x, top, results_width, results_height))
	Hud._place_control(results_title, Rect2(results_x + 22, top + 12, results_width - 44, 30))
	Hud._place_control($Control/EphemScroll, Rect2(results_x + 22, top + 50, results_width - 44, results_height - 116))
	$Control/EphemScroll.scale = Vector2.ONE
	Hud._place_control(empty_results_overlay, Rect2(results_x + 22, top + 50, results_width - 44, results_height - 116))
	empty_results_overlay.visible = ephem_table.get_child_count() == 0
	Hud._place_control($Control/ExportCSVBtn, Rect2(results_x + results_width - 208, top + results_height - 52, 186, 36))
	_layout_loading_label()
	$Control/LoadingLabel.scale = Vector2.ONE

func _layout_search_row(label: Label, info: TextureButton, y: float, x: float, width: float) -> void:
	Hud._place_control(label, Rect2(x, y + 5, width, 26))
	if info != null:
		Hud._place_control(info, Rect2(x + width - 24, y + 5, 22, 22))

func _layout_orbital_card(x: float, width: float, y: float, height: float) -> void:
	Hud._place_control($Control/OrbitalElemLabel, Rect2(x + 20, y + 10, width - 52, 26))
	Hud._place_control($Control/OrbitalInfoBtn, Rect2(x + width - 42, y + 10, 22, 22))
	$Control/OrbitalElemLabel.add_theme_font_size_override("font_size", 17)
	$Control/OrbitalElemLabel.add_theme_color_override("font_color", AETHER_THEME.ACCENT_BRIGHT)
	var labels := [$Control/ECLabel, $Control/QRLabel, $Control/TPLabel, $Control/OMLabel, $Control/WLabel, $Control/INLabel]
	var edits := [$Control/ECLineEdit, $Control/QRLineEdit, $Control/TPLineEdit, $Control/OMLineEdit, $Control/WLineEdit, $Control/INLineEdit]
	var column_width := (width - 62.0) / 2.0
	var row_step := (height - 44.0) / 3.0
	for index in range(6):
		var column := index % 2
		var row := index / 2
		var column_x := x + 20.0 + column * (column_width + 22.0)
		var row_y := y + 40.0 + row * row_step
		Hud._place_control(labels[index], Rect2(column_x, row_y, column_width, 20))
		labels[index].horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
		Hud._place_control(edits[index], Rect2(column_x, row_y + 20, column_width, 32))

func _layout_table_settings(x: float, width: float, y: float, height: float) -> void:
	Hud._place_control($Control/TableSettingsLabel, Rect2(x + 20, y + 10, width - 52, 26))
	Hud._place_control($Control/TableSettingsInfoBtn, Rect2(x + width - 42, y + 10, 22, 22))
	$Control/TableSettingsLabel.add_theme_font_size_override("font_size", 17)
	$Control/TableSettingsLabel.add_theme_color_override("font_color", AETHER_THEME.ACCENT_BRIGHT)
	Hud._place_control($Control/TableSettings, Rect2(x + 20, y + 42, width - 40, height - 52))
	var checkbox_names := ["cbRaDec", "cbDelta", "cbSngAng", "cbHeliocentric", "cbSTO", "cbPlAng", "cbTrueAnomaly", "cbPsAMV", "cbSkyMotion"]
	var label_names := ["cbRaDecLabel", "cbDeltaLabel", "cbSnAngLabel", "cbHeliocentricLabel", "cbSTOLabel", "cbPlAngLabel", "cbTrueAnomalyLabel", "cbPsAMVLabel", "cbSkyMotionLabel"]
	var row_height: float = ($Control/TableSettings.size.y - 4.0) / checkbox_names.size()
	for index in range(checkbox_names.size()):
		var checkbox: CheckBox = $Control/TableSettings.get_node(checkbox_names[index])
		var label: Label = $Control/TableSettings.get_node(label_names[index])
		checkbox.scale = Vector2.ONE
		label.scale = Vector2.ONE
		Hud._place_control(checkbox, Rect2(0, index * row_height, 24, 24))
		Hud._place_control(label, Rect2(32, index * row_height + 1, $Control/TableSettings.size.x - 32, 24))

func _commit_date_input(index: int) -> void:
	var edit: LineEdit = start_date_ledit if index == 0 else end_date_ledit
	var parsed := parse_input_date(edit.text)
	if parsed != null:
		edit.text = "%02d/%02d/%04d" % [parsed.day(), parsed.month(), parsed.year()]
		var picker = $Control.get_node("StartCalendarBtn" if index == 0 else "EndCalendarBtn")
		picker.selected_date = Date.new(parsed.day(), parsed.month(), parsed.year())
		picker.refresh_data()
	_validate_dates(false)

func _validate_dates(require_start: bool = true) -> bool:
	start_date = parse_input_date(start_date_ledit.text)
	end_date = parse_input_date(end_date_ledit.text)
	var errors: Array[String] = ["", ""]
	if start_date == null and (require_start or not start_date_ledit.text.strip_edges().is_empty()):
		errors[0] = "Enter a valid date: dd/mm/yyyy"
	if end_date == null and not end_date_ledit.text.strip_edges().is_empty():
		errors[1] = "Enter a valid date: dd/mm/yyyy"
	if start_date != null and end_date != null:
		var start_key := start_date.year() * 10000 + start_date.month() * 100 + start_date.day()
		var end_key := end_date.year() * 10000 + end_date.month() * 100 + end_date.day()
		if end_key < start_key:
			errors[1] = "End date must not precede start date"
	for index in range(date_hints.size()):
		var edit: LineEdit = start_date_ledit if index == 0 else end_date_ledit
		date_hints[index].text = errors[index]
		date_hints[index].add_theme_color_override("font_color", Color("e9827a"))
		if errors[index].is_empty():
			edit.remove_theme_stylebox_override("normal")
		else:
			var style := StyleBoxFlat.new()
			style.bg_color = Color("0b202d")
			style.border_color = Color("e9827a")
			style.set_border_width_all(2)
			style.set_corner_radius_all(4)
			edit.add_theme_stylebox_override("normal", style)
	return errors[0].is_empty() and errors[1].is_empty()
var alpha_p: float = 0.0
var delta_p: float = 0.0
# var target = "C/2013 R1"
var api_url := "https://ssd.jpl.nasa.gov/api/horizons.api"
var api_url_designation := "https://ssd.jpl.nasa.gov/api/horizons_support.api"

# url encode semicolon
const SC := "%3B"

# var quantities := "1,19,20,23"
var quantities := "1,16,19,20,24,27,28,41,47"

# options
var options := {
	"RA_DEC": true,
	"Delta": true,
	"SngAng": true,
	"Heliocentric": true,
	"STO": true,
	"PlAngle": true,
	"TrueAnomaly": true,
	"PsAMV": true,
	"SkyMotion": true
}

# Regex Related
var regex_params: Array[String] = [
		"(\\d{4}-\\w{3}-\\d{2})", # Matches the date, e.g., 1998-Jan-01
		"(\\d{2}:\\d{2}(?::\\d{2}(?:\\.\\d{3})?)?)", # Matches the time, e.g., 10:00 or 10:00:00.000
		"([+-]?\\d+\\.\\d+)", # Matches right ascension, e.g., 314.921234
		"([+-]?\\d+\\.\\d+)", # Matches declination, e.g., -18.556789

		# "([+-]?\\d{2}\\s\\d{2}\\s\\d{2}\\.\\d{2})", # Matches right ascension, e.g., 20 55 41.20
		# "([-+]?\\d{2}\\s\\d{2}\\s\\d{2}\\.\\d)", # Matches declination, e.g., -18 33 23.0
		"([+-]?\\d+\\.\\d+)", # Sun PA (single float value)
		"([+-]?\\d+\\.\\d+)", # SN.dist (single float value) --- IGNORE ---
		"([+-]?\\d+\\.\\d+)", # Sun Distance R (single float value)
		"([+-]?\\d+\\.\\d+)", # r.dot (single float value) --- IGNORE ---
		"([+-]?\\d+\\.\\d+)", # Delta (single float value)
		"([+-]?\\d+\\.\\d+)", # deldot (single float value) --- IGNORE ---
		"([+-]?\\d+\\.\\d+)", # STO (single float value)
		"([+-]?\\d+\\.\\d+)", # PsAng: projected extended Sun-to-target radius PA
		"([+-]?\\d+\\.\\d+)", # PsAMV: projected negative heliocentric velocity PA
		"([+-]?\\d+\\.\\d+)", # PlAngle (single float value)
		"([+-]?\\d+\\.\\d+)", # True anomaly (single float value)
		"([+-]?\\d+\\.\\d+)", # Sky motion (single float value) --- IGNORE ---
		"([+-]?\\d+\\.\\d+)", # Sky motion PA (single float value)
	]

var number_params := regex_params.size()
var full_pattern := "\\s+".join(PackedStringArray(regex_params))
var jpl_regex := RegEx.new()
var compiled := jpl_regex.compile(full_pattern)

var om_w_in_regex: RegEx = RegEx.new()
# Pattern to match " OM= 124.567, W= 123.456, IN= 78.910"
var om_w_in_compiled := om_w_in_regex.compile("\\s*OM=\\s*([-+]?\\d*\\.\\d+)\\s*W=\\s*([-+]?\\d*\\.\\d+)\\s*IN=\\s*([-+]?\\d*\\.\\d+)")

var ec_qr_tp_regex: RegEx = RegEx.new()
var ec_qr_tp_compiled := ec_qr_tp_regex.compile("\\s*EC=\\s*([-+]?\\d*\\.\\d+)\\s*QR=\\s*([-+]?\\d*\\.\\d+)\\s*TP=\\s*([-+]?\\d*\\.\\d+)")

func _ready() -> void:
	call_deferred("_setup_date_inputs")
	call_deferred("_setup_offline_option")
	get_viewport().size_changed.connect(func(): call_deferred("_layout_settings_screen"))
	http_request = HTTPRequest.new()
	add_child(http_request)
	http_request.request_completed.connect(self._http_request_completed)

	http_request_name = HTTPRequest.new()
	add_child(http_request_name)
	http_request_name.request_completed.connect(self._http_request_name_completed)

	http_request_vec = HTTPRequest.new()
	add_child(http_request_vec)
	http_request_vec.request_completed.connect(self._http_request_vec_completed)
	
## 1.Send search request to get designation ID
func _on_search_btn_pressed() -> void:
	if not _validate_dates():
		return
	var query := search_bar.text
	if query == "":
		Util.create_popup("Error", "Please enter a valid target name or designation.")
		return
	if start_date == null:
		Util.create_popup("Error", "Please select a valid start date.")
		return
	if step_size <= 0:
		Util.create_popup("Error", "Please select a valid step size (greater than 0).")
		return

	Astro.target_name = query
	if manual_checkbox != null and manual_checkbox.button_pressed:
		load_manual_ephemeris(query)
		return
	if offline_checkbox != null and offline_checkbox.button_pressed:
		load_offline_ephemeris(query, false)
		return
	get_designation_id(query)
	

## 2.API Call to retrieve designation ID from name
func get_designation_id(comet_name: String) -> void:
	_show_loading_label(true)
	var url_request := "%s?sstr=%s&time-span=1&www=1" % [api_url_designation, comet_name.uri_encode()]
	var tls_options := TLSOptions.client()
	http_request_name.set_tls_options(tls_options)
	var error := http_request_name.request(url_request)
	var error_msg: String = ""
	match error:
		OK:
			error_msg = "HTTP request sent successfully."
		ERR_UNCONFIGURED:
			_show_loading_label(false)
			error_msg = "HTTPRequest node is not configured."
		ERR_BUSY:
			_show_loading_label(false)
			error_msg = "HTTPRequest node is busy with another request."
		ERR_INVALID_PARAMETER:
			_show_loading_label(false)
			error_msg = "Invalid parameter provided to HTTPRequest."
		ERR_CANT_CONNECT:
			_show_loading_label(false)
			error_msg = "Cannot connect to the server."
		_:
			_show_loading_label(false)
			error_msg = "Default error message."
	print("HTTP Request Status: ", error_msg)

## 3.Handle designation ID response
func _http_request_name_completed(_result: int, _response_code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	_show_loading_label(false)
	var searching_solution := _searching_solution
	_searching_solution = false
	if _result != HTTPRequest.RESULT_SUCCESS:
		# Horizons not reachable (no connection): offline mode
		load_offline_ephemeris(Astro.target_name, true)
		return
	var json_parser := JSON.new()
	var body_string := body.get_string_from_utf8()
	json_parser.parse(body_string)
	# print(json_parser.data)
	if _response_code != 200 and _response_code != 300:
		print("Error, response code: ", _response_code)
		Util.create_popup("Error", "Errore in chiamata.\n")
		return
	if json_parser.data.has("error"):
		Util.create_popup("Error", "Failed to retrieve designation ID:\n%s" % json_parser.data.error)
		return
	if json_parser.data.count == 0:
		Util.create_popup("Error", "No designation ID found for the given name.")
		return
	# if count is 1, then there's no need to retrieve the designatn id
	if json_parser.data.count == 1:
		# one object (e.g. the second search of a comet with one orbit solution)
		request_ephemeris(_designation_command(json_parser.data.data))
		return
	# else, show a popup to select the comet or its orbit solution
	var raw_list: Array = json_parser.data.list
	# entries with "orbit_id": orbit solutions -> "Select an orbit"
	var solutions: Array[Dictionary] = []
	for raw_item: Dictionary in raw_list:
		if str(raw_item.get("orbit_id", "")) != "":
			solutions.append(raw_item)
	if not solutions.is_empty():
		_show_orbit_popup(solutions)
		return
	# Comets only (asteroids left out)
	var comets: Array[Dictionary] = []
	for raw_item: Dictionary in raw_list:
		if _is_comet_name(str(raw_item.get("name", ""))):
			comets.append(raw_item)
	if comets.is_empty():
		Util.create_popup("Error", "No comet found for the given name (only asteroids or other bodies).")
		return
	if searching_solution:
		# Second search: records of the chosen comet
		if comets.size() == 1:
			request_ephemeris(_designation_command(comets[0]))
		else:
			_show_orbit_popup(comets)
		return
	if comets.size() == 1:
		# one comet: search its designation to list its orbit solutions
		_search_solutions(comets[0])
		return
	des_options_popup.clear()
	# header id after the option ids (0..n-1), so that every id is unique
	des_options_popup.add_item("Select a comet", comets.size())
	des_options_popup.set_item_disabled(0, true)
	des_options_popup.add_separator()
	for i in range(comets.size()):
		des_options_popup.add_item("%s " % str(comets[i].get("name", "")), i)
		# metadata (stored by item index: header and separator come first) = list entry
		des_options_popup.set_item_metadata(des_options_popup.get_item_index(i), {"comet": comets[i]})
	des_options_popup.popup_centered()


## Menu of the orbit solutions of one comet.
func _show_orbit_popup(options: Array[Dictionary]) -> void:
	des_options_popup.clear()
	des_options_popup.add_item("Select an orbit", options.size())
	des_options_popup.set_item_disabled(0, true)
	des_options_popup.add_separator()
	for i in range(options.size()):
		var option := options[i]
		var label := str(option.get("name", ""))
		if str(option.get("orbit_id", "")) != "" and not label.contains(str(option["orbit_id"])):
			label += "  (solution " + str(option["orbit_id"]) + ")"
		des_options_popup.add_item(label + " ", i)
		des_options_popup.set_item_metadata(des_options_popup.get_item_index(i), {"command": _designation_command(option)})
	des_options_popup.popup_centered()


## Second search: orbit solutions of the chosen comet.
func _search_solutions(comet: Dictionary) -> void:
	var designation := str(comet.get("pdes", comet.get("id", comet.get("name", ""))))
	_searching_solution = true
	get_designation_id(designation)


## 3B.Handle designation selection from popup
func _on_design_options_popup_menu_id_pressed(id: int) -> void:
	var metadata: Variant = des_options_popup.get_item_metadata(des_options_popup.get_item_index(id))
	if not (metadata is Dictionary):
		return
	if metadata.has("comet"):
		_search_solutions(metadata["comet"])
	else:
		request_ephemeris(str(metadata["command"]))


## True for a comet designation (1P/, C/, P/, D/, X/, I/, A/).
func _is_comet_name(name_text: String) -> bool:
	var comet_regex := RegEx.create_from_string("^\\s*(\\d+[PDI]|[PCDXIA])(-[A-Z]+)?/")
	return comet_regex.search(name_text) != null


## Horizons command for a list entry (SOLN= if orbit_id, otherwise CAP<year).
func _designation_command(option: Dictionary) -> String:
	var des_id := str(option.get("id", option.get("pdes", option.get("spkid", ""))))
	if des_id == "":
		push_warning("Designation list entry without id: " + str(option))
	var command_parameter := "DES=" + des_id + SC + "NOFRAG" + SC
	if str(option.get("orbit_id", "")) != "":
		command_parameter += "SOLN=" + str(option["orbit_id"]) + SC
	else:
		# Last apparition before the year after the end date
		var last_date: Date = end_date if end_date != null else start_date
		command_parameter += "CAP<" + str(last_date.year() + 1) + SC
	return command_parameter

## 4.Send ephemeris request. Command must be in the form of DES=designation_id;NOFRAG;SOLN=orbit_id; or DES=designation_id;
func request_ephemeris(command_parameter: String) -> void:
	_show_loading_label(true)
	_last_command = command_parameter
	_vec_queue.clear()
	http_request_vec.cancel_request()
	var params := {
			"format": "json",
			"COMMAND": "'%s'" % [command_parameter],
			"OBJ_DATA": "NO",
			"MAKE_EPHEM": "YES",
			"EPHEM_TYPE": "OBSERVER",
			"CENTER": "'500@399'", # Geocentric (Observatory at the center of Earth)
			
			"STEP_SIZE": _horizons_step_size(),
			"ANG_FORMAT": "DEG",
			"QUANTITIES": "'%s'" % quantities
		}
	if end_date == null or end_date.date("YYYY-MM-DD") == start_date.date("YYYY-MM-DD"):
		params["TLIST"] = "'%s 00:00'" % start_date.date("YYYY-MM-DD")
	else:
		params["START_TIME"] = "'%s 00:00'" % start_date.date("YYYY-MM-DD")
		params["STOP_TIME"] = "'%s 00:00'" % end_date.date("YYYY-MM-DD")
		# Construct the query string from the parameters
	var query_string := ""
	for key: String in params.keys():
		if query_string != "":
			query_string += "&"
		query_string += "%s=%s" % [key, params[key]]
	var url := "{api_url}?{query_string}".format({"api_url": api_url, "query_string": query_string})
	# Encode spaces (otherwise HTTP 400)
	url = url.replace(" ", "%20").replace("<", "%3C")
	# make a post instead of get
	#

	# print("API URL:")
	print("Request URL: ", url)
	var tls_options := TLSOptions.client()
	http_request.set_tls_options(tls_options)
	var error := http_request.request(url)
	var error_msg: String = ""
	match error:
		OK:
			error_msg = "HTTP request sent successfully."
		ERR_UNCONFIGURED:
			_show_loading_label(false)
			error_msg = "HTTPRequest node is not configured."
		ERR_BUSY:
			_show_loading_label(false)
			error_msg = "HTTPRequest node is busy with another request."
		ERR_INVALID_PARAMETER:
			_show_loading_label(false)
			error_msg = "Invalid parameter provided to HTTPRequest."
		ERR_CANT_CONNECT:
			_show_loading_label(false)
			error_msg = "Cannot connect to the server."
		_:
			_show_loading_label(false)
			error_msg = "Default error message."
	print("HTTP Request Status: ", error_msg)
	# Util.create_popup("Request Status", error_msg)
	if error != OK:
		push_error("An error occurred in the HTTP request.")

## 5.Handle ephemeris response
func _http_request_completed(result: int, _response_code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	_show_loading_label(false)
	if result != HTTPRequest.RESULT_SUCCESS:
		# connection lost during the request: offline mode
		load_offline_ephemeris(Astro.target_name, true)
		return
	var json_parser := JSON.new()
	var body_string := body.get_string_from_utf8()
	json_parser.parse(body_string)
	# print("JSON\n")
	# print(body_string)
	# Util.create_popup("Data Loaded", body_string)
	# No JSON data: message instead of an error
	if not (json_parser.data is Dictionary) or (_response_code != 200 and not json_parser.data.has("error")):
		push_error("Horizons answered HTTP %d without ephemeris data." % _response_code)
		Util.create_popup("Error", "Horizons did not return ephemeris data (HTTP %d).\nPlease check the target name and the dates, or try again later." % _response_code)
		return
	if _response_code != 200 or json_parser.data.has("error"):
		push_error("Error: %s" % json_parser.data.error)
		Util.create_popup("Error", "Failed to retrieve ephemeris data:\n%s" % json_parser.data.error)
		return

	var data: Variant = json_parser.data
	var eph_tmp := parse_ephemeris(data.result)
	if eph_tmp == "":
		push_error("Failed to parse ephemeris data.")
		# Horizons' own text (e.g. a list of matching objects) helps to understand why
		var horizons_text := str(data.result).strip_edges()
		print("Horizons answer without ephemeris:\n", horizons_text)
		Util.create_popup("Error", "Failed to parse ephemeris data. One or more fields may be wrong.\n\nHorizons answered:\n" + horizons_text.right(600))
		return
	json_parser.parse(eph_tmp)
	#print("Json:\n")
	#print(json_parser.data)
	var ephemeris_data: Variant = json_parser.data

	$Control/ECLineEdit.text = str(ephemeris_data.ec)
	$Control/QRLineEdit.text = str(ephemeris_data.qr)
	$Control/TPLineEdit.text = str(ephemeris_data.tp)
	$Control/OMLineEdit.text = str(ephemeris_data.om)
	$Control/WLineEdit.text = str(ephemeris_data.w)
	$Control/INLineEdit.text = str(ephemeris_data.inc)
	clear_container()
	populate_container(ephemeris_data.data)
	_request_state_vectors()


#region State vectors (Astro)
## 6. Asks Horizons for the state vectors of comet and Earth (Kepler if it fails).
func _request_state_vectors() -> void:
	if _last_command == "" or Util.jpl_data == null or Util.jpl_data.size() == 0:
		return
	# third field: true = UT epochs, false = TDB corrected with Delta-T
	_vec_queue = [["comet_state", _last_command, true], ["earth_state", "399", true]]
	_request_next_state_vectors()

func _request_next_state_vectors() -> void:
	if _vec_queue.is_empty():
		_on_state_vectors_ready()
		return
	var job: Array = _vec_queue[0]
	var params := {
		"format": "json",
		"COMMAND": "'%s'" % job[1],
		"OBJ_DATA": "NO",
		"MAKE_EPHEM": "YES",
		"EPHEM_TYPE": "VECTORS",
		"CENTER": "'500@10'", # Sun centre
		"REF_PLANE": "ECLIPTIC",
		"REF_SYSTEM": "ICRF",
		"OUT_UNITS": "AU-D",
		"VEC_TABLE": "2", # position and velocity
		"VEC_CORR": "NONE", # geometric states: Astro applies the light-time correction
		"VEC_LABELS": "NO",
		"CSV_FORMAT": "YES",
	}
	# UT on the start date only (Horizons accepts it only there)
	var start_str := start_date.date("YYYY-MM-DD")
	var ut := " UT" if bool(job[2]) else ""
	params["START_TIME"] = "'%s 00:00%s'" % [start_str, ut]
	if end_date == null or end_date.date("YYYY-MM-DD") == start_str:
		params["STOP_TIME"] = "'%s 00:01'" % start_str
		params["STEP_SIZE"] = "'1'"
	else:
		params["STOP_TIME"] = "'%s 00:00'" % end_date.date("YYYY-MM-DD")
		params["STEP_SIZE"] = _horizons_step_size()
	var query_string := ""
	for key: String in params.keys():
		if query_string != "":
			query_string += "&"
		query_string += "%s=%s" % [key, params[key]]
	var url := ("%s?%s" % [api_url, query_string]).replace(" ", "%20").replace("<", "%3C")
	http_request_vec.set_tls_options(TLSOptions.client())
	var error := http_request_vec.request(url)
	if error != OK:
		push_warning("State vectors: request not sent (error %d). Using Keplerian propagation." % error)
		_vec_queue.clear()
		_on_state_vectors_ready()

func _http_request_vec_completed(_result: int, response_code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	if _vec_queue.is_empty():
		return # answer to a previous search, ignored
	var job: Array = _vec_queue.pop_front()
	var json := JSON.new()
	var parsed: bool = json.parse(body.get_string_from_utf8()) == OK and json.data is Dictionary
	var result_text: String = str(json.data.get("result", "")) if parsed else ""
	var rows: Array = Astro.parse_vectors_csv(result_text) if parsed else []
	if response_code != 200 or not parsed or json.data.has("error") or rows.size() < Util.jpl_data.size():
		var reason: String = str(json.data.get("error", "")) if parsed else "non-JSON answer"
		if reason == "":
			reason = "%d rows instead of %d" % [rows.size(), Util.jpl_data.size()]
		if bool(job[2]):
			# retry without the UT suffix (TDB epochs), corrected with Delta-T
			push_warning("State vectors (%s): HTTP %d - %s. Retrying with TDB epochs." % [job[0], response_code, reason])
			_vec_queue.push_front([job[0], job[1], false])
			_request_next_state_vectors()
		else:
			push_warning("State vectors (%s) not available (%s): using Keplerian propagation." % [job[0], reason])
			_vec_queue.clear()
			_on_state_vectors_ready()
		return
	for i in range(Util.jpl_data.size()):
		var state: Array = rows[i]
		if not bool(job[2]):
			var jd := Astro.date_to_jd(str(Util.jpl_data[i]["date"]), str(Util.jpl_data[i]["time"]))
			state = Astro.shift_state_tdb_to_ut(state, jd)
		Util.jpl_data[i][job[0]] = state
	_request_next_state_vectors()

## Vectors ready (or missing): notifies the "state_vectors_listener" group.
func _on_state_vectors_ready() -> void:
	Astro.validate_against_jpl()
	get_tree().call_group("state_vectors_listener", "on_state_vectors_ready")
#endregion

#region Offline mode (OfflineCatalog)
func _setup_offline_option() -> void:
	if offline_checkbox != null:
		return
	offline_checkbox = CheckBox.new()
	offline_checkbox.name = "OfflineCheckBox"
	offline_checkbox.text = "Offline"
	offline_checkbox.focus_mode = Control.FOCUS_NONE
	offline_checkbox.tooltip_text = "Compute the ephemeris without internet, from the MPC orbital elements in\nres://data/AllCometEls.txt (two-body orbit: accurate near the epoch of the elements).\nUsed automatically when JPL Horizons cannot be reached."
	$Control.add_child(offline_checkbox)
	# same look as the Horizons designation menu, without its signal connections
	offline_popup = des_options_popup.duplicate(DUPLICATE_GROUPS | DUPLICATE_SCRIPTS) as PopupMenu
	offline_popup.name = "OfflineOptionsPopupMenu"
	offline_popup.id_pressed.connect(_on_offline_popup_id_pressed)
	$Control.add_child(offline_popup)
	manual_checkbox = CheckBox.new()
	manual_checkbox.name = "ManualElementsCheckBox"
	manual_checkbox.text = "Manual orbital elements"
	manual_checkbox.focus_mode = Control.FOCUS_NONE
	manual_checkbox.tooltip_text = "Type the orbital elements in the Orbital Elements panel (e.g. an older orbit,\na new or a virtual comet): the search computes the ephemeris from them,\nwithout JPL Horizons. TP can be a Julian day (TT) or a date YYYY-MM-DD.ddd."
	manual_checkbox.toggled.connect(_on_manual_checkbox_toggled)
	$Control.add_child(manual_checkbox)
	mpc_update_btn = Button.new()
	mpc_update_btn.name = "MPCUpdateBtn"
	mpc_update_btn.text = "Update MPC catalog"
	mpc_update_btn.focus_mode = Control.FOCUS_NONE
	mpc_update_btn.tooltip_text = "Downloads the latest comet orbital elements from the Minor Planet Center\n(%s)\nand keeps them on this computer for the offline mode." % OfflineCatalog.MPC_URL
	mpc_update_btn.pressed.connect(_on_mpc_update_pressed)
	$Control.add_child(mpc_update_btn)
	mpc_status_label = Label.new()
	mpc_status_label.name = "MPCStatusLabel"
	mpc_status_label.add_theme_font_size_override("font_size", 13)
	mpc_status_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	mpc_status_label.text = "Catalog: " + OfflineCatalog.current_description()
	$Control.add_child(mpc_status_label)
	_mpc_http = HTTPRequest.new()
	_mpc_http.timeout = 120.0
	_mpc_http.request_completed.connect(_on_mpc_download_completed)
	add_child(_mpc_http)
	get_viewport().size_changed.connect(func() -> void: call_deferred("_place_offline_option"))
	call_deferred("_place_offline_option")


## Puts the Offline checkbox below the Table Settings panel (free space).
func _place_offline_option() -> void:
	if offline_checkbox == null:
		return
	var panel: Control = $Control/TableSettingsPanel
	offline_checkbox.position = Vector2(panel.position.x + 16.0, panel.position.y + panel.size.y + 12.0)
	offline_checkbox.size = Vector2(panel.size.x - 32.0, 32.0)
	if manual_checkbox != null:
		manual_checkbox.position = offline_checkbox.position + Vector2(0.0, 34.0)
		manual_checkbox.size = offline_checkbox.size
	if mpc_update_btn != null:
		mpc_update_btn.position = offline_checkbox.position + Vector2(0.0, 72.0)
		mpc_update_btn.size = Vector2(170.0, 30.0)
		mpc_status_label.position = mpc_update_btn.position + Vector2(180.0, 0.0)
		mpc_status_label.size = Vector2(maxf(offline_checkbox.size.x - 180.0, 80.0), 30.0)


## Ephemeris from the offline catalog (fallback = Horizons not reachable).
func load_offline_ephemeris(query: String, fallback: bool) -> void:
	var found := OfflineCatalog.find(query)
	if found.has("error"):
		var prefix := "JPL Horizons cannot be reached and the offline search failed:\n" if fallback else ""
		Util.create_popup("Error", prefix + str(found["error"]))
		return
	if found.has("choices"):
		_show_offline_choices(found["choices"], fallback)
		return
	_load_offline_entry(found, fallback)


## Several comets match the query: lets the user pick one from a menu.
func _show_offline_choices(choices: Array, fallback: bool) -> void:
	_offline_choices = choices
	_offline_fallback = fallback
	offline_popup.clear()
	offline_popup.add_item("Select a comet", choices.size())
	offline_popup.set_item_disabled(0, true)
	offline_popup.add_separator()
	for i in range(choices.size()):
		offline_popup.add_item(str(choices[i]["name"]), i)
	offline_popup.popup_centered()


func _on_offline_popup_id_pressed(id: int) -> void:
	if id < 0 or id >= _offline_choices.size():
		return
	Astro.target_name = str(_offline_choices[id]["designation"])
	search_bar.text = str(_offline_choices[id]["name"])
	_load_offline_entry(_offline_choices[id], _offline_fallback)


func _load_offline_entry(el: Dictionary, fallback: bool, source := "Offline ephemeris") -> void:
	var jd_list := _offline_dates()
	if jd_list.is_empty():
		Util.create_popup("Error", "Please select a valid date range.")
		return
	# stop any pending Horizons request, so it cannot overwrite the offline data
	_last_command = ""
	_vec_queue.clear()
	http_request_vec.cancel_request()
	Util.ec = el["e"]
	Util.qr = el["q"]
	Util.tp = el["tp"]
	Util.om = el["om"]
	Util.w = el["w"]
	Util.incl = el["incl"]
	$Control/ECLineEdit.text = str(el["e"])
	$Control/QRLineEdit.text = str(el["q"])
	$Control/TPLineEdit.text = "%.6f" % el["tp"]
	$Control/OMLineEdit.text = str(el["om"])
	$Control/WLineEdit.text = str(el["w"])
	$Control/INLineEdit.text = str(el["incl"])
	clear_container()
	populate_container(OfflineCatalog.build_ephemeris(el, jd_list))
	var years := OfflineCatalog.days_from_epoch(el, jd_list) / 365.25
	print("%s: %s, %d rows, elements epoch %s (%.1f years from the dates)" % [source, el["name"], jd_list.size(), el["epoch_text"], years])
	var message := ""
	if fallback:
		message += "JPL Horizons cannot be reached: offline ephemeris computed from the MPC elements.\n\n"
	if years * 365.25 > OfflineCatalog.EPOCH_WARNING_DAYS:
		message += "%s\nThe orbital elements refer to %s, %.1f years from the selected dates.\nThe offline orbit ignores planetary perturbations, so far from the epoch\nthe position can be wrong (up to tenths of AU for periodic comets).\nUse JPL Horizons for accurate results." % [el["name"], el["epoch_text"], years]
	if message != "":
		Util.create_popup("Offline mode", message)
	# the rows already hold the state vectors
	get_tree().call_group("state_vectors_listener", "on_state_vectors_ready")


## MPC catalog download: replaces the copy only if valid.
const MPC_DOWNLOAD_TMP := "user://AllCometEls.download"

func _on_mpc_update_pressed() -> void:
	mpc_update_btn.disabled = true
	mpc_status_label.text = "Downloading..."
	_mpc_http.download_file = MPC_DOWNLOAD_TMP
	var error := _mpc_http.request(OfflineCatalog.MPC_URL)
	if error != OK:
		_mpc_update_failed("the request could not be sent (error %d)." % error)


func _on_mpc_download_completed(result: int, response_code: int, _headers: PackedStringArray, _body: PackedByteArray) -> void:
	if result != HTTPRequest.RESULT_SUCCESS or response_code != 200:
		_mpc_update_failed("no connection or server error (result %d, HTTP %d)." % [result, response_code])
		return
	var entries := OfflineCatalog.parse_file(MPC_DOWNLOAD_TMP)
	if entries.size() < 100:
		_mpc_update_failed("the downloaded file is not a valid MPC catalog.")
		return
	var dir := DirAccess.open("user://")
	if dir.file_exists(OfflineCatalog.DOWNLOADED_PATH.get_file()):
		dir.remove(OfflineCatalog.DOWNLOADED_PATH.get_file())
	if dir.rename(MPC_DOWNLOAD_TMP.get_file(), OfflineCatalog.DOWNLOADED_PATH.get_file()) != OK:
		_mpc_update_failed("the file could not be saved.")
		return
	OfflineCatalog.reload()
	mpc_update_btn.disabled = false
	mpc_status_label.text = "Catalog: " + OfflineCatalog.current_description()
	print("MPC catalog updated: %d comets, saved in %s" % [entries.size(), ProjectSettings.globalize_path(OfflineCatalog.DOWNLOADED_PATH)])
	Util.create_popup("MPC catalog", "Catalog updated: %d comets.\nIt is used by the offline mode, also without internet." % entries.size())


func _mpc_update_failed(reason: String) -> void:
	if FileAccess.file_exists(MPC_DOWNLOAD_TMP):
		DirAccess.remove_absolute(MPC_DOWNLOAD_TMP)
	mpc_update_btn.disabled = false
	mpc_status_label.text = "Catalog: " + OfflineCatalog.current_description()
	Util.create_popup("MPC catalog", "Update failed: %s\nThe previous catalog (%s) is still used." % [reason, OfflineCatalog.current_description()])


## Orbital Elements editable only with manual elements.
func _on_manual_checkbox_toggled(pressed: bool) -> void:
	for edit: LineEdit in [$Control/ECLineEdit, $Control/QRLineEdit, $Control/TPLineEdit,
			$Control/OMLineEdit, $Control/WLineEdit, $Control/INLineEdit]:
		edit.editable = pressed
		edit.focus_mode = Control.FOCUS_ALL if pressed else Control.FOCUS_NONE


## Ephemeris from the orbital elements typed in the Orbital Elements panel.
func load_manual_ephemeris(query: String) -> void:
	var values := {}
	var errors := PackedStringArray()
	for field: Array in [["e", $Control/ECLineEdit, "EC (e)"], ["q", $Control/QRLineEdit, "QR (AU)"],
			["om", $Control/OMLineEdit, "OM (deg)"], ["w", $Control/WLineEdit, "W (deg)"],
			["incl", $Control/INLineEdit, "IN (deg)"]]:
		var text := (field[1] as LineEdit).text.strip_edges()
		if text.is_valid_float():
			values[field[0]] = float(text)
		else:
			errors.append("%s is not a number" % field[2])
	var tp := _parse_perihelion_time($Control/TPLineEdit.text.strip_edges())
	if is_nan(tp):
		errors.append("TP must be a Julian day or a date YYYY-MM-DD.ddd")
	if errors.is_empty():
		if values["e"] < 0.0:
			errors.append("EC must be >= 0")
		if values["q"] <= 0.0:
			errors.append("QR must be > 0")
		if values["incl"] < 0.0 or values["incl"] > 180.0:
			errors.append("IN must be between 0 and 180 deg")
	if not errors.is_empty():
		Util.create_popup("Error", "Manual orbital elements:\n" + "\n".join(errors))
		return
	var el := {
		"name": query, "designation": query,
		"e": values["e"], "q": values["q"], "tp": tp,
		"om": values["om"], "w": values["w"], "incl": values["incl"],
		"epoch": NAN, "epoch_str": "", "epoch_text": "manual",
	}
	_load_offline_entry(el, false, "Manual elements")


## Perihelion time: JD (TT) or YYYY-MM-DD.ddd; NAN if not valid.
func _parse_perihelion_time(text: String) -> float:
	if text.is_valid_float():
		return float(text)
	var parts := text.split("-")
	if parts.size() == 3 and parts[0].is_valid_int() and parts[1].is_valid_int() and parts[2].is_valid_float():
		return Astro.calendar_to_jd(int(parts[0]), int(parts[1]), float(parts[2]))
	return NAN


## Dates of the search panel as Julian days (UT, 00:00 + step size), like Horizons.
func _offline_dates() -> PackedFloat64Array:
	var jd_list := PackedFloat64Array()
	if start_date == null:
		return jd_list
	var jd0 := Astro.calendar_to_jd(start_date.year(), start_date.month(), start_date.day())
	var jd1 := jd0
	if end_date != null:
		jd1 = Astro.calendar_to_jd(end_date.year(), end_date.month(), end_date.day())
	var step := maxf(step_size, 1.0 / 60.0) / 24.0 # same step as Horizons (hours -> days)
	var n := mini(int(floor((jd1 - jd0) / step + 1e-6)) + 1, 20000)
	for i in range(n):
		jd_list.append(jd0 + i * step)
	return jd_list
#endregion

func parse_ephemeris(data: String) -> String:
	var data_start_marker := "$$SOE"
	var data_end_marker := "$$EOE"
	var start_index := data.find(data_start_marker)
	var end_index := data.find(data_end_marker)

	if start_index == -1:
		push_error("Data start marker not found.")
		return ""
	if end_index == -1:
		push_error("Data end marker not found.")
		return ""

	var ec_index := data.find(" EC=")
	if ec_index == -1:
		push_error("EC line not found.")
		return ""
	var ec_end_index := data.find("\n", ec_index)
	var ec_line := data.substr(ec_index, ec_end_index - ec_index).strip_edges()
	var ec_result := ec_qr_tp_regex.search(ec_line)
	if ec_result == null:
		push_error("No matches found in the EC/QR/TP line: %s" % ec_line)
		return ""
	var ec := ec_result.get_string(1)
	var qr := ec_result.get_string(2)
	var tp := ec_result.get_string(3)

	# from the body, extract the line containing OM=.. , W=.. , IN=...
	# and extract the object name from it
	var om_index := data.find(" OM=")
	if om_index == -1:
		push_error("OM/W/IN line not found.")
		return ""

	var om_end_index := data.find("\n", om_index)
	var om_line := data.substr(om_index, om_end_index - om_index).strip_edges()
	var om_result := om_w_in_regex.search(om_line)
	if om_result == null:
		push_error("No matches found in the OM/W/IN line: %s" % om_line)
		return ""
	var om := om_result.get_string(1)
	var w := om_result.get_string(2)
	var inc := om_result.get_string(3)
	# print("OM: %s, W: %s, IN: %s" % [om, w, inc])
	# set the object name in the search bar
	# extracting only the ephemeris body (which is enclosed between the start and end markers)
	var eph_body := data.substr((start_index + data_start_marker.length()), (end_index - start_index - data_start_marker.length()))
	eph_body = eph_body.replace("/L", "")
	var _eph_lines := eph_body.split("\n")

	# from packedstringarray to array[string]
	var eph_lines: Array[String] = []
	for line in _eph_lines:
		if line.strip_edges() != "":
			eph_lines.append(line.strip_edges())


	Util.ec = float(ec)
	Util.qr = float(qr)
	Util.tp = float(tp)
	Util.om = float(om)
	Util.w = float(w)
	Util.incl = float(inc)

	# extracting each column, line by line, using regex
	var rows: Array = []
	for index in range(len(eph_lines)):
		var line := eph_lines[index]
		# print(line)
		var result := jpl_regex.search(line)
		if result == null:
			push_error("No matches found in the ephemeris data line: %s" % line)
			continue
		var entry := {}
		# for i in range(1, result.get_group_count() + 1):
		entry = {
			"date": result.get_string(1),
			"time": result.get_string(2),
		"right_ascension": result.get_string(3),
		"declination": result.get_string(4),
		"sun_pa": result.get_string(5),
		"sun_pa_dist": result.get_string(6),
		"sun_distance_r": result.get_string(7),
		"sun_r_dot": result.get_string(8),
		"delta": result.get_string(9),
		"delta_dot": result.get_string(10),
		"sto": result.get_string(11),
		"psang": result.get_string(12),
		"psamv": result.get_string(13),
		"pl_ang": result.get_string(14),
		"true_anomaly": result.get_string(15),
		"sky_motion": result.get_string(16),
		"sky_motion_pa": result.get_string(17)
		}
		rows.append(entry)
	# built as a Dictionary: a line skipped above cannot leave an invalid JSON
	return JSON.stringify({"ec": Util.ec, "qr": Util.qr, "tp": Util.tp, "om": Util.om,
		"w": Util.w, "inc": Util.incl, "data": rows}, "", true, true) # full precision (TP in JD)

# Clear the container before populating it with new data.
func clear_container() -> void:
	for child in ephem_table.get_children():
		ephem_table.remove_child(child)
		child.queue_free()
	# adjust scroll to top
	scroll_container.custom_minimum_size.y = 0
	scroll_container.scroll_vertical = 0
	_set_empty_results_visible(true)
# Populate the container with tabular data from the ephemeris, retrieved from Nasa JPL API.
func populate_container(data: Variant) -> void:
	_set_empty_results_visible(false)
	var HEADER := {
		"date": "Date",
		"time": "Time",
		"right_ascension": "Right Ascension (Deg)",
		"declination": "Declination (Deg)",
		"delta": "Delta (AU)",
		# "delta_dot": "Delta Dot",
		"sun_pa": "Sun PA (Deg)",
		# "sun_pa_dist": "Sun PA Dist",
		"sun_distance_r": "Sun Distance R (AU)",
		# "sun_r_dot": "Sun Distance R Dot",
		"sto": "STO (Deg)",
		"psamv": "PsAMV (Deg)",
		"pl_ang": "Sky Plane Angle (Deg)",
		"true_anomaly": "True Anomaly (Deg)",
		# "sky_motion": "Sky Motion",
		"sky_motion_pa": "Sky Motion PA (Deg)"
	}
	if options["RA_DEC"] == false:
		HEADER.erase("right_ascension")
		HEADER.erase("declination")
	if options["Delta"] == false:
		HEADER.erase("delta")
		# HEADER.erase("delta_dot")
	if options["SngAng"] == false:
		HEADER.erase("sun_pa")
		# HEADER.erase("sun_pa_dist")
	if options["Heliocentric"] == false:
		HEADER.erase("sun_distance_r")
		# HEADER.erase("sun_r_dot")
	if options["STO"] == false:
		HEADER.erase("sto")
	if options["PsAMV"] == false:
		HEADER.erase("psamv")
	if options["PlAngle"] == false:
		HEADER.erase("pl_ang")
	if options["TrueAnomaly"] == false:
		HEADER.erase("true_anomaly")
	if options["SkyMotion"] == false:
		# HEADER.erase("sky_motion")
		HEADER.erase("sky_motion_pa")
	Util.jpl_data = data
	Util.psang = float(data[0].get("psang", data[0].get("sun_pa", 0.0)))
	Util.psamv = float(data[0].get("psamv", data[0].get("sky_motion_pa", 0.0)))
	Util.sky_motion_pa = float(data[0].get("sky_motion_pa", Util.psamv))
	
	get_tree().call_group("switch_date", "switch_date_set_date", Util.row_date_string(0), true)
	# print(data)
	var column_width := maxf(150.0, (scroll_container.size.x - 20.0) / HEADER.size())
	var header_panel := PanelContainer.new()
	var header_style := StyleBoxFlat.new()
	header_style.bg_color = AETHER_THEME.INPUT
	header_style.border_color = AETHER_THEME.BORDER
	header_style.set_border_width_all(1)
	header_style.set_corner_radius_all(4)
	header_panel.add_theme_stylebox_override("panel", header_style)
	var header_row := HBoxContainer.new()
	header_row.add_theme_constant_override("separation", 0)
	for key: String in HEADER.keys():
		header_row.add_child(_make_ephemeris_cell(str(HEADER[key]), column_width, true))
	header_panel.add_child(header_row)
	ephem_table.add_child(header_panel)
	for row_index in range(data.size()):
		var entry: Dictionary = data[row_index]
		var row_panel := PanelContainer.new()
		var row_style := StyleBoxFlat.new()
		row_style.bg_color = Color(AETHER_THEME.PANEL if row_index % 2 == 0 else AETHER_THEME.INPUT, 0.72)
		row_panel.add_theme_stylebox_override("panel", row_style)
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 0)
		for key: String in HEADER.keys():
			row.add_child(_make_ephemeris_cell(str(entry[key]), column_width, false))
		row_panel.add_child(row)
		ephem_table.add_child(row_panel)
	# scroll_container.scroll_vertical = scroll_container.get_v_scrollbar().max_value

func _set_empty_results_visible(show_empty: bool) -> void:
	if empty_results_overlay != null:
		empty_results_overlay.visible = show_empty

func _make_ephemeris_cell(value: String, width: float, is_header: bool) -> Label:
	var cell := Label.new()
	cell.text = value
	cell.tooltip_text = value
	cell.custom_minimum_size = Vector2(width, 42 if is_header else 32)
	cell.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	cell.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	cell.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	cell.add_theme_font_size_override("font_size", 13 if is_header else 14)
	cell.add_theme_color_override("font_color", AETHER_THEME.ACCENT_BRIGHT if is_header else AETHER_THEME.TEXT)
	return cell


func _on_start_calendar_btn_date_selected(date_obj: Date) -> void:
	start_date_ledit.text = "%02d/%02d/%04d" % [date_obj.day(), date_obj.month(), date_obj.year()]
	_commit_date_input(0)


func _on_end_calendar_btn_date_selected(date_obj: Date) -> void:
	end_date_ledit.text = "%02d/%02d/%04d" % [date_obj.day(), date_obj.month(), date_obj.year()]
	_commit_date_input(1)


func update_step_size(value: float) -> void:
	# hours, rounded to whole minutes (at least one minute)
	step_size = maxf(roundf(value * 60.0), 1.0) / 60.0

## Horizons STEP_SIZE: 'Nh' or 'Nm' (0.5 h -> '30m').
func _horizons_step_size() -> String:
	var minutes := maxi(roundi(step_size * 60.0), 1)
	if minutes % 60 == 0:
		@warning_ignore("integer_division")
		return "'%dh'" % (minutes / 60)
	return "'%dm'" % minutes


func _on_clear_start_date_btn_pressed() -> void:
	start_date = null
	start_date_ledit.text = ""
	_validate_dates(false)
func _on_clear_end_date_btn_pressed() -> void:
	end_date = null
	end_date_ledit.text = ""
	_validate_dates(false)


func _on_cb_ra_dec_toggled(toggled_on: bool) -> void:
	options["RA_DEC"] = toggled_on


func _on_cb_delta_toggled(toggled_on: bool) -> void:
	options["Delta"] = toggled_on


func _on_cb_sng_ang_toggled(toggled_on: bool) -> void:
	options["SngAng"] = toggled_on


func _on_cb_heliocentric_toggled(toggled_on: bool) -> void:
	options["Heliocentric"] = toggled_on


func _on_cb_sto_toggled(toggled_on: bool) -> void:
	options["STO"] = toggled_on


func _on_cb_pl_ang_toggled(toggled_on: bool) -> void:
	options["PlAngle"] = toggled_on


func _on_cb_true_anomaly_toggled(toggled_on: bool) -> void:
	options["TrueAnomaly"] = toggled_on


func _on_cb_psamv_toggled(toggled_on: bool) -> void:
	options["PsAMV"] = toggled_on


func _on_cb_sky_motion_toggled(toggled_on: bool) -> void:
	options["SkyMotion"] = toggled_on


func _on_export_csv_btn_pressed() -> void:
	$Control/FileExplorer.file_mode = FileDialog.FILE_MODE_SAVE_FILE
	$Control/FileExplorer.filters = ["*.csv;CSV File"]
	SaveManager.prepare_file_dialog($Control/FileExplorer, "jpl_ephemeris.csv")
	$Control/FileExplorer.popup_centered()
	$Control/FileExplorer.visible = true
	

func _on_file_explorer_file_selected(path: String) -> void:
	SaveManager.remember_file_directory(path)
	# convert json data to csv
	if Util.jpl_data == null or Util.jpl_data.size() == 0:
		Util.create_popup("Error", "No ephemeris data to export.")
		return
	# print("Exporting CSV")
	var csv_text := ""
	var HEADER := {"date": "Date",
		"time": "Time", }
	if options["RA_DEC"] == true:
		HEADER["right_ascension"] = "Right Ascension (Deg)"
		HEADER["declination"] = "Declination (Deg)"
	if options["Delta"] == true:
		HEADER["delta"] = "Delta (AU)"
		# HEADER["delta_dot"] = "Delta Dot"
	if options["SngAng"] == true:
		HEADER["sun_pa"] = "Sun PA (Deg)"
		# HEADER["sun_pa_dist"] = "Sun PA Dist"
	if options["Heliocentric"] == true:
		HEADER["sun_distance_r"] = "Sun Distance R (AU)"
		# HEADER["sun_r_dot"] = "Sun Distance R Dot"
	if options["STO"] == true:
		HEADER["sto"] = "STO (Deg)"
	if options["PsAMV"] == true:
		HEADER["psamv"] = "PsAMV (Deg)"
	if options["PlAngle"] == true:
		HEADER["pl_ang"] = "Sky Plane Angle (Deg)"
	if options["TrueAnomaly"] == true:
		HEADER["true_anomaly"] = "True Anomaly (Deg)"
	if options["SkyMotion"] == true:
		# HEADER["sky_motion"] = "Sky Motion"
		HEADER["sky_motion_pa"] = "Sky Motion PA (Deg)"

	for key: String in HEADER.keys():
		csv_text += "%s," % HEADER[key]
	csv_text = csv_text.trim_suffix(",") + "\n"
	for line: Dictionary in Util.jpl_data:
		var line_string := ""
		for key: String in HEADER.keys():
			line_string += "%s," % str(line[key])
		csv_text += line_string.trim_suffix(",") + "\n"
	# save csv_text to file
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		Util.create_popup("Error", "Failed to open file for writing.")
		return
	file.store_string(csv_text)
	file.close()

	Util.create_popup("Export Successful", "Ephemeris data exported to %s" % path)


func _show_loading_label(bool_value: bool) -> void:
	loading_label.visible = bool_value
	# Loading and empty-result messages occupy the same area and represent
	# mutually exclusive states. Restore the empty state only when the request
	# has ended and the table still contains no rows.
	if bool_value:
		_set_empty_results_visible(false)
	else:
		_set_empty_results_visible(ephem_table.get_child_count() == 0)

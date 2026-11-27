extends Node

var failures: Array[String] = []

func check(condition: bool, message: String) -> void:
	if not condition:
		failures.append(message)
		push_error(message)

func _ready() -> void:
	for frame in range(6):
		await get_tree().process_frame
	var app = Hud.get_node("ApplicationSettingsLayer")
	check(app.antialiasing_option.item_count == 3, "Application page offers three antialiasing choices")
	check(app.render_scale_option.item_count == 2, "Application page offers two render scale choices")
	check(app.frame_limit_option.item_count == 4, "Application page offers four frame-rate choices")
	var main_viewport: SubViewport = Hud.get_node("Viewport/Panel/CoordinateGrid/AspectRatioContainer/SubViewportContainer/SubViewport")
	var mini_viewport: SubViewport = Hud.get_node("Viewport/MiniViewportContainer/SubViewport")
	var previous_main_msaa := main_viewport.msaa_3d
	var previous_mini_msaa := mini_viewport.msaa_3d
	var previous_main_scale := main_viewport.scaling_3d_scale
	var previous_mini_scale := mini_viewport.scaling_3d_scale
	var previous_fps := Engine.max_fps
	var previous_msaa_preference: Variant = SaveManager.preferences.get_value("application", "viewport_msaa", app.DEFAULT_MSAA)
	var previous_scale_preference: Variant = SaveManager.preferences.get_value("application", "render_scale", app.DEFAULT_RENDER_SCALE)
	var previous_fps_preference: Variant = SaveManager.preferences.get_value("application", "max_fps", app.DEFAULT_MAX_FPS)
	app._apply_antialiasing(Viewport.MSAA_4X)
	check(main_viewport.msaa_3d == Viewport.MSAA_4X and mini_viewport.msaa_3d == Viewport.MSAA_4X, "MSAA applies to both model viewports")
	app._apply_render_scale(0.75)
	check(is_equal_approx(main_viewport.scaling_3d_scale, 0.75) and is_equal_approx(mini_viewport.scaling_3d_scale, 0.75), "Render scale applies to both model viewports")
	app._apply_frame_limit(30)
	check(Engine.max_fps == 30, "Frame limit applies")
	SaveManager.preferences.set_value("application", "viewport_msaa", 99)
	SaveManager.preferences.set_value("application", "render_scale", 9.0)
	SaveManager.preferences.set_value("application", "max_fps", -10)
	app._load_preferences()
	check(main_viewport.msaa_3d == app.DEFAULT_MSAA, "Invalid saved MSAA falls back to its default")
	check(is_equal_approx(main_viewport.scaling_3d_scale, app.DEFAULT_RENDER_SCALE), "Invalid saved render scale falls back to its default")
	check(Engine.max_fps == app.DEFAULT_MAX_FPS, "Invalid saved frame limit falls back to its default")
	SaveManager.preferences.set_value("application", "viewport_msaa", previous_msaa_preference)
	SaveManager.preferences.set_value("application", "render_scale", previous_scale_preference)
	SaveManager.preferences.set_value("application", "max_fps", previous_fps_preference)
	app._apply_antialiasing(previous_main_msaa)
	mini_viewport.msaa_3d = previous_mini_msaa
	main_viewport.scaling_3d_scale = previous_main_scale
	mini_viewport.scaling_3d_scale = previous_mini_scale
	Engine.max_fps = previous_fps

	var live_container: SubViewportContainer = Hud.get_node("Viewport/Panel/CoordinateGrid/AspectRatioContainer/SubViewportContainer")
	var live_background: ColorRect = Hud.get_node("Viewport/Panel/CoordinateGrid/AspectRatioContainer/CompositeBackground")
	check(not main_viewport.transparent_bg, "Live model viewport resolves particles against an opaque background")
	check(live_container.material is CanvasItemMaterial and live_container.material.blend_mode == CanvasItemMaterial.BLEND_MODE_ADD, "Live model uses additive CCD compositing")
	check(live_background.color == Color.BLACK, "Live compositor has a stable black background")
	var rotations_label: Label = Hud.get_node("Body/CometTab/Control/NumRotationLabel")
	var rotations_edit: Control = Hud.get_node("Body/CometTab/Control/NumRotationEdit")
	check(absf(rotations_label.get_global_rect().get_center().x - rotations_edit.get_global_rect().get_center().x) < 1.0, "Rotations label is centered over its field")
	check(rotations_edit.global_position.y - rotations_label.global_position.y >= 24.0, "Rotations field starts on the row below its label")
	var ccd_panel: Control = Hud.get_node("Body/SimTab/Control/CCDImagePanel")
	for node_path in ["Body/SimTab/Control/ModelTransparencyLabel", "Body/SimTab/Control/TransparencySlider", "Body/SimTab/Control/ImageOpacityLabel", "Body/SimTab/Control/ImageOpacitySlider", "Body/SimTab/Control/BrightnessLabel", "Body/SimTab/Control/BrightnessSlider", "Body/SimTab/Control/ContrastLabel", "Body/SimTab/Control/ContrastSlider"]:
		var control: Control = Hud.get_node(node_path)
		check(ccd_panel.get_global_rect().encloses(control.get_global_rect()), "%s stays inside CCD panel" % control.name)

	var jpl = Hud.get_node("Body/JPLTab")
	check(jpl.parse_input_date("29/02/2028") != null, "Leap-day date is accepted")
	check(jpl.parse_input_date("29/02/2027") == null, "Invalid leap-day date is rejected")
	check(jpl._parse_json_object("not json".to_utf8_buffer()).is_empty(), "Invalid JPL JSON is rejected safely")
	check("invalid parameter" in jpl._jpl_http_error(400, '{"error":"invalid parameter"}'.to_utf8_buffer()), "JPL HTTP errors show the server detail")
	check("No ephemeris" in jpl._jpl_result_message("No ephemeris available for this interval"), "Missing JPL table shows its explanation")
	jpl.start_date = Date.new(1, 1, 2016)
	jpl.end_date = Date.new(1, 3, 2016)
	var ten_p_command: String = "DES=1000094" + jpl.SC + "NOFRAG" + jpl.SC + "SOLN=K265/66" + jpl.SC
	var ten_p_url: String = jpl._build_ephemeris_url(ten_p_command)
	check("%3BNOFRAG%3B" in ten_p_url and not "%253B" in ten_p_url, "10P Horizons command encodes separators only once")
	var designation_file := FileAccess.open("res://tests/fixtures/release/jpl_designation.json", FileAccess.READ)
	if designation_file == null:
		check(false, "Live JPL designation fixture is available")
	else:
		jpl._http_request_name_completed(0, 300, PackedStringArray(), designation_file.get_as_text().to_utf8_buffer())
		check(jpl.des_options_popup.item_count == 11, "JPL multiple-orbit response creates all nine choices")
		for item_index in range(2, jpl.des_options_popup.item_count):
			var item_id: int = jpl.des_options_popup.get_item_id(item_index)
			var mapped_index: int = jpl.des_options_popup.get_item_index(item_id)
			var metadata: Variant = jpl.des_options_popup.get_item_metadata(mapped_index)
			check(mapped_index == item_index and metadata is Dictionary and metadata.has("orbit_id"), "JPL orbit menu ID maps to its metadata")
		jpl.des_options_popup.hide()
	var ephemeris_file := FileAccess.open("res://tests/fixtures/release/jpl_ephemeris.json", FileAccess.READ)
	if ephemeris_file == null:
		check(false, "Live JPL ephemeris fixture is available")
	else:
		var ephemeris_response: Variant = JSON.parse_string(ephemeris_file.get_as_text())
		var parsed_text: String = jpl.parse_ephemeris(str(ephemeris_response.get("result", "")))
		var parsed_ephemeris: Variant = JSON.parse_string(parsed_text)
		check(parsed_ephemeris is Dictionary and parsed_ephemeris.get("data", []).size() == 1, "Current JPL ephemeris format parses into one requested row")
		if parsed_ephemeris is Dictionary and parsed_ephemeris.get("data", []).size() == 1:
			jpl.populate_container(parsed_ephemeris["data"])
			SaveManager.load("res://tests/fixtures/release/10P_config.ini")
			get_tree().call_group("load", "load_data")
			for frame in range(4):
				await get_tree().process_frame
			check(get_tree().get_nodes_in_group("emitter").size() == 4, "Virginio's 10P configuration restores all four jets")
			check(is_equal_approx(float(Hud.get_node("Body/CometTab/Control/EditRadius/SanitizedEdit").text), 0.01), "10P nucleus radius is restored")
			check(is_equal_approx(float(Hud.get_node("Body/SimTab/Control/FrequencyEdit/SanitizedEdit").text), 0.9), "10P rotation period is restored")
			check(is_equal_approx(float(Hud.get_node("Body/CometTab/Control/NumRotationEdit").text), 120.0), "10P rotation count is restored")
	print("RELEASE UI CHECK: ", failures.size(), " failures")
	get_tree().quit(0 if failures.is_empty() else 1)

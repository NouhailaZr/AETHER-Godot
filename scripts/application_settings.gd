extends CanvasLayer

const PREFERENCES_SECTION := "application"
const DEFAULT_MSAA := Viewport.MSAA_2X
const DEFAULT_RENDER_SCALE := 1.0
const DEFAULT_MAX_FPS := 60

@onready var main_viewport: SubViewport = $"/root/Hud/Viewport/Panel/CoordinateGrid/AspectRatioContainer/SubViewportContainer/SubViewport"
@onready var mini_viewport: SubViewport = $"/root/Hud/Viewport/MiniViewportContainer/SubViewport"
@onready var antialiasing_option: OptionButton = $Background/Margin/Content/SettingsPanel/PanelMargin/Rows/AntialiasingRow/AntialiasingOption
@onready var render_scale_option: OptionButton = $Background/Margin/Content/SettingsPanel/PanelMargin/Rows/RenderScaleRow/RenderScaleOption
@onready var frame_limit_option: OptionButton = $Background/Margin/Content/SettingsPanel/PanelMargin/Rows/FrameLimitRow/FrameLimitOption

func _ready() -> void:
	if Engine.is_editor_hint():
		return
	call_deferred("_initialize")

func _initialize() -> void:
	if not SaveManager.is_node_ready():
		await SaveManager.ready
	_setup_options()
	antialiasing_option.item_selected.connect(_on_antialiasing_selected)
	render_scale_option.item_selected.connect(_on_render_scale_selected)
	frame_limit_option.item_selected.connect(_on_frame_limit_selected)
	$Background/Margin/Content/SettingsPanel/PanelMargin/Rows/RendererRow/InfoButton.pressed.connect(
		_show_information.bind("Graphics backend", "AETHER uses Godot's OpenGL Compatibility renderer. It supports a wider range of integrated and older GPUs. Changing graphics backend requires restarting the application and is therefore fixed for this build."))
	$Background/Margin/Content/SettingsPanel/PanelMargin/Rows/AntialiasingRow/InfoButton.pressed.connect(
		_show_information.bind("Viewport antialiasing", "Smooths the edges of particles and 3D objects. Off gives maximum performance; 2× is recommended; 4× gives cleaner edges but requires more GPU power."))
	$Background/Margin/Content/SettingsPanel/PanelMargin/Rows/RenderScaleRow/InfoButton.pressed.connect(
		_show_information.bind("3D render scale", "Controls only the internal resolution of the 3D model. 75% improves performance on integrated or older GPUs but may look less sharp. 100% preserves native viewport detail."))
	$Background/Margin/Content/SettingsPanel/PanelMargin/Rows/FrameLimitRow/InfoButton.pressed.connect(
		_show_information.bind("Frame-rate limit", "Limits how many frames are rendered each second. A lower limit reduces GPU load, power use and heat. It does not change simulation results or exported data."))
	$Background/Margin/Content/Footer/RestoreDefaultsButton.pressed.connect(_restore_defaults)
	_load_preferences()

func _setup_options() -> void:
	_add_option(antialiasing_option, "Off — best performance", Viewport.MSAA_DISABLED)
	_add_option(antialiasing_option, "2× — recommended", Viewport.MSAA_2X)
	_add_option(antialiasing_option, "4× — higher quality", Viewport.MSAA_4X)
	_add_option(render_scale_option, "75% — performance", 0.75)
	_add_option(render_scale_option, "100% — native", 1.0)
	_add_option(frame_limit_option, "30 FPS — low power", 30)
	_add_option(frame_limit_option, "60 FPS — recommended", 60)
	_add_option(frame_limit_option, "120 FPS — high refresh", 120)
	_add_option(frame_limit_option, "Unlimited", 0)

func _add_option(option: OptionButton, label: String, value: Variant) -> void:
	option.add_item(label)
	option.set_item_metadata(option.item_count - 1, value)

func _load_preferences() -> void:
	var msaa := int(SaveManager.get_preference(PREFERENCES_SECTION, "viewport_msaa", DEFAULT_MSAA))
	var render_scale := float(SaveManager.get_preference(PREFERENCES_SECTION, "render_scale", DEFAULT_RENDER_SCALE))
	var max_fps := int(SaveManager.get_preference(PREFERENCES_SECTION, "max_fps", DEFAULT_MAX_FPS))
	_select_value(antialiasing_option, msaa, DEFAULT_MSAA)
	_select_value(render_scale_option, render_scale, DEFAULT_RENDER_SCALE)
	_select_value(frame_limit_option, max_fps, DEFAULT_MAX_FPS)
	msaa = int(antialiasing_option.get_selected_metadata())
	render_scale = float(render_scale_option.get_selected_metadata())
	max_fps = int(frame_limit_option.get_selected_metadata())
	_apply_antialiasing(msaa)
	_apply_render_scale(render_scale)
	_apply_frame_limit(max_fps)

func _select_value(option: OptionButton, value: Variant, fallback_value: Variant = null) -> void:
	for index in range(option.item_count):
		if option.get_item_metadata(index) == value:
			option.select(index)
			return
	if fallback_value != null:
		for index in range(option.item_count):
			if option.get_item_metadata(index) == fallback_value:
				option.select(index)
				return
	option.select(0)

func _on_antialiasing_selected(index: int) -> void:
	var value := int(antialiasing_option.get_item_metadata(index))
	_apply_antialiasing(value)
	SaveManager.set_preference(PREFERENCES_SECTION, "viewport_msaa", value)

func _on_render_scale_selected(index: int) -> void:
	var value := float(render_scale_option.get_item_metadata(index))
	_apply_render_scale(value)
	SaveManager.set_preference(PREFERENCES_SECTION, "render_scale", value)

func _on_frame_limit_selected(index: int) -> void:
	var value := int(frame_limit_option.get_item_metadata(index))
	_apply_frame_limit(value)
	SaveManager.set_preference(PREFERENCES_SECTION, "max_fps", value)

func _apply_antialiasing(value: int) -> void:
	main_viewport.msaa_3d = value
	mini_viewport.msaa_3d = value

func _apply_render_scale(value: float) -> void:
	main_viewport.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
	mini_viewport.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
	main_viewport.scaling_3d_scale = value
	mini_viewport.scaling_3d_scale = value

func _apply_frame_limit(value: int) -> void:
	Engine.max_fps = value

func _restore_defaults() -> void:
	_select_value(antialiasing_option, DEFAULT_MSAA)
	_select_value(render_scale_option, DEFAULT_RENDER_SCALE)
	_select_value(frame_limit_option, DEFAULT_MAX_FPS)
	_apply_antialiasing(DEFAULT_MSAA)
	_apply_render_scale(DEFAULT_RENDER_SCALE)
	_apply_frame_limit(DEFAULT_MAX_FPS)
	SaveManager.set_preferences(PREFERENCES_SECTION, {
		"viewport_msaa": DEFAULT_MSAA,
		"render_scale": DEFAULT_RENDER_SCALE,
		"max_fps": DEFAULT_MAX_FPS,
	})

func _show_information(title: String, message: String) -> void:
	Util.create_popup(title, message)

extends Control

class_name AnimationSlider
@export var num_steps: int = 0
var step_rate: float = 0
var speed_up := 1


# Called when the node enters the scene tree for the first time.
func _ready() -> void:
	pass

func set_step_rate(value: float) -> void:
	step_rate = value
func tick() -> void:
	$Slider.value += step_rate
func reset() -> void:
	$Slider.value = 0
func _on_play_btn_pressed() -> void:
	_commit_focused_line_edit()
	if is_top_view_active():
		# In top view SIM moves all bodies over the Settings date range
		get_tree().call_group("top_view_camera", "orbit_play")
		_set_buttons(true, true, false, false)
		return
	if not _valid_simulation_duration():
		return
	Util.is_simulation = true
	get_tree().call_group("animation", "animation_started")
	$PlayBtn.disabled = true
	$PlayInstantBtn.disabled = true
	$PauseBtn.disabled = false
	$StopBtn.disabled = false

func _on_play_instant_btn_pressed() -> void:
	_commit_focused_line_edit()
	if is_top_view_active():
		# In top view INST jumps to the end of the date range
		get_tree().call_group("top_view_camera", "orbit_instant")
		_set_buttons(true, true, true, false)
		return
	if not _valid_simulation_duration():
		return
	Util.is_simulation = false
	get_tree().call_group("animation", "animation_started")
	$PlayBtn.disabled = true
	$PlayInstantBtn.disabled = true
	$PauseBtn.disabled = false
	$StopBtn.disabled = false
func _on_pause_btn_pressed() -> void:
	# animation_state = ANIMATION_STATE.PAUSED
	# animation_paused.emit()
	if is_top_view_active():
		get_tree().call_group("top_view_camera", "orbit_pause")
	else:
		get_tree().call_group("animation", "animation_paused")
	$PlayBtn.disabled = false
	$PauseBtn.disabled = true
	$StopBtn.disabled = false
func _on_stop_btn_pressed() -> void:
	# animation_state = ANIMATION_STATE.STOPPED
	# animation_stopped.emit()
	if is_top_view_active():
		# In top view STOP stops and goes back to the start of the date range
		get_tree().call_group("top_view_camera", "orbit_stop")
	else:
		get_tree().call_group("animation", "animation_stopped")
	$PlayBtn.disabled = false
	$PlayInstantBtn.disabled = false
	$PauseBtn.disabled = true
	$StopBtn.disabled = true
func _on_speed_up_btn_pressed() -> void:
	match speed_up:
		1:
			$SpeedUpBtn.text = "Speed Up 2x"
			speed_up = 2
		2:
			$SpeedUpBtn.text = "Speed Up 3x"
			speed_up = 3
		3:
			$SpeedUpBtn.text = "Speed Up"
			speed_up = 1
	get_tree().call_group("animation", "speed_up", speed_up)

func instant_simulation() -> void:
	$Slider.value = num_steps
	$PlayBtn.disabled = true
	$PlayInstantBtn.disabled = true
	$PauseBtn.disabled = true
	$StopBtn.disabled = false
	$Slider.value = num_steps

func _commit_focused_line_edit() -> void:
	var focused := get_viewport().gui_get_focus_owner()
	if focused is LineEdit:
		focused.release_focus()

func _valid_simulation_duration() -> bool:
	if get_node("/root/World/CometMesh").can_start_simulation():
		return true
	Util.create_popup("Invalid simulation duration", "Set a positive rotation period and number of rotations, with at least one integration step.")
	return false
		
func is_stop_enabled() -> bool:
	return not $StopBtn.disabled


#region Top view
var _saved_buttons: Array = []
var _saved_slider_value := 0.0

func is_top_view_active() -> bool:
	for node in get_tree().get_nodes_in_group("top_view_camera"):
		if node.enabled:
			return true
	return false

## Button state: true = disabled.
func _set_buttons(play_disabled: bool, instant_disabled: bool, pause_disabled: bool, stop_disabled: bool) -> void:
	$PlayBtn.disabled = play_disabled
	$PlayInstantBtn.disabled = instant_disabled
	$PauseBtn.disabled = pause_disabled
	$StopBtn.disabled = stop_disabled

## Entering the top view: pauses the SIM and saves the buttons.
func enter_top_view() -> void:
	if not $PauseBtn.disabled:
		get_tree().call_group("animation", "animation_paused")
		_set_buttons(false, $PlayInstantBtn.disabled, true, false)
	_saved_buttons = [$PlayBtn.disabled, $PlayInstantBtn.disabled, $PauseBtn.disabled, $StopBtn.disabled]
	_saved_slider_value = $Slider.value
	_set_buttons(false, false, true, true)
	$Slider.value = 0

## Leaving the top view: restores the buttons and the slider of the dust simulation.
func exit_top_view() -> void:
	if _saved_buttons.size() == 4:
		_set_buttons(_saved_buttons[0], _saved_buttons[1], _saved_buttons[2], _saved_buttons[3])
	$Slider.value = _saved_slider_value

## Progress of the orbit animation (0 = start, 1 = end).
func set_progress(fraction: float) -> void:
	$Slider.value = $Slider.min_value + clampf(fraction, 0.0, 1.0) * ($Slider.max_value - $Slider.min_value)

## Orbit animation paused by a date change (Change Date arrows).
func orbit_paused_externally() -> void:
	_set_buttons(false, false, true, false)

## End of the orbit animation: only STOP stays enabled (to restart).
func orbit_animation_finished() -> void:
	_set_buttons(true, true, true, false)
#endregion

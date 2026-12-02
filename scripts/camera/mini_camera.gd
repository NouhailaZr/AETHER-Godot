extends Camera3D

func _ready() -> void:
	# Top-view objects (layer 11) are not rendered: the nucleus stays as seen from Earth
	cull_mask &= ~(1 << 10)
	# Orbit trace (layer 12, orbit_trace.gd): only in the Earth view
	cull_mask &= ~(1 << 11)

func update_radius(value: float) -> void:
	# 4 because radius*2 is the diameter, and the axis is 2 units long, so 4 in total
	size = value * 4
func update_mini_camera(new_transform: Transform3D) -> void:
	# Update the mini camera's transform to match the main camera's transform
	# This is called by the rotating camera when it updates its position
	if not is_inside_tree():
		return # Ignore if not in the scene tree
	transform = new_transform
	# transform.origin = cur_pos # Keep the current position, but update the rotation


	# global_transform = new_transform

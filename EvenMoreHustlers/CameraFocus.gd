extends Node2D

# Camera target for EMH matches. Vanilla's camera aims at the midpoint of
# p1 and p2, or at camera.focused_object if one is set (characters set it
# during supers and clear it after). MatchHooks hands the camera this node
# whenever nothing else holds focus, so the camera follows the middle of every
# fighter still standing (a downed P2 no longer drags it away).

var hooks = null


func get_center_position_float():
	var total = Vector2()
	var count = 0
	if hooks != null:
		for f in hooks.fighters:
			if is_instance_valid(f) and not hooks.is_down(f):
				total += f.get_center_position_float()
				count += 1
	if count == 0:
		return global_position
	return total / count

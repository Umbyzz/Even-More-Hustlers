extends "res://GameHooks.gd"

# Hooks into the match loop. For now this only proves the mod is wired in:
# it logs when a real (non-ghost) match starts and ends. Team logic lands here
# and in the game.gd extension next.

# Marker so ModMain's self-check can tell this script is the live one.
var hustle2v2_live = true


func game_started(match_data):
	.game_started(match_data)
	if game == null or game.is_ghost:
		return
	print("[Hustle2v2] match started: %s vs %s" % [_char_name(match_data, 1), _char_name(match_data, 2)])


func game_ended(winner):
	.game_ended(winner)
	if game == null or game.is_ghost:
		return
	print("[Hustle2v2] match ended, winner: %s" % str(winner))


func _char_name(match_data, slot):
	if match_data.has("selected_characters") and match_data.selected_characters.has(slot):
		return str(match_data.selected_characters[slot].get("name", "?"))
	return "?"

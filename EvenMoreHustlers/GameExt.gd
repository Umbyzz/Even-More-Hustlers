extends "res://game.gd"

# game.gd extension for Even More Hustlers. Everything here is a thin wrapper
# that calls vanilla first and only adds behavior when the match is an EMH
# match (hooks.emh_active). Plain 1v1 matches run exactly as vanilla.
#
# - get_player(3/4) returns P3/P4. Vanilla only knows 1 and 2, and modded
#   characters plus the move panels rely on it.
# - is_waiting_on_player() also waits on P3/P4.
# - process_tick() opens a turn for everyone when any fighter becomes free,
#   with the same "busy" rule vanilla uses for the other player.

var emh_turn_open = false


func get_player(id) -> Fighter:
	var n = int(id)
	if n > 2 and objs_map is Dictionary and objs_map.has("P%d" % n):
		return objs_map["P%d" % n]
	return .get_player(id)


func _emh_on():
	return hooks != null and hooks.get("emh_active") == true


func is_waiting_on_player():
	if .is_waiting_on_player():
		_emh_note_first_turn()
		return true
	if not _emh_on() or forfeit_player != null or !game_started:
		return false
	if not _emh_extras_can_act():
		return false
	for f in hooks.extras:
		if is_instance_valid(f) and f.state_interruptable:
			return true
	return false


# P3/P4 skip their intros and are free to act right away, but the match only
# really starts once P1/P2 finish theirs. So extras can't open a turn before
# the first tick where vanilla itself opened one. That tick is stored in
# match_data, so undo resims, ghosts and replays all agree on it.
func _emh_note_first_turn():
	if not _emh_on() or is_ghost or ReplayManager.playback:
		return
	var emh = match_data.get("emh") if match_data is Dictionary else null
	if emh is Dictionary and not emh.has("first_turn_tick"):
		emh["first_turn_tick"] = current_tick


func _emh_extras_can_act():
	var emh = match_data.get("emh") if match_data is Dictionary else null
	if not emh is Dictionary or not emh.has("first_turn_tick"):
		return false
	return current_tick >= int(emh["first_turn_tick"])


func process_tick():
	if _emh_on():
		_emh_open_turn()
	return .process_tick()


# Runs right before vanilla's process_tick. Vanilla opens the turn for p1/p2
# on its own when one of them is free, and makes the other one take a (maybe
# busy) turn. We extend that to P3/P4, and when only P3/P4 are free (so
# vanilla wouldn't open a turn at all) we open it ourselves.
func _emh_open_turn():
	if ReplayManager.playback or super_freeze_ticks > 0:
		return
	if not is_waiting_on_player():
		emh_turn_open = false
		return
	if emh_turn_open:
		return
	emh_turn_open = true

	var free = []
	for f in hooks.fighters:
		if is_instance_valid(f) and f.state_interruptable:
			free.append(f)
	if free.empty():
		return

	for g in hooks.extras:
		if not is_instance_valid(g):
			continue
		if g in free:
			g.busy_interrupt = false
		else:
			_emh_force_turn(g)

	if p1.state_interruptable or p2.state_interruptable:
		return  # vanilla handles p1/p2 this frame

	_emh_force_turn(p1)
	_emh_force_turn(p2)
	p1_turn = true
	p2_turn = true
	game_paused = true
	for f in free:
		f.show_you_label()
	if singleplayer or spectating:
		emit_signal("player_actionable")
	player_actionable = true
	hooks.player_actionable(free[0])


# Vanilla's rule for "the other player gets a turn too": if they're mid-move
# and can't interrupt it, they're busy (limited options), otherwise their
# current state gets interrupted.
func _emh_force_turn(g):
	g.busy_interrupt = (!g.state_interruptable and !(g.current_state().interruptible_on_opponent_turn or g.feinting or negative_on_hit(g)))
	if !g.busy_interrupt:
		g.current_state().on_interrupt()
	g.state_interruptable = true

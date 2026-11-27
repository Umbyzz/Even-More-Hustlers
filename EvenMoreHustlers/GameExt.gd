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
# - should_game_end() / end_game(): the match ends when a whole team is down
#   (or on time), and the winner is the team still standing (or with more
#   total HP on time-out).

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
		if not is_instance_valid(g) or hooks.is_down(g):
			continue
		if g in free:
			g.busy_interrupt = false
		else:
			_emh_force_turn(g)

	if not is_ghost:
		_emh_log_turn(free)

	if p1.state_interruptable or p2.state_interruptable:
		return  # vanilla handles p1/p2 this frame

	if not hooks.is_down(p1):
		_emh_force_turn(p1)
	if not hooks.is_down(p2):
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


func should_game_end():
	if not _emh_on():
		return .should_game_end()
	if current_tick > time:
		return true
	return hooks.team_down(1) or hooks.team_down(2)


# Vanilla's end_game picks the winner by comparing p1.hp with p2.hp. We work
# out the winning team ourselves and set p1/p2's HP just for that comparison,
# then put the real values back.
func end_game():
	if not _emh_on() or game_finished:
		return .end_game()
	var winner = _emh_winning_team()
	for f in hooks.extras:
		if is_instance_valid(f):
			f.game_over = true
	var hp1 = p1.hp
	var hp2 = p2.hp
	if winner == 1:
		p1.hp = 1
		p2.hp = 0
	elif winner == 2:
		p1.hp = 0
		p2.hp = 1
	else:
		p1.hp = 0
		p2.hp = 0
	.end_game()
	p1.hp = hp1
	p2.hp = hp2


func _emh_winning_team():
	var one_down = hooks.team_down(1)
	var two_down = hooks.team_down(2)
	if one_down and not two_down:
		return 2
	if two_down and not one_down:
		return 1
	if one_down and two_down:
		return 0
	var hp_one = hooks.team_hp(1)
	var hp_two = hooks.team_hp(2)
	if hp_one > hp_two:
		return 1
	if hp_two > hp_one:
		return 2
	return 0


# Debug: one log line per turn listing who opened it and every fighter that
# isn't free, with the state they're in. Used to track down fighters stuck
# busy (e.g. a Miko copy frozen in one pose with only Hold/Continue).
func _emh_log_turn(free):
	var free_names = []
	for f in free:
		free_names.append("%s>%s" % [f.name, f.opponent.name if is_instance_valid(f.opponent) else "?"])
	var parts = []
	for f in hooks.fighters:
		if not is_instance_valid(f) or f in free:
			continue
		parts.append(_emh_describe(f))
	print("[EMH] turn @%d free: %s | not free: %s" % [current_tick, str(free_names), PoolStringArray(parts).join("; ") if parts else "-"])


func _emh_describe(f):
	var st = f.current_state()
	if st == null:
		return "%s (no state)" % f.name
	return "%s>%s %s t%s/%s%s%s%s hitlag %s hp %s" % [
		f.name, f.opponent.name if is_instance_valid(f.opponent) else "?",
		st.name, str(st.current_tick), str(st.get("anim_length")),
		" endless" if st.get("endless") else "",
		" ioot" if st.get("interruptible_on_opponent_turn") else "",
		" down" if hooks.is_down(f) else "",
		str(f.hitlag_ticks), str(f.hp)]


# Vanilla's rule for "the other player gets a turn too": if they're mid-move
# and can't interrupt it, they're busy (limited options), otherwise their
# current state gets interrupted.
func _emh_force_turn(g):
	g.busy_interrupt = (!g.state_interruptable and !(g.current_state().interruptible_on_opponent_turn or g.feinting or negative_on_hit(g)))
	if !g.busy_interrupt:
		g.current_state().on_interrupt()
	g.state_interruptable = true

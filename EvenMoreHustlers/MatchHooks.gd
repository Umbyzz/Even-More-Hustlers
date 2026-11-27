extends "res://GameHooks.gd"

# Match-level logic for Even More Hustlers. Runs inside every Game instance:
# the real match, ghost (prediction) games and replay resims. Everything here
# has to be deterministic.
#
# - P3 and P4 spawn as teammates of P1 and P2 (teams: 1,3 vs 2,4), copying
#   P1's and P2's characters.
# - They get turns like P1/P2 once their move panel is set up (TeamUI). If
#   that fails they stay dummies, so the match can't softlock waiting on them.
# - p1/p2 stay the "primary" fighters, so vanilla and mod code that only knows
#   p1/p2 keeps working. Turn logic for all four lives in GameExt.gd.
#
# Hit resolution reuses vanilla: for every enemy pair that includes P3 or P4
# we call game.apply_hitboxes([a, b]) ourselves, right before vanilla resolves
# the P1-P2 pair. Hitboxes remember who they've hit (hit_objects), so running
# the projectile loop more than once per tick doesn't double-hit anyone.

# Marker so ModMain's self-check can tell this script is the live one.
var emh_live = true

const SPAWN_SPACING = 64
# States a downed fighter may be in. Anything else (TechRoll, Getup, a move)
# gets sent straight back to Knockdown once they're on the ground.
const DOWN_STATES = ["Knockdown", "HurtGrounded", "HurtAerial", "WallSlam", "Grabbed"]
const COLORS = {
	3: Color("8ad0ff"),  # team 1 (with P1's purple): cool tones
	4: Color("ffb36b"),  # team 2 (with P2's red): warm tones
}

var emh_active = false
var fighters = []   # every fighter, index = id - 1
var extras = []     # the ones vanilla doesn't know about (P3, P4)
var teams = []      # team number per fighter, index = id - 1
var _extra_pairs = []      # pairs vanilla doesn't resolve hits for
var _collision_pairs = []  # enemy pairs (incl. an extra) that push apart
var friendly_fire = false
var _in_pair = false
var _ghost_synced = false
var _camera_focus = null


# --- lifecycle ---

func game_started(match_data):
	.game_started(match_data)
	if game == null:
		return

	# Only the real match decides whether 2v2 is on. Ghosts, undo resims and
	# replays read it back from match_data so they always match the original.
	var fresh_match = (not game.is_ghost and game.singleplayer
			and not ReplayManager.playback and not match_data.has("replay"))
	if fresh_match:
		var emh = _emh()
		if emh != null and emh.is_teams_mode():
			match_data["emh"] = {
				"version": 1,
				"mode": "teams",
				"teams": [1, 2, 1, 2],
				"friendly_fire": emh.friendly_fire,
			}
		else:
			match_data.erase("emh")

	if match_data.has("emh"):
		_setup(match_data)

	if not game.is_ghost and not ReplayManager.resimulating:
		print("[EMH] match started: %s vs %s%s" % [
			_char_name(match_data, 1), _char_name(match_data, 2),
			(" (2v2, team damage %s)" % ("on" if friendly_fire else "off")) if emh_active else ""])


func game_ended(winner):
	.game_ended(winner)
	if game == null or game.is_ghost or ReplayManager.resimulating:
		return
	print("[EMH] match ended, winner: %s" % str(winner))


# --- setup ---

func _setup(match_data):
	var emh_data = match_data["emh"]
	teams = []
	for t in emh_data.get("teams", [1, 2, 1, 2]):
		teams.append(int(t))

	var p3 = _spawn_fighter(3, _char_name(match_data, 1), match_data)
	var p4 = _spawn_fighter(4, _char_name(match_data, 2), match_data)
	if p3 == null or p4 == null:
		print("[EMH] couldn't spawn P3/P4, staying 1v1")
		return

	var height = 0
	if match_data.has("char_height"):
		height = -int(match_data.char_height)
	var distance = int(game.char_distance)
	p3.set_pos(-distance - SPAWN_SPACING, height)
	p4.set_pos(distance + SPAWN_SPACING, height)
	p3.opponent = game.p2
	p4.opponent = game.p1
	p4.set_facing(-1)
	p3.update_data()
	p4.update_data()
	_skip_intro(p3)
	_skip_intro(p4)

	friendly_fire = bool(emh_data.get("friendly_fire", false))
	fighters = [game.p1, game.p2, p3, p4]
	extras = [p3, p4]
	_extra_pairs = []
	_collision_pairs = []
	for i in range(fighters.size()):
		for j in range(i + 1, fighters.size()):
			var a = fighters[i]
			var b = fighters[j]
			if not (a in extras or b in extras):
				continue  # P1-P2 is vanilla's own pair
			var enemies = _team(a) != _team(b)
			if enemies or friendly_fire:
				_extra_pairs.append([a, b])
			if enemies:
				_collision_pairs.append([a, b])

	# Replay tracks for the new fighters, so recording and playback don't
	# trip over missing ids.
	for n in [3, 4]:
		if not ReplayManager.frames.has(n):
			ReplayManager.frames[n] = {}

	emh_active = true
	_draw_extras()

	if game.is_ghost:
		# Ghosts mirror the real match: extras act only if they do there.
		var real = Global.current_game
		if is_instance_valid(real) and real != game and real.get("hooks") != null:
			for f in extras:
				var rf = real.objs_map.get(f.name) if real.objs_map is Dictionary else null
				if is_instance_valid(rf):
					f.dummy = rf.dummy
	else:
		var ui = _team_ui()
		if ui != null:
			var ready_ids = ui.setup(game, extras)
			for f in extras:
				f.dummy = not (f.id in ready_ids)
			print("[EMH] move panels ready for: %s" % str(ready_ids))


# Mirrors how vanilla start_game sets up p1/p2, for one extra fighter.
func _spawn_fighter(n, char_name, match_data):
	if not Global.name_paths.has(char_name):
		return null
	var f = load(Global.name_paths[char_name]).instance()
	f.connect("parried", game, "on_parry", [f])
	f.connect("clashed", game, "on_clash")
	f.connect("blocked_melee_attack", game, "on_block", [f])
	f.connect("action_selected", game, "on_player_acted", [f])
	f.connect("predicted", game, "on_prediction", [f])
	f.has_ceiling = game.has_ceiling
	f.ceiling_height = game.ceiling_height
	f.name = "P%d" % n

	# Vanilla seeds p1 with seed and p2 with seed + 1, so we continue the pattern.
	var rng_seed = hash(match_data.seed + (n - 1))
	f.logic_rng = BetterRng.new()
	f.logic_rng_static = BetterRng.new()
	f.logic_rng.seed = rng_seed
	f.logic_rng_seed = rng_seed
	f.logic_rng_static.seed = rng_seed
	f.logic_rng_static_seed = rng_seed

	f.id = n
	f.is_ghost = game.is_ghost
	f.set_gravity_modifier(game.global_gravity_modifier)
	for value in match_data:
		if f.get(value) != null:
			f.set(value, match_data[value])
	f.dummy = true

	game.get_node("Players").add_child(f)
	f.set_color(COLORS[n])
	f.init()
	f._fire_init_hook()
	f.gravity_enabled = game.gravity_enabled

	f.connect("undo", game, "set", ["undoing", true])
	f.connect("super_started", game, "_on_super_started", [f])
	f.connect("global_hitlag", game, "on_global_hitlag")
	game.connect_signals(f)
	game.objs_map[f.name] = f
	f.objs_map = game.objs_map
	f.stage_width = game.stage_width
	return f


# Character intros are choreographed for exactly two players. Miko's
# crossover intro with Vixen, for example, puts itself at absolute positions
# and waits for "the other player" to push it into the next stage. A teammate
# never gets pushed and stays stuck in the intro all match (busy every turn).
# So extras skip their intro and start standing (or falling, if the match
# starts in the air).
func _skip_intro(f):
	var sm = f.get("state_machine")
	if sm == null or not sm.get("states_map") is Dictionary:
		return
	var target = "Wait" if f.is_grounded() else "Fall"
	if not sm.states_map.has(target):
		target = "Wait"
	if not sm.states_map.has(target):
		return
	var current = f.current_state()
	if current != null and current.name == target:
		return
	f.change_state(target)


# --- per tick ---

func pre_tick():
	.pre_tick()
	if not emh_active:
		return
	if game.is_ghost and not _ghost_synced and game.current_tick >= 0:
		_sync_ghost()
	_retarget()


# Vanilla copy_to only copies p1/p2 into a fresh ghost game. The first time
# the ghost ticks after that copy, bring P3/P4 over from the real match too,
# plus each player's real target (vanilla doesn't copy `opponent`).
func _sync_ghost():
	_ghost_synced = true
	var real = Global.current_game
	if not is_instance_valid(real) or real == game:
		return
	var ui = _team_ui(false)
	for n in [3, 4]:
		var key = "P%d" % n
		var rf = real.objs_map.get(key)
		var gf = game.objs_map.get(key)
		if is_instance_valid(rf) and is_instance_valid(gf):
			rf.chara.copy_to(gf.chara)
			gf.update_data()
			rf.copy_to(gf)
			gf.hp = rf.hp
			# The move this player is hovering, same as main.gd does for p1/p2.
			if ui != null and ui.ghost_actions.has(n):
				var pick = ui.ghost_actions[n]
				gf.queued_action = pick.action
				gf.queued_data = pick.data
				gf.queued_extra = pick.extra
	for n in [1, 2, 3, 4]:
		var key = "P%d" % n
		var rf = real.objs_map.get(key)
		var gf = game.objs_map.get(key)
		if is_instance_valid(rf) and is_instance_valid(gf) and is_instance_valid(rf.opponent):
			var target = game.objs_map.get(rf.opponent.name)
			if is_instance_valid(target):
				gf.opponent = target


# Vanilla has just ticked p1/p2 and pushed them apart. Tick the extras at the
# same point, push enemies apart, then resolve every extra enemy pair's hits.
func pre_apply_hitboxes(players):
	.pre_apply_hitboxes(players)
	if not emh_active or _in_pair:
		return

	for f in extras:
		f.current_tick = game.current_tick
		f.lowest_tick = -1
	for f in extras:
		f.tick_before()
	for f in extras:
		f.update_advantage()
	for f in extras:
		f.tick()

	_update_downed()

	for pair in _collision_pairs:
		if not is_down(pair[0]) and not is_down(pair[1]):
			game.resolve_collisions(pair[0], pair[1])

	_protect_teammates_from_projectiles()

	_in_pair = true
	for pair in _extra_pairs:
		if not is_down(pair[0]) and not is_down(pair[1]):
			_apply_pair_hitboxes(pair[0], pair[1])
	_in_pair = false


func _apply_pair_hitboxes(a, b):
	# While this pair resolves, they're each other's opponent, so hit reactions
	# and knockback point the right way.
	var a_opp = a.opponent
	var b_opp = b.opponent
	a.opponent = b
	b.opponent = a
	game.apply_hitboxes([a, b])
	a.opponent = a_opp
	b.opponent = b_opp


# Vanilla only knows "my own projectile can't hit me". Mark every teammate as
# already hit on each active projectile hitbox, so team projectiles pass
# through. Vanilla does the same thing for some self-hits (see GrenadeDefault).
# Marks get cleared whenever a hitbox refreshes, so this runs every tick.
func _protect_teammates_from_projectiles():
	for object in game.active_objects:
		if not is_instance_valid(object) or object.disabled:
			continue
		if object.get("damages_own_team"):
			continue
		var owner_team = _team_of_id(object.id)
		if owner_team == 0:
			continue
		var hitboxes = object.get_active_hitboxes()
		if hitboxes.empty():
			continue
		for f in fighters:
			# Team damage on: only the owner is safe from its own projectiles
			# (same as vanilla). Off: the whole team is.
			if friendly_fire:
				if f.id != int(object.id):
					continue
			elif _team(f) != owner_team:
				continue
			for hitbox in hitboxes:
				if not (f.name in hitbox.hit_objects):
					hitbox.hit_objects.append(f.name)


# Vanilla show_state() only moves the sprites of p1, p2 and projectiles, so the
# extras would stay drawn at their spawn point while actually fighting
# somewhere else. show_state() runs right after each tick, so updating here
# keeps them in sync, in ghost games too.
func post_tick():
	.post_tick()
	if emh_active:
		_update_downed()
		_draw_extras()
		_hold_camera()


func _hold_camera():
	if game.is_ghost:
		return
	var camera = game.get("camera")
	if camera == null:
		return
	if _camera_focus == null or not is_instance_valid(_camera_focus):
		_camera_focus = load("res://EvenMoreHustlers/CameraFocus.gd").new()
		_camera_focus.name = "EMHCameraFocus"
		_camera_focus.hooks = self
		game.add_child(_camera_focus)
	if camera.focused_object == null:
		camera.focused_object = _camera_focus


func _draw_extras():
	for f in extras:
		if is_instance_valid(f):
			f.position = f.get_pos_visual()
			f.update()


func object_spawned(obj):
	.object_spawned(obj)
	if not emh_active:
		return
	# Vanilla's get_player() only knows ids 1 and 2.
	if obj.get("fighter_owner") == null and game.objs_map.has("P%d" % obj.id):
		obj.fighter_owner = game.objs_map["P%d" % obj.id]


# --- downed fighters and targeting ---

# A fighter at 0 HP is out until the match ends. Vanilla already keeps them
# lying in Knockdown forever (Knockdown goes endless at 0 HP). We also:
# - make them a dummy, so they never hold up a turn (their move panel
#   auto-continues, which vanilla does for dummies)
# - make them invulnerable every tick, so nobody can juggle the body
# - skip them in pushbox and hit resolution
# Based on HP only, so real, ghost and resim games always agree.
func is_down(f):
	return is_instance_valid(f) and f.hp <= 0


func team_down(team):
	var any = false
	for f in fighters:
		if _team(f) == team:
			any = true
			if not is_down(f):
				return false
	return any


func team_hp(team):
	var total = 0
	for f in fighters:
		if _team(f) == team and not is_down(f):
			total += int(f.hp)
	return total


func _update_downed():
	for f in fighters:
		if not is_down(f):
			continue
		f.dummy = true
		f.invulnerable = true
		var st = f.current_state()
		if st != null and f.is_grounded() and not (st.name in DOWN_STATES):
			if f.state_machine.states_map.has("Knockdown"):
				f.change_state("Knockdown")


# When a fighter's target goes down, it switches to the nearest living enemy
# (ties go to the lower player number). Runs in pre_tick of every game, so
# it happens on the same tick everywhere.
func _retarget():
	for f in fighters:
		if not is_instance_valid(f) or is_down(f):
			continue
		var current = f.opponent
		if is_instance_valid(current) and not is_down(current) and _team(current) != _team(f):
			continue
		var best = null
		var best_dist = 0
		for g in fighters:
			if g == f or is_down(g) or _team(g) == _team(f):
				continue
			var dist = abs(int(g.get_pos().x) - int(f.get_pos().x))
			if best == null or dist < best_dist:
				best = g
				best_dist = dist
		if best != null and best != current:
			f.opponent = best


# --- helpers ---

func _team(f):
	return _team_of_id(f.id)


func _team_of_id(id):
	var i = int(id) - 1
	if i < 0 or i >= teams.size():
		return 0
	return teams[i]


func _emh():
	return game.get_node_or_null("/root/ModLoader/EvenMoreHustlers")


# The P3/P4 move panel controller under /root/Main, created on first use.
func _team_ui(create=true):
	var main = game.get_node_or_null("/root/Main")
	if main == null:
		return null
	var ui = main.get_node_or_null("EMHTeamUI")
	if ui == null and create:
		ui = load("res://EvenMoreHustlers/TeamUI.gd").new()
		ui.name = "EMHTeamUI"
		main.add_child(ui)
	return ui


func _char_name(match_data, slot):
	if match_data.has("selected_characters") and match_data.selected_characters.has(slot):
		return str(match_data.selected_characters[slot].get("name", "?"))
	return "?"

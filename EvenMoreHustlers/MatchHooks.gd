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
# Targets: each fighter's `opponent` is its target. Players pick it per move
# (TeamUI writes it into the move's extra, _apply_picked_targets applies it),
# and when a target goes down _retarget picks the nearest living enemy.
#
# Hit resolution reuses vanilla: for every enemy pair that includes P3 or P4
# we call game.apply_hitboxes([a, b]) ourselves, right before vanilla resolves
# the P1-P2 pair. Hitboxes remember who they've hit (hit_objects), so running
# the projectile loop more than once per tick doesn't double-hit anyone.

# Marker so ModMain's self-check can tell this script is the live one.
var emh_live = true

const SPAWN_SPACING = 64
# Hitlag a move gives its own target in one go that counts as a cutscene.
# Vanilla hits top out at 25; Hope's Saiya Storm adds 74.
const CUTSCENE_HITLAG = 40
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
var _vanilla_pair = null   # P1-P2 binding while vanilla resolves their hits
var _ghost_synced = false
var _camera_focus = null
var _base_stances = {}     # id -> stance before init, see _skip_intro
var _cutscenes = []        # [{causer, victim, kind, state}], one per causer
var _freeze_streaks = {}   # "P1>P2" -> ticks in a row P1 topped up P2's hitlag
var _hitlag_snap = {}      # fighter name -> hitlag at the start of the tick
var _held = {}             # held fighter name -> its invulnerable flag before
var _held_marks = []       # [hitbox, name] "already hit" marks we added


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
	# The stance the character starts in before its intro state runs (intros
	# can switch it, e.g. Hope's Start state sets "Intro"), see _skip_intro.
	_base_stances[n] = str(f.get("stance"))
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
# starts in the air), back in the stance the intro would have left them in.
# Hope's intro sets stance "Intro" and only its last frame sets "Normal";
# skipping that left P3/P4 with just the few "any stance" moves.
func _skip_intro(f):
	var sm = f.get("state_machine")
	if sm == null or not sm.get("states_map") is Dictionary:
		return
	var target = "Wait" if f.is_grounded() else "Fall"
	if not sm.states_map.has(target):
		target = "Wait"
	if sm.states_map.has(target):
		var current = f.current_state()
		if current == null or current.name != target:
			f.change_state(target)
	var base_stance = _base_stances.get(int(f.id), "")
	if base_stance != "" and str(f.get("stance")) != base_stance:
		f.change_stance_to(base_stance)


# --- per tick ---

func pre_tick():
	.pre_tick()
	if not emh_active:
		return
	if game.is_ghost and not _ghost_synced and game.current_tick >= 0:
		_sync_ghost()
	_apply_picked_targets()
	_retarget()
	_hitlag_snap = _hitlag_snapshot()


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
	# The target each player has picked this turn but not committed yet, so
	# the preview shows the move going at the new target.
	if ui != null:
		for n in [1, 2, 3, 4]:
			var gf = game.objs_map.get("P%d" % n)
			var gt = game.objs_map.get("P%d" % ui.target_pick(n))
			if is_instance_valid(gf) and not _is_grappling(gf) and is_valid_target(gf, gt):
				gf.opponent = gt
	# A cutscene already playing in the real match keeps playing here.
	var real_hooks = real.get("hooks")
	if real_hooks == null or real_hooks.get("emh_active") != true:
		return
	_freeze_streaks = real_hooks._freeze_streaks.duplicate()
	_held = real_hooks._held.duplicate()
	_held_marks = _ghost_marks(real_hooks._held_marks)
	_cutscenes = []
	for c in real_hooks._cutscenes:
		if not is_instance_valid(c["causer"]) or not is_instance_valid(c["victim"]):
			continue
		var gc = game.objs_map.get(c["causer"].name)
		var gv = game.objs_map.get(c["victim"].name)
		if is_instance_valid(gc) and is_instance_valid(gv):
			_cutscenes.append({"causer": gc, "victim": gv, "kind": c["kind"], "state": c["state"]})


# Vanilla has just ticked p1/p2 and pushed them apart. Tick the extras at the
# same point, push enemies apart, then resolve every extra enemy pair's hits.
func pre_apply_hitboxes(players):
	.pre_apply_hitboxes(players)
	if not emh_active or _in_pair:
		return

	# Hitlag P1/P2 handed out while ticking (objects ticked here too).
	var added_main = _hitlag_added(_hitlag_snap, [game.p1, game.p2])
	var snap = _hitlag_snapshot()

	for f in extras:
		f.current_tick = game.current_tick
		f.lowest_tick = -1
	for f in extras:
		f.tick_before()
	for f in extras:
		f.update_advantage()
	for f in extras:
		f.tick()

	_track_cutscene([[[game.p1, game.p2], added_main], [extras, _hitlag_added(snap, extras)]])
	_hold_bystanders()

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

	# Vanilla resolves P1-P2 right after this hook. With manual targets P1 may
	# be aiming at P4 while P2 hits it, so bind P1<->P2 for that pass too.
	_vanilla_pair = null
	if not is_down(game.p1) and not is_down(game.p2):
		_vanilla_pair = _bind_pair(game.p1, game.p2)


func post_apply_hitboxes(players):
	.post_apply_hitboxes(players)
	if not emh_active or _in_pair or _vanilla_pair == null:
		return
	_unbind_pair(_vanilla_pair)
	_vanilla_pair = null


func _apply_pair_hitboxes(a, b):
	var bind = _bind_pair(a, b)
	game.apply_hitboxes([a, b])
	_unbind_pair(bind)


# While a pair resolves, they're each other's opponent, so hit reactions and
# knockback point the right way. Afterwards everyone goes back to their own
# target, unless a grab connected (or got teched): ThrowState and ThrowTech
# keep reading `opponent` for the rest of the throw, so the two stay locked
# onto each other.
func _bind_pair(a, b):
	var bind = {
		"a": a, "b": b,
		"a_opp": a.opponent, "b_opp": b.opponent,
		"a_throw": _queued_throw(a), "b_throw": _queued_throw(b),
	}
	a.opponent = b
	b.opponent = a
	return bind


func _unbind_pair(bind):
	var a = bind["a"]
	var b = bind["b"]
	var a_grabbed = bind["a_throw"] == "" and _queued_throw(a) != ""
	var b_grabbed = bind["b_throw"] == "" and _queued_throw(b) != ""
	if a_grabbed or b_grabbed:
		return
	a.opponent = bind["a_opp"]
	b.opponent = bind["b_opp"]


# Name of the throw (or throw tech) this fighter has queued for next tick,
# or "" if none.
func _queued_throw(f):
	var sm = f.get("state_machine")
	if sm == null or sm.queued_states.empty():
		return ""
	var state_name = str(sm.queued_states[-1])
	if state_name == "ThrowTech":
		return state_name
	var state = sm.states_map.get(state_name)
	if state != null and state is ThrowState:
		return state_name
	return ""


# Mid-throw (either side): retargeting now would make the throw move the
# wrong fighter.
func _is_grappling(f):
	var st = f.current_state()
	return st != null and (st is ThrowState or st.name == "Grabbed")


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


# --- cutscenes ---

# Cinematic moves freeze their target by piling hitlag on `opponent`:
# Hope's Saiya Storm adds 74 at once, the Angry Kame finisher 600, and time
# stops top it up by 1 every tick. They only know about one opponent, so in
# 2v2 everyone else kept fighting through the cinematic (opening turns every
# few ticks, and Hope's projectile freeze stranded their projectiles: P3's
# Kamehameha ended before its frozen beam ever fired). So while a fighter
# freezes its target like that, the bystanders and their projectiles are
# held too. Ordinary hits don't count: their hitlag comes from hit
# resolution, which happens after we measure.
#
# Several can run at once (one per causer). Nobody who is ulting gets held:
# with all four ulting together, the ult whose freeze happens to fire first
# used to hold everyone else's ult mid-startup and win for free. Now each
# ult only freezes what its own character freezes (its target), same as a
# 1v1, and EMH holds just the fighters doing neither.
#
# Starts on either:
#   "dump": CUTSCENE_HITLAG+ added at once
#   "stop": hitlag added three ticks in a row (a time stop; vanilla only ever
#           adds a little to itself, once or twice)
# and lasts for the rest of that move: over once the causer leaves that
# state, is free to act, or goes down. So the Angry Kame beam after the time
# stop is held too. A freeze that's still going when the causer changes
# state (a time stop spanning moves) carries on with the new state.
#
# Held fighters can't be hit, and their own hitboxes and projectiles can't
# hit anyone, so nobody gets free damage on someone who can't move.

func _hitlag_snapshot():
	var snap = {}
	for f in fighters:
		if is_instance_valid(f):
			snap[f.name] = int(f.hitlag_ticks)
	return snap


# Hitlag added to each fighter since `snap`. Fighters in `ticked` counted
# their own hitlag down by one in between.
func _hitlag_added(snap, ticked):
	var added = {}
	for f in fighters:
		if not is_instance_valid(f) or not snap.has(f.name):
			continue
		var expected = int(snap[f.name])
		if f in ticked and expected > 0:
			expected -= 1
		var amount = int(f.hitlag_ticks) - expected
		if amount > 0:
			added[f.name] = amount
	return added


# windows: [[fighters that ticked, hitlag added meanwhile], ...]
func _track_cutscene(windows):
	var topped = {}
	var freezing = {}  # pairs that froze their target this tick
	for w in windows:
		var added = w[1]
		for victim_name in added:
			var victim = game.objs_map.get(victim_name)
			var causer = _freeze_causer(victim, w[0])
			if causer == null:
				continue
			var key = "%s>%s" % [causer.name, victim.name]
			topped[key] = true
			if int(added[victim_name]) >= CUTSCENE_HITLAG:
				freezing[key] = true
				_start_cutscene(causer, victim, "dump")
			elif int(_freeze_streaks.get(key, 0)) >= 2:
				freezing[key] = true
				_start_cutscene(causer, victim, "stop")
	var streaks = {}
	for key in topped:
		streaks[key] = int(_freeze_streaks.get(key, 0)) + 1
	_freeze_streaks = streaks
	var still = []
	for cs in _cutscenes:
		if not _cutscene_over(cs):
			still.append(cs)
			continue
		var c = cs["causer"]
		var v = cs["victim"]
		if is_instance_valid(c) and is_instance_valid(v) and not is_down(c) \
				and freezing.has("%s>%s" % [c.name, v.name]):
			cs["state"] = _state_name(c)
			still.append(cs)
		elif not game.is_ghost and not ReplayManager.resimulating:
			print("[EMH] cutscene over @%d: %s" % [game.current_tick, c.name if is_instance_valid(c) else "?"])
	_cutscenes = still


# Who froze `victim`: a fighter that ticked in the same window and is aiming
# at it. A throw's release hit isn't a cutscene.
func _freeze_causer(victim, ticked):
	if not is_instance_valid(victim):
		return null
	var best = null
	for f in ticked:
		if not is_instance_valid(f) or f == victim or is_down(f) or f.opponent != victim:
			continue
		if _is_grappling(f):
			continue
		if best == null or (int(best.hitlag_ticks) > 0 and int(f.hitlag_ticks) == 0):
			best = f
	return best


func _start_cutscene(causer, victim, kind):
	for cs in _cutscenes:
		if cs["causer"] != causer:
			continue
		if cs["victim"] != victim or kind == "dump":
			cs["victim"] = victim
			cs["kind"] = kind
			cs["state"] = _state_name(causer)
		return
	_cutscenes.append({"causer": causer, "victim": victim, "kind": kind, "state": _state_name(causer)})
	if not game.is_ghost and not ReplayManager.resimulating:
		print("[EMH] cutscene @%d: %s froze %s (%s, %s)" % [
			game.current_tick, causer.name, victim.name, _state_name(causer), kind])


# The move that started this cutscene is over.
func _cutscene_over(cs):
	var c = cs["causer"]
	var v = cs["victim"]
	if not is_instance_valid(c) or not is_instance_valid(v) or is_down(c):
		return true
	if c.state_interruptable:
		return true
	return _state_name(c) != cs["state"]


# Mid-super: the current move has a super level (Saiya Storm 4, Angry Kame 5,
# Delta's Transform 6).
func _is_ulting(f):
	var st = f.current_state()
	if st == null:
		return false
	var level = st.get("super_level_")
	return level != null and int(level) > 0


# Bystanders sit in hitlag (kept at 2+ so it never runs out mid-cutscene,
# which would let a hit-cancel window open a turn), and so do their
# projectiles. They pick up again a tick after the cutscene ends.
# While held they're invulnerable, and every hitbox they or their projectiles
# have out is marked as having hit everyone already. Those marks are taken
# off again next tick (and re-added if still held), so nothing sticks once
# the cutscene ends.
func _hold_bystanders():
	_clear_held_marks()
	var held_now = {}
	var held_ids = []
	if not _cutscenes.empty():
		var involved = {}
		for cs in _cutscenes:
			for f in [cs["causer"], cs["victim"]]:
				if is_instance_valid(f):
					involved[f.name] = true
		for f in fighters:
			if not is_instance_valid(f) or is_down(f):
				continue
			if involved.has(f.name) or _is_ulting(f):
				continue
			if not _held.has(f.name):
				_held[f.name] = bool(f.invulnerable)
			held_now[f.name] = true
			held_ids.append(int(f.id))
			var lag = int(f.hitlag_ticks) + 1
			f.hitlag_ticks = lag if lag >= 2 else 2
			f.invulnerable = true
	# Give back invulnerability to anyone no longer held.
	for held_name in _held.keys():
		if held_now.has(held_name):
			continue
		var f = game.objs_map.get(held_name)
		if is_instance_valid(f) and not is_down(f):
			f.invulnerable = _held[held_name]
		_held.erase(held_name)
	if held_ids.empty():
		return
	var everyone = []
	for f in fighters:
		if is_instance_valid(f):
			everyone.append(f.name)
	for f in fighters:
		if is_instance_valid(f) and held_now.has(f.name):
			_mark_hit(f.get_active_hitboxes(), everyone)
	for object in game.active_objects:
		if is_instance_valid(object) and not object.disabled and int(object.id) in held_ids:
			object.hitlag_ticks = int(object.hitlag_ticks) + 1
			_mark_hit(object.get_active_hitboxes(), everyone)


func _mark_hit(hitboxes, names):
	for hitbox in hitboxes:
		for n in names:
			if not (n in hitbox.hit_objects):
				hitbox.hit_objects.append(n)
				_held_marks.append([hitbox, n])


func _clear_held_marks():
	for mark in _held_marks:
		if is_instance_valid(mark[0]):
			mark[0].hit_objects.erase(mark[1])
	_held_marks = []


# The real match's marks, pointed at the ghost's copies of those hitboxes
# (copy_to copies hit_objects along, so the ghost has to clear them too).
func _ghost_marks(real_marks):
	var marks = []
	for mark in real_marks:
		var hitbox = mark[0]
		if not is_instance_valid(hitbox):
			continue
		var owner = hitbox.get("host")
		if not is_instance_valid(owner):
			continue
		# Spawned objects are keyed by obj_name, fighters by name ("P3").
		var ghost_owner = null
		if owner.get("obj_name"):
			ghost_owner = game.objs_map.get(str(owner.obj_name))
		if not is_instance_valid(ghost_owner):
			ghost_owner = game.objs_map.get(owner.name)
		if not is_instance_valid(ghost_owner):
			continue
		var i = owner.hitboxes.find(hitbox)
		if i >= 0 and i < ghost_owner.hitboxes.size():
			marks.append([ghost_owner.hitboxes[i], mark[1]])
	return marks


func _state_name(f):
	var st = f.current_state()
	return str(st.name) if st != null else ""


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


# Who `f` may aim at: any living enemy, or with team damage on, any living
# fighter but itself.
func is_valid_target(f, t):
	if not is_instance_valid(f) or not is_instance_valid(t) or t == f or is_down(t):
		return false
	if not (t in fighters):
		return false
	return friendly_fire or _team(t) != _team(f)


# Manual targeting. The move panel adds the picked target to the move's
# `extra` ("emh_target": player number) when it locks in. extra is part of
# the recorded input, so replays, undo resims and (later) online all see the
# same pick. Applied right before the move starts, so the move itself (homing,
# teleports, facing) already goes at the new target.
func _apply_picked_targets():
	var tick = game.current_tick + 1  # vanilla bumps current_tick after pre_tick
	for f in fighters:
		if not is_instance_valid(f) or is_down(f) or _is_grappling(f):
			continue
		var extra = _upcoming_extra(f, tick)
		if not extra is Dictionary or not extra.has("emh_target"):
			continue
		var target = game.objs_map.get("P%d" % int(extra["emh_target"]))
		if is_valid_target(f, target):
			f.opponent = target


# The extra this fighter's tick_before is about to process, picked the same
# way vanilla picks it (live input, replay input, then the buffer).
func _upcoming_extra(f, tick):
	var extra = f.queued_extra
	if ReplayManager.playback:
		extra = null
		var frames = ReplayManager.frames.get(f.id)
		if frames is Dictionary and frames.has(tick):
			var input = frames[tick]
			if input is Dictionary:
				extra = input.get("extra")
	if f.use_buffer and f.buffered_input is Dictionary and f.buffered_input.has("extra"):
		extra = f.buffered_input["extra"]
	return extra


# When a fighter's target goes down, it switches to the nearest living enemy
# (ties go to the lower player number). Runs in pre_tick of every game, so
# it happens on the same tick everywhere.
func _retarget():
	for f in fighters:
		if not is_instance_valid(f) or is_down(f):
			continue
		var current = f.opponent
		if is_valid_target(f, current) or _is_grappling(f):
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

extends Node

# Move panels and HUD slots for P3/P4. Lives under /root/Main as "EMHTeamUI"
# and is created by MatchHooks the first time an EMH match starts.
#
# Panels: P3ActionButtons sits next to P1ActionButtons (left side, team 1)
# and P4ActionButtons next to P2ActionButtons (right side, team 2). Each side
# shows one teammate's panel at a time:
#   - when you lock in, the side switches to your teammate if they still need
#     to pick
#   - Q swaps the left side, E swaps the right side (or click the swap buttons)
#
# Targets: next to each swap button sits a target button for the fighter
# whose panel is showing. A (left) / D (right) or a click cycles through the living
# enemies. The pick goes into the move's `extra` as "emh_target" when it
# locks in; MatchHooks applies it inside the sim, so replays and undo agree.
#
# HUD slots: modded characters look up their own UI by player number
# (P3Portrait, P3HealthBar, ...). We add hidden, script-less copies of every
# P1/P2 HUD node renamed to P3/P4, so those lookups find something instead of
# crashing. The real P3/P4 HUD comes with the UI design pass.

const PANEL_SCENE = "res://ui/ActionSelector/ActionButtons.tscn"
const SWAP_KEYS = {1: KEY_Q, 2: KEY_E}
const TARGET_KEYS = {1: KEY_A, 2: KEY_D}
const SWAP_ANCHOR_X = 320  # screen center in the game's 640x360 space
const SWAP_Y = 262

var main = null
var game = null
var panels = {}            # id (1-4) -> ActionButtons
var shown = {1: 1, 2: 2}   # side -> id whose panel is visible
var ghost_actions = {}     # id -> {action, data, extra}
var picks = {}             # id -> picked target id, for the open turn

var _turn_tick = -9999
var _turn_open = false
var _layer = null
var _swap_buttons = {}
var _target_buttons = {}
var _nodes_built = false


func _ready():
	main = get_parent()


# --- one-time additions to the Main scene ---

func ensure_nodes():
	if _nodes_built:
		return panels.has(3) and panels.has(4)
	_nodes_built = true
	var p1_panel = main.get_node_or_null("%P1ActionButtons")
	var p2_panel = main.get_node_or_null("%P2ActionButtons")
	if p1_panel == null or p2_panel == null:
		print("[EMH] couldn't find the vanilla move panels")
		return false
	panels[1] = p1_panel
	panels[2] = p2_panel
	var p3_panel = _make_panel(3, p1_panel, p2_panel)
	var p4_panel = _make_panel(4, p2_panel, p1_panel)
	if p3_panel != null:
		panels[3] = p3_panel
	if p4_panel != null:
		panels[4] = p4_panel
	for n in panels:
		panels[n].connect("turn_ended", self, "_on_turn_ended", [n])
		panels[n].connect("action_selected", self, "_on_panel_action_selected", [n])
	for n in [3, 4]:
		if panels.has(n):
			panels[n].connect("action_clicked", self, "_on_extra_action_clicked", [n])
	_make_hud_placeholders()
	_build_swap_buttons()
	return panels.has(3) and panels.has(4)


func _make_panel(n, beside, opponent_panel):
	var scene = load(PANEL_SCENE)
	if scene == null:
		return null
	var panel = scene.instance()
	panel.name = "P%dActionButtons" % n
	# Same side as the teammate's panel, so it lays out the same way.
	panel.player_id = beside.player_id
	panel.opponent_action_buttons_path = beside.opponent_action_buttons_path
	panel.rect_min_size = beside.rect_min_size
	panel.size_flags_horizontal = beside.size_flags_horizontal
	panel.size_flags_vertical = beside.size_flags_vertical
	beside.get_parent().add_child_below_node(beside, panel)
	panel.owner = main
	panel.unique_name_in_owner = true
	panel.opposite_buttons = opponent_panel
	panel.hide()
	return panel


func _make_hud_placeholders():
	var hud = main.get_node_or_null("HudLayer")
	if hud != null:
		_scan_for_player_nodes(hud)
	var game_ui = main.get_node_or_null("UILayer/GameUI")
	if game_ui != null:
		_scan_for_player_nodes(game_ui)
	var ui_layer = main.get_node_or_null("UILayer")
	if ui_layer != null:
		for child in ui_layer.get_children():
			if _is_player_node(child):
				_add_placeholder(child)


func _is_player_node(node):
	var node_name = String(node.name)
	return (node_name.begins_with("P1") or node_name.begins_with("P2")) and not node_name.ends_with("ActionButtons")


func _scan_for_player_nodes(node):
	for child in node.get_children():
		var child_name = String(child.name)
		if child_name.ends_with("ActionButtons"):
			continue
		if _is_player_node(child):
			_add_placeholder(child)
		else:
			_scan_for_player_nodes(child)


func _add_placeholder(node):
	var parent = node.get_parent()
	var new_name = _renamed(String(node.name))
	if parent.has_node(new_name):
		return
	var copy = node.duplicate(0)  # no scripts, signals or groups
	_rename_tree(copy)
	if copy is CanvasItem:
		copy.visible = false
	parent.add_child_below_node(node, copy)
	_own_tree(copy)


func _renamed(node_name):
	if node_name.begins_with("P1"):
		return "P3" + node_name.substr(2)
	if node_name.begins_with("P2"):
		return "P4" + node_name.substr(2)
	return node_name


func _rename_tree(node):
	node.name = _renamed(String(node.name))
	for child in node.get_children():
		_rename_tree(child)


func _own_tree(node):
	var node_name = String(node.name)
	# Only P3/P4-named nodes may claim a unique name; anything else would
	# collide with the original's.
	if not (node_name.begins_with("P3") or node_name.begins_with("P4")):
		node.unique_name_in_owner = false
	node.owner = main
	for child in node.get_children():
		_own_tree(child)


func _build_swap_buttons():
	_layer = CanvasLayer.new()
	_layer.layer = 100
	_layer.name = "EMHSwapLayer"
	add_child(_layer)
	var game_theme = load("res://theme.tres")
	for side in [1, 2]:
		_swap_buttons[side] = _make_button(game_theme, "toggle_side", side)
		_target_buttons[side] = _make_button(game_theme, "cycle_target", side)


func _make_button(game_theme, method, side):
	var button = Button.new()
	button.theme = game_theme  # the game's pixel font, crisp at native size
	button.focus_mode = Control.FOCUS_NONE
	button.connect("pressed", self, method, [side])
	button.hide()
	_layer.add_child(button)
	return button


# --- per match ---

# Called by MatchHooks when a real (non-ghost) EMH match starts. Returns the
# ids whose panels are ready; fighters without one stay dummies.
func setup(game_, extras):
	game = game_
	var ready_ids = []
	if not ensure_nodes():
		return ready_ids
	for f in extras:
		var n = f.id
		if not panels.has(n):
			continue
		# Without our GameExt live, get_player(3/4) is null and init would crash.
		if game.get_player(n) != f:
			print("[EMH] P%d has no move panel (game script not repaired)" % n)
			continue
		panels[n].init(game, n)
		if panels[n].get("fighter") == f:
			ready_ids.append(n)
		else:
			print("[EMH] P%d move panel failed to set up" % n)
	if not game.is_connected("player_actionable", self, "_on_player_actionable"):
		game.connect("player_actionable", self, "_on_player_actionable")
	if not game.is_connected("simulation_continue", self, "_on_simulation_continue"):
		game.connect("simulation_continue", self, "_on_simulation_continue")
	ghost_actions.clear()
	picks.clear()
	_turn_tick = -9999
	_turn_open = false
	shown = {1: 1, 2: 2}
	for n in [3, 4]:
		if panels.has(n):
			panels[n].hide()
	return ready_ids


func is_emh_match():
	return is_instance_valid(game) and game.get("hooks") != null and game.hooks.get("emh_active") == true


func _on_player_actionable():
	while is_instance_valid(game) and !game.game_paused:
		yield(get_tree(), "idle_frame")
	if not is_emh_match():
		return
	# Vanilla can announce the same turn twice; only open it once.
	if _turn_tick == game.current_tick:
		return
	_turn_tick = game.current_tick
	# Let vanilla activate P1/P2 first.
	yield(get_tree(), "idle_frame")
	if not is_emh_match():
		return
	for n in [3, 4]:
		var panel = panels.get(n)
		if panel == null:
			continue
		var f = panel.get("fighter")
		if is_instance_valid(f) and not f.dummy:
			panel.activate()
	shown = {1: 1, 2: 2}
	# A downed P1/P2 auto-continues the moment its panel opens (vanilla does
	# that for dummies), so start that side on the teammate instead.
	for side in [1, 2]:
		var primary = panels.get(side)
		var mate = panels.get(side + 2)
		if primary == null or mate == null:
			continue
		var primary_fighter = primary.get("fighter")
		var primary_done = not primary.get("active") or (is_instance_valid(primary_fighter) and primary_fighter.dummy)
		if primary_done and mate.get("active"):
			shown[side] = side + 2
	_reset_picks()
	_turn_open = true
	_refresh_visibility()


func _on_simulation_continue():
	ghost_actions.clear()
	# Every pick was already written into its move when it locked in.
	picks.clear()
	if _turn_open:
		_turn_open = false
		_update_swap_buttons()


func _on_turn_ended(n):
	if not is_emh_match() or not _turn_open:
		return
	var side = 1 if n % 2 == 1 else 2
	var mate = n + 2 if n <= 2 else n - 2
	var mate_panel = panels.get(mate)
	if mate_panel != null and mate_panel.get("active") and not mate_panel.get("locked_in"):
		var f = mate_panel.get("fighter")
		if is_instance_valid(f) and not f.dummy:
			shown[side] = mate
	_refresh_visibility()


# A panel is "out" when its fighter has no turns: downed (dummy) or never got
# a working panel. Out panels are never shown, so nobody can pick a move for
# a body on the floor.
func _is_out(n):
	var panel = panels.get(n)
	if panel == null:
		return true
	var f = panel.get("fighter")
	return not is_instance_valid(f) or f.dummy


func toggle_side(side):
	if not _turn_open:
		return
	var target = side + 2 if shown[side] == side else side
	if _is_out(target):
		return
	shown[side] = target
	_refresh_visibility()


func _refresh_visibility():
	if not _turn_open:
		_update_swap_buttons()
		return
	for side in [1, 2]:
		var primary = panels.get(side)
		var mate = panels.get(side + 2)
		if primary == null:
			continue
		# Never leave a downed fighter's panel up if the teammate can play.
		if _is_out(shown[side]):
			var other = side + 2 if shown[side] == side else side
			if not _is_out(other):
				shown[side] = other
		if shown[side] == side or mate == null:
			if mate != null:
				mate.hide()
			primary.show()
		else:
			primary.hide()
			mate.show()
	_update_swap_buttons()


func _update_swap_buttons():
	for side in [1, 2]:
		var button = _swap_buttons.get(side)
		if button == null:
			continue
		var usable = _turn_open and not _is_out(side) and not _is_out(side + 2)
		button.visible = usable
		if not usable:
			continue
		var a = side
		var b = side + 2
		var key = "Q" if side == 1 else "E"
		var text = "%s  %s / %s" % [key, _tab_label(a), _tab_label(b)]
		if button.text != text:
			button.text = text
			button.rect_size = button.get_combined_minimum_size()
	_update_target_buttons()
	_layout_buttons()


# One row just above the Lock In buttons, growing outwards from the middle:
#   [A target][Q swap] | [E swap][D target]
# The Lock In column moves with the panel's height (a busy panel is short),
# so the row follows the shown panels' Lock In button.
func _layout_buttons():
	var row_h = 0
	for side in [1, 2]:
		for button in [_swap_buttons.get(side), _target_buttons.get(side)]:
			if button != null and button.visible:
				row_h = max(row_h, button.rect_size.y)
	if row_h == 0:
		return
	var y = SWAP_Y
	var lock_top = _lock_in_top()
	if lock_top != null:
		y = lock_top - row_h - 2
	for side in [1, 2]:
		var x = SWAP_ANCHOR_X - 2 if side == 1 else SWAP_ANCHOR_X + 2
		for button in [_swap_buttons.get(side), _target_buttons.get(side)]:
			if button == null or not button.visible:
				continue
			if side == 1:
				x -= button.rect_size.x
				button.rect_position = Vector2(x, y)
				x -= 2
			else:
				button.rect_position = Vector2(x, y)
				x += button.rect_size.x + 2


# Top edge of the highest Lock In button among the shown panels, or null.
func _lock_in_top():
	var top = null
	for side in [1, 2]:
		var panel = panels.get(shown.get(side, side))
		if panel == null or not panel.is_visible_in_tree():
			continue
		var lock_in = panel.get_node_or_null("%SelectButton")
		if lock_in == null or not lock_in.is_visible_in_tree():
			continue
		var y = lock_in.get_global_rect().position.y
		if top == null or y < top:
			top = y
	return top


func _tab_label(n):
	var label = "P%d" % n
	if shown.get(1 if n % 2 == 1 else 2) == n:
		label = "[" + label + "]"
	var panel = panels.get(n)
	if panel != null and panel.get("locked_in"):
		label += "*"
	return label


func _input(event):
	if not _turn_open:
		return
	if event is InputEventKey and event.pressed and not event.echo:
		for side in SWAP_KEYS:
			if event.scancode == SWAP_KEYS[side]:
				toggle_side(side)
				get_tree().set_input_as_handled()
			elif event.scancode == TARGET_KEYS[side]:
				cycle_target(side)
				get_tree().set_input_as_handled()


func _process(_delta):
	# Lock-in state changes outside our signals (e.g. via the Space shortcut),
	# so keep the swap button labels fresh while a turn is open.
	if _turn_open:
		_update_swap_buttons()


# --- targets ---

# Each turn starts with every fighter's pick on its current target.
func _reset_picks():
	picks.clear()
	for n in panels:
		var f = panels[n].get("fighter")
		if is_instance_valid(f) and is_instance_valid(f.opponent):
			picks[n] = int(f.opponent.id)


# The target fighter n has picked this turn, or 0. Ghost games read this so
# the preview already goes at the new target.
func target_pick(n):
	if not _turn_open:
		return 0
	return int(picks.get(n, 0))


# Living fighters that fighter n may aim at, in player order.
func _target_options(n):
	var options = []
	if not is_emh_match():
		return options
	var f = game.get_player(n)
	for g in game.hooks.fighters:
		if game.hooks.is_valid_target(f, g):
			options.append(int(g.id))
	return options


# Can fighter n still change target this turn? Not once locked in, and not
# while busy (mid-move): a throw in progress, for one, keeps its target.
func _can_retarget(n):
	var panel = panels.get(n)
	if not _turn_open or panel == null or _is_out(n):
		return false
	if not panel.get("active") or panel.get("locked_in"):
		return false
	var f = panel.get("fighter")
	return is_instance_valid(f) and not f.busy_interrupt


func cycle_target(side):
	var n = shown.get(side, side)
	if not _can_retarget(n):
		return
	var options = _target_options(n)
	if options.size() < 2:
		return
	var i = options.find(int(picks.get(n, 0)))
	picks[n] = options[(i + 1) % options.size()]
	_update_target_buttons()
	_layout_buttons()
	if main != null and main.has_method("start_ghost"):
		main.start_ghost()


# Lock-in: write the pick into the move's extra. The fighter holds the same
# dictionary (and online would send it right after), so this is the input
# that gets recorded.
func _on_panel_action_selected(_action, _data, extra, n):
	if not is_emh_match() or not extra is Dictionary:
		return
	if picks.has(n):
		extra["emh_target"] = int(picks[n])


func _update_target_buttons():
	for side in [1, 2]:
		var button = _target_buttons.get(side)
		if button == null:
			continue
		var n = shown.get(side, side)
		var pick = int(picks.get(n, 0))
		var usable = _turn_open and not _is_out(n) and pick > 0
		button.visible = usable
		if not usable:
			continue
		button.disabled = not _can_retarget(n) or _target_options(n).size() < 2
		var key = "A" if side == 1 else "D"
		var text = "%s  P%d > P%d" % [key, n, pick]
		if button.text != text:
			button.text = text
			button.rect_size = button.get_combined_minimum_size()


# --- ghost (prediction) ---

func _on_extra_action_clicked(action, data, extra, n):
	ghost_actions[n] = {"action": action, "data": data, "extra": extra}
	if main != null and main.has_method("start_ghost"):
		main.start_ghost()

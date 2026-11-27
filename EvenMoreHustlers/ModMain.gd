extends Node

# Even More Hustlers — entry point. ModLoader calls _init(modLoader) once at boot.
#
# Load order: priority -1000 in _metadata makes us load early, but some mods
# load even earlier and make Godot preload Game.tscn, which freezes an old copy
# of GameHooks.gd into the match scene. _on_node_added repairs that per match.
#
# Version lock: the mod only switches itself on for game versions we've tested.
#
# Dev controls (until we have real UI):
#   F8  toggles 2v2 for the next singleplayer match.

const MOD_NAME = "EvenMoreHustlers"
const MOD_VERSION = "0.3.0"
const TESTED_VERSIONS = ["1.10.0"]
const TOGGLE_KEY = KEY_F8

# "off" = vanilla 1v1, "teams" = 2v2
var mode = "off"
var enabled = false

var _checked_hooks = false
var _logged_game_repair = false
var _overlay_label = null


func _init(modLoader):
	name = MOD_NAME
	var base = Global.current_base_version()
	if not (base in TESTED_VERSIONS):
		_log("game version %s isn't tested yet (tested: %s), staying disabled"
				% [base, str(TESTED_VERSIONS)])
		return

	modLoader.installScriptExtension("res://EvenMoreHustlers/MatchHooks.gd")
	modLoader.installScriptExtension("res://EvenMoreHustlers/GameExt.gd")

	enabled = true
	_log("v%s loaded on game version %s" % [MOD_VERSION, base])


func _ready():
	if not enabled:
		return
	get_tree().connect("node_added", self, "_on_node_added")
	_build_overlay()


func _input(event):
	if not enabled:
		return
	if event is InputEventKey and event.pressed and not event.echo and event.scancode == TOGGLE_KEY:
		mode = "off" if mode == "teams" else "teams"
		_log("mode -> %s (applies to the next singleplayer match)" % mode)


func is_teams_mode():
	return enabled and mode == "teams"


# --- overlay ---

func _build_overlay():
	var layer = CanvasLayer.new()
	layer.layer = 128
	layer.name = "EMHOverlay"
	add_child(layer)
	_overlay_label = Label.new()
	# The game renders at 640x360, so the default font is huge. Half size, on
	# the left edge between the HP bars and the DI wheel.
	_overlay_label.rect_scale = Vector2(0.5, 0.5)
	_overlay_label.rect_position = Vector2(3, 112)
	_overlay_label.add_color_override("font_color_shadow", Color(0, 0, 0, 0.8))
	_overlay_label.add_constant_override("shadow_offset_x", 1)
	_overlay_label.add_constant_override("shadow_offset_y", 1)
	layer.add_child(_overlay_label)


func _process(_delta):
	if _overlay_label == null:
		return
	var text = ""
	if mode == "teams":
		text = "EMH: 2v2 ON (F8)"
		_overlay_label.add_color_override("font_color", Color("8ad0ff"))
	else:
		text = "EMH: 1v1 (F8 = 2v2)"
		_overlay_label.add_color_override("font_color", Color(1, 1, 1, 0.45))
	var game = Global.current_game
	if is_instance_valid(game) and game.objs_map is Dictionary and game.objs_map.has("P3"):
		for n in [3, 4]:
			var f = game.objs_map.get("P%d" % n)
			if is_instance_valid(f):
				text += "\nP%d  HP %d" % [n, f.hp]
	_overlay_label.text = text


# --- hooks repair ---

# res://GameHooks.gd always points at the newest chain (vanilla + every mod's
# extension, ours included). When a match's Hooks node enters the tree on a
# stale copy, swap it onto that chain before the match touches it. This also
# fixes it for every other mod that extends GameHooks.gd.
func _on_node_added(node):
	# Online and spectated matches stay exactly vanilla: the other side might
	# not have this mod, and swapping scripts there could desync other mods.
	if Network.multiplayer_active or SteamLobby.get("SPECTATING") == true:
		return
	if node.has_method("start_game") and node.get("is_ghost") != null:
		_repair_game_script(node)
		return
	if node.name != "Hooks":
		return
	var parent = node.get_parent()
	if parent == null or not parent.has_method("start_game"):
		return
	var current_hooks = load("res://GameHooks.gd")
	var repaired = false
	if node.get_script() != current_hooks:
		node.set_script(current_hooks)
		repaired = true
	if _checked_hooks:
		return
	_checked_hooks = true
	if node.get("emh_live") == true:
		_log("self-check OK: match hooks are live" + (" (repaired stale scene)" if repaired else ""))
	else:
		_log("self-check FAILED: match hooks still aren't ours after repair")


# Same stale-scene problem for the Game node itself: it may be running an old
# copy of game.gd without our GameExt. Swap it onto the current chain, keeping
# every script variable (scene exports like stage_width, and is_ghost for
# ghost games, are already set at this point). Only done when a 2v2 match is
# coming or running, so plain 1v1 stays untouched.
func _repair_game_script(node):
	if not _wants_game_repair():
		return
	var current = load("res://game.gd")
	if node.get_script() == current:
		return
	var saved = {}
	for prop in node.get_property_list():
		if prop.usage & PROPERTY_USAGE_SCRIPT_VARIABLE:
			saved[prop.name] = node.get(prop.name)
	node.set_script(current)
	for key in saved:
		node.set(key, saved[key])
	if not _logged_game_repair:
		_logged_game_repair = true
		_log("repaired stale game script (logged once)")


func _wants_game_repair():
	if is_teams_mode():
		return true
	var real = Global.current_game
	if is_instance_valid(real) and real.get("hooks") != null:
		return real.hooks.get("emh_active") == true
	return false


static func _log(msg):
	print("[EMH] " + str(msg))

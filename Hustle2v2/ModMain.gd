extends Node

# Hustle 2v2 — entry point. ModLoader calls _init(modLoader) once at boot.
#
# Load order: priority -1000 in _metadata makes us load before other mods.
# That matters because any mod that extends main.gd makes Godot preload
# Game.tscn, which locks in whatever GameHooks.gd / game.gd scripts exist at
# that moment. If we install our extensions after that, the live match never
# sees them. Install order inside this file matters for the same reason:
# game-side scripts first, main.gd last.
#
# Version lock: the mod only switches itself on for game versions we've tested.

const MOD_NAME = "Hustle2v2"
const MOD_VERSION = "0.1.1"
const TESTED_VERSIONS = ["1.10.0"]

var enabled = false
var _checked_hooks = false


func _init(modLoader):
	name = MOD_NAME
	var base = Global.current_base_version()
	if not (base in TESTED_VERSIONS):
		_log("game version %s isn't tested yet (tested: %s), staying disabled"
				% [base, str(TESTED_VERSIONS)])
		return

	modLoader.installScriptExtension("res://Hustle2v2/TeamGameHooks.gd")

	enabled = true
	_log("v%s loaded on game version %s" % [MOD_VERSION, base])


func _ready():
	if not enabled:
		return
	get_tree().connect("node_added", self, "_on_node_added")


# Self-check: the first time a match's Hooks node appears, confirm it's running
# our script. If not, some mod loaded Game.tscn before us and we say so.
func _on_node_added(node):
	if _checked_hooks or node.name != "Hooks":
		return
	var parent = node.get_parent()
	if parent == null or not parent.has_method("start_game"):
		return
	_checked_hooks = true
	if node.get("hustle2v2_live") == true:
		_log("self-check OK: match hooks are live")
	else:
		_log("self-check FAILED: match hooks aren't ours, another mod loaded Game.tscn first")


static func _log(msg):
	print("[Hustle2v2] " + str(msg))

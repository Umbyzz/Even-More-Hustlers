extends Node

# Even More Hustlers — entry point. ModLoader calls _init(modLoader) once at boot.
#
# Load order: priority -1000 in _metadata makes us load before other mods.
# That matters because any mod that extends main.gd makes Godot preload
# Game.tscn, which locks in whatever GameHooks.gd / game.gd scripts exist at
# that moment. If we install our extensions after that, the live match never
# sees them. Install order inside this file matters for the same reason:
# game-side scripts first, main.gd last.
#
# Version lock: the mod only switches itself on for game versions we've tested.

const MOD_NAME = "EvenMoreHustlers"
const MOD_VERSION = "0.1.3"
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

	modLoader.installScriptExtension("res://EvenMoreHustlers/MatchHooks.gd")

	enabled = true
	_log("v%s loaded on game version %s" % [MOD_VERSION, base])


func _ready():
	if not enabled:
		return
	get_tree().connect("node_added", self, "_on_node_added")


# Hooks repair. Some mods make Godot preload Game.tscn before we've installed
# our extensions, which freezes an old copy of GameHooks.gd into the match
# scene. res://GameHooks.gd itself always points at the newest chain (vanilla +
# every mod's extension, ours included), so when a match's Hooks node enters
# the tree we swap it onto that chain before the match touches it. This also
# fixes it for every other mod that extends GameHooks.gd.
func _on_node_added(node):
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


static func _log(msg):
	print("[EMH] " + str(msg))

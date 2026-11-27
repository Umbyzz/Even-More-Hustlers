extends Node

# Hustle 2v2 — entry point. ModLoader calls _init(modLoader) once at boot.
#
# Version lock: the mod only switches itself on for game versions we've tested.
# On anything else it stays off and says so in the log, instead of half-working
# and desyncing after a game update.

const MOD_NAME = "Hustle2v2"
const MOD_VERSION = "0.1.0"
const TESTED_VERSIONS = ["1.10.0"]

var enabled = false


func _init(modLoader):
	name = MOD_NAME
	var base = Global.current_base_version()
	if not (base in TESTED_VERSIONS):
		_log("game version %s isn't tested yet (tested: %s), staying disabled" % [base, str(TESTED_VERSIONS)])
		return

	modLoader.installScriptExtension("res://Hustle2v2/TeamGameHooks.gd")

	enabled = true
	_log("v%s loaded on game version %s" % [MOD_VERSION, base])


static func _log(msg):
	print("[Hustle2v2] " + str(msg))

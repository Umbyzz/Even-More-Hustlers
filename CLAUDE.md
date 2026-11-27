# Even More Hustlers: notes for Claude

A 2-4 player mod (FFA + teams, local and later online) for Your Only Move Is
HUSTLE (YOMIH), game version 1.10.0, Godot 3.5.1 (GDScript 1, not Godot 4).
Owner: Umby. Read DESIGN.md first: it has the architecture, lessons learned,
known issues and milestones. Keep it up to date when something changes.

## Layout

- `EvenMoreHustlers/` is the mod. It's zipped as-is into the mods folder.
  - `ModMain.gd`: entry point, version lock, dev overlay, F8/F7 toggles,
    stale-script repair for Game and Hooks nodes.
  - `MatchHooks.gd` extends `res://GameHooks.gd`: spawns P3/P4, ticks them,
    resolves extra hit pairs, downed fighters, retargeting, ghost sync,
    camera focus.
  - `GameExt.gd` extends `res://game.gd`: `get_player(3/4)`, turn logic for
    four fighters, team KO / winner, per-turn debug log.
  - `TeamUI.gd`: P3/P4 move panels, swap logic (Q/E), target picker (A/D),
    hidden P3/P4 HUD node copies for modded characters.
  - `CameraFocus.gd`: camera target = middle of living fighters.
- `tools/replay_dump.py`: decode a `.replay` (`--turns` for a per-turn table).
- `build.ps1` (Windows, `-Deploy` copies to the mods folder) / `build.sh`.

## Umby's machine

- Game: `M:\SteamLibrary\steamapps\common\YourOnlyMoveIsHUSTLE` (mods in `mods\`)
- Logs: `%APPDATA%\YourOnlyMoveIsHUSTLE\logs\godot.log` (previous runs are
  rotated to `godot_<date>.log`, only 5 kept)
- Replays: `%APPDATA%\YourOnlyMoveIsHUSTLE\replay\`
- Workshop mods: `M:\SteamLibrary\steamapps\workshop\content\2212330\<id>\*.zip`
- Reference source clone: `M:\Github\hustle-ref` (shallow, read-only).
- `git` isn't on PATH; GitHub Desktop's copy works:
  `%LOCALAPPDATA%\GitHubDesktop\app-<version>\resources\app\git\cmd\git.exe`.
- Python 3.12 with gdtoolkit 3 is installed (`gdparse` needs
  `setuptools<81` for `pkg_resources`).
- Umby runs ~190 mods. When something breaks, check whether it's ours by
  grepping the log for `[EMH]` and for errors mentioning `EvenMoreHustlers`.

## Test loop

1. Edit, then `build.ps1 -Deploy`.
2. Umby restarts the game (mods only load at startup), presses F8 for 2v2,
   plays a match, saves the replay (Esc → save replay).
3. Read the log: `[EMH] turn @<tick> free: [...] | not free: ...` lines show
   who opened each turn, everyone's target (`P1>P4`) and the state/HP of
   everyone else.
4. `python tools/replay_dump.py <replay> --turns` shows every player's
   picked move per turn.

## Reference source

Ivy's game source is public at github.com/uzkbwza/hustle (all rights
reserved). Clone it somewhere outside this repo to read it; never copy it in
or commit it. The live netcode autoloads are `cl_port/Network.gd` and
`cl_port/SteamLobby.gd`, not the root ones.

## Rules

- Only ship our own scripts that extend the game's. Never ship game files or
  a `.pck`.
- Never extend `Network.gd` (ModLoader blocks it on purpose). Online play goes
  through our own Steam P2P channel later.
- `_metadata` stays `client_side: true`. EMH must not touch online or
  spectated matches.
- The sim must stay deterministic. Anything that affects gameplay runs inside
  hooks/ticks (real game, ghost games and undo resims all run it), and is
  driven by `match_data.emh` or sim state, never by UI state or wall-clock.
- Hooks fire in ghost games and resims too. Check `game.is_ghost` and
  `ReplayManager.resimulating`/`playback` before doing side effects.
- GDScript 3 gotchas: no `"x".join()`, use `PoolStringArray(arr).join("x")`.
  `yield` instead of `await`. Overridden functions call the parent with
  `.func_name()`.
- Modded characters often hardcode `id == 1/2` or look up `%P{id}...` UI
  nodes. Prefer giving them what they expect over special-casing them.
- No syntax checker ships with the game. `pip install "gdtoolkit==3.*"` then
  `gdparse EvenMoreHustlers/*.gd` catches parse errors before a test round.

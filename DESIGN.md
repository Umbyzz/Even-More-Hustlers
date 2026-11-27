# Hustle 2v2: technical design

Working notes for the Hustle 2v2 mod for Your Only Move Is HUSTLE (game v1.10.0).
Reference source: github.com/uzkbwza/hustle (Ivy's repo, all rights reserved).
We read it to understand the game. We only ship our own scripts that extend it.

## Ground rules

- Ship a normal ModLoader zip with only our own code. Never ship game files or a
  replacement `.pck`.
- Never touch `Network.gd`. ModLoader blocks extending it on purpose, and vanilla
  online play stays untouched.
- **Version lock.** `ModMain.TESTED_VERSIONS` keeps the mod off on any game
  version we haven't tested.
- Must work alongside big mod lists. Test with Umby's ~190 mods, and with only
  Hustle 2v2 enabled when we need to isolate a bug.

## Lessons learned so far

- **Stale scene problem.** Mods that extend `main.gd` make Godot preload
  `Game.tscn`, and that locks in whatever `GameHooks.gd` / `game.gd` scripts
  exist at that moment. Even with priority -1000, around 7 mods load before us.
  The fix in ModMain: on `node_added`, swap the Hooks node onto the current
  `load("res://GameHooks.gd")` chain. **The same problem will hit our `game.gd`
  extension.** The Game node has exported values (`char_distance`,
  `stage_width`, `time`), so a script swap there must copy properties across.
- **Live autoloads are `res://cl_port/Network.gd` and
  `res://cl_port/SteamLobby.gd`**, not the root `Network.gd` / `SteamLobby.gd`.
  Read the cl_port versions before doing any online work.
- **Hooks also fire during replays and resims.** A replay re-runs
  `start_game` and simulates instantly. Anything with side effects has to check
  `ReplayManager.resimulating` / `ReplayManager.playback`. Ghost (prediction)
  games fire hooks too, so check `game.is_ghost`.
- The game is deterministic: fixed-point math, and per-player RNG seeded from
  `match_data.seed`. Extra fighters need their own seeds (`seed + 2`, `seed + 3`).

## How the engine is built (1v1 assumptions)

| Area | Where | 1v1 assumption |
|---|---|---|
| Spawning | `game.start_game` | Builds exactly `p1`, `p2`, sets `p1.opponent = p2`, `objs_map = {P1, P2}` |
| Tick | `game.tick` | Ticks `players[0]` and `players[1]` from `resolve_port_priority()` |
| Turns | `game.process_tick`, `is_waiting_on_player` | Game pauses when p1 or p2 is `state_interruptable`. The other then gets a turn too, or is marked `busy_interrupt` |
| Pushboxes | `resolve_collisions(p1, p2)` | One pair |
| Hits | `apply_hitboxes(players)` | `players[0]` vs `players[1]` for melee, trades, throws and clashes |
| Projectiles | `apply_hitboxes`, object loop | Own-team skip is by `object.id == 1/2`; `opp_id = (id % 2) + 1` |
| Ghosts | `copy_to(game)` | Copies p1/p2 and objects into the prediction game |
| Game end | `should_game_end` | `p1.hp <= 0 or p2.hp <= 0` |
| Replays | `ReplayManager.frames[1/2]` | Two input tracks |
| UI | `main.gd`, `ui/HUD/HudLayer.gd` (about 100 p1/p2 refs), P1/P2 ActionButtons | Two move panels, two HUD sides |

Character code goes through `fighter.opponent` / `get_opponent()` (157 refs).
Projectiles resolve their opponent through `creator.get_opponent()`, so changing
a fighter's `opponent` also redirects its projectiles.

## Core approach

**Teams.** P1 and P3 are team A, P2 and P4 are team B. `p1` and `p2` stay as
the "primary" fighters so vanilla and mod code that only knows p1/p2 keeps
working. A `fighters` array holds all four, and each fighter gets a `team`
field.

**Dynamic opponent.** At the start of every turn, each fighter's `opponent`
gets set to its target: the nearest living enemy, or a manual pick that's sent
with the action data so every client agrees. Every vanilla and modded move then
keeps working without changes.

**Pair-wise resolution.** We reuse the vanilla two-body logic per enemy pair
instead of rewriting it:
- pushboxes: enemy pairs only, teammates pass through each other
- hits: run the vanilla pair logic for each enemy pair (A1-B1, A1-B2, A2-B1,
  A2-B2), with `opponent` temporarily bound to the pair being resolved. That
  fixes the MultiHustle "grab hits a non-target" class of bugs.
- projectiles: the own-team check uses team instead of `id`

**Turns.** When any fighter becomes actionable, every fighter gets a turn,
using vanilla's own rule: the others either act, or get marked
`busy_interrupt` and keep doing what they were doing.

**Win.** A team loses when both its fighters are at 0 HP. A downed fighter
stays out for the rest of the match.

## Milestones

1. **Skeleton** (done in v0.1.2): loads, version lock, hooks self-check.
2. **4 on screen:** spawn P3/P4 as teammates mirroring P1/P2's characters.
   They tick, can be hit by enemies, teammates don't collide. They're dummies
   for now (no turns yet).
3. **Turns for 4:** all four can act. Hotseat UI: the P1 panel serves team A
   and the P2 panel serves team B, with a switch for which fighter is being
   controlled.
4. **Targeting, ghosts and win condition:** dynamic opponent, ghost
   predictions for all four, team KO.
5. **Character select for 4 slots.**
6. **UI design pass with Umby:** HP bars, HUD, the 4 move panels.
7. **Online:** our own Steam P2P channel. Every client runs the match locally
   as "singleplayer" and the four players' actions are synced each turn, plus
   a desync checker (state hash per turn).
8. **Polish:** replays with 4 tracks, compat testing with popular character mods.

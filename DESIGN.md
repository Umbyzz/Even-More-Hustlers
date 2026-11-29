# Even More Hustlers: technical design

Working notes for Even More Hustlers, a 2-4 player mod for Your Only Move Is
HUSTLE (game v1.10.0). Modes: free-for-all (2-4 players) and teams (2v2, later
maybe 1v2).
Reference source: github.com/uzkbwza/hustle (Ivy's repo, all rights reserved).
We read it to understand the game. We only ship our own scripts that extend it.

## Ground rules

- Ship a normal ModLoader zip with only our own code. Never ship game files or a
  replacement `.pck`.
- Never touch `Network.gd`. ModLoader blocks extending it on purpose, and vanilla
  online play stays untouched.
- **Client-side flag.** `_metadata` has `client_side: true`, so the game
  doesn't require opponents to have the mod for normal online play. EMH never
  activates in online or spectated matches, and the hooks repair is skipped
  there too. When online 2v2 lands, our own lobby flow has to check that
  every player in the match has a matching EMH version.
- **Version lock.** `ModMain.TESTED_VERSIONS` keeps the mod off on any game
  version we haven't tested.
- Must work alongside big mod lists. Test with Umby's ~190 mods, and with only
  Even More Hustlers enabled when we need to isolate a bug.

## Lessons learned so far

- **Stale scene problem.** Mods that extend `main.gd` make Godot preload
  `Game.tscn`, and that locks in whatever `GameHooks.gd` / `game.gd` scripts
  exist at that moment. Even with priority -1000, around 7 mods load before us.
  The fix in ModMain: on `node_added`, swap the Hooks node onto the current
  `load("res://GameHooks.gd")` chain. **The same problem will hit our `game.gd`
  extension.** The Game node has exported values (`char_distance`,
  `stage_width`, `time`), so a script swap there must copy properties across.
- **Only p1/p2/projectiles get drawn.** `game.show_state()` only moves the
  sprites of p1, p2 and active objects. Extra fighters need their
  `position = get_pos_visual()` set by us each tick (done in `post_tick`).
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

**Fighters and teams.** A match has 2-4 fighters (P1-P4). Every fighter has a
`team` number, and "enemy" always means "different team":
- **FFA:** every fighter has their own team (1, 2, 3, 4)
- **Teams 2v2:** P1 + P3 are team 1, P2 + P4 are team 2

`p1` and `p2` stay as the "primary" fighters so vanilla and mod code that only
knows p1/p2 keeps working. A `fighters` array holds everyone.

**Dynamic opponent.** At the start of every turn, each fighter's `opponent`
gets set to its target: the nearest living enemy (in FFA that's anyone), or a manual pick that's sent
with the action data so every client agrees. Every vanilla and modded move then
keeps working without changes.

**Pair-wise resolution.** We reuse the vanilla two-body logic per enemy pair
instead of rewriting it:
- pushboxes: enemy pairs only, teammates pass through each other
- hits: run the vanilla pair logic for each enemy pair (2v2 has 4 pairs, a
  4-player FFA has 6), with `opponent` temporarily bound to the pair being
  resolved. That
  fixes the MultiHustle "grab hits a non-target" class of bugs.
- projectiles: the own-team check uses team instead of `id`

**Manual targeting** (v0.5.0). Homing projectiles and teleport moves aim at
`opponent`, so letting a player pick their target (instead of nearest enemy)
redirects those moves for free. How it works:
- UI: a target button next to each side's swap button ("A  P1 > P2", D on
  the right), in one row that sits just above the shown panels' Lock In
  button (it moves with the panel's height). Click or A/D cycles through the living enemies of whoever's panel
  is showing. Disabled once locked in or while busy (mid-move).
- On lock-in TeamUI writes `extra["emh_target"] = <player number>` into the
  move's `extra` dict. The fighter holds that same dict, vanilla records it
  in `ReplayManager.frames`, and online would send it, so replays and undo
  get the pick for free. Vanilla ignores unknown extra keys.
- MatchHooks `_apply_picked_targets` (pre_tick) reads the extra the fighter
  is about to process (live `queued_extra`, the replay frame at
  `current_tick + 1` in playback, or the buffer) and sets `opponent`, so the
  move starts already aimed at the new target. Invalid picks (downed, self,
  teammate with team damage off) are ignored.
- Ghosts use the not-yet-committed pick from TeamUI (`target_pick`), so the
  preview goes at the new target. Changing target restarts the ghost.
- Grabs: after any pair resolves, if a throw or throw tech got queued, the
  two stay each other's `opponent` (ThrowState reads it for the whole
  throw). Nobody retargets mid-throw (`_is_grappling`). Vanilla's own P1-P2
  pass is bound P1<->P2 the same way, since P1 may be aiming at P4.
Umby will collect example characters/moves to test with.

**Cutscenes** (v0.5.1). Cinematic moves freeze their target by piling
hitlag on `opponent`. MatchHooks measures hitlag handed out while fighters
tick (pre_tick → pre_apply_hitboxes for P1/P2, around the extras' ticks for
P3/P4). Hit resolution happens outside that window, so ordinary hits never
count. If a fighter gives its target 40+ at once ("dump", vanilla hits top
out at 25), or tops it up 3 ticks in a row ("stop", a time stop), every
other living fighter and their projectiles are held in hitlag for the rest
of that move: until the causer leaves that state, is free to act, or goes
down (a freeze still running at a state change carries on). So Hope's
Angry Kame beam after its time-stop charge is held too (Umby's call: keeps
it fair). Held fighters are invulnerable, and their own hitboxes and
projectiles get temporary "already hit everyone" marks, cleared and
re-added each tick, so nobody hits or gets hit while they can't move.
Ghosts copy the running cutscenes, the held flags and the marks. The log
prints `[EMH] cutscene @tick: P1 froze P2 ...` and `cutscene over @tick: P1`.

v0.5.2: several cutscenes can run at once (one per causer), and nobody
who is ulting (current state has `super_level_ > 0`) gets held. Found with
all four ulting on the same turn: Hope's Saiya Storm freezes at frame 11,
Delta's Transform only around frame 22, so the storm held both Transforms
mid-startup and won for free (and P1/P3 storming together held each other,
or flip-flopped every tick with two Angry Kames). Now each ult only freezes
what its own character freezes (its target), same as a 1v1; EMH only holds
fighters who are neither in a cutscene nor ulting.

**Turns.** When any fighter becomes actionable, every fighter gets a turn,
using vanilla's own rule: the others either act, or get marked
`busy_interrupt` and keep doing what they were doing.

**Win.** Last team standing wins. A team is out when all its fighters are at
0 HP, and a downed fighter stays out for the rest of the match. FFA is the
same rule with one fighter per team.

## Mod character compatibility

Checked against Captain (`_FuriousCaptain`) and Hope (`_Goku`):
- **Targeting through `opponent` works.** Captain's Siren Call teleports
  behind `host.opponent`. Hope's Ki Blast, Blast Volley and Ki Control home
  in on `get_opponent()` during Saiya Storm. Dynamic/manual targeting
  redirects all of these for free.
- **UI lookups by player number.** Mod characters grab their UI by name:
  - Captain: `get_node("/root/Main/%P" + str(id) + "ActionButtons").buttons`
    to swap button icons mid-fight. Null for P3, so it crashes.
  - Captain and Hope: `/root/Main/HudLayer/HudLayer/VBoxContainer/TopBar/P{id}Portrait`,
    plus `%P1Portrait`/`%P2Portrait`. Hope sets `portrait.texture` when HP
    changes, so it would crash as P3/P4 too.
  - Lots of `if id == 1 / if id == 2` branches. P3/P4 just skip those, which
    is mostly harmless (portrait swaps, intros).
- **Intros are choreographed for two players.** Miko's crossover intro with
  Vixen uses absolute positions and waits for "the other player" to push it
  into the next stage. A teammate copy never gets pushed and stays stuck in
  the intro all match (busy every turn, Burst-only panel). Extras now skip
  their intro and start in Wait/Fall. P1/P2 still play theirs, and extras
  can't open a turn before the first tick vanilla opened one
  (`match_data.emh.first_turn_tick`), so the intro always finishes first.
- **Intros can switch stance.** Hope's Start state has
  `change_stance_to = "Intro"` and only its last frame sets `"Normal"`.
  Most states default to `allowed_stances_string = "Normal"`, so an extra
  that skipped its intro only had the few "All" moves. `_skip_intro` now
  restores the stance the fighter had before `init()`.
- **Cutscenes freeze only `opponent`.** Hope's Saiya Storm adds 74 hitlag
  to `opponent` (and freezes every projectile), the Angry Kame finisher
  600, and its time stops add +1 per tick. Bystanders kept acting and
  opening turns, and P3's Kamehameha ended while its beam was still frozen
  (Kame Fire's `_exit` disables the beam). Fix: see "Cutscenes" below.
- **Requirement:** P3/P4 UI must exist under the same names and node types
  vanilla uses for P1/P2: `%P3ActionButtons` (a real, initialized
  ActionButtons with `.buttons`), `TopBar/P3Portrait` + `%P3Portrait`, and
  likely `%P3HealthBar` etc. Even before the HUD design pass, the P3/P4
  nodes need to exist (hidden is fine).

## Ideas parked for later

- Hotseat with 4 fighters is chaotic for one person. An option to hand P3/P4
  (or any slot) to an AI would help solo testing and casual play. Umby
  already runs the Combat AI mod, which could be worth looking at.

## UI notes (for the design pass)

Umby's direction, based on DBFZ and 2XKO:
- **Stacked HP bars per side.** One teammate is "expanded" with the full
  YOMIH stack: HP, super meter, burst, air options, and the character's own
  extra UI (`player_extra_params_scene`, e.g. NinjaExtra, CowboyExtra). The
  other gets a compact bar underneath.
- **Swap button** flips which teammate is expanded.
- Compact bars have to stay readable next to characters with big custom UI
  (mod characters especially), so the compact version is HP plus the bare
  minimum.
- FFA reuses the same expanded/compact component.

- Vanilla detail: when a match ends, each character's extra UI moves down
  under the character, while Free Cancels and Air Options stay at the HP bar.
- Online: a separate **multi-challenge** button in the Steam lobby, so the
  normal 1v1 challenge stays untouched. The lobby's match list will need to
  show up to 4 names.

Vanilla HUD lives in `ui/HUD/HudLayer.gd`. It's hardwired to p1/p2 (health,
trail, ghost health, burst, super, combo counter, air options, sadness,
brace, initiative, and P1/P2 ActionButtons).

## Known issues (current build)

- Projectile-vs-projectile clashes use vanilla's `(id % 2) + 1` rule, so some
  cross-team clashes involving P3/P4 objects are one-sided.
- Combo counters/resets still follow vanilla's P1-P2 logic.
- Two attackers on one target each keep their own combo scaling, so 2-on-1
  juggles can go very long. Not planned for now: vanilla's DI already flings
  you further the longer a combo runs (Umby's call).
- No in-world marker for who's targeting whom yet; only the target buttons
  and the ghost preview show it.
- Freezes from simultaneous cutscenes on the same target add up (both
  Hopes storming P2 on the same tick gave it 148 hitlag instead of 74). A
  cap (wait only as long as the longest) was considered and parked: all
  four ulting together is rare (Umby's call).
- Replays saved from a 2v2 match will play wrong for people without the mod.
- **Mod characters that look up their own UI by player number crash as
  P3/P4.** Example: Captain asks for `/root/Main/%P3ActionButtons`, which
  doesn't exist yet. Fix: P3/P4 get real ActionButtons panels and
  `game.get_player(3/4)` works (milestone 3).
- No HUD for P3/P4 yet.
- Camera zoom doesn't widen for spread-out fighters yet. The dev overlay (top-left) shows their HP.

## Milestones

1. **Skeleton** (done): loads, version lock, hooks self-check and repair.
2. **4 on screen** (done, v0.2.1): F8 toggles 2v2 for the next
   singleplayer match. P3/P4 spawn copying P1/P2's characters as dummies (no
   turns yet). They tick, take hits from enemies, and pass through teammates.
   Mode is stored in `match_data.emh`, so ghosts, undo and replays rebuild the
   same match.
3. **Turns for everyone** (v0.3.1, testing; v0.3.0 confirmed all four controllable): `GameExt.gd` extends game.gd
   (`get_player(3/4)`, waiting on P3/P4, opening a turn for all four with
   vanilla's busy rule). `TeamUI.gd` adds real `%P3ActionButtons` /
   `%P4ActionButtons` panels next to P1's/P2's, auto-swaps to the teammate
   after a lock-in, Q/E (or the swap buttons) flip each side manually, and
   hidden script-less P3/P4 copies of every P1/P2 HUD node so modded
   characters' lookups don't crash. The Game node gets the same stale-script
   repair as Hooks (script variables copied across), only for EMH matches.
4. **Targeting, ghosts and win condition** (v0.4.0, testing):
   - Downed fighters (0 HP) stay lying in vanilla's endless Knockdown, become
     dummies (panel auto-continues), are invulnerable, and are skipped in
     pushbox and hit resolution.
   - The match ends when a whole team is down, or on time (more total team
     HP wins). `end_game` is fed the team result through a temporary p1/p2
     HP swap.
   - Targets: P1<->P2, P3->P2, P4->P1 at start. When your target goes down
     you switch to the nearest living enemy (in pre_tick, deterministic).
     Ghosts copy each player's real target.
   - Team damage (friendly fire) toggle, F7, stored in
     `match_data.emh.friendly_fire`. On: teammate pairs resolve hits too and
     only the owner is safe from its own projectiles. Teammates never push
     each other either way.
   - v0.4.2: a downed fighter's panel is never shown (the swap used to bring
     a dead P2's panel back, letting you pick TechRoll for a body). Downed
     fighters on the ground are forced back into Knockdown if they ever end
     up in another state. The camera follows the middle of every living
     fighter (via `camera.focused_object` = CameraFocus when nothing else
     holds focus).
   - v0.5.0 (testing): manual target picker (see Core approach). Grabs keep
     the thrower and victim locked onto each other, which fixes grabs
     animating against the wrong fighter. The per-turn log shows targets
     (`P1>P4`), and `replay_dump.py --turns` shows picks (`Move>P4`).
   - v0.5.1 (testing): extras start in their normal stance (full move list
     on turn one), cutscenes hold everyone else for the whole move, held
     fighters can't hit or be hit (fixes P3's Kamehameha during P1's Saiya
     Storm), swap + target buttons moved off Lock In.
     Replays saved on v0.5.0 won't play back the same.
   - Team-aware combo scaling: dropped for now (vanilla DI handles long
     combos).
5. **Modes and character select:** FFA vs teams, 2-4 players, a pick for every
   slot.
6. **UI design pass with Umby:** HP bars, HUD, the move panels.
7. **Online:** our own Steam P2P channel. Every client runs the match locally
   as "singleplayer" and all players' actions are synced each turn, plus a
   desync checker (state hash per turn).
8. **Polish:** replays with up to 4 tracks, compat testing with popular
   character mods.

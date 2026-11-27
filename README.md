# Even More Hustlers

A mod for [Your Only Move Is HUSTLE](https://store.steampowered.com/app/2212330/) that adds 2-4 player matches: free-for-all and teams (2v2), locally and online.

**Status:** early development. Local 2v2 works in singleplayer (hotseat). See [DESIGN.md](DESIGN.md) for the plan and milestones.

## Controls (dev builds)

- **F8**: toggle 2v2 for the next singleplayer match
- **F7**: toggle team damage (friendly fire) for the next match
- **Q / E**: swap the left / right move panel between teammates (P1/P3, P2/P4). Locking in also switches to your teammate automatically.

## Install (dev builds)

1. Run `build.ps1` on Windows (`-Deploy` also copies it into the game's mods folder) or `./build.sh`. Either creates `dist/EvenMoreHustlers.zip`.
2. Put the zip, still zipped, in `<game folder>/mods/`.
3. Launch the game with mods enabled. The log is at `%APPDATA%\YourOnlyMoveIsHUSTLE\logs\godot.log`. Look for `[EMH]` lines.

Works on game version 1.10.0 only. The mod disables itself on untested versions.

## Notes

This repo only contains our own scripts, which extend the game's through the official ModLoader. It doesn't include any of the game's code or assets.

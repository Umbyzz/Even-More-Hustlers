# Even More Hustlers

A mod for [Your Only Move Is HUSTLE](https://store.steampowered.com/app/2212330/) that adds 2-4 player matches: free-for-all and teams (2v2), locally and online.

**Status:** early development. The mod loads and hooks into matches, but there's no multi-fighter gameplay yet. See [DESIGN.md](DESIGN.md) for the plan and milestones.

## Install (dev builds)

1. Run `./build.sh`. It creates `dist/EvenMoreHustlers.zip`.
2. Put the zip, still zipped, in `<game folder>/mods/`.
3. Launch the game with mods enabled. The log is at `%APPDATA%\YourOnlyMoveIsHUSTLE\logs\godot.log`. Look for `[EMH]` lines.

Works on game version 1.10.0 only. The mod disables itself on untested versions.

## Notes

This repo only contains our own scripts, which extend the game's through the official ModLoader. It doesn't include any of the game's code or assets.

# Spyro Reignited Co-op

A couch co-op mod for **Spyro Reignited Trilogy** (PC, Steam), built on [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) Lua. A second player joins with their own Spyro, and a shared camera keeps both on screen. Online P2P co-op over Steam is planned.

> Work in progress. Couch co-op is playable. See [Status](#status) for what works and what hasn't been tested yet.

## What it does

- **Second player**: auto-joins with its own Spyro (same character class as player 1), controlled by its own controller.
- **Input split**: player 1 on keyboard + mouse, player 2 on the first gamepad (F9 toggles; with two pads, turn F9 off).
- **Shared camera**: turns on when player 2 joins. It frames both Spyros, zooms out as they spread apart, and either player can orbit it. When nobody turns the camera it slowly follows the way the Spyros are running.
- **Boundary**: the Spyros can't get more than about 16 m apart. At the edge you can't move further out, but you can still move sideways or back.
- **Leash**: if player 2 falls far behind, falls off the map or gets left behind by a portal, they're teleported next to player 1.
- **Respawn**: if player 2 dies (drowning, pits), they come back next to player 1. When player 1 dies, the game respawns them as usual and player 2 follows.
- **Pause**: only player 1 can pause (Esc). Player 2's Start/View buttons are switched off while they're in, because the game's menus only answer player 1.
- **Camera tilt behind walls**: when a wall hides a Spyro from the camera, the camera tilts to look from higher up.

## Requirements

- Spyro Reignited Trilogy on Steam (Unreal Engine 4.19).
- [UE4SS v4.0.0](https://github.com/UE4SS-RE/RE-UE4SS/releases) (`UE4SS_v4.0.0.zip`).
- An Xbox-compatible controller for player 2. Bluetooth pads can fall asleep: wake the pad before the game starts.

## Install

1. **UE4SS**: extract `UE4SS_v4.0.0.zip` into `<game>\Falcon\Binaries\Win64\`, so that `dwmapi.dll` and the `ue4ss\` folder sit next to `Spyro-Win64-Shipping.exe`.
2. **UE4SS settings**: in `Win64\ue4ss\UE4SS-settings.ini`, set:
   ```ini
   [EngineVersionOverride]
   MajorVersion = 4
   MinorVersion = 19

   [General]
   EnableHotReloadSystem = 1

   [Debug]
   ConsoleEnabled = 1
   ```
   The engine override is needed: this game's exe isn't detected on its own. The console and hot reload are for development.
3. **The mod**: download `SpyroCoop-<version>.zip` from [Releases](https://github.com/flxppr/spyro-reignited-coop/releases) (or clone this repo), extract it, and run the install script from that folder. It copies `mods\SpyroCoop` into `ue4ss\Mods\` and adds `SpyroCoop : 1` to `mods.txt`:
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\install.ps1
   ```
   If your game isn't at `D:\SteamLibrary\steamapps\common\Spyro Reignited Trilogy`, add `-GameDir "<your game folder>"`.
   To install by hand instead, copy the `mods\SpyroCoop` folder into `<game>\Falcon\Binaries\Win64\ue4ss\Mods\` and add the line `SpyroCoop : 1` to `ue4ss\Mods\mods.txt`, above the `Keybinds` line.
4. Start the game. Player 2 joins on their own a few seconds after player 1 is in a level.

To remove the mod, delete `ue4ss\Mods\SpyroCoop` (or set it to `0` in `mods.txt`). To remove UE4SS too, delete `dwmapi.dll` and the `ue4ss` folder.

## Keys

| Key | What it does |
|---|---|
| F2 | Shared camera on/off (it turns on by itself when player 2 joins) |
| F5 | Player 2 joins (after F8) |
| F8 | Player 2 leaves (auto-join stays off until F5) |
| F7 | Teleport player 2 next to player 1 |
| F9 | Input mode: keyboard + pad (on) or two pads (off) |
| F11 | Unstick: unpause, give input back to the game, hide the cursor |
| F6 | Discovery: log class names, cameras and the game mode |
| F3 | Input probe: log every input event and raw pad state |
| F4 | Death probe: log death-related events |
| Ctrl+R | Reload all UE4SS mods (hot reload) |

## Settings

All tuning lives in tables at the top of [`mods/SpyroCoop/Scripts/main.lua`](mods/SpyroCoop/Scripts/main.lua):

- `CONFIG`: auto-join, input mode, leash distances, respawn timing.
- `TETHER`: the boundary (`MAX_SEP`, in Unreal units; 100 = 1 m).
- `CAM`: camera distance and zoom, tilt, turn speed, inversion, auto-follow and the tilt when a wall hides a Spyro.

Edit the file in this repo, run `install.ps1` again, then press Ctrl+R in game.

## Developing

- **Log**: `<game>\Falcon\Binaries\Win64\ue4ss\UE4SS.log`. Every mod line starts with `[SpyroCoop]`.
- **Syntax check** before installing (block and bracket balance, no Lua needed):
  ```powershell
  python tools\luacheck.py mods\SpyroCoop\Scripts\main.lua
  ```
  It should print `block depth at EOF: 0` and all brackets `0`.
- **Rules learned the hard way** (details in [PLAN.md](PLAN.md)):
  - Calling a method on a null UObject crashes the game natively, and `pcall` can't catch it. Always check `valid(obj)` first.
  - Never use `LoopAsync`. Lua running on another thread at the same time as game-thread Lua corrupted state and crashed the game. Use `LoopInGameThreadWithDelay` / `LoopInGameThreadAfterFrames`.
  - Don't save `main.lua` with PowerShell's `Set-Content -Encoding utf8`: it adds a byte-order mark.
  - Per-frame game functions (`IsDead`, `ConditionallyDieOnUpdate`, `CheckFloorCanDamage`) are too hot to hook.

[PLAN.md](PLAN.md) has the full findings (class names, how death, menus, input and the camera work in this game), the online design and the milestones.

## Status

| Feature | State |
|---|---|
| Second player joins, spawns, is controlled by the pad | Works |
| Leash (distance, falls, portals) | Works |
| Player 1 death recovery | Works |
| Player 2 can't pause; Esc pause and resume | Works |
| Shared camera, turns on with player 2 | Works |
| Boundary at ~16 m | Works |
| Camera auto-follow | Not tested yet |
| Camera tilt when a wall hides a Spyro | Not tested yet |
| Outline of a Spyro behind a wall | Not possible yet: the game has no effect that can draw it. It needs a custom outline material made in Unreal Engine 4.19 (see PLAN.md) |
| Player 2 drowning respawn | Not tested yet |
| Known game issue | Movement starts ~3 s late and glides ~3 s after release. This also happens without UE4SS, so it isn't the mod |

### Roadmap

1. ✅ Second Spyro
2. 🔧 Playable couch co-op (camera, input, deaths, menus): mostly done
3. Shared progress: gems, dragons and eggs count for both players
4. C++ UE4SS mod with Steam P2P transport (UDP fallback for LAN)
5. Online: synced puppet Spyros, host-owned progress, level changes follow the host
6. Polish: lobby through Steam invites, player 2 colour tint, resync on join, an outline for a Spyro behind a wall (custom material)

## Notes

This repo contains only the mod's own scripts. It doesn't include or redistribute any game files or UE4SS. Spyro Reignited Trilogy belongs to its owners; you need your own copy of the game.

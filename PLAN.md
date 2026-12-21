# Spyro Reignited Co-op: plan

## What's on this machine

| Item | Found |
|---|---|
| Install | `D:\SteamLibrary\steamapps\common\Spyro Reignited Trilogy` (Steam app 996580) |
| Engine | **UE 4.19** (`++UE4+Release-4.19` in the exe) |
| Game exe | `Falcon\Binaries\Win64\Spyro-Win64-Shipping.exe` |
| Content | 3 paks in `Falcon\Content\Paks` (~39 GB). No `~mods` folder yet |
| Steam API | `steam_api64.dll` (Steamworks v1.42) ships with the game |
| Mod loader | UE4SS v4.0.0 installed 2026-12-21 (`Win64\dwmapi.dll` + `Win64\ue4ss\`). Engine version forced to 4.19, hot reload and log console on. **Confirmed working** (first test): the signature scan succeeds on its 5th attempt, ~2 s after launch |
| P2 spawn | **Works** (test 2): `CreatePlayer(pc1, 1, true)` gives `BP_Controller_Player_C_1` with no pawn; we spawn `BP_CPS1999_Playable_C_1` and possess it. One shared view (no split-screen) |
| Input | All gameplay input is bound in `/CharacterCommon/Controllers/BP_Controller_Player.BP_Controller_Player_C` (MovementAxisX/Y, CameraAxisX/Y, Jump, FireAttack, SideRollLeft/Right, FreeLook…), not in the Spyro pawn. The controller drives whichever pawn it possesses, so there's no player-0 hard-coding in the input path |
| **Milestone 1** | **Done (2026-12-21).** Keyboard+mouse → P1, Xbox pad → P2 with gamepad offset on (F9). Confirmed in log and in game: pad A/B/Y/LT/RT/RB and both sticks drive `BP_Controller_Player_C_1`, and P2's Spyro moves. The stock `bOffsetPlayerGamepadIds` works in this build (FalconGameViewportClient doesn't override it). With **two pads**, leave F9 **off** (pad 1 → P1, pad 2 → P2). F9 resets to off on every game launch |
| Camera | P1's camera manager is `StackCameraManager_0` (`/Script/Phasmid.StackCameraManager`, Toys for Bob's own camera plugin); view target is the Spyro pawn itself. It owns `CameraActor_0`. 69 CameraComponents in a hub level (portals, level-start, game-over and loading screens), 1 SpringArm (balloon transporter) |
| Death | Pawn classes: `BP_CPS1999_Playable_C` → `BP_Base_Playable_C` → `/Script/Phasmid.SpyroCharacter` → `PhasmidCharacter`. P1 death: `HandleDeath`, `OnDeath` fire, MovementMode → 0, new P1 pawn ~4 s later (`OnHealthRestored`). P2 in water/pit: `CheckShouldDoWorldDamage`/`ICheckForWorldDamage` fire but **no `HandleDeath`**; P2 goes MovementMode 5 (Flying), vanishes, stays stuck. Per-frame functions (don't hook): `IsDead`, `ConditionallyDieOnUpdate`, `CheckFloorCanDamage` |
| Movement lag | Not the mod: the ~3 s input delay (start moving → frozen 3 s; release → glide 3 s) also happens with UE4SS switched off (user test, 2026-12-21). It's the game or the PC setup; out of the mod's scope |
| Threading | Never `LoopAsync`: running Lua on its thread while hooks/per-frame loops run Lua on the game thread corrupted the Lua state and crashed the game (pause/resume crash, 2026-12-21). All loops use `LoopInGameThreadWithDelay` / `LoopInGameThreadAfterFrames`. `RegisterEngineTickPreCallback` isn't usable on this build |
| Menus | Pause menus (`UI_GenericFullScreenContainer_C`) are always owned by P1's controller, even when P2's pad opens them. With the pad on P2 the menu never got "Continue": game stayed paused, overlay stuck (2026-12-21). Handing the pad to P1 while paused fixed the title screen but not P2's in-game pause (still never resumed). **Decision (user, 2026-12-21): P2 can't pause.** While P2 is in, gamepad keys are removed from the `StartButton`/`SelectButton` action mappings (in memory only; restored on F8 or restart). P1 pauses with Esc. **Works** (test 2026-12-21 12:43): `RemoveActionMapping` removed `Gamepad_Special_Right` (StartButton) and `Gamepad_Special_Left` (SelectButton); an Esc pause resumed cleanly 6 s later |
| Camera feedback | User (2026-12-21): shared camera OK but too far. Now BASE 450 / 0.55 per unit / max 1400 |
| Boundary | User asked for players to be blocked at a max distance instead of drifting apart. `TETHER.MAX_SEP` 1600 (horizontal): outward velocity removed per frame, overshoot nudged back with a sweep; teleport leash (2500) remains as backstop. Untested |
| Auto camera | Boundary confirmed by user (log: "Boundary reached (1552 apart)"). User never pressed F2, so saw no shared camera. Now `CAM.AUTO_ON`: shared camera turns on once P2 has a Spyro, off again when P2 leaves; F2 off sticks until F2 on. Untested |
| Auto-follow + outline | User: shared camera shows both (confirmed). Asked for auto camera movement and an outline for a Spyro behind a wall. Added `CAM.AUTO_FOLLOW` (turns toward sideways running after 1.2 s without camera input, eases pitch back) and `OUTLINE` (Visibility traces camera→Spyro every 0.1 s). **Test 2026-12-21 13:14:** wall checks run and flag hidden Spyros, but the HUD ring never drew: `GameHud_C` doesn't override `ReceiveDrawHUD`, so the engine never runs it (the hook registers but never fires). The game has no custom-depth silhouette either (meshes `renderCustomDepth=false`, all 8 post-process volumes have no blendables). **Now (untested):** UMG markers: host = first native `UserWidget` subclass `WidgetBlueprintLibrary:Create` accepts (UserWidget itself is abstract), its `WidgetTree.RootWidget` replaced by a `UImage` (brush DrawAs Border = hollow box, falls back to a see-through box), positioned each frame by projecting the Spyro with the camera's location/rotation/FOV. Also logs what blocks the view (first 8 hits), starts the camera at `CAM.PITCH` (Spyro's own camera was at -8) and tilts to `REVEAL_PITCH` -50 while a Spyro is hidden > 0.6 s |
| Marker test 2 | 2026-12-21 15:03: no crash on P2 join, but no box: `FindAllOf("Class")` returns nothing, so no native widget host was found. Out params DO work in UE4SS 4 (`LineTraceSingle` fills the passed `{}` with Actor, Component, ImpactPoint…). Every hit logged was `TriggerCapsule2_6` (an invisible trigger) → false "hidden". **Now (untested):** traces skip and remember trigger/volume/shape/hidden hits (up to 4 re-traces); markers live in a new `UI_GenericFullScreenContainer_C` instance whose tree root is replaced by our CanvasPanel with one Image per player (positions via canvas slots, pixels / viewport scale); `SetInputMode_GameOnly` after creating it in case the container grabs input |
| Marker test 3 | 2026-12-21 15:16: box shows (host `UI_GenericFullScreenContainer_C_3` works), but blinks. Causes: (1) feedback loop: tilt-up made Spyro visible → tilt back → hidden; (2) portal name sign (`WidgetComponent` on `PortalTransporter_C`) counted as a wall; (3) 0.2 s debounce. **Fixed (untested):** tilt decided by traces from the camera's normal-pitch spot (`REVEAL_AFTER` 0.6 s on, `REVEAL_RELEASE` 1.5 s off); Widget/Text/Billboard/Particle components skipped; marker appears after 0.3 s hidden, goes after 0.7 s visible, fades (`SetRenderOpacity`). User wants a **Spyro-shaped outline**: needs a post-process material (custom depth) the game lacks; Lua can't make materials. Added a one-time scan logging loaded post-process / depth-test-disabled materials. If none fits: author an outline PP material in UE 4.19, cook, ship as a pak, set `bRenderCustomDepth`+stencil on both meshes and `AddOrUpdateBlendable` on our CameraActor's CameraComponent |
| Marker test 4 | 2026-12-21 15:22: lines left floating = marker layers from earlier Ctrl+R reloads (containers _3.._6 piled up); hollow Border brush drew thin broken lines. Material scan: 258 materials; `M_VFX_Std_RoT` (`/VFX_Spryo/Shared/Materials/`) has `bDisableDepthTest`. Domain check was wrong (2 = LightFunction; PostProcess = 4 in 4.19), fixed. **Now (untested):** silhouette mode: if `M_VFX_Std_RoT` has `bUsedWithSkeletalMesh`, a hidden Spyro's mesh slots are swapped to a tinted MID of it (color params tried: Color, BaseColor, Tint, TintColor, EmissiveColor, Emissive, Colour) and restored when visible; reload recovery copies slots from the other Spyro. Else fallback see-through box. Leftover marker layers removed on load |
| Marker test 5 | 2026-12-21 15:25: leftover layers removed (4). `M_VFX_Std_RoT` has `bUsedWithSkeletalMesh=false` → can't go on Spyro. Post-process materials in memory: only DefaultPostProcessMaterial, ARKitCameraMaterial, M_UnderWaterPP: **the game has nothing to draw a Spyro-shaped outline**. Box never showed: skipping the portal's `WidgetComponent` ignored the whole `PortalTransporter_C` actor, walls included. **Fixed (untested):** whole-actor ignore only for Trigger/Volume/etc. classes; for an invisible component, re-trace from just past `ImpactPoint`. **Real outline route:** UE 4.19 content project named Falcon, PostProcess material reading CustomDepth/CustomStencil (stencil 1 = P1, 2 = P2; draw where custom depth < scene depth fails, i.e. occluded), cook with shared shader code off, pak into `Falcon/Content/Paks/~mods`, then in Lua: `r.CustomDepth 3`, `SetRenderCustomDepth`/`SetCustomDepthStencilValue` on both meshes, `AddOrUpdateBlendable` on our CameraActor's CameraComponent. No traces needed for that |
| Glide | MovementMode 5 (Flying) is also Spyro's glide; P1 enters it on every glide. Not a death signal on its own |
| Crash lesson | Calling a method on a null UObject in UE4SS Lua crashes the game natively; `pcall` can't catch it. Always `valid()`-check first (first F6 of milestone 2 died on `CameraActor:GetOwner()` → null) |
| Pad gotcha | A Bluetooth Xbox pad can show as paired/OK in Device Manager while XInput sees nothing (asleep). If no `Gamepad_` keys appear in the probe, check XInput slots first |
| Class names | Controller `BP_Controller_Player_C`, GameMode `BP_GameMode_Spyro1_C` (`/GameplayCommon/GameModes/`), DefaultPawnClass `BP_CPS1999_Playable_C` (`/CPS1999_Spyro/Blueprints/`), viewport `/Script/Falcon.FalconGameViewportClient` |

## The core idea: two co-op modes, one codebase

Spyro was built as a single-player game. Its actors are not set up for Unreal's built-in replication, so turning on a real UE net server would break most gameplay. We split the problem:

**Couch co-op (same PC):** a real second local player. `GameplayStatics.CreatePlayer(ControllerId=1)` gives us a second PlayerController. We then spawn a second Spyro of the same class as player 1's pawn and possess it with that controller. Both Spyros live in one simulation, so enemies, gems and physics are shared for free.

**Online P2P:** each player runs their own game, and the mod syncs state between them:
- Your own Spyro is simulated locally, so there's no input lag. You send its position, rotation, velocity and animation state about 20 times a second.
- The other player shows up as a puppet Spyro that interpolates toward the received transforms.
- Progress is host-authoritative: the host owns gems, dragons, eggs, keys and level completion. Clients send "I picked up X" and the host broadcasts it. Both games then mark X collected.
- Level loads follow the host.
- Enemies are simulated separately on each side at first. Phase 2 syncs enemy deaths by actor path name.

Transport is Steam P2P (`ISteamNetworking::SendP2PPacket`, which exists in v1.42) under the game's own app ID, so both players must own the game. No port forwarding is needed. A plain UDP transport sits behind the same interface for LAN testing.

## Tech split

| Layer | Language | Why |
|---|---|---|
| Discovery, prototyping, couch co-op | UE4SS **Lua** | Hot-reloadable and fast to iterate, and it can call any UFunction |
| Networking, puppet interpolation, packet format | UE4SS **C++ mod** | UE4SS Lua has no sockets and no Steam API access |

## Milestones

1. **Second Spyro (Lua).** Spawn a P2 Spyro, possess it with controller 2, and despawn it. Log the game's real class names (pawn, game mode, viewport) so later steps hook the right things. ✅ *done: `mods/SpyroCoop`*
2. **Playable couch co-op.** *Shared camera works (user, 2026-12-21): our own CameraActor framing the midpoint, zooming with separation (`CAM` settings), orbited by both players' `InpAxisEvt_Camera*` input, both controllers' view target + control rotation set to it, cutscene cameras left alone, driven every frame by `LoopInGameThreadAfterFrames`. Turns on by itself when P2 joins. Boundary works. P2 can't pause (works). Untested: auto-follow, hidden-Spyro marker, P2 drown respawn.* *Test 1 (2026-12-21): auto-join ✅, leash ✅, portal ✅, P1 death ✅ (game respawns P1 with a new pawn; P2 recovers via leash). P2 death ❌: the game leaves P2's dead Spyro in the world and only revives it when P1 dies. P1's dying Spyro is parked ~4.6 km away for ~2 s. Now testing: dead guess (MovementMode 0 or hidden, only after seen alive) → respawn P2; leash waits 3 s on jumps > 200 m; F4 death probe to find the real dead flag.* Camera first: either a shared camera that frames both players (closest to how Spyro plays) or split-screen as an option. Also input mapping for keyboard + pad and two pads, plus a leash/teleport when P2 falls behind. Respawn on death without a game-over for both players.
3. **Shared progress hooks.** Find the UFunctions for gem/dragon/egg pickup and level exit (`RegisterHook`) so either Spyro's pickups count. Milestone 5 needs these same hooks.
4. **C++ mod + transport.** Build UE4SS from source, write a C++ mod with a Steam P2P transport and a UDP fallback, and do a ping/pong test between two PCs.
5. **Online puppets.** Send transforms and animation state, interpolate the remote Spyro, sync progress host to client, and make level changes follow the host.
6. **Polish.** Lobby UI (host/join through a Steam friend invite), P2 colour tint, desync recovery (full progress snapshot on join/reconnect).

## Known risks

- **The game's player assumptions.** Cutscenes, death/respawn, level portals and HUD may all hard-code player 0. Expect a long tail of per-feature fixes.
- **Split-screen** may be turned off in the game's config (`bUseSplitscreen`), and rendering cost doubles. The shared camera avoids both.
- **Keyboard + gamepad:** UE gives both keyboard and pad 0 to player 0 by default. `GameMapsSettings.bOffsetPlayerGamepadIds` (F9 in the mod) shifts pads by one so pad 0 drives P2. Untested in Spyro.
- **UE4SS on 4.19:** if signature scanning (AOBs) fails on this exe, we'll need custom signatures in UE4SS's settings.
- **Game updates** can break hooks. Pin the game version we develop against.
- **Distribution:** ship only our scripts and DLLs, never game files.

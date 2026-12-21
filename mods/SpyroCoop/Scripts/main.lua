-- SpyroCoop: couch co-op for Spyro Reignited Trilogy (UE 4.19), UE4SS Lua mod.
--
-- Milestone 1 (done): a second local player with its own Spyro and controller.
-- Milestone 2 (this file): P2 joins automatically, respawns after death or a
-- level change, and is pulled back to P1 when it falls behind or off a ledge.
--
-- Keys (in game):
--   F2  Shared camera on/off (on by itself once P2 joins; frames both Spyros; either player can orbit it;
--       swings to follow the running direction when nobody turns it; marker over a Spyro behind a wall)
--   F11 Unstick: unpause and restore game input for both players (logs before/after)
--   F5  Join: P2 joins and stays (auto-respawn on)
--   F8  Leave: remove P2 and stop auto-respawn
--   F7  Teleport P2 next to P1
--   F9  Toggle gamepad offset: ON = P1 keyboard, first gamepad -> P2
--                              OFF = first gamepad -> P1, second gamepad -> P2
--   F6  Discovery: players, pawns, game mode, viewport, camera setup
--   F3  Input probe on/off: log which controller receives each input
--   F4  Death probe on/off: log death/damage/respawn functions and variables
--
-- Output goes to the UE4SS console and to ue4ss\UE4SS.log.

local UEHelpers = require("UEHelpers")

------------------------------------------------------------------------------
-- Settings
------------------------------------------------------------------------------
local CONFIG = {
    -- Join P2 automatically when P1 is in a level.
    AUTO_JOIN = true,
    -- "keyboard_pad": P1 keyboard+mouse, first gamepad -> P2.
    -- "two_pads":     first gamepad -> P1, second gamepad -> P2.
    INPUT_MODE = "keyboard_pad",
    -- Teleport P2 to P1 when farther than this (Unreal units, ~cm).
    LEASH_DISTANCE = 2500.0,
    -- Teleport P2 to P1 when this far below P1 (fell off a ledge).
    FALL_DISTANCE = 1200.0,
    -- Where P2 appears relative to P1: this far behind and this far above.
    BEHIND = 120.0,
    ABOVE = 80.0,
    -- Maintenance loop period and timings (in loop ticks of TICK_MS).
    TICK_MS = 250,
    P1_SETTLE_TICKS = 8,     -- P1 must exist ~2 s before P2 (re)spawns
    RESPAWN_TICKS = 8,       -- P2 respawns ~2 s after its Spyro disappears
    LEASH_COOLDOWN_TICKS = 6,
    CREATE_RETRY_TICKS = 20, -- wait ~5 s before retrying a failed CreatePlayer
    -- A Spyro that "looks dead" (movement off or hidden) this long gets P2 respawned.
    DEAD_RESPAWN_TICKS = 12, -- ~3 s
    -- Jumps bigger than this (portal, P1 death relocation) wait before the
    -- leash follows, so P2 lands next to P1's final position or new Spyro.
    BIG_JUMP = 20000.0,
    BIG_JUMP_WAIT_TICKS = 12, -- ~3 s
}

-- Boundary: the two Spyros can't get farther apart than MAX_SEP (horizontal).
-- A player at the edge can't move further out (outward velocity removed each
-- frame); overshoot is nudged back with a sweep so nobody goes through walls.
-- The teleport leash (LEASH_DISTANCE) stays as a backstop for falls/portals.
local TETHER = {
    ON = true,
    MAX_SEP = 1600.0,      -- ~16 m between the two Spyros
}

-- Shared camera (F2). Angles in degrees, distances in Unreal units (~cm).
local CAM = {
    ON_AT_START = false,   -- before P2 joins (single player)
    AUTO_ON = true,        -- turn on by itself once P2 has a Spyro (F2 still toggles)
    PITCH = -25.0,         -- starting pitch (negative = looking down)
    MIN_PITCH = -65.0,
    MAX_PITCH = -5.0,
    BASE_DIST = 450.0,     -- distance when both Spyros stand together (was 650: too far)
    ZOOM_PER_UNIT = 0.55,  -- extra distance per unit of separation (was 0.9)
    MAX_DIST = 1400.0,     -- reached at the boundary (450 + 1600 * 0.55 ~ 1330)
    LOOK_HEIGHT = 80.0,    -- aim this far above the midpoint
    FOLLOW = 6.0,          -- smoothing speed (higher = snappier)
    YAW_SPEED = 140.0,     -- deg/s at full camera input
    PITCH_SPEED = 70.0,
    INVERT_X = false,
    INVERT_Y = false,
    MAX_AXIS = 3.0,        -- clamp mouse spikes
    -- Auto-follow: when nobody has touched the camera for AUTO_DELAY seconds,
    -- it swings toward the way the Spyros are running (like Spyro's own camera).
    AUTO_FOLLOW = true,
    AUTO_DELAY = 1.2,        -- seconds after the last manual camera input
    AUTO_YAW_SPEED = 50.0,   -- deg/s when running fully sideways at AUTO_RUN_SPEED
    AUTO_RUN_SPEED = 600.0,  -- speed counted as "full" (Unreal units/s)
    AUTO_PITCH_RETURN = 0.6, -- how fast the pitch eases back to PITCH
    -- Reveal: while a Spyro is hidden behind something, the camera tilts to
    -- look from higher up (only when nobody is turning it).
    REVEAL = true,
    REVEAL_AFTER = 0.6,      -- seconds hidden (from the normal camera spot) before tilting
    REVEAL_RELEASE = 1.5,    -- seconds clear (from the normal camera spot) before tilting back
    REVEAL_PITCH = -50.0,
}

-- Outline: an on-screen marker (hollow box) over a Spyro the camera can't
-- see (behind a wall). Colors are R,G,B,A from 0 to 1.
local OUTLINE = {
    ON = true,
    CHECK_EVERY = 0.1,     -- seconds between wall checks
    P1_COLOR = { R = 0.75, G = 0.45, B = 1.0, A = 1.0 },  -- purple
    P2_COLOR = { R = 1.0, G = 0.75, B = 0.15, A = 1.0 },  -- gold
    SHOW_AFTER = 0.3,      -- seconds hidden before the marker appears
    HIDE_AFTER = 0.7,      -- seconds visible before it goes away
    FADE_SPEED = 8.0,      -- fade in/out speed (higher = quicker)
}

local TAG = "[SpyroCoop] "
local P2_CONTROLLER_ID = 1
-- ESpawnActorCollisionHandlingMethod::AdjustIfPossibleButAlwaysSpawn
local SPAWN_ADJUST_ALWAYS = 2

local state = {
    pc2 = nil,          -- Player 2's PlayerController
    pawn2 = nil,        -- Player 2's Spyro
    enabled = CONFIG.AUTO_JOIN,
    tick = 0,
    p1SeenSince = nil,  -- tick when P1's pawn was first seen (this stretch)
    p2MissingSince = nil,
    lastLeash = -1000,
    lastCreateFail = -1000,
    lastP1Pawn = nil,
    p2DeadSince = nil,
    bigJumpSince = nil,
    lastLook = {},      -- last logged "movement/hidden" state per player
    everAlive = {},     -- Spyro name -> seen in the "alive" state at least once
    pc1 = nil,          -- P1's controller, cached by the maintenance loop
    flySince = {},      -- Spyro name -> tick it entered MovementMode 5
    menuMode = false,   -- game paused and pad handed to P1 for the menu
}

local function log(fmt, ...)
    print(TAG .. string.format(fmt, ...) .. "\n")
end

local function valid(obj)
    return obj ~= nil and obj.IsValid ~= nil and obj:IsValid()
        and not obj:HasAnyInternalFlags(EInternalObjectFlags.PendingKill)
end

local function gameplayStatics()
    local gs = StaticFindObject("/Script/Engine.Default__GameplayStatics")
    if not valid(gs) then
        log("GameplayStatics CDO not found")
        return nil
    end
    return gs
end

local function controllerId(pc)
    local ok, id = pcall(function()
        local lp = pc.Player
        if valid(lp) then return lp.ControllerId end
        return nil
    end)
    if ok then return id end
    return nil
end

-- Never call a method on a null UObject: that's a native access violation
-- (game crash), which pcall cannot catch. Always check valid() first.
local function shortName(obj)
    if not valid(obj) then return "none" end
    local ok, n = pcall(function() return obj:GetFName():ToString() end)
    if ok then return n end
    return "?"
end

-- Find the PlayerController for a local ControllerId (0 = P1, 1 = P2).
local function findController(id)
    for _, pc in ipairs(FindAllOf("PlayerController") or {}) do
        if valid(pc) and controllerId(pc) == id then return pc end
    end
    return nil
end

-- Pick up a P2 that already exists (after a Ctrl+R hot reload, or a new
-- PlayerController the GameMode made for P2 after a level load).
local function refreshPlayer2()
    if not valid(state.pc2) then
        state.pc2 = findController(P2_CONTROLLER_ID)
    end
    if valid(state.pc2) and valid(state.pc2.Pawn) then
        state.pawn2 = state.pc2.Pawn
    elseif not valid(state.pawn2) then
        state.pawn2 = nil
    end
end

local function getPlayer1()
    local pc = findController(0)
    if pc and valid(pc.Pawn) then return pc, pc.Pawn end
    return nil, nil
end

-- A spot just behind and above P1, facing the same way.
local function spotNear(pawn1)
    local loc = pawn1:K2_GetActorLocation()
    local yaw = pawn1:K2_GetActorRotation().Yaw
    local r = math.rad(yaw)
    return {
        X = loc.X - math.cos(r) * CONFIG.BEHIND,
        Y = loc.Y - math.sin(r) * CONFIG.BEHIND,
        Z = loc.Z + CONFIG.ABOVE,
    }, yaw
end

local function makeTransform(loc, yaw)
    -- Yaw-only rotation as a quaternion (Z-up).
    local half = math.rad(yaw or 0.0) * 0.5
    return {
        Rotation = { X = 0.0, Y = 0.0, Z = math.sin(half), W = math.cos(half) },
        Translation = { X = loc.X, Y = loc.Y, Z = loc.Z },
        Scale3D = { X = 1.0, Y = 1.0, Z = 1.0 },
    }
end

local function sameClass(a, b)
    return a:GetClass():GetFullName() == b:GetClass():GetFullName()
end

------------------------------------------------------------------------------
-- Input mode (gamepad offset)
------------------------------------------------------------------------------
local function setGamepadOffset(on)
    local maps = UEHelpers.GetGameMapsSettings()
    if not valid(maps) then
        log("GameMapsSettings not found")
        return
    end
    local ok, err = pcall(function() maps.bOffsetPlayerGamepadIds = on end)
    if not ok then
        log("This engine build has no bOffsetPlayerGamepadIds setting (%s)", tostring(err))
        return
    end
    -- The engine reads this on every gamepad event while 2+ local players
    -- exist, so it takes effect immediately.
    if on then
        log("Input: P1 = keyboard+mouse, first gamepad = P2")
    else
        log("Input: first gamepad = P1, second gamepad = P2")
    end
end

local function getGamepadOffset()
    local ok, v = pcall(function() return UEHelpers.GetGameMapsSettings().bOffsetPlayerGamepadIds end)
    return ok and v == true
end

------------------------------------------------------------------------------
-- Player 2 lifecycle
------------------------------------------------------------------------------

-- Create P2's PlayerController (local player) if it doesn't exist yet.
local function ensureController2(pc1)
    refreshPlayer2()
    if valid(state.pc2) then return state.pc2 end
    local gs = gameplayStatics()
    if not gs then return nil end
    -- In UE 4.19 the third argument (bSpawnPawn) really means "spawn a
    -- PlayerController": with false, no controller is created.
    local pc2 = gs:CreatePlayer(pc1, P2_CONTROLLER_ID, true)
    if not valid(pc2) then
        state.lastCreateFail = state.tick
        log("CreatePlayer(%d) failed; will retry. If this repeats, restart the game.", P2_CONTROLLER_ID)
        return nil
    end
    state.pc2 = pc2
    log("Created P2 controller: %s", shortName(pc2))
    return pc2
end

-- Give P2's controller a Spyro next to P1.
local function spawnPawn2(pc2, pawn1)
    local gs = gameplayStatics()
    if not gs then return nil end
    local loc, yaw = spotNear(pawn1)

    -- If the GameMode gave P2 a pawn, keep it if it's Spyro.
    local existing = pc2.Pawn
    if valid(existing) then
        if sameClass(existing, pawn1) then
            state.pawn2 = existing
            existing:K2_SetActorLocation(loc, false, {}, true)
            log("P2 already had a Spyro; moved it next to P1")
            return existing
        end
        log("P2 pawn %s isn't Spyro; replacing it", existing:GetClass():GetFullName())
        existing:K2_DestroyActor()
    end

    local xf = makeTransform(loc, yaw)
    -- World context: P1's pawn (any object in the world works).
    local actor = gs:BeginDeferredActorSpawnFromClass(pawn1, pawn1:GetClass(), xf, SPAWN_ADJUST_ALWAYS, nil)
    if not valid(actor) then
        log("Spawning P2's Spyro failed (BeginDeferredActorSpawnFromClass)")
        return nil
    end
    actor = gs:FinishSpawningActor(actor, xf)
    if not valid(actor) then
        log("Spawning P2's Spyro failed (FinishSpawningActor)")
        return nil
    end
    pc2:Possess(actor)
    state.pawn2 = actor
    log("P2 Spyro spawned and possessed: %s", shortName(actor))
    return actor
end

local function teleportNear(pawn2, pawn1, reason)
    local loc, yaw = spotNear(pawn1)
    local moved = false
    -- TeleportTo checks for encroachment and nudges to a free spot.
    pcall(function()
        moved = pawn2:K2_TeleportTo(loc, { Pitch = 0.0, Yaw = yaw, Roll = 0.0 }) == true
    end)
    if not moved then
        pawn2:K2_SetActorLocation(loc, false, {}, true)
    end
    pcall(function()
        local cm = pawn2.CharacterMovement
        if valid(cm) then cm:StopMovementImmediately() end
    end)
    log("Teleported P2 to P1 (%s)", reason)
end

local function joinPlayer2()
    state.enabled = true
    local pc1, pawn1 = getPlayer1()
    if not pc1 then
        log("P2 will join when P1 is in a level")
        return
    end
    local pc2 = ensureController2(pc1)
    if not pc2 then return end
    if not valid(pc2.Pawn) then spawnPawn2(pc2, pawn1) end
    if CONFIG.INPUT_MODE == "keyboard_pad" and not getGamepadOffset() then
        setGamepadOffset(true)
    end
    log("P2 joined")
end

local function leavePlayer2()
    state.enabled = false
    refreshPlayer2()
    local gs = gameplayStatics()
    if gs and valid(state.pc2) then
        gs:RemovePlayer(state.pc2, true)
        log("P2 left (auto-respawn off until F5)")
    elseif valid(state.pawn2) then
        state.pawn2:K2_DestroyActor()
        log("Removed orphaned P2 Spyro")
    else
        log("No P2 to remove (auto-respawn off until F5)")
    end
    state.pc2, state.pawn2, state.p2MissingSince = nil, nil, nil
    if state.onP2Leave then pcall(state.onP2Leave) end -- give the pad its menu buttons back
end

------------------------------------------------------------------------------
-- Shared camera (F2)
-- Spyro's own camera (Phasmid StackCameraManager) follows one Spyro and isn't
-- reachable from Lua, so we use our own CameraActor: it frames the midpoint of
-- both Spyros, pulls back as they separate, and orbits with either player's
-- camera input. Both controllers look through it (so "forward" matches for
-- both) and get their control rotation set to its yaw.
------------------------------------------------------------------------------
local cam = {
    on = false,
    actor = nil,
    yaw = 0.0,
    pitch = CAM.PITCH,
    tgt = nil,          -- smoothed look-at point
    dist = CAM.BASE_DIST,
    axis = { X = {}, Y = {}, L = {}, R = {} }, -- latest camera input per controller
    hooks = {},
    errLogged = false,
    userOff = false,    -- turned off with F2: don't auto-enable again
}

local CAM_AXIS_FUNCS = {
    { prefix = "InpAxisEvt_CameraAxisX", kind = "X" },
    { prefix = "InpAxisEvt_CameraAxisY", kind = "Y" },
    { prefix = "InpAxisEvt_CameraLeftAxis", kind = "L" },
    { prefix = "InpAxisEvt_CameraRightAxis", kind = "R" },
}

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

local function lerp(a, b, t) return a + (b - a) * t end

local function hookCameraInput(pc1)
    local cls = pc1:GetClass()
    local found = 0
    cls:ForEachFunction(function(fn)
        local name = fn:GetFName():ToString()
        for _, spec in ipairs(CAM_AXIS_FUNCS) do
            if name:sub(1, #spec.prefix) == spec.prefix then
                local path = fn:GetFullName():gsub("^Function ", "")
                local kind = spec.kind
                local ok, pre, post = pcall(RegisterHook, path, function(self, value)
                    local v = 0.0
                    pcall(function() v = value:get() end)
                    if type(v) ~= "number" then v = 0.0 end
                    cam.axis[kind][shortName(self:get())] = clamp(v, -CAM.MAX_AXIS, CAM.MAX_AXIS)
                end)
                if ok then
                    table.insert(cam.hooks, { path = path, pre = pre, post = post })
                    found = found + 1
                end
            end
        end
    end)
    log("Camera: hooked %d camera input events", found)
end

local function unhookCameraInput()
    for _, h in ipairs(cam.hooks) do pcall(UnregisterHook, h.path, h.pre, h.post) end
    cam.hooks = {}
    cam.axis = { X = {}, Y = {}, L = {}, R = {} }
end

local function sumAxis(kind)
    local s = 0.0
    for _, v in pairs(cam.axis[kind]) do s = s + v end
    return s
end

local function spawnCameraActor(pawn1)
    local gs = gameplayStatics()
    local cls = StaticFindObject("/Script/Engine.CameraActor")
    if not gs or not valid(cls) then
        log("Camera: CameraActor class not found")
        return nil
    end
    local loc = pawn1:K2_GetActorLocation()
    local xf = makeTransform({ X = loc.X, Y = loc.Y, Z = loc.Z + 300.0 }, cam.yaw)
    local a = gs:BeginDeferredActorSpawnFromClass(pawn1, cls, xf, 1, nil)
    if not valid(a) then return nil end
    a = gs:FinishSpawningActor(a, xf)
    if not valid(a) then return nil end
    pcall(function()
        local cc = a.CameraComponent
        if valid(cc) then
            cc.bConstrainAspectRatio = false
            cc:SetFieldOfView(cam.fov or 90.0)
        end
    end)
    log("Camera: spawned %s (FOV %.0f)", shortName(a), cam.fov or 90.0)
    return a
end

-- True if this view target is gameplay (a Spyro), not a cutscene camera.
local function isGameplayViewTarget(vt, pawn1)
    return valid(vt) and valid(pawn1) and sameClass(vt, pawn1)
end

-- Make sure our camera exists and both players look through it.
-- Leaves cutscene cameras alone.
local function ensureCamera(pawn1)
    if not cam.on then return end
    if not valid(cam.actor) then
        cam.actor = spawnCameraActor(pawn1)
        if not valid(cam.actor) then return end
        cam.tgt = nil
    end
    for _, pc in ipairs({ state.pc1, state.pc2 }) do
        if valid(pc) then
            local vt = pc:GetViewTarget()
            if isGameplayViewTarget(vt, pawn1) then
                pc:SetViewTargetWithBlend(cam.actor, 0.0, 0, 0.0, false)
            end
        end
    end
end

local revealWanted -- defined with the outline code below; used by camTick

-- Auto-follow turn rate (deg/s): turn toward the side the Spyros are running to.
-- Sideways running turns the camera; running toward it only turns it a little,
-- so the camera never spins around to face the players.
local function autoFollowTurn(pawns)
    local yr = math.rad(cam.yaw)
    local fx, fy = math.cos(yr), math.sin(yr)
    local rx, ry = -fy, fx -- camera right (Unreal: yaw 90 = +Y = right)
    local lat, fwd, n = 0.0, 0.0, 0
    for _, p in ipairs(pawns) do
        local cm = p.CharacterMovement
        if valid(cm) then
            local v = cm.Velocity
            lat = lat + v.X * rx + v.Y * ry
            fwd = fwd + v.X * fx + v.Y * fy
            n = n + 1
        end
    end
    if n == 0 then return 0.0 end
    lat, fwd = lat / n, fwd / n
    local s = clamp(lat / CAM.AUTO_RUN_SPEED, -1.0, 1.0)
    if fwd < 0 then s = s * 0.35 end
    return s * CAM.AUTO_YAW_SPEED
end

local function camTick(dt)
    if not valid(cam.actor) then return end
    local p1 = state.lastP1Pawn
    local p2 = state.pawn2
    local has1, has2 = valid(p1), valid(p2) and state.p2DeadSince == nil
    if not has1 and not has2 then return end

    local a = (has1 and p1 or p2):K2_GetActorLocation()
    local b = (has2 and p2 or p1):K2_GetActorLocation()
    local target = { X = (a.X + b.X) * 0.5, Y = (a.Y + b.Y) * 0.5, Z = (a.Z + b.Z) * 0.5 + CAM.LOOK_HEIGHT }
    local dx, dy = a.X - b.X, a.Y - b.Y
    local sep = math.sqrt(dx * dx + dy * dy)
    local wantDist = clamp(CAM.BASE_DIST + sep * CAM.ZOOM_PER_UNIT, CAM.BASE_DIST, CAM.MAX_DIST)

    -- Orbit with either player's camera input.
    local xIn = sumAxis("X") + sumAxis("R") - sumAxis("L")
    local yIn = sumAxis("Y")
    if CAM.INVERT_X then xIn = -xIn end
    if CAM.INVERT_Y then yIn = -yIn end
    cam.yaw = (cam.yaw + xIn * CAM.YAW_SPEED * dt) % 360.0
    cam.pitch = clamp(cam.pitch + yIn * CAM.PITCH_SPEED * dt, CAM.MIN_PITCH, CAM.MAX_PITCH)

    -- Auto-follow once nobody has turned the camera for a moment.
    cam.time = (cam.time or 0.0) + dt
    if math.abs(xIn) > 0.05 or math.abs(yIn) > 0.05 then cam.lastInput = cam.time end
    if CAM.AUTO_FOLLOW and cam.time - (cam.lastInput or -100.0) > CAM.AUTO_DELAY then
        local pawns = {}
        if has1 then table.insert(pawns, p1) end
        if has2 then table.insert(pawns, p2) end
        cam.yaw = (cam.yaw + autoFollowTurn(pawns) * dt) % 360.0
        local wantPitch = CAM.PITCH
        if CAM.REVEAL and revealWanted() then wantPitch = CAM.REVEAL_PITCH end
        cam.pitch = lerp(cam.pitch, wantPitch, 1.0 - math.exp(-CAM.AUTO_PITCH_RETURN * dt))
    end

    -- Smooth the look-at point and distance (frame-rate independent).
    local t = 1.0 - math.exp(-CAM.FOLLOW * dt)
    if cam.tgt == nil then
        cam.tgt = target
        cam.dist = wantDist
    else
        cam.tgt = { X = lerp(cam.tgt.X, target.X, t), Y = lerp(cam.tgt.Y, target.Y, t), Z = lerp(cam.tgt.Z, target.Z, t) }
        cam.dist = lerp(cam.dist, wantDist, t)
    end

    local yr, pr = math.rad(cam.yaw), math.rad(cam.pitch)
    local dir = { X = math.cos(pr) * math.cos(yr), Y = math.cos(pr) * math.sin(yr), Z = math.sin(pr) }
    local loc = { X = cam.tgt.X - dir.X * cam.dist, Y = cam.tgt.Y - dir.Y * cam.dist, Z = cam.tgt.Z - dir.Z * cam.dist }
    local rot = { Pitch = cam.pitch, Yaw = cam.yaw, Roll = 0.0 }
    cam.actor:K2_SetActorLocationAndRotation(loc, rot, false, {}, true)

    -- Stick "forward" = away from the camera, for both players.
    local ctrlRot = { Pitch = 0.0, Yaw = cam.yaw, Roll = 0.0 }
    if valid(state.pc1) then state.pc1:SetControlRotation(ctrlRot) end
    if valid(state.pc2) then state.pc2:SetControlRotation(ctrlRot) end
end

local function cameraOn()
    local pc1, pawn1 = getPlayer1()
    if not pc1 then
        log("Camera: no P1 Spyro yet")
        return
    end
    state.pc1, state.lastP1Pawn = pc1, pawn1
    refreshPlayer2()
    -- Start from where Spyro's camera is looking now.
    pcall(function()
        local cmgr = pc1.PlayerCameraManager
        if valid(cmgr) then
            local r = cmgr:GetCameraRotation()
            cam.yaw = r.Yaw
            cam.pitch = CAM.PITCH -- Spyro's own camera is often nearly level (-8): too low
            cam.fov = cmgr:GetFOVAngle()
        end
    end)
    cam.on = true
    cam.tgt = nil
    cam.errLogged = false
    hookCameraInput(pc1)
    ensureCamera(pawn1)
    if valid(cam.actor) then
        pc1:SetViewTargetWithBlend(cam.actor, 0.5, 0, 0.0, false)
    end
    log("Shared camera ON (yaw %.0f, pitch %.0f)", cam.yaw, cam.pitch)
end

local function cameraOff()
    cam.on = false
    unhookCameraInput()
    for _, pc in ipairs({ state.pc1, state.pc2 }) do
        if valid(pc) and valid(pc.Pawn) then
            local vt = pc:GetViewTarget()
            if valid(cam.actor) and vt == cam.actor then
                pc:SetViewTargetWithBlend(pc.Pawn, 0.5, 0, 0.0, false)
            end
        end
    end
    if valid(cam.actor) then cam.actor:K2_DestroyActor() end
    cam.actor = nil
    log("Shared camera OFF (back to Spyro's camera)")
end

local function toggleCamera()
    if cam.on then
        cam.userOff = true
        cam.auto = false
        cameraOff()
    else
        cam.userOff = false
        cam.auto = false
        cameraOn()
    end
end

-- Boundary between the players (see TETHER). Runs every frame.
local tether = { errLogged = false, edgeLogged = false }

-- Remove the part of a Spyro's velocity that points along `dir` (outward).
-- Returns how fast it was moving outward (0 if it wasn't).
local function clampOutward(pawn, dir)
    local cm = pawn.CharacterMovement
    if not valid(cm) then return 0.0 end
    local v = cm.Velocity
    local out = v.X * dir.X + v.Y * dir.Y
    if out > 0 then
        cm.Velocity = { X = v.X - dir.X * out, Y = v.Y - dir.Y * out, Z = v.Z }
        return out
    end
    return 0.0
end

local function tetherTick()
    if not TETHER.ON or not state.enabled then return end
    local p1, p2 = state.lastP1Pawn, state.pawn2
    if not valid(p1) or not valid(p2) then return end
    -- Not while someone is dead/respawning or during a portal jump: the leash handles those.
    if state.p1Dead or state.p2DeadSince or state.bigJumpSince then return end

    local l1 = p1:K2_GetActorLocation()
    local l2 = p2:K2_GetActorLocation()
    local dx, dy = l1.X - l2.X, l1.Y - l2.Y
    local sep = math.sqrt(dx * dx + dy * dy)
    if sep < TETHER.MAX_SEP * 0.85 then tether.edgeLogged = false end
    if sep < TETHER.MAX_SEP * 0.97 or sep > CONFIG.LEASH_DISTANCE then return end

    -- n points from P2 to P1. "Outward" is +n for P1 and -n for P2.
    local n = { X = dx / sep, Y = dy / sep }
    -- Velocity clamp in its own pcall: if writing Velocity fails, the
    -- position nudge below still keeps players inside.
    local ok1, out1 = pcall(clampOutward, p1, n)
    local ok2, out2 = pcall(clampOutward, p2, { X = -n.X, Y = -n.Y })
    if not ok1 or not ok2 then
        if not tether.velErrLogged then
            tether.velErrLogged = true
            log("boundary: can't change velocity (%s); using position nudge only", tostring(ok1 and out2 or out1))
        end
        out1 = ok1 and out1 or 0.0
        out2 = ok2 and out2 or 0.0
    end
    if not tether.edgeLogged then
        tether.edgeLogged = true
        log("Boundary reached (%.0f apart): blocking outward movement", sep)
    end

    -- Past the edge (knockback, charge, root motion): nudge back inside,
    -- moving whoever was heading out, with a sweep so walls stop the nudge.
    local excess = sep - TETHER.MAX_SEP
    if excess > 1.0 then
        local w1, w2 = 0.5, 0.5
        if out1 + out2 > 0 then w1, w2 = out1 / (out1 + out2), out2 / (out1 + out2) end
        if w1 > 0 then
            p1:K2_SetActorLocation({ X = l1.X - n.X * excess * w1, Y = l1.Y - n.Y * excess * w1, Z = l1.Z }, true, {}, false)
        end
        if w2 > 0 then
            p2:K2_SetActorLocation({ X = l2.X + n.X * excess * w2, Y = l2.Y + n.Y * excess * w2, Z = l2.Z }, true, {}, false)
        end
    end
end

-- Outline for a Spyro hidden behind a wall (see OUTLINE).
-- 1) Every CHECK_EVERY s, trace from the camera to each Spyro (Visibility
--    channel). Hidden = both a body and a head trace are blocked twice in a row.
-- 2) The marker is a UMG widget (an Image, drawn as a hollow box when the brush
--    allows it) placed over the Spyro each frame. The HUD route doesn't work:
--    GameHud_C has no ReceiveDrawHUD, so the engine never runs that event, and
--    Shipping builds have no debug drawing. Hosting is described at
--    "Marker widgets" below.
-- Invisible trigger zones and volumes also block Visibility traces (first
-- test: every hit was TriggerCapsule2_6), so those are skipped and remembered.
local outline = {
    timer = 0.0,
    hidden = {},          -- [pawn name] = true while hidden
    streak = {},          -- [pawn name] = consecutive checks that disagree with `hidden`
    homeHiddenSince = nil, homeClearSince = nil, revealing = false, -- camera tilt state
    noIgnore = false,     -- the ignore-actors list failed once: trace without it
    skip = {},            -- [actor name] = invisible blocker to ignore from now on
    skipLogs = 0,
    hitLogs = 0,
    logs = 0,
    errLogged = false, drawErrLogged = false,
}
local NO_COLOR = { R = 0.0, G = 0.0, B = 0.0, A = 0.0 }

local function kismetSystem()
    local k = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
    if valid(k) then return k end
    return nil
end

-- Unwrap a hit-result field: weak object pointers come back with :Get().
local function hitObject(v)
    if v == nil then return nil end
    local ok, o = pcall(function()
        if type(v) == "userdata" and v.Get then return v:Get() end
        return v
    end)
    if ok and valid(o) then return o end
    return nil
end

local function className(o)
    local ok, n = pcall(function() return o:GetClass():GetFName():ToString() end)
    if ok then return n end
    return "?"
end

-- Invisible things that block Visibility traces but aren't walls:
-- trigger zones, volumes, plain collision shapes, hidden components.
local NON_VISUAL_ACTOR = { "Trigger", "Volume", "Blocking", "Camera", "Kill", "Spline" }
local NON_VISUAL_COMPONENT = {
    BoxComponent = true, SphereComponent = true, CapsuleComponent = true,
    BrushComponent = true, ShapeComponent = true,
    WidgetComponent = true, TextRenderComponent = true, BillboardComponent = true,
    ParticleSystemComponent = true,
}
local function nonVisualHit(actor, comp)
    if actor then
        local an = className(actor)
        for _, word in ipairs(NON_VISUAL_ACTOR) do
            if an:find(word) then return true, an, true end -- the whole actor is invisible
        end
    end
    if comp then
        local cn = className(comp)
        if NON_VISUAL_COMPONENT[cn] then return true, cn end
        local okh, hiddenInGame = pcall(function() return comp.bHiddenInGame end)
        if okh and hiddenInGame == true then return true, cn .. " (hidden)" end
        local okv, vis = pcall(function() return comp:IsVisible() end)
        if okv and vis == false then return true, cn .. " (invisible)" end
    end
    return false, nil, false
end

-- Log what a blocked trace hit (first few only), to tune false positives.
local function logHit(label, actor, comp)
    if outline.hitLogs >= 8 then return end
    outline.hitLogs = outline.hitLogs + 1
    log("Outline: %s view blocked by %s (%s), component %s (%s)", label,
        actor and shortName(actor) or "?", actor and className(actor) or "?",
        comp and shortName(comp) or "?", comp and className(comp) or "?")
end

-- Ignore list for a trace: both Spyros plus invisible blockers seen before.
local function ignoreList(pawn, other)
    local list = { pawn }
    if valid(other) then table.insert(list, other) end
    for key, a in pairs(outline.skip) do
        if valid(a) then table.insert(list, a) else outline.skip[key] = nil end
    end
    return list
end

local function rememberSkip(actor, why)
    local key = shortName(actor)
    if outline.skip[key] then return end
    local n = 0
    for _ in pairs(outline.skip) do n = n + 1 end
    if n >= 48 then return end
    outline.skip[key] = actor
    if outline.skipLogs < 10 then
        outline.skipLogs = outline.skipLogs + 1
        log("Outline: ignoring %s (%s): not a wall", key, tostring(why))
    end
end

-- True if a real (visible) wall is between `from` and just short of `pawn`
-- (raised by zOff). Invisible triggers/volumes are skipped and remembered.
local function traceBlocked(ksl, from, pawn, other, zOff, label)
    local loc = pawn:K2_GetActorLocation()
    local stop = 60.0
    local cc = pawn.CapsuleComponent
    if valid(cc) then stop = cc:GetScaledCapsuleRadius() + 25.0 end
    local tx, ty, tz = loc.X, loc.Y, loc.Z + zOff
    local dx, dy, dz = tx - from.X, ty - from.Y, tz - from.Z
    local len = math.sqrt(dx * dx + dy * dy + dz * dz)
    if len <= stop + 1.0 then return false end
    local k = (len - stop) / len
    local to = { X = from.X + dx * k, Y = from.Y + dy * k, Z = from.Z + dz * k }

    local ignore = outline.noIgnore and {} or ignoreList(pawn, other)
    local ux, uy, uz = dx / len, dy / len, dz / len
    local remaining = len - stop
    for _ = 1, 6 do
        local outHit = {}
        local ok, hit = pcall(function()
            return ksl:LineTraceSingle(pawn, from, to, 0, false, ignore, 0, outHit, true, NO_COLOR, NO_COLOR, 0.0)
        end)
        if not ok and not outline.noIgnore then
            outline.noIgnore = true
            log("Outline: trace with an ignore list failed (%s); tracing without it", tostring(hit))
            return traceBlocked(ksl, from, pawn, other, zOff, label)
        end
        if not ok then error(hit) end
        if hit ~= true then return false end
        local actor, comp = hitObject(outHit.Actor), hitObject(outHit.Component)
        local skip, why, wholeActor = nonVisualHit(actor, comp)
        if not skip or outline.noIgnore or not actor then
            if zOff > 0 then logHit(label, actor, comp) end
            return true
        end
        if wholeActor then
            -- Trigger zones, volumes: ignore the whole actor from now on.
            rememberSkip(actor, why)
            table.insert(ignore, actor)
        else
            -- One invisible part (a portal's name sign, a collision box) of an
            -- actor whose other parts are real walls: step just past the hit
            -- instead of ignoring the whole actor (that hid the portal's walls).
            local okp, hp = pcall(function()
                local v = outHit.ImpactPoint
                return { X = v.X, Y = v.Y, Z = v.Z }
            end)
            if not okp or type(hp.X) ~= "number" then
                rememberSkip(actor, why)
                table.insert(ignore, actor)
            else
                local along = (hp.X - from.X) * ux + (hp.Y - from.Y) * uy + (hp.Z - from.Z) * uz + 5.0
                remaining = remaining - along
                if remaining <= 0 then return false end
                from = { X = hp.X + ux * 5.0, Y = hp.Y + uy * 5.0, Z = hp.Z + uz * 5.0 }
            end
        end
    end
    return false -- only invisible things in the way
end

local function updateHidden(label, pawn, isHidden)
    local key = shortName(pawn)
    local was = outline.hidden[key] == true
    if isHidden == was then
        outline.streak[key] = 0
        return
    end
    outline.streak[key] = (outline.streak[key] or 0) + 1
    -- Slow to appear, slower to go away: no blinking at wall edges.
    local need = isHidden and OUTLINE.SHOW_AFTER or OUTLINE.HIDE_AFTER
    if outline.streak[key] * OUTLINE.CHECK_EVERY < need then return end
    outline.streak[key] = 0
    outline.hidden[key] = isHidden or nil
    if outline.logs < 12 then
        outline.logs = outline.logs + 1
        log("Outline: %s %s", label, isHidden and "hidden behind something: showing marker" or "visible again")
    end
end

local function outlineTick(dt)
    if not OUTLINE.ON or not state.enabled then return end
    outline.timer = outline.timer + dt
    if outline.timer < OUTLINE.CHECK_EVERY then return end
    outline.timer = 0.0
    local pc1 = state.pc1
    if not valid(pc1) then return end
    local cmgr = pc1.PlayerCameraManager
    if not valid(cmgr) then return end
    local ksl = kismetSystem()
    if not ksl then return end
    local from = cmgr:GetCameraLocation()

    local p1, p2 = state.lastP1Pawn, state.pawn2
    local list = {}
    if valid(p1) and not state.p1Dead then table.insert(list, { "P1", p1, p2 }) end
    if valid(p2) and not state.p2DeadSince then table.insert(list, { "P2", p2, p1 }) end
    local live = {}
    for _, e in ipairs(list) do
        local label, pawn, other = e[1], e[2], e[3]
        local hidden = traceBlocked(ksl, from, pawn, other, 0.0, label)
            and traceBlocked(ksl, from, pawn, other, 45.0, label)
        updateHidden(label, pawn, hidden)
        live[shortName(pawn)] = true
    end
    -- Forget Spyros that are gone (respawned, dead) so no marker sticks around.
    for k, _ in pairs(outline.hidden) do
        if not live[k] then outline.hidden[k] = nil end
    end

    -- Camera tilt: decide from where the camera would be at its normal pitch,
    -- not where it is now. Deciding from the tilted spot made a loop: tilt up,
    -- Spyro visible, tilt back, hidden again (seen as the marker blinking).
    if CAM.REVEAL and cam.on and cam.tgt then
        local pr, yr = math.rad(CAM.PITCH), math.rad(cam.yaw)
        local home = {
            X = cam.tgt.X - math.cos(pr) * math.cos(yr) * cam.dist,
            Y = cam.tgt.Y - math.cos(pr) * math.sin(yr) * cam.dist,
            Z = cam.tgt.Z - math.sin(pr) * cam.dist,
        }
        local any = false
        for _, e in ipairs(list) do
            if traceBlocked(ksl, home, e[2], e[3], 0.0, e[1]) and traceBlocked(ksl, home, e[2], e[3], 45.0, e[1]) then
                any = true
            end
        end
        local now = os.clock()
        if any then
            outline.homeHiddenSince = outline.homeHiddenSince or now
            outline.homeClearSince = nil
        else
            outline.homeClearSince = outline.homeClearSince or now
            outline.homeHiddenSince = nil
        end
    else
        outline.homeHiddenSince, outline.homeClearSince, outline.revealing = nil, nil, false
    end
end

-- Whether the camera should be tilted up to see a hidden Spyro.
revealWanted = function()
    local now = os.clock()
    if outline.homeHiddenSince and now - outline.homeHiddenSince > CAM.REVEAL_AFTER then
        outline.revealing = true
    elseif outline.homeClearSince and now - outline.homeClearSince > CAM.REVEAL_RELEASE then
        outline.revealing = false
    end
    return outline.revealing == true
end

------------------------------------------------------------------------------
-- Silhouette: Spyro-shaped outline through walls
------------------------------------------------------------------------------
-- The game ships a VFX material that ignores depth, so it draws over walls:
-- M_VFX_Std_RoT (found by the material scan, 2026-12-21). While a Spyro is
-- hidden, its mesh materials are swapped for a tinted instance of it, so the
-- Spyro shows through the wall in its own shape; they're put back as soon as
-- it's visible. Used only if the material is allowed on skeletal meshes
-- (otherwise the engine draws its default grid material); else the box is used.
local SIL_MATERIAL = "/VFX_Spryo/Shared/Materials/M_VFX_Std_RoT.M_VFX_Std_RoT"
local SIL_COLOR_PARAMS = { "Color", "BaseColor", "Tint", "TintColor", "EmissiveColor", "Emissive", "Colour" }
local sil = {
    checked = false, ok = false, parent = nil,
    mids = {},   -- [label] = tinted material instance
    on = {},     -- [label] = { pawn, mesh, saved = {[slot] = material}, n }
    errLogged = false,
}

local function checkSilhouette()
    if sil.checked then return sil.ok end
    sil.checked = true
    local m = StaticFindObject(SIL_MATERIAL)
    if not valid(m) then
        log("Silhouette: %s isn't loaded; using the box marker", SIL_MATERIAL)
        return false
    end
    local function prop(n)
        local ok, v = pcall(function() return m[n] end)
        if ok then return v end
        return nil
    end
    local skel, nodepth, blend = prop("bUsedWithSkeletalMesh"), prop("bDisableDepthTest"), prop("BlendMode")
    log("Silhouette: %s skeletalMesh=%s noDepthTest=%s blendMode=%s", shortName(m),
        tostring(skel), tostring(nodepth), tostring(blend))
    if skel ~= true or nodepth ~= true then
        log("Silhouette: that material can't be used on Spyro; using the box marker")
        return false
    end
    sil.parent = m
    sil.ok = true
    log("Silhouette: on (hidden Spyros show in their own shape through walls)")
    return true
end

local function isSilMaterial(m)
    if not valid(m) then return false end
    local okn, n = pcall(function() return m:GetFullName() end)
    if okn and n:find("M_VFX_Std_RoT", 1, true) then return true end
    local okp, par = pcall(function() return m.Parent end)
    if okp and valid(par) then
        local okq, pn = pcall(function() return par:GetFullName() end)
        return okq and pn:find("M_VFX_Std_RoT", 1, true) ~= nil
    end
    return false
end

local function silMaterialFor(label, color, pawn)
    local mid = sil.mids[label]
    if valid(mid) then return mid end
    local kml = StaticFindObject("/Script/Engine.Default__KismetMaterialLibrary")
    if not valid(kml) then return nil end
    mid = kml:CreateDynamicMaterialInstance(pawn, sil.parent)
    if not valid(mid) then return nil end
    -- The material's parameter names aren't readable from Lua: try the usual
    -- color names (unknown names are ignored by the engine).
    for _, n in ipairs(SIL_COLOR_PARAMS) do
        pcall(function() mid:SetVectorParameterValue(FName(n), color) end)
    end
    sil.mids[label] = mid
    return mid
end

local function silApply(label, pawn, color)
    local mesh = pawn.Mesh
    if not valid(mesh) then return end
    local mid = silMaterialFor(label, color, pawn)
    if not mid then return end
    local n = mesh:GetNumMaterials()
    local saved = {}
    for i = 0, n - 1 do
        saved[i] = mesh:GetMaterial(i)
        mesh:SetMaterial(i, mid)
    end
    sil.on[label] = { pawn = pawn, mesh = mesh, saved = saved, n = n }
end

local function silRestore(label)
    local st = sil.on[label]
    sil.on[label] = nil
    if not st or not valid(st.mesh) then return end
    for i = 0, st.n - 1 do
        local m = st.saved[i]
        if valid(m) and not isSilMaterial(m) then st.mesh:SetMaterial(i, m) end
    end
end

local function silhouetteFrame()
    if not sil.ok then return end
    for label, pawn in pairs({ P1 = state.lastP1Pawn, P2 = state.pawn2 }) do
        local st = sil.on[label]
        local want = OUTLINE.ON and state.enabled and valid(pawn)
            and outline.hidden[shortName(pawn)] == true
        if st and (not want or st.pawn ~= pawn) then
            silRestore(label)
            st = nil
        end
        if want and not st then
            silApply(label, pawn, label == "P1" and OUTLINE.P1_COLOR or OUTLINE.P2_COLOR)
        end
    end
end

-- After a reload (Ctrl+R) a Spyro can still wear the silhouette material:
-- copy the slot back from the other Spyro (same character class).
local function recoverSilhouette()
    local pawns = {}
    for _, pc in ipairs(FindAllOf("PlayerController") or {}) do
        if valid(pc) and valid(pc.Pawn) and valid(pc.Pawn.Mesh) then table.insert(pawns, pc.Pawn) end
    end
    for _, p in ipairs(pawns) do
        local mesh = p.Mesh
        for i = 0, mesh:GetNumMaterials() - 1 do
            if isSilMaterial(mesh:GetMaterial(i)) then
                for _, q in ipairs(pawns) do
                    if q ~= p and valid(q.Mesh) then
                        local m = q.Mesh:GetMaterial(i)
                        if valid(m) and not isSilMaterial(m) then
                            mesh:SetMaterial(i, m)
                            log("Silhouette: restored %s material slot %d after a reload", shortName(p), i)
                            break
                        end
                    end
                end
            end
        end
    end
end

------------------------------------------------------------------------------
-- Marker widgets
------------------------------------------------------------------------------
-- Host: a new instance of a widget class the game already uses
-- (UI_GenericFullScreenContainer_C). Before it is shown, its widget tree root
-- is replaced by our own CanvasPanel holding one Image per player, so none of
-- the game's own layout is drawn. Positions are set through the canvas slots.
local marker = {
    tried = false, ok = false,
    widget = nil, canvas = nil,
    items = {},   -- { P1 = { image, slot, shown }, P2 = ... }
    wll = nil,
}
local HOST_CLASSES = { "UI_GenericFullScreenContainer_C" }

local function findHostClass()
    for _, name in ipairs(HOST_CLASSES) do
        local objs = FindAllOf(name)
        if objs then
            for _, o in ipairs(objs) do
                if valid(o) then
                    local cls = o:GetClass()
                    if valid(cls) then return cls end
                end
            end
        end
    end
    return nil
end

local function makeImage(tree, imageCls, color, label)
    local img = StaticConstructObject(imageCls, tree)
    if not valid(img) then return nil end
    -- See-through box (fallback when the silhouette can't be used). A hollow
    -- Border brush drew as thin broken lines (test 2026-12-21 15:22).
    pcall(function() img:SetColorAndOpacity({ R = color.R, G = color.G, B = color.B, A = 0.35 }) end)
    return img
end

local function setupMarkers()
    if marker.tried then return end
    local pc1 = state.pc1
    if not valid(pc1) then return end
    marker.tried = true
    local wbl = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
    local imageCls = StaticFindObject("/Script/UMG.Image")
    local canvasCls = StaticFindObject("/Script/UMG.CanvasPanel")
    if not valid(wbl) or not valid(imageCls) or not valid(canvasCls) then
        log("Outline: UMG classes not found")
        return
    end
    local hostCls = findHostClass()
    if not hostCls then
        log("Outline: no host widget class found (%s)", table.concat(HOST_CLASSES, ", "))
        return
    end
    local widget = wbl:Create(pc1, hostCls, pc1)
    if not valid(widget) then log("Outline: couldn't create %s", hostCls:GetFullName()); return end
    local tree = widget.WidgetTree
    if not valid(tree) then log("Outline: host has no widget tree"); return end
    local canvas = StaticConstructObject(canvasCls, tree)
    if not valid(canvas) then log("Outline: couldn't make a CanvasPanel"); return end
    tree.RootWidget = canvas

    for _, e in ipairs({ { "P1", OUTLINE.P1_COLOR }, { "P2", OUTLINE.P2_COLOR } }) do
        local img = makeImage(tree, imageCls, e[2], e[1])
        if valid(img) then
            local slot = canvas:AddChildToCanvas(img)
            if valid(slot) then
                pcall(function() slot:SetAutoSize(false) end)
                pcall(function() slot:SetAlignment({ X = 0.5, Y = 0.5 }) end)
                img:SetVisibility(2) -- Hidden until needed
                marker.items[e[1]] = { image = img, slot = slot, alpha = 0.0, visible = false }
            else
                log("Outline: %s marker has no canvas slot", e[1])
            end
        else
            log("Outline: couldn't make the %s marker image", e[1])
        end
    end
    if marker.items.P1 == nil and marker.items.P2 == nil then return end

    widget:AddToViewport(50)
    widget:SetVisibility(3) -- HitTestInvisible: never takes mouse clicks
    marker.widget, marker.canvas = widget, canvas
    marker.ok = true
    -- The host is a menu container class: make sure creating it didn't hand
    -- input to the UI (only during play, never while a menu is open).
    pcall(function()
        local gs = gameplayStatics()
        if gs and not gs:IsGamePaused(pc1) then wbl:SetInputMode_GameOnly(pc1) end
    end)
    log("Outline: markers ready (host %s)", shortName(widget))
end

-- Fade a marker toward shown/hidden (no hard on/off).
-- Each reload (Ctrl+R) used to leave its marker layer on screen, frozen.
-- Ours are game containers whose root is a CanvasPanel holding only 1-2 Images.
local function removeLeftoverMarkers()
    local n = 0
    for _, w in ipairs(FindAllOf("UI_GenericFullScreenContainer_C") or {}) do
        if valid(w) then
            local tree = w.WidgetTree
            local root = nil
            if valid(tree) then root = tree.RootWidget end
            if valid(root) and className(root) == "CanvasPanel" then
                local okc, count = pcall(function() return root:GetChildrenCount() end)
                local ours = okc and type(count) == "number" and count >= 1 and count <= 2
                if ours then
                    for i = 0, count - 1 do
                        local c = root:GetChildAt(i)
                        if not valid(c) or className(c) ~= "Image" then ours = false end
                    end
                end
                if ours then
                    pcall(function() w:RemoveFromParent() end)
                    n = n + 1
                end
            end
        end
    end
    if n > 0 then log("Removed %d leftover marker layer(s) from earlier reloads", n) end
end

local function showItem(item, show, dt)
    local target = show and 1.0 or 0.0
    local a = item.alpha or 0.0
    if dt then
        a = a + (target - a) * (1.0 - math.exp(-OUTLINE.FADE_SPEED * dt))
        if math.abs(a - target) < 0.02 then a = target end
    else
        a = target
    end
    local visible = a > 0.0
    if item.visible ~= visible then
        item.visible = visible
        item.image:SetVisibility(visible and 3 or 2) -- HitTestInvisible / Hidden
    end
    if item.alpha == nil or math.abs(a - item.alpha) > 0.01 or a == target then
        if item.alpha ~= a then item.image:SetRenderOpacity(a) end
        item.alpha = a
    end
end

-- Screen position and size (pixels) of a Spyro, from the camera's view.
local function projectPawn(pawn, cloc, crot, fov, vw, vh)
    local loc = pawn:K2_GetActorLocation()
    local yr, pr = math.rad(crot.Yaw), math.rad(crot.Pitch)
    local cy, sy, cp, sp = math.cos(yr), math.sin(yr), math.cos(pr), math.sin(pr)
    local fx, fy, fz = cp * cy, cp * sy, sp
    local rx, ry = -sy, cy
    local ux, uy, uz = -sp * cy, -sp * sy, cp
    local dx, dy, dz = loc.X - cloc.X, loc.Y - cloc.Y, loc.Z - cloc.Z
    local z = dx * fx + dy * fy + dz * fz
    if z < 20.0 then return nil end
    local x = dx * rx + dy * ry
    local y = dx * ux + dy * uy + dz * uz
    local t = math.tan(math.rad(fov) * 0.5)
    local half = vw * 0.5
    local sx = half + (x / (z * t)) * half
    local syy = vh * 0.5 - (y / (z * t)) * half
    local hh = 60.0
    local cc = pawn.CapsuleComponent
    if valid(cc) then hh = cc:GetScaledCapsuleHalfHeight() end
    local size = math.max(((hh * 2.0) / (z * t)) * half * 1.3, 28.0)
    return sx, syy, size
end

local function markerFrame(dt)
    if not marker.ok then return end
    local pc1 = state.pc1
    if not OUTLINE.ON or not state.enabled or not valid(pc1) or not valid(marker.widget) then
        for _, item in pairs(marker.items) do
            if valid(item.image) then showItem(item, false) end
        end
        return
    end
    local cmgr = pc1.PlayerCameraManager
    if not valid(marker.wll) then marker.wll = StaticFindObject("/Script/UMG.Default__WidgetLayoutLibrary") end
    local wll = marker.wll
    if not valid(cmgr) or not valid(wll) then return end
    local vs = wll:GetViewportSize(pc1)
    local vw, vh = vs.X, vs.Y
    if not vw or vw <= 0 then return end
    local scale = wll:GetViewportScale(pc1)
    if type(scale) ~= "number" or scale <= 0 then scale = 1.0 end
    local cloc, crot, fov = cmgr:GetCameraLocation(), cmgr:GetCameraRotation(), cmgr:GetFOVAngle()
    for label, pawn in pairs({ P1 = state.lastP1Pawn, P2 = state.pawn2 }) do
        local item = marker.items[label]
        if item and valid(item.image) and valid(item.slot) then
            local show = false
            local hidden = valid(pawn) and outline.hidden[shortName(pawn)] == true
            -- Keep following the Spyro while the marker fades out too.
            if valid(pawn) and (hidden or (item.alpha or 0) > 0) then
                local sx, sy, size = projectPawn(pawn, cloc, crot, fov, vw, vh)
                if sx then
                    -- Canvas units are DPI-scaled: pixels / viewport scale.
                    item.slot:SetPosition({ X = sx / scale, Y = sy / scale })
                    item.slot:SetSize({ X = size * 1.25 / scale, Y = size / scale })
                    show = hidden and not sil.ok
                end
            end
            showItem(item, show, dt)
        end
    end
end

-- One-time scan of loaded materials for anything that could draw a real
-- Spyro-shaped outline: post-process materials, or translucent ones that
-- ignore depth (draw through walls). Logged only; nothing is changed.
local function scanMaterials()
    local mats = FindAllOf("Material") or {}
    local post, noDepth = {}, {}
    for _, m in ipairs(mats) do
        if valid(m) then
            local okd, domain = pcall(function() return m.MaterialDomain end)
            local okz, nodepth = pcall(function() return m.bDisableDepthTest end)
            if okd and domain == 4 and #post < 25 then table.insert(post, m:GetFullName()) end
            if okz and nodepth == true and #noDepth < 25 then
                local oks, skel = pcall(function() return m.bUsedWithSkeletalMesh end)
                table.insert(noDepth, m:GetFullName() .. " (skeletal " .. tostring(oks and skel) .. ")")
            end
        end
    end
    log("Outline: scanned %d materials", #mats)
    log("Outline:   post-process materials (%d): %s", #post, table.concat(post, " | "))
    log("Outline:   draw-through-walls materials (%d): %s", #noDepth, table.concat(noDepth, " | "))
end

-- From maintain(): build the markers once both Spyros exist.
local function outlineMaintain(pawn1)
    if not OUTLINE.ON or not valid(state.pawn2) then return end
    if not marker.tried then
        local okc, silOk = pcall(checkSilhouette)
        if not okc then log("Silhouette check error: %s", tostring(silOk)) end
        if okc and silOk then
            marker.tried = true -- no box needed
        else
            local ok, err = pcall(setupMarkers)
            if not ok then log("Outline setup error: %s", tostring(err)) end
        end
        local oks, errs = pcall(scanMaterials)
        if not oks then log("Outline material scan error: %s", tostring(errs)) end
    end
end

-- Per-frame update on the game thread.
local function onFrame(dt)
    if type(dt) ~= "number" or dt <= 0 then dt = 1.0 / 60.0 end
    dt = math.min(dt, 0.1)
    local okt, errt = pcall(tetherTick)
    if not okt and not tether.errLogged then
        tether.errLogged = true
        log("boundary error: %s", tostring(errt))
    end
    local oko, erro = pcall(outlineTick, dt)
    if not oko and not outline.errLogged then
        outline.errLogged = true
        log("outline error: %s", tostring(erro))
    end
    local oks, errs = pcall(silhouetteFrame)
    if not oks and not sil.errLogged then
        sil.errLogged = true
        log("silhouette error: %s", tostring(errs))
    end
    local okd, errd = pcall(markerFrame, dt)
    if not okd and not outline.drawErrLogged then
        outline.drawErrLogged = true
        log("marker error: %s", tostring(errd))
    end
    if not cam.on then return end
    local ok, err = pcall(camTick, dt)
    if not ok and not cam.errLogged then
        cam.errLogged = true
        log("camera error: %s", tostring(err))
    end
end

-- THREADING RULE for this mod: all timed Lua runs on the game thread
-- (LoopInGameThread*), never LoopAsync. LoopAsync runs Lua on another thread
-- while hooks and this per-frame loop run Lua on the game thread; the two
-- corrupted the Lua state (bogus nil fields, "Ref was not function") and
-- crashed the game (2026-12-21).
LoopInGameThreadAfterFrames(1, function()
    if not cam.on and not (TETHER.ON and state.enabled) then return end
    -- Real frame time from the engine (0 while paused, so everything holds still).
    local dt = 1.0 / 60.0
    if valid(state.lastP1Pawn) then
        local gs = StaticFindObject("/Script/Engine.Default__GameplayStatics")
        if valid(gs) then
            local okd, d = pcall(function() return gs:GetWorldDeltaSeconds(state.lastP1Pawn) end)
            if okd and type(d) == "number" then dt = d end
        end
    end
    if dt <= 0 then return end
    onFrame(dt)
end)

------------------------------------------------------------------------------
-- Maintenance loop: auto-join, respawn, leash
------------------------------------------------------------------------------
local function distance(a, b)
    local dx, dy, dz = a.X - b.X, a.Y - b.Y, a.Z - b.Z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- "Is this Spyro dead/dying?" Learned from the F4 death probe (2026-12-21):
--  * P1 death: HandleDeath/OnDeath fire, MovementMode -> 0 (MOVE_None), then
--    the game gives P1 a new Spyro.
--  * P2 death (water/pit): world damage fires but HandleDeath never runs; P2
--    goes to MovementMode 5 (MOVE_Flying), vanishes, and stays stuck.
--  * BUT MovementMode 5 is also gliding (P1 enters it on every glide), so
--    mode 5 only counts with an invisible mesh, or when stuck in it 10+ s.
-- So: dead = IsDead(), or movement None, or actor hidden, or
--     (Flying and (mesh invisible or flying too long)).
local MODE_NONE, MODE_FLYING = 0, 5
local STUCK_FLYING_TICKS = 40 -- ~10 s

local function pawnLooksDead(pawn)
    local mode, hidden, isDead, meshVisible = nil, nil, nil, nil
    pcall(function()
        local cm = pawn.CharacterMovement
        if valid(cm) then mode = cm.MovementMode end
    end)
    pcall(function() hidden = pawn.bHidden end)
    pcall(function() isDead = pawn:IsDead() end)
    pcall(function()
        local mesh = pawn.Mesh
        if valid(mesh) then meshVisible = mesh:IsVisible() end
    end)

    local key = shortName(pawn)
    local stuckFlying = false
    if mode == MODE_FLYING then
        state.flySince[key] = state.flySince[key] or state.tick
        stuckFlying = (state.tick - state.flySince[key]) >= STUCK_FLYING_TICKS
    else
        state.flySince[key] = nil
    end

    local dead = (isDead == true) or (mode == MODE_NONE) or (hidden == true)
        or (mode == MODE_FLYING and (meshVisible == false or stuckFlying))
    local desc = string.format("MovementMode=%s hidden=%s IsDead=%s meshVisible=%s",
        tostring(mode), tostring(hidden), tostring(isDead), tostring(meshVisible))
    -- Only trust "dead" for a Spyro we've seen alive first. If a living Spyro
    -- already matches the guess, the guess is wrong for this game and is ignored,
    -- instead of respawning P2 forever or freezing the leash.
    if not dead then
        state.everAlive[key] = true
        return false, desc, mode
    end
    return state.everAlive[key] == true, desc, mode
end

-- Log each player's movement/hidden state when it changes, so the log shows
-- what death looks like even if the guess above is wrong.
local function trackLook(label, pawn)
    local _, desc = pawnLooksDead(pawn)
    if state.lastLook[label] ~= desc then
        state.lastLook[label] = desc
        log("%s state: %s", label, desc)
    end
end

local function respawnPlayer2(pawn1, reason)
    log("Respawning P2 next to P1 (%s)", reason)
    if valid(state.pawn2) then state.pawn2:K2_DestroyActor() end
    state.pawn2 = nil
    if valid(state.pc2) then spawnPawn2(state.pc2, pawn1) end
end

-- P2 can't pause. A pause menu opened from P2's pad never resumes, even with
-- the pad handed to P1 (2026-12-21), so while P2 is in the game (keyboard+pad
-- mode) we remove the gamepad keys from the menu-opening input actions. P1
-- keeps Esc. Changes live in memory only (InputSettings isn't saved), and are
-- restored when P2 leaves (F8) or the game restarts.
local PAD_BLOCKED_ACTIONS = { StartButton = true, SelectButton = true }
local padBlock = { active = false, removed = {} }

local function inputSettings()
    local s = StaticFindObject("/Script/Engine.Default__InputSettings")
    if valid(s) then return s end
    return nil
end

local function listBlockedPadMappings(settings)
    local out = {}
    settings.ActionMappings:ForEach(function(_, elem)
        local m = elem:get()
        local action = m.ActionName:ToString()
        local key = m.Key.KeyName:ToString()
        if PAD_BLOCKED_ACTIONS[action] and key:sub(1, 8) == "Gamepad_" then
            table.insert(out, { action = action, key = key })
        end
    end)
    return out
end

local function mappingStruct(action, key)
    return {
        ActionName = FName(action),
        Key = { KeyName = FName(key) },
        bShift = false, bCtrl = false, bAlt = false, bCmd = false,
    }
end

local function blockPadMenuButtons()
    if padBlock.active or CONFIG.INPUT_MODE ~= "keyboard_pad" then return end
    local settings = inputSettings()
    if not settings then
        log("InputSettings not found; P2 can still open menus")
        return
    end
    padBlock.active = true
    local found = listBlockedPadMappings(settings)
    for _, m in ipairs(found) do
        local ok, err = pcall(function() settings:RemoveActionMapping(mappingStruct(m.action, m.key), true) end)
        if ok then
            table.insert(padBlock.removed, m)
            log("Pad can't open menus: removed %s from %s", m.key, m.action)
        else
            log("Couldn't remove %s from %s: %s", m.key, m.action, tostring(err))
        end
    end
    local left = listBlockedPadMappings(settings)
    if #found == 0 then
        log("No gamepad keys bound to StartButton/SelectButton (already removed, or different names)")
    elseif #left > 0 then
        log("Warning: %d gamepad menu bindings are still there", #left)
    end
end

local function restorePadMenuButtons()
    if not padBlock.active then return end
    local settings = inputSettings()
    if settings then
        for _, m in ipairs(padBlock.removed) do
            pcall(function() settings:AddActionMapping(mappingStruct(m.action, m.key), true) end)
        end
        if #padBlock.removed > 0 then log("Pad menu buttons restored (%d)", #padBlock.removed) end
    end
    padBlock.active, padBlock.removed = false, {}
end
state.onP2Leave = restorePadMenuButtons

-- Menus belong to P1: the game builds pause menus for P1's controller even
-- when P2's pad opens them (2026-12-21: UI_GenericFullScreenContainer_C owned
-- by BP_Controller_Player_C_0). In keyboard+pad mode the pad drives P2, so it
-- couldn't press "Continue" and the game stayed paused. While paused, hand the
-- pad to P1 so it drives the menu like in the normal game; give it back after.
local function syncMenuInput()
    if CONFIG.INPUT_MODE ~= "keyboard_pad" then return end
    local gs = gameplayStatics()
    local ctx = valid(state.lastP1Pawn) and state.lastP1Pawn or findController(0)
    if not gs or not ctx then return end
    local ok, paused = pcall(function() return gs:IsGamePaused(ctx) end)
    if not ok then return end
    if paused and not state.menuMode then
        state.menuMode = true
        setGamepadOffset(false)
        log("Game paused: the pad now controls the menu (as P1)")
    elseif not paused and state.menuMode then
        state.menuMode = false
        setGamepadOffset(true)
        log("Game resumed: the pad controls P2 again")
    end
end

local function maintain()
    state.tick = state.tick + 1
    local okm, errm = pcall(syncMenuInput)
    if not okm then log("syncMenuInput error: %s", tostring(errm)) end
    if not state.enabled and not cam.on then return end
    if not state.enabled and cam.auto then
        -- P2 left: the camera came on for co-op, so go back to Spyro's own camera.
        cam.auto = false
        pcall(cameraOff)
        return
    end
    if not state.enabled then
        -- Co-op off but shared camera on (F2): just keep the camera attached.
        local pc1, pawn1 = getPlayer1()
        if pawn1 then
            state.pc1, state.lastP1Pawn = pc1, pawn1
            ensureCamera(pawn1)
        end
        return
    end

    local pc1, pawn1 = getPlayer1()
    if not pawn1 then
        -- Loading, cutscene or P1 respawning: wait.
        if state.p1SeenSince then log("P1 has no Spyro (loading/cutscene/death); waiting") end
        state.p1SeenSince = nil
        return
    end
    if state.lastP1Pawn ~= nil and state.lastP1Pawn ~= pawn1 then
        log("P1 has a new Spyro (%s)", shortName(pawn1))
    end
    state.lastP1Pawn = pawn1
    state.pc1 = pc1
    -- Keep the shared camera alive and re-attach it after respawns/cutscenes.
    if cam.on then ensureCamera(pawn1) end
    if not state.p1SeenSince then state.p1SeenSince = state.tick end
    if state.tick - state.p1SeenSince < CONFIG.P1_SETTLE_TICKS then return end

    refreshPlayer2()

    -- No P2 controller: create one (first join, or after the local player was removed).
    if not valid(state.pc2) then
        if state.tick - state.lastCreateFail < CONFIG.CREATE_RETRY_TICKS then return end
        if not ensureController2(pc1) then return end
        if CONFIG.INPUT_MODE == "keyboard_pad" and not getGamepadOffset() then
            setGamepadOffset(true)
        end
    end

    -- P2 is in the game: its pad can't open the pause/options menus.
    local okb, errb = pcall(blockPadMenuButtons)
    if not okb then log("blockPadMenuButtons error: %s", tostring(errb)) end

    -- No P2 Spyro: respawn after a short delay (death, level change, first join).
    if not valid(state.pawn2) then
        if not state.p2MissingSince then
            state.p2MissingSince = state.tick
            log("P2 has no Spyro; respawning in %.1f s", CONFIG.RESPAWN_TICKS * CONFIG.TICK_MS / 1000)
        end
        if state.tick - state.p2MissingSince >= CONFIG.RESPAWN_TICKS then
            if spawnPawn2(state.pc2, pawn1) then state.p2MissingSince = nil end
        end
        return
    end
    state.p2MissingSince = nil

    trackLook("P1", pawn1)
    trackLook("P2", state.pawn2)

    outlineMaintain(pawn1)

    -- Both Spyros are in: switch to the shared camera that frames them both.
    if CAM.AUTO_ON and not cam.on and not cam.userOff and valid(state.pawn2) then
        local okc, errc = pcall(cameraOn)
        if not okc then log("auto camera failed: %s", tostring(errc)) end
        cam.auto = cam.on
    end

    -- P2 dead: the game doesn't respawn P2 on its own, so do it ourselves.
    -- If P1 is in the same movement mode (e.g. both flying in a flight level),
    -- that mode is normal play, not death.
    local dead2, why2, mode2 = pawnLooksDead(state.pawn2)
    local dead1, _, mode1 = pawnLooksDead(pawn1)
    if dead2 and not dead1 and mode1 == mode2 and not why2:find("IsDead=true", 1, true) then
        dead2 = false
    end
    if dead2 then
        if not state.p2DeadSince then
            state.p2DeadSince = state.tick
            log("P2 looks dead (%s); respawning in %.1f s", why2, CONFIG.DEAD_RESPAWN_TICKS * CONFIG.TICK_MS / 1000)
        end
        if state.tick - state.p2DeadSince >= CONFIG.DEAD_RESPAWN_TICKS then
            state.p2DeadSince = nil
            respawnPlayer2(pawn1, why2)
        end
        return -- no leash while P2 is dead
    end
    state.p2DeadSince = nil

    -- P1 dying: don't drag P2 to wherever the game parks P1's dying Spyro.
    state.p1Dead = dead1
    if dead1 then return end

    -- Leash.
    if state.tick - state.lastLeash < CONFIG.LEASH_COOLDOWN_TICKS then return end
    local l1 = pawn1:K2_GetActorLocation()
    local l2 = state.pawn2:K2_GetActorLocation()
    local d = distance(l1, l2)
    if d > CONFIG.BIG_JUMP then
        -- Portal, or P1 dying and its Spyro parked far away: wait a bit so we
        -- follow P1's final position (or its new Spyro), not a transient one.
        if not state.bigJumpSince then
            state.bigJumpSince = state.tick
            log("P1 jumped %.0f away; P2 follows in %.1f s", d, CONFIG.BIG_JUMP_WAIT_TICKS * CONFIG.TICK_MS / 1000)
            return
        end
        if state.tick - state.bigJumpSince < CONFIG.BIG_JUMP_WAIT_TICKS then return end
    end
    state.bigJumpSince = nil
    if d > CONFIG.LEASH_DISTANCE then
        teleportNear(state.pawn2, pawn1, string.format("too far: %.0f", d))
        state.lastLeash = state.tick
    elseif l2.Z < l1.Z - CONFIG.FALL_DISTANCE then
        teleportNear(state.pawn2, pawn1, string.format("fell: %.0f below", l1.Z - l2.Z))
        state.lastLeash = state.tick
    end
end

LoopInGameThreadWithDelay(CONFIG.TICK_MS, function()
    local ok, err = pcall(maintain)
    if not ok then log("maintain error: %s", tostring(err)) end
end)

------------------------------------------------------------------------------
-- F6: discovery
------------------------------------------------------------------------------
local function cameraDiscovery()
    log("-- camera --")
    local pc1, pawn1 = getPlayer1()
    if pc1 then
        local cm = pc1.PlayerCameraManager
        if valid(cm) then
            log("P1 PlayerCameraManager: %s [%s]", shortName(cm), cm:GetClass():GetFullName())
        end
        local vt = pc1:GetViewTarget()
        if valid(vt) then
            log("P1 ViewTarget: %s [%s]", shortName(vt), vt:GetClass():GetFullName())
        end
    end
    refreshPlayer2()
    if valid(state.pc2) then
        local vt = state.pc2:GetViewTarget()
        if valid(vt) then
            log("P2 ViewTarget: %s [%s]", shortName(vt), vt:GetClass():GetFullName())
        end
    end
    for _, cls in ipairs({ "CameraComponent", "SpringArmComponent", "CameraActor" }) do
        local all = FindAllOf(cls) or {}
        log("%s instances: %d", cls, #all)
        for i, o in ipairs(all) do
            if i > 12 then break end
            if valid(o) then
                -- GetOwner() is often null (most actors have no owner); shortName handles that.
                local owner = shortName(o:GetOwner())
                log("  %s [%s] owner=%s", shortName(o), o:GetClass():GetFullName(), owner)
            end
        end
    end
    local n = 0
    for _, a in ipairs(FindAllOf("Actor") or {}) do
        if valid(a) then
            local cn = a:GetClass():GetFName():ToString()
            if cn:find("Cam") then
                n = n + 1
                if n <= 15 then log("  actor with 'Cam' in class: %s [%s]", shortName(a), a:GetClass():GetFullName()) end
            end
        end
    end
    log("Actors with 'Cam' in class name: %d", n)
end

local function discovery()
    log("---- discovery ----")
    log("Co-op: %s | input: %s", state.enabled and "on" or "off",
        getGamepadOffset() and "P1 keyboard, pad 1 -> P2" or "pad 1 -> P1, pad 2 -> P2")
    local pcs = FindAllOf("PlayerController") or {}
    log("PlayerControllers: %d", #pcs)
    for i, pc in ipairs(pcs) do
        if valid(pc) then
            log("  PC[%d] %s  ControllerId=%s", i, shortName(pc), tostring(controllerId(pc)))
            local pawn = pc.Pawn
            if valid(pawn) then
                local l = pawn:K2_GetActorLocation()
                log("    Pawn %s at (%.0f, %.0f, %.0f)", shortName(pawn), l.X, l.Y, l.Z)
                pcall(function()
                    local cm = pawn.CharacterMovement
                    if valid(cm) then log("    MovementMode %s", tostring(cm.MovementMode)) end
                end)
            else
                log("    (no pawn)")
            end
        end
    end
    local gm = FindFirstOf("GameModeBase")
    if valid(gm) then log("GameMode: %s", gm:GetClass():GetFullName()) end
    local ok, err = pcall(cameraDiscovery)
    if not ok then log("camera discovery error: %s", tostring(err)) end
    log("---- end discovery ----")
end

------------------------------------------------------------------------------
-- F3: input probe (from milestone 1)
------------------------------------------------------------------------------
local probe = { on = false, hooks = {}, last = {}, keyState = {} }
local INPUT_PREFIXES = { "InpAxisEvt", "InpActEvt", "InpAxisKeyEvt", "InpTchEvt", "InpVecEvt" }

local function isInputFn(name)
    for _, p in ipairs(INPUT_PREFIXES) do
        if name:sub(1, #p) == p then return true end
    end
    return false
end

local function collectInputFunctions(class, out, seen)
    local c = class
    while c ~= nil and c:IsValid() do
        c:ForEachFunction(function(fn)
            local name = fn:GetFName():ToString()
            if isInputFn(name) then
                local path = fn:GetFullName():gsub("^Function ", "")
                if not seen[path] then
                    seen[path] = true
                    table.insert(out, { name = name, path = path })
                end
            end
        end)
        c = c:GetSuperStruct()
    end
end

local POLL_KEYS = {
    { name = "Gamepad_FaceButton_Bottom", analog = false },
    { name = "Gamepad_LeftX", analog = true },
    { name = "Gamepad_LeftY", analog = true },
    { name = "SpaceBar", analog = false },
    { name = "W", analog = false },
}

local function pollRawInput()
    for _, id in ipairs({ 0, 1 }) do
        local pc = findController(id)
        if pc then
            for _, k in ipairs(POLL_KEYS) do
                local ok, val = pcall(function()
                    local fkey = { KeyName = FName(k.name) }
                    if k.analog then return pc:GetInputAnalogKeyState(fkey) end
                    if pc:IsInputKeyDown(fkey) then return 1.0 end
                    return 0.0
                end)
                local st
                if not ok then
                    st = "error: " .. tostring(val)
                elseif type(val) == "number" and math.abs(val) > 0.3 then
                    st = "active"
                else
                    st = "idle"
                end
                local sk = id .. k.name
                local prev = probe.keyState[sk]
                if prev ~= st then
                    probe.keyState[sk] = st
                    if not (prev == nil and st == "idle") then
                        log("RAW P%d %s %s", id + 1, k.name, st)
                    end
                end
            end
        end
    end
end

local function startProbe()
    refreshPlayer2()
    local classes, seenClass = {}, {}
    for _, pc in ipairs(FindAllOf("PlayerController") or {}) do
        if valid(pc) then
            for _, obj in ipairs({ pc, pc.Pawn }) do
                if valid(obj) then
                    local cls = obj:GetClass()
                    local cn = cls:GetFullName()
                    if not seenClass[cn] then
                        seenClass[cn] = true
                        table.insert(classes, cls)
                    end
                end
            end
        end
    end
    local fns, seen = {}, {}
    for _, cls in ipairs(classes) do collectInputFunctions(cls, fns, seen) end

    for _, f in ipairs(fns) do
        local fname = f.name
        local ok, pre, post = pcall(RegisterHook, f.path, function(self, value)
            local who = shortName(self:get())
            local v, keyName = nil, nil
            if value ~= nil then
                local okv, raw = pcall(function() return value:get() end)
                if okv then
                    if type(raw) == "number" then
                        v = raw
                    else
                        local okk, kn = pcall(function() return raw.KeyName:ToString() end)
                        if okk then keyName = kn end
                    end
                end
            end
            if v ~= nil and math.abs(v) < 0.2 then return end
            local key = who .. "|" .. fname
            local now = os.clock()
            if probe.last[key] and now - probe.last[key] < 0.5 then return end
            probe.last[key] = now
            if v ~= nil then
                log("INPUT %s -> %s (%.2f)", fname, who, v)
            elseif keyName then
                log("INPUT %s -> %s [key %s]", fname, who, keyName)
            else
                log("INPUT %s -> %s", fname, who)
            end
        end)
        if ok then
            table.insert(probe.hooks, { path = f.path, pre = pre, post = post })
        else
            log("  could not hook %s: %s", f.path, tostring(pre))
        end
    end
    probe.on = true
    probe.keyState = {}
    probe.loop = LoopInGameThreadWithDelay(100, function() pcall(pollRawInput) end)
    log("Input probe ON (%d input events hooked). Press F3 again to stop.", #probe.hooks)
end

local function stopProbe()
    if probe.loop then pcall(CancelDelayedAction, probe.loop) end
    probe.loop = nil
    for _, h in ipairs(probe.hooks) do
        pcall(UnregisterHook, h.path, h.pre, h.post)
    end
    log("Input probe OFF (%d hooks removed)", #probe.hooks)
    probe.hooks, probe.last, probe.on = {}, {}, false
end

local function toggleProbe()
    if probe.on then stopProbe() else startProbe() end
end

------------------------------------------------------------------------------
-- F4: death probe
-- Hooks game functions whose names mention death/damage/respawn on the Spyro,
-- controller and GameMode classes, and polls Spyro variables whose names
-- mention dead/health/state. Logs what fires and what changes, per player.
------------------------------------------------------------------------------
local dprobe = { on = false, hooks = {}, last = {}, props = {}, values = {} }
local DEATH_FN_WORDS = { "death", "die", "dead", "kill", "respawn", "damage", "hurt",
    "revive", "checkpoint", "health", "alive", "lives" }
local DEATH_PROP_WORDS = { "dead", "death", "die", "alive", "health", "lives", "respawn",
    "hurt", "damage", "invuln", "state" }
local SCALAR_PROPS = { BoolProperty = true, IntProperty = true, FloatProperty = true, ByteProperty = true }

local function hasWord(name, words)
    local l = name:lower()
    for _, w in ipairs(words) do
        if l:find(w, 1, true) then return true end
    end
    return false
end

-- The object's class and its parents, stopping before Engine/CoreUObject classes.
local function gameClassesOf(obj)
    local out = {}
    local c = obj:GetClass()
    while c ~= nil and c:IsValid() do
        local fn = c:GetFullName()
        if fn:find("/Script/Engine.", 1, true) or fn:find("/Script/CoreUObject.", 1, true) then break end
        table.insert(out, c)
        c = c:GetSuperStruct()
    end
    return out
end

local function playerLabel(obj)
    local n = shortName(obj)
    if valid(state.pawn2) and obj == state.pawn2 then return "P2 " .. n end
    if valid(state.pc2) and obj == state.pc2 then return "P2 " .. n end
    return n
end

local function pollDeathProps()
    local _, pawn1 = getPlayer1()
    refreshPlayer2()
    for label, pawn in pairs({ P1 = pawn1, P2 = state.pawn2 }) do
        if valid(pawn) then
            for _, name in ipairs(dprobe.props) do
                local ok, v = pcall(function() return pawn[name] end)
                if ok and (type(v) == "number" or type(v) == "boolean") then
                    local key = label .. "|" .. name
                    local prev = dprobe.values[key]
                    if prev ~= v then
                        dprobe.values[key] = v
                        if prev ~= nil then
                            log("DEATH-PROP %s %s: %s -> %s", label, name, tostring(prev), tostring(v))
                        end
                    end
                end
            end
        end
    end
end

local function startDeathProbe()
    refreshPlayer2()
    local pc1, pawn1 = getPlayer1()
    if not pawn1 then
        log("Death probe: no P1 Spyro yet")
        return
    end
    local gm = FindFirstOf("GameModeBase")
    local sources = { pawn1, pc1 }
    if valid(gm) then table.insert(sources, gm) end

    local seenClass, seenFn, seenProp = {}, {}, {}
    dprobe.props = {}
    for _, obj in ipairs(sources) do
        for _, c in ipairs(gameClassesOf(obj)) do
            local cn = c:GetFullName()
            if not seenClass[cn] then
                seenClass[cn] = true
                log("Death probe class: %s", cn)
                c:ForEachFunction(function(fn)
                    local name = fn:GetFName():ToString()
                    if name:sub(1, 3) ~= "Inp" and hasWord(name, DEATH_FN_WORDS) then
                        local path = fn:GetFullName():gsub("^Function ", "")
                        if not seenFn[path] then
                            seenFn[path] = true
                            local okh, pre, post = pcall(RegisterHook, path, function(self)
                                local who = playerLabel(self:get())
                                local key = who .. "|" .. name
                                local now = os.clock()
                                if dprobe.last[key] and now - dprobe.last[key] < 1.0 then return end
                                dprobe.last[key] = now
                                log("DEATH-FN %s on %s", name, who)
                            end)
                            if okh then
                                table.insert(dprobe.hooks, { path = path, pre = pre, post = post })
                            end
                        end
                    end
                end)
                if obj == pawn1 then
                    c:ForEachProperty(function(p)
                        pcall(function()
                            local name = p:GetFName():ToString()
                            if hasWord(name, DEATH_PROP_WORDS) and not seenProp[name] then
                                seenProp[name] = true
                                local ptype = p:GetClass():GetFName():ToString()
                                if SCALAR_PROPS[ptype] then
                                    table.insert(dprobe.props, name)
                                else
                                    log("  (not polled: %s %s)", ptype, name)
                                end
                            end
                        end)
                    end)
                end
            end
        end
    end
    log("Death probe: %d functions hooked, %d variables polled: %s", #dprobe.hooks, #dprobe.props,
        table.concat(dprobe.props, ", "))
    dprobe.values = {}
    dprobe.on = true
    dprobe.loop = LoopInGameThreadWithDelay(250, function() pcall(pollDeathProps) end)
    log("Death probe ON. Let P2 die, wait 5 s, let P1 die, then press F4 again.")
end

local function stopDeathProbe()
    if dprobe.loop then pcall(CancelDelayedAction, dprobe.loop) end
    dprobe.loop = nil
    for _, h in ipairs(dprobe.hooks) do
        pcall(UnregisterHook, h.path, h.pre, h.post)
    end
    log("Death probe OFF (%d hooks removed)", #dprobe.hooks)
    dprobe.hooks, dprobe.last, dprobe.on = {}, {}, false
end

local function toggleDeathProbe()
    if dprobe.on then stopDeathProbe() else startDeathProbe() end
end

------------------------------------------------------------------------------
-- Pause / input diagnostics and F11 "unstick"
-- P2's pad Options button opens the pause menu for P2's controller; after
-- "Continue" the game got stuck (2026-12-21). These log what's stuck and undo it.
------------------------------------------------------------------------------
local function worldContext()
    if valid(state.lastP1Pawn) then return state.lastP1Pawn end
    local pc1 = findController(0)
    if pc1 then return pc1 end
    return nil
end

local function inputDiagnostics(tag)
    local gs = gameplayStatics()
    local ctx = worldContext()
    if gs and ctx then
        local okp, paused = pcall(function() return gs:IsGamePaused(ctx) end)
        log("[%s] game paused: %s", tag, okp and tostring(paused) or "?")
    end
    for _, id in ipairs({ 0, 1 }) do
        local pc = findController(id)
        if pc then
            local moveIgn, lookIgn, cursor, inputOn = "?", "?", "?", "?"
            pcall(function() moveIgn = tostring(pc:IsMoveInputIgnored()) end)
            pcall(function() lookIgn = tostring(pc:IsLookInputIgnored()) end)
            pcall(function() cursor = tostring(pc.bShowMouseCursor) end)
            pcall(function() inputOn = tostring(pc:InputEnabled()) end)
            local vt = pc:GetViewTarget()
            log("[%s] P%d %s: moveIgnored=%s lookIgnored=%s inputEnabled=%s cursor=%s viewTarget=%s",
                tag, id + 1, shortName(pc), moveIgn, lookIgn, inputOn, cursor, shortName(vt))
        end
    end
    -- Visible UI widgets (pause menus etc.).
    local shown = {}
    for _, w in ipairs(FindAllOf("UserWidget") or {}) do
        if valid(w) then
            local okv, inVp = pcall(function() return w:IsInViewport() end)
            if okv and inVp then
                local owner = "?"
                pcall(function() owner = shortName(w:GetOwningPlayer()) end)
                table.insert(shown, shortName(w) .. "(owner " .. owner .. ")")
                if #shown >= 15 then break end
            end
        end
    end
    log("[%s] widgets in viewport: %s", tag, #shown > 0 and table.concat(shown, ", ") or "none")
end

local function unstick()
    inputDiagnostics("before unstick")
    local gs = gameplayStatics()
    local ctx = worldContext()
    if gs and ctx then pcall(function() gs:SetGamePaused(ctx, false) end) end
    local wbl = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
    for _, id in ipairs({ 0, 1 }) do
        local pc = findController(id)
        if pc then
            pcall(function() pc:ResetIgnoreMoveInput() end)
            pcall(function() pc:ResetIgnoreLookInput() end)
            pcall(function() pc.bShowMouseCursor = false end)
            if valid(wbl) then pcall(function() wbl:SetInputMode_GameOnly(pc) end) end
            if valid(pc.Pawn) then pcall(function() pc.Pawn:EnableInput(pc) end) end
        end
    end
    log("Unstick: unpaused, reset ignored input, game-only input mode for both players")
    inputDiagnostics("after unstick")
end

------------------------------------------------------------------------------
-- Keys
------------------------------------------------------------------------------
local function onGameThread(fn)
    return function()
        ExecuteInGameThread(function()
            local ok, err = pcall(fn)
            if not ok then log("error: %s", tostring(err)) end
        end)
    end
end

local function teleportKey()
    refreshPlayer2()
    local _, pawn1 = getPlayer1()
    if not valid(state.pawn2) or not pawn1 then
        log("Nothing to teleport")
        return
    end
    teleportNear(state.pawn2, pawn1, "F7")
end

RegisterKeyBind(Key.F5, onGameThread(joinPlayer2))
RegisterKeyBind(Key.F8, onGameThread(leavePlayer2))
RegisterKeyBind(Key.F7, onGameThread(teleportKey))
RegisterKeyBind(Key.F9, onGameThread(function() setGamepadOffset(not getGamepadOffset()) end))
RegisterKeyBind(Key.F6, onGameThread(discovery))
RegisterKeyBind(Key.F3, onGameThread(toggleProbe))
RegisterKeyBind(Key.F4, onGameThread(toggleDeathProbe))
RegisterKeyBind(Key.F2, onGameThread(toggleCamera))
RegisterKeyBind(Key.F11, onGameThread(unstick))

-- After a Ctrl+R hot reload with the shared camera on, players would be left
-- looking through our old, now-unmanaged camera. Our camera is a plain
-- CameraActor with no owner (the game's own are owned by a camera manager,
-- cutscene ones have names like BiancaCamera), so find it, put the view back
-- on the Spyro, and remove it.
local function recoverStaleCamera()
    for _, pc in ipairs(FindAllOf("PlayerController") or {}) do
        if valid(pc) and valid(pc.Pawn) then
            local vt = pc:GetViewTarget()
            if valid(vt) and vt:GetClass():GetFullName() == "Class /Script/Engine.CameraActor"
                and shortName(vt):sub(1, 12) == "CameraActor_" and not valid(vt:GetOwner()) then
                log("Removing leftover shared camera %s", shortName(vt))
                pc:SetViewTargetWithBlend(pc.Pawn, 0.0, 0, 0.0, false)
                vt:K2_DestroyActor()
            end
        end
    end
end

ExecuteInGameThread(function()
    local ok, err = pcall(recoverStaleCamera)
    if not ok then log("recoverStaleCamera error: %s", tostring(err)) end
    local okm, errm = pcall(removeLeftoverMarkers)
    if not okm then log("removeLeftoverMarkers error: %s", tostring(errm)) end
    local oks, errs = pcall(recoverSilhouette)
    if not oks then log("recoverSilhouette error: %s", tostring(errs)) end
    local okd, errd = pcall(inputDiagnostics, "on load")
    if not okd then log("inputDiagnostics error: %s", tostring(errd)) end
    if CAM.ON_AT_START then pcall(cameraOn) end
end)

ExecuteInGameThread(function()
    pcall(function()
        if CONFIG.INPUT_MODE == "keyboard_pad" then setGamepadOffset(true) else setGamepadOffset(false) end
    end)
end)

log("loaded (auto-join %s, input %s). F2 shared camera | F11 unstick | F5 join | F8 leave | F7 teleport P2 | F9 input | F6 discovery | F3 input probe | F4 death probe",
    CONFIG.AUTO_JOIN and "on" or "off", CONFIG.INPUT_MODE)

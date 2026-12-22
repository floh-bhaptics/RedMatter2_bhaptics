-- RedMatter2_bhaptics
-- UE4SS Lua mod for Red Matter 2 (Vertical Robot, Unreal Engine 4.27)
-- Triggers haptic feedback on bHaptics devices via bhaptics_wrapper.dll
--
-- NO HOOKS ON PURPOSE. Nearly everything in this game is C++ code that calls itself
-- directly, so there is nothing to hook. Everything is read from the game's objects in
-- one loop instead. The best source are the sounds: the game creates an object for most
-- sounds it plays, and their names tell what is happening. See README_build.md.

local APP_ID  = "6b298483e496b30e885c749b"
local API_KEY = "NWaZQOgKaPVtn7Xq93ET"

local MOD_VERSION = "1.0.0"  -- keep in sync with the release tag (v1.0.0)
local MOD_TAG     = "[RedMatter2_bhaptics] "
local DEBUG       = false    -- true: log effects, sounds and state changes. Set to false for a release!

-- ─── Tuning ───────────────────────────────────────────────────────────────────

local PAUSE_MS        = 16      -- pause between two passes
local PROJECTILE_MS   = 30      -- enemy projectiles, for the direction of a hit
local HEALTH_MS       = 50
local MENU_MS         = 200     -- is the menu open?
local SEARCH_MS       = 2000    -- how often the local player is searched for at the start
local READY_MS        = 3000    -- the same player has to be there for so long and for
local READY_PASSES    = 60      -- so many passes before anything plays
local HEARTBEAT_MS    = 1000    -- low-health heartbeat interval
local LOOP_GRACE_MS   = 120     -- a repeated effect stops this long after its reason is gone

local LOW_HEALTH      = 0.35    -- heartbeat below this share of the maximum health
local MIN_DAMAGE      = 0.01    -- smaller losses are ignored (share of the maximum)
local HIT_PAUSE_MS    = 150     -- at most one impact in this time
local RECOIL_PAUSE_MS = 110     -- the same shot is noticed in several ways
local SHOT_RANGE      = 400     -- an own projectile that starts this close to the gun was just fired, in cm
local THREAT_RANGE    = 300     -- an enemy projectile this close may be the one that hits, in cm
local THREAT_MS       = 400     -- ... for this long
local FAST_FALL       = 700     -- landing at this speed has full intensity, in cm/s
local EXPLOSION_NEAR  = 300     -- full intensity up to this distance, in cm
local EXPLOSION_FAR   = 2500    -- nothing beyond this distance

local HAND_RANGE      = 45      -- a sound this close to a hand comes from what the hand does, in cm
local RUMBLE_GAP_MS   = 60      -- between two controllerhaptic effects on the same hand
local RUMBLE_QUIET_MS = 150     -- no controllerhaptic so soon after another effect on that hand
local PLUG_OUT        = 14      -- the hacking plug is out of its socket beyond this distance, in cm
local DROID_EXPLOSION = 0.5     -- droids blow up so often that it is weaker than other explosions
local GLITCH_MAX_MS   = 10000   -- a glitch that lasts longer is not a glitch

-- ─── Logging ──────────────────────────────────────────────────────────────────

local function Log(msg)
    print(MOD_TAG .. tostring(msg) .. "\n")
end

local function Debug(fmt, ...)
    if DEBUG then Log(string.format(fmt, ...)) end
end

local reportedErrors = {}
local function LogOnce(msg)
    if reportedErrors[msg] then return end
    reportedErrors[msg] = true
    Log(msg)
end

-- ─── Load DLLs ────────────────────────────────────────────────────────────────

local ok, bhaptics = pcall(require, "bhaptics_wrapper")
if not ok then
    Log("ERROR: Could not load bhaptics_wrapper.dll")
    Log(tostring(bhaptics))
    return
end

-- read(address, size): string, or nil if it can't be read. See native\memory_reader.c
local readOk, ReadMemory = pcall(require, "memory_reader")
if not readOk then
    Log("ERROR: Could not load memory_reader.dll, most effects won't work.")
    Log(tostring(ReadMemory))
    ReadMemory = function() return nil end
end

-- Tells if this is the game's main thread. See native\game_thread.c for the odd way to call it.
local IsGameThread
do
    local path = package.searchpath("game_thread", package.cpath)
    local func = path and package.loadlib(path, "is_game_thread")
    if func then
        IsGameThread = function() return func(true) == true end
        IsGameThread()      -- finds the main thread, which takes a moment
    else
        Log("WARNING: Could not load game_thread.dll. The game might crash now and then, or not close completely.")
    end
end

local LOG_ONLY = APP_ID == "" or API_KEY == ""

-- ─── General helpers ──────────────────────────────────────────────────────────

local NONE = -100000        -- time of something that hasn't happened yet

local function NowMs()
    return os.clock() * 1000
end

-- True if the same key was used less than ms ago
local lastUse = {}
local function Throttled(key, ms)
    local now = NowMs()
    if lastUse[key] and now - lastUse[key] < ms then return true end
    lastUse[key] = now
    return false
end

local function Clamp(value, low, high)
    return math.max(low, math.min(high, value))
end

local function IsValid(obj)
    if obj == nil then return false end
    local ran, valid = pcall(function() return obj:IsValid() end)
    return ran and valid == true
end

-- Object property, nil if it isn't a valid object
local function Prop(obj, name)
    if obj == nil then return nil end
    local ran, value = pcall(function() return obj[name] end)
    if ran and IsValid(value) then return value end
    return nil
end

-- Number or boolean property
local function Value(obj, name)
    if obj == nil then return nil end
    local ran, value = pcall(function() return obj[name] end)
    if ran and (type(value) == "number" or type(value) == "boolean") then return value end
    return nil
end

-- Result of a function of an object, nil if that fails
local function Call(obj, name, ...)
    local args = { ... }
    local ran, value = pcall(function() return obj[name](obj, table.unpack(args)) end)
    if ran then return value end
    LogOnce("Could not call " .. name .. ": " .. tostring(value))
    return nil
end

-- Full path of an object without the class name in front
local function PathOf(obj)
    if not IsValid(obj) then return nil end
    local ran, name = pcall(function() return obj:GetFullName() end)
    if not ran or type(name) ~= "string" then return nil end
    return name:match("^%S+%s+(.+)$") or name
end

local function AddressOf(obj)
    if not IsValid(obj) then return nil end
    local ran, address = pcall(function() return obj:GetAddress() end)
    return ran and type(address) == "number" and address ~= 0 and address or nil
end

-- Copies X/Y/Z out of whatever UE4SS hands us (struct userdata or table)
local function ToVector(v)
    if v == nil then return nil end
    local ran, x, y, z = pcall(function() return v.X, v.Y, v.Z end)
    if ran and type(x) == "number" and type(y) == "number" and type(z) == "number" then
        return { X = x, Y = y, Z = z }
    end
    return nil
end

local function LocationOf(component)
    if not IsValid(component) then return nil end
    local ran, location = pcall(function() return component:K2_GetComponentLocation() end)
    return ran and ToVector(location) or nil
end

-- Where the head is
local function HeadLocation(player)
    local ran, location = pcall(function()
        return player.Controller.PlayerCameraManager:GetCameraLocation()
    end)
    return ran and ToVector(location) or nil
end

local function Distance(a, b)
    return math.sqrt((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2 + (a.Z - b.Z) ^ 2)
end

-- ─── Memory layout ────────────────────────────────────────────────────────────
-- Where Unreal 4.27 keeps things. Most of it is also in the header dump; the ones marked
-- with * have no name there and follow from the gaps around them. They are checked before
-- they are used (see FindOwnedComponents and SpawnTick).

local OBJECT_HEADER       = 0x28    -- UObject: class at 0x10, name at 0x18
local ACTOR_ROOT          = 0x130   -- AActor.RootComponent
local ACTOR_COMPONENTS    = 0x1A0   -- * AActor.OwnedComponents
local LEVEL_ACTORS        = 0x98    -- * ULevel.Actors
local CONTROLLER_RUMBLE   = 0x350   -- APlayerController.ActiveForceFeedbackEffects
local COMPONENT_LOCATION  = 0x11C   -- USceneComponent.RelativeLocation
local HANDLE_GRABBED      = 0xB0    -- UPhysicsHandleComponent.GrabbedComponent
local LIFE_FROM, LIFE_TO  = 0xE4, 0x178     -- * UPlayerDamageComponent: values without a name

-- The part of an audio component that is needed, and where things are in it
local AUDIO_FROM, AUDIO_SIZE = 0x88, 0x1B4
local AUDIO_ACTIVE   = 0x8A - AUDIO_FROM + 1        -- lowest bit
local AUDIO_PARENT   = 0xC0 - AUDIO_FROM + 1
local AUDIO_LOCATION = 0x11C - AUDIO_FROM + 1
local AUDIO_SOUND    = 0x1F8 - AUDIO_FROM + 1
local AUDIO_VOLUME   = 0x238 - AUDIO_FROM + 1

local function IsPointer(value)
    return value > 0x10000 and value < 0x7FFFFFFFFFFF and value % 8 == 0
end

local function ReadPointer(address)
    local bytes = ReadMemory(address, 8)
    local value = bytes and string.unpack("<i8", bytes)
    return value and IsPointer(value) and value or nil
end

-- Data pointer and number of entries of an array, nil if it can't be one
local function ReadArray(address, limit)
    local bytes = ReadMemory(address, 16)
    if bytes == nil then return nil end
    local data, count, max = string.unpack("<i8i4i4", bytes)
    if count < 1 or count > max or max > limit or not IsPointer(data) then return nil end
    return data, count
end

-- Unreal splits "Pistol_shot_3" into a text and the number 4, which is one more than what
-- you see; 0 means that there is no number. UE4SS always adds "_0" to a name that is made
-- from its index alone, so that has to go.
local nameCache = {}        -- index of a name -> text without the number
local function NameText(index, number)
    local text = nameCache[index]
    if text == nil then
        local ran, value = pcall(function() return FName(index):ToString() end)
        text = ran and type(value) == "string" and value:gsub("_0$", "") or "?"
        nameCache[index] = text
    end
    if number ~= nil and number > 0 then return text .. "_" .. (number - 1) end
    return text
end

-- Class address, name and number of an object, nil if there is none
local function ReadObject(address)
    local bytes = ReadMemory(address, OBJECT_HEADER)
    if bytes == nil then return nil end
    local class, name, number = string.unpack("<i8i4I4", bytes, 0x11)
    if not IsPointer(class) or name < 0 then return nil end
    return class, name, number
end

local classNames = {}       -- address of a class -> name
local function ClassName(class)
    local text = classNames[class]
    if text == nil then
        local _, name, number = ReadObject(class)
        text = name and NameText(name, number) or "?"
        classNames[class] = text
    end
    return text
end

-- ─── State ────────────────────────────────────────────────────────────────────
-- Only addresses are kept between passes, never the objects themselves: a stale object
-- reference can crash the game after a level change. The one exception is the engine's
-- local player, which stays the same until the game is closed.

local localPlayer
local playerPath, playerAddress, playerSince, playerPasses, ready = nil, nil, 0, 0, false
local paused = false

local life              -- share of the maximum health, nil = not known yet
local lifeSlots         -- offset -> maximum: values that could be the health
local lifeSlot          -- the one that is
local owners            -- address of an actor -> its audio components
local playing           -- sound name -> { any = true, L = true, R = true }, for this pass
local actorList, actorsSeen, projectiles
local threat            -- { dx, dy, at }: last enemy projectile close to the player
local rumbles           -- list of running rumble effects
local plugOutAt           -- since when the plug seems to be out
local plug              -- hacking plug: "socket", "out" or "port"
local tools, highlight, recoiling, held, shot, glitchSince, glitchShown, damageShown, whiteShown, dying
local place, placeAt, fallSpeed, fallAt     -- place: of the head
local handEffectAt = { L = NONE, R = NONE }
local wasInGame = false     -- the last player was the one of the story

local function ResetState()
    life, lifeSlots, lifeSlot = nil, nil, nil
    owners, playing = {}, {}
    actorList, actorsSeen, projectiles = nil, nil, {}
    threat = nil
    rumbles = nil
    plug, plugOutAt = nil, nil
    tools, highlight, recoiling, held, shot = {}, {}, {}, {}, {}
    glitchSince, glitchShown, damageShown, whiteShown, dying = nil, nil, nil, nil, nil
    place, placeAt, fallSpeed, fallAt = nil, 0, 0, NONE
end
ResetState()

-- ─── bHaptics play helpers ────────────────────────────────────────────────────
-- Event names are CamelCase here for readability; they are converted to lower case, as in
-- the developer portal, before they go to the SDK. _L and _R are the player's real hands.

-- The SDK accepts events that don't exist, so the first time that an event is sent, the
-- mod looks if it really plays.
local checks = {}           -- event name -> time it was sent, or true if it is done

local function CheckEvents()
    for eventName, at in pairs(checks) do
        if at ~= true then
            if bhaptics.is_playing_by_event_id(eventName) == true then
                checks[eventName] = true
            elseif NowMs() - at > 500 then
                checks[eventName] = true
                LogOnce("'" .. eventName .. "' was sent but didn't play. Is it in the developer portal, with this exact name?")
            end
        end
    end
end

-- Always plays, even if the same event is still running
local function Effect(eventName, intensity, angleX)
    intensity = intensity or 1.0
    angleX    = (angleX or 0.0) % 360
    Debug("Effect %s (intensity %.2f, angle %.0f)", eventName, intensity, angleX)
    local side = eventName:match("_([LR])$")
    if side and not eventName:find("^ControllerHaptic") then handEffectAt[side] = NowMs() end
    if LOG_ONLY then return end
    local reqId = bhaptics.play_param(eventName:lower(), 0, intensity, 1.0, angleX, 0.0)
    if type(reqId) == "number" and reqId < 0 then
        LogOnce("Could not play '" .. eventName:lower() .. "' - does the event exist in the developer portal?")
    end
    checks[eventName:lower()] = checks[eventName:lower()] or NowMs()
end

local function IsRunning(eventName)
    return not LOG_ONLY and bhaptics.is_playing_by_event_id(eventName:lower()) == true
end

-- Skipped while the same event is still running
local function EffectOnce(eventName, intensity, angleX)
    if not IsRunning(eventName) then Effect(eventName, intensity, angleX) end
end

-- Effects that repeat as long as something lasts. The pattern starts again when it is
-- over and is stopped at the end, so it can have any length.
local loops = {}            -- event name -> { on = last time it was wanted, at = last start }

local function StopEffect(eventName)
    if LOG_ONLY then return end
    local ran, err = pcall(bhaptics.stop_by_event_id, eventName:lower())
    if not ran then LogOnce("Could not stop '" .. eventName:lower() .. "': " .. tostring(err)) end
end

local function StopLoop(eventName)
    if loops[eventName] == nil then return end
    loops[eventName] = nil
    Debug("Stop %s", eventName)
    StopEffect(eventName)
end

local function StopAllLoops()
    for eventName in pairs(loops) do StopLoop(eventName) end
end

local function Loop(eventName, wanted, intensity)
    local now, loop = NowMs(), loops[eventName]
    if wanted then
        if loop == nil then
            loop = { on = now, at = now }
            loops[eventName] = loop
            Effect(eventName, intensity)
        elseif now - loop.at > 100 and not IsRunning(eventName) and not LOG_ONLY then
            -- Not through Effect(): one line in the log per loop is enough
            loop.at = now
            bhaptics.play_param(eventName:lower(), 0, intensity or 1.0, 1.0, 0.0, 0.0)
        end
        loop.on = now
        local side = eventName:match("_([LR])$")
        if side then handEffectAt[side] = now end
    elseif loop ~= nil and now - loop.on > LOOP_GRACE_MS then
        StopLoop(eventName)
    end
end

-- Mild effect for all the small things a hand does. Skipped if the hand just had another one.
local function ControllerHaptic(side, intensity, reason)
    if NowMs() - handEffectAt[side] < RUMBLE_QUIET_MS then return end
    if Throttled("ControllerHaptic" .. side, RUMBLE_GAP_MS) then return end
    if IsRunning("ControllerHaptic_" .. side) then return end
    Debug("Hand %s: %s", side, reason)
    Effect("ControllerHaptic_" .. side, intensity)
end

-- ─── Direction ────────────────────────────────────────────────────────────────

-- bHaptics angle of a world direction that points from the player to the source.
-- 0 = front, counter-clockwise: 90 = left, 180 = back, 270 = right. nil if unknown
local function VestAngle(player, dx, dy)
    if math.abs(dx) < 0.001 and math.abs(dy) < 0.001 then return nil end
    local ran, yaw = pcall(function()
        return player.Controller.PlayerCameraManager:GetCameraRotation().Yaw
    end)
    if not ran or type(yaw) ~= "number" then return nil end
    return (yaw - math.deg(math.atan(dy, dx))) % 360
end

-- ─── Hands ────────────────────────────────────────────────────────────────────
-- There are two controllers: one with the gun, one with scanner, lamp and light pills.
-- For left-handed players they are swapped, so the side comes from the tracked hand.

local function ReadHand(actor, isGun)
    if not IsValid(actor) then return nil end
    local side
    pcall(function() side = actor.VRControllerCmp.MotionSource:ToString() end)
    if side == "Left" then side = "L" elseif side == "Right" then side = "R"
    else side = isGun and "R" or "L" end
    return { actor = actor, side = side, address = AddressOf(actor) }
end

-- gun, tool: tables with actor, side and address, or nil
local function ReadHands(player)
    local a, b = Call(player, "GetLeftController", true), Call(player, "GetRightController", true)
    local gun, tool
    for _, actor in pairs({ a, b }) do
        if Prop(actor, "Gun") ~= nil then gun = gun or ReadHand(actor, true)
        elseif Prop(actor, "LanternLight") ~= nil then tool = tool or ReadHand(actor, false) end
    end
    if gun and tool and gun.side == tool.side then
        LogOnce("Both controllers claim to be the same hand, going by their type.")
        gun.side, tool.side = "R", "L"
    end
    return gun, tool
end

-- Side of the hand that is closest to a location, nil if none is close
local function HandNear(hands, location)
    local best, distance = nil, HAND_RANGE
    for _, hand in pairs(hands) do
        local at = LocationOf(Prop(hand.actor, "Mesh"))
        local d = at and Distance(at, location) or distance
        if d < distance then best, distance = hand.side, d end
    end
    return best, distance
end

local function IsShown(component)
    return Value(component, "bVisible") == true and Value(component, "bHiddenInGame") ~= true
end

local function ToolSwitch(side, reason)
    if Throttled("ToolSwitch" .. side, 700) then return end
    Debug("Tool switched on hand %s: %s", side, reason)
    Effect("ToolSwitch_" .. side)
end

local function Recoil(side, reason)
    if Throttled("Recoil", RECOIL_PAUSE_MS) then return end
    Debug("Shot: %s", reason)
    Effect("Recoil_" .. side)
end

local function HandTick(hand, isGun)
    if hand == nil then return end
    local side = hand.side
    local anim = Prop(Prop(hand.actor, "Mesh"), "AnimScriptInstance")
    local gunAnim = isGun and Prop(Prop(hand.actor, "Gun"), "AnimScriptInstance") or nil

    -- Which tool is out. The animation only tells for the hand with the scanner.
    if anim ~= nil and not isGun then
        local tool = Value(anim, "TweezersOn") and "claws"
            or Value(anim, "ScreenOn") and "scanner"
            or Value(anim, "LanternOn") and "lamp" or "none"
        if tools.tool ~= nil and tools.tool ~= tool then ToolSwitch(side, tools.tool .. " -> " .. tool) end
        tools.tool = tool
    end
    if isGun then
        -- Not by what is visible: the claws flicker while shooting
        local retracted = gunAnim and Value(gunAnim, "Retracted")
        if retracted ~= nil then
            if tools.gun ~= nil and tools.gun ~= retracted then
                ToolSwitch(side, retracted and "gun -> claws" or "claws -> gun")
            end
            tools.gun = retracted
        end
    end

    -- Something is attached to the hand or let go
    for _, name in ipairs({ "PhysicsHandle", "ControllerHandle" }) do
        local handle = AddressOf(Prop(hand.actor, name))
        local component = handle and ReadPointer(handle + HANDLE_GRABBED) or 0
        local key = side .. name
        if handle and held[key] ~= nil and held[key] ~= component then
            Debug("Hand %s: %s %s", side, name, component ~= 0 and "grabbed something" or "let go")
            if component ~= 0 then ControllerHaptic(side, 0.5, "grab") end
        end
        held[key] = handle and component or nil
    end

    if gunAnim ~= nil then
        local now = Value(gunAnim, "Recoiling") == true
        if now and recoiling.gun == false then Recoil(side, "gun animation") end
        recoiling.gun = now
    end

    -- Lit up as soon as there is something that can be pulled
    local light = Prop(hand.actor, "ForceHighlight")
    if light ~= nil then
        local on = IsShown(light) and (Value(light, "Intensity") or 0) > 0
        if on and highlight[side] == false and not Throttled("ForceLock" .. side, 250) then
            Effect("ForceLock_" .. side)
        end
        highlight[side] = on
    end
end

-- ─── Controller rumble ────────────────────────────────────────────────────────
-- Some of the game's rumble effects are in the player controller's list of active force
-- feedback effects. It doesn't say which hand they are for, but the notifications come from
-- the screen, which is on the hand with the scanner. Other effects are only logged.

local RUMBLE = {            -- intensity by name of the rumble effect
    ShortNotificationHaptic = 0.5,
    NotificationHaptic      = 0.6,
}

local function OnRumble(tool, name)
    if tool and RUMBLE[name] then
        ControllerHaptic(tool.side, RUMBLE[name], "rumble " .. name)
    end
end

local function RumbleTick(controller, tool)
    local address = AddressOf(controller)
    local data, count = nil, nil
    if address then data, count = ReadArray(address + CONTROLLER_RUMBLE, 64) end
    local bytes = data and ReadMemory(data, count * 0x18)
    local new = {}
    for i = 1, bytes and count or 0 do
        local asset = string.unpack("<i8", bytes, i * 0x18 - 0x17)
        local time = string.unpack("<f", bytes, i * 0x18 - 3)
        local class, name, number
        if IsPointer(asset) then class, name, number = ReadObject(asset) end
        if class and ClassName(class):find("FeedbackEffect") then
            new[#new + 1] = { asset = asset, time = time, name = NameText(name, number) }
        end
    end
    for _, effect in ipairs(new) do
        -- It's the same as before if it got older
        local known = rumbles == nil
        for _, old in ipairs(rumbles or {}) do
            if not known and not old.used and old.asset == effect.asset and old.time <= effect.time then
                old.used, known = true, true
            end
        end
        if not known then
            if not Throttled("RumbleLog" .. effect.name, 1000) then Debug("Rumble %s", effect.name) end
            OnRumble(tool, effect.name)
        end
    end
    rumbles = new
end

-- ─── Hacking plug ─────────────────────────────────────────────────────────────
-- It sits on the hand with the scanner, can be pulled out on a cable and be connected to a
-- terminal. The effects are for the hand with the scanner.

local function PlugRetract(tool, reason)
    if tool == nil or Throttled("HackRetract", 2000) then return end
    Debug("Plug goes back: %s", reason)
    Effect("HackRetract_" .. tool.side)
end

local function PlugPull(tool, reason)
    if tool == nil or Throttled("HackPull", 2500) then return end
    Debug("Plug pulled out: %s", reason)
    Effect("HackPull_" .. tool.side)
end

-- The plug itself, a separate actor
local function PlugOf(tool)
    return tool and Prop(Prop(tool.actor, "HackSocketConnector"), "ChildActor")
end

local function PlugTick(tool)
    local actor = PlugOf(tool)
    if actor == nil then return end
    local now = NowMs()

    if not Throttled("Plug", 60) then
        local link = Prop(actor, "HackSockeLinkage")     -- the game's own typo
        local other = link and AddressOf(Call(link, "GetConnectedLinkage"))
        local class = other and ReadObject(other)
        local at = LocationOf(Prop(actor, "RootComponent"))
        local home = LocationOf(Prop(tool.actor, "HackingToolSocket"))
        local distance = at and home and Distance(at, home) or 0
        local new
        if class and ClassName(class):find("HackPort") then new = "port"
        elseif distance > PLUG_OUT then new = "out"
        elseif distance < PLUG_OUT - 4 then new = "socket"
        else new = plug end
        -- The plug can lag behind when the arm moves fast
        if new ~= "out" or plug ~= "socket" then plugOutAt = nil
        else
            plugOutAt = plugOutAt or now
            if now - plugOutAt < 200 then new = plug end
        end

        if new ~= plug then
            Debug("Plug: %s -> %s (%.0f cm, linked to %s)", tostring(plug), tostring(new), distance,
                class and ClassName(class) or "nothing")
            if plug ~= nil then
                if plug == "port" then StopEffect("Hacking_" .. tool.side) end
                if new == "port" then
                    -- Nothing tells how long the hacking takes, so this plays once
                    Effect("HackConnect_" .. tool.side)
                    Effect("Hacking_" .. tool.side)
                elseif new == "socket" then PlugRetract(tool, "back in place")
                elseif plug == "socket" then PlugPull(tool, "out of place") end
            end
            plug = new
        end
    end
end

-- ─── Health ───────────────────────────────────────────────────────────────────
-- The game only tells the maximum health. The current one is among the values without a
-- name in the same object: the one that starts at the maximum and drops when hit.

local function OnDamage(player, lost)
    if Throttled("Impact", HIT_PAUSE_MS) then return end
    local angle
    if threat and NowMs() - threat.at < THREAT_MS then angle = VestAngle(player, threat.dx, threat.dy) end
    Debug("Lost %.0f %% health, direction %s", lost * 100, angle and "known" or "unknown")
    Effect("Impact", Clamp(0.4 + lost * 2, 0.4, 1.0), angle)
end

local function OnDeath(reason)
    if Throttled("Death", 5000) then return end
    Debug("Death: %s", reason)
    StopAllLoops()
    Effect("Death")
end

local function ReadLifeSlots(damage)
    local address = AddressOf(damage)
    local bytes = address and ReadMemory(address + LIFE_FROM, LIFE_TO - LIFE_FROM)
    if bytes == nil then return nil end
    return function(offset) return (string.unpack("<f", bytes, offset - LIFE_FROM + 1)) end
end

local function FindLifeSlots(slot, max)
    local found, list = {}, {}
    for _, start in ipairs({ max, 1.0 }) do     -- kept as it is, or as a share
        for offset = LIFE_FROM, LIFE_TO - 4, 4 do
            if math.abs(slot(offset) - start) < start * 0.0001 then
                found[offset] = start
                list[#list + 1] = string.format("0x%X", offset)
            end
        end
        if next(found) ~= nil then break end
    end
    if next(found) == nil then return nil end
    Debug("Maximum health %.2f, could be at %s", max, table.concat(list, ", "))
    return found
end

local function HealthTick(player)
    local isDying = Value(player, "IsGonnaDie") == true
    if isDying and dying == false then OnDeath("IsGonnaDie") end
    dying = isDying

    local damage = Prop(player, "PlayerDamage")
    local max = Value(damage, "MaxLife")
    local slot = damage and max and max > 0 and ReadLifeSlots(damage)
    local new
    if slot then
        if lifeSlots == nil and not Throttled("LifeSlots", 1000) then lifeSlots = FindLifeSlots(slot, max) end
        for offset, full in pairs(lifeSlots or {}) do
            local share = slot(offset) / full
            if share ~= share or share > 1.001 or share < -5 then
                lifeSlots[offset] = nil         -- something else
                if lifeSlot == offset then lifeSlot, life = nil, nil end
            elseif lifeSlot == nil and share < 1 - MIN_DAMAGE then
                lifeSlot, life = offset, 1.0
                Log(string.format("Health found at 0x%X.", offset))
            end
        end
        if lifeSlots and next(lifeSlots) == nil then lifeSlots = nil end
        if lifeSlot then new = Clamp(slot(lifeSlot) / lifeSlots[lifeSlot], 0, 1) end
    end

    if new ~= nil then
        local old = life or new
        life = new
        if new <= 0 and old > 0 then OnDeath("no health left")
        elseif new <= old - MIN_DAMAGE then OnDamage(player, old - new) end
        if new > 0 and new < LOW_HEALTH and not Throttled("LowHealth", HEARTBEAT_MS) then
            EffectOnce("HeartBeat")
        end
    end

    -- Red flash, in case the health isn't found
    local shown = Prop(player, "DamageFX") and IsShown(player.DamageFX)
    if shown and damageShown == false and lifeSlot == nil then OnDamage(player, 0.15) end
    damageShown = shown
end

-- ─── Movement ─────────────────────────────────────────────────────────────────

local function MoveTick(player)
    local now, new = NowMs(), HeadLocation(player)
    if new == nil then return end
    if place ~= nil and now - placeAt > 5 then
        local speed = (place.Z - new.Z) * 1000 / (now - placeAt)
        -- The fastest fall of the last moment counts, not the jump of a teleport
        if speed < 3000 and (speed > fallSpeed or now - fallAt > 300) then fallSpeed, fallAt = speed, now end
    end
    place, placeAt = new, now
end

local function OnLand(name)
    if Throttled("Land", 350) then return end
    local speed = math.max(0, fallSpeed)
    Debug("Landed with %.0f cm/s (%s)", speed, name)
    Effect("Land", Clamp(0.4 + 0.6 * speed / FAST_FALL, 0.4, 1.0))
    fallSpeed, fallAt = 0, NONE
end

-- ─── Actors: light pills and enemy projectiles ────────────────────────────────

local function FlareShot(tool)
    if Throttled("Flare", 300) then return end
    Effect("FlareShoot_" .. (tool and tool.side or "L"))
end

-- Everything that is spawned goes to the end of the level's list of actors
local function SpawnTick(level, settings, tool)
    local address = AddressOf(level)
    local data, count = nil, nil
    if address then data, count = ReadArray(address + LEVEL_ACTORS, 8192) end
    local list = data and ReadMemory(data, count * 8)
    if list == nil or list == actorList then return end

    local old, seen, found = actorsSeen, {}, false
    projectiles = {}
    local ownShots = {}
    for i = 1, count do
        local actor = string.unpack("<i8", list, i * 8 - 7)
        if actor == settings then found = true end
        local class, name, number
        if IsPointer(actor) then class, name, number = ReadObject(actor) end
        if class then
            local className, key = ClassName(class), actor .. "/" .. name .. "/" .. number
            seen[key] = true
            if className:find("^GunProjectile") then
                -- The game uses the same few again and again
                ownShots[#ownShots + 1] = { key = key, root = ReadPointer(actor + ACTOR_ROOT), new = old ~= nil and not old[key] }
            elseif className:find("Projectile") then
                projectiles[#projectiles + 1] = { root = ReadPointer(actor + ACTOR_ROOT) }
            end
            if old and not old[key] then
                if not Throttled("Spawn" .. className, 1000) then Debug("New actor: %s", className) end
                if className:find("^Flare") then FlareShot(tool) end
            end
        end
    end
    if not found then
        LogOnce("The list of actors was not recognized: no FlareShoot by actor, no direction for hits.")
        projectiles = {}
        return
    end
    if old == nil then Debug("%d actors, %d enemy projectiles", count, #projectiles) end
    for _, own in ipairs(ownShots) do
        for _, before in ipairs(shot) do
            if before.key == own.key then own.x, own.y, own.z, own.flying = before.x, before.y, before.z, before.flying end
        end
    end
    shot = ownShots
    actorList, actorsSeen = list, seen
end

-- The player's own shots: one that starts to move close to the gun was just fired
local function OwnShotTick(gun)
    local muzzle
    for _, own in ipairs(shot) do
        local bytes = own.root and ReadMemory(own.root + COMPONENT_LOCATION, 12)
        if bytes then
            local x, y, z = string.unpack("<fff", bytes)
            local moved = own.new or own.x ~= nil and (own.x ~= x or own.y ~= y or own.z ~= z)
            if moved and gun then
                muzzle = muzzle or LocationOf(Prop(gun.actor, "Gun"))
                local now = muzzle and Distance(muzzle, { X = x, Y = y, Z = z })
                local before = muzzle and own.x and Distance(muzzle, { X = own.x, Y = own.y, Z = own.z })
                -- In flight they only get further away
                if now and now < SHOT_RANGE and (own.new or not own.flying or now < before - 50) then
                    Recoil(gun.side, "projectile")
                end
            end
            own.x, own.y, own.z, own.flying, own.new = x, y, z, moved, false
        end
    end
end

local function ProjectileTick()
    if place == nil then return end
    for _, projectile in ipairs(projectiles) do
        local bytes = projectile.root and ReadMemory(projectile.root + COMPONENT_LOCATION, 12)
        if bytes then
            local x, y, z = string.unpack("<fff", bytes)
            local dx, dy = x - (projectile.x or x), y - (projectile.y or y)
            local moved = math.sqrt(dx * dx + dy * dy)
            -- They wait somewhere until they are needed: a big jump is not a flight
            if moved > 1 and moved < 500 and Distance({ X = x, Y = y, Z = z }, place) < THREAT_RANGE then
                threat = { dx = -dx, dy = -dy, at = NowMs() }
            end
            projectile.x, projectile.y = x, y
        end
    end
end

-- ─── Sounds ───────────────────────────────────────────────────────────────────
-- Names in lower case and without "_cue". A handler gets a table with name, side (of the
-- hand that owns or is close to the sound, nil if none), volume and location (nil if it
-- comes from everywhere).

-- Hands doing something. {pattern, intensity}
local INTERACTIONS = {
    { "^pick_",            0.4 }, { "^impact_",         0.4 }, { "^connect",         0.6 },
    { "^disc?onn?ect",     0.6 }, { "^place_fuse",      0.6 }, { "^remove_",         0.6 },
    { "^attach_battery",   0.7 }, { "^push_but",        0.5 }, { "^button_",         0.5 },
    { "^switch_",          0.5 }, { "^big_switch",      0.7 }, { "^lever",           0.6 },
    { "^dial_clack",       0.3 }, { "^dial_unlock",     0.6 }, { "^turn_handle",     0.5 },
    { "^power_switch",     0.5 }, { "^unlock_",         0.6 }, { "^cerradura",       0.5 },
    { "hinge",             0.4 }, { "^safe_door_s",     0.6 }, { "^totem_",          0.6 },
    { "^move_two_hand_lever_end", 0.7 }, { "^move_two_hand_lever_locked", 0.6 },
    { "^vr_pocket_o",     0.5 }, { "^reload",          0.4 },
    { "^interaction_error", 0.5 }, { "^metal_hit",      0.5 },
}

local function OnExplosion(player, sound)
    if Throttled("Explosion", 200) then return end
    local distance, angle = EXPLOSION_NEAR, nil
    if sound.location and place then
        distance = Distance(sound.location, place)
        angle = VestAngle(player, sound.location.X - place.X, sound.location.Y - place.Y)
    end
    Debug("Explosion, %.0f cm away", distance)
    if distance > EXPLOSION_FAR then return end
    local far = Clamp((distance - EXPLOSION_NEAR) / (EXPLOSION_FAR - EXPLOSION_NEAR), 0, 1)
    local strength = sound.name == "droidexplosion" and DROID_EXPLOSION or 1.0
    Effect("Explosion", (1.0 - 0.7 * far) * strength, angle)
end

local function OnSoundStart(player, gun, tool, sound)
    local name = sound.name
    if name == "jetpackaction00" or name:find("^jetpack_start") or name == "jump" then
        if not Throttled("JetStart", 300) then Effect("JetStart") end
    elseif name == "jetpack_land" or name:find("^land_?generic") or name:find("^land_?metal") then
        OnLand(name)
    elseif name:find("^change_tool") then
        local side = sound.side or (name:find("grapple") == nil and tool and tool.side)
        if side then ToolSwitch(side, name) end
    elseif name:find("^pistol_?shot") then
        if gun and sound.side ~= (tool and tool.side) then Recoil(gun.side, name) end
    elseif name == "battery_fail" then
        -- Too many shots, the gun has to cool down. Repeats if the trigger is pulled again
        if gun and sound.side ~= (tool and tool.side) and not Throttled("GunOverheat", 500) then
            Effect("GunOverheat_" .. gun.side)
        end
    elseif name:find("^flare_init") then
        FlareShot(tool)
    elseif name == "ondeath" then
        OnDeath(name)
    elseif name == "single_heartbeat" then
        EffectOnce("HeartBeat")
    elseif name == "explosion" or name == "droidexplosion" or name == "accidente_final" then
        OnExplosion(player, sound)
    elseif name:find("^explosion_end") then
        -- The building shakes. In the finale, these follow each other closely.
        EffectOnce("Rumble")
    elseif name == "conector_out" then
        -- Comes about a second before the plug is far enough away
        PlugPull(tool, name)
    elseif name == "cableretraction" then
        PlugRetract(tool, name)
    elseif name:find("^oniric_?teleport") then
        if not Throttled("Hallucination", 1000) then Effect("Hallucination") end
    elseif name == "glitch" then
        EffectOnce("Glitch")
    elseif name:find("^shadow_cosmonaut") or name == "h_shadowcosmo"
        or name == "oneiric_intro_ball_stereo" then      -- he fades in inside the ball
        EffectOnce("Apparition")
    elseif name == "oneiric_door_open" then
        if not Throttled("OneiricDoor", 1000) then Effect("OneiricDoor") end
    elseif name == "oneiric_intro_stereo" then
        -- Little bubbles that slowly form the ball
        if not Throttled("Bubbles", 5000) then Effect("Bubbles") end
    elseif name:find("^oneiric_pistol") then
        if not Throttled("VisionGun", 5000) then Effect("VisionGun") end
    elseif name == "teleport_start" then
        if not Throttled("Teleport", 1000) then Effect("Teleport") end
    elseif sound.side then
        for _, entry in ipairs(INTERACTIONS) do
            if name:find(entry[1]) then
                ControllerHaptic(sound.side, Clamp(entry[2] * Clamp(sound.volume, 0.25, 1.5), 0.1, 1.0), "sound " .. name)
                return
            end
        end
    end
end

-- Pointers in a set of objects. Unused entries hold small numbers instead
local function ReadComponents(owner)
    local data, count = ReadArray(owner + ACTOR_COMPONENTS, 8192)
    if data == nil then
        -- None at the moment, which is normal for the world
        local header = ReadMemory(owner + ACTOR_COMPONENTS + 8, 4)
        if header and string.unpack("<i4", header) == 0 then return {}, "" end
    end
    local bytes = data and ReadMemory(data, count * 16)
    if bytes == nil then return nil end
    local list = {}
    for i = 1, count do
        local component = string.unpack("<i8", bytes, i * 16 - 15)
        if IsPointer(component) then list[#list + 1] = component end
    end
    return list, bytes
end

-- Makes sure that ACTOR_COMPONENTS is right, by looking for a component we know
local componentsOk
local function FindOwnedComponents(hand)
    local known = hand and AddressOf(Prop(hand.actor, "Mesh"))
    if known == nil then return end
    local first = ACTOR_COMPONENTS
    for step = 0, 32 do
        -- The usual place first, then everything around it
        ACTOR_COMPONENTS = step == 0 and first or 0x128 + step * 8
        for _, component in ipairs(ReadComponents(hand.address) or {}) do
            if component == known then
                componentsOk = true
                Debug("Components found at 0x%X", ACTOR_COMPONENTS)
                return
            end
        end
    end
    ACTOR_COMPONENTS = first
    componentsOk = false
    Log("WARNING: The components of the controllers were not recognized, so effects by sound won't work.")
end

local soundNames = {}       -- name in the game -> name for this mod
local function SoundName(sound)
    local _, name, number = ReadObject(sound)
    if name == nil then return nil end
    local text = NameText(name, number)
    if soundNames[text] == nil then
        soundNames[text] = text:lower():gsub("_cue_?%d*$", "")
    end
    return soundNames[text]
end

local function ReadLocation(bytes, position)
    local x, y, z = string.unpack("<fff", bytes, position)
    if x ~= x or y ~= y or z ~= z or (x == 0 and y == 0 and z == 0) then return nil end
    return { X = x, Y = y, Z = z }
end

local soundCount = 0        -- for the log

-- Reads all sounds of an actor. hand is nil if it isn't a controller.
local function SoundOwnerTick(player, gun, tool, label, address, hand)
    local list, bytes = ReadComponents(address)
    if list == nil then return end
    local owner = owners[address]
    local first = owner == nil
    if first then
        owner = { list = nil, audio = {} }
        owners[address] = owner
    end

    -- Look for new audio components only if something was added or removed
    if owner.list ~= bytes then
        owner.list = bytes
        local audio = {}
        for _, component in ipairs(list) do
            local class, name, number = ReadObject(component)
            if class and ClassName(class) == "AudioComponent" then
                local key = component .. "/" .. name .. "/" .. number
                audio[key] = owner.audio[key] or { address = component, active = false }
            end
        end
        owner.audio = audio
        if first then
            local count = 0
            for _ in pairs(audio) do count = count + 1 end
            Debug("Sounds of %s: %d components, %d of them audio", label, #list, count)
        end
    end

    for _, entry in pairs(owner.audio) do
        local data = ReadMemory(entry.address + AUDIO_FROM, AUDIO_SIZE)
        local active = data ~= nil and data:byte(AUDIO_ACTIVE) & 1 == 1
        local sound = active and string.unpack("<i8", data, AUDIO_SOUND) or 0
        if not IsPointer(sound) then active = false end
        local started = active and (not entry.active or entry.sound ~= sound)
        if started then entry.name = SoundName(sound) end
        entry.active, entry.sound = active, sound

        if active and entry.name then
            local state = playing[entry.name] or {}
            playing[entry.name] = state
            state.any = true
            if hand then state[hand.side] = true end
        end
        if started then soundCount = soundCount + 1 end
        if started and entry.name and not first then
            local parent = string.unpack("<i8", data, AUDIO_PARENT)
            local location
            if parent == 0 then
                location = ReadLocation(data, AUDIO_LOCATION)
            elseif not hand and IsPointer(parent) then
                -- Only right if the parent isn't attached to something else
                local up = ReadMemory(parent + 0xC0, 0x68)
                if up and string.unpack("<i8", up) == 0 then location = ReadLocation(up, 0x11C - 0xC0 + 1) end
            end
            local side, distance = hand and hand.side, nil
            if not side and location then side, distance = HandNear({ gun, tool }, location) end
            local volume = string.unpack("<f", data, AUDIO_VOLUME)
            if not entry.name:find("^step") and not Throttled("Sound" .. label .. entry.name, 500) then
                Debug("Sound %s (%s, hand %s%s, volume %.2f)", entry.name, label, side or "-",
                    distance and side and string.format(" %.0f cm", distance) or "", volume)
            end
            OnSoundStart(player, gun, tool, { name = entry.name, side = side, volume = volume, location = location })
        end
    end
end

local function SoundTick(player, gun, tool, settings)
    playing = {}
    if componentsOk == nil then FindOwnedComponents(gun or tool) end
    if not componentsOk then return end
    if settings then SoundOwnerTick(player, gun, tool, "world", settings, nil) end
    SoundOwnerTick(player, gun, tool, "player", AddressOf(player), nil)
    if gun  then SoundOwnerTick(player, gun, tool, "gun hand",  gun.address,  gun)  end
    if tool then SoundOwnerTick(player, gun, tool, "tool hand", tool.address, tool) end
    local plugAddress = AddressOf(PlugOf(tool))
    if plugAddress then SoundOwnerTick(player, gun, tool, "plug", plugAddress, nil) end
end

-- ─── Effects that last ────────────────────────────────────────────────────────

local function IsPlaying(name)
    return playing[name] ~= nil
end

local function GlitchTick(player)
    local shown = false
    for _, name in ipairs({ "OniricGlitch", "OniricGlitchOuter" }) do
        local mesh = Prop(player, name)
        if mesh and IsShown(mesh) then shown = true end
    end
    if shown and glitchShown == false then glitchSince = NowMs() end
    if not shown then glitchSince = nil end
    if shown ~= glitchShown then Debug("Glitch in front of the eyes: %s", tostring(shown)) end
    glitchShown = shown
    Loop("Glitch", glitchSince ~= nil and NowMs() - glitchSince < GLITCH_MAX_MS)

    local white = Prop(player, "FadeToWhite")
    white = white ~= nil and IsShown(white)
    if white and whiteShown == false and not Throttled("Portal", 20000) then Effect("Portal") end
    whiteShown = white
end

local function LoopTick(gun, tool)
    local boost = IsPlaying("jetpack_loop")
    Loop("JetBoost", boost)
    Loop("JetBrake", not boost and (IsPlaying("jetpack_brake_loop") or IsPlaying("jetpackbrake") or IsPlaying("planeo")))
    if tool then Loop("Scan_" .. tool.side, IsPlaying("reading_ray_loop")) end
end

-- ─── Main loop ────────────────────────────────────────────────────────────────

local library       -- the game's function library, which is never unloaded

local function MenuTick()
    if Throttled("Menu", MENU_MS) then return end
    if library == nil then
        library = StaticFindObject("/Script/HYPNOS.Default__HypnosBlueprintLibrary")
        if not IsValid(library) then library = false end
    end
    local now = library and Call(library, "IsPausedByMenu") == true or false
    if now ~= paused then Debug("Menu: %s", tostring(now)) end
    paused = now
    if paused then StopAllLoops() end
end

-- The player that the engine's local player controls right now, and the controller
local function CurrentPlayer()
    if not localPlayer then
        if Throttled("Search", SEARCH_MS) then return nil end
        -- Takes 10 to 50 ms, so it's the only time that the mod searches for an object
        for _, found in pairs(FindAllOf("LocalPlayer") or {}) do
            local path = PathOf(found)
            if path and not path:find("Default__", 1, true) then localPlayer = found end
        end
        Debug("Local player %s", localPlayer and "found" or "not found yet")
        if not localPlayer then return nil end
    end
    local controller = Prop(localPlayer, "PlayerController")
    local pawn = controller and Prop(controller, "Pawn")
    if pawn == nil or Value(pawn, "bActorIsBeingDestroyed") == true then return nil end
    return pawn, PathOf(pawn), controller
end

local function ReadyPlayer()
    local player, path, controller = CurrentPlayer()
    local address = player and AddressOf(player)
    if path ~= playerPath or address ~= playerAddress then
        Debug("Player: %s", path or "none")
        -- After the last step of the story, there is a different player
        local isEnd = path ~= nil and path:find("VRCharacterEnd", 1, true) ~= nil
        if isEnd and wasInGame and not Throttled("Portal", 20000) then Effect("Portal") end
        if path ~= nil then wasInGame = path:find("%.VRCharacter_C") ~= nil end
        StopAllLoops()
        playerPath, playerAddress = path, address
        playerSince, playerPasses, ready = NowMs(), 0, false
        ResetState()
    end
    -- Not in the lobby and the credits
    if player == nil or not (path:find("%.VRCharacter_C") or path:find("%.VRCharacterEnd")) then return nil end

    playerPasses = playerPasses + 1
    if not ready then
        if playerPasses < READY_PASSES or NowMs() - playerSince < READY_MS then return nil end
        ready = true
        Debug("Player is ready.")
    end
    return player, controller
end

-- A failing part doesn't stop the others
local function Part(name, func, ...)
    local ran, err = pcall(func, ...)
    if not ran then LogOnce(name .. " failed: " .. tostring(err)) end
end

local connectAt, greetAt = nil, nil     -- when to connect and to play the first heartbeat

local function Connect()
    connectAt = nil
    local initOk, initErr = bhaptics.registry_and_init(API_KEY, APP_ID, "{}")
    if not initOk then
        Log("ERROR: Init failed: " .. tostring(initErr))
        return
    end
    Log("Connected.")
    greetAt = NowMs() + 500
end

local passes, busyMs, statsAt, slowestMs = 0, 0, NowMs(), 0
local wrongThread, rightThread = 0, false

local function PlayerTick(player, controller)
    local gun, tool
    Part("Hands", function() gun, tool = ReadHands(player) end)
    local level, settings
    Part("Level", function()
        level = player:GetWorld().PersistentLevel
        settings = AddressOf(level.WorldSettings)
    end)

    Part("Move",      MoveTick, player)
    Part("Gun hand",  HandTick, gun, true)
    Part("Tool hand", HandTick, tool, false)
    if level then Part("Spawn", SpawnTick, level, settings, tool) end
    Part("Shots",     OwnShotTick, gun)
    Part("Sounds",    SoundTick, player, gun, tool, settings)
    Part("Rumble",    RumbleTick, controller, tool)
    Part("Plug",      PlugTick, tool)
    if not Throttled("Projectiles", PROJECTILE_MS) then Part("Projectiles", ProjectileTick) end
    if not Throttled("Health", HEALTH_MS) then Part("Health", HealthTick, player) end
    Part("Glitch",    GlitchTick, player)
    Part("Loops",     LoopTick, gun, tool)
end

local function Tick()
    local start = NowMs()
    if connectAt ~= nil and start >= connectAt then Connect() end
    if not LOG_ONLY then CheckEvents() end
    if greetAt ~= nil and start >= greetAt then
        greetAt = nil
        Effect("HeartBeat")
    end

    local player, controller = ReadyPlayer()
    if player ~= nil then
        Part("Menu", MenuTick)
        if not paused then PlayerTick(player, controller) end
    end

    passes, busyMs = passes + 1, busyMs + NowMs() - start
    slowestMs = math.max(slowestMs, NowMs() - start)
    if DEBUG and start - statsAt > 30000 then
        Debug("Timing: %.1f passes per second, %.2f ms each, slowest %.1f ms, %d in a wrong thread, %d sounds",
            passes * 1000 / (start - statsAt), busyMs / passes, slowestMs, wrongThread, soundCount)
        soundCount = 0
        passes, busyMs, statsAt, slowestMs, wrongThread = 0, 0, start, 0, 0
    end
end

if LOG_ONLY then
    Log("No APP_ID / API_KEY set: effects are only logged, nothing will be played.")
elseif bhaptics.is_player_installed() and not bhaptics.is_player_running() then
    Log("bHaptics Player not running, launching it...")
    bhaptics.launch_player(true)
    connectAt = NowMs() + 3000
else
    Connect()
end

-- UE4SS runs delayed functions in a thread of its own, but Lua can't run in two threads
-- at once. So there is no LoopAsync: each pass asks for the next one when it is done,
-- and until then nothing of this mod runs in the other thread.
local Next

local started = false
local function Pass()
    -- Next() is still finishing in the other thread if the game was very quick
    local spins = 0
    while not started and spins < 1000000 do spins = spins + 1 end

    -- ExecuteInGameThread() can also end up in one of Unreal's worker threads, where
    -- using game objects can crash the game. Try again then.
    if IsGameThread ~= nil and not IsGameThread() then
        wrongThread = wrongThread + 1
        if not rightThread and wrongThread > 2000 then
            Log("WARNING: The game thread was not recognized, going on without the check.")
            IsGameThread = nil
        end
        ExecuteWithDelay(1, Next)
        return
    end
    rightThread = true
    Part("Main loop", Tick)
    ExecuteWithDelay(PAUSE_MS, Next)
end

Next = function()
    started = false
    ExecuteInGameThread(Pass)
    started = true
end

ExecuteWithDelay(500, Next)

Log("Version " .. MOD_VERSION .. " loaded" .. (DEBUG and " (debug logging on)" or "") .. ", waiting for the player...")

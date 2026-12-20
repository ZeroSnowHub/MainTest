-- ZeroSnow | Standalone Fast Attack Test (Calamity / DeltaX)
-- Minimal self-contained tester with live packet vs real swing readout.

local _env = (type(getgenv) == "function" and getgenv()) or _G
if _env.ZeroSnowFastTestUnload then
    pcall(_env.ZeroSnowFastTestUnload)
    _env.ZeroSnowFastTestUnload = nil
    task.wait(0.1)
end

local function safeService(name)
    local ok, svc = pcall(game.GetService, game, name)
    if not ok or not svc then return nil end
    if type(cloneref) == "function" then
        local cOk, ref = pcall(cloneref, svc)
        if cOk and ref then return ref end
    end
    return svc
end

local Players = safeService("Players")
local ReplicatedStorage = safeService("ReplicatedStorage")
local RunService = safeService("RunService")
local UserInputService = safeService("UserInputService")
local Workspace = safeService("Workspace")
local CoreGui = safeService("CoreGui")

local LocalPlayer = Players.LocalPlayer
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui", 15)

--==================================================
-- GAME REFERENCES
--==================================================
local function safeRequire(inst)
    if not inst then return nil end
    local ok, mod = pcall(require, inst)
    if ok then return mod end
    return nil
end

local Packets = ReplicatedStorage:FindFirstChild("Networking")
Packets = Packets and Packets:FindFirstChild("Packets")
local EntityPacket = safeRequire(Packets and Packets:FindFirstChild("EntityPacket"))
local InputPacket = EntityPacket and EntityPacket.Input

local EnumsFolder = ReplicatedStorage:FindFirstChild("Utilities")
EnumsFolder = EnumsFolder and EnumsFolder:FindFirstChild("Enums")
local VirtualKeys = safeRequire(EnumsFolder and EnumsFolder:FindFirstChild("VirtualKeys"))

local EntityFolder = ReplicatedStorage:FindFirstChild("Entity")
local EntityReplicator = safeRequire(
    EntityFolder and EntityFolder:FindFirstChild("Replicators") and EntityFolder.Replicators:FindFirstChild("EntityReplicator")
)
local M1PayloadFn = safeRequire(
    EntityFolder and EntityFolder:FindFirstChild("Control")
        and EntityFolder.Control:FindFirstChild("ClientInput")
        and EntityFolder.Control.ClientInput:FindFirstChild("M1")
)
local TitanFolder = ReplicatedStorage:FindFirstChild("Titan")
local WeaponStats = safeRequire(TitanFolder and TitanFolder:FindFirstChild("WeaponStats"))
local HitAtMap = (WeaponStats and WeaponStats.K and WeaponStats.K.HitAt) or {}
local RangedMap = (WeaponStats and WeaponStats.K and WeaponStats.K.Ranged) or {}

if not InputPacket and not VirtualKeys then
    warn("[ZeroSnow FastTest] EntityPacket.Input and VirtualKeys not found.")
    return
end

--==================================================
-- STATE & CONFIG
--==================================================
local Running = true
local Connections = {}
local CharConns = {}

local State = {
    Enabled = false,
    Mode = "Smart", -- "Smart" (Behavior-ready) | "Raw" (Pure timer)
    Method = InputPacket and "Packet" or "VKey", -- "Packet" (EntityPacket) | "VKey" (VirtualKeys)
    DelayIndex = 2, -- Index into DelaysMs
    DelaysMs = { 20, 40, 60, 80, 100 },
    AutoAim = true,
    WeaveCrit = false,
    Minimized = false,
}

local LastFireAt = 0
local LastCritAt = 0
local LastDrawAt = 0
local LastErrorText = nil
local SentStamps = {}
local SwingStamps = {}
local EntitiesCache = nil

local function trackConn(c)
    if c then table.insert(Connections, c) end
    return c
end

local function clearCharConns()
    for _, c in ipairs(CharConns) do
        pcall(function() c:Disconnect() end)
    end
    table.clear(CharConns)
end

local function pushStamp(list, now)
    table.insert(list, now)
end

local function countLastSecond(list, now)
    local writeIdx = 1
    for i = 1, #list do
        if now - list[i] <= 1.0 then
            list[writeIdx] = list[i]
            writeIdx += 1
        end
    end
    for i = #list, writeIdx, -1 do
        list[i] = nil
    end
    return #list
end

--==================================================
-- CHARACTER, TARGETING & BEHAVIOR HELPERS
--==================================================
local function getMyChar()
    local char = LocalPlayer.Character
    if not char or not char.Parent then return nil end
    local hrp = char:FindFirstChild("HumanoidRootPart")
    local hum = char:FindFirstChildOfClass("Humanoid")
    if not hrp or not hum or hum.Health <= 0 then return nil end
    return char, hrp, hum
end

local function getEntitiesFolder()
    if EntitiesCache and EntitiesCache.Parent then
        return EntitiesCache
    end
    local world = Workspace:FindFirstChild("World")
    EntitiesCache = world and world:FindFirstChild("Entities") or nil
    return EntitiesCache
end

local function isRangedWeapon(char)
    if not char then return false end
    local w = char:GetAttribute("Weapon")
    return type(w) == "string" and RangedMap[w] == true
end

local function getNearestTarget(myChar, myPos, maxRange)
    local entities = getEntitiesFolder()
    if not entities then return nil end
    local best, bestDist = nil, maxRange
    for _, model in ipairs(entities:GetChildren()) do
        if model ~= myChar and model:IsA("Model") then
            local faction = model:GetAttribute("Faction")
            if faction ~= "Civilian"
                and model:GetAttribute("Dead") ~= true
                and model:GetAttribute("Died") ~= true
                and model:GetAttribute("Exorcised") ~= true
                and model:GetAttribute("Slain") ~= true
                and model:GetAttribute("Beheaded") ~= true
            then
                local tHum = model:FindFirstChildOfClass("Humanoid")
                local tRoot = model:FindFirstChild("HumanoidRootPart")
                if tHum and tHum.Health > 0 and tRoot then
                    local d = (tRoot.Position - myPos).Magnitude
                    if d < bestDist then
                        bestDist = d
                        best = tRoot
                    end
                end
            end
        end
    end
    return best
end

local function getM1Payload(hum)
    if EntityReplicator and M1PayloadFn and EntityReplicator.Entity then
        local ok, res = pcall(M1PayloadFn, EntityReplicator.Entity)
        if ok and res ~= nil then
            return res
        end
    end
    if hum and hum.FloorMaterial == Enum.Material.Air then
        return "Aerial"
    end
    return "Default"
end

local function getBehaviorStatus(char)
    if char:GetAttribute("KnockedDown") or char:GetAttribute("Carried") then
        return false, "KNOCKED"
    end
    if LocalPlayer:GetAttribute("InMenu") or LocalPlayer:GetAttribute("InDialogue") == true then
        return false, "IN MENU"
    end

    local rig = EntityReplicator and EntityReplicator.Entity
    local beh = rig and rig.Behavior
    if not beh then
        return true, "READY"
    end

    if beh:HasCooldown("Swing") or beh:HasCooldown("Punch") then
        return false, "SWING CD"
    end
    if beh:CantBehave({}) then
        if beh:HasTag("Stun") or beh:HasTag("TrueStun") then
            return false, "STUNNED"
        end
        return false, "BUSY"
    end
    return true, "READY"
end

local function tryAttack(now, fromEvent)
    if not Running or not State.Enabled then return end
    local char, hrp, hum = getMyChar()
    if not char then return end

    -- Auto draw combat stance / weapon if not ready yet
    if char:GetAttribute("HasWeapon") ~= true and (now - LastDrawAt >= 0.7) then
        LastDrawAt = now
        if InputPacket then
            pcall(function()
                InputPacket:Fire("Weapon", true, {})
            end)
        elseif VirtualKeys then
            pcall(VirtualKeys.Tap, "Weapon")
        end
        return
    end

    local ready, _ = getBehaviorStatus(char)
    if State.Mode == "Smart" and not ready then
        return
    end

    local delaySec = State.DelaysMs[State.DelayIndex] / 1000
    if not fromEvent and (now - LastFireAt < delaySec) then
        return
    end
    if fromEvent and (now - LastFireAt < 0.015) then
        return
    end
    LastFireAt = now

    if State.AutoAim and InputPacket then
        local aimRange = isRangedWeapon(char) and 130 or 26
        local tRoot = getNearestTarget(char, hrp.Position, aimRange)
        if tRoot then
            pcall(function()
                InputPacket:Fire("Aim", true, tRoot.Position)
            end)
        end
    end

    if State.WeaveCrit and (now - LastCritAt >= 2.2) then
        LastCritAt = now
        if State.Method == "VKey" and VirtualKeys then
            pcall(VirtualKeys.Tap, "Critical")
        elseif InputPacket then
            pcall(function()
                InputPacket:Fire("Critical", true, {})
            end)
            task.delay(0.05, function()
                pcall(function()
                    InputPacket:Fire("Critical", false, {})
                end)
            end)
        end
    end

    local ok, err
    if State.Method == "VKey" and VirtualKeys then
        ok, err = pcall(function()
            VirtualKeys.Press("M1", true)
            task.delay(math.max(0.01, delaySec * 0.45), function()
                if VirtualKeys then
                    pcall(VirtualKeys.Press, "M1", false)
                end
            end)
        end)
    elseif InputPacket then
        local payload = getM1Payload(hum)
        ok, err = pcall(function()
            InputPacket:Fire("M1", true, payload)
        end)
    else
        ok, err = false, "No packet/vkey"
    end

    if ok then
        LastErrorText = nil
        pushStamp(SentStamps, now)
    else
        LastErrorText = "ERR: " .. string.sub(tostring(err), 1, 24)
    end
end

--==================================================
-- CHARACTER & REAL SWING TRACKER
--==================================================
local function hookActiveEntity()
    clearCharConns()
    local char, _, hum = getMyChar()
    local rig = EntityReplicator and EntityReplicator.Entity
    local beh = rig and rig.Behavior

    if beh and beh.BehaviorRemoved then
        table.insert(CharConns, beh.BehaviorRemoved:Connect(function(bName)
            if Running and State.Enabled and State.Mode == "Smart" then
                if bName == "SwingCooldown" or bName == "PunchCooldown" or bName == "Swing" or bName == "Action" then
                    task.defer(function()
                        tryAttack(os.clock(), true)
                    end)
                end
            end
        end))
    end

    if hum then
        local animator = hum:FindFirstChildOfClass("Animator") or hum:WaitForChild("Animator", 3)
        if animator then
            table.insert(CharConns, animator.AnimationPlayed:Connect(function(track)
                local anim = track and track.Animation
                local id = anim and string.match(anim.AnimationId, "%d+")
                local aName = anim and string.lower(anim.Name) or ""
                if (id and HitAtMap[id])
                    or string.find(aName, "swing", 1, true)
                    or string.find(aName, "punch", 1, true)
                    or string.find(aName, "slash", 1, true)
                    or string.find(aName, "m1", 1, true)
                then
                    pushStamp(SwingStamps, os.clock())
                end
            end))
        end
    elseif beh and beh.BehaviorAdded then
        table.insert(CharConns, beh.BehaviorAdded:Connect(function(bName, props)
            if bName == "Swing" or (type(props) == "table" and props.Tags and table.find(props.Tags, "Swing")) then
                pushStamp(SwingStamps, os.clock())
            end
        end))
    end

    if char then
        table.insert(CharConns, char.AncestryChanged:Connect(function()
            if not char.Parent then clearCharConns() end
        end))
    end
end

if EntityReplicator and EntityReplicator.EntityAdded then
    trackConn(EntityReplicator.EntityAdded:Connect(function()
        task.defer(hookActiveEntity)
    end))
end
trackConn(LocalPlayer.CharacterAdded:Connect(function()
    task.wait(0.25)
    hookActiveEntity()
end))
task.defer(hookActiveEntity)

--==================================================
-- COMPACT FROST UI (ZERO EXTERNAL DEPENDENCIES)
--==================================================
local function getUiParent()
    if type(gethui) == "function" then
        local ok, g = pcall(gethui)
        if ok and g then return g end
    end
    if CoreGui then
        local ok = pcall(function() return CoreGui:GetChildren() end)
        if ok then return CoreGui end
    end
    return PlayerGui
end

local ScreenGui = Instance.new("ScreenGui")
ScreenGui.Name = "ZeroSnowFastTest"
ScreenGui.ResetOnSpawn = false
ScreenGui.IgnoreGuiInset = true
ScreenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
ScreenGui.Parent = getUiParent()

local Frame = Instance.new("Frame")
Frame.Size = UDim2.fromOffset(238, 272)
Frame.Position = UDim2.new(1, -254, 0, 96)
Frame.BackgroundColor3 = Color3.fromHex("#09121e")
Frame.BorderSizePixel = 0
Frame.Active = true
Frame.Parent = ScreenGui

local Stroke = Instance.new("UIStroke")
Stroke.Color = Color3.fromHex("#38bdf8")
Stroke.Thickness = 1.5
Stroke.Parent = Frame

local Corner = Instance.new("UICorner")
Corner.CornerRadius = UDim.new(0, 10)
Corner.Parent = Frame

-- Header
local Header = Instance.new("Frame")
Header.Size = UDim2.new(1, 0, 0, 32)
Header.BackgroundColor3 = Color3.fromHex("#0f1c2e")
Header.BorderSizePixel = 0
Header.Active = true
Header.Parent = Frame

do
    local dragging = false
    local dragInput, dragStart, startPos
    trackConn(Header.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            dragStart = input.Position
            startPos = Frame.Position
            input.Changed:Connect(function()
                if input.UserInputState == Enum.UserInputState.End then
                    dragging = false
                end
            end)
        end
    end))
    trackConn(Header.InputChanged:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch then
            dragInput = input
        end
    end))
    trackConn(UserInputService.InputChanged:Connect(function(input)
        if dragging and input == dragInput then
            local delta = input.Position - dragStart
            Frame.Position = UDim2.new(
                startPos.X.Scale, startPos.X.Offset + delta.X,
                startPos.Y.Scale, startPos.Y.Offset + delta.Y
            )
        end
    end))
end

local HeaderCorner = Instance.new("UICorner")
HeaderCorner.CornerRadius = UDim.new(0, 10)
HeaderCorner.Parent = Header

local Title = Instance.new("TextLabel")
Title.Size = UDim2.new(1, -64, 1, 0)
Title.Position = UDim2.fromOffset(10, 0)
Title.BackgroundTransparency = 1
Title.Font = Enum.Font.GothamBold
Title.TextSize = 13
Title.TextXAlignment = Enum.TextXAlignment.Left
Title.TextColor3 = Color3.fromHex("#bae6fd")
Title.Text = "ZeroSnow • FastAttack Test"
Title.Parent = Header

local MinBtn = Instance.new("TextButton")
MinBtn.Size = UDim2.fromOffset(24, 22)
MinBtn.Position = UDim2.new(1, -54, 0, 5)
MinBtn.BackgroundColor3 = Color3.fromHex("#162942")
MinBtn.Font = Enum.Font.GothamBold
MinBtn.TextSize = 12
MinBtn.TextColor3 = Color3.fromHex("#e0f2fe")
MinBtn.Text = "-"
MinBtn.Parent = Header
Instance.new("UICorner", MinBtn).CornerRadius = UDim.new(0, 6)

local CloseBtn = Instance.new("TextButton")
CloseBtn.Size = UDim2.fromOffset(24, 22)
CloseBtn.Position = UDim2.new(1, -28, 0, 5)
CloseBtn.BackgroundColor3 = Color3.fromHex("#3f1d2b")
CloseBtn.Font = Enum.Font.GothamBold
CloseBtn.TextSize = 12
CloseBtn.TextColor3 = Color3.fromHex("#fda4af")
CloseBtn.Text = "X"
CloseBtn.Parent = Header
Instance.new("UICorner", CloseBtn).CornerRadius = UDim.new(0, 6)

local Body = Instance.new("Frame")
Body.Size = UDim2.new(1, -16, 1, -40)
Body.Position = UDim2.fromOffset(8, 36)
Body.BackgroundTransparency = 1
Body.Parent = Frame

local Layout = Instance.new("UIListLayout")
Layout.Padding = UDim.new(0, 6)
Layout.SortOrder = Enum.SortOrder.LayoutOrder
Layout.Parent = Body

local function makeBtn(order, bgHex)
    local b = Instance.new("TextButton")
    b.LayoutOrder = order
    b.Size = UDim2.new(1, 0, 0, 28)
    b.BackgroundColor3 = Color3.fromHex(bgHex or "#162942")
    b.Font = Enum.Font.GothamSemibold
    b.TextSize = 12
    b.TextColor3 = Color3.fromHex("#f0f9ff")
    b.AutoButtonColor = true
    b.Parent = Body
    Instance.new("UICorner", b).CornerRadius = UDim.new(0, 6)
    return b
end

local ToggleBtn = makeBtn(1, "#1e3a5f")
local ModeBtn = makeBtn(2)
local MethodBtn = makeBtn(3)
local DelayBtn = makeBtn(4)
local AimBtn = makeBtn(5)
local CritBtn = makeBtn(6)

local StatLbl = Instance.new("TextLabel")
StatLbl.LayoutOrder = 7
StatLbl.Size = UDim2.new(1, 0, 0, 20)
StatLbl.BackgroundTransparency = 1
StatLbl.Font = Enum.Font.Code
StatLbl.TextSize = 11
StatLbl.TextColor3 = Color3.fromHex("#7dd3fc")
StatLbl.Text = "Sent: 0/s | Real: 0/s | READY"
StatLbl.Parent = Body

local function refreshUI()
    if State.Enabled then
        ToggleBtn.Text = "Fast Attack: ON  [RCtrl]"
        ToggleBtn.BackgroundColor3 = Color3.fromHex("#0369a1")
    else
        ToggleBtn.Text = "Fast Attack: OFF [RCtrl]"
        ToggleBtn.BackgroundColor3 = Color3.fromHex("#162942")
    end
    ModeBtn.Text = "Mode: " .. (State.Mode == "Smart" and "Smart (Behavior)" or "Raw (Force Spam)")
    MethodBtn.Text = "Method: " .. (State.Method == "Packet" and "EntityPacket" or "VirtualKeys")
    DelayBtn.Text = string.format("Cadence: %d ms%s", State.DelaysMs[State.DelayIndex], State.DelayIndex == 5 and " (Vanilla)" or "")
    AimBtn.Text = "Auto Aim Target: " .. (State.AutoAim and "ON" or "OFF")
    CritBtn.Text = "Weave Critical (R): " .. (State.WeaveCrit and "ON" or "OFF")
end
refreshUI()

local function toggleEnabled()
    State.Enabled = not State.Enabled
    if not State.Enabled and VirtualKeys then
        pcall(VirtualKeys.Press, "M1", false)
    end
    refreshUI()
end

ToggleBtn.MouseButton1Click:Connect(toggleEnabled)
ModeBtn.MouseButton1Click:Connect(function()
    State.Mode = (State.Mode == "Smart") and "Raw" or "Smart"
    refreshUI()
end)
MethodBtn.MouseButton1Click:Connect(function()
    if State.Method == "Packet" and VirtualKeys then
        State.Method = "VKey"
    elseif InputPacket then
        State.Method = "Packet"
    end
    refreshUI()
end)
DelayBtn.MouseButton1Click:Connect(function()
    State.DelayIndex = (State.DelayIndex % #State.DelaysMs) + 1
    refreshUI()
end)
AimBtn.MouseButton1Click:Connect(function()
    State.AutoAim = not State.AutoAim
    refreshUI()
end)
CritBtn.MouseButton1Click:Connect(function()
    State.WeaveCrit = not State.WeaveCrit
    refreshUI()
end)
MinBtn.MouseButton1Click:Connect(function()
    State.Minimized = not State.Minimized
    Body.Visible = not State.Minimized
    Frame.Size = State.Minimized and UDim2.fromOffset(238, 32) or UDim2.fromOffset(238, 272)
    MinBtn.Text = State.Minimized and "+" or "-"
end)

trackConn(UserInputService.InputBegan:Connect(function(input, gp)
    if gp then return end
    if input.KeyCode == Enum.KeyCode.RightControl then
        toggleEnabled()
    end
end))

--==================================================
-- MAIN LOOP & TELEMETRY
--==================================================
local LastHudUpdate = 0
trackConn(RunService.Heartbeat:Connect(function()
    if not Running then return end
    local now = os.clock()
    if State.Enabled then
        tryAttack(now, false)
    end
    if now - LastHudUpdate >= 0.15 then
        LastHudUpdate = now
        local char = getMyChar()
        local statusText = LastErrorText or "NO CHAR"
        if not LastErrorText and char then
            local _, st = getBehaviorStatus(char)
            statusText = st
        end
        local sentRate = countLastSecond(SentStamps, now)
        local realRate = countLastSecond(SwingStamps, now)
        StatLbl.Text = string.format("Sent:%2d/s | Real:%2d/s | %s", sentRate, realRate, statusText)
    end
end))

local function unload()
    if not Running then return end
    Running = false
    State.Enabled = false
    if VirtualKeys then
        pcall(VirtualKeys.Press, "M1", false)
    end
    clearCharConns()
    for _, c in ipairs(Connections) do
        pcall(function() c:Disconnect() end)
    end
    table.clear(Connections)
    if ScreenGui and ScreenGui.Parent then
        pcall(function() ScreenGui:Destroy() end)
    end
end

CloseBtn.MouseButton1Click:Connect(unload)
_env.ZeroSnowFastTestUnload = unload

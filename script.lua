-- Client script for Heavenbound (Toji) in Jujutsu Beatdown
-- Built against WindUI (https://footagesus.github.io/treehub-web/docs/windui)
-- Compatible with DeltaX (Mobile & PC) and StarterPlayerScripts (with local WindUI fallback)

if not game:IsLoaded() then
	game.Loaded:Wait()
end

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local LocalPlayer = Players.LocalPlayer or Players.PlayerAdded:Wait()

-- Clean up any previous execution on re-run
local globalEnv = (type(getgenv) == "function" and getgenv()) or _G
if type(globalEnv.__HeavenboundTojiCleanup) == "function" then
	pcall(globalEnv.__HeavenboundTojiCleanup)
	globalEnv.__HeavenboundTojiCleanup = nil
end

--// Fast WindUI Loader
local function loadWindUI()
	local localModule = ReplicatedStorage:FindFirstChild("WindUI", true)
	if localModule and localModule:IsA("ModuleScript") then
		local ok, lib = pcall(require, localModule)
		if ok and lib then
			return lib
		end
	end

	if type(loadstring) ~= "function" then
		return nil, "loadstring unavailable in this environment"
	end

	local urls = {
		"https://github.com/Footagesus/WindUI/releases/latest/download/main.lua",
		"https://raw.githubusercontent.com/Footagesus/WindUI/main/dist/main.lua",
	}

	for _, url in ipairs(urls) do
		local ok, lib = pcall(function()
			local source = game:HttpGet(url)
			return loadstring(source)()
		end)
		if ok and type(lib) == "table" then
			return lib
		end
	end

	return nil, "Failed to load WindUI from GitHub"
end

local WindUI, loadErr = loadWindUI()
if not WindUI then
	warn("[Heavenbound] WindUI load error:", loadErr)
	return
end

--// Safe Game Controller References (observed from JujutsuBeatdown Main.rbxl)
local function tryRequire(instance)
	if not instance or not instance:IsA("ModuleScript") then
		return nil
	end
	local ok, result = pcall(require, instance)
	if ok then
		return result
	end
	return nil
end

local function findPath(root, ...)
	local current = root
	for i = 1, select("#", ...) do
		if not current then
			return nil
		end
		current = current:FindFirstChild((select(i, ...)))
	end
	return current
end

local GameRefs = {
	AgentController = tryRequire(findPath(ReplicatedStorage, "Client", "Features", "Agent", "AgentController")),
	AbilityController = tryRequire(findPath(ReplicatedStorage, "Client", "Features", "Ability", "AbilityController")),
	CooldownController = tryRequire(findPath(ReplicatedStorage, "Client", "Features", "Cooldown", "CooldownController")),
	HotbarController = tryRequire(findPath(ReplicatedStorage, "Client", "Features", "Hotbar", "HotbarController")),
	StateController = tryRequire(findPath(ReplicatedStorage, "Client", "Features", "State", "StateController")),
	StateEnum = tryRequire(findPath(ReplicatedStorage, "Shared", "Enums", "State", "StateEnum")),
	TransparencyUtility = tryRequire(findPath(ReplicatedStorage, "Shared", "Utility", "TransparencyUtility")),
	CharacterPacket = tryRequire(findPath(ReplicatedStorage, "Shared", "Network", "CharacterPacket")),
	ReplicatorData = tryRequire(findPath(ReplicatedStorage, "Shared", "Data", "ReplicatorData")),
	TojiAnimData = tryRequire(findPath(ReplicatedStorage, "Shared", "Data", "AnimationData", "Toji")),
	IsohSpinData = tryRequire(findPath(ReplicatedStorage, "Shared", "Data", "Ability", "Toji", "AwakenSkills", "IsohSpin")),
}

local ISOH_SPIN_ABILITY = "IsohSpin"
local ISOH_SPIN_CE_CD = (GameRefs.IsohSpinData and GameRefs.IsohSpinData.HotbarSettings and GameRefs.IsohSpinData.HotbarSettings.CECDName) or "Inverted Spear"
local ISOH_SPIN_ANIM_ID = tostring((GameRefs.TojiAnimData and GameRefs.TojiAnimData.IsohSpin) or 137566435562830)
local ISOH_SPIN_DURATION = (GameRefs.IsohSpinData and GameRefs.IsohSpinData.SpinDuration) or 4.13
local ISOH_SPIN_ANIM_LEN = (GameRefs.IsohSpinData and GameRefs.IsohSpinData.Animations and GameRefs.IsohSpinData.Animations.Spin and GameRefs.IsohSpinData.Animations.Spin.Length) or 6.2
local ISOH_SPIN_COOLDOWN = (GameRefs.IsohSpinData and GameRefs.IsohSpinData.MoveCooldown) or 21
local CLIENT_REP_RATE = (GameRefs.ReplicatorData and GameRefs.ReplicatorData.ClientReplicationRate) or 0.05

local MAP_SAFE_RADIUS = 5000
local FAR_OFFSET_XZ = 35000
local DEFAULT_SAFE_SPAWN = CFrame.new(46, -85, -173)

--// State
local state = {
	destroyed = false,
	tojiFarmEnabled = false,
	invisibleEnabled = false,
	isRunningSequence = false,
	inFarHold = false,
	runToken = 0,
	lastCastAttemptClock = 0,
	lastSkillEndClock = 0,
	lastRepFlushClock = 0,
	localFrame = 0,
	lastSafeMapCFrame = nil,
	connections = {},
	charConnections = {},
	invisData = {
		active = false,
		records = {},
		enabledRecords = {},
		humanoidProps = nil,
		connections = {},
	},
}

local function notify(title, content, duration, icon)
	if state.destroyed then
		return
	end
	pcall(function()
		WindUI:Notify({
			Title = title,
			Content = content,
			Duration = duration or 2.5,
			Icon = icon or "sparkles",
		})
	end)
end

local function trackConn(list, conn)
	table.insert(list, conn)
	return conn
end

local function clearConns(list)
	for i = #list, 1, -1 do
		local conn = list[i]
		list[i] = nil
		pcall(function()
			conn:Disconnect()
		end)
	end
end

--// Position & Anti-Void Helpers
local function getDestroyHeight()
	local y = Workspace.FallenPartsDestroyHeight
	if y ~= y then -- NaN guard when FallenPartsDestroyHeight is disabled
		return -500
	end
	return y
end

local function getFarVoidCFrame()
	local destroyY = getDestroyHeight()
	-- Keep at least +600 studs above FallenPartsDestroyHeight while far off-map with no floor beneath
	local safeFarY = math.max(destroyY + 600, -1200)
	return CFrame.new(FAR_OFFSET_XZ, safeFarY, FAR_OFFSET_XZ)
end

local function isSafeMapPosition(pos)
	local destroyY = getDestroyHeight()
	if pos.Y <= destroyY + 140 then
		return false
	end
	if Vector3.new(pos.X, 0, pos.Z).Magnitude > MAP_SAFE_RADIUS then
		return false
	end
	return true
end

local function getFallbackSpawnCFrame()
	local spawnFolder = Workspace:FindFirstChild("SpawnFolder")
	if spawnFolder then
		for _, child in ipairs(spawnFolder:GetChildren()) do
			if child:IsA("BasePart") then
				return CFrame.new(child.Position + Vector3.new(0, 5, 0))
			end
		end
	end
	return DEFAULT_SAFE_SPAWN
end

local function getCharacterParts(character)
	character = character or LocalPlayer.Character
	if not character or not character.Parent then
		return nil, nil, nil
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local root = character.PrimaryPart or character:FindFirstChild("HumanoidRootPart")
	if not humanoid or not root then
		return nil, nil, nil
	end
	return character, humanoid, root
end

local function getSafeReturnCFrame()
	if state.lastSafeMapCFrame and isSafeMapPosition(state.lastSafeMapCFrame.Position) then
		return state.lastSafeMapCFrame
	end
	local _, _, root = getCharacterParts()
	if root and isSafeMapPosition(root.Position) then
		return root.CFrame
	end
	return getFallbackSpawnCFrame()
end

local function zeroRootMotion(root)
	root.AssemblyLinearVelocity = Vector3.zero
	root.AssemblyAngularVelocity = Vector3.zero
	for _, child in ipairs(root:GetChildren()) do
		if child:IsA("BodyVelocity") then
			child.Velocity = Vector3.zero
		elseif child:IsA("LinearVelocity") then
			child.VectorVelocity = Vector3.zero
		end
	end
end

local function flushClientReplicator(rootCFrame)
	local now = os.clock()
	if now - state.lastRepFlushClock < CLIENT_REP_RATE then
		return
	end
	state.lastRepFlushClock = now

	local packet = GameRefs.CharacterPacket
	local repData = GameRefs.ReplicatorData
	if not (packet and packet.OutgoingClientReplicator and repData and repData.EncodeCFrame) then
		return
	end
	state.localFrame = (state.localFrame + 1) % 256
	local ok, p, yR, xR = pcall(repData.EncodeCFrame, rootCFrame)
	if ok and p then
		pcall(function()
			packet.OutgoingClientReplicator.send({
				p = p,
				yR = yR,
				xR = xR,
				s = state.localFrame,
				c = nil,
			})
		end)
	end
end

local function teleportRoot(character, root, targetCFrame)
	zeroRootMotion(root)
	root.CFrame = targetCFrame
	if character.PrimaryPart == root then
		character:PivotTo(targetCFrame)
	end
	flushClientReplicator(targetCFrame)
end

--// Invisibility System (Hides all parts, accessories, weapons, VFX & player overhead names)
local function hideDescendant(inst, invis)
	if inst:IsA("BasePart") or inst:IsA("Decal") or inst:IsA("Texture") then
		if not invis.records[inst] then
			invis.records[inst] = {
				Transparency = inst.Transparency,
				LocalTransparencyModifier = inst:IsA("BasePart") and inst.LocalTransparencyModifier or nil,
			}
		end
		inst.Transparency = 1
		if inst:IsA("BasePart") then
			inst.LocalTransparencyModifier = 1
			trackConn(invis.connections, inst:GetPropertyChangedSignal("LocalTransparencyModifier"):Connect(function()
				if state.invisData.active and inst.LocalTransparencyModifier ~= 1 then
					inst.LocalTransparencyModifier = 1
				end
			end))
		end
		trackConn(invis.connections, inst:GetPropertyChangedSignal("Transparency"):Connect(function()
			if state.invisData.active and inst.Transparency ~= 1 then
				inst.Transparency = 1
			end
		end))
	elseif inst:IsA("BillboardGui") or inst:IsA("SurfaceGui") or inst:IsA("ParticleEmitter") or inst:IsA("Trail") or inst:IsA("Beam") or inst:IsA("Light") or inst:IsA("Highlight") or inst:IsA("Fire") or inst:IsA("Smoke") or inst:IsA("Sparkles") then
		if invis.enabledRecords[inst] == nil then
			invis.enabledRecords[inst] = inst.Enabled
			inst.Enabled = false
			trackConn(invis.connections, inst:GetPropertyChangedSignal("Enabled"):Connect(function()
				if state.invisData.active and inst.Enabled then
					inst.Enabled = false
				end
			end))
		end
	end
end

local function clearInvisibilityEffects(restoreInstances)
	local invis = state.invisData
	invis.active = false
	clearConns(invis.connections)

	local character = LocalPlayer.Character
	if GameRefs.TransparencyUtility and character then
		pcall(function()
			GameRefs.TransparencyUtility:DeactivateTransparency(character, "TojiFarmInvis")
		end)
	end

	if restoreInstances then
		for inst, saved in pairs(invis.records) do
			if inst.Parent then
				inst.Transparency = saved.Transparency
				if saved.LocalTransparencyModifier ~= nil and inst:IsA("BasePart") then
					inst.LocalTransparencyModifier = saved.LocalTransparencyModifier
				end
			end
		end
		for inst, wasEnabled in pairs(invis.enabledRecords) do
			if inst.Parent then
				inst.Enabled = wasEnabled
			end
		end
		if invis.humanoidProps and invis.humanoidProps.humanoid and invis.humanoidProps.humanoid.Parent then
			local h = invis.humanoidProps.humanoid
			h.DisplayName = invis.humanoidProps.DisplayName
			h.DisplayDistanceType = invis.humanoidProps.DisplayDistanceType
			h.HealthDisplayType = invis.humanoidProps.HealthDisplayType
			h.NameDisplayDistance = invis.humanoidProps.NameDisplayDistance
			h.HealthDisplayDistance = invis.humanoidProps.HealthDisplayDistance
		end
	end

	table.clear(invis.records)
	table.clear(invis.enabledRecords)
	invis.humanoidProps = nil
end

local function applyInvisibilityToCharacter(character)
	clearInvisibilityEffects(false)
	if not state.invisibleEnabled or not character or not character.Parent then
		return
	end

	local invis = state.invisData
	invis.active = true

	if GameRefs.TransparencyUtility then
		pcall(function()
			GameRefs.TransparencyUtility:ActivateTransparency(character, "TojiFarmInvis", {
				Priority = 99,
				Transparency = 1,
				ShowVFX = true,
			})
		end)
	end

	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if humanoid then
		invis.humanoidProps = {
			humanoid = humanoid,
			DisplayName = humanoid.DisplayName,
			DisplayDistanceType = humanoid.DisplayDistanceType,
			HealthDisplayType = humanoid.HealthDisplayType,
			NameDisplayDistance = humanoid.NameDisplayDistance,
			HealthDisplayDistance = humanoid.HealthDisplayDistance,
		}
		humanoid.DisplayName = " "
		humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
		humanoid.HealthDisplayType = Enum.HumanoidHealthDisplayType.AlwaysOff
		humanoid.NameDisplayDistance = 0
		humanoid.HealthDisplayDistance = 0

		trackConn(invis.connections, humanoid:GetPropertyChangedSignal("DisplayName"):Connect(function()
			if state.invisData.active and humanoid.DisplayName ~= " " then
				humanoid.DisplayName = " "
			end
		end))
		trackConn(invis.connections, humanoid:GetPropertyChangedSignal("DisplayDistanceType"):Connect(function()
			if state.invisData.active and humanoid.DisplayDistanceType ~= Enum.HumanoidDisplayDistanceType.None then
				humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
			end
		end))
		trackConn(invis.connections, humanoid:GetPropertyChangedSignal("HealthDisplayType"):Connect(function()
			if state.invisData.active and humanoid.HealthDisplayType ~= Enum.HumanoidHealthDisplayType.AlwaysOff then
				humanoid.HealthDisplayType = Enum.HumanoidHealthDisplayType.AlwaysOff
			end
		end))
	end

	for _, desc in ipairs(character:GetDescendants()) do
		hideDescendant(desc, invis)
	end

	trackConn(invis.connections, character.DescendantAdded:Connect(function(desc)
		if state.invisData.active then
			hideDescendant(desc, invis)
		end
	end))
end

local InvisibleToggle = nil

local function setInvisible(enabled, syncUI)
	if state.invisibleEnabled == enabled then
		if syncUI and InvisibleToggle and InvisibleToggle.Set then
			pcall(function()
				InvisibleToggle:Set(enabled)
			end)
		end
		return
	end

	state.invisibleEnabled = enabled
	if enabled then
		applyInvisibilityToCharacter(LocalPlayer.Character)
	else
		clearInvisibilityEffects(true)
	end

	if syncUI and InvisibleToggle and InvisibleToggle.Set then
		pcall(function()
			InvisibleToggle:Set(enabled)
		end)
	end
end

--// Character / Ability Helpers
local function isUsingHeavenbound()
	local ac = GameRefs.AgentController
	if ac and ac.CurrentAgent ~= nil then
		return ac.CurrentAgent == "Toji"
	end
	local hc = GameRefs.HotbarController
	if hc and hc.NamesMap and hc.NamesMap[ISOH_SPIN_ABILITY] ~= nil then
		return true
	end
	return LocalPlayer:GetAttribute("Agent") == "Toji"
end

local function isHeavenlySpinAvailable()
	local hc = GameRefs.HotbarController
	if hc and hc.NamesMap and next(hc.NamesMap) ~= nil then
		local slotIdx = hc.NamesMap[ISOH_SPIN_ABILITY]
		if slotIdx ~= nil then
			local slotData = hc.CurrentHotbar and hc.CurrentHotbar[slotIdx]
			return not (slotData and slotData.Locked)
		end
	end
	local ac = GameRefs.AgentController
	if ac then
		return ac.CurrentAgent == "Toji" and ac.AwakeningActive == true
	end
	return false
end

local function isHeavenlySpinOnCooldown()
	local cc = GameRefs.CooldownController
	if cc then
		local ok, onCd = pcall(function()
			return cc:Check(ISOH_SPIN_ABILITY) or cc:Check(ISOH_SPIN_CE_CD)
		end)
		if ok then
			return onCd == true
		end
	end
	return (os.clock() - state.lastSkillEndClock) < ISOH_SPIN_COOLDOWN
end

local function isCastStateBlocked()
	local sc = GameRefs.StateController
	local se = GameRefs.StateEnum
	if sc and se and se.Cast then
		local ok, blocked = pcall(function()
			return sc:IsStateBlocked(se.Cast)
		end)
		if ok then
			return blocked == true
		end
	end
	return false
end

local function isIsohSpinTrack(track)
	local anim = track and track.Animation
	if not anim then
		return false
	end
	return string.find(anim.AnimationId, ISOH_SPIN_ANIM_ID, 1, true) ~= nil
end

--// Live Server Player Target Gathering
local function isValidTargetPlayer(player)
	if player == LocalPlayer then
		return false
	end
	local char = player.Character
	if not char or not char.Parent then
		return false
	end
	local hum = char:FindFirstChildOfClass("Humanoid")
	local root = char.PrimaryPart or char:FindFirstChild("HumanoidRootPart")
	if not hum or not root then
		return false
	end
	if hum.Health <= 0 or hum:GetState() == Enum.HumanoidStateType.Dead then
		return false
	end
	local pos = root.Position
	local destroyY = getDestroyHeight()
	if pos.Y <= destroyY + 120 then
		return false
	end
	if pos.Magnitude > 15000 then
		return false
	end
	return true, root, hum
end

local function getLiveOtherPlayers(visitedSet)
	local fresh = {}
	local all = {}
	for _, plr in ipairs(Players:GetPlayers()) do
		if isValidTargetPlayer(plr) then
			table.insert(all, plr)
			if visitedSet and not visitedSet[plr] then
				table.insert(fresh, plr)
			end
		end
	end
	return all, fresh
end

--// Core HeavenlySpin Execution Sequence
local function runHeavenlySpinSequence(track)
	if not state.tojiFarmEnabled or state.isRunningSequence or state.destroyed then
		return
	end

	local character, humanoid, root = getCharacterParts()
	if not character or not humanoid or not root or humanoid.Health <= 0 then
		return
	end

	state.isRunningSequence = true
	state.runToken += 1
	local myToken = state.runToken

	-- Auto-enable Invisible if player forgot to enable it
	if not state.invisibleEnabled then
		setInvisible(true, true)
	end

	local returnCFrame = getSafeReturnCFrame()
	local spinEnded = false
	local animStopped = not track or not track.IsPlaying
	local spinStart = os.clock()

	local sequenceConns = {}
	if track then
		local function bindMarker(markerName)
			local ok, sig = pcall(function()
				return track:GetMarkerReachedSignal(markerName)
			end)
			if ok and sig then
				trackConn(sequenceConns, sig:Connect(function()
					spinEnded = true
				end))
			end
		end
		bindMarker("StopSpin")
		bindMarker("Hit6")
		bindMarker("LastHit")
		trackConn(sequenceConns, track.Stopped:Connect(function()
			spinEnded = true
			animStopped = true
		end))
	end

	-- Also keep listening for newly joined players immediately
	local pendingNewPlayers = {}
	trackConn(sequenceConns, Players.PlayerAdded:Connect(function(plr)
		pendingNewPlayers[plr] = true
	end))

	local spinMaxWindow = math.max(ISOH_SPIN_DURATION + 0.15, 3.8)

	-- Phase 1: Rapidly teleport to all other players during spin so everyone gets hit
	local function canContinueSpin()
		if state.destroyed or not state.tojiFarmEnabled or state.runToken ~= myToken then
			return false
		end
		if spinEnded or animStopped then
			return false
		end
		if (os.clock() - spinStart) >= spinMaxWindow then
			return false
		end
		if not character.Parent or not root.Parent or humanoid.Health <= 0 then
			return false
		end
		return true
	end

	local function dwellOnPlayer(targetPlayer, dwellDuration)
		local dwellStart = os.clock()
		while canContinueSpin() and (os.clock() - dwellStart) < dwellDuration do
			local ok, targetRoot = isValidTargetPlayer(targetPlayer)
			if not ok or not targetRoot then
				break
			end
			local targetPos = targetRoot.Position
			local snapCFrame = CFrame.new(targetPos + Vector3.new(0, 0.5, 0), targetPos)
			teleportRoot(character, root, snapCFrame)
			RunService.Heartbeat:Wait()
		end
	end

	while canContinueSpin() do
		local visitedThisPass = {}
		local targets = getLiveOtherPlayers()

		if #targets == 0 then
			RunService.Heartbeat:Wait()
		else
			local dwell = math.clamp(3.3 / #targets, 0.055, 0.11)
			for _, targetPlayer in ipairs(targets) do
				if not canContinueSpin() then
					break
				end
				visitedThisPass[targetPlayer] = true
				pendingNewPlayers[targetPlayer] = nil
				dwellOnPlayer(targetPlayer, dwell)
			end

			-- Catch any players who joined or respawned mid-pass before starting next pass
			local _, newlyReady = getLiveOtherPlayers(visitedThisPass)
			for _, newPlayer in ipairs(newlyReady) do
				if not canContinueSpin() then
					break
				end
				visitedThisPass[newPlayer] = true
				pendingNewPlayers[newPlayer] = nil
				dwellOnPlayer(newPlayer, 0.06)
			end

			for plr in pairs(pendingNewPlayers) do
				if not canContinueSpin() then
					break
				end
				if not visitedThisPass[plr] and isValidTargetPlayer(plr) then
					visitedThisPass[plr] = true
					pendingNewPlayers[plr] = nil
					dwellOnPlayer(plr, 0.06)
				end
			end
		end
	end

	-- Phase 2: Right before skill finishes, teleport extremely far off-map (void edge)
	state.inFarHold = true
	local farCFrame = getFarVoidCFrame()
	local maxHoldDeadline = spinStart + ISOH_SPIN_ANIM_LEN + 0.35

	while not state.destroyed and state.runToken == myToken and character.Parent and root.Parent and humanoid.Health > 0 do
		teleportRoot(character, root, farCFrame)
		if animStopped or os.clock() >= maxHoldDeadline then
			break
		end
		if not state.tojiFarmEnabled then
			break
		end
		RunService.Heartbeat:Wait()
	end

	-- Hold briefly after LastHit/Stopped so server registers finisher at far position
	if not state.destroyed and state.runToken == myToken and state.tojiFarmEnabled and character.Parent and root.Parent and humanoid.Health > 0 then
		local endBuffer = os.clock() + 0.15
		while os.clock() < endBuffer and state.tojiFarmEnabled and state.runToken == myToken do
			teleportRoot(character, root, farCFrame)
			RunService.Heartbeat:Wait()
		end
	end

	state.inFarHold = false
	state.lastSkillEndClock = os.clock()

	-- Phase 3: Safely return back to map above void
	if character.Parent and root.Parent and humanoid.Health > 0 then
		local safePos = (returnCFrame and isSafeMapPosition(returnCFrame.Position)) and returnCFrame or getSafeReturnCFrame()
		for _ = 1, 3 do
			teleportRoot(character, root, safePos)
			RunService.Heartbeat:Wait()
		end
	end

	clearConns(sequenceConns)
	if state.runToken == myToken then
		state.isRunningSequence = false
	end
end

--// Character Animation Hook & Anti-Void Monitor
local function bindCharacter(character)
	clearConns(state.charConnections)
	state.lastSafeMapCFrame = nil

	if not character then
		return
	end

	if state.invisibleEnabled then
		task.defer(function()
			if state.invisibleEnabled and LocalPlayer.Character == character then
				applyInvisibilityToCharacter(character)
			end
		end)
	end

	local humanoid = character:WaitForChild("Humanoid", 5)
	if not humanoid then
		return
	end
	local animator = humanoid:WaitForChild("Animator", 5) or humanoid

	local function onAnimPlayed(track)
		if state.tojiFarmEnabled and isIsohSpinTrack(track) and not state.isRunningSequence then
			task.spawn(runHeavenlySpinSequence, track)
		end
	end

	trackConn(state.charConnections, animator.AnimationPlayed:Connect(onAnimPlayed))

	for _, playingTrack in ipairs(humanoid:GetPlayingAnimationTracks()) do
		if isIsohSpinTrack(playingTrack) then
			onAnimPlayed(playingTrack)
			break
		end
	end
end

trackConn(state.connections, LocalPlayer.CharacterAdded:Connect(bindCharacter))
if LocalPlayer.Character then
	task.spawn(bindCharacter, LocalPlayer.Character)
end

-- Continuous safe-position tracker & strict anti-void guard
trackConn(state.connections, RunService.Heartbeat:Connect(function()
	if state.destroyed then
		return
	end
	local character, humanoid, root = getCharacterParts()
	if not character or not humanoid or not root or humanoid.Health <= 0 then
		return
	end

	local pos = root.Position
	local destroyY = getDestroyHeight()

	-- Record grounded inside-map position for reliable recovery
	if not state.isRunningSequence and not state.inFarHold then
		if humanoid.FloorMaterial ~= Enum.Material.Air and isSafeMapPosition(pos) then
			state.lastSafeMapCFrame = root.CFrame
		end

		-- Anti-void safety: never drop into the void
		if pos.Y <= destroyY + 120 or (Vector3.new(pos.X, 0, pos.Z).Magnitude > MAP_SAFE_RADIUS and pos.Y < -350) then
			teleportRoot(character, root, getSafeReturnCFrame())
		end
	end
end))

--// Cooldown Auto-Recast Loop when Toji Farm is ON
task.spawn(function()
	while not state.destroyed do
		if state.tojiFarmEnabled and not state.isRunningSequence then
			local character, humanoid, root = getCharacterParts()
			if character and humanoid and root and humanoid.Health > 0 then
				-- Check if HeavenlySpin started externally
				local activeTrack = nil
				for _, track in ipairs(humanoid:GetPlayingAnimationTracks()) do
					if isIsohSpinTrack(track) then
						activeTrack = track
						break
					end
				end

				if activeTrack then
					task.spawn(runHeavenlySpinSequence, activeTrack)
				elseif isUsingHeavenbound() and isHeavenlySpinAvailable() and not isHeavenlySpinOnCooldown() and not isCastStateBlocked() then
					local now = os.clock()
					if now - state.lastCastAttemptClock >= 0.75 then
						state.lastCastAttemptClock = now
						if GameRefs.AbilityController then
							pcall(function()
								GameRefs.AbilityController:ActivateAbility(ISOH_SPIN_ABILITY)
							end)
						end
					end
				end
			end
		end
		task.wait(0.15)
	end
end)

--// WindUI Window & Controls (Strictly 2 toggles: Toji Farm & Invisible)
local isMobile = UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled
local openButtonConfig = {
	Title = "Toji",
	Icon = "swords",
	CornerRadius = UDim.new(1, 0),
	StrokeThickness = 2,
	OnlyMobile = false,
	Enabled = true,
	Draggable = true,
	Color = ColorSequence.new(
		Color3.fromHex("#FF3B30"),
		Color3.fromHex("#FFB340")
	),
}

local Window = WindUI:CreateWindow({
	Title = "Heavenbound",
	Icon = "swords",
	Author = "Toji System",
	Folder = "HeavenboundToji",
	Size = isMobile and UDim2.fromOffset(470, 300) or UDim2.fromOffset(520, 340),
	Transparent = true,
	Theme = "Dark",
	Resizable = true,
	SideBarWidth = isMobile and 135 or 160,
	ToggleKey = Enum.KeyCode.RightShift,
	OpenButton = openButtonConfig,
})

if type(Window.EditOpenButton) == "function" then
	pcall(function()
		Window:EditOpenButton(openButtonConfig)
	end)
end

local MainTab = Window:Tab({
	Title = "Main",
	Icon = "flame",
})

local MainSection = MainTab:Section({
	Title = "Heavenbound",
	Opened = true,
})

MainSection:Toggle({
	Title = "Toji Farm",
	Desc = "Auto-spin teleport across live players & far-map finisher",
	Value = false,
	Callback = function(enabled)
		state.tojiFarmEnabled = enabled == true
		if state.tojiFarmEnabled then
			if not isUsingHeavenbound() then
				notify("Toji Farm", "Enabled. Equip Heavenbound (Toji) & awaken to cast Heavenly Spin.", 3, "info")
			else
				notify("Toji Farm", "Enabled. Ready for Heavenly Spin.", 2, "check")
			end
		else
			state.runToken += 1
			local wasRunning = state.isRunningSequence or state.inFarHold
			state.isRunningSequence = false
			state.inFarHold = false
			if wasRunning then
				local character, humanoid, root = getCharacterParts()
				if character and humanoid and root and humanoid.Health > 0 and not isSafeMapPosition(root.Position) then
					teleportRoot(character, root, getSafeReturnCFrame())
				end
			end
			notify("Toji Farm", "Disabled.", 2, "info")
		end
	end,
})

InvisibleToggle = MainSection:Toggle({
	Title = "Invisible",
	Desc = "Hide character model, VFX and overhead player name",
	Value = false,
	Callback = function(enabled)
		setInvisible(enabled == true, false)
	end,
})

local function cleanupAll()
	if state.destroyed then
		return
	end
	state.destroyed = true
	state.tojiFarmEnabled = false
	state.runToken += 1
	state.isRunningSequence = false
	state.inFarHold = false

	local character, humanoid, root = getCharacterParts()
	if character and humanoid and root and humanoid.Health > 0 and not isSafeMapPosition(root.Position) then
		teleportRoot(character, root, getSafeReturnCFrame())
	end

	setInvisible(false, false)
	clearConns(state.charConnections)
	clearConns(state.connections)

	pcall(function()
		if Window and type(Window.Destroy) == "function" then
			Window:Destroy()
		end
	end)
end

if type(Window.OnDestroy) == "function" then
	pcall(function()
		Window:OnDestroy(cleanupAll)
	end)
end

globalEnv.__HeavenboundTojiCleanup = cleanupAll
notify("Heavenbound", "Loaded WindUI controls.", 2.5, "check")

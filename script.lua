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

--// Safe Game Controller References (verified from JujutsuBeatdown Main.rbxl)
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
	MovementController = tryRequire(findPath(ReplicatedStorage, "Client", "Features", "Movement", "MovementController")),
	WeaponController = tryRequire(findPath(ReplicatedStorage, "Client", "Features", "Weapon", "WeaponController")),
	StateController = tryRequire(findPath(ReplicatedStorage, "Client", "Features", "State", "StateController")),
	Replication = tryRequire(findPath(ReplicatedStorage, "Client", "Features", "Character", "Replication")),
	KeybindData = tryRequire(findPath(ReplicatedStorage, "Shared", "Data", "KeybindData")),
	StateEnum = tryRequire(findPath(ReplicatedStorage, "Shared", "Enums", "State", "StateEnum")),
	TransparencyUtility = tryRequire(findPath(ReplicatedStorage, "Shared", "Utility", "TransparencyUtility")),
	CharacterPacket = tryRequire(findPath(ReplicatedStorage, "Shared", "Network", "CharacterPacket")),
	ReplicatorData = tryRequire(findPath(ReplicatedStorage, "Shared", "Data", "ReplicatorData")),
	TojiAnimData = tryRequire(findPath(ReplicatedStorage, "Shared", "Data", "AnimationData", "Toji")),
	TojiAwakenAnimData = tryRequire(findPath(ReplicatedStorage, "Shared", "Data", "AnimationData", "Awakening", "Toji")),
	IsohSpinData = tryRequire(findPath(ReplicatedStorage, "Shared", "Data", "Ability", "Toji", "AwakenSkills", "IsohSpin")),
}

local ISOH_SPIN_ABILITY = "IsohSpin"
local ISOH_SPIN_CE_CD = (GameRefs.IsohSpinData and GameRefs.IsohSpinData.HotbarSettings and GameRefs.IsohSpinData.HotbarSettings.CECDName) or "Inverted Spear"
local ISOH_SPIN_ANIM_ID = tostring((GameRefs.TojiAnimData and GameRefs.TojiAnimData.IsohSpin) or 137566435562830)
local VICTIM_CHAIN_ANIM_ID = tostring((GameRefs.TojiAwakenAnimData and GameRefs.TojiAwakenAnimData.VictimIsohChain) or 135321912171685)
local ISOH_SPIN_DURATION = (GameRefs.IsohSpinData and GameRefs.IsohSpinData.SpinDuration) or 4.13
local ISOH_SPIN_ANIM_LEN = (GameRefs.IsohSpinData and GameRefs.IsohSpinData.Animations and GameRefs.IsohSpinData.Animations.Spin and GameRefs.IsohSpinData.Animations.Spin.Length) or 6.2
local ISOH_SPIN_COOLDOWN = (GameRefs.IsohSpinData and GameRefs.IsohSpinData.MoveCooldown) or 21
local CLIENT_REP_RATE = (GameRefs.ReplicatorData and GameRefs.ReplicatorData.ClientReplicationRate) or 0.05
local IDLE_UNDERGROUND_INTERVAL = 0.05
local SERIAL_LEAP_STEP = 90
local COMBAT_REAL_HOLD = 0.042
local COMBAT_LEAP_HOLD = 0.014
local GOLDEN_ANGLE = 2.399963229728653

-- Compact void drop just outside the playable map edges (map X:[-561..739], Z:[-877..515], Y:[-540..295])
local VOID_JUMP_XZ = Vector2.new(1200, 900)
local DEFAULT_SAFE_SPAWN = CFrame.new(46, -85, -173)
local RENDER_RESTORE_STEP = "HeavenboundTojiInvisRestore"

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
		desynced = false,
		combatUntil = 0,
		combatPhase = "idle",
		phaseUntil = 0,
		scatterStep = 0,
		lastScatterPos = nil,
		savedCFrame = nil,
		savedLinearVel = nil,
		savedAngularVel = nil,
		hiddenAnchor = nil,
		records = {},
		enabledRecords = {},
		humanoidProps = nil,
		connections = {},
		renderBound = false,
		preSimConn = nil,
		origActivateAbility = nil,
		origReleaseAbility = nil,
		origDashCast = nil,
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
	if y ~= y then
		return -500
	end
	return y
end

local function getHiddenRepY()
	local destroyY = getDestroyHeight()
	-- Place hidden server character safely below deepest map geometry (~-540) and well above void (-2000)
	if destroyY <= -1200 then
		return -850
	end
	return math.max(destroyY + 350, 1500)
end

local function getSuperFastScatterCFrame(realCF)
	local invis = state.invisData
	local step = (invis.scatterStep or 0) + 1
	invis.scatterStep = step

	local destroyY = getDestroyHeight()
	local pos = realCF.Position
	local angle = step * GOLDEN_ANGLE + math.random() * 0.75
	local radius = math.random(320, 960)
	local scatterX = math.clamp(pos.X + math.cos(angle) * radius, -1750, 1750)
	local scatterZ = math.clamp(pos.Z + math.sin(angle) * radius, -1750, 1750)
	local scatterY
	if destroyY <= -1200 then
		-- Randomly cycle across safe deep underground strata well above -2000 void
		scatterY = -math.random(1280, 1480)
	else
		scatterY = math.max(destroyY + 450, 1450) + math.random(0, 420)
	end

	local rot = CFrame.Angles(0, (math.random() - 0.5) * 6.283185, 0)
	return CFrame.new(scatterX, scatterY, scatterZ) * rot
end

local function getVoidFinisherCFrame()
	local destroyY = getDestroyHeight()
	local targetY = (destroyY <= -1200) and -750 or math.max(destroyY + 350, -350)
	return CFrame.new(VOID_JUMP_XZ.X, targetY, VOID_JUMP_XZ.Y)
end

local function isSafeMapPosition(pos)
	local destroyY = getDestroyHeight()
	if pos.Y <= destroyY + 140 or pos.Y < -580 then
		return false
	end
	if (Vector2.new(pos.X, pos.Z) - VOID_JUMP_XZ).Magnitude < 250 then
		return false
	end
	if Vector3.new(pos.X, 0, pos.Z).Magnitude > 2200 then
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

local function restoreDesyncedRoot()
	local invis = state.invisData
	if not invis.desynced or not invis.savedCFrame then
		return
	end
	local _, _, root = getCharacterParts()
	if root and root.Parent then
		-- If server explicitly grabbed/moved root onto the surface, preserve server position instead of snapping back
		local serverMovedToMap = invis.lastScatterPos
			and (root.Position - invis.lastScatterPos).Magnitude > 140
			and isSafeMapPosition(root.Position)
		if not serverMovedToMap then
			root.CFrame = invis.savedCFrame
			if invis.savedLinearVel then
				root.AssemblyLinearVelocity = invis.savedLinearVel
			end
			if invis.savedAngularVel then
				root.AssemblyAngularVelocity = invis.savedAngularVel
			end
		end
	end
	invis.desynced = false
	invis.lastScatterPos = nil
end

local function getSafeReturnCFrame()
	restoreDesyncedRoot()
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

local function syncSerialFromReplication()
	if GameRefs.Replication and type(GameRefs.Replication.localFrame) == "number" then
		state.localFrame = GameRefs.Replication.localFrame % 256
	end
end

local function syncSerialToReplication()
	if GameRefs.Replication and type(GameRefs.Replication.localFrame) == "number" then
		GameRefs.Replication.localFrame = state.localFrame % 256
	end
end

local function flushClientReplicator(rootCFrame, forceFlush, minInterval, serialStep)
	local now = os.clock()
	local rate = minInterval or CLIENT_REP_RATE
	if not forceFlush and (now - state.lastRepFlushClock < rate) then
		return
	end
	state.lastRepFlushClock = now

	local packet = GameRefs.CharacterPacket
	local repData = GameRefs.ReplicatorData
	if not (packet and packet.OutgoingClientReplicator and repData and repData.EncodeCFrame) then
		return
	end
	local step = serialStep or 1
	state.localFrame = (state.localFrame + step) % 256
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

local function teleportRoot(character, root, targetCFrame, forceFlush)
	zeroRootMotion(root)
	root.CFrame = targetCFrame
	if character.PrimaryPart == root then
		character:PivotTo(targetCFrame)
	end
	flushClientReplicator(targetCFrame, forceFlush)
end

--// True FE Invisibility (Server-Replicated Position Desync + Full Local Model/Name Hide)
local function ensureHiddenAnchor()
	local invis = state.invisData
	if invis.hiddenAnchor and invis.hiddenAnchor.Parent then
		return invis.hiddenAnchor
	end
	local anchor = Instance.new("Part")
	anchor.Name = "HeavenboundHiddenAnchor"
	anchor.Size = Vector3.new(1, 1, 1)
	anchor.Anchored = true
	anchor.CanCollide = false
	anchor.CanTouch = false
	anchor.CanQuery = false
	anchor.Transparency = 1
	anchor.CFrame = CFrame.new(0, getHiddenRepY(), 0)
	anchor.Parent = Workspace.CurrentCamera or ReplicatedStorage
	invis.hiddenAnchor = anchor
	return anchor
end

local function destroyHiddenAnchor()
	local invis = state.invisData
	if invis.hiddenAnchor then
		pcall(function()
			invis.hiddenAnchor:Destroy()
		end)
		invis.hiddenAnchor = nil
	end
end

local function setReplicationRoot(part)
	if GameRefs.Replication and type(GameRefs.Replication.SetCharacterRoot) == "function" then
		pcall(function()
			GameRefs.Replication.SetCharacterRoot(part)
		end)
	end
end

local function bindRenderRestore()
	local invis = state.invisData
	if not invis.renderBound then
		invis.renderBound = true
		RunService:BindToRenderStep(RENDER_RESTORE_STEP, Enum.RenderPriority.First.Value, function()
			if state.invisData.active and not state.isRunningSequence and not state.inFarHold then
				restoreDesyncedRoot()
			end
		end)
	end
	if not invis.preSimConn then
		-- Restore before every physics step so local camera/movement stay smooth
		invis.preSimConn = RunService.PreSimulation:Connect(function()
			if state.invisData.active and not state.isRunningSequence and not state.inFarHold then
				restoreDesyncedRoot()
			end
		end)
	end
end

local function ensureExclusiveReplication()
	if GameRefs.Replication and GameRefs.Replication.characterRoot ~= nil then
		setReplicationRoot(nil)
	end
end

local function applyUndergroundLeap(root, realCF, forceFlush, serialStep, minInterval)
	local invis = state.invisData
	invis.savedCFrame = realCF
	invis.savedLinearVel = root.AssemblyLinearVelocity
	invis.savedAngularVel = root.AssemblyAngularVelocity

	local scatterCF = getSuperFastScatterCFrame(realCF)
	ensureExclusiveReplication()
	flushClientReplicator(scatterCF, forceFlush, minInterval or IDLE_UNDERGROUND_INTERVAL, serialStep or 1)

	invis.desynced = true
	invis.lastScatterPos = scatterCF.Position
	root.CFrame = scatterCF
end

local function unbindRenderRestore()
	local invis = state.invisData
	if invis.renderBound then
		invis.renderBound = false
		pcall(function()
			RunService:UnbindFromRenderStep(RENDER_RESTORE_STEP)
		end)
	end
	if invis.preSimConn then
		pcall(function()
			invis.preSimConn:Disconnect()
		end)
		invis.preSimConn = nil
	end
end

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
	restoreDesyncedRoot()
	invis.active = false
	invis.combatUntil = 0
	invis.combatPhase = "idle"
	invis.phaseUntil = 0
	invis.lastScatterPos = nil
	invis.savedCFrame = nil
	invis.savedLinearVel = nil
	invis.savedAngularVel = nil
	unbindRenderRestore()
	clearConns(invis.connections)

	local character, _, root = getCharacterParts()
	if root then
		if restoreInstances then
			flushClientReplicator(root.CFrame, true, 0, 1)
		end
		syncSerialToReplication()
		setReplicationRoot(root)
	else
		syncSerialToReplication()
	end
	if restoreInstances then
		destroyHiddenAnchor()
	end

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
	invis.combatPhase = "idle"
	invis.phaseUntil = 0
	syncSerialFromReplication()

	local _, humanoid, root = getCharacterParts(character)
	if root then
		if not state.isRunningSequence and not state.inFarHold then
			setReplicationRoot(nil)
			flushClientReplicator(getSuperFastScatterCFrame(root.CFrame), true, 0, SERIAL_LEAP_STEP)
		end
	end
	bindRenderRestore()

	if GameRefs.TransparencyUtility then
		pcall(function()
			GameRefs.TransparencyUtility:ActivateTransparency(character, "TojiFarmInvis", {
				Priority = 99,
				Transparency = 1,
				ShowVFX = true,
			})
		end)
	end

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

--// Combat Sync Window (keeps server hitboxes accurate for M1s, dashes & skills while Invisible is ON)
local COMBAT_STATE_KEYS = { "Attack", "Cast", "Hold", "Dash" }
local COMBAT_KEYBIND_DURATIONS = {
	LightAttack = 0.65,
	Dash = 0.65,
	Slot1 = 0.90,
	Slot2 = 0.90,
	Slot3 = 0.90,
	Slot4 = 0.90,
	Gear = 0.70,
	CursedEnergy = 0.75,
	Awaken = 1.00,
}

local COMBAT_STATE_SET = {}
if GameRefs.StateEnum then
	for _, key in ipairs(COMBAT_STATE_KEYS) do
		local val = GameRefs.StateEnum[key]
		if val ~= nil then
			COMBAT_STATE_SET[val] = true
		end
	end
end

local function connectSignal(list, signal, fn)
	if not signal then
		return nil
	end
	local ok, conn = pcall(function()
		return signal:Connect(fn)
	end)
	if ok and conn then
		return trackConn(list, conn)
	end
	return nil
end

local function hasActiveCombatState()
	local sc = GameRefs.StateController
	local se = GameRefs.StateEnum
	if sc and se and type(sc.GetState) == "function" then
		for _, key in ipairs(COMBAT_STATE_KEYS) do
			local stateName = se[key]
			if stateName then
				local ok, active = pcall(function()
					return sc:GetState(stateName)
				end)
				if ok and active then
					return true
				end
			end
		end
	end

	local wc = GameRefs.WeaponController
	if wc and (wc.HoldingM1 or wc.IsAttacking) then
		return true
	end

	local mc = GameRefs.MovementController
	if mc and mc.isDashing then
		return true
	end

	local ac = GameRefs.AbilityController
	if ac and ac.CastingAbility then
		return true
	end

	return false
end

local function isInCombatSyncWindow()
	local invis = state.invisData
	if not invis.active then
		return false
	end
	if os.clock() < (invis.combatUntil or 0) then
		return true
	end
	if hasActiveCombatState() then
		invis.combatUntil = os.clock() + 0.25
		return true
	end
	return false
end

local function syncRealCombatWindow(duration)
	local invis = state.invisData
	if state.destroyed or not invis.active then
		return
	end

	local now = os.clock()
	local windowEnd = now + (duration or 0.65)
	if windowEnd > (invis.combatUntil or 0) then
		invis.combatUntil = windowEnd
	end

	if state.isRunningSequence or state.inFarHold then
		return
	end

	restoreDesyncedRoot()
	local _, _, root = getCharacterParts()
	if root and root.Parent then
		ensureExclusiveReplication()
		invis.savedCFrame = root.CFrame
		-- Only emit a single realCF (+1) packet if not already in an active real burst
		if invis.combatPhase ~= "real" then
			invis.combatPhase = "real"
			invis.phaseUntil = now + COMBAT_REAL_HOLD
			flushClientReplicator(root.CFrame, true, 0, 1)
		end
	end
end

local function getMatchingCombatInputDuration(input, gameProcessed)
	local kb = GameRefs.KeybindData
	local hasM1Signal = GameRefs.WeaponController and GameRefs.WeaponController.M1Signal ~= nil

	if kb then
		for actionName, duration in pairs(COMBAT_KEYBIND_DURATIONS) do
			local entry = kb[actionName]
			if type(entry) == "table" then
				local mk = entry.MouseKeyboard
				local gp = entry.Gamepad
				local matched = (mk ~= nil and (input.KeyCode == mk or input.UserInputType == mk))
					or (gp ~= nil and input.KeyCode == gp)
				if matched then
					if input.UserInputType == Enum.UserInputType.MouseButton1 and (hasM1Signal or gameProcessed) then
						return nil
					end
					return duration
				end
			end
		end
		return nil
	end

	if input.UserInputType == Enum.UserInputType.MouseButton1 then
		if hasM1Signal or gameProcessed then
			return nil
		end
		return 0.65
	end

	local key = input.KeyCode
	if key == Enum.KeyCode.Q then
		return 0.65
	elseif key == Enum.KeyCode.One or key == Enum.KeyCode.Two or key == Enum.KeyCode.Three or key == Enum.KeyCode.Four then
		return 0.90
	elseif key == Enum.KeyCode.Five then
		return 0.70
	elseif key == Enum.KeyCode.E then
		return 0.75
	elseif key == Enum.KeyCode.G then
		return 1.00
	end
	return nil
end

local function restoreCombatMethodHooks()
	local invis = state.invisData
	local ac = GameRefs.AbilityController
	if ac then
		if invis.origActivateAbility then
			ac.ActivateAbility = invis.origActivateAbility
			invis.origActivateAbility = nil
		end
		if invis.origReleaseAbility then
			ac.ReleaseAbility = invis.origReleaseAbility
			invis.origReleaseAbility = nil
		end
	end
	local dashMod = GameRefs.MovementController and GameRefs.MovementController.MovementFunctions and GameRefs.MovementController.MovementFunctions.Dash
	if dashMod and invis.origDashCast then
		dashMod.Cast = invis.origDashCast
		invis.origDashCast = nil
	end
end

-- Wrap combat controllers & signals so M1s, dashes, and skills fire from true surface root
connectSignal(state.connections, GameRefs.WeaponController and GameRefs.WeaponController.M1Signal, function()
	if state.invisData.active then
		syncRealCombatWindow(0.65)
	end
end)

connectSignal(state.connections, GameRefs.HotbarController and GameRefs.HotbarController.SlotPressed, function()
	if state.invisData.active then
		syncRealCombatWindow(0.65)
	end
end)

local function bindStateSignal(sig, duration)
	connectSignal(state.connections, sig, function(stateName)
		if state.invisData.active and COMBAT_STATE_SET[stateName] then
			syncRealCombatWindow(duration)
		end
	end)
end

if GameRefs.StateController then
	bindStateSignal(GameRefs.StateController.StateAddedSignal, 0.50)
	bindStateSignal(GameRefs.StateController.ClientStateAddedSignal, 0.50)
	bindStateSignal(GameRefs.StateController.StateRemovedSignal, 0.25)
	bindStateSignal(GameRefs.StateController.ClientStateRemovedSignal, 0.25)
end

if GameRefs.AbilityController and type(GameRefs.AbilityController.ActivateAbility) == "function" then
	local ac = GameRefs.AbilityController
	local origActivate = ac.ActivateAbility
	state.invisData.origActivateAbility = origActivate
	ac.ActivateAbility = function(self, abilityName, ...)
		local invis = state.invisData
		local isIdleInvis = invis.active and not state.destroyed and not state.isRunningSequence and not state.inFarHold
		local startedRealBurst = false
		if isIdleInvis then
			restoreDesyncedRoot()
			ensureExclusiveReplication()
			local _, _, root = getCharacterParts()
			if root and root.Parent then
				invis.savedCFrame = root.CFrame
				if invis.combatPhase ~= "real" then
					invis.combatPhase = "real"
					invis.phaseUntil = os.clock() + COMBAT_REAL_HOLD
					flushClientReplicator(root.CFrame, true, 0, 1)
					startedRealBurst = true
				end
			end
		end

		local results = table.pack(origActivate(self, abilityName, ...))
		if isIdleInvis then
			local activated = results[1] == true or (self and self.CastingAbility ~= nil and self.CastingAbility ~= false)
			if activated then
				syncRealCombatWindow(0.95)
			elseif startedRealBurst and not isInCombatSyncWindow() then
				invis.combatPhase = "idle"
				invis.phaseUntil = 0
				local _, _, curRoot = getCharacterParts()
				if curRoot and curRoot.Parent then
					applyUndergroundLeap(curRoot, curRoot.CFrame, true, SERIAL_LEAP_STEP, 0)
				end
			end
		end
		return table.unpack(results, 1, results.n)
	end

	if type(ac.ReleaseAbility) == "function" then
		local origRelease = ac.ReleaseAbility
		state.invisData.origReleaseAbility = origRelease
		ac.ReleaseAbility = function(self, ...)
			if state.invisData.active then
				syncRealCombatWindow(0.50)
			end
			return origRelease(self, ...)
		end
	end
end

do
	local dashMod = GameRefs.MovementController and GameRefs.MovementController.MovementFunctions and GameRefs.MovementController.MovementFunctions.Dash
	if dashMod and type(dashMod.Cast) == "function" then
		local origDashCast = dashMod.Cast
		state.invisData.origDashCast = origDashCast
		dashMod.Cast = function(char, params, ...)
			if state.invisData.active then
				syncRealCombatWindow(0.65)
			end
			return origDashCast(char, params, ...)
		end
	end
end

trackConn(state.connections, UserInputService.InputBegan:Connect(function(input, gameProcessed)
	if not state.invisData.active or state.isRunningSequence or state.inFarHold then
		return
	end
	if UserInputService:GetFocusedTextBox() then
		return
	end
	local duration = getMatchingCombatInputDuration(input, gameProcessed)
	if duration then
		syncRealCombatWindow(duration)
	end
end))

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

local function isVictimCaughtInSpin(targetHumanoid)
	if not targetHumanoid then
		return false
	end
	for _, track in ipairs(targetHumanoid:GetPlayingAnimationTracks()) do
		local anim = track.Animation
		if anim and string.find(anim.AnimationId, VICTIM_CHAIN_ANIM_ID, 1, true) ~= nil then
			return true
		end
	end
	return false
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
	if pos.Magnitude > 10000 then
		return false
	end
	return true, root, hum
end

local function partitionLiveTargets(caughtSet)
	local uncaught = {}
	local caught = {}
	for _, plr in ipairs(Players:GetPlayers()) do
		local ok, _, hum = isValidTargetPlayer(plr)
		if ok then
			if not caughtSet[plr] and isVictimCaughtInSpin(hum) then
				caughtSet[plr] = true
			end
			if caughtSet[plr] then
				table.insert(caught, plr)
			else
				table.insert(uncaught, plr)
			end
		end
	end
	return uncaught, caught
end

--// Core HeavenlySpin Execution Sequence
local function runHeavenlySpinSequence(track)
	if not state.tojiFarmEnabled or state.isRunningSequence or state.destroyed then
		return
	end

	-- Pause idle underground desync before reading/teleporting real position
	restoreDesyncedRoot()

	local character, humanoid, root = getCharacterParts()
	if not character or not humanoid or not root or humanoid.Health <= 0 then
		return
	end

	state.isRunningSequence = true
	state.runToken += 1
	local myToken = state.runToken

	-- Auto-enable Invisible if player forgot
	if not state.invisibleEnabled then
		setInvisible(true, true)
	end
	-- Replicate real root during active Spin so server hitbox registers every player
	syncSerialToReplication()
	setReplicationRoot(root)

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

	local pendingNewPlayers = {}
	trackConn(sequenceConns, Players.PlayerAdded:Connect(function(plr)
		pendingNewPlayers[plr] = true
	end))

	local spinMaxWindow = math.max(ISOH_SPIN_DURATION + 0.15, 3.9)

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

	local function snapToPlayer(targetPlayer, maxDwell, stopOnCaught, caughtSet)
		local dwellStart = os.clock()
		local firstSnap = true
		while canContinueSpin() and (os.clock() - dwellStart) < maxDwell do
			local ok, targetRoot, targetHum = isValidTargetPlayer(targetPlayer)
			if not ok or not targetRoot then
				break
			end
			if isVictimCaughtInSpin(targetHum) then
				caughtSet[targetPlayer] = true
				if stopOnCaught and (os.clock() - dwellStart) >= 0.06 then
					break
				end
			end
			-- Slight velocity lead keeps target well within InitSpinRange (15 studs)
			local leadPos = targetRoot.Position + targetRoot.AssemblyLinearVelocity * 0.04
			local snapCFrame = CFrame.new(leadPos + Vector3.new(0, 0.35, 0), leadPos)
			teleportRoot(character, root, snapCFrame, firstSnap)
			firstSnap = false
			RunService.Heartbeat:Wait()
		end
	end

	-- Phase 1: Gather ALL live server players (prioritize uncaught players until everyone is caught)
	local caughtSet = {}
	local visitedAtLeastOnce = {}

	while canContinueSpin() do
		local uncaught, caught = partitionLiveTargets(caughtSet)

		if #uncaught == 0 and #caught == 0 then
			RunService.Heartbeat:Wait()
		else
			-- Prioritize uncaught targets with full SpinInterval (0.1s) coverage + instant flush
			if #uncaught > 0 then
				local uncaughtDwell = math.clamp(2.4 / #uncaught, 0.10, 0.17)
				for _, targetPlayer in ipairs(uncaught) do
					if not canContinueSpin() then
						break
					end
					visitedAtLeastOnce[targetPlayer] = true
					pendingNewPlayers[targetPlayer] = nil
					snapToPlayer(targetPlayer, uncaughtDwell, true, caughtSet)
				end
			end

			-- Keep already-caught targets swept tightly in the cluster
			if #caught > 0 and canContinueSpin() then
				local caughtDwell = math.clamp(1.2 / #caught, 0.055, 0.09)
				for _, targetPlayer in ipairs(caught) do
					if not canContinueSpin() then
						break
					end
					visitedAtLeastOnce[targetPlayer] = true
					pendingNewPlayers[targetPlayer] = nil
					snapToPlayer(targetPlayer, caughtDwell, false, caughtSet)
				end
			end

			-- Catch any newly joined or just-respawned players immediately
			for plr in pairs(pendingNewPlayers) do
				if not canContinueSpin() then
					break
				end
				if isValidTargetPlayer(plr) then
					visitedAtLeastOnce[plr] = true
					pendingNewPlayers[plr] = nil
					snapToPlayer(plr, 0.14, true, caughtSet)
				end
			end

			-- Check if any live player hasn't been visited yet
			local remainingUncaught = partitionLiveTargets(caughtSet)
			if #remainingUncaught == 0 and (os.clock() - spinStart) >= (ISOH_SPIN_DURATION - 0.35) then
				-- All live players gathered and spin is right at end -> proceed to compact void finisher
				local allVisited = true
				for _, plr in ipairs(Players:GetPlayers()) do
					if not visitedAtLeastOnce[plr] and isValidTargetPlayer(plr) then
						allVisited = false
						break
					end
				end
				if allVisited then
					break
				end
			end
		end
	end

	-- Phase 2: Compact void-edge finisher (close enough outside map that zero victims drop out, impossible to escape)
	state.inFarHold = true
	local voidCFrame = getVoidFinisherCFrame()
	local maxHoldDeadline = spinStart + ISOH_SPIN_ANIM_LEN + 0.35
	local firstVoidSnap = true

	while not state.destroyed and state.runToken == myToken and character.Parent and root.Parent and humanoid.Health > 0 do
		teleportRoot(character, root, voidCFrame, firstVoidSnap)
		firstVoidSnap = false
		if animStopped or os.clock() >= maxHoldDeadline or not state.tojiFarmEnabled then
			break
		end
		RunService.Heartbeat:Wait()
	end

	if not state.destroyed and state.runToken == myToken and state.tojiFarmEnabled and character.Parent and root.Parent and humanoid.Health > 0 then
		local endBuffer = os.clock() + 0.15
		while os.clock() < endBuffer and state.tojiFarmEnabled and state.runToken == myToken do
			teleportRoot(character, root, voidCFrame, false)
			RunService.Heartbeat:Wait()
		end
	end

	state.inFarHold = false
	state.lastSkillEndClock = os.clock()

	-- Phase 3: Safely return to map and immediately resume underground invisibility desync if enabled
	if character.Parent and root.Parent and humanoid.Health > 0 then
		local safePos = (returnCFrame and isSafeMapPosition(returnCFrame.Position)) and returnCFrame or getSafeReturnCFrame()
		for i = 1, 3 do
			teleportRoot(character, root, safePos, i == 1)
			RunService.Heartbeat:Wait()
		end
	end

	clearConns(sequenceConns)
	if state.runToken == myToken then
		state.isRunningSequence = false
		state.invisData.combatUntil = 0
		state.invisData.combatPhase = "idle"
		state.invisData.phaseUntil = 0
		state.invisData.lastScatterPos = nil
		if state.invisibleEnabled then
			syncSerialFromReplication()
			setReplicationRoot(nil)
			local _, _, curRoot = getCharacterParts()
			if curRoot then
				flushClientReplicator(getSuperFastScatterCFrame(curRoot.CFrame), true, 0, SERIAL_LEAP_STEP)
			end
		end
	end
end

--// Character Animation Hook & Anti-Void Monitor
local function bindCharacter(character)
	clearConns(state.charConnections)
	state.lastSafeMapCFrame = nil
	state.invisData.combatUntil = 0
	state.invisData.combatPhase = "idle"
	state.invisData.phaseUntil = 0
	state.invisData.lastScatterPos = nil

	if not character then
		return
	end

	local function bindTool(inst)
		if inst:IsA("Tool") then
			trackConn(state.charConnections, inst.Activated:Connect(function()
				if state.invisData.active then
					syncRealCombatWindow(0.65)
				end
			end))
		end
	end

	for _, child in ipairs(character:GetChildren()) do
		bindTool(child)
	end
	trackConn(state.charConnections, character.ChildAdded:Connect(bindTool))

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

	local function bindHitMarkers(track)
		local trackConns = {}
		local cleaned = false
		local function cleanupTrack()
			if cleaned then
				return
			end
			cleaned = true
			clearConns(trackConns)
		end

		local function onHitMarker()
			if state.invisData.active and not state.isRunningSequence and not state.inFarHold and isInCombatSyncWindow() then
				syncRealCombatWindow(0.22)
			end
		end

		local krOk, krSig = pcall(function()
			return track.KeyframeReached
		end)
		if krOk and krSig then
			trackConn(trackConns, krSig:Connect(onHitMarker))
		end

		for _, markerName in ipairs({ "Hit", "Hit1", "Hit2", "Hit3", "Hit4", "Hit5", "Hit6", "LastHit", "Slam", "Grab", "Slash", "Punch", "Kick", "Damage", "Fire", "Release" }) do
			local ok, sig = pcall(function()
				return track:GetMarkerReachedSignal(markerName)
			end)
			if ok and sig then
				trackConn(trackConns, sig:Connect(onHitMarker))
			end
		end

		trackConn(trackConns, character.AncestryChanged:Connect(function(_, parent)
			if not parent then
				cleanupTrack()
			end
		end))
		trackConn(state.charConnections, track.Stopped:Connect(cleanupTrack))
	end

	local function onAnimPlayed(track)
		if state.tojiFarmEnabled and isIsohSpinTrack(track) and not state.isRunningSequence then
			task.spawn(runHeavenlySpinSequence, track)
		elseif track then
			bindHitMarkers(track)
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

-- Continuous safe-position tracker, strict anti-void guard & FE underground invisibility desync
trackConn(state.connections, RunService.Heartbeat:Connect(function()
	if state.destroyed then
		return
	end
	local character, humanoid, root = getCharacterParts()
	if not character or not humanoid or not root or humanoid.Health <= 0 then
		return
	end

	if state.isRunningSequence or state.inFarHold then
		return
	end

	-- Ensure root isn't stuck desynced if Invisible was disabled
	if not state.invisibleEnabled then
		restoreDesyncedRoot()
	end

	local pos = root.Position
	local destroyY = getDestroyHeight()

	-- Record grounded inside-map position for reliable recovery
	if humanoid.FloorMaterial ~= Enum.Material.Air and isSafeMapPosition(pos) then
		state.lastSafeMapCFrame = root.CFrame
	end

	-- Anti-void safety: never drop into the void
	if pos.Y <= destroyY + 120 or (pos.Y < -580 and not state.invisData.desynced) then
		teleportRoot(character, root, getSafeReturnCFrame(), true)
		pos = root.Position
	end

	-- Serial-Leap FE Invisibility: server gets 42ms realCF (+1) hit bursts; other clients snap past realCF via +90 leap
	if state.invisibleEnabled and state.invisData.active then
		local invis = state.invisData
		restoreDesyncedRoot()
		ensureExclusiveReplication()
		local realCF = root.CFrame
		local now = os.clock()

		if isInCombatSyncWindow() then
			if invis.combatPhase == "real" then
				if now < (invis.phaseUntil or 0) then
					invis.savedCFrame = realCF
				else
					invis.combatPhase = "leap"
					invis.phaseUntil = now + COMBAT_LEAP_HOLD
					applyUndergroundLeap(root, realCF, true, SERIAL_LEAP_STEP, 0)
				end
			elseif invis.combatPhase == "leap" then
				if now < (invis.phaseUntil or 0) then
					applyUndergroundLeap(root, realCF, false, 1, IDLE_UNDERGROUND_INTERVAL)
				else
					invis.combatPhase = "real"
					invis.phaseUntil = now + COMBAT_REAL_HOLD
					invis.savedCFrame = realCF
					flushClientReplicator(realCF, true, 0, 1)
				end
			else
				invis.combatPhase = "real"
				invis.phaseUntil = now + COMBAT_REAL_HOLD
				invis.savedCFrame = realCF
				flushClientReplicator(realCF, true, 0, 1)
			end
		else
			if invis.combatPhase == "real" then
				invis.combatPhase = "idle"
				invis.phaseUntil = 0
				applyUndergroundLeap(root, realCF, true, SERIAL_LEAP_STEP, 0)
			else
				invis.combatPhase = "idle"
				invis.phaseUntil = 0
				applyUndergroundLeap(root, realCF, false, 1, IDLE_UNDERGROUND_INTERVAL)
			end
		end
	end
end))

--// Cooldown Auto-Recast Loop when Toji Farm is ON
task.spawn(function()
	while not state.destroyed do
		if state.tojiFarmEnabled and not state.isRunningSequence then
			local character, humanoid, root = getCharacterParts()
			if character and humanoid and root and humanoid.Health > 0 then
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
						restoreDesyncedRoot()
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
	Desc = "Gather all players with Heavenly Spin & compact void finisher",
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
					teleportRoot(character, root, getSafeReturnCFrame(), true)
				end
			end
			if state.invisibleEnabled then
				syncSerialFromReplication()
				setReplicationRoot(nil)
				local _, _, curRoot = getCharacterParts()
				if curRoot then
					flushClientReplicator(getSuperFastScatterCFrame(curRoot.CFrame), true, 0, SERIAL_LEAP_STEP)
				end
			end
			notify("Toji Farm", "Disabled.", 2, "info")
		end
	end,
})

InvisibleToggle = MainSection:Toggle({
	Title = "Invisible",
	Desc = "Serial-Leap FE invisibility (hits & skills land, hidden from others)",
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

	restoreDesyncedRoot()
	local character, humanoid, root = getCharacterParts()
	if character and humanoid and root and humanoid.Health > 0 and not isSafeMapPosition(root.Position) then
		teleportRoot(character, root, getSafeReturnCFrame(), true)
	end

	setInvisible(false, false)
	restoreCombatMethodHooks()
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

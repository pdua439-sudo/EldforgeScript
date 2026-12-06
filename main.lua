--!strict
-- ELD FORGE - MIMIMAP HUB

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local HttpService = game:GetService("HttpService")
local VirtualInputManager = game:GetService("VirtualInputManager")
local GuiService = game:GetService("GuiService")

local LocalPlayer = Players.LocalPlayer

-- ============================================================================
-- 1. CONFIG MODULE
-- ============================================================================
local Config = {}
Config.State = {
	-- Auto Farm
	AutoFarm = false,
	FlySpeed = 105,
	FarmDistance = 2.0,
	FarmHeightOffset = 0,
	-- Movement & Inf Dash
	WalkSpeedEnabled = false,
	WalkSpeed = 24,
	JumpPowerEnabled = false,
	JumpPower = 60,
	NoFallDamage = false,
	InfDash = false,
	DashKey = "Q", -- "Q", "LeftShift", "LeftControl"
	DashPower = 95,
	SavedCFrame = nil :: CFrame?,
	-- Combat, Fast Attack & Auto Block (0.15s window)
	AutoBlock = false,
	BlockMode = "F",
	ParryLeadTime = 0.04,
	ParryWindow = 0.15,
	ParryRange = 18,
	FastAttack = false,
	AttackSpeedMult = 1.8,
	AttackDelay = 0.22,
	DamageInfo = false,
	TargetLock = false,
	AutoAttack = false,
	CooldownTracker = false,
	-- ESP (Player, NPC, Boss, Distance, Health - X-Ray Full Map)
	PlayerESP = false,
	NPCESP = false,
	NPCFilter = "ALL",
	BossESP = false,
	DistanceESP = false,
	HealthESP = false,
}

local FILE_NAME = "EldForge_Config.json"

function Config.Save()
	local serializable = {}
	for k, v in pairs(Config.State) do
		if typeof(v) ~= "CFrame" and typeof(v) ~= "EnumItem" then
			serializable[k] = v
		end
	end
	local ok, encoded = pcall(function()
		return HttpService:JSONEncode(serializable)
	end)
	if ok and writefile then
		pcall(writefile, FILE_NAME, encoded)
	end
end

function Config.Load()
	if isfile and readfile and isfile(FILE_NAME) then
		local ok, raw = pcall(readfile, FILE_NAME)
		if ok then
			local decodeOk, decoded = pcall(function()
				return HttpService:JSONDecode(raw)
			end)
			if decodeOk and type(decoded) == "table" then
				for k, v in pairs(decoded) do
					if Config.State[k] ~= nil and typeof(Config.State[k]) == typeof(v) then
						Config.State[k] = v
					end
				end
			end
		end
	end
end

-- ============================================================================
-- 2. FAST HOSTILE & NPC CACHE (QUÉT ĐỦ TOÀN MAP, KHÔNG BỎ SÓT KHI STREAM)
-- ============================================================================
local activeMainFrame: Frame? = nil
local hubScreenGui: ScreenGui? = nil

type HostileEntry = {
	Model: Model,
	Humanoid: Humanoid,
	Root: BasePart,
	CleanName: string,
	IsBoss: boolean,
}

type NPCEntry = {
	Model: Model,
	Humanoid: Humanoid,
	Root: BasePart,
	Name: string,
}

local HostileCache: { [Model]: HostileEntry } = {}
local NPCCache: { [Model]: NPCEntry } = {}
local PromptLocations: { Vector3 } = {}
local cacheConns: { RBXScriptConnection } = {}
local isScanningWorkspace = false

local function isCursorOverHub(): boolean
	if not activeMainFrame or not activeMainFrame.Visible then return false end
	local mousePos = UserInputService:GetMouseLocation()
	local inset = GuiService:GetGuiInset()
	local topLeft = activeMainFrame.AbsolutePosition
	local size = activeMainFrame.AbsoluteSize
	local mx, my = mousePos.X, mousePos.Y - inset.Y
	return mx >= topLeft.X and mx <= (topLeft.X + size.X) and my >= topLeft.Y and my <= (topLeft.Y + size.Y)
end

local function getCharacterParts(): (Model?, Humanoid?, BasePart?)
	local char = LocalPlayer.Character
	if not char then return nil, nil, nil end
	local hum = char:FindFirstChildOfClass("Humanoid")
	local hrp = (char:FindFirstChild("HumanoidRootPart") or char.PrimaryPart or char:FindFirstChildWhichIsA("BasePart")) :: BasePart?
	return char, hum, hrp
end

local function getModelRoot(model: Model): BasePart?
	return (model:FindFirstChild("HumanoidRootPart")
		or model:FindFirstChild("Torso")
		or model:FindFirstChild("UpperTorso")
		or model:FindFirstChild("Head")
		or model.PrimaryPart
		or model:FindFirstChildWhichIsA("BasePart", true)) :: BasePart?
end

local function getCleanMonsterName(rawName: string): string
	local name = string.gsub(rawName, "%b[]", "")
	name = string.gsub(name, "%b()", "")
	name = string.gsub(name, "_%d+$", "")
	name = string.gsub(name, "%d+$", "")
	name = string.match(name, "^%s*(.-)%s*$") or rawName
	return name ~= "" and name or rawName
end

local NPC_KEYWORDS = {
	"npc", "merchant", "shop", "dummy", "quest", "preview", "customization",
	"trainer", "blacksmith", "guild", "vendor", "banker", "innkeeper",
	"warlord", "garrick", "ironhorn", "citizen", "villager"
}

local function registerPromptPos(obj: Instance)
	if obj:IsA("ProximityPrompt") or obj:IsA("ClickDetector") then
		local p = obj.Parent
		if p and p:IsA("BasePart") then
			table.insert(PromptLocations, p.Position)
		elseif p and p:IsA("Model") then
			table.insert(PromptLocations, p:GetPivot().Position)
		elseif p and p:IsA("Attachment") then
			table.insert(PromptLocations, p.WorldPosition)
		end
	end
end

local function hasCachedPromptNearby(pos: Vector3): boolean
	for i = 1, #PromptLocations do
		if (PromptLocations[i] - pos).Magnitude <= 8 then
			return true
		end
	end
	return false
end

local function isNPCModel(model: Model, hum: Humanoid, root: BasePart?): boolean
	if model == LocalPlayer.Character or Players:GetPlayerFromCharacter(model) then return false end
	if hum.MaxHealth <= 0 then return false end

	local lower = string.lower(model.Name)
	for _, kw in ipairs(NPC_KEYWORDS) do
		if string.find(lower, kw, 1, true) then
			return true
		end
	end

	local parent = model.Parent
	while parent and parent ~= workspace do
		local pLower = string.lower(parent.Name)
		if string.find(pLower, "npc") or string.find(pLower, "town") or string.find(pLower, "guild")
			or string.find(pLower, "shop") or string.find(pLower, "preview") or string.find(pLower, "village") then
			return true
		end
		parent = parent.Parent
	end

	if model:FindFirstChildWhichIsA("ProximityPrompt", true)
		or model:FindFirstChildWhichIsA("ClickDetector", true)
		or model:FindFirstChildWhichIsA("Dialog", true) then
		return true
	end

	if root and hasCachedPromptNearby(root.Position) then
		return true
	end

	return false
end

local function isHostileModel(model: Model, hum: Humanoid, root: BasePart?): boolean
	if model == LocalPlayer.Character or Players:GetPlayerFromCharacter(model) then return false end
	if hum.MaxHealth <= 0 or hum.MaxHealth == math.huge or hum.Health <= 0 then return false end
	if isNPCModel(model, hum, root) then return false end
	return true
end

local function tryClassifyModel(model: Model)
	local hum = model:FindFirstChildOfClass("Humanoid")
	if not hum then return end

	local root = getModelRoot(model)
	if not root then return end

	if isNPCModel(model, hum, root) then
		HostileCache[model] = nil
		NPCCache[model] = {
			Model = model,
			Humanoid = hum,
			Root = root,
			Name = model.Name,
		}
		return
	end

	if isHostileModel(model, hum, root) then
		NPCCache[model] = nil
		local lower = string.lower(model.Name)
		local isBoss = hum.MaxHealth >= 2500
			or string.find(lower, "boss") ~= nil
			or string.find(lower, "stag king") ~= nil
			or string.find(lower, "king") ~= nil
			or string.find(lower, "queen") ~= nil
			or string.find(lower, "dragon") ~= nil
			or string.find(lower, "overlord") ~= nil

		HostileCache[model] = {
			Model = model,
			Humanoid = hum,
			Root = root,
			CleanName = getCleanMonsterName(model.Name),
			IsBoss = isBoss,
		}
	end
end

local function scanWorkspaceChunked()
	if isScanningWorkspace then return end
	isScanningWorkspace = true
	task.spawn(function()
		local all = workspace:GetDescendants()
		for i = 1, #all do
			local obj = all[i]
			if obj:IsA("ProximityPrompt") or obj:IsA("ClickDetector") then
				registerPromptPos(obj)
			elseif obj:IsA("Model") then
				tryClassifyModel(obj)
			end
			if i % 1500 == 0 then
				task.wait()
			end
		end
		isScanningWorkspace = false
	end)
end

local function getUniqueNPCTypes(): { string }
	local seen: { [string]: boolean } = {}
	local list = { "ALL" }
	for _, data in pairs(NPCCache) do
		if data.Name ~= "" and not seen[data.Name] then
			seen[data.Name] = true
			table.insert(list, data.Name)
		end
	end
	table.sort(list, function(a, b)
		if a == "ALL" then return true end
		if b == "ALL" then return false end
		return a < b
	end)
	return list
end

local function initEntityCaches()
	scanWorkspaceChunked()

	table.insert(cacheConns, workspace.DescendantAdded:Connect(function(desc)
		if desc:IsA("ProximityPrompt") or desc:IsA("ClickDetector") then
			registerPromptPos(desc)
		elseif desc:IsA("Humanoid") and desc.Parent and desc.Parent:IsA("Model") then
			task.defer(function()
				tryClassifyModel(desc.Parent :: Model)
			end)
		elseif desc:IsA("BasePart") and desc.Parent and desc.Parent:IsA("Model") then
			task.defer(function()
				tryClassifyModel(desc.Parent :: Model)
			end)
		end
	end))

	table.insert(cacheConns, workspace.DescendantRemoving:Connect(function(desc)
		if desc:IsA("Model") then
			HostileCache[desc] = nil
			NPCCache[desc] = nil
		end
	end))
end

local function stopEntityCaches()
	for _, c in ipairs(cacheConns) do
		c:Disconnect()
	end
	table.clear(cacheConns)
	table.clear(HostileCache)
	table.clear(NPCCache)
	table.clear(PromptLocations)
end

-- ============================================================================
-- 3. MOVEMENT & INF DASH MODULE
-- ============================================================================
local MovementModule = {}
local moveConn: RBXScriptConnection? = nil
local dashInputConn: RBXScriptConnection? = nil
local fallHookInstalled = false

local function installNoFallHook()
	if fallHookInstalled then return end
	if hookmetamethod and getnamecallmethod and checkcaller then
		fallHookInstalled = true
		local oldNamecall
		oldNamecall = hookmetamethod(game, "__namecall", function(self, ...)
			local method = getnamecallmethod()
			if Config.State.NoFallDamage and not checkcaller() and (method == "FireServer" or method == "InvokeServer") then
				local nameLower = string.lower(self.Name)
				if string.find(nameLower, "fall") or string.find(nameLower, "land") or string.find(nameLower, "impact") then
					return nil
				end
			end
			return oldNamecall(self, ...)
		end)
	end
end

local function executeInfDash()
	if not Config.State.InfDash then return end
	local _, hum, hrp = getCharacterParts()
	if not hum or hum.Health <= 0 or not hrp then return end

	local moveDir = hum.MoveDirection
	if moveDir.Magnitude < 0.1 then
		local cam = workspace.CurrentCamera
		if cam then
			local look = cam.CFrame.LookVector
			moveDir = Vector3.new(look.X, 0, look.Z)
		else
			local look = hrp.CFrame.LookVector
			moveDir = Vector3.new(look.X, 0, look.Z)
		end
	end

	if moveDir.Magnitude > 0.01 then
		moveDir = moveDir.Unit
	else
		return
	end

	hrp.CFrame = CFrame.lookAt(hrp.Position, hrp.Position + moveDir)

	local oldForce = hrp:FindFirstChild("EldForge_DashForce")
	if oldForce then oldForce:Destroy() end

	local attachment = hrp:FindFirstChildOfClass("Attachment") or Instance.new("Attachment", hrp)
	local lv = Instance.new("LinearVelocity")
	lv.Name = "EldForge_DashForce"
	lv.Attachment0 = attachment
	lv.MaxForce = 100000
	lv.VelocityConstraintMode = Enum.VelocityConstraintMode.Plane
	lv.PrimaryTangentAxis = Vector3.new(1, 0, 0)
	lv.SecondaryTangentAxis = Vector3.new(0, 0, 1)
	lv.PlaneVelocity = Vector2.new(moveDir.X * Config.State.DashPower, moveDir.Z * Config.State.DashPower)
	lv.Parent = hrp

	task.delay(0.14, function()
		if lv and lv.Parent then lv:Destroy() end
		if hrp and hrp.Parent then
			local curVel = hrp.AssemblyLinearVelocity
			hrp.AssemblyLinearVelocity = Vector3.new(moveDir.X * 16, curVel.Y, moveDir.Z * 16)
		end
	end)
end

function MovementModule.SavePosition()
	local _, _, hrp = getCharacterParts()
	if hrp then Config.State.SavedCFrame = hrp.CFrame end
end

function MovementModule.ReturnPosition()
	local char = LocalPlayer.Character
	if char and Config.State.SavedCFrame then char:PivotTo(Config.State.SavedCFrame) end
end

function MovementModule.TeleportToCFrame(targetCFrame: CFrame)
	local char = LocalPlayer.Character
	if char then char:PivotTo(targetCFrame + Vector3.new(0, 3, 0)) end
end

function MovementModule.GetDiscoveredLocations(): { [string]: CFrame }
	local locations = {}
	for _, folderName in ipairs({ "Waypoints", "Spawns", "Areas", "Zones", "NPCs", "Quests" }) do
		local folder = workspace:FindFirstChild(folderName)
		if folder then
			for _, obj in ipairs(folder:GetChildren()) do
				if obj:IsA("BasePart") then
					locations[obj.Name] = obj.CFrame
				elseif obj:IsA("Model") then
					locations[obj.Name] = obj:GetPivot()
				end
			end
		end
	end
	return locations
end

function MovementModule.SyncState()
	if Config.State.InfDash then
		if not dashInputConn then
			dashInputConn = UserInputService.InputBegan:Connect(function(input, gameProcessed)
				if gameProcessed or not Config.State.InfDash then return end
				local targetKey = (Enum.KeyCode :: any)[Config.State.DashKey]
				if targetKey and input.KeyCode == targetKey then
					executeInfDash()
				end
			end)
		end
	else
		if dashInputConn then
			dashInputConn:Disconnect()
			dashInputConn = nil
		end
	end

	local anyLoopActive = Config.State.WalkSpeedEnabled or Config.State.JumpPowerEnabled or Config.State.NoFallDamage
	if not anyLoopActive then
		if moveConn then
			moveConn:Disconnect()
			moveConn = nil
		end
		local _, hum = getCharacterParts()
		if hum then
			hum.WalkSpeed = 16
			hum.JumpPower = 50
		end
		return
	end

	if Config.State.NoFallDamage then installNoFallHook() end
	if moveConn then return end

	moveConn = RunService.Heartbeat:Connect(function()
		local _, hum, hrp = getCharacterParts()
		if not hum or hum.Health <= 0 then return end

		if Config.State.WalkSpeedEnabled then hum.WalkSpeed = Config.State.WalkSpeed end
		if Config.State.JumpPowerEnabled then
			hum.UseJumpPower = true
			hum.JumpPower = Config.State.JumpPower
		end
		if Config.State.NoFallDamage and hrp then
			local vel = hrp.AssemblyLinearVelocity
			if vel.Y < -45 then
				hrp.AssemblyLinearVelocity = Vector3.new(vel.X, -20, vel.Z)
			end
			if hum:GetState() == Enum.HumanoidStateType.Freefall and vel.Y < -30 then
				hum:ChangeState(Enum.HumanoidStateType.Running)
			end
		end
	end)
end

-- ============================================================================
-- 4. X-RAY FULL-MAP ESP MODULE (BỎ QUA MỌI VẬT CẢN - ĐỦ TOÀN BỘ PLAYER)
-- ============================================================================
local ESPModule = {}
local espFolder = Instance.new("Folder")
espFolder.Name = "EldForge_ESP_Container"
local espThread: thread? = nil
local activeMarkers: { [Instance]: { Highlight: Highlight?, Billboard: BillboardGui, Label: TextLabel } } = {}

local function removeMarker(target: Instance)
	local m = activeMarkers[target]
	if m then
		if m.Highlight then m.Highlight:Destroy() end
		m.Billboard:Destroy()
		activeMarkers[target] = nil
	end
end

local function clearAllMarkers()
	for t in pairs(activeMarkers) do
		removeMarker(t)
	end
end

local function updateOrCreateMarker(target: Instance, labelText: string, color: Color3, dist: number?, hpText: string?, useHighlight: boolean)
	local adornee: BasePart? = nil
	if target:IsA("BasePart") then
		adornee = target
	elseif target:IsA("Model") then
		adornee = getModelRoot(target)
	end
	if not adornee or not adornee.Parent then
		removeMarker(target)
		return
	end

	local marker = activeMarkers[target]
	if not marker then
		local highlight: Highlight? = nil
		if useHighlight then
			local hl = Instance.new("Highlight")
			hl.Adornee = target
			hl.OutlineColor = Color3.new(1, 1, 1)
			hl.FillColor = color
			hl.FillTransparency = 0.55
			hl.OutlineTransparency = 0
			hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
			hl.Parent = espFolder
			highlight = hl
		end

		local billboard = Instance.new("BillboardGui")
		billboard.Name = "XRayESP_Billboard"
		billboard.Adornee = adornee
		billboard.Size = UDim2.new(0, 190, 0, 46)
		billboard.StudsOffset = Vector3.new(0, 4.0, 0)
		billboard.AlwaysOnTop = true
		billboard.MaxDistance = math.huge
		billboard.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
		billboard.Parent = espFolder

		local textLabel = Instance.new("TextLabel")
		textLabel.Size = UDim2.fromScale(1, 1)
		textLabel.BackgroundTransparency = 1
		textLabel.TextColor3 = color
		textLabel.TextStrokeColor3 = Color3.new(0, 0, 0)
		textLabel.TextStrokeTransparency = 0
		textLabel.Font = Enum.Font.GothamBold
		textLabel.TextSize = 13
		textLabel.ZIndex = 10
		textLabel.Parent = billboard

		marker = { Highlight = highlight, Billboard = billboard, Label = textLabel }
		activeMarkers[target] = marker
	end

	if marker.Billboard.Adornee ~= adornee then
		marker.Billboard.Adornee = adornee
	end
	if marker.Highlight then
		marker.Highlight.FillColor = color
		marker.Highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
	end
	marker.Billboard.AlwaysOnTop = true
	marker.Billboard.MaxDistance = math.huge
	marker.Label.TextColor3 = color

	local info = labelText
	if hpText then info ..= "\n" .. hpText end
	if dist then info ..= string.format(" [%.0fm]", dist) end
	marker.Label.Text = info
end

function ESPModule.SyncState()
	local anyESP = Config.State.PlayerESP or Config.State.NPCESP or Config.State.BossESP
	if not anyESP then
		if espThread then
			task.cancel(espThread)
			espThread = nil
		end
		clearAllMarkers()
		return
	end

	if espThread then return end
	local coreGui = gethui and gethui() or LocalPlayer:WaitForChild("PlayerGui")
	espFolder.Parent = coreGui

	espThread = task.spawn(function()
		local lastFullRescan = 0
		while true do
			if os.clock() - lastFullRescan > 2.5 then
				lastFullRescan = os.clock()
				scanWorkspaceChunked()
			end

			local _, _, myHRP = getCharacterParts()
			local seen: { [Instance]: boolean } = {}
			local npcFilterLower = string.lower(string.match(Config.State.NPCFilter, "^%s*(.-)%s*$") or "all")

			if Config.State.PlayerESP then
				for _, plr in ipairs(Players:GetPlayers()) do
					if plr ~= LocalPlayer then
						local pChar = plr.Character
						local pRoot = pChar and getModelRoot(pChar) or nil
						if pChar and pRoot then
							seen[pChar] = true
							local hum = pChar:FindFirstChildOfClass("Humanoid")
							local dist = (Config.State.DistanceESP and myHRP) and (myHRP.Position - pRoot.Position).Magnitude or nil
							local hp = (Config.State.HealthESP and hum) and string.format("HP: %.0f/%.0f", hum.Health, hum.MaxHealth) or nil
							updateOrCreateMarker(pChar, plr.Name, Color3.fromRGB(80, 180, 255), dist, hp, true)
						end
					end
				end
			end

			if Config.State.NPCESP then
				for model, data in pairs(NPCCache) do
					if model.Parent and data.Root.Parent then
						local matchFilter = (npcFilterLower == "" or npcFilterLower == "all")
							or string.find(string.lower(model.Name), npcFilterLower, 1, true) ~= nil
						if matchFilter then
							seen[model] = true
							local dist = (Config.State.DistanceESP and myHRP) and (myHRP.Position - data.Root.Position).Magnitude or nil
							local hp = Config.State.HealthESP and string.format("HP: %.0f/%.0f", data.Humanoid.Health, data.Humanoid.MaxHealth) or nil
							updateOrCreateMarker(model, "[NPC] " .. data.Name, Color3.fromRGB(110, 235, 160), dist, hp, npcFilterLower ~= "all" and npcFilterLower ~= "")
						end
					end
				end
			end

			if Config.State.BossESP then
				for model, data in pairs(HostileCache) do
					if model.Parent and data.Humanoid.Health > 0 and data.Root.Parent and data.IsBoss then
						seen[model] = true
						local dist = (Config.State.DistanceESP and myHRP) and (myHRP.Position - data.Root.Position).Magnitude or nil
						local hp = Config.State.HealthESP and string.format("HP: %.0f/%.0f", data.Humanoid.Health, data.Humanoid.MaxHealth) or nil
						updateOrCreateMarker(model, "[BOSS] " .. data.CleanName, Color3.fromRGB(255, 60, 60), dist, hp, true)
					end
				end
			end

			for target in pairs(activeMarkers) do
				if not seen[target] then
					removeMarker(target)
				end
			end
			task.wait(0.45)
		end
	end)
end

function ESPModule.Stop()
	if espThread then
		task.cancel(espThread)
		espThread = nil
	end
	clearAllMarkers()
	espFolder:Destroy()
end

-- ============================================================================
-- 5. AUTO FARM, FAST ATTACK & AUTO BLOCK MODULE
-- ============================================================================
local FarmCombatModule = {}
local fcConn: RBXScriptConnection? = nil
local trackedHumanoids: { [Humanoid]: number } = {}
local hookedEntities: { [Model]: boolean } = {}
local hookedSelfAnimators: { [Animator]: boolean } = {}
local lastBlockTime = 0
local isHoldingBlock = false
local lastSelfHp: number? = nil

local IGNORE_ANIM_KEYWORDS = {
	"idle", "walk", "run", "jump", "fall", "freefall", "climb", "swim", "sit", "land", "strafe", "sprint", "breath"
}

local function isMovementAnimation(track: AnimationTrack): boolean
	local prio = track.Priority
	if prio == Enum.AnimationPriority.Action
		or prio == Enum.AnimationPriority.Action2
		or prio == Enum.AnimationPriority.Action3
		or prio == Enum.AnimationPriority.Action4 then
		return false
	end

	local nameLower = string.lower(track.Name)
	local animObjName = track.Animation and string.lower(track.Animation.Name) or ""
	for _, kw in ipairs(IGNORE_ANIM_KEYWORDS) do
		if string.find(nameLower, kw, 1, true) or string.find(animObjName, kw, 1, true) then
			return true
		end
	end
	return false
end

local function bindSelfFastAttack(hum: Humanoid)
	local animator = hum:FindFirstChildOfClass("Animator")
	if not animator or hookedSelfAnimators[animator] then return end
	hookedSelfAnimators[animator] = true

	animator.AnimationPlayed:Connect(function(track: AnimationTrack)
		if not Config.State.FastAttack then return end
		if not isMovementAnimation(track) then
			task.defer(function()
				pcall(function()
					track:AdjustSpeed(Config.State.AttackSpeedMult)
				end)
			end)
		end
	end)
end

local function executeBlockWindow(forceTest: boolean?)
	if not forceTest and not Config.State.AutoBlock then return end
	if not forceTest and (isHoldingBlock or (os.clock() - lastBlockTime < 0.20)) then return end
	isHoldingBlock = true
	lastBlockTime = os.clock()

	local char = LocalPlayer.Character
	if char and not char:FindFirstChildOfClass("Tool") and not isCursorOverHub() then
		VirtualInputManager:SendKeyEvent(true, Enum.KeyCode.E, false, game)
		task.delay(0.02, function()
			VirtualInputManager:SendKeyEvent(false, Enum.KeyCode.E, false, game)
		end)
	end

	local mode = Config.State.BlockMode
	local cam = workspace.CurrentCamera
	local cx = cam and (cam.ViewportSize.X * 0.5) or 500
	local cy = cam and (cam.ViewportSize.Y * 0.5) or 300

	if mode == "F" or mode == "BOTH" then
		VirtualInputManager:SendKeyEvent(true, Enum.KeyCode.F, false, game)
	end
	if mode == "C" then
		VirtualInputManager:SendKeyEvent(true, Enum.KeyCode.C, false, game)
	end
	if mode == "RMB" or mode == "BOTH" then
		VirtualInputManager:SendMouseButtonEvent(cx, cy, 1, true, game, 1)
	end

	local holdSec = math.clamp(Config.State.ParryWindow, 0.08, 0.15)
	task.delay(holdSec, function()
		if mode == "F" or mode == "BOTH" then
			VirtualInputManager:SendKeyEvent(false, Enum.KeyCode.F, false, game)
		end
		if mode == "C" then
			VirtualInputManager:SendKeyEvent(false, Enum.KeyCode.C, false, game)
		end
		if mode == "RMB" or mode == "BOTH" then
			VirtualInputManager:SendMouseButtonEvent(cx, cy, 1, false, game, 1)
		end
		isHoldingBlock = false
	end)
end

local function scheduleAutoBlock(targetModel: Model, fromAttackSignal: boolean?)
	if not Config.State.AutoBlock then return end
	local _, myHum, myHRP = getCharacterParts()
	local targetRoot = getModelRoot(targetModel)
	if not myHum or myHum.Health <= 0 or not myHRP or not targetRoot then return end

	local toPlayer = myHRP.Position - targetRoot.Position
	local dist = toPlayer.Magnitude
	if dist > Config.State.ParryRange then return end

	local dirToPlayer = dist > 0.01 and toPlayer.Unit or Vector3.zero
	local facingDot = targetRoot.CFrame.LookVector:Dot(dirToPlayer)
	if not fromAttackSignal and facingDot < 0.25 then return end

	local closingSpeed = math.max(targetRoot.AssemblyLinearVelocity.Magnitude, 24)
	local travelTime = fromAttackSignal and math.clamp(dist / closingSpeed, 0, 0.14) or 0.03
	local waitBeforeBlock = math.max(0, travelTime - Config.State.ParryLeadTime)

	if waitBeforeBlock <= 0.01 then
		executeBlockWindow(false)
	else
		task.delay(waitBeforeBlock, function()
			local _, curHum, curHRP = getCharacterParts()
			if curHum and curHum.Health > 0 and curHRP and targetRoot.Parent then
				if (curHRP.Position - targetRoot.Position).Magnitude <= Config.State.ParryRange + 4 then
					executeBlockWindow(false)
				end
			end
		end)
	end
end

local function bindBlockSensors(model: Model, hum: Humanoid)
	if hookedEntities[model] then return end
	hookedEntities[model] = true

	local animator = hum:FindFirstChildOfClass("Animator")
	if animator then
		animator.AnimationPlayed:Connect(function(track: AnimationTrack)
			if not isMovementAnimation(track) then
				scheduleAutoBlock(model, true)
			end
		end)
	end
	hum.AnimationPlayed:Connect(function(track: AnimationTrack)
		if not isMovementAnimation(track) then
			scheduleAutoBlock(model, true)
		end
	end)
	model.DescendantAdded:Connect(function(desc)
		if not Config.State.AutoBlock then return end
		if desc:IsA("Highlight") or desc:IsA("Sound") or desc:IsA("Beam") or desc:IsA("Trail") or desc:IsA("ParticleEmitter") then
			scheduleAutoBlock(model, true)
		end
	end)
end

local function attachDamagePopup(model: Model, hum: Humanoid, root: BasePart)
	if trackedHumanoids[hum] then return end
	trackedHumanoids[hum] = hum.Health
	hum.HealthChanged:Connect(function(newHp)
		local oldHp = trackedHumanoids[hum] or newHp
		local diff = oldHp - newHp
		trackedHumanoids[hum] = newHp

		if diff > 0 and model.Parent and Config.State.DamageInfo then
			local bb = Instance.new("BillboardGui")
			bb.Adornee = root
			bb.Size = UDim2.new(0, 100, 0, 30)
			bb.StudsOffset = Vector3.new(math.random(-2, 2), 2, 0)
			bb.AlwaysOnTop = true
			bb.Parent = LocalPlayer:FindFirstChild("PlayerGui")

			local lbl = Instance.new("TextLabel")
			lbl.Size = UDim2.fromScale(1, 1)
			lbl.BackgroundTransparency = 1
			lbl.Text = string.format("-%.0f", diff)
			lbl.TextColor3 = Color3.fromRGB(255, 85, 85)
			lbl.TextStrokeTransparency = 0.2
			lbl.Font = Enum.Font.GothamBlack
			lbl.TextSize = 16
			lbl.Parent = bb

			task.delay(0.75, function()
				bb:Destroy()
			end)
		end
	end)
end

local function performAttack(char: Model)
	if isCursorOverHub() then return end

	local equippedTool = char:FindFirstChildOfClass("Tool")
	if equippedTool then
		equippedTool:Activate()
	end

	local cam = workspace.CurrentCamera
	local cx = cam and (cam.ViewportSize.X * 0.5) or 500
	local cy = cam and (cam.ViewportSize.Y * 0.5) or 300
	VirtualInputManager:SendMouseButtonEvent(cx, cy, 0, true, game, 1)
	task.delay(0.03, function()
		VirtualInputManager:SendMouseButtonEvent(cx, cy, 0, false, game, 1)
	end)
end

local function flyStepTowards(hrp: BasePart, hum: Humanoid, goalPos: Vector3, lookAtPos: Vector3, dt: number): number
	local toGoal = goalPos - hrp.Position
	local dist = toGoal.Magnitude
	hrp.AssemblyLinearVelocity = Vector3.zero
	hum.PlatformStand = false

	if dist > 1.5 then
		local step = math.min(dist, Config.State.FlySpeed * dt)
		local nextPos = hrp.Position + (toGoal.Unit * step)
		hrp.CFrame = CFrame.lookAt(nextPos, lookAtPos)
	else
		hrp.CFrame = CFrame.lookAt(goalPos, lookAtPos)
	end
	return dist
end

local function findNearestHostileFromCache(myPos: Vector3): HostileEntry?
	local bestEntry: HostileEntry? = nil
	local bestDist = math.huge

	for model, data in pairs(HostileCache) do
		if model.Parent and data.Humanoid.Health > 0 and data.Root.Parent then
			if isNPCModel(model, data.Humanoid, data.Root) then
				HostileCache[model] = nil
				continue
			end

			local d = (myPos - data.Root.Position).Magnitude
			if d < bestDist then
				bestDist = d
				bestEntry = data
			end
		end
	end

	return bestEntry
end

function FarmCombatModule.SyncState()
	local anyActive = Config.State.AutoFarm
		or Config.State.AutoBlock
		or Config.State.FastAttack
		or Config.State.DamageInfo
		or Config.State.TargetLock
		or Config.State.AutoAttack

	if not anyActive then
		if fcConn then
			fcConn:Disconnect()
			fcConn = nil
		end
		lastSelfHp = nil
		return
	end

	if fcConn then return end
	local lastAttack = 0
	local lastSensorCheck = 0
	local lastEquipCheck = 0
	local currentTarget: HostileEntry? = nil

	fcConn = RunService.Heartbeat:Connect(function(dt)
		local char, hum, hrp = getCharacterParts()
		if not char or not hrp or not hum or hum.Health <= 0 then return end

		if Config.State.AutoBlock then
			if lastSelfHp and hum.Health < lastSelfHp then
				executeBlockWindow(false)
			end
			lastSelfHp = hum.Health
		end

		if Config.State.FastAttack then
			bindSelfFastAttack(hum)
		end

		if (Config.State.AutoBlock or Config.State.DamageInfo) and (os.clock() - lastSensorCheck > 0.35) then
			lastSensorCheck = os.clock()
			for model, data in pairs(HostileCache) do
				if model.Parent and data.Humanoid.Health > 0 and data.Root.Parent then
					local d = (hrp.Position - data.Root.Position).Magnitude
					if Config.State.AutoBlock and d <= Config.State.ParryRange then
						bindBlockSensors(model, data.Humanoid)
						scheduleAutoBlock(model, false)
					end
					if Config.State.DamageInfo and d <= 60 then
						attachDamagePopup(model, data.Humanoid, data.Root)
					end
				end
			end

			if Config.State.AutoBlock then
				for _, plr in ipairs(Players:GetPlayers()) do
					if plr ~= LocalPlayer and plr.Character then
						local pHum = plr.Character:FindFirstChildOfClass("Humanoid")
						local pRoot = getModelRoot(plr.Character)
						if pHum and pHum.Health > 0 and pRoot and (hrp.Position - pRoot.Position).Magnitude <= Config.State.ParryRange then
							bindBlockSensors(plr.Character, pHum)
							scheduleAutoBlock(plr.Character, false)
						end
					end
				end
			end
		end

		if Config.State.AutoFarm or Config.State.TargetLock or Config.State.AutoAttack then
			if currentTarget and (not currentTarget.Model.Parent or currentTarget.Humanoid.Health <= 0 or isNPCModel(currentTarget.Model, currentTarget.Humanoid, currentTarget.Root)) then
				currentTarget = nil
			end

			if not currentTarget then
				currentTarget = findNearestHostileFromCache(hrp.Position)
			end
		else
			currentTarget = nil
		end

		if currentTarget and Config.State.AutoFarm then
			local targetHRP = currentTarget.Root
			local goalPos = (targetHRP.CFrame * CFrame.new(0, Config.State.FarmHeightOffset, Config.State.FarmDistance)).Position
			local lookTarget = Vector3.new(targetHRP.Position.X, hrp.Position.Y, targetHRP.Position.Z)
			flyStepTowards(hrp, hum, goalPos, lookTarget, dt)
		end

		if Config.State.TargetLock and currentTarget and workspace.CurrentCamera then
			local lockHRP = currentTarget.Root
			if (hrp.Position - lockHRP.Position).Magnitude <= 100 then
				workspace.CurrentCamera.CFrame = CFrame.lookAt(workspace.CurrentCamera.CFrame.Position, lockHRP.Position)
			end
		end

		local shouldAttack = Config.State.AutoAttack or Config.State.AutoFarm
		if shouldAttack then
			if os.clock() - lastEquipCheck > 0.8 and not char:FindFirstChildOfClass("Tool") and not isCursorOverHub() then
				lastEquipCheck = os.clock()
				VirtualInputManager:SendKeyEvent(true, Enum.KeyCode.E, false, game)
				task.delay(0.03, function()
					VirtualInputManager:SendKeyEvent(false, Enum.KeyCode.E, false, game)
				end)
			end

			local delayTime = Config.State.FastAttack and math.max(Config.State.AttackDelay, 0.14) or Config.State.AttackDelay
			if os.clock() - lastAttack >= delayTime then
				lastAttack = os.clock()
				performAttack(char)
			end
		end
	end)
end

function FarmCombatModule.Stop()
	if fcConn then
		fcConn:Disconnect()
		fcConn = nil
	end
	isHoldingBlock = false
	lastSelfHp = nil
end

-- ============================================================================
-- 6. PLAYER STATS MODULE
-- ============================================================================
local PlayerStatsModule = {}

local function findStatValue(names: { string }): string
	local searchRoots = {
		LocalPlayer:FindFirstChild("leaderstats"),
		LocalPlayer:FindFirstChild("Data"),
		LocalPlayer:FindFirstChild("Stats"),
		LocalPlayer:FindFirstChild("PlayerData"),
		LocalPlayer.Character,
	}

	for _, root in ipairs(searchRoots) do
		if root then
			for _, desc in ipairs(root:GetDescendants()) do
				if desc:IsA("ValueBase") then
					local lower = string.lower(desc.Name)
					for _, targetName in ipairs(names) do
						if lower == targetName then
							return tostring((desc :: any).Value)
						end
					end
				end
			end
		end
	end
	return "N/A"
end

function PlayerStatsModule.GetSummary(): { [string]: string }
	local char, hum = getCharacterParts()

	local hpStr = hum and string.format("%.0f / %.0f", hum.Health, hum.MaxHealth) or "0 / 0"
	local manaStr = findStatValue({ "mana", "mp", "energy", "stamina" })
	local levelStr = findStatValue({ "level", "lvl" })
	local expStr = findStatValue({ "exp", "xp", "experience" })
	local classStr = findStatValue({ "class", "job", "role" })
	local raceStr = findStatValue({ "race", "species", "clan" })

	local equippedList = {}
	if char then
		for _, item in ipairs(char:GetChildren()) do
			if item:IsA("Tool") then
				table.insert(equippedList, "[Đang cầm] " .. item.Name)
			end
		end
	end
	local backpack = LocalPlayer:FindFirstChildOfClass("Backpack")
	if backpack then
		for _, item in ipairs(backpack:GetChildren()) do
			if item:IsA("Tool") then
				table.insert(equippedList, item.Name)
			end
		end
	end

	return {
		Level = levelStr,
		EXP = expStr,
		HP = hpStr,
		Mana = manaStr,
		Class = classStr,
		Race = raceStr,
		Equipment = #equippedList > 0 and table.concat(equippedList, ", ") or "Trống",
	}
end

-- ============================================================================
-- 7. UI BUILDER MODULE
-- ============================================================================
local UIBuilder = {}
local THEME = {
	Bg = Color3.fromRGB(20, 22, 28),
	Sidebar = Color3.fromRGB(26, 29, 37),
	Card = Color3.fromRGB(32, 36, 46),
	Accent = Color3.fromRGB(88, 130, 250),
	Danger = Color3.fromRGB(220, 65, 65),
	Text = Color3.fromRGB(235, 240, 248),
	SubText = Color3.fromRGB(150, 160, 180),
}

local function syncAllModules()
	MovementModule.SyncState()
	ESPModule.SyncState()
	FarmCombatModule.SyncState()
end

function UIBuilder.Build(onPanicClose: () -> ())
	local parentGui = gethui and gethui() or LocalPlayer:WaitForChild("PlayerGui")
	local existing = parentGui:FindFirstChild("EldForgeUniversalGUI")
	if existing then existing:Destroy() end

	local screenGui = Instance.new("ScreenGui")
	screenGui.Name = "EldForgeUniversalGUI"
	screenGui.ResetOnSpawn = false
	screenGui.Parent = parentGui
	hubScreenGui = screenGui

	local main = Instance.new("Frame")
	main.Name = "MainFrame"
	main.Size = UDim2.new(0, 560, 0, 390)
	main.Position = UDim2.new(0.5, -280, 0.5, -195)
	main.BackgroundColor3 = THEME.Bg
	main.BorderSizePixel = 0
	main.Parent = screenGui
	Instance.new("UICorner", main).CornerRadius = UDim.new(0, 10)
	activeMainFrame = main

	local topbar = Instance.new("Frame")
	topbar.Size = UDim2.new(1, 0, 0, 38)
	topbar.BackgroundColor3 = THEME.Sidebar
	topbar.BorderSizePixel = 0
	topbar.Parent = main
	Instance.new("UICorner", topbar).CornerRadius = UDim.new(0, 10)

	local title = Instance.new("TextLabel")
	title.Size = UDim2.new(1, -140, 1, 0)
	title.Position = UDim2.new(0, 14, 0, 0)
	title.BackgroundTransparency = 1
	title.Text = "ELD FORGE - MIMIMAP HUB"
	title.TextColor3 = THEME.Text
	title.Font = Enum.Font.GothamBold
	title.TextSize = 14
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.Parent = topbar

	local minBtn = Instance.new("TextButton")
	minBtn.Size = UDim2.new(0, 28, 0, 24)
	minBtn.Position = UDim2.new(1, -110, 0.5, -12)
	minBtn.BackgroundColor3 = THEME.Card
	minBtn.Text = "—"
	minBtn.TextColor3 = THEME.Text
	minBtn.Font = Enum.Font.GothamBold
	minBtn.TextSize = 12
	minBtn.Parent = topbar
	Instance.new("UICorner", minBtn).CornerRadius = UDim.new(0, 6)

	local panicBtn = Instance.new("TextButton")
	panicBtn.Size = UDim2.new(0, 68, 0, 24)
	panicBtn.Position = UDim2.new(1, -76, 0.5, -12)
	panicBtn.BackgroundColor3 = THEME.Danger
	panicBtn.Text = "PANIC"
	panicBtn.TextColor3 = Color3.new(1, 1, 1)
	panicBtn.Font = Enum.Font.GothamBlack
	panicBtn.TextSize = 11
	panicBtn.Parent = topbar
	Instance.new("UICorner", panicBtn).CornerRadius = UDim.new(0, 6)

	panicBtn.MouseButton1Click:Connect(function()
		activeMainFrame = nil
		hubScreenGui = nil
		onPanicClose()
		screenGui:Destroy()
	end)

	local dragging, dragStart, startPos = false, nil, nil
	topbar.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			dragging = true
			dragStart = input.Position
			startPos = main.Position
		end
	end)
	UserInputService.InputChanged:Connect(function(input)
		if dragging and input.UserInputType == Enum.UserInputType.MouseMovement then
			local delta = input.Position - dragStart
			main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X, startPos.Y.Scale, startPos.Y.Offset + delta.Y)
		end
	end)
	UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			dragging = false
		end
	end)

	local body = Instance.new("Frame")
	body.Size = UDim2.new(1, 0, 1, -38)
	body.Position = UDim2.new(0, 0, 0, 38)
	body.BackgroundTransparency = 1
	body.Parent = main

	local minimized = false
	minBtn.MouseButton1Click:Connect(function()
		minimized = not minimized
		body.Visible = not minimized
		main.Size = minimized and UDim2.new(0, 560, 0, 38) or UDim2.new(0, 560, 0, 390)
	end)

	local sidebar = Instance.new("Frame")
	sidebar.Size = UDim2.new(0, 130, 1, 0)
	sidebar.BackgroundColor3 = THEME.Sidebar
	sidebar.BorderSizePixel = 0
	sidebar.Parent = body

	local sideLayout = Instance.new("UIListLayout")
	sideLayout.Padding = UDim.new(0, 6)
	sideLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	sideLayout.Parent = sidebar

	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 10)
	pad.Parent = sidebar

	local contentHolder = Instance.new("Frame")
	contentHolder.Size = UDim2.new(1, -142, 1, -12)
	contentHolder.Position = UDim2.new(0, 136, 0, 6)
	contentHolder.BackgroundTransparency = 1
	contentHolder.Parent = body

	local pages: { [string]: ScrollingFrame } = {}
	local tabButtons: { [string]: TextButton } = {}

	local function createPage(name: string): ScrollingFrame
		local page = Instance.new("ScrollingFrame")
		page.Name = name
		page.Size = UDim2.fromScale(1, 1)
		page.BackgroundTransparency = 1
		page.BorderSizePixel = 0
		page.ScrollBarThickness = 4
		page.AutomaticCanvasSize = Enum.AutomaticSize.Y
		page.CanvasSize = UDim2.new(0, 0, 0, 0)
		page.Visible = false
		page.Parent = contentHolder

		local layout = Instance.new("UIListLayout")
		layout.Padding = UDim.new(0, 8)
		layout.Parent = page

		pages[name] = page

		local btn = Instance.new("TextButton")
		btn.Size = UDim2.new(0, 114, 0, 32)
		btn.BackgroundColor3 = THEME.Card
		btn.Text = name
		btn.TextColor3 = THEME.SubText
		btn.Font = Enum.Font.GothamSemibold
		btn.TextSize = 12
		btn.Parent = sidebar
		Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 6)
		tabButtons[name] = btn

		btn.MouseButton1Click:Connect(function()
			for pName, pFrame in pairs(pages) do
				pFrame.Visible = (pName == name)
				tabButtons[pName].TextColor3 = (pName == name) and THEME.Text or THEME.SubText
				tabButtons[pName].BackgroundColor3 = (pName == name) and THEME.Accent or THEME.Card
			end
		end)

		return page
	end

	local function addToggle(page: ScrollingFrame, label: string, configKey: string, onChanged: ((boolean) -> ())?)
		local row = Instance.new("Frame")
		row.Size = UDim2.new(1, -8, 0, 36)
		row.BackgroundColor3 = THEME.Card
		row.Parent = page
		Instance.new("UICorner", row).CornerRadius = UDim.new(0, 6)

		local lbl = Instance.new("TextLabel")
		lbl.Size = UDim2.new(1, -70, 1, 0)
		lbl.Position = UDim2.new(0, 12, 0, 0)
		lbl.BackgroundTransparency = 1
		lbl.Text = label
		lbl.TextColor3 = THEME.Text
		lbl.Font = Enum.Font.Gotham
		lbl.TextSize = 13
		lbl.TextXAlignment = Enum.TextXAlignment.Left
		lbl.Parent = row

		local toggleBtn = Instance.new("TextButton")
		toggleBtn.Size = UDim2.new(0, 48, 0, 22)
		toggleBtn.Position = UDim2.new(1, -58, 0.5, -11)
		toggleBtn.Font = Enum.Font.GothamBold
		toggleBtn.TextSize = 11
		toggleBtn.TextColor3 = Color3.new(1, 1, 1)
		toggleBtn.Parent = row
		Instance.new("UICorner", toggleBtn).CornerRadius = UDim.new(0, 6)

		local function refresh()
			local active = Config.State[configKey] == true
			toggleBtn.Text = active and "ON" or "OFF"
			toggleBtn.BackgroundColor3 = active and THEME.Accent or Color3.fromRGB(60, 65, 80)
		end

		toggleBtn.MouseButton1Click:Connect(function()
			local newState = not Config.State[configKey]
			Config.State[configKey] = newState
			refresh()
			syncAllModules()
			if onChanged then onChanged(newState) end
		end)

		refresh()
	end

	local function addCycleButton(page: ScrollingFrame, label: string, configKey: string, optionsOrGetter: { string } | () -> { string })
		local row = Instance.new("Frame")
		row.Size = UDim2.new(1, -8, 0, 36)
		row.BackgroundColor3 = THEME.Card
		row.Parent = page
		Instance.new("UICorner", row).CornerRadius = UDim.new(0, 6)

		local lbl = Instance.new("TextLabel")
		lbl.Size = UDim2.new(1, -135, 1, 0)
		lbl.Position = UDim2.new(0, 12, 0, 0)
		lbl.BackgroundTransparency = 1
		lbl.Text = label
		lbl.TextColor3 = THEME.Text
		lbl.Font = Enum.Font.Gotham
		lbl.TextSize = 13
		lbl.TextXAlignment = Enum.TextXAlignment.Left
		lbl.Parent = row

		local modeBtn = Instance.new("TextButton")
		modeBtn.Size = UDim2.new(0, 115, 0, 24)
		modeBtn.Position = UDim2.new(1, -125, 0.5, -12)
		modeBtn.BackgroundColor3 = THEME.Accent
		modeBtn.Font = Enum.Font.GothamBold
		modeBtn.TextSize = 11
		modeBtn.TextColor3 = Color3.new(1, 1, 1)
		modeBtn.TextTruncate = Enum.TextTruncate.AtEnd
		modeBtn.Parent = row
		Instance.new("UICorner", modeBtn).CornerRadius = UDim.new(0, 6)

		local function refresh()
			modeBtn.Text = tostring(Config.State[configKey])
		end

		modeBtn.MouseButton1Click:Connect(function()
			local opts = type(optionsOrGetter) == "function" and (optionsOrGetter :: () -> { string })() or (optionsOrGetter :: { string })
			if #opts == 0 then opts = { "ALL" } end
			local current = Config.State[configKey]
			local idx = table.find(opts, current) or 0
			local nextIdx = (idx % #opts) + 1
			Config.State[configKey] = opts[nextIdx]
			refresh()
		end)

		refresh()
		return refresh
	end

	local function addTextInput(page: ScrollingFrame, label: string, configKey: string, placeholder: string, onChanged: (() -> ())?)
		local row = Instance.new("Frame")
		row.Size = UDim2.new(1, -8, 0, 36)
		row.BackgroundColor3 = THEME.Card
		row.Parent = page
		Instance.new("UICorner", row).CornerRadius = UDim.new(0, 6)

		local lbl = Instance.new("TextLabel")
		lbl.Size = UDim2.new(1, -150, 1, 0)
		lbl.Position = UDim2.new(0, 12, 0, 0)
		lbl.BackgroundTransparency = 1
		lbl.Text = label
		lbl.TextColor3 = THEME.Text
		lbl.Font = Enum.Font.Gotham
		lbl.TextSize = 13
		lbl.TextXAlignment = Enum.TextXAlignment.Left
		lbl.Parent = row

		local box = Instance.new("TextBox")
		box.Size = UDim2.new(0, 130, 0, 24)
		box.Position = UDim2.new(1, -140, 0.5, -12)
		box.BackgroundColor3 = Color3.fromRGB(45, 50, 65)
		box.Text = tostring(Config.State[configKey])
		box.PlaceholderText = placeholder
		box.TextColor3 = THEME.Text
		box.Font = Enum.Font.GothamSemibold
		box.TextSize = 11
		box.ClearTextOnFocus = false
		box.Parent = row
		Instance.new("UICorner", box).CornerRadius = UDim.new(0, 6)

		box.FocusLost:Connect(function()
			local txt = string.match(box.Text, "^%s*(.-)%s*$") or ""
			Config.State[configKey] = (txt == "") and "ALL" or txt
			box.Text = Config.State[configKey]
			if onChanged then onChanged() end
		end)
	end

	local function addButton(page: ScrollingFrame, label: string, callback: () -> ())
		local btn = Instance.new("TextButton")
		btn.Size = UDim2.new(1, -8, 0, 34)
		btn.BackgroundColor3 = THEME.Accent
		btn.Text = label
		btn.TextColor3 = Color3.new(1, 1, 1)
		btn.Font = Enum.Font.GothamBold
		btn.TextSize = 13
		btn.Parent = page
		Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 6)
		btn.MouseButton1Click:Connect(callback)
	end

	local function addSlider(page: ScrollingFrame, label: string, configKey: string, minVal: number, maxVal: number, step: number)
		local box = Instance.new("Frame")
		box.Size = UDim2.new(1, -8, 0, 48)
		box.BackgroundColor3 = THEME.Card
		box.Parent = page
		Instance.new("UICorner", box).CornerRadius = UDim.new(0, 6)

		local lbl = Instance.new("TextLabel")
		lbl.Size = UDim2.new(1, -20, 0, 22)
		lbl.Position = UDim2.new(0, 10, 0, 2)
		lbl.BackgroundTransparency = 1
		lbl.TextColor3 = THEME.Text
		lbl.Font = Enum.Font.Gotham
		lbl.TextSize = 12
		lbl.TextXAlignment = Enum.TextXAlignment.Left
		lbl.Parent = box

		local bar = Instance.new("TextButton")
		bar.Size = UDim2.new(1, -20, 0, 10)
		bar.Position = UDim2.new(0, 10, 0, 28)
		bar.BackgroundColor3 = Color3.fromRGB(50, 55, 70)
		bar.Text = ""
		bar.AutoButtonColor = false
		bar.Parent = box
		Instance.new("UICorner", bar).CornerRadius = UDim.new(1, 0)

		local fill = Instance.new("Frame")
		fill.BackgroundColor3 = THEME.Accent
		fill.BorderSizePixel = 0
		fill.Parent = bar
		Instance.new("UICorner", fill).CornerRadius = UDim.new(1, 0)

		local function updateVisual()
			local val = Config.State[configKey] :: number
			local alpha = math.clamp((val - minVal) / (maxVal - minVal), 0, 1)
			fill.Size = UDim2.fromScale(alpha, 1)
			lbl.Text = string.format("%s: %s", label, tostring(val))
		end

		local sliding = false
		local function setFromMouse(x: number)
			local alpha = math.clamp((x - bar.AbsolutePosition.X) / bar.AbsoluteSize.X, 0, 1)
			local raw = minVal + (maxVal - minVal) * alpha
			local snapped = math.floor(raw / step + 0.5) * step
			Config.State[configKey] = math.clamp(tonumber(string.format("%.2f", snapped)) or minVal, minVal, maxVal)
			updateVisual()
		end

		bar.InputBegan:Connect(function(inp)
			if inp.UserInputType == Enum.UserInputType.MouseButton1 then
				sliding = true
				setFromMouse(inp.Position.X)
			end
		end)
		UserInputService.InputChanged:Connect(function(inp)
			if sliding and inp.UserInputType == Enum.UserInputType.MouseMovement then
				setFromMouse(inp.Position.X)
			end
		end)
		UserInputService.InputEnded:Connect(function(inp)
			if inp.UserInputType == Enum.UserInputType.MouseButton1 then
				sliding = false
			end
		end)

		updateVisual()
	end

	-- 1. FARM
	local farmPage = createPage("FARM")
	addToggle(farmPage, "Auto Farm (Bay áp sát mob & đánh liên tục)", "AutoFarm")
	addSlider(farmPage, "Khoảng cách áp sát (Farm Distance)", "FarmDistance", 1.0, 8.0, 0.2)
	addSlider(farmPage, "Độ cao áp sát (Height Offset)", "FarmHeightOffset", -4, 10, 1)
	addSlider(farmPage, "Tốc độ bay (Fly Speed)", "FlySpeed", 30, 200, 5)

	-- 2. MOVEMENT
	local movePage = createPage("MOVEMENT")
	addToggle(movePage, "Inf Dash (Lướt không hồi chiêu)", "InfDash")
	addCycleButton(movePage, "Phím Dash (Q / Shift / Ctrl)", "DashKey", { "Q", "LeftShift", "LeftControl" })
	addSlider(movePage, "Dash Power (Lực lướt)", "DashPower", 40, 180, 5)
	addToggle(movePage, "No Fall Damage (Không sát thương rơi)", "NoFallDamage")
	addToggle(movePage, "Bật tùy chỉnh WalkSpeed", "WalkSpeedEnabled")
	addSlider(movePage, "WalkSpeed", "WalkSpeed", 16, 120, 1)
	addToggle(movePage, "Bật tùy chỉnh JumpPower", "JumpPowerEnabled")
	addSlider(movePage, "JumpPower", "JumpPower", 50, 200, 5)
	addButton(movePage, "Save Position (Lưu tọa độ hiện tại)", function()
		MovementModule.SavePosition()
	end)
	addButton(movePage, "Return Position (Quay lại vị trí đã lưu)", function()
		MovementModule.ReturnPosition()
	end)
	for locName, locCFrame in pairs(MovementModule.GetDiscoveredLocations()) do
		addButton(movePage, "Teleport -> " .. locName, function()
			MovementModule.TeleportToCFrame(locCFrame)
		end)
	end

	-- 3. COMBAT
	local combatPage = createPage("COMBAT")
	addToggle(combatPage, "Fast Attack (Tăng tốc animation đòn đánh)", "FastAttack")
	addSlider(combatPage, "Tốc độ đánh (Multiplier)", "AttackSpeedMult", 1.0, 4.0, 0.2)
	addSlider(combatPage, "Auto Attack Delay (giây)", "AttackDelay", 0.14, 1.0, 0.02)
	addToggle(combatPage, "Auto Attack (Tự động đánh liên tục)", "AutoAttack")
	addToggle(combatPage, "Target Lock (Khóa camera mục tiêu)", "TargetLock")
	addToggle(combatPage, "Auto Block (Cửa sổ 0.15s - No KB/Ragdoll)", "AutoBlock")
	addCycleButton(combatPage, "Phím Block (F / RMB / BOTH / C)", "BlockMode", { "F", "RMB", "BOTH", "C" })
	addSlider(combatPage, "Parry Window (giây - tối đa 0.15s)", "ParryWindow", 0.08, 0.15, 0.01)
	addSlider(combatPage, "Parry Lead Time (giây)", "ParryLeadTime", 0.0, 0.12, 0.01)
	addSlider(combatPage, "Parry Range (Studs)", "ParryRange", 8, 35, 1)
	addToggle(combatPage, "Damage Info (Hiển thị sát thương)", "DamageInfo")
	addToggle(combatPage, "Cooldown Tracker (Theo dõi hồi chiêu)", "CooldownTracker")

	-- 4. ESP
	local espPage = createPage("ESP")
	addToggle(espPage, "Player ESP (X-Ray Toàn bản đồ)", "PlayerESP")
	addToggle(espPage, "NPC ESP (X-Ray Toàn bản đồ)", "NPCESP")
	local refreshNPCFilterBtn = addCycleButton(espPage, "Chọn loại NPC (Bấm đổi)", "NPCFilter", getUniqueNPCTypes)
	addTextInput(espPage, "Hoặc nhập tên NPC:", "NPCFilter", "ALL / Garrick...", function()
		refreshNPCFilterBtn()
	end)
	addToggle(espPage, "Boss ESP (X-Ray Toàn bản đồ)", "BossESP")
	addToggle(espPage, "Distance ESP (Hiển thị khoảng cách)", "DistanceESP")
	addToggle(espPage, "Health ESP (Hiển thị máu mục tiêu)", "HealthESP")

	-- 5. PLAYER
	local playerPage = createPage("PLAYER")
	local statsLabel = Instance.new("TextLabel")
	statsLabel.Size = UDim2.new(1, -8, 0, 220)
	statsLabel.BackgroundColor3 = THEME.Card
	statsLabel.TextColor3 = THEME.Text
	statsLabel.Font = Enum.Font.GothamMedium
	statsLabel.TextSize = 13
	statsLabel.TextXAlignment = Enum.TextXAlignment.Left
	statsLabel.TextYAlignment = Enum.TextYAlignment.Top
	statsLabel.TextWrapped = true
	statsLabel.Parent = playerPage
	Instance.new("UICorner", statsLabel).CornerRadius = UDim.new(0, 6)
	local statsPad = Instance.new("UIPadding", statsLabel)
	statsPad.PaddingLeft = UDim.new(0, 12)
	statsPad.PaddingTop = UDim.new(0, 12)

	task.spawn(function()
		while screenGui.Parent do
			if playerPage.Visible then
				local info = PlayerStatsModule.GetSummary()
				statsLabel.Text = string.format(
					"• Level: %s  |  EXP: %s\n\n• HP: %s  |  Mana: %s\n\n• Class: %s  |  Race: %s\n\n• Trang bị & Túi đồ:\n  %s",
					info.Level, info.EXP, info.HP, info.Mana, info.Class, info.Race, info.Equipment
				)
			end
			task.wait(0.8)
		end
	end)

	-- 6. SETTINGS
	local settingsPage = createPage("SETTINGS")
	addButton(settingsPage, "Lưu cấu hình hiện tại (Save Config)", function()
		Config.Save()
	end)
	addButton(settingsPage, "PANIC CLOSE (Tắt toàn bộ & Đóng GUI)", function()
		activeMainFrame = nil
		hubScreenGui = nil
		onPanicClose()
		screenGui:Destroy()
	end)

	pages["FARM"].Visible = true
	tabButtons["FARM"].TextColor3 = THEME.Text
	tabButtons["FARM"].BackgroundColor3 = THEME.Accent
end

-- ============================================================================
-- 8. LOADER
-- ============================================================================
local function init()
	Config.Load()
	initEntityCaches()

	UIBuilder.Build(function()
		for k, v in pairs(Config.State) do
			if type(v) == "boolean" then
				Config.State[k] = false
			end
		end
		syncAllModules()
		ESPModule.Stop()
		FarmCombatModule.Stop()
		stopEntityCaches()
	end)

	syncAllModules()
end

local ok, err = xpcall(init, debug.traceback)
if not ok then
	warn("[EldForge Hub] Lỗi khởi chạy:\n" .. tostring(err))
end

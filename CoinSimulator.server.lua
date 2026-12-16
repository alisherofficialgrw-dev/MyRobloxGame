local Players = game:GetService("Players")
local DataStoreService = game:GetService("DataStoreService")

local Store = DataStoreService:GetDataStore("CoinSimulator_V1")

-- Game Constants
local COIN_SPAWN_COUNT = 15
local COIN_RESPAWN_DELAY = 3
local SPAWN_AREA_RANGE = 33

local DEFAULT_COINS = 0
local DEFAULT_REBIRTHS = 0
local DEFAULT_MULTIPLIER_LEVEL = 0
local DEFAULT_SPEED_LEVEL = 0

local BASE_SPEED = 16
local SPEED_INCREMENT = 2

local COIN_UPGRADE_COST = 50
local SPEED_UPGRADE_COST = 75
local REBIRTH_REQUIREMENT = 500

local MAX_DATA_RETRIES = 4
local AUTO_SAVE_INTERVAL = 120

-- State Tables
local playerConnections = {}
local lastCoins = {}
local updatingCoins = {}
local dataLoadedState = {}

--==================================================
-- DATA HELPERS
--==================================================

local function ensurePlayerStats(player)
	local leaderstats = player:FindFirstChild("leaderstats")
	if not leaderstats then
		leaderstats = Instance.new("Folder")
		leaderstats.Name = "leaderstats"
		leaderstats.Parent = player
	end

	local function ensureIntValue(parent, name, defaultValue)
		local val = parent:FindFirstChild(name)
		if not val then
			val = Instance.new("IntValue")
			val.Name = name
			val.Value = defaultValue
			val.Parent = parent
		end
		return val
	end

	local coins = ensureIntValue(leaderstats, "Coins", DEFAULT_COINS)
	local rebirths = ensureIntValue(leaderstats, "Rebirths", DEFAULT_REBIRTHS)

	local playerData = player:FindFirstChild("PlayerData")
	if not playerData then
		playerData = Instance.new("Folder")
		playerData.Name = "PlayerData"
		playerData.Parent = player
	end

	local multiplierLevel = ensureIntValue(playerData, "MultiplierLevel", DEFAULT_MULTIPLIER_LEVEL)
	local speedLevel = ensureIntValue(playerData, "SpeedLevel", DEFAULT_SPEED_LEVEL)

	return coins, rebirths, multiplierLevel, speedLevel
end

local function getMultiplier(player)
	local leaderstats = player:FindFirstChild("leaderstats")
	local playerData = player:FindFirstChild("PlayerData")
	if not leaderstats or not playerData then
		return 1
	end

	local rebirths = leaderstats:FindFirstChild("Rebirths")
	local multiplierLevel = playerData:FindFirstChild("MultiplierLevel")
	if not rebirths or not multiplierLevel then
		return 1
	end

	local permanentBonus = 1 + math.max(0, rebirths.Value)
	local upgradeBonus = 1 + math.max(0, multiplierLevel.Value)

	return permanentBonus * upgradeBonus
end

local function updateSpeed(player)
	local playerData = player:FindFirstChild("PlayerData")
	if not playerData then return end

	local speedLevel = playerData:FindFirstChild("SpeedLevel")
	if not speedLevel then return end

	local character = player.Character
	if not character then return end

	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not humanoid then return end

	humanoid.WalkSpeed = BASE_SPEED + (math.max(0, speedLevel.Value) * SPEED_INCREMENT)
end

--==================================================
-- COIN SYSTEM (WITH RESPAWN)
--==================================================

local function getRandomCoinPosition()
	local x = math.random(-SPAWN_AREA_RANGE, SPAWN_AREA_RANGE)
	local z = math.random(-SPAWN_AREA_RANGE, SPAWN_AREA_RANGE)
	return Vector3.new(x, 3, z)
end

local function spawnCoin(position)
	local part = Instance.new("Part")
	part.Name = "Collect"
	part.Shape = Enum.PartType.Ball
	part.Material = Enum.Material.Neon
	part.Color = Color3.fromRGB(255, 215, 0)
	part.Size = Vector3.new(2, 2, 2)
	part.Position = position
	part.Orientation = Vector3.new(0, 0, 0)
	part.Anchored = true
	part.CanCollide = false
	part.CanTouch = true
	part.CastShadow = false
	part.TopSurface = Enum.SurfaceType.Smooth
	part.Parent = workspace

	local collected = false

	part.Touched:Connect(function(hit)
		if collected then return end
		if not hit or not hit.Parent then return end

		local character = hit.Parent
		local humanoid = character:FindFirstChildOfClass("Humanoid")
		if not humanoid or humanoid.Health <= 0 then return end

		local player = Players:GetPlayerFromCharacter(character)
		if not player then return end

		local leaderstats = player:FindFirstChild("leaderstats")
		local coins = leaderstats and leaderstats:FindFirstChild("Coins")
		if not coins then return end

		collected = true
		part.CanTouch = false

		-- Base +1 coin; multiplier bonus is applied cleanly via coins.Changed
		coins.Value += 1

		part:Destroy()

		task.delay(COIN_RESPAWN_DELAY, function()
			if workspace then
				spawnCoin(getRandomCoinPosition())
			end
		end)
	end)
end

for _ = 1, COIN_SPAWN_COUNT do
	spawnCoin(getRandomCoinPosition())
end

--==================================================
-- DATASTORE LOAD & SAVE (WITH RETRIES)
--==================================================

local function loadData(player)
	local key = "Player_" .. player.UserId
	local success = false
	local result = nil

	for attempt = 1, MAX_DATA_RETRIES do
		success, result = pcall(function()
			return Store:GetAsync(key)
		end)

		if success then
			break
		end

		warn(string.format("DATA LOAD ATTEMPT %d/%d FAILED for %s: %s", attempt, MAX_DATA_RETRIES, player.Name, tostring(result)))
		if attempt < MAX_DATA_RETRIES then
			task.wait(0.8 * attempt)
		end
	end

	if not success then
		warn("DATA LOAD FAILED PERMANENTLY:", player.Name, result)
		return false
	end

	local coins, rebirths, multiplierLevel, speedLevel = ensurePlayerStats(player)

	if typeof(result) == "table" then
		coins.Value = math.max(0, math.floor(tonumber(result.Coins) or DEFAULT_COINS))
		rebirths.Value = math.max(0, math.floor(tonumber(result.Rebirths) or DEFAULT_REBIRTHS))
		multiplierLevel.Value = math.max(0, math.floor(tonumber(result.MultiplierLevel) or DEFAULT_MULTIPLIER_LEVEL))
		speedLevel.Value = math.max(0, math.floor(tonumber(result.SpeedLevel) or DEFAULT_SPEED_LEVEL))
	end

	lastCoins[player] = coins.Value
	dataLoadedState[player] = true

	print("DATA LOADED:", player.Name)
	return true
end

local function saveData(player)
	-- Never overwrite data if initial load failed
	if not dataLoadedState[player] then
		warn("SKIPPING SAVE (Data was not loaded safely):", player.Name)
		return false
	end

	local leaderstats = player:FindFirstChild("leaderstats")
	local playerData = player:FindFirstChild("PlayerData")
	if not leaderstats or not playerData then
		return false
	end

	local coins = leaderstats:FindFirstChild("Coins")
	local rebirths = leaderstats:FindFirstChild("Rebirths")
	local multiplierLevel = playerData:FindFirstChild("MultiplierLevel")
	local speedLevel = playerData:FindFirstChild("SpeedLevel")

	if not coins or not rebirths or not multiplierLevel or not speedLevel then
		return false
	end

	local saveTable = {
		Coins = coins.Value,
		Rebirths = rebirths.Value,
		MultiplierLevel = multiplierLevel.Value,
		SpeedLevel = speedLevel.Value,
	}

	local key = "Player_" .. player.UserId
	local success = false
	local err = nil

	for attempt = 1, MAX_DATA_RETRIES do
		success, err = pcall(function()
			Store:SetAsync(key, saveTable)
		end)

		if success then
			break
		end

		warn(string.format("DATA SAVE ATTEMPT %d/%d FAILED for %s: %s", attempt, MAX_DATA_RETRIES, player.Name, tostring(err)))
		if attempt < MAX_DATA_RETRIES then
			task.wait(0.8 * attempt)
		end
	end

	if not success then
		warn("DATA SAVE FAILED:", player.Name, err)
		return false
	end

	print("DATA SAVED:", player.Name)
	return true
end

--==================================================
-- MULTIPLIER & UPGRADES & REBIRTH
--==================================================

local function connectCoinMultiplier(player)
	local leaderstats = player:FindFirstChild("leaderstats")
	local coins = leaderstats and leaderstats:FindFirstChild("Coins")
	if not coins then return end

	lastCoins[player] = coins.Value
	updatingCoins[player] = false

	local conn = coins.Changed:Connect(function(newValue)
		if updatingCoins[player] then
			lastCoins[player] = newValue
			return
		end

		local previous = lastCoins[player] or 0
		local difference = newValue - previous
		lastCoins[player] = newValue

		if difference <= 0 then
			return
		end

		local multiplier = getMultiplier(player)
		if multiplier > 1 then
			local extraCoins = math.floor(difference * (multiplier - 1))
			if extraCoins > 0 then
				updatingCoins[player] = true
				coins.Value = newValue + extraCoins
				lastCoins[player] = coins.Value
				updatingCoins[player] = false
			end
		end
	end)

	table.insert(playerConnections[player], conn)
end

local function buyCoinUpgrade(player)
	local leaderstats = player:FindFirstChild("leaderstats")
	local playerData = player:FindFirstChild("PlayerData")
	if not leaderstats or not playerData then return end

	local coins = leaderstats:FindFirstChild("Coins")
	local level = playerData:FindFirstChild("MultiplierLevel")
	if not coins or not level then return end

	local cost = COIN_UPGRADE_COST * (level.Value + 1)
	if coins.Value < cost then
		print("NOT ENOUGH COINS:", player.Name, "Need:", cost)
		return
	end

	coins.Value -= cost
	level.Value += 1
	lastCoins[player] = coins.Value

	print(player.Name, "BOUGHT MULTIPLIER:", getMultiplier(player))
end

local function buySpeedUpgrade(player)
	local leaderstats = player:FindFirstChild("leaderstats")
	local playerData = player:FindFirstChild("PlayerData")
	if not leaderstats or not playerData then return end

	local coins = leaderstats:FindFirstChild("Coins")
	local level = playerData:FindFirstChild("SpeedLevel")
	if not coins or not level then return end

	local cost = SPEED_UPGRADE_COST * (level.Value + 1)
	if coins.Value < cost then
		print("NOT ENOUGH COINS:", player.Name, "Need:", cost)
		return
	end

	coins.Value -= cost
	level.Value += 1
	lastCoins[player] = coins.Value

	updateSpeed(player)
	print("SPEED UPGRADED:", player.Name, "Level:", level.Value)
end

local function rebirthPlayer(player)
	local leaderstats = player:FindFirstChild("leaderstats")
	local playerData = player:FindFirstChild("PlayerData")
	if not leaderstats or not playerData then return end

	local coins = leaderstats:FindFirstChild("Coins")
	local rebirths = leaderstats:FindFirstChild("Rebirths")
	local multiplierLevel = playerData:FindFirstChild("MultiplierLevel")
	local speedLevel = playerData:FindFirstChild("SpeedLevel")

	if not coins or not rebirths or not multiplierLevel or not speedLevel then
		return
	end

	if coins.Value < REBIRTH_REQUIREMENT then
		print("NOT ENOUGH COINS FOR REBIRTH:", player.Name)
		return
	end

	coins.Value = 0
	rebirths.Value += 1
	multiplierLevel.Value = 0
	speedLevel.Value = 0
	lastCoins[player] = 0

	updateSpeed(player)
	print("REBIRTH COMPLETED:", player.Name, "Rebirths:", rebirths.Value)
end

--==================================================
-- SHOPS & REBIRTH STATION SETUP
--==================================================

local function createShopPart(name, position, color)
	local existing = workspace:FindFirstChild(name)
	if existing and existing:IsA("BasePart") then
		return existing
	end

	local part = Instance.new("Part")
	part.Name = name
	part.Size = Vector3.new(8, 2, 8)
	part.Position = position
	part.Anchored = true
	part.CanCollide = true
	part.Material = Enum.Material.Neon
	part.Color = color
	part.Parent = workspace

	return part
end

local function ensurePrompt(part, actionText, objectText)
	local prompt = part:FindFirstChildOfClass("ProximityPrompt")
	if not prompt then
		prompt = Instance.new("ProximityPrompt")
		prompt.HoldDuration = 0.5
		prompt.MaxActivationDistance = 12
		prompt.RequiresLineOfSight = false
		prompt.Parent = part
	end
	prompt.ActionText = actionText
	prompt.ObjectText = objectText
	return prompt
end

local coinShop = createShopPart("CoinUpgradeShop", Vector3.new(0, 1, 42), Color3.fromRGB(255, 200, 0))
local coinPrompt = ensurePrompt(coinShop, "Buy Upgrade", "Coin Multiplier Shop")
coinPrompt.Triggered:Connect(function(player)
	buyCoinUpgrade(player)
end)

local speedShop = createShopPart("SpeedUpgradeShop", Vector3.new(12, 1, 42), Color3.fromRGB(0, 170, 255))
local speedPrompt = ensurePrompt(speedShop, "Buy Upgrade", "Speed Shop")
speedPrompt.Triggered:Connect(function(player)
	buySpeedUpgrade(player)
end)

local rebirthPart = createShopPart("RebirthStation", Vector3.new(-12, 1, 42), Color3.fromRGB(170, 0, 255))
local rebirthPrompt = ensurePrompt(rebirthPart, "Rebirth", "Rebirth Station")
rebirthPrompt.Triggered:Connect(function(player)
	rebirthPlayer(player)
end)

--==================================================
-- LIFECYCLE & SHUTDOWN SAVING
--==================================================

local function onPlayerAdded(player)
	playerConnections[player] = {}
	dataLoadedState[player] = false

	ensurePlayerStats(player)

	local loaded = loadData(player)
	if not loaded then
		player:Kick("Your data could not be loaded safely. Please rejoin.")
		return
	end

	connectCoinMultiplier(player)

	local charConn = player.CharacterAdded:Connect(function()
		task.wait(0.2)
		updateSpeed(player)
	end)
	table.insert(playerConnections[player], charConn)

	if player.Character then
		updateSpeed(player)
	end

	print("PLAYER READY:", player.Name)
end

for _, player in ipairs(Players:GetPlayers()) do
	task.spawn(onPlayerAdded, player)
end

Players.PlayerAdded:Connect(onPlayerAdded)

Players.PlayerRemoving:Connect(function(player)
	saveData(player)

	if playerConnections[player] then
		for _, conn in ipairs(playerConnections[player]) do
			conn:Disconnect()
		end
	end

	playerConnections[player] = nil
	lastCoins[player] = nil
	updatingCoins[player] = nil
	dataLoadedState[player] = nil
end)

task.spawn(function()
	while true do
		task.wait(AUTO_SAVE_INTERVAL)
		for _, player in ipairs(Players:GetPlayers()) do
			task.spawn(saveData, player)
		end
	end
end)

game:BindToClose(function()
	local playersList = Players:GetPlayers()
	local remaining = #playersList
	if remaining == 0 then
		return
	end

	local finished = 0
	for _, player in ipairs(playersList) do
		task.spawn(function()
			saveData(player)
			finished += 1
		end)
	end

	local startTime = os.clock()
	while finished < remaining and (os.clock() - startTime) < 25 do
		task.wait(0.1)
	end
end)

print("====================================")
print("COIN SIMULATOR ADVANCED SYSTEMS ON")
print("COIN SHOP READY")
print("SPEED SHOP READY")
print("REBIRTH SYSTEM READY")
print("DATA SAVING READY")
print("====================================")

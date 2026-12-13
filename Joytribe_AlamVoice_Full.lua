--[[
    Joytribe Roblox Tool (Rayfield) - Full Edition + Alam Voice + Grandmaster Chess AI
    Optimasi 100 FPS:
    - Event-Driven UI Cache (DescendantAdded / DescendantRemoving) pada Jaring & Capture.
    - Throttle & table-reuse pada Player ESP.
    - Grandmaster Chess AI (Make/Unmake Board + 53-bit Zobrist TT + SEE + PVS + Null-Move Pruning + 1.2ms Time-Slicing).
    - 3D Blue Board Guideline + 2D Mini-Board HUD + Auto-Pilih Promosi.

    Eksekusi ulang aman: instance dan hook sebelumnya dibersihkan lebih dulu.
    Fly: W/A/S/D mengikuti kamera, Space naik, LeftCtrl turun.
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")
local CoreGui = game:GetService("CoreGui")
local VirtualInputManager = game:GetService("VirtualInputManager")

local LocalPlayer = Players.LocalPlayer
if not LocalPlayer then
    error("[Joytribe] Players.LocalPlayer nil. Jalankan setelah game selesai load.")
end

local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")

-- ---------------------------------------------------------------------------
-- Config
-- ---------------------------------------------------------------------------
local CONFIG = {
    ESP = {
        MaxDistance = 2000,
        TeamCheck = false,
        MaxHighlights = 30,
        FillTransparency = 0.8,
        OutlineTransparency = 0,
        DefaultColor = Color3.fromRGB(255, 70, 70),
        UseTeamColor = true,
        UpdateInterval = 0.15,     -- detik (hemat CPU tanpa drop FPS)
    },
    Aim = {
        FOV = 150,                 -- radius lingkaran di layar, dalam piksel (uncalibrated)
        Strength = 0.35,           -- 0.01..1, 1 = snap (uncalibrated)
        PredictionSeconds = 0,     -- 0 = tanpa prediksi gerak
        TargetPart = "Head",       -- "Head" atau "HumanoidRootPart"
        ActivationKey = "Right Mouse",
        TeamCheck = false,
        WallCheck = true,
        MaxDistance = 1500,
        ShowFov = true,
        FovColor = Color3.new(1, 1, 1),
    },
    Teleport = {
        StudsPerSecond = 120,      -- 0 = instan. Nilai terbatas lebih jarang memicu pengecekan kecepatan.
    },
    Fly = { Speed = 60 },
    Speed = { WalkSpeed = 28 },    -- default Alam Voice / Roblox: 16
    Cooldown = {
        NamePatterns = { "cooldown", "debounce" },
        ExtraPatterns = {},        -- diisi dari kolom input di UI
    },
    AutoUse = { Interval = 0.15 }, -- detik
    AlamVoice = {
        ClickInterval = 0.04,      -- interval klik minigame capture (detik)
        CastInterval = 0.65,       -- interval auto-klik tombol kotak hijau jaring
        AutoSellInterval = 3,      -- detik pengecekan otomatis jual semua tangkapan
        GearInterval = 0.05,       -- interval tembak/lempar gear saat klik kiri ditahan
        KeepSnowballInHand = true, -- paksa mesh snowball di tangan selalu terlihat & siap lempar
        BurstPerClick = 2,         -- jumlah lemparan instan per 1x klik kiri
    },
    Chess = {
        Depth = 7,                 -- max depth iterative deepening (3..8 ply)
        ThinkTime = 0.65,          -- batas waktu berpikir AI per giliran (detik)
        AutoMoveDelay = 0.45,      -- jeda sebelum auto-move mengirim langkah ke server (detik)
        OpeningStyle = "Agresif / Gambit",
        FromColor = Color3.fromRGB(0, 215, 255),
        ToColor = Color3.fromRGB(45, 130, 255),
        LineColor = Color3.fromRGB(0, 185, 255),
    },
}

local AIM_KEYS = {
    E = Enum.KeyCode.E,
    Q = Enum.KeyCode.Q,
    LeftShift = Enum.KeyCode.LeftShift,
}

-- ---------------------------------------------------------------------------
-- Cleanup instance sebelumnya
-- ---------------------------------------------------------------------------
local env = (typeof(getgenv) == "function" and getgenv()) or _G
if typeof(env.JoytribeRayfieldCleanup) == "function" then
    pcall(env.JoytribeRayfieldCleanup)
end

-- ---------------------------------------------------------------------------
-- Load Rayfield
-- ---------------------------------------------------------------------------
if typeof(game.HttpGet) ~= "function" then
    error("[Joytribe] game:HttpGet tidak tersedia di executor ini, Rayfield tidak bisa di-load.")
end

local okLoad, Rayfield = pcall(function()
    return loadstring(game:HttpGet("https://sirius.menu/rayfield"))()
end)
if not okLoad or type(Rayfield) ~= "table" then
    error("[Joytribe] Gagal load Rayfield: " .. tostring(Rayfield))
end

local function notify(text)
    pcall(function()
        Rayfield:Notify({ Title = "Joytribe", Content = text, Duration = 2.5 })
    end)
end

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------
local rng = Random.new()

local function randomName()
    local chars = {}
    for i = 1, 10 do
        chars[i] = string.char(rng:NextInteger(97, 122))
    end
    return table.concat(chars)
end

local function getGuiParent()
    if typeof(gethui) == "function" then
        local ok, result = pcall(gethui)
        if ok and result then
            return result
        end
    end
    local ok = pcall(function() return CoreGui.Name end)
    if ok then
        return CoreGui
    end
    return PlayerGui
end

local connections = {}
local function track(connection)
    table.insert(connections, connection)
    return connection
end

local function getCharacterParts(character)
    if not character then
        return nil, nil
    end
    local root = character:FindFirstChild("HumanoidRootPart")
    local humanoid = character:FindFirstChildOfClass("Humanoid")
    if root and root:IsA("BasePart") and humanoid then
        return root, humanoid
    end
    return nil, nil
end

local function isFiniteVector(v)
    return v.X == v.X and v.Y == v.Y and v.Z == v.Z
        and math.abs(v.X) < 1e7 and math.abs(v.Y) < 1e7 and math.abs(v.Z) < 1e7
end

local function textBoxFocused()
    return UserInputService:GetFocusedTextBox() ~= nil
end

local function parseVector3(text)
    local numbers = {}
    for token in string.gmatch(text or "", "[^,%s]+") do
        local n = tonumber(token)
        if not n then
            return nil
        end
        table.insert(numbers, n)
    end
    if #numbers ~= 3 then
        return nil
    end
    local v = Vector3.new(numbers[1], numbers[2], numbers[3])
    if not isFiniteVector(v) then
        return nil
    end
    return v
end

local state = {
    esp = false,
    aim = false,
    fly = false,
    speed = false,
    noclip = false,
    cooldown = false,
    autoUse = false,
    infJump = false,
    antiAfk = true,
    autoCatchMinigame = false,
    freezeMovingTarget = false,
    autoClickGreenButton = false,
    autoSell = false,
    gearBypass = false,
    antiSlip = false,
    chessVisual = false,
    chessMiniBoard = true,
    chessAutoMove = false,
    chessAutoPromo = false,
}

-- ---------------------------------------------------------------------------
-- ESP (Throttled + Table Reuse)
-- ---------------------------------------------------------------------------
local espRoot = Instance.new("Folder")
espRoot.Name = randomName()
espRoot.Parent = getGuiParent()

local espObjects = {} -- [Player] = { highlight, billboard, label }
local espCandidates = {}
local espVisibleSet = {}
local espAccumulator = 0

local function createEspObjects(player)
    local highlight = Instance.new("Highlight")
    highlight.Name = randomName()
    highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
    highlight.FillTransparency = CONFIG.ESP.FillTransparency
    highlight.OutlineTransparency = CONFIG.ESP.OutlineTransparency
    highlight.Enabled = false
    highlight.Parent = espRoot

    local billboard = Instance.new("BillboardGui")
    billboard.Name = randomName()
    billboard.AlwaysOnTop = true
    billboard.Size = UDim2.fromOffset(200, 40)
    billboard.StudsOffset = Vector3.new(0, 3.2, 0)
    billboard.MaxDistance = math.huge
    billboard.ResetOnSpawn = false
    billboard.Enabled = false
    billboard.Parent = espRoot

    local label = Instance.new("TextLabel")
    label.BackgroundTransparency = 1
    label.Size = UDim2.fromScale(1, 1)
    label.Font = Enum.Font.SourceSansBold
    label.TextSize = 14
    label.TextColor3 = Color3.new(1, 1, 1)
    label.TextStrokeTransparency = 0
    label.Text = ""
    label.Parent = billboard

    local objects = { highlight = highlight, billboard = billboard, label = label }
    espObjects[player] = objects
    return objects
end

local function destroyEspObjects(player)
    local objects = espObjects[player]
    if not objects then
        return
    end
    espObjects[player] = nil
    pcall(function() objects.highlight:Destroy() end)
    pcall(function() objects.billboard:Destroy() end)
end

local function hideAllEsp()
    for _, objects in pairs(espObjects) do
        objects.highlight.Enabled = false
        objects.billboard.Enabled = false
    end
end

local function updateEsp()
    local camera = Workspace.CurrentCamera
    if not camera then
        hideAllEsp()
        return
    end

    local cameraPosition = camera.CFrame.Position
    table.clear(espCandidates)
    table.clear(espVisibleSet)

    for _, player in ipairs(Players:GetPlayers()) do
        if player ~= LocalPlayer then
            local character = player.Character
            local root, humanoid = getCharacterParts(character)
            local skip = CONFIG.ESP.TeamCheck and player.Team ~= nil and player.Team == LocalPlayer.Team
            if root and humanoid and not skip and humanoid.Health > 0 and isFiniteVector(root.Position) then
                local distance = (root.Position - cameraPosition).Magnitude
                if distance <= CONFIG.ESP.MaxDistance then
                    table.insert(espCandidates, {
                        player = player, character = character,
                        root = root, humanoid = humanoid, distance = distance,
                    })
                end
            end
        end
    end

    table.sort(espCandidates, function(a, b) return a.distance < b.distance end)

    for index, entry in ipairs(espCandidates) do
        local objects = espObjects[entry.player] or createEspObjects(entry.player)
        espVisibleSet[entry.player] = true

        local color = CONFIG.ESP.DefaultColor
        if CONFIG.ESP.UseTeamColor and entry.player.Team ~= nil then
            color = entry.player.TeamColor.Color
        end

        if objects.highlight.Adornee ~= entry.character then
            objects.highlight.Adornee = entry.character
        end
        objects.highlight.FillColor = color
        objects.highlight.OutlineColor = color
        objects.highlight.Enabled = index <= CONFIG.ESP.MaxHighlights

        local head = entry.character:FindFirstChild("Head")
        local adornee = (head and head:IsA("BasePart")) and head or entry.root
        if objects.billboard.Adornee ~= adornee then
            objects.billboard.Adornee = adornee
        end
        objects.billboard.Enabled = true

        objects.label.TextColor3 = color
        objects.label.Text = string.format(
            "%s\n%d studs | HP %d/%d",
            entry.player.DisplayName,
            math.floor(entry.distance + 0.5),
            math.floor(entry.humanoid.Health + 0.5),
            math.floor(entry.humanoid.MaxHealth + 0.5)
        )
    end

    for player, objects in pairs(espObjects) do
        if not espVisibleSet[player] then
            objects.highlight.Enabled = false
            objects.billboard.Enabled = false
        end
    end
end

local function setEsp(enabled)
    state.esp = enabled
    if not enabled then
        hideAllEsp()
    end
end

track(Players.PlayerRemoving:Connect(destroyEspObjects))

-- ---------------------------------------------------------------------------
-- Aimbot
-- ---------------------------------------------------------------------------
local aim = { targetPlayer = nil, circle = nil }
local aimStepName = randomName()

local aimRayParams = RaycastParams.new()
aimRayParams.FilterType = Enum.RaycastFilterType.Exclude
aimRayParams.IgnoreWater = true

local function ensureFovCircle()
    if aim.circle then
        return aim.circle
    end
    local drawingLib = Drawing
    if type(drawingLib) ~= "table" or typeof(drawingLib.new) ~= "function" then
        return nil
    end
    local ok, circle = pcall(drawingLib.new, "Circle")
    if not ok or not circle then
        return nil
    end
    circle.Thickness = 1
    circle.NumSides = 64
    circle.Filled = false
    circle.Transparency = 1
    circle.Visible = false
    aim.circle = circle
    return circle
end

local function isAimActive()
    local mode = CONFIG.Aim.ActivationKey
    if mode == "Always" then
        return true
    elseif mode == "Right Mouse" then
        return UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton2)
    elseif mode == "Left Mouse" then
        return UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton1)
    end
    local keyCode = AIM_KEYS[mode]
    return keyCode ~= nil and UserInputService:IsKeyDown(keyCode)
end

local function getAimPart(character, root)
    local part = character:FindFirstChild(CONFIG.Aim.TargetPart)
    if part and part:IsA("BasePart") then
        return part
    end
    return root
end

local function hasLineOfSight(origin, part, targetCharacter)
    local result = Workspace:Raycast(origin, part.Position - origin, aimRayParams)
    if not result then
        return true
    end
    return result.Instance:IsDescendantOf(targetCharacter)
end

local function pickAimTarget(camera, mouseLocation)
    local localCharacter = LocalPlayer.Character
    aimRayParams.FilterDescendantsInstances = localCharacter and { localCharacter } or {}

    local cameraPosition = camera.CFrame.Position
    local bestPlayer, bestPart, bestScore

    for _, player in ipairs(Players:GetPlayers()) do
        if player ~= LocalPlayer then
            local targetCharacter = player.Character
            local root, humanoid = getCharacterParts(targetCharacter)
            local skip = CONFIG.Aim.TeamCheck and player.Team ~= nil and player.Team == LocalPlayer.Team
            if root and humanoid and not skip and humanoid.Health > 0 then
                local part = getAimPart(targetCharacter, root)
                local position = part.Position
                if isFiniteVector(position) and (position - cameraPosition).Magnitude <= CONFIG.Aim.MaxDistance then
                    local viewport, onScreen = camera:WorldToViewportPoint(position)
                    if onScreen then
                        local screenDistance = (Vector2.new(viewport.X, viewport.Y) - mouseLocation).Magnitude
                        if screenDistance <= CONFIG.Aim.FOV then
                            local score = screenDistance * (player == aim.targetPlayer and 0.8 or 1)
                            if bestScore == nil or score < bestScore then
                                if not CONFIG.Aim.WallCheck or hasLineOfSight(cameraPosition, part, targetCharacter) then
                                    bestPlayer, bestPart, bestScore = player, part, score
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    return bestPlayer, bestPart
end

local function stepAim(dt)
    local circle = aim.circle
    local camera = Workspace.CurrentCamera

    if not state.aim or not camera then
        if circle then circle.Visible = false end
        aim.targetPlayer = nil
        return
    end

    local mouseLocation = UserInputService:GetMouseLocation()

    if CONFIG.Aim.ShowFov then
        local fovCircle = ensureFovCircle()
        if fovCircle then
            fovCircle.Position = mouseLocation
            fovCircle.Radius = CONFIG.Aim.FOV
            fovCircle.Color = CONFIG.Aim.FovColor
            fovCircle.Visible = true
        end
    elseif circle then
        circle.Visible = false
    end

    if textBoxFocused() or not isAimActive() then
        aim.targetPlayer = nil
        return
    end

    local player, part = pickAimTarget(camera, mouseLocation)
    aim.targetPlayer = player
    if not player or not part then
        return
    end

    local aimPoint = part.Position + part.AssemblyLinearVelocity * CONFIG.Aim.PredictionSeconds
    if not isFiniteVector(aimPoint) then
        return
    end

    local origin = camera.CFrame.Position
    local desired = CFrame.lookAt(origin, aimPoint)
    local strength = math.clamp(CONFIG.Aim.Strength, 0.01, 1)
    local alpha = 1 - (1 - strength) ^ (math.min(dt, 0.1) * 60)
    camera.CFrame = camera.CFrame:Lerp(desired, alpha)
end

local function setAim(enabled)
    state.aim = enabled
    if not enabled then
        aim.targetPlayer = nil
        if aim.circle then
            aim.circle.Visible = false
        end
    elseif CONFIG.Aim.ShowFov and not ensureFovCircle() then
        notify("Drawing API tidak ada, lingkaran FOV dimatikan (aimbot tetap jalan)")
    end
end

RunService:BindToRenderStep(aimStepName, Enum.RenderPriority.Camera.Value + 1, function(dt)
    local ok, err = pcall(stepAim, dt)
    if not ok then
        warn("[Joytribe] Aim gagal: " .. tostring(err))
    end
end)

-- ---------------------------------------------------------------------------
-- Teleport
-- ---------------------------------------------------------------------------
local teleportToken = 0
local savedCFrame = nil

local function teleportTo(targetCFrame)
    local root = getCharacterParts(LocalPlayer.Character)
    if not root then
        notify("Teleport: karakter belum siap")
        return
    end
    if not isFiniteVector(targetCFrame.Position) then
        notify("Teleport: koordinat tidak valid")
        return
    end

    teleportToken += 1
    local token = teleportToken
    local speed = CONFIG.Teleport.StudsPerSecond

    if speed <= 0 then
        root.CFrame = targetCFrame
        root.AssemblyLinearVelocity = Vector3.zero
        return
    end

    local character = LocalPlayer.Character
    task.spawn(function()
        while token == teleportToken and LocalPlayer.Character == character and root.Parent do
            local dt = RunService.Heartbeat:Wait()
            local current = root.Position
            local delta = targetCFrame.Position - current
            local distance = delta.Magnitude
            local step = speed * dt
            if distance <= step then
                root.CFrame = targetCFrame
                root.AssemblyLinearVelocity = Vector3.zero
                break
            end
            root.CFrame = CFrame.new(current + delta.Unit * step) * root.CFrame.Rotation
            root.AssemblyLinearVelocity = Vector3.zero
        end
    end)
end

local function teleportToPlayerByName(name)
    local target = name and Players:FindFirstChild(name)
    if not target or not target:IsA("Player") then
        notify("Pemain tidak ditemukan")
        return
    end
    local targetRoot = getCharacterParts(target.Character)
    if not targetRoot then
        notify("Karakter target belum siap")
        return
    end
    teleportTo(targetRoot.CFrame * CFrame.new(0, 0, 4))
end

local function teleportToMouse()
    local mouse = LocalPlayer:GetMouse()
    local hit = mouse and mouse.Hit
    if not hit then
        return
    end
    teleportTo(CFrame.new(hit.Position + Vector3.new(0, 3, 0)))
end

-- ---------------------------------------------------------------------------
-- Fly
-- ---------------------------------------------------------------------------
local fly = { attachment = nil, velocity = nil, orientation = nil, humanoid = nil }

local function destroyFlyObjects()
    if fly.velocity then pcall(function() fly.velocity:Destroy() end) end
    if fly.orientation then pcall(function() fly.orientation:Destroy() end) end
    if fly.attachment then pcall(function() fly.attachment:Destroy() end) end
    if fly.humanoid then pcall(function() fly.humanoid.PlatformStand = false end) end
    fly.attachment, fly.velocity, fly.orientation, fly.humanoid = nil, nil, nil, nil
end

local function createFlyObjects()
    destroyFlyObjects()

    local root, humanoid = getCharacterParts(LocalPlayer.Character)
    if not root then
        return false
    end

    local attachment = Instance.new("Attachment")
    attachment.Name = randomName()
    attachment.Parent = root

    local velocity = Instance.new("LinearVelocity")
    velocity.Name = randomName()
    velocity.Attachment0 = attachment
    velocity.RelativeTo = Enum.ActuatorRelativeTo.World
    velocity.MaxForce = math.huge
    velocity.VectorVelocity = Vector3.zero
    velocity.Parent = root

    local orientation = Instance.new("AlignOrientation")
    orientation.Name = randomName()
    orientation.Mode = Enum.OrientationAlignmentMode.OneAttachment
    orientation.Attachment0 = attachment
    orientation.RigidityEnabled = false
    orientation.MaxTorque = math.huge
    orientation.Responsiveness = 50
    orientation.CFrame = root.CFrame.Rotation
    orientation.Parent = root

    humanoid.PlatformStand = true

    fly.attachment, fly.velocity, fly.orientation, fly.humanoid = attachment, velocity, orientation, humanoid
    return true
end

local function updateFly()
    local camera = Workspace.CurrentCamera
    if not camera or not fly.velocity or not fly.velocity.Parent then
        return
    end

    local direction = Vector3.zero
    if not textBoxFocused() then
        local look = camera.CFrame.LookVector
        local right = camera.CFrame.RightVector
        if UserInputService:IsKeyDown(Enum.KeyCode.W) then direction += look end
        if UserInputService:IsKeyDown(Enum.KeyCode.S) then direction -= look end
        if UserInputService:IsKeyDown(Enum.KeyCode.D) then direction += right end
        if UserInputService:IsKeyDown(Enum.KeyCode.A) then direction -= right end
        if UserInputService:IsKeyDown(Enum.KeyCode.Space) then direction += Vector3.yAxis end
        if UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) then direction -= Vector3.yAxis end
    end

    if direction.Magnitude > 0 then
        direction = direction.Unit
    end
    fly.velocity.VectorVelocity = direction * CONFIG.Fly.Speed

    local look = camera.CFrame.LookVector
    local flat = Vector3.new(look.X, 0, look.Z)
    if flat.Magnitude > 0.01 and fly.orientation then
        fly.orientation.CFrame = CFrame.lookAt(Vector3.zero, flat.Unit)
    end
end

local function setFly(enabled)
    if enabled then
        if not createFlyObjects() then
            state.fly = false
            notify("Fly: karakter belum siap")
            return false
        end
        state.fly = true
    else
        state.fly = false
        destroyFlyObjects()
    end
    return true
end

-- ---------------------------------------------------------------------------
-- Speed
-- ---------------------------------------------------------------------------
local savedWalkSpeed = setmetatable({}, { __mode = "k" })

local function applySpeed()
    local _, humanoid = getCharacterParts(LocalPlayer.Character)
    if not humanoid then
        return
    end
    if savedWalkSpeed[humanoid] == nil then
        savedWalkSpeed[humanoid] = humanoid.WalkSpeed
    end
    if humanoid.WalkSpeed ~= CONFIG.Speed.WalkSpeed then
        humanoid.WalkSpeed = CONFIG.Speed.WalkSpeed
    end
end

local function restoreSpeed()
    local _, humanoid = getCharacterParts(LocalPlayer.Character)
    if humanoid and savedWalkSpeed[humanoid] ~= nil then
        humanoid.WalkSpeed = savedWalkSpeed[humanoid]
        savedWalkSpeed[humanoid] = nil
    end
end

local function setSpeed(enabled)
    state.speed = enabled
    if not enabled then
        restoreSpeed()
    end
end

-- ---------------------------------------------------------------------------
-- Noclip
-- ---------------------------------------------------------------------------
local noclipTouched = setmetatable({}, { __mode = "k" })

local function stepNoclip()
    local character = LocalPlayer.Character
    if not character then
        return
    end
    for _, part in ipairs(character:GetDescendants()) do
        if part:IsA("BasePart") and part.CanCollide then
            noclipTouched[part] = true
            part.CanCollide = false
        end
    end
end

local function restoreNoclip()
    for part in pairs(noclipTouched) do
        if part.Parent then
            part.CanCollide = true
        end
    end
    table.clear(noclipTouched)
end

local function setNoclip(enabled)
    state.noclip = enabled
    if not enabled then
        restoreNoclip()
    end
end

track(RunService.Stepped:Connect(function()
    if state.noclip then
        pcall(stepNoclip)
    end
end))

-- ---------------------------------------------------------------------------
-- Anti-cooldown (heuristik)
-- ---------------------------------------------------------------------------
local cooldownEntries = {}
local cooldownTimers = { scan = 0, use = 0, autoSell = 0 }

local function nameMatches(name)
    local lower = string.lower(name)
    for _, pattern in ipairs(CONFIG.Cooldown.NamePatterns) do
        if string.find(lower, pattern, 1, true) then
            return true
        end
    end
    for _, pattern in ipairs(CONFIG.Cooldown.ExtraPatterns) do
        if string.find(lower, pattern, 1, true) then
            return true
        end
    end
    return false
end

local function getEntry(instance)
    local entry = cooldownEntries[instance]
    if not entry then
        entry = { valueOriginal = nil, attrs = {} }
        cooldownEntries[instance] = entry
    end
    return entry
end

local function scanToolForCooldowns(tool)
    local found = 0
    local targets = tool:GetDescendants()
    table.insert(targets, tool)

    for _, target in ipairs(targets) do
        if (target:IsA("NumberValue") or target:IsA("IntValue")) and nameMatches(target.Name) then
            local entry = getEntry(target)
            if entry.valueOriginal == nil then
                entry.valueOriginal = target.Value
                found += 1
            end
        end
        for attrName, attrValue in pairs(target:GetAttributes()) do
            if type(attrValue) == "number" and nameMatches(attrName) then
                local entry = getEntry(target)
                if entry.attrs[attrName] == nil then
                    entry.attrs[attrName] = attrValue
                    found += 1
                end
            end
        end
    end

    return found
end

local function scanAllTools()
    local total = 0
    local character = LocalPlayer.Character
    if character then
        for _, child in ipairs(character:GetChildren()) do
            if child:IsA("Tool") then
                total += scanToolForCooldowns(child)
            end
        end
    end
    local backpack = LocalPlayer:FindFirstChildOfClass("Backpack")
    if backpack then
        for _, child in ipairs(backpack:GetChildren()) do
            if child:IsA("Tool") then
                total += scanToolForCooldowns(child)
            end
        end
    end
    return total
end

local function enforceCooldown()
    for instance, entry in pairs(cooldownEntries) do
        if not instance.Parent then
            cooldownEntries[instance] = nil
        else
            if entry.valueOriginal ~= nil and instance.Value ~= 0 then
                instance.Value = 0
            end
            for attrName in pairs(entry.attrs) do
                if instance:GetAttribute(attrName) ~= 0 then
                    instance:SetAttribute(attrName, 0)
                end
            end
        end
    end
end

local function restoreCooldowns()
    for instance, entry in pairs(cooldownEntries) do
        if instance.Parent then
            if entry.valueOriginal ~= nil then
                pcall(function() instance.Value = entry.valueOriginal end)
            end
            for attrName, original in pairs(entry.attrs) do
                pcall(function() instance:SetAttribute(attrName, original) end)
            end
        end
    end
    table.clear(cooldownEntries)
end

local function setCooldown(enabled)
    state.cooldown = enabled
    if enabled then
        cooldownTimers.scan = 0
        local found = scanAllTools()
        if found == 0 then
            notify("Tidak ada nilai cooldown di Tool saat ini (dipindai ulang tiap 1 detik)")
        else
            notify("Cooldown dinolkan: " .. found .. " nilai")
        end
    else
        restoreCooldowns()
    end
end

-- ---------------------------------------------------------------------------
-- Chess State & Shared Promo Table (Event-Driven UI Cache)
-- ---------------------------------------------------------------------------
local chess = {
    initialized = false,
    getStateRF = nil,
    moveRF = nil,
    tableUpdateRE = nil,
    commonCfg = nil,
    chessCfg = nil,
    states = {},
    updateConn = nil,
    lastSyncAt = 0,
    lastEvalKey = nil,
    lastMoveKey = nil,
    lastRenderedVisualKey = nil,
    markersVisible = false,
    bestMove = nil,
    recommendedPromo = "RATU",
    thinking = false,
    busy = false,
    turnReadyAt = 0,
    animGraceUntil = 0,
    cachedTableId = nil,
    cachedTableModel = nil,
    cachedGeom = nil,
    lastGeomScanAt = 0,
    fromMarker = nil,
    fromBox = nil,
    toMarker = nil,
    toBox = nil,
    linePart = nil,
    statusLabel = nil,
    lastStatusText = nil,
    miniGui = nil,
    miniHeaderSide = nil,
    miniStatusText = nil,
    miniCells = {},
    miniPieceTokens = {},
    miniPieceLabels = {},
    miniPieceStrokes = {},
    lastMiniBoardKey = nil,
    cachedPromoHeader = nil,
    promoBadge = nil,
    lastPromoClickAt = 0,
    tt = {},
    ttSize = 0,
    killers1 = {},
    killers2 = {},
    history = {},
}

local function setChessStatus(text)
    if chess.statusLabel and chess.lastStatusText ~= text then
        chess.lastStatusText = text
        pcall(function()
            chess.statusLabel:Set(text)
        end)
    end
end

-- ---------------------------------------------------------------------------
-- Alam Voice: Event-Driven UI Cache + Jaring Auto-Catch + Gear & Sell
-- ---------------------------------------------------------------------------
local avState = {
    statusLabel = nil,
    lastStatus = nil,
    lastClickTime = 0,
    lastCastTime = 0,
    cachedHeaderLabel = nil,
    cachedGreenBtn = nil,
    cachedClickSurface = nil,
    cachedMovingObj = nil,
    cachedContainer = nil,
}

local function setAvStatus(text)
    if avState.statusLabel and avState.lastStatus ~= text then
        avState.lastStatus = text
        pcall(function()
            avState.statusLabel:Set(text)
        end)
    end
end

local function isGuiInstanceVisible(obj)
    local cur = obj
    while cur and cur ~= PlayerGui do
        if cur:IsA("ScreenGui") then
            if not cur.Enabled then
                return false
            end
        elseif cur:IsA("GuiObject") then
            if not cur.Visible then
                return false
            end
        end
        cur = cur.Parent
    end
    return true
end

local function isGreenishColor(c)
    return c.G >= 0.45 and c.G > (c.R + 0.12) and c.G > (c.B + 0.08)
end

local function evaluateGuiNodeForCache(inst)
    if inst:IsA("TextLabel") or inst:IsA("TextButton") then
        local txt = inst.Text
        if type(txt) == "string" and txt ~= "" then
            local low = string.lower(txt)
            if (string.find(low, "catch the", 1, true) or string.find(low, "capture the", 1, true))
                and not string.find(low, "klik", 1, true) then
                avState.cachedHeaderLabel = inst
                avState.cachedContainer = inst.Parent
                avState.cachedClickSurface = nil
                avState.cachedMovingObj = nil
            elseif string.find(txt, "Pilih Promosi", 1, true) then
                chess.cachedPromoHeader = inst
            end
        end
    end

    if inst:IsA("GuiButton") then
        local lowName = string.lower(inst.Name)
        if string.find(lowName, "catch", 1, true) or string.find(lowName, "net", 1, true) or string.find(lowName, "jaring", 1, true) then
            if isGreenishColor(inst.BackgroundColor3) then
                avState.cachedGreenBtn = inst
            end
        elseif isGreenishColor(inst.BackgroundColor3) and inst.AbsoluteSize.X >= 36 and inst.AbsoluteSize.X <= 180 and inst.AbsoluteSize.Y >= 36 and inst.AbsoluteSize.Y <= 180 then
            local sg = inst:FindFirstAncestorOfClass("ScreenGui")
            if sg and (string.find(string.lower(sg.Name), "catch", 1, true) or string.find(string.lower(sg.Name), "tool", 1, true) or string.find(string.lower(sg.Name), "hud", 1, true)) then
                avState.cachedGreenBtn = inst
            end
        end
    end
end

for _, desc in ipairs(PlayerGui:GetDescendants()) do
    evaluateGuiNodeForCache(desc)
end

track(PlayerGui.DescendantAdded:Connect(evaluateGuiNodeForCache))
track(PlayerGui.DescendantRemoving:Connect(function(inst)
    if inst == avState.cachedHeaderLabel then
        avState.cachedHeaderLabel = nil
        avState.cachedContainer = nil
        avState.cachedClickSurface = nil
        avState.cachedMovingObj = nil
    elseif inst == avState.cachedGreenBtn then
        avState.cachedGreenBtn = nil
    elseif inst == chess.cachedPromoHeader then
        chess.cachedPromoHeader = nil
        if chess.promoBadge then
            pcall(function() chess.promoBadge:Destroy() end)
            chess.promoBadge = nil
        end
    end
end))

local function clickGuiObject(guiObj)
    if not guiObj then
        return
    end
    if typeof(firesignal) == "function" then
        if guiObj:IsA("GuiButton") then
            pcall(firesignal, guiObj.Activated)
            pcall(firesignal, guiObj.MouseButton1Click)
            pcall(firesignal, guiObj.MouseButton1Down)
            pcall(firesignal, guiObj.MouseButton1Up)
        end
        pcall(firesignal, guiObj.InputBegan)
        pcall(firesignal, guiObj.InputEnded)
    end

    local pos = guiObj.AbsolutePosition
    local size = guiObj.AbsoluteSize
    if size.X > 0 and size.Y > 0 then
        local cx = pos.X + size.X * 0.5
        local cy = pos.Y + size.Y * 0.5 + 36
        pcall(function()
            VirtualInputManager:SendMouseButtonEvent(cx, cy, 0, true, game, 1)
            VirtualInputManager:SendMouseButtonEvent(cx, cy, 0, false, game, 1)
        end)
    end
end

local function refreshCaptureSubParts()
    local container = avState.cachedContainer
    if not container or not container.Parent then
        return
    end

    if not avState.cachedClickSurface or not avState.cachedClickSurface.Parent then
        local bestSurface = nil
        local bestArea = 0
        for _, child in ipairs(container:GetDescendants()) do
            if child:IsA("GuiButton") then
                local area = child.AbsoluteSize.X * child.AbsoluteSize.Y
                if area > bestArea then
                    bestArea = area
                    bestSurface = child
                end
            end
        end
        avState.cachedClickSurface = bestSurface or (container:IsA("GuiObject") and container or nil)
    end

    if not avState.cachedMovingObj or not avState.cachedMovingObj.Parent then
        for _, child in ipairs(container:GetDescendants()) do
            if (child:IsA("ImageLabel") or child:IsA("ImageButton") or child:IsA("ViewportFrame")) and child.Visible then
                local sz = child.AbsoluteSize
                if sz.X >= 18 and sz.Y >= 18 and sz.X <= 260 and sz.Y <= 260 then
                    avState.cachedMovingObj = child
                    break
                end
            end
        end
    end
end

local function stepZeroHookNetCatch()
    local header = avState.cachedHeaderLabel
    local isCaptureOpen = header ~= nil and header.Parent ~= nil and isGuiInstanceVisible(header)

    if isCaptureOpen then
        setAvStatus("Status: " .. tostring(header.Text))
        refreshCaptureSubParts()

        if state.freezeMovingTarget and avState.cachedMovingObj and avState.cachedMovingObj.Parent then
            local obj = avState.cachedMovingObj
            if obj.AnchorPoint ~= Vector2.new(0.5, 0.5) then
                obj.AnchorPoint = Vector2.new(0.5, 0.5)
            end
            if obj.Position ~= UDim2.fromScale(0.5, 0.5) then
                obj.Position = UDim2.fromScale(0.5, 0.5)
            end
            if obj.Rotation ~= 0 then
                obj.Rotation = 0
            end
        end

        if state.autoCatchMinigame then
            local now = os.clock()
            if (now - avState.lastClickTime) >= CONFIG.AlamVoice.ClickInterval then
                avState.lastClickTime = now
                clickGuiObject(avState.cachedClickSurface or header)
            end
        end
        return
    end

    if state.autoClickGreenButton then
        local greenBtn = avState.cachedGreenBtn
        if greenBtn and greenBtn.Parent and isGuiInstanceVisible(greenBtn) then
            setAvStatus("Status: Auto-Klik Tombol Hijau Jaring")
            local now = os.clock()
            if (now - avState.lastCastTime) >= CONFIG.AlamVoice.CastInterval then
                avState.lastCastTime = now
                clickGuiObject(greenBtn)
            end
            return
        end
    end

    setAvStatus("Status: Menunggu UI 'Catch / Capture the ...'")
end

local function dumpNetAndGuiStructure()
    local lines = { "=== JOYTRIBE ALAM VOICE GUI & REMOTE DUMP ===" }
    for _, sg in ipairs(PlayerGui:GetChildren()) do
        if sg:IsA("ScreenGui") and sg.Enabled then
            table.insert(lines, "\n[ScreenGui] " .. sg.Name)
            for _, d in ipairs(sg:GetDescendants()) do
                if d:IsA("TextLabel") or d:IsA("TextButton") then
                    if d.Text ~= "" then
                        table.insert(lines, string.format("  %s (%s): Text='%s' Visible=%s", d:GetFullName(), d.ClassName, d.Text, tostring(d.Visible)))
                    end
                elseif d:IsA("ImageButton") then
                    table.insert(lines, string.format("  %s (ImageButton): Color=%s Visible=%s", d:GetFullName(), tostring(d.BackgroundColor3), tostring(d.Visible)))
                end
            end
        end
    end

    local text = table.concat(lines, "\n")
    if typeof(setclipboard) == "function" then
        setclipboard(text)
        return true, "Struktur GUI tersalin ke Clipboard!"
    end
    return false, "Clipboard tidak tersedia"
end

-- Alam Voice Gear & Economy Remotes
local avHooks = {
    snowballController = nil,
    snowballToolMod = nil,
    pisangToolMod = nil,
    pisangPlaceRF = nil,
    pisangAntiSlipRF = nil,
    snowballThrowRF = nil,
    economyGetSnapshotRF = nil,
    economySellAnimalsRF = nil,
    holdingClick = false,
    lastGearFire = 0,
    isSelling = false,
}

local function initAlamVoiceServices()
    local packages = ReplicatedStorage:FindFirstChild("Packages")
    local knit = packages and packages:FindFirstChild("Knit")
    local services = knit and knit:FindFirstChild("Services")
    if not services then
        return false
    end

    local pisangSvc = services:FindFirstChild("PisangService")
    local snowballSvc = services:FindFirstChild("SnowballService")
    local economySvc = services:FindFirstChild("EconomyService")

    if pisangSvc and pisangSvc:FindFirstChild("RF") then
        avHooks.pisangPlaceRF = pisangSvc.RF:FindFirstChild("Place")
        avHooks.pisangAntiSlipRF = pisangSvc.RF:FindFirstChild("SetAntiSlip")
    end
    if snowballSvc and snowballSvc:FindFirstChild("RF") then
        avHooks.snowballThrowRF = snowballSvc.RF:FindFirstChild("Throw")
    end
    if economySvc and economySvc:FindFirstChild("RF") then
        avHooks.economyGetSnapshotRF = economySvc.RF:FindFirstChild("GetSnapshot")
        avHooks.economySellAnimalsRF = economySvc.RF:FindFirstChild("SellAnimals")
    end

    local playerScripts = LocalPlayer:FindFirstChild("PlayerScripts")
    if playerScripts then
        local sbCtrlMod = playerScripts:FindFirstChild("Controllers")
            and playerScripts.Controllers:FindFirstChild("Tools")
            and playerScripts.Controllers.Tools:FindFirstChild("SnowballController")
        local sbToolMod = playerScripts:FindFirstChild("Tools")
            and playerScripts.Tools:FindFirstChild("Snowball")
        local psToolMod = playerScripts:FindFirstChild("Tools")
            and playerScripts.Tools:FindFirstChild("Pisang")

        if sbCtrlMod and not avHooks.snowballController then
            local ok, mod = pcall(require, sbCtrlMod)
            if ok and type(mod) == "table" then
                avHooks.snowballController = mod
            end
        end
        if sbToolMod and not avHooks.snowballToolMod then
            local ok, mod = pcall(require, sbToolMod)
            if ok and type(mod) == "table" then
                avHooks.snowballToolMod = mod
            end
        end
        if psToolMod and not avHooks.pisangToolMod then
            local ok, mod = pcall(require, psToolMod)
            if ok and type(mod) == "table" then
                avHooks.pisangToolMod = mod
            end
        end
    end

    return true
end

local function sellAllAnimalsRemote(silent)
    if avHooks.isSelling then
        return
    end
    initAlamVoiceServices()
    if not avHooks.economyGetSnapshotRF or not avHooks.economySellAnimalsRF then
        if not silent then
            notify("EconomyService tidak ditemukan di map ini")
        end
        return
    end

    avHooks.isSelling = true
    task.spawn(function()
        local okSnap, snap = pcall(function()
            return avHooks.economyGetSnapshotRF:InvokeServer()
        end)
        if not okSnap or type(snap) ~= "table" then
            avHooks.isSelling = false
            if not silent then
                notify("Gagal mengambil snapshot inventaris")
            end
            return
        end

        local animals = snap.Animals or snap.animals or snap.Inventory or snap
        local sellMap = {}
        local count = 0

        if type(animals) == "table" then
            for k, v in pairs(animals) do
                if type(v) == "number" and v > 0 then
                    sellMap[k] = v
                    count += v
                elseif type(v) == "table" then
                    local id = v.Id or v.id or v.Name or v.name or k
                    local qty = v.Count or v.count or v.Amount or v.amount or 1
                    if id and type(qty) == "number" and qty > 0 then
                        sellMap[id] = (sellMap[id] or 0) + qty
                        count += qty
                    end
                end
            end
        end

        if count > 0 then
            local okSell = pcall(function()
                avHooks.economySellAnimalsRF:InvokeServer(sellMap)
            end)
            if okSell and not silent then
                notify("Berhasil menjual " .. tostring(count) .. " hewan!")
            end
        elseif not silent then
            notify("Tidak ada hewan untuk dijual")
        end

        avHooks.isSelling = false
    end)
end

local COOLDOWN_FIELD_KEYS = {
    "_onCooldown", "onCooldown", "_cooldown", "cooldown",
    "_throwing", "throwing", "isThrowing", "_busy", "busy",
    "_debounce", "debounce", "_active", "active", "_locked",
}

local TIMESTAMP_FIELD_KEYS = {
    "_lastThrow", "lastThrow", "_lastUse", "lastUse",
    "_cooldownUntil", "cooldownUntil", "_nextThrow", "nextThrow",
    "_nextUse", "nextUse", "_lastPlace", "lastPlace",
}

local function resetControllerCooldownFields(tbl)
    if type(tbl) ~= "table" then
        return
    end
    for _, key in ipairs(COOLDOWN_FIELD_KEYS) do
        if tbl[key] == true then
            tbl[key] = false
        end
    end
    for _, key in ipairs(TIMESTAMP_FIELD_KEYS) do
        if type(tbl[key]) == "number" and tbl[key] > 0 then
            tbl[key] = 0
        end
    end
end

local function setGearBypass(enabled)
    initAlamVoiceServices()
    state.gearBypass = enabled
    if enabled then
        resetControllerCooldownFields(avHooks.snowballController)
        resetControllerCooldownFields(avHooks.snowballToolMod)
        resetControllerCooldownFields(avHooks.pisangToolMod)
        notify("Gear Bypass ON (Pisang & Snowball)")
    end
    return true
end

local function setAntiSlip(enabled)
    initAlamVoiceServices()
    state.antiSlip = enabled
    if avHooks.pisangAntiSlipRF then
        task.spawn(function()
            pcall(function()
                avHooks.pisangAntiSlipRF:InvokeServer(enabled)
            end)
        end)
    end
    return true
end

local function getEquippedGearName()
    local attr = LocalPlayer:GetAttribute("EquippedTool")
    if type(attr) == "string" and attr ~= "" then
        return attr
    end
    local char = LocalPlayer.Character
    local tool = char and char:FindFirstChildOfClass("Tool")
    return tool and tool.Name or nil
end

local function maintainGearVisualAndReadyState()
    resetControllerCooldownFields(avHooks.snowballController)
    resetControllerCooldownFields(avHooks.snowballToolMod)
    resetControllerCooldownFields(avHooks.pisangToolMod)

    if not CONFIG.AlamVoice.KeepSnowballInHand then
        return
    end
    local char = LocalPlayer.Character
    if not char then
        return
    end
    local tool = char:FindFirstChild("Snowball") or char:FindFirstChildOfClass("Tool")
    if tool and (tool.Name == "Snowball" or getEquippedGearName() == "Snowball") then
        tool.Enabled = true
        for _, inst in ipairs(tool:GetDescendants()) do
            if inst:IsA("BasePart") then
                if inst.Name == "Handle" and inst.Transparency ~= 0 then
                    inst.Transparency = 0
                elseif inst.Transparency > 0 and inst.Transparency < 1 then
                    inst.Transparency = 0
                end
            end
        end
    end
end

local function fireEquippedGearDirect()
    local char = LocalPlayer.Character
    local root = getCharacterParts(char)
    if not root then
        return
    end

    local gear = getEquippedGearName()
    if gear == "Snowball" and avHooks.snowballThrowRF then
        local tool = char and (char:FindFirstChild("Snowball") or char:FindFirstChildOfClass("Tool"))
        if tool then
            tool.Enabled = true
            pcall(function() tool:Activate() end)
        end
        task.spawn(function()
            local mouse = LocalPlayer:GetMouse()
            local targetPos = (mouse and mouse.Hit and mouse.Hit.Position)
                or (root.Position + root.CFrame.LookVector * 45)
            local originPos = root.Position + Vector3.new(0, 1.5, 0)
            local dir = targetPos - originPos
            local unitDir = dir.Magnitude > 0.01 and dir.Unit or root.CFrame.LookVector
            pcall(function()
                avHooks.snowballThrowRF:InvokeServer(targetPos, unitDir)
            end)
        end)
    elseif gear == "Pisang" and avHooks.pisangPlaceRF then
        local tool = char and (char:FindFirstChild("Pisang") or char:FindFirstChildOfClass("Tool"))
        if tool then
            tool.Enabled = true
            pcall(function() tool:Activate() end)
        end
        task.spawn(function()
            pcall(function()
                avHooks.pisangPlaceRF:InvokeServer(root.CFrame * CFrame.new(0, -2.5, -2))
            end)
        end)
    end
end

track(UserInputService.InputBegan:Connect(function(input, gameProcessed)
    if gameProcessed then
        return
    end
    if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
        avHooks.holdingClick = true
        if state.gearBypass then
            maintainGearVisualAndReadyState()
            avHooks.lastGearFire = os.clock()
            fireEquippedGearDirect()
        end
    end
end))

track(UserInputService.InputEnded:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
        avHooks.holdingClick = false
    end
end))

-- ---------------------------------------------------------------------------
-- Grandmaster Chess AI: Constants, Zobrist Hashing, PST & Opening Book
-- ---------------------------------------------------------------------------
local PIECE_VALUES = {
    p = 100,
    n = 320,
    b = 335,
    r = 500,
    q = 920,
    k = 20000,
}

local PHASE_WEIGHTS = {
    p = 0,
    n = 1,
    b = 1,
    r = 2,
    q = 4,
    k = 0,
}

local PROMO_CODE_TO_ID = {
    q = "RATU",
    n = "KUDA",
    r = "BENTENG",
    b = "GAJAH",
}

local PST_PAWN = {
    {  0,   0,   0,   0,   0,   0,   0,   0 },
    {  6,  10,  10, -20, -20,  10,  10,   6 },
    {  5,  -5, -10,   0,   0, -10,  -5,   5 },
    {  0,   0,   0,  24,  24,   0,   0,   0 },
    {  6,   6,  12,  28,  28,  12,   6,   6 },
    { 12,  14,  22,  34,  34,  22,  14,  12 },
    { 50,  50,  50,  50,  50,  50,  50,  50 },
    {  0,   0,   0,   0,   0,   0,   0,   0 },
}

local PST_KNIGHT = {
    { -50, -40, -30, -30, -30, -30, -40, -50 },
    { -40, -20,   0,   4,   4,   0, -20, -40 },
    { -30,   4,  12,  16,  16,  12,   4, -30 },
    { -30,   2,  16,  22,  22,  16,   2, -30 },
    { -30,   4,  16,  22,  22,  16,   4, -30 },
    { -30,   2,  12,  16,  16,  12,   2, -30 },
    { -40, -20,   0,   2,   2,   0, -20, -40 },
    { -50, -40, -30, -30, -30, -30, -40, -50 },
}

local PST_BISHOP = {
    { -20, -10, -10, -10, -10, -10, -10, -20 },
    { -10,   4,   0,   0,   0,   0,   4, -10 },
    { -10,   8,   8,  10,  10,   8,   8, -10 },
    { -10,   2,  10,  12,  12,  10,   2, -10 },
    { -10,   4,  10,  12,  12,  10,   4, -10 },
    { -10,  10,  10,  10,  10,  10,  10, -10 },
    { -10,   4,   0,   0,   0,   0,   4, -10 },
    { -20, -10, -10, -10, -10, -10, -10, -20 },
}

local PST_ROOK = {
    {  0,   0,   4,   8,   8,   4,   0,   0 },
    { -5,   0,   0,   0,   0,   0,   0,  -5 },
    { -5,   0,   0,   0,   0,   0,   0,  -5 },
    { -5,   0,   0,   0,   0,   0,   0,  -5 },
    { -5,   0,   0,   0,   0,   0,   0,  -5 },
    { -5,   0,   0,   0,   0,   0,   0,  -5 },
    {  6,  12,  12,  12,  12,  12,  12,   6 },
    {  0,   0,   0,   2,   2,   0,   0,   0 },
}

local PST_QUEEN = {
    { -20, -10, -10,  -5,  -5, -10, -10, -20 },
    { -10,   0,   4,   0,   0,   0,   0, -10 },
    { -10,   4,   6,   6,   6,   6,   0, -10 },
    {  -5,   0,   6,   6,   6,   6,   0,  -5 },
    {   0,   0,   6,   6,   6,   6,   0,  -5 },
    { -10,   6,   6,   6,   6,   6,   0, -10 },
    { -10,   0,   6,   0,   0,   0,   0, -10 },
    { -20, -10, -10,  -5,  -5, -10, -10, -20 },
}

local PST_KING_MG = {
    {  20,  32,  12,   0,   0,  12,  32,  20 },
    {  20,  22,   0,   0,   0,   0,  22,  20 },
    { -10, -20, -20, -20, -20, -20, -20, -10 },
    { -20, -30, -30, -40, -40, -30, -30, -20 },
    { -30, -40, -40, -50, -50, -40, -40, -30 },
    { -30, -40, -40, -50, -50, -40, -40, -30 },
    { -30, -40, -40, -50, -50, -40, -40, -30 },
    { -30, -40, -40, -50, -50, -40, -40, -30 },
}

local PST_KING_EG = {
    { -50, -35, -25, -20, -20, -25, -35, -50 },
    { -30, -15,  -5,   0,   0,  -5, -15, -30 },
    { -25,  -5,  15,  22,  22,  15,  -5, -25 },
    { -20,   0,  22,  30,  30,  22,   0, -20 },
    { -20,   0,  22,  30,  30,  22,   0, -20 },
    { -25,  -5,  15,  22,  22,  15,  -5, -25 },
    { -30, -15,  -5,   0,   0,  -5, -15, -30 },
    { -50, -35, -25, -20, -20, -25, -35, -50 },
}

local PST_BY_LOWER = {
    p = PST_PAWN,
    n = PST_KNIGHT,
    b = PST_BISHOP,
    r = PST_ROOK,
    q = PST_QUEEN,
}

local KNIGHT_OFFS = {
    { -2, -1 }, { -2, 1 }, { -1, -2 }, { -1, 2 },
    {  1, -2 }, {  1, 2 }, {  2, -1 }, {  2, 1 },
}

local BISHOP_DIRS = { { -1, -1 }, { -1, 1 }, { 1, -1 }, { 1, 1 } }
local ROOK_DIRS   = { { -1,  0 }, {  1, 0 }, { 0, -1 }, { 0, 1 } }
local QUEEN_DIRS  = {
    { -1, -1 }, { -1, 1 }, { 1, -1 }, { 1, 1 },
    { -1,  0 }, {  1, 0 }, { 0, -1 }, { 0, 1 },
}
local KING_OFFS   = QUEEN_DIRS

local function sqToFileRank(sq1)
    local idx0 = sq1 - 1
    return idx0 % 8, math.floor(idx0 / 8) + 1
end

local function frToSq1(file0, rank1)
    return (rank1 - 1) * 8 + file0 + 1
end

local function sqToAlgebraic(sq1)
    local fl, rk = sqToFileRank(sq1)
    return string.char(97 + fl) .. tostring(rk)
end

local function getPieceColor(p)
    if p == "." or p == nil then
        return nil
    end
    return (p >= "A" and p <= "Z") and "w" or "b"
end

-- 53-bit Zobrist Keys (deterministic PRNG)
local ZOBRIST_PIECES = {}
local ZOBRIST_CASTLE = {}
local ZOBRIST_EP = {}
local ZOBRIST_TURN = 0

do
    local seed = 0x5A17C9B3
    local function nextRand53()
        seed = (seed * 1664525 + 1013904223) % 4294967296
        local hi = seed % 2097152 -- 21-bit
        seed = (seed * 1664525 + 1013904223) % 4294967296
        local lo = seed           -- 32-bit
        return hi * 4294967296 + lo
    end

    local pieceChars = { "P", "N", "B", "R", "Q", "K", "p", "n", "b", "r", "q", "k" }
    for _, pc in ipairs(pieceChars) do
        local tbl = table.create(64, 0)
        for sq = 1, 64 do
            tbl[sq] = nextRand53()
        end
        ZOBRIST_PIECES[pc] = tbl
    end
    for mask = 0, 15 do
        ZOBRIST_CASTLE[mask] = nextRand53()
    end
    for sq = 0, 64 do
        ZOBRIST_EP[sq] = nextRand53()
    end
    ZOBRIST_TURN = nextRand53()
end

-- Opening Book (Gambit & Solid Master Lines)
local OPENING_BOOK_AGGRESSIVE = {
    ["w:RNBQKBNRPPPPPPPP................................pppppppprnbqkbnr"] = {
        { fromSq = 13, toSq = 29, name = "King's Pawn (e4)" },
        { fromSq = 12, toSq = 28, name = "Queen's Pawn (d4)" },
    },
    ["b:RNBQKBNRPPPP.PPP............P...................pppppppprnbqkbnr"] = {
        { fromSq = 51, toSq = 35, name = "Sicilian Defense (c5)" },
        { fromSq = 53, toSq = 37, name = "Open Game (e5)" },
        { fromSq = 53, toSq = 45, name = "French Defense (e6)" },
    },
    ["b:RNBQKBNRPPP.PPPP...........P....................pppppppprnbqkbnr"] = {
        { fromSq = 63, toSq = 46, name = "King's Indian / Grunfeld (Nf6)" },
        { fromSq = 52, toSq = 36, name = "Queen's Gambit Declined (d5)" },
    },
    ["w:RNBQKBNRPPPP.PPP............P.......p...........pppp.ppprnbqkbnr"] = {
        { fromSq = 7,  toSq = 22, name = "King's Knight (Nf3)" },
        { fromSq = 14, toSq = 30, name = "King's Gambit (f4)" },
        { fromSq = 6,  toSq = 27, name = "Italian / Bishop's Opening (Bc4)" },
    },
    ["w:RNBQKBNRPPPP.PPP............P.....p.............pp.ppppprnbqkbnr"] = {
        { fromSq = 7,  toSq = 22, name = "Open Sicilian (Nf3)" },
        { fromSq = 12, toSq = 28, name = "Smith-Morra Gambit (d4)" },
    },
    ["w:RNBQKBNRPPP.PPPP...........P.......p............ppp.pppprnbqkbnr"] = {
        { fromSq = 11, toSq = 27, name = "Queen's Gambit (c4)" },
    },
    ["b:RNBQKB.RPPPP.PPP.....N......P.......p...........pppp.ppprnbqkbnr"] = {
        { fromSq = 58, toSq = 43, name = "Ruy Lopez / Italian (Nc6)" },
        { fromSq = 63, toSq = 46, name = "Petrov Defense (Nf6)" },
    },
    ["w:RNBQKB.RPPPP.PPP.....N......P.......p.....n.....pppp.pppr.bqkbnr"] = {
        { fromSq = 6,  toSq = 34, name = "Ruy Lopez (Bb5)" },
        { fromSq = 6,  toSq = 27, name = "Italian Game (Bc4)" },
        { fromSq = 12, toSq = 28, name = "Scotch Game (d4)" },
    },
}

local OPENING_BOOK_SOLID = {
    ["w:RNBQKBNRPPPPPPPP................................pppppppprnbqkbnr"] = {
        { fromSq = 12, toSq = 28, name = "Queen's Pawn (d4)" },
        { fromSq = 13, toSq = 29, name = "King's Pawn (e4)" },
    },
    ["b:RNBQKBNRPPPP.PPP............P...................pppppppprnbqkbnr"] = {
        { fromSq = 53, toSq = 37, name = "Classical e5" },
        { fromSq = 51, toSq = 43, name = "Caro-Kann Defense (c6)" },
    },
    ["b:RNBQKBNRPPP.PPPP...........P....................pppppppprnbqkbnr"] = {
        { fromSq = 52, toSq = 36, name = "Classical d5" },
        { fromSq = 63, toSq = 46, name = "Nimzo / QGD (Nf6)" },
    },
    ["w:RNBQKBNRPPP.PPPP...........P.......p............ppp.pppprnbqkbnr"] = {
        { fromSq = 11, toSq = 27, name = "Queen's Gambit (c4)" },
        { fromSq = 7,  toSq = 22, name = "London / Nf3 System" },
    },
    ["w:RNBQKB.RPPPP.PPP.....N......P.......p.....n.....pppp.pppr.bqkbnr"] = {
        { fromSq = 6,  toSq = 34, name = "Ruy Lopez (Bb5)" },
        { fromSq = 6,  toSq = 27, name = "Giuoco Piano (Bc4)" },
    },
}

-- ---------------------------------------------------------------------------
-- Make / Unmake Board Representation + Attack Detection + SEE
-- ---------------------------------------------------------------------------
local CASTLE_REVOKE_MASK = table.create(64, 15)
CASTLE_REVOKE_MASK[5]  = bit32.band(15, bit32.bnot(3))  -- e1: revoke K & Q
CASTLE_REVOKE_MASK[8]  = bit32.band(15, bit32.bnot(1))  -- h1: revoke K
CASTLE_REVOKE_MASK[1]  = bit32.band(15, bit32.bnot(2))  -- a1: revoke Q
CASTLE_REVOKE_MASK[61] = bit32.band(15, bit32.bnot(12)) -- e8: revoke k & q
CASTLE_REVOKE_MASK[64] = bit32.band(15, bit32.bnot(4))  -- h8: revoke k
CASTLE_REVOKE_MASK[57] = bit32.band(15, bit32.bnot(8))  -- a8: revoke q

local function parseCastleMask(castleStr)
    local mask = 0
    if type(castleStr) == "string" then
        if string.find(castleStr, "K", 1, true) then mask = bit32.bor(mask, 1) end
        if string.find(castleStr, "Q", 1, true) then mask = bit32.bor(mask, 2) end
        if string.find(castleStr, "k", 1, true) then mask = bit32.bor(mask, 4) end
        if string.find(castleStr, "q", 1, true) then mask = bit32.bor(mask, 8) end
    end
    return mask
end

local function createBoardState(boardStr, turnColor, castleStr, epSq)
    local grid = table.create(64, ".")
    local wKingSq, bKingSq = 5, 61
    for sq = 1, 64 do
        local ch = string.sub(boardStr, sq, sq)
        if ch == "" or ch == " " then
            ch = "."
        end
        grid[sq] = ch
        if ch == "K" then
            wKingSq = sq
        elseif ch == "k" then
            bKingSq = sq
        end
    end

    local castleMask = parseCastleMask(castleStr)
    local ep = (type(epSq) == "number" and epSq >= 1 and epSq <= 64) and epSq or 0

    local undoStack = table.create(64)
    for i = 1, 64 do
        undoStack[i] = {
            movedPiece = ".",
            capturedPiece = ".",
            capturedSq = 0,
            castleMask = 0,
            epSq = 0,
            wKingSq = 5,
            bKingSq = 61,
        }
    end

    return {
        grid = grid,
        turn = turnColor,
        castleMask = castleMask,
        epSq = ep,
        wKingSq = wKingSq,
        bKingSq = bKingSq,
        plyIdx = 0,
        undoStack = undoStack,
    }
end

local function getBoardHash(st)
    local grid = st.grid
    local h = (st.turn == "b") and ZOBRIST_TURN or 0
    for sq = 1, 64 do
        local p = grid[sq]
        if p ~= "." then
            local zTbl = ZOBRIST_PIECES[p]
            if zTbl then
                h = bit32.bxor(h, zTbl[sq])
            end
        end
    end
    h = bit32.bxor(h, ZOBRIST_CASTLE[st.castleMask] or 0)
    h = bit32.bxor(h, ZOBRIST_EP[st.epSq] or 0)
    return h
end

local function makeMove(st, mv)
    st.plyIdx += 1
    local u = st.undoStack[st.plyIdx]
    local grid = st.grid
    local fromSq = mv.fromSq
    local toSq = mv.toSq
    local moved = grid[fromSq]

    u.movedPiece = moved
    u.castleMask = st.castleMask
    u.epSq = st.epSq
    u.wKingSq = st.wKingSq
    u.bKingSq = st.bKingSq

    if mv.epCaptureSq then
        u.capturedSq = mv.epCaptureSq
        u.capturedPiece = grid[mv.epCaptureSq]
        grid[mv.epCaptureSq] = "."
    else
        u.capturedSq = toSq
        u.capturedPiece = grid[toSq]
    end

    grid[fromSq] = "."
    if mv.promo then
        grid[toSq] = (st.turn == "w") and string.upper(mv.promo) or string.lower(mv.promo)
    else
        grid[toSq] = moved
    end

    if mv.rookFromSq then
        grid[mv.rookToSq] = grid[mv.rookFromSq]
        grid[mv.rookFromSq] = "."
    end

    if moved == "K" then
        st.wKingSq = toSq
    elseif moved == "k" then
        st.bKingSq = toSq
    end

    st.castleMask = bit32.band(st.castleMask, CASTLE_REVOKE_MASK[fromSq], CASTLE_REVOKE_MASK[toSq])
    st.epSq = mv.doublePawnEpSq or 0
    st.turn = (st.turn == "w") and "b" or "w"
end

local function unmakeMove(st, mv)
    local u = st.undoStack[st.plyIdx]
    st.plyIdx -= 1
    local grid = st.grid

    st.turn = (st.turn == "w") and "b" or "w"
    st.castleMask = u.castleMask
    st.epSq = u.epSq
    st.wKingSq = u.wKingSq
    st.bKingSq = u.bKingSq

    if mv.rookFromSq then
        grid[mv.rookFromSq] = grid[mv.rookToSq]
        grid[mv.rookToSq] = "."
    end

    grid[mv.fromSq] = u.movedPiece
    if mv.epCaptureSq then
        grid[mv.toSq] = "."
        grid[mv.epCaptureSq] = u.capturedPiece
    else
        grid[mv.toSq] = u.capturedPiece
    end
end

local function makeNullMove(st)
    st.plyIdx += 1
    local u = st.undoStack[st.plyIdx]
    u.epSq = st.epSq
    st.epSq = 0
    st.turn = (st.turn == "w") and "b" or "w"
end

local function unmakeNullMove(st)
    local u = st.undoStack[st.plyIdx]
    st.plyIdx -= 1
    st.epSq = u.epSq
    st.turn = (st.turn == "w") and "b" or "w"
end

local function isSquareAttacked(grid, targetRk, targetFl, byColor)
    local isWhiteAtt = (byColor == "w")
    local pawnChar   = isWhiteAtt and "P" or "p"
    local knightChar = isWhiteAtt and "N" or "n"
    local bishopChar = isWhiteAtt and "B" or "b"
    local rookChar   = isWhiteAtt and "R" or "r"
    local queenChar  = isWhiteAtt and "Q" or "q"
    local kingChar   = isWhiteAtt and "K" or "k"

    local pawnSrcRk = isWhiteAtt and (targetRk - 1) or (targetRk + 1)
    if pawnSrcRk >= 1 and pawnSrcRk <= 8 then
        if targetFl > 0 and grid[frToSq1(targetFl - 1, pawnSrcRk)] == pawnChar then
            return true
        end
        if targetFl < 7 and grid[frToSq1(targetFl + 1, pawnSrcRk)] == pawnChar then
            return true
        end
    end

    for _, off in ipairs(KNIGHT_OFFS) do
        local nrk, nfl = targetRk + off[1], targetFl + off[2]
        if nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 then
            if grid[frToSq1(nfl, nrk)] == knightChar then
                return true
            end
        end
    end

    for _, off in ipairs(KING_OFFS) do
        local nrk, nfl = targetRk + off[1], targetFl + off[2]
        if nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 then
            if grid[frToSq1(nfl, nrk)] == kingChar then
                return true
            end
        end
    end

    for _, dir in ipairs(BISHOP_DIRS) do
        local nrk, nfl = targetRk + dir[1], targetFl + dir[2]
        while nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 do
            local p = grid[frToSq1(nfl, nrk)]
            if p ~= "." then
                if p == bishopChar or p == queenChar then
                    return true
                end
                break
            end
            nrk += dir[1]
            nfl += dir[2]
        end
    end

    for _, dir in ipairs(ROOK_DIRS) do
        local nrk, nfl = targetRk + dir[1], targetFl + dir[2]
        while nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 do
            local p = grid[frToSq1(nfl, nrk)]
            if p ~= "." then
                if p == rookChar or p == queenChar then
                    return true
                end
                break
            end
            nrk += dir[1]
            nfl += dir[2]
        end
    end

    return false
end

local function isKingInCheckState(st, sideColor)
    local kSq = (sideColor == "w") and st.wKingSq or st.bKingSq
    local kFl, kRk = sqToFileRank(kSq)
    local enemy = (sideColor == "w") and "b" or "w"
    return isSquareAttacked(st.grid, kRk, kFl, enemy)
end

-- Static Exchange Evaluation (SEE)
local seeGain = table.create(32, 0)
local seeSavedSqs = table.create(32, 0)
local seeSavedPcs = table.create(32, ".")

local function getSmallestAttacker(grid, targetRk, targetFl, byColor)
    local isWhite = (byColor == "w")
    local pawnChar   = isWhite and "P" or "p"
    local knightChar = isWhite and "N" or "n"
    local bishopChar = isWhite and "B" or "b"
    local rookChar   = isWhite and "R" or "r"
    local queenChar  = isWhite and "Q" or "q"
    local kingChar   = isWhite and "K" or "k"

    local pawnSrcRk = isWhite and (targetRk - 1) or (targetRk + 1)
    if pawnSrcRk >= 1 and pawnSrcRk <= 8 then
        if targetFl > 0 then
            local sq = frToSq1(targetFl - 1, pawnSrcRk)
            if grid[sq] == pawnChar then return sq, PIECE_VALUES.p end
        end
        if targetFl < 7 then
            local sq = frToSq1(targetFl + 1, pawnSrcRk)
            if grid[sq] == pawnChar then return sq, PIECE_VALUES.p end
        end
    end

    for _, off in ipairs(KNIGHT_OFFS) do
        local nrk, nfl = targetRk + off[1], targetFl + off[2]
        if nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 then
            local sq = frToSq1(nfl, nrk)
            if grid[sq] == knightChar then return sq, PIECE_VALUES.n end
        end
    end

    for _, dir in ipairs(BISHOP_DIRS) do
        local nrk, nfl = targetRk + dir[1], targetFl + dir[2]
        while nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 do
            local sq = frToSq1(nfl, nrk)
            local p = grid[sq]
            if p ~= "." then
                if p == bishopChar then return sq, PIECE_VALUES.b end
                break
            end
            nrk += dir[1]
            nfl += dir[2]
        end
    end

    for _, dir in ipairs(ROOK_DIRS) do
        local nrk, nfl = targetRk + dir[1], targetFl + dir[2]
        while nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 do
            local sq = frToSq1(nfl, nrk)
            local p = grid[sq]
            if p ~= "." then
                if p == rookChar then return sq, PIECE_VALUES.r end
                break
            end
            nrk += dir[1]
            nfl += dir[2]
        end
    end

    for _, dir in ipairs(QUEEN_DIRS) do
        local nrk, nfl = targetRk + dir[1], targetFl + dir[2]
        while nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 do
            local sq = frToSq1(nfl, nrk)
            local p = grid[sq]
            if p ~= "." then
                if p == queenChar then return sq, PIECE_VALUES.q end
                break
            end
            nrk += dir[1]
            nfl += dir[2]
        end
    end

    for _, off in ipairs(KING_OFFS) do
        local nrk, nfl = targetRk + off[1], targetFl + off[2]
        if nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 then
            local sq = frToSq1(nfl, nrk)
            if grid[sq] == kingChar then return sq, PIECE_VALUES.k end
        end
    end

    return nil, 0
end

local function evaluateSEE(st, mv)
    local grid = st.grid
    local capPiece = mv.epCaptureSq and grid[mv.epCaptureSq] or grid[mv.toSq]
    if capPiece == "." then
        return 0
    end

    local tfl, trk = sqToFileRank(mv.toSq)
    local d = 1
    seeGain[1] = PIECE_VALUES[string.lower(capPiece)] or 0
    if mv.promo then
        seeGain[1] += (PIECE_VALUES[string.lower(mv.promo)] or 0) - PIECE_VALUES.p
    end

    local attPiece = mv.promo or grid[mv.fromSq]
    local attVal = PIECE_VALUES[string.lower(attPiece)] or 0

    local savedCount = 1
    seeSavedSqs[1] = mv.fromSq
    seeSavedPcs[1] = grid[mv.fromSq]
    grid[mv.fromSq] = "."

    if mv.epCaptureSq then
        savedCount += 1
        seeSavedSqs[savedCount] = mv.epCaptureSq
        seeSavedPcs[savedCount] = grid[mv.epCaptureSq]
        grid[mv.epCaptureSq] = "."
    end

    local side = (st.turn == "w") and "b" or "w"

    while d < 30 do
        local attSq, nextAttVal = getSmallestAttacker(grid, trk, tfl, side)
        if not attSq then
            break
        end
        d += 1
        seeGain[d] = attVal - seeGain[d - 1]
        if math.max(-seeGain[d - 1], seeGain[d]) < 0 then
            break
        end
        attVal = nextAttVal
        savedCount += 1
        seeSavedSqs[savedCount] = attSq
        seeSavedPcs[savedCount] = grid[attSq]
        grid[attSq] = "."
        side = (side == "w") and "b" or "w"
    end

    for i = savedCount, 1, -1 do
        grid[seeSavedSqs[i]] = seeSavedPcs[i]
    end

    while d > 1 do
        d -= 1
        seeGain[d] = -math.max(-seeGain[d], seeGain[d + 1])
    end

    return seeGain[1]
end
-- ---------------------------------------------------------------------------
-- Zero-Allocation Pseudo-Legal & Strictly-Legal Move Generator
-- ---------------------------------------------------------------------------
local PROMO_PIECES = { "q", "n", "r", "b" }

local function generatePseudoMoves(st, capturesOnly)
    local grid = st.grid
    local turnColor = st.turn
    local castleMask = st.castleMask
    local epSq = st.epSq
    local enemyColor = (turnColor == "w") and "b" or "w"
    local moves = {}

    local function pushMove(mv)
        local cap = grid[mv.toSq]
        local isCapture = (cap ~= ".") or (mv.epCaptureSq ~= nil)
        if capturesOnly and not isCapture and not mv.promo then
            return
        end
        mv.isCapture = isCapture

        local score = 0
        if isCapture then
            local seeVal = evaluateSEE(st, mv)
            mv.see = seeVal
            if seeVal >= 0 then
                score += 100000 + seeVal * 10
            else
                score += 10000 + seeVal
            end
        end

        if mv.promo then
            if mv.promo == "q" then
                score += 90000
            elseif mv.promo == "n" then
                score += 65000
            else
                score += 20000
            end
        end

        if not isCapture and not mv.promo then
            local hk = mv.fromSq * 64 + mv.toSq
            score += (chess.history[hk] or 0)
        end

        mv.order = score
        table.insert(moves, mv)
    end

    for sq = 1, 64 do
        local p = grid[sq]
        if getPieceColor(p) == turnColor then
            local fl, rk = sqToFileRank(sq)
            local low = string.lower(p)

            if low == "p" then
                local dir = (turnColor == "w") and 1 or -1
                local startRk = (turnColor == "w") and 2 or 7
                local promoRk = (turnColor == "w") and 8 or 1
                local nrk = rk + dir

                if nrk >= 1 and nrk <= 8 then
                    local fwdSq = frToSq1(fl, nrk)
                    if grid[fwdSq] == "." then
                        if nrk == promoRk then
                            for _, pr in ipairs(PROMO_PIECES) do
                                pushMove({ fromSq = sq, toSq = fwdSq, promo = pr })
                            end
                        else
                            pushMove({ fromSq = sq, toSq = fwdSq })
                        end

                        if not capturesOnly and rk == startRk then
                            local nrk2 = rk + dir * 2
                            local fwd2Sq = frToSq1(fl, nrk2)
                            if grid[fwd2Sq] == "." then
                                pushMove({
                                    fromSq = sq,
                                    toSq = fwd2Sq,
                                    doublePawnEpSq = fwdSq,
                                })
                            end
                        end
                    end

                    for _, dfl in ipairs({ -1, 1 }) do
                        local nfl = fl + dfl
                        if nfl >= 0 and nfl <= 7 then
                            local diagSq = frToSq1(nfl, nrk)
                            local targetP = grid[diagSq]
                            if getPieceColor(targetP) == enemyColor then
                                if nrk == promoRk then
                                    for _, pr in ipairs(PROMO_PIECES) do
                                        pushMove({ fromSq = sq, toSq = diagSq, promo = pr })
                                    end
                                else
                                    pushMove({ fromSq = sq, toSq = diagSq })
                                end
                            elseif epSq > 0 and diagSq == epSq then
                                pushMove({
                                    fromSq = sq,
                                    toSq = diagSq,
                                    epCaptureSq = frToSq1(nfl, rk),
                                })
                            end
                        end
                    end
                end
            elseif low == "n" then
                for _, off in ipairs(KNIGHT_OFFS) do
                    local nrk, nfl = rk + off[1], fl + off[2]
                    if nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 then
                        local toSq = frToSq1(nfl, nrk)
                        if getPieceColor(grid[toSq]) ~= turnColor then
                            pushMove({ fromSq = sq, toSq = toSq })
                        end
                    end
                end
            elseif low == "b" or low == "r" or low == "q" then
                local dirs = (low == "b") and BISHOP_DIRS or ((low == "r") and ROOK_DIRS or QUEEN_DIRS)
                for _, dir in ipairs(dirs) do
                    local nrk, nfl = rk + dir[1], fl + dir[2]
                    while nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 do
                        local toSq = frToSq1(nfl, nrk)
                        local col = getPieceColor(grid[toSq])
                        if col == nil then
                            pushMove({ fromSq = sq, toSq = toSq })
                        elseif col == enemyColor then
                            pushMove({ fromSq = sq, toSq = toSq })
                            break
                        else
                            break
                        end
                        nrk += dir[1]
                        nfl += dir[2]
                    end
                end
            elseif low == "k" then
                for _, off in ipairs(KING_OFFS) do
                    local nrk, nfl = rk + off[1], fl + off[2]
                    if nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 then
                        local toSq = frToSq1(nfl, nrk)
                        if getPieceColor(grid[toSq]) ~= turnColor then
                            pushMove({ fromSq = sq, toSq = toSq })
                        end
                    end
                end

                if not capturesOnly then
                    local homeRk = (turnColor == "w") and 1 or 8
                    local rookChar = (turnColor == "w") and "R" or "r"
                    local ksBit = (turnColor == "w") and 1 or 4
                    local qsBit = (turnColor == "w") and 2 or 8
                    local allowKs = bit32.band(castleMask, ksBit) ~= 0
                    local allowQs = bit32.band(castleMask, qsBit) ~= 0

                    if rk == homeRk and fl == 4 and not isSquareAttacked(grid, homeRk, 4, enemyColor) then
                        if allowKs and grid[frToSq1(7, homeRk)] == rookChar
                            and grid[frToSq1(5, homeRk)] == "." and grid[frToSq1(6, homeRk)] == "."
                            and not isSquareAttacked(grid, homeRk, 5, enemyColor)
                            and not isSquareAttacked(grid, homeRk, 6, enemyColor) then
                            pushMove({
                                fromSq = sq,
                                toSq = frToSq1(6, homeRk),
                                rookFromSq = frToSq1(7, homeRk),
                                rookToSq = frToSq1(5, homeRk),
                            })
                        end
                        if allowQs and grid[frToSq1(0, homeRk)] == rookChar
                            and grid[frToSq1(3, homeRk)] == "." and grid[frToSq1(2, homeRk)] == "." and grid[frToSq1(1, homeRk)] == "."
                            and not isSquareAttacked(grid, homeRk, 3, enemyColor)
                            and not isSquareAttacked(grid, homeRk, 2, enemyColor) then
                            pushMove({
                                fromSq = sq,
                                toSq = frToSq1(2, homeRk),
                                rookFromSq = frToSq1(0, homeRk),
                                rookToSq = frToSq1(3, homeRk),
                            })
                        end
                    end
                end
            end
        end
    end

    table.sort(moves, function(a, b)
        return (a.order or 0) > (b.order or 0)
    end)

    return moves
end

local function generateStrictlyLegalMoves(st)
    local side = st.turn
    local pseudo = generatePseudoMoves(st, false)
    local legal = {}
    for _, mv in ipairs(pseudo) do
        makeMove(st, mv)
        if not isKingInCheckState(st, side) then
            table.insert(legal, mv)
        end
        unmakeMove(st, mv)
    end
    return legal
end

-- ---------------------------------------------------------------------------
-- Grandmaster Evaluation (Material, Tapered PST, King Safety, Mobility, Mop-Up)
-- ---------------------------------------------------------------------------
local wPawnsByFile = table.create(8, 0)
local bPawnsByFile = table.create(8, 0)
local wMaxPawnRk = table.create(8, 0)
local bMinPawnRk = table.create(8, 9)

local PASSED_PAWN_BONUS = { 0, 10, 20, 36, 62, 105, 165, 0 }

local function countPieceMobility(grid, sq, low, ownColor)
    local fl, rk = sqToFileRank(sq)
    local count = 0

    if low == "n" then
        for _, off in ipairs(KNIGHT_OFFS) do
            local nrk, nfl = rk + off[1], fl + off[2]
            if nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 then
                if getPieceColor(grid[frToSq1(nfl, nrk)]) ~= ownColor then
                    count += 1
                end
            end
        end
    elseif low == "b" or low == "r" or low == "q" then
        local dirs = (low == "b") and BISHOP_DIRS or ((low == "r") and ROOK_DIRS or QUEEN_DIRS)
        for _, dir in ipairs(dirs) do
            local nrk, nfl = rk + dir[1], fl + dir[2]
            while nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 do
                local col = getPieceColor(grid[frToSq1(nfl, nrk)])
                if col == nil then
                    count += 1
                elseif col ~= ownColor then
                    count += 1
                    break
                else
                    break
                end
                nrk += dir[1]
                nfl += dir[2]
            end
        end
    end

    return count
end

local function evaluateKingZoneDanger(grid, kingSq, defenderColor)
    local attackerColor = (defenderColor == "w") and "b" or "w"
    local kFl, kRk = sqToFileRank(kingSq)
    local danger = 0

    for dr = -1, 1 do
        local nrk = kRk + dr
        if nrk >= 1 and nrk <= 8 then
            for df = -1, 1 do
                local nfl = kFl + df
                if nfl >= 0 and nfl <= 7 and not (dr == 0 and df == 0) then
                    if isSquareAttacked(grid, nrk, nfl, attackerColor) then
                        danger += 14
                    end
                end
            end
        end
    end

    return danger
end

local function evaluateState(st)
    local grid = st.grid
    local whiteMat = 0
    local blackMat = 0
    local whitePos = 0
    local blackPos = 0
    local phase = 0
    local wBishops = 0
    local bBishops = 0
    local wUndeveloped = 0
    local bUndeveloped = 0
    local wQueenMoved = false
    local bQueenMoved = false

    for f = 1, 8 do
        wPawnsByFile[f] = 0
        bPawnsByFile[f] = 0
        wMaxPawnRk[f] = 0
        bMinPawnRk[f] = 9
    end

    for sq = 1, 64 do
        local p = grid[sq]
        if p ~= "." then
            local fl, rk = sqToFileRank(sq)
            local fIdx = fl + 1
            local low = string.lower(p)
            local mat = PIECE_VALUES[low] or 0
            phase += PHASE_WEIGHTS[low] or 0

            if p >= "A" and p <= "Z" then
                if low ~= "k" then
                    whiteMat += mat
                    local pstTbl = PST_BY_LOWER[low]
                    whitePos += (pstTbl and pstTbl[rk][fIdx] or 0)

                    if low == "p" then
                        wPawnsByFile[fIdx] += 1
                        if rk > wMaxPawnRk[fIdx] then wMaxPawnRk[fIdx] = rk end
                    elseif low == "b" then
                        wBishops += 1
                        if rk == 1 and (fl == 2 or fl == 5) then wUndeveloped += 1 end
                        whitePos += countPieceMobility(grid, sq, "b", "w") * 4
                    elseif low == "n" then
                        if rk == 1 and (fl == 1 or fl == 6) then wUndeveloped += 1 end
                        whitePos += countPieceMobility(grid, sq, "n", "w") * 4
                    elseif low == "q" then
                        if sq ~= 4 then wQueenMoved = true end
                        whitePos += countPieceMobility(grid, sq, "q", "w") * 2
                    elseif low == "r" then
                        if rk == 7 then whitePos += 36 end
                        whitePos += countPieceMobility(grid, sq, "r", "w") * 2
                    end
                end
            else
                if low ~= "k" then
                    blackMat += mat
                    local mirrorRk = 9 - rk
                    local pstTbl = PST_BY_LOWER[low]
                    blackPos += (pstTbl and pstTbl[mirrorRk][fIdx] or 0)

                    if low == "p" then
                        bPawnsByFile[fIdx] += 1
                        if rk < bMinPawnRk[fIdx] then bMinPawnRk[fIdx] = rk end
                    elseif low == "b" then
                        bBishops += 1
                        if rk == 8 and (fl == 2 or fl == 5) then bUndeveloped += 1 end
                        blackPos += countPieceMobility(grid, sq, "b", "b") * 4
                    elseif low == "n" then
                        if rk == 8 and (fl == 1 or fl == 6) then bUndeveloped += 1 end
                        blackPos += countPieceMobility(grid, sq, "n", "b") * 4
                    elseif low == "q" then
                        if sq ~= 60 then bQueenMoved = true end
                        blackPos += countPieceMobility(grid, sq, "q", "b") * 2
                    elseif low == "r" then
                        if rk == 2 then blackPos += 36 end
                        blackPos += countPieceMobility(grid, sq, "r", "b") * 2
                    end
                end
            end
        end
    end

    if phase > 24 then phase = 24 end
    local egWeight = 24 - phase

    local wKingSq, bKingSq = st.wKingSq, st.bKingSq
    local wkFl, wkRk = sqToFileRank(wKingSq)
    local bkFl, bkRk = sqToFileRank(bKingSq)

    local wkMg = PST_KING_MG[wkRk][wkFl + 1]
    local wkEg = PST_KING_EG[wkRk][wkFl + 1]
    whitePos += math.floor((wkMg * phase + wkEg * egWeight) / 24)

    local bkMg = PST_KING_MG[9 - bkRk][bkFl + 1]
    local bkEg = PST_KING_EG[9 - bkRk][bkFl + 1]
    blackPos += math.floor((bkMg * phase + bkEg * egWeight) / 24)

    -- Bishop Pair
    if wBishops >= 2 then whitePos += 50 end
    if bBishops >= 2 then blackPos += 50 end

    -- Pembukaan & King Safety Middlegame
    if phase >= 12 then
        if wQueenMoved and wUndeveloped >= 3 then whitePos -= 35 end
        if bQueenMoved and bUndeveloped >= 3 then blackPos -= 35 end
        whitePos -= wUndeveloped * 10
        blackPos -= bUndeveloped * 10

        -- Perisai Pion Raja Putih
        if wkRk <= 2 and (wkFl <= 2 or wkFl >= 5) then
            for df = -1, 1 do
                local sf = wkFl + df
                if sf >= 0 and sf <= 7 then
                    local p2 = grid[frToSq1(sf, 2)]
                    local p3 = grid[frToSq1(sf, 3)]
                    if p2 == "P" then
                        whitePos += 14
                    elseif p3 == "P" then
                        whitePos += 7
                    else
                        whitePos -= 18
                    end
                end
            end
        elseif wkRk == 1 and wkFl >= 3 and wkFl <= 5 then
            whitePos -= 26
        end

        -- Perisai Pion Raja Hitam
        if bkRk >= 7 and (bkFl <= 2 or bkFl >= 5) then
            for df = -1, 1 do
                local sf = bkFl + df
                if sf >= 0 and sf <= 7 then
                    local p7 = grid[frToSq1(sf, 7)]
                    local p6 = grid[frToSq1(sf, 6)]
                    if p7 == "p" then
                        blackPos += 14
                    elseif p6 == "p" then
                        blackPos += 7
                    else
                        blackPos -= 18
                    end
                end
            end
        elseif bkRk == 8 and bkFl >= 3 and bkFl <= 5 then
            blackPos -= 26
        end

        -- Tekanan ke Zona Raja
        whitePos -= math.floor((evaluateKingZoneDanger(grid, wKingSq, "w") * phase) / 24)
        blackPos -= math.floor((evaluateKingZoneDanger(grid, bKingSq, "b") * phase) / 24)
    end

    -- Struktur Pion & Lajur Benteng
    for f = 1, 8 do
        local wp = wPawnsByFile[f]
        local bp = bPawnsByFile[f]
        if wp > 1 then whitePos -= (wp - 1) * 16 end
        if bp > 1 then blackPos -= (bp - 1) * 16 end

        local wHasNeighbor = (f > 1 and wPawnsByFile[f - 1] > 0) or (f < 8 and wPawnsByFile[f + 1] > 0)
        local bHasNeighbor = (f > 1 and bPawnsByFile[f - 1] > 0) or (f < 8 and bPawnsByFile[f + 1] > 0)
        if wp > 0 and not wHasNeighbor then whitePos -= 14 end
        if bp > 0 and not bHasNeighbor then blackPos -= 14 end

        if wp > 0 then
            local rk = wMaxPawnRk[f]
            local blocked = (bMinPawnRk[f] > rk and bMinPawnRk[f] <= 8)
                or (f > 1 and bMinPawnRk[f - 1] > rk and bMinPawnRk[f - 1] <= 8)
                or (f < 8 and bMinPawnRk[f + 1] > rk and bMinPawnRk[f + 1] <= 8)
            if not blocked then
                whitePos += PASSED_PAWN_BONUS[rk] or 0
            end
        end

        if bp > 0 then
            local rk = bMinPawnRk[f]
            local blocked = (wMaxPawnRk[f] < rk and wMaxPawnRk[f] >= 1)
                or (f > 1 and wMaxPawnRk[f - 1] < rk and wMaxPawnRk[f - 1] >= 1)
                or (f < 8 and wMaxPawnRk[f + 1] < rk and wMaxPawnRk[f + 1] >= 1)
            if not blocked then
                blackPos += PASSED_PAWN_BONUS[9 - rk] or 0
            end
        end
    end

    for sq = 1, 64 do
        local p = grid[sq]
        if p == "R" then
            local fl = (sq - 1) % 8 + 1
            if wPawnsByFile[fl] == 0 then
                whitePos += (bPawnsByFile[fl] == 0) and 28 or 14
            end
        elseif p == "r" then
            local fl = (sq - 1) % 8 + 1
            if bPawnsByFile[fl] == 0 then
                blackPos += (wPawnsByFile[fl] == 0) and 28 or 14
            end
        end
    end

    -- Endgame Mop-Up: Sudutkan Raja lawan saat unggul materi jauh
    local matDiff = whiteMat - blackMat
    if phase <= 10 and math.abs(matDiff) >= 250 then
        local kingDist = math.abs(wkFl - bkFl) + math.abs(wkRk - bkRk)
        if matDiff > 0 then
            local enemyCornerDist = math.max(math.abs(bkFl - 3.5), math.abs(bkRk - 3.5))
            whitePos += math.floor(enemyCornerDist * 18 + (14 - kingDist) * 7)
        else
            local enemyCornerDist = math.max(math.abs(wkFl - 3.5), math.abs(wkRk - 3.5))
            blackPos += math.floor(enemyCornerDist * 18 + (14 - kingDist) * 7)
        end
    end

    local totalDiff = (whiteMat + whitePos) - (blackMat + blackPos)
    return (st.turn == "w") and totalDiff or -totalDiff
end

local function hasNonPawnMaterial(st, color)
    local grid = st.grid
    for sq = 1, 64 do
        local p = grid[sq]
        if p ~= "." and getPieceColor(p) == color then
            local low = string.lower(p)
            if low == "n" or low == "b" or low == "r" or low == "q" then
                return true
            end
        end
    end
    return false
end

-- ---------------------------------------------------------------------------
-- PVS + Null-Move Pruning + SEE Quiescence + 1.2ms Time-Slicing
-- ---------------------------------------------------------------------------
local searchDeadline = 0
local searchSliceStart = 0
local searchNodes = 0
local searchAborted = false
local searchCanAbort = false
local searchCanYield = false

local function checkSearchBudget()
    searchNodes += 1
    if (searchNodes % 128) == 0 then
        local now = os.clock()
        if searchCanAbort and now >= searchDeadline then
            searchAborted = true
            return true
        end
        if searchCanYield and (now - searchSliceStart) >= 0.0012 then
            task.wait()
            local afterYield = os.clock()
            searchSliceStart = afterYield
            if searchCanAbort and afterYield >= searchDeadline then
                searchAborted = true
                return true
            end
        end
    end
    return false
end

local function quiesceSearch(st, alpha, beta, qPly)
    if checkSearchBudget() then
        return alpha
    end

    local side = st.turn
    local inCheck = isKingInCheckState(st, side)
    local standPat = -math.huge

    if not inCheck then
        standPat = evaluateState(st)
        if standPat >= beta then
            return beta
        end
        if standPat > alpha then
            alpha = standPat
        end
    end

    if qPly >= 8 then
        return inCheck and evaluateState(st) or standPat
    end

    local moves = generatePseudoMoves(st, not inCheck)
    local legalCount = 0

    for _, mv in ipairs(moves) do
        if not inCheck then
            if (mv.see or 0) < 0 and not mv.promo then
                continue
            end
            if not mv.promo and standPat + (mv.see or 0) + 180 < alpha then
                continue
            end
        end

        makeMove(st, mv)
        if isKingInCheckState(st, side) then
            unmakeMove(st, mv)
            continue
        end

        legalCount += 1
        local score = -quiesceSearch(st, -beta, -alpha, qPly + 1)
        unmakeMove(st, mv)

        if searchAborted then
            return alpha
        end
        if score >= beta then
            return beta
        end
        if score > alpha then
            alpha = score
        end
    end

    if inCheck and legalCount == 0 then
        return -99900 + qPly
    end

    return alpha
end

local function storeTT(key, depth, flag, score, bestFrom, bestTo)
    if chess.ttSize >= 32000 and not chess.tt[key] then
        for k, v in pairs(chess.tt) do
            if v.depth <= 2 then
                chess.tt[k] = nil
                chess.ttSize -= 1
            end
        end
        if chess.ttSize >= 30000 then
            table.clear(chess.tt)
            chess.ttSize = 0
        end
    end

    local entry = chess.tt[key]
    if not entry then
        chess.tt[key] = {
            depth = depth,
            flag = flag,
            score = score,
            bestFrom = bestFrom,
            bestTo = bestTo,
        }
        chess.ttSize += 1
    elseif depth >= entry.depth then
        entry.depth = depth
        entry.flag = flag
        entry.score = score
        entry.bestFrom = bestFrom
        entry.bestTo = bestTo
    end
end

local function negamaxSearch(st, depth, ply, alpha, beta, allowNull)
    if checkSearchBudget() then
        return alpha
    end

    local alphaOrig = alpha
    local ttKey = getBoardHash(st)
    local ttEntry = chess.tt[ttKey]
    if ttEntry and ttEntry.depth >= depth and ply > 0 then
        if ttEntry.flag == 0 then
            return ttEntry.score
        elseif ttEntry.flag == -1 and ttEntry.score > alpha then
            alpha = ttEntry.score
        elseif ttEntry.flag == 1 and ttEntry.score < beta then
            beta = ttEntry.score
        end
        if alpha >= beta then
            return ttEntry.score
        end
    end

    local side = st.turn
    local inCheck = isKingInCheckState(st, side)
    if inCheck and depth < 8 then
        depth += 1
    end

    if depth <= 0 then
        return quiesceSearch(st, alpha, beta, 0)
    end

    if allowNull and not inCheck and ply > 0 and depth >= 3 and hasNonPawnMaterial(st, side) then
        local R = (depth >= 6) and 3 or 2
        makeNullMove(st)
        local nullScore = -negamaxSearch(st, depth - 1 - R, ply + 1, -beta, -beta + 1, false)
        unmakeNullMove(st)
        if searchAborted then
            return alpha
        end
        if nullScore >= beta then
            return beta
        end
    end

    local pseudoMoves = generatePseudoMoves(st, false)
    if #pseudoMoves == 0 then
        return inCheck and (-99999 + ply) or 0
    end

    local k1 = chess.killers1[ply]
    local k2 = chess.killers2[ply]
    local ttFrom = ttEntry and ttEntry.bestFrom
    local ttTo = ttEntry and ttEntry.bestTo

    if ttFrom or k1 or k2 then
        for _, mv in ipairs(pseudoMoves) do
            if ttFrom and mv.fromSq == ttFrom and mv.toSq == ttTo then
                mv.order = 500000
            elseif not mv.isCapture then
                if k1 and mv.fromSq == k1[1] and mv.toSq == k1[2] then
                    mv.order = 85000
                elseif k2 and mv.fromSq == k2[1] and mv.toSq == k2[2] then
                    mv.order = 80000
                end
            end
        end
        table.sort(pseudoMoves, function(a, b)
            return (a.order or 0) > (b.order or 0)
        end)
    end

    local best = -math.huge
    local bestFrom, bestTo = nil, nil
    local legalCount = 0

    for _, mv in ipairs(pseudoMoves) do
        makeMove(st, mv)
        if isKingInCheckState(st, side) then
            unmakeMove(st, mv)
            continue
        end

        legalCount += 1
        local val
        if legalCount == 1 then
            val = -negamaxSearch(st, depth - 1, ply + 1, -beta, -alpha, true)
        else
            local reduction = 0
            if legalCount >= 4 and depth >= 3 and not inCheck and not mv.isCapture and not mv.promo then
                reduction = (legalCount >= 10 and depth >= 5) and 2 or 1
            end

            val = -negamaxSearch(st, depth - 1 - reduction, ply + 1, -alpha - 1, -alpha, true)
            if not searchAborted and val > alpha and reduction > 0 then
                val = -negamaxSearch(st, depth - 1, ply + 1, -alpha - 1, -alpha, true)
            end
            if not searchAborted and val > alpha and val < beta then
                val = -negamaxSearch(st, depth - 1, ply + 1, -beta, -alpha, true)
            end
        end

        unmakeMove(st, mv)

        if searchAborted then
            return best > -math.huge and best or alpha
        end

        if val > best then
            best = val
            bestFrom = mv.fromSq
            bestTo = mv.toSq
        end
        if val > alpha then
            alpha = val
        end
        if alpha >= beta then
            if not mv.isCapture then
                local prevK1 = chess.killers1[ply]
                if not prevK1 or prevK1[1] ~= mv.fromSq or prevK1[2] ~= mv.toSq then
                    chess.killers2[ply] = prevK1
                    chess.killers1[ply] = { mv.fromSq, mv.toSq }
                end
                local hk = mv.fromSq * 64 + mv.toSq
                chess.history[hk] = math.min((chess.history[hk] or 0) + depth * depth * 16, 70000)
            end
            break
        end
    end

    if legalCount == 0 then
        return inCheck and (-99999 + ply) or 0
    end

    local flag = 0
    if best <= alphaOrig then
        flag = 1
    elseif best >= beta then
        flag = -1
    end
    storeTT(ttKey, depth, flag, best, bestFrom, bestTo)

    return best
end

local function lookupOpeningBook(grid, side, legalMoves)
    local style = CONFIG.Chess.OpeningStyle
    if style == "Off (Pure Engine)" then
        return nil
    end

    local book = (style == "Solid / Master") and OPENING_BOOK_SOLID or OPENING_BOOK_AGGRESSIVE
    local posKey = side .. ":" .. table.concat(grid)
    local candidates = book[posKey]
    if not candidates or #candidates == 0 then
        local fallbackBook = (book == OPENING_BOOK_AGGRESSIVE) and OPENING_BOOK_SOLID or OPENING_BOOK_AGGRESSIVE
        candidates = fallbackBook[posKey]
    end
    if not candidates or #candidates == 0 then
        return nil
    end

    local validChoices = {}
    for _, cand in ipairs(candidates) do
        for _, lm in ipairs(legalMoves) do
            if lm.fromSq == cand.fromSq and lm.toSq == cand.toSq then
                table.insert(validChoices, { move = lm, name = cand.name })
                break
            end
        end
    end

    if #validChoices == 0 then
        return nil
    end

    local picked = validChoices[rng:NextInteger(1, #validChoices)]
    local pieceChar = grid[picked.move.fromSq]
    local pieceLetter = (pieceChar and string.lower(pieceChar) ~= "p") and string.upper(pieceChar) or ""
    return {
        fromSq = picked.move.fromSq,
        toSq = picked.move.toSq,
        promo = picked.move.promo,
        score = 45,
        bookName = picked.name,
        notation = string.format("%s%s -> %s [%s]", pieceLetter, sqToAlgebraic(picked.move.fromSq), sqToAlgebraic(picked.move.toSq), picked.name),
    }
end

local function formatMoveNotation(grid, mv, extraTag)
    local pieceChar = grid[mv.fromSq]
    local pieceLetter = (pieceChar and string.lower(pieceChar) ~= "p") and string.upper(pieceChar) or ""
    local promoTag = ""
    if mv.promo then
        local promoName = PROMO_CODE_TO_ID[string.lower(mv.promo)] or "RATU"
        promoTag = " [Promosi: " .. promoName .. "]"
    end
    local suffix = extraTag and (" " .. extraTag) or ""
    return string.format("%s%s -> %s%s%s", pieceLetter, sqToAlgebraic(mv.fromSq), sqToAlgebraic(mv.toSq), promoTag, suffix)
end

local function computeBestChessMove(turnState, myColor, allowYield)
    if type(turnState) ~= "table" or type(turnState.Board) ~= "string" or #turnState.Board < 64 then
        return nil
    end

    local side = myColor
    if side ~= "w" and side ~= "b" then
        local t = string.lower(tostring(turnState.Turn or ""))
        side = (t == "black" or t == "b") and "b" or "w"
    end

    local epSq = (type(turnState.Ep) == "number" and turnState.Ep >= 1 and turnState.Ep <= 64) and turnState.Ep
        or ((type(turnState.EnPassant) == "number" and turnState.EnPassant >= 1 and turnState.EnPassant <= 64) and turnState.EnPassant or 0)

    local castleStr = type(turnState.Castle) == "string" and turnState.Castle or "KQkq"
    local st = createBoardState(turnState.Board, side, castleStr, epSq)

    local legal = generateStrictlyLegalMoves(st)
    if #legal == 0 then
        return nil
    end

    local bookHit = lookupOpeningBook(st.grid, side, legal)
    if bookHit then
        return bookHit
    end

    if #legal == 1 then
        local only = legal[1]
        return {
            fromSq = only.fromSq,
            toSq = only.toSq,
            promo = only.promo,
            score = 0,
            notation = formatMoveNotation(st.grid, only, "(Forced)"),
        }
    end

    table.clear(chess.killers1)
    table.clear(chess.killers2)
    for k, v in pairs(chess.history) do
        chess.history[k] = math.floor(v * 0.5)
    end

    local minDepth = 3
    local maxDepth = math.clamp(CONFIG.Chess.Depth or 7, 3, 8)

    searchNodes = 0
    searchAborted = false
    searchCanAbort = false
    searchCanYield = (allowYield == true)
    local now = os.clock()
    searchSliceStart = now
    searchDeadline = now + math.clamp(CONFIG.Chess.ThinkTime or 0.65, 0.15, 2.5)

    local bestMv = legal[1]
    local bestScore = -math.huge
    local completedDepth = 0

    for curDepth = 1, maxDepth do
        searchCanAbort = (curDepth > minDepth)

        local iterBestMv = legal[1]
        local iterBestScore = -math.huge
        local alpha = -math.huge
        local beta = math.huge

        for idx, mv in ipairs(legal) do
            makeMove(st, mv)

            local val
            if idx == 1 then
                val = -negamaxSearch(st, curDepth - 1, 1, -beta, -alpha, true)
            else
                val = -negamaxSearch(st, curDepth - 1, 1, -alpha - 1, -alpha, true)
                if not searchAborted and val > alpha and val < beta then
                    val = -negamaxSearch(st, curDepth - 1, 1, -beta, -alpha, true)
                end
            end

            unmakeMove(st, mv)

            if searchAborted then
                break
            end

            mv.rootScore = val
            if val > iterBestScore then
                iterBestScore = val
                iterBestMv = mv
            end
            if val > alpha then
                alpha = val
            end
        end

        if searchAborted and curDepth > minDepth then
            break
        end

        bestMv = iterBestMv
        bestScore = iterBestScore
        completedDepth = curDepth

        table.sort(legal, function(a, b)
            return (a.rootScore or -math.huge) > (b.rootScore or -math.huge)
        end)

        if math.abs(bestScore) >= 90000 or (curDepth >= minDepth and os.clock() >= searchDeadline) then
            break
        end
    end

    local evalStr = (math.abs(bestScore) >= 90000)
        and (bestScore > 0 and "Mate!" or "Defend")
        or string.format("%+.2f", bestScore / 100.0)

    return {
        fromSq = bestMv.fromSq,
        toSq = bestMv.toSq,
        promo = bestMv.promo,
        score = bestScore,
        depth = completedDepth,
        notation = formatMoveNotation(st.grid, bestMv, string.format("(%s | d%d)", evalStr, completedDepth)),
    }
end

-- ---------------------------------------------------------------------------
-- 3D Blue Board Guideline Markers (State-Cached)
-- ---------------------------------------------------------------------------
local function ensureChessMarkers()
    if not chess.fromMarker or not chess.fromMarker.Parent then
        local p = Instance.new("Part")
        p.Name = randomName()
        p.Anchored = true
        p.CanCollide = false
        p.CanQuery = false
        p.CanTouch = false
        p.CastShadow = false
        p.Material = Enum.Material.Neon
        p.Color = CONFIG.Chess.FromColor
        p.Transparency = 0.35
        p.Size = Vector3.new(1, 0.12, 1)
        p.Parent = Workspace

        local sb = Instance.new("SelectionBox")
        sb.Name = randomName()
        sb.Adornee = p
        sb.Color3 = CONFIG.Chess.FromColor
        sb.LineThickness = 0.06
        sb.SurfaceTransparency = 1
        sb.Parent = p

        chess.fromMarker = p
        chess.fromBox = sb
    end
    if not chess.toMarker or not chess.toMarker.Parent then
        local p = Instance.new("Part")
        p.Name = randomName()
        p.Anchored = true
        p.CanCollide = false
        p.CanQuery = false
        p.CanTouch = false
        p.CastShadow = false
        p.Material = Enum.Material.Neon
        p.Color = CONFIG.Chess.ToColor
        p.Transparency = 0.25
        p.Size = Vector3.new(1, 0.14, 1)
        p.Parent = Workspace

        local sb = Instance.new("SelectionBox")
        sb.Name = randomName()
        sb.Adornee = p
        sb.Color3 = CONFIG.Chess.ToColor
        sb.LineThickness = 0.07
        sb.SurfaceTransparency = 1
        sb.Parent = p

        chess.toMarker = p
        chess.toBox = sb
    end
    if not chess.linePart or not chess.linePart.Parent then
        local l = Instance.new("Part")
        l.Name = randomName()
        l.Anchored = true
        l.CanCollide = false
        l.CanQuery = false
        l.CanTouch = false
        l.CastShadow = false
        l.Material = Enum.Material.Neon
        l.Color = CONFIG.Chess.LineColor
        l.Transparency = 0.15
        l.Size = Vector3.new(0.18, 0.10, 1)
        l.Parent = Workspace
        chess.linePart = l
    end
end

local function hideChessMarkers()
    chess.lastRenderedVisualKey = nil
    if not chess.markersVisible then
        return
    end
    chess.markersVisible = false
    if chess.fromMarker and chess.fromMarker.Parent then
        chess.fromMarker.Transparency = 1
    end
    if chess.fromBox and chess.fromBox.Parent then
        chess.fromBox.Visible = false
    end
    if chess.toMarker and chess.toMarker.Parent then
        chess.toMarker.Transparency = 1
    end
    if chess.toBox and chess.toBox.Parent then
        chess.toBox.Visible = false
    end
    if chess.linePart and chess.linePart.Parent then
        chess.linePart.Transparency = 1
    end
end

local function destroyChessMarkers()
    chess.lastRenderedVisualKey = nil
    chess.markersVisible = false
    if chess.fromMarker then
        pcall(function() chess.fromMarker:Destroy() end)
        chess.fromMarker = nil
        chess.fromBox = nil
    end
    if chess.toMarker then
        pcall(function() chess.toMarker:Destroy() end)
        chess.toMarker = nil
        chess.toBox = nil
    end
    if chess.linePart then
        pcall(function() chess.linePart:Destroy() end)
        chess.linePart = nil
    end
end

-- ---------------------------------------------------------------------------
-- 2D Mini-Board Guideline HUD + Promo Modal Helper
-- ---------------------------------------------------------------------------
local function ensureMiniBoardGui()
    if chess.miniGui and chess.miniGui.Parent then
        return chess.miniGui
    end

    local sg = Instance.new("ScreenGui")
    sg.Name = randomName()
    sg.ResetOnSpawn = false
    sg.IgnoreGuiInset = true
    sg.DisplayOrder = 50
    sg.Enabled = false
    sg.Parent = getGuiParent()

    local frame = Instance.new("Frame")
    frame.Name = "MainFrame"
    frame.Size = UDim2.fromOffset(276, 322)
    frame.Position = UDim2.new(0, 16, 0.5, -161)
    frame.BackgroundColor3 = Color3.fromRGB(24, 24, 27)
    frame.BorderSizePixel = 0
    frame.Active = true
    frame.Draggable = true
    frame.Parent = sg

    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(0, 8)
    corner.Parent = frame

    local stroke = Instance.new("UIStroke")
    stroke.Color = Color3.fromRGB(0, 200, 255)
    stroke.Thickness = 1.5
    stroke.Parent = frame

    local topSide = Instance.new("TextLabel")
    topSide.BackgroundTransparency = 1
    topSide.Position = UDim2.fromOffset(10, 6)
    topSide.Size = UDim2.new(1, -20, 0, 18)
    topSide.Font = Enum.Font.GothamBold
    topSide.TextSize = 12
    topSide.TextXAlignment = Enum.TextXAlignment.Left
    topSide.TextColor3 = Color3.fromRGB(80, 235, 130)
    topSide.Text = "KAMU (KIRI): -"
    topSide.Parent = frame

    local statusLbl = Instance.new("TextLabel")
    statusLbl.BackgroundTransparency = 1
    statusLbl.Position = UDim2.fromOffset(10, 24)
    statusLbl.Size = UDim2.new(1, -20, 0, 20)
    statusLbl.Font = Enum.Font.GothamBold
    statusLbl.TextSize = 11
    statusLbl.TextXAlignment = Enum.TextXAlignment.Left
    statusLbl.TextColor3 = Color3.fromRGB(0, 220, 255)
    statusLbl.Text = "Guideline: Menunggu..."
    statusLbl.Parent = frame

    local boardHolder = Instance.new("Frame")
    boardHolder.Name = "BoardHolder"
    boardHolder.Position = UDim2.fromOffset(10, 48)
    boardHolder.Size = UDim2.fromOffset(256, 256)
    boardHolder.BackgroundColor3 = Color3.fromRGB(45, 38, 32)
    boardHolder.BorderSizePixel = 1
    boardHolder.BorderColor3 = Color3.fromRGB(30, 26, 22)
    boardHolder.Parent = frame

    local cellSize = 32
    table.clear(chess.miniCells)
    table.clear(chess.miniPieceTokens)
    table.clear(chess.miniPieceLabels)
    table.clear(chess.miniPieceStrokes)

    for row = 0, 7 do
        for col = 0, 7 do
            local idx = row * 8 + col + 1

            local cell = Instance.new("Frame")
            cell.Position = UDim2.fromOffset(col * cellSize, row * cellSize)
            cell.Size = UDim2.fromOffset(cellSize, cellSize)
            cell.BorderSizePixel = 0
            cell.Parent = boardHolder

            local token = Instance.new("Frame")
            token.AnchorPoint = Vector2.new(0.5, 0.5)
            token.Position = UDim2.fromScale(0.5, 0.5)
            token.Size = UDim2.fromOffset(24, 24)
            token.Visible = false
            token.Parent = cell

            local tokenCorner = Instance.new("UICorner")
            tokenCorner.CornerRadius = UDim.new(1, 0)
            tokenCorner.Parent = token

            local tokenStroke = Instance.new("UIStroke")
            tokenStroke.Thickness = 1.6
            tokenStroke.Parent = token

            local pieceLbl = Instance.new("TextLabel")
            pieceLbl.BackgroundTransparency = 1
            pieceLbl.Size = UDim2.fromScale(1, 1)
            pieceLbl.Font = Enum.Font.GothamBlack
            pieceLbl.TextSize = 14
            pieceLbl.Text = ""
            pieceLbl.Parent = token

            chess.miniCells[idx] = cell
            chess.miniPieceTokens[idx] = token
            chess.miniPieceLabels[idx] = pieceLbl
            chess.miniPieceStrokes[idx] = tokenStroke
        end
    end

    local hintLbl = Instance.new("TextLabel")
    hintLbl.BackgroundTransparency = 1
    hintLbl.Position = UDim2.fromOffset(10, 306)
    hintLbl.Size = UDim2.new(1, -20, 0, 14)
    hintLbl.Font = Enum.Font.Gotham
    hintLbl.TextSize = 10
    hintLbl.TextColor3 = Color3.fromRGB(165, 175, 185)
    hintLbl.Text = "Cyan = Bidak Asal | Biru = Petak Tujuan"
    hintLbl.Parent = frame

    chess.miniGui = sg
    chess.miniHeaderSide = topSide
    chess.miniStatusText = statusLbl
    return sg
end

local function updateMiniBoardGui(tblState, myColor, isMyTurn, mv)
    if not state.chessMiniBoard or not tblState or type(tblState.Board) ~= "string" then
        if chess.miniGui then
            chess.miniGui.Enabled = false
        end
        chess.lastMiniBoardKey = nil
        return
    end

    local sg = ensureMiniBoardGui()
    sg.Enabled = true

    local mvKey = (isMyTurn and mv) and (tostring(mv.fromSq) .. "_" .. tostring(mv.toSq) .. "_" .. tostring(mv.promo or "")) or "none"
    local renderKey = tostring(tblState.Id) .. ":" .. tostring(tblState.Seq) .. ":" .. tostring(myColor) .. ":" .. tostring(isMyTurn) .. ":" .. mvKey
    if chess.lastMiniBoardKey == renderKey then
        return
    end
    chess.lastMiniBoardKey = renderKey

    local sideName = (myColor == "w") and "PUTIH" or ((myColor == "b") and "HITAM" or "-")
    chess.miniHeaderSide.Text = "KAMU (KIRI): " .. sideName

    if isMyTurn and mv then
        chess.miniStatusText.TextColor3 = Color3.fromRGB(0, 225, 255)
        chess.miniStatusText.Text = string.format(
            "Guideline: %s",
            mv.notation or (sqToAlgebraic(mv.fromSq) .. " -> " .. sqToAlgebraic(mv.toSq))
        )
    elseif isMyTurn and chess.thinking then
        chess.miniStatusText.TextColor3 = Color3.fromRGB(255, 215, 0)
        chess.miniStatusText.Text = "Menganalisis langkah terbaik..."
    else
        chess.miniStatusText.TextColor3 = Color3.fromRGB(190, 195, 205)
        chess.miniStatusText.Text = "Menunggu giliran lawan..."
    end

    local isBlack = (myColor == "b")
    local boardStr = tblState.Board
    local lightSq = Color3.fromRGB(238, 216, 181)
    local darkSq = Color3.fromRGB(181, 136, 99)
    local fromHighlight = Color3.fromRGB(0, 205, 245)
    local toHighlight = Color3.fromRGB(45, 125, 250)

    for dispIdx = 1, 64 do
        local cell = chess.miniCells[dispIdx]
        local token = chess.miniPieceTokens[dispIdx]
        local pieceLbl = chess.miniPieceLabels[dispIdx]
        local pieceStroke = chess.miniPieceStrokes[dispIdx]

        if cell and token and pieceLbl then
            local disp0 = dispIdx - 1
            local dispCol = disp0 % 8
            local dispRow = math.floor(disp0 / 8)

            local file0 = isBlack and (7 - dispCol) or dispCol
            local rank1 = isBlack and (dispRow + 1) or (8 - dispRow)
            local sq1 = frToSq1(file0, rank1)

            local isLight = ((file0 + rank1) % 2 == 1)
            local bg = isLight and lightSq or darkSq
            if isMyTurn and mv then
                if sq1 == mv.fromSq then
                    bg = fromHighlight
                elseif sq1 == mv.toSq then
                    bg = toHighlight
                end
            end
            cell.BackgroundColor3 = bg

            local ch = string.sub(boardStr, sq1, sq1)
            if ch ~= "." and ch ~= " " and ch ~= "" then
                token.Visible = true
                pieceLbl.Text = string.upper(ch)
                if ch >= "A" and ch <= "Z" then
                    token.BackgroundColor3 = Color3.fromRGB(248, 245, 238)
                    pieceLbl.TextColor3 = Color3.fromRGB(24, 22, 20)
                    pieceStroke.Color = Color3.fromRGB(35, 30, 26)
                else
                    token.BackgroundColor3 = Color3.fromRGB(28, 26, 24)
                    pieceLbl.TextColor3 = Color3.fromRGB(245, 240, 228)
                    pieceStroke.Color = Color3.fromRGB(215, 200, 175)
                end
            else
                token.Visible = false
            end
        end
    end
end

local function destroyMiniBoardGui()
    if chess.promoBadge then
        pcall(function() chess.promoBadge:Destroy() end)
        chess.promoBadge = nil
    end
    if chess.miniGui then
        pcall(function() chess.miniGui:Destroy() end)
        chess.miniGui = nil
        chess.lastMiniBoardKey = nil
        table.clear(chess.miniCells)
        table.clear(chess.miniPieceTokens)
        table.clear(chess.miniPieceLabels)
        table.clear(chess.miniPieceStrokes)
    end
end

local function stepPromotionModalHelper()
    local promoHeader = chess.cachedPromoHeader
    if not promoHeader or not promoHeader.Parent or not promoHeader.Visible then
        if chess.promoBadge then
            pcall(function() chess.promoBadge:Destroy() end)
            chess.promoBadge = nil
        end
        return false
    end

    local sg = promoHeader:FindFirstAncestorOfClass("ScreenGui")
    if not sg or not sg.Enabled then
        return false
    end

    local modalContainer = promoHeader.Parent
    if not modalContainer then
        return false
    end

    local targetChoice = chess.recommendedPromo or "RATU"
    local bestBtn = nil

    for _, desc in ipairs(modalContainer:GetDescendants()) do
        if (desc:IsA("TextButton") or desc:IsA("ImageButton")) and desc.Visible then
            local labelText = desc:IsA("TextButton") and desc.Text or ""
            if labelText == "" then
                local subLbl = desc:FindFirstChildWhichIsA("TextLabel")
                labelText = subLbl and subLbl.Text or ""
            end
            local upperTxt = string.upper(labelText)
            if string.find(upperTxt, targetChoice, 1, true) then
                bestBtn = desc
                break
            end
        end
    end

    if bestBtn then
        if not chess.promoBadge or chess.promoBadge.Parent ~= bestBtn then
            if chess.promoBadge then
                pcall(function() chess.promoBadge:Destroy() end)
            end
            local badge = Instance.new("TextLabel")
            badge.Name = randomName()
            badge.BackgroundColor3 = Color3.fromRGB(0, 210, 255)
            badge.BorderSizePixel = 0
            badge.Position = UDim2.new(0.5, -42, 0, -10)
            badge.Size = UDim2.fromOffset(84, 18)
            badge.Font = Enum.Font.GothamBlack
            badge.TextSize = 10
            badge.TextColor3 = Color3.fromRGB(15, 18, 22)
            badge.Text = "★ TERBAIK"
            badge.ZIndex = bestBtn.ZIndex + 5
            badge.Parent = bestBtn

            local bc = Instance.new("UICorner")
            bc.CornerRadius = UDim.new(0, 4)
            bc.Parent = badge

            chess.promoBadge = badge
        end

        if state.chessAutoPromo and (os.clock() - chess.lastPromoClickAt) >= 0.35 then
            chess.lastPromoClickAt = os.clock()
            clickGuiObject(bestBtn)
            notify("Promosi Terbaik dipilih: " .. targetChoice)
        end
    end

    return true
end

-- ---------------------------------------------------------------------------
-- ChessService State Sync & Board Geometry
-- ---------------------------------------------------------------------------
local function purgeLegacyDebugListeners(signal)
    if typeof(getconnections) ~= "function" or not signal then
        return
    end
    local ok, conns = pcall(getconnections, signal)
    if not ok or type(conns) ~= "table" then
        return
    end
    local getConsts = (typeof(debug) == "table" and debug.getconstants) or getconstants
    for _, conn in ipairs(conns) do
        local fn = conn and conn.Function
        if type(fn) == "function" and type(getConsts) == "function" then
            local okC, consts = pcall(getConsts, fn)
            if okC and type(consts) == "table" then
                for _, c in pairs(consts) do
                    if type(c) == "string" and (string.find(c, "Adele Chess", 1, true) or string.find(c, "TableUpdate diterima", 1, true)) then
                        pcall(function() conn:Disconnect() end)
                        break
                    end
                end
            end
        end
    end
end

local function applyChessTableState(tblState)
    if type(tblState) ~= "table" or type(tblState.Id) ~= "string" then
        return
    end
    local prev = chess.states[tblState.Id]
    if not tblState.Reset and prev and type(tblState.Seq) == "number" and type(prev.Seq) == "number" and tblState.Seq <= prev.Seq then
        return
    end
    if tblState.Reset then
        chess.states[tblState.Id] = nil
        if chess.cachedTableId == tblState.Id then
            chess.cachedTableId = nil
            chess.cachedTableModel = nil
            chess.cachedGeom = nil
        end
    else
        chess.states[tblState.Id] = tblState
        chess.animGraceUntil = os.clock() + 0.35
    end
    chess.busy = false
end

local function syncChessStateFromServer()
    if not chess.getStateRF then
        return
    end
    local now = os.clock()
    if now - chess.lastSyncAt < 1.5 then
        return
    end
    chess.lastSyncAt = now
    task.spawn(function()
        local okSt, res = pcall(function()
            return chess.getStateRF:InvokeServer()
        end)
        if okSt and type(res) == "table" then
            local tables = res.Tables or res
            if type(tables) == "table" then
                for _, tblState in pairs(tables) do
                    applyChessTableState(tblState)
                end
                chess.lastEvalKey = nil
            end
        end
    end)
end

local function initChessModules()
    if chess.initialized and chess.getStateRF and chess.moveRF then
        return true
    end

    local packages = ReplicatedStorage:FindFirstChild("Packages")
    local knitFolder = packages and packages:FindFirstChild("Knit")
    local services = knitFolder and knitFolder:FindFirstChild("Services")
    local chessSvcFolder = services and services:FindFirstChild("ChessService")
    local rfFolder = chessSvcFolder and chessSvcFolder:FindFirstChild("RF")
    local reFolder = chessSvcFolder and chessSvcFolder:FindFirstChild("RE")

    local miniGames = ReplicatedStorage:FindFirstChild("MiniGames")
    local commonFolder = miniGames and miniGames:FindFirstChild("Common")
    local commonCfgMod = commonFolder and commonFolder:FindFirstChild("Config")
    local chessFolder = miniGames and miniGames:FindFirstChild("Chess")
    local chessCfgMod = chessFolder and chessFolder:FindFirstChild("Config")

    if not rfFolder then
        return false
    end

    local getStateRF = rfFolder:FindFirstChild("GetState")
    local moveRF = rfFolder:FindFirstChild("Move")
    local tableUpdateRE = reFolder and reFolder:FindFirstChild("TableUpdate")
    if not (getStateRF and moveRF) then
        return false
    end

    if commonCfgMod and not chess.commonCfg then
        local okC, cTbl = pcall(require, commonCfgMod)
        if okC and type(cTbl) == "table" then
            chess.commonCfg = cTbl
        end
    end
    if chessCfgMod and not chess.chessCfg then
        local okC2, c2Tbl = pcall(require, chessCfgMod)
        if okC2 and type(c2Tbl) == "table" then
            chess.chessCfg = c2Tbl
        end
    end

    chess.getStateRF = getStateRF
    chess.moveRF = moveRF
    chess.tableUpdateRE = tableUpdateRE

    if tableUpdateRE and tableUpdateRE:IsA("RemoteEvent") then
        purgeLegacyDebugListeners(tableUpdateRE.OnClientEvent)
        if not chess.updateConn then
            chess.updateConn = track(tableUpdateRE.OnClientEvent:Connect(function(tblState)
                applyChessTableState(tblState)
            end))
        end
    end

    syncChessStateFromServer()
    chess.initialized = true
    return true
end

local function getAttrName(key, fallback)
    local attrs = chess.commonCfg and chess.commonCfg.Attributes
    return (type(attrs) == "table" and attrs[key]) or fallback
end

local function getMyChessTableId()
    local attrPlayerTable = getAttrName("PlayerTable", "PlayerTable")
    local tblId = LocalPlayer:GetAttribute(attrPlayerTable)
    if type(tblId) == "string" and tblId ~= "" then
        return tblId
    end
    local attrPlayerSeat = getAttrName("PlayerSeat", "PlayerSeat")
    local mySeat = LocalPlayer:GetAttribute(attrPlayerSeat)
    if mySeat and mySeat ~= 0 then
        for id, st in pairs(chess.states) do
            for _, seat in ipairs(st.Seats or {}) do
                if seat == mySeat then
                    return id
                end
            end
        end
    end
    return nil
end

local function getMyChessColor(tblState)
    if type(tblState) ~= "table" then
        return nil
    end
    local attrPlayerSeat = getAttrName("PlayerSeat", "PlayerSeat")
    local mySeat = LocalPlayer:GetAttribute(attrPlayerSeat)
    for idx, seat in ipairs(tblState.Seats or {}) do
        if seat == mySeat then
            local col = tblState.Colors and tblState.Colors[idx]
            if col == "White" then
                return "w"
            elseif col == "Black" then
                return "b"
            end
        end
    end
    return nil
end

local function getMyActiveTurnState()
    local myTableId = getMyChessTableId()
    local st = myTableId and chess.states[myTableId]
    if not st then
        return nil, myTableId, nil, nil
    end
    local myColor = getMyChessColor(st)
    if st.Over or st.Phase ~= "Move" then
        return nil, myTableId, st, myColor
    end
    local attrPlayerSeat = getAttrName("PlayerSeat", "PlayerSeat")
    local mySeat = LocalPlayer:GetAttribute(attrPlayerSeat)
    if st.Current ~= 0 and st.Current == mySeat then
        return st, myTableId, st, myColor
    end
    return nil, myTableId, st, myColor
end

local function executeChessMoveNow(mv)
    if not chess.moveRF or not mv or chess.busy then
        return false
    end
    chess.busy = true
    task.spawn(function()
        local ok, res = pcall(function()
            return chess.moveRF:InvokeServer({
                From = mv.fromSq,
                To = mv.toSq,
                Promo = mv.promo,
            })
        end)
        if not ok or (type(res) == "table" and not res.ok) then
            chess.busy = false
        end
    end)
    return true
end

local function findChessTableModel(tableId)
    local attrTableId = getAttrName("TableId", "TableId")
    for _, desc in ipairs(Workspace:GetDescendants()) do
        if desc:IsA("Model") and desc:GetAttribute(attrTableId) == tableId then
            return desc
        end
    end
    return nil
end

local function resolveBoardGeometry(tableModel)
    if not tableModel then
        return nil
    end

    local buckets = {}
    for _, part in ipairs(tableModel:GetDescendants()) do
        if part:IsA("BasePart") and part.Transparency < 1 then
            local sx, sy, sz = part.Size.X, part.Size.Y, part.Size.Z
            if sx >= 0.7 and sx <= 3.5 and math.abs(sx - sz) <= 0.25 and sy <= 1.2 then
                local key = string.format("%.1f_%.1f", sx, sz)
                local list = buckets[key]
                if not list then
                    list = {}
                    buckets[key] = list
                end
                table.insert(list, part)
            end
        end
    end

    for _, list in pairs(buckets) do
        if #list >= 32 and #list <= 80 then
            local refCf = list[1].CFrame.Rotation
            local minX, maxX = math.huge, -math.huge
            local minZ, maxZ = math.huge, -math.huge
            local maxTopY = -math.huge

            for _, tile in ipairs(list) do
                local localPos = refCf:PointToObjectSpace(tile.Position)
                local halfX = tile.Size.X * 0.5
                local halfZ = tile.Size.Z * 0.5
                if localPos.X - halfX < minX then minX = localPos.X - halfX end
                if localPos.X + halfX > maxX then maxX = localPos.X + halfX end
                if localPos.Z - halfZ < minZ then minZ = localPos.Z - halfZ end
                if localPos.Z + halfZ > maxZ then maxZ = localPos.Z + halfZ end
                local topY = localPos.Y + tile.Size.Y * 0.5
                if topY > maxTopY then maxTopY = topY end
            end

            local spanX = maxX - minX
            local spanZ = maxZ - minZ
            if spanX >= 5 and spanZ >= 5 then
                local centerWorld = refCf:PointToWorldSpace(Vector3.new((minX + maxX) * 0.5, maxTopY, (minZ + maxZ) * 0.5))
                return {
                    cframe = CFrame.new(centerWorld) * refCf,
                    sizeX = spanX,
                    sizeZ = spanZ,
                }
            end
        end
    end

    local bestPart = nil
    local bestArea = 0
    for _, part in ipairs(tableModel:GetDescendants()) do
        if part:IsA("BasePart") then
            local lowName = string.lower(part.Name)
            if not string.find(lowName, "focus", 1, true) and not string.find(lowName, "seat", 1, true) then
                local sx, sy, sz = part.Size.X, part.Size.Y, part.Size.Z
                if sx >= 6 and sz >= 6 and math.abs(sx - sz) <= 2.5 and sy < sx * 0.5 then
                    local area = sx * sz
                    if area > bestArea then
                        bestArea = area
                        bestPart = part
                    end
                end
            end
        end
    end

    if bestPart then
        local topCenter = bestPart.CFrame * CFrame.new(0, bestPart.Size.Y * 0.5, 0)
        return {
            cframe = topCenter,
            sizeX = bestPart.Size.X * 0.88,
            sizeZ = bestPart.Size.Z * 0.88,
        }
    end

    return nil
end

local function getCachedBoardGeometry(tableId)
    if chess.cachedTableId == tableId and chess.cachedGeom and chess.cachedTableModel and chess.cachedTableModel.Parent then
        return chess.cachedGeom
    end
    local now = os.clock()
    if chess.cachedTableId == tableId and (now - chess.lastGeomScanAt) < 2.0 then
        return chess.cachedGeom
    end
    chess.cachedTableId = tableId
    chess.lastGeomScanAt = now
    local mdl = findChessTableModel(tableId)
    chess.cachedTableModel = mdl
    chess.cachedGeom = mdl and resolveBoardGeometry(mdl) or nil
    return chess.cachedGeom
end

local function squareToBoardCFrame(geom, sq1, myColor, yOff)
    local file0, rank1 = sqToFileRank(sq1)
    local cellW = geom.sizeX / 8
    local cellD = geom.sizeZ / 8

    local forwardAxis = Vector3.new(0, 0, -1)
    local root = getCharacterParts(LocalPlayer.Character)
    if root then
        local rel = geom.cframe:PointToObjectSpace(root.Position)
        if math.abs(rel.Z) >= math.abs(rel.X) then
            forwardAxis = Vector3.new(0, 0, rel.Z >= 0 and -1 or 1)
        else
            forwardAxis = Vector3.new(rel.X >= 0 and -1 or 1, 0, 0)
        end
    end
    local rightAxis = forwardAxis:Cross(Vector3.new(0, 1, 0))

    local isBlack = (myColor == "b")
    local colFromLeft = isBlack and (7 - file0) or file0
    local rowFromNear = isBlack and (8 - rank1) or (rank1 - 1)

    local u = colFromLeft - 3.5
    local v = rowFromNear - 3.5

    local localOffset = rightAxis * (u * cellW)
        + forwardAxis * (v * cellD)
        + Vector3.new(0, yOff, 0)

    return geom.cframe * CFrame.new(localOffset), cellW, cellD
end

local function dumpChessDebugInfo()
    local lines = { "=== JOYTRIBE CHESS DEBUG DUMP ===" }
    local myTableId = getMyChessTableId()
    table.insert(lines, "MyTableId: " .. tostring(myTableId))
    local st = myTableId and chess.states[myTableId]
    if st then
        for k, v in pairs(st) do
            table.insert(lines, string.format("  State.%s = %s", tostring(k), tostring(v)))
        end
    else
        table.insert(lines, "  State: nil")
    end

    local out = table.concat(lines, "\n")
    if typeof(setclipboard) == "function" then
        setclipboard(out)
        notify("Debug Catur tersalin ke Clipboard!")
    else
        notify("Clipboard tidak tersedia di executor ini")
    end
end

local function stepChessAssistant()
    stepPromotionModalHelper()

    if not initChessModules() then
        hideChessMarkers()
        if chess.miniGui then chess.miniGui.Enabled = false end
        setChessStatus("Status Catur: Menunggu modul Alam Voice")
        return
    end

    local turnState, myTableId, tableState, myColor = getMyActiveTurnState()
    if not myTableId then
        chess.lastEvalKey = nil
        chess.bestMove = nil
        chess.thinking = false
        chess.cachedTableId = nil
        chess.cachedTableModel = nil
        chess.cachedGeom = nil
        hideChessMarkers()
        if chess.miniGui then chess.miniGui.Enabled = false end
        setChessStatus("Status Catur: Belum duduk di meja catur")
        return
    end

    if not tableState then
        syncChessStateFromServer()
        hideChessMarkers()
        setChessStatus("Status Catur: Sinkronisasi papan...")
        return
    end

    if os.clock() < chess.animGraceUntil then
        return
    end

    if not turnState then
        chess.lastEvalKey = nil
        chess.bestMove = nil
        chess.thinking = false
        hideChessMarkers()
        updateMiniBoardGui(tableState, myColor, false, nil)
        setChessStatus("Status Catur: Menunggu giliran lawan...")
        return
    end

    local evalKey = tostring(turnState.Id) .. ":" .. tostring(turnState.Seq)
    if chess.lastEvalKey ~= evalKey and not chess.thinking then
        chess.thinking = true
        chess.bestMove = nil
        local snapshot = {
            Board = turnState.Board,
            Turn = turnState.Turn,
            Ep = turnState.Ep,
            EnPassant = turnState.EnPassant,
            Castle = turnState.Castle,
        }
        task.spawn(function()
            local okCalc, mv = pcall(computeBestChessMove, snapshot, myColor, true)
            chess.thinking = false
            if okCalc and mv then
                chess.bestMove = mv
                chess.recommendedPromo = mv.promo
                    and (PROMO_CODE_TO_ID[string.lower(mv.promo)] or "RATU")
                    or "RATU"
                chess.lastEvalKey = evalKey
                chess.turnReadyAt = os.clock() + CONFIG.Chess.AutoMoveDelay
            end
        end)
    end

    local mv = chess.bestMove
    if not mv then
        hideChessMarkers()
        updateMiniBoardGui(tableState, myColor, true, nil)
        setChessStatus("Status Catur: Menganalisis Gambit & Taktik...")
        return
    end

    setChessStatus(string.format(
        "Status Catur (%s): %s",
        (myColor == "b") and "HITAM" or "PUTIH",
        mv.notation or (sqToAlgebraic(mv.fromSq) .. " -> " .. sqToAlgebraic(mv.toSq))
    ))

    updateMiniBoardGui(tableState, myColor, true, mv)

    local geom = state.chessVisual and getCachedBoardGeometry(turnState.Id) or nil
    if geom then
        local visualKey = evalKey .. ":" .. tostring(mv.fromSq) .. "_" .. tostring(mv.toSq)
        if chess.lastRenderedVisualKey ~= visualKey then
            chess.lastRenderedVisualKey = visualKey
            chess.markersVisible = true
            ensureChessMarkers()
            local fromCf, cellW, cellD = squareToBoardCFrame(geom, mv.fromSq, myColor, 0.06)
            local toCf = squareToBoardCFrame(geom, mv.toSq, myColor, 0.07)
            local sqW = cellW * 0.88
            local sqD = cellD * 0.88

            chess.fromMarker.Color = CONFIG.Chess.FromColor
            chess.fromMarker.Size = Vector3.new(sqW, 0.10, sqD)
            chess.fromMarker.CFrame = fromCf
            chess.fromMarker.Transparency = 0.35
            if chess.fromBox then
                chess.fromBox.Color3 = CONFIG.Chess.FromColor
                chess.fromBox.Visible = true
            end

            chess.toMarker.Color = CONFIG.Chess.ToColor
            chess.toMarker.Size = Vector3.new(sqW, 0.12, sqD)
            chess.toMarker.CFrame = toCf
            chess.toMarker.Transparency = 0.25
            if chess.toBox then
                chess.toBox.Color3 = CONFIG.Chess.ToColor
                chess.toBox.Visible = true
            end

            local p1 = fromCf.Position + Vector3.new(0, 0.08, 0)
            local p2 = toCf.Position + Vector3.new(0, 0.08, 0)
            local dist = (p2 - p1).Magnitude
            if dist > 0.05 then
                chess.linePart.Color = CONFIG.Chess.LineColor
                chess.linePart.Size = Vector3.new(0.16, 0.08, dist)
                chess.linePart.CFrame = CFrame.lookAt((p1 + p2) * 0.5, p2)
                chess.linePart.Transparency = 0.15
            else
                chess.linePart.Transparency = 1
            end
        end
    else
        hideChessMarkers()
    end

    if state.chessAutoMove and not chess.busy and os.clock() >= chess.turnReadyAt and chess.lastMoveKey ~= evalKey then
        chess.lastMoveKey = evalKey
        executeChessMoveNow(mv)
    end
end

-- ---------------------------------------------------------------------------
-- Auto use tool, infinite jump, anti-AFK
-- ---------------------------------------------------------------------------
local function useEquippedTool()
    local character = LocalPlayer.Character
    local tool = character and character:FindFirstChildOfClass("Tool")
    if tool then
        tool:Activate()
    end
end

track(UserInputService.JumpRequest:Connect(function()
    if not state.infJump then
        return
    end
    local _, humanoid = getCharacterParts(LocalPlayer.Character)
    if humanoid then
        humanoid:ChangeState(Enum.HumanoidStateType.Jumping)
    end
end))

track(LocalPlayer.Idled:Connect(function()
    if not state.antiAfk then
        return
    end
    local ok, virtualUser = pcall(game.GetService, game, "VirtualUser")
    if ok and virtualUser then
        pcall(function()
            virtualUser:CaptureController()
            virtualUser:ClickButton2(Vector2.new())
        end)
    end
end))

-- ---------------------------------------------------------------------------
-- Respawn
-- ---------------------------------------------------------------------------
track(LocalPlayer.CharacterAdded:Connect(function(character)
    fly.attachment, fly.velocity, fly.orientation, fly.humanoid = nil, nil, nil, nil
    task.spawn(function()
        local root = character:WaitForChild("HumanoidRootPart", 10)
        local humanoid = character:WaitForChild("Humanoid", 10)
        if not root or not humanoid or LocalPlayer.Character ~= character then
            return
        end
        if state.fly then
            if not createFlyObjects() then
                state.fly = false
                notify("Fly OFF (gagal setelah respawn)")
            end
        end
        if state.antiSlip and avHooks.pisangAntiSlipRF then
            pcall(function()
                avHooks.pisangAntiSlipRF:InvokeServer(true)
            end)
        end
    end)
end))

-- ---------------------------------------------------------------------------
-- Loop utama (100 FPS Optimized)
-- ---------------------------------------------------------------------------
local chessStepTimer = 0

track(RunService.RenderStepped:Connect(function(dt)
    if state.esp then
        espAccumulator += dt
        if espAccumulator >= CONFIG.ESP.UpdateInterval then
            espAccumulator = 0
            pcall(updateEsp)
        end
    end
    if state.fly then
        pcall(updateFly)
    end
    if state.autoCatchMinigame or state.freezeMovingTarget or state.autoClickGreenButton then
        pcall(stepZeroHookNetCatch)
    end
end))

track(RunService.Heartbeat:Connect(function(dt)
    if state.chessVisual or state.chessMiniBoard or state.chessAutoMove or state.chessAutoPromo then
        chessStepTimer += dt
        if chessStepTimer >= 0.10 then
            chessStepTimer = 0
            pcall(stepChessAssistant)
        end
    end
    if state.speed then
        pcall(applySpeed)
    end
    if state.cooldown then
        cooldownTimers.scan += dt
        if cooldownTimers.scan >= 1 then
            cooldownTimers.scan = 0
            pcall(scanAllTools)
        end
        pcall(enforceCooldown)
    end
    if state.autoUse then
        cooldownTimers.use += dt
        if cooldownTimers.use >= CONFIG.AutoUse.Interval then
            cooldownTimers.use = 0
            pcall(useEquippedTool)
        end
    end
    if state.autoSell then
        cooldownTimers.autoSell += dt
        if cooldownTimers.autoSell >= CONFIG.AlamVoice.AutoSellInterval then
            cooldownTimers.autoSell = 0
            sellAllAnimalsRemote(true)
        end
    end
    if state.gearBypass then
        pcall(maintainGearVisualAndReadyState)
        if avHooks.holdingClick then
            local now = os.clock()
            if CONFIG.AlamVoice.GearInterval <= 0 or (now - avHooks.lastGearFire >= CONFIG.AlamVoice.GearInterval) then
                avHooks.lastGearFire = now
                pcall(fireEquippedGearDirect)
            end
        end
    end
end))

-- ---------------------------------------------------------------------------
-- UI Rayfield
-- ---------------------------------------------------------------------------
local Window = Rayfield:CreateWindow({
    Name = "Joytribe | Tools + Alam Voice + Catur",
    LoadingTitle = "Joytribe",
    LoadingSubtitle = "Catur AI Grandmaster & Gambit, Jaring Auto-Catch, ESP & Movement",
    ConfigurationSaving = { Enabled = false },
    KeySystem = false,
})

local function addFeature(tab, spec)
    local toggle
    toggle = tab:CreateToggle({
        Name = spec.name,
        CurrentValue = spec.default or false,
        Flag = spec.flag,
        Callback = function(value)
            if value == spec.get() then
                return
            end
            if spec.set(value) == false then
                task.defer(function() toggle:Set(false) end)
            end
        end,
    })
    if spec.key then
        tab:CreateKeybind({
            Name = "Keybind " .. spec.name,
            CurrentKeybind = spec.key,
            HoldToInteract = false,
            Flag = spec.flag .. "Key",
            Callback = function()
                toggle:Set(not spec.get())
            end,
        })
    end
    return toggle
end

-- Tab Catur AI
local ChessTab = Window:CreateTab("Catur AI", 4483362458)

chess.statusLabel = ChessTab:CreateLabel("Status Catur: Belum aktif")

addFeature(ChessTab, {
    name = "Chess 3D Blue Guideline (Kotak & Garis Biru di Papan)",
    flag = "JoytribeChessVisual",
    default = false,
    key = "F4",
    get = function() return state.chessVisual end,
    set = function(value)
        state.chessVisual = value
        if not value then
            hideChessMarkers()
        end
        return true
    end,
})

addFeature(ChessTab, {
    name = "Tampilkan 2D Mini-Board Guideline (HUD Samping)",
    flag = "JoytribeChessMiniBoard",
    default = true,
    get = function() return state.chessMiniBoard end,
    set = function(value)
        state.chessMiniBoard = value
        if not value and chess.miniGui then
            chess.miniGui.Enabled = false
        end
        chess.lastMiniBoardKey = nil
        return true
    end,
})

addFeature(ChessTab, {
    name = "Auto-Move Catur (Jalan Otomatis Saat Giliranmu)",
    flag = "JoytribeChessAutoMove",
    default = false,
    get = function() return state.chessAutoMove end,
    set = function(value)
        state.chessAutoMove = value
        return true
    end,
})

addFeature(ChessTab, {
    name = "Auto-Pilih Promosi Terbaik (RATU / KUDA)",
    flag = "JoytribeChessAutoPromo",
    default = false,
    get = function() return state.chessAutoPromo end,
    set = function(value)
        state.chessAutoPromo = value
        return true
    end,
})

ChessTab:CreateButton({
    Name = "Jalankan Langkah Terbaik Sekarang (1x)",
    Callback = function()
        if not initChessModules() then
            notify("Modul Catur Alam Voice belum siap")
            return
        end
        local turnState, _, _, myColor = getMyActiveTurnState()
        if not turnState then
            notify("Bukan giliranmu atau belum duduk di meja catur")
            return
        end
        local mv = chess.bestMove or computeBestChessMove(turnState, myColor, false)
        if mv and executeChessMoveNow(mv) then
            notify("Jalan: " .. (mv.notation or (sqToAlgebraic(mv.fromSq) .. " -> " .. sqToAlgebraic(mv.toSq))))
        else
            notify("Gagal menjalankan langkah")
        end
    end,
})

ChessTab:CreateDropdown({
    Name = "Gaya Pembukaan & Gambit",
    Options = { "Agresif / Gambit", "Solid / Master", "Off (Pure Engine)" },
    CurrentOption = { CONFIG.Chess.OpeningStyle },
    MultipleOptions = false,
    Flag = "JoytribeChessOpeningStyle",
    Callback = function(selection)
        local choice = type(selection) == "table" and selection[1] or selection
        if type(choice) == "string" then
            CONFIG.Chess.OpeningStyle = choice
            chess.lastEvalKey = nil
            chess.lastMiniBoardKey = nil
        end
    end,
})

ChessTab:CreateSlider({
    Name = "Kedalaman Berpikir AI (Max Depth)",
    Range = { 3, 8 },
    Increment = 1,
    Suffix = " ply",
    CurrentValue = CONFIG.Chess.Depth,
    Flag = "JoytribeChessDepth",
    Callback = function(value)
        CONFIG.Chess.Depth = value
        chess.lastEvalKey = nil
    end,
})

ChessTab:CreateSlider({
    Name = "Waktu Berpikir AI (Think Time)",
    Range = { 0.20, 2.00 },
    Increment = 0.05,
    Suffix = " s",
    CurrentValue = CONFIG.Chess.ThinkTime,
    Flag = "JoytribeChessThinkTime",
    Callback = function(value)
        CONFIG.Chess.ThinkTime = value
        chess.lastEvalKey = nil
    end,
})

ChessTab:CreateSlider({
    Name = "Delay Auto-Move",
    Range = { 0.1, 3.0 },
    Increment = 0.05,
    Suffix = " s",
    CurrentValue = CONFIG.Chess.AutoMoveDelay,
    Flag = "JoytribeChessDelay",
    Callback = function(value)
        CONFIG.Chess.AutoMoveDelay = value
    end,
})

ChessTab:CreateButton({
    Name = "Dump Debug State Catur ke Clipboard",
    Callback = dumpChessDebugInfo,
})

-- Tab Alam Voice
local AlamTab = Window:CreateTab("Alam Voice", 4483362458)

avState.statusLabel = AlamTab:CreateLabel("Status: Menunggu UI 'Catch / Capture the ...'")

addFeature(AlamTab, {
    name = "Auto-Catch Instan Saat 'Catch / Capture the ...' Muncul",
    flag = "JoytribeAutoCatchMinigame",
    default = false,
    get = function() return state.autoCatchMinigame end,
    set = function(value)
        state.autoCatchMinigame = value
        return true
    end,
})

addFeature(AlamTab, {
    name = "Freeze Hewan (Hentikan Gerakan Kesana-Kemari)",
    flag = "JoytribeFreezeTarget",
    default = false,
    get = function() return state.freezeMovingTarget end,
    set = function(value)
        state.freezeMovingTarget = value
        return true
    end,
})

addFeature(AlamTab, {
    name = "Auto-Klik Tombol Kotak Hijau Jaring (AFK Farm)",
    flag = "JoytribeAutoGreenBtn",
    default = false,
    get = function() return state.autoClickGreenButton end,
    set = function(value)
        state.autoClickGreenButton = value
        return true
    end,
})

AlamTab:CreateSlider({
    Name = "Kecepatan Klik Minigame Capture (Detik)",
    Range = { 0.01, 0.20 },
    Increment = 0.01,
    Suffix = " s",
    CurrentValue = CONFIG.AlamVoice.ClickInterval,
    Flag = "JoytribeCatchSpeed",
    Callback = function(value)
        CONFIG.AlamVoice.ClickInterval = value
    end,
})

AlamTab:CreateButton({
    Name = "Dump GUI Capture & Remote ke Clipboard",
    Callback = function()
        local ok, msg = dumpNetAndGuiStructure()
        Rayfield:Notify({
            Title = ok and "Dump Berhasil" or "Info",
            Content = msg,
            Duration = 3,
        })
    end,
})

AlamTab:CreateButton({
    Name = "Jual Semua Hewan Sekarang (Remote)",
    Callback = function()
        sellAllAnimalsRemote(false)
    end,
})

addFeature(AlamTab, {
    name = "Auto Sell Semua Hewan (Remote)",
    flag = "JoytribeAutoSell",
    get = function() return state.autoSell end,
    set = function(value)
        state.autoSell = value
        if value then
            cooldownTimers.autoSell = CONFIG.AlamVoice.AutoSellInterval
        end
        return true
    end,
})

addFeature(AlamTab, {
    name = "Bypass Cooldown Gear (Pisang & Snowball)",
    flag = "JoytribeGearBypass",
    get = function() return state.gearBypass end,
    set = setGearBypass,
})

AlamTab:CreateSlider({
    Name = "Interval Spam Gear (Detik)",
    Range = { 0.02, 1 },
    Increment = 0.01,
    Suffix = " s",
    CurrentValue = CONFIG.AlamVoice.GearInterval,
    Flag = "JoytribeGearInterval",
    Callback = function(value)
        CONFIG.AlamVoice.GearInterval = value
    end,
})

AlamTab:CreateToggle({
    Name = "Snowball Selalu Muncul di Tangan",
    CurrentValue = CONFIG.AlamVoice.KeepSnowballInHand,
    Flag = "JoytribeKeepSnowball",
    Callback = function(value)
        CONFIG.AlamVoice.KeepSnowballInHand = value
    end,
})

addFeature(AlamTab, {
    name = "Anti-Slip (Kebal kulit pisang)",
    flag = "JoytribeAntiSlip",
    get = function() return state.antiSlip end,
    set = setAntiSlip,
})

-- Tab Aimbot
local AimTab = Window:CreateTab("Aimbot", 4483362458)

addFeature(AimTab, { name = "Aimbot", flag = "JoytribeAim", key = "G",
    get = function() return state.aim end, set = setAim })

AimTab:CreateDropdown({
    Name = "Tombol aktivasi",
    Options = { "Right Mouse", "Left Mouse", "E", "Q", "LeftShift", "Always" },
    CurrentOption = { CONFIG.Aim.ActivationKey },
    MultipleOptions = false,
    Flag = "JoytribeAimKey",
    Callback = function(selection)
        local choice = type(selection) == "table" and selection[1] or selection
        if type(choice) == "string" then
            CONFIG.Aim.ActivationKey = choice
        end
    end,
})

AimTab:CreateDropdown({
    Name = "Bagian target",
    Options = { "Head", "HumanoidRootPart" },
    CurrentOption = { CONFIG.Aim.TargetPart },
    MultipleOptions = false,
    Flag = "JoytribeAimPart",
    Callback = function(selection)
        local choice = type(selection) == "table" and selection[1] or selection
        if type(choice) == "string" then
            CONFIG.Aim.TargetPart = choice
        end
    end,
})

AimTab:CreateSlider({
    Name = "FOV (piksel)", Range = { 20, 600 }, Increment = 5, Suffix = " px",
    CurrentValue = CONFIG.Aim.FOV, Flag = "JoytribeAimFov",
    Callback = function(value) CONFIG.Aim.FOV = value end,
})

AimTab:CreateSlider({
    Name = "Kekuatan (1.00 = snap)", Range = { 0.05, 1 }, Increment = 0.05, Suffix = "",
    CurrentValue = CONFIG.Aim.Strength, Flag = "JoytribeAimStrength",
    Callback = function(value) CONFIG.Aim.Strength = value end,
})

AimTab:CreateSlider({
    Name = "Prediksi gerak (detik)", Range = { 0, 0.5 }, Increment = 0.01, Suffix = " s",
    CurrentValue = CONFIG.Aim.PredictionSeconds, Flag = "JoytribeAimPredict",
    Callback = function(value) CONFIG.Aim.PredictionSeconds = value end,
})

AimTab:CreateSlider({
    Name = "Jarak maksimum", Range = { 100, 5000 }, Increment = 50, Suffix = " studs",
    CurrentValue = CONFIG.Aim.MaxDistance, Flag = "JoytribeAimDistance",
    Callback = function(value) CONFIG.Aim.MaxDistance = value end,
})

AimTab:CreateToggle({
    Name = "Wall check", CurrentValue = CONFIG.Aim.WallCheck, Flag = "JoytribeAimWall",
    Callback = function(value) CONFIG.Aim.WallCheck = value end,
})

AimTab:CreateToggle({
    Name = "Team check", CurrentValue = CONFIG.Aim.TeamCheck, Flag = "JoytribeAimTeam",
    Callback = function(value) CONFIG.Aim.TeamCheck = value end,
})

AimTab:CreateToggle({
    Name = "Tampilkan lingkaran FOV", CurrentValue = CONFIG.Aim.ShowFov, Flag = "JoytribeAimShow",
    Callback = function(value) CONFIG.Aim.ShowFov = value end,
})

-- Tab ESP
local EspTab = Window:CreateTab("ESP", 4483362458)

addFeature(EspTab, { name = "ESP", flag = "JoytribeEsp", key = "F6",
    get = function() return state.esp end, set = setEsp })

EspTab:CreateToggle({
    Name = "Team check (sembunyikan satu tim)", CurrentValue = CONFIG.ESP.TeamCheck, Flag = "JoytribeEspTeam",
    Callback = function(value) CONFIG.ESP.TeamCheck = value end,
})

EspTab:CreateToggle({
    Name = "Pakai warna tim", CurrentValue = CONFIG.ESP.UseTeamColor, Flag = "JoytribeEspTeamColor",
    Callback = function(value) CONFIG.ESP.UseTeamColor = value end,
})

EspTab:CreateColorPicker({
    Name = "Warna default", Color = CONFIG.ESP.DefaultColor, Flag = "JoytribeEspColor",
    Callback = function(value) CONFIG.ESP.DefaultColor = value end,
})

EspTab:CreateSlider({
    Name = "Jarak maksimum", Range = { 100, 5000 }, Increment = 50, Suffix = " studs",
    CurrentValue = CONFIG.ESP.MaxDistance, Flag = "JoytribeEspDistance",
    Callback = function(value) CONFIG.ESP.MaxDistance = value end,
})

-- Tab Teleport
local TeleportTab = Window:CreateTab("Teleport", 4483362458)

local selectedPlayerName = nil

local function playerNames()
    local names = {}
    for _, player in ipairs(Players:GetPlayers()) do
        if player ~= LocalPlayer then
            table.insert(names, player.Name)
        end
    end
    table.sort(names)
    if #names == 0 then
        names[1] = "(kosong)"
    end
    return names
end

local initialNames = playerNames()
selectedPlayerName = initialNames[1]

local playerDropdown = TeleportTab:CreateDropdown({
    Name = "Pilih pemain",
    Options = initialNames,
    CurrentOption = { initialNames[1] },
    MultipleOptions = false,
    Flag = "JoytribeTpPlayer",
    Callback = function(selection)
        local choice = type(selection) == "table" and selection[1] or selection
        if type(choice) == "string" then
            selectedPlayerName = choice
        end
    end,
})

local function refreshPlayerDropdown()
    local options = playerNames()
    local ok = pcall(function() playerDropdown:Refresh(options) end)
    if not ok then
        pcall(function() playerDropdown:Refresh(options, true) end)
    end
end

TeleportTab:CreateButton({ Name = "Refresh daftar pemain", Callback = refreshPlayerDropdown })

TeleportTab:CreateButton({
    Name = "Teleport ke pemain terpilih",
    Callback = function() teleportToPlayerByName(selectedPlayerName) end,
})

TeleportTab:CreateInput({
    Name = "Teleport ke koordinat (x, y, z)",
    CurrentValue = "",
    PlaceholderText = "contoh: 0, 50, 0",
    RemoveTextAfterFocusLost = false,
    Flag = "JoytribeTpCoords",
    Callback = function(text)
        if text == nil or text == "" then
            return
        end
        local position = parseVector3(text)
        if not position then
            notify("Format koordinat salah, pakai: x, y, z")
            return
        end
        teleportTo(CFrame.new(position))
    end,
})

TeleportTab:CreateKeybind({
    Name = "Teleport ke posisi kursor",
    CurrentKeybind = "T",
    HoldToInteract = false,
    Flag = "JoytribeTpMouseKey",
    Callback = teleportToMouse,
})

TeleportTab:CreateButton({
    Name = "Simpan posisi sekarang",
    Callback = function()
        local root = getCharacterParts(LocalPlayer.Character)
        if root then
            savedCFrame = root.CFrame
            notify("Posisi disimpan")
        else
            notify("Karakter belum siap")
        end
    end,
})

TeleportTab:CreateButton({
    Name = "Kembali ke posisi tersimpan",
    Callback = function()
        if savedCFrame then
            teleportTo(savedCFrame)
        else
            notify("Belum ada posisi tersimpan")
        end
    end,
})

TeleportTab:CreateSlider({
    Name = "Kecepatan teleport (0 = instan)", Range = { 0, 500 }, Increment = 10, Suffix = " studs/s",
    CurrentValue = CONFIG.Teleport.StudsPerSecond, Flag = "JoytribeTpSpeed",
    Callback = function(value) CONFIG.Teleport.StudsPerSecond = value end,
})

track(Players.PlayerAdded:Connect(function() task.defer(refreshPlayerDropdown) end))
track(Players.PlayerRemoving:Connect(function() task.defer(refreshPlayerDropdown) end))

-- Tab Movement
local MoveTab = Window:CreateTab("Movement", 4483362458)

addFeature(MoveTab, { name = "Fly", flag = "JoytribeFly", key = "F7",
    get = function() return state.fly end, set = setFly })

MoveTab:CreateSlider({
    Name = "Kecepatan fly", Range = { 10, 300 }, Increment = 5, Suffix = " studs/s",
    CurrentValue = CONFIG.Fly.Speed, Flag = "JoytribeFlySpeed",
    Callback = function(value) CONFIG.Fly.Speed = value end,
})

addFeature(MoveTab, { name = "Speed", flag = "JoytribeSpeed", key = "F8",
    get = function() return state.speed end, set = setSpeed })

MoveTab:CreateSlider({
    Name = "WalkSpeed", Range = { 16, 200 }, Increment = 1, Suffix = "",
    CurrentValue = CONFIG.Speed.WalkSpeed, Flag = "JoytribeWalkSpeed",
    Callback = function(value) CONFIG.Speed.WalkSpeed = value end,
})

addFeature(MoveTab, { name = "Noclip", flag = "JoytribeNoclip", key = "N",
    get = function() return state.noclip end, set = setNoclip })

addFeature(MoveTab, { name = "Infinite Jump", flag = "JoytribeInfJump",
    get = function() return state.infJump end,
    set = function(value) state.infJump = value end })

-- Tab Tools
local ToolsTab = Window:CreateTab("Tools", 4483362458)

addFeature(ToolsTab, { name = "Anti-cooldown Tool (heuristik)", flag = "JoytribeCooldown",
    get = function() return state.cooldown end, set = setCooldown })

ToolsTab:CreateInput({
    Name = "Pola nama cooldown tambahan (pisah koma)",
    CurrentValue = "",
    PlaceholderText = "contoh: reload, delay",
    RemoveTextAfterFocusLost = false,
    Flag = "JoytribeCooldownPatterns",
    Callback = function(text)
        local patterns = {}
        for token in string.gmatch(string.lower(text or ""), "[^,%s]+") do
            table.insert(patterns, token)
        end
        CONFIG.Cooldown.ExtraPatterns = patterns
    end,
})

ToolsTab:CreateButton({
    Name = "Pindai cooldown sekarang",
    Callback = function()
        local found = scanAllTools()
        notify("Ditemukan " .. found .. " nilai cooldown baru")
    end,
})

addFeature(ToolsTab, { name = "Auto use Tool", flag = "JoytribeAutoUse",
    get = function() return state.autoUse end,
    set = function(value) state.autoUse = value end })

ToolsTab:CreateSlider({
    Name = "Interval auto use", Range = { 0.05, 1 }, Increment = 0.05, Suffix = " s",
    CurrentValue = CONFIG.AutoUse.Interval, Flag = "JoytribeAutoUseInterval",
    Callback = function(value) CONFIG.AutoUse.Interval = value end,
})

addFeature(ToolsTab, { name = "Anti-AFK", flag = "JoytribeAntiAfk", default = true,
    get = function() return state.antiAfk end,
    set = function(value) state.antiAfk = value end })

-- ---------------------------------------------------------------------------
-- Cleanup (eksekusi ulang)
-- ---------------------------------------------------------------------------
local function cleanup()
    for _, connection in ipairs(connections) do
        pcall(function() connection:Disconnect() end)
    end
    table.clear(connections)
    pcall(function() RunService:UnbindFromRenderStep(aimStepName) end)

    teleportToken += 1

    state.esp, state.aim, state.fly, state.speed = false, false, false, false
    state.noclip, state.cooldown, state.autoUse, state.infJump = false, false, false, false
    state.autoCatchMinigame, state.freezeMovingTarget, state.autoClickGreenButton = false, false, false
    state.autoSell, state.gearBypass, state.antiSlip = false, false, false
    state.chessVisual, state.chessMiniBoard, state.chessAutoMove, state.chessAutoPromo = false, false, false, false

    chess.thinking = false
    chess.cachedTableId = nil
    chess.cachedTableModel = nil
    chess.cachedGeom = nil
    chess.cachedPromoHeader = nil
    chess.lastMiniBoardKey = nil
    chess.lastRenderedVisualKey = nil
    chess.markersVisible = false
    table.clear(chess.tt)
    chess.ttSize = 0
    table.clear(chess.killers1)
    table.clear(chess.killers2)
    table.clear(chess.history)

    destroyChessMarkers()
    destroyMiniBoardGui()
    destroyFlyObjects()
    restoreSpeed()
    restoreNoclip()
    restoreCooldowns()
    for player in pairs(espObjects) do
        destroyEspObjects(player)
    end
    if aim.circle then
        pcall(function() aim.circle:Remove() end)
        pcall(function() aim.circle:Destroy() end)
        aim.circle = nil
    end
    pcall(function() espRoot:Destroy() end)
    pcall(function() Rayfield:Destroy() end)

    env.JoytribeRayfieldCleanup = nil
end

env.JoytribeRayfieldCleanup = cleanup

notify("Loaded (Grandmaster Chess AI: Make/Unmake + SEE + PVS + NMP)")

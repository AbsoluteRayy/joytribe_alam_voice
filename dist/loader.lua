--[[
    Script Alam Voice izin tampil (Rayfield) - Catalog Edition + Super-GM Chess Engine v4 + Billiard Physics Predictor (Ultra-Smooth 60+ FPS Edition v7)
    Perbaikan Deteksi Meja & Optimasi Performa Biliar v7:
    - Multi-Point Table Detection (Cloth OBB / Planar Bounds + Raycast + Knit TableId + BilliardView Fallback):
      Mendeteksi meja secara instan baik saat karakter berdiri di dekat meja maupun saat kamera top-down aktif dan karakter tersembunyi/pindah.
    - Frame-Budgeted Trajectory Solver + Settle Refinement:
      Mempertahankan garis tetap tampil mulus 60+ FPS tanpa kedip saat stik digeser cepat (throttle 30Hz + budget simulasi ringan, lalu otomatis menyempurnakan lintasan penuh saat stik diam 0.14s).
    - Zero-Allocation Render Pipeline + Property Diff Guard + Single BulkMoveTo:
      Menggunakan buffer pra-alokasi, hanya menyentuh properti Part yang berubah, dan memindahkan seluruh segmen/lingkaran dalam 1x Workspace:BulkMoveTo().
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")
local CoreGui = game:GetService("CoreGui")
local VirtualInputManager = game:GetService("VirtualInputManager")

local LocalPlayer = Players.LocalPlayer
if LocalPlayer then
    -- ready
else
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
        UpdateInterval = 0.15,
    },
    Aim = {
        FOV = 150,
        Strength = 0.35,
        PredictionSeconds = 0,
        TargetPart = "Head",
        ActivationKey = "Right Mouse",
        TeamCheck = false,
        WallCheck = true,
        MaxDistance = 1500,
        ShowFov = true,
        FovColor = Color3.new(1, 1, 1),
    },
    Teleport = {
        StudsPerSecond = 120,
    },
    Fly = { Speed = 60 },
    Speed = { WalkSpeed = 28 },
    Cooldown = {
        NamePatterns = { "cooldown", "debounce" },
        ExtraPatterns = {},
    },
    AutoUse = { Interval = 0.15 },
    AlamVoice = {
        ClickInterval = 0.04,
        CastInterval = 0.65,
        AutoSellInterval = 3,
        GearInterval = 0.05,
        KeepSnowballInHand = true,
        BurstPerClick = 2,
    },
    Chess = {
        Depth = 7,                         -- target kedalaman pencarian cepat d7-d9 (dengan extension, PVS & LMP)
        ThinkTime = 0.35,                  -- waktu berpikir cepat (detik, micro-sliced 0.55ms/frame agar FPS stabil)
        OpeningStyle = "Solid / Master (2800+)", -- "Solid / Master (2800+)" | "Positional / Catalan" | "Sharp / Tactical" | "Off (Pure Engine)"
        AutoMoveDelay = 0.25,
        FromColor = Color3.fromRGB(0, 215, 255),
        ToColor = Color3.fromRGB(40, 130, 255),
        LineColor = Color3.fromRGB(0, 235, 255),
    },
    Billiard = {
        MaxTableDistance = 28,             -- radius deteksi tepi/pusat meja biliar terdekat (studs)
        MaxSimTime = 3.8,                  -- durasi simulasi penuh saat stik diam (detik)
        DragSimTime = 1.45,                -- durasi simulasi hemat CPU saat stik digeser cepat (break-shot 15 bola)
        DragSimInterval = 0.033,           -- interval simulasi maksimal saat drag (~30Hz, menjaga 60+ FPS stabil)
        SampleStep = 0.075,                -- resolusi waktu kurva melengkung (aktif hanya jika ada spin)
        HideDefaultGuide = true,           -- sembunyikan garis strip pendek bawaan agar garis penuh terlihat jelas
        ShowAllBalls = true,               -- tampilkan jalur pantulan SEMUA bola yang bergerak
        ShowCuePath = true,                -- tampilkan jalur pantulan bola putih setelah tabrakan
        ShowEndDots = true,                -- tampilkan lingkaran titik akhir di ujung lintasan tiap bola
        MaxTrackedBalls = 8,               -- maksimal bola pantulan sekunder yang dirender (0 = semua)
        LineThickness = 0.048,
        AimLineColor = Color3.fromRGB(255, 255, 255),
        CuePathColor = Color3.fromRGB(245, 243, 235),
        ObjectPotColor = Color3.fromRGB(50, 255, 110),
        ScratchColor = Color3.fromRGB(255, 50, 50),
        DefaultTestPower = 0.75,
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
        Rayfield:Notify({ Title = "Script Alam Voice izin tampil", Content = text, Duration = 2.5 })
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
    billiardGuide = true,
}

-- ---------------------------------------------------------------------------
local chess
local billiard
local espMod = {}
do
-- ESP (Throttled + Table Reuse)
-- ---------------------------------------------------------------------------
local espRoot = Instance.new("Folder")
espRoot.Name = randomName()
espRoot.Parent = getGuiParent()

local espObjects = {}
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
    else
        espAccumulator = CONFIG.ESP.UpdateInterval
    end
end

track(Players.PlayerRemoving:Connect(destroyEspObjects))

-- ---------------------------------------------------------------------------
espMod.updateEsp = updateEsp
espMod.setEsp = setEsp
espMod.cleanup = function()
    for player in pairs(espObjects) do destroyEspObjects(player) end
    pcall(function() espRoot:Destroy() end)
end
end

local aimMod = {}
do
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
    pcall(stepAim, dt)
end)

-- ---------------------------------------------------------------------------
aimMod.setAim = setAim
aimMod.cleanup = function()
    pcall(function() RunService:UnbindFromRenderStep(aimStepName) end)
    if aim.circle then
        pcall(function() aim.circle:Remove() end)
        pcall(function() aim.circle:Destroy() end)
        aim.circle = nil
    end
end
end

local tpMod = {}
do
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
tpMod.teleportTo = teleportTo
tpMod.teleportToPlayerByName = teleportToPlayerByName
tpMod.teleportToMouse = teleportToMouse
tpMod.saveCurrentCFrame = function()
    local root = getCharacterParts(LocalPlayer.Character)
    if root then savedCFrame = root.CFrame; notify("Posisi disimpan") else notify("Karakter belum siap") end
end
tpMod.returnSavedCFrame = function()
    if savedCFrame then teleportTo(savedCFrame) else notify("Belum ada posisi tersimpan") end
end
tpMod.hasSavedCFrame = function()
    return savedCFrame ~= nil
end
tpMod.cancel = function() teleportToken += 1 end
end

local flyMod = {}
do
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
flyMod.updateFly = updateFly
flyMod.setFly = setFly
flyMod.createFlyObjects = createFlyObjects
flyMod.destroyFlyObjects = destroyFlyObjects
flyMod.resetRefs = function() fly.attachment, fly.velocity, fly.orientation, fly.humanoid = nil, nil, nil, nil end
end

local spdMod = {}
do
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
spdMod.applySpeed = applySpeed
spdMod.restoreSpeed = restoreSpeed
spdMod.setSpeed = setSpeed
end

local nocMod = {}
do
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
nocMod.restoreNoclip = restoreNoclip
nocMod.setNoclip = setNoclip
end

local cdMod = {}
do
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
cdMod.timers = cooldownTimers
cdMod.scanAllTools = scanAllTools
cdMod.enforceCooldown = enforceCooldown
cdMod.restoreCooldowns = restoreCooldowns
cdMod.setCooldown = setCooldown
end

local avMod = {}
do
-- Alam Voice: Event-Driven Zero-Hook Instant Catch & Promo Modal Cache
-- ---------------------------------------------------------------------------

local avState = {
    lastClick = 0,
    lastCast = 0,
    statusLabel = nil,
    lastStatusText = "",
    cachedTitleLabel = nil,
    cachedContainer = nil,
    cachedTarget = nil,
    cachedGreenBtn = nil,
}

local function setCaptureStatus(text)
    if avState.statusLabel and avState.lastStatusText ~= text then
        avState.lastStatusText = text
        avState.statusLabel:Set(text)
    end
end

local function clickGuiObject(guiObj)
    if not guiObj or not guiObj:IsA("GuiObject") or not guiObj.Visible then
        return false
    end

    if typeof(firesignal) == "function" then
        if guiObj:IsA("GuiButton") then
            pcall(firesignal, guiObj.MouseButton1Click)
            pcall(firesignal, guiObj.MouseButton1Down)
            pcall(firesignal, guiObj.MouseButton1Up)
            pcall(firesignal, guiObj.Activated)
        end
        pcall(firesignal, guiObj.InputBegan)
    end

    local absPos = guiObj.AbsolutePosition
    local absSize = guiObj.AbsoluteSize
    if absSize.X > 0 and absSize.Y > 0 then
        local cx = absPos.X + (absSize.X * 0.5)
        local cy = absPos.Y + (absSize.Y * 0.5) + 36
        pcall(function()
            VirtualInputManager:SendMouseButtonEvent(cx, cy, 0, true, game, 1)
            VirtualInputManager:SendMouseButtonEvent(cx, cy, 0, false, game, 1)
        end)
        return true
    end
    return false
end

local function isCaptureTitleText(txt)
    local low = string.lower(txt or "")
    return string.find(low, "capture the", 1, true) ~= nil
        or string.find(low, "catch the", 1, true) ~= nil
        or string.find(low, "tangkap", 1, true) ~= nil
end

local function isPromoTitleText(txt)
    local low = string.lower(txt or "")
    return string.find(low, "pilih promosi", 1, true) ~= nil
end

local function findMovingAnimalTarget(container, titleLabel)
    if not container then
        return nil
    end

    local bestTarget = nil
    local bestArea = 0
    local containerArea = container.AbsoluteSize.X * container.AbsoluteSize.Y

    for _, child in ipairs(container:GetDescendants()) do
        if child ~= titleLabel and child:IsA("GuiObject") and child.Visible then
            local size = child.AbsoluteSize
            local isBar = (size.X > size.Y * 4) and (size.Y < 45)
            if not isBar and (child:IsA("ImageButton") or child:IsA("ImageLabel") or child:IsA("TextButton")) then
                local area = size.X * size.Y
                if area > 400 and area < (containerArea * 0.6) then
                    if area > bestArea then
                        bestArea = area
                        bestTarget = child
                    end
                end
            end
        end
    end

    return bestTarget
end

local function isGreenNetButtonCandidate(btn)
    if not btn or not (btn:IsA("ImageButton") or btn:IsA("TextButton")) then
        return false
    end
    local c = btn.BackgroundColor3
    if c.G > 0.45 and c.G > c.R * 1.15 and c.G > c.B * 1.3 then
        local camera = Workspace.CurrentCamera
        local viewportY = camera and camera.ViewportSize.Y or 1080
        if btn.AbsolutePosition.Y > (viewportY * 0.65) then
            return true
        end
    end
    return false
end

local function indexGuiElement(inst)
    if inst:IsA("TextLabel") then
        if isCaptureTitleText(inst.Text) then
            local container = inst.Parent
            if container and container:IsA("GuiObject") then
                avState.cachedTitleLabel = inst
                avState.cachedContainer = container
                avState.cachedTarget = nil
            end
        elseif isPromoTitleText(inst.Text) and chess then
            chess.cachedPromoHeader = inst
        end
    elseif inst:IsA("ImageButton") or inst:IsA("TextButton") then
        if isGreenNetButtonCandidate(inst) then
            avState.cachedGreenBtn = inst
        end
    end
end

for _, inst in ipairs(PlayerGui:GetDescendants()) do
    indexGuiElement(inst)
end

track(PlayerGui.DescendantAdded:Connect(function(inst)
    indexGuiElement(inst)
    if inst:IsA("TextLabel") then
        local conn
        conn = inst:GetPropertyChangedSignal("Text"):Connect(function()
            if not inst.Parent then
                conn:Disconnect()
                return
            end
            if isCaptureTitleText(inst.Text) and inst.Parent and inst.Parent:IsA("GuiObject") then
                avState.cachedTitleLabel = inst
                avState.cachedContainer = inst.Parent
                avState.cachedTarget = nil
            elseif isPromoTitleText(inst.Text) and chess then
                chess.cachedPromoHeader = inst
            end
        end)
        track(conn)
    end
end))

track(PlayerGui.DescendantRemoving:Connect(function(inst)
    if inst == avState.cachedTitleLabel or inst == avState.cachedContainer then
        avState.cachedTitleLabel = nil
        avState.cachedContainer = nil
        avState.cachedTarget = nil
    end
    if inst == avState.cachedGreenBtn then
        avState.cachedGreenBtn = nil
    end
    if chess and inst == chess.cachedPromoHeader then
        chess.cachedPromoHeader = nil
    end
end))

local function dumpNetAndGuiStructure()
    local lines = { "=== JOYTRIBE ALAM VOICE NET & GUI DUMP (ZERO-HOOK) ===" }

    local char = LocalPlayer.Character
    local tool = char and char:FindFirstChildWhichIsA("Tool")
    table.insert(lines, "Equipped Tool: " .. (tool and tool:GetFullName() or "Tidak ada"))

    if tool then
        for _, d in ipairs(tool:GetDescendants()) do
            table.insert(lines, string.format("  [Tool:%s] %s", d.ClassName, d:GetFullName()))
        end
    end

    table.insert(lines, "--- ScreenGui Aktif di PlayerGui ---")
    for _, gui in ipairs(PlayerGui:GetChildren()) do
        if gui:IsA("ScreenGui") and gui.Enabled then
            local hasRelevant = false
            for _, d in ipairs(gui:GetDescendants()) do
                local low = string.lower(d.Name .. " " .. (d:IsA("TextLabel") and d.Text or ""))
                if string.find(low, "capture", 1, true)
                    or string.find(low, "net", 1, true)
                    or string.find(low, "jaring", 1, true)
                    or string.find(low, "bug", 1, true)
                    or string.find(low, "catch", 1, true) then
                    hasRelevant = true
                    break
                end
            end
            if hasRelevant then
                table.insert(lines, "  [ScreenGui] " .. gui:GetFullName())
                for _, d in ipairs(gui:GetDescendants()) do
                    local extra = d:IsA("TextLabel") and (" Text='" .. d.Text .. "'") or ""
                    table.insert(lines, string.format("    [%s] %s%s", d.ClassName, d.Name, extra))
                end
            end
        end
    end

    table.insert(lines, "--- RemoteEvents Terkait Net / Catch / Animal / Bug ---")
    for _, rem in ipairs(ReplicatedStorage:GetDescendants()) do
        if rem:IsA("RemoteEvent") or rem:IsA("RemoteFunction") then
            local low = string.lower(rem.Name)
            if string.find(low, "catch", 1, true) or string.find(low, "net", 1, true) or string.find(low, "bug", 1, true)
                or string.find(low, "animal", 1, true) or string.find(low, "capture", 1, true) or string.find(low, "jaring", 1, true)
                or string.find(low, "fish", 1, true) or string.find(low, "tool", 1, true) or string.find(low, "minigame", 1, true) then
                table.insert(lines, string.format("  [%s] %s", rem.ClassName, rem:GetFullName()))
            end
        end
    end

    local out = table.concat(lines, "\n")
    if typeof(setclipboard) == "function" then
        setclipboard(out)
        return true, "Struktur Jaring, UI Capture & Remote tersalin ke Clipboard!"
    else
        return false, "Clipboard tidak tersedia di executor ini."
    end
end

local function stepZeroHookNetCatch()
    local titleLabel = avState.cachedTitleLabel
    local container = avState.cachedContainer
    local screenGui = titleLabel and titleLabel:FindFirstAncestorOfClass("ScreenGui")
    local isMinigameVisible = (titleLabel ~= nil and titleLabel.Parent ~= nil and titleLabel.Visible)
        and (container ~= nil and container.Parent ~= nil and container.Visible)
        and (screenGui ~= nil and screenGui.Enabled)

    if isMinigameVisible then
        setCaptureStatus("Status: TERDETEKSI -> " .. (titleLabel.Text or "Capture UI"))

        local target = avState.cachedTarget
        if not target or not target.Parent or not target.Visible then
            target = findMovingAnimalTarget(container, titleLabel)
            avState.cachedTarget = target
        end

        if target then
            if state.freezeMovingTarget then
                target.AnchorPoint = Vector2.new(0.5, 0.5)
                target.Position = UDim2.new(0.5, 0, 0.55, 0)
            end

            if state.autoCatchMinigame then
                local now = tick()
                if now - avState.lastClick >= CONFIG.AlamVoice.ClickInterval then
                    avState.lastClick = now
                    clickGuiObject(target)
                    if target.Parent and target.Parent:IsA("GuiButton") then
                        clickGuiObject(target.Parent)
                    end
                end
            end
        end
    else
        avState.cachedTarget = nil
        setCaptureStatus("Status: Menunggu UI 'Catch / Capture the ...'")

        if state.autoClickGreenButton then
            local now = tick()
            if now - avState.lastCast >= CONFIG.AlamVoice.CastInterval then
                local greenBtn = avState.cachedGreenBtn
                if greenBtn and greenBtn.Parent and greenBtn.Visible then
                    avState.lastCast = now
                    clickGuiObject(greenBtn)
                else
                    local char = LocalPlayer.Character
                    local tool = char and char:FindFirstChildWhichIsA("Tool")
                    if tool then
                        avState.lastCast = now
                        pcall(function()
                            tool:Activate()
                        end)
                    end
                end
            end
        end
    end
end

-- ---------------------------------------------------------------------------
-- Alam Voice: Economy Sell Remote & Gear Bypass (Pisang & Snowball)
-- ---------------------------------------------------------------------------
local avHooks = {
    snowballController = nil,
    snowballToolMod = nil,
    pisangToolMod = nil,
    pisangPlaceRF = nil,
    pisangAntiSlipRF = nil,
    snowballThrowRF = nil,
    economyGetSnapshotRF = nil,
    economySellAnimalsRF = nil,
    sellingNow = false,
    lastSnowballArgs = nil,
    lastPisangArgs = nil,
    namecallHooked = false,
    holdingClick = false,
    lastGearFire = 0,
}

local function installGearNamecallCapture()
    if avHooks.namecallHooked then
        return
    end
    if typeof(hookmetamethod) ~= "function" or typeof(getnamecallmethod) ~= "function" then
        return
    end
    avHooks.namecallHooked = true

    local oldNamecall
    oldNamecall = hookmetamethod(game, "__namecall", newcclosure(function(self, ...)
        local method = getnamecallmethod()
        if not checkcaller() and method == "InvokeServer" then
            if self == avHooks.snowballThrowRF then
                local captured = { ... }
                avHooks.lastSnowballArgs = captured
                if state.gearBypass and CONFIG.AlamVoice.BurstPerClick > 1 then
                    for _ = 2, CONFIG.AlamVoice.BurstPerClick do
                        task.spawn(function()
                            pcall(function()
                                oldNamecall(self, unpack(captured))
                            end)
                        end)
                    end
                end
            elseif self == avHooks.pisangPlaceRF then
                avHooks.lastPisangArgs = { ... }
            end
        end
        return oldNamecall(self, ...)
    end))
end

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

    if state.gearBypass then
        installGearNamecallCapture()
    end
    return true
end

local function sellAllAnimalsRemote(silent)
    if avHooks.sellingNow then
        return
    end
    initAlamVoiceServices()
    if not avHooks.economyGetSnapshotRF or not avHooks.economySellAnimalsRF then
        if not silent then
            notify("EconomyService tidak ditemukan (pastikan di map Alam Voice)")
        end
        return
    end

    avHooks.sellingNow = true
    task.spawn(function()
        local okSnap, snap = pcall(function()
            return avHooks.economyGetSnapshotRF:InvokeServer()
        end)

        if not okSnap or type(snap) ~= "table" or not snap.ok or type(snap.AnimalsCaught) ~= "table" then
            avHooks.sellingNow = false
            if not silent then
                notify("Gagal mengambil data tangkapan dari server")
            end
            return
        end

        local payload = {}
        local totalCount = 0
        for animalName, count in pairs(snap.AnimalsCaught) do
            if type(count) == "number" and count > 0 then
                payload[animalName] = count
                totalCount += count
            end
        end

        if totalCount <= 0 then
            avHooks.sellingNow = false
            if not silent then
                notify("Tidak ada hewan tangkapan untuk dijual")
            end
            return
        end

        local okSell, res = pcall(function()
            return avHooks.economySellAnimalsRF:InvokeServer(payload)
        end)
        avHooks.sellingNow = false

        if okSell and type(res) == "table" and res.ok then
            notify(res.message or ("Berhasil menjual " .. tostring(totalCount) .. " hewan"))
        elseif not silent then
            local msg = (type(res) == "table" and res.message) or tostring(res)
            notify("Sell gagal: " .. tostring(msg))
        end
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

local function patchToolModuleUpvaluesOnce()
    if typeof(getgc) ~= "function" or typeof(debug) ~= "table" or typeof(debug.getupvalues) ~= "function" then
        return 0
    end
    local patched = 0
    for _, obj in ipairs(getgc(true)) do
        if typeof(obj) == "function" and (not islclosure or islclosure(obj)) then
            local info = debug.getinfo(obj)
            local src = info and tostring(info.source or "") or ""
            if src:find("Pisang", 1, true) or src:find("Snowball", 1, true) then
                local ok, ups = pcall(debug.getupvalues, obj)
                if ok and type(ups) == "table" then
                    for idx, val in pairs(ups) do
                        if type(val) == "number" and (val > 10 or (val >= 0.1 and val <= 10 and val ~= 1)) then
                            pcall(debug.setupvalue, obj, idx, 0)
                            patched += 1
                        end
                    end
                end
            end
        end
    end
    return patched
end

local function setGearBypass(enabled)
    state.gearBypass = enabled
    initAlamVoiceServices()
    if enabled then
        resetControllerCooldownFields(avHooks.snowballController)
        resetControllerCooldownFields(avHooks.snowballToolMod)
        resetControllerCooldownFields(avHooks.pisangToolMod)
        local count = patchToolModuleUpvaluesOnce()
        notify("Gear Bypass ON (reset: " .. tostring(count) .. ")")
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
            pcall(function()
                tool:Activate()
            end)
        end

        task.spawn(function()
            local mouse = LocalPlayer:GetMouse()
            local targetPos = (mouse and mouse.Hit and mouse.Hit.Position)
                or (root.Position + root.CFrame.LookVector * 45)
            local originPos = root.Position + Vector3.new(0, 1.5, 0)
            local dir = (targetPos - originPos)
            local unitDir = dir.Magnitude > 0.01 and dir.Unit or root.CFrame.LookVector

            if avHooks.lastSnowballArgs and #avHooks.lastSnowballArgs > 0 then
                local argsCopy = table.clone(avHooks.lastSnowballArgs)
                for i = #argsCopy, 1, -1 do
                    if typeof(argsCopy[i]) == "Vector3" then
                        argsCopy[i] = targetPos
                        break
                    elseif typeof(argsCopy[i]) == "CFrame" then
                        argsCopy[i] = CFrame.lookAt(originPos, targetPos)
                        break
                    end
                end
                pcall(function()
                    avHooks.snowballThrowRF:InvokeServer(unpack(argsCopy))
                end)
            else
                pcall(function()
                    avHooks.snowballThrowRF:InvokeServer(targetPos, unitDir)
                end)
            end
        end)
    elseif gear == "Pisang" and avHooks.pisangPlaceRF then
        local tool = char and (char:FindFirstChild("Pisang") or char:FindFirstChildOfClass("Tool"))
        if tool then
            tool.Enabled = true
            pcall(function()
                tool:Activate()
            end)
        end

        task.spawn(function()
            if avHooks.lastPisangArgs and #avHooks.lastPisangArgs > 0 then
                local argsCopy = table.clone(avHooks.lastPisangArgs)
                for i = 1, #argsCopy do
                    if typeof(argsCopy[i]) == "Vector3" then
                        argsCopy[i] = root.Position - Vector3.new(0, 2.5, 0)
                    elseif typeof(argsCopy[i]) == "CFrame" then
                        argsCopy[i] = root.CFrame * CFrame.new(0, -2.5, -2)
                    end
                end
                pcall(function()
                    avHooks.pisangPlaceRF:InvokeServer(unpack(argsCopy))
                end)
            else
                pcall(function()
                    avHooks.pisangPlaceRF:InvokeServer()
                end)
            end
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
avMod.avState = avState
avMod.avHooks = avHooks
avMod.stepZeroHookNetCatch = stepZeroHookNetCatch
avMod.dumpNetAndGuiStructure = dumpNetAndGuiStructure
avMod.sellAllAnimalsRemote = sellAllAnimalsRemote
avMod.setGearBypass = setGearBypass
avMod.setAntiSlip = setAntiSlip
avMod.maintainGearVisualAndReadyState = maintainGearVisualAndReadyState
avMod.fireEquippedGearDirect = fireEquippedGearDirect
avMod.clickGuiObject = clickGuiObject
end

do
-- Super-GM Chess Engine (2800+ ELO Style: PeSTO Eval + Master Book + Anti-Shuffle)
-- ---------------------------------------------------------------------------
chess = {
    initialized = false,
    getStateRF = nil,
    moveRF = nil,
    tableUpdateRE = nil,
    commonCfg = nil,
    chessCfg = nil,
    states = {},
    updateConn = nil,
    busy = false,
    thinking = false,
    lastSyncAt = 0,
    lastEvalKey = nil,
    bestMove = nil,
    recommendedPromo = "RATU",
    turnReadyAt = 0,
    lastMoveKey = nil,
    animGraceUntil = 0,
    cachedTableId = nil,
    cachedTableModel = nil,
    cachedGeom = nil,
    lastGeomScanAt = 0,
    lastMiniBoardKey = nil,
    lastRenderedVisualKey = nil,
    markersVisible = false,
    cachedPromoHeader = nil,
    lastPromoClickAt = 0,
    promoBadge = nil,
    statusLabel = nil,
    lastStatusText = "",
    fromMarker = nil,
    fromBox = nil,
    toMarker = nil,
    toBox = nil,
    linePart = nil,
    miniGui = nil,
    miniCells = {},
    miniPieceTokens = {},
    miniPieceLabels = {},
    miniPieceStrokes = {},
    miniHeaderSide = nil,
    miniStatusText = nil,
    tt = {},
    ttSize = 0,
    killers1 = {},
    killers2 = {},
    history = {},
    gameHashes = {},
    recentMoveHistory = {},
    lastRepTableId = nil,
}

local function matchPromoTitleText(txt)
    local low = string.lower(txt or "")
    return string.find(low, "pilih promosi", 1, true) ~= nil
end

for _, inst in ipairs(PlayerGui:GetDescendants()) do
    if inst:IsA("TextLabel") and matchPromoTitleText(inst.Text) then
        chess.cachedPromoHeader = inst
        break
    end
end

local PROMO_CODE_TO_ID = {
    q = "RATU",
    r = "BENTENG",
    b = "GAJAH",
    n = "KUDA",
}

local MG_VALUE = { p = 82, n = 337, b = 365, r = 477, q = 1025, k = 20000 }
local EG_VALUE = { p = 94, n = 281, b = 297, r = 512, q = 936,  k = 20000 }
local SEE_VALUE = {
    p = 100, n = 325, b = 340, r = 500, q = 960, k = 20000,
    P = 100, N = 325, B = 340, R = 500, Q = 960, K = 20000,
}

local PHASE_WEIGHTS = {
    p = 0, n = 1, b = 1, r = 2, q = 4, k = 0,
}

local PST_PAWN_MG = {
    {   0,   0,   0,   0,   0,   0,   0,   0 },
    { -35,  -1, -20, -23, -15,  24,  38, -22 },
    { -26,  -4,  -4, -10,   3,   3,  33, -12 },
    { -27,  -2,  -5,  24,  28,   6,  10, -25 },
    { -14,  13,   6,  28,  32,  18,   7, -14 },
    {  -6,   7,  26,  35,  65,  56,  25, -20 },
    {  98, 134,  61,  95,  68, 126,  34, -11 },
    {   0,   0,   0,   0,   0,   0,   0,   0 },
}

local PST_PAWN_EG = {
    {   0,   0,   0,   0,   0,   0,   0,   0 },
    {  13,   8,   8,  10,  13,   0,   2,  -7 },
    {   4,   7,  -6,  1,   0,  -5,  -1,  -8 },
    {  13,   9,  -3,  -7,  -7,  -8,   3,  -1 },
    {  32,  24,  13,   5,  -2,   4,  17,  17 },
    {  94, 100,  85,  67,  56,  53,  82,  84 },
    { 178, 173, 158, 134, 147, 132, 165, 187 },
    {   0,   0,   0,   0,   0,   0,   0,   0 },
}

local PST_KNIGHT_MG = {
    {-105, -21, -58, -33, -17, -28, -19, -23 },
    { -29, -53, -12,  -3,  -1,  18, -14, -19 },
    { -23,  -9,  16,  14,  18,  24,  12, -16 },
    { -13,   4,  20,  22,  32,  20,  14,  -4 },
    {  -9,  17,  19,  53,  37,  69,  18,  22 },
    { -47,  60,  37,  65,  84, 129,  73,  44 },
    { -73, -41,  72,  36,  23,  62,   7, -17 },
    {-167, -89, -34, -49,  61, -97, -15,-107 },
}

local PST_KNIGHT_EG = {
    { -29, -51, -23, -15, -22, -18, -50, -64 },
    { -42, -20, -10,  -5,  -2, -20, -23, -44 },
    { -23,  -3,  -1,  15,  10,  -3, -20, -22 },
    { -18,  -6,  16,  25,  16,  17,   4, -18 },
    { -17,   3,  22,  22,  22,  11,   8, -18 },
    { -24, -20,  10,   9,  -1,  -9, -19, -41 },
    { -25,  -8, -25,  -2,  -9, -25, -24, -52 },
    { -58, -38, -13, -28, -31, -27, -63, -99 },
}

local PST_BISHOP_MG = {
    { -33,  -3, -14, -21, -13, -12, -39, -21 },
    {   4,  15,  16,   0,   7,  21,  33,   1 },
    {   0,  15,  18,  18,  20,  22,  12,   3 },
    {  -6,  13,  16,  28,  34,  16,  14,   1 },
    {  -4,   5,  19,  50,  37,  37,   7,  -2 },
    { -16,  37,  43,  40,  35,  50,  37,  -2 },
    { -26,  16, -18, -13,  30,  59,  18, -47 },
    { -29,   4, -82, -37, -25, -42,   7,  -8 },
}

local PST_BISHOP_EG = {
    { -23,  -9, -23,  -5,  -9, -16,  -5, -17 },
    { -14, -18,  -7,  -1,   4,  -9, -15, -27 },
    { -12,  -3,   8,  10,  13,   3,  -7, -15 },
    {  -6,   3,  13,  19,   7,  10,  -3,  -9 },
    {  -3,   9,  12,   9,  14,  10,   3,   2 },
    {   2,  -8,   0,  -1,  -2,   6,   0,   4 },
    {  -8,  -4,   7, -12,  -3, -13,  -4, -14 },
    { -14, -21, -11,  -8,  -7,  -9, -17, -24 },
}

local PST_ROOK_MG = {
    { -18, -12,  -2,   8,  10,   6, -12, -20 },
    { -28, -16, -12,  -4,  -2,  -8, -18, -30 },
    { -24, -14,  -8,  -2,   0,  -6, -14, -24 },
    { -22, -10,  -4,   2,   4,  -2, -10, -22 },
    { -18,  -6,   0,   6,   8,   2,  -6, -18 },
    { -12,   2,   8,  14,  16,  10,   2, -12 },
    {  24,  32,  36,  42,  42,  36,  32,  24 },
    {  18,  22,  26,  30,  30,  26,  22,  18 },
}

local PST_ROOK_EG = {
    {  -6,  -2,   2,   4,   4,   2,  -2,  -6 },
    {  -4,   0,   4,   6,   6,   4,   0,  -4 },
    {  -2,   2,   6,   8,   8,   6,   2,  -2 },
    {   2,   6,  10,  12,  12,  10,   6,   2 },
    {   6,  10,  14,  16,  16,  14,  10,   6 },
    {  10,  14,  18,  20,  20,  18,  14,  10 },
    {  18,  22,  24,  26,  26,  24,  22,  18 },
    {  14,  16,  18,  20,  20,  18,  16,  14 },
}

local PST_QUEEN_MG = {
    {  -1, -18,  -9,  10, -15, -25, -31, -50 },
    { -35,  -8,  11,   2,   8,  15,  -3,   1 },
    { -14,   2, -11,  -2,  -5,   2,  14,   5 },
    {  -9, -26,  -9, -10,  -2,  -4,   3,  -3 },
    { -27, -27, -16, -16,  -1,  17,  -2,   1 },
    { -13, -17,   7,   8,  29,  56,  47,  57 },
    { -24, -39,  -5,   1, -16,  57,  28,  54 },
    { -28,   0,  29,  12,  59,  44,  43,  45 },
}

local PST_QUEEN_EG = {
    { -33, -28, -22, -43,  -5, -32, -20, -41 },
    { -22, -23, -30, -16, -16, -23, -36, -32 },
    { -16, -27,  15,   6,   9,  17,  10,   5 },
    { -18,  28,  19,  47,  31,  34,  39,  23 },
    {   3,  22,  24,  45,  57,  40,  57,  36 },
    { -20,   6,   9,  49,  47,  35,  19,   9 },
    { -17,  20,  32,  41,  58,  25,  30,   0 },
    {  -9,  22,  22,  27,  27,  19,  10,  20 },
}

local PST_KING_MG = {
    { -15,  36,  12, -54,   8, -28,  24,  14 },
    {   1,   7,  -8, -64, -43, -16,   9,   8 },
    { -14, -14, -22, -46, -44, -30, -15, -27 },
    { -49,  -1, -27, -39, -46, -44, -33, -51 },
    { -17, -20, -12, -27, -30, -25, -14, -36 },
    {  -9,  24,   2, -16, -20,   6,  22, -22 },
    {  29,  -1, -20,  -7,  -8,  -4, -38, -29 },
    { -65,  23,  16, -15, -56, -34,   2,  13 },
}

local PST_KING_EG = {
    { -53, -34, -21, -11, -28, -14, -24, -43 },
    { -27, -11,   4,  13,  14,   4,  -5, -17 },
    { -19,  -3,  11,  21,  23,  16,   7,  -9 },
    { -18,  -4,  21,  24,  27,  23,   9, -11 },
    {  -8,  22,  24,  27,  26,  33,  26,   3 },
    {  10,  17,  23,  15,  20,  45,  44,  13 },
    { -12,  17,  14,  17,  17,  38,  23,  11 },
    { -74, -35, -18, -18, -11,  15,   4, -17 },
}

local PST_MG_BY_LOWER = {
    p = PST_PAWN_MG,
    n = PST_KNIGHT_MG,
    b = PST_BISHOP_MG,
    r = PST_ROOK_MG,
    q = PST_QUEEN_MG,
}

local PST_EG_BY_LOWER = {
    p = PST_PAWN_EG,
    n = PST_KNIGHT_EG,
    b = PST_BISHOP_EG,
    r = PST_ROOK_EG,
    q = PST_QUEEN_EG,
}

local FILES = { "a", "b", "c", "d", "e", "f", "g", "h" }

local function sqToFileRank(sq1)
    local idx = sq1 - 1
    local file0 = idx % 8
    local rank1 = math.floor(idx / 8) + 1
    return file0, rank1
end

local function frToSq1(file0, rank1)
    return (rank1 - 1) * 8 + file0 + 1
end

local function sqToAlgebraic(sq1)
    if type(sq1) ~= "number" or sq1 < 1 or sq1 > 64 then
        return "?"
    end
    local file0, rank1 = sqToFileRank(sq1)
    return (FILES[file0 + 1] or "?") .. tostring(rank1)
end

local function algToSq1(alg)
    if type(alg) ~= "string" or #alg < 2 then
        return nil
    end
    local fChar = string.lower(string.sub(alg, 1, 1))
    local rChar = string.sub(alg, 2, 2)
    local file0 = string.byte(fChar) - 97
    local rank1 = tonumber(rChar)
    if file0 < 0 or file0 > 7 or not rank1 or rank1 < 1 or rank1 > 8 then
        return nil
    end
    return frToSq1(file0, rank1)
end

local function setChessStatus(text)
    if chess.statusLabel and chess.lastStatusText ~= text then
        chess.lastStatusText = text
        chess.statusLabel:Set(text)
    end
end

local OPENING_BOOK_MASTER = {}
local OPENING_BOOK_POSITIONAL = {}
local OPENING_BOOK_SHARP = {}

local function registerOpeningLine(targetBook, uciLine, lineName)
    local b = table.create(64, ".")
    local initStr = "RNBQKBNRPPPPPPPP................................pppppppprnbqkbnr"
    for i = 1, 64 do
        b[i] = string.sub(initStr, i, i)
    end
    local turn = "w"

    for token in string.gmatch(uciLine, "%S+") do
        local fromAlg = string.sub(token, 1, 2)
        local toAlg = string.sub(token, 3, 4)
        local fSq = algToSq1(fromAlg)
        local tSq = algToSq1(toAlg)
        if not fSq or not tSq then
            break
        end

        local posKey = turn .. ":" .. table.concat(b)
        local list = targetBook[posKey]
        if not list then
            list = {}
            targetBook[posKey] = list
        end

        local exists = false
        for _, entry in ipairs(list) do
            if entry.fromSq == fSq and entry.toSq == tSq then
                exists = true
                break
            end
        end
        if not exists then
            table.insert(list, { fromSq = fSq, toSq = tSq, name = lineName })
        end

        local piece = b[fSq]
        b[fSq] = "."
        b[tSq] = piece
        if piece == "K" and fSq == 5 and tSq == 7 then
            b[8] = "."
            b[6] = "R"
        elseif piece == "K" and fSq == 5 and tSq == 3 then
            b[1] = "."
            b[4] = "R"
        elseif piece == "k" and fSq == 61 and tSq == 63 then
            b[64] = "."
            b[62] = "r"
        elseif piece == "k" and fSq == 61 and tSq == 59 then
            b[57] = "."
            b[60] = "r"
        end
        turn = (turn == "w") and "b" or "w"
    end
end

registerOpeningLine(OPENING_BOOK_MASTER, "e2e4 e7e5 g1f3 b8c6 f1b5 g8f6 e1g1 f6e4 d2d4 e4d6 b5c6 d7c6 d4e5 d6f5 d1d8 e8d8", "Ruy Lopez Berlin (2800+)")
registerOpeningLine(OPENING_BOOK_MASTER, "e2e4 e7e5 g1f3 b8c6 f1b5 a7a6 b5a4 g8f6 e1g1 f8e7 f1e1 b7b5 a4b3 d7d6 c2c3 e8g8 h2h3", "Ruy Lopez Closed Chigorin")
registerOpeningLine(OPENING_BOOK_MASTER, "e2e4 e7e5 g1f3 b8c6 f1c4 f8c5 c2c3 g8f6 d2d3 d7d6 e1g1 a7a6 a2a4 c5a7", "Giuoco Pianissimo (GM Main)")
registerOpeningLine(OPENING_BOOK_MASTER, "e2e4 c7c5 g1f3 d7d6 d2d4 c5d4 f3d4 g8f6 b1c3 a7a6 f1e2 e7e5 d4b3 f8e7 e1g1 e8g8", "Sicilian Najdorf Opocensky")
registerOpeningLine(OPENING_BOOK_MASTER, "e2e4 c7c5 g1f3 b8c6 d2d4 c5d4 f3d4 g8f6 b1c3 e7e5 d4b5 d7d6 c1g5 a7a6 b5a3 b7b5", "Sicilian Sveshnikov (2800+)")
registerOpeningLine(OPENING_BOOK_MASTER, "e2e4 c7c6 d2d4 d7d5 b1c3 d5e4 c3e4 c8f5 e4g3 f5g6 h2h4 h7h6 g1f3 b8d7 h4h5 g6h7 f1d3", "Caro-Kann Classical (GM)")
registerOpeningLine(OPENING_BOOK_MASTER, "e2e4 e7e6 d2d4 d7d5 b1c3 g8f6 e4e5 f6d7 f2f4 c7c5 g1f3 b8c6 c1e3", "French Steinitz Classical")
registerOpeningLine(OPENING_BOOK_MASTER, "d2d4 d7d5 c2c4 e7e6 b1c3 g8f6 c4d5 e6d5 c1g5 f8e7 e2e3 c7c6 f1d3 b8d7 d1c2 e8g8", "QGD Carlsbad Exchange (2800+)")
registerOpeningLine(OPENING_BOOK_MASTER, "d2d4 g8f6 c2c4 e7e6 g1f3 d7d5 b1c3 f8e7 c1f4 e8g8 e2e3 b8d7", "QGD Harrwitz Attack")
registerOpeningLine(OPENING_BOOK_MASTER, "d2d4 g8f6 c2c4 e7e6 b1c3 f8b4 e2e3 e8g8 f1d3 d7d5 g1f3 c7c5 e1g1", "Nimzo-Indian Rubinstein")

registerOpeningLine(OPENING_BOOK_POSITIONAL, "d2d4 g8f6 c2c4 e7e6 g1f3 d7d5 g2g3 f8e7 f1g2 e8g8 e1g1 d5c4 d1c2 a7a6 c2c4 b7b5", "Catalan Open (Carlsen/Kramnik)")
registerOpeningLine(OPENING_BOOK_POSITIONAL, "d2d4 g8f6 c2c4 e7e6 g1f3 d7d5 g2g3 f8e7 f1g2 e8g8 e1g1 c7c6 b1d2 b7b6", "Catalan Closed Mainline")
registerOpeningLine(OPENING_BOOK_POSITIONAL, "d2d4 d7d5 c1f4 g8f6 e2e3 c7c5 c2c3 b8c6 b1d2 e7e6 g1f3 f8d6 f4g3 e8g8 f1d3", "London System Master")
registerOpeningLine(OPENING_BOOK_POSITIONAL, "c2c4 e7e5 b1c3 g8f6 g1f3 b8c6 g2g3 d7d5 c4d5 f6d5 f1g2 d5b6 e1g1 f8e7", "English Four Knights")
registerOpeningLine(OPENING_BOOK_POSITIONAL, "g1f3 d7d5 g2g3 g8f6 f1g2 c7c6 e1g1 c8g4 d2d3 b8d7 b1d2 e7e5 e2e4", "King's Indian Attack (GM)")

registerOpeningLine(OPENING_BOOK_SHARP, "e2e4 c7c5 g1f3 d7d6 d2d4 c5d4 f3d4 g8f6 b1c3 a7a6 c1g5 e7e6 f2f4 f8e7 d1f3", "Sicilian Najdorf 6.Bg5")
registerOpeningLine(OPENING_BOOK_SHARP, "e2e4 c7c5 g1f3 e7e6 d2d4 c5d4 f3d4 b8c6 b1c3 d8c7 c1e3 a7a6 f1d3 g8f6 e1g1", "Sicilian Taimanov Main")
registerOpeningLine(OPENING_BOOK_SHARP, "d2d4 g8f6 c2c4 g7g6 b1c3 f8g7 e2e4 d7d6 g1f3 e8g8 f1e2 e7e5 e1g1 b8c6 d4d5 c6e7", "King's Indian Mar del Plata")
registerOpeningLine(OPENING_BOOK_SHARP, "d2d4 g8f6 c2c4 g7g6 b1c3 d7d5 c4d5 f6d5 e2e4 d5c3 b2c3 f8g7 f1c4 c7c5 g1e2", "Grunfeld Exchange (2800+)")
registerOpeningLine(OPENING_BOOK_SHARP, "e2e4 e7e6 d2d4 d7d5 b1c3 f8b4 e4e5 c7c5 a2a3 b4c3 b2c3 g8e7 d1g4", "French Winawer Poisoned")

local ZOBRIST_H1 = {}
local ZOBRIST_H2 = {}
local PIECE_HASH_IDS = {
    P = 1, N = 2, B = 3, R = 4, Q = 5, K = 6,
    p = 7, n = 8, b = 9, r = 10, q = 11, k = 12,
}
for sq = 1, 64 do
    ZOBRIST_H1[sq] = {}
    ZOBRIST_H2[sq] = {}
    for pid = 1, 12 do
        ZOBRIST_H1[sq][pid] = rng:NextInteger(0, 2147483647)
        ZOBRIST_H2[sq][pid] = rng:NextInteger(0, 4194303)
    end
end
local ZOBRIST_TURN_H1 = rng:NextInteger(0, 2147483647)
local ZOBRIST_TURN_H2 = rng:NextInteger(0, 4194303)
local ZOBRIST_CASTLE_H1 = {}
local ZOBRIST_CASTLE_H2 = {}
for mask = 0, 15 do
    ZOBRIST_CASTLE_H1[mask] = rng:NextInteger(0, 2147483647)
    ZOBRIST_CASTLE_H2[mask] = rng:NextInteger(0, 4194303)
end
local ZOBRIST_EP_H1 = {}
local ZOBRIST_EP_H2 = {}
for sq = 1, 64 do
    ZOBRIST_EP_H1[sq] = rng:NextInteger(0, 2147483647)
    ZOBRIST_EP_H2[sq] = rng:NextInteger(0, 4194303)
end

local function castleStrToMask(castleStr)
    if type(castleStr) ~= "string" then
        return 15
    end
    local m = 0
    if string.find(castleStr, "K", 1, true) then m += 1 end
    if string.find(castleStr, "Q", 1, true) then m += 2 end
    if string.find(castleStr, "k", 1, true) then m += 4 end
    if string.find(castleStr, "q", 1, true) then m += 8 end
    return m
end

local CASTLE_MASK_UPDATE = table.create(64, 15)
CASTLE_MASK_UPDATE[5] = bit32.bnot(3)
CASTLE_MASK_UPDATE[8] = bit32.bnot(1)
CASTLE_MASK_UPDATE[1] = bit32.bnot(2)
CASTLE_MASK_UPDATE[61] = bit32.bnot(12)
CASTLE_MASK_UPDATE[64] = bit32.bnot(4)
CASTLE_MASK_UPDATE[57] = bit32.bnot(8)

local PIECE_LOWER_MAP = {
    P = "p", N = "n", B = "b", R = "r", Q = "q", K = "k",
    p = "p", n = "n", b = "b", r = "r", q = "q", k = "k",
}
local IS_WHITE_PIECE = { P = true, N = true, B = true, R = true, Q = true, K = true }
local IS_BLACK_PIECE = { p = true, n = true, b = true, r = true, q = true, k = true }
local IS_NON_PAWN_W = { N = true, B = true, R = true, Q = true }
local IS_NON_PAWN_B = { n = true, b = true, r = true, q = true }
local PROMO_UPPER_MAP = { q = "Q", r = "R", b = "B", n = "N" }

local SQ_FILE0 = table.create(64, 0)
local SQ_RANK1 = table.create(64, 1)
for sq = 1, 64 do
    SQ_FILE0[sq] = (sq - 1) % 8
    SQ_RANK1[sq] = math.floor((sq - 1) / 8) + 1
end

local KNIGHT_DR = { -2, -2, -1, -1,  1, 1,  2, 2 }
local KNIGHT_DF = { -1,  1, -2,  2, -2, 2, -1, 1 }
local KING_DR   = { -1, -1, -1,  0, 0,  1, 1, 1 }
local KING_DF   = { -1,  0,  1, -1, 1, -1, 0, 1 }
local BISHOP_DR = { -1, -1,  1, 1 }
local BISHOP_DF = { -1,  1, -1, 1 }
local ROOK_DR   = { -1, 1,  0, 0 }
local ROOK_DF   = {  0, 0, -1, 1 }
local QUEEN_DR  = { -1, -1,  1, 1, -1, 1,  0, 0 }
local QUEEN_DF  = { -1,  1, -1, 1,  0, 0, -1, 1 }

local function createBoardState(boardStr, turnColor, castleStr, epSq)
    local grid = table.create(64, ".")
    local wKingSq, bKingSq = 5, 61
    local h1 = (turnColor == "b") and ZOBRIST_TURN_H1 or 0
    local h2 = (turnColor == "b") and ZOBRIST_TURN_H2 or 0

    for i = 1, 64 do
        local ch = string.sub(boardStr, i, i)
        if ch ~= "" and ch ~= " " then
            grid[i] = ch
            if ch == "K" then wKingSq = i
            elseif ch == "k" then bKingSq = i end
            local pid = PIECE_HASH_IDS[ch]
            if pid then
                h1 = bit32.bxor(h1, ZOBRIST_H1[i][pid])
                h2 = bit32.bxor(h2, ZOBRIST_H2[i][pid])
            end
        else
            grid[i] = "."
        end
    end

    local castleMask = castleStrToMask(castleStr)
    if grid[5] ~= "K" then castleMask = bit32.band(castleMask, bit32.bnot(3)) end
    if grid[8] ~= "R" then castleMask = bit32.band(castleMask, bit32.bnot(1)) end
    if grid[1] ~= "R" then castleMask = bit32.band(castleMask, bit32.bnot(2)) end
    if grid[61] ~= "k" then castleMask = bit32.band(castleMask, bit32.bnot(12)) end
    if grid[64] ~= "r" then castleMask = bit32.band(castleMask, bit32.bnot(4)) end
    if grid[57] ~= "r" then castleMask = bit32.band(castleMask, bit32.bnot(8)) end

    h1 = bit32.bxor(h1, ZOBRIST_CASTLE_H1[castleMask])
    h2 = bit32.bxor(h2, ZOBRIST_CASTLE_H2[castleMask])

    local validEp = (type(epSq) == "number" and epSq >= 1 and epSq <= 64) and epSq or 0
    if validEp > 0 then
        h1 = bit32.bxor(h1, ZOBRIST_EP_H1[validEp])
        h2 = bit32.bxor(h2, ZOBRIST_EP_H2[validEp])
    end

    return {
        grid = grid,
        turn = turnColor,
        castleMask = castleMask,
        epSq = validEp,
        wKingSq = wKingSq,
        bKingSq = bKingSq,
        h1 = h1,
        h2 = h2,
        undoStack = {},
        undoTop = 0,
    }
end

local function getBoardHash(st)
    return st.h1 * 4194304 + st.h2
end

local function isSquareAttacked(grid, trk, tfl, byColor)
    if byColor == "w" then
        local prk = trk - 1
        if prk >= 1 then
            local base = (prk - 1) * 8 + tfl + 1
            if tfl > 0 and grid[base - 1] == "P" then return true end
            if tfl < 7 and grid[base + 1] == "P" then return true end
        end

        for i = 1, 8 do
            local nrk, nfl = trk + KNIGHT_DR[i], tfl + KNIGHT_DF[i]
            if nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 then
                if grid[(nrk - 1) * 8 + nfl + 1] == "N" then return true end
            end
        end

        for i = 1, 8 do
            local krk, kfl = trk + KING_DR[i], tfl + KING_DF[i]
            if krk >= 1 and krk <= 8 and kfl >= 0 and kfl <= 7 then
                if grid[(krk - 1) * 8 + kfl + 1] == "K" then return true end
            end
        end

        for i = 1, 4 do
            local dr, df = ROOK_DR[i], ROOK_DF[i]
            local rrk, rfl = trk + dr, tfl + df
            while rrk >= 1 and rrk <= 8 and rfl >= 0 and rfl <= 7 do
                local p = grid[(rrk - 1) * 8 + rfl + 1]
                if p ~= "." then
                    if p == "R" or p == "Q" then return true end
                    break
                end
                rrk += dr
                rfl += df
            end
        end

        for i = 1, 4 do
            local dr, df = BISHOP_DR[i], BISHOP_DF[i]
            local rrk, rfl = trk + dr, tfl + df
            while rrk >= 1 and rrk <= 8 and rfl >= 0 and rfl <= 7 do
                local p = grid[(rrk - 1) * 8 + rfl + 1]
                if p ~= "." then
                    if p == "B" or p == "Q" then return true end
                    break
                end
                rrk += dr
                rfl += df
            end
        end
    else
        local prk = trk + 1
        if prk <= 8 then
            local base = (prk - 1) * 8 + tfl + 1
            if tfl > 0 and grid[base - 1] == "p" then return true end
            if tfl < 7 and grid[base + 1] == "p" then return true end
        end

        for i = 1, 8 do
            local nrk, nfl = trk + KNIGHT_DR[i], tfl + KNIGHT_DF[i]
            if nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 then
                if grid[(nrk - 1) * 8 + nfl + 1] == "n" then return true end
            end
        end

        for i = 1, 8 do
            local krk, kfl = trk + KING_DR[i], tfl + KING_DF[i]
            if krk >= 1 and krk <= 8 and kfl >= 0 and kfl <= 7 then
                if grid[(krk - 1) * 8 + kfl + 1] == "k" then return true end
            end
        end

        for i = 1, 4 do
            local dr, df = ROOK_DR[i], ROOK_DF[i]
            local rrk, rfl = trk + dr, tfl + df
            while rrk >= 1 and rrk <= 8 and rfl >= 0 and rfl <= 7 do
                local p = grid[(rrk - 1) * 8 + rfl + 1]
                if p ~= "." then
                    if p == "r" or p == "q" then return true end
                    break
                end
                rrk += dr
                rfl += df
            end
        end

        for i = 1, 4 do
            local dr, df = BISHOP_DR[i], BISHOP_DF[i]
            local rrk, rfl = trk + dr, tfl + df
            while rrk >= 1 and rrk <= 8 and rfl >= 0 and rfl <= 7 do
                local p = grid[(rrk - 1) * 8 + rfl + 1]
                if p ~= "." then
                    if p == "b" or p == "q" then return true end
                    break
                end
                rrk += dr
                rfl += df
            end
        end
    end

    return false
end

local function isKingInCheckState(st, color)
    local kingSq = (color == "w") and st.wKingSq or st.bKingSq
    local enemyColor = (color == "w") and "b" or "w"
    return isSquareAttacked(st.grid, SQ_RANK1[kingSq], SQ_FILE0[kingSq], enemyColor)
end

local function makeMove(st, mv)
    local grid = st.grid
    local fromSq = mv.fromSq
    local toSq = mv.toSq
    local movedPiece = grid[fromSq]
    local capturedPiece = grid[toSq]

    st.undoTop += 1
    local u = st.undoStack[st.undoTop]
    if not u then
        u = {}
        st.undoStack[st.undoTop] = u
    end

    u.movedPiece = movedPiece
    u.capturedPiece = capturedPiece
    u.castleMask = st.castleMask
    u.epSq = st.epSq
    u.wKingSq = st.wKingSq
    u.bKingSq = st.bKingSq
    u.h1 = st.h1
    u.h2 = st.h2
    u.epCapPiece = nil

    local h1, h2 = st.h1, st.h2

    if st.epSq > 0 then
        h1 = bit32.bxor(h1, ZOBRIST_EP_H1[st.epSq])
        h2 = bit32.bxor(h2, ZOBRIST_EP_H2[st.epSq])
    end

    local movedPid = PIECE_HASH_IDS[movedPiece]
    h1 = bit32.bxor(h1, ZOBRIST_H1[fromSq][movedPid])
    h2 = bit32.bxor(h2, ZOBRIST_H2[fromSq][movedPid])
    grid[fromSq] = "."

    if capturedPiece ~= "." then
        local capPid = PIECE_HASH_IDS[capturedPiece]
        h1 = bit32.bxor(h1, ZOBRIST_H1[toSq][capPid])
        h2 = bit32.bxor(h2, ZOBRIST_H2[toSq][capPid])
    end

    if mv.epCaptureSq then
        local epSqCap = mv.epCaptureSq
        local epVictim = grid[epSqCap]
        u.epCapPiece = epVictim
        if epVictim ~= "." then
            local epPid = PIECE_HASH_IDS[epVictim]
            h1 = bit32.bxor(h1, ZOBRIST_H1[epSqCap][epPid])
            h2 = bit32.bxor(h2, ZOBRIST_H2[epSqCap][epPid])
            grid[epSqCap] = "."
        end
    end

    local placedPiece = movedPiece
    if mv.promo then
        placedPiece = IS_WHITE_PIECE[movedPiece] and (PROMO_UPPER_MAP[mv.promo] or "Q") or mv.promo
    end
    grid[toSq] = placedPiece
    local placedPid = PIECE_HASH_IDS[placedPiece]
    h1 = bit32.bxor(h1, ZOBRIST_H1[toSq][placedPid])
    h2 = bit32.bxor(h2, ZOBRIST_H2[toSq][placedPid])

    if mv.rookFromSq and mv.rookToSq then
        local rFrom, rTo = mv.rookFromSq, mv.rookToSq
        local rookPiece = grid[rFrom]
        local rookPid = PIECE_HASH_IDS[rookPiece]
        h1 = bit32.bxor(h1, ZOBRIST_H1[rFrom][rookPid], ZOBRIST_H1[rTo][rookPid])
        h2 = bit32.bxor(h2, ZOBRIST_H2[rFrom][rookPid], ZOBRIST_H2[rTo][rookPid])
        grid[rTo] = rookPiece
        grid[rFrom] = "."
    end

    if movedPiece == "K" then
        st.wKingSq = toSq
    elseif movedPiece == "k" then
        st.bKingSq = toSq
    end

    local oldCastle = st.castleMask
    local newCastle = bit32.band(oldCastle, CASTLE_MASK_UPDATE[fromSq], CASTLE_MASK_UPDATE[toSq])
    if newCastle ~= oldCastle then
        h1 = bit32.bxor(h1, ZOBRIST_CASTLE_H1[oldCastle], ZOBRIST_CASTLE_H1[newCastle])
        h2 = bit32.bxor(h2, ZOBRIST_CASTLE_H2[oldCastle], ZOBRIST_CASTLE_H2[newCastle])
        st.castleMask = newCastle
    end

    local newEp = mv.doublePawnEpSq or 0
    st.epSq = newEp
    if newEp > 0 then
        h1 = bit32.bxor(h1, ZOBRIST_EP_H1[newEp])
        h2 = bit32.bxor(h2, ZOBRIST_EP_H2[newEp])
    end

    st.turn = (st.turn == "w") and "b" or "w"
    h1 = bit32.bxor(h1, ZOBRIST_TURN_H1)
    h2 = bit32.bxor(h2, ZOBRIST_TURN_H2)

    st.h1 = h1
    st.h2 = h2
end

local function unmakeMove(st, mv)
    local u = st.undoStack[st.undoTop]
    st.undoTop -= 1

    local grid = st.grid
    st.turn = (st.turn == "w") and "b" or "w"
    st.castleMask = u.castleMask
    st.epSq = u.epSq
    st.wKingSq = u.wKingSq
    st.bKingSq = u.bKingSq
    st.h1 = u.h1
    st.h2 = u.h2

    if mv.rookFromSq and mv.rookToSq then
        grid[mv.rookFromSq] = grid[mv.rookToSq]
        grid[mv.rookToSq] = "."
    end

    grid[mv.fromSq] = u.movedPiece
    grid[mv.toSq] = u.capturedPiece

    if mv.epCaptureSq and u.epCapPiece then
        grid[mv.epCaptureSq] = u.epCapPiece
    end
end

local function makeNullMove(st)
    st.undoTop += 1
    local u = st.undoStack[st.undoTop]
    if not u then
        u = {}
        st.undoStack[st.undoTop] = u
    end
    u.epSq = st.epSq
    u.h1 = st.h1
    u.h2 = st.h2

    local h1, h2 = st.h1, st.h2
    if st.epSq > 0 then
        h1 = bit32.bxor(h1, ZOBRIST_EP_H1[st.epSq])
        h2 = bit32.bxor(h2, ZOBRIST_EP_H2[st.epSq])
        st.epSq = 0
    end
    st.turn = (st.turn == "w") and "b" or "w"
    st.h1 = bit32.bxor(h1, ZOBRIST_TURN_H1)
    st.h2 = bit32.bxor(h2, ZOBRIST_TURN_H2)
end

local function unmakeNullMove(st)
    local u = st.undoStack[st.undoTop]
    st.undoTop -= 1
    st.turn = (st.turn == "w") and "b" or "w"
    st.epSq = u.epSq
    st.h1 = u.h1
    st.h2 = u.h2
end

local function getSmallestAttacker(grid, trk, tfl, byColor)
    if byColor == "w" then
        local prk = trk - 1
        if prk >= 1 then
            local base = (prk - 1) * 8 + tfl + 1
            if tfl > 0 and grid[base - 1] == "P" then return base - 1, 100 end
            if tfl < 7 and grid[base + 1] == "P" then return base + 1, 100 end
        end

        for i = 1, 8 do
            local nrk, nfl = trk + KNIGHT_DR[i], tfl + KNIGHT_DF[i]
            if nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 then
                local sq = (nrk - 1) * 8 + nfl + 1
                if grid[sq] == "N" then return sq, 325 end
            end
        end

        for i = 1, 4 do
            local dr, df = BISHOP_DR[i], BISHOP_DF[i]
            local rrk, rfl = trk + dr, tfl + df
            while rrk >= 1 and rrk <= 8 and rfl >= 0 and rfl <= 7 do
                local sq = (rrk - 1) * 8 + rfl + 1
                local p = grid[sq]
                if p ~= "." then
                    if p == "B" then return sq, 340 end
                    break
                end
                rrk += dr
                rfl += df
            end
        end

        for i = 1, 4 do
            local dr, df = ROOK_DR[i], ROOK_DF[i]
            local rrk, rfl = trk + dr, tfl + df
            while rrk >= 1 and rrk <= 8 and rfl >= 0 and rfl <= 7 do
                local sq = (rrk - 1) * 8 + rfl + 1
                local p = grid[sq]
                if p ~= "." then
                    if p == "R" then return sq, 500 end
                    break
                end
                rrk += dr
                rfl += df
            end
        end

        for i = 1, 8 do
            local dr, df = QUEEN_DR[i], QUEEN_DF[i]
            local rrk, rfl = trk + dr, tfl + df
            while rrk >= 1 and rrk <= 8 and rfl >= 0 and rfl <= 7 do
                local sq = (rrk - 1) * 8 + rfl + 1
                local p = grid[sq]
                if p ~= "." then
                    if p == "Q" then return sq, 960 end
                    break
                end
                rrk += dr
                rfl += df
            end
        end

        for i = 1, 8 do
            local krk, kfl = trk + KING_DR[i], tfl + KING_DF[i]
            if krk >= 1 and krk <= 8 and kfl >= 0 and kfl <= 7 then
                local sq = (krk - 1) * 8 + kfl + 1
                if grid[sq] == "K" then return sq, 20000 end
            end
        end
    else
        local prk = trk + 1
        if prk <= 8 then
            local base = (prk - 1) * 8 + tfl + 1
            if tfl > 0 and grid[base - 1] == "p" then return base - 1, 100 end
            if tfl < 7 and grid[base + 1] == "p" then return base + 1, 100 end
        end

        for i = 1, 8 do
            local nrk, nfl = trk + KNIGHT_DR[i], tfl + KNIGHT_DF[i]
            if nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 then
                local sq = (nrk - 1) * 8 + nfl + 1
                if grid[sq] == "n" then return sq, 325 end
            end
        end

        for i = 1, 4 do
            local dr, df = BISHOP_DR[i], BISHOP_DF[i]
            local rrk, rfl = trk + dr, tfl + df
            while rrk >= 1 and rrk <= 8 and rfl >= 0 and rfl <= 7 do
                local sq = (rrk - 1) * 8 + rfl + 1
                local p = grid[sq]
                if p ~= "." then
                    if p == "b" then return sq, 340 end
                    break
                end
                rrk += dr
                rfl += df
            end
        end

        for i = 1, 4 do
            local dr, df = ROOK_DR[i], ROOK_DF[i]
            local rrk, rfl = trk + dr, tfl + df
            while rrk >= 1 and rrk <= 8 and rfl >= 0 and rfl <= 7 do
                local sq = (rrk - 1) * 8 + rfl + 1
                local p = grid[sq]
                if p ~= "." then
                    if p == "r" then return sq, 500 end
                    break
                end
                rrk += dr
                rfl += df
            end
        end

        for i = 1, 8 do
            local dr, df = QUEEN_DR[i], QUEEN_DF[i]
            local rrk, rfl = trk + dr, tfl + df
            while rrk >= 1 and rrk <= 8 and rfl >= 0 and rfl <= 7 do
                local sq = (rrk - 1) * 8 + rfl + 1
                local p = grid[sq]
                if p ~= "." then
                    if p == "q" then return sq, 960 end
                    break
                end
                rrk += dr
                rfl += df
            end
        end

        for i = 1, 8 do
            local krk, kfl = trk + KING_DR[i], tfl + KING_DF[i]
            if krk >= 1 and krk <= 8 and kfl >= 0 and kfl <= 7 then
                local sq = (krk - 1) * 8 + kfl + 1
                if grid[sq] == "k" then return sq, 20000 end
            end
        end
    end

    return nil, 0
end

local seeGain = table.create(32, 0)
local seeSavedSqs = table.create(32, 0)
local seeSavedPcs = table.create(32, ".")

local function evaluateSEE(st, mv)
    local grid = st.grid
    local fromSq = mv.fromSq
    local toSq = mv.toSq
    local targetVal = (grid[toSq] ~= "." and SEE_VALUE[grid[toSq]]) or (mv.epCaptureSq and 100 or 0)
    if targetVal == 0 and not mv.promo then
        return 0
    end

    local attPiece = grid[fromSq]
    local attVal = SEE_VALUE[attPiece] or 100
    if mv.promo then
        local promoVal = SEE_VALUE[mv.promo] or 960
        targetVal += (promoVal - 100)
        attVal = promoVal
    end

    if targetVal >= attVal + 140 then
        return targetVal - attVal
    end

    local d = 1
    seeGain[1] = targetVal
    local savedCount = 1
    seeSavedSqs[1] = fromSq
    seeSavedPcs[1] = attPiece
    grid[fromSq] = "."

    if mv.epCaptureSq then
        savedCount += 1
        seeSavedSqs[savedCount] = mv.epCaptureSq
        seeSavedPcs[savedCount] = grid[mv.epCaptureSq]
        grid[mv.epCaptureSq] = "."
    end

    local side = (st.turn == "w") and "b" or "w"
    local tfl, trk = SQ_FILE0[toSq], SQ_RANK1[toSq]

    while d < 24 do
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

local PROMO_PIECES = { "q", "n", "r", "b" }
local MVV_VICTIM_SCORE = {
    q = 9600, Q = 9600,
    r = 5000, R = 5000,
    b = 3400, B = 3400,
    n = 3250, N = 3250,
    p = 1000, P = 1000,
}
local LVA_ATTACKER_PENALTY = {
    p = 10, P = 10,
    n = 32, N = 32,
    b = 34, B = 34,
    r = 50, R = 50,
    q = 96, Q = 96,
    k = 120, K = 120,
}

local function sortMovesByOrder(moves, n)
    for i = 2, n do
        local cur = moves[i]
        local curOrd = cur.order
        local j = i - 1
        while j >= 1 and moves[j].order < curOrd do
            moves[j + 1] = moves[j]
            j -= 1
        end
        moves[j + 1] = cur
    end
end

local function generatePseudoMoves(st, capturesOnly, ttFrom, ttTo, k1, k2)
    local grid = st.grid
    local turnColor = st.turn
    local isWhiteTurn = (turnColor == "w")
    local ownMap = isWhiteTurn and IS_WHITE_PIECE or IS_BLACK_PIECE
    local enemyMap = isWhiteTurn and IS_BLACK_PIECE or IS_WHITE_PIECE
    local enemyColor = isWhiteTurn and "b" or "w"
    local castleMask = st.castleMask
    local epSq = st.epSq
    local historyTbl = chess.history
    local moves = {}
    local moveCount = 0

    local function pushMove(fromSq, toSq, promo, doublePawnEpSq, epCaptureSq, rookFromSq, rookToSq)
        local cap = grid[toSq]
        local isCapture = (cap ~= ".") or (epCaptureSq ~= nil)
        if capturesOnly and not isCapture and not promo then
            return
        end

        local score = 0
        if ttFrom and fromSq == ttFrom and toSq == ttTo then
            score = 600000
        elseif isCapture then
            local victimScore = (cap ~= "." and MVV_VICTIM_SCORE[cap]) or 1000
            local attPen = LVA_ATTACKER_PENALTY[grid[fromSq]] or 10
            score = 120000 + victimScore - attPen
        elseif promo then
            if promo == "q" then
                score = 110000
            elseif promo == "n" then
                score = 75000
            else
                score = 20000
            end
        else
            if k1 and fromSq == k1[1] and toSq == k1[2] then
                score = 92000
            elseif k2 and fromSq == k2[1] and toSq == k2[2] then
                score = 86000
            elseif rookFromSq then
                score = 45000
            else
                score = historyTbl[fromSq * 64 + toSq] or 0
            end
        end

        moveCount += 1
        moves[moveCount] = {
            fromSq = fromSq,
            toSq = toSq,
            promo = promo,
            doublePawnEpSq = doublePawnEpSq,
            epCaptureSq = epCaptureSq,
            rookFromSq = rookFromSq,
            rookToSq = rookToSq,
            isCapture = isCapture,
            order = score,
        }
    end

    for sq = 1, 64 do
        local p = grid[sq]
        if ownMap[p] then
            local fl = SQ_FILE0[sq]
            local rk = SQ_RANK1[sq]
            local low = PIECE_LOWER_MAP[p]

            if low == "p" then
                local dir = isWhiteTurn and 1 or -1
                local startRk = isWhiteTurn and 2 or 7
                local promoRk = isWhiteTurn and 8 or 1
                local nrk = rk + dir

                if nrk >= 1 and nrk <= 8 then
                    local fwdSq = (nrk - 1) * 8 + fl + 1
                    if grid[fwdSq] == "." then
                        if nrk == promoRk then
                            for i = 1, 4 do
                                pushMove(sq, fwdSq, PROMO_PIECES[i])
                            end
                        else
                            pushMove(sq, fwdSq)
                        end

                        if not capturesOnly and rk == startRk then
                            local nrk2 = rk + dir * 2
                            local fwd2Sq = (nrk2 - 1) * 8 + fl + 1
                            if grid[fwd2Sq] == "." then
                                pushMove(sq, fwd2Sq, nil, fwdSq)
                            end
                        end
                    end

                    if fl > 0 then
                        local diagSq = fwdSq - 1
                        if enemyMap[grid[diagSq]] then
                            if nrk == promoRk then
                                for i = 1, 4 do
                                    pushMove(sq, diagSq, PROMO_PIECES[i])
                                end
                            else
                                pushMove(sq, diagSq)
                            end
                        elseif epSq > 0 and diagSq == epSq then
                            pushMove(sq, diagSq, nil, nil, sq - 1)
                        end
                    end

                    if fl < 7 then
                        local diagSq = fwdSq + 1
                        if enemyMap[grid[diagSq]] then
                            if nrk == promoRk then
                                for i = 1, 4 do
                                    pushMove(sq, diagSq, PROMO_PIECES[i])
                                end
                            else
                                pushMove(sq, diagSq)
                            end
                        elseif epSq > 0 and diagSq == epSq then
                            pushMove(sq, diagSq, nil, nil, sq + 1)
                        end
                    end
                end
            elseif low == "n" then
                for i = 1, 8 do
                    local nrk, nfl = rk + KNIGHT_DR[i], fl + KNIGHT_DF[i]
                    if nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 then
                        local toSq = (nrk - 1) * 8 + nfl + 1
                        if not ownMap[grid[toSq]] then
                            pushMove(sq, toSq)
                        end
                    end
                end
            elseif low == "b" then
                for i = 1, 4 do
                    local dr, df = BISHOP_DR[i], BISHOP_DF[i]
                    local nrk, nfl = rk + dr, fl + df
                    while nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 do
                        local toSq = (nrk - 1) * 8 + nfl + 1
                        local tp = grid[toSq]
                        if tp == "." then
                            pushMove(sq, toSq)
                        elseif enemyMap[tp] then
                            pushMove(sq, toSq)
                            break
                        else
                            break
                        end
                        nrk += dr
                        nfl += df
                    end
                end
            elseif low == "r" then
                for i = 1, 4 do
                    local dr, df = ROOK_DR[i], ROOK_DF[i]
                    local nrk, nfl = rk + dr, fl + df
                    while nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 do
                        local toSq = (nrk - 1) * 8 + nfl + 1
                        local tp = grid[toSq]
                        if tp == "." then
                            pushMove(sq, toSq)
                        elseif enemyMap[tp] then
                            pushMove(sq, toSq)
                            break
                        else
                            break
                        end
                        nrk += dr
                        nfl += df
                    end
                end
            elseif low == "q" then
                for i = 1, 8 do
                    local dr, df = QUEEN_DR[i], QUEEN_DF[i]
                    local nrk, nfl = rk + dr, fl + df
                    while nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 do
                        local toSq = (nrk - 1) * 8 + nfl + 1
                        local tp = grid[toSq]
                        if tp == "." then
                            pushMove(sq, toSq)
                        elseif enemyMap[tp] then
                            pushMove(sq, toSq)
                            break
                        else
                            break
                        end
                        nrk += dr
                        nfl += df
                    end
                end
            elseif low == "k" then
                for i = 1, 8 do
                    local nrk, nfl = rk + KING_DR[i], fl + KING_DF[i]
                    if nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 then
                        local toSq = (nrk - 1) * 8 + nfl + 1
                        if not ownMap[grid[toSq]] then
                            pushMove(sq, toSq)
                        end
                    end
                end

                if not capturesOnly then
                    local homeRk = isWhiteTurn and 1 or 8
                    local rookChar = isWhiteTurn and "R" or "r"
                    local ksBit = isWhiteTurn and 1 or 4
                    local qsBit = isWhiteTurn and 2 or 8
                    local allowKs = bit32.band(castleMask, ksBit) ~= 0
                    local allowQs = bit32.band(castleMask, qsBit) ~= 0

                    if rk == homeRk and fl == 4 and not isSquareAttacked(grid, homeRk, 4, enemyColor) then
                        local homeBase = (homeRk - 1) * 8
                        if allowKs and grid[homeBase + 8] == rookChar
                            and grid[homeBase + 6] == "." and grid[homeBase + 7] == "."
                            and not isSquareAttacked(grid, homeRk, 5, enemyColor)
                            and not isSquareAttacked(grid, homeRk, 6, enemyColor) then
                            pushMove(sq, homeBase + 7, nil, nil, nil, homeBase + 8, homeBase + 6)
                        end
                        if allowQs and grid[homeBase + 1] == rookChar
                            and grid[homeBase + 4] == "." and grid[homeBase + 3] == "." and grid[homeBase + 2] == "."
                            and not isSquareAttacked(grid, homeRk, 3, enemyColor)
                            and not isSquareAttacked(grid, homeRk, 2, enemyColor) then
                            pushMove(sq, homeBase + 3, nil, nil, nil, homeBase + 1, homeBase + 4)
                        end
                    end
                end
            end
        end
    end

    if moveCount > 1 then
        sortMovesByOrder(moves, moveCount)
    end

    return moves
end

local function generateStrictlyLegalMoves(st)
    local side = st.turn
    local pseudo = generatePseudoMoves(st, false)
    local legal = {}
    local n = 0
    for i = 1, #pseudo do
        local mv = pseudo[i]
        makeMove(st, mv)
        if not isKingInCheckState(st, side) then
            n += 1
            legal[n] = mv
        end
        unmakeMove(st, mv)
    end
    return legal
end

local wPawnsByFile = table.create(8, 0)
local bPawnsByFile = table.create(8, 0)
local wMaxPawnRk = table.create(8, 0)
local bMinPawnRk = table.create(8, 9)

local PASSED_PAWN_BONUS_MG = { 0,  6, 14, 24, 44,  78, 130, 0 }
local PASSED_PAWN_BONUS_EG = { 0, 14, 26, 46, 82, 138, 215, 0 }

local function countPieceMobility(grid, sq, low, ownMap)
    local fl = SQ_FILE0[sq]
    local rk = SQ_RANK1[sq]
    local count = 0

    if low == "n" then
        for i = 1, 8 do
            local nrk, nfl = rk + KNIGHT_DR[i], fl + KNIGHT_DF[i]
            if nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 then
                if not ownMap[grid[(nrk - 1) * 8 + nfl + 1]] then
                    count += 1
                end
            end
        end
    elseif low == "b" then
        for i = 1, 4 do
            local dr, df = BISHOP_DR[i], BISHOP_DF[i]
            local nrk, nfl = rk + dr, fl + df
            while nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 do
                local tp = grid[(nrk - 1) * 8 + nfl + 1]
                if tp == "." then
                    count += 1
                elseif not ownMap[tp] then
                    count += 1
                    break
                else
                    break
                end
                nrk += dr
                nfl += df
            end
        end
    elseif low == "r" then
        for i = 1, 4 do
            local dr, df = ROOK_DR[i], ROOK_DF[i]
            local nrk, nfl = rk + dr, fl + df
            while nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 do
                local tp = grid[(nrk - 1) * 8 + nfl + 1]
                if tp == "." then
                    count += 1
                elseif not ownMap[tp] then
                    count += 1
                    break
                else
                    break
                end
                nrk += dr
                nfl += df
            end
        end
    elseif low == "q" then
        for i = 1, 8 do
            local dr, df = QUEEN_DR[i], QUEEN_DF[i]
            local nrk, nfl = rk + dr, fl + df
            while nrk >= 1 and nrk <= 8 and nfl >= 0 and nfl <= 7 do
                local tp = grid[(nrk - 1) * 8 + nfl + 1]
                if tp == "." then
                    count += 1
                elseif not ownMap[tp] then
                    count += 1
                    break
                else
                    break
                end
                nrk += dr
                nfl += df
            end
        end
    end

    return count
end

local function evaluateKingZoneDanger(grid, kingSq, defenderColor)
    local attackerColor = (defenderColor == "w") and "b" or "w"
    local kFl = SQ_FILE0[kingSq]
    local kRk = SQ_RANK1[kingSq]
    local danger = 0

    for dr = -1, 1 do
        local nrk = kRk + dr
        if nrk >= 1 and nrk <= 8 then
            for df = -1, 1 do
                local nfl = kFl + df
                if nfl >= 0 and nfl <= 7 and not (dr == 0 and df == 0) then
                    if isSquareAttacked(grid, nrk, nfl, attackerColor) then
                        danger += 16
                    end
                end
            end
        end
    end

    return danger
end

local function evaluateState(st)
    local grid = st.grid
    local whiteMg, blackMg = 0, 0
    local whiteEg, blackEg = 0, 0
    local phase = 0
    local wBishops, bBishops = 0, 0
    local wUndeveloped, bUndeveloped = 0, 0
    local wQueenMoved, bQueenMoved = false, false
    local wHangingPen, bHangingPen = 0, 0

    for f = 1, 8 do
        wPawnsByFile[f] = 0
        bPawnsByFile[f] = 0
        wMaxPawnRk[f] = 0
        bMinPawnRk[f] = 9
    end

    for sq = 1, 64 do
        local p = grid[sq]
        if p ~= "." then
            local fl = SQ_FILE0[sq]
            local rk = SQ_RANK1[sq]
            local fIdx = fl + 1
            local low = PIECE_LOWER_MAP[p]
            phase += PHASE_WEIGHTS[low] or 0

            if IS_WHITE_PIECE[p] then
                if low ~= "k" then
                    local mgTbl = PST_MG_BY_LOWER[low]
                    local egTbl = PST_EG_BY_LOWER[low]
                    whiteMg += MG_VALUE[low] + (mgTbl and mgTbl[rk][fIdx] or 0)
                    whiteEg += EG_VALUE[low] + (egTbl and egTbl[rk][fIdx] or 0)

                    if isSquareAttacked(grid, rk, fl, "b") and not isSquareAttacked(grid, rk, fl, "w") then
                        wHangingPen += math.floor(MG_VALUE[low] * 0.22)
                    end

                    if low == "p" then
                        wPawnsByFile[fIdx] += 1
                        if rk > wMaxPawnRk[fIdx] then wMaxPawnRk[fIdx] = rk end
                        if (fl == 3 or fl == 4) and (rk == 4 or rk == 5) then
                            whiteMg += 14
                        end
                    elseif low == "b" then
                        wBishops += 1
                        if rk == 1 and (fl == 2 or fl == 5) then wUndeveloped += 1 end
                        local mob = countPieceMobility(grid, sq, "b", IS_WHITE_PIECE)
                        whiteMg += mob * 4
                        whiteEg += mob * 5
                    elseif low == "n" then
                        if rk == 1 and (fl == 1 or fl == 6) then wUndeveloped += 1 end
                        local mob = countPieceMobility(grid, sq, "n", IS_WHITE_PIECE)
                        whiteMg += mob * 4
                        whiteEg += mob * 4
                    elseif low == "q" then
                        if sq ~= 4 then wQueenMoved = true end
                        local mob = countPieceMobility(grid, sq, "q", IS_WHITE_PIECE)
                        whiteMg += mob * 2
                        whiteEg += mob * 3
                    elseif low == "r" then
                        if rk == 7 then
                            whiteMg += 32
                            whiteEg += 42
                        end
                        local mob = countPieceMobility(grid, sq, "r", IS_WHITE_PIECE)
                        whiteMg += mob * 2
                        whiteEg += mob * 4
                        if rk == 1 and wUndeveloped >= 2 and (sq == 2 or sq == 3 or sq == 7) then
                            whiteMg -= 38
                        end
                    end
                end
            else
                if low ~= "k" then
                    local mirrorRk = 9 - rk
                    local mgTbl = PST_MG_BY_LOWER[low]
                    local egTbl = PST_EG_BY_LOWER[low]
                    blackMg += MG_VALUE[low] + (mgTbl and mgTbl[mirrorRk][fIdx] or 0)
                    blackEg += EG_VALUE[low] + (egTbl and egTbl[mirrorRk][fIdx] or 0)

                    if isSquareAttacked(grid, rk, fl, "w") and not isSquareAttacked(grid, rk, fl, "b") then
                        bHangingPen += math.floor(MG_VALUE[low] * 0.22)
                    end

                    if low == "p" then
                        bPawnsByFile[fIdx] += 1
                        if rk < bMinPawnRk[fIdx] then bMinPawnRk[fIdx] = rk end
                        if (fl == 3 or fl == 4) and (rk == 4 or rk == 5) then
                            blackMg += 14
                        end
                    elseif low == "b" then
                        bBishops += 1
                        if rk == 8 and (fl == 2 or fl == 5) then bUndeveloped += 1 end
                        local mob = countPieceMobility(grid, sq, "b", IS_BLACK_PIECE)
                        blackMg += mob * 4
                        blackEg += mob * 5
                    elseif low == "n" then
                        if rk == 8 and (fl == 1 or fl == 6) then bUndeveloped += 1 end
                        local mob = countPieceMobility(grid, sq, "n", IS_BLACK_PIECE)
                        blackMg += mob * 4
                        blackEg += mob * 4
                    elseif low == "q" then
                        if sq ~= 60 then bQueenMoved = true end
                        local mob = countPieceMobility(grid, sq, "q", IS_BLACK_PIECE)
                        blackMg += mob * 2
                        blackEg += mob * 3
                    elseif low == "r" then
                        if rk == 2 then
                            blackMg += 32
                            blackEg += 42
                        end
                        local mob = countPieceMobility(grid, sq, "r", IS_BLACK_PIECE)
                        blackMg += mob * 2
                        blackEg += mob * 4
                        if rk == 8 and bUndeveloped >= 2 and (sq == 58 or sq == 59 or sq == 63) then
                            blackMg -= 38
                        end
                    end
                end
            end
        end
    end

    if phase > 24 then phase = 24 end
    local egWeight = 24 - phase

    local wKingSq, bKingSq = st.wKingSq, st.bKingSq
    local wkFl, wkRk = SQ_FILE0[wKingSq], SQ_RANK1[wKingSq]
    local bkFl, bkRk = SQ_FILE0[bKingSq], SQ_RANK1[bKingSq]

    whiteMg += PST_KING_MG[wkRk][wkFl + 1]
    whiteEg += PST_KING_EG[wkRk][wkFl + 1]
    blackMg += PST_KING_MG[9 - bkRk][bkFl + 1]
    blackEg += PST_KING_EG[9 - bkRk][bkFl + 1]

    if wBishops >= 2 then
        whiteMg += 48
        whiteEg += 64
    end
    if bBishops >= 2 then
        blackMg += 48
        blackEg += 64
    end

    if st.turn == "w" then
        whiteMg -= math.floor(wHangingPen * 0.45)
        blackMg -= bHangingPen
    else
        blackMg -= math.floor(bHangingPen * 0.45)
        whiteMg -= wHangingPen
    end

    if phase >= 10 then
        if wQueenMoved and wUndeveloped >= 2 then whiteMg -= 42 end
        if bQueenMoved and bUndeveloped >= 2 then blackMg -= 42 end
        whiteMg -= wUndeveloped * 14
        blackMg -= bUndeveloped * 14

        if wkRk == 1 and (wkFl == 6 or wkFl == 2) then whiteMg += 34 end
        if bkRk == 8 and (bkFl == 6 or bkFl == 2) then blackMg += 34 end

        if wkRk <= 2 and (wkFl <= 2 or wkFl >= 5) then
            for df = -1, 1 do
                local sf = wkFl + df
                if sf >= 0 and sf <= 7 then
                    local p2 = grid[8 + sf + 1]
                    local p3 = grid[16 + sf + 1]
                    if p2 == "P" then
                        whiteMg += 15
                    elseif p3 == "P" then
                        whiteMg += 7
                    else
                        whiteMg -= 20
                    end
                end
            end
        elseif wkRk == 1 and wkFl >= 3 and wkFl <= 5 and bit32.band(st.castleMask, 3) == 0 then
            whiteMg -= 45
        end

        if bkRk >= 7 and (bkFl <= 2 or bkFl >= 5) then
            for df = -1, 1 do
                local sf = bkFl + df
                if sf >= 0 and sf <= 7 then
                    local p7 = grid[48 + sf + 1]
                    local p6 = grid[40 + sf + 1]
                    if p7 == "p" then
                        blackMg += 15
                    elseif p6 == "p" then
                        blackMg += 7
                    else
                        blackMg -= 20
                    end
                end
            end
        elseif bkRk == 8 and bkFl >= 3 and bkFl <= 5 and bit32.band(st.castleMask, 12) == 0 then
            blackMg -= 45
        end

        whiteMg -= evaluateKingZoneDanger(grid, wKingSq, "w")
        blackMg -= evaluateKingZoneDanger(grid, bKingSq, "b")
    end

    for f = 1, 8 do
        local wp = wPawnsByFile[f]
        local bp = bPawnsByFile[f]
        if wp > 1 then
            whiteMg -= (wp - 1) * 14
            whiteEg -= (wp - 1) * 20
        end
        if bp > 1 then
            blackMg -= (bp - 1) * 14
            blackEg -= (bp - 1) * 20
        end

        local wHasNeighbor = (f > 1 and wPawnsByFile[f - 1] > 0) or (f < 8 and wPawnsByFile[f + 1] > 0)
        local bHasNeighbor = (f > 1 and bPawnsByFile[f - 1] > 0) or (f < 8 and bPawnsByFile[f + 1] > 0)
        if wp > 0 and not wHasNeighbor then
            whiteMg -= 12
            whiteEg -= 16
        end
        if bp > 0 and not bHasNeighbor then
            blackMg -= 12
            blackEg -= 16
        end

        if wp > 0 then
            local rk = wMaxPawnRk[f]
            local blocked = (bMinPawnRk[f] > rk and bMinPawnRk[f] <= 8)
                or (f > 1 and bMinPawnRk[f - 1] > rk and bMinPawnRk[f - 1] <= 8)
                or (f < 8 and bMinPawnRk[f + 1] > rk and bMinPawnRk[f + 1] <= 8)
            if not blocked then
                whiteMg += PASSED_PAWN_BONUS_MG[rk] or 0
                whiteEg += PASSED_PAWN_BONUS_EG[rk] or 0
            end
        end

        if bp > 0 then
            local rk = bMinPawnRk[f]
            local blocked = (wMaxPawnRk[f] < rk and wMaxPawnRk[f] >= 1)
                or (f > 1 and wMaxPawnRk[f - 1] < rk and wMaxPawnRk[f - 1] >= 1)
                or (f < 8 and wMaxPawnRk[f + 1] < rk and wMaxPawnRk[f + 1] >= 1)
            if not blocked then
                blackMg += PASSED_PAWN_BONUS_MG[9 - rk] or 0
                blackEg += PASSED_PAWN_BONUS_EG[9 - rk] or 0
            end
        end
    end

    for sq = 1, 64 do
        local p = grid[sq]
        if p == "R" then
            local fl = SQ_FILE0[sq] + 1
            if wPawnsByFile[fl] == 0 then
                local bonus = (bPawnsByFile[fl] == 0) and 28 or 14
                whiteMg += bonus
                whiteEg += bonus
            end
        elseif p == "r" then
            local fl = SQ_FILE0[sq] + 1
            if bPawnsByFile[fl] == 0 then
                local bonus = (wPawnsByFile[fl] == 0) and 28 or 14
                blackMg += bonus
                blackEg += bonus
            end
        end
    end

    local egMatDiff = whiteEg - blackEg
    if phase <= 10 and math.abs(egMatDiff) >= 220 then
        local kingDist = math.abs(wkFl - bkFl) + math.abs(wkRk - bkRk)
        if egMatDiff > 0 then
            local enemyCornerDist = math.max(math.abs(bkFl - 3.5), math.abs(bkRk - 3.5))
            whiteEg += math.floor(enemyCornerDist * 22 + (14 - kingDist) * 9)
        else
            local enemyCornerDist = math.max(math.abs(wkFl - 3.5), math.abs(wkRk - 3.5))
            blackEg += math.floor(enemyCornerDist * 22 + (14 - kingDist) * 9)
        end
    end

    local whiteTotal = math.floor((whiteMg * phase + whiteEg * egWeight) / 24)
    local blackTotal = math.floor((blackMg * phase + blackEg * egWeight) / 24)
    local totalDiff = whiteTotal - blackTotal
    return (st.turn == "w") and totalDiff or -totalDiff
end

local function hasNonPawnMaterial(st, color)
    local grid = st.grid
    local map = (color == "w") and IS_NON_PAWN_W or IS_NON_PAWN_B
    for sq = 1, 64 do
        if map[grid[sq]] then
            return true
        end
    end
    return false
end

local searchCpuBudget = 0.35
local searchCpuUsed = 0
local searchSliceStart = 0
local searchNodes = 0
local searchAborted = false
local searchCanAbort = false
local searchCanYield = false
local rootSideColor = "w"

local SLICE_MAX_SECONDS = 0.00055

local function checkSearchBudget()
    searchNodes += 1
    if (searchNodes % 32) == 0 then
        local now = os.clock()
        local elapsedSlice = now - searchSliceStart
        if searchCanAbort and (searchCpuUsed + elapsedSlice) >= searchCpuBudget then
            searchAborted = true
            return true
        end
        if searchCanYield and elapsedSlice >= SLICE_MAX_SECONDS then
            searchCpuUsed += elapsedSlice
            RunService.Heartbeat:Wait()
            searchSliceStart = os.clock()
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

    for i = 1, #moves do
        local mv = moves[i]
        if not inCheck then
            local capP = st.grid[mv.toSq]
            local maxGain = (capP ~= "." and SEE_VALUE[capP] or 100) + (mv.promo and 860 or 0)
            if standPat + maxGain + 180 < alpha then
                continue
            end
            local seeVal = evaluateSEE(st, mv)
            if seeVal < 0 and not mv.promo then
                continue
            end
            if not mv.promo and standPat + seeVal + 180 < alpha then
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
    if chess.ttSize >= 36000 and not chess.tt[key] then
        for k, v in pairs(chess.tt) do
            if v.depth <= 2 then
                chess.tt[k] = nil
                chess.ttSize -= 1
            end
        end
        if chess.ttSize >= 32000 then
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

local LMP_THRESHOLDS = { 6, 10, 16 }

local function negamaxSearch(st, depth, ply, alpha, beta, allowNull)
    if checkSearchBudget() then
        return alpha
    end

    local alphaOrig = alpha
    local ttKey = getBoardHash(st)
    if ply > 0 and (chess.gameHashes[ttKey] or 0) >= 1 then
        return (st.turn == rootSideColor) and -45 or 45
    end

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
    if inCheck and depth < 10 then
        depth += 1
    end

    if depth <= 0 then
        return quiesceSearch(st, alpha, beta, 0)
    end

    local isPvNode = (beta - alpha) > 1
    local staticEval = nil

    if not isPvNode and not inCheck and ply > 0 and depth <= 3 and math.abs(beta) < 50000 then
        staticEval = evaluateState(st)
        local rfpMargin = 115 * depth
        if staticEval - rfpMargin >= beta then
            return staticEval - rfpMargin
        end
        if depth == 1 and staticEval + 240 <= alpha then
            return quiesceSearch(st, alpha, beta, 0)
        end
    end

    if allowNull and not isPvNode and not inCheck and ply > 0 and depth >= 3 and hasNonPawnMaterial(st, side) then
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

    local ttFrom = ttEntry and ttEntry.bestFrom
    local ttTo = ttEntry and ttEntry.bestTo
    local k1 = chess.killers1[ply]
    local k2 = chess.killers2[ply]

    local pseudoMoves = generatePseudoMoves(st, false, ttFrom, ttTo, k1, k2)
    local numPseudo = #pseudoMoves
    if numPseudo == 0 then
        return inCheck and (-99999 + ply) or 0
    end

    local best = -math.huge
    local bestFrom, bestTo = nil, nil
    local legalCount = 0
    local lmpLimit = (not isPvNode and not inCheck and depth <= 3) and LMP_THRESHOLDS[depth] or 999

    for i = 1, numPseudo do
        local mv = pseudoMoves[i]

        if legalCount >= lmpLimit and not mv.isCapture and not mv.promo and math.abs(alpha) < 50000 then
            continue
        end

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
                reduction = (legalCount >= 9 and depth >= 5) and 2 or 1
                if isPvNode and reduction > 1 then
                    reduction -= 1
                end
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
                chess.history[hk] = math.min((chess.history[hk] or 0) + depth * depth * 16, 75000)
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

    local book = OPENING_BOOK_MASTER
    if style == "Positional / Catalan" then
        book = OPENING_BOOK_POSITIONAL
    elseif style == "Sharp / Tactical" then
        book = OPENING_BOOK_SHARP
    end

    local posKey = side .. ":" .. table.concat(grid)
    local candidates = book[posKey]
    if not candidates or #candidates == 0 then
        candidates = OPENING_BOOK_MASTER[posKey]
            or OPENING_BOOK_POSITIONAL[posKey]
            or OPENING_BOOK_SHARP[posKey]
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
    local pieceLetter = (pieceChar and PIECE_LOWER_MAP[pieceChar] ~= "p") and string.upper(pieceChar) or ""
    return {
        fromSq = picked.move.fromSq,
        toSq = picked.move.toSq,
        promo = picked.move.promo,
        score = 35,
        bookName = picked.name,
        notation = string.format("%s%s -> %s [%s]", pieceLetter, sqToAlgebraic(picked.move.fromSq), sqToAlgebraic(picked.move.toSq), picked.name),
    }
end

local function formatMoveNotation(grid, mv, extraTag)
    local pieceChar = grid[mv.fromSq]
    local pieceLetter = (pieceChar and PIECE_LOWER_MAP[pieceChar] ~= "p") and string.upper(pieceChar) or ""
    local promoTag = ""
    if mv.promo then
        local promoName = PROMO_CODE_TO_ID[string.lower(mv.promo)] or "RATU"
        promoTag = " [Promosi: " .. promoName .. "]"
    end
    local suffix = extraTag and (" " .. extraTag) or ""
    return string.format("%s%s -> %s%s%s", pieceLetter, sqToAlgebraic(mv.fromSq), sqToAlgebraic(mv.toSq), promoTag, suffix)
end

local function getRootRepetitionPenalty(st, mv)
    local pen = 0
    local hist = chess.recentMoveHistory
    local n = #hist
    if n >= 1 then
        local last = hist[n]
        if last and mv.fromSq == last.toSq and mv.toSq == last.fromSq and not mv.isCapture then
            pen += 95
        end
    end
    if n >= 2 then
        local prev2 = hist[n - 1]
        if prev2 and mv.fromSq == prev2.fromSq and mv.toSq == prev2.toSq and not mv.isCapture then
            pen += 75
        end
    end

    makeMove(st, mv)
    local nextHash = getBoardHash(st)
    unmakeMove(st, mv)

    local seen = chess.gameHashes[nextHash] or 0
    if seen >= 1 then
        pen += 135 * seen
    end
    return pen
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
    rootSideColor = side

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

    for i = 1, #legal do
        local mv = legal[i]
        local repPen = getRootRepetitionPenalty(st, mv)
        mv.repPenalty = repPen
        makeMove(st, mv)
        local quickEval = -evaluateState(st)
        unmakeMove(st, mv)
        mv.rootScore = quickEval - repPen + (mv.order or 0) * 0.001
    end
    table.sort(legal, function(a, b)
        return (a.rootScore or -math.huge) > (b.rootScore or -math.huge)
    end)

    local minDepth = 3
    local maxDepth = math.clamp(CONFIG.Chess.Depth or 7, 3, 10)

    searchNodes = 0
    searchAborted = false
    searchCanAbort = false
    searchCanYield = (allowYield == true)
    searchCpuBudget = math.clamp(CONFIG.Chess.ThinkTime or 0.35, 0.08, 2.0)
    searchCpuUsed = 0
    searchSliceStart = os.clock()

    local bestMv = legal[1]
    local bestScore = -math.huge
    local completedDepth = 0

    for curDepth = 1, maxDepth do
        searchCanAbort = (curDepth > minDepth)

        local iterBestMv = legal[1]
        local iterBestScore = -math.huge
        local alpha = -math.huge
        local beta = math.huge

        if curDepth >= 4 and math.abs(bestScore) < 50000 then
            alpha = bestScore - 40
            beta = bestScore + 40
        end

        local retryFullWindow = true
        while retryFullWindow do
            retryFullWindow = false
            iterBestMv = legal[1]
            iterBestScore = -math.huge
            local curAlpha = alpha
            local curBeta = beta

            for idx = 1, #legal do
                local mv = legal[idx]
                makeMove(st, mv)

                local val
                if idx == 1 then
                    val = -negamaxSearch(st, curDepth - 1, 1, -curBeta, -curAlpha, true)
                else
                    val = -negamaxSearch(st, curDepth - 1, 1, -curAlpha - 1, -curAlpha, true)
                    if not searchAborted and val > curAlpha and val < curBeta then
                        val = -negamaxSearch(st, curDepth - 1, 1, -curBeta, -curAlpha, true)
                    end
                end

                unmakeMove(st, mv)

                if searchAborted then
                    break
                end

                local adjustedVal = (math.abs(val) < 80000) and (val - (mv.repPenalty or 0)) or val
                mv.rootScore = adjustedVal

                if adjustedVal > iterBestScore then
                    iterBestScore = adjustedVal
                    iterBestMv = mv
                end
                if adjustedVal > curAlpha then
                    curAlpha = adjustedVal
                end
            end

            if not searchAborted and (alpha > -math.huge or beta < math.huge) then
                if iterBestScore <= alpha or iterBestScore >= beta then
                    alpha = -math.huge
                    beta = math.huge
                    retryFullWindow = true
                end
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

        local totalCpu = searchCpuUsed + (os.clock() - searchSliceStart)
        if math.abs(bestScore) >= 90000 or (curDepth >= minDepth and totalCpu >= searchCpuBudget) then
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

chess._PROMO_CODE_TO_ID = PROMO_CODE_TO_ID
chess._sqToFileRank = sqToFileRank
chess._frToSq1 = frToSq1
chess._sqToAlgebraic = sqToAlgebraic
chess._setChessStatus = setChessStatus
chess._createBoardState = createBoardState
chess._getBoardHash = getBoardHash
chess._computeBestChessMove = computeBestChessMove
end

do
local PROMO_CODE_TO_ID = chess._PROMO_CODE_TO_ID
local sqToFileRank = chess._sqToFileRank
local frToSq1 = chess._frToSq1
local sqToAlgebraic = chess._sqToAlgebraic
local setChessStatus = chess._setChessStatus
local createBoardState = chess._createBoardState
local getBoardHash = chess._getBoardHash
local computeBestChessMove = chess._computeBestChessMove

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
            avMod.clickGuiObject(bestBtn)
            notify("Promosi Terbaik dipilih: " .. targetChoice)
        end
    end

    return true
end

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
        if chess.lastRepTableId == tblState.Id then
            table.clear(chess.gameHashes)
            table.clear(chess.recentMoveHistory)
            chess.lastRepTableId = nil
        end
        if chess.cachedTableId == tblState.Id then
            chess.cachedTableId = nil
            chess.cachedTableModel = nil
            chess.cachedGeom = nil
        end
    else
        chess.states[tblState.Id] = tblState
        chess.animGraceUntil = os.clock() + 0.35
        if type(tblState.Board) == "string" and #tblState.Board >= 64 then
            if chess.lastRepTableId ~= tblState.Id then
                table.clear(chess.gameHashes)
                table.clear(chess.recentMoveHistory)
                chess.lastRepTableId = tblState.Id
            end
            local tLow = string.lower(tostring(tblState.Turn or ""))
            local tCol = (tLow == "black" or tLow == "b") and "b" or "w"
            local tmpSt = createBoardState(tblState.Board, tCol, tblState.Castle or "KQkq", tblState.Ep or tblState.EnPassant or 0)
            local posHash = getBoardHash(tmpSt)
            chess.gameHashes[posHash] = (chess.gameHashes[posHash] or 0) + 1
        end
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
    table.insert(chess.recentMoveHistory, { fromSq = mv.fromSq, toSq = mv.toSq })
    if #chess.recentMoveHistory > 12 then
        table.remove(chess.recentMoveHistory, 1)
    end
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
        setChessStatus("Status Catur: Menghitung variasi Super-GM (2800+)...")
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

chess.hideChessMarkers = hideChessMarkers
chess.destroyChessMarkers = destroyChessMarkers
chess.destroyMiniBoardGui = destroyMiniBoardGui
chess.initChessModules = initChessModules
chess.getMyActiveTurnState = getMyActiveTurnState
chess.executeChessMoveNow = executeChessMoveNow
chess.dumpChessDebugInfo = dumpChessDebugInfo
chess.stepChessAssistant = stepChessAssistant
end

-- ===========================================================================
-- Billiard 3D Full Multi-Ball Trajectory Guide & Auto-Aim (Ultra-Smooth 60+ FPS v7)
-- ===========================================================================
do
billiard = {
    initialized = false,
    knit = nil,
    controller = nil,
    physicsMod = nil,
    configMod = nil,
    rulesMod = nil,
    statusLabel = nil,
    lastStatusText = "",
    guideFolder = nil,
    aimParts = {},
    ballLinePools = {},
    endDotPools = {},
    pocketRingPools = {},
    ghostRing = nil,
    targetRing = nil,
    guidesVisible = false,
    lastSimHash = nil,
    cachedSim = nil,
    lastDebugInfo = "Belum ada data meja",
    -- Cache daftar meja di Workspace & Trigger Lock (SeatPrompt + UI Confirmation + MiniGames.Billiard)
    cachedTables = nil,
    lastTablesCacheAt = 0,
    pendingTable = nil,
    lockedTable = nil,
    activeTable = nil,
    activeView = nil,
    activeCloth = nil,
    lastTableScan = 0,
    lastDetectMode = "None",
    triggerHooksInstalled = false,
    -- Cache UI & BilliardView
    cachedPowerPct = nil,
    cachedSpinDot = nil,
    cachedViewRef = nil,
    cachedBallParts = {},
    cachedGuideModel = nil,
    cachedGuideParts = {},
    cachedGhostPart = nil,
    cachedCueModel = nil,
    cachedCueTip = nil,
    cachedCueShaft = nil,
    lastViewIndexAt = 0,
    -- Drag state untuk adaptive simulation rate & settle refinement
    lastRawAngle = nil,
    lastAngleMoveAt = 0,
    lastSimRunAt = 0,
    isRefinedSim = false,
    -- Preallocated buffers untuk BulkMoveTo & simulasi (0 table allocation per frame)
    bulkParts = {},
    bulkCFrames = {},
    bulkCount = 0,
    simLayoutBuf = {},
    layoutBuf = {},
    hashBuf = {},
    orderListBuf = {},
    seenOrderBuf = {},
}

for i = 0, 15 do
    billiard.simLayoutBuf[i] = { x = 0, y = 0 }
    billiard.layoutBuf[i] = { x = 0, y = 0 }
end

local ROT_90_Z = CFrame.Angles(0, 0, math.rad(90))
local HIDDEN_CFRAME = CFrame.new(0, -5000, 0)
local DEFAULT_BALL_COLORS = {
    [0] = Color3.fromRGB(245, 243, 235),
    [1] = Color3.fromRGB(250, 200, 20),
    [2] = Color3.fromRGB(25, 70, 200),
    [3] = Color3.fromRGB(215, 30, 30),
    [4] = Color3.fromRGB(95, 40, 150),
    [5] = Color3.fromRGB(245, 120, 20),
    [6] = Color3.fromRGB(20, 130, 60),
    [7] = Color3.fromRGB(130, 25, 30),
    [8] = Color3.fromRGB(25, 25, 30),
    [9] = Color3.fromRGB(250, 200, 20),
    [10] = Color3.fromRGB(25, 70, 200),
    [11] = Color3.fromRGB(215, 30, 30),
    [12] = Color3.fromRGB(95, 40, 150),
    [13] = Color3.fromRGB(245, 120, 20),
    [14] = Color3.fromRGB(20, 130, 60),
    [15] = Color3.fromRGB(130, 25, 30),
}

local function setBilliardStatus(text)
    if billiard.statusLabel and billiard.lastStatusText ~= text then
        billiard.lastStatusText = text
        billiard.statusLabel:Set(text)
    end
end

local function initBilliardModules()
    if billiard.initialized and billiard.physicsMod and billiard.configMod then
        return true
    end

    local packages = ReplicatedStorage:FindFirstChild("Packages")
    local knitMod = packages and packages:FindFirstChild("Knit")
    local miniGames = ReplicatedStorage:FindFirstChild("MiniGames")
    local billiardFolder = miniGames and miniGames:FindFirstChild("Billiard")
    local physicsInst = billiardFolder and billiardFolder:FindFirstChild("Physics")
    local configInst = billiardFolder and billiardFolder:FindFirstChild("Config")
    local rulesInst = billiardFolder and billiardFolder:FindFirstChild("Rules")

    if not billiard.knit and knitMod then
        local okK, k = pcall(require, knitMod)
        if okK and type(k) == "table" then
            billiard.knit = k
        end
    end

    if billiard.knit and not billiard.controller and type(billiard.knit.GetController) == "function" then
        local okC, ctrl = pcall(billiard.knit.GetController, "BilliardController")
        if okC and type(ctrl) == "table" then
            billiard.controller = ctrl
        end
    end

    if physicsInst and not billiard.physicsMod then
        local okP, phys = pcall(require, physicsInst)
        if okP and type(phys) == "table" then
            billiard.physicsMod = phys
        end
    end

    if configInst and not billiard.configMod then
        local okCfg, cfg = pcall(require, configInst)
        if okCfg and type(cfg) == "table" then
            billiard.configMod = cfg
        end
    end

    if rulesInst and not billiard.rulesMod then
        local okR, rls = pcall(require, rulesInst)
        if okR and type(rls) == "table" then
            billiard.rulesMod = rls
        end
    end

    if billiard.physicsMod and billiard.configMod then
        billiard.initialized = true
        return true
    end
    return false
end

local function getBallLineColor(ballId)
    if ballId == 0 then
        return CONFIG.Billiard.CuePathColor
    end
    local cfg = billiard.configMod
    local colors = cfg and cfg.Colors
    if type(colors) == "table" then
        local c = colors[ballId] or colors[ballId - 8]
        if typeof(c) == "Color3" then
            return c
        end
    end
    return DEFAULT_BALL_COLORS[ballId] or Color3.fromRGB(0, 230, 255)
end

local function ensureBilliardGuideFolder()
    if not billiard.guideFolder or not billiard.guideFolder.Parent then
        local folder = Instance.new("Folder")
        folder.Name = randomName()
        folder.Parent = Workspace
        billiard.guideFolder = folder
        table.clear(billiard.aimParts)
        table.clear(billiard.ballLinePools)
        table.clear(billiard.endDotPools)
        table.clear(billiard.pocketRingPools)
        billiard.ghostRing = nil
        billiard.targetRing = nil
    end
    return billiard.guideFolder
end

local function queueBulkMove(part, cf)
    local idx = billiard.bulkCount + 1
    billiard.bulkCount = idx
    billiard.bulkParts[idx] = part
    billiard.bulkCFrames[idx] = cf
end

local function flushBulkMove()
    local count = billiard.bulkCount
    if count <= 0 then
        return
    end
    for i = count + 1, #billiard.bulkParts do
        billiard.bulkParts[i] = nil
        billiard.bulkCFrames[i] = nil
    end
    Workspace:BulkMoveTo(billiard.bulkParts, billiard.bulkCFrames, Enum.BulkMoveMode.FireCFrameChanged)
    billiard.bulkCount = 0
end

local function getOrCreateSegmentPart(pool, idx, color, transparency)
    local folder = ensureBilliardGuideFolder()
    local part = pool[idx]
    local targetTrans = transparency or 0.04
    if not part or not part.Parent then
        part = Instance.new("Part")
        part.Name = randomName()
        part.Anchored = true
        part.CanCollide = false
        part.CanQuery = false
        part.CanTouch = false
        part.CastShadow = false
        part.Material = Enum.Material.Neon
        part.Color = color
        part.Transparency = targetTrans
        part.Parent = folder
        pool[idx] = part
    else
        if part.Color ~= color then
            part.Color = color
        end
        if part.Transparency ~= targetTrans then
            part.Transparency = targetTrans
        end
    end
    return part
end

local function getOrCreateDiscPart(existing, diameter, color, height, transparency)
    local folder = ensureBilliardGuideFolder()
    local disc = existing
    local targetTrans = transparency or 0.1
    local h = height or 0.025
    if not disc or not disc.Parent then
        disc = Instance.new("Part")
        disc.Name = randomName()
        disc.Shape = Enum.PartType.Cylinder
        disc.Anchored = true
        disc.CanCollide = false
        disc.CanQuery = false
        disc.CanTouch = false
        disc.CastShadow = false
        disc.Material = Enum.Material.Neon
        disc.Color = color
        disc.Transparency = targetTrans
        disc.Size = Vector3.new(h, diameter, diameter)
        disc.Parent = folder
    else
        if disc.Color ~= color then
            disc.Color = color
        end
        if disc.Transparency ~= targetTrans then
            disc.Transparency = targetTrans
        end
        local sz = disc.Size
        if math.abs(sz.Y - diameter) > 0.002 then
            disc.Size = Vector3.new(h, diameter, diameter)
        end
    end
    return disc
end

local function hidePoolFrom(pool, startIdx)
    if type(pool) ~= "table" then
        return
    end
    for i = startIdx, #pool do
        local p = pool[i]
        if p and p.Parent and p.Transparency < 1 then
            p.Transparency = 1
            queueBulkMove(p, HIDDEN_CFRAME)
        end
    end
end

local function hideBilliardGuide()
    if not billiard.guidesVisible then
        return
    end
    billiard.guidesVisible = false
    billiard.bulkCount = 0
    hidePoolFrom(billiard.aimParts, 1)
    for id = 0, 15 do
        if billiard.ballLinePools[id] then
            hidePoolFrom(billiard.ballLinePools[id], 1)
        end
        local dot = billiard.endDotPools[id]
        if dot and dot.Parent and dot.Transparency < 1 then
            dot.Transparency = 1
            queueBulkMove(dot, HIDDEN_CFRAME)
        end
    end
    for pIdx = 1, 6 do
        local pr = billiard.pocketRingPools[pIdx]
        if pr and pr.Parent and pr.Transparency < 1 then
            pr.Transparency = 1
            queueBulkMove(pr, HIDDEN_CFRAME)
        end
    end
    if billiard.ghostRing and billiard.ghostRing.Parent and billiard.ghostRing.Transparency < 1 then
        billiard.ghostRing.Transparency = 1
        queueBulkMove(billiard.ghostRing, HIDDEN_CFRAME)
    end
    if billiard.targetRing and billiard.targetRing.Parent and billiard.targetRing.Transparency < 1 then
        billiard.targetRing.Transparency = 1
        queueBulkMove(billiard.targetRing, HIDDEN_CFRAME)
    end
    flushBulkMove()
end

local function destroyBilliardGuide()
    table.clear(billiard.aimParts)
    table.clear(billiard.ballLinePools)
    table.clear(billiard.endDotPools)
    table.clear(billiard.pocketRingPools)
    table.clear(billiard.cachedBallParts)
    table.clear(billiard.cachedGuideParts)
    table.clear(billiard.bulkParts)
    table.clear(billiard.bulkCFrames)
    billiard.bulkCount = 0
    billiard.ghostRing = nil
    billiard.targetRing = nil
    billiard.cachedGhostPart = nil
    billiard.guidesVisible = false
    billiard.lastSimHash = nil
    billiard.cachedSim = nil
    billiard.cachedTables = nil
    billiard.activeTable = nil
    billiard.activeView = nil
    billiard.activeCloth = nil
    billiard.cachedViewRef = nil
    if billiard.guideFolder then
        pcall(function() billiard.guideFolder:Destroy() end)
        billiard.guideFolder = nil
    end
end

local function renderPolyline3D(pool, points, color, thickness)
    local used = 0
    local thickY = thickness * 0.4
    for i = 1, #points - 1 do
        local p1 = points[i]
        local p2 = points[i + 1]
        local diff = p2 - p1
        local dist = diff.Magnitude
        if dist > 0.015 then
            used += 1
            local seg = getOrCreateSegmentPart(pool, used, color, 0.04)
            local sz = seg.Size
            if math.abs(sz.X - thickness) > 0.002 or math.abs(sz.Z - dist) > 0.002 then
                seg.Size = Vector3.new(thickness, thickY, dist)
            end
            queueBulkMove(seg, CFrame.lookAt((p1 + p2) * 0.5, p2))
        end
    end
    hidePoolFrom(pool, used + 1)
end

-- Hitung jarak titik ke kotak oriented meja (Cloth OBB) agar berdiri di ujung/samping meja tetap akurat
local function distanceToClothSurface(cloth, worldPos)
    local localPos = cloth.CFrame:PointToObjectSpace(worldPos)
    local halfX = cloth.Size.X * 0.5 + 1.5
    local halfY = cloth.Size.Y * 0.5 + 4.0
    local halfZ = cloth.Size.Z * 0.5 + 1.5
    local dx = math.max(0, math.abs(localPos.X) - halfX)
    local dy = math.max(0, math.abs(localPos.Y) - halfY)
    local dz = math.max(0, math.abs(localPos.Z) - halfZ)
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- Bangun indeks seluruh meja biliar di Workspace (mendukung berbagai struktur hierarki & nama part)
local function getAllBilliardTables(forceRefresh)
    local now = os.clock()
    if not forceRefresh and billiard.cachedTables and (now - billiard.lastTablesCacheAt) < 4.0 then
        return billiard.cachedTables
    end
    billiard.lastTablesCacheAt = now

    local list = {}
    local seenTbl = {}

    local function registerTable(tbl, bView)
        if not tbl or seenTbl[tbl] then
            return
        end
        bView = bView or tbl:FindFirstChild("BilliardView") or tbl:FindFirstChild("BilliardView", true)
        if not bView then
            return
        end

        local cloth = tbl:FindFirstChild("Cloth")
            or tbl:FindFirstChild("TableCloth")
            or tbl:FindFirstChild("Surface")
            or tbl:FindFirstChild("Playfield")
            or tbl:FindFirstChild("Cloth", true)

        if not (cloth and cloth:IsA("BasePart")) then
            -- Fallback: cari BasePart datar terluas milik meja (bukan di dalam BilliardView)
            local bestArea = 0
            for _, d in ipairs(tbl:GetDescendants()) do
                if d:IsA("BasePart") and not d:IsDescendantOf(bView) then
                    local sz = d.Size
                    if sz.X > 4 and sz.Z > 4 and sz.Y < 3 then
                        local area = sz.X * sz.Z
                        if area > bestArea then
                            bestArea = area
                            cloth = d
                        end
                    end
                end
            end
        end

        if cloth and cloth:IsA("BasePart") then
            seenTbl[tbl] = true
            table.insert(list, {
                tableModel = tbl,
                view = bView,
                cloth = cloth,
                tableId = tbl:GetAttribute("TableId") or tbl:GetAttribute("Id") or tbl.Name,
            })
        end
    end

    local activities = Workspace:FindFirstChild("Activities")
    local mini = activities and activities:FindFirstChild("MiniGames")
    local billiardRoot = mini and mini:FindFirstChild("Billiard")
    if billiardRoot then
        for _, child in ipairs(billiardRoot:GetChildren()) do
            registerTable(child, child:FindFirstChild("BilliardView"))
        end
    end

    if #list == 0 then
        for _, inst in ipairs(Workspace:GetDescendants()) do
            if inst.Name == "BilliardView" and inst.Parent then
                registerTable(inst.Parent, inst)
            end
        end
    end

    billiard.cachedTables = list
    return list
end

-- Cek apakah sebuah BilliardView sedang aktif dipakai oleh pemain lokal (ada Cue atau Guide lokal / Aim aktif)
local function isLocalActiveView(bView)
    if not bView or not bView.Parent then
        return false
    end
    local cue = bView:FindFirstChild("Cue")
    if cue and cue.Parent then
        return true
    end
    local guide = bView:FindFirstChild("Guide")
    if guide and guide.Parent then
        return true
    end
    return false
end

-- Hitung jarak referensi dari karakter lokal dan fokus kamera ke permukaan kain meja (OBB Cloth)
local function getTableReferenceDistance(cloth, playerPos, cam)
    local dPlayer = math.huge
    if playerPos and cloth and cloth.Parent then
        dPlayer = distanceToClothSurface(cloth, playerPos)
    end

    local dCam = math.huge
    if cam and cloth and cloth.Parent then
        local dFocus = distanceToClothSurface(cloth, cam.Focus.Position)
        local dPos = distanceToClothSurface(cloth, cam.CFrame.Position)
        dCam = math.min(dFocus, dPos)
    end

    return dPlayer, dCam
end

-- Hook SeatPrompt (Table1..4/Seats/Spot1..2/SeatPrompt), pop-up Confirmation, dan UI MiniGames.Billiard
local function ensureBilliardTriggerHooks()
    if billiard.triggerHooksInstalled then
        return
    end

    local boundCount = 0
    local boundPrompts = {}

    local function lockPendingTable(tbl)
        if not (tbl and tbl.Parent) then
            return
        end
        billiard.pendingTable = tbl
        billiard.lockedTable = tbl
        billiard.activeTable = nil
        billiard.activeView = nil
        billiard.activeCloth = nil
        billiard.cachedViewRef = nil
        billiard.lastSimHash = nil
    end

    local function hookPrompt(tbl, prompt)
        if not (prompt and prompt:IsA("ProximityPrompt")) or boundPrompts[prompt] then
            return
        end
        boundPrompts[prompt] = true
        boundCount = boundCount + 1
        track(prompt.Triggered:Connect(function(plr)
            if plr == LocalPlayer then
                lockPendingTable(tbl)
            end
        end))
    end

    local function bindTablePrompts(tbl)
        if not (tbl and tbl:IsA("Model")) then
            return
        end
        local seats = tbl:FindFirstChild("Seats")
        if not seats then
            return
        end
        for _, desc in ipairs(seats:GetDescendants()) do
            if desc:IsA("ProximityPrompt") then
                hookPrompt(tbl, desc)
            end
        end
        track(seats.DescendantAdded:Connect(function(desc)
            if desc:IsA("ProximityPrompt") then
                hookPrompt(tbl, desc)
            end
        end))
    end

    local activities = Workspace:FindFirstChild("Activities")
    local mini = activities and activities:FindFirstChild("MiniGames")
    local billiardRoot = mini and mini:FindFirstChild("Billiard")
    if billiardRoot then
        for _, tbl in ipairs(billiardRoot:GetChildren()) do
            bindTablePrompts(tbl)
        end
        track(billiardRoot.ChildAdded:Connect(bindTablePrompts))
    end

    local overlays = PlayerGui:FindFirstChild("Overlays")
    local confirmFrame = overlays and overlays:FindFirstChild("Confirmation")
    local confirmTextLabel = confirmFrame and confirmFrame:FindFirstChild("ConfirmationText")
    if confirmFrame and not billiard.confirmHooksInstalled then
        billiard.confirmHooksInstalled = true
        for _, btnName in ipairs({ "Confirm", "Cancel" }) do
            local btn = confirmFrame:FindFirstChild(btnName)
            if btn and btn:IsA("GuiButton") then
                track(btn.MouseButton1Click:Connect(function()
                    local btnTxt = string.upper(btn.Text or "")
                    local bodyTxt = string.upper((confirmTextLabel and confirmTextLabel:IsA("TextLabel") and confirmTextLabel.Text) or "")
                    local isBilliardPrompt = string.find(bodyTxt, "LAWAN", 1, true)
                        or string.find(bodyTxt, "LATIHAN", 1, true)
                        or string.find(bodyTxt, "TUNGGU", 1, true)
                        or string.find(btnTxt, "LATIHAN", 1, true)
                        or string.find(btnTxt, "TUNGGU", 1, true)
                    if isBilliardPrompt and billiard.pendingTable and billiard.pendingTable.Parent then
                        lockPendingTable(billiard.pendingTable)
                    end
                end))
            end
        end
    end

    local mgGui = PlayerGui:FindFirstChild("MiniGames")
    local bGui = mgGui and mgGui:FindFirstChild("Billiard")
    if bGui and bGui:IsA("GuiObject") and not billiard.uiHooksInstalled then
        billiard.uiHooksInstalled = true
        local function syncBilliardGuiState()
            if bGui.Visible then
                if not billiard.lockedTable and billiard.pendingTable and billiard.pendingTable.Parent then
                    billiard.lockedTable = billiard.pendingTable
                end
                billiard.lastSimHash = nil
            else
                billiard.lockedTable = nil
                billiard.activeTable = nil
                billiard.activeView = nil
                billiard.activeCloth = nil
                billiard.cachedViewRef = nil
                billiard.lastSimHash = nil
            end
        end
        track(bGui:GetPropertyChangedSignal("Visible"):Connect(syncBilliardGuiState))
        syncBilliardGuiState()
    end

    if boundCount > 0 and billiard.uiHooksInstalled then
        billiard.triggerHooksInstalled = true
    end
end

-- Deteksi meja biliar secara multi-sumber: prioritas utama Trigger-Locked (SeatPrompt + UI State), lalu fallback TableId/ActiveView/Camera/Proximity
local function findNearbyBilliardTableAndView()
    ensureBilliardTriggerHooks()

    local ctrl = billiard.controller
    local st = (ctrl and type(ctrl._myState) == "function") and ctrl:_myState() or nil
    local ctrlTableId = (st and (st.tableId or st.TableId or st.id))
        or (ctrl and (ctrl._tableId or ctrl.tableId or ctrl.TableId))
    local attrTableId = LocalPlayer:GetAttribute("PlayerTable")
        or LocalPlayer:GetAttribute("BilliardTable")
        or LocalPlayer:GetAttribute("TableId")

    local root = getCharacterParts(LocalPlayer.Character)
    local playerPos = root and root.Position or nil
    local cam = Workspace.CurrentCamera
    local maxEdgeDist = CONFIG.Billiard.MaxTableDistance or 8

    local mgGui = PlayerGui:FindFirstChild("MiniGames")
    local bGui = mgGui and mgGui:FindFirstChild("Billiard")
    local isBilliardUiOpen = (bGui and bGui.Visible == true)
        or (ctrl and type(ctrl._aim) == "table" and ctrl._aim.angle ~= nil)

    -- Prioritas 0: Meja yang dikunci langsung oleh trigger SeatPrompt / tombol Latihan-Tunggu Lawan saat pertandingan aktif
    if billiard.lockedTable and billiard.lockedTable.Parent then
        local lView = billiard.lockedTable:FindFirstChild("BilliardView") or billiard.lockedTable:FindFirstChild("BilliardView", true)
        local lCloth = billiard.lockedTable:FindFirstChild("Cloth") or billiard.lockedTable:FindFirstChild("Cloth", true)
        if lView and lCloth and lCloth:IsA("BasePart") then
            local dPlayer = playerPos and distanceToClothSurface(lCloth, playerPos) or math.huge
            if isBilliardUiOpen or isLocalActiveView(lView) or dPlayer <= (maxEdgeDist + 4) then
                billiard.activeTable = billiard.lockedTable
                billiard.activeView = lView
                billiard.activeCloth = lCloth
                billiard.lastDetectMode = "TriggerLock"
                return billiard.lockedTable, lView, lCloth
            end
        end
    end

    -- Cek validitas cache meja aktif terlebih dahulu (fast-path O(1))
    if billiard.activeTable and billiard.activeTable.Parent
        and billiard.activeView and billiard.activeView.Parent
        and billiard.activeCloth and billiard.activeCloth.Parent then
        local tblId = billiard.activeTable:GetAttribute("TableId")
            or billiard.activeTable:GetAttribute("Id")
            or billiard.activeTable.Name

        local idMatch = (ctrlTableId ~= nil and tblId == ctrlTableId)
            or (attrTableId ~= nil and tblId == attrTableId)
        local dPlayer, dCam = getTableReferenceDistance(billiard.activeCloth, playerPos, cam)
        local viewActive = isLocalActiveView(billiard.activeView)
            and (dPlayer <= (maxEdgeDist + 8) or (isBilliardUiOpen and dCam <= 18))
        local nearPlayer = (dPlayer <= maxEdgeDist)
        local nearCamUi = isBilliardUiOpen and (dCam <= 14)

        if idMatch or viewActive or nearPlayer or nearCamUi then
            return billiard.activeTable, billiard.activeView, billiard.activeCloth
        else
            billiard.activeTable = nil
            billiard.activeView = nil
            billiard.activeCloth = nil
            billiard.cachedViewRef = nil
        end
    end

    local now = os.clock()
    if now - billiard.lastTableScan < 0.5 then
        return nil, nil, nil
    end
    billiard.lastTableScan = now

    local tables = getAllBilliardTables(false)
    -- Jangan forceRefresh Workspace:GetDescendants() jika belum lewat cooldown 4 detik
    if not tables or #tables == 0 then
        return nil, nil, nil
    end

    -- Prioritas 1: Match TableId eksplisit dari Controller / Atribut Pemain
    if ctrlTableId ~= nil or attrTableId ~= nil then
        for _, entry in ipairs(tables) do
            if entry.tableModel.Parent and entry.view.Parent and entry.cloth.Parent then
                if (ctrlTableId ~= nil and entry.tableId == ctrlTableId)
                    or (attrTableId ~= nil and entry.tableId == attrTableId) then
                    billiard.activeTable = entry.tableModel
                    billiard.activeView = entry.view
                    billiard.activeCloth = entry.cloth
                    billiard.lastDetectMode = "TableId"
                    return entry.tableModel, entry.view, entry.cloth
                end
            end
        end
    end

    -- Prioritas 2: BilliardView yang sedang merender Cue/Guide aktif + tervalidasi paling dekat dengan karakter/kamera lokal
    local bestActiveEntry = nil
    local bestActiveScore = math.huge
    for _, entry in ipairs(tables) do
        if entry.tableModel.Parent and entry.view.Parent and entry.cloth.Parent then
            if isLocalActiveView(entry.view) then
                local dPlayer, dCam = getTableReferenceDistance(entry.cloth, playerPos, cam)
                local score = isBilliardUiOpen and math.min(dPlayer, dCam) or dPlayer
                if score <= (maxEdgeDist + 10) and score < bestActiveScore then
                    bestActiveScore = score
                    bestActiveEntry = entry
                end
            end
        end
    end
    if bestActiveEntry then
        billiard.activeTable = bestActiveEntry.tableModel
        billiard.activeView = bestActiveEntry.view
        billiard.activeCloth = bestActiveEntry.cloth
        billiard.lastDetectMode = "ActiveView"
        return bestActiveEntry.tableModel, bestActiveEntry.view, bestActiveEntry.cloth
    end

    -- Prioritas 3: Fokus kamera top-down ke permukaan meja terdekat saat HUD biliar aktif
    if cam and isBilliardUiOpen then
        local bestCamEntry = nil
        local bestCamDist = 14
        for _, entry in ipairs(tables) do
            if entry.tableModel.Parent and entry.view.Parent and entry.cloth.Parent then
                local _, dCam = getTableReferenceDistance(entry.cloth, playerPos, cam)
                if dCam < bestCamDist then
                    bestCamDist = dCam
                    bestCamEntry = entry
                end
            end
        end
        if bestCamEntry then
            billiard.activeTable = bestCamEntry.tableModel
            billiard.activeView = bestCamEntry.view
            billiard.activeCloth = bestCamEntry.cloth
            billiard.lastDetectMode = "CameraFocus"
            return bestCamEntry.tableModel, bestCamEntry.view, bestCamEntry.cloth
        end
    end

    -- Prioritas 4: Jarak ketat ke permukaan kotak meja (OBB Cloth) tempat karakter berdiri
    if playerPos then
        local bestEntry = nil
        local bestDist = maxEdgeDist
        for _, entry in ipairs(tables) do
            if entry.tableModel.Parent and entry.view.Parent and entry.cloth.Parent then
                local edgeDist = distanceToClothSurface(entry.cloth, playerPos)
                if edgeDist <= bestDist then
                    bestDist = edgeDist
                    bestEntry = entry
                end
            end
        end
        if bestEntry then
            billiard.activeTable = bestEntry.tableModel
            billiard.activeView = bestEntry.view
            billiard.activeCloth = bestEntry.cloth
            billiard.lastDetectMode = "Proximity"
            return bestEntry.tableModel, bestEntry.view, bestEntry.cloth
        end
    end

    return nil, nil, nil
end

-- Cache referensi BasePart bola, Guide, Ghost, dan Cue di dalam BilliardView
local function ensureViewCache(bView)
    local now = os.clock()
    if billiard.cachedViewRef == bView and (now - billiard.lastViewIndexAt) < 1.2 then
        local b0 = billiard.cachedBallParts[0]
        if b0 and b0.Parent == bView then
            return
        end
    end

    billiard.cachedViewRef = bView
    billiard.lastViewIndexAt = now
    table.clear(billiard.cachedBallParts)
    table.clear(billiard.cachedGuideParts)
    billiard.cachedGuideModel = nil
    billiard.cachedGhostPart = nil
    billiard.cachedCueModel = nil
    billiard.cachedCueTip = nil
    billiard.cachedCueShaft = nil

    for _, child in ipairs(bView:GetChildren()) do
        if child:IsA("BasePart") then
            local idNum = tonumber(string.match(child.Name, "^Ball(%d+)$"))
            if idNum ~= nil and idNum >= 0 and idNum <= 15 then
                billiard.cachedBallParts[idNum] = child
            end
        elseif child.Name == "Guide" then
            billiard.cachedGuideModel = child
            local gPart = child:FindFirstChild("Ghost")
            if gPart and gPart:IsA("BasePart") then
                billiard.cachedGhostPart = gPart
            end
            for _, partName in ipairs({ "Main", "Object", "CuePath" }) do
                local p = child:FindFirstChild(partName)
                if p and p:IsA("BasePart") then
                    table.insert(billiard.cachedGuideParts, p)
                end
            end
        elseif child.Name == "Cue" then
            billiard.cachedCueModel = child
            billiard.cachedCueTip = child:FindFirstChild("Tip")
            billiard.cachedCueShaft = child:FindFirstChild("Shaft") or child:FindFirstChild("Butt")
        end
    end
end

local function getClothTopFrame(cloth)
    return cloth.CFrame * CFrame.new(0, cloth.Size.Y * 0.5, 0)
end

local function clothToWorld(clothFrame, x, y, yLift)
    return (clothFrame * CFrame.new(x, yLift, y)).Position
end

local function worldToCloth2D(clothFrame, worldPos)
    local localPos = clothFrame:PointToObjectSpace(worldPos)
    return localPos.X, localPos.Z
end

-- Simulasi fisika penuh + Keyframe-Direct Extraction (hanya 1 segment lurus per segmen gerak bola!)
local function simulateFullTrajectory(layout, clothFrame, cueX, cueY, angle, power, spinX, spinY, maxSimTimeOverride, maxTrackedOverride)
    local phys = billiard.physicsMod
    local cfg = billiard.configMod
    if not (phys and cfg and clothFrame) then
        return nil
    end

    local simLayout = billiard.simLayoutBuf
    for i = 0, 15 do
        local b = layout[i]
        if b then
            local slot = simLayout[i]
            if not slot then
                slot = { x = b.x, y = b.y }
            else
                slot.x = b.x
                slot.y = b.y
            end
            simLayout[i] = slot
        else
            simLayout[i] = nil
        end
    end
    if not simLayout[0] then
        simLayout[0] = { x = cueX, y = cueY }
    else
        simLayout[0].x = cueX
        simLayout[0].y = cueY
    end

    local dirX = math.cos(angle)
    local dirY = math.sin(angle)
    local pwr = math.clamp(power or CONFIG.Billiard.DefaultTestPower, 0.02, 1)

    local pred = nil
    if type(phys.Predict) == "function" then
        local okP, resP = pcall(phys.Predict, simLayout, cueX, cueY, dirX, dirY)
        if okP and type(resP) == "table" then
            pred = resP
        end
    end

    local okSim, simResult = pcall(phys.Simulate, simLayout, {
        DirX = dirX,
        DirY = dirY,
        Power = pwr,
        SpinX = spinX or 0,
        SpinY = spinY or 0,
    })

    if not okSim or type(simResult) ~= "table" or type(simResult.Keys) ~= "table" then
        return nil
    end

    local tracks = phys.Tracks(simResult)
    local ballRadius = phys.Radius or (cfg.Table and cfg.Table.BallRadius) or 0.384
    local yLift = ballRadius + 0.025

    local potMap = {}
    for _, pot in ipairs(simResult.Pots or {}) do
        if type(pot) == "table" and type(pot.Ball) == "number" then
            potMap[pot.Ball] = {
                pocket = pot.Pocket,
                t = pot.T or simResult.Time or 0,
            }
        end
    end

    local maxSimTime = math.min(simResult.Time or 0, maxSimTimeOverride or CONFIG.Billiard.MaxSimTime or 3.8)
    local hasSpin = (math.abs(spinX or 0) > 0.04 or math.abs(spinY or 0) > 0.04)
    local dtStep = math.max(0.055, CONFIG.Billiard.SampleStep or 0.075)

    local ballPaths = {}
    local ballEndPos = {}
    local firstBallId = simResult.First or (pred and pred.Ball)
    local maxTracked = maxTrackedOverride or CONFIG.Billiard.MaxTrackedBalls or 8
    local trackedCount = 0

    local orderList = billiard.orderListBuf
    local seenOrder = billiard.seenOrderBuf
    table.clear(orderList)
    table.clear(seenOrder)

    orderList[1] = 0
    seenOrder[0] = true
    local oIdx = 1

    if firstBallId and firstBallId > 0 and not seenOrder[firstBallId] then
        seenOrder[firstBallId] = true
        oIdx += 1
        orderList[oIdx] = firstBallId
    end
    for pId in pairs(potMap) do
        if pId > 0 and not seenOrder[pId] then
            seenOrder[pId] = true
            oIdx += 1
            orderList[oIdx] = pId
        end
    end
    for id = 1, 15 do
        if not seenOrder[id] then
            oIdx += 1
            orderList[oIdx] = id
        end
    end

    for i = 1, oIdx do
        local ballId = orderList[i]
        local track = tracks[ballId]
        local startBall = simLayout[ballId]
        if track and #track > 0 and startBall then
            local isPriority = (ballId == 0 or ballId == firstBallId or potMap[ballId] ~= nil)
            if not isPriority and maxTracked > 0 and trackedCount >= maxTracked then
                continue
            end

            local potInfo = potMap[ballId]
            local endTime = potInfo and math.min(maxSimTime, potInfo.t) or maxSimTime
            local pts = { clothToWorld(clothFrame, startBall.x, startBall.y, yLift) }
            local prevX, prevY = startBall.x, startBall.y

            local numKeys = #track
            for k = 1, numKeys do
                local key = track[k]
                local kt = key[1]
                if kt > endTime then
                    if k > 1 then
                        local prevKey = track[k - 1]
                        local px, py = phys.Position(prevKey, endTime)
                        local dxE, dyE = px - prevX, py - prevY
                        if (dxE * dxE + dyE * dyE) >= 0.0004 then
                            table.insert(pts, clothToWorld(clothFrame, px, py, yLift))
                            prevX, prevY = px, py
                        end
                    end
                    break
                end

                if ballId == 0 and hasSpin and k > 1 then
                    local prevKey = track[k - 1]
                    local tCur = prevKey[1] + dtStep
                    while tCur < kt - 0.01 do
                        local cx, cy = phys.Position(prevKey, tCur)
                        local dxC, dyC = cx - prevX, cy - prevY
                        if (dxC * dxC + dyC * dyC) >= 0.004 then
                            table.insert(pts, clothToWorld(clothFrame, cx, cy, yLift))
                            prevX, prevY = cx, cy
                        end
                        tCur += dtStep
                    end
                end

                local kx, ky = key[2], key[3]
                local dxK, dyK = kx - prevX, ky - prevY
                if (dxK * dxK + dyK * dyK) >= 0.0004 then
                    table.insert(pts, clothToWorld(clothFrame, kx, ky, yLift))
                    prevX, prevY = kx, ky
                end

                if k == numKeys and kt < endTime then
                    if ballId == 0 and hasSpin then
                        local tCur = kt + dtStep
                        while tCur < endTime - 0.01 do
                            local cx, cy = phys.Position(key, tCur)
                            local dxC, dyC = cx - prevX, cy - prevY
                            if (dxC * dxC + dyC * dyC) >= 0.004 then
                                table.insert(pts, clothToWorld(clothFrame, cx, cy, yLift))
                                prevX, prevY = cx, cy
                            end
                            tCur += dtStep
                        end
                    end
                    local fx, fy = phys.Position(key, endTime)
                    local dxF, dyF = fx - prevX, fy - prevY
                    if (dxF * dxF + dyF * dyF) >= 0.0004 then
                        table.insert(pts, clothToWorld(clothFrame, fx, fy, yLift))
                        prevX, prevY = fx, fy
                    end
                end
            end

            if potInfo and phys.Pockets and phys.Pockets[potInfo.pocket] then
                local pData = phys.Pockets[potInfo.pocket]
                table.insert(pts, clothToWorld(clothFrame, pData[1], pData[2], yLift))
            end

            if #pts >= 2 then
                ballPaths[ballId] = pts
                ballEndPos[ballId] = pts[#pts]
                if not isPriority then
                    trackedCount += 1
                end
            end
        end
    end

    local aimPoints = { clothToWorld(clothFrame, cueX, cueY, yLift) }
    local ghostWorld = nil
    local targetWorld = nil

    if pred and type(pred.X) == "number" and type(pred.Y) == "number" then
        ghostWorld = clothToWorld(clothFrame, pred.X, pred.Y, yLift)
        table.insert(aimPoints, ghostWorld)
        if pred.Ball and simLayout[pred.Ball] then
            targetWorld = clothToWorld(clothFrame, simLayout[pred.Ball].x, simLayout[pred.Ball].y, yLift)
        end
    end

    return {
        firstBallId = firstBallId,
        potMap = potMap,
        ballPaths = ballPaths,
        ballEndPos = ballEndPos,
        aimPoints = aimPoints,
        ghostWorld = ghostWorld,
        targetWorld = targetWorld,
        ballRadius = ballRadius,
        yLift = yLift,
    }
end

-- Auto-Aim: memindai semua bola sah & lubang meja dekat karakter
local function autoAimBestPocketShot()
    if not initBilliardModules() then
        notify("Modul Physics Biliar belum termuat")
        return
    end

    local tbl, bView, cloth = findNearbyBilliardTableAndView()
    if not tbl or not bView or not cloth then
        notify("Dekati meja biliar terlebih dahulu (radius " .. tostring(CONFIG.Billiard.MaxTableDistance) .. " studs)")
        return
    end

    ensureViewCache(bView)
    local clothFrame = getClothTopFrame(cloth)
    local layout = {}
    for id = 0, 15 do
        local part = billiard.cachedBallParts[id]
        if part and part.Parent == bView then
            local bx, by = worldToCloth2D(clothFrame, part.Position)
            layout[id] = { x = bx, y = by }
        end
    end

    if not layout[0] then
        notify("Bola putih (Ball0) tidak ditemukan di meja")
        return
    end

    local ctrl = billiard.controller
    local st = (ctrl and type(ctrl._myState) == "function") and ctrl:_myState() or nil
    local aim = ctrl and ctrl._aim

    local legalIds = {}
    for id = 1, 15 do
        if layout[id] then
            if ctrl and st and type(ctrl._legal) == "function" then
                local okL, isLeg = pcall(ctrl._legal, ctrl, st, id)
                if not okL or isLeg then
                    legalIds[id] = true
                end
            else
                legalIds[id] = true
            end
        end
    end

    local phys = billiard.physicsMod
    local pockets = phys.Pockets or {}
    local ballRadius = phys.Radius or 0.384
    local testPower = (aim and type(aim.power) == "number" and aim.power > 0.08) and aim.power or CONFIG.Billiard.DefaultTestPower
    local spinX = (aim and aim.spinX) or 0
    local spinY = (aim and aim.spinY) or 0

    local cueX, cueY = layout[0].x, layout[0].y
    local candidateAngles = {}
    for id = 1, 15 do
        local b = layout[id]
        if b and legalIds[id] then
            for pIdx, p in ipairs(pockets) do
                local toPocket = Vector2.new(p[1] - b.x, p[2] - b.y)
                if toPocket.Magnitude > 0.05 then
                    local dirToPocket = toPocket.Unit
                    local ghost = Vector2.new(b.x, b.y) - dirToPocket * (ballRadius * 2.0)
                    local baseAngle = math.atan2(ghost.Y - cueY, ghost.X - cueX)
                    for delta = -0.06, 0.06, 0.015 do
                        table.insert(candidateAngles, { angle = baseAngle + delta, pocket = pIdx })
                    end
                end
            end
        end
    end

    local bestAngle, bestPocket, bestTargetId
    local bestScore = -math.huge

    for _, cand in ipairs(candidateAngles) do
        local sim = simulateFullTrajectory(layout, clothFrame, cueX, cueY, cand.angle, testPower, spinX, spinY, 3.5, 4)
        if sim and sim.firstBallId and legalIds[sim.firstBallId] and not sim.potMap[0] then
            local pottedLegal = false
            local pottedId = nil
            local pottedPocket = nil
            for pBallId, pInfo in pairs(sim.potMap) do
                if legalIds[pBallId] then
                    pottedLegal = true
                    pottedId = pBallId
                    pottedPocket = pInfo.pocket
                elseif pBallId == 8 and st and st.Target ~= "Eight" then
                    pottedLegal = false
                    break
                end
            end

            if pottedLegal then
                local pathLen = sim.ballPaths[pottedId] and #sim.ballPaths[pottedId] or 50
                local score = 1000 - pathLen
                if score > bestScore then
                    bestScore = score
                    bestAngle = cand.angle
                    bestTargetId = pottedId
                    bestPocket = pottedPocket or cand.pocket
                end
            end
        end
    end

    if not bestAngle then
        notify("Tidak ditemukan jalur pot langsung (geser posisi atau ubah power)")
        return
    end

    if aim then
        aim.angle = bestAngle
        if (aim.power or 0) < 0.1 then
            aim.power = testPower
        end
        if ctrl and st and type(ctrl._mustCall) == "function" and ctrl:_mustCall(st) and bestPocket then
            aim.called = bestPocket
        end
        if ctrl and type(ctrl._refreshAim) == "function" then
            pcall(ctrl._refreshAim, ctrl)
        end
        billiard.lastSimHash = nil
        notify(string.format("Auto-Aim terkunci ke Bola #%d (Sudut %.1f°)", bestTargetId or 0, math.deg(bestAngle)))
    else
        notify(string.format("Sudut pot terbaik: Bola #%d -> %.1f° (geser stik ke arah garis)", bestTargetId or 0, math.deg(bestAngle)))
    end
end

local function dumpBilliardDebugInfo()
    local tbl, bView, cloth = findNearbyBilliardTableAndView()
    local lines = {
        "=== JOYTRIBE BILLIARD DEBUG ===",
        "PhysicsMod: " .. tostring(billiard.physicsMod ~= nil),
        "ConfigMod: " .. tostring(billiard.configMod ~= nil),
        "Controller: " .. tostring(billiard.controller ~= nil),
        "DetectMode: " .. tostring(billiard.lastDetectMode),
        "TablesCached: " .. tostring(billiard.cachedTables and #billiard.cachedTables or 0),
        "Table: " .. tostring(tbl and tbl:GetFullName() or "nil"),
        "BilliardView: " .. tostring(bView and bView:GetFullName() or "nil"),
        "Cloth: " .. tostring(cloth and cloth:GetFullName() or "nil"),
        "LastDebug: " .. tostring(billiard.lastDebugInfo),
    }
    local out = table.concat(lines, "\n")
    if typeof(setclipboard) == "function" then
        setclipboard(out)
        notify("Debug Biliar tersalin ke Clipboard!")
    else
        notify("Clipboard tidak tersedia")
    end
end

local function stepBilliardGuide()
    if not state.billiardGuide then
        hideBilliardGuide()
        setBilliardStatus("Status Biliar: Nonaktif")
        return
    end

    if not initBilliardModules() then
        hideBilliardGuide()
        setBilliardStatus("Status Biliar: Memuat modul fisika biliar...")
        return
    end

    -- Deteksi meja biliar aktif (TableId / ActiveView / CameraFocus / Proximity OBB)
    local tbl, bView, cloth = findNearbyBilliardTableAndView()
    if not tbl or not bView or not cloth then
        hideBilliardGuide()
        billiard.lastSimHash = nil
        setBilliardStatus("Status Biliar: Dekati / duduk di meja biliar (<= " .. tostring(CONFIG.Billiard.MaxTableDistance) .. " studs)")
        return
    end

    ensureViewCache(bView)
    local clothFrame = getClothTopFrame(cloth)

    -- 1. Baca posisi bola (Ball0..Ball15) langsung dari cache BasePart
    local layout = billiard.layoutBuf
    local ballParts = billiard.cachedBallParts
    local b0Part = ballParts[0]
    if not b0Part or b0Part.Parent ~= bView then
        hideBilliardGuide()
        billiard.lastSimHash = nil
        setBilliardStatus("Status Biliar (" .. tbl.Name .. "): Menunggu bola di meja...")
        return
    end

    for id = 0, 15 do
        local p = ballParts[id]
        if p and p.Parent == bView then
            local bx, by = worldToCloth2D(clothFrame, p.Position)
            local slot = layout[id]
            if not slot then
                slot = { x = bx, y = by }
            else
                slot.x = bx
                slot.y = by
            end
            layout[id] = slot
        else
            layout[id] = nil
        end
    end

    local cueX, cueY = layout[0].x, layout[0].y

    -- 2. Sembunyikan garis strip putih pendek bawaan game
    if CONFIG.Billiard.HideDefaultGuide then
        for _, p in ipairs(billiard.cachedGuideParts) do
            if p and p.Parent and p.Transparency < 1 then
                p.Transparency = 1
            end
        end
    end

    -- 3. Dapatkan sudut bidik (angle), power %, dan spinX/spinY secara akurat
    local angle = nil
    local rawPower = 0
    local spinX = 0
    local spinY = 0
    local sourceTag = "Cue"

    local ctrl = billiard.controller
    local st = (ctrl and type(ctrl._myState) == "function") and ctrl:_myState() or nil
    local aim = ctrl and ctrl._aim
    local remoteAim = (ctrl and st and ctrl._remoteAims) and ctrl._remoteAims[st.id] or nil

    if aim and type(aim.angle) == "number" then
        angle = aim.angle
        rawPower = aim.power or 0
        spinX = aim.spinX or 0
        spinY = aim.spinY or 0
        sourceTag = "Aim"
    elseif remoteAim then
        angle = remoteAim.shownAngle or remoteAim.angle
        rawPower = remoteAim.shownPower or remoteAim.power or 0
        sourceTag = "Remote"
    end

    if angle == nil and billiard.cachedCueModel and billiard.cachedCueModel.Parent == bView then
        local tipPart = billiard.cachedCueTip
        local shaftPart = billiard.cachedCueShaft
        if tipPart and shaftPart and tipPart.Parent and shaftPart.Parent then
            local tx, ty = worldToCloth2D(clothFrame, tipPart.Position)
            local sx, sy = worldToCloth2D(clothFrame, shaftPart.Position)
            local dx, dy = tx - sx, ty - sy
            if (dx * dx + dy * dy) > 1e-4 then
                angle = math.atan2(dy, dx)
                local ballRadius = billiard.physicsMod.Radius or 0.384
                local cfgView = billiard.configMod and billiard.configMod.View
                local cueGap = (cfgView and cfgView.CueGap) or 0.2
                local cuePull = (cfgView and cfgView.CuePull) or 2.6
                local distTipToBall = math.sqrt((cueX - tx) ^ 2 + (cueY - ty) ^ 2)
                local pulled = distTipToBall - ballRadius - cueGap
                if pulled > 0.02 then
                    rawPower = math.clamp(pulled / cuePull, 0, 1)
                end
                sourceTag = "3DCue"
            end
        end
    end

    if angle == nil and billiard.cachedGhostPart and billiard.cachedGhostPart.Parent then
        local gx, gy = worldToCloth2D(clothFrame, billiard.cachedGhostPart.Position)
        local dx, dy = gx - cueX, gy - cueY
        if (dx * dx + dy * dy) > 1e-4 then
            angle = math.atan2(dy, dx)
            sourceTag = "Ghost"
        end
    end

    if angle == nil then
        hideBilliardGuide()
        billiard.lastSimHash = nil
        setBilliardStatus("Status Biliar (" .. tbl.Name .. "): Menunggu giliran / bola diam...")
        return
    end

    -- Baca Power % & Spin dari HUD PlayerGui.MiniGames.Billiard
    if not billiard.cachedPowerPct or not billiard.cachedPowerPct.Parent then
        local mgGui = PlayerGui:FindFirstChild("MiniGames")
        local bGui = mgGui and mgGui:FindFirstChild("Billiard")
        if bGui then
            local pwrFrame = bGui:FindFirstChild("Power")
            billiard.cachedPowerPct = pwrFrame and pwrFrame:FindFirstChild("Percent")
            local spinBtn = bGui:FindFirstChild("Spin")
            local face = spinBtn and spinBtn:FindFirstChild("Face")
            billiard.cachedSpinDot = face and face:FindFirstChild("Dot")
        end
    end

    if rawPower <= 0.02 and billiard.cachedPowerPct and billiard.cachedPowerPct:IsA("TextLabel") then
        local pctNum = tonumber(string.match(billiard.cachedPowerPct.Text or "", "(%d+)"))
        if pctNum and pctNum > 0 then
            rawPower = math.clamp(pctNum / 100, 0, 1)
        end
    end
    if spinX == 0 and spinY == 0 and billiard.cachedSpinDot and billiard.cachedSpinDot:IsA("GuiObject") then
        local dot = billiard.cachedSpinDot
        local sx = (dot.Position.X.Scale - 0.5) * 2.5
        local sy = (0.5 - dot.Position.Y.Scale) * 2.5
        if math.abs(sx) > 0.03 or math.abs(sy) > 0.03 then
            spinX = math.clamp(sx, -0.85, 0.85)
            spinY = math.clamp(sy, -0.85, 0.85)
        end
    end

    local effectivePower = (rawPower > 0.02) and rawPower or CONFIG.Billiard.DefaultTestPower

    -- 4. Adaptive Drag Budget + Settle Pass agar selalu mulus 60+ FPS saat digeser maupun diam
    local now = os.clock()
    if billiard.lastRawAngle == nil or math.abs(angle - billiard.lastRawAngle) > 0.0012 then
        billiard.lastRawAngle = angle
        billiard.lastAngleMoveAt = now
    end
    local isDraggingCue = (now - billiard.lastAngleMoveAt) < 0.14

    if isDraggingCue and (now - billiard.lastSimRunAt) < (CONFIG.Billiard.DragSimInterval or 0.033) and billiard.cachedSim ~= nil then
        return
    end

    local qAngle = isDraggingCue and (math.floor(angle * 720 + 0.5) / 720) or (math.floor(angle * 2000 + 0.5) / 2000)

    local hashBuf = billiard.hashBuf
    table.clear(hashBuf)
    hashBuf[1] = string.format("%.3f|%.3f|%.4f|%.2f|%.2f|%.2f|%s", cueX, cueY, qAngle, effectivePower, spinX, spinY, isDraggingCue and "D" or "S")
    local hIdx = 1
    for id = 1, 15 do
        local b = layout[id]
        if b then
            hIdx += 1
            hashBuf[hIdx] = string.format("%d:%.2f,%.2f", id, b.x, b.y)
        end
    end
    local simHash = table.concat(hashBuf, ";")

    local sim = billiard.cachedSim
    if billiard.lastSimHash ~= simHash or not sim then
        billiard.lastSimRunAt = now
        local simTimeLimit = isDraggingCue and (CONFIG.Billiard.DragSimTime or 1.45) or (CONFIG.Billiard.MaxSimTime or 3.8)
        local trackedLimit = isDraggingCue and math.min(5, CONFIG.Billiard.MaxTrackedBalls or 8) or (CONFIG.Billiard.MaxTrackedBalls or 8)
        sim = simulateFullTrajectory(layout, clothFrame, cueX, cueY, qAngle, effectivePower, spinX, spinY, simTimeLimit, trackedLimit)
        billiard.cachedSim = sim
        billiard.lastSimHash = simHash
    else
        return
    end

    if not sim then
        hideBilliardGuide()
        return
    end

    billiard.guidesVisible = true
    billiard.bulkCount = 0
    billiard.lastDebugInfo = string.format(
        "Det=%s | Src=%s | Angle=%.2f° | Power=%d%% | Spin=(%.2f,%.2f) | First=%s",
        billiard.lastDetectMode, sourceTag, math.deg(angle), math.floor(effectivePower * 100 + 0.5), spinX, spinY, tostring(sim.firstBallId)
    )

    -- 5. Render garis lintasan 3D penuh menggunakan BulkMoveTo (1x CFrame update per frame)
    local thick = CONFIG.Billiard.LineThickness
    local diam = sim.ballRadius * 2.02

    renderPolyline3D(billiard.aimParts, sim.aimPoints, CONFIG.Billiard.AimLineColor, thick)

    if sim.ghostWorld then
        billiard.ghostRing = getOrCreateDiscPart(billiard.ghostRing, diam, CONFIG.Billiard.AimLineColor, 0.02, 0.22)
        queueBulkMove(billiard.ghostRing, CFrame.new(sim.ghostWorld) * ROT_90_Z)
    elseif billiard.ghostRing and billiard.ghostRing.Parent and billiard.ghostRing.Transparency < 1 then
        billiard.ghostRing.Transparency = 1
        queueBulkMove(billiard.ghostRing, HIDDEN_CFRAME)
    end

    if sim.targetWorld then
        billiard.targetRing = getOrCreateDiscPart(billiard.targetRing, diam * 1.12, Color3.fromRGB(255, 255, 255), 0.02, 0.32)
        queueBulkMove(billiard.targetRing, CFrame.new(sim.targetWorld) * ROT_90_Z)
    elseif billiard.targetRing and billiard.targetRing.Parent and billiard.targetRing.Transparency < 1 then
        billiard.targetRing.Transparency = 1
        queueBulkMove(billiard.targetRing, HIDDEN_CFRAME)
    end

    local pottedCount = 0
    local cueScratch = sim.potMap[0] ~= nil

    for ballId = 0, 15 do
        local pool = billiard.ballLinePools[ballId]
        if not pool then
            pool = {}
            billiard.ballLinePools[ballId] = pool
        end

        local pts = sim.ballPaths[ballId]
        local showThisBall = pts and #pts >= 2 and (
            (ballId == 0 and CONFIG.Billiard.ShowCuePath)
            or (ballId > 0 and (CONFIG.Billiard.ShowAllBalls or ballId == sim.firstBallId))
        )

        if showThisBall then
            local lineColor = getBallLineColor(ballId)
            if ballId == 0 and cueScratch then
                lineColor = CONFIG.Billiard.ScratchColor
            end
            local lineThick = (ballId == sim.firstBallId) and (thick * 1.15) or (thick * 0.92)
            renderPolyline3D(pool, pts, lineColor, lineThick)

            if CONFIG.Billiard.ShowEndDots and sim.ballEndPos[ballId] then
                local dotDiam = (sim.potMap[ballId] ~= nil) and (diam * 0.95) or (diam * 0.65)
                local dot = getOrCreateDiscPart(billiard.endDotPools[ballId], dotDiam, lineColor, 0.025, 0.08)
                queueBulkMove(dot, CFrame.new(sim.ballEndPos[ballId]) * ROT_90_Z)
                billiard.endDotPools[ballId] = dot
            elseif billiard.endDotPools[ballId] and billiard.endDotPools[ballId].Parent and billiard.endDotPools[ballId].Transparency < 1 then
                billiard.endDotPools[ballId].Transparency = 1
                queueBulkMove(billiard.endDotPools[ballId], HIDDEN_CFRAME)
            end
        else
            hidePoolFrom(pool, 1)
            if billiard.endDotPools[ballId] and billiard.endDotPools[ballId].Parent and billiard.endDotPools[ballId].Transparency < 1 then
                billiard.endDotPools[ballId].Transparency = 1
                queueBulkMove(billiard.endDotPools[ballId], HIDDEN_CFRAME)
            end
        end

        if ballId > 0 and sim.potMap[ballId] then
            pottedCount += 1
        end
    end

    local pocketHighlight = {}
    for ballId, pInfo in pairs(sim.potMap) do
        if type(pInfo.pocket) == "number" then
            if ballId == 0 then
                pocketHighlight[pInfo.pocket] = CONFIG.Billiard.ScratchColor
            elseif not pocketHighlight[pInfo.pocket] then
                pocketHighlight[pInfo.pocket] = CONFIG.Billiard.ObjectPotColor
            end
        end
    end

    local pockets = billiard.physicsMod.Pockets or {}
    for pIdx = 1, 6 do
        local hColor = pocketHighlight[pIdx]
        local pData = pockets[pIdx]
        if hColor and pData then
            local pWorld = clothToWorld(clothFrame, pData[1], pData[2], sim.yLift)
            local pRing = getOrCreateDiscPart(billiard.pocketRingPools[pIdx], (pData[3] or 0.76) * 2.15, hColor, 0.03, 0.12)
            queueBulkMove(pRing, CFrame.new(pWorld) * ROT_90_Z)
            billiard.pocketRingPools[pIdx] = pRing
        elseif billiard.pocketRingPools[pIdx] and billiard.pocketRingPools[pIdx].Parent and billiard.pocketRingPools[pIdx].Transparency < 1 then
            billiard.pocketRingPools[pIdx].Transparency = 1
            queueBulkMove(billiard.pocketRingPools[pIdx], HIDDEN_CFRAME)
        end
    end

    flushBulkMove()

    local statusSummary = string.format(
        "[%s] Power %d%% | Target: %s | Masuk: %d%s",
        billiard.lastDetectMode,
        math.floor(effectivePower * 100 + 0.5),
        sim.firstBallId and ("Bola #" .. tostring(sim.firstBallId)) or "Kosong",
        pottedCount,
        cueScratch and " [AWAS SCRATCH!]" or (pottedCount > 0 and " [POT!]" or "")
    )
    setBilliardStatus("Status Biliar (" .. tbl.Name .. "): " .. statusSummary)
end

pcall(ensureBilliardTriggerHooks)
billiard.stepBilliardGuide = stepBilliardGuide
billiard.autoAimBestPocketShot = autoAimBestPocketShot
billiard.dumpBilliardDebugInfo = dumpBilliardDebugInfo
billiard.hideBilliardGuide = hideBilliardGuide
billiard.destroyBilliardGuide = destroyBilliardGuide
end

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
    flyMod.resetRefs()
    task.spawn(function()
        local root = character:WaitForChild("HumanoidRootPart", 10)
        local humanoid = character:WaitForChild("Humanoid", 10)
        if not root or not humanoid or LocalPlayer.Character ~= character then
            return
        end
        if state.fly then
            if not flyMod.createFlyObjects() then
                state.fly = false
                notify("Fly OFF (gagal setelah respawn)")
            end
        end
        if state.antiSlip and avMod.avHooks.pisangAntiSlipRF then
            pcall(function()
                avMod.avHooks.pisangAntiSlipRF:InvokeServer(true)
            end)
        end
    end)
end))

-- ---------------------------------------------------------------------------
-- Loop utama (100 FPS Optimized)
-- ---------------------------------------------------------------------------
local chessStepTimer = 0
local billiardStepTimer = 0

track(RunService.RenderStepped:Connect(function(dt)
    if state.esp then
        espAccumulator += dt
        if espAccumulator >= CONFIG.ESP.UpdateInterval then
            espAccumulator = 0
            pcall(espMod.updateEsp)
        end
    end
    if state.fly then
        pcall(flyMod.updateFly)
    end
    if state.autoCatchMinigame or state.freezeMovingTarget or state.autoClickGreenButton then
        pcall(avMod.stepZeroHookNetCatch)
    end
end))

track(RunService.Heartbeat:Connect(function(dt)
    if state.chessVisual or state.chessMiniBoard or state.chessAutoMove or state.chessAutoPromo then
        chessStepTimer += dt
        if chessStepTimer >= 0.10 then
            chessStepTimer = 0
            pcall(chess.stepChessAssistant)
        end
    end
    if state.billiardGuide then
        billiardStepTimer += dt
        if billiardStepTimer >= 0.016 then
            billiardStepTimer = 0
            pcall(billiard.stepBilliardGuide)
        end
    end
    if state.speed then
        pcall(spdMod.applySpeed)
    end
    if state.cooldown then
        cdMod.timers.scan += dt
        if cdMod.timers.scan >= 1 then
            cdMod.timers.scan = 0
            pcall(cdMod.scanAllTools)
        end
        pcall(cdMod.enforceCooldown)
    end
    if state.autoUse then
        cdMod.timers.use += dt
        if cdMod.timers.use >= CONFIG.AutoUse.Interval then
            cdMod.timers.use = 0
            pcall(useEquippedTool)
        end
    end
    if state.autoSell then
        cdMod.timers.autoSell += dt
        if cdMod.timers.autoSell >= CONFIG.AlamVoice.AutoSellInterval then
            cdMod.timers.autoSell = 0
            avMod.sellAllAnimalsRemote(true)
        end
    end
    if state.gearBypass then
        pcall(avMod.maintainGearVisualAndReadyState)
        if avMod.avHooks.holdingClick then
            local now = os.clock()
            if CONFIG.AlamVoice.GearInterval <= 0 or (now - avMod.avHooks.lastGearFire >= CONFIG.AlamVoice.GearInterval) then
                avMod.avHooks.lastGearFire = now
                pcall(avMod.fireEquippedGearDirect)
            end
        end
    end
end))

-- ---------------------------------------------------------------------------
-- UI Rayfield (Catalog Layout - Script Alam Voice izin tampil)
-- ---------------------------------------------------------------------------
local Window = Rayfield:CreateWindow({
    Name = "Script Alam Voice izin tampil",
    LoadingTitle = "Script Alam Voice izin tampil",
    LoadingSubtitle = "Catalog Hub • Catur AI, Biliar 3D Guide, Jaring & Gear, Combat & Movement",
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
            Name = "Keybind • " .. spec.name,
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

-- ===========================================================================
do
-- CATALOG 1: ALAM VOICE (Minigame Jaring, Auto-Sell, Gear & Anti-Slip)
-- ===========================================================================
local AlamTab = Window:CreateTab("Catalog • Alam Voice", 4483362458)

AlamTab:CreateSection("Status & Monitoring")
avMod.avState.statusLabel = AlamTab:CreateLabel("Status: Menunggu UI 'Catch / Capture the ...'")

AlamTab:CreateSection("Katalog 1 • Minigame Jaring & Capture")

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
    Name = "Kecepatan Klik Minigame Capture",
    Range = { 0.01, 0.20 },
    Increment = 0.01,
    Suffix = " s",
    CurrentValue = CONFIG.AlamVoice.ClickInterval,
    Flag = "JoytribeCatchSpeed",
    Callback = function(value)
        CONFIG.AlamVoice.ClickInterval = value
    end,
})

AlamTab:CreateSection("Katalog 2 • Ekonomi & Auto-Sell Hewan")

addFeature(AlamTab, {
    name = "Auto Sell Semua Hewan (Otomatis Berkala)",
    flag = "JoytribeAutoSell",
    get = function() return state.autoSell end,
    set = function(value)
        state.autoSell = value
        if value then
            cdMod.timers.autoSell = CONFIG.AlamVoice.AutoSellInterval
        end
        return true
    end,
})

AlamTab:CreateSlider({
    Name = "Interval Auto-Sell Hewan",
    Range = { 1, 30 },
    Increment = 1,
    Suffix = " s",
    CurrentValue = CONFIG.AlamVoice.AutoSellInterval,
    Flag = "JoytribeAutoSellInterval",
    Callback = function(value)
        CONFIG.AlamVoice.AutoSellInterval = value
    end,
})

AlamTab:CreateButton({
    Name = "Jual Semua Hewan Sekarang (1x Remote)",
    Callback = function()
        avMod.sellAllAnimalsRemote(false)
    end,
})

AlamTab:CreateSection("Katalog 3 • Gear & Perlindungan (Pisang / Snowball)")

addFeature(AlamTab, {
    name = "Bypass Cooldown Gear (Pisang & Snowball)",
    flag = "JoytribeGearBypass",
    get = function() return state.gearBypass end,
    set = avMod.setGearBypass,
})

AlamTab:CreateSlider({
    Name = "Interval Spam Gear",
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
    name = "Anti-Slip (Kebal Terpeleset Kulit Pisang)",
    flag = "JoytribeAntiSlip",
    get = function() return state.antiSlip end,
    set = avMod.setAntiSlip,
})

AlamTab:CreateSection("Katalog 4 • Diagnostik Alam Voice")

AlamTab:CreateButton({
    Name = "Dump GUI Capture & Remote ke Clipboard",
    Callback = function()
        local ok, msg = avMod.dumpNetAndGuiStructure()
        Rayfield:Notify({
            Title = ok and "Dump Berhasil" or "Info",
            Content = msg,
            Duration = 3,
        })
    end,
})

end

-- ===========================================================================
do
-- CATALOG 2: CATUR AI GRANDMASTER (Guideline 3D/2D, Auto-Move & Engine Tuning)
-- ===========================================================================
local ChessTab = Window:CreateTab("Catalog • Catur AI", 4483362458)

ChessTab:CreateSection("Status Meja & Engine")
chess.statusLabel = ChessTab:CreateLabel("Status Catur: Belum aktif")

ChessTab:CreateSection("Katalog 1 • Visual & Guideline Papan")

addFeature(ChessTab, {
    name = "Chess 3D Blue Guideline (Kotak & Garis Biru di Papan)",
    flag = "JoytribeChessVisual",
    default = false,
    key = "F4",
    get = function() return state.chessVisual end,
    set = function(value)
        state.chessVisual = value
        if not value then
            chess.hideChessMarkers()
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

ChessTab:CreateSection("Katalog 2 • Otomasi Langkah & Promosi")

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
        if not chess.initChessModules() then
            notify("Modul Catur Alam Voice belum siap")
            return
        end
        local turnState, _, _, myColor = chess.getMyActiveTurnState()
        if not turnState then
            notify("Bukan giliranmu atau belum duduk di meja catur")
            return
        end
        if chess.bestMove then
            if chess.executeChessMoveNow(chess.bestMove) then
                notify("Jalan: " .. (chess.bestMove.notation or (chess._sqToAlgebraic(chess.bestMove.fromSq) .. " -> " .. chess._sqToAlgebraic(chess.bestMove.toSq))))
            else
                notify("Gagal menjalankan langkah")
            end
            return
        end
        task.spawn(function()
            local mv = chess._computeBestChessMove(turnState, myColor, true)
            if mv and chess.executeChessMoveNow(mv) then
                notify("Jalan: " .. (mv.notation or (chess._sqToAlgebraic(mv.fromSq) .. " -> " .. chess._sqToAlgebraic(mv.toSq))))
            else
                notify("Gagal menjalankan langkah")
            end
        end)
    end,
})

ChessTab:CreateSection("Katalog 3 • Gaya Pembukaan & Parameter Engine")

ChessTab:CreateDropdown({
    Name = "Repertoar Pembukaan (2800+ ELO)",
    Options = { "Solid / Master (2800+)", "Positional / Catalan", "Sharp / Tactical", "Off (Pure Engine)" },
    CurrentOption = { CONFIG.Chess.OpeningStyle },
    MultipleOptions = false,
    Flag = "JoytribeChessOpeningStyle",
    Callback = function(selection)
        local choice = type(selection) == "table" and selection[1] or selection
        if type(choice) == "string" then
            CONFIG.Chess.OpeningStyle = choice
            chess.lastEvalKey = nil
        end
    end,
})

ChessTab:CreateSlider({
    Name = "Kedalaman Berpikir AI (Depth)",
    Range = { 3, 9 },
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
    Name = "Waktu Berpikir Maksimal AI (Think Time)",
    Range = { 0.1, 1.5 },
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
    Name = "Jeda Auto-Move (Humanizer)",
    Range = { 0.05, 1.5 },
    Increment = 0.05,
    Suffix = " s",
    CurrentValue = CONFIG.Chess.AutoMoveDelay,
    Flag = "JoytribeChessDelay",
    Callback = function(value)
        CONFIG.Chess.AutoMoveDelay = value
    end,
})

ChessTab:CreateButton({
    Name = "Dump Debug Meja Catur ke Clipboard",
    Callback = chess.dumpChessDebugInfo,
})

end

-- ===========================================================================
do
-- CATALOG 3: BILLIARD 3D FULL TRAJECTORY GUIDE & AUTO-AIM
-- ===========================================================================
local BilliardTab = Window:CreateTab("Catalog • Biliar 3D", 4483362458)

BilliardTab:CreateSection("Status Meja & Prediksi Fisika")
billiard.statusLabel = BilliardTab:CreateLabel("Status Biliar: Menunggu meja terdekat...")

BilliardTab:CreateSection("Katalog 1 • Garis Pantulan Penuh (Proximity Locked)")

addFeature(BilliardTab, {
    name = "Billiard 3D Full Trajectory Guide (Hanya Meja Dekat Karakter)",
    flag = "JoytribeBilliardGuide",
    default = true,
    key = "F3",
    get = function() return state.billiardGuide end,
    set = function(value)
        state.billiardGuide = value
        if not value then
            billiard.hideBilliardGuide()
        else
            billiard.lastSimHash = nil
        end
        return true
    end,
})

BilliardTab:CreateSlider({
    Name = "Radius Deteksi Meja Dekat Karakter",
    Range = { 14, 60 },
    Increment = 2,
    Suffix = " studs",
    CurrentValue = CONFIG.Billiard.MaxTableDistance,
    Flag = "JoytribeBilliardMaxDist",
    Callback = function(value)
        CONFIG.Billiard.MaxTableDistance = value
        billiard.activeTable = nil
        billiard.lastSimHash = nil
    end,
})

BilliardTab:CreateToggle({
    Name = "Sembunyikan Garis Strip Pendek Bawaan Game",
    CurrentValue = CONFIG.Billiard.HideDefaultGuide,
    Flag = "JoytribeBilliardHideDefault",
    Callback = function(value)
        CONFIG.Billiard.HideDefaultGuide = value
    end,
})

BilliardTab:CreateToggle({
    Name = "Tampilkan Jalur Pantulan Semua Bola (Multi-Ball Cheto)",
    CurrentValue = CONFIG.Billiard.ShowAllBalls,
    Flag = "JoytribeBilliardShowAllBalls",
    Callback = function(value)
        CONFIG.Billiard.ShowAllBalls = value
        billiard.lastSimHash = nil
    end,
})

BilliardTab:CreateToggle({
    Name = "Tampilkan Jalur Pantulan Bola Putih (Cue Path)",
    CurrentValue = CONFIG.Billiard.ShowCuePath,
    Flag = "JoytribeBilliardShowCuePath",
    Callback = function(value)
        CONFIG.Billiard.ShowCuePath = value
        billiard.lastSimHash = nil
    end,
})

BilliardTab:CreateToggle({
    Name = "Tampilkan Titik Lingkaran Akhir Tiap Bola",
    CurrentValue = CONFIG.Billiard.ShowEndDots,
    Flag = "JoytribeBilliardShowEndDots",
    Callback = function(value)
        CONFIG.Billiard.ShowEndDots = value
        billiard.lastSimHash = nil
    end,
})

BilliardTab:CreateSection("Katalog 2 • Auto-Aim & Kalibrasi Garis")

BilliardTab:CreateButton({
    Name = "Auto-Aim Pukulan Pot Terbaik Sekarang (1x)",
    Callback = billiard.autoAimBestPocketShot,
})

BilliardTab:CreateSlider({
    Name = "Maksimal Bola Pantulan Dirender (Anti-Lag Break)",
    Range = { 1, 15 },
    Increment = 1,
    Suffix = " bola",
    CurrentValue = CONFIG.Billiard.MaxTrackedBalls,
    Flag = "JoytribeBilliardMaxTracked",
    Callback = function(value)
        CONFIG.Billiard.MaxTrackedBalls = value
        billiard.lastSimHash = nil
    end,
})

BilliardTab:CreateSlider({
    Name = "Durasi Simulasi Pantulan Maksimal",
    Range = { 1.5, 8.0 },
    Increment = 0.5,
    Suffix = " s",
    CurrentValue = CONFIG.Billiard.MaxSimTime,
    Flag = "JoytribeBilliardMaxSimTime",
    Callback = function(value)
        CONFIG.Billiard.MaxSimTime = value
        billiard.lastSimHash = nil
    end,
})

BilliardTab:CreateSlider({
    Name = "Ketebalan Garis 3D Biliar",
    Range = { 0.02, 0.12 },
    Increment = 0.005,
    Suffix = " studs",
    CurrentValue = CONFIG.Billiard.LineThickness,
    Flag = "JoytribeBilliardThickness",
    Callback = function(value)
        CONFIG.Billiard.LineThickness = value
        billiard.lastSimHash = nil
    end,
})

BilliardTab:CreateButton({
    Name = "Dump Debug Meja Biliar ke Clipboard",
    Callback = billiard.dumpBilliardDebugInfo,
})

end

-- ===========================================================================
do
-- CATALOG 4: COMBAT & VISUAL (ESP & Aimbot)
-- ===========================================================================
local CombatTab = Window:CreateTab("Catalog • Combat & ESP", 4483362458)

CombatTab:CreateSection("Katalog 1 • Player ESP")

addFeature(CombatTab, {
    name = "Player ESP (Highlight + Nama & Jarak)",
    flag = "JoytribeESP",
    key = "F1",
    get = function() return state.esp end,
    set = function(value) espMod.setEsp(value); return true end,
})

CombatTab:CreateToggle({
    Name = "ESP Team Check (Sembunyikan Satu Tim)",
    CurrentValue = CONFIG.ESP.TeamCheck,
    Flag = "JoytribeESPTeam",
    Callback = function(value) CONFIG.ESP.TeamCheck = value end,
})

CombatTab:CreateSlider({
    Name = "Jarak Maksimal ESP",
    Range = { 100, 5000 },
    Increment = 100,
    Suffix = " studs",
    CurrentValue = CONFIG.ESP.MaxDistance,
    Flag = "JoytribeESPDist",
    Callback = function(value) CONFIG.ESP.MaxDistance = value end,
})

CombatTab:CreateSection("Katalog 2 • Camera Aimbot")

addFeature(CombatTab, {
    name = "Camera Aimbot",
    flag = "JoytribeAim",
    key = "F2",
    get = function() return state.aim end,
    set = function(value) aimMod.setAim(value); return true end,
})

CombatTab:CreateDropdown({
    Name = "Tombol Aktivasi Aimbot",
    Options = { "Right Mouse", "Left Mouse", "E", "Q", "LeftShift", "Always" },
    CurrentOption = { CONFIG.Aim.ActivationKey },
    MultipleOptions = false,
    Flag = "JoytribeAimKey",
    Callback = function(selection)
        local choice = type(selection) == "table" and selection[1] or selection
        if type(choice) == "string" then CONFIG.Aim.ActivationKey = choice end
    end,
})

CombatTab:CreateDropdown({
    Name = "Bagian Tubuh Target",
    Options = { "Head", "HumanoidRootPart", "UpperTorso", "Torso" },
    CurrentOption = { CONFIG.Aim.TargetPart },
    MultipleOptions = false,
    Flag = "JoytribeAimPart",
    Callback = function(selection)
        local choice = type(selection) == "table" and selection[1] or selection
        if type(choice) == "string" then CONFIG.Aim.TargetPart = choice end
    end,
})

CombatTab:CreateSlider({
    Name = "Radius FOV Aimbot",
    Range = { 20, 600 },
    Increment = 5,
    Suffix = " px",
    CurrentValue = CONFIG.Aim.FOV,
    Flag = "JoytribeAimFOV",
    Callback = function(value) CONFIG.Aim.FOV = value end,
})

CombatTab:CreateSlider({
    Name = "Kekuatan Aimbot (Smoothing)",
    Range = { 0.05, 1 },
    Increment = 0.05,
    CurrentValue = CONFIG.Aim.Strength,
    Flag = "JoytribeAimStrength",
    Callback = function(value) CONFIG.Aim.Strength = value end,
})

CombatTab:CreateSlider({
    Name = "Prediksi Gerakan Target",
    Range = { 0, 0.5 },
    Increment = 0.01,
    Suffix = " s",
    CurrentValue = CONFIG.Aim.PredictionSeconds,
    Flag = "JoytribeAimPred",
    Callback = function(value) CONFIG.Aim.PredictionSeconds = value end,
})

CombatTab:CreateToggle({
    Name = "Aimbot Team Check",
    CurrentValue = CONFIG.Aim.TeamCheck,
    Flag = "JoytribeAimTeam",
    Callback = function(value) CONFIG.Aim.TeamCheck = value end,
})

CombatTab:CreateToggle({
    Name = "Aimbot Wall Check (Terhalang Tembok)",
    CurrentValue = CONFIG.Aim.WallCheck,
    Flag = "JoytribeAimWall",
    Callback = function(value) CONFIG.Aim.WallCheck = value end,
})

CombatTab:CreateToggle({
    Name = "Tampilkan Lingkaran FOV",
    CurrentValue = CONFIG.Aim.ShowFov,
    Flag = "JoytribeAimShowFov",
    Callback = function(value) CONFIG.Aim.ShowFov = value end,
})

end

-- ===========================================================================
do
-- CATALOG 5: MOVEMENT & TELEPORT
-- ===========================================================================
local MoveTab = Window:CreateTab("Catalog • Movement & TP", 4483362458)

MoveTab:CreateSection("Katalog 1 • Gerakan Karakter")

addFeature(MoveTab, {
    name = "Fly (WASD + Space / Ctrl)",
    flag = "JoytribeFly",
    key = "F",
    get = function() return state.fly end,
    set = flyMod.setFly,
})

MoveTab:CreateSlider({
    Name = "Kecepatan Fly",
    Range = { 10, 300 },
    Increment = 5,
    Suffix = " studs/s",
    CurrentValue = CONFIG.Fly.Speed,
    Flag = "JoytribeFlySpeed",
    Callback = function(value) CONFIG.Fly.Speed = value end,
})

addFeature(MoveTab, {
    name = "Speed Hack (WalkSpeed)",
    flag = "JoytribeSpeed",
    key = "V",
    get = function() return state.speed end,
    set = function(value) spdMod.setSpeed(value); return true end,
})

MoveTab:CreateSlider({
    Name = "Nilai WalkSpeed",
    Range = { 16, 200 },
    Increment = 1,
    CurrentValue = CONFIG.Speed.WalkSpeed,
    Flag = "JoytribeWalkSpeed",
    Callback = function(value) CONFIG.Speed.WalkSpeed = value end,
})

addFeature(MoveTab, {
    name = "Noclip (Tembus Dinding)",
    flag = "JoytribeNoclip",
    key = "N",
    get = function() return state.noclip end,
    set = function(value) nocMod.setNoclip(value); return true end,
})

addFeature(MoveTab, {
    name = "Infinite Jump",
    flag = "JoytribeInfJump",
    get = function() return state.infJump end,
    set = function(value) state.infJump = value; return true end,
})

MoveTab:CreateSection("Katalog 2 • Teleportasi")

MoveTab:CreateSlider({
    Name = "Kecepatan Gerak Teleport (0 = Instan)",
    Range = { 0, 500 },
    Increment = 10,
    Suffix = " studs/s",
    CurrentValue = CONFIG.Teleport.StudsPerSecond,
    Flag = "JoytribeTPSpeed",
    Callback = function(value) CONFIG.Teleport.StudsPerSecond = value end,
})

local selectedPlayerName = nil

local function otherPlayerNames()
    local list = {}
    for _, player in ipairs(Players:GetPlayers()) do
        if player ~= LocalPlayer then
            table.insert(list, player.Name)
        end
    end
    if #list == 0 then
        table.insert(list, "(Tidak ada pemain lain)")
    end
    return list
end

local playerDropdown = MoveTab:CreateDropdown({
    Name = "Pilih Pemain Target",
    Options = otherPlayerNames(),
    CurrentOption = {},
    MultipleOptions = false,
    Flag = "JoytribeTPPlayer",
    Callback = function(selection)
        local choice = type(selection) == "table" and selection[1] or selection
        selectedPlayerName = (type(choice) == "string" and choice ~= "(Tidak ada pemain lain)") and choice or nil
    end,
})

MoveTab:CreateButton({
    Name = "Teleport ke Pemain Terpilih",
    Callback = function()
        if selectedPlayerName then
            tpMod.teleportToPlayerByName(selectedPlayerName)
        else
            notify("Pilih pemain terlebih dahulu")
        end
    end,
})

MoveTab:CreateButton({
    Name = "Segarkan Daftar Pemain",
    Callback = function()
        playerDropdown:Refresh(otherPlayerNames())
        notify("Daftar pemain diperbarui")
    end,
})

MoveTab:CreateButton({
    Name = "Teleport ke Arah Kursor Mouse",
    Callback = tpMod.teleportToMouse,
})

MoveTab:CreateKeybind({
    Name = "Keybind • Teleport ke Mouse",
    CurrentKeybind = "T",
    HoldToInteract = false,
    Flag = "JoytribeTPMouseKey",
    Callback = tpMod.teleportToMouse,
})

MoveTab:CreateInput({
    Name = "Koordinat Teleport (X, Y, Z)",
    PlaceholderText = "0, 50, 0",
    RemoveTextAfterFocusLost = false,
    Flag = "JoytribeTPCoords",
    Callback = function(text)
        if text == "" then
            return
        end
        local position = parseVector3(text)
        if not position then
            notify("Format harus: X, Y, Z")
            return
        end
        tpMod.teleportTo(CFrame.new(position))
    end,
})

MoveTab:CreateButton({
    Name = "Simpan Posisi Saat Ini",
    Callback = tpMod.saveCurrentCFrame,
})

MoveTab:CreateButton({
    Name = "Kembali ke Posisi Tersimpan",
    Callback = tpMod.returnSavedCFrame,
})

end

-- ===========================================================================
do
-- CATALOG 6: TOOLS & SYSTEM (Anti-Cooldown, Auto-Use & Cleanup)
-- ===========================================================================
local SystemTab = Window:CreateTab("Catalog • Tools & System", 4483362458)

SystemTab:CreateSection("Katalog 1 • Tool & Utility")

addFeature(SystemTab, {
    name = "Anti-Cooldown Tool (Eksperimental)",
    flag = "JoytribeCooldown",
    get = function() return state.cooldown end,
    set = function(value) cdMod.setCooldown(value); return true end,
})

SystemTab:CreateInput({
    Name = "Pola Nama Cooldown Tambahan (pisahkan koma)",
    PlaceholderText = "reload, casttime, stun",
    RemoveTextAfterFocusLost = false,
    Flag = "JoytribeCooldownPatterns",
    Callback = function(text)
        table.clear(CONFIG.Cooldown.ExtraPatterns)
        for token in string.gmatch(text or "", "[^,%s]+") do
            table.insert(CONFIG.Cooldown.ExtraPatterns, string.lower(token))
        end
        if state.cooldown then
            local found = cdMod.scanAllTools()
            notify("Pola diperbarui (" .. found .. " nilai ditemukan)")
        end
    end,
})

addFeature(SystemTab, {
    name = "Auto-Use Tool Terpasang",
    flag = "JoytribeAutoUse",
    get = function() return state.autoUse end,
    set = function(value) state.autoUse = value; return true end,
})

SystemTab:CreateSlider({
    Name = "Interval Auto-Use Tool",
    Range = { 0.05, 2 },
    Increment = 0.05,
    Suffix = " s",
    CurrentValue = CONFIG.AutoUse.Interval,
    Flag = "JoytribeAutoUseInterval",
    Callback = function(value) CONFIG.AutoUse.Interval = value end,
})

SystemTab:CreateSection("Katalog 2 • Sistem & Keamanan")

addFeature(SystemTab, {
    name = "Anti-AFK (Cegah Kick 20 Menit)",
    flag = "JoytribeAntiAfk",
    default = true,
    get = function() return state.antiAfk end,
    set = function(value) state.antiAfk = value; return true end,
})

SystemTab:CreateButton({
    Name = "Matikan Semua Fitur & Hapus UI",
    Callback = function()
        if typeof(env.JoytribeRayfieldCleanup) == "function" then
            env.JoytribeRayfieldCleanup()
        end
    end,
})

end

-- ---------------------------------------------------------------------------
-- Cleanup
-- ---------------------------------------------------------------------------
local cleanedUp = false

local function cleanup()
    if cleanedUp then
        return
    end
    cleanedUp = true

    tpMod.cancel()
    state.esp = false
    state.aim = false
    state.fly = false
    state.speed = false
    state.noclip = false
    state.cooldown = false
    state.autoUse = false
    state.infJump = false
    state.antiAfk = false
    state.autoCatchMinigame = false
    state.freezeMovingTarget = false
    state.autoClickGreenButton = false
    state.autoSell = false
    state.gearBypass = false
    state.antiSlip = false
    state.chessVisual = false
    state.chessMiniBoard = false
    state.chessAutoMove = false
    state.chessAutoPromo = false
    state.billiardGuide = false

    for _, connection in ipairs(connections) do
        pcall(function() connection:Disconnect() end)
    end
    table.clear(connections)

    aimMod.cleanup()
    espMod.cleanup()
    chess.destroyChessMarkers()
    chess.destroyMiniBoardGui()
    billiard.destroyBilliardGuide()

    flyMod.destroyFlyObjects()
    spdMod.restoreSpeed()
    nocMod.restoreNoclip()
    cdMod.restoreCooldowns()

    pcall(function() Rayfield:Destroy() end)
    if env.JoytribeRayfieldCleanup == cleanup then
        env.JoytribeRayfieldCleanup = nil
    end
end

env.JoytribeRayfieldCleanup = cleanup
notify("Script Alam Voice izin tampil siap! Biliar 3D Guide aktif otomatis pada meja terdekat.")

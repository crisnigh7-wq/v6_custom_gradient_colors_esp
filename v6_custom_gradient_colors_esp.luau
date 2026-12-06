--[[
    v10_custom_gradient_colors_esp.luau
    Universal player ESP — drop into any Roblox script.

    USAGE
    -----
    1.  loadstring(game:HttpGet("..."))()   -- or paste inline
    2.  Flip features on/off in esp.toggles (one block, all true/false).
    3.  Tune colours/style in the matching esp.* sub-tables.
    4.  esp.Unload() cleans up everything (re-exec auto-unloads too).
    5.  Override esp.isEnemy(player) for a team check.

    HEALTH BAR
    ----------
    Smooth gradient painted across the WHOLE bar: colorHigh at the full-HP
    end, colorLow at the empty end, blended in HSV so the mids are vivid
    (green → yellow → orange → red). The gradient is mapped to the real bar,
    so at full HP you see the whole sweep and as HP drops the green end
    disappears first — low HP shows only red/orange. Colours are fully
    customizable (esp.healthBar.colorLow / colorHigh).
]]

-- ================================================================
-- Services & locals
-- ================================================================
local players  = game:GetService("Players")
local run      = game:GetService("RunService")
local ws       = game:GetService("Workspace")

local lp       = players.LocalPlayer

local drawingnew  = Drawing.new
local colornew    = Color3.fromRGB
local vec2        = Vector2.new
local vec3        = Vector3.new
local mathfloor   = math.floor
local mathclamp   = math.clamp
local mathmax     = math.max
local mathmin     = math.min
local mathtan     = math.tan
local mathrad     = math.rad
local tableinsert = table.insert
local ipairs      = ipairs
local pairs       = pairs

local HEALTH_SLICES = 40   -- pooled max; actual count adapts to bar height

-- ================================================================
-- Teardown registry
-- ================================================================
local teardown = { drawings = {}, connections = {}, instances = {} }

local function newDrawing(class, props)
    local h = drawingnew(class)
    for k, v in pairs(props or {}) do h[k] = v end
    tableinsert(teardown.drawings, h)
    return h
end

local function newCham(props)
    local h = Instance.new("Highlight")
    h.Parent = game:GetService("CoreGui")
    for k, v in pairs(props or {}) do h[k] = v end
    tableinsert(teardown.instances, h)
    return h
end

local function bindConn(conn)
    tableinsert(teardown.connections, conn)
    return conn
end

-- ================================================================
-- ESP settings
-- ================================================================
local esp = {
    enabled  = true,
    maxDist  = 0,       -- 0 = unlimited

    -- ============================================================
    -- QUICK TOGGLES — flip true / false (one place for testing)
    -- ============================================================
    toggles = {
        box        = true,
        boxFill    = false,
        healthBar  = true,
        healthText     = false,
        healthTextMatchBar = false,  -- health % uses the bar's current colour
        name       = true,
        distance   = true,
        weapon     = false,
        viewAngle  = false,
        chams      = false,
    },

    -- ============================================================
    -- STYLING — colours / style only (no enable flags here)
    -- ============================================================
    -- box: type = "Normal" or "Corner"
    box          = { type = "Normal", color = colornew(255,255,255), thickness = 1, outline = true },

    filledBox    = { color = colornew(255,255,255), transparency = 0.6 },

    -- health bar: position "Left" (vertical) or "Top" (horizontal)
    -- colorLow = colour at 0% HP (empty end), colorHigh = colour at 100% (full end)
    healthBar    = {
        outline   = true,
        position  = "Left",
        colorLow  = colornew(255,  0,  0),   -- red  (empty)
        colorHigh = colornew(  0,255,  0),   -- green (full)
    },

    -- color = fixed text colour, used when toggles.healthTextMatchBar = false
    healthText   = { color = colornew(255,255,255) },

    name         = { displayName = true, color = colornew(255,255,255) },
    distance     = { color = colornew(200,200,200) },
    weapon       = { color = colornew(255,220,80) },
    viewAngle    = { color = colornew(255,255,255), length = 10 },

    chams        = {
        visCheck            = false,      -- green when visible, red when not
        fillColor           = colornew(255,255,255),
        outlineColor        = colornew(0,0,0),
        fillTransparency    = 0.4,
        outlineTransparency = 0,
    },

    -- font
    fontSize = 13,
    font     = 2,

    -- team check: return false for allies, true for enemies
    isEnemy = function(player)
        return true
    end,
}

-- ================================================================
-- Backward compatibility (v6 style)
-- Old scripts set enables on the sub-tables, e.g. esp.box.enabled = true
-- or esp.healthText.matchGradient = true. These proxy to esp.toggles so
-- both the v6 way and the new esp.toggles.* way work, with one source of
-- truth. Reading/writing .enabled (and .matchGradient) just maps across.
-- ================================================================
do
    local function proxyEnable(subName, keymap)
        local t = esp[subName]
        setmetatable(t, {
            __index = function(tbl, k)
                local tk = keymap[k]
                if tk ~= nil then return esp.toggles[tk] end
                return rawget(tbl, k)
            end,
            __newindex = function(tbl, k, v)
                local tk = keymap[k]
                if tk ~= nil then esp.toggles[tk] = v else rawset(tbl, k, v) end
            end,
        })
    end
    proxyEnable("box",        { enabled = "box" })
    proxyEnable("filledBox",  { enabled = "boxFill" })
    proxyEnable("healthBar",  { enabled = "healthBar" })
    proxyEnable("healthText", { enabled = "healthText", matchGradient = "healthTextMatchBar" })
    proxyEnable("name",       { enabled = "name" })
    proxyEnable("distance",   { enabled = "distance" })
    proxyEnable("weapon",     { enabled = "weapon" })
    proxyEnable("viewAngle",  { enabled = "viewAngle" })
    proxyEnable("chams",      { enabled = "chams" })
end

-- ================================================================
-- Constants
-- ================================================================
local COLOR_BLACK     = colornew(0,0,0)
local COLOR_VIS_FILL  = colornew(0,255,0)
local COLOR_VIS_OUT   = colornew(0,180,0)
local COLOR_INVIS_FILL= colornew(255,0,0)
local COLOR_INVIS_OUT = colornew(180,0,0)
local color3fromHSV   = Color3.fromHSV
local color3toHSV     = Color3.toHSV

-- Smooth HSV interpolation (short hue arc) — vivid green→yellow→orange→red.
-- t = 0 -> colorA, t = 1 -> colorB.
local function lerpGradColor(t, colorA, colorB)
    local h1, s1, v1 = color3toHSV(colorA)
    local h2, s2, v2 = color3toHSV(colorB)
    local dh = h2 - h1
    if dh >  0.5 then dh = dh - 1 end
    if dh < -0.5 then dh = dh + 1 end
    local h = (h1 + dh * t) % 1
    return color3fromHSV(h, s1 + (s2 - s1) * t, v1 + (v2 - v1) * t)
end

local CORNER_DEFS = {  -- { cornerFracX, cornerFracY, dirX, dirY }
    {0,0, 1,0},{0,0,0, 1},
    {1,0,-1,0},{1,0,0, 1},
    {0,1, 1,0},{0,1,0,-1},
    {1,1,-1,0},{1,1,0,-1},
}

-- ================================================================
-- Frame counter
-- ================================================================
local _frame = 0
bindConn(run.Heartbeat:Connect(function()
    _frame = _frame + 1
end))

-- ================================================================
-- GetPlayers cache
-- ================================================================
local _cachedPlayers      = {}
local _cachedPlayersFrame = -1

local function getPlayers()
    if _cachedPlayersFrame ~= _frame then
        local fresh = players:GetPlayers()
        local n = #fresh
        for i = 1, n do _cachedPlayers[i] = fresh[i] end
        for i = n + 1, #_cachedPlayers do _cachedPlayers[i] = nil end
        _cachedPlayersFrame = _frame
    end
    return _cachedPlayers
end

-- ================================================================
-- heightScale cache
-- ================================================================
local _cachedVpY, _cachedFov, _cachedHeightScale

-- ================================================================
-- Visibility cache
-- ================================================================
local _visCache     = {}
local _visCachePool = {}
local _visCachePoolN= 0

local _losParams = RaycastParams.new()
_losParams.FilterType = Enum.RaycastFilterType.Exclude
local _losFilter = { nil, nil }

local function checkLOS(camera, model)
    local hrp = model:FindFirstChild("HumanoidRootPart")
    if not hrp then return false end
    _losFilter[1] = lp.Character
    _losFilter[2] = model
    _losParams.FilterDescendantsInstances = _losFilter
    local dir = hrp.Position - camera.CFrame.Position
    return ws:Raycast(camera.CFrame.Position, dir, _losParams) == nil
end

local function getVisible(player, camera, model)
    local cached = _visCache[player]
    if cached ~= nil then return cached end
    local result = checkLOS(camera, model)
    _visCache[player] = result
    return result
end

-- ================================================================
-- Drawing helpers
-- ================================================================
local function drawCorners(corners, bx, by, bw, bh, color)
    local len = bw * 0.28
    for i = 1, 8 do
        local d  = CORNER_DEFS[i]
        local px = bx + d[1] * bw
        local py = by + d[2] * bh
        local ln = corners[i]
        ln.From    = vec2(px, py)
        ln.To      = vec2(px + d[3]*len, py + d[4]*len)
        ln.Color   = color
        ln.Visible = true
    end
end

-- ================================================================
-- Player pool
-- ================================================================
local _pool = {}

local function allocate(player)
    if _pool[player] then return end
    local e = {
        boxOutline  = newDrawing("Square", { Thickness = 3,  Visible = false, Color = COLOR_BLACK }),
        box         = newDrawing("Square", { Thickness = 1,  Visible = false }),
        filledBox   = newDrawing("Square", { Filled = true,  Visible = false }),
        corners     = {},
        healthOutline = newDrawing("Line", { Thickness = 3, Visible = false, Color = COLOR_BLACK }),
        healthGrad  = (function()
            local t = {}
            for i = 1, HEALTH_SLICES do
                tableinsert(t, newDrawing("Line", { Thickness = 2, Visible = false }))
            end
            return t
        end)(),
        name        = newDrawing("Text",   { Size = 13, Font = 2, Center = true, Outline = true, Visible = false }),
        healthText  = newDrawing("Text",   { Size = 13, Font = 2, Center = true, Outline = true, Visible = false }),
        infoText    = newDrawing("Text",   { Size = 13, Font = 2, Center = true, Outline = true, Visible = false }),
        viewAngle   = newDrawing("Line",   { Thickness = 1,  Visible = false }),
        cham        = newCham({ Enabled = false }),
        _hidden     = false,
        _fontSize   = 13,
        _toolName   = nil,
        _toolAt     = 0,
    }
    for i = 1, 8 do
        tableinsert(e.corners, newDrawing("Line", { Thickness = 2, Visible = false }))
    end
    _pool[player] = e
end

local function release(player)
    local e = _pool[player]
    if not e then return end
    _pool[player] = nil
    for _, h in pairs(e) do
        if typeof(h) == "table" then
            for _, sub in ipairs(h) do pcall(function() sub:Remove() end) end
        elseif typeof(h) == "Instance" then
            pcall(function() h:Destroy() end)
        else
            pcall(function() h:Remove() end)
        end
    end
end

local function hideEntry(e)
    if e._hidden then return end
    e._hidden = true
    e.name.Visible        = false
    e.boxOutline.Visible  = false
    e.box.Visible         = false
    e.filledBox.Visible   = false
    e.healthOutline.Visible = false
    local hg = e.healthGrad
    for i = 1, HEALTH_SLICES do hg[i].Visible = false end
    e.healthText.Visible  = false
    e.infoText.Visible    = false
    e.viewAngle.Visible   = false
    e.cham.Enabled        = false
    local cn = e.corners
    cn[1].Visible = false; cn[2].Visible = false
    cn[3].Visible = false; cn[4].Visible = false
    cn[5].Visible = false; cn[6].Visible = false
    cn[7].Visible = false; cn[8].Visible = false
end

-- ================================================================
-- Connect existing + future players
-- ================================================================
local function watchPlayer(player)
    if player == lp then return end
    allocate(player)
    bindConn(player.CharacterAdded:Connect(function() allocate(player) end))
end

for _, p in ipairs(players:GetPlayers()) do watchPlayer(p) end
bindConn(players.PlayerAdded:Connect(watchPlayer))
bindConn(players.PlayerRemoving:Connect(release))

bindConn(lp.CharacterRemoving:Connect(function()
    for _, e in pairs(_pool) do hideEntry(e) end
end))

-- ================================================================
-- Main render loop
-- ================================================================
bindConn(run.RenderStepped:Connect(function()
    local isRenderFrame = (_frame % 2 == 0)

    if isRenderFrame then
        for k, v in pairs(_visCache) do
            if _visCachePoolN < 32 then
                _visCachePoolN = _visCachePoolN + 1
                _visCachePool[_visCachePoolN] = v
            end
            _visCache[k] = nil
        end
    end

    local camera = ws.CurrentCamera
    if not camera then return end

    local char      = lp.Character
    local localRoot = char and char:FindFirstChild("HumanoidRootPart")

    local sTog
    local sBox, sFilled, sHealth, sHealthTxt
    local sName, sDist, sWeapon, sViewAngle, sChams
    local vpY, heightScale

    if isRenderFrame then
        sTog       = esp.toggles
        sBox       = esp.box
        sFilled    = esp.filledBox
        sHealth    = esp.healthBar
        sHealthTxt = esp.healthText
        sName      = esp.name
        sDist      = esp.distance
        sWeapon    = esp.weapon
        sViewAngle = esp.viewAngle
        sChams     = esp.chams

        local curVpY = camera.ViewportSize.Y
        local curFov = camera.FieldOfView
        if curVpY ~= _cachedVpY or curFov ~= _cachedFov then
            _cachedVpY = curVpY
            _cachedFov = curFov
            _cachedHeightScale = curVpY / (2 * mathtan(mathrad(curFov / 2)))
        end
        vpY         = _cachedVpY
        heightScale = _cachedHeightScale
    end

    for _, player in ipairs(getPlayers()) do
        if player == lp then continue end

        local e = _pool[player]
        if not e then
            allocate(player)
            e = _pool[player]
            if not e then continue end
        end

        local model    = player.Character
        local humanoid = model and model:FindFirstChildOfClass("Humanoid")
        local hrp      = model and model:FindFirstChild("HumanoidRootPart")

        local renderable = false
        local dist = 0
        if esp.enabled
        and model and humanoid and humanoid.Health > 0
        and hrp and localRoot
        and esp.isEnemy(player)
        then
            dist = (hrp.Position - localRoot.Position).Magnitude
            renderable = esp.maxDist <= 0 or dist <= esp.maxDist
        end

        if not renderable then
            hideEntry(e)
            continue
        end

        if not isRenderFrame then continue end

        local fs = esp.fontSize
        if e._fontSize ~= fs then
            e._fontSize    = fs
            e.name.Size    = fs
            e.healthText.Size = fs
            e.infoText.Size   = fs
        end

        local head   = model:FindFirstChild("Head")
        local center, onScreen = camera:WorldToViewportPoint(hrp.Position)
        if not onScreen or center.Z < 0 then
            hideEntry(e)
            continue
        end
        e._hidden = false

        local boxH  = mathmax(6 * heightScale / center.Z * 0.92, 10)
        local boxW  = mathfloor(boxH * 0.72)
        local boxX  = mathfloor(center.X - boxW / 2)
        local boxY  = mathfloor(center.Y - boxH / 2)
        local botY  = boxY + boxH + 1

        -- ---- chams ----
        if sTog.chams then
            e.cham.Adornee = model
            if sChams.visCheck then
                local vis = getVisible(player, camera, model)
                e.cham.FillColor    = vis and COLOR_VIS_FILL  or COLOR_INVIS_FILL
                e.cham.OutlineColor = vis and COLOR_VIS_OUT   or COLOR_INVIS_OUT
            else
                e.cham.FillColor    = sChams.fillColor
                e.cham.OutlineColor = sChams.outlineColor
            end
            e.cham.FillTransparency    = sChams.fillTransparency
            e.cham.OutlineTransparency = sChams.outlineTransparency
            e.cham.Enabled = true
        else
            e.cham.Enabled = false
        end

        -- ---- filled box ----
        if sTog.boxFill then
            e.filledBox.Size         = vec2(boxW - 2, boxH - 2)
            e.filledBox.Position     = vec2(boxX + 1, boxY + 1)
            e.filledBox.Color        = sFilled.color
            e.filledBox.Transparency = sFilled.transparency
            e.filledBox.Visible      = true
        else
            e.filledBox.Visible = false
        end

        -- ---- box ----
        if sTog.box then
            if sBox.type == "Corner" then
                e.boxOutline.Visible = false
                e.box.Visible        = false
                drawCorners(e.corners, boxX, boxY, boxW, boxH, sBox.color)
            else
                local cn = e.corners
                cn[1].Visible=false;cn[2].Visible=false;cn[3].Visible=false;cn[4].Visible=false
                cn[5].Visible=false;cn[6].Visible=false;cn[7].Visible=false;cn[8].Visible=false
                e.boxOutline.Size     = vec2(boxW, boxH)
                e.boxOutline.Position = vec2(boxX, boxY)
                e.boxOutline.Visible  = sBox.outline
                e.box.Size            = vec2(boxW, boxH)
                e.box.Position        = vec2(boxX, boxY)
                e.box.Color           = sBox.color
                e.box.Thickness       = sBox.thickness
                e.box.Visible         = true
            end
        else
            e.boxOutline.Visible = false
            e.box.Visible        = false
            local cn = e.corners
            cn[1].Visible=false;cn[2].Visible=false;cn[3].Visible=false;cn[4].Visible=false
            cn[5].Visible=false;cn[6].Visible=false;cn[7].Visible=false;cn[8].Visible=false
        end

        -- ---- health bar: smooth gradient mapped to the bar (green end empties first) ----
        local _ratio     = mathclamp(humanoid.Health / humanoid.MaxHealth, 0, 1)
        local _gradColor = lerpGradColor(_ratio, sHealth.colorLow, sHealth.colorHigh)
        local hg = e.healthGrad

        if sTog.healthBar then
            if sHealth.position == "Top" then
                -- horizontal bar above the box; green (right/full) depletes first
                local barY     = boxY - 6
                local barLeft  = boxX
                local fullW    = boxW
                e.healthOutline.Thickness = 4
                e.healthOutline.From    = vec2(barLeft - 1,  barY)
                e.healthOutline.To      = vec2(barLeft + fullW + 1, barY)
                e.healthOutline.Visible = sHealth.outline

                local N = mathclamp(mathfloor(fullW / 3), 8, HEALTH_SLICES)
                for i = 1, HEALTH_SLICES do
                    if i > N then hg[i].Visible = false
                    else
                        local tL = (i - 1) / N
                        local tR = i / N
                        if tL >= _ratio then
                            hg[i].Visible = false
                        else
                            local rF  = mathmin(tR, _ratio)
                            local seg = hg[i]
                            seg.Thickness = 2
                            seg.From    = vec2(barLeft + tL * fullW, barY)
                            seg.To      = vec2(barLeft + rF * fullW, barY)
                            seg.Color   = lerpGradColor((tL + rF) * 0.5, sHealth.colorLow, sHealth.colorHigh)
                            seg.Visible = true
                        end
                    end
                end
            else
                -- vertical bar left of the box; green (top/full) depletes first
                local barX    = boxX - 6
                local barBot  = boxY + boxH
                local fullH   = boxH
                e.healthOutline.Thickness = 3
                e.healthOutline.From    = vec2(barX, barBot + 1)
                e.healthOutline.To      = vec2(barX, boxY - 1)
                e.healthOutline.Visible = sHealth.outline

                local N = mathclamp(mathfloor(fullH / 3), 8, HEALTH_SLICES)
                for i = 1, HEALTH_SLICES do
                    if i > N then hg[i].Visible = false
                    else
                        local tB = (i - 1) / N   -- 0 = bottom (empty/colorLow)
                        local tT = i / N         -- 1 = top (full/colorHigh)
                        if tB >= _ratio then
                            hg[i].Visible = false
                        else
                            local tF  = mathmin(tT, _ratio)
                            local seg = hg[i]
                            seg.Thickness = 2
                            seg.From    = vec2(barX, barBot - tB * fullH)
                            seg.To      = vec2(barX, barBot - tF * fullH)
                            seg.Color   = lerpGradColor((tB + tF) * 0.5, sHealth.colorLow, sHealth.colorHigh)
                            seg.Visible = true
                        end
                    end
                end
            end
        else
            e.healthOutline.Visible = false
            for i = 1, HEALTH_SLICES do hg[i].Visible = false end
        end

        -- ---- health text ----
        if sTog.healthText then
            local pct = mathfloor(_ratio * 100 + 0.5)
            e.healthText.Text  = pct .. "%"
            if sTog.healthBar and sHealth.position == "Top" then
                e.healthText.Position = vec2(boxX - 24, boxY - 6 - 1)
            else
                e.healthText.Position = vec2(boxX - 24, boxY)
            end
            e.healthText.Color    = sTog.healthTextMatchBar and _gradColor or sHealthTxt.color
            e.healthText.Visible  = true
        else
            e.healthText.Visible = false
        end

        -- ---- name ----
        if sTog.name then
            local nameY = (sTog.healthBar and sHealth.position == "Top")
                and (boxY - 6 - fs - 2)
                or  (boxY - fs - 3)
            e.name.Text     = sName.displayName and player.DisplayName or player.Name
            e.name.Position = vec2(center.X, nameY)
            e.name.Color    = sName.color
            e.name.Font     = esp.font
            e.name.Visible  = true
        else
            e.name.Visible = false
        end

        -- ---- info text: distance + weapon ----
        local infoStr = nil
        local fd = sTog.distance and mathfloor(dist) or nil

        local toolName = nil
        if sTog.weapon then
            if e._toolName == nil or _frame - e._toolAt >= 15 then
                local tool = model:FindFirstChildOfClass("Tool")
                e._toolName = tool and tool.Name or "Fists"
                e._toolAt   = _frame
            end
            toolName = e._toolName
        end

        if fd and toolName then
            infoStr = "[" .. fd .. "m]\n" .. toolName
        elseif fd then
            infoStr = "[" .. fd .. "m]"
        elseif toolName then
            infoStr = toolName
        end

        if infoStr then
            e.infoText.Text     = infoStr
            e.infoText.Position = vec2(center.X, botY)
            e.infoText.Color    = sTog.distance and sDist.color or sWeapon.color
            e.infoText.Font     = esp.font
            e.infoText.Visible  = true
        else
            e.infoText.Visible = false
        end

        -- ---- view angle ----
        if sTog.viewAngle and head then
            local hcf      = head.CFrame
            local lookWorld= hcf.Position + hcf.LookVector * sViewAngle.length
            local lookPt   = camera:WorldToViewportPoint(lookWorld)
            e.viewAngle.From    = vec2(center.X, center.Y)
            e.viewAngle.To      = vec2(lookPt.X, lookPt.Y)
            e.viewAngle.Color   = sViewAngle.color
            e.viewAngle.Visible = true
        else
            e.viewAngle.Visible = false
        end
    end
end))

-- ================================================================
-- Unload
-- ================================================================
esp.Unload = function()
    for _, conn in ipairs(teardown.connections) do
        pcall(function() conn:Disconnect() end)
    end
    for _, h in ipairs(teardown.drawings) do
        pcall(function() h:Remove() end)
    end
    for _, h in ipairs(teardown.instances) do
        pcall(function() h:Destroy() end)
    end
    for player in pairs(_pool) do release(player) end
    teardown.connections = {}
    teardown.drawings    = {}
    teardown.instances   = {}
end

if type(getgenv().__vaultEspUnload) == "function" then
    pcall(getgenv().__vaultEspUnload)
end
getgenv().__vaultEspUnload = esp.Unload
getgenv().esp = esp

return esp

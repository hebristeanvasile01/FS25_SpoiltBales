-- Spoilt Bales Recycler (server side)
SpoiltBales = {}
SpoiltBales.TICK = 2000             -- ms between checks
SpoiltBales.SPOIL_DAYS = 7          -- game days outside after the first rain until fully spoilt
SpoiltBales.RAIN_MIN = 0.1
SpoiltBales.RANGE = 5               -- meters bale -> spreader
SpoiltBales.RATIO = 0.35            -- manure liters per bale liter (weaker than real manure)
SpoiltBales.exposure = {}           -- [bale] = game ms of mold growth (starts at first rain)
SpoiltBales.looked = {}
SpoiltBales.immune = {}
SpoiltBales.dropTicks = {}
SpoiltBales.DROP_HEIGHT = 1.5
SpoiltBales.DROP_RANGE = 1.8
SpoiltBales.PLAYER_RANGE = 4
SpoiltBales.spoilt = {}             -- [bale] = true
SpoiltBales.timer = 0

local function log(...)
    print("[SpoiltBales] " .. string.format(...))
end

local function isTargetType(ftName)
    return ftName == "STRAW" or ftName == "DRYGRASS_WINDROW" or ftName == "HAY" or ftName == "GRASS_WINDROW"
end

-- settings group of a fill type: STRAW, HAY or GRASS
local function groupOf(ftName)
    if ftName == "STRAW" then return "STRAW" end
    if ftName == "GRASS_WINDROW" then return "GRASS" end
    return "HAY"
end

SpoiltBales.enabled = true
SpoiltBales.days = 7
SpoiltBales.chance = {STRAW = 0.60, HAY = 0.35, GRASS = 0.25}

function SpoiltBales.settingsPath()
    return getUserProfileAppPath() .. "modSettings/FS25_SpoiltBales.xml"
end

function SpoiltBales:saveSettings()
    local ok, err = pcall(function()
        createFolder(getUserProfileAppPath() .. "modSettings/")
        local f = createXMLFile("sbSettings", self.settingsPath(), "spoiltBales")
        setXMLBool(f, "spoiltBales#enabled", self.enabled)
        setXMLFloat(f, "spoiltBales#days", self.days)
        setXMLFloat(f, "spoiltBales.chance#straw", self.chance.STRAW)
        setXMLFloat(f, "spoiltBales.chance#hay", self.chance.HAY)
        setXMLFloat(f, "spoiltBales.chance#grass", self.chance.GRASS)
        saveXMLFile(f)
        delete(f)
    end)
    if not ok then log("could not save settings: %s", tostring(err)) end
end

function SpoiltBales:loadSettings()
    local path = self.settingsPath()
    if not fileExists(path) then self:saveSettings() return end
    local ok, err = pcall(function()
        local f = loadXMLFile("sbSettings", path)
        self.enabled = Utils.getNoNil(getXMLBool(f, "spoiltBales#enabled"), true)
        self.days = Utils.getNoNil(getXMLFloat(f, "spoiltBales#days"), 7)
        self.chance.STRAW = Utils.getNoNil(getXMLFloat(f, "spoiltBales.chance#straw"), 0.60)
        self.chance.HAY = Utils.getNoNil(getXMLFloat(f, "spoiltBales.chance#hay"), 0.35)
        self.chance.GRASS = Utils.getNoNil(getXMLFloat(f, "spoiltBales.chance#grass"), 0.25)
        delete(f)
    end)
    if not ok then log("could not load settings: %s", tostring(err)) end
end

function SpoiltBales:settingsText()
    return string.format("Spoilt Bales: %s | %s days | chance straw %d%%, hay %d%%, grass %d%%", self.enabled and "ON" or "OFF", tostring(self.days),
        self.chance.STRAW * 100 + 0.5, self.chance.HAY * 100 + 0.5, self.chance.GRASS * 100 + 0.5)
end

function SpoiltBales:consoleSettings() return self:settingsText() end
function SpoiltBales:consoleOn() self.enabled = true; self:saveSettings(); return self:settingsText() end
function SpoiltBales:consoleOff() self.enabled = false; self:saveSettings(); return self:settingsText() end
function SpoiltBales:consoleDays(d)
    local v = tonumber(d)
    if v == nil or v <= 0 then return "Usage: sbDays 0.5-30 (game days until fully spoilt)" end
    self.days = v
    self:saveSettings()
    return self:settingsText()
end
function SpoiltBales:consoleChance(group, percent)
    group = group and string.upper(group) or ""
    local p = tonumber(percent)
    if self.chance[group] == nil or p == nil then return "Usage: sbChance STRAW|HAY|GRASS 0-100" end
    self.chance[group] = math.max(0, math.min(100, p)) / 100
    self:saveSettings()
    return self:settingsText()
end

local function isBale(o)
    if o == nil or type(o) ~= "table" then return false end
    if Bale ~= nil and o.isa ~= nil then
        local ok, r = pcall(o.isa, o, Bale)
        if ok and r then return true end
    end
    return false
end

function SpoiltBales:getBales()
    local list, seen = {}, {}
    local function add(o)
        if o ~= nil and not seen[o] and not o.isDeleted and isBale(o) then
            seen[o] = true
            list[#list + 1] = o
        end
    end
    local m = g_currentMission
    if m == nil then return list end
    if m.itemSystem ~= nil and m.itemSystem.itemsToSave ~= nil then
        for _, entry in pairs(m.itemsToSave or m.itemSystem.itemsToSave) do add(entry.item) end
    end
    if m.nodeToObject ~= nil then
        for _, o in pairs(m.nodeToObject) do add(o) end
    end
    return list
end

function SpoiltBales.fillTypeName(b)
    local idx = b.getFillType ~= nil and b:getFillType() or b.fillType
    return g_fillTypeManager:getFillTypeNameByIndex(idx)
end

function SpoiltBales.fillLevel(b)
    return (b.getFillLevel ~= nil and b:getFillLevel()) or b.fillLevel or 0
end

function SpoiltBales.wrapped(b)
    local w = b.getWrappingState ~= nil and b:getWrappingState() or b.wrappingState
    return (w or 0) > 0
end

function SpoiltBales:getSpreaders()
    local res = {}
    local vs = g_currentMission.vehicleSystem
    local vehicles = (vs ~= nil and vs.vehicles) or g_currentMission.vehicles or {}
    for _, v in pairs(vehicles) do
        if v.spec_sprayer ~= nil and v.spec_fillUnit ~= nil and v.getFillUnitSupportsFillType ~= nil then
            res[#res + 1] = v
        end
    end
    return res
end

function SpoiltBales:findManureUnit(v)
    local manure = FillType.MANURE
    if manure == nil then return nil end
    for i = 1, #v.spec_fillUnit.fillUnits do
        if v:getFillUnitSupportsFillType(i, manure) then
            return i, manure
        end
    end
    return nil
end

SpoiltBales.ROOF_DIST = 40
function SpoiltBales.roofHit(target, hitObjectId, x, y, z, distance)
    target.roofFound = true
    return false
end

-- true if something solid (roof of a storage / shed) is above the bale
function SpoiltBales:isCovered(b)
    if b.nodeId == nil then return false end
    local mask = 0
    if CollisionFlag ~= nil then
        mask = (CollisionFlag.STATIC_OBJECT or 0) + (CollisionFlag.BUILDING or 0)
    end
    if mask == 0 then return false end
    local x, y, z = getWorldTranslation(b.nodeId)
    self.roofFound = false
    raycastClosest(x, y + 1.8, z, 0, 1, 0, self.ROOF_DIST, "roofHit", SpoiltBales, mask)
    return self.roofFound == true
end


SpoiltBales.modDir = g_currentModDirectory
SpoiltBales.mats = nil

local function findByName(node, name)
    if getName(node) == name then return node end
    for i = 0, getNumOfChildren(node) - 1 do
        local r = findByName(getChildAt(node, i), name)
        if r ~= nil then return r end
    end
    return nil
end

-- loads the mod i3d that holds the moldy bale materials
function SpoiltBales:loadMaterials()
    local ok, err = pcall(function()
        local path = Utils.getFilename("i3d/spoiltBales.i3d", SpoiltBales.modDir)
        local root = g_i3DManager:loadI3DFile(path, false, false)
        if root == nil or root == 0 then error("i3d not loaded") end
        local mats = {}
        for _, kind in ipairs({"round", "square"}) do
            mats[kind] = {}
            for _, st in ipairs({"A", "B", "F"}) do
                mats[kind][st] = {}
                for _, typ in ipairs({"main", "alpha"}) do
                    local n = findByName(root, string.format("spoilt_%s_%s_%s", kind, st, typ))
                    if n == nil then error("node missing: " .. kind .. st .. typ) end
                    mats[kind][st][typ] = getMaterial(n, 0)
                end
            end
        end
        self.mats = mats
        self.matRoot = root   -- keep loaded so the materials stay valid
    end)
    if not ok then log("material load failed: %s", tostring(err)) end
end

-- progress 0..1: 0 = clean, 1 = fully spoilt. Swaps the bale material (3 stages).
function SpoiltBales:applyLook(b, progress)
    if self.mats == nil or b.nodeId == nil then return end
    progress = progress or 1
    local stage
    if progress >= 1 then stage = "F" elseif progress >= 0.66 then stage = "B" elseif progress >= 0.33 then stage = "A" end
    if stage == nil or self.looked[b] == stage then return end
    self.looked[b] = stage
    local round = b.isRoundbale
    if round == nil then
        local fn = tostring(b.xmlFilename or b.configFileName or "")
        round = string.find(string.lower(fn), "roundbale") ~= nil
    end
    local set = self.mats[round and "round" or "square"][stage]
    local count = 0
    local function walk(node)
        if node ~= b.nodeId and getHasClassId(node, ClassIds.SHAPE) then
            local n = string.lower(getName(node))
            if not string.find(n, "attacher") and not string.find(n, "trigger") then
                local typ = (string.find(n, "detail") or getParent(node) ~= b.nodeId) and "alpha" or "main"
                setMaterial(node, set[typ], 0)
                count = count + 1
            end
        end
        for i = 0, getNumOfChildren(node) - 1 do walk(getChildAt(node, i)) end
    end
    local ok, err = pcall(walk, b.nodeId)
    if not ok then log("look error: %s", tostring(err)) end
    if count == 0 then log("no shapes found on bale for the new material") end
end

function SpoiltBales:notify(text)
    if g_currentMission ~= nil and g_currentMission.showBlinkingWarning ~= nil then
        g_currentMission:showBlinkingWarning(text, 2500)
    end
end

function SpoiltBales:transfer(b, v)
    local unit, manure = self:findManureUnit(v)
    if unit == nil then return false end
    local liters = SpoiltBales.fillLevel(b) * self.RATIO
    local free = v:getFillUnitFreeCapacity(unit, manure, v:getOwnerFarmId())
    if liters <= 0 or free < liters then return false, "full" end
    v:addFillUnitFillLevel(v:getOwnerFarmId(), unit, liters, manure, ToolType.UNDEFINED, nil)
    self.spoilt[b] = nil
    self.exposure[b] = nil
    self.looked[b] = nil
    b:delete()
    log("bale recycled: +%.0f l manure", liters)
    return true, liters
end

-- nearest spoilt bale to the player that lies next to a spreader
function SpoiltBales:findPair()
    local pl = g_localPlayer
    if pl == nil or pl.rootNode == nil then return nil end
    local px, _, pz = getWorldTranslation(pl.rootNode)
    local spreaders
    local bestB, bestV, bestD
    for _, b in ipairs(self:getBales()) do
        if self.spoilt[b] and b.nodeId ~= nil then
            local bx, _, bz = getWorldTranslation(b.nodeId)
            local d = MathUtil.vector2Length(bx - px, bz - pz)
            if d <= self.PLAYER_RANGE and (bestD == nil or d < bestD) then
                spreaders = spreaders or self:getSpreaders()
                for _, v in ipairs(spreaders) do
                    local vx, _, vz = getWorldTranslation(v.rootNode)
                    if MathUtil.vector2Length(bx - vx, bz - vz) <= self.RANGE and self:findManureUnit(v) ~= nil then
                        bestB, bestV, bestD = b, v, d
                        break
                    end
                end
            end
        end
    end
    return bestB, bestV
end

-- R (ACTIVATE_OBJECT) on foot, only while the prompt is shown
function SpoiltBales:onActionLoad()
    if g_currentMission == nil or not g_currentMission:getIsServer() then return end
    local b, v = SpoiltBales:findPair()
    if b == nil then return end
    local ok, info = SpoiltBales:transfer(b, v)
    if ok then
        SpoiltBales:notify(string.format(g_i18n:getText("sb_loaded"), info))
    elseif info == "full" then
        SpoiltBales:notify(g_i18n:getText("sb_full"))
    end
end

function SpoiltBales.registerActionEvents(playerInput)
    if playerInput == nil or playerInput.player == nil or not playerInput.player.isOwner then return end
    local action = InputAction.ACTIVATE_OBJECT
    if action == nil then return end
    g_inputBinding:beginActionEventsModification(PlayerInputComponent.INPUT_CONTEXT_NAME)
    local valid, eventId = g_inputBinding:registerActionEvent(action, SpoiltBales, SpoiltBales.onActionLoad, false, true, false, true, nil, true)
    if valid and eventId ~= nil then
        SpoiltBales.eventId = eventId
        g_inputBinding:setActionEventText(eventId, g_i18n:getText("sb_loadPrompt"))
        g_inputBinding:setActionEventTextVisibility(eventId, true)
        g_inputBinding:setActionEventActive(eventId, false)
    end
    g_inputBinding:endActionEventsModification()
end

function SpoiltBales.unregisterActionEvents(playerInput)
    if playerInput == nil or playerInput.player == nil or not playerInput.player.isOwner then return end
    g_inputBinding:beginActionEventsModification(PlayerInputComponent.INPUT_CONTEXT_NAME)
    g_inputBinding:removeActionEventsByTarget(SpoiltBales)
    g_inputBinding:endActionEventsModification()
    SpoiltBales.eventId = nil
end

if PlayerInputComponent ~= nil and PlayerInputComponent.registerActionEvents ~= nil then
    PlayerInputComponent.registerActionEvents = Utils.appendedFunction(PlayerInputComponent.registerActionEvents, SpoiltBales.registerActionEvents)
    PlayerInputComponent.unregisterActionEvents = Utils.appendedFunction(PlayerInputComponent.unregisterActionEvents, SpoiltBales.unregisterActionEvents)
end

-- bale released over the spreader box (fork / telehandler): load it
function SpoiltBales.isHeld(b)
    if b.mountObject ~= nil or b.dynamicMountObject ~= nil or b.dynamicMountJointIndex ~= nil then return true end
    if b.getIsMounted ~= nil and b:getIsMounted() then return true end
    return false
end

function SpoiltBales:checkDropped(spreaders)
    for b in pairs(self.spoilt) do
        local hit = false
        if not b.isDeleted and b.nodeId ~= nil and not SpoiltBales.isHeld(b) then
            local bx, by, bz = getWorldTranslation(b.nodeId)
            for _, v in ipairs(spreaders) do
                local vx, vy, vz = getWorldTranslation(v.rootNode)
                local dh = by - vy
                if dh > self.DROP_HEIGHT and dh < 5 and MathUtil.vector2Length(bx - vx, bz - vz) <= self.DROP_RANGE
                   and self:findManureUnit(v) ~= nil then
                    hit = true
                    self.dropTicks[b] = (self.dropTicks[b] or 0) + 1
                    if self.dropTicks[b] >= 2 then
                        if self:transfer(b, v) then
                            self.dropTicks[b] = nil
                            self:notify(g_i18n:getText("sb_loadedDrop"))
                        end
                    end
                    break
                end
            end
        end
        if not hit then self.dropTicks[b] = nil end
    end
end

function SpoiltBales:update(dt)
    if g_currentMission == nil or not g_currentMission:getIsServer() then return end
    self.timer = self.timer + dt
    if self.timer < self.TICK then return end
    local step = self.timer
    self.timer = 0

    local env = g_currentMission.environment
    local rain = 0
    if env ~= nil and env.weather ~= nil and env.weather.getRainFallScale ~= nil then
        rain = env.weather:getRainFallScale() or 0
    end
    local timeScale = (g_currentMission.missionInfo ~= nil and g_currentMission.missionInfo.timeScale) or 1
    local limit = self.days * 24 * 3600 * 1000

    local spreaders
    for _, b in ipairs(self:getBales()) do
        local ok, err = pcall(function()
            local ft = SpoiltBales.fillTypeName(b)
            if not isTargetType(ft) then return end
            if self.spoilt[b] ~= true then
                if not self.enabled or self.immune[b] or SpoiltBales.wrapped(b) or self:isCovered(b) then return end
                local m = self.exposure[b]
                if m == nil then
                    -- first rain hits the bale: random roll if it gets moldy
                    if rain > self.RAIN_MIN then
                        if math.random() < (self.chance[groupOf(ft)] or 0) then
                            self.exposure[b] = 0
                        else
                            self.immune[b] = true
                        end
                    end
                    return
                end
                m = m + step * timeScale
                self.exposure[b] = m
                if m >= limit then
                    self.spoilt[b] = true
                    self:applyLook(b, 1)
                    log("bale spoilt")
                else
                    self:applyLook(b, m / limit)
                end
                return
            end
            self:applyLook(b, 1)
        end)
        if not ok then log("error: %s", tostring(err)) end
    end
    if SpoiltBales.eventId ~= nil then
        local b = self:findPair()
        g_inputBinding:setActionEventActive(SpoiltBales.eventId, b ~= nil)
    end
    if next(self.spoilt) ~= nil then self:checkDropped(self:getSpreaders()) end
    -- drop deleted bales
    for b in pairs(self.exposure) do if b.isDeleted then self.exposure[b] = nil end end
    for b in pairs(self.immune) do if b.isDeleted then self.immune[b] = nil end end
    for b in pairs(self.spoilt) do if b.isDeleted then self.spoilt[b] = nil end end
end

function SpoiltBales:consoleList()
    local all = self:getBales()
    local names = {}
    for _, b in ipairs(all) do names[#names + 1] = SpoiltBales.fillTypeName(b) end
    log("bales found: %d [%s], spreaders: %d, Bale class: %s", #all, table.concat(names, ","), #self:getSpreaders(), tostring(Bale ~= nil))
    local n = 0
    for b in pairs(self.spoilt) do if not b.isDeleted then n = n + 1 end end
    return "Spoilt bales: " .. n
end

function SpoiltBales:consoleSpoilAll()
    local n, covered = 0, 0
    for _, b in ipairs(self:getBales()) do
        local ft = SpoiltBales.fillTypeName(b)
        if isTargetType(ft) then
            if self:isCovered(b) then
                covered = covered + 1
            else
                self.spoilt[b] = true; self:applyLook(b, 1); n = n + 1
            end
        end
    end
    return string.format("Spoilt %d bales outside, %d under a roof were skipped", n, covered)
end

local PARAMS = {"colorScale","colorMat0","colorMat1","colorMat2","colorMat3","dirtThickness","dirtColor","blendDiffuse",
    "diffuseColor","windScale","baleType","snowScale","wetness","emissiveScale","lightControl","fillTypeUV","scale","uvScale","detailScale"}

-- prints shader info of the bale nearest to the player (to find a working look parameter)
function SpoiltBales:consoleShaderInfo()
    local pl = g_localPlayer
    local px, pz = 0, 0
    if pl ~= nil and pl.rootNode ~= nil then local x, _, z = getWorldTranslation(pl.rootNode); px, pz = x, z end
    local best, bd
    for _, b in ipairs(self:getBales()) do
        local x, _, z = getWorldTranslation(b.nodeId)
        local d = MathUtil.vector2Length(x - px, z - pz)
        if bd == nil or d < bd then best, bd = b, d end
    end
    if best == nil then return "no bale" end
    local function walk(node)
        local name = getName(node)
        if getHasClassId(node, ClassIds.SHAPE) then
            local has = {}
            for _, p in ipairs(PARAMS) do if getHasShaderParameter(node, p) then has[#has + 1] = p end end
            local shader = ""
            pcall(function()
                local mat = getMaterial(node, 0)
                shader = tostring(getMaterialCustomShaderFilename and getMaterialCustomShaderFilename(mat) or "?")
            end)
            log("shape %s | shader %s | params: %s", name, shader, table.concat(has, ","))
        end
        for i = 0, getNumOfChildren(node) - 1 do walk(getChildAt(node, i)) end
    end
    walk(best.nodeId)
    return "see log.txt"
end

-- ---------------------------------------------------------------------------
-- In-game settings page (ESC > Settings > Game settings)
-- ---------------------------------------------------------------------------
SpoiltBales.DAY_VALUES = {0.5, 1, 2, 3, 5, 7, 10, 14, 21, 30}

local function fillTitle(name, fallback)
    local ft = g_fillTypeManager ~= nil and g_fillTypeManager:getFillTypeByName(name) or nil
    return (ft ~= nil and ft.title) or fallback
end

-- clones a settings row of the game and fills title and tooltip
function SpoiltBales.cloneRow(frame, templateRow, title, tip)
    local row = templateRow:clone(frame.gameSettingsLayout)
    row.id = nil
    local option
    local texts = {}
    local function scan(el)
        for _, c in ipairs(el.elements or {}) do
            if option == nil and (c.setTexts ~= nil or c.setIsChecked ~= nil) then
                option = c
            elseif c ~= option then
                if c.setText ~= nil and c.setTexts == nil and c.setIsChecked == nil then
                    texts[#texts + 1] = c
                end
                scan(c)
            end
        end
    end
    scan(row)
    if option == nil then error("option element not found in template row") end
    option.id = nil
    if texts[1] ~= nil then texts[1]:setText(title) end
    if texts[2] ~= nil then texts[2]:setText(tip) end
    return row, option
end

function SpoiltBales.injectSettings(frame)
    local layout = frame.gameSettingsLayout
    local binaryRow = frame.checkTraffic.parent
    local multiRow = frame.multiDirt.parent

    local header
    for _, el in ipairs(layout.elements) do
        if el.name == "sectionHeader" then header = el break end
    end
    if header ~= nil then
        local h = header:clone(layout)
        h.id = nil
        local function setHeader(el)
            if el.setText ~= nil then el:setText(g_i18n:getText("sb_title")) return true end
            for _, c in ipairs(el.elements or {}) do if setHeader(c) then return true end end
            return false
        end
        setHeader(h)
    end

    local ui = {}
    -- enabled (checkbox)
    local _, chk = SpoiltBales.cloneRow(frame, binaryRow, g_i18n:getText("sb_enabled"), g_i18n:getText("sb_enabled_tt"))
    chk.target = SpoiltBales
    chk.onClickCallback = function(_, state)
        local on = (state == CheckedOptionElement.STATE_CHECKED)
        SpoiltBales.enabled = on
        SpoiltBales:saveSettings()
    end
    ui.enabled = chk

    -- days (multi text)
    local dayTexts = {}
    for _, d in ipairs(SpoiltBales.DAY_VALUES) do dayTexts[#dayTexts + 1] = tostring(d) end
    local _, days = SpoiltBales.cloneRow(frame, multiRow, g_i18n:getText("sb_days"), g_i18n:getText("sb_days_tt"))
    days:setTexts(dayTexts)
    days.target = SpoiltBales
    days.onClickCallback = function(_, state)
        SpoiltBales.days = SpoiltBales.DAY_VALUES[state] or SpoiltBales.days
        SpoiltBales:saveSettings()
    end
    ui.days = days

    -- chances (multi text 0..100 step 5)
    local pct = {}
    for i = 0, 20 do pct[#pct + 1] = string.format("%d%%", i * 5) end
    local groups = {
        {key = "STRAW", ft = "STRAW", fb = "Straw"},
        {key = "HAY", ft = "DRYGRASS_WINDROW", fb = "Hay"},
        {key = "GRASS", ft = "GRASS_WINDROW", fb = "Grass"},
    }
    ui.chance = {}
    for _, g in ipairs(groups) do
        local title = string.format(g_i18n:getText("sb_chance"), fillTitle(g.ft, g.fb))
        local _, opt = SpoiltBales.cloneRow(frame, multiRow, title, g_i18n:getText("sb_chance_tt"))
        opt:setTexts(pct)
        opt.target = SpoiltBales
        opt.onClickCallback = function(_, state)
            SpoiltBales.chance[g.key] = (state - 1) * 5 / 100
            SpoiltBales:saveSettings()
        end
        ui.chance[g.key] = opt
    end
    frame.sbUI = ui
    layout:invalidateLayout()
end

function SpoiltBales.refreshSettingsUI(frame)
    local ui = frame.sbUI
    if ui == nil then return end
    ui.enabled:setIsChecked(SpoiltBales.enabled, true)
    local best, bd = 1, nil
    for i, d in ipairs(SpoiltBales.DAY_VALUES) do
        local diff = math.abs(d - SpoiltBales.days)
        if bd == nil or diff < bd then best, bd = i, diff end
    end
    ui.days:setState(best)
    for key, opt in pairs(ui.chance) do
        opt:setState(math.max(1, math.min(21, math.floor((SpoiltBales.chance[key] or 0) * 100 / 5 + 0.5) + 1)))
    end
    if frame.updateAlternatingElements ~= nil then frame:updateAlternatingElements(frame.gameSettingsLayout) end
end

function SpoiltBales.onSettingsFrameOpen(frame)
    if not frame.sbTried then
        frame.sbTried = true
        local ok, err = pcall(SpoiltBales.injectSettings, frame)
        if not ok then
            log("settings page failed: %s", tostring(err))
            frame.sbUI = nil
        end
    end
    local ok, err = pcall(SpoiltBales.refreshSettingsUI, frame)
    if not ok then log("settings refresh failed: %s", tostring(err)) end
end

if InGameMenuSettingsFrame ~= nil and InGameMenuSettingsFrame.onFrameOpen ~= nil then
    InGameMenuSettingsFrame.onFrameOpen = Utils.appendedFunction(InGameMenuSettingsFrame.onFrameOpen, SpoiltBales.onSettingsFrameOpen)
end


function SpoiltBales:loadMap()
    addConsoleCommand("sbList", "List spoilt bales", "consoleList", self)
    addConsoleCommand("sbShaderInfo", "Print bale shader info to log", "consoleShaderInfo", self)
    addConsoleCommand("sbSpoilAll", "Spoil all straw/hay bales (test)", "consoleSpoilAll", self)
    self:loadSettings()
    self:loadMaterials()
    addConsoleCommand("sbSettings", "Show Spoilt Bales settings", "consoleSettings", self)
    addConsoleCommand("sbDays", "Days until fully spoilt: sbDays 1", "consoleDays", self)
    addConsoleCommand("sbOn", "Enable bale spoiling", "consoleOn", self)
    addConsoleCommand("sbOff", "Disable bale spoiling", "consoleOff", self)
    addConsoleCommand("sbChance", "Set mold chance: sbChance STRAW|HAY|GRASS 0-100", "consoleChance", self)
    log("loaded: %s", self:settingsText())
end

addModEventListener(SpoiltBales)

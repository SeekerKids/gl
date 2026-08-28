-- ============================================
--   AUTO HARVEST PROVIDER - GrowLauncher (Module)
--   Filter : readyharvest only (skip cooldown)
--   Sort   : row by row (top-left -> bottom-right)
--   Fitur  : Auto Reconnect, Toggle On/Off,
--            Provider Selector (index), ModFly auto-off
-- ============================================

local pref = require("preferences")
pref:new("auto_harvest_provider_config")
pref:load()

-- =============== CONFIG =====================
local config = {
    provider_idx = pref:get("provider_idx", 1),      -- 1=Tackle,2=Science,3=ATM,4=Custom
    custom_id    = pref:get("custom_id",    3044),   -- ID custom (dipakai jika idx=4)
    delay_fp     = pref:get("delay_fp",     250),    -- delay setelah FindPath (ms)
    delay_pnc    = pref:get("delay_pnc",    190),    -- delay setelah punch (ms)
    near_range   = 2,                                -- jarak dianggap "dekat" (tile)
    max_hits     = 1,                                -- max punch per tile
    loop_delay   = 3000,                             -- jeda antar siklus (ms)
    return_x     = 2,
    return_y     = 2,
}

-- Daftar provider (index 1-based). id 0 = custom
local PROVIDERS = {
    { id = 3044, name = "Tackle Box" },      -- 1
    { id = 928,  name = "Science Station" }, -- 2
    { id = 1008, name = "ATM Machine" },     -- 3
    { id = 0,    name = "Custom" },           -- 4
}

local running    = false
local item_id    = 3044
local item_name  = "Tackle Box"
local total_harv = 0
local farm_world = ""

-- ---------- UTIL ----------
local function Log(msg)
    LogToConsole("`6[Harvest] `0" .. tostring(msg))
end

local function getPlayer()
    local ok, p = pcall(getLocal)
    if ok and p then return p end
    return nil
end

local function safeGetTiles()
    local ok, tiles = pcall(getTiles)
    if ok and type(tiles) == "table" then return tiles end
    return nil
end

local function safeGetTile(tx, ty)
    local ok, tile = pcall(getTile, tx, ty)
    if ok then return tile end
    return nil
end

local function safeGetWorldName()
    local ok, w = pcall(GetWorldName)
    if ok and w and w ~= "" and string.upper(w) ~= "EXIT" then return w end
    return nil
end

-- Resolusi provider dari index -> set item_id & item_name
local function resolveProvider()
    local idx = config.provider_idx
    local p = PROVIDERS[idx]
    if not p then
        -- index invalid -> pakai custom
        item_id, item_name = config.custom_id, "Custom (" .. config.custom_id .. ")"
        return
    end
    if p.id == 0 then
        item_id   = config.custom_id
        item_name = "Custom (" .. config.custom_id .. ")"
    else
        item_id   = p.id
        item_name = p.name
    end
end

-- ---------- KONEKSI ----------
local function isConnected()
    if not getPlayer() then return false end
    if not safeGetWorldName() then return false end
    return true
end

-- Auto reconnect saat DC (warp balik ke world farm)
local function ensureConnected()
    if isConnected() then return true end
    Log("`4Disconnected!`0 Mencoba reconnect...")
    while running and not isConnected() do
        if farm_world ~= "" then
            pcall(function() growtopia.warpTo(farm_world) end)
        end
        local ok = pcall(function()
            return await(function() return isConnected() end, 15000)
        end)
        if not ok then Sleep(2000) end
        Sleep(math.random(1800, 2500))
    end
    if isConnected() then Log("`2Reconnected!`0 Lanjut harvest...") end
    return isConnected()
end

-- ---------- HARVEST CORE ----------
local function punch(tx, ty)
    local p = getPlayer()
    if not p then return end
    sendPacketRaw(false, {
        type  = 3,
        value = 18,
        x     = p.posX,
        y     = p.posY,
        px    = tx,
        py    = ty
    })
end

local function isNear(tx, ty)
    local p = getPlayer()
    if not p then return false end
    local dx = math.abs(p.posX / 32 - tx)
    local dy = math.abs(p.posY / 32 - ty)
    return dx <= config.near_range and dy <= config.near_range
end

local function scanTargets()
    local list  = {}
    local tiles = safeGetTiles()
    if not tiles then return list end
    for _, tile in pairs(tiles) do
        if tile.fg == item_id and tile.readyharvest == true then
            table.insert(list, { x = tile.x, y = tile.y })
        end
    end
    table.sort(list, function(a, b)
        if a.y == b.y then return a.x < b.x end
        return a.y < b.y
    end)
    return list
end

local function harvestBatch(list)
    local harvested, skipped = 0, 0
    for _, pos in ipairs(list) do
        if not running then break end
        if not ensureConnected() then break end

        local t = safeGetTile(pos.x, pos.y)
        if t and t.fg == item_id and t.readyharvest == true then
            FindPath(pos.x, pos.y)
            Sleep(config.delay_fp)
            if not isNear(pos.x, pos.y) then
                skipped = skipped + 1
            else
                local hits = 0
                while running do
                    local ct = safeGetTile(pos.x, pos.y)
                    if not ct or ct.fg ~= item_id or hits >= config.max_hits then break end
                    punch(pos.x, pos.y)
                    Sleep(config.delay_pnc)
                    hits = hits + 1
                end
                harvested  = harvested + 1
                total_harv = total_harv + 1
            end
        end
    end
    return harvested, skipped
end

local function runCycle()
    local targets = scanTargets()
    Log("Ready: " .. #targets .. " tiles (" .. item_name .. ")")

    local h1, s1 = harvestBatch(targets)
    Log("Harvested: " .. h1 .. " | Skipped: " .. s1)

    if running then
        local sisa = scanTargets()
        if #sisa > 0 then
            local h2, s2 = harvestBatch(sisa)
            Log("Retry: " .. h2 .. " | Skipped: " .. s2)
        end
    end

    if running and isConnected() then
        FindPath(config.return_x, config.return_y)
        Sleep(config.delay_fp)
    end
end

-- ---------- MODFLY ----------
local function setFly(on)
    pcall(function() EditToggle("ModFly", on) end)
    Sleep(100)
end

-- ---------- LOOP UTAMA ----------
local function mainLoop()
    math.randomseed(os.time())
    resolveProvider()
    farm_world = safeGetWorldName() or ""
    total_harv = 0

    setFly(true)  -- aktifkan fly saat mulai
    Log("`2Started`0 | Provider: " .. item_name)

    while running do
        if ensureConnected() then
            runCycle()
        end
        local waited = 0
        while running and waited < config.loop_delay do
            Sleep(200)
            waited = waited + 200
        end
    end

    setFly(false) -- matikan fly saat berhenti
    Log("`4Stopped`0 | Total panen: " .. total_harv)
end

-- ============================================
--   UI (UserInterface API GrowLauncher)
-- ============================================
local ui = UserInterface.new("Auto Harvest Provider", "Ability")

ui:addLabelApp("AUTO HARVEST PROVIDER", "Ability")
ui:addDivider()

-- Info daftar provider (label saja, agar user tahu index-nya)
ui:addLabelApp("1=Tackle Box  2=Science Station", "Ability")
ui:addLabelApp("3=ATM Machine  4=Custom", "Ability")
ui:addDivider()

-- Pilih provider via INDEX angka (1-4)
ui:addInputInt("Provider (1-4)", config.provider_idx, "no", "1=Tackle 2=Science 3=ATM 4=Custom", "Verified", "provider_idx")
-- Custom item ID (dipakai bila provider = 4)
ui:addInputInt("Custom Item ID", config.custom_id, "ID", "ID kalau pilih 4 (Custom)", "Verified", "custom_id")

ui:addDivider()

-- Setting delay
ui:addInputInt("Delay FindPath (ms)", config.delay_fp,  "ms", "delay setelah jalan", "Verified", "delay_fp")
ui:addInputInt("Delay Punch (ms)",    config.delay_pnc, "ms", "delay antar pukul",   "Verified", "delay_pnc")

ui:addDivider()
ui:addButton("Apply Config", "btn_apply")
ui:addDivider()
ui:addToggleButton("Start / Stop", false, "btn_start")

-- temp buffer nilai input
local temp = {
    provider_idx = tostring(config.provider_idx),
    custom_id    = tostring(config.custom_id),
    delay_fp     = tostring(config.delay_fp),
    delay_pnc    = tostring(config.delay_pnc),
}

function OnDraw(d)
    removeHook("ondraw")
    runCoroutine(function()
        sleep(2000)
        addCategory("Farm", "Ability")
        addIntoModule(ui:generateJSON(), "Farm")
    end)
end

function OnValue(type, name, value)
    if     name == "provider_idx" then temp.provider_idx = tostring(value)
    elseif name == "custom_id"    then temp.custom_id     = tostring(value)
    elseif name == "delay_fp"     then temp.delay_fp      = tostring(value)
    elseif name == "delay_pnc"    then temp.delay_pnc     = tostring(value)

    elseif name == "btn_apply" then
        local idx = tonumber(temp.provider_idx) or config.provider_idx
        if idx < 1 then idx = 1 end
        if idx > #PROVIDERS then idx = #PROVIDERS end
        config.provider_idx = idx
        config.custom_id    = tonumber(temp.custom_id) or config.custom_id
        config.delay_fp     = tonumber(temp.delay_fp)  or config.delay_fp
        config.delay_pnc    = tonumber(temp.delay_pnc) or config.delay_pnc

        pref:set("provider_idx", config.provider_idx)
        pref:set("custom_id",    config.custom_id)
        pref:set("delay_fp",     config.delay_fp)
        pref:set("delay_pnc",    config.delay_pnc)
        pref:save()

        resolveProvider()
        growtopia.notify("Tersimpan! Provider: " .. item_name)

    elseif name == "btn_start" then
        if value == true then
            if not getPlayer() then
                growtopia.notify("Masuk world dulu!")
                editValue("btn_start", false)
                return
            end
            if running then
                running = false
                Sleep(500)
            end
            resolveProvider()
            running = true
            sendVariant({ v1 = "OnTextOverlay", v2 = "AUTO HARVEST: " .. item_name })
            Log("Started! Provider: " .. item_name)
            runThread(mainLoop)
        else
            running = false
            Log("Dihentikan (ModFly akan mati).")
        end
    end
end

-- ============================================
--   AKTIFKAN HOOK (WAJIB — agar OnDraw terpanggil
--   dan modul muncul di UI)
-- ============================================

-- Hook variant kosong (placeholder). applyHook() di bawahnya
-- yang sebenarnya mengaktifkan 'ondraw' -> memanggil OnDraw.
local function onVariant(var, pkt)
    -- tidak perlu memproses apa-apa untuk script ini
end

addHook(onVariant, "onVariant")
applyHook()

-- =====================================================================
--  AUTO PLACE ALL WORLD + AUTO RESTOCK (Respawn & Pickup Drop)
-- =====================================================================

local pref = require("preferences")
pref:new("auto_place_allworld_config")
pref:load()

local config = {
    block_id   = pref:get("block_id",   8640),
    delay_min  = pref:get("delay_min",  120),
    delay_max  = pref:get("delay_max",  220),
    farm_world = "",
    farm_door  = "",
}

-- ID yang tidak boleh disentuh/ditimpa (Bedrock=8, White Door=6)
local IGNORE_FG = {
    [6]  = true,   -- White Door (main door)
    [8]  = true,   -- Bedrock
}

local WORLD_W = 100  -- 0..99
local WORLD_H = 60   -- 0..59

local running      = false
local reconnecting = false
local action_count = 0

-- ---------------------------------------------------------------------
-- LOG
-- ---------------------------------------------------------------------
local function Log(msg)
    LogToConsole("`2[AUTOPLACE] `0" .. tostring(msg))
end

-- ---------------------------------------------------------------------
-- SLEEP HUMANIZER
-- ---------------------------------------------------------------------
local function rSleep(base_min, base_max)
    local base = math.random(base_min, base_max)
    action_count = action_count + 1
    -- sesekali kasih jeda panjang biar pola tidak robotik
    if action_count % math.random(20, 35) == 0 then
        base = base + math.random(800, 2500)
    end
    Sleep(base)
end

local function HumanSleep(ms)
    local jitter = math.random(50, 400)
    action_count = action_count + 1
    if action_count % math.random(15, 25) == 0 then
        jitter = jitter + math.random(1000, 3000)
    end
    Sleep(ms + jitter)
end

-- jeda aksi utama, memakai delay range dari UI
local function actionDelay()
    HumanSleep(math.random(config.delay_min, config.delay_max))
end

-- ---------------------------------------------------------------------
-- SAFE GETTERS (semua dibungkus pcall)
-- ---------------------------------------------------------------------
local function getPlayer()
    local ok, p = pcall(getLocal)
    if ok and p then return p end
    return nil
end

local function getPlayerTile()
    local p = getPlayer()
    if not p then return nil, nil end
    return math.floor(p.posX / 32), math.floor(p.posY / 32)
end

local function invCount(item_id)
    local ok, inv = pcall(getInventory)
    if not ok or type(inv) ~= "table" then return 0 end
    for _, item in pairs(inv) do
        if item.id == item_id then return item.amount end
    end
    return 0
end

local function safeGetTile(tx, ty)
    local ok, tile = pcall(getTile, tx, ty)
    if ok then return tile end
    return nil
end

local function safeGetTiles()
    local ok, tiles = pcall(getTiles)
    if ok and type(tiles) == "table" then return tiles end
    return nil
end

local function safeGetObjects()
    local ok, objs = pcall(getObjectList)
    if ok and type(objs) == "table" then return objs end
    return nil
end

local function safeGetWorldName()
    local ok, w = pcall(GetWorldName)
    if ok and w and w ~= "" and string.upper(w) ~= "EXIT" then return w end
    return nil
end

-- ---------------------------------------------------------------------
-- CORE ACTIONS (place / walk / collect)
-- ---------------------------------------------------------------------
local function placeBlock(tx, ty, item_id)
    local p = getPlayer()
    if not p then return end
    sendPacketRaw(false, {
        type  = 3,
        value = item_id,
        x     = p.posX,
        y     = p.posY,
        px    = tx,
        py    = ty
    })
    actionDelay()
end

local function walkTo(tx, ty)
    FindPath(tx, ty)
    HumanSleep(math.random(400, 700))
end

-- menunggu bot benar-benar sampai / cukup dekat ke tile target
local function waitArrive(tx, ty, timeout_ms)
    local elapsed = 0
    while elapsed < timeout_ms do
        if reconnecting or not running then return false end
        local cx, cy = getPlayerTile()
        if cx then
            -- cukup dekat (radius 1 tile) sudah bisa place
            if math.abs(cx - tx) <= 1 and math.abs(cy - ty) <= 1 then
                return true
            end
        end
        Sleep(math.random(60, 120))
        elapsed = elapsed + 100
    end
    return false
end

-- ambil semua drop di sekitar bot
local function collectNearby(radius_px)
    radius_px = radius_px or 96
    local p = getPlayer()
    if not p then return end
    local objs = safeGetObjects()
    if not objs then return end
    for _, obj in pairs(objs) do
        local dx = math.abs(p.posX - obj.posX)
        local dy = math.abs(p.posY - obj.posY)
        if dx < radius_px and dy < radius_px then
            sendPacketRaw(false, {
                type  = 11,
                value = obj.id,
                x     = obj.posX + 6,
                y     = 0
            })
            Sleep(math.random(40, 100))
        end
    end
end

-- ---------------------------------------------------------------------
-- SCAN: kumpulkan tile kosong yang boleh di-place
-- ---------------------------------------------------------------------
local function getPlaceableTiles()
    local result = {}
    local tiles  = safeGetTiles()

    if tiles then
        -- kalau getTiles() mengembalikan list, filter dari situ (lebih cepat)
        for _, tile in pairs(tiles) do
            if tile.x and tile.y
               and tile.x >= 0 and tile.x < WORLD_W
               and tile.y >= 0 and tile.y < WORLD_H
               and tile.fg == 0 then
                table.insert(result, {x = tile.x, y = tile.y})
            end
        end
    else
        -- fallback: scan manual (0,0) .. (99,59)
        for y = 0, WORLD_H - 1 do
            for x = 0, WORLD_W - 1 do
                local t = safeGetTile(x, y)
                if t and t.fg == 0 and not IGNORE_FG[t.fg] then
                    table.insert(result, {x = x, y = y})
                end
            end
        end
    end

    -- urutkan kiri->kanan, atas->bawah biar rapi & path pendek
    table.sort(result, function(a, b)
        if a.y ~= b.y then return a.y < b.y end
        return a.x < b.x
    end)
    return result
end

-- ---------------------------------------------------------------------
-- AUTO RESTOCK: respawn -> cari drop block_id -> pickup
-- ---------------------------------------------------------------------
local function findNearestDrop(item_id)
    local p = getPlayer()
    if not p then return nil end
    local objs = safeGetObjects()
    if not objs then return nil end

    local best, best_dist = nil, math.huge
    for _, obj in pairs(objs) do
        if obj.id == item_id then
            local dx = p.posX - obj.posX
            local dy = p.posY - obj.posY
            local dist = dx * dx + dy * dy  -- tanpa sqrt, cukup buat banding
            if dist < best_dist then
                best_dist = dist
                best = obj
            end
        end
    end
    return best
end

local function doRestock()
    Log("Stok habis. Respawning...")

    -- 1. Respawn ke spawn point
    sendPacket(2, "action|respawn\n")
    -- tunggu bot tiba di spawn
    Sleep(math.random(2000, 3000))

    -- 2. Loop pungut drop selama stok masih 0
    local tries = 0
    while running and not reconnecting do
        if invCount(config.block_id) > 0 then
            Log("Stok terisi kembali. Lanjut Auto Place.")
            return true
        end

        -- cari drop terdekat ber-ID sama dengan block_id
        local drop = findNearestDrop(config.block_id)
        if drop then
            local dx = math.floor((drop.posX + 16) / 32)
            local dy = math.floor((drop.posY + 16) / 32)
            Log("Walking to item... (" .. dx .. "," .. dy .. ")")
            walkTo(dx, dy)
            waitArrive(dx, dy, 4000)
            collectNearby(128)
            Sleep(math.random(200, 400))
        else
            -- tidak ada drop terlihat, sapu area & tunggu
            collectNearby(160)
            Sleep(math.random(400, 700))
            tries = tries + 1
            -- kalau 20x tidak nemu apapun, hentikan biar tidak muter selamanya
            if tries >= 20 then
                Log("Tidak ada drop ditemukan. Restock dibatalkan.")
                return false
            end
        end
    end
    return false
end

-- ---------------------------------------------------------------------
-- AUTO PLACE ALL WORLD (loop utama placing)
-- ---------------------------------------------------------------------
local function doPlaceAllWorld()
    Log("START AUTO PLACE ALL WORLD")

    local tiles = getPlaceableTiles()
    if #tiles == 0 then
        Log("Tidak ada tile kosong. Menunggu...")
        return
    end
    Log("Ditemukan " .. #tiles .. " tile kosong.")

    for _, t in ipairs(tiles) do
        if not running or reconnecting then return end

        -- cek stok sebelum place, kalau habis -> restock
        if invCount(config.block_id) == 0 then
            local ok = doRestock()
            if not ok then return end
            while reconnecting and running do Sleep(500) end
            if not running then return end
        end

        -- pastikan tile masih kosong (bisa saja sudah keburu keisi)
        local tile = safeGetTile(t.x, t.y)
        if tile and tile.fg == 0 and not IGNORE_FG[tile.fg] then
            Log("Placing at " .. t.x .. "," .. t.y)
            walkTo(t.x, t.y)
            if waitArrive(t.x, t.y, 3000) then
                placeBlock(t.x, t.y, config.block_id)
            end
        end

        rSleep(80, 160)
    end
end

-- ---------------------------------------------------------------------
-- RECONNECT MONITOR (auto login balik kalau DC)
-- ---------------------------------------------------------------------
local function reconnectMonitor()
    while running do
        Sleep(3000)
        local p = getPlayer()
        local w = GetWorldName()
        if not p or not w or w == "" or string.upper(w) == "EXIT" then
            reconnecting = true
            Log("Disconnect terdeteksi. Reconnecting...")
            local back_target = config.farm_world
            if config.farm_door and config.farm_door ~= "" then
                back_target = config.farm_world .. "|" .. config.farm_door
            end
            while running do
                Sleep(math.random(1800, 2500))
                growtopia.warpTo(back_target)
                local ok = await(function()
                    return GetWorldName() == string.upper(config.farm_world)
                end, 15000)
                if ok then
                    Log("Reconnected ke " .. config.farm_world)
                    Sleep(math.random(1800, 2500))
                    break
                end
            end
            reconnecting = false
        end
    end
end

-- blok dialog popup mengganggu saat running
local function onVariant(var, pkt)
    if running and var and var.v1 == "OnDialogRequest" then
        return true
    end
end

-- ---------------------------------------------------------------------
-- MAIN LOOP
-- ---------------------------------------------------------------------
local function mainLoop()
    math.randomseed(os.time())

    config.farm_world = safeGetWorldName() or config.farm_world
    reconnecting      = false
    action_count      = 0

    Log("AUTO PLACE MULAI!")
    runThread(reconnectMonitor)

    while running do
        while reconnecting and running do Sleep(500) end
        if not running then break end

        -- kalau stok kosong dari awal, restock dulu
        if invCount(config.block_id) == 0 then
            local ok = doRestock()
            if not ok then
                -- tidak bisa restock, tahan sebentar lalu ulang
                Sleep(1500)
            end
            while reconnecting and running do Sleep(500) end
        else
            doPlaceAllWorld()
        end

        rSleep(300, 600)
    end

    Log("Auto Place dihentikan.")
end

-- =====================================================================
--  USER INTERFACE
-- =====================================================================
local ui = UserInterface.new("Auto Place All World", "Ability")

ui:addLabelApp("AUTO PLACE ALL WORLD + RESTOCK", "Ability")
ui:addDivider()

local dialog_main = ui:addDialog("Main Config", "Setting Auto Place", {})
ui:addChildInputInt(dialog_main.menu, "Block ID",  config.block_id,  "ID",  "ID block yang di-place", "Verified", "block_id")
ui:addChildInputInt(dialog_main.menu, "Delay Min", config.delay_min, "ms",  "delay minimum (def:120)", "Verified", "delay_min")
ui:addChildInputInt(dialog_main.menu, "Delay Max", config.delay_max, "ms",  "delay maksimum (def:220)", "Verified", "delay_max")

ui:addDivider()
ui:addButton("Apply Config", "btn_apply")
ui:addDivider()
ui:addToggleButton("Start / Stop", false, "btn_start")

-- buffer sementara input UI
local temp = {
    block_id  = tostring(config.block_id),
    delay_min = tostring(config.delay_min),
    delay_max = tostring(config.delay_max),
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
    if     name == "block_id"  then temp.block_id  = tostring(value)
    elseif name == "delay_min" then temp.delay_min = tostring(value)
    elseif name == "delay_max" then temp.delay_max = tostring(value)

    elseif name == "btn_apply" then
        config.block_id  = tonumber(temp.block_id)  or config.block_id
        config.delay_min = tonumber(temp.delay_min) or config.delay_min
        config.delay_max = tonumber(temp.delay_max) or config.delay_max

        -- validasi range delay
        if config.delay_max < config.delay_min then
            config.delay_max = config.delay_min
        end

        pref:set("block_id",  config.block_id)
        pref:set("delay_min", config.delay_min)
        pref:set("delay_max", config.delay_max)
        pref:save()

        growtopia.notify("Config tersimpan!")

    elseif name == "btn_start" then
        if value == true then
            if config.block_id == 0 then
                growtopia.notify("Isi Block ID dulu!")
                editValue("btn_start", false)
                return
            end
            if running then
                running = false
                Sleep(500)
            end
            running      = true
            reconnecting = false
            action_count = 0
            sendVariant({v1 = "OnTextOverlay", v2 = "AUTO PLACE ALL WORLD"})
            Log("Auto Place — Started!")
            runThread(mainLoop)
        else
            running = false
            Log("Perintah stop diterima.")
        end
    end
end

addHook(onVariant, "onVariant")
applyHook()

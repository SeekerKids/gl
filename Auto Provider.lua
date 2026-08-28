-- ============================================
--   AUTO HARVEST PROVIDER - GrowLauncher (Module)
--   Filter : readyharvest only (skip cooldown)
--   Sort   : row by row (top-left -> bottom-right)
--   Fitur  : Auto Reconnect, Toggle On/Off,
--            Provider Selector, ModFly auto-off
-- ============================================

-- =============== CONFIG =====================
local CONFIG = {
    DELAY_FP     = 250,    -- Delay setelah FindPath (ms)
    DELAY_PNC    = 190,    -- Delay setelah punch (ms)
    MAX_HITS     = 1,      -- Max punch per tile
    NEAR_RANGE   = 2,      -- Jarak dianggap "dekat" (tile)
    LOOP_DELAY   = 3000,   -- Jeda antar siklus harvest (ms)
    RECON_DELAY  = 5000,   -- Jeda cek reconnect (ms)
    RETURN_TILE  = { x = 2, y = 2 }, -- Titik pulang
}

-- Daftar provider yang tersedia
local PROVIDERS = {
    { id = 3044, name = "Tackle Box" },
    { id = 928,  name = "Science Station" },
    { id = 1008, name = "ATM Machine" },
    { id = 0,    name = "Custom (isi manual)" },
}

-- State global
local STATE = {
    running    = false,
    itemId     = 3044,
    itemName   = "Tackle Box",
    customId   = "3044",
    totalHarv  = 0,
}
-- ============================================

-- ---------- UTIL / LOG ----------
local function log(msg)
    LogToConsole("`6[AutoHarvest]`` " .. msg)
end

-- ---------- KONEKSI ----------
-- Cek apakah bot terhubung / online di dunia
local function isConnected()
    local ok, res = pcall(function()
        return IsInGame() and GetLocal() ~= nil
    end)
    return ok and res == true
end

-- Auto reconnect saat DC
local function ensureConnected()
    if isConnected() then return true end
    log("`4Disconnected!`` Mencoba reconnect...")
    while not isConnected() do
        pcall(function() Reconnect() end) -- fungsi native reconnect
        Sleep(CONFIG.RECON_DELAY)
        if not STATE.running then return false end -- stop bila toggle dimatikan
    end
    log("`2Reconnected!`` Melanjutkan harvest...")
    return true
end

-- ---------- HARVEST CORE ----------
-- Punch satu tile
local function punch(x, y)
    SendPacketRaw(false, {
        x     = GetLocal().posX,
        y     = GetLocal().posY,
        px    = x,
        py    = y,
        type  = 3,
        value = 18
    })
end

-- Cek apakah karakter sudah dekat tile target
local function isNear(tx, ty)
    local dx = math.abs(GetLocal().posX / 32 - tx)
    local dy = math.abs(GetLocal().posY / 32 - ty)
    return dx <= CONFIG.NEAR_RANGE and dy <= CONFIG.NEAR_RANGE
end

-- Scan semua tile yang siap panen, urutkan row-by-row
local function scanTargets()
    local list = {}
    for _, tile in pairs(GetTiles()) do
        if tile.fg == STATE.itemId and tile.readyharvest == true then
            table.insert(list, { x = tile.x, y = tile.y })
        end
    end
    table.sort(list, function(a, b)
        if a.y == b.y then return a.x < b.x end
        return a.y < b.y
    end)
    return list
end

-- Harvest satu batch tile
local function harvestBatch(list)
    local harvested, skipped = 0, 0
    for _, pos in ipairs(list) do
        if not STATE.running then break end          -- hormati toggle
        if not ensureConnected() then break end       -- pastikan online

        local t = GetTile(pos.x, pos.y)
        if t and t.fg == STATE.itemId and t.readyharvest == true then
            FindPath(pos.x, pos.y)
            Sleep(CONFIG.DELAY_FP)
            if not isNear(pos.x, pos.y) then
                skipped = skipped + 1
            else
                local hits = 0
                while GetTile(pos.x, pos.y).fg == STATE.itemId and hits < CONFIG.MAX_HITS do
                    punch(pos.x, pos.y)
                    Sleep(CONFIG.DELAY_PNC)
                    hits = hits + 1
                end
                harvested = harvested + 1
                STATE.totalHarv = STATE.totalHarv + 1
            end
        end
    end
    return harvested, skipped
end

-- Satu siklus penuh: scan -> harvest -> retry -> pulang
local function runCycle()
    local targets = scanTargets()
    log("Ready to harvest: " .. #targets .. " tiles (" .. STATE.itemName .. ")")

    local h1, s1 = harvestBatch(targets)
    log("Harvested: " .. h1 .. " | Skipped: " .. s1)

    -- Scan ulang sisa yang ketinggalan
    if STATE.running then
        local sisa = scanTargets()
        if #sisa > 0 then
            local h2, s2 = harvestBatch(sisa)
            log("Retry: " .. h2 .. " | Skipped: " .. s2)
        end
    end

    -- Kembali ke titik awal
    if STATE.running and isConnected() then
        FindPath(CONFIG.RETURN_TILE.x, CONFIG.RETURN_TILE.y)
        Sleep(CONFIG.DELAY_FP)
    end
end

-- ---------- MODFLY HELPER ----------
local function setFly(on)
    pcall(function() EditToggle("ModFly", on) end)
    Sleep(100)
end

-- ---------- LOOP UTAMA ----------
local function mainLoop()
    setFly(true)                       -- aktifkan fly saat mulai
    log("`2Started`` | Provider: " .. STATE.itemName)

    while STATE.running do
        if ensureConnected() then
            runCycle()
        end
        -- jeda antar siklus, tetap responsif terhadap toggle off
        local waited = 0
        while STATE.running and waited < CONFIG.LOOP_DELAY do
            Sleep(200)
            waited = waited + 200
        end
    end

    setFly(false)                      -- matikan fly saat berhenti
    log("`4Stopped`` | Total panen: " .. STATE.totalHarv)
end

-- ---------- TOGGLE / CONTROL ----------
function StartHarvest()
    if STATE.running then
        log("Sudah berjalan.")
        return
    end
    STATE.running = true
    -- jalankan di thread terpisah agar UI tidak nge-freeze
    if RunThread then
        RunThread(mainLoop)
    else
        mainLoop()
    end
end

function StopHarvest()
    if not STATE.running then
        log("Belum berjalan.")
        setFly(false) -- pastikan fly mati
        return
    end
    STATE.running = false
    log("Menghentikan... (menyelesaikan aksi terakhir)")
end

-- ---------- PROVIDER SELECTOR (UI) ----------
-- Callback saat provider dipilih dari dropdown
function OnProviderChanged(index)
    local p = PROVIDERS[index + 1] -- dropdown biasanya 0-based
    if not p then return end
    if p.id == 0 then
        STATE.itemId   = tonumber(STATE.customId) or 3044
        STATE.itemName = "Custom (" .. STATE.itemId .. ")"
    else
        STATE.itemId   = p.id
        STATE.itemName = p.name
    end
    log("Provider dipilih: " .. STATE.itemName .. " [ID " .. STATE.itemId .. "]")
end

-- Callback saat custom ID diketik
function OnCustomIdChanged(val)
    STATE.customId = val
end

-- ---------- BUILD UI ----------
-- Susun daftar nama provider untuk dropdown
local providerNames = {}
for _, p in ipairs(PROVIDERS) do
    table.insert(providerNames, p.name)
end

-- API UI GrowLauncher (nama fungsi bisa berbeda per versi launcher)
AddDropdown("Provider", providerNames, "OnProviderChanged")
AddTextInput("Custom Item ID", STATE.customId, "OnCustomIdChanged")
AddButton("Start Harvest", "StartHarvest")
AddButton("Stop Harvest", "StopHarvest")

log("Module siap. Pilih provider lalu tekan Start.")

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

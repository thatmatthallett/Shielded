-- Shielded: Weakened Soul tracker for priests.
--
-- Stage 1 is a probe only. Forever (a Midnight-based client) can hand addons
-- "secret values" in restricted content, so before building any UI we record
-- which aura fields are readable, in and out of combat, for each group unit.
-- Every read is pcall-wrapped and checked with isSecret before any compare,
-- math, tostring or boolean test.

local ADDON = ...

local WEAKENED_SOUL_ID = 6788
local LOG_CAP = 600
local UNIT_THROTTLE = 2 -- seconds between repeat logs of an unidentified aura per unit

-- Units we watch. Raid support later means adding raid1..raid40 here and in
-- the display; nothing else should assume party-only.
local GROUP_UNITS = { "player", "party1", "party2", "party3", "party4" }
local IS_GROUP_UNIT = {}
for _, u in ipairs(GROUP_UNITS) do IS_GROUP_UNIT[u] = true end

local function isSecret(v)
    return issecretvalue ~= nil and issecretvalue(v)
end

-- Safe stringify: never tostring a secret.
local function s(v)
    if isSecret(v) then return "SECRET" end
    if v == nil then return "nil" end
    return tostring(v)
end

local function spellName(id)
    if C_Spell and C_Spell.GetSpellName then
        local ok, n = pcall(C_Spell.GetSpellName, id)
        if ok and not isSecret(n) then return n end
    end
    if GetSpellInfo then
        local ok, n = pcall(GetSpellInfo, id)
        if ok and not isSecret(n) then return n end
    end
end

local WS_NAME   -- filled on login (localized)
local PWS_NAME  -- "Power Word: Shield", localized via rank 1 (17)

---------------------------------------------------------------------------
-- Log (saved to ShieldedProbeLog so it can be read from WTF after /reload)
---------------------------------------------------------------------------

local liveLogging = false

local function context()
    local inCombat = InCombatLockdown and InCombatLockdown() and "C" or "-"
    local inst = "?"
    if IsInInstance then
        local ok, inInst, kind = pcall(IsInInstance)
        if ok then inst = (not isSecret(inInst) and inInst) and s(kind) or "world" end
    end
    return string.format("%s %s %s", date("%H:%M:%S"), inCombat, inst)
end

local function log(msg, quiet)
    ShieldedProbeLog = ShieldedProbeLog or {}
    local line = context() .. " | " .. msg
    table.insert(ShieldedProbeLog, line)
    while #ShieldedProbeLog > LOG_CAP do table.remove(ShieldedProbeLog, 1) end
    if not quiet then print("|cff66ccffShielded|r " .. msg) end
end

---------------------------------------------------------------------------
-- Aura reading
---------------------------------------------------------------------------

-- Returns a list of harmful aura tables for unit. Each entry is the raw
-- AuraData table (modern) or a table built from UnitDebuff (older clients).
local function harmfulAuras(unit)
    local out = {}
    if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
        for i = 1, 40 do
            local ok, a = pcall(C_UnitAuras.GetAuraDataByIndex, unit, i, "HARMFUL")
            if not ok then
                log(unit .. " GetAuraDataByIndex error: " .. s(a))
                break
            end
            if a == nil then break end
            out[#out + 1] = a
        end
    elseif UnitDebuff then
        for i = 1, 40 do
            local ok, name, _, count, _, duration, expirationTime, source, _, _, spellId = pcall(UnitDebuff, unit, i)
            if not ok or name == nil then break end
            out[#out + 1] = {
                name = name, applications = count, duration = duration,
                expirationTime = expirationTime, sourceUnit = source, spellId = spellId,
            }
        end
    end
    return out
end

-- "yes", "no" or "unknown" (when the fields that would tell us are secret).
local function isWeakenedSoul(a)
    local id = a.spellId
    if id ~= nil and not isSecret(id) then
        return id == WEAKENED_SOUL_ID and "yes" or "no"
    end
    local n = a.name
    if n ~= nil and not isSecret(n) and WS_NAME then
        return n == WS_NAME and "yes" or "no"
    end
    return "unknown"
end

local function describeAura(a)
    return string.format(
        "name=%s id=%s dur=%s exp=%s src=%s mine=%s inst=%s",
        s(a.name), s(a.spellId), s(a.duration), s(a.expirationTime),
        s(a.sourceUnit), s(a.isFromPlayerOrPlayerPet), s(a.auraInstanceID))
end

-- Hidden cooldown widget, used to test whether secret timers can still be
-- handed to a widget (the Sightline pattern for secret threat values).
local testCD
local function widgetTests(unit, a)
    if not testCD then
        local f = CreateFrame("Frame", nil, UIParent)
        f:SetSize(1, 1); f:Hide()
        testCD = CreateFrame("Cooldown", nil, f, "CooldownFrameTemplate")
    end
    local parts = {}

    local ok, err = pcall(function() return a.expirationTime - GetTime() end)
    parts[#parts + 1] = "math=" .. (ok and "ok" or "ERR")

    ok, err = pcall(function() testCD:SetCooldown(a.expirationTime - a.duration, a.duration) end)
    parts[#parts + 1] = "SetCooldown=" .. (ok and "ok" or "ERR")

    if C_UnitAuras and C_UnitAuras.GetAuraDuration and a.auraInstanceID ~= nil then
        local ok2, durObj = pcall(C_UnitAuras.GetAuraDuration, unit, a.auraInstanceID)
        parts[#parts + 1] = "GetAuraDuration=" .. (ok2 and type(durObj) or "ERR")
        if ok2 and durObj and testCD.SetCooldownFromDurationObject then
            local ok3 = pcall(testCD.SetCooldownFromDurationObject, testCD, durObj)
            parts[#parts + 1] = "SetCDFromDurObj=" .. (ok3 and "ok" or "ERR")
        end
    else
        parts[#parts + 1] = "GetAuraDuration=n/a"
    end
    return table.concat(parts, " ")
end

---------------------------------------------------------------------------
-- Snapshot probe (/shd probe)
---------------------------------------------------------------------------

local function unitLabel(unit)
    local ok, n = pcall(UnitName, unit)
    return unit .. "(" .. ((ok and n ~= nil) and s(n) or "?") .. ")"
end

local function probeUnit(unit, verbose)
    if not UnitExists(unit) then return end
    local auras = harmfulAuras(unit)
    local found = false
    for _, a in ipairs(auras) do
        local ws = isWeakenedSoul(a)
        if ws ~= "no" or verbose then
            found = true
            log(string.format("%s WS=%s %s | %s", unitLabel(unit), ws, describeAura(a), widgetTests(unit, a)))
        end
    end
    if not found then
        log(string.format("%s no WS (%d harmful auras)", unitLabel(unit), #auras))
    end
end

local function probeAll(verbose)
    log(string.format("probe start: WS_NAME=%s client=%s", s(WS_NAME), s((select(4, GetBuildInfo())))))
    for _, u in ipairs(GROUP_UNITS) do probeUnit(u, verbose) end
    log("probe end")
end

---------------------------------------------------------------------------
-- Live logging (/shd live)
---------------------------------------------------------------------------

local lastUnknown = {}

local function onUnitAura(unit)
    if not liveLogging or not IS_GROUP_UNIT[unit] or not UnitExists(unit) then return end
    for _, a in ipairs(harmfulAuras(unit)) do
        local ws = isWeakenedSoul(a)
        if ws == "yes" then
            -- Dedupe by instance ID only when it's a plain value (secrets can't be keys).
            local id = a.auraInstanceID
            local key = (id ~= nil and not isSecret(id)) and (unit .. ":" .. id) or nil
            if not key or not lastUnknown[key] then
                if key then lastUnknown[key] = true end
                log(string.format("LIVE %s WS=yes %s | %s", unitLabel(unit), describeAura(a), widgetTests(unit, a)))
            end
        elseif ws == "unknown" then
            local now = GetTime()
            if not lastUnknown[unit] or now - lastUnknown[unit] > UNIT_THROTTLE then
                lastUnknown[unit] = now
                log(string.format("LIVE %s WS=unknown %s | %s", unitLabel(unit), describeAura(a), widgetTests(unit, a)))
            end
        end
    end
end

local function onSpellcast(unit, _, spellID)
    if not liveLogging or unit ~= "player" then return end
    if isSecret(spellID) then
        log("CAST player spellID=SECRET")
        return
    end
    local n = spellName(spellID)
    if n and n == PWS_NAME then
        log(string.format("CAST player %s (%s)", n, s(spellID)))
    end
end

local cleuOK = false
local function onCombatLog()
    if not liveLogging then return end
    local ok, _, sub, _, _, srcName, _, _, _, dstName, _, _, spellId, spellNm = pcall(CombatLogGetCurrentEventInfo)
    if not ok then log("CLEU read error"); return end
    if isSecret(sub) then log("CLEU subevent=SECRET"); return end
    if sub ~= "SPELL_AURA_APPLIED" and sub ~= "SPELL_AURA_REMOVED" then return end
    if isSecret(spellNm) or isSecret(spellId) then
        log("CLEU " .. s(sub) .. " spell=SECRET")
    elseif spellNm == WS_NAME or spellNm == PWS_NAME then
        log(string.format("CLEU %s %s %s -> %s", sub, spellNm, s(srcName), s(dstName)))
    end
end

---------------------------------------------------------------------------
-- Events and slash commands
---------------------------------------------------------------------------

local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_LOGIN")
f:RegisterEvent("UNIT_AURA")
f:RegisterEvent("UNIT_SPELLCAST_SUCCEEDED")
f:RegisterEvent("PLAYER_REGEN_DISABLED")
f:RegisterEvent("PLAYER_REGEN_ENABLED")

f:SetScript("OnEvent", function(_, event, ...)
    if event == "PLAYER_LOGIN" then
        ShieldedDB = ShieldedDB or {}
        ShieldedProbeLog = ShieldedProbeLog or {}
        WS_NAME = spellName(WEAKENED_SOUL_ID)
        PWS_NAME = spellName(17)
        -- The combat log is Blizzard-UI-only on Midnight-based clients (Forever):
        -- registering for it shows the "blocked from an action" popup, and pcall
        -- can't catch that. Only register on clients without secret values.
        local cleu = "skipped (secret client)"
        if issecretvalue == nil then
            local ok, err = pcall(f.RegisterEvent, f, "COMBAT_LOG_EVENT_UNFILTERED")
            cleuOK = ok
            cleu = ok and "ok" or ("ERR " .. s(err))
        end
        local apis = string.format(
            "APIs: GetAuraDataByIndex=%s GetAuraDuration=%s UnitDebuff=%s CLEU=%s issecretvalue=%s",
            s(C_UnitAuras and C_UnitAuras.GetAuraDataByIndex ~= nil),
            s(C_UnitAuras and C_UnitAuras.GetAuraDuration ~= nil),
            s(UnitDebuff ~= nil),
            cleu,
            s(issecretvalue ~= nil))
        log("loaded. WS=" .. s(WS_NAME) .. " PWS=" .. s(PWS_NAME) .. ". " .. apis, true)
        print("|cff66ccffShielded|r probe build loaded. /shd help")
    elseif event == "UNIT_AURA" then
        onUnitAura((...))
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        onSpellcast(...)
    elseif event == "COMBAT_LOG_EVENT_UNFILTERED" then
        onCombatLog()
    elseif event == "PLAYER_REGEN_DISABLED" then
        if liveLogging then log("--- entered combat", true); probeAll(false) end
    elseif event == "PLAYER_REGEN_ENABLED" then
        if liveLogging then log("--- left combat", true) end
    end
end)

SLASH_SHIELDED1 = "/shielded"
SLASH_SHIELDED2 = "/shd"
SlashCmdList.SHIELDED = function(msg)
    local cmd = (msg or ""):lower():match("^%s*(%S*)")
    if cmd == "probe" then
        probeAll(false)
    elseif cmd == "all" then
        probeAll(true)
    elseif cmd == "live" then
        liveLogging = not liveLogging
        lastUnknown = {}
        print("|cff66ccffShielded|r live logging " .. (liveLogging and "ON" or "OFF"))
        log("live logging " .. (liveLogging and "on" or "off"), true)
    elseif cmd == "clear" then
        ShieldedProbeLog = {}
        print("|cff66ccffShielded|r log cleared")
    else
        print("|cff66ccffShielded|r probe commands:")
        print("  /shd probe  - snapshot Weakened Soul on you + party")
        print("  /shd all    - snapshot every debuff (verbose)")
        print("  /shd live   - toggle live logging (auras, PW:S casts, combat log)")
        print("  /shd clear  - clear the saved log")
        print("  Log saves to SavedVariables on /reload or logout. Entries: " .. #(ShieldedProbeLog or {}))
    end
end

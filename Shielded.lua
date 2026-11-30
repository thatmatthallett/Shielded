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

-- Logs msg only the first time key is seen. Reset on entering and leaving
-- combat, so each fight gets one line per kind of error instead of a flood.
local onceSeen = {}
local function logOnce(key, msg)
    if onceSeen[key] then return end
    onceSeen[key] = true
    log(msg)
end

---------------------------------------------------------------------------
-- Aura reading
---------------------------------------------------------------------------

-- Error text from the game can span lines ("...\nLua Taint: Shielded").
local function oneLine(err)
    return (s(err):gsub("%s*\n%s*", " / "))
end

-- Returns a list of harmful aura tables for unit, or nil plus the error text
-- if the read failed (on Forever it throws in combat). Each entry is the raw
-- AuraData table (modern) or a table built from UnitDebuff (older clients).
local function harmfulAuras(unit)
    local out = {}
    if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
        for i = 1, 40 do
            local ok, a = pcall(C_UnitAuras.GetAuraDataByIndex, unit, i, "HARMFUL")
            if not ok then return nil, oneLine(a) end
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
    -- isSecret first: comparing a secret (even to nil) is not allowed.
    local id = a.spellId
    if not isSecret(id) and id ~= nil then
        return id == WEAKENED_SOUL_ID and "yes" or "no"
    end
    local n = a.name
    if not isSecret(n) and n ~= nil and WS_NAME then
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

-- Aura tables from the UNIT_AURA payload may refuse field access outright.
local function safeDescribe(a)
    local ok, d = pcall(describeAura, a)
    return ok and d or ("describe ERROR: " .. oneLine(d))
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

    local okId, instId = pcall(function() return a.auraInstanceID end)
    if not okId then instId = nil end
    if C_UnitAuras and C_UnitAuras.GetAuraDuration and (isSecret(instId) or instId ~= nil) then
        local ok2, durObj = pcall(C_UnitAuras.GetAuraDuration, unit, instId)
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
    local auras, err = harmfulAuras(unit)
    if not auras then
        log(string.format("%s aura read ERROR: %s", unitLabel(unit), err))
        return
    end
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

local function throttled(key)
    local now = GetTime()
    if lastUnknown[key] and now - lastUnknown[key] <= UNIT_THROTTLE then return true end
    lastUnknown[key] = now
    return false
end

-- Logs one aura if it is (or might be) Weakened Soul. src says which read
-- route produced it: "idx" (GetAuraDataByIndex), "payload" (UNIT_AURA
-- addedAuras) or "byid" (GetAuraDataByAuraInstanceID).
local function reportAura(src, unit, a)
    if isSecret(a) then
        logOnce(src .. ":tbl:" .. unit, string.format("LIVE[%s] %s aura table is SECRET", src, unitLabel(unit)))
        return
    end
    local ok, ws = pcall(isWeakenedSoul, a)
    if not ok then
        logOnce(src .. ":field:" .. unit, string.format("LIVE[%s] %s field read ERROR: %s", src, unitLabel(unit), oneLine(ws)))
        return
    end
    if ws == "no" then return end
    local line = string.format("LIVE[%s] %s WS=%s %s | %s", src, unitLabel(unit), ws, safeDescribe(a), widgetTests(unit, a))
    if ws == "yes" then
        -- Dedupe by instance ID only when it's a plain value (secrets can't be keys).
        local okId, id = pcall(function() return a.auraInstanceID end)
        local key = (okId and not isSecret(id) and id ~= nil) and (src .. ":" .. unit .. ":" .. id) or nil
        if key then
            if lastUnknown[key] then return end
            lastUnknown[key] = true
        elseif throttled(src .. ":ws:" .. unit) then
            return
        end
        log(line)
    elseif not throttled(src .. ":unk:" .. unit) then
        log(line)
    end
end

local function tryById(unit, id)
    if not (C_UnitAuras and C_UnitAuras.GetAuraDataByAuraInstanceID) then return end
    local ok, a = pcall(C_UnitAuras.GetAuraDataByAuraInstanceID, unit, id)
    if not ok then
        logOnce("byid:err:" .. unit, string.format("LIVE[byid] %s ERROR: %s", unitLabel(unit), oneLine(a)))
        return
    end
    if isSecret(a) or a ~= nil then reportAura("byid", unit, a) end
end

-- Tests the UNIT_AURA payload (updateInfo). It may carry aura data, or at
-- least instance IDs, even when the index scan is refused in combat.
local function probePayload(unit, info)
    if isSecret(info) then
        logOnce("payload:secret:" .. unit, string.format("LIVE[payload] %s updateInfo is SECRET", unitLabel(unit)))
        return
    end
    if info == nil then return end
    local ok, err = pcall(function()
        local added, updated = info.addedAuras, info.updatedAuraInstanceIDs
        logOnce("payload:seen:" .. unit, string.format(
            "LIVE[payload] %s first update this phase: full=%s added=%s updated=%s removed=%s",
            unitLabel(unit), s(info.isFullUpdate),
            added and s(#added) or "nil", updated and s(#updated) or "nil",
            info.removedAuraInstanceIDs and s(#info.removedAuraInstanceIDs) or "nil"))
        if added then
            for _, a in ipairs(added) do
                reportAura("payload", unit, a)
                local okId, id = pcall(function() return a.auraInstanceID end)
                if okId then tryById(unit, id) end
            end
        end
        if updated then
            for _, id in ipairs(updated) do tryById(unit, id) end
        end
    end)
    if not ok then
        logOnce("payload:err:" .. unit, string.format("LIVE[payload] %s ERROR: %s", unitLabel(unit), oneLine(err)))
    end
end

local function onUnitAura(unit, info)
    if not liveLogging or not IS_GROUP_UNIT[unit] or not UnitExists(unit) then return end
    local auras, err = harmfulAuras(unit)
    if auras then
        for _, a in ipairs(auras) do reportAura("idx", unit, a) end
    else
        logOnce("idx:err:" .. unit, string.format("LIVE[idx] %s ERROR: %s", unitLabel(unit), err))
    end
    probePayload(unit, info)
end

-- Which group unit is your current target, if any. UnitIsUnit can return
-- nil or a secret, so coerce and check.
local function targetGroupUnit()
    if not UnitExists("target") then return "no target" end
    for _, u in ipairs(GROUP_UNITS) do
        if UnitExists(u) then
            local ok, r = pcall(UnitIsUnit, "target", u)
            if not ok then return "ERR " .. oneLine(r) end
            if isSecret(r) then return "SECRET" end
            if r then return u end
        end
    end
    return "not in group"
end

-- Matches a plain name (from UNIT_SPELLCAST_SENT) to a group unit.
local function groupUnitByName(name)
    if isSecret(name) then return "SECRET" end
    if name == nil or name == "" then return "none" end
    local short = name:match("^[^-]+") or name
    for _, u in ipairs(GROUP_UNITS) do
        local ok, n = pcall(UnitName, u)
        if ok and not isSecret(n) and n ~= nil and (n == name or n == short) then return u end
    end
    return "not in group"
end

local function isPWS(spellID)
    if isSecret(spellID) then return nil end
    local n = spellName(spellID)
    return n ~= nil and n == PWS_NAME
end

local function onSpellcastSent(unit, target, _, spellID)
    if not liveLogging or unit ~= "player" then return end
    local pws = isPWS(spellID)
    if pws == nil then
        logOnce("sent:secret", "SENT player spellID=SECRET")
    elseif pws then
        log(string.format("SENT player PWS target=%s -> unit=%s", s(target), groupUnitByName(target)))
    end
end

local function onSpellcast(unit, _, spellID)
    if not liveLogging or unit ~= "player" then return end
    local pws = isPWS(spellID)
    if pws == nil then
        log("CAST player spellID=SECRET")
    elseif pws then
        log(string.format("CAST player %s (%s) target=%s", PWS_NAME, s(spellID), targetGroupUnit()))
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
f:RegisterEvent("UNIT_SPELLCAST_SENT")
f:RegisterEvent("PLAYER_REGEN_DISABLED")
f:RegisterEvent("PLAYER_REGEN_ENABLED")

-- Logs every function name under C_UnitAuras, so we know what this client
-- offers rather than guessing.
local function logAuraAPIs()
    if not C_UnitAuras then log("C_UnitAuras: missing", true); return end
    local names = {}
    for k, v in pairs(C_UnitAuras) do
        if type(v) == "function" then names[#names + 1] = tostring(k) end
    end
    table.sort(names)
    log("C_UnitAuras (" .. #names .. "): " .. table.concat(names, ", "), true)
end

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
        logAuraAPIs()
        -- Live logging survives /reload, so a reload mid-session can't
        -- silently switch it off.
        liveLogging = ShieldedDB.live == true
        print("|cff66ccffShielded|r probe build loaded. Live logging "
            .. (liveLogging and "ON" or "off") .. ". /shd help")
    elseif event == "UNIT_AURA" then
        onUnitAura(...)
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        onSpellcast(...)
    elseif event == "UNIT_SPELLCAST_SENT" then
        onSpellcastSent(...)
    elseif event == "COMBAT_LOG_EVENT_UNFILTERED" then
        onCombatLog()
    elseif event == "PLAYER_REGEN_DISABLED" then
        onceSeen = {}
        if liveLogging then log("--- entered combat", true); probeAll(false) end
    elseif event == "PLAYER_REGEN_ENABLED" then
        onceSeen = {}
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
        ShieldedDB.live = liveLogging
        lastUnknown = {}
        onceSeen = {}
        print("|cff66ccffShielded|r live logging " .. (liveLogging and "ON" or "OFF") .. " (stays on across reloads)")
        log("live logging " .. (liveLogging and "on" or "off"), true)
    elseif cmd == "api" then
        logAuraAPIs()
        print("|cff66ccffShielded|r C_UnitAuras function list written to the log")
    elseif cmd == "clear" then
        ShieldedProbeLog = {}
        print("|cff66ccffShielded|r log cleared")
    else
        print("|cff66ccffShielded|r probe commands:")
        print("  /shd probe  - snapshot Weakened Soul on you + party")
        print("  /shd all    - snapshot every debuff (verbose)")
        print("  /shd live   - toggle live logging (auras, PW:S casts); stays on across reloads")
        print("  /shd api    - log the C_UnitAuras function list")
        print("  /shd clear  - clear the saved log")
        print("  Log saves to SavedVariables on /reload or logout. Entries: " .. #(ShieldedProbeLog or {}))
    end
end

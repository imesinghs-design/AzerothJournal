-- WoW Forever adapter. The player alone runs commands and copies export text.
local name, AJ = ...
local frame = CreateFrame("Frame")
local loaded, entered, stopped, journal, problem
local readOnly, missingEvent
local xpQueued, levelHint, retryQueued
local retries = 0
local warnings = {}

local function safeNumber(v)
    if type(issecretvalue) ~= "function" or issecretvalue(v) then return nil end
    if type(v) == "number" then return v end
end

local function read(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, ...)
    if ok then return safeNumber(v) end
end

local function interfaceNumber()
    if type(GetBuildInfo) ~= "function" then return nil end
    local ok, _, _, _, toc = pcall(GetBuildInfo)
    if ok then return safeNumber(toc) end
end

local function sample()
    local seconds = read(GetTime)
    local level = read(UnitLevel, "player")
    return {
        ms=seconds and math.floor(seconds * 1000 + 0.5), unix=read(GetServerTime),
        level=level, xp=read(UnitXP, "player"), cap=read(UnitXPMax, "player"),
        cash=read(GetMoney), map=read(C_Map and C_Map.GetBestMapForUnit, "player"),
        uncertain=levelHint and level ~= levelHint
    }
end

local function enabled()
    return loaded and entered and journal and not stopped and not problem
end

local function capture(kind)
    if not enabled() then return nil, problem or "waiting for player data" end
    local raw = sample()
    if levelHint and raw.level == levelHint then levelHint = nil end
    local row, err = AJ.record(journal, kind, raw)
    if journal.active and missingEvent then journal.active.flags.GAP = true end
    if not journal.active and not journal.blocked and not retryQueued and retries < 3 then
        retries = retries + 1
        retryQueued = true
        C_Timer.After(1, function()
            retryQueued = false
            if enabled() and not journal.active then capture("CHANGE") end
        end)
    end
    return row, err
end

local function tick()
    if enabled() then
        capture("SNAP")
        if not journal.blocked then C_Timer.After(300, tick) end
    end
end

local function status()
    local function say(msg) print("Azeroth Journal - " .. msg) end
    for _, warning in ipairs(warnings) do say(warning) end
    if problem then
        say("Stopped - " .. problem)
        if readOnly then say("Known history available for read-only export.") end
        return
    end
    if not journal then say("Waiting for addon data") return end
    local j, s = journal, journal.active
    if j.blocked then say(j.blocked) end
    if not s then
        if not j.blocked then say("No segment yet. Waiting for valid level, XP, copper and time.") end
    else
        local base, last = s.rows[1], s.rows[#s.rows]
        say(string.format("%s  %s  %s  %d events  last #%d", s.id, s.state, AJ.flags(s), #s.rows, last.seq))
        say(string.format("Baseline at %s  L%d  XP %d/%d  %s copper",
            tostring(base.unix or "?"), base.level, base.xp, base.cap, tostring(base.cash)))
        say(string.format("Last  L%s  XP %s/%s  %s copper  map %s",
            tostring(last.level or "?"), tostring(last.xp or "?"), tostring(last.cap or "?"),
            tostring(last.cash or "?"), tostring(last.map or "?")))
    end
    local count = #j.db.segments
    say(string.format("Memory only until logout or reload  %d/%d events  %d/%d segments",
        j.total, AJ.limit, count, AJ.segmentLimit))
    if count >= AJ.segmentLimit or j.total >= AJ.limit - 1 then
        say("Capacity limit. Export retained segments before next login or reload.")
    end
    local earlier = j.db.segments[count - (s and 1 or 0)]
    if earlier and (earlier.state == "INTERRUPTED" or earlier.flags.LOSS) then
        say("Previous segment incomplete. Review exported flags.")
    end
end

local function command(text)
    local action = text:lower():match("^%s*(.-)%s*$")
    if action == "status" or action == "" then status() return end
    if action == "export" then
        local db = readOnly or (journal and not problem and journal.db)
        if db and #db.segments > 0 then
            AJ.showExport(db, #db.segments)
        else
            status()
        end
    elseif action == "sync" or action == "mark" then
        local row, err = capture(action == "sync" and "SYNC" or "MARK")
        if not row then
            print("Azeroth Journal - " .. (err or "capture unavailable"))
        elseif action == "sync" then
            AJ.flash(AJ.marker(journal.db, journal.active, row))
        end
    else
        print("Azeroth Journal - /azerothjournal status, sync, mark or export")
    end
end

SLASH_AZEROTHJOURNAL1 = "/azerothjournal"
SLASH_AZEROTHJOURNAL2 = "/aj"
SlashCmdList.AZEROTHJOURNAL = command
BINDING_HEADER_AZEROTHJOURNAL = "Azeroth Journal"
BINDING_NAME_AZEROTHJOURNAL_MARK = "Bookmark a moment"
function AzerothJournal_Mark()
    command("mark")
end

local function incompatible(reason)
    problem = reason
    -- Allow copies of known prior records only. Never migrate or start a
    -- segment when the client interface is outside the verified target.
    if AJ.inspect(AzerothJournalDB) and #AzerothJournalDB.segments > 0 then
        readOnly = AzerothJournalDB
    end
end

local function start()
    if problem then return end
    if not C_Timer or type(C_Timer.After) ~= "function" or type(issecretvalue) ~= "function" then
        incompatible("required timer or protected-value checks unavailable")
        return
    end
    local build = interfaceNumber()
    if build ~= 16001 then
        incompatible("unverified interface version, expected 16001")
        return
    end
    if not C_Map or type(C_Map.GetBestMapForUnit) ~= "function" then
        warnings[#warnings+1] = "Map API unavailable. Location unknown."
    end
    journal, problem = AJ.open(AzerothJournalDB, build, math.random)
    if journal then
        AzerothJournalDB = journal.db
        C_Timer.After(300, tick)
    end
end

frame:SetScript("OnEvent", function(_, event, arg)
    if event == "ADDON_LOADED" then
        if arg == name then loaded = true end
        return
    elseif event == "SAVED_VARIABLES_TOO_LARGE" then
        if arg == name then
            readOnly = nil
            problem = "saved data could not load. Preserve the original files."
        end
        return
    end
    if not loaded or stopped or problem then return end
    if event == "PLAYER_ENTERING_WORLD" then
        if not entered then
            entered = true
            start()
        end
        capture("CHANGE")
    elseif event == "PLAYER_LOGOUT" then
        capture("END")
        stopped = true
    elseif enabled() then
        if event == "PLAYER_XP_UPDATE" or event == "PLAYER_LEVEL_UP" then
            -- UnitLevel can still describe the old level during PLAYER_LEVEL_UP.
            if event == "PLAYER_LEVEL_UP" then levelHint = safeNumber(arg) end
            if not xpQueued then
                xpQueued = true
                C_Timer.After(0.15, function()
                    xpQueued = false
                    if enabled() then capture("CHANGE") end
                end)
            end
        else
            capture("CHANGE")
        end
    end
end)

for _, event in ipairs({
    "ADDON_LOADED", "SAVED_VARIABLES_TOO_LARGE", "PLAYER_ENTERING_WORLD", "PLAYER_LOGOUT",
    "PLAYER_XP_UPDATE", "PLAYER_LEVEL_UP", "PLAYER_MONEY", "ZONE_CHANGED_NEW_AREA",
    "ZONE_CHANGED", "ZONE_CHANGED_INDOORS"
}) do
    local ok, accepted = pcall(frame.RegisterEvent, frame, event)
    if not ok or accepted == false then
        missingEvent = true
        warnings[#warnings+1] = "Unavailable event " .. event .. ". Coverage incomplete."
    end
end

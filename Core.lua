-- Pure journal logic. No client, filesystem or real clock dependencies.
local _, AJ = ...
AJ.version = "0.1.0"
AJ.schema = 1
AJ.limit = 10000
AJ.segmentLimit = 128
AJ.warningOrder = { "GAP", "FULL", "LOSS", "CLOCK", "XP" }

local function integer(v, low, high)
    if type(v) == "number" and v >= low and v <= high and v == math.floor(v) then
        return v
    end
end

local function nonnegative(v)
    return integer(v, 0, 9999999999999)
end

local function normalize(raw)
    return {
        level = integer(raw.level, 1, 255), xp = nonnegative(raw.xp),
        cap = integer(raw.cap, 1, 9999999999999), cash = nonnegative(raw.cash),
        map = integer(raw.map, 1, 999999999), unix = nonnegative(raw.unix)
    }
end

local function completeXP(r)
    return r.level and r.xp and r.cap and r.xp < r.cap
end

local function suffix(random)
    -- Local labels only. Do not seed or replace the client's generator.
    return string.format("%04X%04X", random(0, 65535), random(0, 65535))
end

local function validHex(s)
    return type(s) == "string" and #s == 8 and s:match("^[A-F0-9]+$")
end

local knownKinds = { BASE=true, CHANGE=true, MARK=true, SYNC=true, SNAP=true, END=true }
local function validRecord(r, n, previous, last, closed)
    if type(r) ~= "table" or not knownKinds[r.kind] or r.seq ~= n
        or (r.kind == "BASE") ~= (n == 1)
        or (r.kind == "END") ~= (last and closed)
        or not nonnegative(r.elapsed) or r.elapsed < previous
        or (n == 1 and r.elapsed ~= 0) then return false end
    local clean = normalize(r)
    for _, k in ipairs({"unix", "level", "xp", "cap", "cash", "map"}) do
        if clean[k] ~= r[k] then return false end
    end
    if n == 1 and (not completeXP(r) or not r.cash or r.dc or r.dx) then return false end
    if r.dc ~= nil and not integer(r.dc, -9999999999999, 9999999999999) then return false end
    if r.dx ~= nil and not nonnegative(r.dx) then return false end
    return true
end

local function dense(t, limit)
    if type(t) ~= "table" or #t > limit then return false end
    local count = 0
    for key in pairs(t) do
        if not integer(key, 1, #t) then return false end
        count = count + 1
    end
    return count == #t
end

-- Check before mutation. An unfamiliar or damaged journal stays untouched.
function AJ.inspect(db)
    if type(db) ~= "table" or db.schema ~= AJ.schema then return nil, "unsupported schema" end
    if type(db.id) ~= "string" or db.id:sub(1,1) ~= "J" or not validHex(db.id:sub(2))
        or not dense(db.segments, AJ.segmentLimit) then return nil, "invalid journal" end
    local total = 0
    for index, s in ipairs(db.segments) do
        local prefix = "S" .. index .. "-"
        if type(s) ~= "table" or type(s.id) ~= "string" or s.id:sub(1,#prefix) ~= prefix
            or not validHex(s.id:sub(#prefix+1)) or type(s.flags) ~= "table"
            or (s.build ~= nil and not integer(s.build, 1, 99999999))
            or (s.state ~= "OPEN" and s.state ~= "CLOSED" and s.state ~= "INTERRUPTED")
            or (s.state == "OPEN" and index ~= #db.segments)
            or not dense(s.rows, AJ.limit - total) or #s.rows == 0 then
            return nil, "invalid segment"
        end
        local elapsed = 0
        for n, r in ipairs(s.rows) do
            if not validRecord(r, n, elapsed, n == #s.rows, s.state == "CLOSED") then
                return nil, "invalid saved row"
            end
            elapsed = r.elapsed
        end
        total = total + #s.rows
    end
    return total
end

function AJ.open(saved, build, random)
    if saved == nil then
        saved = {schema=AJ.schema, id="J" .. suffix(random), segments={}}
    end
    local total, err = AJ.inspect(saved)
    if err then return nil, err end
    local last = saved.segments[#saved.segments]
    if last and last.state == "OPEN" then
        last.state = "INTERRUPTED"
        last.flags.GAP = true
    end
    return {db=saved, total=total, build=integer(build, 1, 99999999), random=random}
end

function AJ.flags(s)
    local out = {}
    for _, flag in ipairs(AJ.warningOrder) do
        if s.flags[flag] then out[#out+1] = flag end
    end
    return #out == 0 and "OK" or table.concat(out, ",")
end

function AJ.marker(db, s, row)
    return db.id .. "-" .. s.id .. "-" .. row.seq
end

local function unchanged(a, b)
    return a.level == b.level and a.xp == b.xp and a.cap == b.cap
       and a.cash == b.cash and a.map == b.map
end

local function xpDelta(a, b)
    if not completeXP(a) or not completeXP(b) then return nil end
    if b.level == a.level and a.cap == b.cap and b.xp >= a.xp then
        return b.xp - a.xp
    end
    -- A larger residual than the last XP reading can also be a stale player value.
    -- Err on the side of an unknown gain for ambiguous notifications.
    if b.level == a.level + 1 and b.xp < a.xp then
        return a.cap - a.xp + b.xp
    end
end

local function begin(j, raw, r)
    local segments = j.db.segments
    if j.total + 2 > AJ.limit or #segments >= AJ.segmentLimit then
        j.blocked = "FULL - preserve and export the saved history"
        return nil, j.blocked
    end
    if not completeXP(r) or not r.cash or not nonnegative(raw.ms) or raw.uncertain then
        return nil, "waiting for a valid player baseline"
    end
    local s = {id="S" .. (#segments+1) .. "-" .. suffix(j.random),
               build=j.build, state="OPEN", flags={}, rows={}}
    if not r.unix then s.flags.CLOCK = true end
    r.seq, r.elapsed, r.kind = 1, 0, "BASE"
    s.rows[1] = r
    segments[#segments+1] = s
    j.active, j.start, j.total = s, raw.ms, j.total + 1
    j.xpReference = r
    if j.total >= AJ.limit-1 or #segments >= AJ.segmentLimit then s.flags.FULL = true end
    return r
end

function AJ.record(j, kind, raw)
    if j.blocked then return nil, j.blocked end
    local r = normalize(raw)
    if not j.active then
        if kind == "END" then return nil, "no baseline" end
        local base, err = begin(j, raw, r)
        if not base or kind == "CHANGE" or kind == "SNAP" then return base, err end
        r = normalize(raw) -- A marker can itself be the first valid observation.
    end
    local s = j.active
    if s.state ~= "OPEN" then return nil, "segment closed" end
    local prev = s.rows[#s.rows]
    if raw.uncertain then s.flags.XP = true end
    if kind == "CHANGE" and unchanged(prev, r) then return nil end
    -- Reserve the final slot for logout. Never rotate away unexported records.
    if kind ~= "END" and j.total >= AJ.limit-1 then
        s.flags.FULL, s.flags.LOSS = true, true
        return nil, "FULL - capture paused, export the journal"
    end
    r.elapsed = nonnegative(raw.ms) and raw.ms - j.start or -1
    if r.elapsed < prev.elapsed then
        r.elapsed, s.flags.CLOCK = prev.elapsed, true
    end
    if not r.unix or (prev.unix and r.unix < prev.unix) then s.flags.CLOCK = true end
    if not r.cash or not completeXP(r) then s.flags.GAP = true end
    if not s.flags.LOSS and prev.cash and r.cash then r.dc = r.cash - prev.cash end
    -- Keep a high-water reading across stale notifications, including intervening
    -- marks and wallet changes. A recovery reestablishes continuity without a gain.
    local ref = j.xpReference
    if not raw.uncertain and completeXP(r) and
       (r.level > ref.level or (r.level == ref.level and r.xp >= ref.xp)) then
        if prev == ref and not s.flags.LOSS then r.dx = xpDelta(prev, r) end
        j.xpReference = r
    end
    if r.dx == nil then s.flags.XP = true end
    r.seq, r.kind = #s.rows + 1, kind
    s.rows[r.seq] = r
    j.total = j.total + 1
    if j.total >= AJ.limit - 1 then s.flags.FULL = true end
    if kind == "END" then s.state = "CLOSED" end
    return r
end

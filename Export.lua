-- A view freezes the page count and metadata. Journal rows are append-only.
local _, AJ = ...
AJ.pageSize = 12

local function number(n)
    if n == nil then return "?" end
    return string.format("%.0f", n)
end

function AJ.view(db, index)
    local s = db.segments[index]
    if not s then return nil end
    return {db=db, s=s, index=index, total=#s.rows, state=s.state, flags=AJ.flags(s),
            pages=math.ceil(#s.rows / AJ.pageSize)}
end

function AJ.page(view, page)
    if page < 1 or page > view.pages or page ~= math.floor(page) then return nil end
    local s = view.s
    local first = (page - 1) * AJ.pageSize + 1
    local last = math.min(page * AJ.pageSize, view.total)
    local lines = {table.concat({"AJ1", AJ.version, view.db.id, s.id, view.state, view.flags,
        view.total, page, view.pages, first, last, number(s.build)}, " ")}
    for index = first, last do
        local r = s.rows[index]
        local marker = r.kind == "SYNC" and AJ.marker(view.db, s, r) or "?"
        lines[#lines+1] = table.concat({"E", r.seq, number(r.unix), number(r.elapsed),
            r.kind, number(r.level), number(r.xp), number(r.cap), number(r.cash),
            number(r.map), number(r.dc), number(r.dx), marker}, " ")
    end
    lines[#lines+1] = table.concat({"DONE", page, last-first+1, last}, " ")
    return table.concat(lines, "\n")
end

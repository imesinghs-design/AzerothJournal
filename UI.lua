-- On-demand, local-only UI. All content comes from the addon's typed journal.
local _, AJ = ...
local cyan, gold, pale = {0.38, 0.88, 0.81}, {1, 0.81, 0.47}, {0.91, 0.94, 0.97}

local function fill(frame, r, g, b, alpha)
    local tex = frame:CreateTexture(nil, "BACKGROUND")
    tex:SetAllPoints()
    tex:SetColorTexture(r, g, b, alpha)
    return tex
end

local function label(frame, style, color, where, x, y)
    local text = frame:CreateFontString(nil, "OVERLAY", style)
    text:SetPoint(where, frame, where, x, y)
    text:SetTextColor(color[1], color[2], color[3])
    return text
end

local flash, anchor, generation
function AJ.flash(id)
    if not flash then
        flash = CreateFrame("Frame", nil, UIParent)
        flash:SetFrameStrata("DIALOG")
        flash:SetSize(490, 70)
        flash:SetPoint("TOP", UIParent, "TOP", 0, -72)
        fill(flash, 0.025, 0.067, 0.088, 0.96)
        label(flash, "GameFontNormalSmall", cyan, "TOP", 0, -12):SetText("AZEROTH JOURNAL     /     SYNC")
        anchor = label(flash, "GameFontNormalLarge", pale, "BOTTOM", 0, 16)
        generation = 0
    end
    generation = generation + 1
    local token = generation
    anchor:SetText(id)
    flash:Show()
    C_Timer.After(2, function()
        if token == generation then flash:Hide() end
    end)
end

local function button(parent, title, x, y, width, onClick)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(width, 28)
    b:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
    local bg = fill(b, 0.09, 0.21, 0.24, 1)
    local caption = label(b, "GameFontNormal", pale, "CENTER", 0, 0)
    caption:SetText(title)
    b:SetScript("OnClick", onClick)
    b:SetScript("OnEnter", function() bg:SetColorTexture(0.14, 0.35, 0.37, 1) end)
    b:SetScript("OnLeave", function() bg:SetColorTexture(0.09, 0.21, 0.24, 1) end)
    return function(available)
        b:EnableMouse(available)
        b:SetAlpha(available and 1 or 0.38)
    end
end

local function makePanel()
    local panel = CreateFrame("Frame", nil, UIParent)
    panel:Hide()
    panel:SetSize(820, 458)
    panel:SetPoint("CENTER", UIParent, "CENTER")
    panel:SetFrameStrata("DIALOG")
    panel:EnableMouse(true)
    fill(panel, 0.025, 0.065, 0.082, 0.99)
    label(panel, "GameFontNormalLarge", gold, "TOPLEFT", 22, -20):SetText("Azeroth Journal")
    local status = label(panel, "GameFontNormal", cyan, "TOPLEFT", 22, -57)
    local pageLabel = label(panel, "GameFontNormal", pale, "TOPRIGHT", -22, -57)
    local hint = label(panel, "GameFontNormal", pale, "BOTTOMLEFT", 22, 24)
    hint:SetText("Ctrl+C copies the selection. Save every page, including AJ1 and DONE, as plain text.")

    local scroll = CreateFrame("ScrollFrame", nil, panel)
    scroll:SetSize(776, 258)
    scroll:SetPoint("TOPLEFT", panel, "TOPLEFT", 22, -88)
    fill(scroll, 0.012, 0.029, 0.042, 1)
    local editor = CreateFrame("EditBox", nil, scroll)
    editor:SetMultiLine(true)
    editor:SetAutoFocus(false)
    editor:SetFontObject(ChatFontNormal)
    editor:SetWidth(764)
    editor:SetTextInsets(7, 7, 6, 6)
    editor:SetMaxLetters(4096)
    scroll:SetScrollChild(editor)
    scroll:EnableMouseWheel(true)
    scroll:SetScript("OnMouseWheel", function(_, delta)
        scroll:SetVerticalScroll(math.max(0, math.min(scroll:GetVerticalScrollRange(),
            scroll:GetVerticalScroll() - delta * 36)))
    end)
    local current
    editor:SetScript("OnEscapePressed", function() panel:Hide() end)
    editor:SetScript("OnTextChanged", function(box, userInput)
        if userInput and current then
            box:SetText(current)
            box:HighlightText()
        end
    end)
    panel:SetScript("OnHide", function() editor:ClearFocus() end)
    local function selectAll()
        editor:SetFocus()
        editor:HighlightText()
    end
    local view, page
    local older, newer, back, forward
    local function display()
        status:SetText(string.format("Segment %d   /   %s   /   %s   /   %s",
            view.index, view.s.id, view.state, view.flags))
        pageLabel:SetText(string.format("%d events     Page %d of %d", view.total, page, view.pages))
        current = AJ.page(view, page)
        editor:SetText(current)
        editor:SetCursorPosition(0)
        scroll:SetVerticalScroll(0)
        older(view.index > 1)
        newer(view.index < #view.db.segments)
        back(page > 1)
        forward(page < view.pages)
        selectAll()
    end
    local function open(db, index)
        local chosen = AJ.view(db, index)
        if not chosen then return end
        view, page = chosen, 1
        panel:SetScale(math.min(1, UIParent:GetWidth()/842, UIParent:GetHeight()/480))
        panel:Show()
        display()
    end
    button(panel, "Close", 728, -15, 70, function() panel:Hide() end)
    older = button(panel, "Older segment", 22, -363, 130, function() open(view.db, view.index-1) end)
    newer = button(panel, "Newer segment", 158, -363, 130, function() open(view.db, view.index+1) end)
    button(panel, "Select page", 349, -363, 120, selectAll)
    back = button(panel, "Previous page", 532, -363, 130, function()
        if page > 1 then
            page = page-1
            display()
        end
    end)
    forward = button(panel, "Next page", 668, -363, 130, function()
        if page < view.pages then
            page = page+1
            display()
        end
    end)
    return open
end

local showPanel
function AJ.showExport(db, index)
    if not showPanel then showPanel = makePanel() end
    showPanel(db, index)
end

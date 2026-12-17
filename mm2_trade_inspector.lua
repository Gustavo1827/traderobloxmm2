--[[
    MM2 Trade Inspector (client-side, read-only)
    Purpose: inspect the active MM2 trade window locally, show both offers,
             compute simple item counts, and log trade state changes.
    Scope: READ-ONLY. This script does not fire trade remotes, does not
           freeze UI, and does not force accept/decline.

    Build/runtime assumptions (verify on your MM2 build):
    - Runs in a Roblox executor/client context with access to game:GetService(...)
    - Trade UI paths below are based on common MM2 naming; confirm in Explorer.
    - If your build uses different names, update TRADE_CONFIG only.

    Status: not verified in-game in this session.
]]

local TRADE_CONFIG = {
    -- UI paths (build-dependent). Set to nil to force auto-search by name.
    TradeGuiName = "TradeGUI",
    TradeGuiPath = nil, -- e.g. game:GetService("Players").LocalPlayer.PlayerGui.TradeGUI

    -- Frame names inside TradeGUI (confirm in Explorer / Dex)
    ContainerFrameName = "Container",
    YourOfferName = "YourOffer",
    TheirOfferName = "TheirOffer",
    YourStatusName = "YourStatus",   -- label showing accepted/waiting
    TheirStatusName = "TheirStatus",
    TradeTitleName = "TradeTitle",   -- optional label showing partner name

    -- Item slot/button naming pattern inside offer frames
    -- If items are direct children with Names as item names, keep ItemNameFrom = "Name"
    ItemNameFrom = "Name", -- "Name" | "Attribute:ItemName" | "Child:ItemName.Text"

    -- Polling
    PollIntervalSeconds = 0.25,

    -- Overlay
    OverlayEnabled = true,
    OverlayTitle = "MM2 Trade Inspector",
}

local Services = {}
local function getService(name)
    local ok, svc = pcall(game.GetService, game, name)
    if ok and svc then
        Services[name] = svc
        return svc
    end
    return nil
end

local Players = getService("Players")
local RunService = getService("RunService")
local StarterGui = getService("StarterGui")

local LocalPlayer = Players and Players.LocalPlayer
if not LocalPlayer then
    warn("[TradeInspector] LocalPlayer not available. Run this in a client context.")
    return
end

local function safeWaitChild(parent, name, timeout)
    if not parent or not name then return nil end
    local ok, result = pcall(function()
        return parent:WaitForChild(name, timeout or 2)
    end)
    if ok then return result end
    return nil
end

local function safeFindFirstChild(parent, name, recursive)
    if not parent or not name then return nil end
    local ok, result = pcall(function()
        return parent:FindFirstChild(name, recursive)
    end)
    if ok then return result end
    return nil
end

local function isGuiObject(obj)
    return obj and obj:IsA("GuiObject")
end

local function isVisible(obj)
    if not isGuiObject(obj) then return false end
    local ok, visible = pcall(function()
        return obj.Visible
    end)
    return ok and visible == true
end

local function getText(obj)
    if not obj then return "" end
    local ok, text = pcall(function()
        if obj:IsA("TextLabel") or obj:IsA("TextButton") or obj:IsA("TextBox") then
            return obj.Text
        end
        return ""
    end)
    if ok and type(text) == "string" then return text end
    return ""
end

local function resolveTradeGui()
    -- 1) Explicit path from config
    if TRADE_CONFIG.TradeGuiPath then
        local ok, gui = pcall(function() return TRADE_CONFIG.TradeGuiPath end)
        if ok and gui then return gui end
    end

    local playerGui = LocalPlayer:FindFirstChildOfClass("PlayerGui") or safeWaitChild(LocalPlayer, "PlayerGui", 5)
    if not playerGui then return nil end

    -- 2) Direct name
    local direct = safeFindFirstChild(playerGui, TRADE_CONFIG.TradeGuiName, false)
    if direct then return direct end

    -- 3) Recursive fallback (slower, but safe)
    local found = safeFindFirstChild(playerGui, TRADE_CONFIG.TradeGuiName, true)
    return found
end

local function extractItemName(instance)
    if not instance then return nil end

    local mode = TRADE_CONFIG.ItemNameFrom
    if mode == "Name" then
        -- Skip obvious non-item UI elements
        local name = instance.Name
        if not name or name == "" then return nil end
        local lower = string.lower(name)
        if lower == "uigridlayout" or lower == "uilistlayout" or lower == "uipadding"
            or lower == "template" or lower == "slot" or lower == "frame"
            or lower == "imagebutton" or lower == "textlabel" then
            return nil
        end
        -- Prefer an explicit ItemName attribute/child if present
        local attrOk, attr = pcall(function() return instance:GetAttribute("ItemName") end)
        if attrOk and type(attr) == "string" and attr ~= "" then
            return attr
        end
        local childName = safeFindFirstChild(instance, "ItemName", true)
        if childName then
            local t = getText(childName)
            if t ~= "" then return t end
        end
        return name
    end

    if type(mode) == "string" and mode:sub(1, 10) == "Attribute:" then
        local attrName = mode:sub(11)
        local ok, attr = pcall(function() return instance:GetAttribute(attrName) end)
        if ok and type(attr) == "string" and attr ~= "" then return attr end
        return nil
    end

    if type(mode) == "string" and mode:sub(1, 6) == "Child:" then
        local path = mode:sub(7)
        local first = path:match("^([^%.]+)")
        local child = first and safeFindFirstChild(instance, first, true) or nil
        if child then
            local t = getText(child)
            if t ~= "" then return t end
        end
        return nil
    end

    return instance.Name
end

local function collectOfferItems(offerFrame)
    local items = {}
    if not offerFrame then return items end

    local ok, children = pcall(function() return offerFrame:GetChildren() end)
    if not ok or type(children) ~= "table" then return items end

    for _, child in ipairs(children) do
        if child:IsA("GuiObject") or child:IsA("Frame") or child:IsA("ImageButton") or child:IsA("TextButton") then
            -- Skip layout/helper instances
            if not child:IsA("UIListLayout") and not child:IsA("UIGridLayout") and not child:IsA("UIPadding") then
                local name = extractItemName(child)
                if name and name ~= "" then
                    -- Avoid duplicates by counting
                    local existing = nil
                    for _, it in ipairs(items) do
                        if it.name == name then existing = it break end
                    end
                    if existing then
                        existing.count += 1
                    else
                        table.insert(items, { name = name, count = 1 })
                    end
                end
            end
        end
    end

    table.sort(items, function(a, b) return a.name < b.name end)
    return items
end

local function formatItems(items)
    if #items == 0 then return "(empty)" end
    local parts = {}
    for _, it in ipairs(items) do
        if it.count > 1 then
            table.insert(parts, string.format("%s x%d", it.name, it.count))
        else
            table.insert(parts, it.name)
        end
    end
    return table.concat(parts, ", ")
end

local function itemsSignature(items)
    local parts = {}
    for _, it in ipairs(items) do
        table.insert(parts, it.name .. "#" .. tostring(it.count))
    end
    return table.concat(parts, "|")
end

-- Overlay (optional, read-only display)
local Overlay = { gui = nil, label = nil }

local function ensureOverlay()
    if not TRADE_CONFIG.OverlayEnabled then return end
    if Overlay.gui and Overlay.gui.Parent then return end

    local playerGui = LocalPlayer:FindFirstChildOfClass("PlayerGui")
    if not playerGui then return end

    local gui = Instance.new("ScreenGui")
    gui.Name = "TradeInspectorOverlay"
    gui.ResetOnSpawn = false
    gui.IgnoreGuiInset = true
    gui.DisplayOrder = 50
    -- Parent to PlayerGui for local-only display; does not touch CoreGui.
    gui.Parent = playerGui

    local frame = Instance.new("Frame")
    frame.Name = "Panel"
    frame.AnchorPoint = Vector2.new(1, 0)
    frame.Position = UDim2.new(1, -12, 0, 12)
    frame.Size = UDim2.new(0, 360, 0, 170)
    frame.BackgroundColor3 = Color3.fromRGB(18, 18, 22)
    frame.BackgroundTransparency = 0.15
    frame.BorderSizePixel = 0
    frame.Parent = gui

    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(0, 8)
    corner.Parent = frame

    local stroke = Instance.new("UIStroke")
    stroke.Color = Color3.fromRGB(90, 90, 110)
    stroke.Thickness = 1
    stroke.Parent = frame

    local title = Instance.new("TextLabel")
    title.Name = "Title"
    title.BackgroundTransparency = 1
    title.Position = UDim2.new(0, 10, 0, 8)
    title.Size = UDim2.new(1, -20, 0, 20)
    title.Font = Enum.Font.GothamBold
    title.TextSize = 14
    title.TextXAlignment = Enum.TextXAlignment.Left
    title.TextColor3 = Color3.fromRGB(235, 235, 245)
    title.Text = TRADE_CONFIG.OverlayTitle
    title.Parent = frame

    local body = Instance.new("TextLabel")
    body.Name = "Body"
    body.BackgroundTransparency = 1
    body.Position = UDim2.new(0, 10, 0, 34)
    body.Size = UDim2.new(1, -20, 1, -44)
    body.Font = Enum.Font.Gotham
    body.TextSize = 13
    body.TextXAlignment = Enum.TextXAlignment.Left
    body.TextYAlignment = Enum.TextYAlignment.Top
    body.TextWrapped = true
    body.TextColor3 = Color3.fromRGB(210, 210, 220)
    body.Text = "Waiting for trade window..."
    body.Parent = frame

    Overlay.gui = gui
    Overlay.label = body
end

local function setOverlayText(text)
    if not TRADE_CONFIG.OverlayEnabled then return end
    ensureOverlay()
    if Overlay.label and Overlay.label.Parent then
        Overlay.label.Text = text
    end
end

local function destroyOverlay()
    if Overlay.gui then
        pcall(function() Overlay.gui:Destroy() end)
    end
    Overlay.gui = nil
    Overlay.label = nil
end

-- Main inspector
local Inspector = {
    tradeGui = nil,
    lastSignature = "",
    lastVisible = false,
}

local function readTradeState()
    local tradeGui = Inspector.tradeGui
    if not tradeGui or not tradeGui.Parent then
        tradeGui = resolveTradeGui()
        Inspector.tradeGui = tradeGui
    end

    if not tradeGui then
        return { found = false, visible = false }
    end

    local container = safeFindFirstChild(tradeGui, TRADE_CONFIG.ContainerFrameName, true) or tradeGui
    local visible = isVisible(container) or isVisible(tradeGui)

    local yourOffer = safeFindFirstChild(container, TRADE_CONFIG.YourOfferName, true)
    local theirOffer = safeFindFirstChild(container, TRADE_CONFIG.TheirOfferName, true)
    local yourStatus = safeFindFirstChild(container, TRADE_CONFIG.YourStatusName, true)
    local theirStatus = safeFindFirstChild(container, TRADE_CONFIG.TheirStatusName, true)
    local titleObj = safeFindFirstChild(container, TRADE_CONFIG.TradeTitleName, true)

    local yourItems = collectOfferItems(yourOffer)
    local theirItems = collectOfferItems(theirOffer)

    return {
        found = true,
        visible = visible,
        partner = getText(titleObj),
        yourStatus = getText(yourStatus),
        theirStatus = getText(theirStatus),
        yourItems = yourItems,
        theirItems = theirItems,
        yourCount = #yourItems,
        theirCount = #theirItems,
    }
end

local function stateSignature(state)
    if not state.found then return "missing" end
    if not state.visible then return "hidden" end
    return table.concat({
        "visible",
        state.partner or "",
        state.yourStatus or "",
        state.theirStatus or "",
        itemsSignature(state.yourItems),
        "||",
        itemsSignature(state.theirItems),
    }, "::")
end

local function printState(state, reason)
    print(string.format("[TradeInspector] %s", reason))
    if state.partner ~= "" then
        print("  Partner/title: " .. state.partner)
    end
    print("  Your offer (" .. tostring(state.yourCount) .. "): " .. formatItems(state.yourItems))
    print("  Their offer (" .. tostring(state.theirCount) .. "): " .. formatItems(state.theirItems))
    if state.yourStatus ~= "" or state.theirStatus ~= "" then
        print("  Status: you='" .. tostring(state.yourStatus) .. "' them='" .. tostring(state.theirStatus) .. "'")
    end
end

local function renderState(state)
    if not state.found then
        setOverlayText("Trade GUI not found.\nCheck TRADE_CONFIG.TradeGuiName/Path for this MM2 build.")
        return
    end
    if not state.visible then
        setOverlayText("Trade GUI found, but no active/visible trade.\nWaiting...")
        return
    end

    local lines = {}
    if state.partner ~= "" then
        table.insert(lines, "Partner: " .. state.partner)
    end
    table.insert(lines, "You (" .. tostring(state.yourCount) .. "): " .. formatItems(state.yourItems))
    table.insert(lines, "Them (" .. tostring(state.theirCount) .. "): " .. formatItems(state.theirItems))
    if state.yourStatus ~= "" or state.theirStatus ~= "" then
        table.insert(lines, "Status: you='" .. tostring(state.yourStatus) .. "' | them='" .. tostring(state.theirStatus) .. "'")
    end
    table.insert(lines, "")
    table.insert(lines, "Mode: READ-ONLY (no remotes fired)")

    setOverlayText(table.concat(lines, "\n"))
end

local running = true

local function stop()
    running = false
    destroyOverlay()
    print("[TradeInspector] Stopped.")
end

-- Expose manual controls for executor console
_G.MM2TradeInspector = {
    Config = TRADE_CONFIG,
    Stop = stop,
    ReadOnce = function()
        local state = readTradeState()
        printState(state, "Manual snapshot")
        renderState(state)
        return state
    end,
}

print("[TradeInspector] Started (read-only). Waiting for MM2 trade window...")
setOverlayText("Trade Inspector started.\nWaiting for trade window...")

task.spawn(function()
    while running do
        local ok, err = pcall(function()
            local state = readTradeState()
            local sig = stateSignature(state)

            if state.visible ~= Inspector.lastVisible then
                Inspector.lastVisible = state.visible
                if state.visible then
                    printState(state, "Trade window opened/visible")
                else
                    print("[TradeInspector] Trade window hidden/closed.")
                end
            end

            if sig ~= Inspector.lastSignature then
                Inspector.lastSignature = sig
                if state.visible then
                    printState(state, "Trade state changed")
                end
                renderState(state)
            end
        end)

        if not ok then
            warn("[TradeInspector] Loop error: " .. tostring(err))
        end

        task.wait(TRADE_CONFIG.PollIntervalSeconds)
    end
end)

-- Return stop handle for convenience
return {
    Stop = stop,
    ReadOnce = _G.MM2TradeInspector.ReadOnce,
    Config = TRADE_CONFIG,
}

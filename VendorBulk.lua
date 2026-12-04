-- Vendor bulk buy (part of BuyWheel): buy large quantities from a vendor with one input.
-- Alt+Left-click a vendor item -> enter an amount or a sum like 3*123 -> bought in max-stack chunks.
-- Or: /bulk <amount> <item name or shift-clicked link>   |   /bulk stop

local PREFIX = "|cff33ccffBuyWheel Bulk:|r "
local DELAY = 0.12 -- seconds between purchases (server throttle safety)

local function ItemInfo(index)
    if GetMerchantItemInfo then
        local name, _, price, bundle, avail, _, extended = GetMerchantItemInfo(index)
        return name, price, bundle, avail, extended
    end
    local i = C_MerchantFrame and C_MerchantFrame.GetItemInfo and C_MerchantFrame.GetItemInfo(index)
    if not i then return end
    return i.name, i.price, i.stackCount, i.numAvailable, i.hasExtendedCost
end

local function MaxStack(index)
    if GetMerchantItemMaxStack then return GetMerchantItemMaxStack(index) end
    if C_MerchantFrame and C_MerchantFrame.GetItemMaxStack then return C_MerchantFrame.GetItemMaxStack(index) end
    return 20
end

local job -- { index, remaining, bought, name }

local function Print(msg) DEFAULT_CHAT_FRAME:AddMessage(PREFIX .. msg) end

local function Stop(reason)
    if not job then return end
    Print(string.format("%s: %d bought%s", job.name, job.bought, reason and (" (" .. reason .. ")") or ""))
    job = nil
end

local function Step()
    if not job then return end
    if not MerchantFrame or not MerchantFrame:IsShown() then return Stop("vendor closed") end
    if job.remaining <= 0 then return Stop() end

    local index = job.index
    local name, price, bundle, avail, extended = ItemInfo(index)
    if not name or name ~= job.name then return Stop("vendor list changed") end
    bundle = (bundle and bundle > 0) and bundle or 1

    -- the server only sells whole bundles (e.g. 20 at a time): chunk is a multiple of the bundle size
    local chunk = math.min(job.remaining, MaxStack(index) or bundle)
    if avail and avail >= 0 then chunk = math.min(chunk, avail) end
    if not extended and price and price > 0 then
        chunk = math.min(chunk, math.floor(GetMoney() / price) * bundle)
    end
    chunk = math.floor(chunk / bundle) * bundle
    if chunk <= 0 then return Stop("no money / out of stock") end

    job.pending = chunk
    BuyMerchantItem(index, chunk)
    job.bought = job.bought + chunk
    job.remaining = job.remaining - chunk
    C_Timer.After(DELAY, Step)
end

-- "3*123", "(2+3)x40", "1000/4" ... -> number (only digits and + - * / x ( ) . allowed)
local function Eval(text)
    if type(text) == "number" then return text end
    text = tostring(text or ""):gsub("\195\151", "*"):gsub("[xX]", "*"):gsub(",", "."):gsub("%s", "")
    if text == "" or text:find("[^%d%+%-%*/%(%)%.]") then return nil end
    local f = loadstring("return " .. text)
    if not f then return nil end
    local ok, v = pcall(f)
    return ok and type(v) == "number" and v or nil
end

local function Start(index, amount)
    amount = math.floor(Eval(amount) or 0)
    if amount < 1 then return end
    if job then return Print("Already buying, /bulk stop to cancel.") end
    local name = ItemInfo(index)
    if not name then return end
    local _, _, bundle = ItemInfo(index)
    bundle = (bundle and bundle > 1) and bundle or 1
    if amount % bundle ~= 0 then
        local rounded = math.ceil(amount / bundle) * bundle
        Print(string.format("%s is sold in bundles of %d: rounding %d up to %d.", name, bundle, amount, rounded))
        amount = rounded
    end
    job = { index = index, remaining = amount, bought = 0, name = name }
    Print(string.format("Buying %d x %s ...", amount, name))
    Step()
end

-- stop on errors (bags full, not enough money, ...)
local ev = CreateFrame("Frame")
ev:RegisterEvent("UI_ERROR_MESSAGE")
ev:RegisterEvent("MERCHANT_CLOSED")
ev:SetScript("OnEvent", function(_, event, a, b)
    if not job then return end
    if event == "MERCHANT_CLOSED" then return Stop("vendor closed") end
    local msg = b or a
    if type(msg) == "string" and (msg == ERR_INV_FULL or msg == ERR_NOT_ENOUGH_MONEY
        or msg == ERR_ITEM_MAX_COUNT or msg == ERR_VENDOR_OUT_OF_STOCK or msg == ERR_ITEM_SOLD_OUT) then
        -- the last chunk failed: correct the counter
        job.bought = math.max(0, job.bought - (job.pending or 0))
        Stop(msg)
    end
end)

StaticPopupDialogs["BULKBUY_AMOUNT"] = {
    text = "How many |cffffd100%s|r do you want to buy?",
    button1 = ACCEPT,
    button2 = CANCEL,
    hasEditBox = 1,
    maxLetters = 20,
    OnShow = function(self)
        local eb = self.editBox or _G[self:GetName() .. "EditBox"]
        eb:SetText("100"); eb:HighlightText(); eb:SetFocus()
    end,
    OnAccept = function(self)
        local eb = self.editBox or _G[self:GetName() .. "EditBox"]
        Start(self.data, eb:GetText())
    end,
    EditBoxOnEnterPressed = function(self)
        local p = self:GetParent()
        Start(p.data, self:GetText())
        p:Hide()
    end,
    EditBoxOnEscapePressed = function(self) self:GetParent():Hide() end,
    timeout = 0, whileDead = 1, hideOnEscape = 1,
}

local function Ask(index)
    local name = ItemInfo(index)
    if name then StaticPopup_Show("BULKBUY_AMOUNT", name, nil, index) end
end

-- Alt+Left-click on a merchant item button
local function HookButtons()
    for i = 1, 12 do
        local b = _G["MerchantItem" .. i .. "ItemButton"]
        if b and not b.bulkHooked then
            b.bulkHooked = true
            b:HookScript("OnClick", function(self, button)
                if button == "LeftButton" and IsAltKeyDown() and not IsShiftKeyDown() and not IsControlKeyDown() then
                    ClearCursor()
                    Ask(self:GetID())
                end
            end)
        end
    end
end
HookButtons()
local hk = CreateFrame("Frame")
hk:RegisterEvent("MERCHANT_SHOW")
hk:SetScript("OnEvent", HookButtons)

SLASH_BULKBUY1 = "/bulk"
SlashCmdList.BULKBUY = function(msg)
    msg = strtrim(msg or "")
    if msg == "stop" then return Stop("cancelled") end
    local amount, item = msg:match("^([%d%+%-%*/%(%)%.xX]+)%s+(.+)$")
    if not amount then return Print("Alt+Left-click a vendor item, or: /bulk <amount> <item name/link>  |  /bulk stop") end
    if not (MerchantFrame and MerchantFrame:IsShown()) then return Print("Open a vendor first.") end
    local wanted = item:match("%[(.-)%]") or item
    wanted = wanted:lower()
    for i = 1, GetMerchantNumItems() do
        local name = ItemInfo(i)
        if name and name:lower() == wanted then return Start(i, amount) end
    end
    Print("Item not found at this vendor: " .. wanted)
end

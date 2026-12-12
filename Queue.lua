local addonName, ns = ...
local S = ns.state
local mod, self, BulkMail = BulkMail, BulkMail, BulkMail

local LibStub = LibStub
local L        = LibStub("AceLocale-3.0"):GetLocale("BulkMail", false)
local gratuity = LibStub("LibGratuity-3.0")
local _G = _G
local tinsert = table.insert
local fmt = string.format
local GetSendMailItem = GetSendMailItem
local GetSendMailPrice = GetSendMailPrice
local ITEM_BIND_ON_EQUIP = ITEM_BIND_ON_EQUIP
local ITEM_BIND_ON_PICKUP = ITEM_BIND_ON_PICKUP
local ITEM_BIND_QUEST = ITEM_BIND_QUEST
local ITEM_CONJURED = ITEM_CONJURED
local ITEM_SOULBOUND = ITEM_SOULBOUND
local MoneyFrame_Update = MoneyFrame_Update
local NUM_CONTAINER_FRAMES = NUM_CONTAINER_FRAMES
local SetItemButtonDesaturated = SetItemButtonDesaturated
local ipairs = ipairs
local next = next
local pairs = pairs
local tostring = tostring
local type = type

local GetContainerItemInfo = ns.GetContainerItemInfo
local GetContainerItemLink = ns.GetContainerItemLink
local GetContainerNumSlots = ns.GetContainerNumSlots
local new = ns.new
local del = ns.del
local deepDel = ns.deepDel
local linkToId = ns.linkToId
local bagIter = ns.bagIter
local rulesCacheDest = ns.rulesCacheDest

local sendCache

-- Returns the frame associated with bag, slot
local function getBagSlotFrame(bag,slot)
    if bag >= 0 and bag < NUM_CONTAINER_FRAMES and slot > 0 then
        local bagslots = GetContainerNumSlots(bag)
        if bagslots >= slot then
            return _G["ContainerFrame" .. (bag + 1) .. "Item" .. (bagslots - slot + 1)]
        end
    end
end

-- Shades or unshades the given bag slot
local function shadeBagSlot(bag,slot,shade)
    local frame = getBagSlotFrame(bag, slot)
    if frame ~= nil then
        SetItemButtonDesaturated(frame, shade)
    end
end

-- Updates the "Postage" field in the Send Mail frame to reflect the total
-- price of all the items that BulkMail will send.
local function updateSendCost()
    if sendCache and next(sendCache) then
        local basePrice = 0
        for slot = 1,8 do
            if GetSendMailItem(slot) ~= nil then
                basePrice = GetSendMailPrice()
                break
            end
        end
        MoneyFrame_Update('SendMailCostMoneyFrame', basePrice + 30 * S.numItems)
    else
        MoneyFrame_Update('SendMailCostMoneyFrame', GetSendMailPrice())
    end
end

local function findPattern (str, pattern)
	return string.find(str, pattern)
end

local function findExact(str, pattern)
	if (str == pattern) then
		return string.find(str, pattern)
	end
end
local function dumpTable(tbl, indent)
    if not indent then indent = 0 end
    if type(tbl) ~= 'table' then return tostring(tbl) end

    local formatStr = string.rep("  ", indent) -- Create an indentation string
    local endFormatStr = string.rep("  ", indent - 1)
    local result = "{\n"

    for k, v in pairs(tbl) do
        local formattedKey = type(k) == "number" and k or '"' .. k .. '"'
        result = result .. formatStr .. "[" .. formattedKey .. "] = "
        if type(v) == "table" then
            result = result .. dumpTable(v, indent + 1) .. ",\n"
        else
            result = result .. tostring(v) .. ",\n"
        end
    end

    return result .. endFormatStr .. "}"
end

local function simpleFind(tt, exact, text)
    if not tt or not tt.lines then
        return
    end
    local searchFunction = exact and findExact or findPattern
    for _,data in ipairs(tt.lines) do
--        if exact then
--            print(data.leftText, "[", text, "]", searchFunction(data.leftText, text))
--        end
        if data.args then
            for _,field in ipairs(data.args) do
                if field.field == "leftText" then
                    -- print("Matching ", text, "with tooltip line", field.stringVal)
                    if searchFunction(field.stringVal, text) then
                        return true
                    end
                    break
                end
            end
        elseif data.leftText then
            if searchFunction(data.leftText, text) then
                return true
            end
        end
    end
end

local function multiFind(tt, exact, t1, t2, t3, t4, t5, t6)
    local found = simpleFind(tt, exact, t1)
    if not found and t2 then
        return multiFind(tt, exact, t2, t3, t4, t5, t6)
    end
    return found
end

local function isItemMailable(bag, slot)
    if _G.C_TooltipInfo == nil then
        local item = ItemLocation:CreateFromBagAndSlot(bag, slot)
        if item then
            return not C_Item.IsBound(item)
        end
        gratuity:SetBagItem(bag, slot)
        return not gratuity:MultiFind(2, 7, false, false, ITEM_SOULBOUND, ITEM_BIND_QUEST, ITEM_CONJURED, ITEM_BIND_ON_PICKUP)
                or gratuity:Find(ITEM_BIND_ON_EQUIP, 2, 7, false, false, true)
    end
    local tt = C_TooltipInfo.GetBagItem(bag, slot)
    return not (multiFind(tt, false, ITEM_BIND_QUEST, ITEM_CONJURED, ITEM_BIND_ON_PICKUP)
            or simpleFind(tt, true, ITEM_SOULBOUND))
            or simpleFind(tt, true, ITEM_BIND_ON_EQUIP)

end



-- Slots the user explicitly removed from the queue this mail session, keyed
-- [bag][slot] = itemID. Rebuilds from autosend rules skip these so removed
-- items don't immediately reappear.
local userExcluded = {}

local function isUserExcluded(bag, slot, itemLink)
    local id = userExcluded[bag] and userExcluded[bag][slot]
    return id ~= nil and id == linkToId(itemLink)
end

local function setUserExcluded(bag, slot, excluded)
    if excluded then
        local itemLink = GetContainerItemLink(bag, slot)
        if itemLink then
            userExcluded[bag] = userExcluded[bag] or {}
            userExcluded[bag][slot] = linkToId(itemLink)
        end
    elseif userExcluded[bag] then
        userExcluded[bag][slot] = nil
    end
end

-- Add a container slot to BulkMail's send queue.
sendCache = {}
local function sendCacheAdd(bag, slot, squelch)
    -- convert to (bag, slot, squelch) if called as (frame, squelch)
    if type(slot) ~= 'number' then
        bag, slot, squelch = bag:GetParent():GetID(), bag:GetID(), slot
    end
    local didAdd = false
    setUserExcluded(bag, slot, false)
    if GetContainerItemInfo(bag, slot) and not (sendCache[bag] and sendCache[bag][slot]) then
        if isItemMailable(bag, slot) then
            sendCache[bag] = sendCache[bag] or new()
            sendCache[bag][slot] = true;
            S.numItems = S.numItems + 1
            shadeBagSlot(bag,slot,true)
            if not squelch then mod:RefreshSendQueueGUI() end
            SendMailFrame_CanSend()
            didAdd = true
        elseif not squelch then
            mod:Print(fmt(L["Item cannot be mailed: %s."], GetContainerItemLink(bag, slot)))
        end
    end
    if not squelch and didAdd then
        updateSendCost()
    end
    return didAdd
end

-- Remove a container slot from BulkMail's send queue.
local function sendCacheRemove(bag, slot, isBulk)
    bag, slot = slot and bag or bag:GetParent():GetID(), slot or bag:GetID()  -- convert to (bag, slot) if called as (frame)
    if sendCache and sendCache[bag] then
        if sendCache[bag][slot] then
            sendCache[bag][slot] = nil
            S.numItems = S.numItems - 1
            shadeBagSlot(bag,slot,false)
        end
        if not next(sendCache[bag]) then sendCache[bag] = del(sendCache[bag]) end
    end
    if not isBulk then
        mod:RefreshSendQueueGUI()
        updateSendCost()
        SendMailFrame_CanSend()
    end
end

local function bulkToggleBagItem(bag, slot, itemLink)
    itemLink = itemLink or GetContainerItemLink(bag, slot)

    if not itemLink then return end
    local itemId = linkToId(itemLink)
    local shouldRemove =  sendCache and sendCache[bag] and sendCache[bag][slot]
    mod:Print(fmt(L["Attempting to %s all %s."], shouldRemove and L["remove"] or L["add"], itemLink))
    for addlBag, addlSlot, item in bagIter() do
        if linkToId(item) == itemId then
            if shouldRemove then
                setUserExcluded(addlBag, addlSlot, true)
                sendCacheRemove(addlBag, addlSlot, true)
            elseif not sendCacheAdd(addlBag, addlSlot, true) then
                mod:Print(fmt(L["Item cannot be mailed: %s."], GetContainerItemLink(addlBag, addlSlot)))
            end
        end
    end
    mod:RefreshSendQueueGUI()
    updateSendCost()
    SendMailFrame_CanSend()
end

-- Toggle a container slot's presence in BulkMail's send queue.
local function sendCacheToggle(bag, slot)
    bag, slot = slot and bag or bag:GetParent():GetID(), slot or bag:GetID()  -- convert to (bag, slot) if called as (frame)
    local result
    if sendCache and sendCache[bag] and sendCache[bag][slot] then
        setUserExcluded(bag, slot, true)
        result = sendCacheRemove(bag, slot)
    else
        result = sendCacheAdd(bag, slot)
    end
    return result
end

-- Removes all entries in BulkMail's send queue.
-- If passed with the argument 'true', will only remove the entries created by
-- BulkMail (used for refreshing the list as the destination changes without
-- clearing the items the user has added manually this session).

local function sendCacheCleanup(autoOnly)
    if sendCache then
        for bag, slots in pairs(sendCache) do
            for slot in pairs(slots) do
                local item = GetContainerItemLink(bag, slot)
                if autoOnly ~= true or rulesCacheDest(item) then
                    sendCacheRemove(bag, slot, true)
                end
            end
        end
    end
    S.cacheLock = false
    mod:RefreshSendQueueGUI()
    updateSendCost()
    SendMailFrame_CanSend()
end

-- Clear button: remove everything and keep autosend from re-adding it.
local function sendCacheClearByUser()
    for bag, slots in pairs(sendCache) do
        for slot in pairs(slots) do
            setUserExcluded(bag, slot, true)
        end
    end
    sendCacheCleanup()
end

-- Populate BulkMail's send queue with container slots holding items following
-- the autosend rules for the current destination (or any destinations
-- if the destination field is blank).
local function sendCacheBuild(dest)
    if not S.cacheLock then
        sendCacheCleanup(true)
        local destLower = dest and dest:lower()
        -- Check destCache case-insensitively
        local destHasRules = false
        if dest ~= '' then
            for d in pairs(S.destCache) do
                if d:lower() == destLower then
                    destHasRules = true
                    break
                end
            end
        end
        if BulkMail.db.char.isSink or dest ~= '' and not destHasRules then
            -- no need to check for an item in the autosend list if this character is a sink or if the destination string doesn't have any rules set
            mod:RefreshSendQueueGUI()
            return
        end

        for bag, slot, item in bagIter() do
            local target = rulesCacheDest(item)
            if target then
                if (dest == '' or target:lower() == destLower) and not isUserExcluded(bag, slot, item) then
                    sendCacheAdd(bag, slot, true)
                end
            end
        end
    end
    mod:RefreshSendQueueGUI()
end

-- Organize the send queue by recipient in order to reduce fragmentation of multi-item mails
S.destSendCache = {}
local function organizeSendCache()
    S.destSendCache = deepDel(S.destSendCache)
    local dest
    for bag, slots in pairs(sendCache) do
        for slot in pairs(slots) do
            dest = S.sendDest ~= '' and S.sendDest or rulesCacheDest(GetContainerItemLink(bag, slot)) or self.db.char.defaultDestination
            if dest then
                S.destSendCache = S.destSendCache or new()
                S.destSendCache[dest] = S.destSendCache[dest] or new()
                tinsert(S.destSendCache[dest], new(bag, slot))
            else
                self:Print(L["No default destination set."])
                self:Print(L["Enter a name in the To: field or set a default destination with |cff00ffaa/bulkmail defaultdest|r."])
            end
        end
    end
end

-- Shared with the other files
ns.sendCache = sendCache
ns.shadeBagSlot = shadeBagSlot
ns.updateSendCost = updateSendCost
ns.isItemMailable = isItemMailable
ns.userExcluded = userExcluded
ns.sendCacheAdd = sendCacheAdd
ns.sendCacheRemove = sendCacheRemove
ns.bulkToggleBagItem = bulkToggleBagItem
ns.sendCacheToggle = sendCacheToggle
ns.sendCacheCleanup = sendCacheCleanup
ns.sendCacheClearByUser = sendCacheClearByUser
ns.sendCacheBuild = sendCacheBuild
ns.organizeSendCache = organizeSendCache

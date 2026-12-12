local addonName, ns = ...
local S = ns.state
local mod, self, BulkMail = BulkMail, BulkMail, BulkMail

local LibStub = LibStub
local pt       = LibStub("LibPeriodicTable-3.1")
local strmatch = string.match
local print = print
local ipairs = ipairs
local next = next
local pairs = pairs
local select = select
local tonumber = tonumber
local type = type
local unpack = unpack

local GetItemInfo = ns.GetItemInfo
local IsEquippableItem = ns.IsEquippableItem
local NUM_BAG_SLOTS = ns.NUM_BAG_SLOTS
local isCurrentCharacter = ns.isCurrentCharacter
local GetContainerItemLink = ns.GetContainerItemLink
local GetContainerNumSlots = ns.GetContainerNumSlots
local new = ns.new
local del = ns.del
local deepDel = ns.deepDel
local newSet = ns.newSet

local rulesCache

--[[----------------------------------------------------------------------------
Local Processing
------------------------------------------------------------------------------]]

-- utility method to get item id.
local function linkToId(itemLink)
    return type(item) == 'number' and item or tonumber(strmatch(itemLink, "|H[^:]+:(%d+)"))
end


-- Bag iterator, shamelessly stolen from PeriodicTable-2.0 (written by Tekkub)
local iterbag, iterslot
local function iter()
    if iterslot > GetContainerNumSlots(iterbag) then iterbag, iterslot = iterbag + 1, 1 end
    if iterbag > NUM_BAG_SLOTS then return end
    for b = iterbag,NUM_BAG_SLOTS do
        for s = iterslot,GetContainerNumSlots(b) do
            iterslot = s + 1
            local link = GetContainerItemLink(b,s)
            if link then return b, s, link end
        end
        iterbag, iterslot = b + 1, 1
    end
end

local function bagIter()
    iterbag, iterslot = 0, 1
    return iter
end

-- Unpacks the UI-friendly autoSendRules table into rulesCache, a simple
-- item/rules lookup table, in the following manner:
--   ItemIDs   - inserted as table keys
--   PT31Sets   - set is unpacked and each item is inserted as a table key
--   ItemTypes - ItemType is inserted as a table key pointing to a table of
--               desired subtype keys
-- Exclusions are processed after all include rules are handled, 
-- and will nil out the appropriate keys in the table.
-- An item key holds true for an item rule, or the set name for a set rule, so
-- rulesCacheDest can report which rule matched.
rulesCache = {}
local function rulesCacheBuild()
    if next(rulesCache) and not S.rulesAltered then return end
    for k in pairs(rulesCache) do
        rulesCache[k] = deepDel(rulesCache[k])
    end
    for dest, rules in pairs(S.autoSendRules) do
        rulesCache[dest] = new()
        -- include rules
        for _, itemID in ipairs(rules.include.items) do rulesCache[dest][tonumber(itemID)] = true end
        for _, set in ipairs(rules.include.pt31Sets) do
            for itemID in pt:IterateSet(set) do
                itemID = tonumber(itemID)
                rulesCache[dest][itemID] = rulesCache[dest][itemID] or set
            end
        end
        for _, itemTypeTable in ipairs(rules.include.itemTypes) do
            local itype, isubtype = itemTypeTable.type, itemTypeTable.subtype
            if isubtype then
                rulesCache[dest][itype] = rulesCache[dest][itype] or new()
                rulesCache[dest][itype][isubtype] = true
            else  -- need to add all subtypes individually
                if rulesCache[dest][itype] then rulesCache[dest][itype] = del(rulesCache[dest][itype]) end
                rulesCache[dest][itype] = newSet(unpack(S.auctionItemClasses[itype]))
            end
        end
        -- exclude rules
        for _, itemID in ipairs(rules.exclude.items) do rulesCache[dest][tonumber(itemID)] = nil end
        for _, itemID in ipairs(S.globalExclude.items) do rulesCache[dest][tonumber(itemID)] = nil end

        for _, set in ipairs(rules.exclude.pt31Sets) do
            for itemID in pt:IterateSet(set) do rulesCache[dest][itemID] = nil end
        end
        for _, set in ipairs(S.globalExclude.pt31Sets) do
            for itemID in pt:IterateSet(set) do rulesCache[dest][itemID] = nil end
        end

        for _, itemTypeTable in ipairs(rules.exclude.itemTypes) do
            local rtype, rsubtype = itemTypeTable.type, itemTypeTable.subtype
            if rsubtype and rulesCache[dest][rtype] then
                rulesCache[dest][rtype][rsubtype] = nil
            else
                rulesCache[dest][rtype] = nil
            end
        end
        for _, itemTypeTable in ipairs(S.globalExclude.itemTypes) do
            local rtype, rsubtype = itemTypeTable.type, itemTypeTable.subtype
            if rsubtype and rulesCache[dest][rtype] then
                rulesCache[dest][rtype][rsubtype] = nil
            else
                rulesCache[dest][rtype] = nil
            end
        end
    end
    S.rulesAltered = false
end

-- Returns the autosend destination of an itemID, according to the
-- rulesCache, or nil if no rules for this item are found.
-- Also returns which rule matched: "item", "set" (plus the set name) or
-- "type" (plus type and subtype). Callers that only want the destination use
-- the first value.
local function rulesCacheDest(item)
    if not item then return end
    local rdest, rkind, rdetail, rdetail2
    local itemID = linkToId(item)
    if not itemID then return end
    for _, xID in ipairs(S.globalExclude.items) do if itemID == xID then return end end
    for _, xset in ipairs(S.globalExclude.pt31Sets) do
        if pt:ItemInSet(itemID, xset) == true then return end
    end

    local quality = select(3, GetItemInfo(itemID))
    local  equippable = IsEquippableItem(itemID)

    if quality and ((equippable and quality < self.db.char.minItemLevel)
            or (not equippable and quality < self.db.char.minItemLevelMisc)) then
        return nil
    end
    local itype, isubtype = select(6, GetItemInfo(itemID)) -- old string based lookup
    local iclass, isubclass = select(12, GetItemInfo(itemID)) -- new class id based lookup

    if C_PetJournal and not iclass then
        local name, icon, petType, creatureID, sourceText, description, isWild, canBattle, isTradeable, isUnique, obtainable, displayID, speciesID = C_PetJournal.GetPetInfoByItemID(itemID)
        if name then
            iclass, isubclass = speciesID, creatureID
            itype, isubtype = petType, name
        end
    end
    if not itype or not iclass then
        return nil
    end
    for dest, rules in pairs(rulesCache) do
        local canddest
        if not isCurrentCharacter(dest) and (rules[itemID] or
                (itype and rules[itype] and rules[itype][isubtype]) or
                (iclass and rules[iclass] and rules[iclass][isubclass])) then
            canddest = dest
        end
        local kind, detail, detail2
        if canddest then
            local byItem = rules[itemID]
            if byItem == true then
                kind = "item"
            elseif type(byItem) == "string" then
                kind, detail = "set", byItem
            else
                kind, detail, detail2 = "type", itype, isubtype
            end
        end
        if canddest then
            local xrules = S.autoSendRules[canddest].exclude
            for _, xID in ipairs(xrules.items) do if itemID == xID then canddest = nil end end
            for _, xset in ipairs(xrules.pt31Sets) do
                if pt:ItemInSet(itemID, xset) == true then canddest = nil end
            end
        end
        if canddest then
            rdest, rkind, rdetail, rdetail2 = canddest, kind, detail, detail2
        end
    end
    return rdest, rkind, rdetail, rdetail2
end

-- Shared with the other files
ns.linkToId = linkToId
ns.bagIter = bagIter
ns.rulesCacheBuild = rulesCacheBuild
ns.rulesCacheDest = rulesCacheDest

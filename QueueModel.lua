local addonName, ns = ...
local S = ns.state
local mod, self, BulkMail = BulkMail, BulkMail, BulkMail

--[[----------------------------------------------------------------------------
Queue model

A read-only view of the send queue for the windows: what is queued, where each
stack goes and why. Built from the send cache on demand; nothing here is kept
between calls, so there is no second copy of the queue to keep in sync.
------------------------------------------------------------------------------]]

local ATTACHMENTS_MAX_SEND = ATTACHMENTS_MAX_SEND
local ceil = math.ceil
local max = math.max
local pairs = pairs
local ipairs = ipairs
local sort = table.sort
local strmatch = string.match
local tostring = tostring

local sendCache = ns.sendCache
local GetItemInfo = ns.GetItemInfo
local GetContainerItemInfo = ns.GetContainerItemInfo
local GetContainerItemLink = ns.GetContainerItemLink
local linkToId = ns.linkToId
local rulesCacheDest = ns.rulesCacheDest

local POSTAGE = 30  -- copper per attachment; a mail without attachments costs the same

local M = {}
ns.model = M
mod.queueModel = M  -- reachable from /dump while the windows are being built

--[[----------------------------------------------------------------------------
Gold queue: copper per recipient, for this mailbox visit only
------------------------------------------------------------------------------]]
S.goldQueue = {}

-- Set the gold queued for a recipient. nil or 0 removes it.
function M.setGold(dest, copper)
    if not dest or dest == '' then return end
    -- one entry per character, whatever the capitalisation
    local lower = dest:lower()
    for name in pairs(S.goldQueue) do
        if name:lower() == lower then dest = name break end
    end
    S.goldQueue[dest] = (copper and copper > 0) and copper or nil
end

function M.goldTotal()
    local total = 0
    for _, copper in pairs(S.goldQueue) do total = total + copper end
    return total
end

function M.clearGold()
    for dest in pairs(S.goldQueue) do S.goldQueue[dest] = nil end
end

--[[----------------------------------------------------------------------------
Entries: one per queued bag slot
------------------------------------------------------------------------------]]

-- The name in the To: field, or nil when it is empty.
local function toField()
    local to = S.sendDest
    if to and to ~= '' then return to end
end

-- Attachments per mail, as the send code uses it.
function M.perMail()
    return mod.db.char.attachMulti and ATTACHMENTS_MAX_SEND or 1
end

-- Postage for a number of stacks going out in mails of perMail attachments.
local function postageFor(stacks, mails)
    return max(stacks, mails) * POSTAGE
end

local function ruleText(kind, detail, detail2)
    if kind == "set" then
        return detail
    elseif kind == "type" then
        if detail2 ~= nil then
            return tostring(detail) .. " > " .. tostring(detail2)
        end
        return tostring(detail)
    end
end

-- Where a slot goes, in the order the send code decides it: To: field, then
-- the AutoSend rules, then the default destination.
local function describe(link)
    local to = toField()
    local ruleDest, kind, detail, detail2 = rulesCacheDest(link)
    local dest, source
    if to then
        dest, source = to, "to"
    elseif ruleDest then
        dest, source = ruleDest, "rule"
    else
        local default = mod.db.char.defaultDestination
        if default and default ~= '' then
            dest, source = default, "default"
        else
            source = "none"
        end
    end
    return dest, source, ruleDest, kind, ruleText(kind, detail, detail2)
end

-- Returns a list of
--   { bag, slot, link, itemID, name, texture, count, quality,
--     dest, source, ruleDest, ruleKind, ruleText }
-- source is "to", "rule", "default" or "none" (dest is nil for "none").
-- ruleKind is "item", "set" or "type" when an AutoSend rule matches the item,
-- whether or not the rule decided the destination.
function M.entries()
    local list = {}
    for bag, slots in pairs(sendCache) do
        for slot in pairs(slots) do
            local link = GetContainerItemLink(bag, slot)
            if link then
                local texture, count, _, quality = GetContainerItemInfo(bag, slot)
                local dest, source, ruleDest, kind, text = describe(link)
                list[#list + 1] = {
                    bag = bag, slot = slot, link = link,
                    itemID = linkToId(link),
                    name = GetItemInfo(link) or strmatch(link, "%[(.-)%]") or link,
                    texture = texture, count = count or 1, quality = quality,
                    dest = dest, source = source,
                    ruleDest = ruleDest, ruleKind = kind, ruleText = text,
                }
            end
        end
    end
    return list
end

--[[----------------------------------------------------------------------------
Groups and rows
------------------------------------------------------------------------------]]

local function byBagSlot(a, b)
    if a.bag ~= b.bag then return a.bag < b.bag end
    return a.slot < b.slot
end

local function byName(a, b)
    if a.name ~= b.name then return a.name < b.name end
    return (a.dest or '') < (b.dest or '')
end

-- Fold entries with the same item and destination into one row.
--   { link, itemID, name, texture, quality, count, stacks, entries,
--     dest, source, ruleDest, ruleKind, ruleText }
local function foldRows(entries)
    local rows, index = {}, {}
    for _, e in ipairs(entries) do
        local key = e.link .. "\n" .. (e.dest or '')
        local row = index[key]
        if not row then
            row = {
                link = e.link, itemID = e.itemID, name = e.name, texture = e.texture, quality = e.quality,
                count = 0, stacks = 0, entries = {},
                dest = e.dest, source = e.source,
                ruleDest = e.ruleDest, ruleKind = e.ruleKind, ruleText = e.ruleText,
            }
            index[key] = row
            rows[#rows + 1] = row
        end
        row.count = row.count + e.count
        row.stacks = row.stacks + 1
        row.entries[#row.entries + 1] = e
    end
    for _, row in ipairs(rows) do sort(row.entries, byBagSlot) end
    sort(rows, byName)
    return rows
end

local function byGroup(a, b)
    if a.noRecipient ~= b.noRecipient then return b.noRecipient end
    return a.name < b.name
end

local function finishGroup(group)
    group.rows = foldRows(group.entries)
    group.stacks = #group.entries
    return group
end

-- Returns the queue as a list of groups for a view:
--   "recipient" (default): one group per destination, plus one per recipient
--                          that only gets gold. Groups carry mails and postage.
--   "item":                one group per item.
--   "none":                a single group with every row.
-- Group: { key, name, dest, noRecipient, entries, rows, stacks, mails, postage, gold }
-- The group without a recipient is last; its mails and postage are 0.
function M.groups(view, entries)
    entries = entries or M.entries()
    local perMail = M.perMail()
    local groups, index = {}, {}
    local function groupFor(key, name)
        local group = index[key]
        if not group then
            group = { key = key, name = name, entries = {}, noRecipient = false, mails = 0, postage = 0, gold = 0 }
            index[key] = group
            groups[#groups + 1] = group
        end
        return group
    end

    if view == "none" then
        local group = groupFor("all", "")
        for _, e in ipairs(entries) do group.entries[#group.entries + 1] = e end
        finishGroup(group)
        return groups
    end

    if view == "item" then
        for _, e in ipairs(entries) do
            local group = groupFor(e.link, e.name)
            group.link, group.itemID, group.texture, group.quality = e.link, e.itemID, e.texture, e.quality
            group.entries[#group.entries + 1] = e
        end
        for _, group in ipairs(groups) do finishGroup(group) end
        sort(groups, byGroup)
        return groups
    end

    for _, e in ipairs(entries) do
        local group
        if e.dest then
            group = groupFor("d:" .. e.dest:lower(), e.dest)
            group.dest = e.dest
        else
            group = groupFor("none", "")
            group.noRecipient = true
        end
        group.entries[#group.entries + 1] = e
    end
    for dest, copper in pairs(S.goldQueue) do
        local group = groupFor("d:" .. dest:lower(), dest)
        group.dest = dest
        group.gold = group.gold + copper
    end
    for _, group in ipairs(groups) do
        finishGroup(group)
        if group.dest then
            group.mails = max(ceil(group.stacks / perMail), group.gold > 0 and 1 or 0)
            group.postage = postageFor(group.stacks, group.mails)
        end
    end
    sort(groups, byGroup)
    return groups
end

-- Totals for the footer:
--   { stacks, sendable, noRecipient, mails, recipients, postage, gold }
function M.totals(entries)
    local groups = M.groups("recipient", entries)
    local t = { stacks = 0, sendable = 0, noRecipient = 0, mails = 0, recipients = 0, postage = 0, gold = 0 }
    for _, group in ipairs(groups) do
        t.stacks = t.stacks + group.stacks
        if group.dest then
            t.sendable = t.sendable + group.stacks
            t.mails = t.mails + group.mails
            t.recipients = t.recipients + 1
            t.postage = t.postage + group.postage
            t.gold = t.gold + group.gold
        else
            t.noRecipient = t.noRecipient + group.stacks
        end
    end
    return t
end

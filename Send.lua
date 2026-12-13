local addonName, ns = ...
local S = ns.state
local mod, self, BulkMail = BulkMail, BulkMail, BulkMail

local LibStub = LibStub
local L        = LibStub("AceLocale-3.0"):GetLocale("BulkMail", false)
local abacus   = LibStub("LibAbacus-3.0")
local SUFFIX_CHAR = "\32"
local _G = _G
local strmatch = string.match
local fmt = string.format
local sort = table.sort
local ClickSendMailItemButton = ClickSendMailItemButton
local GetSendMailItem = GetSendMailItem
local GetSendMailItemLink = GetSendMailItemLink
local HasSendMailItem = HasSendMailItem
local ATTACHMENTS_MAX_SEND = ATTACHMENTS_MAX_SEND
local MoneyInputFrame_GetCopper = MoneyInputFrame_GetCopper
local MoneyInputFrame_SetCopper = MoneyInputFrame_SetCopper
local CursorHasItem = CursorHasItem
local ClearCursor = ClearCursor
local GetMoney = GetMoney
local SendMailMailButton = SendMailMailButton
local SendMailMoney = SendMailMoney
local SendMailNameEditBox = SendMailNameEditBox
local SendMailSendMoneyButton = SendMailSendMoneyButton
local SendMailCODButton = SendMailCODButton
local SendMailSubjectEditBox = SendMailSubjectEditBox
local ipairs = ipairs
local pairs = pairs
local max = math.max

local GetItemInfo = ns.GetItemInfo
local GetContainerItemInfo = ns.GetContainerItemInfo
local GetContainerItemLink = ns.GetContainerItemLink
local PickupContainerItem = ns.PickupContainerItem
local firstSendMailItemSlot = ns.firstSendMailItemSlot
local linkToId = ns.linkToId
local rulesCacheDest = ns.rulesCacheDest
local sendCache = ns.sendCache
local sendCacheRemove = ns.sendCacheRemove
local updateSendCost = ns.updateSendCost
local model = ns.model

--[[----------------------------------------------------------------------------
Send engine

A send is a run: a list of jobs, one job per mail, sent one at a time. The next
job starts when the server confirms the previous mail and the attachment slots
are empty again. S.sendRun holds the run while one is going.

S.sendDest is not touched during a run (the name box hook leaves it alone while
the cache is locked), so it keeps the player's To: text and the queue model
stays right while the name box shows each mail's recipient.
------------------------------------------------------------------------------]]

local POSTAGE = 30  -- copper per attachment; a mail without attachments costs the same
local SLOT_CLEAR_DELAY = 0.1
local SLOT_CLEAR_MAX_TRIES = 50  -- about 5 seconds

local suffix = SUFFIX_CHAR  -- for ensuring subject uniqueness to help BMI's "selected item" features

local Send = {}
ns.send = Send

local function byRecipientThenItem(a, b)
    if a.name ~= b.name then return a.name < b.name end
    if a.bag ~= b.bag then return a.bag < b.bag end
    return a.slot < b.slot
end

-- Turn queue entries and gold into jobs.
--   entries: model entries; those without a destination are left out
--   gold:    { [recipient] = copper } or nil
--   cod:     copper asked per item mail, or nil
-- Returns the jobs and the number of entries without a recipient.
-- Job: { dest, slots = { entry, ... }, gold, queuedGold }
-- Recipients that get gold come first, so the confirmations for money come up
-- front. Gold rides on the first mail to its recipient; with COD, or without
-- items for that recipient, it is a mail of its own.
function Send.plan(entries, gold, cod)
    local byDest, order, noRecipient = {}, {}, 0
    local function recipient(name)
        local key = name:lower()
        local r = byDest[key]
        if not r then
            r = { dest = name, key = key, entries = {}, gold = 0 }
            byDest[key] = r
            order[#order + 1] = r
        end
        return r
    end
    for _, e in ipairs(entries) do
        if e.dest and e.dest ~= '' then
            local r = recipient(e.dest)
            r.entries[#r.entries + 1] = e
        else
            noRecipient = noRecipient + 1
        end
    end
    for name, copper in pairs(gold or {}) do
        if copper > 0 then
            local r = recipient(name)
            r.gold = r.gold + copper
        end
    end
    sort(order, function(a, b)
        if (a.gold > 0) ~= (b.gold > 0) then return a.gold > 0 end
        return a.key < b.key
    end)

    local perMail = model.perMail()
    local jobs = {}
    for _, r in ipairs(order) do
        sort(r.entries, byRecipientThenItem)
        local goldLeft = r.gold > 0 and r.gold or nil
        if goldLeft and (cod or #r.entries == 0) then
            jobs[#jobs + 1] = { dest = r.dest, slots = {}, gold = goldLeft, queuedGold = goldLeft }
            goldLeft = nil
        end
        for i = 1, #r.entries, perMail do
            local job = { dest = r.dest, slots = {}, gold = goldLeft, queuedGold = goldLeft }
            goldLeft = nil
            for j = i, i + perMail - 1 do
                job.slots[#job.slots + 1] = r.entries[j]
            end
            jobs[#jobs + 1] = job
        end
    end
    return jobs, noRecipient
end

-- What the Blizzard send frame asks for: COD, a typed subject, typed money.
function Send.frameOptions()
    local copper = MoneyInputFrame_GetCopper(SendMailMoney) or 0
    local cod = SendMailCODButton:GetChecked() and copper > 0 and copper or nil
    local money = not cod and SendMailSendMoneyButton:GetChecked() and copper > 0 and copper or nil
    -- Keep a subject the player typed; otherwise each mail gets a subject
    -- named after its own items.
    local subject = SendMailSubjectEditBox:GetText()
    if subject == '' or subject == SendMailFrame.previousItem then
        subject = nil
    end
    return { cod = cod, money = money, subject = subject }
end

local function clickSend()
    _G.this = SendMailMailButton
    return mod.hooks[SendMailMailButton].OnClick(SendMailMailButton)
end

-- Drop queue slots whose item is gone (mailed from the attachment slots).
local function purgeEmpty()
    for bag, slots in pairs(sendCache) do
        for slot in pairs(slots) do
            if not GetContainerItemLink(bag, slot) then
                sendCacheRemove(bag, slot, true)
            end
        end
    end
end

-- Put the attachments of a mail that was not sent back in the bags.
local function returnAttachments()
    for i = 1, ATTACHMENTS_MAX_SEND do
        if HasSendMailItem(i) then ClickSendMailItemButton(i, true) end
    end
end

-- End the run: unlock the queue and give the To: field back to the player.
-- What was not sent stays queued.
local function finishRun()
    local run = S.sendRun
    if not run then return end
    local completed = run.index >= #run.jobs
    mod:StopBulkSend()
    purgeEmpty()
    if not completed then
        -- Don't leave the unsent mail's gold or subject behind: the next
        -- send would take them for something the player typed.
        if run.goldInFrame then
            MoneyInputFrame_SetCopper(SendMailMoney, 0)
        end
        if run.wroteSubject then
            SendMailSubjectEditBox:SetText(run.subject or '')
        end
    end
    local to = S.sendDest or ''
    if SendMailNameEditBox:GetText() ~= to then
        SendMailNameEditBox:SetText(to)
    end
    updateSendCost()
    SendMailFrame_CanSend()
    mod:RefreshSendQueueGUI()
end

local runNext

-- Attach the job's stacks. A slot is skipped when it no longer holds the item
-- it was planned with, or when the item is locked.
local function attach(job)
    job.sent = {}
    local itemName, firstID, firstStack, totalCount
    local sameItem = true
    for _, e in ipairs(job.slots) do
        local link = GetContainerItemLink(e.bag, e.slot)
        local _, stack, locked = GetContainerItemInfo(e.bag, e.slot)
        if link and not locked and linkToId(link) == e.itemID then
            local index = #job.sent + 1
            PickupContainerItem(e.bag, e.slot)
            ClickSendMailItemButton(index)
            if CursorHasItem() then
                ClearCursor()  -- the mail didn't take it
            else
                stack = stack or 1
                job.sent[index] = e
                if index == 1 then
                    itemName = GetItemInfo(link) or strmatch(link, "%[(.-)%]")
                    firstID, firstStack, totalCount = e.itemID, stack, stack
                elseif e.itemID == firstID then
                    totalCount = totalCount + stack
                else
                    sameItem = false
                end
            end
        end
    end
    -- Name the mail after the first item, like Blizzard does. When every
    -- attachment is the same item, show the total count across stacks.
    local count = sameItem and totalCount or firstStack
    return itemName and (count and count > 1 and fmt("%s (%d)", itemName, count) or itemName)
end

function runNext()
    local run = S.sendRun
    if not run then return end
    if run.cancelled or run.index >= #run.jobs then
        return finishRun()
    end
    local job = run.jobs[run.index + 1]
    if job.attached then
        -- what the player put in the mail themselves goes out as it is
        if not firstSendMailItemSlot() then
            run.index = run.index + 1
            return runNext()
        end
    else
        local itemSubject = attach(job)
        if #job.sent == 0 and not job.gold then
            -- nothing left of this mail; an empty send would never be answered
            run.index = run.index + 1
            return runNext()
        end
        local subject = run.subject or itemSubject or (job.gold and abacus:FormatMoneyFull(job.gold)) or ''
        SendMailSubjectEditBox:SetText(subject .. suffix)
        run.wroteSubject = true
        if job.gold then
            SendMailSendMoneyButton:SetChecked(true)
            SendMailCODButton:SetChecked(false)
            MoneyInputFrame_SetCopper(SendMailMoney, job.gold)
        elseif run.cod and #job.sent > 0 then
            SendMailSendMoneyButton:SetChecked(false)
            SendMailCODButton:SetChecked(true)
            MoneyInputFrame_SetCopper(SendMailMoney, run.cod)
        else
            MoneyInputFrame_SetCopper(SendMailMoney, 0)
        end
        run.goldInFrame = job.gold ~= nil
    end
    SendMailNameEditBox:SetText(job.dest)
    if #suffix > 10 then suffix = SUFFIX_CHAR else suffix = suffix .. SUFFIX_CHAR end
    run.inFlight = job
    mod:RefreshSendQueueGUI()
    return clickSend()
end

-- Ask once per recipient that is not one of the player's characters, then
-- start sending.
local function confirmFrom(run, i)
    if S.sendRun ~= run then return end  -- stopped while the question was up
    for k = i, #run.dests do
        if not mod:CheckRecipient(run.dests[k], function() confirmFrom(run, k + 1) end, function()
                    if S.sendRun == run then finishRun() end
                end) then
            return
        end
    end
    return runNext()
end

-- Start a run.
--   entries: model entries to send; nil for the whole queue
--   gold:    { [recipient] = copper }; nil for all queued gold, false for none
--   opts:    { cod, money, subject } as Send.frameOptions() returns them
-- Items already in the attachment slots go out first, as their own mail.
-- Returns true when a run was started.
function Send.start(entries, gold, opts)
    if S.sendRun then return false end
    opts = opts or {}
    entries = entries or model.entries()
    if gold == nil then gold = S.goldQueue end
    local jobs, noRecipient = Send.plan(entries, gold or nil, opts.cod)

    local attachedSlot = firstSendMailItemSlot()
    if attachedSlot then
        local to = S.sendDest
        local dest = to and to ~= '' and to or rulesCacheDest(GetSendMailItemLink(attachedSlot)) or mod.db.char.defaultDestination
        if not dest or dest == '' then
            -- The player's own mail has nowhere to go. Don't start: the queue
            -- would be attached on top of it.
            mod:Print(L["No default destination set."])
            mod:Print(L["Enter a name in the To: field or set a default destination with |cff00ffaa/bulkmail defaultdest|r."])
            S.cacheLock = false
            return false
        else
            table.insert(jobs, 1, { dest = dest, slots = {}, attached = true })
        end
    elseif opts.money and jobs[1] then
        -- money typed in the send frame goes with the first mail, as before
        jobs[1].gold = (jobs[1].gold or 0) + opts.money
    end

    if noRecipient > 0 then
        mod:Print(L["No default destination set."])
        mod:Print(L["Enter a name in the To: field or set a default destination with |cff00ffaa/bulkmail defaultdest|r."])
    end
    if #jobs == 0 then
        S.cacheLock = false
        return false
    end

    local cost, dests, seen = 0, {}, {}
    for _, job in ipairs(jobs) do
        cost = cost + max(#job.slots, 1) * POSTAGE + (job.gold or 0)
        local key = job.dest:lower()
        if not seen[key] then
            seen[key] = true
            dests[#dests + 1] = job.dest
        end
    end
    if cost > GetMoney() then
        mod:Print(L["Not enough money for the postage and the gold to send."])
        S.cacheLock = false
        return false
    end

    local run = { jobs = jobs, dests = dests, index = 0, cod = opts.cod, subject = opts.subject }
    S.sendRun = run
    S.cacheLock = true
    mod._sendingBulk = true
    confirmFrom(run, 1)
    return true
end

-- Stop after the mail that is on its way. Without one, stop now.
function Send.cancel()
    local run = S.sendRun
    if not run then return end
    run.cancelled = true
    if not run.inFlight and not mod._slotClearTimer then
        finishRun()
    end
end

-- Returns the number of the mail being sent, the number of mails in the run
-- and the recipient, or nil when nothing is being sent.
function Send.progress()
    local run = S.sendRun
    if not run then return end
    local job = run.jobs[run.index + 1] or run.jobs[#run.jobs]
    return math.min(run.index + 1, #run.jobs), #run.jobs, job.dest
end

-- Send the whole queue and all queued gold.
function mod:SendQueue()
    return Send.start(nil, nil, Send.frameOptions())
end

-- Send only what goes to one recipient, with the gold queued for them.
function mod:SendRecipient(dest)
    if not dest or dest == '' then return false end
    local key = dest:lower()
    local entries, gold = {}, {}
    for _, e in ipairs(model.entries()) do
        if e.dest and e.dest:lower() == key then entries[#entries + 1] = e end
    end
    for name, copper in pairs(S.goldQueue) do
        if name:lower() == key then gold[name] = copper end
    end
    local opts = Send.frameOptions()
    opts.money = nil
    return Send.start(entries, gold, opts)
end

function mod:CancelSend()
    return Send.cancel()
end

-- Clear every trace of a run without touching the queue or the send frame.
function mod:StopBulkSend()
    if self._slotClearTimer then
        self:CancelTimer(self._slotClearTimer)
        self._slotClearTimer = nil
    end
    S.sendRun = nil
    S.cacheLock = false
    self._sendingBulk = false
end

--[[----------------------------------------------------------------------------
Events
------------------------------------------------------------------------------]]
function mod:MAIL_SEND_SUCCESS()
    local run = S.sendRun
    if not run or not run.inFlight then return end
    local job = run.inFlight
    run.inFlight = nil
    run.index = run.index + 1
    for _, e in ipairs(job.sent or {}) do
        sendCacheRemove(e.bag, e.slot, true)
    end
    if job.queuedGold then
        model.setGold(job.dest, nil)
    end
    self:RefreshSendQueueGUI()
    -- The client can report success before the attachment slots are
    -- emptied. Sending then would mail the stale items again, so wait
    -- until every slot is clear before loading the next mail.
    self._slotClearTries = 0
    self:ScheduleSlotClearCheck()
end

function mod:ScheduleSlotClearCheck()
    if self._slotClearTimer then
        self:CancelTimer(self._slotClearTimer)
    end
    self._slotClearTimer = self:ScheduleTimer("ContinueBulkSend", SLOT_CLEAR_DELAY)
end

function mod:ContinueBulkSend()
    self._slotClearTimer = nil
    if not S.sendRun then return end
    if firstSendMailItemSlot() then
        self._slotClearTries = (self._slotClearTries or 0) + 1
        if self._slotClearTries >= SLOT_CLEAR_MAX_TRIES then
            self:Print(L["The mail attachment slots did not clear. Close and reopen the mailbox before retrying."])
            finishRun()
            return
        end
        return self:ScheduleSlotClearCheck()
    end
    purgeEmpty()
    return runNext()
end

-- A mail of the run was refused or its gold confirmation was cancelled: stop,
-- take the mail's items back out, and keep the rest of the queue.
local function runFailed()
    local run = S.sendRun
    if not run or not run.inFlight then return false end
    local job = run.inFlight
    run.inFlight = nil
    if not job.attached then returnAttachments() end
    finishRun()
    return true
end

function mod:SECURE_TRANSFER_CANCEL()
    if runFailed() then
        self:Print(L["Send cancelled."])
    end
end

function mod:MAIL_FAILED()
    runFailed()
end

-- Send the container slot's item immediately to its autosend destination
-- (or the default destination if no destination specified).
-- This can be done whenever the mailbox is open, and is run when the user
-- Ctrl-Shift-LeftClicks an item in his bag.
function mod:QuickSend(bag, slot)
    if S.sendRun then return end  -- the send frame is busy
    bag, slot = slot and bag or bag:GetParent():GetID(), slot or bag:GetID()  -- convert to (bag, slot) if called as (frame)
    if bag and slot then
        PickupContainerItem(bag, slot)
        ClickSendMailItemButton()
        if GetSendMailItem(1) then
            local dest = SendMailNameEditBox:GetText()
            if dest == '' then
                SendMailNameEditBox:SetText(rulesCacheDest(GetSendMailItemLink(1)) or self.db.char.defaultDestination or '')
            end
            if SendMailNameEditBox:GetText() ~= '' then
                local function send()
                    _G.this = SendMailMailButton
                    return self.hooks[SendMailMailButton].OnClick(SendMailMailButton)
                end
                if not self:CheckRecipient(SendMailNameEditBox:GetText(), send) then return end
                return send()
            elseif not self.db.char.defaultDestination then
                self:Print(L["No default destination set."])
                self:Print(L["Enter a name in the To: field or set a default destination with |cff00ffaa/bulkmail defaultdest|r."])
            end
        end
    else
        self:Print(L["Cannot determine the item clicked."])
    end
end

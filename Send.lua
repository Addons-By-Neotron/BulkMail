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

-- What the send engine did, newest last. Kept for the session; the modern
-- window shows it.
local LOG_MAX = 200
local log = {}
Send.log = log
local function logAdd(kind, text)
    local entry = { kind = kind, text = text, time = date("%H:%M:%S") }
    log[#log + 1] = entry
    if #log > LOG_MAX then table.remove(log, 1) end
    return entry
end

-- Own characters on other realms, learned from a refused mail: bare name
-- (lower case) -> "Name-Realm". Used directly for the rest of the session.
local resolved = {}

-- A failure logged without the game's reason: { entry, dest, time }
local lateReason

local function mailTo(job)
    return job.mailTo or resolved[job.dest:lower()] or job.dest
end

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
    if run.started then
        if run.cancelled and not completed then logAdd("warn", L["Cancelled."]) end
        local failed = run.failed or 0
        logAdd(failed > 0 and "warn" or "info", fmt(L["Done: %d sent, %d not sent."], run.sent or 0, failed))
        Send.lastFailed = failed
    end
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
local runFailed

-- A sent mail is answered by MAIL_SEND_SUCCESS or MAIL_FAILED. When neither
-- comes (and Blizzard is not asking the player to confirm), stop instead of
-- showing "Sending" forever.
local ANSWER_TIMEOUT = 15

local function stopWatchdog()
    if mod._sendWatchdog then
        mod:CancelTimer(mod._sendWatchdog)
        mod._sendWatchdog = nil
    end
end

local function startWatchdog()
    stopWatchdog()
    mod._sendWatchdog = mod:ScheduleTimer("SendAnswerTimeout", ANSWER_TIMEOUT)
end

function mod:SendAnswerTimeout()
    self._sendWatchdog = nil
    local run = S.sendRun
    if not run or not run.inFlight or run.confirming then return end
    local dest = run.inFlight.dest
    if runFailed() then
        local text = fmt(L["No answer from the mail server for the mail to %s. Sending stopped; the rest stays queued."], dest)
        logAdd("fail", text)
        self:Print(text)
    end
end

-- Blizzard asks before money (or items) go to a character it does not know.
-- Its Cancel button raises no event, so watch the dialog itself: hidden
-- without the mail having been confirmed means the player said no.
local confirmHooked
local function hookConfirmDialog()
    if confirmHooked or not SecureTransferDialog then return end
    confirmHooked = true
    if C_SecureTransfer and C_SecureTransfer.SendMail then
        hooksecurefunc(C_SecureTransfer, "SendMail", function()
            local run = S.sendRun
            if run and run.confirming then run.confirmAccepted = true end
        end)
    end
    SecureTransferDialog:HookScript("OnHide", function()
        local run = S.sendRun
        if not run or not run.inFlight or not run.confirming then return end
        run.confirming = nil
        if run.confirmAccepted then
            startWatchdog()
        else
            mod:SECURE_TRANSFER_CANCEL()
        end
    end)
end

function mod:SECURE_TRANSFER_CONFIRM_SEND_MAIL()
    local run = S.sendRun
    if not run or not run.inFlight then return end
    hookConfirmDialog()
    if confirmHooked then
        run.confirming, run.confirmAccepted = true, nil
        stopWatchdog()
    end
end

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
    if job.skip then
        -- an earlier mail to this recipient was not sent
        run.index = run.index + 1
        return runNext()
    end
    if not run.started then
        run.started = true
        logAdd("info", fmt(L["Sending %d mails to %d characters."], #run.jobs, #run.dests))
    end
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
    SendMailNameEditBox:SetText(mailTo(job))
    if #suffix > 10 then suffix = SUFFIX_CHAR else suffix = suffix .. SUFFIX_CHAR end
    run.inFlight = job
    run.confirming, run.confirmAccepted = nil, nil
    run.lastError = nil  -- the game's red error text for this mail
    lateReason = nil
    mod:RefreshSendQueueGUI()
    startWatchdog()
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
    if gold == nil then gold = model.effectiveGold(entries) end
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
    if run.inFlight and run.confirming and SecureTransferDialog then
        -- Blizzard's question is still up: closing it cancels that mail
        SecureTransferDialog:Hide()
    elseif not run.inFlight and not mod._slotClearTimer then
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
    for name, copper in pairs(model.effectiveGold()) do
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
    stopWatchdog()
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
    stopWatchdog()
    run.index = run.index + 1
    run.sent = (run.sent or 0) + 1
    do
        local what = {}
        local stacks = job.sent and #job.sent or 0
        if job.attached then what[#what + 1] = L["your own attachments"] end
        if stacks > 0 then what[#what + 1] = fmt(stacks == 1 and L["%d stack"] or L["%d stacks"], stacks) end
        if job.gold then what[#what + 1] = abacus:FormatMoneyFull(job.gold, true) end
        logAdd("ok", fmt(L["Sent to %s: %s"], mailTo(job), table.concat(what, ", ")))
    end
    if job.mailTo then resolved[job.dest:lower()] = job.mailTo end
    for _, e in ipairs(job.sent or {}) do
        sendCacheRemove(e.bag, e.slot, true)
    end
    if job.queuedGold then
        model.setGold(job.dest, nil)
        -- the gold rule has done its work for this visit
        local rule = self.db.char.goldRule
        if rule and rule.dest and rule.dest:lower() == job.dest:lower() then
            model.skipGoldRule(true)
        end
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

-- The mail that is on its way was refused, or the player declined Blizzard's
-- confirmation. Its items go back to the bags and stay queued, the other
-- mails for that recipient are skipped, and the run goes on with the next
-- recipient. A refused bare name that is one of the player's own characters
-- on another realm is tried once more as Name-Realm.
local function mailNotSent(why, declined)
    local run = S.sendRun
    local job = run and run.inFlight
    if not job then return false end
    local known = why ~= nil
    why = why or L["refused by the mail server"]
    if job.attached then
        -- the player's own mail: leave it in the frame for them to fix
        logAdd("fail", fmt(L["Not sent to %s: %s"], mailTo(job), why))
        mod:Print(fmt(L["The mail to %s was not sent (%s). Sending stopped."], mailTo(job), why))
        run.failed = (run.failed or 0) + 1
        run.inFlight = nil
        finishRun()
        return true
    end
    run.inFlight = nil
    stopWatchdog()
    returnAttachments()
    MoneyInputFrame_SetCopper(SendMailMoney, 0)
    run.goldInFrame = nil
    if run.wroteSubject then SendMailSubjectEditBox:SetText(run.subject or '') end

    local elsewhere = not declined and not job.mailTo and not resolved[job.dest:lower()]
        and ns.ownCharacterElsewhere and ns.ownCharacterElsewhere(job.dest)
    if elsewhere then
        logAdd("warn", fmt(L["%s was not found on this realm. Trying your character %s."], job.dest, elsewhere))
        job.mailTo = elsewhere
        for i = run.index + 2, #run.jobs do
            local other = run.jobs[i]
            if other.dest:lower() == job.dest:lower() then other.mailTo = elsewhere end
        end
    else
        local entry = logAdd("fail", fmt(L["Not sent to %s: %s"], mailTo(job), why))
        if not known then lateReason = { entry = entry, dest = mailTo(job), time = GetTime() } end
        mod:Print(fmt(L["The mail to %s was not sent (%s). It stays queued; sending goes on with the next recipient."], mailTo(job), why))
        run.failed = (run.failed or 0) + 1
        local key = job.dest:lower()
        resolved[key] = nil  -- whatever we learned about this name no longer holds
        for i = run.index + 1, #run.jobs do
            local other = run.jobs[i]
            if other.dest:lower() == key then other.skip = true end
        end
    end
    -- returned items have to leave the attachment slots before the next mail
    mod._slotClearTries = 0
    mod:ScheduleSlotClearCheck()
    return true
end

-- Stop the whole run: take the mail's items back out, keep the queue.
function runFailed()
    local run = S.sendRun
    if not run or not run.inFlight then return false end
    local job = run.inFlight
    run.inFlight = nil
    if not job.attached then returnAttachments() end
    finishRun()
    return true
end

function mod:SECURE_TRANSFER_CANCEL()
    mailNotSent(L["you declined the confirmation"], true)
end

function mod:MAIL_FAILED()
    local run = S.sendRun
    mailNotSent(run and run.lastError)
end

-- The game's red text says why a mail was refused. It can arrive before or
-- just after MAIL_FAILED, so a failure without a reason is completed here.
function mod:UI_ERROR_MESSAGE(_, a, b)
    local message = type(b) == "string" and b or type(a) == "string" and a
    if not message or message == "" then return end
    local run = S.sendRun
    if run and run.inFlight then
        run.lastError = message
    elseif lateReason and GetTime() - lateReason.time < 1 then
        lateReason.entry.text = fmt(L["Not sent to %s: %s"], lateReason.dest, message)
        self:Print(fmt(L["Mail to %s: %s"], lateReason.dest, message))
        lateReason = nil
        self:RefreshSendQueueGUI()
    end
end
mod.UI_INFO_MESSAGE = mod.UI_ERROR_MESSAGE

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

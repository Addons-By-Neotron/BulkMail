local addonName, ns = ...
local S = ns.state
local mod, self, BulkMail = BulkMail, BulkMail, BulkMail

local LibStub = LibStub
local L = LibStub("AceLocale-3.0"):GetLocale("BulkMail", false)
local MagicUtil = LibStub("LibMagicUtil-1.0")

local fmt = string.format
local ipairs = ipairs
local pairs = pairs
local tonumber = tonumber
local floor = math.floor
local max = math.max
local GetMoney = GetMoney
local GetCoinTextureString = GetCoinTextureString or (C_CurrencyInfo and C_CurrencyInfo.GetCoinTextureString)
local SendMailNameEditBox = SendMailNameEditBox

local model = ns.model
local send = ns.send
local updateSendCost = ns.updateSendCost
local sendCacheBuild = ns.sendCacheBuild
local sendCacheClearByUser = ns.sendCacheClearByUser
local sendCacheRemoveByUser = ns.sendCacheRemoveByUser
local legacyUI = ns.legacyUI

--[[----------------------------------------------------------------------------
Modern send queue window

A docked (or free) window with a scrolling list of what is queued, grouped by
recipient, by item, or flat. Everything it shows comes from the queue model
(QueueModel.lua) and every send goes through the send engine (Send.lua), both
shared with the classic queue. No keyboard capture anywhere.

Active when db.profile.uiStyle == "modern"; the Show/Hide/Refresh methods at
the bottom dispatch between this window and the classic one.

List rows hold no edit boxes: the list is rebuilt on every change, which would
drop focus and text. To:, search and the gold fields live in the fixed toolbar
and footer.
------------------------------------------------------------------------------]]

local ROW_H = 22
local INDENT = 16
local FRAME_W = 560
local MIN_W, MIN_H = 500, 340
local minW = MIN_W -- raised in createFrame so translated text fits
local BTN_W = 58   -- row button width; widened to fit the translated labels in createFrame
local GOLD_ICON = "Interface\\MoneyFrame\\UI-GoldIcon"

local frame, scrollBox
local collapsed = {}  -- group key -> true (session only)
local expanded = {}   -- row key -> true (session only)
local filterText = ""
local showLog  -- the list shows the send log instead of the queue
local lastTotals  -- totals of the last list build, for the gold line
local refreshPending

local function profile() return mod.db.profile end

local function color(text, c)
    return "|cff" .. c .. text .. "|r"
end

local function moneyText(copper)
    return GetCoinTextureString(copper or 0)
end

local PLURAL = {
    stack = { L["%d stack"], L["%d stacks"] },
    mail = { L["%d mail"], L["%d mails"] },
    character = { L["%d character"], L["%d characters"] },
}

local function count(n, what)
    return fmt(PLURAL[what][n == 1 and 1 or 2], n)
end

--[[----------------------------------------------------------------------------
Rows
------------------------------------------------------------------------------]]

local function sourceText(row)
    if row.source == "to" then
        return L["To: field"]
    elseif row.source == "default" then
        return L["Default destination"]
    elseif row.source == "rule" then
        if row.ruleKind == "item" then return L["Item rule"] end
        return row.ruleText or L["Item rule"]
    end
    return ""
end

local function matchesFilter(e)
    if filterText == "" then return true end
    return (e.name or ""):lower():find(filterText, 1, true) ~= nil
        or (e.dest or ""):lower():find(filterText, 1, true) ~= nil
end

local function addItemRows(rows, group, view)
    for _, row in ipairs(group.rows) do
        local key = group.key .. "\n" .. row.link .. "\n" .. (row.dest or "")
        local open = row.stacks > 1 and expanded[key]
        rows[#rows + 1] = { kind = "item", row = row, key = key, view = view, open = open, indent = view ~= "none" }
        if open then
            for _, e in ipairs(row.entries) do
                rows[#rows + 1] = { kind = "stack", entry = e, view = view, indent = view ~= "none" }
            end
        end
    end
end

-- Builds the flat list of rows the scroll box shows, and returns it with the
-- totals for the footer.
local function buildRows()
    local view = profile().sendView or "recipient"
    local all = model.entries()
    local totals = model.totals(all)
    if showLog then
        -- newest first
        local rows = {}
        for i = #send.log, 1, -1 do
            rows[#rows + 1] = { kind = "log", entry = send.log[i] }
        end
        return rows, totals
    end
    local entries = all
    if filterText ~= "" then
        entries = {}
        for _, e in ipairs(all) do
            if matchesFilter(e) then entries[#entries + 1] = e end
        end
    end

    local rows = {}
    local to = S.sendDest
    if to and to ~= "" then
        rows[#rows + 1] = { kind = "banner", text = fmt(L["Everything goes to %s. AutoSend rules only decide what is added."], color(to, "00d2ff")) }
    end

    local groups = model.groups(view, entries)
    if view ~= "recipient" then
        -- gold has no item group: list it first
        local gold, ruleDest = model.effectiveGold(all)
        for dest, copper in pairs(gold) do
            rows[#rows + 1] = { kind = "gold", dest = dest, copper = copper, fromRule = dest == ruleDest, showDest = true }
        end
    end
    for _, group in ipairs(groups) do
        if view == "none" then
            addItemRows(rows, group, view)
        elseif view == "recipient" and group.stacks == 0 and group.gold == 0 then
            -- nothing left of this group after filtering
        else
            rows[#rows + 1] = { kind = "group", group = group, view = view }
            if not collapsed[group.key] then
                if view == "recipient" and group.gold > 0 then
                    rows[#rows + 1] = { kind = "gold", dest = group.dest, copper = group.gold, fromRule = group.goldFromRule, indent = true }
                end
                addItemRows(rows, group, view)
            end
        end
    end
    return rows, totals
end

local function entriesOf(data)
    if data.kind == "stack" then return { data.entry } end
    if data.kind == "item" then return data.row.entries end
    if data.kind == "group" then return data.group.entries end
end

local function removeGold(dest, fromRule)
    if S.sendRun then
        mod:Print(L["The queue can't be changed while mail is being sent."])
        return
    end
    if fromRule then
        model.skipGoldRule(true)
    else
        model.setGold(dest, nil)
    end
    mod:RefreshSendQueueGUI()
    SendMailFrame_CanSend()
end

local function removeRow(data)
    if data.kind == "gold" then
        return removeGold(data.dest, data.fromRule)
    end
    if data.kind == "group" and data.group.gold and data.group.gold > 0 then
        if S.sendRun then
            mod:Print(L["The queue can't be changed while mail is being sent."])
            return
        end
        if data.group.goldFromRule then model.skipGoldRule(true) else model.setGold(data.group.dest, nil) end
    end
    sendCacheRemoveByUser(entriesOf(data))
end

-- Put the To: text into Blizzard's name box before a send reads it.
local function commitTo()
    local box = frame and frame.toBox
    if not box then return end
    local text = box:GetText() or ""
    if SendMailNameEditBox:GetText() ~= text then
        mod._updatingRecipient = true
        SendMailNameEditBox:SetText(text)
        mod._updatingRecipient = nil
        S.sendDest = text
        sendCacheBuild(text)
    end
end

local function sendGroup(group)
    commitTo()
    mod:SendRecipient(group.dest)
end

local function sendAll()
    -- the same path as Blizzard's Send button and the classic queue
    mod:SendMailMailButton_OnClick()
end

local function askDefaultDestination()
    MagicUtil:ShowInputDialog({
        text = L["Send items without a recipient to this character:"],
        default = mod.db.char.defaultDestination or "",
        maxLetters = 64,
        onAccept = function(text)
            text = (text or ""):gsub("^%s+", ""):gsub("%s+$", "")
            mod.db.char.defaultDestination = text ~= "" and text or nil
            mod:RefreshSendQueueGUI()
        end,
    })
end

local function showButtonTooltip(b)
    if not b.tip then return end
    GameTooltip:SetOwner(b, "ANCHOR_TOP")
    GameTooltip:AddLine(b.tip, 1, 0.82, 0, true)
    GameTooltip:Show()
end

local function hideTooltip()
    GameTooltip:Hide()
end

local function rowOnEnter(row)
    local data = row.data
    if not data then return end
    local e = data.kind == "stack" and data.entry or data.kind == "item" and data.row.entries[1]
    if e then
        GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
        GameTooltip:SetBagItem(e.bag, e.slot)
        GameTooltip:Show()
    elseif data.kind == "gold" and data.fromRule then
        local rule = mod.db.char.goldRule
        GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
        GameTooltip:AddLine(L["Gold rule"], 1, 0.82, 0)
        GameTooltip:AddLine(fmt(L["Keep %s and send the rest to %s."], moneyText(rule and rule.keep or 0), data.dest), 1, 1, 1, true)
        GameTooltip:Show()
    end
end

local function rowOnClick(row)
    local data = row.data
    if not data or data.kind == "log" then return end
    if data.kind == "group" then
        collapsed[data.group.key] = not collapsed[data.group.key] or nil
        return mod:RefreshSendQueueGUI()
    end
    local modifier = IsAltKeyDown() or IsShiftKeyDown() or IsControlKeyDown()
    if data.kind == "item" and data.row.stacks > 1 and not modifier then
        expanded[data.key] = not expanded[data.key] or nil
        return mod:RefreshSendQueueGUI()
    end
    local e = data.kind == "stack" and data.entry or data.kind == "item" and data.row.entries[1]
    if e then legacyUI.onItemSelect(e.bag, e.slot) end
end

local function buttonOnClick(b)
    if b.onClick then b.onClick(b) end
end

local function createRow(row)
    row:SetHeight(ROW_H)
    row:RegisterForClicks("LeftButtonUp")
    row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")

    row.bg = row:CreateTexture(nil, "BACKGROUND")
    row.bg:SetAllPoints()

    row.arrow = row:CreateTexture(nil, "ARTWORK")
    row.arrow:SetSize(14, 14)

    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(18, 18)
    row.icon:SetPoint("LEFT", row.arrow, "RIGHT", 2, 0)

    row.buttons = {}
    local prev
    for i = 1, 2 do
        local b = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
        b:SetSize(BTN_W, 18)
        if prev then
            b:SetPoint("RIGHT", prev, "LEFT", -2, 0)
        else
            b:SetPoint("RIGHT", row, "RIGHT", -2, 0)
        end
        b:SetNormalFontObject("GameFontNormalSmall")
        b:SetHighlightFontObject("GameFontHighlightSmall")
        b:SetDisabledFontObject("GameFontDisableSmall")
        b:SetScript("OnClick", buttonOnClick)
        b:SetScript("OnEnter", showButtonTooltip)
        b:SetScript("OnLeave", hideTooltip)
        row.buttons[i] = b
        prev = b
    end

    row.info = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    row.info:SetPoint("RIGHT", row, "RIGHT", -(2 * (BTN_W + 2) + 8), 0)
    row.info:SetJustifyH("RIGHT")
    row.info:SetWordWrap(false)

    row.name = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    row.name:SetPoint("LEFT", row.icon, "RIGHT", 4, 0)
    row.name:SetPoint("RIGHT", row.info, "LEFT", -6, 0)
    row.name:SetJustifyH("LEFT")
    row.name:SetWordWrap(false)

    row:SetScript("OnClick", rowOnClick)
    row:SetScript("OnEnter", rowOnEnter)
    row:SetScript("OnLeave", hideTooltip)
    row.created = true
end

local function setButton(row, i, text, enabled, tip, onClick)
    local b = row.buttons[i]
    if not text then
        b:Hide()
        return
    end
    b:SetText(text)
    b.tip = tip
    b.onClick = onClick
    if enabled then b:Enable() else b:Disable() end
    b:Show()
end

local function setArrow(row, shown, open)
    if shown then
        row.arrow:SetTexture(open and "Interface\\Buttons\\UI-MinusButton-Up" or "Interface\\Buttons\\UI-PlusButton-Up")
        row.arrow:SetAlpha(1)
    else
        row.arrow:SetTexture(nil)
        row.arrow:SetAlpha(0)
    end
end

local function setIcon(row, texture)
    if texture then
        row.icon:SetTexture(texture)
        row.icon:SetWidth(18)
        row.icon:Show()
    else
        row.icon:SetTexture(nil)
        row.icon:SetWidth(1)
        row.icon:Hide()
    end
end

local LOG_COLOR = { ok = "80ff80", fail = "ff6060", warn = "ffd200", info = "ffffff" }

local function initRow(row, data)
    if not row.created then createRow(row) end
    row.data = data
    local busy = S.sendRun ~= nil
    row.arrow:ClearAllPoints()
    row.arrow:SetPoint("LEFT", row, "LEFT", 4 + (data.indent and INDENT or 0) + (data.kind == "stack" and INDENT or 0), 0)
    row.bg:SetColorTexture(0, 0, 0, 0)
    row.info:SetWidth(210)

    if data.kind == "log" then
        local e = data.entry
        setArrow(row, false)
        setIcon(row)
        row.name:SetText(color(e.text, LOG_COLOR[e.kind] or "ffffff"))
        row.info:SetText(color(e.time, "808080"))
        row.info:SetWidth(60)
        setButton(row, 1)
        setButton(row, 2)

    elseif data.kind == "banner" then
        setArrow(row, false)
        setIcon(row)
        row.bg:SetColorTexture(0, 0.5, 0.8, 0.18)
        row.name:SetText(data.text)
        row.info:SetText("")
        row.info:SetWidth(1)
        setButton(row, 1)
        setButton(row, 2)

    elseif data.kind == "group" then
        local g = data.group
        setArrow(row, true, not collapsed[g.key])
        row.bg:SetColorTexture(1, 1, 1, 0.06)
        if data.view == "item" then
            setIcon(row, g.texture)
            row.name:SetText(g.link or g.name)
            local total = 0
            for _, e in ipairs(g.entries) do total = total + e.count end
            row.info:SetText(fmt("x%d  %s", total, count(g.stacks, "stack")))
            setButton(row, 1, L["Remove"], not busy, L["Take this item out of the queue."], function() removeRow(data) end)
            setButton(row, 2)
        elseif g.noRecipient then
            setIcon(row)
            row.name:SetText(color(L["No recipient"], "ff4040"))
            row.info:SetText(color(fmt(L["%s won't be sent"], count(g.stacks, "stack")), "ff8080"))
            setButton(row, 1, L["Remove"], not busy, L["Take these items out of the queue."], function() removeRow(data) end)
            setButton(row, 2, L["Set..."], true, L["Set the default destination: where items without a rule are sent."], askDefaultDestination)
        else
            setIcon(row)
            local name = color(g.dest, (S.sendDest and S.sendDest ~= "") and "00d2ff" or "80ff80")
            if ns.isTrustedRecipient and not ns.isTrustedRecipient(g.dest) then
                name = name .. "  " .. color(L["other player"], "ffa040")
            end
            row.name:SetText(name)
            local parts = {}
            if g.stacks > 0 then parts[#parts + 1] = count(g.stacks, "stack") end
            parts[#parts + 1] = count(g.mails, "mail")
            if g.gold > 0 then parts[#parts + 1] = moneyText(g.gold) end
            row.info:SetText(table.concat(parts, "  "))
            setButton(row, 1, L["Remove"], not busy, L["Take everything for this character out of the queue."], function() removeRow(data) end)
            setButton(row, 2, L["Send"], not busy, fmt(L["Send only the mail for %s. Postage: %s"], g.dest, moneyText(g.postage)), function() sendGroup(g) end)
        end

    elseif data.kind == "gold" then
        setArrow(row, false)
        setIcon(row, GOLD_ICON)
        row.name:SetText(color(L["Gold"], "ffd200") .. "  " .. moneyText(data.copper))
        local info = data.fromRule and L["Gold rule"] or ""
        if data.showDest then
            info = color(data.dest, "80ff80") .. (info ~= "" and ("  " .. info) or "")
        end
        row.info:SetText(info)
        setButton(row, 1, L["Remove"], not busy, data.fromRule and L["Don't send the gold rule's gold this time."] or L["Don't send this gold."], function() removeRow(data) end)
        setButton(row, 2)

    else
        local item = data.kind == "item" and data.row or data.entry
        setArrow(row, data.kind == "item" and item.stacks > 1, data.open)
        setIcon(row, item.texture)
        row.name:SetText(item.link)
        if data.kind == "stack" then
            row.info:SetText(fmt("x%d  %s", item.count, fmt(L["bag %d, slot %d"], item.bag, item.slot)))
        else
            local qty = item.stacks > 1 and fmt("x%d  %s", item.count, count(item.stacks, "stack")) or fmt("x%d", item.count)
            local where
            if data.view == "recipient" then
                where = sourceText(item)
            elseif item.dest then
                where = color(item.dest, "80ff80")
            else
                where = color(L["No recipient"], "ff4040")
            end
            row.info:SetText(where ~= "" and (qty .. "  " .. where) or qty)
        end
        setButton(row, 1, L["Remove"], not busy, L["Take this out of the queue."], function() removeRow(data) end)
        setButton(row, 2)
    end
end

--[[----------------------------------------------------------------------------
Gold line
------------------------------------------------------------------------------]]

local function goldMode()
    return profile().sendGoldMode == "keep" and "keep" or "send"
end

-- The copper typed into the amount box, or nil.
local function moneyBoxes()
    local m = frame.goldMoney
    local name = m:GetName()
    return m.gold or _G[name .. "Gold"], m.silver or _G[name .. "Silver"], m.copper or _G[name .. "Copper"]
end

-- nil while all three boxes are empty, so "keep 0" has to be typed.
local function typedCopper()
    local g, s, c = moneyBoxes()
    local gt, st, ct = g:GetText() or "", s:GetText() or "", c:GetText() or ""
    if gt == "" and st == "" and ct == "" then return end
    return (tonumber(gt) or 0) * 10000 + (tonumber(st) or 0) * 100 + (tonumber(ct) or 0)
end

local function moneyHasFocus()
    local g, s, c = moneyBoxes()
    return g:HasFocus() or s:HasFocus() or c:HasFocus()
end

local function moneyClearFocus()
    local g, s, c = moneyBoxes()
    g:ClearFocus() s:ClearFocus() c:ClearFocus()
end

local function goldRecipient()
    local text = (frame.goldTo:GetText() or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if text ~= "" then return text end
    local to = S.sendDest
    if to and to ~= "" then return to end
    local default = mod.db.char.defaultDestination
    if default and default ~= "" then return default end
end

-- What Add would queue right now: recipient and copper, or nil and why not.
local function goldToAdd()
    local typed = typedCopper()
    if not typed then return nil, L["Enter an amount of gold."] end
    local dest = goldRecipient()
    if not dest then return nil, L["Gold needs a recipient: enter a name next to the amount."] end
    local amount = typed
    if goldMode() == "keep" then
        amount = GetMoney() - typed - (lastTotals and lastTotals.postage or 0) - 30 - model.goldTotal()
    end
    if amount <= 0 then return nil, L["There is no gold to send."] end
    return dest, amount
end

-- With Always ticked, the boxes are the rule: a different amount or recipient
-- there is a change to the rule, not a one-off. Returns the new keep amount
-- and recipient, or nil when the boxes match the rule (or no rule is on).
local function ruleChange()
    local rule = mod.db.char.goldRule
    if not rule or not rule.enabled or goldMode() ~= "keep" then return end
    local keep, dest = typedCopper(), goldRecipient()
    if not keep or not dest then return end
    if keep == (rule.keep or 0) and dest:lower() == (rule.dest or ""):lower() then return end
    return keep, dest
end

local function addGold()
    if S.sendRun then
        mod:Print(L["The queue can't be changed while mail is being sent."])
        return
    end
    local keep, ruleDest = ruleChange()
    if keep then
        local rule = mod.db.char.goldRule
        -- gold queued by hand for the old or new recipient would hide the rule
        model.setGold(rule.dest, nil)
        model.setGold(ruleDest, nil)
        rule.keep, rule.dest = keep, ruleDest
        model.skipGoldRule(false)
        moneyClearFocus()
        frame.goldTo:ClearFocus()
        mod:RefreshSendQueueGUI()
        SendMailFrame_CanSend()
        return
    end
    local dest, amount = goldToAdd()
    if not dest then
        mod:Print(amount)
        return
    end
    if amount + model.goldTotal() > GetMoney() then
        mod:Print(L["Not enough money for the postage and the gold to send."])
        return
    end
    model.setGold(dest, (S.goldQueue[dest] or 0) + amount)
    MoneyInputFrame_ResetMoney(frame.goldMoney)
    moneyClearFocus()
    mod:RefreshSendQueueGUI()
    SendMailFrame_CanSend()
end

-- "Always": keep the typed amount and send the rest to the recipient every
-- time the mailbox is opened.
local function setGoldRule(on)
    if not on then
        local rule = mod.db.char.goldRule
        if rule then rule.enabled = false end
    else
        if goldMode() ~= "keep" then
            -- the typed number means "send this much" right now; don't turn it
            -- into "keep this much" behind the player's back
            mod:Print(L["Switch to \"keep, send rest\" first: the rule keeps the amount you enter."])
            frame.goldAlways:SetChecked(false)
            return
        end
        local keep = typedCopper()
        local dest = goldRecipient()
        if not keep or not dest then
            mod:Print(L["Enter the gold to keep and a recipient first."])
            frame.goldAlways:SetChecked(false)
            return
        end
        mod.db.char.goldRule = { enabled = true, keep = keep, dest = dest }
        model.skipGoldRule(false)
        moneyClearFocus()
        frame.goldTo:ClearFocus()
    end
    mod:RefreshSendQueueGUI()
    SendMailFrame_CanSend()
end

local function updateGoldLine()
    local rule = mod.db.char.goldRule
    local ruleOn = rule and rule.enabled and true or false
    frame.goldMode:SetText(goldMode() == "keep" and L["keep, send rest"] or L["send"])
    frame.goldAlways:SetChecked(ruleOn)
    -- show the rule's values, unless the player is typing
    if ruleOn and not moneyHasFocus() and not frame.goldTo:HasFocus() then
        if not typedCopper() and (rule.keep or 0) > 0 then
            MoneyInputFrame_SetCopper(frame.goldMoney, rule.keep)
        end
        if frame.goldTo:GetText() == "" then frame.goldTo:SetText(rule.dest or "") end
    end
    local dest, amount = goldToAdd()
    local newKeep, newDest = ruleChange()
    if newKeep and not S.sendRun then
        frame.goldAdd:Enable()
        frame.goldAdd.tip = fmt(L["Change the gold rule: keep %s, send the rest to %s."], moneyText(newKeep), newDest)
    elseif dest and not S.sendRun then
        frame.goldAdd:Enable()
        frame.goldAdd.tip = fmt(L["Queue %s for %s."], moneyText(amount), dest)
    else
        frame.goldAdd:Disable()
        frame.goldAdd.tip = nil
    end
    frame.goldHave:SetText(fmt(L["You have %s"], moneyText(max(0, GetMoney() - model.goldTotal()))))
end

--[[----------------------------------------------------------------------------
Footer and list
------------------------------------------------------------------------------]]

local function updateFooter(totals)
    local index, total, dest = send.progress()
    local busy = index ~= nil
    frame.cancel:SetShown(busy)
    frame.sendAll:SetShown(not busy)
    frame.clear:SetShown(not busy)
    if busy then
        frame.totals:SetText(color(fmt(L["Sending mail %d of %d"], index, total), "ffd200") .. "  " .. (dest or ""))
    elseif totals.mails > 0 then
        local what = {}
        if totals.sendable > 0 then what[#what + 1] = count(totals.sendable, "stack") end
        if totals.gold > 0 then what[#what + 1] = moneyText(totals.gold) end
        frame.totals:SetText(fmt(L["%s in %s to %s. Postage: %s"], table.concat(what, " + "),
            count(totals.mails, "mail"), count(totals.recipients, "character"), moneyText(totals.postage)))
    else
        frame.totals:SetText(L["Nothing to send"])
    end
    if totals.noRecipient > 0 then
        frame.status:SetText(color(fmt(L["%s without a recipient"], count(totals.noRecipient, "stack")), "ff8080"))
    else
        frame.status:SetText("")
    end
    if not busy and (send.lastFailed or 0) > 0 and not showLog then
        frame.status:SetText(color(fmt(L["%d not sent - see Log"], send.lastFailed), "ff6060"))
    end
    if totals.mails > 0 then frame.sendAll:Enable() else frame.sendAll:Disable() end
    if totals.stacks > 0 or totals.gold > 0 then frame.clear:Enable() else frame.clear:Disable() end
    updateGoldLine()
end

local function refreshList()
    refreshPending = nil
    if not frame or not frame:IsShown() then return end
    frame.viewMenu:GenerateMenu()
    local rows, totals = buildRows()
    lastTotals = totals
    frame.empty:SetShown(#rows == 0)
    frame.empty:SetText(showLog and L["Nothing sent yet"] or L["No items selected"])
    frame.logButton:SetText(showLog and L["Queue"] or L["Log"])
    scrollBox:SetDataProvider(CreateDataProvider(rows), ScrollBoxConstants.RetainScrollPosition)
    -- keep the To: box on the player's text, but never while they type in it
    local to = S.sendDest or ""
    if not frame.toBox:HasFocus() and frame.toBox:GetText() ~= to then
        mod._updatingRecipient = true
        frame.toBox:SetText(to)
        mod._updatingRecipient = nil
    end
    updateFooter(totals)
end

-- Many queue changes arrive in one frame (a rebuild adds slot after slot);
-- rebuild the list once for all of them.
local function scheduleRefresh()
    if refreshPending then return end
    refreshPending = true
    C_Timer.After(0, refreshList)
end

--[[----------------------------------------------------------------------------
Window
------------------------------------------------------------------------------]]

local function anchorFrame()
    local mailFrame, isTSM = MagicUtil:GetMailFrame()
    if isTSM then
        local inbox = BulkMailInbox and BulkMailInbox.GetAnchorFrame and BulkMailInbox:GetAnchorFrame()
        return inbox or mailFrame
    end
    if MailFrame and MailFrame:GetRight() then return MailFrame end
end

local function position()
    local p = profile()
    local anchor = anchorFrame()
    local size = p.modernSize
    local w, h = FRAME_W, nil
    if size then
        w, h = size.w, size.h
    elseif anchor and anchor:GetHeight() and anchor:GetHeight() > 0 then
        h = anchor:GetHeight() * anchor:GetEffectiveScale() / frame:GetEffectiveScale()
    end
    frame:SetSize(max(w or FRAME_W, minW), max(h or 440, MIN_H))
    if frame.moved then return end
    frame:ClearAllPoints()
    if p.freePosition and p.modernPos then
        local pos = p.modernPos
        frame:SetPoint(pos.point, UIParent, pos.relPoint, pos.x, pos.y)
    elseif anchor then
        frame:SetPoint("TOPLEFT", anchor, "TOPRIGHT", 5, 0)
    else
        frame:SetPoint("CENTER", UIParent, "CENTER")
    end
end

-- width is the minimum; the button grows to fit translated text
local function textButton(parent, text, width, tip, onClick)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetText(text)
    b:SetSize(max(width, math.ceil(b:GetTextWidth()) + 24), 22)
    b.tip = tip
    b:SetScript("OnClick", onClick)
    b:SetScript("OnEnter", showButtonTooltip)
    b:SetScript("OnLeave", hideTooltip)
    return b
end

local function label(parent, text, font)
    local fs = parent:CreateFontString(nil, "ARTWORK", font or "GameFontNormalSmall")
    fs:SetText(text)
    return fs
end

local function measureRowButtons(parent)
    local fs = parent:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    local w = 0
    for _, text in ipairs({ L["Send"], L["Remove"], L["Set..."] }) do
        fs:SetText(text)
        w = max(w, fs:GetStringWidth())
    end
    fs:Hide()
    BTN_W = max(BTN_W, math.ceil(w) + 16)
end

local VIEWS = { "recipient", "item", "none" }
local VIEW_LABEL = { recipient = L["By recipient"], item = L["By item"], none = L["Flat list"] }

local function isView(v)
    return (profile().sendView or "recipient") == v
end

local function setView(v)
    profile().sendView = v
    scheduleRefresh()
end

-- dropdown width for its longest label: at least 110, at most 160
local function fitDropdown(dd, labels)
    local w = 0
    for _, text in pairs(labels) do
        dd.Text:SetText(text)
        w = max(w, dd.Text:GetUnboundedStringWidth())
    end
    dd:SetWidth(math.min(160, max(110, math.ceil(w) + 40)))
end

-- A recipient box with name suggestions, like the one under the classic queue.
local function recipientBox(parent, name, width)
    local box = CreateFrame("EditBox", name, parent, "AutoCompleteEditBoxTemplate,InputBoxTemplate")
    box:SetSize(width, 20)
    box:SetAutoFocus(false)
    mod:ApplyRecipientAutoComplete(box)
    box.addHighlightedText = true
    box.autoCompleteContext = "mail"
    box:SetScript("OnTabPressed", function(self) mod:AutoCompleteTab(self) end)
    box:SetScript("OnEscapePressed", function(self)
        if not AutoCompleteEditBox_OnEscapePressed(self) then self:ClearFocus() end
    end)
    return box
end

local function pushTo(box)
    mod._updatingRecipient = true
    SendMailNameEditBox:SetText(box:GetText())
    mod._updatingRecipient = nil
end

local function createFrame()
    local f = CreateFrame("Frame", "BulkMailSendFrame", UIParent, "ButtonFrameTemplate")
    ButtonFrameTemplate_HidePortrait(f)
    measureRowButtons(f)
    f:SetFrameStrata("HIGH")
    f:SetToplevel(true)
    f:SetClampedToScreen(true)
    f:EnableMouse(true)
    f:SetMovable(true)
    f:SetResizable(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", function()
        f:StopMovingOrSizing()
        f.moved = true
        if profile().freePosition then
            local point, _, relPoint, x, y = f:GetPoint()
            profile().modernPos = { point = point, relPoint = relPoint, x = x, y = y }
        end
    end)

    local title = L["Bulk Mail"] .. " - " .. L["Item Send Queue"]
    if f.SetTitle then
        f:SetTitle(title)
    else
        local t = f.TitleText or (f.TitleContainer and f.TitleContainer.TitleText)
        if t then t:SetText(title) end
    end
    if f.CloseButton then
        f.CloseButton:SetScript("OnClick", function() mod:HideSendQueueGUI() end)
    end

    -- toolbar, first line: To:, Mine only | Rules, Classic
    local toLabel = label(f, L["To"] .. ":", "GameFontNormal")
    toLabel:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -34)
    local toBox = recipientBox(f, "BulkMailSendFrameTo", 150)
    toBox:SetPoint("LEFT", toLabel, "RIGHT", 10, 0)
    toBox:SetScript("OnTextChanged", function(self, userInput)
        AutoCompleteEditBox_OnTextChanged(self, userInput)
        -- Only push changes made in this box (typing, or its own autocomplete
        -- while focused) into Blizzard's To: field, and never during a send.
        if mod._updatingRecipient or S.sendRun or not (userInput or self:HasFocus()) then return end
        if SendMailNameEditBox:GetText() == self:GetText() then return end
        pushTo(self)
        S.sendDest = self:GetText()
        sendCacheBuild(S.sendDest)
    end)
    toBox:SetScript("OnEditFocusLost", function(self)
        AutoCompleteEditBox_OnEditFocusLost(self)
        if not S.sendRun then pushTo(self) end
    end)
    toBox:SetScript("OnEnterPressed", function(self)
        if not AutoCompleteEditBox_OnEnterPressed(self) then
            if not S.sendRun then pushTo(self) end
            self:ClearFocus()
        end
    end)
    f.toBox = toBox

    local ownOnly = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
    ownOnly:SetSize(22, 22)
    ownOnly:SetPoint("LEFT", toBox, "RIGHT", 6, 0)
    local ownLabel = label(f, L["Mine only"], "GameFontHighlightSmall")
    ownLabel:SetPoint("LEFT", ownOnly, "RIGHT", 0, 0)
    ownOnly:SetScript("OnClick", function(self) mod:SetOwnCharactersOnly(self:GetChecked()) end)
    ownOnly.tip = L["Limit name suggestions in the mail To: field to your own characters and AutoSend destinations."]
    ownOnly:SetScript("OnEnter", showButtonTooltip)
    ownOnly:SetScript("OnLeave", hideTooltip)
    f.ownOnly = ownOnly

    local classic = textButton(f, L["Classic"], 64, L["Switch to the classic send queue."], function() mod:SwitchSendUI("legacy") end)
    classic:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, -30)
    local rules = textButton(f, L["Rules..."], 64, L["Edit AutoSend definitions."], function() mod:ToggleRulesEditor() end)
    rules:SetPoint("RIGHT", classic, "LEFT", -2, 0)
    -- sized for the longer of its two labels
    local logButton = textButton(f, L["Queue"], 54, L["Show what was sent and what was not, or go back to the queue."], function(self)
        showLog = not showLog
        send.lastFailed = nil
        refreshList()
    end)
    local queueW = logButton:GetWidth()
    logButton:SetText(L["Log"])
    logButton:SetWidth(max(queueW, math.ceil(logButton:GetTextWidth()) + 24))
    logButton:SetPoint("RIGHT", rules, "LEFT", -2, 0)
    f.logButton = logButton

    -- toolbar, second line: search, view
    local search = CreateFrame("EditBox", "BulkMailSendFrameSearch", f, "SearchBoxTemplate")
    search:SetSize(150, 20)
    search:SetPoint("TOPLEFT", f, "TOPLEFT", 18, -58)
    search:SetAutoFocus(false)
    search:HookScript("OnTextChanged", function(eb)
        local text = (eb:GetText() or ""):lower()
        if text == filterText then return end
        filterText = text
        scheduleRefresh()
    end)
    f.search = search

    local viewMenu = CreateFrame("DropdownButton", nil, f, "WowStyle1DropdownTemplate")
    fitDropdown(viewMenu, VIEW_LABEL)
    viewMenu:SetPoint("LEFT", search, "RIGHT", 10, 0)
    viewMenu:SetupMenu(function(_, root)
        for _, v in ipairs(VIEWS) do
            root:CreateRadio(VIEW_LABEL[v], isView, setView, v)
        end
    end)
    f.viewMenu = viewMenu

    -- list
    f.Inset:ClearAllPoints()
    f.Inset:SetPoint("TOPLEFT", f, "TOPLEFT", 8, -84)
    f.Inset:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -8, 106)

    scrollBox = CreateFrame("Frame", nil, f.Inset, "WowScrollBoxList")
    scrollBox:SetPoint("TOPLEFT", f.Inset, "TOPLEFT", 4, -4)
    scrollBox:SetPoint("BOTTOMRIGHT", f.Inset, "BOTTOMRIGHT", -20, 4)
    local bar = CreateFrame("EventFrame", nil, f.Inset, "MinimalScrollBar")
    bar:SetPoint("TOPLEFT", scrollBox, "TOPRIGHT", 6, 0)
    bar:SetPoint("BOTTOMLEFT", scrollBox, "BOTTOMRIGHT", 6, 0)
    local view = CreateScrollBoxListLinearView()
    view:SetElementExtent(ROW_H)
    view:SetElementInitializer("Button", initRow)
    ScrollUtil.InitScrollBoxListWithScrollBar(scrollBox, bar, view)

    f.empty = f.Inset:CreateFontString(nil, "ARTWORK", "GameFontDisable")
    f.empty:SetPoint("CENTER")
    f.empty:SetText(L["No items selected"])

    -- drop zone: drag an item here, or click with one on the cursor
    local drop = CreateFrame("Button", nil, f)
    drop:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 10, 82)
    drop:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -10, 82)
    drop:SetHeight(20)
    drop.bg = drop:CreateTexture(nil, "BACKGROUND")
    drop.bg:SetAllPoints()
    drop.bg:SetColorTexture(1, 0.82, 0, 0.08)
    drop:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    drop.text = label(drop, L["Drop items here for Sending"])
    drop.text:SetPoint("CENTER")
    drop.tip = L["Alt-Right Click item to add/remove."] .. "\n" .. L["Alt-Left Click item to bulk add/remove."]
    drop:SetScript("OnReceiveDrag", function() legacyUI.onDropClick() end)
    drop:SetScript("OnClick", function() legacyUI.onDropClick() end)
    drop:SetScript("OnEnter", showButtonTooltip)
    drop:SetScript("OnLeave", hideTooltip)
    f.drop = drop

    -- gold line
    local goldLabel = label(f, L["Gold"], "GameFontNormal")
    goldLabel:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 14, 60)
    -- Blizzard's gold / silver / copper boxes, as in the mail frame
    local goldAmount = CreateFrame("Frame", "BulkMailSendFrameGoldMoney", f, "MoneyInputFrameTemplate")
    goldAmount:SetPoint("LEFT", goldLabel, "RIGHT", 12, 0)
    MoneyInputFrame_SetOnValueChangedFunc(goldAmount, function() if frame then updateGoldLine() end end)
    f.goldMoney = goldAmount

    -- sized for the longer of its two labels
    local modeButton = textButton(f, L["keep, send rest"], 60, L["Send the amount, or keep the amount and send the rest. Click to switch."], function()
        profile().sendGoldMode = goldMode() == "keep" and "send" or "keep"
        updateGoldLine()
    end)
    local modeW = modeButton:GetWidth()
    modeButton:SetText(L["send"])
    modeButton:SetWidth(max(modeW, math.ceil(modeButton:GetTextWidth()) + 24))
    modeButton:SetPoint("LEFT", goldAmount, "RIGHT", 4, 0)
    f.goldMode = modeButton

    local goldToLabel = label(f, L["to"], "GameFontHighlightSmall")
    goldToLabel:SetPoint("LEFT", modeButton, "RIGHT", 6, 0)
    local goldTo = recipientBox(f, "BulkMailSendFrameGoldTo", 110)
    goldTo:SetPoint("LEFT", goldToLabel, "RIGHT", 10, 0)
    goldTo:SetScript("OnTextChanged", function(self, userInput)
        AutoCompleteEditBox_OnTextChanged(self, userInput)
        if frame then updateGoldLine() end
    end)
    goldTo:SetScript("OnEditFocusLost", AutoCompleteEditBox_OnEditFocusLost)
    goldTo:SetScript("OnEnterPressed", function(self)
        if not AutoCompleteEditBox_OnEnterPressed(self) then self:ClearFocus() end
    end)
    f.goldTo = goldTo
    MoneyInputFrame_SetNextFocus(goldAmount, goldTo)

    local goldAdd = textButton(f, L["Add"], 50, nil, addGold)
    goldAdd:SetPoint("LEFT", goldTo, "RIGHT", 4, 0)
    f.goldAdd = goldAdd

    local goldAlways = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
    goldAlways:SetSize(22, 22)
    goldAlways:SetPoint("LEFT", goldAdd, "RIGHT", 6, 0)
    local alwaysLabel = label(f, L["Always"], "GameFontHighlightSmall")
    alwaysLabel:SetPoint("LEFT", goldAlways, "RIGHT", 0, 0)
    goldAlways.tip = L["Gold rule for this character: every time you open the mailbox, keep the amount and queue the rest for the recipient."]
    goldAlways:SetScript("OnClick", function(self) setGoldRule(self:GetChecked()) end)
    goldAlways:SetScript("OnEnter", showButtonTooltip)
    goldAlways:SetScript("OnLeave", hideTooltip)
    f.goldAlways = goldAlways

    f.goldHave = label(f, "", "GameFontHighlightSmall")
    f.goldHave:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 14, 12)

    -- totals and the send buttons
    f.totals = label(f, "", "GameFontHighlight")
    f.totals:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 14, 36)
    f.totals:SetJustifyH("LEFT")
    f.totals:SetWordWrap(false)

    f.sendAll = textButton(f, L["Send All"], 90, L["Send every mail in the queue."], sendAll)
    f.sendAll:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -26, 30)
    f.clear = textButton(f, L["Clear"], 64, L["Take everything out of the queue."], function()
        if S.sendRun then return end
        model.clearGold()
        model.skipGoldRule(true)
        sendCacheClearByUser()
        scheduleRefresh()
    end)
    f.clear:SetPoint("RIGHT", f.sendAll, "LEFT", -2, 0)
    f.cancel = textButton(f, CANCEL, 90, L["Stop after the mail that is being sent."], function() mod:CancelSend() end)
    f.cancel:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -26, 30)
    f.totals:SetPoint("BOTTOMRIGHT", f.clear, "BOTTOMLEFT", -8, 6)

    f.status = label(f, "", "GameFontHighlightSmall")
    f.status:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -26, 12)
    f.status:SetJustifyH("RIGHT")

    -- Minimum width: whatever the toolbar, gold line and rows need in this locale.
    local toolbarW = 16 + toLabel:GetStringWidth() + 10 + toBox:GetWidth() + 6 + 22 + ownLabel:GetStringWidth()
        + 16 + logButton:GetWidth() + 2 + rules:GetWidth() + 2 + classic:GetWidth() + 12
    local goldW = 14 + goldLabel:GetStringWidth() + 10 + goldAmount:GetWidth() + 4 + modeButton:GetWidth() + 6
        + goldToLabel:GetStringWidth() + 10 + goldTo:GetWidth() + 4 + goldAdd:GetWidth() + 6 + 22 + alwaysLabel:GetStringWidth() + 14
    local rowW = 40 + 140 + 210 + 2 * (BTN_W + 2) + 8 + 40
    minW = math.ceil(max(MIN_W, toolbarW, goldW, rowW))
    if f.SetResizeBounds then
        f:SetResizeBounds(minW, MIN_H)
    elseif f.SetMinResize then
        f:SetMinResize(minW, MIN_H)
    end

    -- resize grip
    local grip = CreateFrame("Button", nil, f)
    grip:SetSize(16, 16)
    grip:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -2, 2)
    grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
    grip:SetScript("OnMouseDown", function() f:StartSizing("BOTTOMRIGHT") end)
    grip:SetScript("OnMouseUp", function()
        f:StopMovingOrSizing()
        profile().modernSize = { w = f:GetWidth(), h = f:GetHeight() }
        -- StartSizing can re-anchor the frame; keep the docked position
        if not f.moved then position() end
    end)

    -- Money changes a moment after a mail is sent or taken; "You have" and
    -- the gold rule's amount follow it.
    f:RegisterEvent("PLAYER_MONEY")
    f:SetScript("OnEvent", function() scheduleRefresh() end)

    f:SetScript("OnHide", function()
        if mod.sendQueueTooltip == f then mod.sendQueueTooltip = nil end
        ns.modernToBox = nil
    end)
    f:Hide()
    frame = f
end

--[[----------------------------------------------------------------------------
Modern window interface
------------------------------------------------------------------------------]]
local Modern = {}

function Modern:Show()
    if not frame then createFrame() end
    -- Core and Bulk Mail Inbox read this field to tell whether the queue is showing.
    mod.sendQueueTooltip = frame
    ns.modernToBox = frame.toBox
    frame.ownOnly:SetChecked(profile().ownCharactersOnly)
    position()
    frame:Show()
    refreshList()
end

function Modern:Hide()
    if frame then
        frame.moved = nil
        frame:Hide()
    end
    if mod.sendQueueTooltip == frame then mod.sendQueueTooltip = nil end
    ns.modernToBox = nil
end

function Modern:Refresh()
    if frame and frame:IsShown() then
        if not frame.moved then position() end
        scheduleRefresh()
    end
    updateSendCost()
end

--[[----------------------------------------------------------------------------
Dispatch between the classic and modern windows. Core, hooks and the queue call
these methods by name, so they pick up the active style at call time.
------------------------------------------------------------------------------]]
local legacyShow = mod.ShowSendQueueGUI
local legacyHide = mod.HideSendQueueGUI
local legacyRefresh = mod.RefreshSendQueueGUI

local function useModern()
    return mod.db and mod.db.profile.uiStyle == "modern"
end

function mod:ShowSendQueueGUI(...)
    if useModern() then return Modern:Show() end
    return legacyShow(self, ...)
end

function mod:HideSendQueueGUI(...)
    if useModern() then return Modern:Hide() end
    return legacyHide(self, ...)
end

function mod:RefreshSendQueueGUI(...)
    if useModern() then return Modern:Refresh() end
    return legacyRefresh(self, ...)
end

-- Switch between "legacy" and "modern", keeping the window open if it was.
function mod:SwitchSendUI(style)
    if style ~= "modern" then style = "legacy" end
    if style == mod.db.profile.uiStyle then return end
    local wasShown = mod.sendQueueTooltip ~= nil
    mod:HideSendQueueGUI()
    mod.db.profile.uiStyle = style
    -- they've found it: no need for the first-time callout
    if style == "modern" then mod.db.global.modernTipSeen = true end
    if wasShown then mod:ShowSendQueueGUI() end
    SendMailFrame_CanSend()
end

-- The modern window follows the Mine only setting wherever it is changed.
local updateMailAutoComplete = mod.UpdateMailAutoComplete
function mod:UpdateMailAutoComplete(...)
    updateMailAutoComplete(self, ...)
    if frame then
        self:ApplyRecipientAutoComplete(frame.toBox)
        self:ApplyRecipientAutoComplete(frame.goldTo)
        frame.ownOnly:SetChecked(self.db.profile.ownCharactersOnly)
    end
end

-- The visible send queue window, for addons that anchor next to it. nil when hidden.
function mod:GetAnchorFrame()
    local gui = mod.sendQueueTooltip
    if gui and gui:IsShown() then return gui end
end

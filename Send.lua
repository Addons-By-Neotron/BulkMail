local addonName, ns = ...
local S = ns.state
local mod, self, BulkMail = BulkMail, BulkMail, BulkMail

local LibStub = LibStub
local L        = LibStub("AceLocale-3.0"):GetLocale("BulkMail", false)
local SUFFIX_CHAR = "\32"
local _G = _G
local strmatch = string.match
local tremove = table.remove
local fmt = string.format
local ClickSendMailItemButton = ClickSendMailItemButton
local GetSendMailItem = GetSendMailItem
local GetSendMailItemLink = GetSendMailItemLink
local ATTACHMENTS_MAX_SEND = ATTACHMENTS_MAX_SEND
local MoneyInputFrame_SetCopper = MoneyInputFrame_SetCopper
local min = math.min
local SendMailMailButton = SendMailMailButton
local SendMailMoney = SendMailMoney
local SendMailNameEditBox = SendMailNameEditBox
local SendMailSendMoneyButton = SendMailSendMoneyButton
local SendMailSubjectEditBox = SendMailSubjectEditBox
local next = next
local select = select
local unpack = unpack

local GetItemInfo = ns.GetItemInfo
local GetContainerItemInfo = ns.GetContainerItemInfo
local GetContainerItemLink = ns.GetContainerItemLink
local PickupContainerItem = ns.PickupContainerItem
local firstSendMailItemSlot = ns.firstSendMailItemSlot
local del = ns.del
local linkToId = ns.linkToId
local rulesCacheDest = ns.rulesCacheDest
local sendCacheCleanup = ns.sendCacheCleanup

-- Sends the current item in the SendMailItemButton to the currently-specified
-- destination (or the default if that field is blank), then supplies items and
-- destinations from BulkMail's send queue and sends them.
local suffix = SUFFIX_CHAR  -- for ensuring subject uniqueness to help BMI's "selected item" features
function mod:Send(cod)
    local attachedSlot = firstSendMailItemSlot()
    if attachedSlot then
        SendMailNameEditBox:SetText((S.sendDest ~= '' and S.sendDest or rulesCacheDest(GetSendMailItemLink(attachedSlot)) or self.db.char.defaultDestination) or '')
        if SendMailNameEditBox:GetText() ~= '' then
            if not self:CheckRecipient(SendMailNameEditBox:GetText(), function() self:Send(cod) end, function() self:StopBulkSend() end) then
                return
            end
            if #suffix > 10 then suffix = SUFFIX_CHAR else suffix = suffix..SUFFIX_CHAR end
            _G.this = SendMailMailButton
            return self.hooks[SendMailMailButton].OnClick(SendMailMailButton)
        elseif not self.db.char.defaultDestination then
            self:Print(L["No default destination set."])
            self:Print(L["Enter a name in the To: field or set a default destination with |cff00ffaa/bulkmail defaultdest|r."])
            self:StopBulkSend()
            return
        end
        return
    end
    if S.destSendCache and next(S.destSendCache) then
        local dest, bagslots = next(S.destSendCache)
        if not self:CheckRecipient(dest, function() self:Send(cod) end, function() self:StopBulkSend() end) then
            return
        end
        -- Name the mail after the first item, like Blizzard does. When every
        -- attachment is the same item, show the total count across stacks.
        local bag, slot, itemName, firstID, firstStack, totalCount
        local sameItem = true
        for i=1, min(self.db.char.attachMulti and ATTACHMENTS_MAX_SEND or 1, #bagslots) do
            bag, slot = unpack(tremove(bagslots))
            local link = GetContainerItemLink(bag, slot)
            local id = link and linkToId(link)
            local stack = select(2, GetContainerItemInfo(bag, slot)) or 1
            if i == 1 then
                itemName = link and (GetItemInfo(link) or strmatch(link, "%[(.-)%]"))
                firstID, firstStack, totalCount = id, stack, stack
            elseif id == firstID then
                totalCount = totalCount + stack
            else
                sameItem = false
            end
            PickupContainerItem(bag, slot)
            ClickSendMailItemButton(i)
        end
        S.destSendCache[dest] = next(bagslots) and bagslots or del(bagslots)

        local subject = self._bulkSubject
        if not subject then
            local count = sameItem and totalCount or firstStack
            subject = itemName and (count and count > 1 and fmt("%s (%d)", itemName, count) or itemName) or ''
        end
        SendMailSubjectEditBox:SetText(subject..suffix)
        if cod then
            SendMailSendMoneyButton:SetChecked(nil)
            MoneyInputFrame_SetCopper(SendMailMoney, cod)
        end
        -- Items are now in the mail slots; set destination and trigger the actual send
        S.sendDest = dest
        SendMailNameEditBox:SetText(dest)
        if #suffix > 10 then suffix = SUFFIX_CHAR else suffix = suffix..SUFFIX_CHAR end
        _G.this = SendMailMailButton
        return self.hooks[SendMailMailButton].OnClick(SendMailMailButton)
    else
        SendMailNameEditBox:SetText('')
        S.sendDest = ''
        self._sendingBulk = false
        self._bulkSubject = nil
        return sendCacheCleanup()
    end
end

function mod:StopBulkSend()
    if self._slotClearTimer then
        self:CancelTimer(self._slotClearTimer)
        self._slotClearTimer = nil
    end
    S.cacheLock = false
    self._sendingBulk = false
    self._sendCOD = nil
    self._bulkSubject = nil
end

-- Send the container slot's item immediately to its autosend destination
-- (or the default destination if no destination specified).
-- This can be done whenever the mailbox is open, and is run when the user
-- Ctrl-Shift-LeftClicks an item in his bag.
function mod:QuickSend(bag, slot)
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

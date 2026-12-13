local addonName, ns = ...
local S = ns.state
local mod, self, BulkMail = BulkMail, BulkMail, BulkMail

local LibStub = LibStub
local L        = LibStub("AceLocale-3.0"):GetLocale("BulkMail", false)
local QTIP     = LibStub("LibQTip-1.0")
local MagicUtil = LibStub("LibMagicUtil-1.0")
local fmt = string.format
local GetSendMailItem = GetSendMailItem
local IsAltKeyDown = IsAltKeyDown
local IsControlKeyDown = IsControlKeyDown
local IsShiftKeyDown = IsShiftKeyDown
local ChatEdit_GetActiveWindow = ChatEdit_GetActiveWindow
local CursorHasItem = CursorHasItem
local SetItemRef = SetItemRef
local DressUpItemLink = DressUpItemLink
local MailFrame = MailFrame
local strlen = strlen
local SendMailMailButton = SendMailMailButton
local SendMailNameEditBox = SendMailNameEditBox
local next = next
local pairs = pairs
local select = select

local sendCache = ns.sendCache
local GetItemInfo = ns.GetItemInfo
local NUM_BAG_SLOTS = ns.NUM_BAG_SLOTS
local GetContainerItemInfo = ns.GetContainerItemInfo
local GetContainerItemLink = ns.GetContainerItemLink
local GetContainerNumSlots = ns.GetContainerNumSlots
local PickupContainerItem = ns.PickupContainerItem
local rulesCacheDest = ns.rulesCacheDest
local updateSendCost = ns.updateSendCost
local sendCacheAdd = ns.sendCacheAdd
local sendCacheToggle = ns.sendCacheToggle
local sendCacheClearByUser = ns.sendCacheClearByUser
local sendCacheBuild = ns.sendCacheBuild
local color = ns.color

local function _addIndentedCell(tooltip, text, indentation, func, arg)
    local y, x = tooltip:AddLine()
    tooltip:SetCell(y, x, text, tooltip:GetFont(), "LEFT", 1, nil, indentation)
    if func then
        tooltip:SetLineScript(y, "OnMouseUp", func, arg)
    end
    return y, x
end

local function _QTipClose(tooltip)
    if not tooltip then return end
    tooltip:EnableMouse(false)
    tooltip:SetScript("OnDragStart", nil)
    tooltip:SetScript("OnDragStop", nil)
    tooltip:SetMovable(false)
    tooltip:RegisterForDrag()
    tooltip:SetFrameStrata("TOOLTIP")
    QTIP:Release(tooltip)
end

--[[----------------------------------------------------------------------------
QTip Windows -- Send Queue Edit GUI
------------------------------------------------------------------------------]]

local function getLockedContainerItem()
    for bag=0, NUM_BAG_SLOTS do
        for slot=1, GetContainerNumSlots(bag) do
            if select(3, GetContainerItemInfo(bag, slot)) then
                return bag, slot
            end
        end
    end
end

local function onSendQueueItemSelect(bag, slot)
    if bag and slot then
        local itemLink = GetContainerItemLink(bag, slot)
        local editBox = ChatEdit_GetActiveWindow()
        if IsAltKeyDown() then
            sendCacheToggle(bag, slot)
        elseif IsShiftKeyDown() and editBox and editBox:IsVisible() then
            editBox:Insert(itemLink)
        elseif IsControlKeyDown() and not IsShiftKeyDown() then
            DressUpItemLink(itemLink)
        else
            local itemString = string.match(itemLink, "item[%-?%d:]+")
            SetItemRef(itemString, itemLink, arg1)
        end
    end
end

local function onDropClick()
    if GetSendMailItem(1) then
        mod:Print(L["WARNING: Cursor item detection is NOT well-defined when multiple items are 'locked'.   Alt-click is recommended for adding items when there is already an item in the Send Mail item frame."])
    end
    if CursorHasItem() and getLockedContainerItem() then
        sendCacheAdd(getLockedContainerItem())
        PickupContainerItem(getLockedContainerItem())  -- clears the cursor
    end
    mod:RefreshSendQueueGUI()
end

-- The modern window uses the same item click and drop handling.
ns.legacyUI = { onItemSelect = onSendQueueItemSelect, onDropClick = onDropClick }

local function onSendClick()
    if sendCache then mod:SendMailMailButton_OnClick() end
end

-- The recipient bar is parented to the pooled LibQTip frame. Detach it whenever
-- that frame is released, or it rides along on the next addon's tooltip.
local function _detachRecipientBar()
    local bar = mod._recipientBar
    if bar then
        bar:Hide()
        bar:ClearAllPoints()
        bar:SetParent(UIParent)
    end
end

function mod:HideSendQueueGUI()
    _detachRecipientBar()
    _QTipClose(BulkMail.sendQueueTooltip)
    BulkMail.sendQueueTooltip = nil
end

function mod:RefreshSendQueueGUI()
    if BulkMail.sendQueueTooltip then
        mod:ShowSendQueueGUI()
    end
    updateSendCost()
end

local function _createOrAttachRecipientBar(tooltip)
    local bar = mod._recipientBar
    if not bar then
        local template = (TooltipBackdropTemplateMixin and "TooltipBackdropTemplate") or (BackdropTemplateMixin and "BackdropTemplate")
        bar = CreateFrame("Frame", nil, UIParent, template)
        bar:SetHeight(30)

        if TooltipBackdropTemplateMixin and GameTooltip.layoutType then
            bar.layoutType = GameTooltip.layoutType
            bar.NineSlice:SetCenterColor(GameTooltip.NineSlice:GetCenterColor())
            bar.NineSlice:SetBorderColor(GameTooltip.NineSlice:GetBorderColor())
        elseif bar.SetBackdrop then
            local backdrop = GameTooltip:GetBackdrop()
            bar:SetBackdrop(backdrop)
            if backdrop then
                bar:SetBackdropColor(GameTooltip:GetBackdropColor())
                bar:SetBackdropBorderColor(GameTooltip:GetBackdropBorderColor())
            end
        end

        local label = bar:CreateFontString(nil, nil, "GameFontNormal")
        label:SetTextColor(1, 210/255, 0, 1)
        label:SetText(L["To"]..": ")
        label:SetPoint("LEFT", bar, "LEFT", 8, 0)

        -- Switches the suggestions between your own characters and everyone.
        local ownOnly = CreateFrame("CheckButton", nil, bar, "UICheckButtonTemplate")
        ownOnly:SetSize(22, 22)
        local ownLabel = ownOnly.Text or ownOnly.text or ownOnly:CreateFontString(nil, "ARTWORK")
        ownLabel:SetFontObject("GameFontHighlightSmall")
        ownLabel:ClearAllPoints()
        ownLabel:SetPoint("RIGHT", bar, "RIGHT", -8, 0)
        ownLabel:SetText(L["Mine only"])
        ownOnly:SetPoint("RIGHT", ownLabel, "LEFT", 0, 0)
        ownOnly:SetChecked(mod.db.profile.ownCharactersOnly)
        ownOnly:SetScript("OnClick", function(self)
            mod:SetOwnCharactersOnly(self:GetChecked())
        end)
        ownOnly:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:AddLine(L["Only suggest my characters"])
            GameTooltip:AddLine(L["Limit name suggestions in the mail To: field to your own characters and AutoSend destinations."], 1, 1, 1, true)
            GameTooltip:Show()
        end)
        ownOnly:SetScript("OnLeave", function() GameTooltip:Hide() end)
        bar.ownOnly = ownOnly

        local editBox = CreateFrame("EditBox", "BulkMailRecipientEditBox", bar, "AutoCompleteEditBoxTemplate,InputBoxTemplate")
        editBox:SetHeight(20)
        editBox:SetPoint("LEFT", label, "RIGHT", 5, 0)
        editBox:SetPoint("RIGHT", ownOnly, "LEFT", -4, 0)
        editBox:SetAutoFocus(false)
        mod:ApplyRecipientAutoComplete(editBox)
        editBox.addHighlightedText = true
        editBox.autoCompleteContext = "mail"

        editBox:SetScript("OnTextChanged", function(self, userInput)
            AutoCompleteEditBox_OnTextChanged(self, userInput)
            -- Only push changes made in this box (typing, or its own
            -- autocomplete while focused) into the To: field. OnTextChanged for
            -- a SetText fires after _updatingRecipient is already cleared, and
            -- writing the text back would wipe Blizzard's autocomplete
            -- highlight in the To: field.
            if mod._updatingRecipient or S.sendRun or not (userInput or self:HasFocus()) then return end
            if SendMailNameEditBox:GetText() == self:GetText() then return end
            mod._updatingRecipient = true
            SendMailNameEditBox:SetText(self:GetText())
            mod._updatingRecipient = nil
            S.sendDest = self:GetText()
            sendCacheBuild(S.sendDest)
        end)
        editBox:SetScript("OnTabPressed", function(self)
            mod:AutoCompleteTab(self)
        end)
        editBox:SetScript("OnEditFocusLost", function(self)
            AutoCompleteEditBox_OnEditFocusLost(self)
            mod._updatingRecipient = true
            SendMailNameEditBox:SetText(self:GetText())
            mod._updatingRecipient = nil
        end)
        editBox:SetScript("OnEnterPressed", function(self)
            if not AutoCompleteEditBox_OnEnterPressed(self) then
                mod._updatingRecipient = true
                SendMailNameEditBox:SetText(self:GetText())
                mod._updatingRecipient = nil
                self:ClearFocus()
            end
        end)
        editBox:SetScript("OnEscapePressed", function(self)
            if not AutoCompleteEditBox_OnEscapePressed(self) then
                self:ClearFocus()
            end
        end)

        bar.editBox = editBox
        bar:EnableMouse(true)
        mod._recipientBar = bar
    end

    -- Sync current recipient into the edit box (but don't disturb active typing)
    if not bar.editBox:HasFocus() then
        local currentDest = S.sendDest or SendMailNameEditBox:GetText() or ""
        mod._updatingRecipient = true
        bar.editBox:SetText(currentDest)
        mod._updatingRecipient = nil
    end

    bar:ClearAllPoints()
    bar:SetParent(tooltip)
    bar:SetPoint("TOPLEFT", tooltip, "BOTTOMLEFT", 0, 4)
    bar:SetPoint("TOPRIGHT", tooltip, "BOTTOMRIGHT", 0, 4)
    bar:Show()
end

-- One-time callout next to the classic queue advertising the modern window.
-- Gone for good once the player answers it or switches by any other way.
local modernTip

local function _dismissModernTip()
    mod.db.global.modernTipSeen = true
    if modernTip then modernTip:Hide() end
end

local function _showModernTip(queue)
    if mod.db.global.modernTipSeen then return end
    if not modernTip then
        local template = (TooltipBackdropTemplateMixin and "TooltipBackdropTemplate") or (BackdropTemplateMixin and "BackdropTemplate")
        local f = CreateFrame("Frame", nil, UIParent, template)
        f:SetSize(250, 96)
        f:SetClampedToScreen(true)
        f:EnableMouse(true)
        if f.SetBackdrop and not TooltipBackdropTemplateMixin then
            f:SetBackdrop(GameTooltip:GetBackdrop())
            f:SetBackdropColor(GameTooltip:GetBackdropColor())
        end
        if f.NineSlice then
            f.NineSlice:SetBorderColor(1, 0.82, 0)
        elseif f.SetBackdropBorderColor then
            f:SetBackdropBorderColor(1, 0.82, 0)
        end

        local title = f:CreateFontString(nil, "ARTWORK", "GameFontNormal")
        title:SetPoint("TOPLEFT", 10, -10)
        title:SetPoint("TOPRIGHT", -10, -10)
        title:SetJustifyH("LEFT")
        title:SetText(L["New: Modern send queue window"])

        local text = f:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
        text:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -4)
        text:SetPoint("TOPRIGHT", title, "BOTTOMRIGHT", 0, -4)
        text:SetJustifyH("LEFT")
        text:SetText(L["Queue grouped by recipient, send one recipient at a time, queue gold, and a log of what was sent. The Classic button in it switches back."])

        local try = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        try:SetSize(90, 20)
        try:SetPoint("BOTTOMRIGHT", f, "BOTTOM", -2, 8)
        try:SetText(L["Try it"])
        try:SetScript("OnClick", function()
            _dismissModernTip()
            mod:SwitchSendUI("modern")
        end)

        local later = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        later:SetSize(90, 20)
        later:SetPoint("BOTTOMLEFT", f, "BOTTOM", 2, 8)
        later:SetText(L["Not now"])
        later:SetScript("OnClick", _dismissModernTip)

        f:SetScript("OnShow", function(self)
            self:SetHeight(10 + title:GetStringHeight() + 4 + text:GetStringHeight() + 8 + 20 + 8)
        end)
        modernTip = f
    end
    modernTip:SetFrameStrata("FULLSCREEN_DIALOG")
    modernTip:ClearAllPoints()
    modernTip:SetPoint("TOPLEFT", queue, "TOPRIGHT", 6, 0)
    modernTip:Show()
end

function mod:ShowSendQueueGUI()
    local tooltip = BulkMail.sendQueueTooltip
    if not tooltip then
        tooltip = QTIP:Acquire("BulkMail3SendQueueTooltip")
        tooltip.OnRelease = function()
            _detachRecipientBar()
            BulkMail.sendQueueTooltip = nil
            if modernTip then modernTip:Hide() end
        end
        tooltip:EnableMouse(true)
        tooltip:SetScript("OnDragStart", tooltip.StartMoving)
        tooltip:SetScript("OnDragStop", function()
            tooltip:StopMovingOrSizing()
            if mod.db.profile.freePosition then
                local point, _, relPoint, x, y = tooltip:GetPoint()
                mod.db.profile.savedPos = { point = point, relPoint = relPoint, x = x, y = y }
            end
        end)
        tooltip:RegisterForDrag("LeftButton")
        tooltip:SetMovable(true)
        tooltip:SetColumnLayout(2, "LEFT", "RIGHT")
        self.sendQueueTooltip = tooltip
    else
        tooltip:Clear()
    end
    -- Position the send queue
    if mod.db.profile.freePosition and mod.db.profile.savedPos then
        local saved = mod.db.profile.savedPos
        tooltip:ClearAllPoints()
        tooltip:SetPoint(saved.point, UIParent, saved.relPoint, saved.x, saved.y)
    else
        -- Always re-anchor to the current mail frame (may change when TSM toggles)
        -- When TSM is active and inbox is showing, anchor to the right of the inbox
        local mailFrame, isTSM = MagicUtil:GetMailFrame()
        tooltip:ClearAllPoints()
        local inboxAnchor
        if BulkMailInbox and BulkMailInbox.GetAnchorFrame then
            inboxAnchor = BulkMailInbox:GetAnchorFrame()
        else
            -- older Bulk Mail Inbox versions
            local inboxGUI = BulkMailInbox and BulkMailInbox.inboxGUI
            local inboxToolbar = BulkMailInbox and BulkMailInbox._toolbar
            if inboxGUI and inboxGUI:IsShown() then
                inboxAnchor = inboxToolbar and inboxToolbar:IsShown() and inboxToolbar or inboxGUI
            end
        end
        if isTSM and inboxAnchor then
            tooltip:SetPoint("TOPLEFT", inboxAnchor, "TOPRIGHT", 5, 0)
        elseif isTSM then
            tooltip:SetPoint("TOPLEFT", mailFrame, "TOPRIGHT", 5, 0)
        else
            tooltip:SetPoint("TOPLEFT", MailFrame, "TOPRIGHT", 5, 0)
        end
    end

    local y = tooltip:AddHeader();
    tooltip:SetCell(y, 1, L["Item Send Queue"], tooltip:GetFont(), "CENTER", 2)

    tooltip:AddLine(" ")
    if sendCache and next(sendCache) then
        local itemLink, itemText, texture, qty, info
        for bag, slots in pairs(sendCache) do
            for slot in pairs(slots) do
                itemLink = GetContainerItemLink(bag, slot)
                if itemLink then
                    if C_Container then
                        info = C_Container.GetContainerItemInfo(bag, slot)
                        itemText = info.itemName
                        texture = info.iconFileID
                        qty = info.stackCount
                    else
                        if itemLink then
                            itemText = GetItemInfo(itemLink)
                            texture, qty = GetContainerItemInfo(bag, slot)
                        end
                    end
                    if qty and qty > 1 then
                        itemText = fmt("|T%s:18|t |cffffd200%s (%d)|r", texture, itemText, qty)
                    elseif itemText then
                        itemText = fmt("|T%s:18|t |cffffd200%s|r", texture, itemText)
                    else
                        itemText = itemLink -- shouldn't happen
                    end
                    local y = _addIndentedCell(tooltip, itemText, 5, function(self)
                        onSendQueueItemSelect(bag, slot)
                    end)
                    local recipient
                    if S.sendDest == '' or not S.sendDest then
                        recipient = (rulesCacheDest(itemLink) or self.db.char.defaultDestination)
                        if not recipient or strlen(recipient) == 0 then
                            recipient = color(L["Missing"], "ff0000")
                        else
                            recipient = color(recipient, "80ff80")
                        end
                    else
                        recipient = color(S.sendDest, "00d2ff")
                    end
                    tooltip:SetCell(y, 2, recipient, tooltip:GetFont())
                end
            end
        end
    else
        _addIndentedCell(tooltip, color(L["No items selected"], "ffd200"), 5)
    end

    tooltip:AddLine(" ")

    local y = tooltip:AddLine();
    tooltip:SetCell(y, 1, color(L["Drop items here for Sending"], "ffd200"), tooltip:GetFont(), "CENTER", 2)
    tooltip:SetLineScript(y, "OnReceiveDrag", onDropClick)
    tooltip:SetLineScript(y, "OnMouseUp", onDropClick)
    tooltip:AddLine(" ")

    if sendCache and next(sendCache) then
        _addIndentedCell(tooltip, color(L["Clear"], "ffd200"), 5, sendCacheClearByUser)
        if SendMailMailButton:IsEnabled() and SendMailMailButton:IsEnabled() ~= 0 then
            _addIndentedCell(tooltip, color(L["Send"], "ffd200"), 5, onSendClick)
        else
            _addIndentedCell(tooltip, color(L["Send"], "7f7f7f"), 5)
        end
    else
        _addIndentedCell(tooltip, color(L["Clear"], "7f7f7f"), 5)
        _addIndentedCell(tooltip, color(L["Send"],  "7f7f7f"), 5)
    end
    tooltip:AddLine(" ")

    _addIndentedCell(tooltip, color(L["Close"], "ffd200"), 5, BulkMail.HideSendQueueGUI, BulkMail)
    _addIndentedCell(tooltip, color(L["Try the new window"], "00d2ff"), 5, function() mod:SwitchSendUI("modern") end)
    y = tooltip:AddLine(" ")
    y = tooltip:AddLine(L["Alt-Right Click item to add/remove."])
    y = tooltip:AddLine(L["Alt-Left Click item to bulk add/remove."])
    tooltip:SetFrameStrata("FULLSCREEN")
    tooltip:SetClampedToScreen(true)
    _createOrAttachRecipientBar(tooltip)
    tooltip:Show()
    -- UpdateScrolling needs valid bounds, so call after Show()
    if tooltip:GetTop() then
        local sizeMode = not mod.db.profile.freePosition and mod.db.profile.sizeMode or "free"
        local mailFrameH
        if sizeMode == "match" or sizeMode == "max" then
            local mailFrame = MagicUtil:GetMailFrame()
            if mailFrame and mailFrame:GetHeight() and mailFrame:GetHeight() > 0 then
                mailFrameH = mailFrame:GetHeight() / tooltip:GetScale()
            end
        end

        if mailFrameH and (sizeMode == "match" or sizeMode == "max") then
            tooltip:UpdateScrolling(mailFrameH)
        else
            tooltip:UpdateScrolling(UIParent:GetHeight() / tooltip:GetScale() * 0.8)
        end

        if sizeMode == "match" and mailFrameH then
            tooltip:SetHeight(mailFrameH)
        end
    end
    _showModernTip(tooltip)
end

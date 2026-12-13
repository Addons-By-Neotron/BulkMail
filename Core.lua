local addonName, ns = ...
local S = ns.state
local mod, self, BulkMail = BulkMail, BulkMail, BulkMail

local VERSION =  " @project-version@"
local LibStub = LibStub
local L        = LibStub("AceLocale-3.0"):GetLocale("BulkMail", false)
local abacus   = LibStub("LibAbacus-3.0")
local LD       = LibStub("LibDropdown-1.0")
local AC       = LibStub("AceConfig-3.0")
local ACD      = LibStub("AceConfigDialog-3.0")
local DB       = LibStub("AceDB-3.0")
local LDB      = LibStub("LibDataBroker-1.1", true)
local MagicUtil = LibStub("LibMagicUtil-1.0")
local _G = _G
local strsub = string.sub
local tinsert = table.insert
local tremove = table.remove
local fmt = string.format
local IsAltKeyDown = IsAltKeyDown
local IsControlKeyDown = IsControlKeyDown
local IsShiftKeyDown = IsShiftKeyDown
local MoneyInputFrame_GetCopper = MoneyInputFrame_GetCopper
local SendMailCODButton =  SendMailCODButton
local MailFrame = MailFrame
local MailFrameTab1 = MailFrameTab1
local MailFrameTab2 = MailFrameTab2
local strlen = strlen
local strsplit = strsplit
local SendMailMailButton = SendMailMailButton
local SendMailMoney = SendMailMoney
local SendMailNameEditBox = SendMailNameEditBox
local SendMailSendMoneyButton = SendMailSendMoneyButton
local SendMailSubjectEditBox = SendMailSubjectEditBox
local StaticPopupDialogs = StaticPopupDialogs
local next = next
local pairs = pairs
local tonumber = tonumber
local type = type

local sendCache = ns.sendCache
local GetAddOnInfo = ns.GetAddOnInfo
local GetAddOnMetadata = ns.GetAddOnMetadata
local GetAuctionItemSubClasses = ns.GetAuctionItemSubClasses
local GetItemClassInfo = ns.GetItemClassInfo
local GetNumAddOns = ns.GetNumAddOns
local LoadAddOn = ns.LoadAddOn
local NUM_LE_ITEM_CLASSES = ns.NUM_LE_ITEM_CLASSES
local firstSendMailItemSlot = ns.firstSendMailItemSlot
local new = ns.new
local newHash = ns.newHash
local rulesCacheBuild = ns.rulesCacheBuild
local shadeBagSlot = ns.shadeBagSlot
local updateSendCost = ns.updateSendCost
local userExcluded = ns.userExcluded
local sendCacheRemove = ns.sendCacheRemove
local bulkToggleBagItem = ns.bulkToggleBagItem
local sendCacheToggle = ns.sendCacheToggle
local sendCacheCleanup = ns.sendCacheCleanup
local sendCacheBuild = ns.sendCacheBuild

--[[----------------------------------------------------------------------------
A little color never hurts
------------------------------------------------------------------------------]]
local function color(text, color)
    return fmt("|cff%s%s|r", color, text)
end


--[[----------------------------------------------------------------------------
Setup
------------------------------------------------------------------------------]]

local function _convertAce2ToAce3Realm(realm)
    -- This could be more elegant but I hate lua patterns so ... whatever :P
    startPos = realm:find(" - Horde", 1, true)
    if startPos then
        return "Horde - ".. realm:sub(1, startPos-1)
    end
    startPos = realm:find(" - Alliance", 1, true)
    return "Alliance - ".. realm:sub(1, startPos-1)
end

local function _convertBulkMail2DB()
    if not BulkMail2DB then
        return
    end
    mod:Print("Converting BulkMail 2 configuration...")
    local startPos
    BulkMail3DB = new()
    if BulkMail2DB.realms then
        BulkMail3DB.factionrealm = new()
        for realm, data in pairs(BulkMail2DB.realms) do
            realm = _convertAce2ToAce3Realm(realm)
            BulkMail3DB.factionrealm[realm] = data
        end
    end
    if BulkMail2DB.chars then
        BulkMail3DB.char = new()
        for char, data in pairs(BulkMail2DB.chars) do
            BulkMail3DB.char[char] = data
        end
    end
end

function mod:OnInitialize()
    -- Convert BulkMail2 config to new format
    if not BulkMail3DB then
        _convertBulkMail2DB()
    end
    _convertAce2ToAce3Realm = nil
    _convertBulkMail2DB = nil

    -- New installs start with the modern window. Anyone who already has saved
    -- settings keeps the classic default, so an update never swaps their window.
    -- The flag is saved so the default stays modern for that install.
    local saved = BulkMail3DB
    local modernDefault = saved == nil or (saved.global and saved.global.modernDefault) or false

    self.db = DB:New("BulkMail3DB", {
        factionrealm = {
            autoSendRules = {
                ['*'] = {
                    include = {
                        ['*'] = {},
                    },
                    exclude = {
                        ['*'] = {},
                    },
                },
            },
        },
        realm = {
            -- shared by both factions when shareMode == "merged" (retail only)
            autoSendRules = {
                ['*'] = {
                    include = {
                        ['*'] = {},
                    },
                    exclude = {
                        ['*'] = {},
                    },
                },
            },
        },
        char = {
            isSink = false,
            attachMulti = true,
            globalExclude = {
                ['*'] = {}
            },
        },
        global = {
            characters = {},         -- normalized name -> "Name-Realm", every character seen
        },
        profile = {
            ownCharactersOnly = true,
            confirmOtherRecipients = true,
            blizzardSendsQueue = true,
            sizeMode = "free",
            freePosition = false,
            savedPos = nil,
            uiStyle = modernDefault and "modern" or "legacy",    -- send queue window: "legacy" (LibQTip) or "modern"
        },
    }, "Default")
    if modernDefault then
        self.db.global.modernDefault = true
        self.db.global.modernTipSeen = true   -- nothing to advertise
    end
    self.db.char.minItemLevel= self.db.char.minItemLevel or 1
    self.db.char.minItemLevelMisc = self.db.char.minItemLevelMisc or 1
    S.destCache = new()  -- destinations for which we have rules (or are going to add rules)
    S.reverseDestCache = new()  -- integer-indexed table of destinations
    self:SelectRuleStore()  -- sets autoSendRules: per faction, or shared per realm on retail
    self:CheckFactionSharing()

    S.globalExclude = self.db.char.globalExclude  -- local variable for speed/convenience


    local obsoletes
    if GetItemClassInfo(Enum.ItemClass.Battlepet) then
        -- retail
        obsoletes = newHash(
                Enum.ItemClass.Reagent, true,
                Enum.ItemClass.Projectile, true,
                Enum.ItemClass.Quiver, true,
                Enum.ItemClass.Questitem, true, -- can't send quest items
                Enum.ItemClass.Key, true,
                10, true,  -- Money
                14,  true -- Permanent
        )
    else
        -- classic
        obsoletes = newHash(
                (LE_ITEM_CLASS_GEM or Enum.ItemClass.Gem), true,
                (LE_ITEM_CLASS_GLYPH or Enum.ItemClass.Glyph), true,
                (LE_ITEM_CLASS_ITEM_ENHANCEMENT or Enum.ItemClass.ItemEnhancement), true,
                (LE_ITEM_CLASS_WOW_TOKEN or Enum.ItemClass.WoWToken), true,
                (LE_ITEM_CLASS_BATTLEPET or Enum.ItemClass.Battlepet), true,
                (LE_ITEM_CLASS_QUESTITEM or Enum.ItemClass.Questitem), true, -- can't send quest items
                10, true,  -- Money
                14,  true -- Permanent
        )
    end

    S.auctionItemClasses = {}  -- local itemType value association table
    for i = 0, NUM_LE_ITEM_CLASSES-1 do
        if not obsoletes[i] then
            S.auctionItemClasses[i] = GetAuctionItemSubClasses(i)
        end
    end
    S.numItems = 0
    S.rulesAltered = true

    local itemQualities = {}
    for k in pairs(Enum.ItemQuality) do
        local v = Enum.ItemQuality[k]
        if v < Enum.ItemQuality.Rare then
            itemQualities[v] = k
        end
    end
    self.opts = {
        type = 'group',
        handler = mod,
        args = {
            defaultdest = {
                name = L["Default destination"], type = 'input',
                desc = L["Set the default recipient of your AutoSend rules"],
                dialogControl = mod.RECIPIENT_WIDGET,
                get = function() return self.db.char.defaultDestination end,
                set = function(args, dest) self.db.char.defaultDestination = dest end,
            },
            autosend = {
                name = L["Auto Send Commands"], type = 'group',
                desc = L["AutoSend Options"],
                args = {
                    edit = {
                        name = L["Edit Destinations"], type = 'execute',
                        desc = L["Edit AutoSend definitions."],
                        func = function() mod:OpenRulesEditor() end,
                        order = 30,
                    },
                    shareFactions = {
                        name = L["Share rules between factions"], type = 'toggle',
                        width = "full",
                        desc = L["Share one set of AutoSend rules between your Alliance and Horde characters on this realm."],
                        hidden = function() return not mod:IsCrossFactionMailSupported() end,
                        get = function() return self.db.realm.shareMode == "merged" end,
                        set = function(_, v)
                            if v then mod:OpenShareWizard() else mod:StopSharingRules() end
                        end,
                        confirm = function(_, v)
                            if not v then
                                return L["Stop sharing rules? Each faction keeps its own copy of the current rules."]
                            end
                            return false
                        end,
                        order = 50,
                    },
                    mergeFactions = {
                        name = L["Merge factions"], type = 'execute',
                        desc = L["Share one set of AutoSend rules between your Alliance and Horde characters on this realm."],
                        hidden = function()
                            return not mod:IsCrossFactionMailSupported() or self.db.realm.shareMode == "merged"
                        end,
                        func = function() mod:OpenShareWizard() end,
                        order = 36,
                    },
                    clear = {
                        name = L["Clear Realm rules"], type = 'execute',
                        desc = L["Clear all rules for this realm."],
                        func = function()
                            for i in pairs(S.autoSendRules) do
                                S.autoSendRules[i] = nil
                            end
                            wipe(S.destCache)
                            wipe(S.reverseDestCache)
                            S.rulesAltered = true
                            mod:RefreshRulesEditor() end,
                        confirm = true,
                        order = 40
                    },
                },
            },
            sink = {
                name = L["Sink"], type = 'toggle',
                desc = L["Disable AutoSend queue auto-filling for this character."],
                get = function() return self.db.char.isSink end,
                set = function(args,v) self.db.char.isSink = v end,
                order = 4000,
            },
            toggleRow1 = { name = "", type = 'description', width = "full", order = 4050 },
            attachmulti = {
                name = L["Attach multiple items"], type = 'toggle',
                desc = L["Attach as many items as possible per mail."],
                get = function() return self.db.char.attachMulti end,
                set = function(args, v) self.db.char.attachMulti = v end,
                width = 1.5,
                order = 4100,
            },
            attachItemLevelMin = {
                name = L["Min Matched Equipped Quality"], type = 'select',
                desc = L["The minimum quality level matched for automatic destinations for equippable items / gear."],
                values = itemQualities,
                get = function() return self.db.char.minItemLevel  end,
                set = function(args, v) self.db.char.minItemLevel = v end,
            },
            attachItemLevelMinMisc = {
                name = L["Min Matched Quality"], type = 'select',
                desc = L["The minimum quality level matched for automatic destinations."],
                values = itemQualities,
                get = function() return self.db.char.minItemLevelMisc  end,
                set = function(args, v) self.db.char.minItemLevelMisc = v end,
            },
            ownCharactersOnly = {
                name = L["My characters only"], type = 'toggle',
                desc = L["Limit name suggestions in the mail To: field to your own characters and AutoSend destinations."],
                get = function() return self.db.profile.ownCharactersOnly end,
                set = function(_, v) mod:SetOwnCharactersOnly(v) end,
                width = 1.5,
                order = 4200,
            },
            toggleRow2 = { name = "", type = 'description', width = "full", order = 4250 },
            confirmOtherRecipients = {
                name = L["Confirm other players"], type = 'toggle',
                desc = L["Ask before sending mail to a character that is not yours or an AutoSend destination."],
                get = function() return self.db.profile.confirmOtherRecipients end,
                set = function(_, v) self.db.profile.confirmOtherRecipients = v end,
                width = 1.5,
                order = 4300,
            },
            blizzardSendsQueue = {
                name = L["Blizzard Send sends queue"], type = 'toggle',
                desc = L["Clicking the Send button in the default mail window also sends the BulkMail queue. When off, only the BulkMail Send button sends the queue."],
                get = function() return self.db.profile.blizzardSendsQueue end,
                set = function(_, v) self.db.profile.blizzardSendsQueue = v end,
                width = 1.5,
                order = 4400,
            },
            uiStyle = {
                name = L["Send Queue Window"],
                type = 'select',
                desc = L["Classic is the compact list. Modern groups the queue by recipient, shows why each item is queued and can queue gold."],
                values = {
                    legacy = L["Classic"],
                    modern = L["Modern"],
                },
                get = function() return self.db.profile.uiStyle end,
                set = function(_, v) mod:SwitchSendUI(v) end,
                order = 2400,
            },
            sizeMode = {
                name = L["Window Size"],
                type = 'select',
                desc = L["How the window height is determined. Match sets height to mail frame. Max limits height to mail frame. Free sizes to content."],
                values = {
                    free = L["Free"],
                    match = L["Match Mail Frame"],
                    max = L["Max Mail Frame"],
                },
                get = function() return self.db.profile.sizeMode end,
                set = function(_, v) self.db.profile.sizeMode = v mod:RefreshSendQueueGUI() end,
                disabled = function() return self.db.profile.freePosition or self.db.profile.uiStyle == "modern" end,
                order = 2500,
            },
            freePosition = {
                name = L["Free Position"],
                type = 'toggle',
                desc = L["Disable automatic anchoring to the mail frame. The window will remember its position when dragged."],
                get = function() return self.db.profile.freePosition end,
                set = function(_, v)
                    self.db.profile.freePosition = v
                    if not v then
                        self.db.profile.savedPos = nil
                        self.db.profile.modernPos = nil
                    end
                    mod:RefreshSendQueueGUI()
                end,
                order = 3000,
            },
        },
    }

    -- set up LDB
    if LDB then
        self.ldb =
        LDB:NewDataObject("BulkMail",
                {
                    type =  "data source",
                    label = L["Bulk Mail"]..VERSION,
                    icon = [[Interface\Addons\BulkMail2\icon]],
                    tooltiptext = color(L["Bulk Mail"]..VERSION.."\n\n", "ffff00")..color(L["Hint: Click to show the AutoSend Rules editor."].."\n"..
                            L["Middle click to open the config panel."].."\n"..
                            L["Right click to open the config menu."], "ffd200"),
                    OnClick = function(clickedframe, button)
                        if button == "LeftButton" then
                            mod:ToggleRulesEditor()
                        elseif button == "MiddleButton" then
                            mod:ToggleConfigDialog()
                        elseif button == "RightButton" then
                            mod:OpenConfigMenu(clickedframe)
                        end
                    end,
                })
    end

    self._mainConfig = self:OptReg(L["Bulk Mail"]..VERSION, self.opts,  { "bm", "bulkmail" })

    -- LoD PT31 Sets; yanked from Baggins
    local PT31Modules
    for i = 1, GetNumAddOns() do
        local metadata = GetAddOnMetadata(i, "X-PeriodicTable-3.1-Module")
        if metadata then
            local name, _, _, enabled = GetAddOnInfo(i)
            if enabled then
                LoadAddOn(name)
            end
        end
    end
end

function mod:OnEnable()
    self:RegisterEvent('MAIL_SHOW')
    self:RegisterEvent('MAIL_CLOSED')
    self:RegisterEvent('PLAYER_ENTERING_WORLD')
    if not _G.GetContainerItemInfo then
        self:RegisterEvent('PLAYER_INTERACTION_MANAGER_FRAME_HIDE')
    end
    self:RecordCharacter()
    if self:IsShareDecisionPending() then
        self:Print(L["Your Alliance and Horde characters on this realm have separate AutoSend rules. Open the rules editor to merge them or keep them separate."])
    end
    -- Handle being LoD loaded while at the mailbox
    if MailFrame:IsVisible() then
        self:MAIL_SHOW()
    end
end

function mod:OnDisable()
    self:UnregisterAllEvents()
    self:UnhookAll()
end

--[[----------------------------------------------------------------------------
Events
------------------------------------------------------------------------------]]

function mod:PLAYER_INTERACTION_MANAGER_FRAME_HIDE(_, type)
    if type == Enum.PlayerInteractionType.MailInfo then
        mod:MAIL_CLOSED()
    end
end

function mod:MAIL_SHOW()
    -- Allow TSM frame detection to re-scan (TSM may create its frame lazily)
    MagicUtil:ResetTSMFrameCache()
    self:UpdateMailAutoComplete()
    if not S.mailIsVisible then
        S.mailIsVisible = true
        if S.rulesAltered then rulesCacheBuild() end
        -- Pick by bag frame system, not by ContainerFrameItemButton_OnModifiedClick:
        -- other addons may define that global on clients using the modern bag frames (Forever).
        if ContainerFrame_Update and ContainerFrameItemButton_OnModifiedClick then
            self:SecureHook('ContainerFrameItemButton_OnModifiedClick')
            self:SecureHook('ContainerFrame_Update')
        elseif ContainerFrameUtil_EnumerateContainerFrames then
            self:SecureHook('HandleModifiedItemClick')
            for _, frame in ContainerFrameUtil_EnumerateContainerFrames() do
                if type(frame.Update) == "function" then
                    self:SecureHook(frame, "Update", 'ContainerFrame_Update')
                end
            end
        end
        self:SecureHook('SendMailFrame_CanSend')
        self:SecureHook('MoneyInputFrame_OnTextChanged', SendMailFrame_CanSend)
        self:SecureHook('SetItemRef')
        self:RawHookScript(SendMailMailButton, 'OnClick', 'SendMailMailButton_OnClick')
        self:RawHookScript(MailFrameTab1, 'OnClick', 'MailFrameTab1_OnClick')
        self:RawHookScript(MailFrameTab2, 'OnClick', 'MailFrameTab2_OnClick')
        self:HookScript(SendMailNameEditBox, 'OnTextChanged', 'SendMailNameEditBox_OnTextChanged')
        self:RawHookScript(SendMailNameEditBox, 'OnTabPressed', 'SendMailNameEditBox_OnTabPressed')
        self:RegisterEvent('MAIL_SEND_SUCCESS')
        self:RegisterEvent('SECURE_TRANSFER_CANCEL')
        self:RegisterEvent('SECURE_TRANSFER_CONFIRM_SEND_MAIL')
        self:RegisterEvent('UI_ERROR_MESSAGE')
        self:RegisterEvent('UI_INFO_MESSAGE')
        self:RegisterEvent('MAIL_FAILED')

        SendMailMailButton:Enable()
        
        --[[
        -- This should have its own config option somewhere.
        -- Ideally, this operation should be done without the
        -- mail window opening to the user. The user should
        -- simply hold shift, right click on the mailbox,
        -- and BulkMail mails all items without ever opening
        -- the mail frame to the user. The only thing the user
        -- would see is 'Mail Sent' along with the sound.
        
        -- Note: There should likely be a config option to print
        -- to the chat frame of what items were sent and to where.
        ]]--
        if IsShiftKeyDown() then
            mod:MailFrameTab2_OnClick(MailFrameTab2)
            mod:SendMailMailButton_OnClick(MailFrameTab2)
        end
    end
    -- Watch for mail frame changes (e.g. TSM toggling between its UI and the default)
    mod._lastMailFrame = nil
    if not mod._mailFrameWatcher then
        mod._mailFrameWatcher = self:ScheduleRepeatingTimer("CheckMailFrameChanged", 0.2)
    end
end

function mod:CheckMailFrameChanged()
    local mailFrame, isTSM = MagicUtil:GetMailFrame()
    if mailFrame ~= mod._lastMailFrame then
        mod._lastMailFrame = mailFrame
        if isTSM then
            -- TSM active: always show the send queue alongside inbox
            rulesCacheBuild()
            sendCacheBuild(SendMailNameEditBox:GetText())
            self:ShowSendQueueGUI()
        else
            -- Switching to normal UI: show send queue only if on Send tab
            if SendMailFrame and SendMailFrame:IsShown() then
                self:ShowSendQueueGUI()
            elseif mod.sendQueueTooltip then
                self:HideSendQueueGUI()
            end
        end
    end
end

function mod:MAIL_CLOSED()
    if S.mailIsVisible then
        S.mailIsVisible = nil
        if mod._mailFrameWatcher then
            self:CancelTimer(mod._mailFrameWatcher)
            mod._mailFrameWatcher = nil
        end
        mod._lastMailFrame = nil
        self:UnhookAll()
        sendCacheCleanup()
        wipe(userExcluded)
        ns.model.clearGold()
        self:HideSendQueueGUI()
        self:StopBulkSend()
    end
end

BulkMail.PLAYER_ENTERING_WORLD = BulkMail.MAIL_CLOSED  -- MAIL_CLOSED doesn't get called if, for example, the player accepts a port with the mail window open

--[[----------------------------------------------------------------------------
Hooks
------------------------------------------------------------------------------]]
function mod:ContainerFrameItemButton_OnModifiedClick(frame, button)
    mod:HandleItemClick(button, frame:GetParent():GetID(), frame:GetID())
end

function mod:HandleItemClick(button, bag, slot, itemLink)
    local handled = false
    if IsControlKeyDown() and IsShiftKeyDown() then
        self:QuickSend(bag, slot, itemLink)
        handled = true
    elseif IsAltKeyDown() then
        if button == "LeftButton" then
            bulkToggleBagItem(bag, slot, itemLink)
        else
            sendCacheToggle(bag, slot)
        end
        handled = true
    elseif not IsShiftKeyDown() then
        sendCacheRemove(bag, slot)
        handled = true
    end
    return handled
end

function mod:HandleModifiedItemClick(itemLink, itemLocation)
    if itemLocation ~= nil then
        local bag, slot = itemLocation:GetBagAndSlot()
        mod:HandleItemClick(GetMouseButtonClicked(), bag, slot, itemLink)
    end
end


function mod:SendMailFrame_CanSend()
    if sendCache and next(sendCache) or ns.model.hasGold() or firstSendMailItemSlot() or SendMailSendMoneyButton:GetChecked() and MoneyInputFrame_GetCopper(SendMailMoney) > 0 then
        SendMailMailButton:Enable()
        SendMailCODButton:Enable()
    end
end

function mod:ContainerFrame_Update(...)
    local frame = ...
    local bag = tonumber(strsub(frame:GetName(),15))
    if bag then bag = bag - 1 else return end
    if bag and sendCache and sendCache[bag] then
        for slot, send in pairs(sendCache[bag]) do
            if send then
                shadeBagSlot(bag,slot,true)
            end
        end
    end
end

-- This allows for ctrl-clicking name links to fill the To: field.  Contributed by bigzero.
function mod:SetItemRef(link, ...)
    if SendMailNameEditBox:IsVisible() and IsControlKeyDown() then
        if strsub(link, 1, 6) == 'player' then
            local name = strsplit(":", strsub(link, 8))
            if name and strlen(name) > 0 then
                SendMailNameEditBox:SetText(name)
            end
        end
    end
end

-- The To: box of the queue window that is showing: the modern window's, or
-- the bar under the classic queue.
-- nil when neither shows: a hidden box can hold an old name, and committing
-- that would send the queue to the wrong character.
function ns.recipientBox()
    local box = ns.modernToBox
    if box and box:IsVisible() then return box end
    local bar = mod._recipientBar
    if bar and bar.editBox and bar:IsVisible() then return bar.editBox end
end

function mod:SendMailMailButton_OnClick(frame, a1)
    if S.sendRun then
        -- Already sending. A click while no mail is on its way (a question is
        -- still up, say) ends that run so the button can't get stuck.
        self:CancelSend()
        return
    end
    S.cacheLock = true
    -- Commit recipient bar if it has uncommitted text
    local toBox = ns.recipientBox()
    if toBox then
        local barText = toBox:GetText()
        if barText and barText ~= "" then
            mod._updatingRecipient = true
            SendMailNameEditBox:SetText(barText)
            mod._updatingRecipient = nil
        end
    end
    S.sendDest = SendMailNameEditBox:GetText()
    -- frame is SendMailMailButton only when the Blizzard Send button was clicked
    local bulk = frame ~= SendMailMailButton or self.db.profile.blizzardSendsQueue
    if bulk and (firstSendMailItemSlot() or sendCache and next(sendCache) or ns.model.hasGold()) then
        self:SendQueue()
    else
        if SendMailSendMoneyButton:GetChecked() and MoneyInputFrame_GetCopper(SendMailMoney) and SendMailSubjectEditBox:GetText() == '' and (not sendCache or not next(sendCache)) then
            SendMailSubjectEditBox:SetText(abacus:FormatMoneyFull(MoneyInputFrame_GetCopper(SendMailMoney)))
            if SendMailNameEditBox:GetText() == '' then
                if self.db.char.defaultDestination then
                    SendMailNameEditBox:SetText(self.db.char.defaultDestination)
                else
                    self:Print(L["No default destination set."])
                    self:Print(L["Enter a name in the To: field or set a default destination with |cff00ffaa/bulkmail defaultdest|r."])
                end
            end
        end
        local dest = SendMailNameEditBox:GetText()
        if dest ~= '' and not self:CheckRecipient(dest, function()
                    _G.this = SendMailMailButton
                    self.hooks[frame].OnClick(frame, a1)
                end, function() S.cacheLock = false end) then
            return
        end
        _G.this = SendMailMailButton
        return self.hooks[frame].OnClick(frame, a1)
    end
end

function mod:MailFrameTab1_OnClick(frame, a1)
    self:HideSendQueueGUI()
    return self.hooks[frame].OnClick(frame, a1)
end

function mod:MailFrameTab2_OnClick(frame, a1)
    rulesCacheBuild()
    sendCacheBuild(SendMailNameEditBox:GetText())
    self:ShowSendQueueGUI()
    self:ScheduleTimer(updateSendCost, 0.01)
    return self.hooks[frame].OnClick(frame, a1)
end

function mod:SendMailNameEditBox_OnTabPressed(frame, ...)
    local list = AutoCompleteBox
    if list and list:IsShown() and list.parent == frame and not IsShiftKeyDown() then
        self:AutoCompleteTab(frame)
        return
    end
    self.hooks[frame].OnTabPressed(frame, ...)
end

-- Post-hook (HookScript), so Blizzard's own handler and its name
-- autocomplete run untouched.
function mod:SendMailNameEditBox_OnTextChanged(frame, a1)
    local text = SendMailNameEditBox:GetText()
    -- A send puts each mail's recipient in the box and the player's own text
    -- back afterwards. That is no change of destination, and rebuilding for
    -- it would drop items the player queued by hand.
    local changed = text ~= S.sendDest
    S.sendDest = S.cacheLock and S.sendDest or text
    if changed or a1 then sendCacheBuild(text) end
    -- Sync recipient bar if it wasn't the source of the change
    -- During a send the name box shows each mail's recipient; the bar keeps
    -- the player's own text.
    local box = ns.recipientBox()
    if not mod._updatingRecipient and not S.sendRun and box and box:GetText() ~= text then
        mod._updatingRecipient = true
        box:SetText(text)
        mod._updatingRecipient = nil
    end
end

--[[----------------------------------------------------------------------------
Public Functions
------------------------------------------------------------------------------]]
function mod:AddDestination(dest)
    local _ = S.autoSendRules[dest]  -- trigger the table creation by accessing it
    S.destCache[dest] = true
    tinsert(S.reverseDestCache, dest)
    S.rulesAltered = true
end

function mod:RemoveDestination(dest)
    S.autoSendRules[dest] = nil
    S.destCache[dest] = nil
    for i=1, #S.reverseDestCache do
        if S.reverseDestCache[i] == dest then
            tremove(S.reverseDestCache, i)
            S.rulesAltered = true
            break
        end
    end
end

--[[----------------------------------------------------------------------------
StaticPopups
------------------------------------------------------------------------------]]
StaticPopupDialogs['BULKMAIL_REMOVE_DESTINATION'] = {
    text = L["BulkMail - Confirm removal of destination"],
    button1 = L["Accept"], button2 = L["Cancel"],
    OnAccept = function(self)
        if self.data then
            mod:RemoveDestination(self.data)
            S.rulesAltered = true
            mod:RefreshRulesEditor()
        end
    end,
    timeout = 0, exclusive = 1, hideOnEscape = 1,
}


-- Convenience function for registering options tables
function mod:OptReg(optname, tbl, cmd)
    local regtable
    local configPanes = self.configPanes or new()
    self.configPanes = configPanes
    AC:RegisterOptionsTable(optname, tbl, cmd)
    regtable = ACD:AddToBlizOptions(optname, L["Bulk Mail"])
    configPanes[#configPanes+1] = optname
    return regtable
end

function mod:OpenConfigMenu(parentframe)
    -- create the menu
    local frame = LD:OpenAce3Menu(mod.opts)

    -- Anchor the menu to the mouse
    frame:SetPoint("TOPLEFT", parentframe, "BOTTOMLEFT", 0, 0)
    frame:SetFrameLevel(parentframe:GetFrameLevel()+100)
end

function mod:ToggleConfigDialog()
    InterfaceOptionsFrame_OpenToCategory(self._mainConfig)
end

-- Shared with the other files
ns.color = color

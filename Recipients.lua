local addonName, ns = ...
local S = ns.state
local mod, self, BulkMail = BulkMail, BulkMail, BulkMail

local VERSION =  " @project-version@"
local LibStub = LibStub
local L        = LibStub("AceLocale-3.0"):GetLocale("BulkMail", false)
local MagicUtil = LibStub("LibMagicUtil-1.0")
local strmatch = string.match
local fmt = string.format
local IsShiftKeyDown = IsShiftKeyDown
local UnitName = UnitName
local SendMailNameEditBox = SendMailNameEditBox
local ipairs = ipairs
local pairs = pairs
local type = type

--[[----------------------------------------------------------------------------
Recipients: autocomplete limited to your own characters, and a confirmation
before mailing anyone else.
------------------------------------------------------------------------------]]
local function setupRecipients()
    local strlower = string.lower
    local tsort = table.sort
    local Flags = Enum and Enum.AutoCompleteEntryFlag
    local ACCOUNT_CHARACTER = Flags and Flags.AccountCharacter or 0x80
    local PRIORITY_ACCOUNT = Enum and Enum.AutoCompletePriority and Enum.AutoCompletePriority.AccountCharacter or 5
    local autoCompleteResults = (C_AutoComplete and C_AutoComplete.GetAutoCompleteResults) or GetAutoCompleteResults
    local approvedThisSession = {}
    local blizzardSource  -- SendMailNameEditBox's own autocomplete, while we override it

    -- WoW Forever has no realms: names are unique, can hold spaces, and the
    -- client's realm name is an internal string that comes and goes. There
    -- a character is known by its name alone.
    local build = select(4, GetBuildInfo()) or 0
    local noRealms = (WOW_PROJECT_CAMELOT and WOW_PROJECT_ID == WOW_PROJECT_CAMELOT)
        or (build >= 16000 and build < 17000) or false

    -- Forever: drop a "-realm" tail the client or an older version added.
    local function stripRealm(name)
        local normalized = GetNormalizedRealmName and GetNormalizedRealmName()
        local plain = (GetRealmName and GetRealmName() or ""):gsub("[%s%-]", "")
        for _, realm in ipairs({ normalized or "", plain, "" }) do
            local tail = "-" .. realm
            if #name > #tail and name:sub(-#tail) == tail then
                return name:sub(1, -#tail - 1)
            end
        end
        return name
    end

    local function currentRealm()
        local realm = GetNormalizedRealmName and GetNormalizedRealmName()
        if not realm or realm == "" then
            realm = (GetRealmName() or ""):gsub("[%s%-]", "")
        end
        return realm
    end

    -- "Name" or "Name-Realm" -> "name-realm" (realm without spaces or dashes)
    local function normalize(name)
        name = strmatch(name or "", "^%s*(.-)%s*$")
        if name == "" then return nil end
        if noRealms then return strlower(stripRealm(name)) end
        local char, realm = strmatch(name, "^(.-)%-(.+)$")
        if not char or char == "" then
            char, realm = name, currentRealm()
        end
        realm = realm:gsub("[%s%-]", "")
        return strlower(char .. "-" .. realm)
    end

    -- Remembers every character that logs in with BulkMail enabled.
    function mod:RecordCharacter()
        local name = (GetUnitName and GetUnitName("player")) or UnitName("player")
        if noRealms then
            -- Older versions stored "Name-realm" under a realm that kept
            -- changing, so one character got several entries. Stored realms
            -- never hold a dash: everything after the last one goes.
            local clean = {}
            for _, full in pairs(self.db.global.characters) do
                local char = strmatch(full, "^(.*)%-[^%-]*$") or full
                if char ~= "" then clean[strlower(char)] = char end
            end
            if name and name ~= "" then clean[strlower(name)] = name end
            self.db.global.characters = clean
            return
        end
        local key = normalize(name)
        if key then
            self.db.global.characters[key] = name .. "-" .. currentRealm()
        end
    end

    local function isOwnCharacter(dest)
        local key = normalize(dest)
        if not key then return false end
        if mod.db.global.characters[key] then return true end
        if autoCompleteResults then
            local cursor = strlenutf8 and strlenutf8(dest) or #dest
            local ok, results = pcall(autoCompleteResults, dest, 10, cursor, true, ACCOUNT_CHARACTER, 0)
            if ok and type(results) == "table" then
                for _, r in ipairs(results) do
                    if r.name and normalize(r.name) == key then return true end
                end
            end
        end
        return false
    end

    local function isTrusted(dest)
        local key = normalize(dest)
        if not key then return true end
        if approvedThisSession[key] then return true end
        for d in pairs(S.destCache) do
            if normalize(d) == key then return true end
        end
        local default = mod.db.char.defaultDestination
        if default and normalize(default) == key then return true end
        return isOwnCharacter(dest)
    end

    -- For the queue window: is this one of ours, or a known destination?
    ns.isTrustedRecipient = isTrusted

    -- A name without a realm that the mail server did not find here: if
    -- exactly one of the player's own characters on another realm has that
    -- name, returns its full "Name-Realm". Otherwise nil.
    function ns.ownCharacterElsewhere(name)
        name = strmatch(name or "", "^%s*(.-)%s*$")
        if noRealms or name == "" or name:find("-", 1, true) then return end
        local want, realm = strlower(name), strlower(currentRealm())
        local found
        for _, full in pairs(mod.db.global.characters) do
            local char, r = strmatch(full, "^(.-)%-(.+)$")
            if char and strlower(char) == want and strlower(r) ~= realm then
                if found then return end  -- more than one: don't guess
                found = full
            end
        end
        return found
    end

    local function notifyOptions()
        local registry = LibStub("AceConfigRegistry-3.0", true)
        if registry then registry:NotifyChange(L["Bulk Mail"] .. VERSION) end
    end

    -- Returns true when mail to dest may go out right away. Otherwise asks,
    -- and calls proceed() or cancel() once the user has answered.
    function mod:CheckRecipient(dest, proceed, cancel)
        if not self.db.profile.confirmOtherRecipients or isTrusted(dest) then return true end
        MagicUtil:ShowConfirmDialog({
            text = fmt(L["%s is not one of your characters. Send the mail anyway?"], dest),
            acceptText = L["Send"],
            checkboxText = L["Don't ask again"],
            onAccept = function(dontAsk)
                approvedThisSession[normalize(dest)] = true
                if dontAsk then
                    mod.db.profile.confirmOtherRecipients = false
                    notifyOptions()
                    mod:Print(L["You won't be asked again. Turn on Confirm other players in the options to undo this."])
                end
                proceed()
            end,
            onCancel = cancel,
        })
        return false
    end

    -- Autocomplete source: the game's results, plus characters BulkMail has
    -- seen and AutoSend destinations that start with the typed text.
    local function recipientSource(text, numResults, cursorPosition, allowFullMatch, include, exclude)
        local results
        if autoCompleteResults then
            results = autoCompleteResults(text, numResults, cursorPosition, allowFullMatch, include, exclude)
        end
        results = type(results) == "table" and results or {}
        if noRealms then
            -- plain names only, each once
            local seen, plain = {}, {}
            for _, r in ipairs(results) do
                if r.name then
                    r.name = stripRealm(r.name)
                    local key = strlower(r.name)
                    if not seen[key] then
                        seen[key] = true
                        plain[#plain + 1] = r
                    end
                end
            end
            results = plain
        end
        local prefix = strlower(text or "")
        if prefix == "" then return results end

        local have = {}
        for _, r in ipairs(results) do
            if r.name then have[normalize(r.name) or ""] = true end
        end
        local function add(display)
            if #results >= numResults then return end
            local key = normalize(display)
            if key and not have[key] and strlower(display):sub(1, #prefix) == prefix then
                have[key] = true
                results[#results + 1] = { name = display, priority = PRIORITY_ACCOUNT }
            end
        end

        local realm = strlower(currentRealm())
        local names = {}
        for _, full in pairs(mod.db.global.characters) do
            local char, r = strmatch(full, "^(.-)%-(.+)$")
            names[#names + 1] = (char and strlower(r) == realm) and char or full
        end
        tsort(names)
        for _, n in ipairs(names) do add(n) end

        local dests = {}
        for d in pairs(S.destCache) do dests[#dests + 1] = d end
        tsort(dests)
        for _, d in ipairs(dests) do add(d) end
        return results
    end

    function mod:ApplyRecipientAutoComplete(box)
        if not box or not AutoCompleteEditBox_SetAutoCompleteSource then return end
        local include, exclude
        if self.db.profile.ownCharactersOnly then
            include, exclude = ACCOUNT_CHARACTER, 0
        elseif AUTOCOMPLETE_LIST and AUTOCOMPLETE_LIST.MAIL then
            include, exclude = AUTOCOMPLETE_LIST.MAIL.include, AUTOCOMPLETE_LIST.MAIL.exclude
        else
            return
        end
        AutoCompleteEditBox_SetAutoCompleteSource(box, recipientSource, include, exclude)
    end

    function mod:SetOwnCharactersOnly(value)
        self.db.profile.ownCharactersOnly = value and true or false
        self:UpdateMailAutoComplete()
        notifyOptions()
    end

    -- Blizzard's Tab only moves the highlight through the suggestions and
    -- Enter takes it. Tab takes the highlighted name here; Shift-Tab and the
    -- arrow keys still move through the list. Returns true when handled.
    function mod:AutoCompleteTab(box)
        local list = AutoCompleteBox
        if list and list:IsShown() and list.parent == box and not IsShiftKeyDown()
            and AutoCompleteEditBox_OnEnterPressed then
            return AutoCompleteEditBox_OnEnterPressed(box)
        end
        return AutoCompleteEditBox_OnTabPressed and AutoCompleteEditBox_OnTabPressed(box)
    end

    -- Blizzard's To: field is only touched while the option is on, so other
    -- mail addons keep their own suggestions otherwise.
    function mod:UpdateMailAutoComplete()
        local box = SendMailNameEditBox
        if box then
            if self.db.profile.ownCharactersOnly then
                if not blizzardSource then
                    blizzardSource = { source = box.autoCompleteSource, params = box.autoCompleteParams }
                end
                self:ApplyRecipientAutoComplete(box)
            elseif blizzardSource then
                box.autoCompleteSource, box.autoCompleteParams = blizzardSource.source, blizzardSource.params
                blizzardSource = nil
            end
        end
        if self._recipientBar then
            self:ApplyRecipientAutoComplete(self._recipientBar.editBox)
            if self._recipientBar.ownOnly then
                self._recipientBar.ownOnly:SetChecked(self.db.profile.ownCharactersOnly)
            end
        end
        if self._destInput then self:ApplyRecipientAutoComplete(self._destInput) end
    end

    -- An AceGUI edit box with name completion, for name fields in the
    -- options (dialogControl = RECIPIENT_WIDGET). It wraps AceGUI's own
    -- EditBox and adds the autocomplete handlers on top of its scripts.
    local AceGUI = LibStub("AceGUI-3.0", true)
    if AceGUI and AutoCompleteEditBox_SetAutoCompleteSource then
        local widgetType = "BulkMail-RecipientEditBox"
        mod.RECIPIENT_WIDGET = widgetType
        AceGUI:RegisterWidgetType(widgetType, function()
            local widget = AceGUI:Create("EditBox")
            widget.type = widgetType
            local box = widget.editbox
            box.addHighlightedText = true
            box.autoCompleteContext = "mail"

            local onEnter = box:GetScript("OnEnterPressed")
            box:SetScript("OnEnterPressed", function(self, ...)
                if AutoCompleteEditBox_OnEnterPressed(self) then return end
                if onEnter then onEnter(self, ...) end
            end)
            local onEscape = box:GetScript("OnEscapePressed")
            box:SetScript("OnEscapePressed", function(self, ...)
                if AutoCompleteEditBox_OnEscapePressed(self) then return end
                if onEscape then onEscape(self, ...) end
            end)
            box:SetScript("OnTabPressed", function(self) mod:AutoCompleteTab(self) end)
            box:SetScript("OnArrowPressed", AutoCompleteEditBox_OnArrowPressed)
            box:HookScript("OnTextChanged", AutoCompleteEditBox_OnTextChanged)
            box:HookScript("OnChar", AutoCompleteEditBox_OnChar)
            box:HookScript("OnKeyDown", AutoCompleteEditBox_OnKeyDown)
            box:HookScript("OnKeyUp", AutoCompleteEditBox_OnKeyUp)
            box:HookScript("OnEditFocusGained", function(self) mod:ApplyRecipientAutoComplete(self) end)
            box:HookScript("OnEditFocusLost", AutoCompleteEditBox_OnEditFocusLost)
            return widget
        end, 1)
    end
end
setupRecipients()

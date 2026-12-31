-- Only run if TTT (with its taint module) is missing
-- This module is pretty much a copy/paste of my TTT taint module
if C_AddOns.IsAddOnLoaded('TalentTreeTweaks') then return; end

local addonName, ns = ...;

local L = ns.L;

--- @type TalentLoadoutManager
local TLM = ns.TLM;

-- the bars MultiActionBar_ShowAllGrids and MultiActionBar_HideAllGrids go over
local ACTION_BAR_NAMES = { 'MultiBarBottomLeft', 'MultiBarBottomRight', 'MultiBarRight', 'MultiBarLeft', 'MultiBar5', 'MultiBar6', 'MultiBar7' };

--- @class TLM_ReduceTaintModule: AceModule, AceHook-3.0
local Module = TLM:NewModule('ReduceTaint', 'AceHook-3.0');

function Module:OnInitialize()
    Menu.ModifyMenu('MENU_CLASS_TALENT_PROFILE', function(dropdown, rootDescription, contextData)
        if not self:IsEnabled() then return; end
        self:OnLoadoutMenuOpen(dropdown, rootDescription);
    end);
    local function hidePopup(editBox)
        editBox:GetParent():Hide();
    end
    self.copyDialogName = 'TalentLoadoutManager_ReduceTaint_CopyTextDialog';
    StaticPopupDialogs[self.copyDialogName] = {
        text = L['CTRL-C to copy %s'],
        button1 = CLOSE,
        --- @param dialog StaticPopupTemplate
        --- @param data string
        OnShow = function(dialog, data)
            --- @type StaticPopupTemplate_EditBox
            local editBox = dialog.GetEditBox and dialog:GetEditBox() or dialog.editBox;
            editBox:SetScript('OnKeyUp', function(_, key)
                AutoCompleteEditBox_OnKeyUp(editBox, key);
                if (dialog.which == self.copyDialogName) and IsControlKeyDown() and ((key == 'C') or (key == 'X')) then
                    dialog:Hide();
                end
            end);
            editBox:SetMaxLetters(0);
            editBox:SetText(data);
            editBox:HighlightText();
        end,
        EditBoxOnEnterPressed = hidePopup,
        EditBoxOnEscapePressed = hidePopup,
        hasEditBox = true,
        editBoxWidth = 240,
        timeout = 0,
        whileDead = true,
        hideOnEscape = true,
        preferredIndex = 3,
    };
end

function Module:OnEnable()
    EventUtil.ContinueOnAddOnLoaded('Blizzard_PlayerSpells', function()
        self:SetupHook();
    end);
end

function Module:OnDisable()
    self:UnhookAll();
end

--- @return PlayerSpellsFrame_TalentsFrame
function Module:GetTalentFrame()
    return PlayerSpellsFrame and PlayerSpellsFrame.TalentsFrame;
end
--- @return PlayerSpellsFrame
function Module:GetTalentContainerFrame()
    return PlayerSpellsFrame;
end
function Module:CopyText(text, optionalTitleSuffix)
    StaticPopup_Show(self.copyDialogName, optionalTitleSuffix or '', nil, text);
end

function Module:SetupHook()
    local talentsTab = self:GetTalentFrame();
    local talentContainerFrame = self:GetTalentContainerFrame();

    self:SecureHook(talentsTab, 'UpdateInspecting', 'OnUpdateInspecting');
    self:ReplaceCopyLoadoutButton(talentsTab);

    self:SecureHookScript(talentContainerFrame, 'OnShow', 'CleanActionBars');
    -- called from the OnHide, before it clears the inspect unit and hides the action bar grids
    self:SecureHook(FrameUtil, 'UnregisterFrameForEvents', function(frame)
        if frame == talentContainerFrame then
            self:CleanActionBars();
            self:MakeOnHideSafe();
        end
    end);
    self:SecureHookScript(talentContainerFrame, 'OnHide', function()
        RunNextFrame(function() self:FinishHide(); end); -- OnHide and the panel manager have to finish first
    end);
    self:HandleCastbarTaint(talentsTab);
end

function Module:OnUpdateInspecting(talentsTab)
    local isInspecting = talentsTab:IsInspecting();
    if not isInspecting then
        self.cachedInspectExportString = nil;

        return;
    end
    self.cachedInspectExportString = talentsTab:GetInspectUnit() and C_Traits.GenerateInspectImportString(talentsTab:GetInspectUnit()) or talentsTab:GetInspectString();
end

function Module:ReplaceCopyLoadoutButton(talentsTab)
    talentsTab.InspectCopyButton:SetOnClickHandler(function()
        local loadoutString =
            self.cachedInspectExportString
            or (talentsTab:GetInspectUnit() and C_Traits.GenerateInspectImportString(talentsTab:GetInspectUnit()) or talentsTab:GetInspectString());
        if loadoutString and (loadoutString ~= '') then
            self:CopyText(loadoutString, L['Inspected Build']);
        end
    end);
end

local function setTrue(table, key)
    TextureLoadingGroupMixin.AddTexture({ textures = table }, key);
end
local function setNil(table, key)
    TextureLoadingGroupMixin.RemoveTexture({ textures = table }, key);
end

--- @param talentsTab PlayerSpellsFrame_TalentsFrame
function Module:HandleCastbarTaint(talentsTab)
    setNil(talentsTab, 'enableCommitCastBar');
end

function Module:CleanActionBars()
    for _, barName in ipairs(ACTION_BAR_NAMES) do
        local bar = _G[barName];
        if not issecurevariable(bar, 'showAllButtons') then
            setNil(bar, 'showAllButtons');
            -- the tainted SetShowGrid refilled this list too; the bar refills it on its next UpdateShownButtons
            for i = #bar.shownButtonContainers, 1, -1 do
                setNil(bar.shownButtonContainers, i);
            end
        end
    end
end

function Module:MakeOnHideSafe()
    local talentContainerFrame = self:GetTalentContainerFrame();
    if not issecurevariable(talentContainerFrame, 'lockInspect') then
        if not talentContainerFrame.lockInspect then
            setNil(talentContainerFrame, 'lockInspect');
        else
            setTrue(talentContainerFrame, 'lockInspect');
        end
    end
    -- OnHide resets a secure inspect by itself; clearing it here would force the tainted reset below
    if issecurevariable(talentContainerFrame, 'inspectUnit') and issecurevariable(talentContainerFrame, 'inspectString') then return; end

    local isInspecting = talentContainerFrame:IsInspecting();
    setNil(talentContainerFrame, 'inspectUnit');
    setNil(talentContainerFrame, 'inspectString');
    self.inspectResetPending = isInspecting;
end

function Module:FinishHide()
    if self.inspectResetPending then
        self.inspectResetPending = false;
        self:ResetInspectLayout();
    end
    self:CleanContainerFields();
end

function Module:ResetInspectLayout()
    local talentContainerFrame = self:GetTalentContainerFrame();
    -- Addons like NoAutoClose take the frame out of UIPanelWindows, which allows the reset in combat
    if InCombatLockdown() and UIPanelWindows[talentContainerFrame:GetName()] then
        if not self.inspectResetQueued then
            self.inspectResetQueued = true;
            EventUtil.RegisterOnceFrameEventAndCallback('PLAYER_REGEN_ENABLED', function()
                self.inspectResetQueued = false;
                self:ResetInspectLayout();
                self:CleanContainerFields(); -- the reset just tainted isMinimizingEnabled again
            end);
        end

        return;
    end
    -- a later inspect either owns the layout now, or has already reset it
    if not talentContainerFrame:IsInspecting() and not self:GetTalentFrame().ApplyButton:IsShown() then
        talentContainerFrame:SetInspecting(nil, nil, nil);
        -- SetInspecting just wrote tainted nils to both fields
        setNil(talentContainerFrame, 'inspectUnit');
        setNil(talentContainerFrame, 'inspectString');
    end
end

function Module:CleanContainerFields()
    local talentContainerFrame = self:GetTalentContainerFrame();
    if talentContainerFrame:IsInspecting() then return; end

    if not issecurevariable(talentContainerFrame, 'isMinimizingEnabled') then
        setTrue(talentContainerFrame, 'isMinimizingEnabled'); -- SetInspecting sets it to "not inspecting"
    end
    if not talentContainerFrame:IsShown() and not issecurevariable(talentContainerFrame.internalTabTracker, 'tabID') then
        -- nil is what a freshly loaded frame has: UpdateTabs picks the default tab on the next show
        setNil(talentContainerFrame.internalTabTracker, 'tabID');
    end
end

local function replacedShareButtonCallback()
    local exportString = Module:GetTalentFrame():GetLoadoutExportString();
    Module:CopyText(exportString, L['Talent Loadout String']);
end

--- @param rootDescription RootMenuDescriptionProxy
function Module:OnLoadoutMenuOpen(dropdown, rootDescription)
    for _, elementDescription in rootDescription:EnumerateElementDescriptions() do
        if elementDescription.text == TALENT_FRAME_DROP_DOWN_EXPORT then
            if not self:ShouldReplaceShareButton(elementDescription) then return; end

            for _, subElementDescription in elementDescription:EnumerateElementDescriptions() do
                if subElementDescription.text == TALENT_FRAME_DROP_DOWN_EXPORT_CLIPBOARD then
                    subElementDescription:SetResponder(replacedShareButtonCallback);
                end
            end
        end
    end
end

--- @param elementDescription ElementMenuDescriptionProxy
function Module:ShouldReplaceShareButton(elementDescription)
    return
        not issecurevariable(elementDescription, 'text')
        or not issecurevariable(self:GetTalentFrame(), 'configID');
end

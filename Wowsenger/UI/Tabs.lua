-- Wowsenger – fanelinjen over chatvinduet (brugerens valg 2026-12-15, fra mockups: "A").
--
--   +- Fred ------------------------[x]+
--   | 20:01 Fred: ready for raid?      |      boblen: kun den ene samtale + skrivefelt
--   | 20:02 You: 5 min                 |
--   | [ Whisper Fred...             ]  |
--   +----------------------------------+
--   (o) [Fred 2] [Guild 5] [Anna]  +1         fanelinjen: en fane pr. aktiv samtale
--   [ Blizzards chatvindue ]
--
-- En samtale har en fane, når den har ulæste, har haft en linje inden for den seneste time, eller er
-- fastgjort. Fremmede forsvinder altså af sig selv. Klik = åbn/luk boblen, højreklik = menu,
-- midterklik = luk fanen. (o) åbner det store vindue (historikken) og er håndtaget, linjen trækkes i.
local _, ns = ...

local Compat = ns.Compat
local Data = ns.Data
local Groups = ns.Groups
local UI = ns.UI

local Tabs = {}
ns.Tabs = Tabs

Tabs.TTL = 3600
local MAX_TABS = 6
local TAB_W, TAB_H = 96, 22
local HANDLE_W = 24
local BUBBLE_W, BUBBLE_H = 330, 220
local bar, handle, more, bubble, smf, input
local buttons = {}
local order = {} -- samtaler med fane, i den rækkefølge de dukkede op (faner hopper ikke rundt)
local open -- samtalen i boblen
local lines = {}

local function Enabled()
	return ns.db ~= nil and ns.db.tabs ~= false
end

local function Closed()
	ns.db.closedTabs = ns.db.closedTabs or {}
	return ns.db.closedTabs
end

-- Skal samtalen have en fane lige nu?
local function Wants(conv)
	if ns.db.hideTab[conv] or not Data:Exists(conv) then return false end
	if ns.db.pinned[conv] or conv == open then return true end
	local last = Data:LastTime(conv)
	local closedAt = Closed()[conv]
	if closedAt and last <= closedAt then return false end
	if Data:Unread(conv) > 0 then return true end
	return last > 0 and Compat.Now() - last < Tabs.TTL
end

local function Rebuild()
	local want = {}
	for name in pairs(ns.DB.whispers) do want["w:" .. name] = true end
	for _, gid in ipairs(Groups:List()) do want["g:" .. gid] = true end
	for key in pairs(ns.DB.channels) do want["c:" .. key] = true end
	for conv in pairs(want) do
		if not Wants(conv) then want[conv] = nil end
	end
	local kept = {}
	for _, conv in ipairs(order) do
		if want[conv] then
			kept[#kept + 1] = conv
			want[conv] = nil
		end
	end
	local new = {}
	for conv in pairs(want) do new[#new + 1] = conv end
	table.sort(new, function(a, b)
		local ta, tb = Data:LastTime(a), Data:LastTime(b)
		if ta ~= tb then return ta < tb end
		return a < b
	end)
	for _, conv in ipairs(new) do kept[#kept + 1] = conv end
	order = kept
	-- Lukkede faner, hvis samtale er væk, skal ikke huskes for evigt.
	for conv in pairs(Closed()) do
		if not Data:Exists(conv) then Closed()[conv] = nil end
	end
end

local function Label(conv)
	local n = Data:Unread(conv)
	local text = UI.ConvTitle(conv)
	if n > 0 then text = text .. ("  |cffff4040%d|r"):format(n) end
	return text
end

------------------------------------------------------------------------
-- Boblen
------------------------------------------------------------------------
local function RenderBubble()
	if not bubble or not bubble:IsShown() or not open then return end
	local text, subtitle, hint = UI.ConvLines(open)
	bubble.title:SetText(UI.ConvTitle(open))
	bubble.sub:SetText(subtitle)
	input.hint = hint
	input.placeholder:SetText((input:GetText() or "") == "" and hint or "")
	-- Kun når noget er ændret: ellers hopper rulningen tilbage til bunden, mens man læser.
	if #text == #lines and text[#text] == lines[#lines] then return end
	lines = text
	smf:Clear()
	for _, line in ipairs(text) do smf:AddMessage(line) end
	smf:ScrollToBottom()
end

local function SendInput()
	local text = strtrim(input:GetText() or "")
	if text == "" or not open then return end
	UI.ConvSend(open, text)
	input:SetText("")
end

local function CreateBubble()
	bubble = CreateFrame("Frame", "WowsengerBubble", UIParent, "BackdropTemplate")
	bubble:SetSize(BUBBLE_W, BUBBLE_H)
	bubble:SetFrameStrata("HIGH")
	bubble:SetClampedToScreen(true)
	bubble:EnableMouse(true)
	bubble:SetPoint("BOTTOMLEFT", bar, "TOPLEFT", 0, 2)
	UI.Backdrop(bubble)
	bubble.title = UI.Text(bubble, "GameFontNormal")
	bubble.title:SetPoint("TOPLEFT", 10, -9)
	bubble.sub = UI.Text(bubble, "GameFontDisableSmall")
	bubble.sub:SetPoint("LEFT", bubble.title, "RIGHT", 8, 0)
	bubble.close = CreateFrame("Button", nil, bubble, "UIPanelCloseButton")
	bubble.close:SetSize(24, 24)
	bubble.close:SetPoint("TOPRIGHT", -2, -2)
	bubble.close:SetScript("OnClick", function() Tabs:Close() end)

	smf = CreateFrame("ScrollingMessageFrame", nil, bubble)
	smf:SetPoint("TOPLEFT", 10, -28)
	smf:SetPoint("BOTTOMRIGHT", -10, 36)
	smf:SetFontObject(ChatFontNormal or GameFontHighlightSmall)
	smf:SetJustifyH("LEFT")
	smf:SetFading(false)
	smf:SetMaxLines(Data.MAX_MESSAGES + 60)
	smf:SetHyperlinksEnabled(true)
	smf:EnableMouseWheel(true)
	smf:SetScript("OnMouseWheel", function(self, delta)
		if delta > 0 then self:ScrollUp() else self:ScrollDown() end
	end)
	smf:SetScript("OnHyperlinkClick", function(_, link, text, button)
		Compat.ItemRef(link, text, button, DEFAULT_CHAT_FRAME)
	end)

	input = UI.EditBox(bubble, BUBBLE_W - 30)
	input:SetPoint("BOTTOMLEFT", 16, 10)
	input:SetPoint("BOTTOMRIGHT", -12, 10)
	input:SetMaxLetters(255)
	input.placeholder = UI.Text(input, "GameFontDisableSmall")
	input.placeholder:SetPoint("LEFT", 2, 0)
	input:SetScript("OnEnterPressed", SendInput)
	input:SetScript("OnTextChanged", function(self)
		self.placeholder:SetText((self:GetText() or "") == "" and (self.hint or "") or "")
	end)
	Compat.HookInsertLink(function(link)
		if input:IsVisible() and input:HasFocus() then input:Insert(link) end
	end)
	-- Esc slipper først skrivefeltet (UI.EditBox), næste Esc lukker boblen.
	if UISpecialFrames then table.insert(UISpecialFrames, "WowsengerBubble") end
	bubble:SetScript("OnHide", function()
		if open then
			open = nil
			Tabs:Refresh()
		end
	end)
	bubble:Hide()
end

------------------------------------------------------------------------
-- Fanelinjen
------------------------------------------------------------------------
local function Place()
	bar:ClearAllPoints()
	local pos = ns.db.tabsPos
	local anchor = Compat.ChatAnchor()
	if pos and pos.x and pos.y then
		bar:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", pos.x, pos.y)
	elseif anchor then
		-- Over chatvinduets egne faner (ca. 24 høje).
		bar:SetPoint("BOTTOMLEFT", anchor, "TOPLEFT", 0, 28)
	else
		bar:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", 32, 260)
	end
end

local function TabTooltip(self)
	if not self.conv then return end
	GameTooltip:SetOwner(self, "ANCHOR_TOP")
	GameTooltip:AddLine(UI.ConvTitle(self.conv))
	local text = UI.ConvLines(self.conv)
	if text[#text] then GameTooltip:AddLine(text[#text], 0.9, 0.9, 0.9, true) end
	GameTooltip:AddLine(" ")
	GameTooltip:AddLine("|cffffd100Click|r to open, |cffffd100right-click|r for options", 0.8, 0.8, 0.8)
	GameTooltip:Show()
end

local function MakeTab(i)
	local b = CreateFrame("Button", nil, bar, "BackdropTemplate")
	b:SetSize(TAB_W - 2, TAB_H)
	b:SetPoint("LEFT", bar, "LEFT", HANDLE_W + (i - 1) * TAB_W, 0)
	b:RegisterForClicks("LeftButtonUp", "RightButtonUp", "MiddleButtonUp")
	if b.SetBackdrop then
		b:SetBackdrop({
			bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
			edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
			tile = true, tileSize = 16, edgeSize = 10,
			insets = { left = 2, right = 2, top = 2, bottom = 2 },
		})
	end
	b:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
	b.label = UI.Text(b, "GameFontHighlightSmall")
	b.label:SetPoint("LEFT", 6, 0)
	b.label:SetPoint("RIGHT", -6, 0)
	b.label:SetJustifyH("LEFT")
	if b.label.SetWordWrap then b.label:SetWordWrap(false) end
	b:SetScript("OnClick", function(self, button)
		if not self.conv then return end
		if button == "RightButton" then
			ns.Menu:Show(UI.ConvTitle(self.conv), Tabs:MenuFor(self.conv))
		elseif button == "MiddleButton" then
			Tabs:CloseTab(self.conv)
		else
			Tabs:Toggle(self.conv)
		end
	end)
	b:SetScript("OnEnter", TabTooltip)
	b:SetScript("OnLeave", function() GameTooltip:Hide() end)
	return b
end

local function Create()
	bar = CreateFrame("Frame", "WowsengerTabs", UIParent)
	bar:SetSize(HANDLE_W, TAB_H)
	bar:SetFrameStrata("MEDIUM")
	bar:SetClampedToScreen(true)
	bar:SetMovable(true)
	Place()

	-- Håndtaget: Blizzards chat-ikon. Klik åbner det store vindue, træk flytter linjen.
	handle = CreateFrame("Button", nil, bar)
	handle:SetSize(HANDLE_W - 2, HANDLE_W - 2)
	handle:SetPoint("LEFT", 0, 0)
	handle:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIcon-Chat-Up")
	handle:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIcon-Chat-Down")
	handle:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight", "ADD")
	handle:RegisterForClicks("LeftButtonUp")
	handle:RegisterForDrag("LeftButton")
	handle:SetScript("OnDragStart", function(self)
		self.dragging = true
		bar:StartMoving()
	end)
	handle:SetScript("OnDragStop", function(self)
		bar:StopMovingOrSizing()
		local x, y = bar:GetLeft(), bar:GetBottom()
		if x and y then ns.db.tabsPos = { x = x, y = y } end
		C_Timer.After(0, function() self.dragging = false end)
	end)
	handle:SetScript("OnClick", function(self)
		if self.dragging then return end
		ns.Window:Toggle()
	end)
	handle:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		ns.Minimap.Tooltip(GameTooltip)
		GameTooltip:AddLine("|cffffd100Drag|r to move the tabs", 0.8, 0.8, 0.8)
		GameTooltip:Show()
	end)
	handle:SetScript("OnLeave", function() GameTooltip:Hide() end)

	for i = 1, MAX_TABS do buttons[i] = MakeTab(i) end
	-- "+3": samtaler, der ikke er plads til (de står i det store vindue).
	more = UI.Text(bar, "GameFontHighlightSmall")
	CreateBubble()
end

function Tabs:Refresh()
	if not bar then return end
	if not Enabled() then
		bar:Hide()
		bubble:Hide()
		return
	end
	bar:Show()
	if open and not Data:Exists(open) then
		open = nil
		bubble:Hide()
	end
	Rebuild()
	local shown = math.min(#order, MAX_TABS)
	for i, b in ipairs(buttons) do
		local conv = order[i]
		b.conv = conv
		if conv then
			b.label:SetText(Label(conv))
			if conv == open then b:LockHighlight() else b:UnlockHighlight() end
			b:Show()
		else
			b:Hide()
		end
	end
	local hidden, unread = #order - shown, 0
	for i = shown + 1, #order do unread = unread + Data:Unread(order[i]) end
	more:ClearAllPoints()
	more:SetPoint("LEFT", bar, "LEFT", HANDLE_W + shown * TAB_W + 4, 0)
	more:SetText(hidden > 0 and ((unread > 0 and "|cffff4040" or UI.GRAY) .. "+" .. hidden .. "|r") or "")
	bar:SetWidth(HANDLE_W + shown * TAB_W)
	RenderBubble()
end

local pending = false
function Tabs:RequestRefresh()
	if not bar or pending then return end
	pending = true
	C_Timer.After(0.05, function()
		pending = false
		Tabs:Refresh()
	end)
end

------------------------------------------------------------------------
-- Handlinger
------------------------------------------------------------------------
-- Åbner boblen med samtalen (også fra en toast). Uden fanelinje åbnes det store vindue i stedet.
function Tabs:Open(conv)
	if not bar or not Enabled() or not Data:Exists(conv) then
		ns.Window:Open(conv)
		return
	end
	open = conv
	lines = {}
	Closed()[conv] = nil
	Data:ClearUnread(conv)
	bubble:Show()
	self:Refresh()
	input:SetFocus()
	ns.Changed("unread")
end

function Tabs:Close()
	if not bubble then return end
	local was = open
	open = nil
	bubble:Hide()
	if was then self:Refresh() end
end

function Tabs:Toggle(conv)
	if open == conv and bubble:IsShown() then self:Close() else self:Open(conv) end
end

-- Fanen væk, til der kommer noget nyt i samtalen (en fastgjort fane bliver løsnet).
function Tabs:CloseTab(conv)
	ns.db.pinned[conv] = nil
	if open == conv then self:Close() end
	Closed()[conv] = math.max(Data:LastTime(conv), 1)
	Data:ClearUnread(conv)
	self:Refresh()
	ns.Changed("unread")
end

function Tabs:SetPinned(conv, on)
	ns.db.pinned[conv] = on and true or nil
	if on then Closed()[conv] = nil end
	self:Refresh()
end

-- Guild/Party kan skjules helt som fane (de står stadig i det store vindue).
function Tabs:SetHidden(conv, on)
	ns.db.hideTab[conv] = on and true or nil
	if on then
		if open == conv then self:Close() end
		ns.Print(("%s tab hidden. Right-click it in the Wowsenger window to show it again."):format(UI.ConvTitle(conv)))
	end
	self:Refresh()
end

function Tabs:MenuFor(conv)
	local items = {}
	local kind = conv:sub(1, 1)
	if ns.db.pinned[conv] then
		items[#items + 1] = { text = "Unpin tab", fn = function() Tabs:SetPinned(conv, false) end }
	else
		items[#items + 1] = { text = "Pin tab", fn = function() Tabs:SetPinned(conv, true) end }
	end
	if kind == "c" then
		items[#items + 1] = { text = "Hide tab", fn = function() Tabs:SetHidden(conv, true) end }
	else
		items[#items + 1] = { text = "Close tab", fn = function() Tabs:CloseTab(conv) end }
	end
	items[#items + 1] = { text = "Open in window", fn = function() ns.Window:Open(conv) end }
	if kind == "w" then
		items[#items + 1] = { text = "Delete conversation", fn = function() ns.Window:Delete(conv) end }
	end
	return items
end

-- /wowsenger tabs, /wowsenger tabs reset
function Tabs:SetEnabled(on)
	ns.db.tabs = on and true or false
	self:Refresh()
end

function Tabs:ResetPosition()
	ns.db.tabsPos = nil
	if bar then Place() end
end

-- Til vinduet (ulæst) og til test.
function Tabs:Viewing(conv) return bubble ~= nil and bubble:IsShown() and open == conv end
function Tabs:IsShown() return bar ~= nil and bar:IsShown() end
function Tabs:Opened() return bubble ~= nil and bubble:IsShown() and open or nil end
function Tabs:Lines() return lines end
function Tabs:Button(i) return buttons[i] end
function Tabs:More() return more and more:GetText() or "" end
function Tabs:InputFocused() return input ~= nil and input:HasFocus() end
function Tabs:Point()
	if not bar then return nil end
	return bar:GetPoint(1)
end
function Tabs:List()
	local out = {}
	for i = 1, math.min(#order, MAX_TABS) do out[i] = order[i] end
	return out
end
function Tabs:Type(text)
	input:SetText(text)
	SendInput()
end

ns.On("PLAYER_LOGIN", function()
	Create()
	Tabs:Refresh()
	-- Faner udløber med tiden, også når der ikke sker noget.
	local function Tick()
		Tabs:Refresh()
		C_Timer.After(30, Tick)
	end
	C_Timer.After(30, Tick)
end)

ns.Listen(function() Tabs:RequestRefresh() end)

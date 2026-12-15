-- Wowsenger – fanelinjen over chatvinduet (brugerens valg 2026-12-15, fra mockups: "A", senere
-- samme dag "X: slanke piller, kun friske").
--
--   +- Fred  Battle.net whisper ----- x +
--   |  ( ready for raid? )              |      boblen: kun den ene samtale + skrivefelt
--   |                        ( 5 min )  |
--   | [ Whisper Fred...              ]  |
--   +-----------------------------------+
--   (o) (Fred 2) (Guild 5) (Anna)              fanelinjen: en lille pille pr. frisk samtale
--   [ Blizzards chatvindue ]
--
-- En samtale har en pille, når den har haft en linje inden for den seneste time, eller er fastgjort.
-- Gamle ulæste holder ikke en pille i live (første udgave gjorde: 6 faner og "+33" hos brugeren).
-- Højst MAX_TABS; er der flere, vises de nyeste. Klik = åbn/luk boblen, højreklik = menu,
-- midterklik = luk pillen. (o) åbner det store vindue og er håndtaget, linjen trækkes i.
local _, ns = ...

local Compat = ns.Compat
local Data = ns.Data
local Groups = ns.Groups
local UI = ns.UI

local Tabs = {}
ns.Tabs = Tabs

Tabs.TTL = 3600
local MAX_TABS = 4
local TAB_H = 20
local HANDLE_W = 24
local BUBBLE_W, BUBBLE_H = 330, 220
local bar, handle, bubble, view, input
local shown = {} -- pillerne på linjen lige nu (højst MAX_TABS)
local viewConv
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
	local entries, subtitle, hint = UI.ConvEntries(open)
	bubble.title:SetText(UI.ConvTitle(open))
	bubble.sub:SetText(subtitle)
	input.hint = hint
	input.placeholder:SetText((input:GetText() or "") == "" and hint or "")
	local text = {}
	for i, e in ipairs(entries) do text[i] = UI.EntryLine(e) end
	-- Kun når noget er ændret: ellers hopper rulningen tilbage til bunden, mens man læser.
	if viewConv == open and #text == #lines and text[#text] == lines[#lines] then return end
	lines = text
	view:Set(entries, viewConv ~= open)
	viewConv = open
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
	bubble.close = UI.TextButton(bubble, "x", "GameFontDisable")
	bubble.close:SetPoint("TOPRIGHT", -4, -4)
	bubble.close:SetScript("OnClick", function() Tabs:Close() end)
	local line = bubble:CreateTexture(nil, "ARTWORK")
	line:SetColorTexture(UI.BORDER[1], UI.BORDER[2], UI.BORDER[3], 1)
	line:SetHeight(1)
	line:SetPoint("TOPLEFT", 1, -27)
	line:SetPoint("TOPRIGHT", -1, -27)

	view = UI.MessageView(bubble)
	view.scroll:SetPoint("TOPLEFT", 2, -28)
	view.scroll:SetPoint("BOTTOMRIGHT", -2, 36)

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

local function MakeTab()
	local b = CreateFrame("Button", nil, bar, "BackdropTemplate")
	b:SetHeight(TAB_H)
	b:RegisterForClicks("LeftButtonUp", "RightButtonUp", "MiddleButtonUp")
	UI.Round(b, UI.BG[1], UI.BG[2], UI.BG[3], 0.92)
	b.label = UI.Text(b, "GameFontHighlightSmall")
	b.label:SetPoint("CENTER")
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

	for i = 1, MAX_TABS do buttons[i] = MakeTab() end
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
	-- For mange: de nyeste (sidst kommet) vises; den åbne samtale er altid med.
	shown = {}
	local first = math.max(1, #order - MAX_TABS + 1)
	for i = first, #order do shown[#shown + 1] = order[i] end
	if open and first > 1 then
		local has = false
		for _, conv in ipairs(shown) do has = has or conv == open end
		if not has then shown[1] = open end
	end
	local x = HANDLE_W
	for i, b in ipairs(buttons) do
		local conv = shown[i]
		b.conv = conv
		if conv then
			b.label:SetText(Label(conv))
			-- Pillen er så bred som navnet (hele navnet, ikke afkortet).
			local w = math.floor((tonumber(b.label:GetStringWidth()) or 60) + 20)
			b:SetWidth(w)
			b:ClearAllPoints()
			b:SetPoint("LEFT", bar, "LEFT", x, 0)
			x = x + w + 3
			if b.SetBackdropBorderColor then
				if conv == open then
					b:SetBackdropBorderColor(1, 0.82, 0, 1)
				else
					b:SetBackdropBorderColor(UI.BORDER[1], UI.BORDER[2], UI.BORDER[3], 1)
				end
			end
			b:Show()
		else
			b:Hide()
		end
	end
	bar:SetWidth(x)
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
function Tabs:InputFocused() return input ~= nil and input:HasFocus() end
function Tabs:Point()
	if not bar then return nil end
	return bar:GetPoint(1)
end
function Tabs:List()
	local out = {}
	for i, conv in ipairs(shown) do out[i] = conv end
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

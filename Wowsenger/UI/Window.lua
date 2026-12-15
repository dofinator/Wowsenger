-- Wowsenger – hovedvinduet. Brugerens valg 2026-12-15 (fra mockups): "Messenger-stil": flad mørk ramme,
-- én liste "Chats" med seneste linje pr. samtale (nyeste øverst), beskeder som bobler, "Clear all".
--
--   +---------------------------------------------------------+
--   | Chats       + Clear all | Joakim  Battle.net whisper _ x |
--   | Joakim          21:15  |        ( gad godt lave en alt ) |
--   |  lav ekstra account    |             ( lav ekstra account )|
--   | FredSK            (57) |                                 |
--   |  inv når du er der     |                                 |
--   | Deleted Bob. Undo      | [ Whisper Joakim...           ] //|
--   +---------------------------------------------------------+
-- Højreklik på en samtale = menu, hover = x (slet, kun personer) og tooltip. "+" = New group.
-- "_" folder vinduet sammen til en titellinje med antal nye, hjørnet nederst til højre trækker større.
local _, ns = ...

local Compat = ns.Compat
local Data = ns.Data
local Groups = ns.Groups
local Whispers = ns.Whispers
local UI = ns.UI

local Window = {}
ns.Window = Window

local WIDTH, HEIGHT = 700, 460
local MIN_W, MIN_H, MAX_W, MAX_H = 520, 280, 1400, 1000
local LEFT_W = 210
local ROW_H = 36
local HEAD_H = 30
local BAR_H = 28
local UNDO_FOR = 10
local frame, body, list, view, input, header, sub, empty, bar
local selected -- "g:<gid>" / "w:<navn>" / "c:<kanal>"
local lines = {} -- de viste linjer som tekst (til test)
local undo, undoToken -- slettede samtaler, der kan fortrydes ({ removed, ... })

local function RowsFor(height)
	return math.floor((height - HEAD_H - 6) / ROW_H)
end

local function Clamp(v, lo, hi)
	v = tonumber(v) or lo
	if v < lo then return lo end
	if v > hi then return hi end
	return math.floor(v + 0.5)
end

------------------------------------------------------------------------
-- Listen til venstre
------------------------------------------------------------------------
-- Én liste: grupper, guild/party og personer, nyeste øverst. En gruppe uden beskeder står efter sin oprettelse.
local function SortTime(conv)
	local t = Data:LastTime(conv)
	if t == 0 and conv:sub(1, 2) == "g:" then
		local g = Groups:Get(conv:sub(3))
		t = g and g.created or 0
	end
	return t
end

local function Items()
	local convs = {}
	for _, gid in ipairs(Groups:List()) do convs[#convs + 1] = "g:" .. gid end
	for _, key in ipairs({ "guild", "party" }) do
		if ns.DB.channels[key] then convs[#convs + 1] = "c:" .. key end
	end
	for name in pairs(ns.DB.whispers) do convs[#convs + 1] = "w:" .. name end
	local at = {}
	for _, conv in ipairs(convs) do at[conv] = SortTime(conv) end
	table.sort(convs, function(a, b)
		if at[a] ~= at[b] then return at[a] > at[b] end
		return a < b
	end)
	local items = {}
	for i, conv in ipairs(convs) do items[i] = { kind = "conv", conv = conv } end
	if undo then items[#items + 1] = { kind = "undo" } end
	return items
end

local function Badge(conv)
	local n = Data:Unread(conv)
	if n > 0 then return ("|cffff5040%d|r"):format(n) end
	return ""
end

-- Til højre på rækken, når der ikke er ulæste: klokkeslæt i dag, ellers dato.
local function When(conv)
	local t = Data:LastTime(conv)
	if t == 0 then return "" end
	if UI.Day(t) == UI.Day(Compat.Now()) then return UI.Clock(t) end
	return date("%d %b", t)
end

local function CanDelete(item)
	return item ~= nil and item.kind == "conv" and item.conv:find("^w:") ~= nil
end

-- x'et vises kun på den person-række, musen er over (og så skjules ulæst-tallet bag det).
local function SetHover(row, on)
	local show = on and CanDelete(row.item) or false
	row.del:SetShown(show)
	row.badge:SetShown(not show)
	row.when:SetShown(not show)
end

local function UndoText()
	if #undo == 1 then
		return ("Deleted %s."):format(Compat.ShortName(undo[1].name))
	end
	return ("Deleted %d conversations."):format(#undo)
end

local function RenderRow(row, item)
	row:UnlockHighlight()
	row.badge:SetText("")
	row.when:SetText("")
	row.preview:SetText("")
	row.sel:Hide()
	if item.kind == "undo" then
		row.label:SetText(UI.GRAY .. UndoText() .. "|r  " .. UI.YELLOW .. "Undo|r")
	else
		local g = item.conv:match("^g:(.+)$") and Groups:Get(item.conv:sub(3))
		local title = UI.ConvTitle(item.conv)
		if g and g.demo then title = title .. UI.GRAY .. " (demo)|r" end
		row.label:SetText(title)
		row.preview:SetText(UI.Preview(item.conv))
		row.badge:SetText(Badge(item.conv))
		if Data:Unread(item.conv) == 0 then row.when:SetText(When(item.conv)) end
		if item.conv == selected then row.sel:Show() end
	end
	-- Rykker en ny række op under musen efter en sletning, får den x'et med det samme.
	SetHover(row, row:IsMouseOver())
end

local function GroupTooltip(gid)
	local g = Groups:Get(gid)
	if not g then return end
	GameTooltip:AddLine(g.name)
	for _, name in ipairs(Groups:Members(g)) do
		local state
		if Data:IsMine(name) then
			state = name == ns.me and "you" or "your character"
		elseif ns.Comm:IsOnline(name) then
			state = "|cff40ff40online|r"
		else
			state = UI.GRAY .. "offline|r"
		end
		GameTooltip:AddDoubleLine(Compat.ColorName(name, Data:Class(name)), state, 1, 1, 1, 1, 1, 1)
	end
	if g.demo then GameTooltip:AddLine("Demo group: nothing is sent.", 0.6, 0.6, 0.6) end
end

local function RowTooltip(row)
	local item = row.item
	if not item or item.kind ~= "conv" then return end
	GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
	local kind, key = item.conv:match("^(%a):(.+)$")
	if kind == "g" then
		GroupTooltip(key)
	elseif kind == "c" then
		GameTooltip:AddLine(UI.ConvTitle(item.conv))
		GameTooltip:AddLine("Last message " .. UI.Ago(Data:LastTime(item.conv)), 0.8, 0.8, 0.8)
	elseif Compat.IsBNetKey(key) then
		GameTooltip:AddLine(UI.BNET .. key .. "|r")
		GameTooltip:AddLine("Battle.net friend", 0.6, 0.6, 0.6)
		GameTooltip:AddLine("Last message " .. UI.Ago(Data:LastWhisperTime(key)), 0.8, 0.8, 0.8)
	else
		GameTooltip:AddLine(Compat.ColorName(key, Data:Class(key)))
		local peer = ns.DB.peers[key]
		if peer and peer.addon then GameTooltip:AddLine("Has Wowsenger", 0.6, 0.6, 0.6) end
		GameTooltip:AddLine("Last message " .. UI.Ago(Data:LastWhisperTime(key)), 0.8, 0.8, 0.8)
	end
	GameTooltip:AddLine(" ")
	GameTooltip:AddLine("|cffffd100Right-click|r for options", 0.8, 0.8, 0.8)
	GameTooltip:Show()
end

-- Sletter en 1:1-samtale med det samme; "Undo" står nederst i listen i 10 s. Flere sletninger lige
-- efter hinanden samles i én Undo, der bringer dem alle tilbage.
function Window:Delete(conv)
	local key = conv and conv:match("^w:(.+)$")
	if not key then return false end
	local removed = Whispers:Delete(key)
	if not removed then return false end
	removed.wasSelected = selected == conv
	if selected == conv then selected = nil end
	undo = undo or {}
	table.insert(undo, removed)
	local token = {}
	undoToken = token
	C_Timer.After(UNDO_FOR, function()
		if undoToken ~= token then return end
		undo, undoToken = nil, nil
		Window:Refresh()
	end)
	ns.Debug("conversation deleted (%d to undo)", #undo)
	self:Refresh()
	ns.Changed("unread")
	return true
end

function Window:Undo()
	if not undo then return false end
	local restored = undo
	undo, undoToken = nil, nil
	for _, removed in ipairs(restored) do
		Whispers:Restore(removed)
		if removed.wasSelected then selected = "w:" .. removed.name end
	end
	self:Refresh()
	ns.Changed("unread")
	return true
end

function Window:CanUndo() return undo ~= nil end

function Window:MenuFor(conv)
	local kind, key = conv:match("^(%a):(.+)$")
	if kind == "g" then
		local g = Groups:Get(key)
		if not g then return nil end
		if g.demo then
			return { { text = "Remove demo group", fn = function() ns.Debug_RemoveDemo() end } }
		end
		return {
			{ text = ns.db.pinned[conv] and "Unpin tab" or "Pin tab",
				fn = function() ns.Tabs:SetPinned(conv, not ns.db.pinned[conv]) end },
			{ text = "Edit group...", fn = function() ns.NewGroup:Open(key) end },
			{ text = "Leave group", fn = function()
				UI.Confirm(("Leave %s? You keep the messages you already have."):format(g.name), "Leave",
					function() Groups:Leave(key) end)
			end },
		}
	end
	local items = {}
	local Tabs = ns.Tabs
	if kind == "c" then
		if ns.db.hideTab[conv] then
			items[#items + 1] = { text = "Show tab", fn = function() Tabs:SetHidden(conv, false) end }
		else
			items[#items + 1] = { text = "Hide tab", fn = function() Tabs:SetHidden(conv, true) end }
		end
		items[#items + 1] = { text = "Clear messages", fn = function() ns.Channels:Clear(key) end }
		return items
	end
	items[#items + 1] = { text = ns.db.pinned[conv] and "Unpin tab" or "Pin tab",
		fn = function() Tabs:SetPinned(conv, not ns.db.pinned[conv]) end }
	-- Battle.net-venner inviteres fra vennelisten (deres karakter kendes ikke her).
	if not Compat.IsBNetKey(key) then
		items[#items + 1] = { text = "Invite to party", fn = function() Compat.Invite(key) end }
	end
	-- Ingen bekræftelse: Undo i listen fortryder (samme som x'et på rækken).
	items[#items + 1] = { text = "Delete conversation", fn = function() Window:Delete(conv) end }
	return items
end

local function OnRowClick(row, button)
	local item = row.item
	if not item then return end
	if item.kind == "undo" then
		Window:Undo()
	elseif item.kind == "conv" then
		if button == "RightButton" then
			local items = Window:MenuFor(item.conv)
			if items then ns.Menu:Show(UI.ConvTitle(item.conv), items) end
		else
			Window:Select(item.conv)
		end
	end
end

local function MakeRow(row)
	row:SetHighlightTexture("Interface\\Buttons\\WHITE8x8", "ADD")
	local hl = row:GetHighlightTexture()
	if hl and hl.SetVertexColor then hl:SetVertexColor(1, 1, 1, 0.06) end
	row.sel = row:CreateTexture(nil, "BACKGROUND")
	row.sel:SetAllPoints(row)
	row.sel:SetColorTexture(0.15, 0.16, 0.21, 1)
	row.sel:Hide()
	row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	row.label = UI.Text(row, "GameFontHighlight")
	row.label:SetPoint("TOPLEFT", 10, -5)
	row.label:SetPoint("RIGHT", -44, 0)
	row.label:SetJustifyH("LEFT")
	if row.label.SetWordWrap then row.label:SetWordWrap(false) end
	row.preview = UI.Text(row, "GameFontDisableSmall")
	row.preview:SetPoint("BOTTOMLEFT", 10, 5)
	row.preview:SetPoint("RIGHT", -10, 0)
	row.preview:SetJustifyH("LEFT")
	if row.preview.SetWordWrap then row.preview:SetWordWrap(false) end
	row.badge = UI.Text(row, "GameFontNormalSmall")
	row.badge:SetPoint("TOPRIGHT", -8, -6)
	row.when = UI.Text(row, "GameFontDisableSmall")
	row.when:SetPoint("TOPRIGHT", -8, -6)
	-- Blizzards grå "Pass"-kryds fra loot-rammen: findes i alle klienter.
	row.del = CreateFrame("Button", nil, row)
	row.del:SetSize(16, 16)
	row.del:SetPoint("TOPRIGHT", -6, -3)
	row.del:SetNormalTexture("Interface\\Buttons\\UI-GroupLoot-Pass-Up")
	row.del:SetPushedTexture("Interface\\Buttons\\UI-GroupLoot-Pass-Down")
	row.del:SetHighlightTexture("Interface\\Buttons\\UI-GroupLoot-Pass-Highlight", "ADD")
	row.del:SetScript("OnClick", function()
		if CanDelete(row.item) then Window:Delete(row.item.conv) end
	end)
	row.del:SetScript("OnEnter", function(self)
		SetHover(row, true)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:AddLine("Delete conversation")
		GameTooltip:AddLine("Undo stays below the list for a few seconds", 0.8, 0.8, 0.8)
		GameTooltip:Show()
	end)
	row.del:SetScript("OnLeave", function()
		GameTooltip:Hide()
		SetHover(row, row:IsMouseOver())
	end)
	row.del:Hide()
	row:SetScript("OnClick", OnRowClick)
	row:SetScript("OnEnter", function(self)
		SetHover(self, true)
		RowTooltip(self)
	end)
	row:SetScript("OnLeave", function(self)
		GameTooltip:Hide()
		-- Musen kan være gået ind på x'et (et barn af rækken): så skal det blive stående.
		SetHover(self, self.del:IsMouseOver())
	end)
end

------------------------------------------------------------------------
-- Samtalen til højre
------------------------------------------------------------------------
local shownConv -- samtalen, beskedvisningen sidst blev fyldt med
local function RenderConversation()
	lines = {}
	if not selected then
		header:SetText("")
		sub:SetText("")
		input:Hide()
		view.scroll:Hide()
		empty:Show()
		shownConv = nil
		return
	end
	empty:Hide()
	input:Show()
	view.scroll:Show()
	header:SetText(UI.ConvTitle(selected))
	local entries, subtitle, hint = UI.ConvEntries(selected)
	sub:SetText(subtitle)
	for i, e in ipairs(entries) do lines[i] = UI.EntryLine(e) end
	view:Set(entries, shownConv ~= selected)
	shownConv = selected
	input.hint = hint
	input.placeholder:SetText((input:GetText() or "") == "" and input.hint or "")
end

-- "Clear all" (brugerens valg 2026-12-15): alle 1:1-samtaler på én gang, også Battle.net-venner.
-- Grupper, guild/party og fastgjorte samtaler bliver. Én bekræftelse, intet Undo.
function Window:ClearAllCount()
	local n = 0
	for name in pairs(ns.DB.whispers) do
		if not ns.db.pinned["w:" .. name] then n = n + 1 end
	end
	return n
end

function Window:ClearAll()
	local n = self:ClearAllCount()
	if n == 0 then
		ns.Print("no whisper conversations to delete.")
		return
	end
	UI.Confirm(("Delete %d whisper conversation%s? Groups and pinned conversations stay. This cannot be undone.")
		:format(n, n == 1 and "" or "s"), "Delete", function()
		local removed = Whispers:ClearAll()
		undo, undoToken = nil, nil
		ns.Debug("clear all: %d conversations deleted", removed)
		Window:Refresh()
		ns.Changed("unread")
	end)
end

function Window:SendInput()
	local text = strtrim(input:GetText() or "")
	if text == "" or not selected then return end
	UI.ConvSend(selected, text)
	input:SetText("")
end

------------------------------------------------------------------------
-- Plads og størrelse
------------------------------------------------------------------------
-- Gemmer øverste venstre hjørne (så titellinjen og vinduet står samme sted), ellers ankerpunktet.
local function SavePosition(f)
	local left, top = f:GetLeft(), f:GetTop()
	if left and top then
		ns.db.window = { point = "TOPLEFT", relPoint = "BOTTOMLEFT", x = left, y = top }
	else
		local point, _, relPoint, x, y = f:GetPoint(1)
		ns.db.window = { point = point, relPoint = relPoint, x = x, y = y }
	end
end

local function Place(f)
	f:ClearAllPoints()
	local pos = ns.db.window
	if pos and pos.point then
		f:SetPoint(pos.point, UIParent, pos.relPoint or pos.point, pos.x or 0, pos.y or 0)
	else
		f:SetPoint("CENTER")
	end
end

local function Layout(height)
	if not list then return end
	list:SetVisibleRows(RowsFor(height))
	list:Update()
end

function Window:SaveSize()
	if not frame then return end
	ns.db.size = { w = Clamp(frame:GetWidth(), MIN_W, MAX_W), h = Clamp(frame:GetHeight(), MIN_H, MAX_H) }
	SavePosition(frame)
end

------------------------------------------------------------------------
-- Foldet sammen: kun en titellinje med antal nye (brugerens valg 2026-11-25)
------------------------------------------------------------------------
local function UpdateBar()
	if not bar then return end
	local n = Data:TotalUnread()
	local text = "Wowsenger"
	if n > 0 then text = text .. ("  |cffff4040(%d new)|r"):format(n) end
	bar.title:SetText(text)
	bar:SetWidth(frame and frame:GetWidth() or WIDTH)
end

local function CreateBar()
	bar = CreateFrame("Button", "WowsengerBar", UIParent, "BackdropTemplate")
	bar:SetHeight(BAR_H)
	bar:SetFrameStrata("HIGH")
	bar:SetClampedToScreen(true)
	bar:SetMovable(true)
	bar:EnableMouse(true)
	bar:RegisterForDrag("LeftButton")
	bar:RegisterForClicks("LeftButtonUp")
	UI.Backdrop(bar)
	bar.title = UI.Text(bar, "GameFontNormal")
	bar.title:SetPoint("LEFT", 12, 0)
	bar:SetScript("OnDragStart", function(self)
		self.dragging = true
		self:StartMoving()
	end)
	bar:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		SavePosition(self)
		-- Spillet sender et klik, når man slipper efter et træk; det skal ikke folde vinduet ud.
		C_Timer.After(0, function() self.dragging = false end)
	end)
	bar:SetScript("OnClick", function(self)
		if self.dragging then return end
		Window:Unfold()
	end)
	bar:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
		ns.Minimap.Tooltip(GameTooltip)
		GameTooltip:Show()
	end)
	bar:SetScript("OnLeave", function() GameTooltip:Hide() end)

	bar.close = UI.TextButton(bar, "x", "GameFontDisable")
	bar.close:SetPoint("RIGHT", -6, 0)
	bar.close.tip = "Close"
	bar.close:SetScript("OnClick", function() Window:Close() end)
	bar.expand = UI.TextButton(bar, "+", "GameFontDisable")
	bar.expand:SetPoint("RIGHT", bar.close, "LEFT", 0, 0)
	bar.expand.tip = "Open"
	bar.expand:SetScript("OnClick", function() Window:Unfold() end)
	bar:Hide()
end

------------------------------------------------------------------------
-- Opbygning
------------------------------------------------------------------------
local function Create()
	frame = CreateFrame("Frame", "WowsengerFrame", UIParent, "BackdropTemplate")
	local size = ns.db.size or {}
	frame:SetSize(Clamp(size.w or WIDTH, MIN_W, MAX_W), Clamp(size.h or HEIGHT, MIN_H, MAX_H))
	frame:SetFrameStrata("HIGH")
	frame:SetClampedToScreen(true)
	frame:SetMovable(true)
	frame:SetResizable(true)
	Compat.SetResizeBounds(frame, MIN_W, MIN_H, MAX_W, MAX_H)
	frame:EnableMouse(true)
	frame:RegisterForDrag("LeftButton")
	frame:SetScript("OnDragStart", frame.StartMoving)
	frame:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		SavePosition(self)
	end)
	UI.Backdrop(frame)
	Place(frame)
	if UISpecialFrames then table.insert(UISpecialFrames, "WowsengerFrame") end

	body = CreateFrame("Frame", nil, frame)
	body:SetAllPoints(frame)

	-- Øverste linje: "Chats  + Clear all" over listen, samtalens navn og "_ x" over beskederne.
	local line = body:CreateTexture(nil, "ARTWORK")
	line:SetColorTexture(UI.BORDER[1], UI.BORDER[2], UI.BORDER[3], 1)
	line:SetHeight(1)
	line:SetPoint("TOPLEFT", 1, -HEAD_H)
	line:SetPoint("TOPRIGHT", -1, -HEAD_H)
	local chats = UI.Text(body, "GameFontNormal")
	chats:SetPoint("TOPLEFT", 10, -9)
	chats:SetText("Chats")
	local clear = UI.TextButton(body, "Clear all")
	clear:SetPoint("TOPRIGHT", body, "TOPLEFT", LEFT_W - 4, -5)
	clear.tip = "Delete all whisper conversations"
	clear:SetScript("OnClick", function() Window:ClearAll() end)
	frame.clear = clear
	local new = UI.TextButton(body, "+", "GameFontDisable")
	new:SetPoint("RIGHT", clear, "LEFT", 0, 0)
	new.tip = "New group"
	new:SetScript("OnClick", function() ns.NewGroup:Open() end)
	frame.new = new

	local close = UI.TextButton(body, "x", "GameFontDisable")
	close:SetPoint("TOPRIGHT", -6, -5)
	close.tip = "Close"
	close:SetScript("OnClick", function() Window:Close() end)
	frame.close = close
	local fold = UI.TextButton(body, "_", "GameFontDisable")
	fold:SetPoint("RIGHT", close, "LEFT", 0, 0)
	fold.tip = "Minimize"
	fold:SetScript("OnClick", function() Window:Fold() end)
	frame.fold = fold

	-- Venstre: samtaler
	local left = CreateFrame("Frame", nil, body)
	left:SetPoint("TOPLEFT", 1, -(HEAD_H + 2))
	left:SetPoint("BOTTOMLEFT", 1, 4)
	left:SetWidth(LEFT_W - 2)
	list = UI.ScrollList(left, RowsFor(frame:GetHeight()), ROW_H, MakeRow, RenderRow)

	local divider = body:CreateTexture(nil, "ARTWORK")
	divider:SetColorTexture(UI.BORDER[1], UI.BORDER[2], UI.BORDER[3], 1)
	divider:SetWidth(1)
	divider:SetPoint("TOPLEFT", LEFT_W, -1)
	divider:SetPoint("BOTTOMLEFT", LEFT_W, 1)

	-- Højre: samtalen
	local rightX = LEFT_W + 12
	header = UI.Text(body, "GameFontNormal")
	header:SetPoint("TOPLEFT", rightX, -9)
	sub = UI.Text(body, "GameFontDisableSmall")
	sub:SetPoint("LEFT", header, "RIGHT", 8, 0)

	local headerHit = CreateFrame("Frame", nil, body)
	headerHit:SetPoint("TOPLEFT", rightX, -4)
	headerHit:SetPoint("TOPRIGHT", -60, -4)
	headerHit:SetHeight(22)
	headerHit:EnableMouse(true)
	headerHit:RegisterForDrag("LeftButton")
	headerHit:SetScript("OnDragStart", function() frame:StartMoving() end)
	headerHit:SetScript("OnDragStop", function()
		frame:StopMovingOrSizing()
		SavePosition(frame)
	end)
	headerHit:SetScript("OnEnter", function(self)
		if not selected or not selected:find("^g:") then return end
		GameTooltip:SetOwner(self, "ANCHOR_BOTTOMLEFT")
		GroupTooltip(selected:sub(3))
		GameTooltip:Show()
	end)
	headerHit:SetScript("OnLeave", function() GameTooltip:Hide() end)

	view = UI.MessageView(body)
	view.scroll:SetPoint("TOPLEFT", LEFT_W + 1, -(HEAD_H + 1))
	view.scroll:SetPoint("BOTTOMRIGHT", -2, 40)

	empty = UI.Text(body, "GameFontDisable")
	empty:SetPoint("CENTER", body, "CENTER", LEFT_W / 2, 0)
	empty:SetText("Pick a conversation, or press + to create a group.")

	input = UI.EditBox(body, WIDTH - rightX - 20)
	input:SetPoint("BOTTOMLEFT", rightX + 6, 12)
	input:SetPoint("BOTTOMRIGHT", -26, 12)
	input:SetMaxLetters(255)
	input.placeholder = UI.Text(input, "GameFontDisableSmall")
	input.placeholder:SetPoint("LEFT", 2, 0)
	input:SetScript("OnEnterPressed", function() Window:SendInput() end)
	input:SetScript("OnTextChanged", function(self)
		self.placeholder:SetText((self:GetText() or "") == "" and (self.hint or "") or "")
	end)
	Compat.HookInsertLink(function(link)
		if input:IsVisible() and input:HasFocus() then input:Insert(link) end
	end)

	-- Træk i hjørnet for at gøre vinduet større (samme greb som Blizzards chatvinduer).
	local grip = CreateFrame("Button", nil, body)
	grip:SetSize(16, 16)
	grip:SetPoint("BOTTOMRIGHT", -3, 3)
	grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
	grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
	grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
	grip:SetScript("OnMouseDown", function(_, button)
		if button == "LeftButton" then frame:StartSizing("BOTTOMRIGHT") end
	end)
	grip:SetScript("OnMouseUp", function()
		frame:StopMovingOrSizing()
		Window:SaveSize()
	end)
	frame.grip = grip

	frame:SetScript("OnSizeChanged", function(_, _, height) Layout(height) end)
	frame:SetScript("OnShow", function()
		if selected then Data:ClearUnread(selected) end
		Window:Refresh()
	end)
	frame:Hide()
	CreateBar()
end

function Window:Refresh()
	UpdateBar()
	if not frame or not frame:IsShown() then return end
	if selected and not Data:Exists(selected) then selected = nil end
	list:SetItems(Items())
	RenderConversation()
	ns.Changed("unread")
end

local pending = false
function Window:RequestRefresh()
	if not frame or not frame:IsShown() or pending then return end
	pending = true
	C_Timer.After(0.1, function()
		pending = false
		Window:Refresh()
	end)
end

-- Markøren i skrivefeltet, når man vælger en samtale (Esc slipper den igen).
local function FocusInput()
	if input and input:IsShown() then input:SetFocus() end
end

function Window:Select(conv)
	selected = conv
	ns.db.lastConv = conv
	Data:ClearUnread(conv)
	self:Refresh()
	FocusInput()
end

function Window:Open(conv)
	if not frame then Create() end
	-- Foldet sammen (også når toasten åbner): vinduet folder ud dér, hvor titellinjen står.
	if bar:IsShown() then
		SavePosition(bar)
		bar:Hide()
		ns.db.folded = nil
		Place(frame)
	end
	if conv then
		selected = conv
		ns.db.lastConv = conv
		Data:ClearUnread(conv)
	end
	frame:Show()
	self:Refresh()
	if conv then FocusInput() end
end

function Window:Fold()
	if not frame then Create() end
	if frame:IsShown() then SavePosition(frame) end
	if input:HasFocus() then input:ClearFocus() end
	frame:Hide()
	Place(bar)
	ns.db.folded = true
	UpdateBar()
	bar:Show()
end

function Window:Unfold()
	if not selected and ns.db.lastConv then selected = ns.db.lastConv end
	self:Open()
end

function Window:Close()
	if bar then bar:Hide() end
	if frame then frame:Hide() end
	ns.db.folded = nil
end

function Window:Toggle()
	if frame and frame:IsShown() then
		frame:Hide()
	else
		self:Unfold() -- åbner, også når den er foldet sammen
	end
end

function Window:IsShown() return frame ~= nil and frame:IsShown() end
function Window:IsFolded() return bar ~= nil and bar:IsShown() end
function Window:BarText() return bar and bar.title:GetText() end
function Window:Frame() return frame end
function Window:Hide() if frame then frame:Hide() end end
function Window:Selected() return selected end
function Window:Lines() return lines end
function Window:Items() return frame and frame:IsShown() and list.items or {} end
function Window:Rows() return list and list.rows or {}, list and list.visible or 0 end
function Window:InputFocused() return input ~= nil and input:HasFocus() end
function Window:Header() return header and header:GetText(), sub and sub:GetText() end
function Window:Type(text)
	input:SetText(text)
	self:SendInput()
end

-- Var vinduet foldet sammen ved logout/reload, står titellinjen der igen.
ns.On("PLAYER_LOGIN", function()
	if ns.db.folded then Window:Fold() end
end)

------------------------------------------------------------------------
-- Nye beskeder: ulæst, toast, opdatering
------------------------------------------------------------------------
ns.Listen(function(what, key, entry)
	if what == "incoming" then
		local conv = key
		local visible = (Window:IsShown() and selected == conv) or ns.Tabs:Viewing(conv)
		if not visible then Data:AddUnread(conv) end
		-- Guild- og gruppechat giver aldrig en toast: de tælles kun på deres fane.
		if not visible and not Window:IsShown() and conv:sub(1, 2) ~= "c:" then
			local isGroup = conv:find("^g:") ~= nil
			local sender = isGroup and entry.a or conv:sub(3)
			local text = entry.x
			if entry.hidden then text = "(hidden during an encounter)" end
			ns.Toast:Notify(conv, sender, text, isGroup)
		end
		ns.Changed("unread")
	elseif what == "removed" then
		local g = Groups:Get(key)
		ns.Print(("you are no longer in %s."):format(g and g.name or "a group"))
	elseif what == "added" then
		local g = Groups:Get(key)
		if g then ns.Print(("you were added to the group %s. Open it with the minimap button."):format(g.name)) end
	end
	if what == "unread" then
		UpdateBar()
	else
		Window:RequestRefresh()
	end
end)

-- Wowsenger – fælles UI-hjælpere: rammer, rullelister, ja/nej-boks, navne og tekster.
-- Ingen Blizzard-popups (StaticPopup/EasyMenu): på Mainline/Forever giver addon-kode i dem "taint"
-- (lært i Grudge 0.1.0). Derfor egne små vinduer her og i Menu.lua.
local _, ns = ...

local Compat = ns.Compat
local Data = ns.Data

local UI = {}
ns.UI = UI

UI.GRAY = "|cff808080"
UI.YELLOW = "|cffffd100"

-- Flad mørk ramme med en tynd kant (brugerens valg 2026-12-15: "Messenger-stil" i stedet for
-- Blizzards guldkant). Alle Wowsengers vinduer, menuer og bokse bruger den.
UI.FLAT = { bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Buttons\\WHITE8x8", edgeSize = 1 }
UI.BG = { 0.08, 0.08, 0.10 }
UI.BORDER = { 0.23, 0.24, 0.28 }

function UI.Backdrop(frame)
	if not frame.SetBackdrop then return end
	frame:SetBackdrop(UI.FLAT)
	frame:SetBackdropColor(UI.BG[1], UI.BG[2], UI.BG[3], 0.96)
	frame:SetBackdropBorderColor(UI.BORDER[1], UI.BORDER[2], UI.BORDER[3], 1)
end

-- Afrundet kant til bobler og faner (tooltip-kanten er den eneste afrundede, alle klienter har).
UI.ROUND = {
	bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
	edgeSize = 10, insets = { left = 2, right = 2, top = 2, bottom = 2 },
}

function UI.Round(frame, r, g, b, a)
	if not frame.SetBackdrop then return end
	frame:SetBackdrop(UI.ROUND)
	frame:SetBackdropColor(r, g, b, a or 1)
	frame:SetBackdropBorderColor(UI.BORDER[1], UI.BORDER[2], UI.BORDER[3], 1)
end

-- Lille tekstknap uden ramme: grå, hvid når musen er over ("Clear all", "x").
function UI.TextButton(parent, text, font)
	local b = CreateFrame("Button", nil, parent)
	b.text = UI.Text(b, font or "GameFontDisableSmall")
	b.text:SetPoint("CENTER")
	b.text:SetText(text)
	b:SetSize((tonumber(b.text:GetStringWidth()) or 40) + 10, 20)
	b:SetScript("OnEnter", function(self)
		self.text:SetTextColor(1, 1, 1)
		if self.tip then
			GameTooltip:SetOwner(self, "ANCHOR_TOP")
			GameTooltip:AddLine(self.tip)
			GameTooltip:Show()
		end
	end)
	b:SetScript("OnLeave", function(self)
		self.text:SetTextColor(0.5, 0.5, 0.5)
		GameTooltip:Hide()
	end)
	return b
end

function UI.Button(parent, text, width)
	local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	b:SetSize(width or 90, 22)
	b:SetText(text)
	return b
end

function UI.EditBox(parent, width)
	local e = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
	e:SetSize(width, 20)
	e:SetAutoFocus(false)
	e:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
	return e
end

function UI.Text(parent, font, layer)
	return parent:CreateFontString(nil, layer or "OVERLAY", font or "GameFontHighlightSmall")
end

-- Navn til visning: "You" for egne karakterer, kort navn på egen realm, klassefarvet.
UI.BNET = "|cff82c5ff" -- Blizzards farve for Battle.net-whispers

function UI.Name(name)
	if Data:IsMine(name) then return "You" end
	if Compat.IsBNetKey(name) then return UI.BNET .. Compat.ShortName(name) .. "|r" end
	return Compat.ColorName(Compat.ShortName(name), Data:Class(name))
end

function UI.Clock(t)
	return date("%H:%M", t)
end

function UI.Day(t)
	return date("%a %d %b", t)
end

function UI.Ago(t)
	if not t or t == 0 then return "never" end
	local s = Compat.Now() - t
	if s < 120 then return "just now" end
	if s < 7200 then return ("%d min ago"):format(math.floor(s / 60)) end
	if s < 172800 then return ("%d hours ago"):format(math.floor(s / 3600)) end
	return ("%d days ago"):format(math.floor(s / 86400))
end

-- Tekst fra andre: links (item, spell, player) beholdes, teksturer og andre koder fjernes.
function UI.Clean(text)
	if type(text) ~= "string" then return "" end
	text = text:gsub("|T.-|t", ""):gsub("|A.-|a", ""):gsub("|K.-|k", "")
	text = text:gsub("[\r\n]+", " ")
	return text
end

-- Samtalens titel: gruppenavn eller personens navn.
function UI.ConvTitle(conv)
	local kind, key = conv:match("^(%a):(.+)$")
	if kind == "g" then
		local g = ns.Groups:Get(key)
		return g and g.name or "?"
	elseif kind == "w" then
		return UI.Name(key)
	elseif kind == "c" then
		return (UI.CHANNEL[key] or "") .. ns.Channels:Title(key) .. "|r"
	end
	return "?"
end

------------------------------------------------------------------------
-- En samtale som tekstlinjer: bruges både af vinduet og af boblen over fanelinjen.
------------------------------------------------------------------------
UI.CHANNEL = { guild = "|cff40ff40", party = "|cffaaaaff" } -- Blizzards chatfarver for guild og party

-- Samtalen som poster: { kind = "day"|"note", text } eller
-- { kind = "msg", out, name, t, text, group = true når navnet skal stå på boblen }.
-- Returnerer også undertitlen ("Whisper", "4 members, 2 online") og teksten i det tomme skrivefelt.
function UI.ConvEntries(conv)
	local out, lastDay = {}, nil
	local function Day(t)
		local day = UI.Day(t)
		if day ~= lastDay then
			out[#out + 1] = { kind = "day", text = day }
			lastDay = day
		end
	end
	local kind, key = conv:match("^(%a):(.+)$")
	if kind == "g" then
		local Groups = ns.Groups
		local g = Groups:Get(key)
		if not g then return out, "", "" end
		for _, m in ipairs(Groups:Messages(key)) do
			Day(m.t)
			if Groups:IsCatchupStart(key, m) then out[#out + 1] = { kind = "note", text = "While you were offline", yellow = true } end
			out[#out + 1] = { kind = "msg", out = Data:IsMine(m.a), name = m.a, t = m.t, text = UI.Clean(m.x), group = true }
		end
		local online = 0
		for _, name in ipairs(Groups:Others(g)) do
			if ns.Comm:IsOnline(name) then online = online + 1 end
		end
		return out, ("%d members, %d online"):format(#Groups:Members(g), online), "Message " .. g.name .. "..."
	elseif kind == "c" then
		for _, e in ipairs(ns.Channels:Messages(key)) do
			Day(e.t)
			out[#out + 1] = { kind = "msg", out = Data:IsMine(e.a), name = e.a, t = e.t, text = UI.Clean(e.x), group = true }
		end
		local title = ns.Channels:Title(key)
		return out, title .. " chat", "Message " .. title .. "..."
	end
	-- Battle.net: det, der blev skrevet i Battle.net-appen, mens man var ude af spillet, kan en addon
	-- ikke hente. En grå linje viser, hvor hullet kan være (før den første besked efter seneste login).
	local bnet = Compat.IsBNetKey(key)
	local loginAt = bnet and ns.DB.loginAt or nil
	local prev
	for _, e in ipairs(ns.Whispers:Messages(key)) do
		Day(e.t)
		if loginAt and prev and prev.t < loginAt and e.t >= loginAt then
			out[#out + 1] = { kind = "note", text = "messages from the Battle.net app while you were away are not shown" }
		end
		prev = e
		local text = e.hidden and (UI.GRAY .. "message hidden during an encounter, see your normal chat|r")
			or UI.Clean(e.x)
		out[#out + 1] = { kind = "msg", out = e.out and true or false, name = key, t = e.t, text = text }
	end
	return out, bnet and "Battle.net whisper" or "Whisper", "Whisper " .. Compat.ShortName(key) .. "..."
end

-- En post som én tekstlinje ("20:01 Anna: hi"): til tooltips og test.
function UI.EntryLine(e)
	if e.kind == "day" then return UI.GRAY .. "-- " .. e.text .. " --|r" end
	if e.kind == "note" then return (e.yellow and UI.YELLOW or UI.GRAY) .. "-- " .. e.text .. " --|r" end
	return ("%s%s|r %s: %s"):format(UI.GRAY, UI.Clock(e.t), e.out and "You" or UI.Name(e.name), e.text)
end

function UI.ConvLines(conv)
	local entries, subtitle, hint = UI.ConvEntries(conv)
	local out = {}
	for i, e in ipairs(entries) do out[i] = UI.EntryLine(e) end
	return out, subtitle, hint
end

-- Seneste linje, kort og uden koder, til listen i vinduet ("You: 5 min", "Bob: anyone for hc?").
function UI.Preview(conv)
	local kind, key = conv:match("^(%a):(.+)$")
	local list = (kind == "w" and ns.DB.whispers[key]) or (kind == "g" and ns.DB.messages[key])
		or (kind == "c" and ns.DB.channels[key]) or nil
	local e = list and list[#list]
	if not e then return "" end
	local text = e.hidden and "(hidden during an encounter)" or UI.Clean(e.x)
	text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|H.-|h(.-)|h", "%1")
	if kind == "w" then return (e.out and "You: " or "") .. text end
	return (Data:IsMine(e.a) and "You" or Compat.ShortName(e.a)) .. ": " .. text
end

-- Sender det, der er skrevet i et af vores skrivefelter, til samtalen.
function UI.ConvSend(conv, text)
	local kind, key = conv:match("^(%a):(.+)$")
	if kind == "g" then
		ns.Groups:Post(key, text)
	elseif kind == "c" then
		if not ns.Channels:Send(key, text) then ns.Print("could not send the message.") end
	elseif not ns.Whispers:Send(key, text) then
		if Compat.IsBNetKey(key) then
			ns.Print(("could not find %s on your Battle.net friends list."):format(key))
		else
			ns.Print("could not send the whisper.")
		end
	end
end

------------------------------------------------------------------------
-- Rulleliste med faste rækker (FauxScrollFrame). make(row, i) bygger en række, render(row, item) fylder den.
------------------------------------------------------------------------
local scrollCount = 0
function UI.ScrollList(parent, rows, rowHeight, make, render)
	scrollCount = scrollCount + 1
	local list = { rows = {}, items = {}, visible = 0 }
	local scroll = CreateFrame("ScrollFrame", "WowsengerScroll" .. scrollCount, parent, "FauxScrollFrameTemplate")
	scroll:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, 0)
	scroll:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -22, 0)
	list.scroll = scroll
	-- Antal synlige rækker kan ændres (vinduet kan trækkes større); rækker laves først, når de skal bruges.
	function list:SetVisibleRows(n)
		n = math.max(1, math.floor(n))
		for i = #self.rows + 1, n do
			local row = CreateFrame("Button", nil, parent)
			row:SetHeight(rowHeight)
			row:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -(i - 1) * rowHeight)
			row:SetPoint("RIGHT", parent, "RIGHT", -24, 0)
			make(row, i)
			self.rows[i] = row
		end
		self.visible = n
	end
	list:SetVisibleRows(rows)
	function list:Update()
		local offset = FauxScrollFrame_GetOffset(scroll) or 0
		for i, row in ipairs(self.rows) do
			local item = i <= self.visible and self.items[offset + i] or nil
			row.item = item
			if item then
				render(row, item)
				row:Show()
			else
				row:Hide()
			end
		end
		FauxScrollFrame_Update(scroll, #self.items, self.visible, rowHeight)
	end
	scroll:SetScript("OnVerticalScroll", function(self, offset)
		FauxScrollFrame_OnVerticalScroll(self, offset, rowHeight, function() list:Update() end)
	end)
	function list:SetItems(items)
		self.items = items
		self:Update()
	end
	return list
end

------------------------------------------------------------------------
-- Ja/nej-boks
------------------------------------------------------------------------
local confirm
function UI.Confirm(text, yesText, onYes)
	if not confirm then
		confirm = CreateFrame("Frame", "WowsengerConfirm", UIParent, "BackdropTemplate")
		confirm:SetSize(320, 116)
		confirm:SetPoint("TOP", UIParent, "TOP", 0, -160)
		confirm:SetFrameStrata("DIALOG")
		confirm:SetClampedToScreen(true)
		confirm:EnableMouse(true)
		UI.Backdrop(confirm)
		confirm.text = UI.Text(confirm, "GameFontHighlight")
		confirm.text:SetPoint("TOP", 0, -22)
		confirm.text:SetWidth(280)
		confirm.yes = UI.Button(confirm, YES or "Yes", 110)
		confirm.yes:SetPoint("BOTTOMRIGHT", confirm, "BOTTOM", -4, 16)
		confirm.no = UI.Button(confirm, CANCEL or "Cancel", 110)
		confirm.no:SetPoint("BOTTOMLEFT", confirm, "BOTTOM", 4, 16)
		confirm.no:SetScript("OnClick", function() confirm:Hide() end)
		if UISpecialFrames then table.insert(UISpecialFrames, "WowsengerConfirm") end
	end
	confirm.text:SetText(text)
	confirm.yes:SetText(yesText or YES or "Yes")
	confirm.yes:SetScript("OnClick", function()
		confirm:Hide()
		onYes()
	end)
	confirm:Show()
end

function UI.ConfirmShown()
	return confirm ~= nil and confirm:IsShown(), confirm and confirm.text:GetText()
end

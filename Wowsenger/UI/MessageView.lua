-- Wowsenger – beskedvisning med bobler (brugerens valg 2026-12-15: "Messenger-stil").
-- Egne beskeder står til højre i blå bobler, andres til venstre i grå; i grupper og kanaler står
-- navnet over boblen. Dagslinjer og noter står i midten. Bruges af vinduet og af boblen over fanerne.
-- Kun de seneste LIMIT poster bygges; ruller man op til toppen, hentes de næste.
local _, ns = ...

local Compat = ns.Compat
local UI = ns.UI

local LIMIT = 60
local PAD, GAP = 8, 4
local OUT = { 0.12, 0.29, 0.48 }
local IN = { 0.15, 0.16, 0.21 }

local function Num(v, fallback)
	v = tonumber(v)
	if not v or v <= 0 then return fallback end
	return v
end

local function MakeRow(view)
	local row = CreateFrame("Frame", nil, view.content, "BackdropTemplate")
	row.text = UI.Text(row, ChatFontNormal and "ChatFontNormal" or "GameFontHighlight")
	row.text:SetJustifyH("LEFT")
	if row.text.SetWordWrap then row.text:SetWordWrap(true) end
	row.name = UI.Text(row, "GameFontNormalSmall")
	row.time = UI.Text(row, "GameFontDisableSmall")
	-- Links i teksten (items, spillere) kan klikkes.
	if row.SetHyperlinksEnabled then
		row:EnableMouse(true)
		row:SetHyperlinksEnabled(true)
		row:SetScript("OnHyperlinkClick", function(_, link, text, button)
			Compat.ItemRef(link, text, button, DEFAULT_CHAT_FRAME)
		end)
	end
	return row
end

-- Lægger én post ud og returnerer dens højde.
local function Fill(row, e, width, y)
	row:ClearAllPoints()
	row.text:ClearAllPoints()
	row.name:ClearAllPoints()
	row.time:ClearAllPoints()
	if e.kind ~= "msg" then
		if row.SetBackdrop then row:SetBackdrop(nil) end
		row.name:SetText("")
		row.time:SetText("")
		row.text:SetWidth(width - 2 * PAD)
		row.text:SetJustifyH("CENTER")
		row.text:SetText((e.yellow and UI.YELLOW or UI.GRAY) .. e.text .. "|r")
		row.text:SetPoint("CENTER")
		row:SetSize(width, 18)
		row:SetPoint("TOPLEFT", row:GetParent(), "TOPLEFT", 0, -y)
		return 18
	end
	local showName = e.group and not e.out
	local max = math.max(80, math.floor(width * 0.72))
	row.text:SetJustifyH("LEFT")
	row.text:SetWidth(max - 16)
	row.text:SetText(e.text)
	local natural = Num(row.text.GetUnboundedStringWidth and row.text:GetUnboundedStringWidth() or row.text:GetStringWidth(), max - 16)
	local w = math.min(natural + 2, max - 16) -- +2: afrunding må ikke bryde det sidste ord om
	row.text:SetWidth(w)
	local h = Num(row.text:GetStringHeight(), 14)
	local top = 0
	if showName then
		row.name:SetText(UI.Name(e.name))
		row.name:SetPoint("BOTTOMLEFT", row, "TOPLEFT", 6, 1)
		top = 13
	else
		row.name:SetText("")
	end
	if e.out then
		UI.Round(row, OUT[1], OUT[2], OUT[3])
		row:SetPoint("TOPRIGHT", row:GetParent(), "TOPRIGHT", -PAD, -(y + top))
		row.time:SetPoint("RIGHT", row, "LEFT", -5, 0)
	else
		UI.Round(row, IN[1], IN[2], IN[3])
		row:SetPoint("TOPLEFT", row:GetParent(), "TOPLEFT", PAD, -(y + top))
		row.time:SetPoint("LEFT", row, "RIGHT", 5, 0)
	end
	row.time:SetText(UI.Clock(e.t))
	row.text:SetPoint("TOPLEFT", 8, -5)
	row:SetSize(w + 16, h + 10)
	return h + 10 + top
end

function UI.MessageView(parent)
	local view = { rows = {}, entries = {}, limit = LIMIT, shown = 0 }
	local scroll = CreateFrame("ScrollFrame", nil, parent)
	local content = CreateFrame("Frame", nil, scroll)
	content:SetSize(10, 10)
	scroll:SetScrollChild(content)
	view.scroll, view.content = scroll, content

	local function Range()
		return math.max(0, Num(content:GetHeight(), 0) - Num(scroll:GetHeight(), 0))
	end

	function view:Layout(keep)
		local width = Num(scroll:GetWidth(), 300)
		content:SetWidth(width)
		local fromBottom = Range() - (tonumber(scroll:GetVerticalScroll()) or 0)
		local first = math.max(1, #self.entries - self.limit + 1)
		local y, n = PAD, 0
		for i = first, #self.entries do
			n = n + 1
			local row = self.rows[n]
			if not row then
				row = MakeRow(self)
				self.rows[n] = row
			end
			y = y + Fill(row, self.entries[i], width, y) + GAP
			row:Show()
		end
		for i = n + 1, #self.rows do self.rows[i]:Hide() end
		self.shown = n
		content:SetHeight(y + PAD)
		-- Nederst som standard; ved "hent ældre" bliver man, hvor man var.
		scroll:SetVerticalScroll(keep and math.max(0, Range() - fromBottom) or Range())
	end

	-- entries fra UI.ConvEntries. Samme samtale med nyt i bunden ruller ned; en anden samtale starter forfra.
	function view:Set(entries, reset)
		if reset then self.limit = LIMIT end
		self.entries = entries
		self:Layout(false)
	end

	scroll:EnableMouseWheel(true)
	scroll:SetScript("OnMouseWheel", function(self, delta)
		local at = (tonumber(self:GetVerticalScroll()) or 0) - delta * 40
		if at <= 0 and delta > 0 and view.limit < #view.entries then
			view.limit = view.limit + LIMIT
			view:Layout(true)
			return
		end
		self:SetVerticalScroll(math.max(0, math.min(Range(), at)))
	end)
	-- Bredden ændres, når vinduet trækkes større: boblerne skal brydes om.
	scroll:SetScript("OnSizeChanged", function()
		if view.sizing then return end
		view.sizing = true
		view:Layout(false)
		view.sizing = false
	end)
	return view
end

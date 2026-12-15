-- Wowsenger – guild- og gruppechat (party/raid) som samtaler (brugerens valg 2026-12-15).
-- Blizzards chat viser dem stadig; Wowsenger gemmer de seneste linjer, så de kan følges på en fane.
-- Ingen toast og ingen lyd, og de tæller ikke med i minimap-knappens tal: kun på deres egen fane.
local _, ns = ...

local Compat = ns.Compat
local Data = ns.Data

local Channels = {}
ns.Channels = Channels

Channels.TITLES = { guild = "Guild", party = "Party" }

function Channels:Messages(key) return ns.DB.channels[key] or {} end

function Channels:Title(key)
	if key == "party" and Compat.InRaid() then return "Raid" end
	return self.TITLES[key] or "?"
end

function Channels:Clear(key)
	if not ns.DB.channels[key] then return false end
	ns.DB.channels[key] = nil
	ns.DB.unread["c:" .. key] = nil
	ns.Changed("channel", key)
	ns.Changed("unread")
	return true
end

function Channels:Send(key, text)
	if type(text) ~= "string" or text == "" then return false end
	text = text:sub(1, 255)
	if key == "guild" then return Compat.SendChat(text, "GUILD") end
	if key == "party" then return Compat.SendChat(text, Compat.InRaid() and "RAID" or "PARTY") end
	return false
end

local function Record(key, text, sender)
	-- Secret tekst (bosskamp, M+) kan ikke gemmes; den står i Blizzards chat som normalt.
	if Compat.IsSecret(text) or type(text) ~= "string" then return end
	local name = Compat.FullName(sender)
	if not name then return end
	local list = ns.DB.channels[key]
	if not list then
		list = {}
		ns.DB.channels[key] = list
	end
	local entry = { a = name, t = Compat.Now(), x = text }
	table.insert(list, entry)
	while #list > Data.MAX_CHANNEL do table.remove(list, 1) end
	if not Data:IsMine(name) then ns.Changed("incoming", "c:" .. key, entry) end
	ns.Changed("channel", key)
end

ns.On("CHAT_MSG_GUILD", function(text, sender) Record("guild", text, sender) end)
for _, event in ipairs({ "CHAT_MSG_PARTY", "CHAT_MSG_PARTY_LEADER", "CHAT_MSG_RAID", "CHAT_MSG_RAID_LEADER",
	"CHAT_MSG_RAID_WARNING", "CHAT_MSG_INSTANCE_CHAT", "CHAT_MSG_INSTANCE_CHAT_LEADER" }) do
	ns.On(event, function(text, sender) Record("party", text, sender) end)
end

-- Gruppen er opløst (eller forladt): samtalen ryddes, den hørte til den gruppe.
ns.On("GROUP_ROSTER_UPDATE", function()
	if not Compat.InGroup() then Channels:Clear("party") end
end)

-- Ulæst i guild/party fra sidste gang er ikke noget, man mangler at svare på.
ns.OnLoad(function()
	for key in pairs(Channels.TITLES) do ns.DB.unread["c:" .. key] = nil end
end)

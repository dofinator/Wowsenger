-- Wowsenger – almindelige 1:1-whispers (også med folk uden addonen). Blizzards chat viser dem stadig
-- (brugerens valg 2026-11-21); Wowsenger gemmer en kopi og viser samtalen i sit vindue.
-- Under encounters/M+ kan teksten være "secret": så gemmes kun en grå markering (SPEC.md §7).
local _, ns = ...

local Compat = ns.Compat
local Data = ns.Data

local Whispers = {}
ns.Whispers = Whispers

-- Nyeste først.
function Whispers:List()
	local list = {}
	for name in pairs(ns.DB.whispers) do list[#list + 1] = name end
	table.sort(list, function(a, b)
		local ta, tb = Data:LastWhisperTime(a), Data:LastWhisperTime(b)
		if ta ~= tb then return ta > tb end
		return a < b
	end)
	return list
end

function Whispers:Messages(name) return ns.DB.whispers[name] or {} end

-- Åbner en (evt. tom) samtale med en person.
function Whispers:Open(name)
	if not Compat.IsBNetKey(name) then name = Compat.FullName(name) end
	if not name then return end
	ns.DB.whispers[name] = ns.DB.whispers[name] or {}
	return name
end

-- Sletter samtalen og giver det slettede tilbage, så det kan fortrydes (Undo i listen).
function Whispers:Delete(name)
	local list = ns.DB.whispers[name]
	if not list then return nil end
	local conv = "w:" .. name
	local removed = { name = name, list = list, unread = ns.DB.unread[conv] }
	ns.DB.whispers[name] = nil
	ns.DB.unread[conv] = nil
	return removed
end

-- Fortryd: lægger de slettede linjer tilbage foran det, der evt. er kommet til siden.
function Whispers:Restore(removed)
	if not removed then return end
	local now = ns.DB.whispers[removed.name]
	local list = removed.list
	if now then
		for _, e in ipairs(now) do table.insert(list, e) end
		while #list > Data.MAX_WHISPERS do table.remove(list, 1) end
	end
	ns.DB.whispers[removed.name] = list
	local conv = "w:" .. removed.name
	if removed.unread then ns.DB.unread[conv] = (ns.DB.unread[conv] or 0) + removed.unread end
end

-- "Clear all" i vinduet: alle 1:1-samtaler undtagen de fastgjorte. Returnerer antallet.
function Whispers:ClearAll()
	local n = 0
	for name in pairs(ns.DB.whispers) do
		local conv = "w:" .. name
		if not ns.db.pinned[conv] then
			ns.DB.whispers[name] = nil
			ns.DB.unread[conv] = nil
			n = n + 1
		end
	end
	if n > 0 then ns.Changed("whisper") end
	return n
end

function Whispers:Send(name, text)
	if type(text) ~= "string" or text == "" or not name then return false end
	-- Kopien gemmes, når spillet bekræfter med CHAT_MSG_(BN_)WHISPER_INFORM.
	if Compat.IsBNetKey(name) then
		return Compat.SendBNetWhisper(name, text:sub(1, 255))
	end
	ns.Comm.userSentAt[name] = GetTime()
	return Compat.SendWhisper(text:sub(1, 255), name)
end

-- Karakter-samtaler (ikke Battle.net), til fx "New group"-kandidater.
function Whispers:Characters()
	local out = {}
	for _, key in ipairs(self:List()) do
		if not Compat.IsBNetKey(key) then out[#out + 1] = key end
	end
	return out
end

local function ClassFromGUID(guid)
	guid = Compat.Safe(guid)
	if type(guid) ~= "string" or not GetPlayerInfoByGUID then return nil end
	local ok, _, class = pcall(GetPlayerInfoByGUID, guid)
	return ok and Compat.Safe(class) or nil
end

-- name = "Navn-Realm" eller en BattleTag.
local function Store(out, text, name, guid)
	local entry = { out = out or nil, t = Compat.Now() }
	if Compat.IsSecret(text) or type(text) ~= "string" then
		entry.hidden = true
	else
		entry.x = text
	end
	local class = ClassFromGUID(guid)
	if class then Data:Peer(name).class = class end
	if Compat.IsFriendGUID(guid) then Data:Peer(name).friend = true end
	Data:AddWhisper(name, entry)
	if not out then ns.Changed("incoming", "w:" .. name, entry) end
	ns.Changed("whisper", name)
end

local function Record(out, text, name, guid)
	name = Compat.FullName(name)
	if not name or Data:IsMine(name) then return end
	Store(out, text, name, guid)
end

ns.On("CHAT_MSG_WHISPER", function(text, sender, _, _, _, flags, _, _, _, _, _, guid)
	-- GM-whispers og den slags hører ikke hjemme i en vennesamtale.
	if Compat.Safe(flags) == "GM" then return end
	Record(false, text, sender, guid)
end)

ns.On("CHAT_MSG_WHISPER_INFORM", function(text, target, _, _, _, _, _, _, _, _, _, guid)
	Record(true, text, target, guid)
end)

-- Battle.net: argument 13 er vennens konto-id (afsender ved WHISPER, modtager ved INFORM).
-- Navnet (argument 2) er en beskyttet |K-streng og bruges ikke.
local function RecordBNet(out, text, bnetID)
	local tag = Compat.BNetTag(bnetID)
	if not tag then
		ns.Debug("Battle.net whisper without a readable BattleTag ignored")
		return
	end
	Store(out, text, tag)
end

ns.On("CHAT_MSG_BN_WHISPER", function(text, _, _, _, _, _, _, _, _, _, _, _, bnetID)
	RecordBNet(false, text, bnetID)
end)

ns.On("CHAT_MSG_BN_WHISPER_INFORM", function(text, _, _, _, _, _, _, _, _, _, _, _, bnetID)
	RecordBNet(true, text, bnetID)
end)

------------------------------------------------------------------------
-- Fremmede ryddes væk af sig selv (brugerens valg 2026-12-15): en whisper-samtale med en, der hverken
-- er ven, i guilden, i en af mine grupper, har Wowsenger eller er fastgjort, slettes, når den har
-- ligget stille i KEEP_STRANGER. Fanen er væk allerede efter en time (UI/Tabs.lua).
-- Kan det ikke afgøres, hvem der er venner (Compat.KnownPeople() = nil), slettes intet.
------------------------------------------------------------------------
Whispers.KEEP_STRANGER = 24 * 3600

local function InMyGroups(name)
	for _, g in pairs(ns.DB.groups) do
		if not g.left and g.members and g.members[name] then return true end
	end
	return false
end

function Whispers:IsStranger(name, known)
	if Compat.IsBNetKey(name) or ns.db.pinned["w:" .. name] then return false end
	local peer = ns.DB.peers[name]
	if peer and (peer.friend or peer.addon) then return false end
	return not known[name] and not InMyGroups(name)
end

function Whispers:Purge()
	local known = Compat.KnownPeople()
	if not known then return 0 end
	local now, n = Compat.Now(), 0
	for name in pairs(ns.DB.whispers) do
		if now - Data:LastWhisperTime(name) > self.KEEP_STRANGER and self:IsStranger(name, known) then
			ns.DB.whispers[name] = nil
			ns.DB.unread["w:" .. name] = nil
			n = n + 1
		end
	end
	if n > 0 then
		ns.Debug("removed %d old conversations with strangers", n)
		ns.Changed("whisper")
		ns.Changed("unread")
	end
	return n
end

-- Første gang et minut efter login (guild-listen skal være hentet), derefter hvert 10. minut.
ns.On("PLAYER_LOGIN", function()
	local function Tick()
		Whispers:Purge()
		C_Timer.After(600, Tick)
	end
	C_Timer.After(60, Tick)
end)

-- Rigtigt login (ikke /reload): bruges til linjen om Battle.net-appen (UI.ConvLines).
ns.On("PLAYER_ENTERING_WORLD", function(initial)
	if initial == true then ns.DB.loginAt = Compat.Now() end
end)

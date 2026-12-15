"""Wowsenger – simulator: den rigtige addon-kode i flere falske WoW-klienter (Lua 5.1 via lupa).

    pip install lupa
    python tools/sim.py            # alle scenarier
    python tools/sim.py 3 7        # kun scenarie 3 og 7
    python tools/sim.py -v         # vis chat-linjer ved fejl

Verden: klienter, der er online, får addon-whispers og whispers med det samme (ved næste step);
til en offline spiller svarer "serveren" med "No player named '%s' is currently playing." som i spillet.
Logout gemmer WowsengerDB, login starter en ny Lua-runtime med den gemte data (som /reload).
"""
import os
import re
import sys

from lupa import lua51

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ADDON = os.path.join(ROOT, "Wowsenger")
VERBOSE = "-v" in sys.argv
NOT_FOUND = "No player named '%s' is currently playing."
ALLOWED_GLOBALS = ("WowsengerDB", "WowsengerTestDB", "SLASH_WOWSENGER1", "SLASH_WOWSENGER2")


def toc_files(toc="Wowsenger.toc"):
    files = []
    with open(os.path.join(ADDON, toc), encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith("#"):
                files.append(line.replace("\\", os.sep))
    return files


def strip(s):
    if s is None:
        return None
    s = str(s)
    s = re.sub(r"\|c[0-9a-fA-F]{8}", "", s).replace("|r", "")
    s = re.sub(r"\|H.-?\|h(.*?)\|h", r"\1", s)
    return s


def items(t):
    return list(t.items()) if t is not None else []


def values(t):
    return [v for _, v in sorted(items(t), key=lambda kv: kv[0])] if t is not None else []


class Client:
    def __init__(self, world, name, realm="Spineshatter", cls="PRIEST", db=None, account=None,
                 addons=("Wowsenger",)):
        # addons: mappenavne i indlæsningsrækkefølge, fx ("Wowsenger", "WowsengerTest") når begge er slået til.
        self.addon = addons[0]
        self.world = world
        self.name, self.realm = name, realm
        self.full = f"{name}-{realm}"
        self.account = account or self.full
        self.lua = lua51.LuaRuntime(unpack_returned_tuples=True)
        with open(os.path.join(ROOT, "tools", "wowmock.lua"), encoding="utf-8") as f:
            self.lua.execute(f.read())
        self.mock = self.lua.globals().mock
        self.mock.now = world.now
        self.mock.player = self.lua.table_from({"name": name, "realm": realm, "class": cls})
        self.mock.guids = self.lua.table()
        if db:
            self.lua.execute(self.addon + "DB = " + db)
        self.nss = {}
        allowed = "{" + ", ".join(f"{g} = true" for g in ALLOWED_GLOBALS) + "}"
        # Hver fil kører i et miljø, der fejler ved skrivning til andre globaler end vores egne
        # (at overskrive en Blizzard-global giver taint i spillet).
        loader = self.lua.eval("""function(code, name, ns, addon)
            local allowed = %s
            local env = setmetatable({}, {
                __index = _G,
                __newindex = function(_, k, v)
                    if not allowed[k] then error("Wowsenger writes global " .. tostring(k), 2) end
                    _G[k] = v
                end,
            })
            local f = assert(loadstring(code, name))
            setfenv(f, env)
            f(addon, ns)
        end""" % allowed)
        plain = self.lua.eval("function(code, name) assert(loadstring(code, name))() end")
        for addon in addons:
            self.nss[addon] = self.load(addon, loader, plain)
        self.ns = self.nss[self.addon]
        for addon in addons:
            self.fire("ADDON_LOADED", addon)
        self.fire("PLAYER_LOGIN")
        self.fire("PLAYER_ENTERING_WORLD")

    def load(self, addon, loader, plain):
        ns = self.lua.table()
        self.mock.loadedAddons[addon] = True   # "loading" tæller som indlæst i spillet
        for rel in toc_files(addon + ".toc"):
            if rel.startswith("Libs"):
                if self.nss:
                    continue   # bibliotekerne findes kun én gang, som i spillet (LibStub)
                if rel.endswith("LibStub.lua"):
                    with open(os.path.join(ADDON, rel), encoding="utf-8") as f:
                        plain(f.read(), "@" + rel)
                    self.mock.registerLibStubs()
                elif "AceSerializer" in rel:
                    path = os.path.join(ADDON, "Libs", "AceSerializer-3.0", "AceSerializer-3.0.lua")
                    with open(path, encoding="utf-8") as f:
                        plain(f.read(), "@AceSerializer-3.0.lua")
                continue
            with open(os.path.join(ADDON, rel), encoding="utf-8") as f:
                loader(f.read(), "@" + rel, ns, addon)
        return ns

    # --- grundlæggende ---
    def fire(self, event, *args):
        self.mock.fire(event, *args)

    def call(self, obj, method, *args):
        o = self.ns[obj]
        return o[method](o, *args)

    def slash(self, text):
        self.lua.globals().SlashCmdList.WOWSENGER(text)

    def chat(self):
        return [strip(m) for m in values(self.mock.chat)]

    def sent(self):
        out = [dict(prefix=m.prefix, text=m.text, target=m.target) for m in values(self.mock.sent)]
        self.mock.sent = self.lua.table()
        return out

    def whispers_out(self):
        out = [dict(text=m.text, target=m.target, kind=m.kind) for m in values(self.mock.whispersOut)]
        self.mock.whispersOut = self.lua.table()
        return out

    def combat(self, on):
        self.mock.inCombat = on
        if not on:
            self.fire("PLAYER_REGEN_ENABLED")

    def secret(self, value):
        self.mock.secret[value] = True

    # --- data ---
    def db(self):
        return self.lua.globals()[self.addon + "DB"]

    def groups(self):
        out = {}
        for gid, g in items(self.db().groups):
            out[gid] = dict(name=g.name, members=sorted(k for k, _ in items(g.members)),
                            left=bool(g.left), ver=g.ver)
        return out

    def group_id(self, name):
        for gid, g in self.groups().items():
            if g["name"] == name:
                return gid
        return None

    def messages(self, gid):
        return [dict(a=m.a, n=m.n, x=m.x, late=bool(m.late)) for m in values(self.db().messages[gid])] \
            if self.db().messages[gid] is not None else []

    def texts(self, gid):
        return [m["x"] for m in self.messages(gid)]

    def whisper_log(self, who):
        lst = self.db().whispers[who]
        return [dict(out=bool(e.out), x=e.x, hidden=bool(e.hidden)) for e in values(lst)] if lst is not None else []

    def unread(self, conv):
        return self.db().unread[conv] or 0

    def create(self, name, members):
        t = self.lua.table_from(members)
        return self.call("Groups", "Create", name, t)

    def post(self, gid, text):
        return self.call("Groups", "Post", gid, text)

    def online(self, who):
        return bool(self.call("Comm", "IsOnline", who))

    # --- UI ---
    def open(self, conv=None):
        self.call("Window", "Open", conv)
        self.world.step(0.5)

    def lines(self):
        return [strip(l) for l in values(self.call("Window", "Lines"))]

    def list_items(self):
        out = []
        for it in values(self.call("Window", "Items")):
            if it.kind == "header":
                out.append("# " + it.text)
            elif it.kind == "new":
                out.append("+ New group")
            elif it.kind == "undo":
                out.append("undo")
            else:
                out.append(it.conv)
        return out

    def toast(self):
        if not self.call("Toast", "IsShown"):
            return None
        title, line = self.call("Toast", "Texts")
        return strip(title), strip(line)

    def menu(self, conv):
        return [it.text for it in values(self.call("Window", "MenuFor", conv))]

    def menu_click(self, conv, text):
        for it in values(self.call("Window", "MenuFor", conv)):
            if it.text == text:
                it.fn()
                return True
        return False

    def confirm(self):
        shown, text = self.lua.eval("function(ns) return ns.UI.ConfirmShown() end")(self.ns)
        return strip(text) if shown else None

    def confirm_yes(self):
        self.lua.eval("function() WowsengerConfirm.yes.scripts.OnClick(WowsengerConfirm.yes) end")()


class World:
    def __init__(self):
        self.now = 1000.0
        self.clients = {}       # full -> Client (online)
        self.saved = {}         # account -> WowsengerDB som Lua-kode
        self.loss = None        # fn(sender_full, target_full, payload_text) -> True = tabt
        self.secret_whispers = False
        self.line = 0
        self.log = []           # (fra, til, tekst) for hver leveret addon-besked
        self.bnet_ids = {}      # account -> Battle.net-konto-id
        self.channel_log = []   # (fra, "GUILD"/"PARTY"/"RAID", tekst)

    def bnet_friends(self, a, b):
        """Gør a og b til Battle.net-venner (begge veje)."""
        for me, other in ((a, b), (b, a)):
            info = me.lua.table_from({"battleTag": other.battletag, "bnetAccountID": other.bnet_id,
                                      "accountName": "|Kq%d|k" % other.bnet_id})
            me.mock.bnet[other.bnet_id] = info
            me.mock.bnetFriends[len(me.mock.bnetFriends) + 1] = info

    def login(self, name, realm="Spineshatter", cls="PRIEST", account=None, addons=("Wowsenger",)):
        full = f"{name}-{realm}"
        acct = account or full
        c = Client(self, name, realm, cls, db=self.saved.get((acct, addons[0])), account=acct, addons=addons)
        # Battle.net: én konto pr. account, med fast id og BattleTag i simulatoren.
        if acct not in self.bnet_ids:
            self.bnet_ids[acct] = 100 + len(self.bnet_ids)
        c.bnet_id = self.bnet_ids[acct]
        c.battletag = f"{acct.split('-')[0]}#{c.bnet_id}"
        self.clients[full] = c
        self.step(0.5)
        return c

    def logout(self, c):
        self.saved[(c.account, c.addon)] = c.lua.eval("function() return mock.dump(%sDB) end" % c.addon)()
        del self.clients[c.full]

    def sender_name(self, sender, recipient):
        return sender.name if sender.realm == recipient.realm else sender.full

    def resolve(self, sender, target):
        if target is None:
            return None
        return target if "-" in target else f"{target}-{sender.realm}"

    def deliver(self):
        for _ in range(50):
            moved = False
            for c in list(self.clients.values()):
                for m in c.sent():
                    moved = True
                    full = self.resolve(c, m["target"])
                    r = self.clients.get(full)
                    if r is None:
                        c.mock.system(NOT_FOUND % m["target"])
                    elif not (self.loss and self.loss(c.full, full, m["text"])):
                        self.log.append((c.full, full, m["text"]))
                        r.mock.receive(m["prefix"], m["text"], "WHISPER", self.sender_name(c, r))
                for w in c.whispers_out():
                    moved = True
                    if w["kind"] != "WHISPER":
                        # Guild/party/raid: alle online klienter (også afsenderen) får linjen.
                        self.line += 1
                        self.channel_log.append((c.full, w["kind"], w["text"]))
                        for r in list(self.clients.values()):
                            r.fire("CHAT_MSG_" + w["kind"], w["text"], self.sender_name(c, r), "", "", "", "", 0,
                                   0, "", 0, self.line, "Player-1-" + c.name)
                        continue
                    full = self.resolve(c, w["target"])
                    r = self.clients.get(full)
                    if r is None:
                        c.mock.system(NOT_FOUND % w["target"])
                        continue
                    self.line += 1
                    if self.secret_whispers:
                        r.secret(w["text"])
                        c.secret(w["text"])
                    guid = "Player-1-" + c.name
                    r.mock.guids[guid] = c.lua.globals().mock.player["class"]
                    r.fire("CHAT_MSG_WHISPER", w["text"], self.sender_name(c, r), "", "", "", "", 0, 0, "", 0,
                           self.line, guid)
                    c.fire("CHAT_MSG_WHISPER_INFORM", w["text"], self.sender_name(r, c), "", "", "", "", 0, 0, "",
                           0, self.line, "Player-1-" + r.name)
                for m in values(c.mock.bnOut):
                    moved = True
                    r = next((x for x in self.clients.values() if x.bnet_id == m.id), None)
                    if r is None:
                        continue
                    self.line += 1
                    if self.secret_whispers:
                        r.secret(m.text)
                        c.secret(m.text)
                    r.fire("CHAT_MSG_BN_WHISPER", m.text, "|Kq%d|k" % c.bnet_id, "", "", "", "", 0, 0, "", 0,
                           self.line, "", c.bnet_id)
                    c.fire("CHAT_MSG_BN_WHISPER_INFORM", m.text, "|Kq%d|k" % r.bnet_id, "", "", "", "", 0, 0, "",
                           0, self.line, "", r.bnet_id)
                c.mock.bnOut = c.lua.table()
            if not moved:
                return

    def step(self, seconds, dt=0.5):
        t = 0.0
        while t < seconds - 1e-9:
            d = min(dt, seconds - t)
            self.now += d
            for c in list(self.clients.values()):
                c.mock.advance(d)
            self.deliver()
            t += d


# ---------------------------------------------------------------------------
checks = 0
failures = []
current = None


def check(cond, msg, client=None):
    global checks
    checks += 1
    if not cond:
        failures.append(f"[{current}] {msg}")
        if VERBOSE and client is not None:
            print("    chat:", client.chat()[-8:])


SCENARIOS = []


def scenario(name):
    def deco(fn):
        SCENARIOS.append((name, fn))
        return fn
    return deco


def trio():
    w = World()
    a = w.login("Anna", cls="MAGE")
    b = w.login("Bob", cls="WARRIOR")
    c = w.login("Cleo", "Firemaw")
    w.step(6)
    return w, a, b, c


# ---------------------------------------------------------------------------
@scenario("1. gruppe oprettes, alle online får den og beskeder; ulæst og toast hos modtageren")
def _():
    w, a, b, c = trio()
    gid = a.create("Raid group", ["Bob-Spineshatter", "Cleo-Firemaw"])
    w.step(1)
    check(b.groups().get(gid, {}).get("name") == "Raid group", "Bob har gruppen", b)
    check(c.groups().get(gid, {}).get("members") == ["Anna-Spineshatter", "Bob-Spineshatter", "Cleo-Firemaw"],
          "Cleo (anden realm) har gruppen med alle tre", c)
    check(any("added to the group Raid group" in l for l in b.chat()), "Bob får besked om, at han er tilføjet", b)
    w.step(6)  # HELLO-runden ved login er færdig, alle kender hinanden som online
    a.post(gid, "Tuesday 20:00?")
    w.step(1)
    check(b.texts(gid) == ["Tuesday 20:00?"], "Bob har beskeden", b)
    check(c.texts(gid) == ["Tuesday 20:00?"], "Cleo har beskeden", c)
    check(b.unread("g:" + gid) == 1, "ulæst = 1 hos Bob")
    check(a.unread("g:" + gid) == 0, "egen besked er ikke ulæst")
    t = b.toast()
    check(t is not None and t[0] == "Raid group" and t[1] == "Anna: Tuesday 20:00?", f"toast hos Bob: {t}")
    check(a.toast() is None, "ingen toast for egen besked")
    b.open("g:" + gid)
    check(b.unread("g:" + gid) == 0, "åbnet samtale = ikke ulæst")
    check(any(l.endswith("Anna: Tuesday 20:00?") for l in b.lines()), f"vinduet viser beskeden: {b.lines()}")
    b.call("Window", "Type", "works for me")
    w.step(1)
    check(a.texts(gid) == ["Tuesday 20:00?", "works for me"], "Anna får Bobs svar skrevet i vinduet", a)
    check(any(l.endswith("You: works for me") for l in b.lines()), "egen linje står som You")


@scenario("2. offline-ven får beskederne ved login via et andet medlem (forfatteren er offline)")
def _():
    w, a, b, c = trio()
    gid = a.create("Raid group", ["Bob-Spineshatter", "Cleo-Firemaw"])
    w.step(6)
    w.logout(c)
    w.step(1)
    a.post(gid, "one")
    a.post(gid, "two")
    w.step(1)
    check(b.texts(gid) == ["one", "two"], "Bob har begge", b)
    w.logout(a)
    w.step(1)
    c = w.login("Cleo", "Firemaw")
    w.step(8)
    check(c.texts(gid) == ["one", "two"], f"Cleo fik dem fra Bob: {c.texts(gid)}", c)
    check(all(m["late"] for m in c.messages(gid)), "markeret som indhentet")
    check(not any("No player named" in l for l in c.chat()), "fejlbeskeden om Anna (offline) er skjult", c)
    check(c.unread("g:" + gid) == 2, "2 ulæste hos Cleo")
    c.open("g:" + gid)
    lines = c.lines()
    check("-- While you were offline --" in lines, f"skillelinje vises: {lines}")
    check(lines.index("-- While you were offline --") < [i for i, l in enumerate(lines) if l.endswith("one")][0],
          "skillelinjen står før de indhentede beskeder")


@scenario("3. tilføjet mens offline: får gruppen og historikken, når en anden kommer online")
def _():
    w = World()
    a = w.login("Anna")
    w.step(6)
    gid = a.create("Alts", ["Dora-Spineshatter"])
    a.post(gid, "hello Dora")
    w.step(2)
    check(not any("No player named" in l for l in a.chat()), "ingen fejlbesked om Dora i Annas chat", a)
    d = w.login("Dora")
    w.step(6)
    check(gid not in d.groups(), "Dora kender ikke gruppen endnu (ingen fælles gruppe at hilse på)")
    w.step(300)
    check(d.groups().get(gid, {}).get("name") == "Alts", "Annas faste runde finder Dora (mangler versionen)", d)
    check(d.texts(gid) == ["hello Dora"], "og historikken kommer med", d)
    # Når Dora har bekræftet, holder Anna op med at pinge hende, hvis hun går offline.
    w.logout(d)
    w.step(1200 + 300)
    a.sent()
    w.step(300)
    check(not any(m["target"].startswith("Dora") for m in a.sent()), "ingen pings til en offline ven, der har det hele")


@scenario("4. ven der kommer online (vennelisten/guild-beskeden) får HELLO med det samme")
def _():
    w = World()
    a = w.login("Anna")
    w.step(6)
    gid = a.create("Alts", ["Dora-Spineshatter"])
    w.step(2)
    d = w.login("Dora")
    a.mock.system("|Hplayer:Dora-Spineshatter|h[Dora]|h has come online.")
    w.step(8)
    check(gid in d.groups(), "Dora har gruppen få sekunder efter, hun kom online", d)


@scenario("5. ikke-medlemmer og forfalskede afsendere afvises; dubletter tælles én gang")
def _():
    w, a, b, c = trio()
    e = w.login("Evil")
    w.step(6)
    gid = a.create("Raid group", ["Bob-Spineshatter"])
    w.step(6)
    # Beskederne skrives som Lua-literaler og serialiseres med den rigtige AceSerializer.
    msg = e.lua.eval("function(s) return LibStub('AceSerializer-3.0'):Serialize(loadstring('return ' .. s)()) end")
    fake = msg('{ k = "M", g = %r, m = { a = "Evil-Spineshatter", n = 1, t = 5, x = "spam" } }' % gid)
    b.mock.receive("Wowsenger1", fake, "WHISPER", "Evil")
    check(b.texts(gid) == [], "besked fra ikke-medlem afvist")
    forged = msg('{ k = "M", g = %r, m = { a = "Anna-Spineshatter", n = 9, t = 5, x = "forged" } }' % gid)
    b.mock.receive("Wowsenger1", forged, "WHISPER", "Evil")
    check(b.texts(gid) == [], "ikke-medlem kan ikke sende i et medlems navn")
    group = msg('{ k = "G", d = { id = %r, name = "Hacked", m = { "Evil-Spineshatter", "Bob-Spineshatter" },'
                ' v = 9999999999, by = "Evil" } }' % gid)
    b.mock.receive("Wowsenger1", group, "WHISPER", "Evil")
    check(b.groups()[gid]["name"] == "Raid group", "ikke-medlem kan ikke ændre gruppen")
    forged2 = msg('{ k = "M", g = %r, m = { a = "Anna-Spineshatter", n = 7, t = 5, x = "fake anna" } }' % gid)
    a_name = "Bob"  # et medlem, der ikke er forfatteren, uden indhentnings-flag
    c_like = msg('{ k = "M", g = %r, m = { a = "Bob-Spineshatter", n = 7, t = 5, x = "fake bob" } }' % gid)
    a.mock.receive("Wowsenger1", c_like, "WHISPER", "Cleo-Firemaw")
    check("fake bob" not in a.texts(gid), "medlem uden for gruppen kan ikke skrive i Bobs navn")
    b.mock.receive("Wowsenger1", forged2, "WHISPER", a_name)
    a.post(gid, "real")
    w.step(1)
    raw = msg('{ k = "M", g = %r, m = { a = "Anna-Spineshatter", n = 1, t = 5, x = "real" } }' % gid)
    b.mock.receive("Wowsenger1", raw, "WHISPER", "Anna")
    check(b.texts(gid) == ["real"], f"samme besked to gange = én: {b.texts(gid)}")
    # Et medlem må ikke sende en "original" i et andet medlems navn (kun indhentning må relaye).
    gid2 = a.create("Three", ["Bob-Spineshatter", "Cleo-Firemaw"])
    w.step(2)
    as_anna = msg('{ k = "M", g = %r, m = { a = "Anna-Spineshatter", n = 5, t = 5, x = "not anna" } }' % gid2)
    c.mock.receive("Wowsenger1", as_anna, "WHISPER", "Bob-Spineshatter")
    check("not anna" not in c.texts(gid2), "medlem kan ikke skrive som et andet medlem uden indhentning")


@scenario("6. fjernet medlem: får besked, gruppen forsvinder, kan ikke skrive mere")
def _():
    w, a, b, c = trio()
    gid = a.create("Raid group", ["Bob-Spineshatter", "Cleo-Firemaw"])
    w.step(6)
    a.call("Groups", "Update", gid, "Raid group", a.lua.table_from(["Anna-Spineshatter", "Bob-Spineshatter"]))
    w.step(1)
    check(c.groups()[gid]["left"], "Cleo er ude", c)
    check(any("no longer in Raid group" in l for l in c.chat()), "Cleo får det at vide", c)
    check(b.groups()[gid]["members"] == ["Anna-Spineshatter", "Bob-Spineshatter"], "Bob ser den nye liste", b)
    c.open()
    check("g:" + gid not in c.list_items(), "gruppen står ikke i Cleos liste")
    check(c.post(gid, "still here?") is None, "Cleo kan ikke skrive i gruppen")
    a.post(gid, "secret plans")
    w.step(1)
    check("secret plans" not in c.texts(gid), "Cleo får ikke nye beskeder")


@scenario("7. forlad gruppe via menu + bekræft; de andre ser det")
def _():
    w, a, b, c = trio()
    gid = a.create("Raid group", ["Bob-Spineshatter", "Cleo-Firemaw"])
    w.step(6)
    b.open("g:" + gid)
    check(b.menu("g:" + gid) == ["Pin tab", "Edit group...", "Leave group"], f"menu: {b.menu('g:' + gid)}")
    b.menu_click("g:" + gid, "Leave group")
    check(b.confirm() is not None and "Leave Raid group?" in b.confirm(), f"bekræft-boks: {b.confirm()}")
    b.confirm_yes()
    w.step(1)
    check(b.groups()[gid]["left"], "Bob er ude")
    check(a.groups()[gid]["members"] == ["Anna-Spineshatter", "Cleo-Firemaw"], "Anna ser det", a)
    check(c.groups()[gid]["members"] == ["Anna-Spineshatter", "Cleo-Firemaw"], "Cleo ser det", c)


@scenario("8. i kamp: intet sendes, alt kommer bagefter i rækkefølge")
def _():
    w, a, b, c = trio()
    gid = a.create("Raid group", ["Bob-Spineshatter"])
    w.step(6)
    a.combat(True)
    a.post(gid, "first")
    a.post(gid, "second")
    w.step(2)
    check(b.texts(gid) == [], "intet i kamp")
    a.combat(False)
    w.step(1)
    check(b.texts(gid) == ["first", "second"], f"bagefter i rækkefølge: {b.texts(gid)}")
    w.step(6)  # den gamle toast er væk
    b.combat(True)
    a.post(gid, "third")
    w.step(1)
    check(b.toast() is None, "ingen toast i kamp")
    b.combat(False)
    w.step(0.5)
    check(b.toast() is not None and b.toast()[1] == "1 new message", f"samlet toast efter kampen: {b.toast()}")


@scenario("9. 1:1-whispers: gemmes begge veje, ulæst og toast; secret = grå markering")
def _():
    w, a, b, c = trio()
    a.call("Whispers", "Send", "Bob-Spineshatter", "got linen?")
    w.step(1)
    check(b.whisper_log("Anna-Spineshatter") == [dict(out=False, x="got linen?", hidden=False)], "Bob har den", b)
    check(a.whisper_log("Bob-Spineshatter") == [dict(out=True, x="got linen?", hidden=False)], "Anna har kopien", a)
    check(b.unread("w:Anna-Spineshatter") == 1, "ulæst hos Bob")
    check(b.toast() == ("Anna", "Anna: got linen?"), f"toast: {b.toast()}")
    b.open("w:Anna-Spineshatter")
    b.call("Window", "Type", "20 in the mail")
    w.step(1)
    check(a.whisper_log("Bob-Spineshatter")[-1] == dict(out=False, x="20 in the mail", hidden=False), "svar", a)
    w.secret_whispers = True
    a.call("Whispers", "Send", "Bob-Spineshatter", "boss pull now")
    w.step(1)
    last = b.whisper_log("Anna-Spineshatter")[-1]
    check(last["hidden"] and last["x"] is None, f"secret tekst gemmes ikke: {last}")
    check(any("hidden during an encounter" in l for l in b.lines()), "vinduet viser markeringen")


@scenario("10. fejlbesked skjules kun for vores egne addon-beskeder")
def _():
    w = World()
    a = w.login("Anna")
    w.step(6)
    a.mock.system(NOT_FOUND % "Zed")
    check(any("No player named 'Zed'" in l for l in a.chat()), "fremmed fejlbesked vises")
    gid = a.create("Alts", ["Dora-Spineshatter"])
    w.step(1)
    check(not any("Dora" in l and "No player" in l for l in a.chat()), "egen ping-fejl skjult")
    a.call("Whispers", "Send", "Dora-Spineshatter", "are you there?")
    w.step(1)
    check(any("No player named 'Dora-Spineshatter'" in l for l in a.chat()),
          "egen whisper til offline ven viser fejlen, selv lige efter et ping", a)


@scenario("11. tabt besked fyldes ud ved næste HELLO")
def _():
    w, a, b, c = trio()
    gid = a.create("Raid group", ["Bob-Spineshatter"])
    w.step(6)
    w.loss = lambda s, t, text: s.startswith("Anna") and "lost" in text
    a.post(gid, "lost")
    a.post(gid, "kept")
    w.step(1)
    check(b.texts(gid) == ["kept"], f"Bob mangler den tabte: {b.texts(gid)}")
    w.loss = None
    w.step(300)
    check(b.texts(gid) == ["lost", "kept"], f"hullet fyldt: {b.texts(gid)}")


@scenario("12. egen alt: samme konto, gruppen ses, at skrive tilføjer alten")
def _():
    w, a, b, c = trio()
    gid = a.create("Raid group", ["Bob-Spineshatter"])
    a.post(gid, "from main")
    w.step(6)
    w.logout(a)
    alt = w.login("Annalt", account="Anna-Spineshatter")
    w.step(6)
    check(gid in alt.groups(), "alten ser gruppen (kontoens data)")
    alt.open("g:" + gid)
    check(any(l.endswith("You: from main") for l in alt.lines()), f"mainens besked står som You: {alt.lines()}")
    alt.post(gid, "from alt")
    w.step(2)
    check("Annalt-Spineshatter" in b.groups()[gid]["members"], "Bob ser alten som medlem", b)
    check(b.texts(gid)[-1] == "from alt", "Bob har altens besked", b)


@scenario("13. samtidige ændringer ender ens hos alle")
def _():
    w, a, b, c = trio()
    gid = a.create("Raid group", ["Bob-Spineshatter", "Cleo-Firemaw"])
    w.step(6)
    a.call("Groups", "Update", gid, "Name A", None)
    b.call("Groups", "Update", gid, "Name B", None)
    w.step(2)
    w.step(300)
    names = {x.groups()[gid]["name"] for x in (a, b, c)}
    vers = {x.groups()[gid]["ver"] for x in (a, b, c)}
    check(len(names) == 1 and len(vers) == 1, f"samme navn/version: {names} {vers}")


@scenario("14. New group-dialog: kandidater, fejl, opret")
def _():
    w, a, b, c = trio()
    a.mock.friends = a.lua.table_from([a.lua.table_from({"name": "Bob", "connected": True}),
                                       a.lua.table_from({"name": "Zed-Firemaw", "connected": False})])
    a.call("Whispers", "Send", "Cleo-Firemaw", "hi")
    w.step(1)
    a.open()
    check(a.list_items() == ["w:Cleo-Firemaw"], f"liste: {a.list_items()}")
    a.call("NewGroup", "Open", None)
    keys = [cand.key for cand in values(a.call("NewGroup", "Candidates"))]
    check(set(keys) == {"Bob-Spineshatter", "Zed-Firemaw", "Cleo-Firemaw"}, f"kandidater: {keys}")
    f = a.call("NewGroup", "Frame")
    a.call("NewGroup", "Submit")
    check(strip(f.error.text) == "Enter a name for the group.", f"fejl uden navn: {f.error.text}")
    f.name.SetText(f.name, "Raid group")
    a.call("NewGroup", "Submit")
    check(strip(f.error.text) == "Pick at least one member.", "fejl uden medlemmer")
    f.add.SetText(f.add, "bad name 1")
    a.call("NewGroup", "AddByName")
    check("character name" in strip(f.error.text), "ugyldigt navn afvises")
    f.add.SetText(f.add, "Dora")
    a.call("NewGroup", "AddByName")
    keys = {cand.key: bool(cand.checked) for cand in values(a.call("NewGroup", "Candidates"))}
    check(keys.get("Dora-Spineshatter") is True, "tilføjet ved navn og krydset af")
    a.call("NewGroup", "Submit")
    w.step(1)
    gid = a.group_id("Raid group")
    check(gid is not None and a.groups()[gid]["members"] == ["Anna-Spineshatter", "Dora-Spineshatter"],
          f"gruppen oprettet: {a.groups()}")
    check(not a.call("NewGroup", "IsShown") and a.call("Window", "Selected") == "g:" + gid, "dialog lukket, gruppe valgt")
    a.call("NewGroup", "Open", gid)
    check(strip(f.title.text) == "Edit group" and strip(f.ok.text) == "Save", "redigering har sin egen titel")


@scenario("15. demo: intet sendes, kan fjernes")
def _():
    w = World()
    a = w.login("Anna")
    w.step(6)
    a.sent()
    a.slash("debug demo")
    w.step(1)
    check("demo:1" in a.groups(), "demo-gruppe findes")
    a.open("g:demo:1")
    a.call("Window", "Type", "test")
    w.step(1)
    check(a.sent() == [], "intet sendt fra demo")
    check(a.texts("demo:1")[-1] == "test", "kan skrive lokalt")
    check("-- While you were offline --" in a.lines(), "demo viser skillelinjen")
    a.slash("debug demo off")
    check("demo:1" not in a.groups(), "demo fjernet")


@scenario("16. historik begrænses til 500 pr. gruppe, også efter nummerering videre")
def _():
    w, a, b, c = trio()
    gid = a.create("Raid group", ["Bob-Spineshatter"])
    w.step(6)
    for i in range(520):
        a.post(gid, f"m{i}")
    w.step(60)
    check(len(a.messages(gid)) == 500, "500 hos Anna")
    check(len(b.messages(gid)) == 500 and b.texts(gid)[-1] == "m519", f"Bob: {len(b.messages(gid))}")
    a.post(gid, "after")
    w.step(1)
    check(a.messages(gid)[-1]["n"] == 521 and b.texts(gid)[-1] == "after", "nummereringen fortsætter")


@scenario("17. kun tilladte globaler, ingen Blizzard-popups; .toc dækker alle filer")
def _():
    w = World()
    a = w.login("Anna")  # loaderen fejler allerede, hvis en fil skriver en anden global
    a.slash("debug demo")
    a.open("g:demo:1")
    a.menu_click("g:demo:1", "Remove demo group")
    check(True, "loaded without writing foreign globals")
    listed = {os.path.normpath(f) for f in toc_files() if not f.startswith("Libs")}
    on_disk = set()
    for root, _, files in os.walk(ADDON):
        if "Libs" in root:
            continue
        for fn in files:
            if fn.endswith(".lua"):
                on_disk.add(os.path.normpath(os.path.relpath(os.path.join(root, fn), ADDON)))
    check(listed == on_disk, f"toc vs filer: {listed ^ on_disk}")


@scenario("23. toasten: øverst i midten over action bars, kan trækkes, pladsen huskes")
def _():
    w = World()
    a = w.login("Anna")
    w.step(6)
    a.slash("toast test")
    t = a.lua.globals().WowsengerToast
    check(a.toast() is not None, "prøve-toast vises")
    check(list(a.call("Toast", "Point"))[:3] == ["TOP", t.points[1][2], "TOP"] or
          (t.points[1][1] == "TOP" and t.points[1][3] == "TOP"), f"standardplads øverst i midten: {list(t.points[1].values())}")
    check(t.strata == "FULLSCREEN_DIALOG", f"over action bars: {t.strata}")
    t.scripts.OnDragStart(t)
    t.ClearAllPoints(t)
    t.SetPoint(t, "CENTER", a.lua.globals().UIParent, "CENTER", 200, 50)
    t.scripts.OnDragStop(t)
    t.scripts.OnClick(t, "LeftButton")      # spillets klik, når man slipper efter træk
    check(a.toast() is not None and not a.call("Window", "IsShown"), "træk åbner ikke vinduet og lukker ikke toasten")
    pos = a.db().settings.toastPos
    check(pos is not None and pos.point == "CENTER" and pos.x == 200, "pladsen gemmes")
    w.step(1)
    t.scripts.OnClick(t, "LeftButton")
    check(a.toast() is None and not a.call("Window", "IsShown"), "klik på prøve-toasten lukker den bare")
    w.logout(a)
    a = w.login("Anna")
    w.step(6)
    a.slash("toast test")
    t = a.lua.globals().WowsengerToast
    check(t.points[1][1] == "CENTER" and t.points[1][4] == 200, "pladsen huskes efter login")
    a.slash("toast reset")
    check(t.points[1][1] == "TOP" and a.db().settings.toastPos is None, "reset sætter den øverst igen")


@scenario("24. udgivelse: CHANGELOG passer til versionen, pakken indeholder kun addonen")
def _():
    toc = open(os.path.join(ADDON, "Wowsenger.toc"), encoding="utf-8").read()
    version = re.search(r"^## Version:\s*(\S+)", toc, re.M).group(1)
    first = open(os.path.join(ROOT, "CHANGELOG.md"), encoding="utf-8").readline().strip()
    check(first == f"# Wowsenger {version}", f"CHANGELOG starter med '# Wowsenger {version}': {first!r}")
    check(re.search(r"^## X-Curse-Project-ID:\s*\d+", toc, re.M) is not None, "CurseForge-projekt-id i .toc")
    pkg = open(os.path.join(ROOT, ".pkgmeta"), encoding="utf-8").read()
    for name in ("tools", "assets", "SPEC.md", "CLAUDE.md"):
        check(f"  - {name}" in pkg, f".pkgmeta udelader {name}")


@scenario("25. testudgaven WowsengerTest: egne data, og kun én kopi kører ad gangen")
def _():
    def toc(name):
        return open(os.path.join(ADDON, name), encoding="utf-8").read()

    def head(text, key):
        m = re.search(r"^## %s:.*$" % key, text, re.M)
        return m.group(0) if m else None

    def body(text):
        return [l for l in text.splitlines() if l.strip() and not l.startswith("#")]
    main, test = toc("Wowsenger.toc"), toc("WowsengerTest.toc")
    check(body(main) == body(test), "WowsengerTest.toc lister de samme filer som Wowsenger.toc")
    for key in ("Interface", "Version", "IconTexture"):
        check(head(main, key) == head(test, key), f"samme {key} i begge .toc ({head(test, key)})")
    check(head(test, "SavedVariables") == "## SavedVariables: WowsengerTestDB", "testudgaven gemmer i WowsengerTestDB")
    check("[TEST]" in (head(test, "Title") or ""), "testudgaven hedder [TEST] på AddOns-listen")
    check("  - Wowsenger/WowsengerTest.toc" in toc(os.path.join("..", ".pkgmeta")), "WowsengerTest.toc kommer ikke med i pakken")

    # Testudgaven alene: virker som den rigtige, men med sine egne data.
    w = World()
    a = w.login("Anna", addons=("WowsengerTest",))
    b = w.login("Bob")
    w.step(6)
    gid = a.create("Test", ["Bob-Spineshatter"])
    w.step(1)
    a.post(gid, "hej fra testudgaven")
    w.step(1)
    check(b.texts(gid) == ["hej fra testudgaven"], "testudgaven taler med den udgivne addon")
    g = a.lua.globals()
    check(g.WowsengerTestDB is not None and g.WowsengerDB is None, "testudgaven bruger WowsengerTestDB og rører ikke WowsengerDB")
    w.logout(a)
    a = w.login("Anna", addons=("WowsengerTest",))
    check(a.texts(gid) == ["hej fra testudgaven"], "testudgavens data huskes efter login")
    a2 = World().login("Anna")
    check(a2.groups() == {}, "den udgivne addon ser ikke testudgavens grupper")

    # Begge slået til: Wowsenger indlæses først og kører; WowsengerTest holder sig i ro og siger det.
    w = World()
    c = w.login("Cleo", addons=("Wowsenger", "WowsengerTest"))
    test_ns = c.nss["WowsengerTest"]
    check(test_ns.inactive is True and not c.ns.inactive, "kun den udgivne kopi kører")
    check(c.lua.globals().WowsengerTestDB is None, "den inaktive kopi laver ingen gemte data")
    check(any("Not running" in l and "Wowsenger is enabled too" in l for l in c.chat()), f"besked i chatten: {c.chat()}")
    c.slash("debug demo")
    check(c.call("Groups", "Get", "demo:1") is not None, "/wowsenger er den udgivne kopis")
    check(test_ns.DB is None, "den inaktive kopi læste aldrig data")


@scenario("18. ukendte events (Forever kaster fejl) stopper ikke addonen")
def _():
    w = World()
    orig = Client.__init__

    def init(self, *a, **k):
        orig(self, *a, **k)
    a = w.login("Anna")
    a.mock.unknownEvents = a.lua.table_from({"CHAT_MSG_WHISPER_INFORM": True})
    reg = a.lua.eval("function(ns) return ns.Compat.TryRegister(CreateFrame('Frame'), 'CHAT_MSG_WHISPER_INFORM') end")
    check(reg(a.ns) is False, "TryRegister svarer false i stedet for at fejle")


@scenario("19. minimap-tooltip viser ulæste; /wowsenger åbner og lukker")
def _():
    w, a, b, c = trio()
    gid = a.create("Raid group", ["Bob-Spineshatter"])
    w.step(6)
    a.post(gid, "ping")
    w.step(1)
    tip = b.lua.globals().GameTooltip
    tip.SetOwner(tip)
    b.ns.Minimap.Tooltip(tip)
    lines = [strip(l) for l in values(tip.lines)]
    check("Raid group | 1 new" in lines, f"tooltip: {lines}")
    b.slash("")
    check(b.call("Window", "IsShown"), "/wowsenger åbner")
    b.slash("")
    check(not b.call("Window", "IsShown"), "/wowsenger lukker")


@scenario("20. alt-indmelding: kun præcis 'afsenderen kommer med', aldrig en fjernet eller med falsk main")
def _():
    w, a, b, c = trio()
    gid = a.create("Raid group", ["Bob-Spineshatter", "Cleo-Firemaw"])
    w.step(6)
    a.call("Groups", "Update", gid, "Raid group", a.lua.table_from(["Anna-Spineshatter", "Bob-Spineshatter"]))
    w.step(1)
    ser = c.lua.eval("function(s) return LibStub('AceSerializer-3.0'):Serialize(loadstring('return ' .. s)()) end")
    ver = b.groups()[gid]["ver"] + 10
    rejoin = ser('{ k = "G", j = "Anna-Spineshatter", d = { id = %r, name = "Raid group", v = %d, by = "Cleo-Firemaw",'
                 ' m = { "Anna-Spineshatter", "Bob-Spineshatter", "Cleo-Firemaw" } } }' % (gid, ver))
    b.mock.receive("Wowsenger1", rejoin, "WHISPER", "Cleo-Firemaw")
    check("Cleo-Firemaw" not in b.groups()[gid]["members"], "fjernet medlem kan ikke melde sig ind som alt")
    e = w.login("Evil")
    grab = ser('{ k = "G", j = "Anna-Spineshatter", d = { id = %r, name = "Mine", v = %d, by = "Evil",'
               ' m = { "Evil-Spineshatter" } } }' % (gid, ver))
    b.mock.receive("Wowsenger1", grab, "WHISPER", "Evil")
    check(b.groups()[gid]["members"] == ["Anna-Spineshatter", "Bob-Spineshatter"], "alt kan ikke fjerne andre")
    fake_main = ser('{ k = "G", j = "Zed-Spineshatter", d = { id = %r, name = "Raid group", v = %d, by = "Evil",'
                    ' m = { "Anna-Spineshatter", "Bob-Spineshatter", "Evil-Spineshatter" } } }' % (gid, ver))
    b.mock.receive("Wowsenger1", fake_main, "WHISPER", "Evil")
    check("Evil-Spineshatter" not in b.groups()[gid]["members"], "main skal være medlem")


@scenario("21. sent medlem efter oprydning: indhentning i bidder, og den kører ikke i ring")
def _():
    w, a, b, c = trio()
    gid = a.create("Raid group", ["Bob-Spineshatter"])
    w.step(6)
    w.logout(b)
    for i in range(520):
        a.post(gid, f"m{i}")
    a.call("Groups", "Update", gid, "Raid group",
           a.lua.table_from(["Anna-Spineshatter", "Bob-Spineshatter", "Cleo-Firemaw"]))
    w.step(2)
    check(0 < len(c.messages(gid)) <= 100, f"første bid er højst 100: {len(c.messages(gid))}")
    w.step(300 * 5)
    check(len(c.messages(gid)) == 500 and c.texts(gid)[-1] == "m519", f"Cleo har alle 500: {len(c.messages(gid))}")
    w.log = []
    w.step(300 * 2)
    m_count = sum(1 for (_, _, text) in w.log if "^Sk^SM" in text)
    check(m_count == 0, f"når alle har alt, sendes ingen beskeder igen: {m_count}")
    b = w.login("Bob")
    w.step(300 * 6)
    check(len(b.messages(gid)) == 500, f"Bob kom tilbage og fik de 500: {len(b.messages(gid))}")


@scenario("22. Battle.net-whispers (blå): gemmes under BattleTag, svar fra vinduet, ikke i New group")
def _():
    w, a, b, c = trio()
    w.bnet_friends(a, b)
    a.call("Whispers", "Send", b.battletag, "hi from bnet")
    w.step(1)
    conv = "w:" + a.battletag
    check(b.whisper_log(a.battletag) == [dict(out=False, x="hi from bnet", hidden=False)], "Bob har den", b)
    check(a.whisper_log(b.battletag) == [dict(out=True, x="hi from bnet", hidden=False)], "Anna har kopien", a)
    check(b.unread(conv) == 1, "ulæst hos Bob")
    check(b.toast() == ("Anna", "Anna: hi from bnet"), f"toast: {b.toast()}")
    b.open(conv)
    check(b.call("Window", "Header")[1] == "Battle.net whisper", f"overskrift: {b.call('Window', 'Header')}")
    check(b.menu(conv) == ["Pin tab", "Delete conversation"], f"menu uden Invite: {b.menu(conv)}")
    b.call("Window", "Type", "hey back")
    w.step(1)
    check(a.whisper_log(b.battletag)[-1] == dict(out=False, x="hey back", hidden=False), "svar fra vinduet", a)
    check(any(l.endswith("You: hey back") for l in b.lines()), f"egen linje: {b.lines()}")
    b.call("NewGroup", "Open", None)
    keys = [cand.key for cand in values(b.call("NewGroup", "Candidates"))]
    check(not any("#" in k for k in keys), f"BattleTags er ikke gruppe-kandidater: {keys}")
    # Ukendt konto (ingen BattleTag at læse): ignoreres i stedet for at gemme en |K-streng.
    b.fire("CHAT_MSG_BN_WHISPER", "who?", "|Kq999|k", "", "", "", "", 0, 0, "", 0, 1, "", 999)
    check(not any("Kq" in k for k, _ in items(b.db().whispers)), "intet gemt under et beskyttet navn")
    # Ikke på vennelisten: kan ikke sendes, og spilleren får det at vide.
    c.call("Whispers", "Open", "Zed#1")
    c.open("w:Zed#1")
    c.call("Window", "Type", "hello?")
    check(any("could not find Zed#1" in l for l in c.chat()), f"besked i chatten: {c.chat()[-2:]}")
    w.secret_whispers = True
    a.call("Whispers", "Send", b.battletag, "boss now")
    w.step(1)
    last = b.whisper_log(a.battletag)[-1]
    check(last["hidden"] and last["x"] is None, f"secret tekst gemmes ikke: {last}")


@scenario("26. lettere at bruge: x sletter + Undo, fold sammen til titellinje, træk større, markør i feltet")
def _():
    w = World()
    a = w.login("Anna")
    me = "Anna-Spineshatter"
    line = [0]

    def whisper(who, text):
        line[0] += 1
        a.fire("CHAT_MSG_WHISPER", text, who, "", "", "", "", 0, 0, "", 0, line[0], "Player-1-" + who)
        w.step(0.2)

    for who in ("Bob", "Cleo", "Dan"):
        whisper(who, "hi from " + who)
    bob, cleo, dan = ("w:%s-Spineshatter" % n for n in ("Bob", "Cleo", "Dan"))

    def row_for(conv):
        rows, visible = a.call("Window", "Rows")
        for i in range(1, visible + 1):
            r = rows[i]
            if r is not None and r.item is not None and r.item.conv == conv:
                return r
        return None

    def undo_row():
        rows, visible = a.call("Window", "Rows")
        for i in range(1, visible + 1):
            r = rows[i]
            if r is not None and r.item is not None and r.item.kind == "undo":
                return r
        return None

    # Markør i skrivefeltet: når man klikker på en samtale i listen, og når toasten åbner en.
    a.open(bob)
    check(a.call("Window", "InputFocused"), "Open(samtale) sætter markøren i feltet")
    a.mock.focus = None
    r = row_for(cleo)
    r.Click(r, "LeftButton")
    check(a.call("Window", "Selected") == cleo, "klik vælger samtalen")
    check(a.call("Window", "InputFocused"), "klik på en samtale sætter markøren i feltet")

    # x kun på person-rækker, kun mens musen er over.
    r = row_for(dan)
    check(not r["del"].shown, "x skjult uden mus")
    r.Enter(r)
    check(r["del"].shown and not r.badge.shown, "x vises (og ulæst-tallet skjules) ved hover")
    r.Leave(r)
    check(not r["del"].shown and r.badge.shown, "x væk igen, når musen går")

    # Slet Dan med x'et (han har 1 ulæst): væk med det samme, ingen bekræftelse, Undo står i listen.
    check(a.unread(dan) == 1, "Dan har 1 ulæst")
    r = row_for(dan)
    r.Enter(r)
    d = r["del"]
    d.Click(d)
    check(a.db().whispers["Dan-Spineshatter"] is None, "Dans samtale slettet")
    check(a.confirm() is None, "ingen bekræftelse")
    check(dan not in a.list_items() and a.list_items()[-1] == "undo", f"liste: {a.list_items()}")
    check(a.unread(dan) == 0, "ulæst væk med samtalen")
    check("Deleted Dan." in strip(undo_row().label.text), f"undo-tekst: {strip(undo_row().label.text)}")
    # Slet Cleo (den valgte) via højreklik-menuen: også uden bekræftelse; Undo samler begge.
    a.menu_click(cleo, "Delete conversation")
    check(a.confirm() is None and a.call("Window", "Selected") is None, "menu-slet uden bekræftelse")
    check("Deleted 2 conversations." in strip(undo_row().label.text), f"undo-tekst: {strip(undo_row().label.text)}")
    # Dan skriver igen, mens Undo står der: Undo lægger det gamle foran det nye.
    whisper("Dan", "you there?")
    u = undo_row()
    u.Click(u, "LeftButton")
    check([e["x"] for e in a.whisper_log("Dan-Spineshatter")] == ["hi from Dan", "you there?"],
          f"Dan efter Undo: {a.whisper_log('Dan-Spineshatter')}")
    check(a.whisper_log("Cleo-Spineshatter") != [], "Cleo tilbage")
    check(a.unread(dan) == 2, f"ulæst tilbage og lagt sammen: {a.unread(dan)}")
    check(a.call("Window", "Selected") == cleo, "den valgte samtale er valgt igen")
    check("undo" not in a.list_items(), "Undo væk efter brug")
    # Uden Undo: væk efter 10 s, også efter /reload.
    a.call("Window", "Delete", bob)
    w.step(5)
    check("undo" in a.list_items(), "Undo står der stadig efter 5 s")
    w.step(6)
    check("undo" not in a.list_items(), "Undo væk efter 10 s")
    w.logout(a)
    a = w.login("Anna")
    check(a.db().whispers["Bob-Spineshatter"] is None, "slettet for altid efter reload")
    check(a.call("Window", "Delete", "g:nope") is False, "grupper slettes ikke med x")

    # Fold sammen: titellinjen med antal nye; beskeder giver ulæst + toast; minimap-klik folder ud.
    a.open(cleo)
    a.call("Window", "Fold")
    check(not a.call("Window", "IsShown") and a.call("Window", "IsFolded"), "foldet sammen")
    check(a.db().settings.folded is True, "huskes")
    whisper("Cleo", "ping")
    check(a.unread(cleo) == 1, "ulæst, mens den er foldet (samtalen ses ikke)")
    check(a.toast() is not None, "toast, mens den er foldet")
    total = sum(v for _, v in items(a.db().unread))
    check(total >= 2 and strip(a.call("Window", "BarText")) == "Wowsenger  (%d new)" % total,
          f"titellinje: {strip(a.call('Window', 'BarText'))}")
    bar = a.lua.globals().WowsengerBar
    bar.left, bar.top = 120, 700   # titellinjen er trukket hen et andet sted
    a.mock.ldb["Wowsenger"].OnClick()
    pt = list(a.call("Window", "Frame").GetPoint(a.call("Window", "Frame")))
    check(pt[0] == "TOPLEFT" and pt[3:] == [120, 700], f"folder ud, hvor titellinjen står: {pt}")
    check(a.call("Window", "IsShown") and not a.call("Window", "IsFolded"), "minimap-klik folder ud")
    check(a.unread(cleo) == 0 and a.db().settings.folded is None, "ud: læst og ikke længere foldet")
    a.call("Window", "Fold")
    w.logout(a)
    a = w.login("Anna")
    check(a.call("Window", "IsFolded") and not a.call("Window", "IsShown"), "foldet igen efter reload")
    a.lua.eval("function() WowsengerBar.close.scripts.OnClick(WowsengerBar.close) end")()
    check(not a.call("Window", "IsFolded") and not a.call("Window", "IsShown"), "X på titellinjen lukker")
    check(a.db().settings.folded is None, "lukket = ikke foldet næste gang")
    a.call("Window", "Fold")
    bar = a.lua.globals().WowsengerBar
    bar.scripts.OnClick(bar, "LeftButton")
    check(a.call("Window", "IsShown"), "klik på titellinjen folder ud")

    # Træk større: flere rækker i listen, størrelsen huskes og holdes inden for grænserne.
    for i in range(40):
        whisper("P%02d" % i, "hey")
    a.open()
    rows, visible = a.call("Window", "Rows")
    small = visible
    f = a.call("Window", "Frame")
    f.SetSize(f, 800, 640)
    a.lua.eval("function() WowsengerFrame.grip.scripts.OnMouseUp(WowsengerFrame.grip) end")()
    rows, visible = a.call("Window", "Rows")
    check(visible == (640 - 36) // 36 and visible > small, f"rækker {small} -> {visible}")
    shown = sum(1 for i in range(1, visible + 1) if rows[i].shown)
    check(shown == visible, f"alle {visible} rækker bruges: {shown}")
    s = a.db().settings.size
    check((s.w, s.h) == (800, 640), f"størrelse gemt: {s.w}x{s.h}")
    f.SetSize(f, 3000, 100)
    a.call("Window", "SaveSize")
    s = a.db().settings.size
    check((s.w, s.h) == (1400, 280), f"grænser: {s.w}x{s.h}")
    f.SetSize(f, 800, 640)
    a.call("Window", "SaveSize")
    w.logout(a)
    a = w.login("Anna")
    a.open()
    f = a.call("Window", "Frame")
    check((f.width, f.height) == (800, 640), f"størrelse efter reload: {f.width}x{f.height}")
    check(a.call("Window", "Rows")[1] == (640 - 36) // 36, "rækker passer til den gemte størrelse")


def tab_list(c):
    return values(c.call("Tabs", "List"))


def tab_button(c, conv):
    for i in range(1, 7):
        b = c.call("Tabs", "Button", i)
        if b is not None and b.shown and b.conv == conv:
            return b
    return None


def tab_menu_click(c, conv, text):
    for it in values(c.call("Tabs", "MenuFor", conv)):
        if it.text == text:
            it.fn()
            return True
    return False


@scenario("27. faner over chatten: fane pr. aktiv samtale, boble, udløb efter en time, fastgør, luk, for mange")
def _():
    w = World()
    a = w.login("Anna")
    b = w.login("Bob")
    w.step(6)
    bob, cleo = "w:Bob-Spineshatter", "w:Cleo-Spineshatter"
    line = [0]

    def whisper(who, text):
        line[0] += 1
        a.fire("CHAT_MSG_WHISPER", text, who, "", "", "", "", 0, 0, "", 0, line[0], "Player-1-" + who)
        w.step(0.2)

    check(a.call("Tabs", "IsShown") and tab_list(a) == [], f"linjen står der, uden faner: {tab_list(a)}")
    pt = list(a.call("Tabs", "Point"))
    over_chat = a.lua.eval("function(ns) local _, rel = ns.Tabs:Point() return rel == ChatFrame1 end")(a.ns)
    check(pt[0] == "BOTTOMLEFT" and over_chat and pt[2] == "TOPLEFT", f"står over chatvinduet: {pt[0]} {pt[2]}")
    whisper("Bob", "hi")
    whisper("Cleo", "yo")
    whisper("Bob", "there?")
    check(tab_list(a) == [bob, cleo], f"en fane pr. samtale, i den rækkefølge de kom: {tab_list(a)}")
    check(strip(tab_button(a, bob).label.text) == "Bob  2", f"ulæst på fanen: {strip(tab_button(a, bob).label.text)}")

    # Klik: boblen med kun den samtale, ulæst væk, markør i feltet. Vinduet er stadig lukket.
    t = tab_button(a, bob)
    t.Click(t, "LeftButton")
    check(a.call("Tabs", "Opened") == bob and a.unread(bob) == 0, "klik åbner boblen og læser")
    check(not a.call("Window", "IsShown"), "det store vindue åbnes ikke")
    check(a.call("Tabs", "InputFocused"), "markøren står i boblens skrivefelt")
    ls = [strip(l) for l in values(a.call("Tabs", "Lines"))]
    check(len(ls) == 3 and ls[1].endswith("Bob: hi") and ls[2].endswith("Bob: there?"), f"boblens linjer: {ls}")
    check(a.unread(cleo) == 1, "den anden samtale er stadig ulæst")
    # Ny besked i den åbne boble: ikke ulæst, ingen toast, linjen står der. Svar fra boblen når frem.
    before = a.toast()
    whisper("Bob", "raid?")
    check(a.unread(bob) == 0, "åben boble = ikke ulæst")
    check(a.toast() == before, f"ingen ny toast for den åbne boble: {a.toast()}")
    ls = [strip(l) for l in values(a.call("Tabs", "Lines"))]
    check(ls[-1].endswith("Bob: raid?"), f"ny linje i boblen: {ls[-1:]}")
    a.call("Tabs", "Type", "5 min")
    w.step(1)
    check([e["x"] for e in b.whisper_log("Anna-Spineshatter")] == ["5 min"], "svar fra boblen når frem til Bob", b)
    check(strip(values(a.call("Tabs", "Lines"))[-1]).endswith("You: 5 min"), "eget svar står i boblen")
    # Klik igen lukker; en toast åbner boblen (ikke vinduet).
    t.Click(t, "LeftButton")
    check(a.call("Tabs", "Opened") is None, "klik igen lukker boblen")
    whisper("Cleo", "hello?")
    check(a.toast() is not None, "toast for Cleo")
    a.lua.eval("function() WowsengerToast.scripts.OnClick(WowsengerToast, 'LeftButton') end")()
    check(a.call("Tabs", "Opened") == cleo and not a.call("Window", "IsShown"), "åbner i boblen")
    a.call("Tabs", "Close")

    # Efter en time uden nyt er fanerne væk af sig selv; samtalerne ligger stadig i historikken.
    w.step(3700, dt=30)
    check(tab_list(a) == [], f"faner væk efter en time: {tab_list(a)}")
    check(a.whisper_log("Bob-Spineshatter") != [], "samtalen er der stadig")
    # Gamle ulæste holder ikke en pille i live (de står i vinduet); en frisk besked giver den igen.
    whisper("Cleo", "ping")
    w.step(3700, dt=30)
    check(tab_list(a) == [] and a.unread(cleo) == 1, f"gammel ulæst = ingen pille: {tab_list(a)}")
    whisper("Cleo", "ping 2")
    check(tab_list(a) == [cleo], f"frisk besked = pille: {tab_list(a)}")
    # Fastgjort fane bliver, også uden nyt; rækkefølgen ændres ikke af nye beskeder.
    tab_menu_click(a, bob, "Pin tab")
    check(tab_list(a) == [cleo, bob], f"fastgjort: {tab_list(a)}")
    whisper("Bob", "again")
    check(tab_list(a) == [cleo, bob], "faner hopper ikke rundt ved nye beskeder")
    check([it.text for it in values(a.call("Tabs", "MenuFor", bob))] ==
          ["Unpin tab", "Close tab", "Open in window", "Delete conversation"], "menu på en fastgjort fane")
    # Luk fane: væk (og læst), til der kommer noget nyt. Huskes over /reload.
    tab_menu_click(a, cleo, "Close tab")
    check(tab_list(a) == [bob] and a.unread(cleo) == 0, f"lukket fane: {tab_list(a)}")
    w.logout(a)
    a = w.login("Anna")
    check(tab_list(a) == [bob], f"efter reload: fastgjort står der, lukket er stadig lukket: {tab_list(a)}")
    whisper("Cleo", "new")
    check(tab_list(a) == [bob, cleo], "ny besked bringer den lukkede fane tilbage")
    t = tab_button(a, cleo)
    t.Click(t, "MiddleButton")
    check(tab_list(a) == [bob], "midterklik lukker fanen")
    # Slet samtalen i den åbne boble: boblen lukker, fanen væk.
    a.call("Tabs", "Open", bob)
    tab_menu_click(a, bob, "Delete conversation")
    w.step(0.2)
    check(a.call("Tabs", "Opened") is None and tab_list(a) == [], "slettet samtale: boble og fane væk")

    # For mange: højst 4 piller, de nyeste; ingen "+N". Pillen er så bred som navnet.
    for i in range(8):
        whisper("P%02d" % i, "hey")
    check(tab_list(a) == ["w:P%02d-Spineshatter" % i for i in range(4, 8)], f"de 4 nyeste: {tab_list(a)}")
    whisper("Averyveryverylongname", "hey")
    wide, narrow = tab_button(a, "w:Averyveryverylongname-Spineshatter"), tab_button(a, "w:P07-Spineshatter")
    check(wide.width > narrow.width and "Averyveryverylongname" in strip(wide.label.text), f"bredde følger navnet: {wide.width} > {narrow.width}")
    # Den åbne samtale mister ikke sin pille, selv om der kommer nyere til.
    a.call("Tabs", "Open", "w:P05-Spineshatter")
    for i in range(3):
        whisper("Q%02d" % i, "hey")
    check("w:P05-Spineshatter" in tab_list(a) and len(tab_list(a)) == 4, f"åben samtale bliver: {tab_list(a)}")
    a.call("Tabs", "Close")
    # Slået fra: ingen linje, og toasten åbner det store vindue.
    a.slash("tabs")
    check(not a.call("Tabs", "IsShown") and a.db().settings.tabs is False, "/wowsenger tabs slår linjen fra")
    a.call("Tabs", "Open", "w:P00-Spineshatter")
    check(a.call("Window", "IsShown") and a.call("Window", "Selected") == "w:P00-Spineshatter",
          "uden faner åbnes vinduet i stedet")
    a.slash("tabs")
    check(a.call("Tabs", "IsShown"), "og til igen")


@scenario("28. guild- og gruppechat som samtaler: fane med ulæst, ingen toast, svar, ryddes når gruppen opløses")
def _():
    w = World()
    a = w.login("Anna")
    b = w.login("Bob")
    w.step(6)
    guild, party = "c:guild", "c:party"
    b.call("Channels", "Send", "guild", "anyone for hc?")
    w.step(1)
    check(w.channel_log[-1] == ("Bob-Spineshatter", "GUILD", "anyone for hc?"), f"sendt som GUILD: {w.channel_log}")
    check(a.unread(guild) == 1 and b.unread(guild) == 0, "ulæst hos de andre, ikke hos afsenderen")
    check(a.toast() is None, "ingen toast for guild-chat")
    check(tab_list(a) == [guild] and strip(tab_button(a, guild).label.text) == "Guild  1",
          f"guild-fane: {tab_list(a)}")
    check(a.call("Data", "TotalUnread") == 0, "guild tæller ikke med i minimap-tallet")
    a.call("Tabs", "Open", guild)
    ls = [strip(l) for l in values(a.call("Tabs", "Lines"))]
    check(ls[-1].endswith("Bob: anyone for hc?") and a.unread(guild) == 0, f"boble: {ls}")
    a.call("Tabs", "Type", "me")
    w.step(1)
    check(w.channel_log[-1] == ("Anna-Spineshatter", "GUILD", "me"), "svar fra boblen går i guild-chatten")
    ls = [strip(l) for l in values(a.call("Tabs", "Lines"))]
    check(ls[-1].endswith("You: me"), f"eget svar: {ls[-1:]}")
    a.call("Tabs", "Close")
    # Party, raid og secret tekst.
    for c in (a, b):
        c.mock.inGroup = True
    b.call("Channels", "Send", "party", "omw")
    w.step(1)
    check(w.channel_log[-1][1] == "PARTY" and a.unread(party) == 1, f"party: {w.channel_log[-1]}")
    b.mock.inRaid = True
    b.call("Channels", "Send", "party", "pull in 10")
    w.step(1)
    check(w.channel_log[-1][1] == "RAID" and a.unread(party) == 2, "i raid sendes som RAID, samme samtale")
    a.secret("boss talk")
    a.fire("CHAT_MSG_PARTY", "boss talk", "Bob", "", "", "", "", 0, 0, "", 0, 99, "Player-1-Bob")
    check(a.unread(party) == 2, "secret tekst gemmes ikke")
    a.open()
    check(a.list_items() == [party, guild], f"vinduets liste, nyeste øverst: {a.list_items()}")
    check(a.menu(guild) == ["Hide tab", "Clear messages"], f"menu: {a.menu(guild)}")
    a.call("Window", "Hide")
    # Skjul fanen: guild står kun i vinduet, til man viser den igen.
    tab_menu_click(a, guild, "Hide tab")
    b.call("Channels", "Send", "guild", "more")
    w.step(1)
    check(guild not in tab_list(a), f"skjult fane kommer ikke tilbage: {tab_list(a)}")
    a.menu_click(guild, "Show tab")
    check(guild in tab_list(a), "vist igen fra vinduet")
    # Gruppen opløses: party-samtalen ryddes.
    a.mock.inGroup = False
    a.fire("GROUP_ROSTER_UPDATE")
    w.step(0.2)
    check(a.db().channels.party is None and a.unread(party) == 0 and party not in tab_list(a), "party ryddet")
    # Næste login: gammel guild-ulæst nulstilles, linjerne er der stadig; højst 200 gemmes.
    for i in range(210):
        a.fire("CHAT_MSG_GUILD", "line %d" % i, "Bob", "", "", "", "", 0, 0, "", 0, 100 + i, "Player-1-Bob")
    check(len(values(a.db().channels.guild)) == 200, "højst 200 linjer")
    w.logout(a)
    a = w.login("Anna")
    check(a.unread(guild) == 0 and len(values(a.db().channels.guild)) == 200, "ulæst nulstillet ved login")


@scenario("29. fremmede ryddes væk efter et døgn; venner, guild, Battle.net, grupper og fastgjorte bliver")
def _():
    w = World()
    a = w.login("Anna")
    b = w.login("Bob")
    w.step(6)
    gid = a.create("Raid", ["Bob-Spineshatter", "Zed-Spineshatter"])   # Zed er offline og uden Wowsenger
    w.step(2)
    line = [0]

    def whisper(who, text="hi"):
        line[0] += 1
        a.fire("CHAT_MSG_WHISPER", text, who, "", "", "", "", 0, 0, "", 0, line[0], "Player-1-" + who)

    a.mock.friends = a.lua.table_from([a.lua.table_from({"name": "Fred", "connected": True})])
    a.mock.guild = a.lua.table_from(["Gina-Spineshatter"])
    a.mock.friendGuids["Player-1-Hugo"] = True
    for who in ("Bob", "Fred", "Gina", "Hugo", "Pia", "Stranger", "Seller", "Zed"):
        whisper(who)
    a.fire("CHAT_MSG_BN_WHISPER", "hi", "|Kq1|k", "", "", "", "", 0, 0, "", 0, 50, "", 777)
    a.mock.bnet[777] = a.lua.table_from({"battleTag": "Tag#777", "bnetAccountID": 777})
    a.fire("CHAT_MSG_BN_WHISPER", "hi", "|Kq1|k", "", "", "", "", 0, 0, "", 0, 51, "", 777)
    a.call("Tabs", "SetPinned", "w:Pia-Spineshatter", True)
    keys = lambda: sorted(k.split("-")[0] for k, _ in items(a.db().whispers))
    w.step(3600 * 23, dt=600)
    check(len(keys()) == 9, f"intet slettet før et døgn: {keys()}")
    # Guild-listen er ikke hentet endnu: så kan det ikke afgøres, og intet slettes.
    a.mock.guildPending = True
    w.step(3600 * 2, dt=600)
    check(len(keys()) == 9, f"uden guild-liste slettes intet: {keys()}")
    a.mock.guildPending = False
    whisper("Seller", "still there?")   # frisk aktivitet: bliver
    w.step(700, dt=100)
    check(keys() == ["Bob", "Fred", "Gina", "Hugo", "Pia", "Seller", "Tag#777", "Zed"],
          f"kun den fremmede er væk (ven, guild, ven-GUID, fastgjort, gruppe, Battle.net bliver): {keys()}")
    check(a.unread("w:Stranger-Spineshatter") == 0, "ulæst væk med samtalen")
    check(any("removed 1 old conversations" in l for l in values(a.db().trace)), "står i sporet")


@scenario("30. Forever uden realm: navne vises og sendes uden streg; linje om Battle.net-appen efter login")
def _():
    w = World()
    a = w.login("Anna", realm="")
    b = w.login("Bob", realm="")
    w.step(6)
    check(a.ns.me == "Anna-", f"nøglen er stadig 'Navn-': {a.ns.me}")
    a.fire("CHAT_MSG_WHISPER", "hi", "Bob", "", "", "", "", 0, 0, "", 0, 1, "Player-1-Bob")
    w.step(0.2)
    check(strip(tab_button(a, "w:Bob-").label.text) == "Bob  1", f"navn uden streg: {tab_button(a, 'w:Bob-').label.text}")
    a.call("Tabs", "Open", "w:Bob-")
    a.call("Tabs", "Type", "hello")
    out = [m for m in values(a.mock.whispersOut)]
    check(len(out) == 1 and out[0].target == "Bob", f"whisper sendes til 'Bob', ikke 'Bob-': {[m.target for m in out]}")
    gid = a.create("Duo", ["Bob-"])
    targets = {m.target for m in values(a.mock.sent)}
    check(targets == {"Bob"}, f"addon-beskeder sendes til 'Bob': {targets}")
    w.step(2)
    check(b.groups().get(gid, {}).get("name") == "Duo", "gruppen når frem uden realm", b)
    a.call("Tabs", "Close")

    # Battle.net: efter et rigtigt login vises en grå linje før den første nye besked.
    a.mock.bnet[777] = a.lua.table_from({"battleTag": "Tag#777", "bnetAccountID": 777})
    a.fire("CHAT_MSG_BN_WHISPER", "before", "|Kq1|k", "", "", "", "", 0, 0, "", 0, 50, "", 777)
    w.step(100)
    a.call("Tabs", "Open", "w:Tag#777")
    gap = "-- messages from the Battle.net app while you were away are not shown --"
    check(gap not in [strip(l) for l in values(a.call("Tabs", "Lines"))], "ingen linje i samme session")
    a.fire("PLAYER_ENTERING_WORLD", False, True)   # /reload: tæller ikke som login
    a.fire("CHAT_MSG_BN_WHISPER", "same session", "|Kq1|k", "", "", "", "", 0, 0, "", 0, 51, "", 777)
    w.step(100)
    check(gap not in [strip(l) for l in values(a.call("Tabs", "Lines"))], "ingen linje efter /reload")
    a.fire("PLAYER_ENTERING_WORLD", True, False)   # rigtigt login
    w.step(100)
    a.fire("CHAT_MSG_BN_WHISPER", "after", "|Kq1|k", "", "", "", "", 0, 0, "", 0, 52, "", 777)
    w.step(0.2)
    ls = [strip(l) for l in values(a.call("Tabs", "Lines"))]
    check(ls.count(gap) == 1 and ls.index(gap) == len(ls) - 2 and ls[-1].endswith("Tag: after"), f"linjen står før den nye besked: {ls}")
    a.fire("CHAT_MSG_BN_WHISPER", "after 2", "|Kq1|k", "", "", "", "", 0, 0, "", 0, 53, "", 777)
    w.step(0.2)
    ls = [strip(l) for l in values(a.call("Tabs", "Lines"))]
    check(ls.count(gap) == 1 and ls[-1].endswith("Tag: after 2"), f"kun én linje pr. login: {ls}")
    a.fire("CHAT_MSG_WHISPER", "x", "Bob", "", "", "", "", 0, 0, "", 0, 2, "Player-1-Bob")
    a.call("Tabs", "Open", "w:Bob-")
    check(gap not in [strip(l) for l in values(a.call("Tabs", "Lines"))], "aldrig i almindelige whispers")


@scenario("31. Messenger-stil: én liste med seneste linje, bobler, Clear all med bekræftelse")
def _():
    w, a, b, c = trio()
    gid = a.create("Raid group", ["Bob-Spineshatter"])
    w.step(6)
    line = [0]

    def whisper(who, text):
        line[0] += 1
        a.fire("CHAT_MSG_WHISPER", text, who, "", "", "", "", 0, 0, "", 0, line[0], "Player-1-" + who)
        w.step(1)

    whisper("Dan", "wts flasks")
    whisper("Eve", "hi |cff0070dd|Hitem:1|h[Sword]|h|r")
    b.post(gid, "tuesday?")
    w.step(1)
    a.fire("CHAT_MSG_GUILD", "anyone?", "Bob", "", "", "", "", 0, 0, "", 0, 90, "Player-1-Bob")
    w.step(1)
    dan, eve, grp = "w:Dan-Spineshatter", "w:Eve-Spineshatter", "g:" + gid
    a.open()
    check(a.list_items() == ["c:guild", grp, eve, dan], f"én liste, nyeste øverst: {a.list_items()}")

    def row_for(conv):
        rows, visible = a.call("Window", "Rows")
        for i in range(1, visible + 1):
            r = rows[i]
            if r is not None and r.shown and r.item is not None and r.item.conv == conv:
                return r
        return None

    r = row_for(eve)
    check(strip(r.label.text) == "Eve" and r.preview.text == "hi [Sword]", f"navn + seneste linje uden koder: {r.preview.text!r}")
    check(strip(r.badge.text) == "1" and (r.when.text or "") == "", "ulæst-tal i stedet for klokkeslæt")
    check(row_for(grp).preview.text == "Bob: tuesday?", f"gruppe: {row_for(grp).preview.text!r}")
    check(row_for("c:guild").preview.text == "Bob: anyone?", "guild har også seneste linje")
    r.Click(r, "LeftButton")
    a.call("Window", "Type", "hello")
    a.fire("CHAT_MSG_WHISPER_INFORM", "hello", "Eve", "", "", "", "", 0, 0, "", 0, 91, "Player-1-Eve")
    w.step(1)
    r = row_for(eve)
    check(r.preview.text == "You: hello" and strip(r.badge.text or "") == "" and (r.when.text or "") != "",
          f"eget svar: {r.preview.text!r}, klokkeslæt {r.when.text!r}")
    check(a.list_items()[0] == eve and r.sel.shown, "samtalen rykker øverst og er markeret")
    # Bobler: egne til højre (TOPRIGHT), andres til venstre; dagslinjen i midten uden boble.
    view = a.lua.eval("""function(ns)
        local out = {}
        for _, f in ipairs(mock.frames) do
            if f.text and f.text.text and f.time and f.shown and f.name then
                out[#out + 1] = (f.points[1] and f.points[1][1] or "?") .. "|" .. f.text.text .. "|" .. (f.name.text or "")
            end
        end
        return table.concat(out, "\\n")
    end""")(a.ns)
    rows = [strip(x) for x in view.split("\n")]
    check(any(x.startswith("TOPLEFT|hi ") for x in rows) and "TOPRIGHT|hello|" in rows, f"bobler: {rows}")
    a.call("Window", "Select", grp)
    view2 = a.lua.eval("""function(ns)
        for _, f in ipairs(mock.frames) do
            if f.text and f.text.text == "tuesday?" and f.name and f.shown then return f.name.text end
        end
    end""")(a.ns)
    check(strip(view2) == "Bob", f"i grupper står navnet over boblen: {view2!r}")
    check(any(l.endswith("Bob: tuesday?") for l in a.lines()), "linjerne som tekst findes stadig")

    # Clear all: én bekræftelse, alle whispers væk, grupper, guild og fastgjorte bliver. Intet Undo.
    a.call("Tabs", "SetPinned", dan, True)
    whisper("Fay", "unread one")
    fay = "w:Fay-Spineshatter"
    check(a.unread(fay) == 1, "Fay er ulæst")
    btn = a.lua.globals().WowsengerFrame.clear
    btn.Click(btn)
    check(a.confirm() is not None and a.confirm().startswith("Delete 2 whisper conversations?"), f"bekræftelse: {a.confirm()}")
    check(a.whisper_log("Eve-Spineshatter") != [], "intet slettet før bekræftelsen")
    a.confirm_yes()
    w.step(0.5)
    check(a.list_items() == ["c:guild", grp, dan], f"efter Clear all: {a.list_items()}")
    check(a.unread(fay) == 0 and not a.call("Window", "CanUndo"), "ulæst væk, intet Undo")
    a.call("Tabs", "SetPinned", dan, False)
    a.call("Window", "ClearAll")
    a.confirm_yes()
    a.call("Window", "ClearAll")
    check(any("no whisper conversations to delete" in l for l in a.chat()), "tom: besked i stedet for boks", a)
    # "+" åbner New group.
    plus = a.lua.globals().WowsengerFrame.new
    plus.Click(plus)
    check(a.lua.globals().WowsengerNewGroup is not None and a.lua.globals().WowsengerNewGroup.shown, "+ åbner New group")


# ---------------------------------------------------------------------------
def main():
    global current
    wanted = [a for a in sys.argv[1:] if a.isdigit()]
    for name, fn in SCENARIOS:
        num = name.split(".")[0]
        if wanted and num not in wanted:
            continue
        current = name
        before = len(failures)
        try:
            fn()
        except Exception as e:  # noqa: BLE001
            failures.append(f"[{name}] crashed: {e!r}")
        status = "ok" if len(failures) == before else "FAIL"
        print(f"{status:4} {name}")
    print(f"\n{checks} checks, {len(failures)} failures")
    for f in failures:
        print("  " + f)
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()

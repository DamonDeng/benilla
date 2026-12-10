-- AgentCamObs: the observe panel (/ac obs). What the viewed agent is doing: its state and target,
-- its party or raid, the spells it casts, its cooldowns, buffs and debuffs.
--
-- Two sources, best first:
--   1. The server's WOWOBS addon messages (CHAT_MSG_ADDON, prefix "WOWOBS"; see OBS_PROTOCOL.md):
--      exact numbers, cooldowns, auras with time left, the whole group.
--   2. The 1.12 combat log, when no server data has come for an agent: casts and auras the client
--      can see nearby, without cooldowns or time left; the group is the ticked agent list, with
--      the status AgentCam's own scan reads.
-- Lua 5.0 (1.12): no '#', varargs as arg, this/event/arg1 globals.

local PREFIX = "WOWOBS"
local SERVER_FRESH = 5 -- seconds a server record keeps an agent on source 1
local MAX_CASTS = 8
local MAX_CDS = 10
local MAX_AURAS = 16
local MAX_ATTACKERS = 5
local QUESTION = "Interface\\Icons\\INV_Misc_QuestionMark"

local obs = {} -- [lower name] = record, see Get
local pinned -- lower name pinned with /ac obs <name>, or nil to follow the viewed agent
local panel
local odb -- AgentCamDB.obs
local escapeClose -- true while the Escape key's ToggleGameMenu runs (#151), see HookEscape

local function Lower(s) return s and string.lower(s) end

local function Get(name)
	local key = Lower(name)
	local o = obs[key]
	if not o then
		o = { name = name, casts = {}, cds = {}, buffs = {}, debuffs = {}, seen = -100, server = -100,
			known = {}, names = {} }
		obs[key] = o
	end
	return o
end

local function Split(s, sep)
	local t, start = {}, 1
	while true do
		local i = string.find(s, sep, start, true)
		if not i then
			table.insert(t, string.sub(s, start))
			return t
		end
		table.insert(t, string.sub(s, start, i - 1))
		start = i + 1
	end
end

local function Num(s) return tonumber(s or "") or 0 end

-- An icon name ("Spell_Holy_Heal") or a full path, else the spell's icon learned earlier.
-- The server (ObsMgr) writes names with ';' ',' ':' '|' as spaces, and an aura's name cut to 24
-- bytes: "Power Word: Fortitude" arrives as "Power Word  Fortitude". Index each table under that
-- form too, once, and look a name up there when the exact name misses.
local cleanIndex = {} -- [table] = { [cleaned name] = value, [cleaned name cut to 24] = value }
local function Cleaned(name)
	return (string.gsub(name, "[;,:|]", " "))
end
local function ServerName(name, tbl)
	local idx = cleanIndex[tbl]
	if not idx then
		idx = {}
		for k, v in pairs(tbl) do
			local c = Cleaned(k)
			if idx[c] == nil then idx[c] = v end
			local cut = string.sub(c, 1, 24)
			if idx[cut] == nil then idx[cut] = v end
		end
		cleanIndex[tbl] = idx
	end
	return idx[name]
end

local function Icon(icon, spell)
	if icon and icon ~= "" then
		if not string.find(icon, "\\", 1, true) then icon = "Interface\\Icons\\" .. icon end
		if spell and spell ~= "" and odb then odb.icons[spell] = icon end
		return icon
	end
	if spell and odb and odb.icons[spell] then return odb.icons[spell] end
	-- the server leaves icon empty and the combat log names spells only: the table generated from
	-- Spell.dbc (AgentCamSpellIcons.lua), by the exact name or the server's cleaned one
	local file = spell and AgentCam_SpellIcons and (AgentCam_SpellIcons[spell] or ServerName(spell, AgentCam_SpellIcons))
	if file then return "Interface\\Icons\\" .. file end
	return QUESTION
end

-- Recent casts are a queue, newest first. A spell already in it moves to the front instead of
-- taking a second cell (its count in the corner): a spammed Polymorph does not fill the row.
-- Entries leave CAST_KEEP seconds after their last cast (Refresh), so an agent that stops
-- casting ends with an empty row.
local CAST_KEEP = 30
local function AddCast(o, c)
	for i = table.getn(o.casts), 1, -1 do
		local old = o.casts[i]
		if old.spell == c.spell and old.state ~= "casting" then
			c.n = (old.n or 1) + 1
			c.target = c.target or old.target
			table.remove(o.casts, i)
		end
	end
	table.insert(o.casts, 1, c)
	while table.getn(o.casts) > MAX_CASTS do table.remove(o.casts) end
end

-- The spells seen from an agent, in the order first seen: the skill bar's list until the server's
-- K record names the whole spellbook (AgentCamBar.lua). `names` maps an id to its name for K
-- entries that come without one.
local function Learn(o, id, spell, icon)
	if id and id > 0 and spell and spell ~= "" then o.names[id] = spell end
	if not spell or spell == "" then return end
	for _, e in ipairs(o.known) do
		if e.spell == spell then
			if id and id > 0 then e.id = id end
			if icon and icon ~= QUESTION then e.icon = icon end
			return
		end
	end
	table.insert(o.known, { id = id and id > 0 and id or nil, spell = spell, icon = icon })
end

-- Spell.dbc's row for an id (AgentCamSpellIcons.lua): { name, icon, global cooldown ms, own
-- cooldown ms }, or nil.
local function SpellRow(id)
	return id and id > 0 and AgentCam_SpellById and AgentCam_SpellById[id] or nil
end

-- The global cooldown a cast starts, as the caster's own bar shows it: 1.12 starts it with the
-- cast, not when the spell goes off. The server sends no D for it (OBS_PROTOCOL.md).
local function StartGcd(o, id)
	local row = SpellRow(id)
	if not row or row[3] <= 0 then return end
	o.gcd = { id = id, start = GetTime(), dur = row[3] / 1000 }
end

-- The spell's own cooldown from Spell.dbc when it goes off, until the server's D says better:
-- an estimate (talents and gear can shorten it), replaced by the next D for the id.
local function EstimateCd(o, id, spell, icon)
	local row = SpellRow(id)
	if not row or row[4] <= 0 then return end
	local cd = o.cds[id]
	if cd and cd.start + cd.dur > GetTime() then return end
	o.cds[id] = { spell = spell or row[1], icon = icon, start = GetTime(), dur = row[4] / 1000, est = true }
end

-- A cast that was in progress has finished: fold older entries of its spell into it.
local function Finish(o, c)
	for i = table.getn(o.casts), 1, -1 do
		local old = o.casts[i]
		if old ~= c and old.spell == c.spell and old.state ~= "casting" then
			c.n = (c.n or 1) + (old.n or 1)
			table.remove(o.casts, i)
		end
	end
end


------------------------------------------------------------------------------- server records

local groupParts = {} -- [lower name] = { members so far } while a multi-part G record arrives

local HANDLERS = {}

-- U;name;CLASS;level;hp;hpMax;power;powerMax;powerType;zone;flags;target[;combo;xp;xpMax]
HANDLERS.U = function(f)
	local o = Get(f[2])
	o.class = f[3] ~= "" and string.upper(f[3]) or o.class
	o.level = Num(f[4])
	o.hp, o.hpMax, o.mp, o.mpMax, o.ptype = Num(f[5]), Num(f[6]), Num(f[7]), Num(f[8]), Num(f[9])
	-- the server keeps rage in tenths (0..1000); the client's own bars show 0..100
	if o.ptype == 1 then o.mp, o.mpMax = math.floor(o.mp / 10), math.floor(o.mpMax / 10) end
	o.zone = f[10]
	local flags = f[11] or ""
	o.dead = string.find(flags, "d", 1, true) ~= nil
	o.ghost = string.find(flags, "g", 1, true) ~= nil
	o.combat = string.find(flags, "c", 1, true) ~= nil
	o.offline = string.find(flags, "o", 1, true) ~= nil
	o.target = f[12] ~= "" and f[12] or nil
	-- optional tail, absent from older servers
	o.combo = f[13] and f[13] ~= "" and Num(f[13]) or nil
	o.xp = f[14] and f[14] ~= "" and Num(f[14]) or nil
	o.xpMax = f[15] and f[15] ~= "" and Num(f[15]) or nil
	if AgentCam_Feed then
		AgentCam_Feed(o.name, { class = o.class, hp = o.hp, hpMax = o.hpMax, mp = o.mp, mpMax = o.mpMax,
			ptype = o.ptype, dead = o.dead or o.ghost, offline = o.offline, xp = o.xp, xpMax = o.xpMax })
	end
end

-- G;name;P|R|-;leader;part/total;member,member,...
HANDLERS.G = function(f)
	local o = Get(f[2])
	local key = Lower(f[2])
	local _, _, part, total = string.find(f[5] or "", "^(%d+)/(%d+)$")
	part, total = tonumber(part) or 1, tonumber(total) or 1
	if part == 1 then groupParts[key] = {} end
	local acc = groupParts[key] or {}
	groupParts[key] = acc
	if f[6] and f[6] ~= "" then
		for _, m in ipairs(Split(f[6], ",")) do table.insert(acc, m) end
	end
	if part >= total then
		o.group = { kind = f[3], leader = f[4] ~= "" and f[4] or nil, members = acc }
		if AgentCam_Roster then AgentCam_Roster(o.name, acc) end
		groupParts[key] = nil
	end
end

-- C;name;spellId;spell;icon;target;castMs  (castMs 0: instant, already done)
HANDLERS.C = function(f)
	local o = Get(f[2])
	local ms = Num(f[7])
	local c = { id = Num(f[3]), spell = f[4], icon = Icon(f[5], f[4]), target = f[6] ~= "" and f[6] or nil, t = GetTime() }
	Learn(o, c.id, c.spell, c.icon)
	StartGcd(o, c.id)
	o.lastStart = { id = c.id, t = GetTime() }
	if ms <= 0 then EstimateCd(o, c.id, c.spell, c.icon) end
	if ms > 0 then
		c.state, c.ends = "casting", GetTime() + ms / 1000
		o.casting = c
	else
		c.state = "done"
	end
	AddCast(o, c)
end

-- S;name;spellId;spell;icon;target
HANDLERS.S = function(f)
	local o = Get(f[2])
	local id = Num(f[3])
	Learn(o, id, f[4], Icon(f[5], f[4]))
	-- an S with no C before it (an instant the server sent once) starts the global cooldown here
	local st = o.lastStart
	if not (st and st.id == id and GetTime() - st.t < 15) then StartGcd(o, id) end
	o.lastStart = nil
	EstimateCd(o, id, f[4], Icon(f[5], f[4]))
	if o.casting and o.casting.id == id then
		o.casting.state, o.casting.t = "done", GetTime()
		Finish(o, o.casting)
		o.casting = nil
		return
	end
	AddCast(o, { id = id, spell = f[4], icon = Icon(f[5], f[4]), target = f[6] ~= "" and f[6] or nil, t = GetTime(), state = "done" })
end

-- F;name;spellId;reason
HANDLERS.F = function(f)
	local o = Get(f[2])
	local id = Num(f[3])
	for _, c in ipairs(o.casts) do
		if c.id == id and c.state == "casting" then
			c.state, c.reason, c.ft = "failed", f[4], GetTime()
			break
		end
	end
	if o.casting and o.casting.id == id then o.casting = nil end
end

-- P;name;spellId;remainMs;totalMs  the running cast bar moved: a cast pushed back, or a channel
-- cut short (1.12 SMSG_SPELL_DELAYED / MSG_CHANNEL_UPDATE). Absolute values, so a lost record
-- costs nothing; totalMs 0 keeps the start and grows the bar.
HANDLERS.P = function(f)
	local o = Get(f[2])
	local c = o.casting
	if not c or c.id ~= Num(f[3]) or f[4] == nil or f[4] == "" then return end
	local now = GetTime()
	c.ends = now + Num(f[4]) / 1000
	local total = Num(f[5]) / 1000
	if total > 0 then c.t = c.ends - total end
	if c.t > now then c.t = now end
end

-- D;name;spellId;spell;icon;remainMs;durationMs  (remainMs 0: ready again)
HANDLERS.D = function(f)
	local o = Get(f[2])
	local id = Num(f[3])
	local remain, dur = Num(f[6]) / 1000, Num(f[7]) / 1000
	if remain <= 0 then
		o.cds[id] = nil
		return
	end
	if dur < remain then dur = remain end
	o.cds[id] = { spell = f[4], icon = Icon(f[5], f[4]), start = GetTime() + remain - dur, dur = dur }
	Learn(o, id, f[4], o.cds[id].icon)
end

-- K;name;part/total;spellId:icon:rank[:name],...  the agent's active combat spells, highest rank,
-- in spellbook order (OBS_SERVER_WATCH.md, W7); parts as G. `K;name;1/1;` empties it.
local bookParts = {} -- [lower name] = { entries so far }
HANDLERS.K = function(f)
	local o = Get(f[2])
	local key = Lower(f[2])
	local _, _, part, total = string.find(f[3] or "", "^(%d+)/(%d+)$")
	part, total = tonumber(part) or 1, tonumber(total) or 1
	if part == 1 then bookParts[key] = {} end
	local acc = bookParts[key] or {}
	bookParts[key] = acc
	if f[4] and f[4] ~= "" then
		for _, item in ipairs(Split(f[4], ",")) do
			local p = Split(item, ":")
			local id = Num(p[1])
			if id > 0 then
				local nm = p[4] ~= nil and p[4] ~= "" and p[4] or nil
				local icon = p[2] ~= "" and p[2] or nil
				-- the server may send neither: Spell.dbc's, from AgentCamSpellIcons.lua
				local row = AgentCam_SpellById and AgentCam_SpellById[id]
				if row then nm, icon = nm or row[1], icon or row[2] end
				if nm then o.names[id] = nm end
				table.insert(acc, { id = id, icon = icon, rank = Num(p[3]) > 0 and Num(p[3]) or nil, spell = nm })
			end
		end
	end
	if part >= total then
		o.book = acc
		bookParts[key] = nil
	end
end

-- A;name;B|D;[part/total;]spellId:icon:remainMs:stacks,...  (the whole list of that kind;
-- remainMs 0: no end). One message holds about five auras, so a longer list comes in parts
-- 1/n .. n/n, shown when the last arrives; without the part field the record is the whole list.
local auraParts = {} -- [key] = { auras so far }
-- The list of an A / TA record, or nil while parts of it are still to come. `key` tells the
-- multi-part lists of different records apart.
local function AuraList(f, key)
	local items = f[4]
	local _, _, part, total = string.find(f[4] or "", "^(%d+)/(%d+)$")
	part, total = tonumber(part), tonumber(total)
	local list
	if part then
		items = f[5]
		if part == 1 then auraParts[key] = {} end
		list = auraParts[key] or {}
		auraParts[key] = list
	else
		list = {}
	end
	if items and items ~= "" then
		for _, item in ipairs(Split(items, ",")) do
			local p = Split(item, ":")
			local remain = Num(p[3]) / 1000
			-- optional 5th part: the aura's name, for the tooltip and the icon table when icon is empty
			local nm = p[5] ~= "" and p[5] or nil
			table.insert(list, { id = Num(p[1]), spell = nm, icon = Icon(p[2], nm), ends = remain > 0 and GetTime() + remain or nil, stacks = Num(p[4]) })
		end
	end
	if part and part < total then return nil end -- wait for the rest
	auraParts[key] = nil
	return list
end

HANDLERS.A = function(f)
	local o = Get(f[2])
	local list = AuraList(f, "A" .. Lower(f[2]) .. (f[3] or ""))
	if not list then return end
	if f[3] == "D" then o.debuffs = list else o.buffs = list end
	o.auraByLog = nil
end

-- T;agent;name;level;rank;type;reaction;hp;hpMax;power;powerMax;powerType;flags;itsTarget
-- The agent's current target (see OBS_SERVER_TARGET.md); an empty name: no target.
HANDLERS.T = function(f)
	local o = Get(f[2])
	if not f[3] or f[3] == "" then
		o.tgt = { none = true, t = GetTime() }
		return
	end
	local old = o.tgt
	local tg = {
		name = f[3], level = Num(f[4]), rank = f[5] or "", ctype = f[6] or "", reaction = Num(f[7]),
		hp = Num(f[8]), hpMax = Num(f[9]), mp = Num(f[10]), mpMax = Num(f[11]), ptype = Num(f[12]),
		flags = f[13] or "", of = (f[14] and f[14] ~= "") and f[14] or nil, t = GetTime(),
	}
	if tg.ptype == 1 then tg.mp, tg.mpMax = math.floor(tg.mp / 10), math.floor(tg.mpMax / 10) end
	-- the target's auras survive a T for the same target; a new target starts without them
	if old and old.name == tg.name then tg.buffs, tg.debuffs = old.buffs, old.debuffs end
	o.tgt = tg
end

-- TA;agent;B|D;[i/n;]id:icon:remainMs:stacks[:name],...  the agent's target's auras
HANDLERS.TA = function(f)
	local o = Get(f[2])
	local list = AuraList(f, "TA" .. Lower(f[2]) .. (f[3] or ""))
	if not list or not o.tgt or o.tgt.none then return end
	if f[3] == "D" then o.tgt.debuffs = list else o.tgt.buffs = list end
end

-- X;agent;i/n;name:level:hp:hpMax:flags,...  the units attacking the agent (flags: t its target,
-- p a player, e elite); "X;agent;1/1;" when none.
local attackParts = {}
HANDLERS.X = function(f)
	local o = Get(f[2])
	local key = Lower(f[2])
	local _, _, part, total = string.find(f[3] or "", "^(%d+)/(%d+)$")
	part, total = tonumber(part) or 1, tonumber(total) or 1
	if part == 1 then attackParts[key] = {} end
	local acc = attackParts[key] or {}
	attackParts[key] = acc
	if f[4] and f[4] ~= "" then
		for _, item in ipairs(Split(f[4], ",")) do
			local p = Split(item, ":")
			if p[1] and p[1] ~= "" then
				table.insert(acc, { name = p[1], level = Num(p[2]), hp = Num(p[3]), hpMax = Num(p[4]),
					flags = p[5] or "", src = "server", t = GetTime() })
			end
		end
	end
	if part < total then return end
	attackParts[key] = nil
	o.attackers, o.attackersAt = acc, GetTime()
end

-- M;name;mapId;x;y;z;facing;zoneId;zx;zy: where the agent stands, in world yards and as 0-1
-- fractions on its zone's world map (empty in an instance). AgentCamMap draws from it.
HANDLERS.M = function(f)
	local o = Get(f[2])
	o.pos = {
		map = Num(f[3]), x = Num(f[4]), y = Num(f[5]), z = Num(f[6]), facing = Num(f[7]),
		zoneId = Num(f[8]),
		zx = f[9] ~= "" and tonumber(f[9]) or nil, zy = f[10] ~= "" and tonumber(f[10]) or nil,
		t = GetTime(),
	}
end

local function OnRecord(text)
	local f = Split(text, ";")
	local h = HANDLERS[f[1]]
	if not h or not f[2] or f[2] == "" then return end
	h(f)
	local o = Get(f[2])
	o.seen, o.server = GetTime(), GetTime()
	o.kinds = o.kinds or {}
	o.kinds[f[1]] = (o.kinds[f[1]] or 0) + 1 -- for debug: which record kinds the server sends
end

------------------------------------------------------------------------------- combat log fallback

-- A GlobalStrings format ("%s casts %s on %s.") as a Lua pattern with captures.
local function Pattern(fmt)
	if not fmt then return nil end
	local p = string.gsub(fmt, "([%(%)%.%[%]%*%+%-%?%^%$])", "%%%1")
	p = string.gsub(p, "%%%d%$s", "(.+)") -- positional forms of other locales
	p = string.gsub(p, "%%%d%$d", "(%%d+)")
	p = string.gsub(p, "%%s", "(.+)")
	p = string.gsub(p, "%%d", "(%%d+)")
	return "^" .. p .. "$"
end

-- { GlobalStrings key, what, the capture order of unit, spell, target }
local LOG_LINES = {
	{ "SPELLCASTOTHERSTART", "start", 1, 2 },
	{ "SPELLPERFORMOTHERSTART", "start", 1, 2 },
	{ "SPELLCASTGOOTHERTARGETTED", "done", 1, 2, 3 },
	{ "SPELLCASTGOOTHER", "done", 1, 2 },
	{ "SPELLPERFORMGOOTHERTARGETTED", "done", 1, 2, 3 },
	{ "SPELLPERFORMGOOTHER", "done", 1, 2 },
	{ "SPELLLOGCRITOTHEROTHER", "done", 1, 2, 3 },
	{ "SPELLLOGOTHEROTHER", "done", 1, 2, 3 },
	{ "SPELLLOGCRITOTHERSELF", "done", 1, 2 },
	{ "SPELLLOGOTHERSELF", "done", 1, 2 },
	{ "HEALEDCRITOTHEROTHER", "done", 1, 2, 3 },
	{ "HEALEDOTHEROTHER", "done", 1, 2, 3 },
	{ "HEALEDCRITOTHERSELF", "done", 1, 2 },
	{ "HEALEDOTHERSELF", "done", 1, 2 },
	{ "AURAADDEDOTHERHELPFUL", "buff", 1, 2 },
	{ "AURAADDEDOTHERHARMFUL", "debuff", 1, 2 },
	{ "AURAREMOVEDOTHER", "fade", 2, 1 },
}
local compiled

local function Compile()
	compiled = {}
	for _, l in ipairs(LOG_LINES) do
		local p = Pattern(getglobal(l[1]))
		if p then table.insert(compiled, { p = p, what = l[2], u = l[3], s = l[4], t = l[5] }) end
	end
end

local function IsAgent(name)
	local key = Lower(name)
	if obs[key] then return true end
	if AgentCam_Agents then
		for _, n in ipairs(AgentCam_Agents()) do
			if Lower(n) == key then return true end
		end
	end
	return false
end

-- The log gives no time left: the aura's fixed duration from Spell.dbc (AgentCamSpellIcons.lua)
-- starts when it is gained and restarts when it is gained again.
local function SetAura(list, spell, on)
	for i = table.getn(list), 1, -1 do
		if list[i].spell == spell then table.remove(list, i) end
	end
	if on and table.getn(list) < MAX_AURAS then
		local ms = AgentCam_SpellDurations and (AgentCam_SpellDurations[spell] or ServerName(spell, AgentCam_SpellDurations))
		table.insert(list, { spell = spell, icon = Icon(nil, spell), ends = ms and GetTime() + ms / 1000 or nil })
	end
end

-- A name the log pattern captured is a spell only when Spell.dbc knows it: "10 Mana from X's
-- Blessing of Wisdom" (a mana tick matched as "X gains %s") is not one.
local function IsSpell(name)
	return name and (not AgentCam_SpellIcons or AgentCam_SpellIcons[name] ~= nil)
end

-- Attackers from the combat log: a line whose victim is an agent names who hit it (and with
-- what). Spell families first: "X's Fireball hits Y for 10 Fire damage." also fits the melee
-- "%s hits %s for %d %s damage." with "X's Fireball" as the attacker.
-- { GlobalStrings key, attacker capture, victim capture, spell capture or nil }
local ATTACK_LINES = {
	{ "SPELLLOGCRITSCHOOLOTHEROTHER", 1, 3, 2 }, { "SPELLLOGSCHOOLOTHEROTHER", 1, 3, 2 },
	{ "SPELLLOGCRITOTHEROTHER", 1, 3, 2 }, { "SPELLLOGOTHEROTHER", 1, 3, 2 },
	{ "SPELLMISSOTHEROTHER", 1, 3, 2 }, { "SPELLRESISTOTHEROTHER", 1, 3, 2 },
	{ "SPELLDODGEDOTHEROTHER", 1, 3, 2 }, { "SPELLPARRIEDOTHEROTHER", 1, 3, 2 },
	{ "SPELLBLOCKEDOTHEROTHER", 1, 3, 2 },
	{ "PERIODICAURADAMAGEOTHEROTHER", 4, 1, 5 },
	{ "COMBATHITCRITSCHOOLOTHEROTHER", 1, 2 }, { "COMBATHITSCHOOLOTHEROTHER", 1, 2 },
	{ "COMBATHITCRITOTHEROTHER", 1, 2 }, { "COMBATHITOTHEROTHER", 1, 2 },
	{ "MISSEDOTHEROTHER", 1, 2 }, { "VSDODGEOTHEROTHER", 1, 2 }, { "VSPARRYOTHEROTHER", 1, 2 },
	{ "VSBLOCKOTHEROTHER", 1, 2 }, { "VSABSORBOTHEROTHER", 1, 2 },
}
local attackCompiled, diesPattern
local ATTACK_KEEP = 15 -- seconds a log attacker stays after its last line
local recentAttackLines = {} -- the last few matched lines, for /ac obs debug

local function OnAttackLine(msg)
	if not attackCompiled then
		attackCompiled = {}
		for _, l in ipairs(ATTACK_LINES) do
			local pt = Pattern(getglobal(l[1]))
			if pt then table.insert(attackCompiled, { p = pt, a = l[2], v = l[3], s = l[4], key = l[1] }) end
		end
		diesPattern = Pattern(getglobal("UNITDIESOTHER"))
	end
	-- a death ends that attacker's row on every agent
	if diesPattern then
		local _, _, who = string.find(msg, diesPattern)
		if who then
			for _, o in pairs(obs) do
				if o.logAttackers then o.logAttackers[Lower(who)] = nil end
			end
			return
		end
	end
	for _, c in ipairs(attackCompiled) do
		local cap = { string.find(msg, c.p) }
		if cap[1] then
			local who, victim = cap[c.a + 2], cap[c.v + 2]
			local spell = c.s and cap[c.s + 2] or nil
			if victim and who and IsAgent(victim) and Lower(who) ~= Lower(victim) then
				local o = Get(victim)
				o.logAttackers = o.logAttackers or {}
				local a = o.logAttackers[Lower(who)] or { name = who, src = "log" }
				a.t = GetTime()
				if spell and IsSpell(spell) then a.spell, a.icon = spell, Icon(nil, spell) end
				o.logAttackers[Lower(who)] = a
				table.insert(recentAttackLines, 1, c.key .. ": " .. msg)
				while table.getn(recentAttackLines) > 5 do table.remove(recentAttackLines) end
			end
			return
		end
	end
end

local function OnLogLine(msg)
	OnAttackLine(msg)
	if not compiled then Compile() end
	for _, c in ipairs(compiled) do
		local cap = { string.find(msg, c.p) }
		if cap[1] then
			local unit, spell = cap[c.u + 2], cap[c.s + 2]
			local target = c.t and cap[c.t + 2] or nil
			if not unit or not IsAgent(unit) then return end
			if not IsSpell(spell) then return end
			local o = Get(unit)
			if GetTime() - o.server < SERVER_FRESH then return end -- the server says it better
			o.seen = GetTime()
			if c.what == "start" then
				local cast = { spell = spell, icon = Icon(nil, spell), t = GetTime(), state = "casting" }
				o.casting = cast
				AddCast(o, cast)
				Learn(o, nil, spell, cast.icon)
			elseif c.what == "done" then
				local last = o.casts[1]
				if o.casting and o.casting.spell == spell then
					o.casting.state, o.casting.t, o.casting.target = "done", GetTime(), target or o.casting.target
					Finish(o, o.casting)
					o.casting = nil
				elseif not (last and last.spell == spell and GetTime() - last.t < 0.5) then
					-- one cast can log twice (casts X, X hits Y): keep one row
					AddCast(o, { spell = spell, icon = Icon(nil, spell), target = target, t = GetTime(), state = "done" })
					Learn(o, nil, spell, Icon(nil, spell))
				elseif target and not last.target then
					last.target = target
				end
			elseif c.what == "buff" then
				SetAura(o.buffs, spell, true); o.auraByLog = true
			elseif c.what == "debuff" then
				SetAura(o.debuffs, spell, true); o.auraByLog = true
			elseif c.what == "fade" then
				SetAura(o.buffs, spell, false); SetAura(o.debuffs, spell, false)
			end
			return
		end
	end
end

------------------------------------------------------------------------------- panel

-- Compact, one line per kind: a small label, then the icons with their time under them as the
-- stock buff bar does. A kind with nothing to show takes no room, and the panel's height follows.
local W = 240
local PAD = 8
local LABEL_W = 34 -- the label column; icons start after it
local CAST_ICON = 20
local SIZES = { casts = 22, cds = 22, buffs = 20, debuffs = 20 }
local GAP = 3
local TIME_H = 10 -- the time line under an icon

local function Bar(parent, w, h)
	local b = CreateFrame("StatusBar", nil, parent)
	b:SetWidth(w)
	b:SetHeight(h)
	b:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
	b:SetMinMaxValues(0, 1)
	b.bg = b:CreateTexture(nil, "BACKGROUND")
	b.bg:SetAllPoints(b)
	b.bg:SetTexture(0, 0, 0, 0.5)
	b.text = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	b.text:SetPoint("LEFT", b, "LEFT", 4, 0)
	b.text:SetPoint("RIGHT", b, "RIGHT", -30, 0)
	b.text:SetJustifyH("LEFT")
	b.text:SetHeight(12)
	b.right = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	b.right:SetPoint("RIGHT", b, "RIGHT", -3, 0)
	return b
end

local function SetBar(b, v, max, r, g, bl, text, right)
	b:SetMinMaxValues(0, (max and max > 0) and max or 1)
	b:SetValue(v or 0)
	b:SetStatusBarColor(r, g, bl)
	b.text:SetText(text or "")
	b.right:SetText(right or "")
end

-- Seconds as the stock buff bar abbreviates them: 12, 9m, 2h.
local function Short(s)
	s = math.floor(s)
	if s < 60 then return tostring(s) end
	if s < 3600 then return math.floor(s / 60) .. "m" end
	return math.floor(s / 3600) .. "h"
end

-- A row of icon buttons with a cooldown sweep, a stack count in the corner and a time under it;
-- tooltips from button.tip.
local function IconRow(parent, n, size, name)
	local row = {}
	for i = 1, n do
		local b = CreateFrame("Button", name .. i, parent)
		b:SetWidth(size)
		b:SetHeight(size)
		b.icon = b:CreateTexture(nil, "ARTWORK")
		b.icon:SetAllPoints(b)
		-- the stock debuff border (BuffFrame.xml's overlay crop), tinted like DebuffTypeColor
		b.border = b:CreateTexture(nil, "OVERLAY")
		b.border:SetTexture("Interface\\Buttons\\UI-Debuff-Overlays")
		b.border:SetTexCoord(0.296875, 0.5703125, 0, 0.515625)
		b.border:SetPoint("TOPLEFT", b, "TOPLEFT", -1, 1)
		b.border:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", 1, -1)
		b.border:Hide()
		b.cd = CreateFrame("Model", name .. i .. "Cooldown", b, "CooldownFrameTemplate")
		b.cd:SetAllPoints(b)
		b.text = b:CreateFontString(nil, "OVERLAY", "NumberFontNormalSmall")
		b.text:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", 1, 1)
		b.time = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		b.time:SetPoint("TOP", b, "BOTTOM", 0, -1)
		b:SetScript("OnEnter", function()
			if not this.tip then return end
			GameTooltip:SetOwner(this, "ANCHOR_BOTTOMRIGHT")
			GameTooltip:SetText(this.tip[1])
			for k = 2, table.getn(this.tip) do GameTooltip:AddLine(this.tip[k], 1, 1, 1) end
			GameTooltip:Show()
		end)
		b:SetScript("OnLeave", function() GameTooltip:Hide() end)
		b:Hide()
		row[i] = b
	end
	return row
end

-- One section at y: its label and its first `n` icons, wrapped to as many lines as they need.
-- Returns the y below it; nothing shown and y unchanged when n is 0.
local function Section(label, row, size, n, y)
	local perLine = math.max(1, math.floor((W - PAD - LABEL_W + GAP) / (size + GAP)))
	if n == 0 then
		label:Hide()
		for _, b in ipairs(row) do b:Hide() end
		return y
	end
	label:ClearAllPoints()
	label:SetPoint("TOPLEFT", panel, "TOPLEFT", PAD, y - math.floor((size - 10) / 2))
	label:Show()
	local lineH = size + TIME_H + 3
	for i, b in ipairs(row) do
		if i <= n then
			local col, line = math.mod(i - 1, perLine), math.floor((i - 1) / perLine)
			b:ClearAllPoints()
			b:SetPoint("TOPLEFT", panel, "TOPLEFT", PAD + LABEL_W + col * (size + GAP), y - line * lineH)
			b:Show()
		else
			b:Hide()
		end
	end
	return y - math.ceil(n / perLine) * lineH - 2
end

local function Build()
	-- A child of the AgentCam panel: it hides, folds and scales with it. It starts docked beside it
	-- (Dock); dragged, it stays where it was dropped (odb.pos), and /ac obs dock puts it back.
	panel = CreateFrame("Frame", "AgentCamObs", AgentCamFrame or UIParent)
	panel:SetWidth(W)
	panel:SetHeight(40)
	panel:SetFrameStrata("MEDIUM")
	panel:SetBackdrop({
		bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
		edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
		tile = true, tileSize = 16, edgeSize = 12,
		insets = { left = 3, right = 3, top = 3, bottom = 3 },
	})
	panel.ApplyBg = function()
		-- odb.bg: background opacity 0..1 (settings slider, /ac obs bg <0-100>); 0 also drops the border
		local a = odb.bg or 0.75
		panel:SetBackdropColor(0, 0, 0, a)
		panel:SetBackdropBorderColor(1, 1, 1, a > 0 and 1 or 0)
	end
	panel.ApplyBg()
	panel:SetMovable(true)
	panel:EnableMouse(true)
	panel:RegisterForDrag("LeftButton")
	panel:SetScript("OnDragStart", function() if not odb.locked then this:StartMoving() end end)
	panel:SetScript("OnDragStop", function()
		this:StopMovingOrSizing()
		-- saved as a top-left corner on UIParent, in this frame's own scale
		odb.pos = { this:GetLeft(), this:GetTop() }
		this:ClearAllPoints()
		this:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", odb.pos[1], odb.pos[2])
		this.side = "free"
	end)
	if type(odb.pos) ~= "table" or type(odb.pos[1]) ~= "number" then odb.pos = nil end -- older layouts
	panel:SetScale(odb.scale or 1)
	table.insert(UISpecialFrames, "AgentCamObs") -- Escape closes it, as a stock panel
	-- Escape hides the panel itself (CloseWindows' UISpecialFrames walk) while it is still wanted:
	-- take that as "off", or the 0.2 s refresh shows it again and every Escape closes it instead of
	-- opening the game menu. The same walk also runs when the frame framework clears the screen
	-- (ShowUIPanel of a full-screen frame such as the world map, death, loss of control): that is
	-- not the user turning the panel off, so only a hide inside the Escape key's ToggleGameMenu
	-- counts (#151); the refresh shows the panel again once the full-screen frame is gone. A parent
	-- hiding it (AgentCam folded, Alt+Z) leaves its own shown flag set. The close button and
	-- /ac obs hide clear the flag themselves.
	panel:SetScript("OnHide", function()
		-- Visible()'s test, written out: that local is declared below this closure.
		if escapeClose and not this:IsShown() and odb and odb.shown
			and not (AgentCam_Collapsed and AgentCam_Collapsed()) then
			odb.shown = nil
		end
	end)

	local close = CreateFrame("Button", "AgentCamObsClose", panel, "UIPanelCloseButton")
	close:SetWidth(20)
	close:SetHeight(20)
	close:SetPoint("TOPRIGHT", panel, "TOPRIGHT", 1, 1)
	close:SetScript("OnClick", function() AgentCamObs_Toggle("hide") end)

	-- Only what the agent is doing. Its name, health, power and experience are its row in the
	-- AgentCam panel. Combo points (server data only) sit above the cast bar.
	panel.combo = {}
	panel.pipW = math.floor((W - 2 * PAD - 20 - 4 * 3) / 5)
	for i = 1, 5 do
		local t = panel:CreateTexture(nil, "ARTWORK")
		t:SetWidth(panel.pipW)
		t:SetHeight(4)
		t:SetTexture(0.2, 0.2, 0.2, 0.8)
		t:Hide()
		panel.combo[i] = t
	end
	panel.castIcon = panel:CreateTexture(nil, "ARTWORK")
	panel.castIcon:SetWidth(CAST_ICON)
	panel.castIcon:SetHeight(CAST_ICON)
	panel.cast = Bar(panel, W - 2 * PAD - CAST_ICON - 3 - 18, 14) -- clear of the close button

	local function L(text)
		local l = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
		l:SetText(text)
		l:SetWidth(LABEL_W - 2)
		l:SetJustifyH("LEFT")
		return l
	end
	-- The agent's target (server T / TA records): reaction swatch, "name Lv rank type", health and
	-- power bars, whom the target targets, its auras on one line.
	panel.tgtReact = panel:CreateTexture(nil, "ARTWORK")
	panel.tgtReact:SetWidth(8)
	panel.tgtReact:SetHeight(8)
	panel.tgtHead = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	panel.tgtHead:SetJustifyH("LEFT")
	panel.tgtHead:SetWidth(W - 2 * PAD - 12)
	panel.tgtHead:SetHeight(12)
	panel.tgtHp = Bar(panel, W - 2 * PAD, 10)
	panel.tgtMp = Bar(panel, W - 2 * PAD, 4)
	panel.tgtMp.text:Hide()
	panel.tgtOf = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	panel.tgtOf:SetJustifyH("LEFT")
	panel.tgtAuraLabel = L("")
	panel.tgtAuras = IconRow(panel, MAX_AURAS, 16, "AgentCamObsTgtAura")
	-- Who is attacking the agent: server X records, else the combat log (name, spell, age).
	panel.atkLabel = L("攻击")
	panel.atk = {}
	for i = 1, MAX_ATTACKERS do
		local r = {}
		r.name = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		r.name:SetJustifyH("LEFT")
		r.name:SetWidth(96)
		r.name:SetHeight(12)
		r.bar = Bar(panel, 58, 9)
		r.bar.text:SetFontObject(GameFontHighlightSmall)
		r.icon = panel:CreateTexture(nil, "ARTWORK")
		r.icon:SetWidth(12)
		r.icon:SetHeight(12)
		r.age = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
		r.age:SetJustifyH("RIGHT")
		r.age:SetWidth(24)
		panel.atk[i] = r
	end
	panel.castLabel, panel.casts = L("施法"), IconRow(panel, MAX_CASTS, SIZES.casts, "AgentCamObsCast")
	panel.cdLabel, panel.cds = L("冷却"), IconRow(panel, MAX_CDS, SIZES.cds, "AgentCamObsCD")
	panel.buffLabel, panel.buffs = L("增益"), IconRow(panel, MAX_AURAS, SIZES.buffs, "AgentCamObsBuff")
	panel.debuffLabel, panel.debuffs = L("减益"), IconRow(panel, MAX_AURAS, SIZES.debuffs, "AgentCamObsDebuff")
	panel:Hide()
end

-- The agent the panel shows: the pinned one, the viewed one, the target when it is an agent,
-- else the first ticked agent.
local function Subject()
	if pinned then return Get(pinned) end
	local n = AgentCam_Watched and AgentCam_Watched()
	if not n then
		local t = UnitName("target")
		if t and IsAgent(t) then n = t end
	end
	if not n and AgentCam_Agents then n = AgentCam_Agents()[1] end
	return n and Get(n) or nil
end

-- The agent's class: the server's record, else what AgentCam learned (for the combo pips).
local function ClassOf(o)
	if o.class then return o.class end
	local _, class = nil, nil
	if AgentCam_GetStats then _, class = AgentCam_GetStats(o.name) end
	return class
end

local function FillAuras(row, list, isDebuff)
	local n = 0
	for i, b in ipairs(row) do
		local a = list[i]
		if a then
			n = i
			b.icon:SetTexture(a.icon or QUESTION)
			local left = a.ends and a.ends - GetTime()
			b.text:SetText((a.stacks and a.stacks > 1) and a.stacks or "")
			b.time:SetText((left and left > 0) and Short(left) or "")
			b.tip = { a.spell or ("法术 " .. (a.id or "?")) }
			if left and left > 0 then table.insert(b.tip, "剩余时间：" .. Short(left)) end
			if isDebuff then
				-- no dispel type reaches us, so the stock "none" colour (BuffFrame.lua's DebuffTypeColor)
				local c = DebuffTypeColor and DebuffTypeColor["none"] or { r = 0.8, g = 0, b = 0 }
				b.border:SetVertexColor(c.r, c.g, c.b)
				b.border:Show()
			else
				b.border:Hide()
			end
		end
	end
	return n
end

-- How old a value may get: past STALE_AFTER it draws at half alpha with "(stale Ns)", past
-- GONE_AFTER it is not drawn at all; an unknown value is never drawn as a number or a bar.
local STALE_AFTER, GONE_AFTER = 5, 15
local RANKS = { e = "精英", r = "稀有", R = "稀有精英", b = "首领" }

local function HideTarget()
	panel.tgtReact:Hide() panel.tgtHead:Hide() panel.tgtHp:Hide() panel.tgtMp:Hide() panel.tgtOf:Hide()
	Section(panel.tgtAuraLabel, panel.tgtAuras, 16, 0, 0)
end

-- The agent's target block; returns the y below it.
local function PaintTarget(o, y)
	local tg = o.tgt
	local age = tg and (GetTime() - tg.t) or nil
	if not tg or tg.none or age > GONE_AFTER then
		HideTarget()
		return y
	end
	local stale = age > STALE_AFTER
	local a = stale and 0.5 or 1
	local c = UnitReactionColor and UnitReactionColor[tg.reaction]
	panel.tgtReact:SetTexture(c and c.r or 0.5, c and c.g or 0.5, c and c.b or 0.5, 1)
	panel.tgtReact:ClearAllPoints()
	panel.tgtReact:SetPoint("TOPLEFT", panel, "TOPLEFT", PAD, y - 2)
	panel.tgtReact:Show()
	local head = tg.name .. (tg.level > 0 and ("  等级" .. tg.level) or "  等级??")
	if RANKS[tg.rank] then head = head .. " " .. RANKS[tg.rank] end
	if tg.ctype ~= "" then head = head .. " " .. tg.ctype end
	if string.find(tg.flags, "d", 1, true) then head = head .. "  |cffff4040死亡|r" end
	if string.find(tg.flags, "t", 1, true) then head = head .. "  |cff909090已被占据|r" end
	if stale then head = head .. string.format("  |cff909090（%d 秒未更新）|r", age) end
	panel.tgtHead:SetText(head)
	panel.tgtHead:ClearAllPoints()
	panel.tgtHead:SetPoint("TOPLEFT", panel, "TOPLEFT", PAD + 12, y)
	panel.tgtHead:SetAlpha(a)
	panel.tgtHead:Show()
	y = y - 14
	panel.tgtHp:ClearAllPoints()
	panel.tgtHp:SetPoint("TOPLEFT", panel, "TOPLEFT", PAD, y)
	if tg.hpMax > 0 then
		local dead = string.find(tg.flags, "d", 1, true)
		SetBar(panel.tgtHp, tg.hp, tg.hpMax, dead and 0.5 or 0.1, dead and 0.5 or 0.8, dead and 0.5 or 0.1,
			dead and "死亡" or (tg.hp .. " / " .. tg.hpMax))
		panel.tgtHp:SetAlpha(a)
		panel.tgtHp:Show()
	else
		panel.tgtHp:Hide()
	end
	y = y - 11
	panel.tgtMp:ClearAllPoints()
	panel.tgtMp:SetPoint("TOPLEFT", panel, "TOPLEFT", PAD, y)
	if tg.mpMax > 0 then
		local pc = ({ [0] = { 0.2, 0.45, 1 }, [1] = { 0.9, 0.15, 0.15 }, [3] = { 1, 0.85, 0.1 } })[tg.ptype] or { 0.2, 0.45, 1 }
		SetBar(panel.tgtMp, tg.mp, tg.mpMax, pc[1], pc[2], pc[3])
		panel.tgtMp:SetAlpha(a)
		panel.tgtMp:Show()
		y = y - 6
	else
		panel.tgtMp:Hide()
	end
	-- whom the target targets: the agent itself means it is fighting back
	if tg.of then
		local onAgent = Lower(tg.of) == Lower(o.name)
		panel.tgtOf:SetText(onAgent and ("> |cffff6060" .. tg.of .. "（即该角色）|r") or ("> " .. tg.of))
		panel.tgtOf:ClearAllPoints()
		panel.tgtOf:SetPoint("TOPLEFT", panel, "TOPLEFT", PAD, y - 1)
		panel.tgtOf:SetAlpha(a)
		panel.tgtOf:Show()
		y = y - 13
	else
		panel.tgtOf:Hide()
	end
	-- its auras, buffs then debuffs (the debuffs with the stock border); none while stale
	local n = 0
	if not stale then
		local all = {}
		for _, x in ipairs(tg.buffs or {}) do table.insert(all, { a = x, d = false }) end
		for _, x in ipairs(tg.debuffs or {}) do table.insert(all, { a = x, d = true }) end
		for i, b in ipairs(panel.tgtAuras) do
			local e = all[i]
			if e then
				n = i
				local left = e.a.ends and e.a.ends - GetTime()
				b.icon:SetTexture(e.a.icon or QUESTION)
				b.text:SetText((e.a.stacks and e.a.stacks > 1) and e.a.stacks or "")
				b.time:SetText((left and left > 0) and Short(left) or "")
				b.tip = { e.a.spell or ("法术 " .. (e.a.id or "?")) }
				if left and left > 0 then table.insert(b.tip, "剩余时间：" .. Short(left)) end
				if e.d then
					local dc = DebuffTypeColor and DebuffTypeColor["none"] or { r = 0.8, g = 0, b = 0 }
					b.border:SetVertexColor(dc.r, dc.g, dc.b)
					b.border:Show()
				else
					b.border:Hide()
				end
			end
		end
	end
	y = Section(panel.tgtAuraLabel, panel.tgtAuras, 16, n, y - 2)
	return y - 4
end

-- The attackers rows; returns the y below them. Server rows (X) while fresh, else the log's.
local function PaintAttackers(o, y)
	local rows, fromServer = {}, false
	if o.attackers and GetTime() - (o.attackersAt or 0) <= GONE_AFTER then
		rows, fromServer = o.attackers, true
	elseif o.logAttackers then
		for k, a in pairs(o.logAttackers) do
			if GetTime() - a.t > ATTACK_KEEP then o.logAttackers[k] = nil else table.insert(rows, a) end
		end
		table.sort(rows, function(p, q) return p.t > q.t end)
	end
	local limit = math.min(MAX_ATTACKERS, odb.attackers or MAX_ATTACKERS)
	local shown = math.min(table.getn(rows), limit)
	if shown == 0 then
		panel.atkLabel:Hide()
		for _, r in ipairs(panel.atk) do r.name:Hide() r.bar:Hide() r.icon:Hide() r.age:Hide() end
		return y
	end
	panel.atkLabel:ClearAllPoints()
	panel.atkLabel:SetPoint("TOPLEFT", panel, "TOPLEFT", PAD, y)
	panel.atkLabel:Show()
	for i, r in ipairs(panel.atk) do
		local a = rows[i]
		if a and i <= shown then
			local ry = y - (i - 1) * 13
			local age = GetTime() - (fromServer and o.attackersAt or a.t)
			local alpha = age > STALE_AFTER and 0.5 or 1
			local label = a.name
			if a.level and a.level > 0 then label = label .. " " .. a.level end
			if a.flags and string.find(a.flags, "e", 1, true) then label = label .. "+" end
			if a.flags and string.find(a.flags, "t", 1, true) then label = "|cffffd100" .. label .. "|r" end
			r.name:SetText(label)
			r.name:ClearAllPoints()
			r.name:SetPoint("TOPLEFT", panel, "TOPLEFT", PAD + LABEL_W, ry)
			r.name:SetAlpha(alpha)
			r.name:Show()
			r.bar:ClearAllPoints()
			r.bar:SetPoint("TOPLEFT", panel, "TOPLEFT", PAD + LABEL_W + 98, ry - 1)
			if a.hpMax and a.hpMax > 0 then
				SetBar(r.bar, a.hp, a.hpMax, 0.8, 0.2, 0.2, math.floor(100 * a.hp / a.hpMax) .. "%")
				r.bar:SetAlpha(alpha)
				r.bar:Show()
			else
				r.bar:Hide() -- the log names a unit but not its health: no bar, never an empty one
			end
			r.icon:ClearAllPoints()
			r.icon:SetPoint("TOPLEFT", panel, "TOPLEFT", PAD + LABEL_W + 98 + 60, ry)
			if a.icon then r.icon:SetTexture(a.icon) r.icon:SetAlpha(alpha) r.icon:Show() else r.icon:Hide() end
			r.age:ClearAllPoints()
			r.age:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -PAD, ry)
			r.age:SetText(fromServer and "" or Short(age))
			r.age:Show()
		else
			r.name:Hide() r.bar:Hide() r.icon:Hide() r.age:Hide()
		end
	end
	return y - shown * 13 - 4
end

local function Refresh()
	if not panel or not panel:IsShown() then return end
	local o = Subject()
	local y = -PAD
	if not o then
		panel.castIcon:Hide()
		panel.cast:ClearAllPoints()
		panel.cast:SetPoint("TOPLEFT", panel, "TOPLEFT", PAD, y)
		SetBar(panel.cast, 0, 1, 1, 0.7, 0, "|cff808080无角色：请在 /ac config 中勾选一个|r")
		HideTarget()
		PaintAttackers({}, 0)
		panel:SetHeight(PAD * 2 + 14)
		return
	end
	local class = ClassOf(o)

	-- combo points for a rogue or a druid (cat form), once the server reports them
	local cp = o.combo
	local pips = cp and (class == "ROGUE" or class == "DRUID" or cp > 0)
	for i, t in ipairs(panel.combo) do
		if pips then
			t:ClearAllPoints()
			t:SetPoint("TOPLEFT", panel, "TOPLEFT", PAD + (i - 1) * (panel.pipW + 3), y)
			if i <= cp then t:SetTexture(1, 0.85, 0.1, 1) else t:SetTexture(0.2, 0.2, 0.2, 0.8) end
			t:Show()
		else
			t:Hide()
		end
	end
	if pips then y = y - 7 end

	-- the cast bar: icon, spell -> target, seconds left
	local c = o.casting
	if c and c.ends and c.ends < GetTime() - 1 then o.casting, c = nil, nil end
	panel.castIcon:ClearAllPoints()
	panel.castIcon:SetPoint("TOPLEFT", panel, "TOPLEFT", PAD, y)
	panel.cast:ClearAllPoints()
	panel.cast:SetPoint("TOPLEFT", panel, "TOPLEFT", PAD + CAST_ICON + 3, y - (CAST_ICON - 14) / 2)
	if c then
		panel.castIcon:SetTexture(c.icon or QUESTION)
		panel.castIcon:SetAlpha(1)
		local total = c.ends and (c.ends - c.t) or 0
		local done = GetTime() - c.t
		local left = total > 0 and math.max(0, total - done) or nil
		SetBar(panel.cast, total > 0 and math.min(done, total) or 1, total > 0 and total or 1, 1, 0.7, 0,
			c.spell .. (c.target and (" > " .. c.target) or ""), left and string.format("%.1f", left) or nil)
	else
		panel.castIcon:SetTexture("Interface\\Icons\\INV_Misc_PocketWatch_01")
		panel.castIcon:SetAlpha(0.3)
		SetBar(panel.cast, 0, 1, 1, 0.7, 0, "|cff808080未在施法|r")
	end
	panel.castIcon:Show()
	y = y - CAST_ICON - 6
	y = PaintTarget(o, y)
	y = PaintAttackers(o, y)

	-- recent casts, newest first; the time under each is how long ago
	for i = table.getn(o.casts), 1, -1 do
		local cs = o.casts[i]
		if cs.state ~= "casting" and GetTime() - cs.t > CAST_KEEP then table.remove(o.casts, i) end
	end
	local nc = 0
	for i, bt in ipairs(panel.casts) do
		local cs = o.casts[i]
		if cs then
			nc = i
			bt.icon:SetTexture(cs.icon or QUESTION)
			bt.icon:SetVertexColor(1, 1, 1)
			if cs.state == "failed" then bt.icon:SetVertexColor(1, 0.3, 0.3) end
			bt.text:SetText((cs.n and cs.n > 1) and cs.n or "")
			bt.time:SetText(Short(GetTime() - cs.t))
			bt.tip = { cs.spell or ("法术 " .. (cs.id or "?")) }
			if cs.target then table.insert(bt.tip, "目标：" .. cs.target) end
			if cs.n and cs.n > 1 then table.insert(bt.tip, "连续施放 " .. cs.n .. " 次") end
			table.insert(bt.tip, (cs.state == "casting" and "施法中，" or cs.state == "failed" and ("失败" .. (cs.reason and ("（" .. cs.reason .. "）") or "") .. "，") or "") .. math.floor(GetTime() - cs.t) .. " 秒前")
		end
	end
	y = Section(panel.castLabel, panel.casts, SIZES.casts, nc, y)

	-- cooldowns, soonest ready first
	local cds = {}
	for id, cd in pairs(o.cds) do
		if cd.start + cd.dur <= GetTime() then
			o.cds[id] = nil
		else
			table.insert(cds, cd)
		end
	end
	table.sort(cds, function(a, b2) return a.start + a.dur < b2.start + b2.dur end)
	local ncd = math.min(table.getn(cds), MAX_CDS)
	for i, bt in ipairs(panel.cds) do
		local cd = cds[i]
		if cd then
			bt.icon:SetTexture(cd.icon or QUESTION)
			if bt.cdStart ~= cd.start then
				CooldownFrame_SetTimer(bt.cd, cd.start, cd.dur, 1)
				bt.cdStart = cd.start
			end
			local left = cd.start + cd.dur - GetTime()
			bt.text:SetText("")
			bt.time:SetText(Short(left))
			bt.tip = { cd.spell or "?", "冷却剩余：" .. Short(left) }
		else
			bt.cdStart = nil
		end
	end
	y = Section(panel.cdLabel, panel.cds, SIZES.cds, ncd, y)

	-- buffs, debuffs; one whose time has run out is gone (the log's fade line can be missed)
	for _, list in ipairs({ o.buffs, o.debuffs }) do
		for i = table.getn(list), 1, -1 do
			if list[i].ends and list[i].ends <= GetTime() then table.remove(list, i) end
		end
	end
	y = Section(panel.buffLabel, panel.buffs, SIZES.buffs, FillAuras(panel.buffs, o.buffs, false), y)
	y = Section(panel.debuffLabel, panel.debuffs, SIZES.debuffs, FillAuras(panel.debuffs, o.debuffs, true), y)

	panel:SetHeight(-y + PAD - 2)
end

-- Beside the AgentCam panel: on its left, or its right when there is no room on the left.
local function Dock()
	local f = AgentCamFrame
	if not f or panel:GetParent() ~= f then return end
	if odb.pos then
		-- moved by hand: where it was dropped
		if panel.side ~= "free" then
			panel.side = "free"
			panel:ClearAllPoints()
			panel:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", odb.pos[1], odb.pos[2])
		end
		return
	end
	local left = f:GetLeft()
	local side = (left and left < W + 10) and "RIGHT" or "LEFT"
	if panel.side == side then return end
	panel.side = side
	panel:ClearAllPoints()
	if side == "LEFT" then
		panel:SetPoint("TOPRIGHT", f, "TOPLEFT", -2, 0)
	else
		panel:SetPoint("TOPLEFT", f, "TOPRIGHT", 2, 0)
	end
end

-- Wanted (odb.shown) and the AgentCam panel unfolded: a folded panel folds this one away too.
local function Visible()
	return odb and odb.shown and not (AgentCam_Collapsed and AgentCam_Collapsed())
end

-- A full-screen panel (the world map) is up: UIParent is hidden under it (SetFullScreenFrame).
-- The refresh waits for it to close before showing the panel again; shown underneath, the
-- panel would be visible again by the time Escape's UISpecialFrames walk runs (CloseWindows
-- hides the full-screen frame first), and the Escape that closes the map would turn it off.
local function FullScreenUp()
	return GetFullScreenFrame and GetFullScreenFrame() and true or false
end

-- #151: mark the Escape key's pass through the stock ladder (ToggleGameMenu without `clicked`;
-- its CloseAllWindows arm is what hides UISpecialFrames on Escape), so OnHide can tell a user's
-- Escape from the framework clearing the screen. Wrapped once, after the default interface
-- defined it; the refresh clears the mark too, should the ladder raise.
local function HookEscape()
	if type(ToggleGameMenu) ~= "function" then return end
	local orig = ToggleGameMenu
	ToggleGameMenu = function(clicked)
		if clicked then return orig(clicked) end
		escapeClose = true
		local r = orig(clicked)
		escapeClose = nil
		return r
	end
end

-- Background opacity 0..1, for the settings window.
function AgentCamObs_SetBg(a)
	if not panel then return end
	odb.bg = a
	panel.ApplyBg()
end

function AgentCamObs_GetBg()
	return odb and (odb.bg or 0.75) or 0.75
end

function AgentCamObs_IsShown()
	return panel ~= nil and panel:IsVisible() and true or false
end

function AgentCamObs_Toggle(arg)
	if not panel then return end
	arg = arg or ""
	local low = string.lower(arg)
	if low == "hide" or low == "off" then
		panel:Hide()
		odb.shown = nil
		return
	end
	if low == "lock" or low == "unlock" then
		odb.locked = (low == "lock") or nil
		DEFAULT_CHAT_FRAME:AddMessage("|cff33ff99AgentCam|r: 观察面板已" .. (odb.locked and "锁定" or "解锁"))
		return
	end
	local _, _, sc = string.find(low, "^scale%s*([%d%.]+)$")
	if sc then
		local v = tonumber(sc)
		if not v or v < 0.5 or v > 2 then
			DEFAULT_CHAT_FRAME:AddMessage("|cff33ff99AgentCam|r: 缩放范围 0.5 - 2.0")
			return
		end
		odb.scale = v
		panel:SetScale(v)
		return
	end
	if low == "reset" then
		odb.pos, odb.scale, odb.locked, panel.side = nil, nil, nil, nil
		panel:SetScale(1)
		low, arg = "show", "show"
	end
	local _, _, na = string.find(low, "^attackers%s*(%d+)$")
	if na then
		odb.attackers = math.max(0, math.min(MAX_ATTACKERS, tonumber(na)))
		return
	end
	if low == "debug" then
		AgentCamObs_Debug()
		return
	end
	local _, _, bg = string.find(low, "^bg%s*(%d+)$")
	if bg then
		odb.bg = math.max(0, math.min(100, tonumber(bg))) / 100
		panel.ApplyBg()
		return
	end
	if low == "retry" then
		if AgentCam_RetrySubscribe then AgentCam_RetrySubscribe() end
		return
	end
	if low == "dock" then
		odb.pos, panel.side = nil, nil -- back beside the AgentCam panel
		low, arg = "show", "show"
	end
	if low == "auto" then
		pinned = nil
	elseif arg ~= "" and low ~= "show" and low ~= "on" then
		pinned = Lower(arg)
		Get(arg)
	end
	if low == "" and odb.shown then
		panel:Hide()
		odb.shown = nil
		return
	end
	odb.shown = true
	if Visible() then
		Dock()
		panel:Show()
		Refresh()
	end
end

-- /ac obs debug: what the panel holds for each agent and how old it is, and the last log lines
-- read as attacks.
function AgentCamObs_Debug()
	local function P(m) DEFAULT_CHAT_FRAME:AddMessage("|cff33ff99AgentCam|r " .. m) end
	local o = Subject()
	P("subject: " .. (o and o.name or "none") .. (pinned and " (pinned)" or ""))
	for _, x in pairs(obs) do
		local age = function(t) return t and (math.floor(GetTime() - t) .. "s") or "never" end
		P(string.format("%s: server %s, target %s, attackers %s (log %d)", x.name,
			x.server and x.server > 0 and age(x.server) or "never",
			x.tgt and (x.tgt.none and "none" or (x.tgt.name .. " " .. age(x.tgt.t))) or "never",
			x.attackersAt and (table.getn(x.attackers) .. " " .. age(x.attackersAt)) or "never",
			x.logAttackers and table.getn((function() local t = {} for _, v in pairs(x.logAttackers) do table.insert(t, v) end return t end)()) or 0))
	end
	for _, l in ipairs(recentAttackLines) do P("log: " .. l) end
	if o and o.kinds then
		local t = {}
		for k, n in pairs(o.kinds) do table.insert(t, k .. "=" .. n) end
		table.sort(t)
		P(o.name .. " records: " .. table.concat(t, " "))
	end
end

-- For tests and other addons: feed one WOWOBS record as if the server had sent it.
function AgentCamObs_Record(text)
	OnRecord(text)
	Refresh()
end

function AgentCamObs_Get(name)
	return obs[Lower(name)]
end

-- Another file's record kind (AgentCamSheet.lua): fn(fields, agent record) runs for each record
-- of that kind, with the agent's freshness kept as for the built-in kinds.
function AgentCamObs_AddHandler(kind, fn)
	HANDLERS[kind] = function(f) fn(f, Get(f[2])) end
end

-- The icon path for a record's icon field and spell name (AgentCamBar.lua).
function AgentCamObs_Icon(icon, spell)
	return Icon(icon, spell)
end

------------------------------------------------------------------------------- events

local LOG_EVENTS = {
	"CHAT_MSG_SPELL_PARTY_DAMAGE", "CHAT_MSG_SPELL_PARTY_BUFF",
	"CHAT_MSG_SPELL_FRIENDLYPLAYER_DAMAGE", "CHAT_MSG_SPELL_FRIENDLYPLAYER_BUFF",
	"CHAT_MSG_SPELL_HOSTILEPLAYER_DAMAGE", "CHAT_MSG_SPELL_HOSTILEPLAYER_BUFF",
	"CHAT_MSG_SPELL_PERIODIC_PARTY_BUFFS", "CHAT_MSG_SPELL_PERIODIC_PARTY_DAMAGE",
	"CHAT_MSG_SPELL_PERIODIC_FRIENDLYPLAYER_BUFFS", "CHAT_MSG_SPELL_PERIODIC_FRIENDLYPLAYER_DAMAGE",
	"CHAT_MSG_SPELL_PERIODIC_HOSTILEPLAYER_BUFFS", "CHAT_MSG_SPELL_PERIODIC_HOSTILEPLAYER_DAMAGE",
	"CHAT_MSG_SPELL_AURA_GONE_PARTY", "CHAT_MSG_SPELL_AURA_GONE_OTHER",
	"CHAT_MSG_SPELL_CREATURE_VS_PARTY_DAMAGE", "CHAT_MSG_SPELL_CREATURE_VS_CREATURE_DAMAGE",
	-- who is hitting an agent (melee and deaths)
	"CHAT_MSG_COMBAT_CREATURE_VS_PARTY_HITS", "CHAT_MSG_COMBAT_CREATURE_VS_PARTY_MISSES",
	"CHAT_MSG_COMBAT_CREATURE_VS_CREATURE_HITS", "CHAT_MSG_COMBAT_CREATURE_VS_CREATURE_MISSES",
	"CHAT_MSG_COMBAT_HOSTILEPLAYER_HITS", "CHAT_MSG_COMBAT_HOSTILEPLAYER_MISSES",
	"CHAT_MSG_COMBAT_HOSTILE_DEATH", "CHAT_MSG_COMBAT_FRIENDLY_DEATH",
}

local ev = CreateFrame("Frame")
ev:RegisterEvent("ADDON_LOADED")
ev:RegisterEvent("CHAT_MSG_ADDON")
ev:RegisterEvent("CHAT_MSG_SYSTEM")
for _, e in ipairs(LOG_EVENTS) do ev:RegisterEvent(e) end
ev:SetScript("OnEvent", function()
	if event == "ADDON_LOADED" then
		if arg1 ~= "AgentCam" then return end
		AgentCamDB = AgentCamDB or {}
		AgentCamDB.obs = AgentCamDB.obs or {}
		odb = AgentCamDB.obs
		odb.icons = odb.icons or {}
		Build()
		HookEscape()
		if odb.shown == nil then odb.shown = true end -- on by default, docked to the AgentCam panel
		if Visible() then Dock() panel:Show() end
	elseif not odb then
		return
	elseif event == "CHAT_MSG_ADDON" then
		if arg1 == PREFIX and arg2 then OnRecord(arg2) end
	elseif event == "CHAT_MSG_SYSTEM" then
		-- the probe's fallback channel: a system line "[WOWOBS] <record>"
		local _, _, rec = string.find(arg1 or "", "^%[WOWOBS%]%s*(.+)$")
		if rec then OnRecord(rec) end
	elseif arg1 then
		OnLogLine(arg1)
	end
end)

local elapsed = 0
ev:SetScript("OnUpdate", function()
	elapsed = elapsed + arg1
	if elapsed < 0.2 then return end
	elapsed = 0
	escapeClose = nil
	if not panel then return end
	if Visible() then
		Dock()
		if not panel:IsShown() and not FullScreenUp() then panel:Show() end
	elseif panel:IsShown() then
		panel:Hide()
	end
	Refresh()
end)

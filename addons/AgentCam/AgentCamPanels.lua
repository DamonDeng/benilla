-- AgentCamPanels: while AgentCam watches an agent (.watch), the stock quest log, character sheet,
-- spellbook, reputation and skills panes show the agent's data instead of the spectator's. The
-- 1.12 API those panes read is answered from the server's records (OBS_SERVER_SHEET.md: E gear,
-- ST stats, Q / QO quests, K spells, R reputation, SK skills, TL talent points); every call passes
-- straight through when not watching. The panes' actions (abandon, share, track a quest, pick up
-- or use an item, cast or pick up a spell, abandon a skill, war or inactive on a faction) do
-- nothing while watching: they would act on the spectator's own character.
-- The quest-log answers hold only while the quest log is open; the other panes' hold for every
-- caller while watching. Lua 5.0 (1.12): no '#', arg for varargs.

local BOOK = "spell" -- BOOKTYPE_SPELL
local RACES = { "人类", "兽人", "矮人", "暗夜精灵", "亡灵", "牛头人", "侏儒", "巨魔" }
local RACE_TOKENS = { "Human", "Orc", "Dwarf", "NightElf", "Scourge", "Tauren", "Gnome", "Troll" }
local CLASSES = {
	WARRIOR = "战士", PALADIN = "圣骑士", HUNTER = "猎人", ROGUE = "潜行者", PRIEST = "牧师",
	SHAMAN = "萨满祭司", MAGE = "法师", WARLOCK = "术士", DRUID = "德鲁伊",
}
-- reputation ranks: the lower bound of each, hated to exalted, and the top of exalted
local REP_FLOOR = { -42000, -6000, -3000, 0, 3000, 9000, 21000, 42000, 43000 }
local QUALITY_HEX = { [0] = "9d9d9d", [1] = "ffffff", [2] = "1eff00", [3] = "0070dd", [4] = "a335ee", [5] = "ff8000" }

local orig = {} -- the replaced globals, by name
local watchingName -- the agent while watching, else nil
local questSel, factionSel, skillSel = 0, 0, 0

local function Zh(n) return AgentCam_Zh and AgentCam_Zh(n) or n end
local function Num(s) return tonumber(s or "") or 0 end
local function Split(s, sep)
	local t, start = {}, 1
	if not s or s == "" then return t end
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

-- The watched agent's record, or nil when not watching.
local function O()
	if not watchingName then return nil end
	return AgentCamObs_Get and AgentCamObs_Get(watchingName)
end
local function Sheet()
	local o = O()
	return o and o.sheet or {}
end

function AgentCam_Watching()
	return watchingName ~= nil
end

------------------------------------------------------------------------------- records

local parts = {}
local function Parts(key, part, items)
	local _, _, i, n = string.find(part or "", "^(%d+)/(%d+)$")
	i, n = tonumber(i) or 1, tonumber(n) or 1
	if i == 1 then parts[key] = {} end
	local acc = parts[key] or {}
	parts[key] = acc
	for _, item in ipairs(Split(items, ",")) do table.insert(acc, Split(item, ":")) end
	if i < n then return nil end
	parts[key] = nil
	return acc
end

local function SheetOf(o)
	o.sheet = o.sheet or { gear = {}, bags = {}, layout = {}, quests = {}, objectives = {}, talents = {}, t = {} }
	return o.sheet
end

local function Register()
	if not AgentCamObs_AddHandler then return end
	-- ST;name;race;str:agi:sta:int:spi;base...;armor:baseArmor;holy:fire:nature:frost:shadow:arcane;
	--    apBase:apMod;rapBase:rapMod;mhMin:mhMax:mhSpeed:ohMin:ohMax:ohSpeed;rMin:rMax:rSpeed;
	--    mhSkill:ohSkill:rSkill:defense
	AgentCamObs_AddHandler("ST", function(f, o)
		local n = function(i) local t = {} for _, v in ipairs(Split(f[i], ":")) do table.insert(t, Num(v)) end return t end
		SheetOf(o).stats = {
			race = Num(f[3]), stat = n(4), base = n(5), armor = n(6), resist = n(7), ap = n(8), rap = n(9),
			melee = n(10), ranged = n(11), skill = n(12),
		}
		SheetOf(o).t.stats = GetTime()
	end)
	-- R;name;i/n;factionId:standing:flags,...  (flags: w at war, i inactive)
	AgentCamObs_AddHandler("R", function(f, o)
		local list = Parts("R" .. f[2], f[3], f[4])
		if not list then return end
		local reps = {}
		for _, p in ipairs(list) do
			if Num(p[1]) > 0 then
				table.insert(reps, { id = Num(p[1]), value = Num(p[2]), flags = p[3] or "" })
			end
		end
		SheetOf(o).reps = reps
		SheetOf(o).t.reps = GetTime()
	end)
	-- SK;name;i/n;skillLineId:value:max:bonus,...
	AgentCamObs_AddHandler("SK", function(f, o)
		local list = Parts("SK" .. f[2], f[3], f[4])
		if not list then return end
		local skills = {}
		for _, p in ipairs(list) do
			if Num(p[1]) > 0 then
				table.insert(skills, { id = Num(p[1]), value = Num(p[2]), max = Num(p[3]), bonus = Num(p[4]) })
			end
		end
		SheetOf(o).skills = skills
		SheetOf(o).t.skills = GetTime()
	end)
end

------------------------------------------------------------------------------- lists the panes page

-- The quest log, as the stock log groups it: a header per zone (dungeon quests under the
-- dungeon), zones by name, quests by level then title. A quest's zone and tag are the Q record's
-- own fields when the server sends them; else the zone is where pfQuest's database puts the
-- quest's giver, and the quest stays untagged.
local diagShown -- the one malformed-row report has been printed
local QUEST_TAGS = { Dungeon = "地下城", Raid = "团队", Elite = "精英", PvP = "PvP" }

local function PfZone(id)
	local db = pfDB
	local qd = db and db.quests and db.quests.data and db.quests.data[id]
	local start = qd and qd.start
	if not start then return nil end
	local zone
	if start.U and start.U[1] then
		local u = db.units and db.units.data and db.units.data[start.U[1]]
		zone = u and u.coords and u.coords[1] and u.coords[1][3]
	elseif start.O and start.O[1] then
		local o = db.objects and db.objects.data and db.objects.data[start.O[1]]
		zone = o and o.coords and o.coords[1] and o.coords[1][3]
	end
	return zone and db.zones and db.zones.loc and db.zones.loc[zone]
end

local function Quests()
	local sh = Sheet()
	local quests = sh.quests or {}
	if sh.questRows and sh.questRowsFrom == quests then return sh.questRows end
	local groups, order = {}, {}
	for _, q in ipairs(quests) do
		local zone = (q.zone and q.zone ~= "" and q.zone) or PfZone(q.id) or "其他"
		zone = Zh(zone)
		if not groups[zone] then
			groups[zone] = {}
			table.insert(order, zone)
		end
		table.insert(groups[zone], q)
	end
	table.sort(order)
	local rows = {}
	for _, zone in ipairs(order) do
		table.insert(rows, { header = true, name = zone })
		table.sort(groups[zone], function(a, b)
			if a.level ~= b.level then return a.level < b.level end
			return Zh(a.title) < Zh(b.title)
		end)
		for _, q in ipairs(groups[zone]) do table.insert(rows, { quest = q }) end
	end
	sh.questRows, sh.questRowsFrom = rows, quests
	return rows
end

-- An objective's name in Chinese: "Kobold Vermin slain" is the creature's name and 已杀死.
local function ObjZh(text)
	local _, _, who = string.find(text or "", "^(.+) slain$")
	if who then return Zh(who) .. " 已杀死" end
	return Zh(text)
end

-- The quest at a log index, nil on a header or out of range.
local function QuestAt(i)
	local r = Quests()[i or 0]
	return r and r.quest
end

-- The reputation list: each parent faction a header, its children under it; parents by name.
local function Reps()
	local sh = Sheet()
	if sh.repRows and sh.repRowsFrom == sh.reps then return sh.repRows end
	local groups, order, top = {}, {}, {}
	for _, r in ipairs(sh.reps or {}) do
		local f = AgentCam_Factions and AgentCam_Factions[r.id]
		local parent = f and f[2] or 0
		if parent ~= 0 then
			if not groups[parent] then
				groups[parent] = {}
				table.insert(order, parent)
			end
			table.insert(groups[parent], r)
		else
			table.insert(top, r)
		end
	end
	local function Name(id) local f = AgentCam_Factions and AgentCam_Factions[id] return f and f[1] or ("阵营 #" .. id) end
	table.sort(order, function(a, b) return Name(a) < Name(b) end)
	local rows = {}
	for _, p in ipairs(order) do
		table.insert(rows, { header = true, name = Zh(Name(p)) })
		table.sort(groups[p], function(a, b) return Name(a.id) < Name(b.id) end)
		for _, r in ipairs(groups[p]) do table.insert(rows, { rep = r, name = Zh(Name(r.id)) }) end
	end
	if table.getn(top) > 0 then
		table.insert(rows, { header = true, name = "其他" })
		for _, r in ipairs(top) do table.insert(rows, { rep = r, name = Zh(Name(r.id)) }) end
	end
	sh.repRows, sh.repRowsFrom = rows, sh.reps
	return rows
end

-- The skills list: a header per category in display order, its skills under it by name.
local function Skills()
	local sh = Sheet()
	if sh.skillRows and sh.skillRowsFrom == sh.skills then return sh.skillRows end
	local groups, order = {}, {}
	for _, s in ipairs(sh.skills or {}) do
		local line = AgentCam_SkillLines and AgentCam_SkillLines[s.id]
		local cat = line and line[2] or 0
		if cat ~= 12 then -- "Not Displayed"
			if not groups[cat] then
				groups[cat] = {}
				table.insert(order, cat)
			end
			table.insert(groups[cat], { s = s, name = Zh(line and line[1] or ("技能 #" .. s.id)) })
		end
	end
	local function Order(c) local t = AgentCam_SkillCategories and AgentCam_SkillCategories[c] return t and t[2] or 99 end
	table.sort(order, function(a, b) return Order(a) < Order(b) end)
	local rows = {}
	for _, c in ipairs(order) do
		local t = AgentCam_SkillCategories and AgentCam_SkillCategories[c]
		table.insert(rows, { header = true, name = Zh(t and t[1] or "其他") })
		table.sort(groups[c], function(a, b) return a.name < b.name end)
		for _, g in ipairs(groups[c]) do table.insert(rows, { skill = g.s, name = g.name }) end
	end
	sh.skillRows, sh.skillRowsFrom = rows, sh.skills
	return rows
end

-- The spellbook: the K spells grouped by tab (the spell's skill line), tabs in first-seen order.
local function Book()
	local o = O()
	local list = o and ((o.book and table.getn(o.book) > 0) and o.book or o.known) or {}
	if o and o.bookTabs and o.bookTabsFrom == list then return o.bookTabs end
	local tabs, byId = {}, {}
	for _, e in ipairs(list) do
		local row = e.id and AgentCam_SpellById and AgentCam_SpellById[e.id]
		local tabId = row and row[5] or 0
		if not byId[tabId] then
			byId[tabId] = { id = tabId, spells = {} }
			table.insert(tabs, byId[tabId])
		end
		table.insert(byId[tabId].spells, e)
	end
	local flat, offset = {}, 0
	for _, t in ipairs(tabs) do
		t.offset = offset
		for _, e in ipairs(t.spells) do table.insert(flat, e) end
		offset = offset + table.getn(t.spells)
	end
	local book = { tabs = tabs, flat = flat }
	if o then o.bookTabs, o.bookTabsFrom = book, list end
	return book
end

local function SpellName(e)
	local o = O()
	local name = e.spell or (e.id and o and o.names and o.names[e.id])
	if not name then
		local row = e.id and AgentCam_SpellById and AgentCam_SpellById[e.id]
		name = row and row[1]
	end
	return name
end

------------------------------------------------------------------------------- items

local function Gear(slot) return (Sheet().gear or {})[slot] end

local function ItemLink(it)
	local name, _, quality = GetItemInfo(it.id)
	local hex = QUALITY_HEX[quality or 1] or "ffffff"
	return "|cff" .. hex .. "|Hitem:" .. it.id .. ":0:" .. (it.suffix or 0) .. ":0|h[" .. Zh(name or ("物品 #" .. it.id)) .. "]|h|r"
end

------------------------------------------------------------------------------- the replacements

-- Each entry replaces a global with fn(orig, ...) while watching; `when` (optional) decides per call.
local R = {}

-- quest log
R.GetNumQuestLogEntries = function()
	return table.getn(Quests()), table.getn(Sheet().quests or {})
end
-- The level leads the title, "[12] Title"; the tag is the stock "(Dungeon)" slot.
R.GetQuestLogTitle = function(_, i)
	local r = Quests()[i or 0]
	if not r then return nil end
	if r.header then return r.name, 0, nil, 1, nil, nil end
	local q = r.quest
	if not q then
		-- a row neither header nor quest: answered as out of range; the first one is reported
		if not diagShown and DEFAULT_CHAT_FRAME then
			diagShown = true
			local keys = {}
			if type(r) == "table" then for k in pairs(r) do table.insert(keys, tostring(k)) end end
			DEFAULT_CHAT_FRAME:AddMessage("AgentCam 诊断: GetQuestLogTitle(" .. tostring(i) .. " " .. type(i) ..
				") 行=" .. type(r) .. " {" .. table.concat(keys, ",") .. "} 共 " .. table.getn(Quests()) .. " 行")
		end
		return nil, 0, nil, nil, nil, nil
	end
	local tag = q.tag and q.tag ~= "" and (QUEST_TAGS[q.tag] or Zh(q.tag)) or nil
	return "[" .. q.level .. "] " .. Zh(q.title), q.level, tag, nil, nil,
		(q.status == "c" and 1) or (q.status == "f" and -1) or nil
end
-- A quest's colour is its level against the watched agent's, not the spectator's: the stock
-- GetDifficultyColor reads UnitLevel("player"), so the level it is given is shifted by the gap.
R.GetDifficultyColor = function(o, level)
	local agent = O() and tonumber(O().level)
	if agent and agent > 0 and level then level = level - agent + UnitLevel("player") end
	return o(level)
end
R.GetQuestLogSelection = function() return questSel end
R.SelectQuestLogEntry = function(_, i) questSel = i or 0 end
R.GetNumQuestLeaderBoards = function(_, i)
	local q = QuestAt(i or questSel)
	return q and table.getn((Sheet().objectives or {})[q.id] or {}) or 0
end
R.GetQuestLogLeaderBoard = function(_, j, i)
	local q = QuestAt(i or questSel)
	local ob = q and ((Sheet().objectives or {})[q.id] or {})[j]
	if not ob then return nil end
	local text = ObjZh(ob.text) .. (ob.need > 0 and (": " .. ob.have .. "/" .. ob.need) or "")
	return text, "item", (ob.need > 0 and ob.have >= ob.need) and 1 or nil
end
R.GetQuestLogQuestText = function()
	local q = QuestAt(questSel)
	if not q then return "", "" end
	local lines = {}
	for _, ob in ipairs((Sheet().objectives or {})[q.id] or {}) do
		table.insert(lines, ObjZh(ob.text) .. (ob.need > 0 and (": " .. ob.have .. "/" .. ob.need) or ""))
	end
	return "（观察中：服务端不发任务描述）", table.concat(lines, "\n")
end
R.IsCurrentQuestFailed = function() local q = QuestAt(questSel) return q and q.status == "f" or nil end
R.GetQuestLogIndexByName = function(_, name)
	for i, r in ipairs(Quests()) do
		local q = r.quest
		if q and (Zh(q.title) == name or q.title == name) then return i end
	end
end
for _, k in ipairs({ "IsQuestWatched", "GetQuestLogPushable", "GetQuestLogTimeLeft", "GetQuestLogItemLink",
	"GetQuestLogRewardSpell", "GetQuestLogRewardInfo", "GetQuestLogChoiceInfo", "GetQuestIndexForWatch" }) do
	R[k] = function() return nil end
end
for _, k in ipairs({ "GetNumQuestWatches", "GetQuestLogRequiredMoney", "GetNumQuestLogChoices",
	"GetNumQuestLogRewards", "GetQuestLogRewardMoney" }) do
	R[k] = function() return 0 end
end
for _, k in ipairs({ "ExpandQuestHeader", "CollapseQuestHeader", "AbandonQuest", "SetAbandonQuest",
	"QuestLogPushQuest", "AddQuestWatch", "RemoveQuestWatch" }) do
	R[k] = function() end
end
-- The quest-log entries apply only while the quest log is open: other addons (pfQuest's map
-- nodes and tracker) poll these every second and must keep reading the body's own quests.
local function QuestLogOpen() return QuestLogFrame and QuestLogFrame:IsVisible() end
for k, fn in pairs(R) do
	if type(fn) == "function" then R[k] = { when = QuestLogOpen, fn = fn } end
end

-- character sheet: the "player" unit's gear and stats (other units pass through)
local function Player(unit) return unit == "player" end
R.GetInventoryItemLink = { when = Player, fn = function(_, _, slot) local it = Gear(slot) return it and ItemLink(it) end }
R.GetInventoryItemTexture = { when = function(u, slot) return Player(u) and slot and slot <= 19 end,
	fn = function(_, _, slot) local it = Gear(slot) if not it then return nil end local _, _, _, _, _, _, _, _, tex = GetItemInfo(it.id) return AgentCam_ItemTexture(it, tex) end }
R.GetInventoryItemCount = { when = Player, fn = function(_, _, slot) return Gear(slot) and 1 or 0 end }
R.GetInventoryItemQuality = { when = Player, fn = function(_, _, slot) local it = Gear(slot) if not it then return nil end local _, _, q = GetItemInfo(it.id) return q end }
R.GetInventoryItemBroken = { when = Player, fn = function(_, _, slot) local it = Gear(slot) return it and it.durMax > 0 and it.dur == 0 and 1 or nil end }
R.GetInventoryItemCooldown = { when = Player, fn = function() return 0, 0, 0 end }
R.PickupInventoryItem = function() end
R.UseInventoryItem = function() end

local function St() return Sheet().stats end
R.UnitStat = { when = Player, fn = function(_, _, i)
	local s = St()
	if not s then return 0, 0, 0, 0 end
	local cur, base = s.stat[i] or 0, s.base[i] or 0
	return base, cur, math.max(0, cur - base), math.min(0, cur - base)
end }
R.UnitArmor = { when = Player, fn = function()
	local s = St()
	if not s then return 0, 0, 0, 0, 0 end
	local cur, base = s.armor[1] or 0, s.armor[2] or 0
	return base, cur, cur, math.max(0, cur - base), math.min(0, cur - base)
end }
R.UnitResistance = { when = Player, fn = function(_, _, school)
	local s = St()
	local v = s and school and school >= 1 and (s.resist[school] or 0) or 0
	if school == 0 then return R.UnitArmor.fn() end
	return v, v, 0, 0
end }
R.UnitAttackPower = { when = Player, fn = function() local s = St() if not s then return 0, 0, 0 end return s.ap[1] or 0, s.ap[2] or 0, 0 end }
R.UnitRangedAttackPower = { when = Player, fn = function() local s = St() if not s then return 0, 0, 0 end return s.rap[1] or 0, s.rap[2] or 0, 0 end }
R.UnitDamage = { when = Player, fn = function()
	local m = St() and St().melee or {}
	return m[1] or 0, m[2] or 0, m[4] or 0, m[5] or 0, 0, 0, 1
end }
R.UnitAttackSpeed = { when = Player, fn = function()
	local m = St() and St().melee or {}
	return (m[3] or 0) / 1000, (m[6] and m[6] > 0) and m[6] / 1000 or nil
end }
R.UnitRangedDamage = { when = Player, fn = function()
	local r = St() and St().ranged or {}
	return (r[3] or 0) / 1000, r[1] or 0, r[2] or 0, 0, 0, 1
end }
R.UnitAttackBothHands = { when = Player, fn = function() local k = St() and St().skill or {} return k[1] or 0, 0, k[2] or 0, 0 end }
R.UnitRangedAttack = { when = Player, fn = function() local k = St() and St().skill or {} return k[3] or 0, 0 end }
R.UnitDefense = { when = Player, fn = function() local k = St() and St().skill or {} return k[4] or 0, 0 end }
R.UnitCharacterPoints = { when = Player, fn = function() return Sheet().free or 0, 0 end }

-- spellbook
local function Spells(book) return book == BOOK or book == "BOOKTYPE_SPELL" end
R.GetNumSpellTabs = function() return table.getn(Book().tabs) end
R.GetSpellTabInfo = function(_, t)
	local tab = Book().tabs[t or 0]
	if not tab then return nil end
	local line = AgentCam_SkillLines and AgentCam_SkillLines[tab.id]
	local first = tab.spells[1]
	local icon = line and line[3] ~= "" and line[3] ~= "Temp" and ("Interface\\Icons\\" .. line[3])
		or (first and AgentCamObs_Icon and AgentCamObs_Icon(first.icon, SpellName(first)))
	return Zh(line and line[1] or "通用"), icon, tab.offset, table.getn(tab.spells)
end
R.GetSpellName = { when = function(_, book) return Spells(book) end, fn = function(_, id)
	local e = Book().flat[id or 0]
	if not e then return nil end
	return Zh(SpellName(e) or ("法术 #" .. (e.id or "?"))), e.rank and ("等级 " .. e.rank) or ""
end }
R.GetSpellTexture = { when = function(_, book) return Spells(book) end, fn = function(_, id)
	local e = Book().flat[id or 0]
	return e and AgentCamObs_Icon and AgentCamObs_Icon(e.icon, SpellName(e)) or nil
end }
R.IsSpellPassive = { when = function(_, book) return Spells(book) end, fn = function() return nil end }
R.IsCurrentCast = { when = function(_, book) return Spells(book) end, fn = function(_, id)
	local e, o = Book().flat[id or 0], O()
	local c = o and o.casting
	return e and c and (c.id == e.id or (c.spell and c.spell == SpellName(e))) and 1 or nil
end }
R.GetSpellCooldown = { when = function(_, book) return Spells(book) end, fn = function(_, id)
	local e, o = Book().flat[id or 0], O()
	if not e or not o then return 0, 0, 0 end
	local now, best = GetTime(), nil
	for cid, cd in pairs(o.cds or {}) do
		if (cid == e.id or (cd.spell and cd.spell == SpellName(e))) and cd.start + cd.dur > now then best = cd end
	end
	local row = e.id and AgentCam_SpellById and AgentCam_SpellById[e.id]
	local g = o.gcd
	if g and row and row[3] > 0 and g.start + g.dur > now and (not best or g.start + g.dur > best.start + best.dur) then best = g end
	if best then return best.start, best.dur, 1 end
	return 0, 0, 1
end }
R.HasPetSpells = function() return nil end
R.CastSpell = { when = function(_, book) return Spells(book) end, fn = function() end }
R.PickupSpell = { when = function(_, book) return Spells(book) end, fn = function() end }

-- reputation
R.GetNumFactions = function() return table.getn(Reps()) end
R.GetFactionInfo = function(_, i)
	local row = Reps()[i or 0]
	if not row then return nil end
	if row.header then return row.name, "", 4, 0, 1, 0, nil, nil, 1, nil end
	local v, rank = row.rep.value, 1
	for k = 1, 8 do if v >= REP_FLOOR[k] then rank = k end end
	local war = string.find(row.rep.flags, "w", 1, true) and 1 or nil
	return row.name, "", rank, REP_FLOOR[rank], REP_FLOOR[rank + 1], v, war, nil, nil, nil
end
R.IsFactionInactive = function(_, i)
	local row = Reps()[i or 0]
	return row and row.rep and string.find(row.rep.flags, "i", 1, true) and 1 or nil
end
R.GetSelectedFaction = function() return factionSel end
R.SetSelectedFaction = function(_, i) factionSel = i or 0 end
for _, k in ipairs({ "ExpandFactionHeader", "CollapseFactionHeader", "FactionToggleAtWar",
	"SetFactionInactive", "SetFactionActive" }) do
	R[k] = function() end
end

-- skills
R.GetNumSkillLines = function() return table.getn(Skills()) end
R.GetSkillLineInfo = function(_, i)
	local row = Skills()[i or 0]
	if not row then return nil end
	-- stepCost and rankCost nil: a number there, even 0, makes the pane offer to learn the skill
	if row.header then return row.name, 1, 1, 0, 0, 0, 0, nil, nil, nil, 0, 0, "" end
	local s = row.skill
	return row.name, nil, nil, s.value, 0, s.bonus, s.max, nil, nil, nil, 0, 0, ""
end
-- the stock skill pane reads its detail bar from the selection: the first skill until one is clicked
R.GetSelectedSkill = function()
	if skillSel == 0 then
		for i, row in ipairs(Skills()) do if not row.header then return i end end
	end
	return skillSel
end
R.SetSelectedSkill = function(_, i) skillSel = i or 0 end
for _, k in ipairs({ "ExpandSkillHeader", "CollapseSkillHeader", "AbandonSkill" }) do R[k] = function() end end

-- GameTooltip methods the panes call: an item or spell of the agent's, drawn from the records
local tipOrig = {}
local TIP = {}
TIP.SetInventoryItem = function(tt, unit, slot)
	if not Player(unit) or not slot or slot > 19 then return nil end
	local it = Gear(slot)
	if not it then return true, nil, nil end -- handled: an empty slot
	tt:SetHyperlink("item:" .. it.id .. ":0:" .. (it.suffix or 0) .. ":0")
	if it.durMax > 0 then tt:AddLine("耐久度 " .. it.dur .. " / " .. it.durMax, 1, 1, 1) end
	if AgentCam_ZhTooltip then AgentCam_ZhTooltip(tt) end
	return true, 1, nil, 0
end
TIP.SetSpell = function(tt, id, book)
	if not Spells(book) then return nil end
	local e = Book().flat[id or 0]
	if not e then return true end
	tt:SetText(Zh(SpellName(e) or "?"), 1, 1, 1)
	if e.rank then tt:AddLine("等级 " .. e.rank, 0.6, 0.6, 0.6) end
	tt:AddLine("观察中：这是 " .. watchingName .. " 的技能", 0.5, 0.8, 1)
	tt:Show()
	return true
end

------------------------------------------------------------------------------- install

local function Install()
	for name, r in pairs(R) do
		local o = getglobal(name)
		if o then
			orig[name] = o
			local fn = type(r) == "table" and r.fn or r
			local when = type(r) == "table" and r.when or nil
			setglobal(name, function(...)
				if watchingName and (not when or when(unpack(arg))) then
					return fn(o, unpack(arg))
				end
				return o(unpack(arg))
			end)
		end
	end
	for name, f in pairs(TIP) do
		-- copied into the body's own locals: the closure must not depend on the loop variable
		local o, fn = GameTooltip[name], f
		if o then
			tipOrig[name] = o
			GameTooltip[name] = function(tt, a, b)
				if watchingName then
					local r1, r2, r3, r4 = fn(tt, a, b)
					if r1 then return r2, r3, r4 end
				end
				return o(tt, a, b)
			end
		end
	end
	-- the character sheet's name and level line, which read UnitPVPName / UnitLevel / UnitRace /
	-- UnitClass of "player": written over after the stock code runs
	for _, fname in ipairs({ "PaperDollFrame_SetLevel", "CharacterFrame_OnShow" }) do
		local o = getglobal(fname)
		if o then
			setglobal(fname, function(...)
				o(unpack(arg))
				if watchingName then AgentCam_PanelsHeader() end
			end)
		end
	end
end

function AgentCam_PanelsHeader()
	if not watchingName then return end
	local o = O()
	if CharacterNameText then CharacterNameText:SetText(watchingName) end
	if CharacterLevelText then
		local st = Sheet().stats
		local race = st and RACES[st.race] or ""
		local class = o and o.class and (CLASSES[o.class] or o.class) or ""
		local level = o and o.level or "?"
		CharacterLevelText:SetText(level .. " 级 " .. race .. " " .. class .. "（观察中）")
	end
end

-- Redraw whichever pane is open, with the same calls the panes make on their own events.
local function RunAs(frame, fn)
	local saved = this
	this = frame
	fn()
	this = saved
end
local SLOT_BUTTONS = { "Head", "Neck", "Shoulder", "Back", "Chest", "Shirt", "Tabard", "Wrist", "Hands",
	"Waist", "Legs", "Feet", "Finger0", "Finger1", "Trinket0", "Trinket1", "MainHand", "SecondaryHand", "Ranged" }
-- The quest log's own labels, in Chinese while watching: frame name, the Chinese text, and the
-- GlobalStrings key the stock XML set it from, which puts it back when watching stops.
local QUEST_CHROME = {
	{ "QuestLogTitleText", nil, "QUEST_LOG" },
	{ "QuestLogFrameAbandonButton", "放弃", "ABANDON_QUEST" },
	{ "QuestFramePushQuestButton", "共享", "SHARE_QUEST" },
	{ "QuestLogFrameCancelButton", "关闭", "CLOSE" },
	{ "QuestLogDescriptionTitle", "描述", "QUEST_DESCRIPTION" },
	{ "QuestLogRewardTitleText", "奖励", "QUEST_REWARDS" },
}
local function QuestChrome()
	for _, c in ipairs(QUEST_CHROME) do
		local f = getglobal(c[1])
		if f and f.SetText then
			if watchingName then
				f:SetText(c[2] or (watchingName .. " 的任务日志（观察中）"))
			elseif getglobal(c[3]) then
				f:SetText(getglobal(c[3]))
			end
		end
	end
end

local function Refresh()
	if QuestLogFrame and QuestLogFrame:IsVisible() and QuestLog_Update then
		QuestLog_Update()
	end
	QuestChrome() -- also when the log is shut, so a stop restores the labels it will open with
	if PaperDollFrame and PaperDollFrame:IsVisible() then
		if PaperDollItemSlotButton_Update then
			for _, s in ipairs(SLOT_BUTTONS) do
				local b = getglobal("Character" .. s .. "Slot")
				if b then RunAs(b, PaperDollItemSlotButton_Update) end
			end
		end
		if PaperDollFrame_SetLevel then PaperDollFrame_SetLevel() end
		if PaperDollFrame_SetStats then PaperDollFrame_SetStats() end
		if PaperDollFrame_SetResistances then PaperDollFrame_SetResistances() end
		if PaperDollFrame_SetArmor then PaperDollFrame_SetArmor() end
		if PaperDollFrame_SetDamage then PaperDollFrame_SetDamage() end
		if PaperDollFrame_SetAttackPower then PaperDollFrame_SetAttackPower() end
		if PaperDollFrame_SetAttackBothHands then PaperDollFrame_SetAttackBothHands() end
		if PaperDollFrame_SetRangedAttack then PaperDollFrame_SetRangedAttack() end
		if PaperDollFrame_SetRangedDamage then PaperDollFrame_SetRangedDamage() end
		if PaperDollFrame_SetRangedAttackPower then PaperDollFrame_SetRangedAttackPower() end
	end
	if CharacterFrame and CharacterFrame:IsVisible() then AgentCam_PanelsHeader() end
	-- the 3D model is the spectator's own body: hidden while watching
	if CharacterModelFrame then
		if watchingName then CharacterModelFrame:Hide() elseif PaperDollFrame and PaperDollFrame:IsVisible() then CharacterModelFrame:Show() end
	end
	if SpellBookFrame and SpellBookFrame:IsVisible() and SpellBookFrame_Update then SpellBookFrame_Update() end
	if ReputationFrame and ReputationFrame:IsVisible() and ReputationFrame_Update then ReputationFrame_Update() end
	if SkillFrame and SkillFrame:IsVisible() and SkillFrame_UpdateSkills then SkillFrame_UpdateSkills() end
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("ADDON_LOADED")
ev:SetScript("OnEvent", function()
	if arg1 ~= "AgentCam" then return end
	Register()
	Install()
end)

local elapsed, last = 0, nil
ev:SetScript("OnUpdate", function()
	elapsed = elapsed + arg1
	if elapsed < 1 then return end
	elapsed = 0
	local name = AgentCam_WatchedName and AgentCam_WatchedName() or nil
	if AgentCam_IsEnabled and not AgentCam_IsEnabled() then name = nil end
	watchingName = name
	if name ~= last then questSel, factionSel, skillSel = 0, 0, 0 end
	-- a pane that is open redraws every second while watching, and once when watching stops
	if name or last then Refresh() end
	last = name
end)

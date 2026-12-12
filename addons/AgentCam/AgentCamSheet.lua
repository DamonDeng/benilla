-- AgentCamSheet: the watched agent's gear, bags, quests and talents (/ac sheet, or the skill bar's
-- 详情 button). 1.12 shows no other player's bags, quest log or talents, so all of it comes from
-- the server's records (OBS_SERVER_SHEET.md): E gear, W money and bag layout, B bag items, Q
-- quests, QO a quest's objectives, TL talents. Items are named and drawn from the client's own
-- item cache, asked through a hidden tooltip when it misses; talents from the Talent.dbc tables in
-- AgentCamSpellIcons.lua. Read only. Lua 5.0 (1.12): no '#', this/event/arg1 globals.

local W, H = 360, 430
local PAD = 10
local ITEM = 30
local LINE = 14
local MAX_LINES = 120
local MAX_BAG = 100
local STALE = 120 -- seconds after which a tab says how old its data is

-- Inventory slot id -> its paper doll slot name (GetInventorySlotInfo), in the doll's order:
-- the left column, the right column, the weapons.
local SLOTS = {
	{ 1, "HeadSlot" }, { 2, "NeckSlot" }, { 3, "ShoulderSlot" }, { 15, "BackSlot" },
	{ 5, "ChestSlot" }, { 4, "ShirtSlot" }, { 19, "TabardSlot" }, { 9, "WristSlot" },
	{ 10, "HandsSlot" }, { 6, "WaistSlot" }, { 7, "LegsSlot" }, { 8, "FeetSlot" },
	{ 11, "Finger0Slot" }, { 12, "Finger1Slot" }, { 13, "Trinket0Slot" }, { 14, "Trinket1Slot" },
	{ 16, "MainHandSlot" }, { 17, "SecondaryHandSlot" }, { 18, "RangedSlot" },
}
local QUALITY = {
	[0] = { 0.62, 0.62, 0.62 }, [1] = { 1, 1, 1 }, [2] = { 0.12, 1, 0 }, [3] = { 0, 0.44, 0.87 },
	[4] = { 0.64, 0.21, 0.93 }, [5] = { 1, 0.5, 0 }, [6] = { 0.9, 0.8, 0.5 },
}
local QUEST_STATE = { c = "|cff20ff20完成|r", f = "|cffff2020失败|r" }
local TABS = { { "gear", "装备" }, { "bags", "背包" }, { "quests", "任务" }, { "talents", "天赋" } }

local frame, sdb
local tab = "gear"
local Paint

local function Print(m) DEFAULT_CHAT_FRAME:AddMessage("|cff33ff99AgentCam|r: " .. m) end
local function Num(s) return tonumber(s or "") or 0 end
local function Zh(n) return AgentCam_Zh and AgentCam_Zh(n) or n end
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

------------------------------------------------------------------------------- records

-- A multi-part list: `part` "i/n", `items` its comma list split by `:`. Returns the whole list of
-- parts when the last arrives, else nil; part 1 starts it over.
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

local function Sheet(o)
	o.sheet = o.sheet or { gear = {}, bags = {}, layout = {}, quests = {}, objectives = {}, talents = {}, t = {} }
	return o.sheet
end

local function Register()
	if not AgentCamObs_AddHandler then return end
	-- E;name;i/n;slot:itemId:suffixId:dur:durMax:displayId,...
	AgentCamObs_AddHandler("E", function(f, o)
		local list = Parts("E" .. f[2], f[3], f[4])
		if not list then return end
		local sh = Sheet(o)
		sh.gear = {}
		for _, p in ipairs(list) do
			local slot = Num(p[1])
			if slot > 0 and Num(p[2]) > 0 then
				sh.gear[slot] = { id = Num(p[2]), suffix = Num(p[3]), dur = Num(p[4]), durMax = Num(p[5]), display = Num(p[6]) }
			end
		end
		sh.t.gear = GetTime()
	end)
	-- W;name;money;size:bagItemId,...  (bag 0 the backpack first, then bags 1-4)
	AgentCamObs_AddHandler("W", function(f, o)
		local sh = Sheet(o)
		sh.money = Num(f[3])
		sh.layout = {}
		for i, p in ipairs(Split(f[4], ",")) do
			local q = Split(p, ":")
			sh.layout[i - 1] = { size = Num(q[1]), id = Num(q[2]) }
		end
		sh.t.wallet = GetTime()
	end)
	-- B;name;i/n;bag:slot:itemId:count:displayId,...
	AgentCamObs_AddHandler("B", function(f, o)
		local list = Parts("B" .. f[2], f[3], f[4])
		if not list then return end
		local sh = Sheet(o)
		sh.bags = {}
		for _, p in ipairs(list) do
			if Num(p[3]) > 0 then
				table.insert(sh.bags, { bag = Num(p[1]), slot = Num(p[2]), id = Num(p[3]), count = math.max(1, Num(p[4])), display = Num(p[5]) })
			end
		end
		table.sort(sh.bags, function(a, b) return a.bag < b.bag or (a.bag == b.bag and a.slot < b.slot) end)
		sh.t.bags = GetTime()
	end)
	-- Q;name;i/n;questId:level:status:title[:zone:tag],...  (status c complete, f failed, else in
	-- progress; zone the quest's zone or dungeon name, tag Dungeon / Raid / Elite / PvP, both optional)
	AgentCamObs_AddHandler("Q", function(f, o)
		local list = Parts("Q" .. f[2], f[3], f[4])
		if not list then return end
		local sh = Sheet(o)
		sh.quests = {}
		local keep = {}
		for _, p in ipairs(list) do
			local id = Num(p[1])
			if id > 0 then
				table.insert(sh.quests, { id = id, level = Num(p[2]), status = p[3] or "", title = p[4] or ("任务 #" .. id),
					zone = p[5], tag = p[6] })
				keep[id] = sh.objectives[id]
			end
		end
		sh.objectives = keep -- a quest gone from the log takes its objectives with it
		sh.t.quests = GetTime()
	end)
	-- QO;name;questId;i/n;have:need:text,...
	AgentCamObs_AddHandler("QO", function(f, o)
		local id = Num(f[3])
		local list = Parts("QO" .. f[2] .. id, f[4], f[5])
		if not list or id <= 0 then return end
		local sh = Sheet(o)
		local objs = {}
		for _, p in ipairs(list) do
			table.insert(objs, { have = Num(p[1]), need = Num(p[2]), text = p[3] or "" })
		end
		sh.objectives[id] = objs
	end)
	-- TL;name;i/n;free;total;talentId:rank,...  (talents with a rank only)
	AgentCamObs_AddHandler("TL", function(f, o)
		local list = Parts("TL" .. f[2], f[3], f[6])
		if not list then return end
		local sh = Sheet(o)
		sh.talents = {}
		for _, p in ipairs(list) do
			if Num(p[1]) > 0 and Num(p[2]) > 0 then sh.talents[Num(p[1])] = Num(p[2]) end
		end
		sh.free, sh.total = Num(f[4]), Num(f[5])
		sh.t.talents = GetTime()
	end)
end

------------------------------------------------------------------------------- items

-- An item's name, quality and texture from the client's item cache. A miss is asked once a while
-- through a hidden tooltip (setting a link queries the server, as the stock tooltip does) and
-- shows the next paint after the answer.
local asked = {}
local function Item(id)
	local name, _, quality, _, _, _, _, _, texture = GetItemInfo(id)
	if not name and (not asked[id] or GetTime() - asked[id] > 10) then
		asked[id] = GetTime()
		frame.scan:SetOwner(UIParent, "ANCHOR_NONE")
		frame.scan:SetHyperlink("item:" .. id .. ":0:0:0")
	end
	return name, quality, texture
end

-- An item's icon: the client's item cache, else its display id's icon from ItemDisplayInfo.dbc
-- (AgentCam_ItemIcons), so a real icon shows before the item query answers.
function AgentCam_ItemTexture(it, cached)
	if cached then return cached end
	local icon = it and it.display and AgentCam_ItemIcons and AgentCam_ItemIcons[it.display]
	return icon and ("Interface\\Icons\\" .. icon) or "Interface\\Icons\\INV_Misc_QuestionMark"
end

local function Link(it)
	return "item:" .. it.id .. ":0:" .. (it.suffix or 0) .. ":0"
end

local function ItemTip()
	if not this.item then return end
	GameTooltip:SetOwner(this, "ANCHOR_RIGHT")
	GameTooltip:SetHyperlink(Link(this.item))
	if this.item.durMax and this.item.durMax > 0 then
		GameTooltip:AddLine("耐久 " .. this.item.dur .. " / " .. this.item.durMax, 1, 1, 1)
	end
	GameTooltip:Show()
end

local function Money(c)
	c = c or 0
	local g, s, cu = math.floor(c / 10000), math.floor(math.mod(c, 10000) / 100), math.mod(c, 100)
	return "|cffffd700" .. g .. "金|r |cffc7c7cf" .. s .. "银|r |cffeda55f" .. cu .. "铜|r"
end

------------------------------------------------------------------------------- frame

local function ItemButton(parent, name)
	local b = CreateFrame("Button", name, parent)
	b:SetWidth(ITEM)
	b:SetHeight(ITEM)
	b.icon = b:CreateTexture(nil, "BACKGROUND")
	b.icon:SetAllPoints(b)
	b.border = b:CreateTexture(nil, "OVERLAY")
	b.border:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
	b.border:SetBlendMode("ADD")
	b.border:SetWidth(ITEM * 1.8)
	b.border:SetHeight(ITEM * 1.8)
	b.border:SetPoint("CENTER", b, "CENTER", 0, 0)
	b.count = b:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
	b.count:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", -1, 1)
	b:SetScript("OnEnter", ItemTip)
	b:SetScript("OnLeave", function() GameTooltip:Hide() end)
	return b
end

local function Build()
	frame = CreateFrame("Frame", "AgentCamSheet", UIParent)
	frame:SetWidth(W)
	frame:SetHeight(H)
	frame:SetFrameStrata("HIGH")
	frame:SetMovable(true)
	frame:EnableMouse(true)
	frame:RegisterForDrag("LeftButton")
	frame:SetScript("OnDragStart", function() this:StartMoving() end)
	frame:SetScript("OnDragStop", function()
		this:StopMovingOrSizing()
		local point, _, rel, x, y = this:GetPoint()
		sdb.pos = { point, rel, x, y }
	end)
	frame:SetBackdrop({
		bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
		edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 16,
		insets = { left = 4, right = 4, top = 4, bottom = 4 },
	})
	frame:SetBackdropColor(0, 0, 0, 0.9)
	frame.title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	frame.title:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD + 2, -PAD)
	local close = CreateFrame("Button", "AgentCamSheetClose", frame, "UIPanelCloseButton")
	close:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -2, -2)
	close:SetScript("OnClick", function() AgentCamSheet_Toggle("hide") end)
	table.insert(UISpecialFrames, "AgentCamSheet") -- Escape closes it

	frame.tabs = {}
	for i, t in ipairs(TABS) do
		local key = t[1]
		local b = CreateFrame("Button", "AgentCamSheetTab" .. i, frame, "UIPanelButtonTemplate")
		b:SetWidth(76)
		b:SetHeight(20)
		b:SetText(t[2])
		b:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD + (i - 1) * 82, -30)
		b:SetScript("OnClick", function() tab = key Paint() end)
		frame.tabs[key] = b
	end
	frame.status = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	frame.status:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", PAD + 2, PAD)
	frame.status:SetJustifyH("LEFT")

	-- gear: the doll's slots in two columns, each with the item's name and durability
	frame.gear = {}
	for i, s in ipairs(SLOTS) do
		local b = ItemButton(frame, "AgentCamSheetGear" .. i)
		local col, row = (i > 10) and 1 or 0, math.mod(i - 1, 10)
		b:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD + col * 172, -58 - row * (ITEM + 3))
		b.name = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		b.name:SetPoint("LEFT", b, "RIGHT", 4, 5)
		b.name:SetWidth(132)
		b.name:SetJustifyH("LEFT")
		b.dur = b:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
		b.dur:SetPoint("LEFT", b, "RIGHT", 4, -7)
		local _, empty = GetInventorySlotInfo(s[2])
		b.empty, b.slotId = empty, s[1]
		frame.gear[i] = b
	end

	-- bags: every item in bag order, ten to a row
	frame.bagHead = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	frame.bagHead:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD + 2, -58)
	frame.bag = {}
	for i = 1, MAX_BAG do
		local b = ItemButton(frame, "AgentCamSheetBag" .. i)
		b:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD + math.mod(i - 1, 10) * (ITEM + 4), -78 - math.floor((i - 1) / 10) * (ITEM + 4))
		frame.bag[i] = b
	end

	-- quests and talents: text lines in a scroll frame, each with an optional icon
	local sf = CreateFrame("ScrollFrame", "AgentCamSheetScroll", frame, "UIPanelScrollFrameTemplate")
	sf:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, -58)
	sf:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -30, 28)
	local body = CreateFrame("Frame", "AgentCamSheetBody", sf)
	body:SetWidth(W - 2 * PAD - 26)
	body:SetHeight(LINE)
	sf:SetScrollChild(body)
	frame.scroll, frame.body, frame.lines = sf, body, {}
	for i = 1, MAX_LINES do
		local l = {}
		l.icon = body:CreateTexture(nil, "ARTWORK")
		l.icon:SetWidth(LINE - 1)
		l.icon:SetHeight(LINE - 1)
		l.icon:SetPoint("TOPLEFT", body, "TOPLEFT", 0, -(i - 1) * LINE)
		l.text = body:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		l.text:SetJustifyH("LEFT")
		l.text:SetWidth(W - 2 * PAD - 46)
		frame.lines[i] = l
	end

	frame.scan = CreateFrame("GameTooltip", "AgentCamSheetScan", UIParent, "GameTooltipTemplate")
	frame:Hide()
end

------------------------------------------------------------------------------- paint

local function Who()
	local n = AgentCam_WatchedName and AgentCam_WatchedName()
	if not n and AgentCam_Watched then n = AgentCam_Watched() end
	return n
end

local function Age(t)
	if not t then return "|cff808080还没有数据（等服务端发送）|r" end
	local s = math.floor(GetTime() - t)
	if s < STALE then return "" end
	return "|cffff9900" .. s .. " 秒前的数据|r"
end

local function Lines(rows)
	local n = math.min(table.getn(rows), MAX_LINES)
	for i, l in ipairs(frame.lines) do
		local r = rows[i]
		if i <= n and r then
			l.text:ClearAllPoints()
			l.text:SetPoint("TOPLEFT", frame.body, "TOPLEFT", (r.indent or 0) + (r.icon and LINE + 2 or 0), -(i - 1) * LINE)
			l.text:SetText(r.text)
			l.text:Show()
			if r.icon then
				l.icon:ClearAllPoints()
				l.icon:SetPoint("TOPLEFT", frame.body, "TOPLEFT", r.indent or 0, -(i - 1) * LINE)
				l.icon:SetTexture(r.icon)
				l.icon:Show()
			else
				l.icon:Hide()
			end
		else
			l.text:Hide()
			l.icon:Hide()
		end
	end
	frame.body:SetHeight(math.max(LINE, n * LINE))
	-- a 1.12 scroll frame learns its child's new height only here: without it the bar stops at the
	-- first screenful
	frame.scroll:UpdateScrollChildRect()
end

local function PaintGear(sh)
	for _, b in ipairs(frame.gear) do
		local it = sh.gear[b.slotId]
		b.item = it
		if it then
			local name, quality, texture = Item(it.id)
			local c = QUALITY[quality or 1] or QUALITY[1]
			b.icon:SetTexture(AgentCam_ItemTexture(it, texture))
			b.border:SetVertexColor(c[1], c[2], c[3])
			if quality and quality >= 2 then b.border:Show() else b.border:Hide() end
			b.name:SetText((name and AgentCam_Zh and AgentCam_Zh(name)) or name or ("物品 #" .. it.id))
			b.name:SetTextColor(c[1], c[2], c[3])
			if it.durMax > 0 then
				b.dur:SetText("耐久 " .. it.dur .. "/" .. it.durMax)
				if it.dur * 5 <= it.durMax then b.dur:SetTextColor(1, 0.2, 0.2) else b.dur:SetTextColor(0.6, 0.6, 0.6) end
			else
				b.dur:SetText("")
			end
		else
			b.icon:SetTexture(b.empty)
			b.border:Hide()
			b.name:SetText("")
			b.dur:SetText("")
		end
	end
	return Age(sh.t.gear)
end

local function PaintBags(sh)
	local used, total = 0, 0
	for _, l in pairs(sh.layout) do total = total + l.size end
	for i, b in ipairs(frame.bag) do
		local it = sh.bags[i]
		b.item = it
		if it then
			used = used + 1
			local _, quality, texture = Item(it.id)
			local c = QUALITY[quality or 1] or QUALITY[1]
			b.icon:SetTexture(AgentCam_ItemTexture(it, texture))
			b.border:SetVertexColor(c[1], c[2], c[3])
			if quality and quality >= 2 then b.border:Show() else b.border:Hide() end
			b.count:SetText(it.count > 1 and it.count or "")
			b:Show()
		else
			b:Hide()
		end
	end
	frame.bagHead:SetText((sh.money and Money(sh.money) or "") ..
		(total > 0 and ("    已用 " .. used .. " / " .. total .. " 格") or ""))
	return Age(sh.t.bags)
end

local function PaintQuests(sh)
	local rows = {}
	for _, q in ipairs(sh.quests) do
		local state = QUEST_STATE[q.status]
		table.insert(rows, { text = "|cffffd100[" .. q.level .. "]|r " .. Zh(q.title) .. (state and (" " .. state) or "") })
		for _, ob in ipairs(sh.objectives[q.id] or {}) do
			local done = ob.need > 0 and ob.have >= ob.need
			table.insert(rows, { indent = 14, text = (done and "|cff20ff20" or "|cffc0c0c0") .. Zh(ob.text) ..
				(ob.need > 0 and (": " .. ob.have .. "/" .. ob.need) or "") .. "|r" })
		end
	end
	if table.getn(rows) == 0 and sh.t.quests then table.insert(rows, { text = "|cff808080任务日志是空的|r" }) end
	Lines(rows)
	return (sh.t.quests and ("共 " .. table.getn(sh.quests) .. " 个任务  ") or "") .. Age(sh.t.quests)
end

local function PaintTalents(sh)
	-- group the ranked talents by tab, tabs in the class's order, talents by row then column
	local byTab, order = {}, {}
	for id, rank in pairs(sh.talents) do
		local t = AgentCam_Talents and AgentCam_Talents[id]
		if t then
			local tabId = t[1]
			if not byTab[tabId] then
				byTab[tabId] = { points = 0, list = {} }
				table.insert(order, tabId)
			end
			byTab[tabId].points = byTab[tabId].points + rank
			table.insert(byTab[tabId].list, { row = t[2], col = t[3], max = t[4], name = t[5], icon = t[6], rank = rank })
		end
	end
	local function TabOrder(id)
		local tt = AgentCam_TalentTabs and AgentCam_TalentTabs[id]
		return tt and tt[4] or 99
	end
	table.sort(order, function(a, b) return TabOrder(a) < TabOrder(b) end)
	local rows = {}
	for _, tabId in ipairs(order) do
		local tt = AgentCam_TalentTabs and AgentCam_TalentTabs[tabId]
		local g = byTab[tabId]
		table.insert(rows, { icon = tt and tt[2] ~= "" and ("Interface\\Icons\\" .. tt[2]) or nil,
			text = "|cffffd100" .. (tt and Zh(tt[1]) or ("天赋页 #" .. tabId)) .. "  " .. g.points .. " 点|r" })
		table.sort(g.list, function(a, b) return a.row < b.row or (a.row == b.row and a.col < b.col) end)
		for _, t in ipairs(g.list) do
			table.insert(rows, { indent = 14, icon = t.icon ~= "" and ("Interface\\Icons\\" .. t.icon) or nil,
				text = Zh(t.name) .. "  " .. (t.rank >= t.max and "|cffffd100" or "|cff20ff20") .. t.rank .. "/" .. t.max .. "|r" })
		end
	end
	if table.getn(rows) == 0 and sh.t.talents then table.insert(rows, { text = "|cff808080没有点天赋|r" }) end
	Lines(rows)
	return (sh.t.talents and ("已用 " .. (sh.total or 0) .. " 点，剩余 " .. (sh.free or 0) .. " 点  ") or "") .. Age(sh.t.talents)
end

Paint = function()
	if not frame or not frame:IsShown() then return end
	local name = Who()
	local o = name and AgentCamObs_Get and AgentCamObs_Get(name)
	frame.title:SetText((name or "没有观察对象") .. " 的详情")
	local sh = o and o.sheet or { gear = {}, bags = {}, layout = {}, quests = {}, objectives = {}, talents = {}, t = {} }
	for key, b in pairs(frame.tabs) do
		if key == tab then b:LockHighlight() else b:UnlockHighlight() end
	end
	for _, b in ipairs(frame.gear) do if tab == "gear" then b:Show() else b:Hide() end end
	if tab == "bags" then frame.bagHead:Show() else
		frame.bagHead:Hide()
		for _, b in ipairs(frame.bag) do b:Hide() end
	end
	if tab == "quests" or tab == "talents" then frame.scroll:Show() else frame.scroll:Hide() end
	local status
	if tab == "gear" then status = PaintGear(sh)
	elseif tab == "bags" then status = PaintBags(sh)
	elseif tab == "quests" then status = PaintQuests(sh)
	else status = PaintTalents(sh) end
	frame.status:SetText(status or "")
end

function AgentCamSheet_Toggle(arg)
	if not frame then return end
	local low = string.lower(arg or "")
	for _, t in ipairs(TABS) do
		if low == t[1] then tab = t[1] low = "show" end
	end
	if low == "hide" or low == "off" or (low == "" and frame:IsShown()) then
		frame:Hide()
		return
	end
	if low == "reset" then sdb.pos = nil end
	frame:ClearAllPoints()
	local p = sdb.pos
	if p then frame:SetPoint(p[1], UIParent, p[2], p[3], p[4]) else frame:SetPoint("CENTER", UIParent, "CENTER", 0, 40) end
	frame:Show()
	Paint()
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("ADDON_LOADED")
ev:SetScript("OnEvent", function()
	if arg1 ~= "AgentCam" then return end
	AgentCamDB = AgentCamDB or {}
	AgentCamDB.sheet = AgentCamDB.sheet or {}
	sdb = AgentCamDB.sheet
	Build()
	Register()
end)

local elapsed = 0
ev:SetScript("OnUpdate", function()
	elapsed = elapsed + arg1
	if elapsed < 0.5 then return end
	elapsed = 0
	Paint()
end)

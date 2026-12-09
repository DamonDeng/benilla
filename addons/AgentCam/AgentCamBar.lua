-- AgentCamBar: the watched agent's skill bar (/ac bar). While AgentCam watches an agent, a bar at
-- the bottom of the screen shows its spells, from the server's K record (the whole spellbook) or,
-- until one comes, the spells seen from it (C / S / D, or the combat log). The spell being cast
-- lights up with its progress, a cooldown sweeps, a spell that went off flashes, a failed one
-- turns red. The player's own action bars are hidden while it shows and come back after.
-- Read only: clicking a button does nothing. Lua 5.0 (1.12): no '#', this/event/arg1 globals.

local SIZE = 36
local GAP = 4
local PER_ROW = 12
local MAX_BUTTONS = 48
local FLASH = 0.4 -- seconds a spell that went off stays lit
local FAILED = 1.5 -- seconds a failed one stays red
local QUESTION = "Interface\\Icons\\INV_Misc_QuestionMark"

-- The player's own bars, stock and pfUI; hidden while the bar shows. A frame the UI does not have
-- is skipped.
local OWN_BARS = {
	"MainMenuBar", "MultiBarBottomLeft", "MultiBarBottomRight", "MultiBarLeft", "MultiBarRight",
	"BonusActionBarFrame", "ShapeshiftBarFrame", "PetActionBarFrame",
	"pfActionBarMain", "pfActionBarPaging", "pfActionBarRight", "pfActionBarVertical",
	"pfActionBarLeft", "pfActionBarTop", "pfActionBarStanceBar1", "pfActionBarStanceBar2",
	"pfActionBarStanceBar3", "pfActionBarStanceBar4", "pfActionBarStances", "pfActionBarPet",
	"pfActionBarPageSwitch",
}

-- A bar that has nothing to show when the stock UI would keep it hidden: not shown again on
-- restore unless this holds.
local RESTORE_IF = {
	PetActionBarFrame = function() return UnitExists("pet") end,
	pfActionBarPet = function() return UnitExists("pet") end,
	ShapeshiftBarFrame = function() return GetNumShapeshiftForms() > 0 end,
	BonusActionBarFrame = function() return GetBonusBarOffset() > 0 end,
}

local bar, bdb
local hidden = {} -- [frame name] = true for each own bar this file hid

local function Print(m) DEFAULT_CHAT_FRAME:AddMessage("|cff33ff99AgentCam|r: " .. m) end

local function HideOwnBars()
	if not bdb.hideOwn then return end
	for _, n in ipairs(OWN_BARS) do
		local f = getglobal(n)
		if f and f:IsShown() then
			f:Hide()
			hidden[n] = true
		end
	end
end

local function RestoreOwnBars()
	for n in pairs(hidden) do
		local f = getglobal(n)
		local ok = RESTORE_IF[n]
		if f and (not ok or ok()) then f:Show() end
	end
	hidden = {}
end

------------------------------------------------------------------------------- frame

local function Button(i)
	local b = CreateFrame("Button", "AgentCamBarButton" .. i, bar)
	b:SetWidth(SIZE)
	b:SetHeight(SIZE)
	b.icon = b:CreateTexture(nil, "BACKGROUND")
	b.icon:SetAllPoints(b)
	-- the cast's progress: a gold wash rising from the bottom
	b.fill = b:CreateTexture(nil, "ARTWORK")
	b.fill:SetTexture(1, 0.82, 0, 0.35)
	b.fill:SetPoint("BOTTOMLEFT", b, "BOTTOMLEFT", 0, 0)
	b.fill:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", 0, 0)
	b.fill:Hide()
	-- the stock action button's glow while casting / just cast (ActionButtonTemplate's border)
	b.glow = b:CreateTexture(nil, "OVERLAY")
	b.glow:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
	b.glow:SetBlendMode("ADD")
	b.glow:SetWidth(SIZE * 1.75)
	b.glow:SetHeight(SIZE * 1.75)
	b.glow:SetPoint("CENTER", b, "CENTER", 0, 0)
	b.glow:Hide()
	b.cd = CreateFrame("Model", "AgentCamBarButton" .. i .. "Cooldown", b, "CooldownFrameTemplate")
	b.cd:SetAllPoints(b)
	b.time = b:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
	b.time:SetPoint("CENTER", b, "CENTER", 0, 0)
	b.rank = b:CreateFontString(nil, "OVERLAY", "NumberFontNormalSmall")
	b.rank:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", -1, 2)
	b:SetScript("OnEnter", function()
		if not this.tip then return end
		GameTooltip:SetOwner(this, "ANCHOR_TOP")
		GameTooltip:SetText(this.tip[1])
		for k = 2, table.getn(this.tip) do GameTooltip:AddLine(this.tip[k], 1, 1, 1) end
		GameTooltip:Show()
	end)
	b:SetScript("OnLeave", function() GameTooltip:Hide() end)
	b:Hide()
	return b
end

local function Build()
	bar = CreateFrame("Frame", "AgentCamBar", UIParent)
	bar:SetFrameStrata("MEDIUM")
	bar:SetMovable(true)
	bar:EnableMouse(true)
	bar:RegisterForDrag("LeftButton")
	bar:SetScript("OnDragStart", function() if not bdb.locked then this:StartMoving() end end)
	bar:SetScript("OnDragStop", function()
		this:StopMovingOrSizing()
		local point, _, rel, x, y = this:GetPoint()
		bdb.pos = { point, rel, x, y }
	end)
	bar:SetBackdrop({
		bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
		edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 12,
		insets = { left = 3, right = 3, top = 3, bottom = 3 },
	})
	bar:SetBackdropColor(0, 0, 0, 0.6)
	bar:SetBackdropBorderColor(0.6, 0.6, 0.6, 0.8)
	bar.title = bar:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	bar.title:SetPoint("BOTTOMLEFT", bar, "TOPLEFT", 4, 1)
	-- opens the agent's gear, bags, quests and talents (AgentCamSheet.lua)
	bar.more = CreateFrame("Button", "AgentCamBarMore", bar, "UIPanelButtonTemplate")
	bar.more:SetWidth(52)
	bar.more:SetHeight(18)
	bar.more:SetText("详情")
	bar.more:SetPoint("BOTTOMRIGHT", bar, "TOPRIGHT", -2, 1)
	bar.more:SetScript("OnClick", function() if AgentCamSheet_Toggle then AgentCamSheet_Toggle() end end)
	bar.buttons = {}
	for i = 1, MAX_BUTTONS do bar.buttons[i] = Button(i) end
	bar:Hide()
end

local function Place()
	bar:ClearAllPoints()
	local p = bdb.pos
	if p then
		bar:SetPoint(p[1], UIParent, p[2], p[3], p[4])
	else
		bar:SetPoint("BOTTOM", UIParent, "BOTTOM", 0, 12)
	end
end

------------------------------------------------------------------------------- paint

-- Does a record about (id, spell) belong to entry e? A K entry has the highest rank's id while
-- an agent may cast a lower rank: the name decides when both are known.
local function Same(e, name, id, spell)
	if id and id > 0 and e.id == id then return true end
	return name and spell and spell ~= "" and name == spell
end

local function Entries(o)
	if o.book and table.getn(o.book) > 0 then return o.book, true end
	return o.known or {}, false
end

local function Paint(o)
	local list, fromBook = Entries(o)
	local n = math.min(table.getn(list), MAX_BUTTONS)
	local now = GetTime()
	local c = o.casting
	if c and c.ends and c.ends < now - 1 then c = nil end
	for i, b in ipairs(bar.buttons) do
		local e = list[i]
		if i > n or not e then
			b:Hide()
			b.cdStart = nil
		else
			local name = e.spell or (e.id and o.names and o.names[e.id])
			b.icon:SetTexture(AgentCamObs_Icon and AgentCamObs_Icon(e.icon, name) or QUESTION)
			b.icon:SetVertexColor(1, 1, 1)
			b.rank:SetText(e.rank and tostring(e.rank) or "")
			local tip = { name or ("法术 #" .. (e.id or "?")) }
			if e.rank then table.insert(tip, "等级 " .. e.rank) end

			-- cooldown: a D record for this spell, by id or name
			local cd
			for id, x in pairs(o.cds) do
				if Same(e, name, id, x.spell) and x.start + x.dur > now then cd = x break end
			end
			-- the global cooldown, on every spell that waits for it, when it ends later
			local row = e.id and AgentCam_SpellById and AgentCam_SpellById[e.id]
			local gcd = o.gcd
			local onGcd = gcd and row and row[3] > 0 and gcd.start + gcd.dur > now
				and (not cd or gcd.start + gcd.dur > cd.start + cd.dur)
			if onGcd then
				if b.cdStart ~= gcd.start then
					CooldownFrame_SetTimer(b.cd, gcd.start, gcd.dur, 1)
					b.cdStart = gcd.start
				end
				b.time:SetText("")
			elseif cd then
				if b.cdStart ~= cd.start then
					CooldownFrame_SetTimer(b.cd, cd.start, cd.dur, 1)
					b.cdStart = cd.start
				end
				local left = cd.start + cd.dur - now
				b.time:SetText(left >= 60 and (math.ceil(left / 60) .. "m") or tostring(math.ceil(left)))
				table.insert(tip, "冷却剩余：" .. math.ceil(left) .. " 秒" .. (cd.est and "（按法术数据估算）" or ""))
			else
				if b.cdStart then CooldownFrame_SetTimer(b.cd, 0, 0, 0) end
				b.cdStart = nil
				b.time:SetText("")
			end

			-- casting now: glow and the progress wash
			local casting = c and Same(e, name, c.id, c.spell)
			if casting then
				b.glow:SetVertexColor(1, 0.82, 0)
				b.glow:Show()
				local total = c.ends and (c.ends - c.t) or 0
				local frac = total > 0 and math.min(1, (now - c.t) / total) or 1
				b.fill:SetHeight(math.max(1, SIZE * frac))
				b.fill:Show()
				if total > 0 then
					table.insert(tip, string.format("施法中，剩余 %.1f 秒", math.max(0, c.ends - now)))
				else
					table.insert(tip, "施法中")
				end
			else
				b.fill:Hide()
				b.glow:Hide()
				-- just went off (flash) or just failed (red), from the recent casts, newest first
				for _, r in ipairs(o.casts) do
					if Same(e, name, r.id, r.spell) then
						if r.state == "done" and now - r.t < FLASH then
							b.glow:SetVertexColor(1, 1, 1)
							b.glow:Show()
						elseif r.state == "failed" and now - (r.ft or r.t) < FAILED then
							b.icon:SetVertexColor(1, 0.3, 0.3)
							table.insert(tip, "失败" .. (r.reason and ("（" .. r.reason .. "）") or ""))
						end
						break
					end
				end
			end
			b.tip = tip
			b:ClearAllPoints()
			local col, line = math.mod(i - 1, PER_ROW), math.floor((i - 1) / PER_ROW)
			b:SetPoint("TOPLEFT", bar, "TOPLEFT", 6 + col * (SIZE + GAP), -6 - line * (SIZE + GAP))
			b:Show()
		end
	end
	local cols = math.max(1, math.min(n, PER_ROW))
	local lines = math.max(1, math.ceil(n / PER_ROW))
	bar:SetWidth(12 + cols * SIZE + (cols - 1) * GAP)
	bar:SetHeight(12 + lines * SIZE + (lines - 1) * GAP)
	if n == 0 then
		bar.title:SetText(o.name .. " 的技能：|cff808080还没有数据|r")
	else
		bar.title:SetText(o.name .. " 的技能" .. (fromBook and "" or "|cff808080（观察中见过的）|r"))
	end
end

------------------------------------------------------------------------------- show / hide

-- The agent the bar is about: the one AgentCam watches (.watch), or nil when not watching.
local function Watched()
	if not bdb or not bdb.shown then return nil end
	if AgentCam_IsEnabled and not AgentCam_IsEnabled() then return nil end
	return AgentCam_WatchedName and AgentCam_WatchedName()
end

local function Update()
	local name = Watched()
	if not name then
		if bar:IsShown() then bar:Hide() end
		RestoreOwnBars()
		return
	end
	HideOwnBars()
	if not bar:IsShown() then
		Place()
		bar:Show()
	end
	local o = AgentCamObs_Get and AgentCamObs_Get(name)
	Paint(o or { name = name, cds = {}, casts = {}, known = {}, names = {} })
end

function AgentCamBar_Toggle(arg)
	if not bdb then return end
	local low = string.lower(arg or "")
	if low == "on" or low == "show" then
		bdb.shown = true
	elseif low == "off" or low == "hide" then
		bdb.shown = nil
	elseif low == "keep" or low == "own" then
		bdb.hideOwn = not bdb.hideOwn or nil
		if not bdb.hideOwn then RestoreOwnBars() end
		Print(bdb.hideOwn and "观察时隐藏自己的动作条" or "观察时保留自己的动作条")
		return
	elseif low == "lock" or low == "unlock" then
		bdb.locked = (low == "lock") or nil
		Print("技能栏已" .. (bdb.locked and "锁定" or "解锁"))
		return
	elseif low == "reset" then
		bdb.pos = nil
		if bar:IsShown() then Place() end
		return
	else
		bdb.shown = not bdb.shown or nil
	end
	Print("观察技能栏已" .. (bdb.shown and "打开" or "关闭"))
	Update()
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("ADDON_LOADED")
ev:SetScript("OnEvent", function()
	if arg1 ~= "AgentCam" then return end
	AgentCamDB = AgentCamDB or {}
	AgentCamDB.bar = AgentCamDB.bar or { shown = true, hideOwn = true }
	bdb = AgentCamDB.bar
	Build()
end)

local elapsed = 0
ev:SetScript("OnUpdate", function()
	elapsed = elapsed + arg1
	if elapsed < 0.1 then return end
	elapsed = 0
	if bar then Update() end
end)

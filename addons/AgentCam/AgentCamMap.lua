-- AgentCamMap: the watched agent's group on the world map and the minimap, from the server's M
-- records (OBS_PROTOCOL.md). The spectator is in none of the agents' groups, so the client draws
-- no party dots for them; this does, while a .watch is engaged.
--
-- World map: a dot per group member on the zone the map shows, at the record's zx, zy fractions,
-- when that zone is the one the member's U record names. The watched agent itself is the map's
-- own player arrow (benilla puts it on the far-sight subject).
-- Minimap: a dot per group member around the watched agent, which is the minimap's centre while
-- watching (benilla's minimap follows the far-sight subject), north up, clamped to the rim.

local DOT = "Interface\\Buttons\\WHITE8X8"
local MAP_DOT, MINI_DOT = 10, 6
local STALE = 15 -- seconds without an M record before a member's dot goes

-- The minimap's radius in yards per zoom index (benilla's MINIMAP_ZOOM_CHUNKS / INDOOR_RADII,
-- the client's 0x6da9b0): outdoors 14..4 chunks of 33.3 yd across, indoors its own table.
local OUTDOOR_YD = { 233.33, 200, 166.67, 133.33, 100, 66.67 }
local INDOOR_YD = { 150, 120, 90, 60, 40, 25 }

local function Lower(s) return string.lower(s or "") end

local function ClassColor(class)
	local c = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
	if c then return c.r, c.g, c.b end
	return 0.2, 0.8, 1
end

-- The watched agent and the members of its group that have a position, as { name, o }.
local function Members()
	local watched = AgentCam_WatchedName and AgentCam_WatchedName()
	if not watched or not AgentCamObs_Get then return nil, {} end
	local me = AgentCamObs_Get(watched)
	local list = {}
	local names = me and me.group and me.group.members or {}
	local now = GetTime()
	for _, n in ipairs(names) do
		if Lower(n) ~= Lower(watched) then
			local o = AgentCamObs_Get(n)
			if o and o.pos and now - o.pos.t < STALE then table.insert(list, { name = n, o = o }) end
		end
	end
	return me, list
end

local function MakeDot(parent, size, prefix, i)
	local b = CreateFrame("Button", prefix .. i, parent)
	b:SetWidth(size)
	b:SetHeight(size)
	b:SetFrameLevel(parent:GetFrameLevel() + 5)
	local t = b:CreateTexture(nil, "OVERLAY")
	t:SetTexture(DOT)
	t:SetAllPoints(b)
	b.tex = t
	b:SetScript("OnEnter", function()
		GameTooltip:SetOwner(this, "ANCHOR_RIGHT")
		GameTooltip:SetText(this.label or "")
		if this.sub then GameTooltip:AddLine(this.sub, 1, 1, 1) end
		GameTooltip:Show()
	end)
	b:SetScript("OnLeave", function() GameTooltip:Hide() end)
	b:Hide()
	return b
end

local mapDots, miniDots = {}, {}

local function Dot(pool, parent, size, prefix, i)
	if not pool[i] then pool[i] = MakeDot(parent, size, prefix, i) end
	return pool[i]
end

local function Label(m)
	local o = m.o
	local sub = o.level and o.level > 0 and ("等级 " .. o.level) or nil
	if o.hp and o.hpMax and o.hpMax > 0 then
		sub = (sub and sub .. "  " or "") .. "生命 " .. o.hp .. " / " .. o.hpMax
	end
	if o.dead then sub = (sub and sub .. "  " or "") .. "死亡" end
	return m.name, sub
end

-- The zone the world map shows, by name, or nil on a continent or the world view.
local function ShownZone()
	local c, z = GetCurrentMapContinent(), GetCurrentMapZone()
	if not c or c < 1 or not z or z < 1 then return nil end
	local zones = { GetMapZones(c) }
	return zones[z]
end

local function DrawWorldMap(list)
	local n = 0
	if WorldMapFrame and WorldMapFrame:IsVisible() and WorldMapButton then
		local zone = ShownZone()
		local w, h = WorldMapButton:GetWidth(), WorldMapButton:GetHeight()
		for _, m in ipairs(list) do
			local p = m.o.pos
			if zone and p.zx and p.zy and m.o.zone == zone then
				n = n + 1
				local d = Dot(mapDots, WorldMapButton, MAP_DOT, "AgentCamMapDot", n)
				d:ClearAllPoints()
				d:SetPoint("CENTER", WorldMapButton, "TOPLEFT", p.zx * w, -p.zy * h)
				d.tex:SetVertexColor(ClassColor(m.o.class))
				d.label, d.sub = Label(m)
				d:Show()
			end
		end
	end
	for i = n + 1, table.getn(mapDots) do mapDots[i]:Hide() end
end

local function MinimapRadius()
	local zoom = Minimap:GetZoom() or 0
	local inside = GetCVar("minimapInsideZoom") and tonumber(GetCVar("minimapInsideZoom")) == zoom
		and tonumber(GetCVar("minimapZoom")) ~= zoom
	return (inside and INDOOR_YD or OUTDOOR_YD)[zoom + 1] or OUTDOOR_YD[1]
end

local function DrawMinimap(me, list)
	local n = 0
	local centre = me and me.pos
	if centre and Minimap and Minimap:IsVisible() then
		local half = Minimap:GetWidth() / 2
		local scale = half / MinimapRadius()
		for _, m in ipairs(list) do
			local p = m.o.pos
			if p.map == centre.map then
				-- world x is north, y is west: on the north-up map right is -dy, up is +dx
				local right, up = -(p.y - centre.y) * scale, (p.x - centre.x) * scale
				local r = math.sqrt(right * right + up * up)
				local edge = half - MINI_DOT
				if r > edge then right, up = right * edge / r, up * edge / r end
				n = n + 1
				local d = Dot(miniDots, Minimap, MINI_DOT, "AgentCamMiniDot", n)
				d:ClearAllPoints()
				d:SetPoint("CENTER", Minimap, "CENTER", right, up)
				d.tex:SetVertexColor(ClassColor(m.o.class))
				d.label, d.sub = Label(m)
				d:Show()
			end
		end
	end
	for i = n + 1, table.getn(miniDots) do miniDots[i]:Hide() end
end

local ticker = CreateFrame("Frame")
ticker.elapsed = 0
ticker:SetScript("OnUpdate", function()
	ticker.elapsed = ticker.elapsed + arg1
	if ticker.elapsed < 0.1 then return end
	ticker.elapsed = 0
	local me, list = Members()
	DrawWorldMap(list)
	DrawMinimap(me, list)
end)

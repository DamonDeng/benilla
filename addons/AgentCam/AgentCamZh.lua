-- AgentCamZh: Chinese names and item tooltips while AgentCam watches an agent, on an English
-- client. Names come from AgentCam_ZhNames (English name -> Chinese), the local AgentCamZhData
-- addon tools/make_zh_data.py writes from the server's locales tables; that game data never ships
-- with AgentCam, and without it names stay English. Tooltip lines are rewritten by the patterns below: stats, armour, damage,
-- durability, requirements, slots, armour and weapon types, binding, and the common "Equip:"
-- effects. A line no pattern knows stays as it is. Lua 5.0 (1.12).

local STATS = { Strength = "力量", Agility = "敏捷", Stamina = "耐力", Intellect = "智力", Spirit = "精神" }
local SCHOOLS = { Holy = "神圣", Fire = "火焰", Nature = "自然", Frost = "冰霜", Shadow = "暗影", Arcane = "奥术" }
local EXACT = {
	["Binds when picked up"] = "拾取后绑定", ["Binds when equipped"] = "装备后绑定",
	["Binds when used"] = "使用后绑定", ["Soulbound"] = "已绑定", ["Unique"] = "唯一",
	["Quest Item"] = "任务物品", ["Head"] = "头部", ["Neck"] = "颈部", ["Shoulder"] = "肩部",
	["Back"] = "背部", ["Chest"] = "胸部", ["Shirt"] = "衬衣", ["Tabard"] = "战袍", ["Wrist"] = "手腕",
	["Hands"] = "手", ["Waist"] = "腰部", ["Legs"] = "腿部", ["Feet"] = "脚", ["Finger"] = "手指",
	["Trinket"] = "饰品", ["One-Hand"] = "单手", ["Two-Hand"] = "双手", ["Main Hand"] = "主手",
	["Off Hand"] = "副手", ["Held In Off-hand"] = "副手物品", ["Ranged"] = "远程", ["Thrown"] = "投掷",
	["Projectile"] = "弹药", ["Cloth"] = "布甲", ["Leather"] = "皮甲", ["Mail"] = "锁甲",
	["Plate"] = "板甲", ["Shield"] = "盾牌", ["Axe"] = "斧", ["Sword"] = "剑", ["Mace"] = "锤",
	["Dagger"] = "匕首", ["Staff"] = "法杖", ["Polearm"] = "长柄武器", ["Bow"] = "弓", ["Gun"] = "枪械",
	["Crossbow"] = "弩", ["Wand"] = "魔杖", ["Fist Weapon"] = "拳套", ["Fishing Pole"] = "鱼竿",
	["Arrow"] = "箭", ["Bullet"] = "子弹", ["Miscellaneous"] = "其他", ["Bag"] = "容器",
}
-- { Lua pattern, replacement or function of the captures }, tried in order, first match wins
local PATTERNS = {
	{ "^(%d+) Armor$", "%1点护甲" },
	{ "^([%+%-])(%d+) (%a+)$", function(sign, n, w) return STATS[w] and (sign .. n .. " " .. STATS[w]) end },
	{ "^([%+%-])(%d+) (%a+) Resistance$", function(sign, n, w) return SCHOOLS[w] and (sign .. n .. " " .. SCHOOLS[w] .. "抗性") end },
	{ "^(%d+) %- (%d+) Damage$", "%1 - %2 伤害" },
	{ "^(%d+) %- (%d+) (%a+) Damage$", function(a, b, w) return SCHOOLS[w] and (a .. " - " .. b .. " " .. SCHOOLS[w] .. "伤害") end },
	{ "^%+ ?(%d+) %- (%d+) (%a+) Damage$", function(a, b, w) return SCHOOLS[w] and ("+" .. a .. " - " .. b .. " " .. SCHOOLS[w] .. "伤害") end },
	{ "^Speed (%d+%.%d+)$", "速度 %1" },
	{ "^%((%d+%.%d+) damage per second%)$", "（每秒伤害 %1）" },
	{ "^Durability (%d+) / (%d+)$", "耐久度 %1 / %2" },
	{ "^Requires Level (%d+)$", "需要等级 %1" },
	{ "^Requires (.+)$", "需要 %1" },
	{ "^Classes: (.+)$", "职业：%1" },
	{ "^(%d+) Slot Bag$", "%1格容器" },
}
local EFFECTS = {
	{ "^Improves your chance to hit by (%d+)%%%.$", "使你击中目标的几率提高%1%%。" },
	{ "^Improves your chance to get a critical strike by (%d+)%%%.$", "使你造成致命一击的几率提高%1%%。" },
	{ "^Improves your chance to get a critical strike with spells by (%d+)%%%.$", "使你的法术造成致命一击的几率提高%1%%。" },
	{ "^Increases damage and healing done by magical spells and effects by up to (%d+)%.$", "提高所有法术和魔法效果所造成的伤害和治疗效果，最多%1点。" },
	{ "^Increases healing done by spells and effects by up to (%d+)%.$", "提高法术和魔法效果所造成的治疗效果，最多%1点。" },
	{ "^%+(%d+) Attack Power%.$", "+%1 攻击强度。" },
	{ "^Restores (%d+) mana per 5 sec%.$", "每5秒恢复%1点法力值。" },
	{ "^Increases your chance to dodge an attack by (%d+)%%%.$", "使你躲闪攻击的几率提高%1%%。" },
	{ "^Increases your chance to parry an attack by (%d+)%%%.$", "使你招架攻击的几率提高%1%%。" },
	{ "^Increases your chance to block attacks with a shield by (%d+)%%%.$", "使你用盾牌格挡攻击的几率提高%1%%。" },
	{ "^Increases the block value of your shield by (%d+)%.$", "使你的盾牌格挡值提高%1点。" },
	{ "^Increased Defense %+(%d+)%.$", "防御技能提高%1点。" },
}
local PREFIXES = { { "^Equip: (.+)$", "装备：" }, { "^Use: (.+)$", "使用：" }, { "^Chance on hit: (.+)$", "击中时可能：" }, { "^Set: (.+)$", "套装：" } }
local SUFFIXES = {
	Bear = "熊", Eagle = "鹰", Monkey = "猴", Tiger = "虎", Owl = "枭", Whale = "鲸", Falcon = "隼",
	Wolf = "狼", Boar = "野猪", Gorilla = "猩猩",
}

local function Apply(list, text)
	for _, p in ipairs(list) do
		local cap = { string.find(text, p[1]) }
		if cap[1] then
			if type(p[2]) == "function" then
				local out = p[2](cap[3], cap[4], cap[5])
				if out then return out end
			else
				return (string.gsub(text, p[1], p[2]))
			end
		end
	end
end

-- The Chinese for an English name, or the name itself. An item with a random suffix that the table
-- lacks ("Outrunner's Chestguard of the Bear") is its base name's Chinese with the suffix after it.
function AgentCam_Zh(name)
	if not name or name == "" then return name end
	local t = AgentCam_ZhNames
	if not t then return name end
	if t[name] then return t[name] end
	local _, _, base, suffix = string.find(name, "^(.+) of the (%a+)$")
	if base and t[base] then return t[base] .. "（" .. (SUFFIXES[suffix] or suffix) .. "）" end
	local _, _, base2, suffix2 = string.find(name, "^(.+) of (%a+)$")
	if base2 and t[base2] then return t[base2] .. "（" .. (STATS[suffix2] or SCHOOLS[suffix2] or suffix2) .. "）" end
	return name
end

local function Line(text)
	if not text or text == "" then return nil end
	if EXACT[text] then return EXACT[text] end
	local out = Apply(PATTERNS, text)
	if out then return out end
	for _, p in ipairs(PREFIXES) do
		local _, _, rest = string.find(text, p[1])
		if rest then return p[2] .. (Apply(EFFECTS, rest) or rest) end
	end
end

-- Rewrites a tooltip's lines in place: the first line as a name, every other line on both sides
-- by the patterns. Shows it again so it fits the new text.
function AgentCam_ZhTooltip(tt)
	if not tt or not tt.NumLines then return end
	local name = tt:GetName()
	for i = 1, tt:NumLines() do
		for _, side in ipairs({ "Left", "Right" }) do
			local fs = getglobal(name .. "Text" .. side .. i)
			local text = fs and fs:GetText() -- within NumLines; a line added before Show is not shown yet
			if text then
				local out = (i == 1 and side == "Left") and AgentCam_Zh(text) or Line(text)
				if out and out ~= text then fs:SetText(out) end
			end
		end
	end
	tt:Show()
end

-- While watching, every GameTooltip that shows is rewritten (AgentCam_Watching from AgentCamPanels.lua).
local hooked
local function Hook()
	if hooked or not GameTooltip then return end
	hooked = true
	local onShow = GameTooltip:GetScript("OnShow")
	local busy
	GameTooltip:SetScript("OnShow", function()
		if onShow then onShow() end
		if not busy and AgentCam_Watching and AgentCam_Watching() then
			-- the rewrite's own Show cannot re-enter, and an error cannot leave the guard set
			busy = true
			local ok, err = pcall(AgentCam_ZhTooltip, this)
			busy = nil
			if not ok and geterrorhandler then geterrorhandler()(err) end
		end
	end)
	-- and after every Lua-side Show, which lays the lines out after OnShow has run
	local show = GameTooltip.Show
	GameTooltip.Show = function(tt)
		show(tt)
		if not busy and AgentCam_Watching and AgentCam_Watching() then
			busy = true
			local ok, err = pcall(AgentCam_ZhTooltip, tt)
			busy = nil
			if not ok and geterrorhandler then geterrorhandler()(err) end
		end
	end
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("ADDON_LOADED")
ev:SetScript("OnEvent", function()
	if arg1 == "AgentCam" then Hook() end
end)

# 服务端需求：观察目标的装备、背包、任务、天赋、属性、声望、技能（WOWOBS E / W / B / Q / QO / TL / ST / R / SK）

给 cmangos-agentic 的 ObsMgr 维护者。这是 `.obs` / `.watch` 推送的扩展：不新增命令、不改订阅，只多发九类记录。
客户端（benilla `addons/AgentCam` 的 `AgentCamSheet.lua`，`/ac sheet` 或技能栏的"详情"按钮；以及
`AgentCamPanels.lua`：观察时原版任务日志、角色面板、法术书、声望、技能面板显示 agent 的数据）**已经实现并测试**了
接收与显示，服务端照本文发即可。现有记录的定义见 [OBS_PROTOCOL.md](OBS_PROTOCOL.md)。

## 1. 为什么要服务端做

观察者想看 agent 穿了什么、背包里有什么、在做哪些任务、天赋怎么点。1.12 客户端拿不到别人的背包、任务日志和天赋；
装备只有在选中对方并"观察"时才看得到，而 AgentCam 用 `.watch`，不选中 agent。这些数据 agent API（MCP 的
`equipment`、`inventory`、`quest_log`、`talents`）已经在用，服务端手里都有。插件不能发网络请求，所以只能由服务端
用 WOWOBS 推过来。

## 2. 传输与通用规则（与现有记录相同）

- `SMSG_MESSAGECHAT`，`CHAT_MSG_WHISPER`，`LANG_ADDON`，sender = 被描述的 agent，正文 `WOWOBS\t<记录>`，
  整行 ≤ 240 字节。
- 只发给订阅了该 agent 的观察者；只对**被订阅的 agent 本身**发。
- 字段分隔 `;`、列表 `,`、列表项内部 `:`；名字和文字里的这些字符按现有 `Clean()` 替换为空格。
- 带 `i/n` 的记录是分段列表，同 `A` / `G` / `K`：一条装不下就分成 `1/n` … `n/n`，客户端收齐最后一段才替换。
  **每次都发完整列表**（不是增量）；列表为空发 `1/1` 加空列表。
- 不需要保活。客户端会标出超过 2 分钟没更新的数据。

## 3. 记录定义

### 3.1 `E` — 装备

```
E;agent;i/n;slot:itemId:suffixId:dur:durMax:displayId,...
```

| 字段 | 内容 | 参考（MCP `equipment` / cmangos） |
|---|---|---|
| `slot` | 装备槽，**1 起**的 1.12 `INVSLOT_*` 编号：1 头 2 颈 3 肩 4 衬衣 5 胸 6 腰 7 腿 8 脚 9 腕 10 手 11 戒指1 12 戒指2 13 饰品1 14 饰品2 15 背 16 主手 17 副手 18 远程 19 战袍 | 服务端 `EQUIPMENT_SLOT_*` 是 0 起，**加 1** |
| `itemId` | 物品模板 id | `slots.<slot>.id` |
| `suffixId` | 随机属性后缀 id，没有发 0 | `slots.<slot>.suffix.id`（`ItemRandomProperties` id） |
| `dur`, `durMax` | 当前 / 最大耐久，没有耐久都发 0 | `slots.<slot>.durability.cur/max` |
| `displayId` | 物品模板的 `displayid`（`ItemDisplayInfo.dbc` id） | `item_template.displayid` |

空槽不发。客户端用自己的物品缓存显示名字、图标和完整的物品提示（`item:itemId:0:suffixId:0`），不需要服务端发名字。
`displayId` 让客户端在物品缓存还没有这件物品时也显示真实图标（1.12 没有 Item.dbc，图标在 `ItemDisplayInfo.dbc`）；
旧服务端不发这一列时，客户端回退到物品缓存。

时机：订阅时发一次；换装备、耐久变化（修理、死亡、战斗磨损）时再发一次完整列表，**每个 agent 至多每 5 秒一次**。

示例：`E;Linyeshone;1/1;15:2902:0:0:0:15464,5:15500:1188:90:90:16934,8:3057:0:40:40:6873`

### 3.2 `W` — 金币和背包格局

```
W;agent;money;size:bagItemId,size:bagItemId,...
```

- `money`：铜币数（MCP `inventory.money`）。
- 后面固定 5 项：第 1 项是行囊（`size` 16，`bagItemId` 0），第 2 到 5 项是 1 到 4 号包（`size` 格数，`bagItemId`
  包本身的物品 id）；没装包发 `0:0`。

时机：订阅时；金币或包变化时，至多每 5 秒一次。

示例：`W;Linyeshone;376955;16:0,10:3352,10:4245,0:0,0:0`

### 3.3 `B` — 背包里的物品

```
B;agent;i/n;bag:slot:itemId:count:displayId,...
```

- `bag`：0 行囊，1 到 4 号包；`slot`：包内格子，**1 起**。
- 只发有东西的格子。银行不发。`displayId` 同 `E`。
- 时机：订阅时；背包内容变化时（拾取、使用、交易、邮件、买卖），**至多每 5 秒一次**（一次拾取多件只发一份）。

示例：`B;Linyeshone;1/3;0:1:6948:1:6418,0:2:4540:12:6399,1:3:2589:5:7354`

### 3.4 `Q` — 任务日志

```
Q;agent;i/n;questId:level:status:title[:zone:tag],...
```

| 字段 | 内容 | 参考（MCP `quest_log`） |
|---|---|---|
| `questId` | 任务 id | `quests[].id` |
| `level` | 任务等级 | `quests[].level` |
| `status` | `c` 可交，`f` 失败，其他（建议 `i`）进行中 | `quests[].status` |
| `title` | 任务名，按 `Clean()` 处理 | `quests[].title` |
| `zone`（可选） | 任务所属区域名（英文，quest_template `ZoneOrSort` 为正时取 AreaTable 名；副本任务取副本名；为负时取 QuestSort 名），按 `Clean()` 处理 | `ZoneOrSort` |
| `tag`（可选） | `Dungeon` / `Raid` / `Elite` / `PvP`（quest_template `Type` 对应 QuestInfo），普通任务留空 | `Type` |

客户端按 `zone` 分组显示任务日志，`tag` 显示为"（地下城）"等。不发这两个字段时，客户端用 pfQuest 数据库里
任务发布人所在的区域分组，且不标注地下城。

时机：订阅时；接任务、交任务、放弃、状态变化时。

示例：`Q;Linyeshone;1/1;19:25:i:Tharil'zun,62:12:c:The Fargodeep Mine`

### 3.5 `QO` — 一个任务的目标进度

```
QO;agent;questId;i/n;have:need:text,...
```

- 每个任务一条（太长就分段，`i/n` 在第 4 个字段）。`text` 是目标名（"Tharil'zun's Head"、"Kobold Vermin slain"），
  按 `Clean()` 处理，过长可截到 40 字节。
- 发 `Q` 之后，对每个任务都发一次 `QO`；之后某个目标的计数变化时只发该任务的 `QO`，至多每 2 秒一次。
- 客户端在任务从 `Q` 里消失时丢掉它的 `QO`。

示例：`QO;Linyeshone;19;1/1;0:1:Tharil'zun's Head`

### 3.6 `TL` — 天赋

```
TL;agent;i/n;free;total;talentId:rank,...
```

- `free`：未分配点数；`total`：已分配点数（MCP `talents.free_points` / `total_points`）。
- 列表只发 `rank` > 0 的天赋，`talentId` 是 `Talent.dbc` id（MCP `talents[].talent_id`），`rank` 1 起。
  客户端用 `Talent.dbc` 自己补天赋名、图标、天赋页和位置。
- 时机：订阅时；加点、洗点时。

示例：`TL;Linyeshone;1/1;0;22;1401:3,1403:5`

### 3.7 `ST` — 角色面板的数值

```
ST;agent;race;str:agi:sta:int:spi;bstr:bagi:bsta:bint:bspi;armor:baseArmor;holy:fire:nature:frost:shadow:arcane;apBase:apMod;rapBase:rapMod;mhMin:mhMax:mhSpeed:ohMin:ohMax:ohSpeed;rMin:rMax:rSpeed;mhSkill:ohSkill:rSkill:defense
```

不分段，一条记录。所有数字取整数（伤害取整，速度是**毫秒**）。

| 字段 | 内容 | 参考（cmangos `Player`） |
|---|---|---|
| `race` | 种族 id，1 人类 2 兽人 3 矮人 4 暗夜精灵 5 亡灵 6 牛头人 7 侏儒 8 巨魔 | `getRace()` |
| 第 4 段 | 五项属性当前值 | `GetStat(STAT_*)` |
| 第 5 段 | 五项属性基础值（不含装备和光环） | `GetCreateStat(STAT_*)` |
| `armor`, `baseArmor` | 当前 / 基础护甲 | `GetArmor()`，`GetCreateResistance(SPELL_SCHOOL_NORMAL)` |
| 第 7 段 | 六系抗性当前值 | `GetResistance(SPELL_SCHOOL_*)` |
| `apBase`, `apMod` | 近战攻击强度基础值 / 加成 | `UNIT_FIELD_ATTACK_POWER` / `_MODS` |
| `rapBase`, `rapMod` | 远程攻击强度基础值 / 加成 | `UNIT_FIELD_RANGED_ATTACK_POWER` / `_MODS` |
| 第 10 段 | 主手、副手的最小 / 最大伤害和攻击速度（ms）；没有副手发 `0:0:0` | `UNIT_FIELD_MINDAMAGE` 等，`getAttackTime(BASE_ATTACK/OFF_ATTACK)` |
| 第 11 段 | 远程最小 / 最大伤害和速度（ms）；没有远程武器发 `0:0:0` | `UNIT_FIELD_MINRANGEDDAMAGE` 等，`getAttackTime(RANGED_ATTACK)` |
| 第 12 段 | 主手、副手、远程武器技能和防御技能（含加成） | `GetWeaponSkillValue(...)`，`GetDefenseSkillValue()` |

时机：订阅时；数值变化时（换装、光环、升级），**至多每 5 秒一次**。

示例：`ST;Linyeshone;1;120:80:110:30:40;95:70:90:30:40;2100:180;0:5:0:10:0:0;310:40;110:0;95:140:2600:0:0:0;40:62:2800;150:0:145:150`

### 3.8 `R` — 声望

```
R;agent;i/n;factionId:standing:flags,...
```

- 每个**有声望条**的阵营一项（`Faction.dbc` 的 `reputationListID` ≥ 0，即玩家声望面板里出现的那些），`factionId` 是
  `Faction.dbc` id（MCP / cmangos `FactionState.ID`）。
- `standing`：声望值，崇拜之上不封顶照发，憎恨为负（`ReputationMgr::GetReputation`，**含**种族起始值）。
- `flags`：`w` 交战，`i` 未激活，可组合，没有发空。
- 客户端用 `Faction.dbc` 自己补名字和上级分组（"联盟"、"部落"、"蒸汽拉链" 等）。
- 时机：订阅时；声望变化时，至多每 5 秒一次。

示例：`R;Linyeshone;1/1;72:5000:,47:-3500:w,54:9100:i`

### 3.9 `SK` — 技能（含武器熟练度）

```
SK;agent;i/n;skillLineId:value:max:bonus,...
```

- 玩家拥有的每个技能（`SkillLine.dbc` id）：武器技能、护甲、语言、专业、职业技能线都发，客户端按 `SkillLine.dbc` 的分类分组，
  不显示的分类自己过滤。
- `value` 当前值（不含加成），`max` 上限，`bonus` 临时加成（装备、光环）（`GetPureSkillValue` / `GetPureMaxSkillValue` /
  `GetSkillBonusTemporary + GetSkillBonusPermanent`）。
- 时机：订阅时；技能值变化时（武器技能升级、学会新技能），至多每 5 秒一次。

示例：`SK;Linyeshone;1/1;43:120:150:0,55:118:150:0,162:100:150:5,98:300:300:0`

## 4. 不需要做的

- 不发银行、邮箱（以后需要再加）。
- 不发物品名字、天赋名字（客户端自己补）。
- 不需要为这些记录做保活。

## 5. 验收

1. `.watch` 一个 agent，打开 AgentCam 的"详情"：装备页的槽位、名字、品质颜色、耐久与 MCP `equipment` 一致；鼠标悬停是完整的物品提示，随机后缀正确。
2. 背包页的物品数、堆叠数、金币、已用 / 总格数与 MCP `inventory` 一致。
3. 任务页的任务、等级、完成状态、目标进度与 MCP `quest_log` 一致；agent 杀一个任务怪，进度在 2 秒内更新。
4. 天赋页每个天赋页的点数和每个天赋的等级与 MCP `talents` 一致。
5. 观察时打开原版角色面板（C）：属性、护甲、抗性、攻击、伤害、防御与 agent 的 MCP `stats` 一致；声望页、技能页（武器技能）
   与 agent 的数据一致；法术书按技能线分页显示 `K` 的技能。
6. 装备和背包的图标在客户端第一次看到这件物品时就是真实图标（`displayId`），不是问号。
7. 切换到另一个 agent，四页和原版面板都换成它的数据；原有记录不变，旧版 AgentCam 收到这些记录直接忽略。

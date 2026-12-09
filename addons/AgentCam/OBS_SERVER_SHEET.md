# 服务端需求：观察目标的装备、背包、任务、天赋（WOWOBS E / W / B / Q / QO / TL）

给 cmangos-agentic 的 ObsMgr 维护者。这是 `.obs` / `.watch` 推送的扩展：不新增命令、不改订阅，只多发六类记录。
客户端（benilla `addons/AgentCam` 的 `AgentCamSheet.lua`，`/ac sheet` 或技能栏的"详情"按钮）**已经实现并测试**了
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
E;agent;i/n;slot:itemId:suffixId:dur:durMax,...
```

| 字段 | 内容 | 参考（MCP `equipment` / cmangos） |
|---|---|---|
| `slot` | 装备槽，**1 起**的 1.12 `INVSLOT_*` 编号：1 头 2 颈 3 肩 4 衬衣 5 胸 6 腰 7 腿 8 脚 9 腕 10 手 11 戒指1 12 戒指2 13 饰品1 14 饰品2 15 背 16 主手 17 副手 18 远程 19 战袍 | 服务端 `EQUIPMENT_SLOT_*` 是 0 起，**加 1** |
| `itemId` | 物品模板 id | `slots.<slot>.id` |
| `suffixId` | 随机属性后缀 id，没有发 0 | `slots.<slot>.suffix.id`（`ItemRandomProperties` id） |
| `dur`, `durMax` | 当前 / 最大耐久，没有耐久都发 0 | `slots.<slot>.durability.cur/max` |

空槽不发。客户端用自己的物品缓存显示名字、图标和完整的物品提示（`item:itemId:0:suffixId:0`），不需要服务端发名字。

时机：订阅时发一次；换装备、耐久变化（修理、死亡、战斗磨损）时再发一次完整列表，**每个 agent 至多每 5 秒一次**。

示例：`E;Linyeshone;1/1;15:2902:0:0:0,5:15500:1188:90:90,8:3057:0:40:40`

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
B;agent;i/n;bag:slot:itemId:count,...
```

- `bag`：0 行囊，1 到 4 号包；`slot`：包内格子，**1 起**。
- 只发有东西的格子。银行不发。
- 时机：订阅时；背包内容变化时（拾取、使用、交易、邮件、买卖），**至多每 5 秒一次**（一次拾取多件只发一份）。

示例：`B;Linyeshone;1/3;0:1:6948:1,0:2:4540:12,1:3:2589:5`

### 3.4 `Q` — 任务日志

```
Q;agent;i/n;questId:level:status:title,...
```

| 字段 | 内容 | 参考（MCP `quest_log`） |
|---|---|---|
| `questId` | 任务 id | `quests[].id` |
| `level` | 任务等级 | `quests[].level` |
| `status` | `c` 可交，`f` 失败，其他（建议 `i`）进行中 | `quests[].status` |
| `title` | 任务名，按 `Clean()` 处理 | `quests[].title` |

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

## 4. 不需要做的

- 不发银行、邮箱、专业技能（以后需要再加）。
- 不发物品名字、天赋名字（客户端自己补）。
- 不需要为这些记录做保活。

## 5. 验收

1. `.watch` 一个 agent，打开 AgentCam 的"详情"：装备页的槽位、名字、品质颜色、耐久与 MCP `equipment` 一致；鼠标悬停是完整的物品提示，随机后缀正确。
2. 背包页的物品数、堆叠数、金币、已用 / 总格数与 MCP `inventory` 一致。
3. 任务页的任务、等级、完成状态、目标进度与 MCP `quest_log` 一致；agent 杀一个任务怪，进度在 2 秒内更新。
4. 天赋页每个天赋页的点数和每个天赋的等级与 MCP `talents` 一致。
5. 切换到另一个 agent，四页都换成它的数据；原有记录不变，旧版 AgentCam 收到这些记录直接忽略。

# 服务端需求：观察者的"目标与攻击者"推送（WOWOBS T / TA / X）

给 cmangos-agentic 的 ObsMgr 维护者。这是 `.obs`（cmangos-agentic #49，`src/game/World/ObsMgr.cpp`）的扩展，
不新增命令、不改订阅，只在现有推送里多发三类记录。客户端（benilla `addons/AgentCam`）**已经实现并测试**了
接收与显示，服务端照本文发即可。现有记录（U/G/C/S/F/D/A）的定义见 [OBS_PROTOCOL.md](OBS_PROTOCOL.md) 与
[OBS_SERVER.md](OBS_SERVER.md)。

## 1. 为什么要服务端做

观察面板要回答两个问题：**agent 在打谁**（它的目标的血量、等级、精英、阵营态度、光环、目标的目标），
以及**谁在打 agent**。1.12 客户端只能通过"观察者自己选中 agent 再读 `targettarget`"拿到前者，而 AgentCam
现在用 `.watch`，不再选中 agent；后者客户端只能从战斗日志里猜，只有名字、没有血量、同名怪会合并、
超出观察者身体的战斗日志距离就看不到。服务端手里有完整数据，没有这些限制。

## 2. 传输与通用规则（与现有记录完全相同）

- `SMSG_MESSAGECHAT`，`CHAT_MSG_WHISPER`，`LANG_ADDON`，sender = 被描述的 agent，正文 `WOWOBS\t<记录>`，
  整行 ≤ 240 字节（`ObsMgr::Send` 现有逻辑）。
- 只发给订阅了该 agent 的观察者；只对**被订阅的 agent 本身**发（不对它的队友发 T/TA/X）。
- 字段分隔 `;`、列表 `,`、列表项内部 `:`；名字里的这些字符按现有 `Clean()` 替换为空格。
- 订阅后的第一轮（`Observer::fresh`）把三类记录都发一遍。
- 每类记录每个 agent **至多每秒 2 条**；无变化时每 2 秒一条保活（与 `U` 相同，便于客户端判断"过期"）。
- 客户端判定：5 秒没收到 = 过期（变暗），15 秒没收到 = 不显示。所以保活间隔不能超过 5 秒。

## 3. 记录定义

### 3.1 `T` — agent 的当前目标

```
T;agent;target;level;rank;type;reaction;hp;hpMax;power;powerMax;powerType;flags;itsTarget
```

| 字段 | 内容 | cmangos 取法（参考） |
|---|---|---|
| `agent` | 被订阅 agent 的名字 | `subject->GetName()` |
| `target` | 目标名；**没有目标时发 `T;agent;`（其后字段全部省略）** | `subject->GetTarget()` / `GetSelectionGuid()`，与 `TargetName()` 同法解析 |
| `level` | 目标等级；`??`（骷髅级）发 0 | `Unit::GetLevel()`；对玩家按可见规则，无需特殊处理 |
| `rank` | `n` 普通 / `e` 精英 / `r` 稀有 / `R` 稀有精英 / `b` 首领；玩家发 `n` | `Creature::GetCreatureInfo()->Rank`：0→n，1→e，2→R，3→b，4→r |
| `type` | 生物类型英文名（`Beast`、`Humanoid`、`Undead`…）；玩家留空 | `GetCreatureType()` 映射到英文名（同 `CreatureType.dbc` 名称） |
| `reaction` | 目标对 agent 的态度，1–8，同客户端 `UnitReaction`（1 仇恨 … 4 中立 … 8 崇拜） | `target->GetReactionTo(subject)` 的 `ReputationRank` + 1 |
| `hp`, `hpMax` | 目标当前/最大生命，**真实数值** | `GetHealth()` / `GetMaxHealth()` |
| `power`, `powerMax`, `powerType` | 目标主能量与类型（0 法力 1 怒气 2 集中 3 能量）；怒气按服务端原始值（0–1000）发，客户端会除以 10 | 同 `PushUnit` |
| `flags` | 任意组合：`d` 死亡、`c` 战斗中、`t` 已被 agent 队伍以外的人拾取权占用（灰名）、`p` 是玩家 | `IsAlive()`、`IsInCombat()`、`Creature::HasLootRecipient()` 且 `!IsTappedBy(subject)`（或等价判断）、`IsPlayer()` |
| `itsTarget` | 目标自己的目标名；没有留空 | 同 `TargetName(target)` |

发送时机：目标换了（含变成无目标）、目标死亡、`hp` 或 `power` 变化超过 5%、`itsTarget` 变化时立即（受每秒 2 条限制）；
否则每 2 秒保活。目标不在世界里（已消失）按"无目标"发。

示例：
```
T;Linyeshone;Defias Pillager;14;e;Humanoid;2;180;300;250;400;0;c;Linyeshone
T;Linyeshone;
```

### 3.2 `TA` — agent 目标身上的光环

```
TA;agent;B|D;i/n;id:icon:remainMs:stacks:name,...
```

格式、分段、空列表（`TA;agent;B;1/1;`）与现有 `A` **完全相同**，只是描述的是 agent 的目标。
可以直接复用 `PushAuras` 的拼装逻辑（`icon` 留空即可，客户端按名字查图标）。

- 目标换了：先发新目标的 `T`，再发它的 `TA`（B 和 D 各一条，空也要发），客户端据此清掉旧目标的光环。
- 发送时机与限频同 `A`（变化时、每类每秒至多 2 次、每 10 秒保活）。

### 3.3 `X` — 正在攻击 agent 的单位

```
X;agent;i/n;name:level:hp:hpMax:flags,...
```

| 项内字段 | 内容 |
|---|---|
| `name` | 攻击者名字 |
| `level` | 等级 |
| `hp`, `hpMax` | 真实生命值 |
| `flags` | `t` 就是 agent 当前的目标、`e` 精英（rank ≠ 0）、`p` 玩家 |

- **谁算"攻击者"**：当前以 agent 为攻击对象的单位，即 `subject->getAttackers()`（以 agent 为 victim 的单位集合）；
  另外把 agent 所在的仇恨列表里、对 agent 威胁最高（正在打 agent）的生物补进来也可以，但不是必须。
- 按"是否 agent 的目标优先、再按距离或威胁从高到低"排序，**最多 5 个**（客户端只显示 5 行）。
- 一条放不下时按 `i/n` 分段，与 `G` 相同；没有攻击者发 `X;agent;1/1;`。
- 发送时机：集合变化（有人加入/离开/死亡）或任一攻击者血量变化超过 5% 时立即（受每秒 2 条限制）；否则每 2 秒保活。

示例：
```
X;Linyeshone;1/1;Defias Pillager:14:180:300:te,Kobold Geomancer:12:150:150:
X;Linyeshone;1/1;
```

## 4. 实现提示（基于 #49 的 ObsMgr 结构）

- 在 `ObsMgr::Tick` 里对每个在线的 subject，在 `PushAuras` / `PushCooldowns` 之后调用新的
  `PushTarget(to, subject, s, now, full)` 和 `PushAttackers(to, subject, s, now, full)`。
- 在 `SubjectState` 里增加：上次发出的目标 guid、目标的 hp/power/itsTarget、`lastT`；目标光环的
  `aurasB/aurasD/lastAB/lastAD`（与 subject 自己的分开存）；攻击者签名字符串（名字+血量档位）与 `lastX`。
- 变化检测与限频照抄 `PushUnit` / `PushAuras` 的写法即可（"显著变化 + 500 ms 最短间隔 + 2 s 保活"）。
- 全部在 world 线程里读取，与现有 `Tick` 相同，不需要新的锁。
- 流量估算：5 个 agent 战斗中每秒约多 15–25 条，每条 < 240 字节，可接受。

## 5. 验收（客户端已就绪，部署后即可看）

1. agent 选中一只怪：右侧观察面板读条下方出现目标块——色块（红=敌对）、`名字 Lv14 Elite Humanoid`、
   血条 `180 / 300`、能量细条。
2. 那只怪反打 agent：目标块下出现红色 `> Linyeshone (on the agent)`。
3. 目标身上的 Debuff 显示在目标块下的一行图标里，带剩余时间。
4. agent 被 2 只怪围攻：`Atk` 区出现两行，各带等级、血量百分比条；agent 正在打的那只名字为金色、精英带 `+`。
5. agent 没有目标、也没人打它：目标块和 `Atk` 区都不显示（不画 0 血量的空条）。
6. `/ac obs debug` 在聊天框里列出每个 agent 的 `target ...` 和 `attackers N ...` 最近一次收到的时间，都应在 2 秒以内。
7. 服务端不发 `X` 时（或部署前），`Atk` 区由战斗日志填充：只有名字、法术图标和"几秒前"，没有血条——这是预期的降级行为。

## 6. 客户端已实现的解析（供对照）

`addons/AgentCam/AgentCamObs.lua` 中 `HANDLERS.T`、`HANDLERS.TA`、`HANDLERS.X`。可以不开游戏界面，
在客户端里用 `/run AgentCamObs_Record("T;Linyeshone;Defias Pillager;14;e;Humanoid;2;180;300;250;400;0;c;Linyeshone")`
手动灌一条，确认显示。

# 服务端需求：读条的真实剩余时间（WOWOBS `P` 记录 + `status.casting`）

给 cmangos-agentic 的维护者。对应 issue [#166](https://github.com/DamonDeng/benilla/issues/166)。
本文分两部分，数据来源相同（服务端的当前 `Spell` 对象），可以一起做：

- **A. WOWOBS `P` 记录**：给观察者（AgentCam）的读条条。客户端（benilla `addons/AgentCam`）**已经实现并测试**了解析，服务端照本文发即可。
- **B. agent API 的 `status.casting` 字段**（push 与 poll 两种模式）：给 bot 用，issue #166 的原始需求。

现有记录（U/G/C/S/F/D/A/…）的定义见 [OBS_PROTOCOL.md](OBS_PROTOCOL.md) 与 [OBS_SERVER.md](OBS_SERVER.md)。
文中的 cmangos 函数名是**参考**，以你们分支的实际代码为准。

## 1. 为什么要服务端做

读条开始时，客户端和 bot 只知道法术的**基础**读条时间（`C` 记录的 `castMs`）。在 1.12 里：

- **施法推迟**：读条中被打，剩余时间变长（服务端发 `SMSG_SPELL_DELAYED` 给施法者自己）。
- **引导被削短**：引导法术被打，剩余时间变短（`MSG_CHANNEL_UPDATE`）。

这两个包只发给施法者本人，观察者和 bot 都收不到。结果：

- AgentCam 的读条条按基础时间走完就消失，但法术其实还在读。
- bot 按基础时间估算读条结束（`bot/brain.py` 的 `_cast_busy = now + ct + 0.08`）。估算到期后，它再发下一个 `cast`，
  而 build 1973 起，读条中的 `cast` 在公共冷却过后会**取消**当前读条，于是 bot 把自己的治疗、寒冰箭、暗影箭、召唤打断了。
  issue 里的日志：29 次无原因的"interrupted"，其中 11 次发生在 bot 自己下一次 `cast` 之后 1 秒内。

服务端手里有真实的剩余时间，客户端拿不到。

## 2. A：WOWOBS `P` 记录

### 2.1 格式

```
P;agent;spellId;remainMs;totalMs
```

| 字段 | 内容 |
|---|---|
| `agent` | 施法的 agent 名字（同其他记录，按现有 `Clean()` 处理） |
| `spellId` | 正在读条的法术 id，**必须**与此前 `C` 记录的 `spellId` 相同，否则客户端忽略 |
| `remainMs` | 读条**真实**剩余毫秒（推迟之后的值） |
| `totalMs` | 读条条的总长度（毫秒）。**施法推迟发 0**：客户端保留开始时间，读条条变长。**引导被削短**发引导的总时长，客户端据此换算开始时间 |

发的是**绝对值**，不是增量：丢一条、重复一条都不会让客户端算错，下一条就纠正。

### 2.2 发送时机

- 服务端处理施法推迟的地方（cmangos 参考：`Spell::Delayed()`，即发 `SMSG_SPELL_DELAYED` 的位置）：
  在原来的包之后，如果施法者是被订阅的 agent，发一条 `P`，`remainMs` = 推迟后的剩余时间（参考：`m_timer`），`totalMs` = 0。
- 处理引导削短的地方（参考：`Spell::DelayedChannel()`，即发 `MSG_CHANNEL_UPDATE` 的位置）：
  `remainMs` = 削短后的剩余时间，`totalMs` = 引导的总时长（参考：`m_duration`）。
- 只在**读条正在进行**时发；读条结束（成功 `S`、失败 `F`）之后不再发。
- 不需要保活，也不需要限频（推迟本身就是被打一次才一次）。如需限频，每个 agent 每秒至多 4 条即可。

传输、接收者、字段分隔与其他记录完全相同：`SMSG_MESSAGECHAT` / `CHAT_MSG_WHISPER` / `LANG_ADDON`，正文
`WOWOBS\t<记录>`，整行 ≤ 240 字节，只发给订阅了该 agent 的观察者。

### 2.3 与 `C` 的关系（顺便确认）

- 引导法术：请确认 `C` 记录的 `castMs` 发的是**引导时长**（而不是 0）。发 0 的话客户端当成瞬发，不显示读条条，
  后面的 `P` 也会因为找不到正在读的法术而被忽略。
- 自动重复的法术（射击、魔杖）不需要 `P`。

### 2.4 示例

寒冰箭基础 2.5 秒，读到 1 秒时被打，推迟 0.5 秒：

```
C;Linyeshone;116;Frostbolt;Spell_Frost_FrostBolt02;Kobold Miner;2500
P;Linyeshone;116;2000;0
S;Linyeshone;116;Frostbolt;Spell_Frost_FrostBolt02;Kobold Miner
```

奥术飞弹引导 5 秒，2.5 秒时被打，剩余从 2.5 秒削到 1.25 秒：

```
C;Linyeshone;5143;Arcane Missiles;Spell_Nature_StarFall;Kobold Miner;5000
P;Linyeshone;5143;1250;5000
```

### 2.5 客户端行为（已实现，供核对）

`AgentCamObs.lua` 的 `HANDLERS.P`：找到该 agent 正在读的、`spellId` 相同的读条，把结束时间设成
"现在 + `remainMs`"；`totalMs` > 0 时开始时间设成"结束 − `totalMs`"。`spellId` 不符、没有读条、
`remainMs` 为空时忽略。不需要服务端发 `P` 也能照旧工作（读条条按 `castMs` 走）。

不连服务器自测：

```
/run AgentCamObs_Record("C;Linyeshone;116;Frostbolt;Spell_Frost_FrostBolt02;Kobold Miner;2500")
/run AgentCamObs_Record("P;Linyeshone;116;4000;0")
```

读条条应变长到约 4 秒后才结束。

## 3. B：agent API 的 `status.casting`

### 3.1 格式

`status`（push 与 poll 两种模式）新增一个字段：

```json
"casting": {"spell_id": 133, "name": "Fireball", "left_ms": 1240, "channel": false}
```

没有在读条时为 `null`（字段保留，值为 `null`，便于客户端区分"不在读条"与"旧版服务端没有这个字段"）。

| 字段 | 内容 |
|---|---|
| `spell_id` | 正在读条的法术 id |
| `name` | 法术名（英文，同 `cast` 命令接受的名字） |
| `left_ms` | 读条**真实**剩余毫秒，已包含施法推迟 / 引导削短；生成 `status` 的那一刻计算 |
| `channel` | 是引导法术为 `true` |

取值参考：施法者当前的通用施法 `CURRENT_GENERIC_SPELL` 与引导 `CURRENT_CHANNELED_SPELL`
（`Unit::GetCurrentSpell()`），状态为准备中 / 引导中时读其剩余时间（`m_timer`）。自动重复法术不算。

### 3.2 push 模式的时机

- 读条开始、被推迟或削短、结束（成功、失败、被打断）时各推一次，这样 bot 不用等下一次周期性推送。
- 其他时候随正常的 `status` 推送带上当前值。

### 3.3 bot 端会怎么用（供核对需求）

- 读条中按 `left_ms` 等待，替代现在"被打就多等 1 秒"的固定补偿。
- 只有真的要停止时才调用 `cancel_cast`。

## 4. 验收

1. 法师 agent 读寒冰箭时让怪打它：AgentCam 读条条变长，与 agent 自己客户端的读条条同时结束（误差 < 0.3 秒）。
2. 引导奥术飞弹时被打：AgentCam 读条条提前结束。
3. 读条中 `status.casting.left_ms` 逐次减小，被打后跳大；读条结束后为 `null`。
4. 不在读条时 `status.casting` 为 `null`；瞬发法术和射击/魔杖不出现在 `casting` 里。
5. 原有记录与 `status` 的其他字段不变；旧版 AgentCam 收到 `P` 直接忽略（未知记录不处理）。

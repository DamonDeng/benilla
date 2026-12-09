# AgentCam

A 1.12 addon for the workshop's spectator (GM) account: switch the camera between agent
characters, rotate through them, and jump to any player. It uses only the spectator commands the
server grants (`.gm on/off`, `.gm visible`, `.watch`, `.unwatch`, `.appear`, `.dismount`, `.obs`)
and the stock 1.12 Lua API, so it runs on benilla as any
addon does. It is not part of benilla itself: 1.12.1 has no such addon.

## Install

benilla loads addons from `AddOns/` in its state folder (`BENILLA_HOME`, default
`benilla-config/` at the repo root). Link this folder there:

```bash
mkdir -p "${BENILLA_HOME:-benilla-config}/AddOns"
ln -sfn "$PWD/addons/AgentCam" "${BENILLA_HOME:-benilla-config}/AddOns/AgentCam"
```

Windows (PowerShell, from the repo root): `New-Item -ItemType Junction -Path
"$env:BENILLA_HOME\AddOns\AgentCam" -Target "$PWD\addons\AgentCam"`.

Restart the client after adding the folder or an icon; `/reload` picks up edits to existing files.

## Use

- The panel (right edge, draggable) lists the ticked agents, one row each: the name, its bars,
  then Watch and Teleport. Clicking the name watches the agent (as do Alt-1..5 and the auto
  director); the lit Watch icon and the highlighted name show which one. Under the list: back to me, auto director, far camera,
  GM mode + invisibility (one switch: `.gm on` + `.gm visible off`, or both off), screenshot,
  dismount; the GM icon follows the server's replies, whoever sent the command. At login
  AgentCam turns both on (`/ac autogm` turns that off and on). The gear opens the settings.
- Settings: `/ac config`, the gear, or the Options window's AddOns tab. Up to 20 agent slots: a
  slot counts when it is ticked **and** named; Enable all / Disable all tick every slot. Four
  are ticked on a fresh install.
- Watching is the server's `.watch`: on the same map the camera follows the agent without moving
  your body; across maps or into an instance the server brings your invisible body along.
  Switching from one watched agent to the next sends `.watch` alone (no `.unwatch` in between),
  and a "Spectator view is still settling" reply is retried. Any online character can be
  watched, so this also works in team view. Teleport (`.appear`) moves your body only.
- Tools: auto director (cycles the ticked agents, holds while one fights), far camera (50 yd),
  GM mode + invisibility, screenshot with a chat caption, dismount, an info overlay with the viewed
  agent's health and target (hidden while the observe panel is open).
- Keys: `/ac keys` binds Alt-1..5 (panel agents 1-5), Alt-0 (back to me), Alt-=/Alt--
  (next/previous), Alt-A (auto), Alt-G (teleport to target), Alt-C (camera),
  Alt-H or Alt-V (GM mode + invisibility), Alt-S (screenshot). They are also under AgentCam in Keybindings.
- Observe panel: what the viewed agent is doing, one compact line per kind: combo points (rogues,
  druids), the cast bar (icon, target, seconds left), the last casts (a queue, newest first: a repeated spell moves to
  the front with its count, each leaves 30 s after its last cast; hover: spell, target, how
  long ago), cooldowns with a sweep, buffs and debuffs, each with its time under the icon as the
  stock buff bar shows it. A kind with nothing to show takes no room. Its
  name, health, power and experience are its row in the AgentCam panel. It starts docked beside
  the AgentCam panel (left, or right near the screen's left edge); drag it to move it on its own,
  `/ac obs dock` docks it again; it folds and hides with the AgentCam panel. the settings' "Observe panel
  background" slider or `/ac obs bg <0-100>` set its background opacity (0: no background or
  border). Clicking an agent's
  name opens it on that agent; the bars icon at the panel's top left and `/ac obs` toggle it
  (`/ac obs <Name>` pins one agent, `/ac obs auto` follows the viewed agent again).
- Target and attackers (in the observe panel, from TargetWatch's design): the agent's target with
  reaction colour, level, rank, type, health and power, whom it targets (red when it is the
  agent) and its auras; under it up to five units attacking the agent with health, level and
  spell. Both come from the server's `T` / `TA` / `X` records; until the server sends `X`, the
  attackers are read from the combat log (name, spell and age, no bars). A value older than 5 s
  dims with "(stale Ns)"; after 15 s it is not drawn. `/ac obs lock|unlock`, `/ac obs scale
  <0.5-2>`, `/ac obs reset`, `/ac obs attackers <0-5>`, `/ac obs debug`; Escape closes the panel.
  A full-screen window (the world map) only hides it while it is open; the panel comes back after.
- Skill bar: while AgentCam watches an agent (`.watch`), a bar at the bottom of the screen shows
  its spells in spellbook order from the server's `K` record, or, until one comes, the spells
  seen from it ("（观察中见过的）" in the title). The spell being cast glows with a gold wash
  rising as it progresses, a cooldown sweeps with its seconds (the server's `D`, else
  Spell.dbc's value from when the spell went off, marked as an estimate), every spell that waits
  for the global cooldown sweeps when the agent starts a cast, as on your own bar, a spell that went off flashes, a
  failed one turns red for a moment; hover for name, rank, cooldown and cast time left. A lower
  rank cast lights the button of its spell by name. Your own action bars (stock and pfUI) hide
  while it shows and come back after. Read only. `/ac bar [on|off]`, `/ac bar own` (keep or hide
  your own bars), `/ac bar lock|unlock`, `/ac bar reset`; drag it to move it.
- Details (`/ac sheet`, or the skill bar's 详情 button): the watched agent's gear (slots, names,
  quality, durability, the item's own tooltip with its suffix), bags (every item and count, money,
  slots used), quest log (level, state, objectives) and talents (points per tab, each talent's
  rank), from the server's `E` / `W` / `B` / `Q` / `QO` / `TL` records ([OBS_SERVER_SHEET.md](OBS_SERVER_SHEET.md)).
  Item names and icons come from your client's item cache, asked from the server when missing;
  until it answers, the icon is the item display id's from ItemDisplayInfo.dbc.
  `/ac sheet gear|bags|quests|talents` opens a tab, `/ac sheet reset` recentres it; Escape closes it.
- Stock panes while watching (`AgentCamPanels.lua`): the quest log, character sheet (gear,
  stats, resistances, attack, defense), spellbook, reputation and skills (weapon skills
  included) show the watched agent's data, from the records above plus `ST` / `R` / `SK` and the
  skill bar's `K`; their buttons (abandon, share, cast, pick up, at war, ...) do nothing, since they
  would act on your own character. The character model hides. Everything returns to your own
  data when watching stops.
- Chinese names (`AgentCamZh.lua`): while watching, item, quest, faction, skill and spell names
  and every item tooltip's standard lines (stats, armour, slots, binding, "Equip:" effects) show
  in Chinese. The names come from a local addon you generate once, never committed:
  `python3 -I addons/AgentCam/tools/make_zh_data.py <zh_names.json> <your AddOns folder>`
  writes `AgentCamZhData/`; without it names stay English.
- Team view: target any player and click the team icon (or `/ac team <name>`): the list shows
  that player's group, filled from the server's `G` record, with each member's bars; the title
  reads "Team <name>". Clicking a member works as for an agent. Click the icon again (or
  `/ac team off`) to go back to your agents.
- Subscription: AgentCam sends `.obs` itself after login and whenever the list changes: the
  ticked agents, or in team view the team's lead (the server adds the lead's group).
- Data: the server's `WOWOBS` addon messages ([OBS_PROTOCOL.md](OBS_PROTOCOL.md),
  [OBS_SERVER.md](OBS_SERVER.md)) are the only source of the row bars and the cooldowns. Until
  the server sends them, casts and auras come from the combat log nearby and the bars stay empty.
- `/ac help` lists the commands; `/ac disable` / `/ac enable` turn the whole addon off and on.

## Icons

`AgentCamSpellIcons.lua` maps spell names to icons and aura durations for the combat-log
fallback (the log names spells, never their icon or how long an aura lasts, and 1.12 has no API
for either). A logged name that is not a spell there is ignored. Regenerate it from the client's data with
`WOW_DATA=<Data> cargo run -p benilla-formats --example spell_icon_names > addons/AgentCam/AgentCamSpellIcons.lua`.


`icons/*.tga` (64x64, 32-bit with alpha) are drawn by `tools/make_icons.py`, pure Python with no
dependencies. Each glyph is one `g_<name>()` function and its tile colours are in `ICONS`:

```bash
python3 -I addons/AgentCam/tools/make_icons.py --preview /tmp/agentcam_icons.png
```

## Testing without a server

```bash
cargo build --profile play -p benilla-app --example addon_harness
WOW_DATA=<your 1.12.1 Data folder> target/play/examples/addon_harness addons --probe AgentCam \
  --eval 'AgentCam_Switch(1); return "ok"' --tick 5
```

# Panel set of 19 Dec 2026: coverage and in-game results

Owner: the "panel set" thread. This is that thread's notes file. `docs/forever-testing.md` stays the
addon workstream's test plan; this file only covers the ten saved panels below.

## What was done

- Spencer's four saved panels (Character sheet, Bag counts, Buffs, Professions) were backed up to
  `.framecraft/backups/panels-20261218T235247Z/` (`panels.json`, `deployment.json`, `snapshots/` and
  the installed `Generated.lua`) and then deleted from the Studio library.
- Ten new panels were generated through the running Studio service (`POST /api/generate`, model
  `openrouter:deepseek/deepseek-v4.1-flash-1214`, library 2.3.0). Every program is the model's own
  output; nothing was edited by hand. Layout fixes went back through the same endpoint as edit
  requests. The request text is saved with each panel (its description in Studio).
- Deployed as revision `20261219T000614Z-e63d713b`, 10 panels, to
  `D:\Blizzard\World of Warcraft\_forever_\Interface\AddOns\FrameCraft\Generated.lua`.
- Working files (requests, every generated version, the checker) are in `.framecraft/panel-set/`:
  `gen.py <slug> [--edit|--edit2]` generates through Studio, `check.py [--rich|--stress|--combat]
  [--installed] [--matrix] <slug>...` validates and draws with the native toolkit under the WoW
  stubs, `lib.py list|put|deploy` talks to the panel library.

## The panels

Each title starts with a different word, so `/framecraft toggle <word>` shows or hides one panel.

| Toggle word | Title | Width x height under stubs | What it is |
|---|---|---|---|
| hero | Hero sheet | 340 x 311 | Portrait, health, mana, XP, tabs for stats, gear, weapon skills and repair |
| gathering | Gathering run | 320 x 417 | Gold, bags, location, ore goal slider, tabs for ore, gems and route |
| buffs | Buffs and cooldowns | 320 x 257 | Health, mana, icon size and column sliders, tabs of buff, debuff and cooldown icons and timer bars |
| target | Target and party | 320 x 419 | Target portrait and bars, target debuffs, focus, tabs for party and pet |
| bags | Bags and supplies | 320 x 456 | Gold, bag bars, restock slider, supplies, mail, shopping list |
| professions | Professions and reputation | 340 x 209 | Tabs: professions, reputation, currency, a to-do list |
| daily | Daily planner | 340 x 252 | Clock and resets, tabs for quests, lockouts, PvP, friends and guild, two checklists |
| pocket | Pocket HUD | 220 x 150 | Two tab strips whose pages are single widgets |
| seal | Seal watch | 200 x 266 | Seal icon, Judgement timer, target portrait and health |
| raid | Raid cockpit | 560 x 541 | Wide raid panel that holds the layout combinations the others do not |

## What "all combinations" means here

Five axes, each filled from the drawn trees (not from what was asked for):

1. Every container with every component directly inside it: 5 containers x 12 children = 60 cells.
2. Timer source (cooldown, aura) x display (Timer bar, Icon countdown).
3. UnitBar unit x kind.
4. Each prop a Slider drives.
5. Each of the 22 queries.

### 1. Container x child (60 of 60)

Built by `check.py --rich --matrix`. A cell lists the panels that draw that child directly inside that
container. Cells inside a tab page need that tab clicked to be seen.

| Inside ↓ / child → | Column | Row | Grid | Tabs | Text | ProgressBar | Timer | UnitBar | Icon | CharacterPortrait | Checklist | Slider |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| **Panel** | Target | Hero, Gathering, Buffs, Target, Daily, Raid | Buffs, Bags, Daily, Raid | Hero, Gathering, Buffs, Target, Professions, Daily, Pocket | Gathering, Bags, Seal | Hero, Bags | Seal | Target, Seal | Seal | Seal | Bags | Gathering, Bags |
| **Column** | Hero, Gathering, Buffs, Target, Professions, Daily, Raid | Raid | Hero, Buffs, Target | Raid | Hero, Gathering, Buffs, Target, Professions, Daily, Raid | Hero, Gathering, Target, Professions, Daily | Buffs | Target, Raid | Raid | Raid | Gathering | Hero |
| **Row** | Hero, Target, Raid | Raid | Raid | Raid | Gathering, Daily, Raid | Gathering | Raid | Hero, Buffs | Raid | Hero, Target | Raid | Raid |
| **Grid** | Raid | Raid | Raid | Raid | Hero, Bags | Bags | Raid | Target | Gathering, Buffs, Target, Raid | Target | Daily | Buffs |
| **Tabs** (page) | Hero, Gathering, Buffs, Target, Professions, Daily, Raid | Raid | Gathering, Raid | Daily | Pocket | Pocket | Pocket | Pocket | Pocket | Pocket | Professions, Pocket | Pocket |

### 2. Timer source x display

| | Timer bar | Icon countdown |
|---|---|---|
| Cooldown | Buffs (Bars tab), Pocket (Stun), Seal, Raid | Buffs (Cooldowns tab), Raid |
| Aura | Buffs (Bars tab) | Buffs, Target (target debuffs), Pocket, Seal, Raid |

### 3. UnitBar unit x kind

| Unit | Health | Power |
|---|---|---|
| player | Hero, Buffs, Pocket, Raid | Hero, Buffs, Raid |
| target | Target, Seal, Raid | Target, Raid |
| focus | Target | not covered |
| pet | Target (Pet tab) | not covered |
| party member (`m.unit`) | Target (Party tab) | Raid (Party tab) |

### 4. What a Slider drives

| Slider | Panel | Drives |
|---|---|---|
| Warn below % (`$warn`, 10 to 100) | Hero, Repair tab | ProgressBar colour by comparison |
| Goal per ore (`$goal`, 10 to 200) | Gathering | ProgressBar maximum and colour |
| Icon size (`$size`, 20 to 48) | Buffs | Icon size in three grids |
| Columns (`$cols`, 2 to 4) | Buffs | Grid columns |
| Restock below (`$min`, 1 to 20) | Bags | Text colour and an `@Filter` count |
| Icon size (`$size`, 24 to 64) | Pocket | Icon size on another tab page |
| Portrait size (`$face`, 32 to 96) | Raid | CharacterPortrait size |
| Cooldown columns (`$cols`, 1 to 4) | Raid | Grid columns of Timer bars |

Every slider was run at both ends of its range under the stubs with no diagnostics.

### 5. Queries (22 of 22)

| Query | Panels |
|---|---|
| auras | Buffs, Target, Pocket, Seal, Raid |
| bags | Gathering, Bags, Raid |
| cooldowns | Buffs, Pocket, Seal, Raid |
| currencies | Professions |
| durability | Hero, Raid |
| equipment | Hero |
| friends (friends and guild) | Daily |
| group | Target, Raid |
| items | Gathering, Bags |
| location | Gathering, Pocket |
| lockouts | Daily, Raid |
| mail | Bags |
| money | Gathering, Bags |
| pet | Target |
| player | Hero, Pocket, Raid |
| professions | Gathering, Professions |
| pvp | Daily |
| quests | Daily |
| reputations | Professions |
| skills | Hero |
| stats | Hero |
| time | Daily |

Also used: the `icon` prop on Text (Hero, Bags), ProgressBar (Gathering, Professions), Timer (Buffs,
Pocket, Seal, Raid) and UnitBar (Seal); `@Each` nested in `@Each` (Daily, quest objectives); `@Filter`,
`@Sort`, `@Count`, `@First`, `@Money`, `@Duration`, `@Percent`.

## Checked before deploy (19 Dec 2026)

- `validate_source` passes for all ten (the deploy validator).
- Drawn with the native toolkit under the WoW stubs, on the working tree and on the installed addon
  folder: no Lua errors and no diagnostics, default data, a richer character (seal up, target debuff,
  pet) and combat (hidden values). A plain draw only shows the first page of each Tabs, so
  `interact.py` then clicks every tab (nested ones too), drags every slider to both ends and ticks
  every box: no errors, no diagnostics, every widget kind drawn.
- Combat with the seal and blessings hidden from reads (`combatHidden` in the stubs), on the installed
  addon: Seal watch and the Buffs Bars tab keep their rows, because the installed `queries.lua`
  remembers auras seen before the fight. So the in-game expectation is that buffs stay in combat.
- An empty character (no professions, quests, friends, buffs, lockouts, a currency with count 0):
  no errors, lists are simply empty.
- `/framecraft hide`, then `/framecraft toggle <word>` for each of the ten words, through the
  installed `Main.lua`: each shows and hides exactly its own panel.
- Stress data (40-man raid, 30 buffs, 40 target debuffs, 60 factions, 20 quests, 60 friends and
  guild members): no Lua errors. Daily planner reports `data-truncated` and shows part of each list.
  Target and party and Raid cockpit become very tall in a 40-man raid; they are meant for a party.
- The deployed `Generated.lua`, loaded with the installed addon in `.toc` order under the stubs:
  `10 of 10 panels drawn`.
- Looked at each panel in the Studio preview with the mock character.

Not proven by any of this: how the native widgets look and behave in the real client. That is the
in-game checklist.

## Names used

Items and spells were checked against `.framecraft/gamedata.json.gz` (client build 1.60.1.71542).
Items: Mithril Ore, Iron Ore, Truesilver Ore, Gold Ore, Solid Stone, Heavy Stone, Citrine,
Aquamarine, Star Ruby, Jade, Lesser Moonstone, Blue Pearl, Black Vitriol, Coal, Heavy Mageweave
Bandage, Superior Healing Potion, Superior Mana Potion, Ice Cold Milk, Symbol of Kings, Symbol of
Divinity, Solid Sharpening Stone, Elixir of Greater Defense. Spells: Hammer of Justice, Lay on Hands,
Divine Protection, Divine Shield, Blessing of Protection, Blessing of Freedom, Judgement,
Consecration, Exorcism. Cooldown lists keep only spells the character knows.

## In-game results

The ordered checklist Spencer follows (12 steps, same numbering as the table below) is the Claude Doc
"New panel set: in-game test checklist": https://claude.ai/artifact/Rr6CxpoNfRcZ8zbHa6RAyH

Status values: `untested`, `pass`, `fail`, `n/a` (this character cannot exercise it).

| # | Panel | Status | Notes |
|---|---|---|---|
| 1 | Hero sheet | pass | Screenshot: real portrait, bars, Repair tab with the slider at 100 turning damaged pieces red |
| 2 | Gathering run | pass | Screenshot: goal 80 on every bar. Ores he carries none of have no icon (the client has not cached them) |
| 3 | Bags and supplies | pass | Screenshot: restock at 11, seven items red, "7 to restock" |
| 4 | Professions and reputation | pass | Screenshot of the Trade tab |
| 5 | Daily planner | pass | Works, but with 27 quests the Quests tab is taller than the screen (about 1400 px). Objective text repeats the count the bar already shows ("0/8 ... 0 / 8"). Offered a trim |
| 6 | Pocket HUD | pass | Screenshot of the Buff tab (Find Minerals, untimed) |
| 7 | Seal watch | pass | Screenshot: Seal of Fury with a countdown, target portrait, seal icon on the health bar |
| 8 | Buffs and cooldowns | pass | Screenshot of the Bars tab with columns at 2 |
| 9 | Target and party | pass | Screenshot solo: own portrait, bar and line; Focus reads "--". Pet tab is n/a on a paladin |
| 10 | Raid cockpit | pass | Screenshot without a seal or target debuff, so the Seals card and target debuff card are empty in it |
| 11 | Reload: tabs, sliders, ticks, positions kept | pass (reported) | No screenshot |
| 12 | Locked windows: sliders, tabs, tick boxes | pass (reported) | No screenshot |

Spencer, 19 Dec 2026 00:31 UTC, with ten screenshots: "very good results - all worked. very nice. and
they look great." The screenshots are out of combat; the in-combat checks and steps 11 and 12 rest on
his statement that all worked.

## Changes after the first in-game pass

- 19 Dec 2026, revision `20261219T003411Z-f865c4b8`: Daily planner's Quests tab was taller than the
  screen with 27 quests. At Spencer's request it now lists only quests in progress (not complete,
  with at least one objective above 0) with their bars, then "Ready to hand in" as plain green
  titles. Made by an edit request through Studio (`req/planner.edit2.txt`); only the Quests page
  changed. The `quests` query has no tracked flag, so "tracked" is not possible without a query
  change. Checked under the stubs on the installed addon (default, stress, combat, every tab);
  not yet seen in game.
- Spencer's ten screenshots from the first pass are kept in `docs/screenshots/in-game-2026-12-19/`
  for possible use in the demo video (he asked for that). `05-...-before-trim.png` shows the old
  Quests tab.
- 19 Dec 2026 00:39 UTC: Spencer confirmed the trimmed Quests tab in game ("looks good", screenshot
  `11-daily-planner-quests-after-trim.png`): five in-progress quests with bars, seven titles ready
  to hand in, both checklists visible with ticks kept.

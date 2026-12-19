# Forever in-client testing

Owner: WoW addon workstream. Client: World of Warcraft: Forever, `## Interface: 16001`.

The addon was written and tested against API stubs (`tests/lua/addon/wow_stubs.lua`) under real
Lua 5.1, 5.3 and 5.4. Stubs prove the logic; they do not prove that a frame looks right, that a
texture path exists or that an API behaves the same in this client. Those things are only known
once they have been seen in the game, and the matrix below records what Spencer has seen.

## 0. Where the in-game run stands (19 Dec 2026)

Spencer has run Studio deployments in the Forever client. The bundled gathering example and the
corrupted-SavedVariables cases have not been run.

**Confirmed in game:**

- Deployed panels show after `/reload`: Professions, Character sheet, Bag counts and Buffs.
- The WoW-style window look: the tooltip border's corners line up, the border is tinted gold while
  unlocked, the title has its divider line, and text has the game's drop shadow.
- Bag counts by item name (the `items` query with `names`).
- Buff icons show their countdown timers (native aura timers).
- The mining tracker works and shows the skill bonus from gear (the `professions` query's `bonus`).
- Earlier the same day: weapon skills (Q2), spell cooldown Timers in and out of combat (Q9), and
  health and mana UnitBars (Q13).

**Confirmed with the panel set on 19 Dec 2026** (ten generated panels, results and notes in
[panel-set.md](panel-set.md), screenshots in
[screenshots/in-game-2026-12-19](screenshots/in-game-2026-12-19)). Spencer: "all worked".

- Seen in the screenshots (out of combat): the CharacterPortrait for the player and the target,
  Tabs, Grid, Icon, Timer and UnitBar, tick boxes with their tick art, and Sliders whose value
  changes the bars that read it (goal 80 on every Gathering run bar; Hero sheet repair warning at
  100 turning damaged pieces red).
- On his report, no screenshot: dragging sliders; tabs, slider values, ticks and window positions
  surviving `/reload`; sliders, tabs and tick boxes still working on locked windows; the panel set
  in combat.
- A redeployed panel (the trimmed Daily planner, revision `20261219T003411Z-f865c4b8`) showed with
  its ticks kept (screenshot 11).

**Not confirmed yet:** in-combat buff tracking in its restored form (below), and everything still
marked `untested` below.

**In-combat buff tracking:** in combat the game hides many buffs from addons. FrameCraft keeps
showing them: it remembers each buff it has read, and counts a recast from your own casts so the
timer restarts (a buff's length, once seen, is kept in SavedVariables, so it survives `/reload`).
The one condition is that a buff must have been seen out of combat once; a buff
FrameCraft has never read out of combat stays hidden while the game hides it. This tracking
was briefly taken out and is being put back, with docs/spec.md section 7 changed to allow it. It
has not been confirmed in game in its restored form (U9, Q8).

## 1. What was installed and where

`uv run --no-sync python scripts/package_addon.py --install` built `dist/FrameCraft/` and copied
it to:

```
D:\Blizzard\World of Warcraft\_forever_\Interface\AddOns\FrameCraft\
    FrameCraft.toc          generated: Interface 16001, SavedVariables FrameCraftDB,
                            X-FrameCraft-Schema 1, X-FrameCraft-Library 2.3.0, then the load order
    openui\*.lua            the OpenUI Lang runtime (lua/openui/files.txt)
    Library.lua             the component registry (lua/generated/Library.lua)
    framecraft\*.lua        the shared renderer core (lua/framecraft/files.txt)
    bootstrap.lua           addon helpers, secret-value guard
    persistence.lua         FrameCraftDB validation
    native_toolkit.lua      CreateFrame widgets, pooling, drag, measure, schedule
    bindings.lua            data source: runs queries, listens to their events and timers
    queries.lua             the query catalog: player, money, bags, items, professions, reputations, quests, durability
    diagnostic.lua          built-in fallback panel
    probe.lua               /framecraft probe: records the client's API into FrameCraftProbe
    Generated.lua           bundled example (the gathering dashboard from docs/spec.md)
    Main.lua                loader, slash commands
```

Nothing else in the game folder was touched: no other addon, no `WTF`, no SavedVariables.
Re-running `--install` replaces the runtime files and the `.toc`, removes runtime files that left
the build, and never overwrites an existing `Generated.lua` (after the first install that file
belongs to Studio's Deploy button).

The exact file list of the last install is whatever `FrameCraft.toc` in that folder lists.

Studio deployments have since replaced the installed `Generated.lua` (Professions, Character
sheet, Bag counts and Buffs on 18 Dec 2026), so the in-game revision and panels are Studio's. At
first install it was the bundled example with the panel id Studio derives for the gathering
example (`8d23053c-a085-52de-a0d2-46efdc4692b7`), so position and ticks carry over when
Studio or `uv run framecraft deploy-example gathering` deploys the same example later. Studio's
deploy target is already set to this folder (`uv run framecraft status` shows it).

After the first in-game check, prove the deployment path: run
`uv run framecraft deploy-example checklist`, switch to the game and type `/reload`. The
"Raid night" panel should replace the gathering dashboard, and `/framecraft status` should show
the new revision. `uv run framecraft rollback` only works from the second deploy onward.

## 2. Steps for Spencer

1. **Quit the client completely and start it again.** A new addon folder is only discovered at
   start. Do the same after any later `--install` that changed the `.toc` file list. (Later
   changes to `Generated.lua` only need `/reload`.) docs/spec.md section 3.1 and contracts section 2
   say new files and new addons need a restart; the wiki's TOC page claims current clients
   also pick up new files and whole new addons on `/reload`. Neither is verified for this
   client, so restart to be safe and tell us if `/reload` would have been enough.
2. On the character select screen open **AddOns** and make sure **FrameCraft** is listed and
   ticked. If it is shown as out of date, that is a finding: report the exact wording.
3. Keep **BugSack** enabled. Log in on any character, out of combat.
4. Look at chat and the screen (section 3), then run the matrix (section 5).
5. Report back what section 6 asks for.

## 3. What you should see

One chat line right after the loading screen:

```
FrameCraft: revision bundled-example-1, 1 of 1 panels drawn. /framecraft for commands.
```

and **one** window near the top left of the screen (about 40 px in, 140 px down), dark, with the
game's tooltip border (gold while unlocked) and a title with a divider line under it:

- **Normal case, "1 of 1 panels drawn":** the window is titled `Gathering dashboard`, 320 wide,
  and contains: a row with `Gold` and your money as `12g 34s 56c` on the left and `Bags` with
  `used / total` and a bar on the right; a gold `Materials` heading; two item trackers with a
  name, `count / goal` and a bar (item 3858 goal 50, item 7912 goal 20; the names are whatever
  those ids are in Forever, or `Item 3858` until the client has the item cached); a gold
  `Tonight` heading with three tick boxes: `Visit trainer`, `Gather materials`, `Check mail`.
- **Fallback case, "0 of 1 panels drawn":** the window is titled `FrameCraft 0.1.0` and lists
  `Revision: bundled-example-1`, `Deployed panels (1)`, `- Gathering dashboard` with the reason
  it was not drawn, then a self-test block: a gold coin icon with `Gold: 12g 34s 56c`, a green
  bar `Bags: used / total`, and a tick box `Tick me, then /reload: I should stay ticked`. This
  means the native layer works and the renderer or parser failed; send `/framecraft status`.

If Studio has already deployed something, the revision and panels are Studio's, not the bundled
example.

## 4. What to type

| Command | Expected |
|---|---|
| `/framecraft` | one line listing the commands |
| `/framecraft status` | version, deployed revision, library version, panel counts, one line per panel, skipped panels, last notes |
| `/framecraft lock` | border turns silver grey, windows cannot be dragged, clicks outside the tick boxes pass through to the game |
| `/framecraft unlock` | gold border, windows can be dragged again |
| `/framecraft hide` / `show` | all FrameCraft windows disappear / come back |
| `/framecraft toggle gath` | hides or shows the panel whose title starts with "gath" (or use the panel id) |
| `/framecraft reset` | positions, locks, hidden flags and ticks are cleared; windows jump back to the default place |
| `/fc status` | same as `/framecraft status`, if no other addon owns `/fc` (none of the currently installed ones does) |

## 5. Smoke matrix

Status values: `untested`, `pass`, `fail`, `partial` (some of the expected behaviour seen, the rest
not checked yet). A row is `pass` only when everything in its Expected column was seen. Results
carry who saw them and the date. Change them in place.

### 5.1 Load and Gate A

| # | Check | Expected | Status |
|---|---|---|---|
| A1 | Addon appears in the AddOns list for Interface 16001 | listed, enabled, not "out of date" | untested |
| A2 | Login with BugSack open | no FrameCraft errors | untested |
| A3 | Chat line after login | `revision bundled-example-1, 1 of 1 panels drawn` | untested |
| A4 | A window is visible | section 3, normal case | untested |
| A5 | Overwrite `Generated.lua` (Studio Deploy, or edit the `revision` string and a title by hand), then `/reload` | chat line and `/framecraft status` show the new revision; the window changes | partial. Spencer, 18 Dec 2026: Studio-deployed panels (Professions, Character sheet, Bag counts, Buffs) show after `/reload`; chat line and status output not reported |
| A6 | Put a syntax error into `Generated.lua`, `/reload` | BugSack shows the Lua syntax error for Generated.lua; FrameCraft still loads and shows the `FrameCraft 0.1.0` diagnostic window saying Generated.lua did not load | untested |
| A7 | In `Generated.lua` set one panel's `source` to `""` next to a valid panel, `/reload` | valid panel drawn; chat says `skipped panel N: no source`; no Lua error | untested |
| A8 | `/reload` ten times | still exactly one window per panel, no errors | untested |
| A9 | Quit and restart the client (the toc changed), then `/framecraft probe` out of combat, then `/reload` | chat line `probe saved: N of M candidate functions, ...`; no Lua error; `WTF\Account\<account>\SavedVariables\FrameCraft.lua` contains `FrameCraftProbe` | untested |

### 5.2 Every P0 component (bundled gathering dashboard)

| # | Component | Expected | Status |
|---|---|---|---|
| C1 | Panel | titled window, content not clipped at the bottom, solid (opaque) dark background, the game's tooltip border with its corners lined up, gold while unlocked, a divider line under the title | partial. Spencer, 18 Dec 2026: border corners line up, gold unlocked tint, title divider all correct; clipping and lock tint not reported |
| C2 | Row | Gold and Bags sit side by side with equal widths and a gap | untested |
| C3 | Column | Materials heading and the two trackers stack with even gaps | untested |
| C4 | Text | `Materials` is gold and larger (16); no text ends in an unexpected `...`; nothing overlaps | untested |
| C5 | ProgressBar | not in the bundled example: deploy any panel with `ProgressBar("Label", 30, 120)`; shows `30 / 120` and a quarter-full bar | untested |
| C6 | Checklist | three rows; clicking the box or its label toggles the tick; the tick texture is visible | pass. Spencer, 19 Dec 2026: tick boxes and ticks visible (panel set screenshot 11); toggling on his report |
| C7 | `money` query | `Gold: 69g 57s 24c` style text matches the backpack money display | untested |
| C8 | `bags` query | Bags bar `used / total` matches your bags (all equipped bags, backpack included) | untested |
| C9 | `items` query | one bar per tracked item with its icon at the left, the item name once cached, your carried count over 50; bar turns green at 50 | untested |
| C12 | `professions` query (examples/professions.oui) | one bar per profession with its icon, level / max matching the skill window, a gear or buff bonus shown as `level (+bonus) / max`; primary green, secondary blue | partial. Spencer, 18 Dec 2026: the Professions panel shows, and the mining tracker shows the bonus from gear; colours and a row-by-row match with the skill window not reported |
| C10 | Fonts | all text is readable in the standard game font with its drop shadow; no missing-font boxes | partial. Spencer, 18 Dec 2026: text shadow renders correctly |
| C11 | Textures | status bar fill is the standard bar texture, tick box and tick are the standard check box art, nothing is solid green (the client's "missing texture" colour) | pass. Spencer, 19 Dec 2026: panel set screenshots |

### 5.3 Live updates in place

| # | Action | Expected | Status |
|---|---|---|---|
| U1 | Buy or sell something at a vendor | gold amount changes within a moment, window does not flicker or move | untested |
| U2 | Loot, move or delete an item so free bag slots change | `used / total` and the bar update | untested |
| U3 | Gain or lose one of the tracked items (mail it, bank it, loot it) | tracker count and bar update | untested |
| U4 | Fresh login where a tracked item is not cached | shows `Item <id>` first, then the real name without a reload | untested |
| U5 | Enter combat with the panel visible | no errors, values keep showing or show `--`; never a wrong `0` | untested |
| U6 | Loot several things quickly (many bag events) | one smooth update, no error spam, no frame-rate hitch | untested |
| U7 | "Character sheet with my portrait, and gear and stats on separate tabs": switch tabs, `/reload` | portrait shows your character (not a question mark); only the chosen page shows; the tab is still chosen after `/reload` | pass. Spencer, 19 Dec 2026 (panel set): portrait and the chosen tab in the Hero sheet screenshot; tab switching and the tab surviving `/reload` on his report |
| U9 | "Bag counts for heavy mageweave bandage, superior healing potion and ice cold milk", then "My active buffs", in and out of combat | the right items (names as typed if not carried); every buff the game reports counts down; lasting buffs show a full bar; no buff twice; in combat no error, buffs the game hides keep showing and a recast restarts the countdown, for every buff seen out of combat once (section 0) | partial. Spencer, 18 Dec 2026: bag counts by item name work; buff icons show countdown timers; in-combat tracking not confirmed |
| U8 | "Mining tracker ... set the target amount with a slider": drag the slider, `/reload` | the label follows on release, every bar's maximum changes, the value survives `/reload`; no error from `SetThumbTexture` or `SetObeyStepOnDrag` | pass. Spencer, 19 Dec 2026 (panel set): the Gathering run screenshot shows goal 80 on every bar; dragging, the value surviving `/reload` and no slider errors on his report |

### 5.3b Every query (generate a panel per row in Studio, deploy, `/reload`)

Rows marked "classic global" read a function the probe found but whose return layout is not in the
client's `/api` docs; those are the most likely to show empty or zero values.

| # | Query | Request to try | Expected | Status |
|---|---|---|---|---|
| Q1 | `player` | "level and experience with rested" | level, xp / xpMax as in the XP bar | untested |
| Q2 | `skills` | "my weapon skills and defense" | ranks and +bonus as in the Skills tab; defense total | Spencer: matches (18 Dec 2026) |
| Q3 | `reputations` | "my reputations" | standings and progress as in the reputation tab | untested |
| Q4 | `quests` | "my quests with objectives" | quest titles, objectives `have / need` | untested |
| Q5 | `durability` | "gear durability" | percentages as in the armour figure | untested |
| Q6 | `equipment` (classic global: GetInventoryItemID, GetAverageItemLevel) | "my gear with item levels, coloured by quality" | every worn item, quality colours, average item level | untested |
| Q7 | `currencies` | "my currencies" | as in the currency tab | untested |
| Q8 | `auras` | "my buffs with time left" | buff icons and Timers count down on the game's own aura timers; lasting buffs show a full bar; in combat no error, and buffs the game hides keep showing and counting down, recasts included, once each has been seen out of combat (section 0) | partial. Spencer, 18 Dec 2026: buff icons show countdown timers; in-combat tracking not confirmed |
| Q9 | `cooldowns` + `Timer` | "cooldowns for Hammer of Justice and Lay on Hands" | Timer bars fill as the cooldown runs, time text counts down, "Ready" when done; in combat the bars and text keep counting and ready/on-cooldown colours stay right; `/framecraft status` shows "timers: N live, N run by the game" | Spencer, 18 Dec 2026: works in and out of combat after the userdata fix (library 2.1.0); before Timer every in-combat row read "Hidden" |
| Q10 | `group` + `UnitBar` | "party frames with health and role" (in a party) | members listed, health bars move in and out of combat, dead members marked; status shows "unit bars: N live, N from hidden values" in combat | untested |
| Q11 | `lockouts` (classic global: GetSavedInstanceInfo) | "raid lockouts" | as in the Raid Info window | untested |
| Q12 | `location`, `time` | "zone, coordinates, server time and daily reset" | coordinates change as you walk; reset counts down | untested |
| Q13 | `stats` + `UnitBar` | "character stats with health and mana bars" | numbers as in the character sheet; health and mana bars move in combat; stats never drop to 0 in combat | Spencer, 18 Dec 2026: health and mana UnitBars draw from hidden values (player health is secret even out of combat); the model drew stats as bars with maximum 1, fixed in the prompt |
| Q14 | `pvp`, `currencies` | "honor and kills" | honorable kills, Honor Points | untested |
| Q15 | `friends` (classic global: GetGuildRosterInfo for guild) | "online guild members" | names, levels, zones of online members | untested |
| Q16 | `pet` (classic global: GetPetExperience) + `UnitBar`, `mail` (GetLatestThreeSenders) | "pet status and new mail" | pet level and xp, pet health bar (`--` with no pet); mail senders | untested |

### 5.4 Drag, lock, visibility, persistence

| # | Action | Expected | Status |
|---|---|---|---|
| P1 | Drag the window by its title bar or background | moves, cannot be pushed fully off screen | untested |
| P2 | `/reload` after dragging | window is where you left it | pass. Spencer, 19 Dec 2026, on his report (panel set step 11, no screenshot) |
| P3 | Log out to character select and back in | same position | untested |
| P4 | `/framecraft lock`, try to drag, `/reload` | cannot drag; still locked after reload; tick boxes still clickable | partial. Spencer, 19 Dec 2026, on his report (panel set step 12): sliders, tabs and tick boxes work on locked windows; not dragging and staying locked after `/reload` not reported separately |
| P5 | `/framecraft hide`, `/reload`, `/framecraft show` | stays hidden across the reload, comes back on show | untested |
| P6 | Tick two checklist items, `/reload` | both still ticked | pass. Spencer, 19 Dec 2026: ticks kept (panel set step 11 on his report; screenshot 11 shows kept ticks) |
| P7 | Tick items, quit the client, start again | still ticked (SavedVariables written on logout) | untested |
| P8 | Deploy a panel whose content is taller (more checklist items) with the same id, `/reload` | top edge stays where it was; the window grows downward | untested |
| P9 | `/framecraft reset` | window returns to the default position, unlocked, visible, ticks cleared | untested |

### 5.5 Redeploy and removal (needs Studio or hand edits of Generated.lua)

| # | Action | Expected | Status |
|---|---|---|---|
| R1 | Redeploy the same panel id with a changed title or an extra component, `/reload` | new content, **same position, same ticks** for items that still exist | partial. Spencer, 19 Dec 2026: the trimmed Daily planner showed its new Quests page with its ticks kept (screenshot 11); position not reported |
| R2 | Redeploy with a checklist item removed, `/reload` | remaining ticks kept, the removed item's tick is forgotten | untested |
| R3 | Deploy a second panel, `/reload` | two windows; the new one opens offset from the default spot, not exactly on top | untested |
| R4 | Disable a panel in Studio, deploy, `/reload`; enable it again, deploy, `/reload` | window gone, then back at its old position with its ticks | untested |
| R5 | Deploy 21 or more enabled panels | at most 20 drawn; `/framecraft status` says how many were ignored | untested |

### 5.6 Corrupted SavedVariables

Edit `WTF\Account\<account>\SavedVariables\FrameCraft.lua` **while the client is closed** (the
addon and its tooling never write that file from outside the game; this is a manual test only).

| # | File content | Expected | Status |
|---|---|---|---|
| S1 | `FrameCraftDB = "garbage"` | addon loads, window at default position, `/framecraft status` has a note that saved settings were corrupted and reset, no Lua error | untested |
| S2 | `FrameCraftDB = { schemaVersion = 99, panels = {} }` | same as S1 | untested |
| S3 | valid file but one panel's `x = "left"` and `locked = "yes"` | that panel is at the default position and unlocked; its ticks are kept; other panels untouched | untested |
| S4 | file deleted | fresh start, no error | untested |
| S5 | file with a Lua syntax error | BugSack shows the client's own error for the SavedVariables file; FrameCraft starts fresh | untested |

## 6. What to report back

- The chat line from login and the full output of `/framecraft status`.
- Every BugSack entry that mentions FrameCraft, with the full text. Lua errors caught inside the
  addon are forwarded to BugSack too, prefixed `FrameCraft panel '...'`.
- A screenshot of the window(s), ideally one unlocked (gold border) and one locked.
- Which matrix rows failed, by number, and what you saw instead.
- Whether the first start needed a full restart or `/reload` was enough.
- The real names of items 3858 and 7912 in Forever (the example assumes they are gatherable
  materials; if they do not exist the trackers stay at `Item 3858`, `0 / 50`).

## 7. API surface and how sure we are

No template, no secure frame, no protected call, no `loadstring`: only `Frame`, `StatusBar`,
`CheckButton`, `Texture` and `FontString`, created unnamed. Three levels of confidence:

**In use by FatCooldowns on this client (its code or TRICKS.md):**
`CreateFrame("Frame" | "StatusBar")`, `SetPoint` / `ClearAllPoints` / `SetAllPoints` / `SetSize` /
`SetWidth` / `SetHeight` / `SetParent`, `Show` / `Hide` / `SetShown`, `SetMovable`,
`SetClampedToScreen`, `RegisterForDrag`, `StartMoving`, `StopMovingOrSizing`, `EnableMouse`,
`GetLeft` / `GetTop`, `SetFrameStrata`, `CreateTexture` + `SetColorTexture` / `SetTexture` /
`SetTexCoord` / `SetBlendMode`, `CreateFontString` + `SetFont` (returns false for a missing
file) / `SetText` / `SetTextColor`, `STANDARD_TEXT_FONT`, `SetStatusBarTexture`
(`Interface\TargetingFrame\UI-StatusBar`) / `SetMinMaxValues` / `SetValue` / `SetStatusBarColor`,
`RegisterEvent` + `OnEvent`, `OnDragStart` / `OnDragStop`, `PLAYER_LOGIN`, `BAG_UPDATE_DELAYED`,
`C_Timer.After`, `C_Container.GetContainerNumSlots`, `NUM_BAG_SLOTS`, `issecretvalue`,
`SlashCmdList` / `SLASH_*`, `## SavedVariables`, `print`,
`Interface\Icons\INV_Misc_QuestionMark`.

**Listed for the Forever flavour (1.60.2) on warcraft.wiki.gg, and used by other addons
installed in this client (BagSmith, Baganator, Syndicator, TheFishingLog, MiniMeter, Need),
not yet seen working in FrameCraft:**
`GetMoney`, `PLAYER_MONEY`, `C_Container.GetContainerNumFreeSlots` (returns free slots, bag
family), `C_Item.GetItemCount`, `C_Item.GetItemInfo` (item texture is return 10, nil until
cached), `C_Item.GetItemIconByID`, `GET_ITEM_INFO_RECEIVED` (itemID, success),
`PLAYER_ENTERING_WORLD`, `ADDON_LOADED`.
Used by those addons but only found on the wiki's generic widget pages (no per-flavour list):
`CreateFrame("CheckButton")`, `SetChecked`, `SetHitRectInsets`, `OnMouseUp`,
`FontString:SetJustifyH` / `SetJustifyV` / `SetWordWrap` / `GetStringWidth` /
`GetStringHeight` / `GetUnboundedStringWidth` / `GetFont` / `SetFontObject`,
`UnregisterEvent`, `IsLoggedIn`, `geterrorhandler`, `DEFAULT_CHAT_FRAME:AddMessage`,
`C_Timer.After(0, fn)`, `Interface\Buttons\UI-CheckBox-Up`, `Interface\Buttons\UI-CheckBox-Check`,
`Interface\MoneyFrame\UI-GoldIcon`.

**Seen working in FrameCraft in game (Spencer, 18 Dec 2026):**
the window border cut from `Interface\Tooltips\UI-Tooltip-Border` with the eight-number
`SetTexCoord` and tinted gold with `SetVertexColor` (corners line up); the title divider;
`FontString:SetShadowOffset` / `SetShadowColor`; the Cooldown countdown on buff icons (whether
it came from `C_UnitAuras.GetAuraDuration` or the plain-times fallback was not checked); `C_Spell.GetSpellCooldownDuration` on Timer bars; `StatusBar` taking hidden
health and mana values.

**Seen working with the panel set (Spencer, 19 Dec 2026):** `SetPortraitTexture` on the portrait;
`CheckButton:SetNormalTexture` / `SetPushedTexture` without a template drawing the check box and
tick art; the slider track from `UI-SliderBar-Border` and `UI-SliderBar-Background`. On his report:
tick boxes react to clicks (a template-less `CheckButton` gets `OnClick`).

**Unverified in client (no working call site found anywhere in this install, or behaviour we
rely on that no page states):**

| Item | Where | If it is wrong |
|---|---|---|
| `FontString:GetWrappedWidth` | measureText (only if the method exists) | falls back to `GetStringWidth` |
| `"HIGHLIGHT"` draw layer texture on the tick box, `Interface\Buttons\UI-CheckBox-Highlight` | check widget | no hover glow, or a green square on hover |
| `Interface\MoneyFrame\UI-SilverIcon`, `UI-CopperIcon`, `Interface\Icons\INV_Misc_Bag_08` | icon allowlist (not used by any P0 component) | green square for that icon name |
| `GameFontNormal` font object | last-resort font fallback only | unreachable unless both font files are missing |
| `"||"` draws a literal pipe in a FontString and in chat | every text that comes from a panel definition | panel text containing a pipe shows it doubled |
| `GetStringHeight` on a FontString with a width returns the wrapped height; `GetStringWidth` / `GetUnboundedStringWidth` on one without a width returns the natural width | measureText | wrapped text clipped or too much empty space; single-line text ending in `...` |
| A FontString stretched over a frame (`SetAllPoints`) wraps and clips to that frame | text widget | long text overflows its box |
| `SLASH_FRAMECRAFT2 = "/fc"` assigned at PLAYER_LOGIN (after the scan for other owners) is picked up | Main.lua | `/fc` unknown; `/framecraft` still works |
| Items 3858 and 7912 exist in Forever | bundled Generated.lua | trackers stay `Item <id>`, `0 / goal` |
| Money, bag and item-count reads are plain (not secret) values, in and out of combat | bindings.lua | values show `--` (unknown) while hidden; never an error, never a wrong 0 |
| Bags 0 to `NUM_BAG_SLOTS` are the backpack and the equipped bags in Forever (the wiki lists a keyring at -1 and bank tabs from 6) | bindings.lua | `used / total` does not match the bag display |
| A `.toc` with LF line endings and backslash paths loads | package_addon.py | addon not listed or files missing: report it, the script can switch |

## 8. Offline checks that back this file

```
uv run --no-sync pytest tests/lua/addon tests/python/addon
uv run --no-sync python scripts/package_addon.py            # build only
uv run --no-sync python scripts/package_addon.py --install  # build and copy to the game folder
```

- `tests/lua/addon/test_toolkit.lua`: create / setProps / setRect / release per widget kind,
  pooling, no leaked scripts, drag and lock, measure, schedule.
- `tests/lua/addon/test_persistence.lua`: validation, nested checklist state, corruption
  recovery, bounded retention, reset.
- `tests/lua/addon/test_bindings.lua`: money, bags, item, secret and missing values as unknown,
  debounce, unsubscribe.
- `tests/lua/addon/test_main.lua`: Generated.lua with invalid panels, fallback panel, renderer
  wiring, slash commands, what survives a reload.
- `tests/lua/addon/test_native_renderer.lua`: the real shared renderer on the native toolkit
  and data source, updates in place, checklist state through a reload, the bundled example
  end to end through Main.lua.
- `tests/python/addon/test_addon_package.py`: build layout, deterministic zip, install rules.
- `tests/python/addon/test_addon_lua.py`: the packaged files loaded in `.toc` order, no new
  globals except `FrameCraftDB` and `SLASH_FRAMECRAFT1/2`.

The stubs are strict (a method the widget type does not have fails the test, `SetText` without a
font fails, unknown events raise), but they are our reading of the API, not the client.

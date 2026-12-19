# FrameCraft

**A streaming OpenUI Lang runtime and native renderer written in Lua**, demonstrated as World of
Warcraft: Forever addon panels.

An entry for [BurnTheChat](https://www.burnthechat.com/leaderboard/?project=20231ded-52e9-42bd-a8a1-b7e798795893&utm_source=copy&utm_medium=social&utm_campaign=burn_the_chat&utm_content=20231ded-52e9-42bd-a8a1-b7e798795893) hackathon.

A model writes [OpenUI Lang](https://github.com/thesysdev/openui/tree/main/spec), a small
declarative language for UI. FrameCraft parses that text in Lua as it streams, validates it against
a component library, and draws native widgets. The model never writes Lua and no generated text is
ever executed: the program is data from the first byte to the last frame.

![Studio rendering a live model stream in the Lua preview](docs/screenshots/studio-live-stream.jpg)

*Studio during a real model stream, opened with `?dev` so the source and timings show. The panel in the preview is drawn by the Lua renderer running
in the page, while the OpenUI Lang source is still arriving on the right. In this run the model's
first text came after 2.98 s, the first component was on screen 90 ms later, and the stream ended
at 3.61 s.*

Hackathon entry for Burn the Chat, renderer track. The full specification this was built from is in
[docs/spec.md](docs/spec.md).

**Demo video:** [docs/video/framecraft-demo.mp4](docs/video/framecraft-demo.mp4) (69 s): a real
model stream in Studio, then the panels in the game. A shorter cut for players is
[docs/video/framecraft-for-players.mp4](docs/video/framecraft-for-players.mp4) (42 s). Credits and
how they were made: [docs/video/CREDITS.md](docs/video/CREDITS.md).

## What is in the box

| Part | Where | What it is |
|---|---|---|
| OpenUI Lang runtime | [lua/openui](lua/openui) | Pure Lua tokenizer, parser, streaming session, library validation and evaluator, plus `OpenUI.mount`, which runs actions, a host's tools and form state (level 2). No UI, no game globals, no I/O. Runs on Lua 5.1, 5.3 and 5.4. |
| Renderer core | [lua/framecraft](lua/framecraft) | Reconciles the result tree into widgets by stable instance path, does layout, and defines the components. Talks to a small toolkit interface, so it is not tied to WoW. |
| WoW addon | [addon/FrameCraft](addon/FrameCraft) | The toolkit implemented with native frames, 22 read-only game data queries (gold, bags, items, professions, auras, cooldowns, group and more), saved positions, checklist ticks and slider values. |
| Studio | [src/framecraft](src/framecraft), [studio](studio) | A local FastAPI and LangChain service plus a web page. It streams model text into the same Lua renderer running in a browser Lua VM, keeps a panel library, and deploys to the addon. |
| Component library | [library/library-spec.json](library/library-spec.json) | One OpenUI LibrarySpec. The model prompt and the Lua registry are both generated from it. |

## How it fits together

```
 Browser Studio                              WoW: Forever
┌────────────────────────────┐              ┌────────────────────────────┐
│ prompt, SSE consumer        │              │ FrameCraft addon            │
│ Lua VM (wasmoon, Lua 5.4)   │              │ game Lua (5.1)              │
│ preview toolkit (DOM)       │              │ native toolkit (CreateFrame)│
└─────────────┬──────────────┘              └─────────────┬──────────────┘
              │           the same Lua files               │
              └──── lua/openui    parse, validate, evaluate ┘
                    lua/framecraft  reconcile, layout, components

 Python service (localhost only)
   prompt ─> LangChain chat model ─> text deltas ─> SSE ─> Lua preview
                    ▲
        prompt generated from the LibrarySpec

   Deploy ─> validate in Lua ─> atomic write of Generated.lua ─> player types /reload
```

JavaScript in Studio only moves bytes, draws the rectangles and text Lua asks for, measures text and
reports clicks. It does not parse OpenUI Lang, validate a component, compute layout or decide which
widgets exist.

### The transport limit, stated plainly

WoW addons have no network or file access, so a token stream cannot reach the running game client.
**Live streaming is shown in the Lua preview in Studio. The game gets the finished panels through
`Generated.lua` and a manual `/reload`.** Studio never triggers a reload and never claims a panel
is loaded in the game. The preview VM is Lua 5.4 and the game is Lua 5.1; the shared code is written
for the common subset and the test suite runs it on 5.1, 5.3 and 5.4.

## Status

Tests, run on 19 Dec 2026:

- `uv run pytest`: 2006 passed, none skipped, which includes every level 1 and level 2
  conformance case on Lua 5.1, 5.3 and 5.4. `npm test` in `studio/`: 49 passed, 1 skipped (the
  stub-parser variant of the live-data test, since the stub parser does not run queries).
  `ruff` and `pyright` (strict) are clean. Both check the app code (`src`, `tests`, `scripts`);
  the one-off video scripts under `docs/` are left out.

Verified by hand on 18 Dec 2026:

- A real provider stream (OpenRouter, `deepseek/deepseek-v4.1-flash-1214`) rendered progressively in
  the Studio preview, and the output passed the deploy validator. Generating, and refining an
  existing panel with the design assistant, both worked.
- The packaged addon, loaded in `.toc` order under WoW API stubs on Lua 5.1, draws the bundled
  example and survives a deploy, a redeploy and a rollback.

Confirmed by Spencer in the Forever client on 18 Dec 2026 (details and the full checklist in
[docs/forever-testing.md](docs/forever-testing.md)):

- Panels deployed from Studio show after `/reload`: Professions, Character sheet, Bag counts and
  Buffs.
- The WoW-style window look renders correctly: the tooltip border's corners line up, it is tinted
  gold while unlocked, the title has its divider, and text has the game's drop shadow.
- Bag counts by item name work.
- Buff icons show their countdown timers.
- The mining tracker works and shows the skill bonus from gear.
- Weapon skills, spell cooldown Timers (in and out of combat) and health and mana bars, which the
  game hands over as hidden values, also work.

Confirmed by Spencer in the Forever client on 19 Dec 2026, with a set of ten panels generated from
plain-English prompts with no hand edits (details in [docs/panel-set.md](docs/panel-set.md),
screenshots in [docs/screenshots/in-game-2026-12-19](docs/screenshots/in-game-2026-12-19)):

- All ten panels pass. The screenshots show the CharacterPortrait drawing the player's own portrait
  and the target's, Tabs, Grid, Icon, Timer and UnitBar, and a Slider whose value recolours the
  bars that read it.
- Dragging a slider, tabs, slider values, checklist ticks and window positions surviving `/reload`,
  and sliders, tabs and tick boxes still working on locked windows, rest on his report ("all
  worked"); there are no screenshots of them. The screenshots are out of combat.
- A redeployed panel (the trimmed Daily planner) showed in game with its ticks kept.

Not verified yet:

- In-combat buff tracking in its restored form (buffs the game hides in combat keep showing) has
  not been confirmed on its own in game.
- Many rows of the row-by-row in-game checklist in
  [docs/forever-testing.md](docs/forever-testing.md) (rollback, `/framecraft reset`, party frames in
  a real party, the corrupted-settings cases) have not been run yet.
- No release tag yet.

In combat the game hides many buffs from addons. FrameCraft keeps tracking them: it remembers each
buff and counts recasts from your own casts. The one condition is that a buff must have been seen
out of combat once.

## OpenUI Lang conformance

Pinned upstream: [thesysdev/openui](https://github.com/thesysdev/openui) `spec/` at commit
`b8aa7986387325157c811a0bf2cb11e50ce156a0`, OpenUI Lang 1.0 (`language.md` revision 1.1), fixture
suite `1.0`. An unmodified copy is in [vendor/openui-spec](vendor/openui-spec).

Level 1 (parse, evaluate, report), every case on each Lua version:

| Area | Cases | Lua 5.1 | Lua 5.3 | Lua 5.4 |
|---|---|---|---|---|
| grammar | 7 | 7 | 7 | 7 |
| entry | 7 | 7 | 7 | 7 |
| streaming | 4 | 4 | 4 | 4 |
| evaluation | 9 | 9 | 9 | 9 |
| state | 5 | 5 | 5 | 5 |
| actions | 10 | 10 | 10 | 10 |
| editing | 5 | 5 | 5 | 5 |
| errors | 12 | 12 | 12 | 12 |
| **Total** | **59** | **59 passed** | **59 passed** | **59 passed** |

Level 2 (`interactions.json`, 12 cases in state and actions): **all 12 pass** on Lua 5.1, 5.3 and
5.4, through `OpenUI.mount` (`lua/openui/interact.lua`), which runs action plans, the host's tools
and form state. The production FrameCraft renderer and addon do not use `OpenUI.mount` yet: they run
their game-data queries through their own host (below) and run no OpenUI actions or mutations.

It does not claim full conformance with the specification. The details,
the deliberate choices where the spec leaves room, and the FrameCraft extensions are in
[docs/conformance.md](docs/conformance.md). Reproduce with:

```
uv run pytest tests/python/conformance
```

### Supported and not supported

The runtime can be used three ways, and what runs depends on which:

- A **plain session** (`OpenUI.new`, `OpenUI.parse`) parses, validates and evaluates. It runs
  nothing: queries and mutations read their defaults.
- A **mounted session** (`OpenUI.mount(session, host)`) adds level 2. It runs action plans, calls the
  host's tools for `Query` and `Mutation` statements, keeps form state and hands conversation and
  URL events to the host.
- **FrameCraft's host** (`lua/framecraft/renderer.lua`, used by the addon and the Studio preview) is
  an unmounted session created with `queries = true`, whose library declares 22 read-only game-data
  queries. The renderer runs each query against the game (or Studio's mock character), re-runs it
  when the game events it watches fire, and hands the result back with `session:setQueryResult`, so
  the panel redraws with live data.

| Feature | Status |
|---|---|
| Statements, comments, strings with escapes, numbers, booleans, null, arrays, objects | Supported |
| Component calls with positional arguments, nesting, references, forward references | Supported |
| Entry resolution (`root`, library root component) | Supported |
| Streaming at any byte boundary, with the same final result for any chunking | Supported |
| Library validation: unknown component, missing, extra, wrong type, enum, range, length, format | Supported |
| Expressions, operators, member access, built-in functions, `@Each`, custom functions | Supported |
| State declarations and defaults, bindings | Supported. The host changes state with `session:setState` (or `mount:setState`) and the next result reflects it. |
| Actions (`@Set`, `@Reset`, `@Run`, `@ToAssistant`, `@OpenUrl`, ...) | Plain session: evaluated to a serializable action plan, not executed. Mounted session: executed. |
| Edit merge and serialization back to source | Supported |
| `Query` statements | Plain session: parsed, read their defaults, listed in `result.unsupported` unless the library declares `tools`. Mounted session: run through the host's tools, and re-run when their arguments change. FrameCraft: run by the renderer against game data, re-run on game events. |
| `Mutation` statements | Mounted session only: run through the host's tools, with status, data and error. Otherwise parsed, never run, listed in `result.unsupported`. |
| Tools | Mounted session: synchronous Lua functions supplied by the host. FrameCraft: the 22 game-data queries. |
| Form state, conversation and URL actions | Mounted session. The events go to the host's `onEvent`. |
| MCP | Not supported |
| Reactive updates | The runtime does not watch values itself: a result is a snapshot of the current state and query results, and the host reads it again after a change. Scanning and parsing are incremental. FrameCraft's renderer does this re-read on every state change and query result. |
| Limits (source bytes, statements, nodes, depth, evaluation steps) | FrameCraft extension, error `limit-exceeded` |

Other limits of the mounted session (tools are synchronous, `refreshSeconds` is listed but not
timed, no `query-cycle` detection) are in [docs/conformance.md](docs/conformance.md).

In the FrameCraft panels themselves, the interactive pieces are the checklist and tabs, which keep
their ticks and choice in component-local state, and the slider, which writes its state variable
through `session:setState` so every expression reading it updates. The FrameCraft library declares
no actions, so its panels have no OpenUI actions to run.

## Components

Library `framecraft` version 2.3.0, root `Panel`.

| Component | Signature | Notes |
|---|---|---|
| Panel | `Panel(title, children, width?)` | Root window. Movable and lockable in game. |
| Column | `Column(children, gap?)` | Up to 60 children, so it suits a list built with `@Each`. |
| Row | `Row(children, gap?)` | |
| Text | `Text(content, size?, color?, icon?)` | Colour by name or hex. `icon` is a game icon id from a query row. |
| ProgressBar | `ProgressBar(label, value, maximum, color?, icon?)` | |
| Timer | `Timer(label, timer, color?, icon?)` | `timer` is a key from a query row (`cooldowns` rows). The game runs the bar and its time text from its own duration object, so it keeps counting in combat. |
| UnitBar | `UnitBar(label, unit, kind?, color?, icon?)` | Health or power of `player`, `target`, `pet`, `focus`, `party1`-`4`, `raid1`-`40` or a `group` row's `unit`. The game's values go straight to the bar, so it stays right in combat. |
| Grid | `Grid(children, columns?, gap?)` | Rows of 1 to 4 equal cells (default 2); up to 40 children. |
| Tabs | `Tabs(tabs, children)` | Two to five named pages; only the chosen page is drawn. The choice is saved, and hidden pages keep their checklist ticks. |
| Icon | `Icon(icon?, size?, label?)` | A game icon id from a query row, 12 to 64 px, with an optional caption; a question mark while the id is missing. |
| CharacterPortrait | `CharacterPortrait(unit?, size?)` | The client draws the unit's portrait (`SetPortraitTexture`), refreshed every 2 s; the preview shows a placeholder. |
| Checklist | `Checklist(title, items)` | Ticks are saved by the addon (account-wide SavedVariables). |
| Slider | `Slider(label, $state, min, max, step?)` | Writes a state variable declared as `$goal = 50`; other components read `$goal`. The value is handed over when the mouse button comes up and saved with the panel. |

Live game data comes from 22 read-only queries (`library/library-spec.json`, `tools`):
`player`, `money`, `bags`, `items`, `professions`, `skills`, `reputations`, `quests`, `durability`, `equipment`, `currencies`, `auras`, `cooldowns`, `group`, `lockouts`, `location`, `time`, `stats`, `pvp`, `friends`, `pet` and `mail`. A program reads
one with `name = Query("tool", {args}, {defaults})`, then uses its fields in expressions, `@Each`
and the custom functions `@Money`, `@Duration` and `@Percent`. The game re-runs a query when its
events fire; Studio answers the same queries from a labelled mock character.

```text
root = Panel("Gathering dashboard", [overview, materials, goals], 320)
overview = Row([gold, bagSpace])
gold = Text("Gold: " + @Money(money.copper), 12, "gold")
bagSpace = ProgressBar("Bags", bags.used, bags.total)
materials = Column([heading, tracked])
heading = Text("Materials", 16)
tracked = Column(@Each(items.rows, "i", ProgressBar(i.name, i.count, 50, i.count >= 50 ? "green" : "blue", i.icon)))
goals = Checklist("Tonight", ["Visit trainer", "Gather materials", "Check mail"])
money = Query("money", {}, {copper: 0})
bags = Query("bags", {}, {used: 0, free: 0, total: 1, rows: []})
items = Query("items", {itemIds: [3858, 7912]}, {rows: []})
```

There are no secure buttons, macros, scripts, frame paths or free-form API names in the library, and
there is no way for a program to reach one. The preview uses mock character data and says so on
screen. Professions, reputation, power and cooldowns are queries now, and the spec's P1 layout and control
components (portrait, icon, grid, tabs, slider) are built in library 2.3.0 and have been seen working
in the game.

## Run Studio

Needs [uv](https://docs.astral.sh/uv/). Python 3.14 is fetched by uv.

```
uv sync --locked
uv run framecraft serve
```

Then open http://127.0.0.1:8765/.

- **With a model.** Set `OPENROUTER_API_KEY` in your environment (or in a `.env` file, see
  [.env.example](.env.example)). The default model is
  `openrouter:deepseek/deepseek-v4.1-flash-1214`. `FRAMECRAFT_MODEL` and `FRAMECRAFT_MODELS` choose
  others; `anthropic:` and `openai:` ids work with their own keys.
- **Without a key.** Example mode: the checked-in examples replay into the same Lua renderer in
  small chunks, and the panel library and deployment work. A replay is labelled as a replay, not as
  a model stream.

The key stays in the Python process. It is never sent to the page, put in a URL, logged or written
into deployed data. The service listens on loopback only and checks Host, Origin and a CSRF token.

## Game names

Generation knows the game's exact item and spell names when the data directory holds
`gamedata.json.gz`. Before each generation the service finds the items and spells a request
mentions ("heavy mage weave bandages" finds Heavy Mageweave Bandage, item 8545) and sends them to
the model as a `<game_names>` data block, so panels ask for items by their real names instead of
guessed ids. Without the file, generation works as before.

The file is built from your own client, so ids and spellings match the build the panels run on.
It is not checked in. To build it (Windows, .NET 10 runtime), with
[TACTSharp](https://github.com/wowdev/TACTSharp) `TACTTool` and
[DBC2CSV](https://github.com/Marlamin/DBC2CSV):

```powershell
# list.txt holds:  1572924;ItemSparse.db2  and  1990283;SpellName.db2  (FileDataID;name)
TACTTool.exe -p wowf -r eu -d "D:\Blizzard\World of Warcraft" -m list -i list.txt -o db2
DBC2CSV.exe db2\ItemSparse.db2 db2\SpellName.db2 "D:\Blizzard\World of Warcraft\_forever_\Cache\ADB\enUS\DBCache.bin"
uv run python -m framecraft.cli gamedata db2 --build "wowf 1.60.1.71542"
```

`-p` is the client's product (`wowf` is the Forever client; `wow_classic_era` and so on for the
others). Passing `DBCache.bin` applies the client's hotfixes. Rows the client keeps but players
never see (`Deprecated ...`, `Test ...`) are dropped. Restart Studio after building it.

## Install the addon

1. Build it: `uv run python scripts/package_addon.py`. This writes `dist/FrameCraft/` and
   `dist/FrameCraft-0.1.0.zip`.
2. Extract the `FrameCraft` folder into the Forever AddOns folder, for example
   `D:\Blizzard\World of Warcraft\_forever_\Interface\AddOns\`. On the development machine
   `uv run python scripts/package_addon.py --install` does this, and it never overwrites an
   existing `Generated.lua`.
3. Quit and restart the game (a new addon is only found at start), enable FrameCraft, and log in.
   The bundled "Gathering dashboard" example should appear.
4. Point Studio at the folder once: `uv run framecraft target "<path to AddOns\FrameCraft>"`.
5. Deploy from Studio, or from the command line with `uv run framecraft deploy-example checklist`,
   then type `/reload` in game. `uv run framecraft rollback` restores the previous deployment.

Deploy writes exactly one file, `Generated.lua`, inside the configured addon folder, through a
validated atomic replace. It never touches the `.toc`, the addon runtime, other addons or
SavedVariables. The addon is built for `## Interface: 16001`.

## Use the runtime on its own

Every Lua file is a chunk called with `(name, ns)` and hangs its exports on the shared `ns` table,
which is how WoW loads addon files. Load the files listed in `lua/openui/files.txt` in order, then:

```lua
local OpenUI = ns.OpenUI

local session = OpenUI.new({ library = myLibrary })   -- a normalized LibrarySpec table
session:append('root = Panel("Hello", [line, bar])\nline = Te')   -- any byte boundary
local early = session:getResult()      -- early.root is the Panel already; "line" is still pending

session:append('xt("Streaming")\nbar = ProgressBar("Done", 3, 5)\n')
session:finish()

local result = session:getResult()
-- result.root        tree of { type, props, statementId, path }
-- result.errors      diagnostics with code, statement, component, path, line and col
-- result.unresolved  names used but not defined yet
```

To draw it, add `lua/framecraft/files.txt` and hand the renderer a toolkit and a data source:

```lua
local panel = ns.FrameCraft.Renderer.new({
  panelId = "demo", title = "Demo",
  toolkit = toolkit,   -- create / setProps / setRect / release / measureText / schedule
  data    = data,      -- get / subscribe / unsubscribe
  store   = {},        -- persisted component state
})
panel:append(chunk)    -- as often as chunks arrive
panel:finish()
```

Three toolkits exist: native WoW frames ([addon/FrameCraft/native_toolkit.lua](addon/FrameCraft/native_toolkit.lua)),
the browser preview ([studio/lua/preview_toolkit.lua](studio/lua/preview_toolkit.lua)) and a recording
mock for tests ([lua/testing/mock_toolkit.lua](lua/testing/mock_toolkit.lua)). Writing a fourth means
implementing the interface in [docs/contracts.md](docs/contracts.md) section 5. The Python side is
separate again: [src/framecraft/generation.py](src/framecraft/generation.py) is a plain LangChain
`astream` loop that forwards text deltas as server-sent events, and any other producer of OpenUI
Lang text would do.

## Develop and test

```
uv run pytest                              # Lua tests on 5.1, 5.3, 5.4 and all Python tests
uv run ruff check . && uv run ruff format --check .
uv run pyright
uv run python scripts/build_registry.py --check
cd studio && npm test
```

There is no Lua binary to install. Tests run real PUC Lua through `lupa`
([src/framecraft/luart.py](src/framecraft/luart.py)). CI runs the same commands
([.github/workflows/ci.yml](.github/workflows/ci.yml)).

| Path | Contents |
|---|---|
| `lua/openui`, `lua/framecraft`, `lua/generated`, `lua/testing` | Shared Lua: runtime, renderer, generated registry, test mocks |
| `addon/FrameCraft` | Addon-only Lua and the bundled `Generated.lua` |
| `src/framecraft` | Python: API, generation, deployment, panel library, registry, Lua host, CLI |
| `studio` | Web page, preview toolkit, vendored Lua VM |
| `library`, `examples` | LibrarySpec and example programs |
| `tests` | Lua tests, Python tests, upstream conformance runner |
| `docs` | [spec](docs/spec.md), [contracts](docs/contracts.md), [conformance](docs/conformance.md), [in-game test plan](docs/forever-testing.md) |
| `vendor/openui-spec` | Pinned upstream specification and fixtures |

## Known problems

- In the real client, dragging sliders, clicking tick boxes, saved positions and locking are
  confirmed by report rather than by screenshot, and the row-by-row checklist in
  [docs/forever-testing.md](docs/forever-testing.md) is mostly not run yet (see Status).
- In-combat buff tracking only knows a buff that has been seen out of combat at least once.
- A required prop that fails validation on the root component leaves nothing to render (this is
  the OpenUI rule). A panel title over 80 characters does this.
- The first deployment cannot be rolled back, because there is no earlier Studio deployment.
- Evaluation re-runs over the whole tree when a result is read after new input. Scanning and
  parsing are incremental. A very large single statement can lag slightly until the stream ends.
- The page loads the shared Lua from the service at `/lua/`, but Studio's own Lua files
  (`studio/lua`) are embedded in a generated module. After editing them, run `npm run sync-lua` in
  `studio/`; `npm test` fails when the module is stale.
- Preview character data is mock data. Item names in the preview are placeholders.

## Licence and credits

FrameCraft is released under the [MIT licence](LICENSE). The OpenUI specification and fixtures in
`vendor/openui-spec` are MIT licensed by their authors, and so is
[wasmoon](https://github.com/ceifa/wasmoon), the Lua VM used by the preview. World of Warcraft is a
trademark of Blizzard Entertainment; this project is not affiliated with Blizzard.

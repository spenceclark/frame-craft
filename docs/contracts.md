# FrameCraft cross-workstream contracts

Status: v1, 18 December 2026. Owner: the foundation workstream. If a contract here blocks you or is wrong,
message the foundation thread instead of working around it or editing files you do not own.

The product plan is `docs/spec.md` (Spencer's specification, kept verbatim; it was `README.md` until the
project README was written).
This file only pins the interfaces between workstreams.

## 0. Ground rules for the shared checkout

All workstreams edit the same folder (`E:\Code\FrameCraft`) on `main`, at the same time.

- Edit only the paths your workstream owns (section 9). Read anything.
- Never run `git stash`, `git checkout`, `git switch`, `git reset`, `git clean`, `git restore` or `git add -A`.
  Do not commit or push unless Spencer asks you to; if he does, stage only your own paths.
- Root files (`pyproject.toml`, `uv.lock`, `.python-version`, `pyrightconfig.json`, `.gitignore`,
  `.env.example`) belong to foundation. Do not run `uv add` or `uv lock`. Need a dependency? Ask foundation.
  `uv sync` and `uv run ...` are fine.
- Python is 3.14 through uv (`uv run python`, `uv run pytest`). The `python` on PATH is 3.10; do not use it.
- No `lua` binary is installed. Lua runs through `lupa` (real PUC Lua 5.1, also 5.3 and 5.4) via
  `framecraft.luart` (section 2).
- Only write inside the repo. The one exception is the addon workstream's dev install into
  `D:\Blizzard\World of Warcraft\_forever_\Interface\AddOns\FrameCraft` and the deployment writer's
  `Generated.lua` inside that folder.

## 1. Pinned upstream

- OpenUI spec and fixtures: `vendor/openui-spec/` (copy of `spec/` from github.com/thesysdev/openui,
  commit `b8aa7986387325157c811a0bf2cb11e50ce156a0`, MIT, see `vendor/openui-spec/PIN.md`).
- `language.md` is document revision 1.1; the fixture suite is `fixtures/1.0/`. We target the 1.0 fixtures.
- WoW Forever: `## Interface: 16001` (confirmed from the installed FatCooldowns `.toc`).
  Forever lessons: `D:\Blizzard\World of Warcraft\_forever_\Interface\AddOns\FatCooldowns\TRICKS.md`.

## 2. Lua code conventions (everything under `lua/`, `addon/`, `studio/lua/`)

One source tree runs in three hosts: WoW (Lua 5.1), the Python harness (lupa, 5.1, 5.3 and 5.4), and the
browser preview VM (5.3 or 5.4). Write for the intersection.

**Module registration.** No `require`, no new globals. Every file starts with the WoW vararg and hangs
its exports on the shared namespace:

```lua
local _, ns = ...
local OpenUI = ns.OpenUI            -- created by lua/openui/init.lua (first file)
OpenUI.Lexer = {}
```

`ns.OpenUI` is the language runtime, `ns.FrameCraftLibrary` the generated registry, `ns.FrameCraft` the
renderer and addon code. Non-WoW hosts load each file as a chunk and call it with `("FrameCraft", ns)`.

**Load order** is data, not code. Each directory has a `files.txt` (one file name per line, load order,
`#` comments). Owners edit only their own `files.txt`:

1. `lua/openui/files.txt`
2. `lua/generated/Library.lua`
3. `lua/framecraft/files.txt`
4. `addon/FrameCraft/files.txt` (WoW only; `Generated.lua` before `Main.lua`)

`scripts/package_addon.py` writes the `.toc` from these lists, so adding a file needs a full client
restart, not `/reload`.

**Portable subset.**

- Allowed globals: `assert error ipairs next pairs pcall select tonumber tostring type setmetatable
  getmetatable rawget rawset rawequal string table math`. Use `local unpack = unpack or table.unpack`.
- Forbidden everywhere in shared code: `loadstring load dofile loadfile require setfenv getfenv os io
  debug package coroutine`, `goto`, `//`, bitwise operators, `\x..` `\z` `\u{}` string escapes,
  `table.getn`, `math.pow`, `string.gfind`, `#` on tables with holes.
- Numbers: never show a number or build a key with bare `tostring` or `..` (5.3+ prints `3.0`). Use
  `OpenUI.util.formatNumber(n)`, or `FC.Util.key(arg)` for data-source keys. `string.format("%d", x)` only with `math.floor(x)`.
- WoW globals (`CreateFrame`, `C_*`, ...) only under `addon/FrameCraft/`.
- Generated or user text is always data. Nothing in the runtime compiles or evaluates it as Lua.

**Running Lua.** `framecraft.luart.LuaHost` loads the lists above into a sandboxed runtime:

```python
from framecraft.luart import LuaHost

host = LuaHost(version="5.1", groups=("openui", "library", "framecraft"))
result = host.call("OpenUI.parse", source, host.ns.FrameCraftLibrary)  # dotted path under ns
data = host.to_python(result)  # JSON-like; OpenUI.null -> None
```

Command line: `uv run python -m framecraft.luart script.lua [--lua 5.4] [--groups openui,library]`
runs a script chunk with `("FrameCraft", ns)`. Lua test suites: any `tests/lua/**/test_*.lua` is picked
up by `uv run pytest tests/lua` and run under 5.1 and 5.4 (section 8).

## 3. Library registry

Source of truth: `library/library-spec.json`, an OpenUI LibrarySpec (`vendor/openui-spec/prompt.md`
section 2): `id: "framecraft"`, `version: "1.0.0"`, `root: "Panel"`. Positional order is the key order of
each component's `properties`. Extra validation uses plain JSON Schema keywords (`minimum`, `maximum`,
`minLength`, `maxLength`, `minItems`, `maxItems`, `enum`, `default`, `format`, object `required`). `x-category` on a component is one of
`layout | display | interactive | game`.

`framecraft.registry` (Python) loads a LibrarySpec and converts it to the **normalized library table**
below. `scripts/build_registry.py` writes it to `lua/generated/Library.lua` as `ns.FrameCraftLibrary`
(checked in; a test fails when it is stale). The same converter turns the upstream fixture
`library.json` into a table for conformance runs: `registry.load_spec(path)`,
`registry.normalize(spec)`, `LuaHost.to_lua(...)`.

```lua
ns.FrameCraftLibrary = {
  id = "framecraft", version = "1.0.0", root = "Panel",
  componentOrder = { "Panel", "Column", ... },
  components = {
    Panel = {
      name = "Panel", description = "...", category = "layout",
      props = {                                  -- positional order
        { name = "title",    required = true,  schema = { kind = "string", maxLength = 80 } },
        { name = "children", required = true,  schema = { kind = "array", items = { kind = "component", names = { ... } } } },
        { name = "width",    required = false, schema = { kind = "number", minimum = 160, maximum = 600 } },
      },
    },
  },
  functions = { Upper = { params = { <prop>... }, returns = <schema> } },   -- custom functions
  actions   = { CopyToClipboard = { params = { <prop>... } } },             -- custom actions
  tools     = { items = { name = "items", args = { <prop>... } } },        -- query catalog (optional)
}
```

Schema nodes (`$ref`s are already resolved and classified, Lua never parses JSON pointers):

| kind | extra fields |
|---|---|
| `string` | `enum`, `const`, `minLength`, `maxLength`, `format` |
| `number` | `minimum`, `maximum`, `integer` (true for JSON Schema `integer`) |
| `boolean` | |
| `array` | `items` (schema, optional), `minItems`, `maxItems` |
| `object` | `properties` (map name to schema, optional), `required` (list of names, optional) |
| `component` | `names` (list). Per language.md 8.4 a component-only slot accepts any component |
| `action` | `names` (list) or `any = true` |
| `anyOf` | `options` (list of schemas) for mixed unions |
| `any` | no constraint |

A prop may also carry `default` (plain value) and `binding = true` (signature says `$binding<...>`).
String `format` is checked through `library.formats[name](value) -> boolean` when the host registered
one (FrameCraft registers `color`); unknown formats pass.

A value that breaks one of these rules is a `type-mismatch` (language.md 8.4). A list longer than
`maxItems` is truncated and reported. Per language.md section 8, a required prop that fails on the
entry component leaves nothing to render (`no-root`), so keep constraints on required root props loose.

## 4. OpenUI runtime API (`lua/openui`, layer 1, no UI)

```lua
local OpenUI = ns.OpenUI
OpenUI.null                       -- unique sentinel for an explicit null (never Lua nil in arrays)
OpenUI.array(t)                   -- marks t as an array (so an empty array is not an empty object) and returns it
OpenUI.isArray(t)                 -- true for tables marked by OpenUI.array
OpenUI.util.formatNumber(n)

local session = OpenUI.new({
  library   = lib,                -- normalized library table (section 3)
  limits    = { maxSourceBytes = 65536, maxStatements = 256, maxNodes = 256, maxDepth = 24,
                maxEvalSteps = 50000 },                    -- optional, these are the defaults
  state     = { ["$name"] = value },                       -- initial values for declared state, optional
  functions = { Upper = function(args) return ... end },   -- custom function implementations, optional
  queries   = true,                                        -- extension: the host runs queries, optional
  interactive = true,                                      -- extension: set by OpenUI.mount, optional
  onUpdate  = function(result) end,                        -- after append/finish when anything changed
})
session:append(chunk)             -- any byte boundary, any size
session:finish()                  -- host signals end of stream
session:getResult()               -- see below; valid after every call
session:getDiagnostics()          -- same list as result.errors
session:getSource()
session:setState(name, value)     -- host writes a state variable; the next result re-evaluates;
                                  -- nil restores the declared default (null if none)
session:setQueryResult(name, v)   -- extension (queries = true): the latest result of query statement
                                  -- `name`, as OpenUI values; nil forgets it and the defaults return
session:setInteractive()          -- extension: list queries and mutations for a host that runs them
session:setMutationState(name, s) -- extension (interactive): { status, data, error } of a mutation
session:dispose()

OpenUI.parse(source, library, opts)   -- batch: new + append + finish, returns result
OpenUI.summarize(result)              -- canonical fixture form (fixtures/1.0/README.md) as Lua data
OpenUI.serialize(result, library)     -- result back to OpenUI Lang text (entry is always named root)
OpenUI.merge(current, patch)          -- edit merge of two programs (language.md section 7)
OpenUI.validateRules(rules, value)    -- form validation rules; OpenUI.Regex.test backs `pattern`
OpenUI.isNode(v) / isAction(v) / isBinding(v) / isObject(v)
OpenUI.fromLua(v)                     -- host data to OpenUI values: 1..n tables become arrays, other
                                      -- tables objects (string keys), nil/NaN/functions null

-- Level 2 (lua/openui/interact.lua): runs what a click or typing does. Pure Lua, no UI.
local mount = OpenUI.mount(session, {
  tools   = { name = function(args) return result end },  -- read at call time; raise to fail; sync
  onEvent = function(event) end,  -- { type, humanFriendlyMessage, params?, formName?, formState }
  onError = function(err) end,    -- tool-not-found, tool-error, runtime-error (also mount:getErrors())
  forms   = { Form = "name" },    -- component type -> the prop that names its form (this default)
})
mount:start()                     -- after session:finish(): runs the queries
mount:find(statementId)           -- node, nearest form name (current tree)
mount:findPath(path)              -- the same by node.path
mount:run(node, prop, formName?)  -- runs the Action in node.props[prop] (default "action") in order
mount:setState(name, value)       -- a two-way binding wrote; re-runs queries whose arguments changed
mount:setField(formName, componentType, name, value)   -- an unbound input wrote; nil form = page
mount:formState(formName)         -- what an event carries (language.md section 6.3)
mount:sync()                      -- re-runs queries after the host wrote state on the session itself
```

`OpenUI.mount` makes the session interactive: from then on every finished result has
`result.mutations` and, when the library has no `tools`, `result.queries`, each entry
`{ statementId, tool, args }` with the arguments evaluated with the current state; neither is listed
in `unsupported`, and a mutation reference reads the latest `setMutationState` value. `mount:run`
reads each action again from the latest tree right before it runs. `@Set` and `@Reset` write the
session's state, `@Run` calls the mutation's tool (a missing tool or a raise sets
`{ status = "error" }` and stops the plan) or fetches a query again, and `@ToAssistant`, `@OpenUrl`
and library actions go to `onEvent`. Tool errors stay on the mount and never reach `result.errors`.
The FrameCraft renderer and addon do not call `OpenUI.mount` yet: the FrameCraft library declares no
actions, and its one bindable prop (`Slider.value`) writes through the renderer's own
`session:setState` call.

Result (fields are always present unless marked optional):

```lua
result = {
  root       = node or nil,       -- nil when nothing renders
  errors     = { { source = "parser", code = "missing-required", statementId = "ore", component = "ProgressBar",
                   path = "/maximum", message = "...", hint = "...", severity = "warning" (optional),
                   line = 3, col = 7 (optional) } },
  unresolved = { "name", ... },   -- sorted
  orphans    = { "name", ... },   -- sorted
  statements = { "root", ... },   -- statement names in source order
  state      = { ["$name"] = value },
  incomplete = false,             -- input ended inside an unclosed string or bracket
  finished   = false,             -- finish() was called
  fatal      = false,             -- a fatal error: nothing renders
  nodeCount  = 0,
  unsupported = { ... },          -- Mutation statements, and Query statements when the library has
                                  -- no `tools`: parsed, never run (empty for an interactive session)
  mutations  = { { statementId = "save", tool = "createTicket", args = { title = "Bug" } } },
                                  -- optional: interactive sessions only, once the stream has finished
  queries    = { { statementId = "items", tool = "items", args = { itemIds = { 3858 } },
                   refreshSeconds = 30 (optional) } },     -- only when the library has `tools`, or the
                                  -- session is interactive; filled once the stream has finished,
                                  -- valid queries only
}
node = {
  type        = "Panel",
  props       = { title = "Gathering", children = { node, node }, width = 320 },   -- by prop name
  statementId = "root",           -- when this component is the value of a named statement, else nil
  path        = "root/children:2" -- instance path, see below
}
```

`node.path` is an opaque string. It is unique within one tree, and stable for the same logical node
across `append` calls: resolving a forward reference or appending array elements must not change the
path of any node that was already there (derive it from source positions, not from the filtered child
index). A statement used in two places yields two nodes with the same `statementId` and different paths.
Exceeding a limit is reported as an error with code `limit-exceeded` (FrameCraft extension, fatal;
the error also carries `limit`). After a source or statement limit, `append` drops further chunks, so
`getSource()` is truncated. An evaluation limit (nodes, depth, steps, text) met while streaming is
held until `finish()`, which evaluates once more. `invalid-statement` (FrameCraft extension, not
fatal) marks a statement with no usable expression. Upstream error codes and recovery rules are in
language.md section 8. `error.line` and `error.col` refer to the prepared program text (after code
fence and marker stripping), not to the raw model response.

Queries (FrameCraft extension of language.md section 6.1). When the library declares `tools`, each
`Query(tool, args, defaults, refreshSeconds?)` statement is checked: an unknown tool is
`tool-not-found` (the hint lists the tools), and the arguments object is checked against the tool's
`args` like component props (`missing-required`, `type-mismatch`, `unknown-prop`, path `args/<name>`).
These are errors, so the program is not deployable. The session never fetches anything: once the
stream has finished, `result.queries` lists the valid queries with their evaluated arguments, and the
host hands results back with `setQueryResult`. A reference to a query reads its latest result, else
its defaults. When results push the program over an evaluation limit, the session retries with every
list cut (halved, up to eight times), adds a `data-truncated` warning, and does not make that limit
failure sticky: the next, smaller result renders again.

Streaming cost: scanning and parsing are incremental, evaluation re-runs when a result is read after
the parse state changed. A pending statement larger than 4096 bytes is re-read only after it grew by
1/16, so a result can lag inside one very large statement; `finish()` is always exact.
Deliberate choices where the spec leaves room are listed in `docs/conformance.md`.

## 5. Renderer core (`lua/framecraft`, layer 2, shared by game and preview)

The renderer owns the OpenUI session, reconciliation by `node.path`, layout (measure and arrange),
and the component definitions. It talks to the outside only through a **toolkit** (widgets) and a
**data source** (game values). The addon implements both natively, Studio implements both for the
preview, `lua/testing/` has recording mocks for tests.

```lua
local FC = ns.FrameCraft
local panel = FC.Renderer.new({
  panelId = "uuid", title = "Gathering",
  library = ns.FrameCraftLibrary,
  toolkit = toolkit, data = dataSource,
  store   = {},                    -- this panel's persisted local state: plain data only (nested tables with
                                   -- string keys; boolean, number and string leaves). See 5.3.
  onDiagnostics = function(result) end,
})
panel:append(chunk)  panel:finish()   -- streaming path
panel:setSource(source)               -- deployed path: one chunk plus finish
panel:destroy()
```

`FC.isDeployable(result) -> boolean, reason` is the single rule for "this result may be saved and
deployed" (finished, not incomplete, has a root, no errors other than warnings, nothing unresolved).
Studio's Deploy/Save gate and `framecraft.validate` both call it.

### 5.3 Persisted panel state

The renderer writes into `store` and nothing else. Current shape (hosts must keep nested tables
intact when they validate or reload it):

```lua
store = {
  components = {
    [stateKey] = {                  -- stateKey = the node's statementId, else its path
      checked = { ["Check mail"] = true, ... },   -- Checklist: ticked item labels
    },
  },
}
```

A host may drop anything that is not a table, string, number or boolean, and may cap sizes. State of
components that no longer exist is pruned by the renderer once a program has finished.

### 5.1 Toolkit interface

Widgets are flat: every widget is created under a root window and positioned in that window's content
coordinates (origin top left, y grows downward, WoW UI units). Containers (Row, Column) are layout only.

```lua
toolkit:createRoot(panelId) -> root           -- movable top-level window; the toolkit owns position, lock, visibility
toolkit:setRootProps(root, { title = "..." })
toolkit:setRootSize(root, width, height)      -- content size decided by layout
toolkit:destroyRoot(root)

toolkit:create(root, kind, key) -> widget     -- kind: "text" | "bar" | "check" | "icon" | "rect" | "timer" | "unitbar" | "slider"; key = node path plus a role suffix
toolkit:setProps(widget, props)               -- complete prop table for that kind, see below
toolkit:setRect(widget, x, y, w, h)
toolkit:on(widget, event, fn)                 -- "toggle" (check): fn(checked); "click"; "change" (slider): fn(number), once per drag, on release
toolkit:release(widget)                       -- hide, clear anchors and scripts, return to pool

toolkit:measureText(text, size, maxWidth) -> width, height    -- maxWidth nil means single line
toolkit:schedule(fn)                          -- run fn once on the next frame/tick (renderer coalesces updates through this)
```

Widget props (colors are `{ r, g, b, a }` in 0..1, already validated; `nil` means theme default):

| kind | props |
|---|---|
| `text` | `text`, `size`, `color`, `align` (`"left" | "center" | "right"`), `wrap` (boolean) |
| `bar` | `value`, `max`, `color`, `text` (overlay label, optional) |
| `check` | `label`, `checked` |
| `icon` | `texture` (allowlisted name: `question`, `gold`, `silver`, `copper`, `bag`, `check`; anything else draws `question`) or `itemId`, `size`, optional `timer` (a timer key, as for `timer` widgets: the game draws its cooldown swipe and countdown on the icon) |
| `rect` | `color` (flat background or divider) |

The renderer never destroys and recreates widgets for a node whose path and kind are unchanged.
Text props are data: the native toolkit doubles `|` before it reaches a FontString, so panel text
cannot start a WoW UI escape sequence (color, texture or hyperlink codes).

### 5.2 Data source interface

```lua
data:get(topic, arg) -> value or nil          -- plain values only; nil means unknown or unavailable (never 0)
data:subscribe(topic, arg, fn) -> token       -- fn() when the value may have changed
data:unsubscribe(token)
data:query(tool, args) -> table or nil        -- one run of a catalog query (library-spec.json "tools")
data:watch(tool, args, fn, refreshSeconds) -> token   -- fn() when the result may have changed;
                                              -- refreshSeconds (at least 1) adds a timer; unsubscribe ends it
```

Queries are how panels read the game (library 2.3.0). The renderer runs a data source's queries when
it has both `query` and `watch`: after the stream finishes it calls `query` for every entry of
`result.queries`, passes the result through `OpenUI.fromLua` to `session:setQueryResult`, and runs it
again on the next frame after `fn()` fired (many firings, one run). A result equal to the last one
(deep compare) does not repaint, so `query` must build fresh tables every call. `nil` means unknown:
the last result stays, or the defaults before the first one. A query that raises is reported once
through `onError` and reads as unknown. The renderer unsubscribes every watch on `destroy` and when a
query leaves the program or its arguments change.

The game side (`addon/FrameCraft/queries.lua`) builds every row field by field from guarded reads, so
no secret value or API table reaches a panel, and keeps results within the library's limits: names
are never null, text is cut to 80 bytes, every maximum is at least 1, lists stop at 40 rows. Studio's
`MockData` answers the same queries from a fixture; money, bags and item counts can be poked.

The topics below are the v1 interface, kept for hosts; no component of library 2.3.0 reads them.

| topic | arg | value |
|---|---|---|
| `money` | none | copper, number |
| `bags` | none | `{ used = n, total = n }` |
| `item` | itemId | `{ count = n, name = string or nil, icon = texture or nil }` |
| `profession` (P1) | name | `{ level = n, max = n }` |
| `reputation` (P1) | factionId | `{ name = s, value = n, max = n, standing = s }` |

Opaque (secret) game values never go through `data:get` or a query result. A query row that has a
time the game may hide carries a plain timer key instead (`timer = "cooldown:853"`). The `Timer`
component passes the key to a `timer` widget; the native toolkit asks `Addon.Timers.read(key)` for
`{ status = "running" | "ready" | "unknown", duration, remaining, total, fill }` and hands the game's
duration object straight to `StatusBar:SetTimerDuration` and its remaining seconds to
`FontString:SetFormattedText`, both of which take secrets (spec section 7; FatCooldowns `TRICKS.md`).
`remaining` and `total` are plain or nil. A shared 0.1 s ticker refreshes live timers; nothing in
the view, the props or a log ever holds the duration object. Studio's preview toolkit reads the
same state from `MockData:timer(key)` with plain numbers and draws a bar.

Health and power work the same way. Query results carry no health or power numbers; the `UnitBar`
component passes a key such as `"health:party1"` to a `unitbar` widget, and the native toolkit asks
`Addon.Timers.readUnit(key)` for `{ status = "known", value, max }` (either may be secret; only
listed unit tokens are accepted) and hands them to `SetMinMaxValues`, `SetValue` and
`SetFormattedText("%d / %d")`. Plain values are written as `3,420 / 4,211`. Studio reads
`MockData:unit(key)`. A query whose plain fields the client hides (`stats`) returns nil, so the
panel keeps its last result rather than a wrong 0.

Library 2.3.0 adds two widget props and one kind. An `icon` widget with `portrait = "<unit>"` asks
the client to draw that unit's portrait (`SetPortraitTexture`; units as for `readUnit`, anything
else falls back to `player`) and redraws it every 2 seconds; the preview shows a labelled
placeholder. A `slider` widget takes `{ value, min, max, step }` (step 0 means free) and reports
`"change"` with the new number once the drag ends; the toolkit's own `SetValue` never reports. The
`Slider` component sends that number to `view:setState(name, value)` when its value is bound to a
state variable (`$goal`); the renderer stores it in `store.state[name]`, calls
`session:setState` and re-evaluates, and a new renderer created with the same store starts from
the saved values. `Tabs` keeps its choice in `view:state(inst).selected` and marks the state of
hidden pages as kept so it is not pruned.

Aura rows carry `timer = "aura:<unit>:<auraInstanceID>"`. `Timers.read` answers it from
`C_UnitAuras.GetAuraDuration` (the bar drains: `fill = false`), with plain `remaining` and
`total` from `GetAuraDataByAuraInstanceID` when readable; an aura whose plain duration is 0 reads
`{ status = "steady" }` (a full bar, no text), and one that is gone reads `unknown`. In combat the
client hides many auras (a nil read, or no name), so a nil read there means "can't tell": the
query keeps each aura it saw before, with its name, icon and instance id, until its known expiry
passes, and `Timers.read` counts down from that expiry. Out of combat every read is the truth. A buff
first cast during a fight is counted from the player's own `UNIT_SPELLCAST_SUCCEEDED` (skipped
when `UNIT_SPELLCAST_SENT` named someone else), using the length the game showed for that buff
before (`FrameCraftDB.auraLengths`, learned out of combat). Its row's timer is `cast:<spellID>`. The `items`
query also takes `names`: each is matched, case-insensitively, against the item links in the bags,
then against the client's item cache (`C_Item.GetItemInfoInstant`); an unmatched name gives
`{ itemId = 0, name = <as asked>, count = 0 }`, never a guessed item.

## 6. Deployed file and addon manifest

`Generated.lua` (written only by the deployment service, through `framecraft.lua_literal`):

```lua
-- Generated by FrameCraft Studio. Do not edit.
local _, ns = ...
ns.generated = {
    schemaVersion = 1,
    libraryVersion = "2.3.0",
    revision = "20261218T141500Z-3f9a1c2e",
    panels = {
        { id = "uuid", title = "Gathering", source = "root = Panel(...)\n..." },
    },
}
```

`FrameCraft.toc` carries the fields the deployment target check reads:

```
## Interface: 16001
## Title: FrameCraft
## Version: 0.1.0
## SavedVariables: FrameCraftDB, FrameCraftProbe
## X-FrameCraft-Schema: 1
## X-FrameCraft-Library: 2.3.0
```

A valid deployment target is a directory named `FrameCraft` that contains `FrameCraft.toc` with a
matching `X-FrameCraft-Schema` and an existing regular file `Generated.lua`. The addon loads
`ns.generated`, validates each panel on its own, and keeps only local state in
`FrameCraftDB = { schemaVersion = 1, seq = n, panels = { [id] = { point, x, y, locked, hidden, state = {}, seen = n } } }`.
`seq` counts loads and `seen` is the last load a panel id was present in, so settings of panels that
were retired long ago can be aged out.

`FrameCraftProbe` is written only by `/framecraft probe` (`addon/FrameCraft/probe.lua`): a read-only
record of which game functions, events and documented APIs this client has, used to write data
queries. The addon never reads it back, and nothing outside the game writes it.

`scripts/package_addon.py` builds `dist/FrameCraft/` (shared Lua under `openui/`, `Library.lua`,
`framecraft/`, the addon files, the `.toc`) and `dist/FrameCraft-<version>.zip`. `--install` copies the
build to the Forever AddOns folder but never overwrites an existing `Generated.lua` there.

## 7. Python and HTTP contracts

- `framecraft.config`: shared constants (paths, limits, schema and library versions, default addon dir).
- `framecraft.lua_literal.dumps(value) -> str`: the only way Python produces Lua source from data.
- `framecraft.validate`: `validate_source(source) -> ValidationReport` in process, and the fixed
  command `python -m framecraft.validate` for untrusted input: raw OpenUI source on stdin (at most
  64 KiB), one JSON object on stdout
  `{"ok": bool, "errors": [...], "unresolved": [...], "orphans": [...], "incomplete": bool, "node_count": n}`,
  exit code 0 valid, 1 invalid, 2 harness failure. `ok` means: finished, not incomplete, not fatal,
  no errors other than `severity = "warning"`, no unresolved names. Callers add their own timeout.
- `framecraft.api:create_app()` (generation workstream) builds the FastAPI app, applies Host/Origin and
  CSRF checks to every mutating request for all routers, serves `studio/` (or `studio/dist/` when it
  exists) at `/`, the shared Lua tree read-only at `/lua/`, and includes
  `framecraft.deployment_api.router` (deployment workstream) when it imports.
- Default bind `127.0.0.1:8765` (`FRAMECRAFT_PORT` overrides the port). Start with `framecraft serve`
  or `uv run python -m framecraft.api`.
- The default addon folder is only a candidate: nothing is written until the user confirms it once with
  `POST /api/deployment/target` or `framecraft target PATH`. `DeployResult.target_path` is the full
  path of the written `Generated.lua`.

Model ids are `provider:model`. Providers: `openrouter` (any OpenRouter model id, key `OPENROUTER_API_KEY`,
served through the LangChain OpenAI integration against `https://openrouter.ai/api/v1`), `anthropic`
and `openai`. `FRAMECRAFT_MODEL` is the default and `FRAMECRAFT_MODELS` the allowlist. With neither set
the default is `config.DEFAULT_MODEL` (`openrouter:deepseek/deepseek-v4.1-flash-1214`). A model is offered
only when its provider key is in the environment (process environment first, then `.env`); with none,
Studio runs in example mode. `framecraft.generation.build_chat_model` is the only place a model is built.

Endpoints (JSON; errors are `{"error": {"code": "...", "message": "...", "details": ...}}` with a 4xx/5xx status):

| Method and path | Request | Response |
|---|---|---|
| `GET /health` | | `{"status": "ok", "generation": bool, "lua": bool}` |
| `GET /api/session` | | `{"csrf_token": "..."}`; send it as `X-FrameCraft-Token` on POST/PUT/DELETE |
| `GET /api/library` | | the LibrarySpec plus `{"lua_files": ["/lua/openui/init.lua", ...]}` in load order |
| `GET /api/models` | | `{"models": [{"id", "label"}], "default": id or null}` |
| `GET /api/examples` | | `{"examples": [{"name", "title", "source"}]}` from `examples/*.oui` |
| `POST /api/generate` | `{"prompt", "existing_source": str or null, "model_id": str or null, "assistant": bool (optional, default false: run the design assistant first)}` | SSE: `start`, `delta` (`seq` from 0), `done`, `error` as in `docs/spec.md` section 8. A request refused before streaming is a JSON error with an HTTP status instead |
| `GET /api/panels` | | `{"panels": [Panel]}` |
| `GET /api/panels/{id}` | | `Panel` |
| `POST /api/panels/{id}/duplicate` | | `Panel` (201, starts disabled) |
| `POST /api/panels` | `{"title", "source", "enabled": bool, "prompt": str (optional, default "")}` | `Panel` (201); 422 with diagnostics when invalid |
| `PUT /api/panels/{id}` | any of `title`, `source`, `enabled`, `prompt` | `Panel` |
| `DELETE /api/panels/{id}` | | 204 |
| `GET /api/deployment` | | `DeploymentStatus` |
| `POST /api/deployment/target` | `{"path"}` | `DeploymentStatus` |
| `POST /api/deployment` | `{"expected_library_version", "expected_revision": str or null (optional; when present a mismatch is 409)}` | `DeployResult` |
| `POST /api/deployment/rollback` | | `DeployResult` |

```
Panel            = {"id", "title", "source", "enabled", "created_at", "updated_at",
                    "status": "draft" | "deployed" | "modified", "prompt": str}
DeploymentStatus = {"target": {"path", "valid", "message"} | null, "deployed_revision": str | null,
                    "deployed_at": str | null, "pending_changes": bool, "can_rollback": bool,
                    "library_version": str}
DeployResult     = {"revision", "target_path", "panel_count", "message": "Written. Type /reload in WoW."}
```

`prompt` is the description the panel was generated from (trimmed, at most 4000 characters,
`""` when unknown). Studio saves it with the panel and puts it back in the prompt box when the
panel is loaded. It stays in Studio: it is not written to `Generated.lua` and changing it does not
make a deployed panel `modified`. Panels saved before it existed read as `""`.

Studio data lives in `config.data_dir()` (`FRAMECRAFT_DATA_DIR`, default `<repo>/.framecraft/`, git-ignored).

## 8. Tests and checks

- `uv run pytest` runs everything. Python tests live in `tests/python/<workstream>/`.
- Lua suites: `tests/lua/<area>/test_*.lua`. Each file is a chunk called with `("FrameCraft", ns, T)`, so it starts with `local _, ns, T = ...`:
  `T.test(name, fn)`, `T.eq(actual, expected, msg)` (deep), `T.ok(value, msg)`, `T.raises(fn)`, `T.fail(msg)`.
  Leading comment lines configure the load: `-- groups: openui` or
  `-- groups: openui,library,framecraft,testing` picks the groups (default: all four), and
  `-- load: tests/lua/addon/wow_stubs.lua, addon/FrameCraft/files.txt` loads further repo-relative
  files (or every file of a `files.txt`) in order after the groups. Each `T.test` shows up as one
  pytest case per Lua version (5.1, 5.3, 5.4).
- `uv run ruff check .`, `uv run ruff format --check .`, `uv run pyright` must stay clean for the paths you own.

## 9. Ownership

| Workstream | Owns |
|---|---|
| Foundation and renderer core | root files, `docs/contracts.md`, `README.md`, `docs/spec.md`, `vendor/`, `library/`, `examples/`, `lua/generated/`, `lua/framecraft/`, `lua/testing/`, `scripts/build_registry.py`, `src/framecraft/{__init__,config,luart,lua_literal,registry,validate}.py`, `tests/lua/conftest.py`, `tests/lua/framecraft/`, `tests/python/foundation/` |
| OpenUI Lua runtime | `lua/openui/`, `tests/lua/openui/`, `tests/python/conformance/`, `docs/conformance.md` |
| WoW addon | `addon/FrameCraft/`, `scripts/package_addon.py`, `tests/lua/addon/`, `tests/python/addon/`, `docs/forever-testing.md` |
| Deployment and panel library | `src/framecraft/{deployment,panels,deployment_api,cli}.py`, `tests/python/deployment/` |
| Generation service | `src/framecraft/{api,generation,prompts,stream,agent}.py`, `tests/python/generation/` |
| Studio and live preview | `studio/`, `tests/lua/studio/` |

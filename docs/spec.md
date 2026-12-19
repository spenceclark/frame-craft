# FrameCraft — technical specification

**Status:** Revised hackathon MVP (v2), 18 December 2026 — direct addon deployment  
**Track:** Burn the Chat — Renderer  
**Working title:** FrameCraft / OpenUI for WoW  
**One-liner:** Describe the interface you want, render it live in Lua, and deploy it to World of Warcraft as a persistent, reactive addon panel.

## 1. Product and success criteria

Build a genuine streaming OpenUI Lang runtime and native renderer in Lua, demonstrated with World of Warcraft: Forever (Interface 16001). A player describes a utility panel in natural language. LangChain generates OpenUI Lang using a prescribed library. A Lua renderer turns that stream into interface components; the completed definition is written to a predefined data file in a single installed WoW addon, picked up on the next player-initiated /reload. The resulting panel reads permitted game data locally, updates independently of the LLM, and persists across sessions.

The renderer is the primary deliverable; the generation app is a reference host, not the main product.

### MVP acceptance

- A nontrivial OpenUI Lang program is parsed and rendered in Lua, without executing generated code.
- A real model response progressively produces visible frames in a live preview, before the response completes.
- The same source definition and Lua parser, component validation and layout logic run in the actual Forever client.
- A deployed panel appears after /reload, can be moved, locked and reopened, and retains its local settings across redeployment and game sessions.
- At least one panel contains reactive game-backed components and another includes local interactive state (e.g. checklist).
- Someone with no model key can install the addon and deploy checked-in examples from Studio; a preloaded example also works immediately after installation.
- Someone with a model key can start the local generator and reproduce live generation.
- README explicitly reports supported OpenUI version/features, fixture results, transport limitation and known problems. Do not claim full specification conformance unless all applicable upstream fixtures pass.

### Non-goals

No combat automation, automated gameplay actions, generated macros, unrestricted Lua execution, arbitrary game API invocation by a model, external game-memory reading, client injection, external input automation, or bypassing restrictions on combat information. No need to replace existing action bars/unit frames, build a hosted service, distribute on CurseForge, implement every OpenUI component/expression, or support every WoW flavour on day one.

## 2. User journeys

### Generate and deploy
1. Install FrameCraft once, with an empty or example-filled Generated.lua already referenced by its .toc. Start/restart the WoW client for initial discovery.
2. Launch local FrameCraft Studio in browser. Configure the existing FrameCraft addon folder once; validate it against the known addon manifest.
3. Enter a prompt, such as “Create a compact panel with my bag capacity, gold, mining progress and a checklist for tonight.”
4. Select a configured provider/model (optional for a single-provider first version).
5. Press Generate. Show live rendered preview alongside raw OpenUI Lang; permit cancel. Show mock-data status.
6. When generation finishes and validation passes, save the panel in Studio and enable **Deploy to WoW**. The Python service writes all enabled panels into the pre-existing Generated.lua file in the configured addon folder.
7. Switch to WoW. Type `/reload` manually. The new native panel appears, without pasting anything or configuring the panel in-game. Existing position and checklist state survive when the panel ID is unchanged.
8. Studio shows deployed-to-disk status and a reminder to reload; it cannot confirm the game has loaded the file. The addon can optionally show its loaded deployment revision via `/framecraft status`.

### Iterate and manage
In Studio, supply the current definition and a follow-up instruction: “Make the bags display a progress bar, and add a materials checklist.” Generate a complete replacement program for MVP. Preview and explicitly deploy it under the same stable panel ID, or save it as a separate panel. Manage a library of named panels: enable/disable, rename, duplicate, delete, deploy and undo last deployment. Changes to drafts do not affect the current deployed file until Deploy is clicked. No in-game editor/import dialogue is required.

### Offline
A bundled Generated.lua example runs with no Studio or model key. Studio's no-key example mode can deploy other bundled examples. Existing panels remain usable with no connection or credentials. No automatic export of character data.

## 3. Architecture

```
Browser Studio                       WoW Forever
┌──────────────────────┐             ┌─────────────────────────┐
│ Prompt + live preview │             │ Native Lua environment  │
│ SSE consumer         │             │ Generated.lua           │
│ Lua VM (preview)     │             │ SavedVariables          │
└──────────┬───────────┘             └────────────┬────────────┘
           │                                      │
           └──── shared Lua parser, validation ────┘
                 layout, component definitions
                    │                      │
               preview adapter       native WoW adapter

 Python 3.14 service:
 user request -> LangChain model -> raw text deltas -> SSE preview
                    ↑
          generated OpenUI library prompt
                           │
 explicit Deploy -> validated panel manifest -> atomic Generated.lua
                                         (player then types /reload)
```

- **openui-lua:** pure Lua 5.1-compatible tokenizer, parser, AST, reference resolver, schema validation and incremental tree reconciliation. No game globals, network, UI or filesystem dependency.
- **framecraft-wow:** thin addon integration, native widget factories, layout adapter, game data subscriptions, deployment manifest loader and local settings persistence.
- **framecraft-studio:** Python generation host, local panel library, deployment service, minimal web frontend, Lua preview environment. JS transports data into VM and displays controls; it must not independently implement OpenUI parsing or compose the generated UI using React.
- **Shared registry:** one versioned component manifest (OpenUI-compatible LibrarySpec where supported). Generate a Lua data-table representation and a model prompt from it at build time. Never deserialize executable model input inside WoW.

The preview uses fixture/mock character data; the in-game version uses permitted local APIs. Keep identical semantics across the two targets, but visual fidelity of a browser emulator is not assumed. No automatic input simulation, memory access, or game bridge is necessary.

### 3.1 Direct deployment contract (P0)

The Python service owns an explicitly configured existing addon directory, selected by the local user. It writes only Generated.lua within that directory and never modifies the .toc, addon runtime, other addons, or game SavedVariables. Package a pre-existing Generated.lua in the addon ZIP and list it before Main.lua in the .toc so future updates to that file need only /reload. New files/addons may require a full client restart, so no new file per panel.

Illustrative generated file (the actual writer uses deterministic, safely escaped Lua string literals):

```lua
-- Generated by FrameCraft Studio. Do not edit.
local _, ns = ...
ns.generated = {
    schemaVersion = 1,
    libraryVersion = "2.3.0",
    revision = "local-deployment-id",
    panels = {
        {
            id = "gathering-dashboard",
            title = "Gathering",
            source = "root = Panel(\"Gathering\", [gold])\ngold = Text(@Money(cash.copper))\ncash = Query(\"money\", {}, {copper: 0})",
        },
    },
}
```

- The model outputs only OpenUI Lang; Python writes the fixed Lua assignment/table wrapper using a trusted serializer. All model- or user-controlled values remain data. Escape quotes, backslashes, control characters and line endings correctly, use UTF-8 with Lua 5.1-compatible byte escapes as needed; do not interpolate into source code or use a fixed Lua long-bracket delimiter that input could terminate. Test adversarial strings and Unicode with a real Lua interpreter.
- Only deploy complete, validated definitions. The server must not trust a browser validation flag alone: invoke a trusted local Lua 5.1-compatible validation harness on the same runtime and library, using stdin/data-only input and a fixed command, bounded by time and size. This can be a bundled or separately installed interpreter; document it as a deployment dependency. Validation failures leave the existing file untouched.
- Serialize the complete enabled panel set, not a series of partial writes. Keep a draft and last-committed manifest in Studio's own local data directory; use stable UUID-style IDs and separate draft status from deployed status.
- Confirm the target exists, is the expected FrameCraft folder with matching manifest/version and Generated.lua is an existing regular file. Resolve and confine paths, reject symlink/reparse-point escapes and unexpected targets. Never accept an output path from the model or generation request.
- Use a temporary sibling file, flush and close, then atomic replacement (os.replace); keep a local last-known-good snapshot before replacement. Handle Windows file-lock/permission errors without deleting the current file. Serialize deployments with a lock/revision check. On rollback, validate and republish the previous complete manifest.
- Report revision, target path and "Written — type /reload in WoW"; don't claim successful in-game loading. Do not trigger reload automatically.
- When the addon loads, validate version and each definition independently; skip invalid panels with bounded diagnostics. SavedVariables retain only local state keyed by stable ID, not the authoritative source. Studio controls deployed panel membership and source; WoW controls positioning, lock/visibility and local interaction state. Never write to SavedVariables externally.
- If the user deploys while in combat, remind them to reload when safe. No automated combat detection or reload signalling is required.

A CLI command to deploy a checked-in example and restore the previous deployment is a useful minimal independent installation/test path.

## 4. Streaming strategy and competition risk

WoW addons have no ordinary outbound HTTP/sockets or filesystem I/O. A real token stream into the live WoW client is not possible through normal addon APIs. Treat this as a platform limitation, not a research blocker. Streaming is demonstrated in Studio, native rendering in the game.

1. First attempt: investigate integration and licensing of [wow-addons-sandbox](https://github.com/srrmke/wow-addons-sandbox) (verify licence and actual capabilities before bundling). Feed LangChain text deltas to a function exposed by the Lua addon in the emulator; use the same native widget calls as the game.
2. Fallback: a browser-embedded Lua VM, with a minimal mock-frame adapter that turns Lua-issued update commands into visible preview widgets. The Lua runtime must genuinely render the stream; JS is merely the drawing surface.
3. If neither preview route works in the available time, deliver a Lua CLI/test harness with real model chunks and working native deployment via /reload; describe lack of graphical live streaming rather than implying it works.

Demonstrate actual provider token streaming into the Lua preview and honestly show the reload deployment boundary. A replay of a completed definition does not constitute model streaming. Proceed with this architecture; acceptance against the detailed track rules is not guaranteed, but it is not a prerequisite for starting development.

**Early spike:** validate the direct deployment path first by replacing an existing Generated.lua and manually reloading Forever. In parallel use a delayed, multi-chunk fixture to render a root with a heading and populate unresolved children. Repeat with a real provider's stream; prove first UI appears before the final chunk. Deploy the same program in Forever.

## 5. OpenUI Lang runtime

Pin an exact upstream specification commit and fixture version in README and CI. Target OpenUI Lang 1.0 for MVP; do not silently claim support for newer grammar. The reference implementation and fixtures, rather than a private invented DSL, determine language behaviour.

### P0 supported syntax and semantics

- Newline-delimited assignments, valid identifiers, comments and source preparation as required by the chosen spec.
- Strings including escape sequences, numbers, booleans, null, arrays, objects.
- Named value references and component calls, positional arguments, nested expressions/components within the supported grammar, and forward references.
- Entry resolution according to the pinned spec (root and library root component).
- Partial stream processing, unresolved references tracked separately from final errors.
- Component registry validation: unknown components, missing or extra parameters, wrong types, invalid property values; safe handling of invalid subtrees.
- Stable node identity; reused component references must not alias one native frame into conflicting parents. Use stable instance paths in addition to statement IDs.
- Cycle detection, bounded depth/node count, useful diagnostics with source positions.
- Final result independent of chunk boundaries.

Implementation:
- Incremental scanner tracks strings/escapes, delimiter depth and completion boundaries. Network chunks are arbitrary; never assume a complete line or valid UTF-8 boundary per chunk.
- Commit complete statements as available; resolve against known symbols and reconcile the reachable tree. Preserve stable siblings and local input state when references resolve later. Avoid rendering incomplete invalid expressions.
- Run final validation at end-of-stream; distinguish incomplete input, unresolved names and invalid arguments.
- Store source and diagnostics, never evaluate the program with `loadstring`, dynamically compile Lua or expose arbitrary method dispatch.
- Use a distinct null sentinel if Lua nil would lose array positions. Keep AST types explicit in Lua tables.
- Coalesce rendering work per frame/tick if deltas are frequent.

### P1 (in order of fixture value)

- State declarations, expressions over ordinary local values, standard built-in functions.
- State-only actions and supported form components using the exact pinned action syntax.
- Full streaming recovery and editing cases.
- Query/Mutation, general host tools and conversation actions are deliberately deferred unless there is a clear safe local use case.

For MVP, a checklist can manage component-local state rather than pretending to implement all OpenUI state/actions. Unsupported grammar must produce explicit diagnostics. Maintain a coverage matrix by fixture area (grammar, entry, streaming, evaluation, state, actions, editing, errors). Report counts and skipped cases.

### Suggested Lua public API

Names below are project API proposals, not upstream APIs.

```lua
local session = OpenUI.new({
    library = FrameCraftLibrary,
    adapter = adapter,
    onDiagnostics = diagnosticsHandler,
})
session:append(chunk)
session:finish()
session:getDiagnostics()
session:dispose()
```

Also provide batch `OpenUI.parse(source, library)` and a normalized tree representation for test assertions. Use the same streaming pathway for deployed sources (one chunk plus finish).

## 6. Component library

Exact signatures are initial design choices. Validate argument types, dimensions, colours and ranges. Required arguments precede optional ones. Use ordinary colour names or normalized hex; convert to native colours within the adapter. Existing positional order must remain backward-compatible.

| Priority | Component | Proposed signature / behaviour |
|---|---|---|
| P0 | Panel | Panel(title: string, children: component[], width?: number); root |
| P0 | Column | Column(children: component[], gap?: number) |
| P0 | Row | Row(children: component[], gap?: number) |
| P0 | Text | Text(content: string, size?: number, color?: string, icon?: number) |
| P0 | ProgressBar | ProgressBar(label: string, value: number, maximum: number, color?: string, icon?: number) |
| P0 | Checklist | Checklist(title: string, items: string[]); local check state |
| ~~P0~~ | ~~GoldBalance, BagCapacity, ItemTracker~~ | Retired in library 2.0.0: replaced by the `money`, `bags` and `items` queries below |
| ~~P1~~ | ~~ProfessionProgress, ReputationBar~~ | Replaced by the `professions` and `reputations` queries below |
| P1 | CharacterPortrait | Built in library 2.3.0 as CharacterPortrait(unit?: string, size?: number) |
| P1 | PowerBar | Built in library 2.2.0 as UnitBar(label, unit, kind?, color?, icon?) |
| P1 | CooldownIcon | Built in library 2.1.0 as Timer(label, timer, color?, icon?) over `cooldowns` rows |
| P1 | Image/Icon | Built in library 2.3.0 as Icon(icon?: number, size?: number, label?: string): a game icon id from a query row |
| P1 | Grid / Tabs / Slider | Built in library 2.3.0: Grid(children, columns?, gap?), Tabs(tabs, children), Slider(label, $state, min, max, step?) writing a state variable |

Do not expose free-form secure button definitions, macrotext, scripts, arbitrary frame paths, custom native API names or expressions over opaque combat values. Future secure actions would require explicitly trusted, locally configured templates and real player input, and are out of MVP scope.

Live game data (library 2.0.0) comes from read-only queries, not from components. The catalog is
`tools` in `library/library-spec.json`, 22 queries: `player`, `money`, `bags`, `items`, `professions`, `skills`, `reputations`, `quests`, `durability`, `equipment`, `currencies`, `auras`, `cooldowns`, `group`, `lockouts`, `location`, `time`, `stats`, `pvp`, `friends`, `pet` and `mail`. A program declares
`name = Query("tool", {args}, {defaults}, refreshSeconds?)` and reads the result's fields in
expressions and `@Each`; `@Money`, `@Duration` and `@Percent` format values. The game re-runs a
query when its events fire (and on its refresh timer, at least 1 second); the addon builds every
row from guarded reads and keeps it within the library's limits. Contracts: `docs/contracts.md`
sections 4 and 5.2.

Example complete program:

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

Verify item IDs and availability in Forever. Mock names for preview fixtures should be clearly labelled.

### Native layout and lifetime

Use `CreateFrame`, font strings, textures, status bars, and native buttons/checkbuttons. Implement deterministic measure/arrange for row/column/panel, padding and gaps, minimum/maximum dimensions, anchor points, text wrapping and clipping. Root frames remain draggable within screen bounds. No per-token destruction/recreation of the entire frame tree.

WoW frames are not ordinary garbage-collected UI objects. On removal, hide/recycle frames, clear anchors, reset scripts, unsubscribe events and clear cooldown state. Pool common widget types. A single shared event dispatcher and debounced dirty updates avoid one ticker per component.

## 7. Game binding and Forever lessons

Source: Spencer's FatCooldowns notes, dated 18 December 2026; statuses are reported from the existing addon, not independent tests of FrameCraft.

- Separate ordinary data from opaque display-only values and unavailable data. Only plain values enter the OpenUI expression engine, logs, JSON, comparisons or arithmetic.
- For supported game APIs that return a secret, route it directly to a compatible native status bar, font string or duration widget, never to the model. Fail closed when a native binding rejects the value. Hidden information is unknown, not zero or false.
- Reuse the documented native cooldown-duration object and built-in countdown presentation pattern; do not infer restricted state from indirect signals.
- Reuse native font fallback, texture/atlas checks, stable top anchors, frame reset and debounced layout.
- Prefer game events for ordinary data (money, inventory, skill changes); confirm exact event/API names against Interface 16001. Use a shared bounded ticker only where necessary.
- The game loads deployed source on player-initiated reload. No generated secure actions or runtime-changing protected frame attributes. Keep combat-sensitive UI changes out of MVP.
- Buffs the client hides in combat (decided 18 Dec 2026, to match how the game behaves): the `auras` query may keep an aura it read before combat, with its name, icon and instance id, until its known expiry passes, and may count a buff the player casts during a fight from their own `UNIT_SPELLCAST_SUCCEEDED`, using the length the game showed for that buff out of combat (saved in `FrameCraftDB.auraLengths`). Only the player's own casts and values the client showed in plain form are used; nothing reads protected state or works around protected gameplay APIs. Contract: `docs/contracts.md` section 5.2.
- Use BugSack or an equivalent addon error collector for live testing. Debug logs should be bounded and metadata-only.
- Browser mocks do not validate combat restrictions, taint, API availability or actual native texture behaviour. Verify these in the Forever client.

### Saved data

`FrameCraftDB` via addon .toc SavedVariables, containing schemaVersion and panel preferences keyed by Studio-generated stable ID: position, visibility, lock state and primitive interactive state (per character where appropriate). Studio's separate local JSON/SQLite data store owns definition source, title, library version, enabled state, drafts and deployment history. Store no secret values, API keys or executable model code. Validate deployed definitions and restored local preferences; quarantine invalid panels and provide a safe local settings reset. Removed panel settings may be retained temporarily for undo, with bounded cleanup.

## 8. Python generation service — LangChain

### Stack

- Python 3.14 (standard CPython).
- `uv`, committed lockfile, pyproject.toml, src layout.
- LangChain (current compatible stable release, pinned); use provider integrations such as langchain-openai and/or langchain-anthropic. Check resolved dependency support on Python 3.14. LangChain itself advertises 3.14 support.
- FastAPI + Uvicorn for localhost HTTP/SSE; plain Python data models/TypedDict/dataclasses for internal abstractions; Pydantic DTOs are fine where required by FastAPI or LangChain. **Do not use Pydantic AI.**
- Minimal HTML/CSS/TypeScript browser host; no React requirement.
- pytest, pytest-asyncio or AnyIO, Ruff, Pyright (Pylance-compatible strict checks).
- Optional LangSmith tracing, disabled by default and documented with an opt-in environment flag; never export character data. Local request ID, timing, model, token usage if available and failure class.

### Core generation path (P0)

Use `langchain.chat_models.init_chat_model` with configured provider/model and `ChatPromptTemplate` or typed message objects. Invoke asynchronously using model/runnable `astream`. Extract only actual assistant text chunks, not tool arguments, reasoning content, or metadata. No JSON structured output wrapper around OpenUI Lang; that defeats the simple streaming format. Never wait for the whole response before sending text deltas.

The system prompt comprises:
1. Trusted pinned OpenUI language instructions and streaming conventions.
2. Shared component signatures, descriptions, choices, required/optional arguments and constraints.
3. Worked examples with root first and meaningful forward references.
4. Forbidden operations and explicit instruction to output OpenUI Lang only.

Include existing definition and user edit request as data in user messages. Bound length and model output tokens. Support cancellation. Retry only before the first emitted delta, or explicitly reset the stream with a new attempt; never silently splice retries into a partially rendered program.

### LangChain learning extension (P1)

Add a genuinely useful design assistant using `langchain.agents.create_agent` with two read-only tools:
- `list_components(category)`: returns supported component summaries.
- `get_component_details(name)`: returns exact signatures, examples and game constraints.

Use this only where useful for complex requests/refinement. Bound tool calls, time and model steps via applicable middleware. Feed the resulting design brief to a separate streamed rendering model/runnable. This avoids leaking planning/tool-call tokens into the OpenUI parser and gives a clean example of LangChain agents, tooling, middleware, streaming, tests and optional LangSmith.

Do not put an agent loop in the hot path merely for appearance. No game access, web access, shell or filesystem-write tools.

### Suggested service contract

`POST /api/generate` (JSON body; fetch + ReadableStream for SSE since native EventSource is GET-only):
```json
{"prompt":"A gathering dashboard","existing_source":null,"model_id":"configured-default"}
```

Events (SSE event name + JSON data):
- start: request_id, library_version, model_id
- delta: seq, text (append exactly once in order)
- done: request_id, optional usage/timings
- error: code, safe user-facing message

Preview performs authoritative Lua validation from the streamed text. Deploy affordance only on done plus successful validation; server independently revalidates before writing. If transport fails keep partial source for inspection, mark incomplete, never auto-deploy. No model key in JS, URLs, logs or deployed data. Run on localhost by default, restrict origin and model selection to configured values, and cap request/output sizes.

`GET /api/library` returns shared registry metadata. `GET /health` reports service readiness. Static example mode needs no provider connection.

Deployment and panel-management endpoints:
- `GET /api/panels`, `POST /api/panels`, `PUT /api/panels/{id}`, `DELETE /api/panels/{id}`: local draft library and enabled state.
- `GET /api/deployment`: configured target, deployed revision, pending changes and validation status.
- `POST /api/deployment/target`: explicitly configure/validate existing FrameCraft location; separate from any model request.
- `POST /api/deployment`: explicitly publish current enabled saved definitions, with expected library revision; return written-to-disk revision and reload reminder.
- `POST /api/deployment/rollback`: restore previous validated snapshot via the same atomic writer.

Bind loopback only by default. Use same-origin requests with origin/Host checks, a local session/CSRF token for mutating endpoints, no permissive CORS, and no remote deployment endpoint. Disable Deploy until configured and validated. Persist Studio data separately from the addon directory. Treat all model output as untrusted data.

### Python quality requirements

- Fully annotate public interfaces, async iterators, protocol boundaries, exceptions and test helpers.
- Prefer modern union syntax, built-in generics, pathlib, explicit timeouts and context-managed resources; avoid blanket Any, type ignores and deprecated APIs.
- Ruff target-version py314; format; lint rules E, F, I, UP, B, SIM and async rules where appropriate. Check tool versions support target.
- Pyright strict mode (pythonVersion 3.14); VS Code Pylance uses same configuration. Narrow dynamically typed LangChain responses at the adapter boundary.
- Commit .python-version, pyproject.toml, uv.lock, .env.example (placeholder credentials only).
- CI: `uv sync --locked`, `uv run ruff check .`, `uv run ruff format --check .`, `uv run pyright`, `uv run pytest`. Avoid broad exclusions; document unavoidable third-party typing limitations.

## 9. Suggested repository

```text
framecraft/
  README.md
  LICENSE
  pyproject.toml
  uv.lock
  .python-version
  pyrightconfig.json
  .env.example
  src/framecraft/
    api.py
    config.py
    generation.py
    prompts.py
    registry.py
    stream.py
    panels.py
    deployment.py
    agent.py                    # P1
  library/
    library-spec.json
  lua/openui/
    lexer.lua
    parser.lua
    ast.lua
    resolve.lua
    validate.lua
    runtime.lua
    layout.lua
  addon/FrameCraft/
    FrameCraft.toc
    bootstrap.lua
    native_adapter.lua
    components.lua
    bindings.lua
    Generated.lua
    Main.lua
    persistence.lua
  studio/
    index.html
    src/
  scripts/
    build_registry.py
    package_addon.py
  examples/
    gathering.oui
    character.oui
    checklist.oui
  tests/
    python/
    lua/
    fixtures/
  docs/
    conformance.md
    forever-testing.md
```

Addon packaging copies pure Lua sources and generated registry into distributable folder and writes deterministic .toc load order (Interface 16001, SavedVariables declaration, Generated.lua before Main.lua). Lua 5.1 syntax; avoid standard require/filesystem dependencies inside WoW by namespace/module registration. Test the pure runtime with a Lua 5.1-compatible interpreter; the preview VM may differ, so validate both. Verify licensing of all borrowed code and fixtures; retain notices.

## 10. Test and acceptance plan

| Area | Required test |
|---|---|
| Parser | Upstream grammar/entry/error fixtures for supported subset; valid multilingual strings, escaping, null, nested calls and invalid input |
| Streaming | Split examples at every byte boundary in pure parser; random multi-chunk partitions; partial input, closing delimiters, forward refs; final tree equals batch tree |
| Incremental UI | Instrument mock adapter to prove visible mount before finish, stable existing frames, no duplicate/reparented widgets |
| Robustness | Unknown component, missing ref, cycle, wrong type, huge array/string, excessive depth, invalid colour and bounds |
| Persistence | Deploy, move, checklist edit, reload, redeploy same ID, disable/delete; corrupted SavedVariables safe recovery |
| Native widgets | In-client smoke matrix of every P0 component; changes in gold/bag counts and item holdings update in place |
| Restricted values | Where P1 bindings exist, actual client tests out of combat/in combat; no secret arithmetic, logs, serialization or action initiation |
| Python | Fake model emits deterministic chunks; exact SSE event sequence; text extraction; cancellation; errors before and after output; model allowlist |
| Deployment | Existing Generated.lua replaced atomically; all enabled panels written; malformed definitions, path escapes, incompatible manifest, Windows lock and invalid serializer input leave original file intact; rollback restores last good definition |
| End-to-end | Actual provider -> live preview Lua runtime -> Deploy button -> player /reload -> real WoW panel; evidence of first visible frame before response completion |

Set initial defensive caps: 64 KiB source, 256 statements, 256 rendered nodes, max depth 24, max 20 stored panels and bounded arrays/text. These are adjustable engineering defaults, not OpenUI spec limits. Test rejected inputs fail gracefully and no resource leak. For a realistic demo, use 10–20 representative prompts covering supported components; record valid-generation rate, time to first visible component, total latency, and any fixture limitations honestly.

## 11. Build order and deadline

### Gate A — approximately 1–2 hours
- Confirm renderer track is not already taken by Lua/WoW; proceed with Studio streaming plus native deployment. Do not wait on organiser feedback.
- Install a small addon with Generated.lua, render a native Panel/Row/Text from a fixed tree, overwrite the known data file and prove /reload picks up the replacement. Verify Forever compatibility.
- Prove browser/emulator can receive external chunks into the Lua runtime. Stop investing in complex emulator integration if this route is blocked.

### Gate B — core deliverable
- Implement tokenizer/parser/refs/diagnostics and basic renderer, upstream fixtures.
- Implement manifest/prompt generation, native adapter, P0 components.
- Deployment manifest loader and persistence; live bag/gold bindings. Build safe Python serializer and atomic writer, deploy fixture from CLI.
- Add offline install example and run in-game tests.

### Gate C — generation
- Build LangChain generator and SSE browser Studio, live Lua preview and validation; add local panel library and Deploy/rollback UX.
- Add provider configuration, edit/retry/cancel, tests, Ruff/Pyright.
- Capture streaming evidence and verify exact same definition deploys in game via /reload.

### Gate D — quality and polish
- Add profession binding or one other P1 game component if accurate and tested.
- Expand spec fixture coverage before adding decorative components.
- Add optional tool-using LangChain design assistant if time allows.
- Ship packaged addon zip, screenshots, one-command local instructions, conformance table and one-minute demo.

Cut P1 agent, additional providers and advanced OpenUI features first if deadline pressure arises; keep LangChain as the actual P0 generation path. Do not cut native client verification or reproducibility.

## 12. Submission package and demo

My Wow Forever installation is at D:\Blizzard\World of Warcraft\_forever_ - no need to make configurable for now.

**Install instructions:** download ZIP, extract FrameCraft into the correct Forever Interface/AddOns folder, restart game if needed, enable addon; the preloaded bundled example should appear. Configure Studio with the existing addon folder, deploy another example, then type /reload. No manual copying. State exact path only after checking the local Forever installation. For Studio: install uv, configure provider key, `uv sync --locked`, run documented service entry point and open localhost. Include no-key example mode.

**60-second demo:**
- 0–8s: “Describe the UI you want, not the Lua you need.”
- 8–23s: enter prompt; actual streamed OpenUI Lang and Lua-rendered preview progressively appear.
- 23–35s: click Deploy to WoW, switch to game and type /reload.
- 35–48s: show native panel, real values updating and checklist interaction.
- 48–55s: move/lock panel; show a second saved example or quick persistence proof.
- 55–60s: repository, installation and renderer name. State “live generation in Lua preview; native deployment via /reload.”

README first screen should clearly show that this is a reusable Lua renderer, not an LLM writing addon code. Separate pure runtime usage, component adapter and LangChain integration in docs. Include a short architecture diagram, tested version, release artifact, licence, supported/not-supported feature table and demo link. Tag OpenUI in the submission post.

## 13. References and open decisions

- Burn the Chat [rules](https://www.burnthechat.com/rules/) and [integrations](https://www.openui.com/docs/integrations#renderers).
- [OpenUI Lang language specification and fixtures](https://github.com/thesysdev/openui/tree/main/spec), [LibrarySpec and prompt rules](https://github.com/thesysdev/openui/blob/main/spec/prompt.md).
- [LangChain models](https://docs.langchain.com/oss/python/langchain/models), [streaming](https://docs.langchain.com/oss/python/langchain/streaming), [agents](https://docs.langchain.com/oss/python/langchain/agents), [package metadata](https://pypi.org/project/langchain/).
- [Reload UI behaviour](https://warcraft.wiki.gg/wiki/API:C_UI.Reload): previously loaded addon files are refreshed; new files require restart.
- [WoW Lua environment](https://warcraft.wiki.gg/wiki/Lua_functions), [Blizzard's addon philosophy](https://worldofwarcraft.blizzard.com/en-us/news/24246290/combat-philosophy-and-addon-disarmament-in-midnight), [Forever modern addon API coverage](https://www.wowhead.com/news/wow-forever-will-have-addon-changes-from-midnight-382921).
- [WoW addon sandbox candidate](https://github.com/srrmke/wow-addons-sandbox).
- FatCooldowns notes supplied by Spencer (Interface 16001), 18 Dec 2026, with confirmed/in-use/untested/attempt labels.

Proposed choices to verify during spike: working title, exact spec revision, emulator integration feasibility and licence, provider(s), available native API bindings, library manifest format and exact competition eligibility (not a blocker to implementation). This document specifies work; no code or live client behaviour is claimed to have been tested for this new project yet.

# FrameCraft Studio

The browser half of FrameCraft: type a prompt, watch a World of Warcraft style panel build
itself while the OpenUI Lang text streams in, then save it and deploy it to the addon.

The page is a thin host. The OpenUI Lang parser, the component library, the layout and the
renderer are the same Lua files the addon loads, running in a Lua VM inside the page.
JavaScript only moves bytes (HTTP, SSE), draws the rectangles and text Lua asks for, measures
text, and reports clicks back. It never parses OpenUI Lang, validates a component, computes a
layout or decides which widgets exist.

## Run it

There is no build step. The page is static files (`index.html`, `styles.css`, `src/*.js`,
`vendor/`). Node is needed only for the tests and the dev mock.

### Against the real service

From the repository root:

```
uv run python -m framecraft.api
```

then open http://127.0.0.1:8765/. The service serves this folder at `/` and the shared Lua
tree at `/lua/`. Without a provider key (`OPENROUTER_API_KEY` in the environment, or a key in `.env`) the Generate button is disabled and says why;
examples, the panel library and deployment still work.

On another port:

```
uv run python -m framecraft.api --port 8791
```

The service checks the Host header against the port it was told about, so the uvicorn factory
form (`uvicorn framecraft.api:create_app --factory --port N`) only works on a port other than
8765 when the `FRAMECRAFT_PORT` environment variable is set to the same N.

### Against the dev mock (no Python, no key)

```
cd studio
npm install        # only wasmoon and typescript, both dev dependencies, both pinned
npm run dev        # http://127.0.0.1:8766/
```

`dev/mock-server.mjs` is a DEV MOCK, not the service. It answers the same paths with the same
shapes, and the page shows a `DEV MOCK SERVER` badge when `/health` carries `"mock": true`.

- `POST /api/generate` streams a canned program in small delayed pieces. No model is called.
  Put a keyword in the prompt to exercise a failure: `#drop` (connection cut mid-stream),
  `#error` (server `error` event), `#invalid` (a program with mistakes), `#slow` (long pauses,
  useful for Cancel).
- Panels and deployment live in memory. Nothing is written to disk. Its "validation" is a
  crude text check; the real service runs the Lua validator.
- A target folder is accepted when its last path part is `FrameCraft`.
- Flags: `--port N`, `--no-generation` (Generate disabled, like a service without a key),
  `--stub-openui` (serve the test double parser; only for working on the page when
  `lua/openui` is broken).

### Tests

```
cd studio
npm test                 # node --test test/  (50 tests)
npm run typecheck        # tsc --checkJs over src/, no output
cd ..
uv run --no-sync pytest tests/lua/studio -q   # 37 Lua tests x Lua 5.1, 5.3, 5.4 = 111 cases
```

After editing anything in `studio/lua/`, run `npm run sync-lua` (see "Why the Studio Lua is
embedded"). `test/sync.test.mjs` fails when the generated file is stale.

## The Lua VM

**Decision: wasmoon 1.16.0** (https://github.com/ceifa/wasmoon), MIT licensed, which is the
official PUC-Rio **Lua 5.4** compiled to WebAssembly.

- Vendored unmodified in `vendor/wasmoon/` (`index.js` UMD bundle, `glue.wasm`, `LICENSE`,
  `VERSION.txt`). `npm run vendor` copies them again from `node_modules`. Nothing is loaded
  from a CDN: wasmoon's default wasm location is unpkg, so the page always passes the local
  `vendor/wasmoon/glue.wasm` URL. Studio works offline.
- WoW runs Lua 5.1. The shared Lua files are written to the 5.1/5.3/5.4 common subset and the
  repository's Lua tests run every test on all three, so the preview VM being 5.4 is covered
  by tests, not by hope.
- The VM is set up like `src/framecraft/luart.py`: every file is a chunk called with
  `("FrameCraft", ns)`, and the same globals are removed before any project file runs
  (`os io debug package require dofile loadfile load loadstring module newproxy
  collectgarbage`, plus `string.dump`). `test/vm.test.mjs` compares the list with luart.py.
- Measured in Node on the dev machine: VM boot about 18 ms, 5000 Lua to JS commands in about
  34 ms, 2000 JS to Lua calls in about 14 ms.

### Spike: srrmke/wow-addons-sandbox (checked 2026-12-18)

https://github.com/srrmke/wow-addons-sandbox is a Vite/TypeScript page that loads whole addon
folders in the browser (TOC parsing, a subset of the frame API, SavedVariables in
localStorage). It itself runs on wasmoon.

**Dropped, nothing borrowed.** Reasons:

- No licence. The GitHub API reports `license: null` and there is no LICENSE file, so its
  code cannot be reused.
- Very young: 7 commits, created 2026-10-23, last push 2026-10-24.
- It is built around loading an addon folder. There is no documented way to feed it Lua
  chunks from outside, which is what a streaming preview needs.
- Using wasmoon directly was quicker than adapting it and gives the same VM.

## How the preview works

```
SSE delta -> RunController.feed -> Lua: Studio.append(text)
                                   Lua: OpenUI session -> FrameCraft renderer -> PreviewToolkit
                                   Lua -> JS: one host function, flat scalar commands
JS: Preview routes commands -> DomSurface (absolutely positioned divs)
JS: requestAnimationFrame -> Lua: Studio.tick()  (the renderer coalesces through toolkit:schedule)
click on a check -> JS -> Lua: Studio.dispatch(widgetId, "toggle", checked)
```

- `lua/preview_toolkit.lua` implements the toolkit of contracts section 5.1 over one injected
  host function with flat arguments (`create`, `props.text`, `props.bar`, `props.check`,
  `props.icon`, `props.rect`, `rect`, `on`, `release`, `root.*`, `schedule`, `measure`,
  `warn`). Event handlers stay in Lua, keyed by widget id.
- `lua/mock_data.lua` implements the data source of section 5.2 from a labelled fixture.
- `lua/preview_session.lua` is the page's entry point (`Studio.start/append/finish/stop/tick/
  dispatch/poke/...`) and turns the Lua result into flat diagnostic records.
- Whether a program may be saved is decided in Lua by the shared
  `ns.FrameCraft.isDeployable(result)`. The page receives `ok` and the reason code and does
  not re-derive the rule. Save is enabled only when the stream ended with `done` **and** Lua
  says the result is deployable **and** no Lua error happened in the run.

### Why the Studio Lua is embedded

The service mounts the shared Lua tree at `/lua/` before it mounts this folder at `/`, so
`studio/lua/*.lua` cannot be fetched over HTTP (the request lands in the shared tree and
404s). The four Studio Lua files are therefore embedded in the checked-in generated module
`src/generated/studio-lua.js`, written by `npm run sync-lua`. The dev mock renders that module
fresh on every request, so the mock never serves stale Lua; the real service serves the
checked-in file. See "Contract notes".

## What is real and what is mocked in the preview

Real, the same code the game runs:

- the OpenUI Lang parser and streaming session (`lua/openui/`),
- the generated component library (`lua/generated/Library.lua`),
- the renderer, layout, theme and colours (`lua/framecraft/`),
- the deployable rule (`FrameCraft.isDeployable`),
- checklist state shape (`store.components[stateKey].checked`), kept per panel id for the
  page session.

Mocked or approximated, and labelled so in the page:

- **Character data.** Gold, bag slots and item counts come from
  `Studio.MockCharacter` ("Mock character (Studio preview fixture, not game data)"): 123g 45s
  67c, 37/68 bag slots, Mithril Ore (3858) x23, Solid Stone (7912) x12, Linen Cloth (2589)
  x40, Hearthstone (6948) x1. The `MOCK DATA` badge is always visible on the preview, and the
  "Mock character" card lets you change the values to see the panel react. An item that is
  not in the fixture reads as count 0 with no name.
- **Widgets.** DOM elements styled to resemble the game, not game frames. Fonts are stand-ins
  for Friz Quadrata, so text widths differ from the game by a few pixels. Icons are lettered
  placeholders; no game art is shipped.
- **Text measurement.** Measured with the browser's fonts and rounded up to whole pixels.
- **Persistence.** Checklist ticks live in memory until the page is reloaded. The game saves
  them in the addon\'s SavedVariables (account-wide).
- **Example mode.** "Replay" feeds a checked-in `examples/*.oui` file to the same Lua runtime
  in 12-character chunks, 30 ms apart. It is labelled as a replay, the latency tiles say
  "(replay)", and it is never presented as model output.

Studio cannot see the game. After a deploy it says the file was written and that it cannot
confirm the game loaded it; `/framecraft status` in the game shows the loaded revision.

## Files

| Path | What it is |
| --- | --- |
| `index.html`, `styles.css` | The page and its styles (Studio chrome and the `.fc-*` panel look) |
| `src/main.js` | Page wiring: boot, generate, cancel, replay, library, deployment, readouts |
| `src/vm.js` | wasmoon wrapper: bootstrap, chunk loading, the one host function, calls into Lua |
| `src/sse.js` | Chunk-boundary tolerant SSE parser, delta sequencer, `streamGenerate` (fetch + ReadableStream) |
| `src/run.js` | One run at a time: feed, end, save gate, example replay |
| `src/preview.js` | Routes Lua commands to a surface, collects diagnostics, schedules ticks |
| `src/surface.js` | The DOM drawing surface and text measurement |
| `src/api.js` | Service client: CSRF token from `/api/session`, error envelope, panels, deployment |
| `src/generated/studio-lua.js` | Generated copy of `lua/*.lua` (do not edit) |
| `lua/` | Studio's Lua: toolkit adapter, mock data, session entry points, `files.txt` load order |
| `vendor/wasmoon/` | The vendored VM |
| `dev/mock-server.mjs` | DEV MOCK service |
| `scripts/` | `sync-lua.mjs`, `vendor-vm.mjs` |
| `test/` | Node tests; `test/fixtures/stub_openui.lua` is a TEST DOUBLE parser, never loaded by the page |
| `../tests/lua/studio/` | Lua tests for the toolkit adapter, mock data and session |

## Contract notes

Things in `docs/contracts.md` that Studio had to work around or that differ in the code:

1. **Studio Lua has no URL.** `/lua/` is taken by the shared tree, so `studio/lua/` is
   embedded (above). If the service exposed it (for example under `/studio-lua/`, or listed
   in `/api/library`), the generated module and the sync step could go.
2. **Duplicate.** The service has `POST /api/panels/{id}/duplicate` and `GET /api/panels/{id}`,
   which are not in section 7. Studio uses only the contract: duplicate is a `POST /api/panels`
   with the title plus " copy", disabled.
3. **`assistant` flag.** `POST /api/generate` accepts an optional `assistant` boolean that the
   contract does not mention. Studio does not send it.
4. **NUL characters.** wasmoon passes strings to Lua as C strings, so a NUL would cut the text
   short. `src/vm.js` replaces NUL with U+FFFD before text enters the VM. Model output with a
   NUL is therefore shown and validated with a replacement character in the preview.
5. **Target found but not confirmed.** With `FRAMECRAFT_ADDON_DIR` set, `GET /api/deployment`
   returns the path with `valid: false` and a message asking for confirmation. Studio shows
   it as "addon folder not ready", prefills the field, and enables Deploy after
   `POST /api/deployment/target` succeeds.

## Known gaps

- The source pane is read-only. Editing is done by prompt ("Change the current panel" sends
  the current source as `existing_source`).
- A real model stream has not been run through the page: no model key was available. The
  generate path was exercised in a browser against the dev mock's canned SSE stream only.
- The 422 detail views (`invalid_source` on save, `invalid_panels` on deploy) were never
  triggered in a browser; only the invalid-target 422 was seen there. The text they produce
  is covered by `test/api.test.mjs`.
- "First visible component" counts the panel window (root Panel with its title) as visible,
  so it can be earlier than the first widget inside it.
- Tested in one Chromium-based browser. Not tried in Firefox or Safari. Dragging a preview
  window was not tried.
- Rollback was exercised in a browser against the dev mock only. Against the real service it
  was not exercised (one deployment leaves nothing to roll back to).
- Window positions and checklist ticks are forgotten on reload.
- No narrow-screen layout work beyond the columns stacking.
- The real service serves the whole `studio/` folder, including `test/`, `dev/` and
  `node_modules/` when present. It only listens on loopback, but a `studio/dist/` with just
  the page files would be tidier; the service already prefers `studio/dist/` when it exists.

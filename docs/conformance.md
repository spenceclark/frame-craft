# OpenUI Lang conformance of the Lua runtime

`lua/openui` is a pure Lua implementation of OpenUI Lang 1.0: tokenizer, parser, streaming session,
validation against a component library, and an evaluator for expressions, built-ins, state defaults
and action plans, plus `OpenUI.mount` (`lua/openui/interact.lua`), which runs action plans, the
host's tools for queries and mutations, and form state. It passes **level 1 and level 2** of the
upstream fixture suite: every program check and every interaction check, on Lua 5.1, 5.3 and 5.4.
It does not claim full conformance with the specification; the gaps are listed below.

## Pinned specification

| | |
|---|---|
| Source | https://github.com/thesysdev/openui, directory `spec/` |
| Commit | `b8aa7986387325157c811a0bf2cb11e50ce156a0` |
| Language | OpenUI Lang 1.0, `language.md` document revision 1.1 |
| Fixtures | `vendor/openui-spec/fixtures/1.0` (unmodified copy), 59 case folders in 8 areas |
| Runtime | `OpenUI.VERSION` 0.1.0, `OpenUI.LANG_VERSION` 1.0, `OpenUI.SPEC_REVISION` 1.1 |

## How the fixtures are run

```
uv run --no-sync pytest tests/python/conformance
```

`tests/python/conformance/test_fixtures.py` collects every case folder. Nothing is filtered: a
check leaves the must-pass set only by being listed in `tests/python/conformance/known_gaps.py`
with a reason. Each case runs on real PUC Lua 5.1, 5.3 and 5.4 (through `framecraft.luart`).

- The library is `fixtures/1.0/library.json`, loaded with `framecraft.registry.load_spec` and
  `normalize`, the same path the FrameCraft library takes.
- Program cases: `OpenUI.parse`, then `OpenUI.summarize`, compared with `expected.json` by the rules
  of the fixture README (root exactly, errors as a multiset with `statementId` as a wildcard when
  absent, `unresolved` and `orphans` as sets, `incomplete`, and `state` and `statements` when given).
- Streaming cases (`chunks.json`): pushed chunk by chunk and finished, and also parsed as one text.
  Both must match.
- Editing cases: `OpenUI.merge(input, patch)`, then parsed.
- `errorObjects`: each listed object must match one reported error on the keys it lists.
- `*-roundtrip-*`: `OpenUI.serialize`, parsed again, same `root`.
- `validation.json`: `OpenUI.validateRules(rules, value)`.
- `interactions.json` (level 2): the program is streamed into a session, mounted with
  `OpenUI.mount`, finished, and the interactions are replayed. The runner only plays the test
  renderers of the fixture README: `Button` runs its `action` prop with `mount:run`, `Input` writes
  its bound `$variable` with `mount:setState` or, when unbound, a field
  `{ value, componentType = "input" }` with `mount:setField` under its nearest `Form`. Tools are
  Lua functions that record their calls and return the fixture's result; tool steps before the
  first user step are set before mounting. Comparison follows the reference runner
  (`packages/react-lang/src/__tests__/conformance.interactions.test.tsx` at the pinned commit):
  each expected event on the keys it lists, deep equal, `null` meaning absent or null; state key by
  key; tool calls in order with consecutive identical calls counted once. The canonical summary of
  the mounted program, taken after its queries ran and before the first user step, must also match
  `expected.json`. Running plans, events,
  form state, queries and mutations happens in the runtime, not in the runner.
- The runner supplies the implementation of the fixture library's custom function `@Upper`.
- Fixture text is read with CRLF turned back into LF. A Windows checkout with `core.autocrlf`
  rewrites the files, and a multi-line string literal would otherwise change its value.

## Results

Taken from `uv run --no-sync pytest tests/lua/openui tests/python/conformance -o addopts="" -v`
on 2026-12-18: **622 passed, 0 skipped, 0 failed, 0 expected failures.** Of these,
`tests/python/conformance` alone is 217 passed (177 level 1 checks, 36 level 2 checks and 4 checks
of the runner's own lists), and `tests/lua/openui` is 405 passed.

Level 1 (program check, every case):

| Area | Cases | Lua 5.1 | Lua 5.3 | Lua 5.4 | Failed | Expected failures |
|---|---|---|---|---|---|---|
| grammar | 7 | 7 passed | 7 passed | 7 passed | 0 | 0 |
| entry | 7 | 7 passed | 7 passed | 7 passed | 0 | 0 |
| streaming | 4 | 4 passed | 4 passed | 4 passed | 0 | 0 |
| evaluation | 9 | 9 passed | 9 passed | 9 passed | 0 | 0 |
| state | 5 | 5 passed | 5 passed | 5 passed | 0 | 0 |
| actions | 10 | 10 passed | 10 passed | 10 passed | 0 | 0 |
| editing | 5 | 5 passed | 5 passed | 5 passed | 0 | 0 |
| errors | 12 | 12 passed | 12 passed | 12 passed | 0 | 0 |
| **Total** | **59** | **59 passed** | **59 passed** | **59 passed** | **0** | **0** |

Level 2 (`interactions.json`, 12 cases):

| Area | Cases with interactions | Lua 5.1 | Lua 5.3 | Lua 5.4 | Skipped |
|---|---|---|---|---|---|
| state | 3 (`002-binding-two-way`, `003-form-scope`, `004-form-page-level`) | 3 passed | 3 passed | 3 passed | 0 |
| actions | 9 (`001`, `002`, `003`, `004`, `006`, `007`, `008`, `009`, `010`) | 9 passed | 9 passed | 9 passed | 0 |
| **Total** | **12** | **12 passed** | **12 passed** | **12 passed** | **0** |

`tests/python/conformance/known_gaps.py` (`INTERACTIONS_SKIP`) is empty, and
`test_every_interaction_case_runs` fails if a level 2 case is skipped again, so this table cannot
go stale silently.

The runtime's own tests (`tests/lua/openui`, 135 tests, each on three Lua versions): 405 passed.

| File | Tests | What it covers |
|---|---|---|
| `test_language.lua` | 36 | lexing, statement boundaries, operators and coercion, member access, built-ins, `@Each`, custom functions, state, bindings, actions, fences and marker lines, merge, serialization, validation rules |
| `test_runtime.lua` | 47 | API and result shape, entry resolution, every validation code and its recovery, diagnostics, limits, hostile input |
| `test_streaming.lua` | 35 | every two-chunk split, one byte per chunk and random partitions equal the batch parse; path stability; pending-tail rules; `onUpdate` |
| `test_library.lua` | 5 | the generated FrameCraft library and the spec example |
| `test_interact.lua` | 12 | `OpenUI.mount`: `@Set` order, `@Reset` to defaults, plain action lists, mutation status/data/error, `tool-not-found` and `tool-error`, query re-runs on changed arguments and `@Run`, chained queries, custom action params, form and page form state, event snapshots, host handler failures |

## Not supported

- **Level 2 needs a mount.** A plain session (`OpenUI.new`, `OpenUI.parse`) still runs nothing:
  action props evaluate to the serializable `Action` plan of language.md section 6.3, mutations
  read `{ status = "idle", data = null, error = null }`, and queries and mutations are listed in
  `result.unsupported` (queries only when the library has no `tools`). `OpenUI.mount(session, host)`
  adds the level 2 behaviour; the host supplies the tools and receives the events
  (`docs/contracts.md` section 4). The level 2 runner also checks that the mounted program, after
  its queries ran and before any interaction, still matches `expected.json` for each of the 12
  cases.
- **Tools are synchronous.** A tool is a Lua function that returns its result or raises. A mutation
  is therefore never seen in the `loading` state from outside, and "a result for stale arguments is
  discarded" cannot happen. A host with asynchronous data hands results back later with
  `session:setQueryResult` instead of using the mount's query runner.
- **Query scheduling, partly.** A query runs when the mount starts (after the stream has finished)
  and again when its evaluated tool name or arguments change, including when another query's result
  changes them (up to 16 passes per change). It does not wait for the queries it reads: until they
  have a result it runs once with their defaults. No `query-cycle` detection, no `__openui_*`
  fetch-state keys, and `refreshSeconds` is listed but not timed (the host owns timers).
- **Errors from running tools** (`tool-not-found`, `tool-error`, and `runtime-error` for a failing
  event handler) are kept on the mount (`mount:getErrors()`, `host.onError`), not added to
  `result.errors`. `query-cycle`, `mcp-error` and `render-error` are never reported. At parse time,
  `tool-not-found` is reported only with a library that has `tools`.
- **No default actions.** A component with no action prop does nothing on `mount:run`. The
  reference library's button sends its label; that is a component choice and is left to the host.
- **Form validation on submit.** `OpenUI.validateRules` checks a value, but the mount does not
  block an event when a field fails its rules ("a form submits only when every field passes"):
  the host's form component decides.
- Reactive re-evaluation. A result is a snapshot for the current state. The host changes state with
  `session:setState(name, value)` (or `mount:setState`) and reads the result again. Scanning and
  parsing are incremental; evaluation runs over the whole tree each time the parse state changed and
  a result is read.
- `OpenUI.Regex` (used by the `pattern` validation rule) has no backreferences, lookbehind, named
  groups, flags or Unicode property classes. An unsupported or too costly pattern is reported as
  "cannot decide" and does not block the field.
- `@Sort` compares text with a built-in approximation of locale order (case and accent folding for
  Latin-1 and Latin Extended-A, numeric runs compared as numbers). Other scripts sort by code point.

## Choices where the specification leaves room

- A pending (unfinished) statement never replaces a completed statement of the same name, with or
  without implicit closing. Section 4 requires this only for implicitly closed statements.
- A line that does not start with `name =` is skipped up to its end. It cannot open a string or
  bracket that swallows the statements after it.
- Implementation-defined in 1.0: trailing tokens after a complete expression are ignored; a number
  with a dangling exponent (`2e`) has the value of its mantissa; a partly received `\u` escape is
  dropped while streaming and kept as plain characters at the end of the stream.
- A dangling binary operator (`a +`) evaluates to its left operand, so a pending argument does not
  flicker. A ternary without `:` drops the statement (`invalid-statement`).
- An error inside a statement that is used in several places is reported once.
- Typing is strict: a number where a string is expected is a `type-mismatch`, not a conversion.
- A required prop that ends up null because a reference is unresolved is reported as
  `null-required` when the stream ends, not while it is still streaming.
- A list with more items than `maxItems` is cut to `maxItems` and reported as `type-mismatch`.
- Level 2: each action of a plan is read again from the latest tree just before it runs, so a
  `@Set` value, a mutation's arguments and the form state see what the earlier actions wrote. A
  bound input writes only its `$variable`, not a form field (as in the reference runner). Outside
  a form, an event's `formState` holds every `$variable` of the store plus the page-level fields.
  A failed mutation's `error` is the text `"<code>: <message>"`.
- Statements read by a state default, a query or a mutation count as reachable (not orphans).
- `OpenUI.serialize` always names the entry `root`.

## FrameCraft extensions

These go beyond OpenUI Lang 1.0. A program never needs them, and they do not change the result of
any fixture.

| Extension | What it is |
|---|---|
| `limit-exceeded` | Fatal error when the input exceeds a limit. `error.limit` names it: `source` (65536 bytes), `statements` (256), `nodes` (256 rendered components), `depth` (24 nested components, or 200 levels of expression nesting), `steps` (50000 evaluation steps), `text` (a string built by `+` larger than the source limit). Limits are set through `OpenUI.new({ limits = ... })`. A source or statement limit ends the stream (later chunks are dropped). An evaluation limit hit while streaming is held until `finish()`, which evaluates the final program once more. |
| `invalid-statement` | A statement with no usable expression after `=` was dropped. Not fatal. |
| `parse-exception` | Upstream code, used here for any internal failure. The session never raises. |
| `node.path` | Opaque instance path, unique in a tree and stable while streaming. Built from source positions: `/prop` for a component argument, `:i` for a list element, `.key` for an object value, `~i` for a function argument, `@i` for an `@Each` iteration. References add no segment. |
| `error.line`, `error.col` | 1-based position of the offending argument in the prepared program text. |
| `error.limit` | See `limit-exceeded`. |
| `formats` hook | `library.formats[name](value) -> boolean` validates a string prop whose schema has `format = name`. Unknown formats pass. FrameCraft registers `color`. |
| Schema extras | `minLength`, `minItems` and `required` object keys from the registry are checked like `maxLength` and `maxItems` (`type-mismatch`). |
| `result.finished`, `fatal`, `nodeCount`, `unsupported` | Result fields of `docs/contracts.md` section 4, plus the list of query and mutation statements. |
| `session:setState`, `opts.state` | Host-written state values. They win over declared defaults. A nil value restores the default. |
| `OpenUI.mount`, `session:setInteractive`, `session:setMutationState`, `result.mutations` | Level 2 runner and the session hooks it uses (`docs/contracts.md` section 4). |
| `OpenUI.merge`, `serialize`, `validateRules`, `Regex`, `isNode`, `isAction`, `isBinding`, `isObject` | Helpers for edit mode, round trips, form rules and value inspection. |
| Scan throttle | A pending statement larger than 4096 bytes is read again only after it grew by 1/16. The display can lag by that much inside one huge statement. `finish()` always reads everything, so the final result is exact. |

## Known gaps

- No fixture covers the level 2 gaps listed under "Not supported" (asynchronous tools, query
  waiting and cycles, refresh timers, validation blocking a submit).
- No fixture covers the limits, `node.path`, or the choices listed above. They are covered only by
  the tests in `tests/lua/openui`.
- A required prop of the root component that fails validation (for example a title longer than its
  `maxLength`) drops the root, which is fatal. This follows language.md section 8, and it means a
  tight constraint on a required root prop costs the whole panel.

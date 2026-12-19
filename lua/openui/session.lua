-- Streaming session (language.md section 4, docs/contracts.md section 4).
--
-- append() takes chunks at any byte boundary. Completed statements are scanned and parsed once;
-- only the pending tail is read again on the next chunk. Batch parsing is one append plus finish,
-- so streaming and batch share every code path.
local _, ns = ...
local OpenUI = ns.OpenUI
local Source, Lexer, Parser, Eval = OpenUI.Source, OpenUI.Lexer, OpenUI.Parser, OpenUI.Eval

local sub, find = string.sub, string.find
local formatNumber = OpenUI.util.formatNumber

-- A pending statement larger than this is read again only after it grew by 1/16, so one huge
-- statement costs O(n) over the stream instead of O(n * chunks). finish() always reads everything.
local THROTTLE_BYTES = 4096

local Session = {}
Session.__index = Session
OpenUI.Session = Session

local function resetParse(self)
    self.pos = 1            -- offset of the first byte not yet committed
    self.line = 1           -- line number at self.pos
    self.lineStart = 1      -- offset where that line starts
    self.stmts = {}         -- name -> latest completed statement
    self.order = {}         -- names, first occurrence order
    self.seq = 0
    self.statementCount = 0
    self.invalid = {}       -- completed statements without a parseable expression
    self.pending = nil
    self.pendingSignature = nil
    self.incomplete = false
end

local function resetStream(self)
    self.raw = ""
    self.text = ""
    self.special = false
    self.finished = false
    self.failure = nil      -- sticky fatal error object
    self.evalFailure = nil  -- an evaluation limit hit while streaming; held until finish()
    self.revision = 0       -- bumps when the parse state changes
    self.scannedAt = 0      -- #raw at the last scan
    self.scannedTail = 0    -- size of the pending tail at the last scan
    resetParse(self)
end

-- Moves the line counter to `target` (>= self.pos).
local function advanceLine(self, target)
    local text = self.text
    local p = self.pos
    local line, lineStart = self.line, self.lineStart
    while true do
        local nl = find(text, "\n", p, true)
        if not nl or nl >= target then break end
        line = line + 1
        lineStart = nl + 1
        p = nl + 1
    end
    self.pos, self.line, self.lineStart = target, line, lineStart
end

local function makeStatement(self, scanned, ast, pending)
    self.seq = self.seq + 1
    return {
        name = scanned.name,
        kind = Parser.statementKind(scanned.name, ast),
        ast = ast,
        seq = self.seq,
        start = scanned.start,
        stop = scanned.stop,
        line = self.line,
        lineStart = self.lineStart,
        pending = pending or nil,
    }
end

local function signature(scanned)
    local tokens = scanned.tokens
    local parts = { scanned.name, scanned.closed and "open" or "closed" }
    for i = 1, scanned.count do
        local tok = tokens[i]
        local v = tok.v
        if tok.t == "num" then v = tok.raw end
        parts[#parts + 1] = tok.t
        parts[#parts + 1] = v
    end
    return table.concat(parts, "\1")
end

-- Scans from the committed offset: commits every completed statement, keeps the pending tail.
local function advance(self, final)
    local text = self.text
    local limits = self.limits
    local previousSignature = self.pendingSignature
    self.pending = nil
    self.pendingSignature = nil
    self.incomplete = false
    while true do
        local scanned, nextPos = Lexer.scan(text, self.pos, final)
        if not scanned then
            if nextPos > self.pos then advanceLine(self, nextPos) end
            break
        end
        if scanned.start > self.pos then advanceLine(self, scanned.start) end
        local ast = Parser.parseExpression(scanned.tokens, scanned.count)
        if scanned.complete then
            self.statementCount = self.statementCount + 1
            if self.statementCount > limits.maxStatements then
                Eval.limitError("statements", "the program has more than "
                    .. formatNumber(limits.maxStatements) .. " statements")
            end
            if ast then
                local stmt = makeStatement(self, scanned, ast, false)
                if not self.stmts[stmt.name] then self.order[#self.order + 1] = stmt.name end
                self.stmts[stmt.name] = stmt
            else
                self.invalid[#self.invalid + 1] = { name = scanned.name, line = self.line }
            end
            if scanned.closed then self.incomplete = true end
            self.revision = self.revision + 1
            advanceLine(self, nextPos)
        else
            if ast then
                self.pending = makeStatement(self, scanned, ast, true)
                self.pendingSignature = signature(scanned)
            end
            self.incomplete = scanned.closed
            break
        end
    end
    if self.pendingSignature ~= previousSignature then self.revision = self.revision + 1 end
end

local function failureResult(self, err)
    local result = Eval.emptyResult()
    result.fatal = true
    result.finished = self.finished
    result.errors[1] = err
    for i = 1, #self.order do result.statements[i] = self.order[i] end
    return result
end

local function toFailure(err)
    if type(err) == "table" and err.openuiLimit then
        return {
            source = "parser",
            code = "limit-exceeded",
            message = err.message,
            limit = err.openuiLimit,
            hint = "Make the panel smaller: fewer statements, components or nesting levels",
        }
    end
    return {
        source = "parser",
        code = "parse-exception",
        message = "the parser failed: " .. tostring(err),
    }
end

local function ingest(self, chunk, final)
    if chunk then
        local before = #self.raw
        self.raw = self.raw .. chunk
        if #self.raw > self.limits.maxSourceBytes then
            Eval.limitError("source", "the source is larger than "
                .. formatNumber(self.limits.maxSourceBytes) .. " bytes")
        end
        if not self.special and Source.isSpecial(self.raw, before - 1) then self.special = true end
    end
    if not final then
        local tail = self.scannedTail
        if tail > THROTTLE_BYTES and (#self.raw - self.scannedAt) * 16 < tail then return false end
    end
    if self.special then
        local prefix = sub(self.text, 1, self.pos - 1)
        local text = Source.prepare(self.raw, final)
        if sub(text, 1, self.pos - 1) ~= prefix then
            -- The prepared text no longer starts with the completed prefix: parse again.
            resetParse(self)
            self.revision = self.revision + 1
        end
        self.text = text
    else
        self.text = self.raw
    end
    advance(self, final)
    self.scannedAt = #self.raw
    self.scannedTail = #self.text - self.pos + 1
    return true
end

-- A copy of a query result with every list cut to `keep` of its length (at least one item kept
-- when the list was not empty). Used when live data is too large for the evaluation limits.
local function trimmed(v, keep, depth)
    if type(v) ~= "table" or v == OpenUI.null or depth > 12 then return v end
    if getmetatable(v) ~= nil and not OpenUI.isArray(v) then return v end
    local out = {}
    if OpenUI.isArray(v) then
        local n = #v
        local limit = math.floor(n * keep)
        if limit < 1 and n > 0 then limit = 1 end
        for i = 1, limit do out[i] = trimmed(v[i], keep, depth + 1) end
        return OpenUI.array(out)
    end
    for key, value in pairs(v) do out[key] = trimmed(value, keep, depth + 1) end
    return out
end

local function hasQueryResults(self)
    return self.queryResults ~= nil and next(self.queryResults) ~= nil
end

local function evaluate(self)
    if self.failure then return failureResult(self, self.failure) end
    if self.evalFailure and not self.finished then
        -- Do not pay for the same runaway evaluation again on every chunk.
        local held = failureResult(self, self.evalFailure)
        held.incomplete = self.incomplete
        return held
    end
    local stmts, order = self.stmts, self.order
    local pending = self.pending
    local usePending = pending ~= nil and stmts[pending.name] == nil
    -- A pending statement never replaces a completed one.
    if usePending then
        stmts[pending.name] = pending
        order[#order + 1] = pending.name
    end
    local input = {
        library = self.library,
        stmts = stmts,
        order = order,
        final = self.finished,
        limits = self.limits,
        functions = self.functions,
        userState = self.userState,
        text = self.text,
        incomplete = self.incomplete,
        -- Text that is only whitespace and comments does not count as text.
        hasText = Lexer.hasContent(self.text),
        invalid = self.invalid,
        queryResults = self.queryResults,
        hostTools = self.interactive,
        mutationStates = self.mutationStates,
    }
    local ok, result = pcall(Eval.run, input)
    local dataOverflow = false
    -- Live data must not blank a panel for good: when query results push the program over an
    -- evaluation limit, show fewer rows and say so. The program itself was within limits.
    if not ok and self.finished and hasQueryResults(self)
        and type(result) == "table" and result.openuiLimit then
        local limit = result.openuiLimit
        -- Over the limit without any data too: the program itself is too large (sticky below).
        input.queryResults = {}
        local fits = pcall(Eval.run, input)
        local keep = 0.5
        for _ = 1, fits and 8 or 0 do
            local cut = {}
            for name, value in pairs(self.queryResults) do cut[name] = trimmed(value, keep, 0) end
            input.queryResults = cut
            ok, result = pcall(Eval.run, input)
            if ok then
                result.errors[#result.errors + 1] = {
                    source = "runtime",
                    code = "data-truncated",
                    severity = "warning",
                    limit = limit,
                    message = "the live data was too large for the panel; only part of each list is shown",
                    hint = "Show fewer rows, for example with @Filter, or split the panel",
                }
                break
            end
            if type(result) ~= "table" or not result.openuiLimit then break end
            keep = keep / 2
        end
        -- Still too large: the failure below is not sticky, the next result may fit again.
        if not ok and fits then dataOverflow = true end
    end
    if usePending then
        stmts[pending.name] = nil
        order[#order] = nil
    end
    if not ok then
        local failure = toFailure(result)
        -- Limits are final for this stream; other failures may clear with more input.
        if failure.code == "limit-exceeded" and not dataOverflow then
            if self.finished then self.failure = failure else self.evalFailure = failure end
        end
        result = failureResult(self, failure)
        result.incomplete = self.incomplete
    end
    return result
end

local function refresh(self, revisionBefore, unchanged)
    if not unchanged then self.result = nil end
    local onUpdate = self.onUpdate
    if onUpdate and (self.revision ~= revisionBefore) then
        local ok, err = pcall(onUpdate, self:getResult())
        if not ok then self.lastCallbackError = tostring(err) end
    end
end

local function guarded(self, chunk, final)
    local revisionBefore = self.revision
    local ok, err = pcall(ingest, self, chunk, final)
    local skipped = ok and err == false
    if final then
        self.finished = true
        self.revision = self.revision + 1
    end
    if not ok then
        self.failure = toFailure(err)
        self.revision = self.revision + 1
    end
    refresh(self, revisionBefore, skipped)
end

function OpenUI.new(opts)
    opts = opts or {}
    local limits = {}
    for key, value in pairs(Eval.DEFAULT_LIMITS) do limits[key] = value end
    if type(opts.limits) == "table" then
        for key, value in pairs(opts.limits) do
            if type(value) == "number" then limits[key] = value end
        end
    end
    local userState = {}
    if type(opts.state) == "table" then
        for key, value in pairs(opts.state) do userState[key] = value end
    end
    local self = setmetatable({
        library = opts.library or {},
        limits = limits,
        functions = opts.functions or {},
        onUpdate = opts.onUpdate,
        userState = userState,
        -- Extension: the host runs queries (Session:setQueryResult). nil keeps queries on their
        -- defaults, exactly as language.md section 10 allows.
        queryResults = (opts.queries or opts.interactive) and {} or nil,
        -- Extension: the host runs actions, queries and mutations (OpenUI.mount).
        interactive = opts.interactive and true or false,
        mutationStates = opts.interactive and {} or nil,
        disposed = false,
    }, Session)
    resetStream(self)
    return self
end

-- Adds a chunk. Any byte boundary, any size; chunks after finish() start a new stream.
function Session:append(chunk)
    if self.disposed or self.failure and not self.finished then return self end
    if type(chunk) ~= "string" or chunk == "" then return self end
    if self.finished then resetStream(self) end
    guarded(self, chunk, false)
    return self
end

-- The host signals the end of the stream: the pending tail is finalized.
function Session:finish()
    if self.disposed or self.finished then return self end
    if self.failure then
        self.finished = true
        self.result = nil
        return self
    end
    guarded(self, nil, true)
    return self
end

function Session:getResult()
    if self.disposed then return Eval.emptyResult() end
    local result = self.result
    if not result then
        result = evaluate(self)
        self.result = result
    end
    return result
end

function Session:getDiagnostics()
    return self:getResult().errors
end

function Session:getSource()
    return self.raw or ""
end

-- Extension: a value the user (or the host's persisted state) wrote. Wins over the declared default.
-- A nil value forgets it, so the declared default (null if none) applies again: @Reset.
function Session:setState(name, value)
    if self.disposed or type(name) ~= "string" then return self end
    local before = self.revision
    self.userState[name] = value
    self.revision = self.revision + 1
    refresh(self, before)
    return self
end

-- Extension: the latest result of a query statement, as OpenUI values (OpenUI.fromLua). The
-- next result reads it instead of the query's defaults. Only for a session made with
-- `queries = true`; ignored otherwise. A nil value forgets the result.
function Session:setQueryResult(name, value)
    if self.disposed or type(name) ~= "string" or not self.queryResults then return self end
    local before = self.revision
    self.queryResults[name] = value
    self.revision = self.revision + 1
    refresh(self, before)
    return self
end

-- Extension: the host runs actions, queries and mutations (OpenUI.mount). From the next result on,
-- result.queries and result.mutations list every Query and Mutation statement with its evaluated
-- arguments, and neither is reported as unsupported.
function Session:setInteractive()
    if self.disposed or self.interactive then return self end
    local before = self.revision
    self.interactive = true
    self.queryResults = self.queryResults or {}
    self.mutationStates = {}
    self.revision = self.revision + 1
    refresh(self, before)
    return self
end

-- Extension (interactive sessions): the latest run of mutation statement `name` as
-- { status = "idle" | "loading" | "success" | "error", data = value, error = value }. References to
-- the mutation read it from the next result on. A nil value returns it to idle.
function Session:setMutationState(name, value)
    if self.disposed or type(name) ~= "string" or not self.mutationStates then return self end
    local before = self.revision
    self.mutationStates[name] = value
    self.revision = self.revision + 1
    refresh(self, before)
    return self
end

function Session:dispose()
    self.disposed = true
    self.onUpdate = nil
    self.result = nil
    self.raw, self.text = "", ""
    self.stmts, self.order, self.pending, self.invalid = {}, {}, nil, {}
    self.userState = {}
    if self.queryResults then self.queryResults = {} end
    if self.mutationStates then self.mutationStates = {} end
end

-- Batch parse: new + append + finish. opts: limits, functions, state.
function OpenUI.parse(source, library, opts)
    opts = opts or {}
    local session = OpenUI.new({
        library = library,
        limits = opts.limits,
        functions = opts.functions,
        state = opts.state,
    })
    session:append(source)
    session:finish()
    local result = session:getResult()
    session:dispose()
    return result
end

-- Expression parser (language.md sections 1.5, 1.6 and 2.1). Turns the tokens of one statement into
-- an explicit AST. Program text is only ever data: nothing here compiles or runs it.
--
-- AST nodes are tables with `k` (kind) and `p` (byte offset in the prepared text):
--   str/num/bool { v }      null
--   arr { items }           obj { keys, vals }
--   ref { name }            state { name }             assign { name, value }
--   comp { name, args }     call { name, args }        (call = @Name(...))
--   un { op, e }            bin { op, l, r }           tern { c, a, b }
--   member { o, field }     index { o, i }
local _, ns = ...
local OpenUI = ns.OpenUI

local Parser = {}
OpenUI.Parser = Parser

local MAX_EXPR_DEPTH = 200
Parser.MAX_EXPR_DEPTH = MAX_EXPR_DEPTH

-- Parser state for the statement being parsed (the runtime is single threaded).
local toks, count, idx, depth

local parseTernary

local function limitError()
    error({ openuiLimit = "depth", message = "expression is nested deeper than " .. MAX_EXPR_DEPTH .. " levels" }, 0)
end

local function isOp(v)
    local tok = toks[idx]
    return tok ~= nil and tok.t == "op" and tok.v == v
end

-- Skips to the closer that ends the current bracket level and consumes it.
local function skipToCloser(closer)
    local nested = 0
    while idx <= count do
        local tok = toks[idx]
        if tok.t == "op" then
            local v = tok.v
            if v == "(" or v == "[" or v == "{" then
                nested = nested + 1
            elseif v == ")" or v == "]" or v == "}" then
                if nested == 0 then
                    if v == closer then idx = idx + 1 end
                    return
                end
                nested = nested - 1
            end
        end
        idx = idx + 1
    end
end

-- arguments = expression { [","] expression } up to `closer`. Tokens that cannot start an
-- expression are skipped so one stray token never loses the rest of the list.
local function parseArguments(closer)
    local items, n = {}, 0
    while idx <= count do
        local tok = toks[idx]
        if tok.t == "op" and tok.v == closer then
            idx = idx + 1
            return items
        elseif tok.t == "op" and tok.v == "," then
            idx = idx + 1
        else
            local before, saved = idx, depth
            local expr = parseTernary()
            depth = saved
            if expr then
                n = n + 1
                items[n] = expr
            elseif idx == before then
                idx = idx + 1
            end
        end
    end
    return items
end

-- Object keys and member fields share one token set; anything else reads as the key "?".
local function keyText(tok)
    local t = tok.t
    if t == "str" then return tok.v end
    if t == "id" or t == "type" or t == "kw" or t == "num" or t == "state" then return tok.raw end
    return "?"
end

local function parseObject(pos)
    local keys, vals, n = {}, {}, 0
    while idx <= count do
        local tok = toks[idx]
        if tok.t == "op" and tok.v == "}" then
            idx = idx + 1
            break
        elseif tok.t == "op" and tok.v == "," then
            idx = idx + 1
        else
            local key = keyText(tok)
            idx = idx + 1
            if isOp(":") then
                idx = idx + 1
                local nextTok = toks[idx]
                local value = nil
                if nextTok and not (nextTok.t == "op" and (nextTok.v == "}" or nextTok.v == ",")) then
                    local before, saved = idx, depth
                    value = parseTernary()
                    depth = saved
                    if not value and idx == before then idx = idx + 1 end
                end
                -- An entry whose value has not arrived yet (implicit closing) is left out.
                if value then
                    n = n + 1
                    keys[n] = key
                    vals[n] = value
                end
            end
        end
    end
    return { k = "obj", p = pos, keys = keys, vals = vals }
end

local function parsePrimary()
    local tok = toks[idx]
    if not tok then return nil end
    local t, pos = tok.t, tok.p
    if t == "str" then
        idx = idx + 1
        return { k = "str", p = pos, v = tok.v }
    elseif t == "num" then
        idx = idx + 1
        return { k = "num", p = pos, v = tok.v }
    elseif t == "kw" then
        idx = idx + 1
        if tok.v == "null" then return { k = "null", p = pos } end
        return { k = "bool", p = pos, v = tok.v == "true" }
    elseif t == "id" then
        idx = idx + 1
        return { k = "ref", p = pos, name = tok.v }
    elseif t == "type" then
        idx = idx + 1
        if isOp("(") then
            idx = idx + 1
            depth = depth + 1
            if depth > MAX_EXPR_DEPTH then limitError() end
            local args = parseArguments(")")
            depth = depth - 1
            return { k = "comp", p = pos, name = tok.v, args = args }
        end
        return { k = "ref", p = pos, name = tok.v }
    elseif t == "state" then
        idx = idx + 1
        if isOp("=") then
            idx = idx + 1
            local value = parseTernary()
            if not value then return nil end
            return { k = "assign", p = pos, name = tok.v, value = value }
        end
        return { k = "state", p = pos, name = tok.v }
    elseif t == "fn" then
        idx = idx + 1
        local args = {}
        if isOp("(") then
            idx = idx + 1
            depth = depth + 1
            if depth > MAX_EXPR_DEPTH then limitError() end
            args = parseArguments(")")
            depth = depth - 1
        end
        return { k = "call", p = pos, name = tok.v, args = args }
    elseif t == "op" then
        local v = tok.v
        if v == "[" then
            idx = idx + 1
            depth = depth + 1
            if depth > MAX_EXPR_DEPTH then limitError() end
            local items = parseArguments("]")
            depth = depth - 1
            return { k = "arr", p = pos, items = items }
        elseif v == "{" then
            idx = idx + 1
            depth = depth + 1
            if depth > MAX_EXPR_DEPTH then limitError() end
            local obj = parseObject(pos)
            depth = depth - 1
            return obj
        elseif v == "(" then
            idx = idx + 1
            local saved = depth
            depth = depth + 1
            if depth > MAX_EXPR_DEPTH then limitError() end
            local expr = parseTernary()
            skipToCloser(")")
            depth = saved
            return expr
        end
    end
    return nil
end

local function parsePostfix()
    local expr = parsePrimary()
    if not expr then return nil end
    local saved = depth
    while true do
        local tok = toks[idx]
        if not tok or tok.t ~= "op" then break end
        depth = depth + 1
        if depth > MAX_EXPR_DEPTH then limitError() end
        if tok.v == "." then
            local field = toks[idx + 1]
            local ft = field and field.t
            if ft == "id" or ft == "type" or ft == "kw" or ft == "num" then
                idx = idx + 2
                expr = { k = "member", p = tok.p, o = expr, field = keyText(field) }
            else
                -- A "." without a field name (not arrived yet, or "1.") is ignored.
                idx = idx + 1
            end
        elseif tok.v == "[" then
            idx = idx + 1
            local inner = depth
            local index = parseTernary()
            skipToCloser("]")
            depth = inner
            if not index then return nil end
            expr = { k = "index", p = tok.p, o = expr, i = index }
        else
            break
        end
    end
    depth = saved
    return expr
end

local function parseUnary()
    local tok = toks[idx]
    if tok and tok.t == "op" and (tok.v == "!" or tok.v == "-") then
        -- Unary operators stack; collect them in a loop so a long chain cannot overflow the stack.
        local ops, n = {}, 0
        local positions = {}
        while tok and tok.t == "op" and (tok.v == "!" or tok.v == "-") do
            n = n + 1
            ops[n] = tok.v
            positions[n] = tok.p
            idx = idx + 1
            tok = toks[idx]
        end
        local saved = depth
        depth = depth + n
        if depth > MAX_EXPR_DEPTH then limitError() end
        local expr = parsePostfix()
        depth = saved
        if not expr then return nil end
        for i = n, 1, -1 do
            expr = { k = "un", p = positions[i], op = ops[i], e = expr }
        end
        return expr
    end
    return parsePostfix()
end

local LEVELS = {
    { ["*"] = true, ["/"] = true, ["%"] = true },
    { ["+"] = true, ["-"] = true },
    { [">"] = true, ["<"] = true, [">="] = true, ["<="] = true },
    { ["=="] = true, ["!="] = true },
    { ["&&"] = true },
    { ["||"] = true },
}

local function parseBinary(level)
    if level == 0 then return parseUnary() end
    local left = parseBinary(level - 1)
    if not left then return nil end
    local ops = LEVELS[level]
    local saved = depth
    while true do
        local tok = toks[idx]
        if not (tok and tok.t == "op" and ops[tok.v]) then break end
        idx = idx + 1
        -- A left-associative chain nests to the left, so every operator adds one AST level.
        depth = depth + 1
        if depth > MAX_EXPR_DEPTH then limitError() end
        local right = parseBinary(level - 1)
        if not right then
            -- A dangling operator (its operand has not arrived, or never will) is treated like
            -- trailing tokens: the expression read so far stands.
            break
        end
        left = { k = "bin", p = tok.p, op = tok.v, l = left, r = right }
    end
    depth = saved
    return left
end

parseTernary = function()
    local cond = parseBinary(6)
    if not cond then return nil end
    local tok = toks[idx]
    if tok and tok.t == "op" and tok.v == "?" then
        idx = idx + 1
        local saved = depth
        depth = depth + 1
        if depth > MAX_EXPR_DEPTH then limitError() end
        local a = parseTernary()
        if not a or not isOp(":") then
            depth = saved
            return nil
        end
        idx = idx + 1
        depth = saved + 1
        local b = parseTernary()
        depth = saved
        if not b then return nil end
        return { k = "tern", p = tok.p, c = cond, a = a, b = b }
    end
    return cond
end

-- Parses the right side of a scanned statement. Returns the AST, or nil when there is no
-- expression. Trailing tokens after a complete expression are ignored (`Count(x)` is the
-- reference `Count`, language.md section 1.5).
function Parser.parseExpression(tokens, tokenCount)
    toks, count, idx, depth = tokens, tokenCount or #tokens, 1, 0
    local ast = parseTernary()
    local trailing = idx <= count
    toks = nil
    return ast, trailing
end

-- Classifies a parsed statement (language.md section 2.1).
function Parser.statementKind(name, ast)
    if ast.k == "comp" then
        if ast.name == "Query" then return "query" end
        if ast.name == "Mutation" then return "mutation" end
    end
    if string.byte(name, 1) == 36 then return "state" end
    return "value"
end

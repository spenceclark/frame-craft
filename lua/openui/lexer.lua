-- Tokenizer and statement scanner (language.md sections 1.3, 1.4 and 4).
--
-- Lexer.scan reads ONE statement from a byte offset. It is the single place that decides where a
-- statement ends, so batch parsing, streaming and the edit merge agree byte for byte.
local _, ns = ...
local OpenUI = ns.OpenUI

local Lexer = {}
OpenUI.Lexer = Lexer

local byte, sub, find, char = string.byte, string.sub, string.find, string.char
local concat = table.concat
local floor = math.floor

-- Token types: "id" (lowercase or _ identifier), "type" (uppercase identifier), "state" ($name),
-- "fn" (@name, v without the @), "kw" (true/false/null), "str", "num", "op".
-- Fields: t, v, p (byte offset), raw (numbers and names: the source text).

local function utf8char(cp)
    if cp < 128 then
        return char(cp)
    elseif cp < 2048 then
        return char(192 + floor(cp / 64), 128 + cp % 64)
    elseif cp < 65536 then
        return char(224 + floor(cp / 4096), 128 + floor(cp / 64) % 64, 128 + cp % 64)
    end
    return char(240 + floor(cp / 262144), 128 + floor(cp / 4096) % 64,
        128 + floor(cp / 64) % 64, 128 + cp % 64)
end
Lexer.utf8char = utf8char

-- Removes a trailing incomplete UTF-8 sequence (a chunk boundary inside a character).
local function trimPartialUtf8(s)
    local n = #s
    for back = 0, 3 do
        local i = n - back
        if i < 1 then break end
        local c = byte(s, i)
        if c < 128 then
            break
        elseif c >= 192 then
            local need = (c >= 240 and 4) or (c >= 224 and 3) or 2
            if back + 1 < need then return sub(s, 1, i - 1) end
            break
        end
    end
    return s
end

local DQ_ESCAPES = { [110] = "\n", [116] = "\t", [114] = "\r", [98] = "\b", [102] = "\f" }
local SQ_ESCAPES = { [110] = "\n", [116] = "\t" }

local function hex4(text, i)
    local s = sub(text, i, i + 3)
    if #s == 4 and find(s, "^[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]$") then
        return tonumber(s, 16)
    end
    return nil
end

-- text[i] is the opening quote. Returns value, next offset, terminated.
local function lexString(text, i, n)
    local quote = byte(text, i)
    local double = quote == 34
    local pattern = double and '["\\]' or "['\\]"
    local parts, np = {}, 0
    local j = i + 1
    while true do
        local k = find(text, pattern, j)
        if not k then
            np = np + 1
            parts[np] = sub(text, j, n)
            return trimPartialUtf8(concat(parts)), n + 1, false
        end
        if k > j then
            np = np + 1
            parts[np] = sub(text, j, k - 1)
        end
        if byte(text, k) == quote then
            return concat(parts), k + 1, true
        end
        if k == n then
            -- The text ends mid-escape: a backslash is added before the string is closed.
            np = np + 1
            parts[np] = "\\"
            return concat(parts), n + 1, false
        end
        local e = byte(text, k + 1)
        j = k + 2
        local out
        if double then
            out = DQ_ESCAPES[e]
            if not out and e == 117 then
                local cp = hex4(text, k + 2)
                if cp then
                    j = k + 6
                    if cp >= 55296 and cp <= 56319 and sub(text, j, j + 1) == "\\u" then
                        local low = hex4(text, j + 2)
                        if low and low >= 56320 and low <= 57343 then
                            cp = 65536 + (cp - 55296) * 1024 + (low - 56320)
                            j = j + 6
                        end
                    end
                    if cp >= 55296 and cp <= 57343 then cp = 65533 end
                    out = utf8char(cp)
                elseif k + 5 > n then
                    -- A partly received unicode escape at the end of the buffer is dropped.
                    return trimPartialUtf8(concat(parts)), n + 1, false
                end
            end
        else
            out = SQ_ESCAPES[e]
        end
        np = np + 1
        parts[np] = out or char(e)
    end
end

-- Returns value, next offset, raw text.
local function lexNumber(text, i)
    local _, stop = find(text, "^%-?[0-9]+", i)
    local j = stop + 1
    local _, fracStop = find(text, "^%.[0-9]+", j)
    if fracStop then j = fracStop + 1 end
    local mantissaEnd = j - 1
    local e = byte(text, j)
    local usable = true
    if e == 101 or e == 69 then
        local _, expStop = find(text, "^[eE][+-]?[0-9]+", j)
        if expStop then
            j = expStop + 1
        else
            -- A dangling exponent marker belongs to the token but the token is not a usable number.
            j = j + 1
            usable = false
        end
    end
    local raw = sub(text, i, j - 1)
    local value = tonumber(usable and raw or sub(text, i, mantissaEnd)) or 0
    return value + 0.0, j, raw
end

local OPENERS = { [40] = 41, [91] = 93, [123] = 125 }      -- ( [ {
local CLOSERS = { [41] = true, [93] = true, [125] = true } -- ) ] }
local SINGLE = {
    [43] = "+", [42] = "*", [37] = "%", [63] = "?", [58] = ":", [46] = ".", [44] = ",",
    [45] = "-", [47] = "/",
}
local KEYWORDS = { ["true"] = true, ["false"] = true, ["null"] = true }

local function isIdentStart(c)
    return c ~= nil and ((c >= 97 and c <= 122) or (c >= 65 and c <= 90) or c == 95)
end

-- Skips whitespace, newlines and comments. Returns the offset of the next significant byte.
local function skipBlank(text, i, n)
    while i <= n do
        local c = byte(text, i)
        if c == 32 or c == 9 or c == 10 or c == 13 then
            i = i + 1
        elseif c == 35 or (c == 47 and byte(text, i + 1) == 47) then
            local nl = find(text, "\n", i, true)
            if not nl then return n + 1 end
            i = nl + 1
        elseif c == 47 and i == n then
            -- A lone "/" at the end of the buffer may still become a comment.
            return i
        else
            return i
        end
    end
    return i
end

-- True when the text holds anything besides whitespace and comments.
function Lexer.hasContent(text)
    local n = #text
    return skipBlank(text, 1, n) <= n
end

-- Reads one statement starting at `pos`.
--
-- Returns stmt, nextPos:
--   stmt == nil            nothing (more) to read; nextPos is where the unread tail starts.
--   stmt.complete == true  the statement ended; nextPos is the offset after it.
--   stmt.complete == false the pending tail; stmt.closed says implicit closing was needed.
-- Lines that are not `name = ...` are skipped and never returned.
function Lexer.scan(text, pos, final)
    local n = #text
    local i = pos
    local name, nameKind, nameStart
    -- 1. Find the start of a statement, skipping lines without the statement shape.
    while true do
        i = skipBlank(text, i, n)
        if i > n then return nil, i end
        local lineStart = i
        local j = i
        if byte(text, j) == 36 then j = j + 1 end
        local _, stop = find(text, "^[A-Za-z_][A-Za-z0-9_]*", j)
        local shape = false
        if stop then
            local k = stop + 1
            while true do
                local c = byte(text, k)
                if c == 32 or c == 9 then k = k + 1 else break end
            end
            if k > n then
                -- The name (or the spaces after it) touches the end of the buffer.
                if not final then return nil, lineStart end
            elseif byte(text, k) == 61 then
                if k == n and not final then return nil, lineStart end
                if byte(text, k + 1) ~= 61 then
                    shape = true
                    name = sub(text, lineStart, stop)
                    nameStart = lineStart
                    local first = byte(text, lineStart)
                    if first == 36 then
                        nameKind = "state"
                    elseif first >= 65 and first <= 90 then
                        nameKind = "type"
                    else
                        nameKind = "id"
                    end
                    i = k + 1
                end
            end
        elseif j > n and not final then
            return nil, lineStart
        end
        if shape then break end
        local nl = find(text, "\n", lineStart, true)
        if not nl then
            if final then return nil, n + 1 end
            return nil, lineStart
        end
        i = nl + 1
    end

    -- 2. Tokenize the expression up to the statement boundary.
    local tokens, nt = {}, 0
    local stack, depth = {}, 0
    local open = 0              -- ternaries open at bracket depth zero
    local needOperand = false   -- a depth-zero ":" still waits for its operand
    local prevValue = false     -- previous token is a value (decides what "-" means)
    local closed = false        -- implicit closing was needed
    local complete = false
    local lastEnd = i - 1
    local nextPos = n + 1

    while true do
        if i > n then break end
        local c = byte(text, i)
        if c == 32 or c == 9 or c == 13 then
            i = i + 1
        elseif c == 10 then
            if depth > 0 or open > 0 or needOperand then
                i = i + 1
                prevValue = false
            else
                local j = skipBlank(text, i + 1, n)
                if j > n or (byte(text, j) == 47 and j == n and not final) then
                    if final then
                        complete = true
                        nextPos = n + 1
                    else
                        nextPos = nameStart
                    end
                    break
                elseif byte(text, j) == 63 then
                    i = j
                    prevValue = false
                else
                    complete = true
                    nextPos = j
                    break
                end
            end
        elseif c == 35 or (c == 47 and byte(text, i + 1) == 47) then
            local nl = find(text, "\n", i, true)
            i = nl or (n + 1)
        elseif c == 34 or c == 39 then
            local value, nextI, terminated = lexString(text, i, n)
            nt = nt + 1
            tokens[nt] = { t = "str", v = value, p = i }
            if not terminated then closed = true end
            i = nextI
            lastEnd = i - 1
            prevValue = true
            if depth == 0 then needOperand = false end
        elseif (c >= 48 and c <= 57)
            or (c == 45 and not prevValue and find(text, "^[0-9]", i + 1)) then
            local value, nextI, raw = lexNumber(text, i)
            nt = nt + 1
            tokens[nt] = { t = "num", v = value, p = i, raw = raw }
            i = nextI
            lastEnd = i - 1
            prevValue = true
            if depth == 0 then needOperand = false end
        elseif isIdentStart(c) then
            local _, stop = find(text, "^[A-Za-z0-9_]*", i)
            local word = sub(text, i, stop)
            local kind
            if KEYWORDS[word] then
                kind = "kw"
            elseif c >= 65 and c <= 90 then
                kind = "type"
            else
                kind = "id"
            end
            nt = nt + 1
            tokens[nt] = { t = kind, v = word, p = i, raw = word }
            i = stop + 1
            lastEnd = stop
            prevValue = true
            if depth == 0 then needOperand = false end
        elseif (c == 36 or c == 64) and isIdentStart(byte(text, i + 1)) then
            local _, stop = find(text, "^[A-Za-z0-9_]*", i + 1)
            nt = nt + 1
            if c == 36 then
                tokens[nt] = { t = "state", v = sub(text, i, stop), p = i, raw = sub(text, i + 1, stop) }
                if depth == 0 then needOperand = false end
            else
                tokens[nt] = { t = "fn", v = sub(text, i + 1, stop), p = i, raw = sub(text, i + 1, stop) }
            end
            i = stop + 1
            lastEnd = stop
            prevValue = true
        elseif OPENERS[c] then
            depth = depth + 1
            stack[depth] = OPENERS[c]
            nt = nt + 1
            tokens[nt] = { t = "op", v = char(c), p = i }
            i = i + 1
            lastEnd = i - 1
            prevValue = false
        elseif CLOSERS[c] then
            -- A closing bracket that does not match is skipped and leaves the stack alone.
            if depth > 0 and stack[depth] == c then
                depth = depth - 1
                nt = nt + 1
                tokens[nt] = { t = "op", v = char(c), p = i }
                lastEnd = i
                prevValue = c ~= 125
                if depth == 0 then needOperand = false end
            end
            i = i + 1
        else
            local op, width = nil, 1
            local nextByte = byte(text, i + 1)
            if c == 61 then
                if nextByte == 61 then op, width = "==", 2 else op = "=" end
            elseif c == 33 then
                if nextByte == 61 then op, width = "!=", 2 else op = "!" end
            elseif c == 62 then
                if nextByte == 61 then op, width = ">=", 2 else op = ">" end
            elseif c == 60 then
                if nextByte == 61 then op, width = "<=", 2 else op = "<" end
            elseif c == 38 then
                op = "&&"
                if nextByte == 38 then width = 2 end
            elseif c == 124 then
                op = "||"
                if nextByte == 124 then width = 2 end
            else
                op = SINGLE[c]
            end
            if op then
                nt = nt + 1
                tokens[nt] = { t = "op", v = op, p = i }
                lastEnd = i + width - 1
                prevValue = false
                if depth == 0 then
                    if op == "?" then
                        open = open + 1
                        needOperand = false
                    elseif op == ":" and open > 0 then
                        open = open - 1
                        needOperand = true
                    end
                end
            end
            -- A character that matches no rule is skipped.
            i = i + width
        end
    end

    if not complete and i > n then
        if final then
            complete = true
            nextPos = n + 1
        else
            nextPos = nameStart
        end
    end
    if depth > 0 then
        closed = true
        for d = depth, 1, -1 do
            nt = nt + 1
            tokens[nt] = { t = "op", v = char(stack[d]), p = n + 1 }
        end
    end
    return {
        name = name,
        nameKind = nameKind,
        tokens = tokens,
        count = nt,
        start = nameStart,
        stop = lastEnd,
        complete = complete,
        closed = closed,
    }, nextPos
end

-- All statements of a complete text, in order (used by the edit merge and by tests).
function Lexer.scanAll(text)
    local out, count = {}, 0
    local pos = 1
    while true do
        local stmt, nextPos = Lexer.scan(text, pos, true)
        if not stmt then break end
        count = count + 1
        out[count] = stmt
        pos = nextPos
    end
    return out
end

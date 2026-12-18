-- Source preparation (language.md section 1.2): message marker lines and markdown fence extraction.
-- Comment stripping and trimming happen in the lexer, which treats comments as whitespace.
local _, ns = ...
local OpenUI = ns.OpenUI

local Source = {}
OpenUI.Source = Source

local find, sub, match, byte = string.find, string.sub, string.match, string.byte
local concat = table.concat

local MARKER = "]]>openui:"
local FENCE = "```"

-- True when `line` starts a statement: `name =` (not `==`), name being an identifier or $identifier.
local function startsStatement(line)
    local _, stop = find(line, "^[ \t]*%$?[A-Za-z_][A-Za-z0-9_]*[ \t]*=")
    if not stop then return false end
    return byte(line, stop + 1) ~= 61
end
Source.startsStatement = startsStatement

-- Tracks double-quoted strings across a line. Single quotes and comments do not shield a fence.
local function scanQuotes(line, inString)
    local i, n = 1, #line
    while i <= n do
        local c = byte(line, i)
        if inString then
            if c == 92 then
                i = i + 1
            elseif c == 34 then
                inString = false
            end
        elseif c == 34 then
            inString = true
        end
        i = i + 1
    end
    return inString
end

local function isCommentLine(line)
    return find(line, "^[ \t]*//") ~= nil or find(line, "^[ \t]*#") ~= nil
end

local function blockStartsStatement(lines)
    for i = 1, #lines do
        local line = lines[i]
        if find(line, "%S") and not isCommentLine(line) then
            return startsStatement(line)
        end
    end
    return false
end

-- Takes the program out of markdown code fences. Text without a fence line is returned unchanged.
local function extractFences(text)
    if not find(text, FENCE, 1, true) then return text end
    local blocks, nblocks = {}, 0
    local outside, nout = {}, 0
    local current = nil
    local inString = false
    local sawFence = false
    local pos, n = 1, #text
    while pos <= n do
        local nl = find(text, "\n", pos, true)
        local line = sub(text, pos, (nl or (n + 1)) - 1)
        pos = (nl or n) + 1
        local fenceRest = nil
        if not inString then
            local _, stop = find(line, "^[ \t]*```")
            if stop then
                local rest = sub(line, stop + 1)
                -- Three backticks that close again on the same line are inline code.
                if not find(rest, FENCE, 1, true) then fenceRest = rest end
            end
        end
        if fenceRest then
            sawFence = true
            if current then
                nblocks = nblocks + 1
                blocks[nblocks] = current
                current = nil
            else
                local tag, code = match(fenceRest, "^([%w_%-%+%.]*)(.*)$")
                current = { tag = tag, lines = {}, count = 0 }
                if find(code, "[^%s]") then
                    current.count = 1
                    current.lines[1] = code
                    inString = scanQuotes(code, inString)
                end
            end
        elseif current then
            current.count = current.count + 1
            current.lines[current.count] = line
            inString = scanQuotes(line, inString)
        else
            nout = nout + 1
            outside[nout] = line
            if inString or startsStatement(line) then
                inString = scanQuotes(line, inString)
            end
        end
    end
    if not sawFence then return text end
    if current then
        nblocks = nblocks + 1
        blocks[nblocks] = current
    end
    local parts, np = {}, 0
    local blockProgram = false
    for i = 1, nblocks do
        local block = blocks[i]
        if block.tag ~= "openui-js" then
            if blockStartsStatement(block.lines) then blockProgram = true end
            np = np + 1
            parts[np] = concat(block.lines, "\n")
        end
    end
    if blockProgram then return concat(parts, "\n") end
    for i = 1, nout do
        if startsStatement(outside[i]) then return concat(outside, "\n") end
    end
    if np > 0 then return concat(parts, "\n") end
    return concat(outside, "\n")
end

-- Message protocol (prompt.md section 7): keeps the last `content` section, or the text before the
-- first marker when there is no content marker.
local function stripMarkers(text, final)
    if not find(text, "]]>", 1, true) then return text end
    if not find(text, MARKER, 1, true) then
        if not final then
            -- Hold back a last line that may still become a marker line.
            local lastStart = 1
            local p = 1
            while true do
                local nl = find(text, "\n", p, true)
                if not nl then break end
                lastStart = nl + 1
                p = nl + 1
            end
            local last = sub(text, lastStart)
            if #last > 0 and #last < #MARKER and sub(MARKER, 1, #last) == last then
                return sub(text, 1, lastStart - 1)
            end
        end
        return text
    end
    local preamble, npre = {}, 0
    local content, ncontent = nil, 0
    local mode = "preamble"
    local pos, n = 1, #text
    while pos <= n do
        local nl = find(text, "\n", pos, true)
        local line = sub(text, pos, (nl or (n + 1)) - 1)
        local complete = nl ~= nil or final
        pos = (nl or n) + 1
        -- A content marker in the middle of a line starts a new line there.
        local mid = find(line, "]]>openui:content", 2, true)
        local head = nil
        if mid then
            local after = byte(line, mid + 17)
            if after == nil or after == 63 or after == 13 then
                head = sub(line, 1, mid - 1)
                line = sub(line, mid)
            end
        end
        if head then
            if mode == "preamble" then
                npre = npre + 1
                preamble[npre] = head
            elseif mode == "content" then
                ncontent = ncontent + 1
                content[ncontent] = head
            end
        end
        if sub(line, 1, #MARKER) == MARKER then
            if complete then
                local kind = match(line, "^([a-z]*)", #MARKER + 1)
                if kind == "content" then
                    mode = "content"
                    content, ncontent = {}, 0
                elseif kind == "end" then
                    mode = mode
                else
                    mode = "other"
                end
            end
            -- An incomplete last marker line is held back until its newline arrives.
        elseif not complete and #line < #MARKER and sub(MARKER, 1, #line) == line then
            mode = mode
        elseif mode == "preamble" then
            npre = npre + 1
            preamble[npre] = line
        elseif mode == "content" then
            ncontent = ncontent + 1
            content[ncontent] = line
        end
    end
    if content then return concat(content, "\n") end
    return concat(preamble, "\n")
end

-- True when `text` needs the slow path (marker stripping or fence extraction).
function Source.isSpecial(text, from)
    from = from or 1
    if from < 1 then from = 1 end
    return find(text, FENCE, from, true) ~= nil or find(text, "]]>", from, true) ~= nil
end

-- The program text of a response: markers stripped, fences extracted. Comments stay in (the lexer
-- skips them), so byte offsets of the result line up with what the lexer reports.
function Source.prepare(text, final)
    if final == nil then final = true end
    text = stripMarkers(text, final)
    return extractFences(text)
end

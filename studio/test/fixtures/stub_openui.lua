-- TEST DOUBLE. Not the OpenUI runtime and never loaded by Studio.
--
-- A tiny stand-in for ns.OpenUI.new (docs/contracts.md section 4) so that the JavaScript
-- plumbing (VM, command stream, surface, streaming order) can be tested without depending on
-- lua/openui. It understands whole lines of the form `name = Component(args)` with strings,
-- numbers, true/false/null, arrays and references, and does no validation at all.
-- The real runtime replaces it wherever lua/openui provides OpenUI.new.
local _, ns = ...
local OpenUI = ns.OpenUI or {}
ns.OpenUI = OpenUI
OpenUI.STUB = true
OpenUI.null = OpenUI.null or {}
OpenUI.array = OpenUI.array or function(t) return t or {} end
OpenUI.isArray = OpenUI.isArray or function(t) return type(t) == "table" end

local function parseValue(s, pos)
    pos = string.find(s, "%S", pos) or (#s + 1)
    local c = string.sub(s, pos, pos)
    if c == '"' then
        local out, i = {}, pos + 1
        while i <= #s do
            local ch = string.sub(s, i, i)
            if ch == "\\" then
                local nextCh = string.sub(s, i + 1, i + 1)
                out[#out + 1] = nextCh == "n" and "\n" or nextCh
                i = i + 2
            elseif ch == '"' then
                return { kind = "value", value = table.concat(out) }, i + 1
            else
                out[#out + 1] = ch
                i = i + 1
            end
        end
        return nil
    elseif c == "[" then
        local items = {}
        pos = pos + 1
        while true do
            pos = string.find(s, "%S", pos)
            if not pos then return nil end
            if string.sub(s, pos, pos) == "]" then return { kind = "array", items = items }, pos + 1 end
            local item
            item, pos = parseValue(s, pos)
            if not item then return nil end
            items[#items + 1] = item
            pos = string.find(s, "%S", pos)
            if not pos then return nil end
            if string.sub(s, pos, pos) == "," then pos = pos + 1 end
        end
    end
    local number = string.match(s, "^-?%d+%.?%d*", pos)
    if number then return { kind = "value", value = tonumber(number) }, pos + #number end
    local ident = string.match(s, "^[%a_$][%w_]*", pos)
    if not ident then return nil end
    pos = pos + #ident
    if ident == "true" then return { kind = "value", value = true }, pos end
    if ident == "false" then return { kind = "value", value = false }, pos end
    if ident == "null" then return { kind = "value", value = OpenUI.null }, pos end
    if string.sub(s, pos, pos) ~= "(" then return { kind = "ref", name = ident }, pos end
    local args = {}
    pos = pos + 1
    while true do
        pos = string.find(s, "%S", pos)
        if not pos then return nil end
        if string.sub(s, pos, pos) == ")" then return { kind = "call", name = ident, args = args }, pos + 1 end
        local arg
        arg, pos = parseValue(s, pos)
        if not arg then return nil end
        args[#args + 1] = arg
        pos = string.find(s, "%S", pos)
        if not pos then return nil end
        if string.sub(s, pos, pos) == "," then pos = pos + 1 end
    end
end

local Session = {}
Session.__index = Session

function OpenUI.new(opts)
    return setmetatable({
        library = opts.library, buffer = "", source = "", statements = {}, order = {},
        finished = false, incomplete = false,
    }, Session)
end

local function commit(self, line)
    local name, rest = string.match(line, "^%s*([%a_$][%w_]*)%s*=%s*(.-)%s*$")
    if not name then return false end
    local expr = parseValue(rest, 1)
    if not expr then return false end
    if not self.statements[name] then self.order[#self.order + 1] = name end
    self.statements[name] = expr
    return true
end

function Session:append(chunk)
    self.source = self.source .. chunk
    self.buffer = self.buffer .. chunk
    while true do
        local newline = string.find(self.buffer, "\n", 1, true)
        if not newline then break end
        commit(self, string.sub(self.buffer, 1, newline - 1))
        self.buffer = string.sub(self.buffer, newline + 1)
    end
end

function Session:finish()
    if string.find(self.buffer, "%S") then
        if not commit(self, self.buffer) then self.incomplete = true end
    end
    self.buffer = ""
    self.finished = true
end

function Session:getResult()
    local unresolved, seen, count = {}, {}, 0
    local build
    local function resolve(expr, path, depth)
        if depth > 24 then return nil end
        if expr.kind == "value" then return expr.value end
        if expr.kind == "ref" then
            local target = self.statements[expr.name]
            if not target then
                if not seen[expr.name] then
                    seen[expr.name] = true
                    unresolved[#unresolved + 1] = expr.name
                end
                return nil
            end
            local value = resolve(target, path, depth + 1)
            if type(value) == "table" and value.type then value.statementId = expr.name end
            return value
        end
        if expr.kind == "array" then
            local out = OpenUI.array({})
            for i = 1, #expr.items do
                local value = resolve(expr.items[i], path .. ":" .. string.format("%d", i), depth + 1)
                if value ~= nil then out[#out + 1] = value end
            end
            return out
        end
        return build(expr, path, depth)
    end
    build = function(expr, path, depth)
        count = count + 1
        local def = self.library and self.library.components and self.library.components[expr.name]
        local node = { type = expr.name, props = {}, path = path }
        for i = 1, #expr.args do
            local propName = def and def.props[i] and def.props[i].name or ("arg" .. string.format("%d", i))
            node.props[propName] = resolve(expr.args[i], path .. "/" .. propName, depth + 1)
        end
        return node
    end
    local root
    local entry = self.statements.root
    if entry and entry.kind == "call" then
        root = build(entry, "root", 0)
        root.statementId = "root"
    end
    table.sort(unresolved)
    local names = {}
    for i = 1, #self.order do names[i] = self.order[i] end
    return {
        root = root, errors = {}, unresolved = unresolved, orphans = {}, statements = names,
        state = {}, incomplete = self.incomplete, finished = self.finished, fatal = false,
        nodeCount = count,
    }
end

function Session:getDiagnostics() return {} end
function Session:getSource() return self.source end
function Session:dispose() end

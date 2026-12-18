-- FrameCraft addon entry point. Last file of the .toc, after Generated.lua.
--
-- At load this file only registers two events and the slash command. At PLAYER_LOGIN it reads
-- ns.generated (written by FrameCraft Studio), validates every panel on its own and hands each
-- valid one to the shared renderer with the native toolkit and data source. Panel source is
-- OpenUI Lang text and is only ever parsed as data; nothing here compiles or evaluates it.
local addonName, ns = ...
local FC = ns.FrameCraft
local Addon = FC and FC.Addon
if not (Addon and Addon.Persistence and Addon.NativeToolkit and Addon.NativeData) then
    return                         -- an earlier file failed to load; the client already said so
end

local Persistence = Addon.Persistence
local limits = Addon.limits
local displayText, formatInt = Addon.displayText, Addon.formatInt
local lower = string.lower

Addon.started = false
Addon.state = nil                  -- what the last start() found, for /framecraft status

-- reading Generated.lua -------------------------------------------------------------------

local function skip(info, index, id, title, reason)
    info.skipped[#info.skipped + 1] = {
        index = index,
        id = type(id) == "string" and displayText(id, 40) or nil,
        title = type(title) == "string" and displayText(title, limits.maxTitleBytes) or nil,
        reason = reason,
    }
end

-- Validate ns.generated without trusting any field. Returns
--   { ok, problem, revision, libraryVersion, panels = { { id, title, source, index } },
--     skipped = { { index, id, title, reason } }, ignored = n }
function Addon.readGenerated(generated)
    local info = { ok = false, revision = "none", libraryVersion = "?", panels = {}, skipped = {},
        ignored = 0 }
    if type(generated) ~= "table" then
        info.problem = "Generated.lua did not load (ns.generated is missing)."
        return info
    end
    if type(generated.revision) == "string" and generated.revision ~= "" then
        info.revision = displayText(generated.revision, 64)
    end
    if type(generated.libraryVersion) == "string" then
        info.libraryVersion = displayText(generated.libraryVersion, 32)
    end
    if generated.schemaVersion ~= Addon.SCHEMA_VERSION then
        info.problem = "Generated.lua uses a schema this addon version does not understand."
        return info
    end
    if type(generated.panels) ~= "table" then
        info.problem = "Generated.lua has no panel list."
        return info
    end
    info.ok = true
    local seen = {}
    local index = 0
    while true do
        index = index + 1
        local panel = generated.panels[index]
        if panel == nil then break end
        if index > limits.maxPanels then
            info.ignored = info.ignored + 1
        elseif type(panel) ~= "table" then
            skip(info, index, nil, nil, "not a panel entry")
        else
            local id, title, source = panel.id, panel.title, panel.source
            if type(id) ~= "string" or id == "" or #id > limits.maxIdBytes then
                skip(info, index, nil, title, "missing or invalid id")
            elseif seen[id] then
                skip(info, index, id, title, "duplicate id")
            elseif type(title) ~= "string" then
                skip(info, index, id, nil, "title is not text")
            elseif type(source) ~= "string" or source == "" then
                skip(info, index, id, title, "no source")
            elseif #source > limits.maxSourceBytes then
                skip(info, index, id, title, "source is larger than 64 KiB")
            else
                seen[id] = true
                if title == "" then title = "Untitled" end
                info.panels[#info.panels + 1] = {
                    id = id, index = index, source = source,
                    title = Addon.truncate(title, limits.maxTitleBytes),
                }
            end
        end
        if index >= limits.maxPanels + 1000 then break end   -- never loop on a hostile table
    end
    return info
end

-- starting and stopping -------------------------------------------------------------------

local function rendererAvailable()
    local renderer = FC.Renderer
    local openui = ns.OpenUI
    if type(renderer) ~= "table" or type(renderer.new) ~= "function" then
        return false, "The panel renderer is not part of this build yet."
    end
    if type(openui) ~= "table" or type(openui.new) ~= "function" then
        return false, "The OpenUI runtime is not part of this build yet."
    end
    if type(ns.FrameCraftLibrary) ~= "table" then
        return false, "The component library is not part of this build yet."
    end
    return true
end

local function toolkitAndData()
    if not Addon.toolkit then
        Addon.toolkit = Addon.NativeToolkit.new({
            prefs = function(panelId) return Persistence.panel(panelId) end,
            onError = Addon.reportError,
            readTimer = function(key) return Addon.Timers.read(key) end,
            readUnit = function(key) return Addon.Timers.readUnit(key) end,
        })
    end
    if not Addon.data then
        Addon.data = Addon.NativeData.new({ onError = Addon.reportError })
    end
    return Addon.toolkit, Addon.data
end

-- Counts of a parse result, for status lines. Never keeps the result itself.
local function summarize(entry, result)
    if type(result) ~= "table" then return end
    local errors, warnings, first = 0, 0, nil
    if type(result.errors) == "table" then
        for i = 1, #result.errors do
            local item = result.errors[i]
            if type(item) == "table" and item.severity == "warning" then
                warnings = warnings + 1
            else
                errors = errors + 1
                if not first and type(item) == "table" and type(item.message) == "string" then
                    first = displayText(item.message, 120)
                end
            end
        end
    end
    entry.errors, entry.warnings, entry.firstError = errors, warnings, first
    entry.hasRoot = result.root ~= nil and result.fatal ~= true
    entry.incomplete = result.incomplete == true
end

-- Build one panel. Returns true, or false plus a reason when the definition cannot be drawn.
-- Lua errors are left to the caller's pcall.
local function createPanel(entry, spec, toolkit, data)
    local prefs = Persistence.panel(spec.id)
    local renderError
    local panel = FC.Renderer.new({
        panelId = spec.id,
        title = spec.title,
        library = ns.FrameCraftLibrary,
        toolkit = toolkit,
        data = data,
        store = prefs.state,       -- the live SavedVariables table: ticks persist without copying
        onError = function(message)
            renderError = message
            entry.renderErrors = (entry.renderErrors or 0) + 1
            if entry.renderErrors <= 2 then
                Addon.reportError("panel '" .. entry.title .. "'", message)
            end
        end,
        onDiagnostics = function(result) summarize(entry, result) end,
    })
    entry.renderer = panel
    summarize(entry, panel:setSource(spec.source))
    if entry.hasRoot == false then
        return false, "nothing to draw: " .. (entry.firstError or "the definition has no valid root")
    end
    if type(panel.flush) == "function" and panel:flush() == false then
        return false, "drawing failed: " .. displayText(tostring(renderError or "unknown error"), 120)
    end
    return true
end

local function discard(entry, toolkit)
    local panel = entry.renderer
    entry.renderer = nil
    if panel then pcall(panel.destroy, panel) end
    pcall(toolkit.destroyRootById, toolkit, entry.id)   -- a half-built window must not stay
end

-- Status strings are kept display-safe (pipes doubled) for chat. The toolkit escapes text
-- itself, so strings handed to widgets are turned back into the raw text first.
local function raw(text)
    if type(text) ~= "string" then return text end
    return (string.gsub(text, "||", "|"))
end

local function showDiagnostic(state, toolkit, data, reason)
    local info = {
        revision = raw(state.revision), libraryVersion = raw(state.libraryVersion), reason = reason,
        panels = {}, problems = {},
        state = Persistence.panel(Addon.DIAGNOSTIC_PANEL_ID).state,
    }
    for i = 1, #state.entries do
        local entry = state.entries[i]
        info.panels[#info.panels + 1] = { title = raw(entry.title), note = raw(entry.reason) }
    end
    if state.problem then info.problems[#info.problems + 1] = state.problem end
    for i = 1, #state.skipped do
        local item = state.skipped[i]
        info.problems[#info.problems + 1] = "Skipped panel " .. formatInt(item.index) .. " ("
            .. raw(item.title or item.id or "?") .. "): " .. item.reason
    end
    local ok, handle = pcall(Addon.Diagnostic.show, toolkit, data, info)
    if ok then
        state.diagnostic = handle
    else
        Addon.reportError("diagnostic panel", handle)
        pcall(toolkit.destroyRootById, toolkit, Addon.DIAGNOSTIC_PANEL_ID)
    end
end

function Addon.start()
    if Addon.started then return Addon.state end
    Addon.started = true
    Persistence.db()

    local info = Addon.readGenerated(ns.generated)
    local state = {
        revision = info.revision, libraryVersion = info.libraryVersion, problem = info.problem,
        entries = {}, skipped = info.skipped, ignored = info.ignored, rendered = 0,
    }
    Addon.state = state
    if info.problem then Addon.note("generated", info.problem) end
    if info.ignored > 0 then
        Addon.note("generated", formatInt(info.ignored) .. " panels beyond the limit of "
            .. formatInt(limits.maxPanels) .. " were ignored")
    end

    local deployed = { [Addon.DIAGNOSTIC_PANEL_ID] = true }
    for i = 1, #info.panels do deployed[info.panels[i].id] = true end
    Persistence.prune(deployed)

    local toolkit, data = toolkitAndData()
    local available, missing = rendererAvailable()
    state.rendererLoaded = available
    local library = ns.FrameCraftLibrary
    if available and type(library.version) == "string" and library.version ~= info.libraryVersion
        and info.ok then
        Addon.note("generated", "deployed for library " .. info.libraryVersion
            .. " but this addon has library " .. displayText(library.version, 32))
    end

    for i = 1, #info.panels do
        local spec = info.panels[i]
        local entry = { id = spec.id, title = displayText(spec.title), index = spec.index }
        state.entries[#state.entries + 1] = entry
        if available then
            local ok, drawn, reason = pcall(createPanel, entry, spec, toolkit, data)
            if ok and drawn then
                entry.status = "rendered"
                state.rendered = state.rendered + 1
            else
                if not ok then
                    reason = "error: "
                        .. displayText(Addon.reportError("panel '" .. entry.title .. "'", drawn))
                end
                discard(entry, toolkit)
                entry.status, entry.reason = "failed", reason
                Addon.note("panel", "'" .. entry.title .. "' was not drawn: " .. tostring(reason))
            end
        else
            entry.status = "listed"
        end
    end

    if state.rendered == 0 then
        local reason = missing
        if available then
            if #info.panels == 0 then
                reason = info.problem or "No panels are deployed."
            else
                reason = "None of the deployed panels could be drawn."
            end
        elseif info.problem then
            reason = info.problem
        else
            reason = missing .. " Showing what is deployed instead."
        end
        showDiagnostic(state, toolkit, data, reason)
    end
    return state
end

-- Tear everything down (frames go back to the pools). start() can run again afterwards.
function Addon.stop()
    local state, toolkit = Addon.state, Addon.toolkit
    if state and toolkit then
        if state.diagnostic then
            pcall(Addon.Diagnostic.destroy, state.diagnostic)
            state.diagnostic = nil
        end
        for i = 1, #state.entries do discard(state.entries[i], toolkit) end
        pcall(toolkit.destroyAll, toolkit)
    end
    if Addon.data then
        pcall(Addon.data.destroy, Addon.data)
        Addon.data = nil
    end
    Addon.state = nil
    Addon.started = false
end

-- slash commands --------------------------------------------------------------------------

local function panelIds()
    local ids, state = {}, Addon.state
    if not state then return ids end
    for i = 1, #state.entries do
        if state.entries[i].status == "rendered" then ids[#ids + 1] = state.entries[i].id end
    end
    if state.diagnostic then ids[#ids + 1] = Addon.DIAGNOSTIC_PANEL_ID end
    return ids
end

-- Lines for /framecraft status. Everything in them is display-safe.
function Addon.statusLines()
    local lines, state = {}, Addon.state
    if not state then
        lines[1] = "version " .. Addon.VERSION .. ", not started yet"
        return lines
    end
    local library = ns.FrameCraftLibrary
    local runtime = type(library) == "table" and type(library.version) == "string"
        and displayText(library.version, 32) or "not loaded"
    lines[#lines + 1] = "version " .. Addon.VERSION .. ", revision " .. state.revision
        .. ", library " .. state.libraryVersion .. " (addon has " .. runtime .. ")"
    lines[#lines + 1] = formatInt(#state.entries) .. " panels deployed, "
        .. formatInt(state.rendered) .. " drawn, " .. formatInt(#state.skipped) .. " skipped; renderer "
        .. (state.rendererLoaded and "loaded" or "not in this build")
    if state.problem then lines[#lines + 1] = state.problem end
    local toolkit = Addon.toolkit
    for i = 1, #state.entries do
        local entry = state.entries[i]
        local text = "  " .. formatInt(entry.index) .. ". " .. entry.title .. ": "
        if entry.status == "rendered" then
            local prefs = Persistence.peek(entry.id) or {}
            text = text .. (toolkit:isShown(entry.id) and "shown" or "hidden")
                .. (prefs.locked and ", locked" or ", unlocked")
            if (entry.errors or 0) > 0 then
                text = text .. ", " .. formatInt(entry.errors) .. " errors"
                if entry.firstError then text = text .. " (" .. entry.firstError .. ")" end
            end
            if entry.incomplete then text = text .. ", incomplete definition" end
            if (entry.warnings or 0) > 0 then
                text = text .. ", " .. formatInt(entry.warnings) .. " warnings"
            end
            if (entry.renderErrors or 0) > 0 then text = text .. ", drawing errors" end
        elseif entry.status == "failed" then
            text = text .. "not drawn, " .. tostring(entry.reason)
        else
            text = text .. "deployed, waiting for the renderer"
        end
        lines[#lines + 1] = text
    end
    for i = 1, #state.skipped do
        local item = state.skipped[i]
        lines[#lines + 1] = "  skipped " .. formatInt(item.index) .. " ("
            .. (item.title or item.id or "?") .. "): " .. item.reason
    end
    if toolkit and toolkit.timerReport then
        local t = toolkit:timerReport()
        if t.total > 0 then
            lines[#lines + 1] = "timers: " .. formatInt(t.total) .. " live, "
                .. formatInt(t.native) .. " run by the game, " .. formatInt(t.plain)
                .. " from plain times, " .. formatInt(t.ready) .. " ready, "
                .. formatInt(t.unknown) .. " unknown"
        end
        local u = toolkit:timerReport("unitbar")
        if u.total > 0 then
            lines[#lines + 1] = "unit bars: " .. formatInt(u.total) .. " live, "
                .. formatInt(u.native) .. " from hidden values, " .. formatInt(u.plain)
                .. " plain, " .. formatInt(u.unknown) .. " unknown"
        end
    end
    if state.ignored > 0 then
        lines[#lines + 1] = "  " .. formatInt(state.ignored) .. " more panels ignored (limit "
            .. formatInt(limits.maxPanels) .. ")"
    end
    local notes = Addon.diagnostics
    local first = #notes - 4
    if first < 1 then first = 1 end
    for i = first, #notes do
        lines[#lines + 1] = "  note (" .. notes[i].kind .. "): " .. displayText(notes[i].message)
    end
    return lines
end

local function trim(text)
    return (string.gsub(text, "^%s*(.-)%s*$", "%1"))
end

-- Find a drawn panel by exact id, exact title or unique title prefix (case-insensitive).
local function findPanels(query)
    local state = Addon.state
    local matches = {}
    if not state or query == "" then return matches end
    local candidates = {}
    for i = 1, #state.entries do
        local entry = state.entries[i]
        if entry.status == "rendered" then candidates[#candidates + 1] = entry end
    end
    if state.diagnostic then
        candidates[#candidates + 1] = { id = Addon.DIAGNOSTIC_PANEL_ID, title = "FrameCraft" }
    end
    local wanted = lower(displayText(query))
    for i = 1, #candidates do
        if candidates[i].id == query then return { candidates[i] } end
    end
    for i = 1, #candidates do
        if lower(candidates[i].title) == wanted then matches[#matches + 1] = candidates[i] end
    end
    if #matches > 0 then return matches end
    for i = 1, #candidates do
        if string.sub(lower(candidates[i].title), 1, #wanted) == wanted then
            matches[#matches + 1] = candidates[i]
        end
    end
    return matches
end

local HELP = "commands: status, lock, unlock, show, hide, toggle <panel title or id>, reset, probe"

function Addon.command(message)
    local text = trim(type(message) == "string" and message or "")
    local word, rest = string.match(text, "^(%S*)%s*(.*)$")
    word = lower(word or "")
    local say = Addon.print
    if word == "" or word == "help" then
        say(HELP)
        return
    end
    if not Addon.started then
        say("not ready yet, try again after the loading screen")
        return
    end
    local toolkit = Addon.toolkit
    if word == "status" then
        local lines = Addon.statusLines()
        for i = 1, #lines do say(lines[i]) end
    elseif word == "lock" or word == "unlock" then
        local ids = panelIds()
        for i = 1, #ids do toolkit:setLocked(ids[i], word == "lock") end
        say(word == "lock" and "panels locked" or "panels unlocked, drag them to move")
    elseif word == "show" or word == "hide" then
        local ids = panelIds()
        for i = 1, #ids do toolkit:setShown(ids[i], word == "show") end
        say(word == "show" and "panels shown" or "panels hidden, /framecraft show brings them back")
    elseif word == "toggle" then
        local matches = findPanels(rest or "")
        if #matches == 1 then
            local shown = not toolkit:isShown(matches[1].id)
            toolkit:setShown(matches[1].id, shown)
            say(matches[1].title .. (shown and " shown" or " hidden"))
        elseif #matches == 0 then
            say("no panel matches that title or id; see /framecraft status")
        else
            say("more than one panel matches; use a longer title or the id")
        end
    elseif word == "probe" then
        local probe = Addon.Probe
        if type(probe) ~= "table" or type(probe.run) ~= "function" then
            say("the probe is not loaded: quit the game completely and start it again (a /reload is not enough after an update that adds files)")
            return
        end
        local ok, failure, summary = pcall(probe.run)
        if ok then
            say(summary)
        else
            Addon.reportError("probe", failure)
            say("the probe failed; see /framecraft status")
        end
    elseif word == "reset" then
        Addon.stop()
        Persistence.reset()
        Addon.clearDiagnostics()
        Addon.start()
        say("positions, locks and ticks were reset")
    else
        say(HELP)
    end
end

-- "/fc" only when no other addon or built-in command already uses it.
local function shortSlashIsFree()
    local globals = _G
    if type(globals) ~= "table" or type(SlashCmdList) ~= "table" then return false end
    for key in pairs(SlashCmdList) do
        if type(key) == "string" and key ~= "FRAMECRAFT" then
            for i = 1, 20 do
                local alias = globals["SLASH_" .. key .. formatInt(i)]
                if type(alias) ~= "string" then break end
                if lower(alias) == "/fc" then return false end
            end
        end
    end
    return true
end

if type(SlashCmdList) == "table" then
    SLASH_FRAMECRAFT1 = "/framecraft"
    SlashCmdList.FRAMECRAFT = function(message)
        Addon.command(message)
    end
end

-- events ----------------------------------------------------------------------------------

local function announce(state)
    local text = "revision " .. state.revision .. ", " .. formatInt(state.rendered) .. " of "
        .. formatInt(#state.entries) .. " panels drawn. /framecraft for commands."
    Addon.print(text)
    local problems = 0
    for i = 1, #state.entries do
        local entry = state.entries[i]
        if entry.status == "failed" then
            problems = problems + 1
            if problems <= 3 then
                Addon.print("'" .. entry.title .. "' was not drawn: " .. tostring(entry.reason))
            end
        end
    end
    for i = 1, #state.skipped do
        problems = problems + 1
        if problems <= 3 then
            local item = state.skipped[i]
            Addon.print("skipped panel " .. formatInt(item.index) .. ": " .. item.reason)
        end
    end
    if problems > 3 then
        Addon.print(formatInt(problems - 3) .. " more problems, see /framecraft status")
    end
end

local function login()
    if Addon.started then return end
    if type(SlashCmdList) == "table" and shortSlashIsFree() then
        SLASH_FRAMECRAFT2 = "/fc"
    end
    announce(Addon.start())
end

local events = CreateFrame("Frame")
Addon.events = events
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_LOGIN")
events:SetScript("OnEvent", function(_, event, arg1)
    if event == "ADDON_LOADED" then
        if arg1 ~= addonName then return end
        Persistence.load()         -- SavedVariables exist from this moment on
        if IsLoggedIn and IsLoggedIn() then login() end   -- loaded after the login screen
    elseif event == "PLAYER_LOGIN" then
        login()
    end
end)

-- Native data source: the WoW implementation of docs/contracts.md section 5.2.
--
--   data:get(topic, arg) -> plain value or nil     nil means unknown, never 0
--   data:subscribe(topic, arg, fn) -> token        fn() after the value may have changed
--   data:unsubscribe(token)
--   data:query(tool, args) -> plain table or nil   one run of a query (queries.lua)
--   data:watch(tool, args, fn, refreshSeconds) -> token   fn() after the result may have changed
--
-- Only ordinary values leave this file. Every API result goes through the secret guard first;
-- a secret, a missing API or an API error all read as nil ("unknown"). One shared event frame
-- feeds every subscription, and bursts of events (looting fires BAG_UPDATE_DELAYED and
-- PLAYER_MONEY back to back) are collapsed into one debounced notification pass.
local _, ns = ...
local Addon = ns.FrameCraft.Addon

local Data = {}
Data.__index = Data
Addon.NativeData = Data

Data.DEBOUNCE_SECONDS = 0.1

local floor = math.floor
local isSecret, plain = Addon.isSecret, Addon.plain
local plainNumber, plainString = Addon.plainNumber, Addon.plainString

-- Events that can change each topic. PLAYER_ENTERING_WORLD refreshes everything because bag
-- and money reads can come back empty during the first moments of a login.
local TOPIC_EVENTS = {
    money = { "PLAYER_MONEY", "PLAYER_ENTERING_WORLD" },
    bags = { "BAG_UPDATE_DELAYED", "PLAYER_ENTERING_WORLD" },
    item = { "BAG_UPDATE_DELAYED", "GET_ITEM_INFO_RECEIVED", "PLAYER_ENTERING_WORLD" },
}

-- readers ---------------------------------------------------------------------------------

local readers = {}

function readers.money()
    if not GetMoney then return nil end
    local copper = plainNumber(GetMoney())
    if not copper or copper < 0 then return nil end
    return copper
end

function readers.bags()
    local api = C_Container
    local numSlots = api and api.GetContainerNumSlots or GetContainerNumSlots
    local numFree = api and api.GetContainerNumFreeSlots or GetContainerNumFreeSlots
    if not numSlots or not numFree then return nil end
    local lastBag = plainNumber(NUM_BAG_SLOTS) or 4
    local total, free = 0, 0
    for bag = 0, lastBag do
        local slots = numSlots(bag)
        if isSecret(slots) then return nil end
        if type(slots) ~= "number" then
            if bag == 0 then return nil end        -- the backpack always exists: not loaded yet
            slots = 0                              -- an empty bag slot
        end
        if slots > 0 then
            local freeSlots = plainNumber((numFree(bag)))
            if not freeSlots then return nil end
            total = total + slots
            free = free + freeSlots
        end
    end
    if total <= 0 or free > total then return nil end
    return { used = total - free, total = total }
end

-- Item ids are whole numbers. The same id always yields the same table key, whether the
-- caller passed 3858 or (on Lua 5.3+) 3858.0; nothing here turns a number into a string key.
local function validItemId(arg)
    local id = plainNumber(arg)
    if not id or id < 1 or id > 2147483647 or id ~= floor(id) then return nil end
    return floor(id)
end

function readers.item(arg)
    local id = validItemId(arg)
    if not id then return nil end
    local api = C_Item
    local getCount = api and api.GetItemCount or GetItemCount
    if not getCount then return nil end
    local count = plainNumber((getCount(id)))
    if not count or count < 0 then return nil end

    local name, icon
    local getInfo = api and api.GetItemInfo or GetItemInfo
    if getInfo then
        -- Returns nothing until the client has the item cached; GET_ITEM_INFO_RECEIVED follows.
        local ok, itemName, _, _, _, _, _, _, _, _, itemIcon = pcall(getInfo, id)
        if ok then
            name = plainString(itemName)
            icon = plain(itemIcon)
        end
    end
    if icon == nil and api and api.GetItemIconByID then
        local ok, itemIcon = pcall(api.GetItemIconByID, id)
        if ok then icon = plain(itemIcon) end
    end
    if type(icon) ~= "number" and type(icon) ~= "string" then icon = nil end
    return { count = count, name = name, icon = icon }
end

-- profession and reputation are P1 (contracts section 5.2): unknown until they are built.

-- data source -----------------------------------------------------------------------------

-- opts.delay: debounce in seconds (default 0.1). opts.onError(where, err): caught errors.
function Data.new(opts)
    opts = opts or {}
    local self = setmetatable({}, Data)
    self.delay = plainNumber(opts.delay) or Data.DEBOUNCE_SECONDS
    self.onError = opts.onError
    self.subs = {}                 -- token -> { topic, arg, fn, known }
    self.nextToken = 0
    self.eventRefs = {}            -- event -> number of subscriptions that need it
    self.dirty = nil               -- { money, bags, itemAll = bool, items = { [id] = true } }
    self.pending = false
    self.notifications = 0         -- flush passes so far (for tests and /framecraft status)
    self.flush = function() self:_flush() end
    return self
end

function Data:_error(where, err)
    local handler = self.onError
    if handler then pcall(handler, where, err) end
end

function Data:get(topic, arg)
    local reader = readers[topic]
    if not reader then return nil end
    local ok, value = pcall(reader, arg)
    if not ok then
        self:_error("data " .. tostring(topic), value)
        return nil
    end
    return value
end

function Data:_frame()
    local frame = self.frame
    if not frame then
        frame = CreateFrame("Frame")
        frame:SetScript("OnEvent", function(_, event, arg1)
            self:_onEvent(event, arg1)
        end)
        self.frame = frame
    end
    return frame
end

function Data:_retain(topic)
    self:_retainEvents(TOPIC_EVENTS[topic])
end

-- False only when the client says it has no such event: a query then refreshes on its other
-- events and its timer instead of reporting an error. Clients without the check register all.
local function eventKnown(event)
    local utils = C_EventUtils
    if not utils or type(utils.IsEventValid) ~= "function" then return true end
    local ok, valid = pcall(utils.IsEventValid, event)
    if not ok then return true end
    return Addon.plain(valid) ~= false
end

function Data:_retainEvents(events)
    local frame = self:_frame()
    for i = 1, #events do
        local event = events[i]
        local refs = self.eventRefs[event] or 0
        if refs == 0 and eventKnown(event) then
            -- Registering an event name the client does not know raises an error.
            local ok, err = pcall(frame.RegisterEvent, frame, event)
            if not ok then self:_error("RegisterEvent " .. event, err) end
        end
        self.eventRefs[event] = refs + 1
    end
end

function Data:_drop(topic)
    self:_dropEvents(TOPIC_EVENTS[topic])
end

function Data:_dropEvents(events)
    local frame = self.frame
    for i = 1, #events do
        local event = events[i]
        local refs = (self.eventRefs[event] or 1) - 1
        if refs <= 0 then
            self.eventRefs[event] = nil
            if frame then pcall(frame.UnregisterEvent, frame, event) end
        else
            self.eventRefs[event] = refs
        end
    end
end

function Data:subscribe(topic, arg, fn)
    if type(fn) ~= "function" then error("subscribe: fn must be a function", 2) end
    self.nextToken = self.nextToken + 1
    local token = self.nextToken
    local known = TOPIC_EVENTS[topic] ~= nil
    local key = arg
    if topic == "item" then key = validItemId(arg) end
    -- An unknown topic or item still gets a token so unsubscribe stays symmetrical; it never fires.
    self.subs[token] = { topic = topic, arg = key, fn = fn, known = known }
    if known then self:_retain(topic) end
    return token
end

function Data:unsubscribe(token)
    local sub = token ~= nil and self.subs[token] or nil
    if not sub then return end
    self.subs[token] = nil
    if sub.ticker then pcall(sub.ticker.Cancel, sub.ticker) end
    if sub.events then
        self:_dropEvents(sub.events)
    elseif sub.known then
        self:_drop(sub.topic)
    end
end

-- queries -----------------------------------------------------------------------------------

Data.MIN_REFRESH_SECONDS = 1

function Data:query(tool, args)
    local entry = Addon.Queries and Addon.Queries[tool]
    if type(entry) ~= "table" or type(entry.fetch) ~= "function" then return nil end
    local ok, value = pcall(entry.fetch, args)
    if not ok then
        self:_error("query " .. tostring(tool), value)
        return nil
    end
    if type(value) ~= "table" then return nil end
    return value
end

-- Runs fn after any of the query's events (debounced like topics) and, with refreshSeconds or
-- the query's own interval, on a timer of at least MIN_REFRESH_SECONDS.
function Data:watch(tool, args, fn, refreshSeconds)
    if type(fn) ~= "function" then error("watch: fn must be a function", 2) end
    self.nextToken = self.nextToken + 1
    local token = self.nextToken
    local entry = Addon.Queries and Addon.Queries[tool]
    local events = type(entry) == "table" and type(entry.events) == "table" and entry.events or {}
    local sub = { topic = "query", fn = fn, events = events, eventSet = {} }
    for i = 1, #events do sub.eventSet[events[i]] = true end
    self.subs[token] = sub
    self:_retainEvents(events)
    local seconds = plainNumber(refreshSeconds) or (type(entry) == "table" and plainNumber(entry.interval)) or nil
    local timer = C_Timer
    if seconds and timer and timer.NewTicker then
        if seconds < Data.MIN_REFRESH_SECONDS then seconds = Data.MIN_REFRESH_SECONDS end
        local data = self
        sub.ticker = timer.NewTicker(seconds, function()
            if data.subs[token] ~= sub then return end
            local ok, err = pcall(fn)
            if not ok then data:_error("query watcher " .. tostring(tool), err) end
        end)
    end
    return token
end

function Data:_onEvent(event, arg1)
    local dirty = self.dirty
    if not dirty then
        dirty = { items = {}, events = {} }
        self.dirty = dirty
    end
    dirty.events[event] = true
    if event == "PLAYER_MONEY" then
        dirty.money = true
    elseif event == "BAG_UPDATE_DELAYED" then
        dirty.bags = true
        dirty.itemAll = true
    elseif event == "GET_ITEM_INFO_RECEIVED" then
        local id = validItemId(arg1)
        if id then dirty.items[id] = true else dirty.itemAll = true end
    else
        dirty.money, dirty.bags, dirty.itemAll = true, true, true
    end
    self:_arm()
end

-- Mark everything changed. Notifies through the same debounce.
function Data:refresh()
    self.dirty = { items = {}, events = {}, all = true, money = true, bags = true, itemAll = true }
    self:_arm()
end

function Data:_arm()
    if self.pending then return end
    self.pending = true
    local timer = C_Timer
    if timer and timer.After then
        timer.After(self.delay, self.flush)
        return
    end
    local frame, waited = self:_frame(), 0
    frame:SetScript("OnUpdate", function(f, elapsed)
        waited = waited + (plainNumber(elapsed) or self.delay)
        if waited >= self.delay then
            f:SetScript("OnUpdate", nil)
            self:_flush()
        end
    end)
end

function Data:_flush()
    if not self.pending then return end
    self.pending = false
    local dirty = self.dirty
    self.dirty = nil
    if not dirty then return end
    self.notifications = self.notifications + 1
    local tokens = {}
    for token in pairs(self.subs) do tokens[#tokens + 1] = token end
    table.sort(tokens)
    for i = 1, #tokens do
        local sub = self.subs[tokens[i]]           -- a callback may have unsubscribed it
        if sub and (sub.known or sub.events) then
            local hit
            if sub.events then
                hit = dirty.all
                if not hit then
                    for event in pairs(dirty.events) do
                        if sub.eventSet[event] then hit = true break end
                    end
                end
            elseif sub.topic == "item" then
                hit = sub.arg ~= nil and (dirty.itemAll or dirty.items[sub.arg])
            else
                hit = dirty[sub.topic]
            end
            if hit then
                local ok, err = pcall(sub.fn)
                if not ok then self:_error("data subscriber " .. tostring(sub.topic), err) end
            end
        end
    end
end

-- Stop listening and forget every subscription.
function Data:destroy()
    for _, sub in pairs(self.subs) do
        if sub.ticker then pcall(sub.ticker.Cancel, sub.ticker) end
    end
    self.subs = {}
    self.dirty = nil
    self.pending = false
    local frame = self.frame
    if frame then
        for event in pairs(self.eventRefs) do
            pcall(frame.UnregisterEvent, frame, event)
        end
        frame:SetScript("OnUpdate", nil)
    end
    self.eventRefs = {}
end

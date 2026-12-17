---[[
--- Global state management for MCPHub
--- Handles setup, server, and UI state
---]]
local constants = require("mcphub.utils.constants")
local log = require("mcphub.utils.log")

---@class MCPHub.State
local State = {
    ---@type "not_started" | "in_progress" | "completed" | "failed" MCPHub setup state
    setup_state = "not_started",
    ---@type MCPHub.Config
    config = {},

    ---@type MCPHub.Hub?
    hub_instance = nil,
    ---@type MCPHub.UI?
    ui_instance = nil,

    -- Current hub context
    current_hub = {
        port = nil,
        workspace_root = nil,
        config_files = {}, -- Array of config files being used
        is_workspace_mode = false,
    },

    -- Config files cache
    config_files_cache = {}, -- Map of file_path -> {mcpServers, nativeMCPServers}

    -- Marketplace state
    marketplace_state = {
        ---@type "empty" | "loading" | "loaded" | "error"
        status = "empty",
        catalog = {
            ---@type MarketplaceItem[]
            items = {},
            ---@type number
            last_updated = nil,
        },
        filters = {
            search = "",
            category = "",
            sort = "stars", -- newest/stars/name
        },
        ---@type MarketplaceItem
        selected_server = nil,
        ---@type table<string, {data: table,timestamp: number}>
        server_details = {}, -- Map of mcpId -> details
    },

    -- Server state
    server_state = {
        ---@type MCPHub.Constants.HubState
        state = constants.HubState.STARTING,
        ---@type number?
        pid = nil, -- Server process ID when running
        ---@type number?
        started_at = nil, -- When server was started
        ---@type MCPServer[]
        servers = {}, -- Regular MCP servers
        ---@type NativeServer[]
        native_servers = {}, -- Native MCP servers

        ---@type MCPHub.Workspaces
        workspaces = {},
    },

    -- Error management
    errors = {
        ---@type MCPError[]
        items = {}, -- Array of error objects with type property
    },

    -- Server output
    server_output = {
        ---@type LogEntry[]
        entries = {}, -- Chronological server output entries
    },
    _log_seq = 0,

    -- State management
    last_update = 0,
    subscribers = {
        ui = {}, -- UI-related subscribers
        server = {}, -- Server state subscribers
        all = {}, -- All state changes subscribers
        errors = {},
    },

    -- subscribers
    ---@type table<string, function[]>
    event_subscribers = {},
}

---@return boolean
function State:is_connected()
    return self.server_state.state == constants.HubState.READY
        or self.server_state.state == constants.HubState.RESTARTED
end

function State:reset()
    State.server_state = {
        status = "disconnected",
        pid = nil,
        started_at = nil,
        servers = {},
        native_servers = State.server_state.native_servers or {},
    }
    State.errors = {
        items = {},
    }
    State.server_output = {
        entries = {},
    }
    State.marketplace_state = {
        status = "loading",
        catalog = {
            items = {},
            last_updated = nil,
        },
        filters = {
            search = "",
            category = "",
            sort = "stars",
        },
        selected_server = nil,
        server_details = {},
    }
    State.last_update = 0
end

---@param partial_state table
---@param update_type? string
function State:update(partial_state, update_type)
    update_type = update_type or "all"
    local changes = {}

    -- Track changes
    for k, v in pairs(partial_state) do
        if type(v) == "table" then
            if not vim.deep_equal(self[k], v) then
                changes[k] = true
                self[k] = vim.tbl_deep_extend("force", self[k] or {}, v)
            end
        else
            if self[k] ~= v then
                changes[k] = true
                self[k] = v
            end
        end
    end

    -- Notify if changed
    if next(changes) then
        self.last_update = vim.loop.now()
        self:notify_subscribers(changes, update_type)
    end
end

--- Add an error to state and optionally log it
---@param err MCPError The error to add
---@param log_level? string Optional explicit log level (debug/info/warn/error)
function State:add_error(err, log_level)
    -- Add error to list
    table.insert(self.errors.items, err)

    -- Sort errors with newest first
    table.sort(self.errors.items, function(a, b)
        return (a.timestamp or 0) > (b.timestamp or 0)
    end)

    -- Keep reasonable history (max 100 errors)
    if #self.errors.items > 100 then
        table.remove(self.errors.items)
    end

    -- Notify subscribers
    self:notify_subscribers({
        errors = true,
    }, "errors")

    -- Log with explicit level or infer from error type
    if log_level then
        log[log_level:lower()](tostring(err))
    else
        -- Default logging behavior based on error type
        local level = err.type == "SETUP" and "error" or err.type == "SERVER" and "warn" or "info"
        log[level](tostring(err))
    end
end

--- Clear errors of a specific type or all errors
---@param type? string Optional error type to clear (setup/server/runtime)
function State:clear_errors(type)
    if type then
        -- Filter out errors of specified type
        local filtered = {}
        for _, err in ipairs(self.errors.items) do
            if err.type:lower() ~= type:lower() then
                table.insert(filtered, err)
            end
        end
        self.errors.items = filtered
    else
        -- Clear all errors
        self.errors.items = {}
    end
    self:notify_subscribers({
        errors = true,
    }, "errors")
end

function State:clear_logs()
    self.server_output.entries = {}
    self.errors.items = {}
    self:notify_subscribers({
        logs = true,
    }, "logs")
end

--- Get all errors of a specific type
---@param type? string Optional error type (setup/server/runtime)
---@return MCPError[]
function State:get_errors(type)
    if type then
        -- Filter by type
        local filtered = {}
        for _, err in ipairs(self.errors.items) do
            if err.type:lower() == type:lower() then
                table.insert(filtered, err)
            end
        end
        return vim.deepcopy(filtered)
    end
    return vim.deepcopy(self.errors.items)
end
--- Check if a server is installed by comparing id
--- @param id string Server ID to check
--- @return boolean true if server is installed
function State:is_server_installed(id)
    local servers = self.server_state.servers or {}
    for _, server in ipairs(servers) do
        if server.name == id then
            return true
        end
    end
    return false
end

---@param event string
---@param data any
function State:emit(event, data)
    local event_subscribers = self.event_subscribers[event]
    if event_subscribers then
        for _, cb in ipairs(event_subscribers) do
            cb(data)
        end
    end
end

---@param event string
---@param callback function
function State:add_event_listener(event, callback)
    self.event_subscribers[event] = self.event_subscribers[event] or {}
    table.insert(self.event_subscribers[event], callback)
end

---@param event string
---@param callback function
function State:remove_event_listener(event, callback)
    if self.event_subscribers[event] then
        for i, cb in ipairs(self.event_subscribers[event]) do
            if cb == callback then
                table.remove(self.event_subscribers[event], i)
                break
            end
        end
    end
end

---@param event string
function State:remove_all_event_listeners(event)
    self.event_subscribers[event] = {}
end

local MAX_SERVER_OUTPUT = 500

---@param entry LogEntry
---@return LogEntry|nil
function State:_build_server_output_entry(entry)
    if not entry or not entry.type or not entry.message then
        return nil
    end

    local ts = entry.timestamp
    if type(ts) == "number" then
        if ts > 1e11 then
            ts = math.floor(ts / 1000)
        end
    else
        ts = os.time()
    end

    self._log_seq = (self._log_seq or 0) + 1
    return {
        id = "hub:" .. tostring(self._log_seq),
        type = entry.type, -- info/warn/error/debug
        message = entry.message, -- The actual message
        code = entry.code, -- Optional structured code
        timestamp = ts, -- Unix timestamp in seconds
        data = entry.data, -- Optional extra data
    }
end

---@param entry LogEntry
function State:add_server_output(entry)
    local item = self:_build_server_output_entry(entry)
    if not item then
        return
    end

    table.insert(self.server_output.entries, item)

    -- Keep reasonable history
    if #self.server_output.entries > MAX_SERVER_OUTPUT then
        table.remove(self.server_output.entries, 1)
    end

    self:notify_subscribers({
        logs = true,
    }, "logs")
end

---@param entries LogEntry[]
function State:add_server_output_batch(entries)
    if type(entries) ~= "table" or #entries == 0 then
        return
    end

    local seen = {}
    for _, existing in ipairs(self.server_output.entries) do
        local key =
            string.format("%s|%s|%s", tostring(existing.timestamp), tostring(existing.type), tostring(existing.message))
        seen[key] = true
    end

    local added = 0
    for _, entry in ipairs(entries) do
        local item = self:_build_server_output_entry(entry)
        if item then
            local key = string.format("%s|%s|%s", tostring(item.timestamp), tostring(item.type), tostring(item.message))
            if not seen[key] then
                seen[key] = true
                table.insert(self.server_output.entries, item)
                added = added + 1
            end
        end
    end

    while #self.server_output.entries > MAX_SERVER_OUTPUT do
        table.remove(self.server_output.entries, 1)
    end

    if added > 0 then
        self:notify_subscribers({
            logs = true,
        }, "logs")
    end
end

---@param status string
---@param ... any
function State:update_hub_state(status, ...)
    self:update({
        server_state = {
            state = status,
            unpack(... or {}),
        },
    }, "server")
    local utils = require("mcphub.utils")
    utils.fire("MCPHubStateChange", {
        state = status,
        active_servers = 0,
    })
end

---@param callback function
---@param types string[]
function State:subscribe(callback, types)
    types = types or { "all" }
    for _, type in ipairs(types) do
        self.subscribers[type] = self.subscribers[type] or {}
        table.insert(self.subscribers[type], callback)
    end
end

---@param changes table
---@param update_type string
function State:notify_subscribers(changes, update_type)
    -- Notify type-specific subscribers
    if update_type ~= "all" and self.subscribers[update_type] then
        for _, callback in ipairs(self.subscribers[update_type]) do
            callback(self, changes)
        end
    end
    -- Always notify 'all' subscribers
    for _, callback in ipairs(self.subscribers.all) do
        callback(self, changes)
    end
end

log.set_on_entry(function()
    State:notify_subscribers({
        plugin_logs = true,
    }, "logs")
end)

return State

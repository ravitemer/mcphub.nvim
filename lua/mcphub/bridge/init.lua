local State = require("mcphub.state")
local constants = require("mcphub.utils.constants")
local log = require("mcphub.utils.log")
local protocol = require("mcphub.bridge.protocol")

local uv = vim.uv or vim.loop

local M = {}

M.ACP_REDUNDANT_TOOLS = protocol.ACP_REDUNDANT_TOOLS

local server_handle = nil
local pipe_path = nil
local socket_dir = nil
local clients = {}
local next_client_id = 0
local total_client_connections = 0
local state_listeners = {}
local active_opts = {}
local max_line_bytes = 16 * 1024 * 1024 -- 16 MiB defensive line cap

local function is_windows()
    return vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1
end

local function random_hex(bytes)
    local raw = uv.random and uv.random(bytes) or nil
    if type(raw) == "string" and #raw == bytes then
        return (raw:gsub(".", function(c)
            return string.format("%02x", string.byte(c))
        end))
    end
    return string.format("%08x%08x", uv.hrtime() % 0x100000000, math.random(0, 0x7fffffff))
end

--- Build a short, user-private IPC pipe path (stays well under macOS's 104-byte sun_path limit).
---@return string|nil path
---@return string|nil dir
---@return string|nil err
local function allocate_pipe_path()
    local pid = vim.fn.getpid()
    local nonce = random_hex(6)
    if is_windows() then
        return string.format([[\\.\pipe\mcphub-bridge-%d-%s]], pid, nonce), nil, nil
    end

    local uid = uv.getuid and uv.getuid() or "user"
    local base_tmp = "/tmp"
    local dir = string.format("%s/mcphub-%s", base_tmp, tostring(uid))
    local stat = uv.fs_lstat(dir)
    if stat then
        if stat.type ~= "directory" then
            return nil, nil, "Bridge socket directory is not a regular directory: " .. dir
        end
        if uv.getuid and stat.uid and stat.uid ~= uv.getuid() then
            return nil, nil, "Bridge socket directory is not owned by the current user: " .. dir
        end
        pcall(uv.fs_chmod, dir, 448) -- 0700
    else
        local ok, mk_err = uv.fs_mkdir(dir, 448) -- 0700
        if not ok then
            -- Fallback to Neovim temp dir if /tmp is unavailable
            local fallback = vim.fs.dirname(vim.fn.tempname())
            dir = vim.fs.joinpath(fallback, "mcphub")
            pcall(vim.fn.mkdir, dir, "p", 448)
            stat = uv.fs_lstat(dir)
            if not stat or stat.type ~= "directory" then
                return nil, nil, "Failed to create bridge socket directory: " .. tostring(mk_err)
            end
        end
    end

    local path = string.format("%s/b-%d-%s.sock", dir, pid, nonce)
    return path, dir, nil
end

local function relay_script_path()
    local dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
    return vim.fs.joinpath(dir, "stdio_relay.lua")
end

local function close_client(client_id)
    local client = clients[client_id]
    if not client then
        return
    end
    clients[client_id] = nil
    local handle = client.handle
    if handle and not handle:is_closing() then
        pcall(handle.read_stop, handle)
        pcall(handle.close, handle)
    end
end

local function maybe_close_after_eof(client)
    if
        client
        and client.eof_received
        and client.session
        and client.session:pending_count() <= 0
        and client.pending_writes <= 0
    then
        close_client(client.id)
    end
end

local function write_message(client, msg)
    if not client or not client.handle or client.handle:is_closing() then
        return
    end
    local ok, encoded = pcall(vim.json.encode, msg)
    if not ok or type(encoded) ~= "string" then
        log.error("Bridge failed to encode JSON-RPC message: " .. tostring(encoded))
        return
    end
    client.pending_writes = client.pending_writes + 1
    client.handle:write(encoded .. "\n", function(err)
        vim.schedule(function()
            client.pending_writes = math.max(0, client.pending_writes - 1)
            if err then
                close_client(client.id)
                return
            end
            maybe_close_after_eof(client)
        end)
    end)
end

local function broadcast(method)
    for _, client in pairs(clients) do
        if client.session then
            client.session:notify(method)
        end
    end
end

local function subscribe_events()
    if #state_listeners > 0 then
        return
    end

    local function add(event, fn)
        State:add_event_listener(event, fn)
        table.insert(state_listeners, { event = event, fn = fn })
    end

    add("servers_updated", function()
        broadcast("notifications/tools/list_changed")
        broadcast("notifications/resources/list_changed")
        broadcast("notifications/prompts/list_changed")
    end)
    add(constants.SubscriptionTypes.TOOL_LIST_CHANGED, function()
        broadcast("notifications/tools/list_changed")
    end)
    add(constants.SubscriptionTypes.RESOURCE_LIST_CHANGED, function()
        broadcast("notifications/resources/list_changed")
    end)
    add(constants.SubscriptionTypes.PROMPT_LIST_CHANGED, function()
        broadcast("notifications/prompts/list_changed")
    end)
end

local function unsubscribe_events()
    for _, item in ipairs(state_listeners) do
        State:remove_event_listener(item.event, item.fn)
    end
    state_listeners = {}
end

local function accept_connection()
    if not server_handle or server_handle:is_closing() then
        return
    end
    local handle = uv.new_pipe(false)
    if not handle then
        return
    end
    local ok, accept_err = pcall(server_handle.accept, server_handle, handle)
    if not ok then
        log.warn("Bridge failed to accept client: " .. tostring(accept_err))
        pcall(handle.close, handle)
        return
    end

    next_client_id = next_client_id + 1
    total_client_connections = total_client_connections + 1
    local client_id = next_client_id
    local client = {
        id = client_id,
        handle = handle,
        buffer = "",
        pending_writes = 0,
        eof_received = false,
    }
    client.session = protocol.new_session(active_opts, function(msg)
        write_message(client, msg)
    end)
    clients[client_id] = client

    handle:read_start(function(err, chunk)
        if err then
            vim.schedule(function()
                close_client(client_id)
            end)
            return
        end
        if not chunk then
            vim.schedule(function()
                if not clients[client_id] then
                    return
                end
                -- Flush any trailing line without newline before closing
                if client.buffer ~= "" then
                    local trailing = client.buffer:gsub("\r$", "")
                    client.buffer = ""
                    if vim.trim(trailing) ~= "" then
                        client.session:handle_line(trailing)
                    end
                end
                client.eof_received = true
                maybe_close_after_eof(client)
            end)
            return
        end

        client.buffer = client.buffer .. chunk
        if #client.buffer > max_line_bytes then
            log.warn("Bridge client exceeded maximum line length; disconnecting")
            vim.schedule(function()
                close_client(client_id)
            end)
            return
        end

        local lines = {}
        while true do
            local nl = client.buffer:find("\n", 1, true)
            if not nl then
                break
            end
            local line = client.buffer:sub(1, nl - 1):gsub("\r$", "")
            client.buffer = client.buffer:sub(nl + 1)
            table.insert(lines, line)
        end

        if #lines > 0 then
            vim.schedule(function()
                if not clients[client_id] then
                    return
                end
                for _, line in ipairs(lines) do
                    if vim.trim(line) ~= "" then
                        client.session:handle_line(line)
                    end
                end
                maybe_close_after_eof(client)
            end)
        end
    end)
end

--- Start the per-Neovim private IPC MCP bridge listener (idempotent).
---@param opts? table Optional bridge config overrides (`servers`, `exclude_servers`, `include_tools`, `exclude_tools`, `approval`, `startup_wait_ms`)
---@return string|nil pipe_path
---@return string|nil error
function M.start(opts)
    if type(opts) == "table" and next(opts) ~= nil then
        active_opts = vim.tbl_deep_extend("force", active_opts, opts)
    end
    if server_handle and not server_handle:is_closing() and pipe_path then
        return pipe_path, nil
    end

    local path, dir, path_err = allocate_pipe_path()
    if not path then
        return nil, path_err
    end

    -- Clear any stale socket file on Unix
    if not is_windows() then
        pcall(uv.fs_unlink, path)
    end

    local srv = uv.new_pipe(false)
    if not srv then
        return nil, "Failed to allocate libuv IPC pipe"
    end

    local bind_ok, bind_err = pcall(srv.bind, srv, path)
    if not bind_ok then
        pcall(srv.close, srv)
        return nil, "Failed to bind bridge IPC pipe: " .. tostring(bind_err)
    end

    -- Restrict Unix socket strictly to the current user (0600)
    if not is_windows() then
        pcall(uv.fs_chmod, path, 384)
    end

    local listen_ok, listen_err = pcall(srv.listen, srv, 16, function(err)
        if err then
            log.warn("Bridge listen error: " .. tostring(err))
            return
        end
        accept_connection()
    end)
    if not listen_ok then
        pcall(srv.close, srv)
        if not is_windows() then
            pcall(uv.fs_unlink, path)
        end
        return nil, "Failed to listen on bridge IPC pipe: " .. tostring(listen_err)
    end

    server_handle = srv
    pipe_path = path
    socket_dir = dir
    subscribe_events()
    log.info("Neovim MCP bridge listening on " .. path)
    return path, nil
end

--- Stop the IPC MCP bridge, disconnect all clients, and remove the socket file.
function M.stop()
    unsubscribe_events()
    for client_id in pairs(clients) do
        close_client(client_id)
    end
    clients = {}

    if server_handle and not server_handle:is_closing() then
        pcall(server_handle.close, server_handle)
    end
    server_handle = nil

    if pipe_path and not is_windows() then
        pcall(uv.fs_unlink, pipe_path)
    end
    pipe_path = nil
    socket_dir = nil
    active_opts = {}
    total_client_connections = 0
end

---@return boolean
function M.is_running()
    return server_handle ~= nil and not server_handle:is_closing() and pipe_path ~= nil
end

---@return string|nil
function M.get_pipe_path()
    return pipe_path
end

---@return integer
function M.client_count()
    return vim.tbl_count(clients)
end

---@return integer
function M.total_connections()
    return total_client_connections
end

---@return table
function M.status()
    return {
        running = M.is_running(),
        pipe_path = pipe_path,
        clients = M.client_count(),
        total_connections = total_client_connections,
        socket_dir = socket_dir,
    }
end

--- Return a standard MCP stdio server entry (`{ command, args }`) pointing at this Neovim's live bridge.
--- Starts the bridge automatically on demand.
---@param opts? table
---@return { command: string, args: string[] }|nil entry
---@return string|nil error
function M.client_entry(opts)
    local path, err = M.start(opts)
    if not path then
        return nil, err
    end
    local nvim_bin = (vim.v.progpath and vim.v.progpath ~= "") and vim.v.progpath or "nvim"
    return {
        command = nvim_bin,
        args = {
            "--headless",
            "-n",
            "--noplugin",
            "-i",
            "NONE",
            "-u",
            "NONE",
            "-l",
            relay_script_path(),
            path,
        },
    },
        nil
end

--- Return an ACP `mcpServers` stdio entry (`{ name, command, args, env = {} }`)
--- compatible with CodeCompanion v20 ACP adapters (`codex`, `claude_code`, `gemini_cli`, `opencode`, etc.).
--- Starts the bridge automatically on demand.
---@param opts? table Optional overrides (`name`, `servers`, `exclude_servers`, `include_tools`, `exclude_tools`, `approval`, `startup_wait_ms`)
---@return { name: string, command: string, args: string[], env: table[] }|nil entry
---@return string|nil error
function M.acp_server(opts)
    opts = opts or {}
    local entry, err = M.client_entry(opts)
    if not entry then
        return nil, err
    end
    return {
        name = opts.name or "mcphub",
        command = entry.command,
        args = entry.args,
        env = {}, -- ACP spec requires an array of { name, value } pairs
    },
        nil
end

return M

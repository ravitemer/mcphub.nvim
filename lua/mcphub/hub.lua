local Error = require("mcphub.utils.errors")
local Job = require("mcphub.utils.job")
local State = require("mcphub.state")
local config = require("mcphub.config")
local config_manager = require("mcphub.utils.config_manager")
local constants = require("mcphub.utils.constants")
local http = require("mcphub.utils.http")
local version = require("mcphub.utils.version")
local workspace_utils = require("mcphub.utils.workspace")

local handlers = require("mcphub.utils.handlers")
local log = require("mcphub.utils.log")
local native = require("mcphub.native")
local prompt_utils = require("mcphub.utils.prompt")
local utils = require("mcphub.utils")

local function auth_file(port)
    local xdg = vim.env.XDG_STATE_HOME
    local base = (xdg and xdg ~= "") and xdg or vim.fs.joinpath(vim.fn.expand("~"), ".local", "state")
    return vim.fs.joinpath(base, "mcp-hub", "auth", tostring(port) .. ".header")
end

local function url_encode(str)
    return (
        tostring(str):gsub("([^%w%-_%.~])", function(c)
            return string.format("%%%02X", string.byte(c))
        end)
    )
end

local function access_args(hub)
    if hub.server_url then
        local valid, reason = require("mcphub.utils.remote").validate(hub.setup_opts)
        if not valid then
            return nil, reason
        end
    end
    local args = { "--no-location", "--globoff" }
    if not hub.server_url then
        vim.list_extend(args, { "--noproxy", "*", "--header", "@" .. auth_file(hub.port) })
    else
        vim.list_extend(
            args,
            { "--proto", "=https", "--no-insecure", "--header", "@" .. hub.setup_opts.remote_auth_file }
        )
    end
    return args
end

-- Default timeouts
local CONNECT_TIMEOUT = 1000 -- 1s for curl to connect to localhost
local TOOL_TIMEOUT = 60000 -- 60s for tool calls
local RESOURCE_TIMEOUT = 60000 -- 60s for resource access
local PROMPT_TIMEOUT = 60000 -- 60s for tool calls
local MCP_REQUEST_TIMEOUT = 60000 -- 60s for MCP requests

--- @class MCPHub.Hub
--- @field port number The port number for the MCP Hub server
--- @field server_url string In case of hosting mcp-hub somewhere, the url with `https://mydomain.com:5858`
--- @field config string Path to the MCP servers configuration file
--- @field auto_toggle_mcp_servers boolean whether to enable LLM to start and stop MCP Servers
--- @field shutdown_delay number Delay in seconds before shutting down the server
--- @field cmd string The cmd to invoke the MCP Hub server
--- @field cmdArgs table The args to pass to the cmd to spawn the server
--- @field ready boolean Whether the connection to server is ready
--- @field server_job Job|nil The server process job if we started it
--- @field is_owner boolean Whether this instance started the server
--- @field is_shutting_down boolean Whether we're in the process of shutting down
--- @field mcp_request_timeout number --Max time allowed for a MCP tool or resource to execute in milliseconds, set longer for long running tasks
--- @field on_ready fun(hub)
--- @field on_error fun(error:string)
--- @field setup_opts table Original options used to create this hub instance
local MCPHub = {}
MCPHub.__index = MCPHub

--- Create a new MCPHub instance
--- @param opts table Configuration options
--- @return MCPHub.Hub
function MCPHub:new(opts)
    local instance = setmetatable({
        port = opts.port,
        server_url = opts.server_url,
        config = opts.config,
        auto_toggle_mcp_servers = opts.auto_toggle_mcp_servers,
        shutdown_delay = opts.shutdown_delay,
        cmd = opts.cmd,
        cmdArgs = opts.cmdArgs,
        ready = false,
        server_job = nil,
        is_owner = false,
        is_shutting_down = false,
        is_starting = false,
        _executing_count = 0,
        mcp_request_timeout = opts.mcp_request_timeout or MCP_REQUEST_TIMEOUT,
        on_ready = opts.on_ready or function() end,
        on_error = opts.on_error or function() end,
        setup_opts = opts,
    }, MCPHub)

    -- Setup global state tracking
    instance:_setup_global_state_tracking()

    return instance
end

--- Resolve asynchronously so the review popup can use ordinary editor keys.
--- @param done fun(context?: MCPHub.JobContext)
function MCPHub:resolve_context(done)
    if self.server_url then
        return done({ port = self.port, config_files = {}, is_workspace_mode = false, remote = true })
    end
    local workspace = State.config.workspace
    local cwd = vim.fn.getcwd()
    local info = workspace.enabled and workspace_utils.find_workspace_config(workspace.look_for, cwd)
    if not info then
        return done(self:_resolve_global_context())
    end

    local request = {}
    self.workspace_review = request
    require("mcphub.utils.workspace_trust").review(info.config_file, function(digest)
        if self.workspace_review ~= request then
            return
        end
        self.workspace_review = nil
        if vim.fn.getcwd() ~= cwd then
            return self:resolve_context(done)
        end
        if not digest or not State.config.workspace.enabled then
            return done(self:_resolve_global_context())
        end
        done(self:_resolve_workspace_context(info, digest))
    end)
end

function MCPHub:_resolve_workspace_context(workspace_info, digest)
    local cwd = vim.fn.getcwd()
    log.debug("Found workspace config" .. vim.inspect(workspace_info))

    local port

    -- Prepare config files (order matters: global first, then project)
    local global_config = self.config -- Original global config path
    local project_config = workspace_info.config_file
    local config_files = { global_config, project_config }

    -- Check for existing hub using root and config_file because using hashed port might not be reliable when we found next available port if a port is occupied
    local existing_hub = workspace_utils.find_matching_workspace_hub(workspace_info.root_dir, config_files)
    if existing_hub then
        port = existing_hub.port
        log.debug("Found existing workspace hub" .. vim.inspect({
            workspace_root = workspace_info.root_dir,
            port = port,
            pid = existing_hub.pid,
        }))
    else
        if State.config.workspace.get_port and type(State.config.workspace.get_port) == "function" then
            -- Use custom port function if provided
            port = State.config.workspace.get_port()
            if not port or type(port) ~= "number" then
                vim.notify("Invalid port returned by workspace.get_port function", vim.log.levels.ERROR)
                return nil
            end
            log.debug("Using custom port from workspace.get_port: " .. port)
        else
            -- Generate new port
            port = workspace_utils.find_available_port(
                workspace_info.root_dir,
                State.config.workspace.port_range,
                100 -- max attempts
            )
        end

        if not port then
            vim.notify("No available ports for workspace hub", vim.log.levels.ERROR)
            return nil
        end

        log.debug("Generated new port for workspace" .. vim.inspect({
            workspace_root = workspace_info.root_dir,
            port = port,
        }))
    end

    return {
        port = port,
        cwd = workspace_info.root_dir or cwd,
        config_files = config_files,
        is_workspace_mode = true,
        workspace_digest = digest,
        workspace_root = workspace_info.root_dir or cwd,
        existing_hub = existing_hub, -- Include hub info from cache
    }
end

--- Resolve global context (runs hub in a fixed user-owned directory)
--- @return MCPHub.JobContext Global context
function MCPHub:_resolve_global_context()
    local editor_cwd = vim.fn.getcwd()
    local port = self.setup_opts.port
    -- For global mode, port will always be the one provided in setup_opts, so we can get the existing hub using that
    local existing_hub = workspace_utils.get_workspace_hub_info(port)
    return {
        port = port,
        cwd = editor_cwd,
        hub_cwd = require("mcphub.utils.workspace_trust").global_hub_cwd(),
        config_files = { self.config },
        is_workspace_mode = false,
        workspace_root = editor_cwd,
        existing_hub = existing_hub,
    }
end

--- Resolve global environment variables
--- @param context MCPHub.JobContext Hub context (workspace info, port, etc.)
--- @return table Resolved global environment variables
function MCPHub:_resolve_global_env(context)
    local global_env_config = config.global_env
    local resolved_global_env = {}

    -- Handle function type
    if type(global_env_config) == "function" then
        local success, result = pcall(global_env_config, context)
        if not success then
            vim.notify("global_env function failed: " .. result, vim.log.levels.WARN)
            return {}
        end
        if type(result) ~= "table" then
            vim.notify("global_env function must return a table", vim.log.levels.WARN)
            return {}
        end
        global_env_config = result
    elseif type(global_env_config) ~= "table" then
        if global_env_config ~= nil then
            vim.notify("global_env must be table or function", vim.log.levels.WARN)
        end
        return {}
    end

    -- Process mixed array/hash format
    for key, value in pairs(global_env_config) do
        if type(key) == "number" then
            -- Array-style entry: just the env var name
            if type(value) == "string" then
                local env_value = os.getenv(value)
                if env_value then
                    resolved_global_env[value] = env_value
                end
            end
        else
            -- Hash-style entry: key = value
            if type(value) == "string" then
                resolved_global_env[key] = value
            end
        end
    end

    return resolved_global_env
end

--- Start server with resolved context
--- @param context MCPHub.JobContext Context information from resolve_context
function MCPHub:_start_server_with_context(context)
    self.is_owner = true
    if self.server_job then
        self.server_job = nil
    end

    -- Resolve global environment variables
    local resolved_global_env = self:_resolve_global_env(context)

    -- Build command args with config files
    local args = utils.clean_args({
        self.cmdArgs,
        "--port",
        tostring(context.port),
    })

    -- Add all config files (global first, then project-specific)
    for _, config_file in ipairs(context.config_files) do
        table.insert(args, "--config")
        table.insert(args, config_file)
    end

    -- Add other flags
    vim.list_extend(args, {
        "--auto-shutdown",
        "--shutdown-delay",
        tostring(self.shutdown_delay or 0),
        "--watch",
    })

    -- Prepare job environment with global env
    local job_env = {}
    if next(resolved_global_env) then
        -- Serialize global env for mcp-hub
        local success, json_env = pcall(vim.fn.json_encode, resolved_global_env)
        if success then
            job_env.MCP_HUB_ENV = json_env
            log.debug("Passing global environment variables to mcp-hub: " .. vim.inspect({
                count = vim.tbl_count(resolved_global_env),
                keys = vim.tbl_keys(resolved_global_env),
            }))
        else
            vim.notify("Failed to serialize global_env: " .. json_env, vim.log.levels.WARN)
        end
    end
    local spawn_cwd = context.hub_cwd or context.cwd
    job_env = vim.tbl_extend("force", vim.fn.environ(), { CWD = context.cwd }, job_env or {})

    job_env.MCP_HUB_WORKSPACE_SHA256 = context.workspace_digest
    log.info(
        string.format(
            "Starting local hub on port %s (%s)",
            tostring(context.port),
            context.is_workspace_mode and "workspace" or "global"
        )
    )
    log.debug("Starting server with context" .. vim.inspect({
        port = context.port,
        cwd = context.cwd,
        hub_cwd = spawn_cwd,
        config_files = context.config_files,
        is_workspace_mode = context.is_workspace_mode,
    }))

    local exited = false
    local startup_stderr = {}
    local last_startup_error = nil
    local server_job
    ---@diagnostic disable-next-line: missing-fields
    server_job = Job:new({
        command = self.cmd,
        args = args,
        cwd = spawn_cwd, -- Run global hub in a fixed user-owned directory; workspace root only after approval
        env = job_env, -- Pass environment variables
        hide = true,
        enable_recording = false,
        on_stderr = vim.schedule_wrap(function(_, data)
            if data then
                if self.is_starting and #startup_stderr < 200 then
                    table.insert(startup_stderr, data)
                end
                log.debug("Server stderr:" .. data)
            end
        end),
        on_start = vim.schedule_wrap(function()
            local function wait_for_listener(remaining)
                if exited or server_job ~= self.server_job or not self.is_starting then
                    return
                end
                if remaining == 0 then
                    self:handle_hub_stopped("Local hub did not become available", 1, server_job)
                    return
                end
                if vim.fn.filereadable(auth_file(context.port)) == 1 then
                    self:check_server(function(running, _, compatible, reason)
                        if exited or server_job ~= self.server_job or not self.is_starting then
                            return
                        end
                        if running and not compatible then
                            self:handle_hub_stopped(reason, 1, server_job)
                        elseif running then
                            self:connect_sse()
                        else
                            vim.defer_fn(function()
                                wait_for_listener(remaining - 1)
                            end, 100)
                        end
                    end)
                else
                    vim.defer_fn(function()
                        wait_for_listener(remaining - 1)
                    end, 100)
                end
            end
            wait_for_listener(100)
        end),
        on_stdout = vim.schedule_wrap(function(_, data)
            if not self.is_starting or type(data) ~= "string" or data == "" then
                return
            end
            local ok, parsed = pcall(vim.json.decode, data)
            if ok and type(parsed) == "table" and parsed.type == "error" and type(parsed.message) == "string" then
                last_startup_error = log.redact(parsed.message)
            end
        end),
        on_exit = vim.schedule_wrap(function(j, code)
            local stderr = table.concat(startup_stderr, "\n")
            log.debug("Server process exited with code " .. tostring(code) .. " and stderr: " .. stderr)
            if j ~= self.server_job or not self.is_starting then
                return
            end
            exited = true
            if stderr:match("EADDRINUSE") then
                log.debug("Port taken, checking running listener...")
                self:check_server(function(running, _, compatible, reason)
                    if j ~= self.server_job or not self.is_starting then
                        return
                    end
                    if running and compatible then
                        self:connect_sse()
                    elseif running then
                        self:handle_hub_stopped(reason, 1, j)
                    else
                        self:handle_hub_stopped(
                            string.format(
                                "Port %s is already in use by another process. Stop that process or configure a different port.",
                                tostring(context.port)
                            ),
                            1,
                            j
                        )
                    end
                end)
            else
                local detail = last_startup_error and (": " .. last_startup_error) or ""
                self:handle_hub_stopped(
                    string.format(
                        "Local hub exited during startup (code %s)%s. Run :checkhealth mcphub and check the hub log.",
                        tostring(code),
                        detail
                    ),
                    1,
                    j
                )
            end
        end),
    })

    self.server_job = server_job
    server_job:start()
end

--- Start the MCP Hub server
function MCPHub:start(resolved_context)
    if self.is_starting then
        vim.notify("MCP Hub is starting", vim.log.levels.WARN)
        return
    end
    local valid, reason = require("mcphub.utils.remote").validate(self.setup_opts)
    if not valid then
        self:handle_hub_stopped(reason)
        return
    end
    log.debug("Starting hub")
    State:clear_logs()
    -- Update state
    State:update_hub_state(constants.HubState.STARTING)
    self.is_restarting = false
    self.is_starting = true

    if resolved_context then
        return self:_start_context(resolved_context)
    end
    self:resolve_context(function(context)
        self:_start_context(context)
    end)
end

function MCPHub:_start_context(context)
    if not context then
        self:handle_hub_stopped("Failed to resolve hub context")
        return
    end

    -- Update state with resolved context
    self.compatibility_error = nil
    self.server_job = nil
    self.is_owner = false
    State.current_hub = context
    self.port = context.port -- Update our port for this session

    -- Load config cache into state
    local cache_loaded, refresh_err = config_manager.refresh_config()
    if not cache_loaded then
        self:handle_hub_stopped("Failed to load MCP servers configuration:" .. (refresh_err or ""))
        return
    end
    log.debug("Resolved hub context: " .. vim.inspect(context))

    -- Make sure to load after the config is refreshed to avoid double reading of config files
    native.setup(config.native_servers)
    self:fire_servers_updated()

    -- An incompatible listener may belong to another editor. Never restart it,
    -- except when it is our own compatible hub running an older reviewed workspace revision
    -- or an idle older same-major local hub left over in its shutdown-delay window after an upgrade.
    self:check_server(function(is_running, is_ours, compatible, reason, digest_mismatch, upgrade_idle)
        if is_running and not compatible then
            if not self.server_url and is_ours and (digest_mismatch or upgrade_idle) then
                if upgrade_idle then
                    log.info("Upgrading idle local mcp-hub daemon to match updated mcphub.nvim")
                else
                    log.debug("Workspace revision approved; restarting verified hub with updated digest")
                end
                self:handle_same_port_different_config(context)
                return
            end
            self:handle_hub_stopped(reason)
            return
        end
        if self.server_url then
            if is_running then
                log.info("Connecting to remote hub: " .. self.server_url)
                self:connect_sse()
            else
                self.compatibility_error = "Remote hub unavailable. Check server_url, TLS trust and remote_auth_file."
                self:handle_hub_stopped(self.compatibility_error)
            end
            return
        end
        if is_running then
            if not context.existing_hub then
                log.debug(
                    "Port available but no existing hub info, might be due to changed config files, starting new server"
                )
                self:handle_same_port_different_config(context)
                return
            end

            -- Check config compatibility using cached hub info
            if context.existing_hub and context.existing_hub.config_files then
                local config_matches = vim.deep_equal(context.existing_hub.config_files, context.config_files)
                if config_matches then
                    log.info(string.format("Connecting to existing hub on port %s", tostring(context.port)))
                    self:connect_sse()
                else
                    log.info(string.format("Config files changed on port %s; restarting hub", tostring(context.port)))
                    vim.notify("Config files changed. Restarting hub...", vim.log.levels.INFO)
                    self:handle_same_port_different_config(context)
                end
            else
                -- No config info available (backwards compatibility)
                log.info(string.format("Connecting to existing hub on port %s", tostring(context.port)))
                self:connect_sse()
            end
            return
        end

        -- Step 4: Start new server with resolved context
        self:_start_server_with_context(context)
    end)
end

--- Handle directory changes - reconnect to appropriate workspace hub
function MCPHub:handle_directory_change()
    if self.server_url or not State.config.workspace.enabled then
        return
    end

    -- The current review will re-resolve if its directory changes.
    if self.workspace_review then
        return
    end
    self:resolve_context(function(context)
        if not context then
            return
        end
        local current = State.current_hub
        if
            current
            and tostring(context.port) == tostring(current.port)
            and context.workspace_digest == current.workspace_digest
            and vim.deep_equal(context.config_files, current.config_files)
        then
            return
        end
        if self.is_starting then
            log.debug("Skipping directory switch while hub is already starting")
            return
        end
        log.info(
            string.format(
                "Switching workspace hub to port %s (%s)",
                tostring(context.port),
                tostring(context.workspace_root or context.cwd)
            )
        )
        self:stop_sse()
        self:start(context)
    end)
end

function MCPHub:handle_hub_ready()
    self.ready = true
    self.is_restarting = false
    self.is_starting = false
    log.info(
        self.server_url and ("Connected to remote hub: " .. self.server_url)
            or string.format("Hub ready on port %s", tostring(self.port))
    )
    self:_update_global_state()
    self.on_ready(self)
    self:update_servers()
    if State.marketplace_state.status == "empty" then
        self:get_marketplace_catalog()
    end
end

function MCPHub:_clean_up()
    self.is_owner = false
    self.ready = false
    self.is_starting = false
    self.is_restarting = false
    self:stop_sse()
    State:update_hub_state(constants.HubState.STOPPED)
    self:_update_global_state()
end

---@param msg string
---@param code number|nil
function MCPHub:handle_hub_stopped(msg, code, server_job)
    if server_job then
        -- While changing directories, we might have to start a new job for that directory
        -- Once in the new directory, if the old directory's job stops for any reason for e.g (shutdown_delay reached)
        -- handle_hub_stopped will be called which causes the hub UI to show as stopped.
        -- Therefore, we need to check if the server_job is the same as the one that called this function
        if self.server_job ~= server_job then
            return
        end
    end
    code = code ~= nil and code or 1
    -- if self.is_shutting_down then
    --     return -- Skip error handling during shutdown
    -- end
    if code ~= 0 then
        -- Create error object
        local err = Error("SERVER", Error.Types.SERVER.SERVER_START, msg)
        State:add_error(err)
        self.on_error(tostring(err))
    else
        log.info(msg or "Hub stopped")
    end
    self:_clean_up()
end

--- Check if server is running and handle connection
--- @param callback fun(is_running:boolean, is_our_server:boolean, compatible:boolean, reason?:string) Callback function to handle the result
function MCPHub:check_server(callback)
    log.debug("Checking Server")
    -- A directory change may have selected a different listener. Always check it.
    local opts = {
        timeout = 3000,
        skip_ready_check = true,
    }

    opts.callback = function(response, err)
        if err then
            log.debug("Error while get health in check_server")
            callback(false, false, false)
        else
            local result = version.check_hub(response, (State.current_hub or {}).workspace_digest)
            self.compatibility_error = result.message
            callback(
                true,
                result.ours == true,
                result.ok,
                result.message,
                result.digest_mismatch == true,
                result.upgrade_idle == true
            )
        end
    end
    return self:get_health(opts)
end

--- Get server status information
--- @param opts? { callback?: fun(response: table?, error: string?) } Optional callback(response: table|nil, error?: string)
--- @return table|nil, string|nil If no callback is provided, returns response and error
function MCPHub:get_health(opts)
    return self:api_request("GET", "health", opts)
end

---@param name string
---@return NativeServer | MCPServer | nil
function MCPHub:get_server(name)
    local is_native = native.is_native_server(name)
    if is_native then
        return is_native
    end
    for _, server in ipairs(State.server_state.servers) do
        if server.name == name then
            return server
        end
    end
    return nil
end

---@param url string The OAuth callback URL
function MCPHub:handle_oauth_callback(url, callback)
    if not url or vim.trim(url) == "" then
        return vim.notify("No OAuth callback URL provided", vim.log.levels.ERROR)
    end
    self:api_request("POST", "oauth/manual_callback", {
        body = {
            url = url,
        },
        callback = callback,
    })
end

---@param name any
---@param _ any
function MCPHub:authorize_mcp_server(name, _)
    self:api_request("POST", "servers/authorize", {
        body = {
            server_name = name,
        },
        callback = function(response, _)
            --Errors will be handled automatically
            if response and response.authorizationUrl then
                vim.notify("Opening authorization page", vim.log.levels.INFO)
            else
                vim.notify("No Authorization URL found for server: " .. name, vim.log.levels.WARN)
            end
        end,
    })
end

--- Start a disabled/disconnected MCP server
---@param name string Server name to start
---@param opts? { via_curl_request?:boolean,callback?: function }
---@return table?, string? If no callback is provided, returns response and error
function MCPHub:start_mcp_server(name, opts)
    opts = opts or {}
    local is_native = native.is_native_server(name)
    local config_source = (not self.server_url and not is_native) and config_manager.get_config_source(name) or nil
    local is_pinned_project = config_manager.is_pinned_project_file(config_source)
    if
        not self.server_url
        and not is_pinned_project
        and not self:update_server_config(name, {
            disabled = false,
        })
    then
        if opts.callback then
            opts.callback(nil, "Failed to update server configuration")
        end
        return nil, "Failed to update server configuration"
    end
    if is_native then
        local server = is_native
        server:start()
        State:emit("servers_updated", {
            hub = self,
        })
        if opts.callback then
            opts.callback(server, nil)
        end
    else
        for i, server in ipairs(State.server_state.servers) do
            if server.name == name then
                State.server_state.servers[i].status = "connecting"
                break
            end
        end

        if is_pinned_project then
            vim.notify(
                string.format(
                    "Starting '%s' for this session. Reviewed project file (%s) is read-only to prevent unreviewed changes; edit it directly and re-approve to persist.",
                    name,
                    vim.fn.fnamemodify(config_source, ":t")
                ),
                vim.log.levels.INFO,
                { title = "MCPHub" }
            )
        end

        --only if we want to send a curl request (otherwise file watch and sse events autoupdates)
        --This is needed in cases where users need to start the server and need to be sure if it is started or not rather than depending on just file watching
        --Note: this will update the config in the state in the backend which will not trigger file change event as this is sometimes updated before the file change event is triggered so the backend explicitly sends SubscriptionEvent with type servers_updated. which leads to "no signigicant changes" notification as well as "servers updated" notification as we send this explicitly.
        if self.server_url or is_pinned_project or opts.via_curl_request then
            -- Call start endpoint
            self:api_request("POST", "servers/start", {
                body = {
                    server_name = name,
                },
                callback = function(response, err)
                    self:refresh()
                    if opts.callback then
                        opts.callback(response, err)
                    end
                end,
            })
        elseif opts.callback then
            opts.callback({ status = "ok" }, nil)
        end
    end
    State:notify_subscribers({
        server_state = true,
    }, "server")
end

--- Stop an MCP server
---@param name string Server name to stop
---@param disable boolean Whether to disable the server
---@param opts? { via_curl_request?: boolean, callback?: function } Optional callback(response: table|nil, error?: string)
---@return table|nil, string|nil If no callback is provided, returns response and error
function MCPHub:stop_mcp_server(name, disable, opts)
    opts = opts or {}
    local is_native = native.is_native_server(name)
    local config_source = (not self.server_url and not is_native) and config_manager.get_config_source(name) or nil
    local is_pinned_project = config_manager.is_pinned_project_file(config_source)

    if
        not self.server_url
        and not is_pinned_project
        and not self:update_server_config(name, {
            disabled = disable or false,
        })
    then
        if opts.callback then
            opts.callback(nil, "Failed to update server configuration")
        end
        return nil, "Failed to update server configuration"
    end
    if is_native then
        local server = is_native
        server:stop()
        State:emit("servers_updated", {
            hub = self,
        })
        if opts.callback then
            opts.callback(server, nil)
        end
    else
        for i, server in ipairs(State.server_state.servers) do
            if server.name == name then
                State.server_state.servers[i].status = "disconnecting"
                break
            end
        end

        if is_pinned_project then
            vim.notify(
                string.format(
                    "Stopping '%s' for this session. Reviewed project file (%s) is read-only to prevent unreviewed changes; edit it directly and re-approve to persist.",
                    name,
                    vim.fn.fnamemodify(config_source, ":t")
                ),
                vim.log.levels.INFO,
                { title = "MCPHub" }
            )
        end

        --only if we want to send a curl request (otherwise file watch and sse events autoupdates)
        if self.server_url or is_pinned_project or opts.via_curl_request then
            -- Call stop endpoint
            self:api_request("POST", "servers/stop", {
                query = disable and {
                    disable = "true",
                } or nil,
                body = {
                    server_name = name,
                },
                callback = function(response, err)
                    self:refresh()
                    if opts.callback then
                        opts.callback(response, err)
                    end
                end,
            })
        elseif opts.callback then
            opts.callback({ status = "ok" }, nil)
        end
    end
    State:notify_subscribers({
        server_state = true,
    }, "server")
end

--- Get a prompt from the server
--- @param server_name string
--- @param prompt_name string
--- @param args table
--- @param opts? {parse_response?: boolean, callback?: fun(res: MCPResponseOutput? ,err: string?), request_options?: MCPRequestOptions, timeout?: number } Optional callback(response: table|nil, error?: string) and timeout in ms (default 60s)
--- @return {messages : {role:"user"| "assistant"|"system", output: MCPResponseOutput}[]}|nil, string|nil If no callback is provided, returns response and error
function MCPHub:get_prompt(server_name, prompt_name, args, opts)
    opts = vim.tbl_extend("force", {}, opts or {})
    if opts.callback then
        local original_callback = opts.callback
        opts.callback = function(response, err)
            -- Signal prompt completion
            utils.fire("MCPHubPromptEnd", {
                server = server_name,
                prompt = prompt_name,
                success = err == nil,
            })
            if opts.parse_response == true then
                response = prompt_utils.parse_prompt_response(response)
            end
            if original_callback then
                original_callback(response, err)
            end
        end
    end

    local request_options =
        vim.tbl_deep_extend("force", { timeout = self.mcp_request_timeout }, opts.request_options or {})
    -- Signal prompt start
    utils.fire("MCPHubPromptStart", {
        server = server_name,
        prompt = prompt_name,
    })
    local arguments = args or vim.empty_dict()
    if vim.islist(arguments) or (vim.isarray and vim.isarray(arguments)) then
        if #arguments == 0 then
            arguments = vim.empty_dict()
        else
            local err = "Arguments should be a dictionary, but got a list."
            log.error(err)
            if opts.callback then
                opts.callback(nil, err)
                return
            end
            utils.fire("MCPHubPromptEnd", {
                server = server_name,
                prompt = prompt_name,
                success = false,
            })
            return nil, err
        end
    end
    --make sure we have an object
    -- Check native servers first
    local is_native = native.is_native_server(server_name)
    if is_native then
        local server = is_native
        local result, err = server:get_prompt(prompt_name, arguments, opts)
        if opts.callback == nil then
            utils.fire("MCPHubPromptEnd", {
                server = server_name,
                prompt = prompt_name,
                success = err == nil,
            })
            return (opts.parse_response == true and prompt_utils.parse_prompt_response(result) or result), err
        end
        return
    end

    local response, err = self:api_request(
        "POST",
        "servers/prompts",
        vim.tbl_extend("force", {
            timeout = (request_options.timeout + 5000) or PROMPT_TIMEOUT,
            body = {
                server_name = server_name,
                prompt = prompt_name,
                arguments = arguments,
                request_options = request_options,
            },
        }, opts)
    )

    -- handle sync calls
    if opts.callback == nil then
        utils.fire("MCPHubPromptEnd", {
            server = server_name,
            prompt = prompt_name,
            success = err == nil,
        })
        return (opts.parse_response == true and prompt_utils.parse_prompt_response(response) or response), err
    end
end

--- Call a tool on a server
--- @param server_name string
--- @param tool_name string
--- @param args table
--- @param opts? {parse_response?: boolean, callback?: fun(res: MCPResponseOutput? ,err: string?), request_options?: MCPRequestOptions, timeout?: number } Optional callback(response: table|nil, error?: string) and timeout in ms (default 60s)
--- @return MCPResponseOutput?, string? If no callback is provided, returns response and error
function MCPHub:call_tool(server_name, tool_name, args, opts)
    opts = vim.tbl_extend("force", {}, opts or {})
    if opts.callback then
        local original_callback = opts.callback
        opts.callback = function(response, err)
            -- Signal tool completion
            utils.fire("MCPHubToolEnd", {
                server = server_name,
                tool = tool_name,
                response = prompt_utils.parse_tool_response(response),
                success = err == nil,
            })
            if opts.parse_response == true then
                response = prompt_utils.parse_tool_response(response)
            end
            if original_callback then
                original_callback(response, err)
            end
        end
    end
    local request_options =
        vim.tbl_deep_extend("force", { timeout = self.mcp_request_timeout }, opts.request_options or {})
    -- Signal tool start
    utils.fire("MCPHubToolStart", {
        server = server_name,
        tool = tool_name,
    })
    local arguments = args or vim.empty_dict()
    if vim.islist(arguments) or (vim.isarray and vim.isarray(arguments)) then
        if #arguments == 0 then
            arguments = vim.empty_dict()
        else
            local err = "Arguments should be a dictionary, but got a list."
            log.error(err)
            if opts.callback then
                opts.callback(nil, err)
                return
            end
            utils.fire("MCPHubToolEnd", {
                server = server_name,
                tool = tool_name,
                response = prompt_utils.parse_tool_response(nil),
                success = false,
            })
            return nil, err
        end
    end
    -- Check native servers first
    local is_native = native.is_native_server(server_name)
    if is_native then
        local server = is_native
        local result, err = server:call_tool(tool_name, arguments, opts)
        if opts.callback == nil then
            utils.fire("MCPHubToolEnd", {
                server = server_name,
                tool = tool_name,
                response = prompt_utils.parse_tool_response(result),
                success = err == nil,
            })
            return (opts.parse_response == true and prompt_utils.parse_tool_response(result) or result), err
        end
        return
    end

    local response, err = self:api_request(
        "POST",
        "servers/tools",
        vim.tbl_extend("force", {
            ---Make sure that actual curl request timeout is more than the MCP request timeout
            timeout = (request_options.timeout + 5000) or TOOL_TIMEOUT,
            body = {
                server_name = server_name,
                tool = tool_name,
                arguments = arguments,
                request_options = request_options,
            },
        }, opts)
    )

    -- handle sync calls
    if opts.callback == nil then
        utils.fire("MCPHubToolEnd", {
            server = server_name,
            tool = tool_name,
            response = prompt_utils.parse_tool_response(response),
            success = err == nil,
        })
        return (opts.parse_response == true and prompt_utils.parse_tool_response(response) or response), err
    end
end

--- Access a server resource
--- @param server_name string
--- @param uri string
--- @param opts? {parse_response?: boolean, callback?: fun(res: MCPResponseOutput? ,err: string?), request_options?: MCPRequestOptions, timeout?: number } Optional callback(response: table|nil, error?: string) and timeout in ms (default 60s)
--- @return MCPResponseOutput?, string? If no callback is provided, returns response and error
function MCPHub:access_resource(server_name, uri, opts)
    opts = vim.tbl_extend("force", {}, opts or {})
    if opts.callback then
        local original_callback = opts.callback
        opts.callback = function(response, err)
            -- Signal resource completion
            utils.fire("MCPHubResourceEnd", {
                server = server_name,
                uri = uri,
                success = err == nil,
            })
            if opts.parse_response == true then
                response = prompt_utils.parse_resource_response(response)
            end
            if original_callback then
                original_callback(response, err)
            end
        end
    end

    local request_options =
        vim.tbl_deep_extend("force", { timeout = self.mcp_request_timeout }, opts.request_options or {})
    -- Signal resource start
    utils.fire("MCPHubResourceStart", {
        server = server_name,
        uri = uri,
    })

    -- Check native servers first
    local is_native = native.is_native_server(server_name)
    if is_native then
        local server = is_native
        local result, err = server:access_resource(uri, opts)
        if opts.callback == nil then
            utils.fire("MCPHubResourceEnd", {
                server = server_name,
                uri = uri,
                success = err == nil,
            })
            return (opts.parse_response == true and prompt_utils.parse_resource_response(result) or result), err
        end
        return
    end

    -- Otherwise proxy to MCP server
    local response, err = self:api_request(
        "POST",
        "servers/resources",
        vim.tbl_extend("force", {
            ---Make sure that actual curl request timeout is more than the MCP request timeout
            timeout = (request_options.timeout + 5000) or RESOURCE_TIMEOUT,
            body = {
                server_name = server_name,
                uri = uri,
                request_options = request_options,
            },
        }, opts)
    )
    -- handle sync calls
    if opts.callback == nil then
        utils.fire("MCPHubResourceEnd", {
            server = server_name,
            uri = uri,
            success = err == nil,
        })
        return (opts.parse_response == true and prompt_utils.parse_resource_response(response) or response), err
    end
end

--- API request helper
--- @param method string HTTP method
--- @param path string API path
--- @param opts? { body?: table, timeout?: number, skip_ready_check?: boolean, callback?: fun(response: table?, error: string?), query?: table }
--- @return table|nil, string|nil If no callback is provided, returns response and error
function MCPHub:api_request(method, path, opts)
    opts = opts or {}
    local callback = opts.callback
    -- the url of the mcp-hub server if it is hosted somewhere (e.g. https://mydomain.com)
    local base_url = self.server_url or string.format("http://127.0.0.1:%d", self.port)
    --remove any trailing slashes
    base_url = base_url:gsub("/+$", "")

    -- Build URL with query parameters if any
    local url = string.format("%s/api/%s", base_url, path)
    if opts.query then
        local params = {}
        for k, v in pairs(opts.query) do
            table.insert(params, url_encode(k) .. "=" .. url_encode(v))
        end
        if #params > 0 then
            url = url .. "?" .. table.concat(params, "&")
        end
    end

    local raw, auth_error = access_args(self)
    if not raw then
        if callback then
            callback(nil, auth_error)
        end
        return nil, auth_error
    end
    vim.list_extend(raw, {
        "--connect-timeout",
        tostring(math.max(1, math.ceil(CONNECT_TIMEOUT / 1000))),
    })
    if opts.timeout then
        local timeout_seconds = tostring(math.max(1, math.ceil((opts.timeout or TOOL_TIMEOUT) / 1000)))
        vim.list_extend(raw, {
            "--max-time",
            timeout_seconds,
        })
    end

    -- Prepare request options
    local request_opts = {
        url = url,
        method = method,
        headers = {
            ["Content-Type"] = "application/json",
            ["Accept"] = "application/json",
        },
        raw = raw,
        on_error = vim.schedule_wrap(function(err)
            log.debug(string.format("Error while making request to %s: %s", path, vim.inspect(err)))
            local error = handlers.ResponseHandlers.process_error(err)
            if not self:is_ready() and path == "health" then
                if callback then
                    callback(nil, tostring(error))
                end
            else
                if callback then
                    callback(nil, tostring(error))
                end
                State:add_error(error)
            end
        end),
    }
    if opts.body then
        request_opts.body = vim.fn.json_encode(opts.body)
    end

    -- Only skip ready check for health check
    if not opts.skip_ready_check and not self.ready and path ~= "health" then
        local err = Error("SERVER", Error.Types.SERVER.INVALID_STATE, "MCP Hub not ready")
        State:add_error(err)
        if callback then
            callback(nil, tostring(err))
            return
        else
            return nil, tostring(err)
        end
    end

    -- Keep raw request bodies and auth header flags out of error objects and logs.
    local error_context = {
        method = method,
        path = path,
    }

    -- Process response
    local function process_response(response)
        local curl_error = handlers.ResponseHandlers.handle_curl_error(response, error_context)
        if curl_error then
            State:add_error(curl_error)
            if callback then
                callback(nil, tostring(curl_error))
                return
            else
                return nil, tostring(curl_error)
            end
        end

        local http_error = handlers.ResponseHandlers.handle_http_error(response, error_context)
        if http_error then
            State:add_error(http_error)
            if callback then
                callback(nil, tostring(http_error))
                return
            else
                return nil, tostring(http_error)
            end
        end

        local result, parse_error = handlers.ResponseHandlers.parse_json(response.body, error_context)
        if parse_error then
            State:add_error(parse_error)
            if callback then
                callback(nil, tostring(parse_error))
                return
            else
                return nil, tostring(parse_error)
            end
        end

        if callback then
            callback(result)
        else
            return result
        end
    end

    if callback then
        -- Async mode
        http.request(vim.tbl_extend("force", request_opts, {
            callback = vim.schedule_wrap(function(response)
                process_response(response)
            end),
        }))
    else
        -- Sync mode
        return process_response(http.request(request_opts))
    end
end

--- Refresh cache of config files
---@param paths string[]|nil
function MCPHub:reload_config(paths)
    local success, err = config_manager.refresh_config(paths)
    if not success then
        self:handle_hub_stopped("Failed to reload MCP servers configuration: " .. (err or ""))
        return
    end
    -- toggling a native server in one neovim will trigger insignificant changes in other neovim instances, which should be handled by refreshing the native servers
    self:refresh_native_servers()
end

-- make sure we update the native servers disabled status when the servers are updated through a sse event
function MCPHub:refresh_native_servers()
    local updated = false
    for _, server in ipairs(State.server_state.native_servers) do
        local server_config = config_manager.get_server_config(server) or {}
        local is_enabled = server_config.disabled ~= true
        local was_running = server.status == "connected"
        if is_enabled == was_running then
            goto continue
        end
        updated = true
        if not is_enabled then
            server:stop()
        else
            server:start()
        end
        ::continue::
    end
    if updated then
        self:fire_servers_updated()
    end
end

function MCPHub:fire_servers_updated()
    -- Update global state
    self:_update_global_state()

    -- Triggers UI update
    State:notify_subscribers({
        server_state = true,
    }, "server")

    -- Useful for lualine and other extensions
    utils.fire("MCPHubServersUpdated", {
        active_servers = #self:get_servers(),
    })
    State:emit("servers_updated", {
        hub = self,
    })
end

function MCPHub:update_servers(response, callback)
    callback = callback or function() end
    local servers = response and response.servers or nil
    local workspaces = response and response.workspaces or nil
    local function update_state(_servers, workspaces)
        if _servers then
            State.server_state.servers = _servers or {}
        end
        if workspaces then
            State.server_state.workspaces = workspaces or {}
        end
        self:fire_servers_updated()
    end
    if servers or workspaces then
        update_state(servers, workspaces)
    else
        self:get_health({
            callback = function(response, err)
                if err then
                    local health_err = Error("SERVER", Error.Types.SERVER.HEALTH_CHECK, "Health check failed", {
                        error = err,
                    })
                    State:add_error(health_err)
                    callback(false)
                else
                    update_state(response.servers or {}, response.workspaces or {})
                    callback(true)
                end
            end,
        })
    end
end

function MCPHub:handle_capability_updates(data)
    local type = data.type
    local server = data.server
    local map = {
        [constants.SubscriptionTypes.TOOL_LIST_CHANGED] = { "tools" },
        [constants.SubscriptionTypes.RESOURCE_LIST_CHANGED] = { "resources", "resourceTemplates" },
        [constants.SubscriptionTypes.PROMPT_LIST_CHANGED] = { "prompts" },
    }
    local fields_to_update = map[type]
    if not fields_to_update then
        log.warn("Unknown capability update type: " .. type)
        return
    end
    if not server then
        return
    end
    for _, s in ipairs(State.server_state.servers) do
        if s.name == server then
            local emit_data = {
                server = server,
                hub = self,
            }
            for _, field in ipairs(fields_to_update) do
                s.capabilities[field] = data[field] or {}
                emit_data[field] = s.capabilities[field]
            end
            State:emit(type, emit_data)
            break
        end
    end
    -- Notify subscribers of state change
    State:notify_subscribers({
        server_state = true,
    }, "server")
end

--- Update server configuration in the MCP config file
---@param server_name string Name of the server to update
---@param updates table|nil Key-value pairs to update in the server config or nil to remove
---@param opts? { merge:boolean?, config_source: string? } Optional callback(success: boolean)
---@return boolean, string|nil Returns success status and error message if any
function MCPHub:update_server_config(server_name, updates, opts)
    return config_manager.update_server_config(server_name, updates, opts)
end

--- Remove server configuration
---@param server_name string Server ID to remove
---@return boolean, string|nil Returns success status and error message if any
function MCPHub:remove_server_config(server_name)
    -- Use update_server_config with nil updates to remove
    return self:update_server_config(server_name, nil)
end

function MCPHub:stop()
    self.workspace_review = nil
    self.is_shutting_down = true
    -- Stop SSE connection
    self:stop_sse()
    self:_clean_up()
    self.is_shutting_down = false
end

function MCPHub:is_ready()
    return self.ready
end

--- Connect to SSE events endpoint
function MCPHub:connect_sse()
    if self.sse_job then
        return
    end
    local buffer = ""
    local base_url = self.server_url or string.format("http://127.0.0.1:%d", self.port)
    base_url = base_url:gsub("/+$", "")

    local raw, auth_error = access_args(self)
    if not raw then
        return self:handle_hub_stopped(auth_error)
    end

    -- Create SSE connection
    ---@diagnostic disable-next-line: missing-fields
    local sse_job
    sse_job = Job:new({
        command = "curl",
        enable_recording = false,
        args = vim.list_extend(raw, {
            "--silent",
            "--show-error",
            "--no-buffer",
            "--tcp-nodelay",
            "--retry",
            "5",
            "--retry-delay",
            "1",
            "--retry-connrefused",
            "--keepalive-time",
            "60",
            base_url .. "/api/events",
        }),
        on_stdout = vim.schedule_wrap(function(_, data)
            if self.sse_job == sse_job and data ~= nil then
                buffer = buffer .. data:gsub("\r", "") .. "\n"

                while true do
                    local event_end = buffer:find("\n\n", 1, true)
                    if not event_end then
                        break
                    end

                    local event_str = buffer:sub(1, event_end - 1)
                    buffer = buffer:sub(event_end + 2)

                    if vim.trim(event_str) == "" or event_str:match("^:") then
                        -- Skip empty keepalive blocks and SSE comment frames
                    else
                        local event = event_str:match("^event: (.-)\n") or event_str:match("\nevent: (.-)\n")
                        local data_line = event_str:match("\ndata: ([^\n]+)") or event_str:match("^data: ([^\n]+)")

                        if event and data_line then
                            local success, decoded = utils.json_decode(data_line)
                            if success then
                                log.trace(string.format("SSE event: %s", event))
                                handlers.SSEHandlers.handle_sse_event(event, decoded, self)
                            else
                                log.warn(string.format("Failed to decode SSE data: %s", data_line))
                            end
                        else
                            log.warn(string.format("Malformed SSE event: %s", event_str))
                        end
                    end
                end
            end
        end),
        on_stderr = vim.schedule_wrap(function(_, data)
            log.debug("SSE STDERR: " .. tostring(data))
        end),
        on_exit = vim.schedule_wrap(function(_, code)
            if self.sse_job ~= sse_job then
                return
            end
            log.debug("SSE JOB exited with " .. tostring(code))
            self.sse_job = nil
            self:handle_hub_stopped("SSE connection failed with code " .. tostring(code), code)
        end),
    })

    -- Store SSE job for cleanup
    self.sse_job = sse_job
    sse_job:start()
end

--- Stop SSE connection
function MCPHub:stop_sse()
    self.ready = false
    local previous = self.sse_job
    self.sse_job = nil
    if previous then
        previous:shutdown(0)
    end
end

function MCPHub:refresh(callback)
    callback = callback or function() end
    self:update_servers(nil, callback)
end

function MCPHub:hard_refresh(callback)
    callback = callback or function() end
    if not self:ensure_ready() then
        return
    end
    self:api_request("GET", "refresh", {
        callback = function(response, err)
            if err then
                local health_err = Error("SERVER", Error.Types.SERVER.HEALTH_CHECK, "Hard Refresh failed : " .. err, {
                    error = err,
                })
                State:add_error(health_err)
                callback(false)
            else
                self:update_servers(response)
                callback(true)
            end
        end,
    })
end

function MCPHub:handle_hub_restarting()
    --for non owner client
    self.is_restarting = true
    log.info("Restarting MCP Hub")
    State:update({
        errors = {
            items = {},
        },
        server_output = {
            entries = {},
        },
    }, "server")
end

function MCPHub:handle_hub_stopping()
    if self.is_restarting then
        vim.defer_fn(function()
            self:start()
        end, 1000)
    end
end

--- Handles already running mcp-hub on same port with different config files
---@param context table Context containing port and config details
function MCPHub:handle_same_port_different_config(context)
    self:api_request("POST", "hard-restart", {
        callback = function(_, err)
            if err then
                local restart_err = Error("SERVER", Error.Types.SERVER.RESTART, "Hard restart failed", {
                    error = err,
                })
                State:add_error(restart_err)
                self:handle_hub_stopped(
                    "Failed to restart MCP Hub while trying to stop mcp-hub running on port " .. tostring(context.port)
                )
                return
            end
            local function wait_for_port_release(remaining)
                if not self.is_starting then
                    return
                end
                if workspace_utils.is_port_available(context.port) then
                    self:_start_server_with_context(context)
                    return
                end
                if remaining == 0 then
                    self:handle_hub_stopped(
                        "Previous MCP Hub on port " .. tostring(context.port) .. " did not exit in time for restart."
                    )
                    return
                end
                vim.defer_fn(function()
                    wait_for_port_release(remaining - 1)
                end, 100)
            end
            wait_for_port_release(50)
        end,
        skip_ready_check = true,
    })
end

--- Restart the MCP Hub server
--- @param callback function|nil Optional callback to execute after restart
--- @param reason string|nil Optional reason for the restart
function MCPHub:restart(callback, reason)
    if self.server_url then
        if self.is_starting then
            if callback then
                callback(false)
            end
            return
        end
        self:stop_sse()
        self:start()
        if callback then
            callback(true)
        end
        return
    end
    if not self:ensure_ready() then
        self:start()
        if callback then
            callback(true)
        end
        return
    end
    if self.is_restarting then
        vim.notify("MCP Hub is already restarting.", vim.log.levels.WARN)
        if callback then
            callback(false)
        end
        return
    end
    self.is_restarting = true
    self:api_request("POST", "hard-restart", {
        callback = function(_, err)
            if err then
                self.is_restarting = false
                local restart_err = Error("SERVER", Error.Types.SERVER.RESTART, "Hard restart failed", {
                    error = err,
                })
                State:add_error(restart_err)
                if callback then
                    callback(false)
                end
                return
            end
            if callback then
                callback(true)
            end
        end,
    })
end

function MCPHub:ensure_ready()
    if not self:is_ready() then
        log.warn("Hub is not ready.")
        return false
    end
    return true
end

--- Get servers with their tools filtered based on server config
--- @param server MCPServer The server object to filter
---@return table[] Array of connected servers with disabled tools filtered out
local function filter_server_capabilities(server)
    local config = config_manager.get_server_config(server) or {}
    local tool_filter = require("mcphub.utils.tool_filter")
    local filtered_server = vim.deepcopy(server)

    if filtered_server.capabilities then
        -- Common function to filter non-tool capabilities
        local function filter_capabilities(capabilities, disabled_list, id_field)
            return vim.tbl_filter(function(item)
                return not vim.tbl_contains(disabled_list, item[id_field])
            end, capabilities)
        end

        --- Make the properties field in inputSchema encode as an object not array when empty
        if filtered_server.capabilities.tools then
            for _, tool in ipairs(filtered_server.capabilities.tools) do
                if tool.inputSchema and tool.inputSchema.properties and not next(tool.inputSchema.properties) then
                    tool.inputSchema.properties = vim.empty_dict()
                end
            end
            filtered_server.capabilities.tools = vim.tbl_filter(function(tool)
                return tool_filter.is_tool_allowed(tool.name, config)
            end, filtered_server.capabilities.tools)
        end

        -- Filter remaining capability types with their respective config fields
        local capability_filters = {
            resources = { list = "disabled_resources", id = "uri" },
            resourceTemplates = { list = "disabled_resourceTemplates", id = "uriTemplate" },
            prompts = { list = "disabled_prompts", id = "name" },
        }

        for cap_type, filter in pairs(capability_filters) do
            if filtered_server.capabilities[cap_type] then
                filtered_server.capabilities[cap_type] =
                    filter_capabilities(filtered_server.capabilities[cap_type], config[filter.list] or {}, filter.id)
            end
        end
    end
    return filtered_server
end

---resolve any functions in the native servers
---@param native_server NativeServer
---@return table
local function resolve_native_server(native_server)
    local server = vim.deepcopy(native_server)
    local possible_func_fields = {
        tools = { "description", "inputSchema" },
        resources = { "description" },
        resourceTemplates = { "description" },
        prompts = { "description" },
    }
    --first resolve the server desc itself
    server.description = prompt_utils.get_description(server)

    for cap_type, fields in pairs(possible_func_fields) do
        for _, capability in ipairs(server.capabilities[cap_type] or {}) do
            --remove handler as it is not in std protocol
            capability.handler = nil
            for _, field in ipairs(fields) do
                if capability[field] then
                    if field == "description" then --resolves to string
                        capability[field] = prompt_utils.get_description(capability)
                    elseif field == "inputSchema" then --resolves to inputSchema table
                        capability[field] = prompt_utils.get_inputSchema(capability)
                    end
                end
            end
        end
    end
    return server
end

---@param include_disabled? boolean
---@return MCPServer[]
function MCPHub:get_servers(include_disabled)
    include_disabled = include_disabled == true
    if not self:is_ready() then
        return {}
    end
    local filtered_servers = {}

    -- Add regular MCP servers
    for _, server in ipairs(State.server_state.servers or {}) do
        if server.status == "connected" or include_disabled then
            local filtered_server = filter_server_capabilities(server)
            table.insert(filtered_servers, filtered_server)
        end
    end

    -- Add native servers
    for _, server in ipairs(State.server_state.native_servers or {}) do
        if server.status == "connected" or include_disabled then
            local filtered_server = filter_server_capabilities(server)
            --INFO: this is for cases where chat plugins expect std MCP definations to remove mcphub specific enhancements
            local resolved_server = resolve_native_server(filtered_server)
            table.insert(filtered_servers, resolved_server)
        end
    end

    return filtered_servers
end

---@return EnhancedMCPPrompt[]
function MCPHub:get_prompts()
    local active_servers = self:get_servers()
    local prompts = {}
    for _, server in ipairs(active_servers) do
        if server.capabilities and server.capabilities.prompts then
            for _, prompt in ipairs(server.capabilities.prompts) do
                table.insert(
                    prompts,
                    vim.tbl_extend("force", prompt, {
                        server_name = server.name,
                    })
                )
            end
        end
    end
    return prompts
end

---@return EnhancedMCPResource[]
function MCPHub:get_resources()
    local active_servers = self:get_servers()
    local resources = {}
    for _, server in ipairs(active_servers) do
        if server.capabilities and server.capabilities.resources then
            for _, resource in ipairs(server.capabilities.resources) do
                table.insert(
                    resources,
                    vim.tbl_extend("force", resource, {
                        server_name = server.name,
                    })
                )
            end
        end
    end
    return resources
end

---@return EnhancedMCPResourceTemplate[]
function MCPHub:get_resource_templates()
    local active_servers = self:get_servers()
    local resource_templates = {}
    for _, server in ipairs(active_servers) do
        if server.capabilities and server.capabilities.resourceTemplates then
            for _, resource_template in ipairs(server.capabilities.resourceTemplates) do
                table.insert(
                    resource_templates,
                    vim.tbl_extend("force", resource_template, {
                        server_name = server.name,
                    })
                )
            end
        end
    end
    return resource_templates
end

---@return EnhancedMCPTool[]
function MCPHub:get_tools()
    local active_servers = self:get_servers()
    local tools = {}
    for _, server in ipairs(active_servers) do
        if server.capabilities and server.capabilities.tools then
            for _, tool in ipairs(server.capabilities.tools) do
                table.insert(
                    tools,
                    vim.tbl_extend("force", tool, {
                        server_name = server.name,
                    })
                )
            end
        end
    end
    return tools
end

--- Convert server to text format
--- @param server MCPServer
--- @return string
function MCPHub:convert_server_to_text(server)
    local filtered_server = filter_server_capabilities(server)
    return prompt_utils.server_to_text(filtered_server)
end

--- Get active servers prompt
--- @param add_example? boolean Whether to add example to the prompt
--- @param include_disabled? boolean Whether to include disabled servers
--- @return string
function MCPHub:get_active_servers_prompt(add_example, include_disabled)
    include_disabled = include_disabled ~= nil and include_disabled or self.auto_toggle_mcp_servers
    add_example = add_example ~= false
    if not self:is_ready() then
        return ""
    end
    return prompt_utils.get_active_servers_prompt(self:get_servers(include_disabled), add_example, include_disabled)
end

--- Get all MCP system prompts
---@param opts? {use_mcp_tool_example?: string, add_example?: boolean, include_disabled?: boolean, access_mcp_resource_example?: string}
---@return {active_servers: string|nil, use_mcp_tool: string|nil, access_mcp_resource: string|nil}
function MCPHub:generate_prompts(opts)
    if not self:ensure_ready() then
        return {}
    end
    opts = opts or {}
    return {
        active_servers = self:get_active_servers_prompt(opts.add_example, opts.include_disabled),
        use_mcp_tool = prompt_utils.get_use_mcp_tool_prompt(opts.use_mcp_tool_example),
        access_mcp_resource = prompt_utils.get_access_mcp_resource_prompt(opts.access_mcp_resource_example),
    }
end

--- Get marketplace catalog with filters
--- @param opts? { search?: string, category?: string, sort?: string, callback?: function, timeout?: number }
--- @return table|nil, string|nil If no callback is provided, returns response and error
function MCPHub:get_marketplace_catalog(opts)
    if State.marketplace_state.status == "loading" then
        return
    end
    opts = opts or {}
    local query = {}

    -- Add filters to query if provided
    if opts.search then
        query.search = opts.search
    end
    if opts.category then
        query.category = opts.category
    end
    if opts.sort then
        query.sort = opts.sort
    end

    State:update({
        marketplace_state = {
            status = "loading",
        },
    }, "marketplace")
    -- Make request with market-specific error handling
    return self:api_request("GET", "marketplace", {
        query = query,
        timeout = opts.timeout,
        callback = function(response, err)
            if err then
                local market_err = Error(
                    "MARKETPLACE",
                    Error.Types.MARKETPLACE.FETCH_ERROR,
                    "Failed to fetch marketplace catalog",
                    { error = err }
                )
                State:add_error(market_err)
                State:update({
                    marketplace_state = {
                        status = "error",
                    },
                }, "marketplace")
                if opts.callback then
                    opts.callback(nil, err)
                end
                return
            end

            -- Update marketplace state
            State:update({
                marketplace_state = {
                    status = "loaded",
                    catalog = {
                        items = response.servers or {},
                        last_updated = response.timestamp,
                    },
                },
            }, "marketplace")
            if opts.callback then
                opts.callback(response, nil)
            end
        end,
    })
end

--- Update global variables for lualine integration
function MCPHub:_update_global_state()
    vim.g.mcphub_status = State.server_state.state
    vim.g.mcphub_servers_count = #self:get_servers()
end

--- Setup global variable tracking for tool/resource execution
function MCPHub:_setup_global_state_tracking()
    local group = vim.api.nvim_create_augroup("mcphub_global_state", { clear = true })

    -- Track tool/resource/prompt execution with a refcount so concurrent calls stay accurate
    vim.api.nvim_create_autocmd("User", {
        group = group,
        pattern = { "MCPHubToolStart", "MCPHubResourceStart", "MCPHubPromptStart" },
        callback = function()
            self._executing_count = (self._executing_count or 0) + 1
            vim.g.mcphub_executing = true
        end,
    })

    vim.api.nvim_create_autocmd("User", {
        group = group,
        pattern = { "MCPHubToolEnd", "MCPHubResourceEnd", "MCPHubPromptEnd" },
        callback = function()
            self._executing_count = math.max(0, (self._executing_count or 0) - 1)
            vim.g.mcphub_executing = self._executing_count > 0
        end,
    })
end

return MCPHub

local State = require("mcphub.state")
local async = require("mcphub.utils.async")
local config_manager = require("mcphub.utils.config_manager")
local log = require("mcphub.utils.log")
local native = require("mcphub.native")
local shared = require("mcphub.extensions.shared")
local tool_filter = require("mcphub.utils.tool_filter")
local version = require("mcphub.utils.version")

local M = {}

--- Built-in `neovim` tools that duplicate an ACP agent's own disk/shell tools or allow
--- unrestricted Lua/shell execution. Hidden by default when `bridge.preset == "acp"`;
--- set `bridge.preset = "full"` to expose all `neovim` tools over the bridge.
M.ACP_REDUNDANT_TOOLS = {
    "neovim__execute_lua",
    "neovim__execute_command",
    "neovim__read_file",
    "neovim__read_multiple_files",
    "neovim__write_file",
    "neovim__find_files",
    "neovim__list_directory",
    "neovim__move_item",
    "neovim__delete_items",
}

local SUPPORTED_PROTOCOL_VERSIONS = {
    "2025-11-25",
    "2025-06-18",
    "2025-03-26",
    "2024-11-05",
}
local DEFAULT_PROTOCOL_VERSION = "2025-11-25"
local MAX_EXPOSED_NAME_LENGTH = 64

M.ERR = {
    PARSE_ERROR = -32700,
    INVALID_REQUEST = -32600,
    METHOD_NOT_FOUND = -32601,
    INVALID_PARAMS = -32602,
    INTERNAL_ERROR = -32603,
}

local function make_response(id, result)
    return {
        jsonrpc = "2.0",
        id = id,
        result = result,
    }
end

local function make_error(id, code, message, data)
    local err = {
        code = code,
        message = tostring(message or "Internal error"),
    }
    if data ~= nil then
        err.data = data
    end
    return {
        jsonrpc = "2.0",
        id = id,
        error = err,
    }
end

--- Sanitize and cap an exposed MCP capability name (`<server>__<name>`) to 64 chars.
---@param server_name string
---@param cap_name string
---@param seen table<string, boolean>
---@return string
function M.make_exposed_name(server_name, cap_name, seen)
    local raw = tostring(server_name) .. "__" .. tostring(cap_name)
    local safe = raw:gsub("[^a-zA-Z0-9_%-]", "_")
    if #safe > MAX_EXPOSED_NAME_LENGTH then
        local hash = vim.fn.sha256(raw):sub(1, 8)
        safe = safe:sub(1, MAX_EXPOSED_NAME_LENGTH - 9) .. "_" .. hash
    end
    if not seen[safe] then
        seen[safe] = true
        return safe
    end
    local idx = 2
    while true do
        local suffix = "_" .. tostring(idx)
        local candidate = safe
        if #candidate + #suffix > MAX_EXPOSED_NAME_LENGTH then
            candidate = candidate:sub(1, MAX_EXPOSED_NAME_LENGTH - #suffix)
        end
        candidate = candidate .. suffix
        if not seen[candidate] then
            seen[candidate] = true
            return candidate
        end
        idx = idx + 1
    end
end

local function ensure_empty_dicts(node)
    if type(node) ~= "table" then
        return node
    end
    if type(node.properties) == "table" then
        if next(node.properties) == nil then
            node.properties = vim.empty_dict()
        else
            for _, prop in pairs(node.properties) do
                ensure_empty_dicts(prop)
            end
        end
    end
    if type(node.items) == "table" then
        ensure_empty_dicts(node.items)
    end
    for _, key in ipairs({ "anyOf", "oneOf", "allOf" }) do
        if type(node[key]) == "table" then
            for _, branch in ipairs(node[key]) do
                ensure_empty_dicts(branch)
            end
        end
    end
    return node
end

--- Normalize a tool `inputSchema` so strict ACP / LLM validators always receive a valid JSON Schema object.
---@param schema table|nil
---@return table
function M.normalize_input_schema(schema)
    local normalized = shared.sanitize_tool_schema(schema)
    if type(normalized) ~= "table" or next(normalized) == nil then
        return {
            type = "object",
            properties = vim.empty_dict(),
        }
    end
    if not normalized.type then
        normalized.type = "object"
    end
    if normalized.type == "object" and normalized.properties == nil then
        normalized.properties = vim.empty_dict()
    end
    return ensure_empty_dicts(normalized)
end

local function is_list_like(val)
    return type(val) == "table" and (vim.islist(val) or (vim.isarray and vim.isarray(val)))
end

local function resolve_native_server_capabilities(server)
    local resolved = vim.deepcopy(server)
    if not resolved.capabilities then
        return resolved
    end
    local server_config = config_manager.get_server_config(server.name) or {}

    local function eval_field(val, ctx)
        if type(val) == "function" then
            local ok, res = pcall(val, ctx)
            return ok and res or nil
        end
        return val
    end

    if resolved.capabilities.tools then
        local tools = {}
        for _, tool in ipairs(resolved.capabilities.tools) do
            if tool_filter.is_tool_allowed(tool.name, server_config) then
                local copy = vim.deepcopy(tool)
                copy.description = eval_field(tool.description, server) or ""
                copy.inputSchema = eval_field(tool.inputSchema, server)
                copy.handler = nil
                table.insert(tools, copy)
            end
        end
        resolved.capabilities.tools = tools
    end

    if resolved.capabilities.resources then
        local disabled = server_config.disabled_resources or {}
        local resources = {}
        for _, resource in ipairs(resolved.capabilities.resources) do
            if not vim.tbl_contains(disabled, resource.uri) then
                local copy = vim.deepcopy(resource)
                copy.description = eval_field(resource.description, server) or ""
                copy.handler = nil
                table.insert(resources, copy)
            end
        end
        resolved.capabilities.resources = resources
    end

    if resolved.capabilities.resourceTemplates then
        local disabled = server_config.disabled_resourceTemplates or {}
        local templates = {}
        for _, tmpl in ipairs(resolved.capabilities.resourceTemplates) do
            if not vim.tbl_contains(disabled, tmpl.uriTemplate) then
                local copy = vim.deepcopy(tmpl)
                copy.description = eval_field(tmpl.description, server) or ""
                copy.handler = nil
                table.insert(templates, copy)
            end
        end
        resolved.capabilities.resourceTemplates = templates
    end

    if resolved.capabilities.prompts then
        local disabled = server_config.disabled_prompts or {}
        local prompts = {}
        for _, prompt in ipairs(resolved.capabilities.prompts) do
            if not vim.tbl_contains(disabled, prompt.name) then
                local copy = vim.deepcopy(prompt)
                copy.description = eval_field(prompt.description, server) or ""
                copy.arguments = eval_field(prompt.arguments, server) or {}
                copy.handler = nil
                table.insert(prompts, copy)
            end
        end
        resolved.capabilities.prompts = prompts
    end

    return resolved
end

local function is_server_included(server, opts)
    local servers_opt = opts.servers or "all"
    if type(opts.exclude_servers) == "table" and vim.tbl_contains(opts.exclude_servers, server.name) then
        return false
    end
    if servers_opt == "all" then
        return true
    elseif servers_opt == "native" then
        return server.is_native == true or native.is_native_server(server.name) ~= nil
    elseif is_list_like(servers_opt) then
        return vim.tbl_contains(servers_opt, server.name)
    end
    return true
end

local function is_bridge_tool_included(server_name, tool_name, opts)
    local qualified = server_name .. "__" .. tool_name
    local has_include = is_list_like(opts.include_tools) and #opts.include_tools > 0
    if has_include then
        if
            not tool_filter.matches_any(qualified, opts.include_tools)
            and not tool_filter.matches_any(tool_name, opts.include_tools)
        then
            return false
        end
    elseif (opts.preset or "acp") == "acp" then
        if tool_filter.matches_any(qualified, M.ACP_REDUNDANT_TOOLS) then
            return false
        end
    end
    if is_list_like(opts.exclude_tools) and #opts.exclude_tools > 0 then
        if
            tool_filter.matches_any(qualified, opts.exclude_tools)
            or tool_filter.matches_any(tool_name, opts.exclude_tools)
        then
            return false
        end
    end
    return true
end

---@class MCPHub.BridgeSession
---@field opts table
---@field send fun(msg: table)
---@field initialized boolean
---@field protocol_version string
---@field _tool_map table<string, { server_name: string, tool_name: string }>
---@field _prompt_map table<string, { server_name: string, prompt_name: string }>
---@field _resource_map table<string, { server_name: string, uri: string }>
---@field _template_list { server_name: string, uriTemplate: string }[]
local Session = {}
Session.__index = Session

---@param opts? table
---@param send fun(msg: table)
---@return MCPHub.BridgeSession
function M.new_session(opts, send)
    local session
    session = setmetatable({
        opts = opts or {},
        initialized = false,
        protocol_version = DEFAULT_PROTOCOL_VERSION,
        _pending = 0,
        _tool_map = {},
        _prompt_map = {},
        _resource_map = {},
        _template_list = {},
    }, Session)
    session.send = function(msg)
        if type(msg) == "table" and msg.id ~= nil then
            session._pending = math.max(0, session._pending - 1)
        end
        send(msg)
    end
    return session
end

---@return integer
function Session:pending_count()
    return self._pending
end

function Session:_effective_opts()
    local cfg = (State.config and State.config.bridge) or {}
    return vim.tbl_deep_extend("force", {
        preset = "acp",
        servers = "all",
        exclude_servers = {},
        include_tools = nil,
        exclude_tools = {},
        approval = "delegate",
        startup_wait_ms = 2500,
    }, cfg, self.opts or {})
end

--- Collect connected servers available to this bridge session (external + native, or native fallback).
function Session:_collect_servers()
    local opts = self:_effective_opts()
    local hub = State.hub_instance
    local raw_servers = {}

    if hub and hub:is_ready() then
        raw_servers = hub:get_servers()
    else
        -- Native servers work directly in-process even before/without mcp-hub daemon
        local native_list = State.server_state and State.server_state.native_servers or {}
        if #native_list == 0 then
            pcall(native.setup, (State.config and State.config.native_servers) or {})
            native_list = State.server_state and State.server_state.native_servers or {}
        end
        for _, server in ipairs(native_list) do
            if server.status == "connected" then
                table.insert(raw_servers, resolve_native_server_capabilities(server))
            end
        end
    end

    local result = {}
    for _, server in ipairs(raw_servers) do
        if server.status == "connected" and is_server_included(server, opts) then
            table.insert(result, server)
        end
    end
    return result
end

--- Wait briefly (non-blocking) if external servers are requested and the hub is still booting.
---@param callback fun()
function Session:_await_hub_if_needed(callback)
    local opts = self:_effective_opts()
    if opts.servers == "native" then
        return callback()
    end

    local ok_mcphub, mcphub = pcall(require, "mcphub")
    if ok_mcphub and type(mcphub.ensure_started) == "function" then
        pcall(mcphub.ensure_started)
    end

    local hub = State.hub_instance
    if not hub or hub:is_ready() or not hub.is_starting then
        return callback()
    end

    local wait_ms = tonumber(opts.startup_wait_ms) or 2500
    if wait_ms <= 0 then
        return callback()
    end

    local settled = false
    local listener
    local function settle()
        if settled then
            return
        end
        settled = true
        if listener then
            State:remove_event_listener("servers_updated", listener)
            listener = nil
        end
        callback()
    end

    listener = function()
        local current = State.hub_instance
        if current and current:is_ready() then
            vim.schedule(settle)
        end
    end
    State:add_event_listener("servers_updated", listener)
    vim.defer_fn(settle, wait_ms)
end

function Session:_build_tools()
    local opts = self:_effective_opts()
    local servers = self:_collect_servers()
    local tools = {}
    local seen = {}
    local tool_map = {}

    for _, server in ipairs(servers) do
        local caps = server.capabilities and server.capabilities.tools or {}
        for _, tool in ipairs(caps) do
            if is_bridge_tool_included(server.name, tool.name, opts) then
                local exposed = M.make_exposed_name(server.name, tool.name, seen)
                tool_map[exposed] = {
                    server_name = server.name,
                    tool_name = tool.name,
                }
                local entry = {
                    name = exposed,
                    description = tool.description or "",
                    inputSchema = M.normalize_input_schema(tool.inputSchema),
                }
                if type(tool.title) == "string" and tool.title ~= "" then
                    entry.title = tool.title
                end
                if type(tool.annotations) == "table" then
                    entry.annotations = vim.deepcopy(tool.annotations)
                end
                table.insert(tools, entry)
            end
        end
    end

    self._tool_map = tool_map
    return tools
end

function Session:_build_resources()
    local servers = self:_collect_servers()
    local resources = {}
    local resource_map = {}
    local seen_uris = {}

    for _, server in ipairs(servers) do
        local caps = server.capabilities and server.capabilities.resources or {}
        for _, res in ipairs(caps) do
            local uri = res.uri
            local exposed_uri = uri
            if seen_uris[uri] then
                exposed_uri = "mcphub://" .. server.name .. "/" .. uri
            end
            seen_uris[uri] = true
            resource_map[exposed_uri] = {
                server_name = server.name,
                uri = uri,
            }
            local entry = {
                uri = exposed_uri,
                name = res.name or uri,
                description = res.description or "",
            }
            if type(res.mimeType) == "string" and res.mimeType ~= "" then
                entry.mimeType = res.mimeType
            end
            if type(res.title) == "string" and res.title ~= "" then
                entry.title = res.title
            end
            table.insert(resources, entry)
        end
    end

    self._resource_map = resource_map
    return resources
end

function Session:_build_resource_templates()
    local servers = self:_collect_servers()
    local templates = {}
    local template_list = {}

    for _, server in ipairs(servers) do
        local caps = server.capabilities and server.capabilities.resourceTemplates or {}
        for _, tmpl in ipairs(caps) do
            table.insert(template_list, {
                server_name = server.name,
                uriTemplate = tmpl.uriTemplate,
            })
            local entry = {
                uriTemplate = tmpl.uriTemplate,
                name = tmpl.name or tmpl.uriTemplate,
                description = tmpl.description or "",
            }
            if type(tmpl.mimeType) == "string" and tmpl.mimeType ~= "" then
                entry.mimeType = tmpl.mimeType
            end
            if type(tmpl.title) == "string" and tmpl.title ~= "" then
                entry.title = tmpl.title
            end
            table.insert(templates, entry)
        end
    end

    self._template_list = template_list
    return templates
end

function Session:_build_prompts()
    local servers = self:_collect_servers()
    local prompts = {}
    local seen = {}
    local prompt_map = {}

    for _, server in ipairs(servers) do
        local caps = server.capabilities and server.capabilities.prompts or {}
        for _, prompt in ipairs(caps) do
            local exposed = M.make_exposed_name(server.name, prompt.name, seen)
            prompt_map[exposed] = {
                server_name = server.name,
                prompt_name = prompt.name,
            }
            local entry = {
                name = exposed,
                description = prompt.description or "",
                arguments = is_list_like(prompt.arguments) and prompt.arguments or {},
            }
            if type(prompt.title) == "string" and prompt.title ~= "" then
                entry.title = prompt.title
            end
            table.insert(prompts, entry)
        end
    end

    self._prompt_map = prompt_map
    return prompts
end

--- Evaluate approval decision respecting `approval = "delegate" | "mcphub"`.
---@param parsed_params MCPHub.ParsedParams
---@return { approve: boolean, error?: string }
function Session:_resolve_approval(parsed_params)
    local opts = self:_effective_opts()
    if opts.approval == "mcphub" then
        return shared.handle_auto_approval_decision(parsed_params)
    end

    -- "delegate" mode: let the calling ACP client / CLI own standard confirmation prompts
    -- to avoid double-prompting, while still honoring custom auto_approve error denials
    -- and keeping interactive tools (like edit_file) interactive unless auto-approved.
    local auto_approve = (State.config and State.config.auto_approve) or false
    local effective_approve = false
    if type(auto_approve) == "function" then
        local ok, res = pcall(auto_approve, parsed_params)
        if not ok or type(res) == "string" then
            return { approve = false, error = tostring(res) }
        elseif type(res) == "boolean" then
            effective_approve = res
        end
    else
        if vim.g.mcphub_auto_approve ~= nil then
            effective_approve = vim.g.mcphub_auto_approve == true
        elseif type(auto_approve) == "boolean" then
            effective_approve = auto_approve
        end
        if not effective_approve and parsed_params.is_auto_approved_in_server then
            effective_approve = true
        end
    end

    return { approve = effective_approve, error = nil }
end

local function normalize_tool_result(response, err)
    if err then
        return {
            isError = true,
            content = {
                {
                    type = "text",
                    text = tostring(err),
                },
            },
        }
    end
    local payload = (type(response) == "table" and type(response.result) == "table") and response.result or response
    if type(payload) ~= "table" then
        return {
            content = {
                {
                    type = "text",
                    text = payload ~= nil and tostring(payload) or "",
                },
            },
        }
    end
    local out = {
        content = is_list_like(payload.content) and payload.content or {},
    }
    if payload.isError ~= nil then
        out.isError = payload.isError == true
    end
    if payload.structuredContent ~= nil then
        out.structuredContent = payload.structuredContent
    end
    return out
end

local function normalize_resource_result(response, uri)
    local payload = (type(response) == "table" and type(response.result) == "table") and response.result or response
    local contents = (type(payload) == "table" and is_list_like(payload.contents)) and payload.contents or {}
    if #contents == 0 and type(payload) == "table" and (payload.text or payload.blob) then
        contents = {
            {
                uri = payload.uri or uri,
                text = payload.text,
                blob = payload.blob,
                mimeType = payload.mimeType,
            },
        }
    end
    return {
        contents = contents,
    }
end

local function normalize_prompt_result(response)
    local payload = (type(response) == "table" and type(response.result) == "table") and response.result or response
    if type(payload) ~= "table" then
        return {
            messages = {},
        }
    end
    local out = {
        messages = is_list_like(payload.messages) and payload.messages or {},
    }
    if type(payload.description) == "string" then
        out.description = payload.description
    end
    return out
end

local function matches_uri_template(uri, template)
    if type(uri) ~= "string" or type(template) ~= "string" then
        return false
    end
    local parts = {}
    local pos = 1
    while pos <= #template do
        local s, e = template:find("{[^}]+}", pos)
        if not s then
            table.insert(parts, vim.pesc(template:sub(pos)))
            break
        end
        if s > pos then
            table.insert(parts, vim.pesc(template:sub(pos, s - 1)))
        end
        table.insert(parts, "[^/]+")
        pos = e + 1
    end
    return uri:match("^" .. table.concat(parts) .. "$") ~= nil
end

function Session:_handle_initialize(id, params)
    params = type(params) == "table" and params or {}
    local requested = params.protocolVersion
    if type(requested) == "string" and vim.tbl_contains(SUPPORTED_PROTOCOL_VERSIONS, requested) then
        self.protocol_version = requested
    else
        self.protocol_version = DEFAULT_PROTOCOL_VERSION
    end
    self.initialized = true

    local cwd = vim.fn.getcwd()
    local result = {
        protocolVersion = self.protocol_version,
        capabilities = {
            tools = { listChanged = true },
            resources = { listChanged = true },
            prompts = { listChanged = true },
        },
        serverInfo = {
            name = "mcphub.nvim",
            version = version.PLUGIN_VERSION,
        },
        instructions = string.format(
            "Connected to live Neovim session (cwd: %s) via mcphub.nvim. "
                .. "Prefer neovim__get_editor_state, neovim__get_buffer (reads unsaved in-memory buffers), "
                .. "neovim__get_diagnostics (live LSP/linter diagnostics), neovim__lsp_query (definitions/references/hover/symbols), "
                .. "neovim__open_location (jump editor cursor & quickfix), and neovim__edit_file (interactive hunk-by-hunk diff review) "
                .. "alongside active MCPHub servers. Tools are namespaced as <server>__<tool>.",
            cwd
        ),
    }
    self.send(make_response(id, result))
end

function Session:_handle_tools_call(id, params)
    if type(params) ~= "table" or type(params.name) ~= "string" or params.name == "" then
        return self.send(make_error(id, M.ERR.INVALID_PARAMS, "Missing required tool name"))
    end

    -- Refresh map so we enforce current server enabled/disabled + tool_filter state on every call
    self:_build_tools()
    local target = self._tool_map[params.name]
    if not target then
        return self.send(
            make_error(id, M.ERR.INVALID_PARAMS, string.format("Unknown or disabled tool: %s", params.name))
        )
    end

    local arguments = params.arguments
    if arguments == nil then
        arguments = vim.empty_dict()
    elseif type(arguments) ~= "table" or (is_list_like(arguments) and #arguments > 0) then
        return self.send(make_error(id, M.ERR.INVALID_PARAMS, "Tool arguments must be a JSON object"))
    end

    local server_name = target.server_name
    local tool_name = target.tool_name

    -- Re-verify servers.json tool_filter & bridge filters right before execution
    local opts = self:_effective_opts()
    local server_cfg = config_manager.get_server_config(server_name) or {}
    if
        not tool_filter.is_tool_allowed(tool_name, server_cfg)
        or not is_bridge_tool_included(server_name, tool_name, opts)
    then
        return self.send(
            make_response(
                id,
                normalize_tool_result(nil, string.format("Tool '%s' on '%s' is disabled", tool_name, server_name))
            )
        )
    end

    local replied = false
    local function reply(msg)
        if replied then
            return
        end
        replied = true
        self.send(msg)
    end

    async.run(function()
        local ok, run_err = xpcall(function()
            local parsed_params = shared.parse_params({
                server_name = server_name,
                tool_name = tool_name,
                tool_input = arguments,
            }, "use_mcp_tool")

            if #parsed_params.errors > 0 then
                reply(make_response(id, normalize_tool_result(nil, table.concat(parsed_params.errors, "\n"))))
                return
            end

            local approval = self:_resolve_approval(parsed_params)
            if approval.error then
                reply(make_response(id, normalize_tool_result(nil, approval.error)))
                return
            end

            local caller = {
                type = "acp",
                auto_approve = approval.approve,
            }

            local call_opts = {
                parse_response = false,
                caller = caller,
                callback = function(response, err)
                    reply(make_response(id, normalize_tool_result(response, err)))
                end,
            }

            local hub = State.hub_instance
            local native_server = native.is_native_server(server_name)
            if native_server and (not hub or not hub:is_ready()) then
                native_server:call_tool(tool_name, arguments, call_opts)
            elseif hub and hub:is_ready() then
                hub:call_tool(server_name, tool_name, arguments, call_opts)
            else
                reply(make_response(id, normalize_tool_result(nil, "MCPHub is not ready")))
            end
        end, debug.traceback)

        if not ok then
            log.error("Bridge tools/call error: " .. tostring(run_err))
            reply(make_response(id, normalize_tool_result(nil, "Tool execution failed: " .. tostring(run_err))))
        end
    end)
end

function Session:_resolve_resource_target(uri)
    self:_build_resources()
    self:_build_resource_templates()

    local direct = self._resource_map[uri]
    if direct then
        return direct.server_name, direct.uri
    end

    -- Disambiguated form: mcphub://<server>/<original_uri>
    local prefix_server, inner_uri = uri:match("^mcphub://([^/]+)/(.+)$")
    if prefix_server and inner_uri then
        return prefix_server, inner_uri
    end

    -- Match resource templates (native servers first via find_matching_resource, then external)
    for _, tmpl in ipairs(self._template_list) do
        local ns = native.is_native_server(tmpl.server_name)
        if ns and ns:find_matching_resource(uri) then
            return tmpl.server_name, uri
        elseif matches_uri_template(uri, tmpl.uriTemplate) then
            return tmpl.server_name, uri
        end
    end

    return nil, nil
end

function Session:_handle_resources_read(id, params)
    if type(params) ~= "table" or type(params.uri) ~= "string" or params.uri == "" then
        return self.send(make_error(id, M.ERR.INVALID_PARAMS, "Missing required resource uri"))
    end

    local server_name, real_uri = self:_resolve_resource_target(params.uri)
    if not server_name then
        return self.send(
            make_error(id, M.ERR.INVALID_PARAMS, string.format("Unknown or disabled resource: %s", params.uri))
        )
    end

    local replied = false
    local function reply(msg)
        if replied then
            return
        end
        replied = true
        self.send(msg)
    end

    async.run(function()
        local ok, run_err = xpcall(function()
            local parsed_params = shared.parse_params({
                server_name = server_name,
                uri = real_uri,
            }, "access_mcp_resource")

            if #parsed_params.errors > 0 then
                reply(make_error(id, M.ERR.INVALID_PARAMS, table.concat(parsed_params.errors, "\n")))
                return
            end

            local approval = self:_resolve_approval(parsed_params)
            if approval.error then
                reply(make_error(id, M.ERR.INTERNAL_ERROR, approval.error))
                return
            end

            local call_opts = {
                parse_response = false,
                caller = {
                    type = "acp",
                    auto_approve = approval.approve,
                },
                callback = function(response, err)
                    if err then
                        reply(make_error(id, M.ERR.INTERNAL_ERROR, tostring(err)))
                    else
                        reply(make_response(id, normalize_resource_result(response, real_uri)))
                    end
                end,
            }

            local hub = State.hub_instance
            local native_server = native.is_native_server(server_name)
            if native_server and (not hub or not hub:is_ready()) then
                native_server:access_resource(real_uri, call_opts)
            elseif hub and hub:is_ready() then
                hub:access_resource(server_name, real_uri, call_opts)
            else
                reply(make_error(id, M.ERR.INTERNAL_ERROR, "MCPHub is not ready"))
            end
        end, debug.traceback)

        if not ok then
            log.error("Bridge resources/read error: " .. tostring(run_err))
            reply(make_error(id, M.ERR.INTERNAL_ERROR, tostring(run_err)))
        end
    end)
end

function Session:_handle_prompts_get(id, params)
    if type(params) ~= "table" or type(params.name) ~= "string" or params.name == "" then
        return self.send(make_error(id, M.ERR.INVALID_PARAMS, "Missing required prompt name"))
    end

    self:_build_prompts()
    local target = self._prompt_map[params.name]
    if not target then
        return self.send(
            make_error(id, M.ERR.INVALID_PARAMS, string.format("Unknown or disabled prompt: %s", params.name))
        )
    end

    local arguments = params.arguments
    if arguments == nil then
        arguments = vim.empty_dict()
    elseif type(arguments) ~= "table" or (is_list_like(arguments) and #arguments > 0) then
        return self.send(make_error(id, M.ERR.INVALID_PARAMS, "Prompt arguments must be a JSON object"))
    end

    local replied = false
    local function reply(msg)
        if replied then
            return
        end
        replied = true
        self.send(msg)
    end

    local call_opts = {
        parse_response = false,
        caller = { type = "acp" },
        callback = function(response, err)
            if err then
                reply(make_error(id, M.ERR.INTERNAL_ERROR, tostring(err)))
            else
                reply(make_response(id, normalize_prompt_result(response)))
            end
        end,
    }

    local hub = State.hub_instance
    local native_server = native.is_native_server(target.server_name)
    if native_server and (not hub or not hub:is_ready()) then
        native_server:get_prompt(target.prompt_name, arguments, call_opts)
    elseif hub and hub:is_ready() then
        hub:get_prompt(target.server_name, target.prompt_name, arguments, call_opts)
    else
        reply(make_error(id, M.ERR.INTERNAL_ERROR, "MCPHub is not ready"))
    end
end

--- Dispatch an incoming decoded JSON-RPC 2.0 message table.
--- Returns true if a response (with an `id`) will be sent for this message.
---@param msg table
---@return boolean expects_reply
function Session:handle_message(msg)
    if type(msg) ~= "table" or msg.jsonrpc ~= "2.0" then
        if type(msg) == "table" and msg.id ~= nil then
            self._pending = self._pending + 1
            self.send(make_error(msg.id, M.ERR.INVALID_REQUEST, "Invalid JSON-RPC 2.0 message"))
            return true
        end
        return false
    end

    local method = msg.method
    local id = msg.id
    local params = msg.params

    -- Notifications (no `id`) never get a JSON-RPC response
    if id == nil then
        if method == "notifications/initialized" then
            self.initialized = true
        end
        return false
    end

    self._pending = self._pending + 1

    if type(method) ~= "string" then
        self.send(make_error(id, M.ERR.INVALID_REQUEST, "Missing method"))
        return true
    end

    if method == "initialize" then
        self:_handle_initialize(id, params)
    elseif method == "ping" then
        self.send(make_response(id, vim.empty_dict()))
    elseif method == "tools/list" then
        self:_await_hub_if_needed(function()
            self.send(make_response(id, { tools = self:_build_tools() }))
        end)
    elseif method == "tools/call" then
        self:_handle_tools_call(id, params)
    elseif method == "resources/list" then
        self:_await_hub_if_needed(function()
            self.send(make_response(id, { resources = self:_build_resources() }))
        end)
    elseif method == "resources/templates/list" then
        self:_await_hub_if_needed(function()
            self.send(make_response(id, { resourceTemplates = self:_build_resource_templates() }))
        end)
    elseif method == "resources/read" then
        self:_handle_resources_read(id, params)
    elseif method == "prompts/list" then
        self:_await_hub_if_needed(function()
            self.send(make_response(id, { prompts = self:_build_prompts() }))
        end)
    elseif method == "prompts/get" then
        self:_handle_prompts_get(id, params)
    else
        self.send(make_error(id, M.ERR.METHOD_NOT_FOUND, "Method not found: " .. method))
    end
    return true
end

--- Handle a raw JSON-RPC line string.
---@param line string
---@return boolean expects_reply
function Session:handle_line(line)
    if type(line) ~= "string" then
        return false
    end
    local trimmed = vim.trim(line)
    if trimmed == "" then
        return false
    end
    local ok, decoded = pcall(vim.json.decode, trimmed)
    if not ok or type(decoded) ~= "table" then
        self._pending = self._pending + 1
        self.send(make_error(vim.NIL, M.ERR.PARSE_ERROR, "Invalid JSON"))
        return true
    end
    -- Support JSON-RPC batch arrays if a client ever sends one
    if is_list_like(decoded) then
        if #decoded == 0 then
            self._pending = self._pending + 1
            self.send(make_error(vim.NIL, M.ERR.INVALID_REQUEST, "Empty JSON-RPC batch"))
            return true
        end
        local expects = false
        for _, item in ipairs(decoded) do
            if self:handle_message(item) then
                expects = true
            end
        end
        return expects
    end
    return self:handle_message(decoded)
end

--- Send an MCP list_changed notification if this client has completed initialization.
---@param method string
function Session:notify(method)
    if not self.initialized then
        return
    end
    self.send({
        jsonrpc = "2.0",
        method = method,
    })
end

return M

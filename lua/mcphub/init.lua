local Error = require("mcphub.utils.errors")
local ImageCache = require("mcphub.utils.image_cache")
local MCPHub = require("mcphub.hub")
local State = require("mcphub.state")
local log = require("mcphub.utils.log")
local native = require("mcphub.native")
local utils = require("mcphub.utils")
local validation = require("mcphub.utils.validation")
local version = require("mcphub.utils.version")

-- Initialize global variables for lualine integration
vim.g.mcphub_status = "stopped"
vim.g.mcphub_servers_count = 0
vim.g.mcphub_executing = false

---@class MCPHub
local M = {
    is_native_server = native.is_native_server,
    add_server = native.add_server,
    add_tool = native.add_tool,
    add_resource = native.add_resource,
    add_resource_template = native.add_resource_template,
    add_prompt = native.add_prompt,
}

---Get the current MCPHub instance
---@return MCPHub.Hub | nil
function M.get_hub_instance()
    if State.setup_state ~= "completed" then
        return nil
    end
    return State.hub_instance
end

---Ensure a deferred hub (`auto_start = false`) has started when triggered by UI or chat commands.
---@return MCPHub.Hub | nil
function M.ensure_started()
    local hub = M.get_hub_instance()
    if hub and not hub:is_ready() and not hub.is_starting then
        hub:start()
    end
    return hub
end

---Start the per-Neovim private IPC MCP bridge (idempotent).
---@param opts? table
---@return string|nil pipe_path
---@return string|nil error
function M.start_bridge(opts)
    return require("mcphub.bridge").start(opts)
end

---Stop the per-Neovim private IPC MCP bridge and clean up its socket.
function M.stop_bridge()
    require("mcphub.bridge").stop()
end

---Get live status of the per-Neovim private IPC MCP bridge.
---@return table
function M.get_bridge_status()
    return require("mcphub.bridge").status()
end

---Return an ACP `mcpServers` stdio entry pointing at this Neovim's live MCP bridge.
---Starts the bridge automatically on demand.
---@param opts? table
---@return { name: string, command: string, args: string[], env: table[] }|nil entry
---@return string|nil error
function M.acp_server(opts)
    return require("mcphub.bridge").acp_server(opts)
end

---Return a standard MCP stdio client entry (`{ command, args }`) pointing at this Neovim's live MCP bridge.
---@param opts? table
---@return { command: string, args: string[] }|nil entry
---@return string|nil error
function M.bridge_client_entry(opts)
    return require("mcphub.bridge").client_entry(opts)
end

---Get the current state of the MCPHub
---@return MCPHub.State
function M.get_state()
    return State
end

---@param event string | table
---@param callback fun(data: table)
function M.on(event, callback)
    --if event is an array then add each event
    if type(event) == "table" then
        for _, e in ipairs(event) do
            State:add_event_listener(e, callback)
        end
        return
    end
    State:add_event_listener(event, callback)
end

---@param event string | table
---@param callback fun(data: table)
function M.off(event, callback)
    --if event is an array then remove each event
    if type(event) == "table" then
        for _, e in ipairs(event) do
            State:remove_event_listener(e, callback)
        end
        return
    end
    State:remove_event_listener(event, callback)
end

--- Setup MCPHub plugin with error handling and validation
--- @param opts MCPHub.Config?
---@return MCPHub.Hub | nil
function M.setup(opts)
    ---@param err MCPError
    local function _on_setup_failed(err)
        if err then
            State:add_error(err)
            State:update({
                setup_state = "failed",
            }, "setup")
            State.config.on_error(tostring(err))
        end
    end

    local function _handle_version_check(result, config)
        if not result.ok then
            local code = result.missing and Error.Types.SETUP.MISSING_DEPENDENCY or Error.Types.SETUP.VERSION_MISMATCH
            return _on_setup_failed(Error("SETUP", code, result.message))
        end

        -- Create hub instance
        local hub = MCPHub:new(config)
        if not hub then
            return _on_setup_failed(Error("SETUP", Error.Types.SETUP.SERVER_START, "Failed to create MCPHub instance"))
        end

        State.hub_instance = hub
        State:update({
            setup_state = "completed",
        }, "setup")

        -- Initialize image cache
        ImageCache.setup()

        -- Setup Extensions
        require("mcphub.extensions").setup(config.extensions)
        -- Start private Neovim MCP bridge if explicitly opted into eager startup
        if config.bridge and config.bridge.enabled == true then
            require("mcphub.bridge").start(config.bridge)
        end
        -- Start hub unless deferred via `auto_start = false`
        if config.auto_start ~= false then
            hub:start()
        end
    end
    -- Return if already setup or in progress
    if State.setup_state ~= "not_started" then
        return State.hub_instance
    end
    -- Update state to in_progress
    State:update({
        setup_state = "in_progress",
    }, "setup")
    local config = require("mcphub.config").setup(opts)
    local cmds = utils.get_default_cmds(config)
    config.cmd = cmds.cmd
    config.cmdArgs = cmds.cmdArgs
    config.install_mode = cmds.install_mode
    if type(config.auto_approve) == "boolean" and config.auto_approve == true then
        vim.g.mcphub_auto_approve = vim.g.mcphub_auto_approve == nil and true or vim.g.mcphub_auto_approve
    end
    log.setup(config.log)
    require("mcphub.utils.text").setup(config.ui)
    if State.ui_instance then
        pcall(State.ui_instance.cleanup, State.ui_instance)
    end
    State.ui_instance = require("mcphub.ui"):new(config.ui)
    State.config = config

    -- Validate options
    local validation_result = validation.validate_setup_opts(config)
    if not validation_result.ok then
        return _on_setup_failed(validation_result.error)
    end

    -- Setup cleanup and directory change handling
    local group = vim.api.nvim_create_augroup("mcphub_cleanup", {
        clear = true,
    })
    vim.api.nvim_create_autocmd("VimLeavePre", {
        group = group,
        callback = function()
            pcall(require("mcphub.bridge").stop)
            if State.hub_instance then
                State.hub_instance:stop()
            end
            -- UI cleanup is handled by its own autocmd
        end,
    })

    -- Handle directory changes for workspace-aware mode (debounced)
    if not config.server_url and config.workspace.enabled and config.workspace.reload_on_dir_changed then
        local dir_change_gen = 0
        vim.api.nvim_create_autocmd("DirChanged", {
            group = group,
            callback = vim.schedule_wrap(function()
                if State.hub_instance and (State.hub_instance:is_ready() or State.hub_instance.is_starting) then
                    dir_change_gen = dir_change_gen + 1
                    local current_gen = dir_change_gen
                    -- Small debounce to collapse rapid directory changes
                    vim.defer_fn(function()
                        if
                            current_gen == dir_change_gen
                            and State.hub_instance
                            and (State.hub_instance:is_ready() or State.hub_instance.is_starting)
                        then
                            State.hub_instance:handle_directory_change()
                        end
                    end, 100)
                end
            end),
        })
    end

    if config.server_url then
        local valid, reason = require("mcphub.utils.remote").validate(config)
        if not valid then
            return _on_setup_failed(Error("SETUP", Error.Types.SETUP.INVALID_CONFIG, reason))
        end
        -- The remote service is checked by the live health probe. No local CLI is needed.
        _handle_version_check({ ok = true }, config)
        return State.hub_instance
    end
    version.probe(config, function(result)
        _handle_version_check(result, config)
    end)

    return State.hub_instance
end

return M

---@diagnostic disable: deprecated
local start = vim.health.start or vim.health.report_start --[[@as function]]
local ok = vim.health.ok or vim.health.report_ok --[[@as function]]
local info = vim.health.info or vim.health.report_info --[[@as function]]
local warn = vim.health.warn or vim.health.report_warn --[[@as function]]
local error = vim.health.error or vim.health.report_error --[[@as function]]

local fmt = string.format

local M = {}

M.deps = {}

M.libraries = {
    {
        name = "curl",
    },
    {
        name = "node",
    },
    {
        name = "uv",
        optional = true,
        failed_msg = fmt("uv not found: Install with `%s`", "curl -LsSf https://astral.sh/uv/install.sh | sh"),
    },
}

M.chat_plugins = {
    {
        name = "codecompanion.nvim",
        plugin_name = "codecompanion",
        optional = true,
    },
    {
        name = "avante.nvim",
        plugin_name = "avante",
        optional = true,
    },
    {
        name = "CopilotChat.nvim",
        plugin_name = "CopilotChat",
        optional = true,
    },
}

local function plugin_available(name)
    local check, _ = pcall(require, name)
    return check
end

local function lib_available(lib)
    if vim.fn.executable(lib) == 1 then
        return true
    end
    return false
end

function M.check()
    start("mcphub.nvim")

    local version = require("mcphub.utils.version")
    info(fmt("mcphub.nvim version: %s", version.PLUGIN_VERSION))

    local state = require("mcphub.state")
    local config = state.config or {}
    local cli_ok = false
    if config.server_url then
        local valid, reason = require("mcphub.utils.remote").validate(config)
        if valid then
            info("Remote HTTPS hub. The local mcp-hub CLI is unused.")
        else
            error(reason)
        end
    else
        info("mcp-hub binary:")
        if not config.install_mode then
            config = require("mcphub.utils").get_default_cmds(config)
        end
        local executable = type(config.cmd) == "string" and config.cmd or ""
        local path = executable ~= "" and vim.fn.exepath(executable) or ""
        info(fmt("  %s executable: %s", config.install_mode, path ~= "" and path or executable))
        info("  Required mcp-hub " .. version.requirement)

        local result = version.probe(config)
        if result.ok then
            cli_ok = true
            ok(fmt("mcp-hub version %s is compatible", result.version))
        else
            error(result.message)
        end
    end
    local hub = state.hub_instance
    if hub and hub:is_ready() then
        local response = hub:get_health({ timeout = 3000 })
        local live = version.check_hub(response, (state.current_hub or {}).workspace_digest)
        if live.ok then
            if config.server_url then
                ok("Remote mcp-hub " .. live.version .. " is compatible")
            else
                ok("Running mcp-hub " .. live.version .. " matches the current workspace")
            end
        else
            error(live.message)
        end
    elseif hub and hub.compatibility_error then
        error(hub.compatibility_error)
    elseif cli_ok or config.server_url then
        info("No active hub to check.")
    end

    local bridge_status = require("mcphub.bridge").status()
    if bridge_status.running then
        ok(
            fmt(
                "Neovim MCP bridge listening (%s, %d client(s))",
                tostring(bridge_status.pipe_path),
                bridge_status.clients or 0
            )
        )
    else
        info("Neovim MCP bridge on standby (starts automatically for ACP adapters or :MCPHubClientConfig Tab 3).")
    end

    if #M.deps > 0 then
        start("Plugin Dependencies:")
        for _, plugin in ipairs(M.deps) do
            if plugin_available(plugin.plugin_name) then
                ok(fmt("%s installed", plugin.name))
            else
                if plugin.optional then
                    warn(plugin.failed_msg or fmt("%s not found", plugin.name))
                else
                    error(plugin.failed_msg or fmt("%s not found", plugin.name))
                end
            end
        end
    end

    start("Libraries:")

    for _, library in ipairs(M.libraries) do
        if config.server_url and library.name == "node" then
            info("Remote editing does not require local Node. A stdio client needs its own CLI.")
        elseif lib_available(library.name) then
            ok(fmt("%s installed", library.name))
        else
            if library.optional then
                warn(library.failed_msg or fmt("%s not found", library.name))
            else
                error(library.failed_msg or fmt("%s not found", library.name))
            end
        end
    end

    start("Chat plugins")
    for _, plugin in ipairs(M.chat_plugins) do
        if plugin_available(plugin.plugin_name) then
            ok(fmt("%s installed", plugin.name))
        else
            if plugin.optional then
                warn(plugin.failed_msg or fmt("%s not found", plugin.name))
            else
                error(plugin.failed_msg or fmt("%s not found", plugin.name))
            end
        end
    end
end

return M

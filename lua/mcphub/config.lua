local M = {}

local SHUTDOWN_DELAY = 5 * 60 * 1000 -- 5 minutes

---@class MCPHub.WorkspaceConfig
---@field enabled boolean Master switch for workspace-specific hubs
---@field look_for string[] Files to search for (in order)
---@field port_range { min: number, max: number } Port range for workspace hubs
---@field reload_on_dir_changed boolean Whether to listen to DirChanged events to reload workspace config
---@field get_port fun(): number | nil Function that determines that returns the port

---@class MCPHub.Config
local defaults = {
    port = 37373, -- Default port for MCP Hub
    server_url = nil, -- HTTPS URL of a separately managed hub
    remote_auth_file = nil, -- Private request header for its gateway
    remote_client_auth_file = nil, -- Optional separate gateway header for external clients
    config = vim.fn.expand("~/.config/mcphub/servers.json"), -- Default config location
    shutdown_delay = SHUTDOWN_DELAY, -- Delay before shutting down the mcp-hub
    mcp_request_timeout = 60000, --Timeout for MCP requests in milliseconds, useful for long running tasks
    ---@type table<string, NativeServerDef>
    native_servers = {},
    builtin_tools = {
        ---@type EditSessionConfig
        edit_file = {
            parser = {
                track_issues = true,
                extract_inline_content = true,
            },
            locator = {
                fuzzy_threshold = 0.8,
                enable_fuzzy_matching = true,
            },
            ui = {
                go_to_origin_on_complete = true,
                keybindings = {
                    accept = ".", -- Accept current change
                    reject = ",", -- Reject current change
                    next = "n", -- Next diff
                    prev = "p", -- Previous diff
                    accept_all = "ga", -- Accept all remaining changes
                    reject_all = "gr", -- Reject all remaining changes
                },
            },
            feedback = {
                include_parser_feedback = true,
                include_locator_feedback = true,
                include_ui_summary = true,
                ui = {
                    include_session_summary = true,
                    include_final_diff = true,
                    send_diagnostics = true,
                    wait_for_diagnostics = 500,
                    diagnostic_severity = vim.diagnostic.severity.WARN, -- Only show warnings and above by default
                },
            },
        },
    },
    --- Custom function to parse json file (e.g `require'json5'.parse` from `https://github.com/Joakker/lua-json5 to parse json5 syntax for .vscode/mcp.json like files)
    ---@type function | nil
    json_decode = nil,
    ---@type boolean | fun(parsed_params: MCPHub.ParsedParams): boolean | nil | string  Function to determine if a call should be auto-approved
    auto_approve = false,
    auto_start = true, -- Start hub during setup(); set false to defer until :MCPHub or chat opens
    auto_toggle_mcp_servers = true, -- Let LLMs start and stop MCP servers automatically
    use_bundled_binary = false, -- Whether to use bundled mcp-hub binary
    ---@type table | fun(context: MCPHub.JobContext): table Global environment variables available to all MCP servers
    global_env = {}, -- Environment variables that will be available to all MCP servers
    ---@type string?
    cmd = nil, -- will be set based on system if not provided
    ---@type table?
    cmdArgs = nil, -- will be set based on system if not provided
    ---@type LogConfig
    log = {
        level = vim.log.levels.ERROR,
        to_file = false,
        file_path = nil,
        prefix = "MCPHub",
    },
    ---@type MCPHub.UIConfig
    ui = {
        window = {},
        wo = {},
        use_nerd_fonts = true, -- Set to false to replace Nerd Font / codicon glyphs with plain Unicode symbols
        icons = nil, -- Optional table of icon overrides (keys from mcphub.utils.text.icons)
    },
    ---@type MCPHub.Extensions.Config
    extensions = {
        avante = {
            enabled = true,
            make_slash_commands = true,
        },
        copilotchat = {
            enabled = true,
            convert_tools_to_functions = true,
            convert_resources_to_functions = true,
            add_mcp_prefix = false,
        },
    },
    ---@type MCPHub.WorkspaceConfig
    workspace = {
        enabled = false, -- Opt in to reviewing project-specific server definitions
        look_for = { ".mcphub/servers.json", ".vscode/mcp.json", ".cursor/mcp.json" }, -- Files to search for (in order)
        reload_on_dir_changed = true, -- Whether to listen to DirChanged events to reload workspace config
        port_range = { min = 40000, max = 41000 }, -- Port range for workspace hubs
        -- function that determines that returns the port
        --- @type fun(): number | nil
        get_port = nil,
    },
    ---@type MCPHub.BridgeConfig
    bridge = {
        enabled = false, -- Start private Neovim MCP bridge on setup(); also auto-starts on demand via acp_server()
        preset = "acp", -- "acp" (live editor/LSP/edit_file + external servers; hides redundant disk/shell tools) | "full"
        servers = "all", -- "all" (native + external) | "native" | string[] (server allowlist)
        exclude_servers = {}, -- Optional list of server names to hide from bridge clients
        include_tools = nil, -- Optional glob allowlist matched against "<server>__<tool>" or "<tool>"
        exclude_tools = {}, -- Optional glob denylist (e.g., { "neovim__edit_file" })
        approval = "delegate", -- "delegate" (let ACP/CLI client confirm; keep edit_file interactive) | "mcphub"
        startup_wait_ms = 2500, -- Max ms to wait on first list call while hub is still starting
    },
    on_ready = function() end,
    ---@param msg string
    on_error = function(msg) end,
}

---@param opts MCPHub.Config?
---@return MCPHub.Config
function M.setup(opts)
    M.config = vim.tbl_deep_extend("force", defaults, opts or {})
    return M.config
end

return setmetatable(M, {
    __index = function(_, key)
        if key == "setup" then
            return M.setup
        end
        return rawget(rawget(M, "config") or defaults, key)
    end,
})

local NuiLine = require("mcphub.utils.nuiline")
local Text = require("mcphub.utils.text")

local M = {}

-- This is a portable example for clients with an mcpServers map. Never export
-- arbitrary cmdArgs, environment values or the editor's authentication header.
function M.entry(config, port)
    local command, args = "mcp-hub", {}
    if config.install_mode == "bundled" then
        command = vim.fn.exepath("node")
        if command == "" then
            return nil, "Node is needed on the machine running the external client."
        end
        local dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
        table.insert(args, dir .. "/bundled-client.mjs")
    end
    table.insert(args, "--stdio")
    if config.server_url then
        local file = config.remote_client_auth_file
        local uv = vim.uv or vim.loop
        if type(file) ~= "string" or uv.fs_realpath(file) == uv.fs_realpath(config.remote_auth_file) then
            return nil, "Set a separate remote_client_auth_file for the MCP client."
        end
        if not config.server_url:match("^https://[^/]+/?$") then
            return nil, "The external client needs a gateway at the HTTPS origin root."
        end
        local valid, reason =
            require("mcphub.utils.remote").validate({ server_url = config.server_url, remote_auth_file = file })
        if not valid then
            return nil, reason
        end
        vim.list_extend(args, { "--server-url", config.server_url, "--auth-file", file })
    else
        vim.list_extend(args, { "--port", tostring(port) })
    end
    local entry = { command = command, args = args }
    -- Some clients filter the inherited environment. Only pass the directory
    -- the local bridge needs to find the rotated header, never the header itself.
    local state = vim.env.XDG_STATE_HOME
    if not config.server_url and state and state ~= "" and state ~= vim.fn.expand("~/.local/state") then
        entry.env = { XDG_STATE_HOME = state }
    end
    return entry
end

--- Build a Direct Streamable HTTP configuration snippet for remote VM / HTTPS gateway
--- clients (e.g., Codex CLI, VS Code, Cursor connecting without a local `mcp-hub` install).
--- Never embeds live tokens — always uses an explicit placeholder.
---@param config table
---@param port number|string
---@return { type: string, url: string, headers: table<string, string>, is_remote: boolean, local_port: number|string }
function M.http_entry(config, port)
    local is_remote = type(config.server_url) == "string" and config.server_url ~= ""
    local base = is_remote and config.server_url:gsub("/+$", "") or "https://hub.example"
    return {
        type = "streamable-http",
        url = base .. "/mcp",
        headers = {
            Authorization = "Bearer <gateway-client-token>",
        },
        is_remote = is_remote,
        local_port = port,
    }
end

--- Build a legacy Direct SSE configuration snippet for older clients that only speak SSE.
--- Never embeds live tokens — always uses an explicit placeholder.
---@param config table
---@param port number|string
---@return { type: string, url: string, headers: table<string, string>, is_remote: boolean, local_port: number|string }
function M.sse_entry(config, port)
    local entry = M.http_entry(config, port)
    entry.type = "sse"
    return entry
end

--- Build a standard MCP stdio entry for connecting an external/ACP CLI directly to this Neovim's
--- live MCP bridge (exposes Native Lua servers + active MCPHub servers without exposing vim.v.servername).
---@param opts? table
---@return { command: string, args: string[] }|nil entry
---@return string|nil error
function M.bridge_entry(opts)
    return require("mcphub.bridge").client_entry(opts)
end

local function format_stdio_preview(entry, server_key)
    server_key = server_key or "Hub"
    local preview = {
        "{",
        '  "mcpServers": {',
        "    " .. vim.json.encode(server_key) .. ": {",
        '      "command": ' .. vim.json.encode(entry.command) .. ",",
        '      "args": [',
    }
    if entry.env then
        table.insert(preview, #preview, '      "env": ' .. vim.json.encode(entry.env) .. ",")
    end
    for i, arg in ipairs(entry.args) do
        table.insert(preview, "        " .. vim.json.encode(arg) .. (i < #entry.args and "," or ""))
    end
    vim.list_extend(preview, { "      ]", "    }", "  }", "}" })
    return preview, table.concat(preview, "\n")
end

local function format_sse_preview(sse)
    local preview = {
        "{",
        '  "mcpServers": {',
        '    "Hub": {',
        '      "type": ' .. vim.json.encode(sse.type) .. ",",
        '      "url": ' .. vim.json.encode(sse.url) .. ",",
        '      "headers": {',
        '        "Authorization": ' .. vim.json.encode(sse.headers.Authorization),
        "      }",
        "    }",
        "  }",
        "}",
    }
    return preview, table.concat(preview, "\n")
end

function M.show()
    local state = require("mcphub.state")
    local hub = state.hub_instance
    local hub_ready = hub ~= nil and hub:is_ready()

    local entry, reason
    local http_cfg
    if hub_ready then
        entry, reason = M.entry(state.config, hub.port)
        http_cfg = M.http_entry(state.config, hub.port)
    else
        reason = "Connect MCPHub to export hub settings, or press 3 for the live Neovim Bridge."
        http_cfg = M.http_entry(state.config or {}, (state.config and state.config.port) or 37373)
    end

    local bridge_cfg, bridge_err = M.bridge_entry()
    local allow_http_only = hub_ready
        and not entry
        and state.config.server_url
        and not state.config.remote_client_auth_file
        and state.config.server_url:match("^https://[^/]+/?$") ~= nil

    if not hub_ready and not bridge_cfg then
        return vim.notify("Connect MCPHub before exporting settings.", vim.log.levels.WARN)
    end
    if hub_ready and not entry and not allow_http_only and not bridge_cfg then
        return vim.notify(reason, vim.log.levels.WARN)
    end

    local stdio_preview, stdio_json
    if entry then
        stdio_preview, stdio_json = format_stdio_preview(entry, "Hub")
    elseif not hub_ready then
        stdio_preview = {
            "// Hub is not connected yet.",
            "// Run :MCPHub to connect, or press 3 for the live Neovim Bridge",
            "// (Native Lua tools work even without a running mcp-hub daemon).",
        }
        stdio_json = nil
    else
        stdio_preview = {
            "// Set remote_client_auth_file in require('mcphub').setup({...})",
            "// to generate a remote mcp-hub --stdio bridge entry, or use",
            "// Tab 2 (Direct HTTP) for clients like Codex / VS Code / Cursor.",
        }
        stdio_json = nil
    end
    local http_preview, http_json = format_sse_preview(http_cfg)
    local bridge_preview, bridge_json
    if bridge_cfg then
        bridge_preview, bridge_json = format_stdio_preview(bridge_cfg, "mcphub")
    else
        bridge_preview = {
            "// Neovim MCP bridge unavailable: " .. tostring(bridge_err or "unknown error"),
        }
        bridge_json = nil
    end

    local stdio_hint = (entry and entry.command == "mcp-hub") and "The client needs mcp-hub on its PATH."
        or "Keep the bundled plugin installed on this machine."
    if state.current_hub and state.current_hub.is_workspace_mode then
        stdio_hint = stdio_hint .. " This port belongs to the current project."
    end

    local tabs = {
        {
            id = "stdio",
            label = "1 Stdio Bridge",
            json = stdio_json,
            preview = stdio_preview,
            notes = not entry
                    and {
                        reason or "Set a separate remote_client_auth_file to export a remote stdio bridge entry.",
                        "Press <Tab>, 2, or 3 to view Direct HTTP or the live Neovim Bridge.",
                    }
                or (
                    state.config.server_url
                        and {
                            "Recommended when keeping the client token in a private 0600 file instead of app settings.",
                            "Connects to "
                                .. state.config.server_url
                                .. " via mcp-hub --stdio using remote_client_auth_file.",
                            "Only use clients you trust with all tools exposed on this hub. " .. stdio_hint,
                        }
                    or {
                        "Recommended for local clients (VS Code, Cursor, Claude Desktop, Cline) on this machine.",
                        "Automatically reads the rotating local MCP credential (<port>.mcp.header) on each start.",
                        "Only use clients you trust with all tools exposed on this hub. " .. stdio_hint,
                    }
                ),
        },
        {
            id = "http",
            label = "2 Direct HTTP",
            json = http_json,
            preview = http_preview,
            notes = http_cfg.is_remote
                    and {
                        "Use this when the client (e.g. Codex CLI, VS Code, Cursor) speaks Streamable HTTP + headers",
                        "and you do not want to install mcp-hub locally. Legacy SSE clients can use type 'sse' on /mcp.",
                        "Replace <gateway-client-token> with your gateway's MCP client token (never editor token).",
                        "See :help mcphub.nvim-configuration for HTTPS gateway requirements (/mcp and /messages).",
                    }
                or {
                    "For a remote VM or another machine: keep mcp-hub bound to 127.0.0.1:" .. tostring(
                        http_cfg.local_port
                    ) .. " behind an HTTPS",
                    "reverse proxy (Caddy/Nginx) that authenticates clients and injects <port>.mcp.header.",
                    "Point Streamable HTTP clients at https://<your-host>/mcp (legacy SSE clients can set type 'sse').",
                    "Same-machine direct HTTP needs the rotating token in ~/.local/state/mcp-hub/auth/" .. tostring(
                        http_cfg.local_port
                    ) .. ".mcp.header",
                    "(which changes on restart — use Tab 1 Stdio Bridge locally to avoid updating tokens).",
                },
        },
        {
            id = "neovim_bridge",
            label = "3 Neovim Bridge (ACP / Native)",
            json = bridge_json,
            preview = bridge_preview,
            notes = {
                "Connects ACP agents (Codex, Claude Code, Gemini CLI, OpenCode) or terminal CLIs directly to",
                "THIS Neovim session: exposes Native Lua servers (LSP, buffers, edit_file, custom) + active hub servers.",
                "Uses a private 0600 IPC pipe (never exposes vim.v.servername) and follows workspace switches live.",
                "In CodeCompanion v20, ACP adapters auto-attach via extensions.mcphub, or pass require('mcphub').acp_server().",
            },
        },
    }

    local active_tab = entry and 1 or (allow_http_only and 2 or 3)
    local width = math.min(96, math.max(52, vim.o.columns - 4))
    local max_height = math.floor(vim.o.lines * 0.82)
    local height = math.min(math.max(18, 22), max_height)
    if width < 44 or height < 10 then
        return vim.notify("Expand Neovim to view client settings.", vim.log.levels.WARN)
    end

    local bufnr = vim.api.nvim_create_buf(false, true)
    vim.bo[bufnr].modeline = false
    vim.bo[bufnr].undolevels = -1
    vim.bo[bufnr].bufhidden = "wipe"
    vim.bo[bufnr].buftype = "nofile"
    vim.bo[bufnr].swapfile = false

    local ns_id = vim.api.nvim_create_namespace("MCPHubClientConfig")

    local win_opts = {
        relative = "editor",
        width = width,
        height = height,
        row = 1,
        col = math.floor((vim.o.columns - width) / 2),
        focusable = true,
        style = "minimal",
        zindex = 220,
        title = { { " MCPHub · Client settings ", Text.highlights.header_btn } },
        title_pos = "center",
        footer = {
            { " Y Clipboard ", Text.highlights.button_active },
            { " • ", Text.highlights.seamless_border },
            { " N Yank ", Text.highlights.button_inactive },
            { " • ", Text.highlights.seamless_border },
            { " <Tab>/1/2/3 Switch ", Text.highlights.button_inactive },
            { " • ", Text.highlights.seamless_border },
            { " C Close ", Text.highlights.button_inactive },
        },
        footer_pos = "center",
    }
    if vim.fn.exists("+winborder") == 0 or vim.o.winborder == "" or vim.o.winborder == "none" then
        win_opts.border = "rounded"
    end

    local win = vim.api.nvim_open_win(bufnr, true, win_opts)
    vim.wo[win].wrap = true
    vim.wo[win].cursorline = false
    vim.wo[win].conceallevel = 0
    vim.wo[win].foldenable = false

    local function render()
        if not vim.api.nvim_buf_is_valid(bufnr) then
            return
        end
        local tab = tabs[active_tab]
        local tab_items = {}
        for i, item in ipairs(tabs) do
            table.insert(tab_items, { text = item.label, selected = i == active_tab })
        end

        local nui_lines = {
            Text.empty_line(),
            Text.create_tab_bar(tab_items, width),
            Text.divider(width),
        }
        for _, note in ipairs(tab.notes) do
            table.insert(nui_lines, Text.pad_line(note, Text.highlights.text))
        end
        table.insert(nui_lines, Text.empty_line())

        vim.bo[bufnr].modifiable = true
        vim.api.nvim_buf_clear_namespace(bufnr, ns_id, 0, -1)
        vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {})
        for i, line in ipairs(nui_lines) do
            line:render(bufnr, ns_id, i)
        end

        local code_start = #nui_lines
        local padded_preview = {}
        for _, pline in ipairs(tab.preview) do
            table.insert(padded_preview, "  " .. pline)
        end
        vim.api.nvim_buf_set_lines(bufnr, -1, -1, false, padded_preview)
        for idx, pline in ipairs(padded_preview) do
            local start_pos, end_pos = pline:find('^%s*"[^"]+"%s*:')
            if start_pos then
                vim.api.nvim_buf_add_highlight(
                    bufnr,
                    ns_id,
                    Text.highlights.json_property,
                    code_start + idx - 1,
                    start_pos - 1,
                    end_pos - 1
                )
            end
        end
        vim.bo[bufnr].modifiable = false

        local total_lines = vim.api.nvim_buf_line_count(bufnr)
        local target_height = math.min(math.max(12, total_lines + 1), max_height)
        if vim.api.nvim_win_is_valid(win) then
            local cfg = vim.api.nvim_win_get_config(win)
            cfg.height = target_height
            vim.api.nvim_win_set_config(win, cfg)
            vim.api.nvim_win_set_cursor(win, { 1, 0 })
        end
    end

    local closed = false
    local group = vim.api.nvim_create_augroup("MCPHubClientConfig" .. bufnr, { clear = true })
    local function close()
        if closed then
            return
        end
        closed = true
        pcall(vim.api.nvim_del_augroup_by_id, group)
        vim.schedule(function()
            if vim.api.nvim_win_is_valid(win) then
                vim.api.nvim_win_close(win, true)
            end
            if vim.api.nvim_buf_is_valid(bufnr) then
                vim.api.nvim_buf_delete(bufnr, { force = true })
            end
        end)
    end

    local function copy_active(to_clipboard)
        local json = tabs[active_tab].json
        if not json then
            vim.notify("No JSON snippet on this tab. Switch tabs with <Tab> or 2.", vim.log.levels.WARN)
            return
        end
        local register = to_clipboard and "+" or '"'
        if to_clipboard and vim.fn.has("clipboard") == 0 then
            vim.notify("Clipboard unavailable. Use N to yank in Neovim.", vim.log.levels.WARN)
            return
        end
        vim.fn.setreg(register, json)
        close()
        vim.schedule(function()
            vim.api.nvim_echo(
                { { to_clipboard and "Copied client settings." or "Yanked client settings." } },
                false,
                {}
            )
        end)
    end

    local function set_tab(idx)
        active_tab = ((idx - 1) % #tabs) + 1
        render()
    end

    local keymaps = {
        ["y"] = function()
            copy_active(true)
        end,
        ["Y"] = function()
            copy_active(true)
        end,
        ["n"] = function()
            copy_active(false)
        end,
        ["N"] = function()
            copy_active(false)
        end,
        ["<Tab>"] = function()
            set_tab(active_tab + 1)
        end,
        ["<S-Tab>"] = function()
            set_tab(active_tab - 1)
        end,
        ["h"] = function()
            set_tab(active_tab - 1)
        end,
        ["l"] = function()
            set_tab(active_tab + 1)
        end,
        ["<Left>"] = function()
            set_tab(active_tab - 1)
        end,
        ["<Right>"] = function()
            set_tab(active_tab + 1)
        end,
        ["1"] = function()
            set_tab(1)
        end,
        ["2"] = function()
            set_tab(2)
        end,
        ["3"] = function()
            set_tab(3)
        end,
        ["c"] = close,
        ["C"] = close,
        ["q"] = close,
        ["<Esc>"] = close,
        ["j"] = "gj",
        ["k"] = "gk",
    }
    for key, handler in pairs(keymaps) do
        vim.keymap.set("n", key, handler, { buffer = bufnr, nowait = true, silent = true })
    end

    vim.api.nvim_create_autocmd({ "WinClosed", "BufWipeout" }, {
        buffer = bufnr,
        group = group,
        once = true,
        callback = close,
    })

    render()
    vim.cmd("stopinsert")
end

return M

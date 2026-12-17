---@brief [[
--- Help view for MCPHub UI
--- Shows plugin quick reference, workspace/security guide, remote/external client guide,
--- troubleshooting, and changelog
---@brief ]]
local Text = require("mcphub.utils.text")
local View = require("mcphub.ui.views.base")

---@class HelpView:View
---@field active_tab string Currently active tab
local HelpView = setmetatable({}, {
    __index = View,
})
HelpView.__index = HelpView

function HelpView:new(ui)
    ---@class View
    local instance = View:new(ui, "help")
    instance.tabs = {
        { id = "overview", text = "1 Overview" },
        { id = "security", text = "2 Security" },
        { id = "remote", text = "3 Remote" },
        { id = "troubleshooting", text = "4 Troubleshooting" },
        { id = "changelog", text = "5 Changelog" },
    }
    instance.active_tab = instance.tabs[1].id
    instance = setmetatable(instance, HelpView)
    return instance
end

---@param tab_id string
function HelpView:select_tab(tab_id)
    for _, tab in ipairs(self.tabs) do
        if tab.id == tab_id then
            self.active_tab = tab.id
            self:draw()
            if self.ui.window and vim.api.nvim_win_is_valid(self.ui.window) then
                local line_count = vim.api.nvim_buf_line_count(self.ui.buffer)
                local target = math.min(self:get_initial_cursor_position(), math.max(1, line_count))
                pcall(vim.api.nvim_win_call, self.ui.window, function()
                    vim.fn.winrestview({ topline = 1, lnum = target, col = 0 })
                end)
            end
            return
        end
    end
end

function HelpView:cycle_tab()
    for i, tab in ipairs(self.tabs) do
        if tab.id == self.active_tab then
            local next_tab = self.tabs[i + 1] or self.tabs[1]
            self:select_tab(next_tab.id)
            return
        end
    end
end

function HelpView:cycle_tab_reverse()
    for i, tab in ipairs(self.tabs) do
        if tab.id == self.active_tab then
            local prev_tab = self.tabs[i - 1] or self.tabs[#self.tabs]
            self:select_tab(prev_tab.id)
            return
        end
    end
end

function HelpView:render_tabs()
    local tabs = vim.tbl_map(function(tab)
        return {
            text = tab.text,
            selected = self.active_tab == tab.id,
        }
    end, self.tabs)
    return Text.create_tab_bar(tabs, self:get_width())
end

function HelpView:get_initial_cursor_position()
    -- Position after header + tab bar
    local lines = self:render_header()
    return #lines + 2
end

function HelpView:before_enter()
    View.before_enter(self)

    self.keymaps = {
        ["<Tab>"] = {
            action = function()
                self:cycle_tab()
            end,
            desc = "Next tab",
        },
        ["<S-Tab>"] = {
            action = function()
                self:cycle_tab_reverse()
            end,
            desc = "Previous tab",
        },
    }

    self:add_keymap_alias("l", "<Tab>")
    self:add_keymap_alias("h", "<S-Tab>")
    for i, tab in ipairs(self.tabs) do
        self:add_keymap(tostring(i), function()
            self:select_tab(tab.id)
        end, "Switch to " .. tab.text, true)
    end
end

local OVERVIEW_CONTENT = [[
# MCPHub Quick Reference

MCPHub pairs **mcphub.nvim 7.1.0** with **mcp-hub 5.1.0** to manage, test, and share Model Context Protocol (MCP) servers inside Neovim and with external clients.

> Press `<Tab>` / `<S-Tab>`, `h` / `l`, or `1`–`5` to switch Help tabs. Run `:help mcphub.nvim` for full vimdoc.

## Commands

- `:MCPHub` — Open or toggle the interactive MCPHub UI
- `:MCPHubClientConfig` — Copy Stdio Bridge or Direct Streamable HTTP config for external MCP clients
- `:MCPHubForgetWorkspace` — Clear a remembered Allow/Deny workspace review decision
- `:checkhealth mcphub` — Verify install mode (`bundled`/`global`/`custom`), Node >= 22, and auth health
- `:help mcphub.nvim` — Open built-in vimdoc (`:help mcphub.nvim-workspaces`, `:help mcphub.nvim-configuration`)

## Keybindings

### Global (any view)
- `H` Hub  ·  `M` Marketplace  ·  `C` Config  ·  `L` Logs  ·  `?` Help
- `r` Refresh capabilities  ·  `R` Restart hub  ·  `q` Close window

### Hub (`H`)
- `l` / `<CR>` Expand or test tool/resource/prompt  ·  `h` Collapse
- `t` Toggle server (session-scoped for reviewed project servers)
- `a` Toggle auto-approve on server  ·  `ga` Global auto-approve
- `e` Edit config file  ·  `A` Add server  ·  `d` Delete server  ·  `gd` Preview prompt
- `gc` Switch active workspace directory

### Marketplace (`M`)
- `/` Live as-you-type search (`<CR>` apply, `<Esc>` / `<C-c>` cancel)
- `s` Sort (`stars`, `newest`, `name`)  ·  `c` Filter by category  ·  `<Esc>` Clear filters
- `l` / `<CR>` View server details & install (`h`/`l`/`<Tab>` switch install method)

### Logs (`L`)
- `<Tab>` / `<S-Tab>` or `1`–`3` Switch tabs (`1 Hub Logs`, `2 Plugin Logs`, `3 Issues`)
- `f` Cycle level (`Info+`, `All (Debug)`, `Warn+`, `Errors`)  ·  `/` Live filter  ·  `o` Newest/Oldest
- `l` / `<CR>` Expand entry JSON details  ·  `y` Copy entry  ·  `e` Open log file  ·  `x` Clear tab

## Chat Plugin Integration

- **CodeCompanion (v18 / v19 / v20):** Tools via `@{mcp}` or `@{server}`, resources via `#{mcp:server:name}`, prompts via `/mcp:prompt`
- **Avante:** Exposes `use_mcp_tool` and `access_mcp_resource` automatically when enabled
- **CopilotChat:** Registers enabled MCP tools and resources into chat context
- **Native Lua Servers:** Create custom Neovim-native MCP servers directly from **Auto-create Server** in the Hub (`H`) view

## Community & Support

- [Documentation](https://ravitemer.github.io/mcphub.nvim/) · [Discord](https://discord.gg/NTqfxXsNuN) · [Discussions](https://github.com/ravitemer/mcphub.nvim/discussions)
- [GitHub Issues](https://github.com/ravitemer/mcphub.nvim/issues) · [Security Policy](https://github.com/ravitemer/mcphub.nvim/blob/main/SECURITY.md)
- Support development: [GitHub Sponsors](https://github.com/sponsors/ravitemer) · [Buy me a coffee](https://www.buymeacoffee.com/ravitemer)
]]

local SECURITY_CONTENT = [[
# Workspaces & Security (7.1.0 / 5.1.0)

## Paired Local Authentication

- `mcp-hub 5.x` binds strictly to loopback (`127.0.0.1`) and requires per-session bearer credentials generated at startup.
- Editor management APIs (`/api/*`) and external MCP endpoints (`/mcp`, legacy `/messages`) use **separate credential roles**.
- Token files, `oauth-storage.json`, `workspaces.json`, and debug logs are created with `0600` permissions and redact bearer tokens and OAuth secrets automatically.
- The global hub process runs with its working directory isolated to `stdpath("state")/mcphub/global` (`0700`) so untrusted repositories cannot hijack `node_modules` while `${CWD}` still resolves to your active project.

## Opt-In Project Workspaces

- Automatic discovery of project `.mcphub/servers.json` files is **disabled by default**.
- Opt in explicitly in `setup()`:

```lua
require("mcphub").setup({
    workspace = {
        enabled = true,
    },
})
```

- When enabled, MCPHub opens a read-only review popup before loading any new or modified project config:
  - `Skip` (default) — Load global servers only for this session without saving a decision
  - `Allow` — Remember approval for this exact file path and SHA-256 hash
  - `Deny` — Remember refusal for this exact file path and SHA-256 hash
- If `.mcphub/servers.json` changes on disk (e.g. after `git checkout`), the hash no longer matches and MCPHub prompts for review again.

## Why Reviewed Project Files Are Read-Only

- Approved project configs are pinned by SHA-256 (`MCP_HUB_WORKSPACE_SHA256`) so neither the hub nor UI edits can silently alter reviewed commands.
- **Session toggle (`t`):** Pressing `t` on a reviewed project server starts or stops it cleanly for the **current session** without touching `.mcphub/servers.json` (and stays preserved when you toggle global servers until hub restart `R`).
- **Persisting edits:** To change or permanently enable/disable a project server, press `C` to open the Config view, then press `e` to edit `.mcphub/servers.json`, save the file, and press `R` to restart and review the updated hash.
- **Resetting trust:** Run `:MCPHubForgetWorkspace` to forget a remembered Allow or Deny decision. Press `gc` in Hub (`H`) to switch workspace directories.
]]

local REMOTE_CONTENT = [[
# External Clients & Remote Hubs

Run `:MCPHubClientConfig` at any time to open the 2-tab client configuration popup (`<Tab>` / `1` / `2` to switch tabs, `Y` to copy to clipboard, `N` to yank).

## 1. Local Clients — Stdio Bridge (Recommended Same-Machine)

- Share your running Neovim hub with Claude Desktop, Cursor, VS Code, MCP Inspector, or `mcporter` via **Tab 1: Stdio Bridge**.
- Uses `mcp-hub --stdio` pointing at your local hub's rotating `<port>.mcp.header` file (`0600`).
- Because the bridge reads the header file dynamically, restarting Neovim or the hub never requires re-copying tokens.

## 2. Remote VM / Codex / VS Code — Direct HTTP (No Local `mcp-hub`)

- When `mcp-hub` runs on a **remote VM or server** and you want another client (like Codex CLI, VS Code, or Cursor) to connect without installing `mcp-hub` locally, use **Tab 2: Direct HTTP** in `:MCPHubClientConfig`.
- `/mcp` natively speaks **MCP Streamable HTTP** (`POST`/`GET`/`DELETE /mcp`) and remains backwards-compatible with legacy **SSE** (`GET /mcp` + `POST /messages`).
- Put `mcp-hub` on `127.0.0.1` behind a TLS reverse proxy (such as Caddy or Nginx) that:
  - Terminates HTTPS and rejects untrusted browser `Origin` headers
  - Protects `/api/*` with your editor management token
  - Protects `/mcp` (and legacy `/messages`) with a separate MCP client bearer token
- Never bind `mcp-hub` directly to `0.0.0.0` or expose an unauthenticated port on the network.

```json
{
  "mcpServers": {
    "mcphub": {
      "type": "streamable-http",
      "url": "https://your-gateway.example/mcp",
      "headers": {
        "Authorization": "Bearer <gateway-client-token>"
      }
    }
  }
}
```

## 3. Connecting Neovim to a Remote Hub

- Configure `server_url` and an auth file (or header) in `setup()`:

```lua
require("mcphub").setup({
    server_url = "https://your-gateway.example",
    remote_auth_file = vim.fn.expand("~/.config/mcphub/remote.header"),
    -- Optional separate token file for external clients via :MCPHubClientConfig
    remote_client_auth_file = vim.fn.expand("~/.config/mcphub/remote-client.header"),
})
```

- Existing local hubs connecting outward to remote MCP servers (e.g. GitHub, Notion, Linear) do **not** need a gateway — just configure their URL in `servers.json` as usual.
- See `:help mcphub.nvim-configuration` for full remote & gateway options.
]]

function HelpView:render()
    -- Get base header
    local lines = self:render_header(false)

    -- Add tab bar
    table.insert(lines, self:render_tabs())
    table.insert(lines, Text.empty_line())

    -- Get prompt utils for accessing documentation
    local prompt_utils = require("mcphub.utils.prompt")

    -- Render content based on active tab
    if self.active_tab == "overview" then
        vim.list_extend(lines, Text.render_markdown(OVERVIEW_CONTENT))
    elseif self.active_tab == "security" then
        vim.list_extend(lines, Text.render_markdown(SECURITY_CONTENT))
    elseif self.active_tab == "remote" then
        vim.list_extend(lines, Text.render_markdown(REMOTE_CONTENT))
    elseif self.active_tab == "troubleshooting" then
        local troubleshooting_content = prompt_utils.get_troubleshooting_guide()
        if troubleshooting_content then
            vim.list_extend(lines, Text.render_markdown(troubleshooting_content))
        else
            table.insert(lines, Text.pad_line("Troubleshooting guide not found", Text.highlights.error))
        end
    else -- changelog
        local changelog = prompt_utils.get_plugin_changelog()
        if changelog then
            vim.list_extend(lines, Text.render_markdown(changelog))
        else
            table.insert(lines, Text.pad_line("Changelog not found", Text.highlights.error))
        end
    end

    return lines
end

return HelpView

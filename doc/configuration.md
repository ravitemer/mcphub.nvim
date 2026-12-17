# Configuration

Please read the [getting started](/index) guide before reading this.

## Default Configuration

All options are optional with sensible defaults. See below for each option in detail.

```lua
{
    "ravitemer/mcphub.nvim",
    -- This example assumes the matching global mcp-hub package is already installed.
    config = function()
        require("mcphub").setup({
            --- `mcp-hub` binary related options-------------------
            config = vim.fn.expand("~/.config/mcphub/servers.json"), -- Absolute path to MCP Servers config file (will create if not exists)
            port = 37373, -- The port `mcp-hub` server listens to
            server_url = nil, -- Optional HTTPS URL of a separately managed remote hub
            remote_auth_file = nil, -- Private gateway auth header file for editor requests
            remote_client_auth_file = nil, -- Optional separate gateway auth header file for external clients
            shutdown_delay = 5 * 60 * 1000, -- Delay in ms before shutting down the server when last instance closes (default: 5 minutes)
            use_bundled_binary = false, -- Use local `mcp-hub` binary (set this to true when using build = "bundled_build.lua")
            mcp_request_timeout = 60000, -- Max time allowed for a MCP tool or resource to execute in milliseconds, set longer for long running tasks
            global_env = {}, -- Global environment variables available to all MCP servers (can be a table or a function returning a table)
            workspace = {
                enabled = false, -- Opt in to discovering project files
                look_for = { ".mcphub/servers.json", ".vscode/mcp.json", ".cursor/mcp.json" }, -- Files to look for when detecting project boundaries (VS Code format supported)
                reload_on_dir_changed = true, -- Automatically switch hubs on DirChanged event
                port_range = { min = 40000, max = 41000 }, -- Port range for generating unique workspace ports
                get_port = nil, -- Optional function returning custom port number. Called when generating ports to allow custom port assignment logic
            },
            bridge = {
                enabled = false, -- Start private Neovim MCP bridge on setup(); also starts automatically on demand via acp_server() or :MCPHubClientConfig Tab 3
                preset = "acp", -- "acp" (live editor/LSP/edit_file + external servers; hides redundant disk/shell tools) | "full"
                servers = "all", -- "all" (native + external) | "native" | string[] (server allowlist)
                exclude_servers = {}, -- Optional server names to hide from bridge clients
                include_tools = nil, -- Optional glob allowlist matched against "<server>__<tool>" or "<tool>"
                exclude_tools = {}, -- Optional glob denylist (e.g., { "neovim__edit_file" })
                approval = "delegate", -- "delegate" (let ACP/CLI client confirm; keep edit_file interactive) | "mcphub"
                startup_wait_ms = 2500, -- Max ms to wait on first list call while hub is still starting
            },

            ---Chat-plugin related options-----------------
            auto_approve = false, -- Auto approve mcp tool calls
            auto_start = true, -- Start hub on setup(); set false to defer until :MCPHub or chat opens
            auto_toggle_mcp_servers = true, -- Let LLMs start and stop MCP servers automatically
            extensions = {
                avante = {
                    enabled = true,
                    make_slash_commands = true, -- make /slash commands from MCP server prompts
                },
                copilotchat = {
                    enabled = true,
                    convert_tools_to_functions = true,
                    convert_resources_to_functions = true,
                    add_mcp_prefix = false,
                },
            },

            --- Plugin specific options-------------------
            native_servers = {}, -- add your custom lua native servers here
            builtin_tools = {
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
                            accept = ".",
                            reject = ",",
                            next = "n",
                            prev = "p",
                            accept_all = "ga",
                            reject_all = "gr",
                        },
                    },
                },
            },
            ui = {
                window = {
                    width = 0.8, -- 0-1 (ratio); "50%" (percentage); 50 (raw number)
                    height = 0.8, -- 0-1 (ratio); "50%" (percentage); 50 (raw number)
                    align = "center", -- "center", "top-left", "top-right", "bottom-left", "bottom-right", "top", "bottom", "left", "right"
                    relative = "editor",
                    zindex = 50,
                    border = nil, -- When nil, uses vim.o.winborder (or "rounded" when unset)
                },
                wo = {}, -- window-scoped options (vim.wo), e.g. { winhl = "Normal:MCPHubNormal,FloatBorder:MCPHubBorder" }
                use_nerd_fonts = true, -- Set to false to use plain Unicode/ASCII fallback icons
                icons = nil, -- Optional table overriding individual icons
            },
            json_decode = nil, -- Custom JSON parser function (e.g., require('json5').parse for JSON5 support)
            on_ready = function(hub)
                -- Called when hub is ready
            end,
            on_error = function(err)
                -- Called on errors
            end,
            log = {
                level = vim.log.levels.ERROR,
                to_file = false,
                file_path = nil,
                prefix = "MCPHub",
            },
        })
    end
}
```

## Binary `mcp-hub` Options

On calling `require("mcphub").setup()`, MCPHub.nvim starts the `mcp-hub` process with the given arguments. Internally the default command looks something like:

```bash
mcp-hub --config ~/.config/mcphub/servers.json --port 37373 --auto-shutdown --shutdown-delay 300000 --watch
```

We can configure how the `mcp-hub` process starts and stops as follows:


### config

Default: `~/.config/mcphub/servers.json`

Absolute path to the MCP Servers configuration file. The plugin will create this file if it doesn't exist. See [servers.json](/mcp/servers_json) page to see how `servers.json` should look like, how to safely add it to source control and more


### port

Default: `37373`

The port number that the `mcp-hub`'s express server should listen on. MCPHub.nvim sends curl requests to `http://localhost:37373/` endpoint to manage MCP servers. We first check if `mcp-hub` is already running before trying to start a new one. 

### server_url

Default is `nil`. Leave it unset to run a local hub, including when your `servers.json` contains remote MCP servers.

Set this only for a separately operated hub behind a trusted HTTPS gateway. If you previously used an HTTP URL, set up the gateway before switching. The plugin will stop on connection failure. It never starts a replacement local hub in this mode.

```lua
require("mcphub").setup({
    server_url = "https://hub.example",
    remote_auth_file = vim.fn.expand("~/.config/mcphub/gateway-editor.header"),
    -- Optional, only for :MCPHubClientConfig
    remote_client_auth_file = vim.fn.expand("~/.config/mcphub/gateway-client.header"),
})
```

Use a trusted certificate and a URL without embedded credentials, query parameters or fragments. Redirects are disabled. External clients need the gateway at the HTTPS origin root. Check `:checkhealth mcphub` after connecting. Neovim needs `curl`. The plugin skips local CLI startup, workspace detection and local server file edits. Manage configuration on the host. You can use tools and start or stop remote servers from the UI. Restart in Neovim reconnects the editor. The operator controls the service lifecycle.

### remote_auth_file

Use an absolute path to a private, user-owned, single-line file (0600 on Unix). Its contents are `Authorization: Bearer <gateway-editor-token>`. Obtain the token from the gateway operator. Keep it out of shared settings and version control. Never forward a local hub credential to a remote host.

### remote_client_auth_file

Optional separate file in the same format for the external MCP client role. Use a different token. The generated client settings include the file path only. A stdio client needs a matching CLI on the machine running the client.

### Gateway requirements

The operator keeps the hub listening on loopback (`127.0.0.1`) behind an authenticated HTTPS gateway (such as Caddy or Nginx). Authorize editor requests for `/api/*` and MCP clients only for `/mcp` (`POST`, `GET`, `DELETE`) and legacy `POST /messages`. Reject unexpected origins. Replace incoming credentials with the corresponding current private header on the host (`<port>.header` for editors and `<port>.mcp.header` for clients in the hub's state directory under `mcp-hub/auth`). Set the upstream `Host` to the loopback address and port. Preserve query strings and stream events without buffering. Refresh the upstream credentials on hub restart. Keep secrets out of logs. The gateway is separately administered. Only grant access to people and apps you trust with those capabilities.

Remote clients on another machine (such as Codex CLI, VS Code, or Cursor) can connect either via **Direct Streamable HTTP** (`https://<your-gateway>/mcp` with `Authorization: Bearer <gateway-client-token>`, no local `mcp-hub` install required — legacy SSE clients can also use `"type": "sse"` on the same URL) or via the **Stdio Bridge** (`mcp-hub --stdio --server-url https://<your-gateway> --auth-file <path>`). Run `:MCPHubClientConfig` and press `<Tab>` to switch between both ready-to-copy snippets.

### shutdown_delay

Default: `5 * 60 * 1000` (5 minutes)

Time in milliseconds to wait before shutting down the `mcp-hub` server when the last Neovim instance closes. By default, the `mcp-hub` server stays up for 5 minutes after exiting Neovim. On re-entering, MCPHub.nvim checks for the running server and reconnects to it so your MCP servers stay readily available. You can set a longer duration to keep `mcp-hub` running between sessions.

<p>
<video src="https://github.com/user-attachments/assets/c3a93e22-0e0a-46ca-96c1-d060076abd59" controls> </video>
</p>

### use_bundled_binary

Default: `false`

Uses local `mcp-hub` binary. Enable this when using `build = "bundled_build.lua"` in your plugin configuration.


### mcp_request_timeout

Default: `60000` (1 minute)

Maximum time allowed for a MCP tool or resource or prompt to execute in milliseconds. If exceeded, an McpError with code `RequestTimeout` will be raised. Set longer if you have longer running tools. 

### cmd, cmdArgs

Default: `nil`

With no overrides, MCPHub uses the global `mcp-hub` on your PATH or the verified local installation if `use_bundled_binary = true`. The bundled path can change after an upgrade. Let the plugin resolve it. Run `:checkhealth mcphub` to inspect the selection.

To use a development checkout, specify `cmd` and `cmdArgs` as separate arguments. The same command runs for the version check and startup.

```lua
require("mcphub").setup({
    cmd = "node",
    cmdArgs = {"/path/to/mcp-hub/src/utils/cli.js"},
})
```

See [Contributing](https://github.com/ravitemer/mcphub.nvim/blob/main/CONTRIBUTING.md) guide for detailed development setup.


### global_env

Default: `{}`

The `global_env` option lets you inject environment variables into all MCP servers started by MCPHub. This is useful for secrets, tokens, or session variables (like `DBUS_SESSION_BUS_ADDRESS`) that should be available to every server process.

You can use either a table or a function that returns a table. The function receives the job context (workspace info, port, config files, etc).

#### Table Example

```lua
require("mcphub").setup({
    global_env = {
        -- Array-style: uses os.getenv("VAR")
        "DBUS_SESSION_BUS_ADDRESS",
        -- Hash-style: explicit value
        PROJECT_ROOT = vim.fn.getcwd(),
        CUSTOM_VAR = "custom_value",
    }
})
```

#### Function Example

```lua
require("mcphub").setup({
    global_env = function(context)
        local env = {
            "DBUS_SESSION_BUS_ADDRESS",
        }
        -- Add context-aware variables
        if context.is_workspace_mode then
            env.WORKSPACE_ROOT = context.workspace_root
            env.WORKSPACE_PORT = tostring(context.port)
        end
        env.CONFIG_FILES = table.concat(context.config_files, ":")
        return env
    end
})
```

**Notes:**
- Array-style entries (`"VAR"`) will use the value from `os.getenv("VAR")`.
- Hash-style entries (`KEY = "value"`) use the explicit value.
- The function receives a context table with fields like `port`, `cwd`, `config_files`, `is_workspace_mode`, and `workspace_root`.

### workspace

Default:
```lua
{
    workspace = {
        enabled = false,
        look_for = { ".mcphub/servers.json", ".vscode/mcp.json", ".cursor/mcp.json" },
        reload_on_dir_changed = true,
        port_range = { min = 40000, max = 41000 },
        get_port = nil,
    }
}
```

Project discovery is off by default. To keep using project files, set `workspace.enabled = true` in your existing setup. MCPHub shows the full file in its review popup before loading a new or changed version. Without approval, only the global configuration applies. See [Workspaces](/workspace) for the upgrade steps.

- **`enabled`**: Master switch for workspace functionality
- **`look_for`**: Files to search for when detecting project boundaries  
- **`reload_on_dir_changed`**: Auto-switch hubs on directory change
- **`port_range`**: Port range for generating unique workspace ports
- **`get_port`**: Optional function returning custom port number. Called when generating ports to allow custom port assignment logic

Omit `get_port` to keep automatic allocation. If you supply it, return a distinct port number for each workspace.

See [Workspace Guide](/workspace) for detailed usage examples.

### bridge

Default:
```lua
{
    bridge = {
        enabled = false,
        preset = "acp",
        servers = "all",
        exclude_servers = {},
        include_tools = nil,
        exclude_tools = {},
        approval = "delegate",
        startup_wait_ms = 2500,
    },
}
```

Configures the zero-dependency per-Neovim private IPC MCP bridge (`0600` Unix socket / Windows named pipe) used by **ACP agents** (`codex`, `claude_code`, `gemini_cli`, `opencode`) and standalone CLI clients via `:MCPHubClientConfig` Tab 3:

- **`enabled`**: Start the bridge eagerly during `setup()`. Leave `false` (default) to start lazily on demand when an ACP chat opens, `require("mcphub").acp_server()` is called, or `:MCPHubClientConfig` opens.
- **`preset`**:
  - `"acp"` (default) — exposes live Neovim superpowers (`get_editor_state`, `get_buffer`, `get_diagnostics`, `lsp_query`, `open_location`, `edit_file`), `mcphub` tools, custom native Lua servers, and all connected external `servers.json` servers while hiding redundant disk/shell tools (`execute_lua`, `execute_command`, `read_file`, `read_multiple_files`, `write_file`, `find_files`, `list_directory`, `move_item`, `delete_items`).
  - `"full"` — exposes every enabled tool from all included servers.
- **`servers`**: `"all"` (native + external), `"native"` (only Lua native servers, no `mcp-hub` daemon required), or an explicit array of server names (e.g., `{ "neovim", "github" }`).
- **`exclude_servers`**: Array of server names to hide from bridge clients.
- **`include_tools` / `exclude_tools`**: Optional `*`/`?` glob lists matched against both `<server>__<tool>` and `<tool>` (applied on top of `servers.json`'s `enabled_tools`/`disabled_tools`).
- **`approval`**:
  - `"delegate"` (default) — lets the calling ACP/CLI client handle standard tool confirmations (no double-prompting), keeps interactive diff tools (`edit_file`) interactive in Neovim unless auto-approved, and still honors custom `auto_approve` error denials.
  - `"mcphub"` — shows `mcphub.nvim`'s own confirmation popup and evaluates `autoApprove` / `ga` on every bridge tool call.
- **`startup_wait_ms`**: Maximum milliseconds to wait (non-blocking) on the first `tools/list` / `resources/list` / `prompts/list` if `mcp-hub` is still starting; falls back cleanly to live Native Lua servers if the hub is unavailable.

See the [ACP & Neovim Bridge Guide](/extensions/acp) for full setup examples.

## Chat-Plugin Related Options

### auto_start

Default: `true`

Controls whether `require("mcphub").setup()` starts the `mcp-hub` backend immediately or defers startup until you actually need it.

Set `auto_start = false` if you want zero background processes (and no `${cmd: ...}` secret-manager prompts) until you open `:MCPHub` or open a CodeCompanion chat buffer:

```lua
require("mcphub").setup({
    auto_start = false,
})
```

When `auto_start = false`, `DirChanged` workspace switches are also deferred until the hub has been started.

### auto_approve

Default: `false`

By default when the LLM calls a tool or resource on a MCP server, we show a confirmation window like below.

![Image](https://github.com/user-attachments/assets/201a5804-99b6-4284-9351-348899e62467)

#### Boolean Auto-Approval

Set it to `true` to automatically approve all MCP tool calls without user confirmation:

```lua
require("mcphub").setup({
    auto_approve = true, -- Auto approve all MCP tool calls
})
```

This also sets `vim.g.mcphub_auto_approve` variable to `true`. You can toggle this option in the MCP Hub UI with `ga` keymap. You can see the current auto approval status in the Hub UI.

![Image](https://github.com/user-attachments/assets/64708065-3428-4eb3-82a5-e32d2d1f98c6)

#### Function-Based Auto-Approval

For maximum control, provide a function that decides approval based on the specific tool call:

```lua
require("mcphub").setup({
    auto_approve = function(params)
        -- Auto-approve GitHub issue reading
        if params.server_name == "github" and params.tool_name == "get_issue" then
            return true -- Auto approve
        end
        
        -- Block access to private repos
        if params.arguments.repo == "private" then
            return "You can't access my private repo" -- Error message
        end
        
        -- Auto-approve safe file operations in current project
        if params.tool_name == "read_file" then
            local path = params.arguments.path or ""
            if path:match("^" .. vim.fn.getcwd()) then
                return true -- Auto approve
            end
        end
        
        -- Check if tool is configured for auto-approval in servers.json
        if params.is_auto_approved_in_server then
            return true -- Respect servers.json configuration
        end
        
        return false -- Show confirmation prompt
    end,
})
```

**Parameters available in the function:**
- `params.server_name` - Name of the MCP server
- `params.tool_name` - Name of the tool being called (nil for resources)
- `params.arguments` - Table of arguments passed to the tool
- `params.action` - Either "use_mcp_tool" or "access_mcp_resource"
- `params.uri` - Resource URI (for resource access)
- `params.is_auto_approved_in_server` - Boolean indicating if tool is configured for auto-approval in servers.json

**Return values:**
- `true` - Auto-approve the call
- `false` - Show confirmation prompt
- `string` - Deny with error message
- `nil` - Show confirmation prompt (same as false)

**Events:** When the confirmation window is shown, MCPHub fires `MCPHubApprovalWindowOpened` and `MCPHubApprovalWindowClosed` events that can be used for sound notifications or other integrations.

#### Server-Level Auto-Approval

For fine-grained control per server or tool, configure auto-approval using the `autoApprove` field in your `servers.json`. You can also toggle auto-approval from the Hub UI using the `a` keymap on individual servers or tools. See [servers.json configuration](/mcp/servers_json#auto-approval-configuration) for detailed examples and configuration options.

#### Auto-Approval Priority

The system checks auto-approval in this order:
1. **Function**: Custom `auto_approve` function (if provided). Its return value (`true`, `false`, or an error string) is authoritative — `servers.json` `autoApprove` will not override a custom function unless the function itself returns `params.is_auto_approved_in_server`.
2. **Global toggle / boolean**: `vim.g.mcphub_auto_approve` (toggled with `ga` in the Hub UI) or boolean `auto_approve`.
3. **Server-specific**: `autoApprove` field in server config.
4. **Default**: Show confirmation dialog.

### auto_toggle_mcp_servers

Default: `true`

Allow LLMs to automatically start and stop MCP servers as needed. Disable to require manual server management. The following demo shows avante auto starting a disabled MCP server to acheive it's objective. See [discussion](https://github.com/ravitemer/mcphub.nvim/discussions/88) for details.

<p>
<video src="https://github.com/user-attachments/assets/2e05344f-0bb1-4999-810b-445ec37aa66f" controls></video>
</p>


### extensions

Default:

```lua
{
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
    }
}
```

[Avante](https://github.com/yetone/avante.nvim) integration options:
- `enabled`: Enable Avante integration
- `make_slash_commands`: Convert MCP server prompts to slash commands in Avante chat
- Please visit [Avante](/extensions/avante) for full integration documentation

[CopilotChat](https://github.com/CopilotC-Nvim/CopilotChat.nvim) integration options:
- `enabled`: Enable CopilotChat integration
- `convert_tools_to_functions`: Register MCP tools as CopilotChat functions
- `convert_resources_to_functions`: Register MCP resources as CopilotChat functions
- `add_mcp_prefix`: Prefix generated function names with `mcp_`
- Please visit [CopilotChat](/extensions/copilotchat) for full integration documentation

Also see [CodeCompanion](/extensions/codecompanion) (configured via CodeCompanion's `extensions` table) and [Lualine](/extensions/lualine) for detailed setup guides.



## Plugin Options

### native_servers

Default: `{}`

Define custom Lua native MCP servers that run directly in Neovim without external processes. Each server can provide tools, resources, and prompts. Please see [native servers guide](/mcp/native/index) to create MCP Servers in lua.

### builtin_tools

Default:

```lua
{
    builtin_tools = {
        edit_file = {
        },
    },
}
```

Configuration options for MCPHub's builtin tools like `edit_file` tool. View complete [Builtin Tools Documentation](/mcp/builtin/neovim) for all available tools and their configuration options.

### ui

Default:

```lua
{
    ui = {
        window = {
            width = 0.8, -- 0-1 (ratio); "50%" (percentage); 50 (raw number)
            height = 0.8, -- 0-1 (ratio); "50%" (percentage); 50 (raw number)
            align = "center", -- "center", "top-left", "top-right", "bottom-left", "bottom-right", "top", "bottom", "left", "right"
            border = nil, -- When nil, uses vim.o.winborder. Can be set to "none", "single", "double", "rounded", "solid", "shadow" to override
            relative = "editor",
            zindex = 50,
        },
        wo = {}, -- window-scoped options (vim.wo), e.g. { winhl = "Normal:MCPHubNormal,FloatBorder:MCPHubBorder" }
        use_nerd_fonts = true, -- Set to false to use standard Unicode/ASCII symbols instead of Nerd Font glyphs
        icons = nil, -- Optional table overriding individual icons (keys from mcphub.utils.text.icons)
    },
}
```

Controls the appearance and behavior of the MCPHub UI window:

- `width`: Window width (0-1 for ratio, "50%" for percentage, or raw number)
- `height`: Window height (same format as width)
- `align`: Window alignment position. Options:
  - `"center"`: Center the window (default)
  - `"top-left"`, `"top-right"`, `"bottom-left"`, `"bottom-right"`: Corner positions
  - `"top"`, `"bottom"`: Top/bottom edge, centered horizontally
  - `"left"`, `"right"`: Left/right edge, centered vertically
- `relative`: Window placement relative to ("editor", "win", or "cursor")
- `zindex`: Window stacking order
- `border`: Border style (defaults to `vim.o.winborder`). Can be set to "none", "single", "double", "rounded", "solid", "shadow" to override the global setting
- `use_nerd_fonts`: Defaults to `true`. Set to `false` if your terminal font does not include Nerd Font / codicon glyphs; MCPHub will use plain Unicode/ASCII fallback symbols instead.
- `icons`: Optional table mapping icon names (see `require("mcphub.utils.text").icons`) to custom strings, applied on top of either Nerd Font or plain fallback icons.

### on_ready

Default: `function(hub) end`

Callback function executed when the MCP Hub server is ready and connected. Receives the hub instance as an argument.


### on_error

Default: `function(err) end`

Callback function executed when an error occurs in the MCP Hub server. Receives the error message as an argument.


### json_decode

Default: `nil`

Custom JSON parser function for configuration files. This is particularly useful for supporting JSON5 syntax (comments and trailing commas) in VS Code config files.

#### JSON5 Support Example

To enable JSON5 support for `.vscode/mcp.json` files with comments and trailing commas:

1. Install the lua-json5 parser:
   ```bash
   # Using your package manager, e.g., lazy.nvim
   { "Joakker/lua-json5" }
   ```

2. Configure MCPHub to use it:
   ```lua
   require("mcphub").setup({
       json_decode = require('json5').parse,
       -- other config...
   })
   ```

With this setup, your config files can include:
```json5
{
  // This is a comment
  "servers": {
    "github": {
      "url": "https://api.githubcopilot.com/mcp/",
    }, // Trailing comma is fine
  },
}
```


### log

Default:
```lua
{
    level = vim.log.levels.ERROR,
    to_file = false,
    file_path = nil,
    prefix = "MCPHub"
}
```

Logging configuration options:
- `level`: Log level (vim.log.levels.ERROR, WARN, INFO, DEBUG, TRACE)
- `to_file`: Whether to write logs to file
- `file_path`: Custom log file path
- `prefix`: Prefix for log messages







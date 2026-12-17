# Workspaces

MCP Hub loads your global configuration by default. Workspaces let you add servers for individual projects.

## Upgrading an existing setup

Update the plugin and Node hub together. If you only use global servers, leave your settings as they are. If you used automatic discovery, add the workspace option to your existing setup call.

```lua
require("mcphub").setup({
  workspace = { enabled = true },
})
```

If you already have a `workspace` table, set `enabled = true` in it and keep your other options. An explicit `true` still works. Omitting the option now leaves project discovery off. Your project files stay on disk.

### Reviewing a project

MCPHub opens a read-only popup showing the path and full project file. Check each command, its arguments and any scripts it runs. The preview preserves the file text, so it may show credentials written directly in the file. Take care when sharing your screen.

Use `j` and `k` or the up and down arrows to scroll. Use Tab, Shift-Tab or the left and right arrows to select a choice, then press Enter. You can also use the direct keys below.

| Choice | Key | Result |
| --- | --- | --- |
| Skip (default) | `c`, Esc or `q` | Use global servers this time. Ask again on the next review. |
| Allow | `y` | Load the project file and remember approval for this version. |
| Deny | `n` | Use global servers and remember the refusal for this version. |

Closing the window skips the file. MCPHub checks that the file still matches the preview before it saves a choice. If it changes during review, only global servers load. After a change on disk, including a branch switch, the next review asks again. A running hub can keep its last approved configuration.

MCPHub stores a decision and a content fingerprint for each path in its own Neovim state directory. It does not grant editor-wide trust. Tool auto-approval never approves a workspace file. Use `:MCPHubForgetWorkspace` in the project, or `:MCPHubForgetWorkspace /absolute/path/to/servers.json`, to clear a saved decision. Restart the hub to review again. Forgetting a decision does not stop an already running program.

The plugin treats the reviewed project file as read-only on disk to prevent unreviewed changes. You can still toggle (`t`) reviewed project servers on or off for the current session in `:MCPHub` (and those session toggles stay preserved when you toggle global servers); to persist changes across restarts, edit the project file directly and approve the updated file when prompted. You can still manage global servers in the UI. Approval covers only this configuration file, so check the programs it references too.

<p>
<video muted controls src="https://github.com/user-attachments/assets/dd83f591-ffb2-43ad-8ef6-16de34c54997"></video>
</p>

## Why Workspaces?

Consider these common scenarios:

**Filesystem Access**: `mcp-server-filesystem` needs access to specific project directories:
```json
{
  "mcpServers": {
    "filesystem": {
      "command": "uvx",
      "args": ["mcp-server-filesystem", "${CWD}"]
    }
  }
}
```

**Language Server Integration**: `mcp-language-server` requires project-specific workspace and LSP configurations:
```json
{
  "mcpServers": {
    "lsp": {
      "command": "mcp-language-server", 
      "args": [
        "--workspace", "${CWD}",
        "--lsp", "typescript-language-server",
        "--", "--stdio"
      ]
    }
  }
}
```

With workspaces enabled, each approved project can use its own configuration.


## How It Works

#### 1. Project Detection

When enabled, MCP Hub searches the current directory and then its parents. It checks these names in order in each directory.
- `.mcphub/servers.json` (MCP Hub specific)
- `.vscode/mcp.json` (VS Code compatibility)  
- `.cursor/mcp.json` (Cursor compatibility)

The first match defines the project boundary. If you skip it, MCP Hub uses only global settings.

#### 2. Hub Instance Creation

Each approved workspace gets its own hub.
- **Unique port**: Generated from project path hash (e.g., `40380`)
- **Isolated processes**: Separate `mcp-hub` instance with its own servers
- **Merged configuration** — A project server replaces the entire global definition with the same name. Other global servers stay available.
- **Project context**: Hub starts with `cwd` set to project directory

#### 3. Automatic Switching

With `reload_on_dir_changed = true`, MCP Hub responds to Neovim directory changes such as `:cd`.
- Detects the new workspace
- Connects to the appropriate hub instance  
- Switches to the correct server configuration

## Configuration

The following example opts in and shows the default search order.

```lua
require("mcphub").setup({
  workspace = {
    enabled = true, -- Default is false
    look_for = { ".mcphub/servers.json", ".vscode/mcp.json", ".cursor/mcp.json" },
    reload_on_dir_changed = true, -- Auto-switch on directory change
    port_range = { min = 40000, max = 41000 }, -- Port range for workspace hubs
    get_port = nil, -- Optional function for custom port assignment
  }
})
```

## Example Setup

#### Global Config (`~/.config/mcphub/servers.json`)
```json
{
  "mcpServers": {
    "memory": {
      "command": "uvx",
      "args": ["@modelcontextprotocol/server-memory"]
    }
  }
}
```

#### Project Config (`.mcphub/servers.json`)
```json
{
  "mcpServers": {
    "filesystem": {
      "command": "uvx", 
      "args": ["mcp-server-filesystem", "${CWD}"]
    },
    "lsp": {
      "command": "mcp-language-server",
      "args": [
        "--workspace", "${CWD}",
        "--lsp", "lua-language-server", 
        "--", "--stdio"
      ]
    }
  }
}
```

#### Environment Variables

In global mode, `mcp-hub` starts in a fixed private state directory (`stdpath("state")/mcphub/global`) rather than the current checkout so package runners such as `npx` do not resolve untrusted repository `node_modules` when opening a cloned repository. `${CWD}` still receives Neovim's working directory for servers that explicitly pass it as an argument or environment value. In an approved workspace, both the hub's working directory and `${CWD}` use the approved project root. Basic environment variables (`HOME`, `USER`, `TERM`, `SHELL`, etc.) are always available.

Additional variables can be set via:
1. **global_env** configuration in MCP Hub setup
2. **Process environment** when the hub starts

```lua
require("mcphub").setup({
    global_env = function(context)
        return {
            DBUS_SESSION_BUS_ADDRESS = os.getenv("DBUS_SESSION_BUS_ADDRESS") or "",
        }
    end
})
```

⚠️ **Note**: Environment variables are captured when the hub starts. To refresh environment, restart the hub with `R` in the MCP Hub UI.

#### Custom Port Assignment

Omit `get_port` to let MCP Hub choose an available port from `port_range`. If you supply a custom function, it must return a valid, distinct port for each workspace. For example, to use a different range while keeping automatic allocation, add these settings to your setup table.

```lua
require("mcphub").setup({
  workspace = {
    enabled = true,
    port_range = { min = 45000, max = 46000 },
  },
})
```

## UI Overview

The MCP Hub interface shows clear workspace organization:

![Image](https://github.com/user-attachments/assets/c3b0894e-df6d-4882-a204-4b763d6f1646)

#### Active Hubs

![Image](https://github.com/user-attachments/assets/af6949c6-b4bb-423f-b7df-6123cb0eb54c)


#### Config View
The Config view (`C`) shows all configuration files with tabs for easy switching between global and project configs.

![Image](https://github.com/user-attachments/assets/934dd162-bcf0-400e-8f96-45cf3b68d41f)


## Workspace Actions

- **`<l>`**: Expand/collapse workspace details
- **`<d>`**: Kill workspace process (with confirmation)
- **`<gc>`**: Change directory to workspace
- **`<h>`**: Collapse expanded workspace


## Troubleshooting

#### Hub Not Switching
- Check that `workspace.enabled = true` and that you approved the current version of the file.
- Ensure `reload_on_dir_changed = true`
- Check that config file exists in project root
- Use `:cd` instead of shell directory changes

#### Port Conflicts
- Check "Active Hubs" section for conflicts
- Kill stale processes with `<d>`
- Restart with `R`

#### Environment Variables Not Updated
- Environment is captured when hub starts
- Restart hub with `R` to get latest environment
- Use `global_env` for dynamic values

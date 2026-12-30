---
prev: false
next:
    text: 'Installation'
    link: '/installation'
---

# What is MCP HUB?

MCPHub.nvim is a MCP client for neovim that seamlessly integrates [MCP (Model Context Protocol)](https://modelcontextprotocol.io/) servers into your editing workflow. It provides an intuitive interface for managing, testing, and using MCP servers with your favorite chat plugins.

![Image](https://github.com/user-attachments/assets/7c299fbd-4820-4065-8b07-50db66179d3d)

> [!IMPORTANT]
> It is recommended to read this page before going through the rest of the documentation.

## How does MCP Hub work?

Let's break down how MCP Hub operates in simple terms:

### MCP Config File

Like any MCP client, MCP Hub requires a configuration file to define the MCP servers you want to use. This file is typically located at `~/.config/mcphub/servers.json`. MCP Hub supports local `stdio` servers as well as remote `streamable-http` or `sse` servers. 

**VS Code Compatibility**: MCP Hub supports VS Code's `.vscode/mcp.json` format directly, including the `servers` key, `${env:}` syntax, and predefined variables. You can use the same file for MCP Hub, VS Code, Claude Desktop, Cursor, Cline, Zed, etc. It looks something like:
```js
// Example: ~/.config/mcphub/servers.json
{
  "mcpServers": {
    "fetch": {
      "command": "uvx",
      "args": [
        "mcp-server-fetch"
      ]
    },
    "github": {
      "url": "https://api.githubcopilot.com/mcp/",
      "headers": {
        "Authorization": "Bearer ${GITHUB_PERSONAL_ACCESS_TOKEN}"
      }
    }
  }
}
```

### Servers Manager

- When MCP Hub's `setup()` is called typically when Neovim starts, it launches the nodejs binary, [mcp-hub](https://github.com/ravitemer/mcp-hub) with the `servers.json` file.
- The `mcp-hub` binary reads `servers.json` file and starts the MCP servers.
- It provides two key interfaces:
  1. **Management API** (default: `http://localhost:37373/api`):
     - Used by this plugin to manage MCP servers
     - Start/stop servers, execute tools, access resources
     - Handle real-time server events
  2. **Unified MCP endpoint** for external clients
     - Exposes managed server capabilities under names such as `filesystem__search`
     - Uses a separate credential from the editor's management API

### Connect another MCP client

1. Open `:MCPHub` and confirm that the expected servers are running.
2. Run `:MCPHubClientConfig` to preview ready-to-paste JSON. Use **`<Tab>`** (or `1` / `2` / `3`, `h` / `l`) to switch between:
   - **Tab 1 — Stdio Bridge**: Recommended for local desktop/editor clients (`mcp-hub --stdio`).
   - **Tab 2 — Direct HTTP**: Streamable HTTP on `/mcp` for remote VMs or clients like Codex CLI / VS Code / Cursor without a local `mcp-hub` install.
   - **Tab 3 — Neovim Bridge (ACP / Native)**: Connects ACP agents (`codex`, `claude_code`, `gemini_cli`, `opencode`) or terminal CLIs directly to **this live Neovim session** (exposes live LSP, unsaved buffers, interactive `edit_file`, custom Lua servers, and active hub servers over a private `0600` IPC pipe — never exposes `vim.v.servername`).
3. Press **Y** to copy to the clipboard, **N** to yank in Neovim, or **C** to close without copying. Replace any old unauthenticated `http://localhost:37373/mcp` entry in your app. Keep other servers. Adapt the outer `mcpServers` key if your app uses a different format (e.g., `"servers"` in VS Code `mcp.json`). Reconnect the app.

**Local clients (Stdio Bridge — Tab 1):**

```json
{
  "mcpServers": {
    "Hub": {
      "command": "mcp-hub",
      "args": ["--stdio", "--port", "37373"]
    }
  }
}
```

**Remote VM / Codex / VS Code / Cursor without local `mcp-hub` (Direct HTTP — Tab 2):**

When `mcp-hub` runs on a remote VM behind an authenticating HTTPS reverse proxy (Caddy/Nginx) that forwards `/mcp` (`POST`, `GET`, `DELETE`) and legacy `POST /messages` to `127.0.0.1:<port>` with the host's `<port>.mcp.header`, clients that support custom headers can connect directly (legacy SSE clients can set `"type": "sse"` on the same `/mcp` URL):

```json
{
  "mcpServers": {
    "Hub": {
      "type": "streamable-http",
      "url": "https://hub.example/mcp",
      "headers": {
        "Authorization": "Bearer <gateway-client-token>"
      }
    }
  }
}
```

Only connect trusted clients. They can use the exposed tools. The local stdio bridge needs an already running hub and reads a fresh client credential (`<port>.mcp.header`) each time it starts, so you do not have to update tokens after restarts. Reconnect after a hub restart and check any interrupted operation before retrying it.

For global or custom installs, make the matching `mcp-hub` executable available to the app. Custom command arguments are never exported. Bundled installs use a launcher in the plugin that follows the current bundle. Regenerate the entry if Node, the plugin location or the project port changes. See [remote hubs](/configuration#server-url) for gateway requirements and remote `server_url` setup.

### Usage

- Use `:MCPHub` command to open the interface
- Adding (`<A>`), editing (`<e>`), deleting (`<d>`) MCP servers in easy and intuitive with MCP Hub. You don't need to edit the `servers.json` file directly. 
- Install servers from the Marketplace (`M`)
- Toggle servers, tools, and resources etc
- Test tools and resources directly in Neovim. Submit checks your latest edits. For an array field, wrap even one item in square brackets. Clear an optional field to omit it, or cancel an edit to keep the previous value.

### Builtin Native Servers

MCPHub includes two native servers that run directly within Neovim:

- **Neovim Server**: Live editor state (`get_editor_state`), unsaved buffer reading (`get_buffer`), real-time LSP diagnostics (`get_diagnostics`), semantic LSP queries (`lsp_query`), cursor/quickfix navigation (`open_location`), interactive hunk-by-hunk `edit_file`, file operations, terminal access, and Neovim prompts (`fix_diagnostics`, `review_unsaved`, `explain_cursor`)
- **MCPHub Server**: Plugin management utilities, server lifecycle control, and documentation access

These servers provide essential functionality without external dependencies, offer deep Neovim integration, and work across both HTTP chat plugins and [ACP agents](/extensions/acp).

### Workspace-Aware Configuration

MCP Hub uses your global configuration by default. [Enable workspaces](/workspace) to discover project files and review them in Neovim before loading their servers. Each approved workspace has its own hub instance.

- **Project-specific servers**: `mcp-server-filesystem` with project paths, `mcp-language-server` with project-specific LSP configurations
- **Isolated environments**: Each project gets its own hub instance and server processes  
- **Configuration merging**: Project configs override global settings while preserving global servers

Users can view all active workspace hubs and switch between them seamlessly through the UI.

### Chat Integrations

- MCP Hub provides integrations with popular chat plugins like [Avante](https://github.com/yetone/avante.nvim), [CodeCompanion](https://github.com/olimorris/codecompanion.nvim), [CopilotChat](https://github.com/CopilotC-Nvim/CopilotChat.nvim).
- LLMs can use MCP servers through our `@mcp` tool.
- Resources show up as `#variables` in chat.
- Prompts become `/slash_commands`.

## Feature Support Matrix

| Category | Feature | Support | Details |
|----------|---------|---------|-------|
| [**Capabilities**](https://modelcontextprotocol.io/specification/2025-11-25/server) ||||
| | Tools | ✅ | Full support (`title`, `structuredContent`, `nextCursor` pagination, server-side `enabled_tools`/`disabled_tools` globs) |
| | 🔔 Tool List Changed | ✅ | Real-time updates |
| | Resources | ✅ | Full support (`resource_link`, images/blobs/audio, `nextCursor` pagination) |
| | 🔔 Resource List Changed | ✅ | Real-time updates |
| | Resource Templates | ✅ | URI templates |
| | Prompts | ✅ | Full support (`nextCursor` pagination) |
| | 🔔 Prompts List Changed | ✅ | Real-time updates |
| | Roots | ❌ | Not supported |
| | Sampling | ❌ | Not supported |
| **MCP Server Transports** ||||
| | [Streamable-HTTP](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports#streamable-http) | ✅ | Primary transport for both remote servers and unified `/mcp` endpoint |
| | [SSE](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports#backwards-compatibility) | ✅ | Backwards-compatible fallback for legacy remote servers and `/mcp` + `/messages` clients |
| | [STDIO](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports#stdio) | ✅ | For local servers & external client bridge |
| **Authentication** ||||
| | Paired Local Auth (`local-auth-v1`) | ✅ | Loopback-only (`127.0.0.1`) with role-separated `0600` bearer tokens |
| | [OAuth 2.1 + PKCE](https://modelcontextprotocol.io/specification/2025-11-25/basic/authorization) | ✅ | Dynamic registration, static `clientId`/`clientSecret`, `clientMetadataUrl`, custom loopback callbacks |
| | Headers | ✅ | For API keys/tokens |
| **Chat Integration & ACP** ||||
| | [ACP & Neovim Bridge](/extensions/acp) | ✅ | Zero-dep private `0600` IPC bridge for Codex, Claude Code, Gemini CLI, OpenCode & standalone CLIs (live LSP, buffers, `edit_file` + hub servers) |
| | [Avante.nvim](https://github.com/yetone/avante.nvim) | ✅ | Tools, resources, resourceTemplates, prompts (as slash_commands) |
| | [CodeCompanion.nvim](https://github.com/olimorris/codecompanion.nvim) | ✅ | v18–v20 HTTP & ACP auto-attach, server groups, `#{mcp:server:name}` context, prompts (as slash_commands), 🖼 image responses |
| | [CopilotChat.nvim](https://github.com/CopilotC-Nvim/CopilotChat.nvim) | ✅ | Tools, resources, function calling support |
| **Marketplace** ||||
| | Server Discovery | ✅ | Browse, filter, and live-search verified MCP servers |
| | Installation | ✅ | Guided configuration from the Marketplace UI |
| **Configuration** ||||
| | Universal `${}` Syntax | ✅ | Environment variables and command execution across all fields (including `oauth`) |
| | VS Code Compatibility | ✅ | Support for `servers` key, `${env:}`, `${input:}`, predefined variables |
| | JSON5 Support | ✅ | Comments and trailing commas via [`lua-json5`](https://github.com/Joakker/lua-json5) |
| **Workspace Management** ||||
| | Project-Local Configs | ✅ | Opt in with `workspace.enabled = true` and review each project file before use |
| **Advanced** ||||
| | Zero Plugin Dependencies | ✅ | Uses built-in Neovim `>= 0.10` APIs (no `plenary.nvim` required) |
| | Lazy Startup (`auto_start`) | ✅ | Optional `auto_start = false` defers spawning `mcp-hub` until `:MCPHub` or chat opens |
| | Smart File-watching | ✅ | Smart updates with config file watching and in-place tool filter reload |
| | Multi-instance | ✅ | All Neovim instances stay in sync |
| | Shutdown-delay | ✅ | Can run with configurable delay before stopping the hub |
| | Lua Native MCP Servers | ✅ | Write once, use everywhere — write tools, resources, prompts directly in Lua |
| | Dev Mode | ✅ | Hot reload MCP servers on file changes for development |
| | UI Customization | ✅ | Optional plain Unicode fallback (`ui.use_nerd_fonts = false`) and custom icon overrides |

## Next Steps

- [Installation Guide](/installation) - Set up MCPHub in your Neovim
- [Configuration Guide](/configuration) - Learn about configuring MCP Hub

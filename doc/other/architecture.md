# How It Works

MCPHub.nvim uses an Express server to manage MCP servers and handle client requests:

1. When `setup()` is called:

   - Checks for `mcp-hub` command installation and `local-auth-v1` capability
   - Verifies version compatibility
   - Checks if server is already running (multi-instance support)
   - If not running, starts `mcp-hub` bound to `127.0.0.1` with config file watching enabled and paired `0600` local bearer credentials
   - Connects to `http://127.0.0.1:[config.port]` (or `config.server_url` over HTTPS for a separately managed remote hub)

2. After successful setup:

   - Calls `on_ready` callback with hub instance
   - Hub instance provides REST API interface 
   - Real-time UI updates via `:MCPHub` command
   - Configuration changes auto-sync across instances

3. Express Server Features:
   - Real-time config file watching and syncing
   - Manages MCP server configurations
   - Handles tool execution requests
   - Provides resource access
   - Multi-instance support with shared state
   - Automatic cleanup

4. When Neovim instances close:
   - Unregister as clients
   - Last client triggers shutdown timer
   - Timer cancels if new client connects

This architecture ensures:

- Consistent server management
- Real-time status monitoring
- Efficient resource usage
- Clean process handling
- Multiple client support

## Architecture Flows

### Server Lifecycle

```mermaid
sequenceDiagram
participant N1 as First Neovim
participant N2 as Other Neovims
participant S as MCP Hub Server

Note over N1,S: First Client Connection
N1->>S: Check if Running
activate S
S-->>N1: Not Running
N1->>S: start_hub()
Note over S: Server Start
S-->>N1: Ready Signal
N1->>S: Register Client
S-->>N1: Registration OK

Note over N2,S: Other Clients
N2->>S: Check if Running
S-->>N2: Running
N2->>S: Register Client
S-->>N2: Registration OK

Note over N1,S: Server stays active

Note over N2,S: Client Disconnection
N2->>S: Unregister Client
S-->>N2: OK
Note over S: Keep Running

Note over N1,S: Last Client Exit
N1->>S: Unregister Client
S-->>N1: OK
Note over S: Grace Period
Note over S: Auto Shutdown
deactivate S
```

### Request flow

```mermaid
sequenceDiagram
participant N as Neovim
participant P as Plugin
participant S as MCP Hub Server
N->>P: start_hub()
P->>S: Health Check
alt Server Not Running
P->>S: Start Server
S-->>P: Ready Signal
end
P->>S: Register Client
S-->>P: Registration OK
N->>P: :MCPHub
P->>S: Get Status
S-->>P: Server Status
P->>N: Display UI
```

### Cleanup flow

```mermaid
flowchart LR
A[VimLeavePre] -->|Trigger| B[Stop Hub]
B -->|If Ready| C[Unregister Client]
C -->|Last Client| D[Server Auto-shutdown]
C -->|Other Clients| E[Server Continues]
B --> F[Clear State]
F --> G[Ready = false]
F --> H[Owner = false]
```

### API Flow

```mermaid
sequenceDiagram
participant C as Chat Plugin
participant H as Hub Instance
participant S as MCP Server
C->>H: call_tool()
H->>H: Check Ready
alt Not Ready
H-->>C: Error: Not Ready
end
H->>S: POST /api/servers/tools
S-->>H: Tool Result
H-->>C: Return Result
Note over C,S: Similar flow for resources

C->>H: access_resource()
H->>H: Check Ready
H->>S: POST /api/servers/resources
S-->>H: Resource Data
H-->>C: Return Data
```

### Per-Neovim Private IPC MCP Bridge (ACP & Standalone CLIs)

For **ACP agents** (`codex`, `claude_code`, `gemini_cli`, `opencode`) and standalone terminal CLIs that need direct access to a specific Neovim session's live buffers, LSP servers, interactive `edit_file`, and active MCPHub servers:

1. `mcphub.nvim` opens a private `0600` Unix domain socket inside a `0700` user temp directory (or a randomized named pipe on Windows) via `vim.uv.new_pipe(false)` — **never exposing `vim.v.servername`**.
2. The ACP/CLI agent spawns a lightweight (~16 ms, zero-dependency) pure-Lua relay (`nvim --headless -n --noplugin -i NONE -u NONE -l stdio_relay.lua <pipe_path>`) that forwards raw MCP JSON-RPC 2.0 frames between stdio and the private pipe.
3. Inside the parent Neovim process, `lua/mcphub/bridge/protocol.lua` handles `initialize`, `tools/*`, `resources/*`, `prompts/*`, runs Native Lua tools directly in-process, routes external server calls through the active hub (global, workspace, or remote `server_url`), enforces `enabled_tools`/`disabled_tools` and `bridge.preset`, and broadcasts `notifications/{tools,resources,prompts}/list_changed` live to all connected clients.
4. On `VimLeavePre`, all bridge clients are disconnected and the socket file is unlinked automatically.

```mermaid
sequenceDiagram
participant A as ACP Agent (Codex / Gemini / Claude)
participant R as nvim -l stdio_relay.lua (16ms, 0 deps)
participant B as mcphub.nvim Bridge (0600 IPC Pipe)
participant N as Native Lua Servers (LSP / Buffers / edit_file)
participant H as Active mcp-hub (Global / Workspace / Remote)

A->>R: MCP JSON-RPC over stdio (initialize, tools/list, tools/call)
R->>B: Forward frame over private 0600 pipe
alt Native Lua tool (e.g. neovim__get_diagnostics, neovim__lsp_query)
  B->>N: Execute directly in Neovim Lua
  N-->>B: Live editor/LSP result
else External MCP server tool (e.g. github__get_me)
  B->>H: Authenticated loopback/HTTPS request
  H-->>B: Tool result
end
B-->>R: MCP JSON-RPC response
R-->>A: Response on stdout
Note over B,A: Toggling servers in :MCPHub broadcasts notifications/*/list_changed live
```

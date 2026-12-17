# ACP Agents & Neovim MCP Bridge

Give **Agent Client Protocol (ACP)** agents (`codex`, `claude_code`, `gemini_cli`, `opencode`, `copilot_acp`) and standalone terminal CLIs live access to **your running Neovim session** and **all your MCPHub servers** — with zero extra dependencies.

## Why?

When you use an ACP agent inside CodeCompanion (or run a coding CLI in a terminal split alongside Neovim), the agent runs in an external subprocess and can only see files on disk. It has no visibility into your live Neovim editor state and cannot call Lua-based chat tools directly.

MCPHub's **Neovim MCP Bridge** solves this by exposing your live Neovim session as a standard stdio MCP server (`mcphub`):

- **Live Neovim & LSP superpowers** — Active buffer, cursor position, visual selection, unsaved in-memory buffer edits (`neovim__get_buffer`), live LSP/linter diagnostics (`neovim__get_diagnostics`), semantic LSP navigation (`neovim__lsp_query` for definitions, references, hover, document & workspace symbols), non-destructive cursor/quickfix navigation (`neovim__open_location`), and interactive hunk-by-hunk diff review (`neovim__edit_file`).
- **Unified MCPHub servers** — Exposes all connected external `servers.json` servers (GitHub, Notion, Linear, Postgres, etc.) and custom `mcphub.add_server()` Lua servers through the same single MCP endpoint, automatically enforcing `enabled_tools`/`disabled_tools` globs and following workspace hub switches live.
- **Zero dependencies & ~16 ms startup** — Uses a ~115-line pure-Lua `nvim --headless -l` stdio relay connected to a private per-Neovim `0600` Unix domain socket (named pipe on Windows). No Node.js packages, no build step, 100% Nix-friendly.
- **Strict security boundary** — Never exposes `vim.v.servername` (`nvim_exec_lua`). The private bridge socket speaks **only** MCP JSON-RPC 2.0, supports multiple concurrent ACP sessions cleanly, and unlinks automatically on `VimLeavePre`.
- **Live capability updates** — Toggling servers or tools in `:MCPHub` immediately broadcasts `notifications/{tools,resources,prompts}/list_changed` to all connected ACP clients.

## CodeCompanion v20+ (Automatic)

If you already register `mcphub` as a CodeCompanion extension, **ACP auto-attachment works out of the box** (`acp = true` by default):

```lua
require("codecompanion").setup({
  extensions = {
    mcphub = {
      callback = "mcphub.extensions.codecompanion",
      opts = {
        make_tools = true,
        make_vars = true,
        make_slash_commands = true,
        -- Automatically attaches the Neovim MCP bridge to resolved ACP adapters
        -- (lazy: only starts when an ACP chat is opened; never affects HTTP chats)
        acp = true,
      },
    },
  },
})
```

You can also customize ACP options per CodeCompanion setup:

```lua
acp = {
  enabled = true,
  name = "mcphub",                 -- MCP server name passed to ACP session/new
  adapters = { "codex", "gemini_cli", "claude_code" }, -- Optional adapter allowlist
  preset = "acp",                  -- "acp" (default) or "full"
  servers = "all",                 -- "all" | "native" | { "neovim", "github" }
  approval = "delegate",           -- "delegate" (default) or "mcphub"
  warn_untrusted = true,           -- Warn once if gemini_cli skips MCP in an untrusted folder
}
```

Set `acp = false` to disable automatic attachment.

### Manual Adapter Wiring

To wire a specific ACP adapter manually (or outside `extensions.mcphub`), call `require("mcphub").acp_server()`:

```lua
require("codecompanion").setup({
  adapters = {
    acp = {
      codex = function()
        return require("codecompanion.adapters").extend("codex", {
          defaults = {
            mcpServers = {
              require("mcphub").acp_server(),
            },
          },
        })
      end,
    },
  },
})
```

## Tool Presets (`preset = "acp"` vs `"full"`)

ACP agents (`codex`, `claude_code`, `gemini_cli`) already ship with their own shell and disk file tools. By default, `bridge.preset = "acp"` hides the 9 redundant shell/disk tools from the built-in `neovim` server (`execute_lua`, `execute_command`, `read_file`, `read_multiple_files`, `write_file`, `find_files`, `list_directory`, `move_item`, `delete_items`) so the agent sees only genuine Neovim superpowers alongside your MCPHub servers:

| Exposed under `preset = "acp"` (Default) | Purpose |
|---|---|
| `neovim__get_editor_state` | Active file, cursor, visual selection, open buffers, unsaved flags, LSP clients, quickfix |
| `neovim__get_buffer` | Live in-memory buffer contents (including unsaved edits not yet on disk) |
| `neovim__get_diagnostics` | Live LSP, compiler, and linter diagnostics for active buffer, file, or workspace |
| `neovim__lsp_query` | Live LSP `definition`, `references`, `type_definition`, `implementation`, `hover`, `document_symbols`, `workspace_symbols` |
| `neovim__open_location` | Jump Neovim cursor to a file/line/col and optionally populate the quickfix list |
| `neovim__edit_file` | Interactive hunk-by-hunk diff review right inside Neovim |
| `mcphub__get_current_servers`, `mcphub__toggle_mcp_server` | Inspect and toggle MCPHub servers dynamically |
| External `servers.json` & custom Lua native servers | All connected and enabled tools (respecting `enabled_tools`/`disabled_tools`) |

Set `bridge = { preset = "full" }` in `require("mcphub").setup()` if you want all 15 built-in `neovim` tools exposed over the bridge too. HTTP chat integrations (CodeCompanion HTTP, Avante, CopilotChat) are unaffected and keep all built-in tools.

## Approval Modes (`approval = "delegate"` vs `"mcphub"`)

Configure `bridge.approval` in `require("mcphub").setup()` (or in `extensions.mcphub.opts.acp`):

- **`"delegate"` (default):** Lets the ACP client (e.g., CodeCompanion's native ACP permission dialog) act as the single confirmation gate so you are not prompted twice. Interactive diff tools like `neovim__edit_file` still open their hunk-by-hunk review UI in Neovim unless auto-approved, and any custom `auto_approve` function returning an error string still blocks the call.
- **`"mcphub"`:** Runs `mcphub.nvim`'s full confirmation popup, `servers.json` `autoApprove` rules, and `ga` toggle on every bridge call — useful if you allowlist the `mcphub` MCP server inside your ACP agent or run an agent in YOLO/auto mode and want Neovim to own every confirmation.

## Standalone Terminal CLIs (`:MCPHubClientConfig` Tab 3)

You can also connect standalone terminal agents (`claude`, `codex`, `gemini`, `opencode`, MCP Inspector) running in a tmux pane or terminal split directly to your live Neovim session:

1. Run `:MCPHubClientConfig` inside Neovim and press **`3`** to select **Tab 3: `Neovim Bridge (ACP / Native)`**.
2. Press **`Y`** to copy (or **`N`** to yank) the generated stdio config JSON.
3. Paste it into your CLI's MCP config. Native Neovim tools work through Tab 3 even if the `mcp-hub` Node.js daemon is not running yet.

> [!NOTE]
> The bridge socket is scoped to the current Neovim process and removed automatically when Neovim exits. Run `:checkhealth mcphub` or `:lua print(vim.inspect(require("mcphub").get_bridge_status()))` to inspect the active pipe path and connected client count.

## Gemini CLI Folder Trust Note

Gemini CLI (`gemini --acp`) enforces its own folder-trust allowlist (`~/.gemini/trustedFolders.json`). In headless ACP mode, if the current working directory is not trusted, Gemini CLI **silently skips starting all MCP servers** without returning an ACP error.

- Run `gemini` once interactively inside your project directory (or a parent directory like `~/coding`) and accept **"Trust folder"**, or add the directory to `~/.gemini/trustedFolders.json`.
- If `gemini_cli` fails to connect to the bridge within 5 seconds and the current folder is untrusted in `~/.gemini/trustedFolders.json`, `mcphub.nvim` displays a one-time warning per folder explaining how to trust it.

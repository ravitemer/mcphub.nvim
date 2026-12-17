<div align="center" markdown="1">
<h1><img width="30px" style="display:inline;vertical-align:middle;" src="https://github.com/user-attachments/assets/5cdf9d69-3de7-458b-a670-5153a97c544a" alt="MCP Hub logo" /> MCP Hub</h1>

**A Model Context Protocol (MCP) client and server manager for Neovim**

[![Neovim](https://img.shields.io/badge/Neovim-%3E%3D%200.10-57A143?style=flat-square&logo=neovim&logoColor=white)](https://neovim.io)
[![Node.js](https://img.shields.io/badge/Node.js-%3E%3D%2022-339933?style=flat-square&logo=nodedotjs&logoColor=white)](https://nodejs.org)
[![MCP](https://img.shields.io/badge/MCP-2025--11--25-111827?style=flat-square)](https://modelcontextprotocol.io)
[![NixOS](https://img.shields.io/badge/NixOS-Flake-5277C3?style=flat-square&logo=nixos&logoColor=white)](https://nixos.org)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg?style=flat-square)](LICENSE)
[![Discord](https://img.shields.io/badge/Discord-Join-5865F2?style=flat-square&logo=discord&logoColor=white)](https://discord.gg/NTqfxXsNuN)
[![Sponsor](https://img.shields.io/badge/Sponsor-GitHub-EA4AAA?style=flat-square&logo=githubsponsors&logoColor=white)](https://github.com/sponsors/ravitemer)

[Documentation](https://ravitemer.github.io/mcphub.nvim/) · [Quick Start](#-quick-start) · [Chat Plugins](#-chat-plugin-integrations) · [Workspaces](https://ravitemer.github.io/mcphub.nvim/workspace) · [Troubleshooting](https://ravitemer.github.io/mcphub.nvim/other/troubleshooting)

</div>

<br />

MCP Hub brings [Model Context Protocol (MCP)](https://modelcontextprotocol.io/) servers into Neovim with a fast interactive UI (`:MCPHub`), a shared local backend ([`mcp-hub`](https://github.com/ravitemer/mcp-hub)), built-in live Neovim/LSP native tools, a zero-dependency **ACP & Neovim MCP Bridge**, and first-class integrations for **CodeCompanion** (HTTP & ACP), **Avante**, and **CopilotChat**.

![MCP Hub Neovim UI](https://github.com/user-attachments/assets/7c299fbd-4820-4065-8b07-50db66179d3d)

---

## Why MCP Hub?

- **One Hub, Every Neovim, ACP Agent & External Client** — Multiple Neovim instances share a single local `mcp-hub` daemon with automatic lifecycle management and real-time sync. Connect **ACP agents** (`codex`, `claude_code`, `gemini_cli`, `opencode`), Claude Desktop, Cursor, or VS Code via `:MCPHubClientConfig` (**Stdio Bridge**, **Direct Streamable HTTP**, or **Neovim Bridge**).
- **Live Neovim & LSP Superpowers for ACP Agents** — A zero-dependency private `0600` IPC bridge (~16 ms `nvim -l` relay, never exposes `vim.v.servername`) auto-attaches to CodeCompanion v20 ACP adapters, giving external coding agents live editor state (`get_editor_state`), unsaved in-memory buffers (`get_buffer`), real-time LSP diagnostics (`get_diagnostics`), semantic LSP navigation (`lsp_query` for definitions/references/hover/symbols), cursor/quickfix jumping (`open_location`), interactive diff `edit_file`, and all active MCPHub servers.
- **Full MCP `2025-11-25` Transport & Auth Coverage** — Local `stdio`, remote `streamable-http` and `sse`, OAuth 2.1 + PKCE (dynamic registration, static `clientId`/`clientSecret`, `clientMetadataUrl`, custom loopback callbacks), custom headers, `nextCursor` pagination, `resource_link`, `structuredContent`, uniform tool `title`/`annotations`, and universal `${VAR}` / `${cmd: ...}` / VS Code `.vscode/mcp.json` variable resolution.
- **Zero External Plugin Dependencies & Interactive UI** — Built purely on Neovim `>= 0.10` APIs (no `plenary.nvim` required), with optional lazy startup (`auto_start = false`), seamless idle local hub upgrades, server-side `enabled_tools`/`disabled_tools` glob filtering, live Marketplace search, 3-tab **Logs & Issues**, and customizable icons (`ui.use_nerd_fonts = false`).
- **Security-First Design (`7.x`)** — Local hubs bind exclusively to `127.0.0.1` with paired per-process `0600` authentication tokens (`local-auth-v1`). Project-local configs are opt-in (`workspace.enabled = true`) and reviewed in full with SHA-256 pinning before loading.
- **Built-in & Custom Lua Native Servers** — Includes the built-in **Neovim** server (live editor state, unsaved buffers, LSP diagnostics & queries, interactive diff `edit_file`, files, terminal, and `fix_diagnostics`/`review_unsaved`/`explain_cursor` prompts) and **MCPHub** server, plus a simple Lua API to write native MCP servers that work across every HTTP and ACP chat client.

---

## 🚀 Quick Start

### Requirements

- **Neovim** `>= 0.10.0` (built with LuaJIT)
- **Node.js** `>= 22.0.0`
- **[jq](https://github.com/jqlang/jq)** *(optional, for sorted `servers.json` formatting)*

### Option 1: Bundled Backend (Recommended)

Keeps the exact matching [`mcp-hub`](https://github.com/ravitemer/mcp-hub) CLI pinned and verified inside the plugin directory:

```lua
{
    "ravitemer/mcphub.nvim",
    build = "bundled_build.lua", -- Installs and verifies the pinned mcp-hub binary
    config = function()
        require("mcphub").setup({
            use_bundled_binary = true,
        })
    end,
}
```

### Option 2: Global `mcp-hub` CLI

Install the matching `mcp-hub` release (`5.1.0` pairs with `mcphub.nvim` `7.2.0`):

```bash
npm install -g mcp-hub@5.1.0
```

```lua
{
    "ravitemer/mcphub.nvim",
    config = function()
        require("mcphub").setup()
    end,
}
```

> **NixOS / Home Manager / Nixvim?** Install both `ravitemer/mcp-hub` and `ravitemer/mcphub.nvim` flakes. See the [Installation Guide](https://ravitemer.github.io/mcphub.nvim/installation#nixos).

Run `:checkhealth mcphub` to verify your installation, then open the UI with `:MCPHub`.

### Commands

| Command | Description |
|---------|-------------|
| `:MCPHub` | Open the interactive MCP Hub interface (Servers, Marketplace, Config, Logs, Help) |
| `:MCPHubClientConfig` | Preview and copy client configs (1: Stdio Bridge, 2: Direct Streamable HTTP, 3: Live Neovim Bridge) |
| `:MCPHubForgetWorkspace [path]` | Clear a saved Allow/Deny decision for a project config file |
| `:checkhealth mcphub` | Verify Neovim, Node.js, CLI compatibility, local auth, and active hub health |

---

## 💬 Chat Plugin Integrations

<details>
<summary><strong>CodeCompanion.nvim</strong> (v18, v19 & v20+)</summary>

```lua
require("codecompanion").setup({
    extensions = {
        mcphub = {
            callback = "mcphub.extensions.codecompanion",
            opts = {
                make_tools = true,              -- Individual tools (@server__tool) & server groups (@server)
                show_server_tools_in_chat = true,
                add_mcp_prefix_to_tool_names = false,
                show_result_in_chat = true,
                make_vars = true,               -- MCP resources as #{mcp:server:name} editor context
                make_slash_commands = true,     -- MCP prompts as /mcp:prompt_name slash commands
                acp = true,                     -- Auto-attach live Neovim + MCPHub bridge to ACP adapters
            },
        },
    },
})
```

See the [CodeCompanion Integration Guide](https://ravitemer.github.io/mcphub.nvim/extensions/codecompanion) and [ACP & Neovim Bridge Guide](https://ravitemer.github.io/mcphub.nvim/extensions/acp).

</details>

<details>
<summary><strong>Avante.nvim</strong></summary>

```lua
require("avante").setup({
    system_prompt = function()
        local hub = require("mcphub").get_hub_instance()
        return hub and hub:get_active_servers_prompt() or ""
    end,
    custom_tools = function()
        return {
            require("mcphub.extensions.avante").mcp_tool(),
        }
    end,
})
```

See the [Avante Integration Guide](https://ravitemer.github.io/mcphub.nvim/extensions/avante).

</details>

<details>
<summary><strong>CopilotChat.nvim</strong></summary>

```lua
require("mcphub").setup({
    extensions = {
        copilotchat = {
            enabled = true,
            convert_tools_to_functions = true,
            convert_resources_to_functions = true,
            add_mcp_prefix = false,
        },
    },
})
```

See the [CopilotChat Integration Guide](https://ravitemer.github.io/mcphub.nvim/extensions/copilotchat).

</details>

---

## ✨ Feature Support

| Category | Feature | Support | Details |
|----------|---------|---------|---------|
| [**MCP Capabilities**](https://modelcontextprotocol.io/specification/2025-11-25/server) | | | |
| | Tools & `listChanged` | ✅ | Execution, schema sanitization, `title`, `structuredContent`, `nextCursor` pagination, live updates |
| | Resources & Templates | ✅ | Static resources, URI templates, `resource_link`, `listChanged`, binary/image/audio support |
| | Prompts & `listChanged` | ✅ | Interactive argument collection, `nextCursor` pagination, real-time list updates |
| | Tool Filtering | ✅ | Server-side `enabled_tools` allowlists & `disabled_tools` `*`/`?` globs with zero-restart reload |
| | Roots / Sampling | ❌ | Not yet supported |
| **Transports & Auth** | | | |
| | [Streamable HTTP](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports#streamable-http) | ✅ | Primary transport for both remote MCP servers and the unified `/mcp` endpoint |
| | [SSE](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports#backwards-compatibility) | ✅ | Backwards-compatible fallback for legacy remote servers and `/mcp` + `/messages` clients |
| | [STDIO](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports#stdio) | ✅ | Local MCP servers + external client bridge (`mcp-hub --stdio`) |
| | [OAuth 2.1 + PKCE](https://modelcontextprotocol.io/specification/2025-11-25/basic/authorization) | ✅ | Dynamic registration, static `clientId`/`clientSecret`, `clientMetadataUrl`, custom loopback callbacks |
| | Custom Headers | ✅ | API keys and bearer tokens with `${}` / `${cmd:}` expansion |
| **Chat Plugins & ACP** | | | |
| | [ACP & Neovim Bridge](https://ravitemer.github.io/mcphub.nvim/extensions/acp) | ✅ | Zero-dep `0600` IPC bridge for Codex, Claude Code, Gemini CLI, OpenCode & standalone CLIs (live LSP, buffers, `edit_file` + all hub servers) |
| | [CodeCompanion.nvim](https://github.com/olimorris/codecompanion.nvim) | ✅ | v18–v20 HTTP & ACP auto-attach, server groups, `#{mcp:server:name}` context, `/mcp:` prompts, images |
| | [Avante.nvim](https://github.com/yetone/avante.nvim) | ✅ | Tools, resources, templates, `/mcp:` slash commands |
| | [CopilotChat.nvim](https://github.com/CopilotC-Nvim/CopilotChat.nvim) | ✅ | Tools & resources as native functions |
| **Security & Workspaces** | | | |
| | Paired Local Auth | ✅ | Loopback-only (`127.0.0.1`) with role-separated `0600` bearer tokens |
| | Project-Local Workspaces | ✅ | Opt-in (`workspace.enabled = true`) with interactive SHA-256 file review |
| | Fine-Grained Auto-Approve | ✅ | Global (`ga`), per-server/tool (`a`), or custom Lua policy function |
| **Configuration & UI** | | | |
| | Universal `${}` & VS Code | ✅ | `mcpServers` & `servers`, `${env:}`, `${cmd:}`, `${input:}`, JSON5 via `lua-json5` |
| | Zero-Dep & Lazy Startup | ✅ | Built purely on Neovim `>= 0.10` APIs (no `plenary.nvim`); optional `auto_start = false` |
| | Marketplace | ✅ | Browse, filter, and live-search verified servers with guided setup |
| | Logs & Diagnostics | ✅ | 3-tab view (Hub Logs, Plugin Logs, Issues) with search & filtering |
| | Native Lua Servers & Dev Mode | ✅ | Built-in `neovim`/`mcphub` servers, custom Lua API, hot reload on file changes |

---

## 🎥 Demos

<div align="center">
<h4>MCP Hub + <a href="https://github.com/olimorris/codecompanion.nvim">CodeCompanion</a> + GitHub</h4>
<p>
<video muted controls src="https://github.com/user-attachments/assets/1a10ad50-5832-4627-bcc3-be49e7941105"></video>
</p>
</div>

<div align="center">
<h4>MCP Hub + <a href="https://github.com/yetone/avante.nvim">Avante</a> + Figma</h4>
<p>
<video controls muted src="https://github.com/user-attachments/assets/e33fb5c3-7dbd-40b2-bec5-471a465c7f4d"></video>
</p>
</div>

---

## 📚 Documentation & Help

- **Full Docs**: [ravitemer.github.io/mcphub.nvim](https://ravitemer.github.io/mcphub.nvim/) (also bundled offline via `:help mcphub.nvim`)
- **Troubleshooting**: [Troubleshooting Guide](https://ravitemer.github.io/mcphub.nvim/other/troubleshooting)
- **Community**: [Discord Server](https://discord.gg/NTqfxXsNuN) · [GitHub Discussions](https://github.com/ravitemer/mcphub.nvim/discussions)
- **Security**: Please report vulnerabilities privately via [SECURITY.md](SECURITY.md)
- **Contributing**: See [CONTRIBUTING.md](CONTRIBUTING.md)

---

## 💜 Sponsors

MCP Hub is free, open-source software built and maintained for the Neovim community. If MCP Hub saves you time, consider [sponsoring on GitHub](https://github.com/sponsors/ravitemer) — corporate sponsorship slots (README + documentation sidebar) are open!

<!-- sponsors -->
<p align="center">
  <a href="https://github.com/protivinsky"><img src="https://github.com/protivinsky.png" width="50px" alt="Tomas Protivinsky" /></a>
  <a href="https://github.com/CryogenicPlanet"><img src="https://github.com/CryogenicPlanet.png" width="50px" alt="CryogenicPlanet" /></a>
  <a href="https://github.com/olimorris"><img src="https://github.com/olimorris.png" width="50px" alt="Oli Morris" /></a>
  <a href="https://github.com/supermemoryai"><img src="https://github.com/supermemoryai.png" width="50px" alt="Super Memory" /></a>
  <a href="https://github.com/yingmanwumen"><img src="https://github.com/yingmanwumen.png" width="50px" alt="yingmanwumen" /></a>
  <a href="https://github.com/yetone"><img src="https://github.com/yetone.png" width="50px" alt="Yetone" /></a>
  <a href="https://github.com/omarcresp"><img src="https://github.com/omarcresp.png" width="50px" alt="omarcresp" /></a>
  <a href="https://github.com/petermoser"><img src="https://github.com/petermoser.png" width="50px" alt="petermoser" /></a>
  <a href="https://github.com/watsy0007"><img src="https://github.com/watsy0007.png" width="50px" alt="watsy0007" /></a>
  <a href="https://github.com/kohane27"><img src="https://github.com/kohane27.png" width="50px" alt="kohane27" /></a>
  <a href="https://github.com/copleykj"><img src="https://github.com/copleykj.png" width="50px" alt="Kelly Copley" /></a>
  <a href="https://github.com/nom-social"><img src="https://github.com/nom-social.png" width="50px" alt="Nom Social" /></a>
  <a href="https://github.com/serranomorante"><img src="https://github.com/serranomorante.png" width="50px" alt="Patricio Serrano" /></a>
  <a href="https://github.com/gwenwindflower"><img src="https://github.com/gwenwindflower.png" width="50px" alt="winnie" /></a>
</p>
<!-- sponsors -->

<p align="center">
  <b>Past Sponsors & Special Thanks:</b>
</p>
<p align="center">
  <a href="https://www.warp.dev" target="_blank"><img src="https://github.com/user-attachments/assets/fae9c70d-51de-43fa-af65-c82228ba67f9" height="50px" alt="Warp logo" /></a>
  &nbsp;&nbsp;
  <a href="https://dub.sh/composio-mcp" target="_blank"><img src="https://ravitemer.github.io/mcphub.nvim/sponsors/composio-logo.png" height="50px" alt="Composio logo" /></a>
  &nbsp;&nbsp;
  <a href="https://vapi.ai" target="_blank"><img src="https://github.com/user-attachments/assets/32b4d458-b2d1-484d-b096-dfb083b44c2c" height="50px" alt="Vapi logo" /></a>
</p>

## 👏 Acknowledgements

- [nui.nvim](https://github.com/MunifTanjim/nui.nvim) for inspiring our text highlighting utilities
- [ravitemer/mcp-registry](https://github.com/ravitemer/mcp-registry) for providing the marketplace registry

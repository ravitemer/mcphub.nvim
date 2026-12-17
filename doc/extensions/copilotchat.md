# CopilotChat Integration

Add MCP capabilities to [CopilotChat.nvim](https://github.com/CopilotC-Nvim/CopilotChat.nvim) by adding it as an extension. CopilotChat now has native function-calling support, making it easy to integrate MCP tools and resources.

## Features

- **Tool Integration**: Register MCP tools as CopilotChat functions with proper schemas
- **Resource Integration**: Register MCP resources as CopilotChat functions for easy access
- **Server Groups**: Functions are organized by MCP server name for better organization
- **Real-time Updates**: Automatic updates in CopilotChat when MCP servers change

## Setup

#### Enable CopilotChat Extension

Add CopilotChat as an extension in your MCPHub configuration:

```lua
require("mcphub").setup({
    extensions = {
        copilotchat = {
            enabled = true,
            convert_tools_to_functions = true,     -- Convert MCP tools to CopilotChat functions
            convert_resources_to_functions = true, -- Convert MCP resources to CopilotChat functions  
            add_mcp_prefix = false,                -- Add "mcp_" prefix to function names
        }
    }
})
```

#### Configuration Options

- **`convert_tools_to_functions`**: When `true`, all MCP tools are registered as CopilotChat functions
- **`convert_resources_to_functions`**: When `true`, all MCP resources are registered as CopilotChat functions
- **`add_mcp_prefix`**: When `true`, adds "mcp_" prefix to all function names (e.g., `mcp_github_get_issue`)

> [!NOTE]
> CopilotChat executes registered functions through its own tool pipeline rather than MCPHub's interactive `auto_approve` confirmation popup. Only enable MCP servers and tools you are comfortable allowing CopilotChat to invoke (or use CopilotChat's own tool confirmation controls).

## Usage

### MCP Tools 

When `convert_tools_to_functions = true`, all MCP tools become available as CopilotChat functions. Functions are automatically organized by server name, making it easy to see all tools from a specific MCP server. Tool names follow the pattern `server_name_tool_name`. Punctuation in the name becomes an underscore. For example, `say_hello` from `local-demo` is selected with `@local_demo_say_hello`.

**Examples:**
- `@neovim_read_file` - Read a file using the neovim server
- `@github_create_issue` - Create a GitHub issue
- `@fetch_fetch` - Fetch web content

![Tool Functions](https://github.com/user-attachments/assets/7c16bc7e-a9df-4afc-9736-2ee6a39919a9)

### MCP Resources 

You can use `#` to access MCP resources as variables in CopilotChat. In addition, when `convert_resources_to_functions = true`, all MCP resources will also be available as CopilotChat functions:

**Examples:**
- `#neovim_Buffer` - Access current buffer content
- `@neovim_Buffer` - Get current buffer content (as a function)

![Resource Functions](https://github.com/user-attachments/assets/7f77bf1e-12b7-4745-a87b-40181a619733)



## Example Workflow

1. **Start CopilotChat** and type `@` to see available functions
2. **Select MCP functions** from your connected servers
3. **Select a tool** with `@github_create_issue`
4. **Include a resource** using its `#` reference, such as `#local_demo_demo_note` for a resource named `demo_note` on `local-demo`.
5. **Browse by server** to select related functions

![Server Groups](https://github.com/user-attachments/assets/adc556bb-7d5f-4d22-820a-a7daeb0ac72c)

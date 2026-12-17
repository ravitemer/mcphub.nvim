# Neovim Server

The Neovim server (`neovim`) is the primary built-in native server that provides live editor & LSP intelligence, interactive diff editing, file operations, terminal access, and Neovim-aware prompts. All tools carry uniform MCP `2025-06-18`+ display `title` and `annotations` (`readOnlyHint`, `destructiveHint`, `idempotentHint`, `openWorldHint`).

> **Using an ACP agent (`codex`, `claude_code`, `gemini_cli`, `opencode`)?** Under the default `bridge.preset = "acp"`, MCPHub automatically exposes the **6 live Neovim tools** (`get_editor_state`, `get_buffer`, `get_diagnostics`, `lsp_query`, `open_location`, `edit_file`) while hiding redundant disk/shell tools (`execute_lua`, `execute_command`, `read_file`, etc.). Set `bridge = { preset = "full" }` to expose all 15 tools over the bridge.

## Live Editor & LSP Tools

### `get_editor_state` — *Get Neovim Editor State* (`readOnlyHint`)
Inspect live Neovim editor state in a single call: current working directory, active buffer path/filetype/cursor/unsaved flag, attached LSP clients, latest visual selection (`'<`..`'>`), all open buffers with diagnostic counts, and active quickfix list entries.

**Parameters:**
- `include_selection` (boolean, optional): Include the latest visual selection from the active buffer (default: `true`)
- `include_quickfix` (boolean, optional): Include quickfix list entries if non-empty (default: `true`)

### `get_buffer` — *Read Live Neovim Buffer* (`readOnlyHint`)
Read the **live in-memory contents** of an open Neovim buffer (including unsaved edits not yet written to disk), formatted with line numbers and a `>` cursor marker. Defaults to the currently active buffer.

**Parameters:**
- `path` (string, optional): File path of an open Neovim buffer (symlink-safe; defaults to the active buffer)
- `bufnr` (integer, optional): Specific Neovim buffer number (takes precedence over `path`)
- `start_line` (integer, optional): 1-based start line (default: `1`)
- `end_line` (integer, optional): 1-based inclusive end line (defaults to up to 500 lines from `start_line`)

### `get_diagnostics` — *Get Live Neovim Diagnostics* (`readOnlyHint`)
Query real-time LSP, compiler, typechecker, and linter diagnostics directly from Neovim (`vim.diagnostic.get`), sorted errors-first with offending source line snippets — works even on unsaved buffers.

**Parameters:**
- `scope` (`"buffer"` | `"workspace"`, optional): Query the active buffer (default) or all open buffers (`"workspace"`). Ignored when `path` is supplied.
- `path` (string, optional): Specific file path to filter diagnostics for (symlink-safe)
- `min_severity` (`"ERROR"` | `"WARN"` | `"INFO"` | `"HINT"`, optional): Minimum severity to include (e.g. `"WARN"` returns errors and warnings)
- `limit` (integer, optional): Maximum diagnostic entries to return (default: `100`)

### `lsp_query` — *Query Live Neovim LSP* (`readOnlyHint`)
Run live Language Server Protocol queries inside Neovim with automatic `symbol` column resolution (no manual 0-based UTF-16 character counting required) and a bounded 5-second timeout.

**Parameters:**
- `action` (string, required): One of `"definition"`, `"references"`, `"type_definition"`, `"implementation"`, `"hover"`, `"document_symbols"`, `"workspace_symbols"`
- `path` (string, optional): File path (defaults to active buffer; optional for `workspace_symbols`)
- `line` (integer, optional): 1-based line number (defaults to cursor line or first occurrence of `symbol`)
- `column` (integer, optional): 1-based column number (automatically resolved when `symbol` is provided)
- `symbol` (string, optional): Symbol name to locate on `line`/buffer for positional queries, or search query for `workspace_symbols`
- `include_declaration` (boolean, optional): Include declaration when `action = "references"` (default: `true`)
- `limit` (integer, optional): Maximum results to return (default: `50`)

### `open_location` — *Jump to Location in Neovim*
Open a file at a specific 1-based line and column in the user's Neovim editor window (non-destructive navigation), and optionally populate Neovim's quickfix list with related locations.

**Parameters:**
- `path` (string, required): File path to open in Neovim
- `line` (integer, optional): 1-based line number (default: `1`)
- `column` (integer, optional): 1-based column number (default: `1`)
- `quickfix` (array, optional): Array of `{ path, line, column?, text? }` items to populate Neovim's quickfix list
- `quickfix_title` (string, optional): Optional quickfix list title

## File & Shell Tools

### `edit_file` — *Edit File Interactively*
Advanced interactive file editing using SEARCH/REPLACE blocks. This is the most sophisticated builtin tool for making precise file modifications.

**Parameters:**
- `path` (string, required): Path to the file to modify
- `diff` (string, required): One or more SEARCH/REPLACE blocks

**SEARCH/REPLACE Format:**
```
<<<<<<< SEARCH
exact content to find
=======
new content to replace with
>>>>>>> REPLACE
```

**Key Features:**
- Interactive diff preview with navigation
- Fuzzy matching when exact content isn't found
- Multiple blocks in a single operation
- Comprehensive feedback including confidence scores
- Smart error handling and suggestions

**Configuration:**
```lua
require("mcphub").setup({
    builtin_tools = {
        edit_file = {
            parser = {
                track_issues = true,              -- Track parsing issues for LLM feedback
                extract_inline_content = true,   -- Handle content on marker lines
            },
            locator = {
                fuzzy_threshold = 0.8,           -- Minimum similarity for fuzzy matches (0.0-1.0)
                enable_fuzzy_matching = true,    -- Allow fuzzy matching when exact fails
            },
            ui = {
                go_to_origin_on_complete = true, -- Jump back to original file on completion
                keybindings = {
                    accept = ".",                 -- Accept current change
                    reject = ",",                 -- Reject current change
                    next = "n",                   -- Next diff
                    prev = "p",                   -- Previous diff
                    accept_all = "ga",           -- Accept all remaining changes
                    reject_all = "gr",           -- Reject all remaining changes
                },
            },
            feedback = {
                include_parser_feedback = true,   -- Include parsing feedback for LLM
                include_locator_feedback = true,  -- Include location feedback for LLM
                include_ui_summary = true,        -- Include UI interaction summary
                ui = {
                    include_session_summary = true,     -- Include session summary in feedback
                    include_final_diff = true,          -- Include final diff in feedback
                    send_diagnostics = true,            -- Include diagnostics after editing
                    wait_for_diagnostics = 500,         -- Wait time for diagnostics (ms)
                    diagnostic_severity = vim.diagnostic.severity.WARN, -- Min severity to include
                },
            },
        },
    },
})
```

For scenarios where interactive diff is not necessary , You can `autoApprove` the `edit_file` or `write_file` tool in the UI with `a` or by editing the `servers.json` file.

### `write_file`
Write content to a file with interactive diff preview.

**Parameters:**
- `path` (string, required): Path to the file to write
- `content` (string, required): Content to write to the file

**Features:**
- Shows interactive diff before applying changes
- Creates directories if they don't exist
- Respects `auto_approve` configuration


### `read_file`
Read contents of a file with optional line range selection.

**Parameters:**
- `path` (string, required): Path to the file to read
- `start_line` (number, optional): Start reading from this line (1-based, default: 1)
- `end_line` (number, optional): Read until this line inclusive (default: -1 for end of file)

### `read_multiple_files`
Read contents of multiple files in parallel for efficient batch operations.

**Parameters:**
- `paths` (array of strings, required): Array of file paths to read

### `move_item`
Move or rename files and directories.

**Parameters:**
- `path` (string, required): Source path
- `new_path` (string, required): Destination path

### `delete_items`
Delete multiple files or directories safely.

**Parameters:**
- `paths` (array of strings, required): Array of paths to delete


### `find_files`
Search for files using glob patterns with comprehensive filtering.

**Parameters:**
- `pattern` (string, required): Search pattern (e.g., "*.lua", "**/*.md")
- `path` (string, optional): Directory to search in (default: ".")
- `recursive` (boolean, optional): Search recursively (default: true)

### `list_directory`
List files and directories with detailed information.

**Parameters:**
- `path` (string, optional): Directory path to list (default: ".")


### `execute_command`
Execute shell commands with full output capture and error handling.

**Parameters:**
- `command` (string, required): Shell command to execute
- `cwd` (string, required): Working directory for the command

**Features:**
- Captures both stdout and stderr
- Reports exit codes
- Environment inherited from Neovim
- Async execution with progress feedback

**Example:**
```json
{
    "command": "npm test",
    "cwd": "/path/to/project"
}
```

### `execute_lua`
Execute Lua code directly in Neovim using `nvim_exec2`.

**Parameters:**
- `code` (string, required): Lua code to execute

**Features:**
- Full access to Neovim API
- Output capture and formatting
- Error handling with stack traces
- Support for complex data structures

## Resources

#### Buffer Information (`neovim://buffer`)
Comprehensive information about the currently active buffer.

**Provides:**
- Buffer metadata (name, number, line count)
- Full buffer content with line numbers
- Cursor position indicator
- Buffer marks
- Quickfix entries for the buffer

**Content Format:**
```
## Buffer Information
Name: /path/to/file.lua
Bufnr: 42
Lines: 156
Cursor: line 15

## Buffer Content
> 15 │ local function example()
  16 │     return "hello"
  17 │ end

## Marks
a: line 10, col 5: local variable = value

## Quickfix Entries
25 │ print("debug message")
   └─ Debug statement found
```

#### Environment Information (`neovim://workspace`)
Comprehensive workspace and system information for context-aware assistance.

**Provides:**
- System information (OS, hostname, memory)
- Workspace details (current directory, git status)
- Neovim buffer states (visible, loaded files)
- File structure overview
- Environment variables and shell info

**Content Format:**
```xml
<environment_details>
## System Information
OS: Linux (x86_64)
Hostname: development-machine
User: developer
Shell: /bin/zsh
Memory: 16.00 GB total, 8.45 GB free

## Workspace
Current Directory: /home/dev/project
Git Repository: Yes
Files: 127

## Workspace Files
main.lua (file, 2.45KB)
config/ (directory, 0.00KB)

## Neovim Visible Files
src/main.lua (active)
test/spec.lua
README.md

## Neovim Loaded Files
.gitignore
package.json
</environment_details>
```

#### LSP Diagnostics

#### Current File Diagnostics (`neovim://diagnostics/buffer`)
LSP diagnostics for the currently active buffer.

**Provides:**
- Error, warning, info, and hint diagnostics
- Line and column positions
- Source information (ESLint, typescript, etc.)
- Diagnostic codes and messages

#### Workspace Diagnostics (`neovim://diagnostics/workspace`)
LSP diagnostics across all open buffers.

**Provides:**
- Diagnostics grouped by file
- Complete workspace health overview
- Cross-file issue tracking

## Prompts

### `fix_diagnostics` — *Fix Neovim Diagnostics*
Pulls live LSP/linter diagnostics from the active buffer (or all open buffers when `scope = "workspace"`), sorted errors-first, and asks the assistant to explain root causes and apply clean fixes via `edit_file`.

**Arguments:**
- `scope` (optional): `"buffer"` (default) or `"workspace"`

### `review_unsaved` — *Review Unsaved Buffer Changes*
Uses Neovim's built-in `vim.diff` to compute unified diffs of all modified/unsaved buffers against disk and asks the assistant to review them for bugs, edge cases, and regressions before saving.

### `explain_cursor` — *Explain Code at Cursor*
Captures the active file, cursor line (`>`), visual selection (if present), and ±25 lines of surrounding context for a focused explanation of how the code works and any subtle edge cases.


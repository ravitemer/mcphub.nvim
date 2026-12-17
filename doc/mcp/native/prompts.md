# Adding Prompts

Prompts create interactive conversations with role-based messaging. They help guide LLMs through specific tasks by setting up context and examples.

## Prompt Definition
```lua
---@class MCPPrompt
---@field name? string Prompt identifier
---@field title? string Optional human-readable display title (MCP 2025-06-18+)
---@field description? string|fun():string Prompt description
---@field arguments? MCPPromptArgument[]|fun():MCPPromptArgument[] List of arguments
---@field handler fun(req: PromptRequest, res: PromptResponse) Implementation

---@class MCPPromptArgument
---@field name string Argument name
---@field description? string Argument description
---@field required? boolean Whether argument is required
---@field default? string Default value
```

#### Request Context
```lua
---@class PromptRequest
---@field params table<string,string> Argument values
---@field prompt MCPPrompt Complete prompt definition
---@field server NativeServer Server instance
---@field caller table Additional context from caller
---@field editor_info EditorInfo Current editor state
```

#### Response Builder
```lua
---@class PromptResponse
---@field system fun(): PromptResponse Start system message
---@field user fun(): PromptResponse Start user message
---@field llm fun(): PromptResponse Start LLM message
---@field text fun(text: string): PromptResponse Add text content
---@field image fun(data: string, mime: string): PromptResponse Add image
---@field resource fun(resource: MCPResourceContent): PromptResponse Add resource
---@field error fun(message: string, details?: table): table Send error
---@field send fun(result?: table): table Send final response
```

## Examples

### Basic Example

Here's a simple chat prompt:

```lua
mcphub.add_prompt("example", {
    name = "chat",
    description = "Start a friendly chat",
    
    -- Optional arguments
    arguments = {
        {
            name = "topic",
            description = "What to chat about",
            required = true
        }
    },
    
    -- Prompt handler
    handler = function(req, res)
        return res
            -- Set behavior
            :system()
            :text("You are a friendly chat assistant.\n" ..
                  "Topic: " .. req.params.topic)
            
            -- Add example interaction
            :user()
            :text("Tell me about " .. req.params.topic)
            :llm()
            :text("I'd love to discuss " .. req.params.topic)
            
            -- Send prompt
            :send()
    end
})
```

### Real Example: Neovim's `review_unsaved` Prompt

Here's how the built-in Neovim server computes a live unified diff of unsaved in-memory buffer changes using `vim.diff`:

```lua
mcphub.add_prompt("neovim", {
    name = "review_unsaved",
    title = "Review Unsaved Buffer Changes",
    description = "Review all unsaved in-memory Neovim buffer changes (diffed against disk) before saving",
    handler = function(req, res)
        local buffers = (req.editor_info and req.editor_info.buffers) or {}
        local diffs = {}

        for _, b in ipairs(buffers) do
            if b.is_modified and vim.api.nvim_buf_is_valid(b.bufnr) then
                local live_text = table.concat(vim.api.nvim_buf_get_lines(b.bufnr, 0, -1, false), "\n") .. "\n"
                local disk_text = vim.fn.filereadable(b.filename) == 1
                        and (table.concat(vim.fn.readfile(b.filename), "\n") .. "\n")
                    or ""
                local ok, unified = pcall(vim.diff, disk_text, live_text, { result_type = "unified" })
                if ok and unified ~= "" then
                    table.insert(diffs, string.format("### %s\n```diff\n%s```", b.filename, unified))
                end
            end
        end

        if #diffs == 0 then
            return res:user():text("No unsaved buffer modifications in Neovim."):send()
        end

        return res
            :user()
            :text("Please review these unsaved Neovim changes for bugs and edge cases:\n\n" .. table.concat(diffs, "\n\n"))
            :send()
    end,
})
```

*(The built-in `neovim` server also ships with `fix_diagnostics` and `explain_cursor` prompts — see [Neovim Server](/mcp/builtin/neovim#prompts).)*

## Advanced Features

#### Dynamic Arguments

Arguments can be generated dynamically:

```lua
mcphub.add_prompt("git", {
    name = "commit_help",
    description = "Help write a commit message",
    arguments = function()
        -- Get git branches
        local branches = vim.fn.systemlist("git branch --format='%(refname:short)'")
        
        return {
            {
                name = "type",
                description = "Commit type",
                required = true,
                -- Provide standard options
                default = "feat",
                enum = {
                    "feat", "fix", "docs", "style",
                    "refactor", "test", "chore"
                }
            },
            {
                name = "branch",
                description = "Target branch",
                -- Use actual branches
                enum = branches
            }
        }
    end,
    handler = function(req, res)
        return res
            :system()
            :text(string.format(
                "Help write a %s commit for branch: %s",
                req.params.type,
                req.params.branch
            ))
            :send()
    end
})
```

#### Rich Content

Prompts can include images and resources:

```lua
mcphub.add_prompt("editor", {
    name = "review_code",
    arguments = {
        {
            name = "style",
            description = "Review style",
            enum = { "brief", "detailed" }
        }
    },
    handler = function(req, res)
        -- Get current buffer
        local buf = req.editor_info.last_active
        if not buf then
            return res:error("No active buffer")
        end
        
        -- Generate code overview
        local overview = generate_overview(buf)
        
        return res
            -- Set review context
            :system()
            :text("You are a code reviewer.\n" ..
                  "Style: " .. req.params.style)
            
            -- Add code visualization
            :image(overview, "image/png")
            :text("Above is a visualization of the code structure.")
            
            -- Add relevant resources
            :resource({
                uri = "neovim://diagnostics/buffer",
                mimeType = "text/plain"
            })
            :text("Above are the current diagnostics.")
            
            -- Send prompt
            :send()
    end
})
```

#### Context-Aware Prompts

Adapt to different chat plugins:

```lua
mcphub.add_prompt("context", {
    name = "explain_code",
    handler = function(req, res)
        -- Start with base behavior
        res:system()
           :text("You are a code explanation assistant.")
        
        -- Add context based on caller
        if req.caller.type == "codecompanion" then
            -- Add CodeCompanion chat context
            local chat = req.caller.codecompanion.chat
            res:text("\nPrevious discussion:\n" .. chat.history)
            
        elseif req.caller.type == "avante" then
            -- Add Avante code context
            local code = req.caller.avante.code
            res:text("\nSelected code:\n" .. code)
        end
        
        -- Add example interactions
        res:user()
           :text("Explain this code")
           :llm()
           :text("I'll explain the code in detail...")
        
        return res:send()
    end
})
```


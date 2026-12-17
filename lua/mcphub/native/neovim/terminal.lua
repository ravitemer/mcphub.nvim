local api = vim.api
local mcphub = require("mcphub")
local uv = vim.uv or vim.loop

-- Tool to execute Lua code using nvim_exec2
mcphub.add_tool("neovim", {
    name = "execute_lua",
    title = "Execute Neovim Lua",
    description = [[Execute Lua code in Neovim using nvim_exec2 with lua heredoc.]],
    annotations = {
        readOnlyHint = false,
        destructiveHint = true,
        idempotentHint = false,
        openWorldHint = false,
    },
    inputSchema = {
        type = "object",
        properties = {
            code = {
                type = "string",
                description = [[
Lua code to execute:

String Formatting Guide:
1. Newlines in Code:
   - Use \n for new lines in your code
   - Example: "local x = 1\nprint(x)"

2. Newlines in Output:
   - Use \\n when you want to print newlines
   - Example: print('Line 1\\nLine 2')

3. Complex Data:
   - Use vim.print() for formatted output
   - Use vim.inspect() for complex structures
   - Both handle escaping automatically

4. String Concatenation:
   - Prefer '..' over string.format()
   - Example: print('Count: ' .. vim.api.nvim_buf_line_count(0))
          ]],
            },
        },
        required = { "code" },
    },
    handler = function(req, res)
        local code = req.params.code
        if not code then
            return res:error("code field is required.")
        end

        -- Pick a heredoc terminator guaranteed not to appear in the user code
        local marker = "MCPHUB_LUA_EOF"
        local suffix = 0
        while code:find(marker, 1, true) do
            suffix = suffix + 1
            marker = "MCPHUB_LUA_EOF_" .. tostring(suffix)
        end

        local src = string.format("lua << %s\n%s\n%s", marker, code, marker)

        -- Execute with output capture
        local result = api.nvim_exec2(src, { output = true })

        if result.output and result.output ~= "" then
            return res:text(result.output):send()
        else
            return res:text("Code executed successfully. (No output)"):send()
        end
    end,
})

-- Tool to execute shell commands using jobstart
mcphub.add_tool("neovim", {
    name = "execute_command",
    title = "Run Shell Command",
    description = [[Execute a shell command using vim.fn.jobstart and return the result.
    
Command Execution Guide:
1. Commands run in a separate process
2. Output is captured and returned when command completes
3. Environment is inherited from Neovim
4. Working directory must be specified]],

    inputSchema = {
        type = "object",
        properties = {
            command = {
                type = "string",
                description = 'Shell command to execute (e.g. "ls -la")',
            },
            cwd = {
                type = "string",
                description = "Working directory for the command",
                default = ".",
            },
        },
        required = { "command", "cwd" },
    },
    annotations = {
        readOnlyHint = false,
        destructiveHint = true,
        idempotentHint = false,
        openWorldHint = true,
    },
    handler = function(req, res)
        local command = req.params.command
        local cwd = req.params.cwd

        if not command or command == "" then
            return res:error("command field is required and cannot be empty.")
        end

        if not cwd or cwd == "" then
            return res:error("cwd field is required and cannot be empty.")
        end

        local absolute_path = vim.fs.normalize(vim.fn.fnamemodify(vim.fn.expand(cwd), ":p"))
        if #absolute_path > 1 then
            absolute_path = absolute_path:gsub("/+$", "")
        end

        -- Check if the directory exists
        local stat = uv.fs_stat(absolute_path)
        if not stat then
            return res:error("Directory does not exist: " .. cwd)
        end

        -- Make sure it's a directory
        if stat.type ~= "directory" then
            return res:error("Path is not a directory: " .. cwd)
        end
        local output = ""
        local stderr_output = ""

        local options = {
            cwd = absolute_path,
            on_stdout = function(_, data)
                if data then
                    for _, line in ipairs(data) do
                        if line ~= "" then
                            output = output .. line .. "\n"
                        end
                    end
                end
            end,
            on_stderr = function(_, data)
                if data then
                    for _, line in ipairs(data) do
                        if line ~= "" then
                            stderr_output = stderr_output .. line .. "\n"
                        end
                    end
                end
            end,
            on_exit = function(_, exit_code)
                local result = ""

                -- Add command information
                result = result .. "Command: " .. command .. "\n"
                result = result .. "Working Directory: " .. absolute_path .. "\n"
                result = result .. "Exit Code: " .. exit_code .. "\n"

                -- Add stdout if there's any output
                if output ~= "" then
                    result = result .. "Output:\n\n" .. output
                end

                -- Add stderr if there's any error output
                if stderr_output ~= "" then
                    result = result .. "\nError Output:\n" .. stderr_output
                end

                -- If no output was captured at all
                if output == "" and stderr_output == "" then
                    result = result .. "Command completed with no output."
                end

                res:text(result):send()
            end,
        }

        -- Start the job
        local job_id = vim.fn.jobstart(command, options)

        if job_id <= 0 then
            local error_msg
            if job_id == 0 then
                error_msg = "Invalid arguments for jobstart"
            else -- job_id == -1
                error_msg = "Command is not executable"
            end
            return res:error(error_msg)
        end
    end,
})

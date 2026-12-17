local M = {}
local async = require("mcphub.utils.async")
local shared = require("mcphub.extensions.shared")

--- CodeCompanion v20+ expects chat:add_tool_output(tool, { content = ... }).
---@return boolean
local function uses_table_tool_output()
    local ok, codecompanion = pcall(require, "codecompanion")
    if not ok or type(codecompanion) ~= "table" then
        return false
    end
    local version = type(codecompanion.version) == "function" and codecompanion.version() or nil
    local major = type(version) == "string" and tonumber(version:match("^v?(%d+)")) or nil
    return major ~= nil and major >= 20
end

--- Version-safe image attachment helper across CodeCompanion v18, v19, and v20+.
---@param chat any
---@param image table
---@param opts? table
function M.add_image_to_chat(chat, image, opts)
    if not chat then
        return
    end
    if type(chat.add_image_message) == "function" then
        chat:add_image_message(image, opts)
        return
    end
    local ok, helpers = pcall(require, "codecompanion.interactions.chat.helpers")
    if ok and type(helpers) == "table" and type(helpers.add_image) == "function" then
        helpers.add_image(chat, image, opts)
        return
    end
    local legacy_ok, legacy_helpers = pcall(require, "codecompanion.strategies.chat.helpers")
    if legacy_ok and type(legacy_helpers) == "table" and type(legacy_helpers.add_image) == "function" then
        legacy_helpers.add_image(chat, image, opts)
    end
end

--- Core MCP tool execution logic
---@param params MCPHub.ToolCallArgs | MCPHub.ResourceAccessArgs
---@param agent CodeCompanion.Agent The Editor tool
---@param output_handler function Callback for asynchronous calls
---@param context MCPHub.ToolCallContext
---@return nil|{ status: "success"|"error", data: string }
function M.execute_mcp_tool(params, agent, output_handler, context)
    context = context or {}
    local safe_output = type(output_handler) == "function" and output_handler or function() end
    ---@diagnostic disable-next-line: missing-parameter
    async.run(function()
        local run_ok, run_err = pcall(function()
            -- Reuse existing validation logic
            local parsed_params = shared.parse_params(params, context.action)
            if #parsed_params.errors > 0 then
                return safe_output({
                    status = "error",
                    data = table.concat(parsed_params.errors, "\n"),
                })
            end

            local result = shared.handle_auto_approval_decision(parsed_params)

            if result.error then
                return safe_output({
                    status = "error",
                    data = result.error,
                })
            end

            local hub = require("mcphub").get_hub_instance()
            if not hub then
                return safe_output({
                    status = "error",
                    data = "MCP Hub is not ready yet",
                })
            end

            -- Call appropriate hub method
            if parsed_params.action == "access_mcp_resource" then
                hub:access_resource(parsed_params.server_name, parsed_params.uri, {
                    caller = {
                        type = "codecompanion",
                        codecompanion = agent,
                        auto_approve = result.approve,
                    },
                    parse_response = true,
                    callback = function(res, err)
                        if err or not res then
                            safe_output({
                                status = "error",
                                data = err and tostring(err)
                                    or ("No response from accessing the resource " .. parsed_params.uri),
                            })
                        else
                            safe_output({ status = "success", data = res })
                        end
                    end,
                })
            elseif parsed_params.action == "use_mcp_tool" then
                hub:call_tool(parsed_params.server_name, parsed_params.tool_name, parsed_params.arguments, {
                    caller = {
                        type = "codecompanion",
                        codecompanion = agent,
                        auto_approve = result.approve,
                    },
                    parse_response = true,
                    callback = function(res, err)
                        if err or not res then
                            safe_output({
                                status = "error",
                                data = err and tostring(err) or "No response from tool call",
                            })
                        elseif res.error then
                            safe_output({ status = "error", data = res.error })
                        else
                            safe_output({ status = "success", data = res })
                        end
                    end,
                })
            else
                return safe_output({
                    status = "error",
                    data = "Invalid action type: " .. parsed_params.action,
                })
            end
        end)
        if not run_ok then
            safe_output({
                status = "error",
                data = tostring(run_err),
            })
        end
    end)
end

---@param display_name string
---@param tool CodeCompanion.Agent.Tool
---@param chat any
---@param llm_msg string
---@param is_error boolean
---@param has_function_calling boolean
---@param opts MCPHub.Extensions.CodeCompanionConfig
---@param user_msg string?
---@param images table
-- Helper function for tool output formatting
local function add_tool_output(
    display_name,
    tool,
    chat,
    llm_msg,
    is_error,
    has_function_calling,
    opts,
    user_msg,
    images
)
    local config = require("codecompanion.config")
    local show_result_in_chat = opts.show_result_in_chat == true
    local text = llm_msg
    local formatted_name = opts.format_tool and opts.format_tool(display_name, tool) or display_name

    if has_function_calling then
        local display = (user_msg or show_result_in_chat or is_error) and (user_msg or text)
            or string.format("**`%s` Tool**: Successfully finished", formatted_name)
        if uses_table_tool_output() then
            chat:add_tool_output(tool, { content = text })
            if show_result_in_chat or is_error or #images > 0 then
                chat:add_buf_message({
                    role = config.constants.LLM_ROLE,
                    content = display,
                }, {
                    type = chat.MESSAGE_TYPES and chat.MESSAGE_TYPES.TOOL_MESSAGE or nil,
                })
            end
        else
            chat:add_tool_output(tool, text, display)
        end
        for _, image in ipairs(images) do
            M.add_image_to_chat(chat, image)
        end
    else
        if show_result_in_chat or is_error then
            chat:add_buf_message({
                role = config.constants.USER_ROLE,
                content = text,
            })
        else
            chat:add_message({
                role = config.constants.USER_ROLE,
                content = text,
            })
            chat:add_buf_message({
                role = config.constants.USER_ROLE,
                content = string.format("I've shared the result of the `%s` tool with you.\n", formatted_name),
            })
        end
    end
end

---@param display_name string
---@param has_function_calling boolean
---@param opts MCPHub.Extensions.CodeCompanionConfig
---@return {error: function, success: function}
function M.create_output_handlers(display_name, has_function_calling, opts)
    return {
        ---@param self CodeCompanion.Agent.Tool
        ---@param agent CodeCompanion.Agent
        ---@param stderr table The error output from the command
        error = function(self, agent, cmd, stderr)
            -- v19 passes (tool, output, { tools, cmd }) instead of four arguments.
            if stderr == nil and type(cmd) == "table" and cmd.tools then
                agent, stderr = cmd.tools, agent or {}
            end
            local err_val = has_function_calling and (type(stderr) == "table" and stderr[#stderr] or stderr)
                or (type(cmd) == "table" and cmd[#cmd] or cmd)
            ---@diagnostic disable-next-line: cast-local-type
            agent = has_function_calling and agent or self
            if not agent or not agent.chat then
                return
            end
            if err_val == nil then
                err_val = ""
            elseif type(err_val) == "table" then
                err_val = vim.inspect(err_val)
            else
                err_val = tostring(err_val)
            end
            local formatted_name = opts.format_tool and opts.format_tool(display_name, self) or display_name
            local err_msg = string.format(
                [[**`%s` Tool**: Failed with the following error:

````
%s
````
]],
                formatted_name,
                err_val
            )
            add_tool_output(display_name, self, agent.chat, err_msg, true, has_function_calling, opts, nil, {})
        end,

        ---@param self CodeCompanion.Agent.Tool
        ---@param agent CodeCompanion.Agent
        ---@param cmd table The command that was executed
        ---@param stdout table The output from the command
        success = function(self, agent, cmd, stdout)
            -- v19 passes (tool, output, { tools, cmd }) instead of four arguments.
            if stdout == nil and type(cmd) == "table" and cmd.tools then
                agent, stdout = cmd.tools, agent or {}
            end
            local image_cache = require("mcphub.utils.image_cache")
            ---@type MCPResponseOutput|nil
            local result = has_function_calling and (type(stdout) == "table" and stdout[#stdout] or nil)
                or (type(cmd) == "table" and cmd[#cmd] or nil)
            ---@diagnostic disable-next-line: cast-local-type
            agent = has_function_calling and agent or self
            if not agent or not agent.chat then
                return
            end
            result = type(result) == "table" and result or {}
            local formatted_name = opts.format_tool and opts.format_tool(display_name, self) or display_name
            local to_llm = nil
            local to_user = nil
            local images = {}

            if result.text and result.text ~= "" then
                to_llm = string.format(
                    [[**`%s` Tool**: Returned the following:

````
%s
````]],
                    formatted_name,
                    result.text
                )
            end

            if result.images and #result.images > 0 then
                for idx, image in ipairs(result.images) do
                    local save_ok, cached_file_path = pcall(image_cache.save_image, image.data, image.mimeType)
                    if not save_ok then
                        cached_file_path = nil
                    end
                    local id = cached_file_path or string.format("mcp-%s-%d", os.time(), idx)
                    table.insert(images, {
                        id = id,
                        base64 = image.data,
                        mimetype = image.mimeType,
                        cached_file_path = cached_file_path,
                    })
                end

                if not to_llm then
                    to_llm = string.format(
                        [[**`%s` Tool**: Returned the following:
````
%s
````]],
                        formatted_name,
                        string.format("%d image%s returned", #result.images, #result.images > 1 and "s" or "")
                    )
                end

                to_user = to_llm .. (#images > 0 and string.format("\n\n#### Preview Images\n") or "")
                for _, image in ipairs(images) do
                    local file = image.cached_file_path
                    if file then
                        local file_name = vim.fn.fnamemodify(file, ":t")
                        to_user = to_user .. string.format("\n![%s](%s)\n", file_name, vim.fn.fnameescape(file))
                    else
                        to_user = to_user .. "\n![Image not saved properly]()\n"
                    end
                end
            end

            local fallback_to_llm = string.format("**`%s` Tool**: Completed with no output", formatted_name)
            if opts.show_result_in_chat == false and not to_user then
                to_user = string.format("**`%s` Tool**: Successfully finished", formatted_name)
            end
            add_tool_output(
                display_name,
                self,
                agent.chat,
                to_llm or fallback_to_llm,
                false,
                has_function_calling,
                opts,
                to_user,
                images
            )
        end,
    }
end

return M

local M = {}
local core = require("mcphub.extensions.codecompanion.core")
local mcphub = require("mcphub")

local shared = require("mcphub.extensions.shared")

function M.register()
    local ok, config = pcall(require, "codecompanion.config")
    if not ok then
        return
    end
    local hub = mcphub.get_hub_instance()
    if not hub then
        return
    end

    local prompts = hub:get_prompts()
    local slash_commands = (
        config.interactions
        and config.interactions.chat
        and config.interactions.chat.slash_commands
    ) or (config.strategies and config.strategies.chat and config.strategies.chat.slash_commands)
    if type(slash_commands) ~= "table" then
        return
    end

    -- Remove existing MCP slash commands
    for key, value in pairs(slash_commands) do
        if type(value) == "table" then
            local id = value.id or ""
            if value._mcphub or id:sub(1, 3) == "mcp" then
                slash_commands[key] = nil
            end
        end
    end

    -- Add current prompts as slash commands
    for _, prompt in ipairs(prompts) do
        local server_name = prompt.server_name
        local prompt_name = prompt.name or ""
        local description = prompt.description or ""
        description = description:gsub("\n", " ")
        description = prompt_name .. " (" .. description .. ")"

        local arguments = prompt.arguments or {}
        if type(arguments) == "function" then
            local args_ok, args = pcall(arguments, prompt)
            if args_ok then
                arguments = args or {}
            else
                vim.notify("Error in arguments function: " .. (args or ""), vim.log.levels.ERROR)
                arguments = {}
            end
        end

        local cmd_key = "mcp:" .. prompt_name
        if slash_commands[cmd_key] ~= nil then
            local scoped_base = "mcp:" .. server_name .. ":" .. prompt_name
            cmd_key = scoped_base
            local suffix = 2
            while slash_commands[cmd_key] ~= nil do
                cmd_key = string.format("%s_%d", scoped_base, suffix)
                suffix = suffix + 1
            end
        end

        slash_commands[cmd_key] = {
            _mcphub = true,
            id = "mcp" .. server_name .. prompt_name,
            description = description,
            callback = function(self)
                shared.collect_arguments(arguments, function(values)
                    -- Sync call - blocks UI (can't use async in slash_commands yet)
                    local response, err = hub:get_prompt(server_name, prompt_name, values, {
                        caller = {
                            type = "codecompanion",
                            codecompanion = self,
                            meta = {
                                is_within_slash_command = true,
                            },
                        },
                        parse_response = true,
                    })

                    if err or not response then
                        if err then
                            vim.notify("Error in slash command: " .. tostring(err), vim.log.levels.ERROR)
                        else
                            vim.notify("Prompt cancelled", vim.log.levels.INFO)
                        end
                        return
                    end

                    local messages = response.messages or {}
                    local text_messages = 0

                    for i, message in ipairs(messages) do
                        local output = message.output or {}
                        local mapped_role = message.role == "assistant" and config.constants.LLM_ROLE
                            or message.role == "system" and config.constants.SYSTEM_ROLE
                            or config.constants.USER_ROLE

                        if output.text and output.text ~= "" then
                            text_messages = text_messages + 1
                            -- If last message is from user, add it to prompt input (v20+) or chat buffer
                            if i == #messages and mapped_role == config.constants.USER_ROLE then
                                if self.prompt and type(self.prompt.add) == "function" then
                                    self.prompt:add({ content = output.text })
                                else
                                    self:add_buf_message({
                                        role = mapped_role,
                                        content = output.text,
                                    })
                                end
                            else
                                self:add_message({
                                    role = mapped_role,
                                    content = output.text,
                                })
                            end
                        end

                        -- Handle images
                        if output.images and #output.images > 0 then
                            for idx, image in ipairs(output.images) do
                                local id = string.format("mcp-%s-%d", os.time(), idx)
                                core.add_image_to_chat(self, {
                                    id = id,
                                    base64 = image.data,
                                    mimetype = image.mimeType,
                                }, { role = mapped_role })
                            end
                        end
                    end

                    vim.notify(
                        string.format(
                            "%s message%s added successfully",
                            text_messages,
                            text_messages == 1 and "" or "s"
                        ),
                        vim.log.levels.INFO
                    )
                end)
            end,
        }
    end
end

--- Setup MCP prompts as CodeCompanion slash commands
---@param opts MCPHub.Extensions.CodeCompanionConfig
function M.setup(opts)
    if not opts.make_slash_commands then
        return
    end

    vim.schedule(function()
        M.register()
    end)
    mcphub.on(
        { "servers_updated", "prompt_list_changed" },
        vim.schedule_wrap(function()
            M.register()
        end)
    )
end

return M

local M = {}
local core = require("mcphub.extensions.codecompanion.core")
local mcphub = require("mcphub")

local function make_safe_segment(str)
    if type(str) ~= "string" then
        return ""
    end
    local safe = str:gsub("[^%w_%-]", "_"):gsub("_+", "_"):gsub("^_+", ""):gsub("_+$", "")
    return safe
end

--- Build a readable, collision-free resource identifier: `mcp:<server>:<name>` (with `_2`, `_3`, ... on duplicates).
---@param resource table
---@param used_ids table<string, boolean>
---@return string
function M.build_resource_id(resource, used_ids)
    local server_seg = make_safe_segment(resource.server_name)
    if server_seg == "" then
        server_seg = "server"
    end
    local name_seg = make_safe_segment(resource.name)
    if name_seg == "" then
        local tail = type(resource.uri) == "string" and (resource.uri:match("([^/]+)$") or resource.uri) or ""
        name_seg = make_safe_segment(tail)
    end
    if name_seg == "" then
        name_seg = "resource"
    end
    local base_id = string.format("mcp:%s:%s", server_seg, name_seg)
    local var_id = base_id
    local suffix = 2
    while used_ids[var_id] do
        var_id = string.format("%s_%d", base_id, suffix)
        suffix = suffix + 1
    end
    used_ids[var_id] = true
    return var_id
end

---@param config table
---@return table|nil
local function get_variables_table(config)
    local interactions = config.interactions
    local strategies = config.strategies
    return (interactions and interactions.shared and interactions.shared.editor_context)
        or (interactions and interactions.chat and interactions.chat.editor_context)
        or (interactions and interactions.chat and interactions.chat.variables)
        or (strategies and strategies.chat and strategies.chat.variables)
end

---@param opts MCPHub.Extensions.CodeCompanionConfig
function M.register(opts)
    local hub = mcphub.get_hub_instance()
    if not hub then
        return
    end

    local resources = hub:get_resources()
    local ok, config = pcall(require, "codecompanion.config")
    if not ok then
        return
    end

    -- Support CodeCompanion v19/v20 editor_context, v18 interactions.chat.variables,
    -- and legacy strategies.chat.variables (#275, #278, #280, #292).
    local cc_variables = get_variables_table(config)
    if type(cc_variables) ~= "table" then
        return
    end

    -- Remove existing MCP variables
    for key, value in pairs(cc_variables) do
        if
            type(value) == "table" and (value._mcphub or (type(value.id) == "string" and value.id:sub(1, 3) == "mcp"))
        then
            cc_variables[key] = nil
        end
    end

    local added_resources = {}
    local used_ids = {}
    -- Add current resources as variables / editor context
    for _, resource in ipairs(resources) do
        local server_name = resource.server_name
        local uri = resource.uri
        local description = (resource.description or ""):gsub("\n", " ")
        if description ~= "" then
            description = string.format("%s (%s)", description, uri)
        else
            description = uri
        end
        local var_id = M.build_resource_id(resource, used_ids)
        cc_variables[var_id] = {
            _mcphub = true,
            opts = { interactions = { "chat" } },
            id = "mcp" .. server_name .. uri,
            description = description,
            hide_in_help_window = true,
            callback = function(self)
                -- Sync call - blocks UI (can't use async in variables yet)
                local result, err = hub:access_resource(server_name, uri, {
                    caller = {
                        type = "codecompanion",
                        codecompanion = self,
                        meta = {
                            is_within_variable = true,
                        },
                    },
                    parse_response = true,
                })

                if err or not result then
                    return string.format("Accessing resource failed (%s): %s", uri, tostring(err or "no response"))
                end

                -- Handle images
                if result.images and #result.images > 0 then
                    local chat = self and (self.chat or self.Chat or self)
                    for idx, image in ipairs(result.images) do
                        local id = string.format("mcp-%s-%d", os.time(), idx)
                        core.add_image_to_chat(chat, {
                            id = id,
                            base64 = image.data,
                            mimetype = image.mimeType,
                        })
                    end
                end

                return result.text or ""
            end,
        }
        table.insert(added_resources, var_id)
    end

    -- Update syntax highlighting for variables
    M.update_variable_syntax(added_resources)
end
-- Setup MCP resources as CodeCompanion variables
---@param opts MCPHub.Extensions.CodeCompanionConfig
function M.setup(opts)
    if not opts.make_vars then
        return
    end
    vim.schedule(function()
        M.register(opts)
    end)
    mcphub.on(
        { "servers_updated", "resource_list_changed" },
        vim.schedule_wrap(function()
            M.register(opts)
        end)
    )
end

--- Update syntax highlighting for variables / editor context
---@param resources string[]
function M.update_variable_syntax(resources)
    vim.schedule(function()
        for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
            if
                vim.api.nvim_buf_is_valid(bufnr)
                and (vim.bo[bufnr].filetype == "codecompanion" or vim.bo[bufnr].filetype == "codecompanion_chat_input")
            then
                local hl_group = (
                    vim.bo[bufnr].filetype == "codecompanion_chat_input"
                    or vim.fn.hlexists("CodeCompanionChatEditorContext") == 1
                )
                        and "CodeCompanionChatEditorContext"
                    or "CodeCompanionChatVariable"
                vim.api.nvim_buf_call(bufnr, function()
                    for _, resource in ipairs(resources) do
                        vim.cmd.syntax("match " .. hl_group .. ' "#{' .. resource .. '}"')
                        vim.cmd.syntax("match " .. hl_group .. ' "#{' .. resource .. '}{[^}]*}"')
                    end
                end)
            end
        end
    end)
end

return M

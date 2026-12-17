local State = require("mcphub.state")
local prompt_utils = require("mcphub.utils.prompt")

-- Installer definitions and helpers
local Installers = {
    avante = {
        name = "Avante",
        check = function()
            local ok = pcall(require, "avante")
            return ok
        end,
        create_native_server = function(self)
            local guide = prompt_utils.get_native_server_prompt()
            if not guide then
                vim.notify("Native server guide not available", vim.log.levels.ERROR)
                return
            end
            local sidebar = require("avante").get()
            sidebar:new_chat()
            sidebar:add_chat_history({
                role = "user",
                content = guide,
            }, {
                visible = false,
            })
            local api = require("avante.api")
            api.ask({
                question = "I have provided you a guide to create Lua native MCP servers for mcphub.nvim plugin. My Neovim config directory is '"
                    .. vim.fn.stdpath("config")
                    .. "'. Once you understood the guide thoroughly, please ask me what kind of server, tools, or resources I want to create.",
                without_selection = true,
            })
        end,
    },
    codecompanion = {
        name = "CodeCompanion",
        check = function()
            local ok = pcall(require, "codecompanion")
            return ok
        end,
        create_native_server = function(self)
            local guide = prompt_utils.get_native_server_prompt()
            if not guide then
                vim.notify("Native server guide not available", vim.log.levels.ERROR)
                return
            end
            local cc_chat = require("codecompanion").chat()
            if not cc_chat then
                vim.notify("Could not open CodeCompanion chat buffer", vim.log.levels.ERROR)
                return
            end
            cc_chat:add_message({
                role = "user",
                content = guide,
            }, {
                visible = false,
            })
            local msg = "@{mcp} I have provided you a guide to create Lua native MCP servers for mcphub.nvim plugin. My Neovim config directory is '"
                .. vim.fn.stdpath("config")
                .. "'. Once you understood the guide thoroughly, please ask me what kind of server, tools, or resources I want to create."
            if type(cc_chat.add_buf_message) == "function" then
                cc_chat:add_buf_message({ role = "user", content = msg })
            elseif cc_chat.prompt and type(cc_chat.prompt.add) == "function" then
                cc_chat.prompt:add({ role = "user", content = msg })
            else
                cc_chat:add_message({ role = "user", content = msg })
            end
        end,
    },
}

return Installers

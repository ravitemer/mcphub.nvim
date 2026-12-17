if vim.g.loaded_mcphub then
    return
end
vim.g.loaded_mcphub = true

local hl = require("mcphub.utils.highlights")
hl.setup()

-- Create command with UI instance check
vim.api.nvim_create_user_command("MCPHub", function(args)
    local State = require("mcphub.state")
    local config = vim.g.mcphub
    if config and State.setup_state == "not_started" then
        require("mcphub").setup(config)
    end
    require("mcphub").ensure_started()
    if State.ui_instance then
        -- UI exists, just toggle it
        State.ui_instance:toggle(args)
    else
        State.ui_instance = require("mcphub.ui"):new(config and config.ui or {})
        State.ui_instance:toggle(args)
    end
end, {
    desc = "Toggle MCP Hub window",
})

vim.api.nvim_create_user_command("MCPHubClientConfig", function()
    require("mcphub.utils.client_config").show()
end, { desc = "Preview and copy external MCP client settings" })

-- Forget a remembered workspace decision without changing the running hub.
vim.api.nvim_create_user_command("MCPHubForgetWorkspace", function(args)
    local config = require("mcphub.state").config
    local path = args.args ~= "" and vim.fn.fnamemodify(args.args, ":p") or nil
    if not path and config and config.workspace and config.workspace.enabled then
        local info = require("mcphub.utils.workspace").find_workspace_config(config.workspace.look_for)
        path = info and info.config_file
    end
    if not path then
        return vim.notify("Specify a workspace config file to forget.", vim.log.levels.WARN)
    end
    if require("mcphub.utils.workspace_trust").forget(path) then
        vim.notify("Workspace decision cleared. Restart the hub to review again.")
    else
        vim.notify("Could not clear the workspace decision.", vim.log.levels.ERROR)
    end
end, { nargs = "?", complete = "file", desc = "Forget MCPHub approval or denial for a project file" })

--Auto-setup if configured via vim.g.mcphub
if vim.g.mcphub then
    require("mcphub").setup(vim.g.mcphub)
end

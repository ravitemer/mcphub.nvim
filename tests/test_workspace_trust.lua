local T = MiniTest.new_set()
local eq = MiniTest.expect.equality
local Hub = require("mcphub.hub")
local State = require("mcphub.state")
local Trust = require("mcphub.utils.workspace_trust")
local UI = require("mcphub.utils.ui")
local Workspace = require("mcphub.utils.workspace")

local source = '{\r\n\t"mcpServers": {},\r\n\r\n\t"note": "☀  keep spaces"\r\n}'

local function with_project(test)
    local path = vim.fn.tempname()
    local function write(value)
        assert(vim.fn.writefile(vim.split(value, "\n", { plain = true }), path, "b") == 0)
    end
    write(source)
    local original, find, config = UI.confirm, Workspace.find_workspace_config, State.config
    local hub = setmetatable({ config = path .. "-global", setup_opts = { port = 37373 } }, Hub)
    local ok, err = pcall(function()
        State.config = dofile("lua/mcphub/config.lua").setup({
            workspace = {
                enabled = true,
                get_port = function()
                    return 40201
                end,
            },
        })
        Workspace.find_workspace_config = function()
            return { root_dir = vim.fn.getcwd(), config_file = path }
        end
        test(hub, path, write)
    end)
    UI.confirm, Workspace.find_workspace_config, State.config = original, find, config
    Trust.forget(path)
    vim.fn.delete(path)
    assert(ok, err)
end

local function resolve(hub)
    local result
    hub:resolve_context(function(context)
        result = context
    end)
    return assert(result)
end

T["omitted workspace.enabled skips discovery even with custom search paths"] = function()
    with_project(function(hub)
        local config = dofile("lua/mcphub/config.lua")
        State.config = config.setup({ workspace = { look_for = { ".project/servers.json" } } })
        Workspace.find_workspace_config = function()
            error("Unexpected workspace search")
        end
        eq(resolve(hub).config_files, { hub.config })
        eq(config.setup({ workspace = { enabled = true } }).workspace.enabled, true)
        eq(config.setup({}).workspace.enabled, false)
    end)
end

T["opt-in shows exact bytes before loading and remembers only that version"] = function()
    with_project(function(hub, path, write)
        local choose, result
        State.config.auto_approve = true
        UI.confirm = function(_, opts, callback)
            eq(opts.default, "cancel")
            eq(table.concat(opts.preview, "\n"), source)
            choose = callback
        end
        hub:resolve_context(function(ctx)
            result = ctx
        end)
        eq(result, nil)
        choose(true, false)
        eq(result.config_files, { hub.config, path })
        eq(result.workspace_digest, vim.fn.sha256(source))
        UI.confirm = function()
            error("Unexpected second prompt")
        end
        eq(resolve(hub).workspace_digest, vim.fn.sha256(source))
        write(source .. "\n")
        UI.confirm = function(_, opts, callback)
            eq(table.concat(opts.preview, "\n"), source .. "\n")
            callback(false, true)
        end
        eq(resolve(hub).config_files, { hub.config })
    end)
end

T["skip asks again, denial persists, forget restores review"] = function()
    with_project(function(hub, path)
        local prompts = 0
        UI.confirm = function(_, _, callback)
            prompts = prompts + 1
            callback(false, prompts == 1)
        end
        for _ = 1, 3 do
            eq(resolve(hub).config_files, { hub.config })
        end
        eq(prompts, 2)
        assert(Trust.forget(path))
        eq(resolve(hub).config_files, { hub.config })
        eq(prompts, 3)
    end)
end

T["changes made while the popup is open invalidate approval"] = function()
    with_project(function(hub, _, write)
        UI.confirm = function(_, _, callback)
            write(source .. "\n")
            callback(true, false)
        end
        eq(resolve(hub).config_files, { hub.config })
        write(source)
        UI.confirm = function(_, _, callback)
            callback(false, true)
        end
        eq(resolve(hub).config_files, { hub.config })
    end)
end

T["missing and non-regular files never prompt or run"] = function()
    with_project(function(hub, path)
        UI.confirm = function()
            error("Unexpected review")
        end
        vim.fn.delete(path)
        eq(resolve(hub).config_files, { hub.config })
        assert((vim.uv or vim.loop).fs_symlink(hub.config, path))
        eq(resolve(hub).config_files, { hub.config })
    end)
end

T["ordinary tool prompts still return Yes inside async coroutine"] = function()
    local outcome
    require("mcphub.utils.async").run(function()
        local yes, cancelled = UI.confirm("Confirm test operation")
        outcome = { yes, cancelled }
    end)
    local win = vim.api.nvim_get_current_win()
    local footer = vim.api.nvim_win_get_config(win).footer
    local selected = footer[1][1]
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<CR>", true, false, true), "mx", false)
    assert(vim.wait(1000, function()
        return outcome ~= nil
    end))
    eq(selected, " Yes ")
    eq(outcome, { true, false })
    eq(vim.api.nvim_win_is_valid(win), false)
end

T["switching directories checks the new listener and detaches before shutdown"] = function()
    local hub = setmetatable({ ready = true }, Hub)
    local checked = false
    hub.get_health = function(_, opts)
        checked = true
        opts.callback(nil, "No listener yet")
    end
    hub:check_server(function(running)
        eq(running, false)
    end)
    eq(checked, true)
    hub.sse_job = {
        shutdown = function()
            eq(hub.sse_job, nil)
            eq(hub:is_ready(), false)
        end,
    }
    hub:stop_sse()
end

T["is_process_running distinguishes live PIDs from dead or invalid PIDs"] = function()
    eq(Workspace.is_process_running((vim.uv or vim.loop).os_getpid()), true)
    eq(Workspace.is_process_running(0), false)
    eq(Workspace.is_process_running(-1), false)
    eq(Workspace.is_process_running(999999), false)
end

T["opt-in workspace notice shows once when discovery is off and stays hidden after dismissal"] = function()
    local marker = vim.fs.joinpath(vim.fn.stdpath("state"), "mcphub", "workspace-optin-notice-dismissed")
    vim.fn.delete(marker)
    eq(Trust.should_show_optin_notice({ workspace = { enabled = false } }), true)
    eq(Trust.should_show_optin_notice({ workspace = { enabled = true } }), false)
    eq(Trust.should_show_optin_notice({ server_url = "https://hub.example", workspace = { enabled = false } }), false)
    eq(Trust.dismiss_optin_notice(), true)
    eq(Trust.should_show_optin_notice({ workspace = { enabled = false } }), false)
    vim.fn.delete(marker)
end

T["global context spawns hub in fixed private directory while preserving CWD env"] = function()
    local Job = require("mcphub.utils.job")
    local orig_new = Job.new
    with_project(function(hub)
        State.config = dofile("lua/mcphub/config.lua").setup({ workspace = { enabled = false } })
        local ctx = resolve(hub)
        local safe_dir = Trust.global_hub_cwd()
        eq(ctx.is_workspace_mode, false)
        eq(ctx.cwd, vim.fn.getcwd())
        eq(ctx.hub_cwd, safe_dir)
        eq(vim.fn.isdirectory(safe_dir), 1)
        assert(ctx.hub_cwd ~= vim.fn.getcwd(), "global hub_cwd must not equal checkout cwd")

        local captured
        Job.new = function(_, opts)
            captured = opts
            return { start = function() end }
        end
        local ok, err = pcall(function()
            hub.cmd = "mcp-hub"
            hub.cmdArgs = {}
            hub:_start_server_with_context(ctx)
        end)
        Job.new = orig_new
        assert(ok, err)
        eq(captured.cwd, safe_dir)
        eq(captured.env.CWD, vim.fn.getcwd())
    end)
end

T["approved workspace context spawns hub in the approved workspace root"] = function()
    with_project(function(hub)
        UI.confirm = function(_, _, callback)
            callback(true, false)
        end
        local ctx = resolve(hub)
        eq(ctx.is_workspace_mode, true)
        eq(ctx.cwd, vim.fn.getcwd())
        eq(ctx.hub_cwd, nil)
    end)
end

T["denied or skipped workspace falls back to isolated global hub_cwd with 0700 permissions"] = function()
    local uv = vim.uv or vim.loop
    with_project(function(hub)
        UI.confirm = function(_, _, callback)
            callback(false, true) -- Skip
        end
        local skipped = resolve(hub)
        local safe_dir = Trust.global_hub_cwd()
        eq(skipped.is_workspace_mode, false)
        eq(skipped.hub_cwd, safe_dir)
        assert(skipped.hub_cwd ~= vim.fn.getcwd())

        UI.confirm = function(_, _, callback)
            callback(false, false) -- Deny
        end
        local denied = resolve(hub)
        eq(denied.is_workspace_mode, false)
        eq(denied.hub_cwd, safe_dir)

        if uv.getuid then
            local stat = assert(uv.fs_lstat(safe_dir))
            eq(bit.band(stat.mode, 511), 448) -- 0o700
        end
    end)
end

return T

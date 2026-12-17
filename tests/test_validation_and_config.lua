local T = MiniTest.new_set()
local eq = MiniTest.expect.equality
local uv = vim.uv or vim.loop
local validation = require("mcphub.utils.validation")
local workspace = require("mcphub.utils.workspace")

T["config.setup defaults workspace.enabled to false even when other workspace options are provided"] = function()
    local cfg_mod = dofile("lua/mcphub/config.lua")
    local defaults = cfg_mod.setup({})
    eq(defaults.workspace.enabled, false)
    eq(defaults.port, 37373)

    local with_partial = cfg_mod.setup({
        workspace = {
            port_range = { min = 42000, max = 42100 },
            look_for = { ".custom/mcp.json" },
        },
    })
    eq(with_partial.workspace.enabled, false)
    eq(with_partial.workspace.port_range, { min = 42000, max = 42100 })
    eq(with_partial.workspace.look_for, { ".custom/mcp.json" })

    local opted_in = cfg_mod.setup({
        workspace = {
            enabled = true,
            port_range = { min = 43000, max = 43100 },
        },
    })
    eq(opted_in.workspace.enabled, true)
    eq(opted_in.workspace.port_range, { min = 43000, max = 43100 })
end

T["validate_setup_opts enforces port, config, cmd, cmdArgs, and native_servers types"] = function()
    eq(validation.validate_setup_opts({ port = 37373, config = "/tmp/servers.json" }).ok, true)
    eq(validation.validate_setup_opts({ config = "/tmp/servers.json" }).ok, false)
    eq(validation.validate_setup_opts({ port = 37373 }).ok, false)
    eq(validation.validate_setup_opts({ port = 37373, config = 123 }).ok, false)
    eq(validation.validate_setup_opts({ port = 37373, config = "/a", cmd = 123 }).ok, false)
    eq(validation.validate_setup_opts({ port = 37373, config = "/a", cmdArgs = "bad" }).ok, false)
    eq(validation.validate_setup_opts({ port = 37373, config = "/a", native_servers = "bad" }).ok, false)
    eq(
        validation.validate_setup_opts({
            port = 37373,
            config = "/a",
            cmd = "mcp-hub",
            cmdArgs = { "--flag" },
            native_servers = {},
        }).ok,
        true
    )
end

T["validate_server_config validates stdio, sse, and rejects mixed or malformed configs"] = function()
    eq(validation.validate_server_config("bad", "not-a-table").ok, false)
    eq(validation.validate_server_config("empty", {}).ok, false)
    eq(validation.validate_server_config("mixed", { command = "node", url = "https://example.test" }).ok, false)

    -- Stdio validation
    eq(validation.validate_server_config("s1", { command = "npx", args = { "-y", "demo" }, cwd = "/tmp" }).ok, true)
    eq(validation.validate_server_config("s2", { command = "" }).ok, false)
    eq(validation.validate_server_config("s3", { command = "node", args = { a = 1 } }).ok, false)
    eq(validation.validate_server_config("s4", { command = "node", env = "bad" }).ok, false)
    eq(validation.validate_server_config("s5", { command = "node", cwd = "" }).ok, false)

    -- SSE/HTTP validation
    eq(validation.validate_server_config("r1", { url = "https://mcp.example/sse", headers = { X = "1" } }).ok, true)
    eq(validation.validate_server_config("r2", { url = "" }).ok, false)
    eq(validation.validate_server_config("r3", { url = "https://mcp.example/sse", headers = "bad" }).ok, false)
end

T["find_workspace_config searches upward with look_for precedence and returns nil when absent"] = function()
    local root = vim.fn.tempname()
    local nested = vim.fs.joinpath(root, "a", "b")
    local empty_dir = vim.fn.tempname()
    local ok, err = pcall(function()
        vim.fn.mkdir(nested, "p")
        vim.fn.mkdir(vim.fs.joinpath(root, ".vscode"), "p")
        vim.fn.mkdir(vim.fs.joinpath(root, ".mcphub"), "p")
        vim.fn.mkdir(empty_dir, "p")

        local vscode_cfg = vim.fs.joinpath(root, ".vscode", "mcp.json")
        local mcphub_cfg = vim.fs.joinpath(root, ".mcphub", "servers.json")
        vim.fn.writefile({ '{"servers":{}}' }, vscode_cfg)

        local look_for = { ".mcphub/servers.json", ".vscode/mcp.json", ".cursor/mcp.json" }
        local found1 = workspace.find_workspace_config(look_for, nested)
        assert(found1 ~= nil, "should find .vscode/mcp.json in ancestor")
        eq(vim.fs.normalize(found1.root_dir), vim.fs.normalize(root))
        eq(vim.fs.normalize(found1.config_file), vim.fs.normalize(vscode_cfg))

        -- Adding higher-precedence .mcphub/servers.json wins in the same directory
        vim.fn.writefile({ '{"mcpServers":{}}' }, mcphub_cfg)
        local found2 = workspace.find_workspace_config(look_for, nested)
        assert(found2 ~= nil)
        eq(vim.fs.normalize(found2.config_file), vim.fs.normalize(mcphub_cfg))

        -- Directory with no config files returns nil
        eq(workspace.find_workspace_config(look_for, empty_dir), nil)
    end)
    vim.fn.delete(root, "rf")
    vim.fn.delete(empty_dir, "rf")
    assert(ok, err)
end

T["generate_workspace_port is deterministic within range and is_port_available detects bound ports"] = function()
    local range = { min = 40000, max = 41000 }
    local p1 = workspace.generate_workspace_port("/projects/alpha", range)
    local p2 = workspace.generate_workspace_port("/projects/alpha", range)
    eq(p1, p2)
    assert(p1 >= range.min and p1 <= range.max)

    local tcp = assert(uv.new_tcp())
    assert(tcp:bind("127.0.0.1", 0))
    local bound_port = tcp:getsockname().port
    assert(tcp:listen(1, function() end))

    local ok, err = pcall(function()
        eq(workspace.is_port_available(bound_port), false)
    end)
    tcp:close()
    assert(ok, err)
    assert(vim.wait(500, function()
        return workspace.is_port_available(bound_port)
    end, 10))
end

T["multiline_input ensures a border so prompt argument titles render when winborder is unset (#246)"] = function()
    local ui = require("mcphub.utils.ui")
    local has_winborder = vim.fn.exists("+winborder") == 1
    local prev_winborder = has_winborder and vim.o.winborder or nil

    local function open_and_inspect()
        local before_wins = vim.api.nvim_list_wins()
        ui.multiline_input("topic (required)", "", function() end, { start_insert = false })
        local new_win
        for _, win in ipairs(vim.api.nvim_list_wins()) do
            if not vim.tbl_contains(before_wins, win) then
                new_win = win
                break
            end
        end
        assert(new_win ~= nil, "multiline_input should open a floating window")
        local cfg = vim.api.nvim_win_get_config(new_win)
        local buf = vim.api.nvim_win_get_buf(new_win)
        if vim.api.nvim_win_is_valid(new_win) then
            vim.api.nvim_win_close(new_win, true)
        end
        if vim.api.nvim_buf_is_valid(buf) then
            vim.api.nvim_buf_delete(buf, { force = true })
        end
        return cfg
    end

    local ok, err = pcall(function()
        if has_winborder then
            vim.o.winborder = ""
        end
        local cfg_default = open_and_inspect()
        assert(cfg_default.border ~= nil and cfg_default.border ~= "none", "expected fallback border")
        assert(cfg_default.title ~= nil, "expected title to be configured")

        if has_winborder then
            vim.o.winborder = "none"
            local cfg_none = open_and_inspect()
            assert(cfg_none.border ~= nil and cfg_none.border ~= "none", "expected fallback border when winborder=none")

            vim.o.winborder = "single"
            local cfg_custom = open_and_inspect()
            assert(cfg_custom.border ~= nil, "expected custom winborder to be applied")
        end
    end)

    if has_winborder and prev_winborder ~= nil then
        vim.o.winborder = prev_winborder
    end
    assert(ok, err)
end

T["text.setup disables Nerd Font PUA glyphs when use_nerd_fonts is false and supports icon overrides (#272)"] = function()
    local Text = require("mcphub.utils.text")
    local ok, err = pcall(function()
        Text.setup({ use_nerd_fonts = false })
        for name, glyph in pairs(Text.icons) do
            assert(type(glyph) == "string" and glyph ~= "", "plain icon should be non-empty for " .. name)
            local pos = 1
            while pos <= #glyph do
                local cp = vim.fn.char2nr(glyph:sub(pos))
                assert(
                    not ((cp >= 0xE000 and cp <= 0xF8FF) or cp >= 0xF0000),
                    string.format("plain icon '%s' contains PUA glyph U+%X", name, cp)
                )
                local char_len = vim.fn.strlen(vim.fn.nr2char(cp))
                pos = pos + math.max(1, char_len)
            end
        end

        Text.setup({ use_nerd_fonts = false, icons = { server = "[S]" } })
        eq(Text.icons.server, "[S]")
        eq(Text.icons.check, "✓")
    end)
    Text.setup({ use_nerd_fonts = true })
    assert(ok, err)
end

T["iso_to_relative_time interprets UTC Z and timezone offsets accurately across timezones"] = function()
    local utils = require("mcphub.utils")
    local now = os.time()
    local five_sec_ago_utc = os.date("!%Y-%m-%dT%H:%M:%S.000Z", now - 5) --[[@as string]]
    eq(utils.iso_to_relative_time(five_sec_ago_utc, now), "5s")

    local two_min_future_utc = os.date("!%Y-%m-%dT%H:%M:%SZ", now + 120) --[[@as string]]
    eq(utils.iso_to_relative_time(two_min_future_utc, now), "in 2m")

    -- Explicit +05:30 offset representing (now - 30s): UTC + 5h30m formatted with +05:30
    local ist_30s_ago = os.date("!%Y-%m-%dT%H:%M:%S+05:30", now - 30 + (5 * 3600 + 30 * 60)) --[[@as string]]
    eq(utils.iso_to_relative_time(ist_30s_ago, now), "30s")

    eq(utils.iso_to_relative_time("", now), "unknown")
    eq(utils.iso_to_relative_time("not-a-timestamp", now), "invalid")
end

T["renderer workspace shutdown countdown respects UTC timestamps and avoids 'Hub will closing...'"] = function()
    local renderer = require("mcphub.utils.renderer")
    local now = os.time()

    local active_countdown = {
        state = "shutting_down",
        shutdownStartedAt = os.date("!%Y-%m-%dT%H:%M:%S.000Z", now - 10),
        shutdownDelay = 300000,
        activeConnections = 0,
        cwd = "/tmp/demo",
        port = 40502,
        pid = 12345,
        startTime = os.date("!%Y-%m-%dT%H:%M:%S.000Z", now - 60),
    }
    local lines_active = renderer.render_workspace_details(active_countdown, 1)
    local rendered_active = table.concat(
        vim.tbl_map(function(l)
            return l:content()
        end, lines_active),
        "\n"
    )
    assert(
        rendered_active:find("Hub will shutdown in 4m", 1, true) ~= nil,
        "expected accurate UTC countdown, got:\n" .. rendered_active
    )

    local expired = vim.deepcopy(active_countdown)
    expired.shutdownStartedAt = os.date("!%Y-%m-%dT%H:%M:%S.000Z", now - 600)
    local lines_expired = renderer.render_workspace_details(expired, 1)
    local rendered_expired = table.concat(
        vim.tbl_map(function(l)
            return l:content()
        end, lines_expired),
        "\n"
    )
    assert(rendered_expired:find("Hub is closing...", 1, true) ~= nil, "expected 'Hub is closing...'")
    eq(rendered_expired:find("Hub will closing...", 1, true), nil)
end

T["marketplace filters plain substrings with hyphens and live search bar updates filters on edit"] = function()
    local State = require("mcphub.state")
    local MarketplaceView = require("mcphub.ui.views.marketplace")
    local orig_filters = vim.deepcopy(State.marketplace_state.filters)

    local ok, err = pcall(function()
        local items = {
            { name = "mcp-server-git", description = "Git tools" },
            { name = "aws-kb-retrieval", description = "Knowledge base" },
            { name = "github", description = "Talk to mcp-server APIs" },
        }

        State.marketplace_state.filters = { search = "mcp-server", category = "", sort = "stars" }
        local filtered = MarketplaceView:filter_and_sort_items(items)
        eq(#filtered, 2)
        eq(filtered[1].name, "mcp-server-git")
        eq(filtered[2].name, "github")

        -- Verify live search bar end-to-end with real UI + State subscription in a child Neovim
        -- (regression guard against State:update -> UI:render closing the search float and causing E21)
        local Helpers = require("tests.helpers")
        local child = Helpers.new_child_neovim()
        local child_ok, child_err = pcall(function()
            child.setup()
            child.lua([[
                local State = require("mcphub.state")
                local UI = require("mcphub.ui")
                State.setup_state = "completed"
                State.marketplace_state.status = "loaded"
                State.marketplace_state.filters = { search = "", category = "", sort = "stars" }
                State.marketplace_state.catalog.items = {
                    { id = "github", name = "GitHub", description = "Talk to mcp-server APIs", stars = 100 },
                    { id = "mcp-server-git", name = "mcp-server-git", description = "Git tools", stars = 50 },
                    { id = "aws-kb", name = "aws-kb-retrieval", description = "Knowledge base", stars = 25 },
                }
                _G.test_ui = UI:new({})
                _G.test_ui:show()
                _G.test_ui:switch_view("marketplace")
            ]])

            child.type_keys("/")
            local after_open = child.lua_get([[{
                cur_win = vim.api.nvim_get_current_win(),
                search_win = _G.test_ui.views.marketplace._search_win,
                mode = vim.api.nvim_get_mode().mode,
                errmsg = vim.v.errmsg,
            }]])
            eq(after_open.cur_win, after_open.search_win)
            eq(after_open.mode, "i")
            eq(after_open.errmsg, "")

            -- Type multiple characters including a hyphen; must stay in search float without E21
            child.type_keys("m", "c", "p", "-", "s")
            -- Simulate an unrelated background State update mid-typing
            child.lua([[require("mcphub.state"):update({ server_state = { servers = {} } }, "server")]])
            child.type_keys("e", "r")

            local mid_search = child.lua_get([[{
                cur_win = vim.api.nvim_get_current_win(),
                search_win = _G.test_ui.views.marketplace._search_win,
                mode = vim.api.nvim_get_mode().mode,
                search = require("mcphub.state").marketplace_state.filters.search,
                search_wrap = vim.wo[_G.test_ui.views.marketplace._search_win].wrap,
                errmsg = vim.v.errmsg,
                buf_text = table.concat(vim.api.nvim_buf_get_lines(_G.test_ui.buffer, 0, -1, false), "\n"),
            }]])
            eq(mid_search.cur_win, mid_search.search_win)
            eq(mid_search.mode, "i")
            eq(mid_search.search, "mcp-ser")
            eq(mid_search.search_wrap, false)
            eq(mid_search.errmsg, "")
            assert(mid_search.buf_text:find("Found 2 of 3 servers", 1, true) ~= nil, mid_search.buf_text)
            assert(mid_search.buf_text:find("1) mcp-server-git", 1, true) ~= nil, mid_search.buf_text)

            -- Commit with <CR>: closes search bar, returns to parent window in normal mode, keeps filter
            child.type_keys("<CR>")
            local after_commit = child.lua_get([[{
                cur_win = vim.api.nvim_get_current_win(),
                parent_win = _G.test_ui.window,
                search_open = _G.test_ui.views.marketplace:is_searching(),
                mode = vim.api.nvim_get_mode().mode,
                search = require("mcphub.state").marketplace_state.filters.search,
                errmsg = vim.v.errmsg,
            }]])
            eq(after_commit.cur_win, after_commit.parent_win)
            eq(after_commit.search_open, false)
            eq(after_commit.mode, "n")
            eq(after_commit.search, "mcp-ser")
            eq(after_commit.errmsg, "")

            -- Re-open search, type extra chars, cancel with <Esc>: restores prior committed filter
            child.type_keys("/", "z", "z", "<Esc>")
            local after_cancel = child.lua_get([[{
                cur_win = vim.api.nvim_get_current_win(),
                parent_win = _G.test_ui.window,
                search_open = _G.test_ui.views.marketplace:is_searching(),
                mode = vim.api.nvim_get_mode().mode,
                search = require("mcphub.state").marketplace_state.filters.search,
                errmsg = vim.v.errmsg,
            }]])
            eq(after_cancel.cur_win, after_cancel.parent_win)
            eq(after_cancel.search_open, false)
            eq(after_cancel.mode, "n")
            eq(after_cancel.search, "mcp-ser")
            eq(after_cancel.errmsg, "")

            -- Closing parent UI while search bar is open cleans up the floating search bar too
            child.type_keys("/")
            child.lua([[_G.test_ui:cleanup()]])
            local after_cleanup = child.lua_get([[_G.test_ui.views.marketplace:is_searching()]])
            eq(after_cleanup, false)
        end)
        child.stop()
        assert(child_ok, child_err)
    end)

    State.marketplace_state.filters = orig_filters
    assert(ok, err)
end

T["toggling a reviewed project server calls runtime start/stop API without modifying the pinned file"] = function()
    local State = require("mcphub.state")
    local MCPHub = require("mcphub.hub")
    local project_file = vim.fn.tempname() .. ".json"
    local initial_json = '{"mcpServers":{"proj_srv":{"command":"echo","disabled":true}}}'
    vim.fn.writefile({ initial_json }, project_file)

    local orig_hub = State.current_hub
    local orig_servers = State.server_state.servers
    local orig_notify = vim.notify
    local notifications = {}
    local api_calls = {}

    local ok, err = pcall(function()
        vim.notify = function(msg)
            table.insert(notifications, msg)
        end
        State.current_hub = {
            config_files = { "/tmp/global.json", project_file },
            workspace_digest = vim.fn.sha256(initial_json .. "\n"),
        }
        State.server_state.servers = {
            { name = "proj_srv", status = "disabled", config_source = project_file },
        }

        local fake_hub = setmetatable({
            server_url = nil,
            api_request = function(_, method, endpoint, opts)
                table.insert(api_calls, { method = method, endpoint = endpoint, body = opts.body, query = opts.query })
            end,
            update_server_config = function()
                error("should not write to reviewed project file on toggle")
            end,
        }, { __index = MCPHub })

        fake_hub:start_mcp_server("proj_srv")
        eq(#api_calls, 1)
        eq(api_calls[1].endpoint, "servers/start")
        eq(api_calls[1].body.server_name, "proj_srv")

        fake_hub:stop_mcp_server("proj_srv", true)
        eq(#api_calls, 2)
        eq(api_calls[2].endpoint, "servers/stop")
        eq(api_calls[2].query.disable, "true")

        -- Verify pinned project file bytes remain untouched on disk
        eq(vim.fn.readfile(project_file), { initial_json })
        assert(notifications[1]:find("for this session", 1, true) ~= nil)
    end)

    State.current_hub = orig_hub
    State.server_state.servers = orig_servers
    vim.notify = orig_notify
    vim.fn.delete(project_file)
    assert(ok, err)
end

T["marketplace sort is deterministic for equal stars and Esc without filters is a no-op"] = function()
    local State = require("mcphub.state")
    local MarketplaceView = require("mcphub.ui.views.marketplace")
    local orig_filters = vim.deepcopy(State.marketplace_state.filters)

    local ok, err = pcall(function()
        local items = {
            { id = "zeta", name = "Zeta", stars = 100 },
            { id = "alpha", name = "Alpha", stars = 100 },
            { id = "gamma", name = "Gamma", stars = 100 },
            { id = "beta", name = "Beta", stars = 100 },
            { id = "top", name = "Top", stars = 500 },
        }
        State.marketplace_state.filters = { search = "", category = "", sort = "stars" }
        local expected = { "Top", "Alpha", "Beta", "Gamma", "Zeta" }
        for _ = 1, 5 do
            local sorted = MarketplaceView:filter_and_sort_items(items)
            local names = vim.tbl_map(function(s)
                return s.name
            end, sorted)
            eq(names, expected)
        end
        -- Verify original items table was not mutated in place
        eq(items[1].name, "Zeta")

        -- Verify pressing <Esc> in browse mode with empty filters does NOT re-trigger State:update or reorder items
        local Helpers = require("tests.helpers")
        local child = Helpers.new_child_neovim()
        local child_ok, child_err = pcall(function()
            child.setup()
            child.lua([[
                local State = require("mcphub.state")
                local UI = require("mcphub.ui")
                State.setup_state = "completed"
                State.marketplace_state.status = "loaded"
                State.marketplace_state.filters = { search = "", category = "", sort = "stars" }
                State.marketplace_state.catalog.items = {
                    { id = "zeta", name = "Zeta", stars = 100 },
                    { id = "alpha", name = "Alpha", stars = 100 },
                    { id = "gamma", name = "Gamma", stars = 100 },
                    { id = "beta", name = "Beta", stars = 100 },
                }
                _G.test_ui = UI:new({})
                _G.test_ui:show()
                _G.test_ui:switch_view("marketplace")
                _G.update_count = 0
                local orig_update = State.update
                State.update = function(self, ...)
                    _G.update_count = _G.update_count + 1
                    return orig_update(self, ...)
                end
            ]])
            local before_lines = child.lua_get([[vim.api.nvim_buf_get_lines(_G.test_ui.buffer, 0, -1, false)]])
            child.type_keys("<Esc>", "<Esc>", "<Esc>")
            local after = child.lua_get([[{
                updates = _G.update_count,
                lines = vim.api.nvim_buf_get_lines(_G.test_ui.buffer, 0, -1, false),
            }]])
            eq(after.updates, 0)
            eq(after.lines, before_lines)
        end)
        child.stop()
        assert(child_ok, child_err)
    end)

    State.marketplace_state.filters = orig_filters
    assert(ok, err)
end

T["help view renders all 5 tabs and supports Tab/h/l/1-5 navigation"] = function()
    local Helpers = require("tests.helpers")
    local child = Helpers.new_child_neovim()
    local ok, err = pcall(function()
        child.setup()
        child.lua([[
            local State = require("mcphub.state")
            local UI = require("mcphub.ui")
            State.setup_state = "completed"
            _G.test_ui = UI:new({})
            _G.test_ui:show()
            _G.test_ui:switch_view("help")
        ]])

        local function snap()
            return child.lua_get([[{
                tab = _G.test_ui.views.help.active_tab,
                text = table.concat(vim.api.nvim_buf_get_lines(_G.test_ui.buffer, 0, -1, false), "\n"),
            }]])
        end

        local s1 = snap()
        eq(s1.tab, "overview")
        assert(s1.text:find("MCPHub Quick Reference", 1, true) ~= nil, s1.text)
        assert(s1.text:find(":MCPHubClientConfig", 1, true) ~= nil, s1.text)

        child.type_keys("<Tab>")
        local s2 = snap()
        eq(s2.tab, "security")
        assert(s2.text:find("Workspaces & Security", 1, true) ~= nil, s2.text)
        assert(s2.text:find("MCP_HUB_WORKSPACE_SHA256", 1, true) ~= nil, s2.text)

        child.type_keys("l")
        local s3 = snap()
        eq(s3.tab, "remote")
        assert(s3.text:find("Direct HTTP", 1, true) ~= nil, s3.text)
        assert(s3.text:find("Streamable HTTP", 1, true) ~= nil, s3.text)

        child.type_keys("4")
        local s4 = snap()
        eq(s4.tab, "troubleshooting")
        assert(s4.text:find(":checkhealth mcphub", 1, true) ~= nil, s4.text)
        assert(s4.text:find("![Image]", 1, true) == nil, "raw markdown image should not appear in Help UI")

        child.type_keys("5")
        local s5 = snap()
        eq(s5.tab, "changelog")
        assert(s5.text:find("7.0.0", 1, true) ~= nil, s5.text)

        child.type_keys("h")
        eq(snap().tab, "troubleshooting")

        child.type_keys("1")
        eq(snap().tab, "overview")
    end)
    child.stop()
    assert(ok, err)
end

return T

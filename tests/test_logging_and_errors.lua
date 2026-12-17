local T = MiniTest.new_set()
local eq = MiniTest.expect.equality
local uv = vim.uv or vim.loop

T["log.lua redacts bearer tokens, auth headers, and OAuth query params with 0600 file permissions"] = function()
    local log = require("mcphub.utils.log")
    local dir = vim.fn.tempname()
    local log_file = vim.fs.joinpath(dir, "mcphub.log")
    local ok, err = pcall(function()
        log.setup({
            level = vim.log.levels.DEBUG,
            to_file = true,
            file_path = log_file,
        })
        log.debug(
            "Callback https://hub.example/api/oauth/callback?server_name=demo&code=SECRET_CODE_1&state=SECRET_STATE_2&access_token=SECRET_AT_3&refresh_token=SECRET_RT_4&id_token=SECRET_ID_5&client_secret=SECRET_CS_6&token=SECRET_TOK_7"
        )
        log.warn({
            message = "Auth failure Authorization: Bearer TOP_SECRET_BEARER_8",
            extra = "Bearer ANOTHER_SECRET_9",
        })

        local content = table.concat(vim.fn.readfile(log_file), "\n")
        for _, secret in ipairs({
            "SECRET_CODE_1",
            "SECRET_STATE_2",
            "SECRET_AT_3",
            "SECRET_RT_4",
            "SECRET_ID_5",
            "SECRET_CS_6",
            "SECRET_TOK_7",
            "TOP_SECRET_BEARER_8",
            "ANOTHER_SECRET_9",
        }) do
            eq(content:find(secret, 1, true), nil)
        end
        assert(content:find("server_name=demo", 1, true) ~= nil, "non-secret query param should remain")
        assert(content:find("%[REDACTED%]") ~= nil, "redaction marker should be present")

        if uv.getuid then
            local stat = assert(uv.fs_lstat(log_file))
            eq(bit.band(stat.mode, 511), 384) -- 0o600
        end
    end)
    log.setup({ level = vim.log.levels.ERROR, to_file = false, file_path = nil })
    vim.fn.delete(dir, "rf")
    assert(ok, err)
end

T["log.lua suppresses file output for messages below configured level"] = function()
    local log = require("mcphub.utils.log")
    local dir = vim.fn.tempname()
    local log_file = vim.fs.joinpath(dir, "filtered.log")
    local ok, err = pcall(function()
        log.setup({
            level = vim.log.levels.WARN,
            to_file = true,
            file_path = log_file,
        })
        log.debug("should-not-appear")
        log.info("also-hidden")
        log.warn("visible-warning")

        local content = table.concat(vim.fn.readfile(log_file), "\n")
        eq(content:find("should-not-appear", 1, true), nil)
        eq(content:find("also-hidden", 1, true), nil)
        assert(content:find("visible-warning", 1, true) ~= nil)
    end)
    log.setup({ level = vim.log.levels.ERROR, to_file = false, file_path = nil })
    vim.fn.delete(dir, "rf")
    assert(ok, err)
end

T["hub api_request strips request_opts and body secrets from recorded State errors"] = function()
    local Hub = require("mcphub.hub")
    local State = require("mcphub.state")
    local http = require("mcphub.utils.http")
    local orig_request = http.request
    local orig_errors = State.errors.items

    local ok, err = pcall(function()
        State.errors.items = {}
        http.request = function()
            return { status = 500, exit = 0, body = "internal failure" }
        end
        local hub = setmetatable({
            port = 37373,
            ready = true,
            setup_opts = { port = 37373 },
        }, Hub)

        local res, api_err = hub:api_request("POST", "oauth/manual_callback", {
            skip_ready_check = true,
            body = {
                url = "http://127.0.0.1:37373/api/oauth/callback?code=LEAK_CODE_99&state=LEAK_STATE_88",
            },
        })
        eq(res, nil)
        assert(type(api_err) == "string")
        local inspected = vim.inspect(State.errors.items)
        eq(inspected:find("LEAK_CODE_99", 1, true), nil)
        eq(inspected:find("LEAK_STATE_88", 1, true), nil)
        eq(inspected:find("request_opts", 1, true), nil)
    end)
    http.request = orig_request
    State.errors.items = orig_errors
    assert(ok, err)
end

T["handle_hub_stopped ignores retired server jobs and records errors for the active job"] = function()
    local Hub = require("mcphub.hub")
    local State = require("mcphub.state")
    local orig_errors = State.errors.items
    local ok, err = pcall(function()
        State.errors.items = {}
        local notified = {}
        local active_job = { id = "active" }
        local retired_job = { id = "retired" }
        local hub = setmetatable({
            server_job = active_job,
            ready = true,
            is_starting = false,
            on_error = function(m)
                table.insert(notified, m)
            end,
        }, Hub)

        -- Stale retired job exiting must not stop or record error on the active hub
        hub:handle_hub_stopped("Retired hub exited", 1, retired_job)
        eq(hub.ready, true)
        eq(#notified, 0)
        eq(#State.errors.items, 0)

        -- Active job exiting with non-zero code records error and stops hub
        hub:handle_hub_stopped("Port 37373 is already in use", 1, active_job)
        eq(hub.ready, false)
        eq(#notified, 1)
        assert(notified[1]:find("Port 37373 is already in use", 1, true) ~= nil)
    end)
    State.errors.items = orig_errors
    assert(ok, err)
end

T["ui.confirm renders cleanly with empty or default winborder across Neovim 0.10+"] = function()
    local UI = require("mcphub.utils.ui")
    local has_winborder = vim.fn.exists("+winborder") == 1
    local old_winborder = has_winborder and vim.o.winborder or nil
    local ok, err = pcall(function()
        if has_winborder then
            vim.o.winborder = ""
        end
        local result
        UI.confirm("Confirm compatibility check", { default = "no" }, function(confirmed, cancelled)
            result = { confirmed, cancelled }
        end)
        local win = vim.api.nvim_get_current_win()
        local cfg = vim.api.nvim_win_get_config(win)
        assert(cfg.border ~= nil, "popup should always have a border")
        vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "mx", false)
        assert(vim.wait(1000, function()
            return result ~= nil
        end))
        eq(result, { false, true })
    end)
    if has_winborder and old_winborder ~= nil then
        vim.o.winborder = old_winborder
    end
    assert(ok, err)
end

T["SSE log and log_history events preserve code, accurate timestamps, and multiline messages"] = function()
    local State = require("mcphub.state")
    local handlers = require("mcphub.utils.handlers")
    local constants = require("mcphub.utils.constants")
    local renderer = require("mcphub.utils.renderer")
    local utils = require("mcphub.utils")

    local orig_entries = State.server_output.entries
    local orig_errors = State.errors.items
    local ok, err = pcall(function()
        State.server_output.entries = {}
        State.errors.items = {}

        local iso = "2026-12-16T10:20:30.000Z"
        local expected_secs = utils.iso_to_timestamp(iso)
        local expected_clock = os.date("%H:%M:%S", expected_secs)

        -- Single-event log_history replay on connect
        handlers.SSEHandlers.handle_sse_event(constants.EventTypes.LOG_HISTORY, {
            entries = {
                { type = "info", message = "Booting MCP Hub", timestamp = iso },
                {
                    type = "warn",
                    message = "line1\nline2",
                    code = "SERVER_WARN",
                    data = { server = "git" },
                    timestamp = iso,
                },
            },
        }, {})
        eq(#State.server_output.entries, 2)
        eq(State.server_output.entries[2].code, "SERVER_WARN")
        eq(State.server_output.entries[2].timestamp, expected_secs)

        -- Duplicate replay is deduplicated cleanly
        handlers.SSEHandlers.handle_sse_event(constants.EventTypes.LOG_HISTORY, {
            entries = {
                { type = "info", message = "Booting MCP Hub", timestamp = iso },
            },
        }, {})
        eq(#State.server_output.entries, 2)

        -- Live log event
        handlers.SSEHandlers.handle_sse_event(constants.EventTypes.LOG, {
            type = "error",
            code = "CONN_ERR",
            message = "Connection refused",
            data = { server = "demo" },
            timestamp = iso,
        }, {})
        eq(#State.server_output.entries, 3)
        eq(State.server_output.entries[3].code, "CONN_ERR")
        eq(#State.errors.items, 1)

        -- Rendered lines show accurate local HH:MM:SS (not 1970!), preserved code, and split multiline output
        local lines = renderer.render_server_entries(State.server_output.entries)
        local text_lines = vim.tbl_map(function(l)
            return l:content()
        end, lines)
        local joined = table.concat(text_lines, "\n")
        assert(joined:find("[" .. expected_clock .. "]", 1, true) ~= nil, joined)
        assert(joined:find("[SERVER_WARN]", 1, true) ~= nil, joined)
        assert(joined:find("line1", 1, true) ~= nil and joined:find("line2", 1, true) ~= nil, joined)
        eq(joined:find("\\n", 1, true), nil)
    end)

    State.server_output.entries = orig_entries
    State.errors.items = orig_errors
    assert(ok, err)
end

T["log.lua buffers INFO/WARN/ERROR with redaction while skipping TRACE heartbeats"] = function()
    local log = require("mcphub.utils.log")
    log.clear_history()
    local ok, err = pcall(function()
        log.setup({ level = vim.log.levels.ERROR, to_file = false, file_path = nil })
        log.trace("Heartbeat event received")
        log.debug("debug suppressed at default level")
        log.info("Hub connected with Bearer SECRET_RING_TOKEN")
        log.warn("Workspace skipped")

        local hist = log.get_history()
        eq(#hist, 2)
        eq(hist[1].type, "info")
        assert(hist[1].message:find("[REDACTED]", 1, true) ~= nil, hist[1].message)
        eq(hist[1].message:find("SECRET_RING_TOKEN", 1, true), nil)
        eq(hist[2].type, "warn")
    end)
    log.clear_history()
    assert(ok, err)
end

T["LogsView supports 3 tabs, level filtering, live search, order toggle, and expandable data"] = function()
    local Helpers = require("tests.helpers")
    local child = Helpers.new_child_neovim()
    local ok, err = pcall(function()
        child.setup()
        child.lua([[
            local State = require("mcphub.state")
            local UI = require("mcphub.ui")
            local Error = require("mcphub.utils.errors")
            local log = require("mcphub.utils.log")
            log.clear_history()
            State.setup_state = "completed"
            State.server_state.state = "ready"
            State.server_output.entries = {}
            State.errors.items = {}
            State:add_server_output({ type = "debug", message = "noisy debug trace", timestamp = 1797442000 })
            State:add_server_output({ type = "info", message = "github server connected", timestamp = 1797442001 })
            State:add_server_output({
                type = "warn",
                code = "STDERR",
                message = "git stderr warning",
                data = { server = "git", exitCode = 2 },
                timestamp = 1797442002,
            })
            log.info("Plugin workspace review approved")
            State:add_error(Error("SERVER", "TEST_ERR", "Sample hub issue"))

            _G.test_ui = UI:new({})
            _G.test_ui:show()
            _G.test_ui:switch_view("logs")
        ]])

        local function snap()
            return child.lua_get([[{
                tab = _G.test_ui.views.logs.active_tab,
                level = _G.test_ui.views.logs:get_current_level_filter().id,
                order = _G.test_ui.views.logs.order,
                search = _G.test_ui.views.logs.search,
                errmsg = vim.v.errmsg,
                text = table.concat(vim.api.nvim_buf_get_lines(_G.test_ui.buffer, 0, -1, false), "\n"),
            }]])
        end

        -- Default tab 1 (Hub Logs), Info+ hides debug, newest-first puts warn before info, Issues badge shows (1)
        local s1 = snap()
        eq(s1.tab, "hub")
        eq(s1.level, "info")
        eq(s1.order, "newest")
        eq(s1.errmsg, "")
        assert(s1.text:find("1 Hub Logs", 1, true) ~= nil, s1.text)
        assert(s1.text:find("2 Plugin Logs", 1, true) ~= nil, s1.text)
        assert(s1.text:find("3 Issues (1)", 1, true) ~= nil, s1.text)
        eq(s1.text:find("noisy debug trace", 1, true), nil)
        assert(s1.text:find("git stderr warning", 1, true) < s1.text:find("github server connected", 1, true))

        -- Press 'f' to cycle to All (Debug) -> debug trace becomes visible
        child.type_keys("f")
        local s2 = snap()
        eq(s2.level, "all")
        assert(s2.text:find("noisy debug trace", 1, true) ~= nil, s2.text)

        -- Press 'o' to switch to oldest-first
        child.type_keys("o")
        local s3 = snap()
        eq(s3.order, "oldest")
        assert(s3.text:find("noisy debug trace", 1, true) < s3.text:find("git stderr warning", 1, true))

        -- Live search '/' for 'stderr', verify no E21 and live filtering, commit with <CR>
        child.type_keys("/", "s", "t", "d", "e", "r", "r", "<CR>")
        local s4 = snap()
        eq(s4.errmsg, "")
        eq(s4.search, "stderr")
        assert(s4.text:find("git stderr warning", 1, true) ~= nil, s4.text)
        eq(s4.text:find("github server connected", 1, true), nil)

        -- Move cursor to the matching warn entry and press 'l' to expand JSON data, then 'h' to collapse
        child.lua([[
            local line = _G.test_ui.views.logs.interactive_lines[1].line
            vim.api.nvim_win_set_cursor(_G.test_ui.window, { line, 0 })
        ]])
        child.type_keys("l")
        assert(snap().text:find('"exitCode": 2', 1, true) ~= nil)
        child.type_keys("h")
        eq(snap().text:find('"exitCode": 2', 1, true), nil)

        -- Reset filters with <Esc>, then switch tabs: 2 -> Plugin Logs, 3 -> Issues
        child.type_keys("<Esc>", "2")
        local s5 = snap()
        eq(s5.tab, "plugin")
        assert(s5.text:find("Plugin workspace review approved", 1, true) ~= nil, s5.text)

        child.type_keys("3")
        local s6 = snap()
        eq(s6.tab, "issues")
        assert(s6.text:find("Sample hub issue", 1, true) ~= nil, s6.text)

        -- Clear Issues tab only with 'x' -> Issues empty, Hub Logs still intact
        child.type_keys("x", "1")
        local s7 = snap()
        eq(s7.tab, "hub")
        assert(s7.text:find("github server connected", 1, true) ~= nil, s7.text)
        eq(s7.text:find("3 Issues (1)", 1, true), nil)
    end)
    child.stop()
    assert(ok, err)
end

return T

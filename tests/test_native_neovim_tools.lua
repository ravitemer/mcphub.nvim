local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local State = require("mcphub.state")
local native = require("mcphub.native")
local protocol = require("mcphub.bridge.protocol")

local T = MiniTest.new_set()

local function get_neovim_server()
    local srv = native.is_native_server("neovim")
    if not srv then
        native.setup({})
        srv = native.is_native_server("neovim")
    end
    assert(srv ~= nil, "Built-in neovim native server should exist")
    srv.status = "connected"
    return srv
end

local function call_neovim(tool_name, args)
    local srv = get_neovim_server()
    local done, res_out, err_out = false, nil, nil
    srv:call_tool(tool_name, args or {}, {
        callback = function(res, err)
            res_out = res
            err_out = err
            done = true
        end,
    })
    assert(
        vim.wait(3000, function()
            return done
        end, 10),
        "Tool timed out: " .. tool_name
    )
    return res_out, err_out
end

local function create_temp_file_buffer(lines, suffix)
    local path = vim.fn.tempname() .. (suffix or ".lua")
    vim.fn.writefile(lines, path)
    vim.cmd("edit " .. vim.fn.fnameescape(path))
    local bufnr = vim.api.nvim_get_current_buf()
    return bufnr, path
end

T["get_editor_state and get_buffer reflect live unsaved edits, cursor, selection, and quickfix"] = function()
    local bufnr, path = create_temp_file_buffer({
        "local function alpha()",
        "    return 1",
        "end",
        "local function beta()",
        "    return alpha() + 2",
        "end",
    })
    local ns = vim.api.nvim_create_namespace("test_neovim_editor_state")
    local orig_qf = vim.fn.getqflist()

    local ok, err = pcall(function()
        -- Introduce an unsaved edit in memory (disk still has `return 1`)
        vim.api.nvim_buf_set_lines(bufnr, 1, 2, false, { "    return 999 -- unsaved in Neovim" })
        vim.api.nvim_win_set_cursor(0, { 2, 4 })
        vim.api.nvim_buf_set_mark(bufnr, "<", 1, 0, {})
        vim.api.nvim_buf_set_mark(bufnr, ">", 3, 2, {})
        vim.diagnostic.set(ns, bufnr, {
            { lnum = 1, col = 4, severity = vim.diagnostic.severity.ERROR, message = "sample error" },
        })
        vim.fn.setqflist({}, "r", {
            title = "Test QF",
            items = { { filename = path, lnum = 5, col = 12, text = "return alpha() + 2" } },
        })

        -- 1. get_editor_state
        local state_res, state_err = call_neovim("get_editor_state", {})
        eq(state_err, nil)
        local text = state_res.result.content[1].text
        assert(text:find(path, 1, true) ~= nil)
        assert(text:find("yes (unsaved)", 1, true) ~= nil)
        assert(text:find("Cursor: line 2, col 5", 1, true) ~= nil)
        assert(text:find("Last Visual Selection (lines 1-3)", 1, true) ~= nil)
        assert(text:find("1 errors, 0 warnings", 1, true) ~= nil)
        assert(text:find("Quickfix List (1 entries: Test QF)", 1, true) ~= nil)

        -- 2. get_buffer returns live unsaved memory line + cursor marker + range pagination
        local buf_res, buf_err = call_neovim("get_buffer", { start_line = 1, end_line = 3 })
        eq(buf_err, nil)
        local btext = buf_res.result.content[1].text
        assert(btext:find("return 999 -- unsaved in Neovim", 1, true) ~= nil)
        assert(btext:find(">    2 |", 1, true) ~= nil)
        assert(btext:find("3 more lines; pass start_line=4", 1, true) ~= nil)
    end)

    vim.diagnostic.reset(ns, bufnr)
    vim.fn.setqflist(orig_qf, "r")
    pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
    pcall(vim.fn.delete, path)
    assert(ok, err)
end

T["open_location jumps cursor in Neovim and populates quickfix list"] = function()
    local bufnr, path = create_temp_file_buffer({ "line1", "line2", "line3 target", "line4" })
    local orig_qf = vim.fn.getqflist()

    local ok, err = pcall(function()
        local res, call_err = call_neovim("open_location", {
            path = path,
            line = 3,
            column = 7,
            quickfix_title = "Jump Targets",
            quickfix = {
                { path = path, line = 3, column = 7, text = "line3 target" },
                { path = path, line = 4, column = 1, text = "line4" },
            },
        })
        eq(call_err, nil)
        local text = res.result.content[1].text
        assert(text:find("at line 3, col 7", 1, true) ~= nil)
        assert(text:find("quickfix list (2 entries)", 1, true) ~= nil)

        local cur = vim.api.nvim_win_get_cursor(0)
        eq(cur[1], 3)
        eq(cur[2], 6) -- 0-based col for 1-based column 7

        local qf = vim.fn.getqflist({ title = 1, items = 1 })
        eq(qf.title, "Jump Targets")
        eq(#qf.items, 2)
    end)

    vim.fn.setqflist(orig_qf, "r")
    pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
    pcall(vim.fn.delete, path)
    assert(ok, err)
end

T["get_diagnostics filters by scope, path, and min_severity and sorts errors first"] = function()
    local b1, p1 = create_temp_file_buffer({ "local x = broken()", "local y = warn_me()" })
    local b2, p2 = create_temp_file_buffer({ "local z = info_only()" })
    local ns = vim.api.nvim_create_namespace("test_neovim_diag_tool")

    local ok, err = pcall(function()
        vim.diagnostic.set(ns, b1, {
            {
                lnum = 1,
                col = 10,
                severity = vim.diagnostic.severity.WARN,
                source = "lua_ls",
                code = "unused-local",
                message = "Unused local `y`",
            },
            {
                lnum = 0,
                col = 10,
                severity = vim.diagnostic.severity.ERROR,
                source = "lua_ls",
                code = "undefined-global",
                message = "Undefined global `broken`",
            },
        })
        vim.diagnostic.set(ns, b2, {
            {
                lnum = 0,
                col = 6,
                severity = vim.diagnostic.severity.INFO,
                source = "stylua",
                message = "Style hint",
            },
        })

        -- Workspace + min_severity=WARN returns ERROR before WARN and omits INFO
        local ws_res = call_neovim("get_diagnostics", { scope = "workspace", min_severity = "WARN" })
        local ws_text = ws_res.result.content[1].text
        local err_pos = ws_text:find("ERROR", 1, true)
        local warn_pos = ws_text:find("WARN", 1, true)
        assert(err_pos ~= nil and warn_pos ~= nil and err_pos < warn_pos)
        assert(ws_text:find("Undefined global `broken`", 1, true) ~= nil)
        assert(ws_text:find("> local x = broken()", 1, true) ~= nil)
        eq(ws_text:find("Style hint", 1, true), nil)

        -- Path filter scopes strictly to b2
        local p2_res = call_neovim("get_diagnostics", { path = p2 })
        local p2_text = p2_res.result.content[1].text
        assert(p2_text:find("Style hint", 1, true) ~= nil)
        eq(p2_text:find("Undefined global", 1, true), nil)
    end)

    vim.diagnostic.reset(ns, b1)
    vim.diagnostic.reset(ns, b2)
    pcall(vim.api.nvim_buf_delete, b1, { force = true })
    pcall(vim.api.nvim_buf_delete, b2, { force = true })
    pcall(vim.fn.delete, p1)
    pcall(vim.fn.delete, p2)
    assert(ok, err)
end

T["lsp_query resolves symbol positions automatically and handles hover, definition, symbols, and workspace symbols"] = function()
    local bufnr, path = create_temp_file_buffer({
        "local function compute_total(items)",
        "    return #items",
        "end",
        "local count = compute_total({ 1, 2 })",
    })
    local uri = vim.uri_from_fname(path)
    local orig_get_clients = vim.lsp.get_clients
    local captured_requests = {}

    local mock_client = {
        name = "mock_lua_ls",
        offset_encoding = "utf-16",
    }
    function mock_client:supports_method(method)
        -- Support both 0.10 dot-call (method as first arg) and 0.11 colon-call (self, method)
        local m = type(self) == "string" and self or method
        return type(m) == "string" and m ~= ""
    end
    function mock_client:request(method, params, cb)
        -- Support both 0.10 dot-call and 0.11 colon-call
        local m, p, callback
        if type(self) == "string" then
            m, p, callback = self, method, params
        else
            m, p, callback = method, params, cb
        end
        table.insert(captured_requests, { method = m, params = p })

        if m == "textDocument/definition" then
            callback(nil, {
                {
                    targetUri = uri,
                    targetSelectionRange = {
                        start = { line = 0, character = 15 },
                        ["end"] = { line = 0, character = 28 },
                    },
                },
            })
        elseif m == "textDocument/hover" then
            callback(nil, {
                contents = { kind = "markdown", value = "```lua\nfunction compute_total(items: table): integer\n```" },
            })
        elseif m == "textDocument/documentSymbol" then
            callback(nil, {
                {
                    name = "compute_total",
                    kind = vim.lsp.protocol.SymbolKind.Function,
                    range = { start = { line = 0, character = 0 }, ["end"] = { line = 2, character = 3 } },
                    selectionRange = { start = { line = 0, character = 15 }, ["end"] = { line = 0, character = 28 } },
                },
            })
        elseif m == "workspace/symbol" then
            callback(nil, {
                {
                    name = "compute_total",
                    kind = vim.lsp.protocol.SymbolKind.Function,
                    containerName = "module",
                    location = {
                        uri = uri,
                        range = { start = { line = 0, character = 15 }, ["end"] = { line = 0, character = 28 } },
                    },
                },
            })
        else
            callback(nil, {})
        end
        return true, 1
    end

    local ok, err = pcall(function()
        vim.lsp.get_clients = function()
            return { mock_client }
        end

        -- 1. definition with symbol hint on line 4 -> automatically resolves col of `compute_total` (0-based 14)
        local def_res = call_neovim("lsp_query", {
            action = "definition",
            path = path,
            line = 4,
            symbol = "compute_total",
        })
        eq(captured_requests[1].method, "textDocument/definition")
        eq(captured_requests[1].params.position.line, 3)
        eq(captured_requests[1].params.position.character, 14)
        local def_text = def_res.result.content[1].text
        assert(def_text:find(path .. ":1:16", 1, true) ~= nil)
        assert(def_text:find("local function compute_total", 1, true) ~= nil)

        -- 2. hover with symbol only (no line/col) -> scans buffer automatically
        local hover_res = call_neovim("lsp_query", {
            action = "hover",
            path = path,
            symbol = "compute_total",
        })
        assert(hover_res.result.content[1].text:find("function compute_total(items: table): integer", 1, true) ~= nil)

        -- 3. document_symbols
        local ds_res = call_neovim("lsp_query", { action = "document_symbols", path = path })
        assert(ds_res.result.content[1].text:find("[Function] compute_total", 1, true) ~= nil)

        -- 4. workspace_symbols
        local ws_res = call_neovim("lsp_query", { action = "workspace_symbols", symbol = "compute" })
        assert(ws_res.result.content[1].text:find("[Function] compute_total in module", 1, true) ~= nil)
    end)

    vim.lsp.get_clients = orig_get_clients
    pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
    pcall(vim.fn.delete, path)
    assert(ok, err)
end

T["bridge acp preset exposes live Neovim/LSP tools and hides redundant shell/disk tools by default"] = function()
    local orig_cfg = State.config
    local orig_hub = State.hub_instance

    local ok, err = pcall(function()
        State.config = { native_servers = {} }
        State.hub_instance = nil
        get_neovim_server()
        local mcphub_srv = native.is_native_server("mcphub")
        if mcphub_srv then
            mcphub_srv.status = "connected"
        end

        local acp_replies = {}
        local acp_session = protocol.new_session({ servers = "native", preset = "acp" }, function(msg)
            table.insert(acp_replies, msg)
        end)
        acp_session:handle_message({ jsonrpc = "2.0", id = 1, method = "tools/list" })

        local acp_by_name = {}
        for _, t in ipairs(acp_replies[1].result.tools) do
            acp_by_name[t.name] = t
        end

        -- Live Neovim superpowers MUST be present with MCP metadata & readOnly annotations
        for _, expected in ipairs({
            "neovim__get_editor_state",
            "neovim__get_buffer",
            "neovim__get_diagnostics",
            "neovim__lsp_query",
            "neovim__open_location",
            "neovim__edit_file",
            "mcphub__get_current_servers",
            "mcphub__toggle_mcp_server",
        }) do
            assert(acp_by_name[expected] ~= nil, "Expected ACP tool missing: " .. expected)
        end
        eq(acp_by_name["neovim__get_diagnostics"].annotations.readOnlyHint, true)
        eq(acp_by_name["neovim__lsp_query"].annotations.readOnlyHint, true)

        -- Redundant shell/disk tools MUST be hidden under preset = "acp"
        for _, hidden in ipairs(protocol.ACP_REDUNDANT_TOOLS) do
            eq(acp_by_name[hidden], nil)
        end

        -- Under preset = "full", all redundant tools are exposed too
        local full_replies = {}
        local full_session = protocol.new_session({ servers = "native", preset = "full" }, function(msg)
            table.insert(full_replies, msg)
        end)
        full_session:handle_message({ jsonrpc = "2.0", id = 2, method = "tools/list" })
        local full_by_name = {}
        for _, t in ipairs(full_replies[1].result.tools) do
            full_by_name[t.name] = t
        end
        assert(full_by_name["neovim__execute_lua"] ~= nil)
        assert(full_by_name["neovim__read_file"] ~= nil)
    end)

    State.config = orig_cfg
    State.hub_instance = orig_hub
    assert(ok, err)
end

T["all built-in native tools have uniform titles/annotations and neovim prompts replace parrot"] = function()
    local nv = get_neovim_server()
    local mh = native.is_native_server("mcphub")
    assert(mh ~= nil)
    mh.status = "connected"

    for _, srv in ipairs({ nv, mh }) do
        for _, tool in ipairs(srv.capabilities.tools or {}) do
            assert(type(tool.title) == "string" and tool.title ~= "", "Missing title on tool: " .. tostring(tool.name))
            assert(type(tool.annotations) == "table", "Missing annotations on tool: " .. tostring(tool.name))
        end
        for _, prompt in ipairs(srv.capabilities.prompts or {}) do
            assert(
                type(prompt.title) == "string" and prompt.title ~= "",
                "Missing title on prompt: " .. tostring(prompt.name)
            )
            assert(prompt.name ~= "parrot", "Legacy parrot prompt should be removed")
        end
    end

    local bufnr, path = create_temp_file_buffer({ "local a = 1", "local b = 2" })
    local ns = vim.api.nvim_create_namespace("test_neovim_prompts")
    local ok, err = pcall(function()
        vim.api.nvim_buf_set_lines(bufnr, 1, 2, false, { "local b = 42 -- changed" })
        vim.api.nvim_win_set_cursor(0, { 2, 0 })
        vim.diagnostic.set(ns, bufnr, {
            { lnum = 1, col = 6, severity = vim.diagnostic.severity.WARN, message = "Unused local `b`" },
        })

        local function get_prompt(name, args)
            local done, out, perr = false, nil, nil
            nv:get_prompt(name, args or {}, {
                callback = function(r, e)
                    out, perr, done = r, e, true
                end,
            })
            assert(vim.wait(2000, function()
                return done
            end, 10))
            eq(perr, nil)
            return out.result.messages[1].content.text
        end

        local diag_txt = get_prompt("fix_diagnostics", { scope = "buffer" })
        assert(diag_txt:find("Unused local `b`", 1, true) ~= nil)

        local diff_txt = get_prompt("review_unsaved")
        assert(diff_txt:find("-local b = 2", 1, true) ~= nil)
        assert(diff_txt:find("+local b = 42 -- changed", 1, true) ~= nil)

        local exp_txt = get_prompt("explain_cursor")
        assert(exp_txt:find(">    2 | local b = 42 -- changed", 1, true) ~= nil)
    end)

    vim.diagnostic.reset(ns, bufnr)
    pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
    pcall(vim.fn.delete, path)
    assert(ok, err)
end

return T

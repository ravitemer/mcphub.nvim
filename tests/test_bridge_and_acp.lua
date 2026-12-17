local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local State = require("mcphub.state")
local bridge = require("mcphub.bridge")
local protocol = require("mcphub.bridge.protocol")
local uv = vim.uv or vim.loop

local T = MiniTest.new_set({
    hooks = {
        post_case = function()
            bridge.stop()
        end,
    },
})

local function make_native_stub(name, opts)
    opts = opts or {}
    local server = {
        name = name,
        displayName = opts.displayName or name,
        description = opts.description or "",
        status = opts.status or "connected",
        is_native = true,
        capabilities = {
            tools = opts.tools or {},
            resources = opts.resources or {},
            resourceTemplates = opts.resourceTemplates or {},
            prompts = opts.prompts or {},
        },
    }
    function server:call_tool(tool_name, args, call_opts)
        if opts.on_call_tool then
            return opts.on_call_tool(tool_name, args, call_opts)
        end
        local res = {
            result = {
                content = {
                    { type = "text", text = string.format("native:%s:%s", name, tool_name) },
                },
            },
        }
        if call_opts and call_opts.callback then
            call_opts.callback(res, nil)
            return
        end
        return res, nil
    end
    function server:find_matching_resource(uri)
        for _, r in ipairs(self.capabilities.resources) do
            if r.uri == uri then
                return r, {}
            end
        end
        for _, tmpl in ipairs(self.capabilities.resourceTemplates) do
            if tmpl.uriTemplate == "demo://item/{id}" and uri:match("^demo://item/([^/]+)$") then
                return tmpl, { id = uri:match("^demo://item/([^/]+)$") }
            end
        end
        return nil
    end
    function server:access_resource(uri, call_opts)
        local res = {
            result = {
                contents = {
                    { uri = uri, text = "resource:" .. name .. ":" .. uri, mimeType = "text/plain" },
                },
            },
        }
        if call_opts and call_opts.callback then
            call_opts.callback(res, nil)
            return
        end
        return res, nil
    end
    function server:get_prompt(prompt_name, args, call_opts)
        local res = {
            result = {
                description = "prompt:" .. prompt_name,
                messages = {
                    {
                        role = "user",
                        content = { type = "text", text = "hello " .. tostring(args and args.who or "world") },
                    },
                },
            },
        }
        if call_opts and call_opts.callback then
            call_opts.callback(res, nil)
            return
        end
        return res, nil
    end
    return server
end

local function with_mock_env(setup_fn, body_fn)
    local orig_cfg = State.config
    local orig_hub = State.hub_instance
    local orig_servers = State.server_state.servers
    local orig_native = State.server_state.native_servers
    local orig_cache = State.config_files_cache
    local orig_current = State.current_hub
    local orig_auto = vim.g.mcphub_auto_approve

    local ok, err = pcall(function()
        setup_fn()
        body_fn()
    end)

    State.config = orig_cfg
    State.hub_instance = orig_hub
    State.server_state.servers = orig_servers
    State.server_state.native_servers = orig_native
    State.config_files_cache = orig_cache
    State.current_hub = orig_current
    vim.g.mcphub_auto_approve = orig_auto
    assert(ok, err)
end

T["protocol negotiates MCP initialize, ping, notifications, and error codes"] = function()
    local replies = {}
    local session = protocol.new_session({ servers = "native" }, function(msg)
        table.insert(replies, msg)
    end)

    session:handle_message({
        jsonrpc = "2.0",
        id = 1,
        method = "initialize",
        params = { protocolVersion = "2025-11-25" },
    })
    eq(#replies, 1)
    eq(replies[1].id, 1)
    eq(replies[1].result.protocolVersion, "2025-11-25")
    eq(replies[1].result.capabilities.tools.listChanged, true)
    eq(replies[1].result.capabilities.resources.listChanged, true)
    eq(replies[1].result.capabilities.prompts.listChanged, true)
    eq(replies[1].result.serverInfo.name, "mcphub.nvim")

    -- Notifications must NOT produce a response
    session:handle_message({ jsonrpc = "2.0", method = "notifications/initialized" })
    eq(#replies, 1)

    -- Ping returns an empty JSON object ({})
    session:handle_message({ jsonrpc = "2.0", id = 2, method = "ping" })
    eq(#replies, 2)
    eq(vim.json.encode(replies[2].result), "{}")

    -- Unknown method -> METHOD_NOT_FOUND
    session:handle_message({ jsonrpc = "2.0", id = 3, method = "does/not/exist" })
    eq(replies[3].error.code, protocol.ERR.METHOD_NOT_FOUND)

    -- Malformed JSON line -> PARSE_ERROR
    session:handle_line("{bad json")
    eq(replies[4].error.code, protocol.ERR.PARSE_ERROR)
    eq(session:pending_count(), 0)
end

T["protocol filters servers/tools, sanitizes schemas, and caps 64-char names"] = function()
    local long_name = "extremely_long_tool_name_that_definitely_exceeds_sixty_four_characters_total"
    local demo_native = make_native_stub("demo_native", {
        tools = {
            {
                name = "inspect_lsp",
                title = "Inspect LSP",
                description = "Inspect live diagnostics",
                inputSchema = {
                    type = "object",
                    ["$schema"] = "https://json-schema.org/draft/2020-12/schema",
                    properties = {
                        file = { type = "string", examples = { "a.lua" }, const = "main.lua" },
                    },
                },
            },
            {
                name = "run_command",
                description = "Redundant shell command",
                inputSchema = {},
            },
            {
                name = long_name,
                description = "Long tool name",
            },
        },
    })
    local ext_server = {
        name = "github",
        status = "connected",
        capabilities = {
            tools = {
                { name = "get_me", description = "Get authenticated user" },
                { name = "delete_repo", description = "Delete repo" },
            },
            resources = {},
            resourceTemplates = {},
            prompts = {},
        },
    }

    with_mock_env(function()
        State.config = {
            bridge = {
                servers = "all",
                exclude_tools = { "demo_native__run_command", "github__delete_*" },
            },
        }
        State.server_state.native_servers = { demo_native }
        State.server_state.servers = { ext_server }
        State.hub_instance = {
            is_ready = function()
                return true
            end,
            get_servers = function()
                return { ext_server, demo_native }
            end,
        }
    end, function()
        local replies = {}
        local session = protocol.new_session({}, function(msg)
            table.insert(replies, msg)
        end)

        session:handle_message({ jsonrpc = "2.0", id = 10, method = "tools/list" })
        eq(#replies, 1)
        local names = {}
        local by_name = {}
        for _, t in ipairs(replies[1].result.tools) do
            table.insert(names, t.name)
            by_name[t.name] = t
            assert(#t.name <= 64, "Tool name exceeded 64 chars: " .. t.name)
        end

        -- Filtered out excluded tools
        eq(by_name["demo_native__run_command"], nil)
        eq(by_name["github__delete_repo"], nil)

        -- Kept allowed tools with sanitized schemas and MCP 2025-06-18 title
        assert(by_name["github__get_me"] ~= nil)
        assert(by_name["demo_native__inspect_lsp"] ~= nil)
        eq(by_name["demo_native__inspect_lsp"].title, "Inspect LSP")
        eq(by_name["demo_native__inspect_lsp"].inputSchema["$schema"], nil)
        eq(by_name["demo_native__inspect_lsp"].inputSchema.properties.file.examples, nil)
        eq(by_name["demo_native__inspect_lsp"].inputSchema.properties.file.enum, { "main.lua" })

        -- Empty inputSchema normalized to valid object with {} properties
        local encoded_github = vim.json.encode(by_name["github__get_me"].inputSchema)
        assert(encoded_github:find('"properties":{}', 1, true) ~= nil, encoded_github)

        -- servers = "native" hides external github server
        local native_replies = {}
        local native_session = protocol.new_session({ servers = "native" }, function(msg)
            table.insert(native_replies, msg)
        end)
        native_session:handle_message({ jsonrpc = "2.0", id = 11, method = "tools/list" })
        for _, t in ipairs(native_replies[1].result.tools) do
            assert(not vim.startswith(t.name, "github__"), "Unexpected external tool: " .. t.name)
        end
    end)
end

T["protocol calls native tools, respects delegate vs mcphub approvals, and blocks excluded tools"] = function()
    local received_caller = nil
    local demo_native = make_native_stub("demo_native", {
        tools = {
            { name = "echo_tool", description = "Echo input" },
            { name = "blocked_tool", description = "Should be blocked" },
        },
        on_call_tool = function(tool_name, args, call_opts)
            received_caller = call_opts and call_opts.caller or nil
            local res = {
                result = {
                    content = { { type = "text", text = tool_name .. ":" .. tostring(args.msg) } },
                    structuredContent = { echoed = args.msg },
                },
            }
            call_opts.callback(res, nil)
        end,
    })

    local shared = require("mcphub.extensions.shared")
    local orig_prompt = shared.show_mcp_tool_prompt
    local prompt_calls = 0

    with_mock_env(function()
        State.config = {
            auto_approve = false,
            bridge = {
                servers = "native",
                exclude_tools = { "demo_native__blocked_tool" },
            },
        }
        State.server_state.native_servers = { demo_native }
        State.hub_instance = nil
        shared.show_mcp_tool_prompt = function()
            prompt_calls = prompt_calls + 1
            return false, true -- simulate user denying in mcphub mode
        end
    end, function()
        local ok_body, err_body = pcall(function()
            -- 1. Delegate mode: skips mcphub confirmation popup, preserves caller.auto_approve = false
            local replies = {}
            local s_delegate = protocol.new_session({ servers = "native", approval = "delegate" }, function(msg)
                table.insert(replies, msg)
            end)
            s_delegate:handle_message({
                jsonrpc = "2.0",
                id = 1,
                method = "tools/call",
                params = { name = "demo_native__echo_tool", arguments = { msg = "hi" } },
            })
            eq(prompt_calls, 0)
            eq(received_caller.type, "acp")
            eq(received_caller.auto_approve, false)
            eq(replies[1].result.content[1].text, "echo_tool:hi")
            eq(replies[1].result.structuredContent.echoed, "hi")

            -- 2. Blocked tool rejected before execution
            s_delegate:handle_message({
                jsonrpc = "2.0",
                id = 2,
                method = "tools/call",
                params = { name = "demo_native__blocked_tool", arguments = {} },
            })
            eq(replies[2].error.code, protocol.ERR.INVALID_PARAMS)

            -- 3. mcphub approval mode invokes confirmation popup and returns isError when user cancels
            local mcphub_replies = {}
            local s_mcphub = protocol.new_session({ servers = "native", approval = "mcphub" }, function(msg)
                table.insert(mcphub_replies, msg)
            end)
            s_mcphub:handle_message({
                jsonrpc = "2.0",
                id = 3,
                method = "tools/call",
                params = { name = "demo_native__echo_tool", arguments = { msg = "nope" } },
            })
            eq(prompt_calls, 1)
            eq(mcphub_replies[1].result.isError, true)
            assert(mcphub_replies[1].result.content[1].text:find("cancelled", 1, true) ~= nil)
        end)
        shared.show_mcp_tool_prompt = orig_prompt
        assert(ok_body, err_body)
    end)
end

T["protocol serves resources, resource templates, and prompts"] = function()
    local demo_native = make_native_stub("demo_native", {
        resources = {
            { uri = "demo://status", name = "Status", description = "Live status", mimeType = "text/plain" },
        },
        resourceTemplates = {
            { uriTemplate = "demo://item/{id}", name = "Item", description = "Fetch item", mimeType = "text/plain" },
        },
        prompts = {
            {
                name = "greet",
                description = "Greet user",
                arguments = { { name = "who", required = true } },
            },
        },
    })

    with_mock_env(function()
        State.config = { bridge = { servers = "native" } }
        State.server_state.native_servers = { demo_native }
        State.hub_instance = nil
    end, function()
        local replies = {}
        local session = protocol.new_session({ servers = "native" }, function(msg)
            table.insert(replies, msg)
        end)

        session:handle_message({ jsonrpc = "2.0", id = 1, method = "resources/list" })
        eq(#replies[1].result.resources, 1)
        eq(replies[1].result.resources[1].uri, "demo://status")

        session:handle_message({ jsonrpc = "2.0", id = 2, method = "resources/templates/list" })
        eq(#replies[2].result.resourceTemplates, 1)
        eq(replies[2].result.resourceTemplates[1].uriTemplate, "demo://item/{id}")

        session:handle_message({
            jsonrpc = "2.0",
            id = 3,
            method = "resources/read",
            params = { uri = "demo://status" },
        })
        eq(replies[3].result.contents[1].text, "resource:demo_native:demo://status")

        session:handle_message({
            jsonrpc = "2.0",
            id = 4,
            method = "resources/read",
            params = { uri = "demo://item/42" },
        })
        eq(replies[4].result.contents[1].text, "resource:demo_native:demo://item/42")

        session:handle_message({ jsonrpc = "2.0", id = 5, method = "prompts/list" })
        eq(replies[5].result.prompts[1].name, "demo_native__greet")

        session:handle_message({
            jsonrpc = "2.0",
            id = 6,
            method = "prompts/get",
            params = { name = "demo_native__greet", arguments = { who = "Neovim" } },
        })
        eq(replies[6].result.messages[1].content.text, "hello Neovim")
    end)
end

T["real uv pipe bridge + headless nvim stdio_relay round-trips MCP JSON-RPC with 0600 socket"] = function()
    local demo_native = make_native_stub("live_native", {
        tools = {
            { name = "ping_editor", description = "Ping live Neovim editor" },
        },
        on_call_tool = function(_, args, call_opts)
            -- Async timer proves non-blocking round-trip through libuv pipe + stdio relay
            vim.defer_fn(function()
                call_opts.callback({
                    result = {
                        content = { { type = "text", text = "pong:" .. tostring(args.token or "") } },
                    },
                }, nil)
            end, 15)
        end,
    })

    with_mock_env(function()
        State.config = { bridge = { servers = "native" } }
        State.server_state.native_servers = { demo_native }
        State.hub_instance = nil
    end, function()
        local entry, err = bridge.acp_server({ servers = "native" })
        eq(err, nil)
        assert(type(entry) == "table")
        eq(entry.name, "mcphub")
        eq(vim.json.encode(entry.env), "[]")

        -- Security check: never expose vim.v.servername in bridge args
        local joined_args = table.concat(entry.args, " ")
        if vim.v.servername and vim.v.servername ~= "" then
            eq(joined_args:find(vim.v.servername, 1, true), nil)
        end

        local pipe_path = bridge.get_pipe_path()
        assert(type(pipe_path) == "string" and pipe_path ~= "")

        if vim.fn.has("win32") == 0 and vim.fn.has("win64") == 0 then
            assert(#pipe_path < 100, "Unix socket path must stay under macOS 104-byte sun_path limit: " .. pipe_path)
            local stat = uv.fs_lstat(pipe_path)
            assert(stat ~= nil and stat.type == "socket")
            eq(stat.mode % 512, 384) -- 0600
        end

        -- Launch the real zero-dep stdio_relay.lua process and exchange MCP frames over stdin/stdout
        local cmd = { entry.command }
        vim.list_extend(cmd, entry.args)
        local payload = table.concat({
            vim.json.encode({
                jsonrpc = "2.0",
                id = 1,
                method = "initialize",
                params = { protocolVersion = "2025-11-25" },
            }),
            vim.json.encode({ jsonrpc = "2.0", method = "notifications/initialized" }),
            vim.json.encode({ jsonrpc = "2.0", id = 2, method = "tools/list" }),
            vim.json.encode({
                jsonrpc = "2.0",
                id = 3,
                method = "tools/call",
                params = { name = "live_native__ping_editor", arguments = { token = "ok-42" } },
            }),
        }, "\n") .. "\n"

        local done = false
        local result_obj = nil
        vim.system(cmd, { stdin = payload, text = true }, function(res)
            result_obj = res
            done = true
        end)

        local ok_wait = vim.wait(8000, function()
            return done
        end, 10)
        assert(ok_wait, "stdio_relay.lua timed out")
        eq(result_obj.code, 0)

        local out_lines = vim.split(vim.trim(result_obj.stdout or ""), "\n", { plain = true })
        eq(#out_lines, 3)

        local by_id = {}
        for _, line in ipairs(out_lines) do
            local decoded = vim.json.decode(line)
            by_id[decoded.id] = decoded
        end

        eq(by_id[1].result.serverInfo.name, "mcphub.nvim")
        eq(by_id[2].result.tools[1].name, "live_native__ping_editor")
        eq(by_id[3].result.content[1].text, "pong:ok-42")

        bridge.stop()
        eq(bridge.is_running(), false)
        if vim.fn.has("win32") == 0 and vim.fn.has("win64") == 0 then
            eq(uv.fs_lstat(pipe_path), nil)
        end
    end)
end

T["bridge supports concurrent clients and broadcasts list_changed notifications to all"] = function()
    local path, err = bridge.start({ servers = "native" })
    eq(err, nil)

    local function connect_client()
        local c = uv.new_pipe(false)
        local messages = {}
        local connected = false
        local buf = ""
        c:connect(path, function(cerr)
            assert(not cerr, tostring(cerr))
            connected = true
            c:read_start(function(rerr, chunk)
                if rerr or not chunk then
                    return
                end
                buf = buf .. chunk
                while true do
                    local nl = buf:find("\n", 1, true)
                    if not nl then
                        break
                    end
                    local line = buf:sub(1, nl - 1)
                    buf = buf:sub(nl + 1)
                    if vim.trim(line) ~= "" then
                        table.insert(messages, vim.json.decode(line))
                    end
                end
            end)
        end)
        assert(vim.wait(2000, function()
            return connected
        end, 10))
        return c, messages
    end

    local c1, m1 = connect_client()
    local c2, m2 = connect_client()

    local init_line = vim.json.encode({
        jsonrpc = "2.0",
        id = 1,
        method = "initialize",
        params = { protocolVersion = "2025-11-25" },
    }) .. "\n"
    c1:write(init_line)
    c2:write(init_line)

    assert(vim.wait(2000, function()
        return #m1 >= 1 and #m2 >= 1 and bridge.client_count() == 2
    end, 10))

    State:emit("servers_updated", {})

    assert(vim.wait(2000, function()
        return #m1 >= 4 and #m2 >= 4
    end, 10))

    local function has_method(list, method)
        for _, item in ipairs(list) do
            if item.method == method then
                return true
            end
        end
        return false
    end

    eq(has_method(m1, "notifications/tools/list_changed"), true)
    eq(has_method(m2, "notifications/tools/list_changed"), true)
    eq(has_method(m1, "notifications/resources/list_changed"), true)
    eq(has_method(m2, "notifications/prompts/list_changed"), true)

    pcall(c1.close, c1)
    pcall(c2.close, c2)
end

T["codecompanion acp.inject attaches mcphub without duplicating or touching HTTP adapters"] = function()
    local acp_ext = require("mcphub.extensions.codecompanion.acp")

    local acp_adapter = {
        name = "gemini_cli",
        type = "acp",
        defaults = { mcpServers = {} },
    }
    acp_ext.inject(acp_adapter, { enabled = true })
    eq(#acp_adapter.defaults.mcpServers, 1)
    eq(acp_adapter.defaults.mcpServers[1].name, "mcphub")
    eq(vim.json.encode(acp_adapter.defaults.mcpServers[1].env), "[]")

    -- Re-injecting is idempotent (no duplicates)
    acp_ext.inject(acp_adapter, { enabled = true })
    eq(#acp_adapter.defaults.mcpServers, 1)

    -- Adapter allowlist skips non-matching ACP adapters
    local other_acp = { name = "opencode", type = "acp", defaults = { mcpServers = {} } }
    acp_ext.inject(other_acp, { enabled = true, adapters = { "gemini_cli", "codex" } })
    eq(#other_acp.defaults.mcpServers, 0)

    -- Never touches HTTP adapters
    local http_adapter = { name = "gemini", type = "http", defaults = {} }
    acp_ext.inject(http_adapter, { enabled = true })
    eq(http_adapter.defaults.mcpServers, nil)
end

T["is_gemini_folder_trusted evaluates TRUST_FOLDER, TRUST_PARENT, DO_NOT_TRUST, and missing file"] = function()
    local acp_ext = require("mcphub.extensions.codecompanion.acp")
    local tmp = vim.fn.tempname() .. ".json"
    local ok, err = pcall(function()
        -- Missing file -> nil (cannot determine)
        eq(acp_ext.is_gemini_folder_trusted("/tmp/project", tmp), nil)

        local rules = {
            ["/tmp/trusted_root"] = "TRUST_FOLDER",
            ["/tmp/trusted_root/untrusted_sub"] = "DO_NOT_TRUST",
            ["/tmp/parent_scope/child"] = "TRUST_PARENT",
        }
        vim.fn.writefile({ vim.json.encode(rules) }, tmp)

        eq(acp_ext.is_gemini_folder_trusted("/tmp/trusted_root", tmp), true)
        eq(acp_ext.is_gemini_folder_trusted("/tmp/trusted_root/nested/app", tmp), true)
        eq(acp_ext.is_gemini_folder_trusted("/tmp/trusted_root/untrusted_sub", tmp), false)
        eq(acp_ext.is_gemini_folder_trusted("/tmp/trusted_root/untrusted_sub/deep", tmp), false)
        eq(acp_ext.is_gemini_folder_trusted("/tmp/parent_scope/sibling", tmp), true)
        eq(acp_ext.is_gemini_folder_trusted("/tmp/other_dir", tmp), false)
    end)
    pcall(vim.fn.delete, tmp)
    assert(ok, err)
end

T["client_config.show Tab 3 exports Neovim Bridge JSON even without active hub"] = function()
    local client_config = require("mcphub.utils.client_config")
    with_mock_env(function()
        State.config = { port = 37373 }
        State.hub_instance = nil
    end, function()
        client_config.show()
        local win = vim.api.nvim_get_current_win()
        local buf = vim.api.nvim_win_get_buf(win)
        local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
        assert(text:find("Neovim Bridge", 1, true) ~= nil)
        assert(text:find("stdio_relay.lua", 1, true) ~= nil)

        -- Yank Tab 3 JSON with 'n'
        vim.api.nvim_feedkeys("n", "x", false)
        vim.wait(100, function()
            return not vim.api.nvim_win_is_valid(win)
        end, 10)
        local parsed = vim.json.decode(vim.fn.getreg('"'))
        assert(type(parsed.mcpServers.mcphub.command) == "string")
        assert(vim.tbl_contains(parsed.mcpServers.mcphub.args, "--headless"))
    end)
end

T["stdio_relay module can be safely required without exiting (Nix nvimRequireCheck)"] = function()
    package.loaded["mcphub.bridge.stdio_relay"] = nil
    local relay = require("mcphub.bridge.stdio_relay")
    eq(type(relay), "table")
    eq(type(relay.run), "function")
end

return T

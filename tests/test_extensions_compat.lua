local T = MiniTest.new_set()
local eq = MiniTest.expect.equality

T["extensions.shared.parse_params validates tool and resource actions and decodes JSON strings"] = function()
    local shared = require("mcphub.extensions.shared")

    local tool_ok = shared.parse_params({
        server_name = "demo",
        tool_name = "say_hello",
        tool_input = '{"name":"Ravi"}',
    }, "use_mcp_tool")
    eq(#tool_ok.errors, 0)
    eq(tool_ok.server_name, "demo")
    eq(tool_ok.tool_name, "say_hello")
    eq(tool_ok.arguments, { name = "Ravi" })

    local res_ok = shared.parse_params({
        server_name = "demo",
        uri = "file:///tmp/notes.md",
    }, "access_mcp_resource")
    eq(#res_ok.errors, 0)
    eq(res_ok.uri, "file:///tmp/notes.md")

    local missing_tool = shared.parse_params({ server_name = "demo" }, "use_mcp_tool")
    assert(#missing_tool.errors >= 1)

    local missing_uri = shared.parse_params({ server_name = "demo" }, "access_mcp_resource")
    assert(#missing_uri.errors >= 1)

    local bad_action = shared.parse_params({ server_name = "demo" }, "unknown_action")
    assert(#bad_action.errors >= 1)
end

T["extensions.shared.is_auto_approved_in_server respects boolean true, tool arrays, and false"] = function()
    local shared = require("mcphub.extensions.shared")
    local cfg_mgr = require("mcphub.utils.config_manager")
    local orig = cfg_mgr.get_server_config
    local ok, err = pcall(function()
        cfg_mgr.get_server_config = function(name)
            if name == "all_ok" then
                return { autoApprove = true }
            elseif name == "partial" then
                return { autoApprove = { "read_file", "list_dir" } }
            elseif name == "none" then
                return { autoApprove = false }
            end
            return nil
        end
        eq(shared.is_auto_approved_in_server("all_ok", "anything"), true)
        eq(shared.is_auto_approved_in_server("partial", "read_file"), true)
        eq(shared.is_auto_approved_in_server("partial", "delete_file"), false)
        eq(shared.is_auto_approved_in_server("none", "read_file"), false)
        eq(shared.is_auto_approved_in_server("missing", "read_file"), false)
    end)
    cfg_mgr.get_server_config = orig
    assert(ok, err)
end

T["codecompanion output handlers support both v18 4-arg and v19 3-arg callback signatures"] = function()
    local core = require("mcphub.extensions.codecompanion.core")
    local orig_cfg = package.loaded["codecompanion.config"]
    local orig_helpers = package.loaded["codecompanion.interactions.chat.helpers"]
    local outputs = {}

    local ok, err = pcall(function()
        package.loaded["codecompanion.config"] = { constants = { USER_ROLE = "user" } }
        package.loaded["codecompanion.interactions.chat.helpers"] = { add_image = function() end }

        local chat = {
            add_tool_output = function(_, tool, llm_msg, user_msg)
                table.insert(outputs, { tool = tool, llm = llm_msg, user = user_msg })
            end,
        }
        local agent = { chat = chat }
        local handlers = core.create_output_handlers("demo_tool", true, { show_result_in_chat = true })

        -- v18 style: (tool, agent, cmd, stdout/stderr)
        handlers.success({ name = "v18_ok" }, agent, {}, { { text = "hello-v18" } })
        handlers.error({ name = "v18_err" }, agent, {}, { "boom-v18" })

        -- v19 style: (tool, output, { tools = agent, cmd = ... })
        handlers.success({ name = "v19_ok" }, { { text = "hello-v19" } }, { tools = agent, cmd = {} })
        handlers.error({ name = "v19_err" }, { "boom-v19" }, { tools = agent, cmd = {} })

        eq(#outputs, 4)
        assert(outputs[1].llm:find("hello-v18", 1, true) ~= nil)
        assert(outputs[2].llm:find("boom-v18", 1, true) ~= nil)
        assert(outputs[3].llm:find("hello-v19", 1, true) ~= nil)
        assert(outputs[4].llm:find("boom-v19", 1, true) ~= nil)
    end)
    package.loaded["codecompanion.config"] = orig_cfg
    package.loaded["codecompanion.interactions.chat.helpers"] = orig_helpers
    assert(ok, err)
end

T["codecompanion v20 sends structured tool output, respects visibility, and uses chat:add_image_message"] = function()
    local core = require("mcphub.extensions.codecompanion.core")
    local image_cache = require("mcphub.utils.image_cache")
    local orig_save_image = image_cache.save_image
    local orig_cc = package.loaded["codecompanion"]
    local orig_cfg = package.loaded["codecompanion.config"]
    local orig_helpers = package.loaded["codecompanion.interactions.chat.helpers"]

    local ok, err = pcall(function()
        image_cache.save_image = function()
            return "/tmp/mcphub-test-image.png"
        end
        package.loaded["codecompanion"] = {
            version = function()
                return "20.6.0"
            end,
        }
        package.loaded["codecompanion.config"] = { constants = { LLM_ROLE = "llm", USER_ROLE = "user" } }
        -- Explicitly unset helpers (removed in v20) to verify no crash
        package.loaded["codecompanion.interactions.chat.helpers"] = nil

        local function run_case(show_result, is_error, with_image)
            local calls = {}
            local chat = {
                MESSAGE_TYPES = { TOOL_MESSAGE = "tool_message" },
                add_tool_output = function(_, ...)
                    table.insert(calls, { method = "add_tool_output", args = { ... } })
                end,
                add_buf_message = function(_, ...)
                    table.insert(calls, { method = "add_buf_message", args = { ... } })
                end,
                add_image_message = function(_, image, opts)
                    table.insert(calls, { method = "add_image_message", image = image, opts = opts })
                end,
            }
            local tool = { name = "use_mcp_tool" }
            local handlers = core.create_output_handlers("use_mcp_tool", true, { show_result_in_chat = show_result })
            if is_error then
                handlers.error(tool, { "MCP error" }, { tools = { chat = chat } })
            else
                local payload = { text = "MCP result" }
                if with_image then
                    payload.images = { { data = "iVBORw0KGgo=", mimeType = "image/png" } }
                end
                handlers.success(tool, { payload }, { tools = { chat = chat } })
            end
            return calls, tool
        end

        local visible_calls, tool = run_case(true, false, false)
        eq(#visible_calls, 2)
        eq(visible_calls[1].method, "add_tool_output")
        eq(visible_calls[1].args[1], tool)
        eq(type(visible_calls[1].args[2]), "table")
        assert(visible_calls[1].args[2].content:find("MCP result", 1, true) ~= nil)
        eq(visible_calls[2].method, "add_buf_message")
        eq(visible_calls[2].args[1].role, "llm")
        eq(visible_calls[2].args[2].type, "tool_message")

        local hidden_calls = run_case(false, false, false)
        eq(#hidden_calls, 1)

        local error_calls = run_case(false, true, false)
        eq(#error_calls, 2)
        assert(error_calls[2].args[1].content:find("MCP error", 1, true) ~= nil)

        local img_calls = run_case(false, false, true)
        eq(#img_calls, 3)
        eq(img_calls[3].method, "add_image_message")
        eq(img_calls[3].image.mimetype, "image/png")
    end)

    image_cache.save_image = orig_save_image
    package.loaded["codecompanion"] = orig_cc
    package.loaded["codecompanion.config"] = orig_cfg
    package.loaded["codecompanion.interactions.chat.helpers"] = orig_helpers
    assert(ok, err)
end

T["codecompanion variables.register supports v20/v19/v18/legacy schemas and cleans up safely"] = function()
    local mcphub = require("mcphub")
    local orig_get = mcphub.get_hub_instance
    local orig_cfg = package.loaded["codecompanion.config"]

    local ok, err = pcall(function()
        mcphub.get_hub_instance = function()
            return {
                get_resources = function()
                    return { { server_name = "demo", uri = "demo://info", name = "info", description = "Info" } }
                end,
            }
        end

        local vars = require("mcphub.extensions.codecompanion.variables")
        local schemas = {
            {
                name = "v20/v19 shared.editor_context",
                cfg = { interactions = { shared = { editor_context = { user_var = {}, old = { _mcphub = true } } } } },
                get = function(c)
                    return c.interactions.shared.editor_context
                end,
            },
            {
                name = "v19 chat.editor_context",
                cfg = { interactions = { chat = { editor_context = { user_var = {}, old = { id = "mcpold" } } } } },
                get = function(c)
                    return c.interactions.chat.editor_context
                end,
            },
            {
                name = "v18 chat.variables",
                cfg = { interactions = { chat = { variables = { user_var = {} } } } },
                get = function(c)
                    return c.interactions.chat.variables
                end,
            },
            {
                name = "legacy strategies.chat.variables",
                cfg = { strategies = { chat = { variables = { user_var = {} } } } },
                get = function(c)
                    return c.strategies.chat.variables
                end,
            },
        }

        for _, case in ipairs(schemas) do
            package.loaded["codecompanion.config"] = case.cfg
            vars.register({})
            local target = case.get(case.cfg)
            assert(target["mcp:demo:info"] ~= nil, "missing registered var for " .. case.name)
            assert(target["mcp:demo:info"].description:find("demo://info", 1, true) ~= nil)
            assert(target.user_var ~= nil, "user var removed for " .. case.name)
            eq(target.old, nil)
        end

        -- Missing schemas do not crash
        package.loaded["codecompanion.config"] = {}
        vars.register({})
    end)

    mcphub.get_hub_instance = orig_get
    package.loaded["codecompanion.config"] = orig_cfg
    assert(ok, err)
end

T["codecompanion variables.build_resource_id creates readable mcp:server:name IDs with _2 deduplication"] = function()
    local vars = require("mcphub.extensions.codecompanion.variables")
    local used = {}
    eq(
        vars.build_resource_id(
            { server_name = "github", name = "issue_write_ui", uri = "ui://github-mcp-server/issue-write" },
            used
        ),
        "mcp:github:issue_write_ui"
    )
    eq(
        vars.build_resource_id(
            { server_name = "github", name = "issue_write_ui", uri = "ui://github-mcp-server/issue-write-v2" },
            used
        ),
        "mcp:github:issue_write_ui_2"
    )
    eq(
        vars.build_resource_id(
            { server_name = "github", name = "issue_write_ui", uri = "ui://github-mcp-server/issue-write-v3" },
            used
        ),
        "mcp:github:issue_write_ui_3"
    )
    eq(
        vars.build_resource_id({ server_name = "my server", name = "", uri = "file:///docs/readme.md" }, used),
        "mcp:my_server:readme_md"
    )
end

T["codecompanion slash_commands uses prompt:add on v20 and highlights codecompanion_chat_input"] = function()
    local mcphub = require("mcphub")
    local orig_get = mcphub.get_hub_instance
    local orig_cfg = package.loaded["codecompanion.config"]

    local ok, err = pcall(function()
        local config = {
            constants = { LLM_ROLE = "llm", SYSTEM_ROLE = "system", USER_ROLE = "user" },
            interactions = { chat = { slash_commands = {} } },
        }
        package.loaded["codecompanion.config"] = config
        mcphub.get_hub_instance = function()
            return {
                get_prompts = function()
                    return { { server_name = "demo", name = "hello", arguments = {} } }
                end,
                get_prompt = function()
                    return { messages = { { role = "user", output = { text = "MCP prompt text" } } } }
                end,
            }
        end

        require("mcphub.extensions.codecompanion.slash_commands").register()
        local prompt_text
        local chat = {
            prompt = {
                add = function(_, args)
                    prompt_text = args.content
                end,
            },
            add_buf_message = function()
                error("Final user message should go to chat.prompt:add on v20")
            end,
        }
        config.interactions.chat.slash_commands["mcp:hello"].callback(chat)
        eq(prompt_text, "MCP prompt text")

        -- Syntax highlighting applies to v20 codecompanion_chat_input buffer
        local bufnr = vim.api.nvim_create_buf(false, true)
        vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "@{demo_server} #{mcp:hello}" })
        vim.bo[bufnr].filetype = "codecompanion_chat_input"
        vim.bo[bufnr].syntax = "ON"

        require("mcphub.extensions.codecompanion.tools").update_syntax_highlighting({
            demo_server = { tool_names = { "demo_server__echo" } },
        })
        require("mcphub.extensions.codecompanion.variables").update_variable_syntax({ "mcp:hello" })
        vim.wait(100)

        vim.api.nvim_buf_call(bufnr, function()
            eq(vim.fn.synIDattr(vim.fn.synID(1, 3, 1), "name"), "CodeCompanionChatToolGroup")
            eq(vim.fn.synIDattr(vim.fn.synID(1, 19, 1), "name"), "CodeCompanionChatEditorContext")
        end)
        vim.api.nvim_buf_delete(bufnr, { force = true })
    end)

    mcphub.get_hub_instance = orig_get
    package.loaded["codecompanion.config"] = orig_cfg
    assert(ok, err)
end

T["copilotchat.functions enforces single-underscore naming, 64-char limit, prefix, and safe cleanup"] = function()
    local orig_chat = package.loaded["CopilotChat"]
    local orig_funcs = package.loaded["CopilotChat.functions"]
    local mcphub = require("mcphub")
    local orig_get = mcphub.get_hub_instance

    local ok, err = pcall(function()
        local fake_chat = {
            config = {
                functions = {
                    user_custom_fn = { description = "keep me" },
                    stale_mcphub_fn = { _mcphub = true },
                },
            },
        }
        package.loaded["CopilotChat"] = fake_chat
        package.loaded["CopilotChat.functions"] = {}

        local long_tool = string.rep("very_long_tool_name_", 5)
        mcphub.get_hub_instance = function()
            return {
                get_servers = function()
                    return {
                        {
                            name = "my-server.v1",
                            capabilities = {
                                tools = {
                                    { name = "say-hello", description = "Greet" },
                                    { name = long_tool, description = "Long" },
                                },
                                resources = {},
                            },
                        },
                    }
                end,
            }
        end

        local functions = require("mcphub.extensions.copilotchat.functions")
        functions.register({ convert_tools_to_functions = true, add_mcp_prefix = false })

        -- User function preserved, stale MCPHub function cleaned up
        assert(fake_chat.config.functions.user_custom_fn ~= nil)
        eq(fake_chat.config.functions.stale_mcphub_fn, nil)

        -- Sanitized single-underscore name registered
        assert(fake_chat.config.functions["my_server_v1_say_hello"] ~= nil)
        eq(fake_chat.config.functions["my_server_v1_say_hello"]._mcphub, true)

        -- Every registered MCPHub function name obeys the 64-character limit (#243)
        for name, fn in pairs(fake_chat.config.functions) do
            if fn._mcphub then
                assert(#name <= 64, "function name exceeded 64 chars: " .. name)
            end
        end

        -- Prefix option adds mcp_ prefix while still respecting 64-char cap
        functions.register({ convert_tools_to_functions = true, add_mcp_prefix = true })
        assert(fake_chat.config.functions["mcp_my_server_v1_say_hello"] ~= nil)
        for name, fn in pairs(fake_chat.config.functions) do
            if fn._mcphub then
                assert(#name <= 64, "prefixed function name exceeded 64 chars: " .. name)
            end
        end
    end)

    mcphub.get_hub_instance = orig_get
    package.loaded["CopilotChat"] = orig_chat
    package.loaded["CopilotChat.functions"] = orig_funcs
    assert(ok, err)
end

T["shared.sanitize_tool_schema strips non-portable schema keywords without mutating input"] = function()
    local shared = require("mcphub.extensions.shared")
    local orig = {
        ["$schema"] = "http://json-schema.org/draft-07/schema#",
        type = "object",
        properties = {
            cmd = {
                type = "string",
                description = "Command",
                examples = { "ls -la" },
                deprecated = false,
            },
            mode = {
                type = "string",
                const = "fast",
            },
            items_list = {
                type = "array",
                items = {
                    type = "string",
                    examples = { "a", "b" },
                },
            },
        },
        required = { "cmd" },
    }
    local clean = shared.sanitize_tool_schema(orig)
    -- Original table is untouched (backwards compatible)
    assert(orig.properties.cmd.examples ~= nil)
    assert(orig["$schema"] ~= nil)
    -- Sanitized copy strips unsupported keywords and normalizes const -> enum
    eq(clean["$schema"], nil)
    eq(clean.properties.cmd.examples, nil)
    eq(clean.properties.cmd.deprecated, nil)
    eq(clean.properties.cmd.description, "Command")
    eq(clean.properties.mode.const, nil)
    eq(clean.properties.mode.enum, { "fast" })
    eq(clean.properties.items_list.items.examples, nil)
    eq(clean.required, { "cmd" })
end

T["builtin native server schemas omit examples and non-portable JSON Schema metadata"] = function()
    local native = require("mcphub.native")
    local State = require("mcphub.state")
    native.setup()
    local forbidden = { "examples", "$schema", "$id", "$comment" }
    local function assert_clean(node, path)
        if type(node) ~= "table" then
            return
        end
        for _, key in ipairs(forbidden) do
            assert(node[key] == nil, "Found forbidden schema key '" .. key .. "' at " .. path)
        end
        for k, v in pairs(node) do
            if type(v) == "table" then
                assert_clean(v, path .. "." .. tostring(k))
            end
        end
    end

    local servers = State.server_state.native_servers
    assert(#servers >= 2, "expected built-in native servers (neovim, mcphub)")
    local checked_tools = 0
    for _, server in ipairs(servers) do
        local tools = server.capabilities and server.capabilities.tools or {}
        for _, tool in ipairs(tools) do
            checked_tools = checked_tools + 1
            assert_clean(tool.inputSchema, server.name .. "." .. tool.name)
        end
    end
    assert(checked_tools >= 10, "expected >= 10 built-in native tools checked")
end

return T

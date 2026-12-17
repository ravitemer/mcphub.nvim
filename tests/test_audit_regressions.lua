local T = MiniTest.new_set()
local eq = MiniTest.expect.equality

T["shared.handle_auto_approval_decision respects vim.g.mcphub_auto_approve toggle (ga)"] = function()
    local shared = require("mcphub.extensions.shared")
    local State = require("mcphub.state")
    local orig_cfg = State.config
    local orig_global = vim.g.mcphub_auto_approve
    local orig_prompt = shared.show_mcp_tool_prompt
    local prompt_calls = 0

    local ok, err = pcall(function()
        shared.show_mcp_tool_prompt = function()
            prompt_calls = prompt_calls + 1
            return false, true
        end

        local params = {
            action = "use_mcp_tool",
            server_name = "demo",
            tool_name = "run",
            arguments = {},
            is_auto_approved_in_server = false,
            needs_confirmation_window = true,
        }

        -- Config false, global toggled ON via `ga` -> approved without prompt
        State.config = { auto_approve = false }
        vim.g.mcphub_auto_approve = true
        local res_on = shared.handle_auto_approval_decision(params)
        eq(res_on.approve, true)
        eq(res_on.error, nil)
        eq(prompt_calls, 0)

        -- Config true, global toggled OFF via `ga` -> prompts instead of auto-approving
        State.config = { auto_approve = true }
        vim.g.mcphub_auto_approve = false
        local res_off = shared.handle_auto_approval_decision(params)
        eq(res_off.approve, false)
        eq(prompt_calls, 1)
    end)

    State.config = orig_cfg
    vim.g.mcphub_auto_approve = orig_global
    shared.show_mcp_tool_prompt = orig_prompt
    assert(ok, err)
end

T["shared.handle_auto_approval_decision never lets servers.json bypass custom auto_approve function"] = function()
    local shared = require("mcphub.extensions.shared")
    local State = require("mcphub.state")
    local orig_cfg = State.config
    local orig_global = vim.g.mcphub_auto_approve
    local orig_prompt = shared.show_mcp_tool_prompt
    local prompt_calls = 0

    local ok, err = pcall(function()
        vim.g.mcphub_auto_approve = true
        shared.show_mcp_tool_prompt = function()
            prompt_calls = prompt_calls + 1
            return false, true
        end

        local params = {
            action = "use_mcp_tool",
            server_name = "github",
            tool_name = "read_repo",
            arguments = { repo = "private" },
            is_auto_approved_in_server = true,
            needs_confirmation_window = true,
        }

        -- Function returning error string blocks call even when autoApprove is true in servers.json
        State.config = {
            auto_approve = function(p)
                if p.arguments.repo == "private" then
                    return "Private repo blocked"
                end
                return true
            end,
        }
        local blocked = shared.handle_auto_approval_decision(params)
        eq(blocked.approve, false)
        eq(blocked.error, "Private repo blocked")
        eq(prompt_calls, 0)

        -- Function returning false requires confirmation even when autoApprove is true in servers.json
        State.config = {
            auto_approve = function()
                return false
            end,
        }
        local denied = shared.handle_auto_approval_decision(params)
        eq(denied.approve, false)
        eq(prompt_calls, 1)

        -- Function opting into params.is_auto_approved_in_server approves cleanly
        State.config = {
            auto_approve = function(p)
                return p.is_auto_approved_in_server
            end,
        }
        local allowed = shared.handle_auto_approval_decision(params)
        eq(allowed.approve, true)
        eq(allowed.error, nil)
    end)

    State.config = orig_cfg
    vim.g.mcphub_auto_approve = orig_global
    shared.show_mcp_tool_prompt = orig_prompt
    assert(ok, err)
end

T["shared.parse_params rejects invalid JSON strings and non-empty array tool_input"] = function()
    local shared = require("mcphub.extensions.shared")

    local bad_json = shared.parse_params({
        server_name = "demo",
        tool_name = "echo",
        tool_input = "{invalid json",
    }, "use_mcp_tool")
    assert(#bad_json.errors >= 1)

    local array_json = shared.parse_params({
        server_name = "demo",
        tool_name = "echo",
        tool_input = "[1, 2, 3]",
    }, "use_mcp_tool")
    assert(#array_json.errors >= 1)

    local array_tbl = shared.parse_params({
        server_name = "demo",
        tool_name = "echo",
        tool_input = { "a", "b" },
    }, "use_mcp_tool")
    assert(#array_tbl.errors >= 1)

    local empty_obj = shared.parse_params({
        server_name = "demo",
        tool_name = "echo",
        tool_input = "{}",
    }, "use_mcp_tool")
    eq(#empty_obj.errors, 0)
end

T["validation.validate_native_server rejects invalid capabilities and SSE url validator accepts https"] = function()
    local validation = require("mcphub.utils.validation")

    local bad_tool = validation.validate_native_server({
        name = "custom",
        capabilities = {
            tools = { { description = "missing name and handler" } },
        },
    })
    eq(bad_tool.ok, false)

    local bad_prompt = validation.validate_native_server({
        name = "custom",
        capabilities = {
            prompts = { { name = "p1" } },
        },
    })
    eq(bad_prompt.ok, false)

    local good_sse = validation.validate_server_config("remote", {
        url = "https://example.com/mcp",
    })
    eq(good_sse.ok, true)

    local placeholder_sse = validation.validate_server_config("remote", {
        url = "${MCP_REMOTE_URL}",
    })
    eq(placeholder_sse.ok, true)

    local bad_sse = validation.validate_server_config("remote", {
        url = "not-a-url",
    })
    eq(bad_sse.ok, false)
end

T["prompt utils escape % in custom instructions and preserve resource blobs"] = function()
    local prompt = require("mcphub.utils.prompt")
    local cfg_mgr = require("mcphub.utils.config_manager")
    local orig = cfg_mgr.get_server_config

    local ok, err = pcall(function()
        cfg_mgr.get_server_config = function()
            return {
                custom_instructions = {
                    text = "Keep 100% accuracy and preserve %s placeholders",
                    disabled = false,
                },
            }
        end
        local formatted = prompt.format_custom_instructions("demo", "Header: ")
        assert(formatted:find("100%% accuracy", 1, false) ~= nil)
        assert(formatted:find("%s placeholders", 1, true) ~= nil)
    end)
    cfg_mgr.get_server_config = orig
    assert(ok, err)

    local parsed = prompt.parse_tool_response({
        result = {
            content = {
                {
                    type = "resource",
                    resource = {
                        uri = "file:///demo.bin",
                        blob = "AQID",
                        mimeType = "application/octet-stream",
                    },
                },
            },
        },
    })
    eq(#parsed.blobs, 1)
    eq(parsed.blobs[1].data, "AQID")
    eq(parsed.blobs[1].mimeType, "application/octet-stream")
end

T["utils.pretty_json preserves vim.empty_dict as JSON object"] = function()
    local utils = require("mcphub.utils")
    local rendered = utils.pretty_json(vim.json.encode({
        mcpServers = vim.empty_dict(),
        nativeMCPServers = vim.empty_dict(),
    }))
    local decoded = vim.json.decode(rendered)
    assert(type(decoded.mcpServers) == "table")
    assert(rendered:find('"mcpServers": {}', 1, true) ~= nil or rendered:find('"mcpServers":{}', 1, true) ~= nil)
end

T["native keymap store_original_keymaps and restore_keymaps preserve user buffer mappings"] = function()
    local keymap = require("mcphub.native.neovim.utils.keymap")
    local bufnr = vim.api.nvim_create_buf(false, true)

    local ok, err = pcall(function()
        vim.keymap.set("n", "ga", "<cmd>echo 'original'<cr>", {
            buffer = bufnr,
            desc = "Original ga",
            silent = true,
        })
        local originals = keymap.store_original_keymaps("n", { accept = "ga" }, bufnr)
        assert(originals.ga ~= nil)

        vim.keymap.set("n", "ga", "<cmd>echo 'temporary'<cr>", {
            buffer = bufnr,
            desc = "Temp ga",
        })
        keymap.restore_keymaps("n", { accept = "ga" }, bufnr, originals)

        local restored = vim.fn.maparg("ga", "n", false, true)
        -- Read buffer-local map explicitly via nvim_buf_get_keymap
        local maps = vim.api.nvim_buf_get_keymap(bufnr, "n")
        local found
        for _, m in ipairs(maps) do
            if m.lhs == "ga" then
                found = m
                break
            end
        end
        assert(found ~= nil, "restored mapping not found")
        eq(found.desc, "Original ga")
        eq(found.rhs:lower(), "<cmd>echo 'original'<cr>")
        assert(type(restored) == "table")
    end)

    vim.api.nvim_buf_delete(bufnr, { force = true })
    assert(ok, err)
end

T["codecompanion supports v-prefixed v20 version, open tool_input schema, 64-char cap, and slash deduplication"] = function()
    local core = require("mcphub.extensions.codecompanion.core")
    local tools_mod = require("mcphub.extensions.codecompanion.tools")
    local slash_mod = require("mcphub.extensions.codecompanion.slash_commands")
    local vars_mod = require("mcphub.extensions.codecompanion.variables")
    local mcphub = require("mcphub")

    local orig_cc = package.loaded["codecompanion"]
    local orig_cfg = package.loaded["codecompanion.config"]
    local orig_get = mcphub.get_hub_instance

    local ok, err = pcall(function()
        package.loaded["codecompanion"] = {
            version = function()
                return "v20.6.0"
            end,
            has = function()
                return true
            end,
        }
        local cc_config = {
            constants = { LLM_ROLE = "llm", SYSTEM_ROLE = "system", USER_ROLE = "user" },
            interactions = {
                shared = { editor_context = {} },
                chat = {
                    tools = {},
                    slash_commands = {},
                },
            },
        }
        package.loaded["codecompanion.config"] = cc_config

        -- Verify v20 table output with leading 'v'
        local tool_payload
        local chat = {
            add_tool_output = function(_, _, payload)
                tool_payload = payload
            end,
            add_buf_message = function() end,
        }
        local handlers = core.create_output_handlers("demo", true, { show_result_in_chat = false })
        handlers.success({ name = "demo" }, { { text = "ok" } }, { tools = { chat = chat } })
        eq(type(tool_payload), "table")
        assert(tool_payload.content:find("ok", 1, true) ~= nil)

        -- Static use_mcp_tool schema allows arbitrary tool_input properties
        local static_tools = tools_mod.create_static_tools({})
        local def = static_tools.use_mcp_tool.callback()
        eq(def.schema["function"].parameters.properties.tool_input.additionalProperties, true)

        -- Dynamic tools cap >64-char names deterministically without collisions & create tools.groups when nil
        local long_prefix = string.rep("very_long_segment_", 4)
        mcphub.get_hub_instance = function()
            return {
                get_servers = function()
                    return {
                        {
                            name = "my-server",
                            capabilities = {
                                tools = {
                                    { name = long_prefix .. "alpha", description = "A" },
                                    { name = long_prefix .. "beta", description = "B" },
                                },
                            },
                        },
                    }
                end,
                get_prompts = function()
                    return {
                        { server_name = "srv1", name = "review", description = "First" },
                        { server_name = "srv2", name = "review", description = "Second" },
                    }
                end,
                get_resources = function()
                    return {
                        { server_name = "srv1", name = "img", uri = "demo://img", description = "Img" },
                    }
                end,
                access_resource = function()
                    return {
                        text = "ok",
                        images = {
                            { data = "AA==", mimeType = "image/png" },
                            { data = "BB==", mimeType = "image/png" },
                        },
                    },
                        nil
                end,
            }
        end

        tools_mod.register({ make_tools = true })
        assert(type(cc_config.interactions.chat.tools.groups) == "table")
        assert(cc_config.interactions.chat.tools.groups.my_server ~= nil)
        eq(#cc_config.interactions.chat.tools.groups.my_server.tools, 2)
        for _, name in ipairs(cc_config.interactions.chat.tools.groups.my_server.tools) do
            assert(#name <= 64, "tool name exceeded 64 chars: " .. name)
        end

        -- Slash commands deduplicate colliding prompt names across servers
        slash_mod.register()
        assert(cc_config.interactions.chat.slash_commands["mcp:review"] ~= nil)
        assert(cc_config.interactions.chat.slash_commands["mcp:srv2:review"] ~= nil)

        -- Variables support self.chat (lowercase) and attach unique image IDs
        vars_mod.register({})
        local attached = {}
        local fake_var_ctx = {
            chat = {
                add_image_message = function(_, img)
                    table.insert(attached, img.id)
                end,
            },
        }
        cc_config.interactions.shared.editor_context["mcp:srv1:img"].callback(fake_var_ctx)
        eq(#attached, 2)
        assert(attached[1] ~= attached[2])
    end)

    package.loaded["codecompanion"] = orig_cc
    package.loaded["codecompanion.config"] = orig_cfg
    mcphub.get_hub_instance = orig_get
    assert(ok, err)
end

T["avante mcp_tool returns deterministic order and slash_commands removes old entries without nil holes"] = function()
    local avante_ext = require("mcphub.extensions.avante")
    local avante_slash = require("mcphub.extensions.avante.slash_commands")
    local mcphub = require("mcphub")

    local use_tool, access_res = avante_ext.mcp_tool()
    eq(use_tool.name, "use_mcp_tool")
    eq(access_res.name, "access_mcp_resource")

    local orig_cfg = package.loaded["avante.config"]
    local orig_get = mcphub.get_hub_instance
    local ok, err = pcall(function()
        local fake_avante_cfg = {
            slash_commands = {
                { name = "mcp:old:one", _mcphub = true },
                { name = "user_cmd" },
                { name = "mcp:old:two" },
                { name = "user_cmd_2" },
            },
        }
        package.loaded["avante.config"] = fake_avante_cfg
        mcphub.get_hub_instance = function()
            return {
                get_prompts = function()
                    return { { server_name = "demo", name = "hello", description = "Hi" } }
                end,
            }
        end

        avante_slash.register()
        eq(#fake_avante_cfg.slash_commands, 3)
        eq(fake_avante_cfg.slash_commands[1].name, "user_cmd")
        eq(fake_avante_cfg.slash_commands[2].name, "user_cmd_2")
        eq(fake_avante_cfg.slash_commands[3].name, "mcp:demo:hello")
    end)

    package.loaded["avante.config"] = orig_cfg
    mcphub.get_hub_instance = orig_get
    assert(ok, err)
end

T["Text.render_json handles escaped backslashes, negative numbers, and scientific notation"] = function()
    local Text = require("mcphub.utils.text")
    local lines = Text.render_json('{"path":"C:\\\\Users\\\\","neg":-42,"sci":1.5e-3}')
    local combined = {}
    for _, line in ipairs(lines) do
        table.insert(combined, line:content())
    end
    local out = table.concat(combined, "\n")
    assert(out:find("C:\\\\Users\\\\", 1, true) ~= nil)
    assert(out:find("-42", 1, true) ~= nil)
    assert(out:find("1.5e-3", 1, true) ~= nil)
end

T["copilotchat deduplicates >64-char colliding tool names and raises error on isError"] = function()
    local orig_chat = package.loaded["CopilotChat"]
    local orig_funcs = package.loaded["CopilotChat.functions"]
    local mcphub = require("mcphub")
    local orig_get = mcphub.get_hub_instance
    local async = require("mcphub.utils.async")

    local ok, err = pcall(function()
        local fake_chat = { config = { functions = {} } }
        package.loaded["CopilotChat"] = fake_chat
        package.loaded["CopilotChat.functions"] = {}

        local long_prefix = string.rep("very_long_tool_prefix_", 4)
        mcphub.get_hub_instance = function()
            return {
                get_servers = function()
                    return {
                        {
                            name = "my-server",
                            capabilities = {
                                tools = {
                                    { name = long_prefix .. "one", description = "One" },
                                    { name = long_prefix .. "two", description = "Two" },
                                },
                                resources = {},
                            },
                        },
                    }
                end,
                call_tool = function(_, _, _, _, opts)
                    opts.callback({
                        result = {
                            isError = true,
                            content = { { type = "text", text = "Tool execution failed" } },
                        },
                    }, nil)
                end,
            }
        end

        local functions = require("mcphub.extensions.copilotchat.functions")
        functions.register({ convert_tools_to_functions = true, add_mcp_prefix = false })

        local names = {}
        for k, v in pairs(fake_chat.config.functions) do
            if v._mcphub then
                assert(#k <= 64, "CopilotChat name > 64: " .. k)
                table.insert(names, k)
            end
        end
        eq(#names, 2)

        local done = false
        local caught_err = nil
        async.run(function()
            local resolve_ok, resolve_err = pcall(fake_chat.config.functions[names[1]].resolve, {})
            if not resolve_ok then
                caught_err = tostring(resolve_err)
            end
            done = true
        end)
        vim.wait(500, function()
            return done
        end)
        eq(done, true)
        assert(caught_err ~= nil and caught_err:find("Tool execution failed", 1, true) ~= nil)
    end)

    package.loaded["CopilotChat"] = orig_chat
    package.loaded["CopilotChat.functions"] = orig_funcs
    mcphub.get_hub_instance = orig_get
    assert(ok, err)
end

T["config_manager preserves empty server env and headers as JSON objects on save"] = function()
    local cfg_mgr = require("mcphub.utils.config_manager")
    local State = require("mcphub.state")
    local orig_cfg = State.config
    local orig_hub = State.hub_instance
    local tmp = vim.fn.tempname() .. ".json"

    local ok, err = pcall(function()
        local f = assert(io.open(tmp, "w"))
        f:write('{"mcpServers":{"demo":{"command":"echo","args":[],"env":{},"headers":{}}}}')
        f:close()
        State.config = { config = tmp }
        State.hub_instance = {
            get_config_files = function()
                return { tmp }
            end,
        }
        local saved, save_err = cfg_mgr.update_server_config("demo", { disabled = true })
        eq(save_err, nil)
        eq(saved, true)

        local out = table.concat(vim.fn.readfile(tmp), "\n")
        assert(out:find('"env": {}', 1, true) ~= nil or out:find('"env":{}', 1, true) ~= nil, "env became []: " .. out)
        assert(
            out:find('"headers": {}', 1, true) ~= nil or out:find('"headers":{}', 1, true) ~= nil,
            "headers became []: " .. out
        )
    end)

    State.config = orig_cfg
    State.hub_instance = orig_hub
    pcall(vim.fn.delete, tmp)
    assert(ok, err)
end

T["UI View:draw skips rendering when view is inactive"] = function()
    local View = require("mcphub.ui.views.base")
    local rendered = false
    local fake_ui = {
        current_view = "logs",
        window = 1000,
        buffer = 1000,
    }
    local view = View:new(fake_ui, "main")
    view.render = function()
        rendered = true
        return {}
    end
    view:draw()
    eq(rendered, false)
end

return T

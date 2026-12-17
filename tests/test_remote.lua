local eq = MiniTest.expect.equality
local uv = vim.uv or vim.loop
local validate = require("mcphub.utils.remote").validate
local entry = require("mcphub.utils.client_config").entry
local dir, config, old_state
local T = MiniTest.new_set({
    hooks = {
        pre_case = function()
            old_state = vim.env.XDG_STATE_HOME
            dir = vim.fn.tempname()
            vim.fn.mkdir(dir, "p", 448)
            config = {
                server_url = "https://gateway.example",
                remote_auth_file = dir .. "/editor",
                remote_client_auth_file = dir .. "/client",
            }
            for _, role in ipairs({ "editor", "client" }) do
                local path = dir .. "/" .. role
                vim.fn.writefile({ "Authorization: Bearer private-" .. role }, path)
                assert(uv.fs_chmod(path, 384))
            end
        end,
        post_case = function()
            vim.env.XDG_STATE_HOME = old_state
            vim.fn.delete(dir, "rf")
        end,
    },
})

T["remote mode requires HTTPS and a single private bearer header"] = function()
    eq(validate(config), true)
    local valid = config.server_url
    for _, url in ipairs({ "http://host", "https://a@host", "https://host?token=value", "https://host#fragment" }) do
        config.server_url = url
        eq(validate(config), false)
    end
    config.server_url = valid
    if uv.getuid then
        assert(uv.fs_chmod(config.remote_auth_file, 420))
        eq(validate(config), false)
        assert(uv.fs_chmod(config.remote_auth_file, 384))
    end
    vim.fn.writefile({ "Authorization: Bearer okay", "Extra: header" }, config.remote_auth_file)
    eq(validate(config), false)
end

T["external settings contain only client arguments and never the editor credential"] = function()
    eq(entry(config, 1234), {
        command = "mcp-hub",
        args = { "--stdio", "--server-url", config.server_url, "--auth-file", config.remote_client_auth_file },
    })
    config.remote_client_auth_file = dir .. "/./editor"
    eq(entry(config, 1234), nil)
    config.remote_client_auth_file = nil
    eq(entry(config, 1234), nil)
    eq(entry({ cmdArgs = { "private" } }, 1234).args, { "--stdio", "--port", "1234" })
end

T["remote hub paths cannot trigger local configuration edits"] = function()
    local state = require("mcphub.state")
    local manager = require("mcphub.utils.config_manager")
    local original, notify = state.config, vim.notify
    state.config, vim.notify = config, function() end
    local ok, err = pcall(function()
        local path = dir .. "/servers.json"
        eq(manager.get_config_source({ config_source = path }), nil)
        eq(manager.update_server_config("demo", {}, { config_source = path }), false)
        eq(vim.fn.filereadable(path), 0)
    end)
    state.config, vim.notify = original, notify
    assert(ok, err)
end

T["only local clients with a custom state directory need an explicit environment"] = function()
    vim.env.XDG_STATE_HOME = nil
    eq(entry({}, 37373).env, nil)
    vim.env.XDG_STATE_HOME = vim.fn.expand("~/.local/state")
    eq(entry({}, 37373).env, nil)
    vim.env.XDG_STATE_HOME = dir .. "/custom state"
    eq(entry({}, 37373).env, { XDG_STATE_HOME = vim.env.XDG_STATE_HOME })
    eq(entry(config, 37373).env, nil)
end

T["remote validation rejects symlinks and bundled client config uses node launcher"] = function()
    local link = dir .. "/editor-link"
    local linked = pcall(uv.fs_symlink, config.remote_auth_file, link)
    if linked and uv.fs_lstat(link) and uv.fs_lstat(link).type == "link" then
        config.remote_auth_file = link
        eq(validate(config), false)
    end

    if vim.fn.exepath("node") ~= "" then
        local bundled = entry({ install_mode = "bundled" }, 37373)
        eq(bundled.command, vim.fn.exepath("node"))
        assert(bundled.args[1]:match("bundled%-client%.mjs$") ~= nil)
        eq(bundled.args[2], "--stdio")
        eq(bundled.args[3], "--port")
        eq(bundled.args[4], "37373")
    end
end

T["client_config.http_entry and sse_entry format templates without leaking live tokens"] = function()
    local client_config = require("mcphub.utils.client_config")
    local remote_http = client_config.http_entry(config, 37373)
    eq(remote_http.type, "streamable-http")
    eq(remote_http.url, "https://gateway.example/mcp")
    eq(remote_http.headers.Authorization, "Bearer <gateway-client-token>")
    eq(remote_http.is_remote, true)

    local remote_sse = client_config.sse_entry(config, 37373)
    eq(remote_sse.type, "sse")
    eq(remote_sse.url, "https://gateway.example/mcp")
    eq(remote_sse.headers.Authorization, "Bearer <gateway-client-token>")
    eq(remote_sse.is_remote, true)

    local local_http = client_config.http_entry({}, 37373)
    eq(local_http.url, "https://hub.example/mcp")
    eq(local_http.headers.Authorization, "Bearer <gateway-client-token>")
    eq(local_http.is_remote, false)
end

T["client_config.show switches between Stdio Bridge and Direct HTTP tabs and yanks active JSON"] = function()
    local state = require("mcphub.state")
    local client_config = require("mcphub.utils.client_config")
    local orig_cfg, orig_hub = state.config, state.hub_instance
    local ok, err = pcall(function()
        state.config = { port = 37373 }
        state.hub_instance = {
            port = 37373,
            is_ready = function()
                return true
            end,
        }
        client_config.show()
        local win = vim.api.nvim_get_current_win()
        local buf = vim.api.nvim_win_get_buf(win)
        local tab1_text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
        assert(tab1_text:find("--stdio", 1, true) ~= nil)
        assert(tab1_text:find("Direct HTTP", 1, true) ~= nil)

        -- Switch to Tab 2 (Direct HTTP) via '2' keymap and yank with 'n'
        vim.api.nvim_feedkeys("2n", "x", false)
        vim.wait(100, function()
            return not vim.api.nvim_win_is_valid(win)
        end, 10)
        local yanked = vim.fn.getreg('"')
        local parsed = vim.json.decode(yanked)
        eq(parsed.mcpServers.Hub.type, "streamable-http")
        eq(parsed.mcpServers.Hub.url, "https://hub.example/mcp")
        eq(parsed.mcpServers.Hub.headers.Authorization, "Bearer <gateway-client-token>")
    end)
    state.config, state.hub_instance = orig_cfg, orig_hub
    require("mcphub.bridge").stop()
    assert(ok, err)
end

return T

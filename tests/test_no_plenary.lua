local T = MiniTest.new_set()
local eq = MiniTest.expect.equality

T["mcphub.utils.async runs thunk-yielding coroutines and supports wrap without plenary"] = function()
    local async = require("mcphub.utils.async")
    local log_order = {}
    local wrapped = async.wrap(function(a, b, cb)
        vim.defer_fn(function()
            cb(a + b, a * b)
        end, 10)
    end, 3)

    local done = false
    local sum, prod
    async.run(function()
        table.insert(log_order, "start")
        sum, prod = wrapped(3, 4)
        table.insert(log_order, "after_wrap")
        local v = async.await(function(resolve)
            resolve("sync_ok")
        end)
        table.insert(log_order, v)
        done = true
    end)

    assert(vim.wait(1000, function()
        return done
    end))
    eq(sum, 7)
    eq(prod, 12)
    eq(log_order, { "start", "after_wrap", "sync_ok" })
end

T["mcphub.utils.job buffers split chunks into complete lines and skips recording when disabled"] = function()
    local Job = require("mcphub.utils.job")
    local lines = {}
    local exit_code
    local done = false

    local cmd = vim.fn.has("win32") == 1
            and {
                command = "cmd",
                args = { "/c", "echo line1& echo line2" },
            }
        or {
            command = "sh",
            args = { "-c", 'printf "hel"; sleep 0.02; printf "lo\\nworld"' },
        }

    local job = Job:new({
        command = cmd.command,
        args = cmd.args,
        enable_recording = false,
        on_stdout = function(_, line)
            if line ~= nil then
                table.insert(lines, vim.trim(line))
            end
        end,
        on_exit = function(_, code)
            exit_code = code
            done = true
        end,
    })
    job:start()

    assert(vim.wait(2000, function()
        return done
    end))
    eq(exit_code, 0)
    eq(#job:result(), 0)
    if vim.fn.has("win32") == 1 then
        eq(lines, { "line1", "line2" })
    else
        eq(lines, { "hello", "world" })
    end
end

T["mcphub.utils.http sends body via stdin and parses status marker"] = function()
    local http = require("mcphub.utils.http")
    local orig_system = vim.system
    local captured_cmd, captured_opts

    local ok, err = pcall(function()
        vim.system = function(cmd, opts, cb)
            captured_cmd = cmd
            captured_opts = opts
            local result = {
                code = 0,
                stdout = '{"ok":true}\n__MCPHUB_HTTP_STATUS__:201',
                stderr = "",
            }
            if cb then
                cb(result)
                return { kill = function() end }
            end
            return {
                wait = function()
                    return result
                end,
            }
        end

        local res = http.request({
            url = "http://127.0.0.1:37373/api/test",
            method = "POST",
            headers = { ["Content-Type"] = "application/json" },
            raw = { "--header", "@/tmp/secret.header" },
            body = '{"secret":"value"}',
        })
        eq(res.status, 201)
        eq(res.exit, 0)
        eq(res.body, '{"ok":true}')
        eq(captured_opts.stdin, '{"secret":"value"}')
        eq(vim.tbl_contains(captured_cmd, "@-"), true)
        -- Secret payload must never appear on argv
        for _, arg in ipairs(captured_cmd) do
            assert(not tostring(arg):find('secret":"value', 1, true), "request body leaked into argv")
        end
    end)
    vim.system = orig_system
    assert(ok, err)
end

T["native file operations and list_directory work without plenary.nvim"] = function()
    local ops = require("mcphub.native.neovim.files.operations")
    local search = require("mcphub.native.neovim.files.search")

    local function find_tool(list, name)
        for _, t in ipairs(list) do
            if t.name == name then
                return t
            end
        end
        error("tool not found: " .. name)
    end

    local function call_tool(tool, params)
        local out, err_msg
        local res = {}
        function res:text(t)
            out = t
            return self
        end
        function res:send()
            return out
        end
        function res:error(msg)
            err_msg = msg
            return nil
        end
        tool.handler({ params = params }, res)
        return out, err_msg
    end

    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
    local f1 = vim.fs.joinpath(dir, "alpha.txt")
    local f2 = vim.fs.joinpath(dir, "beta.txt")
    vim.fn.writefile({ "one", "two", "three" }, f1)

    local ok, err = pcall(function()
        local content, read_err = call_tool(find_tool(ops, "read_file"), {
            path = f1,
            start_line = 2,
            end_line = 3,
        })
        eq(read_err, nil)
        assert(content:find("2 │ two", 1, true) ~= nil)
        assert(content:find("3 │ three", 1, true) ~= nil)

        local _, move_err = call_tool(find_tool(ops, "move_item"), {
            path = f1,
            new_path = f2,
        })
        eq(move_err, nil)
        eq(vim.fn.filereadable(f1), 0)
        eq(vim.fn.filereadable(f2), 1)

        local listing, list_err = call_tool(find_tool(search, "list_directory"), { path = dir })
        eq(list_err, nil)
        assert(listing:find("beta.txt", 1, true) ~= nil)

        local _, del_err = call_tool(find_tool(ops, "delete_items"), { paths = { f2 } })
        eq(del_err, nil)
        eq(vim.fn.filereadable(f2), 0)
    end)

    vim.fn.delete(dir, "rf")
    assert(ok, err)
end

T["auto_start = false defers hub startup until ensure_started is called"] = function()
    local mcphub = require("mcphub")
    local State = require("mcphub.state")
    local orig_hub = State.hub_instance
    local orig_setup_state = State.setup_state

    local started = 0
    local fake_hub = {
        is_starting = false,
        ready = false,
        is_ready = function(self)
            return self.ready
        end,
        start = function(self)
            started = started + 1
            self.is_starting = true
        end,
    }

    local ok, err = pcall(function()
        local cfg = dofile("lua/mcphub/config.lua").setup({ auto_start = false })
        eq(cfg.auto_start, false)
        State.setup_state = "completed"
        State.hub_instance = fake_hub

        eq(started, 0)
        mcphub.ensure_started()
        eq(started, 1)
        -- Second call while already starting is a no-op
        mcphub.ensure_started()
        eq(started, 1)
    end)

    State.hub_instance = orig_hub
    State.setup_state = orig_setup_state
    assert(ok, err)
end

return T

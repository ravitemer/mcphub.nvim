local T = MiniTest.new_set()
local eq = MiniTest.expect.equality

T["SSE streams events without recording the session or curl progress"] = function()
    local Job = require("mcphub.utils.job")
    local original = Job.new
    local opts
    Job.new = function(_, args)
        opts = args
        return { start = function() end }
    end
    local ok, err = pcall(require("mcphub.hub").connect_sse, { port = 37373 })
    Job.new = original
    assert(ok, err)
    eq(opts.command, "curl")
    eq(opts.enable_recording, false)
    eq(type(opts.on_stdout), "function")
    eq(type(opts.on_stderr), "function")
    for _, flag in ipairs({ "--silent", "--show-error", "--no-buffer" }) do
        eq(vim.tbl_contains(opts.args, flag), true)
    end
end

return T

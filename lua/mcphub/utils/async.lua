local M = {}

---Run an async function inside a coroutine using the standard thunk-yielding protocol.
---Zero external dependencies and interoperable with callers running inside plenary.async.
---@param fn fun()
---@param on_complete? fun(...)
function M.run(fn, on_complete)
    local co = coroutine.create(fn)
    local function step(...)
        local ok, yielded = coroutine.resume(co, ...)
        if not ok then
            vim.schedule(function()
                error(debug.traceback(co, tostring(yielded)), 0)
            end)
            return
        end
        if coroutine.status(co) == "dead" then
            if type(on_complete) == "function" then
                on_complete(yielded)
            end
            return
        end
        if type(yielded) == "function" then
            yielded(step)
        end
    end
    step()
end

---Suspend the current coroutine until `fn(resolve)` invokes `resolve(...)`.
---@param fn fun(resolve: fun(...))
---@return any ...
function M.await(fn)
    assert(coroutine.running(), "mcphub.utils.async.await must be called inside a coroutine")
    return coroutine.yield(function(step)
        local settled = false
        fn(function(...)
            if settled then
                return
            end
            settled = true
            step(...)
        end)
    end)
end

---Wrap a callback-taking function (`fn(arg1, ..., argN-1, callback)`) into an awaitable function.
---@param fn fun(...)
---@param argc integer Total parameter count including the trailing callback
---@return fun(...): ...
function M.wrap(fn, argc)
    return function(...)
        local args = { ... }
        return M.await(function(resolve)
            args[argc] = resolve
            fn(unpack(args, 1, argc))
        end)
    end
end

return M

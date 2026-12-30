local MiniTest = require("mini.test")
local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

T["tool_filter matches exact names, wildcards, allowlists, and denylist precedence"] = function()
    local tool_filter = require("mcphub.utils.tool_filter")

    eq(tool_filter.matches_pattern("issue_list", "issue_list"), true)
    eq(tool_filter.matches_pattern("issue_list", "issue_*"), true)
    eq(tool_filter.matches_pattern("pr_list", "issue_*"), false)
    eq(tool_filter.matches_pattern("v1_get", "v?_get"), true)
    eq(tool_filter.matches_pattern("v10_get", "v?_get"), false)
    eq(tool_filter.matches_pattern("tool.a+b(1)", "tool.a+b(1)"), true)
    eq(tool_filter.matches_pattern("toolXa+b(1)", "tool.a+b(1)"), false)

    local cfg = {
        enabled_tools = { "issue_*", "pr_list" },
        disabled_tools = { "issue_delete", "issue_close*" },
    }
    eq(tool_filter.is_tool_allowed("issue_list", cfg), true)
    eq(tool_filter.is_tool_allowed("pr_list", cfg), true)
    eq(tool_filter.is_tool_allowed("repo_delete", cfg), false)
    eq(tool_filter.is_tool_allowed("issue_delete", cfg), false)
    eq(tool_filter.is_tool_allowed("issue_close_all", cfg), false)

    -- Empty allowlist disables all tools
    eq(tool_filter.is_tool_allowed("any_tool", { enabled_tools = {} }), false)
    -- No filter config allows all tools
    eq(tool_filter.is_tool_allowed("any_tool", {}), true)
end

T["parse_tool_response handles MCP 2025-06-18+ resource_link and structuredContent"] = function()
    local prompt = require("mcphub.utils.prompt")

    local linked = prompt.parse_tool_response({
        result = {
            content = {
                {
                    type = "resource_link",
                    uri = "file:///repo/README.md",
                    name = "README.md",
                    title = "Project README",
                    description = "Top-level overview",
                    mimeType = "text/markdown",
                },
            },
        },
    })
    eq(#linked.resource_links, 1)
    eq(linked.resource_links[1].uri, "file:///repo/README.md")
    eq(linked.resource_links[1].title, "Project README")
    assert(linked.text:find("Project README", 1, true) ~= nil)
    assert(linked.text:find("file:///repo/README.md", 1, true) ~= nil)
    assert(linked.text:find("text/markdown", 1, true) ~= nil)
    assert(linked.text:find("Top-level overview", 1, true) ~= nil)

    -- structuredContent with empty content falls back to serialized JSON text
    local structured_only = prompt.parse_tool_response({
        result = {
            content = {},
            structuredContent = { status = "ok", count = 3 },
        },
    })
    eq(structured_only.structured_content.status, "ok")
    eq(structured_only.structured_content.count, 3)
    local decoded = vim.json.decode(structured_only.text)
    eq(decoded.status, "ok")
    eq(decoded.count, 3)

    -- structuredContent alongside text keeps human text and still exposes structured_content
    local both = prompt.parse_tool_response({
        result = {
            content = { { type = "text", text = "Found 3 items" } },
            structuredContent = { count = 3 },
        },
    })
    eq(both.text, "Found 3 items")
    eq(both.structured_content.count, 3)
end

T["validate_server_config validates oauth, enabled_tools, and disabled_tools"] = function()
    local validation = require("mcphub.utils.validation")

    local valid_remote = validation.validate_server_config("slack", {
        url = "https://mcp.slack.com/mcp",
        oauth = {
            clientId = "${SLACK_CLIENT_ID}",
            clientSecret = "${SLACK_CLIENT_SECRET}",
            scopes = { "channels:read", "chat:write" },
            redirectUri = "http://127.0.0.1:3118/callback",
            clientMetadataUrl = "https://app.example.com/oauth/client.json",
        },
        enabled_tools = { "channels_*" },
        disabled_tools = { "channels_archive" },
    })
    eq(valid_remote.ok, true)

    local bad_redirect = validation.validate_server_config("bad", {
        url = "https://mcp.example.com/mcp",
        oauth = { redirectUri = "javascript:alert(1)" },
    })
    eq(bad_redirect.ok, false)

    local bad_meta = validation.validate_server_config("bad", {
        url = "https://mcp.example.com/mcp",
        oauth = { clientMetadataUrl = "http://example.com/client.json" },
    })
    eq(bad_meta.ok, false)

    local bad_filter = validation.validate_server_config("bad", {
        command = "node",
        enabled_tools = "not-an-array",
    })
    eq(bad_filter.ok, false)
end

T["renderer displays MCP title metadata and marks allowlist-excluded tools disabled"] = function()
    local renderer = require("mcphub.utils.renderer")
    local lines = renderer.render_cap_section({
        { name = "issue_list", title = "List Issues" },
        { name = "repo_delete", title = "Delete Repo" },
    }, "Tools", "github", "tool", 1, { enabled_tools = { "issue_*" } })

    local rendered = {}
    for _, line in ipairs(lines) do
        table.insert(rendered, line:content())
    end
    local joined = table.concat(rendered, "\n")
    assert(joined:find("issue_list (List Issues)", 1, true) ~= nil)
    assert(joined:find("repo_delete (Delete Repo)", 1, true) ~= nil)
    -- Enabled tool sorts before disabled tool
    local pos_enabled = joined:find("issue_list", 1, true)
    local pos_disabled = joined:find("repo_delete", 1, true)
    assert(pos_enabled < pos_disabled)
end

T["tool form validates the latest edit instead of reusing an earlier value"] = function()
    local Tool = require("mcphub.ui.capabilities.tool")
    local def = {
        name = "estimate",
        inputSchema = {
            type = "object",
            properties = { report = { type = "string" }, runs = { type = "integer" } },
            required = { "report" },
        },
    }
    local form = Tool:new("test", { def = def }, { draw = function() end })
    form:render_param_form(0)

    form:handle_param_update("report", "monthly")
    form:handle_param_update("runs", "500")
    form:handle_param_update("report", "")
    form:handle_param_update("runs", "twenty")

    local ok, _, errors = form:validate_all_params()
    eq(ok, false)
    eq(errors.report, "Required parameter")
    eq(errors.runs, "Invalid integer value: twenty")
    eq(form.state.params.values, { runs = "twenty" })

    form:handle_param_update("report", "weekly")
    form:handle_param_update("runs", "")
    eq(form:validate_all_params(), true)
    eq(form.state.params.values, { report = "weekly" })
end

T["tool form requires a JSON array even for a single job"] = function()
    local Tool = require("mcphub.ui.capabilities.tool")
    local def = {
        name = "estimate",
        inputSchema = {
            type = "object",
            properties = { jobs = { type = "array", items = { type = "object" } } },
            required = { "jobs" },
        },
    }
    local form = Tool:new("test", { def = def }, { draw = function() end })
    form:render_param_form(0)

    for _, value in ipairs({ '{"runMs":500}', "{}" }) do
        form:handle_param_update("jobs", value)
        local ok, _, errors = form:validate_all_params()
        eq(ok, false)
        eq(errors.jobs, "Invalid array value: " .. value)
    end

    form:handle_param_update("jobs", "[]")
    eq(form:validate_all_params(), true)
    form:handle_param_update("jobs", '[{"runMs":500}]')
    eq(form:validate_all_params(), true)
    eq(form:convert_param("jobs", form.state.params.values.jobs), { { runMs = 500 } })
end

return T

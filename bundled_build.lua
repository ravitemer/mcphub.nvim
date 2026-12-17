-- A plugin manager can run the build before adding the plugin to runtimepath.
-- Load both files from this checkout, even when an earlier release is cached.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local version = dofile(root .. "/lua/mcphub/utils/version.lua")
local bundle = dofile(root .. "/lua/mcphub/utils/bundle.lua")
print(bundle.build(root, version))

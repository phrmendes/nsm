local root = assert(vim.uv.cwd())

vim.opt.runtimepath:prepend(root)

package.path = vim.fs.joinpath(root, "lua", "?.lua")
  .. ";"
  .. vim.fs.joinpath(root, "lua", "?", "init.lua")
  .. ";"
  .. package.path

local mini = vim.env.MINI_NVIM ---@type string|nil

assert(mini and mini ~= "", "MINI_NVIM is not set. Run this config through `devenv test`.")

vim.opt.runtimepath:append(mini)

require("mini.test").setup()
require("mini.doc").setup()

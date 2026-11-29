vim.opt.runtimepath:append(vim.uv.cwd())

local mini = assert(vim.env.MINI_NVIM, "MINI_NVIM is not set. Run this config through `devenv test`.")

vim.opt.runtimepath:append(mini)

require("mini.test").setup()
require("mini.doc").setup()

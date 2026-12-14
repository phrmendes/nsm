local mappings = {
  { name = "switch", desc = "Switch session" },
  { name = "last", desc = "Switch to the previous session" },
  { name = "kill", desc = "Stop session" },
  { name = "new", desc = "Start session for a directory" },
}

--- Register a session mapping.
---@param mapping {name: "switch"|"last"|"kill"|"new", desc: string}
local function register_mapping(mapping)
  vim.keymap.set("n", "<Plug>(nsm-" .. mapping.name .. ")", function()
    require("nsm")[mapping.name]()
  end, {
    desc = mapping.desc,
  })
end

vim.iter(mappings):each(register_mapping)

vim.api.nvim_create_user_command("Nsm", function(opts)
  require("nsm").command(opts.args)
end, {
  desc = "Switch the current session",
  nargs = "?",
  complete = function(arglead)
    return require("nsm").complete(arglead)
  end,
})

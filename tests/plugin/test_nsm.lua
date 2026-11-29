local test = require("mini.test")
local eq = test.expect.equality

local child = test.new_child_neovim()

local prelude = [=[
  H = { notifications = {} }

  vim.notify = function(text, level) table.insert(H.notifications, { text = text, level = level }) end
  H.texts = function()
    return vim.tbl_map(function(entry) return entry.text end, H.notifications)
  end

  -- Wait for scheduled callbacks so that missing actions are observable.
  H.flush = function()
    local done = false
    vim.schedule(function() done = true end)
    vim.wait(1000, function() return done end, 10)
    return H
  end
]=]

--- Configure the child to run the real CLI in an isolated directory.
---@param root string Temporary test directory.
---@param nu string Nushell executable.
---@param bash string Bash executable.
---@param cli string CLI script.
local function setup_real_cli(root, nu, bash, cli)
  child.lua(
    [[
      local root, nu, bash, cli = ...
      assert(nu ~= "" and bash ~= "", "Nushell and bash are required")
      local bin = vim.fs.joinpath(root, "bin")
      vim.fn.mkdir(bin, "p")
      local wrapper = vim.fs.joinpath(bin, "nsm")
      vim.fn.writefile({ "#!" .. bash, "exec " .. vim.fn.shellescape(nu) .. " --no-config-file " .. vim.fn.shellescape(cli) .. ' "$@"' }, wrapper)
      assert(vim.uv.fs_chmod(wrapper, 493))
      vim.env.HOME = root
      vim.env.XDG_STATE_HOME = root
      vim.env.XDG_CONFIG_HOME = root
      vim.env.XDG_DATA_HOME = root
      vim.env.NSM_SESSION = nil
      vim.env.NSM_SCOPE = nil
      vim.env.PATH = bin .. ":" .. vim.env.PATH
    ]],
    { root, nu, bash, cli }
  )
end

--- Run a test with the real CLI, then clean up.
---@generic T
---@param body fun(root: string): T Test to run.
---@return T result Test result.
local function with_real_cli(body)
  local root = vim.fn.tempname()
  local nu = vim.fn.exepath("nu")
  local bash = vim.fn.exepath("bash")
  local cli = vim.fs.joinpath(vim.uv.cwd(), "cli", "main.nu")

  local ok, result = pcall(function()
    setup_real_cli(root, nu, bash, cli)
    return body(root)
  end)

  local cleanup_error

  if nu ~= "" and vim.uv.fs_stat(root) then
    local cleanup = "use tests/cli/fixtures.nu [stop-test-processes]; stop-test-processes " .. vim.json.encode(root)
    local ran, finished = pcall(
      function()
        return vim
          .system({ nu, "--no-config-file", "--commands", cleanup }, {
            env = { HOME = root, XDG_STATE_HOME = root, XDG_CONFIG_HOME = root },
            text = true,
          })
          :wait(30000)
      end
    )
    if not ran then
      cleanup_error = tostring(finished)
    elseif finished.code ~= 0 then
      cleanup_error = finished.stderr
    end
  end

  if not cleanup_error then vim.fn.delete(root, "rf") end
  if not ok and cleanup_error then error(tostring(result) .. "\nCleanup failed: " .. cleanup_error) end
  assert(ok, result)
  assert(not cleanup_error, cleanup_error)
  return result
end

local T = test.new_set({
  hooks = {
    pre_case = function()
      child.restart({ "-u", "scripts/init.lua" }, { connection_timeout = 2000 })
      child.lua(prelude)
    end,
    post_once = child.stop,
  },
})

T["switch"] = test.new_set()

T["connect"] = test.new_set()

T["connect"]["returns and reports a connection error once"] = function()
  local result = child.lua([[
    local err = require("nsm").connect(vim.fn.tempname())
    return { err = err or vim.NIL, notifications = H.texts() }
  ]])

  eq(type(result.err), "string")
  assert(#result.err > 0)
  eq(result.notifications, { result.err })
end

T["current"] = test.new_set()

T["current"]["returns the session name, or nil outside a session"] = function()
  local result = child.lua([[
    local nsm = require("nsm")
    local cases = {}

    vim.env.NSM_SESSION = "work"
    cases.set = nsm.current()
    vim.env.NSM_SESSION = ""
    cases.empty = nsm.current() == nil
    vim.env.NSM_SESSION = nil
    cases.unset = nsm.current() == nil

    return cases
  ]])

  eq(result, { set = "work", empty = true, unset = true })
end

T["commands"] = test.new_set()

T["commands"]["unknown command reports an error without starting a session"] = function()
  local result = child.lua([[
    vim.cmd("runtime plugin/nsm.lua")
    vim.cmd({ cmd = "Nsm", args = { "unknown" } })
    return H.notifications
  ]])

  eq(result, { { text = "Unknown subcommand: unknown", level = vim.log.levels.ERROR } })
end

T["integration"] = test.new_set()

T["integration"]["reports an empty real picker"] = function()
  local result = with_real_cli(
    function()
      return child.lua([[
        require("nsm").switch()
        assert(vim.wait(10000, function() return #H.notifications > 0 end, 20), "the empty picker message did not appear")
        return H.texts()
      ]])
    end
  )
  eq(result, { "There is nothing to pick. Start a session with `nsm new <name>`." })
end

T["integration"]["reports a blocked project environment"] = function()
  local notifications = with_real_cli(
    function(root)
      return child.lua(
        [[
          local root = ...
          local project = vim.fs.joinpath(root, "project")
          local loader = vim.fs.joinpath(root, "bin", "direnv")
          vim.fn.mkdir(project, "p")
          vim.fn.writefile({}, vim.fs.joinpath(project, ".envrc"))
          vim.fn.writefile({ "#!/bin/sh", 'printf "\\033[31mdirenv: environment blocked\\033[0m\\n" >&2', "exit 1" }, loader)
          assert(vim.uv.fs_chmod(loader, 493))
          vim.ui.input = function(_, on_confirm) on_confirm(project) end
          require("nsm").new()
          --- Return the error notifications.
          ---@return string[] notifications Error messages.
          local function errors()
            return vim.iter(H.notifications):filter(function(item) return item.level == vim.log.levels.ERROR end):map(function(item) return item.text end):totable()
          end
          assert(vim.wait(10000, function() return #errors() > 0 end, 20), "the start error did not arrive")
          return errors()
        ]],
        { root }
      )
    end
  )

  eq(#notifications, 1)
  assert(notifications[1]:find("environment blocked", 1, true))
  assert(not notifications[1]:find("\27", 1, true))
end

T["integration"]["refuses and force-stops a real dirty session"] = function()
  local result = with_real_cli(
    function(root)
      return child.lua(
        [[
          local root = ...
          local project = vim.fs.joinpath(root, "project")
          vim.fn.mkdir(project, "p")

          local started = vim.system({ "nsm", "start", project }, { text = true }):wait(10000)
          assert(started.code == 0, started.stderr)
          local socket = vim.trim(started.stdout)
          local changed = vim.system({ vim.v.progpath, "--headless", "--server", socket, "--remote-expr", 'setline(1, "unsaved")' }, { text = true }):wait(5000)
          assert(changed.code == 0, changed.stderr)

          local prompts = {}
          vim.ui.select = function(items, opts, on_choice)
            if opts.prompt == "nsm> " then
              local row = vim.iter(items):find(function(item) return item.name == "project" end)
              assert(row, "the real CLI did not return the session")
              on_choice(row)
            else
              table.insert(prompts, opts.prompt)
              on_choice(#prompts == 1 and "Cancel" or "Force stop")
            end
          end

          local nsm = require("nsm")
          nsm.kill()
          assert(vim.wait(10000, function() return #prompts == 1 end, 20), "the refusal prompt did not appear")
          local alive = vim.system({ vim.v.progpath, "--headless", "--server", socket, "--remote-expr", "getline(1)" }, { text = true }):wait(5000)
          assert(alive.code == 0, alive.stderr)
          assert(vim.trim(alive.stdout) == "unsaved", "the dirty buffer was not preserved")

          nsm.kill()
          assert(vim.wait(10000, function() return #prompts == 2 and not vim.uv.fs_stat(socket) and #H.notifications > 0 end, 20), "the forced stop did not finish")
          return { prompts = prompts, notifications = H.texts() }
        ]],
        { root }
      )
    end
  )

  eq(#result.prompts, 2)
  assert(result.prompts[1]:find("unsaved changes", 1, true))
  eq(result.notifications, { "Stopped project." })
end

T["health"] = test.new_set()

T["health"]["shows missing tools and UI guidance in checkhealth"] = function()
  local report = child.lua([[
    vim.env.PATH = ""
    vim.cmd("checkhealth nsm")
    return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  ]])

  assert(report:find("nsm is not available", 1, true))
  assert(report:find("bash is not available", 1, true))
  assert(report:find("git is not available", 1, true))
  assert(report:find("zoxide is not available", 1, true))
  assert(report:find("UI must support the connect event", 1, true))
end

T["setup"] = test.new_set()

T["setup"]["returns mapping errors without throwing"] = function()
  local result = child.lua([[
    local ok, err = pcall(require("nsm").setup, { keymap = "" })
    return { ok = ok, err = err or vim.NIL }
  ]])

  eq(result.ok, true)
  eq(type(result.err), "string")
  assert(#result.err > 0)
end

T["setup"]["a new key replaces the previous key"] = function()
  child.lua([[
    require("nsm").setup({ keymap = "<leader>w" })
    require("nsm").setup({ keymap = "<leader>s" })
  ]])

  eq(child.lua_get("vim.fn.maparg('<leader>w', 'n')"), "")
  eq(child.lua_get("vim.fn.maparg('<leader>s', 'n', false, true).rhs"), "<Plug>(nsm-switch)")
end

T["setup"]["preserves a replacement mapping"] = function()
  local result = child.lua([[
    local nsm = require("nsm")
    nsm.setup({ keymap = "<leader>w" })
    vim.keymap.set("n", "<leader>w", '<cmd>echo "user"<cr>')
    nsm.setup({ keymap = false })
    return vim.fn.maparg("<leader>w", "n")
  ]])

  eq(result, '<Cmd>echo "user"<CR>')
end

T["setup"]["handles a mapping removed by the user"] = function()
  local result = child.lua([[
    local nsm = require("nsm")
    nsm.setup({ keymap = "<leader>w" })
    vim.keymap.del("n", "<leader>w")
    local ok = pcall(nsm.setup, { keymap = "<leader>s" })
    return { ok = ok, rhs = vim.fn.maparg("<leader>s", "n") }
  ]])

  eq(result, { ok = true, rhs = "<Plug>(nsm-switch)" })
end

T["setup"]["removes its original mapping after the leader changes"] = function()
  local result = child.lua([[
    local nsm = require("nsm")
    vim.g.mapleader = " "
    nsm.setup({ keymap = "<leader>w" })
    vim.g.mapleader = ","
    vim.keymap.set("n", ",w", '<cmd>echo "user"<cr>')
    local ok = pcall(nsm.setup, { keymap = false })
    return { ok = ok, old = vim.fn.maparg(" w", "n"), new = vim.fn.maparg(",w", "n") }
  ]])

  eq(result, { ok = true, old = "", new = '<Cmd>echo "user"<CR>' })
end

T["setup"]["removes its global mapping under a buffer-local mapping"] = function()
  local result = child.lua([[
    local nsm = require("nsm")
    nsm.setup({ keymap = "<leader>w" })
    vim.keymap.set("n", "<leader>w", '<cmd>echo "local"<cr>', { buffer = true })
    nsm.setup({ keymap = false })
    local local_rhs = vim.fn.maparg("<leader>w", "n")
    vim.keymap.del("n", "<leader>w", { buffer = true })
    return { local_rhs = local_rhs, global_rhs = vim.fn.maparg("<leader>w", "n") }
  ]])

  eq(result, { local_rhs = '<Cmd>echo "local"<CR>', global_rhs = "" })
end

T["spawn failures"] = test.new_set()
for _, case in ipairs({
  { name = "invalid JSON", output = "{" },
  { name = "object instead of array", output = "{}" },
  { name = "null row", output = "[null]" },
  { name = "number row", output = "[1]" },
  { name = "missing label", output = '[{"path":"/tmp"}]' },
  { name = "missing target", output = '[{"label":"missing"}]' },
  { name = "invalid name", output = '[{"label":"bad","name":42,"path":"/tmp"}]' },
}) do
  T["switch"]["rejects " .. case.name] = function()
    local result = child.lua(
      [[
        local output = ...
        local selected = false
        vim.system = function(_, _, on_exit)
          on_exit({ code = 0, stdout = output, stderr = "" })
          return {}
        end
        vim.ui.select = function() selected = true end
        require("nsm").switch()
        H.flush()
        return { notifications = H.texts(), selected = selected }
      ]],
      { case.output }
    )

    eq(result, { notifications = { "nsm returned invalid picker data" }, selected = false })
  end
end

T["spawn failures"]["report a missing nsm command once"] = function()
  local result = child.lua([[
    vim.env.PATH = ""
    vim.ui.input = function(_, on_confirm) on_confirm("/tmp") end
    require("nsm").new()
    assert(vim.wait(5000, function() return #H.notifications > 0 end, 10), "the spawn error did not arrive")
    return H.texts()
  ]])

  eq(#result, 1)
  assert(result[1]:find("nsm", 1, true))
end

T["current"]["renders the statusline with and without a session"] = function()
  local result = child.lua([[
    local format = [=[%{v:lua.require'nsm'.current() is v:null ? '' : v:lua.require'nsm'.current()}]=]
    vim.env.NSM_SESSION = "work"
    local present = vim.api.nvim_eval_statusline(format, {}).str
    vim.env.NSM_SESSION = nil
    local absent = vim.api.nvim_eval_statusline(format, {}).str
    return { present = present, absent = absent }
  ]])

  eq(result, { present = "work", absent = "" })
end

return T

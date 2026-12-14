local test = require("mini.test")
local eq = test.expect.equality

local child = test.new_child_neovim()

local prelude = [=[
  H = { notifications = {} }

  vim.notify = function(text, level) table.insert(H.notifications, { text = text, level = level }) end
  H.texts = function()
    return vim.tbl_map(function(entry) return entry.text end, H.notifications)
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
---@generic T: table
---@param body fun(root: string): T Test to run.
---@return T result Test result.
local function with_real_cli(body)
  local root = vim.fn.tempname()
  local nu = vim.fn.exepath("nu")
  local bash = vim.fn.exepath("bash")
  local cli = vim.fs.joinpath(vim.uv.cwd(), "cli", "main.nu")

  local function cleanup()
    local failure = nil ---@type string|nil
    if nu ~= "" and vim.uv.fs_stat(root) then
      local command = "use tests/cli/fixtures.nu [stop-test-processes]; stop-test-processes " .. vim.json.encode(root)
      local ran, finished = pcall(function()
        return vim
          .system({ nu, "--no-config-file", "--commands", command }, {
            env = { HOME = root, XDG_STATE_HOME = root, XDG_CONFIG_HOME = root },
            text = true,
          })
          :wait(30000)
      end)
      if not ran then
        failure = tostring(finished)
      elseif finished.code ~= 0 then
        failure = finished.stderr
      end
    end
    if not failure then
      vim.fn.delete(root, "rf")
    end
    return failure
  end

  local setup_ok, setup_err = pcall(setup_real_cli, root, nu, bash, cli)
  if not setup_ok then
    local cleanup_error = cleanup()
    if cleanup_error then
      error(tostring(setup_err) .. "\nCleanup failed: " .. cleanup_error)
    end
    error(setup_err)
  end

  local ok, result = pcall(body, root)
  local cleanup_error = cleanup()
  if not ok and cleanup_error then
    error(tostring(result) .. "\nCleanup failed: " .. cleanup_error)
  end
  assert(ok, result)
  assert(not cleanup_error, cleanup_error)
  return result
end

local test_root = nil ---@type string|nil

---@type nsm.test.Set
local T = test.new_set({
  hooks = {
    pre_case = function()
      test_root = vim.fn.tempname()
      assert(vim.uv.fs_mkdir(test_root, 448))
      local ok, err = pcall(function()
        child.restart({ "-u", "scripts/init.lua" }, { connection_timeout = 2000 })
        child.lua(
          [[
          local root = ...
          vim.env.HOME = root
          vim.env.XDG_DATA_HOME = vim.fs.joinpath(root, "data")
          vim.env.XDG_CONFIG_HOME = vim.fs.joinpath(root, "config")
          vim.env.XDG_STATE_HOME = vim.fs.joinpath(root, "state")
          vim.env.XDG_CACHE_HOME = vim.fs.joinpath(root, "cache")
          vim.env.XDG_DATA_DIRS = vim.fs.joinpath(root, "system-data")
          vim.env.XDG_CONFIG_DIRS = vim.fs.joinpath(root, "system-config")
        ]],
          { test_root }
        )
        child.lua(prelude)
      end)
      if not ok then
        local stopped, stop_err = pcall(child.stop)
        local root = test_root
        test_root = nil
        local removed = vim.fn.delete(root, "rf")
        if not stopped then
          vim.lsp.log.warn("[nsm test] child stop failed: " .. tostring(stop_err))
        end
        if removed ~= 0 then
          vim.lsp.log.warn("[nsm test] could not remove " .. root)
        end
        error(err, 0)
      end
    end,
    post_case = function()
      local stopped, err = pcall(child.stop)
      local root = test_root
      test_root = nil
      local removed = root and vim.fn.delete(root, "rf") or 0
      if not stopped and removed ~= 0 then
        error(tostring(err) .. "\nCleanup failed: " .. tostring(root), 0)
      end
      if not stopped then
        error(err, 0)
      end
      if removed ~= 0 then
        error("Could not remove " .. tostring(root), 0)
      end
    end,
    post_once = child.stop,
  },
})

T["switch uses Neovim's default selector"] = function()
  ---@type string[]
  local result = child.lua([[
    local connects = {}
    vim.cmd = function(command) table.insert(connects, command.args[1]) end
    vim.system = function(command, _, callback)
      local output = command[2] == "pick" and '[{"label":"project","name":"work","path":"/project"}]' or "/tmp/work.sock"
      callback({ code = 0, signal = 0, stdout = output, stderr = "" })
      return {}
    end
    vim.api.nvim_feedkeys(vim.keycode("1<CR>"), "t", false)
    require("nsm").switch()
    assert(vim.wait(5000, function() return #connects > 0 end))
    return connects
  ]])
  eq(result, { "/tmp/work.sock" })
end

T["CLI completion runs through an async task"] = function()
  ---@type {tasks: integer, output: string}
  local result = child.lua([[
    local async = vim.async
    local run = async.run
    local tasks, output = 0, ""
    async.run = function(...)
      tasks = tasks + 1
      return run(...)
    end
    vim.system = function(_, _, callback)
      callback({ code = 0, signal = 0, stdout = "socket\n", stderr = "" })
      return {}
    end
    require("nsm.utils").run({ "nsm", "start" }, function(value) output = value end)
    assert(vim.wait(1000, function() return output ~= "" end))
    async.run = run
    return { tasks = tasks, output = output }
  ]])
  eq(result, { tasks = 1, output = "socket" })
end

local switch_cases = test.new_set() ---@type table<string, fun()>
T["switch"] = switch_cases

T["connect"] = test.new_set()

T["connect"]["returns and reports a connection error once"] = function()
  ---@type {err: string|userdata, notifications: string[]}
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
  ---@type {set: string, empty: boolean, unset: boolean}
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
  ---@type {text: string, level: integer}[]
  local result = child.lua([[
    vim.cmd("runtime plugin/nsm.lua")
    vim.cmd({ cmd = "Nsm", args = { "unknown" } })
    return H.notifications
  ]])

  eq(result, { { text = "Unknown subcommand: unknown", level = vim.log.levels.ERROR } })
end

T["integration"] = test.new_set()

T["integration"]["reports an empty real picker"] = function()
  ---@type string[]
  local result = with_real_cli(function()
    return child.lua([[
        require("nsm").switch()
        assert(vim.wait(10000, function() return #H.notifications > 0 end, 20), "the empty picker message did not appear")
        return H.texts()
      ]])
  end)
  eq(result, { "There is nothing to pick. Start a session with `nsm new <name>`." })
end

T["integration"]["reports a blocked project environment"] = function()
  ---@type string[]
  local notifications = with_real_cli(function(root)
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
  end)

  eq(#notifications, 1)
  assert(notifications[1]:find("environment blocked", 1, true))
  assert(not notifications[1]:find("\27", 1, true))
end

T["integration"]["refuses and force-stops a real dirty session"] = function()
  ---@type {prompts: string[], notifications: string[]}
  local result = with_real_cli(function(root)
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
  end)

  eq(#result.prompts, 2)
  assert(result.prompts[1]:find("unsaved changes", 1, true))
  eq(result.notifications, { "Stopped project." })
end

T["health"] = test.new_set()

T["health"]["shows missing tools and UI guidance in checkhealth"] = function()
  ---@type string
  local report = child.lua([[
    vim.env.PATH = ""
    vim.cmd("checkhealth nsm")
    assert(vim.wait(5000, function() return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("UI must support", 1, true) ~= nil end))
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
  ---@type {ok: boolean, err: string|userdata}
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
  ---@type string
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
  ---@type {ok: boolean, rhs: string}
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
  ---@type {ok: boolean, old: string, new: string}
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
  ---@type {local_rhs: string, global_rhs: string}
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
vim
  .iter({
    { name = "invalid JSON", output = "{" },
    { name = "object instead of array", output = "{}" },
    { name = "null row", output = "[null]" },
    { name = "number row", output = "[1]" },
    { name = "missing label", output = '[{"path":"/tmp"}]' },
    { name = "missing target", output = '[{"label":"missing"}]' },
    { name = "invalid name", output = '[{"label":"bad","name":42,"path":"/tmp"}]' },
  })
  :each(
    ---@param case {name: string, output: string}
    function(case)
      switch_cases["rejects " .. case.name] = function()
        ---@type {notifications: string[], selected: boolean}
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
        assert(vim.wait(1000, function() return #H.notifications > 0 end))
        return { notifications = H.texts(), selected = selected }
      ]],
          { case.output }
        )

        eq(result, { notifications = { "nsm returned invalid picker data" }, selected = false })
      end
    end
  )

T["spawn failures"]["streams split stderr lines and a final fragment once"] = function()
  ---@type {lines: string[], completion: string}
  local result = child.lua([[
    local lines, completion = {}, nil
    vim.system = function(_, opts, on_exit)
      opts.stderr(nil, "first")
      opts.stderr(nil, " line\nsecond\nlast")
      on_exit({ code = 0, signal = 0, stdout = " done ", stderr = "" })
      return {}
    end
    require("nsm.utils").run({ "nsm" }, function(output) completion = output end, nil, function(line) table.insert(lines, line) end)
    assert(vim.wait(3000, function() return completion ~= nil end))
    return { lines = lines, completion = completion }
  ]])

  eq(result, { lines = { "first line", "second", "last" }, completion = "done" })
end

T["spawn failures"]["delivers fast process callbacks in order outside fast events"] = function()
  ---@type {lines: string[], calls: integer, output: string, fast: boolean}
  local result = child.lua([[
    local lines, calls, output, fast = {}, 0, "", false
    vim.system = function(_, opts, on_exit)
      local timer = assert(vim.uv.new_timer())
      timer:start(0, 0, function()
        timer:stop()
        timer:close()
        opts.stderr(nil, "first")
        opts.stderr(nil, " line\nsecond\nlast")
        on_exit({ code = 0, signal = 0, stdout = "done", stderr = "" })
      end)
      return {}
    end
    require("nsm.utils").run({ "nsm" }, function(value)
      calls = calls + 1
      output = value
      fast = fast or vim.in_fast_event()
      vim.api.nvim_get_current_buf()
    end, nil, function(line)
      fast = fast or vim.in_fast_event()
      vim.api.nvim_get_current_buf()
      table.insert(lines, line)
    end)
    assert(vim.wait(1000, function() return calls == 1 end))
    return { lines = lines, calls = calls, output = output, fast = fast }
  ]])
  eq(result, { lines = { "first line", "second", "last" }, calls = 1, output = "done", fast = false })
end

T["spawn failures"]["streams stderr from a real process before completion"] = function()
  ---@type {lines: string[], calls: integer, output: string, fast: boolean}
  local result = child.lua([[
    local lines, completed, calls, output, fast = {}, nil, 0, "", false
    require("nsm.utils").run({ "bash", "-c", "printf 'first line\\nsecond\\nlast' >&2; printf done" }, function(value)
      calls = calls + 1
      output = value
      completed = vim.deepcopy(lines)
      fast = fast or vim.in_fast_event()
      vim.api.nvim_get_current_buf()
    end, nil, function(line)
      fast = fast or vim.in_fast_event()
      vim.api.nvim_get_current_buf()
      table.insert(lines, line)
    end)
    assert(vim.wait(5000, function() return calls == 1 end))
    return { lines = completed, calls = calls, output = output, fast = fast }
  ]])
  eq(result, { lines = { "first line", "second", "last" }, calls = 1, output = "done", fast = false })
end

T["spawn failures"]["report a missing nsm command once"] = function()
  ---@type string[]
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
  ---@type {present: string, absent: string}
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

local request_cases = test.new_set() ---@type table<string, fun()>
T["requests"] = request_cases

T["requests"]["only the latest picker may appear and its old selection cannot connect"] = function()
  ---@type {pickers: integer, connects: string[], notifications: string[]}
  local result = child.lua([[
    local exits, choices, connects = {}, {}, {}
    vim.system = function(_, _, on_exit)
      table.insert(exits, on_exit)
      return {}
    end
    vim.ui.select = function(_, _, callback) table.insert(choices, callback) end
    vim.cmd = function(command) table.insert(connects, command.args[1]) end
    local nsm = require("nsm")
    local rows = '[{"label":"work","name":"work","path":"/tmp"}]'
    local run, old = vim.async.run
    vim.async.run = function(...)
      old = run(...)
      return old
    end
    nsm.switch()
    vim.async.run = run
    nsm.switch()
    exits[1]({ code = 0, stdout = rows, stderr = "" })
    assert(vim.wait(1000, function() return old:completed() end))
    assert(#choices == 0, "an obsolete picker appeared")
    exits[2]({ code = 0, stdout = rows, stderr = "" })
    assert(vim.wait(1000, function() return #choices == 1 end))
    vim.ui.input = function(_, callback) callback(nil) end
    nsm.new()
    choices[1]({ label = "work", name = "work", path = "/tmp" })
    assert(#exits == 2, "an obsolete selection started a server")
    return { pickers = #choices, connects = connects, notifications = H.texts() }
  ]])
  eq(result, { pickers = 1, connects = {}, notifications = {} })
end

vim.iter({ "new", "last", "connect" }):each(function(action)
  request_cases[action .. " supersedes an old start even if the new input is cancelled"] = function()
    ---@type {connects: string[], notifications: string[]}
    local result = child.lua(
      [[
      local action = ...
      local callbacks, connects, input = {}, {}, nil
      vim.system = function(_, opts, on_exit)
        table.insert(callbacks, { exit = on_exit, stderr = opts.stderr })
        return {}
      end
      vim.ui.input = function(_, callback) input = callback end
      vim.cmd = function(command) table.insert(connects, command.args[1]) end
      local nsm = require("nsm")
      nsm.new()
      input("/tmp/old")
      if action == "new" then
        nsm.new()
        input(nil)
      elseif action == "last" then
        nsm.last()
        callbacks[2].exit({ code = 0, stdout = "/new.sock", stderr = "" })
      else
        nsm.connect("/direct.sock")
      end
      callbacks[1].stderr(nil, "Starting old…\n")
      callbacks[1].exit({ code = 0, stdout = "/old.sock", stderr = "" })
      vim.wait(150)
      return { connects = connects, notifications = H.texts() }
    ]],
      { action }
    )
    eq(result.connects, action == "new" and {} or { action == "last" and "/new.sock" or "/direct.sock" })
    eq(result.notifications, {})
  end
end)

T["requests"]["an old input callback cannot start a server after a switch"] = function()
  ---@type {calls: string[], notifications: string[]}
  local result = child.lua([[
    local input, finish, calls = nil, nil, {}
    vim.system = function(command, _, on_exit)
      table.insert(calls, table.concat(command, " "))
      finish = on_exit
      return {}
    end
    vim.ui.input = function(_, callback) input = callback end
    local nsm = require("nsm")
    nsm.new()
    local run, task = vim.async.run
    vim.async.run = function(...)
      task = run(...)
      return task
    end
    nsm.switch()
    vim.async.run = run
    input("/tmp/old")
    finish({ code = 124, signal = 15, stdout = "", stderr = "" })
    nsm.new()
    assert(vim.wait(1000, function() return task:completed() end))
    return { calls = calls, notifications = H.texts() }
  ]])
  eq(result, { calls = { "nsm pick" }, notifications = {} })
end

T["requests"]["superseded failures stay silent"] = function()
  ---@type string[]
  local result = child.lua([[
    local finish
    vim.system = function(_, _, on_exit) finish = on_exit; return {} end
    vim.ui.input = function(_, callback) callback(nil) end
    local nsm = require("nsm")
    nsm.last()
    nsm.new()
    finish({ code = 1, stdout = "", stderr = "old failure" })
    vim.wait(150)
    return H.texts()
  ]])
  eq(result, {})
end

T["progress"] = test.new_set()

T["progress"]["a slow failure shows progress and reports its diagnostics only once"] = function()
  ---@type {early: string[], final: string[], levels: integer[]}
  local result = child.lua([[
    local finish, stderr
    vim.system = function(_, opts, on_exit) finish, stderr = on_exit, opts.stderr; return {} end
    local nsm = require("nsm")
    nsm.last()
    stderr(nil, "Starting work…\nLoading the environment of work with direnv…\n")
    assert(vim.wait(1000, function() return #H.notifications == 2 end))
    stderr(nil, "Still loading the environment of work… 5 s\n")
    stderr(nil, "[E] The environment did not load:\ndirenv: blocked\nfull detail")
    assert(vim.wait(1000, function() return #H.notifications == 3 end))
    local early = H.texts()
    finish({ code = 1, signal = 0, stdout = "", stderr = "" })
    assert(vim.wait(1000, function() return #H.notifications == 4 end))
    return { early = early, final = H.texts(), levels = vim.tbl_map(function(entry) return entry.level or 0 end, H.notifications) }
  ]])
  eq(result.early, {
    "Starting work…",
    "Loading the environment of work with direnv…",
    "Still loading the environment of work… 5 s",
  })
  eq(#result.final, 4)
  assert(result.final[4]:find("[E] The environment did not load:\ndirenv: blocked\nfull detail", 1, true))
  eq(result.levels[4], vim.log.levels.ERROR)
end

T["progress"]["a fast successful start stays quiet and has no picker timeout"] = function()
  ---@type {notifications: string[], connects: string[], timeout: boolean}
  local result = child.lua([[
    local connects, timeout = {}, false
    vim.cmd = function(command) table.insert(connects, command.args[1]) end
    vim.system = function(_, opts, on_exit)
      timeout = opts.timeout ~= nil
      opts.stderr(nil, "Starting work…\n")
      on_exit({ code = 0, signal = 0, stdout = "/work.sock", stderr = "" })
      return {}
    end
    vim.ui.input = function(_, callback) callback("/tmp") end
    require("nsm").new()
    assert(vim.wait(1000, function() return #connects == 1 end))
    vim.wait(150)
    return { notifications = H.texts(), connects = connects, timeout = timeout }
  ]])
  eq(result, { notifications = {}, connects = { "/work.sock" }, timeout = false })
end

T["picker timeout"] = test.new_set()

T["picker timeout"]["only picker calls receive ten seconds and timeout reports one error"] = function()
  ---@type {timeout: integer, selected: boolean, notifications: string[]}
  local result = child.lua([[
    local timeout, selected = 0, false
    vim.system = function(_, opts, on_exit)
      timeout = opts.timeout
      on_exit({ code = 124, signal = 15, stdout = "", stderr = "" })
      return {}
    end
    vim.ui.select = function() selected = true end
    require("nsm").switch()
    assert(vim.wait(1000, function() return #H.notifications == 1 end))
    return { timeout = timeout, selected = selected, notifications = H.texts() }
  ]])
  eq(result, { timeout = 10000, selected = false, notifications = { "nsm picker timed out after 10 seconds." } })
end

T["health"]["reports the resolved executable"] = function()
  ---@type {report: string, path: string}
  local result = child.lua([[
    local bin = vim.fs.joinpath(vim.env.HOME, "bin")
    vim.fn.mkdir(bin, "p")
    local path = vim.fs.joinpath(bin, "nsm")
    vim.fn.writefile({ "#!/bin/sh", "echo nsm" }, path)
    assert(vim.uv.fs_chmod(path, 493))
    vim.env.PATH = bin .. ":" .. vim.env.PATH
    vim.cmd("checkhealth nsm")
    assert(vim.wait(5000, function() return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("UI must support", 1, true) ~= nil end))
    return { report = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"), path = path }
  ]])
  assert(result.report:find(result.path, 1, true))
end

return T

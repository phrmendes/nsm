local fixtures = require("tests.plugin.fixtures")
local test = require("mini.test")

local eq = test.expect.equality

---@type nsm.test.Fixture
local fixture

---@type MiniTest.child
local child

--- Read the completed health report from the child.
---@return string report Health buffer text.
local function health_report()
  vim.cmd("checkhealth nsm")

  local report = ""

  assert(
    vim.wait(5000, function()
      report = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")

      return report:find("UI must support", 1, true) ~= nil
    end),
    "health check did not finish"
  )

  return report
end

---@type nsm.test.Set
local T = test.new_set({
  hooks = {
    pre_case = function()
      fixture = fixtures.new()
      child = fixtures.start_child(fixture)
    end,
    post_case = function()
      if fixture then
        fixtures.close(fixture)
      end
    end,
  },
})

T["current"] = test.new_set()

T["current"]["returns the session name, or nil outside a session"] = function()
  ---@type {set: string, empty: boolean, unset: boolean}
  local result = child.lua_func(function()
    local nsm = require("nsm")

    vim.env.NSM_SESSION = "work"
    local name = nsm.current()

    vim.env.NSM_SESSION = ""
    local empty = nsm.current() == nil

    vim.env.NSM_SESSION = nil

    return { set = name, empty = empty, unset = nsm.current() == nil }
  end)

  eq(result, { set = "work", empty = true, unset = true })
end

T["current"]["renders the statusline with and without a session"] = function()
  ---@type {present: string, absent: string}
  local result = child.lua_func(function()
    local format = [=[%{v:lua.require'nsm'.current() is v:null ? '' : v:lua.require'nsm'.current()}]=]

    vim.env.NSM_SESSION = "work"
    local present = vim.api.nvim_eval_statusline(format, {}).str

    vim.env.NSM_SESSION = nil

    return { present = present, absent = vim.api.nvim_eval_statusline(format, {}).str }
  end)

  eq(result, { present = "work", absent = "" })
end

T["health"] = test.new_set()

T["health"]["shows missing tools and UI guidance in checkhealth"] = function()
  child.env.PATH = ""

  local report = child.lua_func(health_report) ---@type string

  assert(report:find("nsm is not available", 1, true))
  assert(report:find("bash is not available", 1, true))
  assert(report:find("git is not available", 1, true))
  assert(report:find("zoxide is not available", 1, true))
  assert(report:find("UI must support the connect event", 1, true))
end

T["health"]["reports the resolved executable"] = function()
  local path = vim.fs.joinpath(fixture.root, "bin", "nsm")

  vim.fn.writefile({ "#!/bin/sh", "echo nsm" }, path)
  assert(vim.uv.fs_chmod(path, 493))

  local report = child.lua_func(health_report) ---@type string

  assert(report:find(path, 1, true))
end

T["setup"] = test.new_set()

T["setup"]["returns mapping errors without throwing"] = function()
  ---@type {ok: boolean, err: string|userdata}
  local result = child.lua_func(function()
    local ok, err = pcall(require("nsm").setup, { keymap = "" })

    return { ok = ok, err = err or vim.NIL }
  end)

  eq(result.ok, true)
  eq(type(result.err), "string")
  assert(#result.err > 0)
end

T["setup"]["a new key replaces the previous key"] = function()
  child.lua_func(function()
    require("nsm").setup({ keymap = "<leader>w" })
    require("nsm").setup({ keymap = "<leader>s" })
  end)

  eq(child.fn.maparg("<leader>w", "n"), "")
  eq(child.fn.maparg("<leader>s", "n", false, true).rhs, "<Cmd>connect<CR>")
end

T["setup"]["preserves a replacement mapping"] = function()
  child.lua_func(function()
    require("nsm").setup({ keymap = "<leader>w" })
    vim.keymap.set("n", "<leader>w", '<cmd>echo "user"<cr>')

    require("nsm").setup({ keymap = false })
  end)

  eq(child.fn.maparg("<leader>w", "n"), '<Cmd>echo "user"<CR>')
end

T["setup"]["handles a mapping removed by the user"] = function()
  ---@type {ok: boolean, rhs: string}
  local result = child.lua_func(function()
    local nsm = require("nsm")

    nsm.setup({ keymap = "<leader>w" })
    vim.keymap.del("n", "<leader>w")

    return { ok = pcall(nsm.setup, { keymap = "<leader>s" }), rhs = vim.fn.maparg("<leader>s", "n") }
  end)

  eq(result, { ok = true, rhs = "<Cmd>connect<CR>" })
end

T["setup"]["removes its original mapping after the leader changes"] = function()
  ---@type {ok: boolean, old: string, new: string}
  local result = child.lua_func(function()
    local nsm = require("nsm")

    vim.g.mapleader = " "
    nsm.setup({ keymap = "<leader>w" })

    vim.g.mapleader = ","
    vim.keymap.set("n", ",w", '<cmd>echo "user"<cr>')

    return { ok = pcall(nsm.setup, { keymap = false }), old = vim.fn.maparg(" w", "n"), new = vim.fn.maparg(",w", "n") }
  end)

  eq(result, { ok = true, old = "", new = '<Cmd>echo "user"<CR>' })
end

T["setup"]["removes its global mapping under a buffer-local mapping"] = function()
  ---@type {local_rhs: string, global_rhs: string}
  local result = child.lua_func(function()
    local nsm = require("nsm")

    nsm.setup({ keymap = "<leader>w" })
    vim.keymap.set("n", "<leader>w", '<cmd>echo "local"<cr>', { buffer = true })

    nsm.setup({ keymap = false })

    local local_rhs = vim.fn.maparg("<leader>w", "n")
    vim.keymap.del("n", "<leader>w", { buffer = true })

    return { local_rhs = local_rhs, global_rhs = vim.fn.maparg("<leader>w", "n") }
  end)

  eq(result, { local_rhs = '<Cmd>echo "local"<CR>', global_rhs = "" })
end

T["lifecycle"] = test.new_set()

T["lifecycle"]["initializes automatically without registering switching commands"] = function()
  ---@type {rhs: string, command: integer, plug: string, api: string[], hooks: integer}
  local result = child.lua_func(function()
    vim.cmd("runtime plugin/nsm.lua")

    local nsm = require("nsm")

    nsm.setup({ keymap = "<leader>w" })

    return {
      rhs = vim.fn.maparg("<leader>w", "n"),
      command = vim.fn.exists(":Nsm"),
      plug = vim.fn.maparg("<Plug>(nsm-switch)", "n"),
      api = vim.fn.sort(vim.tbl_keys(nsm)),
      hooks = #vim.api.nvim_get_autocmds({ group = "nsm", event = "UIEnter" }),
    }
  end)

  eq(result, { rhs = "<Cmd>connect<CR>", command = 0, plug = "", api = { "current", "setup" }, hooks = 1 })
end

T["lifecycle"]["repeated setup records an existing managed UI once"] = function()
  ---@type {observation: nsm.test.Observation, hooks: integer}
  local result = child.lua_func(function()
    local observation = require("tests.plugin.fixtures").observe_ui(true)

    ---@param command string[] CLI invocation.
    ---@param on_exit fun(result: vim.SystemCompleted) Completion callback.
    local function succeed(command, _, on_exit)
      table.insert(observation.calls, command)

      on_exit({ code = 0, signal = 0, stdout = "", stderr = "" })

      return {}
    end

    vim.system = succeed

    require("nsm").setup()
    require("nsm").setup()

    assert(
      vim.wait(3000, function()
        return #observation.calls > 0
      end, 10),
      "attachment was not recorded"
    )

    return { observation = observation, hooks = #vim.api.nvim_get_autocmds({ group = "nsm", event = "UIEnter" }) }
  end)
  local calls = result.observation.calls

  eq(result.hooks, 1)
  eq(#calls, 1)
  eq(calls[1][1], "nsm")
  eq(calls[1][2], "touch")
  eq(#calls[1], 4)
  assert(calls[1][4]:match("^%d+$"))
  eq(result.observation.channels, { { channel = 42, config = { detach = true, addr = calls[1][3] } } })
end

T["lifecycle"]["ordinary editors keep their UI policy and make no history requests"] = function()
  ---@type nsm.test.Observation
  local result = child.lua_func(function()
    local observation = require("tests.plugin.fixtures").observe_ui(false)

    ---@param command string[] CLI invocation.
    local function record(command)
      table.insert(observation.calls, command)

      return {}
    end

    vim.system = record

    require("nsm").setup()

    vim.wait(100)

    return observation
  end)

  eq(result.calls, {})
  eq(result.channels, {})
end

local failures = test.new_set({ parametrize = { { "process exit" }, { "spawn error" }, { "timeout" } } }) ---@type nsm.test.Set

T["attachment failures"] = failures

---@param failure nsm.test.Failure Failure scenario.
failures["warn without changing a tunnel address or preventing switching"] = function(failure)
  ---@type {observation: nsm.test.Observation, connects: integer}
  local result = child.lua_func(
    ---@param kind nsm.test.Failure Failure scenario.
    function(kind)
      local observation = require("tests.plugin.fixtures").observe_ui(true, "/tunnel/remote.sock")
      local connects = 0

      ---@param opts vim.SystemOpts Process options.
      ---@param on_exit fun(result: vim.SystemCompleted) Completion callback.
      local function fail(_, opts, on_exit)
        assert(opts.timeout > 0, "history writes must be bounded")

        if kind == "spawn error" then
          error("history unavailable")
        end

        on_exit({ code = kind == "timeout" and 124 or 1, signal = 0, stdout = "", stderr = "history unavailable" })

        return {}
      end

      vim.system = fail
      vim.cmd = {
        connect = function()
          connects = connects + 1
        end,
      }

      require("nsm").setup()
      vim.cmd.connect()

      assert(
        vim.wait(3000, function()
          return #observation.notifications > 0
        end, 10),
        "the history failure was not reported"
      )

      return { observation = observation, connects = connects }
    end,
    failure
  )

  eq(result.observation.channels, { { channel = 42, config = { detach = true } } })
  eq(result.connects, 1)
  eq(#result.observation.notifications, 1)
  eq(result.observation.notifications[1].level, vim.log.levels.WARN)
  assert(result.observation.notifications[1].text:find("history unavailable", 1, true))
end

return T

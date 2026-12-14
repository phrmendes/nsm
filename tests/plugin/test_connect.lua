local fixtures = require("tests.plugin.fixtures")
local test = require("mini.test")

local eq = test.expect.equality

---@type nsm.test.Fixture
local fixture

---@type MiniTest.child
local source

---@type nsm.test.Terminal
local terminal

---@type string
local project

--- Build an invocation of the sandbox CLI.
---@param args string[] CLI arguments.
---@return string[] command Executable and arguments.
local function command(args)
  return vim.list_extend({ vim.fs.joinpath(fixture.root, "bin", "nsm") }, args)
end

--- Run a successful CLI command in the isolated environment.
---@param args string[] CLI arguments.
---@return vim.SystemCompleted result Completed CLI process.
local function run_cli(args)
  local result = vim.system(command(args), { env = fixture.env, text = true, timeout = 10000 }):wait()

  assert(result.code == 0, result.stderr)

  return result
end

--- Start a real terminal process and retain its output and exit code.
---@param args string[] Executable and arguments.
---@return nsm.test.Terminal process Owned terminal process.
local function start_terminal(args)
  local process = { job = 0, output = {} } ---@type nsm.test.Terminal

  process.job = vim.fn.jobstart(args, {
    pty = true,
    width = 80,
    height = 24,
    env = fixture.env,
    stdout_buffered = true,
    on_stdout = function(_, lines)
      vim.list_extend(process.output, lines)
    end,
    on_exit = function(_, code)
      process.code = code
    end,
  })

  assert(process.job > 0, "could not start terminal process")
  table.insert(fixture.jobs, process.job)

  return process
end

--- Wait for a terminal process to exit.
---@param process nsm.test.Terminal Owned terminal process.
---@return integer code Exit code.
local function wait_for_exit(process)
  assert(
    vim.wait(10000, function()
      return process.code ~= nil
    end, 20),
    "terminal process did not exit"
  )

  return assert(process.code)
end

--- Open and retain an RPC connection.
---@param socket string Server address.
---@return integer channel Owned RPC channel.
local function connect(socket)
  local channel = vim.fn.sockconnect("pipe", socket, { rpc = true })

  assert(channel > 0, "could not connect to " .. socket)
  table.insert(fixture.channels, channel)

  return channel
end

--- Wait for a real UI to attach to an accessible server.
---@param socket string Server address.
---@return integer channel Owned RPC channel.
local function wait_for_ui(socket)
  local channel = nil ---@type integer|nil

  assert(
    vim.wait(10000, function()
      if not channel then
        local ok, connected = pcall(connect, socket)

        if ok then
          channel = connected
        end
      end

      return channel ~= nil and #vim.rpcrequest(channel, "nvim_list_uis") > 0
    end, 20),
    "terminal UI did not attach to " .. socket
  )

  return assert(channel)
end

--- Start a managed project and inspect its discovery address.
---@param path string Project directory.
---@return nsm.test.Server server Running managed server.
local function start_session(path)
  local socket = vim.trim(run_cli({ "start", path }).stdout or "")
  local channel = connect(socket)
  local alias = vim.rpcrequest(channel, "nvim_get_var", "nsm_socket") ---@type string

  assert(vim.startswith(alias, fixture.root), "discovery escaped the isolated runtime directory")

  return { socket = socket, alias = alias, channel = channel }
end

--- Switch the real terminal through native discovery.
---@param from integer Current server RPC channel.
---@param target nsm.test.Server Discovery target.
local function switch_to(from, target)
  vim.rpcrequest(from, "nvim_exec_lua", "require('tests.plugin.fixtures').select_server(...)", { target.alias })
  vim.fn.chansend(terminal.job, ":connect\r")
  wait_for_ui(target.socket)

  eq(#vim.rpcrequest(from, "nvim_list_uis"), 0)
end

--- Open a named session through the real CLI and terminal.
---@param name string Session name.
---@param path string Project directory.
---@return integer channel Server RPC channel.
---@return string socket Canonical server address.
---@return fun() close Quit the server and require a successful CLI exit.
local function open_cli_session(name, path)
  local process = start_terminal(command({ "new", name, path }))
  local socket = vim.fs.joinpath(fixture.root, "nsm", name .. ".sock")
  local channel = wait_for_ui(socket)

  local function close()
    vim.fn.chansend(process.job, ":qa!\r")

    eq(wait_for_exit(process), 0)
  end

  return channel, socket, close
end

--- Find a session in the real CLI output.
---@param name string Session name.
---@return nsm.test.Session|nil session Stored session, if present.
local function listed_session(name)
  local rows = vim.json.decode(run_cli({ "list", "--json" }).stdout or "") ---@type nsm.test.Session[]

  local session = vim.iter(rows):find(
    ---@param row nsm.test.Session Stored session.
    function(row)
      return row.name == name
    end
  )

  return session
end

---@type nsm.test.Set
local T = test.new_set({
  hooks = {
    pre_case = function()
      fixture = fixtures.new()
      fixtures.install_cli(fixture)
      source = fixtures.start_child(fixture)

      project = vim.fs.joinpath(fixture.root, "project")
      vim.fn.mkdir(project, "p")

      terminal = start_terminal({ vim.v.progpath, "--server", source.job.address, "--remote-ui" })

      assert(
        vim.wait(5000, function()
          return #source.api.nvim_list_uis() > 0
        end, 20),
        "terminal UI did not attach"
      )
    end,
    post_case = function()
      if fixture then
        fixtures.close(fixture)
      end
    end,
  },
})

T["CLI"] = test.new_set()

T["CLI"]["opens a new session in a real terminal UI"] = function()
  local target, _, close = open_cli_session("demo", project)

  eq(vim.rpcrequest(target, "nvim_eval", "getcwd()"), project)
  eq(vim.rpcrequest(target, "nvim_eval", "$NSM_SESSION"), "demo")

  local session = listed_session("demo")

  assert(session and session.path == project and session.status == "active" and type(session.attached_at) == "string")

  close()
end

T["CLI"]["reuses an inactive session for a new project"] = function()
  local initial = start_session(project)

  pcall(vim.rpcrequest, initial.channel, "nvim_command", "qa!")
  assert(
    vim.wait(5000, function()
      return not vim.uv.fs_stat(initial.socket)
    end, 20),
    "the initial server did not stop"
  )

  local replacement = vim.fs.joinpath(fixture.root, "replacement")

  vim.fn.mkdir(replacement, "p")

  local target, socket, close = open_cli_session("project", replacement)

  eq(socket, initial.socket)
  eq(vim.rpcrequest(target, "nvim_eval", "getcwd()"), replacement)

  local session = listed_session("project")

  assert(
    session and session.path == replacement and session.status == "active" and type(session.attached_at) == "string"
  )

  close()
end

T["CLI"]["terminal kill preserves dirty buffers unless forced"] = function()
  local server = start_session(project)
  vim.rpcrequest(server.channel, "nvim_buf_set_lines", 0, 0, -1, false, { "unsaved" })

  local refused = start_terminal(command({ "kill", "project" }))

  eq(wait_for_exit(refused), 3)

  local output = table.concat(refused.output, "\n")

  assert(output:find("unsaved changes", 1, true), output)
  eq(vim.rpcrequest(server.channel, "nvim_buf_get_lines", 0, 0, -1, false), { "unsaved" })

  local forced = start_terminal(command({ "kill", "project", "--force" }))

  eq(wait_for_exit(forced), 0)
  assert(
    vim.wait(5000, function()
      return not vim.uv.fs_stat(server.socket)
    end, 20),
    "forced stop left its socket"
  )

  eq(listed_session("project"), nil)
end

T["native connect"] = test.new_set()

T["native connect"]["cancelling discovery keeps the current terminal UI"] = function()
  local server = start_session(project)

  source.lua_func(function()
    local function cancel(_, _, on_choice)
      vim.g.nsm_test_cancelled = true

      on_choice(nil)
    end

    vim.ui.select = cancel
  end)

  vim.fn.chansend(terminal.job, ":connect\r")

  assert(
    vim.wait(10000, function()
      local found, value = pcall(source.api.nvim_get_var, "nsm_test_cancelled")

      return found and value == true
    end, 20),
    "native discovery did not open"
  )

  eq(#source.api.nvim_list_uis(), 1)
  eq(#vim.rpcrequest(server.channel, "nvim_list_uis"), 0)
end

---@type nsm.test.Server
local first

---@type nsm.test.Server
local second

local managed = test.new_set({
  hooks = {
    pre_case = function()
      first = start_session(project)

      local other = vim.fs.joinpath(fixture.root, "other")

      vim.fn.mkdir(other, "p")
      second = start_session(other)

      switch_to(source.job.channel, first)
    end,
  },
}) ---@type nsm.test.Set

T["managed sessions"] = managed

managed["switching preserves the old server and its primary address"] = function()
  switch_to(first.channel, second)

  eq(vim.rpcrequest(first.channel, "nvim_get_vvar", "servername"), first.socket)
end

managed["UI attachment updates history and CLI last selects the previous session"] = function()
  local before = assert(listed_session("other")).attached_at

  switch_to(first.channel, second)

  assert(
    vim.wait(5000, function()
      return assert(listed_session("other")).attached_at ~= before
    end, 20),
    "UIEnter did not update history"
  )

  eq(vim.trim(run_cli({ "last", "--print" }).stdout or ""), first.socket)
end

managed["restart recreates discovery and reconnects the terminal through the primary address"] = function()
  local ui = vim.rpcrequest(first.channel, "nvim_list_uis")[1] ---@type {chan: integer}
  local info = vim.rpcrequest(first.channel, "nvim_get_chan_info", ui.chan)

  eq(info.detach, true)
  eq(info.addr, first.socket)

  local pid = vim.rpcrequest(first.channel, "nvim_call_function", "getpid", {}) ---@type integer

  vim.fn.chanclose(first.channel)
  vim.fn.chansend(terminal.job, ":restart\r")

  assert(
    vim.wait(10000, function()
      local result = vim
        .system({ vim.v.progpath, "--headless", "--clean", "--server", first.socket, "--remote-expr", "getpid()" }, {
          env = fixture.env,
          text = true,
          timeout = 1000,
        })
        :wait()

      return result.code == 0 and tonumber(result.stdout) ~= pid
    end, 50),
    "restart did not replace the server"
  )

  local restarted = wait_for_ui(first.socket)

  assert(
    vim.wait(5000, function()
      return vim.rpcrequest(restarted, "nvim_get_vvar", "vim_did_enter") == 1
    end, 20),
    "restart did not finish"
  )

  local alias = vim.rpcrequest(restarted, "nvim_get_var", "nsm_socket") ---@type string

  assert(vim.uv.fs_stat(alias), "restart did not recreate discovery")
  eq(vim.rpcrequest(restarted, "nvim_get_vvar", "servername"), first.socket)
end

managed["shutdown removes both discovery and primary listeners"] = function()
  run_cli({ "kill", "project", "--force" })

  assert(not vim.uv.fs_stat(first.socket), "shutdown left the primary listener")
  assert(not vim.uv.fs_stat(first.alias), "shutdown left the discovery listener")
end

return T

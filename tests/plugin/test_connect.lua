local test = require("mini.test")
local T = test.new_set()

--- Context for a test with an attached terminal UI.
---@class nsm.test.TerminalContext
---@field source MiniTest.child Child Neovim server.
---@field root string Temporary test directory.
---@field project string Project directory.
---@field bin string Directory of test commands.
---@field channels integer[] Open RPC channels.
---@field jobs integer[] Started jobs.
---@field tui integer|nil Terminal UI job.

--- Run a test with an isolated CLI and terminal UI, then clean up.
---@param body fun(ctx: nsm.test.TerminalContext) Test to run.
local function with_terminal_cli(body)
  local source = test.new_child_neovim()
  local root = vim.fn.tempname()
  local cli = vim.fs.joinpath(vim.uv.cwd(), "cli", "main.nu")
  local nu = vim.fn.exepath("nu")
  local bash = vim.fn.exepath("bash")
  local ctx = { source = source, root = root, project = "", bin = "", channels = {}, jobs = {} } ---@type nsm.test.TerminalContext

  assert(vim.uv.fs_mkdir(root, 448))
  local ok, err = xpcall(function()
    assert(nu ~= "" and bash ~= "", "Nushell and bash are required")
    root = assert(vim.uv.fs_realpath(root))
    local project = vim.fs.joinpath(root, "project")
    local bin = vim.fs.joinpath(root, "bin")
    ctx.root, ctx.project, ctx.bin = root, project, bin
    vim.fn.mkdir(project, "p")
    vim.fn.mkdir(bin, "p")
    local wrapper = vim.fs.joinpath(bin, "nsm")
    vim.fn.writefile(
      { "#!" .. bash, "exec " .. vim.fn.shellescape(nu) .. " --no-config-file " .. vim.fn.shellescape(cli) .. ' "$@"' },
      wrapper
    )
    assert(vim.uv.fs_chmod(wrapper, 493))

    source.start({ "-u", "scripts/init.lua" })
    source.lua(
      [[
        local root, bin, project = ...
        vim.env.HOME = root
        vim.env.XDG_STATE_HOME = root
        vim.env.XDG_CONFIG_HOME = root
        vim.env.XDG_DATA_HOME = root
        vim.env.NSM_SESSION = nil
        vim.env.NSM_SCOPE = project
        vim.env.PATH = bin .. ":" .. vim.env.PATH
        vim.cmd("runtime plugin/nsm.lua")
      ]],
      { root, bin, project }
    )

    ctx.tui = vim.fn.jobstart({ vim.v.progpath, "--server", source.job.address, "--remote-ui" }, {
      pty = true,
      width = 80,
      height = 24,
      env = { TERM = "xterm-256color" },
      on_stdout = function() end,
    })
    assert(ctx.tui > 0, "could not start terminal UI")
    assert(
      vim.wait(5000, function()
        return #source.api.nvim_list_uis() > 0
      end, 20),
      "terminal UI did not attach"
    )
    body(ctx)
  end, debug.traceback)

  if vim.uv.fs_stat(root) then
    vim.fn.writefile({}, vim.fs.joinpath(root, "loader-release"))
  end
  if ctx.tui and ctx.tui > 0 then
    vim.fn.jobstop(ctx.tui)
  end
  vim.iter(ctx.jobs):each(function(job)
    pcall(vim.fn.jobstop, job)
  end)
  vim.iter(ctx.channels):each(function(channel)
    pcall(vim.fn.chanclose, channel)
  end)
  local cleanup_error = nil ---@type string|nil
  if nu ~= "" and vim.uv.fs_stat(root) then
    local cleanup = "use tests/cli/fixtures.nu [stop-test-processes]; stop-test-processes " .. vim.json.encode(root)
    local ran, result = pcall(function()
      return vim
        .system({ nu, "--no-config-file", "--commands", cleanup }, {
          env = { HOME = root, XDG_STATE_HOME = root, XDG_CONFIG_HOME = root },
          text = true,
        })
        :wait(30000)
    end)
    if not ran then
      cleanup_error = tostring(result)
    elseif result.code ~= 0 then
      cleanup_error = result.stderr
    end
  end
  source.stop()
  if not cleanup_error then
    vim.fn.delete(root, "rf")
  end
  if not ok and cleanup_error then
    error(err .. "\nCleanup failed: " .. cleanup_error)
  end
  assert(ok, err)
  assert(not cleanup_error, cleanup_error)
end

--- Start a session for a project.
---@param source MiniTest.child Child Neovim server.
---@param project string Project directory.
---@return string socket Server socket.
local function start_session(source, project)
  return source.lua(
    [[
      local result = vim.system({ "nsm", "start", ... }, { text = true }):wait(10000)
      assert(result.code == 0, result.stderr)
      return vim.trim(result.stdout)
    ]],
    { project }
  )
end

--- Select a project from the picker.
---@param source MiniTest.child Child Neovim server.
---@param project string Project directory.
---@param expected_name string|nil Session name, or nil for a directory.
local function select_project(source, project, expected_name)
  source.lua(
    [[
      local project, expected_name = ...
      vim.ui.select = function(items, _, on_choice)
        local item = vim.iter(items):find(function(row) return row.path == project end)
        assert(item, "the real CLI did not return the project")
        assert(item.name == expected_name, "the row has the wrong type")
        on_choice(item)
      end
    ]],
    { project, expected_name }
  )
end

--- Wait for the terminal UI to attach to a server.
---@param ctx nsm.test.TerminalContext Terminal test context.
---@param socket string Server socket.
local function wait_for_switch(ctx, socket)
  local target = nil ---@type integer|nil
  assert(
    vim.wait(10000, function()
      if not target and vim.uv.fs_stat(socket) then
        local connected, channel = pcall(vim.fn.sockconnect, "pipe", socket, { rpc = true })
        if connected and channel > 0 then
          target = channel
          table.insert(ctx.channels, channel)
        end
      end
      return target ~= nil and #vim.rpcrequest(target, "nvim_list_uis") > 0
    end, 20),
    "terminal UI did not switch"
  )
  test.expect.equality(#ctx.source.api.nvim_list_uis(), 0)
end

T["connect switches a real terminal UI to the target server"] = function()
  local source = test.new_child_neovim()
  local target = test.new_child_neovim()
  local tui = nil ---@type integer|nil

  local ok, err = xpcall(function()
    source.start({ "-u", "scripts/init.lua" })
    target.start({ "-u", "scripts/init.lua" })
    tui = vim.fn.jobstart({ vim.v.progpath, "--server", source.job.address, "--remote-ui" }, {
      pty = true,
      width = 80,
      height = 24,
      env = { TERM = "xterm-256color" },
      on_stdout = function() end,
    })
    assert(tui > 0, "could not start terminal UI")
    assert(
      vim.wait(5000, function()
        return #source.api.nvim_list_uis() > 0
      end, 20),
      "terminal UI did not attach"
    )

    local command = ":lua require('nsm').connect(" .. vim.inspect(target.job.address) .. ")\r"
    vim.fn.chansend(tui, command)
    assert(
      vim.wait(5000, function()
        return #target.api.nvim_list_uis() > 0
      end, 20),
      "terminal UI did not switch"
    )
    test.expect.equality(#source.api.nvim_list_uis(), 0)
  end, debug.traceback)

  if tui and tui > 0 then
    vim.fn.jobstop(tui)
  end
  source.stop()
  target.stop()
  assert(ok, err)
end

T["switch selects a real CLI session and moves the terminal UI"] = function()
  with_terminal_cli(function(ctx)
    local socket = start_session(ctx.source, ctx.project)
    select_project(ctx.source, ctx.project, "project")
    vim.fn.chansend(ctx.tui, ":Nsm\r")
    wait_for_switch(ctx, socket)
  end)
end

T["switch starts a discovered project and moves the terminal UI"] = function()
  with_terminal_cli(function(ctx)
    local result = vim
      .system({ "git", "init", "--quiet", ctx.project }, {
        env = {
          HOME = ctx.root,
          XDG_CONFIG_HOME = ctx.root,
          GIT_CONFIG_GLOBAL = "/dev/null",
          GIT_CONFIG_NOSYSTEM = "1",
        },
        text = true,
      })
      :wait(5000)
    assert(result.code == 0, result.stderr)
    vim.fn.writefile({ "{projects: [" .. vim.json.encode(ctx.root) .. "]}" }, vim.fs.joinpath(ctx.root, ".nsm.nuon"))
    select_project(ctx.source, ctx.project, nil)
    vim.fn.chansend(ctx.tui, ":Nsm\r")
    wait_for_switch(ctx, vim.fs.joinpath(ctx.root, "nsm", "project.sock"))
  end)
end

T["new starts the chosen project and moves the terminal UI"] = function()
  with_terminal_cli(function(ctx)
    ctx.source.lua(
      [[
        local project = ...
        vim.ui.input = function(_, on_confirm) on_confirm(project) end
      ]],
      { ctx.project }
    )
    vim.fn.chansend(ctx.tui, ":Nsm new\r")
    wait_for_switch(ctx, vim.fs.joinpath(ctx.root, "nsm", "project.sock"))
  end)
end

T["last returns the terminal UI to the previous session"] = function()
  with_terminal_cli(function(ctx)
    local socket = start_session(ctx.source, ctx.project)
    local other = vim.fs.joinpath(ctx.root, "other")
    vim.fn.mkdir(other, "p")
    start_session(ctx.source, other)
    vim.fn.chansend(ctx.tui, ":Nsm last\r")
    wait_for_switch(ctx, socket)
  end)
end

T["a slow start keeps the UI responsive and reports progress"] = function()
  with_terminal_cli(function(ctx)
    local ready = vim.fs.joinpath(ctx.root, "loader-ready")
    local release = vim.fs.joinpath(ctx.root, "loader-release")
    local socket = vim.fs.joinpath(ctx.root, "nsm", "project.sock")
    local loader = vim.fs.joinpath(ctx.bin, "direnv")
    vim.fn.writefile({
      "#!/bin/sh",
      'touch "$NSM_LOADER_READY"',
      'while [ ! -f "$NSM_LOADER_RELEASE" ]; do sleep 0.05; done',
      'shift 2; exec "$@"',
    }, loader)
    assert(vim.uv.fs_chmod(loader, 493))
    vim.fn.writefile({}, vim.fs.joinpath(ctx.project, ".envrc"))
    ctx.source.lua(
      [[
        local project, ready, release = ...
        vim.env.NSM_LOADER_READY = ready
        vim.env.NSM_LOADER_RELEASE = release
        vim.ui.input = function(_, on_confirm) on_confirm(project) end
        local notifications = {}
        vim.notify = function(message)
          table.insert(notifications, message)
          vim.g.nsm_test_notifications = notifications
        end
      ]],
      { ctx.project, ready, release }
    )
    vim.fn.chansend(ctx.tui, ":Nsm new\r")
    assert(
      vim.wait(10000, function()
        return vim.uv.fs_stat(ready) ~= nil
      end, 20),
      "the environment loader did not start"
    )
    vim.fn.chansend(ctx.tui, ":let g:nsm_test_responsive = 1\r")
    assert(
      vim.wait(10000, function()
        local found, value = pcall(ctx.source.api.nvim_get_var, "nsm_test_responsive")
        return found and value == 1
      end, 20),
      "Neovim did not respond while the environment loaded"
    )
    assert(
      vim.wait(10000, function()
        local found, messages = pcall(ctx.source.api.nvim_get_var, "nsm_test_notifications")
        return found and table.concat(messages, " "):find("Loading the environment", 1, true) ~= nil
      end, 20),
      "the slow-start notification did not appear"
    )
    assert(not vim.uv.fs_stat(socket), "the server started before the environment was released")
    vim.fn.writefile({}, release)
    wait_for_switch(ctx, socket)
  end)
end

T["overlapping starts keep both servers and attach only the latest"] = function()
  with_terminal_cli(function(ctx)
    local ready = vim.fs.joinpath(ctx.root, "loader-ready")
    local release = vim.fs.joinpath(ctx.root, "loader-release")
    local slow_socket = vim.fs.joinpath(ctx.root, "nsm", "project.sock")
    local fast_socket = vim.fs.joinpath(ctx.root, "nsm", "fast.sock")
    local fast = vim.fs.joinpath(ctx.root, "fast")
    local loader = vim.fs.joinpath(ctx.bin, "direnv")
    vim.fn.mkdir(fast, "p")
    vim.fn.writefile({
      "#!/bin/sh",
      'touch "$NSM_LOADER_READY"',
      'while [ ! -f "$NSM_LOADER_RELEASE" ]; do sleep 0.05; done',
      'shift 2; exec "$@"',
    }, loader)
    assert(vim.uv.fs_chmod(loader, 493))
    vim.fn.writefile({}, vim.fs.joinpath(ctx.project, ".envrc"))
    ctx.source.lua(
      [[
      local slow, fast, ready, release = ...
      vim.env.NSM_LOADER_READY, vim.env.NSM_LOADER_RELEASE = ready, release
      local count = 0
      vim.ui.input = function(_, callback)
        count = count + 1
        callback(count == 1 and slow or fast)
      end
    ]],
      { ctx.project, fast, ready, release }
    )
    vim.fn.chansend(ctx.tui, ":Nsm new\r")
    assert(
      vim.wait(10000, function()
        return vim.uv.fs_stat(ready) ~= nil
      end, 20),
      "the slow start did not begin"
    )
    vim.fn.chansend(ctx.tui, ":Nsm new\r")
    wait_for_switch(ctx, fast_socket)
    vim.fn.writefile({}, release)
    local slow = nil ---@type integer|nil
    assert(
      vim.wait(10000, function()
        if not vim.uv.fs_stat(slow_socket) then
          return false
        end
        local ok, channel = pcall(vim.fn.sockconnect, "pipe", slow_socket, { rpc = true })
        if not ok or channel <= 0 then
          return false
        end
        slow = channel
        table.insert(ctx.channels, channel)
        return true
      end, 20),
      "the stale start did not leave its server running"
    )
    assert(slow)
    test.expect.equality(#vim.rpcrequest(slow, "nvim_list_uis"), 0)
    local fast_channel = vim.fn.sockconnect("pipe", fast_socket, { rpc = true })
    assert(fast_channel > 0)
    table.insert(ctx.channels, fast_channel)
    test.expect.equality(#vim.rpcrequest(fast_channel, "nvim_list_uis"), 1)
  end)
end

--- Open a named session in a terminal UI.
---@param ctx nsm.test.TerminalContext Terminal test context.
---@param name string Session name.
---@param project string Project directory.
---@return integer channel Server RPC channel.
---@return string socket Server socket.
---@return fun() close Close the terminal UI.
local function open_cli_session(ctx, name, project)
  local cli = vim.fs.joinpath(vim.uv.cwd(), "cli", "main.nu")
  local exit_code = nil ---@type integer|nil
  local job = vim.fn.jobstart({ vim.fn.exepath("nu"), "--no-config-file", cli, "new", name, project }, {
    pty = true,
    width = 80,
    height = 24,
    env = { HOME = ctx.root, XDG_STATE_HOME = ctx.root, XDG_CONFIG_HOME = ctx.root, TERM = "xterm-256color" },
    on_stdout = function() end,
    on_exit = function(_, code)
      exit_code = code
    end,
  })
  assert(job > 0, "could not start the CLI")
  table.insert(ctx.jobs, job)
  local socket = vim.fs.joinpath(ctx.root, "nsm", name .. ".sock")
  local target = nil ---@type integer|nil
  assert(
    vim.wait(10000, function()
      if not target and vim.uv.fs_stat(socket) then
        local connected, channel = pcall(vim.fn.sockconnect, "pipe", socket, { rpc = true })
        if connected and channel > 0 then
          target = channel
          table.insert(ctx.channels, channel)
        end
      end
      return target ~= nil and #vim.rpcrequest(target, "nvim_list_uis") > 0
    end, 20),
    "the CLI did not open the terminal UI"
  )
  --- Quit the terminal UI and wait for the CLI to exit.
  local function close()
    vim.fn.chansend(job, ":qa!\r")
    assert(
      vim.wait(10000, function()
        return exit_code ~= nil
      end, 20),
      "the CLI did not exit"
    )
    test.expect.equality(exit_code, 0)
  end
  return assert(target), socket, close
end

--- A session from the CLI list output.
---@class nsm.test.Session
---@field name string Session name.
---@field path string Project directory.
---@field socket string Server socket.
---@field status "active"|"inactive" Server status.
---@field attached_at string|userdata Attachment time, or JSON null.

--- Find a session in the CLI list output.
---@param ctx nsm.test.TerminalContext Terminal test context.
---@param name string Session name.
---@return nsm.test.Session|nil session Matching session, or nil.
local function listed_session(ctx, name)
  local cli = vim.fs.joinpath(vim.uv.cwd(), "cli", "main.nu")
  local listed = vim
    .system({ vim.fn.exepath("nu"), "--no-config-file", cli, "list", "--json" }, {
      env = { HOME = ctx.root, XDG_STATE_HOME = ctx.root, XDG_CONFIG_HOME = ctx.root },
      text = true,
    })
    :wait(5000)
  assert(listed.code == 0, listed.stderr)
  ---@param row nsm.test.Session
  local function matches(row)
    return row.name == name
  end
  local session = vim.iter(vim.json.decode(listed.stdout)):find(matches)
  return session
end

T["the CLI opens a new session in a real terminal UI"] = function()
  with_terminal_cli(function(ctx)
    local target, _, close = open_cli_session(ctx, "demo", ctx.project)
    test.expect.equality(vim.rpcrequest(target, "nvim_eval", "getcwd()"), ctx.project)
    test.expect.equality(vim.rpcrequest(target, "nvim_eval", "$NSM_SESSION"), "demo")
    local session = listed_session(ctx, "demo")
    assert(
      session and session.path == ctx.project and session.status == "active" and type(session.attached_at) == "string"
    )
    close()
  end)
end

T["the CLI reuses an inactive session for a new project"] = function()
  with_terminal_cli(function(ctx)
    local socket = start_session(ctx.source, ctx.project)
    local initial = vim.fn.sockconnect("pipe", socket, { rpc = true })
    assert(initial > 0, "could not connect to the initial server")
    table.insert(ctx.channels, initial)
    pcall(vim.rpcrequest, initial, "nvim_command", "qa!")
    assert(
      vim.wait(5000, function()
        return not vim.uv.fs_stat(socket)
      end, 20),
      "the initial server did not stop"
    )

    local replacement = vim.fs.joinpath(ctx.root, "replacement")
    vim.fn.mkdir(replacement, "p")
    local target, reused_socket, close = open_cli_session(ctx, "project", replacement)
    test.expect.equality(reused_socket, socket)
    test.expect.equality(vim.rpcrequest(target, "nvim_eval", "getcwd()"), replacement)
    local session = listed_session(ctx, "project")
    assert(
      session and session.path == replacement and session.status == "active" and type(session.attached_at) == "string"
    )
    close()
  end)
end

T["terminal kill preserves dirty buffers unless forced"] = function()
  with_terminal_cli(function(ctx)
    local socket = start_session(ctx.source, ctx.project)
    local target = vim.fn.sockconnect("pipe", socket, { rpc = true })
    assert(target > 0, "could not connect to the target server")
    table.insert(ctx.channels, target)
    vim.rpcrequest(target, "nvim_buf_set_lines", 0, 0, -1, false, { "unsaved" })

    --- Stop the session through the CLI in a terminal.
    ---@param force boolean Whether to force the stop.
    ---@return integer code Exit code.
    ---@return string output Terminal output.
    local function kill(force)
      local cli = vim.fs.joinpath(vim.uv.cwd(), "cli", "main.nu")
      local command = { vim.fn.exepath("nu"), "--no-config-file", cli, "kill" }
      if force then
        table.insert(command, "--force")
      end
      table.insert(command, "project")
      local output, exit_code = {}, nil
      local job = vim.fn.jobstart(command, {
        pty = true,
        width = 80,
        height = 24,
        env = { HOME = ctx.root, XDG_STATE_HOME = ctx.root, XDG_CONFIG_HOME = ctx.root, TERM = "xterm-256color" },
        stdout_buffered = true,
        on_stdout = function(_, lines)
          vim.list_extend(output, lines)
        end,
        on_exit = function(_, code)
          exit_code = code
        end,
      })
      assert(job > 0, "could not start the CLI")
      table.insert(ctx.jobs, job)
      assert(
        vim.wait(10000, function()
          return exit_code ~= nil
        end, 20),
        "the CLI did not exit"
      )
      return assert(exit_code), table.concat(output, "\n")
    end

    local code, message = kill(false)
    test.expect.equality(code, 3)
    assert(message:find("unsaved changes", 1, true), message)
    test.expect.equality(vim.rpcrequest(target, "nvim_buf_get_lines", 0, 0, -1, false), { "unsaved" })

    code, message = kill(true)
    test.expect.equality(code, 0)
    assert(
      vim.wait(5000, function()
        return not vim.uv.fs_stat(socket)
      end, 20),
      "the forced stop did not remove the socket"
    )
    assert(listed_session(ctx, "project") == nil, "the stopped session remains in the store")
  end)
end

T["cancelling the real picker keeps the current terminal UI"] = function()
  with_terminal_cli(function(ctx)
    local socket = start_session(ctx.source, ctx.project)
    ctx.source.lua([[
      vim.ui.select = function(_, _, on_choice)
        vim.g.nsm_test_cancelled = true
        on_choice(nil)
      end
    ]])
    vim.fn.chansend(ctx.tui, ":Nsm\r")
    assert(
      vim.wait(10000, function()
        local found, value = pcall(ctx.source.api.nvim_get_var, "nsm_test_cancelled")
        return found and value == true
      end, 20),
      "the picker did not open"
    )
    local target = vim.fn.sockconnect("pipe", socket, { rpc = true })
    assert(target > 0, "could not connect to the target server")
    table.insert(ctx.channels, target)
    test.expect.equality(#ctx.source.api.nvim_list_uis(), 1)
    test.expect.equality(#vim.rpcrequest(target, "nvim_list_uis"), 0)
  end)
end

return T

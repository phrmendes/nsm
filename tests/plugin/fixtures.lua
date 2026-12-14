local fixtures = {}
local repo = assert(vim.uv.cwd())

--- Create a sandbox with short, canonical Unix socket paths.
---@return nsm.test.Fixture fixture Isolated test resources.
function fixtures.new()
  local root = assert(vim.uv.fs_mkdtemp("/tmp/nsm-test-XXXXXX"))
  root = assert(vim.uv.fs_realpath(root))

  local run = vim.fs.joinpath(root, "run")
  local bin = vim.fs.joinpath(root, "bin")

  assert(vim.uv.fs_mkdir(run, 448))
  assert(vim.uv.fs_mkdir(bin, 448))

  return {
    root = root,
    env = {
      HOME = root,
      XDG_STATE_HOME = root,
      XDG_CONFIG_HOME = root,
      XDG_DATA_HOME = root,
      XDG_CACHE_HOME = vim.fs.joinpath(root, "cache"),
      XDG_CONFIG_DIRS = vim.fs.joinpath(root, "system-config"),
      XDG_DATA_DIRS = vim.fs.joinpath(root, "system-data"),
      XDG_RUNTIME_DIR = run,
      PATH = bin .. ":" .. vim.env.PATH,
      NVIM = "",
      NVIM_APPNAME = "nvim",
      NVIM_LOG_FILE = vim.fs.joinpath(root, "nvim.log"),
      NSM_SESSION = "",
      NSM_SCOPE = "",
      TERM = "xterm-256color",
    },
    jobs = {},
    channels = {},
  }
end

--- Start an isolated child without automatic plugin loading.
---@param fixture nsm.test.Fixture Owned test resources.
---@return MiniTest.child child Running Neovim child.
function fixtures.start_child(fixture)
  local child = require("mini.test").new_child_neovim()

  fixture.child = child

  local saved = {} ---@type table<string, string|false>

  vim.iter(pairs(fixture.env)):each(
    ---@param key string Environment variable.
    ---@param value string Child value.
    function(key, value)
      saved[key] = vim.env[key] or false
      vim.env[key] = value
    end
  )

  -- MiniTest publishes the job only after RPC connects.
  local jobstart = vim.fn.jobstart

  ---@param args string[] MiniTest child arguments.
  local function start_owned_job(args)
    local job = jobstart(args)

    if job > 0 then
      table.insert(fixture.jobs, job)
    end

    return job
  end

  vim.fn.jobstart = start_owned_job

  local ok, err = xpcall(function()
    child.start({ "--noplugin", "-u", vim.fs.joinpath(repo, "scripts", "init.lua") }, { connection_timeout = 2000 })
  end, debug.traceback)

  vim.fn.jobstart = jobstart

  vim.iter(pairs(saved)):each(
    ---@param key string Environment variable.
    ---@param value string|false Original value, or false if absent.
    function(key, value)
      vim.env[key] = value or nil
    end
  )

  if not ok then
    error(err, 0)
  end

  return child
end

--- Install the real CLI and plugin configuration inside a sandbox.
---@param fixture nsm.test.Fixture Owned test resources.
function fixtures.install_cli(fixture)
  local nu = vim.fn.exepath("nu")
  local bash = vim.fn.exepath("bash")

  assert(nu ~= "" and bash ~= "", "Nushell and bash are required")

  local wrapper = vim.fs.joinpath(fixture.root, "bin", "nsm")
  local cli = vim.fs.joinpath(repo, "cli", "main.nu")

  vim.fn.writefile(
    { "#!" .. bash, "exec " .. vim.fn.shellescape(nu) .. " --no-config-file " .. vim.fn.shellescape(cli) .. ' "$@"' },
    wrapper
  )
  assert(vim.uv.fs_chmod(wrapper, 493))

  local config = vim.fs.joinpath(fixture.root, "nvim")

  vim.fn.mkdir(config, "p")

  vim.fn.writefile({
    "vim.opt.runtimepath:prepend(" .. vim.inspect(repo) .. ")",
    "package.path = " .. vim.inspect(vim.fs.joinpath(repo, "?.lua") .. ";") .. " .. package.path",
  }, vim.fs.joinpath(config, "init.lua"))
end

--- Release every owned resource and retain diagnostics if cleanup fails.
---@param fixture nsm.test.Fixture Owned test resources.
function fixtures.close(fixture)
  local errors = {} ---@type string[]

  ---@param action fun() Resource cleanup.
  local function attempt(action)
    local ok, err = pcall(action)

    if not ok then
      table.insert(errors, tostring(err))
    end
  end

  if fixture.child then
    attempt(fixture.child.stop)
  end

  vim.iter(fixture.jobs):each(
    ---@param job integer Owned job.
    function(job)
      attempt(function()
        if vim.fn.jobwait({ job }, 0)[1] ~= -1 then
          return
        end

        assert(vim.fn.jobstop(job) == 1, "cannot stop job " .. job)
        assert(vim.fn.jobwait({ job }, 2000)[1] ~= -1, "job did not stop: " .. job)
      end)
    end
  )

  vim.iter(fixture.channels):each(
    ---@param channel integer Owned RPC connection.
    function(channel)
      attempt(function()
        if vim.api.nvim_get_chan_info(channel).id then
          vim.fn.chanclose(channel)
        end
      end)
    end
  )

  if vim.uv.fs_stat(vim.fs.joinpath(fixture.root, "nsm")) then
    attempt(function()
      local command = "use tests/cli/fixtures.nu [stop-test-processes]; stop-test-processes "
        .. vim.json.encode(fixture.root)

      local result = vim
        .system(
          { vim.fn.exepath("nu"), "--no-config-file", "--commands", command },
          { env = fixture.env, text = true, timeout = 30000 }
        )
        :wait()

      assert(result.code == 0, result.stderr)
    end)
  end

  assert(#errors == 0, "Cleanup failed for " .. fixture.root .. ":\n" .. table.concat(errors, "\n"))
  assert(vim.fn.delete(fixture.root, "rf") == 0, "cannot remove " .. fixture.root)
end

--- Select an expected discovery alias in a real server.
---@param alias string Expected native discovery candidate.
function fixtures.select_server(alias)
  local function select(items, _, on_choice)
    assert(vim.list_contains(items, alias), "native :connect did not discover " .. alias)

    on_choice(alias)
  end

  vim.ui.select = select
end

--- Observe UI policy and notifications inside a child.
---@param managed boolean Whether the child owns a discovery alias.
---@param address string|nil Client address override.
---@return nsm.test.Observation observation Recorded UI changes.
function fixtures.observe_ui(managed, address)
  local alias = nil ---@type string|nil

  vim.env.NSM_SESSION = "inherited"

  if managed then
    vim.env.NSM_SESSION = "work"
    alias = vim.fn.serverstart(vim.fs.joinpath(vim.fn.stdpath("run"), "nvim.work"))
    vim.g.nsm_socket = alias
  end

  local observation = { calls = {}, channels = {}, notifications = {} } ---@type nsm.test.Observation

  ---@param text string Message text.
  ---@param level integer|nil Notification severity.
  local function notify(text, level)
    table.insert(observation.notifications, { text = text, level = level })
  end

  local function list_uis()
    return { { chan = 42 } }
  end

  local function channel_info()
    return { addr = address or alias }
  end

  ---@param channel integer UI channel.
  ---@param config vim.api.keyset.chan_set Channel properties.
  local function set_channel(channel, config)
    table.insert(observation.channels, { channel = channel, config = config })
  end

  vim.notify = notify
  vim.api.nvim_list_uis = list_uis
  vim.api.nvim_get_chan_info = channel_info
  vim.api.nvim_chan_set = set_channel

  return observation
end

return fixtures

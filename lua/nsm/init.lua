--- *nsm.nvim*
---
--- Keep one detached Neovim server per project. The picker switches the current
--- UI to a session with `:connect`, so the terminal keeps its window.
--- The UI must support the connect event. Otherwise `:connect` detaches it.
---
--- Installation ~
--- *nsm-installation*
---
--- Install the nsm command with Nix:
--- >sh
---   nix profile install github:phrmendes/nsm
--- <
--- On a supported system without Nix, use the release installer:
--- >sh
---   curl -fsSL https://github.com/phrmendes/nsm/releases/latest/download/install.sh | sh
--- <
--- The installer checks the checksum. It checks the release signature when
--- `ssh-keygen` is available, and warns when it cannot check the signature.
--- It installs the command in `~/.local/bin` by default.
---
--- Install the Neovim plugin with `vim.pack`:
--- >lua
---   vim.pack.add({ 'https://github.com/phrmendes/nsm' })
--- <
--- Without Nix, you can install the CLI when `vim.pack` installs or updates
--- the plugin. Register this autocmd before `vim.pack.add`:
--- >lua
---   vim.api.nvim_create_autocmd('PackChanged', {
---     callback = function(event)
---       if event.data.spec.name ~= 'nsm' or event.data.kind == 'delete' then return end
---       vim.system({ 'sh', vim.fs.joinpath(event.data.path, 'scripts', 'install.sh') })
---     end,
---   })
--- <
---
--- Neovim commands ~
--- *nsm-commands*
---
--- - `:Nsm`: pick a session and switch to it.
--- - `:Nsm last`: switch to the previous session.
--- - `:Nsm new`: start a session for a directory.
--- - `:Nsm kill`: stop a chosen session.
---
--- The plugin also sets `<Plug>(nsm-switch)`, `<Plug>(nsm-last)`,
--- `<Plug>(nsm-kill)`, and `<Plug>(nsm-new)`. The command `:detach` keeps the
--- server running.
---
--- The pickers use `vim.ui.select`, so the picker plugin that you installed
--- shows the rows. The list opens after `nsm pick` ends. The picker command has
--- a 10-second timeout. Environment startup uses the CLI's `start.timeout` instead.
---
--- Only the latest switch request may open a picker or connect. `:Nsm`,
--- `:Nsm new`, `:Nsm last`, and direct `connect()` calls supersede older requests.
--- Cancelling the newer input does not revive an older request. Servers that
--- older requests start keep running, but those requests cannot connect or notify.
---
--- A start that takes more than 100 ms shows the CLI's progress notices, for
--- example `Still loading the environment of <session>…` every 5 seconds.
--- Fast starts stay quiet. A failed start reports its complete stderr once as
--- an error, rather than also streaming diagnostic lines as progress.
---
--- Setup ~
--- *nsm-setup*
---
--- >lua
---   local err = require("nsm").setup({ keymap = "<leader>w", scope = "~/Projects" })
---   if err then return end
--- <
--- Setup returns an error on failure.
---
--- - `keymap`: the key that runs `<Plug>(nsm-switch)`. There is no key by
---   default. Use `false` to remove the key.
--- - `scope`: only list rows under this directory. The variable `NSM_SCOPE`
---   does the same.
---
--- Statusline ~
--- *nsm-statusline*
---
--- `require("nsm").current()` returns the name of the session, or nil outside
--- a session. Show it in the statusline:
---
--- >lua
---   vim.o.statusline = [=[%f %=%{v:lua.require'nsm'.current() is v:null ? '' : v:lua.require'nsm'.current()}]=]
--- <
---
--- Terminal commands ~
--- *nsm-terminal*
---
--- - `nsm attach [name-or-directory]`: create or open a session, or pick one.
--- - `nsm switch`: pick another session.
--- - `nsm last`: return to the previous session. Use `--print` to print its
---   socket and not open it.
--- - `nsm new <name> [path]`: create a named session.
--- - `nsm start <name-or-directory>`: start a session and print its socket.
--- - `nsm list`: print the sessions and their status. Use `--json` for scripts.
--- - `nsm pick`: print the picker rows as JSON.
--- - `nsm kill [name]`: stop a session, or every session with `--all`.
--- - `nsm names`: print the session names, one per line.
--- - `nsm completions <shell>`: print the completion script of `bash`, `zsh`, or
---   `nu`. See |nsm-completion|.
--- - `nsm --version`: print the version.
--- - `nsm a`, `nsm s`, `nsm l`, `nsm n`, `nsm ls`, `nsm k`: short forms.
---
--- Pass `--scope <path>` to `attach`, `switch`, or `kill` to limit the picker
--- to one directory.
---
--- Shell completion ~
--- *nsm-completion*
---
--- The scripts complete the commands, the session names, and directories.
---
--- - bash: add `eval "$(nsm completions bash)"` to `~/.bashrc`.
--- - zsh: add `eval "$(nsm completions zsh)"` to `~/.zshrc`, after `compinit`.
--- - Nushell: run `nsm completions nu | save --force ~/.config/nushell/nsm.nu`,
---   then add `source nsm.nu` to your config.
---
--- Session status ~
--- *nsm-status*
---
--- - `active`: the server listens on its socket. A server that is busy with a
---   long task is still active.
--- - `inactive`: the server does not run. `nsm attach` starts it again.
---
--- `nsm kill` refuses a session with unsaved buffers, and a server that does
--- not answer. Both refusals use exit code 3. Pass `--force` to stop the session
--- anyway. `--force` ends a server that does not answer with a signal.
---
--- Configuration ~
--- *nsm-configuration*
---
--- Create `~/.config/.nsm.nuon`. Every key is optional.
---
--- >
---   {
---     projects: ["~/Projects", "/mnt/external/projects"]
---     icons: { running: "🟢", stored: "⚫", directory: "📁" }
---     restore: { file: "Session.vim" }
---     start: { environment: true, timeout: 300 }
---   }
--- <
---
--- - `projects`: the directories that hold your projects. The picker lists the
---   git repositories up to four levels below them. Omit it for no repositories.
--- - `icons`: the icon of each `source` in |nsm-rows|.
--- - `restore.file`: a Vimscript file, relative to the project, that a new
---   server runs. It runs project code, so enable it only for trusted projects.
--- - `start.environment`: load the environment of the project, see |nsm-environment|.
--- - `start.timeout`: a positive integer of seconds to wait for a server that
---   loads an environment. The default is 300.
---
--- Project roots and icons must be strings. `start.environment` must be a boolean,
--- and `restore.file` must be a string or null. Invalid configuration reports
--- the file and key before startup.
---
--- Environment ~
--- *nsm-environment*
---
--- A server starts inside the environment of its project. With a `.envrc`,
--- `nsm` runs `direnv exec <directory> nvim`. With a `devenv.nix` and no
--- `.envrc`, it runs `devenv shell -- nvim`. Without both files, it runs `nvim`.
---
--- If the environment does not load, `nsm start` fails with the message of the
--- tool and starts no server. For example, run `direnv allow` for a blocked
--- `.envrc`. The output of the start is in `<name>.log`, next to the socket.
--- Set `start.environment` to `false` to start every server without it.
---
--- Picker rows ~
--- *nsm-rows*
---
--- `nsm pick` prints one JSON object per row. The fields are:
---
--- - `label`: the text that the picker shows.
--- - `name`: the session name, or null for a directory.
--- - `path`: the directory.
--- - `source`: where the row comes from.
---
--- The values of `source` are:
---
--- - `running`: a session whose server runs.
--- - `stored`: a session whose server does not run.
--- - `directory`: a git repository below a project root.
--- - `zoxide`: a recent directory that zoxide knows.
---
--- Remote use ~
--- *nsm-remote*
---
--- Neovim 0.13 adds SSH support to `:connect`. On a remote host, install
--- `nsm` with `git`, then run `:Nsm` inside the remote session.
---
--- Requirements ~
--- *nsm-requirements*
---
--- - Linux on x86_64 or macOS 15+ (Apple Silicon or Intel), and Neovim 0.13+
--- - `nsm` on `PATH`: the Nix package and the release file bundle Nushell,
---   `setsid`, and `timeout`
--- - `bash` on `PATH` to start the server
--- - `git` on `PATH` to name a session after its repository root
--- - `zoxide` on `PATH` for recent directories
--- - `direnv` or `devenv` on `PATH` for projects with a `.envrc` or a `devenv.nix`
---
--- Development ~
--- *nsm-development*
---
--- `devenv test` runs the checks and tests. LuaLS checks ordinary Lua files,
--- including tests. It does not check Lua inside child-process strings.
---
--- Troubleshooting ~
--- *nsm-health*
---
--- Run `:checkhealth nsm` to check the command, Neovim, and optional tools.
--- The report shows the resolved CLI path and the result of `nsm --version`.
--- A failed version command reports an error. The check waits at most one second
--- and does not require matching CLI and plugin versions.
--- The check cannot confirm whether the UI supports the connect event.
---
--- A socket path can use at most 103 UTF-8 bytes on macOS or 107 on Linux.
--- If startup reports an oversized path, shorten the session name or `XDG_STATE_HOME`.
--- This check preserves existing files and does not rename stored socket paths.
---
---@tag nsm
---@tag :Nsm
---@tag :Nsm-kill
---@tag :Nsm-new
---@tag :Nsm-last
---@tag <Plug>(nsm-switch)
---@tag <Plug>(nsm-last)
---@tag <Plug>(nsm-kill)
---@tag <Plug>(nsm-new)

---@class nsm.Config
---@field keymap string|false|nil Key that runs `<Plug>(nsm-switch)`. There is no key by default. Use false to remove it.
---@field scope string|nil Only list rows under this directory.

local nsm = {}
local mapped = nil ---@type string|nil
local scope = nil ---@type string|nil
local latest_request = 0

-- Each subcommand is also a function of the plugin.
local subcommands = { "kill", "last", "new" } ---@type string[]

local utils = require("nsm.utils")

local UNSAVED = 3
local PICK_TIMEOUT = 10000

--- Invalidate older switch requests and return the new request identifier.
---@return integer request Latest switch request.
---@private
local function begin_request()
  latest_request = latest_request + 1
  return latest_request
end

--- Check whether a switch request is still current. Other operations have no request.
---@param request integer|nil Switch request identifier, or nil for another operation.
---@return boolean current Whether callbacks may still act.
---@private
local function is_current(request)
  return request == nil or request == latest_request
end

--- Return the name of the row, or its path when it has no session.
---
---@param item table Selected session or directory row.
---@return string target Session name or directory path.
---@private
local function get_target(item)
  if item.name and item.name ~= "" then
    return item.name
  end

  return item.path
end

---@private
---@class nsm.PickOptions
---@field sessions boolean|nil Only list sessions.

--- Ask `vim.ui.select` for a row.
---
---@param items table[] Picker rows to select from.
---@param on_choice fun(item: table) Receives the selected row.
---@param opts nsm.PickOptions Options that control empty-list messages.
---@param request integer|nil Switch request identifier, or nil for another operation.
---@private
local function select_row(items, on_choice, opts, request)
  if #items == 0 then
    local message = opts.sessions and "There are no sessions."
      or "There is nothing to pick. Start a session with `nsm new <name>`."
    return utils.notify(message, vim.log.levels.WARN)
  end

  local item = vim.async.await(function(callback)
    vim.ui.select(items, {
      prompt = "nsm> ",
      format_item = function(value)
        return value.label
      end,
    }, callback)
  end)
  if item and is_current(request) then
    on_choice(item)
  end
end

--- Select a session or directory.
---@param opts nsm.PickOptions Options that control which rows are listed.
---@param on_choice fun(item: table) Receives the selected row.
---@param request integer|nil Switch request identifier, or nil for another operation.
---@private
local function pick(opts, on_choice, request)
  local command = { "nsm", "pick" }
  if opts.sessions then
    table.insert(command, "--sessions")
  end
  if scope and scope ~= "" then
    vim.list_extend(command, { "--scope", scope })
  end

  utils.run(command, function(output)
    if not is_current(request) then
      return
    end
    local ok, items = pcall(vim.json.decode, output, { luanil = { object = true } })
    if not ok or not vim.islist(items) then
      utils.notify("nsm returned invalid picker data", vim.log.levels.ERROR)
      return
    end

    ---@param item table|string|number|boolean|userdata
    local function invalid_item(item)
      return type(item) ~= "table"
        or type(item.label) ~= "string"
        or (item.name ~= nil and type(item.name) ~= "string")
        or ((not item.name or item.name == "") and (type(item.path) ~= "string" or item.path == ""))
    end
    local invalid = vim.iter(items):any(invalid_item)
    if invalid then
      utils.notify("nsm returned invalid picker data", vim.log.levels.ERROR)
      return
    end

    select_row(items, on_choice, opts, request)
  end, function(result)
    if not is_current(request) then
      return
    end
    local message = result.code == 124 and "nsm picker timed out after 10 seconds."
      or utils.get_message(command, result)
    utils.notify(message, vim.log.levels.ERROR)
  end, nil, PICK_TIMEOUT)
end

--- Show CLI progress after 100 ms, and reserve diagnostics for one final error.
---
---@param command string[] Command and arguments that return a server socket.
---@param request integer Latest switch request identifier.
---@private
local function run_and_connect(command, request)
  local done = false
  local visible = false
  local pending = {} ---@type string[]

  vim.async
    .run(
      ---@return nil
      function()
        vim.async.sleep(100)
        if done or not is_current(request) then
          return nil
        end

        visible = true
        ---@param line string
        local function notify_line(line)
          utils.notify(line)
        end
        vim.iter(pending):each(notify_line)
        pending = {}
        return nil
      end
    )
    :detach()
    :raise_on_error()

  utils.run(command, function(socket)
    done = true
    if is_current(request) and socket and socket ~= "" then
      nsm.connect(socket)
    end
  end, function(result)
    done = true
    if is_current(request) then
      utils.notify(utils.get_message(command, result), vim.log.levels.ERROR)
    end
  end, function(line)
    if done or not is_current(request) then
      return
    end
    if
      not (
        vim.startswith(line, "Starting ")
        or vim.startswith(line, "Loading the environment of ")
        or vim.startswith(line, "Still loading the environment of ")
      )
    then
      return
    end
    if visible then
      utils.notify(line)
      return
    end

    table.insert(pending, line)
  end)
end

--- Start a session and connect to it.
---@param target string Session name or directory path.
---@param request integer Latest switch request identifier.
---@private
local function start_and_connect(target, request)
  run_and_connect({ "nsm", "start", target }, request)
end

--- Attach the current UI to the Neovim server at `address`.
---
---@param address string Server socket address.
---@return string|nil error Connection error, or nil on success.
function nsm.connect(address)
  begin_request()
  local ok, err = pcall(function()
    vim.cmd({ cmd = "connect", args = { address } })
  end)
  if not ok then
    err = tostring(err)
    utils.notify(err, vim.log.levels.ERROR)
    return err
  end
end

--- Pick a session, start its server when it does not run, and attach the current UI to it
--- with `:connect`.
---
function nsm.switch()
  local request = begin_request()
  pick({}, function(item)
    start_and_connect(get_target(item), request)
  end, request)
end

--- Pick a session and stop it.
---
--- `nsm kill` refuses a session with unsaved buffers, and a server that does not
--- answer. The plugin then offers a force stop.
---
function nsm.kill()
  pick({ sessions = true }, function(item)
    local target = get_target(item)
    local command = { "nsm", "kill", target }

    utils.run(command, utils.notify, function(result)
      if result.code ~= UNSAVED then
        utils.notify(utils.get_message(command, result), vim.log.levels.ERROR)
        return
      end

      local choice = vim.async.await(function(callback)
        vim.ui.select({ "Force stop", "Cancel" }, { prompt = utils.get_message(command, result) }, callback)
      end)
      if choice == "Force stop" then
        utils.run({ "nsm", "kill", "--force", target }, utils.notify)
      end
    end)
  end)
end

--- Ask for a directory, then start a session for it and attach the current UI.
---
function nsm.new()
  local request = begin_request()
  vim.async
    .run(
      ---@return nil
      function()
        local input = nil ---@type string|nil
        vim.async.await(
          ---@param done fun(success: boolean)
          function(done)
            vim.ui.input({ prompt = "nsm directory> ", default = vim.fn.getcwd(), completion = "dir" }, function(value)
              input = value
              done(true)
            end)
          end
        )
        if not is_current(request) or not input or input == "" then
          return nil
        end

        start_and_connect(vim.fs.normalize(vim.fs.abspath(input)), request)
        return nil
      end
    )
    :raise_on_error()
end

--- Switch the current UI to the session that you opened before the current one.
---
function nsm.last()
  run_and_connect({ "nsm", "last", "--print" }, begin_request())
end

--- Return the name of the session that runs this Neovim, or nil.
---
--- Use it in a statusline. The name comes from `NSM_SESSION`, which `nsm` sets
--- when it starts a server.
---
---@return string|nil name Current session name, or nil outside a session.
function nsm.current()
  local name = vim.env.NSM_SESSION ---@type string|nil
  return name and name ~= "" and name or nil
end

--- Run a `:Nsm` subcommand by name, or switch when the name is empty.
---
---@param name string Subcommand name, or an empty string to switch.
function nsm.command(name)
  if name == "" then
    nsm.switch()
    return
  end
  if vim.list_contains(subcommands, name) then
    nsm[name]()
    return
  end

  utils.notify("Unknown subcommand: " .. name, vim.log.levels.ERROR)
end

--- Return the subcommands of `:Nsm` that start with what you typed.
---
---@param arglead string Prefix typed for the subcommand.
---@return string[] names Subcommands that match the prefix.
function nsm.complete(arglead)
  ---@param name string
  local function matches(name)
    return vim.startswith(name, arglead)
  end
  return vim.iter(subcommands):filter(matches):totable()
end

--- Set the key and the scope of the plugin.
---
--- Leave the defaults alone when `opts` is missing. Pass `keymap = false` to
--- remove the key of the plugin. A key that you own stays.
---
---@param opts nsm.Config|nil Configuration options, or nil to keep current settings.
---@return string|nil error Mapping error, or nil on success.
function nsm.setup(opts)
  if vim.fn.has("nvim-0.13") == 0 then
    return "Neovim 0.13 or newer is required"
  end
  opts = opts or {}

  if opts.scope ~= nil then
    scope = opts.scope
  end

  local keymap = opts.keymap
  if keymap == nil then
    return
  end

  local ok, err = false, nil ---@type boolean, string|nil
  if mapped then
    local mappings
    ok, mappings = pcall(vim.api.nvim_get_keymap, "n")
    if not ok then
      return tostring(mappings)
    end
    ---@param mapping vim.api.keyset.get_keymap
    local function matches(mapping)
      return mapping.lhsraw == mapped
    end
    local previous = vim.iter(mappings):find(matches)
    if previous and previous.rhs == "<Plug>(nsm-switch)" and previous.desc == "Switch session" then
      ok, err = pcall(vim.keymap.del, "n", previous.lhs)
      if not ok then
        return tostring(err)
      end
    end
    mapped = nil
  end

  if keymap then
    local lhs
    ok, lhs = pcall(vim.api.nvim_replace_termcodes, keymap, true, true, true)
    if not ok then
      return tostring(lhs)
    end
    ok, err = pcall(vim.keymap.set, "n", keymap, "<Plug>(nsm-switch)", { desc = "Switch session" })
    if not ok then
      return tostring(err)
    end
    mapped = lhs
  end
end

return nsm

--- *nsm.nvim*
---
--- Keep one detached Neovim server per project. The CLI manages sessions.
--- Native `:connect` switches the current UI between running servers.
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
---       if event.data.spec.name ~= 'nsm' or event.data.kind == 'delete' then
---         return
---       end
---
---       vim.system({ 'sh', vim.fs.joinpath(event.data.path, 'scripts', 'install.sh') })
---     end,
---   })
--- <
---
--- Neovim commands ~
--- *nsm-commands*
---
--- - :connect switches the current UI to a running server.
--- - :detach leaves the server running.
---
--- Native discovery ~
--- *nsm-discovery*
---
--- Start sessions with the CLI before opening :connect. Native discovery is
--- global to the current user and runtime directory. It includes ordinary Neovim
--- servers, not only nsm sessions. It ignores plugin scope and NSM_SCOPE.
---
--- Unresponsive servers, including stopped processes, do not appear. Use nsm list
--- to inspect stored sessions, including servers that listen but do not answer.
--- Native :connect uses vim.ui.select and sorts by Neovim activity, not CLI history.
---
--- A managed server publishes an additional nvim.<session> socket through
--- serverstart(). Long runtime paths can require a hashed session label.
--- The stored primary socket does not change. Native :restart recreates the alias.
--- Discovery follows Neovim's socket-name convention without private API patches.
---
--- Existing servers require a CLI stop/start to acquire the new startup arguments.
--- Native :restart alone cannot add them. Save changes before stopping a session:
--- >sh
---   nsm kill work
---   nsm new work ~/Projects/work
--- <
---
--- Attachment history ~
--- *nsm-history*
---
--- CLI operations and managed UI attachments update attached_at. The plugin
--- captures the time at UIEnter and records it asynchronously. It records
--- already-attached UIs when it initializes. Repeated setup does not duplicate
--- hooks or writes. Older events cannot overwrite newer attachment times.
--- A history failure warns without preventing switching. Recording never creates
--- a session. Native discovery probes do not change attachment history.
--- Use nsm last to open the previous attachment. Native ordering is separate.
---
--- The plugin makes managed UI channels detachable, so switching preserves the
--- old server. It leaves ordinary editors and remote tunnel addresses unchanged.
---
--- Setup ~
--- *nsm-setup*
---
--- >lua
---   local err = require("nsm").setup({ keymap = "<leader>w" })
---
---   if err then
---     return
---   end
--- <
--- Lifecycle hooks initialize automatically. Setup only configures an optional
--- switching key and returns an error if the mapping fails.
---
--- - keymap: the key that runs :connect. There is no key by default.
---   Use false to remove the plugin's key. Setup preserves keys that you replace.
---
--- Alternatively, map the native command yourself:
--- >lua
---   vim.keymap.set("n", "<leader>w", "<Cmd>connect<CR>")
--- <
---
--- Migration ~
--- *nsm-migration*
---
--- The plugin no longer defines commands or Plug mappings. Remove setup.scope.
--- NSM_SCOPE now affects only CLI pickers, which retain scope filtering.
---
--- - Replace :Nsm, switch(), and <Plug>(nsm-switch) with native :connect.
--- - Replace :Nsm new, new(), and <Plug>(nsm-new) with nsm new or nsm start.
--- - Replace :Nsm kill, kill(), and <Plug>(nsm-kill) with nsm kill.
--- - Replace :Nsm last, last(), and <Plug>(nsm-last) with CLI nsm last.
--- - Replace connect(address) with native :connect {address}.
--- - Remove calls to command() and complete().
---
--- The remaining Lua API consists of setup() and current().
---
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
--- - `nsm touch <socket> <timestamp>`: record an attachment in Unix nanoseconds
---   for an existing canonical socket. Older events have no effect.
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
--- `nsm` with `git`, then use native `:connect` inside the remote session.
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

---@class nsm.Config
---@field keymap string|false|nil Key that runs :connect. There is no key by default. Use false to remove it.

local nsm = {}
local utils = require("nsm.utils")

local mapped = nil ---@type string|nil
local initialized = false
local attached = {} ---@type table<integer, boolean>

--- Preserve a managed UI and record its attachment time without blocking it.
---@param channel integer Attached UI channel.
---@private
local function attach_ui(channel)
  local name = vim.env.NSM_SESSION
  local alias = vim.g.nsm_socket
  local socket = vim.v.servername

  if
    attached[channel]
    or not name
    or name == ""
    or type(alias) ~= "string"
    or alias == socket
    or not vim.list_contains(vim.fn.serverlist(), alias)
  then
    return
  end

  local seconds, micros = vim.uv.gettimeofday()
  local timestamp = string.format("%d%06d000", seconds, micros)

  local config = { detach = true } ---@type vim.api.keyset.chan_set

  if vim.api.nvim_get_chan_info(channel).addr == alias then
    config.addr = socket
  end

  vim.api.nvim_chan_set(channel, config)
  attached[channel] = true

  vim.async
    .run(
      ---@return nil
      function()
        local completed = nil ---@type vim.SystemCompleted|nil

        local ok, err = vim.async.pawait(
          ---@param done fun(success: boolean)
          function(done)
            vim.system({ "nsm", "touch", socket, timestamp }, { text = true, timeout = 2000 }, function(result)
              completed = result

              done(true)
            end)
          end
        )

        vim.async.sleep(0)

        if not ok then
          utils.notify("Cannot record attachment: " .. tostring(err), vim.log.levels.WARN)
        else
          local result = assert(completed)

          if result.code ~= 0 then
            local message = vim.trim(result.stderr or "")

            utils.notify(
              "Cannot record attachment: " .. (message ~= "" and message or "nsm touch failed"),
              vim.log.levels.WARN
            )
          end
        end

        return nil
      end
    )
    :detach()
    :raise_on_error()
end

--- Register UI lifecycle hooks once and include already-attached UIs.
---@private
local function init_lifecycle()
  if initialized then
    return
  end

  initialized = true

  local group = vim.api.nvim_create_augroup("nsm", { clear = true })

  vim.api.nvim_create_autocmd("UIEnter", {
    group = group,
    callback = function()
      attach_ui(vim.v.event.chan)
    end,
  })

  vim.api.nvim_create_autocmd("UILeave", {
    group = group,
    callback = function()
      local channel = vim.v.event.chan ---@type integer

      attached[channel] = nil
    end,
  })

  vim.iter(vim.api.nvim_list_uis()):each(
    ---@param ui {chan: integer}
    function(ui)
      attach_ui(ui.chan)
    end
  )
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

--- Initialize UI lifecycle hooks and set the optional switching key.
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

  init_lifecycle()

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

    if previous and previous.rhs == "<Cmd>connect<CR>" and previous.desc == "Switch session" then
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

    ok, err = pcall(vim.keymap.set, "n", keymap, "<Cmd>connect<CR>", { desc = "Switch session" })

    if not ok then
      return tostring(err)
    end

    mapped = lhs
  end
end

return nsm

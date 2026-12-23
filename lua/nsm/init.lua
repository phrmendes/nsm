--- *nsm.nvim*
---
--- Keep one detached Neovim server per project.
---
--- Installation ~
--- *nsm-installation*
---
--- Install the CLI with Nix:
--- >sh
---   nix profile install github:phrmendes/nsm
--- <
--- Or use the release installer on a supported system:
--- >sh
---   curl -fsSL https://github.com/phrmendes/nsm/releases/latest/download/install.sh | sh
--- <
--- The installer checks checksums and uses `ssh-keygen` for release signatures.
--- It warns if signature verification is unavailable. The default destination
--- is `~/.local/bin`. Add it to `PATH`.
---
--- Install the Neovim plugin with `vim.pack`:
--- >lua
---   vim.pack.add({ 'https://github.com/phrmendes/nsm' })
--- <
---
--- Neovim commands ~
--- *nsm-commands*
---
--- - `:connect`: select a running server and switch the current UI to it.
--- - `:detach`: disconnect the UI without stopping the server.
---
--- Switching preserves managed servers and their buffers.
---
--- Native discovery ~
--- *nsm-discovery*
---
--- Discovery lists responsive Neovim servers in the current user's runtime
--- directory, including servers outside nsm. It ignores CLI scope filters and
--- sorts by Neovim activity.
---
--- Attachment history ~
--- *nsm-history*
---
--- CLI operations and UI attachments record session history.
--- `nsm last` opens the previous session.
---
--- Keymaps ~
--- *nsm-keymaps*
---
--- Define an optional native keymap:
--- >lua
---   vim.keymap.set("n", "<leader>w", "<Cmd>connect<CR>")
--- <
---
--- Statusline ~
--- *nsm-statusline*
---
--- Use |nsm.current()| in a statusline:
--- >lua
---   vim.o.statusline = [=[%f %=%{v:lua.require'nsm'.current() is v:null ? '' : v:lua.require'nsm'.current()}]=]
--- <
---
--- Terminal commands ~
--- *nsm-terminal*
---
--- - `nsm attach [name-or-directory]`: create or open a session, or pick one.
--- - `nsm switch`: pick another session.
--- - `nsm last`: open the previous session. `--print` prints its socket instead.
--- - `nsm new <name> [path]`: create a named session.
--- - `nsm start <name-or-directory>`: start a server and print its socket.
--- - `nsm list`: print sessions and status. `--json` produces JSON for scripts.
--- - `nsm pick`: print picker rows as JSON. See |nsm-rows|.
--- - `nsm kill [name]`: stop a session, or every session with `--all`.
--- - `nsm touch <socket> <timestamp>`: record an existing socket's attachment time
---   in Unix nanoseconds.
--- - `nsm names`: print session names, one per line.
--- - `nsm completions <shell>`: print a completion script. See |nsm-completion|.
--- - `nsm --version`: print the version.
--- - `nsm a`, `nsm s`, `nsm l`, `nsm n`, `nsm ls`, `nsm k`: short forms.
---
--- `--scope <path>` limits the `attach`, `switch`, and `kill` pickers.
--- `NSM_SCOPE` supplies their default scope.
---
--- Shell completion ~
--- *nsm-completion*
---
--- - bash: add `eval "$(nsm completions bash)"` to `~/.bashrc`.
--- - zsh: add `eval "$(nsm completions zsh)"` to `~/.zshrc`, after `compinit`.
--- - Nushell: run `nsm completions nu | save --force ~/.config/nushell/nsm.nu`,
---   then add `source nsm.nu` to your config.
---
--- Session status ~
--- *nsm-status*
---
--- - `active`: the server listens, even if it is busy and cannot answer.
--- - `inactive`: the server does not run. `nsm attach` starts it again.
---
--- `nsm kill` refuses unsaved buffers and unresponsive servers with exit code 3.
--- Use `--force` to stop them anyway, including with signals when necessary.
---
--- Configuration ~
--- *nsm-configuration*
---
--- Create `~/.config/.nsm.nuon`, or `$XDG_CONFIG_HOME/.nsm.nuon` when set.
--- Every key is optional:
--- >
---   {
---     projects: ["~/Projects", "/mnt/external/projects"]
---     icons: { running: "🟢", stored: "⚫", directory: "📁" }
---     restore: { file: "Session.vim" }
---     start: { environment: true, timeout: 300 }
---   }
--- <
---
--- - `projects`: string paths to roots. CLI pickers discover git repositories
---   up to four levels below them.
--- - `icons`: string icons for the sources in |nsm-rows|.
--- - `restore.file`: a Vimscript file to load, relative to the project, or null.
---   It runs project code. Enable it only for trusted projects.
--- - `start.environment`: a boolean, default true. Set false to skip
---   |nsm-environment| loading.
--- - `start.timeout`: a positive integer of seconds for environment startup,
---   default 300.
---
--- Invalid configuration reports the file and key before startup.
---
--- Project environments ~
--- *nsm-environment*
---
--- With `.envrc`, nsm runs `direnv exec <directory> nvim`. With `devenv.nix` and
--- no `.envrc`, it runs `devenv shell -- nvim`. Otherwise, it runs `nvim` directly.
---
--- Loader failures stop startup and include the tool's diagnostics. Run
--- `direnv allow` for a blocked `.envrc`. Startup logs are in `<name>.log`,
--- next to the canonical socket.
---
--- Picker rows ~
--- *nsm-rows*
---
--- `nsm pick` returns JSON rows with these fields:
---
--- - `label`: display text.
--- - `name`: session name, or null for a directory.
--- - `path`: project directory.
--- - `source`: `running`, `stored`, `directory`, or `zoxide`.
---
--- `running` and `stored` identify sessions with and without running servers.
--- `directory` identifies a git repository under a configured root.
--- `zoxide` identifies a recent directory.
---
--- Remote use ~
--- *nsm-remote*
---
--- Use native |remote-ssh| for SSH connections. Install nsm and git on the remote
--- host.
---
--- Requirements ~
--- *nsm-requirements*
---
--- - Linux x86_64 or macOS 15+ on Apple Silicon or Intel.
--- - Neovim 0.13+ and a UI that supports the connect event. Otherwise, `:connect`
---   detaches the UI.
--- - nsm and bash on `PATH`. Nix and release packages include Nushell, `setsid`,
---   and `timeout`.
--- - git for repository-based session names.
--- - zoxide for recent directories.
--- - direnv or devenv for projects that use their environment files.
---
--- Development ~
--- *nsm-development*
---
--- `devenv test` runs tests and checks.
---
--- Troubleshooting ~
--- *nsm-health*
---
--- Run `:checkhealth nsm` for dependency, CLI path, and version diagnostics.
--- It cannot verify UI support for the connect event.
---
--- Socket paths allow at most 103 UTF-8 bytes on macOS or 107 on Linux.
--- Shorten the session name or `XDG_STATE_HOME` when the canonical path is too long.
---
---@tag nsm

local nsm = {}
local utils = require("nsm.utils")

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

--- Return the session name from NSM_SESSION, or nil outside a session.
---@return string|nil name
function nsm.current()
  local name = vim.env.NSM_SESSION ---@type string|nil

  return name and name ~= "" and name or nil
end

if vim.fn.has("nvim-0.13") == 0 then
  error("Neovim 0.13 or newer is required")
end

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

return nsm

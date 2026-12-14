# Neovim Server Manager

`nsm` keeps a detached Neovim server per project and switches the current UI between sessions.

## Installation

Install the nsm command with Nix:

```sh
nix profile install github:phrmendes/nsm
```

On Linux x86_64 or macOS 15 and newer, you can instead use the release installer:

```sh
curl -fsSL https://github.com/phrmendes/nsm/releases/latest/download/install.sh | sh
```

The installer checks the checksum. It checks the release signature when `ssh-keygen` is available.

Install the Neovim plugin with [vim.pack](https://neovim.io/doc/user/usr_05.html#vim.pack) on Neovim 0.13 or newer:

```lua
vim.pack.add({ "https://github.com/phrmendes/nsm" })
```

Neovim 0.13 reads the `pkg.json` manifest. `vim.pack` does not install dependencies automatically.

To install the release CLI when `vim.pack` installs or updates the plugin, register this hook before `vim.pack.add`:

```lua
vim.api.nvim_create_autocmd("PackChanged", {
  callback = function(ev)
    if ev.data.spec.name ~= "nsm" or ev.data.kind == "delete" then
      return
    end

    vim.system({ "sh", vim.fs.joinpath(ev.data.path, "scripts", "install.sh") })
  end,
})

vim.pack.add({ "https://github.com/phrmendes/nsm" })
```

The hook installs the latest release asynchronously. It does not run when the plugin is already installed. Run the installer above or update the plugin in that case. Add `~/.local/bin` to `PATH` unless you set `NSM_INSTALL_DIR`.

The UI must support Neovim's connect event. Otherwise `:connect` detaches it.

## Setup

```lua
require("nsm").setup({ keymap = "<leader>w" })
```

Use native `:connect` to select a running server. The plugin initializes automatically. Run `:checkhealth nsm` to check the installation.

For configuration, session commands, and remote use, see [`:help nsm`](doc/nsm.txt).

## Configuration

Create `~/.config/.nsm.nuon`, or `$XDG_CONFIG_HOME/.nsm.nuon` when `XDG_CONFIG_HOME` is set. All fields are optional.

```nuon
{
  projects: ["~/Projects"],
  restore: { file: "Session.vim" },
  start: { environment: true }
}
```

## Project environments

If a project has `.envrc`, nsm starts Neovim with `direnv exec`. If it has `devenv.nix` but no `.envrc`, nsm uses `devenv shell`. If neither file exists, nsm starts Neovim directly. Run `direnv allow` if direnv blocks the project. Set `start.environment` to `false` in `.nsm.nuon` to disable environment loading.

## Session files

Use `:mksession` to create a Neovim session file such as `Session.vim`. Set `restore.file` to `Session.vim` in `.nsm.nuon` to load it when `nsm` starts a server. Relative paths resolve from the project directory. `nsm` does not save Session files automatically. Only load Session files from trusted projects.

## License

Apache-2.0. See [LICENSE](LICENSE).

# Neovim Server Manager

`nsm` keeps one detached Neovim server per project. Use the CLI to manage sessions and native `:connect` to switch between running servers.

Requires Neovim 0.13+ and a UI that supports Neovim's `connect` event. Otherwise, `:connect` detaches the UI.

## Demo

![nsm session switching demo](doc/demo.gif)

## Installation

Install the CLI with Nix:

```sh
nix profile install github:phrmendes/nsm
```

Alternatively, use the release installer on Linux x86_64 or macOS 15+ (Apple Silicon or Intel):

```sh
curl -fsSL https://github.com/phrmendes/nsm/releases/latest/download/install.sh | sh
```

The installer checks checksums and, with `ssh-keygen`, release signatures. Add `~/.local/bin` to `PATH`.

Install the Neovim plugin with `vim.pack`. No setup is necessary.

```lua
vim.pack.add({ "https://github.com/phrmendes/nsm" })
```

## Usage

```sh
nsm start ~/Projects/work  # Start a detached server
nsm attach work           # Open a terminal UI
nsm list                  # List sessions and their status
nsm kill work             # Stop a session, with unsaved-buffer protection
```

Inside Neovim, use `:connect` to select a running server and `:detach` to leave the server running.

Run `:checkhealth nsm` to check the installation. See [`:help nsm`](doc/nsm.txt) for configuration, commands, migration, and troubleshooting.

## License

Apache-2.0. See [LICENSE](LICENSE).

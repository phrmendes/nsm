## v3.0.0 (2026-12-23)

### Features

- remove setup and enforce the current store format ([6d5f8e5](https://github.com/phrmendes/nsm/commit/6d5f8e50ec8a2f02bf867d4c2c9d75b563fa720c))

### Fixes

- **ci**: disable Git hooks in the CI profile ([7e96940](https://github.com/phrmendes/nsm/commit/7e969400822a5aec839a1cb64d516b7333dd8374))

### BREAKING CHANGE

- remove setup() and require database format 1 and Neovim 0.13 or newer. ([6d5f8e5](https://github.com/phrmendes/nsm/commit/6d5f8e50ec8a2f02bf867d4c2c9d75b563fa720c))

## v2.0.0 (2026-12-14)

### Features

- **plugin**: delegate switching to native connect ([7e87109](https://github.com/phrmendes/nsm/commit/7e871091f1de42cffd577d28ed808242568e37b6))
- **cli**: record attachments by socket ([1b61d93](https://github.com/phrmendes/nsm/commit/1b61d93b7d639e475756f358373e9780eed163a2))
- **cli**: advertise sessions to native connect ([1f724b5](https://github.com/phrmendes/nsm/commit/1f724b53f380e17803ae393586b7fbb4ed46dd83))

### Refactoring

- **bundler**: rename and simplify the Go component ([bb50052](https://github.com/phrmendes/nsm/commit/bb500526fa93fdf7e8626ddebf8c9f6bd3b1a7d4))

### BREAKING CHANGE

- Replace :Nsm, switch(), connect(), new(), kill(), last(), and Plug mappings with native :connect and CLI commands. Remove setup.scope and plugin scope filtering. ([7e87109](https://github.com/phrmendes/nsm/commit/7e871091f1de42cffd577d28ed808242568e37b6))

## v1.4.0 (2026-12-13)

### Features

- migrate to Neovim 0.13 ([867febe](https://github.com/phrmendes/nsm/commit/867febe93a2938725f89834ddce7626b188401e4))

## v1.3.5 (2026-12-08)

### Fixes

- **plugin**: protect async switches and report health ([368061f](https://github.com/phrmendes/nsm/commit/368061f8be2fd90ece13dd74ad01b5913bdc5052))
- **cli**: harden session workflows and configuration ([0a83b90](https://github.com/phrmendes/nsm/commit/0a83b90960434d6f1e1355d59ec141b6d68d7bcd))
- **launcher**: reject symlinks in release bundles ([0d3d39b](https://github.com/phrmendes/nsm/commit/0d3d39babc67be154fe44a207692d1a7dc0744d7))

## v1.3.4 (2026-12-01)

### Fixes

- export valid Nix packages and enforce strict Lua checks ([10dd432](https://github.com/phrmendes/nsm/commit/10dd43243f5ad328916dc10560b9bc34a08dbc17))

## v1.3.3 (2026-11-29)

### Fixes

- **cli**: enforce polling deadlines ([ac949d2](https://github.com/phrmendes/nsm/commit/ac949d29ee680ff6833e98537f77be1e762684a2))
- **cli**: correct the macOS socket probe ([b29c08b](https://github.com/phrmendes/nsm/commit/b29c08b2722d5678ba07f379d36766dc4a958d93))
- **ci**: remove signing keys after failures ([5ca157a](https://github.com/phrmendes/nsm/commit/5ca157a4081df39a685594bec23a1b6d92d3bc5a))
- **plugin**: preserve mappings and report errors ([ab78ea6](https://github.com/phrmendes/nsm/commit/ab78ea66c86940fe95db384c4f47a77fd829f512))
- **launcher**: make cache updates safe ([26910f7](https://github.com/phrmendes/nsm/commit/26910f7143ce1da50e82a920d20d4e91a9bf6309))
- **cli**: protect session workflows ([d99cf7d](https://github.com/phrmendes/nsm/commit/d99cf7d7f2c7077da8680a68e93d7af9673b0697))

## v1.3.2 (2026-11-19)

### Refactoring

- **cli**: print only the version from the main command ([4c3db38](https://github.com/phrmendes/nsm/commit/4c3db386273e35a780f7fcae53b16a2ace3a9acd))

## v1.3.1 (2026-11-19)

### Fixes

- **cli**: wake a stopped server before the forced kill ([e6fa6f3](https://github.com/phrmendes/nsm/commit/e6fa6f34d2f4b175183cf8ac15fb12be102bc76b))

## v1.3.0 (2026-11-19)

### Features

- ship one Go launcher for every platform ([1f428f0](https://github.com/phrmendes/nsm/commit/1f428f0f09e9fb0e278e725a214c0616000d3620))
- **cli**: support macOS ([8325f9d](https://github.com/phrmendes/nsm/commit/8325f9d148ed47c9fce4e2db240628aea389dadf))

### Fixes

- **cli**: detect a live server on macOS with a connection ([6b8ba5d](https://github.com/phrmendes/nsm/commit/6b8ba5d04da562e6eba48d0fe16c979b92779689))

### Refactoring

- **launcher**: document the functions and drop the Go tests ([627d846](https://github.com/phrmendes/nsm/commit/627d8469242a4b84cb3f115433616403b5abe3af))
- **cli**: replace fzf with the built-in fuzzy list ([6dc28ad](https://github.com/phrmendes/nsm/commit/6dc28ad9da430f913ce34897b6e4da3b4d59d35f))

## v1.2.1 (2026-11-18)

### Fixes

- **cli**: stop waiting when the environment launcher fails

## v1.2.0 (2026-11-18)

### Features

- **plugin**: show the progress of a slow start
- **cli**: start each server inside the direnv or devenv environment

### Refactoring

- **cli**: remove comments from the aliases and a blank line from the picker

## v1.1.3 (2026-11-18)

### Refactoring

- **cli**: stream the picker sources with each --flatten

## v1.1.2 (2026-11-18)

### Fixes

- **install**: print one note for a missing FUSE tool

### Refactoring

- **plugin**: use only vim.ui.select and move the helpers to utils

### Performance

- **cli**: stream the picker rows and skip the server probe

## v1.1.1 (2026-11-17)

### Fixes

- run nsm in servers that the AppImage starts

## v1.1.0 (2026-11-17)

### Features

- add last, current, list --json, version, and completions

### Refactoring

- remove comments that repeat names

## v1.0.1 (2026-11-17)

### Refactoring

- **cli**: show active and inactive sessions

### Performance

- stop waiting on servers that do not answer

## v1.0.0 (2026-11-17)

### Features

- release the first stable version

## v0.2.0 (2026-11-17)

### Features

- **plugin**: add the commands `:Nsm kill` and `:Nsm new`
- **cli**: show the project path of each session and skip busy servers
- **plugin**: connect to SSH hosts from the picker
- **plugin**: check the runtime and add a picker scope
- **nvim**: switch sessions with `vim.ui.select`
- **cli**: replace the kitty tabs with an fzf picker
- **cli**: print failures and warnings in colour
- **cli**: add `-f` as the short flag of `kill --force`
- **cli**: configure the picker and restore session files
- **cli**: replace `connect` with `attach` and add scoped picking
- add Neovim Server Manager

### Fixes

- **install**: warn when the system blocks user namespaces
- **install**: warn when `fusermount` is missing
- **ci**: allow unprivileged user namespaces
- **cli**: reject an answer that is not a number
- **cli**: tell a busy server from a stopped server
- **cli**: harden the fzf picker
- **cli**: ignore a missing `zoxide`
- **nix**: follow the Commitizen version
- **nix**: name the packaged script `nsm`

### Refactoring

- **cli**: list SSH hosts and split the store module
- **plugin**: start sessions asynchronously

### Performance

- **cli**: start the kill client with `--clean`

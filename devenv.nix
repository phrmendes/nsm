{ pkgs, inputs, ... }:

let
  neovim = inputs.neovim-nightly.packages.${pkgs.stdenv.hostPlatform.system}.default;
in
{
  env = {
    NU_LIB_DIRS = toString ./cli;
    MINI_NVIM = "${pkgs.vimPlugins.mini-nvim}";
    NVIM_RUNTIME = "${neovim}/share/nvim/runtime";
    LLS_CHECK_LEVEL = "Hint";
    LLS_LOG_PATH = "~/.cache/nsm/luals/log";
    LLS_META_PATH = "~/.cache/nsm/luals/meta";
  };

  languages.go.enable = true;

  languages.lua = {
    enable = true;
    package = pkgs.luajit;
    lsp.package = pkgs.lua-language-server;
  };

  packages = with pkgs; [
    neovim
    nushell
    util-linux
  ];

  enterTest = "nu scripts/test.nu";

  git-hooks.hooks = {
    nufmt.enable = true;
    stylua.enable = true;
    selene.enable = true;
    luals = {
      enable = true;
      name = "luals";
      entry = "${pkgs.lua-language-server}/bin/lua-language-server --check=.";
      language = "system";
      always_run = true;
      pass_filenames = false;
    };
    gofmt.enable = true;
    commitizen = {
      enable = true;
      name = "commitizen";
      entry = "${pkgs.commitizen}/bin/cz check --commit-msg-file";
      language = "system";
      stages = [ "commit-msg" ];
    };
    nu-lint.enable = true;
    shellcheck = {
      enable = true;
      excludes = [ "^\\.envrc$" ];
    };
    docs = {
      enable = true;
      name = "docs";
      entry = "${neovim}/bin/nvim --headless --noplugin -u ./scripts/init.lua -c 'lua MiniDoc.generate({ \"lua/nsm/init.lua\" }, \"doc/nsm.txt\")' -c 'qa!'";
      files = "^lua/";
      pass_filenames = false;
      language = "system";
    };
  };
}

{ pkgs, ... }:
{
  env = {
    NU_LIB_DIRS = toString ./cli;
    MINI_NVIM = "${pkgs.vimPlugins.mini-nvim}";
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
      entry = "${pkgs.neovim}/bin/nvim --headless --noplugin -u ./scripts/init.lua -c 'lua MiniDoc.generate({ \"lua/nsm/init.lua\" }, \"doc/nsm.txt\")' -c 'qa!'";
      files = "^lua/";
      pass_filenames = false;
      language = "system";
    };
  };
}

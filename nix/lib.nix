{
  pkgs,
  root,
  neovim,
}:

let
  inherit (pkgs) lib;

  version = (fromTOML (builtins.readFile (root + "/.cz.toml"))).tool.commitizen.version;
  vimUtils = pkgs.vimUtils.override {
    neovim-unwrapped = neovim;
    callPackage = pkgs.lib.callPackageWith (pkgs // { neovim-unwrapped = neovim; });
  };
in
{
  packages = {
    nsm = pkgs.writeTextFile {
      name = "nsm";
      destination = "/bin/nsm";
      executable = true;
      meta.license = lib.licenses.asl20;
      meta.mainProgram = "nsm";
      text =
        let
          binPath =
            with pkgs;
            lib.makeBinPath [
              util-linuxMinimal
              coreutils
            ];
        in
        ''
          #!${pkgs.coreutils}/bin/env -S NU_LIB_DIRS=${root}/cli ${lib.getExe pkgs.nushell} --no-config-file
          ${builtins.readFile (root + "/cli/main.nu")}

          $env.PATH = ($env.PATH | prepend [${
            lib.concatMapStrings (path: " \"${path}\"") (lib.splitString ":" binPath)
          }])
        '';
    };

    neovimPlugin = vimUtils.buildVimPlugin {
      pname = "nsm.nvim";
      inherit version;
      src = root;
      meta.license = lib.licenses.asl20;
    };
  };
}

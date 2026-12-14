{
  description = "Native Linux host for libfpv in BeamNG.drive";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      systems = [ "x86_64-linux" ];
      each = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      packages = each (pkgs: {
        libfpv = pkgs.callPackage ./nix/libfpv.nix { };
        host = pkgs.callPackage ./nix/host.nix {
          inherit (self.packages.${pkgs.stdenv.hostPlatform.system}) libfpv;
        };
        mod = pkgs.callPackage ./nix/mod.nix { };
        default = self.packages.${pkgs.stdenv.hostPlatform.system}.host;
      });

      devShells = each (pkgs: {
        default = pkgs.mkShell {
          packages = with pkgs; [
            alsa-lib
            cmake
            ninja
            pkg-config
            git
            gdb
            luajit
            zip
            unzip
          ];

          inputsFrom = [ self.packages.${pkgs.stdenv.hostPlatform.system}.libfpv ];

          shellHook = ''
            export LIBFPV_PREFIX=${self.packages.${pkgs.stdenv.hostPlatform.system}.libfpv}
            export CPATH="$LIBFPV_PREFIX/include''${CPATH:+:$CPATH}"
            export LIBRARY_PATH="$LIBFPV_PREFIX/lib''${LIBRARY_PATH:+:$LIBRARY_PATH}"
            export LD_LIBRARY_PATH="$LIBFPV_PREFIX/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
            export LIBFPV_SERVER="$LIBFPV_PREFIX/lib/libfpv-server"
            export LIBFPV_FONT_DIR="$LIBFPV_PREFIX/lib/libfpv-fonts"
            export LIBFPV_SHIPPED_PRESET_DIR="$LIBFPV_PREFIX/lib/libfpv-presets"
          '';
        };
      });

      formatter = each (pkgs: pkgs.nixfmt);

      checks = each (pkgs: {
        contract = pkgs.callPackage ./nix/contract.nix {
          inherit (self.packages.${pkgs.stdenv.hostPlatform.system}) libfpv;
          src = self;
        };
        host = self.packages.${pkgs.stdenv.hostPlatform.system}.host;
        mod = self.packages.${pkgs.stdenv.hostPlatform.system}.mod;
      });
    };
}

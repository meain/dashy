{
  description = "dashy: native macOS app for running many Claude Code agents over ACP";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs = { self, nixpkgs }:
    let
      systems = [ "aarch64-darwin" "x86_64-darwin" ];
      forAll = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in {
      devShells = forAll (pkgs: {
        # Swift comes from the system toolchain (Xcode / CommandLineTools); nix provides the rest.
        default = pkgs.mkShellNoCC {
          packages = [ pkgs.nodejs_24 pkgs.jujutsu pkgs.git pkgs.entr pkgs.fd ];
          shellHook = ''
            export DASHY_ADAPTER_VERSION=0.94.0
          '';
        };
      });
    };
}

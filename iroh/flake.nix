{
  description = "dashy-iroh: Rust toolchain with the Android target for the phone build";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    rust-overlay = {
      url = "github:oxalica/rust-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, rust-overlay, flake-utils }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = import nixpkgs { inherit system; overlays = [ rust-overlay.overlays.default ]; };
        rust = pkgs.rust-bin.stable.latest.minimal.override {
          targets = [ "aarch64-linux-android" ];
        };
      in
      {
        # Android NDK itself is managed outside nix, next to the SDK (see scripts/build-iroh-android.sh).
        devShells.default = pkgs.mkShell { packages = [ rust ]; };
      });
}

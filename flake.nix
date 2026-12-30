{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = {
    self,
    nixpkgs,
    flake-utils,
  }:
    flake-utils.lib.eachDefaultSystem (system: let
      pkgs = import nixpkgs {inherit system;};
      # Mull expects a single LLVM prefix, nixpkgs splits it into several outputs.
      llvmPrefix = version:
        pkgs.symlinkJoin {
          name = "mull-llvm-${version}";
          paths = with pkgs."llvmPackages_${version}"; [
            clang
            llvm
            llvm.dev
            llvm.lib
            libclang.dev
            libclang.lib
          ];
          # What a program needs to load these libraries on a system with another glibc.
          postBuild = pkgs.lib.optionalString pkgs.stdenv.hostPlatform.isLinux ''
            mkdir $out/runtime
            ln -s ${pkgs.stdenv.cc.bintools.dynamicLinker} $out/runtime/loader
            ln -s ${pkgs.stdenv.cc.cc.lib}/lib $out/runtime/lib
          '';
        };
    in {
      # Built by third_party/llvm/llvm_repository.bzl: llvm-21, llvm-22, ...
      packages = pkgs.lib.mapAttrs' (name: _: let
        version = pkgs.lib.removePrefix "llvmPackages_" name;
      in
        pkgs.lib.nameValuePair "llvm-${version}" (llvmPrefix version))
      (pkgs.lib.filterAttrs (name: _: builtins.match "llvmPackages_[0-9]+" name != null) pkgs);

      devShells.default = pkgs.mkShellNoCC {
        packages = with pkgs;
          [
            bazelisk
            bazel-buildtools
          ]
          ++ lib.optional stdenv.hostPlatform.isLinux lld;

        # Bazel uses lld if it is in the PATH, but runs the linker with another PATH.
        BAZEL_LINKOPTS = pkgs.lib.optionalString pkgs.stdenv.hostPlatform.isLinux "-B${pkgs.lld}/bin";

        # Bazel's toolchain needs the Xcode SDK: the one from nixpkgs has no libc++ headers.
        shellHook = "unset SDKROOT DEVELOPER_DIR MACOSX_DEPLOYMENT_TARGET";
      };
    });
}

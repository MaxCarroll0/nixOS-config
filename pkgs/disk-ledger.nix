# Rust disk ledger daemon and collector.

{
  lib,
  rustPlatform,
  git,
  direnv,
}:

let
  root = ../modules/nixos/disk-ledger;
in
rustPlatform.buildRustPackage {
  pname = "disk-ledger";
  version = "0.1.0";
  src = lib.fileset.toSource {
    inherit root;
    fileset = lib.fileset.unions [
      (root + "/Cargo.toml")
      (root + "/Cargo.lock")
      (root + "/src")
    ];
  };
  cargoLock.lockFile = root + "/Cargo.lock";
  nativeCheckInputs = [
    git
    direnv
  ];
  meta.mainProgram = "disk-ledger";
}

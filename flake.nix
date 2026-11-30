{
  description = "agent-playbook tools: the playbook-guard PreToolUse hook";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      packages = forAllSystems (
        pkgs:
        let
          playbook-guard = pkgs.rustPlatform.buildRustPackage {
            pname = "playbook-guard";
            version = "0.1.0";
            src = ./guard;
            cargoLock.lockFile = ./guard/Cargo.lock;
            meta = {
              description = "PreToolUse guard: spawn allowlist and per-role tool deny lists";
              mainProgram = "playbook-guard";
              license = pkgs.lib.licenses.asl20;
            };
          };
        in
        {
          inherit playbook-guard;
          default = playbook-guard;
        }
      );

      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          packages = [
            pkgs.cargo
            pkgs.rustc
            pkgs.clippy
            pkgs.rustfmt
          ];
        };
      });
    };
}

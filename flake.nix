{
  description = "Offline autocorrect plugin for Helix (steelix): hunspell-gated candidate cycling + opt-in space fix";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    systems.url = "github:nix-systems/default";
  };

  outputs =
    {
      self,
      nixpkgs,
      systems,
      ...
    }:
    let
      forAllSystems = f: nixpkgs.lib.genAttrs (import systems) (
        system: f (import nixpkgs { inherit system; })
      );
    in
    {
      packages = forAllSystems (
        pkgs: {
          default = pkgs.callPackage ./nix/plugin.nix { };
          plugin = pkgs.callPackage ./nix/plugin.nix { };
          run-command = pkgs.callPackage ./nix/run-command.nix { };
        }
      );

      homeManagerModules.default = import ./nix/home-manager.nix;

      formatter = forAllSystems (pkgs: pkgs.nixfmt-tree);
    };
}

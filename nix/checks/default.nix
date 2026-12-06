{ inputs, ... }:
{
  perSystem =
    { pkgs, system, ... }:
    {
      checks = {
        ci-module = pkgs.callPackage ./ci-module.nix {
          inherit (inputs) flake-parts hercules-ci-effects systems;
          inherit system;
        };
      };
    };
}

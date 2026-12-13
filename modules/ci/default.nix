{ hercules-ci-effects }:
{
  config,
  lib,
  inputs,
  flake-parts-lib,
  withSystem,
  ...
}:
let
  inherit (lib) mkOption types;
  cfg = config.ci;
  forCiSystems = lib.genAttrs config.flake.herculesCI.ciSystems;

  nameList = mkOption {
    type = types.listOf types.str;
    default = [ ];
  };

  outputs = type: system: removeAttrs (config.flake.${type}.${system} or { }) cfg.exclude.${type};

  # Names missing on a system are skipped.
  pick = attrs: wanted: lib.filterAttrs (name: _: builtins.elem name wanted) attrs;

  # Hercules gives the repository name only to a `herculesCI` function; these names stand in.
  minuteSeed = {
    inputs = lib.attrNames inputs;
  }
  // lib.genAttrs [ "checks" "packages" "devShells" ] (
    type: forCiSystems (system: lib.attrNames (outputs type system))
  );
  hashedMinute = lib.mod (lib.fromHexString (
    builtins.substring 0 8 (builtins.hashString "sha256" (builtins.toJSON minuteSeed))
  )) 60;

  job =
    select:
    lib.genAttrs [ "checks" "packages" ] (
      type: forCiSystems (system: select (outputs type system) cfg.nightly.${type})
    );

  # Scheduled jobs run on the default branch only, the one branch the agent
  # hands the `attic` secret to.
  atticPush = forCiSystems (
    system:
    withSystem system (
      { pkgs, ... }:
      let
        # A shell doesn't reference its inputs; its inputDerivation's closure does.
        shells = map (shell: shell.inputDerivation) (lib.attrValues (outputs "devShells" system));
        paths =
          lib.concatMap (type: lib.attrValues (outputs type system)) [
            "checks"
            "packages"
          ]
          ++ shells;
      in
      {
        attic-push = (hercules-ci-effects.lib.withPkgs pkgs).mkEffect {
          secretsMap.attic = "attic";
          inputs = [ pkgs.attic-client ];
          effectScript = ''
            attic login thecluster "$(readSecretString attic .endpoint)" "$(readSecretString attic .token)"
            attic push "thecluster:$(readSecretString attic .cache)" ${lib.escapeShellArgs paths}
          '';
        };
      }
    )
  );
in
{
  options = {
    # nix-systems also sets herculesCI.ciSystems.
    flake = mkOption {
      type = types.submoduleWith {
        modules = [
          {
            options.herculesCI = mkOption {
              type = types.lazyAttrsOf types.raw;
              default = { };
              description = "The `herculesCI` flake output, read by Hercules CI.";
            };
          }
        ];
      };
    };

    ci = {
      # Hercules gives a flake with no `herculesCI` output a default job.
      hercules.enable = mkOption {
        type = types.bool;
        default = true;
        description = "Whether Hercules CI gets jobs. Turn it off in a private repo, which Hercules charges for.";
      };

      exclude = {
        checks = nameList // {
          description = "Checks built by no job.";
        };
        packages = nameList // {
          description = "Packages built by no job, such as one broken upstream. Name its tracking issue in a comment.";
        };
        devShells = nameList // {
          description = "devShells built by no job.";
        };
      };

      attic.enable = mkOption {
        type = types.bool;
        default = true;
        description = "Whether the nightly effect pushes every check, package and devShell to attic.";
      };

      nightly = {
        checks = nameList // {
          description = "Checks moved from `onPush.default` to the nightly job.";
        };
        packages = nameList // {
          description = "Packages moved from `onPush.default` to the nightly job.";
        };
        minute = mkOption {
          type = types.ints.between 0 59;
          default = hashedMinute;
          defaultText = lib.literalMD "a hash of the flake's input and output names";
          description = "Minute of the 04:00 UTC hour the nightly job starts at. The default spreads repos across the hour, and moves when an input or output is added or removed.";
        };
      };
    };

    perSystem = flake-parts-lib.mkPerSystemOption {
      options.ci.fixup = {
        steps = mkOption {
          type = types.listOf types.str;
          default = [ ];
          example = [ "nix develop --command gomod2nix" ];
          description = "Commands `apps.renovate-fixup` runs in order, from the current directory.";
        };
        runtimeInputs = mkOption {
          type = types.listOf types.package;
          default = [ ];
          description = "Packages on the steps' `PATH`.";
        };
      };
    };
  };

  config = {
    flake.herculesCI = lib.mkMerge [
      { ciSystems = lib.mkDefault [ "x86_64-linux" ]; }
      (lib.mkIf (!cfg.hercules.enable) { onPush = { }; })
      (lib.mkIf cfg.hercules.enable {
        onPush.default.outputs = job removeAttrs;

        onSchedule.nightly = {
          when = {
            hour = [ 4 ];
            inherit (cfg.nightly) minute;
          };
          outputs =
            job pick
            // {
              devShells = forCiSystems (outputs "devShells");
            }
            // lib.optionalAttrs cfg.attic.enable { effects = atticPush; };
        };
      })
    ];

    perSystem =
      { config, pkgs, ... }:
      {
        apps.renovate-fixup = {
          type = "app";
          program = lib.getExe (
            pkgs.writeShellApplication {
              name = "renovate-fixup";
              inherit (config.ci.fixup) runtimeInputs;
              text = lib.concatLines config.ci.fixup.steps;
            }
          );
          meta.description = "Refresh what a Renovate update leaves stale";
        };
      };
  };
}

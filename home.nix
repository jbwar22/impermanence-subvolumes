{ lib, ... }:

let
  inherit (lib)
  mkEnableOption
  mkOption
  typeOf
  types;
in {
  options.environment.impermanence-subvolumes = {
    enable = mkEnableOption "home impermanence-subvolumes";
    paths = mkOption {
      type = with types; listOf (coercedTo str (x:
        if typeOf x == "string" then {
          path = x;
        } else x
      ) (submodule {
        options = {
          path = mkOption {
            type = str;
            description = "path";
          };
          file = mkEnableOption "is the path a file rather than a dir";
          copyFile = mkEnableOption ''
            whether to copy the file instead of binding. updates need to be manually saved to origin.
            only use with files.
          '';
          origin = mkOption {
            type = nullOr str;
            description = "origin of path";
            default = null;
          };
          neededForBoot = mkEnableOption "needed in early stages";
        };
      }));
      description = "extra paths to persist";
      default = [];
    };
  };
}

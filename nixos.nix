{ config, lib, pkgs, ... }:

let
  inherit (lib)
  attrsToList
  attrValues
  dropEnd
  filter
  findFirst
  flatten
  foldl
  getAttrFromPath
  hasAttr
  last
  listToAttrs
  mkEnableOption
  mkIf
  mkMerge
  mkOption
  pipe
  replaceStrings
  setAttrByPath
  splitString
  typeOf
  types
  unique;
  configPath = [ "environment" "impermanence-subvolumes" ];
  cfg = getAttrFromPath configPath config;
  opt = setAttrByPath configPath;
  mkStrOption = description: mkOption {
    inherit description;
    type = types.str;
  };
  mkDisableOption = description: mkOption {
    inherit description;
    type = types.bool;
    default = true;
  };
in {
  options.environment.impermanence-subvolumes = {
    enable = mkEnableOption "impermanence-subvolumes";
    defaultOrigin = mkStrOption "default origin if unspecified";
    devices = mkOption {
      type = with types; listOf (submodule {
        options = {
          device = mkStrOption "btrfs device";
          subvol = mkStrOption "btrfs subvol";
          mntPoint = mkStrOption "mntpoint of device (needed for file fuse mounts)";
          snapshotDir = mkStrOption "device dir for snapshotting origins";
          mntOptions = mkOption {
            type = listOf str;
            description = "btrfs mount options";
            default = [];
          };
          origins = mkOption {
            description = "origins on this device";
            type = listOf (submodule {
              options = {
                path = mkStrOption "path of origin";
                label = mkStrOption "label of origin";
                subvol = mkStrOption "subvol for snapshotting purposes";
                snapshot = mkEnableOption "whether this origin should be automatically snapshotted";
                cleanSnapshots = mkDisableOption ''
                  automatically delete old snapshots on boot.
                  Looks for snapshots that have not been renamed from the set format (see dateSnapshots)
                  Rename snapshots you want to keep.
                '';
                dateSnapshots = mkEnableOption ''
                  If true, snapshot names will be:
                  "''${origin.label}-YYYY-MM-DD-HH-MM-SS"
                  If false: snapshot names will simply be:
                  "''${origin.label}"
                '';
              };
            });
          };
        };
      });
    };
    paths = mkOption {
      type = with types; listOf (coercedTo str (x:
        if typeOf x == "string" then {
          path = x;
        } else x
      ) (submodule {
        options = {
          path = mkStrOption "path";
          file = mkEnableOption "is the path a file rather than a dir";
          copyFile = mkEnableOption ''
            whether to copy the file instead of binding. updates need to be manually saved to origin.
            only use with files.
          '';
          origin = mkOption {
            type = types.str;
            description = "origin of path";
            default = cfg.defaultOrigin;
          };
          neededForBoot = mkEnableOption "needed in early stages";
        };
      }));
      description = "extra paths to persist";
      default = [];
    };
  };
  config = let
    userConfs = if (hasAttr "home-manager" config) then pipe config.home-manager.users [
      attrsToList
      (filter (user: hasAttr "environment" user.value))
      (filter (user: hasAttr "impermanence-subvolumes" user.value.environment))
      (filter (user: user.value.environment.impermanence-subvolumes.enable))
      (map (user: {
        username = user.name;
        paths = user.value.environment.impermanence-subvolumes.paths;
      }))
    ] else [];
  in mkIf cfg.enable (mkMerge [
    {
      fileSystems = mkMerge [
        (pipe cfg.devices [
          (map (device: {
            name = device.mntPoint;
            value = {
              inherit (device) device;
              fsType = "btrfs";
              neededForBoot = true;
              options = device.mntOptions ++ [ "subvol=${device.subvol}" ];
            };
          }))
          listToAttrs
        ])
        (pipe cfg.paths [
          (filter (path: !path.copyFile))
          (map (path: let
            origins = pipe cfg.devices [
              (map (device: map (origin: {
                inherit (device) device mntOptions mntPoint subvol;
                inherit (origin) path label;
              }) device.origins))
              flatten
            ];
            origin = findFirst (x: x.label == path.origin) null origins;
          in {
            name = path.path;
            value = if path.file then {
              device = let
                fixedPath = if origin.path == "" then "" else "/${origin.path}";
              in "${origin.mntPoint}${fixedPath}${path.path}";
              fsType = "auto";
              depends = [ origin.mntPoint ];
              neededForBoot = path.neededForBoot;
              options = [ "bind" ];
            } else {
              device = origin.device;
              fsType = "btrfs";
              neededForBoot = path.neededForBoot;
              options = let
                subvolRoot = if origin.subvol == "/" then "" else "${origin.subvol}/";
              in origin.mntOptions ++ [ "subvol=${subvolRoot}${origin.path}${path.path}" ];
            };
          }))
          listToAttrs
        ])
      ];

      # make sure home folder mountpoint parent folders have correct permissions
      systemd.tmpfiles.rules = pipe userConfs [
        (map (userConf: pipe (userConf.paths) [
          (map (x: x.path))
          (map (splitString "/"))
          (map (dropEnd 1))
          (map (foldl (acc: x: if (acc == []) then [x] else (
            acc ++ ["${last acc}/${x}"]
          )) []))
          flatten
          unique
          (map (x: "/home/${userConf.username}/${x}"))
          (map (x: "d ${x} 0755 ${userConf.username} users - -"))
        ]))
        flatten
      ];

      # copyFile paths
      systemd.services = (pipe cfg.paths [
        (filter (path: path.copyFile))
        (map (path: let
          origins = pipe cfg.devices [
            (map (device: map (origin: {
              inherit (device) device mntOptions mntPoint subvol;
              inherit (origin) path label;
            }) device.origins))
            flatten
          ];
          origin = findFirst (x: x.label == path.origin) null origins;
        in {
          name = "impermanence-subvolumes-copyFile-${replaceStrings ["/"] ["-"] path.path}";
          value = let
            fixedPath = if origin.path == "" then "" else "/${origin.path}";
            fileLocation = "${origin.mntPoint}${fixedPath}${path.path}";
          in {
            description = "impermanence-subvolume copyFile service for ${path.path}";
            after = [ "local-fs.target" ];
            before = [ "sysinit.target" ];
            wantedBy = [ "sysinit.target" ];
            unitConfig = {
              DefaultDependencies = false;
            };
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
            };
            path = [ pkgs.coreutils ];
            script = ''
              cp -P ${fileLocation} ${path.path}
            '';
          };
        }))
        listToAttrs
      ]);

    } {
      # snapshotting
      systemd.services = pipe cfg.devices [
        (map (device: pipe device.origins [
          (filter (origin: origin.snapshot))
          (map (origin: {
            name = "impermanence-subvolumes-snapshot-${origin.label}";
            value = {
              description = "impermanence-subvolume service to snapshot origin ${origin.label}";
              wantedBy = [ "local-fs-pre.target" ];
              before = [ "local-fs-pre.target" ];
              unitConfig = {
                DefaultDependencies = false;
                ConditionPathIsMountPoint = device.mntPoint;
              };
              serviceConfig.Type = "oneshot";
              path = attrValues {
                inherit (pkgs)
                btrfs-progs
                coreutils
                dateutils
                gawk
                gnugrep;
              };
              script = ''
                snapshotDest="${device.mntPoint}/${device.snapshotDir}"
                src="${device.mntPoint}/${origin.subvol}"

                ${if origin.dateSnapshots then ''
                  ts="$(date +%Y-%m-%d-%H-%M-%S)"
                  dst="$snapshotDest/${origin.label}-$ts"
                '' else ''
                  dst="$snapshotDest/${origin.label}"
                ''}

                ${if origin.cleanSnapshots then ''
                  btrfs subvolume list "$snapshotDest" -os \
                  | awk '{print $14}' \
                  ${if origin.dateSnapshots then
                    "| grep -E '^${device.snapshotDir}/${origin.label}-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{2}-[0-9]{2}-[0-9]{2}$' \\"
                  else
                    "| grep -E '^${device.snapshotDir}/${origin.label}$' \\"
                  }
                  | sort \
                  | while read snapshot
                  do
                    btrfs subvolume delete -R "${device.mntPoint}/$snapshot"
                  done
                '' else ""}

                btrfs subvolume snapshot "$src" "$dst"

                btrfs subvolume list "${device.mntPoint}" \
                | awk '{print $9}' \
                | grep -e '^${origin.subvol}/' \
                | sort \
                | while read subvol
                do
                  path="''${subvol#${origin.subvol}/}"
                  # nested subvolume mountpoints are directories. remove them before snapshotting
                  rmdir "$dst/$path"
                  btrfs subvolume snapshot "$src/$path" "$dst/$path"
                done
              '';
            };
          }))
        ]))
        flatten
        listToAttrs
      ];
    }
    (opt {
      paths = (mkMerge (map (userConf: 
        map (x: {
          inherit (x) file neededForBoot;
          origin = mkIf (x.origin != null) x.origin;
          path = "/home/${userConf.username}/${x.path}";
        }) userConf.paths
      ) userConfs));
    })
  ]);
}

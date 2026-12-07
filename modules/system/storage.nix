{ inputs, pkgs, ... }:
let
  legacy = mountpoint: {
    type = "zfs_fs";
    inherit mountpoint;
    options.mountpoint = "legacy";
    mountOptions = [ "noatime" ];
  };
in
{
  imports = [ inputs.disko.nixosModules.disko ];

  disko.devices = {
    disk.main = {
      type = "disk";
      device = "/dev/vda";
      content = {
        type = "gpt";
        partitions = {
          ESP = {
            # /boot is mounted by this label, which Apollo’s partition has.
            label = "ESP";
            type = "EF00";
            size = "512M";
            content = {
              type = "filesystem";
              format = "vfat";
              extraArgs = [
                "-F"
                "32"
              ];
              mountpoint = "/boot";
              mountOptions = [ "umask=0077" ];
            };
          };
          zfs = {
            size = "100%";
            content = {
              type = "zfs";
              pool = "rpool";
            };
          };
        };
      };
    };

    zpool.rpool = {
      type = "zpool";
      options = {
        ashift = "12";
        autotrim = "on";
      };
      rootFsOptions = {
        acltype = "posixacl";
        atime = "off";
        canmount = "off";
        compression = "zstd";
        dnodesize = "auto";
        normalization = "formD";
        xattr = "sa";
        mountpoint = "none";
        encryption = "aes-256-gcm";
        keyformat = "passphrase";
        # The installer reads the passphrase from this file. At boot, the
        # operator enters it.
        keylocation = "file:///tmp/secret.key";
      };
      postCreateHook = "zfs set keylocation=prompt rpool";

      datasets = {
        local = {
          type = "zfs_fs";
          options.mountpoint = "none";
        };
        safe = {
          type = "zfs_fs";
          options.mountpoint = "none";
        };
        "local/nix" = legacy "/nix";
        "local/root" = legacy "/" // {
          options = {
            mountpoint = "legacy";
            # Nginx’s cache and temporary files can’t fill the pool.
            quota = "32G";
          };
          mountOptions = [
            "noatime"
            "x-systemd.device-timeout=infinity"
          ];
          postCreateHook = ''
            zfs list rpool/local/root@blank >/dev/null 2>&1 ||
              zfs snapshot rpool/local/root@blank
          '';
        };
        "safe/log" = legacy "/var/log" // {
          options = {
            mountpoint = "legacy";
            quota = "16G";
          };
        };
        "safe/persist" = legacy "/persist";
      };
    };
  };

  fileSystems = {
    "/persist".neededForBoot = true;
    "/var/log".neededForBoot = true;
  };

  networking.hostId = "e538f1c9";

  boot = {
    supportedFilesystems = [ "zfs" ];

    # ZFS would otherwise cache with nearly all RAM and push PostgreSQL and
    # the applications into swap. See the budget in postgresql.nix.
    kernelParams = [ "zfs.zfs_arc_max=${toString (4 * 1024 * 1024 * 1024)}" ];

    zfs = {
      devNodes = "/dev/disk/by-partuuid";
      forceImportRoot = false;
      requestEncryptionCredentials = true;
    };

    initrd.systemd.services.zfs-rollback = {
      description = "Rollback root ZFS dataset to blank snapshot";
      wantedBy = [ "initrd.target" ];
      after = [ "zfs-import-rpool.service" ];
      before = [ "sysroot.mount" ];
      unitConfig.DefaultDependencies = false;
      serviceConfig.Type = "oneshot";
      path = [ pkgs.zfs ];
      # Apollo still boots when the rollback fails. /run survives into the
      # booted system, where the unit below reports the failure.
      script = ''
        zfs rollback -r "rpool/local/root@blank" || : > /run/zfs-rollback-failed
      '';
    };
  };

  systemd.services.zfs-rollback-check = {
    description = "Fail when the root dataset was not rolled back at boot";
    wantedBy = [ "multi-user.target" ];
    script = "! test -e /run/zfs-rollback-failed";
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
  };

  services.zfs = {
    autoScrub.enable = true;
    trim.enable = true;
  };
}

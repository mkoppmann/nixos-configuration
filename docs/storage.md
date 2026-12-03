# Storage and persistent state

[Repository overview](../README.md) · [Secrets](secrets.md) · [Backups](backups.md) · [Recovery](recovery.md)

The [storage configuration](../modules/system/storage.nix), [boot configuration](../modules/system/boot.nix), and [persistence configuration](../modules/system/impermanence.nix) declare the storage. Each [service module](../modules/services/) declares its own retained paths. The storage configuration describes the disk with [disko](https://github.com/nix-community/disko): a 512 MiB EFI system partition, and the encrypted ZFS pool `rpool` on the rest of the disk. A new install creates the layout from this description. The mounts in the first table also come from this description. The pool’s passphrase is not in the repository. The boot asks for the passphrase.

## Filesystems and boot

| Mount | Device | Role |
| --- | --- | --- |
| `/` | `rpool/local/root` | Disposable root. The initrd rolls this dataset back to `rpool/local/root@blank`. |
| `/nix` | `rpool/local/nix` | Persistent Nix store |
| `/persist` | `rpool/safe/persist` | Persistent backing tree and credentials. Needed for boot. |
| `/var/log` | `rpool/safe/log` | Separate persistent logs. Needed for boot. |
| `/boot` | Partition named `ESP` | EFI system partition, `umask=0077` |

The ZFS mounts use `noatime`. Requests from outside can fill two datasets. A quota caps each of these datasets, so the applications’ data keeps its space. `/` holds Nginx’s cache and temporary files and has a quota of 32 GiB. `/var/log` has a quota of 16 GiB. disko sets the quotas on a new pool. On an existing pool, `zfs set quota=…` sets the quotas.

The ZFS host ID is `e538f1c9`. Forced import of the root pool is disabled, and the boot requests the encryption credentials. The configuration declares no disk swap. Zram swap is enabled.

`zfs-rollback.service` runs `zfs rollback -r "rpool/local/root@blank"` after the pool import and before `sysroot.mount`. disko takes this snapshot right after it creates the dataset. If the rollback fails, Apollo boots with the previous root. `zfs-rollback-check.service` then fails in the booted system, and the failure sends a mail. [Monitoring](monitoring.md) describes the failure mails.

## Retained paths

Impermanence binds each directory tree in this table to the corresponding path under `/persist`. For example, `/persist/var/lib/nextcloud` backs `/var/lib/nextcloud`. `hideMounts` marks these mounts with `x-gvfs-hide` for graphical file managers. Tools such as `findmnt` still show the mounts.

| Runtime paths | Contents |
| --- | --- |
| `/etc/nixos` | Deployment checkout, owned by `deploy` |
| `/root/.config/borg`, `/root/.cache/borg` | Borg configuration, security metadata, and rebuildable cache. Directories `0700`. |
| `/var/backup` | PostgreSQL dumps and globals, only while a backup runs |
| `/var/lib/acme` | ACME accounts and certificates |
| `/var/lib/bitwarden_rs` | Vaultwarden attachments, sends, and keys |
| `/var/lib/logrotate` | Rotation history at `status`. Directory `0700`. |
| `/var/lib/matrix-synapse` | Synapse media, keys, and secrets |
| `/var/lib/nextcloud` | Nextcloud files, configuration, and secrets |
| `/var/lib/nixos` | NixOS account mappings and other module state |
| `/var/lib/pleroma` | Pleroma uploads, static files, and secrets |
| `/var/lib/postgresql` | Live PostgreSQL cluster, excluded from Borg |
| `/var/lib/private/actual` | Actual dynamic-user state |
| `/var/lib/private/authentik` | Authentik dynamic-user state |
| `/var/lib/private/matrix-authentication-service` | MAS dynamic-user state and secrets |
| `/var/lib/systemd/timers` | Persistent system timer timestamps, `root:root 0755` |
| `/var/lib/systemd/timesync` | Saved clock state, `systemd-timesync:systemd-timesync 0755` |
| `/home/mcp/.local/share/fish` | Fish history and other Fish data. Impermanence persists the whole directory, so Fish can replace its files atomically. |

These paths are directly on the persistent dataset and need no additional bind mapping:

| Path | Purpose |
| --- | --- |
| `/persist/etc/machine-id` | Source for `/etc/machine-id` |
| `/persist/etc/ssh/ssh_host_ed25519_key` and `.pub` | Normal SSH host key. sshd reads the key directly from this path. |
| `/persist/credentials` | initrd SSH host key |
| `/persist/var/lib/sops-nix/key.txt` | sops host key |

## Ownership and file behavior

The data of a service with a static user must keep its owner and the permissions of each file. Impermanence’s creation settings do not repair arbitrary existing trees. Do not set one owner or one mode recursively on all restored state.

Actual, Authentik, and MAS use `DynamicUser` and `StateDirectory`. Their ordinary service paths resolve through the host’s `/var/lib/private` tree. Activation restricts both `/var/lib/private` and `/persist/var/lib/private` to `root:root 0700`. Activation doesn’t change the children of these directories. Dynamic account IDs and ID-mapped ownership can differ across boots or hosts. Inspect the access from the service’s namespace, and don’t assign old numeric UIDs. [Secrets](secrets.md#provisioning-and-access) describes this inspection.

Impermanence persists the Fish and logrotate directories instead of individual files, because both programs replace their state files atomically. Impermanence doesn’t persist the random seed in `/var/lib/systemd`, because the kernel gets its entropy from the CPU and the hypervisor.

## Disposable state and backup boundaries

These files are disposable unless a listed persistent tree contains them: unlisted root and home files, `/run`, temporary files, caches, and generated runtime configurations. Impermanence doesn’t persist the Nginx cache or the Redis state separately. A runtime secret file can reference additional paths. Check separately whether those paths are persistent.

Persistent paths keep their data across the root rollback. The backup covers less than the persistent paths. It excludes the live database, because the dumps cover the database, and it excludes the Borg cache. ZFS snapshots are local recovery points and not independent copies. The persisted timer timestamps let a timer with `Persistent=`, such as the backup timer, run a missed start after downtime.

# Storage and persistent state

[Repository overview](../README.md) · [Secrets](secrets.md) · [Backups](backups.md) · [Recovery](recovery.md)

Apollo’s disk has a 512 MiB EFI system partition and the encrypted ZFS pool `rpool` on the rest. The [storage module](../modules/system/storage.nix) describes this layout with [disko](https://github.com/nix-community/disko), which creates it on a new install. The pool’s passphrase is not in the repository, and the operator enters it at every boot.

## Filesystems and boot

| Mount | Device | Role | Quota |
| --- | --- | --- | --- |
| `/` | `rpool/local/root` | Rolled back to an empty snapshot at every boot | 32 GiB |
| `/nix` | `rpool/local/nix` | Nix store | |
| `/persist` | `rpool/safe/persist` | Persisted state and credentials | |
| `/var/log` | `rpool/safe/log` | Logs | 16 GiB |
| `/boot` | Partition named `ESP` | EFI system partition | |

Requests from outside can fill the logs and `/`, which holds Nginx’s cache and temporary files. Without the quotas on these two datasets, such requests could fill the whole pool. disko only sets a quota when it creates the pool. On an existing pool, set it with `zfs set quota=…`.

In the initrd, `zfs-rollback.service` rolls `/` back to `rpool/local/root@blank`, which disko takes right after it creates the dataset. If the rollback fails, Apollo boots with the previous root, and `zfs-rollback-check.service` reports this with a [failure mail](monitoring.md).

## Persisted paths

[Impermanence](../modules/system/impermanence.nix) bind-mounts each persisted directory from the same path under `/persist`, for example `/var/lib/nextcloud` from `/persist/var/lib/nextcloud`. Each [service module](../modules/services/) declares the directories of its service:

| Path | Contents |
| --- | --- |
| `/etc/nixos` | Deployment checkout, owned by `deploy` |
| `/root/.config/borg`, `/root/.cache/borg` | Borg’s configuration, security metadata, and rebuildable cache |
| `/var/backup` | PostgreSQL dumps and globals, only while a backup runs |
| `/var/lib/acme` | ACME accounts and certificates |
| `/var/lib/bitwarden_rs` | Vaultwarden’s attachments, sends, and keys |
| `/var/lib/logrotate` | Rotation history |
| `/var/lib/matrix-synapse` | Synapse’s media and keys |
| `/var/lib/nextcloud` | Nextcloud’s files, configuration, and secrets |
| `/var/lib/nixos` | NixOS account mappings and other module state |
| `/var/lib/pleroma` | Pleroma’s uploads, static files, and secrets |
| `/var/lib/postgresql` | Live PostgreSQL cluster, [excluded from the backup](backups.md#repository) like the Borg cache |
| `/var/lib/private/actual`, `/var/lib/private/authentik` | State of Actual and Authentik, which run with a dynamic user |
| `/var/lib/systemd/timers` | Timer timestamps, which a timer with `Persistent=`, such as the backup timer, needs to run a missed start after downtime |
| `/var/lib/systemd/timesync` | Saved clock state |
| `/home/mcp/.local/share/fish` | Fish history and other Fish data |

logrotate and Fish replace their state files atomically, so their whole directories are persisted instead of single files. The Nginx cache and the Redis state are not persisted. Neither is the random seed in `/var/lib/systemd`, because the kernel gets its entropy from the CPU and the hypervisor.

These files are read directly from `/persist`, without a bind mount:

| Path | Purpose |
| --- | --- |
| `/persist/etc/machine-id` | Source of `/etc/machine-id` |
| `/persist/etc/ssh/ssh_host_ed25519_key` and `.pub` | SSH host key |
| `/persist/credentials` | SSH host key of the initrd |
| `/persist/var/lib/sops-nix/key.txt` | sops host key |

## Ownership

Impermanence doesn’t repair an existing tree. When you restore the data of a service with a static user, keep the owner and the mode of each file, and don’t set one owner or one mode recursively.

Actual and Authentik run with `DynamicUser` and keep their state under `/var/lib/private`. The activation restricts this directory and `/persist/var/lib/private` to `root:root 0700` and doesn’t change their children. The UID of a dynamic user can differ across boots and hosts. To restore such a service, stop it, restore its complete tree, and keep an unchanged copy of the extracted tree. Let systemd manage the access instead of assigning the old numeric UIDs, and don’t make the private parent directories traversable for other users. Then check the access from inside the service’s namespace, because an ownership listing on the host alone can mislead you.

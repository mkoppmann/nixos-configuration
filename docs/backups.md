# Backups

[Repository overview](../README.md) · [Storage](storage.md) · [Monitoring](monitoring.md) · [Recovery](recovery.md)

The job `sidechest` of the [backup module](../modules/system/backup.nix) archives `/persist` and `/var/log` to a Borg repository on the Storage Box every night. It uses the upstream module `services.borgbackup`. The databases are archived as dumps, which the [PostgreSQL configuration](../modules/services/postgresql.nix) defines.

## Nightly run

`borgbackup-job-sidechest.timer` starts the job at 03:00 Europe/Vienna, or after boot if Apollo was down at that time. The applications keep running while the job does the following:

1. Dump every database declared in `services.postgresql.ensureDatabases` to `/var/backup/postgresql/NAME.sql`, in the custom format for `pg_restore` despite the suffix, and the roles to `globals/globals.sql` as plain SQL for `psql`. The dumps are uncompressed, so Borg stores only the changes since the previous night and compresses the data itself.
2. Take snapshots of `rpool/safe/persist` and `rpool/safe/log` in one atomic `zfs snapshot`, and mount both read-only inside the unit’s private mount namespace.
3. Archive the snapshots as `persist/…` and `var/log/…`, then prune old archives and compact the repository.
4. Unmount and destroy the snapshots and delete the dumps, also after a failure. For a day, that night’s dumps can still be read from a local snapshot that was taken during the run.

Each dump is transactionally consistent, and the application files are crash-consistent at the time of the snapshot, a few seconds later. A file that an application writes in between can exist without its database row, or a row without its file.

## Repository

| Setting | Value |
| --- | --- |
| Repository | `ssh://u237324-sub2@u237324-sub2.your-storagebox.de:23/home/borg` |
| Encryption / compression | `repokey-blake2` / `auto,zstd` |
| Archive names | `apollo-sidechest-DATE` |
| Retention | 7 daily, 4 weekly, 6 monthly |
| Credentials | sops secrets `borg_passphrase` and `borg_ssh_key` |
| Excluded | `persist/var/lib/postgresql` (the dumps cover it), `persist/root/.cache/borg`, `var/log/nginx` (a restore doesn’t need it) |

The archives don’t contain the Nix store, the ESP, the ZFS properties, or the photo server’s data. The Storage Box keeps its own snapshots of the repository, and KeePass holds an [export of the repository key](recovery.md#independent-prerequisites).

On the first of every month, `borgbackup-check-sidechest.timer` runs `borg check --verify-data --last 1`. This verifies the consistency of the repository and the metadata of the latest archive. It also reads back and verifies every chunk of the repository, not only the chunks of that archive.

## Local snapshots

Sanoid keeps 24 hourly and 7 daily snapshots of `rpool/safe/persist`, which includes the live PostgreSQL cluster. A file that was deleted or changed in the last week can be [copied back](recovery.md#recent-mistakes-local-snapshots) from `/persist/.zfs/snapshot/autosnap_…/`. The snapshots are on the same pool as the data and are not a backup.

## Operations

```bash
# Run a backup now.
sudo systemctl start borgbackup-job-sidechest.service
journalctl -u borgbackup-job-sidechest.service --since '1 day ago'
# The wrapper sets the repository, the passphrase, and the SSH key.
sudo borg-job-sidechest list
sudo borg-job-sidechest info --last 1
zfs list -t snapshot rpool/safe/persist
```

A failed job sends a [mail](monitoring.md) like every failed service, and healthchecks.io sends an alert if the success ping of a backup is missing.

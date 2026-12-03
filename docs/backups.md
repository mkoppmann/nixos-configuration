# Backups

[Repository overview](../README.md) · [Storage](storage.md) · [Monitoring](monitoring.md) · [Recovery](recovery.md)

The [backup module](../modules/system/backup.nix) defines the job `sidechest` with the upstream module `services.borgbackup`. The [PostgreSQL configuration](../modules/services/postgresql.nix) defines the database dumps.

## Nightly run

`borgbackup-job-sidechest.timer` starts the job at 03:00 Europe/Vienna. If Apollo was down at that time, the timer starts the job after boot. The applications keep running during the job. The job has four steps:

1. The job dumps every database declared in `services.postgresql.ensureDatabases` to `/var/backup/postgresql/NAME.sql`. The dumps use the custom format for `pg_restore`, despite the suffix. The job dumps the roles to `globals/globals.sql` as plain SQL for `psql`. The dumps are uncompressed. Borg therefore stores only the changes since the previous night, and Borg compresses the data itself.
2. The job takes snapshots of `rpool/safe/persist` and `rpool/safe/log` in one atomic `zfs snapshot`. It mounts both snapshots read-only inside the unit’s private mount namespace.
3. The job archives the snapshots as `persist/…` and `var/log/…`. It then prunes old archives and compacts the repository.
4. The job unmounts and destroys the snapshots and deletes the dumps, also after a failure. The local snapshots from the time of the run keep that night’s dumps for a day.

Each dump is transactionally consistent. The application files are crash-consistent at the time of the snapshot, a few seconds after the dumps. A file that an application writes between the dumps and the snapshot can exist without its database row. The reverse can also happen: a database row without its file. For Nextcloud, `occ files:scan --all` reconciles the files and the database after a restore.

## Repository

| Setting | Value |
| --- | --- |
| Repository | `ssh://u237324-sub2@u237324-sub2.your-storagebox.de:23/home/borg` |
| Encryption / compression | `repokey-blake2` / `auto,zstd` |
| Archive names | `apollo-sidechest-DATE` |
| Retention | 7 daily, 4 weekly, 6 monthly |
| Credentials | sops secrets `borg_passphrase` and `borg_ssh_key` |
| Excluded | `persist/var/lib/postgresql` (the dumps cover it), `persist/root/.cache/borg` |

The archives do not contain the Nix store, the ESP, the ZFS properties, or the photo server’s data. The Storage Box keeps its own snapshots of the repository. KeePass holds an export of the repository key. [Recovery](recovery.md#independent-prerequisites) describes this export.

`borgbackup-check-sidechest.timer` runs `borg check --verify-data --last 1` on the first of every month. The check does three things:

- It verifies the consistency of the repository on the Storage Box.
- It reads back and verifies every chunk of the repository, not only the chunks of the latest archive.
- It verifies the metadata of the latest archive.

## Local snapshots

Sanoid keeps 24 hourly and 7 daily snapshots of `rpool/safe/persist`. This dataset includes the live PostgreSQL cluster. To recover a file that was deleted or changed in the last week, copy the file from `/persist/.zfs/snapshot/autosnap_…/`. The local snapshots are on the same pool as the data, so they are not a backup.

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

A failed backup job sends a mail, like every failed service. If the success ping of a backup is missing, healthchecks.io sends an alert. [Monitoring](monitoring.md) describes both reports.

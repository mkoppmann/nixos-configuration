# Recovery

[Repository overview](../README.md) · [Storage](storage.md) · [Secrets](secrets.md) · [Backups](backups.md)

## Independent prerequisites

Keep these items accessible without Apollo, its SSO, mail, or password manager hosting:

- The provider console and rescue access, the DNS administration, and the recovery codes for both.
- The administrator SSH key, the verified SSH host fingerprints, the `mcp` sudo password, and the ZFS passphrase.
- The sops admin key, which is in KeePass, and the sops host key.
- The Borg passphrase, the Storage Box SSH key or login, and the exported Borg repository key. `sudo borg-job-sidechest key export` exports that key.
- End-user material, which the server backups don’t replace: Vaultwarden master passwords, Matrix recovery keys, and Actual budget passwords.

The Borg passphrase and the Borg SSH key are also in sops, which can only be decrypted with the admin key or the host key. Keep the copies in KeePass.

## Recent mistakes: local snapshots

A file that was changed or deleted in the last week can be copied back from one of Sanoid’s snapshots:

```bash
ls /persist/.zfs/snapshot/
sudo cp -a /persist/.zfs/snapshot/autosnap_DATE_hourly/var/lib/nextcloud/data/USER/files/FILE /var/lib/nextcloud/data/USER/files/
```

This doesn’t work for a database, which is [restored from its dump](#restore-a-database).

## Extract an archive

On Apollo, `borg-job-sidechest` already sets the repository and the credentials. On another machine, copy the Storage Box host key from the [backup module](../modules/system/backup.nix) into `known_hosts` and set the environment by hand:

```bash
umask 077
export BORG_REPO='ssh://u237324-sub2@u237324-sub2.your-storagebox.de:23/home/borg'
export BORG_PASSCOMMAND='cat /PATH/TO/borg_passphrase'
export BORG_RSH='ssh -i /PATH/TO/borg_ssh_key'
borg list
```

Extract the archive into an empty directory on an encrypted volume, never over `/`:

```bash
mkdir -m 0700 /recovery && cd /recovery
borg extract --numeric-ids ::apollo-sidechest-DATE persist var/log
```

If the repository’s key is damaged, `borg key import` restores it from the exported copy.

## Restore one application on Apollo

1. Stop the application, its workers, its timers, and `nixos-upgrade.timer`.
2. Keep a copy of the application’s current files and a fresh dump of its database from `pg_dump --format=custom`.
3. Copy the application’s files back from `/recovery/persist/…` with `rsync -aHAX --numeric-ids`, which keeps their [ownership](storage.md#ownership).
4. [Restore the database](#restore-a-database) from `/recovery/persist/var/backup/postgresql/NAME.sql`.
5. Start the application again, and check the logins and the data. For Nextcloud, run `nextcloud-occ files:scan --all`.

## Rebuild on a new server

1. Isolate the old server, so that it can’t run with the same identities.
2. In the rescue system, create the disk layout again from the [storage configuration](../modules/system/storage.nix). If the hardware differs, adjust the disk device in that file, `hardware-configuration.nix`, and the network settings.
3. Mount the target at `/mnt`, with `/mnt/boot`, `/mnt/nix`, `/mnt/persist`, and `/mnt/var/log`. Extract the archive, and copy its contents to the target without the live database:

   ```bash
   rsync -aHAX --numeric-ids --exclude='/var/lib/postgresql/***' \
     /recovery/persist/ /mnt/persist/
   rsync -aHAX --numeric-ids /recovery/var/log/ /mnt/var/log/
   ```

   This restores the SSH host keys, the initrd host key in `/persist/credentials`, the sops host key, and the checkout in `/persist/etc/nixos`.
4. Install the system. The checkout belongs to `deploy`, and Nix refuses a repository of another user unless the Git configuration marks it as safe:

   ```bash
   git config --global --add safe.directory /mnt/persist/etc/nixos
   nixos-install --root /mnt --flake /mnt/persist/etc/nixos#apollo --no-root-passwd
   ```
5. Boot without the applications, so that none of them initializes an empty database: in the boot menu, append a `systemd.mask=UNIT` argument for `nginx.service`, for each application service, and for `timers.target`. PostgreSQL is allowed to run.
6. Restore the globals and the [databases](#restore-a-database).
7. Boot without the masks, and check every application. Then run `sudo systemctl start borgbackup-job-sidechest.service` to check that the new server can create a backup.

## Restore a database

Borg excludes the live cluster. A database is restored logically, from its dump. The `.sql` file of each application is a custom-format archive for `pg_restore`, and the globals file is plain SQL for `psql`. Use the PostgreSQL 16 tools and the application versions that fit the selected data.

Run the commands in a root Bash with `set -euo pipefail` and `umask 077`, with an archive [extracted](#extract-an-archive) to `/recovery`. Keep the affected applications, their background jobs, and their setup units stopped.

### Prepare roles and dependencies

```bash
systemctl start postgresql.target
systemctl is-active postgresql.service postgresql-setup.service
sudo -u postgres psql -X --host=/run/postgresql --dbname=postgres \
  --set=ON_ERROR_STOP=1 --command='\du'
sudo -u postgres psql -X --host=/run/postgresql --dbname=postgres \
  --set=ON_ERROR_STOP=1 --command='\l+'
```

Both services must be ready. With peer authentication, the OS user `postgres` administers all databases without a password.

Declarative provisioning creates the [configured databases](services.md#applications) and, for each, an owning role of the same name. On a new cluster, the Synapse module creates Synapse’s database with the collation `C`, which Synapse requires. Other role attributes, memberships, tablespaces, and extension packages are not reconstructed. Inspect the selected exports for these dependencies. Don’t suppress an error about a missing owner or about an ACL.

### Restore globals

Keep the original export unchanged, and review a private copy:

```bash
globals_dump="/recovery/persist/var/backup/postgresql/globals/globals.sql"
globals_reviewed="/recovery/globals-reviewed.sql"
test -s "$globals_dump"
test ! -e "$globals_reviewed"
cp -- "$globals_dump" "$globals_reviewed"
chmod 0600 "$globals_reviewed"
```

The export contains the password hashes of the roles. Don’t print it into shared diagnostics. In the copy, reconcile the exported `CREATE ROLE` statements with the existing declarative roles, and keep the session setup and every pair of `\restrict` and `\unrestrict` commands. On an existing cluster, apply only the missing prerequisites of the targeted application and never the whole export.

After the review, run this command on the isolated replacement server, and stop if an error occurs:

```bash
sudo -u postgres psql -X --host=/run/postgresql --dbname=postgres \
  --no-password --set=ON_ERROR_STOP=1 < "$globals_reviewed"
```

The [PostgreSQL globals reference](https://www.postgresql.org/docs/16/app-pg-dumpall.html) describes the cluster-wide objects in an export of `pg_dumpall`.

### Inspect an application archive

Choose the dump of one application. This example uses Nextcloud:

```bash
restore_database=nextcloud
restore_dump="/recovery/persist/var/backup/postgresql/$restore_database.sql"
test -s "$restore_dump"
sudo -u postgres pg_restore --list < "$restore_dump" > "/recovery/$restore_database-toc.txt"
sudo -u postgres pg_restore --schema-only --create < "$restore_dump" \
  > "/recovery/$restore_database-schema.sql"
```

In both output files, check that the database name inside the archive is exactly the name of the intended destination. Also check the ownership, the extensions, the creation properties and settings, and the grants. Root opens the input and output files in these examples, so the `postgres` process doesn’t need to traverse the private staging directories.

### Restore and verify

Warning: the following command drops the database with the name from the archive and creates it again. Use it only for the confirmed application database. Run it on an isolated replacement server, or on Apollo only after you saved the current state of that application and stopped it:

```bash
sudo -u postgres pg_restore --host=/run/postgresql --dbname=postgres \
  --clean --if-exists --create --exit-on-error < "$restore_dump"
sudo -u postgres psql -X --host=/run/postgresql --dbname="$restore_database" \
  --set=ON_ERROR_STOP=1 --command='ANALYZE;'
```

`pg_restore` creates the database with the encoding and the locale from the archive, so Synapse’s database keeps the collation `C` even if the dropped database had a different collation. Don’t combine this restore with `--single-transaction`. A failed restore can leave a partial database. In that case, keep the clients stopped, correct the prerequisite, and start again from the unchanged dump. The [PostgreSQL 16 restore reference](https://www.postgresql.org/docs/16/app-pgrestore.html) describes the options.

Before you release the service, check the expected tables and records, the owners, the extensions, and the database properties, and that the files and the keys of the application match the database. Repeat these steps for each required database.

To test a database under a different name, create an empty database with the properties of the source and restore without `--create`. Such a test doesn’t validate the application’s login, its files, or its encryption keys.

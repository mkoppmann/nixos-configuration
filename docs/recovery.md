# File and server recovery

[Repository overview](../README.md) · [Storage](storage.md) · [Secrets](secrets.md) · [Backups](backups.md) · [PostgreSQL restoration](postgresql-restore.md)

## Independent prerequisites

Keep these items accessible without Apollo, its SSO, mail, or password manager hosting:

- The provider console and rescue access, the DNS administration, and the recovery codes for both.
- The administrator SSH key, the `mcp` sudo password, and the ZFS passphrase.
- The sops admin key, which is in KeePass, and ideally the sops host key.
- The Borg passphrase, the Storage Box SSH key or login, and the exported Borg repository key. `sudo borg-job-sidechest key export` exports that key.
- End-user material: Vaultwarden master passwords, Matrix recovery keys, and Actual budget passwords. The server backups do not replace this material.

sops also holds the Borg passphrase and the Borg SSH key. Only the admin key or the host key decrypts sops, so keep the copies in KeePass.

## Recent mistakes: local snapshots

To recover a changed or deleted file from the last week, copy the file back from one of Sanoid’s snapshots. For example:

```bash
ls /persist/.zfs/snapshot/
sudo cp -a /persist/.zfs/snapshot/autosnap_DATE_hourly/var/lib/nextcloud/data/USER/files/FILE /var/lib/nextcloud/data/USER/files/
```

You can’t restore a database with this method. Restore a database from its dump, with the steps in the following sections.

## Extract an archive

On Apollo, the wrapper of the backup job already sets the repository and the credentials. On another machine, copy the Storage Box host key from the [backup module](../modules/system/backup.nix) into `known_hosts`. Then set the environment by hand:

```bash
umask 077
export BORG_REPO='ssh://u237324-sub2@u237324-sub2.your-storagebox.de:23/home/borg'
export BORG_PASSCOMMAND='cat /PATH/TO/borg_passphrase'
export BORG_RSH='ssh -i /PATH/TO/borg_ssh_key'
borg list
```

Extract the archive into an empty directory on an encrypted volume. Never extract it over `/`:

```bash
mkdir -m 0700 /recovery && cd /recovery
borg extract --numeric-ids ::apollo-sidechest-DATE persist var/log
```

If the repository’s key is damaged, `borg key import` restores the key from the exported copy.

## Restore one application on Apollo

1. Stop the application, its workers, its timers, and `nixos-upgrade.timer`.
2. Copy the current files of the application, and create a fresh dump of its database with `pg_dump --format=custom`. Keep both.
3. Copy the files of the application back from `/recovery/persist/…`. Keep their ownership with `rsync -aHAX --numeric-ids`.
4. Restore the database from `/recovery/persist/var/backup/postgresql/NAME.sql`. [PostgreSQL restoration](postgresql-restore.md) describes the steps.
5. Start the application again, and check the logins and the data. For Nextcloud, run `occ files:scan --all`.

## Rebuild on a new server

1. Isolate the old server, so that it cannot run with the same identities.
2. In the rescue system, create the disk layout again from the [storage configuration](../modules/system/storage.nix). If the hardware differs, adjust the disk device in that file, `hardware-configuration.nix`, and the network settings.
3. Mount the target at `/mnt`, with `/mnt/boot`, `/mnt/nix`, `/mnt/persist`, and `/mnt/var/log`. Extract the archive, and copy its contents to the target without the live database:

   ```bash
   rsync -aHAX --numeric-ids --exclude='/var/lib/postgresql/***' \
     /recovery/persist/ /mnt/persist/
   rsync -aHAX --numeric-ids /recovery/var/log/ /mnt/var/log/
   ```

   These commands restore the SSH host keys, the initrd host key in `/persist/credentials`, the sops host key, and the checkout in `/persist/etc/nixos`.
4. Install the system. The checkout belongs to `deploy`. Nix refuses a repository of another user unless the Git configuration marks that repository as safe:

   ```bash
   git config --global --add safe.directory /mnt/persist/etc/nixos
   nixos-install --root /mnt --flake /mnt/persist/etc/nixos#apollo --no-root-passwd
   ```
5. Boot without the applications, so that no application initializes an empty database. In the boot menu, append a `systemd.mask=UNIT` argument for `nginx.service`, for each application service, and for `timers.target`. PostgreSQL may run.
6. Restore the globals and the databases. [PostgreSQL restoration](postgresql-restore.md) describes the steps.
7. Boot without the masks, and check every application. Then run `sudo systemctl start borgbackup-job-sidechest.service` to check that the new server can create a backup.

# PostgreSQL restoration

[Repository overview](../README.md) · [Backup coverage](backups.md) · [File and server recovery](recovery.md)

Restore the databases logically, from their dumps. Use the PostgreSQL 16 tools and the application versions that fit the selected data. Borg excludes the live cluster under `/var/lib/postgresql/16`. The `.sql` file of each application is a custom-format archive for `pg_restore`. The globals file is plain SQL for `psql`.

Run the commands in a root Bash with `set -euo pipefail` and `umask 077`. First extract an archive to `/recovery`. [Recovery](recovery.md#extract-an-archive) describes that step. Keep the affected applications, their background jobs, and their setup units stopped.

## Prepare roles and dependencies

```bash
systemctl start postgresql.target
systemctl is-active postgresql.service postgresql-setup.service
sudo -u postgres psql -X --host=/run/postgresql --dbname=postgres \
  --set=ON_ERROR_STOP=1 --command='\du'
sudo -u postgres psql -X --host=/run/postgresql --dbname=postgres \
  --set=ON_ERROR_STOP=1 --command='\l+'
```

Both services must be ready. The target includes the server and the separate provisioning service of the NixOS PostgreSQL module. Apollo uses peer authentication, so the OS user `postgres` can administer all databases without an application password.

Declarative provisioning creates the [configured databases and owning roles](backups.md#nightly-run). Synapse requires the collation `C`. On a new cluster, provisioning creates Synapse’s database with that collation. Provisioning does not reconstruct arbitrary role attributes, memberships, tablespaces, or extension packages. Inspect the selected exports for these dependencies. Verify these source properties: encoding, locale provider and collation, database settings, owners, and grants. Before the restoration, supply matching extension binaries and the required tablespace directories. Do not suppress an error about a missing owner or about an ACL. A restore with suppressed errors is not an equivalent recovery.

## Restore globals

Keep the original export unchanged, and review a private copy:

```bash
globals_dump="/recovery/persist/var/backup/postgresql/globals/globals.sql"
globals_reviewed="/recovery/globals-reviewed.sql"
test -s "$globals_dump"
test ! -e "$globals_reviewed"
cp -- "$globals_dump" "$globals_reviewed"
chmod 0600 "$globals_reviewed"
```

The export contains the password hashes of the roles. Edit the copy in a private editor. Reconcile the exported `CREATE ROLE` statements with the existing declarative roles. Keep the intended attributes, memberships, and grants, including those for existing roles. Keep the session setup and every pair of `\restrict` and `\unrestrict` commands. Review the privileged roles and the tablespaces before you run the file. On an existing cluster, apply only the missing prerequisites of the targeted application. Do not replay the whole export.

After the review, run this command on the isolated replacement server:

```bash
sudo -u postgres psql -X --host=/run/postgresql --dbname=postgres \
  --no-password --set=ON_ERROR_STOP=1 < "$globals_reviewed"
```

If an error occurs, stop. Do not print the SQL into shared diagnostics. The [PostgreSQL globals reference](https://www.postgresql.org/docs/16/app-pg-dumpall.html) describes the cluster-wide objects in an export of `pg_dumpall`.

## Inspect an application archive

Choose one database from the backup inventory. This example uses Nextcloud:

```bash
restore_database=nextcloud
restore_dump="/recovery/persist/var/backup/postgresql/$restore_database.sql"
test -s "$restore_dump"
sudo -u postgres pg_restore --list < "$restore_dump" > "/recovery/$restore_database-toc.txt"
sudo -u postgres pg_restore --schema-only --create < "$restore_dump" \
  > "/recovery/$restore_database-schema.sql"
```

Review both output files in private. Check that the original database name inside the archive is exactly the name of the intended destination. Also check the ownership, the extensions, the creation properties and settings, and the grants. In these examples, root opens the input files and the output files. The `postgres` process therefore doesn’t need to traverse the private staging directories.

## Restore and verify

Warning: the following command drops the database with the name from the archive and creates it again. Use the command only for the confirmed application database. Run it on an isolated replacement server. On Apollo, run it only after you saved the current state of that application and stopped the application:

```bash
sudo -u postgres pg_restore --host=/run/postgresql --dbname=postgres \
  --clean --if-exists --create --exit-on-error < "$restore_dump"
sudo -u postgres psql -X --host=/run/postgresql --dbname="$restore_database" \
  --set=ON_ERROR_STOP=1 --command='ANALYZE;'
```

`--create` selects the original database name from the archive. `pg_restore` then creates the database again with the encoding and the locale from the archive. Synapse’s database therefore keeps the collation `C`, even if the dropped database had another collation. `--dbname=postgres` names the database for the initial maintenance connection. Do not combine this restore with `--single-transaction`. A failed restore can leave a partial database. In that case, keep the clients stopped, correct the prerequisite, and start the restore again from the unchanged dump. The [PostgreSQL 16 restore reference](https://www.postgresql.org/docs/16/app-pgrestore.html) describes the options.

Before you release the service, check the expected tables and records, the owners, the extensions, and the database properties. Also check that the files and the keys of the application match the database. Repeat these steps for each required database.

To test only a database under a different name, create a separate empty database with the properties of the source. Then restore without `--create`. With `--create`, the archive selects the original name. Such a test does not validate the application’s login, its files, or its encryption keys.

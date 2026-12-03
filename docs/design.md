# Design

[Repository overview](../README.md) · [Development](development.md) · [Services](services.md) · [Security](security.md)

This document gives the reasons behind the configuration, and what is deliberately left out. The other documents describe what is configured. [Security](security.md) gives the reasons behind the security measures.

## Goals

1. Secure enough for an internet-facing server that one person runs.
2. Declarative: the repository describes the whole server. Outside it remain application data, secrets and the provider accounts.
3. Reproducible on a new server from the repository and the backups.
4. Simple: every part has to justify its maintenance.
5. Public: readable as a showcase, without secrets or personal details.

## Repository

- One host, no framework. Option APIs (`options.apollo.*`), flake-parts and deployment tools such as colmena or deploy-rs pay off with several hosts or remote builds. Apollo builds its own system, and the flake has few outputs. Shared values belong in a plain imported file. [host.nix](../host.nix) holds Apollo’s addresses and the WireGuard network, and modules and tests import it.
- Two network definitions. The initrd configures its address with systemd-networkd. The running system uses NixOS’ scripted networking. Both read the same values, so what repeats is a few lines of structure. One networkd definition for both would replace the running system’s network stack on a server that is only reachable through it. The two also differ on purpose: the initrd has no IPv6.
- Service-owned modules. A service module declares everything of its service: package, sandbox, virtual host, database, persisted paths and secrets. Removing the module’s import removes the service.
- Explicit imports. `configuration.nix` lists every system and service module, system modules first. A module imports only what belongs to it: its sandbox file or the input module that it configures. Importing directories automatically would hide what is enabled.
- No hardening directory. Hardening belongs to what it protects: a sandbox to its service, SSH limits to SSH. Only the kernel settings stand alone.
- DNS records in the repository. [DNSControl](https://docs.dnscontrol.org/) applies the zones in [dns/](../dns/) from the operator’s machine, and shows every change before it happens. NixOS modules that generate zones pay off with many hosts. Here a flake check compares one list of web hosts with the virtual hosts.
- Application settings in Nix. Where an application can store its settings in a database, the configuration disables or replaces that:
  - Pleroma ignores its database configuration.
  - Authentik’s applications come from a blueprint.
  - A one-shot unit sets Nextcloud’s login.
  - Vaultwarden has no admin page.

## Updates and deployment

- Automatic updates of nixpkgs and the websites. Apollo updates these inputs every six hours and switches without review, so security fixes arrive within hours. nixpkgs’ release branches are built and tested before they advance, and the websites are packages built in the sandbox. The upgrade journal records every changed revision and package.
- Pinned module inputs, a third-party binary cache for Authentik and no CI that writes. [Security](security.md#updates-and-inputs) gives the reasons.
- Manual reboots. The operator enters the ZFS passphrase over SSH, so Apollo can’t reboot unattended. A new kernel or initrd only runs after the operator rebooted. A weekly check mails while one is waiting.
- Manual deploys. The operator deploys reviewed commits from `main` after CI passed. In the automatically updated inputs, Apollo’s lockfile is newer than Git’s. No push was checked with that combination.
- Scheduled checks that warn, not gate. Four times a day, CI updates the same inputs as Apollo in its own checkout, shortly before Apollo does, and runs every check. A failure mails the operator. Apollo upgrades regardless and may already run the revision that failed. Holding upgrades back until a check passed would delay security fixes and let an unreliable test block them.
- No tests on Apollo. Apollo is a virtual machine with its memory planned for the services, and it would build every test itself. A test that fails under load would block the upgrade.
- `stateVersion` stays `23.11`. It pins defaults that depend on when data was created, such as Vaultwarden’s data directory, not the release in use. Changing it would silently move data paths.
- Own nixpkgs for the websites. The website inputs build with their own locked nixpkgs, so Apollo’s updates can’t break them.
- Actual from unstable. Actual’s desktop app refuses servers older than itself, and stable releases lag behind Actual’s monthly releases. The unstable input can go if the web app replaces the desktop app.

## Data, backups and monitoring

- Upstream modules instead of custom code. Backups use the `borgbackup` module with one atomic ZFS snapshot. Alerts are a failure mail for every service, ZFS events, a disk space check and healthchecks.io for missing pings.
- Checks from outside, configured here. Apollo’s own alerts don’t see a service that runs but is broken for users, so Gatus requests every web host from a machine outside Apollo. That machine isn’t part of this repository. Its checks follow the virtual hosts, so [gatus/](../gatus/) holds them and a flake check compares both. The repository declares the container, not the machine. Gatus stores nothing: a restart empties its status page, and the monitoring host has no state to back up. healthchecks.io watches Gatus as it watches Apollo. A dashboard or metrics on Apollo would go down with Apollo.
- Database dumps instead of the live cluster in backups. Restores need no PostgreSQL of the same version. The dumps only exist while the backup runs, so the local snapshots don’t keep a week of them.
- Off-site copies. The Storage Box keeps snapshots that Apollo can’t delete. Local snapshots are for mistakes, not a backup.
- No access logs. Nobody reads them, and they would hold the addresses of every visitor. The personal website counts page views without address or user agent, which is enough for trends.
- Logs stay in the journal. They reach the Storage Box every night with the backup. Central logging would add little for one host.
- PostgreSQL listens on its socket only, with a fixed memory budget next to the ZFS cache. Major upgrades go through dump and restore, which also reclaims space. Synapse needs a database with the collation `C`, which declarative provisioning can’t create. Its module therefore creates the database when a new cluster is initialised. `initialScript` takes a single file that only one module can set. If a second service has such a need, move the script to the PostgreSQL module.
- Pleroma, not Akkoma. Akkoma integrates better with NixOS, but moving there is large and one-way. Pleroma’s own task prunes old remote posts monthly. Apollo patches that task to delete the orphaned activities in batches. Pleroma deletes them in one transaction, and each deleted post locks its instance’s counter until the transaction ends. New posts of that instance then wait for the lock, and Pleroma discards them after five attempts. Apollo therefore builds Pleroma itself, and a Pleroma update can break the patch. Without the step, the largest table would grow without bound. Batches of raw SQL beside Pleroma’s task would bypass the application’s tools.

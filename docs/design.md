# Design

[Repository overview](../README.md) · [Development](development.md) · [Services](services.md) · [Security](security.md)

The reasons behind the security measures are in [Security](security.md).

## Goals

1. Apollo is secure enough for a server on the public internet with one operator.
2. The repository describes the whole server declaratively. Application data, secrets, and the provider accounts remain outside the repository.
3. The repository and the backups reproduce Apollo on a new server.
4. The configuration is simple: every part has to justify its maintenance work.
5. The repository is public. It serves as a showcase and contains no secrets or personal details.

## Repository

- The repository configures one host and uses no framework. Option APIs (`options.apollo.*`), flake-parts, and deployment tools such as colmena or deploy-rs pay off with several hosts or remote builds, but Apollo builds its own system, and the flake has few outputs. The shared values, Apollo’s addresses and the WireGuard network, are in the plain file [host.nix](../host.nix), which modules and tests import.
- The network has two definitions: the initrd configures its address with systemd-networkd, and the running system uses NixOS’ scripted networking. Both read the same values, so only a few lines of structure repeat. One networkd definition for both would replace the network stack of the running system, and Apollo is only reachable through that network stack. The two definitions also differ on purpose: the initrd has no IPv6.
- Each service module owns its service. It declares the package, sandbox, virtual host, database, persisted paths, and secrets of the service, and removing the module’s import removes the service.
- All imports are explicit. `configuration.nix` lists every system module and every service module, system modules first, and a module imports only its own parts, such as its sandbox file. The NixOS modules of the flake inputs are imported by `configuration.nix` (authentik-nix and impermanence), the secrets module (sops-nix), and the storage module (disko). An automatic import of whole directories would hide the list of enabled modules.
- The repository has no hardening directory. Each hardening measure is in the module of the protected part: a sandbox in the module of its service, the SSH limits in the SSH module. Only the kernel settings have a module of their own.
- The DNS records are in the repository. [DNSControl](https://docs.dnscontrol.org/) applies the zones in [dns/](../dns/) from the [operator’s machine](operations.md#dns) and shows every change before it applies the change. NixOS modules that generate zones pay off with many hosts, but Apollo has one list of web hosts, which a flake check compares with the virtual hosts.
- The application settings are in Nix. Where an application can store its settings in a database, the configuration disables or replaces this storage:
  - Pleroma ignores its database configuration.
  - Authentik’s applications come from a blueprint.
  - A one-shot unit sets Nextcloud’s login.
  - Vaultwarden has no admin page.

## Updates and deployment

- Apollo updates nixpkgs and the websites [every six hours](operations.md#automatic-updates) and switches to the new system without review, so security fixes arrive within hours. A release branch of nixpkgs only advances after its packages passed their builds and tests, and the websites are packages that Nix builds in the sandbox. The upgrade journal records every changed revision and every changed package.
- Apollo pins the inputs that provide NixOS modules, uses a third-party binary cache for Authentik, and has no CI workflow with write access, for the reasons in [Updates and inputs](security.md#updates-and-inputs).
- The operator reboots Apollo manually. The ZFS passphrase is entered over SSH, so Apollo can’t reboot unattended, and a weekly [check](monitoring.md) sends a mail while a reboot is due.
- The operator deploys reviewed commits from `main` manually, after CI passed. In the automatically updated inputs, Apollo’s lock file is newer than the lock file in Git, and CI checked no push with that combination.
- The [scheduled CI runs](development.md#validation), which update the same inputs as Apollo, send a warning and don’t block an upgrade. Apollo installs the upgrade in any case and can already run the failed revision. A rule that holds upgrades back until a check passed would delay security fixes, and an unreliable test could then block the fixes too.
- The VM tests take the packages of `x86_64-linux` or `aarch64-linux`. A machine with an ARM processor runs ARM test machines with hardware support, and no x86 test machines. It runs the tests with `aarch64-linux` test machines, without a push and a CI run, and CI stays the only test of Apollo’s architecture.
- On macOS, the test driver and QEMU of a VM test run on macOS itself. The alternative runs the complete test on a Linux builder. If that builder is a virtual machine, the test machines inside it boot slowly, and the test driver stops a test whose machine boots too slowly. `disk-layout` and `gatus-config` [still need the builder](development.md#validation).
- Apollo runs no tests. It is a virtual machine whose memory budget covers only the services, and it would have to build every test itself. A test that fails under load would block the upgrade.
- `stateVersion` stays `23.11`. The value pins defaults that depend on the creation time of the data, such as Vaultwarden’s data directory, and doesn’t name the release in use. A change of the value would silently move data paths.
- The websites have their own nixpkgs. Nix builds each website input with the locked nixpkgs of that input, so Apollo’s updates can’t break the websites.
- Nginx accepts only TLS 1.3, because only TLS 1.3 has the hybrid key exchange.
- MAS has a file setting for each of its secrets. systemd passes each sops secret to MAS as a credential, and all other MAS settings are in Nix. A sops template for a second configuration file was rejected: no secret needs one, and it would split MAS’s settings over two files.
- The operator uses Actual’s web app, which the server provides in its own version. Actual’s desktop app refuses a server that is older than the app, and the server gets a new version only with a NixOS release. A second nixpkgs input would follow Actual’s monthly releases, but it costs a download and an evaluation at every update.

## Data, backups, and monitoring

- [Backups](backups.md) and [alerts](monitoring.md) use upstream modules instead of custom code.
- [Gatus](monitoring.md#checks-from-outside) checks the web hosts from the monitoring host, a machine outside Apollo, because Apollo’s own alerts don’t detect a service that runs but is broken for users. The monitoring host isn’t part of this repository, which declares the container and not the machine. The Gatus checks are in [gatus/](../gatus/), because they follow the virtual hosts. Gatus stores nothing, and the monitoring host has no state for a backup. A dashboard or metrics on Apollo would fail together with Apollo.
- The backups contain database dumps instead of the live cluster, and a restore needs no PostgreSQL of the same version. The dumps only exist while the backup runs, so the local snapshots don’t keep a week of dumps.
- The backups have off-site copies. The Storage Box keeps snapshots that Apollo can’t delete. The local snapshots let the operator undo a mistake and are not a backup.
- Nginx keeps no access log. Nobody reads access logs here, and they would hold the address of every visitor. The personal website [counts page views](services.md#http-routing-and-limits) without the address and without the user agent, which is enough for trends.
- The logs stay in the journal, and the nightly backup copies them to the Storage Box. Central logging would add little for one host.
- The operator does a major PostgreSQL upgrade with a dump and a restore, which also reclaims space.
- Synapse needs a database with the collation `C`, which declarative provisioning can’t create. The Synapse module creates the database when PostgreSQL initializes a new cluster. `initialScript` takes a single file, and only one module can set this option. If a second service needs its own database setup, move the script to the PostgreSQL module.
- Apollo runs Pleroma, not Akkoma. Akkoma integrates better with NixOS, but a migration to Akkoma is large and one-way.
- Pleroma’s own task prunes old remote posts every month, and a patch makes this task delete the orphaned activities in batches. Unpatched, Pleroma deletes them in one transaction, and each deleted post [locks the counter of its instance](development.md#pitfalls) until the transaction ends. New posts of that instance then wait for the lock, and Pleroma discards them after five attempts. Because of the patch, Apollo builds Pleroma itself, and a Pleroma update can break the patch. Without the deletion step, the largest table would grow without bound. Batches of raw SQL next to Pleroma’s task would bypass the application’s tools.
- Pleroma 2.12.0 is a security release that Apollo’s nixpkgs doesn’t have yet, and the Pleroma module builds the package files of the nixpkgs pull request with Apollo’s nixpkgs. A version comparison takes nixpkgs’ own package when that package is new enough. The module fetches the commit itself. A flake input for the commit would fail the weekly check of the pinned inputs, which compares each pinned input with its branch.

# Apollo NixOS configuration

This repository is the complete, public configuration of Apollo, a personal NixOS server. The files in this repository define the whole server, from its disk layout to the sandbox of each service.

## Why NixOS

Tools like Ansible describe steps that change the existing state of a server. The steps never cover everything. A manual fix, a package of a removed role, or an outdated configuration file stays on the server. Over time, the server drifts away from its playbooks. NixOS builds the entire system from one configuration instead:

- Apollo doesn’t drift. Every boot resets Apollo’s root file system to an empty snapshot. Only the state that the configuration persists explicitly survives the reset. An undeclared file is therefore gone after the next boot.
- Updates are safe. Every change builds a complete new system next to the running system. A failed build changes nothing. NixOS keeps the earlier systems bootable, so one command or the boot menu undoes a bad update.
- The inputs are pinned. [flake.lock](flake.lock) pins every input, so a checkout evaluates to the same system on any machine. The pins cover more than nixpkgs. The websites are flakes in their own repositories, and Nix pins and builds them like any other package.
- VMs test the configuration. The [tests](tests/) boot the real modules in throwaway virtual machines. The tests check the security measures, backup and restore, the installation onto the declared disk layout, and the remote unlock after a reboot. One test boots the complete configuration and requests every web host. CI runs the tests and builds the system on every push.
- Each service is self-contained. A [service module](modules/services/) declares everything of its service: package, sandbox, virtual host, database, persisted directories, and secrets. Removing the module’s import removes the service. Only the data of the service remains on the disk.
- The DNS records are in the repository. [dns/](dns/) holds the records of all zones. [DNSControl](https://docs.dnscontrol.org/) shows every change before it applies the change, and deletes undeclared records. A flake check fails while the DNS hosts differ from the Nginx virtual hosts or from Apollo’s addresses. A change that adds or removes a service therefore needs the matching DNS record.
- Security is code. The hardening is part of the configuration, not a one-time checklist. [Security](docs/security.md) describes every measure:
  - Services run in systemd sandboxes with system call filters, minimal privileges, and a read-only system. A service reaches the WireGuard network only if its unit allows that, and the databases have no network at all.
  - The kernel runs with hardened settings. Unused kernel interfaces, such as io_uring, are switched off.
  - SSH and Authentik’s administrator logins only work through WireGuard. SSH accepts only keys and only a post-quantum key exchange.
  - sops encrypts the secrets with post-quantum age keys. The secrets are therefore in this public repository, next to the configuration that uses them.

Nix takes longer to learn than something like Ansible. In exchange, many mistakes appear as evaluation errors, build errors, or failing VM tests before anything changes on the server. It’s like having all the verification powers that we know from programming, test-driven development and so on, but applied to server deployment.

## Documentation

- [Design decisions](docs/design.md)
- [Security](docs/security.md)
- [Development and testing](docs/development.md)
- [Services and host settings](docs/services.md)
- [Storage and persistent state](docs/storage.md)
- [Secrets and identities](docs/secrets.md)
- [Backup operation](docs/backups.md)
- [Monitoring](docs/monitoring.md)
- [Deployment and routine operations](docs/operations.md)
- [File and server recovery](docs/recovery.md)
- [PostgreSQL restoration](docs/postgresql-restore.md)

## Repository layout

| Path | Purpose |
| --- | --- |
| [AGENTS.md](AGENTS.md) | Rules for contributors and coding agents |
| [flake.nix](flake.nix), [flake.lock](flake.lock) | System output and pinned inputs |
| [configuration.nix](configuration.nix) | Module imports and time zone |
| [hardware-configuration.nix](hardware-configuration.nix) | Generated hardware settings |
| [host.nix](host.nix) | Apollo’s addresses and the WireGuard network. Modules and tests import this file. |
| [modules/system/](modules/system/) | Apollo itself: boot, disk layout, persistence, kernel, network and access, users, Nix, secrets, backups, monitoring, and automatic updates |
| [modules/services/](modules/services/) | One module per service, or a directory for a service with several files. Each module declares its virtual host, database, persisted state, secrets, and sandbox. The shared services Nginx and PostgreSQL are here too. |
| [dns/](dns/) | DNS records of the three zones for DNSControl, and the list of web hosts. A flake check compares this list with the virtual hosts. |
| [advisories/](advisories/) | Watch list and script for new vulnerabilities of the exposed components. A flake check compares the hosts of the components with the DNS hosts. |
| [gatus/](gatus/) | Gatus configuration for a machine outside Apollo. Gatus requests every web host like a user. A flake check compares the checked hosts with the DNS hosts. |
| [lib/](lib/) | Shared Nginx header snippets |
| [tests/](tests/) | NixOS VM tests and a test of the generated Nginx configuration. The VM tests boot the complete configuration, install on the disk layout, and unlock the encrypted pool over SSH. They also cover hardening, post-quantum secrets, backup and restore, the Authentik and Nextcloud sandboxes, and Pleroma with its command line. |
| [.github/workflows/](.github/workflows/) | CI: secret scan, tests, link check, and system build on every push. A second workflow reports new vulnerabilities. |

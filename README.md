# Apollo NixOS configuration

This repository is the complete, public configuration of Apollo, a personal NixOS server, from its disk layout to the sandbox of each service.

## Why NixOS

Tools like Ansible describe steps that change the existing state of a server, and the steps never cover everything: a manual fix, a package of a removed role, or an outdated configuration file stays on the server. Over time, the server drifts away from its playbooks. NixOS builds the entire system from one configuration instead:

- Apollo doesn’t drift. Every boot resets the root file system to an empty snapshot, and only the state that the configuration [persists explicitly](docs/storage.md) survives the reset.
- Updates are safe. Every change builds a complete new system next to the running system, and a failed build changes nothing. NixOS keeps the earlier systems bootable, so a bad update is undone with one command or from the boot menu.
- The inputs are pinned. [flake.lock](flake.lock) pins every input, so a checkout evaluates to the same system on any machine. This includes the websites, which are flakes in their own repositories and are built like any other package.
- VMs test the configuration. The [tests](docs/development.md#tests) boot the real modules in throwaway virtual machines and check the security measures, backup and restore, the installation onto the declared disk layout, and the remote unlock after a reboot. One test boots the complete configuration and requests every web host. CI runs the tests and builds the system on every push.
- Each service is self-contained. A [service module](modules/services/) declares everything of its service: package, sandbox, virtual host, database, persisted directories, and secrets. Removing the module’s import removes the service, and only its data remains on the disk.
- The DNS records are in the repository. [dns/](dns/) holds the records of all zones, and [DNSControl](https://docs.dnscontrol.org/) shows every change before it applies the change and deletes undeclared records. A flake check fails while the DNS hosts differ from the Nginx virtual hosts or from Apollo’s addresses.
- Security is code. The [hardening](docs/security.md) is part of the configuration, not a one-time checklist:
  - Services run in systemd sandboxes with system call filters, minimal privileges, and a read-only system. A service only reaches the WireGuard network if its unit allows that, and the databases have no network at all.
  - The kernel runs with hardened settings, and unused kernel interfaces, such as io_uring, are switched off.
  - SSH and Authentik’s administrator logins only work through WireGuard. SSH accepts only keys and only a post-quantum key exchange.
  - sops encrypts the secrets with post-quantum age keys, so they are in this public repository, next to the configuration that uses them.

Nix takes longer to learn than something like Ansible. In exchange, many mistakes appear as evaluation errors, build errors, or failing VM tests before anything changes on the server. It’s like having all the verification powers that we know from programming, test-driven development and so on, but applied to server deployment.

## Documentation

- [Design decisions](docs/design.md)
- [Security](docs/security.md)
- [Development and testing](docs/development.md)
- [Services and host settings](docs/services.md)
- [Storage and persistent state](docs/storage.md)
- [Secrets and identities](docs/secrets.md)
- [Backups](docs/backups.md)
- [Monitoring](docs/monitoring.md)
- [Deployment and routine operations](docs/operations.md)
- [File, database, and server recovery](docs/recovery.md)

## Repository layout

| Path | Purpose |
| --- | --- |
| [AGENTS.md](AGENTS.md) | Rules for contributors and coding agents |
| [flake.nix](flake.nix), [flake.lock](flake.lock) | System output and pinned inputs |
| [configuration.nix](configuration.nix) | Module imports and time zone |
| [hardware-configuration.nix](hardware-configuration.nix) | Generated hardware settings |
| [host.nix](host.nix) | Apollo’s addresses and the WireGuard network. Modules and tests import this file. |
| [modules/system/](modules/system/) | Apollo itself: boot, disk layout, persistence, kernel, network and access, users, Nix, secrets, backups, monitoring, and automatic updates |
| [modules/services/](modules/services/) | One module per service, or a directory for a service with several files. `matrix/` holds the modules of Synapse, Matrix Authentication Service, and Element Web. Each module declares its virtual host, database, persisted state, secrets, and sandbox. The shared services Nginx and PostgreSQL are here too. |
| [dns/](dns/) | DNS records of the three zones for DNSControl, the MX hosts of mailbox.org, which the MTA-STS policies also name, and the list of web hosts. A flake check compares this list with the virtual hosts. |
| [advisories/](advisories/) | Watch list and script for new vulnerabilities of the exposed components. A flake check compares the hosts of the components with the DNS hosts. |
| [gatus/](gatus/) | Configuration of Gatus, which requests every web host like a user from a machine outside Apollo. A flake check compares the checked hosts with the DNS hosts. |
| [lib/](lib/) | Code that several modules or tests import: the Nginx header snippets, Authentik’s blueprint directory, and the unit of the checks for rejected connections |
| [tests/](tests/) | NixOS VM tests and a test of the generated Nginx configuration. The VM tests boot the complete configuration, install on the disk layout, and unlock the encrypted pool over SSH. They also cover hardening, post-quantum secrets, backup and restore, the Authentik and Nextcloud sandboxes, and Pleroma with its command line. |
| [.github/workflows/](.github/workflows/) | CI: secret scan, tests, link check, and system build on every push. A second workflow reports new vulnerabilities. |

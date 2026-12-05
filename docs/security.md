# Security

[Repository overview](../README.md) · [Design](design.md) · [Services](services.md) · [Secrets](secrets.md) · [Monitoring](monitoring.md)

Apollo is a server on the public internet with one operator. While Apollo runs, the firewall opens three ports to the internet. Nginx listens on two of them. Nginx terminates HTTPS, serves the static sites itself, and passes the other requests to the applications. Those applications are Nginx’s backends. Several applications sign their users in through Authentik, the identity provider. WireGuard, a VPN, listens on the third port. A WireGuard peer reaches Apollo through an encrypted tunnel. SSH and the administration pages of Authentik and Pleroma accept connections only from this tunnel.

Any of these applications can have a flaw. If an attacker takes over one service, three layers limit the damage: kernel settings, a systemd sandbox for each service, and network restrictions. [tests/hardening.nix](../tests/hardening.nix) checks the measures for SSH, the firewall, the resolver, Nginx, and the kernel in a VM. [Development](development.md#tests) describes the other tests.

## Security by design

The attack surface is every part of Apollo within reach of an attacker. Where several solutions work, Apollo prefers the solution that adds nothing to the attack surface or that removes a part of it. Each of the following choices leaves a risky part out, so that part needs no protection:

- The databases need no passwords. PostgreSQL has no network and listens only on a Unix socket. PostgreSQL accepts only peer authentication: the kernel reports the user of the connecting process. Each service user may open only the database with its own name. A password therefore gives no access, and no module stores one. A Unix socket is also faster than a TCP connection.
- Every boot resets the root file system to an empty snapshot. Only the persistent paths survive the reset, so a file outside these paths is gone after a reboot. [Storage](storage.md#filesystems-and-boot) describes the reset.
- The application settings are in Nix. Pleroma ignores the settings in its database, and Vaultwarden has no admin page. An administrator login therefore can’t change the configuration of these two applications. A blueprint defines Authentik’s applications. [Design](design.md#repository) lists every case.
- Nginx serves the static sites and Element Web from the Nix store. The Nix store is read-only, and these sites need no application server.
- Nginx keeps no access log. An access log would hold the address of every visitor.
- Pleroma creates no previews of remote media. A preview needs image and video decoders for files from other servers. Clients load the proxied original instead, which is larger than a preview.
- Pleroma starts no image decoder for an upload. An upload filter in Pleroma’s own code removes the GPS tags from most uploaded images and reads only the metadata of a file. [Services](services.md#http-routing-and-limits) lists the image types that keep their tags.

## Access

### SSH

SSH accepts connections only from the WireGuard tunnel. The firewall opens the SSH port only on the WireGuard interface, and the `AllowUsers` setting also refuses other addresses.

[SSH](../modules/system/ssh.nix) accepts one user, `mcp`, with keys declared in Nix. Public-key authentication is the only method, and a post-quantum hybrid is the only key exchange. All forwarding is disabled. SSH logs key fingerprints. Every login sends a mail. [Detection](#detection) explains the reason for this. The normal root password is locked.

Each WireGuard peer has a preshared key in addition to its key pair. The preshared key protects the tunnel against future quantum computers.

One SSH server is public, and only during boot. ZFS encrypts the disk, so every boot needs the passphrase from the operator. The initrd asks for the passphrase. The initrd is the small system that starts the real one, and it has no WireGuard. The operator therefore connects to a separate SSH server on TCP `2222`. This server offers the same key exchange. A login with one of its keys only shows the passphrase prompt. The initrd has no firewall. [Operations](operations.md#remote-unlock) describes the unlock.

### Administration

Authentik and Pleroma accept their administrators only from WireGuard addresses.

Authentik calls its administrators superusers. Authentik’s admin gate denies a superuser who signs in or recovers a password from outside the WireGuard network. Authentik ends a superuser’s session as soon as the IP address of the session changes. For emergencies, `sudo ak create_recovery_key 1 USERNAME` on Apollo creates a one-time login link.

API tokens and app passwords don’t pass the login flow. Nginx therefore refuses requests to Authentik’s API that carry an `Authorization` header from outside the WireGuard network.

Nextcloud has no local administrator. Authentik’s superusers are Nextcloud’s administrators, so the admin gate covers them too. If Authentik is down, the operator uses `nextcloud-occ` on Apollo.

Pleroma serves its admin API, admin frontend, and dashboards only to WireGuard addresses. Their paths are `/api/v1/pleroma/admin`, `/pleroma/admin`, `/pleroma/live_dashboard`, and `/pleroma/oban`.

A client reaches these pages with a WireGuard address in one of two ways. For Authentik, Apollo’s resolver gives WireGuard clients the tunnel address of `idp.ncrypt.at`. Only navigation-only hosts, which a browser only opens directly, get a tunnel address in DNS. Browsers ask the user before a public page loads resources from a private address. Hosts whose pages embed resources, such as Pleroma’s, keep their public address. A client therefore has to route all its traffic through the tunnel to use Pleroma’s admin paths. [WireGuard peers](operations.md#wireguard-peers) lists the client settings for both ways.

Synapse, Pleroma, and Vaultwarden have public registration disabled. In Vaultwarden, organization admins invite new users by email. Vaultwarden has no admin page. Pleroma ignores settings stored in its database, so its admin interface can’t change the configuration.

### Client addresses

An application behind Nginx sees only the connection from Nginx. The application learns the client’s address from the `X-Forwarded-For` header. A client can send this header too. The applications read the header in different ways, so Nginx prepares the header for each application:

- Authentik and Synapse take the first entry. Nginx therefore replaces the header for them instead of appending to it.
- Actual and MAS, the Matrix Authentication Service, skip the entries from trusted proxies and take the last remaining entry. They trust only loopback addresses, the addresses of the machine itself.
- Nextcloud trusts loopback addresses as well: its push daemon forwards its clients’ addresses and reaches Nextcloud through Nginx on loopback.
- The photo proxy’s upstream gets the appended header, which is correct for the same kind of backend.

## Network

The firewall is nftables. It allows this traffic:

| Traffic | Allowed |
| --- | --- |
| From the internet | TCP `80` and `443` for Nginx, UDP `51820` for WireGuard |
| From the tunnel, `wg0`, only | TCP `22` for SSH, TCP and UDP `53` for the resolver |
| Forwarded through Apollo | Only from `wg0` to `ens3`, the public interface, and the replies |
| Started by Nginx’s user | Only connections to its backends |
| On loopback | New TCP connections only where a [rule](../modules/system/loopback.nix) allows the client’s user and the port, and for root |

WireGuard peers therefore reach Apollo and the internet, but not each other.

The firewall drops a packet unless the route to its source address leaves through the interface of the packet. A packet with a tunnel address therefore arrives only through the tunnel.

A service reaches the WireGuard network only if its systemd unit allows that. PostgreSQL and Redis have no network at all, and their clients use Unix sockets. The [applications table](services.md#applications) lists the disabled interfaces and the loopback-only interfaces of each application.

The name service cache is a daemon that would otherwise look host names up for every process. Here it answers no host lookups. Each process therefore resolves host names itself, within the limits of its unit and the firewall.

### Nginx’s own connections

Nginx holds every TLS key and reads all traffic. Nginx only needs to open connections to its backends. Some exploits need more: the Nginx worker has to connect back to the attacker or fetch more code.

A firewall rule therefore logs and rejects every other connection from Nginx’s user, to the internet and to the resolver on loopback. Such a connection has almost no innocent cause, so a check sends a mail about it. The rule reads the backends from the `proxyPass` addresses of the virtual hosts, so a new `proxyPass` address needs no rule.

The rule doesn’t stop an attacker from reading keys or traffic over the attacker’s own incoming connection.

### Backends behind Nginx

Every local process can connect to a loopback port. A process that connects directly bypasses Nginx’s limits and can send forwarding headers of its choice.

A backend with Nginx as its only client therefore listens on a Unix socket instead. Only members of Pleroma’s group can open Pleroma’s socket, and Nginx is the only other member. Nextcloud’s PHP-FPM and push daemon use the sockets of their NixOS modules.

The other backends keep a loopback port:

- Synapse and MAS call each other and only speak HTTP over TCP for these calls, so each keeps a loopback port.
- Nginx uses the same MAS port. A second listener would gain MAS nothing, because Nginx limits none of MAS’s paths.
- Synapse’s port serves the client API. Synapse also has a socket for Nginx, like Pleroma’s, and believes forwarding headers only on that socket.
- Authentik’s server offers a Unix socket only in its temporary directory, next to its internal sockets and keys.

A firewall rule therefore rejects every new TCP connection on loopback without an allowing rule. Each service module allows the connections of its service, by the client’s uid and the port: Nginx to its backends, Synapse to MAS, Pleroma to its Erlang ports. Every process may connect to the resolver and to Nginx. Root may connect to every port, so the operator can test a backend directly.

If a rule is missing, the service fails, and no port stays open by mistake. The whole-system test boots the complete configuration in a VM and fails when the firewall rejected a connection of a service. No test covers units started by timers, so a check sends a mail when the firewall rejected a connection on loopback.

The rule for MAS also allows two other services. MAS runs as a dynamic user: systemd assigns the uid when the service starts, so MAS has no fixed uid. The rule therefore names systemd’s whole uid range for dynamic users. Actual and Authentik are dynamic users too, so they can also connect to Synapse’s port. Synapse believes no forwarding headers on that port.

systemd can add a unit’s uid to a firewall set, and a rule with such a set would be exact. NixOS deletes the table and creates it again with every firewall reload, and the set is then empty. Encrypting the loopback traffic would add nothing: only root can read that traffic, and root can read the keys too.

## Sandboxes

systemd starts every service and can remove privileges and access from it. Internet-facing services run with these limits:

- System call filters. The kernel kills a process that makes a call outside the filter.
- Minimal capabilities. A capability is one part of root’s privileges, and each service holds as few as possible.
- A read-only system.

`MemoryDenyWriteExecute` breaks JIT compilers, so only services without a JIT compiler have this setting. The Erlang VM needs a JIT compiler. Small helper units and units that need root by design have no sandbox. [Development](development.md#sandboxing-services) describes how to write a sandbox.

## Kernel

A hardening profile switches many settings on at once. The hardened profile of NixOS and locked kernel modules break ZFS, WireGuard, NAT, and PHP. The table in [Not used](#not-used) explains the reason for each rejected measure. Apollo sets single settings instead and disables unused kernel interfaces. The [kernel settings](../modules/system/kernel.nix):

- Hide kernel pointers and logs from unprivileged users.
- Restrict ptrace, BPF, and writes through `/proc/PID/mem`.
- Ignore ICMP redirects and source routing.
- Keep slab caches apart.
- Store no memory dumps of crashed processes.
- Disable kexec, hibernation, io_uring, 32-bit system calls, and debugfs.
- Disable the automatic loading of unused network protocols, the kernel’s crypto sockets (AF_ALG), and line disciplines.

## HTTP

Nginx serves every host over HTTP/1.1 only. Nginx offers neither HTTP/2 nor HTTP/3, so clients reach one request parser. No service needs the newer protocols. HTTP/1.1 is slower: a browser opens several connections per host instead of one.

Nginx closes requests for unknown host names, including bare IP addresses, without a response. Nginx also rejects the TLS handshakes of such requests, so it reveals no certificate.

Every host sends HSTS, the header that tells a browser to use HTTPS only. On proxied hosts Nginx adds the header to all responses, including its own redirects and errors, and drops the backend’s copy. The [whole-system test](../tests/apollo.nix) counts the header on every host.

Nginx rate-limits login form submissions per client, to 10 per minute with a burst of 20. A client is an IPv4 address or an IPv6 /64. The limit covers Authentik’s flow executor, Vaultwarden’s token endpoint, and Nextcloud’s `/login`. Nginx counts only POST requests and answers a request over the limit with 429. The applications also throttle logins themselves.

Every host serves `/.well-known/security.txt` with the contact `security@ncrypt.at`. The [Nginx module](../modules/services/nginx.nix) adds the file to every virtual host of every module. The module sets the expiry date a year after the date of the nixpkgs revision, so automatic updates keep the date current.

### Content-Security-Policy

A `Content-Security-Policy` tells the browser which resources a page may load. The author of the pages knows these resources. Nginx therefore sends a policy in three cases only:

- The hosts that serve no pages get a policy without scripts.
- `wtcvss.mkoppmann.at`, the CVSS site, gets its own policy.
- Element Web gets its framing rule.

The proxied applications send their own policy. A second policy from Nginx could only narrow the application’s policy and would break with the application’s upgrades. The pages of `www.mkoppmann.at` carry their policy in the page, with the hashes of their scripts. A policy in the page can forbid everything except framing, so `X-Frame-Options` denies framing. Redirects and JSON responses get no policy, because they have nothing to protect.

## Secrets

The secrets are in this public repository, encrypted. sops encrypts them to two recipients, the admin key and Apollo’s host key. sops-nix decrypts them on Apollo. Both keys are post-quantum keys of age, the encryption tool behind sops here. Recipients derived from SSH host keys would be classical keys and would cap the security of all secrets.

The admin key exists only in KeePass, the operator’s password database, never as a file. If a secret already exists as plaintext on Apollo, the operator encrypts it there with the host key. The plaintext never leaves the server. Coding agents work on this repository and never see secret values.

Every user can read Nix-store files, so no Nix expression contains a secret value. A `path:` build copies untracked files into the store. [Operations](operations.md#deployment) therefore forbids such builds. Two checks catch mistakes: CI scans the Git history for secrets, and a flake check fails if a file in `secrets/` is not encrypted.

INWX is the registrar and DNS host of the domains. Its credentials are encrypted to the admin key only, so CI and Apollo can’t change records. An attacker who can change the records can obtain certificates and receive mail for the domains. [Operations](operations.md#dns) describes DNSSEC and the CAA records.

[Secrets](secrets.md) lists the keys and credentials and describes how to edit them.

## Updates and inputs

Automatic updates install nixpkgs’ security fixes within hours. [Design](design.md#updates-and-deployment) describes these updates.

Apollo doesn’t update four inputs automatically: `authentik-nix`, `sops-nix`, `impermanence`, and `disko`. They provide NixOS modules, which run as root, from branches that nobody reviews for Apollo. The operator changes a pinned input only with a reviewed commit to the lock file. The cost: Apollo gets a fix from a pinned input only after the operator updated that input. A weekly check sends a mail with the newer commits of these inputs. A daily check sends a mail when authentik-nix offers a newer Authentik.

A binary cache supplies prebuilt packages. Apollo needs a long time to build Authentik, so Nix may fetch Authentik from the nix-community cache, a third party. Nix asks cache.nixos.org first. The accepted risk is that the nix-community cache can supply any path missing from cache.nixos.org.

No CI workflow writes to the repository. A scheduled workflow could commit the lock file after its tests, but it would need write access. An attacker in control of such a workflow could then change Apollo. The scheduled checks only read the repository.

A fix can need days to reach nixpkgs’ stable branch, and some vulnerabilities need a mitigation before a fix exists. A workflow therefore reports new vulnerabilities of the exposed components, and an agent-based scheduled task checks each report against Apollo’s configuration. [Monitoring](monitoring.md#new-vulnerabilities) describes this watch. The watch only sends alerts: the operator writes and deploys every mitigation. Two alternatives were rejected. A task that opens pull requests with mitigations would read text from attackers and write configuration that runs as root. A deploy from the operator’s phone would save a few hours, and the gap between an advisory and its fix lasts days. The workflow writes only issues in a private repository, with a token that has no other permission.

The user `deploy`, which has no login, owns Apollo’s checkout. Git commands in the checkout run as `deploy` through sudo, so a change to the checkout takes the sudo password. [Operations](operations.md#deployment) describes the commands.

## Detection

A failure mail reports a broken service. It doesn’t report an intruder. Three events are rare on Apollo, so each one sends a mail:

- An SSH login.
- A superuser login in Authentik.
- A change to Authentik’s accounts or configuration.

PAM, the system’s login framework, sends the mail about an SSH login before the session opens. A check of the journal, like the checks for rejected connections, would send the mail minutes later. Root could stop the check in that time. Such a check would also leave a failed unit after every login of the operator.

Authentik reports every change made by a request, not a list of object types. The admin gate depends on groups, flows, and policies as much as on applications, providers, and tokens. A list would miss the next new type. The cost is a mail when a user changes a password or adds a device. One change sends no mail: a change to an existing device for the second factor. Every login with a code makes such a change.

A blueprint is a file that declares objects for Authentik. The alerts have a blueprint of their own, so the Authentik test loads the alerts without the applications and their secrets.

[Monitoring](monitoring.md#logins-and-changes) lists the events and the mails. The table in [monitoring](monitoring.md) also has the checks for connections rejected by the firewall.

## Data at rest

ZFS encrypts the pool, which holds everything except the boot partition. The encryption protects disks at rest. It doesn’t protect against a provider with access to the running machine.

- The pool’s passphrase is not in the repository. The operator enters the passphrase at every boot. [Operations](operations.md#remote-unlock) describes the unlock.
- The initrd’s SSH host key may reside on the ESP, the unencrypted boot partition. [Secrets](secrets.md#identity-and-shared-keys) describes this key.
- Borg, the backup program, encrypts the backup repository. The repository is off-site on the Storage Box, and Apollo can’t delete the Storage Box’s snapshots. [Backups](backups.md#repository) lists the settings of the repository.
- Requests from outside can fill two datasets. Quotas keep those datasets away from the applications’ data. [Storage](storage.md#filesystems-and-boot) lists the quotas.

## Cryptography

A future quantum computer could break today’s public-key cryptography. An attacker can record encrypted traffic now and decrypt it with such a computer later. Apollo therefore protects SSH, WireGuard, and the secrets in the repository against such a computer. SSH uses a hybrid key exchange. A hybrid combines a post-quantum algorithm with a classical algorithm and stays secure while one of the two holds. HTTPS uses a hybrid only with a client that supports it.

The signatures and certificates are still classical. A signature has to hold only at the time of the connection. A future quantum computer therefore can’t forge a signature for a connection of today. Symmetric encryption with 256-bit keys needs no replacement.

In this table, “Symmetric” marks a use without public-key cryptography. “Not configured” marks a use with the defaults of the software.

| Use | Cryptography | Post-quantum |
| --- | --- | --- |
| SSH key exchange, also for the remote unlock | Only the hybrids `mlkem768x25519-sha256` and `sntrup761x25519-sha512`. Two tests check that SSH refuses a classical key exchange. | Yes |
| SSH host keys and the operator’s key | Ed25519 | No |
| WireGuard | The key exchange of WireGuard is classical. A preshared key for each peer protects recorded traffic. | Yes, through the preshared key |
| Secrets in the repository | sops with post-quantum age keys from `age-keygen -pq` | Yes |
| HTTPS key exchange | Nginx’s list of groups is the hybrid `X25519MLKEM768`, then `X25519`, `P-256`, and `P-384`. The list comes from the recommended TLS settings of NixOS. Nginx accepts only TLS 1.3, because TLS 1.2 has no hybrid. A resumed session gets a new key exchange, and Nginx accepts no early data. A session ticket therefore decrypts no recorded session. A [test](../tests/nginx-config.nix) fails if the list differs from this row or if the configuration sets early data, and the [whole-system test](../tests/apollo.nix) fails if Nginx accepts TLS 1.2. | Only with a client that supports the hybrid |
| HTTPS certificates | ACME certificates with ECDSA P-256 keys, the default of NixOS. The same test fails if a certificate has another key type. | No |
| Disk | ZFS with `aes-256-gcm` and a passphrase | Symmetric |
| Backup repository | Borg with `repokey-blake2` and a passphrase | Symmetric |
| SSH connection to the Storage Box | The Storage Box has an Ed25519 host key. The configuration sets no key exchange for this connection. | Not configured |
| DNS zones | INWX signs the zones with DNSSEC | No |
| DKIM keys of the mail providers in the DNS zones | RSA | No |
| Packages from the binary caches | Each cache signs its packages with an Ed25519 key, and Nix verifies the signature | No |
| Outgoing TLS for mail, healthchecks.io pings, DNS over TLS, ACME, and Nix’s downloads | The defaults of each client | Not configured |
| Keys of the applications, such as Synapse’s signing keys and Authentik’s token signing key | Each application chooses its algorithms | Not configured |

## Not used

Apollo doesn’t use these measures:

| Measure | Reason |
| --- | --- |
| NixOS hardened profile, locked kernel modules | Break ZFS, WireGuard, NAT, and PHP |
| `linux-hardened` | Not in nixpkgs |
| Kernel lockdown, enforced module signatures | NixOS kernels are built without module signing, and ZFS is an external module |
| `init_on_free`, panic on oops | Cost with ZFS and PostgreSQL. Every panic would need a remote unlock. |
| Extra compiler hardening | Every package would lose the binary cache and build on Apollo |
| System-wide hardened allocator | The exposed runtimes use their own allocators. Risk of slowdowns and breakage. |
| fail2ban | Nginx rate-limits the login endpoints, and the applications throttle logins themselves |
| nix-mineral as an input | Desktop-oriented defaults, written for unstable, and another module input to review. The kernel settings here are set individually. |
| Vulnerability scanners on the closure | Name and version matching is noisy, and nixpkgs’ fixes reach Apollo within hours anyway. The pinned inputs have their own checks against their branches. The [advisory watch](monitoring.md#new-vulnerabilities) covers only the exposed components. |
| Hiding addresses and host names | No security gain |
| A `Content-Security-Policy` header from Nginx on every host | Each application sends the policy for its own pages. [Content-Security-Policy](#content-security-policy) explains the reasons for this. |

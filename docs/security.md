# Security

[Repository overview](../README.md) · [Design](design.md) · [Services](services.md) · [Secrets](secrets.md) · [Monitoring](monitoring.md)

Apollo is a personal server that hosts services for friends and family. Most services need to be available on the internet.

Three ports are open to the internet: 80 and 443 for Nginx, 51820 for WireGuard. Nginx terminates HTTPS and acts as reverse proxy to the backend applications. WireGuard is used as VPN. During boot, port 2222 is open instead, for the SSH server of the [remote unlock](operations.md#remote-unlock).

Several applications use Authentik as identity provider for OpenID Connect (OIDC).

Multiple defense-in-depth layers mitigate the risks of vulnerable applications: kernel settings, systemd sandboxes, and network restrictions. These layers are tested automatically in [tests/hardening.nix](../tests/hardening.nix). The other tests are described in [Development](development.md#tests).

## Security by design

Apollo’s design tries to avoid a large attack surface. Here are some examples:

- PostgreSQL uses peer authentication over Unix sockets. This lets the kernel handle the authentication, and services don’t need to manage separate database credentials. In addition, this allows disabling PostgreSQL’s network. A Unix socket is also faster than a TCP connection.
- Every boot resets the root file system to an empty ZFS snapshot. Only the explicitly-defined paths survive. Everything else is gone after a reboot. This is described in [Storage](storage.md#filesystems-and-boot).
- The application settings are in Nix, where possible. This makes it easy to disable Vaultwarden’s admin page, for example, and makes the setup more reproducible. [Design](design.md#repository) lists examples.
- Nginx serves the static sites and Element Web directly from the Nix store, which is read-only.
- Nginx keeps no access log as it would hold the address of every visitor. Only `www.mkoppmann.at` has a [log of its page views](services.md#http-routing-and-limits), but this log has no IP addresses.
- Pleroma creates no previews of remote media. A preview needs image and video decoders for files from untrusted servers. These decoders had a lot of security vulnerabilities in the past.

## Access

### SSH

SSH accepts connections only from the WireGuard tunnel. This is enforced by the firewall, and the `AllowUsers` setting also refuses other addresses.

[SSH](../modules/system/ssh.nix) accepts only the `mcp` user, with keys declared in Nix. Public-key authentication is the only method, and a post-quantum hybrid is the only key exchange. Forwarding is disabled, SSH logs key fingerprints, and every login sends a mail alert. The reasoning is explained in [Detection](#detection).

Preshared keys are used for WireGuard peers to protect against future quantum computers.

A second SSH server is public during the server boot, as it is used to unlock the encrypted ZFS disk. No other service runs during that time frame. This SSH server uses the same cryptographic configuration as the main one and allows nothing other than showing the passphrase prompt.
This is described in [Operations](operations.md#remote-unlock).

### Administration

Admin access to Authentik and Pleroma only works from WireGuard addresses.

Authentik denies superusers who sign in or recover a password from outside the WireGuard network, and ends their session when its IP address changes. API tokens and app passwords bypass the login flow, so Nginx refuses requests to Authentik’s API that carry an `Authorization` header from outside. For emergencies, `sudo ak create_recovery_key 1 USERNAME` creates a one-time login link.

Nextcloud has no local administrator account. It uses Authentik’s superusers instead, so the same restrictions apply. If Authentik is down, `nextcloud-occ` can be used as a fallback over SSH.

Pleroma’s admin API, admin frontend, and dashboards are only served to WireGuard addresses: `/api/v1/pleroma/admin`, `/pleroma/admin`, `/pleroma/live_dashboard`, and `/pleroma/oban`.

Clients get a WireGuard address in one of two ways. For `idp.ncrypt.at`, Apollo’s resolver returns the tunnel address to WireGuard clients. This only works for hosts that are opened directly, as browsers ask before a public page loads resources from a private address. Pleroma’s pages embed resources, so it keeps its public address, and clients have to route all traffic through the tunnel to reach its admin paths. The client settings for both are listed in [WireGuard peers](operations.md#wireguard-peers).

Public registration is disabled in Synapse, Pleroma, and Vaultwarden. New Vaultwarden users are invited by organization admins.

### Client addresses

The applications behind Nginx learn the client’s address from the `X-Forwarded-For` header, which a client can send too. They read it in different ways, so Nginx prepares the header for each application:

- Authentik and Synapse take the first entry, so Nginx replaces the header for them instead of appending to it.
- Actual and MAS, the Matrix Authentication Service, skip the entries from trusted proxies and take the last remaining one. They only trust loopback addresses.
- Nextcloud trusts loopback addresses as well, because its push daemon forwards its clients’ addresses and reaches Nextcloud through Nginx on loopback.
- The photo proxy’s upstream gets the appended header, which is correct for the same kind of backend.

## Network

The nftables firewall allows this traffic:

| Traffic | Allowed |
| --- | --- |
| From the internet | TCP `80` and `443` for Nginx, UDP `51820` for WireGuard |
| From the tunnel, `wg0`, only | TCP `22` for SSH, TCP and UDP `53` for the resolver |
| Forwarded through Apollo | Only from `wg0` to `ens3`, the public interface, and the replies |
| Started by Nginx’s user | Only connections to its backends |
| On loopback | New TCP connections only where a [rule](../modules/system/loopback.nix) allows the client’s user and the port, and for root |

WireGuard peers reach Apollo and the internet, but not each other. The firewall also uses strict reverse path filtering, so a packet with a tunnel address only arrives through the tunnel.

A service only reaches the WireGuard network if its systemd unit allows that. PostgreSQL and Redis have no network at all, and their clients use Unix sockets. The disabled and loopback-only interfaces of each application are listed in the [applications table](services.md#applications).

The name service cache answers no host lookups, so each process resolves host names itself, within the limits of its unit and the firewall.

### Nginx’s own connections

Nginx holds every TLS key and reads all traffic, but only needs to open connections to its backends. Some exploits need the worker to connect back to the attacker or to fetch more code.

A firewall rule logs and rejects every other connection from Nginx’s user, to the internet and to the resolver on loopback. Such a connection has almost no innocent cause, so a check sends a mail about it. The backends are read from the `proxyPass` addresses of the virtual hosts, so a new address needs no rule.

The rule doesn’t stop an attacker from reading keys or traffic over their own incoming connection.

### Backends behind Nginx

Every local process can connect to a loopback port. This bypasses Nginx’s limits and allows the process to send forwarding headers of its choice.

Backends with Nginx as their only client listen on a Unix socket instead. Pleroma’s socket can only be opened by members of its group, and Nginx is the only other member. Nextcloud’s PHP-FPM and push daemon use the sockets of their NixOS modules.

The other backends keep a loopback port:

- Synapse and MAS call each other and only speak HTTP over TCP for these calls. Nginx uses the same MAS port. It limits none of MAS’s paths, so a second listener would gain nothing.
- Synapse serves the client API on its port. For Nginx, it also has a socket like Pleroma’s and only believes forwarding headers there.
- Authentik’s server offers a Unix socket only in its temporary directory, next to its internal sockets and keys.

New TCP connections on loopback are denied by default. Each service module allows its own connections by the client’s uid and the port: Nginx to its backends, Synapse to MAS, and Pleroma to its Erlang ports. In addition, every process is allowed to connect to the resolver and to Nginx. A service with a missing rule fails.

MAS runs as a dynamic user without a fixed uid, so its rule names systemd’s whole uid range for dynamic users. Actual and Authentik are dynamic users too and can also connect to Synapse’s port, where forwarding headers aren’t believed.

A firewall set that systemd fills with a unit’s uid would make this rule exact. But NixOS deletes the table and creates it again with every firewall reload, which empties the set. Encrypting the loopback traffic would add nothing, as only root can read it, and root can read the keys too.

## Sandboxes

Internet-facing services run in systemd sandboxes with system call filters, minimal capabilities, and a read-only system. The kernel kills a process that makes a call outside its filter.

`MemoryDenyWriteExecute` breaks JIT compilers, which the Erlang VM needs, so only services without a JIT compiler have this setting. Small helper units and units that need root by design have no sandbox. How to write a sandbox is described in [Development](development.md#sandboxing-services).

## Kernel

The hardened profile of NixOS and locked kernel modules break ZFS, WireGuard, NAT, and PHP. Apollo sets individual [kernel settings](../modules/system/kernel.nix) instead and disables unused kernel interfaces:

- Hide kernel pointers and logs from unprivileged users.
- Restrict ptrace, BPF, and writes through `/proc/PID/mem`.
- Ignore ICMP redirects and source routing.
- Keep slab caches apart.
- Store no memory dumps of crashed processes.
- Disable kexec, hibernation, io_uring, 32-bit system calls, and debugfs.
- Disable the automatic loading of unused network protocols, the kernel’s crypto sockets (AF_ALG), and line disciplines.

The reason for each rejected measure is explained in [Not used](#not-used).

## HTTP

Nginx serves every host over HTTP/1.1 only, so clients reach one request parser. This is slower, but no service needs HTTP/2 or HTTP/3.

Requests for unknown host names, including bare IP addresses, are closed without a response. Nginx also rejects their TLS handshakes, so it reveals no certificate.

Every host sends HSTS. On proxied hosts, Nginx adds it to all responses, including its own redirects and errors, and drops the backend’s copy. The [whole-system test](../tests/apollo.nix) counts the header on every host.

Nginx rate-limits login form submissions to 10 per minute with a burst of 20, per IPv4 address or IPv6 /64. This covers POST requests to Authentik’s flow executor, Vaultwarden’s token endpoint, and Nextcloud’s `/login`, and a request over the limit is answered with 429. The applications also throttle logins themselves.

The [Nginx module](../modules/services/nginx.nix) adds `/.well-known/security.txt` with the contact `security@ncrypt.at` to every virtual host. Its expiry date is set a year after the date of the nixpkgs revision, so automatic updates keep it current.

### Content-Security-Policy

The author of a page knows which resources it may load. Nginx only sends a `Content-Security-Policy` in these cases:

- The hosts that serve no pages get a policy without scripts.
- `wtcvss.mkoppmann.at`, the CVSS site, gets its own policy.
- Element Web gets its framing rule.

The proxied applications send their own policy. A second one from Nginx could only narrow it and would break with their upgrades. The pages of `www.mkoppmann.at` carry their policy in the page, with the hashes of their scripts. Such a policy can forbid everything except framing, which is denied by `X-Frame-Options`. Redirects and JSON responses get no policy, because they have nothing to protect.

## Secrets

The secrets are in this public repository, encrypted. sops encrypts them to two post-quantum age recipients, the admin key and Apollo’s host key, and sops-nix decrypts them on Apollo. Recipients derived from SSH host keys would be classical keys and would cap the security of all secrets.

The admin key only exists in KeePass, never as a file. Coding agents work on this repository and never see secret values.

Every user can read Nix-store files, so no Nix expression contains a secret value. A `path:` build copies untracked files into the store and is forbidden in [Operations](operations.md#deployment). In addition, CI scans the Git history for secrets, and a flake check fails if a file in `secrets/` is not encrypted.

The credentials for INWX, the registrar and DNS host of the domains, are only encrypted to the admin key, so CI and Apollo can’t change records. An attacker who can change them can obtain certificates and receive mail for the domains. DNSSEC and the CAA records are described in [Operations](operations.md#dns).

[Secrets](secrets.md) lists the keys and credentials and describes how to edit them.

## Updates and inputs

Automatic updates install nixpkgs’ security fixes within hours, as described in [Design](design.md#updates-and-deployment).

Apollo doesn’t update `authentik-nix`, `sops-nix`, `impermanence`, and `disko` automatically. They provide NixOS modules, which run as root, from branches that nobody reviews for Apollo. The operator only changes these pinned inputs with a reviewed commit to the lock file. The cost is that Apollo gets their fixes only after such an update. A weekly check sends a mail with their newer commits, and a daily one when authentik-nix offers a different Authentik release than the pinned release.

Apollo needs a long time to build Authentik, so Nix is allowed to fetch it from the third-party nix-community cache. Nix asks cache.nixos.org first, so the accepted risk is that the nix-community cache can supply any path missing from it.

No CI workflow writes to the repository. A scheduled workflow with write access could commit the lock file after its tests, but an attacker in control of it could then change Apollo.

A fix can need days to reach nixpkgs’ stable branch, and some vulnerabilities need a mitigation before a fix exists. A workflow reports new vulnerabilities of the exposed components, and an agent-based scheduled task checks each report against Apollo’s configuration. This watch is described in [Monitoring](monitoring.md#new-vulnerabilities). It only sends alerts, and the operator writes and deploys every mitigation. The workflow only writes issues in a private repository, with a token that has no other permission.

A task that opens pull requests with mitigations was rejected, because it would read text from attackers and write configuration that runs as root. So was a deploy from the operator’s phone, which would save a few hours, while the gap between an advisory and its fix lasts days.

The user `deploy`, which has no login, owns Apollo’s checkout. Git commands there run as `deploy` through sudo, so a change takes the sudo password. The commands are described in [Operations](operations.md#deployment).

## Detection

A failure mail reports a broken service, but not an intruder. These events are rare on Apollo, so each one sends a mail:

- An SSH login.
- A superuser login in Authentik.
- A change to Authentik’s accounts or configuration.

PAM sends the mail about an SSH login before the session opens. A check of the journal, like the checks for rejected connections, would send it minutes later, and root could stop the check in that time. Such a check would also leave a failed unit after every login of the operator.

Authentik reports every change made by a request, not a list of object types. The admin gate depends on groups, flows, and policies as much as on applications, providers, and tokens, and a list would miss the next new type. The cost is a mail when a user changes a password or adds a device. Only a change to an existing device for the second factor sends no mail, because every login with a code makes such a change.

The alerts have a blueprint of their own, so the Authentik test loads them without the applications and their secrets.

The events and the mails are listed in [Monitoring](monitoring.md#logins-and-changes). The table in [monitoring](monitoring.md) also has the checks for connections rejected by the firewall.

## Data at rest

ZFS encrypts the pool, which holds everything except the boot partition. This protects disks at rest, but not against a provider with access to the running machine.

- The pool’s passphrase is not in the repository, and the operator enters it at every boot. [Operations](operations.md#remote-unlock) describes the unlock.
- The initrd’s SSH host key may reside on the unencrypted ESP. [Secrets](secrets.md#identity-and-shared-keys) describes this key.
- Borg encrypts the backup repository. It is off-site on the Storage Box, whose snapshots Apollo can’t delete. [Backups](backups.md#repository) lists the settings of the repository.
- Requests from outside can fill two datasets, so quotas keep them away from the applications’ data. [Storage](storage.md#filesystems-and-boot) lists the quotas.

## Cryptography

A future quantum computer could break today’s public-key cryptography, so an attacker can record encrypted traffic now and decrypt it later. Apollo protects SSH, WireGuard, and the secrets in the repository against this. SSH uses a hybrid key exchange, which stays secure while either its post-quantum or its classical algorithm holds. HTTPS only uses a hybrid with a client that supports it.

The signatures and certificates are still classical. A signature only has to hold at the time of the connection, so a future quantum computer can’t forge one for a connection of today. Symmetric encryption with 256-bit keys needs no replacement.

In this table, “Symmetric” marks a use without public-key cryptography, and “Not configured” a use with the defaults of the software.

| Use | Cryptography | Post-quantum |
| --- | --- | --- |
| SSH key exchange, also for the remote unlock | Only the hybrids `mlkem768x25519-sha256` and `sntrup761x25519-sha512`, with its alias `sntrup761x25519-sha512@openssh.com`. Two tests check that SSH refuses a classical key exchange. | Yes |
| SSH host keys and the operator’s key | Ed25519 | No |
| WireGuard | The key exchange of WireGuard is classical. A preshared key for each peer protects recorded traffic. | Yes, through the preshared key |
| Secrets in the repository | sops with post-quantum age keys from `age-keygen -pq` | Yes |
| HTTPS key exchange | Nginx’s list of groups starts with the hybrids `X25519MLKEM768`, `SecP256r1MLKEM768`, and `SecP384r1MLKEM1024`, followed by `P-384` and `P-521`, then `X25519` and `P-256`. The list comes from the recommended TLS settings of NixOS. Nginx accepts only TLS 1.3, because TLS 1.2 has no hybrid. A resumed session gets a new key exchange, and Nginx accepts no early data. A session ticket therefore decrypts no recorded session. A [test](../tests/nginx-config.nix) fails if the list differs from this row or if the configuration sets early data, and the [whole-system test](../tests/apollo.nix) fails if Nginx accepts TLS 1.2. | Only with a client that supports one of the hybrids |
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

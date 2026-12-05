# Services and host settings

[Repository overview](../README.md) · [Storage](storage.md) · [Operations](operations.md) · [Security](security.md)

The declarations are in [service modules](../modules/services/) and [system modules](../modules/system/). [configuration.nix](../configuration.nix) imports these modules. [flake.lock](../flake.lock) pins the package revisions.

## Applications

| Service | Endpoint and backend | Dependencies and state |
| --- | --- | --- |
| Actual | `budget.ncrypt.at` → `127.0.0.1:5006` | Authentik OIDC. SQLite and budget files in `/var/lib/actual`. |
| Authentik | `idp.ncrypt.at` → HTTPS `localhost:9443` | PostgreSQL `authentik`. Migration and worker services. Media and SMTP. LDAP and RADIUS disabled. The server listens on loopback only. |
| Matrix Synapse | `matrix.ncrypt.at` → `/run/matrix-synapse/nginx.sock` | Server identity `ncrypt.at`. PostgreSQL `matrix-synapse`. Media and signing keys. Database compressor. MAS uses Synapse’s client API on `127.0.0.1:8008`. |
| Matrix Authentication Service | `auth.matrix.ncrypt.at` → `127.0.0.1:8091`. Synapse uses the same port. | PostgreSQL `matrix-authentication-service`. Encryption and signing keys. SMTP. Local passwords disabled. |
| Element Web | `chat.ncrypt.at` | Nix-store frontend configured for the `ncrypt.at` homeserver |
| Nextcloud | `cloud.ncrypt.at`, package selection `nextcloud35` | PostgreSQL `nextcloud`. Redis, PHP-FPM, notify-push, and cron, all on Unix sockets. Files and mutable configuration. On Apollo, `cloud.ncrypt.at` resolves to loopback, so the push daemon reaches Nextcloud through Nginx on loopback. |
| Pleroma | `communicating.cypherpunk.observer` → `/run/pleroma/http.sock` | PostgreSQL `pleroma`. Uploads, static files, and runtime secrets. `pleroma_ctl` uses the Erlang distribution, which listens on loopback only, on the ports `4370`–`4379`. The cookie comes from `/var/lib/pleroma/.cookie`. The metrics server is off. |
| Vaultwarden | `pw.ncrypt.at` → `127.0.0.1:8222` | PostgreSQL `vaultwarden`. Attachments, sends, keys, and SMTP. WebSocket forwarding enabled. |
| Photo proxy | `photos.mkoppmann.at` → `10.100.0.2:2283` | Nginx reaches the upstream through WireGuard. Apollo’s backup doesn’t cover the upstream’s database and media. |

Nextcloud’s packaged apps are Calendar, Contacts, Notes, Tasks, User OIDC, and Client Push (`notify_push`). Automatic app updates are disabled. ImageMagick is off, so PHP’s GD creates the previews. GD creates no previews for formats such as HEIC, TIFF, and SVG.

Nextcloud has no local administrator. Authentik’s superusers are Nextcloud’s administrators. At every login, Nextcloud takes the user’s membership of its `admin` group from Authentik’s claim and changes no other group. `nextcloud-occ` on Apollo works even when Authentik is down. `nextcloud-oidc.service` sets Nextcloud’s Authentik login.

The [applications blueprint](../modules/services/authentik/applications.yaml) defines Authentik’s OAuth2 providers and applications for Actual, Immich, Matrix, and Nextcloud, and their access groups. Group membership stays in Authentik’s database. `authentik-update-check.service` fails once a day while authentik-nix offers a different Authentik release than the pinned release. [Operations](operations.md#automatic-updates) describes this check. The [alerts blueprint](../modules/services/authentik/alerts.yaml) defines the notifications about superuser logins and changes. [Monitoring](monitoring.md#logins-and-changes) describes these notifications.

[Security](security.md#access) describes Authentik’s admin gate, Pleroma’s admin paths, and the closed registration.

## HTTP routing and limits

The [Nginx configuration](../modules/services/nginx.nix) terminates HTTPS with ACME certificates. Each service module declares its own virtual host. The [websites module](../modules/services/websites.nix) holds the static sites and the redirects. Nginx enables the recommended proxy, TLS, gzip, and optimization settings and uses the stable Nginx package. Nginx serves every virtual host over HTTP/1.1 only.

- Nginx keeps no access log. Only for `www.mkoppmann.at`, Nginx logs the page views to `/var/log/nginx/visits.log`. A log line identifies no visitor. It holds the hour, the status, the referring site, the path, and a mark for a client that calls itself a program. `sudo visits` prints the views per day, the most viewed pages, and the most frequent referring sites.
- A failed request names the client’s address in Nginx’s error log. The personal sites (`mkoppmann.at`, `www.mkoppmann.at`, and `wtcvss.mkoppmann.at`) therefore keep failed requests out of that log.
- [Security](security.md#http) describes the answer to unknown host names, HSTS, the `Content-Security-Policy`, the login rate limit, and `security.txt`.
- `ncrypt.at` serves Matrix discovery. Nginx sends the compatibility routes for login, logout, and refresh to MAS. Nginx sends the other `/_matrix` and `/_synapse/client` routes to Synapse. Nginx doesn’t expose `/_synapse/mas`. The Matrix host answers every other request with 404.
- The main Pleroma host redirects media requests to `media.communicating.cypherpunk.observer`. That host proxies and caches the media. Pleroma creates no previews, so clients load the original files. The main Pleroma host answers `/proxy` with 404.
- Pleroma removes the GPS tags from an uploaded JPEG, WebP, TIFF, HEIC, or AVIF image, in its Exif and its XMP data. The other metadata stays in the file, such as the camera model. From a PNG image, Pleroma removes every metadata chunk. Pleroma stores the other image types unchanged, such as BMP and SVG files. Pleroma refuses an image whose Exif or XMP data is malformed.
- On the 2nd of every month, `pleroma-prune.service` deletes remote posts older than a year. The service keeps threads with local activity, bookmarked threads, and non-public threads. The service then deletes the activities whose post no longer exists. A [patch](../modules/services/pleroma/prune-in-batches.patch) makes Pleroma delete these activities in batches, so incoming posts don’t wait for the deletion. The service pauses automatic upgrades during its run. A failed query fails the unit.
- Every file in the Nix store has the same date, from 1970. nixpkgs’ Nginx therefore sends store files without a date and with an ETag made of their store path. The sites served from the store (`www.mkoppmann.at`, `wtcvss.mkoppmann.at`, and Element Web) also send `Cache-Control: no-cache`. This header makes every browser ask Nginx each time, so the browser doesn’t decide by itself. Nginx answers with a 304 while the file’s store path is unchanged. Caches may keep the website’s content-hashed `/_astro/` files for a year.
- Authentik’s own server does send the date. It also sends an ETag made of the date and the file’s length. A browser would therefore treat a rebuilt file of the same length as unchanged. Nginx therefore serves Authentik’s `/static/` from the store itself, with `Cache-Control: no-cache`. Caches may keep only the frontend’s chunks for a year, because the names of the chunks are content hashes. The frontend’s assets also contain files with fixed names. Authentik also serves copies below `/if/`, and these copies still pass through the proxy with the date.
- The virtual hosts of Authentik, Vaultwarden, and the photo proxy enable WebSocket forwarding. Actual’s virtual host has its own cross-origin isolation headers and keeps the application’s CSP. The header policies differ by host and location.
- The configured upload limits differ: Nextcloud `16G`, Synapse `100M` in Synapse and in Nginx, Pleroma’s main virtual host `100m`, and the photo proxy `50000M`. The photo proxy also has proxy and send timeouts of 600 seconds. The photo proxy passes an upload to its upstream during the transfer and doesn’t store the upload on Apollo first. Other limits come from application and module defaults.

| Static hostname | Source |
| --- | --- |
| `www.mkoppmann.at` | Flake input `website` ([mkoppmann/website](https://github.com/mkoppmann/website)) |
| `wtcvss.mkoppmann.at` | Flake input `wtcvss` ([mkoppmann/wtcvss](https://github.com/mkoppmann/wtcvss)) |

Nix builds both sites from their repositories with their own locked nixpkgs, and Nginx serves them from the Nix store. Each automatic upgrade takes the latest commits of both sites. If a site fails to build, the whole upgrade fails. The [websites module](../modules/services/websites.nix) defines the MTA-STS policies for both domains. The bare `cypherpunk.observer` and `mkoppmann.at` domains redirect to their `www` hosts. `ncrypt.at` redirects non-discovery requests to `www.ncrypt.at`. `www.ncrypt.at` and `www.cypherpunk.observer` answer every request with an empty HTTP 200.

## Host and network

| Setting | Declaration |
| --- | --- |
| Platform | `apollo`, `x86_64-linux`, QEMU/virtio guest, UEFI/systemd-boot |
| Network | Static `ens3`. DHCP and NetworkManager disabled. |
| IPv4 | `152.53.35.165/22`, gateway `152.53.32.1` |
| IPv6 | `2a0a:4cc0:100:23::bad:c0de/64`, gateway `fe80::1` on `ens3` |
| DNS resolver | [Unbound](../modules/system/dns.nix) on `127.0.0.1`, `::1`, and `10.100.0.1`. Unbound forwards queries over TLS to `dot1.applied-privacy.net`. If the forwarding fails, Unbound resolves directly from the authoritative servers. For WireGuard clients, Unbound answers `idp.ncrypt.at` with `10.100.0.1` and without an IPv6 address, so Authentik sees WireGuard clients by their tunnel address. |
| Firewall | nftables. [Security](security.md#network) lists the allowed traffic. |
| WireGuard | `wg0`, `10.100.0.1/24`. Peers `peer2`–`peer6` at `10.100.0.2`–`10.100.0.6`, each with a preshared key. Peers reach Apollo and the internet, but not each other. Hosts on the internet can’t reach the peers through Apollo. |
| NAT | NixOS-managed NAT from `wg0` through `ens3` |
| Administrator | `mcp`, wheel member, Fish shell, password hash from sops |
| SSH | [SSH configuration](../modules/system/ssh.nix): `mcp` only, through WireGuard. Ed25519 host key. SFTP. [Security](security.md#access) lists the limits. |
| Timezone | `Europe/Vienna` |
| Compatibility version | NixOS `stateVersion = "23.11"` |

The initrd has the same IPv4 address and route, but no IPv6 and no DNS resolver. [Remote unlock](operations.md#remote-unlock) uses a separate SSH host key on port 2222. [Security](security.md#kernel) lists the kernel settings.

Apollo enables zram swap, ZFS scrub and trim, automatic store optimization, and a weekly Nix garbage collection. The garbage collection deletes generations older than 30 days. The boot menu lists the ten newest generations.

## Startup and certificate behavior

PostgreSQL 16 accepts connections on its Unix socket with peer authentication, and TCP listening is disabled. The memory budget assumes 15 GiB of RAM. The configuration caps the ZFS cache at 4 GiB and gives PostgreSQL 2 GiB of shared buffers. The applications get the rest. Autovacuum starts at 5% dead rows. PostgreSQL loads `pg_stat_statements` for query statistics. `postgresql.target` groups the server and the separate service that sets up the roles and databases. Every service with a database starts after this target.

A separate one-shot unit runs Authentik’s database migrations. The server and the worker start only after this unit succeeded. Authentik’s OAuth2 providers sign tokens with Authentik’s self-signed key. Authentik’s database stores this key, and the key is independent of the TLS certificate.

Actual and Authentik use dynamic users and systemd state directories. [Storage](storage.md#ownership-and-file-behavior) describes the ownership of their files. MAS also runs as a dynamic user and keeps no files.

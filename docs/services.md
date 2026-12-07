# Services and host settings

[Repository overview](../README.md) · [Storage](storage.md) · [Operations](operations.md) · [Security](security.md)

The services and the host settings are declared in the [service modules](../modules/services/) and the [system modules](../modules/system/).

## Applications

| Service | Endpoint and backend | Dependencies and exceptions |
| --- | --- | --- |
| Actual | `budget.ncrypt.at` → `127.0.0.1:5006` | Authentik OIDC. SQLite. |
| Authentik | `idp.ncrypt.at` → HTTPS `localhost:9443` | PostgreSQL `authentik`. A one-shot unit runs the database migrations before the server and the worker start. LDAP and RADIUS are disabled, and the server listens on loopback only. |
| Matrix Synapse | `matrix.ncrypt.at` → `/run/matrix-synapse/nginx.sock` | Server identity `ncrypt.at`. PostgreSQL `matrix-synapse`. Database compressor. MAS uses Synapse’s client API on `127.0.0.1:8008`. |
| Matrix Authentication Service | `auth.matrix.ncrypt.at` → `127.0.0.1:8091`, which Synapse also uses | PostgreSQL `matrix-authentication-service`. Local passwords are disabled. MAS runs as a dynamic user and keeps no files. |
| Element Web | `chat.ncrypt.at` | Nix-store frontend configured for the `ncrypt.at` homeserver |
| Nextcloud | `cloud.ncrypt.at`, package selection `nextcloud35` | PostgreSQL `nextcloud`. Redis, PHP-FPM, notify-push, and cron, all on Unix sockets. On Apollo, `cloud.ncrypt.at` resolves to loopback, so the push daemon reaches Nextcloud through Nginx on loopback. |
| Pleroma | `communicating.cypherpunk.observer` → `/run/pleroma/http.sock` | PostgreSQL `pleroma`. `pleroma_ctl` uses the Erlang distribution, which listens on loopback only, on the ports `4370`–`4379`, with the cookie from `/var/lib/pleroma/.cookie`. The metrics server is off. |
| Vaultwarden | `pw.ncrypt.at` → `127.0.0.1:8222` | PostgreSQL `vaultwarden` |
| Photo proxy | `photos.mkoppmann.at` → `10.100.0.2:2283` | Nginx reaches the upstream through WireGuard. Apollo’s backup doesn’t cover the upstream’s database and media. |

Nextcloud’s packaged apps are Calendar, Contacts, Notes, Tasks, User OIDC, and Client Push (`notify_push`), and automatic app updates are disabled. ImageMagick is off, and PHP’s GD creates the previews, except for formats such as HEIC, TIFF, and SVG.

Authentik’s superusers are Nextcloud’s [administrators](security.md#administration). At every login, Nextcloud takes the user’s membership of its `admin` group from Authentik’s claim and changes no other group. `nextcloud-oidc.service` sets Nextcloud’s Authentik login.

The [applications blueprint](../modules/services/authentik/applications.yaml) defines Authentik’s OAuth2 providers and applications for Actual, Immich, Matrix, and Nextcloud, and their access groups. Group membership stays in Authentik’s database. The providers sign tokens with Authentik’s self-signed key, which is also in the database and independent of the TLS certificate. The [alerts blueprint](../modules/services/authentik/alerts.yaml) defines the [notifications](monitoring.md#logins-and-changes) about superuser logins and changes.

## HTTP routing and limits

[Nginx](../modules/services/nginx.nix) terminates HTTPS with ACME certificates and serves every virtual host over HTTP/1.1 only. Each service module declares its own virtual host, and the [websites module](../modules/services/websites.nix) holds the static sites and the redirects.

- Nginx keeps no access log. Only for `www.mkoppmann.at`, Nginx logs the page views to `/var/log/nginx/visits.log`. A log line identifies no visitor: it holds the hour, the status, the referring site, the path, and a mark for a client that calls itself a program. `sudo visits` prints the views per day, the most viewed pages, and the most frequent referring sites.
- A failed request names the client’s address in Nginx’s error log. The personal sites (`mkoppmann.at`, `www.mkoppmann.at`, and `wtcvss.mkoppmann.at`) keep failed requests out of that log.
- `ncrypt.at` serves Matrix discovery. Nginx sends the compatibility routes for login, logout, and refresh to MAS and the other `/_matrix` and `/_synapse/client` routes to Synapse, and doesn’t expose `/_synapse/mas`. The Matrix host answers every other request with 404.
- The main Pleroma host redirects media requests to `media.communicating.cypherpunk.observer`, which proxies and caches the media. Pleroma creates no previews, so clients load the original files. The main Pleroma host answers `/proxy` with 404.
- Pleroma removes the GPS tags from the Exif and XMP data of an uploaded JPEG, WebP, TIFF, HEIC, or AVIF image. The other metadata stays in the file, such as the camera model. From a PNG image, Pleroma removes every metadata chunk. The other image types, such as BMP and SVG files, are stored unchanged, and an image with malformed Exif or XMP data is refused.
- On the 2nd of every month, `pleroma-prune.service` deletes remote posts older than a year. It keeps threads with local activity, bookmarked threads, and non-public threads, and then deletes the activities whose post no longer exists, [in batches](design.md#data-backups-and-monitoring). The service pauses automatic upgrades during its run, and a failed query fails the unit.
- Every file in the Nix store has the same date, from 1970, and nixpkgs’ Nginx sends store files without a date and with an ETag made of their store path. The sites served from the store (`www.mkoppmann.at`, `wtcvss.mkoppmann.at`, and Element Web) also send `Cache-Control: no-cache`. Every browser then asks Nginx each time and gets a 304 while the file’s store path is unchanged. Caches may keep the website’s content-hashed `/_astro/` files for a year.
- Authentik’s own server does send the date, and an ETag made of the date and the file’s length. A browser would treat a rebuilt file of the same length as unchanged, so Nginx serves Authentik’s `/static/` from the store itself, with `Cache-Control: no-cache`. Caches may keep only the frontend’s chunks for a year, because the names of the chunks are content hashes, and the frontend’s assets also contain files with fixed names. Authentik also serves copies below `/if/`, which still pass through the proxy with the date.
- The virtual hosts of Authentik, Vaultwarden, and the photo proxy enable WebSocket forwarding. Actual’s virtual host has its own cross-origin isolation headers and keeps the application’s CSP.
- The upload limits differ: Nextcloud `16G`, Synapse `100M` in Synapse and in Nginx, Pleroma’s main virtual host `100m`, and the photo proxy `50000M`. The photo proxy also has proxy and send timeouts of 600 seconds, and it passes an upload to its upstream during the transfer instead of storing the upload on Apollo first. Other limits come from application and module defaults.

| Static hostname | Source |
| --- | --- |
| `www.mkoppmann.at` | Flake input `website` ([mkoppmann/website](https://github.com/mkoppmann/website)) |
| `wtcvss.mkoppmann.at` | Flake input `wtcvss` ([mkoppmann/wtcvss](https://github.com/mkoppmann/wtcvss)) |

Nix builds both sites from their repositories with their own locked nixpkgs, and Nginx serves them from the Nix store. Each automatic upgrade takes the latest commits of both sites, and the whole upgrade fails if a site fails to build. The [websites module](../modules/services/websites.nix) defines the MTA-STS policies for both domains. The bare `cypherpunk.observer` and `mkoppmann.at` domains redirect to their `www` hosts, and `ncrypt.at` redirects non-discovery requests to `www.ncrypt.at`. `www.ncrypt.at` and `www.cypherpunk.observer` answer every request with an empty HTTP 200.

## Host and network

| Setting | Declaration |
| --- | --- |
| Platform | `apollo`, `x86_64-linux`, QEMU/virtio guest, UEFI/systemd-boot |
| Network | Static `ens3`. DHCP and NetworkManager disabled. |
| IPv4 | `152.53.35.165/22`, gateway `152.53.32.1` |
| IPv6 | `2a0a:4cc0:100:23::bad:c0de/64`, gateway `fe80::1` on `ens3` |
| DNS resolver | [Unbound](../modules/system/dns.nix) on `127.0.0.1`, `::1`, and `10.100.0.1`. Unbound forwards queries over TLS to `dot1.applied-privacy.net` and resolves directly from the authoritative servers if the forwarding fails. For WireGuard clients, it answers `idp.ncrypt.at` with `10.100.0.1` and without an IPv6 address, so Authentik sees WireGuard clients by their tunnel address. |
| Firewall | nftables, with the [allowed traffic](security.md#network) |
| WireGuard | `wg0`, `10.100.0.1/24`. Peers `peer2`–`peer6` at `10.100.0.2`–`10.100.0.6`, each with a preshared key. Peers reach Apollo and the internet, but not each other. Hosts on the internet can’t reach the peers through Apollo. |
| NAT | NixOS-managed NAT from `wg0` through `ens3` |
| Administrator | `mcp`, wheel member, Fish shell, password hash from sops |
| SSH | [SSH configuration](../modules/system/ssh.nix): `mcp` only, through WireGuard, with the [limits](security.md#access). Ed25519 host key. SFTP. |
| Time zone | `Europe/Vienna` |
| Compatibility version | NixOS `stateVersion = "23.11"` |

The initrd has the same IPv4 address and route, but no IPv6 and no DNS resolver, and the [remote unlock](operations.md#remote-unlock) uses a separate SSH host key on port 2222.

Apollo enables zram swap, ZFS scrub and trim, automatic store optimization, and a weekly Nix garbage collection.

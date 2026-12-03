# Operations

[Repository overview](../README.md) · [Development](development.md) · [Services](services.md) · [Backups](backups.md) · [Recovery](recovery.md)

Run the commands in this document from the checkout, in Bash. On Apollo, the administrator’s shell is Fish, so enter `bash` first. Validate every change before you deploy it. [Development](development.md#validation) describes the validation. Do not deploy a commit with a failed CI run.

## Deployment

Apollo’s checkout is `/etc/nixos`. The user `deploy` owns the checkout and has no login. Run Git there as `sudo -u deploy git …`, never as root. Root builds the system from this checkout, so a Git command that changes the checkout still takes the sudo password. Root only reads the checkout during a build. The user `mcp` can also run read-only Git commands.

[Automatic updates](#automatic-updates) change the checkout’s `flake.lock`, so that file is usually newer than Git’s version. Discard the checkout’s `flake.lock` before you pull. The upgrade service updates the file again before it switches to the new system, so no input moves backward:

```bash
cd /etc/nixos
sudo -u deploy git checkout -- flake.lock && sudo -u deploy git pull --ff-only
sudo systemctl start nixos-upgrade.service
journalctl -u nixos-upgrade.service -n 100
```

`nixos-rebuild` builds from the checkout’s lock file in its current state. After a pull, the checkout has Git’s lock file, which is usually older than Apollo’s running system. A build from Git’s lock file moves packages backward, and Nextcloud refuses to start on data of a newer version. Before you run `nixos-rebuild` directly, for example with `test`, update the same inputs as the upgrade service:

```bash
sudo -u deploy nix flake update nixpkgs nixpkgs-unstable website wtcvss
sudo nixos-rebuild test --flake .#apollo
```

Never use `path:.#apollo`: a `path:` flake copies untracked files from `/etc/nixos` into the world-readable Nix store.

Apply a change to the network, the firewall, or SSH with `sudo nixos-rebuild test --flake .#apollo` first. Keep a second session open during the test. After the activation, check `systemctl --failed` and the application logins. `sudo journalctl -k -g 'loopback: |nginx-egress: '` lists every connection that the firewall rejected on loopback or from Nginx.

The firewall lets only root and a backend’s own clients connect to the backend’s loopback port. Test a backend with `sudo curl` for that reason. The firewall refuses a request without `sudo`, and `loopback-check.service` sends a mail about the refused request.

A switch may restart Nginx, and the restart briefly interrupts every site. A rollback to an earlier system generation does not undo an application’s data migration.

To publish Apollo’s lock file, copy `/etc/nixos/flake.lock` into the repository and commit the file. Apollo’s lock file differs from Git’s lock file only in the automatically updated inputs.

## Automatic updates

The [automatic upgrade configuration](../modules/system/auto-upgrade.nix) schedules `nixos-upgrade` at 00:00, 06:00, 12:00, and 18:00 Europe/Vienna, with up to 30 minutes of random delay. The pre-start step of the service runs `nix flake update nixpkgs nixpkgs-unstable website wtcvss` in `/etc/nixos` as `deploy`. The service then builds the system and switches to it without writing to the checkout.

The other inputs are `authentik-nix`, `sops-nix`, `impermanence`, and `disko`. They provide NixOS modules, which run as root. These inputs stay at the revisions of Git’s lock file.

The timer is persistent, so systemd can start a missed run after boot. `pleroma-prune.service` stops the timer during its own run and starts the timer again afterward. This start also catches up a missed run. Automatic reboot is disabled. `pending-reboot-check.service` sends a mail every Monday while a new kernel, a new initrd, or new boot parameters wait for a reboot. A reboot needs the operator for the [remote unlock](#remote-unlock).

To update the pinned inputs:

1. Run `nix flake update authentik-nix sops-nix impermanence disko` in the repository.
2. Read the upstream changes of each input.
3. Commit the lock file.
4. Deploy the commit after CI passed.

Two checks report that an update is due. `pinned-inputs-check.service` sends a mail every Monday while the inputs’ branches have commits that are missing from the lock file. The mail lists the newest commit subjects of each input. `authentik-update-check.service` sends a mail every day while authentik-nix offers a different Authentik release than the pinned release.

Each run writes an audit trail to the journal, and `journalctl -u nixos-upgrade.service` shows it. `nix flake update` lists every changed input revision. The post-start step prints the output of `nix store diff-closures` for the previous system and the new system. Automatic updates also bring major application and database migrations, and nobody reviews these migrations first. Apollo has no automatic rollback for a data migration.

About two hours before each run, CI [checks `main` with the same inputs updated](development.md#validation). If a mail reports a failed scheduled run, a check fails with that combination of inputs. Apollo is about to take that combination or already runs it. Read the log of the CI run. Then read `journalctl -u nixos-upgrade.service` and `systemctl --failed` on Apollo.

## DNS

INWX is the registrar and DNS host of the zones `ncrypt.at`, `mkoppmann.at`, and `cypherpunk.observer`. [dns/dnsconfig.js](../dns/dnsconfig.js) defines all records of these zones for [DNSControl](https://docs.dnscontrol.org/). DNSControl deletes every record that is missing from this file. INWX signs the zones with DNSSEC.

Each zone has Apollo’s addresses, and the web hosts of a zone are aliases of the zone. `matrix.ncrypt.at` is the exception and has address records of its own. [dns/hosts.json](../dns/hosts.json) lists the web hosts and the addresses. The flake check `dns-hosts` fails while that file differs from the Nginx virtual hosts or from Apollo’s addresses.

Run DNSControl from the checkout on the operator’s machine, in a terminal without an agent session. The INWX credentials are in `secrets/dnscontrol.yaml`, and only the admin key decrypts that file:

```bash
nix develop
read -rsp "Admin key: " SOPS_AGE_KEY && export SOPS_AGE_KEY; echo   # paste from KeePass
creds='!sops decrypt --output-type json secrets/dnscontrol.yaml'
dnscontrol preview --config dns/dnsconfig.js --creds "$creds"
dnscontrol push --config dns/dnsconfig.js --creds "$creds"
unset SOPS_AGE_KEY
```

`preview` lists the changes of a `push` and changes nothing itself. Push only from `main`. Before the push, the preview must show exactly the changes of the merged commits.

The CAA records allow certificates only for Apollo’s ACME account, and only with validation over HTTP. `/var/lib/acme` holds the account. If the account is lost, put the new account’s URI into the CAA records before Nginx requests certificates. This command prints the URI:

```bash
sudo bash -c 'grep -rho "\"uri\": *\"[^\"]*\"" /var/lib/acme/.lego/accounts'
```

A mail server fetches an MTA-STS policy again only after the `id` in the domain’s `_mta-sts` record changed. After you change a policy in the [websites module](../modules/services/websites.nix), set the `id` to the current time. Push the record after the deploy. A new virtual host needs its record before the deploy, because Nginx only gets a certificate for a name that resolves to Apollo.

## Routine health checks

```bash
systemctl --failed
systemctl list-timers --all
sudo borg-job-sidechest info --last 1
sudo zpool status rpool
findmnt --mountpoint /persist
findmnt --mountpoint /var/log
sudo wg show wg0
```

After a reboot, also check the retained service paths, the Fish history, and the application logins.

To check Vaultwarden’s notifications, check two things in a signed-in client. The request to `/notifications/hub` must get a WebSocket 101 handshake. A harmless edit must reach another client without a manual sync. Do not share URLs that contain access tokens.

To check the routing from WireGuard to the internet, open new IPv4 connections from a peer. The photo proxy also works only while the peer `10.100.0.2` is reachable.

## Pleroma administration

`pleroma_ctl` connects to the running node and needs the node’s cookie. Only the `pleroma` user can read the cookie:

```bash
sudo -u pleroma sh -c 'RELEASE_COOKIE=$(cat ~/.cookie) pleroma_ctl user list'
```

## WireGuard peers

The [WireGuard module](../modules/system/wireguard.nix) declares each peer as `peerN`. `N` is the last octet of the peer’s tunnel address. Each peer has a preshared key in sops, `wireguard_psk_peerN`, in addition to its key pair.

To add a peer:

1. Create the peer’s key pair on the device or with `wg genkey | tee private.key | wg pubkey`.
2. Add the peer’s public key to the WireGuard module under the next free name.
3. On Apollo, store a new preshared key in sops with the host key, outside the checkout:

```bash
sudo bash
cd /root && umask 077 && cp /etc/nixos/secrets/apollo.yaml .
psk=$(wg genpsk)
printf %s "$psk" | nix shell nixpkgs#sops nixpkgs#jq -c bash -c 'jq -Rs . | SOPS_AGE_KEY_FILE=/persist/var/lib/sops-nix/key.txt sops set --value-stdin apollo.yaml "[\"wireguard_psk_peerN\"]"'
echo "$psk"   # for the client configuration only
install -o mcp -m 644 apollo.yaml /home/mcp/ && rm apollo.yaml
```

Then copy `apollo.yaml` into the checkout. [Secrets](secrets.md#editing-secrets) describes this step.

The client needs this configuration:

```ini
[Interface]
PrivateKey = …
Address = 10.100.0.N/32
DNS = 10.100.0.1

[Peer]
PublicKey = …                  # sudo wg show wg0 public-key
PresharedKey = …
Endpoint = 152.53.35.165:51820
AllowedIPs = 10.100.0.0/24     # see below
PersistentKeepalive = 25
```

- With `AllowedIPs = 10.100.0.0/24`, the client reaches Apollo and Apollo’s services through the tunnel. Apollo does not forward packets between peers. With `0.0.0.0/0, ::/0`, the client sends all traffic through Apollo. The tunnel carries only IPv4, so IPv6 traffic is then dropped instead of bypassing the tunnel.
- The [admin gate](security.md#access) needs `DNS = 10.100.0.1`. Only with this setting does the client get the tunnel address for `idp.ncrypt.at`. Pleroma’s admin paths need `AllowedIPs = 0.0.0.0/0, ::/0` instead. On a server, leave `DNS` out. Otherwise the server’s name resolution depends on Apollo.
- A server that only answers requests from Apollo, such as the photo upstream on `peer2`, uses `AllowedIPs = 10.100.0.1/32`. This setting also drops traffic from other peers.

## Remote unlock

During the initrd stage, connect from an independent administrator machine. Use the private key that matches the declared public key of the administrator:

```bash
ssh -t -p 2222 -i /PATH/TO/ADMINISTRATOR_KEY root@152.53.35.165
```

Verify the fingerprint of the separate initrd host key. Then enter the ZFS unlock secret at the prompt. In the initrd, the key only opens this prompt. The key gets no shell and no forwarding.

Connect with plain `ssh`. Some terminals have an SSH integration that runs its own command at login, for example to install its terminfo. Such an integration gets no prompt, because the key runs the password agent instead of that command.

SSH may close the connection when the boot leaves the initrd. After the boot, SSH accepts connections only through WireGuard:

```bash
ssh -i /PATH/TO/ADMINISTRATOR_KEY mcp@10.100.0.1
```

If WireGuard, SSH, or the unlock is unavailable, use the provider’s console or rescue environment. The configured password hash does not reveal the plaintext sudo password. The disk encryption has no documented bypass. Without the unlock secret, the remaining recovery path is a restore from the backups with the independent backup credentials.

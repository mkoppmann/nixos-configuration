# Operations

[Repository overview](../README.md) · [Development](development.md) · [Services](services.md) · [Backups](backups.md) · [Recovery](recovery.md)

Run the commands from the checkout, in Bash. On Apollo, the administrator’s shell is Fish, so enter `bash` first. [Validate](development.md#validation) every change before you deploy it, and don’t deploy a commit with a failed CI run.

## Deployment

Apollo’s checkout is `/etc/nixos`. It belongs to the user `deploy`, which has no login. Run Git there as `sudo -u deploy git …`, never as root. Root builds the system from this checkout, so a Git command that changes the checkout still takes the sudo password. During a build, root only reads the checkout. The user `mcp` can also run read-only Git commands.

The [automatic updates](#automatic-updates) change the checkout’s `flake.lock`, which is usually newer than Git’s version. Discard the checkout’s `flake.lock` before you pull. The upgrade service updates the file again before it switches to the new system, so no input moves backward:

```bash
cd /etc/nixos
sudo -u deploy git checkout -- flake.lock && sudo -u deploy git pull --ff-only
sudo systemctl start nixos-upgrade.service
journalctl -u nixos-upgrade.service -n 100
```

`nixos-rebuild` builds from the lock file as it is in the checkout. After a pull, this is Git’s lock file, which is usually older than Apollo’s running system. A build from Git’s lock file moves packages backward, and Nextcloud refuses to start on data of a newer version. Before you run `nixos-rebuild` directly, for example with `test`, update the same inputs as the upgrade service:

```bash
sudo -u deploy nix flake update nixpkgs website wtcvss
sudo nixos-rebuild test --flake .#apollo
```

Never use `path:.#apollo`: a `path:` flake copies untracked files from `/etc/nixos` into the world-readable Nix store.

Apply a change to the network, the firewall, or SSH with `sudo nixos-rebuild test --flake .#apollo` first, and keep a second session open during the test. After the activation, check `systemctl --failed` and the application logins. `sudo journalctl -k -g 'loopback: |nginx-egress: '` lists every connection that the firewall rejected on loopback or from Nginx.

The firewall lets only root and a backend’s own clients connect to the backend’s loopback port. Test a backend with `sudo curl`. A request without `sudo` is refused, and `loopback-check.service` sends a mail about the refused request.

A switch can restart Nginx, which briefly interrupts every site. A rollback to an earlier system generation doesn’t undo an application’s data migration. The boot menu lists the ten newest generations, and the weekly garbage collection deletes generations older than 30 days.

To publish Apollo’s lock file, copy `/etc/nixos/flake.lock` into the repository and commit the file. It differs from Git’s lock file only in the automatically updated inputs.

## Automatic updates

The [automatic upgrade configuration](../modules/system/auto-upgrade.nix) schedules `nixos-upgrade` at 00:00, 06:00, 12:00, and 18:00 Europe/Vienna, with up to 30 minutes of random delay. The pre-start step of the service runs `nix flake update nixpkgs website wtcvss` in `/etc/nixos` as `deploy`. The service then builds the system and switches to it without writing to the checkout.

The other inputs, `authentik-nix`, `sops-nix`, `impermanence`, and `disko`, provide NixOS modules, which run as root. They stay at the revisions of Git’s lock file.

The timer is persistent, and systemd starts a missed run after boot. `pleroma-prune.service` stops the timer during its own run and starts the timer again afterward, which also catches up a missed run. Automatic reboot is disabled, and a reboot needs the operator for the [remote unlock](#remote-unlock). `pending-reboot-check.service` sends a [mail](monitoring.md) every Monday while a reboot is due.

To update the pinned inputs:

1. Run `nix flake update authentik-nix sops-nix impermanence disko` in the repository.
2. Read the upstream changes of each input.
3. Commit the lock file.
4. Deploy the commit after CI passed.

`pinned-inputs-check.service` and `authentik-update-check.service` send a mail while such an update is due.

Each run writes an audit trail to the journal of `nixos-upgrade.service`: `nix flake update` lists every changed input revision, and the post-start step prints the output of `nix store diff-closures` for the previous system and the new system. Automatic updates also bring major application and database migrations, which nobody reviews first, and Apollo has no automatic rollback for a data migration.

About two hours before each run, CI [checks `main` with the same inputs updated](development.md#validation). A mail about a failed scheduled run means that a check fails with a combination of inputs that Apollo is about to take or already runs. Read the log of the CI run, and then `journalctl -u nixos-upgrade.service` and `systemctl --failed` on Apollo.

## DNS

INWX is the registrar and DNS host of the zones `ncrypt.at`, `mkoppmann.at`, and `cypherpunk.observer`, and signs them with DNSSEC. [dns/dnsconfig.js](../dns/dnsconfig.js) defines all records of these zones for [DNSControl](https://docs.dnscontrol.org/), which deletes every record that is missing from this file.

Each zone has Apollo’s addresses, and its web hosts are aliases of the zone. `matrix.ncrypt.at` is the exception and has address records of its own. [dns/hosts.json](../dns/hosts.json) lists the web hosts and the addresses, and the flake check `dns-hosts` fails while that file differs from the Nginx virtual hosts or from Apollo’s addresses.

Run DNSControl from the checkout on the operator’s machine, in a terminal without an agent session. The INWX credentials are in `secrets/dnscontrol.yaml`, which only the admin key decrypts:

```bash
nix develop
read -rsp "Admin key: " SOPS_AGE_KEY && export SOPS_AGE_KEY; echo   # paste from KeePass
creds='!sops decrypt --output-type json secrets/dnscontrol.yaml'
dnscontrol preview --config dns/dnsconfig.js --creds "$creds"
dnscontrol push --config dns/dnsconfig.js --creds "$creds"
unset SOPS_AGE_KEY
```

`preview` lists the changes of a `push` and changes nothing itself. Push only from `main`, and only if the preview shows exactly the changes of the merged commits.

The CAA records allow certificates only for Apollo’s ACME account in `/var/lib/acme`, and only with validation over HTTP. If the account is lost, put the new account’s URI into the CAA records before Nginx requests certificates. This command prints the URI:

```bash
sudo bash -c 'grep -rho "\"accountURL\": *\"[^\"]*\"" /var/lib/acme/.lego/accounts'
```

A mail server only fetches an MTA-STS policy again after the `id` in the domain’s `_mta-sts` record changed. After a change of a policy in the [websites module](../modules/services/websites.nix), set the `id` to the current time, and push the record after the deploy. A new virtual host needs its record before the deploy, because Nginx only gets a certificate for a name that resolves to Apollo.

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

After a reboot, also check the persisted service paths, the Fish history, and the application logins.

To check Vaultwarden’s notifications, use a signed-in client: the request to `/notifications/hub` must get a WebSocket 101 handshake, and a harmless edit must reach another client without a manual sync. Don’t share URLs that contain access tokens.

To check the routing from WireGuard to the internet, open new IPv4 connections from a peer. The photo proxy only works while the peer `10.100.0.2` is reachable.

## Pleroma administration

`pleroma_ctl` connects to the running node and needs the node’s cookie, which only the `pleroma` user can read:

```bash
sudo -u pleroma sh -c 'RELEASE_COOKIE=$(cat ~/.cookie) pleroma_ctl user list'
```

## WireGuard peers

The [WireGuard module](../modules/system/wireguard.nix) declares each peer as `peerN`, where `N` is the last octet of the peer’s tunnel address. In addition to its key pair, each peer has the preshared key `wireguard_psk_peerN` in sops.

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

Then copy `apollo.yaml` into the checkout, as for a value [imported from Apollo](secrets.md#editing-secrets).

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

- With `AllowedIPs = 10.100.0.0/24`, the client reaches Apollo and Apollo’s services through the tunnel. Apollo doesn’t forward packets between peers. With `0.0.0.0/0, ::/0`, the client sends all traffic through Apollo. The tunnel carries only IPv4, so IPv6 traffic is then dropped instead of bypassing the tunnel.
- The [admin gate](security.md#access) needs `DNS = 10.100.0.1`, which gives the client the tunnel address for `idp.ncrypt.at`. Pleroma’s admin paths need `AllowedIPs = 0.0.0.0/0, ::/0` instead. On a server, leave `DNS` out, or the server’s name resolution depends on Apollo.
- A server that only answers requests from Apollo, such as the photo upstream on `peer2`, uses `AllowedIPs = 10.100.0.1/32`, which also drops traffic from other peers.

## Remote unlock

During the initrd stage, connect from an independent administrator machine with the private key that matches the declared public key of the administrator:

```bash
ssh -t -p 2222 -i /PATH/TO/ADMINISTRATOR_KEY root@152.53.35.165
```

Verify the fingerprint of the separate initrd host key, and enter the ZFS passphrase at the prompt. In the initrd, the key only opens this prompt and gets no shell and no forwarding.

Connect with plain `ssh`. Some terminals have an SSH integration that runs its own command at login, for example to install its terminfo. Such an integration gets no prompt, because the key runs the password agent instead of that command.

SSH can close the connection when Apollo leaves the initrd. After the boot, SSH accepts connections only through WireGuard:

```bash
ssh -i /PATH/TO/ADMINISTRATOR_KEY mcp@10.100.0.1
```

If WireGuard, SSH, or the unlock is unavailable, use the provider’s console or rescue environment. The configured password hash doesn’t reveal the sudo password, and the disk encryption has no documented bypass. Without the passphrase, the remaining recovery path is a restore from the backups with the independent backup credentials.

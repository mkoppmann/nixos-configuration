# Secrets and identities

[Repository overview](../README.md) · [Storage](storage.md) · [Recovery](recovery.md) · [Security](security.md)

[sops-nix](https://github.com/Mic92/sops-nix) decrypts the service secrets from `secrets/apollo.yaml` to `/run/secrets` at activation. The file is encrypted to the two [post-quantum age recipients](security.md#secrets) in `.sops.yaml`: the admin key and Apollo’s host key. Each module declares the owner and the mode of its secrets, and files that mix secret and non-secret settings are rendered from templates. The operator provisions the initrd host key by hand at the path in the [credential inventory](#credential-inventory). Never put a secret value into a Nix expression, because every user can read the Nix store.

The INWX credentials for [DNS changes](operations.md#dns) are in `secrets/dnscontrol.yaml`, in the format of DNSControl’s `creds.json` with the credentials under the key `inwx`. Apollo never changes DNS records, and this file is encrypted to the admin key only.

## Keys

| Key | Location |
| --- | --- |
| Admin (`age1pq1jqjfqh…`) | KeePass only, never as a file |
| Apollo host (`age1pq1sy6n0…`) | `/persist/var/lib/sops-nix/key.txt`, `root:root 0600`. KeePass holds a copy. |

Both keys come from `age-keygen -pq`. The SSH host keys are classical keys and are deliberately not used as age identities.

## Editing secrets

Run these commands in a terminal without an agent session. While `sops edit` runs, the plaintext is in a temporary file that your user can read.

```sh
nix develop
read -rsp "Admin key: " SOPS_AGE_KEY && export SOPS_AGE_KEY; echo   # paste from KeePass
sops edit secrets/apollo.yaml
unset SOPS_AGE_KEY
```

After a change of the recipients in `.sops.yaml`, encrypt the file again with `sops updatekeys secrets/apollo.yaml`. The flake check `secrets-encrypted` fails if a file in `secrets/` is not encrypted.

A value that already exists on Apollo is set there with the host key, and its plaintext never leaves the server:

```sh
sudo bash
cd /root && umask 077 && cp /etc/nixos/secrets/apollo.yaml .
nix shell nixpkgs#sops nixpkgs#jq -c bash -c 'printf %s "$(cat OLD_FILE)" | jq -Rs . | SOPS_AGE_KEY_FILE=/persist/var/lib/sops-nix/key.txt sops set --value-stdin apollo.yaml "[\"NAME\"]"'
install -o mcp -m 644 apollo.yaml /home/mcp/ && rm apollo.yaml
```

Then run `scp mcp@apollo:apollo.yaml secrets/apollo.yaml` in the checkout, and remove the copy on Apollo.

A new server can only decrypt the secrets after the host key was restored from KeePass to `/persist/var/lib/sops-nix/key.txt`, or after a new host key was added as a recipient with `sops updatekeys`.

## Credential inventory

The sops secrets are decrypted to `/run/secrets` and the rendered templates to `/run/secrets/rendered`, as `root:root 0400` unless the table names another reader.

| Credential | Contents | Notes |
| --- | --- | --- |
| `/run/secrets-for-users/mcp_password_hash` | yescrypt hash for `mcp`, decrypted before NixOS creates the users | Keep the actual sudo password in a separate place. |
| `/persist/credentials/initrd_host_ed25519_key` | Dedicated unencrypted Ed25519 SSH host key for the initrd | `root:root 0600`. The file must exist when NixOS installs the boot secrets. |
| `borg_passphrase` | Passphrase of the Borg repository | A new value cannot unlock existing archives. KeePass holds a copy. |
| `borg_ssh_key` | SSH client key that the Storage Box authorizes, with a trailing newline | KeePass holds a copy. |
| `healthchecks_backup_url`, `healthchecks_heartbeat_url` | healthchecks.io ping URLs | Anyone with one of these URLs can fake a ping. curl reads both from standard input. |
| `.env` in Gatus’ project on the monitoring host | Not in sops: the healthchecks.io ping URL of [Gatus](monitoring.md#running-gatus) and the password of its mail account | Only the operator is allowed to read the file. |
| `reporting_smtp_password` | Password for `reporting@ncrypt.at` | msmtp reads the file, so only root can send reports. |
| `wireguard_private_key` | WireGuard private key | Coordinate a change of the key with every peer. |
| `wireguard_psk_peer2` … `wireguard_psk_peer6` | Preshared key of each WireGuard peer, named after the last octet of the peer’s address | Each key must match the client configuration of its peer. |
| `actual_openid_client_secret` | Secret of Actual’s Authentik OIDC client | |
| `rendered/authentik.env` | systemd environment file with `authentik_secret_key`, `authentik_smtp_password`, and the OIDC client secrets `actual_openid_client_secret`, `immich_openid_client_secret`, `matrix_openid_client_secret`, and `nextcloud_openid_client_secret`, which the applications blueprint reads | Preserve the secret key together with the database. Actual, MAS, and Nextcloud read the same client secrets, and the copy in Immich must match its value. |
| `rendered/synapse-secrets.yaml` | The `synapse_*` secrets together with the email section, which Synapse merges into its configuration | Readable by `matrix-synapse` |
| `mas_homeserver_secret` | Secret for the integration of MAS and Synapse | Readable by `matrix-synapse` |
| `mas_encryption_key`, `mas_signing_key_1` … `mas_signing_key_4` | MAS’s encryption key in hexadecimal and its signing keys in PEM | With another encryption key, MAS can’t read the encrypted fields of its database. |
| `mas_smtp_password` | Password for `mas@ncrypt.at` | |
| `matrix_openid_client_secret` | Secret of MAS’s Authentik OIDC client | |
| `rendered/nextcloud-secrets.json` | The `nextcloud_*` secrets: instance ID, salt, secret, and SMTP password | |
| `nextcloud_openid_client_secret` | Secret of Nextcloud’s Authentik login | |
| `rendered/pleroma-secret.exs` | `pleroma_secret_key_base` and `pleroma_vapid_private_key`. The VAPID public key is in Nix. | Readable by `pleroma`. The two VAPID keys must form a pair. |
| `rendered/vaultwarden.env` | systemd environment file with `vaultwarden_smtp_password` | |

The values in sops have no quotes and no trailing newline, except `borg_ssh_key`, which ends with a newline. The templates insert the values verbatim. An environment file doesn’t have shell syntax and must not be sourced in a shell.

## Identity and shared keys

The SSH host key and the machine ID are [read from `/persist/etc`](storage.md#persisted-paths). The private host key must belong to root with mode `0600`, and the public key needs mode `0644`. The initrd has a separate host key, which is part of the boot artifacts and can reside on the unencrypted ESP. After a change of its source file, install the boot artifacts again and verify the new fingerprint.

A restore of the database contents alone recovers neither the identity of an application nor its encrypted data. Restore each of these generated identities together with the state that contains it:

- Synapse signing keys.
- Nextcloud instance configuration.
- Vaultwarden keys.
- Pleroma secrets and cookie.
- Authentik’s token signing key in its database.
- ACME account keys.

## Provisioning and access

Create `/persist/credentials` as `root:root 0700`. Prepare new files outside the checkout with `umask 077`, and install each file with an explicit owner, group, and mode. For a file with a static reader, use the actual runtime identity of the service. The boot credentials must exist before an installation or a rebuild, and the credentials of a service before it starts. Don’t print a value in command arguments, journals, or shared terminal recordings.

On a new installation, these tools can generate the values:

- Password hashes: `mkpasswd --method=yescrypt`, interactively.
- SSH keys: `ssh-keygen`.
- WireGuard keys: `wg genkey`.
- Preshared keys: `wg genpsk`.
- MAS’s encryption key and signing keys: `mas-cli config generate`.

During a recovery, restore the existing values. A replacement value gives no access to the existing Borg repository or to encrypted application state. Keep the [independent prerequisites](recovery.md#independent-prerequisites) of a recovery accessible without Apollo. The recovery of an archive must not depend on a secret that exists only inside that archive.

# Secrets and identities

[Repository overview](../README.md) · [Storage](storage.md) · [Recovery](recovery.md) · [Security](security.md)

[sops-nix](https://github.com/Mic92/sops-nix) manages the service secrets. sops encrypts `secrets/apollo.yaml` to two post-quantum age recipients: the admin key and Apollo’s host key. `.sops.yaml` lists both recipients. At activation, sops-nix decrypts the declared secrets to `/run/secrets`. Each module declares the owner and the mode of its secrets. Some files mix secret and non-secret settings, and sops-nix renders these files from templates. The operator provisions the initrd host key and the MAS files manually at the paths in the [credential inventory](#credential-inventory). Never put a secret value into a Nix expression, because every user can read Nix-store files. [Security](security.md#secrets) explains the reasons for this setup.

The INWX credentials for [DNS changes](operations.md#dns) are in `secrets/dnscontrol.yaml`. The file has the format of DNSControl’s `creds.json`, with the credentials under the key `inwx`. sops encrypts that file to the admin key only, because Apollo never changes DNS records.

## Keys

| Key | Location |
| --- | --- |
| Admin (`age1pq1jqjfqh…`) | KeePass only, never as a file |
| Apollo host (`age1pq1sy6n0…`) | `/persist/var/lib/sops-nix/key.txt`, `root:root 0600`. KeePass holds a copy. |

Both keys are post-quantum keys from `age-keygen -pq`. The configuration deliberately doesn’t use the SSH host keys as age identities, because they are classical keys.

## Editing secrets

Run these commands in a terminal without an agent session. While `sops edit` runs, a temporary file holds the plaintext, and your user can read that file.

```sh
nix develop
read -rsp "Admin key: " SOPS_AGE_KEY && export SOPS_AGE_KEY; echo   # paste from KeePass
sops edit secrets/apollo.yaml
unset SOPS_AGE_KEY
```

After you change the recipients in `.sops.yaml`, encrypt the file again with `sops updatekeys secrets/apollo.yaml`. The flake check `secrets-encrypted` fails if a file in `secrets/` is not encrypted.

To import a value that already exists on Apollo, set the value there with the host key. The plaintext then never leaves the server. Then copy the encrypted file back into the checkout:

```sh
sudo bash
cd /root && umask 077 && cp /etc/nixos/secrets/apollo.yaml .
nix shell nixpkgs#sops nixpkgs#jq -c bash -c 'printf %s "$(cat OLD_FILE)" | jq -Rs . | SOPS_AGE_KEY_FILE=/persist/var/lib/sops-nix/key.txt sops set --value-stdin apollo.yaml "[\"NAME\"]"'
install -o mcp -m 644 apollo.yaml /home/mcp/ && rm apollo.yaml
```

Run `scp mcp@apollo:apollo.yaml secrets/apollo.yaml` in the checkout, and then remove the copy on Apollo.

A new server can decrypt the secrets only after one of two steps. Restore the host key from KeePass to `/persist/var/lib/sops-nix/key.txt`. Alternatively, add a new host key as a recipient with `sops updatekeys`.

## Credential inventory

A configured consumer or the boot reads each path in this table. A file below a persisted service tree has a backing path under `/persist`. [Storage](storage.md#retained-paths) lists these trees.

| Path | Format and consumer | Access requirement |
| --- | --- | --- |
| `/run/secrets-for-users/mcp_password_hash` | sops secret `mcp_password_hash`: yescrypt hash for `mcp`. sops-nix decrypts it before NixOS creates the users. | `root:root 0400`. Keep the actual sudo password in a separate place. |
| `/persist/credentials/initrd_host_ed25519_key` | Dedicated unencrypted Ed25519 SSH host key for the initrd | `root:root 0600`. The file must exist when NixOS installs the boot secrets. |
| `/run/secrets/borg_passphrase` | sops secret `borg_passphrase` for the Borg repository | `root:root 0400`. A new value cannot unlock existing archives. KeePass holds a copy. |
| `/run/secrets/borg_ssh_key` | sops secret `borg_ssh_key`: SSH client key, with a trailing newline. The Storage Box authorizes this key. | `root:root 0400`. KeePass holds a copy. |
| `/run/secrets/healthchecks_backup_url`, `/run/secrets/healthchecks_heartbeat_url` | sops secrets: healthchecks.io ping URLs. Anyone with one of these URLs can fake a ping. | `root:root 0400`. The heartbeat unit gets its URL with `LoadCredential`, and curl reads both URLs from standard input. |
| `.env` in Gatus’ project on the monitoring host | Not in sops: the healthchecks.io ping URL of Gatus and the password of its mail account. [Monitoring](monitoring.md#running-gatus) describes this file. | Only the operator may read the file. Compose passes the values to the container. |
| `/run/secrets/reporting_smtp_password` | sops secret `reporting_smtp_password`: password for `reporting@ncrypt.at` | `root:root 0400`. msmtp reads the file, so only root can send reports. |
| `/run/secrets/wireguard_private_key` | sops secret `wireguard_private_key` | `root:root 0400`. If you change the key, coordinate the change with every peer. |
| `/run/secrets/wireguard_psk_peer2` … `wireguard_psk_peer6` | sops secrets with the preshared key of each WireGuard peer. The last octet of the peer’s address gives each secret its name. | `root:root 0400`. Each key must match the client configuration of its peer. |
| `/run/secrets/actual_openid_client_secret` | sops secret `actual_openid_client_secret` for Actual’s Authentik OIDC client | `root:root 0400`. `LoadCredential` passes the secret to the dynamic user. |
| `/run/secrets/rendered/authentik.env` | systemd environment file. sops-nix renders it from a template with `authentik_secret_key`, `authentik_smtp_password`, and four OIDC client secrets: `actual_openid_client_secret`, `immich_openid_client_secret`, `matrix_openid_client_secret`, and `nextcloud_openid_client_secret`. The applications blueprint reads the client secrets. | `root:root 0400`. Preserve the secret key together with the database. Actual and Nextcloud read the same client secrets. The copies in Immich and MAS must match these values. |
| `/run/secrets/rendered/synapse-secrets.yaml` | Template from the `synapse_*` secrets together with the email section. Synapse merges this file into its configuration. | `matrix-synapse` reader, `0400` |
| `/var/lib/matrix-synapse/mas_secret` | Raw secret for the integration of MAS and Synapse. Same value as MAS’s `homeserver_secret`. | `matrix-synapse` reader, `0600` |
| `/var/lib/private/matrix-authentication-service/secrets.yaml` | YAML with MAS encryption and signing keys, provider and client settings, and the SMTP password | Dynamic MAS reader, `0600` |
| `/var/lib/private/matrix-authentication-service/homeserver_secret` | Raw secret for the integration of MAS and Synapse | Dynamic MAS reader, `0600`. The value must match Synapse’s runtime configuration. |
| `/run/secrets/rendered/nextcloud-secrets.json` | Template from the `nextcloud_*` secrets (instance ID, salt, secret, SMTP password) | `root:root 0400`. `LoadCredential` passes the file to Nextcloud. |
| `/run/secrets/nextcloud_openid_client_secret` | sops secret `nextcloud_openid_client_secret` for Nextcloud’s Authentik login | `root:root 0400`. `LoadCredential` passes the secret to `nextcloud-oidc.service`. |
| `/run/secrets/rendered/pleroma-secret.exs` | Template from `pleroma_secret_key_base` and `pleroma_vapid_private_key`. The VAPID public key is in Nix. | `pleroma` reader, `0400`. The two VAPID keys must form a pair. |
| `/run/secrets/rendered/vaultwarden.env` | Template from `vaultwarden_smtp_password`. systemd environment file. | `root:root 0400` |

The values in sops have no quotes and no trailing newline. The exception is `borg_ssh_key`, which ends with a newline. Templates insert the values verbatim. The syntax of an environment file is not shell syntax, so do not source these files in a shell. Keep each MAS file complete, because the repository doesn’t declare the contents of the MAS files.

## Identity and shared keys

The normal Ed25519 SSH host key and the machine ID come from `/persist/etc`. [Storage](storage.md#retained-paths) lists both paths. The private host key must belong to root with mode `0600`, and the public key needs mode `0644`. The initrd has a separate host key. After you change the source file of that key, install the boot artifacts again and verify the new fingerprint. The boot artifacts include the initrd host key, so the key may reside on the unencrypted ESP.

Restore each of these generated identities together with the state that contains it:

- Synapse signing keys.
- MAS encryption and signing keys.
- Nextcloud instance configuration.
- Vaultwarden keys.
- Pleroma secrets and cookie.
- Authentik’s token signing key in its database.
- ACME account keys.

A restore of the database contents alone recovers neither the identity of an application nor its encrypted data.

MAS’s homeserver secret must match Synapse’s integration configuration. MAS has local passwords disabled, so a login needs the upstream login configuration in MAS’s runtime YAML.

## Provisioning and access

Create `/persist/credentials` as `root:root 0700`. Prepare new files in private, outside the checkout, with `umask 077`. Then install each file with an explicit owner, group, and mode. Provision the boot credentials before an installation or a rebuild. Provision the credentials of a service before you start the service. For a file with a static reader, use the actual runtime identity of the service. Do not print a value in command arguments, journals, or shared terminal recordings.

On a new installation, these tools can generate the values:

- Password hashes: `mkpasswd --method=yescrypt`, interactively.
- SSH keys: `ssh-keygen`.
- WireGuard keys: `wg genkey`.
- Preshared keys: `wg genpsk`.

Generate each unrelated secret separately. During a recovery, restore the existing values. A replacement value gives no access to the existing Borg repository or to encrypted application state.

For a service with a dynamic user, stop the service and then restore its complete backing tree. Keep an unchanged copy of the extracted tree, and let systemd manage the access to the state directory. Check the credentials from inside the namespace of the service, with its sandbox settings active. An ownership listing on the host alone can mislead you. Do not hard-code an old dynamic UID. Do not make the private parent directories traversable for other users.

Keep copies of these items accessible without Apollo:

- The boot credentials.
- The repository credentials.
- The verified SSH host fingerprints.
- The recovery material of the applications.

The server backups include many of these files. The recovery of an archive must not depend on a secret that exists only inside that archive.

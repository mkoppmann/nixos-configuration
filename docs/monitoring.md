# Monitoring

[Repository overview](../README.md) · [Backups](backups.md) · [Secrets](secrets.md) · [Security](security.md)

The [monitoring module](../modules/system/monitoring.nix) reports problems by mail to `admin@ncrypt.at`. Mail goes through msmtp with `reporting@ncrypt.at` at `smtp.webspace.bz:465`. The password is the sops secret `reporting_smtp_password`.

| Source | Reports |
| --- | --- |
| Any systemd service entering the failed state | Mail from `notify-failure@UNIT.service` with the unit’s status and last 30 journal lines |
| ZFS event daemon | Pool and device errors and finished scrubs (monthly) |
| `disk-space-check.timer`, daily | Fails, and so mails, while `rpool` or `/boot` is more than 80% full |
| `nginx-egress-check.timer`, every five minutes | Fails, and so mails, when the firewall rejected a connection that Nginx’s user started. The mail quotes the log lines. |
| `loopback-check.timer`, every five minutes | Fails, and so mails, when the firewall rejected a connection on loopback. The mail quotes the log lines, which name the uid and the port. Either a service lacks a rule, or a process tried a port of another service. |
| `authentik-update-check.timer`, daily | Fails, and so mails, while authentik-nix offers another Authentik release than the pinned one |
| `pinned-inputs-check.timer`, Mondays | Fails, and so mails, while the pinned flake inputs are behind their branches. The mail lists the newest commits. |
| `pending-reboot-check.timer`, Mondays | Fails, and so mails, while the booted kernel, kernel modules, initrd or boot parameters differ from the current system’s. Only a reboot applies them. |
| `zfs-rollback-check.service`, at boot | Fails, and so mails, when the root dataset was not rolled back |
| healthchecks.io | The nightly backup and a heartbeat every five minutes. Alerts when a ping is late. |

A service that `Restart=` restarts only fails once it hits its restart limit. ACME renewals report through their failing `acme-*.service` units.

Apollo cannot report its own outage. healthchecks.io notices missing pings when Apollo is down or offline. It notifies through channels configured there, independent of Apollo, so its alerts also arrive while Apollo’s mail is broken. Its ping URLs are the sops secrets `healthchecks_backup_url` and `healthchecks_heartbeat_url`.

## Logins and changes

A failure mail reports a broken service. SSH and Authentik also mail about events that are rare on Apollo and that an intruder would cause. [Security](security.md#detection) gives the reasons.

Every SSH login sends a mail to `admin@ncrypt.at` with the user and the client’s address. The [SSH module](../modules/system/ssh.nix) adds a rule to the PAM service `sshd`. PAM sends the mail before the session opens, so the session can’t stop the mail. If the mail fails, the login continues and `ssh-login-mail` writes a line to the journal. A mail server that doesn’t answer delays the login by up to 20 seconds.

The [alerts blueprint](../modules/services/authentik/alerts.yaml) makes Authentik notify about these events:

- A superuser signs in.
- A request creates, changes or deletes a user, a group, a token or a part of the configuration, such as an application, a provider, a flow or a policy.
- A request adds or deletes a device for the second factor.
- A user starts to impersonate another user.
- A user views a token’s key, or views or downloads a certificate or its private key.

Authentik mails the members of its group `authentik Admins` from `idp@ncrypt.at`, at the addresses of their accounts. A member without an address gets no mail. Authentik also shows each notification in its interface. It doesn’t notify about a failed login, which anyone can cause, or about the login of another user. A login with a code changes the user’s device, so the rule leaves out changes to an existing device. A blueprint changes objects without a request, so a deploy sends no mail.

## Checks from outside

A unit can run while its service is broken for users. Gatus therefore runs on the monitoring host, a machine outside Apollo. Every five minutes it requests each web host over HTTPS, the way users reach it. [gatus/config.yaml](../gatus/config.yaml) holds one check per host. A check fails when the status or the body of the response is wrong, or when the certificate expires within seven days. Where an application has one, the check requests a URL that reports the application’s health. The other checks request a URL whose answer is known.

After two failed checks in a row, Gatus mails `admin@ncrypt.at` through a mail account that doesn’t depend on Apollo. It mails again when the check passes. Gatus also requests a healthchecks.io ping URL every five minutes, so healthchecks.io alerts when the monitoring host goes silent.

Gatus keeps its results in memory. Its status page on port 8080 of the monitoring host starts empty after every restart. A restart also forgets which checks failed, so no mail reports their recovery. The page needs no login and shows neither the ping URL nor a password.

The flake check `gatus-config` starts the Gatus of nixpkgs with the configuration. It fails while Gatus rejects the configuration or ignores the mail alerts. It also fails while the checked hosts differ from [dns/hosts.json](../dns/hosts.json), so a new virtual host needs a check.

### Running Gatus

The monitoring host needs Docker Compose, from its command line or from an app that runs Compose projects. It needs neither Git nor Nix. The project is one directory with three files: copies of [compose.yaml](../gatus/compose.yaml) and [config.yaml](../gatus/config.yaml), and `.env`. `compose.yaml` pins the image by digest and takes these variables from `.env`:

| Variable | Value |
| --- | --- |
| `HEALTHCHECKS_PING_URL` | Ping URL of a healthchecks.io check with a period of five minutes. Anyone holding it can fake a ping. |
| `SMTP_HOST`, `SMTP_PORT` | Mail server for the alerts |
| `SMTP_FROM` | Sender address, which is also the login name |
| `SMTP_PASSWORD` | Password of that account |

Only the operator may read `.env`. Gatus inserts the values into the text of its configuration. A value with a quote, a backslash or a dollar sign can therefore arrive changed. Compose doesn’t report a missing variable. Gatus then rejects its configuration or ignores the mail settings. Copy `config.yaml` before the first start, because Docker creates a directory in place of a missing file.

If one of the two files changes in the repository, copy it to the project again. Then create the container again and read its log. The container keeps the configuration that it started with. An app has its own controls for both steps. With the command line, in the project’s directory:

```bash
docker compose up -d --force-recreate
docker compose logs gatus | grep -o 'configuredProviders=[^;]*'
```

The log must contain `configuredProviders=[email]`. Gatus ignores mail settings that are incomplete, and then sends no alert. The line doesn’t show that the mail server accepts the login. After the first start and after every change of the mail settings, test the alert:

1. In the project’s `config.yaml`, change the expected status of one check to a wrong value.
2. Create the container again and wait for the mail, which comes after two checks.
3. Restore the file and create the container again. No mail reports the recovery, because the restart cleared the failed check.

No check reports a newer Gatus release. To update, set the new tag and its digest in `compose.yaml`. Any machine with Docker prints the digest:

```bash
docker buildx imagetools inspect ghcr.io/twin/gatus:TAG | grep -m1 Digest
```

## Commands

```bash
# Send a test mail through the same path.
printf 'Subject: Test\n\nTest\n' | sudo msmtp admin@ncrypt.at
# Simulate a failure report.
sudo systemctl start notify-failure@test.service
journalctl -u 'notify-failure@*' --since today
# Mails about SSH logins that Apollo could not send.
journalctl -t ssh-login-mail
```

To test Authentik’s mail, open the notification transport `Alert mail` in the admin interface and use its test action. Authentik then sends a notification to the signed-in user.

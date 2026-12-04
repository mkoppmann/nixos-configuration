# Monitoring

[Repository overview](../README.md) · [Backups](backups.md) · [Secrets](secrets.md) · [Security](security.md)

The [monitoring module](../modules/system/monitoring.nix) reports problems by mail to `admin@ncrypt.at`. msmtp sends the mail from `reporting@ncrypt.at` through `smtp.webspace.bz:465`. The password is the sops secret `reporting_smtp_password`.

Every systemd service that enters the failed state sends a mail. Each check in this table is such a service. A check fails on purpose while its condition is true, and the failure sends the mail.

| Source | Report |
| --- | --- |
| Any systemd service that enters the failed state | `notify-failure@UNIT.service` sends a mail with the unit’s status and its last 30 journal lines |
| ZFS event daemon | A mail about each pool error, each device error, and each finished scrub. A scrub runs every month. |
| `disk-space-check.timer`, daily | The check fails while `rpool` or `/boot` is more than 80% full |
| `nginx-egress-check.timer`, every five minutes | The check fails when the firewall rejected a connection from Nginx’s user. The mail quotes the log lines. |
| `loopback-check.timer`, every five minutes | The check fails when the firewall rejected a connection on loopback. The mail quotes the log lines, which name the uid and the port. Either a service lacks a rule, or a process tried to connect to the port of another service. |
| `authentik-update-check.timer`, daily | The check fails while authentik-nix offers a different Authentik release than the pinned release |
| `pinned-inputs-check.timer`, Mondays | The check fails while the pinned flake inputs are behind their branches. The mail lists the newest commits. |
| `pending-reboot-check.timer`, Mondays | The check fails while the booted kernel, kernel modules, initrd, or boot parameters differ from those of the current system. Only a reboot applies the new ones. |
| `zfs-rollback-check.service`, at boot | The check fails when the boot did not roll the root dataset back |
| healthchecks.io | Apollo sends a ping to healthchecks.io after the nightly backup, and a heartbeat ping every five minutes. healthchecks.io sends an alert when a ping is late. |

systemd restarts a service that has a `Restart=` setting. Such a service enters the failed state only after it reached its restart limit. A failed ACME renewal fails its `acme-*.service` unit, and that failure sends the mail.

Apollo cannot report its own outage. When Apollo is down or offline, healthchecks.io receives no pings and sends an alert. healthchecks.io sends its alerts through its own channels, which are independent of Apollo. The alerts therefore also arrive while Apollo’s mail is broken. The ping URLs are the sops secrets `healthchecks_backup_url` and `healthchecks_heartbeat_url`.

## Logins and changes

A failure mail reports a broken service. SSH and Authentik also send a mail about some events that are rare on Apollo. An intruder would cause such events. [Security](security.md#detection) explains the reasons for this.

Every SSH login sends a mail to `admin@ncrypt.at` with the user and the client’s address. The [SSH module](../modules/system/ssh.nix) adds a rule to the PAM service `sshd`. PAM sends the mail before the session opens, so the session can’t stop the mail. If PAM can’t send the mail, the login continues, and `ssh-login-mail` writes a line to the journal. If the mail server doesn’t answer, the login waits for up to 20 seconds.

The [alerts blueprint](../modules/services/authentik/alerts.yaml) makes Authentik send a notification for each of these events:

- A superuser signs in.
- A request creates, changes, or deletes a user, a group, a token, or a part of the configuration. Applications, providers, flows, and policies are such parts.
- A request adds or deletes a device for the second factor.
- A user starts to impersonate another user.
- A user views a token’s key, or views or downloads a certificate or its private key.

Authentik sends each notification as a mail from `idp@ncrypt.at` to the members of its group `authentik Admins`. Authentik uses the addresses of their accounts, so a member without an address gets no mail. Authentik also shows each notification in its interface.

Authentik sends no notification for a failed login, because anyone can cause a failed login. It also sends none for the login of a user who is not a superuser. A login with a code changes the user’s device, so the rule ignores changes to an existing device. A blueprint changes objects without a request, so a deploy sends no mail.

## Checks from outside

A unit can run while its service is broken for users. Gatus therefore runs on the monitoring host, a machine outside Apollo. Every five minutes, Gatus requests each web host over HTTPS, like a user. [gatus/config.yaml](../gatus/config.yaml) holds one check per host. A check fails in three cases: the response has the wrong status, the response has the wrong body, or the certificate expires within seven days. If an application has a health URL, the check requests that URL. The other checks request a URL with a known answer.

After two failed checks in a row, Gatus sends a mail to `admin@ncrypt.at` through a mail account that doesn’t depend on Apollo. Gatus sends a second mail when the check passes again. Gatus also requests a healthchecks.io ping URL every five minutes. healthchecks.io therefore sends an alert when the monitoring host stops sending pings.

Gatus keeps its results in memory. Its status page on port 8080 of the monitoring host is empty after every restart. After a restart, Gatus also has no record of the failed checks, so it sends no mail about their recovery. The page needs no login. It shows neither the ping URL nor a password.

The flake check `gatus-config` starts the Gatus of nixpkgs with the configuration. The flake check fails while Gatus rejects the configuration or ignores the mail alerts. It also fails while the checked hosts differ from [dns/hosts.json](../dns/hosts.json). A new virtual host therefore needs a Gatus check.

### Running Gatus

The monitoring host needs Docker Compose, from its command line or from an app that runs Compose projects. It needs neither Git nor Nix. The project is one directory with three files: a copy of [compose.yaml](../gatus/compose.yaml), a copy of [config.yaml](../gatus/config.yaml), and `.env`. `compose.yaml` pins the image by digest and reads these variables from `.env`:

| Variable | Value |
| --- | --- |
| `HEALTHCHECKS_PING_URL` | Ping URL of a healthchecks.io check with a period of five minutes. Anyone with this URL can fake a ping. |
| `SMTP_HOST`, `SMTP_PORT` | Mail server for the alerts |
| `SMTP_FROM` | Sender address, which is also the login name |
| `SMTP_PASSWORD` | Password of that account |

Only the operator may read `.env`. Gatus inserts the values into the text of its configuration. A quote, a backslash, or a dollar sign in a value can therefore change the value. Compose doesn’t report a missing variable. Gatus then rejects its configuration or ignores the mail settings. Copy `config.yaml` before the first start, because Docker creates a directory in place of a missing file.

If one of the two files changes in the repository, copy the file to the project again. Then create the container again and read its log. A running container keeps the configuration from its start. An app has its own controls for both steps. On the command line, run these commands in the project’s directory:

```bash
docker compose up -d --force-recreate
docker compose logs gatus | grep -o 'configuredProviders=[^;]*'
```

The log must contain `configuredProviders=[email]`. Gatus ignores incomplete mail settings and then sends no alert. The log line doesn’t prove that the mail server accepts the login. Test the alert after the first start and after every change of the mail settings:

1. In the project’s `config.yaml`, change the expected status of one check to a wrong value.
2. Create the container again and wait for the mail. Gatus sends the mail after two checks.
3. Restore the file and create the container again. Gatus sends no mail about the recovery, because the restart cleared the failed check.

No check reports a newer Gatus release. To update Gatus, set the new tag and its digest in `compose.yaml`. Any machine with Docker prints the digest:

```bash
docker buildx imagetools inspect ghcr.io/twin/gatus:TAG | grep -m1 Digest
```

## New vulnerabilities

Apollo’s automatic updates install a fix after nixpkgs ships it. Until then, a new vulnerability can need a mitigation from the operator. A [workflow](../.github/workflows/advisories.yml) therefore reads five sources every 15 minutes:

- New records of the CVE List.
- New entries of CISA’s catalog of Known Exploited Vulnerabilities.
- Releases of the upstream projects whose notes mention a security fix.
- Security advisories that the upstream projects publish on GitHub.
- Entries of an upstream project’s announcement feed that mention a security fix. Pleroma publishes its releases on its own server and announces a security release in this feed.

[advisories/watch.json](../advisories/watch.json) lists the components within reach of an attacker and the rules that match a record to a component. A component of tier `daily` gets many records, so only the daily run reports it. Every run reports an exploited vulnerability.

For new matches, [advisories/poll.py](../advisories/poll.py) opens an issue in a private repository. The issue lists references and component names, and no text from an advisory. An agent-based scheduled task reads the issue. It checks each match against Apollo’s configuration and versions and writes its verdict into the issue. If a match needs action, the task sends an alert to the operator’s phone and leaves the issue open. The task changes neither this repository nor Apollo.

The issues are the script’s only state. A run reports only the matches that no issue lists yet, and it looks back further than 15 minutes. A skipped run therefore loses nothing.

The script sends a ping to healthchecks.io after each run. It sends a failure in two cases: a source is unreadable, or an issue has no verdict after three hours. The task sends its own ping once a day. healthchecks.io therefore sends an alert when the workflow or the task stops.

The workflow log holds counts only. The verdicts stay in the private repository, because a verdict can describe a weakness before its fix.

The flake check `advisory-watch` validates the list. It fails while the hosts of the components differ from [dns/hosts.json](../dns/hosts.json). A new virtual host therefore needs a component. No check reports a new service without a virtual host, or a new library that reads data from the internet.

The workflow reads two repository secrets:

| Secret | Value |
| --- | --- |
| `TRIAGE_TOKEN` | Fine-grained token with read and write access to the issues of the private repository, and no other permission. Anyone with this token can open issues there. |
| `ADVISORIES_HEALTHCHECK_URL` | Ping URL of a healthchecks.io check with a period of 15 minutes. Anyone with this URL can fake a ping. |

To test the whole path, start the workflow by hand with the mode `test`. The script opens a test issue, and the task answers with a test alert and closes the issue.

## Commands

```bash
# Send a test mail through the same path.
printf 'Subject: Test\n\nTest\n' | sudo msmtp admin@ncrypt.at
# Simulate a failure report.
sudo systemctl start notify-failure@test.service
journalctl -u 'notify-failure@*' --since today
# List the SSH login mails that Apollo could not send.
journalctl -t ssh-login-mail
```

To test Authentik’s mail, open the notification transport `Alert mail` in the admin interface and use its test action. Authentik then sends a notification to the signed-in user.

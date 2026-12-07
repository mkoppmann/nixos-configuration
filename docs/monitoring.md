# Monitoring

[Repository overview](../README.md) · [Backups](backups.md) · [Secrets](secrets.md) · [Security](security.md)

The [monitoring module](../modules/system/monitoring.nix) reports problems by mail to `admin@ncrypt.at`. msmtp sends the mail from `reporting@ncrypt.at` through `smtp.webspace.bz:465` with the sops secret `reporting_smtp_password`.

Every systemd service that enters the failed state sends a mail. Each check in this table is such a service and fails on purpose while its condition is true.

| Source | Report |
| --- | --- |
| Any systemd service that enters the failed state | `notify-failure@UNIT.service` sends a mail with the unit’s status and its last 30 journal lines |
| ZFS event daemon | A mail about each pool error, each device error, and each finished scrub. A scrub runs every month. |
| `disk-space-check.timer`, daily | Fails while `rpool` or `/boot` is more than 80% full |
| `nginx-egress-check.timer`, every five minutes | Fails when the firewall rejected a connection from Nginx’s user. The mail quotes the log lines. |
| `loopback-check.timer`, every five minutes | Fails when the firewall rejected a connection on loopback. The mail quotes the log lines, which name the uid and the port. Either a service lacks a rule, or a process tried to connect to the port of another service. |
| `authentik-update-check.timer`, daily | Fails while authentik-nix offers a different Authentik release than the pinned release |
| `pinned-inputs-check.timer`, Mondays | Fails while the pinned flake inputs are behind their branches. The mail lists the newest commits. |
| `pending-reboot-check.timer`, Mondays | Fails while the booted kernel, kernel modules, initrd, or boot parameters differ from those of the current system |
| `zfs-rollback-check.service`, at boot | Fails when the root dataset was not rolled back at boot |
| healthchecks.io | Apollo sends a ping after the nightly backup and a heartbeat ping every five minutes. healthchecks.io sends an alert when a ping is late. |

A service with a `Restart=` setting only enters the failed state after it reached its restart limit. A failed ACME renewal fails its `acme-*.service` unit.

Apollo cannot report its own outage. When Apollo is down or offline, healthchecks.io receives no pings and sends an alert through its own channels, which also arrives while Apollo’s mail is broken. The ping URLs are the sops secrets `healthchecks_backup_url` and `healthchecks_heartbeat_url`.

## Logins and changes

SSH and Authentik also send a mail about events that are rare on Apollo and that an [intruder would cause](security.md#detection).

Every SSH login sends a mail to `admin@ncrypt.at` with the user and the client’s address. A PAM rule of the [SSH module](../modules/system/ssh.nix) sends the mail before the session opens, so the session can’t stop the mail. If the mail can’t be sent, the login continues, and `ssh-login-mail` writes a line to the journal. If the mail server doesn’t answer, the login waits for up to 20 seconds.

The [alerts blueprint](../modules/services/authentik/alerts.yaml) makes Authentik send a notification for each of these events:

- A superuser signs in.
- A request creates, changes, or deletes a user, a group, a token, or a part of the configuration, such as an application, a provider, a flow, or a policy.
- A request adds or deletes a device for the second factor.
- A user starts to impersonate another user.
- A user views a token’s key, or views or downloads a certificate or its private key.

Each notification is shown in Authentik’s interface and sent as a mail from `idp@ncrypt.at` to the members of the group `authentik Admins`. A member whose account has no address gets no mail.

No notification is sent for a failed login, which anyone can cause, or for the login of a user who is not a superuser. A login with a code changes the user’s device, so the rule ignores changes to an existing device. A deploy sends no mail, because a blueprint changes objects without a request.

## Checks from outside

A unit can run while its service is broken for users. Gatus runs on the monitoring host, a machine outside Apollo, and requests each web host over HTTPS every five minutes, like a user. [gatus/config.yaml](../gatus/config.yaml) holds one check per host. A check fails if the response has the wrong status or the wrong body, or if the certificate expires within seven days. It requests the health URL of an application that has one, and otherwise a URL with a known answer.

After two failed checks in a row, Gatus sends a mail to `admin@ncrypt.at` through a mail account that doesn’t depend on Apollo, and a second mail when the check passes again. Gatus also requests a healthchecks.io ping URL every five minutes, and healthchecks.io sends an alert when the monitoring host stops sending pings.

Gatus keeps its results in memory. After a restart, its status page on port 8080 of the monitoring host is empty, and Gatus sends no mail about the recovery of a check that failed before. The page needs no login and shows neither the ping URL nor a password.

The flake check `gatus-config` starts the Gatus of nixpkgs with the configuration, and fails while Gatus rejects the configuration or ignores the mail alerts. It also fails while the checked hosts differ from [dns/hosts.json](../dns/hosts.json), so a new virtual host needs a Gatus check.

### Running Gatus

The monitoring host needs Docker Compose, from its command line or from an app that runs Compose projects, and neither Git nor Nix. The project is a directory with a copy of [compose.yaml](../gatus/compose.yaml), a copy of [config.yaml](../gatus/config.yaml), and `.env`. `compose.yaml` pins the image by digest and reads these variables from `.env`:

| Variable | Value |
| --- | --- |
| `HEALTHCHECKS_PING_URL` | Ping URL of a healthchecks.io check with a period of five minutes. Anyone with this URL can fake a ping. |
| `SMTP_HOST`, `SMTP_PORT` | Mail server for the alerts |
| `SMTP_FROM` | Sender address, which is also the login name |
| `SMTP_PASSWORD` | Password of that account |

Only the operator is allowed to read `.env`. Gatus inserts the values into the text of its configuration, where a quote, a backslash, or a dollar sign can change a value. Compose doesn’t report a missing variable, and Gatus then rejects its configuration or ignores the mail settings. Copy `config.yaml` before the first start, because Docker creates a directory in place of a missing file.

A running container keeps the configuration from its start. If one of the two files changes in the repository, copy the file to the project again. Then create the container again and read its log. An app has its own controls for both steps. On the command line, run these commands in the project’s directory:

```bash
docker compose up -d --force-recreate
docker compose logs gatus | grep -o 'configuredProviders=[^;]*'
```

The log must contain `configuredProviders=[email]`. Gatus ignores incomplete mail settings and then sends no alert. This log line doesn’t prove that the mail server accepts the login. Test the alert after the first start and after every change of the mail settings:

1. In the project’s `config.yaml`, change the expected status of one check to a wrong value.
2. Create the container again and wait for the mail, which Gatus sends after two checks.
3. Restore the file and create the container again. Gatus sends no mail about the recovery, because the restart cleared the failed check.

No check reports a newer Gatus release. To update Gatus, set the new tag and its digest in `compose.yaml`. Any machine with Docker prints the digest:

```bash
docker buildx imagetools inspect ghcr.io/twin/gatus:TAG | grep -m1 Digest
```

## New vulnerabilities

Apollo’s automatic updates install a fix after nixpkgs ships it. Until then, a new vulnerability can need a mitigation from the operator. A [workflow](../.github/workflows/advisories.yml) reads these sources every 15 minutes:

- New records of the CVE List.
- New entries of CISA’s catalog of Known Exploited Vulnerabilities.
- Releases of the upstream projects whose notes mention a security fix.
- Security advisories that the upstream projects publish on GitHub.
- Entries of an upstream project’s announcement feed that mention a security fix. Pleroma publishes its releases on its own server and announces a security release in this feed.

[advisories/watch.json](../advisories/watch.json) lists the components within reach of an attacker and the rules that match a record to a component. A component of tier `daily` gets many records, so only the daily run reports it. Every run reports an exploited vulnerability.

For new matches, [advisories/poll.py](../advisories/poll.py) opens an issue in a private repository. The issue lists references and component names, and no text from an advisory. An agent-based scheduled task checks each match against Apollo’s configuration and versions and writes its verdict into the issue. If a match needs action, the task sends an alert to the operator’s phone and leaves the issue open. The task changes neither this repository nor Apollo.

The issues are the script’s only state. A skipped run loses nothing, because each run looks back further than 15 minutes and reports only the matches that no issue lists yet.

The script sends a ping to healthchecks.io after each run, and a failure if a source is unreadable or an issue has no verdict after three hours. The task sends its own ping once a day, and healthchecks.io sends an alert when the workflow or the task stops.

The workflow log holds counts, issue numbers, and the names of sources. The verdicts stay in the private repository, because a verdict can describe a weakness before its fix.

The flake check `advisory-watch` validates the list and fails while the hosts of the components differ from [dns/hosts.json](../dns/hosts.json), so a new virtual host needs a component. No check reports a new service without a virtual host, or a new library that reads data from the internet.

The workflow reads these repository secrets:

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

To test Authentik’s mail, open the notification transport `Alert mail` in the admin interface and use its test action, which sends a notification to the signed-in user.

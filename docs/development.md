# Development

[Repository overview](../README.md) · [Design](design.md) · [Operations](operations.md)

This document describes how to change and verify the configuration. The [agent guide](../AGENTS.md) holds the rules for contributors.

## Validation

Run these commands on a machine with Nix and enabled flakes:

```bash
nix fmt
nix flake check --no-build --all-systems
```

With `--no-build`, Nix evaluates the complete `x86_64-linux` system and every check of every system, and builds nothing. Nix only sees Git-tracked files, so run `git add` on new files first.

[CI](../.github/workflows/check.yml) runs on every push. It scans the Git history for secrets and builds every `x86_64-linux` flake check:

- The system closure.
- The NixOS VM tests.
- `nginx -t` on the generated Nginx configuration, and the TLS settings of that configuration.
- Formatting and lints.
- The DNS records.
- The Gatus configuration.
- The advisory watch list.
- The encrypted secrets.
- The targets of Markdown links.

The whole-system test, which boots the complete configuration, runs in a second job at the same time. CI stores its build results in the public Cachix cache `mkoppmann-apollo`, so a later run rebuilds only the changed derivations. Apollo does not use that cache.

The same workflow runs four times a day on `main`. It first updates the inputs listed in [updated-inputs.json](../modules/system/updated-inputs.json). Apollo’s [automatic updates](operations.md#automatic-updates) update the same inputs. The workflow commits nothing. GitHub sends the mail about a failed scheduled run to one user. At first, the recipient is the creator of the workflow. A user who changes the schedule becomes the recipient. A user who enables the stopped workflow again also becomes the recipient. GitHub stops the schedule in a repository without activity for 60 days.

A check that passes on macOS doesn’t prove the Linux build. The Linux build sandbox differs from the macOS sandbox, for example in its CA certificates.

A machine with an ARM processor runs the VM tests without CI. The machine needs an `aarch64-linux` builder, which builds the systems of the test machines.

On macOS, build a VM test as an `aarch64-darwin` check:

```bash
nix build --print-build-logs .#checks.aarch64-darwin.secrets
```

The test driver and QEMU then run on macOS, and the test machines are `aarch64-linux`. A macOS build can run without a sandbox, so QEMU gives the test machines no way to the network. A `nix flake check` without `--no-build` runs these tests too.

Two checks have no `aarch64-darwin` variant. In `disk-layout`, disko’s test library puts a Linux program into the test driver. `gatus-config` starts Gatus, which reaches the real hosts without a sandbox. The builder runs both as `aarch64-linux` checks, and it runs the other VM tests in the same way:

```bash
nix build --print-build-logs .#checks.aarch64-linux.disk-layout
```

The builder needs KVM for an `aarch64-linux` VM test. If the builder is a virtual machine, the test machines boot slowly. The test driver stops a test with `Shell did not start in time` when a test machine boots too slowly.

A local run differs from CI in three points:

- The test machines are `aarch64-linux`. Apollo is `x86_64-linux`, and only CI tests that architecture.
- `toplevel` and `nginx-config` use Apollo’s own system, so they exist only for `x86_64-linux`.
- In an `aarch64-darwin` check, the test driver and QEMU are macOS programs.

## Comparing system builds

A refactor should leave the system unchanged. The system derivation embeds the Git revision, so pin the revision before you compare:

```bash
drv() {
  nix eval --raw --impure --expr "
    let
      f = builtins.getFlake \"$1\";
      s = f.nixosConfigurations.apollo.extendModules {
        modules = [ { system.configurationRevision = f.inputs.nixpkgs.lib.mkForce \"pinned\"; } ];
      };
    in s.config.system.build.toplevel.drvPath"
}
before=$(drv "git+file://$PWD?ref=main")
after=$(drv "git+file://$PWD")
[ "$before" = "$after" ] && echo unchanged
nix shell nixpkgs#nix-diff -c nix-diff --skip-already-compared "$before" "$after"
```

`nix-diff` names every derivation that differs. Expect differences in two cases. In the first case, a file name reaches the store, such as the name of a renamed file referenced with `${./file}`. In the second case, reordered imports change the order of merged lists.

## Tests

The [VM tests](../tests/) boot the real modules and check their behavior. They don’t compare the configuration with itself. Apollo’s tests can’t extend nixpkgs’ own tests, because the test scripts of nixpkgs don’t merge. The tests therefore build minimal nodes around Apollo’s modules. For that reason, the Authentik sandbox and the Nextcloud sandbox each have their own file: a test imports the sandbox without the rest of the service. The Authentik test also loads the alerts blueprint. The Pleroma test imports the whole module. [tests/sops.nix](../tests/sops.nix) provides a test key and encrypted values for secrets.

[tests/apollo.nix](../tests/apollo.nix), the whole-system test, boots the complete configuration instead: every module of [configuration.nix](../configuration.nix) on a fresh disk. The test fails in four cases:

- An activation step or a unit fails during boot.
- A request to a virtual host gets no answer through Nginx.
- A response has no HSTS header, or more than one.
- The firewall rejected a connection of a service on loopback, or a connection from Nginx’s user.

The build and the tests of single services miss some errors, such as a service that doesn’t start with its real settings. The whole-system test catches these errors. It runs in addition to the other tests. Those tests check behavior that a boot alone doesn’t exercise. The test machine differs from Apollo in these points, because a VM can’t provide them:

- `/persist` is a directory on the VM’s disk. The VM has no pool, so the boot unlocks nothing and doesn’t roll the root file system back. The remote unlock has its own test, [tests/remote-unlock.nix](../tests/remote-unlock.nix).
- The test generates a value for every declared secret. A new secret needs a line in the test only if its consumer expects a certain format, as WireGuard does for its keys.
- A certificate authority built for the test signs the certificates, and the machine trusts this authority. The test runs no ACME order.
- The host names resolve to the machine itself, which has no other network. Nginx therefore answers requests for the photo server’s host with 502 or 504.
- No timer fires during the test.
- No module creates the following things on Apollo, so the test creates them: the machine ID, the secret files of Matrix Authentication Service, and Synapse’s copy of their shared secret.

The state is new on every run. The test therefore also shows that the services start on an empty `/persist`. It doesn’t show that they still start with Apollo’s data.

[tests/remote-unlock.nix](../tests/remote-unlock.nix) covers the unlock during boot. The whole-system test skips this step. A server with Apollo’s initrd settings, SSH settings, and disk layout creates the encrypted pool on a second disk. The server then reboots with its root on that pool. A client connects like the operator, with the declared host key pinned. The client enters the passphrase at the prompt. The server then boots and rolls its root back. The first boot has no pool yet, so the test also shows that the system reports a failed rollback. The test also fails in two other cases: the unlock key runs a command of its own, or the initrd accepts a classical key exchange. Two things differ from Apollo. The host key is a public test key from the Nix store. The test network’s interface has the address.

## Sandboxing services

- If a comparable nixpkgs module has a sandbox, start from that sandbox. Test the result in a VM test or on Apollo before you deploy.
- NixOS joins the list values of a unit setting and rejects two different single values. To replace an upstream value, such as the value of `ProtectSystem`, use `lib.mkForce`.
- `SystemCallFilter = [ "@system-service" "~@privileged" ]` also removes `@chown` and `@setuid`. A service that changes the owner of a socket, such as Gunicorn in Authentik, needs `@chown` in the filter again. A blocked call kills the process with `SIGSYS`. A parent process may then log only the wait status `159` of the child.
- `MemoryDenyWriteExecute` breaks JIT compilers. The Erlang VM has a JIT compiler, and PHP has one unless `pcre.jit` is off.
- PHP-FPM’s master process runs as root. It keeps the capabilities needed to start its workers.
- `IPAddressAllow` on a unit overrides an `IPAddressDeny` of its slice. systemd combines the lists of the unit and all its slices, and an allow entry wins over a deny entry. A change to `system.slice` needs `overrideStrategy = "asDropin"`, because NixOS doesn’t ship that unit itself. The test driver’s commands also run in `system.slice`.
- `PrivateNetwork` works for services that only listen on Unix sockets.
- A service that opens a TCP connection on loopback needs a rule in the chain `clients` of the [loopback table](../modules/system/loopback.nix). The service’s module adds the rule, with the uid of the service’s user and the port. Nginx’s rule comes from the `proxyPass` addresses. Without a rule, the client gets a refused connection. The kernel log then names the uid and the port in a line that starts with `loopback:`. On Apollo, `loopback-check.service` sends a mail about that line within five minutes. The whole-system test only sees connections during boot and during its own requests. Test the unit of a timer in a separate test.

## Pitfalls

- A switch inside `nixos-upgrade.service` reloads that unit, so its pre-start and post-start steps can come from different generations.
- A Git command that runs as root in `/etc/nixos` leaves root-owned files. The next automatic update fails if `deploy` can’t write these files.
- In an Authentik blueprint, a policy binding that targets a flow stage binding needs `!KeyOf`, not `!Find`. A blueprint must be a real file inside the blueprint directory. Authentik rejects symlinks into other store paths. A notification rule without `destination_group` notifies nobody. `!Find` returns nothing for a group that doesn’t exist yet. If a policy of a notification rule raises an exception, the rule skips the event, and no rule reports the exception.
- `ak shell` output passes through a terminal and can carry invisible prefixes. Extract values with `grep -o`.
- `pleroma_ctl` exits successfully when a database query fails. Check its output for `QUERY ERROR`.
- Pleroma counts posts per instance with a trigger on `activities`. A transaction that deletes or inserts a `Create` activity locks the instance’s row in `counter_cache` until the transaction ends. A long transaction therefore blocks incoming posts.
- Pleroma’s search can only use the index `objects_fts` while the connection’s `default_text_search_config` equals the index’s configuration. Pleroma builds the index with the setting of its own connection. The search returns the posts found within 10 seconds. A search without the index may therefore return only a part of the matching posts.
- If a Pleroma update breaks `prune-in-batches.patch`, the build fails. Apply the same change to the new `lib/mix/tasks/pleroma/database.ex` and create the patch again with `diff -u`.
- `migrate-tokens-on-new-database.patch` changes a migration that only a new database runs, such as the database of a test VM. If a Pleroma release has the change, the build fails. Remove the patch then.
- An Elixir release reads `RELEASE_COOKIE` as the cookie itself, not as the path of a file.
- Every file in the Nix store has a date from 1970. nixpkgs’ Nginx sends no `Last-Modified` for store files, unless `etag` is off. Other servers, such as Authentik’s server, send the header, and browsers then keep the files for a week or for years. Authentik’s server builds its ETag from the date and the length, so the ETag only changes with the length. A hidden date is therefore not enough: serve such files from Nginx. Sites served from the store use the `revalidate` snippet of [lib/nginx-headers.nix](../lib/nginx-headers.nix).

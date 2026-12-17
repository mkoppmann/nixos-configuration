{ pkgs, inputs }:
let
  instance = "curl -fs --unix-socket /run/pleroma/http.sock http://localhost/api/v1/instance";
  # Runs a command as pleroma with the node’s cookie, like the units do.
  withCookie = "runuser -u pleroma -- sh -c 'export RELEASE_COOKIE=$(cat ~/.cookie); exec \\\"$@\\\"' sh";

  # Two remote activities whose object doesn’t exist, and a local one. The prune
  # deletes only the remote activities.
  orphans = pkgs.writeText "orphans.sql" ''
    insert into activities (id, data, local, actor, recipients, inserted_at, updated_at) values
      (gen_random_uuid(), '{"id": "https://remote.example/activities/1", "type": "Create", "actor": "https://remote.example/users/a", "to": ["https://www.w3.org/ns/activitystreams#Public"], "object": "https://remote.example/notes/1"}', false, 'https://remote.example/users/a', '{https://www.w3.org/ns/activitystreams#Public}', now(), now()),
      (gen_random_uuid(), '{"id": "https://remote.example/activities/2", "type": "Like", "actor": "https://remote.example/users/a", "object": "https://remote.example/notes/2"}', false, 'https://remote.example/users/a', '{}', now(), now()),
      (gen_random_uuid(), '{"id": "https://local.example/activities/1", "type": "Like", "actor": "https://local.example/users/b", "object": "https://remote.example/notes/3"}', true, 'https://local.example/users/b', '{}', now(), now());
  '';
  psql = "runuser -u postgres -- psql pleroma -v ON_ERROR_STOP=1";

  api = "curl -fsS --unix-socket /run/pleroma/http.sock";
  password = "uploader-password";
  # A JPEG with a position and a camera model.
  photo = pkgs.runCommand "photo.jpg" { nativeBuildInputs = [ pkgs.exiftool ]; } ''
    { printf 'P6\n8 8\n255\n'; head -c 192 /dev/zero; } \
      | ${pkgs.lib.getBin pkgs.libjpeg}/bin/cjpeg > photo.jpg
    exiftool -q -overwrite_original -Model=test \
      -GPSLatitude=10 -GPSLatitudeRef=N -GPSLongitude=20 -GPSLongitudeRef=E photo.jpg
    mv photo.jpg $out
  '';
  tags = "${pkgs.exiftool}/bin/exiftool -n -s3 -GPSLatitude -Model";
  count = where: "${psql} -Atc 'select count(*) from activities where ${where}'";
in
# Apollo’s Pleroma module with its sandbox, on Apollo’s PostgreSQL.
pkgs.testers.runNixOSTest {
  name = "pleroma";

  nodes.machine =
    { lib, ... }:
    {
      imports = [
        (import ./sops.nix {
          inherit pkgs inputs;
          secrets = {
            pleroma_secret_key_base = lib.concatStrings (lib.replicate 8 "test-key"); # gitleaks:allow
            pleroma_vapid_private_key = "unused";
          };
        })
        inputs.impermanence.nixosModules.impermanence
        ../modules/services/pleroma
        ../modules/services/postgresql.nix
        ../modules/system/loopback.nix
      ];

      networking.nftables.enable = true;
      environment.systemPackages = [ pkgs.conntrack-tools ];

      environment.persistence = lib.mkForce { };
      virtualisation.memorySize = 3072;
      # The VM has far less memory than Apollo.
      services.postgresql.settings.shared_buffers = lib.mkForce "128MB";

      # The prune unit pauses the upgrade timer.
      systemd.services.nixos-upgrade.script = "true";
      systemd.timers.nixos-upgrade = {
        wantedBy = [ "timers.target" ];
        timerConfig.OnCalendar = "yearly";
      };
    };

  testScript = ''
    import json

    machine.wait_for_unit("pleroma.service")
    machine.wait_until_succeeds("${instance} | grep -q cypherpunk")

    with subtest("The unit runs sandboxed"):
        machine.succeed("systemctl show -P ProtectSystem pleroma.service | grep -Fx strict")

    with subtest("pleroma_ctl reaches the node with the cookie file’s content"):
        pid = machine.succeed("${withCookie} pleroma pid").strip()
        assert pid.isdigit(), pid
        machine.fail("runuser -u pleroma -- env RELEASE_COOKIE=/var/lib/pleroma/.cookie pleroma pid")
        machine.succeed("stat -c '%U %a' /var/lib/pleroma/.cookie | grep -Fx 'pleroma 600'")

    with subtest("Only Pleroma’s group opens its socket"):
        machine.succeed("stat -c '%U %G %a' /run/pleroma/http.sock | grep -Fx 'pleroma pleroma 660'")
        machine.succeed("stat -c '%U %G %a' /run/pleroma | grep -Fx 'pleroma pleroma 750'")
        machine.fail("runuser -u nobody -- ${instance}")

    with subtest("Erlang listens on loopback only, and not for HTTP"):
        listeners = machine.succeed("ss -Htlnp | grep -E 'beam|epmd'").splitlines()
        assert listeners, "no listeners found"
        for listener in listeners:
            assert " 127.0.0.1:" in listener or " [::1]:" in listener, listener
            assert ":4000 " not in listener, listener

    with subtest("The monthly prune deletes orphaned activities and resumes the upgrade timer"):
        machine.succeed("${psql} -f ${orphans}")
        machine.succeed("systemctl start pleroma-prune.service")
        machine.succeed("systemctl is-active nixos-upgrade.timer")
        machine.succeed("${count "not local"} | grep -Fx 0")
        machine.succeed("${count "local"} | grep -Fx 1")

    with subtest("Pleroma removes the GPS tags from an upload and keeps the other tags"):
        assert machine.succeed("${tags} ${photo}").splitlines() == ["10", "test"]
        machine.succeed(
            "${withCookie} pleroma_ctl user new uploader uploader@example.test"
            " --password ${password} -y"
        )
        app = json.loads(machine.succeed(
            "${api} http://localhost/api/v1/apps -d client_name=test"
            " -d redirect_uris=urn:ietf:wg:oauth:2.0:oob -d scopes=write"
        ))
        token = json.loads(machine.succeed(
            "${api} http://localhost/oauth/token -d grant_type=password"
            " -d username=uploader -d password=${password} -d scope=write"
            f" -d client_id={app['client_id']} -d client_secret={app['client_secret']}"
        ))["access_token"]
        machine.succeed(
            f"${api} -H 'Authorization: Bearer {token}' http://localhost/api/v1/media"
            " -F 'file=@${photo};type=image/jpeg;filename=photo.jpg'"
        )
        stored = machine.succeed("find /var/lib/pleroma/uploads -type f").splitlines()
        assert len(stored) == 1, stored
        assert machine.succeed(f"${tags} {stored[0]}").splitlines() == ["test"]

    with subtest("Pleroma stops and starts"):
        # Without its conntrack entry, the node’s connection to the port mapper
        # closes with packets that the firewall must not take for a new
        # connection. The last subtest finds a rejected one in the kernel log.
        machine.succeed("conntrack -D -p tcp --dport 4369 --state ESTABLISHED 2>&1 | grep -E '[1-9][0-9]* flow entries'")
        machine.succeed("systemctl restart pleroma.service")
        machine.wait_until_succeeds("${instance} | grep -q cypherpunk")
        machine.wait_until_succeeds("${withCookie} pleroma pid")

    with subtest("Nothing ran into the sandbox"):
        machine.fail(
            "journalctl -u pleroma -u pleroma-prune"
            " | grep -i -E 'operation not permitted|read-only file system|status=31/SYS'"
        )

    with subtest("Only Pleroma reaches Erlang’s ports"):
        # The test starts the check itself.
        machine.succeed("systemctl stop loopback-check.timer")
        machine.fail("journalctl -k | grep 'kernel: loopback: '")
        for listener in machine.succeed("ss -Htlnp | grep -E 'beam|epmd'").splitlines():
            port = int(listener.split()[3].rsplit(":", 1)[1])
            assert 4369 <= port <= 4379, listener
            connect = f"timeout 5 bash -c '</dev/tcp/127.0.0.1/{port}'"
            if " 127.0.0.1:" in listener:
                machine.succeed(connect)
                machine.fail(f"runuser -u nobody -- {connect}")
        machine.wait_until_succeeds("journalctl -k | grep -q 'kernel: loopback: .* DPT=4369 '")

    with subtest("A rejected connection on loopback fails the check once"):
        machine.fail("systemctl start loopback-check.service")
        machine.succeed("systemctl start loopback-check.service")
  '';
}

{ pkgs, inputs }:
let
  password = "test-password";
  token = "test-token";
  api = "http://localhost:9000/api/v3";
in
# Apollo’s Authentik sandbox and alerts around a minimal Authentik.
pkgs.testers.runNixOSTest {
  name = "authentik";

  nodes.machine =
    { config, ... }:
    {
      imports = [
        inputs.authentik-nix.nixosModules.default
        ../modules/services/authentik/sandbox.nix
      ];

      virtualisation = {
        cores = 3;
        memorySize = 3072;
      };

      environment.systemPackages = [ pkgs.jq ];

      # The bootstrap blueprint creates akadmin with this password and API
      # token.
      environment.etc."authentik.env".text = ''
        AUTHENTIK_SECRET_KEY=test-secret-key
        AUTHENTIK_BOOTSTRAP_PASSWORD=${password}
        AUTHENTIK_BOOTSTRAP_TOKEN=${token}
      '';

      services.authentik = {
        enable = true;
        environmentFile = "/etc/authentik.env";
        settings = {
          disable_update_check = true;
          # No mail server answers here, so only the notifications in the
          # interface arrive.
          blueprints_dir = import ../lib/authentik-blueprints.nix {
            inherit pkgs;
            components = config.services.authentik.authentikComponents;
            files."alerts.yaml" = ../modules/services/authentik/alerts.yaml;
          };
        };
      };
    };

  testScript = ''
    import json

    curl = "curl -fsS -H 'Authorization: Bearer ${token}' -H 'Content-Type: application/json'"

    def call(path, payload=None):
        """Calls the API as akadmin."""
        command = f"{curl} '${api}/{path}'"
        if payload is not None:
            command += f" -d '{json.dumps(payload)}'"
        output = machine.succeed(command)
        return json.loads(output) if output else None

    def notified(event):
        """A command that succeeds once the event of a notification matches this jq filter."""
        return f"{curl} '${api}/events/notifications/?page_size=100' | jq -e '.results | any(.event | {event})'"

    def flow(jar, payload=None):
        command = (
            f"curl -fsSL -b {jar} -c {jar} -H 'Content-Type: application/json' "
            "'${api}/flows/executor/default-authentication-flow/?query='"
        )
        if payload is not None:
            command += f" -d '{json.dumps(payload)}'"
        return json.loads(machine.succeed(command))["component"]

    def login(jar, username):
        assert flow(jar) == "ak-stage-identification"
        assert flow(jar, {"component": "ak-stage-identification", "uid_field": username}) == "ak-stage-password"
        assert flow(jar, {"component": "ak-stage-password", "password": "${password}"}) == "xak-flow-redirect"
        me = json.loads(machine.succeed(f"curl -fs -b {jar} ${api}/core/users/me/"))
        assert me["user"]["username"] == username, me

    machine.wait_for_unit("authentik.service")
    machine.wait_for_open_port(9000)
    machine.wait_until_succeeds("curl -fs http://localhost:9000/-/health/ready/")

    with subtest("The units run sandboxed"):
        for unit in ("authentik", "authentik-migrate", "authentik-worker"):
            machine.succeed(f"systemctl show -P ProtectKernelTunables {unit}.service | grep -Fx yes")

    with subtest("The worker applies blueprints"):
        machine.wait_until_succeeds(
            "curl -fs -H 'Authorization: Bearer ${token}' ${api}/core/users/me/ | grep -q akadmin"
        )
        # The alerts must exist before the events that they report.
        machine.wait_until_succeeds(
            f"{curl} '${api}/managed/blueprints/?path=apollo/alerts.yaml'"
            " | jq -e '.results[0].status == \"successful\"'"
        )

    with subtest("Password login works"):
        machine.wait_until_succeeds(
            "curl -fs '${api}/flows/executor/default-authentication-flow/?query=' | grep -q ak-stage-identification"
        )
        login("/tmp/akadmin", "akadmin")

    with subtest("Administrators learn of a superuser’s login and of changes"):
        machine.wait_until_succeeds(notified('.action == "login" and .user.username == "akadmin"'))
        alice = call("core/users/", {"username": "alice", "name": "Alice"})
        machine.wait_until_succeeds(notified('.action == "model_created" and .context.model.name == "Alice"'))

    with subtest("Another user’s login notifies nobody"):
        call(f"core/users/{alice['pk']}/set_password/", {"password": "${password}"})
        login("/tmp/alice", "alice")
        # The worker handles events in the background. The notification about
        # this later change shows that it handled the login.
        call("core/users/", {"username": "bob", "name": "Bob"})
        machine.wait_until_succeeds(notified('.action == "model_created" and .context.model.name == "Bob"'))
        # Every login and change so far is akadmin’s. A flow’s events belong
        # to its user or to the anonymous user.
        events = [n["event"] or {} for n in call("events/notifications/?page_size=100")["results"]]
        others = [
            event
            for event in events
            if event.get("action") in ("login", "model_created", "model_updated", "model_deleted")
            and event.get("user", {}).get("username") != "akadmin"
        ]
        assert not others, others

    with subtest("ak runs with the server’s sandbox"):
        output = machine.succeed("script -qec \"ak shell -c 'print(6 * 7)'\" /dev/null")
        assert "42" in output, output

    with subtest("Nothing ran into the sandbox"):
        machine.fail(
            "journalctl -u authentik -u authentik-migrate -u authentik-worker"
            " | grep -i -E 'operation not permitted|read-only file system|status=31/SYS'"
        )
  '';
}

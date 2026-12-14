{ pkgs, inputs }:
let
  host = import ../host.nix;
  inherit (host) wireguard;
  clientAddress = wireguard.peer 2;
  keys = import (pkgs.path + "/nixos/tests/ssh-keys.nix") pkgs;
  homeAuthorizedKeys = pkgs.writeText "authorized_keys" keys.snakeOilPublicKey;
  wgKeys = import (pkgs.path + "/nixos/tests/wireguard/snakeoil-keys.nix");
  wgPrivateKey = peer: toString (pkgs.writeText "wg-private" wgKeys.${peer}.privateKey);
  wgPublicKey = peer: pkgs.lib.trim wgKeys.${peer}.publicKey;
  # Stands for msmtp and keeps every mail. NixOS wraps only compiled programs.
  sendmail = pkgs.writeCBin "sendmail" ''
    #include <stdio.h>

    int main(void) {
      FILE *mails = fopen("/run/mails", "a");
      int character;
      if (!mails) return 1;
      while ((character = getchar()) != EOF) fputc(character, mails);
      return fclose(mails) != 0;
    }
  '';
  # Without -n, ssh reads the test driver’s console and can take the driver’s
  # next command.
  ssh = "ssh -n -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o IdentitiesOnly=yes -o ConnectTimeout=5";
in
pkgs.testers.runNixOSTest {
  name = "hardening";

  nodes.server =
    { config, lib, ... }:
    let
      # The order unit binds this directory to accounts/.
      accountDir = lib.head (
        lib.splitString ":" (
          lib.head config.systemd.services."acme-order-renew-order.test".serviceConfig.BindPaths
        )
      );
    in
    {
      imports = [
        inputs.impermanence.nixosModules.impermanence
        ../modules/system/dns.nix
        ../modules/system/kernel.nix
        ../modules/system/loopback.nix
        ../modules/services/nginx.nix
        ../modules/system/ssh.nix
        ../modules/system/wireguard.nix
        (import ./sops.nix {
          inherit pkgs inputs;
          secrets = {
            # nixpkgs’ public test key.
            wireguard_private_key = wgKeys.peer0.privateKey; # gitleaks:allow
          }
          // lib.genAttrs (map (n: "wireguard_psk_peer${toString n}") (lib.range 2 6)) (
            _: wgKeys.presharedKey
          );
        })
      ];

      environment.persistence = lib.mkForce { };
      environment.systemPackages = [ pkgs.dig ];
      security.wrappers.sendmail = {
        source = "${sendmail}/bin/sendmail";
        owner = "root";
        group = "root";
      };
      # A name that only this resolver knows.
      services.unbound.settings.server = {
        local-zone = [ ''"probe.test." static'' ];
        local-data = [ ''"probe.test. A 192.0.2.1"'' ];
      };
      networking.nftables.enable = true;
      networking.firewall = {
        allowedTCPPorts = [
          80
          443
        ];
        allowedUDPPorts = [ 51820 ];
      };
      # Apollo’s WireGuard module with the test client as its only peer.
      networking.wireguard.interfaces.wg0.peers = lib.mkForce [
        {
          publicKey = wgPublicKey "peer1";
          allowedIPs = [ "${clientAddress}/32" ];
        }
      ];

      users.users = {
        mcp = {
          isNormalUser = true;
          openssh.authorizedKeys.keys = [ keys.snakeOilEd25519PublicKey ];
        };
        root.openssh.authorizedKeys.keys = [ keys.snakeOilEd25519PublicKey ];
      };

      # No certificate authority answers, so the order fails. Like on Apollo,
      # the account exists, so the account unit succeeds and the order runs.
      services.nginx.virtualHosts."order.test".enableACME = true;
      system.activationScripts.acmeAccount = {
        deps = [
          "users"
          "groups"
        ];
        text = ''
          mkdir -p ${accountDir}
          ${pkgs.openssl}/bin/openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 \
            -out ${accountDir}/${config.security.acme.defaults.email}.key
          echo '{}' > ${accountDir}/account.json
          chown -R acme:acme /var/lib/acme
        '';
      };

      services.nginx.virtualHosts."known.test".locations = {
        "/".return = "200 known";
        "/form" = {
          root = pkgs.writeTextDir "form" "form";
          extraConfig = "limit_req zone=login burst=20 nodelay;";
        };
      };
    };

  nodes.client =
    { pkgs, ... }:
    {
      environment.systemPackages = [
        pkgs.curl
        pkgs.dig
      ];
      # Stands for a server on the internet.
      services.nginx = {
        enable = true;
        virtualHosts.internet.locations."/".return = "200 internet";
      };
      networking.firewall.allowedTCPPorts = [ 80 ];
      networking.wireguard.interfaces.wg0 = {
        ips = [ "${clientAddress}/${toString wireguard.prefixLength}" ];
        privateKeyFile = wgPrivateKey "peer1";
        peers = [
          {
            publicKey = wgPublicKey "peer0";
            allowedIPs = [ wireguard.network ];
            endpoint = "server:51820";
          }
        ];
      };
    };

  testScript = ''
    import datetime

    start_all()
    server.wait_for_unit("sshd.service")
    server.wait_for_unit("nginx.service")
    for port in (22, 80, 443):
        server.wait_for_open_port(port)

    with subtest("Nginx gets no memory that is writable and executable"):
        server.succeed("systemctl show -P MemoryDenyWriteExecute nginx.service | grep -Fx yes")

    with subtest("A failed certificate order fails its unit"):
        server.wait_until_succeeds("systemctl is-failed acme-order-renew-order.test.service")
        # 10 is the order script’s status for a failed `lego run`.
        status = server.succeed("systemctl show -P ExecMainStatus acme-order-renew-order.test.service")
        assert status.strip() == "10", status

    with subtest("Effective sshd configuration"):
        effective: dict[str, list[str]] = {}
        for line in server.succeed("sshd -T").splitlines():
            key, _, value = line.partition(" ")
            effective.setdefault(key.lower(), []).append(value)
        expected = {
            "allowusers": "mcp@${wireguard.network}",
            "permitrootlogin": "no",
            "authenticationmethods": "publickey",
            "passwordauthentication": "no",
            "kbdinteractiveauthentication": "no",
            "authorizedkeysfile": "/etc/ssh/authorized_keys.d/%u",
            "hostkey": "/persist/etc/ssh/ssh_host_ed25519_key",
            "kexalgorithms": "mlkem768x25519-sha256,sntrup761x25519-sha512,sntrup761x25519-sha512@openssh.com",
            "allowtcpforwarding": "no",
            "allowagentforwarding": "no",
            "allowstreamlocalforwarding": "no",
            "x11forwarding": "no",
            "loglevel": "VERBOSE",
        }
        wrong = {k: effective.get(k) for k, v in expected.items() if effective.get(k) != [v]}
        assert not wrong, wrong

    client.succeed("install -m 600 ${keys.snakeOilEd25519PrivateKey} /root/declared")
    client.succeed("install -m 600 ${keys.snakeOilPrivateKey} /root/homedir")

    client.wait_for_unit("wireguard-wg0.service")
    client.wait_until_succeeds("ping -c 1 -W 1 ${wireguard.address}")

    with subtest("Only WireGuard peers are forwarded, and only to the internet"):
        assert "policy drop" in server.succeed("nft list chain inet nixos-fw forward")
        allowed = [
            line.strip()
            for line in server.succeed("nft list chain inet nixos-fw forward-allow").splitlines()
            if "wg0" in line
        ]
        assert len(allowed) == 1 and "${host.interface}" in allowed[0], allowed

    with subtest("The resolver answers WireGuard clients with the tunnel address"):
        server.wait_for_unit("unbound.service")
        dig = "dig +short +time=2 +tries=1"
        assert client.succeed(f"{dig} @${wireguard.address} idp.ncrypt.at A").strip() == "${wireguard.address}"
        assert client.succeed(f"{dig} @${wireguard.address} idp.ncrypt.at AAAA").strip() == ""
        client.fail(f"{dig} @server idp.ncrypt.at A")

    with subtest("Only services that allow it reach the tunnel"):
        client.succeed("curl -sf -H 'Host: known.test' http://${wireguard.address}/ | grep -q known")
        # The test driver’s commands run as a system service too.
        server.fail("ping -c 1 -W 2 ${clientAddress}")
        server.succeed(
            "systemd-run --wait --pipe -p IPAddressAllow=${wireguard.network} $(command -v ping) -c 1 -W 2 ${clientAddress}"
        )

    with subtest("Nginx’s user opens no connections of its own"):
        client.wait_for_unit("nginx.service")
        # The test starts the check itself.
        server.succeed("systemctl stop nginx-egress-check.timer")
        fetch = "curl -sf -m 5 http://client/"
        # Unbound answers this name by itself.
        resolve = "dig +short +time=2 +tries=1 @127.0.0.1 localhost A"
        # Another user shows that the server and the resolver answer.
        server.succeed(f"runuser -u nobody -- {fetch} | grep -q internet")
        server.fail(f"runuser -u nginx -- {fetch}")
        for transport in ("+notcp", "+tcp"):
            assert server.succeed(f"runuser -u nobody -- {resolve} {transport}").strip() == "127.0.0.1"
            server.fail(f"runuser -u nginx -- {resolve} {transport}")
        for port in (80, 53):
            server.wait_until_succeeds(f"journalctl -k | grep -q 'kernel: nginx-egress: .* DPT={port} '")

    with subtest("A rejected connection of Nginx’s user fails the check once"):
        server.fail("systemctl start nginx-egress-check.service")
        server.succeed("journalctl -u nginx-egress-check.service | grep -q 'kernel: nginx-egress: .* DPT=53 '")
        server.succeed("systemctl start nginx-egress-check.service")

    with subtest("Each process resolves host names itself"):
        lookup = "getent hosts probe.test"
        server.succeed(f"runuser -u nobody -- {lookup}")
        # The firewall refuses the resolver to Nginx’s user.
        server.fail(f"runuser -u nginx -- {lookup}")
        # Without a network, only the hosts file answers.
        server.fail(f"unshare --net {lookup}")
        server.succeed("unshare --net getent hosts localhost")

    with subtest("SSH answers only through WireGuard"):
        client.succeed("${ssh} -i /root/declared mcp@${wireguard.address} true")
        client.fail("${ssh} -i /root/declared mcp@server true")
        # AllowUsers also refuses addresses outside WireGuard, firewall aside.
        server.succeed("install -m 600 ${keys.snakeOilEd25519PrivateKey} /root/declared")
        server.fail("${ssh} -i /root/declared mcp@127.0.0.1 true")
        server.wait_until_succeeds("journalctl -u sshd.service | grep -q 'mcp from 127.0.0.1 not allowed'")

    with subtest("Only mcp logs in, only with keys declared in Nix"):
        client.fail("${ssh} -i /root/declared root@${wireguard.address} true")
        server.succeed("install -d -m 700 -o mcp -g users /home/mcp/.ssh")
        server.succeed("install -m 600 -o mcp -g users ${homeAuthorizedKeys} /home/mcp/.ssh/authorized_keys")
        client.fail("${ssh} -i /root/homedir mcp@${wireguard.address} true")

    with subtest("Classical key exchange is refused"):
        client.fail("${ssh} -i /root/declared -o KexAlgorithms=curve25519-sha256 mcp@${wireguard.address} true")

    with subtest("Only a login sends a mail, before the session starts"):
        subject = "Subject: [server] SSH login of mcp from ${clientAddress}"
        # The one login above. The refused ones sent nothing.
        assert server.succeed("grep -c ^Subject: /run/mails").strip() == "1"
        server.succeed(f"grep -Fx '{subject}' /run/mails")
        # The session’s own command already finds the mail about this session.
        mails = client.succeed("${ssh} -i /root/declared mcp@${wireguard.address} grep -c ^Subject: /run/mails")
        assert mails.strip() == "2", mails

    with subtest("Unknown host names get no response"):
        client.succeed("curl -sf -H 'Host: known.test' http://server/ | grep -q known")
        rc, _ = client.execute("curl -s -H 'Host: unknown.test' http://server/")
        assert rc == 52, f"plain HTTP: curl exit {rc}"
        rc, _ = client.execute("curl -sk https://server/")
        assert rc in (35, 56), f"TLS: curl exit {rc}"

    with subtest("Only login POSTs are rate-limited"):
        status = "curl -s -o /dev/null -w '%{http_code}\\n' -H 'Host: known.test'"
        reads = client.succeed(f"for i in $(seq 30); do {status} http://server/form; done").split()
        assert set(reads) == {"200"}, reads
        posts = client.succeed(f"for i in $(seq 30); do {status} -X POST http://server/form; done").split()
        assert posts[0] == "405" and "429" in posts, posts

    with subtest("IPv6 clients share the limit of their /64"):
        # A network of its own: the requests above already used up the limit
        # of the nodes’ addresses.
        server.succeed("ip -6 addr add 2001:db8:aa::1/64 dev eth1 nodad")
        for address in ("2001:db8:aa::2", "2001:db8:aa::3"):
            client.succeed(f"ip -6 addr add {address}/64 dev eth1 nodad")
        post = (
            "curl -g -s -o /dev/null -w '%{http_code}\\n' -H 'Host: known.test' -X POST"
            " http://[2001:db8:aa::1]/form --interface"
        )
        first = client.succeed(f"for i in $(seq 15); do {post} 2001:db8:aa::2; done").split()
        second = client.succeed(f"for i in $(seq 15); do {post} 2001:db8:aa::3; done").split()
        assert "429" not in first and "429" in second, (first, second)

    with subtest("Kernel settings"):
        for key, value in {
            "kernel.kptr_restrict": "2",
            "kernel.dmesg_restrict": "1",
            "kernel.unprivileged_bpf_disabled": "1",
            "net.core.bpf_jit_harden": "2",
            "kernel.yama.ptrace_scope": "1",
            "net.ipv4.conf.all.accept_redirects": "0",
            "net.ipv4.conf.all.send_redirects": "0",
            "net.ipv6.conf.all.accept_redirects": "0",
            "net.ipv4.conf.all.accept_source_route": "0",
            "net.ipv6.conf.all.accept_source_route": "0",
            "kernel.kexec_load_disabled": "1",
            "kernel.io_uring_disabled": "2",
            "dev.tty.ldisc_autoload": "0",
        }.items():
            actual = server.succeed(f"sysctl -n {key}").strip()
            assert actual == value, f"{key}: {actual}"

    with subtest("Crashes leave no memory dump"):
      server.succeed("systemd-run --unit=crash --wait sh -c 'sleep 60 & kill -SEGV $!; wait' || true")
      server.wait_until_succeeds("journalctl -t systemd-coredump | grep -q 'dumped core'", timeout=datetime.timedelta(minutes=1))
      server.fail("ls /var/lib/systemd/coredump | grep .")

      with subtest("Unused socket families stay unloaded"):
            sctp = "import socket; socket.socket(socket.AF_INET, socket.SOCK_STREAM, socket.IPPROTO_SCTP)"
            error = server.fail(f"${pkgs.python3.interpreter} -c '{sctp}' 2>&1")
            assert "Protocol not supported" in error, error
            alg = "import socket; socket.socket(socket.AF_ALG, socket.SOCK_SEQPACKET, 0)"
            error = server.fail(f"${pkgs.python3.interpreter} -c '{alg}' 2>&1")
            assert "Address family not supported" in error, error
            server.fail("lsmod | grep -qw -e sctp -e af_alg")
  '';
}

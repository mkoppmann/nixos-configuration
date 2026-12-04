{
  config,
  lib,
  pkgs,
  ...
}:
let
  host = import ../../host.nix;

  # RFC 9116 wants an expiry date within a year. It is a year after the date
  # of the nixpkgs revision, which is part of the system’s version, so every
  # automatic update moves it on.
  expires =
    let
      date = builtins.match ".*\\.([0-9]{4})([0-9]{2})([0-9]{2})\\..*" config.system.nixos.version;
      year = toString (lib.toInt (lib.head date) + 1);
      # A leap day has no counterpart in the next year.
      monthAndDay =
        if
          lib.tail date == [
            "02"
            "29"
          ]
        then
          "02-28"
        else
          lib.concatStringsSep "-" (lib.tail date);
    in
    # Builds without a dated version, such as the VM tests, get a fixed date.
    if date == null then "2000-01-01T00:00:00Z" else "${year}-${monthAndDay}T00:00:00Z";

  uid = toString config.users.users.${config.services.nginx.user}.uid;

  # The backends that a location names by address and port, as pairs. Unix
  # sockets and named upstreams don’t match.
  backends =
    let
      locations = lib.concatMap (virtualHost: lib.attrValues virtualHost.locations) (
        lib.attrValues config.services.nginx.virtualHosts
      );
      address =
        location:
        if location.proxyPass == null then
          null
        else
          builtins.match "https?://([^/:]+):([0-9]+).*" location.proxyPass;
    in
    lib.unique (lib.filter (backend: backend != null) (map address locations));
  onLoopback =
    backend:
    lib.elem (lib.head backend) [
      "127.0.0.1"
      "localhost"
    ];
  loopbackPorts = lib.concatMapStringsSep ", " lib.last (lib.filter onLoopback backends);
  loopbackBackends = rule: lib.optionalString (loopbackPorts != "") rule;
  otherBackends = lib.concatMapStringsSep "\n" (
    backend: "ip daddr ${lib.head backend} tcp dport ${lib.last backend} accept"
  ) (lib.filter (backend: !onLoopback backend) backends);

  securityTxt = pkgs.writeText "security.txt" ''
    Contact: mailto:security@ncrypt.at
    Expires: ${expires}
    Preferred-Languages: en, de
  '';
in
{
  # These settings apply to every virtual host, whichever module declares it.
  options.services.nginx.virtualHosts = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule (
        { name, ... }:
        {
          config = {
            # No service needs HTTP/2 or HTTP/3, so clients reach only the
            # HTTP/1.1 parser. Nginx serves HTTP/3 only on a QUIC listener.
            http2 = false;
            quic = false;

            locations."= /.well-known/security.txt" = lib.mkIf (name != "_") {
              alias = securityTxt;
              extraConfig = "charset utf-8;";
            };
          };
        }
      )
    );
  };

  config = {
    environment.persistence."/persist".directories = [
      "/var/lib/acme"
    ];

    security.acme = {
      acceptTerms = true;
      defaults.email = "acme@ncrypt.at";
    };

    # Nginx holds every TLS key and reads all traffic, and needs no connection
    # of its own except to its backends. Everything else that its user starts
    # is logged and rejected, on loopback too, where the resolver listens.
    # Packets of the connections that clients opened pass.
    networking.nftables.tables.nginx-egress = {
      family = "inet";
      content = ''
        chain output {
          type filter hook output priority filter; policy accept;
          meta skuid ${uid} ct state new jump nginx
        }

        chain nginx {
          ${loopbackBackends ''oifname "lo" tcp dport { ${loopbackPorts} } accept''}
          ${otherBackends}
          limit rate 10/minute log prefix "nginx-egress: "
          meta l4proto tcp reject with tcp reset
          reject
        }
      '';
    };

    systemd.services = {
      nginx.serviceConfig = {
        # WireGuard clients reach the websites through the tunnel, and
        # photos.nix proxies to the photo server in it.
        IPAddressAllow = host.wireguard.network;
        # Nginx needs no memory that is writable and executable at once: no
        # module needs it, and PCRE’s JIT is off unless `pcre_jit` is set.
        MemoryDenyWriteExecute = lib.mkForce true;
      };

      # A connection that Nginx’s user starts has almost no innocent cause.
      nginx-egress-check = import ../../lib/rejected-connections.nix {
        prefix = "nginx-egress: ";
        description = "Fail when the firewall rejected a connection that Nginx started";
      };
    }
    # A failed order fails its unit, and the failure sends a mail. The daily
    # timer starts the next order. With a restart, the unit would never fail.
    // lib.mapAttrs' (
      cert: _:
      lib.nameValuePair "acme-order-renew-${cert}" {
        serviceConfig.Restart = lib.mkForce "no";
      }
    ) config.security.acme.certs;

    # Services call each other by their public names, which route over
    # loopback.
    networking.nftables.tables.loopback.content = ''
      chain clients {
        tcp dport { 80, 443 } accept
        ${loopbackBackends "meta skuid ${uid} tcp dport { ${loopbackPorts} } accept"}
      }
    '';

    services.nginx = {
      enable = true;

      recommendedGzipSettings = true;
      recommendedOptimisation = true;
      recommendedProxySettings = true;
      recommendedTlsSettings = true;
      # Only TLS 1.3 has the hybrid key exchange.
      sslProtocols = "TLSv1.3";

      # Service modules apply `limit_req zone=login` to their login endpoints.
      # Only POST requests count, so page loads and reads stay unlimited.
      appendHttpConfig = ''
        # Requests are not logged. A host that wants a log declares its own.
        access_log off;

        # A ticket holds the keys of a TLS 1.2 session, encrypted with a key
        # that Nginx keeps in memory. That one key would decrypt every
        # recorded session with a ticket. Clients resume sessions from
        # Nginx’s cache instead.
        ssl_session_tickets off;

        # IPv6 clients count by their /64: a client chooses its addresses
        # within that network freely.
        map $remote_addr $login_limit_client {
          default $binary_remote_addr;
          "~^(?<login_limit_network>([0-9a-f]*:){4})" $login_limit_network;
        }
        map $request_method $login_limit_key {
          POST $login_limit_client;
          default "";
        }
        limit_req_zone $login_limit_key zone=login:10m rate=10r/m;
        limit_req_status 429;
      '';

      # Requests for unknown host names get no response and no certificate.
      virtualHosts."_" = {
        default = true;
        rejectSSL = true;
        locations."/".return = "444";
      };
    };
  };
}

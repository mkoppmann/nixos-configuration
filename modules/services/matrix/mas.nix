{ lib, ... }:
let
  inherit (import ../../../lib/nginx-headers.nix) proxy-hsts x-content-type-options;
  secretsDir = "/var/lib/private/matrix-authentication-service";
in
{
  services.matrix-authentication-service = {
    enable = true;

    extraConfigFiles = [
      "${secretsDir}/secrets.yaml"
    ];

    settings = {
      http = {
        public_base = "https://auth.matrix.ncrypt.at/";
        # Only Nginx on this host may set forwarding headers. MAS’s own
        # default also believes every private network.
        trusted_proxies = [
          "127.0.0.1/8"
          "::1/128"
        ];
        listeners = [
          {
            name = "web";
            resources = [
              { name = "discovery"; }
              { name = "human"; }
              { name = "oauth"; }
              { name = "compat"; }
              { name = "graphql"; }
              { name = "assets"; }
            ];
            binds = [
              {
                host = "127.0.0.1";
                port = 8091;
              }
            ];
          }
        ];
      };

      matrix = {
        kind = "synapse";
        homeserver = "ncrypt.at";
        endpoint = "http://127.0.0.1:8008";
        secret_file = "${secretsDir}/homeserver_secret";
      };

      email = {
        from = "\"Matrix Authentication Service\" <mas@ncrypt.at>";
        reply_to = "\"Matrix Authentication Service\" <mas@ncrypt.at>";
        transport = "smtp";
        mode = "tls";
        hostname = "smtp.webspace.bz";
        port = 465;
        username = "mas@ncrypt.at";
      };

      passwords.enabled = false;

      account = {
        email_change_allowed = true;
        displayname_change_allowed = true;
        password_registration_enabled = false;
      };

      telemetry = {
        tracing.exporter = "none";
        metrics.exporter = "none";
      };
    };
  };

  systemd.services.matrix-authentication-service = {
    requires = [ "postgresql.target" ];
    after = [ "postgresql.target" ];
    serviceConfig = {
      # The module’s filter also allows the privileged system calls.
      SystemCallFilter = lib.mkForce [
        "@system-service"
        "~@privileged"
      ];
      # The module answers a call outside the filter with an error instead.
      SystemCallErrorNumber = lib.mkForce "kill";
    };
  };

  # MAS runs as a dynamic user, which has no fixed uid. The rule names
  # systemd’s whole range for dynamic users, so the other services with one
  # reach Synapse’s port too.
  networking.nftables.tables.loopback.content = ''
    chain clients {
      meta skuid 61184-65519 tcp dport 8008 accept
    }
  '';

  environment.persistence."/persist".directories = [
    "/var/lib/private/matrix-authentication-service"
  ];

  services.postgresql = {
    ensureDatabases = [ "matrix-authentication-service" ];
    ensureUsers = [
      {
        name = "matrix-authentication-service";
        ensureDBOwnership = true;
      }
    ];
  };

  services.nginx = {
    virtualHosts."auth.matrix.ncrypt.at" = {
      enableACME = true;
      forceSSL = true;
      extraConfig = proxy-hsts + x-content-type-options;

      locations."/" = {
        proxyPass = "http://127.0.0.1:8091";
      };
    };
  };
}

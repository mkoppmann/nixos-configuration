{ config, lib, ... }:
let
  inherit (import ../../../lib/nginx-headers.nix) proxy-hsts x-content-type-options;

  unit = "matrix-authentication-service.service";

  signingKeys = map (number: "mas_signing_key_${toString number}") (lib.range 1 4);

  # systemd passes these sops secrets to MAS as credentials of the same name.
  credentials = [
    "mas_encryption_key"
    "mas_smtp_password"
    "mas_homeserver_secret"
    "matrix_openid_client_secret"
  ]
  ++ signingKeys;

  # The module replaces the variable when MAS starts.
  credential = name: "\${CREDENTIALS_DIRECTORY}/${name}";
in
{
  sops.secrets =
    lib.genAttrs credentials (_: {
      restartUnits = [ unit ];
    })
    // {
      # Synapse reads the file itself. MAS gets a copy from systemd.
      mas_homeserver_secret = {
        owner = "matrix-synapse";
        restartUnits = [
          unit
          "matrix-synapse.service"
        ];
      };
    };

  services.matrix-authentication-service = {
    enable = true;

    credentials = lib.genAttrs credentials (name: config.sops.secrets.${name}.path);

    settings = {
      http = {
        public_base = "https://auth.matrix.ncrypt.at/";
        # Only Nginx on this host is allowed to set forwarding headers. MAS’s
        # own default also trusts every private network.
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
        secret_file = credential "mas_homeserver_secret";
      };

      secrets = {
        encryption_file = credential "mas_encryption_key";
        # Without a kid, MAS names each key by its thumbprint.
        keys = map (name: { key_file = credential name; }) signingKeys;
      };

      # Every login goes through Authentik. MAS finds its users’ links to
      # Authentik by this id.
      upstream_oauth2.providers = [
        {
          id = "01KHPE6SE3SVE65KJY6RHN4G7J";
          synapse_idp_id = "oidc-authentik";
          human_name = "Authentik";
          issuer = "https://idp.ncrypt.at/application/o/matrix/";
          client_id = "twPr3ojwR4YML11WSd5Ur5lV3H9SqiJXQLuUEXFQ";
          client_secret_file = credential "matrix_openid_client_secret";
          token_endpoint_auth_method = "client_secret_basic";
          scope = "openid profile email";
          claims_imports = {
            localpart = {
              action = "require";
              on_conflict = "set";
              template = "{{ user.preferred_username }}";
            };
            displayname = {
              action = "suggest";
              template = "{{ user.name }}";
            };
            email = {
              action = "suggest";
              template = "{{ user.email }}";
            };
          };
        }
      ];

      email = {
        from = "\"Matrix Authentication Service\" <mas@ncrypt.at>";
        reply_to = "\"Matrix Authentication Service\" <mas@ncrypt.at>";
        transport = "smtp";
        mode = "tls";
        hostname = "smtp.webspace.bz";
        port = 465;
        username = "mas@ncrypt.at";
        password_file = credential "mas_smtp_password";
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

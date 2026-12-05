{
  config,
  lib,
  pkgs,
  ...
}:
let
  host = import ../../../host.nix;
  inherit (import ../../../lib/nginx-headers.nix) proxy-hsts;

  # Erlang’s node-to-node protocol, which pleroma_ctl uses, would listen on
  # every interface and on a port that changes with every start. Pleroma’s
  # node is named pleroma@127.0.0.1. A range of ports, because pleroma_ctl
  # starts a node of its own beside Pleroma’s.
  distributionPorts = {
    first = 4370;
    last = 4379;
  };
  distribution = {
    ERL_EPMD_ADDRESS = "127.0.0.1";
    ERL_FLAGS = lib.concatStringsSep " " [
      "-kernel"
      "inet_dist_use_interface {127,0,0,1}"
      "inet_dist_listen_min ${toString distributionPorts.first}"
      "inet_dist_listen_max ${toString distributionPorts.last}"
    ];
  };
  # Erlang’s port mapper, which tells pleroma_ctl the node’s port.
  epmdPort = 4369;

  socket = "/run/pleroma/http.sock";

  # Pleroma 2.12.0 is a security release. This is the commit of nixpkgs’ pull
  # request 597885, which updates the package. Apollo’s nixpkgs still has the
  # version before it. When Apollo’s nixpkgs has 2.12.0 or newer, the
  # comparison below takes that package, and Nix no longer fetches the commit.
  nixpkgs-pleroma-2-12-0 = builtins.fetchTree {
    type = "github";
    owner = "NixOS";
    repo = "nixpkgs";
    rev = "dba66eb2313e894794964a3320be6d5d44d2d49f";
    narHash = "sha256-56fCBGJck8YooLAbx+HdewARdzYEHF2VZwNV2KlCQB4=";
  };
  pleroma =
    if lib.versionOlder pkgs.pleroma.version "2.12.0" then
      pkgs.callPackage "${nixpkgs-pleroma-2-12-0}/pkgs/by-name/pl/pleroma/package.nix" { }
    else
      pkgs.pleroma;

  # Elixir releases take RELEASE_COOKIE as the cookie itself, not as the path
  # of a file. The units pass the content of this file, which the migration
  # unit below fills.
  cookieFile = "/var/lib/pleroma/.cookie";
  withCookie =
    name: command:
    pkgs.writeShellScript name ''
      RELEASE_COOKIE=$(cat ${cookieFile})
      export RELEASE_COOKIE
      exec ${config.services.pleroma.package}/bin/${command}
    '';

  # A location with its own proxy_set_header does not inherit the parent’s, so
  # the media location repeats them.
  pleroma-proxy-headers = ''
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
  '';
in
{
  sops = {
    secrets.pleroma_secret_key_base = { };
    secrets.pleroma_vapid_private_key = { };
    templates."pleroma-secret.exs" = {
      owner = config.services.pleroma.user;
      content = ''
        import Config

        config :pleroma, Pleroma.Web.Endpoint,
          secret_key_base: "${config.sops.placeholder.pleroma_secret_key_base}"

        config :web_push_encryption, :vapid_details,
          private_key: "${config.sops.placeholder.pleroma_vapid_private_key}"
      '';
      restartUnits = [ "pleroma.service" ];
    };
  };

  services.pleroma = {
    enable = true;
    # Pleroma deletes the orphaned activities in one transaction. A deleted
    # post locks its instance’s counter until the transaction ends, and new
    # posts of that instance wait for the lock and are lost. The patch deletes
    # in batches.
    #
    # With clean_expired_tokens, a migration of 2020 reads the tokens through
    # today’s schema. The schema has a column that a later migration adds, so
    # the migration fails on a new database. The second patch reads only the
    # columns of 2020.
    package = pleroma.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [
        ./prune-in-batches.patch
        ./migrate-tokens-on-new-database.patch
      ];
    });
    secretConfigFile = config.sops.templates."pleroma-secret.exs".path;
    configs = [
      ''
        import Config

        config :pleroma, Pleroma.Web.Endpoint,
          url: [host: "communicating.cypherpunk.observer", scheme: "https", port: 443],
          http: [ip: {:local, "${socket}"}, port: 0]

        config :pleroma, :instance,
          name: "pleroma/cypherpunk.observer",
          email: "shibayashi@cypherpunk.observer",
          limit: 9001,
          registrations_open: false,
          cleanup_attachments: true,
          safe_dm_mentions: true,
          static_dir: "/var/lib/pleroma/static/",
          remote_post_retention_days: 365

        config :pleroma, :restrict_unauthenticated,
          timelines: %{local: :if_instance_is_private, federated: true}

        config :pleroma, :frontend_configurations,
          pleroma_fe: %{
            background: "https://communicating.cypherpunk.observer/media/98ac7550-ed5e-4da3-9fde-bb50cc52a226/background.gif",
            logo: "/static/logo.png",
            theme: "pleroma-dark",
            alwaysShowSubjectInput: true,
            collapseMessageWithSubject: false,
            disableChat: true,
            greentext: true,
            hidePostStats: false,
            hideSitename: false,
            hideUserStats: false,
            redirectRootLogin: "/main/friends",
            redirectRootNoLogin: "/main/all",
            scopeCopy: true,
            showFeaturesPanel: false,
            showInstanceSpecificPanel: false,
            subjectLineBehavior: "email",
            enableEmojiPicker: true,
            formattingOptionsEnabled: true,
            scopeOptionsEnabled: true,
            stickers: true
          },
          masto_fe: %{showInstanceSpecificPanel: false}

        config :pleroma, :static_fe, enabled: false

        config :pleroma, :shout, enabled: false

        # Nothing here collects the metrics, which have their own server.
        config :pleroma, Pleroma.PromEx, disabled: true

        config :pleroma, :markup,
          allow_headings: true,
          allow_tables: true,
          allow_fonts: true

        config :pleroma, :mrf,
          policies: [
            Pleroma.Web.ActivityPub.MRF.ObjectAgePolicy,
            Pleroma.Web.ActivityPub.MRF.StealEmojiPolicy
          ]

        config :pleroma, :media_proxy,
          enabled: true,
          base_url: "https://media.communicating.cypherpunk.observer",
          proxy_opts: [redirect_on_failure: true],
          invalidation: [enabled: true]

        # A preview needs image and video decoders for files from other
        # servers. Clients load the proxied original instead.
        config :pleroma, :media_preview_proxy, enabled: false

        config :pleroma, :instances_favicons, enabled: true

        config :pleroma, Pleroma.Upload,
          filters: [
            Pleroma.Upload.Filter.Dedupe,
            Pleroma.Upload.Filter.AnonymizeFilename,
            Pleroma.Upload.Filter.Exif.StripLocation
          ]

        config :pleroma, Pleroma.Captcha, enabled: false

        config :pleroma, :oauth2, clean_expired_tokens: true

        config :pleroma, :rate_limit,
          search: [{1000, 10}, {1000, 30}],
          timeline: {500, 3},
          app_account_creation: {1_800_000, 25},
          relations_actions: {10_000, 10},
          relation_id_action: {60_000, 2},
          statuses_actions: {10_000, 15},
          status_id_action: {60_000, 3},
          authentication: {60_000, 15}

        # Pleroma’s search index uses the text search configuration english,
        # and the search uses the connection’s default. If they differ,
        # PostgreSQL reads every post instead of the index. The database’s own
        # setting doesn’t survive every restore.
        config :pleroma, Pleroma.Repo,
          adapter: Ecto.Adapters.Postgres,
          database: "pleroma",
          socket_dir: "/var/run/postgresql",
          pool_size: 10,
          parameters: [default_text_search_config: "english"]

        config :pleroma, :http_security,
          sts: true,
          sts_max_age: 31_536_000,
          ct_max_age: 2_592_000,
          referrer_policy: "no-referrer"

        config :web_push_encryption, :vapid_details,
          subject: "mailto:shibayashi@cypherpunk.observer",
          public_key: "BAAFL_q8nM3gu75uK4VfcNQEmkn8wn3At_xl1gf3AN4ZqqrAHNleOYy78du2TdJyd7St6BDMc98ZZPaqGLRUHhg"

        # Settings changed in the admin interface would override this file.
        config :pleroma, configurable_from_database: false
      ''
    ];
  };

  # Pleroma keeps every remote post it ever received. This deletes remote
  # threads older than remote_post_retention_days, except threads with local
  # activity, bookmarked ones, and non-public ones, and then the activities left
  # without their post, in batches.
  systemd.services.pleroma-prune = {
    description = "Delete old remote Pleroma posts";
    startAt = "*-*-02 04:00:00 Europe/Vienna";
    environment = distribution;
    path = [
      pkgs.bash
      pkgs.gawk
    ];
    # pleroma_ctl exits successfully even when a query fails, which Ecto logs as
    # QUERY ERROR.
    script = ''
      set -o pipefail
      ${withCookie "pleroma-ctl" "pleroma_ctl \"$@\""} database prune_objects \
        --keep-threads --keep-non-public --prune-orphaned-activities 2>&1 \
        | awk '{ print; fflush() } /QUERY ERROR/ { failed = 1 } END { exit failed }'
    '';
    serviceConfig = {
      Type = "oneshot";
      User = config.services.pleroma.user;
      Group = config.services.pleroma.group;
      WorkingDirectory = "~";
      # An upgrade that restarts PostgreSQL would cancel the deletion.
      ExecStartPre = "+${config.systemd.package}/bin/systemctl stop nixos-upgrade.timer";
      ExecStopPost = "+${config.systemd.package}/bin/systemctl start nixos-upgrade.timer";
    };
  };

  systemd.services.pleroma-migrations = {
    environment = distribution;
    # The module’s own step leaves the file empty: it needs hexdump, which
    # isn’t on the unit’s path.
    preStart = ''
      if [ ! -s ${cookieFile} ]; then
        od -An -tx1 -N16 /dev/urandom | tr -d ' \n' > ${cookieFile}.new
        mv -f ${cookieFile}.new ${cookieFile}
      fi
    '';
    serviceConfig.UMask = "0077";
  };

  systemd.services.pleroma = {
    environment = distribution;
    # The sandbox of nixpkgs’ Akkoma module. Without MemoryDenyWriteExecute,
    # which the Erlang VM’s JIT can’t run under.
    serviceConfig = {
      ProtectSystem = lib.mkForce "strict";
      ExecStart = lib.mkForce (withCookie "pleroma-start" "pleroma start");
      # Pleroma creates its socket with the unit’s UMask and can’t set another
      # mode. Nginx is the only other member of its group.
      ExecStartPost = pkgs.writeShellScript "pleroma-socket" ''
        until [ -S ${socket} ]; do
          sleep 1
        done
        chmod 660 ${socket}
      '';
      ExecStop = lib.mkForce (withCookie "pleroma-stop" "pleroma stop");
      RuntimeDirectory = "pleroma";
      RuntimeDirectoryMode = "0750";
      PrivateDevices = lib.mkForce true;
      CapabilityBoundingSet = lib.mkForce "";
      DevicePolicy = "closed";
      UMask = "0077";
      ProtectProc = "noaccess";
      ProcSubset = "pid";
      PrivateIPC = true;
      ProtectHostname = true;
      ProtectClock = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectKernelLogs = true;
      ProtectControlGroups = true;
      RestrictAddressFamilies = [
        "AF_UNIX"
        "AF_INET"
        "AF_INET6"
      ];
      RestrictNamespaces = true;
      LockPersonality = true;
      RestrictRealtime = true;
      RestrictSUIDSGID = true;
      RemoveIPC = true;
      SystemCallArchitectures = "native";
      SystemCallFilter = [
        "@system-service"
        "~@privileged"
        "@chown"
      ];
    };
  };

  users.groups.${config.services.pleroma.group}.members = [ config.services.nginx.user ];

  # Pleroma and pleroma_ctl reach the port mapper and each other.
  networking.nftables = {
    tables.loopback.content = ''
      chain clients {
        meta skuid ${config.services.pleroma.user} tcp dport { ${toString epmdPort}, ${toString distributionPorts.first}-${toString distributionPorts.last} } accept
      }
    '';
    # NixOS assigns Pleroma’s uid on Apollo, and the build has no such user.
    preCheckRuleset = ''
      sed 's/skuid ${config.services.pleroma.user} /skuid 0 /' -i ruleset.conf
    '';
  };

  environment.persistence."/persist".directories = [
    "/var/lib/pleroma"
  ];

  services.postgresql = {
    ensureDatabases = [ "pleroma" ];
    ensureUsers = [
      {
        name = "pleroma";
        ensureDBOwnership = true;
      }
    ];
  };

  services.nginx = {
    proxyCachePath."pleroma" = {
      enable = true;
      useTempPath = false;
      maxSize = "10g";
      levels = "1:2";
      keysZoneSize = "10m";
      keysZoneName = "pleroma_media_cache";
      inactive = "720m";
    };

    upstreams."phoenix" = {
      servers = {
        "unix:${socket}" = {
          max_fails = 5;
          fail_timeout = "60s";
        };
      };
    };

    virtualHosts."communicating.cypherpunk.observer" = {
      enableACME = true;
      forceSSL = true;

      extraConfig = proxy-hsts + ''
        proxy_http_version 1.1;
        ${pleroma-proxy-headers}

        client_max_body_size 100m;
      '';

      locations."/" = {
        recommendedProxySettings = false;
        proxyPass = "http://phoenix";
      };

      locations."/media" = {
        return = "301 https://media.communicating.cypherpunk.observer$request_uri";
      };

      locations."/proxy" = {
        return = "404";
      };

      # Admin API, admin frontend, and dashboards only from WireGuard, which
      # takes a full tunnel: this host keeps its public address in the tunnel.
      locations."~ ^/(api/v1/pleroma/admin|pleroma/(admin|live_dashboard|oban))(/|$)" = {
        recommendedProxySettings = false;
        proxyPass = "http://phoenix";
        extraConfig = ''
          allow ${host.wireguard.network};
          deny all;
        '';
      };
    };

    virtualHosts."media.communicating.cypherpunk.observer" = {
      enableACME = true;
      forceSSL = true;

      extraConfig =
        proxy-hsts
        + ''
          proxy_http_version 1.1;
        ''
        + pleroma-proxy-headers;

      locations."/" = {
        return = "404";
      };

      locations."~ ^/(media|proxy)" = {
        recommendedProxySettings = false;
        proxyPass = "http://phoenix";

        extraConfig = pleroma-proxy-headers + ''
          proxy_cache        pleroma_media_cache;
          proxy_cache_key    $host$uri$is_args$args;
          proxy_cache_valid  200 301 304 1h;
          proxy_cache_lock   on;
          proxy_ignore_client_abort on;
          proxy_buffering    on;
          chunked_transfer_encoding on;
        '';
      };
    };
  };
}

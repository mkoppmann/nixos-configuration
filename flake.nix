{
  description = "Apollo’s NixOS Flake";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11-small";
    authentik-nix = {
      url = "github:nix-community/authentik-nix";
    };
    impermanence = {
      url = "github:nix-community/impermanence";
      # Both are only used by impermanence’s own tests.
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "";
    };
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # The sites build with their own locked nixpkgs, so Apollo’s updates
    # cannot break them.
    website.url = "github:mkoppmann/website";
    wtcvss.url = "github:mkoppmann/wtcvss";
  };

  outputs =
    {
      self,
      nixpkgs,
      ...
    }@inputs:
    let
      systems = [
        "x86_64-linux"
        "aarch64-darwin"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      nixosConfigurations.apollo = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        specialArgs = { inherit inputs; };
        modules = [
          ./configuration.nix

          # `nixos-version --json` reports the deployed commit.
          { system.configurationRevision = self.rev or self.dirtyRev or "dirty"; }
        ];
      };

      formatter = forAllSystems (pkgs: pkgs.nixfmt-tree);

      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShellNoCC {
          packages = with pkgs; [
            age
            dnscontrol
            nixfmt
            sops
          ];
        };
      });

      checks =
        nixpkgs.lib.recursiveUpdate
          (forAllSystems (pkgs: {
            # Every virtual host has address records, and they point to Apollo.
            dns-hosts =
              let
                inherit (self.nixosConfigurations.apollo) config;
                host = import ./host.nix;
                expected = {
                  ipv4 = host.ipv4.address;
                  ipv6 = host.ipv6.address;
                  hosts = builtins.filter (host: host != "_") (builtins.attrNames config.services.nginx.virtualHosts);
                };
              in
              assert nixpkgs.lib.assertMsg (builtins.fromJSON (builtins.readFile ./dns/hosts.json) == expected)
                "dns/hosts.json differs from the virtual hosts and addresses. Expected: ${builtins.toJSON expected}";
              pkgs.emptyFile;
            dns-config = pkgs.runCommand "dns-config" { nativeBuildInputs = [ pkgs.dnscontrol ]; } ''
              dnscontrol check --config ${self}/dns/dnsconfig.js
              touch $out
            '';
            # Every virtual host belongs to a component of the advisory watch
            # list, so a new host needs a decision about its software.
            advisory-watch = pkgs.runCommand "advisory-watch" { nativeBuildInputs = [ pkgs.python3 ]; } ''
              python3 ${self}/advisories/poll.py --check --hosts ${self}/dns/hosts.json
              touch $out
            '';
            formatting = pkgs.runCommand "formatting" { nativeBuildInputs = [ pkgs.nixfmt ]; } ''
              find ${self} -name '*.nix' -exec nixfmt --check {} +
              touch $out
            '';
            deadnix = pkgs.runCommand "deadnix" { nativeBuildInputs = [ pkgs.deadnix ]; } ''
              deadnix --fail ${self}
              touch $out
            '';
            statix = pkgs.runCommand "statix" { nativeBuildInputs = [ pkgs.statix ]; } ''
              statix check --config ${self}/statix.toml ${self}
              touch $out
            '';
            # Files, directories, and headings that Markdown links point to.
            links = pkgs.runCommand "links" { nativeBuildInputs = [ pkgs.lychee ]; } ''
              # lychee sets up its HTTP client even when offline, which fails
              # without CA certificates.
              export SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt
              lychee --offline --include-fragments --no-progress '${self}/**/*.md'
              touch $out
            '';
            secrets-encrypted = pkgs.runCommand "secrets-encrypted" { nativeBuildInputs = [ pkgs.sops ]; } ''
              for file in ${self}/secrets/*; do
                sops filestatus "$file" | grep -q '"encrypted":true' || { echo "$file is not encrypted"; exit 1; }
              done
              touch $out
            '';
          }))
          (
            let
              # CI builds the x86_64-linux checks. A machine with an ARM
              # processor runs the others without CI.
              linuxChecks =
                pkgs:
                let
                  test = file: import file { inherit pkgs inputs; };
                in
                {
                  hardening = test ./tests/hardening.nix;
                  backup = test ./tests/backup.nix;
                  disk-layout = test ./tests/disk-layout.nix;
                  remote-unlock = test ./tests/remote-unlock.nix;
                  secrets = test ./tests/secrets.nix;
                  authentik = test ./tests/authentik.nix;
                  apollo = test ./tests/apollo.nix;
                  pleroma = test ./tests/pleroma.nix;
                  nextcloud = import ./tests/nextcloud.nix {
                    inherit pkgs;
                    inherit (self.nixosConfigurations.apollo.config.services.nextcloud.package) version;
                  };
                  # Gatus accepts its configuration, with the mail alerts, and has
                  # one check for every web host. Gatus has no mode that only
                  # validates, so the check starts it. Only on Linux: the build
                  # sandbox there has no network, so Gatus reaches no host.
                  gatus-config =
                    pkgs.runCommand "gatus-config"
                      {
                        nativeBuildInputs = [
                          pkgs.gatus
                          pkgs.jq
                          pkgs.yq-go
                        ];
                        GATUS_CONFIG_PATH = "${self}/gatus/config.yaml";
                        HEALTHCHECKS_PING_URL = "https://ping.invalid/";
                        SMTP_HOST = "smtp.invalid";
                        SMTP_PORT = "465";
                        SMTP_FROM = "gatus@smtp.invalid";
                        SMTP_PASSWORD = "password";
                      }
                      ''
                        yq --yaml-fix-merge-anchor-to-spec --output-format json "$GATUS_CONFIG_PATH" > config.json
                        jq --exit-status --slurpfile dns ${self}/dns/hosts.json '
                          [.endpoints[] | select(.url | startswith("https://")) | .url | split("/")[2]] as $hosts
                          | if ($hosts | sort) == $dns[0].hosts then true
                            else "The checks differ from dns/hosts.json: \($hosts | sort)" | halt_error end
                        ' config.json > /dev/null

                        # Gatus rejects a broken configuration before it listens,
                        # and only logs when it ignores an alert provider.
                        gatus > log 2>&1 &
                        until grep -q "Listening on" log; do
                          kill -0 $! 2> /dev/null || { cat log; exit 1; }
                          sleep 1
                        done
                        kill $!
                        grep -F "configuredProviders=[email]" log || { cat log; exit 1; }
                        touch $out
                      '';
                };
            in
            {
              aarch64-linux = linuxChecks nixpkgs.legacyPackages.aarch64-linux;
              # macOS runs the test driver and QEMU itself. The test machines
              # stay aarch64-linux, and an aarch64-linux builder builds them.
              aarch64-darwin =
                nixpkgs.lib.mapAttrs
                  (
                    _: test:
                    test.extend {
                      modules = [
                        (
                          { lib, ... }:
                          {
                            hostPkgs = lib.mkForce nixpkgs.legacyPackages.aarch64-darwin;
                            # A macOS build can run without a sandbox, so QEMU
                            # gives the test machines no way to the network.
                            defaults.virtualisation.restrictNetwork = true;
                          }
                        )
                      ];
                    }
                  )
                  (
                    removeAttrs (linuxChecks nixpkgs.legacyPackages.aarch64-linux) [
                      # disko’s test library puts a Linux program into the test
                      # driver.
                      "disk-layout"
                      # Without a sandbox, Gatus reaches the real hosts.
                      "gatus-config"
                    ]
                  );
              x86_64-linux = linuxChecks nixpkgs.legacyPackages.x86_64-linux // {
                toplevel = self.nixosConfigurations.apollo.config.system.build.toplevel;
                nginx-config = import ./tests/nginx-config.nix {
                  pkgs = nixpkgs.legacyPackages.x86_64-linux;
                  inherit (self.nixosConfigurations) apollo;
                };
              };
            }
          );
    };
}

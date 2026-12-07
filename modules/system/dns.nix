{ lib, ... }:
let
  inherit (import ../../host.nix) wireguard;
  wireguardNet = wireguard.network;

  # Only hosts reached by whole-page navigations. Browsers ask before a public
  # page fetches resources from a private address, so hosts whose pages load
  # subresources (such as Pleroma’s) keep their public address.
  tunnelHosts = [ "idp.ncrypt.at" ];
in
{
  # Resolver for Apollo and its WireGuard clients, encrypted to Applied
  # Privacy. WireGuard clients get the tunnel address for tunnelHosts, so their
  # requests to those hosts arrive from inside WireGuard.
  services.unbound = {
    enable = true;
    resolveLocalQueries = true;
    settings = {
      server = {
        interface = [
          "127.0.0.1"
          "::1"
          wireguard.address
        ];
        access-control = [
          "127.0.0.0/8 allow"
          "::1/128 allow"
          "${wireguardNet} allow"
        ];
        access-control-view = [ "${wireguardNet} wireguard" ];
      };
      view = [
        {
          name = "wireguard";
          view-first = true;
          # Static: no IPv6 answer, which would bypass the tunnel.
          local-zone = map (host: ''"${host}." static'') tunnelHosts;
          local-data = map (host: ''"${host}. A ${wireguard.address}"'') tunnelHosts;
        }
      ];
      forward-zone = [
        {
          name = ".";
          forward-tls-upstream = true;
          # If Applied Privacy fails, resolve directly from the authoritative
          # servers rather than from a second provider. Unbound would spread
          # queries across several providers instead of using one as fallback.
          forward-first = true;
          forward-addr = [
            "146.255.56.98@853#dot1.applied-privacy.net"
            "2a02:1b8:10:234::2@853#dot1.applied-privacy.net"
          ];
        }
      ];
    };
  };

  systemd.services.unbound.serviceConfig = {
    IPAddressAllow = wireguardNet;
    # Without CAP_NET_RAW, which nixpkgs grants for ip-transparent.
    AmbientCapabilities = lib.mkForce [ "CAP_NET_BIND_SERVICE" ];
    CapabilityBoundingSet = lib.mkForce [ "CAP_NET_BIND_SERVICE" ];
  };

  # The name service cache answers no host lookups, so each process asks the
  # resolver itself. The cache would answer over a Unix socket, past the
  # network limits of the asking unit and the firewall.
  systemd.services.nscd.environment.NSNCD_IGNORE_HOSTS = "true";

  networking.firewall.interfaces.wg0 = {
    allowedUDPPorts = [ 53 ];
    allowedTCPPorts = [ 53 ];
  };

  # Every local process is allowed to resolve names, also over TCP.
  networking.nftables.tables.loopback.content = ''
    chain clients {
      tcp dport 53 accept
    }
  '';
}

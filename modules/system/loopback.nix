{ ... }:
{
  # Every local process reaches a port on loopback, past Nginx’s limits. A new
  # TCP connection there therefore needs a rule. Each module adds the
  # connections of its service to the chain `clients`. Root passes, so the
  # operator can diagnose a backend directly.
  networking.nftables.tables.loopback = {
    family = "inet";
    content = ''
      chain output {
        type filter hook output priority filter; policy accept;
        oifname "lo" meta l4proto tcp ct state new jump connections
      }

      chain connections {
        meta skuid 0 accept
        jump clients
        limit rate 10/minute log prefix "loopback: " flags skuid
        reject with tcp reset
      }

      chain clients {
      }
    '';
  };

  # No test covers the units that timers start, so a missing rule would
  # otherwise only show in the kernel log.
  systemd.services.loopback-check = import ../../lib/rejected-connections.nix {
    prefix = "loopback: ";
    description = "Fail when the firewall rejected a connection on loopback";
  };
}

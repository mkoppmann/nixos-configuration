{ ... }:
{
  # Every local process reaches a port on loopback, past Nginx’s limits. A new
  # TCP connection there needs a rule, and each module adds the connections of
  # its service to the chain `clients`. Root passes, so the operator can
  # diagnose a backend directly.
  networking.nftables.tables.loopback = {
    family = "inet";
    content = ''
      chain output {
        type filter hook output priority filter; policy accept;
        # Only a SYN opens a connection. Conntrack’s state `new` also covers a
        # later packet of a connection that it no longer tracks.
        oifname "lo" tcp flags & (fin | syn | rst | ack) == syn jump connections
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

{
  config,
  pkgs,
  ...
}:
let
  host = import ../../host.nix;

  # PAM starts this as root when a session opens and passes no PATH. msmtp
  # reads its password with `cat`.
  loginMail = pkgs.writeShellApplication {
    name = "ssh-login-mail";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.util-linux
    ];
    text = ''
      user=''${PAM_USER:-unknown}
      address=''${PAM_RHOST:-unknown}
      # The timeout limits how long a silent mail server delays the login.
      printf 'To: admin@ncrypt.at\nSubject: [%s] SSH login of %s from %s\n\n%s logged in from %s.\nThe journal of sshd.service names the key.\n' \
        ${config.networking.hostName} "$user" "$address" "$user" "$address" |
        timeout 20 ${config.security.wrapperDir}/sendmail -t ||
        logger --tag ssh-login-mail --priority auth.err "No mail about the login of $user from $address"
    '';
  };
in
{
  # Every login sends a mail before the session starts, so the session itself
  # can’t stop the mail. A mail that fails doesn’t refuse the login.
  security.pam.services.sshd.rules.session.login-mail = {
    order = config.security.pam.services.sshd.rules.session.unix.order + 10;
    control = "optional";
    modulePath = "${config.security.pam.package}/lib/security/pam_exec.so";
    args = [
      "quiet"
      "type=open_session"
      "${loginMail}/bin/ssh-login-mail"
    ];
  };

  # Reachable only through WireGuard. The initrd’s unlock SSH on port 2222 has
  # no firewall and stays public.
  networking.firewall.interfaces.wg0.allowedTCPPorts = [ 22 ];
  systemd.services.sshd.serviceConfig.IPAddressAllow = host.wireguard.network;

  services.openssh = {
    enable = true;
    openFirewall = false;
    authorizedKeysInHomedir = false;

    hostKeys = [
      {
        path = "/persist/etc/ssh/ssh_host_ed25519_key";
        type = "ed25519";
      }
    ];

    settings = {
      AllowUsers = [ "mcp@${host.wireguard.network}" ];
      PermitRootLogin = "no";
      AuthenticationMethods = "publickey";
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;

      # Post-quantum hybrid key exchange only.
      KexAlgorithms = [
        "mlkem768x25519-sha256"
        "sntrup761x25519-sha512"
        "sntrup761x25519-sha512@openssh.com"
      ];

      AllowTcpForwarding = false;
      AllowAgentForwarding = false;
      AllowStreamLocalForwarding = false;
      X11Forwarding = false;

      # Logs the key fingerprint of every login.
      LogLevel = "VERBOSE";
    };
  };
}

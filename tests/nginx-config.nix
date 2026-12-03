# Runs `nginx -t` on Apollo’s generated configuration. Building the system
# doesn’t, so an error such as a log format defined after its use would only
# show when Nginx restarts on Apollo.
#
# The test also fails when the TLS settings differ from the Cryptography table
# in docs/security.md. NixOS sets these values by default, so an update of
# nixpkgs can change them. An explicit setting would hide a better default.
{ pkgs, apollo }:
let
  inherit (pkgs) lib;
  inherit (apollo) config;
  configFile = config.environment.etc."nginx/nginx.conf".source;
  groups = ''ssl_conf_command Groups "X25519MLKEM768:X25519:P-256:P-384";'';
  protocols = "TLSv1.2 TLSv1.3";
  tickets = "ssl_session_tickets off;";
  keyTypes = lib.unique (lib.mapAttrsToList (_: cert: cert.keyType) config.security.acme.certs);
  update = "Update the Cryptography table in docs/security.md and tests/nginx-config.nix.";
in
assert lib.assertMsg (lib.hasInfix groups configFile.text)
  "Nginx’s configuration no longer contains `${groups}`. ${update}";
assert lib.assertMsg (
  config.services.nginx.sslProtocols == protocols
) "Nginx’s TLS versions are `${config.services.nginx.sslProtocols}`, not `${protocols}`. ${update}";
assert lib.assertMsg (lib.hasInfix tickets configFile.text)
  "Nginx’s configuration no longer contains `${tickets}`. ${update}";
assert lib.assertMsg (
  keyTypes == [ "ec256" ]
) "The key types of the certificates are ${builtins.toJSON keyTypes}, not only ec256. ${update}";
pkgs.runCommand "nginx-config"
  {
    nativeBuildInputs = [
      config.services.nginx.package
      pkgs.openssl
    ];
  }
  ''
    openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=test \
      -keyout key.pem -out cert.pem
    mkdir run log cache

    # The certificates and state directories only exist on Apollo, and the
    # build user may bind neither low ports nor, in every sandbox, IPv6.
    sed -E \
      -e "s#/var/lib/acme/[^/]+/(fullchain|chain)\.pem#$PWD/cert.pem#g" \
      -e "s#/var/lib/acme/[^/]+/key\.pem#$PWD/key.pem#g" \
      -e "s#/run/nginx/#$PWD/run/#g" \
      -e "s#/var/log/nginx/#$PWD/log/#g" \
      -e "s#/var/cache/nginx/#$PWD/cache/#g" \
      -e '/listen \[/d' \
      -e 's#(listen [0-9.]+):80([ ;])#\1:8080\2#' \
      -e 's#(listen [0-9.]+):443([ ;])#\1:8443\2#' \
      ${configFile} > nginx.conf

    nginx -t -c "$PWD/nginx.conf" -e stderr
    touch $out
  ''

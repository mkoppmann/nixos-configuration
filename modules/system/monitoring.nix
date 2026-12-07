{
  config,
  pkgs,
  ...
}:
let
  recipient = "admin@ncrypt.at";
  inherit (config.networking) hostName;

  # Every service reports its failure. The mailer must not report itself.
  onFailure = pkgs.runCommand "notify-failure-drop-ins" { } ''
    mkdir -p $out/lib/systemd/system/service.d $out/lib/systemd/system/notify-failure@.service.d
    printf '[Unit]\nOnFailure=notify-failure@%%N.service\n' > $out/lib/systemd/system/service.d/50-notify-failure.conf
    ln -s /dev/null $out/lib/systemd/system/notify-failure@.service.d/50-notify-failure.conf
  '';
in
{
  sops.secrets = {
    reporting_smtp_password = { };
    healthchecks_heartbeat_url = { };
  };

  programs.msmtp = {
    enable = true;
    setSendmail = true;
    accounts.default = {
      host = "smtp.webspace.bz";
      port = 465;
      tls = true;
      tls_starttls = false;
      auth = true;
      user = "reporting@ncrypt.at";
      from = "reporting@ncrypt.at";
      passwordeval = "cat ${config.sops.secrets.reporting_smtp_password.path}";
    };
  };

  systemd.packages = [ onFailure ];

  systemd.services."notify-failure@" = {
    description = "Mail about the failure of %i";
    scriptArgs = "%i";
    script = ''
      {
        printf 'To: %s\nSubject: [%s] %s failed\n\n' ${recipient} ${hostName} "$1"
        systemctl status --full --lines=30 --no-pager "$1" || true
      } | ${pkgs.msmtp}/bin/msmtp -t
    '';
    serviceConfig.Type = "oneshot";
  };

  services.zfs.zed.settings = {
    ZED_EMAIL_ADDR = [ recipient ];
    # Without @SUBJECT@, ZED writes the subject as a header for sendmail.
    ZED_EMAIL_OPTS = "@ADDRESS@";
    # Also reports finished scrubs, not only problems.
    ZED_NOTIFY_VERBOSE = true;
  };

  systemd.services.disk-space-check = {
    description = "Fail when the pool or the boot partition is more than 80% full";
    startAt = "daily";
    path = [
      config.boot.zfs.package
      pkgs.coreutils
    ];
    script = ''
      pool=$(zpool list -Hpo capacity rpool)
      boot=$(df --output=pcent /boot | tail -1 | tr -dc 0-9)
      echo "rpool: $pool%, /boot: $boot%"
      [ "$pool" -le 80 ] && [ "$boot" -le 80 ]
    '';
    serviceConfig.Type = "oneshot";
  };

  # A switch replaces neither the running kernel and its modules nor the
  # initrd and the boot parameters. They wait for a reboot.
  systemd.services.pending-reboot-check = {
    description = "Fail when the booted kernel, kernel modules, initrd, or boot parameters are outdated";
    startAt = "Mon 07:00 Europe/Vienna";
    script = ''
      pending=0
      for part in kernel initrd kernel-modules kernel-params; do
        booted=/run/booted-system/$part
        current=/run/current-system/$part
        # The parameters are a file in the system itself. The others link to
        # their store paths.
        if [ "$part" = kernel-params ]; then
          booted=$(cat "$booted")
          current=$(cat "$current")
        else
          booted=$(readlink -f "$booted")
          current=$(readlink -f "$current")
        fi
        if [ "$booted" != "$current" ]; then
          printf '%s differs; reboot to apply it:\n  booted:  %s\n  current: %s\n' "$part" "$booted" "$current"
          pending=1
        fi
      done
      [ "$pending" = 0 ]
    '';
    serviceConfig = {
      Type = "oneshot";
      DynamicUser = true;
      CapabilityBoundingSet = "";
      PrivateDevices = true;
      PrivateNetwork = true;
      ProtectHome = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectControlGroups = true;
      RestrictAddressFamilies = "none";
      SystemCallArchitectures = "native";
      SystemCallFilter = [
        "@system-service"
        "~@privileged"
      ];
    };
  };

  # healthchecks.io alerts when these pings stop, including when Apollo is down.
  systemd.services.healthchecks-heartbeat = {
    description = "Ping the healthchecks.io heartbeat";
    startAt = "*:0/5";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    # curl reads the URL from standard input, so it never shows up in the
    # process list.
    script = ''
      printf 'url = "%s"\n' "$(cat "$CREDENTIALS_DIRECTORY/url")" |
        ${pkgs.curl}/bin/curl -fsS -m 10 --retry 3 -o /dev/null -K - || true
    '';
    serviceConfig = {
      Type = "oneshot";
      DynamicUser = true;
      LoadCredential = "url:${config.sops.secrets.healthchecks_heartbeat_url.path}";
      CapabilityBoundingSet = "";
      PrivateDevices = true;
      ProtectHome = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectControlGroups = true;
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_INET6"
      ];
      SystemCallArchitectures = "native";
      SystemCallFilter = [
        "@system-service"
        "~@privileged"
      ];
    };
  };
}

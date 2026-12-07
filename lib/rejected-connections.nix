# A unit that fails, and so sends a mail, when the kernel log has a new line of
# the firewall with this prefix. The cursor file marks the last line that a run
# read. It lives in /run, so the first run after a boot reads the kernel log
# from its start.
{ prefix, description }:
{
  inherit description;
  startAt = "*:0/5";
  script = ''
    journalctl --dmesg --quiet --no-pager --cursor-file="$RUNTIME_DIRECTORY/cursor" \
      > "$RUNTIME_DIRECTORY/new"
    ! grep -F ' kernel: ${prefix}' "$RUNTIME_DIRECTORY/new"
  '';
  serviceConfig = {
    Type = "oneshot";
    DynamicUser = true;
    SupplementaryGroups = [ "systemd-journal" ];
    RuntimeDirectory = "%N";
    RuntimeDirectoryPreserve = true;
    CapabilityBoundingSet = "";
    PrivateDevices = true;
    PrivateNetwork = true;
    ProtectHome = true;
    ProtectKernelTunables = true;
    ProtectKernelModules = true;
    ProtectControlGroups = true;
    RestrictAddressFamilies = "AF_UNIX";
    SystemCallArchitectures = "native";
    SystemCallFilter = [
      "@system-service"
      "~@privileged"
    ];
  };
}

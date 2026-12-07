{ ... }:
{
  boot.kernel.sysctl = {
    # Unprivileged users can’t read kernel addresses or the kernel log, which
    # would help an attacker to defeat address randomization.
    "kernel.kptr_restrict" = 2;
    "kernel.dmesg_restrict" = 1;

    # BPF runs code inside the kernel. Only root is allowed to load programs,
    # and JIT-compiled code is hardened against JIT spraying.
    "kernel.unprivileged_bpf_disabled" = 1;
    "net.core.bpf_jit_harden" = 2;

    # A process is only allowed to debug its own descendants, so a compromised
    # service can’t read the memory of other processes of the same user.
    "kernel.yama.ptrace_scope" = 1;

    # ICMP redirects let other hosts change the routing table. Apollo’s routes
    # are static.
    "net.ipv4.conf.all.accept_redirects" = 0;
    "net.ipv4.conf.default.accept_redirects" = 0;
    "net.ipv4.conf.all.secure_redirects" = 0;
    "net.ipv4.conf.default.secure_redirects" = 0;
    "net.ipv4.conf.all.send_redirects" = 0;
    "net.ipv4.conf.default.send_redirects" = 0;
    "net.ipv6.conf.all.accept_redirects" = 0;
    "net.ipv6.conf.default.accept_redirects" = 0;

    # The sender of a source-routed packet chooses its path, for example past
    # a filter.
    "net.ipv4.conf.all.accept_source_route" = 0;
    "net.ipv4.conf.default.accept_source_route" = 0;
    "net.ipv6.conf.all.accept_source_route" = 0;
    "net.ipv6.conf.default.accept_source_route" = 0;

    # Operations submitted through io_uring bypass the services’ system call
    # filters, and io_uring has been a frequent source of kernel exploits.
    "kernel.io_uring_disabled" = 2;

    # Only root is allowed to load line disciplines. Opening a terminal could
    # otherwise load a rarely used line discipline.
    "dev.tty.ldisc_autoload" = 0;
  };

  boot.kernelParams = [
    # Disables 32-bit x86 programs and their separate system call entry.
    "ia32_emulation=0"
    # Objects of different types never share a slab cache, and free pages are
    # handed out in random order, which makes heap corruption harder to exploit.
    "slab_nomerge"
    "page_alloc.shuffle=1"
    # Writes through /proc/PID/mem respect page protections unless the writer
    # traces the process, so they can’t bypass MemoryDenyWriteExecute.
    "proc_mem.force_override=ptrace"
    "debugfs=off"
  ];

  # Apollo uses none of these socket families: network protocols and AF_ALG,
  # which gives programs access to the kernel’s crypto code. Without this list,
  # even an unprivileged user could load one of the modules by opening a socket
  # of its family.
  boot.blacklistedKernelModules = [
    "af_alg"
    "algif_aead"
    "algif_hash"
    "algif_rng"
    "algif_skcipher"
    "appletalk"
    "atm"
    "ax25"
    "bluetooth"
    "caif_socket"
    "can"
    "ieee802154_socket"
    "kcm"
    "llc2"
    "netrom"
    "nfc"
    "phonet"
    "qrtr"
    "rds"
    "rose"
    "rxrpc"
    "sctp"
    "smc"
    "tipc"
    "x25"
  ];

  # Disables kexec and hibernation, which could replace the running kernel.
  security.protectKernelImage = true;

  # A crash is logged with its metadata, but the memory of the process, which
  # can hold keys and user data, is not written to disk.
  systemd.coredump.settings.Coredump.Storage = "none";
}

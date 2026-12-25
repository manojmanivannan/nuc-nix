# What is unique to nuc122: its boot disk device and the stateVersion it was
# installed with. Shared policy lives in modules/.
{ diskDevice, ... }:

{
  imports = [
    # Include the results of the hardware scan.
    ./hardware-configuration.nix
    # Identity, remote access, the `manoj` account, housekeeping.
    ../../modules/base.nix
    # NUC7i7BNH board: thermald, fwupd, smartd, GRUB.
    ../../modules/nuc7i7bnh.nix
    # Disk layout: legacy BIOS, msdos disklabel, GRUB in the MBR.
    ../../modules/disko-legacy-bios.nix
    # A tiny echo container behind nginx; see docs/services.md.
    ../../modules/whoami.nix
    # The meal planner: SPA, API and PostgreSQL on one Docker network.
    ../../modules/mealplanner.nix
    # nginx ingress: serves homelab.ingress.apps on port 80 (443 under TLS).
    ../../modules/reverse-proxy.nix
    # HTTPS via the homelab step-ca: root trust and the ACME server.
    ../../modules/tls.nix
  ];

  # Served as whoami.home.arpa, the same flat suffix nuc121 uses; Pi-hole sends
  # that one name here (docs/networking.md). The port matches the loopback port
  # modules/whoami.nix publishes.
  homelab.ingress.apps.whoami = 8080;

  # Served as mealplanner.home.arpa, also one exact Pi-hole record. The port is
  # the frontend container's loopback publish; it proxies /api and /uploads to
  # the API container on the same Docker network (modules/mealplanner.nix).
  homelab.ingress.apps.mealplanner = 3000;

  # HTTPS via the step-ca on the Pi. ca/root.crt is its public root; the
  # certificates for every app name come from ca.home.arpa (docs/tls.md).
  homelab.tls.enable = true;

  # GRUB owns the whole disk because the machine boots legacy BIOS (no
  # /sys/firmware/efi). The disk itself is declared once in flake.nix and
  # partitioned by modules/disko-legacy-bios.nix.
  boot.loader.grub.device = diskDevice;

  # The NixOS release this machine was installed with. Do not change it after
  # the fact: it gates state migrations for data already on disk, not the
  # nixpkgs version the system runs.
  system.stateVersion = "26.11";
}

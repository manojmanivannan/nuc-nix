# What is unique to nuc121: its boot disk device, the services it runs, and
# the stateVersion it was installed with. Shared policy lives in modules/.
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
    # Live ISS tracker: Streamlit container with a sops-mounted Mapbox token.
    ../../modules/iss-tracker.nix
    # nginx ingress: isstracker.home.arpa -> the container.
    ../../modules/reverse-proxy.nix
    # HTTPS via the homelab step-ca: root trust and the ACME server.
    ../../modules/tls.nix
  ];

  # GRUB owns the whole disk because the machine boots legacy BIOS (no
  # /sys/firmware/efi). The disk itself is declared once in flake.nix and
  # partitioned by modules/disko-legacy-bios.nix.
  boot.loader.grub.device = diskDevice;

  # The one ingress app on this host; nginx serves it at
  # isstracker.home.arpa (see modules/reverse-proxy.nix).
  homelab.ingress.apps.isstracker = 8501;

  # Names served by the other board. This host owns Pi-hole's `home.arpa`
  # wildcard, so every unknown name lands on its catch-all page, which is where
  # a visitor looks for the whole namespace. It cannot discover a sibling's
  # apps, so each remote name is listed here too — mirroring that app's Pi-hole
  # `dns.hosts` record, and checked against it by tests/access.nix.
  homelab.ingress.directory.whoami = "nuc122";
  homelab.ingress.directory.mealplanner = "nuc122";

  # HTTPS via the step-ca on the Pi. ca/root.crt is its public root; the
  # certificates for every app name come from ca.home.arpa (docs/tls.md).
  homelab.tls.enable = true;

  # Static IPv4 (`ipv4Address`/`defaultGateway` in flake.nix) is configured on
  # the NetworkManager Wi-Fi profile `toob-CB70F8`, not here: NetworkManager
  # owns wlp58s0, and applying the address from Nix would put the Wi-Fi
  # passphrase in the store. The flake entry is the source of truth the profile
  # must match, and docs/networking.md has the `nmcli con mod` command that
  # applies it (including Pi-hole 192.168.1.223 as DNS, with the router as a
  # fallback). The static address skips DHCP, so the router's advertised DNS
  # never reaches this host; the profile is the only place its resolver is set.

  # The NixOS release this machine was installed with. Do not change it after
  # the fact: it gates state migrations for data already on disk, not the
  # nixpkgs version the system runs.
  system.stateVersion = "26.05";
}

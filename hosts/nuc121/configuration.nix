# Edit this configuration file to define what should be installed on
# your system. Help is available in the configuration.nix(5) man page, on
# https://search.nixos.org/options and in the NixOS manual (`nixos-help`).

{ config, pkgs, hostname, domain, ... }:

{
  imports =
    [ # Include the results of the hardware scan.
      ./hardware-configuration.nix
      # sops-nix: encrypted secrets decrypted at activation.
      ../../modules/secrets.nix
      # Live ISS tracker: Streamlit container with a sops-mounted Mapbox token.
      ../../modules/iss-tracker.nix
      # nginx ingress: http://isstracker.home.arpa -> the container.
      ../../modules/reverse-proxy.nix
    ];

  # Use the GRUB 2 boot loader. The machine boots legacy BIOS (no
  # /sys/firmware/efi), so GRUB owns the whole disk.
  boot.loader.grub = {
    enable = true;
    device = "/dev/nvme0n1";
    # Keep the last 10 generations bootable; the default is 100.
    configurationLimit = 10;
  };

  # Hostname and local domain are declared on this host's entry in the `hosts`
  # list in flake.nix and arrive here as specialArgs, so the machine's identity
  # is described in one place next to its address. The domain is served by
  # Pi-hole on a separate Raspberry Pi; `home.arpa` is reserved for home
  # networks (RFC 8375), so the names are `nuc121.home.arpa` and
  # `isstracker.home.arpa`, not `*.home.com`.
  networking.hostName = hostname;
  networking.domain = domain;
  # networking.wireless.enable = true;  # Enables wireless support via wpa_supplicant.

  # Configure network proxy if necessary
  # networking.proxy.default = "http://user:password@proxy:port/";
  # networking.proxy.noProxy = "127.0.0.1,localhost,internal.domain";

  # Enable networking
  networking.networkmanager.enable = true;

  # Key-only remote access. `manoj` is the only account that may log in, and
  # only with the key below; the password in sops is a console/sudo fallback.
  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitEmptyPasswords = false;
      PermitRootLogin = "no";
      AllowUsers = [ "manoj" ];
      X11Forwarding = false;
    };
  };

  # Set your time zone.
  time.timeZone = "Europe/London";

  # Select internationalisation properties.
  i18n.defaultLocale = "en_GB.UTF-8";

  i18n.extraLocaleSettings = {
    LC_ADDRESS = "en_GB.UTF-8";
    LC_IDENTIFICATION = "en_GB.UTF-8";
    LC_MEASUREMENT = "en_GB.UTF-8";
    LC_MONETARY = "en_GB.UTF-8";
    LC_NAME = "en_GB.UTF-8";
    LC_NUMERIC = "en_GB.UTF-8";
    LC_PAPER = "en_GB.UTF-8";
    LC_TELEPHONE = "en_GB.UTF-8";
    LC_TIME = "en_GB.UTF-8";
  };

  # Configure keymap in X11
  services.xserver.xkb = {
    layout = "us";
    variant = "";
  };

  # Define a user account. Don't forget to set a password with ‘passwd’.
  users.users."manoj" = {
    isNormalUser = true;
    description = "manoj";
    # `docker` lets manoj run the docker CLI without sudo. This is
    # root-equivalent: anyone in the group can bind-mount / into a container.
    # The only container here is managed by systemd, so this is for
    # inspection (docker ps/logs/images), not for privileged operations.
    extraGroups = [ "networkmanager" "wheel" "docker" ];
    packages = with pkgs; [];
    # Managed by sops-nix; see modules/secrets.nix.
    hashedPasswordFile = config.sops.secrets."manoj-password".path;
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKe4ST8GjQ3h/6WYzu19+Mi1sXFmIEOqPedQ4oRriI6b manojm18@live.in"
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAp+uh38+8oXBDOM8j5pzTAh7nLAUVyudz28aK20iTz/ manoj@linux-machine"
    ];
  };

  # Fail at evaluation time rather than at the login prompt.
  assertions = [
    {
      assertion = config.users.users.manoj.openssh.authorizedKeys.keys != [ ];
      message = "manoj needs at least one authorized SSH key: password auth is disabled.";
    }
    {
      assertion = config.users.users.manoj.hashedPasswordFile != null;
      message = "manoj needs a hashedPasswordFile so console login still works.";
    }
  ];

  # Allow unfree packages
  nixpkgs.config.allowUnfree = true;

  # --- remote administration ---------------------------------------------
  # Allow this host to be the build/target host for remote nixos-rebuild
  # (`nixos-rebuild --build-host ... --target-host ... --use-remote-sudo`).
  nix.settings = {
    trusted-users = [ "root" "manoj" ];
    experimental-features = [ "nix-command" "flakes" ];
    # Hard-link identical files between store paths; reclaims space cheaply.
    auto-optimise-store = true;
  };
  security.sudo.wheelNeedsPassword = false;

  # --- housekeeping -------------------------------------------------------
  # 232 GB of disk: keep two weeks of store, drop the rest weekly.
  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 14d";
  };

  # Kaby Lake firmware thermal management.
  services.thermald.enable = true;
  # Firmware updates through fwupd/LVFS.
  services.fwupd.enable = true;
  # SMART monitoring; alerts go to the journal (and root's mail if ever set up).
  services.smartd.enable = true;
  # Bound the journal so it cannot creep toward the disk limit.
  services.journald.settings.Journal.SystemMaxUse = "500M";

  # Publish hostname and addresses over mDNS so `nuc121.local` resolves.
  services.avahi = {
    enable = true;
    nssmdns4 = true;
    settings.publish = {
      "disable-publishing" = false;
      "publish-addresses" = true;
    };
  };

  # Static IPv4 (`ipv4Address`/`defaultGateway` in flake.nix) is configured on
  # the NetworkManager Wi-Fi profile `toob-CB70F8`, not here: NetworkManager
  # owns wlp58s0, and applying the address from Nix would put the Wi-Fi
  # passphrase in the store. The flake entry is the source of truth the profile
  # must match, and docs/networking.md has the `nmcli con mod` command that
  # applies it (including Pi-hole 192.168.1.223 as DNS, with the router as a
  # fallback). The static address skips DHCP, so the router's advertised DNS
  # never reaches this host; the profile is the only place its resolver is set.

  # List packages installed in system profile.
  # You can use https://search.nixos.org/ to find more packages (and options).
  # environment.systemPackages = with pkgs; [
  #   vim # Do not forget to add an editor to edit configuration.nix! The Nano editor is also installed by default.
  #   wget
  # ];

  # Some programs need SUID wrappers, can be configured further or are
  # started in user sessions.
  # programs.mtr.enable = true;
  # programs.gnupg.agent = {
  #   enable = true;
  #   enableSSHSupport = true;
  # };

  # List services that you want to enable:

  # Enable the OpenSSH daemon.
  # services.openssh.enable = true;

  # Open ports in the firewall.
  # networking.firewall.allowedTCPPorts = [ ... ];
  # networking.firewall.allowedUDPPorts = [ ... ];
  # Or disable the firewall altogether.
  # networking.firewall.enable = false;

  # Copy the NixOS configuration file and link it from the resulting system
  # (/run/current-system/configuration.nix). This is useful in case you
  # accidentally delete configuration.nix.
  # system.copySystemConfiguration = true;

  # This option defines the first version of NixOS you have installed on this particular machine,
  # and is used to maintain compatibility with application data (e.g. databases) created on older NixOS versions.
  #
  # Most users should NEVER change this value after the initial install, for any reason,
  # even if you've upgraded your system to a new NixOS release.
  #
  # This value does NOT affect the Nixpkgs version your packages and OS are pulled from,
  # so changing it will NOT upgrade your system - see https://nixos.org/manual/nixos/stable/#sec-upgrading for how
  # to actually do that.
  #
  # This value being lower than the current NixOS release does NOT mean your system is
  # out of date, out of support, or vulnerable.
  #
  # Do NOT change this value unless you have manually inspected all the changes it would make to your configuration,
  # and migrated your data accordingly.
  #
  # For more information, see `man configuration.nix` or https://nixos.org/manual/nixos/stable/options#opt-system.stateVersion .
  system.stateVersion = "26.05"; # Did you read the comment?

}

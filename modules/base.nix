# Policy shared by every NUC in the homelab: identity, remote access, the
# `manoj` account and housekeeping. Anything tied to the NUC7i7BNH board lives
# in modules/nuc7i7bnh.nix, and anything unique to one machine (its disk,
# stateVersion and services) stays in hosts/<name>/configuration.nix.
{ config, pkgs, lib, hostname, domain, ... }:

{
  imports =
    [ # sops-nix: encrypted secrets decrypted at activation. The flake passes
      # this host's file as the `sopsFile` argument.
      ./secrets.nix
    ];

  # Hostname and local domain are declared on this host's entry in the `hosts`
  # list in flake.nix and arrive here as specialArgs, so the machine's identity
  # is described in one place next to its address. The domain is served by
  # Pi-hole on a separate Raspberry Pi; `home.arpa` is reserved for home
  # networks (RFC 8375), so the names are `<hostname>.<domain>` and
  # `<app>.<domain>`, not `*.home.com`.
  networking.hostName = hostname;
  networking.domain = domain;

  # Enable networking
  networking.networkmanager.enable = true;

  # Key-only remote access. `manoj` is the only account that may log in, and
  # only with the keys below; the password in sops is a console/sudo fallback.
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
    # `docker` is granted by the module that enables Docker (the docker CLI is
    # root-equivalent, so it is added next to that decision rather than here).
    extraGroups = [ "networkmanager" "wheel" ];
    # Claude Code, the agentic coding CLI (`claude`). Installed for this account
    # rather than the system profile. Its `~/.claude` state is deliberately not
    # managed here: Claude Code rewrites settings.json at runtime (plugin
    # installs, /config, permission toggles), so a read-only Nix-store symlink
    # would make those writes fail.
    packages = with pkgs; [
      claude-code
    ];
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
  # Keep the five most recent generations and collect everything older, so the
  # store is bounded by the last few deploys rather than by age. `+5` means
  # "delete generations older than the five newest"; the current one is always
  # kept. Run weekly, and boot.loader.grub.configurationLimit in
  # modules/nuc7i7bnh.nix is set to the same 5 so the GRUB menu cannot offer an
  # entry whose store path has already been collected.
  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-generations +5";
  };

  # Bound the journal so it cannot creep toward the disk limit.
  services.journald.settings.Journal.SystemMaxUse = "500M";

  # Publish hostname and addresses over mDNS so `<hostname>.local` resolves.
  services.avahi = {
    enable = true;
    nssmdns4 = true;
    settings.publish = {
      "disable-publishing" = false;
      "publish-addresses" = true;
    };
  };

  # List packages installed in system profile.
  # You can use https://search.nixos.org/ to find more packages (and options).
  environment.systemPackages = with pkgs; [
    # Terminal resource monitor, for `ssh -t manoj@<hostname> btop` and the console.
    btop
  ];

  # Vim, for editing files over SSH and at the console. The module installs it
  # system-wide (so `sudo vim /etc/...` works too) and makes it the default
  # `$EDITOR`, so `git commit`, `sudo -e`, `visudo` and anything else that
  # opens an editor use it instead of nano. `defaultEditor` needs `enable`.
  programs.vim = {
    enable = true;
    defaultEditor = true;
  };
}

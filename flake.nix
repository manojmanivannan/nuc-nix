{
  description = "NixOS configurations for the homelab mini PCs";

  inputs = {
    # 26.05 is deprecated and stops receiving security updates after 2026-12-31.
    # Bump deliberately with `nix flake update` and deploy on its own.
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

    # Declarative disk partitioning (modules/disko-legacy-bios.nix). Only used
    # when re-provisioning a NUC; disko is destructive on the target disk.
    disko.url = "github:nix-community/disko";
    disko.inputs.nixpkgs.follows = "nixpkgs";

    # Decrypts secrets/${name}.yaml during activation. Secrets are encrypted to
    # the host's SSH host key, so nothing readable by the host lives in git.
    sops-nix.url = "github:Mic92/sops-nix";
    sops-nix.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs = { nixpkgs, disko, sops-nix, ... }:
    let
      # One entry per machine. This list is the single place a host's identity,
      # address and disk are described; every field is passed to
      # hosts/<name>/configuration.nix as a specialArg, so nothing here is
      # applied by implication.
      #
      #   name           keys nixosConfigurations.<name>, hosts/<name>/ and
      #                  secrets/<name>.yaml
      #   hostname       becomes networking.hostName
      #   domain         becomes networking.domain; also the single DNS suffix
      #                  every host's apps are served under
      #   ipv4Address    the host's static IPv4 address
      #   defaultGateway its default route
      #   diskDevice     whole disk that disko partitions and GRUB installs
      #                  into (modules/disko-legacy-bios.nix)
      #
      # `ipv4Address`/`defaultGateway` are the source of truth for the host's
      # static IPv4 settings, but Nix does not apply them: the NUC reaches the
      # LAN over Wi-Fi, which NetworkManager owns, and configuring the address
      # here would mean putting the Wi-Fi passphrase in the store (see
      # docs/design.md). The address therefore lives on a NetworkManager
      # profile on the host, and these fields are what that profile must match.
      # Change them together; docs/networking.md has the `nmcli` command.
      #
      # `domain` is shared: apps are `<app>.<domain>` on every host, with no
      # per-host suffix. What separates the hosts is DNS, not the name, so the
      # same app name may not be declared twice — tests/access.nix enforces
      # that. nginx still answers only for the apps in its own host's
      # configuration; a name pointed at the wrong host reaches that host's
      # catch-all page.
      hosts = [
        {
          name = "nuc121";
          hostname = "nuc121";
          domain = "home.arpa";
          ipv4Address = "192.168.1.121";
          defaultGateway = "192.168.1.1";
          diskDevice = "/dev/nvme0n1";
        }
        {
          name = "nuc122";
          hostname = "nuc122";
          domain = "home.arpa";
          ipv4Address = "192.168.1.122";
          defaultGateway = "192.168.1.1";
          diskDevice = "/dev/nvme0n1";
        }
      ];

      makeSystem =
        {
          name,
          hostname,
          domain,
          ipv4Address,
          defaultGateway,
          diskDevice,
          system ? "x86_64-linux",
        }:
        nixpkgs.lib.nixosSystem {
          inherit system;
          specialArgs = {
            inherit
              hostname
              domain
              ipv4Address
              defaultGateway
              diskDevice
              ;
            # Each host has its own sops file, encrypted to its own SSH host
            # key; modules/secrets.nix reads it through this argument.
            sopsFile = ./secrets/${name}.yaml;
          };
          # The disk layout is a module the host config imports itself, so a
          # host can exist without disko (and disko is only destructive when
          # explicitly run).
          modules = [
            ./hosts/${name}/configuration.nix
            disko.nixosModules.default
            sops-nix.nixosModules.sops
          ];
        };
    in
    {
      nixosConfigurations = builtins.listToAttrs (
        map (host: {
          inherit (host) name;
          value = makeSystem host;
        }) hosts
      );
    };
}

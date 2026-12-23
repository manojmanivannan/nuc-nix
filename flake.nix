{
  description = "NixOS configurations for the homelab mini PCs";

  inputs = {
    # 26.05 is deprecated and stops receiving security updates after 2026-12-31.
    # Bump deliberately with `nix flake update` and deploy on its own.
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

    # Declarative disk partitioning (hosts/nuc121/disko.nix). Only used when
    # re-provisioning the NUC; disko is destructive on the target disk.
    disko.url = "github:nix-community/disko";
    disko.inputs.nixpkgs.follows = "nixpkgs";

    # Decrypts secrets/*.yaml during activation. Secrets are encrypted to this
    # host's SSH host key, so nothing readable by the host lives in git.
    sops-nix.url = "github:Mic92/sops-nix";
    sops-nix.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs = { nixpkgs, disko, sops-nix, ... }:
    let
      # One entry per machine. `name` is what the flake output and the
      # hosts/<name>/ directory are keyed by; `hostname` and `domain` become
      # networking.hostName and networking.domain.
      #
      # `ipv4Address`/`defaultGateway` are the host's static IPv4 settings.
      # Nix does not apply them: the NUC reaches the LAN over Wi-Fi, which
      # NetworkManager owns, and configuring the address here would mean
      # putting the Wi-Fi passphrase in the store (see docs/design.md). The
      # address therefore lives on the NetworkManager profile `toob-CB70F8`,
      # and these fields are the source of truth that profile must match.
      # Change them together; docs/networking.md has the `nmcli` command.
      hosts = [
        {
          name = "nuc121";
          hostname = "nuc121";
          domain = "home.arpa";
          ipv4Address = "192.168.1.121";
          defaultGateway = "192.168.1.1";
        }
      ];

      makeSystem =
        {
          name,
          hostname,
          domain,
          ipv4Address,
          defaultGateway,
        }:
        nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          specialArgs = {
            inherit
              hostname
              domain
              ipv4Address
              defaultGateway
              ;
          };
          modules = [
            ./hosts/${name}/configuration.nix
            ./hosts/${name}/disko.nix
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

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

  outputs = { nixpkgs, disko, sops-nix, ... }: {
    nixosConfigurations = {
      nuc121 = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          ./hosts/nuc121/configuration.nix
          ./hosts/nuc121/disko.nix
          disko.nixosModules.default
          sops-nix.nixosModules.sops
        ];
      };
    };
  };
}

{
  description = "NixOS configurations for the homelab mini PCs";

  inputs = {
    # Same release line the hosts run. Bump deliberately with `nix flake update`.
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
  };

  outputs = { nixpkgs, ... }: {
    nixosConfigurations = {
      nuc121 = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [ ./hosts/nuc121/configuration.nix ];
      };
    };
  };
}

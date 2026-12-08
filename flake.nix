{
  description = "NixOS configurations for the homelab mini PCs";

  inputs = {
    # 26.05 is deprecated and stops receiving security updates after 2026-12-31.
    # Bump deliberately with `nix flake update` and deploy on its own.
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

    # Decrypts secrets/*.yaml during activation. Secrets are encrypted to this
    # host's SSH host key, so nothing readable by the host lives in git.
    sops-nix.url = "github:Mic92/sops-nix";
    sops-nix.inputs.nixpkgs.follows = "nixpkgs";

    # Live ISS tracker (Streamlit dashboard), built into the iss-tracker
    # container by modules/iss-tracker-image.nix.
    liveisstracker = {
      url = "github:manojmanivannan/liveisstracker-streamlit";
      # The upstream repo is not a flake; take it as a plain source tree.
      flake = false;
    };
  };

  outputs = { nixpkgs, sops-nix, liveisstracker, ... }: {
    nixosConfigurations = {
      nuc121 = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        specialArgs = { inherit liveisstracker; };
        modules = [
          ./hosts/nuc121/configuration.nix
          sops-nix.nixosModules.sops
        ];
      };
    };
  };
}

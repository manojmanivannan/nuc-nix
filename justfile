# nuc121 operations. `just --list` shows these with their comments.
#
# Deploys build and activate on the host: the NUC already holds the 26.11
# store, so `--build-host` is faster than building on the workstation.
# `--elevate=sudo` needs nixos-rebuild-ng >= 27; an older client takes
# `--use-remote-sudo` instead.

host := "manoj@nuc121"

# Build and activate on the host
deploy:
    nixos-rebuild switch --flake .#nuc121 --build-host {{host}} --target-host {{host}} --elevate=sudo

# Evaluate the whole system without building anything
check:
    nix eval .#nixosConfigurations.nuc121.config.system.build.toplevel.drvPath

# Eval-only access checks (no Linux build needed)
test:
    nix eval --impure --json --expr 'import ./tests/access.nix {}'

# Update every flake input
update:
    nix flake update

# Edit the encrypted secrets (sops comes from nixpkgs; admin key in .sops.yaml)
secrets:
    nix run nixpkgs#sops -- secrets/nuc121.yaml

# Homelab operations for the NUC boards. `just --list` shows these with their
# comments. Every recipe that targets a machine takes the host as a parameter
# that defaults to nuc121, so `just deploy` still means nuc121 and
# `just deploy nuc122` targets the second board.
#
# Deploys build and activate on the host: the NUC already holds the 26.11
# store, so `--build-host` is faster than building on the workstation.
# `--elevate=sudo` needs nixos-rebuild-ng >= 27; an older client takes
# `--use-remote-sudo` instead.

host := "nuc121"
image := "ghcr.io/manojmanivannan/liveisstracker-streamlit:latest"
mealplanner_frontend := "ghcr.io/manojmanivannan/ai-meal-planner-frontend:latest"
mealplanner_backend := "ghcr.io/manojmanivannan/ai-meal-planner-backend:latest"

# Build and activate on the host, then refresh the app images it runs
deploy h=host:
    nixos-rebuild switch --flake .#{{h}} --build-host manoj@{{h}} --target-host manoj@{{h}} --elevate=sudo
    {{just_executable()}} refresh {{h}}

# Pull the newest images and restart the app containers this host runs (no rebuild); a host without them is a no-op
refresh h=host:
    ssh manoj@{{h}} 'if systemctl cat docker-iss-tracker.service >/dev/null 2>&1; then docker pull {{image}} && sudo systemctl restart docker-iss-tracker; else echo "no iss-tracker on {{h}}; nothing to refresh"; fi; if systemctl cat docker-mealplanner-frontend.service >/dev/null 2>&1; then docker pull {{mealplanner_backend}} && docker pull {{mealplanner_frontend}} && sudo systemctl restart docker-mealplanner-backend docker-mealplanner-frontend; else echo "no mealplanner on {{h}}; nothing to refresh"; fi'

# Evaluate the whole system without building anything
check h=host:
    nix eval .#nixosConfigurations.{{h}}.config.system.build.toplevel.drvPath

# Eval-only access checks for every host in the flake (no Linux build needed)
test:
    nix eval --impure --json --expr 'import ./tests/access.nix {}'

# Update every flake input
update:
    nix flake update

# Edit the encrypted secrets for one host (sops from nixpkgs; admin key in .sops.yaml)
secrets h=host:
    nix run nixpkgs#sops -- secrets/{{h}}.yaml

# Stand up the private step-ca on the Pi (sudo prompt there), then pull its public root into ca/
ca:
    scp scripts/bootstrap-ca.sh manoj@pihole.local:/tmp/bootstrap-ca.sh
    ssh -t manoj@pihole.local 'sudo bash /tmp/bootstrap-ca.sh'
    scp manoj@pihole.local:~/homelab-ca-root.crt ca/root.crt

# Meal planner: a three-container app on nuc122.
#
# - The app (https://github.com/manojmanivannan/ai-meal-planner) is a React SPA
#   served by nginx, a FastAPI backend and PostgreSQL. Its Dockerfiles and
#   compose file are the shape followed here: one network, one published port.
# - The frontend image is the only entry point. Its nginx serves the SPA and
#   proxies /api and /uploads to `http://backend:8000` — a name it resolves
#   through Docker's embedded DNS, which only exists on a user-defined network.
#   That is why all three containers share `mealplanner` instead of using the
#   default bridge, and why only 3000 is published.
# - The app's compose file named its services `db` and `backend`, and the
#   images still use those names: the frontend's nginx.conf proxies to
#   `http://backend:8000` and the API's URL points at `db`. Container names
#   resolve on a user-defined network, but ours are `mealplanner-*`, so each
#   container carries a network alias for the name the app expects.
# - The database password never enters the Nix store: it is a sops secret, and
#   `sops.templates` renders it into the env file both containers read at
#   start. A changed secret restarts the API, but PostgreSQL applies its
#   password only when the data directory is first initialised, so rotating it
#   is an `ALTER USER` — see docs/services.md.
# - Images come from GHCR, published by the app repo's workflow on every push
#   to main, like the ISS tracker (docs/design.md). `pull = "missing"` keeps a
#   boot on the cached image, so a registry outage cannot stop the containers;
#   `just deploy` / `just refresh` pull the newest explicitly.
# - 127.0.0.1:3000 is the loopback port `homelab.ingress.apps.mealplanner` in
#   the host's configuration.nix turns into http://mealplanner.<domain>.
{ config, ... }:

let
  network = "mealplanner";

  # Rendered at activation from the sops secret, and read by both the database
  # (which applies it only on first init) and the backend (which needs it in
  # the connection URL).
  envFile = config.sops.templates."mealplanner.env".path;

  containerUnits = [
    "docker-mealplanner-db.service"
    "docker-mealplanner-backend.service"
    "docker-mealplanner-frontend.service"
  ];
in
{
  # The Docker daemon and manoj's `docker` group, shared with any host that
  # runs a container.
  imports = [ ./docker.nix ];

  sops.secrets."mealplanner-db-password" = { };

  sops.templates."mealplanner.env" = {
    content = ''
      POSTGRES_PASSWORD=${config.sops.placeholder."mealplanner-db-password"}
      DATABASE_URL=postgresql+asyncpg://mealplanner:${config.sops.placeholder."mealplanner-db-password"}@db:5432/mealplanner
    '';

    # The API reads the file only at start, so a changed password has to reach
    # it through a restart. The database is deliberately not restarted: it
    # ignores POSTGRES_PASSWORD once its data directory exists, so a restart
    # would only cause downtime without applying anything. Rotation is an
    # ALTER USER (docs/services.md).
    restartUnits = [ "docker-mealplanner-backend.service" ];
  };

  virtualisation.oci-containers = {
    backend = "docker";

    containers = {
      mealplanner-db = {
        image = "postgres:16-alpine";
        pull = "missing";
        networks = [ network ];

        # A named volume rather than a bind mount: PostgreSQL owns its data
        # directory as uid 70, and the volume keeps that ownership. The data
        # lives in /var/lib/docker/volumes/mealplanner-pgdata.
        volumes = [ "mealplanner-pgdata:/var/lib/postgresql/data" ];

        environmentFiles = [ envFile ];
        environment = {
          POSTGRES_USER = "mealplanner";
          POSTGRES_DB = "mealplanner";
        };

        # The backend's DATABASE_URL uses `db`, as the compose file did; the
        # container name alone would be `mealplanner-db`.
        extraOptions = [ "--network-alias=db" ];
      };

      mealplanner-backend = {
        image = "ghcr.io/manojmanivannan/ai-meal-planner-backend:latest";
        pull = "missing";
        networks = [ network ];

        # Recipes uploads live here; named for the same reason as pgdata.
        volumes = [ "mealplanner-uploads:/app/uploads" ];

        environmentFiles = [ envFile ];

        # The frontend image's nginx.conf proxies to http://backend:8000. The
        # alias is what makes that name resolve; without it the SPA gets 502s.
        extraOptions = [ "--network-alias=backend" ];
      };

      mealplanner-frontend = {
        image = "ghcr.io/manojmanivannan/ai-meal-planner-frontend:latest";
        pull = "missing";
        networks = [ network ];

        # The only published port. Docker's published ports bypass the NixOS
        # firewall, so binding to 0.0.0.0 would expose the app to the LAN;
        # nginx (modules/reverse-proxy.nix) is the sole ingress on port 80.
        ports = [ "127.0.0.1:3000:3000" ];
      };
    };
  };

  # Docker will not create the network the containers ask for, so a oneshot
  # does it. It is wanted by every container service and ordered before them,
  # so the first boot cannot race the containers.
  systemd.services."docker-network-${network}" = {
    description = "Create the ${network} Docker network";
    after = [ "docker.service" ];
    requires = [ "docker.service" ];
    wantedBy = containerUnits;
    before = containerUnits;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      ${config.virtualisation.docker.package}/bin/docker network inspect ${network} >/dev/null 2>&1 \
        || ${config.virtualisation.docker.package}/bin/docker network create ${network}
    '';
  };

  # The backend's startup creates tables and seeds them, and exits if the
  # database is unreachable, so it waits for the port to answer first. This is
  # also the only ordering between the two containers: a `dependsOn` edge would
  # add a Requires, so restarting the database would stop the API and leave it
  # stopped.
  #
  # The check uses TCP (`-h 127.0.0.1`): on a first boot, initdb runs a
  # temporary server that listens on the socket only, and a socket check could
  # pass against it before the real server is up.
  systemd.services."mealplanner-db-ready" = {
    description = "Wait for the mealplanner PostgreSQL to accept connections";
    after = [ "docker-mealplanner-db.service" ];
    requires = [ "docker-mealplanner-db.service" ];
    wantedBy = [ "docker-mealplanner-backend.service" ];
    before = [ "docker-mealplanner-backend.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      # A first boot has to initialise the data directory; 90s is tight.
      TimeoutStartSec = 120;
    };
    script = ''
      until ${config.virtualisation.docker.package}/bin/docker exec mealplanner-db \
        pg_isready -h 127.0.0.1 -p 5432 -U mealplanner -d mealplanner >/dev/null 2>&1; do
        sleep 1
      done
    '';
  };
}

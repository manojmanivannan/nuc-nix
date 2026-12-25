# Services

| App           | Host     | URL                             | Published at     | Module                    |
| ------------- | -------- | ------------------------------- | ---------------- | ------------------------- |
| `isstracker`  | `nuc121` | <https://isstracker.home.arpa>  | `127.0.0.1:8501` | `modules/iss-tracker.nix` |
| `whoami`      | `nuc122` | <https://whoami.home.arpa>      | `127.0.0.1:8080` | `modules/whoami.nix`      |
| `mealplanner` | `nuc122` | <https://mealplanner.home.arpa> | `127.0.0.1:3000` | `modules/mealplanner.nix` |

Both hosts serve the same flat `<app>.home.arpa` namespace, so the name never
says which machine runs the app; Pi-hole decides. `nuc121` has a wildcard
covering every name, while an app on `nuc122` needs one exact record next to it
(the DNS rows in [Networking and names](networking.md#dns-one-wildcard-plus-one-record-per-app)).
A service is the service module plus `modules/reverse-proxy.nix`, with a
`homelab.ingress.apps.<name>` entry in that host's `configuration.nix`.
Certificates for these names come from the private CA described in
[HTTPS and certificates](tls.md); nginx terminates TLS on 443 and redirects
port 80 to it.

Before the Pi-hole wildcard exists, `http://192.168.1.121` (no port) reaches
the catch-all page, which links to the dashboard.

To add a service to a host, follow
[Adding an app](networking.md#adding-an-app) — it takes one table entry in
that host's configuration and a loopback port. The rest of the checklist for
a machine that has never served anything is in
[Adding a host](adding-a-host.md).

## ISS tracker

A Streamlit dashboard tracking the International Space Station; the app is
[liveisstracker-streamlit](https://github.com/manojmanivannan/liveisstracker-streamlit).

- The container binds only to `127.0.0.1:8501`; nginx
  (`modules/reverse-proxy.nix`) fronts it over HTTPS on 443 at
  `https://isstracker.home.arpa`.
- The image is built by GitHub Actions in the app repo on every push to
  `master` and published publicly as
  `ghcr.io/manojmanivannan/liveisstracker-streamlit:latest`. The host does not
  build it: `oci-containers` (`modules/iss-tracker.nix`) pulls and runs it.
  The orthographic-globe view needs `basemap`, which is why the image is based
  on `python:3.13-slim` — the newest Python with basemap wheels.
- The Mapbox token (flat-map view) is read at render time from `mapbox-token`,
  a sops-decrypted file mounted read-only and pointed to by the
  `MAPBOX_TOKEN` env var, so re-encrypting the token requires no image
  rebuild. The image runs as UID 10001, so `modules/iss-tracker.nix` declares
  the secret and owns the file with `uid = 10001` — otherwise the container
  cannot read it. The `mapbox-token` entry lives there rather than in
  `modules/secrets.nix` because it belongs to this service, and only a host
  that imports the module carries the secret at all. Put a real
  token in with `just secrets nuc121`; the placeholder that ships there
  disables nothing, so the flat view shows an error until it is replaced (the
  orthographic view works regardless). See [Secrets](secrets.md).
- Upstream expects MySQL for position history, but degrades gracefully when no
  database is reachable, so no database is provisioned.
- Boot uses the cached image (`pull = "missing"`), so a registry outage cannot
  stop the container from starting. A deploy pulls the newest image
  explicitly.

### Shipping a change

1. Push it to `master` in the app repo. GitHub Actions publishes `:latest`
   (and an immutable `sha-<commit>` tag).
2. Run `just deploy nuc121`: the switch updates the host, then pulls the new
   image and restarts the container. `just refresh nuc121` does only the
   pull-and-restart, without touching the system.

## whoami

A tiny echo server ([`traefik/whoami`](https://hub.docker.com/r/traefik/whoami))
that prints the request headers and the address it was reached on. It is the
first service on `nuc122` and proves that host's ingress end to end.

- Reachable at <https://whoami.home.arpa> (one Pi-hole `dns.hosts` record;
  `nuc121`'s wildcard would otherwise claim the name). The container publishes
  only on `127.0.0.1:8080`; nginx (`modules/reverse-proxy.nix`) fronts it on
  443.
- `modules/whoami.nix` pulls the public image from Docker Hub
  (`traefik/whoami:v1.12.0`, a few MB, listens on port 80) and runs it with
  `oci-containers`. The tag is pinned so a deploy is reproducible; bump it
  deliberately. There is no secret, no volume and no database.
- Boot uses the cached image (`pull = "missing"`), so a registry outage cannot
  stop the container from starting. The first `just deploy nuc122` pulls it.
  `just refresh` pulls and restarts the containers a host runs; whoami's tag
  is pinned, so it is left alone.

## Meal planner

An AI meal planner: a React SPA served by nginx, a FastAPI backend and
PostgreSQL; the app is
[ai-meal-planner](https://github.com/manojmanivannan/ai-meal-planner). Its
compose file is the shape followed here: three containers on one user-defined
Docker network, one published port.

- Only the frontend publishes a port, `127.0.0.1:3000`, on which it serves
  the SPA and proxies `/api` and `/uploads` to the API; nginx
  (`modules/reverse-proxy.nix`) fronts it at
  `https://mealplanner.home.arpa`. The database and the API publish nothing.
- All three containers join the `mealplanner` network, which the
  `docker-network-mealplanner` oneshot creates at boot. Docker's DNS resolves
  container names only on a user-defined network, and the names baked into
  the images come from the compose file: the frontend's nginx.conf proxies to
  `http://backend:8000`, and the API's `DATABASE_URL` points at `db`. So
  `mealplanner-backend` carries the alias `backend` and `mealplanner-db` the
  alias `db`; without them the SPA gets 502s.
- `mealplanner-db` keeps its data in the named volume `mealplanner-pgdata`,
  and the API its recipe uploads in `mealplanner-uploads`. Named volumes
  rather than bind mounts, because PostgreSQL owns its data directory as uid
  70 and the volume keeps that ownership.
- The API creates its tables at start and seeds them from CSVs in the image
  when they are empty: 233 ingredients, 97 recipes, 35 weekly-plan slots. It
  seeds only an empty database, so this is not a reset.
- `mealplanner-db-ready` waits for `pg_isready -h 127.0.0.1` before the API
  starts, because the API exits if the database is unreachable. The check is
  TCP on purpose: a first boot's `initdb` runs a temporary server that
  listens on the socket only.
- The images are published by `.github/workflows/publish.yml` in the app repo
  on every push to `main`, as
  `ghcr.io/manojmanivannan/ai-meal-planner-frontend:latest` and
  `ghcr.io/manojmanivannan/ai-meal-planner-backend:latest`, plus a per-commit
  tag. Both packages are public, so the host pulls them anonymously; a
  freshly published GHCR package is private by default, and one that is left
  private would fail the pull with a 401.
- Boot uses the cached image (`pull = "missing"`), so a registry outage cannot
  stop the containers from starting. `just deploy` and `just refresh` pull the
  newest images explicitly.

### Shipping a change

1. Push it to `main` in the app repo. GitHub Actions publishes `:latest` and
   a per-commit tag.
2. Run `just deploy nuc122`: the switch updates the host, then pulls both
   images and restarts the backend and the frontend. `just refresh nuc122`
   does only the pull-and-restart, without touching the system. The database
   is not restarted.

### The database password

`mealplanner-db-password` is a sops secret in `secrets/nuc122.yaml`, and it
never enters the Nix store. `modules/mealplanner.nix` renders it with
`sops.templates."mealplanner.env"` into
`/run/secrets/rendered/mealplanner.env`, which the database and the API read
through `environmentFiles`; the same value appears twice, as
`POSTGRES_PASSWORD` and inside the API's `DATABASE_URL`. It is not passed in
`environment`, which would copy it into the store. A changed secret restarts
the API only.

Rotating the password on an existing volume is different: PostgreSQL applies
`POSTGRES_PASSWORD` only when it first initialises the data directory, so
editing the secret alone changes nothing. Change it inside the database, then
update the secret and deploy:

```bash
ssh manoj@nuc122 "docker exec -i mealplanner-db psql -U mealplanner -d mealplanner" <<'SQL'
ALTER USER mealplanner WITH PASSWORD '<new-password>';
SQL

just secrets nuc122   # set mealplanner-db-password to the same value
just deploy nuc122    # the switch restarts the API with it
```

`just refresh` would not do: it pulls images and does not re-render the
template. The API cannot connect between the `ALTER USER` and the deploy, so
keep that gap to one run. A fresh volume needs none of this — the secret's
value is what `initdb` uses.

### Backup

```bash
ssh manoj@nuc122 'docker exec mealplanner-db pg_dump -U mealplanner mealplanner' > mealplanner.sql
ssh manoj@nuc122 'docker run --rm -v mealplanner-uploads:/data alpine tar czf - -C /data .' > mealplanner-uploads.tgz
```

The dump is the whole database and the tar the recipe uploads; the two
volumes are the app's only state.

# Services

| App          | Host     | URL                              | Published at     | Module                    |
| ------------ | -------- | -------------------------------- | ---------------- | ------------------------- |
| `isstracker` | `nuc121` | <http://isstracker.home.arpa>    | `127.0.0.1:8501` | `modules/iss-tracker.nix` |
| `whoami`     | `nuc122` | <http://whoami.home.arpa>        | `127.0.0.1:8080` | `modules/whoami.nix`      |

Both hosts serve the same flat `<app>.home.arpa` namespace, so the name never
says which machine runs the app; Pi-hole decides. `nuc121` has a wildcard
covering every name, while an app on `nuc122` needs one exact record next to it
(the DNS rows in [Networking and names](networking.md#dns-one-wildcard-plus-one-record-per-app)).
A service is the service module plus `modules/reverse-proxy.nix`, with a
`homelab.ingress.apps.<name>` entry in that host's `configuration.nix`.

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
  (`modules/reverse-proxy.nix`) fronts it on port 80 at
  `http://isstracker.home.arpa`.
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

- Reachable at <http://whoami.home.arpa> (one Pi-hole `dns.hosts` record;
  `nuc121`'s wildcard would otherwise claim the name). The container publishes only
  on `127.0.0.1:8080`; nginx (`modules/reverse-proxy.nix`) fronts it on port
  80.
- `modules/whoami.nix` pulls the public image from Docker Hub
  (`traefik/whoami:v1.12.0`, a few MB, listens on port 80) and runs it with
  `oci-containers`. The tag is pinned so a deploy is reproducible; bump it
  deliberately. There is no secret, no volume and no database.
- Boot uses the cached image (`pull = "missing"`), so a registry outage cannot
  stop the container from starting. The first `just deploy nuc122` pulls it;
  the tracker-only `just refresh` is a no-op on this host.

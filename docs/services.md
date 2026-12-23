# Services

| App           | URL                              | Published at          | Module                    |
| ------------- | -------------------------------- | --------------------- | ------------------------- |
| `isstracker`  | <http://isstracker.home.arpa>    | `127.0.0.1:8501`      | `modules/iss-tracker.nix` |

Before the Pi-hole wildcard exists, `http://192.168.1.121` (no port) reaches
the catch-all page, which links to the dashboard.

To add a service, follow
[Adding an app](networking.md#adding-an-app) — it takes one table entry and a
loopback port.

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
  rebuild. The image runs as UID 10001, so `modules/secrets.nix` owns the file
  with `uid = 10001` — otherwise the container cannot read it. Put a real
  token in with `just secrets`; the placeholder that ships there disables
  nothing, so the flat view shows an error until it is replaced (the
  orthographic view works regardless). See [Secrets](secrets.md).
- Upstream expects MySQL for position history, but degrades gracefully when no
  database is reachable, so no database is provisioned.
- Boot uses the cached image (`pull = "missing"`), so a registry outage cannot
  stop the container from starting. A deploy pulls the newest image
  explicitly.

### Shipping a change

1. Push it to `master` in the app repo. GitHub Actions publishes `:latest`
   (and an immutable `sha-<commit>` tag).
2. Run `just deploy`: the switch updates the host, then pulls the new image
   and restarts the container. `just refresh` does only the pull-and-restart,
   without touching the system.

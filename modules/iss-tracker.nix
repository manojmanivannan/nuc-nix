# Live ISS tracker: a Streamlit container on the NUC.
#
# - The image is built and published by GitHub Actions in the app repo
#   (https://github.com/manojmanivannan/liveisstracker-streamlit) on every push
#   to master: ghcr.io/manojmanivannan/liveisstracker-streamlit:latest. The
#   package is public, so the host pulls it anonymously; nothing here builds
#   the image.
# - `just deploy` pulls the newest image and restarts the container after the
#   switch. `pull = "missing"` keeps a normal boot on the cached image, so a
#   registry outage cannot stop the container from starting.
# - The Mapbox token is a sops-decrypted file mounted read-only; the app is
#   told its location via the MAPBOX_TOKEN env var and reads it at render
#   time, so re-encrypting the token requires no image rebuild.
# - The upstream app tries a MySQL database for position history but degrades
#   gracefully when none is reachable, so no database is provisioned here.
# - The container listens on 127.0.0.1:8501; nginx fronts it on port 80 at
#   http://isstracker.home.arpa (modules/reverse-proxy.nix).
{ config, ... }:

{
  virtualisation.docker.enable = true;

  virtualisation.oci-containers = {
    backend = "docker";

    containers."iss-tracker" = {
      image = "ghcr.io/manojmanivannan/liveisstracker-streamlit:latest";

      # Only pull when the image is absent locally; `just deploy` / `just
      # refresh` pull the newest image explicitly before restarting.
      pull = "missing";

      # Bind to loopback only: nginx (modules/reverse-proxy.nix) is the only
      # way in, at http://isstracker.home.arpa. Docker publishes ports ahead
      # of the NixOS firewall, so binding to 0.0.0.0 here would expose 8501 to
      # the LAN even though the firewall would otherwise block it.
      ports = [ "127.0.0.1:8501:8501" ];
      volumes = [
        "${config.sops.secrets."mapbox-token".path}:/run/secrets/mapbox-token:ro"
      ];
    };
  };
}

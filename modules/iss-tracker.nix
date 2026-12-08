# Live ISS tracker: a Nix-built Streamlit container on the NUC.
#
# - App source comes from the `liveisstracker` flake input
#   (https://github.com/manojmanivannan/liveisstracker-streamlit), pinned in
#   `flake.lock`; update it with `nix flake update liveisstracker`.
# - Image is built by Nix on the NUC (--build-host in the justfile), then
#   loaded into Docker by oci-containers.
# - The Mapbox token is a sops-decrypted file mounted read-only; the app is
#   told its location via the MAPBOX_TOKEN env var and reads it at render
#   time, so re-encrypting the token requires no image rebuild.
# - The upstream app tries a MySQL database for position history but degrades
#   gracefully when none is reachable, so no database is provisioned here.
{
  config, pkgs, liveisstracker, ...
}:

{
  virtualisation.docker.enable = true;

  virtualisation.oci-containers = {
    backend = "docker";

    containers."iss-tracker" = {
      image = "iss-tracker:latest";
      imageFile =
        pkgs.callPackage ./iss-tracker-image.nix { inherit liveisstracker; };

      ports = [ "8501:8501" ];
      volumes = [
        "${config.sops.secrets."mapbox-token".path}:/run/secrets/mapbox-token:ro"
      ];

      extraOptions = [
        # The image comes from the Nix store, not a registry — don't try to
        # pull `iss-tracker:latest` from Docker Hub.
        "--pull=never"
      ];
    };
  };
}

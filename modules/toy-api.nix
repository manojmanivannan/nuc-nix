# Toy demo service: a Nix-built FastAPI container on the NUC.
#
# - Image is built by Nix on the NUC (--build-host in the justfile), then
#   loaded into Docker by oci-containers.
# - The sops-decrypted secret is mounted read-only from /run/secrets, so the
#   container reads it at request time; rebuilding or re-encrypting the
#   secret requires no image rebuild.
{ config, pkgs, ... }:

{
  virtualisation.docker.enable = true;

  virtualisation.oci-containers = {
    backend = "docker";

    containers."toy-api" = {
      image = "toy-api:latest";
      imageFile = pkgs.callPackage ./toy-api-image.nix { };

      ports = [ "8080:8000" ];
      volumes = [
        "${config.sops.secrets."toy-api-key".path}:/run/secrets/toy-api-key:ro"
      ];

      extraOptions = [
        # The image comes from the Nix store, not a registry — don't try to
        # pull `toy-api:latest` from Docker Hub.
        "--pull=never"
      ];
    };
  };

  # toy-api.service and toy-api-image.nix are a toy demo; delete both (and
  # the toy-api-key secret) when done playing.
}

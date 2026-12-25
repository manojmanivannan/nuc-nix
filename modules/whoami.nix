# whoami: a tiny HTTP echo server, the first service on nuc122.
#
# - `traefik/whoami` is public on Docker Hub, a few MB, listens on port 80 and
#   prints the request headers and the address it was reached on. One request
#   shows whether nginx forwarded the Host header and whether the container is
#   behind it, so the app is the cheapest end-to-end proof of the ingress path.
#   Nothing to configure: no secret, no volume, no database.
# - It binds only to 127.0.0.1:8080 because nginx is the sole ingress. Docker's
#   published ports are DNATed ahead of the NixOS firewall, so publishing on
#   0.0.0.0 would expose the container to the LAN even though the firewall
#   would otherwise block it. The host points
#   `homelab.ingress.apps.whoami = 8080` at it, and modules/reverse-proxy.nix
#   serves it at http://whoami.<domain>.
# - The image is pinned to a release tag rather than `latest`, so a deploy is
#   reproducible and a switch cannot silently change the running build; bump
#   the tag deliberately. `pull = "missing"` keeps a normal boot on the cached
#   image, so a registry outage cannot stop the container from starting. The
#   first `just deploy nuc122` pulls it. `just refresh` pulls and restarts the
#   containers a host runs; whoami's tag is pinned, so it is left alone.
{ ... }:

{
  imports = [ ./docker.nix ];

  virtualisation.oci-containers = {
    backend = "docker";

    containers."whoami" = {
      image = "traefik/whoami:v1.12.0";
      pull = "missing";
      ports = [ "127.0.0.1:8080:80" ];
    };
  };
}

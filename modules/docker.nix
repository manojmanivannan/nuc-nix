# Docker, for hosts that run a system-managed container.
#
# The daemon and the `docker` group are one decision, so they live together
# here rather than in modules/base.nix: a host that runs no container does not
# need either. The service module that needs a container (modules/iss-tracker.nix,
# modules/whoami.nix) imports this file, and declares the container itself.
{ ... }:

{
  virtualisation.docker.enable = true;

  # `docker` lets manoj run the docker CLI without sudo. This is
  # root-equivalent: anyone in the group can bind-mount / into a container.
  # Every container here is managed by systemd, so this is for inspection
  # (docker ps/logs/images), not for privileged operations. It sits next to
  # virtualisation.docker.enable so the group and the daemon stay together.
  users.users.manoj.extraGroups = [ "docker" ];
}

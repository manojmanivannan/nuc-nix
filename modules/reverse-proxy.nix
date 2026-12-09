# HTTP ingress for the services on this host.
#
# One nginx instance fronts everything so services are reachable by name on
# port 80 instead of as <ip>:<port>. The `apps` table below is the whole
# ingress policy: each entry generates a vhost `<name>.<networking.domain>`
# that proxies to 127.0.0.1:<port>.
#
# Adding an app:
#   1. publish its container on loopback: "127.0.0.1:<port>:<port>"
#   2. add `<name> = <port>;` to `apps`
# Nothing else: Pi-hole answers the whole domain with one
# `address=/<domain>/<ip>` wildcard (see "DNS and names" in the README), so a
# new name needs no DNS record, and port 80 is already open.
#
# The names are resolved by Pi-hole, which runs on a separate Raspberry Pi;
# this module only assumes that `<name>.<networking.domain>` resolves to this
# host. nginx picks the vhost from the Host header; anything without a vhost
# falls through to the default server block.
#
# `home.arpa` is reserved for home networks (RFC 8375). Do not use a
# registered domain such as home.com: names that are not defined locally would
# leak to the public DNS and could resolve to someone else's records.
{ config, lib, ... }:

let
  domain = config.networking.domain;

  # Vhost name -> loopback port the container is published on.
  apps = {
    isstracker = 8501;
  };
in
{
  services.nginx = {
    enable = true;

    # Proxy timeouts, Host and X-Forwarded-* headers. Streamlit holds a
    # WebSocket open, and the default 60s read timeout is too short for a
    # dashboard left open.
    recommendedProxySettings = true;
    proxyTimeout = "3600s";

    virtualHosts = lib.mapAttrs' (
      name: port:
      lib.nameValuePair "${name}.${domain}" {
        locations."/" = {
          proxyPass = "http://127.0.0.1:${toString port}";
          proxyWebsockets = true;
        };
      }
    ) apps;
  };

  # nginx is a native service, so unlike Docker's published ports it is
  # subject to the NixOS firewall. The containers themselves stay on loopback.
  networking.firewall.allowedTCPPorts = [ 80 ];
}

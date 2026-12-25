# HTTP ingress for the services on this host.
#
# One nginx instance fronts everything so services are reachable by name on
# port 80 instead of as <ip>:<port>. The `homelab.ingress.apps` option (set in
# each host's configuration.nix) is the whole ingress policy: each entry
# generates a vhost `<name>.<domain>` that proxies to 127.0.0.1:<port>. The
# suffix is the host's own `networking.domain` — `home.arpa` everywhere — so
# the namespace is shared and the name never says which machine serves it.
#
# Adding an app:
#   1. publish its container on loopback: "127.0.0.1:<port>:<port>"
#   2. add `homelab.ingress.apps.<name> = <port>;` to the host's
#      configuration.nix
#   3. point the name at that host in Pi-hole (see docs/networking.md). The
#      default host owns a single `address=/<domain>/<ip>` wildcard, so an app
#      there needs no DNS change; every app on another host needs one exact
#      `dns.hosts` record, which dnsmasq answers before the wildcard.
#
# Because the suffix is shared, two hosts may not declare the same app name —
# the loser's vhost could never be reached. tests/access.nix checks that.
#
# The names are resolved by Pi-hole, which runs on a separate Raspberry Pi;
# this module only assumes that `<name>.<domain>` resolves to this host. nginx
# picks the vhost from the Host header, and the `_` vhost below catches every
# name that matches none of them (a typo, the bare host name, the raw IP) so it
# lists the apps instead of loading the first one. A name recorded against the
# wrong host is answered by that host's catch-all page, which lists what it
# actually serves.
#
# `home.arpa` is reserved for home networks (RFC 8375). Do not use a
# registered domain such as home.com: names that are not defined locally would
# leak to the public DNS and could resolve to someone else's records.
{ config, lib, pkgs, ... }:

let
  # The shared suffix. Read from config rather than passed in, so it cannot
  # drift from the host's DNS name.
  suffix = config.networking.domain;

  # Answer for a Host that matches no app. Without a default server nginx
  # falls back to the first server block, so `demo.<domain>` would load
  # whichever app happens to sort first; this page makes the mismatch obvious
  # and keeps `http://<ip>` useful as a fallback before DNS is set up.
  indexPage = pkgs.writeTextDir "index.html" ''
    <!doctype html>
    <html lang="en">
    <head>
      <meta charset="utf-8">
      <title>${config.networking.hostName}</title>
      <style>
        body { font: 16px/1.5 system-ui, sans-serif; margin: 4rem auto; max-width: 32rem; }
      </style>
    </head>
    <body>
      <h1>${config.networking.hostName}</h1>
      <p>No app answers this host name. These do:</p>
      <ul>
        ${lib.concatMapStrings (name: ''
          <li><a href="http://${name}.${suffix}">${name}.${suffix}</a></li>
        '') (builtins.attrNames config.homelab.ingress.apps)}
      </ul>
    </body>
    </html>
  '';
in
{
  options.homelab.ingress.apps = lib.mkOption {
    type = lib.types.attrsOf lib.types.port;
    default = { };
    description = "app name -> loopback port the container is published on";
  };

  config = {
    services.nginx = {
      enable = true;

      # Proxy timeouts, Host and X-Forwarded-* headers. Streamlit holds a
      # WebSocket open, and the default 60s read timeout is too short for a
      # dashboard left open.
      recommendedProxySettings = true;
      proxyTimeout = "3600s";

      virtualHosts = lib.mapAttrs' (
        name: port:
        lib.nameValuePair "${name}.${suffix}" {
          locations."/" = {
            proxyPass = "http://127.0.0.1:${toString port}";
            proxyWebsockets = true;
          };
        }
      ) config.homelab.ingress.apps // {
        # Catch-all. `_` is nginx's conventional "matches any name"; as the
        # default server it also answers the raw IP.
        "_" = {
          default = true;
          root = indexPage;
        };
      };
    };

    # nginx is a native service, so unlike Docker's published ports it is
    # subject to the NixOS firewall. The containers themselves stay on
    # loopback.
    networking.firewall.allowedTCPPorts = [ 80 ];
  };
}

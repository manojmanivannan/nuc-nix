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
#   4. on the host that owns the wildcard, add
#      `homelab.ingress.directory.<name> = "<host>";` so its catch-all page
#      lists the app too. That page is where an unknown name lands, but a host
#      cannot discover another host's apps, so the remote ones are declared
#      here — one line per app, mirroring the Pi-hole record. tests/access.nix
#      checks that each entry still matches the host that serves the name.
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

  localApps = config.homelab.ingress.apps;
  directory = config.homelab.ingress.directory;

  # name -> the host that answers it. Local apps answer here; the rest come
  # from the directory, because a host cannot discover a sibling's apps.
  servedBy = lib.mapAttrs (_: _port: config.networking.hostName) localApps // directory;

  # One list for the page: what this host serves plus the names DNS sends
  # elsewhere, sorted so the page does not reorder when the attrsets change.
  names = lib.sort builtins.lessThan (builtins.attrNames servedBy);

  # The heading names every host in the list, not just this one: the page is
  # the directory for the whole namespace, and the names never say which
  # machine answers. `nuc121 & nuc122`, or a bare host name when nothing else
  # is declared.
  fleet = if servedBy == { } then [ config.networking.hostName ] else servedBy;
  title = builtins.concatStringsSep " & " (lib.sort builtins.lessThan (lib.unique (builtins.attrValues fleet)));

  # The trailing host is the useful half of the pair: the name alone cannot
  # tell a visitor whether the app is here or on the other board.
  entry =
    name:
    ''<li><a href="http://${name}.${suffix}">${name}.${suffix}</a> <span class="host">(${servedBy.${name}})</span></li>'';

  # Answer for a Host that matches no app. Without a default server nginx
  # falls back to the first server block, so `demo.<domain>` would load
  # whichever app happens to sort first; this page makes the mismatch obvious
  # and keeps `http://<ip>` useful as a fallback before DNS is set up.
  indexPage = pkgs.writeTextDir "index.html" ''
    <!doctype html>
    <html lang="en">
    <head>
      <meta charset="utf-8">
      <title>${title}</title>
      <style>
        body { font: 16px/1.5 system-ui, sans-serif; margin: 4rem auto; max-width: 32rem; }
        .host { color: #777; }
      </style>
    </head>
    <body>
      <h1>${title}</h1>
      <p>No app answers this host name. These do:</p>
      <ul>
${lib.concatMapStrings (name: "        ${entry name}\n") names}      </ul>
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

  # Only the host that owns Pi-hole's `<domain>` wildcard needs this: every
  # unknown name reaches it, so its catch-all page is where a visitor looks for
  # the whole namespace, and the names on other hosts are invisible from here.
  options.homelab.ingress.directory = lib.mkOption {
    type = lib.types.attrsOf lib.types.str;
    default = { };
    description = "app name -> host that serves it, for apps served elsewhere";
  };

  config = {
    assertions = [
      {
        # A name in both tables would be served by this host *and* listed as
        # remote, so the page would label an app with the wrong machine. The
        # two are one namespace: an app is declared in exactly one of them.
        assertion = builtins.all
          (name: !builtins.hasAttr name localApps)
          (builtins.attrNames directory);
        message = "homelab.ingress.directory names an app that this host already "
          + "serves; list an app either in homelab.ingress.apps or in the "
          + "directory, not both (docs/networking.md).";
      }
    ];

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

    # Browsers upgrade `http://` navigations to HTTPS on their own — Chrome on
    # Android does, and asks for 443 first. Nothing here listens on 443, and the
    # firewall *drops* unlisted ports by default, so that upgrade hangs for the
    # whole SYN-retry period instead of failing: the page never loads, even
    # though DNS and port 80 are fine (seen on a phone: 27 SYNs to 443, none to
    # 80). Refusing makes the upgrade fail instantly, and the browser falls back
    # to http:// as it intends to. This is the only reason to prefer refusing
    # over dropping here; there is no TLS to serve yet.
    networking.firewall.rejectPackets = true;
  };
}
